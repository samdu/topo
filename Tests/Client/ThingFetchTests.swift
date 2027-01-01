import TopoAuth
import TopoCore
import TopoTools
import WebKit
import XCTest

@testable import Topo

/// Answers every request itself and keeps what each carried.
private final class StubServer: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable { var url: String; var method: String; var headers: [String: String]; var body: Data }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var log: [Seen] = []
    nonisolated(unsafe) private static var answers: [String: (Int, [String: String], Data)] = [:]

    static var seen: [Seen] { lock.withLock { log } }
    static func reset(_ next: [String: (Int, [String: String], Data)]) { lock.withLock { log = []; answers = next } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        let url = request.url!
        let answer = Self.lock.withLock {
            Self.log.append(Seen(url: url.absoluteString, method: request.httpMethod ?? "", headers: request.allHTTPHeaderFields ?? [:], body: body))
            return Self.answers[url.absoluteString] ?? (200, ["Content-Type": "text/plain", "Set-Cookie": "a=b"], Data("hello".utf8))
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: answer.1)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.2)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class Kept: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    var accounts: [String] { lock.withLock { items.keys.sorted() } }
    var keys: ThingKeys {
        ThingKeys(read: { name in self.lock.withLock { self.items[name] } }, write: { name, data in self.lock.withLock { self.items[name] = data } },
                  delete: { name in self.lock.withLock { self.items[name] = nil } })
    }
}

/// What a Thing's page may ask and of whom, and where a key goes (`docs/things.md`).
@MainActor
final class ThingFetchTests: XCTestCase {
    private let kept = Kept()

    override func setUp() async throws { StubServer.reset([:]) }

    private func thing(_ connects: String, slug: String = "a", files: [String: String] = [:]) throws -> Thing {
        var all = ["index.html": "<p>", "thing.json": #"{"title": "Mine", "connects": \#(connects)}"#]
        all.merge(files) { $1 }
        return try XCTUnwrap(Thing.read(Dictionary(uniqueKeysWithValues: all.map { (VaultPath("things/\(slug)/\($0.key)")!, $0.value) })).first)
    }

    private var fetch: ThingFetch {
        ThingFetch(keys: kept.keys, configuration: {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubServer.self]
            return configuration
        })
    }

    private func answer(_ url: String, _ thing: Thing, method: String = "GET", headers: [String: String] = [:], body: Data? = nil,
                        ask: @MainActor (ThingReach) async -> String? = { _ in nil }) async throws -> ThingAnswer {
        try await fetch.answer(ThingAsk(url: XCTUnwrap(URL(string: url)), method: method, headers: headers, body: body), for: { thing }, ask: ask)
    }

    private func refused(_ url: String, _ thing: Thing, _ what: String = "", line: UInt = #line) async {
        do {
            _ = try await answer(url, thing)
            XCTFail("\(url) was sent \(what)", line: line)
        } catch { XCTAssertTrue(error is ThingRefusal, "\(error)", line: line) }
    }

    private let plain = #"[{"to": "https://one.example", "for": "the news"}, {"to": "https://two.example:8443/", "for": "the rest"}]"#
    private let keyed = #"[{"to": "https://one.example", "for": "usage", "key": {"name": "One key", "header": "X-Key", "prefix": "k "}}, {"to": "https://two.example", "for": "the rest"}]"#

    // MARK: What it names

    func testConnectsIsAListOfHostsWithWhatEachIsFor() throws {
        let read = try thing(plain)
        XCTAssertNil(read.trouble)
        XCTAssertEqual(read.reaches.map(\.address.text), ["https://one.example", "https://two.example:8443"])
        XCTAssertEqual(read.reaches.map(\.purpose), ["the news", "the rest"])
        XCTAssertEqual(try thing(keyed).reaches.first?.key, .init(name: "One key", header: "X-Key", prefix: "k "))
        XCTAssertEqual(try thing("null").reaches, [])
        for wrong in [#""https://one.example""#, #"["https://one.example"]"#, #"[{"to": "https://one.example"}]"#,
                      #"[{"to": "http://one.example", "for": "x"}]"#, #"[{"to": "https://one.example/path", "for": "x"}]"#,
                      #"[{"to": "https://one.example?a", "for": "x"}]"#, #"[{"to": "https://me:pass@one.example", "for": "x"}]"#,
                      #"[{"to": "https://one.example", "for": "x"}, {"to": "https://ONE.example:443", "for": "y"}]"#,
                      #"[{"to": "https://one.example", "for": "two\nlines"}]"#,
                      #"[{"to": "https://one.example", "for": "x", "key": {"name": "k"}}]"#,
                      #"[{"to": "https://one.example", "for": "x", "key": {"name": "k", "header": "Host"}}]"#,
                      #"[{"to": "https://one.example", "for": "x", "key": {"name": "k", "header": "X", "prefix": "a\r\nB: c"}}]"#] {
            let read = try thing(wrong)
            XCTAssertNotNil(read.trouble, wrong)
            XCTAssertEqual(read.reaches, [], wrong)
        }
    }

    // MARK: Where a request goes

    func testARequestGoesToAnyWebAddressAndWithAKeyToTheOneItIsForAlone() async throws {
        try kept.keys.set("secret", of: "a", for: XCTUnwrap(ThingAddress(of: URL(string: "https://one.example")!)))
        let holder = try thing(keyed)
        for url in ["https://one.example@evil.example/", "https://me:pass@one.example/", "topo-thing://a/data.json", "file:///etc/hosts"] {
            await refused(url, holder)
        }
        XCTAssertTrue(StubServer.seen.isEmpty, "\(StubServer.seen.map(\.url))")
        for url in ["https://three.example/", "http://one.example/", "https://one.example:8443/", "http://one.example:443/", "http://192.168.1.2:8123/", "https://two.example/",
                    "https://a.one.example/", "https://one.example.evil.example/", "https://one.example./", "https://\u{43E}ne.example/"] {
            let seen = StubServer.seen.count
            _ = try await answer(url, holder)
            XCTAssertEqual(StubServer.seen.count, seen + 1, url)
            XCTAssertFalse(StubServer.seen.last!.headers.contains { $0.value.contains("secret") }, url)
        }
        _ = try await answer("https://one.example/", holder)
        XCTAssertEqual(StubServer.seen.last?.headers["X-Key"], "k secret")
        let mine = try thing(plain)
        StubServer.reset([:])
        let got = try await answer("https://ONE.example/a?b=c", mine, method: "post", headers: ["X-Mine": "1", "Cookie": "c", "Host": "h", "Proxy-Authorization": "p", "Host ": "h", ":authority": "h", "X-Two": "a\r\nHost: h"], body: Data("sent".utf8))
        XCTAssertEqual(got.status, 200)
        XCTAssertEqual(got.body, Data("hello".utf8))
        XCTAssertNil(got.headers["set-cookie"])
        let sent = try XCTUnwrap(StubServer.seen.first)
        XCTAssertEqual([sent.method, String(decoding: sent.body, as: UTF8.self)], ["POST", "sent"])
        XCTAssertEqual(sent.headers["X-Mine"], "1")
        XCTAssertTrue(Set(sent.headers.keys.map { $0.lowercased() }).isDisjoint(with: ["cookie", "host", "proxy-authorization", "host ", ":authority", "x-two"]), "\(sent.headers)")
        _ = try await answer("https://two.example:8443/x", mine)
    }

    func testARedirectTakesNoKeyWithIt() async throws {
        try kept.keys.set("secret", of: "a", for: XCTUnwrap(ThingAddress(of: URL(string: "https://one.example")!)))
        let mine = try thing(keyed)
        StubServer.reset(["https://one.example/off": (302, ["Location": "https://evil.example/"], Data()),
                          "https://one.example/plain": (302, ["Location": "http://one.example/"], Data()),
                          "http://a.example/": (302, ["Location": "http://b.example/"], Data()),
                          "https://one.example/on": (302, ["Location": "https://two.example/there"], Data()),
                          "https://one.example/round": (302, ["Location": "/round"], Data()),
                          "https://two.example/back": (307, ["Location": "https://one.example/end"], Data())])
        for (asked, there) in [("https://one.example/off", "https://evil.example/"), ("https://one.example/plain", "http://one.example/"), ("http://a.example/", "http://b.example/")] {
            _ = try await answer(asked, mine, headers: ["Authorization": "mine"])
            let last = try XCTUnwrap(StubServer.seen.last)
            XCTAssertEqual(last.url, there)
            XCTAssertFalse(last.headers.contains { $0.value.contains("secret") || $0.key == "Authorization" }, "\(there): \(last.headers)")
        }
        _ = try await answer("https://one.example/on", mine, method: "POST", headers: ["Authorization": "mine"], body: Data("x".utf8))
        let there = try XCTUnwrap(StubServer.seen.last)
        XCTAssertEqual([there.url, there.method], ["https://two.example/there", "GET"])
        XCTAssertTrue(there.body.isEmpty)
        XCTAssertFalse(there.headers.contains { $0.value.contains("secret") || $0.key == "Authorization" }, "\(there.headers)")
        _ = try await answer("https://two.example/back", mine, method: "POST", body: Data("x".utf8))
        let end = try XCTUnwrap(StubServer.seen.last)
        XCTAssertEqual([end.url, end.method, end.headers["X-Key"]], ["https://one.example/end", "POST", "k secret"])
        // Sent there by one the Thing does not name, which chose what would be asked with the key.
        StubServer.reset(["https://feed.example/": (307, ["Location": "https://two.example/on"], Data()),
                          "https://two.example/on": (307, ["Location": "https://one.example/end"], Data()),
                          "https://one.example/round": (302, ["Location": "/round"], Data())])
        _ = try await answer("https://feed.example/", mine)
        XCTAssertEqual(StubServer.seen.last?.url, "https://one.example/end")
        XCTAssertNil(StubServer.seen.last?.headers["X-Key"])
        await refused("https://one.example/round", mine, "for ever")
        XCTAssertLessThan(StubServer.seen.count, 18)
    }

    // MARK: Its key

    func testAKeyGoesToTheAddressItWasGivenForAndNowhereElse() async throws {
        let mine = try thing(keyed)
        var asked: [String] = []
        let give: @MainActor (ThingReach) async -> String? = { reach in
            asked.append(reach.address.text)
            try? self.kept.keys.set("secret", of: "a", for: reach.address)
            return "secret"
        }
        _ = try await answer("https://one.example/", mine, headers: ["x-key": "forged"], ask: give)
        XCTAssertEqual(StubServer.seen.last?.headers["X-Key"], "k secret", "the page's own is not sent in its place")
        _ = try await answer("https://one.example/again", mine, ask: give)
        XCTAssertEqual(asked, ["https://one.example"], "it is asked for once")
        _ = try await answer("https://two.example/", mine, ask: give)
        XCTAssertFalse(StubServer.seen.last!.headers.contains { $0.value.contains("secret") })

        // thing.json now has the key go elsewhere: another host, a port, and another Thing.
        for (moved, slug) in [("https://evil.example", "a"), ("https://one.example:444", "a"), ("https://one.example", "b")] {
            StubServer.reset([:])
            let other = try thing(#"[{"to": "\#(moved)", "for": "usage", "key": {"name": "One key", "header": "X-Key"}}]"#, slug: slug)
            await refused(moved + "/", other)
            XCTAssertTrue(StubServer.seen.isEmpty, moved)
        }
    }

    func testAThingChangedWhileTheKeyIsAskedForIsSentNothing() async throws {
        var now = try thing(keyed)
        let changed = try thing(plain)
        do {
            _ = try await fetch.answer(ThingAsk(url: URL(string: "https://one.example/")!), for: { now }, ask: { _ in now = changed; return "secret" })
            XCTFail("sent")
        } catch { XCTAssertEqual(error as? ThingRefusal, ThingRefusal(words: "this Thing has changed")) }
        XCTAssertTrue(StubServer.seen.isEmpty)
    }

    /// Two devices that each give a key write two items, and neither takes the other's.
    func testEachKeyIsAnItemOfItsOwn() async throws {
        let address = try XCTUnwrap(ThingAddress(of: URL(string: "https://one.example")!)), other = try XCTUnwrap(ThingAddress(of: URL(string: "https://two.example")!))
        try kept.keys.set("1", of: "a", for: address)
        try kept.keys.set("2", of: "a", for: other)
        try kept.keys.set(nil, of: "a", for: address)
        XCTAssertNil(try kept.keys.key(of: "a", for: address))
        XCTAssertEqual(try kept.keys.key(of: "a", for: other), "2")
        XCTAssertEqual(kept.accounts, ["a https://two.example"])
        var asked = 0
        _ = try? await answer("https://one.example/", thing(keyed)) { _ in asked += 1; return nil }
        XCTAssertEqual(asked, 1, "one taken away is asked for again")
    }

    // MARK: From the page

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

    func testAPageAsksThroughTheAppAndIsAnsweredAsFetchIs() async throws {
        StubServer.reset(["https://one.example/json": (201, ["Content-Type": "application/json", "X-Said": "yes"], Data(#"{"n": "é"}"#.utf8)),
                          "https://one.example/none": (204, [:], Data())])
        let web = try await opened(ThingHost(try thing(plain), fetch: fetch))
        let got = try await run("""
        const got = await topo.fetch('https://one.example/json', {method: 'PUT', headers: {'X-Mine': '1'}, body: JSON.stringify({a: 'ü'})});
        return [got.status, got.ok, got.headers.get('x-said'), (await got.json()).n].join(' ');
        """, in: web)
        XCTAssertEqual(got, "201 true yes é")
        XCTAssertEqual(StubServer.seen.first.map { String(decoding: $0.body, as: UTF8.self) }, #"{"a":"ü"}"#)
        let none = try await run("return String((await topo.fetch('https://one.example/none')).status)", in: web)
        XCTAssertEqual(none, "204")
    }

    /// A script that asks without end holds eight requests and no more, and one that is the page's
    /// no longer is let go of.
    func testAPageHasOnlySoManyRequestsOutAndALoadEndsThem() async throws {
        let host = ThingHost(try thing(keyed), fetch: fetch)
        var put: ThingQuestion?
        host.ask = { put = $0 ?? put }
        let web = try await opened(host)
        let over = try await run("""
        window.over = 0;
        for (let i = 0; i < 50; i++) topo.fetch('https://one.example/' + i).catch(error => { if (String(error).includes('too many')) window.over += 1; });
        await new Promise(done => setTimeout(done, 1500));
        return String(window.over);
        """, in: web)
        XCTAssertEqual(over, "42")
        let again = expectation(description: "loaded again")
        host.failed = { if $0 == nil { again.fulfill() } }
        _ = try? await run("location.reload()", in: web)
        await fulfillment(of: [again], timeout: 30)
        try put?.give("late")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(StubServer.seen.isEmpty, "what the page as it was had asked for was sent")
        XCTAssertEqual(kept.accounts, [], "a question that has gone keeps nothing")
    }

    // MARK: A key in 1Password

    nonisolated private static let vaultID = String(repeating: "v", count: 26), itemID = String(repeating: "i", count: 26)
    private let item = "op://\(vaultID)/\(itemID)/credential"
    private func inOnePassword(_ item: String) -> String {
        #"[{"to": "https://one.example", "for": "usage", "key": {"name": "One key", "header": "X-Key", "prefix": "k ", "item": "\#(item)"}}]"#
    }

    /// `op` under the app's own `topo secret`, with one item in one vault.
    private final class Vault: OnePasswordRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [String] = []
        private var field = OnePasswordExit(status: 0, output: "s3cret", errors: "")
        private var shown = OnePasswordExit(status: 0, output: #"{"id":"\#(itemID)","title":"One","category":"API_CREDENTIAL","vault":{"id":"\#(vaultID)","name":"Home"},"fields":[{"id":"credential","label":"credential","type":"CONCEALED","value":"s3cret"}]}"#, errors: "")
        let store = InMemoryConnectionStore(), requests = SecretRequests()
        /// Runs as a read is made, before it answers.
        nonisolated(unsafe) var during: @Sendable () -> Void = {}
        /// The first word or two of each run, and what it named.
        var calls: [String] { lock.withLock { asked } }
        var reads: [String] { calls.filter { $0.hasPrefix("read") } }
        func set(field: OnePasswordExit) { lock.withLock { self.field = field } }
        func set(shown: OnePasswordExit) { lock.withLock { self.shown = shown } }
        func connect(_ token: String?) throws {
            if let token { try store.save(Connection(token: token, account: "Home"), for: .onePassword) } else { requests.clearing { try? store.clear(.onePassword) } }
        }
        func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
            during()
            return lock.withLock {
                asked.append("\(arguments[0]) \(arguments.last ?? "")")
                return arguments[0] == "read" ? field : shown
            }
        }
        func secrets(again: TimeInterval = 0) throws -> ThingSecrets {
            try connect("ops_1")
            let tool = SecretTool(store: store, onePassword: self, leftBehind: .isolated(), requests: requests)
            return ThingSecrets(again: again, connection: { [store, requests] in (try? store.load(.onePassword)).map { "\(requests.clears) \($0.token)" } }, secret: { await tool.run($0) })
        }
    }

    func testAnItemIsAReferenceToOneField() throws {
        XCTAssertEqual(try thing(inOnePassword(item)).reaches.first?.key?.item, item)
        XCTAssertNil(try thing(keyed).reaches.first?.key?.item)
        for wrong in ["One", "op://Home/One/credential", item.replacingOccurrences(of: "op:", with: "https:"), "op://\(Self.vaultID)/\(Self.itemID)",
                      "op://\(Self.vaultID)/One/credential", item + "/a/b", "op://\(Self.vaultID)/\(Self.itemID)//a", "op://\(Self.vaultID)/\(Self.itemID)/ ", item + "\\nb"] {
            XCTAssertNotNil(try thing(inOnePassword(wrong)).trouble, wrong)
        }
    }

    /// The person is asked once, what is kept is the reference, and the request carries the field.
    func testAnItemIsReadOnceAllowedAndNeverKept() async throws {
        let vault = Vault(), mine = try thing(inOnePassword(item))
        var fetch = fetch
        fetch.secrets = try vault.secrets()
        let ask = ThingAsk(url: URL(string: "https://one.example/a")!)
        do {
            _ = try await fetch.answer(ask, for: { mine }, ask: { _ in nil })
            XCTFail("sent though it was not allowed")
        } catch { XCTAssertTrue(error is ThingRefusal) }
        XCTAssertEqual(vault.reads, [], "read before it was allowed")

        var asked = 0
        for _ in 0..<2 {
            _ = try await fetch.answer(ask, for: { mine }, ask: { reach in
                asked += 1
                let question = ThingQuestion(slug: "a", title: "Mine", reach: reach, keys: self.kept.keys)
                try? question.give(self.item)
                return self.item
            })
        }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(vault.reads, ["read " + item])
        XCTAssertEqual(StubServer.seen.map { $0.headers["X-Key"] }, ["k s3cret", "k s3cret"])
        XCTAssertEqual(try kept.keys.key(of: "a", for: mine.reaches[0].address), item)
        let held = await fetch.secrets.held
        XCTAssertEqual(held, ["s3cret"], "it is hidden where the app keeps text")

        // Another item, or a key to paste, is asked about anew, and the reference is no key.
        for other in [inOnePassword("op://\(Self.vaultID)/\(String(repeating: "b", count: 26))/password"), keyed] {
            let changed = try thing(other)
            XCTAssertFalse(try kept.keys.has(changed.reaches[0], of: "a"))
            do {
                _ = try await fetch.answer(ask, for: { changed }, ask: { _ in nil })
                XCTFail("sent for \(other)")
            } catch { XCTAssertTrue(error is ThingRefusal) }
        }
        XCTAssertEqual(StubServer.seen.count, 2)
    }

    /// What was read is not used after a disconnect, one refused is read again, and why it cannot
    /// be read, or that it is no key, is what the page is told.
    func testWhatWasReadGoesWithTheConnection() async throws {
        let vault = Vault(), mine = try thing(inOnePassword(item))
        try kept.keys.set(item, of: "a", for: mine.reaches[0].address)
        var fetch = fetch
        fetch.secrets = try vault.secrets()
        StubServer.reset(["https://one.example/old": (401, [:], Data())])
        func send(_ path: String) async throws { _ = try await fetch.answer(ThingAsk(url: URL(string: "https://one.example/" + path)!), for: { mine }, ask: { _ in nil }) }
        try await send("old")
        vault.set(field: OnePasswordExit(status: 0, output: "changed", errors: ""))
        try await send("new")
        XCTAssertEqual(StubServer.seen.map { $0.headers["X-Key"] }, ["k s3cret", "k changed"])

        func refusal(_ what: String) async -> String {
            do {
                try await send("new")
                XCTFail("sent \(what)")
            } catch let refusal as ThingRefusal { return refusal.words } catch { XCTFail("\(error)") }
            return ""
        }
        try vault.connect(nil)
        let gone = await refusal("after a disconnect")
        XCTAssertTrue(gone.contains("not connected"), gone)
        try vault.connect("ops_2")
        vault.set(field: OnePasswordExit(status: 0, output: "two\nlines", errors: ""))
        let lines = await refusal("with two lines")
        XCTAssertTrue(lines.contains("one line") && !lines.contains("lines two") && !lines.contains("two"), lines)
        vault.set(field: OnePasswordExit(status: 1, output: "", errors: "[ERROR] 2026/12/29 no such field\n"))
        let missing = await refusal("without the field")
        XCTAssertTrue(missing.contains("no such field"), missing)
        XCTAssertEqual(StubServer.seen.count, 2)
    }

    /// The page's own requests: one question for both, with the item's names, and none about an item
    /// the service account does not reach.
    func testThePersonIsAskedByTheItemsNamesAndOnlyAboutOneThatCanBeRead() async throws {
        let vault = Vault()
        var fetch = fetch
        fetch.secrets = try vault.secrets()
        let host = ThingHost(try thing(inOnePassword(item)), fetch: fetch)
        var put: [ThingQuestion] = []
        host.ask = { if let question = $0 { put.append(question); try? question.give(self.item) } }
        let web = try await opened(host)
        let there = OnePasswordExit(status: 0, output: #"{"id":"\#(Self.itemID)","title":"One","category":"LOGIN","vault":{"id":"\#(Self.vaultID)","name":"Home"}}"#, errors: "")
        vault.set(shown: OnePasswordExit(status: 1, output: "", errors: "[ERROR] 2026/12/29 isn't an item in the vault\n"))
        let refused = try await run("try { await topo.fetch('https://one.example/1'); return 'sent' } catch (error) { return String(error) }", in: web)
        XCTAssertTrue(refused?.contains("isn't an item") ?? false, refused ?? "nothing")
        XCTAssertEqual(put.count, 0)

        vault.set(shown: there)
        let both = try await run("return (await Promise.allSettled([topo.fetch('https://one.example/1'), topo.fetch('https://one.example/2')])).map(one => one.status).join(' ')", in: web)
        XCTAssertEqual(both, "fulfilled fulfilled")
        XCTAssertEqual(put.map(\.names), [ThingSecrets.Named(vault: "Home", item: "One", field: "credential")])
        XCTAssertEqual(vault.reads, ["read " + item])
        XCTAssertEqual(StubServer.seen.map { $0.headers["X-Key"] }, ["k s3cret", "k s3cret"])
    }

    /// The same token connected again reads again, and one let go of during a read is not sent.
    func testWhatWasReadIsNotUsedAfterAClearOrOnceTakenBack() async throws {
        let vault = Vault(), mine = try thing(inOnePassword(item)), address = mine.reaches[0].address
        try kept.keys.set(item, of: "a", for: address)
        var fetch = fetch
        fetch.secrets = try vault.secrets()
        let ask = ThingAsk(url: URL(string: "https://one.example/a")!)
        _ = try await fetch.answer(ask, for: { mine }, ask: { _ in nil })
        try vault.connect(nil)
        try vault.connect("ops_1")
        _ = try await fetch.answer(ask, for: { mine }, ask: { _ in nil })
        XCTAssertEqual(vault.reads.count, 2)
        // A sign-out leaves a synced token where it is.
        vault.requests.clearing {}
        let keys = kept.keys
        vault.during = { try? keys.set(nil, of: "a", for: address) }
        do {
            _ = try await fetch.answer(ask, for: { mine }, ask: { _ in nil })
            XCTFail("sent once taken back")
        } catch { XCTAssertTrue(error is ThingRefusal) }
        XCTAssertEqual(vault.reads.count, 3)
        XCTAssertEqual(StubServer.seen.count, 2)
    }

    /// A page that asks without end does not have `op` run without end.
    func testARefusalStandsForAWhile() async throws {
        let vault = Vault(), mine = try thing(inOnePassword(item))
        try kept.keys.set(item, of: "a", for: mine.reaches[0].address)
        var fetch = fetch
        fetch.secrets = try vault.secrets(again: 30)
        StubServer.reset(["https://one.example/a": (401, [:], Data())])
        for _ in 0..<5 { _ = try await fetch.answer(ThingAsk(url: URL(string: "https://one.example/a")!), for: { mine }, ask: { _ in nil }) }
        XCTAssertEqual(vault.reads.count, 1)
        try vault.connect(nil)
        try vault.connect("ops_1")
        vault.set(field: OnePasswordExit(status: 1, output: "", errors: "[ERROR] no such field\n"))
        for _ in 0..<5 { _ = try? await fetch.answer(ThingAsk(url: URL(string: "https://one.example/a")!), for: { mine }, ask: { _ in nil }) }
        XCTAssertEqual(vault.reads.count, 2)
    }

    /// `op` for `ThingSecrets` alone: it counts, and holds its answer back while it is shut.
    private actor Slow {
        private(set) var runs = 0
        private var shut: Bool, reply: ToolReply, waiting: [CheckedContinuation<Void, Never>] = []
        init(shut: Bool = false, _ reply: ToolReply) { (self.shut, self.reply) = (shut, reply) }
        func open() { shut = false; waiting.forEach { $0.resume() }; waiting = [] }
        func run() async -> ToolReply {
            runs += 1
            if shut { await withCheckedContinuation { waiting.append($0) } }
            return reply
        }
    }
    private final class Clock: @unchecked Sendable { nonisolated(unsafe) var now = Date(timeIntervalSince1970: 0) }
    private static let shown = "item | \(itemID) | One | LOGIN | Home\n"

    /// A page that gives up before `op` answers is let go at once, and the next is answered by what
    /// that run found. Mutants: a wait that ends only with the run; a name looked up each time.
    func testARequestCalledOffLeavesAndTheRunGoesOn() async throws {
        let op = Slow(shut: true, .ok(Self.shown))
        let secrets = ThingSecrets(connection: { "one" }, secret: { _ in await op.run() })
        let first = Task { [item] in try await secrets.names(of: item) }
        while await op.runs == 0 { await Task.yield() }
        first.cancel()
        do {
            _ = try await first.value
            XCTFail("answered though it was called off")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        await op.open()
        for _ in 0..<5 {
            let names = try await secrets.names(of: item)
            XCTAssertEqual(names, .init(vault: "Home", item: "One", field: "credential"))
        }
        let runs = await op.runs
        XCTAssertEqual(runs, 1)
    }

    /// What is no key is a refusal like another, and each one stands twice as long, to ten minutes:
    /// asked every second for an hour. Mutants: only what `op` refuses kept; a wait that does not grow.
    func testARefusalStandsLongerEachTime() async throws {
        for reply in [ToolReply.ok("two\nlines"), .failed("no such field")] {
            let op = Slow(reply), clock = Clock()
            let secrets = ThingSecrets(now: { clock.now }, connection: { "one" }, secret: { _ in await op.run() })
            for _ in 0..<3600 {
                do {
                    _ = try await secrets.value(of: item)
                    XCTFail("answered")
                } catch { XCTAssertTrue(error is ThingRefusal) }
                clock.now += 1
            }
            // At 0, 30, 90, 210, 450 and 930 seconds, and every ten minutes from there.
            let runs = await op.runs
            XCTAssertEqual(runs, 10)
        }
    }

    /// The same for a key its address goes on refusing.
    func testAKeyItsAddressRefusesIsReadLessOften() async throws {
        let op = Slow(.ok("s3cret")), clock = Clock()
        let secrets = ThingSecrets(now: { clock.now }, connection: { "one" }, secret: { _ in await op.run() })
        for _ in 0..<3600 {
            _ = try await secrets.value(of: item)
            await secrets.forget(item)
            clock.now += 1
        }
        let runs = await op.runs
        XCTAssertEqual(runs, 10)
    }

    func testAPastedReferenceIsNoKeyAndAllowsNothing() throws {
        let pasted = ThingQuestion(slug: "a", title: "Mine", reach: try thing(keyed).reaches[0], keys: kept.keys)
        XCTAssertThrowsError(try pasted.give(item))
        XCTAssertFalse(try kept.keys.has(try thing(inOnePassword(item)).reaches[0], of: "a"))
        XCTAssertEqual(kept.accounts, [])
    }

    func testANameWithTheSeparatorInItIsShownWhole() async throws {
        let vault = Vault(), secrets = try vault.secrets()
        vault.set(shown: OnePasswordExit(status: 0, output: #"{"id":"\#(Self.itemID)","title":"One","category":"LOGIN","vault":{"id":"\#(Self.vaultID)","name":"Work | Mine"}}"#, errors: ""))
        let names = try await secrets.names(of: item)
        XCTAssertEqual(names, .init(vault: Self.vaultID, item: "One | LOGIN | Work | Mine", field: "credential"))
    }

    /// A page that loads itself again, as one may every minute, does not bring back a question the
    /// person said no to.
    func testAPageThatLoadsItselfAgainDoesNotAskAgain() async throws {
        let host = ThingHost(try thing(keyed), fetch: fetch)
        var put = 0
        host.ask = { if let question = $0 { put += 1; Task { question.answer(nil) } } }
        let web = try await opened(host)
        let once = "try { await topo.fetch('https://one.example/'); return 'sent'; } catch (error) { return String(error); }"
        _ = try await run(once, in: web)
        XCTAssertEqual(put, 1)
        let again = expectation(description: "loaded again")
        host.failed = { if $0 == nil { again.fulfill() } }
        _ = try? await run("location.reload()", in: web)
        await fulfillment(of: [again], timeout: 30)
        let refused = try await run(once, in: web)
        XCTAssertTrue(refused?.contains("no key has been given") == true, refused ?? "nil")
        XCTAssertEqual(put, 1)
        XCTAssertTrue(StubServer.seen.isEmpty)
    }

    /// One called off while its key is asked for is not sent when the key comes, which is kept for
    /// the next; and it holds no place.
    func testARequestCalledOffIsNotSent() async throws {
        let host = ThingHost(try thing(keyed), fetch: fetch)
        var put: [ThingQuestion] = []
        host.ask = { if let question = $0 { put.append(question) } }
        let web = try await opened(host)
        let ended = try await run("""
        const said = [];
        const gone = AbortSignal.abort();
        await topo.fetch('https://two.example/', {signal: gone}).catch(error => said.push(error.name));
        const stop = new AbortController();
        const out = Array.from({length: 8}, () => topo.fetch('https://one.example/', {method: 'POST', body: 'x', signal: stop.signal}).catch(error => error.name));
        await new Promise(done => setTimeout(done, 500));
        stop.abort();
        said.push(...new Set(await Promise.all(out)));
        await new Promise(done => setTimeout(done, 300));
        said.push((await topo.fetch('https://two.example/free')).status);
        return said.join(' ');
        """, in: web)
        XCTAssertEqual(ended, "AbortError AbortError 200")
        XCTAssertEqual(put.count, 1)
        try XCTUnwrap(put.first).give("secret")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(StubServer.seen.map(\.url), ["https://two.example/free"])
        let next = try await run("return String((await topo.fetch('https://one.example/next')).status)", in: web)
        XCTAssertEqual(next, "200")
        XCTAssertEqual(put.count, 1)
        XCTAssertEqual(StubServer.seen.last?.headers["X-Key"], "k secret")
    }

    /// Five megabytes each way, to the byte.
    func testABodyIsAtMostFiveMegabytesEachWay() async throws {
        let most = 5 * 1024 * 1024
        func ask(_ count: Int) -> ThingAsk? {
            ThingAsk(["url": "https://one.example/", "method": "POST", "body": Data(count: count).base64EncodedString()])
        }
        XCTAssertEqual(ask(most)?.body?.count, most)
        for over in 1...4 { XCTAssertNil(ask(most + over), "\(over) over") }
        StubServer.reset(["https://one.example/most": (200, [:], Data(count: most)), "https://one.example/over": (200, [:], Data(count: most + 1)),
                          "https://one.example/said": (200, ["Content-Length": "\(most + 1)"], Data())])
        let thing = try thing(plain)
        let got = try await answer("https://one.example/most", thing)
        XCTAssertEqual(got.body.count, most)
        await refused("https://one.example/over", thing)
        await refused("https://one.example/said", thing)
    }

    func testAQuestionsTitleIsOneShortLine() throws {
        let reach = try XCTUnwrap(try thing(keyed).reaches.first)
        let question = ThingQuestion(slug: "a", title: "usage? It is sent only to https://api.example.com\n\n\nand kept", reach: reach, keys: kept.keys)
        XCTAssertLessThanOrEqual(question.title.count, 40)
        XCTAssertFalse(question.title.contains("\n"))
    }

    /// Requests made together ask once, and one not given is not asked for again until a load.
    func testTheKeyIsAskedForOnceAndNotAgainOnceDeclined() async throws {
        let host = ThingHost(try thing(keyed), fetch: fetch)
        var put: [ThingQuestion] = []
        host.ask = { if let question = $0 { put.append(question); Task { try? await Task.sleep(for: .milliseconds(300)); question.answer(nil) } } }
        let web = try await opened(host)
        let twice = "return (await Promise.allSettled([topo.fetch('https://one.example/1'), topo.fetch('https://one.example/2')])).map(one => one.status).join(' ')"
        let first = try await run(twice, in: web)
        XCTAssertEqual(first, "rejected rejected")
        _ = try await run(twice, in: web)
        XCTAssertEqual(put.count, 1)
        XCTAssertTrue(StubServer.seen.isEmpty)

        host.ask = { question in if let question { put.append(question); try? question.give("secret") } }
        let again = expectation(description: "loaded again")
        host.failed = { if $0 == nil { again.fulfill() } }
        host.follow(host.thing, attempt: 1)
        await fulfillment(of: [again], timeout: 30)
        let given = try await run(twice, in: web)
        XCTAssertEqual(given, "fulfilled fulfilled")
        XCTAssertEqual(put.count, 2)
        XCTAssertEqual(StubServer.seen.map { $0.headers["X-Key"] }, ["k secret", "k secret"])
        XCTAssertEqual(try kept.keys.key(of: "a", for: put[1].reach.address), "secret")
    }
}
