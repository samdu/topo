#if os(iOS) || os(watchOS)
import AppIntents
import SwiftUI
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

    var body: some View {
        switch node {
        case .stack(let stack): stackView(stack)
        case .text(let text): textView(text)
        case .glyph(let glyph): glyphView(glyph)
        case .image(let image): imageView(image)
        case .gauge(let gauge): gaugeView(gauge)
        case .progress(let progress):
            progressView(progress)
        case .shape(let shape): shapeView(shape)
        case .topo(let pose):
            // Pictures take the room the words and the controls leave.
            WidgetMascotView(pose: pose).layoutPriority(-1)
        case .spacer(let min): Spacer(minLength: min)
        case .divider: Divider()
        case .control(let control): controlView(control)
        }
    }

    private func child(_ node: WidgetNode, _ index: Int) -> WidgetNodeView {
        WidgetNodeView(node: node, context: context, path: "\(path).\(index)")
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
            .foregroundStyle(text.colour?.color ?? Theme.text)
            .lineLimit(text.lines)
            .privacySensitive(context.privateText)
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
        Image(systemName: glyph.symbol)
            .font(.system(size: glyph.size))
            .foregroundStyle(glyph.colour?.color ?? Theme.text)
            .accessibilityIdentifier("widget-glyph-\(path)")
    }

    @ViewBuilder
    private func imageView(_ image: WidgetNode.Image) -> some View {
        if let data = context.images[image.name], let picture = UIImage(data: data) {
            Image(uiImage: picture)
                .resizable()
                .aspectRatio(contentMode: image.fit == .fill ? .fill : .fit)
                .frame(minWidth: 0, minHeight: 0)
                .clipShape(RoundedRectangle(cornerRadius: image.corner))
                .layoutPriority(-1)
        } else {
            // The slot has no image by that name: a mark where it would be, rather than nothing.
            Image(systemName: "photo").foregroundStyle(Theme.textMuted)
        }
    }

    @ViewBuilder
    private func gaugeView(_ gauge: WidgetNode.Gauge) -> some View {
        let tint = gauge.colour?.color ?? Theme.highlight
        let base = Gauge(value: gauge.value, in: gauge.min...gauge.max) {
            Text(verbatim: gauge.label ?? "")
        } currentValueLabel: {
            Text(verbatim: Self.number(gauge.value))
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
                GeometryReader { space in
                    Image(systemName: "arrowtriangle.down.fill")
                        .font(.system(size: Self.caretSize))
                        .foregroundStyle(Theme.text)
                        .position(x: space.size.width * fraction, y: space.size.height / 2)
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

    /// The bar itself: the system's gauge, or shapes when the document gives a thickness or a
    /// track, since the gauge fixes both. The filled part is cut by the track's own ends, so a
    /// value near nothing is drawn as little as it is.
    @ViewBuilder
    private func barView(_ progress: WidgetNode.Progress) -> some View {
        let colour = progress.colour?.color ?? Theme.highlight
        if progress.thickness == nil, progress.track == nil {
            Gauge(value: progress.value) { EmptyView() }
                .gaugeStyle(.linearCapacity)
                .tint(colour)
        } else {
            GeometryReader { space in
                Capsule().fill(progress.track?.color ?? Theme.border)
                    .overlay(alignment: .leading) {
                        Capsule().fill(colour).frame(width: space.size.width * progress.value)
                    }
                    .clipShape(Capsule())
            }
            .frame(height: progress.thickness.map { CGFloat($0) } ?? Self.barThickness)
            .accessibilityElement()
            .accessibilityValue(Text(progress.value, format: .percent.precision(.fractionLength(0))))
        }
    }

    /// Its sides are fixed rather than the most it takes: a shape that could give way is the first
    /// thing a crowded stack squeezes, to nothing.
    private func shapeView(_ shape: WidgetNode.Shape) -> some View {
        let width = shape.width.map { CGFloat($0) }, height = shape.height.map { CGFloat($0) }
        return Group {
            switch shape.form {
            case .capsule: Capsule().fill(shape.colour?.color ?? Theme.highlight)
            case .rectangle: RoundedRectangle(cornerRadius: shape.corner).fill(shape.colour?.color ?? Theme.highlight)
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
