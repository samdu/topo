import Foundation
import TopoCore
import TopoTools

/// `topo widget preview` on the hub: the phone draws the pictures, since the widget's views are
/// the phone's and the Mac has none (`docs/plans/preview-in-app.md`, §5). A call to the phone
/// (`RemoteCall`) runs its own `widget preview`, which saves each picture as an `Attachment`
/// record named for the call (`PreviewImages`); this fetches each by an ID made from the call's own
/// id, takes it only when the record is named for the call and was saved by the phone the call
/// went to, places it in the mind's home under `previews/<call>/` with no link followed
/// (`MindAttachments.place`), and deletes it. Nothing is set: the phone answers as `set` would judge.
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
            try await DeviceCalls.call(argv, on: phone, from: hub, in: database, alertAfter: alertAfter(), alert: "Drawing a widget preview")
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
    /// phone's own `set` would find of its layout. It gives up at `checkBound`, once the read it is
    /// on has answered.
    public func check(slot: String, text: String) async -> DeviceAnswer {
        guard let phone = await phone() else { return .unasked("no phone has Topo on this Apple ID") }
        let ask = ask, bound = checkBound
        // Marked as an answer is, so how often a phone misses its time can be read.
        func unasked(_ mark: String, _ why: String) -> DeviceAnswer {
            Perf.mark("hub.check \(mark)")
            return .unasked(why)
        }
        do {
            let answer = try await withThrowingTaskGroup(of: RemoteCall?.self) { group in
                group.addTask { try await ask(["widget", "check", slot, text], phone.id) }
                group.addTask { try await Task.sleep(for: bound); return nil }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
            // Not known to be taken: the slot's own reads may be what is slow.
            guard let answer else { return unasked("late", "\(phone.name) did not answer the check in time") }
            Perf.mark("hub.check status=\(answer.status ?? -1) \(answer.evidence ?? "")")
            return .answered(status: Int32(answer.status ?? Int64(ToolReply.failed)), text: answer.text ?? "")
        } catch RemoteCalls.Failure.busy {
            return unasked("busy", "\(phone.name) is still on the call before this one")
        } catch RemoteCalls.Failure.unclaimed {
            return unasked("unclaimed", "\(phone.name) did not pick the check up")
        } catch RemoteCalls.Failure.unanswered {
            return unasked("unanswered", "\(phone.name) took the check and did not answer in time")
        } catch {
            return unasked("unreachable", "iCloud could not be reached to ask \(phone.name)")
        }
    }

    /// Runs `widget preview` with `arguments` (the slot, the document and any flag) on the phone
    /// last seen, and answers its words with each record's name replaced by the picture's path.
    public func preview(_ arguments: [String]) async -> ToolReply {
        guard let phone = await phone() else {
            return .failed("topo: no phone has Topo on this Apple ID, and the preview is drawn on the phone; nothing was drawn\n")
        }
        let answer: RemoteCall
        do {
            answer = try await call(["widget", "preview"] + arguments, phone.id)
        } catch {
            return DeviceCalls.failed(error, on: phone.name,
                                      unclaimed: ", so nothing was drawn. It runs at once while Topo is open on the phone.",
                                      unanswered: "; any picture it drew is let go within the hour")
        }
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
        if placed > 0 { lines.append(Self.showThem) }
        Perf.mark("hub.preview status=\(status) placed=\(placed) \(answer.evidence ?? "")")
        return ToolReply(status: status, text: lines.joined(separator: "\n") + "\n")
    }
}
