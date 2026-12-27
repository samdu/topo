import TopoCore
import TopoCoreTesting
import TopoTools
import XCTest

@testable import Topo

/// Things (`docs/things.md`): what the memory's folders are read as, what a page may load, where
/// it may go and what it keeps, and where the two halves go on each screen.
@MainActor
final class ThingsTests: XCTestCase {
    private func texts(_ files: [String: String]) -> [VaultPath: String] {
        Dictionary(uniqueKeysWithValues: files.map { (VaultPath($0.key)!, $0.value) })
    }

    private func thing(_ files: [String: String], slug: String = "a") throws -> Thing {
        try XCTUnwrap(Thing.read(texts(Dictionary(uniqueKeysWithValues: files.map { ("things/\(slug)/\($0.key)", $0.value) }))).first)
    }

    private func defaults() -> UserDefaults {
        let name = "topo-things-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return UserDefaults(suiteName: name)!
    }

    // MARK: Reading

    func testAFolderWithAPageIsAThingAndOneWithAnAddressIsALivePage() throws {
        let read = Thing.read(texts(["things/packing/index.html": "<p>", "things/packing/thing.json": #"{"title": "Packing", "symbol": "suitcase"}"#,
                                     "things/map/thing.json": #"{"title": "Map", "url": "https://example.com/map/"}"#,
                                     "things/loose.md": "a note", "things/packing/deep/x.js": "1", "notes/a/index.html": "<p>"]))
        XCTAssertEqual(read.map(\.title), ["Map", "Packing"])
        XCTAssertEqual(read.map(\.trouble), [nil, nil])
        XCTAssertEqual(read[0].address?.absoluteString, "https://example.com/map/")
        XCTAssertEqual(read[1].symbol, "suitcase")
        XCTAssertEqual(Set(read[1].files.keys), ["index.html", "thing.json"])
    }

    func testAThingThatCannotBeShownSaysWhy() throws {
        XCTAssertNotNil(try thing(["thing.json": "{"]).trouble)
        XCTAssertNotNil(try thing(["thing.json": #"{"title": "No page"}"#]).trouble)
        for url in ["http://example.com", "file:///etc/passwd", "javascript:alert(1)", "https://", "topo-thing://b/"] {
            XCTAssertNotNil(try thing(["thing.json": #"{"url": "\#(url)"}"#]).trouble, url)
        }
        for slug in ["Big", "a b", "-a", "a-", "a.b", String(repeating: "a", count: 41)] {
            XCTAssertNotNil(try thing(["index.html": ""], slug: slug).trouble, slug)
        }
        XCTAssertNil(try thing(["index.html": ""], slug: "a-1").trouble)
    }

    // MARK: The page

    func testAPageIsServedItsOwnFilesAndNoOthers() throws {
        let thing = try thing(["index.html": "home", "app.js": "1"])
        func name(_ url: String) -> String? { ThingHost.file(for: URL(string: url)!, of: thing)?.name }
        XCTAssertEqual(name("topo-thing://a/"), "index.html")
        XCTAssertEqual(name("topo-thing://a/app.js?v=2"), "app.js")
        for url in ["topo-thing://b/", "topo-thing://a/../look.json", "topo-thing://a/%2e%2e/look.json", "topo-thing://a/data.json", "https://a/index.html"] {
            XCTAssertNil(name(url), url)
        }
    }

    func testAPageOfItsOwnGoesNowhereAndALivePageStaysOnItsHost() throws {
        let own = try thing(["index.html": ""])
        let live = try thing(["thing.json": #"{"url": "https://example.com/map/"}"#])
        func way(_ url: String, _ thing: Thing, main: Bool = true, link: Bool = false) -> ThingHost.Way {
            ThingHost.way(to: URL(string: url)!, of: thing, mainFrame: main, link: link)
        }
        XCTAssertEqual(way("topo-thing://a/", own), .stay)
        XCTAssertEqual(way("topo-thing://b/", own, link: true), .refuse)
        XCTAssertEqual(way("https://evil.example/?data", own), .refuse)
        XCTAssertEqual(way("https://evil.example/?data", own, main: false), .refuse)
        XCTAssertEqual(way("https://example.com/recipe", own, link: true), .ask)
        XCTAssertEqual(way("tel:123", own, link: true), .refuse)
        XCTAssertEqual(way("https://example.com/other", live), .stay)
        XCTAssertEqual(way("https://example.com:8443/", live), .refuse)
        XCTAssertEqual(way("http://example.com/", live), .refuse)
        XCTAssertEqual(way("https://elsewhere.example/", live, link: true), .ask)
    }

    func testOnlyJSONOfAKeepableSizeIsKept() {
        XCTAssertNil(ThingHost.refusal(of: #"{"a": [1, true, null]}"#))
        XCTAssertNil(ThingHost.refusal(of: "null"))
        XCTAssertNotNil(ThingHost.refusal(of: "{"))
        XCTAssertNotNil(ThingHost.refusal(of: "\"" + String(repeating: "a", count: Thing.dataBytes) + "\""))
    }

    // MARK: Keeping

    private func memory(_ directory: URL, signedIn: @escaping @Sendable () -> Bool = { true },
                        ensureZone: @escaping @Sendable () async throws -> Void = {}) -> Memory {
        Memory(directory: directory, store: MemoryStore(database: InMemoryRecordDatabase()), device: DeviceID("phone"),
               isSignedIn: signedIn, ensureZone: ensureZone, login: LoginLife())
    }

    private func folder(_ files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "topo-things-\(UUID().uuidString)", directoryHint: .isDirectory)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let vault = root.appending(path: "Vault", directoryHint: .isDirectory)
        for (path, text) in files {
            let url = vault.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return vault
    }

    private func data(in vault: URL) -> String? { try? String(contentsOf: vault.appending(path: "things/a/data.json"), encoding: .utf8) }

    /// Airplane mode: the store answers nothing, and the Thing is read, drawn and kept all the same.
    func testAThingIsReadAndKeptWithNoNetwork() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault, ensureZone: { throw URLError(.notConnectedToInternet) })
        await memory.sync()
        XCTAssertNotNil(memory.lastError)
        XCTAssertEqual(memory.things.map(\.slug), ["a"])
        memory.keep("[1]", for: "a")
        XCTAssertEqual(memory.things[0].files["data.json"], "[1]", "drawn before it is written")
        await memory.sync()
        XCTAssertEqual(data(in: vault), "[1]")
        memory.keep("[1,2]", for: "a")
        await memory.sync()
        XCTAssertEqual(data(in: vault), "[1,2]")
    }

    /// What the mind wrote since the page read it stands, and is what the page is handed.
    func testASaveNeverWritesOverAnEditThePageHasNotSeen() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let memory = memory(vault)
        await memory.sync()
        try Data("[9]".utf8).write(to: vault.appending(path: "things/a/data.json"))
        memory.keep("[1]", for: "a")
        await memory.sync()
        XCTAssertEqual(data(in: vault), "[9]")
        XCTAssertEqual(memory.things[0].files["data.json"], "[9]")
    }

    func testASignOutLeavesNoThingAndNothingToKeep() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault)
        await memory.sync()
        memory.forget()
        XCTAssertEqual(memory.things, [])
        memory.keep("[1]", for: "a")
        XCTAssertEqual(memory.things, [])
    }

    // MARK: The desk and the tool

    func testTheOneOpenOutlivesALaunchAndNotALogin() {
        let store = defaults()
        let login = LoginLife()
        let desk = ThingsDesk(defaults: store, login: login)
        desk.toChat(both: true)
        desk.show("a")
        XCTAssertTrue(desk.inFront)
        XCTAssertFalse(desk.putAway)
        let relaunched = ThingsDesk(defaults: store, login: LoginLife())
        XCTAssertEqual(relaunched.open, "a")
        XCTAssertFalse(relaunched.inFront, "a closed phone launches into the chat")
        login.runTeardowns()
        XCTAssertNil(desk.open)
        XCTAssertNil(ThingsDesk(defaults: store, login: LoginLife()).open)
    }

    func testTheToolShowsAThingAndSaysWhatIsWrongWithOne() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        let all = [try thing(["index.html": ""]), try thing(["thing.json": "{"], slug: "broken")]
        let tool = ThingTool(things: { all }, desk: desk)
        let shown = await tool.run(["show", "a"])
        XCTAssertEqual(shown.status, ToolReply.ok, shown.text)
        XCTAssertEqual(desk.open, "a")
        let broken = await tool.run(["show", "broken"])
        XCTAssertEqual(broken.status, ToolReply.failed)
        let missing = await tool.run(["show", "nope"])
        XCTAssertTrue(missing.text.contains("there are: a, broken"), missing.text)
        XCTAssertEqual(desk.open, "a", "a refusal opens nothing")
        let list = await tool.run(["list"])
        XCTAssertTrue(list.text.contains("broken\tbroken\tcannot be shown"), list.text)
        let misused = await tool.run([])
        XCTAssertEqual(misused.status, ToolReply.usage)
    }

    /// The hub's `topo thing show` is a call to this one.
    func testAHubMayCallIt() {
        XCTAssertTrue(RemoteCallRunner.allowed.contains("thing"))
    }

    /// All a Mac can do with it: name the Things and open one by its exact name. A path, inside
    /// `things/` or out of it, opens nothing, and there is no verb that writes or deletes.
    func testACallNamesAThingAndNeverAPath() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        let all = Thing.read(texts(["things/a/index.html": "", "look.json": "{}", "private/note.md": "secret"]))
        let tool = ThingTool(things: { all }, desk: desk)
        for name in ["../look.json", "private/note.md", "things/a", "a/", "a/index.html", "/home/topo", ".", "..", ""] {
            let reply = await tool.run(["show", name])
            XCTAssertEqual(reply.status, ToolReply.failed, name)
            XCTAssertNil(desk.open, name)
        }
        for verb in ["read", "write", "set", "delete", "remove"] {
            let reply = await tool.run([verb, "a"])
            XCTAssertEqual(reply.status, ToolReply.usage, verb)
        }
        let list = await tool.run(["list"])
        XCTAssertEqual(list.text, "a\ta\ta page of its own\n")
    }

    // MARK: The halves

    func testAnOpenDuoAndAnIPadHaveBothAndAClosedPhoneHasOne() {
        func plan(_ width: CGFloat, _ height: CGFloat, front: Bool = false, away: Bool = false) -> ThingsPlan {
            .plan(for: CGSize(width: width, height: height), inFront: front, putAway: away)
        }
        XCTAssertEqual(plan(951, 669), .beside)
        XCTAssertEqual(plan(669, 951), .stacked)
        XCTAssertEqual(plan(744, 1133), .beside)
        XCTAssertEqual(plan(1376, 1032), .beside)
        for closed in [(466.0, 678.0), (678.0, 466.0), (402.0, 874.0), (956.0, 440.0)] {
            XCTAssertEqual(plan(closed.0, closed.1), .chat, "\(closed)")
            XCTAssertEqual(plan(closed.0, closed.1, front: true), .things, "\(closed)")
        }
        XCTAssertEqual(plan(951, 669, away: true), .chat)
    }

    func testTheHalvesMeetAtTheCrease() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 600)
        let beside = ThingsPlan.beside.frames(in: bounds, fold: CGRect(x: 440, y: 0, width: 20, height: 600))
        XCTAssertEqual(beside.things.maxX, 440)
        XCTAssertEqual(beside.chat.minX, 460)
        XCTAssertEqual(beside.chat.maxX, 900)
        let stacked = ThingsPlan.stacked.frames(in: bounds, fold: CGRect(x: 440, y: 0, width: 20, height: 600))
        XCTAssertEqual(stacked.things.maxY, 300, "a crease the other way is not where these meet")
        XCTAssertEqual(ThingsPlan.chat.frames(in: bounds).chat, bounds)
    }
}
