#if os(iOS) || os(watchOS) || os(macOS)
import Foundation
#if os(iOS) || os(watchOS)
import TopoIdentity
#endif

/// A Live Activity's slot, as the store names it: where what its buttons do is kept, for a tap to
/// be looked up in as a widget's is. The extension draws the activity from its state alone; its
/// buttons carry this name and the state's revision. It outlives the activity, so a turn tapped as
/// the activity is taken down is still sent; the next start clears what no activity shows.
enum ActivitySlot {
    /// The `_` makes it a store file no widget slot can name.
    static let prefix = "_activity-"

    static func stored(_ slot: String) -> String { prefix + slot }

    /// The slot a store name holds, or nil when it is not an activity's.
    static func slot(stored name: String) -> String? {
        guard name.hasPrefix(prefix) else { return nil }
        let slot = String(name.dropFirst(prefix.count))
        return WidgetDocument.isSlot(slot) ? slot : nil
    }
}

/// The mind's widgets on disk: the `Surfaces` folder in the app group `group.zone.hexagon.topo`,
/// which the app writes and the widget extension reads. On the watch the same layout is kept in
/// the watch's own group, `group.zone.hexagon.topo.watch`, by the watch app from the slots'
/// records (`WatchSurfaces`), and read by the watch's extension. The hub keeps its copy of the
/// slots in the same layout, in `Surfaces` in its folder of Application Support, which only the
/// hub reads (`HubWidgetTool`). Each is a copy of the person's slots, kept in step with the slots'
/// `Surface` records (`SurfaceRecordFiles.swift`).
///
/// - `<slot>.json`, one document per slot, as the app kept it (`WidgetDocument.text`), and
///   `_default.json`, the app's own (`DefaultSurface`);
/// - `<slot>/<name>.png`, a slot's images, re-encoded by `topo widget image`;
/// - `_control-<slot>.json`, a control slot's document (`ControlDocument`), one for each of the
///   twelve while signed in;
/// - `_activity-<slot>.json`, what a tap on each button of the Live Activity in that slot does, as
///   a document that is never drawn (`ActivitySlot`);
/// - `_revisions.json`, the last revision given or kept for each slot, which outlives a slot's
///   clearing, and a sign-out as `_floor`, the highest, so no revision this device writes is
///   issued twice to any slot of any login and an old timeline's tap never matches a document
///   written since;
/// - `_pending.jsonl`, the turn taps the cue intent recorded and the app has not yet put on the
///   line (`WidgetCues`);
/// - `_outcomes.json`, the last run of each control of each slot, its revision and status, which
///   the failure mark is drawn from, so no number of other taps evicts a control's failure;
/// - `_taps.jsonl`, the last actions taken: time, slot, control, revision, kind and status, and
///   never an argument or a word a tool said;
/// - `_notice-taps.jsonl`, the last presses of a notice's buttons and its dismissals: time, notice,
///   button, kind and status, and never a title or a body (`NoticeTaps`);
/// - `_polls.json`, each polled slot's last fetch: its URL, when it was tried, how it ended, and
///   the document it last fetched whole with the reader's notes and when and from where it came
///   (`SlotPoll`). The phone's alone: the extension fetches, and the hub and the watch keep none;
/// - `_sizes.json`, the sizes WidgetKit has asked the phone's extension to draw each family at
///   (`keepSize`), which `topo widget preview` and the layout check lay a document out at.
///
/// Every write is one atomic replace under an `NSFileCoordinator` write, and every read is under a
/// coordinated read, so the extension never reads half a document. The files are
/// `completeUntilFirstUserAuthentication`: a lock-screen widget draws after the first unlock.
struct SurfaceStore: Sendable {
    #if os(watchOS)
    static let appGroup = TopoIdentity.current.watchAppGroup
    #elseif os(iOS)
    static let appGroup = TopoIdentity.current.appGroup
    #endif
    /// The placeable widget kind, `TopoSurface`, which `SurfaceReloader` reloads.
    static let kind = "TopoSurface"
    static let defaultSlot = "_default"
    static let tapsKept = 50

    let folder: URL

    init(folder: URL) {
        self.folder = folder
    }

    #if os(iOS) || os(watchOS)
    /// The app group's folder, or nil where the process has no app group (an unsigned build).
    static func shared() -> SurfaceStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
            .map { SurfaceStore(folder: $0.appendingPathComponent("Surfaces", isDirectory: true)) }
    }
    #endif

    /// A slot's document. A slot is `_default` or a name `WidgetDocument.isSlot` takes, and the
    /// store's own files all start `_`, which no slot the mind names can: a slot is never one of
    /// them, and never a path out of the folder.
    func url(slot: String) -> URL { folder.appendingPathComponent("\(slot).json") }

    static func isSlot(_ slot: String) -> Bool {
        slot == defaultSlot || WidgetDocument.isSlot(slot) || ActivitySlot.slot(stored: slot) != nil
    }
    func images(slot: String) -> URL { folder.appendingPathComponent(slot, isDirectory: true) }
    func image(slot: String, name: String) -> URL { images(slot: slot).appendingPathComponent("\(name).png") }
    var pendingURL: URL { folder.appendingPathComponent("_pending.jsonl") }
    var tapsURL: URL { folder.appendingPathComponent("_taps.jsonl") }
    var noticeTapsURL: URL { folder.appendingPathComponent("_notice-taps.jsonl") }
    var revisionsURL: URL { folder.appendingPathComponent("_revisions.json") }
    var outcomesURL: URL { folder.appendingPathComponent("_outcomes.json") }
    var pollsURL: URL { folder.appendingPathComponent("_polls.json") }
    var sizesURL: URL { folder.appendingPathComponent("_sizes.json") }

    // MARK: Coordination

    private func coordinatedRead(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &error) { url in
            data = try? Data(contentsOf: url)
        }
        return data
    }

    /// `change` is handed what is there now and answers what replaces it, all under one
    /// coordinated write: nil removes the file.
    @discardableResult
    private func coordinatedWrite(_ url: URL, _ change: (Data?) throws -> Data?) throws -> Bool {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var error: NSError?
        var thrown: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { url in
            do {
                // A file that is there and cannot be read fails the write rather than reading as none.
                let now = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                if let next = try change(now) {
                    try next.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                } else if now != nil {
                    try FileManager.default.removeItem(at: url)
                }
            } catch {
                thrown = error
            }
        }
        if let error { throw error }
        if let thrown { throw thrown }
        return true
    }

    // MARK: Documents

    /// The slot's kept document, read under a coordinated read. Nil is no file; a file the
    /// reader cannot take is a reading that says why.
    func read(slot: String) -> WidgetDocument.Reading? {
        guard Self.isSlot(slot), let data = coordinatedRead(url(slot: slot)) else { return nil }
        return WidgetDocument.read(String(decoding: data, as: UTF8.self), from: .store)
    }

    /// Keeps `document` as the slot's, under the next revision, and answers that revision. The
    /// next is past the revision the slot holds now too, which may be a record's that this copy
    /// follows (`keep(record:)`), so it is the slot's next on the record as well, unless another
    /// device writes first (`SurfaceWrites`).
    @discardableResult
    func write(_ document: WidgetDocument, slot: String) throws -> Int {
        guard WidgetDocument.isSlot(slot) else { throw CocoaError(.fileWriteInvalidFileName) }
        var kept = document
        kept.revision = try nextRevision(slot: slot, above: read(slot: slot)?.document.revision ?? 0)
        try changingSlot(slot) { _ in Data(kept.text.utf8) }
        return kept.revision
    }

    /// A document kept here at the revision it already carries: a slot's record, followed into
    /// this copy at the record's revision (`keep(record:)`).
    func keep(_ document: WidgetDocument, slot: String) throws {
        guard WidgetDocument.isSlot(slot) else { throw CocoaError(.fileWriteInvalidFileName) }
        try changingSlot(slot) { _ in Data(document.text.utf8) }
    }

    /// The slot's images made exactly `images`: each written, and any other taken away.
    func keepImages(_ images: [String: Data], slot: String) throws {
        for name in imageNames(slot: slot) where images[name] == nil {
            try coordinatedWrite(image(slot: slot, name: name)) { _ in nil }
        }
        for (name, png) in images.sorted(by: { $0.key < $1.key }) where WidgetDocument.isName(name) {
            if imageData(slot: slot, name: name) != png { try writeImage(png, slot: slot, name: name) }
        }
    }

    /// Keeps what the buttons of the activity in `slot` do (`ActivityLayout.taps`), and answers the
    /// revision their taps carry: the one they have, when nothing a tap does has changed, so a tap
    /// made as an update of the words lands is not stale, and otherwise the next. A `starting`
    /// activity's is always the next, so one that ended in the slot and is still shown runs
    /// nothing of it. With no `document`, an activity that draws no button, the slot's is taken
    /// away and there is no revision: a tap on an earlier drawing finds nothing to run.
    func writeButtons(_ document: WidgetDocument?, activity slot: String, starting: Bool) throws -> Int? {
        let name = ActivitySlot.stored(slot)
        let held = read(slot: name)?.document
        guard let document else {
            if held != nil { try coordinatedWrite(url(slot: name)) { _ in nil } }
            return nil
        }
        if !starting, let held, held.families == document.families { return held.revision }
        var kept = document
        kept.revision = try nextRevision(slot: name, above: held?.revision ?? 0)
        try coordinatedWrite(url(slot: name)) { _ in Data(kept.text.utf8) }
        return kept.revision
    }

    /// Puts back what the slot's buttons did before a start the system refused, at the revision they
    /// had, so an activity that ended there and is still shown keeps its taps.
    func restoreButtons(_ document: WidgetDocument?, activity slot: String) throws {
        try coordinatedWrite(url(slot: ActivitySlot.stored(slot))) { _ in document.map { Data($0.text.utf8) } }
    }

    /// Takes away the buttons of every activity not in `shown`.
    func removeButtons(except shown: Set<String>) throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names.filter({ $0.hasSuffix(".json") }).map({ String($0.dropLast(5)) }) {
            guard let slot = ActivitySlot.slot(stored: name), !shown.contains(slot) else { continue }
            try coordinatedWrite(url(slot: name)) { _ in nil }
        }
    }

    /// The app's own default, written whole. It keeps the revision it was first given in this
    /// login, so a tap on the default drawn a reply ago still lands, and a login's first takes the
    /// next, so a tap from an earlier login's default does not.
    @discardableResult
    func writeDefault(_ document: WidgetDocument) throws -> Int {
        var kept = document
        let current = read(slot: Self.defaultSlot).flatMap { $0.readable ? $0.document.revision : nil }
        kept.revision = try current ?? nextRevision(slot: Self.defaultSlot)
        try coordinatedWrite(url(slot: Self.defaultSlot)) { _ in Data(kept.text.utf8) }
        return kept.revision
    }

    /// A toggle's tap, handled: under one coordinated write, the slot's document, if still at
    /// `revision`, is kept with toggle `control` flipped, at the same revision, since what
    /// changed is its state and not its design. Answers the state it was in, or nil when the
    /// slot is at another revision or holds no such toggle. The state is the stored one, not the
    /// one the tapped entry drew, so two taps before a reload are on and then off.
    func flip(slot: String, control: String, revision: Int) throws -> Bool? {
        #if os(iOS)
        if let toggle = ControlSlot.slot(stored: slot) { return try setControl(nil, slot: toggle, revision: revision) }
        #endif
        var was: Bool?
        try setting(slot: slot, control: control, revision: revision) { was = $0; return !$0 }
        return was
    }

    /// Sets toggle `control` to `on`, whatever it is now: a cue's resolved state, set again as
    /// often as a drain is, or a run's confirmed state after one failed.
    func setOn(_ on: Bool, slot: String, control: String, revision: Int) throws {
        #if os(iOS)
        if let toggle = ControlSlot.slot(stored: slot) { _ = try setControl(on, slot: toggle, revision: revision); return }
        #endif
        try setting(slot: slot, control: control, revision: revision) { $0 == on ? nil : on }
    }

    /// `change` is handed the toggle's stored state and answers its new one, or nil to leave it.
    private func setting(slot: String, control: String, revision: Int, _ change: (Bool) -> Bool?) throws {
        guard Self.isSlot(slot) else { return }
        try coordinatedWrite(url(slot: slot)) { data in
            guard let data else { return nil }
            var document = WidgetDocument.read(String(decoding: data, as: UTF8.self), from: .store).document
            guard document.revision == revision, let toggle = document.controls[control], toggle.kind == .toggle,
                  let on = change(toggle.on) else { return data }
            document.families = document.families.mapValues { $0.settingOn(on, ofControl: control) }
            return Data(document.text.utf8)
        }
    }

    /// The slots the mind has written, by name: every document but the app's own.
    func slots() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }
            .map { String($0.dropLast(5)) }
            .filter(WidgetDocument.isSlot)
            .sorted()
    }

    /// What `topo widget set` said of the slot's document when it was set: the reader's notes
    /// and the controls judged only at the tap.
    func notes(slot: String) -> [String] {
        guard let data = coordinatedRead(notesURL(slot: slot)) else { return [] }
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    func writeNotes(_ notes: [String], slot: String) throws {
        try coordinatedWrite(notesURL(slot: slot)) { _ in notes.isEmpty ? nil : Data(notes.joined(separator: "\n").utf8) }
    }

    func notesURL(slot: String) -> URL { folder.appendingPathComponent("\(slot).notes") }

    /// Takes a slot away, its images, its notes and what its poll fetched with it.
    /// What the poll fetched goes first, so a removal stopped part-way never leaves it for a later
    /// slot of the same name to draw, and again with the document under one write, so a try
    /// marked between the two keeps nothing either.
    func remove(slot: String) throws {
        try forgetPoll(slot: slot)
        try changingSlot(slot) { _ in nil }
        try coordinatedWrite(notesURL(slot: slot)) { _ in nil }
        if FileManager.default.fileExists(atPath: images(slot: slot).path) {
            try FileManager.default.removeItem(at: images(slot: slot))
        }
    }

    // MARK: Polls

    /// A polled slot's last fetch, as `_polls.json` keeps it, with the document it last fetched
    /// whole: one file, so the document and the URL and the try it came from are written together.
    struct PollRecord: Codable, Equatable, Sendable {
        /// The URL last tried.
        var url: String
        /// When it was last tried, marked before the request is made.
        var attempted: Date
        /// How the last try ended: `ok`, or why it failed in a few fixed words (`URLFetch.Failure`'s,
        /// or the reader's); nil while it has not ended, or never did.
        var result: String?
        /// The document last fetched whole, as the app kept it, what the reader said of it, and
        /// when and from which URL it was fetched.
        var good: Date?
        var goodURL: String?
        var document: String?
        var notes: [String]?
        /// The slot's poll changed since the last try was marked: what that try fetches is not
        /// kept, and the next ask fetches again.
        var overtaken: Bool?

        static let ok = "ok"
    }

    func polls() -> [String: PollRecord] {
        guard let data = coordinatedRead(pollsURL) else { return [:] }
        return (try? JSONDecoder().decode([String: PollRecord].self, from: data)) ?? [:]
    }

    /// `change` is handed the records and changes them, under one coordinated write of
    /// `_polls.json`; a file that cannot be read is begun afresh, since it holds no counter, only
    /// what the next fetch says again.
    private func changingPolls(_ change: (inout [String: PollRecord]) throws -> Void) throws {
        try coordinatedWrite(pollsURL) { data in
            var records = data.flatMap { try? JSONDecoder().decode([String: PollRecord].self, from: $0) } ?? [:]
            try change(&records)
            return records.isEmpty ? nil : try JSONEncoder().encode(records)
        }
    }

    /// The slot's document changed by `change` (handed what is kept, answering what to keep, nil
    /// to take it away) inside the write of `_polls.json`, for every write that may change its
    /// poll (a toggle's flip, `setting`, changes none), so no try of the slot's poll is marked
    /// or kept between the two: a slot taken away, or written where none was, keeps no poll
    /// record, and a slot whose poll changed has its last try overtaken. `_polls.json` is always
    /// taken before a slot's document, never inside its write.
    private func changingSlot(_ slot: String, _ change: (Data?) throws -> Data?) throws {
        func poll(_ data: Data) -> WidgetPoll? { WidgetDocument.read(String(decoding: data, as: UTF8.self), from: .store).document.poll }
        try changingPolls { records in
            var (was, now): (Data?, Data?) = (nil, nil)
            try coordinatedWrite(url(slot: slot)) { data in
                was = data
                now = try change(data)
                return now
            }
            guard records[slot] != nil else { return }
            if let was, let now {
                if poll(was) != poll(now) { records[slot]?.overtaken = true }
            } else {
                records[slot] = nil
            }
        }
    }

    /// Marks a try of `url` for `slot` at `now`, before it is made, when the slot still polls `url`
    /// and one is due: none was made of this URL, the poll changed since the last, or the last was
    /// `every` minutes ago or more. Answers whether it marked
    /// one, so of two asks inside the interval one fetches and a try that never ended (the
    /// extension stopped mid-fetch) is not made again at every ask.
    func markPoll(slot: String, url: String, every: Int, at now: Date) throws -> Bool {
        var marked = false
        try changingPolls { records in
            guard read(slot: slot)?.document.poll?.url == url else { return }
            var record = records[slot] ?? PollRecord(url: url, attempted: .distantPast)
            let due = record.url != url || record.overtaken == true
                || now >= record.attempted.addingTimeInterval(TimeInterval(every * 60)) || now < record.attempted
            guard due else { return }
            record.url = url
            record.attempted = now
            record.result = nil
            record.overtaken = nil
            records[slot] = record
            marked = true
        }
        return marked
    }

    /// The try of `url` marked at `attempted` ended with `result`, when it is still the slot's last.
    func endPoll(slot: String, url: String, attempted: Date, result: String) throws {
        try changingPolls { records in
            guard var record = records[slot], record.url == url, record.attempted == attempted else { return }
            record.result = result
            records[slot] = record
        }
    }

    /// Keeps `document`, fetched from `url` by the try marked at `attempted`, as the slot's
    /// polled document, with `notes`, in the same write as its URL and time: only while that try
    /// is still the slot's last, no change of the poll overtook it, and the slot still polls `url`,
    /// all checked under the write, so a fetch a clear, a sign-out or another poll overtook keeps nothing, and a slow fetch landing
    /// after the poll moved away and back is not kept as the newer try's. Answers whether it was kept.
    func keepPolled(_ document: WidgetDocument, notes: [String], slot: String, url: String, attempted: Date) throws -> Bool {
        var kept = false
        try changingPolls { records in
            guard var record = records[slot], record.url == url, record.attempted == attempted,
                  record.overtaken != true,
                  read(slot: slot)?.document.poll?.url == url else { return }
            record.result = PollRecord.ok
            record.good = attempted
            record.goodURL = url
            record.document = document.text
            record.notes = notes
            records[slot] = record
            kept = true
        }
        return kept
    }

    /// The document the slot's poll of `url` last fetched, and when: nil when none was kept from
    /// that URL.
    func polled(slot: String, url: String) -> (document: WidgetDocument, fetched: Date)? {
        guard let record = polls()[slot], record.goodURL == url, let fetched = record.good, let text = record.document else { return nil }
        let reading = WidgetDocument.read(text, from: .store, polled: true)
        return reading.readable ? (reading.document, fetched) : nil
    }

    /// What the reader said of the slot's polled document.
    func polledNotes(slot: String) -> [String] { polls()[slot]?.notes ?? [] }

    /// The slot's poll record, and the document it kept, taken away.
    func forgetPoll(slot: String) throws {
        guard FileManager.default.fileExists(atPath: pollsURL.path) else { return }
        try changingPolls { $0[slot] = nil }
    }

    /// The slot's poll set to `poll`, or taken away with nil, on its document as it is, at its
    /// revision, under one coordinated write: what changed is where its drawing comes from, not
    /// its design, so a tap drawn at that revision still lands. Answers false when the slot holds
    /// no document this reader takes.
    func setPoll(_ poll: WidgetPoll?, slot: String) throws -> Bool {
        guard WidgetDocument.isSlot(slot) else { return false }
        var set = false
        try changingSlot(slot) { data in
            guard let data else { return nil }
            let reading = WidgetDocument.read(String(decoding: data, as: UTF8.self), from: .store)
            guard reading.readable else { return data }
            var document = reading.document
            document.poll = poll
            set = true
            return Data(document.text.utf8)
        }
        return set
    }

    // MARK: The sizes widgets are drawn at

    /// A size WidgetKit asked for a family at, in points, and when it last did.
    struct DrawnSize: Codable, Equatable {
        var width: Double
        var height: Double
        var seen: Date
    }

    /// A size not asked for in this long is another phone's (a restored backup) or another
    /// setting's, and is used no more; a write of its family's takes it away.
    static let sizeKept: TimeInterval = 14 * 24 * 60 * 60
    /// A size already kept is written again, for its time, no more often than this.
    static let sizeSeenEvery: TimeInterval = 24 * 60 * 60

    /// Keeps `size` as one WidgetKit draws `family` at. A phone may have more than one (a folding
    /// phone's screens), so each is kept. Answers whether anything was written.
    @discardableResult
    func keepSize(_ size: CGSize, family: WidgetFamilyName, now: Date) throws -> Bool {
        guard size.width > 0, size.height > 0 else { return false }
        func same(_ each: DrawnSize) -> Bool { each.width == size.width && each.height == size.height }
        if let kept = sizes()[family.rawValue]?.first(where: same), abs(now.timeIntervalSince(kept.seen)) < Self.sizeSeenEvery { return false }
        return try coordinatedWrite(sizesURL) { data in
            // A file that does not read is replaced: each size is told again as its widget is drawn.
            var all = data.flatMap { try? JSONDecoder().decode([String: [DrawnSize]].self, from: $0) } ?? [:]
            let others = (all[family.rawValue] ?? []).filter { !same($0) && abs(now.timeIntervalSince($0.seen)) < Self.sizeKept }
            all[family.rawValue] = others + [DrawnSize(width: size.width, height: size.height, seen: now)]
            return try JSONEncoder().encode(all)
        }
    }

    private func sizes() -> [String: [DrawnSize]] {
        coordinatedRead(sizesURL).flatMap { try? JSONDecoder().decode([String: [DrawnSize]].self, from: $0) } ?? [:]
    }

    /// The sizes each family is drawn at on this phone, the smallest first; a family WidgetKit has
    /// not asked for within `sizeKept` has none. A widget whose slot has no refresh is given
    /// a `.never` timeline (`SurfaceProvider.timeline`), so WidgetKit may not ask again for one that
    /// nothing changes: a family in `placed` keeps the sizes asked for within `sizeKept` of its
    /// newest. One out of date among them can only make the tile smaller, the smallest being used.
    func drawnSizes(now: Date, placed: Set<WidgetFamilyName>) -> [WidgetFamilyName: [CGSize]] {
        var found: [WidgetFamilyName: [CGSize]] = [:]
        for (name, all) in sizes() {
            guard let family = WidgetFamilyName(rawValue: name), let newest = all.map(\.seen).max() else { continue }
            let from = placed.contains(family) ? newest : now
            let sizes = all.filter { abs(from.timeIntervalSince($0.seen)) < Self.sizeKept }
            guard !sizes.isEmpty else { continue }
            found[family] = sizes.map { CGSize(width: $0.width, height: $0.height) }
                .sorted { ($0.width * $0.height, $0.width) < ($1.width * $1.height, $1.width) }
        }
        return found
    }

    /// Everything, the default and the pending taps included: what a sign-out leaves.
    /// Removes every slot, image, cue and tap, leaving the counters as their `_floor` alone. A
    /// counter file that cannot be read is left as it is, and writes go on failing closed.
    func removeEverything() throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name != revisionsURL.lastPathComponent && name != pollsURL.lastPathComponent {
            var error: NSError?
            var thrown: Error?
            NSFileCoordinator().coordinate(writingItemAt: folder.appendingPathComponent(name), options: .forDeleting, error: &error) { url in
                do { try FileManager.default.removeItem(at: url) } catch { thrown = error }
            }
            if let error { throw error }
            if let thrown { throw thrown }
        }
        // `_polls.json` goes after every slot, whether or not it was there when the folder was
        // listed: a try marked while its slot was still there may have made it since, and with
        // every slot gone no try is marked or kept again.
        if FileManager.default.fileExists(atPath: pollsURL.path) { try coordinatedWrite(pollsURL) { _ in nil } }
        guard names.contains(revisionsURL.lastPathComponent) else { return }
        try coordinatedWrite(revisionsURL) { data in
            guard let data, let revisions = try? JSONDecoder().decode([String: Int].self, from: data) else { return data }
            return try JSONEncoder().encode([Self.floor: revisions.values.max() ?? 0])
        }
    }

    // MARK: Controls (the phone's alone: the watch has no controls)

    #if os(iOS)

    /// A control slot's kept document, `slot` one of `ControlSlot.all`, read under a coordinated
    /// read. Nil is no file.
    func readControl(slot: String) -> ControlDocument.Reading? {
        guard ControlSlot.kind(of: slot) != nil, let data = coordinatedRead(url(slot: ControlSlot.stored(slot))) else { return nil }
        return ControlDocument.read(String(decoding: data, as: UTF8.self), slot: slot, from: .store)
    }

    /// Keeps `document` as the control slot's, under the next revision, and answers that revision.
    /// The revision counts under the slot's store name, above the same `_floor` as a widget's.
    @discardableResult
    func writeControl(_ document: ControlDocument, slot: String) throws -> Int {
        guard ControlSlot.kind(of: slot) == document.kind else { throw CocoaError(.fileWriteInvalidFileName) }
        var kept = document
        kept.revision = try nextRevision(slot: ControlSlot.stored(slot))
        try coordinatedWrite(url(slot: ControlSlot.stored(slot))) { _ in Data(kept.text.utf8) }
        return kept.revision
    }

    /// A control toggle's tap, handled: under one coordinated write, the slot's document, if still
    /// at `revision`, is kept with its state set to `on` — flipped when `on` is nil — at the same
    /// revision. Answers the state it was in, or nil when the slot is at another revision or is
    /// not a toggle. Control Center has drawn the new state by the time the tap is handled, so a
    /// toggle's tap carries the state asked for rather than flipping the stored one.
    func setControl(_ on: Bool?, slot: String, revision: Int) throws -> Bool? {
        guard ControlSlot.kind(of: slot) == .toggle else { return nil }
        var was: Bool?
        try coordinatedWrite(url(slot: ControlSlot.stored(slot))) { data in
            guard let data else { return nil }
            var document = ControlDocument.read(String(decoding: data, as: UTF8.self), slot: slot, from: .store).document
            guard document.revision == revision else { return data }
            was = document.on
            let next = on ?? !document.on
            guard next != document.on else { return data }
            document.on = next
            return Data(document.text.utf8)
        }
        return was
    }
    #endif

    /// The revision the document in `slot` — a widget's, the default, or a control's by its store
    /// name — is at now, or nil when it holds none.
    func heldRevision(slot: String) -> Int? {
        #if os(iOS)
        if let control = ControlSlot.slot(stored: slot) { return readControl(slot: control)?.document.revision }
        #endif
        return read(slot: slot)?.document.revision
    }

    // MARK: Revisions

    /// The slot's current revision, which a tap is judged against. Zero is a slot never written.
    func revision(slot: String) -> Int {
        guard let data = coordinatedRead(revisionsURL),
              let revisions = try? JSONDecoder().decode([String: Int].self, from: data) else { return 0 }
        return revisions[slot] ?? 0
    }

    /// The highest revision an earlier login gave, which every slot's next is above.
    static let floor = "_floor"

    /// Whether `revision` was given before the last sign-out, so a tap drawn with it is an earlier
    /// login's and is recorded nowhere.
    func isEarlierLogin(_ revision: Int) -> Bool {
        guard let data = coordinatedRead(revisionsURL),
              let revisions = try? JSONDecoder().decode([String: Int].self, from: data) else { return false }
        return revision <= revisions[Self.floor] ?? 0
    }

    /// The slot's counter made at least `revision`: one a record took, so this copy's next write
    /// is past it.
    func noteRevision(_ revision: Int, slot: String) throws {
        try coordinatedWrite(revisionsURL) { data in
            var revisions = try data.map { try JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
            guard revision > revisions[slot] ?? 0 else { return data }
            revisions[slot] = revision
            return try JSONEncoder().encode(revisions)
        }
    }

    private func nextRevision(slot: String, above: Int = 0) throws -> Int {
        var next = 0
        try coordinatedWrite(revisionsURL) { data in
            // A counter file that cannot be read is an error, never a fresh start: a counter
            // begun again issues a revision an old timeline already carries.
            var revisions = try data.map { try JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
            next = max(revisions[slot] ?? 0, revisions[Self.floor] ?? 0, above) + 1
            revisions[slot] = next
            return try JSONEncoder().encode(revisions)
        }
        return next
    }

    // MARK: Images

    func writeImage(_ png: Data, slot: String, name: String) throws {
        try FileManager.default.createDirectory(at: images(slot: slot), withIntermediateDirectories: true)
        try coordinatedWrite(image(slot: slot, name: name)) { _ in png }
    }

    func imageNames(slot: String) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: images(slot: slot).path)) ?? []
        return names.filter { $0.hasSuffix(".png") }.map { String($0.dropLast(4)) }.sorted()
    }

    func imageData(slot: String, name: String) -> Data? {
        coordinatedRead(image(slot: slot, name: name))
    }

    // MARK: Cues

    /// A `turn` tap, recorded by the cue intent under a nonce minted there. It names the control
    /// and takes no words from the tap: the turn's words are the slot's document's at that revision
    /// (`WidgetDocument.turn`), so nothing that can open a `topo://` URL can put words of its own
    /// in the person's name.
    struct Cue: Codable, Equatable, Sendable {
        var nonce: String
        var slot: String
        var id: String
        var revision: Int
        /// A toggle's new state as the tapped entry drew it; nil for a button or a link.
        var turningOn: Bool?
        var time: Date
        /// A toggle's new state as the app resolved it from the stored one, written before the
        /// toggle is set, so a drain after a crash sets and says the same state.
        var resolved: Bool?
        /// What a Live Activity's button says, read from its document as the tap was recorded, since
        /// the activity may be ended or its button changed before the drain. Nil for any other.
        var words: String?
    }

    func appendCue(_ cue: Cue) throws {
        try append(cue, to: pendingURL)
    }

    /// A turn control's tap, kept only when the slot's document is at the cue's revision now: a
    /// tap on a widget still drawn after a sign-out, or on an old timeline, is not kept for a
    /// drain, which could be the next login's. An activity's is kept with its words (`Cue.words`).
    /// Answers whether it was kept.
    func recordCue(_ cue: Cue) throws -> Bool {
        guard heldRevision(slot: cue.slot) == cue.revision else { return false }
        var cue = cue
        if ActivitySlot.slot(stored: cue.slot) != nil {
            cue.words = read(slot: cue.slot)?.document.turn(slot: cue.slot, control: cue.id, turningOn: nil)
        }
        try appendCue(cue)
        return true
    }

    func cues() -> [Cue] { lines(pendingURL) }

    /// Writes `resolved` into the pending cue under `nonce`.
    func resolveCue(nonce: String, _ resolved: Bool) throws {
        try coordinatedWrite(pendingURL) { data in
            Self.encode(Self.decode(Cue.self, data).map { cue in
                var cue = cue
                if cue.nonce == nonce { cue.resolved = resolved }
                return cue
            })
        }
    }

    /// Takes the cue under `nonce` off the pending list.
    func removeCue(nonce: String) throws {
        try coordinatedWrite(pendingURL) { data in
            let kept = Self.decode(Cue.self, data).filter { $0.nonce != nonce }
            return kept.isEmpty ? nil : Self.encode(kept)
        }
    }

    // MARK: Taps

    /// One action taken, as `topo widget taps` shows it: never an argument or a tool's words.
    struct Tap: Codable, Equatable, Sendable {
        var time: Date
        var slot: String
        var id: String
        var revision: Int
        var kind: String
        /// The call's exit status, `stale` for a tap on an old revision, `cued` for a turn.
        var status: String
        /// A control's request's HTTP status, when it answered one.
        var code: Int?
    }

    func appendTap(_ tap: Tap) throws {
        try appendKept(tap, to: tapsURL)
        // A stale tap is logged but says nothing of the control's last run, and a tap drawn from
        // an older revision never replaces the outcome of a newer one.
        guard ["run", "request"].contains(tap.kind), tap.status != "stale" else { return }
        try coordinatedWrite(outcomesURL) { data in
            var outcomes = data.flatMap { try? JSONDecoder().decode([String: [String: Outcome]].self, from: $0) } ?? [:]
            if let last = outcomes[tap.slot]?[tap.id], last.revision > tap.revision { return data }
            outcomes[tap.slot, default: [:]][tap.id] = Outcome(revision: tap.revision, status: tap.status)
            return try JSONEncoder().encode(outcomes)
        }
    }

    /// A control's last run: the revision it was tapped at and what it answered.
    struct Outcome: Codable, Equatable, Sendable {
        var revision: Int
        var status: String
    }

    func taps() -> [Tap] { lines(tapsURL) }

    /// One press of a notice's button, or its dismissal: never a title, a body or what a button
    /// does. It names no slot and moves no control's outcome.
    struct NoticeTap: Codable, Equatable, Sendable {
        var time: Date
        var notice: String
        /// The button pressed; nil for a dismissal.
        var button: String?
        /// `answer` for a button, `dismiss` for a swipe away.
        var kind: String
        var status: String
    }

    func appendNoticeTap(_ tap: NoticeTap) throws {
        try appendKept(tap, to: noticeTapsURL)
    }

    func noticeTaps() -> [NoticeTap] { lines(noticeTapsURL) }

    /// Appends to a ring of the last `tapsKept` lines.
    private func appendKept<T: Codable>(_ value: T, to url: URL) throws {
        try coordinatedWrite(url) { data in
            Self.encode(Array((Self.decode(T.self, data) + [value]).suffix(Self.tapsKept)))
        }
    }

    /// The controls of `slot` whose last tap at `revision` failed: a run that answered anything
    /// but 0.
    /// Read from each control's last outcome, not the taps' log, so a failure stands until that
    /// control runs again or the slot is written anew.
    func failed(slot: String, revision: Int) -> Set<String> {
        guard let data = coordinatedRead(outcomesURL),
              let outcomes = try? JSONDecoder().decode([String: [String: Outcome]].self, from: data) else { return [] }
        return Set((outcomes[slot] ?? [:]).filter { $0.value.revision == revision && !["0", "stale"].contains($0.value.status) }.keys)
    }

    // MARK: Lines

    private func append<T: Codable>(_ value: T, to url: URL) throws {
        try coordinatedWrite(url) { data in Self.encode(Self.decode(T.self, data) + [value]) }
    }

    private func lines<T: Codable>(_ url: URL) -> [T] {
        Self.decode(T.self, coordinatedRead(url))
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ data: Data?) -> [T] {
        guard let data else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(T.self, from: Data($0)) }
    }

    private static func encode<T: Encodable>(_ values: [T]) -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        var data = Data()
        for value in values {
            if let line = try? encoder.encode(value) { data.append(line); data.append(UInt8(ascii: "\n")) }
        }
        return data
    }
}
#endif
