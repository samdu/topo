import Foundation
import TopoCore
import TopoTools
import UIKit

/// `topo thing`: the Things in the memory, and putting one in front of the person. Making and
/// changing one is writing its files (`GuestTools.thingsSkill`).
struct ThingTool: Tool {
    /// The memory's Things, once what the guest has just written is read.
    let things: @MainActor @Sendable () async -> [Thing]
    let desk: ThingsDesk
    /// The agents a Thing's folder holds the transcripts of, nil when it cannot be read.
    let agents: @MainActor @Sendable (_ slug: String) async -> [ThingAgent]?
    /// Puts one where the conversation finds it, answering why it could not.
    let putBack: @MainActor @Sendable (ThingAgent) async -> String?
    /// Where Topo stands: a turn behind the lock or another app runs this with nothing on the screen.
    var state: @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }
    /// One of a Thing's files that is not text.
    var file: @MainActor @Sendable (_ name: String, _ slug: String) async -> Data? = { _, _ in nil }
    var place: @MainActor @Sendable (_ slug: String, _ pinned: Bool?, _ archived: Bool?) async -> Bool = { _, _, _ in false }
    var home: @Sendable () -> URL = { GuestResident.homeDirectory }
    /// How long a hub's call waits for iCloud Drive to bring what the hub has just written, well within
    /// the time a call has (`ToolService.defaultBound`), a page's own (`ThingCamera.patience`) after it.
    var arrival: Duration = .seconds(25)
    var between: Duration = .seconds(1)

    let name = "thing"
    let summary = "the Things you made for the person: list them, or open one beside the chat"
    let usage = """
    topo thing list                     every Thing: its folder's name, title and what it shows, or what is wrong with it
    topo thing show NAME                open that Thing in front of the person, once its files are written
    topo thing draw NAME [WIDTH...] [--appearance light|dark]
                                        draw that Thing without the person seeing it, the whole page to its end,
                                        at each width in points, 240 to 950, at most 4 (320, the width it has on
                                        this screen and 700 when none is named), in this phone's appearance
                                        when none is named: a PNG for each piece, to Read, and in words
                                        what does not fit and what scrolls inside a box of its own; not for a live page
    topo thing look NAME                the part of it the person has scrolled to, as it stands, as PNGs, and in words what is
                                        scrolled out of sight
    topo thing shelf                    show the shelf of all of them
    topo thing pin NAME                 keep it above the rest of the shelf, which has the last changed first; unpin NAME takes that back
    topo thing archive NAME             put it out of the way with its folder kept; unarchive NAME brings it back
    topo thing agents NAME              the agents that worked on it: each one's id, when, and what for
    topo thing resume NAME ID           make that agent one you can go on with, by SendMessage to its ID

    A Thing is a folder in memory/things; your `things` skill says how to make one.
    """

    func run(_ arguments: [String]) async -> ToolReply {
        guard RemotePreview.current != nil else { return await answer(arguments) }
        return await answerHub(arguments)
    }

    // MARK: A hub's call

    /// Any writer of the private database can make one, so it is held to `Thing.fromAHub`.
    private func answerHub(_ arguments: [String]) async -> ToolReply {
        guard let what = arguments.first, Thing.fromAHub.contains(what) else {
            return .refused("topo: a Mac may ask this device for thing \(Thing.fromAHub.sorted().joined(separator: ", ")) and no more\n")
        }
        var arguments = arguments
        var wanted: Thing.Version?
        if let flag = arguments.firstIndex(of: Thing.versionFlag) {
            guard flag == arguments.count - 2, let version = Thing.Version(arguments[flag + 1]) else { return .usage("topo: \(Thing.versionFlag) takes a version, last\n") }
            wanted = version
            arguments.removeLast(2)
        }
        guard what != "shelf", arguments.count > 1 else { return await answer(arguments) }
        let slug = arguments[1]
        // What is on the screen is the thing asked about, so it is not waited for.
        let here = await arrived(slug, wanted, within: what == "look" ? .zero : arrival)
        guard !Task.isCancelled else { return PhoneTool.late }
        guard let here else { return .failed("topo: \(slug) has not reached this device yet; iCloud Drive brings it in its own time. Try again in a minute\n") }
        // The picture would go to the Mac of a page the person may be signed in to.
        if what == "look", here.address != nil { return .refused("topo: \(slug) is a live page, and a Mac may not look at one; ask the person what they see\n") }
        var notes = ""
        if let wanted, wanted.page != here.version.page {
            guard what == "look" else { return .failed("topo: this device still has \(slug) as it was before your last change, so nothing was done; iCloud Drive brings the change in its own time. Try again in a minute\n") }
            notes += "This device still has it as it was before your last change.\n"
        }
        if let wanted, wanted.data != here.version.data { notes += "Its \(Thing.data) is not the same here as on your Mac: one of the two is still on its way.\n" }
        var reply = await answer(arguments)
        if reply.status == ToolReply.ok { reply = .ok(reply.text + notes) }
        return reply
    }

    /// The Thing, once its page is the one wanted; as it is here when that has not come in time, and
    /// nil with none here.
    private func arrived(_ slug: String, _ wanted: Thing.Version?, within patience: Duration) async -> Thing? {
        let end = ContinuousClock.now + patience
        while true {
            let here = await things().first { $0.slug == slug }
            if let here, wanted == nil || here.version.page == wanted?.page { return here }
            guard wanted != nil, ContinuousClock.now < end, !Task.isCancelled else { return here }
            try? await Task.sleep(for: between)
        }
    }

    private func answer(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case ("list", 1):
            let all = await things()
            return .ok(all.isEmpty ? "no Things yet\n" : all.map(\.line).joined(separator: "\n") + "\n")
        case ("shelf", 1):
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(nil)
            return .ok(await onScreen() ? "the shelf is open\n" : "the shelf \(Self.later)\n")
        case ("show", 2):
            let all = await things()
            guard let thing = all.first(where: { $0.slug == arguments[1] }) else {
                return .failed("topo: there is no Thing named \(arguments[1]) in memory/things (\(all.isEmpty ? "there are none" : "there are: " + all.map(\.slug).joined(separator: ", ")))\n")
            }
            if let trouble = thing.trouble { return .failed("topo: \(thing.slug) cannot be shown: \(trouble)\n") }
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(thing.slug)
            return .ok((await onScreen() ? "open: \(thing.title)\n" : "\(thing.title) \(Self.later)\n") + Self.onBrief(thing))
        case ("look", 2):
            return await picture(arguments[1], as: "open") { thing in
                var seen = try await ThingCamera.live(thing.slug)
                if ThingsPlan.plan(for: Self.screen.size, inFront: desk.inFront, putAway: desk.putAway) == .chat {
                    seen.notes.insert("the chat is in front of it now; this is the page behind, where they left it", at: 0)
                }
                return [seen]
            }
        case ("draw", 2...):
            guard let asked = Self.asked(Array(arguments.dropFirst(2))) else { return .usage("topo: thing draw takes NAME, at most 4 widths from 240 to 950 and --appearance light or dark\n") }
            let file = file
            return await picture(arguments[1], as: "drawn") { thing in
                let widths = asked.widths.isEmpty ? usualWidths(for: thing.slug) : asked.widths
                let dark = asked.dark ?? (PreviewSheet.Appearance.current == .dark)
                let drawing = widths.map { width in Task { try await ThingCamera.draw(thing, width: width, dark: dark, other: file) } }
                // One that fails ends the others.
                defer { drawing.forEach { $0.cancel() } }
                return try await withTaskCancellationHandler {
                    var seen: [ThingCamera.Seen] = []
                    for one in drawing { seen.append(try await one.value) }
                    return seen
                } onCancel: { drawing.forEach { $0.cancel() } }
            }
        case ("pin", 2), ("unpin", 2), ("archive", 2), ("unarchive", 2):
            let (what, slug) = (arguments[0], arguments[1])
            guard await things().contains(where: { $0.slug == slug }) else { return .failed("topo: there is no Thing named \(slug)\n") }
            guard !Task.isCancelled else { return PhoneTool.late }
            let done = what.hasSuffix("pin") ? await place(slug, what == "pin", nil) : await place(slug, nil, what == "archive")
            guard done else { return .failed("topo: it was not done: the memory's folder cannot be written to now, or the page has a \(Thing.shelf) of its own\n") }
            return .ok("done: \(what) \(slug)\n")
        case ("agents", 2), ("resume", 3):
            let slug = arguments[1]
            guard await things().contains(where: { $0.slug == slug }) else { return .failed("topo: there is no Thing named \(slug)\n") }
            guard let all = await agents(slug) else { return .failed("topo: the memory's folder cannot be read now\n") }
            guard arguments[0] == "resume" else {
                return .ok(all.isEmpty ? "no agent's transcript is kept here; one is a few minutes after its agent ends, once the memory syncs, and a sign-out may have taken older ones\n" : all.map(Self.line).joined(separator: "\n") + "\n")
            }
            guard let agent = all.first(where: { $0.id == arguments[2] }) else {
                return .failed("topo: \(slug) has no agent \(arguments[2]); `topo thing agents \(slug)` lists them\n")
            }
            guard !Task.isCancelled else { return PhoneTool.late }
            if let why = await putBack(agent) { return .failed("topo: \(why)\n") }
            return .ok("ready: go on with it by SendMessage to \(agent.id)\n")
        default:
            return .usage("topo: thing takes list, show NAME, draw NAME, look NAME, shelf, pin, unpin, archive or unarchive NAME, agents NAME or resume NAME ID\n\n\(usage)\n")
        }
    }

    private static func onBrief(_ thing: Thing) -> String {
        if thing.briefIsAway { return "Its \(Thing.brief) is not on this device yet: do not write one over it.\n" }
        return thing.isBriefed ? "" : "It has no \(Thing.brief) yet, which every Thing has: write it.\n"
    }

    /// Topo is behind another app, the lock or a panel of the system's, or on its way there, so what was asked for is there and nobody sees it yet.
    static let later = "is not on the screen, since Topo is not in front on this device: it is what they see when they are next in Topo and go to the Things"

    private func onScreen() async -> Bool { await state() == .active }

    // MARK: Pictures

    static func asked(_ arguments: [String]) -> (widths: [Int], dark: Bool?)? {
        var rest = arguments[...], widths: [Int] = [], dark: Bool?
        while let one = rest.popFirst() {
            if one == "--appearance" {
                guard dark == nil, let named = rest.popFirst(), ["light", "dark"].contains(named) else { return nil }
                dark = named == "dark"
            } else {
                guard let width = Int(one), ThingCamera.widths.contains(width), widths.count < 4 else { return nil }
                if !widths.contains(width) { widths.append(width) }
            }
        }
        return (widths, dark)
    }

    @MainActor private static var screen: CGRect {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.bounds }.first ?? CGRect(x: 0, y: 0, width: 402, height: 874)
    }

    /// The narrowest phone, the width a Thing has here, and half a large iPad.
    @MainActor func usualWidths(for slug: String) -> [Int] {
        let screen = Self.screen
        // Open, it has what the divider and the fold leave it; closed, what the divider will.
        let open = ThingHost.opened[slug]?.host?.web.flatMap { $0.window == nil ? nil : Int($0.bounds.width) }
        let plan = ThingsPlan.plan(for: screen.size, inFront: true, putAway: false)
        let here = open ?? Int(plan.frames(in: screen, chatFirst: desk.chatFirst, share: desk.share(for: plan, folded: false)).things.width)
        return [320, min(max(here, ThingCamera.widths.lowerBound), ThingCamera.widths.upperBound), 700].reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private func picture(_ slug: String, as how: String, _ take: @MainActor (Thing) async throws -> [ThingCamera.Seen]) async -> ToolReply {
        guard let login = ToolCall.context as? LoginLife.Epoch else { return .failed("topo: this call carries no login; nothing was drawn\n") }
        guard let thing = await things().first(where: { $0.slug == slug }) else { return .failed("topo: there is no Thing named \(slug)\n") }
        if let trouble = thing.trouble { return .failed("topo: \(slug) cannot be shown: \(trouble)\n") }
        let all: [ThingCamera.Seen]
        do { all = try await take(thing) } catch let refusal as ThingRefusal {
            return .failed("topo: \(refusal.words)\n")
        } catch {
            return .failed("topo: the page could not be pictured: \(error.localizedDescription)\n")
        }
        var pictures = PreviewPictures()
        for seen in all {
            for (index, piece) in seen.pieces.enumerated() {
                pictures.drawn.append(("w\(seen.width)p\(index + 1)", piece.png,
                                       "\(seen.width) points wide, piece \(index + 1) of \(seen.pieces.count), \(piece.from) to \(piece.to) of \(seen.height)"))
            }
        }
        var left = 0
        if RemotePreview.current != nil, pictures.drawn.count > PreviewImages.most {
            left = pictures.drawn.count - PreviewImages.most
            pictures.drawn.removeLast(left)
        }
        switch await pictures.keep(slot: String(slug.prefix(32)), at: Date(), under: home(), login: login) {
        case .answered(let reply): return reply
        case .kept(let paths):
            let notes = all.flatMap { seen in seen.notes.map { "at \(seen.width): \($0)" } }
            return .ok((["\(how): \(thing.title)"] + pictures.lines(paths) + notes
                        + (left == 0 ? [] : ["\(left) more were drawn and not sent, a call carrying \(PreviewImages.most) at most: ask for one width at a time."]) + ["Read each picture; the person sees none of them."]).joined(separator: "\n") + "\n")
        }
    }

    private static func line(_ agent: ThingAgent) -> String {
        "\(agent.id)\t\(agent.changed.formatted(.iso8601))\t\(agent.isFork ? "a fork" : "new")\t\(agent.purpose)"
    }
}
