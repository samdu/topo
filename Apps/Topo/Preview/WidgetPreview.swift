import SwiftUI
import WidgetKit

/// A widget document drawn as `TopoSurface` would draw it in each family the extension offers
/// (`SurfacePresentation.families`): the tree `SurfaceProvider.surface(document:…)` picks for the
/// family, through `SurfacePresentation`, inside the system's margins and on its container colour,
/// one `PreviewSheet.Tile` a family the document fills.
enum WidgetPreview {
    /// Each family's size in points, on the phone the references are drawn for
    /// (`WidgetSnapshotTests`), and what the caption calls it.
    static let families: [(family: WidgetFamilyName, size: CGSize, title: String)] = [
        (.systemSmall, CGSize(width: 170, height: 170), "Home Screen, small"),
        (.systemMedium, CGSize(width: 364, height: 170), "Home Screen, medium"),
        (.systemLarge, CGSize(width: 364, height: 382), "Home Screen, large"),
        (.accessoryCircular, CGSize(width: 76, height: 76), "Lock Screen, circular"),
        (.accessoryRectangular, CGSize(width: 172, height: 76), "Lock Screen, rectangular"),
        (.accessoryInline, CGSize(width: 257, height: 26), "Lock Screen, inline"),
    ]

    /// The margins the system puts round a home-screen widget's content, which it draws inside;
    /// a lock-screen family has none.
    static func margin(_ family: WidgetFamilyName) -> CGFloat { family.isAccessory ? 0 : 16 }

    /// The corners the system cuts a widget to, roughly.
    static let corner: CGFloat = 22

    /// What the home screen puts behind a widget's container colour, roughly: a translucent one
    /// (`Theme.surface`) is drawn over it.
    static func backing(_ family: WidgetFamilyName, _ appearance: PreviewSheet.Appearance) -> Color {
        guard !family.isAccessory else { return .clear }
        return appearance == .dark ? Color(white: 0.11) : .white
    }

    /// What every picture of `family` does not show as the surface will.
    static func approximate(_ family: WidgetFamilyName, node: WidgetNode) -> [String] {
        var what = family.isAccessory
            ? ["drawn in full colour; the lock screen tints it"]
            : ["the system's corners and margins"]
        var timed = false
        node.walk { each in
            if case .text(let text) = each, text.date != nil { timed = true }
            if case .progress(let progress) = each, progress.mark != nil { timed = true }
        }
        if timed { what.append("times and carets as at this moment") }
        return what
    }

    /// The picture's surface for `family`, as `TopoSurface` draws it.
    static func view(_ surface: Surface, family: WidgetFamilyName, size: CGSize, appearance: PreviewSheet.Appearance) -> some View {
        frame(SurfacePresentation(surface: surface), surface: surface, family: family, size: size, appearance: appearance)
    }

    /// `content` where the extension draws a widget's presentation: inside the system's margins,
    /// on the container's colour over the home screen's backing, cut to the widget's shape.
    static func frame(_ content: some View, surface: Surface, family: WidgetFamilyName, size: CGSize,
                      appearance: PreviewSheet.Appearance) -> some View {
        content
            .padding(margin(family))
            .frame(width: size.width, height: size.height)
            .background(SurfacePresentation.containerColor(surface))
            .background(backing(family, appearance))
            .clipShape(RoundedRectangle(cornerRadius: family.isAccessory ? 0 : corner, style: .continuous))
            .environment(\.colorScheme, appearance.scheme)
    }

    /// The tiles for `document` as slot `slot` at `now`, its images read by `images`, and the
    /// families it does not fill.
    static func tiles(_ document: WidgetDocument, slot: String, at now: Date, appearance: PreviewSheet.Appearance,
                      images: (String) -> Data?) -> (tiles: [PreviewSheet.Tile], unfilled: [WidgetFamilyName]) {
        let offered = Set(SurfacePresentation.families.map(WidgetFamilyName.init))
        var tiles: [PreviewSheet.Tile] = []
        var unfilled: [WidgetFamilyName] = []
        for (family, size, title) in families where offered.contains(family) {
            guard let surface = SurfaceProvider.surface(document: document, slot: slot, family: family, at: now, images: images),
                  case .drawn(let node, _, _, _) = surface else {
                unfilled.append(family)
                continue
            }
            let drawn = surface
            let own = document.families[family] != nil
            tiles.append(PreviewSheet.Tile(
                surface: family.rawValue, title: title, size: size, appearance: appearance,
                approximate: approximate(family, node: node),
                notes: [own ? "its own tree" : "the default's tree"],
                view: AnyView(view(drawn, family: family, size: size, appearance: appearance)),
                ground: AnyView(frame(Color.clear, surface: drawn, family: family, size: size, appearance: appearance))))
        }
        return (tiles, unfilled)
    }

    /// The names of the images the tiles of `document` draw at `date` that `images` has no
    /// picture for, in order: the trees the tiles draw (`tree(for:at:)`, as `tiles` draws them
    /// through `SurfaceProvider`), a family's own or the default's.
    static func missingImages(_ document: WidgetDocument, at date: Date, images: (String) -> Data?) -> [String] {
        var names: [String] = []
        for (family, _, _) in families {
            document.tree(for: family, at: date)?.walk { node in
                if case .image(let image) = node, !names.contains(image.name), images(image.name) == nil { names.append(image.name) }
            }
        }
        return names
    }
}
