import Foundation
import TopoCore

/// What the mind is told of a turn said into the microphone whose reply will be read aloud: a
/// line given after the person's words in the input in place of the turn's `SpokenMark`, which
/// is all the log holds of it. Every mind renders its input through `input(_:)`, the phone's
/// guest (`GuestBridge`) and the hub's (`NativeBrain`) alike. The voice says a code block as
/// "See code block N." and a table as "A table with N rows." by itself (`Speakable`, N the
/// block's `Markdown.Block.codeNumber`, which the transcript captions it with), so the line
/// tells the mind what the listener hears: write them as usual, do not introduce them, which
/// would have each heard twice, and name a block as the voice and the caption do.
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

    /// What the mind is told of the Thing the person had open.
    public static func open(_ thing: OpenThing) -> String {
        "[Open as they say this: the Thing \"\(thing.title)\", things/\(thing.slug)]"
    }

    /// The words the mind is given for a turn it answers, from the turn's text in the log: the
    /// person's own, then the Thing they had open, then the line when the text carries the spoken
    /// mark.
    public static func input(_ text: String) -> String {
        [SpokenMark.words(in: text), SpokenMark.open(in: text).map(open), SpokenMark.isSpoken(text) ? line : nil]
            .compactMap { $0 }.joined(separator: "\n\n")
    }
}
