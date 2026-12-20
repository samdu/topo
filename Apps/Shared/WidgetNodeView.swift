#if os(iOS) || os(watchOS)
import AppIntents
import Charts
import SwiftUI
import WidgetKit
#if canImport(TopoMascot)
import TopoMascot
#endif

extension WidgetColour {
    var color: Color {
        switch self {
        case .token(let token):
            switch token {
            case .primary: Theme.primary
            case .secondary: Theme.secondary
            case .highlight: Theme.highlight
            case .signal: Theme.signal
            case .onPrimary: Theme.onPrimary
            case .onSecondary: Theme.onSecondary
            case .background: Theme.background
            case .surface: Theme.surface
            case .border: Theme.border
            case .text: Theme.text
            case .textMuted: Theme.textMuted
            case .clear: Color.clear
            }
        case .hex(let light, let dark):
            Theme.colour(light: light, dark: dark) ?? Theme.text
        }
    }
}

/// What a node is drawn in: the slot it belongs to and the revision its controls carry, the family
/// it is drawn for, the slot's images, and whether its words are the person's conversation.
struct WidgetContext: Sendable {
    var slot: String
    var revision: Int
    var family: WidgetFamilyName
    var images: [String: Data] = [:]
    /// The words are a reply's, so they are redacted where the person's settings say to
    /// (`.privacySensitive()`). The default's home-screen families; never relied on alone.
    var privateText = false
    /// Drawn under a stack the document marked `private`: every value below is the person's.
    var privateValues = false
    /// Drawn under a stack the document marked `accent`: in the accented group already.
    var accentedValues = false
    /// The controls whose last tap at this revision failed: each is drawn with the failure mark,
    /// so a run the phone refused or ran out of time on is seen rather than silent.
    var failed: Set<String> = []
    /// The drawn document's `relevance`, handed to WidgetKit for the Smart Stack's order.
    var relevance: Double?
    /// The moment the entry stands for: where a progress bar's caret is drawn in its window, and
    /// what a text's `minutes` are counted from.
    var now = Date()
    /// No entry comes after this one (the watch's Smart Stack card), so `minutes` would stand still:
    /// to a time still ahead it is drawn `relative`, which the system ticks.
    var standsAlone = false
    /// Topo is drawn as the mark, as a watch draws him, since the pixel engine is iOS only: true on
    /// the watch, false elsewhere unless set.
    var topoAsMark = WidgetContext.onWatch

    #if os(watchOS)
    static let onWatch = true
    #else
    static let onWatch = false
    #endif
}

/// The one switch from a node to what draws it, the same on the home screen, on the lock screen
/// and in the app's own debug host (`WidgetHostView`).
///
/// Every text and every control carries an accessibility identifier from its place in the tree
/// (`widget-text-0.1`, `widget-control-<id>`), which is what the hosted UI suite finds each by.
struct WidgetNodeView: View {
    let node: WidgetNode
    let context: WidgetContext
    /// Where this node is, as child indexes from the root.
    var path = "0"
    @Environment(\.redactionReasons) var redactions

    /// The document marked this node's value private, itself or a stack it is in.
    private var isPrivate: Bool { context.privateValues || node.marks.private }
    /// In the accented group: this node's mark or a stack's above it.
    private var isAccented: Bool { WidgetMarks.accented(node, under: WidgetMarks(accent: context.accentedValues)) }
    /// A private value while the system draws under the privacy reason (a locked phone): drawn with
    /// no value, since a ring, a bar, a shape's size or a line is not what the system's own redaction
    /// is promised to take, and in `textMuted`, since a colour can be the value (a red or a green).
    private var hidden: Bool { isPrivate && redactions.contains(.privacy) }

    /// The node, in the accented group when the document marks it (`WidgetMarks.accented`): the
    /// system carries the group to everything under it, so its own mark is what is handed on.
    var body: some View {
        content.modifier(Accentable(on: node.marks.accent))
    }

    @ViewBuilder
    private var content: some View {
        switch node {
        case .stack(let stack): stackView(stack)
        case .text(let text): textView(text)
        case .glyph(let glyph): glyphView(glyph)
        case .image(let image): imageView(image)
        case .gauge(let gauge): gaugeView(gauge)
        case .progress(let progress):
            progressView(progress)
        case .shape(let shape): shapeView(shape)
        // Not a picture's priority: a row that holds one would take the room first, and the chart
        // would be drawn flat.
        case .chart(let chart): WidgetChartView(chart: hidden ? chart.valueless : chart)
        case .topo(let pose):
            // Pictures take the room the words and the controls leave.
            Group {
                if context.topoAsMark { OctopusMark() } else { WidgetMascotView(pose: pose) }
            }
            .layoutPriority(-1)
        case .spacer(let min): Spacer(minLength: min)
        case .divider: Divider()
        case .control(let control): controlView(control)
        }
    }

    private func child(_ node: WidgetNode, _ index: Int) -> WidgetNodeView {
        var inner = context
        inner.privateValues = isPrivate
        inner.accentedValues = isAccented
        return WidgetNodeView(node: node, context: inner, path: "\(path).\(index)")
    }

    @ViewBuilder
    private func stackView(_ stack: WidgetNode.Stack) -> some View {
        let spacing = stack.spacing.map { CGFloat($0) }
        switch stack.axis {
        case .vstack:
            VStack(alignment: Self.horizontal[stack.alignment] ?? .center, spacing: spacing) {
                ForEach(Array(stack.children.enumerated()), id: \.offset) { index, node in child(node, index) }
            }
        case .hstack:
            HStack(alignment: Self.vertical[stack.alignment] ?? .center, spacing: spacing) {
                ForEach(Array(stack.children.enumerated()), id: \.offset) { index, node in child(node, index) }
            }
        case .zstack:
            ZStack(alignment: Self.both[stack.alignment] ?? .center) {
                ForEach(Array(stack.children.enumerated()), id: \.offset) { index, node in child(node, index) }
            }
        }
    }

    static let horizontal: [String: HorizontalAlignment] = ["leading": .leading, "center": .center, "trailing": .trailing]
    static let vertical: [String: VerticalAlignment] = [
        "top": .top, "center": .center, "bottom": .bottom,
        "firstTextBaseline": .firstTextBaseline, "lastTextBaseline": .lastTextBaseline,
    ]
    static let both: [String: Alignment] = [
        "topLeading": .topLeading, "top": .top, "topTrailing": .topTrailing, "leading": .leading,
        "center": .center, "trailing": .trailing, "bottomLeading": .bottomLeading, "bottom": .bottom,
        "bottomTrailing": .bottomTrailing,
    ]

    private func textView(_ text: WidgetNode.Text) -> some View {
        words(text)
            .font(.system(Self.styles[text.style] ?? .body, design: Self.designs[text.design] ?? .default)
                .weight(text.weight.flatMap { Self.weights[$0] } ?? .regular))
            .foregroundStyle(hidden ? Theme.textMuted : text.colour?.color ?? Theme.text)
            .lineLimit(text.lines)
            .privacySensitive(context.privateText || isPrivate)
            .accessibilityIdentifier("widget-text-\(path)")
    }

    private func words(_ text: WidgetNode.Text) -> Text {
        guard let date = text.date else { return Text(verbatim: text.text) }
        let drawn = text.dateStyle == .minutes && !(context.standsAlone && date > context.now)
            ? Text(verbatim: text.minutes(to: date, at: context.now))
            : Text(date, style: Self.dateStyles[text.dateStyle] ?? .relative)
        return text.text.isEmpty ? drawn : Text(verbatim: text.text + " ") + drawn
    }

    static let styles: [WidgetNode.Text.Style: Font.TextStyle] = [
        .largeTitle: .largeTitle, .title: .title, .title2: .title2, .title3: .title3, .headline: .headline,
        .body: .body, .callout: .callout, .subheadline: .subheadline, .footnote: .footnote, .caption: .caption,
        .caption2: .caption2,
    ]
    static let weights: [WidgetNode.Text.Weight: Font.Weight] = [
        .ultraLight: .ultraLight, .thin: .thin, .light: .light, .regular: .regular, .medium: .medium,
        .semibold: .semibold, .bold: .bold, .heavy: .heavy, .black: .black,
    ]
    static let designs: [WidgetNode.Text.Design: Font.Design] = [
        .default: .default, .rounded: .rounded, .monospaced: .monospaced, .serif: .serif,
    ]
    /// The styles the system draws and ticks; `minutes` is drawn from the entry's moment.
    static let dateStyles: [WidgetNode.Text.DateStyle: Text.DateStyle] = [
        .relative: .relative, .timer: .timer, .time: .time, .date: .date,
    ]

    private func glyphView(_ glyph: WidgetNode.Glyph) -> some View {
        // Hidden, a glyph is one neutral symbol's placeholder, read out as nothing: which symbol it
        // is, its outline under the placeholder and its colour can each be the value.
        Image(systemName: hidden ? Self.hiddenSymbol : glyph.symbol)
            .font(.system(size: glyph.size))
            .foregroundStyle(hidden ? Theme.textMuted : glyph.colour?.color ?? Theme.text)
            .privacySensitive(isPrivate)
            .modifier(Placeholder(on: hidden))
            .accessibilityHidden(hidden)
            .accessibilityIdentifier("widget-glyph-\(path)")
    }

    /// A picture the document marks as the hero is drawn in the accent in the accented rendering
    /// mode; an unmarked one keeps the system's default for it.
    @ViewBuilder
    static func picture(_ image: Image, accented: Bool) -> some View {
        #if os(watchOS)
        if accented, #available(watchOS 11, *) { image.widgetAccentedRenderingMode(.accented) } else { image }
        #else
        if accented { image.widgetAccentedRenderingMode(.accented) } else { image }
        #endif
    }

    @ViewBuilder
    private func imageView(_ image: WidgetNode.Image) -> some View {
        if let data = context.images[image.name], let picture = UIImage(data: data) {
            Self.picture(Image(uiImage: picture).resizable(), accented: isAccented)
                .aspectRatio(contentMode: image.fit == .fill ? .fill : .fit)
                .frame(minWidth: 0, minHeight: 0)
                .clipShape(RoundedRectangle(cornerRadius: image.corner))
                .privacySensitive(isPrivate)
                .modifier(Placeholder(on: hidden))
                .layoutPriority(-1)
        } else {
            // The slot has no image by that name: a mark where it would be, rather than nothing.
            Image(systemName: "photo").foregroundStyle(Theme.textMuted)
        }
    }

    @ViewBuilder
    private func gaugeView(_ gauge: WidgetNode.Gauge) -> some View {
        // A colour can be the value (a red or a green), so a hidden gauge is drawn in neither.
        let tint = hidden ? Theme.textMuted : gauge.colour?.color ?? Theme.highlight
        let base = Gauge(value: hidden ? gauge.min : gauge.value, in: gauge.min...gauge.max) {
            Text(verbatim: gauge.label ?? "")
        } currentValueLabel: {
            Text(verbatim: Self.number(hidden ? gauge.min : gauge.value)).privacySensitive(isPrivate)
        }
        switch gauge.style {
        case .linear: base.gaugeStyle(.linearCapacity).tint(tint)
        case .circular: base.gaugeStyle(.accessoryCircular).tint(tint).scaledToFit().layoutPriority(-1)
        case .circularCapacity: base.gaugeStyle(.accessoryCircularCapacity).tint(tint).scaledToFit().layoutPriority(-1)
        }
    }

    /// The caret's height in points: a mark over the bar, not a second bar.
    static let caretSize: CGFloat = 6

    /// The bar (`barView`), which is no `ProgressView`: that draws as UIKit's own bar, which no
    /// renderer but the system's can draw. With a mark, a caret over the bar at how far the entry's
    /// moment is through the mark's window, in the bar's own width; the provider makes an entry
    /// every few minutes while a window runs, so it moves with no reload.
    @ViewBuilder
    private func progressView(_ progress: WidgetNode.Progress) -> some View {
        let bar = barView(progress)
        if let mark = progress.mark {
            let fraction = mark.fraction(at: context.now)
            VStack(spacing: 0) {
                // A hidden bar keeps the caret's room and draws no caret: where it stands is the value.
                GeometryReader { space in
                    if !hidden {
                        Image(systemName: "arrowtriangle.down.fill")
                            .font(.system(size: Self.caretSize))
                            .foregroundStyle(Theme.text)
                            .position(x: space.size.width * fraction, y: space.size.height / 2)
                    }
                }
                .frame(height: Self.caretSize)
                .accessibilityHidden(true)
                bar
            }
        } else {
            bar
        }
    }

    /// A bar's thickness when its document gives a track and no thickness: what the system's gauge
    /// draws, so a track alone changes the colour and nothing else.
    static let barThickness: CGFloat = 16

    /// What a hidden glyph is drawn as, whatever its symbol.
    static let hiddenSymbol = "circle.fill"

    /// The bar itself: the system's gauge, or shapes when the document gives a thickness or a
    /// track, since the gauge fixes both. The filled part is cut by the track's own ends, so a
    /// value near nothing is drawn as little as it is.
    @ViewBuilder
    private func barView(_ progress: WidgetNode.Progress) -> some View {
        // Hidden, a bar is empty and in neither its colour nor its track's, either of which can be
        // the value.
        let colour = hidden ? Theme.textMuted : progress.colour?.color ?? Theme.highlight
        let track = hidden ? Theme.border : progress.track?.color ?? Theme.border
        let value = hidden ? 0 : progress.value
        if progress.thickness == nil, progress.track == nil {
            Gauge(value: value) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(colour)
        } else {
            GeometryReader { space in
                Capsule().fill(track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(colour).frame(width: space.size.width * value)
                    }
                    .clipShape(Capsule())
            }
            .frame(height: progress.thickness.map { CGFloat($0) } ?? Self.barThickness)
            .accessibilityElement()
            .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
        }
    }

    /// Its sides are fixed rather than the most it takes: a shape that could give way is the first
    /// thing a crowded stack squeezes, to nothing.
    private func shapeView(_ shape: WidgetNode.Shape) -> some View {
        let width = shape.width.map { CGFloat($0) }, height = shape.height.map { CGFloat($0) }
        // A shape's colour (a state in red or green) and its size (a bar of a chart made of shapes)
        // are its value, so a hidden one keeps its room and draws nothing in it.
        let fill = hidden ? WidgetColour.token(.clear).color : shape.colour?.color ?? Theme.highlight
        return Group {
            switch shape.form {
            case .capsule: Capsule().fill(fill)
            case .rectangle: RoundedRectangle(cornerRadius: shape.corner).fill(fill)
            }
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }

    static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e9 ? String(Int(value)) : String(format: "%.1f", value)
    }

    // MARK: Controls

    private func label(_ control: WidgetControl) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(control.label.enumerated()), id: \.offset) { index, node in
                WidgetNodeView(node: node, context: context, path: "\(path).label.\(index)")
            }
        }
    }

    private func controlView(_ control: WidgetControl) -> some View {
        controlBody(control)
            .tint(Theme.primary)
            .overlay(alignment: .topTrailing) {
                if context.failed.contains(control.id) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Theme.signal)
                        .accessibilityLabel("the last tap failed")
                }
            }
            .accessibilityIdentifier("widget-control-\(control.id)")
    }

    @ViewBuilder
    private func controlBody(_ control: WidgetControl) -> some View {
#if os(watchOS)
        Group {
            // A watch widget has no link and runs no intent in the app without opening it, so
            // every control is an intent button: a turn cues and opens Topo, and anything else
            // opens it.
            switch (control.kind, control.action) {
            case (.toggle, .turn):
                Toggle(isOn: control.on, intent: WatchCueIntent(slot: context.slot, control: control.id, revision: context.revision,
                                                               turningOn: !control.on)) { label(control) }
                    .toggleStyle(WidgetSwitch())
            case (_, .turn):
                Button(intent: WatchCueIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (.toggle, _):
                Toggle(isOn: control.on, intent: WatchOpenIntent()) { label(control) }
                    .toggleStyle(WidgetSwitch())
            case (_, .open), (_, .run), (_, .request), (_, .url):
                Button(intent: WatchOpenIntent()) { label(control) }
            }
        }
#else
        Group {
            switch (control.kind, control.action) {
            case (_, .open):
                Link(destination: WidgetURL.open) { label(control) }
            case (.link, .turn):
                Link(destination: WidgetURL.cue(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (.toggle, .turn):
                Toggle(isOn: control.on, intent: WidgetCueIntent(slot: context.slot, control: control.id, revision: context.revision,
                                                                turningOn: !control.on)) { label(control) }
                    .toggleStyle(WidgetSwitch())
            case (.toggle, _) where control.unlock:
                Toggle(isOn: control.on, intent: WidgetUnlockedRunIntent(slot: context.slot, control: control.id,
                                                                        revision: context.revision, turningOn: !control.on)) {
                    label(control)
                }
                .toggleStyle(WidgetSwitch())
            case (.toggle, _):
                Toggle(isOn: control.on, intent: WidgetRunIntent(slot: context.slot, control: control.id, revision: context.revision,
                                                                turningOn: !control.on)) { label(control) }
                    .toggleStyle(WidgetSwitch())
            case (_, .turn):
                Button(intent: WidgetCueIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (_, _) where control.unlock:
                // A run, a request or a URL whose tap asks for the phone to be unlocked first.
                Button(intent: WidgetUnlockedRunIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (_, _):
                // A run, a request or a URL: the app runs it, or opens the URL with Topo in front.
                Button(intent: WidgetRunIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            }
        }
#endif
    }
}

/// A view put in the accented group while `on`, and untouched otherwise. Not private, so a suite
/// can read off a node's view what it hands the system: `ImageRenderer` draws no rendering mode.
struct Accentable: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.widgetAccentable() } else { content }
    }
}

/// A picture drawn as the system's placeholder while `on`, and untouched otherwise: never a
/// `redacted(reason: [])`, which would be a second word on the reasons the system set.
private struct Placeholder: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.redacted(reason: .placeholder) } else { content }
    }
}

/// A line chart, drawn by Swift Charts: the band, the series over it in the document's order, then
/// the markers. The ranges are the document's, which hold everything it draws, so nothing is
/// rounded out to a tidier scale.
struct WidgetChartView: View {
    let chart: WidgetNode.Chart

    /// A marker's dot covers this many square points, which is how Swift Charts sizes one.
    static let markerArea: CGFloat = 36
    static let markerText = Font.system(size: 10, weight: .semibold)
    static let axisText = Font.system(size: 9)

    private var plot: some View {
        Chart {
            if let band = chart.band {
                ForEach(band.spans, id: \.x) { span in
                    AreaMark(x: .value("x", span.x), yStart: .value("low", span.low), yEnd: .value("high", span.high))
                        .foregroundStyle(band.colour?.color ?? Theme.textMuted.opacity(0.25))
                }
            }
            ForEach(Array(chart.series.enumerated()), id: \.offset) { index, series in
                ForEach(series.points, id: \.x) { point in
                    LineMark(x: .value("x", point.x), y: .value("y", point.y), series: .value("series", index))
                        .foregroundStyle(series.colour?.color ?? Theme.highlight)
                        .lineStyle(Self.stroke(series))
                }
            }
            ForEach(Array(chart.markers.enumerated()), id: \.offset) { _, marker in
                PointMark(x: .value("x", marker.at.x), y: .value("y", marker.at.y))
                    .symbolSize(Self.markerArea)
                    .foregroundStyle(marker.colour?.color ?? Theme.text)
                    .annotation(position: marker.side == .above ? .top : .bottom, spacing: 1,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        if let text = marker.text {
                            Text(verbatim: text).font(Self.markerText).foregroundStyle(marker.colour?.color ?? Theme.text)
                        }
                    }
            }
        }
        .chartXScale(domain: chart.x.min...chart.x.max)
        .chartYScale(domain: chart.y.min...chart.y.max)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let anchor = proxy.plotFrame {
                    labels(in: geometry[anchor])
                }
            }
        }
    }

    /// The chart, with the room its labels are drawn in: a column as wide as the widest y label,
    /// up to `yLabelShare` of the chart's width, beside the plot, and a line of x labels under it,
    /// each held by the labels themselves, hidden. A label wider than its room is cut short, so
    /// words never take the plot's room or reach past the chart.
    var body: some View {
        VStack(spacing: Self.labelGap) {
            LabelledRow {
                if !chart.y.labels.isEmpty {
                    ZStack { ForEach(Array(chart.y.labels.enumerated()), id: \.offset) { label($0.element) } }.hidden()
                }
                plot
            }
            if let first = chart.x.labels.first { label(first).hidden() }
        }
    }

    nonisolated static let labelGap: CGFloat = 2
    /// The most of the chart's width its y labels take; the plot has the rest.
    nonisolated static let yLabelShare: CGFloat = 0.4

    /// Each label at its number on the plot's edge, pinned at the same fraction of its own width or
    /// height as its number is of the axis: an end's label is flush with that end, a middle one
    /// centred on it. An x label is at most the plot's width and a y label its column's, so none
    /// is drawn past the plot's ends.
    private func labels(in plot: CGRect) -> some View {
        let x = chart.x, y = chart.y, yLabelWidth = LabelledRow.column(beside: plot.width)
        let spots = x.labels.map { label -> Pinned.Spot in
            let along = (label.at - x.min) / (x.max - x.min)
            return .init(point: CGPoint(x: plot.minX + plot.width * along, y: plot.maxY + Self.labelGap),
                         anchor: UnitPoint(x: along, y: 0), width: plot.width)
        } + y.labels.map { label -> Pinned.Spot in
            let down = (y.max - label.at) / (y.max - y.min)
            return .init(point: CGPoint(x: plot.minX - Self.labelGap, y: plot.minY + plot.height * down),
                         anchor: UnitPoint(x: 1, y: down), width: yLabelWidth)
        }
        return Pinned(spots: spots) {
            ForEach(Array((x.labels + y.labels).enumerated()), id: \.offset) { label($0.element) }
        }
    }

    private func label(_ label: WidgetNode.Chart.Axis.Label) -> some View {
        Text(verbatim: label.text).font(Self.axisText).foregroundStyle(Theme.textMuted).lineLimit(1)
    }

    /// A dashed line is dots, so it reads as one beside a thinner solid line in a single ink.
    private static func stroke(_ series: WidgetNode.Chart.Series) -> StrokeStyle {
        StrokeStyle(lineWidth: series.width, lineCap: .round, lineJoin: .round, dash: series.dashed ? [0.1, series.width * 2] : [])
    }
}

/// A chart's y labels' column and its plot, side by side: the column as wide as its widest label,
/// up to `WidgetChartView.yLabelShare` of the row, and the plot the rest. A plot alone has the row.
private struct LabelledRow: Layout {
    static let share = WidgetChartView.yLabelShare, gap = WidgetChartView.labelGap

    /// The most a column takes beside a plot this wide: the share of the row the two make.
    static func column(beside plot: CGFloat) -> CGFloat { max(0, (plot + gap) * share / (1 - share)) }

    private func column(_ subviews: Subviews, in width: CGFloat, height: CGFloat?) -> CGFloat {
        guard subviews.count > 1 else { return 0 }
        return min(subviews[0].sizeThatFits(ProposedViewSize(width: nil, height: height)).width, max(0, width * Self.share))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = column(subviews, in: bounds.width, height: bounds.height)
        if subviews.count > 1 {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: column, height: bounds.height))
        }
        let left = subviews.count > 1 ? column + Self.gap : 0
        subviews.last?.place(at: CGPoint(x: bounds.minX + left, y: bounds.minY),
                             proposal: ProposedViewSize(width: max(0, bounds.width - left), height: bounds.height))
    }
}

/// Views placed each at its point, by the anchor given with it, at their own size up to the width
/// given with it.
private struct Pinned: Layout {
    struct Spot {
        let point: CGPoint
        let anchor: UnitPoint
        let width: CGFloat
    }

    let spots: [Spot]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, spot) in zip(subviews, spots) {
            subview.place(at: CGPoint(x: bounds.minX + spot.point.x, y: bounds.minY + spot.point.y), anchor: spot.anchor,
                          proposal: ProposedViewSize(width: max(0, spot.width), height: nil))
        }
    }
}

/// A toggle drawn in shapes: the system's switch is UIKit's, which draws on a widget and nowhere
/// a test can render it. The state drawn is the document's `on`; the tap is the intent's.
struct WidgetSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? Theme.primary : Theme.border)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(Theme.onPrimary).padding(2)
                    }
            }
        }
        .buttonStyle(.plain)
    }
}

/// Topo himself, one still frame of the pose, drawn by the engine the chat draws him with.
struct WidgetMascotView: View {
    let pose: WidgetNode.Pose

    var body: some View {
        if let image = Self.still(pose) {
            Image(decorative: image, scale: 1)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .accessibilityLabel("Topo")
        } else {
            OctopusMark()
        }
    }

    /// The engine run long enough for the pose to settle, with its dice fixed so the same pose is
    /// the same picture every time it is drawn.
    static func still(_ pose: WidgetNode.Pose) -> CGImage? {
        #if canImport(TopoMascot)
        still(TopoInput(activity: pose.rawValue))
        #else
        return nil
        #endif
    }

    #if canImport(TopoMascot)
    /// The engine handed `input` for `steps` thirtieths of a second, drawn once.
    static func still(_ input: TopoInput, steps: Int = 60) -> CGImage? {
        let engine = Topo(random: { 0.5 })
        for _ in 0..<steps { engine.update(1.0 / 30, input) }
        var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
        engine.draw(&rgba)
        let data = Data(rgba) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(width: Topo.width, height: Topo.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Topo.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    #endif
}
#endif
