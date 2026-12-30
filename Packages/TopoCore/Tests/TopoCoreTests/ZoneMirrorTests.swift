import Foundation
import Testing
@testable import TopoCore

/// A change feed held in memory: an append-only list of saves and deletions, answered a page at
/// a time from a token that is the position in it.
private actor Feed {
    enum Change { case saved(Record), deleted(RecordID) }
    private var changes: [Change] = []
    private var epoch = 0
    private(set) var pulls: [Int?] = []
    var pageSize = 2
    var failAt: Int?

    func save(_ type: String, _ name: String, v: Int64 = 1) {
        changes.append(.saved(Record(type: type, id: RecordID(name), fields: ["v": .int(v)])))
    }
    func save(_ record: Record) { changes.append(.saved(record)) }
    func delete(_ name: String) { changes.append(.deleted(RecordID(name))) }
    func expire() { epoch += 1 }
    func set(failAt: Int?) { self.failAt = failAt }

    func page(since token: Data?) throws -> ZoneFeedPage {
        var start = 0
        if let token {
            let parts = String(decoding: token, as: UTF8.self).split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2, parts[0] == epoch else { throw RecordChangesError.tokenExpired }
            start = parts[1]
        }
        pulls.append(token == nil ? nil : start)
        if let failAt, start >= failAt { throw RecordDatabaseError.unavailable(underlying: CancellationError()) }
        let end = min(start + pageSize, changes.count)
        var changed: [Record] = []
        var deleted: [RecordID] = []
        for change in changes[start..<end] {
            switch change {
            case .saved(let record): changed.append(record)
            case .deleted(let id): deleted.append(id)
            }
        }
        return ZoneFeedPage(changed: changed, deleted: deleted, token: Data("\(epoch):\(end)".utf8),
                            moreComing: end < changes.count)
    }
}

@Suite struct ZoneMirrorTests {
    private let feed = Feed()
    private var mirror: ZoneMirror { ZoneMirror { [feed] in try await feed.page(since: $0) } }

    @Test func theFirstReadWalksTheFeedAndKeepsToTheType() async throws {
        await feed.save("Turn", "b"); await feed.save("Note", "n"); await feed.save("Turn", "a")
        let read = try await mirror.records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a", "b"])
    }

    @Test func aLaterReadAsksOnlyFromWhereTheLastStopped() async throws {
        let mirror = mirror
        for name in ["a", "b", "c", "d", "e"] { await feed.save("Turn", name) }
        _ = try await mirror.records(ofType: "Turn")
        #expect(await feed.pulls == [nil, 2, 4])
        await feed.save("Turn", "f")
        let read = try await mirror.records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a", "b", "c", "d", "e", "f"])
        #expect(await feed.pulls == [nil, 2, 4, 5])
    }

    @Test func aTypeNotAskedForBeforeIsAnsweredFromTheSameWalk() async throws {
        let mirror = mirror
        await feed.save("Turn", "a"); await feed.save("Note", "n")
        _ = try await mirror.records(ofType: "Turn")
        let notes = try await mirror.records(ofType: "Note")
        #expect(notes.map(\.id.name) == ["n"])
        #expect(await feed.pulls == [nil, 2])
    }

    @Test func aSaveOverARecordAndADeletionAreFoldedIn() async throws {
        let mirror = mirror
        await feed.save("Turn", "a"); await feed.save("Turn", "b")
        _ = try await mirror.records(ofType: "Turn")
        await feed.save("Turn", "a", v: 2); await feed.delete("b")
        let read = try await mirror.records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a"])
        #expect(read.first?.int("v") == 2)
    }

    @Test func anExpiredTokenIsAWalkFromTheBeginning() async throws {
        let mirror = mirror
        await feed.save("Turn", "a"); await feed.save("Turn", "b")
        _ = try await mirror.records(ofType: "Turn")
        await feed.delete("b"); await feed.expire()
        let read = try await mirror.records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a"])
    }

    @Test func aReadThatFailsPartwayIsCarriedOnFromByTheNext() async throws {
        let mirror = mirror
        for name in ["a", "b", "c", "d"] { await feed.save("Turn", name) }
        await feed.set(failAt: 2)
        await #expect(throws: RecordDatabaseError.self) { try await mirror.records(ofType: "Turn") }
        await feed.set(failAt: nil)
        let read = try await mirror.records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a", "b", "c", "d"])
        #expect(await feed.pulls == [nil, 2, 2])
    }

    @Test func readsAtOnceEachSeeWhatWasSavedBeforeTheyBegan() async throws {
        let mirror = mirror
        for name in ["a", "b", "c"] { await feed.save("Turn", name) }
        async let first = mirror.records(ofType: "Turn")
        async let second = mirror.records(ofType: "Turn")
        let (one, two) = try await (first, second)
        #expect(one.count == 3 && two.count == 3)
        #expect(await feed.pulls.filter { $0 == nil }.count == 1)
    }

    // MARK: - Kept on disk

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zone-mirror-\(UUID().uuidString)/zone.plist")
    }

    private func mirror(at file: URL, owner: String = "sam") -> ZoneMirror {
        ZoneMirror(store: .init(file: file, owner: Data(owner.utf8))) { [feed] in try await feed.page(since: $0) }
    }

    @Test func aLaunchAfterAReadAsksOnlyFromWhereItStopped() async throws {
        let file = file()
        for name in ["a", "b", "c"] { await feed.save("Turn", name) }
        _ = try await mirror(at: file).records(ofType: "Turn")
        await feed.save("Turn", "d")
        let read = try await mirror(at: file).records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a", "b", "c", "d"])
        #expect(await feed.pulls == [nil, 2, 3])
    }

    // MARK: - An attachment's file

    private static let bytes = Data("the picture's own bytes, which no listing keeps".utf8)

    /// What a launch that ended partway through a walk leaves: the pages it had taken, and the
    /// token after them, though the last of them held nothing new.
    @Test func aWalkCutOffIsCarriedOnFromByTheNextLaunch() async throws {
        let file = file()
        defer { try? FileManager.default.removeItem(at: file) }
        for name in ["a", "b", "c", "d", "e", "f"] { await feed.save("Turn", name) }
        let gate = PullGate()
        let store = ZoneMirror.Store(file: file, owner: Data("sam".utf8))
        let cut = ZoneMirror(store: store, keepEvery: .zero) { [feed] token in
            if token == Data("0:4".utf8) { await gate.pass() }
            return try await feed.page(since: token)
        }
        await gate.hold()
        let reading = Task { try await cut.records(ofType: "Turn") }
        await gate.reached()
        // The first launch is still waiting for its last page: nothing it does after counts here.
        let read = try await mirror(at: file).records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a", "b", "c", "d", "e", "f"])
        #expect(await feed.pulls == [nil, 2, 4])
        await gate.open()
        _ = try await reading.value
    }

    private static func attachment(_ name: String) -> Record {
        Record(type: TurnAttachment.recordType, id: RecordID(name), fields: [
            "name": .string("chart.png"), "file": .assets([bytes]), "device": .string("mac"), "at": .date(Date()),
        ])
    }

    @Test func anAttachmentsFileIsNotKeptInMemoryOrOnDisk() async throws {
        let file = file()
        await feed.save(Self.attachment("reply-image/a"))
        await feed.save("Turn", "t")
        let read = try await mirror(at: file).records(ofType: TurnAttachment.recordType)
        #expect(read.map(\.id.name) == ["reply-image/a"])
        #expect(read[0].assets("file") == nil)
        #expect(read[0].string("name") == "chart.png" && read[0].string("device") == "mac" && read[0].date("at") != nil)
        let kept = try Data(contentsOf: file)
        #expect(kept.range(of: Self.bytes) == nil)
    }

    @Test func aCopyKeptWithAnAttachmentsFileIsReadWithoutIt() async throws {
        let file = file()
        await feed.save("Turn", "t")
        // A copy an earlier build kept, with the file in it, at the feed's end.
        let old = ZoneMirror.Kept(owner: Data("sam".utf8), token: Data("0:1".utf8), records: [Self.attachment("attachment/n")])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(old).write(to: file)
        let read = try await mirror(at: file).records(ofType: TurnAttachment.recordType)
        #expect(read.map(\.id.name) == ["attachment/n"])
        #expect(read[0].assets("file") == nil)
        // The next change to the zone writes the copy again, without the file.
        await feed.save("Turn", "u")
        _ = try await mirror(at: file).records(ofType: "Turn")
        #expect(try Data(contentsOf: file).range(of: Self.bytes) == nil)
    }

    @Test func aCopyKeptUnderAnotherOwnerIsNotRead() async throws {
        let file = file()
        await feed.save("Turn", "a")
        _ = try await mirror(at: file).records(ofType: "Turn")
        _ = try await mirror(at: file, owner: "someone else").records(ofType: "Turn")
        #expect(await feed.pulls == [nil, nil])
    }

    @Test func aCopyOfAnotherOwnerIsRemovedThoughTheWalkChangesNothing() async throws {
        let file = file()
        await feed.save("Turn", "a")
        _ = try await mirror(at: file).records(ofType: "Turn")
        let empty = Feed()
        let other = ZoneMirror(store: .init(file: file, owner: Data("someone else".utf8))) { try await empty.page(since: $0) }
        #expect(try await other.records(ofType: "Turn").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aFileThatIsNotACopyIsAWalkFromTheBeginning() async throws {
        let file = file()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: file)
        await feed.save("Turn", "a")
        let read = try await mirror(at: file).records(ofType: "Turn")
        #expect(read.map(\.id.name) == ["a"])
        #expect(await feed.pulls == [nil])
    }

    @Test func forgettingRemovesTheCopy() async throws {
        let file = file()
        await feed.save("Turn", "a")
        let mirror = mirror(at: file)
        _ = try await mirror.records(ofType: "Turn")
        #expect(FileManager.default.fileExists(atPath: file.path))
        await mirror.forget()
        #expect(!FileManager.default.fileExists(atPath: file.path))
        _ = try await mirror.records(ofType: "Turn")
        #expect(await feed.pulls == [nil, nil])
    }

    @Test func aReadUnderWayWhenTheZoneIsForgottenBringsNothingBack() async throws {
        let file = file()
        await feed.save("Turn", "a")
        let gate = PullGate()
        let feed = feed
        let mirror = ZoneMirror(store: .init(file: file, owner: Data("owner".utf8))) { token in
            let page = try await feed.page(since: token)
            await gate.pass()
            return page
        }
        await gate.hold()
        let reading = Task { try await mirror.records(ofType: "Turn") }
        await gate.reached()
        // A second read, asked for before the zone is forgotten and waiting behind the first.
        let queued = Task { try await mirror.records(ofType: "Turn") }
        while await mirror.asked < 2 { await Task.yield() }
        await mirror.forget()
        await gate.open()
        await #expect(throws: CancellationError.self) { _ = try await reading.value }
        await #expect(throws: CancellationError.self) { _ = try await queued.value }
        #expect(await feed.pulls == [nil])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        // The next read walks from the beginning and holds the whole zone.
        #expect(try await mirror.records(ofType: "Turn").map(\.id.name) == ["a"])
        #expect(await feed.pulls == [nil, nil])
    }

    @Test func anExpiredTokenFromACopyIsAWalkAndTheCopyIsReplaced() async throws {
        let file = file()
        await feed.save("Turn", "a"); await feed.save("Turn", "b")
        _ = try await mirror(at: file).records(ofType: "Turn")
        await feed.delete("b"); await feed.expire()
        #expect(try await mirror(at: file).records(ofType: "Turn").map(\.id.name) == ["a"])
        #expect(try await mirror(at: file).records(ofType: "Turn").map(\.id.name) == ["a"])
    }
}

/// Holds a pull after its page is fetched until the test lets it go.
private actor PullGate {
    private var held = false
    private var arrived: CheckedContinuation<Void, Never>?
    private var waiting: CheckedContinuation<Void, Never>?
    private var here = false

    func hold() { held = true }
    func pass() async {
        guard held else { return }
        here = true
        arrived?.resume()
        arrived = nil
        await withCheckedContinuation { waiting = $0 }
    }
    func reached() async {
        if here { return }
        await withCheckedContinuation { arrived = $0 }
    }
    func open() {
        held = false
        waiting?.resume()
        waiting = nil
    }
}
