import SwiftUI
import UIKit
import XCTest

@testable import Topo

/// Pictures of `topo activity`'s small family at the watch's Smart Stack sizes (Human Interface
/// Guidelines, *Live Activities*, watchOS dimensions), for a person to look at: run with
/// `TOPO_RENDER_DIR` set (`TEST_RUNNER_TOPO_RENDER_DIR` through xcodebuild) and it keeps a PNG per
/// example and size there; without it, it draws them into a scratch folder it removes. It asserts
/// only that each example draws, at the card's size, and nothing about how they look.
@MainActor
final class WatchRenderTests: XCTestCase {
    /// 41 mm and 45 mm, in points.
    static let sizes: [(name: String, size: CGSize)] = [("41mm", CGSize(width: 165, height: 72.5)), ("45mm", CGSize(width: 184, height: 80.5))]

    func testRenderTheSmallFamilyAtWatchSizes() throws {
        let dir = ProcessInfo.processInfo.environment["TOPO_RENDER_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        let folder = dir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("watch-renders-\(UUID().uuidString)")
        defer { if dir == nil { try? FileManager.default.removeItem(at: folder) } }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let now = Date()
        var states: [(String, ActivityState)] = []
        for (label, json) in ActivityTool.examples(now: now) {
            let reading = ActivityDocument.read(json, now: now)
            guard reading.readable, reading.document.tracker != nil || reading.document.familiesGiven else { continue }
            let name = label.hasPrefix("a countdown") ? "tea" : label.contains("whole") ? "tracker" : "other"
            states.append((name, ActivityState(reading.document, tracker: reading.document.tracker)))
        }
        // The tracker again with no tint, on the system's own material.
        if let tracker = states.first(where: { $0.0 == "tracker" })?.1 {
            states.append(("tracker-untinted", ActivityState(card: tracker.card)))
        }
        XCTAssertFalse(states.isEmpty)
        for (name, state) in states {
            let tint = state.layout.map(ActivityLayout.read)?.tint?.color
            for (sizeName, size) in Self.sizes {
                let view = ActivityRegionView(region: .small, slot: "s", state: state)
                    .frame(width: size.width, height: size.height)
                    .background(tint ?? Color(white: 0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .environment(\.colorScheme, .dark)
                    .padding(6)
                    .background(Color.black)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage, "\(name) \(sizeName) drew nothing")
                XCTAssertEqual(image.size.width, size.width + 12, "\(name) \(sizeName) is not the card's width")
                try XCTUnwrap(image.pngData()).write(to: folder.appendingPathComponent("watch-small-\(name)-\(sizeName).png"))
            }
        }
    }
}
