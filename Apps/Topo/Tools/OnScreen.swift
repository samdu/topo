import Foundation
import os
import TopoTools
import UIKit

/// A permission whose prompt says more than a yes or a no: AlarmKit's and Apple Music's.
protocol ThrowingPrompt: Authorizer {
    /// Raises the prompt and answers the standing the system's request returned, which can be
    /// ahead of what `access()` reads. Throws what the request throws.
    func prompt() async throws -> Access
}

/// A permission asked only with Topo off the background, where the system's prompt can go up
/// (`topo timer`'s and `topo music`'s). Where Topo is in the background as the prompt would go up,
/// nothing is asked: the answer is yes if another call's prompt was granted since the broker read
/// the standing, and otherwise no, which the tool says as its own off-screen answer, because the
/// standing is still undetermined. A call that finds a prompt already up waits on it in
/// `PermissionBroker` and never reaches `request`.
///
/// Each prompt records what it came to (`Asked`), from what the request returned rather than what
/// the standing reads after, so the tool says the cause: a request that threw by its error, a
/// refusal as the refusal it is however the standing lags, and a request that returned the
/// standing undetermined as a prompt that kept no answer.
struct OnScreen: Authorizer {
    let asking: any Authorizer
    let state: @MainActor () -> UIApplication.State
    let asked: Asked
    var name: String { asking.name }
    func access() async -> Access { await asking.access() }
    func request() async -> Bool {
        guard await state() != .background else {
            if await asking.access() == .granted { return true }
            asked.record(.declined)
            return false
        }
        guard let throwing = asking as? any ThrowingPrompt else {
            let granted = await asking.request()
            asked.record(granted ? .granted : .refused)
            return granted
        }
        do {
            switch try await throwing.prompt() {
            case .granted:
                asked.record(.granted)
                return true
            case .denied, .restricted:
                asked.record(.refused)
                return false
            case .undetermined:
                asked.record(.unanswered)
                return false
            }
        } catch {
            asked.record(.failed(error.localizedDescription))
            return false
        }
    }

    /// What a prompt came to.
    enum Outcome: Sendable, Equatable {
        /// Not raised: Topo was in the background.
        case declined
        /// Raised, and the request threw this.
        case failed(String)
        /// Raised, and the request returned granted.
        case granted
        /// Raised, and the request returned a refusal: the person's no, said as one (status 5).
        case refused
        /// Raised, and the request returned the standing still undetermined.
        case unanswered
    }

    /// The last prompt's outcome, written before its answer reaches the broker, so a call that
    /// joined that prompt reads it after.
    final class Asked: Sendable {
        private let value = OSAllocatedUnfairLock<Outcome?>(initialState: nil)
        var last: Outcome? { value.withLock { $0 } }
        func record(_ outcome: Outcome) { value.withLock { $0 = outcome } }
    }
}
