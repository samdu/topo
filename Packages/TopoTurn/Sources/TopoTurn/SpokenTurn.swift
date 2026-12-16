import Foundation

/// What the mind is told of a turn said into the microphone whose reply will be read aloud: a
/// line given after the person's words in the input, never written into the log, whose text
/// stays as it was heard. The voice says a code block as "See code block N." and a table as
/// "A table with N rows." by itself (`Speakable`, N the block's `Markdown.Block.codeNumber`,
/// which the transcript captions it with), so the line tells the mind what the listener hears:
/// write them as usual, do not introduce them, which would have each heard twice, and name a
/// block as the voice and the caption do.
public enum SpokenTurn {
    /// The line. Bracketed as the harness's other lines to the mind are, so it reads as Topo's
    /// and not as the person's.
    public static let line = "[Said aloud: your reply will be read aloud. Keep it to a few short sentences. "
        + "Every tool call costs them seconds of silence. "
        + "Write code blocks and tables as usual, and do not introduce them or read them out: "
        + "the voice says each code block as \"See code block N\", numbered from 1 in the order written in this reply, "
        + "the number the chat captions it with, and a table as \"A table with N rows\". "
        + "Refer to a block by that name, as \"code block 1\". "
        + "Put commas in a large quantity (12,500): five or more digits together are read as a code, one digit at a time. "
        + "Write a date with its month's name. "
        + "Delegate multi-step work, so you stay responsive over the voice.]"

    /// The words the mind is given for a turn: the person's own, then the line when it was spoken.
    public static func words(_ text: String, spoken: Bool) -> String {
        spoken ? text + "\n\n" + line : text
    }
}
