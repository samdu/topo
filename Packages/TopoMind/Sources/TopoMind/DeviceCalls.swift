import Foundation
import TopoCore
import TopoTools

/// A call from the hub to one of another device's tools (`RemoteCalls.call`): the alert a device
/// that has not taken it is woken with, and the words for one that failed. `topo --device`
/// (`DeviceTool`) and the widget preview (`HubPreviews`) both call through it.
public enum DeviceCalls {
    /// Calls `argv` on `target`. A call still unclaimed `alertAfter` seconds on shows `alert` on the
    /// person's devices, since an app the person swiped away gets no silent push (`docs/hub.md`);
    /// negative, never. One unclaimed for `claimWithin` seconds is cancelled.
    public static func call(_ argv: [String], on target: DeviceID, from hub: DeviceID, in database: any RecordDatabase,
                            claimWithin: TimeInterval = 45, alertAfter: TimeInterval, alert: String) async throws -> RemoteCall {
        try await RemoteCalls.call(argv, on: target, from: hub, in: database, claimWithin: claimWithin, wakeAfter: max(alertAfter, 0)) { _ in
            guard alertAfter >= 0 else { return }
            try? await RemoteAlert(hub: hub, title: "Topo", body: alert).save(to: database)
        }
    }

    /// What the mind is told when a call to `device` threw `error`: `unclaimed` follows "NAME did
    /// not pick the call up within 45 s", and `unanswered` "NAME took the call and did not answer".
    public static func failed(_ error: any Error, on device: String, unclaimed: String, unanswered: String) -> ToolReply {
        switch error {
        case RemoteCalls.Failure.busy:
            return .failed("topo: \(device) is still on the call before this one; try again in a moment\n")
        case RemoteCalls.Failure.unclaimed:
            return ToolReply(status: ToolReply.unreachable, text: "topo: \(device) did not pick the call up within 45 s\(unclaimed)\n")
        case RemoteCalls.Failure.unanswered:
            return ToolReply(status: ToolReply.timedOut, text: "topo: \(device) took the call and did not answer\(unanswered)\n")
        default:
            return .failed("topo: iCloud could not be reached for the call\n")
        }
    }
}
