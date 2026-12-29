import Foundation

/// Where one of the phone's permissions stands.
public enum Access: Sendable, Equatable {
    case granted
    /// Never asked: the first call that needs it asks.
    case undetermined
    /// Asked and refused, or allowed only in part (write-only calendar access); the person changes
    /// it in Settings.
    case denied
    /// Not the person's to give: a parent's or an organisation's restriction.
    case restricted
}

/// One of the phone's permissions, as a tool needs it: what it stands at, and the system's own
/// prompt for it.
public protocol Authorizer: Sendable {
    /// What the person knows it as: "Reminders", "Calendars", "Contacts", "Location", "Notifications", "HomeKit".
    var name: String { get }
    func access() async -> Access
    /// Raises the system's prompt and answers whether it was granted.
    func request() async -> Bool
}

/// Asks for a permission the first time a tool needs it and at no other moment — never at launch,
/// never for a framework nobody called — and once however many calls need it at the same moment:
/// calls that find it undetermined while a prompt is up wait on that prompt's answer. A refusal is a
/// `ToolReply` saying where to allow it, never an empty answer that reads as "nothing there".
public actor PermissionBroker {
    private(set) var asking: [String: Task<Bool, Never>] = [:]

    /// The Mac's hub asks for the Mac's own permissions, whose switches are in System Settings.
    private let mac: Bool

    public init(mac: Bool = false) { self.mac = mac }

    /// Nil when the tool may go ahead; otherwise what the call answers.
    public func admit(_ authorizer: any Authorizer) async -> ToolReply? {
        switch await authorizer.access() {
        case .granted:
            return nil
        case .denied:
            return refusal(authorizer.name)
        case .restricted:
            return mac ? Self.restrictedOnMac(authorizer.name) : Self.restricted(authorizer.name)
        case .undetermined:
            let prompt: Task<Bool, Never>
            if let pending = asking[authorizer.name] {
                prompt = pending
            } else if let unasked = Self.unasked {
                // Where no prompt can show (a widget's tap run in the background), nothing is
                // asked: the call is answered as one that needs Topo in front, and the tap that
                // made it brings Topo forward and makes it again there.
                unasked.add(authorizer.name)
                return Self.needsAsking(authorizer.name)
            } else {
                prompt = Task { await authorizer.request() }
                asking[authorizer.name] = prompt
            }
            let granted = await prompt.value
            answered(prompt, for: authorizer.name)
            return granted ? nil : refusal(authorizer.name)
        }
    }

    /// A call has `prompt`'s answer. The prompt goes, unless it has gone already and another is up:
    /// a call that waited on the first and is only now back lets go of nothing of the second's.
    func answered(_ prompt: Task<Bool, Never>, for name: String) {
        if asking[name] == prompt { asking[name] = nil }
    }

    /// Set around a call made where no prompt can show — a widget's or a control's tap run in the
    /// background — so a permission never asked for is not asked for there, and its name is kept.
    /// The call answers `needsAsking`, having done nothing, and the tap brings Topo forward and
    /// makes the call again, where the prompt can show.
    @TaskLocal public static var unasked: Unasked?

    static func needsAsking(_ name: String) -> ToolReply {
        .denied("topo: Topo has not asked for \(name) yet, and asks only with Topo in front; nothing was done\n")
    }

    private func refusal(_ name: String) -> ToolReply {
        mac ? Self.refusalOnMac(name) : Self.refusal(name)
    }

    static func refusalOnMac(_ name: String) -> ToolReply {
        .denied("topo: Topo Hub is not allowed to use \(name) on this Mac. The person can allow it in System Settings, under Privacy & Security › \(name) › Topo Hub, with full access; ask them, rather than trying again.\n")
    }

    static func restrictedOnMac(_ name: String) -> ToolReply {
        .denied("topo: \(name) is restricted on this Mac, so Topo Hub cannot use it. A restriction is lifted by whoever set it (Screen Time, or a profile of whoever manages the Mac); tell the person so, rather than trying again.\n")
    }

    /// Restricted is lifted where it was set, not under Topo's own settings.
    static func restricted(_ name: String) -> ToolReply {
        if name == "HomeKit" {
            return .denied(
                "topo: HomeKit is restricted on this phone, so Topo cannot use it. A restriction is lifted by whoever set it — a device profile's by whoever manages the phone (Settings › General › VPN & Device Management) — and then the person allows Topo in the Settings app, under Privacy & Security › HomeKit › Topo. Ask the person, rather than trying again.\n")
        }
        let item = name == "Location" ? "Location Services" : name
        return .denied(
            "topo: \(name) is restricted on this phone, so Topo cannot use it. A Screen Time restriction is lifted in the Settings app, under Screen Time › Content & Privacy Restrictions › \(item), by whoever holds the Screen Time passcode; a device profile's, by whoever manages the phone (Settings › General › VPN & Device Management). Ask the person, rather than trying again.\n")
    }

    /// HomeKit's switch is under Privacy & Security, not under the app's own settings.
    static func refusal(_ name: String) -> ToolReply {
        let place = name == "HomeKit" ? "Privacy & Security › HomeKit › Topo" : "Apps › Topo › \(name)"
        return .denied(
            "topo: Topo is not allowed to use \(name) on this phone. The person can allow it in the Settings app, under \(place); ask them, rather than trying again.\n")
    }
}

/// The permissions a call made under `PermissionBroker.unasked` needed and did not ask for.
public final class Unasked: @unchecked Sendable {
    private let lock = NSLock()
    private var _names: [String] = []

    public init() {}

    public var names: [String] { lock.withLock { _names } }
    public var isEmpty: Bool { names.isEmpty }

    func add(_ name: String) { lock.withLock { if !_names.contains(name) { _names.append(name) } } }
}
