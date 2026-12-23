import Foundation
import TopoCore
import TopoMind
import TopoTools

/// `topo widget` on the hub: the mind on this Mac writing the person's widgets. The hub keeps a
/// copy of the person's slots in its own `Surfaces` folder in the phone's layout (`SurfaceStore`),
/// judged by the phone's reader with the phone's rules and written by the phone's own code
/// (`WidgetSlotEdits`), and writes each slot's `Surface` record as this Mac (`SurfaceWrites`),
/// which the phone and the watch draw from: the hub draws no widget of its own
/// (`docs/widgets.md`, *The record*).
///
/// The slots are the person's, not this Mac's: any slot is written here, whichever device wrote
/// it last, and nothing is refused for being another device's. The copy is read whole from the
/// records before each call (`SurfaceStore.follow(all:me:owes:)`), so the listing and the slot
/// limit are the person's slots, and an image is added to the slot as the record has it. A `run`
/// control is checked to be a call and left to the phone, which judges it in full at the tap,
/// since the call runs there.
struct HubWidgetTool: Tool {
    let store: SurfaceStore
    let records: SurfaceRecords
    let writes: SurfaceWrites
    /// The device id the hub saves as: provenance alone.
    let runner: String
    /// `widget preview`, drawn on the phone, and the layout check a `set` asks of it (`HubPreviews`);
    /// nil where there is no phone to ask.
    var previews: HubPreviews? = nil

    /// The tool over `store`, its writes owed in `_owed.json` beside the slots, before the write
    /// they are owed for, and tried again five minutes after any pass that left something owed.
    @MainActor
    static func make(store: SurfaceStore, records: SurfaceRecords, runner: String,
                     ensureZone: @escaping @Sendable () async throws -> Void, retry: Duration? = .seconds(300)) -> HubWidgetTool {
        let owedFile = store.folder.appending(path: "_owed.json")
        let writes = SurfaceWrites(
            records: { records }, runner: runner, ensureZone: ensureZone,
            compose: { slot, owed, read in store.target(slot: slot, owed: owed, over: read) },
            // A journal there and unreadable owes nothing: its slots are followed from the records at
            // the next call, and a write it held that never reached iCloud is lost with it.
            owed: SurfaceWrites.decode(try? Data(contentsOf: owedFile)),
            // A failure is SurfaceWrites': an `expect` refused, so nothing is written that is not
            // owed on disk, and anything else kept again at the next change or pass.
            keep: { owed in
                try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
                if let data = SurfaceWrites.encode(owed) {
                    try data.write(to: owedFile, options: .atomic)
                } else if FileManager.default.fileExists(atPath: owedFile.path) {
                    try FileManager.default.removeItem(at: owedFile)
                }
            },
            retry: retry,
            saved: { slot, revision in try? store.noteRevision(revision, slot: slot) })
        return HubWidgetTool(store: store, records: records, writes: writes, runner: runner)
    }

    let name = "widget"
    let summary = "the person's home-screen and lock-screen widgets, written from this Mac: design one, wire its controls"
    var usage: String {
        """
        topo widget                              every slot the person has, whichever device wrote it: its families, until,
                                                 what the reader said of it here, and whether its record is behind
        topo widget set SLOT JSON                write a slot's document, replacing what it held (status 6 with the notes
                                                 when part of it was refused and the rest kept, 2 when none of it could be read);
                                                 the phone is asked what does not fit, for \(Int(HubPreviews.checkClaim)) s before set goes on without it
                                                 and says unchecked: layout:. One whose tree draws nothing in any family that uses
                                                 it is not written (6, "nothing was written"), unless it has a poll
        topo widget set SLOT JSON --poll URL [--every MINUTES]
                                                 the same, the slot drawing what URL answers, fetched by the phone
        topo widget poll SLOT URL [--every MINUTES]
                                                 the slot draws what URL answers, its document kept for tap and until
        topo widget poll SLOT off                the slot draws its own document again
        topo widget image SLOT NAME PATH         copy a PNG, JPEG or HEIC at the full path PATH on this Mac into the slot,
                                                 for an image node named NAME: at most \(WidgetSlotEdits.imageBytes / 1024) KB, \(WidgetSlotEdits.imagePixels) px on its long side,
                                                 \(WidgetDocument.imageLimit) a slot
        topo widget clear [SLOT]                 remove a slot, or every one; a placed widget showing it draws the default
        topo widget preview SLOT JSON [--appearance light|dark]
                                                 draw the document as set would keep it, on the phone, one picture a family,
                                                 into previews/ here: each picture's path and caption, and what set would say.
                                                 Nothing is set. Read the pictures to check the layout and show the person the
                                                 ones that matter in your reply as ![caption](path); set it once it looks right
        topo widget example                      a document with every node kind: the quickest way to the shape

        Each slot is saved to iCloud and the phone and the watch draw it from there. A slot is the person's whichever device wrote it, so this Mac writes over what the
        phone wrote and the phone over what this Mac wrote, the later write standing; a toggle tapped on
        the phone keeps its state in the slot. Taps are the phone's: topo --device iphone widget taps.
        A poll is fetched by the phone, which keeps how each fetch went: topo --device iphone widget.

        \(WidgetSlotEdits.guide)
        """
    }

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case ("example", 1):
            return .ok(WidgetSlotEdits.example + "\n")
        case (nil, _):
            let whole = await follow()
            let listing = await list()
            return whole ? .ok(listing) : .failed("topo: \(Self.unread), so this is this Mac's copy as last read:\n" + listing)
        case ("set", _), ("poll", _):
            guard let call = WidgetSlotEdits.Call(arguments) else {
                return .usage("topo: widget \(arguments[0]) takes \(arguments[0] == "set" ? "SLOT JSON [--poll URL [--every MINUTES]]" : "SLOT URL [--every MINUTES], or SLOT off")\n\n\(usage)\n")
            }
            let whole = await follow()
            guard !Task.isCancelled else { return PhoneTool.late }
            switch call {
            case .set(let slot, let text, let poll):
                // A new slot is judged against the limit, over the person's slots: not over a copy
                // the records could not be read into.
                if !whole, !store.slots().contains(slot) { return .failed("topo: \(Self.unread), so the limit cannot be judged; nothing was written\n") }
                let reply = await edits.set(slot, text, poll: poll) { Self.judge($0) }
                return await sent(reply, slots: [slot])
            case .poll(let slot, let poll):
                let reply = await edits.poll(slot, poll)
                return await sent(reply, slots: [slot])
            }
        case ("image", 4):
            await follow()
            guard !Task.isCancelled else { return PhoneTool.late }
            let (slot, name, path) = (arguments[1], arguments[2], arguments[3])
            let reply = await edits.image(slot: slot, name: name) { try Self.png(atMacPath: path) }
            return await sent(reply, slots: [slot])
        case ("preview", 3), ("preview", 5):
            guard let previews else { return .failed("topo: this Mac cannot reach a phone to draw on; nothing was drawn\n") }
            return await previews.preview(Array(arguments.dropFirst()))
        case ("clear", 1), ("clear", 2):
            let whole = await follow()
            guard !Task.isCancelled else { return PhoneTool.late }
            let slot = arguments.count == 2 ? arguments[1] : nil
            // Every slot is the person's every slot: not a copy the records could not be read into.
            if !whole, slot == nil { return .failed("topo: \(Self.unread), so not every slot can be named; nothing was cleared\n") }
            if !whole, let slot, !store.slots().contains(slot) {
                return .failed("topo: \(Self.unread), and this Mac's copy has no slot \(slot); nothing was cleared\n")
            }
            let slots = slot.map { [$0] } ?? store.slots()
            let reply = await edits.clear(slot)
            return await sent(reply, slots: slots)
        default:
            return .usage("topo: widget takes nothing, set, preview, poll, image, clear or example\n\n\(usage)\n")
        }
    }

    private var edits: WidgetSlotEdits {
        let writes = writes
        return WidgetSlotEdits(store: store,
                               expect: { slots, owed in try await MainActor.run { for slot in slots { try writes.expect(owed, slot: slot) } } },
                               changed: { slots, owed in await MainActor.run { for slot in slots { writes.owe(owed, slot: slot) } } },
                               layout: layout,
                               unexpect: { slots in await MainActor.run { for slot in slots { writes.unexpect(slot: slot) } } })
    }

    /// A `set`'s layout check, asked of the phone, since the widget's views are the phone's.
    private var layout: WidgetSlotEdits.LayoutCheck {
        guard let previews else { return .unchecked(WidgetSlotEdits.onAMac) }
        return .ask { slot, text in
            switch await previews.check(slot: slot, text: text) {
            case .answered(let status, let text): .answered(status: status, text: text)
            case .unasked(let why): .unchecked(why)
            }
        }
    }

    /// The copy made the records' before a call reads or writes it: what was owed is sent first,
    /// then every record read and kept, the slots still owed left as this Mac holds them, and so is
    /// any slot this Mac wrote or saved while the read was out (its mark moved), since the read
    /// may be older than that write. A read that fails leaves the copy as the last one made it, and says so.
    /// Answers whether the copy is now the records', every slot of the person's in it.
    @discardableResult
    private func follow() async -> Bool {
        await writes.flush()
        let before = await MainActor.run { writes.allMarks }
        guard let reads = try? await records.all() else { return false }
        return await MainActor.run {
            let owed = writes.pending
            return store.follow(all: reads, me: runner, owes: { owed.contains($0) || writes.mark($0) != before[$0, default: 0] })
        }
    }

    /// Said where an answer rests on every slot of the person's and the records could not all be
    /// read into this Mac's copy just now.
    static let unread = "the person's slots could not all be read from iCloud just now"
    // MARK: Reading

    private func list() async -> String {
        let slots = store.slots()
        let owed = await MainActor.run { writes.pending }
        // A slot cleared whose record has not gone yet: the phone and the watch still draw it.
        let clearing = owed.subtracting(slots).sorted().map { "slot: \($0), cleared; record behind: the phone and the watch still have it" }
        guard !slots.isEmpty else {
            return (["no slots"] + clearing).joined(separator: "\n") + "\n"
        }
        var lines: [String] = []
        for slot in slots {
            lines += WidgetSlotEdits.lines(slot: slot, store: store, behind: owed.contains(slot) ? Self.behind : nil)
        }
        lines += clearing
        return lines.joined(separator: "\n") + "\n"
    }

    static let behind = "iCloud has not taken it yet, and it is tried again every few minutes"

    // MARK: Writing

    /// `reply`, once what the write owed has been sent, with a line for each of `slots` whose
    /// record is still behind.
    private func sent(_ reply: ToolReply, slots: [String]) async -> ToolReply {
        await writes.flush()
        let owed = await MainActor.run { writes.pending }
        let behind = slots.filter { owed.contains($0) }.map { "record behind: \($0): \(Self.behind)" }
        guard !behind.isEmpty else { return reply }
        return ToolReply(status: reply.status, text: reply.text + behind.joined(separator: "\n") + "\n")
    }

    /// A control's `run`, checked to be a call in both of a toggle's forms. What passes is left to
    /// the phone, where the call runs and is judged in full at the tap.
    static func judge(_ control: WidgetControl) -> WidgetRunVerdict {
        guard case .run = control.action else { return .ok }
        let forms = control.kind == .toggle ? [control.argv(turningOn: true), control.argv(turningOn: false)] : [control.argv()]
        for argv in forms.compactMap({ $0 }) {
            if let refusal = WidgetAction.refusal(argv) { return .refused(refusal) }
        }
        return .unchecked("its call runs on the phone, which judges it in full at the tap; a lock's or a door's target named by id runs there only on a tap that asked for unlock, so give such a control \"unlock\": true")
    }

    /// The image at `path` on this Mac, re-encoded as PNG with the phone's limits.
    static func png(atMacPath path: String) throws -> Data {
        guard path.hasPrefix("/") else { throw WidgetSlotEdits.ImageRefusal("\(path) is not a full path: give it from /") }
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { throw WidgetSlotEdits.ImageRefusal("\(path) cannot be opened: \(String(cString: strerror(errno)))") }
        return try WidgetSlotEdits.png(file: file, path: path)
    }
}
