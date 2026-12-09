import Foundation
import Testing
import TopoAuth
import TopoTools
@testable import TopoMind

/// The hub's Connections: the rows as the keychain holds them, a pasted 1Password token checked
/// before it is kept, and Disconnect everywhere.
@MainActor @Suite struct HubConnectionsTests {
    private static let token = "ops_hub_test_token"
    private static let twoVaults = #"[{"id":"v1","name":"Homelab"},{"id":"v2","name":"Shared"}]"#

    /// `op` answering what the test set, after a gate the test can hold.
    private final class HeldOp: OnePasswordRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [OnePasswordExit] = []
        private var calls: [(arguments: [String], token: String)] = []
        private var gate: CheckedContinuation<Void, Never>?
        private var holding = false

        func answer(_ exit: OnePasswordExit) { lock.withLock { answers.append(exit) } }
        func hold() { lock.withLock { holding = true } }
        var called: [(arguments: [String], token: String)] { lock.withLock { calls } }
        var waiting: Bool { lock.withLock { gate != nil } }

        func release() {
            let gate = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                holding = false
                defer { self.gate = nil }
                return self.gate
            }
            gate?.resume()
        }

        func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
            let wait = lock.withLock { () -> Bool in
                calls.append((arguments, token))
                return holding
            }
            if wait { await withCheckedContinuation { continuation in lock.withLock { gate = continuation } } }
            return lock.withLock { answers.isEmpty ? OnePasswordExit(status: 1, output: "", errors: "no answer set") : answers.removeFirst() }
        }
    }

    private func settled(_ connections: HubConnections) async {
        for _ in 0..<400 where connections.onePassword == .verifying { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aPastedTokenIsCheckedWithVaultListAndKeptWithTheVaults() async throws {
        let store = InMemoryConnectionStore()
        let op = HeldOp()
        op.answer(OnePasswordExit(status: 0, output: Self.twoVaults, errors: ""))
        var cleared = 0
        let connections = HubConnections(store: store, op: op, pasteboardChanges: { 7 }, clearPasteboard: { cleared += 1 })
        connections.connectOnePassword(pasted: " \(Self.token)\n")
        #expect(connections.onePassword == .verifying)
        await settled(connections)
        #expect(connections.onePassword == .connected(vaults: "Homelab, Shared"))
        #expect(try store.load(.onePassword) == Connection(token: Self.token, account: "Homelab, Shared"))
        #expect(op.called.map(\.arguments) == [OnePasswordVaults.arguments])
        #expect(op.called.map(\.token) == [Self.token])
        #expect(cleared == 1, "the token left on the pasteboard")
    }

    @Test func textThatIsNotATokenRunsNoOp() async {
        let op = HeldOp()
        let connections = HubConnections(store: InMemoryConnectionStore(), op: op)
        connections.connectOnePassword(pasted: "ops_abc def")
        guard case .failed = connections.onePassword else { return #expect(Bool(false), "\(connections.onePassword)") }
        #expect(op.called.isEmpty)
    }

    @Test func aRefusedTokenOrOneReachingNoVaultIsNotKept() async throws {
        let store = InMemoryConnectionStore()
        let op = HeldOp()
        op.answer(OnePasswordExit(status: 1, output: "", errors: "[ERROR] invalid token\n"))
        op.answer(OnePasswordExit(status: 0, output: "[]", errors: ""))
        let connections = HubConnections(store: store, op: op)
        connections.connectOnePassword(pasted: Self.token)
        await settled(connections)
        #expect(connections.onePassword == .failed("1Password refused the token: [ERROR] invalid token"))
        connections.connectOnePassword(pasted: Self.token)
        await settled(connections)
        guard case .failed(let words) = connections.onePassword else { return #expect(Bool(false)) }
        #expect(words.contains("no vault"))
        #expect(try store.load(.onePassword) == nil)
    }

    @Test func aCheckWalkedAwayFromKeepsNothing() async throws {
        let store = InMemoryConnectionStore()
        let op = HeldOp()
        op.answer(OnePasswordExit(status: 0, output: Self.twoVaults, errors: ""))
        op.hold()
        let connections = HubConnections(store: store, op: op)
        connections.connectOnePassword(pasted: Self.token)
        for _ in 0..<400 where !op.waiting { try await Task.sleep(for: .milliseconds(5)) }
        connections.cancelOnePassword()
        #expect(connections.onePassword == .disconnected)
        op.release()
        try await Task.sleep(for: .milliseconds(50))
        #expect(connections.onePassword == .disconnected)
        #expect(try store.load(.onePassword) == nil)
    }

    /// A token another device connected, synced in after the rows were read, is shown as the
    /// menu opens; Disconnect removes it everywhere it synced.
    @Test func aSyncedTokenIsShownAndDisconnectRemovesItEverywhere() throws {
        let store = InMemoryConnectionStore()
        let connections = HubConnections(store: store, op: HeldOp())
        #expect(connections.onePassword == .disconnected)
        #expect(connections.github == .disconnected)
        try store.save(Connection(token: Self.token, account: "Homelab"), for: .onePassword)
        try store.save(Connection(token: "gho_x", account: "samdu"), for: .github)
        connections.refresh()
        #expect(connections.onePassword == .connected(vaults: "Homelab"))
        #expect(connections.github == .connected(login: "samdu"))
        let synced = InMemoryConnectionStore([.onePassword: Connection(token: Self.token, account: "Homelab"),
                                              .github: Connection(token: "gho_x", account: "samdu")],
                                             synced: [.onePassword, .github])
        let elsewhere = HubConnections(store: synced, op: HeldOp())
        elsewhere.disconnectOnePassword()
        elsewhere.disconnectGitHub()
        #expect(try synced.load(.onePassword) == nil)
        #expect(try synced.load(.github) == nil)
        #expect(elsewhere.onePassword == .disconnected)
        #expect(elsewhere.github == .disconnected)
    }

    /// A Disconnect while `topo secret` runs ends the request, which answers nothing it read.
    @Test func aDisconnectWhileASecretIsReadEndsIt() async throws {
        let store = InMemoryConnectionStore([.onePassword: Connection(token: Self.token, account: "Homelab")])
        let op = HeldOp()
        op.answer(OnePasswordExit(status: 0, output: "hunter2", errors: ""))
        op.hold()
        let connections = HubConnections(store: store, op: op)
        let tool = SecretTool(store: store, onePassword: op, refusal: { nil }, requests: connections.secrets, connectIn: SecretTool.hub)
        let asking = Task { await tool.run(["get", "op://Homelab/Router/password"]) }
        for _ in 0..<400 where !op.waiting { try await Task.sleep(for: .milliseconds(5)) }
        connections.disconnectOnePassword()
        op.release()
        #expect(await asking.value == SecretRequests.stopped)
        #expect(try store.load(.onePassword) == nil)
    }

    /// A row that cannot be read says so, and is not shown as disconnected.
    @Test func anUnreadableKeychainIsSaid() {
        struct Unreadable: ConnectionStore {
            struct Refused: Error {}
            func load(_ service: ConnectionService) throws -> Connection? { throw Refused() }
            func save(_ connection: Connection, for service: ConnectionService) throws {}
            func clear(_ service: ConnectionService) throws {}
        }
        let connections = HubConnections(store: Unreadable(), op: HeldOp())
        guard case .failed = connections.onePassword, case .failed = connections.github else {
            return #expect(Bool(false), "\(connections.onePassword) \(connections.github)")
        }
    }

    /// A row that could not be read is read again as the pane opens: a keychain locked at launch
    /// and a token synced since are shown once it answers.
    @Test func aRowThatCouldNotBeReadIsReadAgain() {
        final class Locked: ConnectionStore, @unchecked Sendable {
            struct Refused: Error {}
            let lock = NSLock()
            var open = false
            let inner = InMemoryConnectionStore()
            func load(_ service: ConnectionService) throws -> Connection? {
                guard lock.withLock({ open }) else { throw Refused() }
                return try inner.load(service)
            }
            func save(_ connection: Connection, for service: ConnectionService) throws { try inner.save(connection, for: service) }
            func clear(_ service: ConnectionService) throws { try inner.clear(service) }
        }
        let store = Locked()
        let connections = HubConnections(store: store, op: HeldOp())
        guard case .failed = connections.github, case .failed = connections.onePassword else {
            return #expect(Bool(false), "\(connections.github) \(connections.onePassword)")
        }
        try? store.inner.save(Connection(token: "gho_x", account: "octo"), for: .github)
        try? store.inner.save(Connection(token: Self.token, account: "Homelab"), for: .onePassword)
        store.lock.withLock { store.open = true }
        connections.refresh()
        #expect(connections.github == .connected(login: "octo"))
        #expect(connections.onePassword == .connected(vaults: "Homelab"))
    }

    /// A pasted token refused is said until the person acts: the pane's opening again does not
    /// replace the reason with the keychain's standing.
    @Test func aRefusedPasteIsKeptAcrossARefresh() async {
        let op = HeldOp()
        op.answer(OnePasswordExit(status: 1, output: "", errors: "[ERROR] invalid token\n"))
        let connections = HubConnections(store: InMemoryConnectionStore(), op: op)
        connections.connectOnePassword(pasted: Self.token)
        await settled(connections)
        guard case .failed = connections.onePassword else { return #expect(Bool(false), "\(connections.onePassword)") }
        connections.refresh()
        guard case .failed = connections.onePassword else { return #expect(Bool(false), "the refusal's words were dropped") }
    }

    /// A clear the keychain refused is said until a retry gets through: the pane's opening does
    /// not paper over it with the token still standing.
    @Test func aRefusedClearIsKeptAcrossARefresh() {
        final class Stuck: ConnectionStore, @unchecked Sendable {
            struct Refused: Error {}
            let inner = InMemoryConnectionStore([.github: Connection(token: "gho_x", account: "octo")])
            func load(_ service: ConnectionService) throws -> Connection? { try inner.load(service) }
            func save(_ connection: Connection, for service: ConnectionService) throws { try inner.save(connection, for: service) }
            func clear(_ service: ConnectionService) throws { throw Refused() }
        }
        let connections = HubConnections(store: Stuck(), op: HeldOp())
        connections.disconnectGitHub()
        guard case .failed = connections.github else { return #expect(Bool(false), "\(connections.github)") }
        connections.refresh()
        guard case .failed = connections.github else { return #expect(Bool(false), "the refused clear's words were dropped") }
    }
}
