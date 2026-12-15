import Foundation
import Network
import Testing
import TopoCore
@testable import TopoLink

@Suite struct LeaseProbeTests {
    let hub = DeviceID("hub")

    func lease(_ holder: DeviceID, epoch: Int64, port: UInt16) -> Lease {
        Lease(holder: holder, endpoint: "127.0.0.1:\(port)", epoch: epoch, expiresAt: Date() + 10)
    }

    @Test func serverConfirmsOnlyTheLeaseItHolds() async throws {
        let server = try LeaseProbeServer(advertising: nil) { device, epoch in device == DeviceID("hub") && epoch == 3 }
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let probe = SocketLeaseProbe(timeout: 2)
        #expect(await probe.confirms(lease(hub, epoch: 3, port: port)))
        #expect(!(await probe.confirms(lease(hub, epoch: 4, port: port))))
        #expect(!(await probe.confirms(lease(DeviceID("phone"), epoch: 3, port: port))))
    }

    @Test func aClosedPortAndSilenceAreNo() async throws {
        let probe = SocketLeaseProbe(timeout: 0.5)
        // Bind a port and release it so nothing listens there.
        let placeholder = try LeaseProbeServer(advertising: nil) { _, _ in true }
        let closedPort = try await placeholder.start()
        await placeholder.stop()
        try await Task.sleep(for: .milliseconds(50))
        let started = Date()
        #expect(!(await probe.confirms(lease(hub, epoch: 1, port: closedPort))))
        #expect(Date().timeIntervalSince(started) < 2)

        // A listener that accepts and never answers.
        let silent = try NWListener(using: .tcp, on: .any)
        let bound = OneShot<UInt16>()
        silent.stateUpdateHandler = { state in if case .ready = state { bound.resume(.success(silent.port?.rawValue ?? 0)) } }
        silent.newConnectionHandler = { $0.start(queue: .global()) }
        silent.start(queue: .global())
        let silentPort = try await bound.value()
        defer { silent.cancel() }
        let began = Date()
        #expect(!(await probe.confirms(lease(hub, epoch: 1, port: silentPort))))
        let took = Date().timeIntervalSince(began)
        #expect(took >= 0.4 && took < 2)
    }

    /// A connection's outcome is heard however busy its queue is when it comes and however late it
    /// is awaited: a loaded host can hold the connection's queue past its handshake, and a change
    /// already queued when the handler is set reaches nobody.
    /// Mutant: the handler set when the outcome is awaited, with or without a read of `state` after
    /// it; both run to the bound in this shape.
    @Test func aConnectionWhoseQueueIsBusyAsItBecomesReadyIsReady() async throws {
        let server = try LeaseProbeServer(advertising: nil) { _, _ in true }
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let queue = DispatchQueue(label: "test.busy-queue")
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        let ready = connection.startReady(queue: queue)
        queue.async { usleep(300_000) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await LeaseProbeServer.within(10) { try await ready.value() } != nil)
    }

    /// A request that arrives one byte at a time is still one request.
    @Test func serverReadsAFragmentedRequest() async throws {
        let server = try LeaseProbeServer(advertising: nil) { device, epoch in device == DeviceID("hub") && epoch == 3 }
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        try await connection.startAndWaitUntilReady(queue: .global())
        for byte in "hold hub 3\n".utf8 {
            try await connection.send(Data([byte]))
            try await Task.sleep(for: .milliseconds(5))
        }
        let line = try await connection.readLine(maximum: 16)
        #expect(line == "yes", "got \(line.debugDescription)")
    }

    /// An answer that arrives in pieces is still the answer.
    @Test func probeReadsAFragmentedAnswer() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let bound = OneShot<UInt16>()
        listener.stateUpdateHandler = { state in if case .ready = state { bound.resume(.success(listener.port?.rawValue ?? 0)) } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            Task {
                _ = try? await connection.readLine(maximum: 256)
                for piece in ["y", "e", "s\n"] {
                    try? await connection.send(Data(piece.utf8))
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        listener.start(queue: .global())
        let port = try await bound.value()
        defer { listener.cancel() }
        #expect(await SocketLeaseProbe(timeout: 2).confirms(lease(hub, epoch: 1, port: port)))
    }

    /// Mutant: every connection given a task and a queue of its own for the bound, however many come.
    @Test func connectionsThatSayNothingAreHeldToACountAndTheRestTurnedAway() async throws {
        let hub = DeviceID("mac-" + UUID().uuidString.lowercased())
        let server = try LeaseProbeServer(advertising: nil) { _, _ in true }
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let extra = 8
        var silent: [NWConnection] = []
        for _ in 0..<(LeaseProbeServer.unprovenAtOnce + extra) {
            let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
            try await connection.startAndWaitUntilReady(queue: .global())
            silent.append(connection)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while await server.turnedAway < extra, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(await server.turnedAway == extra)
        // Their places come back as they go, and a probe is answered again.
        silent.forEach { $0.cancel() }
        var confirmed = false
        while !confirmed, ContinuousClock.now < deadline {
            confirmed = await SocketLeaseProbe(timeout: 1).confirms(lease(hub, epoch: 1, port: port))
            if !confirmed { try await Task.sleep(for: .milliseconds(50)) }
        }
        #expect(confirmed)
    }

    /// A line that never ends is not a line.
    @Test func anEndlessLineIsRefused() async throws {
        let server = try LeaseProbeServer(advertising: nil) { _, _ in true }
        let port = try await server.start()
        defer { Task { await server.stop() } }
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { connection.cancel() }
        try await connection.startAndWaitUntilReady(queue: .global())
        try await connection.send(Data(repeating: UInt8(ascii: "x"), count: 300))
        // The server answers no and closes with the rest of the line unread, which resets the
        // connection; the reset can reach the client before the no does. Either is a refusal,
        // as SocketLeaseProbe reads it. Any other answer or error is not.
        do {
            #expect(try await connection.readLine(maximum: 16) == "no")
        } catch NWError.posix(let code) where code == .ECONNRESET {
        }
    }

    @Test func aLeaseWithoutAnEndpointIsNo() async {
        let probe = SocketLeaseProbe(timeout: 0.5)
        #expect(!(await probe.confirms(Lease(holder: hub, endpoint: nil, epoch: 1, expiresAt: Date() + 10))))
        #expect(!(await probe.confirms(Lease(holder: hub, endpoint: "nonsense", epoch: 1, expiresAt: Date() + 10))))
    }

    @Test func endpointsParse() {
        #expect(SocketLeaseProbe.parse("10.0.0.2:4000")?.1.rawValue == 4000)
        #expect(SocketLeaseProbe.parse("[fe80::1]:4000")?.1.rawValue == 4000)
        #expect(SocketLeaseProbe.parse("[fe80::1]:4000")?.0.debugDescription.contains("fe80::1") == true)
        #expect(SocketLeaseProbe.parse("host") == nil)
        #expect(SocketLeaseProbe.parse(":4000") == nil)
        #expect(SocketLeaseProbe.parse("host:99999") == nil)
    }

    @Test func wireFormat() {
        let l = Lease(holder: DeviceID("a/b"), endpoint: nil, epoch: 7, expiresAt: Date())
        #expect(String(decoding: ProbeWire.request(l), as: UTF8.self) == "hold a/b 7\n")
        #expect(ProbeWire.parseRequest("hold a/b 7\n")?.0 == DeviceID("a/b"))
        #expect(ProbeWire.parseRequest("hold a/b 7")?.1 == 7)
        #expect(ProbeWire.parseRequest("hold a/b") == nil)
        #expect(ProbeWire.parseRequest("hello a/b 7") == nil)
    }
}
