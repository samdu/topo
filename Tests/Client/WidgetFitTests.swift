import SwiftUI
import XCTest
@testable import Topo

/// The layout check (docs/widgets.md, *The layout check*): a document laid out in each family the
/// preview draws, at this phone's sizes, through the extension's own presentation, says what does
/// not fit, and the probes it lays the tree out with leave every pixel where it was.
@MainActor
final class WidgetFitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_580_360)

    private func document(_ json: String) throws -> WidgetDocument {
        let reading = WidgetDocument.read(json, from: .mind)
        guard case .read = reading.state else { throw XCTSkip("unread: \(json)") }
        return reading.document
    }

    private func advice(_ json: String, screen: CGSize = WidgetPreview.reference, typeSize: DynamicTypeSize = .large) throws -> [String] {
        try XCTUnwrap(WidgetFit.advice(try document(json), slot: "fit", at: now, on: WidgetPreview.Phone(screen: screen, typeSize: typeSize),
                                       images: { $0 == "photo" ? WidgetSnapshotTests.photo : nil }))
    }

    private func said(_ lines: [String], _ family: WidgetFamilyName) -> [String] {
        lines.filter { $0.hasPrefix("layout: \(family.rawValue): ") }
    }

    private static func small(_ children: String, spacing: Int? = nil) -> String {
        let spaced = spacing.map { #", "spacing": \#($0)"# } ?? ""
        return #"{"families": {"systemSmall": {"kind": "vstack"\#(spaced), "children": [\#(children)]}}}"#
    }

    private static func bar(_ height: Int) -> String { #"{"kind": "shape", "shape": "rectangle", "height": \#(height)}"# }

    /// Mutant: the root's probe telling the recorder nothing.
    func testATreeTallerThanItsFamilyIsSaid() throws {
        let lines = try advice(#"{"families": {"default": {"kind": "vstack", "children": [\#(Self.bar(200))]}}}"#)
        // A small widget has 138 points inside its margins, a large one 350.
        let small = said(lines, .systemSmall)
        XCTAssertEqual(small.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(small.first?.contains("the tree needs 138×200 pt and has 138×138 pt inside the widget's margins; what is past the widget's edge is cut off") == true,
                      lines.joined(separator: "\n"))
        XCTAssertEqual(said(lines, .systemMedium).count, 1, lines.joined(separator: "\n"))
        XCTAssertEqual(said(lines, .systemLarge), [], "a tree that fits the large widget was said not to")
    }

    /// Mutant: the text's probe telling the recorder nothing.
    func testATextCutShortIsSaid() throws {
        let lines = try advice(Self.small("""
            {"kind": "text", "text": "Short", "lines": 1},
            {"kind": "text", "id": "headline", "text": "A sentence far too long to sit on one line of a small widget", "lines": 1},
            {"kind": "text", "text": "Supercalifragilisticexpialidocious", "style": "title", "lines": 1}
            """))
        let small = said(lines, .systemSmall)
        XCTAssertEqual(small.count, 2, lines.joined(separator: "\n"))
        XCTAssertTrue(small.first?.contains(#"the text "A sentence far too long…" (id headline, at 0.1) is cut short"#) == true, small.joined(separator: "\n"))
        XCTAssertTrue(small.last?.contains(#"the text "Supercalifragilisticexpi…" (at 0.2) is cut short"#) == true, small.joined(separator: "\n"))
        XCTAssertEqual(lines.count, small.count, "a family the document does not fill was laid out")
        // A clock that fits is not said; a text with no words of its own is named by its place.
        XCTAssertEqual(try advice(Self.small(#"{"kind": "text", "text": "London", "clock": "Europe/London", "format": "h:mm a", "lines": 1}"#)), [])
        let recorder = WidgetFitRecorder()
        recorder.text(.init(path: "0.1", id: nil, words: "", needs: 40, has: 20))
        XCTAssertEqual(WidgetFit.said(recorder, family: .systemSmall),
                       ["layout: systemSmall: the text (at 0.1) is cut short: its words need 40 pt of height and it has 20"])
    }

    /// Mutant: the image's probe telling the recorder nothing.
    func testAnImageLeftNoRoomIsSaid() throws {
        let lines = try advice(Self.small(Self.bar(138) + #", {"kind": "image", "name": "photo"}"#, spacing: 0))
        XCTAssertEqual(lines, ["layout: systemSmall: the image photo (at 0.1) is left no room"])
    }

    /// Mutant: every phone laid out at the reference phone's sizes.
    func testAPhoneIsLaidOutAtItsOwnSizes() throws {
        let fits = Self.small(Self.bar(120))
        XCTAssertEqual(try advice(fits), [], "120 points were said not to fit the 138 inside a 170-point widget")
        let smaller = try advice(fits, screen: CGSize(width: 375, height: 667))
        XCTAssertEqual(smaller.count, 1, smaller.joined(separator: "\n"))
        XCTAssertTrue(smaller.first?.contains("and has 116×116 pt") == true, smaller.joined(separator: "\n"))
        // A screen the table does not list, turned, takes the row of the widest it lists no wider.
        XCTAssertEqual(WidgetPreview.families(on: CGSize(width: 874, height: 402)).first?.size, CGSize(width: 158, height: 158))
        XCTAssertEqual(WidgetPreview.families(on: CGSize(width: 300, height: 600)).first?.size, CGSize(width: 148, height: 148))
    }

    /// A family WidgetKit has drawn on this phone is laid out at its own size there, the smallest
    /// where it has more than one, whatever Apple's table says; one it has not, at the table's,
    /// said to be an estimate where the table does not list the phone. Mutants: the kept sizes not
    /// read; the largest taken.
    func testAFamilyDrawnHereIsLaidOutAtItsOwnSize() throws {
        let unlisted = WidgetPreview.Phone(screen: CGSize(width: 700, height: 1000), typeSize: .large)
        let phone = unlisted.drawing([.systemSmall: [CGSize(width: 150, height: 150), CGSize(width: 170, height: 170)]])
        let made = try document(#"{"families": {"default": {"kind": "vstack", "children": [\#(Self.bar(125))]}}}"#)
        let lines = try XCTUnwrap(WidgetFit.advice(made, slot: "fit", at: now, on: phone, images: { _ in nil }))
        XCTAssertEqual(said(lines, .systemSmall),
                       ["layout: systemSmall: the tree needs 118×125 pt and has 118×118 pt inside the widget's margins; it runs into the margins the system keeps clear"])
        XCTAssertEqual(try XCTUnwrap(WidgetFit.advice(made, slot: "fit", at: now, on: unlisted, images: { _ in nil })).filter { $0.contains("systemSmall") }, [])
        let tiles = WidgetPreview.tiles(made, slot: "fit", at: now, on: phone, appearance: .light, images: { _ in nil }).tiles
        let small = try XCTUnwrap(tiles.first { $0.surface == "systemSmall" }), medium = try XCTUnwrap(tiles.first { $0.surface == "systemMedium" })
        XCTAssertEqual(small.size, CGSize(width: 150, height: 150))
        XCTAssertTrue(small.notes.contains("the size this phone draws it at, the smallest; also 170×170 pt"), "\(small.notes)")
        XCTAssertFalse(small.approximate.contains { $0.contains("an estimate") }, "\(small.approximate)")
        XCTAssertEqual(medium.size, CGSize(width: 364, height: 170))
        XCTAssertTrue(medium.approximate.contains { $0.contains("an estimate until a Topo widget of this size is placed") }, "\(medium.approximate)")
    }

    /// What the extension keeps of the sizes WidgetKit draws at: each placed widget's, once, and
    /// none of the gallery's; one another phone or setting left behind goes. Mutants: the gallery's
    /// kept; a size kept again at every timeline; an old one never dropped by a write, or used past
    /// two weeks by a read; a placed widget's lapsing.
    func testTheSizesWidgetKitDrawsAtAreKept() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sizes-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        let small = CGSize(width: 158, height: 158), large = CGSize(width: 170, height: 170), day: TimeInterval = 24 * 60 * 60
        XCTAssertEqual(store.drawnSizes(now: now, placed: []), [:])
        SurfaceProvider.keepSize(small, family: .systemSmall, inGallery: true, store: store, now: now)
        SurfaceProvider.keepSize(CGSize(width: 700, height: 340), family: .systemExtraLarge, inGallery: false, store: store, now: now)
        XCTAssertEqual(store.drawnSizes(now: now, placed: []), [:])
        SurfaceProvider.keepSize(large, family: .systemSmall, inGallery: false, store: store, now: now)
        SurfaceProvider.keepSize(small, family: .systemSmall, inGallery: false, store: store, now: now)
        XCTAssertEqual(store.drawnSizes(now: now, placed: []), [.systemSmall: [small, large]])
        XCTAssertFalse(try store.keepSize(small, family: .systemSmall, now: now.addingTimeInterval(60)), "a size already kept was written again")
        SurfaceProvider.keepSize(large, family: .systemSmall, inGallery: false, store: store, now: now.addingTimeInterval(15 * day))
        XCTAssertEqual(store.drawnSizes(now: now.addingTimeInterval(15 * day), placed: []), [.systemSmall: [large]], "a size not drawn for two weeks was kept")
        XCTAssertFalse(try String(contentsOf: store.sizesURL, encoding: .utf8).contains("158"), "a write left a size not drawn for two weeks in the file")
        // With nothing of the family written since, it lapses all the same, unless a widget of the
        // family is still placed: WidgetKit may ask no more for one that nothing changes.
        let later = now.addingTimeInterval(30 * day)
        XCTAssertEqual(store.drawnSizes(now: later, placed: [.systemMedium]), [:], "a removed widget's size was used past two weeks")
        XCTAssertEqual(store.drawnSizes(now: later, placed: [.systemSmall]), [.systemSmall: [large]], "a placed widget's size lapsed")
        // They are in the slots' folder, and go with it at a sign-out.
        try store.removeEverything()
        XCTAssertEqual(store.drawnSizes(now: now, placed: []), [:], "a sign-out left the sizes")
    }

    /// A widget's words are laid out at the phone's text size. Mutant: the frame's text size left
    /// to the default.
    func testWordsAreLaidOutAtThePhonesTextSize() throws {
        let words = Self.small(#"{"kind": "text", "text": "Good morning", "lines": 1}"#)
        XCTAssertEqual(try advice(words), [])
        let large = try advice(words, typeSize: .accessibility3)
        XCTAssertEqual(large.count, 1, large.joined(separator: "\n"))
        XCTAssertTrue(large.first?.contains(#"the text "Good morning" (at 0.0) is cut short"#) == true, large.joined(separator: "\n"))
    }

    /// A screen read is kept for a call with no screen to read; with none ever read, the table's
    /// smallest row. A phone the table does not list says whose sizes it is drawn at. Mutants: a
    /// call with no scene laid out at the reference phone's sizes; the caption's line left out.
    func testAScreenNotReadIsTheLastOneRead() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "widget-fit-\(UUID().uuidString)"))
        XCTAssertEqual(WidgetPreview.Phone.remembered(nil, in: defaults), .zero)
        XCTAssertEqual(WidgetPreview.families(on: .zero).first?.size, CGSize(width: 148, height: 148))
        XCTAssertEqual(WidgetPreview.Phone.remembered(CGSize(width: 402, height: 874), in: defaults), CGSize(width: 402, height: 874))
        XCTAssertEqual(WidgetPreview.Phone.remembered(nil, in: defaults), CGSize(width: 402, height: 874))
        let document = try document(Self.small(Self.bar(20)))
        let tiles = WidgetPreview.tiles(document, slot: "fit", at: now, on: WidgetPreview.Phone(screen: CGSize(width: 402, height: 874), typeSize: .large),
                                        appearance: .light, images: { _ in nil }).tiles
        XCTAssertEqual(tiles.first?.size, CGSize(width: 158, height: 158))
        XCTAssertTrue(tiles.first?.approximate.contains { $0.contains("393×852 pt screen's sizes") } == true, "\(tiles.first?.approximate ?? [])")
        let listed = WidgetPreview.tiles(document, slot: "fit", at: now, on: .reference, appearance: .light, images: { _ in nil }).tiles
        XCTAssertFalse(listed.first?.approximate.contains { $0.contains("screen's sizes") } == true)
    }

    /// Past four lines a family says how many more there are.
    func testAFamilySaysAtMostFourLines() throws {
        let long = #"{"kind": "text", "text": "A sentence far too long to sit on one line", "lines": 1}"#
        let lines = try advice(Self.small(Array(repeating: long, count: 6).joined(separator: ", "), spacing: 0))
        XCTAssertEqual(lines.count, WidgetFit.linesPerFamily + 1, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.last, "layout: systemSmall: and 2 more")
    }

    /// A tree a little past its room runs into the system's margins, which are drawn; one past the
    /// margins is cut off at the widget's edge. Mutant: every tree past its room said to be cut off.
    func testATreeIntoTheMarginsIsNotCutOff() throws {
        // 150 points of a small widget's 138 run 6 into each 16-point margin.
        let lines = try advice(Self.small(Self.bar(150)))
        XCTAssertEqual(lines, ["layout: systemSmall: the tree needs 138×150 pt and has 138×138 pt inside the widget's margins; it runs into the margins the system keeps clear"])
    }

    /// `topo widget example`, the document the mind starts from, fits every family it fills on
    /// the largest phone and on the smallest, so the check says nothing of it.
    func testTheExampleFits() throws {
        XCTAssertEqual(try advice(WidgetSlotEdits.example), [])
        XCTAssertEqual(try advice(WidgetSlotEdits.example, screen: CGSize(width: 375, height: 667)), [])
    }

    /// A Home Screen button is laid out as the capsule a widget draws, 34 points tall, and not as
    /// its words alone, about 20. Mutant: the button naming no style.
    func testAButtonIsLaidOutAsItsCapsule() throws {
        let button = #"{"kind": "button", "id": "hi", "label": [{"kind": "text", "text": "Say hi"}], "action": {"kind": "turn"}}"#
        XCTAssertEqual(try advice(Self.small(Self.bar(103) + ", " + button, spacing: 0)), [])
        let lines = try advice(Self.small(Self.bar(110) + ", " + button, spacing: 0))
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.first?.contains("the tree needs 138×145 pt and has 138×138 pt") == true, lines.joined(separator: "\n"))
    }

    /// Mutant: the text's probe sized by its words with no line limit, as the hidden copy is.
    func testTheProbesMoveNoPixel() throws {
        let baseline = try document(#"""
        {"families": {"default": {"kind": "vstack", "children": [
          {"kind": "hstack", "alignment": "firstTextBaseline", "children": [
            {"kind": "text", "text": "Big", "style": "largeTitle"}, {"kind": "text", "text": "small words that wrap a while", "style": "caption2"}]},
          {"kind": "image", "name": "photo"},
          {"kind": "text", "text": "London", "clock": "Europe/London", "format": "HH:mm"},
          {"kind": "text", "text": "A sentence far too long to sit on one line of a widget", "lines": 1}]}}}
        """#)
        var documents = try WidgetPreview.referenceFamilies.map { try WidgetSnapshotTests.fixture($0.family) }
        documents.append(baseline)
        let images: (String) -> Data? = { $0 == "photo" ? WidgetSnapshotTests.photo : nil }
        for document in documents {
            for (family, size, _) in WidgetPreview.referenceFamilies {
                guard let surface = SurfaceProvider.surface(document: document, slot: "fit", family: family, at: now, images: images) else { continue }
                let recorder = WidgetFitRecorder()
                let probed = WidgetFitRoot(recorder: recorder) { SurfacePresentation(surface: surface) }.environment(\.widgetFit, recorder)
                let plain = try pixels(WidgetPreview.frame(SurfacePresentation(surface: surface), surface: surface, family: family, size: size, appearance: .light, typeSize: .large))
                let measured = try pixels(WidgetPreview.frame(probed, surface: surface, family: family, size: size, appearance: .light, typeSize: .large))
                // The clock draws the time now, so a minute turning between the two is drawn again.
                let again = { try self.pixels(WidgetPreview.frame(SurfacePresentation(surface: surface), surface: surface, family: family, size: size, appearance: .light, typeSize: .large)) }
                XCTAssertTrue(try plain == measured || again() == measured, "\(family.rawValue): the probes moved a pixel")
                XCTAssertNotNil(recorder.tree, "\(family.rawValue): the probes were not laid out")
            }
        }
    }

    private func pixels(_ view: some View) throws -> [UInt8] {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return WidgetSnapshotTests.pixels(try XCTUnwrap(renderer.cgImage))
    }
}
