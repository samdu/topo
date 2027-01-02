import Foundation

/// Hides the person's keys and tokens in what Claude Code wrote, before it is kept or sent anywhere:
/// each value the app holds however it is written, and every credential of a known form.
public enum SecretHiding {
    /// Hides each of `secrets` wherever it is, and then every credential of a known form. A shell takes
    /// the line's end off one, so it is looked for without; and one of several lines is hidden by each
    /// long one too, which is how a file it is part of has it, but for a file too long to be keys.
    public static func hiding(_ secrets: [String]) -> @Sendable (String) -> String {
        // One too short to be a key would take words with it.
        let secrets = Set(secrets.flatMap { secret in
            let lines = secret.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            return [secret, secret.trimmingCharacters(in: .whitespacesAndNewlines)]
                + (lines.count > 200 ? [] : lines.filter { $0.count >= 16 && Set($0).count >= 5 })
        }.filter { $0.count >= 6 })
        // An address can write a space as a plus, and a letter with its accent apart is the same letter.
        let written = Set(secrets.flatMap { [$0, $0.precomposedStringWithCanonicalMapping, $0.decomposedStringWithCanonicalMapping] }
            .flatMap { [$0, $0.replacingOccurrences(of: " ", with: "+")] }.map { Array($0.utf8) })
        let encoded = Set(secrets.flatMap(encodings))
        return { text in redacted(without(written, encoded: encoded, in: text)) }
    }

    /// What base64 makes of `secret` whatever it is encoded with: the letters that are its alone, at each
    /// of the three places in a group of three bytes it can begin, in the alphabet of an address too.
    static func encodings(of secret: String) -> [[UInt8]] {
        let bytes = Data(secret.utf8)
        return (0..<3).flatMap { before -> [[UInt8]] in
            let letters = Array((Data(count: before) + bytes).base64EncodedString().utf8)
            let own = String(decoding: letters[((before * 8 + 5) / 6)..<((before + bytes.count) * 8 / 6)], as: UTF8.self)
            return Set([own, own.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")]).map { Array($0.utf8) }
        }
    }

    /// Some text as it reads once what wrote it is undone, and where in the text each of its bytes is
    /// written. What is found in it is found however each letter was written, and not by guessing at how.
    private struct Reading {
        var bytes: [UInt8] = []
        /// One more than there are bytes: the last is the text's end.
        var places: [Int] = []

        init(_ text: String) {
            bytes = Array(text.utf8)
            places = Array(0...bytes.count)
        }

        /// `other` with each of what `undo` finds in place of what it was written as. Nil when it finds none.
        private init?(_ other: Reading, _ mark: UInt8, undo: (ArraySlice<UInt8>) -> (bytes: [UInt8], length: Int)?) {
            guard other.bytes.contains(mark) else { return nil }
            bytes.reserveCapacity(other.bytes.count)
            places.reserveCapacity(other.places.count)
            var at = 0, found = false
            while at < other.bytes.count {
                if other.bytes[at] == mark, let one = undo(other.bytes[at...]) {
                    bytes += one.bytes
                    places += one.bytes.map { _ in other.places[at] }
                    at += one.length
                    found = true
                } else {
                    bytes.append(other.bytes[at])
                    places.append(other.places[at])
                    at += 1
                }
            }
            guard found else { return nil }
            places.append(other.places[at])
        }

        /// With each `%2F` of an address read, in either case.
        var fromAddress: Reading? {
            Reading(self, UInt8(ascii: "%")) { rest in Self.number(rest.dropFirst(), digits: 2).map { ([UInt8($0)], 3) } }
        }

        /// With each escape of a JSON string read.
        var fromString: Reading? {
            Reading(self, UInt8(ascii: "\\")) { rest in
                guard let letter = rest.dropFirst().first else { return nil }
                switch letter {
                case UInt8(ascii: "\""), UInt8(ascii: "\\"), UInt8(ascii: "/"): return ([letter], 2)
                case UInt8(ascii: "n"): return ([0x0A], 2)
                case UInt8(ascii: "t"): return ([0x09], 2)
                case UInt8(ascii: "r"): return ([0x0D], 2)
                case UInt8(ascii: "b"): return ([0x08], 2)
                case UInt8(ascii: "f"): return ([0x0C], 2)
                case UInt8(ascii: "u"):
                    guard let unit = Self.number(rest.dropFirst(2), digits: 4) else { return nil }
                    if let scalar = Unicode.Scalar(unit) { return (Array(String(scalar).utf8), 6) }
                    // Two together are one letter.
                    let second = rest.dropFirst(6)
                    guard second.starts(with: Array("\\u".utf8)), let low = Self.number(second.dropFirst(2), digits: 4),
                          (0xD800..<0xDC00).contains(unit), (0xDC00..<0xE000).contains(low),
                          let scalar = Unicode.Scalar(0x10000 + (unit - 0xD800) << 10 + (low - 0xDC00)) else { return nil }
                    return (Array(String(scalar).utf8), 12)
                default: return nil
                }
            }
        }

        private static func number(_ bytes: ArraySlice<UInt8>, digits: Int) -> UInt32? {
            let bytes = bytes.prefix(digits)
            guard bytes.count == digits else { return nil }
            var number: UInt32 = 0
            for byte in bytes {
                guard let digit = Character(Unicode.Scalar(byte)).hexDigitValue else { return nil }
                number = number * 16 + UInt32(digit)
            }
            return number
        }
    }

    /// `text` with each of `written` in it hidden, and each run of base64 that has one of `encoded` in it,
    /// broken into lines or not: as it is, and in a JSON string, an address, or one inside another.
    private static func without(_ written: Set<[UInt8]>, encoded: Set<[UInt8]>, in text: String) -> String {
        let plain = Reading(text)
        // What was written one way and then another is undone in every order, to the last. A text with more
        // in it than is worth undoing is left out whole, since what is under the rest was not looked for.
        var readings = [plain], undone = 0, size = 0
        while undone < readings.count {
            for one in [readings[undone].fromString, readings[undone].fromAddress].compactMap(\.self)
            where !readings.contains(where: { $0.bytes == one.bytes }) {
                size += one.bytes.count
                guard readings.count < 64, size <= 32 << 20 else { return "[redacted]" }
                readings.append(one)
            }
            undone += 1
        }
        var hidden: [Range<Int>] = []
        for reading in readings {
            let all = reading.bytes
            for one in written { hidden += found(one, in: all).map { reading.places[$0.lowerBound]..<reading.places[$0.upperBound] } }
            // With nothing between its words, and where each byte of that is.
            let solid = all.indices.filter { all[$0] > 0x20 }, joined = solid.map { all[$0] }
            for one in encoded {
                for run in found(one, in: joined) {
                    var (start, end) = (solid[run.lowerBound], solid[run.upperBound - 1] + 1)
                    // Not the letter of a line's end written out.
                    while start > 0, isLetter(all[start - 1]), !(start > 1 && all[start - 2] == UInt8(ascii: "\\")) { start -= 1 }
                    while end < all.count, isLetter(all[end]) { end += 1 }
                    hidden.append(reading.places[start]..<reading.places[end])
                }
            }
        }
        guard !hidden.isEmpty else { return text }
        var kept: [UInt8] = [], next = 0
        for range in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.upperBound > next {
            if range.lowerBound >= next {
                kept += plain.bytes[next..<range.lowerBound]
                kept += Array("[redacted]".utf8)
            }
            next = range.upperBound
        }
        return String(decoding: kept + plain.bytes[next...], as: UTF8.self)
    }

    /// Everywhere `one` is in `all`.
    private static func found(_ one: [UInt8], in all: [UInt8]) -> [Range<Int>] {
        guard !one.isEmpty else { return [] }
        return all.withUnsafeBytes { all in
            var found: [Range<Int>] = [], from = 0
            while let base = all.baseAddress, from + one.count <= all.count, let place = memmem(base + from, all.count - from, one, one.count) {
                let start = UnsafeRawPointer(place) - base
                from = start + one.count
                found.append(start..<from)
            }
            return found
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "+"), UInt8(ascii: "/"), UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "="): true
        default: false
        }
    }

    /// `text` with every credential a line of the guest's could hold hidden: an `sk-ant-` key, a `Bearer`
    /// value, the guest's token variable and the tool service's, a GitHub token, a 1Password
    /// service-account token, the usual forms of another service's key, and a private key.
    public static func redacted(_ text: String) -> String {
        var shown = text
        // Where a word starts, after an escape written out (`\n`, `%3D`) among other places.
        let starts = #"(?:(?<![A-Za-z0-9_])|(?<=\\[nrt])|(?<=%[0-9A-Fa-f]{2}))"#
        for (pattern, replacement) in [
            (#"sk-ant-[A-Za-z0-9_\-]+"#, "sk-ant-[redacted]"),
            (#"(?i)bearer\s+\S+"#, "Bearer [redacted]"),
            (#"(CLAUDE_CODE_OAUTH_TOKEN=)\S+"#, "$1[redacted]"),
            (#"(TOPO_TOOLS_TOKEN=)\S+"#, "$1[redacted]"),
            // As long as these are, they are hidden wherever they start; shorter, only where a word
            // does, or a name in someone's code (`highs_today`) would be cut.
            (#"(gh[pousr]_)[A-Za-z0-9]{20,}"#, "$1[redacted]"),
            (#"(github_pat_)[A-Za-z0-9_]{20,}"#, "$1[redacted]"),
            (starts + #"(gh[pousr]_|github_pat_)[A-Za-z0-9_]+"#, "$1[redacted]"),
            (#"ops_eyJ[A-Za-z0-9_\-.=]+"#, "ops_[redacted]"),
            (#"AKIA[0-9A-Z]{16}"#, "AKIA[redacted]"),
            (#"xox[abprs]-[A-Za-z0-9\-]+"#, "xox-[redacted]"),
            // All in lower case it is a name (`ops_total`): a token is base64.
            (starts + #"ops_(?![a-z_]+(?![A-Za-z0-9]))[A-Za-z0-9_\-.=]+"#, "ops_[redacted]"),
            (starts + #"sk-[A-Za-z0-9_\-]{20,}"#, "sk-[redacted]"),
            (#"(?i)(x-api-key[\\'"]*\s*[:=]\s*[\\'"]*)[^\s\\'"]+"#, "$1[redacted]"),
            // One cut short has no end line.
            (#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)"#, "[redacted private key]"),
        ] {
            shown = shown.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return shown
    }
}
