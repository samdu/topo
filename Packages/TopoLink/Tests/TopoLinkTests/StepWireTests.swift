import Foundation
import Network
import Testing
import TopoCore
import TopoCoreTesting
@testable import TopoLink

/// A phone's `step` request for one tool call in full: parsed only whole, answered over the
/// channel from what the hub keeps, in lines within the frame limit, and answered `no` on the
/// plain port, for a call not kept, and to a key the hub does not hold.
@Suite(.serialized) struct StepWireTests {
    let hub = DeviceID("mac-hub")

    private func lease(_ port: UInt16, epoch: Int64 = 3) -> Lease {
        Lease(holder: hub, endpoint: "127.0.0.1:\(port)", epoch: epoch, expiresAt: Date().addingTimeInterval(60))
    }

    /// A step goes wherever a nudge goes: with local network access refused it is fetched over
    /// the key's public endpoint, and only a key with none is gated. The LAN candidate is a
    /// listener of its own, apart from the public one, so a step that tried the LAN host despite
    /// the refusal is seen there.
    @Test func aStepGoesToThePublicEndpointAsANudgeDoes() async throws {
        let thought = StepContent(input: "Weighing the 5 pm train.", ok: true)
        let minted = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, epoch in epoch == 3 },
                                          nudged: { _, _, _, _ in false },
                                          stepped: { _, _, mark, id in mark == "ab12cd34" && id == "thought-2" ? thought : nil })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let secure = try #require(await server.securePort)
        let lan = try await SilentListener()
        defer { lan.stop() }
        let bound = minted.on(port: lan.port)
        let db = InMemoryRecordDatabase()
        try await bound.save(to: db)
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "thought-2", keys: NudgeKeys(), in: db,
                                    reachable: { _, _ in false }) == .unreached("gated"))
        try await bound.reached(at: "127.0.0.1:\(secure)").save(to: db)
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "thought-2", keys: NudgeKeys(), in: db,
                                    reachable: { _, _ in false }) == .step(thought))
        #expect(lan.taken == 0, "the LAN host was tried though local network access was refused")
    }

    @Test func aStepRequestIsParsedOnlyWhole() {
        #expect(ProbeWire.parse("step mac-hub 3 ab12cd34 toolu_01AB\n") == .step(hub, 3, mark: "ab12cd34", id: "toolu_01AB"))
        for line in ["step mac-hub 3 ab12cd34", "step mac-hub x ab12cd34 toolu_1", "step mac-hub 3 ab-12 toolu_1",
                     "step mac-hub 3 ab12cd34 ../etc", "step mac-hub 3 ab12cd34 toolu_1 more",
                     "step mac-hub 3 ab12cd34 " + String(repeating: "a", count: StepLine.idMaximum + 1)] {
            #expect(ProbeWire.parse(line) == nil, "\(line)")
        }
    }

    @Test func theChannelAnswersAKeptCallInLinesAndNoOtherwise() async throws {
        let big = StepContent(input: "command: cat log\ndescription: Read the log",
                              output: String(repeating: "a line of the log \"quoted\"\n", count: 3_000), ok: false)
        let asked = StepsAsked()
        let minted = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, epoch in epoch == 3 },
                                          nudged: { _, _, _, _ in false },
                                          stepped: { _, epoch, mark, id in
                                              asked.add("\(epoch) \(mark) \(id)")
                                              return epoch == 3 && mark == "ab12cd34" && id == "toolu_a" ? big : nil
                                          })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let real = try #require(await server.securePort.map { minted.on(port: $0) })
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real) == .step(big))
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_b", key: real) == .no)
        #expect(await HubNudge.step(for: lease(port), mark: "ffffffff", id: "toolu_a", key: real) == .no)
        #expect(asked.all == ["3 ab12cd34 toolu_a", "3 ab12cd34 toolu_b", "3 ffffffff toolu_a"])
        // On the plain port a step is nobody's: answered no, and nothing is asked.
        #expect(try await RawLine.exchange(port, "step mac-hub 3 ab12cd34 toolu_a\n") == "no")
        #expect(asked.all.count == 3)
    }

    /// A thought is asked for by its id as a call is, and comes as its text and a done end.
    @Test func aThoughtComesOverTheChannelAsItsTextAndADoneEnd() async throws {
        let thought = StepContent(input: "Weighing whether the 5 pm train still runs on Sundays.", ok: true)
        #expect(ProbeWire.parse("step mac-hub 3 ab12cd34 thought-2\n") == .step(hub, 3, mark: "ab12cd34", id: "thought-2"))
        let minted = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, epoch in epoch == 3 },
                                          nudged: { _, _, _, _ in false },
                                          stepped: { _, _, mark, id in mark == "ab12cd34" && id == "thought-2" ? thought : nil })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let real = try #require(await server.securePort.map { minted.on(port: $0) })
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "thought-2", key: real) == .step(thought))
        #expect(await HubNudge.step(for: lease(port), mark: "ffffffff", id: "thought-2", key: real) == .no)
        #expect(try await RawLine.exchange(port, "step mac-hub 3 ab12cd34 thought-2\n") == "no")
    }

    @Test func theSwitchIsReadBeforeTheLookupAndBeforeEachLine() async throws {
        let big = StepContent(input: "i", output: String(repeating: "x", count: 80_000), ok: true)
        let reads = StepsAsked()
        let minted = NudgeKey.mint(hub: hub)
        // On for the first two reads (the lookup's and the first line's), off after.
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, _ in true },
                                          nudged: { _, _, _, _ in false }, stepped: { _, _, _, _ in big },
                                          stepsAllowed: { reads.add("r"); return reads.all.count <= 2 })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let real = try #require(await server.securePort.map { minted.on(port: $0) })
        guard case .unreached = await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real) else {
            Issue.record("a step sent whole with the switch turned off under it"); return
        }
        // Off from the start, the step is not the hub's to give.
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real) == .no)
    }

    @Test func aHubWithEveryStepPlaceTakenIsBusyWhichIsNoNo() async throws {
        let entered = StepsAsked()
        let minted = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, _ in true },
                                          nudged: { _, _, _, _ in false },
                                          stepped: { _, _, _, _ in
                                              entered.add("in")
                                              try? await Task.sleep(for: .seconds(2))
                                              return StepContent(input: "i", ok: true)
                                          })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let real = try #require(await server.securePort.map { minted.on(port: $0) })
        let slow = (0..<LeaseProbeServer.stepsAtOnce).map { _ in
            Task { await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real) }
        }
        for _ in 0..<300 where entered.all.count < LeaseProbeServer.stepsAtOnce { try await Task.sleep(for: .milliseconds(10)) }
        let over = await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real)
        #expect(over == .unreached("busy"))
        for task in slow {
            let answer = await task.value
            #expect(answer == .step(StepContent(input: "i", ok: true)))
        }
    }

    @Test func aHubWithNoStepsAnswersNo() async throws {
        let minted = NudgeKey.mint(hub: hub)
        let server = try LeaseProbeServer(advertising: nil, key: minted, holds: { _, _ in true },
                                          nudged: { _, _, _, _ in false })
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let real = try #require(await server.securePort.map { minted.on(port: $0) })
        #expect(await HubNudge.step(for: lease(port), mark: "ab12cd34", id: "toolu_a", key: real) == .no)
    }
}

private final class StepsAsked: @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [String] = []
    func add(_ s: String) { lock.withLock { asked.append(s) } }
    var all: [String] { lock.withLock { asked } }
}
