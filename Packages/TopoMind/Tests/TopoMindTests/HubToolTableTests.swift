import Testing
import TopoTools
@testable import TopoMind

@Suite struct HubToolTableTests {
    /// Stands in for one of the app's tools, and answers with its own name.
    private struct Named: Tool {
        let name: String
        let summary = ""
        let usage = ""
        func run(_ arguments: [String]) async -> ToolReply { .ok(name) }
    }

    private static let names = ["thing", "calendar", "reminders", "device", "activity", "notify", "devices", "inbox", "widget", "notes", "secret"]

    private let tools = HubToolTable.tools(
        thing: Named(name: "thing"), calendar: Named(name: "calendar"), reminders: Named(name: "reminders"),
        device: Named(name: "device"), activity: Named(name: "activity"), notify: Named(name: "notify"),
        devices: Named(name: "devices"), inbox: Named(name: "inbox"), widget: Named(name: "widget"),
        notes: Named(name: "notes"), secret: Named(name: "secret"))

    /// Every tool the app hands over is one `topo` runs: one left out would answer
    /// `no tool called calendar` on the Mac.
    @Test(arguments: names)
    func everyToolHandedOverIsRun(name: String) async {
        #expect(await ToolTable(tools).run([name]) == .ok(name))
    }

    /// `topo help` lists them in this order.
    @Test func theToolsAreInTheOrderHelpListsThem() {
        #expect(tools.map(\.name) == Self.names)
    }
}
