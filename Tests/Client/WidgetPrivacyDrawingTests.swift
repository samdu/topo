import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import XCTest

// Built into the watch's suite as well, since the watch draws every slot through the same view.
#if os(watchOS)
@testable import TopoWatch
#else
@testable import Topo
#endif

/// A value the document marks `private` (#1073), drawn through `SurfacePresentation` as the
/// extensions draw it: under the privacy reason, which the system sets where it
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

    /// Another picture of the same size: other colours, another split.
    static let other: Data = {
        let renderer = ImageRenderer(content: VStack(spacing: 0) { Color.green; Color.yellow; Color.black }.frame(width: 40, height: 40))
        renderer.scale = 1
        let data = NSMutableData()
        guard let image = renderer.cgImage,
              let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }()

    static func pixels(_ node: WidgetNode, redacted: Bool) throws -> [UInt8] {
        let context = WidgetContext(slot: "private", revision: 1, family: .systemSmall, images: ["photo": photo, "other": other], now: Date(timeIntervalSince1970: 0))
        let surface = Surface.drawn(node: node, context: context, tint: nil, tap: nil)
        // On the container's colour, as the extension draws it, so no picture is empty: a renderer
        // handed nothing to draw is no evidence of what a node hid.
        let view = SurfacePresentation(surface: surface)
            .frame(width: size.width, height: size.height)
            .background(SurfacePresentation.containerColor(surface))
            .redacted(reason: redacted ? .privacy : [])
            .environment(\.colorScheme, .light)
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
        var sized = WidgetNode.Image(name: "photo")
        sized.height = 40
        return [
            .text(.init(text: "72 bpm", style: .largeTitle)),
            .glyph(.init(symbol: "heart.fill", size: 48)),
            .image(.init(name: "photo")),
            .image(sized),
            .gauge(.init(value: 0.8, label: "HR")),
            .progress(.init(value: 0.8)),
            .progress(.init(value: 0.8, thickness: 12)),
            .shape(.init(form: .rectangle, colour: .token(.signal), width: 60, height: 60)),
            .chart(chart),
        ]
    }()

    /// Each kind marked is drawn otherwise under the privacy reason than unlocked; unmarked, the
    /// same: the system's redaction and Topo's own drawing of a hidden value together.
    func testAMarkedValueIsRedactedAndAnUnmarkedOneIsNot() throws {
        for node in Self.values {
            let plain = try Self.pixels(node, redacted: false)
            XCTAssertEqual(try Self.pixels(node, redacted: true), plain, "an unmarked \(node.kind) was drawn otherwise under the privacy reason")

            let marked = node.marked(WidgetMarks(private: true))
            XCTAssertEqual(try Self.pixels(marked, redacted: false), plain, "a marked \(node.kind) was drawn otherwise unlocked")
            XCTAssertNotEqual(try Self.pixels(marked, redacted: true), plain, "a marked \(node.kind) was drawn unredacted under the privacy reason")
        }
    }

    /// What each node's view hands the system's accented group: the hero's own mark, and nothing
    /// for the rest. The system's tint itself is drawn by the system alone (`ImageRenderer` draws a
    /// view the same in every rendering mode), so the view's modifier is read rather than a picture.
    func testAMarkedHeroIsHandedToTheAccentedGroupAndTheRestIsNot() throws {
        let hero = WidgetNode.text(.init(text: "72", style: .largeTitle)).marked(WidgetMarks(accent: true))
        let label = WidgetNode.text(.init(text: "Heart"))
        let context = WidgetContext(slot: "hero", revision: 1, family: .systemSmall)
        func handed(_ node: WidgetNode) throws -> Bool {
            let body = WidgetNodeView(node: node, context: context).body
            let modifier = try XCTUnwrap(Mirror(reflecting: body).descendant("modifier") as? Accentable, "the node's view hands the system no accent")
            return modifier.on
        }
        XCTAssertTrue(try handed(hero), "the hero was not put in the accented group")
        XCTAssertFalse(try handed(label), "an unmarked node was put in the accented group")
        XCTAssertTrue(try handed(.stack(.init(axis: .vstack, children: [label], marks: WidgetMarks(accent: true)))))
        XCTAssertFalse(try handed(.stack(.init(axis: .vstack, children: [hero, label]))), "a stack was put in the group for its child's mark")
    }

    /// Under the privacy reason a marked value is drawn the same whatever the value: a gauge, a bar
    /// in either form, a shape's size and colour, and a chart's lines, band and markers say nothing.
    func testAMarkedValueDrawsTheSameWhateverItIs() throws {
        func chart(_ y: Double, marker: String) -> WidgetNode {
            var chart = WidgetNode.Chart()
            chart.series = [.init(points: [.init(x: 0, y: y), .init(x: 1, y: 1 - y)], colour: .token(.signal))]
            chart.band = .init(spans: [.init(x: 0, low: y / 2, high: y), .init(x: 1, low: 0, high: 1 - y)])
            chart.markers = [.init(at: .init(x: 1, y: 1 - y), text: marker)]
            chart.x.labels = [.init(at: 0, text: "06"), .init(at: 1, text: "24")]
            return .chart(chart)
        }
        func ranged(_ top: Double) -> WidgetNode {
            var chart = WidgetNode.Chart()
            chart.series = [.init(points: [.init(x: 0, y: 0), .init(x: 1, y: top)])]
            chart.y.max = top
            chart.y.labels = [.init(at: 0.5, text: "0.5"), .init(at: 1, text: "1")]
            chart.x.labels = [.init(at: 0, text: "06"), .init(at: 1, text: "24")]
            return .chart(chart)
        }
        func toggle(_ on: Bool) -> WidgetNode {
            .control(WidgetControl(kind: .toggle, id: "lights", label: [.text(.init(text: "Lights"))], action: .run(["home", "set", "x"]), on: on))
        }
        let pairs: [(WidgetNode, WidgetNode)] = [
            (.gauge(.init(value: 0.8, label: "HR")), .gauge(.init(value: 0.2, label: "HR"))),
            (.gauge(.init(value: 0.8, style: .linear)), .gauge(.init(value: 0.2, style: .linear))),
            (.progress(.init(value: 0.8)), .progress(.init(value: 0.2))),
            (.progress(.init(value: 0.8, thickness: 12)), .progress(.init(value: 0.2, thickness: 12))),
            // A colour is a value too: a text's, a glyph's, a gauge's, a bar's and its track's.
            (.text(.init(text: "Door", colour: .token(.signal))), .text(.init(text: "Door", colour: .token(.highlight)))),
            (.glyph(.init(symbol: "lock.fill", colour: .token(.signal))), .glyph(.init(symbol: "lock.fill", colour: .token(.highlight)))),
            // And which symbol a glyph is: locked or open.
            (.glyph(.init(symbol: "lock.fill")), .glyph(.init(symbol: "lock.open.fill"))),
            (.glyph(.init(symbol: "minus")), .glyph(.init(symbol: "rectangle.split.3x1.fill"))),
            // Which picture an image is.
            (.image(.init(name: "photo")), .image(.init(name: "other"))),
            // A chart's range, which the reader takes from what it draws, moves its labels.
            (ranged(1), ranged(4)),
            // A toggle under a marked stack: on or off.
            (.stack(.init(axis: .hstack, children: [toggle(true)])), .stack(.init(axis: .hstack, children: [toggle(false)]))),
            (.gauge(.init(value: 0.5, colour: .token(.signal))), .gauge(.init(value: 0.5, colour: .token(.highlight)))),
            (.progress(.init(value: 0.5, colour: .token(.signal))), .progress(.init(value: 0.5, colour: .token(.highlight)))),
            (.progress(.init(value: 0.5, thickness: 12, track: .token(.signal))), .progress(.init(value: 0.5, thickness: 12, track: .token(.highlight)))),
            // So is where a bar's mark stands at the moment drawn.
            (.progress(.init(value: 0.5, mark: .init(from: Date(timeIntervalSince1970: -100), to: Date(timeIntervalSince1970: 100)))),
             .progress(.init(value: 0.5, mark: .init(from: Date(timeIntervalSince1970: -10), to: Date(timeIntervalSince1970: 190))))),
            (.shape(.init(form: .rectangle, colour: .token(.signal), width: 60, height: 12)),
             .shape(.init(form: .rectangle, colour: .token(.highlight), width: 20, height: 40))),
            (chart(0.9, marker: "72 now"), chart(0.1, marker: "18")),
        ]
        let marks = WidgetMarks(private: true)
        for (one, other) in pairs {
            XCTAssertNotEqual(try Self.pixels(one, redacted: false), try Self.pixels(other, redacted: false), "the pair is one picture: \(one.kind)")
            XCTAssertEqual(try Self.pixels(one.marked(marks), redacted: true), try Self.pixels(other.marked(marks), redacted: true),
                           "a marked \(one.kind) says its value under the privacy reason")
        }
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
