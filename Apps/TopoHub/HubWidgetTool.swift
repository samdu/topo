import Foundation
import TopoCore
import TopoMind
import TopoTools

/// `topo widget` on the hub: the mind on this Mac writing the person's widgets. The slots are kept
/// in the hub's own `Surfaces` folder in the phone's layout (`SurfaceStore`), judged by the
/// phone's reader with the phone's rules and written by the phone's own code (`WidgetSlotEdits`),
/// and each is saved as this Mac's `Surface` record (`HubSurfaceSync`), which the phone and the
/// watch draw from: the hub has no widgets of its own (`docs/widgets.md`, *The record*).
///
/// A slot whose record another device saved is that device's, and is refused here before anything
/// is written. A `run` control is judged against the allowlist and its call left to the phone,
/// which judges it in full at the tap, since the call runs there.
struct HubWidgetTool: Tool {
    let store: SurfaceStore
    let sync: HubSurfaceSync
    let records: SurfaceRecords
    /// The device id the hub saves as.
    let runner: String

    let name = "widget"
    let summary = "the person's home-screen and lock-screen widgets, written from this Mac: design one, wire its controls"
    var usage: String {
        """
        topo widget                              every slot this Mac wrote: its families, until, what the reader said of it,
                                                 the controls judged only at the tap, and whether its record is behind
        topo widget set SLOT JSON                write a slot's document (status 6 with the notes when part of it was
                                                 refused and the rest kept, 2 when none of it could be read)
        topo widget image SLOT NAME PATH         copy a PNG, JPEG or HEIC at the full path PATH on this Mac into the slot,
                                                 for an image node named NAME: at most \(WidgetSlotEdits.imageBytes / 1024) KB, \(WidgetSlotEdits.imagePixels) px on its long side,
                                                 \(WidgetDocument.imageLimit) a slot
        topo widget clear [SLOT]                 remove a slot this Mac wrote, or every one; a placed widget showing it draws the default
        topo widget example                      a document with every node kind: the quickest way to the shape

        Each slot is saved to iCloud as this Mac's, and the phone and the watch draw it from there: nothing
        is asked of the phone. A slot whose record the phone's own Topo wrote is the phone's, and this Mac
        does not write it. Taps are the phone's: topo --device iphone widget taps.

        \(WidgetSlotEdits.guide)
        """
    }

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case ("example", 1):
            return .ok(WidgetSlotEdits.example + "\n")
        case (nil, _):
            return .ok(await list())
        case ("set", 3):
            return await set(arguments[1], arguments[2])
        case ("image", 4):
            return await image(slot: arguments[1], name: arguments[2], path: arguments[3])
        case ("clear", 1), ("clear", 2):
            return await clear(arguments.count == 2 ? arguments[1] : nil)
        default:
            return .usage("topo: widget takes nothing, set, image, clear or example\n\n\(usage)\n")
        }
    }

    private var edits: WidgetSlotEdits {
        let sync = sync
        return WidgetSlotEdits(store: store,
                               expect: { slots in await MainActor.run { for slot in slots { sync.expect(slot: slot) } } },
                               changed: { slots, cleared in
                                   await MainActor.run { for slot in slots { cleared ? sync.cleared(slot: slot) : sync.changed(slot: slot) } }
                               })
    }

    // MARK: Reading

    private func list() async -> String {
        let slots = store.slots()
        let owed = await MainActor.run { sync.owed }
        let reasons = await reasons()
        // A slot cleared whose record has not gone yet: the phone and the watch still draw it.
        let clearing = Set(owed.keys).subtracting(slots).sorted().map { "slot: \($0), cleared; record behind: the phone still has it" }
        guard !slots.isEmpty else {
            return (["no slots"] + clearing).joined(separator: "\n") + "\n"
        }
        var lines: [String] = []
        for slot in slots {
            lines += WidgetSlotEdits.lines(slot: slot, store: store, behind: owed[slot] == nil ? nil : reasons(slot))
        }
        lines += clearing
        return lines.joined(separator: "\n") + "\n"
    }

    /// Why a slot's record is behind, as the last pass found it.
    private func reasons() async -> @Sendable (String) -> String {
        let (held, newer) = await MainActor.run { (sync.held, sync.newer) }
        return { slot in
            if let other = held[slot] {
                return "the record is \(other)'s, another device's, and this Mac does not write over it"
            }
            if let revision = newer[slot] {
                return "the record holds this Mac's revision \(revision), later than this one; set the slot again"
            }
            return "iCloud has not taken it yet, and it is tried again every few minutes"
        }
    }

    // MARK: Writing

    private func set(_ slot: String, _ text: String) async -> ToolReply {
        var above = 0
        if WidgetSlotEdits.refusal(slot: slot) == nil {
            switch await standing(slot) {
            case .other(let device):
                return .refused("topo: the record of \(slot) is \(device)'s, another device's, and this Mac does not write over it; "
                    + "clear it there or use another slot; nothing was written\n")
            case .own(let revision):
                above = revision
            case .free:
                break
            }
        }
        let reply = await edits.set(slot, text, above: above) { Self.judge($0) }
        return await sent(reply, slots: [slot])
    }

    private func image(slot: String, name: String, path: String) async -> ToolReply {
        if WidgetSlotEdits.refusal(slot: slot) == nil, case .other(let device) = await standing(slot) {
            return .refused("topo: the record of \(slot) is \(device)'s, another device's, and this Mac does not write over it; nothing was copied\n")
        }
        let reply = await edits.image(slot: slot, name: name) { try Self.png(atMacPath: path) }
        return await sent(reply, slots: [slot])
    }

    private func clear(_ slot: String?) async -> ToolReply {
        let slots = slot.map { [$0] } ?? store.slots()
        let reply = await edits.clear(slot)
        return await sent(reply, slots: slots)
    }

    /// The slot's record as one read finds it. A read that fails judges nothing: the save is
    /// owed all the same, and judged at the read it is sent over.
    private enum Standing {
        case free
        /// This Mac's own, at a revision the slot's next must pass.
        case own(Int)
        /// Another device's, by its id.
        case other(String)
    }

    private func standing(_ slot: String) async -> Standing {
        guard let read = try? await records.read(slot: slot) else { return .free }
        if read.holds, read.runner != runner { return .other(read.runner ?? "a record naming no device") }
        if case .live(let surface, _) = read { return .own(surface.revision) }
        return .free
    }

    /// `reply`, once what the write owed has been sent, with a line for each of `slots` whose
    /// record is still behind.
    private func sent(_ reply: ToolReply, slots: [String]) async -> ToolReply {
        await sync.flush()
        let owed = await MainActor.run { sync.owed }
        let reasons = await reasons()
        let behind = slots.filter { owed[$0] != nil }.map { "record behind: \($0): \(reasons($0))" }
        guard !behind.isEmpty else { return reply }
        return ToolReply(status: reply.status, text: reply.text + behind.joined(separator: "\n") + "\n")
    }

    /// A slot's files as a save sends them: the document and every image it holds, each read
    /// whole, or nothing while one cannot be read.
    @MainActor
    static func snapshot(slot: String, _ store: SurfaceStore, runner: String, now: Date = Date()) -> HubSurfaceSync.Snapshot {
        guard FileManager.default.fileExists(atPath: store.url(slot: slot).path) else { return .gone }
        guard let reading = store.read(slot: slot), reading.readable else { return .unreadable }
        var images: [String: Data] = [:]
        for name in store.imageNames(slot: slot) {
            guard let png = store.imageData(slot: slot, name: name) else { return .unreadable }
            images[name] = png
        }
        return .record(SurfaceRecord(slot: slot, document: reading.document.text, revision: reading.document.revision,
                                     updated: now, runner: runner, images: images))
    }

    /// A control's `run` against the allowlist, in both of a toggle's forms. What passes is left to
    /// the phone, where the call runs and is judged in full at the tap.
    static func judge(_ control: WidgetControl) -> WidgetRunVerdict {
        guard case .run = control.action else { return .ok }
        let forms = control.kind == .toggle ? [control.argv(turningOn: true), control.argv(turningOn: false)] : [control.argv()]
        for argv in forms.compactMap({ $0 }) {
            if let refusal = WidgetAction.refusal(argv) { return .refused(refusal) }
        }
        return .unchecked("its call runs on the phone, which judges it in full at the tap")
    }

    /// The image at `path` on this Mac, re-encoded as PNG with the phone's limits.
    static func png(atMacPath path: String) throws -> Data {
        guard path.hasPrefix("/") else { throw WidgetSlotEdits.ImageRefusal("\(path) is not a full path: give it from /") }
        let file = open(path, O_RDONLY | O_CLOEXEC)
        guard file >= 0 else { throw WidgetSlotEdits.ImageRefusal("\(path) cannot be opened: \(String(cString: strerror(errno)))") }
        return try WidgetSlotEdits.png(file: file, path: path)
    }
}
