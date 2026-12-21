import SwiftUI
import WidgetKit

/// A widget document drawn as `TopoSurface` would draw it in each family the extension offers
/// (`SurfacePresentation.families`): the tree `SurfaceProvider.surface(document:…)` picks for the
/// family, through `SurfacePresentation`, inside the system's margins and on its container colour,
/// one `PreviewSheet.Tile` a family the document fills.
enum WidgetPreview {
    /// Each family's size in points, on the phone the references are drawn for
    /// (`WidgetSnapshotTests`, a 430-point screen), and what the caption calls it.
    static let referenceFamilies = families(on: reference)

    /// The screen the references are drawn for.
    static let reference = CGSize(width: 430, height: 932)

    /// What the caption calls each family, in the order the pictures are drawn.
    static let titles: [(family: WidgetFamilyName, title: String)] = [
        (.systemSmall, "Home Screen, small"), (.systemMedium, "Home Screen, medium"), (.systemLarge, "Home Screen, large"),
        (.accessoryCircular, "Lock Screen, circular"), (.accessoryRectangular, "Lock Screen, rectangular"),
        (.accessoryInline, "Lock Screen, inline"),
    ]

    /// The widget sizes of each iPhone screen, in points, portrait: Apple's table (Human Interface
    /// Guidelines, *Widgets*, *Specifications*), in the families' order, less its 320-point
    /// screen, which has no lock-screen widgets.
    static let sizes: [(screen: CGSize, sizes: [CGSize])] = [
        row(430, 932, [(170, 170), (364, 170), (364, 382), (76, 76), (172, 76), (257, 26)]),
        row(428, 926, [(170, 170), (364, 170), (364, 382), (76, 76), (172, 76), (257, 26)]),
        row(414, 896, [(169, 169), (360, 169), (360, 379), (76, 76), (160, 72), (248, 26)]),
        row(414, 736, [(159, 159), (348, 157), (348, 357), (76, 76), (170, 76), (248, 26)]),
        row(393, 852, [(158, 158), (338, 158), (338, 354), (72, 72), (160, 72), (234, 26)]),
        row(390, 844, [(158, 158), (338, 158), (338, 354), (72, 72), (160, 72), (234, 26)]),
        row(375, 812, [(155, 155), (329, 155), (329, 345), (72, 72), (157, 72), (225, 26)]),
        row(375, 667, [(148, 148), (321, 148), (321, 324), (68, 68), (153, 68), (225, 26)]),
        row(360, 780, [(155, 155), (329, 155), (329, 345), (72, 72), (157, 72), (225, 26)]),
    ]

    private static func row(_ width: CGFloat, _ height: CGFloat, _ sizes: [(CGFloat, CGFloat)]) -> (screen: CGSize, sizes: [CGSize]) {
        (CGSize(width: width, height: height), sizes.map { CGSize(width: $0.0, height: $0.1) })
    }

    /// Each family's size on a phone whose screen is `screen` points, either way up, and what the
    /// caption calls it: the table's row for that screen, or for one it does not list, the row of
    /// the widest screen listed no wider and no taller than it, and the smallest row past them
    /// all, so a tile is never drawn larger than the table has it on a smaller screen.
    static func families(on screen: CGSize) -> [(family: WidgetFamilyName, size: CGSize, title: String)] {
        let upright = CGSize(width: min(screen.width, screen.height), height: max(screen.width, screen.height))
        let row = sizes.first { $0.screen == upright }
            ?? sizes.filter { $0.screen.width <= upright.width && $0.screen.height <= upright.height }
                .max { ($0.screen.width, $0.screen.height) < ($1.screen.width, $1.screen.height) }
            ?? sizes.min { $0.sizes[0].width < $1.sizes[0].width }!
        return zip(titles, row.sizes).map { ($0.family, $1, $0.title) }
    }

    /// This phone's screen, in points; none where there is no window scene, which
    /// `families(on:)` takes as the table's smallest row, so a widget is never laid out larger
    /// than it may be.
    @MainActor static var screen: CGSize {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size ?? .zero
    }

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

    /// The tiles for `document` as slot `slot` at `now` on a phone whose screen is `screen`
    /// points, at that phone's sizes, its images read by `images`, and the families it does not
    /// fill.
    static func tiles(_ document: WidgetDocument, slot: String, at now: Date, screen: CGSize, appearance: PreviewSheet.Appearance,
                      images: (String) -> Data?) -> (tiles: [PreviewSheet.Tile], unfilled: [WidgetFamilyName]) {
        let offered = Set(SurfacePresentation.families.map(WidgetFamilyName.init))
        var tiles: [PreviewSheet.Tile] = []
        var unfilled: [WidgetFamilyName] = []
        for (family, size, title) in families(on: screen) where offered.contains(family) {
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
        for (family, _) in titles {
            document.tree(for: family, at: date)?.walk { node in
                if case .image(let image) = node, !names.contains(image.name), images(image.name) == nil { names.append(image.name) }
            }
        }
        return names
    }
}
