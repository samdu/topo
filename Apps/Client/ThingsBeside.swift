#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// The half this is in is on screen.
    @Entry var thingIsShown = true
    /// Brings the Things forward, or nil while they are already beside the chat.
    @Entry var toThings: (@MainActor () -> Void)?
    /// Whether the chat's bar holds the way to the Things beside any notice (`ThingsPlan.leastBar`).
    @Entry var thingsFitBesideNotices = true
}

/// Where the Things and the chat go on a screen. Both stay in the tree in every arrangement, so
/// opening, closing or turning the phone keeps the draft, the scroll and the page as they were.
enum ThingsPlan: Equatable {
    /// Both, side by side, the Things leading.
    case beside
    /// Both, the Things above.
    case stacked
    case things
    case chat

    var showsBoth: Bool { self == .beside || self == .stacked }

    /// The narrower side of the smallest screen both fit on: an open iPhone Duo's and every iPad's
    /// is over it, and every other iPhone's, turned either way, is under it.
    static let least: CGFloat = 600
    /// The narrowest two columns are given; an upright Duo is under it, and stacks them.
    static let leastBeside: CGFloat = 740
    /// The narrowest screen whose chat bar holds the button to the Things and still leaves a notice
    /// the room every one of the harness's fits two lines in (`ChatNoticesRenderTests`): 390 points
    /// and the 53 the button takes. A closed Duo is over it.
    static let leastBar: CGFloat = 443

    static func fitsBoth(_ screen: CGSize) -> Bool { min(screen.width, screen.height) >= least }

    static func plan(for screen: CGSize, inFront: Bool, putAway: Bool) -> ThingsPlan {
        guard fitsBoth(screen) else { return inFront ? .things : .chat }
        if putAway { return .chat }
        return screen.width > screen.height || screen.width >= leastBeside ? .beside : .stacked
    }

    /// The two frames in `bounds`. `fold` is the crease, in the same space: the two meet at it when
    /// it runs the way they are split, and at the middle otherwise.
    func frames(in bounds: CGRect, fold: CGRect? = nil) -> (things: CGRect, chat: CGRect) {
        switch self {
        case .things, .chat: return (bounds, bounds)
        case .beside:
            var (end, start) = (bounds.midX, bounds.midX)
            if let fold, fold.height > fold.width, fold.minX > bounds.minX, fold.maxX < bounds.maxX { (end, start) = (fold.minX, fold.maxX) }
            return (CGRect(x: bounds.minX, y: bounds.minY, width: end - bounds.minX, height: bounds.height),
                    CGRect(x: start, y: bounds.minY, width: bounds.maxX - start, height: bounds.height))
        case .stacked:
            var (end, start) = (bounds.midY, bounds.midY)
            if let fold, fold.width > fold.height, fold.minY > bounds.minY, fold.maxY < bounds.maxY { (end, start) = (fold.minY, fold.maxY) }
            return (CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: end - bounds.minY),
                    CGRect(x: bounds.minX, y: start, width: bounds.width, height: bounds.maxY - start))
        }
    }
}

/// The signed-in screen: the chat with the Things beside it, or one of the two with a button to
/// the other.
struct ThingsBeside<Chat: View>: View {
    @ViewBuilder var chat: Chat
    @Environment(Memory.self) private var memory
    private let desk = ThingsDesk.shared

    var body: some View {
        GeometryReader { proxy in
            halves(proxy)
        }
    }

    private func halves(_ proxy: GeometryProxy) -> some View {
        // The keyboard is one of the insets, so the screen is the same size with it up.
        let insets = proxy.safeAreaInsets
        let screen = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                            height: proxy.size.height + insets.top + insets.bottom)
        let plan = ThingsPlan.plan(for: screen, inFront: desk.inFront, putAway: desk.putAway)
        let both = ThingsPlan.fitsBoth(screen)
        return ThingsHalves(plan: plan, fold: Self.fold(proxy)) {
            things(both: both).modifier(ThingsShown(shown: plan != .chat))
            chat.environment(\.toThings, toThings(plan))
                .environment(\.thingsFitBesideNotices, screen.width >= ThingsPlan.leastBar)
                .modifier(ThingsShown(shown: plan != .things))
        }
    }

    private func things(both: Bool) -> some View {
        let memory = memory, desk = desk
        return ThingsView(things: memory.things, desk: desk,
                   keep: { memory.keep($0, over: $1, for: $2, answer: $3) },
                   toChat: { desk.toChat(both: both) })
            .environment(\.thingRecords, ThingRecords(agents: { await memory.agents(of: $0) },
                                                      transcript: { await memory.transcript(of: $0) },
                                                      file: { await memory.file($0, of: $1) },
                                                      place: { await memory.place($0, pinned: $1, archived: $2) },
                                                      delete: { await memory.deleteThing($0) }))
    }

    private func toThings(_ plan: ThingsPlan) -> (@MainActor () -> Void)? {
        guard plan == .chat else { return nil }
        let desk = desk
        return { desk.bringForward() }
    }

    private static func fold(_ proxy: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return proxy.reservedRegions(kind: .division, options: .includeInactive).first?.frame
    }
}

private struct ThingsShown: ViewModifier {
    var shown: Bool

    func body(content: Content) -> some View {
        content.environment(\.thingIsShown, shown).opacity(shown ? 1 : 0).allowsHitTesting(shown).accessibilityHidden(!shown)
    }
}

private struct ThingsHalves: Layout {
    var plan: ThingsPlan
    var fold: CGRect?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = plan.frames(in: bounds, fold: fold?.offsetBy(dx: bounds.minX, dy: bounds.minY))
        for (view, frame) in zip(subviews, [frames.things, frames.chat]) {
            view.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
    }
}
#endif
