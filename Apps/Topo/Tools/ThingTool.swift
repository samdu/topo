import Foundation
import UIKit
import TopoCore
import TopoTools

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
    /// One of a Thing's files that is not text.
    var file: @MainActor @Sendable (_ name: String, _ slug: String) async -> Data? = { _, _ in nil }
    var place: @MainActor @Sendable (_ slug: String, _ pinned: Bool?, _ archived: Bool?) async -> Bool = { _, _, _ in false }
    var delete: @MainActor @Sendable (_ slug: String) async -> Bool = { _ in false }
    var home: @Sendable () -> URL = { GuestResident.homeDirectory }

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
    topo thing delete NAME              delete its folder and all it has kept, on every device, for good
    topo thing agents NAME              the agents that worked on it: each one's id, when, and what for
    topo thing resume NAME ID           make that agent one you can go on with, by SendMessage to its ID

    A Thing is a folder in memory/things; your `things` skill says how to make one.
    """

    func run(_ arguments: [String]) async -> ToolReply {
        switch (arguments.first, arguments.count) {
        case ("list", 1):
            let all = await things()
            return .ok(all.isEmpty ? "no Things yet\n" : all.map(Self.line).joined(separator: "\n") + "\n")
        case ("shelf", 1):
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(nil)
            return .ok("the shelf is open\n")
        case ("show", 2):
            let all = await things()
            guard let thing = all.first(where: { $0.slug == arguments[1] }) else {
                return .failed("topo: there is no Thing named \(arguments[1]) in memory/things (\(all.isEmpty ? "there are none" : "there are: " + all.map(\.slug).joined(separator: ", ")))\n")
            }
            if let trouble = thing.trouble { return .failed("topo: \(thing.slug) cannot be shown: \(trouble)\n") }
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(thing.slug)
            return .ok("open: \(thing.title)\n" + (thing.isBriefed ? "" : "It has no \(Thing.brief) yet, which every Thing has: write it.\n"))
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
        case ("pin", 2), ("unpin", 2), ("archive", 2), ("unarchive", 2), ("delete", 2):
            let (what, slug) = (arguments[0], arguments[1])
            guard await things().contains(where: { $0.slug == slug }) else { return .failed("topo: there is no Thing named \(slug)\n") }
            guard !Task.isCancelled else { return PhoneTool.late }
            let done = switch what {
            case "pin", "unpin": await place(slug, what == "pin", nil)
            case "archive", "unarchive": await place(slug, nil, what == "archive")
            default: await delete(slug)
            }
            guard done else { return .failed("topo: the memory's folder could not be written to; it was not done\n") }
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
            return .usage("topo: thing takes list, show NAME, draw NAME, look NAME, shelf, pin, unpin, archive, unarchive or delete NAME, agents NAME or resume NAME ID\n\n\(usage)\n")
        }
    }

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
        switch await pictures.keep(slot: String(slug.prefix(32)), at: Date(), under: home(), login: login) {
        case .answered(let reply): return reply
        case .kept(let paths):
            let notes = all.flatMap { seen in seen.notes.map { "at \(seen.width): \($0)" } }
            return .ok((["\(how): \(thing.title)"] + pictures.lines(paths) + notes + ["Read each picture; the person sees none of them."]).joined(separator: "\n") + "\n")
        }
    }

    private static func line(_ agent: ThingAgent) -> String {
        "\(agent.id)\t\(agent.changed.formatted(.iso8601))\t\(agent.isFork ? "a fork" : "new")\t\(agent.purpose)"
    }

    private static func line(_ thing: Thing) -> String {
        let what = thing.trouble.map { "cannot be shown: \($0)" } ?? thing.address?.absoluteString
            ?? (thing.reaches.isEmpty ? "a page of its own" : "a page of its own, connected to " + thing.reaches.map(\.address.text).joined(separator: ", "))
        return "\(thing.slug)\t\(thing.title)\t\(what)\(thing.pinned ? "; pinned" : "")\(thing.archived ? "; archived" : "")\(thing.isBriefed ? "" : "; it has no \(Thing.brief)")"
    }
}
