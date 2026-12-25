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

    /// Each family's size on `phone`: the one WidgetKit draws it at, the smallest where there is more
    /// than one, so what fits the tile fits them all; the table's for a family no widget is placed in.
    static func families(on phone: Phone) -> [(family: WidgetFamilyName, size: CGSize, title: String)] {
        families(on: phone.screen).map { ($0.family, phone.own[$0.family]?.first ?? $0.size, $0.title) }
    }

    /// What a caption says of `family`'s size where this phone has drawn it: that it is the phone's
    /// own, and the others it draws the family at.
    static func ownSize(_ family: WidgetFamilyName, on phone: Phone) -> [String] {
        guard let own = phone.own[family] else { return [] }
        let others = own.dropFirst().map { "\(PreviewSheet.points($0.width))×\(PreviewSheet.points($0.height))" }
        return ["the size this phone draws it at" + (others.isEmpty ? "" : ", the smallest; also \(others.joined(separator: ", ")) pt")]
    }

    /// What a widget is laid out by on this phone: its screen, in points, whose row of the table
    /// gives each family's size, and the text size the person set, which a widget's words follow.
    struct Phone: Equatable, Sendable {
        var screen: CGSize
        var typeSize: DynamicTypeSize
        /// The sizes WidgetKit draws each family at here, the smallest first, as the extension kept
        /// them (`SurfaceStore.drawnSizes`): a family it has drawn is laid out at its own.
        var own: [WidgetFamilyName: [CGSize]] = [:]

        /// This phone with the sizes its widgets are drawn at.
        func drawing(_ own: [WidgetFamilyName: [CGSize]]) -> Phone {
            var phone = self
            phone.own = own
            return phone
        }

        /// The phone the references are drawn for, at the system's default text size.
        static let reference = Phone(screen: WidgetPreview.reference, typeSize: .large)

        /// This phone: the screen its window scene is on, or with no scene (a call that woke the
        /// app in the background) the screen last read, and the text size it is set to.
        @MainActor static var current: Phone {
            let read = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.bounds.size
            return Phone(screen: remembered(read), typeSize: DynamicTypeSize(UIApplication.shared.preferredContentSizeCategory) ?? .large)
        }

        /// `read` kept in `defaults` for a later call with no screen to read; with none read
        /// before either, no screen, which `families(on:)` takes as the table's smallest row, so a
        /// widget is never laid out larger than it may be.
        static func remembered(_ read: CGSize?, in defaults: UserDefaults = .standard) -> CGSize {
            if let read {
                defaults.set([Double(read.width), Double(read.height)], forKey: screenKey)
                return read
            }
            guard let kept = defaults.array(forKey: screenKey) as? [Double], kept.count == 2 else { return .zero }
            return CGSize(width: kept[0], height: kept[1])
        }

        static let screenKey = "widget.preview.screen"
    }

    /// Whether Apple's table lists `screen`, either way up: a screen it does not list is laid out
    /// at a smaller screen's row, which the caption says.
    static func listed(_ screen: CGSize) -> Bool {
        sizes.contains { $0.screen == CGSize(width: min(screen.width, screen.height), height: max(screen.width, screen.height)) }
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
        what += moving(node)
        return what
    }

    static let asOfNow = "times and carets as at this moment"

    /// What a caption says of a tree that draws a time or a caret, which moves on.
    static func moving(_ node: WidgetNode) -> [String] {
        var timed = false
        node.walk { each in
            if case .text(let text) = each, text.date != nil || text.clock != nil { timed = true }
            if case .progress(let progress) = each, progress.mark != nil { timed = true }
        }
        return timed ? [asOfNow] : []
    }

    /// The picture's surface for `family`, as `TopoSurface` draws it.
    static func view(_ surface: Surface, family: WidgetFamilyName, size: CGSize, appearance: PreviewSheet.Appearance,
                     typeSize: DynamicTypeSize) -> some View {
        frame(SurfacePresentation(surface: surface), surface: surface, family: family, size: size, appearance: appearance,
              typeSize: typeSize)
    }

    /// `content` where the extension draws a widget's presentation: inside the system's margins,
    /// on the container's colour over the home screen's backing, cut to the widget's shape, its
    /// words at the text size `typeSize`, as the phone's widgets draw them.
    static func frame(_ content: some View, surface: Surface, family: WidgetFamilyName, size: CGSize,
                      appearance: PreviewSheet.Appearance, typeSize: DynamicTypeSize) -> some View {
        content
            .padding(margin(family))
            .frame(width: size.width, height: size.height)
            .background(SurfacePresentation.containerColor(surface))
            .background(backing(family, appearance))
            .clipShape(RoundedRectangle(cornerRadius: family.isAccessory ? 0 : corner, style: .continuous))
            .environment(\.colorScheme, appearance.scheme)
            .environment(\.dynamicTypeSize, typeSize)
    }

    /// The tiles for `document` as slot `slot` at `now` on `phone`, at its sizes and its text
    /// size, its images read by `images`, and the families it does not fill.
    static func tiles(_ document: WidgetDocument, slot: String, at now: Date, on phone: Phone, appearance: PreviewSheet.Appearance,
                      images: (String) -> Data?) -> (tiles: [PreviewSheet.Tile], unfilled: [WidgetFamilyName]) {
        let offered = Set(SurfacePresentation.families.map(WidgetFamilyName.init))
        var tiles: [PreviewSheet.Tile] = []
        var unfilled: [WidgetFamilyName] = []
        let row = families(on: phone)
        for (family, size, title) in row where offered.contains(family) {
            guard let surface = SurfaceProvider.surface(document: document, slot: slot, family: family, at: now, images: images),
                  case .drawn(let node, _, _, _) = surface else {
                unfilled.append(family)
                continue
            }
            let drawn = surface
            let own = document.families[family] != nil
            tiles.append(PreviewSheet.Tile(
                surface: family.rawValue, title: title, size: size, appearance: appearance,
                approximate: approximate(family, node: node)
                    + (phone.own[family] != nil || listed(phone.screen) ? [] : [unlisted(families(on: phone.screen))]),
                notes: [own ? "its own tree" : "the default's tree"] + ownSize(family, on: phone),
                view: AnyView(view(drawn, family: family, size: size, appearance: appearance, typeSize: phone.typeSize)),
                ground: AnyView(frame(Color.clear, surface: drawn, family: family, size: size, appearance: appearance,
                                      typeSize: phone.typeSize))))
        }
        return (tiles, unfilled)
    }

    /// What a caption says of a phone Apple's table does not list: whose sizes it is drawn at.
    static func unlisted(_ row: [(family: WidgetFamilyName, size: CGSize, title: String)]) -> String {
        let screen = sizes.first { $0.sizes == row.map(\.size) }?.screen ?? .zero
        return "its size, an estimate until a Topo widget of this size is placed: a \(Int(screen.width))×\(Int(screen.height)) pt screen's sizes, since Apple's table does not list this phone"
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
