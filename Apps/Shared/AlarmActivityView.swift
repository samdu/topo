#if os(iOS)
import AlarmKit
import AppIntents
import SwiftUI

/// What a timer's countdown draws in each state (`TopoAlarmWidget`, docs/widgets.md, *Timers*), from
/// what AlarmKit keeps (`AlarmPresentationState`): the lock screen's and the island's words and
/// buttons, and the small family's card in the watch's Smart Stack. In the app's sources too, so the
/// suite reaches what decides it.
struct AlarmActivityView: View {
    enum Form { case lockScreen, island, small }

    let attributes: AlarmAttributes<TopoAlarmMetadata>
    let state: AlarmPresentationState
    let form: Form

    var body: some View {
        switch form {
        case .lockScreen:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(Self.title(attributes, state.mode))
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    Self.remaining(state.mode)
                        .font(.system(.title, design: .rounded).monospacedDigit())
                }
                Self.controls(attributes, state, small: false)
            }
        case .island:
            VStack(spacing: 6) {
                HStack {
                    Text(Self.title(attributes, state.mode)).lineLimit(1)
                    Spacer()
                    Self.remaining(state.mode).font(.system(.title2, design: .rounded).monospacedDigit())
                }
                Self.controls(attributes, state, small: false)
            }
        case .small:
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: Self.glyph(state.mode)).foregroundStyle(attributes.tintColor)
                    Text(Self.title(attributes, state.mode))
                        .font(.headline)
                        .lineLimit(1)
                }
                Self.remaining(state.mode)
                    .font(.system(.title2, design: .rounded).monospacedDigit())
                    .multilineTextAlignment(.leading)
                Self.controls(attributes, state, small: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func label(_ attributes: AlarmAttributes<TopoAlarmMetadata>) -> String {
        attributes.metadata?.label ?? "Timer"
    }

    /// What each state says: the countdown's title, the paused title, the alert's title.
    static func title(_ attributes: AlarmAttributes<TopoAlarmMetadata>, _ mode: AlarmPresentationState.Mode) -> String {
        let presentation = attributes.presentation
        let resource: LocalizedStringResource? = switch mode {
        case .countdown: presentation.countdown?.title
        case .paused: presentation.paused?.title
        case .alert: presentation.alert.title
        @unknown default: nil
        }
        return resource.map { String(localized: $0) } ?? label(attributes)
    }

    static func glyph(_ mode: AlarmPresentationState.Mode) -> String {
        switch mode {
        case .paused: "pause.circle"
        case .alert: "alarm"
        default: "timer"
        }
    }

    /// The time left, counted by the system with no update: a countdown to its fire date, a paused
    /// one held at what is left, and nothing while it sounds.
    @ViewBuilder
    static func remaining(_ mode: AlarmPresentationState.Mode) -> some View {
        switch mode {
        case let .countdown(countdown):
            Text(timerInterval: AlarmCountdown.range(now: .now, fires: countdown.fireDate), countsDown: true)
                .multilineTextAlignment(.trailing)
        case let .paused(paused):
            Text(Duration.seconds(AlarmCountdown.left(total: paused.totalCountdownDuration, elapsed: paused.previouslyElapsedDuration)),
                 format: .time(pattern: .minuteSecond))
        default:
            EmptyView()
        }
    }

    /// The alert's second button where it starts the next countdown (`--again`, AlarmKit's
    /// `.countdown`: a timer's Again, an alarm's Snooze), which the small card offers while the
    /// alarm sounds; nil where the alert has none or its second button only tells Topo.
    static func again(_ attributes: AlarmAttributes<TopoAlarmMetadata>) -> AlarmButton? {
        let alert = attributes.presentation.alert
        guard alert.secondaryButtonBehavior == .countdown else { return nil }
        return alert.secondaryButton
    }

    /// Pause while counting, Resume while paused, and Cancel in both, each only where the mind
    /// asked for it. While it sounds, the phone draws nothing, since the system's alert has its own
    /// buttons; the small card draws Again (`again`), the double tap's primary action on the
    /// watch wherever the system hands the gesture to the card. Small, the buttons are their
    /// symbols alone.
    @ViewBuilder
    static func controls(_ attributes: AlarmAttributes<TopoAlarmMetadata>, _ state: AlarmPresentationState, small: Bool) -> some View {
        let presentation = attributes.presentation
        let sounding = if case .alert = state.mode { true } else { false }
        let toggle: (AlarmButton, TimerAction)? = switch state.mode {
        case .countdown: presentation.countdown?.pauseButton.map { ($0, .pause) }
        case .paused: presentation.paused.map { ($0.resumeButton, .resume) }
        default: nil
        }
        let counting = switch state.mode { case .countdown, .paused: true; default: false }
        let cancel = counting ? attributes.metadata?.cancel : nil
        if small, sounding, let again = again(attributes) {
            Button(intent: TimerControlIntent(alarm: state.alarmID, action: .again)) {
                Label(String(localized: again.text), systemImage: again.systemImageName)
                    .foregroundStyle(again.textColor)
                    .frame(maxWidth: .infinity)
            }
            .handGestureShortcut(.primaryAction)
            .tint(attributes.tintColor)
            .buttonStyle(.borderedProminent)
            .lineLimit(1)
            .accessibilityIdentifier("alarm-again")
        } else if toggle != nil || cancel != nil {
            let row = HStack {
                if let (button, action) = toggle {
                    Button(intent: TimerControlIntent(alarm: state.alarmID, action: action)) {
                        Label(String(localized: button.text), systemImage: button.systemImageName)
                            .foregroundStyle(button.textColor)
                    }
                    .tint(attributes.tintColor)
                }
                Spacer()
                if let cancel {
                    Button(intent: TimerControlIntent(alarm: state.alarmID, action: .cancel)) {
                        Label(cancel.text, systemImage: cancel.icon)
                            .foregroundStyle(cancel.colour.flatMap(WidgetColour.init(option:))?.color ?? Theme.onPrimary)
                    }
                    .tint(attributes.tintColor)
                }
            }
            .buttonStyle(.borderedProminent)
            .lineLimit(1)
            if small { row.labelStyle(.iconOnly) } else { row }
        }
    }
}
#endif
