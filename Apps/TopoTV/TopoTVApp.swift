import SwiftUI

/// The TV build never runs the mind, so it never holds the Claude login.
@main
struct TopoTVApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
