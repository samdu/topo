import Foundation
import TopoUserland

/// Where a preview's pictures and a Thing's (`ThingCamera`) go: `previews/` in the guest's home, through `HomeFile`, each under
/// a name never used before, `<UTC to the second>-<slot>-<surface>-<8 random hex>.png`, never over
/// a file already there (a name taken is drawn again). The folder is the guest's as much as the
/// app's, so only names of that pattern are ever taken away, one at a time with no link followed:
/// those over `lasts` old at each preview, and every one when the login ends.
enum PreviewFiles {
    static let folder = "previews"
    static let guestHome = ClaudeLauncher.home
    /// How long a picture is kept.
    static let lasts: TimeInterval = 7 * 24 * 60 * 60
    /// How many names a picture is offered before the write is given up.
    static let tries = 4

    /// The name of a picture drawn at `date` of `surface` in `slot`, marked `mark`.
    static func name(at date: Date, slot: String, surface: String, mark: String) -> String {
        "\(date.formatted(stamp))-\(slot)-\(surface)-\(mark).png"
    }

    /// Eight random hex digits.
    static func randomMark() -> String {
        String(format: "%08x", UInt32.random(in: .min ... .max))
    }

    /// Whether `name` is one `name(at:…)` makes: nothing else in the folder is the app's.
    static func isOurs(_ name: String) -> Bool {
        guard name.hasSuffix(".png") else { return false }
        let stem = Array(name.utf8.dropLast(4))
        // The stamp and its hyphen, then the slot, a hyphen, the surface, a hyphen and the mark.
        guard stem.count > 16 + 1 + 1 + 1 + 9, stem[16] == UInt8(ascii: "-"), stem[stem.count - 9] == UInt8(ascii: "-") else { return false }
        let digits = Set("0123456789".utf8), hex = Set("0123456789abcdef".utf8)
        let stamp = stem[0..<16]
        for (index, byte) in stamp.enumerated() {
            switch index {
            case 8: guard byte == UInt8(ascii: "T") else { return false }
            case 15: guard byte == UInt8(ascii: "Z") else { return false }
            default: guard digits.contains(byte) else { return false }
            }
        }
        guard stem[(stem.count - 8)...].allSatisfy(hex.contains) else { return false }
        let middle = String(decoding: stem[17..<(stem.count - 9)], as: UTF8.self)
        guard let cut = middle.lastIndex(of: "-") else { return false }
        let surface = middle[middle.index(after: cut)...]
        return WidgetDocument.isSlot(String(middle[..<cut])) && (1...40).contains(surface.count)
            && surface.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) && $0.isASCII }
    }

    private static let stamp = Date.ISO8601FormatStyle(dateSeparator: .omitted, dateTimeSeparator: .standard,
                                                       timeSeparator: .omitted, timeZone: .gmt)

    /// Writes each picture under a fresh name, in order, and answers their paths in the guest.
    /// A picture that cannot be written takes away those this call wrote before it, and throws.
    static func write(_ pictures: [(surface: String, png: Data)], slot: String, at date: Date, under home: URL,
                      mark: () -> String = randomMark,
                      create: (Data, String, URL) throws -> HomeFile.Outcome = { try HomeFile.create($0, named: $1, in: [folder], under: $2) }) throws -> [String] {
        var written: [String] = []
        do {
            for picture in pictures {
                var made: String?
                for _ in 0..<tries {
                    let name = name(at: date, slot: slot, surface: picture.surface, mark: mark())
                    if try create(picture.png, name, home) == .created { made = name; break }
                }
                guard let made else { throw ToolFailure("no fresh name for the \(picture.surface) picture in \(guestHome)/\(folder)") }
                written.append(made)
            }
        } catch {
            for name in written { HomeFile.remove(named: name, in: [folder], under: home) }
            throw error
        }
        return written.map { "\(guestHome)/\(folder)/\($0)" }
    }

    /// Whether `name` is the hidden file `HomeFile.create` writes a picture into before it links
    /// it under its own name, which an app killed in between leaves behind.
    static func isPart(_ name: String) -> Bool {
        guard name.hasPrefix("."), name.hasSuffix(".part") else { return false }
        return UUID(uuidString: String(name.dropFirst().dropLast(5))) != nil
    }

    /// How old a write's hidden file is before it is taken for one left behind.
    static let partLasts: TimeInterval = 60

    /// Takes away the pictures over `age` old, and only them, and a write's hidden files left
    /// behind.
    static func sweep(under home: URL, olderThan age: TimeInterval = lasts) {
        HomeFile.remove(in: [folder], under: home, olderThan: age, where: isOurs)
        HomeFile.remove(in: [folder], under: home, olderThan: min(age, partLasts), where: isPart)
    }

    /// Takes away every picture a preview made.
    static func forget(under home: URL) {
        sweep(under: home, olderThan: -1)
    }

    /// Takes the pictures away when `login` ends.
    @MainActor static func follow(_ login: LoginLife, home: @escaping @Sendable () -> URL) {
        login.onEnd { forget(under: home()) }
    }
}
