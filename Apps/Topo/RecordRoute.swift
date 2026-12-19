@preconcurrency import CloudKit
import Foundation
import os
import TopoCore

/// Where this install's records live: CloudKit's private database, or, on a phone with no
/// iCloud account, a journal on the phone (`LocalRecordDatabase`).
///
/// The route is decided once per install and the journal's file is what records it: the route
/// is local exactly when the file exists. It is made at the install's first decision alone —
/// no role kept yet (`RoleSelector.hasDecided`) and no file — and only when CloudKit says this
/// phone has no iCloud account (`CKAccountStatus.noAccount`). An account that is there in any
/// state (`available`, `restricted`, `temporarilyUnavailable`) is CloudKit, as is any install
/// that has decided its role without a file: a phone that has been on iCloud and is signed out
/// of it later stays on iCloud, whose refusal says so, rather than starting a second log on the
/// phone. A status CloudKit cannot give (`couldNotDetermine`, a throw, or an ask that has not
/// answered within `accountPatience`) decides nothing: it is asked again, backing off, and every call waits for an answer rather than failing for want of
/// one, so the first reads' bound (`RoleSelector.firstReadBound`) runs out on it as on a store
/// that has not answered, and nothing is claimed or kept over a store nobody chose.
///
/// The route is never switched while the app runs.
actor RecordRoute {
    enum Store: Equatable, Sendable {
        case cloud, local
    }

    private let file: URL
    private let decided: @Sendable () -> Bool
    private let account: @Sendable () async throws -> CKAccountStatus
    private let pause: @Sendable (Int) async -> Void
    private let patience: TimeInterval
    private var resolving: Task<Resolved, any Error>?
    private var resolved: Resolved?

    /// The route decided: CloudKit, or the journal, opened.
    enum Resolved: Sendable {
        case cloud
        case local(LocalRecordDatabase)

        var store: Store {
            if case .local = self { return .local }
            return .cloud
        }
    }

    /// How long one ask of the account is given. One that has not answered by then decides
    /// nothing, as `couldNotDetermine` does, and its answer, when it comes, goes nowhere: the
    /// route is never left waiting on an ask that does not come back.
    static let accountPatience: TimeInterval = 10

    /// - Parameter pause: the wait before asking the account again, after that many asks that
    ///   decided nothing.
    /// - Parameter patience: how long one ask is given (`accountPatience`).
    init(file: URL, decided: @escaping @Sendable () -> Bool,
         account: @escaping @Sendable () async throws -> CKAccountStatus,
         pause: @escaping @Sendable (Int) async -> Void = { asked in
             try? await Task.sleep(for: .seconds(min(pow(2, Double(min(asked, 5))), 30)))
         },
         patience: TimeInterval = RecordRoute.accountPatience) {
        self.file = file
        self.decided = decided
        self.account = account
        self.pause = pause
        self.patience = patience
    }

    /// The route, once it is decided.
    func route() async throws -> Resolved {
        try await resolve()
    }

    func store() async throws -> Store {
        try await resolve().store
    }

    /// The route if it has been decided, without waiting for it.
    var decidedStore: Store? { resolved?.store }

    private func resolve() async throws -> Resolved {
        if let resolved { return resolved }
        let task = resolving ?? Task { [file, decided, account, pause, patience] in
            try await Self.decide(file: file, decided: decided, account: account, pause: pause, patience: patience)
        }
        resolving = task
        do {
            let answer = try await task.value
            // Every waiter on the one task gets the one answer; the first to wake keeps it.
            if let resolved { return resolved }
            resolved = answer
            return answer
        } catch {
            // A journal that would not open is asked again by the next call, never taken for
            // the cloud: its records are this phone's only copy. Only the failed task is let go,
            // so a waiter waking late never clears a newer one, and there is never more than one
            // decision, and so one journal, at a time.
            if resolving == task { resolving = nil }
            throw error
        }
    }

    private static func decide(file: URL, decided: @Sendable () -> Bool,
                               account: @escaping @Sendable () async throws -> CKAccountStatus,
                               pause: @Sendable (Int) async -> Void, patience: TimeInterval) async throws -> Resolved {
        if FileManager.default.fileExists(atPath: file.path) { return .local(try await open(file)) }
        if decided() { return .cloud }
        var asked = 0
        while true {
            switch await Self.ask(account, within: patience) {
            case .noAccount?:
                // Read again at the answer: a role kept while the account was being asked, or
                // one the defaults could not show until now (a launch before first unlock reads
                // them empty), is an install that has decided, and stays on CloudKit.
                if decided() { return .cloud }
                TopoLog(.cloud).notice("records: no iCloud account at the first decision; kept on this phone")
                return .local(try await open(file))
            case .available?, .restricted?, .temporarilyUnavailable?:
                return .cloud
            default:
                asked += 1
                TopoLog(.cloud).notice("records: the iCloud account could not be told (ask \(asked)); asking again")
                await pause(asked)
            }
        }
    }

    /// The account's status if an ask answers it within `seconds`, and nil for a throw or an ask
    /// that has not answered by then. The ask is not cancellable, so it is not waited for past the
    /// bound: its answer, when it comes, goes nowhere.
    private static func ask(_ account: @escaping @Sendable () async throws -> CKAccountStatus,
                            within seconds: TimeInterval) async -> CKAccountStatus? {
        let answered = OSAllocatedUnfairLock(initialState: false)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        return await withCheckedContinuation { (continuation: CheckedContinuation<CKAccountStatus?, Never>) in
            let answer: @Sendable (CKAccountStatus?) -> Void = { status in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: status) }
            }
            tasks.append(Task { answer(try? await account()) })
            tasks.append(Task {
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                TopoLog(.cloud).notice("records: the iCloud account did not answer within \(Int(seconds)) s")
                answer(nil)
            })
        }
    }

    /// Opens the journal on a queue of its own: the open reads the whole file and may cut or
    /// rewrite it, which is not work for the cooperative pool.
    private static func open(_ file: URL) async throws -> LocalRecordDatabase {
        do {
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try LocalRecordDatabase(file: file) })
                }
            }
        } catch {
            TopoLog(.cloud).error("records: the journal on this phone would not open: \(Self.said(error))")
            throw RecordDatabaseError.rejected(underlying: error)
        }
    }

    /// A journal failure for a log line, by its case and code: a `cloud` line carries no error's
    /// description, which can name a path.
    static func said(_ error: any Error) -> String {
        func code(_ error: any Error) -> String {
            let ns = error as NSError
            return "\(ns.domain) \(ns.code)"
        }
        switch error {
        case LocalRecordDatabase.Failure.damaged(let offset): return "damaged at byte \(offset)"
        case LocalRecordDatabase.Failure.unopenable(let underlying): return "unopenable (\(code(underlying)))"
        case LocalRecordDatabase.Failure.write(let underlying): return "write failed (\(code(underlying)))"
        default: return code(error)
        }
    }

    /// The journal of a phone with no iCloud account: in Application Support, which device
    /// backups keep, because on that phone it is the person's only copy.
    static var standardFile: URL {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                    appropriateFor: nil, create: true))
            ?? URL.applicationSupportDirectory
        return support.appending(path: "Records", directoryHint: .isDirectory).appending(path: "records.journal")
    }
}

/// The records as one `ZoneDatabase` whose every call waits for the route and goes to the store
/// it names, so the parts that take the database at launch, before the route is known, need no
/// change. Each keeps its own CloudKit database, as each part had before there was a route (one
/// holds the records it fetched to save over), and the journal is the route's one instance.
struct RoutedRecordDatabase: ZoneDatabase {
    let route: RecordRoute
    let cloud: any ZoneDatabase
    /// The bound a caller asked for (`answering(within:)`), taken as a deadline from the call's
    /// start: the wait for the route spends from it, and the store is asked to answer within what
    /// is left. That is the store's own bound from there, which for CloudKit is per request.
    var bound: TimeInterval?

    private func zone() async throws -> any ZoneDatabase {
        let resolved: RecordRoute.Resolved
        if let bound {
            resolved = try await Self.within(bound) { try await route.route() }
        } else {
            resolved = try await route.route()
        }
        switch resolved {
        case .cloud: return cloud
        case .local(let local): return local
        }
    }

    /// The store, asked to answer within what is left of the bound once the route is known.
    private func store() async throws -> any RecordDatabase {
        guard let bound else { return try await zone() }
        let deadline = ContinuousClock.now + .seconds(bound)
        let database = try await zone()
        let left = deadline - .now
        guard left > .zero else { throw RecordDatabaseError.unavailable(underlying: BoundSpent()) }
        return database.answering(within: Double(left.components.seconds) + Double(left.components.attoseconds) / 1e18)
    }

    func save(_ records: [Record]) async throws -> [Record] { try await store().save(records) }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { try await store().fetch(ids) }
    func query(_ query: RecordQuery) async throws -> [Record] { try await store().query(query) }
    func records(ofType type: String) async throws -> [Record] { try await store().records(ofType: type) }
    func delete(_ ids: [RecordID]) async throws { try await zone().delete(ids) }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges {
        try await zone().changes(ofType: type, since: token)
    }

    func answering(within seconds: TimeInterval) -> any RecordDatabase {
        RoutedRecordDatabase(route: route, cloud: cloud, bound: seconds)
    }

    /// The route within `seconds`, or `unavailable`, as a bounded request that ran out is. The
    /// wait for the route is not cancellable, so it is not waited for past the bound: its answer,
    /// when it comes, goes nowhere.
    private static func within(_ seconds: TimeInterval,
                               _ work: @escaping @Sendable () async throws -> RecordRoute.Resolved) async throws -> RecordRoute.Resolved {
        let answered = OSAllocatedUnfairLock(initialState: false)
        var tasks: [Task<Void, Never>] = []
        defer { tasks.forEach { $0.cancel() } }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RecordRoute.Resolved, any Error>) in
            let answer: @Sendable (Result<RecordRoute.Resolved, any Error>) -> Void = { result in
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
                guard (try? await Task.sleep(for: .seconds(seconds))) != nil else { return }
                answer(.failure(RecordDatabaseError.unavailable(underlying: RouteNotDecided())))
            })
        }
    }

    struct RouteNotDecided: Error {}
    /// The route was decided with none of the call's bound left for the store.
    struct BoundSpent: Error {}
}
