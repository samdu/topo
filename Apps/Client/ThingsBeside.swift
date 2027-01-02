#if os(iOS)
import SwiftUI

extension EnvironmentValues {
    /// The half this is in is on screen.
    @Entry var thingIsShown = true
    /// Brings the Things forward, or nil while they are already beside the chat.
    @Entry var toThings: (@MainActor () -> Void)?
    /// Whether the chat's bar holds the way to the Things beside any notice (`ThingsPlan.leastBar`).
    @Entry var thingsFitBesideNotices = true
    /// Whether the screen has room for the Things and the chat at once (`ThingsPlan.fitsBoth`).
    @Entry var thingsFitBesideChat = false
    /// Whether the chat is on the screen, in front or beside the Things.
    @Entry var chatIsShown = true
    /// The chat's buttons are drawn by the Things' bar, which is the one beside the side strip.
    @Entry var chatBarIsInThings = false
}

/// Where the Things and the chat go on a screen. Both stay in the tree in every arrangement, so
/// opening, closing or turning the phone keeps the draft, the scroll and the page as they were.
enum ThingsPlan: Equatable {
    /// Both, side by side, the chat on the side `ThingsDesk.chatFirst` says.
    case beside
    /// Both, the Things above, so the composer is under the thumbs.
    case stacked
    case things
    case chat

    var showsBoth: Bool { self == .beside || self == .stacked }

    /// What the chat's share is kept under: one for each way the two are split.
    var key: String { self == .beside ? "beside" : "stacked" }

    /// The narrower side of the smallest screen both fit on: an open iPhone Duo's and every iPad's
    /// is over it, and every other iPhone's, turned either way, is under it.
    static let least: CGFloat = 600
    /// The narrowest two columns are given; an upright Duo is under it, and stacks them.
    static let leastBeside: CGFloat = 740
    /// The narrowest screen whose chat bar holds the button to the Things and still leaves a notice
    /// the room every one of the harness's fits two lines in (`ChatNoticesRenderTests`): 390 points
    /// and the 53 the button takes. A closed Duo is over it.
    static let leastBar: CGFloat = 443

    /// The least of the way the two are split that either is given: the narrowest window the
    /// composer is held to (`ComposerGeometryTests`), and the narrowest Mail's list goes on an
    /// open iPhone Duo.
    static let leastHalf: CGFloat = 320
    /// How near the crease a boundary let go there is put on it.
    static let snap: CGFloat = 16

    static func fitsBoth(_ screen: CGSize) -> Bool { min(screen.width, screen.height) >= least }

    static func plan(for screen: CGSize, inFront: Bool, putAway: Bool) -> ThingsPlan {
        guard fitsBoth(screen) else { return inFront ? .things : .chat }
        if putAway { return .chat }
        return screen.width > screen.height || screen.width >= leastBeside ? .beside : .stacked
    }

    /// The two frames in `bounds`. `fold` is the crease, in the same space. With no `share` the two
    /// meet at the crease when it runs the way they are split, and at the middle otherwise; a
    /// `share` is the chat's part of the way they are split, and neither is given less than
    /// `leastHalf` where there is that for each. Under a keyboard an upright Duo has not the room for both to have that: the chat
    /// keeps it while it is what is being written in (`writing`), and otherwise the two meet as with
    /// no `share`, which leaves a Thing with the keyboard the most of what is left.
    func frames(in bounds: CGRect, fold: CGRect? = nil, chatFirst: Bool = true, share: CGFloat? = nil, writing: Bool = false) -> (things: CGRect, chat: CGRect) {
        guard showsBoth else { return (bounds, bounds) }
        let (start, end) = extent(of: bounds)
        let first = self == .beside && chatFirst
        var (before, after) = crease(fold, in: bounds) ?? ((start + end) / 2, (start + end) / 2)
        if writing, self == .stacked, !hasRoom(in: bounds) {
            before = max(end - Self.leastHalf, start)
            after = before
        } else if let share, let chat = held(share, of: end - start) {
            before = first ? start + chat : end - chat
            after = before
        } else if end - start >= 2 * Self.leastHalf {
            // A crease nearer one end than the least is not where they meet.
            if before - start < Self.leastHalf { (before, after) = (start + Self.leastHalf, start + Self.leastHalf) }
            if end - after < Self.leastHalf { (before, after) = (end - Self.leastHalf, end - Self.leastHalf) }
        }
        let halves = self == .beside
            ? (CGRect(x: start, y: bounds.minY, width: before - start, height: bounds.height),
               CGRect(x: after, y: bounds.minY, width: end - after, height: bounds.height))
            : (CGRect(x: bounds.minX, y: start, width: bounds.width, height: before - start),
               CGRect(x: bounds.minX, y: after, width: bounds.width, height: end - after))
        return first ? (halves.1, halves.0) : halves
    }

    /// Whether there is any choice of where the two meet.
    func hasRoom(in bounds: CGRect) -> Bool {
        let (start, end) = extent(of: bounds)
        return showsBoth && end - start > 2 * Self.leastHalf
    }

    /// Where the two meet, on the axis they are split along.
    func boundary(in bounds: CGRect, fold: CGRect? = nil, chatFirst: Bool = true, share: CGFloat? = nil, writing: Bool = false) -> CGFloat {
        let (things, chat) = frames(in: bounds, fold: fold, chatFirst: chatFirst, share: share, writing: writing)
        return self == .beside ? (min(things.maxX, chat.maxX) + max(things.minX, chat.minX)) / 2 : (things.maxY + chat.minY) / 2
    }

    /// The chat's share with the boundary moved to `place`: nil, which is the crease or the middle,
    /// when it is let go near that.
    func share(at place: CGFloat, in bounds: CGRect, fold: CGRect? = nil, chatFirst: Bool = true) -> CGFloat? {
        let (start, end) = extent(of: bounds)
        guard showsBoth, end > start, abs(place - boundary(in: bounds, fold: fold)) > Self.snap else { return nil }
        let chat = self == .beside && chatFirst ? place - start : end - place
        return held(chat / (end - start), of: end - start).map { $0 / (end - start) }
    }

    /// The chat's share a step wider or narrower than `share`, for VoiceOver's adjustment.
    func share(_ share: CGFloat, steppedBy step: CGFloat, in bounds: CGRect) -> CGFloat? {
        let (start, end) = extent(of: bounds)
        return held(share + step, of: end - start).map { $0 / (end - start) }
    }

    /// What is between the line and where the two were last fitted to it, which is drawn over with
    /// nothing until they are again.
    func gap(from line: CGFloat, to fitted: CGFloat, in bounds: CGRect) -> CGRect {
        let (start, length) = (min(line, fitted), showsBoth ? abs(line - fitted) : 0)
        return self == .beside ? CGRect(x: start, y: bounds.minY, width: length, height: bounds.height)
            : CGRect(x: bounds.minX, y: start, width: bounds.width, height: length)
    }

    /// Whether the Things are between the chat and the strip at the screen's side.
    func chatIsApart(from strip: HorizontalEdge?, chatFirst: Bool) -> Bool {
        self == .beside && strip == (chatFirst ? .trailing : .leading)
    }

    private func extent(of bounds: CGRect) -> (CGFloat, CGFloat) {
        self == .beside ? (bounds.minX, bounds.maxX) : (bounds.minY, bounds.maxY)
    }

    private func crease(_ fold: CGRect?, in bounds: CGRect) -> (CGFloat, CGFloat)? {
        guard let fold else { return nil }
        if self == .beside {
            return fold.height > fold.width && fold.minX > bounds.minX && fold.maxX < bounds.maxX ? (fold.minX, fold.maxX) : nil
        }
        return fold.width > fold.height && fold.minY > bounds.minY && fold.maxY < bounds.maxY ? (fold.minY, fold.maxY) : nil
    }

    /// The chat's length for a share of `length`, or nil where there is no room to choose.
    private func held(_ share: CGFloat, of length: CGFloat) -> CGFloat? {
        guard length > 2 * Self.leastHalf else { return nil }
        return min(max(share * length, Self.leastHalf), length - Self.leastHalf)
    }
}

extension ThingsDesk {
    /// The chat's share where the two are split as `plan` has them, or nil for the crease or the
    /// middle. A device part folded has them meet at its crease, and open again as they were.
    func share(for plan: ThingsPlan, folded: Bool) -> CGFloat? {
        folded ? nil : shares[plan.key].map { CGFloat($0) }
    }

    /// The share the two are fitted to, which a finger on the line leaves behind.
    func fitted(for plan: ThingsPlan, folded: Bool) -> CGFloat? {
        folded ? nil : (drawn ?? shares)[plan.key].map { CGFloat($0) }
    }
}

/// The signed-in screen: the chat with the Things beside it, or one of the two with a button to
/// the other.
struct ThingsBeside<Chat: View>: View {
    var desk = ThingsDesk.shared
    var controls = ChatStrip.shared
    /// The side the strip is on where a test says it: the system's own word cannot be set.
    var strip: HorizontalEdge?
    @ViewBuilder var chat: Chat
    @Environment(Memory.self) private var memory

    var body: some View {
        if #available(iOS 27.1, *) {
            StripEdge { edge in GeometryReader { halves($0, strip: strip ?? edge) } }
        } else {
            GeometryReader { halves($0, strip: strip) }
        }
    }

    private func halves(_ proxy: GeometryProxy, strip: HorizontalEdge?) -> some View {
        // The keyboard is one of the insets, so the screen is the same size with it up.
        let insets = proxy.safeAreaInsets
        let screen = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                            height: proxy.size.height + insets.top + insets.bottom)
        let plan = ThingsPlan.plan(for: screen, inFront: desk.inFront, putAway: desk.putAway)
        let both = ThingsPlan.fitsBoth(screen)
        let apart = plan.chatIsApart(from: strip, chatFirst: desk.chatFirst)
        let (fold, folded) = Self.fold(proxy)
        return ThingsSplit(plan: plan, fold: fold, folded: folded, bounds: CGRect(origin: .zero, size: proxy.size),
                           isWide: screen.width > screen.height, desk: desk) {
            things(both: both, chat: apart ? controls.controls : nil).modifier(ThingsShown(shown: plan != .chat))
        } chat: {
            chat.environment(\.toThings, toThings(plan))
                .environment(\.thingsFitBesideNotices, screen.width >= ThingsPlan.leastBar)
                .environment(\.thingsFitBesideChat, both)
                .environment(\.chatIsShown, plan != .things)
                .environment(\.chatBarIsInThings, apart)
                .modifier(ThingsShown(shown: plan != .things))
        }
    }

    private func things(both: Bool, chat: ChatControls?) -> some View {
        let memory = memory, desk = desk
        return ThingsView(things: memory.things, desk: desk,
                   keep: { memory.keep($0, over: $1, for: $2, answer: $3) },
                   toChat: { desk.toChat(both: both) }, chat: chat)
            .environment(\.thingRecords, ThingRecords(agents: { await memory.agents(of: $0) },
                                                      transcript: { await memory.transcript(of: $0) },
                                                      file: { await memory.file($0, of: $1) },
                                                      place: { await memory.place($0, pinned: $1, archived: $2) },
                                                      delete: { await memory.deleteThing($0) },
                                                      hidesElsewhere: memory.home.scope == nil))
            .environment(memory.work)
    }

    private func toThings(_ plan: ThingsPlan) -> (@MainActor () -> Void)? {
        guard plan == .chat else { return nil }
        let desk = desk
        return { desk.bringForward() }
    }

    /// The crease, and whether the device is part folded along it.
    private static func fold(_ proxy: GeometryProxy) -> (CGRect?, folded: Bool) {
        guard #available(iOS 27.1, *), let crease = proxy.reservedRegions(kind: .division, options: .includeInactive).first else { return (nil, false) }
        return (crease.frame, crease.isActive)
    }
}

/// Hands on the side the system has its strip on, or nil where it has none.
@available(iOS 27.1, *)
private struct StripEdge<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var edge
    @ViewBuilder var content: (HorizontalEdge?) -> Content

    var body: some View { content(edge) }
}

/// The two halves and the line between them. It alone reads where the line is, so a step of a drag
/// moves the line and runs nothing of the halves: they are made by the view above, and are the same
/// values from one step to the next.
struct ThingsSplit<Things: View, Chat: View>: View {
    var plan: ThingsPlan
    var fold: CGRect?
    var folded: Bool
    var bounds: CGRect
    var isWide: Bool
    var desk: ThingsDesk
    private var things: Things
    private var chat: Chat

    init(plan: ThingsPlan, fold: CGRect?, folded: Bool, bounds: CGRect, isWide: Bool, desk: ThingsDesk,
         @ViewBuilder things: () -> Things, @ViewBuilder chat: () -> Chat) {
        (self.plan, self.fold, self.folded, self.bounds, self.isWide, self.desk) = (plan, fold, folded, bounds, isWide, desk)
        (self.things, self.chat) = (things(), chat())
    }

    var body: some View {
        ThingsHalves(plan: plan, fold: fold, chatFirst: desk.chatFirst, share: desk.share(for: plan, folded: folded),
                     fitted: desk.fitted(for: plan, folded: folded), writing: desk.chatIsWritten) {
            things
            chat
            Rectangle()
                .fill(.background)
                .ignoresSafeArea(.container, edges: plan == .beside ? .vertical : .horizontal)
                // It takes the touches where it is, so another finger opens nothing it covers.
                .contentShape(Rectangle())
                .accessibilityHidden(true)
            if plan.showsBoth {
                ThingsDivider(plan: plan, bounds: bounds, fold: fold, folded: folded, desk: desk)
                    // Turned under a finger, it is another line and the drag is over: an iPad has them
                    // side by side both ways up.
                    .id("\(plan.key) \(isWide)")
            }
        }
        .coordinateSpace(.named(ThingsDivider.space))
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
    var chatFirst: Bool
    var share: CGFloat?
    var fitted: CGFloat?
    var writing: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let fold = fold?.offsetBy(dx: bounds.minX, dy: bounds.minY)
        let frames = plan.frames(in: bounds, fold: fold, chatFirst: chatFirst, share: fitted, writing: writing)
        for (view, frame) in zip(subviews, [frames.things, frames.chat]) {
            view.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
        }
        let meet = plan.boundary(in: bounds, fold: fold, chatFirst: chatFirst, share: share, writing: writing)
        let gap = plan.gap(from: meet, to: plan.boundary(in: bounds, fold: fold, chatFirst: chatFirst, share: fitted, writing: writing), in: bounds)
        subviews[2].place(at: gap.origin, proposal: ProposedViewSize(gap.size))
        guard subviews.count > 3 else { return }
        subviews[3].place(at: plan == .beside ? CGPoint(x: meet, y: bounds.midY) : CGPoint(x: bounds.midX, y: meet),
                          anchor: .center, proposal: .unspecified)
    }
}

/// The line where the Things and the chat meet, with a handle at its middle: dragged anywhere along
/// it, it gives one the room of the other; tapped twice, it goes back to the crease or the middle.
private struct ThingsDivider: View {
    static let space = "things-halves"

    var plan: ThingsPlan
    var bounds: CGRect
    var fold: CGRect?
    var folded: Bool
    var desk: ThingsDesk
    @Environment(\.look) private var look
    @Environment(\.pixelLength) private var hairline
    /// Where the boundary was when the finger came down.
    @GestureState private var from: CGFloat?

    var body: some View {
        let across = plan == .beside
        let movable = !folded && plan.hasRoom(in: bounds)
        let (touch, length, thickness) = (look.things.dividerTouch, look.things.dividerLength, look.things.dividerThickness)
        ZStack {
            Rectangle()
                .fill(look.things.dividerLine)
                .frame(width: across ? hairline : nil, height: across ? nil : hairline)
                .ignoresSafeArea(.container)
            Capsule()
                .fill(look.things.dividerInk)
                .opacity(movable ? 1 : 0)
                .frame(width: across ? thickness : length, height: across ? length : thickness)
        }
            .frame(width: across ? touch : bounds.width, height: across ? bounds.height : touch)
            .contentShape(DividerReach(across: across, handle: max(length, touch)))
            .gesture(drag)
            // A drag the system calls off ends with no word but this, and one over between two updates
            // of this view with none but `onEnded`.
            .onChange(of: from == nil) { _, isOver in if isOver { desk.endDrag() } }
            .onDisappear { desk.endDrag() }
            .onTapGesture(count: 2) { desk.shares[plan.key] = nil }
            .allowsHitTesting(movable)
            .accessibilityElement()
            .accessibilityHidden(!movable)
            .accessibilityIdentifier("things-divider")
            .accessibilityLabel("Divider between the chat and the Things")
            .accessibilityValue("Chat \(Int((chat * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(0.1)
                case .decrement: step(-0.1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Reset") { desk.shares[plan.key] = nil }
    }

    private var share: CGFloat? { desk.share(for: plan, folded: folded) }

    private var meet: CGFloat { plan.boundary(in: bounds, fold: fold, chatFirst: desk.chatFirst, share: share) }

    /// The part of the split the chat has now.
    private var chat: CGFloat {
        let frame = plan.frames(in: bounds, fold: fold, chatFirst: desk.chatFirst, share: share).chat
        return plan == .beside ? frame.width / max(bounds.width, 1) : frame.height / max(bounds.height, 1)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .updating($from) { _, from, _ in from = from ?? meet }
            .onChanged { value in
                // A drag under way as the device folds, or as a keyboard takes the room, sets nothing.
                guard !folded, plan.hasRoom(in: bounds) else { return }
                let moved = plan == .beside ? value.translation.width : value.translation.height
                desk.drag(plan.key, to: plan.share(at: (from ?? meet) + moved, in: bounds, fold: fold, chatFirst: desk.chatFirst).map { Double($0) })
            }
            .onEnded { _ in desk.endDrag() }
    }

    private func step(_ by: CGFloat) {
        desk.shares[plan.key] = plan.share(chat, steppedBy: by, in: bounds).map { Double($0) }
    }
}

/// Where the divider answers a finger: the whole of its breadth about the handle, and two thirds of
/// it along the rest of the line, less on the chat's side where the chat's bar begins at the line.
private struct DividerReach: Shape {
    var across: Bool
    var handle: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(across ? rect.insetBy(dx: rect.width / 6, dy: 0)
                               : CGRect(x: rect.minX, y: rect.minY + rect.height / 6, width: rect.width, height: rect.height * 11 / 24))
        path.addRect(across ? rect.insetBy(dx: 0, dy: max(rect.height / 2 - handle, 0)) : rect.insetBy(dx: max(rect.width / 2 - handle, 0), dy: 0))
        return path
    }
}
#endif
