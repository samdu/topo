import SwiftUI
import XCTest

@testable import Topo

/// The watch's widget families in `topo widget preview` (Review Focus 3, 8 and 9 of
/// docs/plans/preview-in-app.md): the shared presentation at Apple's sizes for two watches, as the
/// watch's extension draws it, each picture labelled.
@MainActor
final class WatchPreviewTests: XCTestCase {
    private let moment = Date(timeIntervalSince1970: 1_793_580_360)

    private func tiles(_ json: String) -> [PreviewSheet.Tile] {
        WatchPreview.tiles(WidgetDocument.read(json).document, slot: "s", at: moment, images: { _ in nil })
    }

    private static func pixels(_ view: some View, _ size: CGSize) throws -> [UInt8] {
        PreviewSheet.pixels(try XCTUnwrap(PreviewSheet.image(of: view.frame(width: size.width, height: size.height), scale: 2)))
    }

    /// Mutants: the phone's Topo drawn in the mark's place; the phone's text sizes; the face's
    /// ground or shape lost; one watch drawn twice.
    func testTilesAreThePresentationAsTheWatchDrawsIt() throws {
        let json = ##"{"tint": "#FF0000", "families": {"default": {"kind": "hstack", "children": [{"kind": "topo", "pose": "idle"}, {"kind": "text", "text": "Tea", "style": "caption"}]}}}"##
        let document = WidgetDocument.read(json).document
        let drawn = tiles(json)
        XCTAssertEqual(drawn.map(\.surface), ["watchCircular", "watchRectangular", "watchInline"])
        let tile = drawn[1]
        XCTAssertEqual(tile.size, CGSize(width: 193, height: 73 + 8 + 82))
        guard case .drawn(let node, let given, let tint, let tap)? = SurfaceProvider.surface(
            document: document, slot: "s", family: .accessoryRectangular, at: moment, images: { _ in nil }) else { return XCTFail("no tree") }
        func worn(mark: Bool, caption: CGFloat?) -> Surface {
            var context = given
            context.topoAsMark = mark
            context.textSizes = caption.map { [.caption: $0] }
            return .drawn(node: node, context: context, tint: tint, tap: tap)
        }
        func alone(mark: Bool, caption: [CGFloat]?) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                ForEach([0, 1], id: \.self) { index in
                    let size = [CGSize(width: 171.5, height: 73), CGSize(width: 193, height: 82)][index]
                    SurfacePresentation(surface: worn(mark: mark, caption: caption?[index]))
                        .frame(width: size.width, height: size.height).background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
            }
            .environment(\.colorScheme, .dark)
        }
        let picture = try Self.pixels(tile.view, tile.size)
        let expected = try Self.pixels(alone(mark: true, caption: [15, 16]), tile.size)
        XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(picture, expected), WidgetSnapshotTests.changedTolerance)
        for (index, family, sizes) in [(0, WidgetFamilyName.accessoryCircular, [CGSize(width: 44.5, height: 44.5), CGSize(width: 50, height: 50)]),
                                       (2, .accessoryInline, [CGSize(width: 171.5, height: 20), CGSize(width: 193, height: 22)])] {
            guard case .drawn(let node, var context, let tint, let tap)? = SurfaceProvider.surface(
                document: document, slot: "s", family: family, at: moment, images: { _ in nil }) else { return XCTFail("no tree") }
            context.topoAsMark = true
            let sized = [CGFloat(15), 16].map { caption -> WidgetContext in
                var context = context
                context.textSizes = [.caption: caption]
                return context
            }
            let faces = VStack(alignment: .leading, spacing: 8) {
                ForEach([0, 1], id: \.self) { watch in
                    SurfacePresentation(surface: .drawn(node: node, context: sized[watch], tint: tint, tap: tap))
                        .frame(width: sizes[watch].width, height: sizes[watch].height).background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: index == 0 ? sizes[watch].width / 2 : 0))
                }
            }.environment(\.colorScheme, .dark)
            XCTAssertLessThanOrEqual(WidgetSnapshotTests.changed(try Self.pixels(drawn[index].view, drawn[index].size), try Self.pixels(faces, drawn[index].size)),
                                     WidgetSnapshotTests.changedTolerance, family.rawValue)
        }
        // Each of the watch's differences shows, so the comparison can fail for its loss.
        for other in [alone(mark: false, caption: [15, 16]), alone(mark: true, caption: nil)] {
            XCTAssertGreaterThan(WidgetSnapshotTests.changed(picture, try Self.pixels(other, tile.size)), WidgetSnapshotTests.changedTolerance)
        }
    }

    /// The phone's gauge is wider than a watch's circle, which would cut its ring away. Mutant: the
    /// gauge left at the phone's size.
    func testAGaugesRingIsInsideEachWatchsCircle() throws {
        for style in ["circular", "circularCapacity"] {
            let tile = try XCTUnwrap(tiles(##"{"families": {"accessoryCircular": {"kind": "gauge", "value": 100, "min": 0, "max": 100, "style": "\##(style)", "colour": "#FF0000"}}}"##).first)
            let image = try XCTUnwrap(PreviewSheet.image(of: tile.view.frame(width: tile.size.width, height: tile.size.height), scale: 2))
            let bytes = PreviewSheet.pixels(image)
            // Across the middle of each watch's circle, the ring's left side is its whole thickness.
            for (top, circle) in [(0, 89), (105, 100)] {
                let row = top + circle / 2
                let red = (0..<circle / 2).filter { bytes[(row * image.width + $0) * 4] > 200 && bytes[(row * image.width + $0) * 4 + 1] < 90 }
                XCTAssertGreaterThanOrEqual(red.count, 6, "\(style), the watch at \(top): the ring is cut away")
            }
        }
    }

    /// Every text style has a size on each watch. Mutant: a style left out, drawn at the phone's.
    func testEveryTextStyleHasAWatchSize() {
        for watch in WatchPreview.sizes {
            XCTAssertEqual(Set(watch.text.keys), Set(WidgetNodeView.styles.keys), watch.name)
        }
    }

    /// Mutant: a caption without a watch's size, or without what is approximate.
    func testEveryTileIsLabelled() {
        let drawn = tiles(#"{"families": {"accessoryCircular": {"kind": "text", "text": "a"}, "default": {"kind": "vstack", "children": [{"kind": "text", "text": "b"}, {"kind": "button", "id": "go", "label": [{"kind": "text", "text": "Go"}], "action": {"kind": "open"}}]}}}"#)
        let captions = drawn.map { PreviewSheet.caption($0, scale: 1) }
        XCTAssertEqual(captions[0][0], "Watch, circular · 41 mm 44.5×44.5 pt, 45 mm 50×50 pt · dark")
        XCTAssertEqual(captions.map { $0[1] }, ["its own tree", "the default's tree", "the default's tree"])
        for caption in captions { XCTAssertTrue(caption.contains { $0.hasPrefix("approximate: drawn in full colour") }, "\(caption)") }
        XCTAssertTrue(captions[1].contains("approximate: its buttons, drawn as the phone's"), "\(captions[1])")
        XCTAssertFalse(captions[0].contains { $0.contains("buttons") }, "\(captions[0])")
    }

    func testBlankIsAFailure() throws {
        let canvas = PreviewSheet.Canvas(column: 400, maxHeight: 320, scale: 1)
        for tile in tiles(#"{"families": {"default": {"kind": "text", "text": " "}}}"#) {
            XCTAssertEqual(PreviewSheet.draw(tile, on: canvas), .failure(.blank), tile.surface)
        }
        for tile in tiles(#"{"families": {"default": {"kind": "text", "text": "x"}}}"#) {
            XCTAssertNotNil(try? PreviewSheet.draw(tile, on: canvas).get(), tile.surface)
        }
        XCTAssertTrue(tiles(#"{"families": {"systemSmall": {"kind": "text", "text": "x"}}}"#).isEmpty)
    }
}
