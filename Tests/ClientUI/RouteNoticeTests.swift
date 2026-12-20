import XCTest

/// A first launch whose role is open while iCloud keeps it waiting (`TOPO_DEBUG_STORE=stalled`, a
/// store that never answers): once the first reads run out, the sign-in screen with the line
/// saying why, and its button held, so no sign-in can begin before the role is kept.
@MainActor
final class RouteNoticeTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testAStalledFirstLaunchShowsTheLineAndHoldsTheSignIn() {
        let app = TopoApplication()
        app.launchEnvironment["TOPO_DEBUG_STORE"] = "stalled"
        // A first launch on this simulator whatever an earlier suite kept: no role, no login. The
        // argument domain answers these reads for this launch alone.
        app.launchArguments += ["-topo.role", "", "-zone.hexagon.topo.claude-login", ""]
        app.launch()
        defer { app.terminate() }

        let notice = app.descendants(matching: .any).matching(identifier: "route-notice").firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 60), "no line over the sign-in once the first reads ran out")
        XCTAssertTrue(notice.label.contains("iCloud"), "the line says \"\(notice.label)\"")
        XCTAssertTrue(notice.label.contains("once iCloud answers"), "the line says \"\(notice.label)\"")

        let signIn = app.buttons["Sign in with Claude"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10), "the held sign-in has no button")
        XCTAssertFalse(signIn.isEnabled, "the sign-in can begin while the role is open")
        ChatReading.attach(app, "route-notice-held-sign-in", to: self)
    }
}
