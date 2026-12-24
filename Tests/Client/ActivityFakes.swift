import Foundation
import XCTest

@testable import Topo

/// ActivityKit as the suites stand it in: what the tool and the keeper asked of it, in order, and
/// the activities it would then show.
@MainActor
final class FakeActivityHost: ActivityHost {
    enum Call: Equatable {
        case start(slot: String, poll: URL?, state: ActivityState, stale: Date?)
        case update(id: String, state: ActivityState, stale: Date?)
        case end(id: String, state: ActivityState?, dismissal: ActivityDismissal)
    }

    var enabled = true
    /// What `start` throws next, when set.
    var refusal: ActivityRefusal?
    /// Awaited by `update` and `end` before they take effect: ActivityKit's own latency, for a
    /// test that lands something while one is in flight.
    var wait: (@Sendable () async -> Void)?
    private(set) var calls: [Call] = []
    var records: [ActivityRecord] = []
    private var next = 1

    func running() -> [ActivityRecord] { records }

    func start(_ attributes: TopoActivityAttributes, _ notice: ActivityNotice) throws -> String {
        calls.append(.start(slot: attributes.slot, poll: attributes.poll, state: notice.state, stale: notice.stale))
        if let refusal { throw refusal }
        let id = "A\(next)"
        next += 1
        records.append(ActivityRecord(id: id, attributes: attributes, state: notice.state, ended: false, stale: notice.stale))
        return id
    }

    func update(_ id: String, _ notice: ActivityNotice) async -> Bool {
        calls.append(.update(id: id, state: notice.state, stale: notice.stale))
        await wait?()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
        records[index].state = notice.state
        records[index].stale = notice.stale
        return true
    }

    func end(_ id: String, _ state: ActivityState?, dismissal: ActivityDismissal) async -> Bool {
        calls.append(.end(id: id, state: state, dismissal: dismissal))
        await wait?()
        guard let index = records.firstIndex(where: { $0.id == id }) else { return false }
        records[index].ended = true
        if let state { records[index].state = state }
        return true
    }

    var starts: Int { calls.filter { if case .start = $0 { true } else { false } }.count }
    var updates: Int { calls.filter { if case .update = $0 { true } else { false } }.count }
    var ends: [Call] { calls.filter { if case .end = $0 { true } else { false } } }
}

/// A wait the test opens: what the fake host's `update` and `end` hold on.
final class HostGate: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var open = false

    var held: Int { lock.withLock { waiting.count } }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock {
                if open { continuation.resume() } else { waiting.append(continuation) }
            }
        }
    }

    /// Lets everything held through, and everything after.
    func openUp() {
        let held = lock.withLock { open = true; let all = waiting; waiting = []; return all }
        held.forEach { $0.resume() }
    }
}

/// A fetch that waits until the test lets it go: how a sign-out, an end or an update lands while
/// a fetch is in flight.
final class GatedTrackerFetcher: TrackerFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<Data?, Never>] = []
    private var answers: [Data?] = []
    private(set) var fetched: [URL] = []

    /// Fetches in flight, waiting to be released.
    var pending: Int { lock.withLock { waiting.count } }

    func fetch(_ url: URL) async -> Data? {
        await withCheckedContinuation { continuation in
            lock.withLock {
                fetched.append(url)
                if !answers.isEmpty { continuation.resume(returning: answers.removeFirst()) } else { waiting.append(continuation) }
            }
        }
    }

    /// Lets the oldest fetch in flight return `answer`; with none in flight, the next fetch gets it.
    func release(_ answer: String?) {
        let data = answer.map { Data($0.utf8) }
        let next: CheckedContinuation<Data?, Never>? = lock.withLock {
            if waiting.isEmpty { answers.append(data); return nil }
            return waiting.removeFirst()
        }
        next?.resume(returning: data)
    }
}

/// A tracker's JSON handed back in turn, one answer a fetch; nil is a fetch that failed.
final class FakeTrackerFetcher: TrackerFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Data?]
    private(set) var fetched: [URL] = []

    init(_ answers: [String?]) {
        self.answers = answers.map { $0.map { Data($0.utf8) } }
    }

    func fetch(_ url: URL) async -> Data? {
        lock.withLock {
            fetched.append(url)
            guard !answers.isEmpty else { return nil }
            return answers.removeFirst()
        }
    }
}

/// A clock the suites move: every sleep waits until `advance` passes it.
final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now: TimeInterval = 0
    private var waiting: [(id: Int, until: TimeInterval, continuation: CheckedContinuation<Void, Error>)] = []
    private var nextSleep = 0

    var date: Date { Date(timeIntervalSince1970: 1_793_580_000 + lock.withLock { now }) }

    func sleep(_ duration: Duration) async throws {
        // As `Task.sleep` does: a task already cancelled does not wait.
        try Task.checkCancellation()
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let id = lock.withLock { nextSleep += 1; return nextSleep }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if seconds <= 0 { continuation.resume(); return }
                    waiting.append((id, now + seconds, continuation))
                }
            }
        } onCancel: {
            // Only this sleep: a cancelled task wakes nobody else's wait.
            let cancelled = lock.withLock { () -> CheckedContinuation<Void, Error>? in
                guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
                return waiting.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    /// Moves time on, waking every sleep that has run out.
    func advance(_ seconds: TimeInterval) {
        let due = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            now += seconds
            let ready = waiting.filter { $0.until <= now }
            waiting.removeAll { $0.until <= now }
            return ready.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }

    var sleepers: Int { lock.withLock { waiting.count } }
}

enum TrackerFixtures {
    /// The wiki's example, two steps in.
    static let wiki = """
    {"id": "b36e250e", "kind": "progress", "title": "macOS update on buddybox",
     "steps": [{"label": "Check for update", "state": "done", "note": "26.1 → 26.2 available", "at": 1793580000.0},
               {"label": "Download", "state": "running", "note": "", "at": 1793580060.0},
               {"label": "Install and restart", "state": "waiting", "note": "", "at": null}],
     "current": 1, "state": "running", "eta": 1793590200.0,
     "started": 1793580000.0, "updated": 1793580060.0, "ended": null,
     "owner": {"session": "mac-update", "address": "buddybox", "link": "https://claude.ai/code/x"},
     "history": [{"event": "posted"}], "delivery": {"status": "none"}}
    """

    /// A reporter's tracker in the shape the pane answered `GET /progress/<id>` with (2026-12-16),
    /// its numbers, nulls and states as given and its words neutral (the title, labels, notes,
    /// phase and owner replaced, the link shortened, `history` trimmed): its reporter killed four
    /// steps in, so it went stale at `stale_after`.
    static let stale = """
    {"id": "045aaff5", "kind": "progress", "title": "Nightly build (reporter killed)", "steps": [{"label": "fetch", "state": "done", "note": "3 sources, reused (inputs unchanged)", "at": 1797375014.0554247}, {"label": "unpack", "state": "done", "note": "1,200 files, reused (inputs unchanged)", "at": 1797375015.773005}, {"label": "assets", "state": "done", "note": "1,200 of 1,200 assets ready, reused (inputs unchanged)", "at": 1797375016.9092095}, {"label": "app build", "state": "running", "note": "", "at": 1797375016.9092095}, {"label": "Stage 5", "state": "waiting", "note": "", "at": null}], "current": 3, "eta": null, "phase": "[4/5] app build \\u00b7 starting", "fraction": null, "phase_eta": null, "stale_after": 300.0, "owner": {"session": "reporter", "address": "build-host", "link": "https://claude.ai/code/x"}, "started": 1797375011.5446727, "updated": 1797375016.9092095, "ended": 1797375316.9092095, "state": "stale", "delivery": {"status": "none"}, "history": [{"event": "posted", "by": "build-host", "at": 1797375011.5446727}, {"event": "stale", "at": 1797375319.4691355}]}
    """

    /// A second reporter's tracker in the pane's shape, adapted the same way and taken back to
    /// before its last step failed: running, with a counted phase, and an `eta` and `phase_eta`
    /// added, which that reporter gave none of.
    static let live = """
    {"id": "48d15850", "kind": "progress", "title": "Nightly build (job killed)", "steps": [{"label": "fetch", "state": "done", "note": "3 sources, reused (inputs unchanged)", "at": 1797375335.9433413}, {"label": "unpack", "state": "done", "note": "1,200 files, reused (inputs unchanged)", "at": 1797375337.445572}, {"label": "assets", "state": "done", "note": "1,200 of 1,200 assets ready, reused (inputs unchanged)", "at": 1797375338.679115}, {"label": "app build", "state": "done", "note": "1 file compiled", "at": 1797375351.3193388}, {"label": "package", "state": "running", "note": "", "at": 1797375351.3193388}], "current": 4, "eta": 1797375420.0, "phase": "[5/5] package \\u00b7 packing", "fraction": 0.4077, "phase_eta": 1797375420.0, "stale_after": 300.0, "owner": {"session": "reporter", "address": "build-host", "link": "https://claude.ai/code/x"}, "started": 1797375332.6748068, "updated": 1797375398.7523806, "ended": null, "state": "running", "delivery": {"status": "none"}, "history": []}
    """

    static func tracker(steps: [(String, String)], current: Int = 0, state: String = "running", ended: Bool = false) -> String {
        let list = steps.map { #"{"label": "\#($0.0)", "state": "\#($0.1)", "note": "", "at": 1793580000.0}"# }.joined(separator: ",")
        return #"{"id": "t1", "title": "A tracker", "steps": [\#(list)], "current": \#(current), "state": "\#(state)", "eta": null, "started": 1793580000.0, "updated": 1793580100.0, "ended": \#(ended ? "1793580100.0" : "null"), "owner": {"session": "s", "address": "a", "link": ""}}"#
    }
}
