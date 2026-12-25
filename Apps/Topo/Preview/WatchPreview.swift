import SwiftUI

/// The watch a preview draws for: Apple's sizes for a 41 mm and a 45 mm watch, both in one
/// picture, since the phone cannot tell which one is worn. A surface that fits the smaller fits
/// them all but the 40 mm.
struct WatchPreview {
    /// What a picture calls it: `41 mm`.
    var name: String
    /// The Smart Stack's card (Human Interface Guidelines, *Live Activities* and *Widgets*,
    /// watchOS dimensions).
    var card: CGSize
    /// The room a face gives each family. Apple gives no size for a line on a face, so
    /// `accessoryInline` is as wide as the rectangle, and its caption says that is a guess.
    var face: [WidgetFamilyName: CGSize]
    /// The text styles at the size this watch is set to out of the box.
    var text: [WidgetNode.Text.Style: CGFloat]

    /// The face's figures are the *Complications* page's: the circular image, and the large
    /// rectangular one without a title.
    static let sizes: [WatchPreview] = [
        WatchPreview(name: "41 mm", card: CGSize(width: 165, height: 72.5),
                     face: [.accessoryCircular: CGSize(width: 44.5, height: 44.5), .accessoryRectangular: CGSize(width: 171.5, height: 73),
                            .accessoryInline: CGSize(width: 171.5, height: 20)],
                     text: styles(largeTitle: 36, title: 34, title2: 28, title3: 19, body: 16, caption: 15, caption2: 14, footnote: 13)),
        WatchPreview(name: "45 mm", card: CGSize(width: 184, height: 80.5),
                     face: [.accessoryCircular: CGSize(width: 50, height: 50), .accessoryRectangular: CGSize(width: 193, height: 82),
                            .accessoryInline: CGSize(width: 193, height: 22)],
                     text: styles(largeTitle: 40, title: 38, title2: 30, title3: 20, body: 17, caption: 16, caption2: 15, footnote: 14)),
    ]

    /// *Typography*, watchOS Dynamic Type sizes: Large (a 41 mm watch's default) and xLarge (a
    /// 45 mm one's). The page lists neither a callout nor a subheadline, which are taken for the
    /// body and the caption.
    private static func styles(largeTitle: CGFloat, title: CGFloat, title2: CGFloat, title3: CGFloat, body: CGFloat,
                               caption: CGFloat, caption2: CGFloat, footnote: CGFloat) -> [WidgetNode.Text.Style: CGFloat] {
        [.largeTitle: largeTitle, .title: title, .title2: title2, .title3: title3, .headline: body, .body: body, .callout: body,
         .subheadline: caption, .caption: caption, .caption2: caption2, .footnote: footnote]
    }

    /// The room between the two watches' pictures.
    static let gap: CGFloat = 8

    /// The size of a tile holding `sizes` one above the other.
    static func stacked(_ sizes: [CGSize]) -> CGSize {
        CGSize(width: sizes.map(\.width).max() ?? 0,
               height: sizes.map(\.height).reduce(0, +) + gap * CGFloat(max(sizes.count - 1, 0)))
    }

    /// What the caption says of a tile's size, each watch named.
    static func measure(_ size: (WatchPreview) -> CGSize) -> String {
        sizes.map { "\($0.name) \(PreviewSheet.points(size($0).width))×\(PreviewSheet.points(size($0).height)) pt" }.joined(separator: ", ")
    }

    /// `content` for each watch, the smaller above, dark as a watch always is, its words not
    /// following the phone's text size.
    static func stack(_ content: @escaping (WatchPreview) -> some View) -> some View {
        VStack(alignment: .leading, spacing: gap) {
            ForEach(sizes, id: \.name) { content($0) }
        }
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, .large)
    }

    // MARK: A widget's families

    /// The families a preview draws of the watch extension's, the name of each picture's file and
    /// what its caption calls it. `accessoryCorner` is not one: its label curves round the face,
    /// which only the face draws.
    static let families: [(family: WidgetFamilyName, surface: String, title: String)] = [
        (.accessoryCircular, "watchCircular", "Watch, circular"),
        (.accessoryRectangular, "watchRectangular", "Watch, rectangular"),
        (.accessoryInline, "watchInline", "Watch, inline"),
    ]

    /// Said beside the watch's pictures: the layout check reads the phone's families alone (`WidgetFit`).
    static let unchecked = "not checked: the watch's families for what does not fit; look at their pictures"

    static let noCorner = "not drawn: accessoryCorner: its label curves round the watch face, which only the watch draws"

    /// The tiles of `document` on a watch face as slot `slot` at `now`, one a family it fills.
    @MainActor static func tiles(_ document: WidgetDocument, slot: String, at now: Date, images: (String) -> Data?) -> [PreviewSheet.Tile] {
        families.compactMap { family, name, title in
            guard let surface = SurfaceProvider.surface(document: document, slot: slot, family: family, at: now, images: images),
                  case .drawn(let node, _, _, _) = surface else { return nil }
            var what = ["drawn in full colour; the face may tint it"]
            if family == .accessoryInline { what.append("its width and font, which each face sets") }
            what += WidgetPreview.moving(node)
            var controlled = false, gauged = false
            node.walk { each in
                if case .control = each { controlled = true }
                if case .gauge(let gauge) = each, gauge.style != .linear { gauged = true }
            }
            let gauge = gauged ? gaugeWidth : nil
            if gauged { what.append("its gauge, the phone's drawn as wide as the face") }
            if controlled { what.append("its buttons, drawn as the phone's") }
            return PreviewSheet.Tile(
                surface: name, title: title, size: stacked(sizes.compactMap { $0.face[family] }), appearance: .dark,
                approximate: what, notes: [document.families[family] != nil ? "its own tree" : "the default's tree"],
                measure: measure { $0.face[family] ?? .zero },
                view: AnyView(stack { $0.complication(surface, family: family, gauge: gauge) }),
                ground: AnyView(stack { $0.complication(surface, family: family, gauge: gauge, inked: false) }))
        }
    }

    /// `surface` as this watch's face draws it: on black, since a face takes a widget's own
    /// background away, and cut to the family's shape; not `inked`, that ground alone.
    func complication(_ surface: Surface, family: WidgetFamilyName, gauge: CGFloat?, inked: Bool = true) -> some View {
        let size = face[family] ?? .zero
        return SurfacePresentation(surface: worn(surface, gauge: gauge))
            .opacity(inked ? 1 : 0)
            .frame(width: size.width, height: size.height)
            .background(.black)
            .clipShape(Self.shape(family))
    }

    /// A circle, or a rectangle with the corners Apple gives a rectangular complication's image.
    static func shape(_ family: WidgetFamilyName) -> AnyShape {
        family == .accessoryCircular ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: family == .accessoryRectangular ? 4 : 0))
    }

    /// How wide the system draws a circular gauge on this phone; nil where it could not be drawn.
    @MainActor static var gaugeWidth: CGFloat? {
        PreviewSheet.image(of: Gauge(value: 0.5) { Text(verbatim: "") }.gaugeStyle(.accessoryCircularCapacity), scale: 1).map { CGFloat($0.width) }
    }

    /// `surface` with what the watch's extension draws otherwise: Topo as the mark, the text
    /// styles at the watch's sizes, and a circular gauge, `gauge` points wide here, as wide as the
    /// face's circle.
    func worn(_ surface: Surface, gauge: CGFloat?) -> Surface {
        guard case .drawn(let node, var context, let tint, let tap) = surface else { return surface }
        context.topoAsMark = true
        context.textSizes = text
        if let gauge, let circle = face[.accessoryCircular] { context.gaugeWidths = (gauge, circle.width) }
        return .drawn(node: node, context: context, tint: tint, tap: tap)
    }
}
