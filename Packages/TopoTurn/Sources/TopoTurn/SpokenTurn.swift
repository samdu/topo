import Foundation

/// What the mind is told of a turn said into the microphone whose reply will be read aloud: a
/// line given after the person's words in the input, never written into the log, whose text
/// stays as it was heard. The voice says a code block as "See code block N." and a table as
/// "A table with N rows." by itself (`Speakable`), so the line asks the mind to write them as
/// usual and not to introduce them, which would have the listener hear each one twice.
public enum SpokenTurn {
    /// The line. Bracketed as the harness's other lines to the mind are, so it reads as Topo's
    /// and not as the person's.
    public static let line = "[Said aloud: your reply will be read aloud. Keep it to a few short sentences. "
        + "Every tool call costs them seconds of silence. "
        + "Write code blocks and tables as usual and do not introduce them: the voice announces each one itself. "
        + "Delegate multi-step work, so you stay responsive over the voice.]"

    /// The words the mind is given for a turn: the person's own, then the line when it was spoken.
    public static func words(_ text: String, spoken: Bool) -> String {
        spoken ? text + "\n\n" + line : text
    }
}
