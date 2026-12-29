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
///
/// A typed turn whose text itself begins with the mark's form is written with `escape` ahead of
/// it (`typed`), and its words are read back without that one escape, so a person's text never
/// reads as the app's mark and every string a person types comes back as typed. The text alone
/// cannot say who wrote it, so a person's turn written before the escape, or by a build that
/// predates it, whose text is backslashes then the form is read as this writer's: with none it
/// reads as spoken, and with one or more it reads with one backslash fewer.
///
/// Under the mark, or first where there is none, a turn may carry the Thing the person had open
/// (`OpenThing`), which is written and read here with it.
public enum SpokenMark {
    /// Readable as it stands, to a person on a build that predates the mark and to a mind given
    /// the log's text as it is.
    public static let marker = "[Said aloud]"

    /// Ahead of a typed turn's text that begins with the form, any escapes already there included.
    public static let escape = "\\"

    private static let form = marker + "\n\n"

    /// The text a spoken turn is written to the log with.
    public static func marked(_ words: String, open thing: OpenThing? = nil) -> String {
        form + OpenThing.write(words, thing)
    }

    /// The text a typed turn is written to the log with: the words, with one `escape` ahead of
    /// them when they begin, after any escapes, with the mark's form.
    public static func typed(_ words: String, open thing: OpenThing? = nil) -> String {
        let text = OpenThing.write(words, thing)
        return reachesForm(text) ? escape + text : text
    }

    /// Whether `text` is a spoken turn's.
    public static func isSpoken(_ text: String) -> Bool {
        text.hasPrefix(form)
    }

    /// The person's words in `text`: the text without the mark and the open Thing, a typed turn's
    /// without the one escape `typed` put ahead of it, or the text itself.
    public static func words(in text: String) -> String { read(text).words }

    /// The Thing the person had open as they said it.
    public static func open(in text: String) -> OpenThing? { read(text).thing }

    private static func read(_ text: String) -> (thing: OpenThing?, words: String) {
        if isSpoken(text) { return OpenThing.read(String(text.dropFirst(form.count))) }
        if text.hasPrefix(escape), reachesForm(text) { return (nil, String(text.dropFirst(escape.count))) }
        return OpenThing.read(text)
    }

    private static func reachesForm(_ text: String) -> Bool {
        text.drop(while: { String($0) == escape }).hasPrefix(form)
    }
}
