import Foundation
import Testing
import TopoCore
import TopoTools

@Suite struct DevicesToolTests {
    private let facts = ["TOPO_BUILD": "524925", "TOPO_COMMIT": "4b1c2d3e5f60718293a4b5c6d7e8f90123456789"]
    private let phone = DeviceID("ios-1"), mac = DeviceID("mac-1"), pad = DeviceID("ios-2")

    private func device(_ id: DeviceID, _ name: String, _ kind: Device.Kind, seen: TimeInterval, build: String? = nil,
                        commit: String? = nil) -> Device {
        let at = Date(timeIntervalSince1970: seen)
        return Device(id: id, name: name, kind: kind, publicKey: "", registeredAt: at, seenAt: at, build: build, commit: commit)
    }

    /// Mutants: this device's build read from its record, which may be an older launch's, and this
    /// device listed by when it was last seen.
    @Test func thisDeviceIsFirstWithTheBuildThatIsRunning() async {
        let all = [device(mac, "Study", .mac, seen: 200, build: "524900", commit: "aaaaaaaaabbbb-dirty"),
                   device(phone, "iPhone", .phone, seen: 100, build: "524000", commit: "old"),
                   device(pad, "iPad", .pad, seen: 300)]
        let reply = await DevicesTool(this: phone, facts: facts, devices: { all }).run([])
        #expect(reply == .ok("""
        phone\tiPhone\tios-1\tbuild 524925 (4b1c2d3e5)\tthis device
        pad\tiPad\tios-2\tbuild unknown\tseen 1970-01-01T00:05:00Z
        mac\tStudy\tmac-1\tbuild 524900 (aaaaaaaaa-dirty)\tseen 1970-01-01T00:03:20Z

        """))
    }

    /// Mutant: the whole answer lost with the read.
    @Test func thisDevicesBuildIsAnsweredWithICloudAway() async {
        let reply = await DevicesTool(this: phone, facts: facts, devices: { throw RecordDatabaseError.unavailable(underlying: CancellationError()) }).run([])
        #expect(reply.status == ToolReply.failed)
        #expect(reply.text.hasPrefix("this device\tios-1\tbuild 524925 (4b1c2d3e5)\n"))
        #expect(reply.text.contains("could not be read from iCloud"))
    }

    @Test func aBuildNoScriptCutSaysItHasNoCommit() async {
        let reply = await DevicesTool(this: phone, facts: ["TOPO_BUILD": "1"], devices: { [] }).run([])
        #expect(reply == .ok("ios-1\tbuild 1 (no commit recorded)\tthis device\n"))
    }
}
