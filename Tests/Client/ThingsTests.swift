import Network
import SwiftUI
import TopoCore
import TopoCoreTesting
import TopoTools
import WebKit
import XCTest
import os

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
        XCTAssertEqual(Set(read[1].files.keys), ["index.html", "thing.json", "deep/x.js"])
    }

    func testAThingThatCannotBeShownSaysWhy() throws {
        XCTAssertNotNil(try thing(["thing.json": "{"]).trouble)
        XCTAssertNotNil(try thing(["thing.json": #"{"title": "No page"}"#]).trouble)
        XCTAssertNil(try thing(["thing.json": #"{"url": "http://192.168.1.2:8123/"}"#]).trouble)
        for url in ["file:///etc/passwd", "javascript:alert(1)", "https://", "topo-thing://b/"] {
            XCTAssertNotNil(try thing(["thing.json": #"{"url": "\#(url)"}"#]).trouble, url)
        }
        for slug in ["Big", "a b", "-a", "a-", "a.b", String(repeating: "a", count: 41)] {
            XCTAssertNotNil(try thing(["index.html": ""], slug: slug).trouble, slug)
        }
        XCTAssertNil(try thing(["index.html": ""], slug: "a-1").trouble)
        XCTAssertNotNil(try thing(["index.html": "", "thing.json": #"{"url": 7}"#]).trouble)
        let marked = try thing(["index.html": "", "thing.json": #"{"title": "Packing", "symbol": 7}"#])
        XCTAssertNil(marked.trouble, "a mark that is no text costs the mark alone")
        XCTAssertEqual(marked.title, "Packing")
    }

    // MARK: The page

    func testAPageIsServedItsOwnFilesAndNoOthers() throws {
        let thing = try thing(["index.html": "home", "app.js": "1", "css/deep/a.css": "p {}"])
        func name(_ url: String) -> String? { ThingHost.file(for: URL(string: url)!, of: thing)?.name }
        XCTAssertEqual(name("topo-thing://a/"), "index.html")
        XCTAssertEqual(name("topo-thing://a/app.js?v=2"), "app.js")
        XCTAssertEqual(name("topo-thing://a/css/deep/a.css"), "css/deep/a.css")
        for url in ["topo-thing://b/", "topo-thing://a/../look.json", "topo-thing://a/%2e%2e/look.json", "topo-thing://a/data.json", "https://a/index.html"] {
            XCTAssertNil(name(url), url)
        }
    }

    func testAPageOfItsOwnStaysWhereItsBridgeIsAndALivePageGoesWhereItLeads() throws {
        let own = try thing(["index.html": ""])
        let live = try thing(["thing.json": #"{"url": "https://example.com/map/"}"#])
        func way(_ url: String, _ thing: Thing, main: Bool = true, link: Bool = false, window: Bool = false) -> ThingHost.Way {
            ThingHost.way(to: URL(string: url)!, of: thing, mainFrame: main, link: link, newWindow: window)
        }
        XCTAssertEqual(way("topo-thing://a/", own), .stay)
        for main in [true, false] { XCTAssertEqual(way("topo-thing://b/", own, main: main, link: true), .refuse) }
        XCTAssertEqual(way("https://example.com/", own), .refuse, "a script does not take the page away")
        for url in ["https://example.com/", "http://192.168.1.2:8123/", "about:blank"] { XCTAssertEqual(way(url, own, main: false), .stay, url) }
        for url in ["https://example.com/recipe", "http://example.com/", "mailto:a@example.com", "tel:123"] { XCTAssertEqual(way(url, own, link: true), .leave, url) }
        for url in ["topo://x", "file:///etc/hosts", "javascript:1"] { XCTAssertEqual(way(url, own, link: true), .refuse, url) }
        for url in ["https://example.com/other", "http://example.com/", "https://signin.example/"] {
            XCTAssertEqual(way(url, live), .stay, url)
            XCTAssertEqual(way(url, live, link: true), .stay, url)
        }
        XCTAssertEqual(way("https://example.com/other", live, link: true, window: true), .stay)
        XCTAssertEqual(way("https://elsewhere.example/", live, link: true, window: true), .leave)
        XCTAssertEqual(way("topo://x", live, link: true), .refuse)
        // Where apps.apple.com sends a phone.
        for thing in [own, live] {
            XCTAssertEqual(way("itms-appss://apps.apple.com/app/id1", thing, link: true), .leave)
            XCTAssertEqual(way("itms-appss://apps.apple.com/app/id1", thing), .refuse, "a script opens no App Store")
        }
    }

    func testOnlyJSONOfAKeepableSizeIsKept() {
        XCTAssertNil(ThingHost.refusal(of: #"{"a": [1, true, null]}"#))
        XCTAssertNil(ThingHost.refusal(of: "null"))
        XCTAssertNotNil(ThingHost.refusal(of: "{"))
        XCTAssertNotNil(ThingHost.refusal(of: "\"" + String(repeating: "a", count: Thing.dataBytes) + "\""))
    }

    // MARK: Keeping

    private func memory(_ directory: URL,
                        ensureZone: @escaping @Sendable () async throws -> Void = {}, login: LoginLife? = nil) -> Memory {
        Memory(directory: directory, store: MemoryStore(database: InMemoryRecordDatabase()), device: DeviceID("phone"),
               ensureZone: ensureZone, login: login ?? LoginLife())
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

    private func keep(_ text: String, over read: String?, in memory: Memory) async -> Memory.Kept {
        await withCheckedContinuation { answered in memory.keep(text, over: read, for: "a") { answered.resume(returning: $0) } }
    }

    /// Airplane mode: the store answers nothing, and the Thing is read, drawn and kept all the same.
    func testAThingIsReadAndKeptWithNoNetwork() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault, ensureZone: { throw URLError(.notConnectedToInternet) })
        await memory.sync()
        XCTAssertNotNil(memory.lastError)
        XCTAssertEqual(memory.things.map(\.slug), ["a"])
        let first = await keep("[1]", over: nil, in: memory)
        XCTAssertEqual(first, .kept)
        XCTAssertEqual(data(in: vault), "[1]", "kept is in the file, with no pass asked for")
        XCTAssertEqual(memory.things[0].files["data.json"], "[1]")
        let second = await keep("[1,2]", over: "[1]", in: memory)
        XCTAssertEqual(second, .kept)
        XCTAssertEqual(data(in: vault), "[1,2]")
    }

    func testTheShelfHasThePinnedFirstAndThenTheLastChanged() throws {
        func at(_ day: Double) -> Date { Date(timeIntervalSince1970: day * 86400) }
        let files = ["things/a/index.html": "", "things/b/index.html": "", "things/b/data.json": "[]", "things/c/index.html": "", "things/c/shelf.json": Thing.placed(pinned: false, archived: true),
                     "things/d/index.html": "", "things/d/shelf.json": Thing.placed(pinned: true, archived: false), "things/e/index.html": "", "things/e/shelf.json": #"{"pinned": true}"#]
        let days = ["things/a/index.html": 5.0, "things/b/index.html": 1, "things/b/data.json": 6, "things/c/index.html": 4, "things/c/shelf.json": 9,
                    "things/d/index.html": 2, "things/e/index.html": 5]
        let read = Thing.read(texts(files), changed: Dictionary(uniqueKeysWithValues: days.map { (VaultPath($0.key)!, at($0.value)) }))
        XCTAssertEqual(read.map(\.slug), ["d", "b", "a", "e", "c"])
        XCTAssertEqual(read.map(\.pinned), [true, false, false, false, false])
        XCTAssertEqual(read.map(\.archived), [false, false, false, false, true])
        XCTAssertEqual(read[4].changed, at(4), "its place on the shelf is no change to it")
        XCTAssertNil(read[4].source["shelf.json"], "nor a reason to load its page again")
    }

    /// Pinned and archived are in its folder, one leaves the other be, and each is on the shelf at once.
    func testAThingIsPinnedAndPutAway() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/b/index.html": "<p>", "things/b/shelf.json": #"{"books": 3}"#])
        let memory = memory(vault)
        await memory.sync()
        func a() -> Thing? { memory.things.first { $0.slug == "a" } }
        let source = a()?.source
        let pinned = await memory.place("a", pinned: true)
        XCTAssertTrue(pinned)
        XCTAssertEqual(memory.things.first?.slug, "a")
        let archived = await memory.place("a", archived: true)
        XCTAssertTrue(archived)
        XCTAssertEqual(a()?.pinned, true)
        XCTAssertEqual(a()?.archived, true)
        let back = await memory.place("a", archived: false)
        XCTAssertTrue(back)
        await memory.sync()
        XCTAssertEqual(a()?.archived, false)
        XCTAssertEqual(a()?.pinned, true)
        XCTAssertEqual(a()?.source, source)

        // Written over by another since it was read, that one's other half stands.
        try Data(Thing.placed(pinned: false, archived: true).utf8).write(to: vault.appending(path: "things/a/shelf.json"))
        let again = await memory.place("a", pinned: true)
        XCTAssertTrue(again)
        XCTAssertEqual(a()?.archived, true)

        let none = await memory.place("none", pinned: true), own = await memory.place("b", pinned: true)
        XCTAssertFalse(none)
        XCTAssertFalse(own, "the page's own file is written over")
        XCTAssertEqual(try String(contentsOf: vault.appending(path: "things/b/shelf.json"), encoding: .utf8), #"{"books": 3}"#)
    }

    /// Two devices placing one at once leave a copy, which is no reason to load its page again.
    func testACopyOfAPlaceIsNoneOfThePage() throws {
        let copy = "things/a/shelf (Conflicted copy phone 202612311200).json"
        let files = ["things/a/index.html": "", copy: Thing.placed(pinned: true, archived: false)]
        let read = try XCTUnwrap(Thing.read(texts(files), changed: [VaultPath(copy)!: Date()]).first)
        XCTAssertEqual(read.source, ["index.html": ""])
        XCTAssertNil(read.changed)
        XCTAssertFalse(read.pinned)
        let own = try XCTUnwrap(Thing.read(texts(["things/a/index.html": "", "things/a/shelf.json": "[1]"])).first)
        XCTAssertNotNil(own.source["shelf.json"], "a file of the page's own, drawn from like any other")
    }

    /// What a page saves moves it up at once, not when a sync has read it.
    func testASaveMovesAThingUpAtOnce() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/b/index.html": "<p>"])
        for (slug, ago) in [("a", 100.0), ("b", 200)] {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -ago)], ofItemAtPath: vault.appending(path: "things/\(slug)/index.html").path)
        }
        let memory = memory(vault)
        await memory.sync()
        XCTAssertEqual(memory.things.map(\.slug), ["a", "b"])
        memory.keep("[1]", over: nil, for: "b") { _ in }
        XCTAssertEqual(memory.things.map(\.slug), ["b", "a"])
    }

    /// A place asked for under a login that has ended is not written. Mutant: no look at the epoch.
    func testAPlaceIsNotWrittenAfterItsLogin() async throws {
        let vault = try folder(["things/a/index.html": "<p>"]), login = LoginLife()
        let memory = memory(vault, login: login)
        await memory.sync()
        memory.keep("[1]", over: nil, for: "a") { _ in }
        let placed = Task { await memory.place("a", pinned: true) }
        await Task.yield()
        login.end()
        let kept = await placed.value
        XCTAssertFalse(kept)
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.appending(path: "things/a/shelf.json").path))
    }

    func testTheToolPutsAThingInItsPlace() async throws {
        let one = try thing(["index.html": ""])
        nonisolated(unsafe) var did: [String] = []
        var tool = ThingTool(things: { [one] }, desk: ThingsDesk(defaults: defaults(), login: LoginLife()), agents: { _ in [] }, putBack: { _ in nil })
        tool.place = { slug, pinned, archived in did.append("\(slug) \(pinned.map(String.init) ?? "-") \(archived.map(String.init) ?? "-")"); return did.count < 5 }
        for what in ["pin", "unpin", "archive", "unarchive"] {
            let reply = await tool.run([what, "a"])
            XCTAssertEqual(reply.status, 0, what)
        }
        let refused = await tool.run(["pin", "a"]), none = await tool.run(["pin", "b"])
        XCTAssertNotEqual(refused.status, 0)
        XCTAssertNotEqual(none.status, 0)
        XCTAssertEqual(did, ["a true -", "a false -", "a - true", "a - false", "a true -"])
        XCTAssertNotNil(WidgetAction.run(["thing", "pin", "a"]).unlockReason, "a widget on the lock screen is anyone's to tap")
    }

    /// A page draws a picture from a folder of its own, is given its bytes, and is loaded again
    /// when the picture changes.
    func testAPageHasItsPicturesAndFolders() async throws {
        let vault = try folder(["things/a/index.html": "<script type=module src=js/a.js></script>", "things/a/js/a.js": "window.ran = true"])
        func picture(_ side: CGFloat) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: { let one = UIGraphicsImageRendererFormat(); one.scale = 1; return one }())
                .pngData { UIColor.red.setFill(); $0.fill(CGRect(x: 0, y: 0, width: side, height: side)) }
        }
        let url = vault.appending(path: "things/a/img/one.png")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try picture(7).write(to: url)
        let memory = memory(vault)
        await memory.sync()
        let thing = try XCTUnwrap(memory.things.first), host = ThingHost(thing)
        XCTAssertEqual(Array(thing.others.keys), ["img/one.png"])
        host.other = { await memory.file($0, of: $1) }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: host.configuration())
        web.navigationDelegate = host
        host.web = web
        let loaded = expectation(description: "loaded")
        host.failed = { if $0 == nil { loaded.fulfill() } }
        host.follow(thing, attempt: 0)
        await fulfillment(of: [loaded], timeout: 30)
        host.failed = { _ in }
        let drawn = try await web.callAsyncJavaScript("""
        const size = src => new Promise(done => { const i = new Image(); i.onload = () => done(i.naturalWidth); i.onerror = () => done(0); i.src = src; });
        const bytes = (await (await fetch('img/one.png')).arrayBuffer()).byteLength;
        return [await size('img/one.png'), await size('img/none.png'), bytes, window.ran === true].join(' ');
        """, arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(drawn, "7 0 \(picture(7).count) true")
        try picture(9).write(to: url)
        await memory.sync()
        XCTAssertNotEqual(memory.things.first?.source, thing.source, "a page is loaded again when its picture changes")
    }

    /// A picture written over an empty file of its name is the picture. Mutant: the text carried over.
    func testAFileThatStopsBeingTextIsNotServedAsItWas() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/one.png": ""]), memory = memory(vault)
        await memory.sync()
        XCTAssertEqual(memory.things.first?.files["one.png"], "")
        try Data([0x89, 0x50, 0x4E, 0x47, 0xFF]).write(to: vault.appending(path: "things/a/one.png"))
        await memory.sync()
        XCTAssertNil(memory.things.first?.files["one.png"])
        XCTAssertNotNil(memory.things.first?.others["one.png"])
    }

    /// Mutant: no limit on the reads.
    func testAPageHasFewFilesReadAtOnce() async throws {
        var thing = try thing(["index.html": "<p>"])
        thing.others = ["big.bin": "1"]
        let host = ThingHost(thing)
        var out = 0, most = 0, all = 0
        host.other = { @MainActor _, _ in
            (out, all) = (out + 1, all + 1)
            most = max(most, out)
            try? await Task.sleep(for: .milliseconds(20))
            out -= 1
            return Data([0xFF])
        }
        let web = try await opened(host)
        let read = try await run("return (await Promise.all(Array.from({length: 40}, (_, i) => fetch('big.bin?' + i).then(one => one.arrayBuffer())))).map(one => one.byteLength).join('')", in: web)
        XCTAssertEqual(read, String(repeating: "1", count: 40))
        XCTAssertEqual(most, ThingHost.readsTogether)
        // One the page has let go of is not read at all, but for those begun.
        let before = all
        _ = try await run("const stop = new AbortController(); const gone = Array.from({length: 40}, (_, i) => fetch('big.bin?' + i, {signal: stop.signal}).catch(() => 0)); await new Promise(done => setTimeout(done, 30)); stop.abort(); await Promise.all(gone); return ''", in: web)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertLessThan(all - before, 20)
    }

    func testAPagePlaysItsOwnSounds() async throws {
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let samples = 8000
        var wav = Data("RIFF".utf8) + little(UInt32(36 + samples * 2)) + Data("WAVEfmt ".utf8) + little(UInt32(16)) + little(UInt16(1)) + little(UInt16(1))
        wav += little(UInt32(8000)) + little(UInt32(16000)) + little(UInt16(2)) + little(UInt16(16)) + Data("data".utf8) + little(UInt32(samples * 2))
        wav += Data(repeating: 0xFF, count: samples * 2)
        var thing = try thing(["index.html": "<p>"])
        thing.others = ["one.wav": "1"]
        let host = ThingHost(thing)
        host.other = { _, _ in wav }
        let web = try await opened(host)
        // A page that is not on the screen loads no media.
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true }
        let load = "const a = document.createElement('video'); a.preload = 'auto'; document.body.append(a); const said = new Promise(done => { a.onloadedmetadata = () => done('loaded ' + a.duration); a.onerror = () => done('refused ' + a.error.code); setTimeout(() => done('nothing'), 10000); }); a.src = name; a.load(); return await said;"
        let sound = try await run("const name = 'one.wav'; " + load, in: web)
        XCTAssertEqual(sound, "loaded 1")
    }

    /// A pass can wait on iCloud for as long as iCloud likes, and a save does not wait with it.
    func testASaveIsInTheFileWhileAPassWaitsOnICloud() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let (gate, opened) = AsyncStream.makeStream(of: Void.self)
        let waiting = expectation(description: "the pass is waiting on iCloud")
        let memory = memory(vault, ensureZone: {
            waiting.fulfill()
            for await _ in gate {}
        })
        let pass = Task { await memory.sync() }
        await fulfillment(of: [waiting], timeout: 30)
        let kept = await keep("[0,1]", over: "[0]", in: memory)
        XCTAssertEqual(kept, .kept)
        XCTAssertEqual(data(in: vault), "[0,1]")
        opened.finish()
        await pass.value
        XCTAssertEqual(data(in: vault), "[0,1]")
        XCTAssertEqual(memory.things[0].files["data.json"], "[0,1]")
    }

    /// What the mind wrote since the page read it stands, and the page is told so and handed it.
    func testASaveNeverWritesOverAnEditThePageHasNotSeen() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let memory = memory(vault)
        await memory.sync()
        try Data("[9]".utf8).write(to: vault.appending(path: "things/a/data.json"))
        let unread = await keep("[1]", over: "[0]", in: memory)
        XCTAssertEqual(unread, .stands("[9]"))
        XCTAssertEqual(data(in: vault), "[9]")
        XCTAssertEqual(memory.things[0].files["data.json"], "[9]")
    }

    /// A save of what the page read changes nothing, and is still told of an edit it has not seen.
    func testASaveThatChangesNothingIsHeldAgainstTheFile() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let memory = memory(vault)
        await memory.sync()
        let same = await keep("[0]", over: "[0]", in: memory)
        XCTAssertEqual(same, .kept)
        try Data("[9]".utf8).write(to: vault.appending(path: "things/a/data.json"))
        let unread = await keep("[0]", over: "[0]", in: memory)
        XCTAssertEqual(unread, .stands("[9]"))
        XCTAssertEqual(data(in: vault), "[9]")
        XCTAssertEqual(memory.things[0].files["data.json"], "[9]")
    }

    /// The same where a pass has read the edit and the page has not had it yet.
    func testASaveFromAnOlderVersionThanAPassHasReadIsRefused() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let memory = memory(vault)
        await memory.sync()
        try Data("[9]".utf8).write(to: vault.appending(path: "things/a/data.json"))
        await memory.sync()
        let older = await keep("[0,1]", over: "[0]", in: memory)
        XCTAssertEqual(older, .stands("[9]"))
        let blind = await keep("[1]", over: nil, in: memory)
        XCTAssertEqual(blind, .stands("[9]"), "a page that has read nothing")
        XCTAssertEqual(data(in: vault), "[9]")
        let read = await keep("[9,1]", over: "[9]", in: memory)
        XCTAssertEqual(read, .kept)
        XCTAssertEqual(data(in: vault), "[9,1]")
    }

    /// Two ticks before either is written, on a Thing that has kept nothing yet and on one that has.
    func testSavesMadeTogetherAreAllKept() async throws {
        for before in [nil, "[0]"] {
            let vault = try folder(["things/a/index.html": "<p>"].merging(before.map { ["things/a/data.json": $0] } ?? [:]) { $1 })
            let memory = memory(vault)
            await memory.sync()
            let answered = expectation(description: "both are answered")
            answered.expectedFulfillmentCount = 2
            var answers: [Memory.Kept] = []
            memory.keep("[1]", over: before, for: "a") { answers.append($0); answered.fulfill() }
            memory.keep("[1,2]", over: "[1]", for: "a") { answers.append($0); answered.fulfill() }
            XCTAssertEqual(memory.things[0].files["data.json"], "[1,2]", "drawn before it is written")
            await fulfillment(of: [answered], timeout: 30)
            XCTAssertEqual(answers, [.kept, .kept])
            XCTAssertEqual(data(in: vault), "[1,2]", "over \(before ?? "nothing")")
        }
    }

    /// A folder that cannot take a save yet has it once it can, and the page hears only then.
    func testASaveTheFolderCannotTakeYetWaits() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault)
        await memory.sync()
        let inTheWay = vault.appending(path: "things/a/data.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: inTheWay.appending(path: "draft.md"))
        var answer: Memory.Kept?
        memory.keep("[1]", over: nil, for: "a") { answer = $0 }
        await memory.sync()
        XCTAssertNil(answer)
        XCTAssertEqual(memory.things[0].files["data.json"], "[1]", "still drawn")
        try FileManager.default.removeItem(at: inTheWay)
        await memory.sync()
        XCTAssertEqual(answer, .kept)
        XCTAssertEqual(data(in: vault), "[1]")
    }

    /// A file somebody took away is an edit like another, once a sync has shown it is no home the
    /// memory has only just moved to.
    func testASaveOverAFileThatHasGoneIsRefusedOnlyAfterASync() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let online = Flag()
        let memory = memory(vault, ensureZone: { if !online.isOn { throw URLError(.notConnectedToInternet) } })
        await memory.sync()
        try FileManager.default.removeItem(at: vault.appending(path: "things/a/data.json"))
        var answer: Memory.Kept?
        memory.keep("[0,1]", over: "[0]", for: "a") { answer = $0 }
        await memory.sync()
        XCTAssertNil(answer)
        online.isOn = true
        await memory.sync()
        XCTAssertEqual(answer, .stands(nil))
        XCTAssertNil(data(in: vault))
        XCTAssertNil(memory.things[0].files["data.json"])
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var isOn: Bool {
            get { lock.withLock { on } }
            set { lock.withLock { on = newValue } }
        }
    }

    func testASignOutLeavesNoThingAndNothingToKeep() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault)
        await memory.sync()
        var answer: Memory.Kept?
        memory.keep("[1]", over: nil, for: "a") { answer = $0 }
        memory.forget()
        XCTAssertEqual(memory.things, [])
        XCTAssertEqual(answer, .gone, "a page waiting to hear is told")
        let after = await keep("[1]", over: nil, in: memory)
        XCTAssertEqual(after, .gone)
        XCTAssertEqual(memory.things, [])
    }

    /// A sign-out moves the login's epoch and then waits for the turn it stops. A save written in
    /// that wait is in the file and says so, and the one after it is made from it.
    func testASaveWrittenWhileASignOutWaitsIsKept() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let login = LoginLife()
        let memory = memory(vault, login: login)
        await memory.sync()
        let answered = expectation(description: "the first is answered")
        var first: Memory.Kept?
        memory.keep("[1]", over: nil, for: "a") { first = $0; answered.fulfill() }
        await Task.yield()
        login.moveEpoch()
        await fulfillment(of: [answered], timeout: 30)
        XCTAssertEqual(first, .kept)
        let second = await keep("[1,2]", over: "[1]", in: memory)
        XCTAssertEqual(second, .kept)
        XCTAssertEqual(data(in: vault), "[1,2]")
    }

    /// A login's end lets go of the Things before any cue finds it gone. The save it catches
    /// waiting on another app's hold of the file is answered once and never written, and the next
    /// login's is its own.
    func testALoginsEndLetsGoOfTheThingsAndTheirSaves() async throws {
        let vault = try folder(["things/a/index.html": "<p>", "things/a/data.json": "[0]"])
        let login = LoginLife()
        let memory = memory(vault, login: login)
        await memory.sync()

        let file = vault.appending(path: "things/a/data.json"), held = Flag(), free = DispatchSemaphore(value: 0)
        let done = expectation(description: "the other app is done with the file")
        DispatchQueue.global().async {
            NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: nil) { _ in
                held.isOn = true
                free.wait()
            }
            done.fulfill()
        }
        for _ in 0..<200 where !held.isOn { try await Task.sleep(for: .milliseconds(10)) }
        var answers: [Memory.Kept] = []
        memory.keep("[1]", over: "[0]", for: "a") { answers.append($0) }
        // Long enough for a write nothing holds to have been made and answered.
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(answers, [], "the save is waiting")
        await SigningOut.midFlight(login, reached: { held.isOn && memory.things.first?.files["data.json"] == "[1]" }) { free.signal() }
        await fulfillment(of: [done], timeout: 30)
        XCTAssertEqual(answers, [.gone])
        XCTAssertEqual(memory.things, [])

        login.began()
        await memory.sync()
        XCTAssertEqual(data(in: vault), "[0]", "the ended login's save is not written")
        let next = await keep("[2]", over: "[0]", in: memory)
        XCTAssertEqual(next, .kept)
        XCTAssertEqual(data(in: vault), "[2]")
        XCTAssertEqual(answers, [.gone], "answered once")
    }

    /// The Things are the person's and not the login's: a device never signed in to Claude shows them,
    /// and one they signed out of does not until they sign in there again.
    func testThingsNeedNoClaudeLogin() async throws {
        let vault = try folder(["things/a/index.html": "<p>"])
        let memory = memory(vault)
        MemoryWake.follow(signedIn: false, memory: memory)
        defer { MemoryWake.remove() }
        await memory.sync()
        XCTAssertEqual(memory.things.map(\.slug), ["a"])
        memory.forget()
        await memory.sync()
        XCTAssertEqual(memory.things, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: vault.path))
    }

    /// A file iCloud Drive has taken off the device is not one the Thing has not got.
    func testAFileThatCannotBeReadIsNoMissingFile() throws {
        let page = VaultPath("things/a/index.html")!
        let read = try XCTUnwrap(Thing.read([:], unreadable: [page]).first)
        XCTAssertEqual(read.trouble, "some of its files are not on this device yet")
        XCTAssertNil(Thing.read([page: "<p>"], unreadable: [VaultPath("things/a/mark.png")!]).first?.trouble)
        XCTAssertTrue(try XCTUnwrap(Thing.read([VaultPath("things/a/app.js")!: "1"], unreadable: [page], others: [page: "9"]).first?.trouble).contains("is not text"))
        XCTAssertNotNil(Thing.read([page: "<p>"], unreadable: [VaultPath("things/a/data.json")!]).first?.trouble, "an empty page would be taken for one that has kept nothing")
    }

    // MARK: The page and its host

    private func opened(_ host: ThingHost) async throws -> WKWebView {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 300, height: 300), configuration: host.configuration())
        web.navigationDelegate = host
        host.web = web
        let loaded = expectation(description: "the page loaded")
        host.failed = { if $0 == nil { loaded.fulfill() } }
        host.follow(host.thing, attempt: 0)
        await fulfillment(of: [loaded], timeout: 30)
        host.failed = { _ in }
        return web
    }

    private func run(_ script: String, in web: WKWebView) async throws -> String? {
        try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? String
    }

    /// Each save goes with the text the page itself had last, whatever the app holds by then.
    func testASaveCarriesTheVersionThePageHadRead() async throws {
        let host = ThingHost(try thing(["index.html": "<p>", "data.json": "[0]"]))
        var saves: [[String?]] = []
        var answer = Memory.Kept.kept
        host.keep = { saves.append([$0, $1]); $2(answer) }
        let web = try await opened(host)
        _ = try await run("addEventListener('topo:data', event => { window.held = event.detail; })", in: web)
        _ = try await run("await topo.save([5])", in: web)
        XCTAssertEqual(saves, [["[5]", nil]], "a page that has loaded nothing has read nothing")
        host.follow(try thing(["index.html": "<p>", "data.json": "[0]"]), attempt: 0)
        let loaded = try await run("return JSON.stringify(await topo.load())", in: web)
        XCTAssertEqual(loaded, "[0]")
        saves = []
        _ = try await run("await Promise.all([topo.save([0,1]), topo.save([0,1,2])])", in: web)
        XCTAssertEqual(saves, [["[0,1]", "[0]"], ["[0,1,2]", "[0,1]"]])

        // A refused save: the page is told, and handed what stands.
        answer = .stands("[7]")
        saves = []
        let refused = try await run("""
        const handed = new Promise(done => addEventListener('topo:data', event => done(JSON.stringify(event.detail)), {once: true}));
        try { await topo.save([3]); return 'kept'; } catch { return await handed; }
        """, in: web)
        XCTAssertEqual(refused, "[7]")
        answer = .kept

        // A change from outside, and its going.
        _ = try await run("window.seen = []; addEventListener('topo:data', event => seen.push(event.detail))", in: web)
        host.follow(try thing(["index.html": "<p>", "data.json": "[9]"]), attempt: 0)
        saves = []
        _ = try await run("await topo.save([9,1])", in: web)
        XCTAssertEqual(saves, [["[9,1]", "[9]"]])
        host.follow(try thing(["index.html": "<p>"]), attempt: 0)
        let seen = try await run("return JSON.stringify(seen)", in: web)
        XCTAssertEqual(seen, "[[9],null]")

        // A file that is not JSON is one the page can put right, however it came by it.
        host.follow(try thing(["index.html": "<p>", "data.json": "{"]), attempt: 0)
        saves = []
        _ = try await run("await topo.save([1])", in: web)
        XCTAssertEqual(saves, [["[1]", "{"]])
        host.follow(try thing(["index.html": "<p>", "data.json": ""]), attempt: 0)
        saves = []
        let fresh = try await run("try { await topo.load(); return 'read'; } catch { await topo.save([2]); return 'mended'; }", in: web)
        XCTAssertEqual(fresh, "mended")
        XCTAssertEqual(saves, [["[2]", ""]])

        // A byte order mark is part of what the file holds, and no part of its value.
        host.follow(try thing(["index.html": "<p>", "data.json": "\u{FEFF}[4]"]), attempt: 0)
        let marked = try await run("return JSON.stringify(await topo.load())", in: web)
        XCTAssertEqual(marked, "[4]")
        saves = []
        _ = try await run("await topo.save([4,5])", in: web)
        XCTAssertEqual(saves, [["[4,5]", "\u{FEFF}[4]"]])
    }

    /// A page that does not take a change in is loaded again, so it cannot save over it.
    func testAPageThatDoesNotListenIsLoadedAgainOnAChange() async throws {
        let host = ThingHost(try thing(["index.html": "<p>", "data.json": "[0]"]))
        var saves: [[String?]] = []
        host.keep = { saves.append([$0, $1]); $2(.kept) }
        let web = try await opened(host)
        _ = try await run("await topo.load(); window.mark = 'first'", in: web)
        let again = expectation(description: "loaded again")
        host.failed = { if $0 == nil { again.fulfill() } }
        host.follow(try thing(["index.html": "<p>", "data.json": "[0,9]"]), attempt: 0)
        await fulfillment(of: [again], timeout: 30)
        let state = try await run("return typeof window.mark + JSON.stringify(await topo.load())", in: web)
        XCTAssertEqual(state, "undefined[0,9]")

        // One that listens and loads instead of looking at the event has taken it in.
        _ = try await run("window.mark = 'second'; addEventListener('topo:data', async () => { window.held = await topo.load(); })", in: web)
        host.follow(try thing(["index.html": "<p>", "data.json": "[5]"]), attempt: 0)
        _ = try await run("while (!window.held) await new Promise(done => setTimeout(done, 20)); await topo.save([5,6])", in: web)
        XCTAssertEqual(saves, [["[5,6]", "[5]"]])
        let kept = try await run("return window.mark", in: web)
        XCTAssertEqual(kept, "second")
    }

    /// A page that answers each hand with a save it has not looked before making is refused at a
    /// person's pace, which leaves its own load the time to finish and the next save to be kept.
    func testAPageThatSavesAtEveryRefusalIsHandedOnceASecond() async throws {
        let host = ThingHost(try thing(["index.html": "<p>", "data.json": "[0]"]))
        var saves = 0
        host.keep = { _, read, answer in
            saves += 1
            answer(read == "[9]" ? .kept : .stands("[9]"))
        }
        let web = try await opened(host)
        _ = try await run("""
        await topo.load();
        addEventListener('topo:data', () => {
          topo.load();
          topo.save([1]).then(() => { window.kept = 'kept'; }, () => {});
        });
        """, in: web)
        host.follow(try thing(["index.html": "<p>", "data.json": "[9]"]), attempt: 0)
        try await Task.sleep(for: .seconds(4))
        XCTAssertGreaterThan(saves, 1)
        XCTAssertLessThan(saves, 8)
        let kept = try await run("return window.kept", in: web)
        XCTAssertEqual(kept, "kept")
    }

    /// The hand that waits its second is dropped once the page has had a save kept: what it would
    /// bring is older than what the page has.
    func testAHandThatWaitedIsNotMadeOverASaveKeptSince() async throws {
        let host = ThingHost(try thing(["index.html": "<p>", "data.json": "[0]"]))
        var saves = 0
        host.keep = { _, _, answer in
            saves += 1
            answer(saves < 3 ? .stands("[9]") : .kept)
        }
        let web = try await opened(host)
        let handed = try await run("""
        let handed = 0;
        addEventListener('topo:data', (event) => { event.detail; handed += 1; });
        await topo.load();
        for (const value of [[1], [2]]) { try { await topo.save(value); } catch {} }
        await topo.save([9, 1]);
        await new Promise(done => setTimeout(done, 1800));
        return String(handed);
        """, in: web)
        XCTAssertEqual(saves, 3)
        XCTAssertEqual(handed, "1", "the first refusal's, and not the second's")
    }

    /// The same change made twice, with a save of the page's own between, is a change both times.
    func testAPageIsLoadedAgainWhenAChangeComesBack() async throws {
        let host = ThingHost(try thing(["index.html": "<p>", "data.json": "[0]"]))
        host.keep = { $2(.kept) }
        let web = try await opened(host)
        for round in 1...2 {
            _ = try await run("await topo.load(); await topo.save([\(round)]); window.mark = 'old'", in: web)
            let again = expectation(description: "loaded again, round \(round)")
            host.failed = { if $0 == nil { again.fulfill() } }
            host.follow(try thing(["index.html": "<p>", "data.json": "[]"]), attempt: 0)
            await fulfillment(of: [again], timeout: 30)
            host.failed = { _ in }
            let state = try await run("return typeof window.mark + JSON.stringify(await topo.load())", in: web)
            XCTAssertEqual(state, "undefined[]", "round \(round)")
        }
    }

    /// A page draws from an address off its own, plain `http` on the person's network included, and
    /// a frame it holds is not handed what the page itself is: to save, or to ask with a key.
    func testAPageUsesTheWebAndAFrameInItHasNoneOfItsBridge() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let framed = "<script>const told = (what) => parent.postMessage(what, '*');"
            + "const app = window.webkit?.messageHandlers?.topoSave;"
            + "if (!app) told('none ' + typeof topo); else app.postMessage({text: '[6]', read: null}).then(() => told('kept'), () => told('refused ' + typeof topo));</script>"
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let isScript = String(decoding: data ?? Data(), as: UTF8.self).hasPrefix("GET /drawn.js")
                let body = isScript ? "window.drawn = 'yes';" : framed
                let head = "HTTP/1.1 200 OK\r\nContent-Type: \(isScript ? "text/javascript" : "text/html")\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let ready = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.start(queue: .global())
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 10)
        let port = try XCTUnwrap(listener.port).rawValue
        let host = ThingHost(try thing(["index.html": "<p>"]))
        var saves = 0
        host.keep = { _, _, answer in saves += 1; answer(.kept) }
        let web = try await opened(host)
        let said = try await run("""
        const within = (made) => Promise.race([made, new Promise((_, no) => setTimeout(() => no(new Error('nothing came')), 15000))]);
        const script = document.createElement('script');
        script.src = 'http://127.0.0.1:\(port)/drawn.js';
        const drawn = new Promise((done, no) => { script.onload = done; script.onerror = () => no(new Error('the script was refused')); });
        document.head.append(script);
        await within(drawn);
        const told = new Promise(done => addEventListener('message', (event) => done(event.data), {once: true}));
        const frame = document.createElement('iframe');
        frame.src = 'http://127.0.0.1:\(port)/';
        document.body.append(frame);
        return window.drawn + ', ' + await within(told);
        """, in: web)
        XCTAssertEqual(said, "yes, refused undefined")
        XCTAssertEqual(saves, 0)
    }

    /// WebKit reports a script's own click as a link followed, and only a person's opens unasked.
    /// A label passes its click on, trusted on early iOS 26. Mutant: neither `isTrusted` nor the
    /// count looked at.
    func testALinkAScriptClicksIsNotTakenForATap() async throws {
        for to in ["https://x.example/", "tel:123"] {
            let page = "<script>setTimeout(() => { const a = document.createElement('a'); a.href = '\(to)'; document.body.append(a); document.querySelector('label').click(); a.click(); }, 800)</script><label><input type=checkbox></label>"
            for tap in [false, true] {
                let host = ThingHost(try thing(["index.html": page])), left = expectation(description: "left")
                var way: (URL, Bool)?
                host.leave = { url, tapped in way = (url, tapped); left.fulfill() }
                let web = try await opened(host)
                if tap { host.tapped() }
                await fulfillment(of: [left], timeout: 10)
                XCTAssertEqual(way?.0.absoluteString, to)
                XCTAssertEqual(way?.1, tap, to)
                withExtendedLifetime(web) {}
            }
        }
    }

    /// A live page that goes to an address an app claims goes there itself. Mutant: `.allow`.
    func testALivePageOpensNoAppByItsAddress() async throws {
        final class Asked: NSObject, WKNavigationDelegate {
            let host: ThingHost, went: XCTestExpectation
            var policy: WKNavigationActionPolicy?
            init(_ host: ThingHost, _ went: XCTestExpectation) { (self.host, self.went) = (host, went) }
            func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
                let policy = await host.webView(webView, decidePolicyFor: action)
                guard action.request.url?.host() == "apps.apple.com" else { return policy }
                if self.policy == nil { self.policy = policy; went.fulfill() }
                return .cancel
            }
        }
        let host = ThingHost(try thing(["thing.json": #"{"title": "Live", "url": "https://one.example/"}"#]))
        let asked = Asked(host, expectation(description: "went"))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        web.navigationDelegate = asked
        web.loadHTMLString("<script>setTimeout(() => { location.href = 'https://apps.apple.com/app/id1' }, 200)</script>", baseURL: URL(string: "https://one.example/"))
        await fulfillment(of: [asked.went], timeout: 10)
        XCTAssertEqual(asked.policy?.rawValue, WKNavigationActionPolicy.allow.rawValue + 2)
    }

    /// What a game or a chart is made with is there.
    func testAPageHasWhatAGameIsMadeWith() async throws {
        let web = try await opened(ThingHost(try thing(["index.html": "<p>"])))
        let kinds = try await run("""
        const module = await WebAssembly.compile(new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0]));
        return [document.createElement('canvas').getContext('webgl2') !== null, typeof AudioContext, typeof FileReader, module instanceof WebAssembly.Module].join(' ');
        """, in: web)
        XCTAssertEqual(kinds, "true function function true")
    }

    /// A page that saves before it has loaded and listens for nothing is refused, loaded again
    /// once, and left alone.
    func testAPageThatIsAlwaysRefusedIsNotLoadedForEver() async throws {
        let host = ThingHost(try thing(["index.html": "<script>topo.save({n: 1})</script>", "data.json": "[0]"]))
        var saves = 0
        host.keep = { _, _, answer in saves += 1; answer(.stands("[0]")) }
        // Held here, since the host does not keep it.
        let web = try await opened(host)
        try await Task.sleep(for: .seconds(3))
        XCTAssertEqual(saves, 2)
        let still = try await run("return document.readyState", in: web)
        XCTAssertEqual(still, "complete")
    }

    /// A sign-in on a live page is there when it is opened again and on the next one, and goes with
    /// the login; a page of the memory's own shares nothing.
    func testLivePagesShareOneSessionUntilTheLoginEnds() throws {
        let login = LoginLife()
        let session = ThingSession(login: login)
        func store(_ files: [String: String], _ slug: String) throws -> WKWebsiteDataStore {
            ThingHost(try thing(files, slug: slug), session: session).configuration().websiteDataStore
        }
        let live = ["thing.json": #"{"url": "https://example.com/"}"#]
        let first = try store(live, "a")
        XCTAssertFalse(first.isPersistent)
        XCTAssertTrue(try store(live, "a") === first)
        XCTAssertTrue(try store(live, "b") === first)
        XCTAssertFalse(try store(["index.html": ""], "c") === first)
        login.runTeardowns()
        XCTAssertFalse(try store(live, "a") === first)
    }

    /// A live page made into one of the memory's own is drawn by a web view that can serve it.
    func testAThingThatChangesKindHasAWebViewOfItsNewKind() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        desk.show("a")
        func view(_ files: [String: String]) throws -> ThingsView {
            ThingsView(things: [try thing(files)], desk: desk, keep: { _, _, _, answer in answer(.kept) }, toChat: {})
        }
        let host = UIHostingController(rootView: try view(["thing.json": #"{"url": "https://topo.invalid/"}"#]))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        func web(_ view: UIView) -> WKWebView? {
            (view as? WKWebView) ?? view.subviews.lazy.compactMap(web).first
        }
        func waited(_ found: () -> WKWebView?) async throws -> WKWebView {
            for _ in 0..<200 {
                if let web = found() { return web }
                try await Task.sleep(for: .milliseconds(50))
            }
            return try XCTUnwrap(found())
        }
        let live = try await waited { web(host.view) }
        host.rootView = try view(["index.html": "<p>", "data.json": "[4]"])
        let own = try await waited { web(host.view).flatMap { $0 !== live && $0.url?.scheme == ThingHost.scheme && !$0.isLoading ? $0 : nil } }
        let loaded = try await run("return JSON.stringify(await topo.load())", in: own)
        XCTAssertEqual(loaded, "[4]")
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
        let tool = ThingTool(things: { all }, desk: desk, agents: { _ in [] }, putBack: { _ in nil }, state: { .active })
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
        XCTAssertTrue(shown.text.contains("no AGENTS.md"), shown.text)
        XCTAssertTrue(list.text.contains("it has no AGENTS.md"), list.text)
        let misused = await tool.run([])
        XCTAssertEqual(misused.status, ToolReply.usage)
    }

    /// A turn answered with Topo in the background, or inactive as behind the lock: the reply does
    /// not say the Thing is open.
    func testAShowWithTopoOffTheScreenSaysSo() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        let all = [try thing(["index.html": ""])]
        for state in [UIApplication.State.background, .inactive] {
            let tool = ThingTool(things: { all }, desk: desk, agents: { _ in [] }, putBack: { _ in nil }, state: { state })
            for call in [["show", "a"], ["shelf"]] {
                let reply = await tool.run(call)
                XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
                XCTAssertTrue(reply.text.contains("not on the screen"), reply.text)
                XCTAssertFalse(reply.text.hasPrefix("open"), reply.text)
            }
        }
        let front = ThingTool(things: { all }, desk: desk, agents: { _ in [] }, putBack: { _ in nil }, state: { .active })
        let shown = await front.run(["show", "a"])
        XCTAssertTrue(shown.text.hasPrefix("open: "), shown.text)
        XCTAssertEqual(desk.open, "a")
    }

    /// The brief is for whoever works on the Thing: with one the tool asks for none, and writing it
    /// loads no page again.
    func testABriefIsReadByTheToolAndLoadsNothingAgain() async throws {
        let bare = try thing(["index.html": ""])
        let briefed = try thing(["index.html": "", "AGENTS.md": "What to pack."])
        XCTAssertEqual(bare.source, briefed.source)
        XCTAssertFalse(try thing(["index.html": "", "AGENTS.md": " \n"]).isBriefed)
        let tool = ThingTool(things: { [briefed] }, desk: ThingsDesk(defaults: defaults(), login: LoginLife()),
                             agents: { _ in [] }, putBack: { _ in nil })
        let list = await tool.run(["list"])
        XCTAssertFalse(list.text.contains("AGENTS.md"), list.text)
    }

    /// A brief iCloud has not brought is not one that is missing: the Thing opens, and nothing asks
    /// for another to be written over it.
    func testABriefThatIsAwayIsNotAskedForAgain() async throws {
        let page = VaultPath("things/a/index.html")!, brief = VaultPath("things/a/AGENTS.md")!
        let away = Thing.read([page: ""], unreadable: [brief])
        XCTAssertEqual(away.map(\.trouble), [nil])
        let tool = ThingTool(things: { away }, desk: ThingsDesk(defaults: defaults(), login: LoginLife()),
                             agents: { _ in [] }, putBack: { _ in nil }, state: { .active })
        for call in [["list"], ["show", "a"]] {
            let reply = await tool.run(call)
            XCTAssertEqual(reply.status, ToolReply.ok, reply.text)
            XCTAssertTrue(reply.text.contains("AGENTS.md is not on this device yet"), reply.text)
            XCTAssertFalse(reply.text.contains("has no"), reply.text)
        }
        XCTAssertFalse(Thing.read([page: "", brief: "What to pack."], unreadable: [brief])[0].briefIsAway)
    }

    // MARK: A hub's call

    /// `call` as `RemoteCallRunner` runs a hub's.
    private func fromAHub(_ tool: ThingTool, _ call: [String]) async -> ToolReply {
        await RemotePreview.$current.withValue(RemotePreview(call: "c", save: { _, _ in })) { await tool.run(call) }
    }

    /// Mutant: the guard in `ThingTool.run` gone, so a hub's call deletes a Thing or reads its agents.
    func testAHubMayShowAndPictureAThingAndNoMore() async throws {
        XCTAssertTrue(RemoteCallRunner.allowed.contains("thing"))
        XCTAssertEqual(Thing.fromAHub, ["show", "shelf", "draw", "look"])
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife()), one = try thing(["index.html": ""])
        let touched = OSAllocatedUnfairLock(initialState: 0)
        let touch: @Sendable () -> Void = { touched.withLock { $0 += 1 } }
        var tool = ThingTool(things: { [one] }, desk: desk, agents: { _ in touch(); return [] }, putBack: { _ in touch(); return nil }, state: { .active })
        tool.place = { _, _, _ in touch(); return true }
        for call in [["list"], ["pin", "a"], ["unpin", "a"], ["archive", "a"], ["unarchive", "a"], ["delete", "a"], ["agents", "a"], ["resume", "a", "x"], []] {
            let reply = await fromAHub(tool, call)
            XCTAssertEqual(reply.status, ToolReply.refused, "\(call): \(reply.text)")
        }
        XCTAssertEqual(touched.withLock { $0 }, 0)
        let shown = await fromAHub(tool, ["show", "a", "--version", one.version.description])
        XCTAssertTrue(shown.text.hasPrefix("open: "), shown.text)
        XCTAssertEqual(desk.open, "a")
        let shelf = await fromAHub(tool, ["shelf"])
        XCTAssertEqual(shelf.status, ToolReply.ok, shelf.text)
        XCTAssertNil(desk.open)
    }

    /// Mutants: the page as it was opened or drawn; the wait gone; one that has not come called missing.
    func testAHubsCallWaitsForWhatItHasJustWritten() async throws {
        let old = try thing(["index.html": "1"]), new = try thing(["index.html": "2"])
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        var here: [[Thing]] = [[], [old], [new]]
        var tool = ThingTool(things: { here.count > 1 ? here.removeFirst() : here[0] }, desk: desk, agents: { _ in [] }, putBack: { _ in nil }, state: { .active })
        tool.between = .milliseconds(1)
        let call = ["show", "a", "--version", new.version.description]
        let came = await fromAHub(tool, call)
        XCTAssertEqual(came.status, ToolReply.ok, came.text)
        XCTAssertEqual(desk.open, "a")
        desk.show(nil)
        tool.arrival = .milliseconds(20)
        for (left, words) in [([old], "as it was before your last change"), ([], "has not reached this device yet")] {
            here = [left]
            for what in ["show", "draw"] {
                let reply = await fromAHub(tool, [what] + call.dropFirst())
                XCTAssertEqual(reply.status, ToolReply.failed)
                XCTAssertTrue(reply.text.contains(words), reply.text)
            }
            XCTAssertNil(desk.open)
        }
        // What the page has kept since is no reason to wait.
        here = [[try thing(["index.html": "2", "data.json": "[1]"])]]
        let kept = await fromAHub(tool, call)
        XCTAssertEqual(kept.status, ToolReply.ok, kept.text)
        XCTAssertTrue(kept.text.contains("data.json is not the same here"), kept.text)
    }

    /// Mutant: the page they may be signed in to pictured for the Mac.
    func testAHubMayNotLookAtALivePage() async throws {
        let live = try thing(["thing.json": #"{"url": "https://example.com"}"#])
        let tool = ThingTool(things: { [live] }, desk: ThingsDesk(defaults: defaults(), login: LoginLife()), agents: { _ in [] }, putBack: { _ in nil })
        let reply = await fromAHub(tool, ["look", "a"])
        XCTAssertEqual(reply.status, ToolReply.refused, reply.text)
        XCTAssertTrue(reply.text.contains("live page"), reply.text)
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
        let crease = CGRect(x: 440, y: 0, width: 20, height: 600)
        let beside = ThingsPlan.beside.frames(in: bounds, fold: crease)
        XCTAssertEqual(beside.chat.maxX, 440, "the chat is on the left")
        XCTAssertEqual(beside.things.minX, 460)
        XCTAssertEqual(beside.things.maxX, 900)
        let swapped = ThingsPlan.beside.frames(in: bounds, fold: crease, chatFirst: false)
        XCTAssertEqual([swapped.things, swapped.chat], [beside.chat, beside.things])
        let upright = CGRect(x: 0, y: 0, width: 660, height: 900)
        let stacked = ThingsPlan.stacked.frames(in: upright, fold: CGRect(x: 320, y: 0, width: 20, height: 900))
        XCTAssertEqual(stacked.things.maxY, 450, "a crease the other way is not where these meet")
        XCTAssertEqual(stacked.chat.minY, 450, "the chat is below, whichever side it has")
        XCTAssertEqual(ThingsPlan.chat.frames(in: bounds).chat, bounds)
    }

    /// The system's strip holds the bar that touches it, so the chat's buttons go by the Things' bar
    /// exactly where the Things are between.
    func testTheChatsButtonsGoByTheThingsOnlyWhereTheyAreBetweenItAndTheStrip() {
        XCTAssertTrue(ThingsPlan.beside.chatIsApart(from: .trailing, chatFirst: true))
        XCTAssertFalse(ThingsPlan.beside.chatIsApart(from: .trailing, chatFirst: false))
        XCTAssertTrue(ThingsPlan.beside.chatIsApart(from: .leading, chatFirst: false))
        XCTAssertFalse(ThingsPlan.beside.chatIsApart(from: nil, chatFirst: true), "an iPad has no strip")
        for plan in [ThingsPlan.stacked, .chat, .things] { XCTAssertFalse(plan.chatIsApart(from: .trailing, chatFirst: true)) }
    }

    /// The Things' bar draws the chat's buttons where it is told to, the chat is told to leave them
    /// out of its own, and they go with the login.
    func testTheThingsBarHoldsTheChatsButtonsUntilTheLoginEnds() async throws {
        let login = LoginLife()
        let desk = ThingsDesk(defaults: defaults(), login: login)
        let strip = ChatStrip(login: login)
        strip.controls = ChatControls(readsAloud: true, model: "Opus", modelsOpen: false, setReadsAloud: { _ in },
                                      setModelsOpen: { _ in }, openSettings: {}, openDiagnostics: {})
        var told: Bool?
        struct Chat: View {
            var tell: (Bool) -> Void
            @Environment(\.chatBarIsInThings) private var apart
            var body: some View { Color.blue.onChange(of: apart, initial: true) { tell(apart) } }
        }
        let host = UIHostingController(rootView: ThingsBeside(desk: desk, controls: strip, strip: .trailing) { Chat { told = $0 } }
            .environment(memory(try folder([:]))))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 700)
        defer { window.isHidden = true }
        func bar(_ view: UIView) -> UINavigationBar? {
            (view as? UINavigationBar) ?? view.subviews.lazy.compactMap(bar).first
        }
        /// The titles in the only bar there is, the Things'.
        func titles() -> Set<String> {
            window.layoutIfNeeded()
            return Set(bar(host.view)?.topItem?.trailingItemGroups.flatMap(\.barButtonItems).compactMap(\.title) ?? [])
        }
        let own: Set = ["Show chat"], all = own.union(["Mute replies", "Model", "Settings"])
        await settle("the chat's buttons in the bar") { titles() == all }
        XCTAssertEqual(titles(), all)
        XCTAssertEqual(told, true)

        desk.chatFirst = false
        await settle("the chat's buttons gone from the bar") { titles() == own }
        XCTAssertEqual(titles(), own, "the chat's own bar touches the strip")
        XCTAssertEqual(told, false)

        desk.chatFirst = true
        await settle("the chat's buttons back in the bar") { titles() == all }
        XCTAssertEqual(titles(), all)
        login.runTeardowns()
        XCTAssertNil(strip.controls)
        await settle("the chat's buttons gone with the login") { titles() == own }
        XCTAssertEqual(titles(), own)
    }

    func testTheBoundaryGoesWhereItIsPutAndLeavesEachItsLeast() throws {
        let bounds = CGRect(x: 10, y: 0, width: 900, height: 700)
        let crease = CGRect(x: 450, y: 0, width: 20, height: 700)
        for chatFirst in [true, false] {
            func put(_ place: CGFloat) -> (things: CGRect, chat: CGRect) {
                let share = ThingsPlan.beside.share(at: place, in: bounds, fold: crease, chatFirst: chatFirst)
                return ThingsPlan.beside.frames(in: bounds, fold: crease, chatFirst: chatFirst, share: share)
            }
            let moved = put(400)
            XCTAssertEqual(chatFirst ? moved.chat.maxX : moved.things.maxX, 400, accuracy: 0.01)
            XCTAssertEqual(moved.chat.width + moved.things.width, 900, accuracy: 0.01)
            for end in [CGFloat(-50), 2000] {
                let (things, chat) = put(end)
                XCTAssertEqual((end < 0) == chatFirst ? chat.width : things.width, 320, accuracy: 0.01, "\(end)")
                XCTAssertEqual(things.width + chat.width, 900, accuracy: 0.01)
            }
        }
        XCTAssertNil(ThingsPlan.beside.share(at: 470, in: bounds, fold: crease), "let go near the crease, it is on it")
        // A crease too near one end leaves neither half under its least, at rest or let go beside it.
        for (near, chatFirst) in [(CGRect(x: 310, y: 0, width: 20, height: 700), true), (CGRect(x: 310, y: 0, width: 20, height: 700), false),
                                  (CGRect(x: 610, y: 0, width: 20, height: 700), true), (CGRect(x: 610, y: 0, width: 20, height: 700), false)] {
            let place = ThingsPlan.beside.boundary(in: bounds, fold: near, chatFirst: chatFirst)
            let share = ThingsPlan.beside.share(at: place + 5, in: bounds, fold: near, chatFirst: chatFirst)
            XCTAssertNil(share)
            let (things, chat) = ThingsPlan.beside.frames(in: bounds, fold: near, chatFirst: chatFirst, share: share)
            XCTAssertEqual(min(things.width, chat.width), 320, accuracy: 0.01)
            XCTAssertEqual(things.width + chat.width, 900, accuracy: 0.01)
        }
        // With exactly both leasts to give, there is one place for them to meet, whatever the crease.
        let exact = CGRect(x: 0, y: 0, width: 640, height: 700)
        for fold in [CGRect(x: 300, y: 0, width: 20, height: 700), CGRect(x: 320, y: 0, width: 20, height: 700)] {
            for share in [nil, 0.2, 0.8] as [CGFloat?] {
                let (things, chat) = ThingsPlan.beside.frames(in: exact, fold: fold, share: share)
                XCTAssertEqual([things.width, chat.width], [320, 320])
            }
        }
        // VoiceOver's steps: wider, narrower, and stopping at each end.
        let half = try XCTUnwrap(ThingsPlan.beside.share(0.5, steppedBy: 0.1, in: bounds))
        XCTAssertEqual(half, 0.6, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ThingsPlan.beside.share(0.5, steppedBy: -0.1, in: bounds)), 0.4, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ThingsPlan.beside.share(half, steppedBy: 0.1, in: bounds)), 580.0 / 900, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ThingsPlan.beside.share(0.4, steppedBy: -0.1, in: bounds)), 320.0 / 900, accuracy: 0.001)
        let below = ThingsPlan.stacked.frames(in: bounds, share: try XCTUnwrap(ThingsPlan.stacked.share(at: 322, in: bounds)))
        XCTAssertEqual(below.chat.minY, 322, accuracy: 0.01)
        let short = CGRect(x: 0, y: 0, width: 669, height: 500)
        let crossing = CGRect(x: 0, y: 440, width: 669, height: 20)
        let typing = ThingsPlan.stacked.frames(in: short, fold: crossing, writing: true)
        XCTAssertEqual(typing.chat, CGRect(x: 0, y: 180, width: 669, height: 320), "under a keyboard the chat keeps its least, over the crease")
        XCTAssertEqual(typing.things.maxY, 180)
        XCTAssertEqual(ThingsPlan.stacked.frames(in: short, fold: crossing).things.maxY, 440, "a Thing being written in keeps all to the crease")
        // A split kept from before the keyboard changes neither.
        XCTAssertEqual(ThingsPlan.stacked.frames(in: short, fold: crossing, share: 0.4, writing: true).chat, typing.chat)
        XCTAssertEqual(ThingsPlan.stacked.frames(in: short, fold: crossing, share: 0.4).things.maxY, 440)
        // With room for both, what is being written in moves nothing.
        let upright = CGRect(x: 0, y: 0, width: 669, height: 900)
        for share in [nil, 0.6] as [CGFloat?] {
            XCTAssertEqual(ThingsPlan.stacked.frames(in: upright, share: share, writing: true).chat, ThingsPlan.stacked.frames(in: upright, share: share).chat)
        }
        XCTAssertEqual(ThingsPlan.stacked.frames(in: upright, share: 0.6, writing: true).chat.height, 540, accuracy: 0.01)
        // The handle is where the two meet, wherever that is.
        XCTAssertEqual(ThingsPlan.beside.boundary(in: bounds, chatFirst: true, share: 0.4), 370, accuracy: 0.01)
        XCTAssertEqual(ThingsPlan.beside.boundary(in: bounds, chatFirst: false, share: 0.4), 550, accuracy: 0.01)
        XCTAssertEqual(ThingsPlan.stacked.boundary(in: upright, share: 0.6), 360, accuracy: 0.01)
        XCTAssertEqual(ThingsPlan.stacked.boundary(in: short, fold: crossing, share: 0.4, writing: true), 180, accuracy: 0.01)
        XCTAssertFalse(ThingsPlan.stacked.hasRoom(in: short))
        XCTAssertTrue(ThingsPlan.stacked.hasRoom(in: bounds))
    }

    func testTheSideAndTheSharesOutliveALaunchAndALogin() {
        let store = defaults()
        let login = LoginLife()
        let desk = ThingsDesk(defaults: store, login: login)
        XCTAssertTrue(desk.chatFirst)
        desk.chatFirst = false
        desk.shares["beside"] = 0.4
        login.runTeardowns()
        let next = ThingsDesk(defaults: store, login: LoginLife())
        XCTAssertFalse(next.chatFirst)
        XCTAssertEqual(next.shares, ["beside": 0.4])
        XCTAssertEqual(next.share(for: .beside, folded: false), 0.4)
        XCTAssertNil(next.share(for: .stacked, folded: false))
        XCTAssertNil(next.share(for: .beside, folded: true), "a part-folded Duo has them meet at its crease")
        XCTAssertEqual(next.shares, ["beside": 0.4], "and opened again they are as they were")
    }

    /// A finger takes the line, and the two halves are fitted to it when it stands still and when it
    /// is let go, and at no step between.
    func testTheHalvesAreFittedWhenTheLineStandsStillOrIsLetGo() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        var chat: [CGFloat] = [], things: [CGFloat] = []
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let host = UIHostingController(rootView: ThingsSplit(plan: .beside, fold: nil, folded: false, bounds: bounds, isWide: true, desk: desk) {
            Color.red.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { things.append($0) }
        } chat: {
            Color.blue.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chat.append($0) }
        })
        host.safeAreaRegions = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        window.frame = bounds
        defer { window.isHidden = true }
        func settled(_ what: String, _ widths: [CGFloat]) async {
            await settle(what) {
                window.layoutIfNeeded()
                return [chat.last, things.last] == widths
            }
        }
        await settled("the halves at the middle", [500, 500])
        (chat, things) = ([], [])

        for step in 1...5 {
            desk.drag("beside", to: 0.5 + 0.02 * Double(step))
            window.layoutIfNeeded()
        }
        XCTAssertEqual(desk.share(for: .beside, folded: false), 0.6, "the line is where the finger is")
        XCTAssertNil(desk.fitted(for: .beside, folded: false), "and the halves where they were")
        XCTAssertEqual(chat + things, [])
        await settled("the halves at the resting line", [600, 400])
        XCTAssertEqual([chat, things], [[600], [400]], "fitted once, with the finger still down")

        desk.drag("beside", to: 0.4)
        window.layoutIfNeeded()
        desk.endDrag()
        await settled("the halves at the line let go", [400, 600])
        XCTAssertEqual([chat, things], [[600, 400], [400, 600]])
        XCTAssertNil(desk.drawn)
        desk.shares["beside"] = nil
        XCTAssertNil(desk.fitted(for: .beside, folded: false), "two taps, with no finger on the line, take both back")
    }

    /// Steps that come sooner than the line's stillness put the fitting off each time, for longer
    /// than one such wait. A Mac too busy to keep the steps that close is not a failure.
    func testAMovingLineIsNotFittedUntilItHasStoodStill() async throws {
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        let clock = ContinuousClock()
        var fitted = desk.fitted(for: .beside, folded: false)
        for step in 1...20 {
            let moved = clock.now
            desk.drag("beside", to: 0.5 + 0.005 * Double(step))
            try await Task.sleep(for: .milliseconds(20))
            let now = desk.fitted(for: .beside, folded: false)
            if now != fitted {
                XCTAssertGreaterThanOrEqual(clock.now - moved, .milliseconds(100), "fitted at step \(step), under a moving finger")
                fitted = now
            }
        }
        await settle("the fitting of a line that stands still") { desk.fitted(for: .beside, folded: false) == 0.6 }
        XCTAssertNotNil(desk.drawn, "and the finger is still on it")
    }

    /// What the line has passed over and the halves are not yet fitted to is covered, for a finger
    /// as for the eye.
    func testWhatTheMovingLineCoversTakesNoTouch() async throws {
        struct Half: UIViewRepresentable {
            let view: UIView
            func makeUIView(context: Context) -> UIView { view }
            func updateUIView(_ view: UIView, context: Context) {}
        }
        let (things, chat) = (UIView(), UIView())
        let desk = ThingsDesk(defaults: defaults(), login: LoginLife())
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        let host = UIHostingController(rootView: ThingsSplit(plan: .beside, fold: nil, folded: false, bounds: bounds, isWide: true, desk: desk) {
            Half(view: things)
        } chat: {
            Half(view: chat)
        })
        host.safeAreaRegions = []
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        window.frame = bounds
        defer { window.isHidden = true }
        /// Whose half a finger `x` along finds, or nil for neither.
        func touched(_ x: CGFloat) -> UIView? {
            window.layoutIfNeeded()
            let hit = window.hitTest(CGPoint(x: x, y: 100), with: nil)
            return [things, chat].first { hit?.isDescendant(of: $0) == true }
        }
        await settle("the halves at the middle") { touched(440) === chat && touched(560) === things }
        desk.drag("beside", to: 0.4)
        XCTAssertNil(touched(450), "the chat's side of it, under the background")
        XCTAssertIdentical(touched(300), chat)
        desk.drag("beside", to: 0.6)
        XCTAssertNil(touched(550), "the Things' side of it, under the background")
        XCTAssertIdentical(touched(700), things)
        desk.endDrag()
        await settle("the halves at the line") { touched(550) === chat && touched(700) === things }
    }

    func testTheGapIsFromTheLineToWhereTheHalvesWereFitted() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertEqual(ThingsPlan.beside.gap(from: 600, to: 500, in: bounds), CGRect(x: 500, y: 0, width: 100, height: 700))
        XCTAssertEqual(ThingsPlan.beside.gap(from: 400, to: 500, in: bounds), CGRect(x: 400, y: 0, width: 100, height: 700))
        XCTAssertEqual(ThingsPlan.stacked.gap(from: 300, to: 350, in: bounds), CGRect(x: 0, y: 300, width: 1000, height: 50))
        XCTAssertEqual(ThingsPlan.beside.gap(from: 500, to: 500, in: bounds).width, 0)
    }
}
