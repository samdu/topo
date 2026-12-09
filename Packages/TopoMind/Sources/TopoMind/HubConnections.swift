import Foundation
import Observation
import TopoAuth
import TopoTools

/// The hub's Connections (`docs/hub.md`, *Connections on the hub*): GitHub and 1Password as the
/// keychain holds them (`KeychainConnectionStore`, synced from the person's other devices through
/// iCloud Keychain), a 1Password service-account token pasted here and checked with `op vault
/// list` before it is saved, and Disconnect, which removes a token everywhere it synced. GitHub
/// arrives by sync alone: the hub runs no device flow.
///
/// The 1Password check runs under a generation that Cancel, Disconnect and a second paste move,
/// so a check walked away from saves nothing; a clear of the token runs through `secrets`, which
/// ends every `topo secret` request in flight first.
@Observable @MainActor
public final class HubConnections {
    public enum GitHub: Equatable, Sendable {
        case disconnected
        case connected(login: String)
        case failed(String)
    }

    public enum OnePassword: Equatable, Sendable {
        case disconnected
        case verifying
        case connected(vaults: String)
        case failed(String)
    }

    public private(set) var github: GitHub = .disconnected
    public private(set) var onePassword: OnePassword = .disconnected

    /// Where a person makes a service account for the vault they choose.
    public static let onePasswordServiceAccounts = URL(string: "https://my.1password.com/developer-tools/infrastructure-secrets/serviceaccount")!
    /// Where the person revokes Topo's GitHub authorization, which a disconnect does not.
    public static let githubAuthorizations = URL(string: "https://github.com/settings/applications")!

    public let store: any ConnectionStore
    /// The `topo secret` requests in flight, which a clear of the 1Password token ends.
    public let secrets: SecretRequests
    private let op: any OnePasswordRunning
    /// The pasteboard's change count, and its clearing: the token pasted is taken off it once
    /// kept, unless something else has been copied since.
    private let pasteboardChanges: @MainActor () -> Int
    private let clearPasteboard: @MainActor () -> Void
    private var generation = 0
    /// A row saying a clear the keychain refused: its words stand until a retry gets through.
    private var githubClearRefused = false
    /// Whether 1Password's failure is one of reading the keychain, which `refresh` reads again;
    /// a refused or uncheckable token's words, and a refused clear's, stand.
    private var onePasswordUnread = false
    private var task: Task<Void, Never>?

    public init(store: any ConnectionStore = KeychainConnectionStore(), op: any OnePasswordRunning = MacOnePassword(),
                secrets: SecretRequests = SecretRequests(),
                pasteboardChanges: @escaping @MainActor () -> Int = { 0 }, clearPasteboard: @escaping @MainActor () -> Void = {}) {
        self.store = store
        self.op = op
        self.secrets = secrets
        self.pasteboardChanges = pasteboardChanges
        self.clearPasteboard = clearPasteboard
        refresh()
    }

    /// The rows as the keychain now holds them, for a token connected or disconnected on another
    /// device since they were read: iCloud Keychain says nothing as one arrives, so the menu asks
    /// as it opens, a row that could not be read included. A row in the middle of a check, or
    /// saying a clear the keychain refused, is left as it is.
    public func refresh() {
        if !githubClearRefused { github = Self.standing(store) }
        if onePassword.settled || onePasswordUnread { readOnePassword() }
    }

    /// What the keychain holds: connected, not, or unreadable — which is said, never taken for
    /// not connected.
    private static func standing(_ store: any ConnectionStore) -> GitHub {
        do {
            return try store.load(.github).map { .connected(login: $0.account) } ?? .disconnected
        } catch {
            return .failed("The GitHub connection could not be read from this Mac's keychain: \(error)")
        }
    }

    private func readOnePassword() {
        onePassword = Self.standingOnePassword(store)
        if case .failed = onePassword { onePasswordUnread = true } else { onePasswordUnread = false }
    }

    private static func standingOnePassword(_ store: any ConnectionStore) -> OnePassword {
        do {
            return try store.load(.onePassword).map { .connected(vaults: $0.account) } ?? .disconnected
        } catch {
            return .failed("The 1Password connection could not be read from this Mac's keychain: \(error)")
        }
    }

    /// Takes a pasted service-account token, checks it with `op vault list` on this Mac, and saves
    /// it with the names of the vaults it reaches only when that answers with at least one. The
    /// text must be one `ops_` token and nothing else (`Connection.isServiceAccountToken`).
    public func connectOnePassword(pasted: String) {
        let token = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let generation = supersede()
        guard Connection.isServiceAccountToken(token) else {
            onePassword = .failed("That is not a 1Password service-account token, which is ops_ and then only letters, digits and underscores. Copy the token 1Password showed when the service account was made.")
            return
        }
        onePassword = .verifying
        let pasted = pasteboardChanges()
        task = Task { [op, store] in
            do {
                let exit = try await op.run(OnePasswordVaults.arguments, token: token)
                guard generation == self.generation else { return }
                guard exit.status == 0, let vaults = OnePasswordVaults.read(exit.output) else {
                    onePassword = .failed("1Password refused the token: \(exit.said.isEmpty ? "status \(exit.status)" : exit.said)")
                    return
                }
                guard !vaults.isEmpty else {
                    onePassword = .failed("The service account reaches no vault. Give it one in 1Password and paste the token again.")
                    return
                }
                let names = vaults.map(\.name).joined(separator: ", ")
                try store.save(Connection(token: token, account: names), for: .onePassword)
                onePassword = .connected(vaults: names)
                if pasteboardChanges() == pasted { clearPasteboard() }
            } catch {
                guard generation == self.generation else { return }
                onePassword = .failed("The token could not be checked: \(error)")
            }
        }
    }

    /// Stops a check in flight; what was connected before stays.
    public func cancelOnePassword() {
        supersede()
        readOnePassword()
    }

    /// Forgets the service-account token on this Mac and on every device it synced to, ending
    /// every `topo secret` request in flight first.
    public func disconnectOnePassword() {
        supersede()
        secrets.clearing {
            do {
                try store.clear(.onePassword)
                onePassword = .disconnected
            } catch {
                onePassword = .failed("The token could not be removed from this Mac's keychain: \(error)")
            }
        }
    }

    /// Forgets the GitHub token on this Mac and on every device it synced to.
    public func disconnectGitHub() {
        do {
            try store.clear(.github)
            githubClearRefused = false
            github = .disconnected
        } catch {
            githubClearRefused = true
            github = .failed("The token could not be removed from this Mac's keychain: \(error)")
        }
    }

    @discardableResult
    private func supersede() -> Int {
        generation += 1
        onePasswordUnread = false
        task?.cancel()
        task = nil
        return generation
    }
}

extension HubConnections.OnePassword {
    /// Not in the middle of a check: a row `refresh` may read again.
    var settled: Bool {
        switch self {
        case .disconnected, .connected: true
        case .verifying, .failed: false
        }
    }
}
