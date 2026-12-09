import Foundation
import TopoCore

/// The phone's writes to the slots' `Surface` records (TopoCore's `SurfaceWrites`), which is how
/// the watch, the hub and any other device get what the mind or the person did to a widget here.
///
/// A slot is the person's, not the phone's: the phone writes any slot, whoever wrote it last, and
/// another device's write is never refused or swept away. Every write `topo widget` or a toggle's
/// tap makes reaches the app group first and the record after, so the phone's own widgets never
/// wait on iCloud: what has not reached the record yet is kept in the defaults — outside
/// `Surfaces/`, which a sign-out empties — and tried again on the next write and whenever the
/// phone is signed in (at launch, after signing in); a slot waiting there is one `topo widget`
/// reports as behind, and one the follower leaves as it is (`PhoneSurfaces`). Each waiting slot
/// remembers what it owes: the slot as a whole (a `set`), parts of it laid on the record as it is
/// when the save is made (a toggle's state, an image), or a clear. A save is of the whole slot or
/// nothing: a document or an image that cannot be read just now leaves it owed, never a record
/// missing what the file holds.
///
/// Every write is a read and a compare-and-set on its change tag, read and made again when another
/// device wrote in between: the last writer wins, and nothing is written over a record its writer
/// has not read. That is what keeps a takeover safe with no device owning a slot: each write
/// reads the phone's role record after the slot's record, so a phone a takeover demoted writes
/// nothing over what the new primary wrote, even before it has noticed; its login ends with the
/// takeover (`LoginLife`), which drops what it owed; and a write of its that read the slot before
/// the new primary wrote it is refused for its tag.
///
/// A sign-out sends nothing more and clears no record: the slots are the person's, and the next
/// login's follower brings them back.
@MainActor
final class SurfaceSync {
    static let shared = SurfaceSync()

    let writes: SurfaceWrites

    /// What is owed, as `SurfaceWrites.encode` keeps it.
    static let owedKey = "topo.surfaces.owed"
    /// What an earlier build kept: a slot's `save` or `delete` (read once, into `owedKey`), and a
    /// list of clears, which is removed unread.
    static let pendingKey = "topo.surfaces.pending"
    static let forgetKey = "topo.surfaces.forget"

    /// Run at the end of each pass, before the loop decides whether to go round again.
    var afterPass: (@MainActor () -> Void)? {
        get { writes.afterPass }
        set { writes.afterPass = newValue }
    }

    init(records: @escaping @MainActor () -> SurfaceRecords? = { SurfaceRecords(database: AppRecords.database()) },
         ensureZone: @escaping @Sendable () async throws -> Void = AppRecords.ensureZone,
         store: @escaping @MainActor () -> SurfaceStore? = { SurfaceStore.shared() },
         runner: String = DeviceIdentity.current.rawValue, defaults: UserDefaults = .standard,
         login: LoginLife = .shared, now: @escaping @MainActor () -> Date = { Date() }) {
        var owed = SurfaceWrites.decode(defaults.data(forKey: Self.owedKey))
        if let earlier = defaults.dictionary(forKey: Self.pendingKey) as? [String: String] {
            owed.merge(SurfaceWrites.decode(earlier)) { kept, _ in kept }
        }
        writes = SurfaceWrites(
            records: records, runner: runner, ensureZone: ensureZone,
            // The phone's role record, read after each read of a slot: a phone a takeover demoted
            // writes nothing more, though its login has not ended yet.
            mayWrite: {
                guard let records = records() else { return false }
                return try await DeviceRole.read(DeviceID(runner), from: records.database)?.role != .viewer
            },
            compose: { slot, owed, read in
                // No group to read is nothing to send just now.
                store()?.target(slot: slot, owed: owed, over: read) ?? .later
            },
            owed: owed,
            keep: { owed in
                if let data = SurfaceWrites.encode(owed) { defaults.set(data, forKey: SurfaceSync.owedKey) } else { defaults.removeObject(forKey: SurfaceSync.owedKey) }
            },
            now: now,
            // The record's revision becomes the group's counter, so the phone's next write is the
            // slot's next.
            saved: { slot, revision in try? store()?.noteRevision(revision, slot: slot) })
        // Kept in the new form from here, and the earlier forms gone.
        if defaults.object(forKey: Self.pendingKey) != nil {
            if let data = SurfaceWrites.encode(owed) { defaults.set(data, forKey: Self.owedKey) }
            defaults.removeObject(forKey: Self.pendingKey)
        }
        defaults.removeObject(forKey: Self.forgetKey)
        login.onEnd { [weak self] in self?.forget() }
    }

    /// The slots whose record is behind the group.
    var pending: Set<String> { writes.pending }

    /// Each waiting slot and what it owes.
    var owed: [String: SurfaceOwed] { writes.owed }

    /// The slot is about to be written: its record is owed `what` before the write, so a process
    /// ended between the write and `changed` still owes it. Sends nothing now.
    func expect(slot: String, _ what: SurfaceOwed = .whole) throws {
        try writes.expect(what, slot: slot)
    }

    /// The write `expect` was told of was not made: the slot owes what it owed before.
    func unexpect(slot: String) {
        writes.unexpect(slot: slot)
    }

    /// The slot was set (`.whole`) or given an image, so its record is owed it. Answers at once;
    /// the record follows.
    func changed(slot: String, _ what: SurfaceOwed = .whole) {
        writes.owe(what, slot: slot)
        Task { await flush() }
    }

    /// A toggle of the slot is about to change state, by a tap or a run settling it: its record is
    /// owed that toggle's state, laid on the record's document as it is when the save is made, so
    /// a write another device made meanwhile keeps everything else. Owed before the write, in the
    /// same job, so no pass reads the group between them; sent after it.
    func toggled(slot: String, control: String) {
        writes.owe(.toggle(control), slot: slot)
        Task { await flush() }
    }

    /// The slot was cleared, so its record is owed a clear.
    func cleared(slot: String) {
        writes.owe(.clear, slot: slot)
        Task { await flush() }
    }

    /// A login ended: nothing it owed is sent, and no record is cleared.
    func forget() {
        writes.forget()
    }

    /// Sends what is owed, one pass at a time (`SurfaceWrites.flush`).
    func flush() async {
        await writes.flush()
    }
}
