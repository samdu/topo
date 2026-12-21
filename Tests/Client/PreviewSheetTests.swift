import ImageIO
import SwiftUI
import UIKit
import XCTest

@testable import Topo

/// Review Focus 3, 7, 8 and 9 of docs/plans/preview-in-app.md: a preview's picture is the shared
/// presentation, drawn on a canvas as wide as the chat's column and no taller than it draws a
/// picture, labelled, and never made of a surface that drew nothing.
@MainActor
final class PreviewSheetTests: XCTestCase {
    private func tiles(_ document: WidgetDocument, _ appearance: PreviewSheet.Appearance = .light) -> [PreviewSheet.Tile] {
        WidgetPreview.tiles(document, slot: "fixture", at: Date(timeIntervalSince1970: 1_793_580_360),
                            screen: WidgetPreview.reference, appearance: appearance,
                            images: { $0 == "photo" ? WidgetSnapshotTests.photo : nil }).tiles
    }

    /// Each family's own fixture from the snapshot suite, which holds every node kind it takes.
    private func fixtures() throws -> [(WidgetFamilyName, PreviewSheet.Tile)] {
        try WidgetPreview.referenceFamilies.map { family, _, _ in
            let tile = try XCTUnwrap(tiles(try WidgetSnapshotTests.fixture(family)).first { $0.surface == family.rawValue })
            return (family, tile)
        }
    }

    private static func decode(_ png: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Mutant: a tile drawn from anything but `SurfacePresentation` (`WidgetNodeView` alone, or a
    /// wrapper of the preview's own round it).
    func testTilesAreThePresentation() throws {
        let canvas = PreviewSheet.Canvas(column: 400, maxHeight: 600, scale: 2)
        for (family, _, _) in WidgetPreview.referenceFamilies {
            for appearance in PreviewSheet.Appearance.allCases {
                let document = try WidgetSnapshotTests.fixture(family)
                let surface = try XCTUnwrap(SurfaceProvider.surface(document: document, slot: "fixture", family: family,
                                                                     at: Date(timeIntervalSince1970: 1_793_580_360),
                                                                     images: { $0 == "photo" ? WidgetSnapshotTests.photo : nil }))
                let tile = try XCTUnwrap(tiles(document, appearance).first { $0.surface == family.rawValue })
                let layout = PreviewSheet.layout(tile, on: canvas)
                XCTAssertEqual(layout.scale, 1, "\(family) was not drawn at its true size")
                let sheet = try Self.decode(try PreviewSheet.draw(tile, on: canvas).get())
                let crop = try XCTUnwrap(sheet.cropping(to: CGRect(x: layout.tile.minX * canvas.scale, y: layout.tile.minY * canvas.scale,
                                                                    width: layout.tile.width * canvas.scale, height: layout.tile.height * canvas.scale)))
                // The presentation alone, where the extension draws it: inside the system's
                // margins, on the container's colour, on the backdrop the sheet stands for the
                // wallpaper with.
                let alone = SurfacePresentation(surface: surface)
                    .padding(WidgetPreview.margin(family))
                    .frame(width: tile.size.width, height: tile.size.height)
                    .background(SurfacePresentation.containerColor(surface))
                    .background(WidgetPreview.backing(family, appearance))
                    .clipShape(RoundedRectangle(cornerRadius: family.isAccessory ? 0 : WidgetPreview.corner, style: .continuous))
                    .background(PreviewSheet.backdrop(appearance))
                    .environment(\.colorScheme, appearance.scheme)
                let expected = try XCTUnwrap(PreviewSheet.image(of: alone, scale: canvas.scale))
                let changed = WidgetSnapshotTests.changed(WidgetSnapshotTests.pixels(crop), WidgetSnapshotTests.pixels(expected))
                XCTAssertLessThanOrEqual(changed, WidgetSnapshotTests.changedTolerance,
                                         "\(family) \(appearance): \(Int(changed * 1000))‰ of the tile is not the presentation")
            }
        }
    }

    /// Mutant: a canvas the tile's own width, which the chat would stretch to the column, or one
    /// taller than the chat draws a picture, which it would shrink.
    func testCanvasIsTheColumn() throws {
        // The phone's chat on a 393-point screen: the column is narrower than a medium widget.
        let phone = PreviewSheet.Canvas.chat(screenWidth: 393, scale: 3)
        XCTAssertEqual(phone.column, 393 - 2 * 16 - 70)
        XCTAssertEqual(phone.maxHeight, 320)
        // A turned phone or a pad: the transcript stops at its widest line, and the margins and
        // the room beside Topo's turns come off that, not off the screen.
        XCTAssertEqual(PreviewSheet.Canvas.chat(screenWidth: 852, scale: 3).column, 672 - 2 * 16 - 70)
        XCTAssertEqual(PreviewSheet.Canvas.chat(screenWidth: 320, scale: 2).column, 320 - 2 * 16 - 70)
        // This phone's canvas is the look the chat wears, not the compiled one: a `look.json`
        // that draws pictures shorter, or the transcript's margins wider, draws the canvas so.
        // Mutant: `phone` laid out by the compiled look.
        var worn = Look()
        worn.markdown.imageMaxHeight = 120
        worn.transcript.horizontalPadding = 30
        let compiled = PreviewSheet.Canvas.phone(look: Look()), wearing = PreviewSheet.Canvas.phone(look: worn)
        XCTAssertEqual(wearing.maxHeight, 120, "the phone's canvas is not as tall as the worn look draws a picture")
        XCTAssertEqual(wearing.column, compiled.column - 2 * (30 - 16), "the phone's canvas is not the worn look's column")
        for canvas in [phone, PreviewSheet.Canvas(column: 400, maxHeight: 320, scale: 2)] {
            for (family, tile) in try fixtures() {
                let layout = PreviewSheet.layout(tile, on: canvas)
                let image = try Self.decode(try PreviewSheet.draw(tile, on: canvas).get())
                XCTAssertEqual(CGFloat(image.width), canvas.column * canvas.scale, "\(family): not as wide as the column")
                XCTAssertLessThanOrEqual(CGFloat(image.height), canvas.maxHeight * canvas.scale, "\(family): taller than the chat draws")
                XCTAssertEqual(CGFloat(image.height), (layout.canvas.height * canvas.scale).rounded(.up), accuracy: 1, "\(family)")
                let fits = tile.size.width <= canvas.column - 2 * PreviewSheet.margin
                    && tile.size.height + PreviewSheet.captionGap + CGFloat(layout.caption.count) * PreviewSheet.captionLine
                       <= canvas.maxHeight - 2 * PreviewSheet.margin
                if fits {
                    XCTAssertEqual(layout.scale, 1, "\(family) fits and was drawn smaller")
                    XCTAssertEqual(layout.tile.size, tile.size, "\(family)")
                    XCTAssertFalse(layout.caption[0].contains("drawn at"), "\(family)")
                } else {
                    XCTAssertLessThan(layout.scale, 1, "\(family)")
                    XCTAssertTrue(layout.caption[0].contains("drawn at \(Int((layout.scale * 100).rounded(.down)))%"), layout.caption[0])
                }
            }
            let large = try XCTUnwrap(try fixtures().first { $0.0 == .systemLarge }?.1)
            XCTAssertLessThan(PreviewSheet.layout(large, on: canvas).scale, 1, "systemLarge is taller than the chat draws a picture")
        }
    }

    /// Mutant: the blank check taken out, or made against a colour rather than the surface's own
    /// background.
    func testBlankIsAFailure() throws {
        let canvas = PreviewSheet.Canvas(column: 400, maxHeight: 320, scale: 1)
        let empty = WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "vstack", "children": []}}, "tint": "primary"}"#).document
        let blank = try XCTUnwrap(tiles(empty).first)
        XCTAssertEqual(PreviewSheet.draw(blank, on: canvas), .failure(.blank))
        let word = WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "text", "text": "."}}, "tint": "primary"}"#).document
        XCTAssertNotNil(try? PreviewSheet.draw(try XCTUnwrap(tiles(word).first), on: canvas).get(), "one character is ink")
    }

    /// Mutant: a caption without the surface, its size, its appearance or what is approximate.
    func testEveryTileIsLabelled() throws {
        let canvas = PreviewSheet.Canvas(column: 291, maxHeight: 320, scale: 3)
        for appearance in PreviewSheet.Appearance.allCases {
            let document = WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "text", "text": "a"}, "default": {"kind": "text", "text": "b"}}}"#).document
            let drawn = tiles(document, appearance)
            XCTAssertEqual(drawn.map(\.surface), WidgetPreview.referenceFamilies.map(\.family.rawValue))
            for tile in drawn {
                let caption = PreviewSheet.layout(tile, on: canvas).caption
                let title = try XCTUnwrap(WidgetPreview.referenceFamilies.first { $0.family.rawValue == tile.surface }?.title)
                XCTAssertTrue(caption[0].hasPrefix(title), caption[0])
                XCTAssertTrue(caption[0].contains("\(PreviewSheet.points(tile.size.width))×\(PreviewSheet.points(tile.size.height)) pt"), caption[0])
                XCTAssertTrue(caption[0].contains(appearance.rawValue), caption[0])
                XCTAssertTrue(caption.contains { $0.hasPrefix("approximate: ") }, "\(tile.surface): nothing said approximate")
                XCTAssertTrue(caption.contains(tile.surface == "systemSmall" ? "its own tree" : "the default's tree"), "\(caption)")
            }
        }
    }
}
