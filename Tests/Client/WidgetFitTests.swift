import SwiftUI
import TopoTools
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

    private func advice(_ json: String, screen: CGSize = WidgetPreview.reference, typeSize: DynamicTypeSize = .large) async throws -> [String] {
        let found = await WidgetFit.check(try document(json), slot: "fit", at: now, on: WidgetPreview.Phone(screen: screen, typeSize: typeSize),
                                       images: { $0 == "photo" ? WidgetSnapshotTests.photo : nil })
        return try XCTUnwrap(found).advice
    }

    /// `XCTAssertEqual` of values already awaited, which its autoclosures cannot hold.
    private func same(_ lines: [String]?, _ expected: [String], _ message: String = "", line: UInt = #line) {
        XCTAssertEqual(lines, expected, message, line: line)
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
    func testATreeTallerThanItsFamilyIsSaid() async throws {
        let lines = try await advice(#"{"families": {"default": {"kind": "vstack", "children": [\#(Self.bar(200))]}}}"#)
        // A small widget has 138 points inside its margins, a large one 350.
        let small = said(lines, .systemSmall)
        XCTAssertEqual(small.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(small.first?.contains("the tree needs 138×200 pt and has 138×138 pt inside the widget's margins; what is past the widget's edge is cut off") == true,
                      lines.joined(separator: "\n"))
        XCTAssertEqual(said(lines, .systemMedium).count, 1, lines.joined(separator: "\n"))
        XCTAssertEqual(said(lines, .systemLarge), [], "a tree that fits the large widget was said not to")
    }

    /// Mutant: the text's probe telling the recorder nothing.
    func testATextCutShortIsSaid() async throws {
        let lines = try await advice(Self.small("""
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
        same(try await advice(Self.small(#"{"kind": "text", "text": "London", "clock": "Europe/London", "format": "h:mm a", "lines": 1}"#)), [])
        let recorder = WidgetFitRecorder()
        recorder.text(.init(path: "0.1", id: nil, words: "", needs: 40, has: 20))
        XCTAssertEqual(WidgetFit.faults(recorder, family: .systemSmall, charts: 0).map(\.words),
                       ["the text (at 0.1) is cut short: its words need 40 pt of height and it has 20"])
    }

    /// Mutant: the image's probe telling the recorder nothing.
    func testAnImageLeftNoRoomIsSaid() async throws {
        let lines = try await advice(Self.small(Self.bar(138) + #", {"kind": "image", "name": "photo"}"#, spacing: 0))
        XCTAssertEqual(lines, ["layout: systemSmall: the image photo (at 0.1) is left no room"])
    }

    /// A sized image holds its box (#1070), so one that does not fit is said as the tree's,
    /// and none is said to be left no room. Mutants: the size not drawn; a sized image probed.
    func testASizedImageWiderThanTheFamilyIsSaid() async throws {
        let lines = try await advice(Self.small(#"{"kind": "image", "name": "photo", "width": 300, "height": 12}"#))
        XCTAssertEqual(lines, ["layout: systemSmall: the tree needs 300×12 pt and has 138×138 pt inside the widget's margins; what is past the widget's edge is cut off"])
        let under = Self.small(Self.bar(138) + #", {"kind": "image", "name": "photo", "width": 12, "height": 12}"#, spacing: 0)
        same(try await advice(under), ["layout: systemSmall: the tree needs 138×150 pt and has 138×138 pt inside the widget's margins; it runs into the margins the system keeps clear"])
        // A thin one is as thin as it was asked to be, not left no room.
        same(try await advice(Self.small(#"{"kind": "image", "name": "photo", "width": 40, "height": 0.5}"#)), [])
    }

    /// Mutant: every phone laid out at the reference phone's sizes.
    func testAPhoneIsLaidOutAtItsOwnSizes() async throws {
        let fits = Self.small(Self.bar(120))
        same(try await advice(fits), [], "120 points were said not to fit the 138 inside a 170-point widget")
        let smaller = try await advice(fits, screen: CGSize(width: 375, height: 667))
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
    func testAFamilyDrawnHereIsLaidOutAtItsOwnSize() async throws {
        let unlisted = WidgetPreview.Phone(screen: CGSize(width: 700, height: 1000), typeSize: .large)
        let phone = unlisted.drawing([.systemSmall: [CGSize(width: 150, height: 150), CGSize(width: 170, height: 170)]])
        let made = try document(#"{"families": {"default": {"kind": "vstack", "children": [\#(Self.bar(125))]}}}"#)
        let advice = await WidgetFit.check(made, slot: "fit", at: now, on: phone, images: { _ in nil })?.advice
        let lines = try XCTUnwrap(advice)
        XCTAssertEqual(said(lines, .systemSmall),
                       ["layout: systemSmall: the tree needs 118×125 pt and has 118×118 pt inside the widget's margins; it runs into the margins the system keeps clear"])
        let estimated = await WidgetFit.check(made, slot: "fit", at: now, on: unlisted, images: { _ in nil })?.advice
        XCTAssertEqual(try XCTUnwrap(estimated).filter { $0.contains("systemSmall") }, [])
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
        XCTAssertEqual(store.drawnSizes(now: now, placed: []), [:])
        // The extra large is a family of its own, never a size of the large's.
        let wide = CGSize(width: 795, height: 378.5)
        let pad = SurfaceStore(folder: folder.appendingPathComponent("pad"))
        SurfaceProvider.keepSize(wide, family: .systemExtraLarge, inGallery: false, store: pad, now: now)
        XCTAssertEqual(pad.drawnSizes(now: now, placed: []), [.systemExtraLarge: [wide]])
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

    /// An iPhone draws no extra-large widget, so it lays out a tree written for one at the smallest
    /// iPad's size and says so, and says nothing of a default that only an iPad would draw there; an
    /// iPad lays both out at its own screen's. Mutants: the extra large left out on an iPhone, or
    /// laid out for every default there; the iPad's screen not read; the size not said.
    func testTheExtraLargeIsLaidOutForAnIPad() async throws {
        func tiles(_ json: String, on phone: WidgetPreview.Phone) throws -> [PreviewSheet.Tile] {
            WidgetPreview.tiles(try document(json), slot: "fit", at: now, on: phone, appearance: .light, images: { _ in nil }).tiles
        }
        func lines(_ json: String, on phone: WidgetPreview.Phone) async throws -> [String] {
            let found = await WidgetFit.check(try document(json), slot: "fit", at: now, on: phone, images: { _ in nil })
            return try XCTUnwrap(found).advice
        }
        func pad(_ width: CGFloat, _ height: CGFloat) -> WidgetPreview.Phone {
            WidgetPreview.Phone(screen: CGSize(width: width, height: height), typeSize: .large, isPad: true)
        }
        // 290 points of the 273.5 inside the smallest iPad's margins, and of a 13-inch one's 346.5.
        let own = #"{"families": {"systemExtraLarge": {"kind": "vstack", "children": [\#(Self.bar(290))]}}}"#
        let onPhone = try await lines(own, on: .reference)
        XCTAssertEqual(onPhone.count, 1, onPhone.joined(separator: "\n"))
        XCTAssertTrue(onPhone.first?.hasPrefix("layout: systemExtraLarge: at the smallest iPad's size, the tree needs 603×290 pt and has 603×274 pt") == true,
                      onPhone.joined(separator: "\n"))
        same(try await lines(own, on: pad(1366, 1024)), [], "a tree that fits this iPad was said not to")
        let drawn = try tiles(own, on: .reference)
        XCTAssertEqual(drawn.map(\.surface), ["systemExtraLarge"])
        XCTAssertEqual(drawn.first?.size, CGSize(width: 634.5, height: 305.5))
        XCTAssertTrue(drawn.first?.approximate.contains { $0.contains("the smallest iPad's") } == true, "\(drawn.first?.approximate ?? [])")

        let shared = #"{"families": {"default": {"kind": "vstack", "children": [\#(Self.bar(360))]}}}"#
        same(said(try await lines(shared, on: .reference), .systemExtraLarge), [], "an iPhone spoke of a widget it does not draw")
        XCTAssertFalse(try tiles(shared, on: .reference).contains { $0.surface == "systemExtraLarge" })
        let onPad = said(try await lines(shared, on: pad(1024, 1366)), .systemExtraLarge)
        XCTAssertEqual(onPad.count, 1, onPad.joined(separator: "\n"))
        XCTAssertTrue(onPad.first?.contains("and has 763×347 pt") == true && onPad.first?.contains("smallest iPad") == false, onPad.joined(separator: "\n"))

        // A listed iPad's size is Apple's; one the table does not list takes the row below it, said so.
        for (phone, size, estimated) in [(pad(1024, 1366), CGSize(width: 795, height: 378.5), false), (pad(834, 1210), CGSize(width: 715.5, height: 342), true)] {
            let tile = try XCTUnwrap(try tiles(shared, on: phone).first { $0.surface == "systemExtraLarge" })
            XCTAssertEqual(tile.size, size)
            XCTAssertEqual(tile.approximate.contains { $0.contains("does not list this iPad") }, estimated, "\(tile.approximate)")
        }
        // An iPad whose screen was never read takes the smallest, and is not said to be unlisted.
        let unread = try XCTUnwrap(try tiles(shared, on: pad(0, 0)).first { $0.surface == "systemExtraLarge" })
        XCTAssertEqual(unread.size, CGSize(width: 634.5, height: 305.5))
        XCTAssertTrue(unread.approximate.contains { $0.contains("has not been read yet") }, "\(unread.approximate)")
        XCTAssertFalse(unread.approximate.contains { $0.contains("does not list this iPad") }, "\(unread.approximate)")
        // One placed there is laid out at the size WidgetKit draws it at.
        let placed = pad(834, 1210).drawing([.systemExtraLarge: [CGSize(width: 700, height: 330)]])
        let kept = try XCTUnwrap(try tiles(shared, on: placed).first { $0.surface == "systemExtraLarge" })
        XCTAssertEqual(kept.size, CGSize(width: 700, height: 330))
        XCTAssertTrue(kept.notes.contains("the size this iPad draws it at"), "\(kept.notes)")
    }

    /// A widget's words are laid out at the phone's text size. Mutant: the frame's text size left
    /// to the default.
    func testWordsAreLaidOutAtThePhonesTextSize() async throws {
        let words = Self.small(#"{"kind": "text", "text": "Good morning", "lines": 1}"#)
        same(try await advice(words), [])
        let large = try await advice(words, typeSize: .accessibility3)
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
    func testAFamilySaysAtMostFourLines() async throws {
        let long = #"{"kind": "text", "text": "A sentence far too long to sit on one line", "lines": 1}"#
        let lines = try await advice(Self.small(Array(repeating: long, count: 6).joined(separator: ", "), spacing: 0))
        XCTAssertEqual(lines.count, WidgetFit.linesPerFamily + 1, lines.joined(separator: "\n"))
        XCTAssertEqual(lines.last, "layout: systemSmall: and 2 more")
    }

    /// A tree a little past its room runs into the system's margins, which are drawn; one past the
    /// margins is cut off at the widget's edge. Mutant: every tree past its room said to be cut off.
    func testATreeIntoTheMarginsIsNotCutOff() async throws {
        // 150 points of a small widget's 138 run 6 into each 16-point margin.
        let lines = try await advice(Self.small(Self.bar(150)))
        XCTAssertEqual(lines, ["layout: systemSmall: the tree needs 138×150 pt and has 138×138 pt inside the widget's margins; it runs into the margins the system keeps clear"])
    }

    /// `topo widget example`, the document the mind starts from, fits every family it fills on
    /// every phone, as written and from each of its steps, so the check says nothing of it. Each
    /// moment is the check's own `now`, so the pin does not lean on the check reaching the steps.
    func testTheExampleFits() async throws {
        let example = try document(WidgetSlotEdits.example)
        for moment in ["2030-06-15T09:00:00Z", "2030-06-15T13:00:00Z", "2030-06-15T19:00:00Z"] {
            let date = try Self.date(moment)
            for row in WidgetPreview.sizes {
                let phone = WidgetPreview.Phone(screen: row.screen, typeSize: .large)
                same(await WidgetFit.check(example, slot: "fit", at: date, on: phone, images: { _ in WidgetSnapshotTests.photo })?.advice, [],
                               "\(row.screen) at \(moment)")
            }
            // A family that draws nothing is said nothing of either, so each is held to be drawn.
            for family in [WidgetFamilyName.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular] {
                guard case .drawn? = SurfaceProvider.surface(document: example, slot: "fit", family: family, at: date, images: { _ in nil }) else {
                    XCTFail("\(family.rawValue) draws nothing at \(moment)")
                    continue
                }
            }
        }
    }

    private static func date(_ iso: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: iso)) }

    /// A small widget whose text `t` is `text` and becomes each of `steps`' words at its time.
    private static func stepped(_ text: String, _ steps: [(at: String, text: String)]) -> String {
        let changes = steps.map { #"{"at": "\#($0.at)", "set": {"t": {"text": "\#($0.text)"}}}"# }.joined(separator: ", ")
        return #"{"families": {"systemSmall": {"kind": "text", "id": "t", "text": "\#(text)", "lines": 1}}, "timeline": [\#(changes)]}"#
    }

    private static let long = "A sentence far too long to sit on one line"

    /// A step's words are laid out as they will be drawn, and what does not fit is said with the
    /// step's time. A step already past is not. Mutant: the steps not laid out.
    func testAStepThatDoesNotFitIsSaidWithItsTime() async throws {
        let made = try document(Self.stepped("Short", [("2030-06-15T12:00:00Z", "Still short"), ("2030-06-15T18:00:00Z", Self.long)]))
        XCTAssertEqual(made.steps.count, 2)
        let at = try Self.date("2030-06-15T18:00:00Z")
        let lines = await WidgetFit.check(made, slot: "fit", at: now, on: .reference, images: { _ in nil })?.advice ?? []
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.first?.hasPrefix(#"layout: systemSmall: from \#(ToolDates.write(at)), the text "A sentence far too long…" (id t, at 0) is cut short"#) == true,
                      lines.joined(separator: "\n"))
        let after = await WidgetFit.check(made, slot: "fit", at: at.addingTimeInterval(60), on: .reference, images: { _ in nil })?.advice ?? []
        XCTAssertEqual(after.count, 1)
        XCTAssertFalse(after.first?.contains("from ") == true, "a step already past was given a time: \(after)")
    }

    /// A node that does not fit now and from its steps too is said once, as it is now. Mutant:
    /// every moment's faults said.
    func testAFaultIsSaidOnceForAllItsMoments() async throws {
        let lines = try await advice(Self.stepped(Self.long, [("2030-06-15T12:00:00Z", Self.long + " at noon"), ("2030-06-15T18:00:00Z", Self.long + " at six")]))
        XCTAssertEqual(lines.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.first?.hasPrefix(#"layout: systemSmall: the text "A sentence"#) == true, lines.joined(separator: "\n"))
    }

    /// A tree cut off now and only into its margins from a step is said once, as cut off; one into
    /// its margins first and cut off later is said both times. Mutant: a tree said to be cut off
    /// said again for its margins.
    func testATreeCutOffIsNotSaidAgainForItsMargins() async throws {
        func tree(_ height: Int, then later: Int) -> String {
            #"{"families": {"systemSmall": {"kind": "shape", "id": "s", "shape": "rectangle", "height": \#(height)}}, "timeline": [{"at": "2030-06-15T12:00:00Z", "set": {"s": {"height": \#(later)}}}]}"#
        }
        let shrinks = try await advice(tree(200, then: 150))
        XCTAssertEqual(shrinks.count, 1, shrinks.joined(separator: "\n"))
        XCTAssertTrue(shrinks.first?.contains("is cut off") == true, shrinks.joined(separator: "\n"))
        let grows = try await advice(tree(150, then: 200))
        XCTAssertEqual(grows.count, 2, grows.joined(separator: "\n"))
        XCTAssertTrue(grows.first?.contains("runs into the margins") == true && grows.last?.contains("from ") == true
                      && grows.last?.contains("is cut off") == true, grows.joined(separator: "\n"))
    }

    private func check(_ json: String) async throws -> WidgetSlotEdits.LaidOut {
        let found = await WidgetFit.check(try document(json), slot: "fit", at: now, on: .reference, images: { _ in nil })
        return try XCTUnwrap(found)
    }

    /// A tree the document wrote is empty where every family that uses it draws its background
    /// alone, in light and in dark. A default that draws nothing on the Lock Screen's line alone,
    /// as every chart, gauge, shape and picture does, is not, and nor is a missing picture or a
    /// word its ground hides in one appearance. Mutants: a default empty where any family is; the light picture
    /// alone looked at; a family's own empty tree not told.
    func testATreeThatDrawsNothingAnywhereIsEmpty() async throws {
        let nothing = #"{"kind": "text", "text": " "}"#, word = #"{"kind": "text", "text": "Hello"}"#
        let own = try await check(#"{"families": {"systemSmall": \#(nothing), "default": \#(word)}}"#)
        XCTAssertEqual(own.empty, ["the systemSmall tree draws nothing"])
        XCTAssertEqual(own.blank, [.init(family: "systemSmall", line: "layout: systemSmall: its tree draws nothing here")])
        let both = try await check(#"{"families": {"systemSmall": \#(word), "default": {"kind": "vstack", "children": []}}}"#)
        XCTAssertEqual(both.empty, ["the default tree draws nothing in any family that uses it"])
        XCTAssertEqual(both.blank.map(\.family), ["systemMedium", "systemLarge", "accessoryCircular", "accessoryRectangular", "accessoryInline"])
        for tree in [Self.chart, #"{"kind": "gauge", "value": 3, "min": 0, "max": 9}"#, #"{"kind": "shape", "shape": "capsule", "height": 6}"#,
                     #"{"kind": "image", "name": "none"}"#, #"{"kind": "topo"}"#] {
            let found = try await check(#"{"families": {"default": \#(tree)}}"#)
            XCTAssertEqual(found.empty, [], tree)
            XCTAssertEqual(found.blank, [.init(family: "accessoryInline",
                                               line: "layout: accessoryInline: the default's tree draws nothing here: this family keeps one text and one glyph")], tree)
        }
        func painted(light: String, dark: String) -> String {
            ##"{"families": {"systemSmall": {"kind": "text", "text": "Hello", "colour": ["\##(light)", "\##(dark)"]}}, "tint": ["#FFFFFF", "#000000"]}"##
        }
        let dark = try await check(painted(light: "#FFFFFF", dark: "#FFFFFF"))
        XCTAssertEqual(dark.empty, [], "a word seen in dark alone")
        XCTAssertEqual(dark.blank.map(\.line), ["layout: systemSmall: its tree draws nothing here in light appearance"])
        let light = try await check(painted(light: "#000000", dark: "#000000"))
        XCTAssertEqual(light, WidgetSlotEdits.LaidOut(), "a word seen in light alone")
        let never = try await check(painted(light: "#FFFFFF", dark: "#000000"))
        XCTAssertEqual(never.empty, ["the systemSmall tree draws nothing"], "a word the colour of its ground")
    }

    /// A tree that draws nothing for part of the time is not empty, and is said with when. Mutant:
    /// empty judged by the moment of the call alone.
    func testATreeThatDrawsNothingForATimeIsSaid() async throws {
        let noon = "2030-06-15T12:00:00Z", at = ToolDates.write(try Self.date(noon))
        let fills = try await check(Self.stepped(" ", [(noon, "Noon")]))
        XCTAssertEqual(fills.empty, [])
        XCTAssertEqual(fills.blank.map(\.line), ["layout: systemSmall: its tree draws nothing here until \(at)"])
        let empties = try await check(Self.stepped("Now", [(noon, " ")]))
        XCTAssertEqual(empties.empty, [])
        XCTAssertEqual(empties.blank.map(\.line), ["layout: systemSmall: from \(at), its tree draws nothing here"])
    }

    /// Every stretch in which a tree draws nothing is said, and so is one it draws in dark alone,
    /// each with its own start and end; past four, a count. Mutants: the first stretch alone; the
    /// stretches seen in dark alone dropped where another draws nothing; no count.
    func testEveryBlankStretchIsSaid() async throws {
        let hours = try (12...20).map { ToolDates.write(try Self.date("2030-06-15T\($0):00:00Z")) }
        func step(_ hour: Int, _ text: String) -> (at: String, text: String) { ("2030-06-15T\(hour):00:00Z", text) }
        let twice = try await check(Self.stepped(" ", [step(12, "Noon"), step(18, " "), step(20, "Eight")]))
        XCTAssertEqual(twice.empty, [])
        XCTAssertEqual(twice.blank.map(\.line), ["layout: systemSmall: its tree draws nothing here until \(hours[0])",
                                                 "layout: systemSmall: from \(hours[6]), its tree draws nothing here until \(hours[8])"])
        // White words on a ground white in light and black in dark show in dark alone.
        let white = ##""colour": ["#FFFFFF", "#FFFFFF"]"##, black = ##""colour": ["#000000", "#FFFFFF"]"##
        let mixed = try await check(##"{"families": {"systemSmall": {"kind": "text", "id": "t", "text": " ", \##(white)}}, "tint": ["#FFFFFF", "#000000"], "timeline": [{"at": "2030-06-15T12:00:00Z", "set": {"t": {"text": "Noon"}}}, {"at": "2030-06-15T18:00:00Z", "set": {"t": {\##(black)}}}]}"##)
        XCTAssertEqual(mixed.empty, [])
        XCTAssertEqual(mixed.blank.map(\.line), ["layout: systemSmall: its tree draws nothing here until \(hours[0])",
                                                 "layout: systemSmall: from \(hours[0]), its tree draws nothing here in light appearance until \(hours[6])"])
        let five = try await check(Self.stepped(" ", (12...19).map { step($0, $0.isMultiple(of: 2) ? "Seen" : " ") }))
        XCTAssertEqual(five.blank.count, WidgetFit.linesPerFamily + 1)
        XCTAssertEqual(five.blank.last, .init(family: "systemSmall", line: "layout: systemSmall: and 1 more"))
    }

    /// Many steps' layouts leave the main actor to others between them. Mutant: no yield.
    func testTheCheckGivesUpTheMainActorBetweenLayouts() async throws {
        let made = try document(Self.stepped("Short", [("2030-06-15T12:00:00Z", "Noon"), ("2030-06-15T18:00:00Z", "Six")]))
        var order: [String] = []
        let other = Task { order.append("another's work") }
        _ = await WidgetFit.check(made, slot: "fit", at: now, on: .reference, images: { _ in nil })
        order.append("the check done")
        await other.value
        XCTAssertEqual(order, ["another's work", "the check done"])
    }

    private static let chart = #"{"kind": "chart", "id": "temp", "series": [{"points": [[0, 1], [1, 4], [2, 2]]}]}"#

    /// A chart whose lines are left less than `leastPlot` to be drawn in is said, one with it is
    /// not, and one left nothing at all is said too. Mutants: no least height; the chart's probe
    /// telling the recorder nothing; a chart never laid out not counted.
    func testAChartWithTooLittleRoomIsSaid() async throws {
        let least = Int(WidgetFit.leastPlot)
        same(try await advice(Self.small(Self.bar(138 - least) + ", " + Self.chart, spacing: 0)), [])
        same(try await advice(Self.small(Self.bar(138 - least + 6) + ", " + Self.chart, spacing: 0)),
                       ["layout: systemSmall: the chart (id temp, at 0.1) is squeezed: its lines have \(least - 6) pt of height and need \(least) to be read"])
        // Swift Charts never takes less than a point.
        same(try await advice(Self.small(Self.bar(137) + ", " + Self.chart, spacing: 0)),
             ["layout: systemSmall: the chart (id temp, at 0.1) is squeezed: its lines have 1 pt of height and need \(least) to be read"])
        XCTAssertEqual(WidgetFit.faults(WidgetFitRecorder(), family: .systemSmall, charts: 1).map(\.words), ["a chart is left no room"])
    }

    /// A Home Screen button is laid out as the capsule a widget draws, 34 points tall, and not as
    /// its words alone, about 20. Mutant: the button naming no style.
    func testAButtonIsLaidOutAsItsCapsule() async throws {
        let button = #"{"kind": "button", "id": "hi", "label": [{"kind": "text", "text": "Say hi"}], "action": {"kind": "turn"}}"#
        same(try await advice(Self.small(Self.bar(103) + ", " + button, spacing: 0)), [])
        let lines = try await advice(Self.small(Self.bar(110) + ", " + button, spacing: 0))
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
          {"kind": "hstack", "alignment": "firstTextBaseline", "children": [
            {"kind": "image", "name": "photo", "height": 12}, {"kind": "text", "text": "Arsenal"}]},
          {"kind": "text", "text": "London", "clock": "Europe/London", "format": "HH:mm"},
          {"kind": "text", "text": "A sentence far too long to sit on one line of a widget", "lines": 1}]}}}
        """#)
        let families = WidgetPreview.families(on: WidgetPreview.Phone.reference)
        var documents = try families.map { try WidgetSnapshotTests.fixture($0.family) }
        documents.append(baseline)
        let images: (String) -> Data? = { $0 == "photo" ? WidgetSnapshotTests.photo : nil }
        for document in documents {
            for (family, size, _) in families {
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
