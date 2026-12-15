#if os(iOS)
import AlarmKit
import AppIntents
import SwiftUI
import WidgetKit

/// The countdown of a timer the mind sets with `topo timer` (docs/widgets.md, *Timers*): AlarmKit
/// expects this configuration for its alarms' attributes, and without it may dismiss an alarm and
/// fail to sound. The alert itself is the system's, on the phone and forwarded to a paired watch;
/// this draws each other state from what AlarmKit keeps (`AlarmPresentationState`), on the lock
/// screen, in the island and, as its small family, in the watch's Smart Stack (`AlarmActivityView`):
/// counting, with the countdown's title, the time left and the Pause and Cancel the mind asked for;
/// paused, with the paused title, the time held, Resume and Cancel; and sounding, with the alert's
/// title, and on the watch the alert's Again. AlarmKit's own Pause and Resume show only in the
/// system's templated presentation, so these are the widget's buttons (`TimerControlIntent`), drawn
/// in the words, symbols and colours the mind gave them.
struct TopoAlarmWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AlarmAttributes<TopoAlarmMetadata>.self) { context in
            Presentation(context: context)
                .foregroundStyle(Theme.text)
                .activitySystemActionForegroundColor(Theme.text)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    AlarmActivityView(attributes: context.attributes, state: context.state, form: .island)
                        .padding(.horizontal, 4)
                }
            } compactLeading: {
                Image(systemName: AlarmActivityView.glyph(context.state.mode)).foregroundStyle(context.attributes.tintColor)
            } compactTrailing: {
                AlarmActivityView.remaining(context.state.mode)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: ActivityRegionView.compactBound.width)
            } minimal: {
                Image(systemName: AlarmActivityView.glyph(context.state.mode)).foregroundStyle(context.attributes.tintColor)
            }
            .keylineTint(context.attributes.tintColor)
        }
        .supplementalActivityFamilies([.small])
    }

    /// The lock screen's presentation, or the small family's on the watch (and in CarPlay), which
    /// ActivityKit asks of this same view and says so in the environment.
    struct Presentation: View {
        @Environment(\.activityFamily) private var family
        let context: ActivityViewContext<AlarmAttributes<TopoAlarmMetadata>>

        var body: some View {
            switch family {
            case .small:
                AlarmActivityView(attributes: context.attributes, state: context.state, form: .small)
            default:
                AlarmActivityView(attributes: context.attributes, state: context.state, form: .lockScreen)
                    .padding()
            }
        }
    }
}
#endif
