import Foundation
import TopoCore

/// The hub's side of the slots' `Surface` records (TopoCore's `SurfaceRecords`): the widgets the
/// mind on this Mac writes with `topo widget`, which reach the phone and the watch through the
/// records alone, since the hub draws none of its own (`docs/widgets.md`, *The record*).
///
/// A slot's record belongs to its `runner`, and the hub writes as itself (its `mac-…` device id):
/// it saves and clears only records that hold no slot or hold one it saved, and never touches one
/// another device saved, whatever that record holds. A save owed for a slot another device holds
/// waits, owed, until that device's record goes; a clear owed there is done, since nothing of the
/// hub's is on the slot. Every write is one compare-and-set on the change tag of a read taken for
/// it, read and judged again when refused, up to three times a pass; nothing is deleted, a clear
/// being a tombstone (`SurfaceRecords.clear`). The hub's revisions are its own, so a save never
/// writes over a later revision of the hub's own on the record (`SurfaceRecords.save`); one that
/// finds one stays owed, and the next `set` of the slot passes it.
///
/// What is owed is kept in a file beside the slots (`_owed.json`) before the write it is owed for,
/// so a hub ended between the two still owes it. A save sends the whole slot as its files are then
/// or nothing (`Snapshot`), and one owed for a slot whose document is gone clears the record. The
/// passes run one at a time; a write owed while a pass runs makes it go round again, and the pass
/// settles nothing it read before that write. A pass that leaves anything owed is followed by
/// another after `retry`, and one runs at the hub's launch.
@MainActor
public final class HubSurfaceSync {
    /// What a waiting slot owes its record.
    public enum Owed: String, Sendable {
        case save, clear
    }

    /// A slot's files as a save would send them.
    public enum Snapshot: Sendable {
        /// The document and every image it holds, each read whole.
        case record(SurfaceRecord)
        /// No document.
        case gone
        /// A document or an image there and not readable now: the save stays owed.
        case unreadable
    }

    public let records: SurfaceRecords
    /// The device id the hub saves as.
    public let runner: String
    private let ensureZone: @Sendable () async throws -> Void
    private let snapshot: @MainActor (String) -> Snapshot
    private let owedFile: URL
    private let now: @MainActor () -> Date
    private let retry: Duration?

    /// Each waiting slot and what it owes.
    public private(set) var owed: [String: Owed]
    /// The slots whose record another device holds, by that device's id, as the last read found
    /// them: a save there waits.
    public private(set) var held: [String: String] = [:]
    /// The slots whose record holds a later revision of the hub's own than the save owed, as the
    /// last read found them.
    public private(set) var newer: [String: Int] = [:]

    private var running: Task<Void, Never>?
    private var again = false
    private var retrying: Task<Void, Never>?
    /// Run at the end of each pass, before the loop decides whether to go round again: the suite's
    /// way into the moment a write can land between the last pass and the loop's end.
    var afterPass: (@MainActor () -> Void)?

    public init(records: SurfaceRecords, runner: String, owedFile: URL,
                ensureZone: @escaping @Sendable () async throws -> Void,
                snapshot: @escaping @MainActor (String) -> Snapshot,
                now: @escaping @MainActor () -> Date = { Date() }, retry: Duration? = .seconds(300)) {
        self.records = records
        self.runner = runner
        self.owedFile = owedFile
        self.ensureZone = ensureZone
        self.snapshot = snapshot
        self.now = now
        self.retry = retry
        let kept = (try? Data(contentsOf: owedFile)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        owed = kept.compactMapValues(Owed.init(rawValue:))
    }

    /// The slot is about to be written: its record is owed a save before the write, so a hub
    /// ended between the write and `changed` still owes it. Sends nothing now.
    public func expect(slot: String) {
        owe(.save, slot: slot)
    }

    /// The slot was set or given an image, so its record is owed a save.
    public func changed(slot: String) {
        owe(.save, slot: slot)
    }

    /// The slot was cleared, so its record is owed a clear.
    public func cleared(slot: String) {
        owe(.clear, slot: slot)
    }

    private func owe(_ what: Owed, slot: String) {
        owed[slot] = what
        keep()
        // Seen by a pass in flight in this same job, so it settles nothing it read before this
        // write and goes round again.
        if running != nil { again = true }
    }

    /// Sends what is owed, one pass at a time: a flush asked for while one runs makes it go round
    /// again, and waits for it. The loop lets go of `running` in the same turn as its last look at
    /// `again`, so a flush asked for after that look starts a pass of its own.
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
        guard !owed.isEmpty else { return }
        do {
            try await ensureZone()
        } catch {
            return
        }
        for (slot, what) in owed.sorted(by: { $0.key < $1.key }) {
            let target: SurfaceRecord?
            switch what {
            case .clear:
                target = nil
            case .save:
                switch snapshot(slot) {
                case .record(let surface): target = surface
                // The record mirrors the files, and the document is gone.
                case .gone: target = nil
                // Tried again at the next pass, never saved in part and never cleared.
                case .unreadable: continue
                }
            }
            do {
                if try await write(target, slot: slot) { settle(slot, what) }
            } catch {
                continue
            }
        }
    }

    /// The slot's record made `target` (cleared when nil), one compare-and-set at a time. Answers
    /// whether the slot owes nothing more.
    private func write(_ target: SurfaceRecord?, slot: String) async throws -> Bool {
        for _ in 0..<3 {
            let current = try await records.read(slot: slot)
            // Another device's record is never touched: a clear has nothing of the hub's to take
            // off the slot, and a save waits for that record to go.
            if current.holds, current.runner != runner {
                held[slot] = current.runner ?? "a record naming no device"
                newer[slot] = nil
                return target == nil
            }
            held[slot] = nil
            do {
                guard let target else {
                    try await records.clear(slot: slot, runner: runner, at: now(), over: current)
                    newer[slot] = nil
                    return true
                }
                if case .newerKept(let revision) = try await records.save(target, over: current) {
                    newer[slot] = revision
                    return false
                }
                newer[slot] = nil
                return true
            } catch RecordDatabaseError.serverRecordChanged {
                continue
            }
        }
        return false
    }

    /// Takes `slot` off the waiting list, unless something owed it anew while this was on its way.
    private func settle(_ slot: String, _ what: Owed) {
        guard !again, owed[slot] == what else { return }
        owed[slot] = nil
        held[slot] = nil
        newer[slot] = nil
        keep()
    }

    private func keep() {
        let file = owedFile
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if owed.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            } else {
                try JSONEncoder().encode(owed.mapValues(\.rawValue)).write(to: file, options: .atomic)
            }
        } catch {
            // Kept in memory for this launch; the next write tries the file again.
        }
    }
}
