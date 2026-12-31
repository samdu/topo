import Foundation
import TopoCore
import TopoTools

/// The part of the hub's `topo thing` that happens on one of the person's devices: a Thing put in
/// front of them, drawn, or looked at as they have it (`Thing.fromAHub`). A call to the device
/// (`RemoteCall`) runs its own `topo thing`, and the pictures come back as a preview's do
/// (`HubPreviews.placed`).
///
/// The mind writes a Thing's files here and iCloud Drive takes them to the device in its own time, so
/// the call says which version this Mac has, and the device waits for it or says it has not come.
public struct HubThings: Sendable {
    let previews: HubPreviews
    let things: @Sendable () async throws -> [Thing]
    /// The device the person last wrote to Topo from.
    let spoke: @Sendable () async -> DeviceID?
    var call: @Sendable (_ argv: [String], _ device: DeviceID) async throws -> RemoteCall

    /// How long a device has to take the call: with Topo on its screen it does in a second or two, and
    /// with Topo off it there is nothing to see. No alert is shown, since an agent draws again and again.
    public static let claim: TimeInterval = 20

    public init(previews: HubPreviews, things: @escaping @Sendable () async throws -> [Thing], spoke: @escaping @Sendable () async -> DeviceID?,
                call: (@Sendable (_ argv: [String], _ device: DeviceID) async throws -> RemoteCall)? = nil) {
        (self.previews, self.things, self.spoke) = (previews, things, spoke)
        self.call = call ?? { argv, device in
            try await DeviceCalls.call(argv, on: device, from: previews.hub, in: previews.database.answering(within: 8),
                                       claimWithin: Self.claim, alertAfter: -1, alert: "")
        }
    }

    /// Runs `thing` with `arguments` on `device`, or on the one the person last wrote from.
    public func run(_ arguments: [String], on device: Device? = nil) async -> ToolReply {
        guard let what = arguments.first, Thing.fromAHub.contains(what) else {
            return .usage("topo: only \(Thing.fromAHub.sorted().joined(separator: ", ")) are done on a device; leave --device out for the rest\n")
        }
        guard what == "shelf" ? arguments.count == 1 : arguments.count >= 2 else { return .usage("topo: thing \(what) takes \(what == "shelf" ? "nothing more" : "NAME")\n") }
        var argv = ["thing"] + arguments
        if what != "shelf" {
            do {
                let all = try await things()
                guard let thing = all.first(where: { $0.slug == arguments[1] }) else { return .failed("topo: there is no Thing named \(arguments[1]); topo thing list has them all\n") }
                if let trouble = thing.trouble { return .failed("topo: \(thing.slug) cannot be shown: \(trouble)\n") }
                argv += [Thing.versionFlag, thing.version.description]
            } catch { return .failed("topo: \(error)\n") }
        }
        var target = device
        if target == nil { target = await usual() }
        guard let target else { return .failed("topo: no iPhone or iPad with Topo was found on this Apple ID\n") }
        do {
            let answer = try await call(argv, target.id)
            // A build from before a hub could ask for it.
            if answer.status == Int64(ToolReply.usage), answer.text?.hasPrefix("topo: no tool called thing") == true {
                return .failed("topo: Topo on \(target.name) is too old for this; tell the person it needs an update\n")
            }
            let reply = await previews.placed(answer, from: target, by: "thing")
            return ToolReply(status: reply.status, text: "on \(target.name): \(reply.text)")
        } catch RemoteCalls.Failure.unclaimed {
            return ToolReply(status: ToolReply.unreachable, text: "topo: \(target.name) did not answer, so nothing was done there. It answers while Topo is on its screen: ask the person to open it\n")
        } catch {
            return DeviceCalls.failed(error, on: target.name, unclaimed: "", unanswered: "; it may or may not have been done")
        }
    }

    /// The iPhone or iPad the person last wrote from, or the one last seen.
    private func usual() async -> Device? {
        let all = await previews.devices().filter { $0.id != previews.hub && [.phone, .pad].contains($0.kind) }
        let last = await spoke()
        return all.first { $0.id == last } ?? all.max { $0.seenAt < $1.seenAt }
    }
}
