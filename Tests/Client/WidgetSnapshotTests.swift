import SwiftUI
import UIKit
import TopoCore
import XCTest

@testable import Topo

/// Review Focus 2: what `WidgetNodeView` draws for each family, against a committed reference.
///
/// Each family's fixture (`Tests/Client/Widgets/<family>.json`) holds every node kind that family
/// takes. It is drawn through `ImageRenderer` at the family's size in light and in dark and
/// compared pixel by pixel with `References/<family>-<appearance>.png`, a pixel counting as
/// changed when a channel moves by more than `channelTolerance` and a picture as another one when
/// more than `changedTolerance` of its pixels have. A node drawn empty, clipped or in the wrong
/// colour is another picture; and each comparison is shown able to fail for the defect it claims,
/// since the fixture with any one node taken out is another picture too.
///
/// What a date or a number draws as follows the locale, calendar and time zone in the view's
/// environment, which default to the simulator's own, and a simulator's are its Mac account's.
/// So every picture here is drawn under `drawn(_:dark:)`, which fixes them at what the
/// references were drawn under: US English, the Gregorian calendar, UTC.
///
/// `TEST_RUNNER_TOPO_RECORD_WIDGETS=1` writes the references afresh (into the source tree) and
/// fails, so a recording is never a pass.
@MainActor
final class WidgetSnapshotTests: XCTestCase {
    static let families: [(WidgetFamilyName, CGSize)] = [
        (.systemSmall, CGSize(width: 170, height: 170)),
        (.systemMedium, CGSize(width: 364, height: 170)),
        (.systemLarge, CGSize(width: 364, height: 382)),
        (.systemExtraLarge, CGSize(width: 634.5, height: 305.5)),
        (.accessoryCircular, CGSize(width: 76, height: 76)),
        (.accessoryRectangular, CGSize(width: 172, height: 76)),
        (.accessoryInline, CGSize(width: 257, height: 26)),
    ]
    static let channelTolerance = 24
    static let changedTolerance = 0.0005
    static let scale: CGFloat = 2

    /// The calendar the references were drawn under, and its locale and time zone.
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: "en_US")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// A picture's view as the references were drawn: in the appearance asked for, and in
    /// `calendar`'s locale, calendar and time zone rather than the host's.
    static func drawn(_ view: some View, dark: Bool) -> some View {
        view
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.locale, calendar.locale!)
            .environment(\.calendar, calendar)
            .environment(\.timeZone, calendar.timeZone)
    }

    private var recording: Bool { ProcessInfo.processInfo.environment["TOPO_RECORD_WIDGETS"] == "1" }

    static func fixture(_ family: WidgetFamilyName) throws -> WidgetDocument {
        let url = try XCTUnwrap(Bundle(for: WidgetSnapshotTests.self).url(forResource: family.rawValue, withExtension: "json"),
                                "no fixture for \(family.rawValue)")
        let reading = WidgetDocument.read(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(reading.notes, [], "the \(family.rawValue) fixture is not read whole")
        return reading.document
    }

    /// A picture for the fixtures' image nodes: four blocks of colour, the same every time.
    static let photo: Data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).pngData { context in
        for (index, colour) in [UIColor.systemRed, .systemBlue, .systemGreen, .systemOrange].enumerated() {
            colour.setFill()
            context.fill(CGRect(x: (index % 2) * 20, y: (index / 2) * 20, width: 20, height: 20))
        }
    }

    /// A red picture twice as wide as it is tall, for an image's proportions (#1070).
    static let wide: Data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { context in
        UIColor(red: 1, green: 0, blue: 0, alpha: 1).setFill()
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
    }

    static func render(_ node: WidgetNode, family: WidgetFamilyName, size: CGSize, dark: Bool,
                       privateText: Bool = false, failed: Set<String> = [], now: Date = Date(), standsAlone: Bool = false) throws -> CGImage {
        let context = WidgetContext(slot: "fixture", revision: 1, family: family, images: ["photo": photo, "wide": wide], privateText: privateText,
                                    failed: failed, now: now, standsAlone: standsAlone)
        // Drawn as the extension draws it (`SurfacePresentation`), inside the system's margins.
        let surface = Surface.drawn(node: node, context: context, tint: nil, tap: nil)
        let view = SurfacePresentation(surface: surface)
            .padding(family.isAccessory ? 0 : 16)
            .frame(width: size.width, height: size.height)
            .background(SurfacePresentation.containerColor(surface))
        let renderer = ImageRenderer(content: drawn(view, dark: dark))
        renderer.scale = scale
        return try XCTUnwrap(renderer.cgImage, "\(family.rawValue) rendered to nothing")
    }

    static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return bytes
    }

    /// The share of pixels that changed between two pictures of one size.
    static func changed(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var count = 0
        for pixel in stride(from: 0, to: a.count, by: 4) {
            for channel in 0..<4 where abs(Int(a[pixel + channel]) - Int(b[pixel + channel])) > channelTolerance {
                count += 1
                break
            }
        }
        return Double(count) / Double(a.count / 4)
    }

    private func referenceURL(_ name: String) -> URL? {
        Bundle(for: WidgetSnapshotTests.self).url(forResource: name, withExtension: "png")
    }

    private func sourceURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Widgets/References/\(name).png")
    }

    private func reference(_ name: String, _ image: CGImage) throws -> [UInt8]? {
        if recording {
            let data = try XCTUnwrap(UIImage(cgImage: image).pngData())
            try data.write(to: sourceURL(name))
            XCTFail("recorded \(name); run again without TOPO_RECORD_WIDGETS")
            return nil
        }
        let url = try XCTUnwrap(referenceURL(name), "no reference \(name).png; record with TEST_RUNNER_TOPO_RECORD_WIDGETS=1")
        let stored = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage, "\(name).png is not a picture")
        XCTAssertEqual(stored.width, image.width, "\(name): the reference is another size")
        XCTAssertEqual(stored.height, image.height, "\(name): the reference is another size")
        return Self.pixels(stored)
    }

    /// Every node below the root, as the indexes that reach it: a child's, or a control's label
    /// entry's as `-1 - index`.
    static func paths(_ node: WidgetNode, _ prefix: [Int] = []) -> [[Int]] {
        switch node {
        case .stack(let stack):
            return stack.children.enumerated().flatMap { index, child in [prefix + [index]] + paths(child, prefix + [index]) }
        case .control(let control):
            return control.label.indices.map { prefix + [-1 - $0] }
        default:
            return []
        }
    }

    static func removing(_ path: [Int], from node: WidgetNode) -> WidgetNode {
        guard let first = path.first else { return node }
        switch node {
        case .control(var control) where first < 0:
            control.label.remove(at: -1 - first)
            return .control(control)
        case .stack(var stack) where first >= 0:
            if path.count == 1 { stack.children.remove(at: first) }
            else { stack.children[first] = removing(Array(path.dropFirst()), from: stack.children[first]) }
            return .stack(stack)
        default:
            return node
        }
    }

    func testEachFamilyDrawsItsReference() throws {
        for (family, size) in Self.families {
            let tree = try XCTUnwrap(Self.fixture(family).tree(for: family))
            for dark in [false, true] {
                let name = "\(family.rawValue)-\(dark ? "dark" : "light")"
                let drawn = try Self.render(tree, family: family, size: size, dark: dark)
                guard let expected = try reference(name, drawn) else { continue }
                let changed = Self.changed(Self.pixels(drawn), expected)
                XCTAssertLessThanOrEqual(changed, Self.changedTolerance, "\(name) drew another picture: \(Int(changed * 1000))‰ of it changed")
            }
        }
    }

    // MARK: The tracker (the activity plan's Review Focus 1)

    static let trackerForms: [(String, TrackerView.Form, CGSize, Bool)] = [
        ("tracker-lock", .lockScreen, CGSize(width: 364, height: 104), false),
        ("tracker-lock-stale", .lockScreen, CGSize(width: 364, height: 104), true),
        ("tracker-expanded", .expanded, CGSize(width: 340, height: 104), false),
        ("tracker-compact-leading", .compactLeading, CGSize(width: 28, height: 28), false),
        ("tracker-compact-trailing", .compactTrailing, CGSize(width: 56, height: 20), false),
        ("tracker-minimal", .minimal, CGSize(width: 28, height: 28), false),
    ]

    static func trackerCard() throws -> TrackerCard {
        let url = try XCTUnwrap(Bundle(for: WidgetSnapshotTests.self).url(forResource: "tracker", withExtension: "json"), "no tracker fixture")
        let reading = ProgressTracker.read(try Data(contentsOf: url))
        XCTAssertEqual(reading.notes, [], "the tracker fixture is not read whole")
        return TrackerCard(try XCTUnwrap(reading.tracker))
    }

    static func render(_ card: TrackerCard, form: TrackerView.Form, size: CGSize, dark: Bool, stale: Bool) throws -> CGImage {
        let view = TrackerView(card: card, form: form, stale: stale, clock: Date(timeIntervalSince1970: 1_793_580_360))
            .padding(form == .lockScreen || form == .expanded ? 12 : 0)
            .frame(width: size.width, height: size.height)
            .background(Theme.surface)
        let renderer = ImageRenderer(content: drawn(view, dark: dark))
        renderer.scale = scale
        return try XCTUnwrap(renderer.cgImage, "\(form) rendered to nothing")
    }

    /// Each form of the tracker draws its reference, in light and dark; and the same picture with
    /// one step's state changed, or drawn stale, is another picture, so the comparison can fail.
    func testTrackerDrawsItsReferences() throws {
        let card = try Self.trackerCard()
        for (name, form, size, stale) in Self.trackerForms {
            for dark in [false, true] {
                let full = "\(name)-\(dark ? "dark" : "light")"
                let drawn = try Self.render(card, form: form, size: size, dark: dark, stale: stale)
                guard let expected = try reference(full, drawn) else { continue }
                let changed = Self.changed(Self.pixels(drawn), expected)
                XCTAssertLessThanOrEqual(changed, Self.changedTolerance, "\(full) drew another picture: \(Int(changed * 1000))‰ of it changed")
            }
        }
        guard !recording else { return }
        var moved = card
        moved.steps[2].state = .failed
        moved.state = .failed
        for (name, form, size, stale) in Self.trackerForms where !stale {
            let before = Self.pixels(try Self.render(card, form: form, size: size, dark: false, stale: false))
            let after = Self.pixels(try Self.render(moved, form: form, size: size, dark: false, stale: false))
            XCTAssertGreaterThan(Self.changed(before, after), Self.changedTolerance, "\(name): a failed step is not another picture")
        }
        let fresh = Self.pixels(try Self.render(card, form: .lockScreen, size: Self.trackerForms[0].2, dark: false, stale: false))
        let stale = Self.pixels(try Self.render(card, form: .lockScreen, size: Self.trackerForms[0].2, dark: false, stale: true))
        XCTAssertGreaterThan(Self.changed(fresh, stale), Self.changedTolerance, "stale is not another picture")
        var quiet = card
        quiet.state = .stale
        quiet.ended = card.updated
        let gone = Self.pixels(try Self.render(quiet, form: .lockScreen, size: Self.trackerForms[0].2, dark: false, stale: false))
        XCTAssertGreaterThan(Self.changed(fresh, gone), Self.changedTolerance, "a tracker the pane says is stale is not another picture")
    }

    func testEstimatePicksTheSystemsWordFirst() throws {
        var card = try Self.trackerCard()
        XCTAssertEqual(TrackerView.estimate(card, stale: true), .stale(card.updated))
        XCTAssertEqual(TrackerView.estimate(card, stale: false), .eta(try XCTUnwrap(card.eta)))
        card.eta = nil
        XCTAssertEqual(TrackerView.estimate(card, stale: false), .updated(card.updated))
        card.ended = card.updated
        card.state = .done
        XCTAssertEqual(TrackerView.estimate(card, stale: false), .ended(failed: false, card.updated))
        card.state = .failed
        XCTAssertEqual(TrackerView.estimate(card, stale: false), .ended(failed: true, card.updated))
        XCTAssertEqual(TrackerView.estimate(card, stale: true), .stale(card.updated))
        card.state = .stale
        XCTAssertEqual(TrackerView.estimate(card, stale: false), .stale(card.updated), "the pane's stale is gone quiet, not done")
    }

    // MARK: The chart

    /// Where one ink lies in a chart drawn alone over the 138 points inside a small widget's
    /// padding, in points from its top left: its bounds and the square points it covers.
    private func ink(_ channel: Int, in chart: WidgetNode.Chart) throws -> (box: CGRect, area: Double) {
        try ink(in: chart) { red, green, blue in
            [red, green, blue].enumerated().allSatisfy { $0.offset == channel ? $0.element > 180 : $0.element < 90 }
        }
    }

    /// The same, for the pixels `matching` takes among those well off the ground's colour.
    private func ink(in chart: WidgetNode.Chart, matching: (UInt8, UInt8, UInt8) -> Bool) throws -> (box: CGRect, area: Double) {
        try ink(in: .chart(chart), matching: matching)
    }

    /// The same, for any tree drawn in a small widget.
    private func ink(in node: WidgetNode, matching: (UInt8, UInt8, UInt8) -> Bool) throws -> (box: CGRect, area: Double) {
        let image = try Self.render(node, family: .systemSmall, size: CGSize(width: 170, height: 170), dark: false)
        let pixels = Self.pixels(image)
        let ground = Array(pixels[0..<3])
        var (left, right, top, bottom, count) = (Int.max, Int.min, Int.max, Int.min, 0)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let at = (y * image.width + x) * 4
                guard (0..<3).contains(where: { abs(Int(pixels[at + $0]) - Int(ground[$0])) > 60 }),
                      matching(pixels[at], pixels[at + 1], pixels[at + 2]) else { continue }
                (left, right, top, bottom, count) = (min(left, x), max(right, x), min(top, y), max(bottom, y), count + 1)
            }
        }
        guard count > 0 else { return (.null, 0) }
        let box = CGRect(x: CGFloat(left) / Self.scale - 16, y: CGFloat(top) / Self.scale - 16,
                         width: CGFloat(right - left + 1) / Self.scale, height: CGFloat(bottom - top + 1) / Self.scale)
        return (box, Double(count) / Double(Self.scale * Self.scale))
    }

    private static let red = WidgetColour.hex(light: "#FF0000", dark: "#FF0000")
    private static let green = WidgetColour.hex(light: "#00FF00", dark: "#00FF00")
    private static let blue = WidgetColour.hex(light: "#0000FF", dark: "#0000FF")
    private static let tenth = WidgetNode.Chart.Axis(min: 0, max: 10)

    /// A series is drawn at its values, its width and its dashes, and the band between its bounds.
    func testAChartDrawsItsSeriesAndBandWhereTheirValuesAre() throws {
        typealias Chart = WidgetNode.Chart
        func level(_ y: Double, width: Double = 4, dashed: Bool = false) -> Chart {
            Chart(series: [.init(points: [.init(x: 1, y: y), .init(x: 9, y: y)], colour: Self.red, width: width, dashed: dashed)],
                  x: Self.tenth, y: Self.tenth)
        }
        let low = try ink(0, in: level(2.5)), high = try ink(0, in: level(7.5))
        XCTAssertEqual(low.box.midY, 138 * 0.75, accuracy: 2)
        XCTAssertEqual(high.box.midY, 138 * 0.25, accuracy: 2)
        XCTAssertEqual(low.box.midX, 69, accuracy: 2)
        XCTAssertEqual(low.box.width, 138 * 0.8 + 4, accuracy: 3)
        XCTAssertEqual(low.box.height, 4, accuracy: 1)
        XCTAssertEqual(try ink(0, in: level(5, width: 1)).box.height, 1, accuracy: 1)

        let dashed = try ink(0, in: level(5, dashed: true))
        XCTAssertEqual(dashed.box.width, low.box.width, accuracy: 9)
        XCTAssertLessThan(dashed.area, low.area * 0.7)
        XCTAssertGreaterThan(dashed.area, low.area * 0.2)

        var banded = level(5)
        banded.band = .init(spans: [.init(x: 0, low: 2, high: 8), .init(x: 10, low: 2, high: 8)], colour: Self.blue)
        let band = try ink(2, in: banded)
        XCTAssertEqual(band.box.minY, 138 * 0.2, accuracy: 2)
        XCTAssertEqual(band.box.height, 138 * 0.6, accuracy: 2)
        XCTAssertEqual(band.box.width, 138, accuracy: 2)
        XCTAssertEqual(try ink(0, in: banded).box.height, 4, accuracy: 1, "the band covers the line")
    }

    /// A marker is a dot at its point with its words on the side asked for, held inside the
    /// chart at its edge.
    func testAChartDrawsItsMarkersAndLabels() throws {
        typealias Chart = WidgetNode.Chart
        func marked(_ x: Double, _ y: Double, _ text: String? = nil, _ side: Chart.Marker.Side = .above) -> Chart {
            Chart(series: [.init(points: [.init(x: 0, y: 0), .init(x: 10, y: 0)], colour: Self.red)],
                  markers: [.init(at: .init(x: x, y: y), text: text, side: side, colour: Self.green)], x: Self.tenth, y: Self.tenth)
        }
        let bare = try ink(1, in: marked(5, 5))
        XCTAssertEqual(bare.box.midX, 69, accuracy: 1.5)
        XCTAssertEqual(bare.box.midY, 69, accuracy: 1.5)
        XCTAssertEqual(bare.box.width, 6, accuracy: 1)
        XCTAssertEqual(bare.area, 36, accuracy: 4)
        XCTAssertLessThan(bare.area, bare.box.width * bare.box.height * 0.9, "a marker is not a dot")
        let above = try ink(1, in: marked(5, 5, "88")), below = try ink(1, in: marked(5, 5, "88", .below))
        XCTAssertLessThan(above.box.minY, bare.box.minY - 6)
        XCTAssertEqual(above.box.maxY, bare.box.maxY, accuracy: 1)
        XCTAssertGreaterThan(below.box.maxY, bare.box.maxY + 6)
        XCTAssertEqual(below.box.minY, bare.box.minY, accuracy: 1)
        for (x, y) in [(0.0, 10.0), (10.0, 10.0)] {
            let edge = try ink(1, in: marked(x, y, "88888"))
            XCTAssertGreaterThan(edge.box.width, 24, "the words at \(x), \(y) are cut")
            XCTAssertGreaterThanOrEqual(edge.box.minX, -3.5)
            XCTAssertLessThanOrEqual(edge.box.maxX, 141.5)
            XCTAssertGreaterThanOrEqual(edge.box.minY, -3.5)
        }

    }

    /// Each label is drawn at its number beside the plot, under it or before it, and an end's is
    /// flush with that end rather than past it.
    func testAChartsLabelsAreAtTheirNumbers() throws {
        typealias Chart = WidgetNode.Chart
        /// Where the labels' ink lies, and the line's, a level line through the middle of the plot.
        func labelled(x: [Chart.Axis.Label] = [], y: [Chart.Axis.Label] = []) throws -> (labels: CGRect, line: CGRect) {
            var chart = Chart(series: [.init(points: [.init(x: 0, y: 5), .init(x: 10, y: 5)], colour: Self.green)], x: Self.tenth, y: Self.tenth)
            chart.x.labels = x
            chart.y.labels = y
            let words = try ink(in: chart) { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
            return (words.box, try ink(1, in: chart).box)
        }
        let start = try labelled(x: [.init(at: 0, text: "00")])
        XCTAssertEqual(start.labels.minX, start.line.minX, accuracy: 2)
        XCTAssertGreaterThan(start.labels.minY, start.line.maxY + 50, "the x labels are not under the plot")
        XCTAssertLessThanOrEqual(start.labels.maxY, 138.5)
        let end = try labelled(x: [.init(at: 10, text: "24")])
        XCTAssertEqual(end.labels.maxX, end.line.maxX, accuracy: 2)
        let middle = try labelled(x: [.init(at: 5, text: "12")])
        XCTAssertEqual(middle.labels.midX, middle.line.midX, accuracy: 1.5)
        XCTAssertEqual(middle.labels.minY, end.labels.minY, accuracy: 0.5)

        let top = try labelled(y: [.init(at: 10, text: "88")])
        XCTAssertEqual(top.labels.minY, 0, accuracy: 3)
        XCTAssertLessThan(top.labels.maxX, top.line.minX, "the y labels are not before the plot")
        XCTAssertGreaterThan(top.line.width, 138 - 25, "short y labels took more than their own width")
        XCTAssertEqual(top.line.midY, 69, accuracy: 1.5)
        let level = try labelled(y: [.init(at: 5, text: "50")])
        XCTAssertEqual(level.labels.midY, level.line.midY, accuracy: 1.5)
        let bottom = try labelled(y: [.init(at: 0, text: "00")])
        XCTAssertEqual(bottom.labels.maxY, 138, accuracy: 3)

        let wide = String(repeating: "W", count: WidgetDocument.markTextLimit)
        let long = try labelled(x: [.init(at: 0, text: wide), .init(at: 10, text: wide)], y: [.init(at: 5, text: wide)])
        XCTAssertGreaterThan(long.line.width, 138 * (1 - WidgetChartView.yLabelShare) - 6, "long y labels took the plot's room")
        XCTAssertGreaterThanOrEqual(long.labels.minX, -0.5, "a label is drawn past the chart")
        XCTAssertLessThanOrEqual(long.labels.maxX, 138.5, "a label is drawn past the chart")
        XCTAssertLessThanOrEqual(long.labels.maxY, 138.5, "a label is drawn past the chart")
    }

    // MARK: A clock (#1041)

    /// A clock is drawn in its own zone whatever zone the view is drawn in, and not in the view's:
    /// Tokyo's clock is the same picture drawn under UTC and under Los Angeles, and another
    /// picture than UTC's clock. Drawn by SwiftUI in the environment's zone, as it does a style
    /// unless told, both clocks are the view's time, and this fails. The pictures are drawn within
    /// one minute, and drawn again if a minute turned between them.
    func testAClockDrawsItsOwnZonesTimeWhateverTheViewsZone() throws {
        func clock(_ zone: String) throws -> WidgetNode {
            .text(.init(text: "T", style: .title, clock: .init(zone: try XCTUnwrap(WidgetNode.Text.Clock.zone(zone)))))
        }
        func drawn(_ node: WidgetNode, in zone: String) throws -> [UInt8] {
            let context = WidgetContext(slot: "fixture", revision: 1, family: .systemSmall, images: [:], privateText: false,
                                        failed: [], now: Date(), standsAlone: false)
            let view = SurfacePresentation(surface: .drawn(node: node, context: context, tint: nil, tap: nil))
                .environment(\.timeZone, try XCTUnwrap(TimeZone(identifier: zone)))
                .padding(16)
                .frame(width: 170, height: 170)
            let renderer = ImageRenderer(content: Self.drawn(view, dark: false))
            renderer.scale = Self.scale
            return Self.pixels(try XCTUnwrap(renderer.cgImage))
        }
        for attempt in 0..<3 {
            let minute = Int(Date().timeIntervalSince1970 / 60)
            let tokyoInUTC = try drawn(clock("Asia/Tokyo"), in: "UTC")
            let tokyoInLA = try drawn(clock("Asia/Tokyo"), in: "America/Los_Angeles")
            let utc = try drawn(clock("UTC"), in: "UTC")
            guard Int(Date().timeIntervalSince1970 / 60) == minute else { continue }
            XCTAssertEqual(Self.changed(tokyoInUTC, tokyoInLA), 0, "Tokyo's clock follows the view's zone")
            XCTAssertGreaterThan(Self.changed(tokyoInUTC, utc), 0, "Tokyo's clock draws UTC's time")
            return
        }
        XCTFail("a minute turned during every attempt")
    }

    /// The fixtures hold every kind their family takes: all of them on the home screen.
    func testTheHomeScreenFixturesHoldEveryKind() throws {
        let every: Set<String> = ["vstack", "hstack", "zstack", "text", "glyph", "image", "gauge", "progress", "shape", "chart", "topo",
                                  "spacer", "divider", "button", "toggle", "link"]
        for family in WidgetFamilyName.homeScreen {
            var kinds: Set<String> = []
            try XCTUnwrap(Self.fixture(family).tree(for: family)).walk { kinds.insert($0.kind) }
            XCTAssertEqual(kinds.intersection(every), every, "\(family.rawValue) lacks \(every.subtracting(kinds))")
        }
    }

    // MARK: The default (Review Focus 7)

    private static func reply(_ text: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("phone"), sequence: 2), parents: [], role: .assistant, text: text,
             at: Date(timeIntervalSince1970: 1_900_000_000))
    }

    /// A bar drawn in shapes is as thick as its document says, filled as far as its value, and
    /// keeps the caret at the entry's moment; a shape is the size it was given.
    func testABarInShapesIsItsThicknessAndKeepsItsCaret() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let size = CGSize(width: 170, height: 170)
        let red = WidgetColour.hex(light: "#FF0000", dark: "#FF0000"), blue = WidgetColour.hex(light: "#0000FF", dark: "#0000FF")
        func drawn(_ node: WidgetNode, at moment: Date) throws -> [UInt8] {
            Self.pixels(try Self.render(node, family: .systemSmall, size: size, dark: false, now: moment))
        }
        /// The points a colour covers, across and down, at their widest.
        func extent(_ pixels: [UInt8], red: Bool) -> CGSize {
            let across = Int(size.width * Self.scale)
            var xs: Set<Int> = [], ys: Set<Int> = []
            for pixel in 0..<(pixels.count / 4) {
                let (r, g, b) = (pixels[pixel * 4], pixels[pixel * 4 + 1], pixels[pixel * 4 + 2])
                guard g < 60, red ? (r > 200 && b < 60) : (b > 200 && r < 60) else { continue }
                xs.insert(pixel % across)
                ys.insert(pixel / across)
            }
            return CGSize(width: CGFloat(xs.count) / Self.scale, height: CGFloat(ys.count) / Self.scale)
        }
        /// Where the caret's middle is across the bar, from its start: the dark ink above it.
        func caret(_ pixels: [UInt8]) throws -> CGFloat {
            let across = Int(size.width * Self.scale)
            let xs = (0..<(pixels.count / 4)).filter { pixel in
                pixels[pixel * 4] < 90 && pixels[pixel * 4 + 1] < 90 && pixels[pixel * 4 + 2] < 90
            }.map { $0 % across }
            let first = try XCTUnwrap(xs.min(), "no caret"), last = try XCTUnwrap(xs.max())
            return CGFloat(first + last) / 2 / Self.scale - 16
        }
        for thickness in [4.0, 12.0] {
            let bar = WidgetNode.Progress(value: 0.25, colour: red, mark: .init(from: now, to: now + 3600), thickness: thickness, track: blue)
            let start = try drawn(.progress(bar), at: now)
            // The family's width less its padding is 138 points.
            XCTAssertEqual(extent(start, red: true).width, 138 * 0.25, accuracy: 1.5)
            XCTAssertEqual(extent(start, red: true).height, thickness, accuracy: 1)
            XCTAssertEqual(extent(start, red: false).width, 138 * 0.75, accuracy: thickness)
            XCTAssertEqual(try caret(start), 0, accuracy: 3)
            XCTAssertEqual(try caret(drawn(.progress(bar), at: now + 1800)), 69, accuracy: 3)
            XCTAssertEqual(try caret(drawn(.progress(bar), at: now + 2700)), 138 * 0.75, accuracy: 3)
        }
        let shape = try drawn(.shape(.init(form: .rectangle, colour: red, width: 40, height: 9)), at: now)
        XCTAssertEqual(extent(shape, red: true).width, 40, accuracy: 1)
        XCTAssertEqual(extent(shape, red: true).height, 9, accuracy: 1)
        let rule = try drawn(.shape(.init(form: .capsule, colour: red, height: 3)), at: now)
        XCTAssertEqual(extent(rule, red: true).width, 138, accuracy: 2)

        // Either field alone styles the bar, the other at its default.
        let thin = try drawn(.progress(.init(value: 0.5, colour: red, thickness: 5)), at: now)
        XCTAssertEqual(extent(thin, red: true).height, 5, accuracy: 1)
        XCTAssertEqual(Self.changed(thin, try drawn(.progress(.init(value: 0.5, colour: red, thickness: 5, track: .token(.border))), at: now)), 0)
        // `border` is nearer the ground than `channelTolerance`, so this one is compared whole.
        XCTAssertNotEqual(thin, try drawn(.progress(.init(value: 0.5, colour: red, thickness: 5, track: .token(.clear))), at: now),
                          "the default track is not drawn")
        let tracked = try drawn(.progress(.init(value: 0.5, colour: red, track: blue)), at: now)
        XCTAssertEqual(extent(tracked, red: true).height, 16, accuracy: 1)
        XCTAssertEqual(extent(tracked, red: false).height, 16, accuracy: 1)
        let gauge = try drawn(.progress(.init(value: 0.5, colour: red)), at: now)
        XCTAssertEqual(extent(tracked, red: true).height, extent(gauge, red: true).height, accuracy: 1, "not as thick as the gauge")

        /// The square points a shape in red covers, which its ends and corners take from.
        func area(_ shape: WidgetNode.Shape) throws -> Double {
            let pixels = try drawn(.shape(shape), at: now)
            let covered = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 200 && pixels[$0 + 1] < 60 && pixels[$0 + 2] < 60 }.count
            return Double(covered) / Double(Self.scale * Self.scale)
        }
        XCTAssertEqual(try area(.init(colour: red, width: 40, height: 20)), 800, accuracy: 8)
        XCTAssertEqual(try area(.init(form: .capsule, colour: red, width: 40, height: 20)), 714, accuracy: 20)
        XCTAssertEqual(try area(.init(colour: red, width: 40, height: 40, corner: 16)), 1380, accuracy: 50)
        let plain = try drawn(.shape(.init(width: 40, height: 20)), at: now)
        XCTAssertEqual(Self.changed(plain, try drawn(.shape(.init(colour: .token(.highlight), width: 40, height: 20)), at: now)), 0)
    }

    /// A shape keeps its size in a stack with more in it than fits.
    func testAShapeKeepsItsSizeInACrowdedStack() throws {
        let red = WidgetColour.hex(light: "#FF0000", dark: "#FF0000")
        let row = WidgetNode.stack(.init(axis: .hstack, children: [.text(.init(text: "Go")), .shape(.init(colour: red, width: 5, height: 18))]))
        let lines = (0..<12).map { WidgetNode.text(.init(text: "Line \($0)")) }
        let pixels = Self.pixels(try Self.render(.stack(.init(axis: .vstack, children: Array(lines[..<6]) + [row] + Array(lines[6...]))),
                                                 family: .systemSmall, size: CGSize(width: 170, height: 170), dark: false))
        let covered = stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 200 && pixels[$0 + 1] < 60 && pixels[$0 + 2] < 60 }.count
        XCTAssertEqual(Double(covered) / Double(Self.scale * Self.scale), 90, accuracy: 8)
    }

    /// #1070: a sized image is drawn in its box. Given one side, the other is the picture's own
    /// proportion: the 2:1 picture given a height of 12 is 24 × 12, given a width of 30 is 30 × 15.
    /// Given both, `fit` draws it whole within the box and `fill` fills the box. Filled with one side,
    /// only the picture's own proportion keeps it from taking the row.
    func testASizedImageIsItsBoxAndKeepsItsProportions() throws {
        let red: (UInt8, UInt8, UInt8) -> Bool = { $0 > 200 && $1 < 60 && $2 < 60 }
        func drawn(width: Double? = nil, height: Double? = nil, fit: WidgetNode.Image.Fit = .fit) throws -> CGRect {
            var image = WidgetNode.Image(name: "wide", fit: fit)
            (image.width, image.height) = (width, height)
            return try imageInk(.stack(.init(axis: .hstack, children: [.image(image)])), matching: red)
        }
        for (box, size) in [(try drawn(height: 12), CGSize(width: 24, height: 12)), (try drawn(width: 30), CGSize(width: 30, height: 15)),
                            (try drawn(width: 30, fit: .fill), CGSize(width: 30, height: 15)),
                            (try drawn(width: 30, height: 30), CGSize(width: 30, height: 15)),
                            (try drawn(width: 30, height: 30, fit: .fill), CGSize(width: 30, height: 30)),
                            (try drawn(height: 12, fit: .fill), CGSize(width: 24, height: 12))] {
            XCTAssertEqual(box.width, size.width, accuracy: 1, "\(box) is not \(size)")
            XCTAssertEqual(box.height, size.height, accuracy: 1, "\(box) is not \(size)")
        }
    }

    /// #1070: a sized image beside words too long for the row keeps its size, as a glyph does, and
    /// the words take the rest; an image with no size gives its room up to them.
    func testASizedImageKeepsItsSizeBesideLongWords() throws {
        let red: (UInt8, UInt8, UInt8) -> Bool = { $0 > 200 && $1 < 60 && $2 < 60 }
        func row(_ image: WidgetNode.Image) -> WidgetNode {
            .stack(.init(axis: .hstack, children: [.image(image), .text(.init(text: String(repeating: "words ", count: 20)))]))
        }
        var sized = WidgetNode.Image(name: "wide")
        sized.height = 12
        let box = try imageInk(row(sized), matching: red)
        XCTAssertEqual(box.width, 24, accuracy: 1, "the sized image gave its room to the words: \(box)")
        XCTAssertEqual(box.height, 12, accuracy: 1, "\(box)")
        XCTAssertLessThan(try imageInk(row(.init(name: "wide")), matching: red).width, 12, "an image with no size kept its room")
    }

    /// #1070: in a row aligned `firstTextBaseline`, a sized image's bottom is on the words' baseline
    /// (the foot of "HH", which has no descender), the picture filling its box; centred, as by default, it is
    /// points above it.
    func testASizedImageSitsOnTheWordsBaseline() throws {
        let red: (UInt8, UInt8, UInt8) -> Bool = { $0 > 200 && $1 < 60 && $2 < 60 }
        let dark: (UInt8, UInt8, UInt8) -> Bool = { $0 < 90 && $1 < 90 && $2 < 90 }
        var image = WidgetNode.Image(name: "wide")
        image.height = 6
        func row(_ alignment: String) -> WidgetNode {
            .stack(.init(axis: .hstack, children: [.image(image), .text(.init(text: "HH", style: .title))], alignment: alignment))
        }
        let words = try imageInk(row("firstTextBaseline"), matching: dark)
        let picture = try imageInk(row("firstTextBaseline"), matching: red)
        XCTAssertEqual(picture.maxY, words.maxY, accuracy: 1, "the image is not on the words' baseline: \(picture) against \(words)")
        XCTAssertGreaterThan(words.maxY - (try imageInk(row("center"), matching: red).maxY), 2, "centred, the image is on the baseline too, so this proves nothing")
    }

    /// #1070: a sized image whose picture is not in the slot draws its mark fitted within its box,
    /// not cut down to a strip of it.
    func testAMissingSizedImagesMarkIsWithinItsBox() throws {
        let muted: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 && $0 < 200 }
        var missing = WidgetNode.Image(name: "gone")
        missing.width = 8
        let mark = try imageInk(.stack(.init(axis: .hstack, children: [.image(missing)])), matching: muted)
        XCTAssertFalse(mark.isNull, "no mark was drawn")
        XCTAssertLessThanOrEqual(mark.width, 8.5, "\(mark)")
        XCTAssertLessThan(mark.height, 8, "the mark was cut to the box's width rather than fitted in it: \(mark)")
    }

    /// #1070: the side worked out from a picture's proportion is held to a side's bound, the whole box
    /// scaled down, so a 1024 × 1 picture given a height of 12 is not 12,288 points wide.
    func testASizedImagesWorkedOutSideIsHeldToTheBound() {
        var wide = WidgetNode.Image(name: "x"), tall = WidgetNode.Image(name: "x")
        wide.height = 12
        tall.width = 400
        let across = WidgetNodeView.box(wide, pixels: CGSize(width: 1024, height: 1))
        XCTAssertEqual(across.width ?? 0, 400, accuracy: 0.01)
        XCTAssertEqual(across.height ?? 0, 400.0 / 1024, accuracy: 0.01)
        let down = WidgetNodeView.box(tall, pixels: CGSize(width: 1, height: 1024))
        XCTAssertEqual(down.height ?? 0, 400, accuracy: 0.01)
        XCTAssertEqual(down.width ?? 0, 400.0 / 1024, accuracy: 0.01)
        let even = WidgetNodeView.box(wide, pixels: CGSize(width: 40, height: 20))
        XCTAssertEqual(even.width ?? 0, 24, accuracy: 0.01)
        XCTAssertEqual(even.height ?? 0, 12, accuracy: 0.01)
    }

    /// Where the pixels `matching` takes, among those well off the ground's colour, lie in `node`
    /// drawn alone in a small widget, in points from its padding: an image's box, or the words beside it.
    private func imageInk(_ node: WidgetNode, matching: (UInt8, UInt8, UInt8) -> Bool) throws -> CGRect {
        let image = try Self.render(node, family: .systemSmall, size: CGSize(width: 170, height: 170), dark: false)
        let pixels = Self.pixels(image), ground = Array(pixels[0..<3])
        var (left, right, top, bottom) = (Int.max, Int.min, Int.max, Int.min)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let at = (y * image.width + x) * 4
                guard (0..<3).contains(where: { abs(Int(pixels[at + $0]) - Int(ground[$0])) > 60 }),
                      matching(pixels[at], pixels[at + 1], pixels[at + 2]) else { continue }
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
            }
        }
        guard left <= right else { return .null }
        return CGRect(x: CGFloat(left) / Self.scale - 16, y: CGFloat(top) / Self.scale - 16,
                      width: CGFloat(right - left + 1) / Self.scale, height: CGFloat(bottom - top + 1) / Self.scale)
    }

    /// A side larger than the family is drawn at its size, pushing what is beside it off; a side
    /// left out takes the room, an image's beside it included.
    func testAShapesSidesAreItsOwnOrTheRoomThereIs() throws {
        let red = WidgetColour.hex(light: "#FF0000", dark: "#FF0000")
        func inked(_ node: WidgetNode) throws -> (width: Double, covered: Double) {
            let pixels = Self.pixels(try Self.render(node, family: .systemSmall, size: CGSize(width: 170, height: 170), dark: false))
            let across = 170 * Int(Self.scale)
            let reds = (0..<(pixels.count / 4)).filter { pixels[$0 * 4] > 200 && pixels[$0 * 4 + 1] < 60 && pixels[$0 * 4 + 2] < 60 }
            let xs = Set(reds.map { $0 % across })
            return (Double(xs.count) / Double(Self.scale), Double(reds.count) / Double(Self.scale * Self.scale))
        }
        let wide = WidgetNode.stack(.init(axis: .hstack, children: [.text(.init(text: "Go")), .shape(.init(colour: red, width: 400, height: 10))]))
        XCTAssertEqual(try inked(wide).width, 170, accuracy: 1, "a 400-point side was not drawn at its size")
        let beside = WidgetNode.stack(.init(axis: .hstack, children: [.image(.init(name: "photo")), .shape(.init(colour: red, height: 10))]))
        // All of the row but the stack's spacing, which stays beside the image drawn at no width.
        XCTAssertEqual(try inked(beside).width, 138 - 8, accuracy: 2, "a side left out did not take the image's room")
    }

    /// #1040: an x label is centred on its number where the chart's own scale puts it, which a
    /// marker's dot at the same x shows, and is moved in only where centring would take it past
    /// the chart. Pinned at the fraction of its width its number is along the axis, the labels from
    /// 6 to 21 sit points off their dots and this fails.
    func testAnXLabelIsCentredOnItsNumberOnThePlotsScale() throws {
        typealias Chart = WidgetNode.Chart
        let grey: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
        for hour in stride(from: 3, through: 21, by: 3) {
            let at = Double(hour)
            var chart = Chart(series: [.init(points: [.init(x: 3, y: 2), .init(x: 23, y: 2)], colour: Self.green)],
                              markers: [.init(at: .init(x: at, y: 8), colour: Self.red)],
                              x: .init(min: 3, max: 23), y: Self.tenth)
            chart.x.labels = [.init(at: at, text: String(format: "%02d", hour))]
            let label = try ink(in: chart, matching: grey).box, dot = try ink(0, in: chart).box
            XCTAssertFalse(label.isNull, "\(hour) drew no label")
            if dot.midX - label.width / 2 < 0 {
                XCTAssertEqual(label.minX, 0, accuracy: 1.5, "\(hour) is not flush with the chart's start")
            } else {
                XCTAssertEqual(label.midX, dot.midX, accuracy: 1, "\(hour) is not centred on its dot")
            }
        }
    }

    /// #1040's ticks: with `ticks`, a short stroke at each label's number on the chart's own scale,
    /// as long as asked, between the plot and the label, and no axis line; without it, none. A
    /// label of a space draws no ink, so the grey left is the tick alone.
    func testAnAxisDrawsATickAtEachLabelOnThePlotsScale() throws {
        typealias Chart = WidgetNode.Chart
        let grey: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
        func ticked(_ hour: Double, text: String = " ", ticks: Double? = WidgetDocument.tickLength) -> Chart {
            var chart = Chart(series: [.init(points: [.init(x: 3, y: 5), .init(x: 23, y: 5)], colour: Self.green)],
                              markers: [.init(at: .init(x: hour, y: 8), colour: Self.red)],
                              x: .init(min: 3, max: 23), y: Self.tenth)
            chart.x.labels = [.init(at: hour, text: text)]
            chart.x.ticks = ticks
            return chart
        }
        for hour in stride(from: 3.0, through: 21, by: 3) {
            let tick = try ink(in: ticked(hour), matching: grey).box, dot = try ink(0, in: ticked(hour)).box
            XCTAssertFalse(tick.isNull, "\(hour) drew no tick")
            if hour == 3 { XCTAssertLessThan(tick.minX, 1, "3's tick is not at the plot's start") }
            else { XCTAssertEqual(tick.midX, dot.midX, accuracy: 1, "\(hour)'s tick is not at its dot") }
            XCTAssertEqual(tick.height, WidgetDocument.tickLength, accuracy: 1)
            XCTAssertLessThanOrEqual(tick.width, 2, "\(hour)'s tick is an axis line, or not a tick")
        }
        XCTAssertEqual(try ink(in: ticked(12, ticks: 10), matching: grey).box.height, 10, accuracy: 1)
        XCTAssertTrue(try ink(in: ticked(12, ticks: nil), matching: grey).box.isNull, "a tick drawn without ticks")
        let tick = try ink(in: ticked(12), matching: grey).box, both = try ink(in: ticked(12, text: "12"), matching: grey).box
        XCTAssertEqual(both.minY, tick.minY, accuracy: 0.5, "the label is not under its tick")
        XCTAssertGreaterThan(both.maxY, tick.maxY + 4, "the label is not under its tick")
        XCTAssertEqual(both.midX, tick.midX, accuracy: 1, "the label is not centred on its tick")
        // At the longest tick the label is still wholly past it: the row under the plot keeps the
        // tick's length as well as the label's height.
        // At the plot's ends the tick is held inside the chart, drawn whole rather than half clipped.
        for end in [3.0, 23] {
            XCTAssertEqual(try ink(in: ticked(end), matching: grey).box.width, WidgetChartView.tickWidth, accuracy: 0.3, "\(end)'s tick is clipped")
        }
        let long = try ink(in: ticked(12, ticks: 12), matching: grey).box
        let label = try ink(in: ticked(12, text: "12", ticks: nil), matching: grey).box
        let under = try ink(in: ticked(12, text: "12", ticks: 12), matching: grey).box
        XCTAssertGreaterThanOrEqual(under.maxY, long.maxY + label.height, "the label is drawn over its 12 pt tick")

        var level = Chart(series: [.init(points: [.init(x: 0, y: 5), .init(x: 10, y: 5)], colour: Self.green)], x: Self.tenth, y: Self.tenth)
        level.y.labels = [.init(at: 5, text: " ")]
        level.y.ticks = 6
        let side = try ink(in: level, matching: grey).box, line = try ink(1, in: level).box
        XCTAssertEqual(side.midY, line.midY, accuracy: 1, "the y tick is not at its number")
        XCTAssertEqual(side.width, 6, accuracy: 1)
        XCTAssertLessThanOrEqual(side.maxX, line.minX + 0.5, "the y tick is not before the plot")
    }

    /// topo-pm's ruling on #1040: where a marker's words meet a label on both sides of its dot,
    /// the label is not drawn and its tick is. #1056's chart squeezed under a 116 pt row, "19°"
    /// over "12": the only grey left is the tick, its length tall and one point wide, at 12.
    func testALabelNotDrawnKeepsItsTick() throws {
        typealias Chart = WidgetNode.Chart
        let grey: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
        var chart = Chart(series: [.init(points: [.init(x: 6, y: 12), .init(x: 12, y: 19), .init(x: 24, y: 11)], colour: Self.blue)],
                          markers: [.init(at: .init(x: 12, y: 19), text: "19°", side: .above, colour: Self.green)],
                          x: .init(min: 6, max: 24), y: .init(min: 8, max: 21))
        chart.x.labels = [.init(at: 12, text: "12")]
        chart.x.ticks = WidgetDocument.tickLength
        let squeezed = WidgetNode.stack(.init(axis: .vstack, children: [.shape(.init(colour: Self.blue, height: 116)), .chart(chart)], spacing: 0))
        let tick = try ink(in: squeezed, matching: grey).box
        XCTAssertFalse(tick.isNull, "the tick of a label not drawn was not drawn")
        XCTAssertEqual(tick.height, WidgetDocument.tickLength, accuracy: 1, "12 was drawn, or its tick was not: \(tick)")
        XCTAssertLessThanOrEqual(tick.width, 2)
    }

    /// #1056: a marker's words never print over an axis label, wherever its dot is and on either
    /// side, at every family's size and with the plot squeezed to a few points; a label is dropped
    /// only when they print over it; they lie over a tick only when both sides of the dot meet a
    /// label or a tick; and a label they do not meet is drawn. Without the step that moves the words or drops the label they meet,
    /// a marker on the plot's floor writes over the label under it, and this fails.
    func testAMarkersWordsAndALabelNeverShareAPoint() {
        let label = CGSize(width: 12, height: 11), words = CGSize(width: 22, height: 12)
        for (family, size) in Self.families {
            for plotHeight in [2, 8, 20, size.height - label.height - WidgetChartView.labelGap] {
                let frame = CGRect(origin: .zero, size: size)
                let plot = CGRect(x: 20, y: 0, width: size.width - 20, height: max(0, plotHeight))
                let xs = stride(from: 0, through: plot.width, by: plot.width / 6).map { (at: $0, size: label) }
                let ys = [0, plot.height / 2, plot.height].map { (at: $0, size: label) }
                let clear = ChartMarks.place(frame: frame, plot: plot, x: xs, y: ys, markers: [])
                for column in xs.map(\.at) + [plot.width / 12] {
                    for floor in [plot.minY, plot.midY, plot.maxY] {
                        for (side, ticks) in [(ChartMarks.Side.above, (x: CGFloat(0), y: CGFloat(0))), (.below, (0, 0)), (.above, (4, 4)), (.below, (12, 12))] {
                            let dot = CGPoint(x: plot.minX + column, y: floor)
                            let placed = ChartMarks.place(frame: frame, plot: plot, x: xs, y: ys, ticks: ticks,
                                                          markers: [(dot: dot, side: side, size: words)])
                            let unmet = ChartMarks.place(frame: frame, plot: plot, x: xs, y: ys, ticks: ticks, markers: []).labels
                            let drawnWords = placed.markers[0], at = "\(family.rawValue), plot \(plotHeight) high, ticks \(ticks.0): words at \(dot) \(side)"
                            for case let drawn? in placed.labels {
                                XCTAssertFalse(ChartMarks.overlap(drawn, drawnWords), "\(at) meet a label at \(drawn)")
                            }
                            // A label is given up only to words that print over it.
                            for (index, drawn) in placed.labels.enumerated() where drawn == nil {
                                XCTAssertTrue(unmet[index].map { ChartMarks.overlap($0, drawnWords) } ?? false, "\(at): label \(index) dropped, not met")
                            }
                            // Words lie over a tick only where both sides of the dot meet a label or one.
                            let ticked = ChartMarks.tickRects(plot: plot, x: xs.map(\.at), y: ys.map(\.at), ticks: ticks)
                            if ticked.contains(where: { ChartMarks.overlap($0, drawnWords) }) {
                                for each in [ChartMarks.Side.above, .below] {
                                    let bare = ChartMarks.place(frame: frame, plot: plot, x: [], y: [], markers: [(dot: dot, side: each, size: drawnWords.size)]).markers[0]
                                    XCTAssertTrue(unmet.contains { $0.map { ChartMarks.overlap($0, bare) } ?? false } || ticked.contains { ChartMarks.overlap($0, bare) },
                                                  "\(at) lie over a tick with the \(each) side clear")
                                }
                            }
                            for rect in placed.labels.compactMap({ $0 }) + placed.markers {
                                XCTAssertTrue(frame.insetBy(dx: -0.01, dy: -0.01).contains(rect), "\(rect) is past the chart")
                            }
                        }
                    }
                }
                XCTAssertFalse(clear.labels.contains(nil), "a label no words meet was not drawn")
            }
        }
    }

    /// A y label at the column's full width stays before its tick: it is offered the column less
    /// the tick, so at the share's cap it ends where the gap before the tick begins. Offered the
    /// whole column, it is pushed back into the frame over its tick, and this fails.
    func testAYLabelAtTheCapStaysOffItsTick() throws {
        for (family, size) in Self.families {
            for length in [CGFloat(4), 12] {
                let plotWidth = size.width * (1 - WidgetChartView.yLabelShare) - WidgetChartView.labelGap
                let plot = CGRect(x: size.width - plotWidth, y: 0, width: plotWidth, height: size.height)
                let width = ChartMarks.yLabelWidth(beside: plotWidth, ticks: length)
                let placed = ChartMarks.place(frame: CGRect(origin: .zero, size: size), plot: plot, x: [],
                                              y: [(at: plot.height / 2, size: CGSize(width: width, height: 11))], ticks: (0, length), markers: [])
                let tick = ChartMarks.tickRects(plot: plot, x: [], y: [plot.height / 2], ticks: (0, length))[0]
                XCTAssertLessThanOrEqual(placed.labels[0]?.maxX ?? .infinity, tick.minX - WidgetChartView.labelGap + 0.01,
                                         "\(family.rawValue), ticks \(length): the label reaches its tick")
            }
        }
        // Drawn: a label cut short at the cap ends before its 12 pt tick, which the chart's layout
        // offers it the column less. The label's ink is what it adds to the same chart labelled
        // with blank braille cells, as wide and so laid out the same, whose only grey is the tick.
        typealias Chart = WidgetNode.Chart
        let grey: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
        func capped(_ text: String) -> WidgetNode {
            var chart = Chart(series: [.init(points: [.init(x: 0, y: 5), .init(x: 10, y: 5)], colour: Self.green)], x: Self.tenth, y: Self.tenth)
            chart.y.labels = [.init(at: 5, text: text)]
            chart.y.ticks = 12
            return .chart(chart)
        }
        let blank = capped(String(repeating: "\u{2800}", count: 40))
        let tick = try ink(in: blank, matching: grey).box
        let label = try added(in: capped(String(repeating: "W", count: 24)), past: blank)
        XCTAssertFalse(tick.isNull || label.isNull, "no tick or no label was drawn")
        XCTAssertLessThanOrEqual(label.maxX, tick.minX + 0.5, "the capped y label is drawn over its tick: \(label) against \(tick)")
    }

    /// Labels are centred on the scale's positions and held inside the frame; words that meet a
    /// label go to the other side when it is clear there, so the label stays.
    func testChartMarksCentreAndHoldEachLabel() throws {
        let frame = CGRect(x: 0, y: 0, width: 200, height: 100), plot = CGRect(x: 0, y: 0, width: 200, height: 88)
        let size = CGSize(width: 10, height: 10)
        let placed = ChartMarks.place(frame: frame, plot: plot, x: [(at: 0, size: size), (at: 100, size: size), (at: 198, size: size)],
                                      y: [], markers: [])
        XCTAssertEqual(placed.labels, [CGRect(x: 0, y: 90, width: 10, height: 10), CGRect(x: 95, y: 90, width: 10, height: 10),
                                       CGRect(x: 190, y: 90, width: 10, height: 10)])
        let moved = ChartMarks.place(frame: frame, plot: plot, x: [(at: 100, size: size)], y: [],
                                     markers: [(dot: CGPoint(x: 100, y: 84), side: .below, size: size)])
        XCTAssertNotNil(moved.labels[0], "the label was dropped where the words fit above")
        XCTAssertLessThan(moved.markers[0].maxY, 84)
        // The corner the axes share: a y label at the plot's foot is held within its height, so it
        // and an x label at its start share no point. Held only to the frame, they overlap.
        let corner = CGRect(x: 20, y: 0, width: 180, height: 50)
        let both = ChartMarks.place(frame: frame, plot: corner, x: [(at: 0, size: CGSize(width: 12, height: 11))],
                                    y: [(at: 50, size: CGSize(width: 12, height: 11))], markers: [])
        let (x, y) = (try XCTUnwrap(both.labels[0]), try XCTUnwrap(both.labels[1]))
        XCTAssertFalse(ChartMarks.overlap(x, y), "the lowest y label at \(y) meets the first x label at \(x)")
        XCTAssertLessThanOrEqual(y.maxY, corner.maxY)
    }

    /// #1056 as the widget draws it: a chart left a few points under a tall row, and one with room,
    /// with a marker at the top of its range whose words go above it (the example's "19°" over
    /// "12") and one on its floor whose words go below it, into the label row. The words' own ink
    /// (what the marker with words draws past the same marker without) is apart from every drawn
    /// label's ink. With room, the floor's words go above their dot and every label is drawn;
    /// squeezed, both sides meet "12", which is not drawn, and the other three are. With the words
    /// left on their side and no label dropped, the floor's words print over "12", and this fails.
    func testAMarkersWordsStayOffALabelInASqueezedChart() throws {
        typealias Chart = WidgetNode.Chart
        let grey: (UInt8, UInt8, UInt8) -> Bool = { abs(Int($0) - Int($1)) < 30 && abs(Int($1) - Int($2)) < 30 }
        for (row, y, side, labels) in [(116.0, 19.0, Chart.Marker.Side.above, 3), (116, 8, .below, 3), (80, 8, .below, 4)] {
            func squeezed(_ chart: Chart) -> WidgetNode {
                .stack(.init(axis: .vstack, children: [.shape(.init(colour: Self.blue, height: row)), .chart(chart)], spacing: 0))
            }
            var chart = Chart(series: [.init(points: [.init(x: 6, y: 12), .init(x: 12, y: 19), .init(x: 24, y: 11)], colour: Self.blue)],
                              markers: [.init(at: .init(x: 12, y: y), text: "\(Int(y))°", side: side, colour: Self.green)],
                              x: .init(min: 6, max: 24), y: .init(min: 8, max: 21))
            var drawn = 0
            for hour in [6, 12, 18, 24] {
                chart.x.labels = [.init(at: Double(hour), text: String(format: "%02d", hour))]
                var bare = chart
                bare.markers[0].text = nil
                let label = try ink(in: squeezed(chart), matching: grey).box
                // A label not drawn shares no point with anything.
                guard !label.isNull else { continue }
                drawn += 1
                let words = try added(in: squeezed(chart), past: squeezed(bare))
                XCTAssertFalse(words.isNull, "\(side): no words drawn")
                XCTAssertFalse(ChartMarks.overlap(label, words), "\(side): the words at \(words) print over \(hour) at \(label)")
            }
            XCTAssertEqual(drawn, labels, "\(row) pt row, \(side): \(drawn) labels drawn")
        }
    }

    private static let still = Date(timeIntervalSince1970: 1_907_150_400)

    /// #1056's medium widget: a photo row, a row of shapes, glyphs, a gauge and a bar, a row of
    /// controls and a chart, which leave the chart a few points of plot. Both sides of the
    /// chart's "19°" dot meet its "12" label there.
    static let squeezed = #"""
    {
      "version": 1,
      "tint": "surface",
      "families": {
        "systemMedium": {
          "kind": "vstack", "spacing": 6, "alignment": "leading",
          "children": [
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "topo", "pose": "writing"},
              {"kind": "vstack", "alignment": "leading", "children": [
                {"kind": "text", "id": "greeting", "text": "Good morning", "style": "headline", "colour": "primary"},
                {"kind": "text", "text": "Updated", "date": "2030-06-15T12:00:00Z", "dateStyle": "relative", "style": "caption", "colour": "textMuted"}
              ]},
              {"kind": "spacer"},
              {"kind": "image", "name": "photo", "fit": "fill", "corner": 8}
            ]},
            {"kind": "divider"},
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "shape", "shape": "capsule", "colour": "highlight", "width": 4, "height": 24},
              {"kind": "zstack", "children": [
                {"kind": "glyph", "symbol": "circle.fill", "colour": "surface", "size": 24},
                {"kind": "glyph", "symbol": "sun.max.fill", "colour": "highlight", "size": 18}
              ]},
              {"kind": "gauge", "value": 18, "min": 0, "max": 30, "label": "°C", "style": "circularCapacity"},
              {"kind": "progress", "value": 0.4, "colour": "signal", "thickness": 5, "track": "border",
               "mark": {"from": "2030-06-15T09:00:00Z", "to": "2030-06-15T14:00:00Z"}}
            ]},
            {"kind": "hstack", "spacing": 8, "children": [
              {"kind": "button", "id": "hi", "label": [{"kind": "text", "text": "Say hi"}],
               "action": {"kind": "turn", "say": "hi from the widget"}},
              {"kind": "toggle", "id": "lamp", "on": false,
               "label": [{"kind": "glyph", "symbol": "lightbulb"}, {"kind": "text", "text": "Lamp"}],
               "action": {"kind": "run", "topo": ["home", "set", "ACCESSORY-ID", "power"]}},
              {"kind": "link", "id": "open", "label": [{"kind": "text", "text": "Open"}], "action": {"kind": "open"}}
            ]},
            {"kind": "chart",
             "series": [{"points": [[6, 12], [12, 19], [18, 16], [24, 11]], "colour": "primary"},
                        {"points": [[6, 10], [12, 16], [18, 15], [24, 12]], "colour": "secondary", "width": 1, "dashed": true}],
             "band": {"points": [[6, 9, 14], [12, 14, 21], [18, 12, 19], [24, 8, 13]]},
             "markers": [{"x": 12, "y": 19, "text": "19°", "colour": "signal"}],
             "x": {"labels": [{"at": 6, "text": "06"}, {"at": 12, "text": "12"}, {"at": 18, "text": "18"}, {"at": 24, "text": "24"}], "ticks": true},
             "y": {"min": 5, "max": 25}}
          ]
        },
        "systemSmall": {
          "kind": "vstack", "spacing": 6, "children": [
            {"kind": "button", "id": "treat", "label": [{"kind": "glyph", "symbol": "pawprint"}, {"kind": "text", "text": "Treat"}],
             "action": {"kind": "request", "method": "POST", "url": "http://homeassistant.local:8123/api/services/script/turn_on",
                        "headers": {"Authorization": "${secret:ha-token}", "Content-Type": "application/json"},
                        "body": "{\"entity_id\": \"script.give_daphne_a_treat\"}"}},
            {"kind": "button", "id": "tea", "label": [{"kind": "glyph", "symbol": "timer"}, {"kind": "text", "text": "Tea"}],
             "action": {"kind": "run", "topo": ["timer", "3m", "Tea"]}},
            {"kind": "button", "id": "podcasts", "label": [{"kind": "glyph", "symbol": "headphones"}, {"kind": "text", "text": "Podcasts"}],
             "action": {"kind": "url", "url": "shortcuts://run-shortcut?name=Play%20Podcasts"}}
          ]
        },
        "accessoryRectangular": {
          "kind": "vstack", "alignment": "leading", "children": [
            {"kind": "text", "text": "Topo", "style": "headline"},
            {"kind": "text", "text": "Nothing private here", "style": "caption"}
          ]
        },
        "accessoryInline": {"kind": "hstack", "children": [
          {"kind": "glyph", "symbol": "sparkles"}, {"kind": "text", "text": "Topo"}
        ]}
      },
      "timeline": [
        {"at": "2030-06-15T12:00:00Z", "set": {"greeting": {"text": "Good afternoon"}}},
        {"at": "2030-06-15T18:00:00Z", "set": {"greeting": {"text": "Good evening", "colour": "secondary"}}}
      ]
    }
    """#

    /// #1056 itself: `squeezed`'s medium widget, drawn whole at the medium size. The ink "19°"
    /// adds is apart from the ink each drawn x label adds, and the labels drawn are exactly "06",
    /// "18" and "24": both sides of its dot meet "12", which alone is not drawn.
    func testTheSqueezedMarkerPrintsOverNoLabel() throws {
        let document = WidgetDocument.read(Self.squeezed).document
        let tree = try XCTUnwrap(document.tree(for: .systemMedium))
        guard case .stack(var root) = tree, case .chart(let chart) = root.children.last else { return XCTFail("the chart moved") }
        func with(_ change: (inout WidgetNode.Chart) -> Void) -> WidgetNode {
            var changed = chart
            change(&changed)
            root.children[root.children.count - 1] = .chart(changed)
            return .stack(root)
        }
        let medium = try XCTUnwrap(Self.families.first { $0.0 == .systemMedium }?.1)
        let words = try added(in: with { _ in }, past: with { $0.markers[0].text = nil }, family: .systemMedium, size: medium)
        XCTAssertFalse(words.isNull, "the marker draws no words")
        var drawn: [String] = []
        for (index, label) in chart.x.labels.enumerated() {
            // The ink this label's words add to the whole widget, its tick kept in both (a label of a
            // space draws no ink): none where it is not drawn.
            let ink = try added(in: with { _ in }, past: with { $0.x.labels[index].text = " " }, family: .systemMedium, size: medium)
            if !ink.isNull {
                drawn.append(label.text)
                XCTAssertFalse(ChartMarks.overlap(ink, words), "19° at \(words) prints over \(label.text) at \(ink)")
            }
        }
        XCTAssertEqual(drawn, ["06", "18", "24"], "the labels drawn beside 19°")
        print("EXAMPLE-LABELS: drawn \(drawn), words at \(words)")
    }

    /// `topo widget example`'s medium widget prints its chart's marker clear of its own dot, at every
    /// phone's size for it, as written and after each of its steps. Mutant: the chart's y axis
    /// ending at 25, as `squeezed`'s does.
    func testTheExamplesMarkerIsClearOfItsDot() throws {
        let document = WidgetDocument.read(WidgetSlotEdits.example).document
        let looks = [("2030-06-15T09:00:00Z", "19°"), ("2030-06-15T13:00:00Z", "16°"), ("2030-06-15T19:00:00Z", "11°")]
        for (moment, text) in looks {
            let date = try XCTUnwrap(ISO8601DateFormatter().date(from: moment))
            let tree = try XCTUnwrap(document.tree(for: .systemMedium, at: date))
            guard case .stack(var root) = tree, case .chart(let chart) = root.children.last else { return XCTFail("the chart moved") }
            XCTAssertEqual(chart.markers.map(\.text), [text], "at \(moment)")
            func with(_ change: (inout WidgetNode.Chart) -> Void) -> WidgetNode {
                var changed = chart
                change(&changed)
                root.children[root.children.count - 1] = .chart(changed)
                return .stack(root)
            }
            for row in WidgetPreview.sizes {
                let medium = try XCTUnwrap(WidgetPreview.families(on: row.screen).first { $0.family == .systemMedium }?.size)
                let words = try added(in: with { _ in }, past: with { $0.markers[0].text = nil }, family: .systemMedium, size: medium)
                let dot = try added(in: with { $0.markers[0].text = nil }, past: with { $0.markers = [] }, family: .systemMedium, size: medium)
                XCTAssertFalse(words.isNull || dot.isNull, "\(medium): \(text) is not drawn")
                XCTAssertFalse(ChartMarks.overlap(words, dot), "\(medium): \(text) at \(words) prints over its dot at \(dot)")
            }
        }
    }

    /// Where `node` draws ink that `base`, the same tree less something, does not: the box of the
    /// pixels that differ, in points from the widget's padding.
    private func added(in node: WidgetNode, past base: WidgetNode, family: WidgetFamilyName = .systemSmall,
                       size: CGSize = CGSize(width: 170, height: 170)) throws -> CGRect {
        let image = try Self.render(node, family: family, size: size, dark: false, now: Self.still)
        let with = Self.pixels(image), without = Self.pixels(try Self.render(base, family: family, size: size, dark: false, now: Self.still))
        var (left, right, top, bottom) = (Int.max, Int.min, Int.max, Int.min)
        for y in 0..<image.height {
            for x in 0..<image.width {
                let at = (y * image.width + x) * 4
                guard (0..<3).contains(where: { abs(Int(with[at + $0]) - Int(without[at + $0])) > 60 }) else { continue }
                (left, right, top, bottom) = (min(left, x), max(right, x), min(top, y), max(bottom, y))
            }
        }
        guard left <= right else { return .null }
        return CGRect(x: CGFloat(left) / Self.scale - 16, y: CGFloat(top) / Self.scale - 16,
                      width: CGFloat(right - left + 1) / Self.scale, height: CGFloat(bottom - top + 1) / Self.scale)
    }

    /// The default written for a reply whose every word is a sentinel holds none of it on a
    /// lock-screen family: no field of the entry the provider makes for one carries the reply's
    /// text, and the picture it draws is the one it draws for a different reply at the same time.
    /// The home-screen families carry the first sentence, marked private.
    func testDefaultLockFamiliesHoldNoReply() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("default-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        let sentinel = "Zebracorn"
        let secret = Self.reply("\(sentinel) ate the \(sentinel) pie. \(sentinel) again.")
        let other = Self.reply("Nothing to see here. At all.")

        var pictures: [WidgetFamilyName: [UInt8]] = [:]
        for (reply, pass) in [(secret, 0), (other, 1)] {
            try store.writeDefault(DefaultSurface.document(reply))
            for (family, size) in Self.families {
                guard case .drawn(let node, let context, _, _) = SurfaceProvider.surface(slot: nil, family: family, at: Date(), store: store) else {
                    return XCTFail("\(family.rawValue): the default was not drawn")
                }
                if family.isAccessory {
                    XCTAssertFalse(String(describing: node).contains(sentinel), "\(family.rawValue) carries the reply")
                    XCTAssertFalse(String(describing: context).contains(sentinel), "\(family.rawValue)'s context carries the reply")
                    let drawn = Self.pixels(try Self.render(node, family: family, size: size, dark: false, privateText: context.privateText))
                    if pass == 0 { pictures[family] = drawn }
                    else { XCTAssertEqual(Self.changed(drawn, pictures[family] ?? []), 0, "\(family.rawValue) draws the reply") }
                } else if pass == 0 {
                    XCTAssertTrue(context.privateText, "\(family.rawValue): the reply is not marked private")
                    var words: [String] = []
                    node.walk { if case .text(let text) = $0 { words.append(text.text) } }
                    XCTAssertTrue(words.contains("\(sentinel) ate the \(sentinel) pie."), "\(family.rawValue) lacks the first sentence: \(words)")
                    XCTAssertFalse(words.contains { $0.contains("again") }, "\(family.rawValue) carries more than the first sentence")
                }
            }
        }
    }

    /// The default reads whole, with and without a reply, and is never a signed-out entry.
    func testTheDefaultReadsWhole() throws {
        for reply in [nil, Self.reply("Out tonight. The bins.")] {
            let document = DefaultSurface.document(reply)
            let reading = WidgetDocument.read(document.text, from: .store)
            XCTAssertEqual(reading.notes, [])
            for (family, _) in Self.families { XCTAssertNotNil(document.tree(for: family), family.rawValue) }
        }
    }

    /// `minutes` draws the number at the entry's own moment, as the same words written would be.
    func testMinutesAreDrawnAtTheEntrysMoment() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let size = CGSize(width: 170, height: 170)
        func drawn(_ text: WidgetNode.Text, at moment: Date) throws -> [UInt8] {
            Self.pixels(try Self.render(.text(text), family: .systemSmall, size: size, dark: false, now: moment))
        }
        let text = WidgetNode.Text(text: "Bus", date: now + 450, dateStyle: .minutes, past: "gone")
        let cases: [(TimeInterval, String)] = [(0, "Bus 7"), (30, "Bus 7"), (31, "Bus 6"), (420, "Bus 0"), (480, "Bus gone")]
        for (later, words) in cases {
            let moment = now + later
            XCTAssertEqual(Self.changed(try drawn(text, at: moment), try drawn(.init(text: words), at: moment)), 0, words)
        }
        XCTAssertGreaterThan(Self.changed(try drawn(text, at: now), try drawn(text, at: now + 31)), 0, "two moments, one picture")

        // With no entry to come after it, a time ahead is the system's to tick, and one gone is `past`.
        func alone(_ text: WidgetNode.Text) throws -> [UInt8] {
            Self.pixels(try Self.render(.text(text), family: .systemSmall, size: size, dark: false, standsAlone: true))
        }
        let ahead = Date() + 3600 + 1800
        XCTAssertGreaterThan(Self.changed(try alone(.init(date: ahead, dateStyle: .minutes)), try drawn(.init(date: ahead, dateStyle: .minutes), at: Date())), 0,
                             "a card that cannot count drew the number")
        XCTAssertEqual(Self.changed(try alone(.init(date: Date() - 300, dateStyle: .minutes, past: "gone")), try alone(.init(text: "gone"))), 0)
    }

    /// A control whose last run failed is drawn with its mark: each control of each fixture, marked,
    /// is another picture than the fixture unmarked.
    func testAFailedControlIsDrawnMarked() throws {
        for (family, size) in Self.families {
            let tree = try XCTUnwrap(Self.fixture(family).tree(for: family))
            var ids: [String] = []
            tree.walk { if case .control(let control) = $0 { ids.append(control.id) } }
            let plain = Self.pixels(try Self.render(tree, family: family, size: size, dark: false))
            for id in ids {
                let marked = Self.pixels(try Self.render(tree, family: family, size: size, dark: false, failed: [id]))
                // The mark is one size in points on every family, so it is counted in pixels, against the
                // tolerance's count on the large: its share of the wider extra large is smaller.
                let area = Double(marked.count / 4), large = 364 * 382 * Double(Self.scale * Self.scale)
                XCTAssertGreaterThan(Self.changed(marked, plain) * area, Self.changedTolerance * min(area, large), "\(family.rawValue): \(id) failed and drew no mark")
            }
        }
    }

    /// The comparison can fail for what it claims: with any one node taken out, the fixture is
    /// another picture than its reference.
    func testANodeTakenOutIsAnotherPicture() throws {
        guard !recording else { return }
        for (family, size) in Self.families {
            let tree = try XCTUnwrap(Self.fixture(family).tree(for: family))
            let name = "\(family.rawValue)-light"
            guard let url = referenceURL(name), let stored = UIImage(contentsOfFile: url.path)?.cgImage else {
                XCTFail("no reference \(name)"); continue
            }
            let expected = Self.pixels(stored)
            for path in Self.paths(tree) {
                let without = Self.removing(path, from: tree)
                let drawn = try Self.render(without, family: family, size: size, dark: false)
                let changed = Self.changed(Self.pixels(drawn), expected)
                XCTAssertGreaterThan(changed, Self.changedTolerance,
                                     "\(family.rawValue) without the node at \(path) is still its reference")
            }
        }
    }
}

/// When the default is written: for the newest reply the log brings, once each.
@MainActor
final class DefaultSurfaceTests: XCTestCase {
    private func turn(_ sequence: Int64, _ role: TurnRole, _ text: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("phone"), sequence: sequence), parents: [], role: role, text: text, at: Date())
    }

    /// A login ending by any path — here a takeover, the phase leaving signed in for idle — clears
    /// every surface and reloads every timeline; a launch that finds no login clears nothing.
    func testALoginEndingClearsTheSurfaces() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("default-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        var everything = 0
        let surface = DefaultSurface(store: { store },
                                     reloader: SurfaceReloader(reloadKind: { _ in }, reloadEverything: { everything += 1 },
                                                               schedule: { _, body in body() }),
                                     login: LoginLife())
        try store.write(WidgetDocument.read(WidgetTool.example).document, slot: "demo")
        surface.follow(from: .idle, to: .signedIn, latest: turn(2, .assistant, "Tonight."))
        XCTAssertNotNil(store.read(slot: SurfaceStore.defaultSlot))
        surface.follow(from: .idle, to: .idle, latest: nil)
        XCTAssertEqual(store.slots(), ["demo"], "a launch with no login took the surfaces")
        surface.follow(from: .signedIn, to: .idle, latest: nil)
        XCTAssertEqual(store.slots(), [])
        XCTAssertNil(store.read(slot: SurfaceStore.defaultSlot), "the default outlived the login")
        XCTAssertEqual(everything, 1, "WidgetCenter was not told to reload every timeline")
    }

    func testTheDefaultFollowsTheNewestReplyOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("default-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        var reloads = 0
        let surface = DefaultSurface(store: { store },
                                     reloader: SurfaceReloader(reloadKind: { _ in reloads += 1 }, reloadEverything: {},
                                                               schedule: { _, body in body() }))
        let turns = [turn(1, .person, "Bins?"), turn(2, .assistant, "Tonight. Out front."),
                     turn(3, .person, "Thanks"), turn(4, .assistant, "Any time.")]
        surface.launched(latest: nil)
        XCTAssertNotNil(store.read(slot: SurfaceStore.defaultSlot), "signed in with no reply yet draws nothing")
        // A read brings every reply in order; only the newest is the default.
        for reply in turns where reply.role == .assistant { surface.landed(reply, in: turns) }
        surface.landed(turns[3], in: turns)
        var words: [String] = []
        store.read(slot: SurfaceStore.defaultSlot)?.document.tree(for: .systemMedium)?.walk {
            if case .text(let text) = $0 { words.append(text.text) }
        }
        XCTAssertTrue(words.contains("Any time."), "\(words)")
        XCTAssertFalse(words.contains("Tonight."), "\(words)")
        XCTAssertEqual(reloads, 2, "one write on launch and one for the newest reply")
    }

    /// Signed out and in again: the sign-out took the default with it, and the sign-in writes it
    /// afresh rather than leaving every widget saying "Sign in on your phone".
    func testSigningBackInWritesTheDefaultAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("default-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        let reloader = SurfaceReloader(reloadKind: { _ in }, reloadEverything: {}, schedule: { _, _ in })
        let surface = DefaultSurface(store: { store }, reloader: reloader, login: LoginLife())
        surface.launched(latest: nil)
        surface.follow(from: .signedIn, to: .idle, latest: nil)
        XCTAssertNil(store.read(slot: SurfaceStore.defaultSlot))
        surface.launched(latest: nil)
        XCTAssertNotNil(store.read(slot: SurfaceStore.defaultSlot), "signed back in, and the widgets still say to sign in")
    }
}
