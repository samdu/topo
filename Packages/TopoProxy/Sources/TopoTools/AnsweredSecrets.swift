import Foundation
import TopoAuth
import TopoCore

/// The values the guest was handed or gave the app that are secrets of the person's: what `topo secret`
/// answered and what `topo control secret set` was given. They are remembered so that each is hidden
/// wherever it is in an agent's transcript (`ThingAgents`) or a conversation sent to another device (`SessionPacker`), since what a command does with one cannot
/// be told from the command.
///
/// One item in this device's keychain alone, where the 1Password token that reads the same values is,
/// until a sign-out: a transcript can be kept long after the app that answered has closed.
public final class AnsweredSecrets: @unchecked Sendable {
    public static let shared = AnsweredSecrets()
    /// The most kept, in bytes of all of them, the oldest let go first. One larger by itself, a file and
    /// no key, is not remembered, and lets none of the others go.
    public static let most = 512 * 1024

    private let item: KeychainItem
    private let lock = NSLock()
    /// Nil until the keychain has been read.
    private var values: [String]?

    public init(item: KeychainItem = KeychainItem(service: "zone.hexagon.topo.answered-secrets", account: "values")) { self.item = item }

    /// Remembered and not in the keychain yet: it refused the read or the write.
    private var waiting: [String] = []

    /// Never fails the call the value is for: one the keychain refuses is known until the app closes, and
    /// is written at the next chance.
    public func remember(_ value: String) {
        guard value.utf8.count <= Self.most else { return TopoLog(.cloud).notice("answered secrets: one too large to be remembered") }
        lock.withLock {
            waiting.removeAll { $0 == value }
            waiting.append(value)
            _ = try? settle()
        }
    }

    /// Every one. Throws when the keychain cannot be read, and then none can be said to be hidden.
    public func held() throws -> [String] { try lock.withLock { try settle() } }

    public func forget() throws {
        try lock.withLock {
            try item.delete()
            (values, waiting) = ([], [])
        }
    }

    /// All of them, with those waiting written if the keychain takes them. Throws when it cannot be read.
    private func settle() throws -> [String] {
        let kept = try values ?? item.read().map { try JSONDecoder().decode([String].self, from: $0) } ?? []
        values = kept
        guard !waiting.isEmpty else { return kept }
        var all = kept.filter { !waiting.contains($0) } + waiting
        var bytes = all.reduce(0) { $0 + $1.utf8.count }
        while bytes > Self.most { bytes -= all.removeFirst().utf8.count }
        do {
            try item.write(JSONEncoder().encode(all))
            (values, waiting) = (all, [])
        } catch { TopoLog(.cloud).notice("answered secrets: not in the keychain yet: \(error)") }
        return all
    }
}

/// `op` for `topo secret`, whose every answered value is remembered before it is handed on.
public struct RememberingOnePassword: OnePasswordRunning {
    public let inner: any OnePasswordRunning
    public var remember: @Sendable (String) -> Void

    public init(inner: any OnePasswordRunning, remember: @escaping @Sendable (String) -> Void = { AnsweredSecrets.shared.remember($0) }) {
        (self.inner, self.remember) = (inner, remember)
    }

    public func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
        let exit = try await inner.run(arguments, token: token)
        // One whose request a sign-out ended is answered to nobody.
        if arguments.first == "read", exit.status == 0, !exit.output.isEmpty, !Task.isCancelled { remember(exit.output) }
        return exit
    }
}
