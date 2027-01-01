@preconcurrency import CloudKit
import Foundation
import TopoCore
#if DEBUG
import TopoCoreTesting
#endif

/// The record database the app's parts share — the harness's log and lease, the
/// person's other devices (`Arrival`), the memory, the widgets' slots — and how its zone is made. CloudKit's private
/// database, except in a debug build launched with `TOPO_DEBUG_STORE=memory`, which gets one
/// in-memory store for the life of the process, no zone to make and no push subscription to save:
/// nothing then waits on iCloud or the network, so a UI suite's first screen on a freshly booted
/// simulator is not as slow as CloudKit is (#434). Every part takes the same instance, so what
/// a launch reads of the person's other devices is what the harness reads. The hub's unsigned build does the
/// same with `TOPO_STORE=memory`. `TOPO_DEBUG_STORE=stalled` gets a store that never answers
/// (but runs out at a bound asked of it, as CloudKit does) and a zone that is never made:
/// CloudKit at its slowest, for seeing what the first screen does while iCloud keeps it waiting
/// (#436).
enum AppRecords {
    #if DEBUG
    static let storeVariable = "TOPO_DEBUG_STORE"
    private static let debugStore: (any ZoneDatabase)? = switch ProcessInfo.processInfo.environment[storeVariable] {
    case "memory": InMemoryRecordDatabase()
    case "stalled": StalledRecordDatabase()
    default: nil
    }
    private static var stalled: Bool { debugStore is StalledRecordDatabase }
    #endif

    /// Where the records live, CloudKit or this phone (`RecordRoute`), decided once per install.
    static let route = RecordRoute(file: routeFile, decided: { Arrival.hasDecided(.standard) },
                                   account: account)

    static func database() -> any ZoneDatabase {
        #if DEBUG
        if let debugStore { return debugStore }
        #endif
        return RoutedRecordDatabase(route: route, cloud: TopoCloudKit.database())
    }

    /// True when the records are CloudKit's, so that a push subscription to its zone means
    /// something: neither the journal of a phone with no iCloud account nor the in-memory store
    /// has anything to subscribe to, and a launch on either saves none. Waits for the route.
    static func isCloudKit() async -> Bool {
        #if DEBUG
        if debugStore != nil { return false }
        #endif
        return (try? await route.store()) == .cloud
    }

    /// Where the records live, in words, without waiting for a route not yet decided.
    static func recordsWhere() async -> String {
        #if DEBUG
        if debugStore != nil { return "a debug store (\(storeVariable))" }
        #endif
        switch await route.decidedStore {
        case .local?:
            // The class the file holds, read back, which a simulator does not keep.
            let kept = (try? FileManager.default.attributesOfItem(atPath: RecordRoute.standardFile.path))?[.protectionKey] as? FileProtectionType
            let protection = kept == .completeUntilFirstUserAuthentication ? "protected until first unlock"
                : "protection \(kept?.rawValue ?? "none")"
            return "on this phone (no iCloud account when Topo was first opened), \(protection)"
        case .cloud?: return "iCloud"
        case nil: return "not decided yet"
        }
    }

    static let ensureZone: @Sendable () async throws -> Void = {
        #if DEBUG
        if stalled { try await StalledRecordDatabase.never() }
        if debugStore != nil { return }
        #endif
        // The journal has no zone to make.
        guard try await route.store() == .cloud else { return }
        try await TopoCloudKit.ensureZone()
    }

    private static var routeFile: URL { RecordRoute.standardFile }

    private static let account: @Sendable () async throws -> CKAccountStatus = {
        try await CKContainer(identifier: TopoCloudKit.containerIdentifier).accountStatus()
    }
}

#if DEBUG
/// A record store whose every call waits until it is cancelled, and is never answered. Asked
/// bounded (`answering(within:)`), its saves and fetches by ID run out at the bound and throw
/// `unavailable`, as CloudKit's do with the bound as their request's timeout; the rest wait on.
struct StalledRecordDatabase: ZoneDatabase {
    static func never() async throws -> Never {
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
    func save(_ records: [Record]) async throws -> [Record] { try await Self.never() }
    func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { try await Self.never() }
    func query(_ query: RecordQuery) async throws -> [Record] { try await Self.never() }
    func records(ofType type: String) async throws -> [Record] { try await Self.never() }
    func delete(_ ids: [RecordID]) async throws { try await Self.never() }
    func delete(_ ids: [RecordID], within seconds: TimeInterval) async throws { try await Bounded(seconds: seconds).ranOut() }
    func changes(ofType type: String, since token: Data?) async throws -> RecordChanges { try await Self.never() }
    func answering(within seconds: TimeInterval) -> any RecordDatabase { Bounded(seconds: seconds) }

    struct RanOut: Error {}

    private struct Bounded: RecordDatabase {
        let seconds: TimeInterval
        func ranOut() async throws -> Never {
            try await Task.sleep(for: .seconds(seconds))
            throw RecordDatabaseError.unavailable(underlying: RanOut())
        }
        func save(_ records: [Record]) async throws -> [Record] { try await ranOut() }
        func fetch(_ ids: [RecordID]) async throws -> [RecordID: Record] { try await ranOut() }
        func query(_ query: RecordQuery) async throws -> [Record] { try await StalledRecordDatabase.never() }
        func records(ofType type: String) async throws -> [Record] { try await StalledRecordDatabase.never() }
        func answering(within seconds: TimeInterval) -> any RecordDatabase { Bounded(seconds: seconds) }
    }
}
#endif
