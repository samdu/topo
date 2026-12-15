import Foundation
import TopoCore
import WidgetKit

/// Every reload of the widgets' timelines and the controls' values goes through here, so a burst of writes — the mind
/// setting a slot, then its image, then another slot — is one reload and not a storm WidgetKit
/// budgets against the app. It coalesces requests, at most one reload per window, and the first
/// request starts the window: the reload happens `window` after the first ask, for every ask
/// made in between, and a later ask does not push it back, which bounds how long a widget waits
/// while the mind is still writing.
@MainActor
final class SurfaceReloader {
    static let window: Duration = .seconds(2)
    static let shared = SurfaceReloader()

    /// Runs `body` once `delay` has passed. The app's is a task's sleep; a suite's is a clock it
    /// moves.
    typealias Schedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> Void

    private let reloadKind: @MainActor (String) -> Void
    private let reloadEverything: @MainActor () -> Void
    private let reloadControlKind: @MainActor (String) -> Void
    private let reloadEveryControl: @MainActor () -> Void
    private let schedule: Schedule
    /// The kinds a reload is already scheduled for, a control's under its control kind.
    private var scheduled: Set<String> = []
    init(reloadKind: @escaping @MainActor (String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) },
         reloadEverything: @escaping @MainActor () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
         reloadControlKind: @escaping @MainActor (String) -> Void = { ControlCenter.shared.reloadControls(ofKind: $0) },
         reloadEveryControl: @escaping @MainActor () -> Void = { ControlCenter.shared.reloadAllControls() },
         schedule: @escaping Schedule = { delay, body in
             Task { @MainActor in
                 try? await Task.sleep(for: delay)
                 body()
             }
         }) {
        self.reloadKind = reloadKind
        self.reloadEverything = reloadEverything
        self.reloadControlKind = reloadControlKind
        self.reloadEveryControl = reloadEveryControl
        self.schedule = schedule
    }

    /// Asks for the timelines of `kind` to be read again.
    func reload(kind: String = SurfaceStore.kind) {
        guard scheduled.insert(kind).inserted else { return }
        schedule(Self.window) { [self] in
            scheduled.remove(kind)
            reloadKind(kind)
        }
    }

    /// Asks for the placed controls of `kind` (`ControlSlot.Kind.controlKind`) to read their value
    /// again, coalesced as a widget kind's timelines are.
    func reloadControls(kind: String) {
        let key = "control:" + kind
        guard scheduled.insert(key).inserted else { return }
        schedule(Self.window) { [self] in
            scheduled.remove(key)
            reloadControlKind(kind)
        }
    }

    /// Every timeline and every control, now: a sign-out, which has to take the conversation off a lock screen at
    /// once rather than two seconds later.
    func reloadAll() {
        reloadEverything()
        reloadEveryControl()
    }

    /// A login's end: every surface gone from the app group, and every timeline and control read
    /// again now, so each placed widget and control draws the signed-out state. Said in the
    /// `cloud` log with the way the login ended, since nothing else says the copy was emptied.
    func forget(_ store: SurfaceStore?, because ending: LoginEnding) {
        let count = store?.slots().count ?? 0
        let removed: Bool
        do {
            try store?.removeEverything()
            removed = true
        } catch {
            removed = false
            TopoLog(.cloud).notice("surfaces: every slot of this copy (\(count)) not removed at \(ending.rawValue) (\(CloudLog.code(error)))")
        }
        if removed { TopoLog(.cloud).notice("surfaces: every slot of this copy (\(count)) removed: \(ending.rawValue)") }
        reloadAll()
    }

    /// How a login ended, as the line that empties the copy says it.
    enum LoginEnding: String {
        case signOut = "the person signed out"
        case takeover = "another device took over"
        case viewerArrival = "this device came up a viewer"
        case loginGone = "the login was found gone"
    }
}
