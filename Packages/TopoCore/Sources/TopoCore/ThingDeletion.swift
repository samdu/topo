import Foundation

/// That a Thing was deleted, and when: a small file beside its folder, `things/<slug>.deleted.json`. It
/// goes wherever the memory syncs, so a device with no network then, or away for months, still takes its
/// own copy away. It is for what was there by then, and a Thing made under the name later is another.
public struct ThingDeletion: Equatable, Sendable {
    public var slug: String
    public var at: Date

    private static let suffix = ".deleted.json"
    private static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    public init(slug: String, at: Date) { (self.slug, self.at) = (slug, at) }

    public static func path(of slug: String) -> VaultPath? {
        Thing.isSlug(slug) ? VaultPath("\(Thing.folder)/\(slug)\(suffix)") : nil
    }

    /// Nil for anything but a whole one: half of one, or a file of the person's by such a name, deletes nothing.
    public init?(path: VaultPath, text: String) {
        guard path.components.count == 2, path.components[0] == Thing.folder, path.components[1].hasSuffix(Self.suffix) else { return nil }
        let slug = String(path.components[1].dropLast(Self.suffix.count))
        guard Thing.isSlug(slug), let kept = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], Set(kept.keys) == ["deleted"],
              let at = (kept["deleted"] as? String).flatMap({ try? Self.style.parse($0) }) else { return nil }
        self.init(slug: slug, at: at)
    }

    /// Its time is kept to the millisecond, the next one up, so that what was written just before is before it.
    public var text: String { "{\"deleted\":\"\(Date(timeIntervalSince1970: (at.timeIntervalSince1970 * 1000).rounded(.up) / 1000 + 0.0001).formatted(Self.style))\"}\n" }

    /// Those among the vault's files, by the Thing's name.
    public static func read(_ texts: [VaultPath: String]) -> [String: Date] {
        var found: [String: Date] = [:]
        for (path, text) in texts { if let one = ThingDeletion(path: path, text: text) { found[one.slug] = one.at } }
        return found
    }

    func holds(_ path: VaultPath) -> Bool { path.components.count > 2 && path.components[0] == Thing.folder && path.components[1] == slug }
}
