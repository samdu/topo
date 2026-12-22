import SwiftUI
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

    /// What does not fit when `document` is drawn as slot `slot` at `now` on `phone`, at its sizes
    /// and its text size, its images read by `images`, as lines for `advice:`; nil when a family
    /// could not be drawn, so nothing is said of a layout that was not made.
    static func advice(_ document: WidgetDocument, slot: String, at now: Date, on phone: WidgetPreview.Phone,
                       images: (String) -> Data?) -> [String]? {
        let offered = Set(SurfacePresentation.families.map(WidgetFamilyName.init))
        var lines: [String] = []
        for (family, size, _) in WidgetPreview.families(on: phone.screen) where offered.contains(family) {
            guard let surface = SurfaceProvider.surface(document: document, slot: slot, family: family, at: now, images: images),
                  case .drawn = surface else { continue }
            let recorder = WidgetFitRecorder()
            let content = WidgetFitRoot(recorder: recorder) { SurfacePresentation(surface: surface) }
                .environment(\.widgetFit, recorder)
            let renderer = ImageRenderer(content: WidgetPreview.frame(content, surface: surface, family: family, size: size,
                                                                      appearance: .light, typeSize: phone.typeSize))
            guard renderer.cgImage != nil else { return nil }
            lines += said(recorder, family: family)
        }
        return lines
    }

    /// What `recorder` was told of `family`, at most `linesPerFamily` lines and a count of the rest.
    static func said(_ recorder: WidgetFitRecorder, family: WidgetFamilyName) -> [String] {
        var found: [String] = []
        if let (wants, room) = recorder.tree, wants.width > room.width + tolerance || wants.height > room.height + tolerance {
            // The tree is centred in its room, so it runs half its excess past each side: into the
            // system's margins, which are drawn, and past them the widget's edge, which cuts it.
            let margin = WidgetPreview.margin(family)
            let past = max(wants.width - room.width, wants.height - room.height) / 2
            found.append("the tree needs \(points(wants)) and has \(points(room)) inside the widget's margins; "
                + (past > margin + tolerance ? "what is past the widget's edge is cut off" : "it runs into the margins the system keeps clear"))
        }
        // Layout reaches the nodes in its own order; they are said in the tree's.
        for text in recorder.texts.sorted(by: { order($0.path, $1.path) }) where text.needs > text.has + tolerance {
            found.append("the text\(quoted(text.words)) (\(place(text.id, text.path))) is cut short: its words need \(Int(text.needs.rounded(.up))) pt of height and it has \(Int(text.has.rounded(.down)))")
        }
        for image in recorder.images.sorted(by: { order($0.path, $1.path) }) where image.has.width < 1 || image.has.height < 1 {
            found.append("the image \(image.name) (at \(image.path)) is left no room")
        }
        if found.count > linesPerFamily {
            found = Array(found.prefix(linesPerFamily)) + ["and \(found.count - linesPerFamily) more"]
        }
        return found.map { "layout: \(family.rawValue): \($0)" }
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
