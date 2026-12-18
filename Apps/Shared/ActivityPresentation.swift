#if os(iOS)
import SwiftUI

/// One region of a Topo activity as the extension presents it: `ActivityRegionView` inside the
/// layout the extension puts round that region. `TopoActivityWidget` draws this and adds only
/// ActivityKit's own calls round it (the background tint, the keyline, the small family), so
/// anything else that draws a region through it, a preview included, lays the region out as the
/// lock screen, the island and the watch's Smart Stack do (docs/widgets.md, *Live Activities*).
struct ActivityPresentation: View {
    let region: ActivityRegion
    let slot: String
    let state: ActivityState
    var stale = false

    var body: some View {
        let view = ActivityRegionView(region: region, slot: slot, state: state, stale: stale)
        switch region {
        case .lockScreen:
            // The lock screen's closure gets no system margins, so it pads itself.
            view.padding()
        case .islandExpanded:
            view.padding(.horizontal, Self.expandedInset)
        case .islandCompactLeading, .islandCompactTrailing, .islandMinimal, .small:
            // The compact and minimal regions keep to their bound, and the small family to its own
            // inset (`ActivityRegionView.smallInset`), both inside the region's view.
            view
        }
    }

    /// The expanded island's bottom region's inset on each side.
    static let expandedInset: CGFloat = 4

    /// The region ActivityKit asks the lock-screen closure for: the small family's (the watch's
    /// Smart Stack, and CarPlay) when it says so, the lock screen's otherwise.
    static func lockScreenRegion(small: Bool) -> ActivityRegion { small ? .small : .lockScreen }

    /// The activity's background and keyline: the document's tint, where the layout gave one;
    /// nil is the system's own material.
    static func tint(_ state: ActivityState) -> Color? {
        state.layout.map(ActivityLayout.read)?.tint?.color
    }
}
#endif
