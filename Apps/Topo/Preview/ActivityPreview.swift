import SwiftUI

/// A Live Activity drawn where `TopoActivityWidget` would draw it, from the state a start would
/// send: the lock screen, the Dynamic Island's three forms and the watch's Smart Stack, each region
/// through `ActivityPresentation`, one `PreviewSheet.Tile` a surface. The system's part round a
/// region (the card's material, the island's black shape) stands in for the real one, and each
/// caption says so.
@MainActor
enum ActivityPreview {
    /// The lock screen's card and the expanded island are this much narrower than the screen: 408
    /// points on a 430-point screen and 371 on a 393-point one (Human Interface Guidelines, *Live
    /// Activities*, iOS dimensions).
    static let inset: CGFloat = 22
    /// The widths of screen, held upright, that Apple's tables list, the pads' among them; any
    /// other's card is worked out from them, and said to be.
    static let listed: Set<CGFloat> = [430, 393, 1024, 834, 810, 768]
    /// The widest a card is drawn, Apple's figure for a pad, and for one 1024 points wide or more.
    static let widest: CGFloat = 425
    static let widestOnLargePad: CGFloat = 500
    /// How tall the system lets the lock screen's card and the expanded island be.
    static let heights: ClosedRange<CGFloat> = 84...160

    /// The island's height at rest and the camera between its two sides, roughly.
    static let islandHeight: CGFloat = 37
    static let camera: CGFloat = 125
    static let islandEnd: CGFloat = 6
    /// What the system keeps round the expanded island's bottom region, roughly: the camera's band
    /// above, and a margin at each side and below.
    static let expandedMargin: CGFloat = 16

    static let lockCorner: CGFloat = 24
    static let expandedCorner: CGFloat = 44
    static let cardCorner: CGFloat = 22

    /// The width of the lock screen's card on `screen`, either way up; on no screen read, the
    /// narrower of the two Apple lists.
    static func width(on screen: CGSize) -> CGFloat {
        let upright = min(screen.width, screen.height)
        return min((upright > 0 ? upright : 393) - inset, upright >= 1024 ? widestOnLargePad : widest)
    }

    /// The tiles for `state` as slot `slot` on `phone`, in the order the pictures are drawn, and
    /// what does not fit.
    static func tiles(_ state: ActivityState, slot: String, on phone: WidgetPreview.Phone,
                      appearance: PreviewSheet.Appearance) -> (tiles: [PreviewSheet.Tile], advice: [String]) {
        let layout = state.layout.map(ActivityLayout.read) ?? ActivityLayout()
        let tint = layout.tint?.color
        let width = width(on: phone.screen)
        let estimate = listed.contains(min(phone.screen.width, phone.screen.height))
            ? [] : ["its width, an estimate: Apple's table does not list this screen"]
        let material = tint == nil ? " and material" : ""
        var advice: [String] = []

        func region(_ region: ActivityRegion) -> ActivityPresentation { ActivityPresentation(region: region, slot: slot, state: state) }
        /// How tall `region` is at `width` points wide, offered `room` points of height. What it
        /// needs is measured with its height left to it as well, since words offered too little
        /// are shortened to fit and take no more than they are offered.
        func height(_ region: ActivityRegion, width: CGFloat, room: CGFloat) -> CGFloat {
            func measured(_ view: some View, _ height: CGFloat?) -> CGFloat {
                let renderer = ImageRenderer(content: view.frame(width: width).environment(\.dynamicTypeSize, phone.typeSize))
                renderer.proposedSize = ProposedViewSize(width: width, height: height)
                renderer.scale = 1
                return CGFloat(renderer.cgImage?.height ?? 0)
            }
            let view = ActivityPresentation(region: region, slot: slot, state: state)
            let takes = measured(view, room)
            let needs = max(takes, measured(view.fixedSize(horizontal: false, vertical: true), nil))
            if needs > room + 1 {
                advice.append("advice: layout: \(region.rawValue): it needs \(Int(needs)) pt of height and has \(Int(room)); what does not fit is cut off or shortened")
            }
            return takes
        }
        func tile(_ surface: String, _ title: String, _ size: CGSize, _ regions: [ActivityRegion], _ appearance: PreviewSheet.Appearance,
                  approximate: [String], measure: String? = nil, _ view: @escaping (_ inked: Bool) -> some View) -> PreviewSheet.Tile {
            PreviewSheet.Tile(surface: surface, title: title, size: size, appearance: appearance,
                              approximate: approximate + (moves(regions, layout, state) ? [WidgetPreview.asOfNow] : []),
                              notes: notes(regions, layout, state), measure: measure,
                              view: AnyView(view(true).environment(\.colorScheme, appearance.scheme)),
                              ground: AnyView(view(false).environment(\.colorScheme, appearance.scheme)))
        }

        let lock = CGSize(width: width, height: clamped(height(.lockScreen, width: width, room: heights.upperBound)))
        let band = islandHeight + expandedMargin
        let inner = width - 2 * expandedMargin
        let expanded = CGSize(width: width, height: clamped(height(.islandExpanded, width: inner, room: heights.upperBound - band) + band))
        let bound = ActivityRegionView.compactBound
        let pair = CGSize(width: (2 * bound.width + camera + 2 * islandEnd).rounded(.up), height: islandHeight)
        let minimal = CGSize(width: ActivityRegionView.minimalBound.width, height: islandHeight)

        let tiles = [
            tile("lockScreen", "Lock Screen", lock, [.lockScreen], appearance,
                 approximate: ["the system's corners" + material] + estimate) { inked in
                region(.lockScreen).opacity(inked ? 1 : 0)
                    .frame(width: lock.width, height: lock.height)
                    .background(tint ?? Color(white: appearance == .dark ? 0.15 : 0.97))
                    .clipShape(RoundedRectangle(cornerRadius: lockCorner, style: .continuous))
                    .environment(\.dynamicTypeSize, phone.typeSize)
            },
            tile("islandExpanded", "Dynamic Island, expanded", expanded, [.islandExpanded], .dark,
                 approximate: ["the island's shape and margins"] + estimate) { inked in
                region(.islandExpanded).opacity(inked ? 1 : 0)
                    .frame(width: inner, height: expanded.height - band, alignment: .top)
                    .clipped()
                    .padding(.top, islandHeight)
                    .frame(width: expanded.width, height: expanded.height, alignment: .top)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: expandedCorner, style: .continuous))
                    .environment(\.dynamicTypeSize, phone.typeSize)
            },
            tile("islandCompact", "Dynamic Island, compact", pair, [.islandCompactLeading, .islandCompactTrailing], .dark,
                 approximate: ["the island's shape and the camera's width"],
                 measure: "each side at most \(PreviewSheet.points(bound.width))×\(PreviewSheet.points(bound.height)) pt") { inked in
                HStack(spacing: 0) {
                    region(.islandCompactLeading).opacity(inked ? 1 : 0)
                    Color.clear.frame(width: camera)
                    region(.islandCompactTrailing).opacity(inked ? 1 : 0)
                }
                .padding(.horizontal, islandEnd)
                .frame(height: islandHeight)
                .background(.black, in: Capsule())
                .frame(width: pair.width, height: pair.height)
                .environment(\.dynamicTypeSize, phone.typeSize)
            },
            tile("islandMinimal", "Dynamic Island, minimal", minimal, [.islandMinimal], .dark,
                 approximate: ["the island's shape"]) { inked in
                region(.islandMinimal).opacity(inked ? 1 : 0)
                    .frame(minWidth: islandHeight, minHeight: islandHeight)
                    .background(.black, in: Capsule())
                    .frame(width: minimal.width, height: minimal.height)
                    .environment(\.dynamicTypeSize, phone.typeSize)
            },
            tile("watchSmall", "Watch, Smart Stack", WatchPreview.stacked(WatchPreview.sizes.map(\.card)), [.small], .dark,
                 approximate: ["the card's corners" + material, "its text size, which is the watch's own"],
                 measure: WatchPreview.measure(\.card)) { inked in
                WatchPreview.stack { watch in
                    region(.small).opacity(inked ? 1 : 0)
                        .frame(width: watch.card.width, height: watch.card.height)
                        .background(tint ?? Color(white: 0.15))
                        .clipShape(RoundedRectangle(cornerRadius: cardCorner, style: .continuous))
                }
            },
        ]
        return (tiles, advice)
    }

    private static func clamped(_ height: CGFloat) -> CGFloat { min(max(height, heights.lowerBound), heights.upperBound) }

    /// What a region is drawn from, for its caption (`ActivityRegionView.source`).
    static func source(_ region: ActivityRegion, _ layout: ActivityLayout, _ state: ActivityState) -> String {
        switch ActivityRegionView.source(region, layout: layout, card: state.card) {
        case .tree(region): "its own tree"
        case .tree: "the lock screen's tree"
        case .tracker: "the tracker"
        case .compactPair: "the island's compact pair"
        case .mark: "Topo's mark, having no tree"
        }
    }

    private static func notes(_ regions: [ActivityRegion], _ layout: ActivityLayout, _ state: ActivityState) -> [String] {
        let sources = regions.map { source($0, layout, state) }
        guard sources.count == 2, sources[0] != sources[1] else { return [sources[0]] }
        return ["leading: \(sources[0])", "trailing: \(sources[1])"]
    }

    /// Whether a region draws a time that moves on: the tracker's estimate, or a tree's own.
    private static func moves(_ regions: [ActivityRegion], _ layout: ActivityLayout, _ state: ActivityState) -> Bool {
        regions.contains { region in
            switch ActivityRegionView.source(region, layout: layout, card: state.card) {
            case .tree(let from): layout.regions[from].map { !WidgetPreview.moving($0).isEmpty } ?? false
            // The island's small forms draw the ring and the count, which stand still.
            case .tracker: ActivityRegionView.bound(region) == nil
            case .compactPair: [ActivityRegion.islandCompactLeading, .islandCompactTrailing]
                .contains { layout.regions[$0].map { !WidgetPreview.moving($0).isEmpty } ?? false }
            case .mark: false
            }
        }
    }
}
