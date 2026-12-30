import Foundation
import Observation
import TopoCore

/// A Thing: something Topo made for the person that stays open beside the chat (`docs/things.md`).
/// It is a folder in the memory, `things/<slug>/`, so it goes wherever the memory syncs: a page of
/// its own that works with no network, or the address of a live one.
struct Thing: Identifiable, Equatable, Sendable {
    static let folder = "things"
    static let page = "index.html"
    static let about = "thing.json"
    static let data = "data.json"
    /// The most a page may keep in its `data.json`: a file of the memory is one field of one record.
    static let dataBytes = 256 * 1024

    var slug: String
    var title: String
    /// An SF Symbol's name.
    var symbol: String
    /// The live page it shows, for one that is not a page of its own.
    var address: URL?
    /// The folder's own files, by name.
    var files: [String: String]
    /// Why it cannot be shown, said on the shelf and by `topo thing`.
    var trouble: String?

    var id: String { slug }

    /// What it is drawn from, without what it has saved: a page is loaded again when this changes.
    var source: [String: String] { files.filter { $0.key != Self.data } }

    /// A slug is the page's host, so it is lowercase letters, digits and inner hyphens.
    static func isSlug(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?/) != nil
    }

    /// The Things among the vault's files under `things/`, by title. `unreadable` is what is there
    /// and cannot be read, which is not the same as a file the Thing has not got.
    static func read(_ texts: [VaultPath: String], unreadable: Set<VaultPath> = []) -> [Thing] {
        var folders: [String: [String: String]] = [:]
        for (path, text) in texts where path.components.count == 3 && path.components[0] == folder {
            folders[path.components[1], default: [:]][path.components[2]] = text
        }
        var away: Set<String> = []
        for path in unreadable where path.components.count == 3 && path.components[0] == folder && texts[path] == nil
            && [page, about, data].contains(path.components[2]) {
            folders[path.components[1], default: [:]][path.components[2]] = nil
            away.insert(path.components[1])
        }
        return folders.map { slug, files in
            var thing = make(slug, files)
            if away.contains(slug), isSlug(slug) { thing.trouble = "some of its files are not on this device yet" }
            return thing
        }
            .sorted { ($0.title.lowercased(), $0.slug) < ($1.title.lowercased(), $1.slug) }
    }

    private static func make(_ slug: String, _ files: [String: String]) -> Thing {
        var thing = Thing(slug: slug, title: slug, symbol: "square.dashed", files: files)
        guard isSlug(slug) else {
            thing.trouble = "its folder's name must be lowercase letters, digits and hyphens, at most 40"
            return thing
        }
        if let text = files[about] {
            guard let read = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                thing.trouble = "\(about) is not a JSON object"
                return thing
            }
            // A title or a symbol that is not text costs the Thing its name or its mark and no more.
            if let title = (read["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { thing.title = title }
            if let symbol = read["symbol"] as? String, !symbol.isEmpty { thing.symbol = symbol }
            if let url = read["url"], !(url is NSNull) {
                guard let address = (url as? String).flatMap({ URL(string: $0) }), address.scheme?.lowercased() == "https", address.host() != nil else {
                    thing.trouble = "the url in \(about) is not an https address"
                    return thing
                }
                thing.address = address
                return thing
            }
        }
        if files[page] == nil { thing.trouble = "it has no \(page), and \(about) names no url" }
        return thing
    }
}

/// Which Thing is open, and what is in front where only one of the two fits.
@MainActor @Observable
final class ThingsDesk {
    static let shared = ThingsDesk()
    private static let key = "things.open"
    private static let sideKey = "things.chatFirst"
    private static let sharesKey = "things.chatShares"

    /// The slug of the one open, kept across launches; nil is the shelf.
    var open: String? {
        didSet { defaults.set(open, forKey: Self.key) }
    }
    /// Side by side, the chat is on the left. Kept on this device, whoever is signed in.
    var chatFirst: Bool {
        didSet { defaults.set(chatFirst, forKey: Self.sideKey) }
    }
    /// The chat's part of the screen beside the Things and under them, by `ThingsPlan.key`; one not
    /// there is the crease, or the middle. Kept on this device, whoever is signed in.
    var shares: [String: Double] {
        didSet { defaults.set(shares, forKey: Self.sharesKey) }
    }
    /// The shares the two are drawn at while a finger has the line, which are `shares` when it came
    /// down or last stood still; nil with no finger on it. Fitting a chat to a new width takes longer
    /// than a frame, so the line goes ahead and they follow.
    private(set) var drawn: [String: Double]?
    /// How long the line stands still under a finger before the two are fitted to it.
    static let still: Duration = .milliseconds(120)
    @ObservationIgnored private var fitting: Task<Void, Never>?
    /// The chat's field has the keyboard, as its composer says.
    var chatIsWritten = false
    /// Where only one fits, a closed phone: the Things rather than the chat. A launch is the chat.
    var inFront = false
    /// Where both fit: the chat has the whole screen. A launch has both.
    var putAway = false

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard, login: LoginLife = .shared) {
        self.defaults = defaults
        open = defaults.string(forKey: Self.key)
        chatFirst = defaults.object(forKey: Self.sideKey) as? Bool ?? true
        shares = defaults.dictionary(forKey: Self.sharesKey) as? [String: Double] ?? [:]
        login.onEnd { [weak self] in self?.clear() }
    }

    /// The line is taken to `share` by a finger.
    func drag(_ key: String, to share: Double?) {
        if drawn == nil { drawn = shares }
        shares[key] = share
        fitting?.cancel()
        fitting = Task { [weak self] in
            try? await Task.sleep(for: Self.still)
            guard !Task.isCancelled, let self else { return }
            drawn = shares
        }
    }

    func endDrag() {
        fitting?.cancel()
        (fitting, drawn) = (nil, nil)
    }

    func show(_ slug: String?) {
        open = slug
        bringForward()
    }

    func bringForward() {
        inFront = true
        putAway = false
    }

    /// Back to the chat: over the Things where one fits, across the whole screen where both do.
    func toChat(both: Bool) {
        if both { putAway = true } else { inFront = false }
    }

    private func clear() {
        open = nil
        inFront = false
        putAway = false
    }
}
