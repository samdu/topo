import Foundation

/// What the mind is told of a turn said into the microphone whose reply will be read aloud: a
/// line given after the person's words in the input, never written into the log, whose text
/// stays as it was heard.
public enum SpokenTurn {
    /// The line. Bracketed as the harness's other lines to the mind are, so it reads as Topo's
    /// and not as the person's.
    public static let line = "[Said aloud: your reply will be read aloud. Keep it to a few short sentences. "
        + "A tool call costs them seconds of silence, so say plainly that you are making one. "
        + "Do not read out a code block or a table: name it and say it is in the chat. "
        + "Delegate multi-step work, so you stay responsive over the voice.]"

    /// The words the mind is given for a turn: the person's own, then the line when it was spoken.
    public static func words(_ text: String, spoken: Bool) -> String {
        spoken ? text + "\n\n" + line : text
    }
}
