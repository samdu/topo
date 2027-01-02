#if os(iOS)
import SwiftUI
import TopoMascot

/// Topo at half his size, every pixel of his picture kept, for a place in a row (`docs/mascot.md`).
/// He moves while he has work to do and is on the screen, and is one still picture otherwise. He
/// takes the room he has at rest; what a pose draws past it is drawn over what is beside him.
struct HalfTopo: View {
    var pose: MascotState.Activity
    /// Whose head he has; the engine's own without one.
    var model: String?
    @State private var image: CGImage?
    /// Kept as his work changes, so he goes from one pose to the next.
    @State private var engine: Topo?
    @Environment(\.thingIsShown) private var isShown
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let scale: CGFloat = 0.5
    /// Half the pace he works at on the chat: there can be a row of him to each Thing.
    static let interval = 1.0 / 15

    private var moves: Bool { pose != .idle && isShown && phase == .active && !reduceMotion }

    var body: some View {
        let box = MascotSprite.box, whole = CGSize(width: Topo.width, height: Topo.height)
        Color.clear
            .frame(width: box.width * Self.scale, height: box.height * Self.scale)
            .overlay(alignment: .topLeading) {
                if let image = moves ? image ?? Self.still(pose, model) : Self.still(pose, model) {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        // Never blended: on a phone, where a pixel of his is one and a half, they take turns at one and two.
                        .interpolation(.none)
                        .frame(width: whole.width * Self.scale, height: whole.height * Self.scale)
                        .offset(x: -box.minX * Self.scale, y: -box.minY * Self.scale)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityElement()
            .accessibilityAddTraits(.isImage)
            .task(id: moves ? "\(pose) \(model ?? "")" : nil) {
                guard moves else { return image = nil }
                let engine = engine ?? Self.engine(input)
                self.engine = engine
                var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
                while !Task.isCancelled {
                    engine.update(Self.interval, input)
                    engine.draw(&rgba)
                    image = MascotDriver.picture(rgba)
                    try? await Task.sleep(for: .seconds(Self.interval))
                }
            }
    }

    private var input: TopoInput { TopoInput(model: model, activity: pose.rawValue) }

    /// One that has got into its pose.
    private static func engine(_ input: TopoInput) -> Topo {
        let engine = Topo(random: { 0.5 })
        for _ in 0..<MascotDriver.stillSteps { engine.update(1.0 / 30, input) }
        return engine
    }

    private static var stills: [String: CGImage] = [:]

    static func still(_ pose: MascotState.Activity, _ model: String? = nil) -> CGImage? {
        let key = "\(pose) \(model ?? "")"
        if let still = stills[key] { return still }
        var rgba = [UInt8](repeating: 0, count: Topo.width * Topo.height * 4)
        engine(TopoInput(model: model, activity: pose.rawValue)).draw(&rgba)
        let still = MascotDriver.picture(rgba)
        stills[key] = still
        return still
    }
}
#endif
