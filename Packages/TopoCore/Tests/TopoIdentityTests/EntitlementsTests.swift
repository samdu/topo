import Foundation
import Testing
@testable import TopoIdentity

/// What the phone's and the watch's bundles are entitled to, as their entitlements files are
/// written: every app group and keychain group in terms of `TOPO_ID`, so none names the released
/// app's in Topo Test. The team's profiles grant every keychain group of the team's, so signing
/// refuses no wrong one. `scripts/check-identity.py` reads the same off a signed product.
@Suite struct EntitlementsTests {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // TopoIdentityTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // TopoCore
        .deletingLastPathComponent() // Packages
        .deletingLastPathComponent()

    static let groups = "com.apple.security.application-groups"
    static let keychain = "keychain-access-groups"

    static func entitlements(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test(arguments: [
        ("Apps/TopoiOS.entitlements", "group.$(TOPO_ID)"),
        ("Apps/Widgets/TopoWidgets.entitlements", "group.$(TOPO_ID)"),
        ("Apps/Share/TopoShare.entitlements", "group.$(TOPO_ID)"),
        ("Apps/Broadcast/TopoBroadcast.entitlements", "group.$(TOPO_ID)"),
        ("Apps/Assets/TopoAssets.entitlements", "group.$(TOPO_ID)"),
        ("Apps/TopoWatch.entitlements", "group.$(TOPO_ID).watch"),
        ("Apps/TopoWatchWidgets/TopoWatchWidgets.entitlements", "group.$(TOPO_ID).watch"),
    ])
    func eachBundleIsInItsOwnGroupAlone(_ path: String, _ group: String) throws {
        let said = try Self.entitlements(path)
        #expect(said[Self.groups] as? [String] == [group])
        // The group Swift asks for is the one the file names.
        let topo = TopoIdentity.released
        let swift = path.contains("Watch") ? topo.watchAppGroup : topo.appGroup
        #expect(group.replacingOccurrences(of: "$(TOPO_ID)", with: topo.id) == swift)
        if path != "Apps/TopoiOS.entitlements" { #expect(said[Self.keychain] == nil) }
    }

    /// The first group is where an item that names none is kept, so it is the app's own, which is
    /// on no other device, and the synced connections' is second.
    @Test func thePhonesOwnKeychainGroupIsFirst() throws {
        let said = try Self.entitlements("Apps/TopoiOS.entitlements")
        #expect(said[Self.keychain] as? [String] == ["$(AppIdentifierPrefix)$(TOPO_ID)", "$(AppIdentifierPrefix)$(TOPO_ID).connections"])
        #expect(TopoIdentity.released.connections == "\(TopoIdentity.released.id).connections")
    }
}
