#if os(iOS) || os(watchOS)
import AppIntents
import Charts
import ImageIO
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
    /// A button is drawn with the Home Screen's border whatever the family: a Live Activity's, whose
    /// regions are read as a lock-screen family and have room for one.
    var borderedButtons = false
    /// How relevant the drawn document is at `now`, handed to WidgetKit for the Smart Stack's order.
    var relevance: Double?
    /// The moment the entry stands for: where a progress bar's caret is drawn in its window, and
    /// what a text's `minutes` are counted from.
    var now = Date()
    /// What the family draws from each later moment a step of the document's timeline changes it
    /// (`WidgetDocument.stages`), which `Surface.at` draws an entry with. The view draws the node
    /// it is handed and reads none of these.
    var stages: [WidgetStage] = []
    /// How relevant the document is from each later moment a step changes it
    /// (`WidgetDocument.scores`), and the slot's `until`, which ends the last: `SurfaceEntry.relevance`'s.
    var scores: [WidgetScore] = []
    var until: Date?
    /// No entry comes after this one (the watch's Smart Stack card), so `minutes` would stand still:
    /// to a time still ahead it is drawn `relative`, which the system ticks.
    var standsAlone = false
    /// Topo is drawn as the mark, as a watch draws him, since the pixel engine is iOS only: true on
    /// the watch, false elsewhere unless set.
    var topoAsMark = WidgetContext.onWatch
    /// Each text style's size in points, for a preview of the watch's drawing on the phone, whose
    /// styles are other sizes; nil, everywhere else, is the system's own.
    var textSizes: [WidgetNode.Text.Style: CGFloat]?
    /// How wide a circular gauge is drawn here and how wide the watch's face has it, for the same
    /// preview: the system draws one at a size of its own, whatever room it is given.
    var gaugeWidths: (here: CGFloat, watch: CGFloat)?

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
    /// The layout check's recorder, which only the check sets (`WidgetFitRecorder`): nil in the
    /// extensions, where every node is drawn with nothing round it.
    @Environment(\.widgetFit) private var fit
    /// Whose am and pm a clock draws.
    @Environment(\.locale) private var locale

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
        case .image(let image): imageView(image).modifier(ImageBox(Self.box(image, pixels: (image.width == nil) != (image.height == nil) ? context.images[image.name].flatMap(Self.pixels) : nil)))
        case .gauge(let gauge): gaugeView(gauge)
        case .progress(let progress):
            progressView(progress)
        case .shape(let shape): shapeView(shape)
        // Not a picture's priority: a row that holds one would take the room first, and the chart
        // would be drawn flat.
        case .chart(let chart): WidgetChartView(chart: hidden ? chart.valueless : chart, path: path)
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

    @ViewBuilder
    private func textView(_ text: WidgetNode.Text) -> some View {
        let drawn = styled(text)
            .lineLimit(text.lines)
            .privacySensitive(context.privateText || isPrivate)
            .accessibilityIdentifier("widget-text-\(path)")
        if let fit {
            // The same words with no line limit, hidden, asked how tall they are at the width the
            // text was given: taller than its room, the text is cut short.
            WidgetFitText(recorder: fit, path: path, id: text.id, words: text.text) {
                drawn
                styled(text).lineLimit(nil).fixedSize(horizontal: false, vertical: true).hidden()
            }
        } else {
            drawn
        }
    }

    private func styled(_ text: WidgetNode.Text) -> some View {
        drawn(text)
            .font(font(text).weight(text.weight.flatMap { Self.weights[$0] } ?? .regular))
            .foregroundStyle(hidden ? Theme.textMuted : text.colour?.color ?? Theme.text)
    }

    private func font(_ text: WidgetNode.Text) -> Font {
        let design = Self.designs[text.design] ?? .default
        if let size = context.textSizes?[text.style] { return .system(size: size, design: design) }
        return .system(Self.styles[text.style] ?? .body, design: design)
    }

    /// A clock where the system has a text that keeps time by itself: its own words, then the time
    /// now, in figures of one width, laid over the widest it can draw, hidden, since such a text
    /// takes every point of width it is offered. Every other text is its `words`.
    @ViewBuilder
    private func drawn(_ text: WidgetNode.Text) -> some View {
        if let clock = text.clock, #available(watchOS 11, *) {
            let time = Text(.currentDate, format: clock.style(locale: locale))
            let live = text.text.isEmpty ? time : Text(verbatim: text.text + " ") + time
            Group {
                // An inline widget keeps one text, so there the clock is drawn alone, unframed.
                if context.family == .accessoryInline {
                    live
                } else {
                    ZStack(alignment: .leading) {
                        ForEach(clock.widest(locale: locale), id: \.self) { Text(verbatim: prefixed(text, $0)) }
                    }
                    .hidden()
                    .overlay(alignment: .leading) { live }
                }
            }
            .monospacedDigit()
            .environment(\.timeZone, clock.zone)
        } else {
            words(text)
        }
    }

    private func prefixed(_ text: WidgetNode.Text, _ time: String) -> String {
        text.text.isEmpty ? time : text.text + " " + time
    }

    /// A text's words, its date drawn by its style, or its clock as of the entry's moment where
    /// the system has no text that keeps time (watchOS 10).
    private func words(_ text: WidgetNode.Text) -> Text {
        if let clock = text.clock {
            return Text(verbatim: prefixed(text, clock.style(locale: locale).format(context.now)))
        }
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

    /// A picture the document marks as the hero is drawn as a shape in the accent in the accented
    /// rendering mode (white on an iPhone, the face's colour on a watch); an unmarked one keeps the system's default for it.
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
            let drawn = Self.picture(Image(uiImage: picture).resizable(), accented: isAccented)
                .aspectRatio(contentMode: image.fit == .fill ? .fill : .fit)
                .frame(minWidth: 0, minHeight: 0)
                .clipShape(RoundedRectangle(cornerRadius: image.corner))
                .privacySensitive(isPrivate)
                .modifier(Placeholder(on: hidden))
            if let fit, image.width == nil, image.height == nil {
                // A sized image holds its box, so it is never left no room and has no probe.
                // The priority is the stack's to read, so it is the probe's, as it is the image's.
                WidgetFitBox(told: { [path] in fit.image(.init(path: path, name: image.name, has: $0)) }) { drawn }.layoutPriority(-1)
            } else {
                drawn.layoutPriority(-1)
            }
        } else {
            // The slot has no image by that name: a mark where it would be, rather than nothing,
            // drawn within the box when the image has a side.
            let mark = Image(systemName: "photo")
            if image.width == nil && image.height == nil {
                mark.foregroundStyle(Theme.textMuted)
            } else {
                mark.resizable().scaledToFit().foregroundStyle(Theme.textMuted)
            }
        }
    }

    /// A sized image's box: the sides given, and with one alone the other at the picture's own
    /// proportion, from its pixel size, the whole box scaled down where that side would pass a
    /// side's bound (`WidgetDocument.sides`). With no picture by that name the side given is all there is.
    static func box(_ image: WidgetNode.Image, pixels: CGSize?) -> (width: CGFloat?, height: CGFloat?) {
        let width = image.width.map { CGFloat($0) }, height = image.height.map { CGFloat($0) }
        guard let pixels, pixels.width > 0, pixels.height > 0 else { return (width, height) }
        let bound = CGFloat(WidgetDocument.sides.upperBound)
        switch (width, height) {
        case (let width?, nil):
            let tall = width * pixels.height / pixels.width, scale = min(1, bound / tall)
            return (width * scale, tall * scale)
        case (nil, let height?):
            let wide = height * pixels.width / pixels.height, scale = min(1, bound / wide)
            return (wide * scale, height * scale)
        default: return (width, height)
        }
    }

    /// A picture's pixel size, read from its header without decoding it, so the extension's
    /// memory holds one decoded copy, the one drawn.
    static func pixels(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // Every writer keeps a picture through `WidgetSlotEdits`, which re-encodes it upright, and
        // a record's copy is that one as received, so the header's size is the size drawn.
        return CGSize(width: width, height: height)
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
        case .circular: base.gaugeStyle(.accessoryCircular).tint(tint).scaledToFit().modifier(GaugeWidth(widths: context.gaugeWidths)).layoutPriority(-1)
        case .circularCapacity: base.gaugeStyle(.accessoryCircularCapacity).tint(tint).scaledToFit().modifier(GaugeWidth(widths: context.gaugeWidths)).layoutPriority(-1)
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

    /// An image with a side given is drawn in its box (`imageView`'s own frame and clip hold a
    /// filled picture to it, corner and all) and is fixed there as a glyph is: it neither takes a
    /// row's room nor gives way to what is beside it. With neither side, an image takes the room
    /// it is given and gives it up first.
    struct ImageBox: ViewModifier {
        let width: CGFloat?, height: CGFloat?
        init(_ box: (width: CGFloat?, height: CGFloat?)) { (width, height) = box }

        func body(content: Content) -> some View {
            if width == nil && height == nil {
                content
            } else {
                content.frame(width: width, height: height)
            }
        }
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
                    .toggleStyle(WidgetSwitch(hidden: hidden))
            case (_, .turn):
                Button(intent: WatchCueIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (.toggle, _):
                Toggle(isOn: control.on, intent: WatchOpenIntent()) { label(control) }
                    .toggleStyle(WidgetSwitch(hidden: hidden))
            case (_, .open), (_, .run), (_, .request), (_, .url):
                Button(intent: WatchOpenIntent()) { label(control) }
            }
        }
#else
        Group {
            switch (control.kind, control.action) {
            case (.button, .open) where context.borderedButtons:
                // A Live Activity follows a link in the expanded island alone, so its button opens
                // Topo by the turn's intent, at a revision no document has, so no cue is kept.
                Button(intent: WidgetCueIntent(slot: context.slot, control: control.id, revision: 0)) {
                    label(control)
                }
                .modifier(WidgetButtonLook(bordered: true))
            case (_, .open):
                Link(destination: WidgetURL.open) { label(control) }
            case (.link, .turn):
                Link(destination: WidgetURL.cue(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (.link, .url):
                Link(destination: WidgetURL.opening(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
            case (.toggle, .turn):
                Toggle(isOn: control.on, intent: WidgetCueIntent(slot: context.slot, control: control.id, revision: context.revision,
                                                                turningOn: !control.on)) { label(control) }
                    .toggleStyle(WidgetSwitch(hidden: hidden))
            case (.toggle, _) where control.unlock:
                Toggle(isOn: control.on, intent: WidgetUnlockedRunIntent(slot: context.slot, control: control.id,
                                                                        revision: context.revision, turningOn: !control.on)) {
                    label(control)
                }
                .toggleStyle(WidgetSwitch(hidden: hidden))
            case (.toggle, _):
                Toggle(isOn: control.on, intent: WidgetRunIntent(slot: context.slot, control: control.id, revision: context.revision,
                                                                turningOn: !control.on)) { label(control) }
                    .toggleStyle(WidgetSwitch(hidden: hidden))
            case (_, .turn):
                Button(intent: WidgetCueIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
                .modifier(WidgetButtonLook(bordered: context.borderedButtons || !context.family.isAccessory))
            case (_, _) where control.unlock:
                // A run, a request or a URL whose tap asks for the phone to be unlocked first.
                Button(intent: WidgetUnlockedRunIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
                .modifier(WidgetButtonLook(bordered: context.borderedButtons || !context.family.isAccessory))
            case (_, _):
                // A run, a request or a URL: the app runs it, or opens the URL with Topo in front.
                Button(intent: WidgetRunIntent(slot: context.slot, control: control.id, revision: context.revision)) {
                    label(control)
                }
                .modifier(WidgetButtonLook(bordered: context.borderedButtons || !context.family.isAccessory))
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

/// A circular gauge drawn at a watch's width in a preview, and untouched otherwise.
private struct GaugeWidth: ViewModifier {
    let widths: (here: CGFloat, watch: CGFloat)?

    func body(content: Content) -> some View {
        if let widths, widths.here > 0 {
            content.scaleEffect(widths.watch / widths.here).frame(width: widths.watch, height: widths.watch)
        } else {
            content
        }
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
/// the markers' dots. The ranges are the document's, which hold everything it draws, so nothing is
/// rounded out to a tidier scale. The labels and the markers' words are the overlay's, placed by
/// `ChartMarks` at the positions the chart's own scale gives their numbers.
struct WidgetChartView: View {
    let chart: WidgetNode.Chart
    /// Where the chart is in its tree (`WidgetNodeView.path`).
    var path = "0"
    /// The layout check's recorder, which only the check sets.
    @Environment(\.widgetFit) private var fit

    /// A marker's dot covers this many square points, which is how Swift Charts sizes one.
    nonisolated static let markerArea: CGFloat = 36
    static let markerText = Font.system(size: 10, weight: .semibold)
    static let axisText = Font.system(size: 9)
    /// The room between a marker's dot and its words.
    nonisolated static let markerGap: CGFloat = 1
    /// How thick an axis's ticks are drawn.
    nonisolated static let tickWidth: CGFloat = 1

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
            }
        }
        .chartXScale(domain: chart.x.min...chart.x.max)
        .chartYScale(domain: chart.y.min...chart.y.max)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartOverlay { proxy in
            Color.clear.anchorPreference(key: Scale.self, value: .bounds) { _ in scale(proxy) }
        }
    }

    /// The chart, with the room its labels are drawn in: a column as wide as the widest y label
    /// and its tick, up to `yLabelShare` of the chart's width, beside the plot, and a line of x
    /// labels under it, below the x ticks, each held by the labels themselves, hidden. Over it all, the labels and the markers' words
    /// where `ChartMarks` puts them, a label wider than its room cut short, so words never take
    /// the plot's room or reach past the chart.
    var body: some View {
        VStack(spacing: Self.labelGap + ticks.x) {
            LabelledRow {
                if !chart.y.labels.isEmpty {
                    ZStack { ForEach(Array(chart.y.labels.enumerated()), id: \.offset) { label($0.element) } }
                        .padding(.trailing, ticks.y).hidden()
                }
                if let fit { WidgetFitBox(told: { [path, id = chart.id] in fit.chart(.init(path: path, id: id, has: $0)) }) { plot } } else { plot }
            }
            if let first = chart.x.labels.first { label(first).hidden() }
        }
        .overlayPreferenceValue(Scale.self) { scale in
            if let scale {
                GeometryReader { geometry in
                    marks(plot: geometry[scale.plot], scale: scale)
                }
                .clipped()
            }
        }
    }

    nonisolated static let labelGap: CGFloat = 2
    /// The most of the chart's width its y labels take; the plot has the rest.
    nonisolated static let yLabelShare: CGFloat = 0.4

    /// Where the plot is, and where the chart's own scale puts each label's and each marker's
    /// number, from the plot's corner: read off Swift Charts, so no label is placed on a scale of
    /// its own.
    struct Placing {
        var plot: Anchor<CGRect>
        var x: [CGFloat]
        var y: [CGFloat]
        var dots: [CGPoint]
    }

    struct Scale: PreferenceKey {
        static let defaultValue: Placing? = nil
        static func reduce(value: inout Placing?, nextValue: () -> Placing?) { value = value ?? nextValue() }
    }

    private func scale(_ proxy: ChartProxy) -> Placing? {
        guard let plot = proxy.plotFrame else { return nil }
        return Placing(plot: plot,
                       // A position the scale does not give is left out, so the counts differ and
                       // `marks` draws nothing rather than put a label or words at the corner.
                       x: chart.x.labels.compactMap { proxy.position(forX: $0.at) },
                       y: chart.y.labels.compactMap { proxy.position(forY: $0.at) },
                       dots: chart.markers.compactMap { marker in
                           proxy.position(forX: marker.at.x).flatMap { x in proxy.position(forY: marker.at.y).map { CGPoint(x: x, y: $0) } }
                       })
    }

    /// Each axis's tick length, 0 where it draws none (or has no labels to tick).
    private var ticks: (x: CGFloat, y: CGFloat) {
        (chart.x.labels.isEmpty ? 0 : CGFloat(chart.x.ticks ?? 0), chart.y.labels.isEmpty ? 0 : CGFloat(chart.y.ticks ?? 0))
    }

    /// The ticks, then the labels and the markers' words, in `ChartMarks.Layout`; nothing while the positions
    /// read off the scale are not one for each label and marker.
    @ViewBuilder
    private func marks(plot: CGRect, scale: Placing) -> some View {
        if scale.x.count == chart.x.labels.count, scale.y.count == chart.y.labels.count, scale.dots.count == chart.markers.count {
            ChartMarks.tickPath(plot: plot, x: scale.x, y: scale.y, ticks: ticks)
                .stroke(Theme.textMuted, style: StrokeStyle(lineWidth: Self.tickWidth))
            placed(plot: plot, scale: scale)
        }
    }

    private func placed(plot: CGRect, scale: Placing) -> some View {
        let markers = chart.markers.enumerated().compactMap { index, marker in marker.text.map { (index, marker, $0) } }
        return ChartMarks.Layout(plot: plot, x: scale.x, y: scale.y, ticks: ticks,
                                 markers: markers.map { index, marker, _ in
                                     (dot: CGPoint(x: plot.minX + scale.dots[index].x, y: plot.minY + scale.dots[index].y),
                                      side: marker.side == .above ? ChartMarks.Side.above : .below)
                                 }) {
            ForEach(Array((chart.x.labels + chart.y.labels).enumerated()), id: \.offset) { label($0.element) }
            ForEach(Array(markers.enumerated()), id: \.offset) { _, each in
                Text(verbatim: each.2).font(Self.markerText).foregroundStyle(each.1.colour?.color ?? Theme.text).lineLimit(1)
            }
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

/// Where a chart's labels and its markers' words go, apart from any view so a suite can hold it to
/// the plot's scale. Every rectangle is in the chart's frame, from its corner.
///
/// - An axis with ticks has one at each label's number, from the plot's edge out by its length,
///   drawn whether its label is or not.
/// - An x label is centred under the plot at its number's position, past its tick, a y label
///   beside it centred on its number's, before its tick, each moved in just far enough to stay
///   inside the frame. A y label is offered the column less its tick, so it never reaches it.
/// - A y label is held to the plot's height where it fits, so the lowest stays clear of the x labels.
/// - A marker's words are on their side of its dot, moved in to stay inside the frame (in a plot
///   too short for them, over the dot). Where they would meet a label or a tick they go on the
///   other side; where that meets one too they stay on the side asked for, and only the labels
///   they print over there are not drawn, their ticks staying: the marker's value is the data,
///   the label the scale. Words wider or taller than the frame sit at its corner and are clipped
///   with it.
enum ChartMarks {
    enum Side: Sendable { case above, below }

    struct Placed: Equatable, Sendable {
        /// The x labels' then the y labels', nil for one not drawn.
        var labels: [CGRect?]
        var markers: [CGRect]
    }

    /// `x` and `y` are the scale's positions from the plot's corner; the sizes are each label's
    /// and each marker's words', as drawn.
    static func place(frame: CGRect, plot: CGRect, x: [(at: CGFloat, size: CGSize)], y: [(at: CGFloat, size: CGSize)],
                      ticks: (x: CGFloat, y: CGFloat) = (0, 0), markers: [(dot: CGPoint, side: Side, size: CGSize)]) -> Placed {
        let gap = WidgetChartView.labelGap
        var labels: [CGRect?] = x.map { at, size in
            inside(CGRect(x: plot.minX + at - size.width / 2, y: plot.maxY + ticks.x + gap, width: size.width, height: size.height), frame)
        } + y.map { at, size in
            // Held to the plot's height where it fits, so the lowest y label stays clear of the
            // x labels' row at the corner they share.
            inside(CGRect(x: plot.minX - ticks.y - gap - size.width, y: plot.minY + at - size.height / 2, width: size.width, height: size.height),
                   plot.height >= size.height ? CGRect(x: frame.minX, y: plot.minY, width: frame.width, height: plot.height) : frame)
        }
        let ticked = tickRects(plot: plot, x: x.map(\.at), y: y.map(\.at), ticks: ticks)
        let reach = WidgetChartView.markerArea.squareRoot() / 2 + WidgetChartView.markerGap
        var placed: [CGRect] = []
        for (dot, side, size) in markers {
            func words(_ side: Side) -> CGRect {
                inside(CGRect(x: dot.x - size.width / 2, y: side == .above ? dot.y - reach - size.height : dot.y + reach,
                              width: size.width, height: size.height), frame)
            }
            // A label still drawn, or any tick, which is drawn whatever its label.
            func meets(_ rect: CGRect) -> Bool {
                labels.contains { $0.map { overlap(rect, $0) } ?? false } || ticked.contains { overlap(rect, $0) }
            }
            let asked = words(side), other = words(side == .above ? .below : .above)
            let rect = !meets(asked) || meets(other) ? asked : other
            for index in labels.indices where labels[index].map({ overlap(rect, $0) }) ?? false { labels[index] = nil }
            placed.append(rect)
        }
        return Placed(labels: labels, markers: placed)
    }

    /// Each label's tick as drawn, the x labels' then the y labels'; none where its axis has no ticks.
    static func tickRects(plot: CGRect, x: [CGFloat], y: [CGFloat], ticks: (x: CGFloat, y: CGFloat)) -> [CGRect] {
        let width = WidgetChartView.tickWidth
        return (ticks.x > 0 ? x.map { CGRect(x: plot.minX + held($0, plot.width) - width / 2, y: plot.maxY, width: width, height: ticks.x) } : [])
            + (ticks.y > 0 ? y.map { CGRect(x: plot.minX - ticks.y, y: plot.minY + held($0, plot.height) - width / 2, width: ticks.y, height: width) } : [])
    }

    /// A tick's position along the plot, held half its width in from each end, so one at the
    /// plot's edge is drawn whole rather than half clipped with the chart.
    static func held(_ at: CGFloat, _ length: CGFloat) -> CGFloat {
        let half = WidgetChartView.tickWidth / 2
        return length > 2 * half ? min(max(at, half), length - half) : at
    }

    /// The width a y label is offered beside a plot this wide: the column less its tick.
    static func yLabelWidth(beside plot: CGFloat, ticks: CGFloat) -> CGFloat {
        max(0, LabelledRow.column(beside: plot) - ticks)
    }

    /// Each axis's ticks, one at each label's number on the scale, from the plot's edge out by
    /// the axis's length: one path, so a chart's ticks are one drawing however many there are.
    static func tickPath(plot: CGRect, x: [CGFloat], y: [CGFloat], ticks: (x: CGFloat, y: CGFloat)) -> Path {
        Path { path in
            if ticks.x > 0 {
                for at in x.map({ held($0, plot.width) }) {
                    path.move(to: CGPoint(x: plot.minX + at, y: plot.maxY))
                    path.addLine(to: CGPoint(x: plot.minX + at, y: plot.maxY + ticks.x))
                }
            }
            if ticks.y > 0 {
                for at in y.map({ held($0, plot.height) }) {
                    path.move(to: CGPoint(x: plot.minX, y: plot.minY + at))
                    path.addLine(to: CGPoint(x: plot.minX - ticks.y, y: plot.minY + at))
                }
            }
        }
    }

    /// `rect` moved in just far enough to be inside `frame`; one larger than `frame` on a side is
    /// put at its start on that side.
    static func inside(_ rect: CGRect, _ frame: CGRect) -> CGRect {
        var rect = rect
        rect.origin.x = max(frame.minX, min(rect.minX, frame.maxX - rect.width))
        rect.origin.y = max(frame.minY, min(rect.minY, frame.maxY - rect.height))
        return rect
    }

    /// Whether two rectangles share any area: touching edges do not.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }

    /// The x labels, the y labels and the markers' words, as subviews in that order, placed by
    /// `place`; one not drawn is put past the frame, which the chart clips.
    struct Layout: SwiftUI.Layout {
        let plot: CGRect
        let x: [CGFloat]
        let y: [CGFloat]
        let ticks: (x: CGFloat, y: CGFloat)
        let markers: [(dot: CGPoint, side: Side)]

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            proposal.replacingUnspecifiedDimensions()
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            let frame = CGRect(origin: .zero, size: bounds.size)
            let column = ChartMarks.yLabelWidth(beside: plot.width, ticks: ticks.y)
            let widths = x.map { _ in plot.width } + y.map { _ in column } + markers.map { _ in frame.width }
            let proposals = widths.map { ProposedViewSize(width: max(0, $0), height: nil) }
            let sizes = zip(subviews, proposals).map { $0.sizeThatFits($1) }
            let placed = ChartMarks.place(frame: frame, plot: plot,
                                          x: zip(x, sizes).map { (at: $0, size: $1) },
                                          y: zip(y, sizes.dropFirst(x.count)).map { (at: $0, size: $1) }, ticks: ticks,
                                          markers: zip(markers, sizes.dropFirst(x.count + y.count)).map { (dot: $0.dot, side: $0.side, size: $1) })
            let rects = placed.labels + placed.markers.map { Optional($0) }
            for (index, subview) in subviews.enumerated() where index < rects.count {
                let rect = rects[index] ?? CGRect(x: -frame.width - 100, y: -frame.height - 100, width: 0, height: 0)
                subview.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.minY), anchor: .topLeading, proposal: proposals[index])
            }
        }
    }
}

#if os(iOS)
/// A Home Screen widget's button: the system's bordered capsule, asked for by name. A button that
/// names no style is WidgetKit's capsule on a widget and bare words where a preview or the layout
/// check draws it, 14 points shorter. A Lock Screen widget's button keeps the system's own look, and a Live Activity's
/// is bordered.
private struct WidgetButtonLook: ViewModifier {
    let bordered: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if bordered {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule)
        } else {
            content
        }
    }
}
#endif

/// A toggle drawn in shapes: the system's switch is UIKit's, which draws on a widget and nowhere
/// a test can render it. The state drawn is the document's `on`; the tap is the intent's.
struct WidgetSwitch: ToggleStyle {
    /// Under a private stack on a locked phone: the switch says neither on nor off, its knob
    /// centred on the track's own colour and its state read out as nothing.
    var hidden = false

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn && !hidden ? Theme.primary : Theme.border)
                    .frame(width: 34, height: 20)
                    .overlay(alignment: hidden ? .center : configuration.isOn ? .trailing : .leading) {
                        Circle().fill(Theme.onPrimary).padding(2)
                    }
                    .accessibilityHidden(hidden)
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
// MARK: The layout check's probes

extension EnvironmentValues {
    /// Set by the layout check alone (`WidgetFit`, the app's); nil wherever a widget is drawn.
    @Entry var widgetFit: WidgetFitRecorder? = nil
}

/// What the layout check is told as a tree is laid out at its family's size: each text's room
/// against the height its words need, each image's room, each chart's plot's, and the tree's own size against the
/// room inside the family's margins. Layout runs more than once a render, so each is kept by
/// its place, the last pass's.
/// SwiftUI lays a tree out on the main thread, but `Layout`'s calls are not isolated to it, so
/// what is told is kept under a lock.
final class WidgetFitRecorder: @unchecked Sendable {
    struct Text: Equatable { var path: String; var id: String?; var words: String; var needs: CGFloat; var has: CGFloat }
    struct Image: Equatable { var path: String; var name: String; var has: CGSize }
    struct Chart: Equatable { var path: String; var id: String?; var has: CGSize }
    private let lock = NSLock()
    private var told: (texts: [Text], images: [Image], charts: [Chart], tree: (wants: CGSize, room: CGSize)?) = ([], [], [], nil)

    var texts: [Text] { lock.withLock { told.texts } }
    var images: [Image] { lock.withLock { told.images } }
    var charts: [Chart] { lock.withLock { told.charts } }
    /// The tree's size where it is offered `room`, and the room.
    var tree: (wants: CGSize, room: CGSize)? { lock.withLock { told.tree } }

    func text(_ each: Text) {
        lock.withLock {
            if let at = told.texts.firstIndex(where: { $0.path == each.path }) { told.texts[at] = each } else { told.texts.append(each) }
        }
    }
    func image(_ each: Image) {
        lock.withLock {
            if let at = told.images.firstIndex(where: { $0.path == each.path }) { told.images[at] = each } else { told.images.append(each) }
        }
    }
    func chart(_ each: Chart) {
        lock.withLock {
            if let at = told.charts.firstIndex(where: { $0.path == each.path }) { told.charts[at] = each } else { told.charts.append(each) }
        }
    }
    func tree(wants: CGSize, room: CGSize) { lock.withLock { told.tree = (wants, room) } }
}

/// Lays out its first view as if it stood alone, and asks its second, hidden, how tall it is at
/// the first's width: the text as drawn, and its words with no line limit. Its size and the
/// first's place are the first's, and a layout's guides are its views' (a stack's baselines
/// included), so the tree is laid out as without it.
struct WidgetFitText: Layout {
    let recorder: WidgetFitRecorder
    let path: String
    let id: String?
    let words: String

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        let unbounded = ProposedViewSize(width: bounds.width, height: nil)
        subviews[1].place(at: bounds.origin, proposal: unbounded)
        recorder.text(.init(path: path, id: id, words: words, needs: subviews[1].sizeThatFits(unbounded).height, has: bounds.height))
    }
}

/// Lays out its one view, an image or a chart's plot inside its labels, as if it stood alone and
/// tells `told` the room it was given.
struct WidgetFitBox: Layout {
    let told: @Sendable (CGSize) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        told(bounds.size)
    }
}

/// Takes the room it is offered and lays its one view out in it, centred, as a frame does, and
/// tells the recorder how big the view wants to be there: bigger than the room, what is past it
/// is cut off by the widget's edge.
struct WidgetFitRoot: Layout {
    let recorder: WidgetFitRecorder

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let room = ProposedViewSize(bounds.size)
        recorder.tree(wants: subviews[0].sizeThatFits(room), room: bounds.size)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: room)
    }
}
#endif
