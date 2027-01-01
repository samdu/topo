import Foundation
import Network
import Security
import TopoAuth
import TopoCore
import TopoTools

/// A control's request made: its secrets resolved from the keychain immediately before, then one
/// data task on an ephemeral session under an absolute deadline, no redirect followed, no retry,
/// and the response read no further than its status. What it carried — a header's value, a secret,
/// the query, the body, the response — goes nowhere: not the taps' log, not a log line (Review
/// Focus 13).
extension ControlRequest {
    /// From the start to the answer, whatever the server trickles. Two clocks keep it at the same
    /// seconds, a sleep beside the request and the session's own timeouts, and they land together:
    /// either can be first, so both answer `timedOut`. Neither bounds the answer while the
    /// cooperative pool or the caller's actor is held, since the request's child resumes on the
    /// same pool as the sleep.
    static let deadline: Duration = .seconds(10)

    /// A request's status as A's taps record a run's: `0` for a 2xx, `1` for anything else or
    /// nothing sent, `4` at the deadline; with the HTTP code when the server answered one.
    struct Answer: Equatable, Sendable {
        var status: Int32
        var code: Int?
    }

    static func perform(_ form: Form, secrets: ControlSecrets, leftBehind: ConnectionsLeftBehind = ConnectionsLeftBehind(),
                        deadline: Duration = deadline, sessionTimeout: Duration? = nil) async -> Answer {
        // While a clear of the control secrets refused at a sign-out stands, what the keychain
        // holds is an earlier login's, so a request naming one sends nothing.
        if !form.secrets.isEmpty, leftBehind.controlSecrets != nil { return Answer(status: ToolReply.failed) }
        // A reference to a missing secret sends nothing.
        let names = form.secrets
        let values = names.isEmpty ? [:] : ((try? await secrets.offThePool { secrets in
            names.reduce(into: [String: String]()) { found, name in found[name] = try? secrets.read(name) }
        }) ?? [:])
        guard let request = form.urlRequest(secret: { values[$0] }) else { return Answer(status: ToolReply.failed) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.waitsForConnectivity = false
        // The session's clock is the deadline's; a test sets it apart to say which one answered.
        let timeout = sessionTimeout ?? deadline
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        let session = URLSession(configuration: configuration, delegate: URLFetch.NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        return await withTaskGroup(of: Answer?.self) { group in
            group.addTask {
                do {
                    // The bytes are never read: the answer is the status line and its headers.
                    let (_, response) = try await session.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode
                    return Answer(status: (200..<300).contains(code ?? 0) ? 0 : ToolReply.failed, code: code)
                } catch {
                    return Task.isCancelled ? nil : Answer(failure: error)
                }
            }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return Task.isCancelled ? nil : Answer(status: ToolReply.timedOut)
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? Answer(status: ToolReply.timedOut)
        }
    }
}

extension ControlRequest.Answer {
    init(status: Int32) { self.init(status: status, code: nil) }

    /// A request that threw: the session's own timeout is the deadline seen by its clock, and
    /// anything else is a failure. Nothing of the error is kept.
    init(failure: any Error) {
        self.init(status: (failure as? URLError)?.code == .timedOut ? ToolReply.timedOut : ToolReply.failed)
    }
}

extension ControlRequest.Form {
    /// The request this form sends, each `${secret:<name>}` replaced by `secret`'s value, or nil
    /// when one names a secret the keychain does not hold or the URL carries userinfo.
    func urlRequest(secret: (String) -> String?) -> URLRequest? {
        var values: [String: String] = [:]
        for name in secrets {
            guard let value = secret(name) else { return nil }
            values[name] = value
        }
        func resolve(_ text: String) -> String {
            text.replacing(ControlRequest.reference) { values[String($0.output.1)] ?? "" }
        }
        guard let url = URL(string: self.url), !ControlRequest.hasUserinfo(self.url) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        for header in headers { request.setValue(resolve(header.value), forHTTPHeaderField: header.name) }
        if let body { request.httpBody = Data(resolve(body).utf8) }
        return request
    }
}

/// The credentials a control's `request` names, set by `topo control secret`: one generic-password
/// item per name in the device keychain, this device only and never synced, under their own
/// service. A document never holds a value, only its name (Review Focus 14); a sign-out removes
/// every one.
struct ControlSecrets: Sendable {
    static let service = "zone.hexagon.topo.control-secret"
    /// A secret's name: what a `${secret:<name>}` reference can name.
    static func isName(_ name: String) -> Bool { name.wholeMatch(of: /[A-Za-z0-9_.-]{1,64}/) != nil }

    var service = ControlSecrets.service
    /// Called on the queue each keychain call runs on, just before it: a test's view of where.
    var calling: @Sendable () -> Void = {}

    struct Failure: Error, Equatable {
        var status: OSStatus
    }

    private func item(_ name: String) -> KeychainItem { KeychainItem(service: service, account: name) }

    func read(_ name: String) throws -> String? {
        calling()
        return try item(name).read().map { String(decoding: $0, as: UTF8.self) }
    }

    func set(_ value: String, name: String) throws {
        calling()
        try item(name).write(Data(value.utf8))
    }

    func clear(_ name: String) throws {
        calling()
        try item(name).delete()
    }

    /// `work`, which makes synchronous Security calls, on a queue of its own and not on the
    /// cooperative pool an async caller is on.
    func offThePool<T: Sendable>(_ work: @escaping @Sendable (ControlSecrets) throws -> T) async throws -> T {
        let secrets = self
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try work(secrets) })
            }
        }
    }

    /// The names held, never their values.
    func names() throws -> [String] {
        calling()
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw Failure(status: status) }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    /// Every one, at a sign-out.
    func clearAll() throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}

/// Local network access: the system's Local Network privilege, which a control's request to the
/// home network and the nudge to a hub on the LAN (`HubNudge`) both need. iOS has no API that asks
/// for it or says it (TN3179, *Understanding local network privacy*): the system raises its prompt
/// at the first local network operation the app makes in the foreground, denies one made in the
/// background while it is undetermined without asking or recording anything, and may deny an
/// operation at once while its prompt is still up. So `ask` opens a TCP connection to the host
/// and cancels it with nothing sent, which raises the prompt without making the request, and
/// reads the answer off that connection: ready on a local address is allowed, and the system
/// retries a waiting connection by itself once the person allows it; waiting with the path's
/// unsatisfied reason `localNetworkDenied` is denied only once the app is in front again at the
/// ask's bound, since while the prompt is up the app is not active and the same reason is what a
/// pending prompt shows. A host asked for while the app is away waits for the next foreground.
/// A nudge's or a step's connection that the system refuses for it, with the app in front, is a
/// refusal too (`refused`): an access kept as allowed is asked for no more, so nothing else would
/// find it turned off. What was last found is kept, and a kept refusal is checked again (`recheck`), since the
/// person can allow it in Settings and nothing tells the app: at each foreground once a hub is
/// known, and behind each nudge or step once the hub's key is in hand. The system answers an
/// operation from the choice it recorded and raises no prompt for it, so the check is silent; it
/// raises the prompt only when the system holds no choice any more (Reset Location & Privacy), as
/// any first operation does. A check that lands on the hub over Wi-Fi or Ethernet makes it allowed,
/// as does a control's ask that lands on a local address.
@MainActor
final class LocalNetworkAccess {
    static let shared = LocalNetworkAccess()

    enum State: String, Sendable {
        case allowed, denied
        case notAsked = "not asked"
    }

    private let defaults: UserDefaults
    private static let key = "topo.control.localNetwork"
    /// Hosts and ports named while the app was away, asked at the next foreground.
    private var waiting: [NWEndpoint] = []
    private var connections: [NWConnection] = []
    /// Whether the app is in front, which only the app knows.
    var isActive: () -> Bool = { false }
    /// Whether a check's ready connection says the access is allowed; a suite, whose listener is
    /// on loopback, hands its own.
    var checkLanded: @Sendable (NWPath?) -> Bool = { LocalNetworkAccess.landedOnLAN($0) }

    /// Whether the system refuses a connection for local network access, which no simulator does.
    var isRefused: @Sendable (NWConnection) -> Bool = { $0.currentPath?.unsatisfiedReason == .localNetworkDenied }

    private let login: LoginLife

    init(defaults: UserDefaults = .standard, login: LoginLife = .shared) {
        self.defaults = defaults
        self.login = login
        login.onEnd { [weak self] in self?.endCheck?() }
    }

    var state: State { defaults.string(forKey: Self.key).flatMap(State.init(rawValue:)) ?? .notAsked }

    /// Whether `url`'s host may be on the local network, and so is asked for: every name, since
    /// what a name resolves to (`homeassistant.lan`, a split-horizon name) is known only where and
    /// when it is resolved, and a private or link-local address; never a public address. The
    /// probe resolves the name itself, and the system raises its prompt only when that connection
    /// lands on a local address, so a name that is public costs one connection cancelled unsent.
    nonisolated static func mayBeLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        let bare = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        if let v4 = IPv4Address(bare) { return isPrivate(v4) }
        if let v6 = IPv6Address(bare) { return isPrivate(v6) }
        return true
    }

    nonisolated static func isPrivate(_ address: IPv4Address) -> Bool {
        let b = [UInt8](address.rawValue)
        return b[0] == 10 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
            || (b[0] == 169 && b[1] == 254)
    }

    nonisolated static func isPrivate(_ address: IPv6Address) -> Bool {
        let b = [UInt8](address.rawValue)
        return (b[0] == 0xfe && b[1] & 0xc0 == 0x80) || b[0] & 0xfe == 0xfc
    }

    /// Whether a probe's connection landed on a local address, which is all its being ready says
    /// about local network access.
    nonisolated static func landedLocal(_ endpoint: NWEndpoint?) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return isPrivate(address)
        case .ipv6(let address): return isPrivate(address)
        default: return false
        }
    }

    /// Whether a check's connection landed on a local address over Wi-Fi or Ethernet. A VPN home
    /// reaches the same address with the access refused, being no local network (TN3179).
    nonisolated static func landedOnLAN(_ path: NWPath?) -> Bool {
        guard let path, landedLocal(path.remoteEndpoint) else { return false }
        return (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)) && !path.usesInterfaceType(.other)
    }

    /// Asks for access to `url`'s host if it may be local: now when the app is in front, else at
    /// the next foreground.
    func ask(for url: URL) {
        guard Self.mayBeLocal(url), let host = url.host() else { return }
        let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
        guard let endpointPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: endpointPort)
        if isActive() { open(endpoint) } else { waiting.append(endpoint) }
    }

    /// The app has come forward: what waited is asked now, and a kept refusal is checked again at
    /// `hub`, the endpoint of the hub the last turn here was left to, if there is one.
    func becameActive(hub: (host: String, port: UInt16)? = nil) {
        let asked = waiting
        waiting = []
        asked.forEach { open($0) }
        if let hub {
            endCheck?()
            recheck(host: hub.host, port: hub.port)
        }
    }

    /// Ends the check of a kept refusal under way, if one is: there is one at most.
    private var endCheck: (@MainActor () -> Void)?

    /// Checks a kept refusal again at `host`:`port`, with nobody waiting: `allowed` is recorded if
    /// the connection lands, and anything else leaves the refusal as it is. Nothing while a check
    /// is under way or no login stands. Begun only with the app in front, which the caller knows.
    private func recheck(host: String, port: UInt16) {
        guard state == .denied, endCheck == nil, login.epoch.isCurrent, let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        endCheck = open(.hostPort(host: NWEndpoint.Host(host), port: endpointPort), recheck: true) { [weak self] _ in
            self?.endCheck = nil
        }
    }

    /// One ask's connection: whether it was last refused for local network access, and whether
    /// its answer has been taken.
    @MainActor private final class Ask {
        var refused = false
        var done = false
    }

    /// An ask for a hub's endpoint is under way: a second turn meanwhile asks nothing.
    private var askingHub = false

    /// How long an ask watches its connection for the person's answer.
    var askBound: Duration = .seconds(30)

    /// The system refused a connection to a hub for local network access: an access kept as allowed was
    /// turned off. Only with the app in front, and the next nudge checks it again.
    func refused() {
        guard state == .allowed, isActive(), login.epoch.isCurrent else { return }
        Perf.mark("localNetwork.refused")
        defaults.set(State.denied.rawValue, forKey: Self.key)
    }

    /// Asks for access to a hub's `host`:`port`, the endpoint its lease names, when it has never
    /// been asked and the app is in front, and returns what the ask found once it is known or the
    /// ask's bound has passed: nil when nothing was asked or nothing was learned. An access already
    /// known is returned at once, with nothing asked. So is a kept refusal, which is checked again
    /// behind the answer (`recheck`) while the app is in front: the caller goes by the hub's public
    /// endpoint now, and by the LAN from the first nudge after a check that landed.
    func askForHub(host: String, port: UInt16) async -> State? {
        switch state {
        case .allowed: return .allowed
        case .denied:
            if isActive() { recheck(host: host, port: port) }
            return .denied
        case .notAsked: break
        }
        guard isActive(), !askingHub, let endpointPort = NWEndpoint.Port(rawValue: port) else { return nil }
        askingHub = true
        defer { askingHub = false }
        return await withCheckedContinuation { continuation in
            open(.hostPort(host: NWEndpoint.Host(host), port: endpointPort)) { continuation.resume(returning: $0) }
        }
    }

    /// Opens one probe. A `recheck` records only that the access is allowed: its refusal is the one
    /// already kept, and may be older than an answer another probe has recorded since. What it
    /// returns ends the probe with nothing learned.
    @discardableResult
    private func open(_ endpoint: NWEndpoint, recheck: Bool = false,
                      answered: (@MainActor (State?) -> Void)? = nil) -> @MainActor () -> Void {
        let connection = NWConnection(to: endpoint, using: .tcp)
        connections.append(connection)
        let ask = Ask()
        let finish: @MainActor (State?) -> Void = { [weak self] found in
            guard !ask.done else { return }
            ask.done = true
            if let found, let self, !(recheck && found == .denied) { self.defaults.set(found.rawValue, forKey: Self.key) }
            connection.cancel()
            self?.connections.removeAll { $0 === connection }
            answered?(found)
        }
        let checkLanded = recheck ? checkLanded : nil, isRefused = isRefused
        let mark = recheck ? "localNetwork.check" : "localNetwork.ask"
        connection.stateUpdateHandler = { @Sendable state in
            let ready: Bool, denied: Bool
            switch state {
            case .ready:
                ready = true
                denied = false
            case .waiting, .failed:
                ready = false
                denied = isRefused(connection)
            default: return
            }
            let path = connection.currentPath
            let local = ready && (checkLanded?(path) ?? Self.landedLocal(path?.remoteEndpoint))
            Task { @MainActor in
                if ready, !ask.done { Perf.mark("\(mark) \(local ? "landed" : "elsewhere")") }
                if ready { finish(local ? .allowed : nil) } else { ask.refused = denied }
            }
        }
        connection.start(queue: .global(qos: .utility))
        // A host that never answers is given up on, and nothing is ever sent on the connection. A
        // connection still refused for local network access with the app in front again is the
        // person's refusal; with the app not in front the prompt may still be up, and nothing is
        // recorded.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.askBound ?? .zero)
            guard !ask.done else { return }
            // The reason can come to the path after the connection last changed its state.
            if isRefused(connection) { ask.refused = true }
            Perf.mark("\(mark) \(ask.refused ? "refused" : "unanswered")")
            finish(ask.refused && self?.isActive() == true ? .denied : nil)
        }
        return { finish(nil) }
    }
}
