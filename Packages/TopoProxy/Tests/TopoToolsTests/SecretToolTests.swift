import Foundation
import Testing
import TopoAuth
import TopoTools

/// `topo secret` as the hub serves it: the shared tool over a store and an `op` of the suite's
/// own. The phone's wiring (its refused clears, its sign-outs) is `Tests/Client`'s.
@Suite struct SharedSecretToolTests {
    private static let token = "ops_shared_test_token"

    /// `op` answering what the test set, recording each call.
    private final class ScriptedOp: OnePasswordRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [OnePasswordExit]
        private(set) var calls: [(arguments: [String], token: String)] = []

        init(_ answers: [OnePasswordExit]) { self.answers = answers }

        var called: [(arguments: [String], token: String)] { lock.withLock { calls } }

        func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
            lock.withLock {
                calls.append((arguments, token))
                return answers.isEmpty ? OnePasswordExit(status: 1, output: "", errors: "no answer set") : answers.removeFirst()
            }
        }
    }

    private func tool(connected: Bool = true, _ answers: OnePasswordExit...) -> (SecretTool, ScriptedOp) {
        let op = ScriptedOp(answers)
        let store = InMemoryConnectionStore(connected ? [.onePassword: Connection(token: Self.token, account: "Homelab")] : [:])
        return (SecretTool(store: store, onePassword: op, refusal: { nil }, requests: SecretRequests(), connectIn: SecretTool.hub), op)
    }

    @Test func notConnectedSaysWhereOnTheHubAndRunsNoOp() async {
        let (tool, op) = tool(connected: false)
        let reply = await tool.run(["vaults"])
        #expect(reply.status == ToolReply.failed)
        #expect(reply.text == SecretTool.notConnected(in: SecretTool.hub))
        #expect(reply.text.contains("Topo Hub's menu"))
        #expect(op.called.isEmpty)
    }

    @Test func theCallsAnswerOpsOutputWithTheTokenHandedOverAndNeverAnswered() async {
        let (tool, op) = tool(OnePasswordExit(status: 0, output: #"[{"id":"v1","name":"Homelab"}]"#, errors: ""),
                              OnePasswordExit(status: 0, output: #"[{"id":"i1","title":"Router","category":"LOGIN","vault":{"name":"Homelab"}}]"#, errors: ""),
                              OnePasswordExit(status: 0, output: "hunter2", errors: ""),
                              OnePasswordExit(status: 0, output: "token: \(Self.token)", errors: ""))
        #expect(await tool.run(["vaults"]) == .ok("v1 | Homelab\n"))
        #expect(await tool.run(["list", "Homelab"]) == .ok("i1 | Router | LOGIN | Homelab\n"))
        #expect(await tool.run(["get", "op://Homelab/Router/password"]) == .ok("hunter2\n"))
        let leaked = await tool.run(["get", "op://Homelab/Router/notes"])
        #expect(leaked.status == ToolReply.failed)
        #expect(!leaked.text.contains(Self.token))
        #expect(op.called.map(\.arguments) == [["vault", "list", "--format", "json"],
                                                ["item", "list", "--vault", "Homelab", "--format", "json"],
                                                ["read", "--no-newline", "--", "op://Homelab/Router/password"],
                                                ["read", "--no-newline", "--", "op://Homelab/Router/notes"]])
        #expect(op.called.allSatisfy { $0.token == Self.token && !$0.arguments.joined().contains(Self.token) })
    }

    @Test func showWithholdsEveryValue() async {
        let item = #"{"id":"i1","title":"Router","category":"LOGIN","vault":{"id":"v1","name":"Homelab"},"#
            + #""fields":[{"id":"password","label":"password","type":"CONCEALED","purpose":"PASSWORD","value":"hunter2","reference":"op://Homelab/Router/password"}]}"#
        let (tool, _) = tool(OnePasswordExit(status: 0, output: item, errors: ""))
        let reply = await tool.run(["show", "Router", "Homelab"])
        #expect(reply.status == 0)
        #expect(!reply.text.contains("hunter2"))
        #expect(reply.text.contains("field | password | CONCEALED | PASSWORD | op://Homelab/Router/password"))
    }

    @Test func aRefusalIsOpsErrorLines() async {
        let (tool, _) = tool(OnePasswordExit(status: 1, output: "", errors: "Using configuration at non-standard location \"/x\"\n[ERROR] no item matched\n"))
        #expect(await tool.run(["get", "op://Homelab/x/password"]) == .failed("op: [ERROR] no item matched\n"))
    }

    @Test func aClearWhileOpRunsAnswersNothingItRead() async {
        let requests = SecretRequests()
        let store = InMemoryConnectionStore([.onePassword: Connection(token: Self.token, account: "Homelab")])
        let started = AsyncStream<Void>.makeStream()
        struct Slow: OnePasswordRunning {
            let started: AsyncStream<Void>.Continuation
            func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
                started.yield()
                try await Task.sleep(for: .seconds(30))
                return OnePasswordExit(status: 0, output: "late", errors: "")
            }
        }
        let tool = SecretTool(store: store, onePassword: Slow(started: started.continuation), refusal: { nil },
                              requests: requests, connectIn: SecretTool.hub)
        let asking = Task { await tool.run(["get", "op://Homelab/Router/password"]) }
        for await _ in started.stream { break }
        requests.clearing { try? store.clear(.onePassword) }
        #expect(await asking.value == SecretRequests.stopped)
    }

    @Test func aServiceAccountTokenIsOpsAndItsAlphabetAlone() {
        #expect(Connection.isServiceAccountToken(Self.token))
        for text in ["ops_", "ops_a b", "ops_a\n", "op_abc", "ops_abc-", "ops_é", "ops_" + String(repeating: "a", count: 8188)] {
            #expect(!Connection.isServiceAccountToken(text), "\(text.prefix(20))")
        }
    }
}
