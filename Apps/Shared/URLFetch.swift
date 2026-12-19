import Foundation

/// One GET of a document another service composes: a request on an ephemeral session (no cache,
/// no cookies, no waiting for connectivity) under an absolute deadline, no redirect followed, the
/// body read no further than the cap. A Live Activity's `poll` is fetched through it
/// (`URLTrackerFetcher`), and a widget slot's (`SlotPoll`), which takes the body plain alone
/// (`plain`). What it answers on a failure is the failure's kind, never the URL or a
/// word of the body.
struct URLFetch: Sendable {
    /// Why a fetch gave no body.
    enum Failure: Error, Equatable, Sendable {
        /// An answer that is not a 2xx. A 3xx is one: the redirect is declined.
        case status(Int)
        /// A body, or a declared length, past the cap (bytes).
        case overCap(Int)
        /// A compressed body where a plain one was asked for (`plain`).
        case encoded
        /// No whole answer by the deadline (seconds, rounded up).
        case timedOut(Int)
        /// The caller was cancelled before an answer came.
        case cancelled
        /// The device has no network.
        case offline
        /// The connection dropped partway through.
        case dropped
        /// The host's name did not resolve.
        case noHost
        /// The host refused the connection or could not be reached.
        case unreachable
        /// The TLS handshake failed: a certificate the system does not trust, or none.
        case insecure
        /// App Transport Security refused the request: a plain http URL.
        case notHTTPS
        /// Any other failure of the transport, by its `URLError` code.
        case failed(Int)

        /// The failure in a few words.
        var words: String {
            switch self {
            case .status(let code) where [301, 302, 303, 307, 308].contains(code): "answered \(code), a redirect, not followed"
            case .status(let code): "answered \(code)"
            case .overCap(let cap) where cap >= 1024 && cap % 1024 == 0: "answered more than \(cap / 1024) KB"
            case .overCap(let cap): "answered more than \(cap) bytes"
            case .encoded: "answered compressed, and only a plain body is taken"
            case .timedOut(let seconds): "no answer within \(seconds) s"
            case .cancelled: "cancelled"
            case .offline: "no network"
            case .dropped: "connection dropped"
            case .noHost: "host not found"
            case .unreachable: "host not reachable"
            case .insecure: "TLS failed"
            case .notHTTPS: "refused by App Transport Security: not https"
            case .failed(let code): "failed (URLError \(code))"
            }
        }

        init(_ error: URLError) {
            switch error.code {
            case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: self = .offline
            case .networkConnectionLost: self = .dropped
            case .cannotFindHost, .dnsLookupFailed: self = .noHost
            case .cannotConnectToHost: self = .unreachable
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                 .clientCertificateRequired: self = .insecure
            case .appTransportSecurityRequiresSecureConnection: self = .notHTTPS
            default: self = .failed(error.code.rawValue)
            }
        }
    }

    var deadline: Duration
    var cap: Int
    /// Asks for the body plain (`Accept-Encoding: identity`) and refuses a compressed one once its
    /// headers are read, so nothing compressed is kept. The system's stack has inflated a buffer's
    /// worth of it by then, which no disposition of `URLSession`'s stops (`docs/widgets.md`, *A
    /// compressed answer's memory*).
    var plain = false

    /// The body of a 2xx within the cap, or why there is none. `timedOut` is the deadline's, which
    /// bounds the whole fetch: the connection, the answer and the body.
    func get(_ url: URL, accept: String = "application/json") async -> Result<Data, Failure> {
        let request: URLRequest = {
            var made = URLRequest(url: url)
            made.httpMethod = "GET"
            made.setValue(accept, forHTTPHeaderField: "Accept")
            if plain { made.setValue("identity", forHTTPHeaderField: "Accept-Encoding") }
            return made
        }()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        let seconds = Double(deadline.components.seconds) + Double(deadline.components.attoseconds) / 1e18
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        let timedOut = Failure.timedOut(Int(seconds.rounded(.up)))
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let cap = cap
        let deadline = deadline
        let plain = plain
        // Nil from a task is one the group cancelled: the other answered first.
        return await withTaskGroup(of: Result<Data, Failure>?.self) { group in
            group.addTask {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else { return .failure(.failed(URLError.badServerResponse.rawValue)) }
                    guard (200..<300).contains(http.statusCode) else { return .failure(.status(http.statusCode)) }
                    if plain, let encoding = http.value(forHTTPHeaderField: "Content-Encoding"),
                       !encoding.isEmpty, encoding.lowercased() != "identity" {
                        return .failure(.encoded)
                    }
                    if http.expectedContentLength > Int64(cap) { return .failure(.overCap(cap)) }
                    var body = Data()
                    body.reserveCapacity((0...Int64(cap)).contains(http.expectedContentLength) ? Int(http.expectedContentLength) : 0)
                    for try await byte in bytes {
                        body.append(byte)
                        if body.count > cap { return .failure(.overCap(cap)) }
                    }
                    return .success(body)
                } catch let error as URLError {
                    if Task.isCancelled { return nil }
                    return .failure(error.code == .timedOut ? timedOut : Failure(error))
                } catch {
                    return Task.isCancelled ? nil : .failure(.failed(URLError.unknown.rawValue))
                }
            }
            // The session's timeouts end the request on the session's clock; this ends the call,
            // so the caller has its answer at the deadline however long the session takes to
            // give up a body it is still reading.
            group.addTask {
                try? await Task.sleep(for: deadline)
                return Task.isCancelled ? nil : .failure(timedOut)
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            // Both nil only when the caller was cancelled.
            return first ?? .failure(.cancelled)
        }
    }

    /// A 3xx is the answer: the redirect is declined, and the response it came in is returned.
    /// A widget's `request` declines them by the same delegate (`ControlRequest`).
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}
