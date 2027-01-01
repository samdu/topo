#if os(iOS)
import QuartzCore
import SwiftUI
import TopoMascot
import UIKit

/// The engine run a frame at a time, and only while he can be seen. It holds the engine, the one
/// buffer it draws into and the picture made from it; what calls `tick` is the canvas's display
/// link, which runs exactly while `conditions.animates` does.
///
/// Drawn on the main thread: the port measured 3.2–4.5 ms a frame there, live at 60 Hz on an
/// iPhone 15 Pro (experiments `topo-mascot-swift`), and this draws at 24 a second, 12 once he has
/// rested. A debug build
/// prints what the frames here cost, every `reportEvery` of them, as `[topo-debug] mascot: …`.
@MainActor
final class MascotDriver {
    /// What decides whether he is drawn.
    struct Conditions: Equatable, Sendable {
        /// The scene is in front: not backgrounded, not behind the lock, not inactive.
        var active = false
        /// The canvas is in a window.
        var onScreen = false
        /// How opaque he is drawn: the microphone's hold fades him with the glass's flanks, to
        /// `composer.flank.heldOpacity`. Any opacity above zero is him seen, so frames go on;
        /// at zero there is nothing to draw, and they stop.
        var opacity = 1.0
        /// A sheet is over the chat.
        var covered = false
        /// Reduce Motion: he is held still in his idle pose.
        var reduceMotion = false
        /// He stands nowhere (`MascotRoam.hidden`): nothing of him is drawn.
        var hidden = false

        /// The chat is in front of the person with him on it, whether or not he stands anywhere:
        /// what his going from roost to roost needs, since a roost is decided from nowhere too.
        var present: Bool { active && onScreen && opacity > 0 && !covered }
        var visible: Bool { present && !hidden }
        /// Frames run: he is seen and may move.
        var animates: Bool { visible && !reduceMotion }
        /// One still frame, drawn once per state: he is seen and may not move.
        var still: Bool { visible && reduceMotion }
    }

    var conditions = Conditions() { didSet { if conditions != oldValue { holdStill() } } }
    /// What the engine is handed.
    var input = TopoInput() { didSet { holdStill() } }
    /// Told every picture drawn, and how far along the shelf he is.
    var onFrame: ((CGImage, Double) -> Void)?

    /// Every frame the engine has drawn, moving or still.
    private(set) var frames = 0
    private(set) var image: CGImage?

    private let engine = Topo()
    private var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
    /// What the still frame on the canvas was drawn for, so Reduce Motion draws once per picture
    /// rather than once per input.
    private var stillFor: Still?

    /// What of the input the still is drawn differently for, as the engine reads it: the head the
    /// model picks (`levelForModel`, by family, so two ids of one model are one head), the band
    /// the tokens fall in (`loadForTokens`), the facing, which mirrors the whole picture (any
    /// word but `right` is `left`, as the engine reads it), and the sign's words, which he holds
    /// up in the still. Tokens moving within a band, a pose or the stroll's corner change nothing
    /// of the still, and `MascotState` sets
    /// nothing else it is drawn with: style, shading and relief are left at the engine's own.
    struct Still: Equatable {
        var level: Double
        var load: Load
        var facing: String
        /// The words on the sign he holds up in the still, if any.
        var sign: String?

        init(_ input: TopoInput) {
            let rest = Self.rest
            level = input.model.flatMap { $0.isEmpty ? nil : levelForModel($0) } ?? input.level ?? rest.level
            load = input.tokens.map(loadForTokens) ?? input.load.flatMap(Load.init(rawValue:)) ?? rest.load
            facing = input.facing.map { $0 == "right" ? "right" : "left" } ?? rest.facing
            sign = input.sign
        }

        /// A fresh engine's, which is what the still starts from and keeps where the input is silent.
        private static let rest = Topo().state
    }

    /// The engine moved on `steps` thirtieths of a second and nothing drawn: a picture whose first
    /// frame is already the pose settled, as a sign wants to be readable from the start.
    func settle(_ steps: Int) {
        for _ in 0..<steps { engine.update(1.0 / 30, input) }
    }

    /// One frame, `dt` seconds after the last: the engine moved on and drawn, if he animates.
    func tick(_ dt: Double) {
        guard conditions.animates else { return }
        stillFor = nil
        let start = CACurrentMediaTime()
        engine.update(dt, input)
        engine.draw(&rgba)
        publish(x: engine.x)
        #if DEBUG
        // The whole frame: the engine, the picture made from its buffer and its hand-off to the
        // layer, since all three are the main thread's.
        measure(CACurrentMediaTime() - start)
        #endif
    }

    /// Under Reduce Motion he is the idle pose, settled, at home, or holding up the sign he is
    /// handed: a fresh engine walked to where
    /// the pose has landed and drawn once, with the model, the load and the facing of the state.
    ///
    /// 2.9 s at a thirtieth is past the pose's settle (the sheet settles in 2.2) and before the
    /// engine's first glance (3 s) and its second blink (at least 2.5 s after the first at 2 s):
    /// a still of the engine's own face at rest, with no eye half shut.
    private func holdStill() {
        let key = Still(input)
        guard conditions.still, stillFor != key else { return }
        stillFor = key
        let still = Topo(random: { 0.5 })
        // A sign is words for the person to read, so the still holds it up; otherwise he is idle.
        var idle = input
        if idle.sign == nil { idle.activity = "idle" } else { idle.activity = "sign" }
        for _ in 0..<Self.stillSteps { still.update(1.0 / 30, idle) }
        still.draw(&rgba)
        publish(x: 0)
    }

    static let stillSteps = 87

    private func publish(x: Double) {
        frames += 1
        guard let image = Self.picture(rgba) else { return }
        self.image = image
        onFrame?(image, x)
    }

    private static let space = CGColorSpaceCreateDeviceRGB()

    /// What the engine drew into `rgba`, whole.
    static func picture(_ rgba: [UInt8]) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(width: Topo.width, height: Topo.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Topo.width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    #if DEBUG
    static let reportEvery = 300
    private var spent: [Double] = []

    /// What the frames cost where they run: the mean, the 95th percentile and the worst of the
    /// last `reportEvery`, in milliseconds, the whole frame: update, draw, picture and layer.
    private func measure(_ seconds: Double) {
        spent.append(seconds * 1000)
        guard spent.count >= Self.reportEvery else { return }
        DebugRun.say(Self.frameLine(spent, activity: input.activity ?? "idle", facing: engine.facing))
        spent.removeAll(keepingCapacity: true)
    }

    /// The line a debug build prints for `spent`, a run of frame times in milliseconds: how many,
    /// the pose, the facing in force (which lags the facing asked for until he is home), and the
    /// mean, the 95th percentile and the worst.
    static func frameLine(_ spent: [Double], activity: String, facing: String) -> String {
        let sorted = spent.sorted(), n = sorted.count
        guard n > 0 else { return "mascot: 0 frames, \(activity), facing \(facing)" }
        return String(format: "mascot: %d frames, %@, facing %@, mean %.2f ms, p95 %.2f ms, max %.2f ms",
                      n, activity, facing, sorted.reduce(0, +) / Double(n), sorted[n * 95 / 100], sorted[n - 1])
    }

    /// The facing in force, as the engine draws it now.
    var facingInForce: String { engine.facing }
    #endif
}

/// The view he is drawn in, laid over the whole of the chat: one layer holding the engine's
/// whole picture, magnified nearest-neighbour and put so that the part he takes up at rest
/// (`MascotSprite.box`) is where his roam says he is; what a pose draws past that box is drawn
/// over whatever is there, except on the glass, where he is drawn inside the trailing flank. The view
/// itself takes no touch and is nothing to accessibility, so everything under it is found and
/// pressed exactly as it would be without him.
///
/// What he takes is a long press on his box, less the well's frame, and the drag that follows it
/// (`grab`, a `UILongPressGestureRecognizer` on the window, since the canvas is laid over the chat
/// and not in it): the finger moves him, and letting go pins him there (`onPin`). A long press, so
/// a scroll that starts on him moves off before it fires and scrolls; a tap on him fires nothing
/// and is whatever is under him's. The well is never his: a touch on it is not handed to the
/// recognizer at all, so the microphone's own gesture has it whatever is drawn over it.
@MainActor
final class MascotCanvas: UIView, UIGestureRecognizerDelegate {
    let driver = MascotDriver()
    /// What the picture is drawn inside: the whole canvas, or on the glass the trailing flank.
    private let stage = CALayer()
    private let sprite = CALayer()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    /// What a frame lasts while he swims, while he works, while he idles, and once he has rested
    /// `restAfter` seconds (`Look.Mascot.swimInterval`, `workInterval`, `frameInterval`,
    /// `restInterval`, `restAfter`).
    private var swimInterval = Look.Mascot().swimInterval
    private var workInterval = Look.Mascot().workInterval
    private var interval = Look.Mascot().frameInterval
    private var restInterval = Look.Mascot().restInterval
    private var restAfter = Look.Mascot().restAfter
    /// The clock's reading when his rest began — idle, not swimming, no finger on him — and nil
    /// while he does anything. The clock stops with the link, so a rest goes on across his being
    /// hidden and he is not woken to the look's rate by coming back.
    private var restingSince: Double?
    /// What a frame lasts now: `swimInterval` while he swims or rights himself after a swim, `workInterval` while he wears a pose
    /// of a turn's, `restInterval` once he has rested `restAfter`, `interval` otherwise.
    private(set) var cadence = Look.Mascot().frameInterval
    /// Which way his picture is turned: his head leads where he swims.
    private(set) var lean = MascotLean()
    /// Where his arms trailed in his own picture as his last swim ended, from where they come in
    /// to straight behind him (90°) while he rights himself after it.
    private var lastTrail: Double?
    /// What he stands for, before the swim is put on him.
    private var input = TopoInput()
    /// What decides whether he is drawn, as SwiftUI tells it: the roam says whether he stands anywhere.
    private var told = MascotDriver.Conditions()
    private(set) var roam: MascotRoam?
    /// How long the canvas has been ticking: the roam's clock, which stops with the link, so a
    /// glide the chat going behind a sheet interrupts carries on from where it was.
    private(set) var clock = 0.0
    /// Told each time what he stands in, whether he stands anywhere or how many glides he has begun
    /// changes. A debug build hands it to the chat's report.
    var onReport: ((MascotRoam.Report) -> Void)?
    private var reported: MascotRoam.Report?
    /// The overlay of his field is drawn: turning it on reports again, so it has something to
    /// draw with him standing still.
    var fieldShown = false { didSet { if fieldShown != oldValue { reported = nil } } }
    /// Told the facing each roost decides (`MascotRoam.facing`) when it is not the one last told,
    /// which is how it reaches `Mascot.facing` and so the engine: at the decision, not per frame.
    var onFace: ((MascotFacing) -> Void)?
    private var faced: MascotFacing?
    /// Told the pin a drag let go of him at, as fractions of the transcript's frame carried to
    /// the pane's foot with the keyboard down, for this device's override to keep (`Tuning.pin(at:)`).
    var onPin: ((CGPoint) -> Void)?
    /// The press that picks him up. It lives on the window, where it sees the touches that start
    /// on his box, which land on whatever is under him.
    private(set) lazy var grab: UILongPressGestureRecognizer = {
        let grab = UILongPressGestureRecognizer(target: self, action: #selector(grabbed(_:)))
        grab.minimumPressDuration = Self.holdToGrab
        grab.allowableMovement = Self.grabSlop
        grab.cancelsTouchesInView = true
        grab.delegate = self
        return grab
    }()
    /// Where the finger took his box from, as the offset of the box's origin from it.
    private var held: CGSize = .zero
    /// The view SwiftUI places on the pane for him to stand in while he is on the glass
    /// (`MascotGlassStage`), found through the port they share.
    var glass: MascotGlassPort? {
        didSet { if glass !== oldValue { glass?.canvas = self } }
    }

    /// How long a press on him has to be still before it picks him up: long enough that a tap and
    /// the start of a scroll are over first.
    static let holdToGrab: TimeInterval = 0.5
    /// How far a finger may move before it is a scroll and not a press.
    static let grabSlop: CGFloat = 10

    /// Whether the display link is running, which is whether frames are being asked for.
    var isTicking: Bool { link != nil }
    /// The rate the link is asked for, frames a second, while it runs.
    var frameRate: Float? { link?.preferredFrameRateRange.preferred }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        sprite.magnificationFilter = .nearest
        sprite.minificationFilter = .nearest
        // The layer is moved every frame; an implicit animation would smear what is pixels.
        sprite.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "frame": NSNull(),
                          "opacity": NSNull(), "transform": NSNull(), "anchorPoint": NSNull()]
        sprite.opacity = 0
        stage.masksToBounds = true
        stage.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
        stage.addSublayer(sprite)
        layer.addSublayer(stage)
        driver.onFrame = { [weak self] image, _ in self?.show(image) }
    }

    required init?(coder: NSCoder) { fatalError("made in code") }

    /// Everything the view is told by SwiftUI, applied at once: the geometry is the roam's newest,
    /// and whether he is covered is judged against it before anything is drawn.
    /// `ready` is whether the transcript has been read once: until then he is not drawn.
    func apply(input: TopoInput, field: MascotField?, settings: MascotRoam.Settings, interval: Double,
               swimInterval: Double = Look.Mascot().swimInterval, workInterval: Double = Look.Mascot().workInterval,
               restInterval: Double = Look.Mascot().restInterval, restAfter: Double = Look.Mascot().restAfter,
               ready: Bool = true, conditions: MascotDriver.Conditions) {
        self.input = input
        self.swimInterval = swimInterval
        self.workInterval = workInterval
        self.interval = interval
        self.restInterval = restInterval
        self.restAfter = restAfter
        told = conditions
        var roam = roam ?? MascotRoam(settings, frame: interval)
        roam.use(settings)
        roam.frame = interval
        roam.wait(!ready, at: clock)
        if let field {
            #if DEBUG
            if field != roam.field { MascotTrace.shared?.observed(field, at: clock) }
            #endif
            roam.observe(field, at: clock)
        }
        self.roam = roam
        sync()
    }

    /// His box where the roam has it now, in the canvas: what the roost holds.
    var spriteFrame: CGRect { roam?.picture ?? .zero }
    /// The whole of the engine's picture as the layer draws it, round that box, in the canvas, as
    /// it stands upright: the lean turns it about his pivot inside the reach (`MascotSprite.pivot`).
    var drawnFrame: CGRect {
        let upright = CGRect(x: sprite.position.x - sprite.anchorPoint.x * sprite.bounds.width,
                             y: sprite.position.y - sprite.anchorPoint.y * sprite.bounds.height,
                             width: sprite.bounds.width, height: sprite.bounds.height)
        guard let parent = sprite.superlayer else { return upright }
        return parent.convert(upright, to: layer)
    }
    /// Whether he is drawn in the glass's stage rather than over the chat.
    var onGlassStage: Bool { sprite.superlayer != nil && sprite.superlayer === glass?.view?.layer }
    /// Whether he is being drawn at all.
    var showing: Bool { sprite.opacity > 0 }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        grab.view?.removeGestureRecognizer(grab)
        newWindow?.addGestureRecognizer(grab)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sync()
    }

    /// Drawn again as things stand: the glass's stage has come or gone.
    func resync() { sync() }

    // MARK: Picking him up

    /// A touch is handed to the press only where he can be picked up: drawn, in front, with no
    /// sheet over the chat, on his box and off the well.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        grabbable(at: touch.location(in: self))
    }

    /// Whether a press at `point`, in the canvas, would pick him up.
    func grabbable(at point: CGPoint) -> Bool {
        guard driver.conditions.visible, let roam else { return false }
        return roam.grabbable(at: point)
    }

    /// His press waits on nothing, and every other recognizer waits for it to fail before it acts
    /// on a touch it was handed — a turn's own hold, a button — except any pan
    /// (`UIPanGestureRecognizer`, a scroll's among them), which begins on its own movement, and a
    /// finger that moves past the slop ends his press.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer)
    }

    @objc private func grabbed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        switch press.state {
        case .began:
            pickUp(at: point)
        case .changed:
            move(to: point)
        case .ended:
            guard roam?.dragging == true else { return }
            move(to: point)
            var roam = roam
            let pin = roam?.drop()
            self.roam = roam
            sync()
            if let pin { onPin?(pin) }
        case .cancelled, .failed:
            cancel()
        default:
            break
        }
    }

    /// Picked up by a finger at `point`, which keeps the place on him it took him by.
    @discardableResult
    private func pickUp(at point: CGPoint) -> Bool {
        guard var roam, let picture = roam.picture else { return false }
        guard roam.grab() else { return false }
        held = CGSize(width: picture.minX - point.x, height: picture.minY - point.y)
        self.roam = roam
        sync()
        return true
    }

    /// The finger at `point`: his box where it has him.
    func move(to point: CGPoint) {
        guard var roam, roam.dragging else { return }
        roam.drag(to: CGPoint(x: point.x + held.width, y: point.y + held.height))
        self.roam = roam
        sync()
    }

    /// A drag scripted as a test would make one: picked up at `from`, carried to `to`, let go.
    /// Answers the pin, or nil where `from` does not pick him up.
    func drag(from: CGPoint, to: CGPoint) -> CGPoint? {
        guard grabbable(at: from), pickUp(at: from) else { return nil }
        move(to: to)
        guard var dropped = self.roam else { return nil }
        let pin = dropped.drop()
        self.roam = dropped
        sync()
        if let pin { onPin?(pin) }
        return pin
    }

    /// A press scripted as a test would make one, picked up at `from`, carried to `to` and then
    /// cancelled rather than let go. Answers whether it picked him up.
    @discardableResult
    func cancelledDrag(from: CGPoint, to: CGPoint) -> Bool {
        guard grabbable(at: from), pickUp(at: from) else { return false }
        move(to: to)
        cancel()
        return true
    }

    /// The press taken away rather than let go: nothing is pinned, and he goes back.
    private func cancel() {
        guard var roam, roam.dragging else { return }
        roam.cancelDrag()
        self.roam = roam
        sync()
    }

    /// The roam's answer handed to what draws him: the stroke's pose while he swims, his arms
    /// trailing away from the way he goes, and his own activity otherwise, the driver told whether he stands anywhere, the layer put where he is and shown
    /// or not with it, and the link run exactly while something needs it. Nothing over him hides
    /// him: he is drawn above everything in the chat, and only the keyboard is above him.
    private func sync() {
        guard let roam else { return }
        var conditions = told
        conditions.onScreen = window != nil
        conditions.hidden = roam.hidden
        var worn = input
        // Where he is on the screen is the roam's, so the engine's own stroll along its shelf goes
        // nowhere, and a swim is the stroke's pose worn where the roam has him. Holding a sign, he
        // swims holding it, upright: the words stay up for as long as he is handed them.
        worn.corner = 0
        let swimming = roam.swimming && worn.sign == nil
        // Arrived, he tips back upright still in the glide, his arms coming in from where they
        // trailed to straight behind him, and takes up what he was doing once he is upright: no
        // other pose is drawn turned.
        let righting = !swimming && worn.sign == nil && lean.angle != 0
        if swimming, let phase = roam.phase {
            worn.activity = phase.rawValue
            if let course = roam.course { worn.trail = lean.trail(course) }
            lastTrail = worn.trail ?? lastTrail
        } else if righting {
            worn.activity = MascotSwim.Phase.trail.rawValue
            worn.trail = lastTrail
        }
        if driver.input.activity != worn.activity || driver.input.model != worn.model
            || driver.input.tokens != worn.tokens || driver.input.sign != worn.sign || driver.input.corner != 0
            || driver.input.facing != worn.facing || (worn.trail != nil && driver.input.trail != worn.trail) {
            driver.input = worn
        }
        driver.conditions = conditions
        // His rest is the idle pose with no finger on him: a turn, a sign and a swim are each
        // something else. Rested `restAfter` by the clock, his frames come at the rest's rate; a
        // swim brings the swim's on the frame it is seen, a turn's pose the work's, and anything
        // else the look's.
        if worn.activity == "idle", !roam.dragging, !swimming, !righting {
            restingSince = restingSince ?? clock
        } else {
            restingSince = nil
        }
        if swimming || righting {
            cadence = swimInterval
        } else if worn.activity != "idle", worn.sign == nil {
            cadence = workInterval
        } else {
            cadence = restingSince.map { clock - $0 >= restAfter } == true ? max(restInterval, interval) : interval
        }
        if roam.hidden || roam.settings.reduceMotion || worn.sign != nil { lean.reset() }
        reschedule()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // On the glass he is drawn in the stage SwiftUI places from the pane, at the same place in
        // it whatever the pane's height, so he is drawn wherever the pane is drawn, on the
        // keyboard's curve, in the keyboard's own transaction; nothing here animates him.
        if let (view, rect) = glassStage(roam) {
            if sprite.superlayer !== view.layer { view.layer.addSublayer(sprite) }
            stage.frame = bounds
            if let picture = roam.picture {
                place(MascotSprite.drawn(around: picture).offsetBy(dx: -rect.minX, dy: -rect.minY))
            }
        } else {
            if sprite.superlayer !== stage { stage.addSublayer(sprite) }
            stage.frame = clip(roam) ?? bounds
            if let picture = roam.picture {
                place(MascotSprite.drawn(around: picture).offsetBy(dx: -stage.frame.minX, dy: -stage.frame.minY))
            }
        }
        sprite.opacity = roam.hidden ? 0 : 1
        CATransaction.commit()
        if !roam.hidden, roam.facing != faced {
            faced = roam.facing
            onFace?(roam.facing)
        }
        report(roam)
    }

    /// The layer put at `drawn`, his whole picture upright, and turned by the lean about his pivot.
    private func place(_ drawn: CGRect) {
        sprite.setAffineTransform(.identity)
        sprite.anchorPoint = MascotSprite.pivot
        sprite.bounds = CGRect(origin: .zero, size: drawn.size)
        sprite.position = CGPoint(x: drawn.minX + MascotSprite.pivot.x * drawn.width,
                                  y: drawn.minY + MascotSprite.pivot.y * drawn.height)
        sprite.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(lean.angle)))
    }

    /// The glass's stage and where it is in the canvas, while he stands on the glass, not swimming
    /// and not in a finger, and SwiftUI has put the stage in the window.
    private func glassStage(_ roam: MascotRoam) -> (UIView, CGRect)? {
        guard case .glass = roam.roost, !roam.swimming, !roam.dragging, let field = roam.field,
              let view = glass?.view, view.window != nil, view.window === window,
              let rect = MascotPerch.glassStage(field, size: roam.settings.size, inset: roam.settings.perch,
                                                reach: roam.settings.reach) else { return nil }
        return (view, rect)
    }

    /// What he is drawn inside with no glass stage to stand in: on the glass, standing there and
    /// not in a finger, what is above the pane, so no pose is drawn on it; the whole canvas
    /// otherwise.
    private func clip(_ roam: MascotRoam) -> CGRect? {
        guard case .glass = roam.roost, !roam.swimming, !roam.dragging, let field = roam.field,
              let slot = MascotPerch.glassSlot(field)?.intersection(bounds), !slot.isNull else { return nil }
        return slot
    }

    /// Where the picture is drawn, in the canvas, as the layers have it: the whole picture, less
    /// what every clipping layer it is inside cuts off — on the glass, what is on the pane.
    var shownFrame: CGRect {
        var shown = drawnFrame
        var parent = sprite.superlayer
        while let clip = parent, clip !== window?.layer {
            if clip.masksToBounds { shown = shown.intersection(clip.convert(clip.bounds, to: layer)) }
            parent = clip.superlayer
        }
        return shown
    }

    private func report(_ roam: MascotRoam) {
        guard let onReport else { return }
        var now = roam.report
        #if DEBUG
        now.trail = trail
        #endif
        guard now != reported else { return }
        reported = now
        sequence += 1
        recent.append(.init(sequence: sequence, frame: now.frame, pane: now.pane, hidden: now.hidden))
        if recent.count > Self.recentReports { recent.removeFirst(recent.count - Self.recentReports) }
        now.sequence = sequence
        now.recent = recent
        onReport(now)
    }

    /// How many reports the debug report carries back: about twelve seconds of a glide at 24
    /// frames a second.
    private static let recentReports = 200
    private var sequence = 0
    private var recent: [MascotRoam.Report.Glimpse] = []

    private func show(_ image: CGImage) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sprite.contents = image
        CATransaction.commit()
    }

    /// The link runs while he animates, while his roam has a swim or a decision waiting on the
    /// clock, or while he is still righting himself, and not a frame longer: a Topo standing nowhere with nothing to decide asks for nothing.
    /// It asks for `cadence`, and the display gives the nearest rate it has in reach of it.
    private func reschedule() {
        let wanted = driver.conditions.animates
            || (driver.conditions.present && ((roam?.needsTime ?? false) || lean.angle != 0))
        if wanted {
            let fps = Float(1 / cadence)
            if let link {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: fps / 2, maximum: fps, preferred: fps)
                return
            }
            let link = CADisplayLink(target: Tick(self), selector: #selector(Tick.fire(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: fps / 2, maximum: fps, preferred: fps)
            link.add(to: .main, forMode: .common)
            self.link = link
            last = 0
        } else {
            link?.invalidate()
            link = nil
        }
    }

    fileprivate func fire(_ link: CADisplayLink) { fire(at: link.targetTimestamp) }

    /// A display-link callback for the frame shown at `timestamp`: the clock moves on by the real
    /// time since the last one, so the settle, the glide and the engine run at their own pace at
    /// any frame interval. The step is capped at `Self.stepCap(interval:)`, two frames at a slow
    /// rate, room for a timestamp's jitter, so a stall — the main thread held, the app suspended with the link standing — moves
    /// him on by at most that much rather than by the whole of it; and the first callback after
    /// the link is made, which has no last timestamp, moves him one frame.
    func fire(at timestamp: CFTimeInterval) {
        let dt = last == 0 ? cadence : min(max(timestamp - last, 0), Self.stepCap(interval: cadence))
        last = timestamp
        step(dt)
    }

    /// The most one callback moves the clock: two frame intervals, or a tenth of a second where
    /// that is shorter, so a frame or two dropped at 24 a second is still real time.
    static func stepCap(interval: Double) -> Double { max(interval * 2, 0.1) }

    /// One frame, `dt` seconds on: the roam's clock and the engine moved on together.
    func step(_ dt: Double) {
        clock += dt
        #if DEBUG
        sample()
        #endif
        roam?.advance(to: clock)
        #if DEBUG
        if let roam { MascotTrace.shared?.advanced(roam, at: clock) }
        #endif
        // His head leads while he is under way; arrived, or balled with nowhere yet, he rights himself.
        if let roam {
            let swimming = roam.swimming && input.sign == nil
            lean.step(dt, heading: swimming ? roam.course : nil)
            // Righting himself, his arms come in to straight behind him as he comes upright.
            if !swimming, lean.angle != 0, let trail = lastTrail {
                lastTrail = MascotLean.righting(trail, dt)
            }
        }
        sync()
        driver.tick(dt)
    }

    #if DEBUG
    /// While he is on the glass, what the screen shows each frame something is moving: the top of
    /// his whole picture and the keyboard's top edge (the screen's foot where there is none), both
    /// as drawn — the presentation layers, in the screen — each run of moving frames with the still
    /// frame before it and the one after, so a suite can hold that he moves with the pane as the
    /// keyboard carries it, frame by frame, from where he stood to where he stands. A tick that
    /// lands between a move being laid out and Core Animation committing it samples nothing
    /// (`CALayer.awaitsCommit`).
    private(set) var trail: [MascotRoam.Report.Drawn] = []
    private var trailMoving = false
    private var still: MascotRoam.Report.Drawn?

    private func sample() {
        guard let roam, case .glass = roam.roost, let window else { return }
        let keyboard = KeyboardProbe.edge()
        guard !sprite.awaitsCommit, keyboard?.awaitsCommit != true else { return }
        let drawn = sprite.presentation() ?? sprite
        let model = sprite.convert(sprite.bounds, to: nil)
        let shown = drawn.convert(drawn.bounds, to: nil)
        let foot = window.frame.maxY
        let moving = abs(shown.minY - model.minY) > 0.5 || (keyboard.map { abs($0.drawn - $0.model) > 0.5 } ?? false)
        let now = MascotRoam.Report.Drawn(t: clock, top: Double(shown.minY + window.frame.minY),
                                          keyboard: Double(min(keyboard?.drawn ?? foot, foot)), moving: moving)
        defer { if trail.count > 120 { trail.removeFirst(trail.count - 120) } }
        if moving {
            if !trailMoving, let still { trail.append(still) }
            trail.append(now)
        } else if trailMoving {
            trail.append(now)
        }
        trailMoving = moving
        if !moving { still = now }
    }
    #endif

    /// The link holds its target, so the target is this rather than the canvas: a canvas taken
    /// out of the hierarchy is not kept alive by its own clock.
    /// The link is added to the main run loop, so it fires on the main thread.
    @MainActor
    private final class Tick: NSObject {
        weak var canvas: MascotCanvas?
        init(_ canvas: MascotCanvas) { self.canvas = canvas }
        @objc func fire(_ link: CADisplayLink) {
            guard let canvas else { return link.invalidate() }
            canvas.fire(link)
        }
    }
}

extension MascotRoam {
    /// What a debug build reports of him: the roost he stands in or is going to, the frame of his
    /// picture where he is now (`frame`) and at that roost (`to`), which differ only mid-glide,
    /// whether he stands nowhere, is gliding or has anything over him, how many glides he has
    /// begun, and the composer's pane as he read it (`pane`), in the same space, so a suite can
    /// hold where he stands against the glass.
    struct Report: Codable, Equatable, Sendable {
        var roost: String
        var frame: [Double]?
        var to: [Double]?
        var hidden: Bool
        var swimming: Bool
        var covered: Bool
        var moves: Int
        var pane: [Double]?
        /// The policy he is placed by (`Look.Mascot.Placement`), whether a finger has him, how
        /// many drags have begun, and the pin he is placed at, as the roam holds them.
        var placement = "roam"
        var dragging = false
        var drags = 0
        var pin: [Double]?
        /// The well and the transcript's frame as he read them, in the same space.
        var well: [Double]?
        var visible: [Double]?
        /// Counts the reports the canvas has made, one more each time, so a reader polling the
        /// latest can tell it missed none.
        var sequence = 0
        /// The last reports, oldest first, each as its sequence, his frame, the pane and whether
        /// he stood nowhere: a reader polling the latest report sees every frame in between.
        var recent: [Glimpse] = []

        /// The glass's frames as drawn while something moved (`MascotCanvas.trail`), debug only.
        var trail: [Drawn] = []

        /// The roam's last decision where to stand (`MascotRoam.decision`), debug only: whole in
        /// the app, for the overlay of his field, and as a summary in the JSON.
        var decision: Weighed?

        /// A decision as the report carries it. `whole` is the decision itself, which the overlay
        /// draws and which is not written out, since it holds every place weighed; the rest is
        /// what a suite reads: the frame chosen, whether it clears the words, what of it is over
        /// them, the aim, and how many places were weighed and how many cleared.
        struct Weighed: Codable, Equatable, Sendable {
            var whole: MascotRoost.Decision?
            var chosen: [Double]?
            var clears: Bool?
            var cost: Double?
            var aim: [Double]
            var candidates: Int
            var clearing: Int

            enum CodingKeys: String, CodingKey { case chosen, clears, cost, aim, candidates, clearing }

            init(_ decision: MascotRoost.Decision) {
                whole = decision
                let choice = decision.choice
                chosen = choice.map { [$0.frame.minX, $0.frame.minY, $0.frame.width, $0.frame.height].map { Double($0) } }
                clears = choice?.clears
                cost = choice.map { Double($0.cost) }
                aim = [Double(decision.aim.x), Double(decision.aim.y)]
                #if DEBUG
                candidates = decision.candidates.count
                clearing = decision.clearing
                #else
                candidates = 0
                clearing = 0
                #endif
            }
        }

        struct Drawn: Codable, Equatable, Sendable {
            var t: Double
            var top: Double
            var keyboard: Double
            var moving: Bool
        }

        struct Glimpse: Codable, Equatable, Sendable {
            var sequence: Int
            var frame: [Double]?
            var pane: [Double]?
            var hidden: Bool
        }
    }

    var report: Report {
        func numbers(_ rect: CGRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height].map { Double($0) } }
        return Report(roost: roost.name, frame: picture.map(numbers), to: roost.frame.map(numbers),
                      hidden: hidden, swimming: swimming, covered: covered, moves: moves,
                      pane: field?.pane.map(numbers), placement: settings.placement.rawValue, dragging: dragging,
                      drags: drags, pin: [Double(settings.pin.x), Double(settings.pin.y)],
                      well: field?.well.map(numbers), visible: field.map { numbers($0.visible) },
                      decision: debugDecision)
    }

    /// The decision as a debug build reports it; nothing in a release build.
    private var debugDecision: Report.Weighed? {
        #if DEBUG
        decision.map(Report.Weighed.init)
        #else
        nil
        #endif
    }
}

#if DEBUG
/// `TOPO_DEBUG_MASCOT_TRACE=<file name>`: every geometry the canvas hands his roam, every tick
/// of its clock, with where that left him, and every decision where to stand, written a JSON
/// object a line to that name in the app's temporary directory. A geometry is written as the roam
/// is handed it (`observe`), a tick as the clock moved it on (`advance`), and a decision as the
/// roam makes it (`MascotRoost.decide`, from `MascotRoam`, once each: the whole of it, geometry,
/// every place weighed and the one chosen), in the order they happened, so a run on the
/// simulator can be replayed through `MascotRoam` in a test exactly as it ran and each decision
/// read as it was made. Nothing is written when the variable is absent, which is every ordinary
/// run. Writes are serialised by a lock, since a decision is made wherever the roam is.
final class MascotTrace: @unchecked Sendable {
    static let variable = "TOPO_DEBUG_MASCOT_TRACE"
    static let shared: MascotTrace? = ProcessInfo.processInfo.environment[variable].flatMap { MascotTrace(name: $0) }

    private let handle: FileHandle
    private let encoder = JSONEncoder()
    private let lock = NSLock()

    init?(name: String) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
        encoder.outputFormatting = .sortedKeys
        DebugRun.say("mascot trace: \(url.path)")
    }

    struct Line: Codable {
        var t: Double
        var field: MascotField?
        var frame: CGRect?
        var to: CGRect?
        var covered: Bool?
        var swimming: Bool?
        var moves: Int?
        var decision: MascotRoost.Decision?
    }

    func observed(_ field: MascotField, at time: Double) { write(Line(t: time, field: field)) }

    func advanced(_ roam: MascotRoam, at time: Double) {
        write(Line(t: time, frame: roam.picture, to: roam.roost.frame, covered: roam.covered, swimming: roam.swimming,
                   moves: roam.moves))
    }

    func decided(_ decision: MascotRoost.Decision, at time: Double) { write(Line(t: time, decision: decision)) }

    private func write(_ line: Line) {
        lock.lock()
        defer { lock.unlock() }
        guard var data = try? encoder.encode(line) else { return }
        data.append(0x0A)
        handle.write(data)
    }
}
#endif

#if DEBUG
extension CALayer {
    /// Whether this layer or one it is inside carries an animation Core Animation has not
    /// committed yet: its `beginTime` is 0 until the commit gives it one, unless it was added with
    /// one of its own, as neither the keyboard's nor the pane's is. The screen shows nothing of the
    /// animation until then, and `presentation()` can answer with either end of it, a
    /// different end for two layers animated together.
    var awaitsCommit: Bool {
        var layer: CALayer? = self
        while let at = layer {
            if (at.animationKeys() ?? []).contains(where: { at.animation(forKey: $0)?.beginTime == 0 }) { return true }
            layer = at.superlayer
        }
        return false
    }
}

/// The keyboard's top edge in the screen, as drawn and as laid out, for the glass's trail: the
/// container UIKit slides the keyboard in with, in its text-effects window, read off its
/// presentation layer; and whether its slide is still to be committed.
@MainActor
enum KeyboardProbe {
    static func edge() -> (drawn: CGFloat, model: CGFloat, awaitsCommit: Bool)? {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                guard let host = find(in: window) else { continue }
                let drawn = host.layer.presentation() ?? host.layer
                let shown = drawn.convert(drawn.bounds, to: nil).offsetBy(dx: 0, dy: window.frame.minY)
                let laid = host.convert(host.bounds, to: nil).offsetBy(dx: 0, dy: window.frame.minY)
                return (shown.minY, laid.minY, host.layer.awaitsCommit)
            }
        }
        return nil
    }

    private static func find(in view: UIView) -> UIView? {
        if NSStringFromClass(type(of: view)) == "UIKeyboardItemContainerView" { return view }
        for sub in view.subviews { if let found = find(in: sub) { return found } }
        return nil
    }
}
#endif

/// Where the canvas finds the stage SwiftUI places on the glass for him: the one object both
/// views are handed.
@MainActor
final class MascotGlassPort {
    weak var view: UIView? {
        didSet { if view !== oldValue { canvas?.resync() } }
    }
    weak var canvas: MascotCanvas?
}

/// The stage he stands in on the glass: a view SwiftUI frames at `MascotPerch.glassStage` from the
/// pane's own anchor, inside a clip of what is above the pane, so both are animated in the same transaction as
/// the pane — the keyboard's — and he, filling it, with them.
struct MascotGlassStage: UIViewRepresentable {
    let port: MascotGlassPort

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        port.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        if port.view !== view { port.view = view }
    }
}

/// The canvas in SwiftUI.
struct MascotOverChat: UIViewRepresentable {
    var input: TopoInput
    var field: MascotField?
    var settings: MascotRoam.Settings
    var interval: Double
    var swimInterval = Look.Mascot().swimInterval
    var workInterval = Look.Mascot().workInterval
    var restInterval: Double
    var restAfter: Double
    var ready = true
    var conditions: MascotDriver.Conditions
    var report: ((MascotRoam.Report) -> Void)?
    var face: ((MascotFacing) -> Void)?
    var pin: ((CGPoint) -> Void)?
    var glass: MascotGlassPort?
    var fieldShown = false

    func makeUIView(context: Context) -> MascotCanvas { MascotCanvas(frame: .zero) }

    func updateUIView(_ canvas: MascotCanvas, context: Context) {
        canvas.glass = glass
        canvas.onReport = report
        canvas.fieldShown = fieldShown
        canvas.onFace = face
        canvas.onPin = pin
        canvas.apply(input: input, field: field, settings: settings, interval: interval,
                     swimInterval: swimInterval, workInterval: workInterval,
                     restInterval: restInterval, restAfter: restAfter, ready: ready, conditions: conditions)
    }

    static func dismantleUIView(_ canvas: MascotCanvas, coordinator: ()) {
        canvas.driver.conditions.onScreen = false
    }
}

extension MascotScene.Value {
    /// The anchors resolved where he is drawn, or nil before the transcript has reported its frame.
    /// `keyboardTop` is the keyboard's top edge in the global space, while it is up, and `stop`
    /// the model slider's chosen stop there, while the slider is open.
    func field(in proxy: GeometryProxy, keyboardTop: CGFloat?, stop: CGRect? = nil) -> MascotField? {
        guard let visible else { return nil }
        let origin = proxy.frame(in: .global).origin
        var keyboard: CGRect?
        if let keyboardTop {
            let top = keyboardTop - proxy.frame(in: .global).minY
            keyboard = CGRect(x: 0, y: top, width: proxy.size.width, height: max(proxy.size.height - top, 0) + 10_000)
        }
        return MascotField(visible: proxy[visible], obstacles: obstacles.flatMap { proxy[$0] },
                           pane: pane.map { proxy[$0] }, well: well.map { proxy[$0] }, keyboard: keyboard,
                           beside: beside.map { MascotField.Beside(frame: proxy[$0.frame], serial: $0.serial) },
                           stop: stop.map { $0.offsetBy(dx: -origin.x, dy: -origin.y) })
    }
}

/// Topo over the chat, drawn from the state he is handed, standing where the chat's geometry
/// leaves him room.
struct MascotLayer: View {
    let state: MascotState
    let scene: MascotScene.Value
    /// How opaque he is drawn: the microphone's hold fades him with what is beside it on the glass.
    var opacity = 1.0
    /// A sheet is over the chat.
    var covered = false
    var keyboardTop: CGFloat?
    /// The model slider's chosen stop in the global space, while the slider is open.
    var stop: CGRect?
    /// The transcript has been read once. Until it has, the page is about to fill, and he is not
    /// drawn rather than placed into it.
    var ready = true
    var report: ((MascotRoam.Report) -> Void)?
    /// Told the facing each roost decides.
    var face: ((MascotFacing) -> Void)?
    /// Told the pin a drag let go of him at.
    var pin: ((CGPoint) -> Void)?
    @Environment(\.look) private var look
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion
    /// Reduce Motion, or a launch asked to hold him (`--still-mascot`): a profiling run measures the
    /// app with him standing still.
    private var reduceMotion: Bool { accessibilityReduceMotion || MascotStill.asked }

    @State private var port = MascotGlassPort()
    #if DEBUG
    /// The settings sheet's `Show his field`, and the last report, which the overlay draws.
    @AppStorage(MascotFieldOverlay.key) private var showField = false
    @State private var shown: MascotRoam.Report?
    #endif

    private var fieldShown: Bool {
        #if DEBUG
        showField
        #else
        false
        #endif
    }

    /// What the canvas reports to: the chat's own, and in a debug build showing his field, the
    /// overlay too, off the view update the report arrives in.
    private var reported: ((MascotRoam.Report) -> Void)? {
        #if DEBUG
        guard showField else { return report }
        let report = report
        return { now in
            report?(now)
            Task { @MainActor in shown = now }
        }
        #else
        return report
        #endif
    }

    var body: some View {
        GeometryReader { proxy in
            let field = scene.field(in: proxy, keyboardTop: keyboardTop, stop: stop)
            // Under the model slider while it is open, whatever the look's placement.
            let settings = MascotPerch.sliding(MascotRoam.Settings(look.mascot, perch: look.composer.perchInset,
                                                                   reduceMotion: reduceMotion,
                                                                   within: MascotSprite.reach(sign: state.sign)),
                                               under: field)
            ZStack(alignment: .topLeading) {
                MascotOverChat(input: state.input, field: field, settings: settings,
                               interval: look.mascot.frameInterval, swimInterval: look.mascot.swimInterval,
                               workInterval: look.mascot.workInterval, restInterval: look.mascot.restInterval,
                               restAfter: look.mascot.restAfter, ready: ready,
                               conditions: .init(active: scenePhase == .active, opacity: opacity, covered: covered,
                                                 reduceMotion: reduceMotion),
                               report: reported, face: face, pin: pin, glass: port, fieldShown: fieldShown)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                #if DEBUG
                if showField {
                    MascotFieldOverlay(report: shown, reach: settings.reach)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                #endif
                // On the glass, the stage is framed from the pane as laid out now, so SwiftUI
                // draws it wherever it draws the pane, in the same transaction.
                if settings.placement == .glass, let field,
                   let stage = MascotPerch.glassStage(field, size: settings.size, inset: settings.perch,
                                                      reach: settings.reach),
                   let slot = MascotPerch.glassSlot(field) {
                    // Clipped from the top of his picture to the pane's top edge.
                    let clip = CGRect(x: slot.minX, y: min(stage.minY, slot.maxY), width: slot.width,
                                      height: max(slot.maxY - stage.minY, 0))
                    ZStack(alignment: .topLeading) {
                        MascotGlassStage(port: port)
                            .frame(width: stage.width, height: stage.height)
                            .offset(x: stage.minX - clip.minX, y: stage.minY - clip.minY)
                    }
                    .frame(width: clip.width, height: clip.height, alignment: .topLeading)
                    .clipped()
                    .offset(x: clip.minX, y: clip.minY)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .opacity(opacity)
        }
        // The canvas takes no touch of its own: a press on him is picked up by his recognizer on
        // the window, which is handed only touches on his box and off the well.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Topo laid over this view, which is the chat: where the look places him (`Look.Mascot.placement`)
    /// — roaming where the frames its turns, rows and glass report (`MascotScene`) leave him room,
    /// on the glass, or at a pin — taking no room of his own and no touch but a long press on him,
    /// and nothing to accessibility. Nil is no Topo. Until `ready` — the transcript read once — he
    /// is not drawn, whatever the placement, and his first place comes after it. `face` is
    /// told the facing each roost decides, for `Mascot.facing`, and `pin` the pin a drag let go of
    /// him at.
    func mascotRoams(_ state: MascotState?, opacity: Double = 1, covered: Bool = false, keyboardTop: CGFloat? = nil,
                     stop: CGRect? = nil, ready: Bool = true, report: ((MascotRoam.Report) -> Void)? = nil,
                     face: ((MascotFacing) -> Void)? = nil, pin: ((CGPoint) -> Void)? = nil) -> some View {
        overlayPreferenceValue(MascotScene.self) { scene in
            if let state {
                MascotLayer(state: state, scene: scene, opacity: opacity, covered: covered,
                            keyboardTop: keyboardTop, stop: stop, ready: ready, report: report, face: face, pin: pin)
            }
        }
    }
}

/// `--still-mascot` in the launch arguments: Topo is drawn once, as under Reduce Motion.
enum MascotStill {
    static let asked = ProcessInfo.processInfo.arguments.contains("--still-mascot")
}
#endif
