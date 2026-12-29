import CryptoKit
import Foundation

/// The images a reply's markdown names, `![alt](source)`, found the one way the phone's chat and
/// the hub both find them: the phone draws them (`Markdown.blocks`), and the hub sends the files
/// they name beside its own replies (`reply-image/…`, `recordID(nonce:path:)`). One finder, so
/// the two never disagree about which runs are images or what a source names.
public enum ReplyImageSources {
    /// An image as the reply wrote it: its source, and its alternative text.
    public struct Written: Equatable, Sendable {
        public var source: String
        public var alt: String
        public init(source: String, alt: String) {
            self.source = source
            self.alt = alt
        }
    }

    /// Foundation's parse with the full syntax, keeping the whitespace a reply is written with.
    public static func parse(_ source: String) throws -> AttributedString {
        try AttributedString(markdown: source, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full,
            failurePolicy: .returnPartiallyParsedIfPossible,
            // Where each run was written, which is how an image inside a link is found.
            appliesSourcePositionAttributes: true))
    }

    /// The reply as written, a line at a time, which an image written as a link's words is read
    /// back from (`images(in:lines:)`).
    public static func lines(of source: String) -> [[UInt8]] {
        source.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map(Array.init)
    }

    /// Every image `reply` names, block by block in the order they were written, as the chat
    /// draws them. A parse that fails names none: the chat draws that reply as plain words.
    public static func find(in reply: String) -> [Written] {
        guard let parsed = try? parse(reply) else { return [] }
        let lines = lines(of: reply)
        return parsed.runs[\.presentationIntent].flatMap { _, range in images(in: parsed[range], lines: lines) }
    }

    /// The paths of the files `reply`'s images name (`Place.file`), each once, in the order they
    /// were first written.
    public static func files(in reply: String) -> [String] {
        var seen: Set<String> = []
        return find(in: reply).compactMap { image -> String? in
            guard case .file(let path) = place(ofImage: image.source), seen.insert(path).inserted else { return nil }
            return path
        }
    }

    /// The images written in one block of the parse, in the order they were written.
    ///
    /// An image the parse kept is a run carrying its source. One written as a link's words,
    /// `[![alt](source)](address)`, the parse keeps as the link alone — its alternative text on
    /// the link's run, its source nowhere — so that one is read back from the reply as
    /// written, at the place the parse says the run was written: a linked run written as
    /// `![…](…)` is an image, by where it stands and not by what it says, so the same text in
    /// code, or the same address on another link, is none. The link stays on its words.
    public static func images(in slice: AttributedSubstring, lines: [[UInt8]]) -> [Written] {
        var images: [Written] = []
        /// The image the runs being read belong to — one image styled into several runs is one
        /// image, its runs side by side with its source and its place — and its words so far.
        var open: (source: URL, place: AttributedString.MarkdownSourcePosition?, alt: String)?
        var linked: AttributedString.MarkdownSourcePosition?
        func close() {
            guard let image = open else { return }
            open = nil
            let alt = image.alt.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            images.append(Written(source: image.source.relativeString, alt: alt))
        }
        for run in slice.runs {
            let place = run.markdownSourcePosition
            if let source = run.imageURL {
                if open?.source != source || open?.place != place {
                    close()
                    open = (source, place, "")
                }
                open?.alt += String(slice[run.range].characters)
                continue
            }
            close()
            if run.link != nil, let place, place != linked, let written = written(at: place, in: lines),
               let image = image(writtenAs: written) {
                linked = place
                images.append(image)
            }
        }
        close()
        return images
    }

    /// The bytes of the reply at `place`, where that is within one line.
    private static func written(at place: AttributedString.MarkdownSourcePosition, in lines: [[UInt8]]) -> ArraySlice<UInt8>? {
        guard place.startLine == place.endLine, lines.indices.contains(place.startLine - 1) else { return nil }
        let line = lines[place.startLine - 1]
        guard place.startColumn >= 1, place.endColumn <= line.count, place.startColumn <= place.endColumn else { return nil }
        return line[(place.startColumn - 1)..<place.endColumn]
    }

    /// The image `written` is, when it is one: `![alt](source)` or `![alt](<source>)`, with a
    /// title or without, and whatever words follow it. A source not in angle brackets may hold
    /// parentheses that balance, as CommonMark has it: `charts/plot(1).png` is one source.
    private static func image(writtenAs written: ArraySlice<UInt8>) -> Written? {
        guard written.starts(with: Array("![".utf8)) else { return nil }
        let text = String(decoding: written.dropFirst(2), as: UTF8.self)
        guard let close = text.range(of: "](") else { return nil }
        let alt = String(text[..<close.lowerBound])
        var rest = text[close.upperBound...].drop(while: { $0 == " " || $0 == "\t" })
        let source: Substring
        if rest.first == "<" {
            rest = rest.dropFirst()
            guard let end = rest.firstIndex(of: ">") else { return nil }
            source = rest[..<end]
        } else {
            var open = 0
            source = rest.prefix(while: { character in
                if character == "(" { open += 1 }
                if character == ")" { open -= 1 }
                return open >= 0 && character != " " && character != "\t"
            })
        }
        guard !source.isEmpty else { return nil }
        return Written(source: source.replacingOccurrences(of: " ", with: "%20"),
                       alt: alt.trimmingCharacters(in: .whitespaces))
    }

    /// Where an image's source says its bytes are.
    public enum Place: Equatable, Sendable {
        /// A file, by the path the reply wrote, absolute or from the writer's home, which only
        /// the device that wrote the reply can resolve.
        case file(String)
        /// A web address, which is never fetched: its picture is not drawn, and the address is
        /// offered as a link.
        case web(URL)
        /// Neither: nothing at all, or nothing a path can be.
        case neither
    }

    /// Where the image a reply names by `source` is: a web address — `http` or `https` with a
    /// host — which is recognised and not fetched, or else a path, as the reply wrote it with
    /// its percent escapes read. Nothing else is an address here: a name with a colon in it is
    /// a name, and a path is not judged — whether there is a file at it, and whether it may be
    /// read, is the reader's own answer.
    public static func place(ofImage source: String) -> Place {
        let source = source.trimmingCharacters(in: .whitespaces)
        if let url = URL(string: source), opens(url) { return .web(url) }
        let path = source.removingPercentEncoding ?? source
        guard !path.isEmpty, path.utf8.count <= pathLimit, !path.unicodeScalars.contains(where: { $0.value == 0 }) else {
            return .neither
        }
        return .file(path)
    }

    /// The longest a path may be, in bytes: the most a path is on the guest's filesystems.
    public static let pathLimit = 4096

    /// Whether a link is one a tap may follow: a web address, `http` or `https` with a host. Any
    /// other scheme — the app's own, another app's, `file`, `tel`, `javascript` — would hand a
    /// reply's words a way into something other than a browser, so its run is words alone.
    public static func opens(_ link: URL) -> Bool {
        guard let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        return link.host().map { !$0.isEmpty } == true
    }

    /// The record a hub's reply carries the picture of `path` in, beside the reply whose nonce is
    /// `nonce`: `reply-image/<nonce>-<the first 16 hex digits of the path's SHA-256>`. The path is
    /// the one `place(ofImage:)` reads, so the hub that saves and the phone that fetches name the
    /// same record; two images of one reply have two, and a save made again lands on the same one.
    public static func recordID(nonce: String, path: String) -> RecordID {
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return RecordID(prefix + nonce + "-" + digest)
    }

    /// What every reply picture's record name begins with, and nothing else's.
    public static let prefix = "reply-image/"
}
