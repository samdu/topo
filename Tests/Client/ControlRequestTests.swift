import Foundation
import Network
import OSLog
import TopoTools
import XCTest

@testable import Topo

/// An HTTP server on loopback in the test process, counting the requests it receives, so what is
/// measured is the transport's behaviour and not a stub's.
private final class LoopbackServer: @unchecked Sendable {
    enum Behaviour {
        /// Answers each request with `status`, `headers` and `body`.
        case answer(Int, headers: [String: String] = [:], body: String = "")
        /// Reads the request and closes the connection unanswered.
        case drop
        /// Sends one byte of a status line a second, and never finishes.
        case trickle
        /// Reads the request and never answers.
        case stall
        /// Sends a 200's status line and headers promising a long body, a first piece of it, and
        /// then nothing, holding the connection until the client closes it.
        case stallBody(String, type: String = "application/json")
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback-server")
    private let lock = NSLock()
    private var _requests: [String] = []
    private var connections: [NWConnection] = []
    let behaviour: Behaviour
    private(set) var port: UInt16 = 0

    /// Every request received, whole, in the order received.
    var requests: [String] { lock.withLock { _requests } }
    /// How many connections have been made, whether or not anything came on them.
    var connected: Int { lock.withLock { connections.count } }
    private var _closed = 0
    /// How many connections the client has closed after the server answered.
    var closed: Int { lock.withLock { _closed } }

    init(_ behaviour: Behaviour) async throws {
        self.behaviour = behaviour
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [unowned self] connection in self.accept(connection) }
        let ready: AsyncStream<UInt16> = AsyncStream { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { continuation.yield(listener.port?.rawValue ?? 0); continuation.finish() }
            }
        }
        listener.start(queue: queue)
        for await port in ready { self.port = port }
    }

    func url(_ path: String = "/") -> String { "http://127.0.0.1:\(port)\(path)" }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, error in
            var received = received
            if let data { received.append(data) }
            if let request = Self.complete(received) {
                lock.withLock { _requests.append(request) }
                respond(connection)
            } else if !done, error == nil {
                read(connection, received)
            }
        }
    }

    /// The request in `data`, once its headers and its body have all arrived.
    private static func complete(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        guard let end = text.range(of: "\r\n\r\n") else { return nil }
        let length = text[..<end.lowerBound].split(separator: "\r\n")
            .first { $0.lowercased().hasPrefix("content-length:") }
            .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
        return text[end.upperBound...].utf8.count >= length ? text : nil
    }

    private func respond(_ connection: NWConnection) {
        switch behaviour {
        case .answer(let status, let headers, let body):
            let lines = ["HTTP/1.1 \(status) Status", "Content-Length: \(body.utf8.count)", "Connection: close"]
                + headers.map { "\($0.key): \($0.value)" }
            let response = lines.joined(separator: "\r\n") + "\r\n\r\n" + body
            connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
        case .drop:
            connection.cancel()
        case .trickle:
            trickle(connection, Array("HTTP/1.1 200 OK\r\nX-Slow: ".utf8) + Array(repeating: UInt8(ascii: "a"), count: 60))
        case .stall:
            break
        case .stallBody(let first, let type):
            let head = "HTTP/1.1 200 OK\r\nContent-Length: 100000\r\nContent-Type: \(type)\r\n\r\n" + first
            connection.send(content: Data(head.utf8), completion: .contentProcessed { [self] _ in awaitClose(connection) })
        }
    }

    /// Reads until the client closes the connection, and counts it.
    private func awaitClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] _, _, done, error in
            if done || error != nil {
                lock.withLock { _closed += 1 }
                connection.cancel()
            } else {
                awaitClose(connection)
            }
        }
    }

    private func trickle(_ connection: NWConnection, _ bytes: [UInt8]) {
        guard let byte = bytes.first else { return }
        connection.send(content: Data([byte]), completion: .contentProcessed { [self] error in
            guard error == nil else { return }
            queue.asyncAfter(deadline: .now() + 1) { self.trickle(connection, Array(bytes.dropFirst())) }
        })
    }
}

/// Review Focus 13 and 14 of the controls' plan: one tap is one request under an absolute
/// deadline, no redirect followed and nothing retried, a secret resolved from the keychain at the
/// tap, and nothing a request carried kept anywhere.
@MainActor
final class ControlRequestTests: XCTestCase {
    private var folder: URL!
    private var secrets: ControlSecrets!
    private var leftBehind = ConnectionsLeftBehind.isolated()
    private var servers: [LoopbackServer] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("control-requests-\(UUID().uuidString)")
        secrets = ControlSecrets(service: "zone.hexagon.topo.control-secret.tests.\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        try? secrets.clearAll()
        try? FileManager.default.removeItem(at: folder)
    }

    private var store: SurfaceStore { SurfaceStore(folder: folder) }

    private func server(_ behaviour: LoopbackServer.Behaviour) async throws -> LoopbackServer {
        let server = try await LoopbackServer(behaviour)
        servers.append(server)
        return server
    }

    private func actions(reloader: SurfaceReloader? = nil, login: LoginLife = LoginLife()) -> WidgetActions {
        let store = store
        let secrets = secrets!
        let leftBehind = leftBehind
        return WidgetActions(table: ToolTable([]), store: { store },
                             reloader: reloader ?? SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in },
                                                                   reloadEveryControl: {}, schedule: { _, _ in }),
                             perform: { await ControlRequest.perform($0, secrets: secrets, leftBehind: leftBehind) }, login: login)
    }

    /// Writes `button-1` making `request`, as `topo control set` would, and answers its revision.
    private func set(_ request: [String: Any]) throws -> Int {
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["title": "Go", "action": request.merging(["kind": "request"]) { $1 }]),
                          as: UTF8.self)
        let reading = ControlDocument.read(text, slot: "button-1")
        XCTAssertEqual(reading.notes, [])
        return try store.writeControl(reading.document, slot: "button-1")
    }

    private func tap(_ actions: WidgetActions, revision: Int) async {
        await actions.run(slot: ControlSlot.stored("button-1"), control: ControlSlot.control, revision: revision, turningOn: nil)
    }

    private var last: SurfaceStore.Tap? { store.taps().last }

    func testOneRequestPerTap() async throws {
        let server = try await server(.answer(204))
        let revision = try set(["url": server.url("/api/ping"), "method": "POST", "body": "{}"])
        await tap(actions(), revision: revision)
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertTrue(server.requests[0].hasPrefix("POST /api/ping HTTP/1.1"))
        XCTAssertEqual(last?.kind, "request")
        XCTAssertEqual(last?.status, "0")
        XCTAssertEqual(last?.code, 204)
    }

    func testPostNotResentOnADroppedConnection() async throws {
        let server = try await server(.drop)
        let revision = try set(["url": server.url("/api/treat"), "body": "{}"])
        await tap(actions(), revision: revision)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.requests.count, 1, "a POST was sent again on a dropped connection")
        XCTAssertEqual(last?.status, "1")
        XCTAssertNil(last?.code)
    }

    /// The transport resends a GET on a dropped connection, as HTTP permits of an idempotent
    /// method: measured at two resends, three received, and never more; a PUT and a DELETE are
    /// sent once. A POST's and a PATCH's single send is `postNotResentOnADroppedConnection`.
    func testIdempotentResendIsBounded() async throws {
        for (method, most) in [("GET", 3), ("PUT", 1), ("DELETE", 1), ("PATCH", 1)] {
            let server = try await server(.drop)
            let answer = await ControlRequest.perform(ControlRequest.Form(method: method, url: server.url("/api/state"),
                                                                          body: method == "GET" ? nil : "{}"),
                                                      secrets: secrets)
            try await Task.sleep(for: .milliseconds(500))
            // Measured: a GET is resent twice on a dropped connection, three received; the rest once.
            XCTAssertEqual(server.requests.count, most, "\(server.requests.count) \(method)s for one tap")
            XCTAssertEqual(answer.status, ToolReply.failed)
        }
    }

    /// The hosts `LocalNetworkAccess` asks for: private and link-local addresses and every name,
    /// since a name like `homeassistant.lan` resolves to the home network; never a public address.
    func testWhatMayBeLocal() {
        for url in ["http://192.168.1.214/api", "http://10.0.0.5", "http://172.16.0.1", "http://172.31.255.1", "http://169.254.1.1",
                    "http://hub.local:8123/x", "http://[fe80::1]/", "http://[fd12:3456::1]:8080/", "http://homeassistant.lan:8123/api",
                    "http://homeassistant/api", "https://local.example.com"] {
            XCTAssertTrue(LocalNetworkAccess.mayBeLocal(URL(string: url)!), url)
        }
        for url in ["http://172.32.0.1", "http://8.8.8.8", "http://[2001:db8::1]/", "http://192.169.0.1"] {
            XCTAssertFalse(LocalNetworkAccess.mayBeLocal(URL(string: url)!), url)
        }
        // A probe that reached a public address says nothing about local network access.
        XCTAssertTrue(LocalNetworkAccess.landedLocal(.hostPort(host: .ipv4(IPv4Address("192.168.1.214")!), port: 8123)))
        XCTAssertFalse(LocalNetworkAccess.landedLocal(.hostPort(host: .ipv4(IPv4Address("93.184.216.34")!), port: 443)))
        XCTAssertFalse(LocalNetworkAccess.landedLocal(nil))
    }

    /// A check says the access is allowed only from a local address over Wi-Fi or Ethernet, and not through a
    /// VPN, which reaches one with the access refused. Mutants: never; the VPN let by.
    func testACheckLandsOverWiFiOrEthernetAlone() {
        let hub = NWEndpoint.hostPort(host: .ipv4(IPv4Address("192.168.1.214")!), port: 8123)
        let away = NWEndpoint.hostPort(host: .ipv4(IPv4Address("93.184.216.34")!), port: 443)
        func landed(_ endpoint: NWEndpoint?, _ over: NWInterface.InterfaceType...) -> Bool { LocalNetworkAccess.landedOnLAN(endpoint, over: over.contains) }
        XCTAssertTrue(landed(hub, .wifi))
        XCTAssertTrue(landed(hub, .wiredEthernet))
        XCTAssertFalse(landed(hub, .other))
        XCTAssertFalse(landed(hub, .wifi, .other))
        XCTAssertFalse(landed(hub, .cellular))
        XCTAssertFalse(landed(away, .wifi))
        XCTAssertFalse(landed(nil, .wifi))
    }

    /// A `LocalNetworkAccess` over defaults of its own, with a refusal kept or `kept`, the app in front or
    /// not. The simulator has no local network privacy (TN3179), so a refusal is only ever the
    /// kept one here, and a listener on loopback stands for the hub.
    private func refusedAccess(inFront: Bool = true, login: LoginLife = LoginLife(), kept: LocalNetworkAccess.State = .denied) throws -> LocalNetworkAccess {
        let suite = "local-network-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set(kept.rawValue, forKey: "topo.control.localNetwork")
        let access = LocalNetworkAccess(defaults: defaults, login: login)
        access.isActive = { inFront }
        XCTAssertEqual(access.state, kept)
        return access
    }

    private func wait(_ seconds: TimeInterval = 10, until met: () -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(seconds)
        while !met(), .now < end { try await Task.sleep(for: .milliseconds(20)) }
        return met()
    }

    /// A refusal the person has since undone in Settings is found out by the check behind a
    /// nudge: that nudge is answered `denied` at once, and the one after it is allowed the LAN.
    func testAKeptRefusalIsCheckedAgainBehindANudge() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        access.checkLanded = { $0 != nil }
        let first = await access.askForHub(host: "127.0.0.1", port: server.port)
        XCTAssertEqual(first, .denied)
        let allowed = try await wait { access.state == .allowed }
        XCTAssertTrue(allowed, "the hub was not tried again, or a check that landed left the refusal kept")
        let second = await access.askForHub(host: "127.0.0.1", port: server.port)
        XCTAssertEqual(second, .allowed)
        XCTAssertEqual(server.requests, [], "a check sent something")
    }

    /// An access kept as allowed and turned off in Settings is found out by the nudge the system refuses,
    /// with the app in front, and one turned on again by the next. Mutant: the refusal only marked.
    func testANudgeTheSystemRefusesIsKept() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess(inFront: false, kept: .allowed)
        access.checkLanded = { $0 != nil }
        access.refused()
        XCTAssertEqual(access.state, .allowed, "one refused with the app away was kept")
        access.isActive = { true }
        access.refused()
        XCTAssertEqual(access.state, .denied)
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        let again = try await wait { access.state == .allowed }
        XCTAssertTrue(again, "a refusal a nudge found was not checked again")
    }

    /// The app coming forward checks a kept refusal at the hub it knows, before any turn.
    func testAKeptRefusalIsCheckedAgainAtTheForeground() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        access.checkLanded = { $0 != nil }
        access.becameActive(hub: ("127.0.0.1", server.port))
        let allowed = try await wait { access.state == .allowed }
        XCTAssertTrue(allowed, "coming forward left the refusal kept")
    }

    /// A nudge with the app away tries nothing, and the same one in front does.
    func testAKeptRefusalIsNotCheckedInTheBackground() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess(inFront: false)
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.connected, 0)
        access.isActive = { true }
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        let checked = try await wait { server.connected == 1 }
        XCTAssertTrue(checked)
    }

    /// A check that reached somewhere other than the local network (loopback here) leaves the
    /// refusal kept, and the next nudge checks again.
    func testACheckThatDoesNotLandKeepsTheRefusalAndIsMadeAgain() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        let first = try await wait { server.connected == 1 }
        XCTAssertTrue(first, "no check began")
        // Asked again until the first check has been put away, which nothing outside can see.
        let end = ContinuousClock.now + .seconds(10)
        while server.connected < 2, .now < end {
            let answer = await access.askForHub(host: "127.0.0.1", port: server.port)
            XCTAssertEqual(answer, .denied)
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertGreaterThanOrEqual(server.connected, 2, "a check that did not land was the last")
        XCTAssertEqual(access.state, .denied)
    }

    /// A nudge is answered with its check still under way. Mutant: the check waited for.
    func testANudgeDoesNotWaitForItsCheck() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        let held = OSAllocatedUnfairLock(initialState: false), gate = DispatchSemaphore(value: 0)
        access.checkLanded = { _ in
            held.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 20)
            return true
        }
        let answer = await access.askForHub(host: "127.0.0.1", port: server.port)
        XCTAssertEqual(answer, .denied)
        let reached = try await wait { held.withLock { $0 } }
        XCTAssertTrue(reached, "no check began")
        XCTAssertEqual(access.state, .denied, "the check had ended before it was let go")
        gate.signal()
        let allowed = try await wait { access.state == .allowed }
        XCTAssertTrue(allowed)
    }

    /// A check nothing answers is given up on at the ask's bound, and the next nudge makes another. Mutant:
    /// the bound's end not taken.
    func testACheckNothingAnswersEndsAtTheBound() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        access.checkLanded = { $0 != nil }
        access.askBound = .milliseconds(300)
        _ = await access.askForHub(host: "192.0.2.1", port: 9)
        access.askBound = .seconds(30)
        let allowed = try await asked(access, at: server.port)
        XCTAssertTrue(allowed, "the check that hung was the last")
    }

    /// Nudges until the access is allowed, or ten seconds.
    private func asked(_ access: LocalNetworkAccess, at port: UInt16) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(10)
        while access.state != .allowed, .now < end {
            _ = await access.askForHub(host: "127.0.0.1", port: port)
            try await Task.sleep(for: .milliseconds(20))
        }
        return access.state == .allowed
    }

    /// One check at a time: while one hangs on a hub that never answers
    /// (an address kept for documentation) another begins nothing, and coming forward replaces it.
    func testOneCheckAtATimeReplacedAtTheForeground() async throws {
        let server = try await server(.stall)
        let access = try refusedAccess()
        access.checkLanded = { $0 != nil }
        _ = await access.askForHub(host: "192.0.2.1", port: 9)
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.connected, 0, "a second check began beside the first")
        access.becameActive(hub: ("127.0.0.1", server.port))
        let allowed = try await wait { access.state == .allowed }
        XCTAssertTrue(allowed, "coming forward did not replace the check that hung")
    }

    /// A login's end ends the check under way, whose answer then records nothing, and no check
    /// begins until the next sign-in.
    func testALoginsEndEndsTheCheck() async throws {
        let server = try await server(.stall)
        let login = LoginLife()
        let access = try refusedAccess(login: login)
        let held = OSAllocatedUnfairLock(initialState: false)
        let gate = DispatchSemaphore(value: 0)
        access.checkLanded = { _ in
            held.withLock { $0 = true }
            _ = gate.wait(timeout: .now() + 20)
            return true
        }
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        let reached = try await wait { held.withLock { $0 } }
        XCTAssertTrue(reached)
        await SigningOut.midFlight(login, reached: { held.withLock { $0 } }) { gate.signal() }
        access.checkLanded = { $0 != nil }
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        access.becameActive(hub: ("127.0.0.1", server.port))
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(access.state, .denied, "an ended login's check was kept")
        XCTAssertEqual(server.connected, 1, "a check began with no login")
        login.began()
        _ = await access.askForHub(host: "127.0.0.1", port: server.port)
        let allowed = try await wait { access.state == .allowed }
        XCTAssertTrue(allowed, "the next login's check did not begin")
    }

    /// A server sending a byte a second never trips an inactivity timeout: the deadline is from
    /// start to answer.
    func testTrickleAnswersAtTheDeadline() async throws {
        let server = try await server(.trickle)
        let revision = try set(["url": server.url("/slow")])
        let started = ContinuousClock.now
        await tap(actions(), revision: revision)
        let took = ContinuousClock.now - started
        XCTAssertEqual(last?.status, String(ToolReply.timedOut))
        XCTAssertGreaterThanOrEqual(took, .seconds(9.5))
        // The server would trickle for 85 s. The room past 10 s is for the main actor, which this
        // test's own continuation waits on and another test's work can hold for seconds.
        XCTAssertLessThan(took, .seconds(20), "the deadline was not absolute: \(took)")
        XCTAssertEqual(server.requests.count, 1)
    }

    func testRedirectNotFollowed() async throws {
        let server = try await server(.answer(302, headers: ["Location": "/elsewhere"]))
        let revision = try set(["url": server.url("/first")])
        await tap(actions(), revision: revision)
        XCTAssertEqual(server.requests.count, 1, "the redirect was followed: \(server.requests.map { $0.prefix(20) })")
        XCTAssertEqual(last?.status, "1")
        XCTAssertEqual(last?.code, 302)
    }

    func testServerErrorNotRetried() async throws {
        let server = try await server(.answer(500))
        let revision = try set(["url": server.url("/api/treat"), "method": "PUT", "body": "{}"])
        await tap(actions(), revision: revision)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(last?.status, "1")
        XCTAssertEqual(last?.code, 500)
    }

    /// The server receives the secret's value; the document in the app group holds its name.
    func testSecretResolvedAtTheTap() async throws {
        let server = try await server(.answer(200))
        try secrets.set("Bearer tok-OLD1", name: "ha")
        let revision = try set(["url": server.url("/api"), "headers": ["Authorization": "${secret:ha}"],
                                "body": #"{"key": "${secret:ha}"}"#])
        // Replaced after the set: the tap sends the value the keychain holds at the tap.
        try secrets.set("Bearer tok-7Q2X", name: "ha")
        await tap(actions(), revision: revision)
        XCTAssertEqual(server.requests.count, 1)
        let received = server.requests[0]
        XCTAssertTrue(received.lowercased().contains("authorization: bearer tok-7q2x"), received)
        XCTAssertTrue(received.hasSuffix(#"{"key": "Bearer tok-7Q2X"}"#), received)
        XCTAssertFalse(received.contains("OLD1"), "the value held at the set was sent")
        let file = try String(contentsOf: folder.appendingPathComponent("_control-button-1.json"), encoding: .utf8)
        XCTAssertTrue(file.contains("${secret:ha}"))
        XCTAssertFalse(file.contains("tok-7Q2X"))
        XCTAssertEqual(try secrets.names(), ["ha"])
    }

    func testMissingSecretSendsNothing() async throws {
        let server = try await server(.answer(200))
        let revision = try set(["url": server.url("/api"), "headers": ["Authorization": "${secret:gone}"]])
        await tap(actions(), revision: revision)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(last?.status, "1")
        XCTAssertNil(last?.code)
    }

    /// A clear of the control secrets the keychain refused at a sign-out: a request naming a secret
    /// sends nothing, since what the keychain holds is the earlier login's; one naming none still goes.
    func testASecretLeftBehindSendsNothing() async throws {
        let server = try await server(.answer(204))
        try secrets.set("earlier", name: "ha")
        leftBehind.controlSecrets = "the controls' secrets could not be removed"
        let named = try set(["url": server.url("/api"), "headers": ["Authorization": "${secret:ha}"]])
        await tap(actions(), revision: named)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 0, "a secret left behind at a sign-out was sent")
        XCTAssertEqual(last?.status, "1")
        let plain = try set(["url": server.url("/api")])
        await tap(actions(), revision: plain)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 1)
        XCTAssertEqual(last?.status, "0")
    }

    /// The deadline is on two clocks, and the session's throws where the sleep answers: a timeout
    /// is a timeout whichever sees it first, and no other error is one.
    func testATimeoutIsATimeoutWhicheverClockSeesIt() {
        XCTAssertEqual(ControlRequest.Answer(failure: URLError(.timedOut)), ControlRequest.Answer(status: ToolReply.timedOut))
        for code in [URLError.Code.cannotConnectToHost, .networkConnectionLost, .cancelled, .notConnectedToInternet] {
            XCTAssertEqual(ControlRequest.Answer(failure: URLError(code)), ControlRequest.Answer(status: ToolReply.failed), "\(code)")
        }
        XCTAssertEqual(ControlRequest.Answer(failure: CocoaError(.fileReadNoPermission)), ControlRequest.Answer(status: ToolReply.failed))
        XCTAssertEqual(ControlRequest.Answer(failure: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)),
                       ControlRequest.Answer(status: ToolReply.timedOut))
        // The code alone is not the session's timeout: another domain's -1001 is a failure.
        XCTAssertEqual(ControlRequest.Answer(failure: NSError(domain: NSPOSIXErrorDomain, code: NSURLErrorTimedOut)),
                       ControlRequest.Answer(status: ToolReply.failed))
        for code in [URLError.Code.cannotFindHost, .dnsLookupFailed] {
            XCTAssertEqual(ControlRequest.Answer(failure: URLError(code)), ControlRequest.Answer(status: ToolReply.failed), "\(code)")
        }
    }

    /// The session's clock first, by seconds: a stalled response is answered as timed out by it,
    /// well before the sleep's deadline, and its connection is closed.
    func testTheSessionsClockAnswersTimedOut() async throws {
        let server = try await server(.stallBody("SENTINEL-BODY", type: "text/plain"))
        let form = ControlRequest.Form(method: "GET", url: server.url("/api"))
        let secrets = secrets!, leftBehind = leftBehind
        // Off the main actor, so what is timed is the request and not this test's wait for it.
        let (answer, took) = await Task.detached {
            let started = ContinuousClock.now
            let answer = await ControlRequest.perform(form, secrets: secrets, leftBehind: leftBehind, deadline: .seconds(30),
                                                      sessionTimeout: .seconds(1))
            return (answer, ContinuousClock.now - started)
        }.value
        XCTAssertEqual(answer, ControlRequest.Answer(status: ToolReply.timedOut))
        XCTAssertLessThan(took, .seconds(20), "the sleep answered, not the session: \(took)")
        XCTAssertEqual(server.requests.count, 1)
    }

    /// A response whose headers arrive and whose body stalls: the status is the answer, at once,
    /// the body is never waited for, and the connection is closed rather than left open.
    func testTheBodyIsNeverRead() async throws {
        let server = try await server(.stallBody("SENTINEL-BODY"))
        let started = ContinuousClock.now
        let answer = await ControlRequest.perform(ControlRequest.Form(method: "GET", url: server.url("/api")), secrets: secrets,
                                                  leftBehind: leftBehind)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(3), "the answer waited on the body")
        XCTAssertEqual(answer, ControlRequest.Answer(status: 0, code: 200))
        for _ in 0..<20 where server.closed == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(server.closed, 1, "the connection was left open with its body unread")

        // URLSession holds a text/plain response back to sniff its type until 512 bytes or the
        // body's end, which no public setting turns off: a stalled one is answered at the
        // deadline, and its connection closed all the same.
        let sniffed = try await self.server(.stallBody("SENTINEL-BODY", type: "text/plain"))
        let plain = await ControlRequest.perform(ControlRequest.Form(method: "GET", url: sniffed.url("/api")), secrets: secrets,
                                                 leftBehind: leftBehind, deadline: .seconds(1))
        XCTAssertEqual(plain, ControlRequest.Answer(status: ToolReply.timedOut))
        for _ in 0..<20 where sniffed.closed == 0 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(sniffed.closed, 1, "the connection was left open past the deadline")
    }

    /// A URL with userinfo sends nothing, though a document written before the reader refused it
    /// reached the tap.
    func testUserinfoSendsNothing() async throws {
        let server = try await server(.answer(204))
        for url in ["http://alice:static-token@127.0.0.1:\(server.port)/api", "http://static-token@127.0.0.1:\(server.port)/api"] {
            let answer = await ControlRequest.perform(ControlRequest.Form(method: "POST", url: url, body: "{}"), secrets: secrets,
                                                      leftBehind: leftBehind)
            XCTAssertEqual(answer.status, ToolReply.failed, url)
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(server.requests.count, 0, "a URL's userinfo was sent")
    }

    /// A sentinel in a header's value, a secret, the query, the body and the response: in no line
    /// of the tap log and no line this process logged.
    func testNothingItCarriedIsRecorded() async throws {
        let sentinels = ["SENTINEL-HEADER", "SENTINEL-SECRET", "SENTINEL-QUERY", "SENTINEL-BODY", "SENTINEL-RESPONSE"]
        let server = try await server(.answer(200, headers: ["X-Echo": "SENTINEL-RESPONSE"], body: "SENTINEL-RESPONSE"))
        try secrets.set("SENTINEL-SECRET", name: "ha")
        let started = Date()
        let revision = try set(["url": server.url("/api?token=SENTINEL-QUERY"),
                                "headers": ["X-Key": "SENTINEL-HEADER", "Authorization": "${secret:ha}"],
                                "body": "SENTINEL-BODY"])
        await tap(actions(), revision: revision)
        XCTAssertEqual(last?.status, "0")
        let received = try XCTUnwrap(server.requests.first)
        for sentinel in sentinels.dropLast() { XCTAssertTrue(received.contains(sentinel), "\(sentinel) was never sent") }

        let taps = (try? String(contentsOf: folder.appendingPathComponent("_taps.jsonl"), encoding: .utf8)) ?? ""
        XCTAssertFalse(taps.isEmpty)
        let logStore = try OSLogStore(scope: .currentProcessIdentifier)
        let logged = try logStore.getEntries(at: logStore.position(date: started)).map(\.composedMessage)
        for sentinel in sentinels {
            XCTAssertFalse(taps.contains(sentinel), "\(sentinel) is in the tap log")
            XCTAssertFalse(logged.contains { $0.contains(sentinel) }, "\(sentinel) is in a log line")
        }
    }

    /// Review Focus 8: a request stalled at a sign-out is cancelled, answers at once and records
    /// nothing.
    func testSignOutCancelsARequestInFlight() async throws {
        let server = try await server(.stall)
        let reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, reloadControlKind: { _ in },
                                       reloadEveryControl: {}, schedule: { _, _ in })
        let login = LoginLife()
        let actions = actions(reloader: reloader, login: login)
        let revision = try set(["url": server.url("/api/stall"), "body": "{}"])
        let started = ContinuousClock.now
        let tapped = Task { await tap(actions, revision: revision) }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        login.end()
        reloader.forget(store, because: .signOut)
        await tapped.value
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
        XCTAssertEqual(store.taps(), [], "a request cancelled at sign-out was recorded")
    }
}
