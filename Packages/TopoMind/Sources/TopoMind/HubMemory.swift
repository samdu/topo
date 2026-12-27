import Foundation
import TopoCore

/// The hub's copy of the person's memory: the vault mirrored into the mind's working directory, as
/// the phone mirrors it into its own (`Apps/Client/Memory.swift`). One thing at a time touches the
/// folder, a sync or a read, since the mirror's reads are made between its syncs.
public actor HubMemory {
    /// The folder's name in the mind's working directory. A released hub and a development-signed
    /// one share that directory and not their records, and a mirror takes a note its store does not
    /// hold for one deleted, so neither may sync the other's folder.
    public static func folder(production: Bool) -> String { production ? "memory" : "memory-development" }

    private let folder: URL
    private let store: MemoryStore
    private let device: DeviceID
    private let mirror: VaultMirror
    private var last: Task<Void, Never>?
    /// A sync that is waiting its turn, which answers whoever asks before it begins.
    private var waiting: Task<Void, any Error>?

    public init(folder: URL, store: MemoryStore, device: DeviceID) {
        (self.folder, self.store, self.device) = (folder, store, device)
        mirror = VaultMirror(directory: folder, store: store, device: device)
    }

    /// Whether the person has put a link where the folder goes: to a vault of their own, in iCloud
    /// Drive say, which their phone mirrors. It is read and written there and never synced from
    /// here, since a second mirror would keep its baseline over the first one's. Looked at each
    /// time, since the person can put one there, or take it away, while the hub runs.
    public nonisolated var linked: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: folder.path(percentEncoded: false).trimmingTrailingSlash)) != nil
    }

    /// Brings the folder and the records into step, by a pass that began no earlier than this call.
    public func sync() async throws {
        if let waiting { return try await waiting.value }
        let task = inTurn { [mirror] in
            await self.begun()
            guard !self.linked else { return }
            _ = try await mirror.sync()
        }
        waiting = task
        try await task.value
    }

    /// The Things the memory holds, once a sync has run.
    public func things() async throws -> [Thing] {
        try await sync()
        guard let things = VaultPath(Thing.folder) else { return [] }
        let read = try await inTurn { [mirror] in
            // The mirror follows no link, so what one leads to is read by a mirror of its own, which
            // is never synced.
            let source = self.linked
                ? VaultMirror(directory: self.folder.resolvingSymlinksInPath(), store: self.store, device: self.device) : mirror
            return try await source.texts(under: things)
        }.value
        return Thing.read(read.files, unreadable: read.unreadable)
    }

    private func begun() { waiting = nil }

    private func inTurn<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) -> Task<T, any Error> {
        let before = last
        let task = Task {
            await before?.value
            return try await body()
        }
        last = Task { _ = try? await task.value }
        return task
    }
}

private extension String {
    /// A path ending in a slash names what a link points at, not the link.
    var trimmingTrailingSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}
