// The phone's `topo widget` and the hub's: one set of writes, so a slot is written, refused and
// said the same way on both (`WidgetTool`, `HubWidgetTool`). The watch and the television compile
// this folder too and link no tool service.
#if canImport(TopoTools) && (os(iOS) || os(macOS))
import Foundation
import ImageIO
import TopoCore
import TopoTools
import UniformTypeIdentifiers

/// What a control's `run` is judged to be when its slot is set: the tap judges it again in full.
/// Whether the call could be checked and whether a tap asks for unlock are apart: a sensitive call
/// with no reader, or a lock's target with no home loaded, is both unchecked and asks for unlock,
/// and is said as both.
struct WidgetRunVerdict: Equatable, Sendable {
    /// Why the call was kept without being read through its tool's reader; nil when it was.
    var unchecked: String?
    /// Why a tap asks for the phone to be unlocked before it runs; nil when it runs as tapped.
    var unlock: String?
    /// Why the call is refused, for being malformed; a refused call is neither of the others.
    var refused: String?

    static let ok = WidgetRunVerdict()
    static func unchecked(_ why: String, unlock: String? = nil) -> Self { Self(unchecked: why, unlock: unlock) }
    /// A call that is well formed and asks for the phone to be unlocked at the tap, and why.
    static func unlock(_ why: String) -> Self { Self(unlock: why) }
    static func refused(_ why: String) -> Self { Self(refused: why) }

    /// Both forms of a toggle's call as one: a refusal of either refuses it, and either's
    /// unchecked or unlock stands.
    func and(_ other: Self) -> Self {
        if refused != nil { return self }
        if other.refused != nil { return other }
        return Self(unchecked: unchecked ?? other.unchecked, unlock: unlock ?? other.unlock)
    }
}

/// `topo widget set`, `image` and `clear` over a `SurfaceStore`, this device's copy of the
/// person's slots: the judgement, the write and what is said of it. `expect` is told the slots
/// about to be written and what their records will be owed, before their files are, and `changed`
/// the slots written and what they owe once they are, which is where each caller owes the slots'
/// records (`SurfaceWrites`): a `set` the slot as a whole, an `image` that image alone, laid on the
/// record as it is, and a `clear` a clear.
///
/// The slots are the person's, whichever device wrote them, and the copy follows every record, so
/// the limit of `WidgetDocument.slotLimit` is counted over the person's slots, not this device's.
struct WidgetSlotEdits: Sendable {
    let store: SurfaceStore
    let expect: @Sendable (_ slots: [String], _ owed: SurfaceOwed) async throws -> Void
    let changed: @Sendable (_ slots: [String], _ owed: SurfaceOwed) async -> Void
    /// How a document's layout is checked as it is judged (docs/widgets.md, *The layout check*).
    let layout: LayoutCheck
    /// Told the slots `expect` was told of whose write was not made: each owes what it owed before,
    /// so the copy the write would have replaced is never sent.
    var unexpect: @Sendable (_ slots: [String]) async -> Void = { _ in }

    static let imageBytes = 512 * 1024
    /// Held while an image call judges a slot's images and writes one, so two image calls in this
    /// process cannot both pass against the images as they were before either wrote. Images a
    /// record brings from another device are written apart, and are not judged (#1021).
    private static let imageWrites = NSLock()
    static let imagePixels = 1024
    static let imageTypes: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier, UTType.heic.identifier]

    /// Why the mind may not write `slot`: `_default` is the app's, and no other name outside the
    /// pattern is one.
    static func refusal(slot: String) -> String? {
        WidgetDocument.isSlot(slot) ? nil : "\(slot) is not a slot: [a-z0-9-], at most 32 characters"
    }

    // MARK: Set

    /// How `judge` checks a document's layout: on the phone, laid out as the extension draws it
    /// (`WidgetFit`), what it finds said as `advice:` or refused (`LaidOut`), and nil said as
    /// unchecked; on a Mac, which does not draw the phone's widgets, asked of the phone, or said as
    /// unchecked with why; in a test of something else, not at all.
    enum LayoutCheck: Sendable {
        case check(@Sendable (_ document: WidgetDocument, _ slot: String) async -> LaidOut?)
        /// Asked of another device, which is given the document as the mind wrote it.
        case ask(@Sendable (_ slot: String, _ text: String) async -> DeviceAnswer)
        case unchecked(String)
        case skipped
    }

    /// Another device's answer to a layout check.
    enum Asked: Equatable, Sendable {
        case laidOut(LaidOut)
        /// Why there is none.
        case unchecked(String)

        /// Reads the phone's answer to `topo widget check`: its `LaidOut` where it made one.
        init(_ answer: DeviceAnswer) {
            switch answer {
            case .unasked(let why):
                self = .unchecked(why)
            case .answered(ToolReply.ok, let text):
                let found = try? JSONDecoder().decode(LaidOut.self, from: Data(text.utf8))
                self = found.map { .laidOut($0) } ?? .unchecked("the phone's answer could not be read")
            case .answered(ToolReply.usage, _):
                self = .unchecked("the phone's Topo is older than this Mac's and has no check to ask for")
            case .answered(_, let text):
                let said = text.split(separator: "\n").first.map(String.init) ?? "it said nothing"
                self = .unchecked("the phone did not check it: \(said.hasPrefix("topo: ") ? String(said.dropFirst(6)) : said)")
            }
        }

        /// Said after why a hub's `set` is unchecked.
        static let instead = "so what does not fit or draws nothing is not known; topo widget preview has the phone lay it out and say"
    }

    /// What a layout check found.
    struct LaidOut: Equatable, Codable, Sendable {
        /// What does not fit, a line each.
        var advice: [String] = []
        /// Each stretch of time in which a family draws nothing: the family, and the line that says so.
        var blank: [Blank] = []
        /// The trees the document wrote that draw nothing in any family that uses them, at any
        /// moment, as `set` names them: a widget placed from one would be an empty tile.
        var empty: [String] = []

        struct Blank: Equatable, Codable, Sendable {
            var family: String
            var line: String
        }
    }

    static let unlaid = "the phone could not lay it out"
    static let onAMac = "a Mac does not draw the phone's widgets, and this one has no phone to ask"

    /// A document as `set` judged it, before anything is written: the document as it would be kept
    /// (a refused `run` rewritten to open Topo, a sensitive one's `unlock` set), the reader's and
    /// the judge's notes, the runs left unchecked and the controls that ask for unlock.
    struct Judged {
        var document: WidgetDocument
        var notes: [String]
        var unchecked: [String]
        var advice: [String]
        var unlocks: [String]
        /// What the layout check said does not fit: `advice:` lines, or one `unchecked:` line.
        var layout: [String] = []
        /// The families it found to draw nothing at some moment, each with its `advice:` line.
        var blank: [LaidOut.Blank] = []
        /// The trees it found to draw nothing anywhere (`LaidOut.empty`).
        var empty: [String] = []

        /// Takes what a layout check found.
        mutating func take(_ found: LaidOut) {
            layout = found.advice.map { "advice: \($0)" }
            blank = found.blank.map { LaidOut.Blank(family: $0.family, line: "advice: \($0.line)") }
            empty = found.empty
        }

        /// Why `set` does not write the document: a tree of it draws nothing anywhere. A document
        /// with a poll is written, since what it draws is still to come.
        var refusal: String? {
            guard document.poll == nil, !empty.isEmpty else { return nil }
            return "\(empty.joined(separator: "; and ")), so a widget would be empty"
        }
    }

    /// A document's controls judged, a widget's or a Live Activity's: what to change in it and what
    /// to say of it.
    struct Runs {
        /// The controls whose run was refused, to open Topo instead, and those to ask for unlock.
        var opening: [String] = []
        var unlocking: [String] = []
        var notes: [String] = []
        var unchecked: [String] = []
        var unlocks: [String] = []

        static func judge(_ controls: [String: WidgetControl], by judge: (WidgetControl) async -> WidgetRunVerdict) async -> Runs {
            var runs = Runs()
            for control in controls.values.sorted(by: { $0.id < $1.id }) {
                var unlock = control.unlock ? (control.action.unlockReason ?? "the document asks for it") : nil
                let verdict = await judge(control)
                if let why = verdict.refused {
                    runs.notes.append("\(control.id): its run \(why); it opens Topo instead")
                    runs.opening.append(control.id)
                    unlock = nil
                } else {
                    if let why = verdict.unchecked { runs.unchecked.append("unchecked: \(control.id): \(why)") }
                    if let why = verdict.unlock {
                        unlock = why
                        runs.unlocking.append(control.id)
                    }
                }
                if let unlock { runs.unlocks.append("unlock: \(control.id): \(unlock); a tap on a locked phone asks for Face ID or the passcode first") }
            }
            return runs
        }
    }

    enum Judging {
        case judged(Judged)
        case answered(ToolReply)
    }

    /// `set`'s whole judging of `text` for `slot`, which writes nothing: the slot's name
    /// (`_default` refused), the slot limit counted over the person's slots, the reader, and each
    /// control's `run` judged by `judge`. The one judging of a set, so whatever else is made of a
    /// document from it is the document the set would keep.
    func judge(_ slot: String, _ text: String, judge: (WidgetControl) async -> WidgetRunVerdict) async -> Judging {
        if let refusal = Self.refusal(slot: slot) { return .answered(.refused("topo: \(refusal)\n")) }
        if !store.slots().contains(slot), store.slots().count >= WidgetDocument.slotLimit {
            return .answered(.refused("topo: there are \(WidgetDocument.slotLimit) slots already; clear one first\n"))
        }
        let reading = WidgetDocument.read(text, from: .mind)
        guard case .read = reading.state else {
            if case .unreadable(let why) = reading.state { return .answered(.usage("topo: the document \(why); nothing was written\n")) }
            return .answered(.usage("topo: the document could not be read; nothing was written\n"))
        }
        var document = reading.document
        var notes = reading.notes
        var advice = reading.advice.map { "advice: \($0)" }
        if let timeline = WidgetTimeline.advice(reading.document, now: Date()) { advice.append("advice: \(timeline)") }
        let runs = await Runs.judge(document.controls, by: judge)
        notes += runs.notes
        for id in runs.opening { document.setAction(.open, ofControl: id) }
        for id in runs.unlocking { document.setUnlock(ofControl: id) }
        var judged = Judged(document: document, notes: notes, unchecked: runs.unchecked, advice: advice, unlocks: runs.unlocks)
        switch layout {
        case .check(let check):
            if let found = await check(document, slot) { judged.take(found) } else { judged.layout = ["unchecked: layout: \(Self.unlaid)"] }
        case .ask(let ask):
            switch Asked(await ask(slot, text)) {
            case .laidOut(let found): judged.take(found)
            case .unchecked(let why): judged.layout = ["unchecked: layout: \(why), \(Asked.instead)"]
            }
        case .unchecked(let why): judged.layout = ["unchecked: layout: \(why)"]
        case .skipped: break
        }
        return .judged(judged)
    }

    /// Writes the slot's document, as `WidgetDocument.read` takes it from the mind, with each
    /// control's `run` judged by `judge` (a refused one opens Topo instead): the whole document,
    /// replacing whatever the slot held, whoever wrote it. A document with a tree that draws nothing
    /// in any family that uses it is not written (`Judged.refusal`). `poll`, `--poll` and `--every`, is the
    /// document's `poll`, read as the document's would be, over any the document names.
    func set(_ slot: String, _ text: String, poll: Poll? = nil, judge: (WidgetControl) async -> WidgetRunVerdict) async -> ToolReply {
        var judged: Judged
        switch await self.judge(slot, text, judge: judge) {
        case .answered(let reply): return reply
        case .judged(let done): judged = done
        }
        if let poll {
            if judged.document.poll != nil { judged.notes.append("poll is given by --poll, which stands over the document's") }
            let reader = WidgetReader(source: .mind)
            judged.document.poll = reader.poll(poll.field)
            judged.notes += reader.notes
        }
        if let refusal = judged.refusal {
            return .refused((["topo: \(refusal); nothing was written"] + judged.notes.map { "refused: \($0)" }).joined(separator: "\n") + "\n")
        }
        let (document, notes, unchecked, unlocks) = (judged.document, judged.notes, judged.unchecked, judged.unlocks)
        let advice = judged.advice + judged.layout + judged.blank.map(\.line)
        if let refused = await expecting([slot], .whole) { return refused }
        let revision: Int
        do {
            revision = try store.write(document, slot: slot)
        } catch {
            await unexpect([slot])
            return .failed("topo: the slot could not be written: \(error.localizedDescription)\n")
        }
        // The document is written, so its record is owed a save whatever happens to the notes.
        await changed([slot], .whole)
        do {
            try store.writeNotes(notes + unchecked + advice, slot: slot)
        } catch {
            return .failed("topo: the slot was written, its notes could not be: \(error.localizedDescription)\n")
        }
        var lines = ["set: \(slot), revision \(revision)"]
        lines += notes.map { "refused: \($0)" }
        lines += unchecked
        lines += advice
        lines += unlocks
        let said = lines.joined(separator: "\n") + "\n"
        return notes.isEmpty ? .ok(said) : .refused(said)
    }

    /// Tells `expect` of the write about to be made, and answers why it is not to be made: what the
    /// slots owe could not be kept, so a write made now could be lost to a relaunch, or the call
    /// was given up on meanwhile. Either way nothing is owed for it.
    private func expecting(_ slots: [String], _ owed: SurfaceOwed) async -> ToolReply? {
        do {
            try await expect(slots, owed)
        } catch {
            await unexpect(slots)
            return .failed("topo: what the slot owes iCloud could not be kept: \(error.localizedDescription); nothing was written\n")
        }
        // Checked after the hop, with nothing awaited between it and the write.
        guard !Task.isCancelled else {
            await unexpect(slots)
            return PhoneTool.late
        }
        return nil
    }

    // MARK: Poll

    /// A poll as `--poll URL [--every MINUTES]` gives it, read by the reader as the document's
    /// `poll` field is.
    struct Poll: Equatable, Sendable {
        var url: String
        var every: String?

        /// The field it stands for: `every` a number where it is one, so the reader judges it as
        /// it judges a document's, and the words given otherwise.
        var field: [String: Any] {
            var field: [String: Any] = ["url": url]
            if let every { field["every"] = Int(every).map { $0 as Any } ?? every }
            return field
        }
    }

    /// The calls that name a poll, read the same on every device that writes slots.
    enum Call: Equatable, Sendable {
        /// `set SLOT JSON [--poll URL [--every MINUTES]]`
        case set(slot: String, text: String, poll: Poll?)
        /// `poll SLOT URL [--every MINUTES]`, or `poll SLOT off` with a nil poll.
        case poll(slot: String, poll: Poll?)

        /// The call `arguments` make, or nil for one of neither shape. `--every` without a URL
        /// is neither.
        init?(_ arguments: [String]) {
            guard arguments.count >= 3 else { return nil }
            let slot = arguments[1]
            var rest = Array(arguments.dropFirst(3))
            var flags: [String: String] = [:]
            while rest.count >= 2, ["--poll", "--every"].contains(rest[0]), flags[rest[0]] == nil {
                flags[rest[0]] = rest[1]
                rest.removeFirst(2)
            }
            guard rest.isEmpty else { return nil }
            switch arguments[0] {
            case "set":
                guard flags["--every"] == nil || flags["--poll"] != nil else { return nil }
                self = .set(slot: slot, text: arguments[2], poll: flags["--poll"].map { Poll(url: $0, every: flags["--every"]) })
            case "poll":
                guard flags["--poll"] == nil else { return nil }
                if arguments[2] == "off" {
                    guard flags.isEmpty else { return nil }
                    self = .poll(slot: slot, poll: nil)
                } else {
                    self = .poll(slot: slot, poll: Poll(url: arguments[2], every: flags["--every"]))
                }
            default:
                return nil
            }
        }
    }

    /// Sets the slot's poll to `poll`, or takes it away with nil, laid on the slot's document as it
    /// is: that poll alone is owed, laid on the slot's record as it is when it is saved, so a write
    /// another device made meanwhile keeps everything else. The slot keeps its revision, since what
    /// changed is where its drawing comes from, not its design. The same poll the copy holds is
    /// owed again too, since the record may hold another device's since. A URL the reader refuses
    /// writes nothing (status 2); `every` outside its range is the bound, with a note (status 6).
    func poll(_ slot: String, _ poll: Poll?) async -> ToolReply {
        if let refusal = Self.refusal(slot: slot) { return .refused("topo: \(refusal)\n") }
        guard let reading = store.read(slot: slot) else { return .failed("topo: there is no slot \(slot); set it first\n") }
        guard reading.readable else { return .failed("topo: the slot \(slot) cannot be read just now; nothing was written\n") }
        var notes: [String] = []
        var next: WidgetPoll?
        if let poll {
            let reader = WidgetReader(source: .mind)
            next = reader.poll(poll.field)
            notes = reader.notes
            guard next != nil else {
                return .usage("topo: " + notes.joined(separator: "; ") + "; nothing was written\n")
            }
        }
        let said = (next.map { "poll: \(slot), \($0.url) every \($0.every) min" } ?? "poll: \(slot), off") + "\n"
            + notes.map { "refused: \($0)\n" }.joined()
        if let refused = await expecting([slot], .poll) { return refused }
        let set: Bool
        do {
            set = try store.setPoll(next, slot: slot)
        } catch {
            await unexpect([slot])
            return .failed("topo: the slot could not be written: \(error.localizedDescription)\n")
        }
        guard set else {
            await unexpect([slot])
            return .failed("topo: the slot \(slot) went while its poll was written; nothing was written\n")
        }
        await changed([slot], .poll)
        return notes.isEmpty ? .ok(said) : .refused(said)
    }

    // MARK: Clear

    /// Removes the slot, or every slot when nil.
    func clear(_ slot: String?) async -> ToolReply {
        let slots = slot.map { [$0] } ?? store.slots()
        if let slot {
            if let refusal = Self.refusal(slot: slot) { return .refused("topo: \(refusal)\n") }
            guard store.slots().contains(slot) else { return .failed("topo: there is no slot \(slot)\n") }
        }
        if let refused = await expecting(slots, .whole) { return refused }
        var failure: Error?
        for slot in slots {
            do {
                try store.remove(slot: slot)
            } catch {
                failure = error
                break
            }
        }
        // Every slot whose document is gone owes its record a clear, the ones removed before a
        // removal failed included, and one whose removal failed after its document went.
        let gone = slots.filter { !FileManager.default.fileExists(atPath: store.url(slot: $0).path) }
        await unexpect(slots.filter { !gone.contains($0) })
        await changed(gone, .clear)
        if let failure {
            return .failed("topo: \(failure.localizedDescription)\n" + (gone.isEmpty ? "" : "cleared: " + gone.joined(separator: ", ") + "\n"))
        }
        return .ok(slots.isEmpty ? "no slots to clear\n" : "cleared: " + slots.joined(separator: ", ") + "\n")
    }

    // MARK: Images

    struct ImageRefusal: Error { let text: String; init(_ text: String) { self.text = text } }

    /// Copies the image `png` makes into the slot under `name`: that image alone is owed, laid on
    /// the slot's record as it is when it is saved.
    func image(slot: String, name: String, png make: () throws -> Data) async -> ToolReply {
        func refused(_ why: String) -> ToolReply { .refused("topo: \(why); nothing was copied\n") }
        if let refusal = Self.refusal(slot: slot) { return refused(refusal) }
        guard WidgetDocument.isName(name) else { return refused("\(name) is not an image name: [a-z0-9-], at most 32 characters") }
        let existing = store.imageNames(slot: slot)
        guard existing.contains(name) || existing.count < WidgetDocument.imageLimit else {
            return refused("\(slot) holds \(WidgetDocument.imageLimit) images already")
        }
        let png: Data
        do {
            png = try make()
        } catch let refusal as ImageRefusal {
            return refused(refusal.text)
        } catch {
            return refused(error.localizedDescription)
        }
        if let refusal = Self.archiveRefusal(name: name, png: png.count, slot: slot, store: store) { return refused(refusal) }
        if let refused = await expecting([slot], .image(name)) { return refused }
        // Judged again with the write, under one lock: another call may have written the slot
        // while this one waited on `expecting`.
        let written: Result<String?, Error> = Self.imageWrites.withLock {
            let names = store.imageNames(slot: slot)
            if !names.contains(name), names.count >= WidgetDocument.imageLimit {
                return .success("\(slot) holds \(WidgetDocument.imageLimit) images already")
            }
            if let refusal = Self.archiveRefusal(name: name, png: png.count, slot: slot, store: store) { return .success(refusal) }
            return Result { try store.writeImage(png, slot: slot, name: name); return nil }
        }
        switch written {
        case .success(nil): break
        case .success(let refusal?):
            await unexpect([slot])
            return refused(refusal)
        case .failure(let error):
            await unexpect([slot])
            return .failed("topo: the image could not be written: \(error.localizedDescription)\n")
        }
        await changed([slot], .image(name))
        return .ok("image: \(slot)/\(name)\n")
    }

    /// Why an image kept as `png` bytes may not be the slot's `name`: with the slot's other images
    /// it comes to more than `WidgetArchive.imageBudget`. WidgetKit archives each image a widget
    /// draws once, at the bytes of the PNG kept, whatever the size it was given in.
    static func archiveRefusal(name: String, png: Int, slot: String, store: SurfaceStore) -> String? {
        let others = store.imageNames(slot: slot).filter { $0 != name }
            .reduce(0) { $0 + (store.imageData(slot: slot, name: $1)?.count ?? 0) }
        guard others + png > WidgetArchive.imageBudget else { return nil }
        let besides = others == 0 ? "" : ", and with the slot's other images (\(WidgetArchive.megabytes(others))) \(WidgetArchive.megabytes(others + png))"
        return "\(name) is kept as a PNG of \(WidgetArchive.megabytes(png))\(besides), past the \(WidgetArchive.megabytes(WidgetArchive.imageBudget)) a slot's images may come to: WidgetKit archives a widget's images in its timeline and draws a widget whose timeline passes \(WidgetArchive.megabytes(WidgetArchive.ceiling)) as a blank box. A smaller picture, or one with fewer colours (a photo's PNG is many times its JPEG), fits"
    }

    /// The image in the open file `file`, which `path` names, re-encoded as PNG: judged by its
    /// bytes, its type and its size before it is decoded. Takes the descriptor and closes it.
    static func png(file: Int32, path: String) throws -> Data {
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        var status = stat()
        guard fstat(file, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw ImageRefusal("\(path) is not a file") }
        guard status.st_size <= imageBytes else {
            throw ImageRefusal("\(path) is \(status.st_size / 1024) KB, over the \(imageBytes / 1024) KB an image may be")
        }
        let data = try handle.read(upToCount: imageBytes + 1) ?? Data()
        guard data.count <= imageBytes else { throw ImageRefusal("\(path) is over the \(imageBytes / 1024) KB an image may be") }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, imageTypes.contains(type) else {
            throw ImageRefusal("\(path) is not a PNG, JPEG or HEIC")
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
        guard width > 0, height > 0 else { throw ImageRefusal("\(path) holds no picture") }
        guard max(width, height) <= imagePixels else {
            throw ImageRefusal("\(path) is \(width)×\(height), over the \(imagePixels) px an image may be on its long side")
        }
        // Drawn upright: a camera's JPEG or HEIC stores its pixels as the sensor saw them and says
        // how to turn them (EXIF orientation), which a PNG has no field for, so the turn is made
        // here, at the image's own size.
        let upright: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(width, height),
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, upright as CFDictionary) else {
            throw ImageRefusal("\(path) holds no picture")
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw ImageRefusal("\(path) could not be re-encoded")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImageRefusal("\(path) could not be re-encoded") }
        return out as Data
    }

    // MARK: Reading

    /// A slot's line as the listing gives it, `behind` saying how its record is behind when it is,
    /// then what the reader said of it, one note a line, then its poll: the URL and the interval,
    /// and with `fetches` (the phone, whose widget extension fetches) how the last fetch went and
    /// what the reader said of the document it kept; without, that the result is the phone's.
    static func lines(slot: String, store: SurfaceStore, behind: String?, fetches: Bool = false, now: Date = Date()) -> [String] {
        let document = store.read(slot: slot)?.document ?? WidgetDocument()
        let families = WidgetFamilyName.allCases.filter { document.families[$0] != nil }.map(\.rawValue)
        var head = ["slot: \(slot)", "revision \(document.revision)", "families: " + families.joined(separator: ", ")]
        if let until = document.until { head.append("until \(ToolDates.write(until))") }
        let images = store.imageNames(slot: slot)
        if !images.isEmpty { head.append("images: " + images.joined(separator: ", ")) }
        if let behind { head.append("record behind: \(behind)") }
        var lines = [PhoneTool.line(head)] + store.notes(slot: slot).map { "  " + $0 }
        if let poll = document.poll {
            lines.append("  poll: \(poll.url) every \(poll.every) min")
            if fetches {
                lines.append("  " + pollState(slot: slot, poll: poll, store: store, now: now))
                lines += store.polledNotes(slot: slot).map { "  polled: " + $0 }
            } else {
                lines.append("  poll result unavailable: phone not reachable; topo --device iphone widget lists it")
            }
        }
        return lines
    }

    /// How a polled slot's last fetch went, as the phone keeps it: fetched and when, or why the
    /// last failed and whose drawing stands.
    static func pollState(slot: String, poll: WidgetPoll, store: SurfaceStore, now: Date) -> String {
        guard let record = store.polls()[slot] else { return "not fetched yet; drawing the set document" }
        let drawing = store.polled(slot: slot, url: poll.url).map { "drawing \(ToolDates.write($0.fetched))'s" } ?? "drawing the set document"
        if record.overtaken == true { return "not fetched since the poll was set; \(drawing)" }
        guard record.url == poll.url else { return "not fetched yet; \(drawing)" }
        switch record.result {
        case .some(SurfaceStore.PollRecord.ok):
            return "fetched \(ToolDates.write(record.attempted)): ok"
        case let why?:
            return "poll failed: \(why), \(drawing); tried \(ToolDates.write(record.attempted))"
        case nil where now.timeIntervalSince(record.attempted) < TimeInterval(WidgetPoll.deadline.components.seconds) + 2:
            return "fetching since \(ToolDates.write(record.attempted)); \(drawing)"
        case nil:
            return "poll failed: no answer, \(drawing); tried \(ToolDates.write(record.attempted))"
        }
    }

    // MARK: Usage

    /// What the usage says after its calls, the same on every device that writes slots.
    static let guide = """
    A SLOT is [a-z0-9-], at most 32 characters; at most \(WidgetDocument.slotLimit) slots. The person picks
    which slot a placed widget shows; one with none picked shows the default.
    Families: \(WidgetFamilyName.allCases.filter { $0 != .accessoryCorner }.map(\.rawValue).joined(separator: ", ")).
    A family missing falls back to "default" in the same document. accessoryInline takes one text and one glyph.
    systemExtraLarge is an iPad's alone, wide and short: 634.5×305.5 points on the smallest iPad, 860×412 on the largest.
    Without its own tree it draws "default", never systemLarge's. An iPad previews it and checks its layout at its own size;
    an iPhone only when the document gives it a tree, at the smallest iPad's size, which the caption or the advice says.
    An iPad draws slots only while it is the device signed in to Claude; any other iPad's widgets ask to sign in.
    Lock-screen families (the accessory ones) show on a locked phone.
    "private": true on a text, glyph, image, gauge, progress, shape, chart or stack marks its value the person's:
    where the system redacts a locked phone's widgets, which the person's settings decide (Allow Access When
    Locked), it is hidden and its labels and layout stay (a stack's mark covers what is in it; a chart is hidden
    whole, its axis labels kept). Marked or not, a lock-screen family may show it to whoever holds the phone.
    On a Home Screen family it hides only where the system draws that family locked; set says so on an advice: line.
    "accent": true on the same kinds marks the hero, for a watch: an accented watch face draws it in a colour of its own and
    the rest in another. A phone's tinted or clear Home Screen draws marked and unmarked in one colour, so there only
    size, weight, words and opacity set the hero apart, and two colours that mean different things read the same (set advises).
    Kinds: vstack, hstack, zstack, text, glyph, image, gauge, progress, shape, chart, topo, spacer, divider, button, toggle, link.
    A zstack lays its children over each other. A glyph is {"kind": "glyph", "symbol": an SF Symbol, "size": 8 to 64, "colour": …};
    a gauge {"kind": "gauge", "value": …, "min": …, "max": …, "label": "°C", "style": "circular"|"circularCapacity"|"linear",
    "colour": …}; a progress {"kind": "progress", "value": 0 to 1, "colour": …}, a bar.
    A progress's "mark": {"from": ISO 8601, "to": ISO 8601} draws a caret over the bar at how far through
    that window it is now, moving by itself every 5 minutes with no set: a usage bar's period, say. Its
    "thickness" (1 to 32 points) and "track" (the colour of the part not filled) style the bar; make the track
    see-through (#RRGGBBAA), since a tinted Home Screen draws every colour as one and tells them apart by opacity.
    A shape is {"kind": "shape", "shape": "capsule"|"rectangle", "colour": …, "width": …, "height": …, "corner": …}
    (0.5 to 400 points a side, a rectangle's corner 0 to 32), a highlight rectangle unless it says. A side given
    is fixed, so one larger than the family pushes what is beside it off the widget (a small one has about 138
    points across); one left out takes all the room there is, Topo's and an unsized image's included.
    An image is {"kind": "image", "name": …, "fit": "fit"|"fill", "corner": …, "width": …, "height": …}. With a
    "width" or "height" (0.5 to 400 points) it is drawn that size and fixed, as a glyph is; one side alone keeps
    the picture's proportions (a 3:1 logo given "height": 12 is 36 × 12). In an hstack aligned firstTextBaseline
    its box's bottom sits on the words' baseline (given both sides, "fit" may leave room under the picture in it).
    A side is fixed, as a shape's is, so a long logo wider than the family pushes what is beside it off
    the widget. With neither, it takes the room it is given and gives it up first.
    A text's "date" (ISO 8601) is drawn by its "dateStyle": relative, timer, time, date or minutes. minutes is
    the whole minutes until it, rounded down, a bare number counting down by itself with no set, then 0, or
    the text's "past" ("gone", say) once it has come. A number a text: three departures are three texts. The watch's Smart
    Stack card cannot count, and draws a time ahead as relative.
    A text's "clock" is the time now in a zone ("Europe/London", "America/Chicago", "UTC"), kept current by the system
    with no set, in its "format": HH:mm (the default), H:mm, h:mm a or h:mm, never seconds; its "text" goes before it
    ("London" draws "London 07:19"). A zone this system does not know is refused with a note naming it, and the text
    draws its words alone. On a watch on watchOS 10 a clock shows the time of the complication's last reload and does
    not keep time.
    A chart draws lines: "series": up to \(WidgetDocument.seriesLimit) of {"points": [[x, y], …], "colour", "width" (0.5 to 8), "dashed": true}, with
    "band": {"points": [[x, low, high], …], "colour"} shaded behind them, "markers": up to \(WidgetDocument.markLimit) of
    {"x", "y", "text", "side": "above"|"below", "colour"}, and "x" and "y": {"min", "max", "labels": [{"at", "text"}], "ticks"}.
    "ticks": true draws a short tick at each label, between it and the plot, with no axis line; a number is the tick's length (\(Int(WidgetDocument.tickLengths.lowerBound)) to \(Int(WidgetDocument.tickLengths.upperBound)) points).
    x and y are plain numbers within a billion of 0 (an hour, a degree; not seconds since 1970), at most \(WidgetDocument.pointLimit) points a line; a range left out is the points' own.
    The x axis holds the band and markers too, so either reaching past the lines' ends, or an x "min" or "max" past them, leaves the lines short of the plot's sides; set says so on an advice: line, with the lines' range, and takes the chart as written.
    A marker's or a label's text is at most \(WidgetDocument.markTextLimit) characters, and a label wider than its room (an x label the plot's width, a y label four tenths of the chart's, less its tick) is cut short.
    A marker's words need about 14 points past its dot, so give y a "max" above the highest one's, and a "min" below the lowest one's that is "below". A chart shares the
    room with what is beside it, words included, which may wrap or be cut: give it a row of its own. It has no height of
    its own and takes what the rows above and below it leave, so a column of fixed rows can leave its words too little room to stand apart.
    A slot polls a URL with --poll URL on set, or topo widget poll SLOT URL: the phone's widget extension
    fetches the document there (a plain https GET, no secret in the URL), reads it as set does and draws it,
    asking again every --every minutes (\(WidgetPoll.minutes.lowerBound) to \(WidgetPoll.minutes.upperBound), \(WidgetPoll.everyDefault) if not given), a request iOS grants within its budget.
    A fetch that fails keeps the last document fetched, or the set one; the listing says why. A polled
    document has no controls, images, tap, until, relevant or timeline: the set document's tap and until stand, and its steps
    only where its own tree is drawn (before the first fetch, or for a family the fetched one lacks).
    A host on the tailnet answers only while Tailscale is up on the phone. topo widget poll SLOT off stops it.
    Budgets: \(WidgetDocument.byteLimit / 1024) KB a document, \(WidgetDocument.nodeLimit) nodes, depth \(WidgetDocument.depthLimit), \(WidgetDocument.controlLimit) controls a family,
    text \(WidgetDocument.textLimit) characters (\(WidgetDocument.accessoryTextLimit) on a lock-screen family), \(WidgetArchive.megabytes(WidgetArchive.imageBudget)) of kept PNGs a slot,
    and a family's timeline archive, estimated, \(WidgetArchive.megabytes(WidgetArchive.budget)): WidgetKit draws past \(WidgetArchive.megabytes(WidgetArchive.ceiling)) a blank box. A mark or a
    minutes text has the tree counted at \(WidgetArchive.entryLimit) entries, and each step one more up to \(WidgetArchive.entryLimit), each drawn whole, so gauges (the heaviest node), chart lines and words beside
    one count that many times over, a node a step changes at its heaviest; what passes is cut with a note.
    A document changes itself through the day with "timeline": up to \(WidgetDocument.stepLimit) steps {"at": ISO 8601, "set": {"ID": {fields}}}, at least
    \(Int(WidgetDocument.stepSpacing / 60)) minutes apart and before "until", a step that neither scores nor sets anything on the tree as written taking no place. From its "at" a step sets fields of each node whose "id" it names, read as that node's own
    over the node as read, a field refused or clamped there drawn so; each step's fields add to those of the steps before it, the latest at or before a moment holding. A node's "id" is [a-z0-9-], one per family, the same id in another family
    being the same node there. A step sets a text's text and colour; a glyph's symbol and colour; a gauge's value, min, max, label and
    colour; a progress's value and colour; a shape's colour, width and height; a chart's series, band, markers, x and y, a step's x or y
    replacing that axis whole and an end the document did not write, or wrote past a point, fitting the step's points. Nothing else: not a date or a mark, an image or a control.
    A step may carry "relevance" (0 to 1), with "set" or in its place: from its "at" that is how much the slot matters in the
    phone's Smart Stack, until a later step says otherwise, over the document's own "relevance". Use one scale across your
    slots; the stack weighs it with clues of its own, so a high score may bring the widget up and never must.
    One timeline holds \(WidgetArchive.entryLimit) entries with the caret's and minutes' moments, the earliest kept; a step past them is drawn once WidgetKit
    reloads the widget (about 40 to 70 times a day), and set says how far the first timeline reaches on an advice: line.
    Actions: {"kind": "turn", "say": "…"} sends you "widget SLOT: …"; {"kind": "open"} opens Topo;
    {"kind": "run", "topo": [...]} runs any one topo call with no turn, judged at set by its tool's own reader;
    {"kind": "request", "method": "POST", "url": "http://…", "headers": {"Authorization": "${secret:NAME}"}, "body": "…"}
    makes one HTTP request with no turn, as topo control's does (secrets kept with topo control secret set;
    a toggle's is {"kind": "request", "on": {…}, "off": {…}}); {"kind": "url", "url": "…"} (a button's or a link's)
    opens a URL, Topo coming forward first: a page, an app, or a Shortcut, shortcuts://run-shortcut?name=Play%20Podcasts.
    The document's own "tap" is what a tap anywhere else on the widget does, a turn, open or url:
    "tap": {"kind": "url", "url": "https://…"} makes the whole widget open a page. On the watch a url opens Topo alone.
    A toggle's run gets on or off appended. A call that needs a permission never asked brings Topo forward to ask.
    "unlock": true on a control asks for Face ID or the passcode before a tap on a locked phone runs it; a request,
    a run of \(WidgetAction.unlockTools.sorted().joined(separator: ", ")),
    and a home set of a lock's or a door's target (or a scene that sets one) ask for it whatever the document says.
    A run set cannot read (no reader, or no home loaded) is said as unchecked:, and as unlock: as well when it asks.
    When a slot matters: "relevant": up to \(WidgetDocument.relevantLimit) of {"from": ISO 8601, "to": ISO 8601},
    {"place": "home"|"work"|"school"|"commute"}, {"near": {"lat": …, "lon": …, "radius": 50–50000 metres}},
    {"sleep": "bedtime"|"wakeup"}, {"headphones": true}. The watch's Smart Stack decides, and may bring the
    slot up on the watch face then, placed or not, for whoever is looking at the wrist.
    """

    // MARK: Example

    static let example = #"""
    {
      "version": 1,
      "tint": "surface",
      "families": {
        "systemMedium": {
          "kind": "vstack", "spacing": 6, "alignment": "leading",
          "children": [
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "topo", "pose": "writing"},
              {"kind": "vstack", "alignment": "leading", "children": [
                {"kind": "text", "id": "greeting", "text": "Good morning", "style": "headline", "colour": "primary"},
                {"kind": "text", "text": "Updated", "date": "2030-06-15T12:00:00Z", "dateStyle": "relative", "style": "caption", "colour": "textMuted"}
              ]},
              {"kind": "spacer"},
              {"kind": "image", "name": "photo", "fit": "fill", "corner": 8}
            ]},
            {"kind": "divider"},
            {"kind": "chart", "id": "temp",
             "series": [{"points": [[6, 12], [12, 19], [18, 16], [24, 11]], "colour": "primary"},
                        {"points": [[6, 10], [12, 16], [18, 15], [24, 12]], "colour": "secondary", "width": 1, "dashed": true}],
             "band": {"points": [[6, 9, 14], [12, 14, 21], [18, 12, 19], [24, 8, 13]]},
             "markers": [{"x": 12, "y": 19, "text": "19°", "colour": "signal"}],
             "x": {"labels": [{"at": 6, "text": "06"}, {"at": 12, "text": "12"}, {"at": 18, "text": "18"}, {"at": 24, "text": "24"}], "ticks": true},
             "y": {"min": 5, "max": 30}}
          ]
        },
        "systemSmall": {
          "kind": "vstack", "spacing": 5, "children": [
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "button", "id": "hi", "label": [{"kind": "text", "text": "Hi"}],
               "action": {"kind": "turn", "say": "hi from the widget"}},
              {"kind": "button", "id": "podcasts", "label": [{"kind": "glyph", "symbol": "headphones"}],
               "action": {"kind": "url", "url": "shortcuts://run-shortcut?name=Play%20Podcasts"}}
            ]},
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "button", "id": "treat", "label": [{"kind": "glyph", "symbol": "pawprint"}],
               "action": {"kind": "request", "method": "POST", "url": "http://homeassistant.local:8123/api/services/script/turn_on",
                          "headers": {"Authorization": "${secret:ha-token}", "Content-Type": "application/json"},
                          "body": "{\"entity_id\": \"script.give_daphne_a_treat\"}"}},
              {"kind": "link", "id": "open", "label": [{"kind": "text", "text": "Open"}], "action": {"kind": "open"}}
            ]},
            {"kind": "toggle", "id": "lamp", "on": false,
             "label": [{"kind": "glyph", "symbol": "lightbulb"}, {"kind": "text", "text": "Lamp"}],
             "action": {"kind": "run", "topo": ["home", "set", "ACCESSORY-ID", "power"]}}
          ]
        },
        "accessoryRectangular": {
          "kind": "hstack", "spacing": 6, "children": [
            {"kind": "shape", "shape": "capsule", "colour": "highlight", "width": 4, "height": 40},
            {"kind": "vstack", "alignment": "leading", "spacing": 2, "children": [
              {"kind": "hstack", "spacing": 4, "children": [
                {"kind": "zstack", "children": [
                  {"kind": "glyph", "symbol": "circle.fill", "colour": "surface", "size": 16},
                  {"kind": "glyph", "symbol": "sun.max.fill", "colour": "highlight", "size": 12}
                ]},
                {"kind": "text", "text": "Topo", "style": "headline"}
              ]},
              {"kind": "text", "text": "Nothing private here", "style": "caption"},
              {"kind": "progress", "value": 0.4, "colour": "signal", "thickness": 4, "track": "border",
               "mark": {"from": "2030-06-15T09:00:00Z", "to": "2030-06-15T14:00:00Z"}}
            ]}
          ]
        },
        "accessoryCircular": {"kind": "gauge", "value": 18, "min": 0, "max": 30, "label": "°C", "style": "circularCapacity"},
        "accessoryInline": {"kind": "hstack", "children": [
          {"kind": "glyph", "symbol": "sparkles"}, {"kind": "text", "text": "Topo"}
        ]}
      },
      "timeline": [
        {"at": "2030-06-15T12:00:00Z", "set": {"greeting": {"text": "Good afternoon"}, "temp": {"markers": [{"x": 18, "y": 16, "text": "16°", "colour": "signal"}]}}},
        {"at": "2030-06-15T18:00:00Z", "set": {"greeting": {"text": "Good evening", "colour": "secondary"}, "temp": {"markers": [{"x": 24, "y": 11, "text": "11°", "colour": "signal"}]}}}
      ]
    }
    """#
}

extension WidgetDocument {
    /// Sets the action of the control `id` wherever it is drawn.
    mutating func setAction(_ action: WidgetAction, ofControl id: String) {
        for (family, node) in families { families[family] = node.settingAction(action, ofControl: id) }
    }

    /// Makes a tap of the control `id` ask for the phone to be unlocked, wherever it is drawn.
    mutating func setUnlock(ofControl id: String) {
        for (family, node) in families { families[family] = node.settingUnlock(ofControl: id) }
    }
}

extension WidgetNode {
    func settingUnlock(ofControl id: String) -> WidgetNode {
        switch self {
        case .stack(var stack):
            stack.children = stack.children.map { $0.settingUnlock(ofControl: id) }
            return .stack(stack)
        case .control(var control) where control.id == id:
            control.unlock = true
            return .control(control)
        default:
            return self
        }
    }

    func settingAction(_ action: WidgetAction, ofControl id: String) -> WidgetNode {
        switch self {
        case .stack(var stack):
            stack.children = stack.children.map { $0.settingAction(action, ofControl: id) }
            return .stack(stack)
        case .control(var control) where control.id == id:
            control.action = action
            return .control(control)
        default:
            return self
        }
    }
}
#endif
