import Foundation

/// The Thing (`docs/things.md`) a person had open as they said something, which their turn carries
/// in the log so that "look at this" needs no more: one line ahead of the words, under the spoken
/// mark where there is one. It is written and read by `SpokenMark`, the one reader of what a turn
/// carries ahead of its words, and lives in the text for the reasons that mark does. A mind is told
/// of it in `SpokenTurn`'s words.
///
/// Words that themselves begin with the form are written with one more `SpokenMark.escape` ahead
/// of them, which reading drops.
public struct OpenThing: Hashable, Sendable, Codable {
    /// Its folder under `things/`.
    public let slug: String
    /// One line, for the mind to know it by the name the person does.
    public let title: String

    private static let opening = "[Open: things/", closing = "]\n\n"

    /// Nil for a name that is no Thing's. A title can come with a Thing someone else made, so what would
    /// end the line, or the brackets and quotes a mind is told it in, is not left in it.
    public init?(slug: String, title: String) {
        guard Self.isSlug(slug) else { return nil }
        self.slug = slug
        // One character can be any number of scalars, and the turn is one record.
        let line = title.unicodeScalars.prefix(240).map { one in
            switch one {
            case "[": "("
            case "]": ")"
            case "\"": "'"
            default: Self.ends(one) || CharacterSet.controlCharacters.contains(one) ? " " : String(one)
            }
        }.joined()
        self.title = line.count > 60 ? line.prefix(59) + "…" : line
    }

    /// What no title in the line has: Womble's pattern (`Turn.openThing`) names the same.
    private static func ends(_ one: Unicode.Scalar) -> Bool {
        switch one.value {
        case 0...0x1F, 0x7F...0x9F, 0x2028, 0x2029: true
        default: one == "[" || one == "]" || one == "\""
        }
    }

    /// As the app has a Thing's folder named.
    private static func isSlug(_ name: String) -> Bool { name.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,38}[a-z0-9])?/) != nil }

    /// `words` as they are written with `thing` open, or with none.
    static func write(_ words: String, _ thing: OpenThing?) -> String {
        let words = reachesForm(words) ? SpokenMark.escape + words : words
        guard let thing else { return words }
        return "\(opening)\(thing.slug), \(thing.title)\(closing)" + words
    }

    /// What `write` was given.
    static func read(_ text: String) -> (thing: OpenThing?, words: String) {
        let found = split(text)
        let rest = found?.rest ?? text
        return (found?.thing, rest.hasPrefix(SpokenMark.escape) && reachesForm(rest) ? String(rest.dropFirst()) : rest)
    }

    private static func reachesForm(_ text: String) -> Bool {
        split(String(text.drop(while: { String($0) == SpokenMark.escape }))) != nil
    }

    /// By scalars and not characters, since a mark that combines joins the space or the bracket ahead of it.
    private static func split(_ text: String) -> (thing: OpenThing, rest: String)? {
        let all = text.unicodeScalars
        guard all.starts(with: opening.unicodeScalars) else { return nil }
        let line = all[all.index(all.startIndex, offsetBy: opening.unicodeScalars.count)...].prefix { !ends($0) }
        guard all[line.endIndex...].starts(with: closing.unicodeScalars),
              let comma = line.firstIndex(of: ","), case let title = line[line.index(after: comma)...], title.first == " ",
              let thing = OpenThing(slug: String(line[..<comma]), title: String(title.dropFirst())) else { return nil }
        return (thing, String(all[all.index(line.endIndex, offsetBy: closing.unicodeScalars.count)...]))
    }
}
