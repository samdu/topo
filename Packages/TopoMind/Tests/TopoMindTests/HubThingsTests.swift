import Foundation
import os
import Testing
import TopoCore
import TopoCoreTesting
import TopoTools
@testable import TopoMind

/// What the hub's `topo thing` asks of one of the person's devices.
@Suite struct HubThingsTests {
    static let hub = DeviceID("mac-test")
    private static func device(_ name: String, _ kind: Device.Kind, ago: TimeInterval) -> Device {
        Device(id: DeviceID(name.lowercased()), name: name, kind: kind, publicKey: "", registeredAt: Date(), seenAt: Date(timeIntervalSinceNow: -ago))
    }
    static let phone = device("Phone", .phone, ago: 60), pad = device("Pad", .pad, ago: 600), watch = device("Watch", .watch, ago: 1)
    private static let thing = Thing(slug: "a", title: "A", symbol: "star", files: ["index.html": "x"])

    private let asked = OSAllocatedUnfairLock<[(argv: [String], device: DeviceID)]>(initialState: [])
    private let work = FileManager.default.temporaryDirectory.appending(path: "hub-things-\(UUID().uuidString)").resolvingSymlinksInPath()

    private func things(_ database: InMemoryRecordDatabase = InMemoryRecordDatabase(), devices: [Device] = [phone, pad, watch], spoke: DeviceID? = nil,
                        status: Int32 = 0, answer: @escaping @Sendable (DeviceID) async throws -> String = { _ in "open: A\n" }) -> HubThings {
        HubThings(previews: HubPreviews(hub: Self.hub, database: database, devices: { devices }, work: work),
                  things: { [Self.thing] }, spoke: { spoke }) { [asked] argv, device in
            asked.withLock { $0.append((argv, device)) }
            var answered = RemoteCall(id: HubPreviewTests.call, target: device, caller: Self.hub, argv: argv, expiresAt: Date())
            (answered.state, answered.status, answered.text) = (.done, Int64(status), try await answer(device))
            return answered
        }
    }

    /// Mutants: the device last seen though the person wrote from the other; a watch asked.
    @Test func itGoesToTheDeviceThePersonWroteFrom() async {
        #expect(await things(spoke: Self.pad.id).run(["show", "a"]).text == "on Pad: open: A\n")
        _ = await things().run(["show", "a"])
        _ = await things(spoke: Self.watch.id).run(["shelf"])
        _ = await things(spoke: Self.pad.id).run(["shelf"], on: Self.phone)
        let calls = asked.withLock { $0 }
        #expect(calls.map(\.device) == [Self.pad.id, Self.phone.id, Self.phone.id, Self.phone.id])
        #expect(calls[0].argv == ["thing", "show", "a", "--version", Self.thing.version.description])
        #expect(calls[2].argv == ["thing", "shelf"])
        #expect(await things(devices: [Self.watch]).run(["shelf"]).status == ToolReply.failed)
    }

    /// Mutant: a call that would change a Thing, or for one there is not, sent to the device.
    @Test func nothingElseIsAsked() async {
        for call in [["delete", "a"], ["list"], ["resume", "a", "x"], [], ["show"], ["shelf", "a"], ["show", "b"]] {
            #expect(await things().run(call).status != ToolReply.ok, "\(call)")
        }
        #expect(asked.withLock { $0.isEmpty })
    }

    /// Mutants: the record's name printed in the picture's place; the person told to be shown it.
    @Test func aDrawingsPicturesArePlacedHere() async throws {
        let database = InMemoryRecordDatabase(), png = ReplyPicturesTests.png(4, 4)
        let reply = await things(database, spoke: Self.pad.id) { device in
            try await PreviewImages.save(call: HubPreviewTests.call, n: 1, data: png, by: device, to: database)
            return "drawn: A\n\(PreviewImages.recordID(call: HubPreviewTests.call, n: 1).name) | 320 points wide\nRead each picture\n"
        }.run(["draw", "a", "320"])
        let path = "\(HubPreviews.folder)/\(HubPreviewTests.call)/1.png"
        #expect(reply.text == "on Pad: drawn: A\n\(path) | 320 points wide\nRead each picture\n")
        #expect(try Data(contentsOf: work.appending(path: path)) == png)
    }

    @Test func aDeviceThatDoesNotOrCannotAnswerIsSaid() async {
        let away = await things { _ in throw RemoteCalls.Failure.unclaimed }.run(["draw", "a"])
        #expect(away.status == ToolReply.unreachable && away.text.contains("ask the person to open it"))
        let old = await things(status: ToolReply.usage) { _ in "topo: no tool called thing\n\nhelp" }.run(["draw", "a"])
        #expect(old.text.contains("too old"))
    }

    /// Mutant: the alert a call's caller is owed shown each time an agent draws.
    @Test func nobodyIsAlerted() async throws {
        let database = InMemoryRecordDatabase()
        let real = HubThings(previews: HubPreviews(hub: Self.hub, database: database, devices: { [Self.phone] }, work: work), things: { [Self.thing] }, spoke: { nil })
        let asking = Task { await real.run(["draw", "a"]) }
        let slot = RemoteCall.recordID(for: Self.phone.id)
        #expect(await eventually { await database.current(slot) != nil })
        try await Task.sleep(for: .seconds(1))
        #expect(await database.current(RemoteAlert.recordID(for: Self.hub)) == nil)
        asking.cancel()
        _ = await asking.value
    }

    /// Mutant: an inbox batch, which this Mac writes as the person's, taken for them speaking here.
    @Test func whoSpokeLastIsADevice() async throws {
        let database = InMemoryRecordDatabase(), log = TurnLog(database: database)
        let hub = HubMind(database: database, device: Self.hub, endpoint: nil, probe: Confirming(), brain: NativeBrain(.init(workingDirectory: work, configDirectory: nil, stateDirectory: work)),
                          login: { .signedOut }, model: { .default })
        #expect(await hub.spokeLast() == nil)
        for device in [Self.phone.id, Self.pad.id, Self.hub] {
            _ = try await log.writer(for: device).append(.person, "hello", continuing: try await log.read())
        }
        #expect(await hub.spokeLast() == Self.pad.id)
    }
}
