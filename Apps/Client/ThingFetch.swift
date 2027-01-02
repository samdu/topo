#if os(iOS)
import TopoCore
import Foundation
import Security
import TopoAuth
import TopoIdentity

/// The keys the person has given their Things, each for one Thing at one address and an item of its
/// own in iCloud Keychain, in the group the connections' tokens sync in, so two devices that write at
/// once write different items. None is ever in the memory or handed to a page, and no tool answers one.
/// For a key in the person's 1Password what is kept is its reference, which says they allowed that
/// one there, and `ThingSecrets` reads the key; that one `topo secret get` can answer, as it can any there.
struct ThingKeys: Sendable {
    var read: @Sendable (_ account: String) throws -> Data?
    var write: @Sendable (_ account: String, Data) throws -> Void
    var delete: @Sendable (_ account: String) throws -> Void
    /// The name of each and when it was last given.
    var accounts: @Sendable () throws -> [(name: String, given: Date)] = { [] }

    static let keychain: ThingKeys = {
        let identity = TopoIdentity.current
        let group = KeychainConnectionStore(identity: identity).syncGroup
        let item: @Sendable (String) -> KeychainItem = { KeychainItem(service: service(identity), account: $0, syncGroup: group) }
        return ThingKeys(read: {
            // A clear refused at a sign-out left an earlier login's.
            guard ConnectionsLeftBehind().controlSecrets == nil else { throw CocoaError(.fileReadNoPermission) }
            let item = item($0)
            // One given to a build with no sync group goes on to the other devices.
            try item.promote()
            return try item.read()
        }, write: { try item($0).write($1) }, delete: { try item($0).delete() }, accounts: {
            guard ConnectionsLeftBehind().controlSecrets == nil else { throw CocoaError(.fileReadNoPermission) }
            var found: CFTypeRef?
            let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service(identity), kSecAttrSynchronizable: kSecAttrSynchronizableAny,
                                              kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true] as CFDictionary, &found)
            if status == errSecItemNotFound { return [] }
            guard status == errSecSuccess, let items = found as? [[String: Any]] else { throw ControlSecrets.Failure(status: status) }
            return items.compactMap { one in
                (one[kSecAttrAccount as String] as? String).map { ($0, one[kSecAttrModificationDate as String] as? Date ?? .distantPast) }
            }
        })
    }()

    private static func service(_ identity: TopoIdentity) -> String { "\(identity.connections).things" }

    /// Every key any Thing has been given that this device holds, whatever the Things name now.
    static func held() throws -> [String] {
        guard ConnectionsLeftBehind().controlSecrets == nil else { throw CocoaError(.fileReadNoPermission) }
        var found: CFTypeRef?
        let status = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: service(.current), kSecAttrSynchronizable: kSecAttrSynchronizableAny,
                                          kSecMatchLimit: kSecMatchLimitAll, kSecReturnData: true] as CFDictionary, &found)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = found as? [Data] else { throw ControlSecrets.Failure(status: status) }
        return items.map { String(decoding: $0, as: UTF8.self) }.filter { !ThingReach.Key.isItem($0) }
    }

    /// Takes the ones on this device alone, a build's with no sync group. A synced one is every
    /// device's and stays, as a connection's token does.
    static func clearHere() throws {
        let status = SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service(.current)] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ControlSecrets.Failure(status: status) }
    }

    /// A slug holds no space, so no two pairs share a name.
    private static func account(_ slug: String, _ address: ThingAddress) -> String { "\(slug) \(address.text)" }

    func key(of slug: String, for address: ThingAddress) throws -> String? {
        try read(Self.account(slug, address)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Whether the person has given `reach` its key, or allowed the one it names in 1Password.
    func has(_ reach: ThingReach, of slug: String) throws -> Bool { try kept(for: reach, of: slug) != nil }

    /// The key kept for `reach`, or for one in 1Password its reference once that is allowed. One
    /// kept for what the Thing named before is neither.
    func kept(for reach: ThingReach, of slug: String) throws -> String? {
        guard let kept = try key(of: slug, for: reach.address) else { return nil }
        if let item = reach.key?.item { return kept == item ? kept : nil }
        return ThingReach.Key.isItem(kept) ? nil : kept
    }

    /// Takes every key a deleted Thing was given by then, those for addresses it no longer names too.
    func take(of slug: String, upTo at: Date) throws {
        for one in try accounts() where one.name.hasPrefix(slug + " ") && one.given <= at { try delete(one.name) }
    }

    func set(_ key: String?, of slug: String, for address: ThingAddress) throws {
        let account = Self.account(slug, address)
        if let key { try write(account, Data(key.utf8)) } else { try delete(account) }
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

    /// A header's name as HTTP has it, a token.
    static func isHeader(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~-]{1,128}/) != nil }

    init(url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) {
        (self.url, self.method, self.body) = (url, method.uppercased(), body)
        self.headers = headers.filter { name, value in
            guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
            let name = name.lowercased()
            return Self.isHeader(name) && !Self.kept.contains(name) && !name.hasPrefix("proxy-") && !name.hasPrefix("sec-")
        }
    }

    init?(_ message: [String: Any]) {
        guard let url = (message["url"] as? String).flatMap({ URL(string: $0) }),
              let method = (message["method"] as? String)?.uppercased(), Self.methods.contains(method) else { return nil }
        let text = message["body"] as? String ?? ""
        // Four characters to three bytes, so one too long is refused before it is read.
        guard text.utf8.count <= Self.bodyBytes / 3 * 4 + 4, let body = Data(base64Encoded: text),
              body.count <= Self.bodyBytes else { return nil }
        self.init(url: url, method: method, headers: message["headers"] as? [String: String] ?? [:], body: body.isEmpty ? nil : body)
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
    var secrets = ThingSecrets.shared
    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    /// `ask` is asked for the key of an address that takes one and has none yet, and answers with it
    /// or with nil; for one in 1Password it is asked whether that may be used, and answers with
    /// its reference. `thing` is read at each hop, so an address taken out of it is no longer reached.
    @MainActor
    func answer(_ asked: ThingAsk, for thing: @MainActor () -> Thing, ask: @MainActor (ThingReach) async throws -> String?) async throws -> ThingAnswer {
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
                do { kept = try keys.kept(for: reach, of: slug) } catch { throw ThingRefusal(words: "the key for \(address.host) could not be read") }
                var given: String
                if let kept {
                    given = kept
                } else if let answer = try await ask(reach) {
                    given = answer
                } else {
                    throw ThingRefusal(words: key.item == nil ? "no key has been given for \(address.host)" : "the person has not allowed the key in 1Password for \(address.host)")
                }
                try Task.checkCancellation()
                if let item = key.item {
                    given = try await secrets.value(of: item)
                    // It may have been taken back while 1Password was read, or the page have gone.
                    guard (try? keys.has(reach, of: slug)) == true, !Task.isCancelled else { throw ThingRefusal(words: "the key in 1Password is no longer allowed") }
                }
                // Asked after the wait: the Thing may name something else by now.
                guard thing().slug == slug, thing().reaches.contains(reach) else { throw ThingRefusal(words: "this Thing has changed") }
                request.setValue(key.prefix + given, forHTTPHeaderField: key.header)
            }
            let (answer, next) = try await send(request, on: session)
            if answer.status == 401, let item = reach.key?.item { await secrets.forget(item) }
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
