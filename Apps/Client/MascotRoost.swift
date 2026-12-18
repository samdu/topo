import SwiftUI
#if os(iOS)
import TopoMascot
#endif

/// Where the things are that Topo stands clear of, reported by the views that draw them: the
/// transcript's frame, which is where he may stand, every turn, the row being written and the
/// lines under the transcript, which he may not cover, and the composer's pane and well and the way
/// back to the newest turn over the pane, which he is never drawn over.
///
/// Each is an anchor, resolved where he is drawn (`mascotRoams`), so the frames are the ones
/// drawn and not ones worked out: a turn scrolled half out of sight is where it is drawn.
struct MascotScene: PreferenceKey {
    struct Value {
        var visible: Anchor<CGRect>?
        var pane: Anchor<CGRect>?
        var well: Anchor<CGRect>?
        /// The way back to the newest turn, while it is drawn.
        var jump: Anchor<CGRect>?
        /// Each view's frames: one for most, a line each for words with nothing drawn round them.
        var obstacles: [Anchor<[CGRect]>] = []
        /// The code block the voice has reached, which he goes to stand beside, and the cue's
        /// serial (`CodeBlockCue.serial`); nil while no block is reached.
        var beside: (frame: Anchor<CGRect>, serial: Int)?
    }

    static let defaultValue = Value()

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.visible = value.visible ?? next.visible
        value.pane = value.pane ?? next.pane
        value.well = value.well ?? next.well
        value.jump = value.jump ?? next.jump
        value.beside = value.beside ?? next.beside
        value.obstacles += next.obstacles
    }
}

extension View {
    /// Something Topo may not be drawn over: a turn, the row being written, a line under the
    /// transcript. Every platform's transcript reports its turns; only the phone reads them.
    func mascotObstacle(_ reported: Bool = true) -> some View {
        transformAnchorPreference(key: MascotScene.self, value: Anchor<[CGRect]>.Source([.bounds])) {
            if reported { $0.obstacles.append($1) }
        }
    }

    /// Words Topo may not be drawn over, reported a line at a time where the lines can be read, so
    /// the room after a short line — the last of a long reply, the end of a paragraph — is room.
    /// Where they cannot, the words' frame, which is as wide as the widest line.
    func mascotLines(_ reported: Bool = true) -> some View {
        modifier(MascotLines(reported: reported))
    }

    /// The frame Topo may stand in: the transcript's.
    func mascotVisible() -> some View {
        transformAnchorPreference(key: MascotScene.self, value: .bounds) { $0.visible = $1 }
    }

    /// The composer's pane, which he is never drawn over.
    func mascotPane() -> some View {
        transformAnchorPreference(key: MascotScene.self, value: .bounds) { $0.pane = $1 }
    }

    /// The composer's well, which he is never drawn over.
    func mascotWell() -> some View {
        transformAnchorPreference(key: MascotScene.self, value: .bounds) { $0.well = $1 }
    }

    /// The way back to the newest turn over the pane, while it is drawn, which he is never drawn
    /// over.
    func mascotJump() -> some View {
        transformAnchorPreference(key: MascotScene.self, value: .bounds) { $0.jump = $1 }
    }

    /// The code block the voice has reached, under the cue's `serial`: the frame he goes to stand
    /// on the other side of the transcript from. Nil reports nothing.
    func mascotBeside(_ serial: Int?) -> some View {
        transformAnchorPreference(key: MascotScene.self, value: .bounds) { value, frame in
            if let serial { value.beside = (frame, serial) }
        }
    }
}

/// Reports a text's lines as it lays them out. `Text.Layout` is read by a `TextRenderer`, which
/// is handed it at drawing time and nowhere else (iOS 18); the lines it read are kept here and
/// reported as rects in the text's own space, and until they have been read, or on a watch before
/// watchOS 11 or a TV before tvOS 18, the text's whole frame is.
private struct MascotLines: ViewModifier {
    let reported: Bool
    @State private var lines: [CGRect] = []

    func body(content: Content) -> some View {
        Group {
            if #available(iOS 18, watchOS 11, tvOS 18, macOS 15, *) {
                content.textRenderer(LineReader { read in if read != lines { lines = read } })
            } else {
                content
            }
        }
        .transformAnchorPreference(key: MascotScene.self,
                                   value: Anchor<[CGRect]>.Source(lines.isEmpty ? [.bounds] : lines.map { .rect($0) })) {
            if reported { $0.obstacles.append($1) }
        }
    }
}

/// Draws a text as it would be drawn anyway, and hands its lines' typographic bounds to `read`
/// on the main actor. A line with no width (an empty one between paragraphs) is nothing to
/// stand clear of and is left out.
@available(iOS 18, watchOS 11, tvOS 18, macOS 15, *)
private struct LineReader: TextRenderer {
    let read: @MainActor ([CGRect]) -> Void

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var rects: [CGRect] = []
        for line in layout {
            context.draw(line)
            let rect = line.typographicBounds.rect
            if rect.width > 0, rect.height > 0 { rects.append(rect) }
        }
        let read = read
        DispatchQueue.main.async { read(rects) }
    }
}

#if os(iOS)
/// The part of the engine's 184×160 picture he takes up at rest, in art pixels: the union of what he
/// draws sitting on the shelf at home — breathing, blinking, looking about, his arms drifting — on
/// every head and load band and in both facings, with two pixels round it. Facing right the engine
/// mirrors the picture about his body's axis (x = `Topo.bodyX`), so the union of the two is
/// symmetric about that axis: the box, and the reach below, are the same in either facing and his
/// body stands at the same point of the screen whichever way he faces
/// (`MascotGeometryTests.testHeRestsInsideTheBox` runs the idle state and holds that nothing is drawn
/// outside it). The box is what a gap has to hold, what the roost and the hurry judge and what
/// "covered" means. The canvas draws the whole picture round it, so an excursion, a working pose or
/// the sign reaches past the box and over whatever is there, and that reach is nothing the roam
/// answers: they are brief, and he comes back to the box. What it answers of that reach is the
/// screen's edge, the composer's pane and well and the keyboard: `reach` keeps the whole of it
/// inside the transcript's frame and off all three.
enum MascotSprite {
    static let box = CGRect(x: 33, y: 67, width: 94, height: 89)

    /// The part of the picture he can be drawn in at all, in art pixels: the union of every pose
    /// the app can ask the engine for — the idle cycle with its corner and yoga, the walk, and
    /// thinking, searching, building, writing and calendar, on every head and load band, and the
    /// ways between them — in both facings, with two pixels round it
    /// (`MascotGeometryTests.testEveryPoseTheAppAsksForIsDrawnInsideTheReach`). Facing right what a
    /// pose reaches on his right is reached on his left, so each side is the longer of the two.
    /// A sign is not in it: `signReach` is. The swim is: its three poses, their arms aimed every way
    /// a swim can go, turned about `pivot` by every lean the way there passes through, to
    /// `MascotLean.most` (`MascotGeometryTests.testEverySwimFrameIsDrawnInsideTheReach`).
    static let reach = CGRect(x: 15, y: 47, width: 130, height: 117)

    /// The point his picture is turned about as his head leads a swim (`MascotLean`), as a share
    /// of the picture across and down: a little above the middle of his body, at (80, 110).
    static let pivot = CGPoint(x: 80.0 / Double(Topo.width), y: 110.0 / Double(Topo.height))

    /// The part of the picture he can be drawn in while he holds up a sign: `reach`, and every
    /// pixel the engine draws taking the largest board it makes (three lines of eleven) up from
    /// the shelf and holding it, on every head and load band, in both facings, with two pixels
    /// round it, each side the longer of the two facings as `reach` is
    /// (`MascotGeometryTests.testEverySignIsDrawnInsideTheSignReach`). A board of fewer words is
    /// smaller, so it is inside too.
    static let signReach = CGRect(x: -21, y: 45, width: 202, height: 119)

    /// The reach for a picture holding up `sign`, or none.
    static func reach(sign: String?) -> CGRect { sign == nil ? reach : signReach }

    /// How far `reach` goes past the box on each side, in points at `scale`.
    struct Reach: Equatable, Sendable, Codable {
        var left: CGFloat = 0, top: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0

        static let none = Reach()

        /// The same on every side.
        static func all(_ length: CGFloat) -> Reach { Reach(left: length, top: length, right: length, bottom: length) }

        /// Each side the longer of this and `other`.
        func union(_ other: Reach) -> Reach {
            Reach(left: max(left, other.left), top: max(top, other.top), right: max(right, other.right),
                  bottom: max(bottom, other.bottom))
        }

        /// `frame` grown by this on each side.
        func around(_ frame: CGRect) -> CGRect {
            CGRect(x: frame.minX - left, y: frame.minY - top, width: frame.width + left + right,
                   height: frame.height + top + bottom)
        }
    }

    static func reach(scale: CGFloat, within reach: CGRect = reach) -> Reach {
        Reach(left: (box.minX - reach.minX) * scale, top: (box.minY - reach.minY) * scale,
              right: (reach.maxX - box.maxX) * scale, bottom: (reach.maxY - box.maxY) * scale)
    }

    /// His picture on the screen, in points, at `scale` points an art pixel.
    static func size(scale: CGFloat) -> CGSize {
        CGSize(width: box.width * scale, height: box.height * scale)
    }

    /// The whole of the engine's picture on the screen, for the box drawn at `picture`.
    static func drawn(around picture: CGRect) -> CGRect {
        let scale = picture.width / box.width
        return CGRect(x: picture.minX - box.minX * scale, y: picture.minY - box.minY * scale,
                      width: CGFloat(Topo.width) * scale, height: CGFloat(Topo.height) * scale)
    }
}

/// The chat's geometry as Topo reads it, in the space he is drawn in.
struct MascotField: Equatable, Sendable, Codable {
    /// The transcript's frame: where he may stand.
    var visible: CGRect
    /// What he may not be drawn over: every turn, the row being written, the lines under the
    /// transcript, the offer card.
    var obstacles: [CGRect] = []
    /// The composer's pane and its well; nil where there is none.
    var pane: CGRect?
    var well: CGRect?
    /// The way back to the newest turn over the pane, while it is drawn; nil while it is not.
    var jump: CGRect?
    /// The keyboard, while it is up.
    var keyboard: CGRect?
    /// The code block the voice has reached, which he stands beside (`MascotRoost.beside`); nil
    /// while none is.
    var beside: Beside?
    /// The model slider's chosen stop, down to the foot of the glass it is on, while he is called
    /// to it: he is put under it (`MascotPerch.under`). Over the top of `visible`, where the
    /// glass comes down to from the bar.
    var stop: CGRect?

    /// A code block's frame, and the serial of the cue that reached it: a new serial is a new
    /// visit, the same one moved by a scroll is not.
    struct Beside: Equatable, Sendable, Codable {
        var frame: CGRect
        var serial: Int
    }

    /// What a pin is a fraction of: the transcript's frame, carried down to the pane's foot where
    /// the pane is below it, since the lines under the transcript and the glass are part of the
    /// chat a person can put him over — the well included, which keeps its press whatever is drawn
    /// over it.
    var pinFrame: CGRect {
        guard let pane, pane.maxY > visible.maxY else { return visible }
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: pane.maxY - visible.minY)
    }

    /// Where a gap can be: the transcript's frame down to the pane's top edge and the keyboard's.
    /// Text runs under the pane, but the pane is glass over it and not text, so what is under the
    /// pane is not what he covers; beside the pane is left out with it, which only costs him room.
    var open: CGRect {
        var bottom = visible.maxY
        if let pane { bottom = min(bottom, pane.minY) }
        if let keyboard { bottom = min(bottom, keyboard.minY) }
        guard bottom > visible.minY else { return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: 0) }
        return CGRect(x: visible.minX, y: visible.minY, width: visible.width, height: bottom - visible.minY)
    }

    /// Where his box can be, for a picture reaching `reach` past it: `open`, drawn in by the reach
    /// from the transcript's edges and from the pane's top edge and the keyboard's, so nothing he
    /// can be drawn in is cut by the screen's edge or reaches onto the glass. What he keeps from
    /// the words is the box's clearance, and nothing more.
    func room(_ reach: MascotSprite.Reach) -> CGRect {
        let open = open
        let minX = visible.minX + max(reach.left, 0), maxX = visible.maxX - max(reach.right, 0)
        let minY = visible.minY + max(reach.top, 0), maxY = open.maxY - max(reach.bottom, 0)
        return CGRect(x: minX, y: minY, width: max(maxX - minX, 0), height: max(maxY - minY, 0))
    }

    /// Where an obstacle can be seen: from the transcript's top edge — above it is the navigation
    /// bar, which a turn scrolls under — down to the pane's top edge and the keyboard's, and as
    /// wide as anything is. The lines under the transcript and the offer card are in it; a turn
    /// under the glass is not.
    var seen: CGRect {
        var bottom = CGFloat.greatestFiniteMagnitude / 4
        if let pane { bottom = min(bottom, pane.minY) }
        if let keyboard { bottom = min(bottom, keyboard.minY) }
        let wide = CGFloat.greatestFiniteMagnitude / 4
        return CGRect(x: -wide, y: visible.minY, width: 2 * wide, height: max(bottom - visible.minY, 0))
    }

    /// The words he may not cover, as far as each can be seen (`seen`): every turn, the row being
    /// written, the lines under the transcript and the offer card, less what is out of sight.
    var words: [CGRect] {
        let seen = seen
        return obstacles.map { $0.intersection(seen) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
    }

    /// What he may not be drawn over: what of each obstacle can be seen (`seen`); the composer's
    /// pane and its well, whole, at every presence and whether the keyboard is up or down, since
    /// the glass is the controls' and never his; and the keyboard, whose keys are words too.
    var covering: [CGRect] {
        let seen = seen
        var all = obstacles.map { $0.intersection(seen) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        if let pane { all.append(pane) }
        if let well { all.append(well) }
        if let jump { all.append(jump) }
        if let keyboard { all.append(keyboard) }
        return all
    }

    /// What he is never drawn over, even in passing: the composer's pane and well, the way back to
    /// the newest turn while it is drawn, and the keyboard. A turn or a line he may cross at the
    /// hurry; these he goes round.
    var offLimits: [CGRect] {
        [pane, well, jump, keyboard].compactMap { $0 }
    }

    /// What he keeps from each thing he may not cover, side by side of his box: `clearance` from
    /// the words; from the pane, the well and the keyboard, the clearance or his reach, whichever
    /// is longer on that side, since no pose of his is ever drawn over them.
    func kept(clearance: CGFloat, reach: MascotSprite.Reach) -> [(rect: CGRect, keep: MascotSprite.Reach)] {
        let words = MascotSprite.Reach.all(clearance)
        let seen = seen
        var all = obstacles.map { $0.intersection(seen) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
            .map { (rect: $0, keep: words) }
        for limit in offLimits { all.append((rect: limit, keep: words.union(reach))) }
        return all
    }

    /// Whether his picture, `size` big and reaching `reach` past its box, crosses anything off
    /// limits on the straight way from one origin to another, judged every point of the way.
    func crossesOffLimits(from: CGPoint, to: CGPoint, size: CGSize, reach: MascotSprite.Reach = .none) -> Bool {
        let limits = offLimits
        guard !limits.isEmpty else { return false }
        let steps = max(Int((hypot(to.x - from.x, to.y - from.y)).rounded(.up)), 1)
        for step in 0...steps {
            let u = CGFloat(step) / CGFloat(steps)
            let frame = reach.around(CGRect(x: from.x + (to.x - from.x) * u, y: from.y + (to.y - from.y) * u,
                                            width: size.width, height: size.height))
            if limits.contains(where: { MascotRoost.overlap($0, frame) }) { return true }
        }
        return false
    }

    /// How far the words have moved down the screen since `previous`, in points: the transcript's
    /// scroll between two geometries, up negative, as far as the layout moved them and unrounded,
    /// so a drag of a tenth of a point a geometry adds up to what it moved. A scroll moves the
    /// words and nothing else, so a geometry whose transcript frame, pane, well or keyboard moved
    /// — the keyboard rising, the glass going short — is not one, and is no move.
    ///
    /// Each obstacle is paired with every one of the same place across and the same size in
    /// `previous`. One standing where one of its size stood has not moved and has no say in how
    /// far the rest did; each of the others votes for every move it could have made, and the move
    /// most of them agree on is the answer, the smallest of equals: the lines of a reply are alike
    /// and a line apart, and only the true move pairs every one of them. A move is outvoted by
    /// more obstacles that stood still than agree on it — a still page with a line added to a
    /// reply, which pairs with the reply's other lines, is no move — and a tie goes to the move,
    /// so one bubble scrolling past a still obstacle of its size is a scroll. Nothing paired is
    /// no move.
    func drift(since previous: MascotField) -> CGFloat {
        guard visible == previous.visible, pane == previous.pane, well == previous.well,
              jump == previous.jump, keyboard == previous.keyboard else { return 0 }
        func key(_ rect: CGRect) -> [Int] {
            [Int((rect.minX * 2).rounded()), Int((rect.width * 2).rounded()), Int((rect.height * 2).rounded())]
        }
        var before: [[Int]: [CGFloat]] = [:]
        for rect in previous.obstacles where rect.width > 0 && rect.height > 0 { before[key(rect), default: []].append(rect.minY) }
        // Moves grouped in quarters of a point, the finest a screen's layout is laid out in; the
        // answer is the moves of the winning group as they were, averaged.
        var votes: [Int: (count: Int, sum: CGFloat)] = [:]
        var still = 0
        for rect in obstacles where rect.width > 0 && rect.height > 0 {
            let paired = before[key(rect)] ?? []
            if paired.contains(where: { abs(rect.minY - $0) <= Self.stillness }) {
                still += 1
                continue
            }
            for y in paired where abs(rect.minY - y) < Self.driftLimit {
                let move = rect.minY - y
                let vote = votes[Int((move * 4).rounded()), default: (0, 0)]
                votes[Int((move * 4).rounded())] = (vote.count + 1, vote.sum + move)
            }
        }
        guard let best = votes.max(by: { a, b in
            a.value.count < b.value.count || (a.value.count == b.value.count && abs(a.key) > abs(b.key))
        }), best.value.count >= still else { return 0 }
        return best.value.sum / CGFloat(best.value.count)
    }

    /// The geometry `dy` points on: the words carried down the screen by it (up, negative), and
    /// the code block the voice reached with them; the transcript, the pane, the well and the
    /// keyboard where they are, since SwiftUI lays those out where they land.
    func ahead(by dy: CGFloat) -> MascotField {
        guard dy != 0 else { return self }
        var ahead = self
        ahead.obstacles = obstacles.map { $0.offsetBy(dx: 0, dy: dy) }
        if let beside { ahead.beside = Beside(frame: beside.frame.offsetBy(dx: 0, dy: dy), serial: beside.serial) }
        return ahead
    }

    /// An obstacle within this of where one of its size stood has not moved.
    static let stillness: CGFloat = 0.001

    /// The most the words are taken to move between two geometries: more is not a scroll but a
    /// different page, and is no move.
    static let driftLimit: CGFloat = 400

    /// The word he is displaced by at `frame`: of the words within `clearance` of his box as far
    /// as they can be seen, the one over most of it; nil when no word is.
    func displacer(of frame: CGRect, clearance: CGFloat) -> CGRect? {
        let seen = seen
        let kept = frame.insetBy(dx: -clearance, dy: -clearance)
        return obstacles.map { $0.intersection(seen) }
            .filter { !$0.isNull && $0.width > 0 && $0.height > 0 && MascotRoost.overlap($0, kept) }
            .max { a, b in
                let x = a.intersection(kept), y = b.intersection(kept)
                return x.width * x.height < y.width * y.height
            }
    }

    /// Whether anything he may not cover overlaps his box at `frame`: a word over the box, or the
    /// pane, the well or the keyboard over anything his reach round it can be drawn in.
    func covers(_ frame: CGRect, reach: MascotSprite.Reach = .none) -> Bool {
        let seen = seen
        let words = obstacles.map { $0.intersection(seen) }.filter { !$0.isNull && $0.width > 0 && $0.height > 0 }
        let reached = reach.around(frame)
        return words.contains { MascotRoost.overlap($0, frame) } || offLimits.contains { MascotRoost.overlap($0, reached) }
    }
}

/// Where Topo stands: a gap in the transcript, the glass, a pin, or nowhere.
enum MascotRoost: Equatable, Sendable {
    /// A place in the transcript, and the frame of his picture in it: a gap clear of the words, or
    /// where none is, the least covered place (`Decision.choice.clears` says which).
    case gap(CGRect)
    /// The composer's leading end, placed `glass`.
    case glass(CGRect)
    /// Where a person pinned him, placed `pinned`, or where a drag has him now.
    case pinned(CGRect)
    /// No place holds him at all — the transcript unread, his reach wider or taller than the room
    /// — and he is not drawn.
    case none

    var frame: CGRect? {
        switch self {
        case .gap(let frame), .glass(let frame), .pinned(let frame): frame
        case .none: nil
        }
    }

    var name: String {
        switch self {
        case .gap: "gap"
        case .glass: "glass"
        case .pinned: "pinned"
        case .none: "none"
        }
    }

    /// Where he stands, from the chat's geometry, the size of his picture, the room he keeps and
    /// where he stands now (`from`, his picture's origin; nil before he has stood anywhere): the
    /// roost `decide` chooses.
    static func of(_ field: MascotField, size: CGSize, clearance: CGFloat, reach: MascotSprite.Reach = .none,
                   from: CGPoint?) -> MascotRoost {
        decide(field, size: size, clearance: clearance, reach: reach, from: from).roost
    }

    /// One place his box was weighed at: its frame, the area of it over words he may not cover
    /// (`cost`, none for a place that clears), and whether it clears — keeps `clearance` from
    /// every word and is a gap.
    struct Candidate: Codable, Equatable, Sendable {
        var frame: CGRect
        var cost: CGFloat
        var clears: Bool
    }

    /// Where he was put and why: the geometry whole, what he was weighed with, where he was aimed
    /// at, every place weighed and the one chosen. The roam keeps the last one it made, and what a
    /// debug build shows of him — the chat's report, the overlay of his field, the trace — reads
    /// this value rather than working anything out again.
    struct Decision: Codable, Equatable, Sendable {
        var field: MascotField
        var size: CGSize
        var clearance: CGFloat
        var reach: MascotSprite.Reach
        /// Where his box may be at all (`MascotField.room`).
        var room: CGRect
        /// What the nearest place is measured from: where he stands, or where a word displacing
        /// him sends him, or the room's bottom trailing corner before he has stood anywhere.
        var aim: CGPoint
        /// The pane, the well and the keyboard kept his reach alone and not the clearance, since
        /// kept at the clearance they left no place at all.
        var relaxed = false
        /// The place chosen; nil when none was, and he stands nowhere.
        var choice: Candidate?
        #if DEBUG
        /// Every place weighed, which only a debug build keeps, for the overlay and the report.
        var candidates: [Candidate] = []
        /// How many of `candidates` clear the words.
        var clearing = 0
        #endif

        /// The roost it comes to: the chosen place, or nowhere.
        var roost: MascotRoost { choice.map { .gap($0.frame) } ?? .none }
    }

    /// Where a place is looked for from with nowhere else to look from: the room's bottom
    /// trailing corner.
    static func home(_ field: MascotField, size: CGSize, reach: MascotSprite.Reach = .none) -> CGPoint {
        let open = field.room(reach)
        return CGPoint(x: open.maxX - size.width, y: open.maxY - size.height)
    }

    /// Where he stands and why, from the same things `of` is handed.
    ///
    /// Every place for his box is weighed on one lattice (below) inside `field.room(reach)`, and
    /// one where the box, grown by what it keeps from the pane, the well or the keyboard — the
    /// clearance or his reach, whichever is longer on each side — overlaps any of them is not a
    /// place at all. Of the rest, one that also keeps `clearance` from every word clears. The
    /// clearance is kept from what he may not cover and not from the transcript's own edges, so
    /// the margin beside a reply holds him flush with the screen's edge.
    ///
    /// Of the places that clear, the nearest to the aim wins — so a new turn moves him the least —
    /// and of two as near the one further right, then the one higher up. With none that clears he
    /// stands where the least of his box is over words (`cost`), with the same rule between
    /// places that cost the same: over words rather than nowhere, since hiding him is worse than
    /// covering a line. Where the pane, the well and the keyboard, kept at the clearance, leave no
    /// place at all, they keep his reach alone (`Decision.relaxed`), which the room's bottom edge
    /// always leaves him. The aim is `from`, or with none the room's bottom trailing corner, the
    /// right margin just above the glass.
    ///
    /// He stands nowhere only where there is no place at all: a size that is not one, or a room
    /// his box cannot fit at all (his reach wider or taller than the transcript leaves him), and
    /// never on the glass or over the microphone.
    static func decide(_ field: MascotField, size: CGSize, clearance: CGFloat, reach: MascotSprite.Reach = .none,
                       from: CGPoint?) -> Decision {
        let margin = clearance.isFinite ? max(clearance, 0) : 0
        let open = field.room(reach)
        let aim = from ?? home(field, size: size, reach: reach)
        let decision = Decision(field: field, size: size, clearance: margin, reach: reach, room: open, aim: aim)
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
              size.width <= open.width, size.height <= open.height else { return decision }
        let allowedX = open.minX...(open.maxX - size.width)
        let allowedY = open.minY...(open.maxY - size.height)
        // Each thing he keeps from becomes the region of origins it forbids: the thing grown by
        // his box up and left and by what he keeps from it on every side.
        func forbids(_ thing: (rect: CGRect, keep: MascotSprite.Reach)) -> CGRect {
            CGRect(x: thing.rect.minX - size.width - thing.keep.right, y: thing.rect.minY - size.height - thing.keep.bottom,
                   width: thing.rect.width + size.width + thing.keep.left + thing.keep.right,
                   height: thing.rect.height + size.height + thing.keep.top + thing.keep.bottom)
        }
        // What the words forbid is where a place stops clearing; what the pane, the well and the
        // keyboard forbid is no place at all.
        let words = field.words
        let keep = MascotSprite.Reach.all(margin)
        let wordRegions = words.map { forbids((rect: $0, keep: keep)) }
        // One pass over the lattice, with the pane, the well and the keyboard kept at `glass`.
        func weigh(_ glass: MascotSprite.Reach) -> Decision {
            var decision = decision
            let offLimits = field.offLimits.map { forbids((rect: $0, keep: glass)) }
            let everything = wordRegions + offLimits
            // The lattice: the aim's own x and y, the room's edges and every forbidden region's
            // edges, which is where the nearest place that clears is, since it is the aim itself or
            // on the edge of a region, at the aim's x or y or at a corner of two; and the edges at
            // which his box starts and stops overlapping each word, which with those are where the
            // area over words, bilinear between them, is least.
            var xs: Set<CGFloat> = [aim.x.clamped(to: allowedX), allowedX.lowerBound, allowedX.upperBound]
            var ys: Set<CGFloat> = [aim.y.clamped(to: allowedY), allowedY.lowerBound, allowedY.upperBound]
            for region in everything {
                for x in [region.minX, region.maxX] where allowedX.contains(x) { xs.insert(x) }
                for y in [region.minY, region.maxY] where allowedY.contains(y) { ys.insert(y) }
            }
            for word in words {
                for x in [word.minX - size.width, word.minX, word.maxX - size.width, word.maxX] where allowedX.contains(x) {
                    xs.insert(x)
                }
                for y in [word.minY - size.height, word.minY, word.maxY - size.height, word.maxY] where allowedY.contains(y) {
                    ys.insert(y)
                }
            }
            var best: (candidate: Candidate, rank: CGFloat, distance: CGFloat)?
            for y in ys.sorted() {
                for x in xs.sorted() {
                    let point = CGPoint(x: x, y: y)
                    guard !offLimits.contains(where: { strictlyInside(point, $0) }) else { continue }
                    let clears = !wordRegions.contains(where: { strictlyInside(point, $0) })
                    let frame = CGRect(origin: point, size: size)
                    let candidate = Candidate(frame: frame, cost: clears ? 0 : cost(of: frame, words: words), clears: clears)
                    #if DEBUG
                    decision.candidates.append(candidate)
                    if clears { decision.clearing += 1 }
                    #endif
                    let distance = hypot(x - aim.x, y - aim.y)
                    // A place that clears beats one that does not; then the least cost; then the
                    // nearest; then the one further right, then higher up.
                    let rank = clears ? -CGFloat.infinity : candidate.cost
                    if let best {
                        let bestFrame = best.candidate.frame
                        let better = rank < best.rank - epsilon
                            || (abs(rank - best.rank) <= epsilon || rank == best.rank)
                            && (distance < best.distance - epsilon
                                || (abs(distance - best.distance) <= epsilon && (-x, y) < (-bestFrame.minX, bestFrame.minY)))
                        guard better else { continue }
                    }
                    best = (candidate, rank, distance)
                }
            }
            decision.choice = best?.candidate
            return decision
        }
        // Where the pane, the well or the keyboard kept at the clearance leaves no place at all,
        // they keep his reach alone, which the bottom of the room always leaves him: standing is
        // worth more than the margin.
        let kept = weigh(keep.union(reach))
        guard kept.choice == nil else { return kept }
        var reached = weigh(reach)
        reached.relaxed = true
        return reached
    }

    /// Where he stands beside a code block the voice has reached (`MascotField.beside`): on the
    /// other side of the transcript from it, which is the side of the transcript's vertical
    /// midline away from the block's centre — right of a block whose centre is on the midline or
    /// left of it, left of one right of it — so the block is the thing he stands beside and the
    /// one thing he is not over.
    ///
    /// The place is `decide`'s, over the transcript cut at the block's centre line to that side
    /// and to the rows level with the block — its own, or his height either side of its middle
    /// where that is taller:
    /// the nearest place clearing the words to the aim, the side's outer edge level with the
    /// block's middle, and where none clears the least covered, the block counted among the words
    /// whether or not a view reported it. Where the side holds no place at all — the block's
    /// centre too near the far edge for his reach, or its rows cut short by the transcript's top
    /// or the glass — it is `decide` over the whole transcript from
    /// the same aim, which still never undraws him.
    static func beside(_ block: CGRect, in field: MascotField, size: CGSize, clearance: CGFloat,
                       reach: MascotSprite.Reach = .none) -> Decision {
        let visible = field.visible
        let right = block.midX <= visible.midX
        // The rows level with the block: its own, or his height either side of its middle where
        // that is taller, so any place of his box in them is beside it. A gap that clears above
        // or below is beside nothing, and the one gap between two blocks would be where he stood
        // for both. His reach is kept inside the transcript as ever.
        let top = max(min(block.minY, block.midY - size.height) - max(reach.top, 0), visible.minY)
        let bottom = min(max(block.maxY, block.midY + size.height) + max(reach.bottom, 0), visible.maxY)
        var side = field
        side.visible = right
            ? CGRect(x: block.midX, y: top, width: max(visible.maxX - block.midX, 0), height: max(bottom - top, 0))
            : CGRect(x: visible.minX, y: top, width: max(block.midX - visible.minX, 0), height: max(bottom - top, 0))
        if !field.obstacles.contains(where: { $0.insetBy(dx: -epsilon, dy: -epsilon).contains(block) }) {
            side.obstacles.append(block)
        }
        let room = side.room(reach)
        let aim = CGPoint(x: right ? room.maxX - size.width : room.minX, y: block.midY - size.height / 2)
        let there = decide(side, size: size, clearance: clearance, reach: reach, from: aim)
        guard there.choice == nil else { return there }
        var whole = field
        whole.obstacles = side.obstacles
        return decide(whole, size: size, clearance: clearance, reach: reach, from: aim)
    }

    /// The area of `frame` over `words`.
    static func cost(of frame: CGRect, words: [CGRect]) -> CGFloat {
        words.reduce(CGFloat(0)) { sum, word in
            let over = word.intersection(frame)
            return over.isNull ? sum : sum + over.width * over.height
        }
    }

    /// Whether `frame` is a roost as it stands: a gap — inside `field.room(reach)`, with no word
    /// within `clearance` of it and neither the pane, the well nor the keyboard within that or his
    /// reach. The small-move threshold keeps him only where this holds.
    static func holds(_ field: MascotField, frame: CGRect, clearance: CGFloat, reach: MascotSprite.Reach = .none) -> Bool {
        holds(field, frame: frame, clearance: clearance, glass: clearance, reach: reach)
    }

    /// `holds`, with the pane, the well and the keyboard kept at `glass` beside his reach rather
    /// than at the clearance: 0 is a gap of a decision that kept his reach alone
    /// (`Decision.relaxed`).
    static func holds(_ field: MascotField, frame: CGRect, clearance: CGFloat, glass: CGFloat,
                      reach: MascotSprite.Reach = .none) -> Bool {
        let margin = clearance.isFinite ? max(clearance, 0) : 0
        let kept = glass.isFinite ? max(glass, 0) : 0
        guard field.room(reach).insetBy(dx: -epsilon, dy: -epsilon).contains(frame) else { return false }
        let clear = MascotSprite.Reach.all(margin).around(frame)
        let reached = MascotSprite.Reach.all(kept).union(reach).around(frame)
        return !field.words.contains { overlap($0, clear) } && !field.offLimits.contains { overlap($0, reached) }
    }

    /// Whether `frame` is a place he may stand at all, words aside: inside `field.room(reach)`,
    /// with neither the pane, the well nor the keyboard within his clearance or his reach. Where
    /// no place clears the words, this is what keeps a glide to the least covered one going.
    static func admits(_ field: MascotField, frame: CGRect, clearance: CGFloat, reach: MascotSprite.Reach = .none) -> Bool {
        let margin = clearance.isFinite ? max(clearance, 0) : 0
        guard field.room(reach).insetBy(dx: -epsilon, dy: -epsilon).contains(frame) else { return false }
        let keep = MascotSprite.Reach.all(margin).union(reach)
        return !field.offLimits.contains { overlap($0, keep.around(frame)) }
    }

    /// The share of his box a least-covered place has to uncover beyond where he stands, at a
    /// fallback, to be worth a glide: a tenth, a band across him a tenth of his height.
    static let fallbackGain: CGFloat = 0.1

    /// A thousandth of a point: what two edges that meet are allowed to share without counting as
    /// an overlap, since the edges are sums of floating-point sizes.
    static let epsilon: CGFloat = 0.001

    private static func strictlyInside(_ point: CGPoint, _ rect: CGRect) -> Bool {
        point.x > rect.minX + epsilon && point.x < rect.maxX - epsilon
            && point.y > rect.minY + epsilon && point.y < rect.maxY - epsilon
    }

    /// Two frames overlap when they share more than an edge.
    static func overlap(_ a: CGRect, _ b: CGRect) -> Bool {
        a.minX < b.maxX - epsilon && b.minX < a.maxX - epsilon
            && a.minY < b.maxY - epsilon && b.minY < a.maxY - epsilon
    }
}

/// Where Topo stands when the look places him rather than letting him roam: on the glass, or at a
/// pin. Pure functions of the chat's geometry, so each policy's answer is arithmetic a test holds.
enum MascotPerch {
    /// His box on the composer's glass: the engine's shelf on the pane's top edge, and his body's
    /// axis `inset` in from the pane's leading edge, over its leading end, in both of the pane's
    /// forms. With a `reach`, moved in only as far as keeps it inside the transcript's width, so
    /// the screen's edge holds him. A function of the pane and the look alone, so the well moving
    /// from the middle of the pane to its end moves nothing of his. Nil where there is no pane.
    static func glass(_ field: MascotField, size: CGSize, inset: CGFloat, reach: MascotSprite.Reach = .none) -> CGRect? {
        guard let pane = field.pane, size.width > 0, size.height > 0 else { return nil }
        let scale = size.width / MascotSprite.box.width
        let top = pane.minY - (CGFloat(Topo.shelfY) - MascotSprite.box.minY) * scale
        let x = inside(pane.minX + inset - size.width / 2,
                       from: field.visible.minX + reach.left, to: field.visible.maxX - reach.right - size.width)
        return CGRect(x: x, y: top, width: size.width, height: size.height)
    }

    /// The part of the chat he is drawn in while he stands on the glass: the transcript's width,
    /// and everything above the pane's top edge, so no pose of his is drawn on the pane, over the
    /// field or the microphone under him.
    static func glassSlot(_ field: MascotField) -> CGRect? {
        guard let pane = field.pane else { return nil }
        // Above the pane is as far up as the screen goes; a number any screen is inside, and small
        // enough that the pane's top survives being added to it.
        let top = min(field.visible.minY, pane.minY) - 10_000
        return CGRect(x: field.visible.minX, y: top, width: field.visible.width, height: pane.minY - top)
    }

    /// The view he is drawn in while he stands on the glass (`MascotGlassStage`): the whole
    /// picture drawn round his box on the pane, which SwiftUI places from the pane's own frame
    /// inside a clip of `glassSlot`, so where the pane is drawn — on the keyboard's curve as it
    /// rises and falls — he is drawn with it, and his picture fills the stage at every height.
    static func glassStage(_ field: MascotField, size: CGSize, inset: CGFloat,
                           reach: MascotSprite.Reach = .none) -> CGRect? {
        glass(field, size: size, inset: inset, reach: reach).map(MascotSprite.drawn(around:))
    }

    /// His box under the model slider's chosen stop: as near under the slider's glass as his
    /// reach lets him, no higher than the top of the transcript, and his body's axis under the
    /// stop's middle, so the head he wears is under the model that gives it him. Moved in only
    /// as far as keeps his reach inside the transcript's width, so the screen's edge holds him at
    /// an end stop. Nil with no stop, and where his reach does not fit the room between the
    /// slider's glass and the pane or the keyboard (`MascotField.room`): he is not called to
    /// where he would be drawn past the screen's edge, over the slider or onto the glass.
    static func under(_ field: MascotField, size: CGSize, reach: MascotSprite.Reach = .none) -> CGRect? {
        guard let stop = field.stop, size.width > 0, size.height > 0 else { return nil }
        let room = field.room(reach)
        let top = max(room.minY, stop.maxY + max(reach.top, 0))
        guard room.width >= size.width, room.maxY - top >= size.height else { return nil }
        return CGRect(x: inside(stop.midX - size.width / 2, from: room.minX, to: room.maxX - size.width),
                      y: top, width: size.width, height: size.height)
    }

    /// The settings he is placed by while the model slider calls him: pinned under its chosen
    /// stop, whatever the look's placement. A pin and not a policy of its own, so the swim to a new
    /// stop and the way back are the pin's (`MascotRoam.perch`); where the pin puts him is `under`,
    /// which the roam asks while a stop is there. The look's own settings where no stop is.
    static func sliding(_ settings: MascotRoam.Settings, under field: MascotField?) -> MascotRoam.Settings {
        guard let field, let box = under(field, size: settings.size, reach: settings.reach) else { return settings }
        var sliding = settings
        sliding.placement = .pinned
        sliding.pin = pin(of: box, in: field.pinFrame)
        sliding.sliding = true
        return sliding
    }

    /// His box at `pin`, a fraction of `frame` across and down, as the look carries it: the box's
    /// centre put there, then moved in only as far as it takes to keep his reach inside `frame` —
    /// the transcript's carried to the pane's foot with the keyboard down (`MascotField.pinFrame`) —
    /// so the screen's edge holds him wherever the pin
    /// is. The pin is read in `0...1` here too, whatever it is handed. With the keyboard up he is
    /// lifted clear of it, keeping from its top edge his clearance or his reach, whichever is
    /// longer, and no further up than the transcript's top edge lets him: the pin is where he goes
    /// back to when it goes. The glass and the words are not obstacles, since a person put him
    /// there. Nil for a frame with no room at all.
    static func pinned(_ pin: CGPoint, in frame: CGRect, keyboard: CGRect?, size: CGSize,
                       reach: MascotSprite.Reach, clearance: CGFloat) -> CGRect? {
        guard frame.width > 0, frame.height > 0, frame.width.isFinite, frame.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        let px = pin.x.isFinite ? pin.x.clamped(to: 0...1) : 0.5
        let py = pin.y.isFinite ? pin.y.clamped(to: 0...1) : 0.5
        let at = inside(CGRect(x: frame.minX + px * frame.width - size.width / 2,
                               y: frame.minY + py * frame.height - size.height / 2,
                               width: size.width, height: size.height), frame, reach: reach)
        let x = at.minX
        var y = at.minY
        if let keyboard {
            let keep = max(clearance.isFinite ? max(clearance, 0) : 0, reach.bottom)
            let lowest = keyboard.minY - keep - size.height
            if y > lowest { y = max(lowest, frame.minY + reach.top) }
        }
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Where `frame`'s centre is, as a pin: a fraction of `within` across and down, each in `0...1`.
    static func pin(of frame: CGRect, in within: CGRect) -> CGPoint {
        guard within.width > 0, within.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: ((frame.midX - within.minX) / within.width).clamped(to: 0...1),
                       y: ((frame.midY - within.minY) / within.height).clamped(to: 0...1))
    }

    /// `box` moved in only as far as it takes to keep its reach inside `frame`: the screen's edge
    /// holding him, at a pin and in a finger alike.
    static func inside(_ box: CGRect, _ frame: CGRect, reach: MascotSprite.Reach) -> CGRect {
        CGRect(x: inside(box.minX, from: frame.minX + reach.left, to: frame.maxX - reach.right - box.width),
               y: inside(box.minY, from: frame.minY + reach.top, to: frame.maxY - reach.bottom - box.height),
               width: box.width, height: box.height)
    }

    /// `value` inside `from...to`, or halfway between them where the range is empty.
    private static func inside(_ value: CGFloat, from: CGFloat, to: CGFloat) -> CGFloat {
        guard from <= to else { return (from + to) / 2 }
        return value.clamped(to: from...to)
    }
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}

/// Topo's going from roost to roost, as a value moved on by the clock and told each new geometry,
/// so what he does over a stream of geometry is a thing a test can script.
///
/// Two decisions, kept apart. **Where to go** is made once the geometry holds still: `settle`
/// seconds of it with nothing changing, since the transcript reports its geometry on every frame
/// of a scroll — or a single frame of it while something is over him, so a covered Topo gets out
/// of the way as soon as the scroll or the landing turn stops rather than a settle later. It
/// is never made mid-move, and a roost within `clearance` of where he stands is not a move while
/// where he stands is a roost itself (`MascotRoost.holds`). A move is one swim (`MascotSwim`),
/// strokes of `stride` points at the cruise, or at `hurry` times its pace where anything is over
/// him as it begins — which under Reduce Motion is a placement with no swim.
///
/// He does not wait for the words to stop before he braces: the moment anything starts to move —
/// the words scrolling, the keyboard or the pane, a word reaching him — a Topo standing
/// still balls up into the swim's scrunch (`ball`), and `scrunchMin` into it he shoots, hurried,
/// for the place `MascotRoost.decide` finds on the geometry as it will be (`MascotField.ahead`:
/// the words carried on `lookahead` seconds by the way they are scrolling, the pane and the
/// keyboard where they are). That shot is provisional: once the geometry has been quiet `quietFor`
/// he decides again on the real one, and kicks again, from where he is, if that place is more than
/// `correction` points off. Nothing coming for him once it is quiet, or `holdFor` into the ball, he
/// unscrunches where he is.
///
/// A word that displaces him sends him to its far side from where it is going — under a word
/// moving up the screen or standing still, over one moving down — so it passes over him once
/// rather than pushing him ahead of it. Where a glide is going moves with the words as they
/// scroll (`MascotField.drift`), so a decision taken while they move is still a gap on the next
/// frame: one decision a crossing. With no room on the far side he goes to the near one and
/// rides the words (`riding`) until they stop or carry him to the edge of where he may stand. He is drawn above everything but the keyboard wherever he is, so
/// nothing is judged about whether he may be seen: he is drawn whenever he stands anywhere.
struct MascotRoam: Equatable, Sendable {
    struct Settings: Equatable, Sendable {
        var size: CGSize
        var clearance: CGFloat
        /// How far the picture he can be drawn in reaches past his box, which the transcript's
        /// edges hold.
        var reach: MascotSprite.Reach
        /// How far one stroke carries him at the cruise (`Look.Mascot.stride`).
        var stride: CGFloat
        /// How many times the cruise his strokes come in a hurry (`Look.Mascot.hurry`).
        var hurry: CGFloat
        var settle: Double
        var reduceMotion = false
        /// Where he sits, as a policy (`Look.Mascot.Placement`), and the pin he is put at while it
        /// is `pinned`.
        var placement = Look.Mascot.Placement.roam
        var pin = Look.Mascot().pin
        /// How far in from the pane's leading edge his body's axis is on the glass
        /// (`Look.Composer.perchInset`).
        var perch = Look.Composer().perchInset
        /// The pin is the model slider's (`MascotPerch.sliding`): he is under its chosen stop
        /// (`MascotPerch.under`), and not at a pin of the person's.
        var sliding = false

        init(size: CGSize, clearance: CGFloat, reach: MascotSprite.Reach = .none, stride: CGFloat = Look.Mascot().stride,
             hurry: CGFloat = Look.Mascot().hurry, settle: Double, reduceMotion: Bool = false,
             placement: Look.Mascot.Placement = .roam, pin: CGPoint = Look.Mascot().pin) {
            self.size = size
            self.clearance = clearance
            self.reach = reach
            self.stride = stride
            self.hurry = hurry
            self.settle = settle
            self.reduceMotion = reduceMotion
            self.placement = placement
            self.pin = pin
        }

        /// `within` is the part of the picture he can be drawn in: `MascotSprite.reach`, or a sign's.
        init(_ mascot: Look.Mascot, perch: CGFloat = Look.Composer().perchInset, reduceMotion: Bool,
             within: CGRect = MascotSprite.reach) {
            self.init(size: MascotSprite.size(scale: mascot.scale), clearance: mascot.clearance,
                      reach: MascotSprite.reach(scale: mascot.scale, within: within), stride: mascot.stride, hurry: mascot.hurry, settle: mascot.roamSettle,
                      reduceMotion: reduceMotion, placement: mascot.placement, pin: mascot.pin)
            self.perch = perch
        }

        /// The same policy and the same place: a change of either is a swim to where the new one
        /// puts him. A pin is the place of a pinned Topo and the perch that of one on the glass.
        func samePlace(as other: Settings) -> Bool {
            placement == other.placement && sliding == other.sliding && (placement != .pinned || pin == other.pin)
                && (placement != .glass || perch == other.perch)
        }
    }

    /// One swim, from one picture origin to another (`MascotSwim`), and whether it was aimed at a
    /// geometry still to come (`provisional`), which the quiet after it puts right. The guess
    /// carried the words to `guessed`, a moment on, so until then the words' drift is in the aim
    /// already and does not carry it; after it, it does.
    struct Move: Equatable, Sendable {
        var swim: MascotSwim
        var provisional = false
        var guessed = 0.0

        init(from: CGPoint, to: CGPoint, stride: CGFloat, pace: Double = 1, scrunched: Bool = false) {
            swim = MascotSwim(from: from, to: to, stride: stride, pace: pace, scrunched: scrunched)
        }

        var from: CGPoint {
            get { swim.from }
            set { swim.from = newValue }
        }
        var to: CGPoint {
            get { swim.to }
            set { swim.to = newValue }
        }
        var pace: Double { swim.pace }
        var duration: Double { swim.duration }
        var elapsed: Double { swim.elapsed }
        var point: CGPoint { swim.point }
        var phase: MascotSwim.Phase { swim.phase }
        var done: Bool { swim.done }
        func at(_ elapsed: Double) -> CGPoint { swim.at(elapsed).point }

        /// The same swim, from `here`, where he is drawn, to `to` instead: the stroke he is in
        /// carries on, and the rest of the way is between the two (`MascotSwim.bend`).
        mutating func retarget(_ to: CGPoint, from here: CGPoint) {
            swim.bend(from: here, to: to)
        }
    }

    /// How long into the ball he shoots, how far ahead the guess at where the words are going looks,
    /// in seconds, and the most it carries them, in points.
    static let scrunchMin = 0.14, lookahead = 0.3, lookaheadLimit: CGFloat = 160
    /// The quiet after which the geometry is the real one, and the longest he stays a ball with
    /// nothing coming for him, in seconds.
    static let quietFor = 0.12, holdFor = 1.2
    /// How far the real place may be from where a provisional shot was going before he kicks again,
    /// in points.
    static let correction: CGFloat = 14
    /// The words' movement is fresh this long after their last drift, in seconds.
    static let freshFor = 0.12

    var settings: Settings
    private(set) var field: MascotField?
    /// Where he is going, or standing.
    private(set) var roost: MascotRoost = .none
    /// The last decision where to stand (`MascotRoost.decide`), which a debug build shows; nil
    /// before one, while the transcript is still to be read, and while the look places him.
    private(set) var decision: MascotRoost.Decision?
    /// How many decisions he has made, for the trace.
    private(set) var decisions = 0
    /// Which way he faces, decided with each roost that is a gap (`MascotFacing.of`, his box's
    /// centre against the transcript's vertical midline) and kept while he stands nowhere. His box
    /// is symmetric about his body's axis, so its centre is where his body stands.
    private(set) var facing: MascotFacing = .left
    /// His picture's origin now; nil while he stands nowhere.
    private(set) var position: CGPoint?
    private(set) var move: Move?
    /// When he balled up, braced for a move whose destination is not yet known; nil while he is not.
    private(set) var ball: Double?
    /// The geometry a ball found no better place on: he does not ball up again until it changes.
    private var stuck: MascotField?
    /// Whether he has balled up since the geometry was last quiet: one ball a stretch of motion,
    /// and what follows in it is the settle's, so a drag that outlasts a shot is not a shot after
    /// a shot.
    private var braced = false
    /// How fast the words are moving, in points a second down the screen, smoothed over the clock's
    /// ticks: the drift since the last tick over the time it took.
    private(set) var velocity: CGFloat = 0
    private var drifting: CGFloat = 0
    private var drifted = -Double.infinity
    /// Something he may not cover overlaps him where he is now: a word his box, or the pane, the
    /// well or the keyboard his reach.
    private(set) var covered = false

    /// What a fallback keeps from the pane, the well and the keyboard beside his reach: the
    /// clearance, or nothing where the last decision had to give it up (`Decision.relaxed`).
    private var fallbackClearance: CGFloat { decision?.relaxed == true ? 0 : settings.clearance }

    private var isCovered: Bool {
        guard settings.placement == .roam, !dragging, let picture, let field else { return false }
        return field.covers(picture, reach: settings.reach)
    }
    /// A finger has him: he goes where it takes him, and nothing is decided until it lets go.
    private(set) var dragging = false
    /// How many drags have begun, for the tests: a press that was not one leaves it alone.
    private(set) var drags = 0
    /// Where the finger picked him up, which a drop that moved him nowhere leaves him.
    private var pickedUp: CGPoint?
    /// The frame a pin is a fraction of with the keyboard down (`MascotField.pinFrame`): the last
    /// of a geometry with no keyboard in it.
    private(set) var resting: CGRect?
    /// How many swims have begun, for the tests.
    private(set) var moves = 0
    /// Which way the words are moving, in points down the screen at the last geometry (up
    /// negative): none when that geometry moved nothing, and none once the geometry has settled.
    private(set) var heading: CGFloat = 0
    /// He was displaced to the side of a word it is moving toward — there was no room behind it —
    /// so he goes with the words until they stop, rather than being caught again and again.
    private(set) var riding = false
    /// The geometry changed since the roost was last decided.
    private(set) var unsettled = false
    /// He is gliding from where a placed policy had him to the roost roaming decided: a glide that
    /// may start on the glass, since a pin or the look put him there, and so is not one the glass
    /// under him ends. The way home from the model slider is one.
    private(set) var leaving = false
    /// Where a roaming Topo stood, or was going, when the model slider called him: where he aims
    /// for when it shuts, if it is still a place.
    private var calledFrom: CGPoint?
    /// When the geometry last changed, and when the roam was last moved on.
    private var changed = -Double.infinity
    private var now = 0.0
    /// When the clock last moved the glide on, which a geometry arriving between frames does not.
    private var advanced = 0.0
    /// The time a frame lasts, which is the quiet a covered Topo waits for.
    var frame: Double
    /// The transcript has not been read yet: the page is about to fill, so he stands nowhere and
    /// is not drawn until it has.
    private(set) var waiting = false
    /// The serial of the last code block he went to stand beside (`MascotField.beside`), so a
    /// block reported again as it scrolls is not visited twice.
    private(set) var visited: Int?

    /// `standing` is where his picture's origin is to begin with, which a replay of a recorded run
    /// starts from; nil, as the app has it, is nowhere.
    init(_ settings: Settings, frame: Double = 1.0 / 30, standing: CGPoint? = nil) {
        self.settings = settings
        self.frame = frame
        if let standing {
            position = standing
            roost = .gap(CGRect(origin: standing, size: settings.size))
        }
    }

    /// His picture where it is now; nil while he stands nowhere.
    var picture: CGRect? { position.map { CGRect(origin: $0, size: settings.size) } }
    /// He is not drawn: he stands nowhere.
    var hidden: Bool { position == nil }
    /// He is swimming: under way, or balled up for it.
    var swimming: Bool { move != nil || ball != nil }
    /// The pose of the stroke he is in: the scrunch while he is a ball; nil while he is not swimming.
    var phase: MascotSwim.Phase? { move?.phase ?? (ball != nil ? .open : nil) }
    /// The way the swim goes, which his head leads along: none while he is not under way, through
    /// the scrunch a swim starts at (`MascotSwim.leads`), or for a swim of no length, which has no
    /// way for his head to lead.
    var course: CGVector? {
        guard let move, move.swim.leads, hypot(move.to.x - move.from.x, move.to.y - move.from.y) > 0.5 else { return nil }
        return CGVector(dx: move.to.x - move.from.x, dy: move.to.y - move.from.y)
    }
    /// There is something the clock has to move on: a swim, a ball, or a decision waiting on the quiet.
    var needsTime: Bool { move != nil || ball != nil || unsettled || visitDue }
    /// A code block the voice has reached that he has not gone to stand beside yet: roaming, the
    /// transcript read and no finger on him.
    var visitDue: Bool {
        guard settings.placement == .roam, !dragging, !waiting, let beside = field?.beside else { return false }
        return beside.serial != visited
    }

    /// The chat's geometry, as drawn now. Where he stands nowhere yet, the geometry that holds
    /// still for a settle places him with no glide, since there is nowhere to glide from: a chat
    /// still laying itself out — the glass rising into place as the screen appears — is not where
    /// he is put.
    ///
    /// Mid-glide, a geometry that leaves where he is going no roost, or puts the pane, the well or
    /// the keyboard on the rest of his way, is decided at once, with no settle: the glide turns
    /// from where he is to the new roost, at the hurry while anything is over him. A destination
    /// that still holds, with the way to it clear, keeps the glide. A geometry that leaves any of
    /// him below the pane's top edge or the keyboard's — the glass rising with the keyboard onto
    /// or past where he stands, which SwiftUI lays out in one step while the render server
    /// animates it across him — places him at once, with no glide, since a glide out from under
    /// the glass or the keyboard would draw him over the glass on its way; with no place at all he
    /// is not drawn.
    mutating func observe(_ field: MascotField, at time: Double) {
        now = max(now, time)
        if move == nil { leaving = false }
        guard field != self.field else { return }
        if field.keyboard == nil { resting = field.pinFrame }
        // A finger has him, or the look places him: the roam decides nothing.
        if dragging {
            self.field = field
            covered = false
            return
        }
        let previous = self.field
        if settings.placement != .roam {
            ball = nil
            let keyboardMoved = (self.field?.keyboard == nil) != (field.keyboard == nil)
            // Another stop of the model slider chosen: a place of its own, gone to by a glide as
            // a new pin is, where the same stop moved by the bar is the geometry's.
            let stopChosen = self.field?.stop.flatMap { was in field.stop.map { abs($0.midX - was.midX) > MascotRoost.epsilon } } ?? false
            self.field = field
            changed = now
            // Not yet placed: the chat is still laying itself out, and he is placed once it has
            // held still for a settle after the read, as a roaming Topo is.
            guard position != nil else {
                unsettled = true
                return
            }
            perch(keyboardMoved ? .keyboard : stopChosen ? .switched : .geometry)
            return
        }
        let drift = self.field.map { field.drift(since: $0) } ?? 0
        self.field = field
        changed = now
        unsettled = true
        // Which way the words are going is what this geometry moved them: none is a still page,
        // whatever the last scroll did.
        heading = drift
        if drift != 0 {
            drifting += drift
            drifted = now
        }
        let edge = drift != 0 && follow(drift, in: field)
        covered = isCovered
        // Riding the words to the edge of where he may stand is the end of the ride: he stops at
        // the edge, is drawn there and not past it, and decides a glide from inside his room.
        if edge {
            move = nil
            ball = nil
            decide(glide: true)
            unsettled = true
            covered = isCovered
            return
        }
        // Leaving a placed policy's place he glides off the glass he was put on; the keyboard
        // rising under that glide still places him.
        if !(leaving && move != nil && field.keyboard == nil),
           let picture, case let reached = settings.reach.around(picture),
           reached.maxY > field.open.maxY + MascotRoost.epsilon
            || [field.pane, field.well, field.jump].contains(where: { $0.map { MascotRoost.overlap($0, reached) } ?? false }) {
            move = nil
            ball = nil
            decide(glide: false)
            unsettled = true
            covered = isCovered
            return
        }
        // A shot aimed at the geometry still to come is not judged against this one, which the
        // words have not finished moving through; only the pane, the well or the keyboard across
        // the rest of its way turns it now, and the quiet after puts it right.
        if let move, move.provisional, let from = position,
           field.crossesOffLimits(from: from, to: move.to, size: settings.size, reach: settings.reach) {
            self.move = nil
            decide(glide: true, standing: false, scrunched: true)
            unsettled = true
            covered = isCovered
            return
        }
        if let move, !move.provisional, let from = position {
            let destination = CGRect(origin: move.to, size: settings.size)
            // Where no place cleared the words, where he was going was the least covered one and
            // never a gap: it stands while it is a place at all, and the settle after the glide
            // decides again. A gap the glass kept his reach alone for is judged by that margin.
            let stands = MascotRoost.holds(field, frame: destination, clearance: settings.clearance,
                                           glass: fallbackClearance, reach: settings.reach)
                || (decision?.choice?.clears == false
                    && MascotRoost.admits(field, frame: destination, clearance: fallbackClearance, reach: settings.reach))
            if !stands
                || field.crossesOffLimits(from: from, to: move.to, size: settings.size, reach: settings.reach) {
                self.move = nil
                decide(glide: true, standing: false, scrunched: true)
                // A new roost within his clearance of where he was going is the same swim carried
                // on, since the words he goes between moved and not his mind; so is any new roost
                // while the words are still on the move that set him going (`braced`), so a drag
                // is a swim that bends rather than a swim after a swim. Neither is counted as
                // another, and each is bent from where he is to where it now ends.
                if let next = self.move, braced || hypot(next.to.x - move.to.x, next.to.y - move.to.y) <= settings.clearance {
                    var kept = move
                    kept.retarget(next.to, from: from)
                    self.move = kept
                    moves -= 1
                }
                // The geometry may still be moving: the settled decision follows as ever.
                unsettled = true
                covered = isCovered
            }
        }
        // Something has started to move — the words scrolling, the keyboard or the pane — or a word
        // has reached him: standing still, he balls up for a swim before anyone knows where to. A
        // reply growing a line far from him is neither.
        if let previous, drift != 0 || field.keyboard != previous.keyboard || field.pane != previous.pane {
            brace(covered: false)
        } else if covered {
            brace(covered: true)
        }
    }

    /// He balls up, if he may: roaming, standing somewhere with nothing under way, and not on a
    /// geometry a ball has just found no better place on. A word over him with nothing else moving
    /// is no reason to where no place cleared the words and he stands covered by choice: the
    /// settle decides that, as it does for a Topo standing clear.
    private mutating func brace(covered: Bool) {
        guard ball == nil, move == nil, !braced, !riding, !dragging, !waiting, !settings.reduceMotion,
              settings.placement == .roam, position != nil, let field, field != stuck else { return }
        if covered, decision?.choice?.clears == false { return }
        ball = now
        braced = true
    }

    /// Whether the transcript is still to be read. While it is, every decision is nowhere; once it
    /// has been, the geometry counts as changed then, so his first decision where to stand is a
    /// settle after the read.
    mutating func wait(_ waiting: Bool, at time: Double) {
        guard waiting != self.waiting else { return }
        now = max(now, time)
        self.waiting = waiting
        if waiting { ball = nil }
        changed = now
        unsettled = true
        // A placed Topo is nowhere while the transcript is to be read, as a roaming one is.
        if waiting, settings.placement != .roam, !dragging {
            roost = .none
            position = nil
            move = nil
        }
    }

    /// The settings, which a look or Reduce Motion can change. Reduce Motion coming on ends a glide
    /// at its destination at once. A new size or clearance is a new answer to where he may stand,
    /// so it is decided at once, with no glide, whether he is standing or gliding: a glide under
    /// the old values goes to a roost the new ones may refuse — a larger picture across the well,
    /// a clearance a turn is inside — and he is never drawn at a size no roost was decided for.
    mutating func use(_ settings: Settings) {
        guard settings != self.settings else { return }
        let reroost = settings.size != self.settings.size || settings.clearance != self.settings.clearance
            || settings.reach != self.settings.reach
        let switched = !settings.samePlace(as: self.settings)
        let called = settings.sliding && !self.settings.sliding, released = !settings.sliding && self.settings.sliding
        if called { calledFrom = self.settings.placement == .roam ? move?.to ?? position : nil }
        // Called before he had a place, home is where a first place is looked for from.
        let home = released ? calledFrom ?? field.map { MascotRoost.home($0, size: settings.size, reach: settings.reach) } : nil
        if !settings.sliding { calledFrom = nil }
        self.settings = settings
        if settings.reduceMotion {
            ball = nil
            if let move {
                position = move.to
                self.move = nil
            }
        }
        // Held by a finger, he is where it has him; what it lets go of is decided then.
        if dragging { return }
        // A new policy, or a new pin, is a swim from where he stands to where it puts him, in a
        // hurry, as a roost change is; from a pin to roaming, a roost is decided
        // from where he stands, and from the model slider, the one nearest where it called him
        // from, where he hangs under the bar being nowhere he is left. A new size or clearance under a placed policy places him at once, as it does
        // when he roams. Not yet placed, he is placed at the settle.
        if settings.placement != .roam, switched || reroost {
            guard position != nil else {
                changed = now
                unsettled = true
                return
            }
            ball = nil
            perch(reroost ? .atOnce : .switched)
            return
        }
        if switched, position != nil {
            let cut = move != nil
            move = nil
            ball = nil
            decide(glide: !reroost, standing: !cut && !released, toward: home, hurried: true, scrunched: cut)
            leaving = move != nil
            unsettled = true
            covered = isCovered
            return
        }
        if reroost, position != nil {
            let cut = move != nil
            move = nil
            ball = nil
            decide(glide: false, standing: !cut)
        } else if reroost || switched {
            // Not drawn: the new size may fit where the old did not, decided once it settles.
            changed = now
            unsettled = true
        }
        covered = isCovered
    }

    /// The clock at `time`: the swim moved on, whether he is covered judged where he now is, and
    /// the roost decided if the geometry has been quiet long enough.
    mutating func advance(to time: Double) {
        let dt = max(time - advanced, 0)
        advanced = max(advanced, time)
        now = max(now, time)
        if dt > 0 {
            // The words' speed is the drift since the last tick over the tick's time, since every
            // geometry between two ticks is reported at one time.
            if drifting != 0 { velocity += (drifting / CGFloat(dt) - velocity) * 0.5 }
            drifting = 0
        }
        if var move {
            move.swim.elapsed += dt
            position = move.point
            if move.done {
                position = move.to
                self.move = nil
                leaving = false
            } else {
                self.move = move
            }
        }
        covered = isCovered
        // A held Topo has nothing to decide on the clock, and a placed one only his first place:
        // once the transcript has been read and the geometry has held still for a settle, where
        // he is put at once, with no glide, since there is nowhere to glide from.
        if dragging {
            unsettled = false
            return
        }
        if settings.placement != .roam {
            // Nothing to decide — placed already, the transcript still to be read, or no geometry
            // yet — asks nothing of the clock: the read (`wait`) and the next geometry (`observe`)
            // ask again.
            guard unsettled, position == nil, !waiting, field != nil else {
                unsettled = false
                return
            }
            if now - changed >= settings.settle { perch(.atOnce) }
            return
        }
        // A code block the voice has reached, once the geometry has held still for a settle — the
        // scroll that brought it into view over — is where he goes, whatever he was doing.
        if visitDue, now - changed >= settings.settle, let beside = field?.beside {
            visit(beside)
            covered = isCovered
            return
        }
        if braced, ball == nil, now - changed > Self.quietFor { braced = false }
        // A guess is put right once the words have been quiet, or once they have gone as far as it
        // carried them, whichever is first: from then on the shot is aimed at the real geometry.
        if let move, move.provisional, now - changed > Self.quietFor || now >= move.guessed {
            correct(move)
            covered = isCovered
            return
        }
        if ball != nil {
            held()
            covered = isCovered
            if ball != nil || move != nil { return }
        }
        if covered, move == nil {
            brace(covered: true)
            if ball != nil { return }
        }
        guard unsettled, move == nil else { return }
        let quiet = now - changed
        // A frame's quiet is a tick with no geometry since the one before, which the display
        // link's timestamps and the clock's sums put a hair either side of the interval. Standing
        // where no place cleared the words he is covered by choice, and waits for the settle like
        // a Topo standing clear: a frame's quiet would weigh the lattice again on nearly every
        // frame of a reply that grows under him.
        let fallback = decision?.choice?.clears == false
        guard quiet >= settings.settle || (covered && !fallback && quiet >= frame * 0.75) else { return }
        if quiet >= settings.settle { heading = 0 }
        decide(glide: true)
        covered = isCovered
    }

    /// The words moved `drift` points down the screen. Where a glide is going is a gap between
    /// words, so it moves with them and is still a gap on the next frame, and a decision taken
    /// while the transcript scrolls is one decision and not one a frame; a Topo riding the words
    /// moves with them, glide and all, as far as the edge of his room (`MascotField.room`) and no
    /// further. Answers whether the ride reached that edge, which is where it ends.
    private mutating func follow(_ drift: CGFloat, in field: MascotField) -> Bool {
        // Until the moment a guess carried the words to, their drift is in its aim already.
        if let move, move.provisional, now < move.guessed { return false }
        if riding, let at = position {
            let room = field.room(settings.reach)
            let lowest = max(room.maxY - settings.size.height, room.minY)
            let y = min(max(at.y + drift, room.minY), lowest)
            let applied = y - at.y
            position = CGPoint(x: at.x, y: y)
            if var move {
                move.from.y += applied
                move.to.y += applied
                self.move = move
            }
            if let frame = roost.frame { roost = .gap(frame.offsetBy(dx: 0, dy: applied)) }
            return abs(applied - drift) > MascotRoost.epsilon
        } else if var move {
            move.to.y += drift
            self.move = move
            if let frame = roost.frame { roost = .gap(frame.offsetBy(dx: 0, dy: drift)) }
        }
        return false
    }

    /// The ball, a tick on: `scrunchMin` into it he shoots for the place the geometry still to come
    /// leaves him, if anything is coming for him there — provisional while the words still move —
    /// or, with nothing coming and the geometry quiet or the ball held `holdFor`, unscrunches. A
    /// geometry with no better place than where he is leaves him there, and he does not ball up
    /// again until it changes.
    private mutating func held() {
        guard let ball, let field, let picture else {
            self.ball = nil
            return
        }
        let held = now - ball, quiet = now - changed
        let settled = quiet > Self.quietFor || held > Self.holdFor
        guard held > Self.scrunchMin else { return }
        let fresh = now - drifted < Self.freshFor
        let guessed = !settled && fresh && velocity != 0
        let ahead = !guessed ? field
            : field.ahead(by: min(max(velocity * CGFloat(Self.lookahead), -Self.lookaheadLimit), Self.lookaheadLimit))
        guard isCovered || ahead.covers(picture, reach: settings.reach) else {
            if settled { self.ball = nil }
            return
        }
        self.ball = nil
        let decided = decision
        let made = MascotRoost.decide(ahead, size: settings.size, clearance: settings.clearance, reach: settings.reach,
                                      from: picture.origin)
        // A guess with no place in it is no reason to go anywhere: the real geometry decides, at the settle.
        guard made.roost.frame != nil else {
            stuck = field
            return
        }
        let moves = self.moves
        // Aimed at the geometry as it is, the shot is a decision like any other, carried by the
        // words; aimed at a guess, it is provisional until the real one is quiet.
        decide(glide: true, on: guessed ? ahead : nil, hurried: true, scrunched: true)
        if self.moves > moves, var move {
            move.provisional = guessed
            move.guessed = now + Self.lookahead
            self.move = move
        } else {
            stuck = field
            if decision == nil { decision = decided }
        }
    }

    /// A provisional shot put right once the words have stopped or gone as far as its guess carried
    /// them: the place nearest where it was going on the real geometry, riding the words where a
    /// word displaces him; the shot bends to it, or, once the words are quiet and it is more than
    /// `correction` off, he kicks toward it from where he is.
    private mutating func correct(_ move: Move) {
        var kept = move
        kept.provisional = false
        self.move = nil
        let moves = self.moves
        decide(glide: true, standing: false, toward: move.to, hurried: true, scrunched: true, displaced: true)
        guard let next = self.move, self.moves > moves else {
            // The place is within his clearance of where he is: the shot bends to end there rather
            // than stopping him mid-stroke. With no place at all, decide left him nowhere.
            if let here = position, let end = roost.frame?.origin, hypot(end.x - here.x, end.y - here.y) > MascotRoost.epsilon {
                kept.retarget(end, from: here)
                self.move = kept
            }
            return
        }
        // While the words still move, the shot bends however far off it was, a swim that turns
        // rather than one after another; once they are quiet, one that far off is a kick.
        let moving = now - changed <= Self.quietFor
        if moving || hypot(next.to.x - move.to.x, next.to.y - move.to.y) <= Self.correction, let here = position {
            kept.retarget(next.to, from: here)
            self.move = kept
            self.moves = moves
        }
    }

    /// `standing` is false for a glide cut short, where he is is only somewhere he was passing,
    /// and nothing holds him there.
    /// With `toward`, the place decided is the one nearest it rather than nearest where he stands:
    /// the way home from the model slider, and a provisional shot put right. With `on`, it is
    /// decided on that geometry and not the one he stands in: the one still to come. The swim is in
    /// a hurry where `hurried` says or anything is over him, and starts at the shot where
    /// `scrunched` says he is already a ball.
    private mutating func decide(glide: Bool, standing: Bool = true, toward: CGPoint? = nil, on ahead: MascotField? = nil,
                                 hurried: Bool = false, scrunched: Bool = false, displaced: Bool = false) {
        unsettled = false
        riding = false
        ball = nil
        guard let field = ahead ?? self.field else { return }
        // Displaced by a word, he aims for its far side from where it is going — below a word
        // moving up the screen, above one moving down — so it passes over him once rather than
        // pushing him ahead of it; below a word that is not moving. The nearest gap to that aim
        // is where he goes, so with no room there he goes to its near side instead.
        let margin = settings.clearance.isFinite ? max(settings.clearance, 0) : 0
        var aim = toward ?? position
        var displacer: CGRect?
        if toward == nil || displaced, let picture, let word = field.displacer(of: picture, clearance: margin) {
            displacer = word
            if toward == nil { aim = heading > 0
                ? CGPoint(x: picture.minX, y: word.minY - margin - settings.size.height)
                : CGPoint(x: picture.minX, y: word.maxY + margin) }
        }
        if waiting {
            decision = nil
        } else {
            let made = MascotRoost.decide(field, size: settings.size, clearance: settings.clearance,
                                          reach: settings.reach, from: aim)
            decision = made
            decisions += 1
            #if DEBUG
            MascotTrace.shared?.decided(made, at: now)
            #endif
        }
        let next = decision?.roost ?? .none
        guard let to = next.frame?.origin else {
            roost = .none
            position = nil
            move = nil
            return
        }
        guard let from = position else {
            roost = next
            face(field)
            position = to
            return
        }
        // Where no place clears, where he stands — not where a glide was cut short — is kept while
        // it is a place at all and the one chosen uncovers no more than `fallbackGain` of his box
        // beyond it: least-covered places a hair apart would otherwise have him gliding with every
        // line that grows.
        if standing, let choice = decision?.choice, !choice.clears {
            let here = CGRect(origin: from, size: settings.size)
            if MascotRoost.admits(field, frame: here, clearance: fallbackClearance, reach: settings.reach),
               MascotRoost.cost(of: here, words: field.words) - choice.cost
                <= settings.size.width * settings.size.height * MascotRoost.fallbackGain {
                roost = .gap(here)
                face(field)
                return
            }
        }
        // Within his own room of where he stands is where he stands — where that is a roost as it
        // stands; one that is not moves however short the move.
        if hypot(to.x - from.x, to.y - from.y) <= settings.clearance,
           MascotRoost.holds(field, frame: CGRect(origin: from, size: settings.size), clearance: settings.clearance,
                             reach: settings.reach) {
            // Where he stands is his roost, which a glide cut short leaves somewhere else.
            roost = .gap(CGRect(origin: from, size: settings.size))
            face(field)
            return
        }
        roost = next
        // On the side of the word it is moving toward, he goes with the words until they stop (a
        // shot at the geometry still to come from the moment its guess carried them to).
        if let displacer, heading != 0 {
            riding = heading < 0 ? to.y + settings.size.height <= displacer.minY + MascotRoost.epsilon
                                 : to.y >= displacer.maxY - MascotRoost.epsilon
        }
        face(field)
        let distance = hypot(to.x - from.x, to.y - from.y)
        if !glide || settings.reduceMotion || distance == 0 {
            position = to
            return
        }
        move = Move(from: from, to: to, stride: settings.stride,
                    pace: hurried || isCovered ? Double(max(settings.hurry, 1)) : 1, scrunched: scrunched)
        moves += 1
    }

    /// Goes to stand beside a code block the voice has reached (`MascotRoost.beside`): one glide
    /// from where he is, turning any glide under way, or a placement under Reduce Motion or from
    /// nowhere. With no place at all he stays where he is and the last decision stands. The decision is the roam's last, as any
    /// other is, and the settle after the next geometry change decides from where it left him.
    private mutating func visit(_ beside: MascotField.Beside) {
        visited = beside.serial
        unsettled = false
        riding = false
        ball = nil
        heading = 0
        guard let field else { return }
        let made = MascotRoost.beside(beside.frame, in: field, size: settings.size, clearance: settings.clearance,
                                      reach: settings.reach)
        guard let to = made.roost.frame?.origin else { return }
        decision = made
        decisions += 1
        #if DEBUG
        MascotTrace.shared?.decided(made, at: now)
        #endif
        roost = made.roost
        face(field)
        guard let from = position else {
            position = to
            move = nil
            return
        }
        glide(from: from, to: to, hurried: false, scrunched: move != nil)
    }

    /// Why a placed Topo is being put somewhere: his first place, or a new size or clearance, is a
    /// placement (`atOnce`); a new policy or pin is a swim (`switched`); the keyboard coming or
    /// going under a pin is a swim, hurried both ways (`keyboard`); any other geometry moves him
    /// with it at once, or bends a swim under way toward where he now goes (`geometry`).
    enum Arrival: Equatable, Sendable { case atOnce, switched, keyboard, geometry }

    /// Where the look places him, when it does: the glass or the pin, from the geometry as it is,
    /// arriving as `arrival` says. On the glass he rides the pane, placed at once wherever it goes
    /// but for a new policy, which is the one glide. At a pin, the keyboard coming up over him
    /// sends him clear of it and its going sends him back to the pin, each a hurried swim; the pin
    /// itself is the look's and nothing here writes it. A new policy's swim is hurried. A swim under
    /// way is bent toward where he now goes, at its own pace; on the short glass it ends where he
    /// goes. He faces the
    /// half of the transcript his box's centre is in, as he does roaming. With no pane to stand on,
    /// or no transcript to be pinned in, he stands nowhere and is not drawn.
    private mutating func perch(_ arrival: Arrival) {
        unsettled = false
        riding = false
        heading = 0
        covered = false
        // Placed, he stands where the look puts him and no decision says why.
        decision = nil
        guard let field, let target = perchFrame(field) else {
            roost = .none
            position = nil
            move = nil
            return
        }
        roost = settings.placement == .glass ? .glass(target) : .pinned(target)
        face(field)
        let to = target.origin
        // On the short glass he is placed, glide or no: a glide there crosses the well and ends
        // under the keyboard's top edge on its way.
        let shortGlass = settings.placement == .glass && field.keyboard != nil
        guard let from = position, arrival != .atOnce, !shortGlass else {
            position = to
            move = nil
            return
        }
        if arrival == .switched {
            glide(from: from, to: to, hurried: true, scrunched: move != nil)
        } else if var move {
            guard hypot(move.to.x - to.x, move.to.y - to.y) > MascotRoost.epsilon else { return }
            // The same swim, bent to where he now goes: not another.
            move.retarget(to, from: from)
            self.move = move
        } else if hypot(to.x - from.x, to.y - from.y) <= MascotRoost.epsilon {
            // Where he is, to a rounding: a pin read back from the place a drag left him. His roost
            // is where he stands, so the two are the same frame.
            roost = settings.placement == .glass ? .glass(CGRect(origin: from, size: settings.size))
                : .pinned(CGRect(origin: from, size: settings.size))
        } else if arrival == .keyboard, settings.placement == .pinned {
            glide(from: from, to: to, hurried: true)
        } else {
            position = to
        }
    }

    /// Where the look puts his box now, for a placed policy.
    private func perchFrame(_ field: MascotField) -> CGRect? {
        switch settings.placement {
        case .roam:
            return nil
        case .glass:
            return MascotPerch.glass(field, size: settings.size, inset: settings.perch, reach: settings.reach)
        case .pinned:
            if settings.sliding, let under = MascotPerch.under(field, size: settings.size, reach: settings.reach) { return under }
            return MascotPerch.pinned(settings.pin, in: resting ?? field.pinFrame, keyboard: field.keyboard,
                                      size: settings.size, reach: settings.reach, clearance: settings.clearance)
        }
    }

    /// One swim from `from` to `to`, in a hurry or at the cruise, starting at the shot where he is
    /// already a ball; under Reduce Motion, or for no distance at all, a placement.
    private mutating func glide(from: CGPoint, to: CGPoint, hurried: Bool, scrunched: Bool = false) {
        let distance = hypot(to.x - from.x, to.y - from.y)
        guard !settings.reduceMotion, distance > MascotRoost.epsilon else {
            position = to
            move = nil
            return
        }
        move = Move(from: from, to: to, stride: settings.stride, pace: hurried ? Double(max(settings.hurry, 1)) : 1,
                    scrunched: scrunched)
        moves += 1
    }

    // MARK: A drag

    /// Whether a press at `point` is on him: on his box, drawn, and not on the well or the way back
    /// to the newest turn, which are the microphone's and the transcript's whatever is drawn over
    /// them. Under the model slider he is not to be had at all:
    /// a drop there would pin him where the slider put him.
    func grabbable(at point: CGPoint) -> Bool {
        guard !settings.sliding else { return false }
        guard let picture, picture.contains(point) else { return false }
        if let well = field?.well, well.contains(point) { return false }
        if let jump = field?.jump, jump.contains(point) { return false }
        return true
    }

    /// A finger has him: whatever he was doing stops where he is, and he goes where it takes him.
    /// Nothing happens where he is not drawn.
    @discardableResult
    mutating func grab() -> Bool {
        guard position != nil, !dragging else { return false }
        dragging = true
        drags += 1
        pickedUp = position
        move = nil
        ball = nil
        riding = false
        unsettled = false
        covered = false
        return true
    }

    /// The finger has moved his box's origin to `origin`: he is drawn there, at his size, as far as
    /// the transcript's frame carried to the pane's foot with the keyboard down lets his reach go —
    /// the place he would be pinned at if it let go now.
    mutating func drag(to origin: CGPoint) {
        guard dragging, let field, origin.x.isFinite, origin.y.isFinite else { return }
        let frame = MascotPerch.inside(CGRect(origin: origin, size: settings.size), resting ?? field.pinFrame,
                                       reach: settings.reach)
        position = frame.origin
        roost = .pinned(frame)
        face(field)
    }

    /// The finger has let go: he is pinned where he is, as a fraction of the transcript's frame
    /// carried to the pane's foot with the keyboard down, which is answered for the look to keep.
    /// From here the roam is the pinned policy at that pin, so nothing moves him before the look
    /// catches up; with the keyboard up, it lifts him clear of it. A press that let go where it
    /// picked him up moved him nowhere and pins nothing: it ends as a cancelled one does, and a
    /// pin kept at the frame's very edge is not rewritten to where the edge held him.
    mutating func drop() -> CGPoint? {
        guard dragging else { return nil }
        if let from = pickedUp, let at = position, hypot(at.x - from.x, at.y - from.y) <= MascotRoost.epsilon {
            cancelDrag()
            return nil
        }
        dragging = false
        guard let picture, let field else { return nil }
        let pin = MascotPerch.pin(of: picture, in: resting ?? field.pinFrame)
        settings.placement = .pinned
        settings.pin = pin
        // Where he was let go is the pin, to a rounding, unless the keyboard is up over it.
        perch(.keyboard)
        return pin
    }

    /// The press was cancelled — a call, an alert, the system taking the touch — rather than let
    /// go: nothing is pinned, and he goes back to where his policy puts him with a hurried swim,
    /// or, roaming, to a roost decided from where the finger left him.
    mutating func cancelDrag() {
        guard dragging else { return }
        dragging = false
        if settings.placement != .roam {
            perch(.switched)
        } else {
            move = nil
            decide(glide: true, hurried: true)
            covered = isCovered
        }
    }

    /// The facing for the roost just decided: which half of the transcript its centre is in.
    private mutating func face(_ field: MascotField) {
        guard let frame = roost.frame else { return }
        facing = MascotFacing.of(centreX: frame.midX, midlineX: field.visible.midX)
    }
}
#endif
