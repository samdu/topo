import Foundation
import Observation

/// The hub's own keychain items, read off the main actor while the menu says what the read waits
/// on. An item in the login keychain written by a hub signed by another identity (a Mac that ran a
/// development-signed hub before this one) is read only once the person allows it at the Mac's
/// screen: `SecItemCopyMatching` waits on that prompt with no bound and no cancel, so a read on the
/// main actor is a hub with no menu, hung for as long as nobody is there. The read runs on a queue
/// of its own, so the call blocked on the prompt holds that queue's thread and no other; the menu
/// reads `line` meanwhile. One read at a time: every caller while it stands awaits that read, and a
/// read that throws is asked again by the next caller, never in its place.
@MainActor
@Observable
public final class KeychainWait<Value: Sendable> {
    public enum State: Equatable, Sendable {
        /// Not yet asked.
        case idle
        /// Asked, and not answered: the keychain may be waiting on the person at the screen.
        case reading
        case read
        /// The read threw; its error, as the menu says it.
        case failed(String)
    }

    public private(set) var state: State = .idle
    @ObservationIgnored private var pending: Task<Value, any Error>?
    @ObservationIgnored private let reader: @Sendable () throws -> Value
    @ObservationIgnored private let queue = DispatchQueue(label: "zone.hexagon.topo.hub.keychain")

    public init(read: @escaping @Sendable () throws -> Value) {
        reader = read
    }

    /// Starts the read, unless one stands or has answered, and returns at once.
    public func begin() { _ = reading() }

    /// The read's value: the standing read's, or a new read's after one threw.
    public func value() async throws -> Value {
        try await reading().value
    }

    /// The menu's words for the read: nil before it is asked and once it has answered.
    public var line: String? {
        switch state {
        case .idle, .read: nil
        case .reading: "Waiting on the keychain. Allow Topo Hub at this Mac's screen."
        case .failed(let why): "This Mac's keychain could not be read: \(why)"
        }
    }

    private func reading() -> Task<Value, any Error> {
        if let pending { return pending }
        state = .reading
        let reader = reader
        let queue = queue
        let task = Task { [weak self] () async throws -> Value in
            do {
                let value = try await withCheckedThrowingContinuation { (answer: CheckedContinuation<Value, any Error>) in
                    queue.async { @Sendable in answer.resume(with: Result { try reader() }) }
                }
                self?.state = .read
                return value
            } catch {
                self?.state = .failed(String(describing: error))
                self?.pending = nil
                throw error
            }
        }
        pending = task
        return task
    }
}
