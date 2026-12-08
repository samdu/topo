import TopoCore
import TopoCoreTesting
import XCTest

@testable import Topo

/// The phone following the hub's `Surface` records into its own group (`PhoneSurfaces`, the
/// watch's `SurfaceCache` following `.hubs`): a hub's slot is kept under the phone's own revision,
/// the phone's own slots are never touched by a record, a write the phone has not yet saved
/// stands over the hub's record, and a sign-out keeps nothing a fetch read before it.
@MainActor
final class PhoneSurfacesTests: XCTestCase {
    private var folder: URL!
    private var store: SurfaceStore!
    private var database: InMemoryRecordDatabase!
    /// The device directory the hub check reads.
    private var directory: InMemoryRecordDatabase!
    private var defaults: UserDefaults!
    private var login: LoginLife!
    private var sync: SurfaceSync!
    private var signedIn = true
    private var reloads = 0

    /// The hub: a `Device` record of kind `mac`, under a name that is not a hub's, so only the
    /// directory can say so.
    nonisolated static let hub = "studio"

    static func document(_ words: String) -> String {
        #"{"version": 1, "families": {"default": {"kind": "text", "text": "\#(words)"}}}"#
    }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("phone-surfaces-\(UUID().uuidString)")
        store = SurfaceStore(folder: folder)
        database = InMemoryRecordDatabase()
        directory = InMemoryRecordDatabase()
        defaults = UserDefaults(suiteName: "phone-surfaces-\(UUID().uuidString)")!
        login = LoginLife()
        signedIn = true
        reloads = 0
        // Saves nothing: what it owes is all these suites ask of it.
        let store = store!
        sync = SurfaceSync(records: { nil }, ensureZone: {}, mayOwn: { true }, demoted: { _ in true }, isHub: { _ in false },
                           store: { store }, runner: "phone-1", defaults: defaults, login: login)
        _ = try await DeviceDirectory(database: directory).register(
            Device(id: DeviceID(Self.hub), name: "Studio", kind: .mac, publicKey: "k", registeredAt: Date(), seenAt: Date()))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func cache(isHub: (@MainActor (String) async throws -> Bool)? = nil) -> SurfaceCache {
        let directory = directory!
        var hubs = PhoneSurfaces.hubs(me: "phone-1", records: { directory }, sync: sync, login: login,
                                      signedIn: { [unowned self] in signedIn })
        if let isHub { hubs.isHub = isHub }
        return SurfaceCache(records: SurfaceRecords(database: database), store: store, defaults: defaults,
                            environment: .development, following: .hubs(hubs), changed: { [unowned self] in reloads += 1 })
    }

    private func saves(_ slot: String, _ words: String, runner: String = PhoneSurfacesTests.hub, revision: Int = 1,
                       images: [String: Data] = [:]) async throws {
        let surface = SurfaceRecord(slot: slot, document: Self.document(words), revision: revision, updated: Date(),
                                    runner: runner, images: images)
        let records = SurfaceRecords(database: database)
        try await records.save(surface, over: records.read(slot: slot))
    }

    private func clears(_ slot: String, runner: String = PhoneSurfacesTests.hub) async throws {
        let records = SurfaceRecords(database: database)
        try await records.clear(slot: slot, runner: runner, at: Date(), over: records.read(slot: slot))
    }

    /// The phone's own write of a slot, as `topo widget set` makes it.
    @discardableResult
    private func phoneWrites(_ slot: String, _ words: String) throws -> Int {
        try store.write(WidgetDocument.read(Self.document(words)).document, slot: slot)
    }

    /// Whether the slot's kept document says `words`, whatever its revision.
    private func says(_ slot: String, _ words: String) -> Bool {
        guard let kept = store.read(slot: slot)?.document else { return false }
        var expected = WidgetDocument.read(Self.document(words), from: .store).document
        expected.revision = kept.revision
        return kept == expected
    }

    /// The hub's record is drawn, with its images; the phone's own record and an earlier phone's
    /// leftover are not this follower's.
    func testTheHubsSlotIsKeptAndNoOtherRunnersIs() async throws {
        try phoneWrites("weather", "mine")
        try await saves("weather", "mine", runner: "phone-1")
        try await saves("tides", "left over", runner: "phone-0")
        try await saves("agenda", "standup at ten", images: ["sky": Data([0x89, 1])])
        let read = await cache().fetch()
        XCTAssertTrue(read)
        XCTAssertEqual(store.slots(), ["agenda", "weather"])
        XCTAssertTrue(says("agenda", "standup at ten"))
        XCTAssertTrue(says("weather", "mine"), "the phone's own slot was rewritten from its record")
        XCTAssertEqual(store.imageData(slot: "agenda", name: "sky"), Data([0x89, 1]))
        XCTAssertEqual(cache().followed, ["agenda"])
        XCTAssertEqual(reloads, 1)

        // Nothing moved: no write, no reload.
        await cache().fetch()
        XCTAssertEqual(reloads, 1)
    }

    /// The hub's counters are its own: its document is kept under a revision the phone gives,
    /// above every revision the slot had, so no revision is given twice and a tap is judged by
    /// the phone's.
    func testTheHubsDocumentIsKeptUnderThePhonesOwnRevision() async throws {
        let mine = try phoneWrites("agenda", "one")
        try phoneWrites("agenda", "two")
        try await saves("agenda", "from the hub", revision: 1)
        await cache().fetch()
        let kept = try XCTUnwrap(store.read(slot: "agenda")?.document)
        XCTAssertTrue(says("agenda", "from the hub"))
        XCTAssertGreaterThan(kept.revision, mine + 1, "the hub's revision was kept, or one the slot had")
        XCTAssertEqual(kept.revision, store.revision(slot: "agenda"))

        // The hub's next save is a new revision on the phone too.
        try await saves("agenda", "later", revision: 2)
        await cache().fetch()
        XCTAssertEqual(store.read(slot: "agenda")?.document.revision, kept.revision + 1)
    }

    /// A slot the hub clears goes from the phone; a tombstone over a slot the phone holds as its
    /// own leaves it, since the phone removes only what it follows.
    func testAHubsClearRemovesOnlyAFollowedSlot() async throws {
        try await saves("agenda", "standup")
        try phoneWrites("weather", "mine")
        try await saves("weather", "mine", runner: "phone-1")
        await cache().fetch()
        try await clears("agenda")
        try await clears("weather")
        await cache().fetch()
        XCTAssertEqual(store.slots(), ["weather"])
        XCTAssertTrue(says("weather", "mine"))
        XCTAssertEqual(cache().followed, [])
    }

    /// The phone and the hub both write a slot: the newer write is the slot's. A write of the
    /// phone's not yet on the record is the newer, and the hub's record waits for it; once the
    /// phone's own record is there the slot is the phone's again and followed no more. A hub's
    /// save after that is the newer, and the phone follows it again.
    func testTheNewerWriteOfTheSlotWins() async throws {
        try await saves("agenda", "hub one")
        sync.expect(slot: "agenda")
        try phoneWrites("agenda", "phone")
        await cache().fetch()
        XCTAssertTrue(says("agenda", "phone"), "a hub's record replaced a write the phone had not saved yet")
        XCTAssertEqual(cache().followed, [])

        // The phone's save lands over the hub's record: its own again.
        try await saves("agenda", "phone", runner: "phone-1")
        defaults.removeObject(forKey: SurfaceSync.pendingKey)
        await cache().fetch()
        XCTAssertTrue(says("agenda", "phone"))
        XCTAssertEqual(cache().followed, [])

        // The hub writes it after: the hub's.
        try await saves("agenda", "hub two")
        await cache().fetch()
        XCTAssertTrue(says("agenda", "hub two"))
        XCTAssertEqual(cache().followed, ["agenda"])

        // And the phone's own record over it hands it back, its file untouched by the record.
        try phoneWrites("agenda", "phone again")
        try await saves("agenda", "phone again", runner: "phone-1")
        await cache().fetch()
        XCTAssertEqual(cache().followed, [], "the phone's own record left the slot followed")
        try await clears("agenda", runner: "phone-1")
        try phoneWrites("agenda", "phone, after its clear")
        await cache().fetch()
        XCTAssertTrue(says("agenda", "phone, after its clear"), "the phone's own clear took a slot it holds")
    }

    /// A hub's record that waited on a write the phone owed, which the phone then dropped (a
    /// demotion drops what it owed): asked for by name at the next fetch, and kept then.
    func testARecordThatWaitedIsAskedForAgain() async throws {
        sync.expect(slot: "agenda")
        try await saves("agenda", "hub")
        await cache().fetch()
        XCTAssertNil(store.read(slot: "agenda"))
        defaults.removeObject(forKey: SurfaceSync.pendingKey)
        await cache().fetch()
        XCTAssertTrue(says("agenda", "hub"), "a record the feed had moved past was never taken")
    }

    /// A runner the directory cannot be asked about just now is neither kept nor dropped: asked
    /// for by name at the next fetch.
    func testAnUnansweredRunnerIsAskedForAgain() async throws {
        try await saves("agenda", "hub")
        var reachable = false
        let directory = directory!
        let follower = cache(isHub: { runner in
            guard reachable else { throw RecordDatabaseError.unavailable(underlying: URLError(.notConnectedToInternet)) }
            return try await DeviceDirectory(database: directory).isHub(DeviceID(runner))
        })
        await follower.fetch()
        XCTAssertEqual(store.slots(), [])
        reachable = true
        await follower.fetch()
        XCTAssertTrue(says("agenda", "hub"))
    }

    /// A feed read from the start (no token, or one CloudKit expired) drops a followed slot whose
    /// record a fetch by name finds gone, and never a slot of the phone's own it does not list.
    func testAWholeReadDropsOnlyAFollowedSlotGone() async throws {
        try await saves("agenda", "hub")
        try phoneWrites("weather", "mine, never saved")
        await cache().fetch()
        try await database.delete([SurfaceRecord.id(slot: "agenda")])
        await database.expireChangeTokens()
        await cache().fetch()
        XCTAssertEqual(store.slots(), ["weather"])
        XCTAssertEqual(cache().followed, [])
    }

    /// A sign-out while a fetch is out: the group was emptied and what is kept of it forgotten,
    /// and nothing the fetch read is written after it; the next login reads from the start.
    func testASignOutDuringAFetchKeepsNothing() async throws {
        PhoneSurfaces.install(login: login, defaults: defaults)
        try await saves("agenda", "hub")
        await cache().fetch()
        try await saves("lamp", "on")
        let follower = cache(isHub: { [unowned self] runner in
            login.end()
            signedIn = false
            try store.removeEverything()
            return runner == Self.hub
        })
        let read = await follower.fetch()
        XCTAssertFalse(read)
        XCTAssertEqual(store.slots(), [], "a fetch wrote a slot after the sign-out")
        XCTAssertNil(defaults.object(forKey: SurfaceCache.feedKey), "the token outlived the sign-out")
        XCTAssertEqual(cache().followed, [])

        // Signed out, nothing is fetched at all.
        await cache().fetch()
        XCTAssertEqual(store.slots(), [])
    }
}
