import CoreGraphics
import Darwin
import Foundation
import ImageIO
import os
import TopoCore
import UniformTypeIdentifiers

/// The pictures a reply of this hub's names (`![alt](path)`), sent beside it so the phone draws
/// them: the path is on this Mac, where no phone can read it.
///
/// Each image the reply names (`ReplyImageSources.files`) is read from beneath the mind's working
/// directory and nowhere else (`HomeImage.read`), shrunk to the size the chat draws, and held by
/// the reply's nonce, all before the reply is in the log (`take`). Once the reply has landed
/// (`landed`), and only when this Mac wrote it, each is saved create-only as an `Attachment`
/// record named `reply-image/<nonce>-<hash of the path>` (`ReplyImageSources.recordID`), by a task
/// held here, which a stop, a sleep or the switch going off cancels (`stop`). The records are
/// let go by `sweep`, past `retention`.
///
/// No path, name or byte reaches a mark or a log line: the marks count what was sent, refused
/// and failed.
public actor ReplyPictures {
    /// The most pictures one reply sends.
    public static let perReply = 8
    /// The most a picture may be, before or after the shrink: the chat's own read limit.
    public static let byteLimit = 8 * 1024 * 1024
    /// The longest side a picture is sent at: what the chat decodes to.
    public static let side = 2048
    /// The most pixels a file may say it has: more is a decode the hub will not make.
    public static let pixelLimit = 100_000_000
    /// How long the reads of one reply may take altogether, before the reply is appended.
    public static let readBound: Duration = .seconds(5)
    /// How long the saves of one reply may take, from its landing.
    public static let saveBound: Duration = .seconds(60)
    /// How long a reply's picture stands in iCloud.
    public static let retention: TimeInterval = 24 * 60 * 60

    private let root: URL
    /// Where pictures are saved, each request bounded by `requestBound`.
    private let database: any RecordDatabase
    /// Where the sweep lists and deletes.
    private let zone: any ZoneDatabase
    private let device: DeviceID
    private let now: @Sendable () -> Date

    /// A picture read and shrunk, under the path the reply wrote.
    struct Picture: Sendable {
        let path: String
        let data: Data
    }

    /// What each reply's reads found, by the reply's nonce, until it lands.
    private var held: [String: [Picture]] = [:]
    /// The saves under way, by the reply's nonce.
    private var saving: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// The stops so far: a read that ran across one holds nothing.
    private var stops = 0
    /// Whether a reply landing may begin a save: false from a stop of the mind's session
    /// (`close`) until a later session begins (`open`).
    private var isOpen = true
    /// The latest session a stop has closed: an earlier one opening late opens nothing.
    private var closedThrough = Int.min
    /// The latest session opened: a stop of an earlier one landing late closes nothing of it.
    private var openedAt = Int.min

    /// How long one save is given: a request with no bound would hold a picture's task for ever.
    public static let requestBound: TimeInterval = 30

    /// `root` is the mind's working directory, the one folder a picture is read from. Pictures
    /// are saved to `database` and swept from `zone`, which a hub gives as one store.
    public init(root: URL, database: any RecordDatabase, zone: any ZoneDatabase, device: DeviceID,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.database = database.answering(within: Self.requestBound)
        self.zone = zone
        self.device = device
        self.now = now
    }

    // MARK: - Before the append

    /// Reads and shrinks the pictures `reply` names and holds them under `nonce`, before the reply
    /// is appended: a file rewritten after the reply cannot reach its record unless the reply
    /// lands with nothing held. The reads run on a queue of their own (`reading`), never the
    /// cooperative pool, and `take` returns at `readBound` whatever they have come to: the
    /// pictures read by then are held, the rest are not sent, and the read under way is told to
    /// stop at its next picture.
    public func take(_ reply: String, nonce: String) async {
        guard isOpen, held[nonce] == nil else { return }
        let epoch = stops
        let pictures = await read(reply)
        // A stop while the reads ran drops what they found.
        guard epoch == stops, held[nonce] == nil else { return }
        held[nonce] = pictures
    }

    /// Where the reads and shrinks run: one at a time, off the cooperative pool.
    private static let reading = Confined((), label: "zone.hexagon.topo.reply-pictures")

    private func read(_ reply: String) async -> [Picture] {
        let paths = ReplyImageSources.files(in: reply)
        guard !paths.isEmpty else { return [] }
        let found = OSAllocatedUnfairLock<[Picture]>(initialState: [])
        let root = root
        _ = await Bounded.within(Self.readBound) {
            try? await Self.reading.run { _, cancellation in
                for path in paths {
                    try cancellation.check()
                    guard found.withLock({ $0.count }) < Self.perReply,
                          let data = HomeImage.read(path, under: root, limit: Self.byteLimit),
                          let sent = Self.shrunk(data) else { continue }
                    try cancellation.check()
                    found.withLock { $0.append(Picture(path: path, data: sent)) }
                }
            }
        }
        let pictures = found.withLock { $0 }
        Perf.mark("hub.reply.pictures.read taken=\(pictures.count) refused=\(paths.count - pictures.count)")
        return pictures
    }

    // MARK: - After the append

    /// The reply under `nonce` is in the log: its pictures are saved, when this Mac wrote it. A
    /// reply another device wrote under the nonce sends nothing, and drops what was held for it.
    /// A reply with nothing held (owed from before a relaunch, or dropped by a stop) is read in the
    /// save's task. Nothing is begun while closed (`close`).
    public func landed(_ reply: Turn, nonce: String) {
        let pictures = held.removeValue(forKey: nonce)
        guard isOpen, reply.ref.device == device, reply.role == .assistant, saving[nonce] == nil else { return }
        let database = database, device = device, at = now(), text = reply.text
        let id = UUID()
        let task = Task { [weak self] in
            let sending: [Picture]
            if let pictures { sending = pictures } else { sending = await self?.read(text) ?? [] }
            guard !sending.isEmpty else { await self?.finished(nonce, id); return }
            let deadline = ContinuousClock.now.advanced(by: Self.saveBound)
            var sent = 0, failed = 0
            for picture in sending {
                guard !Task.isCancelled, ContinuousClock.now < deadline else { failed += 1; continue }
                let record = Self.record(path: picture.path, data: picture.data, nonce: nonce, by: device, at: at)
                do {
                    _ = try await database.save([record])
                    sent += 1
                } catch RecordDatabaseError.serverRecordChanged {
                    // There already: an earlier save of the same picture.
                    sent += 1
                } catch {
                    failed += 1
                }
            }
            Perf.mark("hub.reply.pictures.saved sent=\(sent) failed=\(failed)")
            await self?.finished(nonce, id)
        }
        saving[nonce] = (id, task)
    }

    private func finished(_ nonce: String, _ id: UUID) {
        if saving[nonce]?.id == id { saving[nonce] = nil }
    }

    /// The record a picture travels in.
    static func record(path: String, data: Data, nonce: String, by device: DeviceID, at: Date) -> Record {
        Record(type: TurnAttachment.recordType, id: ReplyImageSources.recordID(nonce: nonce, path: path), fields: [
            "name": .string(path),
            "file": .assets([data]),
            "device": .string(device.rawValue),
            "at": .date(at),
        ])
    }

    /// Cancels every save under way and drops what is held: a stop, a sleep or the switch going
    /// off starts no save after it. It does not wait: a save already sent may still land, as a
    /// picture of a reply that is in the log.
    public func stop() {
        stops += 1
        held.removeAll()
        for entry in saving.values { entry.task.cancel() }
        saving.removeAll()
    }

    /// The mind's session numbered `generation` begins: replies landing save their pictures again,
    /// unless a stop has closed that session or a later one. What an earlier session held or was
    /// saving goes, as `stop` lets it go, whether or not its own stop has landed yet.
    public func open(_ generation: Int) {
        guard generation > closedThrough, generation > openedAt else { return }
        openedAt = generation
        stop()
        isOpen = true
    }

    /// The mind's sessions up to `generation` stop: every save is cancelled as `stop` cancels it,
    /// and no reply landing begins one, a reply landing while the stop waits for its session
    /// included, until a later session opens. A stop landing after a later session opened closes
    /// nothing of that session's.
    public func close(_ generation: Int) {
        closedThrough = max(closedThrough, generation)
        guard generation >= openedAt else { return }
        isOpen = false
        stop()
    }

    /// Whether saves are under way: for the suites.
    public var isSaving: Bool { !saving.isEmpty }

    // MARK: - Letting them go

    /// Deletes every reply picture past `retention`, whichever Mac saved it: a record named
    /// `reply-image/…` and nothing else (`sweep(prefix:retention:)`). Returns how many went.
    @discardableResult
    public func sweep() async -> Int {
        await sweep(prefix: ReplyImageSources.prefix, retention: Self.retention)
    }

    /// Deletes every `Attachment` whose name begins `prefix` and whose `at` is past `retention`,
    /// whichever device saved it, and nothing else: one delete for each, so one the store will not
    /// let go holds no other back. Lists the zone (`records(ofType:)`), which needs no index and
    /// carries no file. The reply pictures' (`reply-image/`, a day) and the previews a phone drew
    /// for a hub (`PreviewImages`, an hour) share it. Returns how many went.
    @discardableResult
    public func sweep(prefix: String, retention: TimeInterval) async -> Int {
        guard !prefix.isEmpty, let listed = try? await zone.records(ofType: TurnAttachment.recordType) else {
            Perf.mark("hub.reply.pictures.sweep unread")
            return 0
        }
        let cutoff = now().addingTimeInterval(-retention)
        let old = listed.filter { record in
            record.id.name.hasPrefix(prefix) && (record.date("at").map { $0 < cutoff } ?? false)
        }
        var gone = 0
        for record in old {
            do {
                try await zone.delete([record.id])
                gone += 1
            } catch {}
        }
        if !old.isEmpty { Perf.mark("hub.pictures.swept \(prefix) gone=\(gone) of=\(old.count)") }
        return gone
    }

    /// Sweeps now and then every `interval` until cancelled.
    public func keepSweeping(every interval: Duration = .seconds(60 * 60),
                             pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) async {
        while !Task.isCancelled {
            await sweep()
            await sweep(prefix: PreviewImages.prefix, retention: PreviewImages.retention)
            do { try await pause(interval) } catch { return }
        }
    }

    // MARK: - The shrink

    /// `data` as the chat draws it: the file as it is when ImageIO reads it and its long side is
    /// at most `side`; else its thumbnail at `side`, PNG when it has alpha and JPEG at 0.85
    /// otherwise. Nil for a file ImageIO does not read, one over `pixelLimit`, or a result over
    /// `byteLimit`. Never a full decode of a file larger than `side`.
    static func shrunk(_ data: Data) -> Data? {
        guard data.count <= byteLimit,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0, width.multipliedReportingOverflow(by: height).partialValue <= pixelLimit,
              !width.multipliedReportingOverflow(by: height).overflow else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        if max(width, height) <= side { return data }
        let alpha: Bool = switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: false
        default: true
        }
        let out = NSMutableData()
        let type = alpha ? UTType.png : UTType.jpeg
        guard let destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, alpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination), out.length <= byteLimit else { return nil }
        return out as Data
    }
}

/// A file read from beneath one folder and nowhere else: by descriptor from the folder, one
/// component at a time, with no link followed, the folder itself included.
public enum HomeImage {
    /// The bytes of the regular file `path` names beneath `root`, at most `limit` of them; nil for
    /// anything else. `path` is absolute and within `root`, or relative to it, judged by byte; a
    /// `.` component is passed over, and an empty or `..` component, a link anywhere on the way, a folder that is not one, or a file that is not
    /// a regular file (a FIFO, a device) is refused.
    public static func read(_ path: String, under root: URL, limit: Int) -> Data? {
        guard let parts = components(of: path, under: root), !parts.isEmpty else { return nil }
        var directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        for part in parts.dropLast() {
            let next = openat(directory, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            close(directory)
            directory = next
        }
        let file = openat(directory, parts[parts.count - 1], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= limit,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    /// The components of `path` beneath `root`, judged as written: no URL is made of it, so
    /// nothing resolves a link or a `..` on the way.
    static func components(of path: String, under root: URL) -> [String]? {
        // Judged by byte, not by Character: a "/" a combining or prepended mark joins into one
        // grapheme is still a separator to the kernel.
        var rest = Array(path.utf8)
        guard !rest.isEmpty, !rest.contains(0) else { return nil }
        if rest.first == UInt8(ascii: "/") {
            var base = Array(root.path.utf8)
            if base.last == UInt8(ascii: "/") { base.removeLast() }
            guard !base.isEmpty, rest.starts(with: base + [UInt8(ascii: "/")]) else { return nil }
            rest.removeFirst(base.count + 1)
        }
        var parts: [String] = []
        for part in rest.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false) {
            guard !part.isEmpty, !part.elementsEqual([UInt8(ascii: "."), UInt8(ascii: ".")]) else { return nil }
            if part.elementsEqual([UInt8(ascii: ".")]) { continue }
            parts.append(String(decoding: part, as: UTF8.self))
        }
        return parts
    }
}
