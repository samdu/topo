import Foundation
import TopoTools

/// `topo thing`: the Things in the memory, and putting one in front of the person. Making and
/// changing one is writing its files (`GuestTools.thingsSkill`).
struct ThingTool: Tool {
    /// The memory's Things, once what the guest has just written is read.
    let things: @MainActor @Sendable () async -> [Thing]
    let desk: ThingsDesk

    let name = "thing"
    let summary = "the Things you made for the person: list them, or open one beside the chat"
    let usage = """
    topo thing list                     every Thing: its folder's name, title and what it shows, or what is wrong with it
    topo thing show NAME                open that Thing in front of the person, once its files are written
    topo thing shelf                    show the shelf of all of them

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
        default:
            return .usage("topo: thing takes list, show NAME or shelf\n\n\(usage)\n")
        }
    }

    private static func line(_ thing: Thing) -> String {
        let what = thing.trouble.map { "cannot be shown: \($0)" } ?? thing.address?.absoluteString
            ?? (thing.reaches.isEmpty ? "a page of its own" : "a page of its own, connected to " + thing.reaches.map(\.address.text).joined(separator: ", "))
        return "\(thing.slug)\t\(thing.title)\t\(what)\(thing.isBriefed ? "" : "; it has no \(Thing.brief)")"
    }
}
