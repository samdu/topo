#if os(iOS)
import SwiftUI

/// The pizza tracker: a progress tracker's card drawn for a Live Activity's regions, the same on
/// the lock screen, in the Dynamic Island, in the watch's Smart Stack and in the app's own host,
/// where the snapshot suite draws it. Every value it draws was judged where it was read (`ProgressTracker.read`,
/// `TrackerCard`); here they are only drawn. Nothing animates with time: the running segment is a
/// static style, so a picture of it is the same at every phase.
struct TrackerView: View {
    /// `small` is ActivityKit's small family, the watch's Smart Stack: the lock screen's card
    /// without the note.
    enum Form { case lockScreen, expanded, compactLeading, compactTrailing, minimal, small }

    let card: TrackerCard
    let form: Form
    /// The system's word that the content is past its stale date: the activity reads how long ago
    /// it was updated rather than as current.
    var stale = false
    /// The activity's tint: the lock screen's background (`activityBackgroundTint`), and the
    /// accent in the island, which is drawn on black.
    var tint: Color?
    /// A fixed now: the relative times are then written once against it rather than ticking,
    /// which is how a snapshot of the view is the same picture every time. The extension gives
    /// none.
    var clock: Date?

    static let barHeight: CGFloat = 6
    static let barSpacing: CGFloat = 3
    static let ringLine: CGFloat = 3
    static let ringSize: CGFloat = 20
    static let rowSpacing: CGFloat = 6
    /// The watch's card is the width of a phone's island: the title and the step a size down, so
    /// the step keeps its words and the estimate gives way.
    static let smallTitle = Font.subheadline.weight(.semibold)
    static let smallFocus = Font.footnote

    var body: some View {
        switch form {
        case .lockScreen, .expanded, .small: full
        case .compactLeading: ring.frame(width: Self.ringSize, height: Self.ringSize)
        case .compactTrailing: count
        case .minimal: ring.frame(width: Self.ringSize, height: Self.ringSize)
        }
    }

    /// What the done steps, the ring and the tick are drawn in. On the lock screen and the watch's
    /// card a tint is the background behind them, so they take the text's colour there rather than
    /// vanish into it.
    private var accent: Color {
        guard let tint else { return Theme.primary }
        return form == .lockScreen || form == .small ? Theme.text : tint
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: card.title)
                    .font(form == .small ? Self.smallTitle : .headline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("tracker-title")
                Spacer(minLength: 8)
                count
            }
            bar
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: card.focus?.label ?? "")
                    .font(form == .small ? Self.smallFocus : .subheadline)
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityIdentifier("tracker-focus")
                Spacer(minLength: 8)
                estimate
            }
            if form != .small, !card.note.isEmpty {
                Text(verbatim: card.note)
                    .font(.caption)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(1)
                    .accessibilityIdentifier("tracker-note")
            }
        }
    }

    /// One segment a step, in the order of the steps.
    private var bar: some View {
        HStack(spacing: Self.barSpacing) {
            ForEach(Array(card.steps.enumerated()), id: \.offset) { _, step in
                segment(step.state).frame(height: Self.barHeight)
            }
        }
        .accessibilityIdentifier("tracker-bar")
        .accessibilityLabel("\(card.past) of \(card.steps.count) steps done")
    }

    /// A skipped step is behind the bar and counted, so it is drawn in the tint like a done one,
    /// as an outline: filled it would read as done, dim it would read as waiting.
    @ViewBuilder
    private func segment(_ state: ProgressTracker.Step.State) -> some View {
        switch state {
        case .skipped: Capsule().strokeBorder(accent.opacity(0.7), lineWidth: 1)
        default: Capsule().fill(colour(state))
        }
    }

    func colour(_ state: ProgressTracker.Step.State) -> Color {
        switch state {
        case .done: accent
        case .running: accent.opacity(0.45)
        case .failed: Theme.signal
        case .skipped: accent.opacity(0.7)
        case .waiting: Theme.border
        }
    }

    /// "3 of 7", or the end: a tick, the failure mark, or the quiet mark.
    @ViewBuilder
    private var count: some View {
        switch card.state {
        case .running:
            Text(verbatim: "\(card.past) of \(card.steps.count)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textMuted)
                .accessibilityIdentifier("tracker-count")
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(accent)
                .accessibilityLabel("done")
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(Theme.signal)
                .accessibilityLabel("failed")
        case .stale:
            Image(systemName: "moon.zzz.fill").font(.caption).foregroundStyle(Theme.signal)
                .accessibilityLabel("gone quiet")
        }
    }

    /// The estimate while it runs, how long ago it ended, or how long since the last word when
    /// the system says the content is stale.
    @ViewBuilder
    private var estimate: some View {
        Group {
            switch Self.estimate(card, stale: stale) {
            case .stale(let updated):
                (Text(verbatim: "updated ") + relative(updated) + Text(verbatim: " ago")).foregroundStyle(Theme.signal)
            case .ended(let failed, let ended):
                (Text(verbatim: failed ? "failed " : "done ") + relative(ended) + Text(verbatim: " ago")).foregroundStyle(Theme.textMuted)
            case .eta(let eta) where form == .small:
                // The watch's card has no room for a running "about 24 min, 58 sec": the time it ends.
                (Text(verbatim: "by ") + Text(eta, style: .time)).foregroundStyle(Theme.textMuted)
            case .eta(let eta):
                (Text(verbatim: "about ") + relative(eta)).foregroundStyle(Theme.textMuted)
            case .updated(let updated):
                (Text(verbatim: "updated ") + relative(updated) + Text(verbatim: " ago")).foregroundStyle(Theme.textMuted)
            }
        }
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .accessibilityIdentifier("tracker-estimate")
    }

    /// Which estimate the trailing text is: stale first, the system's word or the pane's, since
    /// either outranks the rest of the card.
    enum Estimate: Equatable {
        case stale(Date)
        case ended(failed: Bool, Date)
        case eta(Date)
        case updated(Date)
    }

    static func estimate(_ card: TrackerCard, stale: Bool) -> Estimate {
        if stale || card.state == .stale { return .stale(card.updated) }
        if let ended = card.ended, card.state != .running { return .ended(failed: card.state == .failed, ended) }
        if let eta = card.eta, eta > card.updated { return .eta(eta) }
        return .updated(card.updated)
    }

    private func relative(_ date: Date) -> Text {
        guard let clock else { return Text(date, style: .relative) }
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.maximumUnitCount = 2
        formatter.unitsStyle = .abbreviated
        return Text(verbatim: formatter.string(from: abs(date.timeIntervalSince(clock))) ?? "")
    }

    /// The bar as a ring, for the island's small forms.
    private var ring: some View {
        ZStack {
            Circle().stroke(Theme.border, lineWidth: Self.ringLine)
            Circle()
                .trim(from: 0, to: card.fraction)
                .stroke(card.state == .failed || card.state == .stale ? Theme.signal : accent, style: StrokeStyle(lineWidth: Self.ringLine, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .accessibilityLabel("\(card.past) of \(card.steps.count) steps done")
    }
}

/// One region of a Topo activity, drawn from its state (`source`): the region's own tree where the
/// layout has one, else the tracker design where there is a card, else the mark. What the extension
/// and the app's host both draw.
struct ActivityRegionView: View {
    let region: ActivityRegion
    let slot: String
    let state: ActivityState
    var stale = false

    /// The most the island's small regions take, in points (a ceiling: a region smaller than it
    /// keeps its own size): Apple's Live Activities
    /// specifications (Human Interface Guidelines, *Specifications*, iOS dimensions) give a compact
    /// leading or trailing region 52.33 by 36.67 on a 393-point-wide phone and 62.33 by 36.67 on a
    /// 430-point one, and the minimal 36.67 to 45 by 36.67; the smaller phone's compact figure fits
    /// both. A view that takes all the width it is offered — a timer's `Text` does — is otherwise
    /// handed the island's whole width and stretches it across the screen.
    static let compactBound = CGSize(width: 52.33, height: 36.67)
    static let minimalBound = CGSize(width: 45, height: 36.67)

    /// The bound a region is drawn within, nil for the lock screen and the expanded island, which
    /// the system lays out at their full width.
    static func bound(_ region: ActivityRegion) -> CGSize? {
        switch region {
        case .islandCompactLeading, .islandCompactTrailing: compactBound
        case .islandMinimal: minimalBound
        case .lockScreen, .islandExpanded, .small: nil
        }
    }

    /// What a region draws. Every region draws its own tree, else the tracker, else the mark; the
    /// small family (the watch's Smart Stack, where ActivityKit otherwise draws the island's compact
    /// pair) falls back from the tracker to the lock screen's tree, which is made to be read, then to
    /// that pair, then the mark.
    enum Source: Equatable {
        case tree(ActivityRegion)
        case tracker
        case compactPair
        case mark
    }

    static func source(_ region: ActivityRegion, layout: ActivityLayout, card: TrackerCard?) -> Source {
        if layout.regions[region] != nil { return .tree(region) }
        if card != nil { return .tracker }
        guard region == .small else { return .mark }
        if layout.regions[.lockScreen]?.withoutControls != nil { return .tree(.lockScreen) }
        if layout.regions[.islandCompactLeading] != nil || layout.regions[.islandCompactTrailing] != nil { return .compactPair }
        return .mark
    }

    var body: some View {
        if let bound = Self.bound(region) {
            Bounded(bound: bound) {
                content
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            .clipped()
        } else if region == .small {
            content
                .padding(Self.smallInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
            content
        }
    }

    /// The small family's margins. It is drawn by the lock screen's closure, which gets no system
    /// margins (the lock screen pads itself), and Apple documents content margins only for the
    /// island's modes, so this takes it that the watch's card hands the view its whole rect, corners
    /// and all; the watch itself is the check of that.
    static let smallInset = EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)

    @ViewBuilder
    private var content: some View {
        let layout = state.layout.map(ActivityLayout.read) ?? ActivityLayout()
        switch Self.source(region, layout: layout, card: state.card) {
        case .tree(let source):
            // The small family draws no button: the lock screen's tree is drawn there without its own.
            if let node = region == .small ? layout.regions[source]?.withoutControls : layout.regions[source] { tree(node) }
        case .tracker:
            if let card = state.card { TrackerView(card: card, form: Self.form(region), stale: stale, tint: layout.tint?.color) }
        case .compactPair:
            HStack(spacing: 8) {
                if let node = layout.regions[.islandCompactLeading] { tree(node) }
                Spacer(minLength: 0)
                if let node = layout.regions[.islandCompactTrailing] { tree(node) }
            }
        case .mark:
            switch region {
            case .lockScreen, .islandExpanded, .small:
                HStack(spacing: 8) {
                    OctopusMark().frame(width: 24, height: 24)
                    Text(verbatim: "Topo").font(.headline).foregroundStyle(Theme.text)
                }
            case .islandCompactLeading, .islandCompactTrailing, .islandMinimal:
                OctopusMark().frame(width: TrackerView.ringSize, height: TrackerView.ringSize)
            }
        }
    }

    private func tree(_ node: WidgetNode) -> some View {
        WidgetNodeView(node: node, context: WidgetContext(slot: ActivitySlot.stored(slot), revision: state.revision ?? 0,
                                                          family: .accessoryRectangular, failed: Set(state.failed ?? []),
                                                          borderedButtons: true))
    }

    /// Offers its content no more than `bound` and takes the content's own size, no larger than
    /// `bound`: a ceiling, so a ring or a short count keeps the island as snug as it was.
    struct Bounded: Layout {
        let bound: CGSize

        private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
            ProposedViewSize(width: min(proposal.width ?? bound.width, bound.width),
                             height: min(proposal.height ?? bound.height, bound.height))
        }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
            return CGSize(width: min(size.width, bound.width), height: min(size.height, bound.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                                  proposal: ProposedViewSize(bounds.size))
        }
    }

    static func form(_ region: ActivityRegion) -> TrackerView.Form {
        switch region {
        case .lockScreen: .lockScreen
        case .islandExpanded: .expanded
        case .islandCompactLeading: .compactLeading
        case .islandCompactTrailing: .compactTrailing
        case .islandMinimal: .minimal
        case .small: .small
        }
    }
}
#endif
