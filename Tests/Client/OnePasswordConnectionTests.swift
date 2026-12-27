import TopoAuth
import TopoTools
import TopoUserland
import XCTest
@testable import Topo

/// `op` standing in for the guest's: records each call's arguments and token, and answers what
/// the test set, after a gate the test can hold.
private final class HeldOnePassword: OnePasswordRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [OnePasswordExit] = []
    private var held: CheckedContinuation<Void, Never>?
    private var holding = false
    private var reached: CheckedContinuation<Void, Never>?
    private(set) var calls: [(arguments: [String], token: String)] = []
    private(set) var cancelled = 0

    func answer(_ exit: OnePasswordExit) { lock.withLock { answers.append(exit) } }
    func hold() { lock.withLock { holding = true } }

    /// Waits until a call is waiting at the gate.
    func reach() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool in
                if held != nil { return true }
                reached = continuation
                return false
            }
            if ready { continuation.resume() }
        }
    }

    func release() {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            holding = false
            defer { held = nil }
            return held
        }
        waiting?.resume()
    }

    func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
        let wait = lock.withLock { () -> Bool in
            calls.append((arguments, token))
            return holding
        }
        if wait {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let arrived = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                        held = continuation
                        defer { reached = nil }
                        return reached
                    }
                    arrived?.resume()
                }
            } onCancel: {
                self.lock.withLock { self.cancelled += 1 }
            }
        }
        return lock.withLock { answers.isEmpty ? OnePasswordExit(status: 1, output: "", errors: "no answer set") : answers.removeFirst() }
    }
}

private final class NoGitHub: GitHubConnecting, @unchecked Sendable {
    func start() async throws -> GitHubDeviceFlow.Code { throw CancellationError() }
    func token(for code: GitHubDeviceFlow.Code) async throws -> String { throw CancellationError() }
    func login(token: String) async throws -> String { throw CancellationError() }
}

@MainActor
private final class FakePasteboard: Pasteboard {
    var changeCount = 7
    var clears = 0
    func clear() { clears += 1; changeCount += 1 }
}

private final class NoBrowser: Browser {
    func open(_ url: URL, shown: @escaping @MainActor (Bool) -> Void, dismissed: @escaping @MainActor () -> Void) {}
    func close() {}
}

/// A keychain holding one 1Password connection, whose next read can be held at a gate until the
/// test lets it return, whose clear can be refused, and whose read can fail.
private final class GatedStore: ConnectionStore, @unchecked Sendable {
    private let lock = NSLock()
    private var held: Connection?
    private var refusing = false
    private var gated = false
    private var unreadable = false
    private let reached = DispatchSemaphore(value: 0)
    private let gate = DispatchSemaphore(value: 0)
    struct Refused: Error {}
    struct Unreadable: Error {}

    init(_ held: Connection?) { self.held = held }

    /// The next read waits at the gate.
    func holdNextRead() { lock.withLock { gated = true } }
    var failsReads: Bool {
        get { lock.withLock { unreadable } }
        set { lock.withLock { unreadable = newValue } }
    }

    var refuses: Bool {
        get { lock.withLock { refusing } }
        set { lock.withLock { refusing = newValue } }
    }
    var holds: Connection? { lock.withLock { held } }

    /// Waits, off the main actor, until a read is at the gate.
    func reach() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async { self.reached.wait(); continuation.resume() }
        }
    }
    func release() { gate.signal() }

    func load(_ service: ConnectionService) throws -> Connection? {
        let (connection, wait, fails) = lock.withLock { () -> (Connection?, Bool, Bool) in
            defer { gated = false }
            return (service == .onePassword ? held : nil, gated, unreadable)
        }
        if fails { throw Unreadable() }
        if wait { reached.signal(); gate.wait() }
        return connection
    }
    func save(_ connection: Connection, for service: ConnectionService) throws {
        lock.withLock { if service == .onePassword { held = connection } }
    }
    func clear(_ service: ConnectionService) throws {
        try lock.withLock {
            if refusing { throw Refused() }
            if service == .onePassword { held = nil }
        }
    }
}

private let token = "ops_" + String(repeating: "eyJhbGciOi", count: 8)
private let twoVaults = #"[{"id":"v1","name":"Homelab"},{"id":"v2","name":"Shared"}]"#

@MainActor
final class OnePasswordConnectionTests: XCTestCase {
    private var store: InMemoryConnectionStore!
    private var op: HeldOnePassword!
    private var pasteboard: FakePasteboard!

    override func setUp() async throws {
        store = InMemoryConnectionStore()
        op = HeldOnePassword()
        pasteboard = FakePasteboard()
    }

    private func connections() -> Connections {
        Connections(store: store, flow: NoGitHub(), onePassword: op, pasteboard: pasteboard, copy: { _ in }, browser: NoBrowser(), leftBehind: .isolated())
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    func testAPastedTokenIsCheckedWithVaultListAndSavedWithTheVaults() async throws {
        op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
        let connections = connections()
        connections.connectOnePassword(pasted: "  \(token)\n")
        XCTAssertEqual(connections.onePassword, .verifying)
        await settle()
        XCTAssertEqual(connections.onePassword, .connected(vaults: "Homelab, Shared"))
        XCTAssertEqual(op.calls.map(\.arguments), [["vault", "list", "--format", "json"]])
        XCTAssertEqual(op.calls.map(\.token), [token], "the token is trimmed and handed over as it was pasted")
        XCTAssertEqual(try store.load(.onePassword), Connection(token: token, account: "Homelab, Shared"))
        XCTAssertEqual(self.connections().onePassword, .connected(vaults: "Homelab, Shared"), "a relaunch reads it back")
    }

    /// The pasted token leaves the pasteboard once it is kept, and not before: a refused one stays
    /// for the person to see, and something copied since is not theirs to lose.
    func testThePasteboardIsClearedOnceTheTokenIsKept() async throws {
        op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
        let connections = connections()
        connections.connectOnePassword(pasted: token)
        await settle()
        XCTAssertEqual(connections.onePassword, .connected(vaults: "Homelab, Shared"))
        XCTAssertEqual(pasteboard.clears, 1)

        op.answer(OnePasswordExit(status: 1, output: "", errors: "[ERROR] no\n"))
        connections.connectOnePassword(pasted: token)
        await settle()
        XCTAssertEqual(pasteboard.clears, 1, "a refused token is not cleared")

        op.hold()
        op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
        connections.connectOnePassword(pasted: token)
        await op.reach()
        pasteboard.changeCount += 1
        op.release()
        await settle()
        XCTAssertEqual(pasteboard.clears, 1, "something copied since the paste is left alone")
    }

    /// Cancel, Disconnect and a sign-out end an `op` still running, not only its answer.
    func testLeavingACheckEndsTheRunningOp() async throws {
        for leave in ["cancel", "disconnect", "forget"] {
            store = InMemoryConnectionStore()
            op = HeldOnePassword()
            op.hold()
            op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
            let connections = connections()
            connections.connectOnePassword(pasted: token)
            await op.reach()
            switch leave {
            case "cancel": connections.cancelOnePassword()
            case "disconnect": connections.disconnectOnePassword()
            default: connections.forget()
            }
            await settle()
            XCTAssertEqual(op.cancelled, 1, leave)
            op.release()
            await settle()
            XCTAssertEqual(connections.onePassword, .disconnected, leave)
            XCTAssertNil(try store.load(.onePassword), leave)
        }
    }

    func testTextThatIsNotAServiceAccountTokenIsRefusedWithoutRunningOp() async {
        let connections = connections()
        for pasted in ["", "ghp_abc", "ops_", "ops_a b", "ops_a\nops_b", "hello ops_abc"] {
            connections.connectOnePassword(pasted: pasted)
            guard case let .failed(words) = connections.onePassword else { return XCTFail("\(pasted): \(connections.onePassword)") }
            XCTAssertTrue(words.contains("ops_"), words)
        }
        XCTAssertTrue(op.calls.isEmpty)
        XCTAssertNil(try store.load(.onePassword))
    }

    /// A token with a character outside `[A-Za-z0-9_]` after `ops_` is not a service-account
    /// token, and is refused without running `op`.
    func testATokenOutsideTheAlphabetIsRefused() {
        let connections = connections()
        connections.connectOnePassword(pasted: "ops_abc!")
        guard case let .failed(words) = connections.onePassword else { return XCTFail("\(connections.onePassword)") }
        XCTAssertTrue(words.contains("ops_"), words)
        XCTAssertTrue(op.calls.isEmpty)
        XCTAssertTrue(Connections.isServiceAccountToken(token), "the test's own token is refused")
        // Digits and underscores are in the alphabet too: a token shaped as 1Password's are, base64
        // with digits in it, and one with an underscore.
        for text in ["ops_eyJzaWduSW5BZGRyZXNzIjoibXkuMXBhc3N3b3JkLmNvbSJ9", "ops_a1_B2"] {
            XCTAssertTrue(Connections.isServiceAccountToken(text), text)
        }
        // Under 8 KiB: 8,191 bytes is one, 8,192 is not.
        XCTAssertTrue(Connections.isServiceAccountToken("ops_" + String(repeating: "a", count: 8187)))
        XCTAssertFalse(Connections.isServiceAccountToken("ops_" + String(repeating: "a", count: 8188)))
        for text in ["ops_abc!", "ops_a-b", "ops_a.b", "ops_a=b", "ops_a/b", "ops_é"] {
            XCTAssertFalse(Connections.isServiceAccountToken(text), text)
        }
    }

    func testARefusedTokenIsSaidAndNotSaved() async throws {
        op.answer(OnePasswordExit(status: 1, output: "", errors: "[ERROR] invalid token\n"))
        let connections = connections()
        connections.connectOnePassword(pasted: token)
        await settle()
        XCTAssertEqual(connections.onePassword, .failed("1Password refused the token: [ERROR] invalid token"))
        XCTAssertNil(try store.load(.onePassword))
    }

    func testAnAccountThatReachesNoVaultIsNotSaved() async throws {
        op.answer(OnePasswordExit(status: 0, output: "[]", errors: ""))
        let connections = connections()
        connections.connectOnePassword(pasted: token)
        await settle()
        guard case let .failed(words) = connections.onePassword else { return XCTFail("\(connections.onePassword)") }
        XCTAssertTrue(words.contains("no vault"), words)
        XCTAssertNil(try store.load(.onePassword))
    }

    /// A check walked away from — cancelled, or the phone signed out or taken over — saves nothing
    /// when op answers after it.
    func testACheckAnsweringAfterCancelOrForgetSavesNothing() async throws {
        for leave in ["cancel", "forget"] {
            store = InMemoryConnectionStore()
            op = HeldOnePassword()
            op.hold()
            op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
            let connections = connections()
            connections.connectOnePassword(pasted: token)
            await op.reach()
            if leave == "cancel" { connections.cancelOnePassword() } else { connections.forget() }
            XCTAssertEqual(connections.onePassword, .disconnected, leave)
            op.release()
            await settle()
            XCTAssertEqual(connections.onePassword, .disconnected, leave)
            XCTAssertNil(try store.load(.onePassword), leave)
        }
    }

    func testDisconnectAndForgetClearTheToken() async throws {
        try store.save(Connection(token: token, account: "Homelab"), for: .onePassword)
        let connections = connections()
        XCTAssertEqual(connections.onePassword, .connected(vaults: "Homelab"))
        connections.disconnectOnePassword()
        XCTAssertEqual(connections.onePassword, .disconnected)
        XCTAssertNil(try store.load(.onePassword))

        try store.save(Connection(token: token, account: "Homelab"), for: .onePassword)
        try store.save(Connection(token: "gho_x", account: "samdu"), for: .github)
        let again = self.connections()
        again.forget()
        XCTAssertNil(try store.load(.onePassword))
        XCTAssertNil(try store.load(.github))
        XCTAssertEqual(again.onePassword, .disconnected)
    }
}

final class SecretToolTests: XCTestCase {
    private func tool(connected: Bool = true, _ answers: OnePasswordExit...) -> (SecretTool, HeldOnePassword) {
        let op = HeldOnePassword()
        answers.forEach(op.answer)
        let store = InMemoryConnectionStore(connected ? [.onePassword: Connection(token: token, account: "Homelab")] : [:])
        return (SecretTool(store: store, onePassword: op, leftBehind: .isolated()), op)
    }

    func testEachCallAsksOpForAReadAndNothingElse() {
        XCTAssertEqual(SecretTool.parse(["vaults"])?.arguments, ["vault", "list", "--format", "json"])
        XCTAssertEqual(SecretTool.parse(["list"])?.arguments, ["item", "list", "--format", "json"])
        XCTAssertEqual(SecretTool.parse(["list", "Homelab"])?.arguments, ["item", "list", "--vault", "Homelab", "--format", "json"])
        XCTAssertEqual(SecretTool.parse(["get", "op://Homelab/Router/password"])?.arguments,
                       ["read", "--no-newline", "--", "op://Homelab/Router/password"])
        XCTAssertEqual(SecretTool.parse(["get", "op://Homelab/Router/admin/password"])?.arguments.last,
                       "op://Homelab/Router/admin/password")
        // A service account is refused an item without its vault, so `show` asks for none.
        XCTAssertNil(SecretTool.parse(["show", "Hexagonzone Kubeconfig"]))
        XCTAssertEqual(SecretTool.parse(["show", "i1", "Homelab"])?.arguments,
                       ["item", "get", "--vault", "Homelab", "--format", "json", "--", "i1"])
        // An item whose title starts with a dash is still an item: it follows `--`.
        XCTAssertEqual(SecretTool.parse(["show", "--reveal", "Homelab"])?.arguments,
                       ["item", "get", "--vault", "Homelab", "--format", "json", "--", "--reveal"])
        XCTAssertEqual(SecretTool.parse(["get", "op://Homelab/Hexagonzone Kubeconfig"]),
                       .file(vault: "Homelab", item: "Hexagonzone Kubeconfig"))
        XCTAssertEqual(SecretTool.parse(["get", "op://Homelab/Hexagonzone Kubeconfig"])?.arguments,
                       ["item", "get", "--vault", "Homelab", "--format", "json", "--", "Hexagonzone Kubeconfig"])
        XCTAssertEqual(SecretTool.Call.read("op://v/i/f"), ["read", "--no-newline", "--", "op://v/i/f"])
    }

    /// `op item get --format json` as op 2.34 prints it for a Document and for a login, with a
    /// value in every place one can be.
    private let document = #"""
    {"id": "6telhnrm", "title": "Hexagonzone Kubeconfig", "version": 2, "vault": {"id": "bayinlb3", "name": "Homelab"},
     "category": "DOCUMENT", "created_at": "2026-04-04T23:23:20Z",
     "fields": [{"id": "notesPlain", "type": "STRING", "purpose": "NOTES", "label": "notesPlain", "value": "NOTE-VALUE",
                 "reference": "op://Homelab/Hexagonzone Kubeconfig/notesPlain"}],
     "files": [{"id": "xwuczxfr", "name": "kubeconfig-fresh", "size": 2276,
                "content_path": "/v1/vaults/bayinlb3/items/6telhnrm/files/xwuczxfr/content"}]}
    """#
    private let login = #"""
    {"id": "i1", "title": "Router", "vault": {"id": "v1", "name": "Homelab"}, "category": "LOGIN",
     "sections": [{"id": "s1", "label": "Admin"}],
     "fields": [{"id": "username", "type": "STRING", "purpose": "USERNAME", "label": "username", "value": "USER-VALUE",
                 "reference": "op://Homelab/Router/username"},
                {"id": "password", "type": "CONCEALED", "purpose": "PASSWORD", "label": "password", "value": "PASS-VALUE",
                 "password_details": {"strength": "FANTASTIC", "history": ["OLD-VALUE"]}, "reference": "op://Homelab/Router/password"},
                {"id": "f3", "section": {"id": "s1", "label": "Admin"}, "type": "OTP", "label": "one-time\npassword", "value": "OTP-SEED",
                 "totp": "123456", "reference": "op://Homelab/Router/Admin/one-time password"},
                {"id": "f4", "type": "STRING", "label": "recovery key"}],
     "urls": [{"label": "website", "primary": true, "href": "https://URL-VALUE.example"}],
     "files": [{"id": "fa", "name": "a.pem", "size": 10}, {"id": "fb", "name": "b/c.pem", "size": 20, "section": {"id": "s1", "label": "Admin"}}]}
    """#

    /// #249: `show` names what an item holds — its fields and files, each with the reference
    /// `get` takes — and no value of any of them.
    func testShowNamesAnItemsFieldsAndFilesAndNoValue() async {
        let (tool, op) = tool(OnePasswordExit(status: 0, output: document, errors: ""), OnePasswordExit(status: 0, output: login, errors: ""))
        let shown = await tool.run(["show", "Hexagonzone Kubeconfig", "Homelab"])
        XCTAssertEqual(shown, .ok("""
        item | 6telhnrm | Hexagonzone Kubeconfig | DOCUMENT | Homelab
        field | notesPlain | STRING | NOTES | op://Homelab/Hexagonzone Kubeconfig/notesPlain
        file | kubeconfig-fresh | 2276 bytes | op://bayinlb3/6telhnrm/xwuczxfr

        """))
        let router = await tool.run(["show", "i1", "Homelab"])
        XCTAssertEqual(router, .ok("""
        item | i1 | Router | LOGIN | Homelab
        field | username | STRING | USERNAME | op://Homelab/Router/username
        field | password | CONCEALED | PASSWORD | op://Homelab/Router/password
        field | one-time password | OTP | section Admin | op://Homelab/Router/Admin/one-time password
        field | recovery key | STRING
        file | a.pem | 10 bytes | op://v1/i1/fa
        file | b/c.pem | 20 bytes | section Admin | op://v1/i1/fb

        """))
        for value in ["NOTE-VALUE", "USER-VALUE", "PASS-VALUE", "OLD-VALUE", "OTP-SEED", "123456", "URL-VALUE", "content_path", "/v1/vaults"] {
            XCTAssertFalse((shown.text + router.text).contains(value), "show answered \(value)")
        }
        XCTAssertEqual(op.calls.map(\.arguments), [["item", "get", "--vault", "Homelab", "--format", "json", "--", "Hexagonzone Kubeconfig"],
                                                   ["item", "get", "--vault", "Homelab", "--format", "json", "--", "i1"]])
    }

    func testShowOfSomethingThatIsNotAnItemIsSaid() async {
        let (tool, _) = tool(OnePasswordExit(status: 0, output: "[]", errors: ""),
                             OnePasswordExit(status: 1, output: "", errors: "[ERROR] \"Nope\" isn't an item\n"))
        let unreadable = await tool.run(["show", "x", "Homelab"])
        XCTAssertEqual(unreadable, .failed("op answered something unreadable\n"))
        let refused = await tool.run(["show", "Nope", "Homelab"])
        XCTAssertEqual(refused, .failed("op: [ERROR] \"Nope\" isn't an item\n"))
    }

    /// An item holding this connection's own token is refused whole, though `show` prints no value.
    func testShowOfAnItemHoldingTheTokenIsRefused() async {
        let holding = document.replacingOccurrences(of: "NOTE-VALUE", with: token)
        let (tool, _) = tool(OnePasswordExit(status: 0, output: holding, errors: ""))
        let reply = await tool.run(["show", "Hexagonzone Kubeconfig", "Homelab"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertFalse(reply.text.contains(token))
        XCTAssertFalse(reply.text.contains("kubeconfig-fresh"))
    }

    /// #249: from `list` to a Document's file in two calls, neither a guess: `get op://VAULT/ITEM`
    /// reads what the item holds and then its one file, by ids, exactly as `op` gave it.
    func testGetOfAnItemWithOneFileIsThatFile() async {
        let (tool, op) = tool(OnePasswordExit(status: 0, output: document, errors: ""),
                              OnePasswordExit(status: 0, output: "apiVersion: v1\nkind: Config\n", errors: ""))
        let reply = await tool.run(["get", "op://Homelab/Hexagonzone Kubeconfig"])
        XCTAssertEqual(reply, .ok("apiVersion: v1\nkind: Config\n"))
        XCTAssertEqual(op.calls.map(\.arguments), [["item", "get", "--vault", "Homelab", "--format", "json", "--", "Hexagonzone Kubeconfig"],
                                                   ["read", "--no-newline", "--", "op://bayinlb3/6telhnrm/xwuczxfr"]])
        XCTAssertEqual(op.calls.map(\.token), [token, token])
    }

    func testGetOfAnItemWithNoFileOrSeveralSaysWhichAndReadsNothing() async {
        let none = document.replacingOccurrences(of: #""files""#, with: #""attachments""#)
        let (tool, op) = tool(OnePasswordExit(status: 0, output: none, errors: ""), OnePasswordExit(status: 0, output: login, errors: ""),
                              OnePasswordExit(status: 0, output: "{}", errors: ""))
        let empty = await tool.run(["get", "op://Homelab/Hexagonzone Kubeconfig"])
        XCTAssertEqual(empty, .failed("Hexagonzone Kubeconfig holds no file: topo secret show 'Hexagonzone Kubeconfig' 'Homelab' lists its fields\n"))
        let several = await tool.run(["get", "op://Homelab/Router"])
        XCTAssertEqual(several, .usage("""
        Router holds 2 files; get one by its reference:
        file | a.pem | 10 bytes | op://v1/i1/fa
        file | b/c.pem | 20 bytes | section Admin | op://v1/i1/fb

        """))
        let unreadable = await tool.run(["get", "op://Homelab/Router"])
        XCTAssertEqual(unreadable, .failed("op answered something unreadable\n"))
        XCTAssertEqual(op.calls.count, 3, "no read followed an item with no one file")
    }

    /// The file's read is refused like any other: op's words, and the token never an answer.
    func testTheFilesReadIsJudgedLikeAnyOther() async {
        let (tool, _) = tool(OnePasswordExit(status: 0, output: document, errors: ""),
                             OnePasswordExit(status: 1, output: "", errors: "[ERROR] no file\n"),
                             OnePasswordExit(status: 0, output: document, errors: ""),
                             OnePasswordExit(status: 0, output: "token: \(token)\n", errors: ""))
        let refused = await tool.run(["get", "op://Homelab/Hexagonzone Kubeconfig"])
        XCTAssertEqual(refused, .failed("op: [ERROR] no file\n"))
        let holding = await tool.run(["get", "op://Homelab/Hexagonzone Kubeconfig"])
        XCTAssertEqual(holding.status, ToolReply.failed)
        XCTAssertFalse(holding.text.contains(token))
    }

    /// A sign-out while the item is being read ends the request before the file's read is made.
    @MainActor func testASignOutBetweenTheItemAndItsFileReadsNoFile() async {
        let op = HeldOnePassword()
        op.answer(OnePasswordExit(status: 0, output: document, errors: ""))
        op.answer(OnePasswordExit(status: 0, output: "apiVersion: v1\n", errors: ""))
        op.hold()
        let requests = SecretRequests()
        let tool = SecretTool(store: InMemoryConnectionStore([.onePassword: Connection(token: token, account: "Homelab")]),
                              onePassword: op, leftBehind: .isolated(), requests: requests)
        let asking = Task { await tool.run(["get", "op://Homelab/Hexagonzone Kubeconfig"]) }
        await op.reach()
        requests.clearing {}
        op.release()
        let reply = await asking.value
        XCTAssertEqual(reply, SecretRequests.stopped)
        XCTAssertEqual(op.calls.count, 1, "the file was read after the clear")
    }

    /// While a clear the keychain refused at an earlier sign-out stands, `op` is not run with the
    /// token that login connected, whoever asks.
    func testARefusedClearAtAnEarlierSignOutRunsNoOp() async {
        let op = HeldOnePassword()
        let leftBehind = ConnectionsLeftBehind.isolated()
        leftBehind.words = "the connections' tokens could not be removed from this phone's keychain: -25308"
        let store = InMemoryConnectionStore([.onePassword: Connection(token: token, account: "Homelab")])
        let tool = SecretTool(store: store, onePassword: op, leftBehind: leftBehind)
        let reply = await tool.run(["vaults"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertTrue(reply.text.contains("could not be removed"), reply.text)
        XCTAssertTrue(op.calls.isEmpty, "op ran with an earlier login's token")
    }

    private let refusedWords = "the connections' tokens could not be removed from this phone's keychain"

    /// Settings and `topo secret` as the app wires them: one keychain, one record of a refused
    /// clear, one set of requests in flight.
    @MainActor private func wired(_ store: GatedStore, _ op: HeldOnePassword) -> (Connections, SecretTool) {
        let leftBehind = ConnectionsLeftBehind.isolated()
        let connections = Connections(store: store, flow: NoGitHub(), onePassword: HeldOnePassword(), pasteboard: FakePasteboard(),
                                      copy: { _ in }, browser: NoBrowser(), leftBehind: leftBehind)
        return (connections, SecretTool(store: store, onePassword: op, leftBehind: leftBehind, requests: connections.secrets))
    }

    /// A sign-out while a request is reading the token, its clear refused: the request is ended
    /// before `op` runs with a token of a login that is gone, and the next is refused.
    @MainActor func testASignOutWhileTheTokenIsReadRunsNoOp() async {
        let op = HeldOnePassword()
        op.answer(OnePasswordExit(status: 0, output: twoVaults, errors: ""))
        let store = GatedStore(Connection(token: token, account: "Homelab"))
        let (connections, tool) = wired(store, op)
        store.holdNextRead()
        let request = Task { await tool.run(["vaults"]) }
        await store.reach()
        store.refuses = true
        connections.forget()
        store.release()
        let reply = await request.value
        XCTAssertEqual(reply, SecretRequests.stopped)
        XCTAssertTrue(op.calls.isEmpty, "op ran with an earlier login's token")
        let next = await tool.run(["vaults"])
        XCTAssertTrue(next.text.contains(refusedWords), next.text)
        XCTAssertTrue(op.calls.isEmpty)
    }

    /// A sign-out while `op` runs: `op` is cancelled and its answer never reaches the mind, whether
    /// the keychain refuses the clear or not.
    @MainActor func testASignOutWhileOpRunsEndsItAndKeepsItsAnswer() async {
        for refuses in [true, false] {
            let op = HeldOnePassword()
            op.answer(OnePasswordExit(status: 0, output: "hunter2", errors: ""))
            op.hold()
            let store = GatedStore(Connection(token: token, account: "Homelab"))
            let (connections, tool) = wired(store, op)
            let request = Task { await tool.run(["get", "op://Homelab/Router/password"]) }
            await op.reach()
            store.refuses = refuses
            connections.forget()
            op.release()
            let reply = await request.value
            XCTAssertEqual(reply, SecretRequests.stopped, "refused: \(refuses)")
            XCTAssertEqual(op.cancelled, 1, "op was not ended; refused: \(refuses)")
        }
    }

    /// The other order: a request that answered before the sign-out keeps its answer, and the
    /// sign-out's refused clear stops the next.
    @MainActor func testARequestAnsweredBeforeASignOutKeepsItsAnswer() async {
        let op = HeldOnePassword()
        op.answer(OnePasswordExit(status: 0, output: "hunter2", errors: ""))
        let store = GatedStore(Connection(token: token, account: "Homelab"))
        let (connections, tool) = wired(store, op)
        let reply = await tool.run(["get", "op://Homelab/Router/password"])
        XCTAssertEqual(reply, .ok("hunter2\n"))
        store.refuses = true
        connections.forget()
        let next = await tool.run(["get", "op://Homelab/Router/password"])
        XCTAssertTrue(next.text.contains(refusedWords), next.text)
        XCTAssertEqual(op.calls.count, 1)
    }

    /// Disconnect ends a request in flight the same way.
    @MainActor func testADisconnectWhileOpRunsEndsIt() async {
        let op = HeldOnePassword()
        op.answer(OnePasswordExit(status: 0, output: "hunter2", errors: ""))
        op.hold()
        let store = GatedStore(Connection(token: token, account: "Homelab"))
        let (connections, tool) = wired(store, op)
        let request = Task { await tool.run(["get", "op://Homelab/Router/password"]) }
        await op.reach()
        connections.disconnectOnePassword()
        op.release()
        let reply = await request.value
        XCTAssertEqual(reply, SecretRequests.stopped)
        XCTAssertEqual(op.cancelled, 1)
        XCTAssertNil(store.holds)
    }

    /// A keychain whose read fails at launch is said on the 1Password row, not shown as
    /// disconnected.
    @MainActor func testAnUnreadableKeychainIsSaidOnTheRow() {
        let store = GatedStore(Connection(token: token, account: "Homelab"))
        store.failsReads = true
        let (connections, _) = wired(store, HeldOnePassword())
        guard case let .failed(words) = connections.onePassword else { return XCTFail("not failed: \(connections.onePassword)") }
        XCTAssertTrue(words.contains("could not be read"), words)
    }

    /// A field whose value is the service account's own token is refused like the token itself,
    /// and so is any answer holding it.
    func testTheTokenAsAFieldsValueIsNeverAnswered() async {
        let (tool, _) = tool(OnePasswordExit(status: 0, output: token, errors: ""),
                             OnePasswordExit(status: 0, output: "prefix \(token) suffix", errors: ""),
                             OnePasswordExit(status: 0, output: #"[{"id":"v1","name":"\#(token)"}]"#, errors: ""))
        for arguments in [["get", "op://Homelab/Topo/credential"], ["get", "op://Homelab/Topo/notes"], ["vaults"]] {
            let reply = await tool.run(arguments)
            XCTAssertEqual(reply.status, ToolReply.failed, "\(arguments)")
            XCTAssertFalse(reply.text.contains(token), "\(arguments) answered the token")
        }
    }

    /// A clear the keychain refused leaves the row failed with Disconnect still offered, and
    /// Disconnect tries the clear again: once the keychain lets it, the token is gone.
    @MainActor func testAFailedClearKeepsDisconnectWhichTriesItAgain() {
        XCTAssertTrue(ConnectionsView.onePasswordActions(.failed("x")).contains(.disconnect))
        XCTAssertTrue(ConnectionsView.onePasswordActions(.failed("x")).contains(.paste))
        XCTAssertEqual(ConnectionsView.onePasswordActions(.connected(vaults: "Homelab")), [.disconnect])
        XCTAssertFalse(ConnectionsView.onePasswordActions(.disconnected).contains(.disconnect))

        let store = GatedStore(Connection(token: token, account: "Homelab"))
        let connections = Connections(store: store, flow: NoGitHub(), onePassword: HeldOnePassword(), pasteboard: FakePasteboard(),
                                      copy: { _ in }, browser: NoBrowser(), leftBehind: .isolated())
        XCTAssertEqual(connections.onePassword, .connected(vaults: "Homelab"))
        store.refuses = true
        connections.disconnectOnePassword()
        guard case .failed = connections.onePassword else { return XCTFail("not failed: \(connections.onePassword)") }
        XCTAssertNotNil(store.holds)
        store.refuses = false
        connections.disconnectOnePassword()
        XCTAssertEqual(connections.onePassword, .disconnected)
        XCTAssertNil(store.holds, "the retried Disconnect left the token")
    }

    func testAnythingElseIsUsage() {
        for arguments in [[], ["read", "op://a/b/c"], ["list", "--account", "x"], ["list", ""], ["list", "a", "b"],
                          ["get"], ["get", "Homelab/Router/password"], ["get", "op://a"], ["get", "op://a/"], ["get", "op://-a/b"],
                          ["get", "op://a//c"], ["show"], ["show", ""], ["show", "a"], ["show", "a\nb"], ["show", "a", "--vault"], ["show", "a", ""],
                          ["show", "a", "b", "c"],
                          ["get", "op://a/b/c/d/e"], ["get", "op://a/b/c\n"], ["get", "op://a/b/c", "--reveal"],
                          ["vaults", "x"], ["item", "delete", "x"], ["signin"]] {
            XCTAssertNil(SecretTool.parse(arguments), "\(arguments)")
        }
    }

    func testVaultsListAndGetAnswerOpsOutputAndHandOverTheToken() async {
        let (tool, op) = tool(OnePasswordExit(status: 0, output: twoVaults, errors: ""),
                              OnePasswordExit(status: 0, output: #"[{"id":"i1","title":"Router","category":"LOGIN","vault":{"name":"Homelab"}}]"#, errors: ""),
                              OnePasswordExit(status: 0, output: "hunter2", errors: ""))
        let vaults = await tool.run(["vaults"])
        XCTAssertEqual(vaults.status, 0)
        XCTAssertTrue(vaults.text.contains("v1") && vaults.text.contains("Homelab") && vaults.text.contains("Shared"), vaults.text)
        let list = await tool.run(["list"])
        XCTAssertTrue(list.text.contains("i1") && list.text.contains("Router") && list.text.contains("LOGIN"), list.text)
        let get = await tool.run(["get", "op://Homelab/Router/password"])
        XCTAssertEqual(get, .ok("hunter2\n"))
        XCTAssertEqual(op.calls.map(\.token), [token, token, token])
        for reply in [vaults, list, get] { XCTAssertFalse(reply.text.contains(token), "the token is never answered") }
    }

    func testNotConnectedIsSaidAndOpNeverRuns() async {
        let (tool, op) = tool(connected: false)
        let reply = await tool.run(["vaults"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, SecretTool.notConnected)
        XCTAssertTrue(op.calls.isEmpty)
    }

    func testOpsRefusalIsItsErrorLinesWithoutItsNotes() async {
        let (tool, _) = tool(OnePasswordExit(status: 1, output: "", errors: """
        couldn't start daemon: operation not permitted
        Using configuration at non-standard location "/tmp/tmp.cJFAhj"
        [ERROR] 2026/09/27 18:27:00 could not read secret 'op://Homelab/x/password': no item matched
        """))
        let reply = await tool.run(["get", "op://Homelab/x/password"])
        XCTAssertEqual(reply.text, "op: [ERROR] 2026/09/27 18:27:00 could not read secret 'op://Homelab/x/password': no item matched\n")
    }

    func testOpsRefusalIsSaidInItsWords() async {
        let (tool, _) = tool(OnePasswordExit(status: 1, output: "", errors: "[ERROR] \"Nope\" isn't an item\n"))
        let reply = await tool.run(["get", "op://Homelab/Nope/password"])
        XCTAssertEqual(reply.status, ToolReply.failed)
        XCTAssertEqual(reply.text, "op: [ERROR] \"Nope\" isn't an item\n")
    }
}

/// `GuestOnePassword`: `op` installed before every run, the token handed to the run and never an
/// argument, and never in what comes back.
final class GuestOnePasswordTests: XCTestCase {
    private final class Steps: @unchecked Sendable {
        let lock = NSLock()
        var steps: [String] = []
        var arguments: [[String]] = []
        func add(_ step: String) { lock.withLock { steps.append(step) } }
    }

    func testOpIsInstalledFirstAndTheTokenIsNeverAnArgumentOrAnAnswer() async throws {
        let steps = Steps()
        let runner = GuestOnePassword(install: { steps.add("install") }, runner: { arguments, handed in
            steps.add("run")
            steps.lock.withLock { steps.arguments.append(arguments) }
            XCTAssertEqual(handed, token)
            return Guest.Exit(status: 1, output: "", errors: "[ERROR] \(handed) is not valid\n")
        })
        let exit = try await runner.run(["vault", "list", "--format", "json"], token: token)
        XCTAssertEqual(steps.steps, ["install", "run"], "op is installed at its pin before it runs")
        XCTAssertEqual(steps.arguments, [["vault", "list", "--format", "json"]])
        XCTAssertFalse(steps.arguments.joined().contains(token))
        XCTAssertEqual(exit.errors, "[ERROR] [token] is not valid\n")
    }

    func testAFailedInstallRunsNothing() async {
        let steps = Steps()
        struct Refused: Error {}
        let runner = GuestOnePassword(install: { throw Refused() }, runner: { _, _ in
            steps.add("run")
            return Guest.Exit(status: 0, output: "", errors: "")
        })
        do {
            _ = try await runner.run(["vault", "list"], token: token)
            XCTFail("a failed install ran op")
        } catch {}
        XCTAssertTrue(steps.steps.isEmpty)
    }

    /// A check cancelled while `op` is installing (the first connect downloads it) runs no `op`,
    /// even when the install itself goes on to finish.
    func testACancelDuringTheInstallRunsNoOp() async throws {
        let steps = Steps()
        let gate = Gate()
        let runner = GuestOnePassword(install: { steps.add("install"); await gate.wait() }, runner: { _, _ in
            steps.add("run")
            return Guest.Exit(status: 0, output: "[]", errors: "")
        })
        let token = token
        let check = Task { try await runner.run(["vault", "list"], token: token) }
        for _ in 0..<200 where steps.lock.withLock({ steps.steps.isEmpty }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        check.cancel()
        gate.open()
        do {
            _ = try await check.value
            XCTFail("a check cancelled during the install answered")
        } catch is CancellationError {}
        XCTAssertEqual(steps.steps, ["install"], "a check cancelled during the install ran op")
    }

    /// A download waiting for a network answers nothing: a bounded run says where it stands, runs
    /// no `op`, and leaves an install that is ready in time alone.
    func testABoundedRunSaysWhereTheInstallStands() async throws {
        let steps = Steps()
        let exit: @Sendable ([String], String) async throws -> Guest.Exit = { _, _ in
            steps.add("run")
            return Guest.Exit(status: 0, output: "[]", errors: "")
        }
        let waiting = GuestOnePassword(install: { try await Task.sleep(for: .seconds(3600)) }, runner: exit,
                                       installBound: .milliseconds(20), standing: { "waiting for a network the data settings allow" })
        do {
            _ = try await waiting.run(["vault", "list"], token: token)
            XCTFail("a run answered with op not installed")
        } catch let error as GuestOnePassword.NotReady {
            XCTAssertTrue("\(error)".contains("waiting for a network the data settings allow"), "\(error)")
        }
        XCTAssertTrue(steps.steps.isEmpty, "op ran before it was installed")

        let ready = GuestOnePassword(install: {}, runner: exit, installBound: .seconds(60), standing: { "" })
        let answered = try await ready.run(["vault", "list"], token: token)
        XCTAssertEqual(answered.output, "[]")
        XCTAssertLessThan(GuestOnePassword.toolBound, ToolService.defaultBound)
    }

    /// A wait the test opens, which cancellation does not end: the shared install goes on.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var opened = false
        private var waiting: CheckedContinuation<Void, Never>?

        func wait() async {
            await withCheckedContinuation { continuation in
                let now = lock.withLock { () -> Bool in
                    if opened { return true }
                    waiting = continuation
                    return false
                }
                if now { continuation.resume() }
            }
        }

        func open() {
            let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                opened = true
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume()
        }
    }
}
