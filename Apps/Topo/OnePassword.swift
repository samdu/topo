import Foundation
import TopoTools
import TopoUserland

/// `op` in the guest, started by the app: installed at its pin first, then run as
/// `OnePasswordRun` runs it — the token in the environment of that call's processes, never an
/// argument and never the resident's, the call's config directory removed and the daemon `op`
/// leaves ended after it — with the token taken out of what `op` said on stderr.
struct GuestOnePassword: OnePasswordRunning {
    var install: @Sendable () async throws -> Void = { _ = try await Userland.shared.onePassword() }
    var runner: @Sendable ([String], String) async throws -> Guest.Exit = { try await OnePasswordRun.run($0, token: $1) }
    /// How long a run waits for the install. Nil waits until it ends: a connect, which the person
    /// watches and can cancel. `topo secret` has a bound (`toolBound`): the download waits, with no
    /// failure, for a network the data settings allow, and the mind is told that rather than nothing.
    var installBound: Duration?
    /// Where the install stands, for the words of a wait given up on.
    var standing: @MainActor @Sendable () -> String = { Userland.shared.onePasswordStanding }

    /// Under the 90 s a tool's answer has (`ToolService.defaultBound`), with time left for `op`.
    static let toolBound: Duration = .seconds(45)

    /// A wait for `op` given up on while its install goes on.
    struct NotReady: Error, CustomStringConvertible {
        let standing: String
        var description: String {
            "it is not ready on this phone (\(standing)). It downloads in the background, over Wi-Fi that is not a personal hotspot, with Low Data Mode off; ask again once it is here."
        }
    }

    /// A run cancelled while `op` is installing — a first connect or a new pin downloads it — runs
    /// nothing.
    func run(_ arguments: [String], token: String) async throws -> OnePasswordExit {
        try await installed()
        try Task.checkCancellation()
        let exit = try await runner(arguments, token)
        return OnePasswordExit(status: exit.status, output: exit.output,
                               errors: exit.errors.replacingOccurrences(of: token, with: "[token]"))
    }

    /// The install, for `installBound` at most. The wait for it ends when it is cancelled
    /// (`Userland.onePassword`), and the install itself goes on for the next run.
    private func installed() async throws {
        guard let installBound else { return try await install() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await install() }
            group.addTask {
                try await Task.sleep(for: installBound)
                throw NotReady(standing: await standing())
            }
            try await group.next()
        }
    }
}
