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
public struct HubPreviews: Sendable {
    public let hub: DeviceID
    public let database: any ZoneDatabase
    public let devices: @Sendable () async -> [Device]
    /// The mind's working directory: the paths printed are from it.
    public let work: URL
    /// The call to the phone: `RemoteCalls.call`, with the alert `topo --device` sends when the
    /// phone has not taken it after `alertAfter` seconds, since an app the person swiped away gets
    /// no silent push (`docs/hub.md`). A suite's stands in.
    var call: @Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall

    public static let folder = "previews"

    /// The answer's last line, as the phone's (`WidgetTool.showThem`).
    public static let showThem = "show: the person sees a picture only when your reply carries it as ![caption](path), one for each that matters; one you only Read is not shown"

    public init(hub: DeviceID, database: any ZoneDatabase, devices: @escaping @Sendable () async -> [Device], work: URL,
         alertAfter: @escaping @Sendable () -> TimeInterval = { 6 },
         call: (@Sendable (_ argv: [String], _ phone: DeviceID) async throws -> RemoteCall)? = nil) {
        self.hub = hub
        self.database = database
        self.devices = devices
        self.work = work
        self.call = call ?? { argv, phone in
            let after = alertAfter()
            return try await RemoteCalls.call(argv, on: phone, from: hub, in: database, wakeAfter: max(after, 0)) { _ in
                guard after >= 0 else { return }
                try? await RemoteAlert(hub: hub, title: "Topo", body: "Drawing a widget preview").save(to: database)
            }
        }
    }

    /// Runs `widget preview` with `arguments` (the slot, the document and any flag) on the phone
    /// last seen, and answers its words with each record's name replaced by the picture's path.
    public func preview(_ arguments: [String]) async -> ToolReply {
        let phones = await devices().filter { $0.id != hub && $0.kind == .phone }
        guard let phone = phones.max(by: { $0.seenAt < $1.seenAt }) else {
            return .failed("topo: no phone has Topo on this Apple ID, and the preview is drawn on the phone; nothing was drawn\n")
        }
        let answer: RemoteCall
        do {
            answer = try await call(["widget", "preview"] + arguments, phone.id)
        } catch RemoteCalls.Failure.busy {
            return .failed("topo: \(phone.name) is still on the call before this one; try again in a moment\n")
        } catch RemoteCalls.Failure.unclaimed {
            return ToolReply(status: ToolReply.unreachable, text:
                "topo: \(phone.name) did not pick the call up within 45 s, so nothing was drawn. It runs at once while Topo is open on the phone.\n")
        } catch RemoteCalls.Failure.unanswered {
            return ToolReply(status: ToolReply.timedOut, text:
                "topo: \(phone.name) took the call and did not answer; any picture it drew is let go within the hour\n")
        } catch {
            return .failed("topo: iCloud could not be reached for the call\n")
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
