import Foundation

/// The mark a person's turn carries in the log when it was said into the microphone and its
/// reply is read aloud: one line, `marker`, ahead of the words, as `Inbox.heading` and the share
/// sheet's lines are ahead of theirs. It lives in the turn's text, so every device that answers
/// the turn — the phone's guest, a second phone's, the hub's mind — reads it from the log alone.
/// A mind is given `SpokenTurn.line` in its place (TopoTurn), so the wording of what it is told
/// can change without the log's turns changing; everything that shows or reuses the person's
/// words takes them without it (`words(in:)`). A build that predates the mark shows it as written.
/// `Tests/Fixtures/spoken-turn.json` holds the form, and Womble, which reads the log without
/// TopoCore, is held to the same file.
public enum SpokenMark {
    /// Readable as it stands, to a person on a build that predates the mark and to a mind given
    /// the log's text as it is.
    public static let marker = "[Said aloud]"

    /// The text a spoken turn is written to the log with.
    public static func marked(_ words: String) -> String {
        marker + "\n\n" + words
    }

    /// Whether `text` is a spoken turn's.
    public static func isSpoken(_ text: String) -> Bool {
        text.hasPrefix(marker + "\n\n")
    }

    /// The person's words in `text`: the text without the mark, or the text itself when it has
    /// none.
    public static func words(in text: String) -> String {
        isSpoken(text) ? String(text.dropFirst(marker.count + 2)) : text
    }
}
