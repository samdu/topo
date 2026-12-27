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

    /// This Mac's iCloud Drive and the other apps' folders in it, `~/Library/Mobile Documents`.
    private let drive: URL

    public init(folder: URL, store: MemoryStore, device: DeviceID,
                drive: URL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Mobile Documents", directoryHint: .isDirectory)) {
        (self.folder, self.store, self.device, self.drive) = (folder, store, device, drive)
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
            try await self.follow()
            guard !self.linked else { return }
            _ = try await mirror.sync()
        }
        waiting = task
        try await task.value
    }

    /// Links the folder to the vault in iCloud Drive that the person's phone says it uses
    /// (`VaultPlace`), where that vault has reached this Mac, and moves the link when the phone's
    /// folder moves. A link that leads anywhere but iCloud Drive is the person's own and stands, and
    /// so does a folder that is really there, since what is in it may be on no other device. A
    /// place that cannot be read changes nothing.
    private func follow() async throws {
        guard let place = try? await store.place() else { return }
        let link = folder.path(percentEncoded: false).trimmingTrailingSlash
        let files = FileManager.default
        let leads = try? files.destinationOfSymbolicLink(atPath: link)
        let ours = leads.map { $0.hasPrefix(drive.path(percentEncoded: false).trimmingTrailingSlash + "/") } ?? false
        switch place {
        case .iCloudDrive(let path):
            let vault = path.reduce(drive) { $0.appending(path: $1, directoryHint: .isDirectory) }.path(percentEncoded: false).trimmingTrailingSlash
            var isFolder: ObjCBool = false
            guard leads != vault, files.fileExists(atPath: vault, isDirectory: &isFolder), isFolder.boolValue else { return }
            if ours { try files.removeItem(atPath: link) }
            guard ours || (leads == nil && !files.fileExists(atPath: link)) else { return }
            try files.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.createSymbolicLink(atPath: link, withDestinationPath: vault)
        case .phone where ours:
            try files.removeItem(atPath: link)
        case .phone:
            return
        }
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
