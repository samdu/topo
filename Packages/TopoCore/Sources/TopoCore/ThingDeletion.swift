import Foundation

/// That a Thing was deleted: a small file beside its folder, `things/<slug>.deleted.json`. It goes
/// wherever the memory syncs, so a device with no network then, or away for months, still takes its own
/// copy away. Which Thing it is of is told by who had heard of it (`VaultMirror.settleDeletions`), and
/// not by its time, which is for the person and for the keys.
public struct ThingDeletion: Equatable, Sendable {
    public var at: Date
    /// So that no two are the same words.
    public var id: UUID

    private static let suffix = ".deleted.json"
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public init(at: Date, id: UUID = UUID()) { (self.at, self.id) = (at, id) }

    public static func path(of slug: String) -> VaultPath? {
        Thing.isSlug(slug) ? VaultPath("\(Thing.folder)/\(slug)\(suffix)") : nil
    }

    private static func slug(of path: VaultPath) -> String? {
        guard path.components.count == 2, path.components[0] == Thing.folder, path.components[1].hasSuffix(suffix) else { return nil }
        let slug = String(path.components[1].dropLast(suffix.count))
        return Thing.isSlug(slug) ? slug : nil
    }

    /// Nil for anything but a whole one: half of one, or a file of the person's by such a name, deletes nothing.
    public init?(path: VaultPath, text: String) {
        guard Self.slug(of: path) != nil, let kept = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], Set(kept.keys) == ["deleted", "id"],
              let at = (kept["deleted"] as? String).flatMap({ try? Self.style.parse($0) }), let id = (kept["id"] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        self.init(at: at, id: id)
    }

    public var text: String { "{\"deleted\":\"\(at.formatted(Self.style))\",\"id\":\"\(id.uuidString)\"}\n" }

    /// Those among the vault's files, by the Thing's name.
    public static func read(_ texts: [VaultPath: String]) -> [String: Date] {
        var found: [String: Date] = [:]
        for (path, text) in texts { if let slug = slug(of: path), let one = ThingDeletion(path: path, text: text) { found[slug] = one.at } }
        return found
    }

    /// Whether a file is in the folder of the Thing of that name.
    static func isOf(_ slug: String, _ path: VaultPath) -> Bool { path.components.count > 2 && path.components[0] == Thing.folder && path.components[1] == slug }
}
