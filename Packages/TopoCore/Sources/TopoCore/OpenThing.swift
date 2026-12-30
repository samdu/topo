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

    /// Nil for a name that is no Thing's.
    public init?(slug: String, title: String) {
        guard Self.isSlug(slug) else { return nil }
        self.slug = slug
        let line = title.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : String($0) }.joined()
        self.title = line.count > 60 ? line.prefix(59) + "…" : line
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

    private static func split(_ text: String) -> (thing: OpenThing, rest: String)? {
        guard text.hasPrefix(opening), let end = text.range(of: closing) else { return nil }
        let line = text[text.index(text.startIndex, offsetBy: opening.count)..<end.lowerBound]
        guard !line.contains(where: \.isNewline), let comma = line.range(of: ", "),
              let thing = OpenThing(slug: String(line[..<comma.lowerBound]), title: String(line[comma.upperBound...])) else { return nil }
        return (thing, String(text[end.upperBound...]))
    }
}

