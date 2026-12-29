import Foundation

/// A Thing: something Topo made for the person that stays open beside the chat (`docs/things.md`).
/// It is a folder in the memory, `things/<slug>/`, so it goes wherever the memory syncs: a page of
/// its own that works with no network, or the address of a live one.
public struct Thing: Identifiable, Equatable, Sendable {
    public static let folder = "things"
    public static let page = "index.html"
    public static let about = "thing.json"
    public static let data = "data.json"
    /// What it is for and what was decided about it, which whoever works on it reads first.
    public static let brief = "AGENTS.md"
    /// The most a page may keep in its `data.json`: a file of the memory is one field of one record.
    public static let dataBytes = 256 * 1024

    public var slug: String
    public var title: String
    /// An SF Symbol's name.
    public var symbol: String
    /// The live page it shows, for one that is not a page of its own.
    public var address: URL?
    /// The addresses a page of its own may ask through `topo.fetch`, and no other.
    public var reaches: [ThingReach] = []
    /// The folder's own files, by name.
    public var files: [String: String]
    /// Why it cannot be shown, said on the shelf and by `topo thing`.
    public var trouble: String?

    public init(slug: String, title: String, symbol: String, files: [String: String]) {
        (self.slug, self.title, self.symbol, self.files) = (slug, title, symbol, files)
    }

    public var id: String { slug }

    /// Its line in `topo thing list`.
    public var line: String {
        let what = trouble.map { "cannot be shown: \($0)" } ?? address?.absoluteString
            ?? (reaches.isEmpty ? "a page of its own" : "a page of its own, connected to " + reaches.map(\.address.text).joined(separator: ", "))
        return "\(slug)\t\(title)\t\(what)\(isBriefed ? "" : "; it has no \(Self.brief)")"
    }

    /// What it is drawn from, without what it has saved and its brief: a page is loaded again when
    /// this changes.
    public var source: [String: String] { files.filter { $0.key != Self.data && $0.key != Self.brief } }

    /// Its brief says something. One without is shown all the same.
    public var isBriefed: Bool { files[Self.brief]?.contains { !$0.isWhitespace } ?? false }

    /// A slug is the page's host, so it is lowercase letters, digits and inner hyphens.
    public static func isSlug(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?/) != nil
    }

    /// The Things among the vault's files under `things/`, by title. `unreadable` is what is there
    /// and cannot be read, which is not the same as a file the Thing has not got.
    public static func read(_ texts: [VaultPath: String], unreadable: Set<VaultPath> = []) -> [Thing] {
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
        var about: [String: Any] = [:]
        if let text = files[Self.about] {
            guard let read = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
                thing.trouble = "\(Self.about) is not a JSON object"
                return thing
            }
            about = read
            // A title or a symbol that is not text costs the Thing its name or its mark and no more.
            if let title = (read["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { thing.title = title }
            if let symbol = read["symbol"] as? String, !symbol.isEmpty { thing.symbol = symbol }
            if let url = read["url"], !(url is NSNull) {
                guard let address = (url as? String).flatMap({ URL(string: $0) }), address.scheme?.lowercased() == "https", address.host() != nil else {
                    thing.trouble = "the url in \(Self.about) is not an https address"
                    return thing
                }
                thing.address = address
                return thing
            }
        }
        if let connects = about["connects"], !(connects is NSNull) {
            guard let list = connects as? [[String: Any]], list.count <= ThingReach.most else {
                thing.trouble = "connects in \(Self.about) is not a list of at most \(ThingReach.most) addresses"
                return thing
            }
            for one in list {
                guard let reach = ThingReach(one), !thing.reaches.contains(where: { $0.address == reach.address }) else {
                    thing.reaches = []
                    thing.trouble = "an address in connects is not {\"to\": \"https://host\", \"for\": \"what for\"} alone and once, with a key's name and header if it takes one, and its item as op://VAULT/ITEM/FIELD if 1Password has it"
                    return thing
                }
                thing.reaches.append(reach)
            }
        }
        if files[page] == nil { thing.trouble = "it has no \(page), and \(Self.about) names no url" }
        return thing
    }
}

/// An `https` address by its host and port, and nothing after them.
public struct ThingAddress: Hashable, Sendable {
    public let host: String
    public let port: Int

    public var text: String { "https://\(host)" + (port == 443 ? "" : ":\(port)") }

    /// The address `url` is at; nil for one that is not `https` or carries a user or a password.
    public init?(of url: URL) {
        guard url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil,
              let host = url.host(percentEncoded: true)?.lowercased(), !host.isEmpty else { return nil }
        self.host = host
        port = url.port ?? 443
    }
}

/// An address a Thing's page may ask: what for, in Topo's words, and the key it takes, if it does.
public struct ThingReach: Equatable, Sendable {
    /// Names the key and the header it goes in. The key itself is the person's to give, and is in
    /// `ThingKeys`, never in the memory.
    public struct Key: Equatable, Sendable {
        public var name: String
        public var header: String
        public var prefix: String

        /// Where it is in the person's 1Password, `op://vault/item/field`, for one they do not paste.
        public var item: String?

        public init(name: String, header: String, prefix: String, item: String? = nil) {
            (self.name, self.header, self.prefix, self.item) = (name, header, prefix, item)
        }

        /// `op://` and three or four parts, on one line, as `SecretTool.isReference` has it.
        public static func isItem(_ text: String) -> Bool {
            guard text.hasPrefix("op://"), text.count <= 300,
                  !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { return false }
            let parts = text.dropFirst(5).split(separator: "/", omittingEmptySubsequences: false)
            return (3...4).contains(parts.count) && parts.allSatisfy { !$0.allSatisfy(\.isWhitespace) }
        }
    }
    public static let most = 20

    public var address: ThingAddress
    public var purpose: String
    public var key: Key?

    public init?(_ read: [String: Any]) {
        guard let url = (read["to"] as? String).flatMap({ URL(string: $0) }), let address = ThingAddress(of: url),
              ["", "/"].contains(url.path()), url.query() == nil, url.fragment() == nil,
              let purpose = Self.words(read["for"], most: 120) else { return nil }
        (self.address, self.purpose) = (address, purpose)
        guard let key = read["key"], !(key is NSNull) else { return }
        guard let key = key as? [String: Any], let name = Self.words(key["name"], most: 40),
              let header = key["header"] as? String, header.wholeMatch(of: /[A-Za-z0-9-]{1,64}/) != nil,
              !["host", "cookie", "content-length", "connection", "transfer-encoding", "proxy-authorization"].contains(header.lowercased()) else { return nil }
        let prefix = key["prefix"] as? String ?? ""
        guard prefix.wholeMatch(of: /[A-Za-z0-9 =:_-]{0,32}/) != nil else { return nil }
        let item = key["item"].flatMap { $0 is NSNull ? nil : $0 }
        if let item { guard let item = item as? String, Key.isItem(item) else { return nil } }
        self.key = Key(name: name, header: header, prefix: prefix, item: item as? String)
    }

    /// One line of plain text, since the person is shown it beside a question.
    private static func words(_ value: Any?, most: Int) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= most,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }) else { return nil }
        return text
    }
}
