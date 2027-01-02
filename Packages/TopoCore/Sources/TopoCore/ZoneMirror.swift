import Foundation

/// One page of a zone's change feed: what was saved and what was deleted since the token it was
/// asked from, the token to ask from next, and whether the feed has more to give now.
public struct ZoneFeedPage: Sendable {
    public var changed: [Record]
    public var deleted: [RecordID]
    public var token: Data
    public var moreComing: Bool

    public init(changed: [Record], deleted: [RecordID], token: Data, moreComing: Bool) {
        self.changed = changed
        self.deleted = deleted
        self.token = token
        self.moreComing = moreComing
    }
}

/// A zone as the process last read it, kept so that reading it again costs what changed and not
/// the whole of it: every record of every type, as a listing holds it (`TurnAttachment.listed`),
/// and the feed's token after the last page taken.
/// A read asks the feed from that token, folds the pages in, and answers from what it holds, so
/// it returns what a walk of the feed from the beginning would, as of the same moment.
///
/// Reads go one at a time, each asking the feed itself: a read begun after a save returns the
/// saved record, as a walk from the beginning does. A page is folded in whole or not at all, and
/// its token kept with it, so a read that fails partway leaves what earlier pages gave and the
/// next one carries on from there.
///
/// Given a file, the copy is kept there between launches, so a launch asks the feed from where
/// the last one stopped instead of from the beginning. The file holds the records, the token
/// they were read up to and whose zone they are (`owner`), written whole and atomically after a
/// read that changed anything, and every `keepEvery` of a long walk, so a process that ends
/// partway through one leaves the next to carry on from there; a file that is missing or unreadable is a walk from the
/// beginning, and one read that is not a copy, or is of another version or another owner, is
/// that and is removed. `forget()` removes it.
public actor ZoneMirror {
    public typealias Pull = @Sendable (_ since: Data?) async throws -> ZoneFeedPage

    /// What is kept on disk, and where: the file, and whose zone it is. A copy kept under one
    /// owner is refused and removed under another, never taken.
    public struct Store: Sendable {
        public var file: URL
        public var owner: Data
        public init(file: URL, owner: Data) {
            self.file = file
            self.owner = owner
        }
    }

    struct Kept: Codable {
        static let version = 1
        var version = Kept.version
        var owner: Data
        var token: Data
        var records: [Record]
    }

    private let pull: Pull
    private let store: Store?
    private let keepEvery: Duration
    private var records: [RecordID: Record] = [:]
    private var token: Data?
    private var last: Task<Void, any Error>?
    private var loaded = false
    /// How many reads have been asked for.
    private(set) var asked = 0
    /// Moved by `forget`: a read asked for before it pulls nothing, folds nothing in and keeps
    /// nothing after.
    private var forgotten = 0

    /// `pull` answers one page of the feed from a token, nil being the beginning, and throws
    /// `RecordChangesError.tokenExpired` when the store no longer answers from that token.
    public init(store: Store? = nil, keepEvery: Duration = .seconds(10), pull: @escaping Pull) {
        self.store = store
        self.keepEvery = keepEvery
        self.pull = pull
    }

    /// Forgets the zone, here and on disk: the next read walks the feed from the beginning, and a
    /// read asked for before this, under way or waiting its turn, throws `CancellationError`
    /// rather than bring back what was forgotten.
    public func forget() {
        forgotten += 1
        reset()
        loaded = true
        if let store { try? FileManager.default.removeItem(at: store.file) }
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let store, let data = try? Data(contentsOf: store.file) else { return }
        guard let kept = try? PropertyListDecoder().decode(Kept.self, from: data),
              kept.version == Kept.version, kept.owner == store.owner else {
            // Read and not this owner's: removed now, since a walk that changes nothing keeps
            // nothing over it.
            try? FileManager.default.removeItem(at: store.file)
            return
        }
        // A copy kept with an attachment's file in it is taken without the file.
        records = Dictionary(kept.records.map { ($0.id, TurnAttachment.listed($0)) }, uniquingKeysWith: { _, new in new })
        token = kept.token
        Perf.mark("zone.loaded records=\(records.count) bytes=\(data.count)")
    }

    private func keep() {
        guard let store, let token else { return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(Kept(owner: store.owner, token: token, records: Array(records.values))) else { return }
        try? FileManager.default.createDirectory(at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        #if os(macOS)
        try? data.write(to: store.file, options: .atomic)
        #else
        try? data.write(to: store.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #endif
        Perf.mark("zone.kept records=\(records.count) bytes=\(data.count)")
    }

    /// Every record of `type` in the zone now, in the order of their names.
    public func records(ofType type: String) async throws -> [Record] {
        let previous = last
        // Taken as the read is asked for: one queued behind another when the zone is forgotten
        // is a read of what was forgotten, however late it starts.
        let began = forgotten
        asked += 1
        let read = Task {
            _ = await previous?.result
            try await self.catchUp(began: began)
        }
        last = read
        try await read.value
        return records.values.filter { $0.type == type }.sorted { $0.id.name < $1.id.name }
    }

    private func reset() {
        records = [:]
        token = nil
    }

    private func catchUp(began: Int) async throws {
        guard began == forgotten else { throw CancellationError() }
        load()
        var changed = false
        defer { if changed, began == forgotten { keep() } }
        var more = true
        var kept = ContinuousClock.now
        while more {
            let page: ZoneFeedPage
            do {
                page = try await pull(token)
            } catch RecordChangesError.tokenExpired where token != nil {
                guard began == forgotten else { throw CancellationError() }
                reset()
                changed = true
                continue
            }
            // The zone was forgotten while the page was on its way: it is the page of a token
            // that is gone, and nothing of it is held or kept.
            guard began == forgotten else { throw CancellationError() }
            for record in page.changed { records[record.id] = TurnAttachment.listed(record) }
            for id in page.deleted { records[id] = nil }
            if !page.changed.isEmpty || !page.deleted.isEmpty { changed = true }
            token = page.token
            more = page.moreComing
            // The token has moved whether or not the page held anything, and is what is worth keeping.
            if more, ContinuousClock.now - kept >= keepEvery {
                keep()
                changed = true
                kept = .now
            }
        }
    }
}
