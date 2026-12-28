import Foundation
import TopoAuth
import TopoUserland

/// The line a share's turn is put on: the harness, or a suite's own.
@MainActor
protocol ShareLine: AnyObject {
    var hasRead: Bool { get }
    func refresh() async -> Bool
    func willSend(_ text: String, nonce: String, whole: Bool) -> Bool
    func said(_ nonce: String) -> Bool
    func retry() async
}

extension Harness: ShareLine {}

/// What the person shared from another app's share sheet (`ShareStore`, written by the share
/// extension) or attached through the composer's `+` (`ComposerAttachments`), made into turns: each share is put on the harness's line under the nonce the
/// sheet, the intent or the composer's sheet minted, and nothing for a nonce already there, so a drain run twice (before a
/// removal, after a crash) is one turn. A harness that has not read the log reads it first, since
/// before it the harness cannot know what the log holds.
///
/// The extension cannot bring Topo forward, so a share waits in the app group until the app next
/// drains: when it comes to the front, when the harness first reads the log, when a
/// Shortcut's intent runs, and when the composer's sheet sends one. The turn's text is written here, never by the
/// extension: the person's note and then what was shared under a line that says it was shared,
/// each as it was kept, so nothing another app handed over reads as the person's own words. An image or a
/// file is put in the guest's home first (`HomeFile`), under `shared/<the share's nonce>/`,
/// and the turn names its path; a share whose file cannot be put there stays for the next drain.
@MainActor
final class ShareInbox {
    let line: any ShareLine
    let store: @MainActor () -> ShareStore?
    let home: @Sendable () -> URL
    /// Puts a share's file in the home (`place`); a suite hands one that lets a sign-out land
    /// while it does.
    let placing: @Sendable (Share, ShareStore, URL) async -> Placed?
    /// One drain runs at a time; one asked for meanwhile runs after it.
    private var draining = false
    private var asked = false

    /// A share's file in the home: its path in the guest, and whether this placement made it. One
    /// found already there is an earlier drain's.
    struct Placed: Equatable, Sendable {
        var path: String
        var made: Bool
    }

    /// The home's folder shared images and files are kept under.
    nonisolated static let folder = "shared"
    /// What a sheet that was killed left half made is taken away once it is this old.
    static let unfinished: TimeInterval = 60 * 60

    init(line: any ShareLine, store: @escaping @MainActor () -> ShareStore? = { ShareStore.shared() },
         home: @escaping @Sendable () -> URL = { GuestResident.homeDirectory },
         placing: @escaping @Sendable (Share, ShareStore, URL) async -> Placed? = { await ShareInbox.place($0, from: $1, under: $2) }) {
        self.line = line
        self.store = store
        self.home = home
        self.placing = placing
    }

    /// The login's phase or this phone's role moving: signed in, shares are taken, images and
    /// files where the guest lives; a login ending takes away what was shared and not yet sent.
    /// Only a login ending does: a launch that finds no token takes nothing away. A login beginning
    /// clears the folder before it opens it, so a share a sheet was still writing as the last
    /// login ended is not there for this one; a launch already signed in is no beginning (`SignIn` reads the keychain as it is made, so that
    /// launch's first phase is signed in).
    func follow(from was: SignIn.Phase, to phase: SignIn.Phase, guestIsHere: Bool) {
        if phase == .signedIn {
            if was != .signedIn { store()?.close() }
            try? store()?.open(files: guestIsHere)
        } else if was == .signedIn {
            store()?.close()
        }
    }

    /// Puts every share of this login on the line and sends it. The login is judged again after
    /// every wait: a sign-out shuts the door before it forgets the harness (`SignOut`), so a
    /// drain that waited across one puts nothing on the line after it, and takes back the file it
    /// put in the home, unless a turn in the log already names it. A share made under another login is removed unsent. Drains do not overlap: the
    /// scene coming forward and the log's first read both ask for one, and two at once would
    /// each hold the same share across a wait. The line is sent once the shares are on it and
    /// outside that turn-taking, since sending it waits on the reply: a share kept while one
    /// reply is being made is on the line at once, not after it.
    func drain() async {
        asked = true
        guard !draining else { return }
        draining = true
        var queued = false
        while asked {
            asked = false
            if await drainOnce() { queued = true }
        }
        draining = false
        if queued { await line.retry() }
    }

    /// Answers whether it put anything on the line.
    private func drainOnce() async -> Bool {
        guard let store = store(), let door = store.door() else { return false }
        store.clearUnfinished(olderThan: Self.unfinished)
        for share in store.shares() where share.login != door.login { store.remove(nonce: share.nonce) }
        guard !store.shares().isEmpty else { return false }
        if !line.hasRead {
            guard await line.refresh(), store.door() == door else { return false }
        }
        var queued = false
        for share in store.shares() where share.login == door.login {
            var path: String?
            if share.kind == .image || share.kind == .file {
                // Kept while the guest was here and not sent before it left: it waits for it.
                guard door.files else { continue }
                // A file found already there was placed by a drain that was killed. A turn names
                // it for good only if that turn is in the log: one still on the line goes with
                // the login.
                let named = line.said(share.nonce)
                let placed = await placing(share, store, home())
                // Judged whether or not the file was placed: a sign-out that took the file from
                // under the placing leaves none, and the shares behind this one are not its to send.
                guard store.door() == door else {
                    // The login ended: the file goes with the share. A phone that only stopped
                    // being the guest's keeps both for when it is again.
                    if store.door()?.login != door.login, !named { Self.unplace(share, under: home()) }
                    break
                }
                guard let placed else { continue }
                path = placed.path
            }
            guard let text = Self.text(share, path: path) else {
                // A task this build does not name has no words and never will.
                if share.kind == .task { store.remove(nonce: share.nonce) }
                continue
            }
            guard line.willSend(text, nonce: share.nonce, whole: true) else { continue }
            store.remove(nonce: share.nonce)
            queued = true
        }
        return queued
    }

    /// The bytes of an image a turn names, from the guest's home on this phone (`fileData`).
    nonisolated static func imageData(_ image: TurnImage, under home: URL = GuestResident.homeDirectory) -> Data? {
        fileData(nonce: image.nonce, name: image.name, under: home)
    }

    /// The bytes of a file a turn names, from the guest's home on this phone: `shared/<nonce>/<name>`
    /// opened through a descriptor beneath the home with no link followed anywhere along it, a
    /// regular file of at most `Share.fileLimit`; nil otherwise. What a turn names is read from
    /// the log, and the guest can make links in its home, so the path's words are not the judge.
    nonisolated static func fileData(nonce: String, name: String, under home: URL = GuestResident.homeDirectory) -> Data? {
        let base = open(home.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { return nil }
        defer { close(base) }
        // Non-blocking, so a pipe the guest made at the name answers at once rather than holding
        // the open until something writes it; the type is judged before anything is read.
        let file = openat(base, [folder, nonce, name].joined(separator: "/"), O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG, status.st_size <= Share.fileLimit,
              let data = try? handle.read(upToCount: Share.fileLimit + 1), data.count <= Share.fileLimit else { return nil }
        return data
    }

    /// Where a share's file is read and written into the home: both block, so neither runs on the
    /// cooperative pool.
    nonisolated static let placingQueue = DispatchQueue(label: "zone.hexagon.topo.share-inbox", qos: .userInitiated)

    /// Takes a share's file back out of the home.
    nonisolated static func unplace(_ share: Share, under home: URL) {
        guard let name = share.file else { return }
        HomeFile.remove(named: name, in: [folder, share.nonce.lowercased()], under: home)
    }

    /// The share's image or file in the guest's home, and its path there; nil when it could not
    /// be put there. A file already at the name is the one an earlier drain put there. `read` and
    /// `write` are the two that block, handed in by the suite to see where each runs.
    nonisolated static func place(
        _ share: Share, from store: ShareStore, under home: URL,
        read: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0, options: .mappedIfSafe) },
        write: @escaping @Sendable (Data, String, [String], URL) throws -> HomeFile.Outcome = {
            try HomeFile.create($0, named: $1, in: $2, under: $3)
        }
    ) async -> Placed? {
        guard let source = store.attachment(of: share), let name = share.file else { return nil }
        let folders = [folder, share.nonce.lowercased()]
        let made = await withCheckedContinuation { (answer: CheckedContinuation<Bool?, Never>) in
            placingQueue.async {
                guard let data = try? read(source), data.count <= Share.fileLimit else {
                    return answer.resume(returning: nil)
                }
                try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
                answer.resume(returning: (try? write(data, name, folders, home)).map { $0 == .created })
            }
        }
        return made.map { Placed(path: ([ClaudeLauncher.home] + folders + [name]).joined(separator: "/"), made: $0) }
    }

    /// The turn a share is: the person's note, then what was shared under a line saying so, each
    /// as it was kept, and put on the line whole (`Harness.willSend(_:nonce:whole:)`). A
    /// note of nothing but white space is no note. Nil for a share that holds nothing to say.
    nonisolated static func text(_ share: Share, path: String?) -> String? {
        let shared: String
        switch share.kind {
        case .text:
            guard let text = share.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            shared = "[Shared with Topo from another app: text]\n\(text)"
        case .link:
            guard let link = share.text?.trimmingCharacters(in: .whitespacesAndNewlines), !link.isEmpty else { return nil }
            shared = "[Shared with Topo from another app: a link]\n\(link)"
        case .prompt:
            guard let text = share.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            // No note goes ahead of the line that says a Shortcut sent it.
            return "[Sent to Topo by a Shortcut]\n\(text)"
        case .timer:
            guard let text = share.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let from = share.from else { return nil }
            // The mind's own words from the turn that set the timer, marked as that, so it reads
            // them back as its instruction for this press rather than as the person's.
            return "[A press of the \(from) button, on the lock screen or in Topo; these are the words Topo kept for it when it set the timer]\n\(text)"
        case .task:
            // The app's own words, so nothing marks them.
            return share.text.flatMap(QuickTask.init(rawValue:))?.words
        case .image, .file:
            guard let path else { return nil }
            let what = share.kind == .image ? "an image" : "a file"
            // Picked on this phone through the composer's `+`, or handed over by another app:
            // the line says which, and the mind reads what is at the path either way.
            let how = share.attached ? "Attached in Topo from this phone" : "Shared with Topo from another app"
            shared = "[\(how): \(what), kept at \(path) (\(share.bytes ?? 0) bytes)]"
        }
        let none = share.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return none ? shared : "\(share.note)\n\n\(shared)"
    }
}
