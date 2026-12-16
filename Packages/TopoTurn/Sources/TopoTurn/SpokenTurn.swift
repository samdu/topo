import Foundation
import TopoCore

/// What the mind is told of a turn said into the microphone whose reply will be read aloud: a
/// line given after the person's words in the input in place of the turn's `SpokenMark`, which
/// is all the log holds of it. Every mind renders its input through `input(_:)`, the phone's
/// guest (`GuestBridge`) and the hub's (`NativeBrain`) alike.
public enum SpokenTurn {
    /// The line. Bracketed as the harness's other lines to the mind are, so it reads as Topo's
    /// and not as the person's.
    public static let line = "[Said aloud: your reply will be read aloud. Keep it to a few short sentences. "
        + "Every tool call costs them seconds of silence. "
        + "Do not read out a code block or a table: name it and say it is in the chat. "
        + "Delegate multi-step work, so you stay responsive over the voice.]"

    /// The words the mind is given for a turn it answers, from the turn's text in the log: the
    /// person's own, then the line when the text carries the spoken mark.
    public static func input(_ text: String) -> String {
        SpokenMark.isSpoken(text) ? SpokenMark.words(in: text) + "\n\n" + line : text
    }
}
