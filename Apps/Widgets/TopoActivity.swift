#if os(iOS)
import ActivityKit
import SwiftUI
import WidgetKit

/// The Live Activity the mind starts with `topo activity` (docs/widgets.md, *Live Activities*): one
/// type, on the lock screen, in the island and, as its small family, in the watch's Smart Stack, drawn
/// from its state alone — the extension reads no app group, no network and no tool
/// service for it. Each region is `ActivityPresentation`, the layout shared with whatever else draws
/// a region; this file adds ActivityKit's own calls and no layout of its own
/// (`scripts/tests/widget-extension-layout-test.sh`).
struct TopoActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TopoActivityAttributes.self) { context in
            Presentation(context: context)
                .activityBackgroundTint(ActivityPresentation.tint(context.state))
                .activitySystemActionForegroundColor(Theme.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    ActivityPresentation(region: .islandExpanded, slot: context.attributes.slot, state: context.state, stale: context.isStale)
                }
            } compactLeading: {
                ActivityPresentation(region: .islandCompactLeading, slot: context.attributes.slot, state: context.state, stale: context.isStale)
            } compactTrailing: {
                ActivityPresentation(region: .islandCompactTrailing, slot: context.attributes.slot, state: context.state, stale: context.isStale)
            } minimal: {
                ActivityPresentation(region: .islandMinimal, slot: context.attributes.slot, state: context.state, stale: context.isStale)
            }
            .keylineTint(ActivityPresentation.tint(context.state))
        }
        .supplementalActivityFamilies([.small])
    }

    /// The lock screen's presentation, or the small family's on the watch (and in CarPlay), which
    /// ActivityKit asks of this same view and says so in the environment.
    struct Presentation: View {
        @Environment(\.activityFamily) private var family
        let context: ActivityViewContext<TopoActivityAttributes>

        var body: some View {
            ActivityPresentation(region: ActivityPresentation.lockScreenRegion(small: family == .small),
                                 slot: context.attributes.slot, state: context.state, stale: context.isStale)
        }
    }
}
#endif
