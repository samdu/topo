import SwiftUI
import UIKit
import XCTest

@testable import Topo

/// Review Focus 3 of docs/plans/preview-in-app.md: the layout the extensions put round an
/// activity's region and a widget's tree is the shared presentation's (`ActivityPresentation`,
/// `SurfacePresentation`), measured rather than compared with a picture.
///
/// Each region and family is given one tree, a rectangle with no size of its own in a colour
/// nothing else draws, so it fills whatever room the presentation leaves it. The presentation is
/// drawn offered the surface's size, and the rectangle's ink is found: its distance from each
/// edge is the presentation's inset on that side. They are held to what the extension drew before
/// the move, so a wrapper lost, changed or put back in the extension (which
/// `scripts/tests/widget-extension-layout-test.sh` refuses) is a failure here whatever the
/// reference pictures say.
@MainActor
final class PresentationInsetTests: XCTestCase {
    /// The rectangle: pure red, which no token of `Theme` is.
    static let fill = ##"{"kind": "shape", "shape": "rectangle", "colour": "#FF0000"}"##

    /// The inset on each side, in points: the lock screen's `.padding()` (16 on iOS), the expanded
    /// island's 4 on each side, the small family's `smallInset` and nothing elsewhere.
    static let regions: [(ActivityRegion, CGSize, EdgeInsets)] = [
        (.lockScreen, CGSize(width: 364, height: 160), EdgeInsets(top: 16, leading: 16, bottom: 16, trailing: 16)),
        (.islandExpanded, CGSize(width: 364, height: 80), EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4)),
        (.small, CGSize(width: 184, height: 80), EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)),
        (.islandCompactLeading, CGSize(width: 50, height: 36), EdgeInsets()),
        (.islandCompactTrailing, CGSize(width: 50, height: 36), EdgeInsets()),
        (.islandMinimal, CGSize(width: 36, height: 36), EdgeInsets()),
    ]

    /// Every family `TopoSurface` is offered in, at the sizes `WidgetSnapshotTests` draws them: the
    /// presentation adds nothing of its own (the system's content margins are the system's).
    static let families: [(WidgetFamilyName, CGSize)] = WidgetSnapshotTests.families

    func testEachRegionIsInsetAsTheExtensionDrewIt() throws {
        let families = Self.regions.map { #""\#($0.0.rawValue)": \#(Self.fill)"# }.joined(separator: ", ")
        let reading = ActivityDocument.read(#"{"families": {\#(families)}}"#, now: Date())
        XCTAssertEqual(reading.notes, [], "the rectangle was not read in every region")
        let state = ActivityState(reading.document, tracker: nil)
        for (region, size, inset) in Self.regions {
            let measured = try Self.inset(of: ActivityPresentation(region: region, slot: "s", state: state), in: size, "\(region)")
            Self.assertEqual(measured, inset, "\(region)")
        }
    }

    func testTheSmallFamilyIsAskedOfTheLockScreensClosure() {
        XCTAssertEqual(ActivityPresentation.lockScreenRegion(small: true), .small)
        XCTAssertEqual(ActivityPresentation.lockScreenRegion(small: false), .lockScreen)
    }

    func testAWidgetsTreeIsDrawnWithNothingRoundIt() throws {
        let node = try XCTUnwrap(WidgetDocument.read(#"{"families": {"default": \#(Self.fill)}}"#).document.tree(for: .systemSmall))
        let declared = Set(SurfacePresentation.families.map(WidgetFamilyName.init))
        XCTAssertEqual(declared, Set(Self.families.map(\.0)), "a family the extension offers has no size here")
        for (family, size) in Self.families {
            let surface = Surface.drawn(node: node, context: WidgetContext(slot: "s", revision: 1, family: family), tint: nil, tap: nil)
            let measured = try Self.inset(of: SurfacePresentation(surface: surface), in: size, "\(family)")
            Self.assertEqual(measured, EdgeInsets(), "\(family)")
        }
    }

    func testTheBackgroundIsTheTintOrTheSurface() throws {
        let node = try XCTUnwrap(WidgetDocument.read(#"{"families": {"default": \#(Self.fill)}}"#).document.tree(for: .systemSmall))
        let context = WidgetContext(slot: "s", revision: 1, family: .systemSmall)
        XCTAssertEqual(SurfacePresentation.containerColor(.drawn(node: node, context: context, tint: .token(.primary), tap: nil)), Theme.primary)
        XCTAssertEqual(SurfacePresentation.containerColor(.drawn(node: node, context: context, tint: nil, tap: nil)), Theme.surface)
        XCTAssertEqual(SurfacePresentation.containerColor(.signedOut), Theme.surface)
    }

    // MARK: Measuring

    /// How far the red ink of `view`, offered `size`, stands from each edge of `size`, in points.
    static func inset(of view: some View, in size: CGSize, _ name: String) throws -> EdgeInsets {
        let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage, "\(name) drew nothing")
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let pixel = (y * width + x) * 4
                // Solid red: anything the edge's antialiasing blends is not counted.
                guard bytes[pixel] > 200, bytes[pixel + 1] < 60, bytes[pixel + 2] < 60, bytes[pixel + 3] > 200 else { continue }
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        XCTAssertGreaterThanOrEqual(right, 0, "\(name) drew no rectangle")
        XCTAssertEqual(CGFloat(width), size.width.rounded(.up), "\(name) is not the size it was offered")
        return EdgeInsets(top: CGFloat(top), leading: CGFloat(left),
                          bottom: CGFloat(height - 1 - bottom), trailing: CGFloat(width - 1 - right))
    }

    /// Within half a point: every inset is whole, and every size offered but the extra large's, which is in half points.
    static func assertEqual(_ measured: EdgeInsets, _ expected: EdgeInsets, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        for (side, got, want) in [("top", measured.top, expected.top), ("leading", measured.leading, expected.leading),
                                  ("bottom", measured.bottom, expected.bottom), ("trailing", measured.trailing, expected.trailing)] {
            XCTAssertEqual(got, want, accuracy: 0.5, "\(name): \(side) inset \(got), not \(want)", file: file, line: line)
        }
    }
}
