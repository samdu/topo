#if os(iOS)
import SwiftUI
import TopoMascot

/// Topo at half his size, every pixel of his picture kept, for a place in a row (`docs/mascot.md`).
/// He moves while he has work to do and is on the screen, and is one still picture otherwise. He
/// takes the room he has at rest; what a pose draws past it is drawn over what is beside him.
struct HalfTopo: View {
    var pose: MascotState.Activity
    @State private var image: CGImage?
    /// Kept as his work changes, so he goes from one pose to the next.
    @State private var engine: Topo?
    @Environment(\.thingIsShown) private var isShown
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    static let scale: CGFloat = 0.5
    /// Half the pace he works at on the chat: there can be a row of him to each Thing.
    static let interval = 1.0 / 15

    private var moves: Bool { pose != .idle && isShown && phase == .active && !reduceMotion }

    var body: some View {
        let box = MascotSprite.box, whole = CGSize(width: Topo.width, height: Topo.height)
        Color.clear
            .frame(width: box.width * Self.scale, height: box.height * Self.scale)
            .overlay(alignment: .topLeading) {
                if let image = moves ? image ?? Self.still(pose) : Self.still(pose) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        // A pixel of his is one and a half of a phone's, which can only be drawn even by blending.
                        .interpolation((displayScale * Self.scale).truncatingRemainder(dividingBy: 1) == 0 ? .none : .medium)
                        .frame(width: whole.width * Self.scale, height: whole.height * Self.scale)
                        .offset(x: -box.minX * Self.scale, y: -box.minY * Self.scale)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .task(id: moves ? pose : nil) {
                guard moves else { return image = nil }
                let engine = engine ?? Self.engine(pose)
                self.engine = engine
                var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
                while !Task.isCancelled {
                    engine.update(Self.interval, Self.input(pose))
                    engine.draw(&rgba)
                    image = MascotDriver.picture(rgba)
                    try? await Task.sleep(for: .seconds(Self.interval))
                }
            }
    }

    /// He is at the end of a line, so he faces back along it.
    private static func input(_ pose: MascotState.Activity) -> TopoInput { TopoInput(activity: pose.rawValue, facing: "right") }

    /// One that has got into `pose`.
    private static func engine(_ pose: MascotState.Activity) -> Topo {
        let engine = Topo(random: { 0.5 })
        for _ in 0..<MascotDriver.stillSteps { engine.update(1.0 / 30, input(pose)) }
        return engine
    }

    private static var stills: [MascotState.Activity: CGImage] = [:]

    static func still(_ pose: MascotState.Activity) -> CGImage? {
        if let still = stills[pose] { return still }
        var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
        engine(pose).draw(&rgba)
        let still = MascotDriver.picture(rgba)
        stills[pose] = still
        return still
    }
}
#endif
