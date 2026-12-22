import Foundation
import Network
import XCTest

@testable import Topo

/// An HTTP server on loopback in the test process, so the transport's own behaviour is what is
/// measured: a redirect declined, a body past the cap refused, the deadline met.
private final class TrackerServer: @unchecked Sendable {
    enum Behaviour {
        case answer(Int, body: String, headers: [String: String] = [:])
        /// A 200 whose body goes on past the cap.
        case endless
        /// Reads the request and never answers.
        case stall
        /// A 200 declaring `declared` bytes that sends `sent` of them, then holds the connection
        /// open (`close` false) or closes it.
        case partial(declared: Int, sent: Int, close: Bool)
        /// A 200 with these bytes as its body and these headers.
        case bytes(Data, headers: [String: String])
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "tracker-server")
    private let lock = NSLock()
    private var connections: [NWConnection] = []
    private var _requests = 0
    let behaviour: Behaviour
    private(set) var port: UInt16 = 0
    var requests: Int { lock.withLock { _requests } }
    private var _lastRequest = ""
    /// The last request's head as it came.
    var lastRequest: String { lock.withLock { _lastRequest } }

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

    var url: URL { URL(string: "http://127.0.0.1:\(port)/progress/x")! }

    func stop() {
        listener.cancel()
        lock.withLock { connections }.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        lock.withLock { connections.append(connection) }
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, _, _ in
            lock.withLock {
                _requests += 1
                _lastRequest = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            respond(connection)
        }
    }

    private func respond(_ connection: NWConnection) {
        switch behaviour {
        case .answer(let status, let body, let headers):
            let lines = ["HTTP/1.1 \(status) Status", "Content-Length: \(body.utf8.count)", "Connection: close"] + headers.map { "\($0.key): \($0.value)" }
            connection.send(content: Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8),
                            completion: .contentProcessed { _ in connection.cancel() })
        case .bytes(let body, let headers):
            let lines = ["HTTP/1.1 200 OK", "Content-Length: \(body.count)", "Connection: close"] + headers.map { "\($0.key): \($0.value)" }
            connection.send(content: Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body,
                            completion: .contentProcessed { _ in connection.cancel() })
        case .endless:
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .contentProcessed { [self] _ in chunk(connection, 0) })
        case .stall:
            break
        case .partial(let declared, let sent, let close):
            // A content type, so URLSession hands over the response without waiting for 512 bytes
            // to sniff one.
            let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(declared)\r\n\r\n"
                + String(repeating: "z", count: sent)
            connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in if close { connection.cancel() } })
        }
    }

    /// 8 KB a chunk, for as long as the client reads.
    private func chunk(_ connection: NWConnection, _ count: Int) {
        guard count < 64 else { return }
        let piece = String(repeating: "x", count: 8192)
        let data = Data((String(piece.utf8.count, radix: 16) + "\r\n" + piece + "\r\n").utf8)
        connection.send(content: data, completion: .contentProcessed { [self] error in
            guard error == nil else { return }
            queue.async { self.chunk(connection, count + 1) }
        })
    }
}

/// Review Focus 3: `URLTrackerFetcher` against a real server — a 2xx body is answered, a redirect
/// is not followed, a body past the cap is refused, and a stall ends at the deadline.
final class TrackerFetcherTests: XCTestCase {
    private var servers: [TrackerServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
    }

    private func server(_ behaviour: TrackerServer.Behaviour) async throws -> TrackerServer {
        let made = try await TrackerServer(behaviour)
        servers.append(made)
        return made
    }

    func testAnswersATwoHundredBody() async throws {
        let server = try await server(.answer(200, body: TrackerFixtures.wiki))
        let fetched = await URLTrackerFetcher().fetch(server.url)
        let data = try XCTUnwrap(fetched)
        XCTAssertEqual(ProgressTracker.read(data).tracker?.title, "macOS update on buddybox")
        let notFound = try await self.server(.answer(404, body: "{}"))
        let missing = await URLTrackerFetcher().fetch(notFound.url)
        XCTAssertNil(missing)
        let broken = try await self.server(.answer(500, body: TrackerFixtures.wiki))
        let failed = await URLTrackerFetcher().fetch(broken.url)
        XCTAssertNil(failed)
    }

    func testRedirectRefused() async throws {
        let target = try await server(.answer(200, body: TrackerFixtures.wiki))
        let redirect = try await server(.answer(302, body: "", headers: ["Location": target.url.absoluteString]))
        let redirected = await URLTrackerFetcher().fetch(redirect.url)
        XCTAssertNil(redirected)
        XCTAssertEqual(target.requests, 0, "the redirect was not followed")
        XCTAssertEqual(redirect.requests, 1)
    }

    func testBodyCapped() async throws {
        let server = try await server(.endless)
        let began = ContinuousClock.now
        let capped = await URLTrackerFetcher(cap: 16 * 1024).fetch(server.url)
        XCTAssertNil(capped)
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(5), "refused at the cap, not at the deadline")
        let declared = try await self.server(.answer(200, body: String(repeating: "y", count: 2000), headers: [:]))
        let oversized = await URLTrackerFetcher(cap: 1000).fetch(declared.url)
        XCTAssertNil(oversized, "a declared length past the cap is refused")
    }

    func testDeadline() async throws {
        let server = try await server(.stall)
        let began = ContinuousClock.now
        let stalled = await URLTrackerFetcher(deadline: .seconds(1)).fetch(server.url)
        XCTAssertNil(stalled)
        let took = ContinuousClock.now - began
        XCTAssertGreaterThanOrEqual(took, .milliseconds(900))
        XCTAssertLessThan(took, .seconds(4))
    }
}

/// `URLFetch` against the same server: each way a fetch gives no body says which it was.
final class URLFetchTests: XCTestCase {
    private var servers: [TrackerServer] = []

    override func tearDown() {
        servers.forEach { $0.stop() }
        servers = []
    }

    private func server(_ behaviour: TrackerServer.Behaviour) async throws -> TrackerServer {
        let made = try await TrackerServer(behaviour)
        servers.append(made)
        return made
    }

    private let fetch = URLFetch(deadline: .seconds(5), cap: 16 * 1024)

    func testATwoHundredIsTheBody() async throws {
        let server = try await server(.answer(200, body: "{\"version\": 1}"))
        let got = await fetch.get(server.url)
        XCTAssertEqual(got, .success(Data("{\"version\": 1}".utf8)))
    }

    func testAnAnswerThatIsNotATwoHundredIsItsStatus() async throws {
        for status in [404, 500, 503] {
            let server = try await server(.answer(status, body: "{}"))
            let got = await fetch.get(server.url)
            XCTAssertEqual(got, .failure(.status(status)))
        }
        XCTAssertEqual(URLFetch.Failure.status(503).words, "answered 503")
    }

    func testARedirectIsItsStatusAndNotFollowed() async throws {
        let target = try await server(.answer(200, body: "{}"))
        let redirect = try await server(.answer(302, body: "", headers: ["Location": target.url.absoluteString]))
        let got = await fetch.get(redirect.url)
        XCTAssertEqual(got, .failure(.status(302)))
        XCTAssertEqual(target.requests, 0)
        XCTAssertEqual(URLFetch.Failure.status(302).words, "answered 302, a redirect, not followed")
    }

    /// A 304 is a 3xx that is no redirect: its status, said as one.
    func testANotModifiedIsItsStatusAndNoRedirect() async throws {
        let server = try await server(.answer(304, body: ""))
        let got = await fetch.get(server.url)
        XCTAssertEqual(got, .failure(.status(304)))
        XCTAssertEqual(URLFetch.Failure.status(304).words, "answered 304")
    }

    func testABodyPastTheCapIsOverCap() async throws {
        let endless = try await server(.endless)
        let got = await fetch.get(endless.url)
        XCTAssertEqual(got, .failure(.overCap(16 * 1024)))
        let declared = try await server(.answer(200, body: String(repeating: "y", count: 2000)))
        let refused = await URLFetch(deadline: .seconds(5), cap: 1000).get(declared.url)
        XCTAssertEqual(refused, .failure(.overCap(1000)))
        XCTAssertEqual(URLFetch.Failure.overCap(16 * 1024).words, "answered more than 16 KB")
        XCTAssertEqual(URLFetch.Failure.overCap(1000).words, "answered more than 1000 bytes")
    }

    func testADeclaredLengthPastTheCapIsRefusedBeforeTheBody() async throws {
        // The server sends 10 of the 5000 bytes it declares and holds on: only the declared
        // length can refuse it before the deadline.
        let server = try await server(.partial(declared: 5000, sent: 10, close: false))
        let began = ContinuousClock.now
        let got = await URLFetch(deadline: .seconds(10), cap: 1000).get(server.url)
        XCTAssertEqual(got, .failure(.overCap(1000)))
        XCTAssertLessThan(ContinuousClock.now - began, .seconds(5), "refused at the declared length, not at the deadline")
    }

    /// A fetch that takes the body plain alone refuses a compressed one before a byte of it is
    /// read, since the session would inflate it ahead of the cap; one that does not, the activity's,
    /// takes it as ever.
    func testACompressedBodyIsRefusedWherePlainIsAsked() async throws {
        // gzip of `{}`.
        let gzip = Data([0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x03, 0xab, 0xae, 0x05, 0x00, 0x43, 0xbf, 0xa6, 0xa3, 0x02, 0x00, 0x00, 0x00])
        let server = try await server(.bytes(gzip, headers: ["Content-Encoding": "gzip", "Content-Type": "application/json"]))
        let plain = await URLFetch(deadline: .seconds(5), cap: 16 * 1024, plain: true).get(server.url)
        XCTAssertEqual(plain, .failure(.encoded))
        XCTAssertTrue(server.lastRequest.lowercased().contains("accept-encoding: identity\r\n"), server.lastRequest)
        XCTAssertEqual(URLFetch.Failure.encoded.words, "answered compressed, and only a plain body is taken")
        let inflated = await URLFetch(deadline: .seconds(5), cap: 16 * 1024).get(server.url)
        XCTAssertEqual(inflated, .success(Data("{}".utf8)), "the activity's fetch takes it as ever")
        let identity = try await self.server(.answer(200, body: "{}", headers: ["Content-Encoding": "identity"]))
        let taken = await URLFetch(deadline: .seconds(5), cap: 16 * 1024, plain: true).get(identity.url)
        XCTAssertEqual(taken, .success(Data("{}".utf8)))
    }

    func testABodyExactlyAtTheCapIsTheBody() async throws {
        let server = try await server(.answer(200, body: String(repeating: "y", count: 1000)))
        let got = await URLFetch(deadline: .seconds(5), cap: 1000).get(server.url)
        XCTAssertEqual(got, .success(Data(String(repeating: "y", count: 1000).utf8)))
    }

    func testAConnectionClosedMidBodyIsDropped() async throws {
        let server = try await server(.partial(declared: 5000, sent: 100, close: true))
        let got = await fetch.get(server.url)
        XCTAssertEqual(got, .failure(.dropped))
        XCTAssertEqual(URLFetch.Failure.dropped.words, "connection dropped")
    }

    func testACancelledCallerIsCancelledNotTimedOut() async throws {
        let server = try await server(.stall)
        let url = server.url
        let fetch = self.fetch
        let task = Task { await fetch.get(url) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let got = await task.value
        XCTAssertEqual(got, .failure(.cancelled))
    }

    func testAStallIsTimedOutAtTheDeadline() async throws {
        let server = try await server(.stall)
        let began = ContinuousClock.now
        let got = await URLFetch(deadline: .seconds(1), cap: 1024).get(server.url)
        XCTAssertEqual(got, .failure(.timedOut(1)))
        let took = ContinuousClock.now - began
        XCTAssertGreaterThanOrEqual(took, .milliseconds(900), "timed out before the deadline")
        XCTAssertLessThan(took, .seconds(4))
        XCTAssertEqual(URLFetch.Failure.timedOut(8).words, "no answer within 8 s")
    }

    func testAPortNobodyListensOnIsUnreachable() async throws {
        let port = try Self.closedPort()
        let got = await fetch.get(URL(string: "http://127.0.0.1:\(port)/x")!)
        XCTAssertEqual(got, .failure(.unreachable))
    }

    /// A loopback port bound and closed again at once, so nothing listens on it.
    private static func closedPort() throws -> UInt16 {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { throw URLError(.cannotConnectToHost) }
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 && getsockname(socket, $0, &length) == 0
            }
        }
        guard bound else { throw URLError(.cannotConnectToHost) }
        return UInt16(bigEndian: address.sin_port)
    }

    func testTransportErrorsAreNamedByKind() {
        XCTAssertEqual(URLFetch.Failure(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(URLFetch.Failure(URLError(.networkConnectionLost)), .dropped)
        XCTAssertEqual(URLFetch.Failure(URLError(.appTransportSecurityRequiresSecureConnection)), .notHTTPS)
        XCTAssertEqual(URLFetch.Failure(URLError(.cannotFindHost)), .noHost)
        XCTAssertEqual(URLFetch.Failure(URLError(.serverCertificateUntrusted)), .insecure)
        XCTAssertEqual(URLFetch.Failure(URLError(.badURL)), .failed(URLError.badURL.rawValue))
        XCTAssertEqual(URLFetch.Failure.offline.words, "no network")
    }
}
