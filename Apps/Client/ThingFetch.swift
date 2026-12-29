#if os(iOS)
import Foundation
import TopoAuth
import TopoIdentity

/// The keys the person has given their Things, each for one Thing at one address. All are one item
/// of iCloud Keychain, in the group the connections' tokens sync in, and none is ever in the memory,
/// handed to a page or answered by a tool.
struct ThingKeys: Sendable {
    var read: @Sendable () throws -> Data?
    var write: @Sendable (Data) throws -> Void
    /// Takes this device's copy, as a sign-out does the connections'.
    var clear: @Sendable () throws -> Void

    static let keychain: ThingKeys = {
        let identity = TopoIdentity.current
        let item = KeychainItem(service: "\(identity.connections).things", account: "keys", syncGroup: KeychainConnectionStore(identity: identity).syncGroup)
        return ThingKeys(read: {
            // A clear refused at a sign-out left an earlier login's.
            guard ConnectionsLeftBehind().controlSecrets == nil else { throw CocoaError(.fileReadNoPermission) }
            return try item.read()
        }, write: { try item.write($0) }, clear: { try item.deleteHere() })
    }()

    /// By the Thing's slug, then by the address the key was given for.
    private func all() throws -> [String: [String: String]] {
        try read().map { try JSONDecoder().decode([String: [String: String]].self, from: $0) } ?? [:]
    }

    func key(of slug: String, for address: ThingAddress) throws -> String? { try all()[slug]?[address.text] }

    func set(_ key: String?, of slug: String, for address: ThingAddress) throws {
        var keys = try all()
        keys[slug, default: [:]][address.text] = key
        if keys[slug]?.isEmpty == true { keys[slug] = nil }
        try write(JSONEncoder().encode(keys))
    }
}

/// What a page asks for through `topo.fetch`, as its bridge posts it. The page is not trusted to
/// have posted what the bridge would.
struct ThingAsk: Sendable {
    /// Headers that are the connection's own or say who is asking.
    private static let kept: Set<String> = ["host", "cookie", "content-length", "connection", "transfer-encoding", "upgrade", "te", "trailer",
                                            "expect", "keep-alive", "origin", "referer", "accept-encoding"]
    private static let methods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]
    static let bodyBytes = 5 * 1024 * 1024

    var url: URL
    var method: String
    var headers: [String: String]
    var body: Data?

    init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        (self.url, self.method, self.body) = (url, method.uppercased(), body)
        self.headers = headers.filter { name, _ in
            let name = name.lowercased()
            return !Self.kept.contains(name) && !name.hasPrefix("proxy-") && !name.hasPrefix("sec-")
        }
    }

    init?(_ message: [String: Any]) {
        guard let url = (message["url"] as? String).flatMap({ URL(string: $0) }),
              let method = (message["method"] as? String)?.uppercased(), Self.methods.contains(method) else { return nil }
        let body = (message["body"] as? String).flatMap { Data(base64Encoded: $0) }
        guard (body?.count ?? 0) <= Self.bodyBytes else { return nil }
        self.init(url: url, method: method, headers: message["headers"] as? [String: String] ?? [:], body: body.flatMap { $0.isEmpty ? nil : $0 })
    }
}

struct ThingAnswer: Sendable {
    var status: Int
    var headers: [String: String]
    var body: Data
}

/// Why a page's request was not sent, in words the page is given.
struct ThingRefusal: Error, Equatable {
    var words: String
}

/// Sends a page's requests, to the addresses its Thing names and to no other. A redirect is a
/// request of its own, held to the same list, so a key goes to the address it was given for alone.
struct ThingFetch: Sendable {
    static let answerBytes = 5 * 1024 * 1024
    private static let hops = 5

    var keys = ThingKeys.keychain
    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    /// `ask` is asked for the key of an address that takes one and has none yet, and answers with it
    /// or with nil. `thing` is read at each hop, so an address taken out of it is no longer reached.
    @MainActor
    func answer(_ asked: ThingAsk, for thing: @MainActor () -> Thing, ask: @MainActor (ThingReach) async -> String?) async throws -> ThingAnswer {
        var asked = asked
        let slug = thing().slug
        let session = session()
        defer { session.invalidateAndCancel() }
        for _ in 0...Self.hops {
            guard let address = ThingAddress(of: asked.url), let reach = thing().reaches.first(where: { $0.address == address }) else {
                throw ThingRefusal(words: "\(asked.url.host() ?? "that address") is not one of the addresses \(Thing.about) names in \"connects\"")
            }
            var request = URLRequest(url: asked.url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.httpMethod = asked.method
            request.httpShouldHandleCookies = false
            request.httpBody = asked.body
            for (name, value) in asked.headers { request.setValue(value, forHTTPHeaderField: name) }
            if let key = reach.key {
                let kept: String?
                do { kept = try keys.key(of: slug, for: address) } catch { throw ThingRefusal(words: "the key for \(address.host) could not be read") }
                let given: String?
                if let kept { given = kept } else { given = await ask(reach) }
                guard let given else { throw ThingRefusal(words: "no key has been given for \(address.host)") }
                // Asked after the wait: the Thing may name something else by now.
                guard thing().slug == slug, thing().reaches.contains(reach) else { throw ThingRefusal(words: "this Thing has changed") }
                request.setValue(key.prefix + given, forHTTPHeaderField: key.header)
            }
            let (answer, next) = try await send(request, on: session)
            guard let next else { return answer }
            if answer.status == 303 || (answer.status < 303 && asked.method == "POST") {
                (asked.method, asked.body) = (asked.method == "HEAD" ? "HEAD" : "GET", nil)
                asked.headers = asked.headers.filter { $0.key.lowercased() != "content-type" }
            }
            // What the page itself sent one address by way of a login is not the next one's.
            if ThingAddress(of: next) != address { asked.headers = asked.headers.filter { $0.key.lowercased() != "authorization" } }
            asked.url = next
        }
        throw ThingRefusal(words: "it was sent on too many times")
    }

    private func session() -> URLSession {
        let configuration = configuration()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration, delegate: URLFetch.NoRedirect(), delegateQueue: nil)
    }

    /// The answer, and where it sends on to if it does.
    @concurrent private func send(_ request: URLRequest, on session: URLSession) async throws -> (ThingAnswer, next: URL?) {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw ThingRefusal(words: "it did not answer as a web server does") }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                guard let name = (name as? String)?.lowercased(), let value = value as? String, !name.hasPrefix("set-cookie") else { continue }
                headers[name] = value
            }
            // The body is handed on as it reads, whatever it travelled as.
            headers["content-encoding"] = nil
            headers["content-length"] = nil
            if [301, 302, 303, 307, 308].contains(http.statusCode), let to = http.value(forHTTPHeaderField: "Location"),
               let next = URL(string: to, relativeTo: request.url)?.absoluteURL {
                return (ThingAnswer(status: http.statusCode, headers: headers, body: Data()), next)
            }
            let cap = Self.answerBytes
            let over = ThingRefusal(words: "the answer is over \(cap / 1024 / 1024) MB")
            if http.expectedContentLength > Int64(cap) { throw over }
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count > cap { throw over }
            }
            return (ThingAnswer(status: http.statusCode, headers: headers, body: body), nil)
        } catch let error as URLError {
            throw ThingRefusal(words: error.code == .timedOut ? "no answer in time" : URLFetch.Failure(error).words)
        }
    }
}
#endif
