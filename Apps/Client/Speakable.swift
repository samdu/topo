import Foundation

/// A reply as the voice reads it: the same words the transcript draws, with what cannot be said
/// said the way a person would say it, and the markup that cannot be heard left out. The transcript
/// is never drawn from this; it is what `Speaker.speak` hands the voice.
///
/// The source is cut by the transcript's own parse (`Markdown.blocks`), so the voice reads the
/// words the screen shows and nothing of the syntax around them: emphasis, headings' `#` and list
/// markers are gone before anything here sees the text, and a link whose words are not its
/// address is read as its words. What is here is what the parse leaves that a voice cannot read:
///
/// - A fenced or indented code block is "See code block N.", N its number in the reply, which is
///   the caption the transcript draws over it (`Markdown.Block.codeNumber`): a voice reading
///   code out is noise, and the number is how the listener finds the block on the screen. It is
///   a line of its own, so it is a sentence of its own, and the speaker cues the block as it
///   begins (`Line.codeBlock`, `Speaker.cue`). Which line stands for a block is carried with the
///   line, never read back from its words: a paragraph that happens to say "See code block 1."
///   is prose.
/// - A table is "A table with N rows.", N not counting the header: its cells read one after
///   another in a line are a list of words nobody can follow.
/// - An image is "An image: " and its alternative text, or "An image." when it has none: a line
///   of its own, after the block it was written in, as the transcript draws it.
/// - A rule is nothing.
/// - A link whose words are its own address — a bare URL — is "a link to" its host, said as a
///   name is: `https://example.com/a?b=c` is "a link to example dot com". An address read out
///   is noise, and the host is what a listener would have kept of it.
/// - In the words of every other block, a URL the parse did not link (one inside code, or with
///   a scheme a tap does not follow) or an address is left exactly as written: it is found
///   first and no rule below runs inside it.
/// - Inline code is a literal, so its punctuation is said wherever it is, with no judgement of what
///   it names: every `/` "slash", every `.` with no space after it "dot" (`./look.json` "dot slash
///   look dot json", `x.c` "x dot c"), every `~` "tilde"; a run of five digits or more in it is
///   said as a code, a digit at a time, whatever follows the backticks (`` `25000` feet ``).
/// - Outside backticks, a file name or a path is read with its punctuation said: `look.json` "look
///   dot json", `/home/topo` "slash home slash topo", `~/.claude` "tilde slash dot claude",
///   `Apps/Client` "Apps slash Client", while `e.g.`, `3.5` and `and/or` are left as written. A
///   capitalised name of five letters or more (`CLAUDE.md`, `README.md`) is a word shouted, and
///   is read as the word; a shorter one is left as it is written, since it is more likely an
///   initialism the voice should spell.
///
/// - An amount with a minor part in dollars, pounds or euros is said as a price is: "4 pounds
///   fifty" for `£4.50`, "4 dollars oh five", "4 dollars" for `$4.00`, "50 cents" for `$0.50`,
///   since Phonon names the minor unit itself and calls pence cents; a whole amount is left as
///   written.
/// - A bare run of five digits or more is a code and is said a digit at a time in words, since
///   Phonon reads one of five or six as a quantity; one that is part of an amount, a decimal, a
///   measure, a quantity with commas, a name or a path is left as written, and so is a run of four
///   or fewer. A measure of seven digits or more is given its thousands' commas (`4,294,967,296 bytes`),
///   since Phonon spells a run that long out whatever follows it.
/// - Two numbers joined by an en dash, the second the greater and either of five digits or more
///   with no commas, are said with "to" between them (`12000–15000 steps`), since Phonon runs them
///   together.
/// - A phone number, as `NSDataDetector` finds one, is said first: a digit at a time in words,
///   each group of it a pause, a leading `+` "plus", since Phonon reads four to six digits as a
///   quantity. Only the number a match opens with is said so; an extension the detector takes
///   with it is left as written, a number running into letters is left whole, two groups joined
///   by a hyphen alone (`555-0132`, `300-1200`, a range as often as not) are left to Phonon, and a
///   run with no group and no `+` is left to the code rule.
///
/// Phonon then normalises what is left as English (`Language.english`): numbers, amounts, dates,
/// emails and the symbols between them are said as words. None of the above is done there.
enum Speakable {
    /// One line of the spoken text, and the code block it stands for when it stands for one.
    struct Line: Equatable, Sendable {
        var text: String
        var codeBlock: Int?
    }

    static func text(from markdown: String) -> String {
        lines(from: markdown).map(\.text).joined(separator: "\n")
    }

    /// The spoken text a line at a time, each code block's line carrying the block's number.
    static func lines(from markdown: String) -> [Line] {
        var lines: [Line] = []
        for block in Markdown.blocks(markdown) {
            switch block.kind {
            case .code:
                lines.append(Line(text: block.codeNumber.map(line(forCodeBlock:)) ?? "See the code block.",
                                  codeBlock: block.codeNumber))
            case .table(_, let rows):
                lines.append(Line(text: "A table with \(rows.count) \(rows.count == 1 ? "row" : "rows")."))
            case .image(_, let alt):
                lines.append(Line(text: line(forImage: alt)))
            case .rule:
                continue
            case .paragraph, .heading, .item:
                lines.append(Line(text: words(block.text)))
            }
        }
        return lines.filter { !$0.text.allSatisfy(\.isWhitespace) }
    }

    /// What the voice says in code block `number`'s place, a line of its own.
    static func line(forCodeBlock number: Int) -> String { "See code block \(number)." }

    /// What the voice says in an image's place: that there is one, and its alternative text when
    /// it has any, said as a paragraph's words are.
    static func line(forImage alt: String) -> String {
        let said = words(AttributedString(alt)).replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !said.isEmpty else { return "An image." }
        return "An image: " + said + (said.last.map { ".!?".contains($0) } == true ? "" : ".")
    }

    /// A run of what could be a path or a file name: an optional leading `/` or `~/`, then names
    /// of word characters, dots and hyphens separated by slashes. Not where it would start inside
    /// something else — after a word, a slash, a dot, a colon or an `@` — so the middle of a URL,
    /// an address or `and/or` is never the start of one.
    private static let candidate = try! NSRegularExpression(
        pattern: #"(?<![\w/.~:@\-])(?:~?/)?[\w.\-]+(?:/[\w.\-]+)*/?"#)

    /// A name with an extension: a letter after every dot, so `3.5` and `v1.2` are not names.
    /// Before the first dot, two or more characters, or none (`.claude`), or one when the last
    /// extension is two or more (`a.py`): so `e.g.`, `i.e.` and `a.m.`, one letter either side,
    /// are not names.
    private static let dotted = try! NSRegularExpression(
        pattern: #"^(?:[\w\-]{2,}(?:\.[A-Za-z][\w\-]*)+|(?:\.[A-Za-z][\w\-]*)+|[\w\-](?:\.[A-Za-z][\w\-]*)*\.[A-Za-z][\w\-]+)$"#)

    /// A URL, with or without its scheme, or an address: left exactly as it is written.
    private static let address = try! NSRegularExpression(
        pattern: #"(?:[A-Za-z][A-Za-z0-9+.\-]*://|www\.)[^\s<>]+|[\w.+\-]+@[\w\-]+(?:\.[\w\-]+)+"#)

    /// The words of one block as they are said: inline code as a literal, everything else by the
    /// rules for bare text, and every URL and address in either left alone. Prose is said a line at
    /// a time, whole across its runs, so emphasis between a number and what follows it on its line
    /// (`**25000** feet`) does not change how the number is read; a line is never read by the
    /// line after it, since the voice says a line as soon as it ends (`Speaker.settled`). Runs of
    /// spaces the saying leaves are closed up, and each line trimmed.
    static func words(_ text: AttributedString) -> String {
        var out = ""
        var prose = ""
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let literal = run.inlinePresentationIntent?.contains(.code) == true
            let host = run.link.flatMap { host(of: $0, writtenAs: piece) }
            if host == nil && !literal {
                prose += piece
                continue
            }
            out += saidByLine(prose)
            prose = ""
            out += host.map { "a link to " + $0 } ?? outsideAddresses(piece, Self.literal)
        }
        out += saidByLine(prose)
        return out.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    /// Prose by the rules for bare text, a line at a time, at every break the voice cuts a line at.
    private static func saidByLine(_ prose: String) -> String {
        prose.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { outsideAddresses(String($0), Self.bare) }
            .joined(separator: "\n")
    }

    /// The host of a link whose words are the link itself, as it is said: without a leading
    /// `www.`, each dot "dot". Nil for a link whose words are anything else, which is read as
    /// its words.
    private static func host(of link: URL, writtenAs words: String) -> String? {
        let address = link.absoluteString
        guard words == address || "http://" + words == address || "https://" + words == address,
              var host = link.host(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host.replacingOccurrences(of: ".", with: " dot ")
    }

    /// `say` applied to what lies between the URLs and addresses in `text`, and never to them.
    private static func outsideAddresses(_ text: String, _ say: (String) -> String) -> String {
        let source = text as NSString
        var out = ""
        var last = 0
        for match in address.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += say(source.substring(with: NSRange(location: last, length: match.range.location - last)))
            out += source.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + say(source.substring(from: last))
    }

    /// Inline code: every slash, tilde, and dot followed by something, said.
    private static func literal(_ code: String) -> String {
        let characters = Array(codes(code))
        var out = ""
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            switch character {
            case "/": out += " slash "
            case "~": out += " tilde "
            case "." where next.map { !$0.isWhitespace } == true: out += " dot "
            default: out.append(character)
            }
        }
        return out
    }

    /// An amount with a minor part: `$`, `£` or `€`, the major amount (with or without thousands'
    /// commas), a point and exactly two digits, with no digit, letter or further point or comma
    /// and digit after them (`£4.505`, `$2.50m`), and no letter, `$` or dash against either end
    /// (`US$4.50`, `$4.50-$5.00`, which would read as "fifty-5").
    private static let amount = try! NSRegularExpression(
        pattern: #"(?<![\w$\-–—])([$£€])([0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)\.([0-9]{2})(?![[0-9]\p{L}\-–—]|[.,][0-9])"#)

    /// A currency's major unit, one and many, and its minor unit, one and many.
    private static let units: [String: (major: (String, String), minor: (String, String))] = [
        "$": (("dollar", "dollars"), ("cent", "cents")),
        "£": (("pound", "pounds"), ("penny", "pence")),
        "€": (("euro", "euros"), ("cent", "cents")),
    ]

    /// An amount with a minor part said as a person says a price: the major unit, then the minor
    /// amount bare and in words — "4 pounds fifty", "4 dollars oh five", "4 dollars" for `$4.00` —
    /// and the minor unit only where there is no major amount to say ("50 cents"). Phonon's
    /// normaliser names the minor unit itself and names a pound's as cents ("four pounds and fifty
    /// cents"), and reads a bare figure after the unit as more than it is ("4 pounds 50" has a
    /// "point" after it), so the minor amount is written as words; a whole amount (`£4`, `£1,250`)
    /// it says rightly, so that is left as written.
    static func amounts(_ text: String) -> String {
        let source = text as NSString
        var out = ""
        var last = 0
        for match in amount.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            let unit = units[source.substring(with: match.range(at: 1))]!
            let major = source.substring(with: match.range(at: 2))
            let digits = source.substring(with: match.range(at: 3))
            let minor = Int(digits) ?? 0
            let majorSaid = "\(major.count >= 7 && !major.contains(",") && !major.hasPrefix("0") ? grouped(major) : major) \(major == "1" ? unit.major.0 : unit.major.1)"
            if major == "0" {
                out += "\(minor) \(minor == 1 ? unit.minor.0 : unit.minor.1)"
            } else if minor == 0 {
                out += majorSaid
            } else {
                out += majorSaid + " " + (minor < 10 ? "oh " : "") + spelled(minor)
            }
            last = match.range.location + match.range.length
        }
        return out + source.substring(from: last)
    }

    /// The platform's own reading of a phone number (`NSDataDetector`, `.phoneNumber`), so a
    /// number is told from a code, a quantity or a date as the system tells it everywhere else.
    private static let phoneDetector = try! NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

    /// Every phone number said as one: its digits one at a time as words, each run of them as
    /// written a group with a pause after it (a comma), and a leading `+` as "plus" —
    /// "+44 20 7946 0958" is "plus four four, two zero, seven nine four six, zero nine five eight".
    /// Phonon reads a run of four to six digits as a quantity ("482 thousand 913"), and digits
    /// written apart each with a pause of its own, which loses the grouping; written as words,
    /// it reads them as a person reads a number out. What of a match is said so is `phoneNumber`'s
    /// to judge: the number it opens with, and nothing the detector takes beyond it.
    static func phoneNumbers(_ text: String) -> String {
        let source = text as NSString
        var out = ""
        var last = 0
        for match in phoneDetector.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            out += phoneNumber(source.substring(with: match.range))
            last = match.range.location + match.range.length
        }
        return out + source.substring(from: last)
    }

    /// A bare run of five digits or more: a code, a serial or a tracking number, read a digit at
    /// a time. Not one that is part of something else — after a letter, a digit, a currency sign,
    /// a point, a comma, a slash, a colon, a hyphen, an `@`, a `#`, or a query's `?`, `=` or `&`; before a letter, `%`, a unit,
    /// or a point, a comma, a slash, a colon or a hyphen with more after it — so an amount, a
    /// decimal, a measure, a quantity with its thousands' commas (`482,913`), and a name, a path or
    /// a date it is inside are left as written, and so is one followed, across any whitespace, by `%`, `°` or one of a fixed list of common units and counts
    /// (`25000 feet`, `86400 seconds`, `873000 people`); a reply hands it a line at a time
    /// (`words`), so there the unit is one on the number's line. Four digits or fewer are a year
    /// or a quantity.
    private static let code = try! NSRegularExpression(
        pattern: #"(?<![\w$£€.,/:@#=?&\-–—])[0-9]{5,}(?![\w]|\s*%|[.,/:\-–—]\S|\s*(?i:\#(measureUnits))\b|\s*°)"#)

    /// The units and counts a number before them is a measure of.
    private static let measureUnits = "km|m|cm|mm|kg|g|mg|mi|ft|lb|lbs|mph|kph|ms|kb|mb|gb|tb|mah|kw|kwh|w|v|hz|khz|mhz|ghz|px|dollars?|pounds?|euros?|cents?|pence|feet|foot|miles?|metres?|meters?|kilometres?|kilometers?|grams?|kilograms?|litres?|liters?|seconds?|minutes?|hours?|days?|weeks?|months?|years?|bytes?|users?|people|steps?|words?|calories|times|items?|rows?|lines?|files?|views?|points?|votes?"

    /// A measure of seven digits or more, written without commas: a run `code` leaves for its unit.
    private static let longMeasure = try! NSRegularExpression(
        pattern: #"(?<![\w$£€.,/:@#=?&\-–—])[1-9][0-9]{6,}(?=\s*%|\s*(?i:\#(measureUnits))\b|\s*°)"#)

    /// Every bare run of five digits or more said a digit at a time, as words ("four eight two
    /// nine one three"): Phonon reads one of five or six as a quantity ("482 thousand 913"). Phone
    /// numbers are found first (`phoneNumbers`), so their grouping is kept. A measure of seven digits
    /// or more, which Phonon would spell out, is given its commas, which it reads as a quantity.
    static func codes(_ text: String) -> String {
        replacing(longMeasure, in: replacing(code, in: text) { run in
            run.compactMap { $0.wholeNumberValue.map { digitWords[$0] } }.joined(separator: " ")
        }) { run in
            grouped(run)
        }
    }

    /// A run of digits with its thousands' commas.
    private static func grouped(_ run: String) -> String {
        let head = run.count % 3
        let groups = stride(from: head, to: run.count, by: 3).map { run.dropFirst($0).prefix(3) }
        return ((head > 0 ? [run.prefix(head)] : []) + groups).joined(separator: ",")
    }

    /// Two numbers joined by an en dash, either of them five digits or more, neither with commas or
    /// a leading zero, and no unit against the second.
    private static let longRange = try! NSRegularExpression(
        pattern: #"(?<![\w.,/:@#=?&\-–—])(?=[0-9]*–?[0-9]{5})[1-9][0-9]*–[1-9][0-9]*(?![\w\-–—]|[.,/:][0-9])"#)

    /// Such a range said as one, "12000 to 15000 steps": Phonon runs its two numbers together. One
    /// whose second number is not the greater is no range, and is left as written. A
    /// number of seven digits or more in it is given its commas, as a measure of that length is.
    static func ranges(_ text: String) -> String {
        replacing(longRange, in: text) { range in
            let ends = range.split(separator: "–")
            guard let from = Int(ends[0]), let to = Int(ends[1]), from < to else { return range }
            return ends.map { $0.count >= 7 ? grouped(String($0)) : String($0) }.joined(separator: " to ")
        }
    }

    /// `text` with each of the pattern's matches as `said` gives it.
    private static func replacing(_ pattern: NSRegularExpression, in text: String, _ said: (String) -> String) -> String {
        let source = text as NSString
        var out = ""
        var last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            out += said(source.substring(with: match.range))
            last = match.range.location + match.range.length
        }
        return out + source.substring(from: last)
    }

    /// One phone number as it is said: each digit a word, each group of digits as written
    /// followed by a comma, "plus" ahead of the first group for a leading `+`. Only the number the
    /// match opens with is said so — its ASCII digits, spaces and `+ - ( ) .`, up to a sentence's
    /// end — and only where a space or the match's end follows it: what the detector takes beyond
    /// that (an extension's "ext. 89") is left as written, and so is the whole of a match whose
    /// number runs into anything else (a vanity number's letters, a digit of another script). So a
    /// number reads alike in a reply still being written, cut at a sentence's end
    /// (`Speaker.settled`), and in the whole of it. A run of digits with no group and no `+` is
    /// left to `codes`, which knows a measure or an amount from a code, and two groups joined by a
    /// hyphen alone are left to Phonon.
    private static func phoneNumber(_ written: String) -> String {
        let allowed: (Character) -> Bool = { ("0"..."9").contains($0) || " +-().".contains($0) }
        var end = written.startIndex
        while end < written.endIndex, allowed(written[end]),
              !(written[end] == "." && written.index(after: end) < written.endIndex
                && written[written.index(after: end)].isWhitespace) {
            end = written.index(after: end)
        }
        while end > written.startIndex, !written[written.index(before: end)].isNumber,
              written[written.index(before: end)] != ")" {
            end = written.index(before: end)
        }
        let number = written[..<end], rest = written[end...]
        guard number.contains(where: \.isNumber), rest.first.map({ $0.isWhitespace }) ?? true else { return written }
        let groups = number.split(whereSeparator: { !("0"..."9").contains($0) })
        let plus = number.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        guard groups.count > 1 || plus else { return written }
        // Two groups joined by a hyphen alone is a range as often as a local number (`300-1200`,
        // `150-2000`, which the detector takes), and Phonon reads it as written as one ("300 to
        // 1,200") and the number's digits as a person reads them out.
        if !plus, groups.count == 2, number.allSatisfy({ ("0"..."9").contains($0) || $0 == "-" }) { return written }
        let said = groups.map { $0.compactMap { $0.wholeNumberValue.map { digitWords[$0] } }.joined(separator: " ") }
        return (plus ? "plus " : "") + said.joined(separator: ", ") + rest
    }

    private static let digitWords = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]

    /// The whole numbers from 0 to 99 in English words, as the platform spells them ("fifty-six"),
    /// made once.
    private static let spelledNumbers: [String] = {
        let format = NumberFormatter()
        format.numberStyle = .spellOut
        format.locale = Locale(identifier: "en_US")
        return (0..<100).map { format.string(from: NSNumber(value: $0)) ?? String($0) }
    }()

    private static func spelled(_ number: Int) -> String {
        spelledNumbers.indices.contains(number) ? spelledNumbers[number] : String(number)
    }

    /// Bare text: every path and file name in it read aloud, every phone number, code, long measure,
    /// long range and amount with a minor part said as a person says one, and nothing else touched.
    private static func bare(_ text: String) -> String {
        let text = amounts(ranges(codes(phoneNumbers(text))))
        let source = text as NSString
        var out = ""
        var last = 0
        for match in candidate.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            out += spoken(source.substring(with: match.range))
            last = match.range.location + match.range.length
        }
        out += source.substring(from: last)
        return out
    }

    /// One candidate said aloud, or as it is when it is neither a path nor a file name. A full
    /// stop or an ellipsis at its end is the sentence's, and stays.
    private static func spoken(_ candidate: String) -> String {
        var body = Substring(candidate)
        var stop = ""
        while body.hasSuffix(".") {
            body.removeLast()
            stop += "."
        }
        if body.count > 1, body.hasSuffix("/") { body.removeLast() }
        let segments = body.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let isPath = body.hasPrefix("/") || body.hasPrefix("~/")
        guard let name = segments.last, isPath || isDotted(name) || isDirectory(segments) else {
            return candidate
        }
        let said = segments.map { segment -> String in
            if segment == "~" { return "tilde" }
            return isDotted(segment) ? file(segment) : segment
        }
        return said.joined(separator: " slash ").trimmingCharacters(in: .whitespaces) + stop
    }

    /// A relative path with no file at its end, told from `and/or`, `he/she`, `A/B`, `TCP/IP` and
    /// `1/2` by the shape of its names: every one a capitalised word (`Apps/Client`), or any one
    /// in CamelCase (`Packages/TopoCore`) or with an underscore (`src/my_module`), and none of
    /// them a number.
    private static func isDirectory(_ segments: [String]) -> Bool {
        guard segments.count >= 2, segments.allSatisfy({ !$0.isEmpty && !$0.allSatisfy(\.isNumber) }) else {
            return false
        }
        let capitalised = segments.allSatisfy { segment in
            segment.first?.isUppercase == true && segment.dropFirst().contains(where: \.isLowercase)
        }
        let camel = segments.contains { segment in
            zip(segment, segment.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        }
        return capitalised || camel || segments.contains { $0.contains("_") }
    }

    private static func isDotted(_ segment: String) -> Bool {
        dotted.firstMatch(in: segment, range: NSRange(location: 0, length: (segment as NSString).length)) != nil
    }

    /// `look.json` "look dot json", `.claude` "dot claude", `CLAUDE.md` "claude dot md".
    private static func file(_ name: String) -> String {
        let parts = name.split(separator: ".").map { part in
            let letters = part.filter(\.isLetter)
            let shouted = letters.count >= 5 && letters.allSatisfy(\.isUppercase)
            return shouted ? part.lowercased() : String(part)
        }
        return (name.hasPrefix(".") ? "dot " : "") + parts.joined(separator: " dot ")
    }
}
