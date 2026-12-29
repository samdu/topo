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

    let name = "thing"
    let summary = "the Things you made for the person: list them, or open one beside the chat"
    let usage = """
    topo thing list                     every Thing: its folder's name, title and what it shows, or what is wrong with it
    topo thing show NAME                open that Thing in front of the person, once its files are written
    topo thing shelf                    show the shelf of all of them
    topo thing agents NAME              the agents that worked on it: each one's id, when, and what for
    topo thing resume NAME ID           make that agent one you can go on with, by SendMessage to its ID

    A Thing is a folder in memory/things; your `things` skill says how to make one.
    """

    func run(_ arguments: [String]) async -> ToolReply {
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
            return .ok((await onScreen() ? "open: \(thing.title)\n" : "\(thing.title) \(Self.later)\n") + (thing.isBriefed ? "" : "It has no \(Thing.brief) yet, which every Thing has: write it.\n"))
        case ("agents", 2), ("resume", 3):
            let slug = arguments[1]
            guard await things().contains(where: { $0.slug == slug }) else { return .failed("topo: there is no Thing named \(slug)\n") }
            guard let all = await agents(slug) else { return .failed("topo: the memory's folder cannot be read now\n") }
            guard arguments[0] == "resume" else {
                return .ok(all.isEmpty ? "no agent's transcript is kept yet\n" : all.map(Self.line).joined(separator: "\n") + "\n")
            }
            guard let agent = all.first(where: { $0.id == arguments[2] }) else {
                return .failed("topo: \(slug) has no agent \(arguments[2]); `topo thing agents \(slug)` lists them\n")
            }
            guard !Task.isCancelled else { return PhoneTool.late }
            if let why = await putBack(agent) { return .failed("topo: \(why)\n") }
            return .ok("ready: go on with it by SendMessage to \(agent.id)\n")
        default:
            return .usage("topo: thing takes list, show NAME, shelf, agents NAME or resume NAME ID\n\n\(usage)\n")
        }
    }

    private static func line(_ agent: ThingAgent) -> String {
        "\(agent.id)\t\(agent.changed.formatted(.iso8601))\t\(agent.isFork ? "a fork" : "new")\t\(agent.purpose)"
    }

    /// Topo is behind another app, the lock or a panel of the system's, or on its way there, so what was asked for is there and nobody sees it yet.
    static let later = "is not on the screen, since Topo is not in front on this device: it is what they see when they are next in Topo and go to the Things"

    private func onScreen() async -> Bool { await state() == .active }
}
