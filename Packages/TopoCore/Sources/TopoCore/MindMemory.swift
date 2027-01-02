import Foundation

/// What a mind is told of its memory, on the phone and on the hub alike: a block of Topo's own in
/// the `CLAUDE.md` of that mind's Claude Code folder, written at launch. It says where the vault is
/// and what the mind keeps there, and imports the three files every conversation begins with, each
/// of which the mind makes itself: Topo writes none of them. Claude Code reads an import that is not
/// there as nothing, and one file imported twice, by this and by the person, once.
///
/// In the folder's `CLAUDE.md` and not its `rules`, whose imports from outside are not followed, and
/// not in a hook's output, which is cut at 10,000 characters. Claude Code's own memory folder stays on
/// one device, so each mind is launched with it off (`setting`).
public enum MindMemory {
    /// The name of the file the block is in.
    public static let file = "CLAUDE.md"

    /// Claude Code's setting for its own memory, off for both minds.
    public static let setting = "autoMemoryEnabled"

    /// What is read into every conversation, in this order.
    public static let read = ["MEMORY.md", "directives.md", "tail.md"]

    // Comments, which Claude Code leaves out of what the mind reads.
    static let begin = "<!-- topo:memory -->"
    static let end = "<!-- /topo:memory -->"

    /// The block for a vault the mind reaches at `vault`, an absolute path.
    ///
    /// It speaks of the memory folder Claude Code makes because a conversation begun with that on is
    /// sent the system prompt it began with for good, which says to write there.
    static func block(vault: String) -> String {
        // An import's path ends at a space that is not escaped.
        let path = vault.replacingOccurrences(of: " ", with: "\\ ")
        return """
        \(begin)
        ## Your memory

        Your memory is the folder `\(vault)`: the person's vault of markdown notes, which every device you run on shares. What you want to know in a later conversation goes there and nowhere else. Claude Code may have told you of a `memory` folder of its own, under `projects`: it stays on one device, so write nothing more in it, and if it holds notes, bring what is worth keeping into the vault.

        Three files at the top of the vault are read into every conversation:

        - `MEMORY.md`: the index, a line for each note worth finding again, with a link to it.
        - `directives.md`: how the person wants you to behave.
        - `tail.md`: the few things to have read last.

        One that is not there has not been made. Make it when you first have something to keep in it, or when the person asks you to set up your memory. They are read every time, so keep them short and put the detail in notes the index links to. How the rest is laid out is yours to work out as it grows.

        Look at what the vault holds before you make anything. Notes already there are the person's: build on them, and never write over them or rearrange them unless asked. An empty vault is a new one.

        When the vault cannot be reached, you are told so as the conversation starts, or that path is missing or is a file that says why. Then make nothing there, and say so if you are asked to remember something.

        \(read.map { "@\(path)/\($0)" }.joined(separator: "\n"))
        \(end)
        """
    }

    /// `text` with the block in it: in the place of the one it holds, or after everything else. The
    /// rest is the person's or the mind's and stays as it is. Nil where there is nothing to change.
    public static func told(in text: String, vault: String) -> String? {
        let block = block(vault: vault)
        var out = text
        if let old = standing(in: text) {
            out.replaceSubrange(old, with: block)
        } else {
            if !text.isEmpty { out += text.hasSuffix("\n") ? "\n" : "\n\n" }
            out += block + "\n"
        }
        return out == text ? nil : out
    }

    /// From a beginning to the end that follows it with no other beginning between: a mark that has
    /// lost its other half takes none of the words around it.
    private static func standing(in text: String) -> Range<String.Index>? {
        var from = text.startIndex
        while let first = text.range(of: begin, range: from..<text.endIndex) {
            guard let last = text.range(of: end, range: first.upperBound..<text.endIndex) else { return nil }
            guard let nearer = text.range(of: begin, range: first.upperBound..<last.lowerBound) else {
                return first.lowerBound..<last.upperBound
            }
            from = nearer.lowerBound
        }
        return nil
    }
}
