import Foundation
import TopoCore

/// Whose turn it is to start the mind when nobody runs it and a person's message waits: how long
/// each device leaves the others before it claims the lease itself.
///
/// The Macs that have run the mind come first, the most recent to ahead of the rest; then the device the
/// message was sent from; then every other iPhone and iPad, the most recent again first. Which
/// devices there are and who ran the mind last is read from the log, by who wrote each reply, so
/// nothing is asked of anyone and every device works out the same order. The lease's
/// compare-and-set settles a tie, and a device that is not there costs the rest its place.
public struct ClaimOrder: Sendable, Equatable {
    /// The least the Macs have to claim before the device in hand does: a nudge or a push to reach
    /// one, and its claim to be answered. More than two have `macStep` each.
    public static let step: TimeInterval = 4
    /// Between one Mac and the next.
    public static let macStep: TimeInterval = 2

    /// The devices that wrote the log's replies, the most recent first.
    public private(set) var ran: [DeviceID] = []
    /// When each last wrote one.
    private var last: [DeviceID: Date] = [:]

    public init() {}
    public init(_ turns: some Sequence<Turn>) { note(turns) }

    /// Takes in the replies of `turns`, a read of the whole log or of a part of it.
    public mutating func note(_ turns: some Sequence<Turn>) {
        for turn in turns where turn.role == .assistant {
            last[turn.ref.device] = max(last[turn.ref.device] ?? .distantPast, turn.at)
        }
        ran = last.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.map(\.key)
    }

    public var macs: [DeviceID] { ran.filter(HolderProbe.isHub) }

    /// How long `device` waits before it claims for a message `sender` sent. With `skippingMacs`,
    /// no place is left for them: one was waited for a moment ago and did not come. Every Mac that
    /// ran the mind has a place ahead of the sender's; one that never has is in nobody's log, so
    /// it takes the place after theirs and the sender leaves it none: the two can claim at once.
    public func wait(for device: DeviceID, sentBy sender: DeviceID, skippingMacs: Bool = false) -> TimeInterval {
        if HolderProbe.isHub(device) {
            return Self.macStep * TimeInterval(macs.firstIndex(of: device) ?? macs.count)
        }
        let afterMacs = macs.isEmpty || skippingMacs ? 0 : max(Self.step, Self.macStep * TimeInterval(macs.count))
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
