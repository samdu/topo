import Foundation

/// Which Topo this is. Topo and Topo Test are the same targets built with different settings
/// (`project.yml`'s `TOPO_ID`, `TOPO_NAME` and `TOPO_SCHEME`; `Distribution/TopoTest.xcconfig`), and
/// both can be on one phone, so every name the system holds one of — the app groups, the
/// keychain's connections, the background tasks, the URL scheme, the broadcast extension, the
/// folder made in iCloud Drive — is derived here from what the running bundle's Info.plist says,
/// and written nowhere else in Swift.
///
/// A bundle that says nothing is the released Topo: the hub, the TV and a package's test runner.
/// `scripts/check-built-plist.sh` refuses a phone or watch product any of whose bundles says
/// nothing, so there the fallback is never what answers.
public struct TopoIdentity: Equatable, Sendable {
    /// The app's bundle ID, which every other identifier starts with.
    public let id: String
    /// The name on the home screen, and the folder's in iCloud Drive.
    public let name: String
    /// The URL scheme the widgets open the app by.
    public let scheme: String

    public static let released = TopoIdentity(id: "zone.hexagon.topo", name: "Topo", scheme: "topo")

    /// The running bundle's own: an extension's plist carries the app's values, not its own ID.
    public static let current = TopoIdentity(info: Bundle.main.infoDictionary ?? [:])

    init(id: String, name: String, scheme: String) {
        self.id = id
        self.name = name
        self.scheme = scheme
    }

    /// What a bundle's Info.plist says, the released app's value for each key it lacks.
    public init(info: [String: Any]) {
        func value(_ key: String, or released: String) -> String {
            guard let said = info[key] as? String, !said.isEmpty else { return released }
            return said
        }
        self.init(id: value("TopoID", or: Self.released.id), name: value("TopoName", or: Self.released.name),
                  scheme: value("TopoScheme", or: Self.released.scheme))
    }

    /// The phone's app group: the widgets' slots, the shares waiting and the screen's stills.
    public var appGroup: String { "group.\(id)" }
    /// The watch's, since app groups do not cross devices.
    public var watchAppGroup: String { "group.\(id).watch" }
    /// The connections' keychain service, and their synced access group less the team's prefix.
    public var connections: String { "\(id).connections" }
    /// What a turn's continued-processing task is named under.
    public var turnTask: String { "\(id).turn" }
    /// The background refresh that reads the person's widget slots.
    public var surfacesTask: String { "\(id).surfaces" }
    /// The broadcast extension's bundle ID, which the system's picker is told to offer.
    public var broadcast: String { "\(id).broadcast" }
}
