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
    /// Where Topo stands: a push or a turn behind the lock runs this with nothing on the screen.
    var state: @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState }

    /// How long a hub's `show` waits for a Thing iCloud Drive has not brought yet, and how often it
    /// looks. A hub whose vault is in iCloud Drive says `--arriving`, since it has just seen the Thing
    /// on its side; any other name that is not here is answered at once.
    var arrival: (bound: Duration, every: Duration) = (.seconds(15), .seconds(1))
    static let arriving = "--arriving"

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
            return .ok(all.isEmpty ? "no Things yet\n" : all.map(\.line).joined(separator: "\n") + "\n")
        case ("shelf", 1):
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(nil)
            return .ok(await onScreen() ? "the shelf is open\n" : "the shelf \(Self.later)\n")
        case ("show", 2), ("show", 3) where arguments.last == Self.arriving:
            var all = await things()
            if arguments.count == 3 {
                let end = ContinuousClock.now + arrival.bound
                while all.first(where: { $0.slug == arguments[1] }).map({ $0.trouble != nil }) ?? true, ContinuousClock.now < end {
                    guard (try? await Task.sleep(for: arrival.every)) != nil else { return PhoneTool.late }
                    all = await things()
                }
                if !all.contains(where: { $0.slug == arguments[1] }) {
                    return .failed("topo: \(arguments[1]) has not reached the phone yet: iCloud Drive brings it when it brings it, so show it again in a while\n")
                }
            }
            guard let thing = all.first(where: { $0.slug == arguments[1] }) else {
                return .failed("topo: there is no Thing named \(arguments[1]) in memory/things (\(all.isEmpty ? "there are none" : "there are: " + all.map(\.slug).joined(separator: ", ")))\n")
            }
            if let trouble = thing.trouble { return .failed("topo: \(thing.slug) cannot be shown: \(trouble)\n") }
            guard !Task.isCancelled else { return PhoneTool.late }
            await desk.show(thing.slug)
            return .ok(await onScreen() ? "open: \(thing.title)\n" : "\(thing.title) \(Self.later)\n")
        default:
            return .usage("topo: thing takes list, show NAME or shelf\n\n\(usage)\n")
        }
    }

    /// Topo is behind another app or the lock, so what was asked for is there and nobody sees it yet.
    static let later = "is not on the screen, since Topo is not open on this device: it is what they see when they next open Topo and go to the Things"

    private func onScreen() async -> Bool { await state() != .background }
}
