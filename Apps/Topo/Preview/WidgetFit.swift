import SwiftUI
import TopoTools
import WidgetKit

/// The layout check `topo widget set` and `preview` make on the phone (docs/widgets.md, *The
/// layout check*): each family the preview draws, laid out at this phone's size through the
/// extension's own presentation, as `WidgetPreview` draws it, with the probes of
/// `WidgetFitRecorder` round its texts, its images and its root, which leave every pixel where it
/// was. What does not fit is said a family at a time, by the node's id or its place.
@MainActor
enum WidgetFit {
    /// The most lines said of one family; past it, a count of the rest.
    static let linesPerFamily = 4
    /// Room short by less than this is the layout's rounding, not a cut.
    static let tolerance: CGFloat = 0.5

    /// The least height a chart's plot is drawn at with nothing said. A line under two lines of
    /// words on the smallest Lock Screen has 12.7 points and still shows its shape; a chart the
    /// rows round it have squeezed out has 1.
    static let leastPlot: CGFloat = 12

    /// One thing that does not fit: what it is of, so it is said once however many moments have it,
    /// and its words.
    struct Fault: Equatable {
        var key: String
        var words: String
    }

    /// What does not fit when `document` is drawn as slot `slot` on `phone`, at its sizes and its
    /// text size, at `now` and at each later step that changes a family's tree, its images read by
    /// `images`, and what of it draws nothing; nil when a family could not be drawn, so nothing is
    /// said of a layout that was not made. A fault is said at the first moment that has it, with the
    /// step's time when that is not `now`. A layout holds the main thread some milliseconds, and a
    /// document of 48 steps has hundreds, so the main actor is given up before each after the first.
    ///
    /// A family draws nothing where its picture is its background alone in light and in dark
    /// (`PreviewSheet.inked`). A tree the document wrote, a family's own or the default, is empty
    /// where every family that uses it draws nothing at every moment. A default that draws nothing
    /// in some of its families alone is not: the Lock Screen's line keeps one text and one glyph, so
    /// a chart, a gauge or a picture draws nothing there and is whole everywhere else.
    static func check(_ document: WidgetDocument, slot: String, at now: Date, on phone: WidgetPreview.Phone,
                      images: (String) -> Data?) async -> WidgetSlotEdits.LaidOut? {
        var made = WidgetSlotEdits.LaidOut(), drawn = false
        var defaults: (used: Int, empty: Int) = (0, 0)
        for (family, size, _) in WidgetPreview.families(of: document, on: phone) {
            let pad = WidgetPreview.elsewhere(family, on: phone)
            var found: [String] = [], said: Set<String> = [], last: WidgetNode?
            var inks: [(at: Date, ink: Ink)] = []
            // A step changes the tree alone, never the document's tint, so one ground does for all.
            var grounds: [PreviewSheet.Appearance: CGImage] = [:]
            for moment in [now] + document.stages(for: family, after: now).map(\.at) {
                guard let surface = SurfaceProvider.surface(document: document, slot: slot, family: family, at: moment, images: images),
                      case .drawn(let node, _, _, _) = surface, node != last else { continue }
                last = node
                if drawn { await Task.yield() }
                drawn = true
                func picture(_ content: some View, _ appearance: PreviewSheet.Appearance) -> CGImage? {
                    PreviewSheet.image(of: WidgetPreview.frame(content, surface: surface, family: family, size: size,
                                                               appearance: appearance, typeSize: phone.typeSize), scale: 1)
                }
                func inked(_ content: some View, _ appearance: PreviewSheet.Appearance) -> Bool? {
                    guard let drawn = picture(content, appearance), let ground = grounds[appearance] ?? picture(Color.clear, appearance) else { return nil }
                    grounds[appearance] = ground
                    return PreviewSheet.inked(drawn, over: ground)
                }
                let recorder = WidgetFitRecorder()
                let content = WidgetFitRoot(recorder: recorder) { SurfacePresentation(surface: surface) }
                    .environment(\.widgetFit, recorder)
                guard let light = inked(content, .light) else { return nil }
                var ink = Ink.seen
                if !light {
                    guard let dark = inked(SurfacePresentation(surface: surface), .dark) else { return nil }
                    ink = dark ? .darkAlone : .none
                }
                inks.append((moment, ink))
                for fault in faults(recorder, family: family, charts: node.charts) where said.insert(fault.key).inserted {
                    // A tree said to be cut off is not said again for running into its margins.
                    if fault.key == "tree cut" { said.insert("tree") }
                    found.append((moment == now ? "" : "from \(ToolDates.write(moment)), ") + fault.words)
                }
            }
            made.advice += capped(found, family: family, onPad: pad)
            guard !inks.isEmpty else { continue }
            let own = document.families[family] != nil, empty = !inks.contains { $0.ink != .none }
            if !own { defaults = (defaults.used + 1, defaults.empty + (empty ? 1 : 0)) }
            if own, empty { made.empty.append("the \(family.rawValue) tree draws nothing") }
            made.blank += capped(blank(inks, family: family, own: own, now: now), family: family, onPad: pad).map { .init(family: family.rawValue, line: $0) }
        }
        if defaults.used > 0, defaults.empty == defaults.used { made.empty.append("the default tree draws nothing in any family that uses it") }
        return made
    }

    /// What a family's picture shows on its background: something in light, something in dark
    /// alone, or nothing in either. Dark is drawn only where light shows nothing, so a tree that
    /// shows nothing in dark alone is not told.
    enum Ink { case seen, darkAlone, none }

    /// What is said of a family over the moments of `inks`, in time's order: each stretch of them in
    /// which it draws nothing, or nothing in light, with when it starts and ends.
    static func blank(_ inks: [(at: Date, ink: Ink)], family: WidgetFamilyName, own: Bool, now: Date) -> [String] {
        var stretches: [(at: Date, ink: Ink, until: Date?)] = []
        for (at, ink) in inks where ink != stretches.last?.ink {
            if !stretches.isEmpty { stretches[stretches.count - 1].until = at }
            stretches.append((at, ink, nil))
        }
        return stretches.filter { $0.ink != .seen }.map { stretch in
            let from = stretch.at == now ? "" : "from \(ToolDates.write(stretch.at)), "
            let until = stretch.until.map { " until \(ToolDates.write($0))" } ?? ""
            let light = stretch.ink == .darkAlone ? " in light appearance" : ""
            let why = family == .accessoryInline && stretch.ink == .none ? ": this family keeps one text and one glyph" : ""
            return "\(from)\(own ? "its tree" : "the default's tree") draws nothing here\(light)\(until)\(why)"
        }
    }

    /// `found` as `family`'s lines, at most `linesPerFamily` and a count of the rest; `onPad` where
    /// a phone laid the family out for an iPad, whose size it does not know.
    static func capped(_ found: [String], family: WidgetFamilyName, onPad: Bool = false) -> [String] {
        let kept = found.count > linesPerFamily ? Array(found.prefix(linesPerFamily)) + ["and \(found.count - linesPerFamily) more"] : found
        return kept.map { "layout: \(family.rawValue): \(onPad ? "at the smallest iPad's size, " : "")\($0)" }
    }

    /// What `recorder` was told of `family` that does not fit, the tree first and then its nodes in
    /// the tree's order; `charts` is how many charts the tree holds, one the layout never reached
    /// having no room.
    static func faults(_ recorder: WidgetFitRecorder, family: WidgetFamilyName, charts: Int) -> [Fault] {
        var found: [Fault] = []
        if let (wants, room) = recorder.tree, wants.width > room.width + tolerance || wants.height > room.height + tolerance {
            // The tree is centred in its room, so it runs half its excess past each side: into the
            // system's margins, which are drawn, and past them the widget's edge, which cuts it.
            let cut = max(wants.width - room.width, wants.height - room.height) / 2 > WidgetPreview.margin(family) + tolerance
            found.append(Fault(key: cut ? "tree cut" : "tree", words: "the tree needs \(points(wants)) and has \(points(room)) inside the widget's margins; "
                + (cut ? "what is past the widget's edge is cut off" : "it runs into the margins the system keeps clear")))
        }
        // Layout reaches the nodes in its own order; they are said in the tree's.
        for text in recorder.texts.sorted(by: { order($0.path, $1.path) }) where text.needs > text.has + tolerance {
            found.append(Fault(key: "text \(text.path)", words: "the text\(quoted(text.words)) (\(place(text.id, text.path))) is cut short: its words need \(Int(text.needs.rounded(.up))) pt of height and it has \(Int(text.has.rounded(.down)))"))
        }
        for image in recorder.images.sorted(by: { order($0.path, $1.path) }) where image.has.width < 1 || image.has.height < 1 {
            found.append(Fault(key: "image \(image.path)", words: "the image \(image.name) (at \(image.path)) is left no room"))
        }
        for chart in recorder.charts.sorted(by: { order($0.path, $1.path) }) where chart.has.height < leastPlot - tolerance {
            found.append(Fault(key: "chart \(chart.path)", words: "the chart (\(place(chart.id, chart.path))) is squeezed: its lines have \(Int(max(0, chart.has.height).rounded(.down))) pt of height and need \(Int(leastPlot)) to be read"))
        }
        if recorder.charts.count < charts {
            found.append(Fault(key: "chart undrawn", words: "\(charts - recorder.charts.count == 1 ? "a chart is" : "\(charts - recorder.charts.count) charts are") left no room"))
        }
        return found
    }

    /// Whether the node at `a` comes before the one at `b` in the tree: their places' indexes
    /// compared as numbers, so `0.2` comes before `0.10`.
    static func order(_ a: String, _ b: String) -> Bool {
        a.split(separator: ".").map { Int($0) ?? 0 }.lexicographicallyPrecedes(b.split(separator: ".").map { Int($0) ?? 0 })
    }

    static func points(_ size: CGSize) -> String {
        "\(Int(size.width.rounded(.up)))×\(Int(size.height.rounded(.up))) pt"
    }

    static func place(_ id: String?, _ path: String) -> String {
        id.map { "id \($0), at \(path)" } ?? "at \(path)"
    }

    /// A text's words as said: the first 24 characters, quoted.
    static func quoted(_ words: String) -> String {
        // A clock or a date may have no words of its own: its place names it.
        guard !words.isEmpty else { return "" }
        let shown = words.count > 24 ? String(words.prefix(24)).trimmingCharacters(in: .whitespaces) + "…" : words
        return " \"\(shown)\""
    }
}

private extension WidgetNode {
    /// How many charts the tree holds.
    var charts: Int {
        var count = 0
        walk { if case .chart = $0 { count += 1 } }
        return count
    }
}
