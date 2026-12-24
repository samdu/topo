import Foundation
import TopoCore
import TopoTools
import WidgetKit

/// `topo widget`: the mind's hand on the person's widgets. It writes a slot's document into the
/// app group, judged by `WidgetDocument.read` and, for each `run` action, by `WidgetRunJudge`;
/// copies an image the mind made in its home into a slot; clears slots; and shows what was tapped.
/// Every write asks `SurfaceReloader` for one reload of the widgets' timelines, and `SurfaceSync`
/// for the slot's record, which is how the watch and the hub get it. The slots are the person's,
/// the group following every device's records (`PhoneSurfaces`), so the listing and the limit
/// are the person's slots, whichever device wrote them.
struct WidgetTool: Tool {
    let judge: WidgetRunJudge
    /// The app group's surfaces; nil where the process has no app group, which every call but
    /// `example` answers as a failure.
    var store: @Sendable () -> SurfaceStore? = { SurfaceStore.shared() }
    var reloader: @MainActor @Sendable () -> SurfaceReloader = { .shared }
    var sync: @MainActor @Sendable () -> SurfaceSync = { .shared }
    /// The guest's home on the host, which `/home/topo` names in the guest.
    var home: @Sendable () -> URL = { GuestResident.homeDirectory }
    /// The widgets placed on this phone: each one's family, and the slot it was set to show.
    var placed: @Sendable () async -> [(family: String, slot: String?)] = { await WidgetTool.currentConfigurations() }
    /// Asks for local network access to a request's host (`LocalNetworkAccess.ask`).
    var askLocal: @MainActor @Sendable (URL) -> Void = { LocalNetworkAccess.shared.ask(for: $0) }
    var now: @Sendable () -> Date = { Date() }
    /// The appearance a preview draws in when the call names none: the phone's own.
    var appearance: @MainActor @Sendable () -> PreviewSheet.Appearance = { .current }
    /// What a preview's pictures are drawn into: the chat's column on this phone, as the look the
    /// chat wears lays it out (`PreviewSheet.Canvas.phone(look: .worn(memory))`). It has no
    /// default, so a registration that leaves it out does not build, rather than drawing to the
    /// compiled look.
    var canvas: @MainActor @Sendable () -> PreviewSheet.Canvas
    /// This phone's screen and text size, which a preview is drawn at and a document laid out at
    /// (`WidgetPreview.Phone`).
    var phone: @MainActor @Sendable () -> WidgetPreview.Phone = { .current }
    /// Awaited by a preview once its pictures are drawn and encoded, before the login is judged
    /// and the files written: a test ends the login there.
    var rendered: @MainActor @Sendable () async -> Void = {}

    static let guestHome = "/home/topo"
    static let imageBytes = WidgetSlotEdits.imageBytes
    static let imagePixels = WidgetSlotEdits.imagePixels
    static let example = WidgetSlotEdits.example
    /// The preview's last line: a picture the mind only Reads is one the person never sees.
    /// A hub's call answers the records' names instead of paths, and the hub puts its own last line.
    static let showThem = "show: the person sees a picture only when your reply carries it as ![caption](path), one for each that matters; one you only Read is not shown"

    let name = "widget"
    let summary = "the person's home-screen and lock-screen widgets: design one, wire its controls, see what was tapped"
    var usage: String {
        """
        topo widget                              every slot: its families, until, what the reader said of it, the controls
                                                 judged only at the tap, and which placed widgets show it
        topo widget set SLOT JSON                write a slot's document (status 6 with the notes when part of it was
                                                 refused and the rest kept, 2 when none of it could be read);
                                                 one whose tree draws nothing in any family that uses it is not
                                                 written (6, "nothing was written"), unless it has a poll
        topo widget set SLOT JSON --poll URL [--every MINUTES]
                                                 the same, the slot drawing what URL answers, fetched by this phone
        topo widget poll SLOT URL [--every MINUTES]
                                                 the slot draws what URL answers, its document kept for tap and until
        topo widget poll SLOT off                the slot draws its own document again
        topo widget image SLOT NAME PATH         copy a PNG, JPEG or HEIC from under \(Self.guestHome) into the slot, for an
                                                 image node named NAME: at most \(Self.imageBytes / 1024) KB, \(Self.imagePixels) px on its long side,
                                                 \(WidgetDocument.imageLimit) a slot
        topo widget preview SLOT JSON [--appearance light|dark]
                                                 draw the document as set would keep it, one PNG per family it fills,
                                                 into \(PreviewFiles.guestHome)/\(PreviewFiles.folder), and print each path with its caption and
                                                 what set would say; nothing is set, written to the slot or reloaded
        topo widget check SLOT JSON              what of the document does not fit or draws nothing, as JSON; nothing is set.
                                                 set and preview say the same in words; a Mac's set asks for this
        topo widget clear [SLOT]                 remove a slot, or every slot; a placed widget showing it draws the default
        topo widget taps [SLOT]                  the last \(SurfaceStore.tapsKept) controls tapped: time, slot, control, revision, kind, status
        topo widget example                      a document with every node kind: the quickest way to the shape

        \(WidgetSlotEdits.guide)

        Previews: write the document, preview it, Read the PNGs to check the layout, and show the person the
        ones that matter in your reply as ![caption](path); change the document and preview again, then set it
        when they say so. Each picture is drawn at its true size where the chat's column allows, in the phone's
        appearance unless --appearance names one, and its caption names the surface, its size, its appearance
        and what is approximate (the system's corners, margins and lock-screen tint; times as at this moment).
        An image node draws the slot's image of that name, or the missing-picture glyph until topo widget image
        puts one there. The pictures go after \(Int(PreviewFiles.lasts / 86400)) days and at sign-out; keep nothing of your own in that folder.
        """
    }

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case ("example", 1):
            return .ok(Self.example + "\n")
        default:
            break
        }
        guard let store = store() else {
            return .failed("topo: this build has no app group, so it has no widgets\n")
        }
        switch (arguments.first, arguments.count) {
        case (nil, _):
            return .ok(await list(store))
        case ("set", _), ("poll", _):
            switch WidgetSlotEdits.Call(arguments) {
            case .set(let slot, let text, let poll)?: return await set(slot, text, poll: poll, store)
            case .poll(let slot, let poll)?: return await self.poll(slot, poll, store)
            case nil: return .usage("topo: widget \(arguments[0]) takes \(arguments[0] == "set" ? "SLOT JSON [--poll URL [--every MINUTES]]" : "SLOT URL [--every MINUTES], or SLOT off")\n\n\(usage)\n")
            }
        case ("preview", 3):
            return await preview(arguments[1], arguments[2], appearance: nil, store)
        case ("preview", 5) where arguments[3] == "--appearance":
            guard let named = PreviewSheet.Appearance(rawValue: arguments[4]) else {
                return .usage("topo: --appearance takes light or dark\n")
            }
            return await preview(arguments[1], arguments[2], appearance: named, store)
        case ("check", 3):
            return await check(arguments[1], arguments[2], store)
        case ("image", 4):
            return await image(slot: arguments[1], name: arguments[2], path: arguments[3], store)
        case ("clear", 1), ("clear", 2):
            return await clear(arguments.count == 2 ? arguments[1] : nil, store)
        case ("taps", 1), ("taps", 2):
            return taps(arguments.count == 2 ? arguments[1] : nil, store)
        default:
            return .usage("topo: widget takes nothing, set, poll, preview, check, image, clear, taps or example\n\n\(usage)\n")
        }
    }

    // MARK: Reading

    private func list(_ store: SurfaceStore) async -> String {
        let slots = store.slots()
        let behind = await MainActor.run { sync().pending }
        // A slot cleared whose record has not gone yet: the other devices still draw it.
        let clearing = behind.subtracting(slots).sorted().map { "slot: \($0), cleared; record behind: the other devices still have it" }
        guard !slots.isEmpty else {
            return (["no slots; placed widgets draw the default"] + clearing).joined(separator: "\n") + "\n"
        }
        let placed = await placed()
        var lines: [String] = []
        for slot in slots {
            lines += WidgetSlotEdits.lines(slot: slot, store: store, behind: behind.contains(slot) ? "the other devices have not got this yet" : nil,
                                           fetches: true)
            let shown = placed.filter { $0.slot == slot }.map(\.family)
            lines.append("  placed: " + (shown.isEmpty ? "on no widget" : shown.joined(separator: ", ")))
        }
        lines += clearing
        let unpicked = placed.filter { $0.slot == nil || !slots.contains($0.slot!) }.map(\.family)
        if !unpicked.isEmpty { lines.append("drawing the default: " + unpicked.joined(separator: ", ")) }
        return lines.joined(separator: "\n") + "\n"
    }

    private func taps(_ slot: String?, _ store: SurfaceStore) -> ToolReply {
        // The controls' taps are `topo control taps`'s, and an activity's `topo activity taps`'s.
        let taps = store.taps().filter { ControlSlot.slot(stored: $0.slot) == nil && ActivitySlot.slot(stored: $0.slot) == nil && (slot == nil || $0.slot == slot) }
        let lines = taps.map { PhoneTool.line([ToolDates.write($0.time), $0.slot, $0.id, "revision \($0.revision)", $0.kind, $0.status]) }
        return .ok(PhoneTool.lines(lines, none: "no taps"))
    }

    // MARK: Writing

    /// This phone with the sizes WidgetKit draws its widgets at.
    private func drawing(_ store: SurfaceStore) async -> WidgetPreview.Phone {
        let families = Set(await placed().compactMap { WidgetFamilyName(rawValue: $0.family) })
        let own = store.drawnSizes(now: now(), placed: families)
        return await MainActor.run { phone().drawing(own) }
    }

    /// `document`'s layout check as slot `slot`, on this phone; nil where it could not be drawn.
    @MainActor private func laidOut(_ document: WidgetDocument, slot: String, _ store: SurfaceStore) async -> WidgetSlotEdits.LaidOut? {
        let phone = await drawing(store)
        return await WidgetFit.check(document, slot: slot, at: now(), on: phone, images: { store.imageData(slot: slot, name: $0) })
    }

    /// The layout check alone, as JSON (`WidgetSlotEdits.Asked.answered` reads it), for a hub's
    /// `set`, which judges the rest of the document itself. It writes nothing.
    private func check(_ slot: String, _ text: String, _ store: SurfaceStore) async -> ToolReply {
        if let refusal = WidgetSlotEdits.refusal(slot: slot) { return .refused("topo: \(refusal)\n") }
        let reading = WidgetDocument.read(text, from: .mind)
        guard case .read = reading.state else { return .refused("topo: the document could not be read\n") }
        guard let found = await laidOut(reading.document, slot: slot, store), let json = try? JSONEncoder().encode(found) else {
            return .failed("topo: \(WidgetSlotEdits.unlaid)\n")
        }
        return .ok(String(decoding: json, as: UTF8.self) + "\n")
    }

    private func edits(_ store: SurfaceStore) -> WidgetSlotEdits {
        WidgetSlotEdits(store: store, expect: { try await expect($0, $1) }, changed: { await changed($0, $1) },
                        layout: .check { await laidOut($0, slot: $1, store) },
                        unexpect: { slots in await MainActor.run { for slot in slots { sync().unexpect(slot: slot) } } })
    }

    private func set(_ slot: String, _ text: String, poll: WidgetSlotEdits.Poll?, _ store: SurfaceStore) async -> ToolReply {
        let reply = await edits(store).set(slot, text, poll: poll) { await judge.judge($0) }
        // A request to the home network asks for local network access now, as a control's does,
        // and so does a poll there: the extension shares the app's access, and is never asked.
        let document = store.read(slot: slot)?.document
        let urls = (document?.controls.values).map { controls in
            controls.flatMap { control -> [URL] in
                guard case .request(let request) = control.action else { return [] }
                return request.forms.compactMap { URL(string: $0.url) }
            }
        } ?? []
        let polled = document?.poll.flatMap { URL(string: $0.url) }
        await MainActor.run { (urls + [polled].compactMap { $0 }).filter(LocalNetworkAccess.mayBeLocal).forEach(askLocal) }
        return reply
    }

    private func poll(_ slot: String, _ poll: WidgetSlotEdits.Poll?, _ store: SurfaceStore) async -> ToolReply {
        let reply = await edits(store).poll(slot, poll)
        if let url = store.read(slot: slot)?.document.poll.flatMap({ URL(string: $0.url) }), LocalNetworkAccess.mayBeLocal(url) {
            await MainActor.run { askLocal(url) }
        }
        return reply
    }

    // MARK: Previewing

    /// Draws `text` as `set` would keep it for `slot`, one picture a family it fills, into the
    /// guest's home, and answers each picture's path with its caption and what `set` would say.
    /// It writes no slot, record or file of the app group's, owes nothing, reloads nothing and
    /// asks for no local network access: its only writes are the pictures, made under the login
    /// its call carries (`ToolCall.context`), judged after the last await, before the first is
    /// written.
    private func preview(_ slot: String, _ text: String, appearance named: PreviewSheet.Appearance?, _ store: SurfaceStore) async -> ToolReply {
        guard let login = ToolCall.context as? LoginLife.Epoch else {
            return .failed("topo: this call carries no login; nothing was drawn\n")
        }
        let judged: WidgetSlotEdits.Judged
        switch await edits(store).judge(slot, text, judge: { await judge.judge($0) }) {
        case .answered(let reply): return reply
        case .judged(let done): judged = done
        }
        let document = judged.document, now = now()
        let judging = judged.notes.map { "refused: \($0)" } + judged.unchecked + judged.unlocks
        if let until = document.until, until <= now {
            let lines = ["topo: until has passed, so the slot would draw the default; nothing was drawn"] + judging
            return .refused(lines.joined(separator: "\n") + "\n")
        }
        let images: @Sendable (String) -> Data? = { store.imageData(slot: slot, name: $0) }
        let missing = WidgetPreview.missingImages(document, at: now, images: images)
        let phone = await drawing(store)
        let drawn = await MainActor.run { () -> (pictures: [(surface: String, png: Data, line: String)], blank: [String], undrawn: [String], unfilled: [WidgetFamilyName]) in
            let appearance = named ?? appearance()
            let canvas = canvas()
            let (tiles, unfilled) = WidgetPreview.tiles(document, slot: slot, at: now, on: phone, appearance: appearance,
                                                        images: images)
            var pictures: [(surface: String, png: Data, line: String)] = []
            var blank: [String] = [], undrawn: [String] = []
            for tile in tiles {
                switch PreviewSheet.draw(tile, on: canvas) {
                case .success(let png):
                    pictures.append((tile.surface, png, PreviewSheet.layout(tile, on: canvas).caption.joined(separator: " | ")))
                case .failure(.blank):
                    blank.append(tile.surface)
                case .failure(.unrendered):
                    undrawn.append(tile.surface)
                }
            }
            return (pictures, blank, undrawn, unfilled)
        }
        await rendered()
        let home = home()
        let written: PreviewWritten
        if let remote = RemotePreview.current {
            // A hub's call: the pictures go to records named for the call, and nothing into the guest's home.
            written = await remote.keep(drawn.pictures.map(\.png), login: login)
        } else {
            written = await MainActor.run {
                // The login judged with nothing awaited between it and the first write, and a call
                // the tool service gave up on writes nothing.
                guard login.isCurrent else { return .ended }
                guard !Task.isCancelled else { return .givenUp }
                PreviewFiles.sweep(under: home)
                do {
                    return .paths(try PreviewFiles.write(drawn.pictures.map { ($0.surface, $0.png) }, slot: slot, at: now, under: home))
                } catch let failure as ToolFailure {
                    return .failed(failure.text)
                } catch {
                    return .failed(error.localizedDescription)
                }
            }
        }
        let paths: [String]
        switch written {
        case .paths(let made): paths = made
        case .ended: return .failed("topo: the login this call came from has ended; nothing was drawn\n")
        case .givenUp: return PhoneTool.late
        case .failed(let why): return .failed("topo: the pictures could not be written: \(why)\n")
        }
        var lines = ["preview: \(slot): nothing was set; topo widget set \(slot) with the same document puts it live"]
        lines += zip(paths, drawn.pictures).map { "\($0) | \($1.line)" }
        if !drawn.unfilled.isEmpty {
            lines.append("not filled: " + drawn.unfilled.map(\.rawValue).joined(separator: ", ") + " (no tree of their own and no default)")
        }
        lines += drawn.blank.map { "blank: \($0): preview drew nothing" }
        lines += drawn.undrawn.map { "blank: \($0): the picture could not be drawn" }
        lines += missing.map { "image: \($0): slot \(slot) has none; drawn as the missing picture until topo widget image \(slot) \($0) PATH" }
        // A family said to be blank at this moment is said why, or from when it is not, beside it.
        lines += judged.layout + judged.blank.map(\.line)
        if let refusal = judged.refusal { lines.append("refused: the phone's topo widget set would refuse it: \(refusal)") }
        lines += judging
        if RemotePreview.current == nil { lines.append(WidgetTool.showThem) }
        let said = lines.joined(separator: "\n") + "\n"
        return judged.notes.isEmpty && judged.refusal == nil && drawn.undrawn.isEmpty ? .ok(said) : .refused(said)
    }

    private func clear(_ slot: String?, _ store: SurfaceStore) async -> ToolReply {
        await edits(store).clear(slot)
    }

    /// Each slot's record owed what the write will owe, before its files are written
    /// (`SurfaceSync.expect`).
    private func expect(_ slots: [String], _ owed: SurfaceOwed) async throws {
        try await MainActor.run { for slot in slots { try sync().expect(slot: slot, owed) } }
    }

    /// One reload of the timelines, and each slot's record owed what the write changed: the whole
    /// slot, an image, or a clear.
    private func changed(_ slots: [String], _ owed: SurfaceOwed) async {
        await MainActor.run {
            reloader().reload()
            for slot in slots { owed == .clear ? sync().cleared(slot: slot) : sync().changed(slot: slot, owed) }
        }
    }

    /// Why the mind may not write `slot`: `_default` is the app's, and no other name outside the
    /// pattern is one.
    static func refusal(slot: String) -> String? { WidgetSlotEdits.refusal(slot: slot) }

    // MARK: Images

    typealias ImageRefusal = WidgetSlotEdits.ImageRefusal

    private func image(slot: String, name: String, path: String, _ store: SurfaceStore) async -> ToolReply {
        let home = home()
        return await edits(store).image(slot: slot, name: name) { try Self.png(at: path, under: home) }
    }

    /// The image at the guest's `path`, re-encoded as PNG: read through a descriptor opened
    /// beneath `home` with no link followed anywhere along it, so a link in the guest's home can
    /// reach nothing outside it, and judged by its bytes, its type and its size before it is decoded.
    static func png(at path: String, under home: URL) throws -> Data {
        guard path == guestHome || path.hasPrefix(guestHome + "/") else {
            throw ImageRefusal("\(path) is not under \(guestHome)")
        }
        let parts = path.dropFirst(guestHome.count).split(separator: "/", omittingEmptySubsequences: true)
        guard !parts.isEmpty else { throw ImageRefusal("\(path) names no file") }
        guard !parts.contains(where: { $0 == ".." || $0 == "." }) else { throw ImageRefusal("\(path) climbs with . or ..") }
        let base = open(home.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard base >= 0 else { throw ImageRefusal("the guest's home cannot be opened") }
        defer { close(base) }
        let file = openat(base, parts.joined(separator: "/"), O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard file >= 0 else {
            throw ImageRefusal(errno == ELOOP ? "\(path) goes through a link" : "\(path) cannot be opened: \(String(cString: strerror(errno)))")
        }
        return try WidgetSlotEdits.png(file: file, path: path)
    }

    // MARK: Placed widgets

    static func currentConfigurations() async -> [(family: String, slot: String?)] {
        let infos: [WidgetInfo] = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { continuation.resume(returning: (try? $0.get()) ?? []) }
        }
        return infos.filter { $0.kind == SurfaceStore.kind }.map { info in
            (WidgetFamilyName(info.family).rawValue, info.widgetConfigurationIntent(of: SurfaceConfiguration.self)?.slot)
        }
    }
}

/// What a `run` action's call is judged by when it is set, the tap judging it again in full: any
/// `topo` call, read by its own tool's argument reader (`ArgumentReading`), and for `home` against
/// the homes HomeKit has already loaded — never asking the person and never waiting. Nothing is
/// refused for what it does: a call is refused only when it is malformed, a note saying why. One
/// that sets a lock's or a door's target, or runs a scene that does, asks for unlock at the tap.
/// What cannot be judged without asking, or has no reader, is kept and marked unchecked.
struct WidgetRunJudge: Sendable {
    var home: HomeTool?
    /// The tools a call may name: the guest's table, read as the call is judged, since the
    /// judge is made before the table it is a row of.
    var tools: @Sendable () async -> [any Tool] = { [] }

    typealias Verdict = WidgetRunVerdict

    /// A control's run, a toggle's in both of the forms a tap can give it; anything else is ok.
    /// A refusal of either form refuses it; else unchecked in either is said, and unlock in either
    /// asks for unlock.
    func judge(_ control: WidgetControl) async -> Verdict {
        guard case .run = control.action else { return .ok }
        let forms = control.kind == .toggle ? [control.argv(turningOn: true), control.argv(turningOn: false)] : [control.argv()]
        return await judge(forms: forms.compactMap { $0 })
    }

    func judge(forms: [[String]]) async -> Verdict {
        var verdict = Verdict.ok
        for argv in forms {
            verdict = verdict.and(await judge(argv))
            if verdict.refused != nil { return verdict }
        }
        return verdict
    }

    func judge(_ argv: [String]) async -> Verdict {
        if let refusal = WidgetAction.refusal(argv) { return .refused(refusal) }
        let name = argv[0]
        let rest = Array(argv.dropFirst())
        let tools = await tools()
        if name == "help" { return .ok }
        let unlock = WidgetAction.run(argv).unlockReason
        guard !tools.isEmpty else { return .unchecked("topo \(name) is judged at the tap", unlock: unlock) }
        guard let tool = tools.first(where: { $0.name == name }) else {
            return .refused("names topo \(name), and there is no such tool: " + tools.map(\.name).joined(separator: ", "))
        }
        do {
            switch name {
            case "home":
                let home = self.home ?? (tool as? HomeTool)
                guard let home else { return .unchecked("home is judged at the tap", unlock: unlock) }
                let call = try home.parse(rest)
                guard let homes = await MainActor.run(body: { home.home.loadedHomes }) else {
                    return .unchecked("HomeKit has not loaded a home on this launch, so it is judged in full at the tap; a lock's or a door's target named by id runs only unlocked",
                                      unlock: unlock)
                }
                guard !homes.isEmpty else { return .refused("names a home, and no home is set up on this phone") }
                try HomeTool.judge(call, in: homes, refusing: [])
                do {
                    try HomeTool.judge(call, in: homes, refusing: HomeTool.widgetRefused)
                } catch {
                    return .unlock("sets a lock's or a door's target, or runs a scene that does or that cannot be read")
                }
            case "look":
                if let refusal = LookTool.refusal(rest) { return .refused(refusal) }
            default:
                guard let reading = tool as? any ArgumentReading else {
                    return .unchecked("topo \(name) has no reader to judge a call by before it runs, so it is judged at the tap",
                                      unlock: unlock)
                }
                try reading.read(rest)
            }
        } catch {
            return .refused(Self.describe(error))
        }
        return unlock.map(Verdict.unlock) ?? .ok
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case let failure as ToolFailure: failure.text
        case let misuse as Misuse: misuse.text
        case let refusal as Arguments.Refusal: refusal.description
        default: error.localizedDescription
        }
    }
}

/// A tool whose calls can be read without being run: the reader its own run starts with, which
/// is what a widget's `run` is judged by at `set`. A call it does not take is thrown.
protocol ArgumentReading: Tool {
    func read(_ arguments: [String]) throws
}

extension HomeTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension NotifyTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension RemindersTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension CalendarTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension TimerTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension MapsTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension PerfTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension ContactsTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension ScreenTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension FilesTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension LogTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension PhotosTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }
extension MusicTool: ArgumentReading { func read(_ arguments: [String]) throws { _ = try parse(arguments) } }

/// What became of a preview's pictures.
enum PreviewWritten { case paths([String]), ended, givenUp, failed(String) }

/// Where a preview a hub's call asked for keeps its pictures: in `Attachment` records named for
/// the call (`PreviewImages`), which the hub fetches and places in its own mind's home. Set only by
/// `RemoteCallRunner` around the call's run, in-process: the tool service never sets it, so no
/// argument of the guest's own `topo` can ask for a record to be written.
struct RemotePreview: Sendable {
    @TaskLocal static var current: RemotePreview?

    let call: String
    let save: @Sendable (_ n: Int, _ png: Data) async throws -> Void

    /// Saves each picture in turn, the login and the bound judged before each save, so a call
    /// whose login ended or that was given up on saves nothing more. Answers the records' names.
    func keep(_ pictures: [Data], login: LoginLife.Epoch) async -> PreviewWritten {
        guard pictures.count <= PreviewImages.most else {
            return .failed("more pictures than a call carries (\(PreviewImages.most))")
        }
        var names: [String] = []
        for (index, png) in pictures.enumerated() {
            guard await login.isCurrent else { return .ended }
            guard !Task.isCancelled else { return .givenUp }
            do {
                try await save(index + 1, png)
            } catch {
                return .failed("picture \(index + 1) could not be saved to iCloud")
            }
            names.append(PreviewImages.recordID(call: call, n: index + 1).name)
        }
        return .paths(names)
    }
}
