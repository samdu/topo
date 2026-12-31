import Foundation
import TopoCore

/// Whose turn it is to start the mind when nobody runs it and a person's message waits: how long
/// each device leaves the others before it claims the lease itself.
///
/// Macs come first, the one that ran the mind most recently ahead of the rest; then the device the
/// message was sent from; then every other iPhone and iPad, the most recent again first. Which
/// devices there are and who ran the mind last is read from the log, by who wrote each reply, so
/// nothing is asked of anyone and every device works out the same order. The lease's
/// compare-and-set settles a tie, and a device that is not there costs the rest its place.
public struct ClaimOrder: Sendable, Equatable {
    /// How long a Mac has to claim before the device in hand does: a nudge or a push to reach it,
    /// and its claim to be answered.
    public static let step: TimeInterval = 4
    /// Between one Mac and the next.
    public static let macStep: TimeInterval = 2

    /// The devices that wrote the log's replies, the most recent first.
    public private(set) var ran: [DeviceID] = []

    public init() {}
    public init(_ turns: some Sequence<Turn>) { note(turns) }

    /// Takes in the replies of `turns`, a read of the whole log or of a part of it.
    public mutating func note(_ turns: some Sequence<Turn>) {
        var newest: [DeviceID: Date] = [:]
        for turn in turns where turn.role == .assistant {
            newest[turn.ref.device] = max(newest[turn.ref.device] ?? .distantPast, turn.at)
        }
        guard !newest.isEmpty else { return }
        let read = newest.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.map(\.key)
        // A read of a part says nothing of a device whose replies are all outside it.
        ran = read + ran.filter { newest[$0] == nil }
    }

    public var macs: [DeviceID] { ran.filter(HolderProbe.isHub) }

    /// How long `device` waits before it claims for a message `sender` sent. With `skippingMacs`,
    /// no place is left for them: one was waited for a moment ago and did not come.
    public func wait(for device: DeviceID, sentBy sender: DeviceID, skippingMacs: Bool = false) -> TimeInterval {
        if HolderProbe.isHub(device) {
            return Self.macStep * TimeInterval(macs.firstIndex(of: device) ?? macs.count)
        }
        let afterMacs = macs.isEmpty || skippingMacs ? 0 : Self.step
        guard device != sender else { return afterMacs }
        let others = ran.filter { !HolderProbe.isHub($0) && $0 != sender }
        let place = others.firstIndex(of: device) ?? others.count
        // A watch or a TV runs no mind, so no place is kept for one that sent.
        return afterMacs + Self.step * TimeInterval(place + (Self.runsNoMind(sender) ? 0 : 1))
    }

    /// Whether `device` is of a kind that never runs the mind, by the platform its name begins
    /// with (`DeviceIdentity`).
    static func runsNoMind(_ device: DeviceID) -> Bool {
        device.rawValue.hasPrefix("watch-") || device.rawValue.hasPrefix("tv-")
    }
}
