import Foundation

/// That a Thing was deleted: a small file beside its folder, `things/<slug>.deleted.json`, always the
/// same words, so that two devices that delete one write one file. It goes wherever the memory syncs and
/// stays, so a device away for months still takes its own copy off the shelf. The name is not used again, which
/// is what lets every device know, with no clock, that what it has under it is the deleted one's
/// (`VaultMirror.settleDeletions`).
public enum ThingDeletion {
    static let text = "{\"deleted\":true}\n"
    private static let suffix = ".deleted.json"

    public static func path(of slug: String) -> VaultPath? {
        Thing.isSlug(slug) ? VaultPath("\(Thing.folder)/\(slug)\(suffix)") : nil
    }

    /// The names of the deleted Things, from the vault's files. Half of one, or a file of the person's by
    /// such a name, deletes nothing.
    public static func read(_ texts: [VaultPath: String]) -> Set<String> {
        Set(texts.compactMap { path, said in
            guard path.components.count == 2, path.components[0] == Thing.folder, path.components[1].hasSuffix(suffix), said == text else { return nil }
            let slug = String(path.components[1].dropLast(suffix.count))
            return Thing.isSlug(slug) ? slug : nil
        })
    }

    /// Whether a file is in the folder of that name.
    static func isOf(_ slug: String, _ path: VaultPath) -> Bool { path.components.count > 2 && path.components[0] == Thing.folder && path.components[1] == slug }
}
