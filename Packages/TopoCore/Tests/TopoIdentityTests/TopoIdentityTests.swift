import Foundation
import Testing
@testable import TopoIdentity

@Suite struct TopoIdentityTests {
    /// The released app's names are on people's phones, in their keychains and in the project's
    /// entitlements, so they are written out here rather than derived.
    @Test func releasedNamesAreTheOnesOnPeoplesPhones() {
        let topo = TopoIdentity.released
        #expect(topo.id == "zone.hexagon.topo")
        #expect(topo.name == "Topo")
        #expect(topo.scheme == "topo")
        #expect(topo.appGroup == "group.zone.hexagon.topo")
        #expect(topo.watchAppGroup == "group.zone.hexagon.topo.watch")
        #expect(topo.connections == "zone.hexagon.topo.connections")
        #expect(topo.turnTask == "zone.hexagon.topo.turn")
        #expect(topo.surfacesTask == "zone.hexagon.topo.surfaces")
        #expect(topo.broadcast == "zone.hexagon.topo.broadcast")
    }

    @Test func anotherIdentitySharesNoNameWithIt() {
        let test = TopoIdentity(info: ["TopoID": "zone.hexagon.topo.test", "TopoName": "Topo Test", "TopoScheme": "topo-test"])
        let topo = TopoIdentity.released
        func names(_ it: TopoIdentity) -> [String] {
            [it.id, it.name, it.scheme, it.appGroup, it.watchAppGroup, it.connections, it.turnTask, it.surfacesTask, it.broadcast]
        }
        #expect(Set(names(test)).isDisjoint(with: names(topo)))
        #expect(test.appGroup == "group.zone.hexagon.topo.test")
        #expect(test.watchAppGroup == "group.zone.hexagon.topo.test.watch")
        #expect(test.connections == "zone.hexagon.topo.test.connections")
        #expect(test.broadcast == "zone.hexagon.topo.test.broadcast")
    }

    @Test(arguments: [[:], ["TopoID": "", "TopoName": "", "TopoScheme": ""], ["TopoID": 3]] as [[String: any Sendable]])
    func aBundleThatSaysNothingIsTheReleasedTopo(_ info: [String: any Sendable]) {
        #expect(TopoIdentity(info: info) == .released)
    }
}
