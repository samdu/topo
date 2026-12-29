import Foundation
import TopoAuth

/// What `op` said: its status and its two streams.
public struct OnePasswordExit: Sendable, Equatable {
    public var status: Int32
    public var output: String
    public var errors: String

    public init(status: Int32, output: String, errors: String) {
        self.status = status
        self.output = output
        self.errors = errors
    }

    /// What `op` said went wrong: its `[ERROR]` lines when it wrote any, without the notes it
    /// writes on every run (the daemon it may not start, the config directory the call made),
    /// otherwise all of its standard error; empty when it said nothing.
    public var said: String {
        let lines = errors.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let errorLines = lines.filter { $0.hasPrefix("[ERROR]") }
        return (errorLines.isEmpty ? lines.filter { !$0.isEmpty } : errorLines).joined(separator: "\n")
    }
}

/// Runs 1Password's `op` with a service-account token: in the phone's guest (`GuestOnePassword`)
/// or on the Mac (`MacOnePassword`), and a test's stand-in.
public protocol OnePasswordRunning: Sendable {
    func run(_ arguments: [String], token: String) async throws -> OnePasswordExit
}

/// The vaults `op vault list --format json` names, or nil when what it printed is not that list.
public enum OnePasswordVaults {
    public static let arguments = ["vault", "list", "--format", "json"]

    public struct Vault: Decodable, Equatable, Sendable {
        public var id: String
        public var name: String
    }

    public static func read(_ output: String) -> [Vault]? {
        try? JSONDecoder().decode([Vault].self, from: Data(output.utf8))
    }
}

/// A tool's answer as lines: one record a line, fields apart by ` | `.
public enum ToolLines {
    /// One record a line, fields apart by ` | `, nothing where a field is empty. A field's own
    /// line breaks become spaces (`flat`), so a title of two lines is still one record's line.
    public static func line(_ fields: [String?]) -> String {
        fields.compactMap { $0 }.map(flat).filter { !$0.isEmpty }.joined(separator: " | ")
    }

    /// `text` on one line: each run of line breaks a space.
    public static func flat(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    public static func lines(_ lines: [String], none: String) -> String {
        lines.isEmpty ? none + "\n" : lines.joined(separator: "\n") + "\n"
    }
}

/// The `topo secret` requests in flight, and the clears of the 1Password token they must not run
/// across. A request is let in, under one lock, only while no clear is running; a clear, under the
/// same lock, cancels every request in flight before it starts, and a request cancelled is never
/// answered with what it read. So a request either answers before a clear or answers nothing, and
/// one let in after a refused clear sees its words. A clear does not wait for a request: its
/// cancel ends `op`, and a sign-out stays synchronous.
public final class SecretRequests: @unchecked Sendable {
    private let lock = NSLock()
    private var clearRunning = false
    private var cleared = 0
    private var running: [UUID: Task<ToolReply, Never>] = [:]

    public static let stopped = ToolReply.failed("Stopped: 1Password was disconnected, or the app signed out, while this ran.\n")
    public static let whileClearing = ToolReply.failed("1Password is being disconnected; ask again once it is.\n")

    public init() {}

    /// How many clears there have been, by which what was read before one is told from what the
    /// same token reads after it.
    public var clears: Int { lock.withLock { cleared } }

    /// Runs `body` as one request, unless a clear is running or `refusal` answers one, both read
    /// under the lock a clear takes.
    public func run(refusal: () -> ToolReply?, _ body: @escaping @Sendable () async -> ToolReply) async -> ToolReply {
        let id = UUID()
        let started = lock.withLock { () -> Result<Task<ToolReply, Never>, Refusal> in
            if clearRunning { return .failure(Refusal(reply: Self.whileClearing)) }
            if let reply = refusal() { return .failure(Refusal(reply: reply)) }
            let task = Task { await body() }
            running[id] = task
            return .success(task)
        }
        let task: Task<ToolReply, Never>
        switch started {
        case .failure(let refusal): return refusal.reply
        case .success(let running): task = running
        }
        let reply = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        return lock.withLock {
            running[id] = nil
            return task.isCancelled ? Self.stopped : reply
        }
    }

    /// Runs a clear of the token: every request in flight cancelled first, none let in until it
    /// has finished.
    public func clearing(_ clear: () -> Void) {
        lock.withLock {
            clearRunning = true
            cleared += 1
            running.values.forEach { $0.cancel() }
        }
        clear()
        lock.withLock { clearRunning = false }
    }

    private struct Refusal: Error { let reply: ToolReply }
}

/// `topo secret`: the person's secrets from the 1Password vaults their service account reaches,
/// read by `op` in a process the app starts with the token only the app holds — the phone's guest
/// or the hub's Mac, whichever `onePassword` runs it on. The mind is answered with values, never
/// the token. Reads only: `vault list`, `item list`, `item get` and `read` are all `op` is ever
/// asked.
public struct SecretTool: Tool {
    public let store: any ConnectionStore
    public let onePassword: any OnePasswordRunning
    /// A refused clear's words, read as each request is let in: while it stands the token is an
    /// earlier login's, and `op` is not run with it (the phone's `ConnectionsLeftBehind`).
    public var refusal: @Sendable () -> String?
    /// Where a request waits on no clear of the token and a clear ends it.
    public var requests: SecretRequests
    /// Where the person connects 1Password on the device serving the tool.
    public var connectIn: String

    public let name = "secret"
    public let summary = "the person's secrets from their connected 1Password vaults: list them, read one"
    public let usage = """
    topo secret vaults                      the vaults the connection reaches, id first
    topo secret list [VAULT]                the items, one a line: id, title, category, vault
    topo secret show ITEM VAULT             what one item holds, no values: an `item` line, then a line for each
                                            field (label, type, purpose, section) and each file (name, size),
                                            ending in the reference `get` takes where `op` gave one. ITEM is an
                                            id or a title, VAULT the vault `list` names: a service account is
                                            refused an item without its vault
    topo secret get op://VAULT/ITEM/FIELD   one field's value, or one file's text with the file's name for FIELD
    topo secret get op://VAULT/ITEM         the text of the item's one file (a Document); an item with several
                                            files is status 2 naming each, and one with none status 1

    A file is answered as text: one that is not UTF-8 does not come back whole.
    """

    /// The phone's place: Settings › Connections › 1Password.
    public static let phone = "Settings › Connections › 1Password"
    /// The hub's place: its menu's Connections.
    public static let hub = "Topo Hub's menu › Connections › 1Password, or on the phone in Settings › Connections"

    public static let notConnected = notConnected(in: phone)

    public static func notConnected(in place: String) -> String {
        "1Password is not connected: the person connects it in \(place).\n"
    }

    public init(store: any ConnectionStore, onePassword: any OnePasswordRunning, refusal: @escaping @Sendable () -> String?,
                requests: SecretRequests, connectIn: String) {
        self.store = store
        self.onePassword = onePassword
        self.refusal = refusal
        self.requests = requests
        self.connectIn = connectIn
    }

    public enum Call: Equatable, Sendable {
        case vaults
        case list(vault: String?)
        case get(reference: String)
        /// What an item holds, its values withheld.
        case show(item: String, vault: String)
        /// The one file of an item, by `op://VAULT/ITEM`.
        case file(vault: String, item: String)

        /// What `op` is asked first: for `file`, what the item holds, and then one `read`.
        public var arguments: [String] {
            switch self {
            case .vaults: OnePasswordVaults.arguments
            case .list(nil): ["item", "list", "--format", "json"]
            case .list(let vault?): ["item", "list", "--vault", vault, "--format", "json"]
            case .get(let reference): Self.read(reference)
            case .show(let item, let vault), .file(let vault, let item):
                ["item", "get", "--vault", vault, "--format", "json", "--", item]
            }
        }

        public static func read(_ reference: String) -> [String] { ["read", "--no-newline", "--", reference] }
    }

    /// What `op item get --format json` says of an item, less every value: nothing here has a
    /// property a field's value, a one-time code or a URL could be decoded into, so none can
    /// reach an answer.
    public struct Item: Decodable, Equatable, Sendable {
        public struct Vault: Decodable, Equatable, Sendable {
            public var id: String
            public var name: String
        }
        public struct Section: Decodable, Equatable, Sendable {
            public var label: String?
        }
        public struct Field: Decodable, Equatable, Sendable {
            public var id: String
            public var label: String?
            public var type: String?
            public var purpose: String?
            public var section: Section?
            public var reference: String?
        }
        public struct File: Decodable, Equatable, Sendable {
            public var id: String
            public var name: String?
            public var size: Int?
            public var section: Section?
        }
        public var id: String
        public var title: String
        public var category: String
        public var vault: Vault
        public var fields: [Field]?
        public var files: [File]?

        public static func read(_ output: String) -> Item? {
            try? JSONDecoder().decode(Item.self, from: Data(output.utf8))
        }

        /// A file's reference by ids, which reach it whatever its name holds.
        public func reference(to file: File) -> String { "op://\(vault.id)/\(id)/\(file.id)" }

        private func line(_ file: File) -> String {
            ToolLines.line(["file", file.name ?? file.id, file.size.map { "\($0) bytes" },
                            file.section?.label.map { "section " + $0 }, reference(to: file)])
        }

        /// The `item` line, then a line a field and a line a file, each ending in its reference where
        /// `op` gave one.
        public var lines: [String] {
            [ToolLines.line(["item", id, title, category, vault.name])]
                + (fields ?? []).map { ToolLines.line(["field", $0.label ?? $0.id, $0.type, $0.purpose, $0.section?.label.map { "section " + $0 },
                                                       $0.reference]) }
                + (files ?? []).map(line)
        }

        /// Each file's line, for an item `get` cannot choose one of.
        public var fileLines: [String] { (files ?? []).map(line) }
    }

    public static func parse(_ arguments: [String]) -> Call? {
        switch arguments.first {
        case "vaults" where arguments.count == 1: return .vaults
        case "list" where arguments.count == 1: return .list(vault: nil)
        case "list" where arguments.count == 2 && !arguments[1].hasPrefix("-") && !arguments[1].isEmpty:
            return .list(vault: arguments[1])
        case "get" where arguments.count == 2 && isReference(arguments[1]): return .get(reference: arguments[1])
        case "get" where arguments.count == 2:
            guard let parts = parts(of: arguments[1]), parts.count == 2, isName(parts[0]) else { return nil }
            return .file(vault: parts[0], item: parts[1])
        case "show" where arguments.count == 3 && isName(arguments[1], dashed: true) && isName(arguments[2]):
            return .show(item: arguments[1], vault: arguments[2])
        default: return nil
        }
    }

    /// `op://vault/item/field`, or with a section, and nothing that is not printable on one line.
    public static func isReference(_ text: String) -> Bool {
        parts(of: text).map { (3...4).contains($0.count) } ?? false
    }

    /// The parts of `op://a/b/…`, each non-empty, or nil for text that is not that or is not
    /// printable on one line.
    private static func parts(of text: String) -> [String]? {
        guard text.hasPrefix("op://"), !text.contains(where: { $0.isWhitespace && $0 != " " }),
              !text.contains(where: \.isNewline) else { return nil }
        let parts = text.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        return parts.allSatisfy { !$0.isEmpty } ? parts : nil
    }

    /// A vault's or an item's name or id as an argument of `op`'s: one line, not empty, and not
    /// starting with a dash unless it is the item, which follows `--`.
    private static func isName(_ text: String, dashed: Bool = false) -> Bool {
        !text.isEmpty && !text.contains(where: { $0.isWhitespace && $0 != " " }) && !text.contains(where: \.isNewline)
            && (dashed || !text.hasPrefix("-"))
    }

    /// Said while a refused clear stands.
    private static func refused(_ words: String) -> ToolReply {
        .failed("1Password is not used: at an earlier sign-out \(words). "
                + "The app tries again at each launch, and Disconnect in Settings › Connections tries now.\n")
    }

    /// One request through `requests`: refused while a refused clear stands or a clear runs,
    /// and answering nothing if a clear starts while it runs.
    public func run(_ arguments: [String]) async -> ToolReply {
        guard let call = Self.parse(arguments) else { return .usage(usage) }
        let refusal = refusal
        return await requests.run(refusal: { refusal().map(Self.refused) }) { await answer(call) }
    }

    private func answer(_ call: Call) async -> ToolReply {
        let connection: Connection?
        do {
            let store = store
            connection = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try store.load(.onePassword) })
                }
            }
        } catch {
            return .failed("The 1Password connection could not be read from the keychain: \(error)\n")
        }
        guard let connection else { return ToolReply(status: ToolReply.failed, text: Self.notConnected(in: connectIn)) }
        // A clear that started while the keychain was read cancelled this request: the token read
        // may be a login's that is gone, and `op` is not run with it.
        guard !Task.isCancelled else { return SecretRequests.stopped }
        let output: String
        switch await ask(call.arguments, connection) {
        case .success(let said): output = said
        case .failure(let refusal): return refusal.reply
        }
        switch call {
        case .vaults:
            guard let vaults = OnePasswordVaults.read(output) else { return .failed("op answered something unreadable\n") }
            return .ok(ToolLines.lines(vaults.map { ToolLines.line([$0.id, $0.name]) }, none: "no vaults"))
        case .list:
            struct Listed: Decodable {
                struct Vault: Decodable { var name: String }
                var id: String
                var title: String
                var category: String
                var vault: Vault?
            }
            guard let items = try? JSONDecoder().decode([Listed].self, from: Data(output.utf8)) else {
                return .failed("op answered something unreadable\n")
            }
            return .ok(ToolLines.lines(items.map { ToolLines.line([$0.id, $0.title, $0.category, $0.vault?.name]) },
                                       none: "no items"))
        case .get:
            return .ok(output + "\n")
        case .show:
            guard let item = Item.read(output) else { return .failed("op answered something unreadable\n") }
            return .ok(ToolLines.lines(item.lines, none: "nothing"))
        case .file(let vault, let name):
            guard let item = Item.read(output) else { return .failed("op answered something unreadable\n") }
            let files = item.files ?? []
            guard let file = files.first else {
                return .failed("\(item.title) holds no file: topo secret show \(Self.quoted(name)) \(Self.quoted(vault)) lists its fields\n")
            }
            guard files.count == 1 else {
                return .usage("\(item.title) holds \(files.count) files; get one by its reference:\n" + ToolLines.lines(item.fileLines, none: ""))
            }
            // A clear that started while the item was read: the second read is not made.
            guard !Task.isCancelled else { return SecretRequests.stopped }
            switch await ask(Call.read(item.reference(to: file)), connection) {
            // The file as `op` gave it: no line is added to one that may end in its own.
            case .success(let text): return .ok(text)
            case .failure(let refusal): return refusal.reply
            }
        }
    }

    /// A reply carried as a failure.
    private struct Refusal: Error {
        var reply: ToolReply
    }

    /// One run of `op`: what it printed, or why that is not an answer. The token is never an
    /// answer, however op comes by it: a field holding the service account's own token, or a name
    /// that is it, is refused whole, and so is an item holding it, shown or not.
    private func ask(_ arguments: [String], _ connection: Connection) async -> Result<String, Refusal> {
        let exit: OnePasswordExit
        do {
            exit = try await onePassword.run(arguments, token: connection.token)
        } catch {
            return .failure(Refusal(reply: .failed("1Password's op could not be run: \(error)\n")))
        }
        guard exit.status == 0 else {
            return .failure(Refusal(reply: .failed("op: \(exit.said.isEmpty ? "status \(exit.status)" : exit.said)\n")))
        }
        guard !exit.output.contains(connection.token) else {
            return .failure(Refusal(reply: .failed("1Password answered this connection's own service-account token, which is never answered.\n")))
        }
        return .success(exit.output)
    }

    /// A name as a shell word, for a call the answer suggests.
    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
