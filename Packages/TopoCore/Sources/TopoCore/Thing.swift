import CryptoKit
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
    /// Where the person has it on the shelf. The page is not drawn from it, and it is a file of its
    /// own so that keeping it writes over nothing the mind is at work on.
    public static let shelf = "shelf.json"
    /// The most a page may keep in its `data.json`: a file of the memory is one field of one record.
    public static let dataBytes = 256 * 1024

    public var slug: String
    public var title: String
    /// An SF Symbol's name.
    public var symbol: String
    /// The live page it shows, for one that is not a page of its own.
    public var address: URL?
    /// The addresses a page of its own is for asking, and the only ones a key goes to.
    public var reaches: [ThingReach] = []
    /// The folder's own text files, by their path in it.
    public var files: [String: String]
    /// Its other files, a picture or a font, each with a stamp that changes as the file does. They
    /// are read as a page asks for them (`VaultMirror.data`), and are on the device that has them alone.
    public var others: [String: String] = [:]
    /// The most of one such file a page is given.
    public static let otherBytes = 50 * 1024 * 1024
    /// Kept above the rest of the shelf.
    public var pinned = false
    /// Out of the way, with its folder kept as it is.
    public var archived = false
    /// When any of its files was last written on this device, but for its place on the shelf.
    public var changed: Date?
    /// Why it cannot be shown, said on the shelf and by `topo thing`.
    public var trouble: String?
    /// Its brief is there and cannot be read, so nobody is to write one over it.
    public var briefIsAway = false

    public init(slug: String, title: String, symbol: String, files: [String: String]) {
        (self.slug, self.title, self.symbol, self.files) = (slug, title, symbol, files)
    }

    public var id: String { slug }

    /// Its line in `topo thing list`.
    public var line: String {
        let what = trouble.map { "cannot be shown: \($0)" } ?? address?.absoluteString
            ?? (reaches.isEmpty ? "a page of its own" : "a page of its own, connected to " + reaches.map(\.address.text).joined(separator: ", "))
        return "\(slug)\t\(title)\t\(what)\(pinned ? "; pinned" : "")\(archived ? "; archived" : "")\(briefIsAway ? "; its \(Self.brief) is not on this device yet" : isBriefed ? "" : "; it has no \(Self.brief)")"
    }

    /// What it is drawn from, without what it has saved, its brief and a conflict copy of any file: a
    /// page is loaded again when this changes.
    public var source: [String: String] { files.filter { $0.key != Self.data && $0.key != Self.brief && !Self.isShelf($0.key, $0.value) }.merging(others) { $1 }.filter { !ConflictCopy.isCopy($0.key) } }

    /// The text a page is drawn from, so two devices can tell whether they hold the same one. A file that
    /// is not text is left out: its stamp is each device's own.
    public var version: Version {
        func digest(_ files: [String: String]) -> String {
            var hash = SHA256()
            for (path, text) in files.sorted(by: { $0.key < $1.key }) {
                for part in [path, text] {
                    let bytes = Data(part.utf8)
                    withUnsafeBytes(of: UInt64(bytes.count).littleEndian) { hash.update(bufferPointer: $0) }
                    hash.update(data: bytes)
                }
            }
            return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        return Version(page: digest(source.filter { files[$0.key] != nil }), data: digest(files.filter { $0.key == Self.data }))
    }

    /// A digest of the page's own files and one of what it keeps, which the page itself changes.
    public struct Version: Equatable, Sendable, CustomStringConvertible {
        public var page: String
        public var data: String
        public init(page: String, data: String) { (self.page, self.data) = (page, data) }
        public init?(_ text: String) {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2, parts.allSatisfy({ $0.count == 16 && $0.allSatisfy(\.isHexDigit) }) else { return nil }
            self.init(page: parts[0], data: parts[1])
        }
        public var description: String { "\(page).\(data)" }
    }

    /// What a hub may ask of a Thing on another device, in `topo thing`'s words: to see one and to put
    /// one in front of the person. Nothing that changes one or reads a transcript.
    public static let fromAHub: Set<String> = ["show", "shelf", "draw", "look"]
    /// Goes before the version of the Thing the hub has, last in such a call.
    public static let versionFlag = "--version"

    /// Its brief says something. One without is shown all the same.
    public var isBriefed: Bool { files[Self.brief]?.contains { !$0.isWhitespace } ?? false }

    /// A slug is the page's host, so it is lowercase letters, digits and inner hyphens.
    public static func isSlug(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?/) != nil
    }

    /// What its place is written as.
    public static func placed(pinned: Bool, archived: Bool) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: ["pinned": pinned, "archived": archived], options: [.sortedKeys])) ?? Data("{}".utf8), as: UTF8.self) + "\n"
    }

    /// The place such a file gives, nil when it is not one: a page can have a `shelf.json` of its own.
    public static func place(from text: String?) -> (pinned: Bool, archived: Bool)? {
        guard let text, let kept = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], Set(kept.keys) == ["pinned", "archived"],
              let pinned = kept["pinned"] as? Bool, let archived = kept["archived"] as? Bool else { return nil }
        return (pinned, archived)
    }

    /// Its place, or a copy of it the sync kept where two devices placed it at once.
    private static func isShelf(_ name: String, _ text: String?) -> Bool {
        place(from: text) != nil && (name == shelf || name.hasPrefix("shelf (Conflicted copy ") && name.hasSuffix(".json"))
    }

    /// The pinned ones, then the rest, each the last changed first.
    public static func isBefore(_ one: Thing, _ other: Thing) -> Bool {
        if one.pinned != other.pinned { return one.pinned }
        let (mine, its) = (one.changed ?? .distantPast, other.changed ?? .distantPast)
        return mine == its ? (one.title.lowercased(), one.slug) < (other.title.lowercased(), other.slug) : mine > its
    }

    /// The Things among the vault's files under `things/`, in the shelf's order. `unreadable` is what is there
    /// and cannot be read, which is not the same as a file the Thing has not got.
    public static func read(_ texts: [VaultPath: String], unreadable: Set<VaultPath> = [], others: [VaultPath: String] = [:], changed: [VaultPath: Date] = [:]) -> [Thing] {
        func inFolder<T>(_ found: [VaultPath: T]) -> [String: [String: T]] {
            var folders: [String: [String: T]] = [:]
            for (path, one) in found where path.components.count >= 3 && path.components[0] == folder {
                folders[path.components[1], default: [:]][path.components.dropFirst(2).joined(separator: "/")] = one
            }
            return folders
        }
        var folders = inFolder(texts)
        let rest = inFolder(others), dates = inFolder(changed)
        var away: Set<String> = []
        for path in unreadable where path.components.count == 3 && path.components[0] == folder && texts[path] == nil
            && [page, about, data].contains(path.components[2]) {
            folders[path.components[1], default: [:]][path.components[2]] = nil
            away.insert(path.components[1])
        }
        let briefs = Set(unreadable.filter { $0.components.count == 3 && $0.components[0] == folder && $0.components[2] == brief && texts[$0] == nil }
            .map { $0.components[1] })
        return folders.map { slug, files in
            var thing = make(slug, files)
            thing.briefIsAway = briefs.contains(slug)
            thing.others = rest[slug] ?? [:]
            thing.changed = dates[slug]?.filter { !isShelf($0.key, files[$0.key]) }.values.max()
            if let place = place(from: files[shelf]) { (thing.pinned, thing.archived) = place }
            if let one = [page, about, data].first(where: { thing.others[$0] != nil }), isSlug(slug) {
                thing.trouble = "its \(one) is not text"
            } else if away.contains(slug), isSlug(slug) { thing.trouble = "some of its files are not on this device yet" }
            return thing
        }
            .sorted(by: isBefore)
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
                guard let address = (url as? String).flatMap({ URL(string: $0) }), ["http", "https"].contains(address.scheme?.lowercased()), address.host() != nil else {
                    thing.trouble = "the url in \(Self.about) is not an http or https address"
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
                    thing.trouble = "an address in connects is not {\"to\": \"https://host\", \"for\": \"what for\"} alone and once, with a key's name and header if it takes one, and its item as op://VAULT-ID/ITEM-ID/FIELD, by the ids topo secret gives, if 1Password has it"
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

/// An address a Thing's page asks: what for, in Topo's words, and the key it takes, if it does.
public struct ThingReach: Equatable, Sendable {
    /// Names the key and the header it goes in. The key itself is the person's to give, and is in
    /// `ThingKeys`, never in the memory.
    public struct Key: Equatable, Sendable {
        public var name: String
        public var header: String
        public var prefix: String

        /// Where it is in the person's 1Password, `op://VAULT-ID/ITEM-ID/FIELD`, for one they do not paste.
        public var item: String?

        public init(name: String, header: String, prefix: String, item: String? = nil) {
            (self.name, self.header, self.prefix, self.item) = (name, header, prefix, item)
        }

        /// A vault and an item by their ids, since another can take a name, then the field, or its
        /// section and it.
        public static func isItem(_ text: String) -> Bool {
            text.count <= 300 && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
                && text.wholeMatch(of: /op:\/\/[a-z0-9]{26}\/[a-z0-9]{26}(\/[^\/]*[^\/ ][^\/]*){1,2}/) != nil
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
