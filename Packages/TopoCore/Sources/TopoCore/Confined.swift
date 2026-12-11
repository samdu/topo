import Foundation
import os

/// Work whose calls block — a framework's fetches and saves, a file written and synced — reachable
/// only through this, whose closures run on a serial queue of its own and never on the
/// cooperative pool.
public final class Confined<Value>: @unchecked Sendable {
    public let queue: DispatchQueue
    private let value: Value

    public init(_ value: Value, label: String) {
        self.value = value
        queue = DispatchQueue(label: label)
    }

    /// `work` on the queue. A call cancelled before the queue reaches it never runs `work`;
    /// `work` calls `cancellation.check()` right before it changes anything, so a call cancelled
    /// while it waited changes nothing. A save already under way when the call is cancelled
    /// finishes.
    public func run<T: Sendable>(_ work: @escaping @Sendable (Value, Cancellation) throws -> T) async throws -> T {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(with: Result {
                        try cancellation.check()
                        return try work(self.value, cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// `body` on the queue, for the framework's calls that answer on a block of their own (a
    /// fetch, a permission prompt) rather than returning.
    public func async(_ body: @escaping @Sendable (Value) -> Void) {
        queue.async { body(self.value) }
    }
}

/// Whether the call a `Confined` closure runs for has been cancelled.
public final class Cancellation: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public func cancel() { cancelled.withLock { $0 = true } }

    /// Throws `CancellationError` once the call is cancelled.
    public func check() throws {
        if cancelled.withLock({ $0 }) { throw CancellationError() }
    }
}

public enum Bounded {
    /// What `work` answers if it answers within `bound`, and nil at the bound otherwise. Whichever
    /// loses is cancelled: a `work` still running at the bound is told it is no longer wanted, and
    /// one that does not stop then is not waited for, its answer going nowhere.
    public static func within<T: Sendable>(_ bound: Duration, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let answered = OSAllocatedUnfairLock(initialState: false)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let answer: @Sendable (T?) -> Void = { value in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
            }
            tasks.append(Task { answer(await work()) })
            tasks.append(Task {
                guard (try? await Task.sleep(for: bound)) != nil else { return }
                answer(nil)
            })
        }
    }
}
