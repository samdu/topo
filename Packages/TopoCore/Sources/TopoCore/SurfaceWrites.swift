import Foundation

/// What a slot owes its `Surface` record: the part of a write this device made to its own copy of
/// the slot that the record does not have yet.
public enum SurfaceOwed: Codable, Equatable, Sendable {
    /// The slot as a whole as this device's copy holds it, its document and its images: a `set`,
    /// which replaces whatever the record holds.
    case whole
    /// Parts of the slot, laid on the record's document as it is when the save is made: these
    /// toggles' states and these images, each as this device's copy holds it now. A toggle's tap,
    /// or `topo widget image`, changes only what it changed, so a write another device made
    /// meanwhile keeps the rest.
    case parts(toggles: Set<String>, images: Set<String>)
    /// The slot is cleared.
    case clear

    public static func toggle(_ control: String) -> SurfaceOwed { .parts(toggles: [control], images: []) }
    public static func image(_ name: String) -> SurfaceOwed { .parts(toggles: [], images: [name]) }

    /// What is owed once `next` is owed over this: a whole slot or a clear stands for everything
    /// before it, and parts gather. Parts over a clear not yet sent are the slot as a whole, since
    /// this device's copy is all there is of it.
    public func then(_ next: SurfaceOwed) -> SurfaceOwed {
        switch (self, next) {
        case (_, .whole), (_, .clear): return next
        case (.whole, .parts), (.clear, .parts): return .whole
        case (.parts(let toggles, let images), .parts(let moreToggles, let moreImages)):
            return .parts(toggles: toggles.union(moreToggles), images: images.union(moreImages))
        }
    }
}

/// A device's writes to the slots' `Surface` records, whichever device it is: the phone, the hub,
/// any device the mind or the person writes a widget from. A slot belongs to the person, not to
/// the device that wrote it, so no device refuses another's write and none sweeps another's
/// records; a conflict is settled on the record.
///
/// - Every write is a read, then a save under the read's change tag (`SurfaceRecords`). A save
///   refused for its tag is read and made again over what is there now, up to three times a
///   pass: the last writer wins, and nothing is written over a record its writer has not read.
/// - What is saved is made from that read (`compose`): a whole slot replaces the record's, and
///   parts (a toggle's state, an image) are laid on the record's document as it is, so a write
///   another device made meanwhile keeps everything the parts do not name.
/// - The revision is the slot's, on the record: each save is the read's revision + 1, or the
///   writer's own revision for the slot where that is higher (`Target.save`). No device keeps a
///   counter the others must respect.
/// - `runner` says who wrote last, and decides nothing.
///
/// A device's own write reaches its own copy first and the record after, so what the device draws
/// never waits on iCloud: what is owed is kept (`keep`) before the copy is written, so a process
/// ended between the two still owes it, and is sent by passes run one at a time. A write owed
/// while a pass runs is seen by it, so the pass settles nothing it read before that write and goes
/// round again. A pass that leaves anything owed is followed by another after `retry`, where one
/// is given; otherwise the device's next write, launch or sign-in sends it.
///
/// `forget` ends a login: what it owed is dropped, and a pass in flight sends nothing after it,
/// the check made after the read each write is made over and before the write is sent.
@MainActor
public final class SurfaceWrites {
    /// What one attempt writes, made from the read it goes over.
    public enum Target: Equatable, Sendable {
        /// The record made this document and these images. `revision` is the writer's own for the
        /// slot, which the save takes when it is past the read's; otherwise the read's + 1.
        case save(document: String, images: [String: Data], revision: Int)
        /// The record cleared: a tombstone, when it holds a slot.
        case clear
        /// Nothing to write, and nothing owed: the record already says it, or the parts have
        /// nothing left to go on (the slot was cleared, the toggle is gone from its document).
        case settled
        /// Not now: something this device holds cannot be read whole just now, so nothing is sent
        /// in part, and the slot stays owed.
        case later
    }

    public typealias Compose = @MainActor (_ slot: String, _ owed: SurfaceOwed, _ read: SurfaceRecords.Read) -> Target

    /// Nil where the process cannot reach the records.
    private let records: @MainActor () -> SurfaceRecords?
    /// The device id saves are made as: provenance.
    public let runner: String
    private let ensureZone: @Sendable () async throws -> Void
    private let compose: Compose
    private let keep: @MainActor ([String: SurfaceOwed]) -> Void
    private let now: @MainActor () -> Date
    private let retry: Duration?
    /// Told each save that landed, with the revision the record took.
    private let saved: @MainActor (String, Int) -> Void

    /// Each waiting slot and what it owes.
    public private(set) var owed: [String: SurfaceOwed]
    /// Counts the logins ended (`forget`). A pass reads it at its start and before each write it
    /// sends, so that nothing it read before a login ended is written after it.
    private var logins = 0
    private var running: Task<Void, Never>?
    private var again = false
    private var retrying: Task<Void, Never>?
    /// Run at the end of each pass, before the loop decides whether to go round again: a suite's
    /// way into the moment a write can land between the last pass and the loop's end.
    public var afterPass: (@MainActor () -> Void)?

    public init(records: @escaping @MainActor () -> SurfaceRecords?, runner: String,
                ensureZone: @escaping @Sendable () async throws -> Void,
                compose: @escaping Compose,
                owed: [String: SurfaceOwed], keep: @escaping @MainActor ([String: SurfaceOwed]) -> Void,
                now: @escaping @MainActor () -> Date = { Date() }, retry: Duration? = nil,
                saved: @escaping @MainActor (String, Int) -> Void = { _, _ in }) {
        self.records = records
        self.runner = runner
        self.ensureZone = ensureZone
        self.compose = compose
        self.owed = owed
        self.keep = keep
        self.now = now
        self.retry = retry
        self.saved = saved
    }

    /// The slots whose record is behind this device's copy.
    public var pending: Set<String> { Set(owed.keys) }

    /// Owes `slot` its record `what`, over anything it owed already. Sends nothing: `flush` does.
    public func owe(_ what: SurfaceOwed, slot: String) {
        owed[slot] = owed[slot].map { $0.then(what) } ?? what
        keep(owed)
        // Seen by a pass in flight in this same job, so it settles nothing it read before this
        // write and goes round again.
        if running != nil { again = true }
    }

    /// A login ended: nothing it owed is sent, and a pass in flight sends nothing more.
    public func forget() {
        logins += 1
        owed = [:]
        keep(owed)
        if running != nil { again = true }
    }

    /// Sends what is owed, one pass at a time: a flush asked for while one runs makes it go round
    /// again, and waits for it. The loop lets go of `running` in the same turn as its last look at
    /// `again`, so a flush asked for after that look starts a pass of its own rather than waiting
    /// on one that has already ended.
    public func flush() async {
        if let running {
            again = true
            await running.value
            return
        }
        let task = Task { @MainActor in
            repeat {
                again = false
                await pass()
                afterPass?()
            } while again
            running = nil
            scheduleRetry()
        }
        running = task
        await task.value
    }

    private func scheduleRetry() {
        guard let retry, !owed.isEmpty, retrying == nil else { return }
        retrying = Task { @MainActor [weak self] in
            try? await Task.sleep(for: retry)
            guard let self, !Task.isCancelled else { return }
            self.retrying = nil
            await self.flush()
        }
    }

    private func pass() async {
        guard !owed.isEmpty, let records = records() else { return }
        let login = logins
        do {
            try await ensureZone()
        } catch {
            return
        }
        for (slot, what) in owed.sorted(by: { $0.key < $1.key }) {
            guard logins == login else { return }
            do {
                if try await write(slot, what, records, login: login) { settle(slot, what) }
            } catch {
                continue
            }
        }
    }

    /// The slot's record made what `what` asks over a fresh read, one compare-and-set at a time.
    /// Answers whether the slot owes nothing more.
    private func write(_ slot: String, _ what: SurfaceOwed, _ records: SurfaceRecords, login: Int) async throws -> Bool {
        for _ in 0..<3 {
            let read = try await records.read(slot: slot)
            // Made from the read and sent with nothing awaited between: the login is checked, and
            // the device's copy read, as the last steps before the write leaves.
            guard logins == login else { return true }
            do {
                switch compose(slot, what, read) {
                case .later:
                    return false
                case .settled:
                    return true
                case .clear:
                    try await records.clear(slot: slot, runner: runner, at: now(), over: read)
                    return true
                case .save(let document, let images, let own):
                    let revision = max(read.revision + 1, own)
                    try await records.save(SurfaceRecord(slot: slot, document: document, revision: revision, updated: now(),
                                                         runner: runner, images: images), over: read)
                    saved(slot, revision)
                    return true
                }
            } catch RecordDatabaseError.serverRecordChanged {
                // Another device wrote the slot since the read: read again, and made again over
                // what it wrote.
                continue
            }
        }
        return false
    }

    /// Takes `slot` off the waiting list, unless something owed it anew while this was on its way.
    private func settle(_ slot: String, _ what: SurfaceOwed) {
        guard !again, owed[slot] == what else { return }
        owed[slot] = nil
        keep(owed)
    }

    // MARK: Keeping what is owed

    /// What is owed as kept: JSON of each slot's `SurfaceOwed`. The earlier form, a slot's
    /// `save` or `delete`/`clear` as a string, is read too.
    public static func decode(_ data: Data?) -> [String: SurfaceOwed] {
        guard let data else { return [:] }
        if let owed = try? JSONDecoder().decode([String: SurfaceOwed].self, from: data) { return owed }
        if let earlier = try? JSONDecoder().decode([String: String].self, from: data) { return decode(earlier) }
        return [:]
    }

    /// The earlier form, a slot's `save`, or `delete` or `clear`, as a string.
    public static func decode(_ earlier: [String: String]) -> [String: SurfaceOwed] {
        earlier.compactMapValues { $0 == "save" ? .whole : ["delete", "clear"].contains($0) ? .clear : nil }
    }

    public static func encode(_ owed: [String: SurfaceOwed]) -> Data? {
        owed.isEmpty ? nil : try? JSONEncoder().encode(owed)
    }
}
