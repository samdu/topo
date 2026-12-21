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
    /// (`WidgetFit`), each line it gives said as `advice:`, and nil said as unchecked; on a Mac,
    /// which does not draw the phone's widgets, said as unchecked with why; in a test of
    /// something else, not at all.
    enum LayoutCheck: Sendable {
        case check(@Sendable (_ document: WidgetDocument, _ slot: String) async -> [String]?)
        case unchecked(String)
        case skipped
    }

    static let unlaid = "the phone could not lay it out"
    static let onAMac = "a Mac does not draw the phone's widgets, so it was not laid out; the phone's topo widget set and preview lay a document out at its widget sizes"

    /// A document as `set` judged it, before anything is written: the document as it would be kept
    /// (a refused `run` rewritten to open Topo, a sensitive one's `unlock` set), the reader's and
    /// the judge's notes, the runs left unchecked and the controls that ask for unlock.
    struct Judged {
        var document: WidgetDocument
        var notes: [String]
        var unchecked: [String]
        var advice: [String]
        var unlocks: [String]
        /// What the layout check said: `advice:` lines, or one `unchecked:` line.
        var layout: [String] = []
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
        var unchecked: [String] = []
        var unlocks: [String] = []
        var advice = reading.advice.map { "advice: \($0)" }
        if let timeline = WidgetTimeline.advice(reading.document, now: Date()) { advice.append("advice: \(timeline)") }
        for control in document.controls.values.sorted(by: { $0.id < $1.id }) {
            var unlock = control.unlock ? (control.action.unlockReason ?? "the document asks for it") : nil
            let verdict = await judge(control)
            if let why = verdict.refused {
                notes.append("\(control.id): its run \(why); it opens Topo instead")
                document.setAction(.open, ofControl: control.id)
                unlock = nil
            } else {
                if let why = verdict.unchecked { unchecked.append("unchecked: \(control.id): \(why)") }
                if let why = verdict.unlock {
                    unlock = why
                    document.setUnlock(ofControl: control.id)
                }
            }
            if let unlock { unlocks.append("unlock: \(control.id): \(unlock); a tap on a locked phone asks for Face ID or the passcode first") }
        }
        let laidOut: [String]
        switch layout {
        case .check(let check):
            laidOut = await check(document, slot).map { $0.map { "advice: \($0)" } } ?? ["unchecked: layout: \(Self.unlaid)"]
        case .unchecked(let why): laidOut = ["unchecked: layout: \(why)"]
        case .skipped: laidOut = []
        }
        return .judged(Judged(document: document, notes: notes, unchecked: unchecked, advice: advice, unlocks: unlocks, layout: laidOut))
    }

    /// Writes the slot's document, as `WidgetDocument.read` takes it from the mind, with each
    /// control's `run` judged by `judge` (a refused one opens Topo instead): the whole document,
    /// replacing whatever the slot held, whoever wrote it.
    func set(_ slot: String, _ text: String, judge: (WidgetControl) async -> WidgetRunVerdict) async -> ToolReply {
        let judged: Judged
        switch await self.judge(slot, text, judge: judge) {
        case .answered(let reply): return reply
        case .judged(let done): judged = done
        }
        let (document, notes, unchecked, unlocks) = (judged.document, judged.notes, judged.unchecked, judged.unlocks)
        let advice = judged.advice + judged.layout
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
    /// then what the reader said of it, one note a line.
    static func lines(slot: String, store: SurfaceStore, behind: String?) -> [String] {
        let document = store.read(slot: slot)?.document ?? WidgetDocument()
        let families = WidgetFamilyName.allCases.filter { document.families[$0] != nil }.map(\.rawValue)
        var head = ["slot: \(slot)", "revision \(document.revision)", "families: " + families.joined(separator: ", ")]
        if let until = document.until { head.append("until \(ToolDates.write(until))") }
        let images = store.imageNames(slot: slot)
        if !images.isEmpty { head.append("images: " + images.joined(separator: ", ")) }
        if let behind { head.append("record behind: \(behind)") }
        return [PhoneTool.line(head)] + store.notes(slot: slot).map { "  " + $0 }
    }

    // MARK: Usage

    /// What the usage says after its calls, the same on every device that writes slots.
    static let guide = """
    A SLOT is [a-z0-9-], at most 32 characters; at most \(WidgetDocument.slotLimit) slots. The person picks
    which slot a placed widget shows; one with none picked shows the default.
    Families: \(WidgetFamilyName.allCases.filter { $0 != .accessoryCorner }.map(\.rawValue).joined(separator: ", ")).
    A family missing falls back to "default" in the same document. accessoryInline takes one text and one glyph.
    Lock-screen families (the accessory ones) show on a locked phone: put nothing private in them.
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
    points across); one left out takes all the room there is, Topo's and an image's included.
    A text's "date" (ISO 8601) is drawn by its "dateStyle": relative, timer, time, date or minutes. minutes is
    the whole minutes until it, rounded down, a bare number counting down by itself with no set, then 0, or
    the text's "past" ("gone", say) once it has come. A number a text: three departures are three texts. The watch's Smart
    Stack card cannot count, and draws a time ahead as relative.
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
    Budgets: \(WidgetDocument.byteLimit / 1024) KB a document, \(WidgetDocument.nodeLimit) nodes, depth \(WidgetDocument.depthLimit), \(WidgetDocument.controlLimit) controls a family,
    text \(WidgetDocument.textLimit) characters (\(WidgetDocument.accessoryTextLimit) on a lock-screen family), \(WidgetArchive.megabytes(WidgetArchive.imageBudget)) of kept PNGs a slot,
    and a family's timeline archive, estimated, \(WidgetArchive.megabytes(WidgetArchive.budget)): WidgetKit draws past \(WidgetArchive.megabytes(WidgetArchive.ceiling)) a blank box. A mark or a
    minutes text has the tree counted at \(WidgetArchive.entryLimit) entries, and each step one more up to \(WidgetArchive.entryLimit), each drawn whole, so gauges (the heaviest node), chart lines and words beside
    one count that many times over, a node a step changes at its heaviest; what passes is cut with a note.
    A document changes itself through the day with "timeline": up to \(WidgetDocument.stepLimit) steps {"at": ISO 8601, "set": {"ID": {fields}}}, at least
    \(Int(WidgetDocument.stepSpacing / 60)) minutes apart and before "until", a step that sets nothing on the tree as written taking no place. From its "at" a step sets fields of each node whose "id" it names, read as that node's own
    over the node as read, a field refused or clamped there drawn so; each step's fields add to those of the steps before it, the latest at or before a moment holding. A node's "id" is [a-z0-9-], one per family, the same id in another family
    being the same node there. A step sets a text's text and colour; a glyph's symbol and colour; a gauge's value, min, max, label and
    colour; a progress's value and colour; a shape's colour, width and height. Nothing else: not a date or a mark, an image or a control.
    One timeline holds \(WidgetArchive.entryLimit) entries with the caret's and minutes' moments, the earliest kept; a step past them is drawn once WidgetKit
    reloads the widget (about 40 to 70 times a day), and set says how far the first timeline reaches on an advice: line.
    Actions: {"kind": "turn", "say": "…"} sends you "widget SLOT: …"; {"kind": "open"} opens Topo;
    {"kind": "run", "topo": [...]} runs any one topo call with no turn, judged at set by its tool's own reader;
    {"kind": "request", "method": "POST", "url": "http://…", "headers": {"Authorization": "${secret:NAME}"}, "body": "…"}
    makes one HTTP request with no turn, as topo control's does (secrets kept with topo control secret set;
    a toggle's is {"kind": "request", "on": {…}, "off": {…}}); {"kind": "url", "url": "…"} (a button's) opens a
    URL with Topo in front: a page, an app, or a Shortcut, shortcuts://run-shortcut?name=Play%20Podcasts.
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
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "button", "id": "hi", "label": [{"kind": "text", "text": "Say hi"}],
               "action": {"kind": "turn", "say": "hi from the widget"}},
              {"kind": "toggle", "id": "lamp", "on": false,
               "label": [{"kind": "glyph", "symbol": "lightbulb"}, {"kind": "text", "text": "Lamp"}],
               "action": {"kind": "run", "topo": ["home", "set", "ACCESSORY-ID", "power"]}},
              {"kind": "link", "id": "open", "label": [{"kind": "text", "text": "Open"}], "action": {"kind": "open"}}
            ]},
            {"kind": "chart",
             "series": [{"points": [[6, 12], [12, 19], [18, 16], [24, 11]], "colour": "primary"},
                        {"points": [[6, 10], [12, 16], [18, 15], [24, 12]], "colour": "secondary", "width": 1, "dashed": true}],
             "band": {"points": [[6, 9, 14], [12, 14, 21], [18, 12, 19], [24, 8, 13]]},
             "markers": [{"x": 12, "y": 19, "text": "19°", "colour": "signal"}],
             "x": {"labels": [{"at": 6, "text": "06"}, {"at": 12, "text": "12"}, {"at": 18, "text": "18"}, {"at": 24, "text": "24"}], "ticks": true},
             "y": {"min": 5, "max": 25}}
          ]
        },
        "systemSmall": {
          "kind": "vstack", "spacing": 6, "children": [
            {"kind": "button", "id": "treat", "label": [{"kind": "glyph", "symbol": "pawprint"}, {"kind": "text", "text": "Treat"}],
             "action": {"kind": "request", "method": "POST", "url": "http://homeassistant.local:8123/api/services/script/turn_on",
                        "headers": {"Authorization": "${secret:ha-token}", "Content-Type": "application/json"},
                        "body": "{\"entity_id\": \"script.give_daphne_a_treat\"}"}},
            {"kind": "button", "id": "tea", "label": [{"kind": "glyph", "symbol": "timer"}, {"kind": "text", "text": "Tea"}],
             "action": {"kind": "run", "topo": ["timer", "3m", "Tea"]}},
            {"kind": "button", "id": "podcasts", "label": [{"kind": "glyph", "symbol": "headphones"}, {"kind": "text", "text": "Podcasts"}],
             "action": {"kind": "url", "url": "shortcuts://run-shortcut?name=Play%20Podcasts"}}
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
        {"at": "2030-06-15T12:00:00Z", "set": {"greeting": {"text": "Good afternoon"}}},
        {"at": "2030-06-15T18:00:00Z", "set": {"greeting": {"text": "Good evening", "colour": "secondary"}}}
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
