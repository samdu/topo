import Foundation
import TopoCore
import TopoTools

/// A widget's or a Live Activity's preview on the hub (`topo widget preview`, `topo activity preview`,
/// and either after `topo --device NAME`): the phone draws the pictures, since the views are the phone's and the Mac has none (`docs/plans/preview-in-app.md`, §5). A call to the phone
/// (`RemoteCall`) runs its own `preview`, which saves each picture as an `Attachment`
/// record named for the call (`PreviewImages`); this fetches each by an ID made from the call's own
/// id, takes it only when the record is named for the call and was saved by the phone the call
/// went to, places it in the mind's home under `previews/<call>/` with no link followed
/// (`MindAttachments.place`), and deletes it. Nothing is set or started: the phone answers as
/// `set` or `start` would judge.
///
/// The hub's `topo widget set` asks the same phone for its layout check alone (`check`).
public struct HubPreviews: Sendable {
    public let hub: DeviceID
    public let database: any ZoneDatabase
    public let devices: @Sendable () async -> [Device]
    /// The mind's working directory: the paths printed are from it.
    public let work: URL
    /// The call to the phone (`DeviceCalls.call`). A suite's stands in.
    var call: @Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall
    /// The call `check` makes: one the phone does not take soon is cancelled, and none shows the
    /// person an alert, since the slot is written without it. A suite's stands in.
    var ask: @Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall
    /// How long `check` waits in all. A call the phone took is waited for past the time the tool
    /// service gives `topo` (`ToolService.defaultBound`), which would lose the write with the check.
    var checkBound: Duration

    /// How long the phone is given to take a check.
    public static let checkClaim: TimeInterval = 12
    public static let folder = "previews"

    /// The answer's last line, as the phone's (`WidgetTool.showThem`).
    public static let showThem = "show: the person sees a picture only when your reply carries it as ![caption](path), one for each that matters; one you only Read is not shown"

    public init(hub: DeviceID, database: any ZoneDatabase, devices: @escaping @Sendable () async -> [Device], work: URL,
         alertAfter: @escaping @Sendable () -> TimeInterval = { 6 },
         checkClaim: TimeInterval = Self.checkClaim, checkBound: Duration = .seconds(30),
         call: (@Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall)? = nil,
         ask: (@Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall)? = nil) {
        self.hub = hub
        self.database = database
        self.devices = devices
        self.work = work
        self.call = call ?? { argv, phone in
            try await DeviceCalls.call(argv, on: phone, from: hub, in: database, alertAfter: alertAfter(),
                                       alert: argv.first == "activity" ? "Drawing a Live Activity preview" : "Drawing a widget preview")
        }
        self.checkBound = checkBound
        self.ask = ask ?? { argv, phone in
            try await DeviceCalls.call(argv, on: phone, from: hub, in: database.answering(within: 8), claimWithin: checkClaim, alertAfter: -1, alert: "")
        }
    }

    /// The phone last seen, which draws the previews and makes the checks.
    private func phone() async -> Device? {
        await devices().filter { $0.id != hub && $0.kind == .phone }.max { $0.seenAt < $1.seenAt }
    }

    /// Runs `widget check` on the phone last seen for slot `slot` and the document `text`: what the
    /// phone's own `set` would find of its layout. It answers by `checkBound`, whatever it is still
    /// waiting on: the read of the person's devices is iCloud's as much as the call is.
    public func check(slot: String, text: String) async -> DeviceAnswer {
        let (mark, answer) = await Bounded.within(checkBound) { await asked(slot: slot, text: text) }
            ?? ("late", .unasked("the phone's answer did not come in time"))
        // Marked with no answer too, so how often a phone misses its time can be read.
        Perf.mark("hub.check \(mark)")
        return answer
    }

    /// `check` with no bound of its own, and what its mark says.
    private func asked(slot: String, text: String) async -> (mark: String, answer: DeviceAnswer) {
        // A read of the devices that failed answers none too, so this says only what was found.
        guard let phone = await phone() else { return ("no phone", .unasked("no phone with Topo was found on this Apple ID")) }
        do {
            let answer = try await ask(["widget", "check", slot, text], phone.id)
            return ("status=\(answer.status ?? -1) \(answer.evidence ?? "")",
                    .answered(status: Int32(answer.status ?? Int64(ToolReply.failed)), text: answer.text ?? ""))
        } catch RemoteCalls.Failure.busy {
            return ("busy", .unasked("\(phone.name) is still on the call before this one"))
        } catch RemoteCalls.Failure.unclaimed {
            return ("unclaimed", .unasked("\(phone.name) did not pick the check up"))
        } catch RemoteCalls.Failure.unanswered {
            return ("unanswered", .unasked("\(phone.name) took the check and did not answer in time"))
        } catch {
            return ("unreachable", .unasked("iCloud could not be reached to ask \(phone.name)"))
        }
    }

    /// The tools whose `preview` draws pictures.
    static let drawing: Set<String> = ["widget", "activity"]

    /// Whether a call to a device is a preview, whose pictures are this Mac's to fetch.
    public static func isPreview(_ argv: [String]) -> Bool {
        argv.count > 1 && argv[1] == "preview" && drawing.contains(argv[0])
    }

    /// Runs `tool`'s `preview` with `arguments` (the slot, the document and any flag) on `device`,
    /// or on the phone last seen, and answers its words with each record's name replaced by the
    /// picture's path.
    public func preview(_ arguments: [String], of tool: String = "widget", on device: Device? = nil) async -> ToolReply {
        var target = device
        if target == nil { target = await self.phone() }
        guard let phone = target else {
            return .failed("topo: no phone has Topo on this Apple ID, and the preview is drawn on the phone; nothing was drawn\n")
        }
        do {
            let answer = try await call([tool, "preview"] + arguments, phone.id)
            return await placed(answer, from: phone, by: tool, closing: Self.showThem)
        } catch {
            return DeviceCalls.failed(error, on: phone.name,
                                      unclaimed: ", so nothing was drawn. It runs at once while Topo is open on the phone.",
                                      unanswered: "; any picture it drew is let go within the hour")
        }
    }

    /// The device's words with each picture it saved for the call fetched, placed and named by its
    /// path, and `closing` last when there is one.
    func placed(_ answer: RemoteCall, from phone: Device, by tool: String, closing: String? = nil) async -> ToolReply {
        let status = Int32(answer.status ?? Int64(ToolReply.failed))
        var lines = (answer.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        var placed = 0
        for n in 1...PreviewImages.most where !Task.isCancelled {
            let name = PreviewImages.recordID(call: answer.id, n: n).name
            // The line the phone answered for the picture, if it named one: its caption is kept.
            guard let index = lines.firstIndex(where: { $0 == name || $0.hasPrefix(name + " | ") }) else { break }
            let data: Data?
            do {
                data = try await PreviewImages.fetch(call: answer.id, n: n, from: phone.id, in: database)
            } catch {
                lines[index] = "picture \(n): iCloud could not be reached for it; it is let go within the hour"
                continue
            }
            guard let data,
                  let (path, _) = try? MindAttachments.place(data, nonce: answer.id.lowercased(), name: "\(n).png",
                                                            under: work, in: Self.folder) else {
                lines[index] = "picture \(n): not the phone's picture for this call, or it could not be placed; it is let go within the hour"
                continue
            }
            try? await database.delete([PreviewImages.recordID(call: answer.id, n: n)])
            // Printed from the working directory: the absolute path has a space (`Application
            // Support`), which a markdown image's path cannot carry unbracketed.
            let shown = path.hasPrefix(work.path + "/") ? String(path.dropFirst(work.path.count + 1)) : path
            lines[index] = shown + lines[index].dropFirst(name.count)
            placed += 1
        }
        if placed > 0, let closing { lines.append(closing) }
        Perf.mark("hub.preview \(tool) status=\(status) placed=\(placed) \(answer.evidence ?? "")")
        return ToolReply(status: status, text: lines.joined(separator: "\n") + "\n")
    }
}
