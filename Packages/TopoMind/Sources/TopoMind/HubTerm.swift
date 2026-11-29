import Foundation
import os

/// What SIGTERM does to a hub, from its first line to its last (`docs/hub.md`, *Kept running*).
/// One listener hears the signal for the process's life and asks this each time, so no signal
/// falls between a listener for the start and one for the running hub. Before the hub has
/// started nothing is held but its lock, and the quit is the exit; once it has, the quit is the
/// hub's own (the lease let go, the mind's process reaped), and the exit comes at its bound if
/// the quit has not made it by then. Every ending is an exit 0 of the caller's: a hub ended by
/// the signal's default exits as a crash does, and launchd starts a kept one again.
public final class HubTerm: Sendable {
    public enum Ending: Sendable, Equatable {
        /// The signal came before the hub had started.
        case beforeStart
        /// The started hub's quit was not done within the bound.
        case unfinished
    }

    /// How long a started hub's quit has before the exit.
    public static let bound: Duration = .seconds(10)

    private let quit = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    private let bound: Duration
    private let after: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void
    private let end: @Sendable (Ending) -> Void

    /// `end` exits the process; `after` runs a block once a duration has passed, off the queue
    /// the quit runs on.
    public init(bound: Duration = HubTerm.bound,
                after: @escaping @Sendable (Duration, @escaping @Sendable () -> Void) -> Void,
                end: @escaping @Sendable (Ending) -> Void) {
        self.bound = bound
        self.after = after
        self.end = end
    }

    /// The hub has started: a signal from here runs `quit`, which exits when it is done.
    public func started(quit: @escaping @Sendable () -> Void) {
        self.quit.withLock { $0 = quit }
    }

    /// SIGTERM arrived.
    public func signalled() {
        guard let quit = quit.withLock({ $0 }) else { return end(.beforeStart) }
        after(bound) { [end] in end(.unfinished) }
        quit()
    }
}
