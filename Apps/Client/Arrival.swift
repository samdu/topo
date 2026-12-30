import Foundation
import Observation
import os
import TopoCore

/// Whether the person has Topo on another device, which is what an iPhone or iPad that is not
/// signed in to Claude shows: with another, the chat, whose turns that device answers; with none,
/// the sign-in, since nothing could answer here. A device that is signed in shows the chat and
/// waits for none of this.
///
/// Read from the private CloudKit records: a lease another device held, or another Mac on record
/// (`Device`), or a phone or pad on record as signed in to Claude, in the last 30 days. A device
/// on record as not signed in could answer nothing, so it does not count, lease or not. It claims nothing and writes nothing. What was found is kept, so a
/// later launch draws at once, and is read again at each launch and each end of a login.
@MainActor
@Observable
final class Arrival {
    /// Nil until the records have been read once.
    private(set) var others: Bool?
    /// Why the last attempt to read did not, in words for the screen.
    private(set) var trouble: String?
    /// The person asked to sign in to Claude here, over the chat.
    var signingIn = false

    private let database: any RecordDatabase
    private let device: DeviceID
    private let defaults: UserDefaults
    private let deadline: @Sendable (TimeInterval) async throws -> Void
    /// Attempts that ran out of time, which lengthen the next one's bound.
    private var ranOut = 0
    nonisolated private static let othersKey = "topo.others"
    /// Set by the first read, and by every earlier build under the role it kept here.
    nonisolated private static let decidedKey = "topo.role"

    /// True once this install has read the records, which is what tells their route
    /// (`RecordRoute`) that the first decision has been made.
    nonisolated static func hasDecided(_ defaults: UserDefaults) -> Bool {
        defaults.string(forKey: decidedKey) != nil
    }

    init(database: any RecordDatabase, device: DeviceID = DeviceIdentity.current, defaults: UserDefaults = .standard,
         deadline: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.database = database
        self.device = device
        self.defaults = defaults
        self.deadline = deadline
        others = defaults.object(forKey: Self.othersKey) as? Bool
    }

    /// Reads the records, within `readBound(after:)`. True when they answered. A read that failed
    /// or ran out changes nothing, and `trouble` says why where nothing is known yet.
    @discardableResult
    func look() async -> Bool {
        let bound = Self.readBound(after: ranOut)
        do {
            let found = try await Self.within(bound, deadline: deadline) { [database, device] in
                try await Self.read(database, besides: device)
            }
            ranOut = 0
            trouble = nil
            others = found
            defaults.set(found, forKey: Self.othersKey)
            if !Self.hasDecided(defaults) { defaults.set("decided", forKey: Self.decidedKey) }
            return true
        } catch is RanOut {
            ranOut += 1
            trouble = "iCloud hasn't answered in \(Int(bound)) seconds. Topo will keep asking."
        } catch {
            trouble = TranscriptStore.message(for: error)
        }
        return false
    }

    /// How lately another device was here to count: one put away for good answers nothing.
    private static let recent: TimeInterval = 30 * 24 * 3600

    private static func read(_ database: any RecordDatabase, besides device: DeviceID) async throws -> Bool {
        do {
            let since = Date(timeIntervalSinceNow: -recent)
            let known = try await DeviceDirectory(database: database).all()
            if let lease = try await database.fetch(Lease.recordID).flatMap(Lease.init(record:)),
               lease.holder != device, lease.expiresAt > since,
               known.first(where: { $0.id == lease.holder })?.signedIn != false { return true }
            return known.contains {
                $0.id != device && $0.seenAt > since
                    && ($0.kind == .mac || [.phone, .pad].contains($0.kind) && $0.signedIn == true)
            }
        } catch where TopoCloudKit.meansNoLogYet(error) {
            // Nothing has been written on this Apple ID yet: no zone, so no other device.
            return false
        }
    }

    /// How long a read is given, after `ranOut` attempts that ran out: 5 s, doubling to 60 s. The
    /// first screen says why it is waiting within seconds, and a store that answers slowly but
    /// surely is still read, by an attempt given longer than it takes.
    static func readBound(after ranOut: Int) -> TimeInterval {
        min(5 * pow(2, Double(min(ranOut, 4))), 60)
    }

    /// The records did not answer within their bound.
    struct RanOut: Error {}

    /// What `work` answers if it answers before `deadline(bound)` returns, and `RanOut` otherwise.
    /// A `work` that does not stop when it is cancelled is not waited for: its answer, when it
    /// comes, goes nowhere.
    private static func within<T: Sendable>(_ bound: TimeInterval, deadline: @escaping @Sendable (TimeInterval) async throws -> Void,
                                            _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let answered = OSAllocatedUnfairLock(initialState: false)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            let answer: @Sendable (Result<T, Error>) -> Void = { result in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(with: result) }
            }
            tasks.append(Task {
                do { answer(.success(try await work())) } catch { answer(.failure(error)) }
            })
            tasks.append(Task {
                guard (try? await deadline(bound)) != nil else { return }
                answer(.failure(RanOut()))
            })
        }
    }
}
