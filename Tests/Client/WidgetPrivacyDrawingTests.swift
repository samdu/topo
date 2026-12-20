import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WidgetKit
import XCTest

// Built into the watch's suite as well, since the watch draws every slot through the same view.
#if os(watchOS)
@testable import TopoWatch
#else
@testable import Topo
#endif

/// A value the document marks `private` (#1073), drawn through `SurfacePresentation` as the
/// extensions and the preview draw it: under the privacy reason, which the system sets where it
/// draws a widget on a locked phone, a marked value is drawn otherwise than unlocked, and an
/// unmarked one exactly as unlocked.
@MainActor
final class WidgetPrivacyDrawingTests: XCTestCase {
    static let size = CGSize(width: 170, height: 170)

    /// A picture for the image node: two blocks of colour, the same every time.
    static let photo: Data = {
        let renderer = ImageRenderer(content: HStack(spacing: 0) { Color.red; Color.blue }.frame(width: 40, height: 40))
        renderer.scale = 1
        let data = NSMutableData()
        guard let image = renderer.cgImage,
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }()

    static func pixels(_ node: WidgetNode, redacted: Bool, accented: Bool = false) throws -> [UInt8] {
        let context = WidgetContext(slot: "private", revision: 1, family: .systemSmall, images: ["photo": photo], now: Date(timeIntervalSince1970: 0))
        let surface = Surface.drawn(node: node, context: context, tint: nil, tap: nil)
        let view = SurfacePresentation(surface: surface)
            .frame(width: size.width, height: size.height)
            .redacted(reason: redacted ? .privacy : [])
            .environment(\.colorScheme, .light)
            .environment(\.widgetRenderingMode, accented ? .accented : .fullColor)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage, "\(node.kind) drew nothing")
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let drawing = try XCTUnwrap(CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                              bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        drawing.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    /// One node of each kind that draws a value, unmarked.
    static let values: [WidgetNode] = {
        var chart = WidgetNode.Chart()
        chart.series = [.init(points: [.init(x: 0, y: 0.2), .init(x: 1, y: 0.9)])]
        chart.markers = [.init(at: .init(x: 1, y: 0.9), text: "now")]
        chart.x.labels = [.init(at: 0, text: "06"), .init(at: 1, text: "24")]
        return [
            .text(.init(text: "72 bpm", style: .largeTitle)),
            .glyph(.init(symbol: "heart.fill", size: 48)),
            .image(.init(name: "photo")),
            .gauge(.init(value: 0.8, label: "HR")),
            .progress(.init(value: 0.8)),
            .progress(.init(value: 0.8, thickness: 12)),
            .shape(.init(form: .rectangle, colour: .token(.signal), width: 60, height: 60)),
            .chart(chart),
        ]
    }()

    /// Each kind marked is drawn otherwise under the privacy reason than unlocked; unmarked, the
    /// same. The text and the glyph are the system's redaction; the rest Topo's own treatment.
    func testAMarkedValueIsRedactedAndAnUnmarkedOneIsNot() throws {
        for node in Self.values {
            let plain = try Self.pixels(node, redacted: false)
            XCTAssertEqual(try Self.pixels(node, redacted: true), plain, "an unmarked \(node.kind) was drawn otherwise under the privacy reason")

            let marked = node.marked(WidgetMarks(private: true))
            XCTAssertEqual(try Self.pixels(marked, redacted: false), plain, "a marked \(node.kind) was drawn otherwise unlocked")
            XCTAssertNotEqual(try Self.pixels(marked, redacted: true), plain, "a marked \(node.kind) was drawn unredacted under the privacy reason")
        }
    }

    /// A hero marked `accent` is drawn otherwise in the accented rendering mode than unmarked, and
    /// the same in full colour: the mark reaches the view's accented group.
    func testAMarkedHeroIsAccentedAndTheRestIsNot() throws {
        let hero = WidgetNode.text(.init(text: "72", style: .largeTitle, colour: .token(.signal)))
        let label = WidgetNode.text(.init(text: "Heart", colour: .token(.highlight)))
        let plain = WidgetNode.stack(.init(axis: .vstack, children: [hero, label]))
        let marked = WidgetNode.stack(.init(axis: .vstack, children: [hero.marked(WidgetMarks(accent: true)), label]))
        XCTAssertEqual(try Self.pixels(marked, redacted: false), try Self.pixels(plain, redacted: false), "the mark changed the full-colour drawing")
        XCTAssertNotEqual(try Self.pixels(marked, redacted: false, accented: true), try Self.pixels(plain, redacted: false, accented: true),
                          "the marked hero was drawn as the rest in the accented mode")
    }

    /// A stack's mark redacts what is under it; a sibling of the marked stack is drawn as unlocked.
    func testAStacksMarkRedactsItsChildrenAlone() throws {
        let value = WidgetNode.gauge(.init(value: 0.8))
        let label = WidgetNode.text(.init(text: "Heart"))
        let open = WidgetNode.stack(.init(axis: .vstack, children: [label, .stack(.init(axis: .hstack, children: [value]))]))
        let marked = WidgetNode.stack(.init(axis: .vstack, children: [label, .stack(.init(axis: .hstack, children: [value], marks: WidgetMarks(private: true)))]))
        let unlocked = try Self.pixels(open, redacted: false)
        XCTAssertEqual(try Self.pixels(marked, redacted: false), unlocked)
        XCTAssertNotEqual(try Self.pixels(marked, redacted: true), unlocked, "the stack's mark did not reach its gauge")
        // The label beside the marked stack is drawn as unlocked: marking the label too changes the picture.
        let both = WidgetNode.stack(.init(axis: .vstack, children: [label.marked(WidgetMarks(private: true)),
                                                                     .stack(.init(axis: .hstack, children: [value], marks: WidgetMarks(private: true)))]))
        XCTAssertNotEqual(try Self.pixels(both, redacted: true), try Self.pixels(marked, redacted: true), "the unmarked label was redacted")
    }
}
