import Foundation
import TopoCore

/// The pictures a Mac's reply names, which its hub sent beside it as records of their own
/// (`ReplyImageSources.recordID`, `docs/hub.md`, *A reply's pictures*): the path is on the Mac,
/// so the phone fetches the record rather than asking its guest.
///
/// Which reader a reply's image goes to is chosen by the reply's writer (`writer(of:)`): this
/// device's own reply reads its guest, a Mac's (its `Device` record says `mac`) fetches the
/// record, and any other device's reads nothing. A writer whose record could not be read is
/// asked again, and is taken for neither a Mac nor this device meanwhile.
///
/// A record is taken only when its `name` is the path the reply wrote and it holds one file of
/// at most `limit` bytes. Only what was taken is kept, by record ID and never by path, so two
/// replies naming one path each draw their own, and a picture asked for before it landed is
/// found when it has. What is kept goes at each end of a login (`forget`, registered on
/// `LoginLife.onEnd`), and a fetch that lands after one keeps nothing (`LoginLife.Epoch`).
@MainActor
final class HubReplyImages {
    /// The most bytes a picture may be: the chat's read limit, which is the hub's too.
    nonisolated static let limit = 8 * 1024 * 1024
    /// The most bytes and pictures kept at once, as the guest's image store keeps.
    nonisolated static let keptBytes = 32 * 1024 * 1024
    nonisolated static let keptCount = 256
    /// How long one fetch of a record is given, as long as the guest's read.
    nonisolated static let patience: TimeInterval = 25
    /// How long a reply's picture stands in iCloud before its hub lets it go.
    nonisolated static let retention: TimeInterval = 24 * 60 * 60
    /// How long a picture not yet there is asked for again, from when this device first drew
    /// its reply, by this device's own clock.
    nonisolated static let window: TimeInterval = 2 * 60
    /// How often it is asked for again within the window.
    nonisolated static let every: Duration = .seconds(5)

    /// Who wrote a reply, as far as the image is concerned.
    enum Writer: Equatable, Sendable {
        /// This device: its guest has the path.
        case me
        /// A Mac: the path is the hub's, and the picture comes as a record.
        case mac
        /// Another phone, a pad, a device with no record: nothing here has the path.
        case other
        /// The writer's record could not be read: asked again.
        case unknown
    }

    /// What a fetch of a picture found.
    enum Fetched: Equatable, Sendable {
        case picture(Data)
        /// No record, one that does not hold the picture, or iCloud did not answer.
        case none
    }

    private let database: () -> (any RecordDatabase)?
    private let me: () -> DeviceID?
    private let now: () -> Date
    private let login: LoginLife

    /// Each writer's kind, once its record has been read: a device's kind does not change.
    private var kinds: [DeviceID: Bool] = [:]
    /// The pictures taken, by record ID, within the guest's store's bounds and let go under
    /// memory pressure (`NSCache`): one let go is fetched again when its row is drawn again.
    private let pictures: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = HubReplyImages.keptBytes
        cache.countLimit = HubReplyImages.keptCount
        return cache
    }()
    /// When this device first asked for each picture.
    private var firstAsked: [RecordID: Date] = [:]

    init(database: @escaping () -> (any RecordDatabase)?, me: @escaping () -> DeviceID?,
         now: @escaping () -> Date = { Date() }, login: LoginLife = .shared) {
        self.database = database
        self.me = me
        self.now = now
        self.login = login
        login.onEnd { [weak self] in self?.forget() }
    }

    /// Who wrote the reply `ref` names as far as is known with no waiting, or nil for a writer
    /// whose record has not been read.
    func known(_ ref: TurnRef) -> Writer? {
        if ref.device == me() { return .me }
        return kinds[ref.device].map { $0 ? .mac : .other }
    }

    /// Who wrote the reply `ref` names.
    func writer(of ref: TurnRef, within: TimeInterval = HubReplyImages.patience) async -> Writer {
        if ref.device == me() { return .me }
        if let known = kinds[ref.device] { return known ? .mac : .other }
        guard let database = database() else { return .unknown }
        let epoch = login.epoch
        do {
            let found = try await DeviceDirectory(database: database.answering(within: min(within, Self.patience))).device(ref.device)
            guard epoch.isCurrent else { return .unknown }
            let mac = found?.kind == .mac
            kinds[ref.device] = mac
            return mac ? .mac : .other
        } catch {
            return .unknown
        }
    }

    /// The picture already taken for `path` in the reply under `nonce`, with no waiting.
    func kept(nonce: String, path: String) -> Data? {
        let id = ReplyImageSources.recordID(nonce: nonce, path: path)
        return pictures.object(forKey: id.name as NSString) as Data?
    }

    /// The bounds the kept pictures are held within, as set: for the suites.
    var keptBounds: (bytes: Int, count: Int) { (pictures.totalCostLimit, pictures.countLimit) }

    /// The picture for `path` in the reply under `nonce`, fetched by its record's ID and given
    /// `within` at most.
    func fetch(nonce: String, path: String, within: TimeInterval = HubReplyImages.patience) async -> Fetched {
        let id = ReplyImageSources.recordID(nonce: nonce, path: path)
        if let held = pictures.object(forKey: id.name as NSString) { return .picture(held as Data) }
        let epoch = login.epoch
        guard let database = database(),
              let record = try? await database.answering(within: min(within, Self.patience)).fetch(id),
              epoch.isCurrent,
              let data = Self.picture(in: record, path: path) else { return .none }
        pictures.setObject(data as NSData, forKey: id.name as NSString, cost: data.count)
        return .picture(data)
    }

    /// The file `record` carries for `path`: its `name` the path, one file, within `limit`.
    nonisolated static func picture(in record: Record, path: String) -> Data? {
        guard record.type == TurnAttachment.recordType, record.string("name") == path,
              let files = record.assets("file"), files.count == 1, let data = files.first,
              data.count <= limit else { return nil }
        return data
    }

    /// This device asks for the picture: its window starts now, before anything is awaited for
    /// it, unless an earlier asking started it.
    func beginAsking(nonce: String, path: String) {
        let id = ReplyImageSources.recordID(nonce: nonce, path: path)
        if firstAsked[id] == nil { firstAsked[id] = now() }
    }

    /// How long a request for the picture made now is given, read off the clock once: for an
    /// asking begun inside the window (`inside`), what is left of it, a second at the least, or
    /// nil once it has ended, when nothing more is asked; for an appearance begun past it, the
    /// whole `patience`, for its one asking.
    func bound(nonce: String, path: String, inside: Bool) -> TimeInterval? {
        guard inside else { return Self.patience }
        let left = windowLeft(nonce: nonce, path: path)
        return left > 0 ? min(max(left, 1), Self.patience) : nil
    }

    /// How long a row waits before it asks again: `every`, cut to what is left of the window, so
    /// a row whose window ends wakes then and draws so.
    func pauseBeforeAsking(nonce: String, path: String) -> Duration {
        let left = windowLeft(nonce: nonce, path: path)
        return left >= Double(Self.every.components.seconds) ? Self.every : .milliseconds(Int(max(left, 0) * 1000))
    }

    private func windowLeft(nonce: String, path: String) -> TimeInterval {
        guard let first = firstAsked[ReplyImageSources.recordID(nonce: nonce, path: path)] else { return Self.window }
        return Self.window - now().timeIntervalSince(first)
    }

    /// Whether a picture not there yet is asked for still, read without marking a first asking:
    /// what a row draws before its first fetch answers, and what a fetch that found nothing says.
    func stillAsking(nonce: String, path: String) -> Bool {
        guard let first = firstAsked[ReplyImageSources.recordID(nonce: nonce, path: path)] else { return true }
        return now().timeIntervalSince(first) < Self.window
    }

    /// Whether a reply made at `at` is past the time its pictures stand.
    func pastRetention(_ at: Date) -> Bool { now().timeIntervalSince(at) > Self.retention }

    /// A login has ended: nothing taken under it is kept, as fetched or as decoded to draw.
    func forget() {
        kinds = [:]
        pictures.removeAllObjects()
        firstAsked = [:]
        ReplyImage.forgetDecoded()
    }
}
