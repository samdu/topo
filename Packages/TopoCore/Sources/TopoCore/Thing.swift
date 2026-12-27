import Foundation

/// A Thing: something Topo made for the person that stays open beside the chat (`docs/things.md`).
/// It is a folder in the memory, `things/<slug>/`, so it goes wherever the memory syncs: a page of
/// its own that works with no network, or the address of a live one.
public struct Thing: Identifiable, Equatable, Sendable {
    public static let folder = "things"
    public static let page = "index.html"
    public static let about = "thing.json"
    public static let data = "data.json"
    /// The most a page may keep in its `data.json`: a file of the memory is one field of one record.
    public static let dataBytes = 256 * 1024

    public var slug: String
    public var title: String
    /// An SF Symbol's name.
    public var symbol: String
    /// The live page it shows, for one that is not a page of its own.
    public var address: URL?
    /// The folder's own files, by name.
    public var files: [String: String]
    /// Why it cannot be shown, said on the shelf and by `topo thing`.
    public var trouble: String?

    public var id: String { slug }

    /// Its line in `topo thing list`.
    public var line: String {
        "\(slug)\t\(title)\t\(trouble.map { "cannot be shown: \($0)" } ?? address?.absoluteString ?? "a page of its own")"
    }

    /// What it is drawn from, without what it has saved: a page is loaded again when this changes.
    public var source: [String: String] { files.filter { $0.key != Self.data } }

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
