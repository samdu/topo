import XCTest

// Built into the watch's suite as well, since the watch reads every record through this reader.
#if os(watchOS)
@testable import TopoWatch
#else
@testable import Topo
#endif

/// The widget document as `topo widget set` reads it: each value checked where it is read, a bad
/// field costing that field and no more, a bad node costing that node and no more, and the
/// budgets cutting the tree rather than refusing it.
final class WidgetDocumentTests: XCTestCase {
    private func read(_ node: String, family: String = "systemSmall", _ source: WidgetDocument.Source = .mind) -> WidgetDocument.Reading {
        WidgetDocument.read(#"{"version": 1, "families": {"\#(family)": \#(node)}}"#, from: source)
    }

    private func tree(_ reading: WidgetDocument.Reading, _ family: WidgetFamilyName = .systemSmall) throws -> WidgetNode {
        try XCTUnwrap(reading.document.families[family], "no tree kept: \(reading.notes)")
    }

    private func children(_ node: WidgetNode) throws -> [WidgetNode] {
        guard case .stack(let stack) = node else { XCTFail("not a stack: \(node)"); return [] }
        return stack.children
    }

    // MARK: Private values (#1073)

    /// `private` is read on every kind that draws a value or holds one, kept on that node, and
    /// written back, so the record and every copy carry it.
    func testPrivateIsReadOnEachKindAndKept() throws {
        let kinds = [
            #"{"kind": "text", "text": "72 bpm", "private": true}"#,
            #"{"kind": "glyph", "symbol": "heart.fill", "private": true}"#,
            #"{"kind": "image", "name": "photo", "private": true}"#,
            #"{"kind": "gauge", "value": 0.4, "private": true}"#,
            #"{"kind": "progress", "value": 0.4, "private": true}"#,
            #"{"kind": "shape", "colour": "signal", "width": 8, "height": 8, "private": true}"#,
            #"{"kind": "chart", "series": [{"points": [[0, 1], [1, 2]]}], "private": true}"#,
            #"{"kind": "vstack", "children": [], "private": true}"#,
        ]
        for json in kinds {
            let reading = read(json)
            XCTAssertEqual(reading.notes, [], json)
            let node = try tree(reading)
            XCTAssertTrue(node.marks.private, json)
            let kept = WidgetDocument.read(reading.document.text, from: .store)
            XCTAssertEqual(kept.notes, [], json)
            XCTAssertEqual(kept.document, reading.document, "the kept copy lost the mark: \(json)")
        }
        // Unmarked, and marked false, is today's node, with nothing written back.
        for json in [#"{"kind": "text", "text": "a"}"#, #"{"kind": "text", "text": "a", "private": false}"#] {
            let reading = read(json)
            XCTAssertEqual(reading.notes, [])
            XCTAssertFalse(try tree(reading).marks.private)
            XCTAssertFalse(reading.document.text.contains("private"), json)
        }
    }

    /// A mark that is not true or false costs the mark alone, and one on a kind that draws none of
    /// the person's values is said and the node stands.
    func testABadPrivateCostsItselfAlone() throws {
        let bad = read(#"{"kind": "text", "text": "72 bpm", "private": "yes"}"#)
        XCTAssertEqual(bad.notes, ["families.systemSmall.private is not true or false"])
        guard case .text(let text) = try tree(bad) else { return XCTFail("the text was dropped") }
        XCTAssertEqual(text.text, "72 bpm")
        XCTAssertFalse(text.marks.private)

        let spacer = read(#"{"kind": "vstack", "children": [{"kind": "spacer", "private": true}, {"kind": "text", "text": "a"}]}"#)
        XCTAssertEqual(spacer.notes, ["families.systemSmall.children[0].private is not read on a spacer, which draws none of the person's values; mark the node that does"])
        XCTAssertEqual(try children(try tree(spacer)).count, 2)

        // A node dropped for what it is says that alone, not its mark too.
        let dropped = read(#"{"kind": "vstack", "children": [{"kind": "image", "name": "Not A Name", "private": true}]}"#)
        XCTAssertEqual(dropped.notes.count, 1, "\(dropped.notes)")
        XCTAssertFalse(dropped.notes.contains { $0.contains("private") }, "\(dropped.notes)")
    }

    /// A document a slot's poll fetches (#1089) is read by the same reader, so its marks are read,
    /// kept in the text the poll record keeps, and read again from it as the drawing reads it.
    func testAPolledDocumentKeepsItsPrivateMarks() throws {
        let fetched = WidgetDocument.read(#"{"version": 1, "families": {"systemSmall": {"kind": "vstack", "children": [{"kind": "text", "text": "Balance"}, {"kind": "text", "text": "£1,204", "private": true}]}}}"#, polled: true)
        XCTAssertEqual(fetched.notes, [])
        let kept = WidgetDocument.read(fetched.document.text, from: .store, polled: true)
        XCTAssertEqual(kept.notes, [])
        let drawn = try children(XCTUnwrap(kept.document.tree(for: .systemSmall)))
        XCTAssertEqual(drawn.map(\.marks.private), [false, true], "the poll's kept copy lost the mark")
    }

    /// A stack's mark covers what is under it, and `accessoryInline`, which drops the stacks, keeps
    /// it on the text and the glyph it draws.
    func testAStacksMarkCoversItsChildrenAndOutlivesTheInlineLine() throws {
        let stack = #"{"kind": "hstack", "private": true, "children": [{"kind": "glyph", "symbol": "heart.fill"}, {"kind": "text", "text": "72 bpm"}]}"#
        var drawn: [Bool] = []
        try tree(read(stack)).walkMarked { _, marks in drawn.append(marks.private) }
        XCTAssertEqual(drawn, [true, true, true])

        let inline = read(stack, family: "accessoryInline")
        XCTAssertEqual(inline.notes, [])
        let line = try children(try tree(inline, .accessoryInline))
        XCTAssertEqual(line.map(\.marks.private), [true, true], "the inline line dropped the stack's mark")
        // The default drawn on accessoryInline is the same line.
        let fallback = read(stack, family: "default")
        let drawnInline = try XCTUnwrap(fallback.document.tree(for: .accessoryInline))
        XCTAssertEqual(try children(drawnInline).map(\.marks.private), [true, true])
    }

    /// A Home Screen family's mark is kept with advice, not a note: it is not refused, and is
    /// redacted only where the system draws that family locked. So is `default`'s, which draws on
    /// the Home Screen families a document leaves out. A lock-screen family's, and a kept copy's,
    /// are said nothing of.
    func testAPrivateMarkOnAHomeScreenFamilyIsAdvisedOn() throws {
        let marked = #"{"kind": "text", "text": "72 bpm", "private": true}"#
        for family in ["systemSmall", "systemMedium", "systemLarge", "systemExtraLarge"] {
            let reading = read(marked, family: family)
            XCTAssertEqual(reading.notes, [])
            XCTAssertEqual(reading.advice, ["families.\(family) marks a value private, and draws on the Home Screen, where it is redacted only where the system draws that family locked, by the person's settings"])
            XCTAssertEqual(read(marked, family: family, .store).advice, [])
        }
        for family in ["accessoryRectangular", "accessoryCircular"] {
            XCTAssertEqual(read(marked, family: family).advice, [], family)
        }
        XCTAssertEqual(read(marked, family: "default").advice.count, 1, "default draws on the Home Screen families left out")
        let covered = WidgetDocument.read(#"{"version": 1, "families": {"default": \#(marked), "systemSmall": {"kind": "divider"}, "systemMedium": {"kind": "divider"}, "systemLarge": {"kind": "divider"}}}"#)
        XCTAssertEqual(covered.advice, [], "default drawn on no Home Screen family of an iPhone's")
    }

    /// The extra large with no tree of its own draws `default`, and nothing where there is none:
    /// never `systemLarge`'s. Mutant: `tree(for:)` falling back to the large.
    func testTheExtraLargeNeverDrawsTheLarge() {
        let large = read(#"{"kind": "text", "text": "large"}"#, family: "systemLarge").document
        XCTAssertNil(large.tree(for: .systemExtraLarge))
        XCTAssertNil(large.tree(for: .systemExtraLarge, at: Date()))
        let both = WidgetDocument.read(#"{"families": {"default": {"kind": "divider"}, "systemLarge": {"kind": "spacer"}}}"#).document
        XCTAssertEqual(both.tree(for: .systemExtraLarge), .divider)
        XCTAssertEqual(both.tree(for: .systemExtraLarge, at: Date()), .divider)
    }

    // MARK: The hero (#1074)

    /// `accent` is read on every kind that takes `private`, kept on that node and written back.
    func testAccentIsReadAndKept() throws {
        for json in [#"{"kind": "text", "text": "72", "accent": true}"#, #"{"kind": "gauge", "value": 0.4, "accent": true}"#,
                     #"{"kind": "image", "name": "photo", "accent": true}"#, #"{"kind": "hstack", "children": [], "accent": true}"#] {
            let reading = read(json)
            XCTAssertEqual(reading.notes, [], json)
            XCTAssertTrue(try tree(reading).marks.accent, json)
            XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).document, reading.document, json)
        }
        XCTAssertFalse(read(#"{"kind": "text", "text": "72"}"#).document.text.contains("accent"))
    }

    /// A bad `accent` costs the mark alone; one on a kind that takes none is said and the node stands.
    func testABadAccentCostsItselfAlone() throws {
        let bad = read(#"{"kind": "text", "text": "72", "accent": 1}"#)
        XCTAssertEqual(bad.notes, ["families.systemSmall.accent is not true or false"])
        XCTAssertFalse(try tree(bad).marks.accent)
        let topo = read(#"{"kind": "topo", "accent": true}"#)
        XCTAssertEqual(topo.notes, ["families.systemSmall.accent is not read on a topo; mark the node that draws the hero"])
        XCTAssertNotNil(topo.document.families[.systemSmall])
        let dropped = read(#"{"kind": "vstack", "children": [{"kind": "image", "name": "Not A Name", "accent": true}]}"#)
        XCTAssertEqual(dropped.notes.count, 1, "\(dropped.notes)")
        XCTAssertFalse(dropped.notes.contains { $0.contains("accent") }, "\(dropped.notes)")
    }

    /// The accented group is a node's own mark or a stack's above it, and nothing else.
    func testTheAccentedGroupIsTheMarkedHeroAlone() throws {
        let tree = try tree(read(#"{"kind": "vstack", "children": [{"kind": "text", "text": "Usage"}, {"kind": "hstack", "accent": true, "children": [{"kind": "gauge", "value": 0.7}]}, {"kind": "text", "text": "72", "accent": true}]}"#))
        var drawn: [Bool] = []
        func visit(_ node: WidgetNode, under inherited: WidgetMarks) {
            drawn.append(WidgetMarks.accented(node, under: inherited))
            if case .stack(let stack) = node { stack.children.forEach { visit($0, under: node.marks.under(inherited)) } }
        }
        visit(tree, under: WidgetMarks())
        XCTAssertEqual(drawn, [false, false, true, true, true], "the vstack, its label, the accented hstack and its gauge, and the accented text")
    }

    /// Two colours that say different things in one group read the same on a tinted Home Screen,
    /// which set advises on; one colour, or the two in different groups, it does not.
    func testColourOnlyMeaningIsAdvisedOn() throws {
        let red = ##"{"kind": "shape", "colour": "#FF0000", "width": 8, "height": 8}"##
        let green = ##"{"kind": "shape", "colour": "#00FF00", "width": 8, "height": 8}"##
        func reading(_ children: String) -> WidgetDocument.Reading { read(#"{"kind": "hstack", "children": [\#(children)]}"#) }
        XCTAssertEqual(reading("\(red), \(green)").advice, ["families.systemSmall draws #00FF00, #FF0000, which a tinted or clear Home Screen draws as one colour, marked accent or not: say the state in words or a glyph, or give one side less opacity (#RRGGBBAA)"])
        XCTAssertEqual(reading("\(red), {\"kind\": \"text\", \"text\": \"a\", \"colour\": \"textMuted\"}").advice, [], "one colour beside a neutral one")
        let accentedRed = red.replacingOccurrences(of: "\"width\"", with: "\"accent\": true, \"width\"")
        XCTAssertEqual(reading("\(accentedRed), \(green)").advice.count, 1, "an iPhone draws marked and unmarked alike")
        // A watch face draws the two groups in two colours, and each in one.
        func onAWatch(_ children: String) -> [String] { read(#"{"kind": "hstack", "children": [\#(children)]}"#, family: "accessoryRectangular").advice }
        XCTAssertEqual(onAWatch("\(accentedRed), \(green)"), [], "the two in different groups")
        XCTAssertEqual(onAWatch("\(red), \(green)"), ["families.accessoryRectangular draws #00FF00, #FF0000 in what it does not mark accent, which an accented watch face draws as one colour: say the state in words or a glyph, or mark one side \"accent\""])
        // `default` is judged as a Home Screen while it draws on one, and by group once every one is written.
        let pair = #"{"kind": "hstack", "children": [\#(accentedRed), \#(green)]}"#
        XCTAssertEqual(read(pair, family: "default").advice.count, 1, "default draws on the Home Screen families left out")
        let covered = WidgetDocument.read(#"{"version": 1, "families": {"default": \#(pair), "systemSmall": {"kind": "divider"}, "systemMedium": {"kind": "divider"}, "systemLarge": {"kind": "divider"}}}"#)
        XCTAssertEqual(covered.advice, [], "default drawn on no Home Screen family")
        // An accent elsewhere does not silence two colours in one group.
        let both = read(#"{"kind": "vstack", "children": [{"kind": "text", "text": "72", "colour": "signal", "accent": true}, {"kind": "hstack", "children": [\#(red), \#(green)]}]}"#)
        XCTAssertEqual(both.advice.count, 1, "\(both.advice)")
        XCTAssertEqual(read(#"{"kind": "hstack", "children": [\#(red), \#(green)]}"#, .store).advice, [], "a kept copy is said nothing of")
        // A bar's track and a chart's band are colours too.
        XCTAssertEqual(read(#"{"kind": "progress", "value": 0.4, "thickness": 12, "track": "signal"}"#).advice.count, 1)
        XCTAssertEqual(read(#"{"kind": "chart", "series": [{"points": [[0, 1], [1, 2]]}], "band": {"points": [[0, 0, 1], [1, 1, 3]], "colour": "signal"}}"#).advice.count, 1)
        // Colours told apart by opacity are not one colour; one hex in two cases is one colour.
        let faint = ##"{"kind": "shape", "colour": "#FF000040", "width": 8, "height": 8}"##
        let lower = ##"{"kind": "shape", "colour": "#ff0000", "width": 8, "height": 8}"##
        XCTAssertEqual(reading("\(red), \(faint)").advice, [], "two opacities")
        XCTAssertEqual(reading("\(red), \(lower)").advice, [], "one colour in two cases")
        // One colour however it is spelt: with its full opacity said, or with no #.
        func shape(_ colour: String) -> String { #"{"kind": "shape", "colour": \#(colour), "width": 8, "height": 8}"# }
        XCTAssertEqual(reading("\(red), \(shape(##""#FF0000FF""##))").advice, [], "one opaque colour in six digits and in eight")
        XCTAssertEqual(reading("\(red), \(shape(#""FF0000""#))").advice, [], "one colour with no #")
        XCTAssertEqual(reading("\(shape(##""#FF000040""##)), \(shape(##""#00FF0040""##))").advice.count, 1, "two colours at one opacity")
        XCTAssertEqual(reading("\(shape(##""#FF000000""##)), \(shape(##""#00FF0000""##))").advice, [], "two colours drawn at no opacity")
        // A light/dark pair counts in each appearance: alike in one and apart in the other is advised on.
        let day = reading("\(shape(##"["#FF0000", "#FF0000"]"##)), \(shape(##"["#FF0000", "#00FF00"]"##))").advice
        XCTAssertEqual(day.count, 1, "two colours in dark appearance alone")
        XCTAssertTrue(day.first?.contains("draws #00FF00, #FF0000, which") == true, "\(day)")
        XCTAssertEqual(reading("\(shape(##"["#0000FF", "#FF0000"]"##)), \(shape(##"["#00FF00", "#FF0000"]"##))").advice.count, 1, "two colours in light appearance alone")
        // One pair's light half is never held against another's dark half: they are not drawn together.
        XCTAssertEqual(reading("\(shape(##"["#FF0000", "#00FF00"]"##)), \(shape(##"["#FF0000FF", "#00ff00"]"##))").advice, [], "one pair, spelt twice")
    }

    // MARK: A poll

    private func poll(_ field: String) -> WidgetDocument.Reading {
        WidgetDocument.read(#"{"version": 1, "poll": \#(field), "families": {"systemSmall": {"kind": "divider"}}}"#)
    }

    /// A poll is an https URL with a host, on one line, at most 512 characters and with no user
    /// or password, and an interval of 5 to 1440 minutes, 15 if not given; it is kept and read back.
    func testAPollIsReadAndKept() {
        let reading = poll(#"{"url": "https://example.com/news.json", "every": 30}"#)
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(reading.document.poll, WidgetPoll(url: "https://example.com/news.json", every: 30))
        XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).document.poll, reading.document.poll, "the kept copy keeps it")
        XCTAssertEqual(poll(#"{"url": "https://example.com/n"}"#).document.poll?.every, 15)
    }

    /// A URL a poll may not have polls nothing, said why, and the rest of the document stands.
    func testARefusedPollURLPollsNothingAndCostsNothingElse() {
        let long = "https://example.com/" + String(repeating: "a", count: 500)
        let cases: [(String, String)] = [
            (#""http://example.com/n""#, "poll.url is http, and a poll is https alone, and the slot polls nothing"),
            (#""https://user:pass@example.com/n""#, "poll.url carries a user or a password, and a poll carries no secret, and the slot polls nothing"),
            (#""https://example.com/a b""#, "poll.url is not one line with no spaces, and the slot polls nothing"),
            (#""https:///n""#, "poll.url names no host, and the slot polls nothing"),
            ("\"\(long)\"", "poll.url is 520 characters, over the 512 a poll's URL may be, and the slot polls nothing"),
            ("7", "poll.url is missing or not a string, and the slot polls nothing"),
        ]
        for (url, note) in cases {
            let reading = poll(#"{"url": \#(url)}"#)
            XCTAssertTrue(reading.readable, url)
            XCTAssertNil(reading.document.poll, url)
            XCTAssertEqual(reading.notes, [note])
            XCTAssertNotNil(reading.document.families[.systemSmall], "the document did not stand")
        }
        XCTAssertEqual(poll(#""https://example.com/n""#).notes, [#"poll is not a poll: {"url": "https://…", "every": minutes}, and the slot polls nothing"#])
    }

    /// An interval outside its range is its bound, and one that is not a whole number the default.
    func testAPollsIntervalIsBounded() {
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "every": 1}"#).document.poll?.every, 5)
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "every": 1}"#).notes, ["poll.every is 1 minutes, outside 5 to 1440, and is 5"])
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "every": 9999}"#).document.poll?.every, 1440)
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "every": "often"}"#).document.poll?.every, 15)
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "every": 2.5}"#).notes, ["poll.every is not a whole number of minutes, and is 15"])
        XCTAssertEqual(poll(#"{"url": "https://example.com/n", "secret": "x"}"#).notes, ["poll.secret is not a field of a poll"])
    }

    /// A document a poll fetched is read as the mind's, with nothing a tap or the slot's own
    /// timeline is judged by: its controls, images, tap, until, relevant, steps and a poll of its
    /// own are refused with a note, and the rest stands.
    func testAPolledDocumentHasNoControlsTapUntilOrPoll() throws {
        let text = #"""
        {"version": 1, "revision": 4, "tap": {"kind": "open"}, "until": "2099-01-01T00:00:00Z", "relevant": [{"place": "home"}],
         "poll": {"url": "https://example.com/n"}, "relevance": 0.5,
         "timeline": [{"at": "2099-01-01T00:00:00Z", "set": {"t": {"text": "later"}}}],
         "families": {"systemSmall": {"kind": "vstack", "children": [
           {"kind": "text", "text": "kept"},
           {"kind": "button", "id": "go", "label": "Go", "action": {"kind": "open"}},
           {"kind": "image", "name": "sky", "width": 12, "height": 12}]}}}
        """#
        let reading = WidgetDocument.read(text, polled: true)
        XCTAssertTrue(reading.readable)
        let document = reading.document
        XCTAssertNil(document.tap)
        XCTAssertNil(document.until)
        XCTAssertEqual(document.relevant, [])
        XCTAssertNil(document.poll)
        XCTAssertEqual(document.steps, [])
        XCTAssertEqual(document.revision, 0)
        XCTAssertEqual(document.relevance, 0.5)
        XCTAssertEqual(document.controls, [:])
        XCTAssertEqual(try children(tree(reading)).count, 1)
        XCTAssertEqual(reading.notes, [
            "tap is the slot's own, kept from the document set on it, and was not read",
            "until is the slot's own, kept from the document set on it, and was not read",
            "relevant is the slot's own, kept from the document set on it, and was not read",
            "poll is the slot's own, kept from the document set on it, and was not read",
            "timeline is not read in a polled document, which draws no steps of its own",
            "revision is the app's to write, and was not read",
            "families.systemSmall.children[1].kind is button, and a polled document draws no control, since a tap is judged against the slot's set document, so it was dropped",
            "families.systemSmall.children[2].kind is image, and a polled document has no images of its own, so it was dropped",
        ])
        XCTAssertFalse(WidgetDocument.read(String(repeating: " ", count: WidgetDocument.byteLimit) + text, polled: true).readable,
                       "a polled document past the budget was read")
    }

    // MARK: The archive

    /// A row of nine gauges, the heaviest node short of a chart, as many rows as are asked for,
    /// beside a bar whose `mark` gives the timeline `WidgetArchive.entryLimit` entries (or not).
    private func gauges(rows: Int, mark: Bool, image: Bool = false) -> String {
        let gauge = #"{"kind": "gauge", "value": 0.4, "label": "kWh"}"#
        let row = #"{"kind": "hstack", "children": [\#(Array(repeating: gauge, count: 9).joined(separator: ", "))]}"#
        var children = Array(repeating: row, count: rows)
        if mark { children.append(#"{"kind": "progress", "value": 0.3, "mark": {"from": "2026-12-18T06:00:00Z", "to": "2026-12-18T12:00:00Z"}}"#) }
        if image { children.append(#"{"kind": "image", "name": "photo"}"#) }
        return #"{"kind": "vstack", "children": [\#(children.joined(separator: ", "))]}"#
    }

    private func count(_ tree: WidgetNode, _ kind: String) -> Int {
        var count = 0
        tree.walk { if $0.kind == kind { count += 1 } }
        return count
    }

    /// 54 gauges beside a running mark fit the 16 KB and the 64 nodes, and on the simulator archive
    /// at about 7.5 MB over 31 entries (242 KB an entry), past chronod's ceiling at the rate the
    /// phone archives. The reader cuts the gauges past the family's budget, each with a note that
    /// names the condition, and keeps the rest and the mark; the kept copy reads back whole, and an
    /// earlier build's copy read from the store is cut the same way.
    func testATimelinePastTheArchiveBudgetIsCut() throws {
        let reading = read(gauges(rows: 6, mark: true), family: "systemLarge")
        let kept = try tree(reading, .systemLarge)
        let gauges = count(kept, "gauge")
        XCTAssertGreaterThan(gauges, 0)
        XCTAssertLessThan(gauges, 54)
        XCTAssertEqual(count(kept, "progress"), 1, "the mark is kept")
        XCTAssertLessThanOrEqual(WidgetArchive.estimate(kept), WidgetArchive.budget)
        XCTAssertGreaterThan(WidgetArchive.estimate(kept), WidgetArchive.budget - WidgetArchive.phoneFactor * WidgetArchive.entryLimit * WidgetArchive.cost(.gauge(.init(value: 0))),
                             "cut at the budget, not short of it")
        XCTAssertEqual(reading.notes.count, 54 - gauges, "one note a gauge cut: \(reading.notes)")
        let note = try XCTUnwrap(reading.notes.first)
        XCTAssertTrue(note.hasPrefix("families.systemLarge.children["), note)
        XCTAssertTrue(note.contains("is cut: with it this family's timeline would archive at about "), note)
        XCTAssertTrue(note.contains("(32 entries, for its mark or minutes, drawn in light and dark), past the 9.0 MB a widget is held to"), note)
        XCTAssertTrue(note.contains("WidgetKit draws a widget past 10.0 MB as a blank box; fewer gauges, chart points or words fit, or no mark and no minutes"), note)
        XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).notes, [], "the kept copy is within the budget")
        let stored = WidgetDocument.read(#"{"version": 1, "revision": 3, "families": {"systemLarge": \#(self.gauges(rows: 6, mark: true))}}"#, from: .store)
        XCTAssertEqual(stored.document.families[.systemLarge], kept, "a copy an earlier build kept is cut as the mind's is")
    }

    /// The same gauges with no mark are one entry, which the archive holds many times over.
    func testOneEntryHoldsWhatATimelineCannot() throws {
        let reading = read(gauges(rows: 6, mark: false), family: "systemLarge")
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(count(try tree(reading, .systemLarge), "gauge"), 54)
    }

    /// A tree that draws an image keeps `WidgetArchive.imageBudget` of the archive for it, so the
    /// gauges a timeline holds beside one are fewer; a tree beside it in another family is counted
    /// on its own.
    func testAnImageKeepsItsShareOfTheArchive() throws {
        let without = try tree(read(gauges(rows: 3, mark: true), family: "systemLarge"), .systemLarge)
        XCTAssertEqual(count(without, "gauge"), 27, "27 gauges fit a timeline with no image")
        let text = #"{"version": 1, "families": {"systemLarge": \#(gauges(rows: 3, mark: true, image: true)), "systemMedium": \#(gauges(rows: 3, mark: true))}}"#
        let reading = WidgetDocument.read(text)
        let large = try tree(reading, .systemLarge)
        XCTAssertLessThan(count(large, "gauge"), 27)
        XCTAssertEqual(count(large, "image"), 1)
        XCTAssertTrue(reading.notes.allSatisfy { $0.contains("drawn in light and dark with 3.0 MB kept for its images)") }, "\(reading.notes)")
        XCTAssertLessThanOrEqual(WidgetArchive.estimate(large), WidgetArchive.budget)
        XCTAssertEqual(count(try tree(reading, .systemMedium), "gauge"), 27)
    }

    /// A mark and then two charts of 500 points and 54 gauges, 11 KB as the mind writes it: on the
    /// simulator's own WidgetKit it archived at 9,787,928 bytes over 31 entries, 7% under chronod's
    /// ceiling there and past it at the rate the phone archives. The second chart and the gauges
    /// past the budget are cut, and the mark, read first, is kept with its 32 entries. (Cut in the
    /// order read, a mark read after the budget is spent is cut too, and the tree is one entry.)
    func testChartsAndGaugesBesideAMarkAreCutToTheBudget() throws {
        func line(_ seed: Int) -> String {
            "[" + (0..<100).map { "[\($0),\(($0 * 37 + seed * 11) % 100)]" }.joined(separator: ",") + "]"
        }
        let band = "[" + (0..<100).map { "[\($0),\($0 % 40),\(40 + ($0 * 13) % 60)]" }.joined(separator: ",") + "]"
        let chart = #"{"kind": "chart", "series": [\#((0..<4).map { #"{"points": \#(line($0))}"# }.joined(separator: ", "))], "band": {"points": \#(band)}}"#
        let gauge = #"{"kind": "gauge", "value": 0.4, "label": "kWh"}"#
        let rows = Array(repeating: #"{"kind": "hstack", "children": [\#(Array(repeating: gauge, count: 9).joined(separator: ", "))]}"#, count: 6)
        let mark = #"{"kind": "progress", "value": 0.3, "mark": {"from": "2026-12-18T06:00:00Z", "to": "2026-12-18T12:00:00Z"}}"#
        let text = #"{"version": 1, "families": {"systemLarge": {"kind": "vstack", "children": [\#(([mark, chart, chart] + rows).joined(separator: ", "))]}}}"#
        XCTAssertLessThanOrEqual(text.utf8.count, WidgetDocument.byteLimit)
        let reading = WidgetDocument.read(text)
        let kept = try tree(reading, .systemLarge)
        XCTAssertEqual(count(kept, "chart"), 1)
        XCTAssertLessThan(count(kept, "gauge"), 54)
        XCTAssertEqual(count(kept, "progress"), 1, "the mark is kept")
        XCTAssertEqual(WidgetArchive.entries(kept), WidgetArchive.entryLimit)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("families.systemLarge.children[2] is cut: ") }, "\(reading.notes)")
        XCTAssertLessThanOrEqual(WidgetArchive.estimate(kept), WidgetArchive.budget)
    }

    /// A chart cut for the archive takes its advice with it: of two stretched charts beside a
    /// mark, the one kept is advised on and the one cut is not, so `set` says nothing of a chart
    /// it does not draw.
    func testAChartCutForTheArchiveTakesItsAdviceWithIt() throws {
        let line = "[" + (0..<100).map { "[\($0),\(($0 * 37) % 100)]" }.joined(separator: ",") + "]"
        let chart = #"{"kind": "chart", "series": [\#(Array(repeating: #"{"points": \#(line)}"#, count: 4).joined(separator: ", "))], "x": {"min": -10}}"#
        let mark = #"{"kind": "progress", "value": 0.3, "mark": {"from": "2026-12-18T06:00:00Z", "to": "2026-12-18T12:00:00Z"}}"#
        let reading = read(#"{"kind": "vstack", "children": [\#([mark, chart, chart, chart].joined(separator: ", "))]}"#, family: "systemLarge")
        let kept = try tree(reading, .systemLarge)
        XCTAssertLessThan(count(kept, "chart"), 3, "nothing was cut: \(reading.notes)")
        XCTAssertGreaterThan(count(kept, "chart"), 0)
        XCTAssertEqual(reading.advice.count, count(kept, "chart"), "\(reading.advice)")
        for (index, advice) in reading.advice.enumerated() {
            XCTAssertTrue(advice.hasPrefix("families.systemLarge.children[\(index + 1)].x runs -10.0 to 99.0 for x.min"), advice)
        }
    }

    /// A text counted in `minutes` makes the entries as a mark does, here as a button's label
    /// written as one node rather than a list: the gauges beside it are cut as they are beside a
    /// mark, so what `set` says is what every device's read of the kept copy draws.
    func testMinutesInALabelOfOneNodeCountAsATimeline() throws {
        let gauge = #"{"kind": "gauge", "value": 0.4, "label": "kWh"}"#
        let rows = Array(repeating: #"{"kind": "hstack", "children": [\#(Array(repeating: gauge, count: 9).joined(separator: ", "))]}"#, count: 6)
        let bus = #"{"kind": "button", "id": "bus", "label": {"kind": "text", "date": "2026-12-18T12:00:00Z", "dateStyle": "minutes"}, "action": {"kind": "open"}}"#
        let reading = read(#"{"kind": "vstack", "children": [\#((rows + [bus]).joined(separator: ", "))]}"#, family: "systemLarge")
        let kept = try tree(reading, .systemLarge)
        XCTAssertLessThan(count(kept, "gauge"), 54)
        XCTAssertTrue(reading.notes.allSatisfy { $0.contains("(32 entries, for its mark or minutes,") }, "\(reading.notes)")
        XCTAssertLessThanOrEqual(WidgetArchive.estimate(kept), WidgetArchive.budget)
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families[.systemLarge], kept, "the kept copy draws what set said")
    }

    /// An image cut for the archive is not one of the document's four, so it takes no other
    /// family's image down with it.
    func testAnImageCutForTheArchiveLeavesTheOthersTheirImages() throws {
        let gauge = #"{"kind": "gauge", "value": 0.4}"#
        let mark = #"{"kind": "progress", "value": 0.3, "mark": {"from": "2026-12-18T06:00:00Z", "to": "2026-12-18T12:00:00Z"}}"#
        let images = ["a", "b", "c", "d"].map { #"{"kind": "image", "name": "\#($0)"}"# }
        let large = #"{"kind": "vstack", "children": [{"kind": "hstack", "children": [\#(Array(repeating: gauge, count: 20).joined(separator: ", "))]}, {"kind": "text", "text": "\#(String(repeating: "w", count: 160))"}, \#(mark), \#(images.joined(separator: ", "))]}"#
        let reading = WidgetDocument.read(#"{"version": 1, "families": {"systemLarge": \#(large), "systemSmall": {"kind": "image", "name": "logo"}}}"#)
        XCTAssertEqual(count(try tree(reading, .systemLarge), "image"), 0, "\(reading.notes)")
        XCTAssertEqual(try tree(reading, .systemSmall), .image(.init(name: "logo")))
        XCTAssertFalse(reading.notes.contains { $0.contains("past the 4 images") }, "\(reading.notes)")
    }

    // MARK: A clear background

    /// `clear` is a tint, drawing the wallpaper through the widget's background (#282).
    func testAClearTintIsRead() throws {
        let reading = WidgetDocument.read(#"{"version": 1, "tint": "clear", "families": {"systemSmall": {"kind": "divider"}}}"#)
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(reading.document.tint, .token(.clear))
        XCTAssertEqual(WidgetDocument.read(reading.document.text).document.tint, .token(.clear), "the kept copy keeps it")
    }

    /// A colour refused says every form a colour may take: each token by name, both hexes and
    /// the light and dark pair.
    func testARefusedColourNamesEveryForm() {
        let reading = WidgetDocument.read(#"{"version": 1, "tint": "see-through", "families": {"systemSmall": {"kind": "divider"}}}"#)
        let note = reading.notes.first { $0.contains("tint") } ?? ""
        for token in WidgetColour.Token.allCases {
            XCTAssertTrue(note.range(of: "\\b\(token.rawValue)\\b", options: .regularExpression) != nil, "\(token.rawValue): \(note)")
        }
        XCTAssertTrue(note.contains("\"#RRGGBB\""), note)
        XCTAssertTrue(note.contains("\"#RRGGBBAA\""), note)
        XCTAssertTrue(note.contains("light and dark"), note)
    }

    // MARK: A progress bar's caret

    func testAMarkIsReadAndKept() throws {
        let reading = read(#"{"kind": "progress", "value": 0.38, "mark": {"from": "2026-12-05T21:00:00Z", "to": "2026-12-06T02:00:00Z"}}"#)
        XCTAssertEqual(reading.notes, [])
        guard case .progress(let progress) = try tree(reading) else { return XCTFail("not a progress") }
        let mark = try XCTUnwrap(progress.mark)
        XCTAssertEqual(mark.from, ISO8601DateFormatter().date(from: "2026-12-05T21:00:00Z"))
        XCTAssertEqual(mark.to, ISO8601DateFormatter().date(from: "2026-12-06T02:00:00Z"))
        // The kept copy reads back as the same document, with no notes.
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
    }

    /// A window under a second wide is kept to the millisecond, so the kept copy keeps its caret.
    func testAMarkUnderASecondWideIsKeptWhole() throws {
        let reading = read(#"{"kind": "progress", "value": 0.5, "mark": {"from": "2026-12-05T21:00:00.100Z", "to": "2026-12-05T21:00:00.900Z"}}"#)
        XCTAssertEqual(reading.notes, [])
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        guard case .progress(let progress) = try tree(again) else { return XCTFail("not a progress") }
        XCTAssertNotNil(progress.mark)
        XCTAssertEqual(again.document.families, reading.document.families)
    }

    /// A bad mark costs the caret alone: the bar is drawn without one.
    func testABadMarkCostsTheCaretAlone() throws {
        for mark in [#""soon""#, #"{"from": "2026-12-05T21:00:00Z"}"#,
                     #"{"from": "2026-12-06T02:00:00Z", "to": "2026-12-05T21:00:00Z"}"#,
                     #"{"from": "yesterday", "to": "2026-12-05T21:00:00Z"}"#,
                     #"{"from": "2026-12-05T21:00:00Z", "to": "2026-12-06T02:00:00Z", "at": 1}"#] {
            let reading = read(#"{"kind": "progress", "value": 0.5, "mark": \#(mark)}"#)
            XCTAssertTrue(reading.notes.contains { $0.contains("mark") }, "\(mark): \(reading.notes)")
            guard case .progress(let progress) = try tree(reading) else { return XCTFail("not a progress") }
            XCTAssertEqual(progress.value, 0.5, mark)
            XCTAssertNil(progress.mark, mark)
        }
    }

    func testTheCaretIsHowFarThroughTheWindowHeldToItsEnds() {
        let from = Date(timeIntervalSince1970: 1_000_000)
        let mark = WidgetNode.Progress.Mark(from: from, to: from + 100)
        XCTAssertEqual(mark.fraction(at: from + 25), 0.25, accuracy: 1e-9)
        XCTAssertEqual(mark.fraction(at: from - 10), 0)
        XCTAssertEqual(mark.fraction(at: from + 500), 1)
    }

    // MARK: A line chart

    private func readChart(_ fields: String) throws -> (WidgetNode.Chart, notes: [String]) {
        let reading = read(#"{"kind": "chart", \#(fields)}"#)
        let node = try tree(reading)
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [], "the kept copy is not read whole")
        XCTAssertEqual(again.document.families, reading.document.families)
        return (try XCTUnwrap({ if case .chart(let chart) = node { chart } else { nil } }(), "not a chart"), reading.notes)
    }

    static let line = #""series": [{"points": [[6, 50], [12, 64], [18, 58]]}]"#

    /// Points are put in order of x; a range left out is everything drawn, the band and markers too.
    func testAChartsRangeIsWhatItDraws() throws {
        let (chart, notes) = try readChart(#""series": [{"points": [[18, 58], [6, 50], [12, 64]]}], "band": {"points": [[0, 45, 55], [24, 48, 60]]}, "markers": [{"x": 12, "y": 70}]"#)
        XCTAssertEqual(notes, [])
        XCTAssertEqual(chart.series.first?.points.map(\.x), [6, 12, 18])
        XCTAssertEqual([chart.x.min, chart.x.max, chart.y.min, chart.y.max], [0, 24, 45, 70])
    }

    /// A range that leaves out something drawn is widened to it, so no line runs off the chart.
    func testARangeIsWidenedToHoldWhatIsDrawn() throws {
        let (chart, notes) = try readChart(#"\#(Self.line), "y": {"min": 55, "max": 100}"#)
        XCTAssertEqual([chart.y.min, chart.y.max], [50, 100])
        XCTAssertEqual(notes.count, 1, "\(notes)")
        XCTAssertTrue(notes.first?.contains("y.min is 55.0, above a point at 50.0") == true, "\(notes)")

        let (high, highNotes) = try readChart(#"\#(Self.line), "x": {"min": 0, "max": 12}"#)
        XCTAssertEqual([high.x.min, high.x.max], [0, 18])
        XCTAssertEqual(highNotes.count, 1, "\(highNotes)")
        XCTAssertTrue(highNotes.first?.contains("x.max is 12.0, below a point at 18.0") == true, "\(highNotes)")
    }

    /// An x axis that runs past the series' own x leaves the lines short of the plot's sides, so
    /// the reader advises what stretched it and the series' range, and refuses nothing: the chart
    /// is kept as written. A chart whose band, markers and range keep within its lines has no
    /// advice, nor has y, whose room above and below is for marker words and the band.
    func testAnXAxisStretchedPastTheLinesIsAdvisedOn() throws {
        let line = #""series": [{"points": [[3, 10], [12, 18], [24, 11]]}]"#
        let cases: [(String, String)] = [
            (#"\#(line), "band": {"points": [[0, 8, 12], [27, 9, 14]]}"#, ".x runs 0.0 to 27.0 for the band, past the series' 3.0 to 24.0, "),
            (#"\#(line), "markers": [{"x": 0, "y": 10}, {"x": 27, "y": 11}]"#, ".x runs 0.0 to 27.0 for a marker, past"),
            (#"\#(line), "x": {"min": 0, "max": 27}"#, ".x runs 0.0 to 27.0 for x.min and x.max, past"),
            (#"\#(line), "x": {"min": 0}"#, ".x runs 0.0 to 24.0 for x.min, past"),
            (#"\#(line), "x": {"min": 3, "max": 30}"#, ".x runs 3.0 to 30.0 for x.max, past"),
            (#"\#(line), "markers": [{"x": 24, "y": 11}], "x": {"max": 30}"#, ".x runs 3.0 to 30.0 for x.max, past"),
            (#"\#(line), "band": {"points": [[0, 8, 12], [24, 9, 14]]}, "markers": [{"x": 26, "y": 10}], "x": {"max": 30}"#,
             ".x runs 0.0 to 30.0 for the band and a marker and x.max, past"),
        ]
        for (fields, why) in cases {
            let reading = read(#"{"kind": "chart", \#(fields)}"#)
            XCTAssertEqual(reading.notes, [], fields)
            XCTAssertEqual(reading.advice.count, 1, "\(fields): \(reading.advice)")
            XCTAssertTrue(reading.advice.first?.contains(why) == true, "\(fields): \(reading.advice)")
            XCTAssertTrue(reading.advice.first?.hasSuffix("so the lines stop short of the plot's sides; with the band, the markers and x's min and max within 3.0 to 24.0 they reach them") == true,
                          "\(fields): \(reading.advice)")
            guard case .chart(let chart) = try tree(reading) else { return XCTFail("not a chart: \(fields)") }
            XCTAssertEqual(chart.series.first?.points.map(\.x), [3, 12, 24], fields)
            XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).advice, [], "a kept copy is advised on: \(fields)")
        }
        let quiet = [
            line,
            #"\#(line), "band": {"points": [[3, 8, 12], [24, 9, 14]]}, "markers": [{"x": 3, "y": 30}, {"x": 24, "y": 0}], "x": {"min": 3, "max": 24}, "y": {"min": -10, "max": 50}"#,
            // Two series that between them cover the band.
            #""series": [{"points": [[0, 52], [6, 50], [12, 66]]}, {"points": [[12, 66], [18, 64], [24, 54]]}], "band": {"points": [[0, 45, 55], [24, 48, 60]]}"#,
            #""band": {"points": [[0, 8, 12], [27, 9, 14]]}"#,
            // A series narrower than the least span is drawn on a range of 1 whatever is beside it.
            #""series": [{"points": [[5, 1], [5.0000001, 2]]}], "markers": [{"x": 10, "y": 1}]"#,
        ]
        for fields in quiet {
            let reading = read(#"{"kind": "chart", \#(fields)}"#)
            XCTAssertEqual(reading.advice, [], fields)
        }
    }

    /// A flat line has no range of its own, and neither axis is ever empty or too narrow to scale:
    /// one narrower than `chartLeastSpan` is widened about its middle.
    func testAFlatLineHasARange() throws {
        let (chart, _) = try readChart(#""series": [{"points": [[1, 7], [2, 7]]}]"#)
        XCTAssertEqual([chart.y.min, chart.y.max], [6.5, 7.5])
        let (narrow, notes) = try readChart(#""series": [{"points": [[0, 0], [0.000000001, 1]]}], "y": {"min": 0, "max": 0.000000001}"#)
        XCTAssertEqual(notes.count, 1, "\(notes)")
        XCTAssertEqual(narrow.x.max - narrow.x.min, 1, accuracy: 1e-12)
        XCTAssertEqual(narrow.x.min + narrow.x.max, 1e-9, accuracy: 1e-12, "the range is not centred on the points")
        XCTAssertEqual([narrow.y.min, narrow.y.max], [0, 1])
    }

    /// Each bad part costs itself alone: the first line stands, with its range.
    func testABadPartOfAChartCostsItselfAlone() throws {
        let cases: [(String, String)] = [
            (#""series": [{"points": [[6, 50], "x", [7], [8, 1, 2], [9, true], [6, 51], [12, 64], [18, 58]]}]"#, "has 5 that are not [x, y], of numbers within a billion of 0, each x once, the first at 1"),
            (#""series": [{"points": [[6, 50], [12, 64], [18, 58]], "width": 9}]"#, "width is 9.0"),
            (#""series": [{"points": [[6, 50], [12, 64], [18, 58]]}, {"points": [[1, 2]]}]"#, "series[1].points has fewer than the two points"),
            (#""series": [{"points": [[6, 50], [12, 64], [18, 58]]}, 4]"#, "series[1] is not an object"),
            (#"\#(Self.line), "band": {"points": [[6, 60, 50], [7, 51, 52]]}"#, "band.points has 1 that is not [x, low, high]"),
            (#"\#(Self.line), "band": {"points": [[8, 52, 56], [6, 60, 50], [16, 52, 56]]}"#, "band.points has 1 that is not [x, low, high]"),
            (#"\#(Self.line), "markers": [{"x": 8, "y": 52}, {"x": 6}, {"x": 16, "y": 60}]"#, "markers[1] has an x or a y that is not a number"),
            (#"\#(Self.line), "x": {"labels": [{"at": 8, "text": "8"}, {"at": 30, "text": "30"}, {"at": 16, "text": "16"}]}"#, "x.labels[1] is not"),
            (#"\#(Self.line), "band": 3"#, "band is not an object of points"),
            (#"\#(Self.line), "markers": [{"x": 6}]"#, "markers[0] has an x or a y that is not a number"),
            (#"\#(Self.line), "x": {"labels": [{"at": 30, "text": "30"}]}"#, "x.labels[0] is not"),
            (#"\#(Self.line), "x": {"min": 4, "max": 4}"#, "x.max is not above min"),
            (#"\#(Self.line), "y": "auto""#, "y is not an object of min, max, labels and ticks"),
            (#"\#(Self.line), "grid": true"#, "grid is not a field"),
        ]
        for (fields, why) in cases {
            let (chart, notes) = try readChart(fields)
            XCTAssertTrue(notes.contains { $0.contains(why) }, "\(fields): \(notes)")
            XCTAssertEqual(chart.series, [.init(points: [.init(x: 6, y: 50), .init(x: 12, y: 64), .init(x: 18, y: 58)])], fields)
            XCTAssertEqual([chart.x.min, chart.x.max, chart.y.min, chart.y.max], [6, 18, 50, 64], fields)
            // The good neighbours of a bad band point, marker or label stand.
            XCTAssertEqual(chart.band?.spans.map(\.x) ?? [], fields.contains("[8, 52, 56]") ? [8, 16] : [], fields)
            XCTAssertEqual(chart.markers.map(\.at.x), fields.contains(#"{"x": 8, "y": 52}"#) ? [8, 16] : [], fields)
            XCTAssertEqual(chart.x.labels.map(\.at), fields.contains(#""at": 8"#) ? [8, 16] : [], fields)
        }
    }

    func testAChartIsHeldToItsBudgets() throws {
        let points = (0..<120).map { "[\($0), 1]" }.joined(separator: ", ")
        let many = Array(repeating: #"{"points": [[0, 1], [1, 2]]}"#, count: 6).joined(separator: ", ")
        let long = String(repeating: "m", count: 20)
        let (first, notes) = try readChart(#""series": [{"points": [\#(points)]}], "markers": [{"x": 1, "y": 1, "text": "\#(long)"}]"#)
        XCTAssertEqual(first.series.first?.points.count, WidgetDocument.pointLimit)
        XCTAssertEqual(first.markers.first?.text?.count, WidgetDocument.markTextLimit)
        XCTAssertEqual(notes.count, 2, "\(notes)")
        XCTAssertEqual(try readChart(#""series": [\#(many)]"#).0.series.count, WidgetDocument.seriesLimit)

        let spans = (0..<120).map { "[\($0), 0, 2]" }.joined(separator: ", ")
        let markers = (0..<9).map { #"{"x": \#($0), "y": 1}"# }.joined(separator: ", ")
        let labels = (0..<9).map { #"{"at": \#($0), "text": "\#(long)"}"# }.joined(separator: ", ")
        let (more, moreNotes) = try readChart(#""band": {"points": [\#(spans)]}, "markers": [\#(markers)], "x": {"labels": [\#(labels)]}"#)
        XCTAssertEqual(more.band?.spans.count, WidgetDocument.pointLimit)
        XCTAssertEqual(more.markers.map(\.at.x), (0..<WidgetDocument.markLimit).map(Double.init))
        XCTAssertEqual(more.x.labels.map(\.at), (0..<WidgetDocument.markLimit).map(Double.init))
        XCTAssertTrue(more.x.labels.allSatisfy { $0.text.count == WidgetDocument.markTextLimit }, "\(more.x.labels)")
        for why in ["band.points has 120, over the 100", "markers has 9, and a chart takes 8", "x.labels has 9, and a chart takes 8"] {
            XCTAssertTrue(moreNotes.contains { $0.contains(why) }, "\(why): \(moreNotes)")
        }
        XCTAssertEqual(moreNotes.count, 3 + WidgetDocument.markLimit, "a note for each cut label's text: \(moreNotes)")
    }

    /// An axis's ticks: true is the design's length, a number its own within 1 to 12 points,
    /// false none; anything else is noted and draws none, the axis standing. Kept as read.
    func testAnAxissTicksAreReadAndKept() throws {
        func ticks(_ value: String) throws -> (Double?, [String]) {
            let reading = read(#"{"kind": "chart", "series": [{"points": [[0, 0], [10, 10]]}], "x": {"labels": [{"at": 5, "text": "5"}], "ticks": \#(value)}}"#)
            guard case .chart(let chart) = try tree(reading) else { XCTFail("not a chart"); return (nil, []) }
            XCTAssertEqual(chart.x.labels.count, 1, value)
            let again = WidgetDocument.read(reading.document.text, from: .store)
            XCTAssertEqual(again.document.families, reading.document.families, value)
            return (chart.x.ticks, reading.notes)
        }
        XCTAssertEqual(try ticks("true").0, WidgetDocument.tickLength)
        XCTAssertEqual(try ticks("6").0, 6)
        XCTAssertEqual(try ticks("12").0, 12)
        XCTAssertEqual(try ticks("1").0, 1)
        let off = try ticks("false")
        XCTAssertNil(off.0)
        XCTAssertEqual(off.1, [])
        for bad in ["0", "13", "-4", #""short""#, "[4]"] {
            let (length, notes) = try ticks(bad)
            XCTAssertNil(length, bad)
            XCTAssertEqual(notes.count, 1, "\(bad): \(notes)")
            XCTAssertTrue(notes.first?.contains("ticks is not true, false or a length from 1 to 12 points") ?? false, "\(notes)")
        }
    }

    /// A chart with nothing to draw is dropped, and its neighbours stand.
    func testAChartWithNothingToDrawIsDropped() throws {
        let reading = read(#"{"kind": "vstack", "children": [{"kind": "chart", "series": []}, {"kind": "divider"}]}"#)
        XCTAssertEqual(try children(tree(reading)), [.divider])
        XCTAssertTrue(reading.notes.contains { $0.contains("no series and no band to draw") }, "\(reading.notes)")
    }

    /// A chart's numbers are within a billion of 0, a flat line at the bound kept inside it, and
    /// a time in seconds since 1970 is told as too large rather than as malformed.
    func testAChartsNumbersAreWithinTheirBound() throws {
        for edge in [WidgetDocument.chartBound, -WidgetDocument.chartBound] {
            let (flat, notes) = try readChart(#""series": [{"points": [[0, \#(edge)], [1, \#(edge)]]}]"#)
            XCTAssertEqual(notes, [])
            XCTAssertEqual([flat.y.min, flat.y.max], edge > 0 ? [edge - 1, edge] : [edge, edge + 1], "a line at the bound is not in the range of 1 that ends there")
        }
        let reading = read(#"{"kind": "chart", "series": [{"points": [[1797292638, 5], [1797296238, 6], [2, 7], [3, 8]]}], "markers": [{"x": 1797292638, "y": 5}]}"#)
        XCTAssertTrue(reading.notes.contains { $0.contains("has 2 that are not [x, y], of numbers within a billion of 0") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.contains("not a number within a billion of 0") }, "\(reading.notes)")
    }
    // MARK: A bar's style and the shape part

    func testABarsThicknessAndTrackAreReadAndKept() throws {
        let reading = read(##"{"kind": "progress", "value": 0.38, "thickness": 4, "track": ["#EEEEEE", "#333333"], "mark": {"from": "2026-12-05T21:00:00Z", "to": "2026-12-06T02:00:00Z"}}"##)
        XCTAssertEqual(reading.notes, [])
        guard case .progress(let progress) = try tree(reading) else { return XCTFail("not a progress") }
        XCTAssertEqual(progress.thickness, 4)
        XCTAssertEqual(progress.track, .hex(light: "#EEEEEE", dark: "#333333"))
        XCTAssertNotNil(progress.mark)
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
    }

    // MARK: Minutes until a time

    private func text(_ reading: WidgetDocument.Reading) throws -> WidgetNode.Text {
        let node = try tree(reading)
        return try XCTUnwrap({ if case .text(let text) = node { text } else { nil } }(), "not a text")
    }

    func testMinutesAndTheirPastAreReadAndKept() throws {
        let reading = read(#"{"kind": "text", "date": "2026-12-14T20:07:00Z", "dateStyle": "minutes", "past": "gone"}"#)
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(try text(reading).dateStyle, .minutes)
        XCTAssertEqual(try text(reading).past, "gone")
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
    }

    // MARK: A clock (#1041)

    private func clock(_ reading: WidgetDocument.Reading) throws -> WidgetNode.Text.Clock? {
        guard case .text(let text) = try tree(reading) else { XCTFail("not a text"); return nil }
        return text.clock
    }

    /// A clock names a zone and a format, and is kept as it was read.
    func testAClockIsReadAndKept() throws {
        let reading = read(#"{"kind": "text", "text": "London", "clock": "Europe/London", "format": "h:mm a"}"#)
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(try clock(reading), .init(zone: TimeZone(identifier: "Europe/London")!, format: .hours12))
        XCTAssertEqual(try text(reading).text, "London")
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
        XCTAssertEqual(try clock(read(#"{"kind": "text", "clock": "UTC"}"#))?.format, .hours24, "HH:mm is the default")
        // Names the system makes a zone of but does not list are zones too.
        for zone in ["Asia/Kolkata", "Etc/UTC", "GMT"] {
            let named = read(#"{"kind": "text", "clock": "\#(zone)"}"#)
            XCTAssertEqual(named.notes, [], zone)
            XCTAssertNotNil(try clock(named), zone)
        }
    }

    /// A zone this system does not know is refused with the zone named, and the text keeps its
    /// words; a bad format, a format with no clock and a date beside a clock each cost themselves.
    func testABadClockCostsItselfAndNamesTheZone() throws {
        for zone in [#""Europe/Lodnon""#, #""PST""#, #""""#, "4"] {
            let reading = read(#"{"kind": "text", "text": "London", "clock": \#(zone), "format": "HH:mm"}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(zone): \(reading.notes)")
            XCTAssertTrue(reading.notes.first?.contains("clock is") ?? false, "\(reading.notes)")
            XCTAssertTrue(reading.notes.first?.contains("not a time zone this system knows") ?? false, "\(reading.notes)")
            if zone.hasPrefix("\"") { XCTAssertTrue(reading.notes.first?.contains(zone) ?? false, "the note does not name \(zone): \(reading.notes)") }
            XCTAssertNil(try clock(reading))
            XCTAssertEqual(try text(reading).text, "London")
        }
        for format in [#""HH:mm:ss""#, #""h:mm:ss a""#, #""hh:mm""#, "24"] {
            let reading = read(#"{"kind": "text", "clock": "Europe/London", "format": \#(format)}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(format): \(reading.notes)")
            XCTAssertTrue(reading.notes.first?.contains("format is not one of HH:mm, H:mm, h:mm a, h:mm") ?? false, "\(reading.notes)")
            XCTAssertEqual(try clock(reading)?.format, .hours24, format)
        }
        let alone = read(#"{"kind": "text", "text": "x", "format": "HH:mm"}"#)
        XCTAssertEqual(alone.notes.count, 1, "\(alone.notes)")
        XCTAssertTrue(alone.notes.first?.contains("format is a clock's") ?? false, "\(alone.notes)")
        let both = read(#"{"kind": "text", "clock": "UTC", "date": "2026-12-14T20:07:00Z", "dateStyle": "time"}"#)
        XCTAssertEqual(both.notes.count, 2, "\(both.notes)")
        XCTAssertTrue(both.notes.contains { $0.contains("date is not read: this text was given a clock") }, "\(both.notes)")
        XCTAssertTrue(both.notes.contains { $0.contains("dateStyle is not read") }, "\(both.notes)")
        let long = read(#"{"kind": "text", "clock": "\#(String(repeating: "x", count: 200))\nnext"}"#)
        XCTAssertEqual(long.notes.count, 1, "\(long.notes)")
        XCTAssertFalse(long.notes[0].contains("\n"), "a zone's name split a note")
        XCTAssertFalse(long.notes[0].contains(String(repeating: "x", count: 65)), "a zone's name past 64 characters was not cut")
        XCTAssertNil(try text(both).date)
        XCTAssertNotNil(try clock(both))
        // A clock whose zone is not one still sets its date aside: the words are drawn alone.
        let lost = read(#"{"kind": "text", "text": "London", "clock": "Europe/Lodnon", "date": "2027-01-01T00:00:00Z", "dateStyle": "time"}"#)
        XCTAssertEqual(lost.notes.count, 3, "\(lost.notes)")
        XCTAssertNil(try text(lost).date, "a bad clock's date is drawn beside its words")
        XCTAssertNil(try clock(lost))
        XCTAssertEqual(try text(lost).text, "London")
        XCTAssertTrue(lost.notes.contains { $0.contains("date is not read: this text was given a clock") }, "\(lost.notes)")
        XCTAssertTrue(lost.notes.contains { $0.contains("dateStyle is not read: this text was given a clock") }, "\(lost.notes)")
        XCTAssertFalse(lost.notes.contains { $0.contains("this text is a clock") }, "a note says a bad clock is one: \(lost.notes)")
    }

    /// What a clock draws: the time in its zone, to the minute, across both of a zone's changes of
    /// clock and in each format, never with seconds. With the zone dropped for the host's or
    /// UTC, the London, Chicago and Melbourne rows fail; with HH drawn as H, 07:05 does.
    func testAClockDrawsItsZonesTimeAcrossItsChanges() throws {
        typealias Clock = WidgetNode.Text.Clock
        let posix = Locale(identifier: "en_US_POSIX")
        let moments = ISO8601DateFormatter()
        let rows: [(String, Clock.Format, String, String)] = [
            ("Europe/London", .hours24, "2027-03-28T00:59:00Z", "00:59"),
            ("Europe/London", .hours24, "2027-03-28T01:00:00Z", "02:00"),
            ("Europe/London", .hours24, "2027-10-31T00:59:00Z", "01:59"),
            ("Europe/London", .hours24, "2027-10-31T01:00:00Z", "01:00"),
            ("Europe/London", .hours24, "2027-06-01T06:05:30Z", "07:05"),
            ("Europe/London", .hours24Short, "2027-06-01T06:05:30Z", "7:05"),
            ("America/Chicago", .hours12, "2027-03-14T07:59:00Z", "1:59 AM"),
            ("America/Chicago", .hours12, "2027-03-14T08:00:00Z", "3:00 AM"),
            ("America/Chicago", .hours12Bare, "2027-06-01T18:30:00Z", "1:30"),
            ("America/Chicago", .hours24, "2027-06-01T18:30:00Z", "13:30"),
            ("Australia/Melbourne", .hours24, "2027-04-03T15:59:00Z", "02:59"),
            ("Australia/Melbourne", .hours24, "2027-04-03T16:00:00Z", "02:00"),
            ("UTC", .hours24, "2027-01-01T00:00:59Z", "00:00"),
            ("Europe/London", .hours24, "2027-01-04T00:15:00Z", "00:15"),
            ("Europe/London", .hours24Short, "2027-01-04T00:15:00Z", "0:15"),
            ("Europe/London", .hours24Short, "2027-01-04T15:05:00Z", "15:05"),
            ("Europe/London", .hours12, "2027-01-04T00:15:00Z", "12:15 AM"),
            ("Europe/London", .hours12, "2027-01-04T12:15:00Z", "12:15 PM"),
            ("Europe/London", .hours12Bare, "2027-01-04T00:15:00Z", "12:15"),
            ("America/Chicago", .hours12, "2027-06-01T22:30:00Z", "5:30 PM"),
        ]
        for (zone, format, moment, expected) in rows {
            let clock = Clock(zone: try XCTUnwrap(Clock.zone(zone)), format: format)
            let drawn = clock.style(locale: posix).format(try XCTUnwrap(moments.date(from: moment)))
            XCTAssertEqual(drawn, expected, "\(zone) \(format.rawValue) at \(moment)")
            XCTAssertLessThanOrEqual(drawn.count, clock.widest(locale: posix).map(\.count).max() ?? 0, "\(drawn) is longer than the room it is given")
            XCTAssertEqual(Set(clock.widest(locale: posix)).count, clock.widest(locale: posix).count, "\(format): a sample drawn twice")
        }
        // A day period is framed by both its readings: in British English "pm" draws wider than "am".
        let british = Clock(zone: try XCTUnwrap(Clock.zone("Europe/London")), format: .hours12).widest(locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(british.count, 2, "\(british)")
        XCTAssertTrue(british.contains { $0.contains("am") } && british.contains { $0.contains("pm") }, "\(british)")
        for format in Clock.Format.allCases {
            let drawn = Clock(zone: TimeZone(identifier: "UTC")!, format: format).style(locale: posix).format(Date(timeIntervalSince1970: 1_800_000_045))
            XCTAssertEqual(drawn.filter { $0 == ":" }.count, 1, "\(format.rawValue) draws seconds: \(drawn)")
        }
    }

    func testShapesAreReadAndKept() throws {
        let reading = read(#"{"kind": "vstack", "children": [{"kind": "shape", "shape": "capsule", "colour": "signal", "width": 4, "height": 24}, {"kind": "shape", "height": 0.5}, {"kind": "shape", "shape": "rectangle", "width": 12, "height": 12, "corner": 3}]}"#)
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(try children(tree(reading)), [
            .shape(.init(form: .capsule, colour: .token(.signal), width: 4, height: 24)),
            .shape(.init(form: .rectangle, height: 0.5)),
            .shape(.init(form: .rectangle, width: 12, height: 12, corner: 3)),
        ])
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
    }

    /// Each bad field costs itself: the bar and the shape stand with that field's default.
    func testABadFieldOfABarOrAShapeCostsItselfAlone() throws {
        for (field, why) in [(#""thickness": 0"#, "thickness is 0.0"), (#""thickness": "thin""#, "thickness is not a thickness"), (#""track": "grey""#, "track is not a colour")] {
            let reading = read(#"{"kind": "progress", "value": 0.5, "colour": "signal", \#(field)}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(reading.notes)")
            XCTAssertTrue(reading.notes[0].contains(why), "\(reading.notes)")
            XCTAssertEqual(try tree(reading), .progress(.init(value: 0.5, colour: .token(.signal))), field)
        }
        for (field, why) in [(#""shape": "star""#, "shape is not one of capsule, rectangle"), (#""width": 0"#, "width is 0.0"), (#""width": 401"#, "width is 401.0"),
                             (#""corner": 33"#, "corner is 33.0"), (#""colour": "teal""#, "colour is not a colour"), (#""shape": "capsule", "corner": 4"#, "corner is a rectangle's")] {
            let reading = read(#"{"kind": "shape", "height": 8, \#(field)}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(reading.notes)")
            XCTAssertTrue(reading.notes[0].contains(why), "\(reading.notes)")
            XCTAssertEqual(try tree(reading), .shape(.init(form: field.contains("capsule") ? .capsule : .rectangle, height: 8)), field)
        }
        for (field, why) in [(#""height": 0.4"#, "height is 0.4"), (#""height": 401"#, "height is 401.0"), (#""height": "tall""#, "height is not a length in points")] {
            let reading = read(#"{"kind": "shape", "width": 12, \#(field)}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(reading.notes)")
            XCTAssertTrue(reading.notes[0].contains(why), "\(reading.notes)")
            XCTAssertEqual(try tree(reading), .shape(.init(width: 12)), field)
        }
    }

    /// A `past` that nothing would draw, or of the wrong kind, costs itself alone.
    func testAPastNothingDrawsIsNotedAndDropped() throws {
        for fields in [#""date": "2026-12-14T20:07:00Z", "dateStyle": "timer", "past": "gone""#, #""dateStyle": "minutes", "past": "gone""#,
                       #""date": "2026-12-14T20:07:00Z", "dateStyle": "minutes", "past": 4"#] {
            let reading = read(#"{"kind": "text", "text": "Bus", \#(fields)}"#)
            XCTAssertEqual(reading.notes.filter { $0.contains(".past ") }.count, 1, "\(fields): \(reading.notes)")
            XCTAssertNil(try text(reading).past, fields)
            XCTAssertEqual(try text(reading).text, "Bus", fields)
        }
    }

    /// `past` is words on a lock screen as `text` is: cut there, through the default as well.
    func testAPastIsCutToTheFamilysLength() throws {
        let node = #"{"kind": "text", "date": "2026-12-14T20:07:00Z", "dateStyle": "minutes", "past": "\#(String(repeating: "g", count: 80))"}"#
        let own = read(node, family: "accessoryRectangular")
        XCTAssertTrue(own.notes.contains { $0.contains("past is 80 characters") }, "\(own.notes)")
        guard case .text(let cut) = try tree(own, .accessoryRectangular) else { return XCTFail("not a text") }
        XCTAssertEqual(cut.past?.count, WidgetDocument.accessoryTextLimit)
        let fallback = read(node, family: "default")
        XCTAssertTrue(fallback.notes.contains { $0.contains("a text of 80 characters") }, "\(fallback.notes)")
        guard case .text(let drawn)? = fallback.document.tree(for: .accessoryRectangular) else { return XCTFail("not a text") }
        XCTAssertEqual(drawn.past?.count, WidgetDocument.accessoryTextLimit)
    }

    /// Rounded down, never negative; a minute is whole at its own boundary and gone just after.
    func testMinutesAreWholeAndNeverNegative() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var text = WidgetNode.Text()
        let cases: [(TimeInterval, String)] = [(479, "7"), (421, "7"), (420, "7"), (419.999, "6"), (60.0005, "1"), (60, "1"), (59.999, "0"), (0.0005, "0"), (0, "0"), (-600, "0")]
        for (left, drawn) in cases {
            XCTAssertEqual(text.minutes(to: now + left, at: now), drawn, "\(left) s")
        }
        text.past = "gone"
        XCTAssertEqual(text.minutes(to: now + 0.0005, at: now), "0")
        XCTAssertEqual(text.minutes(to: now, at: now), "gone")
        XCTAssertEqual(text.minutes(to: now - 600, at: now), "gone")
        XCTAssertEqual(text.minutes(to: .distantFuture, at: now), String(Int(WidgetNode.Text.furthest / 60)), "past thirty years")
        XCTAssertEqual(text.minutes(to: Date(timeIntervalSinceReferenceDate: 1e300), at: now), String(Int(WidgetNode.Text.furthest / 60)))
    }

    /// From any moment, the number drawn stands until the next one's moment and is another there.
    func testTheNextMinuteIsWhenTheNumberChanges() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = WidgetNode.Text(past: "gone")
        for left: TimeInterval in [0.5, 59.999, 60, 60.0005, 61, 420, 479.25] {
            let next = try XCTUnwrap(WidgetNode.Text.nextMinute(to: now + left, after: now), "\(left) s")
            XCTAssertGreaterThan(next, now, "\(left) s")
            XCTAssertNotEqual(text.minutes(to: now + left, at: next), text.minutes(to: now + left, at: now), "\(left) s")
            if next.timeIntervalSince(now) > 0.01 {
                XCTAssertEqual(text.minutes(to: now + left, at: next - 0.002), text.minutes(to: now + left, at: now), "\(left) s")
            }
        }
        XCTAssertNil(WidgetNode.Text.nextMinute(to: now, after: now))
        XCTAssertNil(WidgetNode.Text.nextMinute(to: now + 2 * WidgetNode.Text.furthest, after: now))
    }

    // MARK: Review Focus 1

    /// One case per rule, each refused with a note that names the field and why.
    func testRefusesEach() throws {
        let cases: [(String, String, String)] = [
            ("unknown kind", #"{"kind": "vstack", "children": [{"kind": "marquee"}]}"#, "children[0] is a marquee, which is not a kind of node"),
            ("colour neither token nor hex", #"{"kind": "text", "text": "a", "colour": "teal"}"#, "colour is not a colour"),
            ("colour pair malformed", ##"{"kind": "text", "text": "a", "colour": ["#fff", "#000000"]}"##, "colour is not a colour"),
            ("glyph not a symbol", #"{"kind": "glyph", "symbol": "not.a.real.symbol.at.all"}"#, "symbol is not an SF Symbol"),
            ("style not a case", #"{"kind": "text", "text": "a", "style": "huge"}"#, "style is not one of largeTitle"),
            ("weight not a case", #"{"kind": "text", "text": "a", "weight": "chunky"}"#, "weight is not one of ultraLight"),
            ("design not a case", #"{"kind": "text", "text": "a", "design": "comic"}"#, "design is not one of default"),
            ("alignment not a case", #"{"kind": "hstack", "alignment": "leading", "children": []}"#, "alignment is not one of top"),
            ("number not a number", #"{"kind": "glyph", "symbol": "star", "size": "big"}"#, "size is not a size in points"),
            ("number a boolean", #"{"kind": "glyph", "symbol": "star", "size": true}"#, "size is not a size in points"),
            ("number out of range", #"{"kind": "vstack", "spacing": 33, "children": []}"#, "spacing is 33.0"),
            ("lines not whole", #"{"kind": "text", "text": "a", "lines": 2.5}"#, "lines is not a whole number"),
            ("gauge value outside bounds", #"{"kind": "gauge", "value": 12, "min": 0, "max": 10}"#, "value is 12.0, outside 0.0 to 10.0, and is drawn at 10.0"),
            ("gauge min not below max", #"{"kind": "gauge", "value": 1, "min": 5, "max": 5}"#, "max is not above min"),
            ("progress outside 0-1", #"{"kind": "progress", "value": 1.5}"#, "value is 1.5, outside 0.0 to 1.0"),
            ("text over its length", #"{"kind": "text", "text": "\#(String(repeating: "x", count: 201))"}"#, "text is 201 characters, and a home-screen text holds 200, so it was cut"),
            ("date not ISO 8601", #"{"kind": "text", "date": "tomorrow"}"#, "date is not an ISO 8601 date"),
            ("pose not a case", #"{"kind": "topo", "pose": "dancing"}"#, "pose is not one of idle"),
            ("image name not a name", #"{"kind": "image", "name": "../x"}"#, "name is not the name of an image"),
            ("unknown field", #"{"kind": "divider", "colour": "primary"}"#, "colour is not a field of this node"),
            ("control id malformed", #"{"kind": "button", "id": "Lights Off", "action": {"kind": "open"}}"#, "id is not a control id"),
            ("action kind unknown", #"{"kind": "button", "id": "b", "action": {"kind": "shell"}}"#, "kind is not one of turn, open, run, request, url"),
            ("link runs", #"{"kind": "link", "id": "l", "action": {"kind": "run", "topo": ["notify", "hi"]}}"#, "kind is run, which this takes no run of"),
            ("link requests", #"{"kind": "link", "id": "l", "action": {"kind": "request", "url": "https://a.example"}}"#, "kind is request, which this takes no request of"),
            ("toggle opens a URL", #"{"kind": "toggle", "id": "t", "action": {"kind": "url", "url": "https://a.example"}}"#, "kind is url, which this takes no url of"),
            ("run names nothing", #"{"kind": "button", "id": "b", "action": {"kind": "run", "topo": []}}"#, "names no topo call"),
            ("run names a flag", #"{"kind": "button", "id": "b", "action": {"kind": "run", "topo": ["--help"]}}"#, "is not a tool"),
            ("request to no URL", #"{"kind": "button", "id": "b", "action": {"kind": "request", "url": "ftp://a.example/x"}}"#, "url is not an http or https URL"),
            ("request with a literal token", #"{"kind": "button", "id": "b", "action": {"kind": "request", "url": "https://a.example", "headers": {"Authorization": "Bearer abc"}}}"#, "headers.Authorization carries a credential"),
            ("toggle request with one form", #"{"kind": "toggle", "id": "t", "action": {"kind": "request", "on": {"url": "https://a.example"}}}"#, "off is not a request form"),
            ("request field unknown", #"{"kind": "button", "id": "b", "action": {"kind": "request", "url": "https://a.example", "timeout": 3}}"#, "timeout is not a field of a button's request"),
            ("URL with no scheme", #"{"kind": "button", "id": "b", "action": {"kind": "url", "url": "example.com/page"}}"#, "url is not a URL with a scheme"),
            ("URL with a password", #"{"kind": "button", "id": "b", "action": {"kind": "url", "url": "https://me:pw@a.example"}}"#, "url carries a user or password"),
            ("unlock not a boolean", #"{"kind": "button", "id": "b", "unlock": "yes", "action": {"kind": "open"}}"#, "unlock is not true or false"),
            ("say too long", #"{"kind": "button", "id": "b", "action": {"kind": "turn", "say": "\#(String(repeating: "x", count: 201))"}}"#, "say is 201 characters"),
            ("label not text or glyph", #"{"kind": "button", "id": "b", "label": [{"kind": "gauge", "value": 1}], "action": {"kind": "open"}}"#, "label[0] is a gauge, and a control's label holds only text and glyphs"),
        ]
        for (rule, node, expected) in cases {
            let reading = read(node)
            XCTAssertTrue(reading.notes.contains { $0.contains(expected) }, "\(rule): expected a note with “\(expected)”, got \(reading.notes)")
        }
    }

    func testAToggleIsJudgedInBothOfItsForms() throws {
        // The reader holds a toggle's call to being one in both completed forms; which values a
        // characteristic takes is the tool's judgement, at `set` (`WidgetToolTests`). A door's
        // target is kept, and asks for unlock.
        let reading = read(#"{"kind": "toggle", "id": "t", "label": "Door", "on": true, "action": {"kind": "run", "topo": ["home", "set", "4F2A", "target-door-state"]}}"#)
        guard case .control(let control) = try tree(reading) else { return XCTFail("the toggle was dropped") }
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(control.action, .run(["home", "set", "4F2A", "target-door-state"]))
        XCTAssertEqual(control.on, true)
        XCTAssertTrue(control.unlock)
    }

    /// Sam, 2026-12-09: a widget's button can do anything. Any `topo` call is kept, whichever tool
    /// it names, and a tap asks for unlock where the action touches something sensitive: a
    /// request, a tool that reads private data or a secret, a lock's or a door's target by name,
    /// or a control whose document asks. Everything else runs straight away.
    func testAnyCallIsKeptAndTheSensitiveOnesAskForUnlock() throws {
        let cases: [(String, Bool)] = [
            (#"{"kind": "run", "topo": ["timer", "3m"]}"#, false),
            (#"{"kind": "run", "topo": ["widget", "clear"]}"#, false),
            (#"{"kind": "run", "topo": ["notify", "hi"]}"#, false),
            (#"{"kind": "run", "topo": ["home", "set", "4F2A", "power", "on"]}"#, false),
            (#"{"kind": "url", "url": "shortcuts://run-shortcut?name=Play%20Podcasts"}"#, false),
            (#"{"kind": "run", "topo": ["calendar", "add", "x"]}"#, true),
            (#"{"kind": "run", "topo": ["secret", "show", "x"]}"#, true),
            (#"{"kind": "run", "topo": ["contacts"]}"#, true),
            (#"{"kind": "run", "topo": ["location"]}"#, true),
            (#"{"kind": "run", "topo": ["home", "set", "4F2A", "lock", "0"]}"#, true),
            (#"{"kind": "request", "method": "POST", "url": "http://homeassistant.local:8123/api/services/script/turn_on", "headers": {"Authorization": "${secret:ha}"}, "body": "{}"}"#, true),
        ]
        for (action, unlock) in cases {
            let reading = read(#"{"kind": "button", "id": "b", "label": "Go", "action": \#(action)}"#)
            XCTAssertEqual(reading.notes, [], action)
            guard case .control(let control) = try tree(reading) else { XCTFail("the button was dropped: \(action)"); continue }
            XCTAssertNotEqual(control.action, .open, "the action was refused: \(action)")
            XCTAssertEqual(control.unlock, unlock, action)
        }
        let asked = read(#"{"kind": "button", "id": "b", "unlock": true, "action": {"kind": "run", "topo": ["timer", "3m"]}}"#)
        guard case .control(let control) = try tree(asked) else { return XCTFail("the button was dropped") }
        XCTAssertTrue(control.unlock, "the document asked for unlock")
    }

    /// A widget's request is the controls' request, read by the same reader: a toggle's on and off
    /// forms, the secret referred to and never held, and kept the same way through a round trip.
    func testARequestIsTheControlsRequest() throws {
        let reading = read(#"{"kind": "toggle", "id": "norm", "label": "Norm", "action": {"kind": "request", "on": {"method": "POST", "url": "http://ha.lan/api/services/input_boolean/turn_on", "headers": {"Authorization": "${secret:ha}"}, "body": "{}"}, "off": {"method": "POST", "url": "http://ha.lan/api/services/input_boolean/turn_off", "headers": {"Authorization": "${secret:ha}"}, "body": "{}"}}}"#)
        XCTAssertEqual(reading.notes, [])
        guard case .control(let control) = try tree(reading), case .request(.toggle(let on, let off)) = control.action else {
            return XCTFail("the toggle's request was not kept")
        }
        XCTAssertEqual(on.url, "http://ha.lan/api/services/input_boolean/turn_on")
        XCTAssertEqual(off.method, "POST")
        XCTAssertEqual(on.secrets, ["ha"])
        XCTAssertEqual(control.request(turningOn: false), off)
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.document.controls["norm"], control)
    }

    /// JSON has no spelling for an infinity; a number too big for a `Double` is the one way to
    /// write one, and it reaches no view: refused by the parse or by the reader.
    func testANumberPastADoubleReachesNoView() throws {
        let reading = read(#"{"kind": "glyph", "symbol": "star", "size": 1e400}"#)
        if case .glyph(let glyph) = reading.document.families[.systemSmall] {
            XCTAssertEqual(glyph.size, 17)
            XCTAssertFalse(reading.notes.isEmpty)
        } else {
            XCTAssertFalse(reading.readable, "\(reading)")
        }
    }

    func testTheRevisionIsTheAppsNotTheMinds() throws {
        let mind = WidgetDocument.read(#"{"revision": 9, "families": {"systemSmall": {"kind": "divider"}}}"#)
        XCTAssertEqual(mind.document.revision, 0)
        XCTAssertTrue(mind.notes.contains("revision is the app's to write, and was not read"), "\(mind.notes)")
        let kept = WidgetDocument.read(#"{"revision": 9, "families": {"systemSmall": {"kind": "divider"}}}"#, from: .store)
        XCTAssertEqual(kept.document.revision, 9)
        XCTAssertEqual(kept.notes, [])
    }

    func testADocumentThatIsNotOneIsUnreadable() {
        XCTAssertEqual(WidgetDocument.read("nope").state, .unreadable("is not JSON"))
        XCTAssertEqual(WidgetDocument.read("[1]").state, .unreadable("is not a JSON object"))
        XCTAssertFalse(WidgetDocument.read(#"{"version": 2, "families": {}}"#).readable)
        XCTAssertFalse(WidgetDocument.read(#"{"families": {"systemSmall": {"kind": "marquee"}}}"#).readable)
        let big = #"{"families": {"systemSmall": {"kind": "text", "text": "\#(String(repeating: "x", count: 17_000))"}}}"#
        XCTAssertEqual(WidgetDocument.read(big).state, .unreadable("is \(big.utf8.count) bytes, over the 16 KB a document holds"))
    }

    /// A `text` with a bad colour and a bad style keeps its words, its other fields and its
    /// place; a `vstack` with a bad spacing keeps every child.
    func testBadFieldKeepsItsNode() throws {
        let reading = read(#"""
        {"kind": "vstack", "spacing": -4, "children": [
          {"kind": "glyph", "symbol": "star.fill"},
          {"kind": "text", "text": "Kept words", "colour": "chartreuse", "style": "enormous", "weight": "bold", "lines": 2},
          {"kind": "divider"}
        ]}
        """#)
        XCTAssertEqual(reading.notes.count, 3, "\(reading.notes)")
        let kids = try children(tree(reading))
        XCTAssertEqual(kids.map(\.kind), ["glyph", "text", "divider"])
        guard case .text(let text) = kids[1] else { return XCTFail() }
        XCTAssertEqual(text.text, "Kept words")
        XCTAssertEqual(text.style, .body)
        XCTAssertNil(text.colour)
        XCTAssertEqual(text.weight, .bold)
        XCTAssertEqual(text.lines, 2)
        guard case .stack(let stack) = try tree(reading) else { return XCTFail() }
        XCTAssertNil(stack.spacing)
    }

    func testBadNodeKeepsItsSiblings() throws {
        let reading = read(#"""
        {"kind": "hstack", "children": [
          {"kind": "text", "text": "before"},
          {"kind": "marquee", "text": "gone"},
          "not a node",
          {"kind": "button", "id": "BAD ID", "action": {"kind": "open"}},
          {"kind": "text", "text": "after"}
        ]}
        """#)
        let kids = try children(tree(reading))
        XCTAssertEqual(kids, [.text(.init(text: "before")), .text(.init(text: "after"))])
        XCTAssertEqual(reading.notes.count, 3, "\(reading.notes)")
    }

    func testBudgetCutsAtTheLimit() throws {
        // Depth: seven nested stacks, the seventh cut.
        var nested = #"{"kind": "text", "text": "deep"}"#
        for _ in 0..<6 { nested = #"{"kind": "vstack", "children": [\#(nested)]}"# }
        let deep = read(nested)
        XCTAssertTrue(deep.notes.contains { $0.contains("is deeper than 6 nodes, and was cut") }, "\(deep.notes)")
        var depth = 0
        try tree(deep).walk { _ in depth += 1 }
        XCTAssertEqual(depth, 6)

        // Count: seventy texts in one stack, the stack and 63 of them kept.
        let many = (0..<70).map { #"{"kind": "text", "text": "\#($0)"}"# }.joined(separator: ",")
        let wide = read(#"{"kind": "vstack", "children": [\#(many)]}"#)
        XCTAssertEqual(try children(tree(wide)).count, 63)
        XCTAssertEqual(wide.state, .read(nodes: 64))
        XCTAssertEqual(wide.notes.filter { $0.contains("past the 64 nodes") }.count, 7)

        // Controls: eight buttons in a family, six kept.
        let buttons = (0..<8).map { #"{"kind": "button", "id": "b\#($0)", "action": {"kind": "open"}}"# }.joined(separator: ",")
        let crowded = read(#"{"kind": "vstack", "children": [\#(buttons)]}"#)
        XCTAssertEqual(try children(tree(crowded)).count, 6)
        XCTAssertEqual(crowded.notes.filter { $0.contains("past the 6 controls") }.count, 2)
    }

    func testTheInlineFamilyDrawsOneTextAndOneGlyph() throws {
        let reading = read(#"""
        {"kind": "vstack", "children": [{"kind": "glyph", "symbol": "sun.max"}, {"kind": "text", "text": "Sunny"},
          {"kind": "text", "text": "second"}, {"kind": "gauge", "value": 0.5}]}
        """#, family: "accessoryInline")
        let kids = try children(tree(reading, .accessoryInline))
        XCTAssertEqual(kids.map(\.kind), ["glyph", "text"])
        XCTAssertTrue(reading.notes.contains { $0.contains("one text and one glyph on one line") }, "\(reading.notes)")
    }

    func testAnAccessoryTextHoldsSixty() throws {
        let reading = read(#"{"kind": "text", "text": "\#(String(repeating: "y", count: 61))"}"#, family: "accessoryRectangular")
        guard case .text(let text) = try tree(reading, .accessoryRectangular) else { return XCTFail() }
        XCTAssertEqual(text.text.count, 60)
    }

    func testAFamilyMissingFallsBackToTheDefault() throws {
        let reading = WidgetDocument.read(#"{"families": {"default": {"kind": "divider"}, "systemLarge": {"kind": "spacer"}}}"#)
        XCTAssertEqual(reading.document.tree(for: .systemMedium), .divider)
        XCTAssertEqual(reading.document.tree(for: .systemLarge), .spacer(min: 0))
    }

    /// `default` is read with the home screen's 200 and drawn on a lock-screen family cut to 60,
    /// which the read says.
    func testTheDefaultDrawsSixtyOnALockScreen() throws {
        let long = String(repeating: "z", count: 200)
        let reading = WidgetDocument.read(#"{"families": {"default": {"kind": "text", "text": "\#(long)"}}}"#)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("families.default") && $0.contains("cut to 60") }, "\(reading.notes)")
        guard case .text(let home)? = reading.document.tree(for: .systemSmall),
              case .text(let lock)? = reading.document.tree(for: .accessoryRectangular) else { return XCTFail() }
        XCTAssertEqual(home.text.count, 200)
        XCTAssertEqual(lock.text.count, 60)
    }

    func testALabelPastSixtyIsCutWithANote() throws {
        let reading = read(#"{"kind": "button", "id": "go", "label": "\#(String(repeating: "w", count: 61))", "action": {"kind": "open"}}"#)
        XCTAssertTrue(reading.notes.contains { $0.contains("label[0] is 61 characters") }, "\(reading.notes)")
        guard case .control(let control) = try tree(reading), case .text(let label)? = control.label.first else { return XCTFail() }
        XCTAssertEqual(label.text.count, 60)
    }

    /// A control may be called `tap`: the whole widget's tap is cued under an id no control has.
    func testAControlNamedTapIsNotTheWholeWidgetsTap() throws {
        let cases: [(String, String?)] = [(#"{"kind": "open"}"#, nil), (#"{"kind": "turn", "say": "the control"}"#, "widget s: the control")]
        for (action, words) in cases {
            let reading = WidgetDocument.read(#"{"tap": {"kind": "turn", "say": "the widget"}, "families": {"systemSmall": {"kind": "button", "id": "tap", "label": "Tap", "action": \#(action)}}}"#)
            XCTAssertEqual(reading.notes, [])
            XCTAssertEqual(reading.document.turn(slot: "s", control: WidgetDocument.wholeTap, turningOn: nil), "widget s: the widget")
            XCTAssertEqual(reading.document.turn(slot: "s", control: "tap", turningOn: nil), words)
        }
    }

    /// The whole widget's `tap` and a link take a URL, judged as a button's is, and keep it.
    func testATapAndALinkTakeAURL() throws {
        func text(_ url: String) -> String {
            #"{"tap": {"kind": "url", "url": "\#(url)"}, "families": {"systemSmall": {"kind": "link", "id": "go", "label": "Go", "action": {"kind": "url", "url": "\#(url)"}}}}"#
        }
        let page = "https://example.com/dashboard/?a=1&b=2"
        let reading = WidgetDocument.read(text(page))
        XCTAssertEqual(reading.notes, [])
        XCTAssertEqual(reading.document.tap, .url(page))
        XCTAssertEqual(reading.document.controls["go"]?.action, .url(page))
        XCTAssertEqual(reading.document.url(control: WidgetDocument.wholeTap), URL(string: page))
        XCTAssertEqual(reading.document.url(control: "go"), URL(string: page))
        XCTAssertNil(reading.document.url(control: "nope"))
        XCTAssertNil(reading.document.turn(slot: "s", control: WidgetDocument.wholeTap, turningOn: nil))
        XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).document.tap, .url(page), "the kept copy lost the tap")

        for bad in ["example.com/page", "https://me:pw@example.com"] {
            let refused = WidgetDocument.read(text(bad))
            XCTAssertEqual(refused.document.tap, .open, bad)
            XCTAssertEqual(refused.document.controls["go"]?.action, .open, bad)
            XCTAssertEqual(refused.notes.filter { $0.hasSuffix("so a tap opens Topo") }.count, 2, "\(refused.notes)")
        }
        let run = WidgetDocument.read(#"{"tap": {"kind": "run", "topo": ["notify", "hi"]}, "families": {"systemSmall": {"kind": "text", "text": "a"}}}"#)
        XCTAssertTrue(run.notes.contains { $0.contains("tap.kind is run, which this takes no run of") }, "\(run.notes)")
    }

    /// A document the mind wrote inside the byte budget is kept and drawn, though its kept copy,
    /// which writes out every text's style and design, is past the budget: 63 texts at their
    /// limit, with slashes.
    func testALargeDocumentIsKeptAndDrawn() throws {
        let words = String(repeating: "a/b ", count: 50)
        let texts = (0..<63).map { _ in #"{"kind":"text","text":"\#(words)"}"# }.joined(separator: ",")
        let input = #"{"version":1,"families":{"systemLarge":{"kind":"vstack","children":[\#(texts)]}}}"#
        XCTAssertLessThanOrEqual(input.utf8.count, WidgetDocument.byteLimit)
        let reading = WidgetDocument.read(input)
        XCTAssertEqual(reading.notes, [])
        XCTAssertGreaterThan(reading.document.text.utf8.count, WidgetDocument.byteLimit, "the kept copy fits the budget, so this holds nothing")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("widget-large-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SurfaceStore(folder: folder)
        let revision = try store.write(reading.document, slot: "demo")
        let kept = try XCTUnwrap(store.read(slot: "demo"))
        XCTAssertTrue(kept.readable, "the kept copy was not read: \(kept.state)")
        XCTAssertEqual(kept.notes, [])
        var expected = reading.document
        expected.revision = revision
        XCTAssertEqual(kept.document, expected)
    }

    /// `accessoryInline` draws one line of whatever tree it is given, the default's included.
    func testTheDefaultDrawsOneLineInline() throws {
        let reading = WidgetDocument.read(#"""
        {"families": {"default": {"kind": "vstack", "children": [{"kind": "text", "text": "one"}, {"kind": "text", "text": "two"},
          {"kind": "button", "id": "go", "label": "Go", "action": {"kind": "open"}}]}}}
        """#)
        XCTAssertTrue(reading.notes.contains { $0.contains("on accessoryInline") && $0.contains("one text and one glyph") }, "\(reading.notes)")
        let kids = try children(XCTUnwrap(reading.document.tree(for: .accessoryInline)))
        XCTAssertEqual(kids, [.text(.init(text: "one"))])
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, [])
    }

    /// A control's label is nodes against the document's budget: 500 words, or 64 text nodes,
    /// are cut at it.
    func testALabelCountsAgainstTheNodeBudget() throws {
        let words = (0..<500).map { #""w\#($0)""# }.joined(separator: ",")
        let nodes = (0..<64).map { #"{"kind": "text", "text": "t\#($0)"}"# }.joined(separator: ",")
        for label in [words, nodes] {
            let reading = read(#"{"kind": "button", "id": "go", "label": [\#(label)], "action": {"kind": "open"}}"#)
            XCTAssertEqual(reading.state, .read(nodes: WidgetDocument.nodeLimit))
            guard case .control(let control) = try tree(reading) else { return XCTFail() }
            XCTAssertEqual(control.label.count, WidgetDocument.nodeLimit - 1)
            XCTAssertTrue(reading.notes.contains { $0.contains("past the 64 nodes") }, "\(reading.notes)")
        }
    }

    func testAFifthImageIsDropped() throws {
        let images = (0..<5).map { #"{"kind": "image", "name": "i\#($0)"}"# }.joined(separator: ",")
        let reading = read(#"{"kind": "vstack", "children": [\#(images)]}"#)
        XCTAssertEqual(try children(tree(reading)).count, 4)
        XCTAssertTrue(reading.notes.contains { $0.contains("past the 4 images") }, "\(reading.notes)")
    }

    /// #1070: an image's `width` and `height` are a shape's bounds, each read alone; each bad one is
    /// one note and the image stands without it; and the kept copy reads back the same.
    func testAnImagesSidesAreReadAndKept() throws {
        let reading = read(#"{"kind": "vstack", "children": [{"kind": "image", "name": "a", "height": 12}, {"kind": "image", "name": "b", "width": 0.5, "height": 400}, {"kind": "image", "name": "c"}]}"#)
        XCTAssertEqual(reading.notes, [])
        var tall = WidgetNode.Image(name: "a"), boxed = WidgetNode.Image(name: "b")
        tall.height = 12
        (boxed.width, boxed.height) = (0.5, 400)
        XCTAssertEqual(try children(tree(reading)), [.image(tall), .image(boxed), .image(.init(name: "c"))])
        let again = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document.families, reading.document.families)
        for (field, why) in [(#""width": 0.4"#, "width is 0.4"), (#""width": 401"#, "width is 401.0"),
                             (#""height": 0.4"#, "height is 0.4"), (#""height": 401"#, "height is 401.0"), (#""height": "tall""#, "height is not a length in points")] {
            let reading = read(#"{"kind": "image", "name": "a", \#(field)}"#)
            XCTAssertEqual(reading.notes.count, 1, "\(reading.notes)")
            XCTAssertTrue(reading.notes[0].contains(why), "\(reading.notes)")
            XCTAssertEqual(try tree(reading), .image(.init(name: "a")), field)
        }
        // An image refused for its name, or past the four, is its one note, its sides not said to be unknown.
        XCTAssertEqual(read(#"{"kind": "vstack", "children": [{"kind": "text", "text": "x"}, {"kind": "image", "name": "../x", "height": 12}]}"#).notes.count, 1)
        let five = (0..<5).map { #"{"kind": "image", "name": "i\#($0)", "width": 12, "height": 12}"# }.joined(separator: ", ")
        XCTAssertEqual(read(#"{"kind": "vstack", "children": [\#(five)]}"#).notes.count, 1)
    }

    /// A control and its label fit the node budget together, the label drawn from the id counted.
    func testAControlWithNoLabelAtTheBudgetIsCounted() throws {
        for texts in [61, 62] {
            let children = (0..<texts).map { #"{"kind": "text", "text": "\#($0)"}"# }
                + [#"{"kind": "button", "id": "go", "label": [{"kind": "topo"}], "action": {"kind": "open"}}"#]
            let reading = read(#"{"kind": "vstack", "children": [\#(children.joined(separator: ","))]}"#)
            var drawn = 0
            try tree(reading).walk { _ in drawn += 1 }
            XCTAssertLessThanOrEqual(drawn, WidgetDocument.nodeLimit, "\(texts) texts and a button draw \(drawn) nodes")
            XCTAssertEqual(reading.state, .read(nodes: drawn))
        }
    }

    /// The inline line drawn from the default is not kept, so a default at the budget is a
    /// document at the budget, and its kept copy reads with no notes.
    func testTheInlineDefaultIsNotKept() throws {
        let texts = (0..<63).map { #"{"kind": "text", "text": "\#($0)"}"# }.joined(separator: ",")
        let reading = WidgetDocument.read(#"{"families": {"default": {"kind": "vstack", "children": [\#(texts)]}}}"#)
        XCTAssertEqual(reading.state, .read(nodes: WidgetDocument.nodeLimit))
        XCTAssertNil(reading.document.families[.accessoryInline])
        XCTAssertEqual(try children(XCTUnwrap(reading.document.tree(for: .accessoryInline))), [.text(.init(text: "0"))])
        XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).notes, [])
    }

    /// What the app keeps is what was read, and a read of the kept copy is the same document with
    /// no notes.
    func testTheKeptCopyReadsBackTheSame() throws {
        let reading = WidgetDocument.read(Self.everyKind)
        XCTAssertEqual(reading.notes, [])
        var kept = reading.document
        kept.revision = 3
        let again = WidgetDocument.read(kept.text, from: .store)
        XCTAssertEqual(again.notes, [])
        XCTAssertEqual(again.document, kept)
    }

    // MARK: Review Focus 4 (widgets B): relevant

    private func relevant(_ contexts: String) -> WidgetDocument.Reading {
        WidgetDocument.read(#"{"version": 1, "relevant": \#(contexts), "families": {"default": {"kind": "divider"}}}"#)
    }

    /// Each lie a context can tell drops that context with a note naming it and why.
    func testRelevantRefusesEach() {
        let cases: [(String, String, String)] = [
            ("end before start", #"{"from": "2030-01-01T09:00:00Z", "to": "2030-01-01T08:00:00Z"}"#, "relevant.0 ends at or before it starts"),
            ("end at start", #"{"from": "2030-01-01T09:00:00Z", "to": "2030-01-01T09:00:00Z"}"#, "relevant.0 ends at or before it starts"),
            ("date not a date", #"{"from": "soon", "to": "2030-01-01T09:00:00Z"}"#, "relevant.0 has a from or to that is not an ISO 8601"),
            ("from alone", #"{"from": "2030-01-01T09:00:00Z"}"#, "relevant.0 is not a context"),
            ("radius too small", #"{"near": {"lat": 37, "lon": -122, "radius": 49}}"#, "relevant.0 has a radius outside 50–50000 m"),
            ("radius too large", #"{"near": {"lat": 37, "lon": -122, "radius": 50001}}"#, "relevant.0 has a radius outside 50–50000 m"),
            ("latitude off the Earth", #"{"near": {"lat": 91, "lon": 0, "radius": 100}}"#, "relevant.0 is not a place on the Earth"),
            ("longitude off the Earth", #"{"near": {"lat": 0, "lon": -181, "radius": 100}}"#, "relevant.0 is not a place on the Earth"),
            ("near not numbers", #"{"near": {"lat": "north", "lon": 0, "radius": 100}}"#, "relevant.0 is not {\"lat\", \"lon\", \"radius\"} in numbers"),
            ("near a boolean", #"{"near": {"lat": true, "lon": 0, "radius": 100}}"#, "relevant.0 is not {\"lat\", \"lon\", \"radius\"} in numbers"),
            ("unknown place", #"{"place": "gym"}"#, "relevant.0 is not a place: home, work, school, commute"),
            ("unknown sleep", #"{"sleep": "nap"}"#, "relevant.0 is not a sleep: bedtime, wakeup"),
            ("headphones false", #"{"headphones": false}"#, "relevant.0 is only ever true"),
            ("headphones a number", #"{"headphones": 1}"#, "relevant.0 is only ever true"),
            ("unknown context", #"{"fitness": "workout"}"#, "relevant.0 is not a context"),
            ("two keys", #"{"place": "home", "sleep": "bedtime"}"#, "relevant.0 is not a context"),
            ("not an object", #""bedtime""#, "relevant.0 is not a context"),
        ]
        for (rule, context, expected) in cases {
            let reading = relevant("[\(context)]")
            XCTAssertEqual(reading.document.relevant, [], "\(rule): kept a context that lies")
            XCTAssertTrue(reading.notes.contains { $0.contains(expected) }, "\(rule): expected a note with “\(expected)”, got \(reading.notes)")
            XCTAssertNotNil(reading.document.families[.default], "\(rule): a bad context took the tree with it")
        }
        let notAList = relevant(#"{"place": "home"}"#)
        XCTAssertEqual(notAList.document.relevant, [])
        XCTAssertTrue(notAList.notes.contains("relevant is not a list of contexts"), "\(notAList.notes)")
    }

    /// A bad context costs itself: the ones either side of it stand, in order, and past four the
    /// rest are dropped with a note.
    func testRelevantBadContextKeepsTheRest() throws {
        let reading = relevant(#"[{"place": "home"}, {"sleep": "nap"}, {"headphones": true}, {"near": {"lat": 1, "lon": 2, "radius": 50000}}, {"sleep": "wakeup"}, {"place": "work"}]"#)
        XCTAssertEqual(reading.document.relevant, [.place(.home), .headphones, .near(latitude: 1, longitude: 2, radius: 50000)])
        XCTAssertTrue(reading.notes.contains { $0.contains("relevant.1 is not a sleep") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains("relevant has 6 contexts, and a slot takes 4; the rest were dropped"), "\(reading.notes)")
        let dates = relevant(#"[{"from": "2030-01-01T08:00:00Z", "to": "2030-01-01T08:00:01Z"}]"#)
        XCTAssertEqual(dates.notes.filter { $0.hasPrefix("relevant") }, [])
        XCTAssertEqual(dates.document.relevant.count, 1)
    }

    static let everyKind = #"""
    {"version": 1, "tint": "primary", "until": "2030-01-01T00:00:00Z", "relevance": 0.5,
     "relevant": [{"from": "2030-01-01T08:00:00Z", "to": "2030-01-01T09:00:00Z"}, {"place": "commute"},
                  {"near": {"lat": 37.76, "lon": -122.42, "radius": 200}}, {"sleep": "bedtime"}],
     "tap": {"kind": "open"},
     "families": {"systemMedium": {"kind": "hstack", "spacing": 8, "alignment": "top", "children": [
       {"kind": "topo", "pose": "thinking"},
       {"kind": "vstack", "alignment": "leading", "children": [
         {"kind": "text", "text": "Hello", "style": "headline", "weight": "bold", "design": "rounded", "colour": ["#112233", "#445566"], "lines": 2},
         {"kind": "text", "date": "2030-01-01T00:00:00Z", "dateStyle": "timer"},
         {"kind": "glyph", "symbol": "star.fill", "colour": "signal", "size": 20},
         {"kind": "image", "name": "photo", "fit": "fill", "corner": 8},
         {"kind": "gauge", "value": 3, "min": 0, "max": 10, "label": "Steps", "style": "linear", "colour": "highlight"},
         {"kind": "progress", "value": 0.25, "thickness": 4, "track": "border"},
         {"kind": "shape", "shape": "capsule", "colour": "primary", "height": 4},
         {"kind": "chart", "series": [{"points": [[0, 1], [1.5, 2.25]], "colour": "signal", "width": 1, "dashed": true}], "band": {"points": [[0, 0, 1], [1, 1, 3]], "colour": "#88888844"},
          "markers": [{"x": 1.5, "y": 2.25, "text": "high", "side": "below", "colour": "primary"}], "x": {"min": -1, "max": 2, "labels": [{"at": 0, "text": "0"}]}, "y": {"labels": [{"at": 3, "text": "3"}]}},
         {"kind": "spacer", "min": 4}, {"kind": "divider"},
         {"kind": "zstack", "alignment": "bottomTrailing", "children": []}
       ]},
       {"kind": "vstack", "children": [
         {"kind": "button", "id": "hi", "label": [{"kind": "glyph", "symbol": "hand.wave"}, "Hi"], "action": {"kind": "turn", "say": "hello"}},
         {"kind": "toggle", "id": "lamp", "label": "Lamp", "on": true, "action": {"kind": "run", "topo": ["home", "set", "4F2A", "power"]}},
         {"kind": "link", "id": "open", "label": "Open", "action": {"kind": "open"}}
       ]}
     ]}}}
    """#
}

// MARK: The timeline

/// A document's `timeline`: steps that set named fields of nodes by id from a moment on, each
/// field judged by the node's own reader, a bad step costing itself alone.
extension WidgetDocumentTests {
    private static let noon = "2030-06-15T12:00:00Z"

    private func at(_ minutes: Int) -> String {
        WidgetReader.dates.string(from: WidgetReader.dates.date(from: Self.noon)! + TimeInterval(minutes * 60))
    }

    private func moment(_ minutes: Int) -> Date { WidgetReader.dates.date(from: Self.noon)! + TimeInterval(minutes * 60) }

    private func document(_ families: String, _ timeline: String, until: String? = nil) -> WidgetDocument.Reading {
        let end = until.map { #", "until": "\#($0)""# } ?? ""
        return WidgetDocument.read(#"{"version": 1, "families": \#(families), "timeline": \#(timeline)\#(end)}"#)
    }

    /// A node marked private keeps its mark under every step that changes it, in the tree drawn
    /// at each moment and in the kept copy, and the step is said nothing of for it.
    func testAStepKeepsItsNodesPrivateMark() throws {
        let reading = document(#"""
        {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "gauge", "id": "g", "value": 5, "min": 0, "max": 10, "private": true},
          {"kind": "text", "id": "t", "text": "72 bpm", "private": true},
          {"kind": "chart", "id": "c", "series": [{"points": [[0, 1], [6, 2]]}], "private": true}]}}
        """#, #"[{"at": "\#(at(0))", "set": {"g": {"value": 8}, "t": {"text": "80 bpm"}, "c": {"series": [{"points": [[0, 5], [6, 90]]}]}}}]"#)
        XCTAssertEqual(reading.notes, [])
        for kept in [reading.document, WidgetDocument.read(reading.document.text, from: .store).document] {
            let after = try children(XCTUnwrap(kept.tree(for: .systemSmall, at: moment(0))))
            let written = try children(XCTUnwrap(kept.tree(for: .systemSmall)))
            guard case .gauge(let gauge) = after[0], case .text(let text) = after[1], case .chart(let chart) = after[2],
                  case .chart(let before) = written[2] else { return XCTFail("\(after)") }
            XCTAssertEqual(gauge.value, 8)
            XCTAssertEqual(text.text, "80 bpm")
            XCTAssertEqual(chart.series[0].points.map(\.y), [5, 90])
            XCTAssertEqual(after.map(\.marks.private), [true, true, true], "a step lost its node's mark")
            XCTAssertNotEqual(chart.y, before.y, "the step moved no axis, so the next line shows nothing")
            XCTAssertEqual(chart.valueless, before.valueless, "a hidden chart shows that a step changed its values")
        }
    }

    /// A step keeps its node's `accent` as it keeps `private`, and a colour a step sets counts in
    /// the colour advice as the tree's own does: a state told by red, then by green, reads as one
    /// colour on a tinted Home Screen whichever moment it is.
    func testAStepKeepsItsNodesAccentAndItsColoursAreAdvisedOn() throws {
        let reading = document(#"""
        {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "gauge", "id": "g", "value": 5, "min": 0, "max": 10, "accent": true},
          {"kind": "shape", "id": "s", "colour": "#FF0000", "width": 8, "height": 8}]}}
        """#, ##"[{"at": "\##(at(0))", "set": {"g": {"value": 8}, "s": {"colour": "#00FF00"}}}]"##)
        XCTAssertEqual(reading.notes, [])
        let after = try children(XCTUnwrap(reading.document.tree(for: .systemSmall, at: moment(0))))
        XCTAssertEqual(after.map(\.marks.accent), [true, false], "a step lost its node's accent")
        XCTAssertEqual(reading.advice.count, 1, "\(reading.advice)")
        XCTAssertTrue(reading.advice.first?.contains("draws #00FF00, #FF0000, highlight, which a tinted") == true, "\(reading.advice)")
    }

    /// Each settable field a step sets out of its range is read as the tree's own would be: a
    /// gauge's value held to its bounds, words cut to the family's length, a symbol the system
    /// lacks drawn as the tree's fallback, each with a note under the step's path; a colour refused
    /// outright is the reader's default, no colour, as it is in the tree.
    func testAStepIsJudgedByTheNodesOwnReader() throws {
        let long = String(repeating: "w", count: 300)
        let reading = document(#"""
        {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "gauge", "id": "g", "value": 5, "min": 0, "max": 10},
          {"kind": "text", "id": "t", "text": "before", "colour": "primary"},
          {"kind": "glyph", "id": "s", "symbol": "sun.max"}]}}
        """#, #"[{"at": "\#(at(0))", "set": {"g": {"value": 50}, "t": {"text": "\#(long)", "colour": "nope"}, "s": {"symbol": "not-a-symbol-at-all"}}}]"#)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[0].set.g.value ") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[0].set.t.text ") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[0].set.t.colour ") }, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[0].set.s.symbol ") }, "\(reading.notes)")
        XCTAssertEqual(reading.notes.count, 4, "\(reading.notes)")
        let before = try children(XCTUnwrap(reading.document.tree(for: .systemSmall, at: moment(-1))))
        let after = try children(XCTUnwrap(reading.document.tree(for: .systemSmall, at: moment(0))))
        guard case .gauge(let gauge) = after[0], case .text(let text) = after[1], case .glyph(let glyph) = after[2],
              case .text(let was) = before[1] else { return XCTFail("\(after)") }
        XCTAssertEqual(gauge.value, 10)
        XCTAssertEqual(text.text.count, WidgetDocument.textLimit)
        XCTAssertNil(text.colour, "a refused colour was drawn")
        XCTAssertEqual(was.text, "before")
        XCTAssertEqual(was.colour, .token(.primary))
        XCTAssertEqual(glyph.symbol, "questionmark")
    }

    /// A step's `relevance` holds from its `at` until a later step says otherwise, whether or not
    /// the step sets a field, and is kept as written; a step at the score already held changes nothing.
    func testAStepScoresTheDocumentFromItsMoment() throws {
        let families = #"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#
        let steps = #"""
        [{"at": "\#(at(0))", "relevance": 0.9}, {"at": "\#(at(10))", "set": {"t": {"text": "ten"}}},
         {"at": "\#(at(20))", "relevance": 0.9}, {"at": "\#(at(30))", "set": {"t": {"text": "thirty"}}, "relevance": 0.1}]
        """#
        let reading = WidgetDocument.read(#"{"version": 1, "relevance": 0.4, "families": \#(families), "timeline": \#(steps)}"#)
        XCTAssertEqual(reading.notes, [])
        for document in [reading.document, WidgetDocument.read(reading.document.text, from: .store).document] {
            XCTAssertEqual(document.steps.map(\.at), [0, 10, 20, 30].map(moment))
            XCTAssertEqual([-1, 0, 10, 29, 30, 99].map { document.relevance(at: moment($0)) }, [0.4, 0.9, 0.9, 0.9, 0.1, 0.1])
            XCTAssertEqual(document.scores(after: moment(-1)), [WidgetScore(at: moment(0), score: 0.9), WidgetScore(at: moment(30), score: 0.1)])
            XCTAssertEqual(document.stages(for: .systemSmall, after: moment(-1)).map(\.at), [moment(10), moment(30)], "a score alone draws nothing new")
        }
        let unscored = document(families, #"[{"at": "\#(at(0))", "relevance": 1}]"#).document
        XCTAssertNil(unscored.relevance(at: moment(-1)))
        // A step back to the document's own score is a change where an earlier step had moved it.
        let back = WidgetDocument.read(#"{"version": 1, "relevance": 0.2, "families": \#(families), "timeline": [{"at": "\#(at(-10))", "relevance": 0.9}, {"at": "\#(at(10))", "relevance": 0.2}]}"#).document
        XCTAssertEqual(back.scores(after: moment(0)), [WidgetScore(at: moment(10), score: 0.2)])
        XCTAssertEqual(unscored.relevance(at: moment(0)), 1)
    }

    /// A bad score costs itself and the step's fields stand; a good one stands where the step's
    /// `set` is refused or names nothing; and a step with neither is dropped.
    func testABadScoreCostsItselfAlone() throws {
        let reading = document(#"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#, #"""
        [{"at": "\#(at(0))", "set": {"t": {"text": "zero"}}, "relevance": 1.5}, {"at": "\#(at(10))", "relevance": "high"},
         {"at": "\#(at(20))", "set": "words", "relevance": 0.2}, {"at": "\#(at(30))", "set": {"nobody": {"text": "x"}}, "relevance": 0.3},
         {"at": "\#(at(32))", "relevance": 0.8}, {"at": "\#(at(40))", "relevance": -0.5}, {"at": "\#(at(50))", "relevance": true}]
        """#)
        let notes = reading.notes
        XCTAssertTrue(notes.contains("timeline[0].relevance is not a number between 0 and 1"), "\(notes)")
        XCTAssertTrue(notes.contains("timeline[1].relevance is not a number between 0 and 1"), "\(notes)")
        XCTAssertTrue(notes.contains("timeline[1].set is not an object of fields by node id, and the step was dropped"), "\(notes)")
        XCTAssertTrue(notes.contains("timeline[2].set is not an object of fields by node id, and was not read"), "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[3].set.nobody names no text") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[4].at is 120 seconds after timeline[3]") }, "\(notes)")
        XCTAssertTrue(notes.contains("timeline[5].relevance is not a number between 0 and 1"), "\(notes)")
        XCTAssertTrue(notes.contains("timeline[6].relevance is not a number between 0 and 1"), "\(notes)")
        XCTAssertEqual(notes.count, 10, "\(notes)")
        XCTAssertEqual(reading.document.steps.map(\.at), [0, 20, 30].map(moment))
        XCTAssertEqual(reading.document.steps.map(\.relevance), [nil, 0.2, 0.3])
    }

    /// A step that scores is an entry of every family's timeline, so the archive is counted at it
    /// whatever its `set` names, once where it names a node of the tree as well.
    func testAScoreIsCountedInTheArchive() {
        let tree: [String: Any] = ["kind": "text", "id": "t", "text": "a"]
        XCTAssertEqual(WidgetReader.timeline(tree, steps: [["t"], ["u"]], scored: 3).entries, 5)
        let gauges = (0..<54).map { _ in #"{"kind": "gauge", "value": 1, "min": 0, "max": 2}"# }.joined(separator: ", ")
        let scores = (0..<31).map { #"{"at": "\#(at($0 * 10))", "relevance": \#($0.isMultiple(of: 2) ? 1 : 0)}"# }.joined(separator: ", ")
        let families = #"{"systemLarge": {"kind": "vstack", "children": [\#(gauges)]}}"#
        XCTAssertEqual(WidgetDocument.read(#"{"version": 1, "families": \#(families)}"#).notes, [])
        XCTAssertTrue(document(families, "[\(scores)]").notes.contains { $0.contains("32 entries, for its steps") })
        // Sixteen steps are seventeen entries, which this tree fits, whether they set, score or do both.
        let named = #"{"systemLarge": {"kind": "vstack", "children": [{"kind": "text", "id": "t", "text": "a"}, \#(gauges)]}}"#
        for also in ["", #", "relevance": 0.5"#] {
            let steps = (0..<16).map { #"{"at": "\#(at($0 * 10))", "set": {"t": {"text": "\#($0)"}}\#(also)}"# }.joined(separator: ", ")
            XCTAssertEqual(document(named, "[\(steps)]").notes, [], "steps with\(also)")
        }
    }

    /// `set` says when a score is past the first timeline, though no family draws anything new.
    func testAScorePastTheFirstTimelineIsAdvisedOn() {
        let scores = (0..<40).map { #"{"at": "\#(at($0 * 10))", "relevance": \#($0.isMultiple(of: 2) ? 1 : 0)}"# }.joined(separator: ", ")
        let reading = document(#"{"systemSmall": {"kind": "divider"}}"#, "[\(scores)]")
        XCTAssertEqual(reading.notes, [])
        XCTAssertTrue(WidgetTimeline.advice(reading.document, now: moment(-1))?.hasPrefix("timeline: its steps run to \(at(390))") == true)
        XCTAssertNil(WidgetTimeline.advice(reading.document, now: moment(200)))
    }

    /// A step that is wrong in any way costs that step, or that field, and nothing else: the
    /// tree as written, and the good step beside them, stand.
    func testABadStepCostsItselfAlone() throws {
        let reading = document(#"""
        {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "text", "id": "t", "text": "base"},
          {"kind": "button", "id": "b", "label": "Go", "action": {"kind": "open"}}]}}
        """#, #"""
        [{"at": "yesterday", "set": {"t": {"text": "bad at"}}},
         {"at": "\#(at(0))", "set": {"t": {"text": "good", "date": "\#(at(60))"}, "nobody": {"text": "x"}, "b": {"text": "x"}, "Bad Id": {}}},
         {"at": "\#(at(2))", "set": {"t": {"text": "too soon"}}},
         {"at": "\#(at(10))", "set": "not an object"},
         {"at": "\#(at(20))", "set": {"t": {"text": "late"}}, "relevant": 1},
         {"at": "\#(at(120))", "set": {"t": {"text": "past until"}}}]
        """#, until: at(90))
        let notes = reading.notes
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].at ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.t.date is not a field a step sets on a text") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.nobody names no text") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.b names a control") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.Bad Id is not a node id") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[2].at is 120 seconds after timeline[1]") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[3].set is not an object") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[4].relevant is not a field of a step") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[5].at is at or past until") }, "\(notes)")
        XCTAssertEqual(reading.document.steps.map(\.at), [moment(0), moment(20)])
        func words(_ minutes: Int) throws -> String {
            let kids = try children(XCTUnwrap(reading.document.tree(for: .systemSmall, at: moment(minutes))))
            guard case .text(let text) = kids[0] else { XCTFail("\(kids)"); return "" }
            XCTAssertNil(text.date, "a step set a date")
            return text.text
        }
        XCTAssertEqual(try words(-1), "base")
        XCTAssertEqual(try words(0), "good")
        XCTAssertEqual(try words(5), "good")
        XCTAssertEqual(try words(20), "late")
        XCTAssertEqual(reading.document.controls["b"]?.action, .open)
    }

    /// The steps and the ids are written into the kept copy, which reads back to the same document
    /// with no notes, as a toggle's tap and an image re-encode it.
    func testStepsAndIdsReadBackFromTheKeptCopy() throws {
        let reading = document(#"""
        {"default": {"kind": "vstack", "children": [
          {"kind": "gauge", "id": "g", "value": 5, "min": 0, "max": 10, "label": "kWh"},
          {"kind": "progress", "id": "p", "value": 0.2},
          {"kind": "shape", "id": "sh", "colour": "highlight", "width": 10}]},
         "accessoryRectangular": {"kind": "text", "id": "t", "text": "now"}}
        """#, #"""
        [{"at": "\#(at(0))", "set": {"g": {"value": 50, "label": "MWh"}, "t": {"text": "later", "colour": "#FF000080"}}},
         {"at": "\#(at(30))", "set": {"p": {"value": 0.9, "colour": "signal"}, "sh": {"width": 40, "height": 2}}}]
        """#)
        XCTAssertEqual(reading.notes.filter { $0.hasPrefix("timeline") }.count, 1, "the gauge's value: \(reading.notes)")
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, reading.notes.filter { $0.hasPrefix("timeline") }, "the kept copy is judged again as the mind's was")
        var expected = reading.document
        expected.revision = kept.document.revision
        XCTAssertEqual(kept.document, expected)
        for family in [WidgetFamilyName.default, .accessoryRectangular, .systemSmall] {
            for minutes in [-1, 0, 29, 30, 600] {
                XCTAssertEqual(kept.document.tree(for: family, at: moment(minutes)), reading.document.tree(for: family, at: moment(minutes)),
                               "\(family.rawValue) at \(minutes)")
            }
        }
    }

    /// An id names a node of one kind across families, once in each; a step naming it changes
    /// every family's. An id on a stack, an image or a control's label, one used twice in a family,
    /// or one another family gives a control or a node of another kind, is not kept.
    func testIdsNameOneKindInEveryFamily() throws {
        let reading = document(#"""
        {"systemSmall": {"kind": "vstack", "id": "stack", "children": [
           {"kind": "text", "id": "t", "text": "small"},
           {"kind": "text", "id": "t", "text": "twice"},
           {"kind": "button", "id": "b", "label": [{"kind": "text", "id": "inlabel", "text": "Go"}], "action": {"kind": "open"}}]},
         "systemMedium": {"kind": "vstack", "children": [
           {"kind": "text", "id": "t", "text": "medium"},
           {"kind": "gauge", "id": "b", "value": 0.5},
           {"kind": "glyph", "id": "t2", "symbol": "sun.max"}]},
         "systemLarge": {"kind": "gauge", "id": "t2", "value": 0.5}}
        """#, #"[{"at": "\#(at(0))", "set": {"t": {"text": "stepped"}}}]"#)
        let notes = reading.notes
        XCTAssertTrue(notes.contains { $0.hasPrefix("families.systemSmall.id names a vstack") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("families.systemSmall.children[1].id is t, which another node or control in this family has") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("families.systemSmall.children[2].label[0].id is on a control's label") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("families.systemMedium.children[1].id is b, which another family uses for a control") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("families.systemLarge.id is t2, which another family uses for a glyph") }, "\(notes)")
        for family in [WidgetFamilyName.systemSmall, .systemMedium] {
            let kids = try children(XCTUnwrap(reading.document.tree(for: family, at: moment(0))))
            guard case .text(let text) = kids[0] else { return XCTFail("\(kids)") }
            XCTAssertEqual(text.text, "stepped", family.rawValue)
            if family == .systemSmall, case .text(let second) = kids[1] { XCTAssertEqual(second.text, "twice", "a node whose id was not kept was stepped") }
        }
    }

    /// A tree a step names is counted at the entries its steps make, not at one, and the node a
    /// step names at its heaviest: a text whose step's words do not fit beside 31 gauges is cut
    /// with a note naming its steps, where the same tree with light steps keeps it, and with no
    /// steps at all keeps every gauge at one entry.
    func testStepsCountTheirEntriesAtTheHeaviestStep() throws {
        let filler = String(repeating: "f", count: WidgetDocument.textLimit)
        let gauge = #"{"kind": "gauge", "value": 0.4}"#
        let body = #"{"kind": "vstack", "children": [\#(Array(repeating: gauge, count: 31).joined(separator: ", ")), {"kind": "text", "text": "\#(filler)"}, {"kind": "text", "id": "t", "text": "x"}]}"#
        // The room the gauges and the filler leave fits the target's light words and not its heavy ones.
        let room = WidgetArchive.room(entries: WidgetArchive.entryLimit, images: false)
        let left = room - WidgetArchive.stack - 31 * WidgetArchive.cost(.gauge(.init(value: 0))) - WidgetArchive.cost(.text(.init(text: filler)))
        XCTAssertGreaterThanOrEqual(left, WidgetArchive.cost(.text(.init(text: "x"))))
        XCTAssertLessThan(left, WidgetArchive.cost(.text(.init(text: filler))))
        func steps(_ words: (Int) -> String) -> String {
            "[" + (0..<31).map { #"{"at": "\#(at($0 * 5))", "set": {"t": {"text": "\#(words($0))"}}}"# }.joined(separator: ", ") + "]"
        }
        let heavy = document(#"{"systemLarge": \#(body)}"#, steps { $0 == 7 ? filler : "y\($0)" })
        let heavyKids = try children(tree(heavy, .systemLarge))
        XCTAssertEqual(heavyKids.count, 32, "\(heavy.notes)")
        XCTAssertTrue(heavy.notes.contains { $0.hasPrefix("families.systemLarge.children[32] is cut") && $0.contains("32 entries, for its steps,") }, "\(heavy.notes)")
        XCTAssertEqual(heavy.document.steps, [], "a cut node kept its steps")
        let light = document(#"{"systemLarge": \#(body)}"#, steps { "y\($0)" })
        XCTAssertEqual(light.notes, [])
        XCTAssertEqual(try children(tree(light, .systemLarge)).count, 33)
        XCTAssertEqual(light.document.steps.count, 31)
    }
    /// A step's fields are judged in each family against that family's node, on the mind's read
    /// and on every read of the kept copy alike: one gauge's bounds do not hold another's value,
    /// a range the step makes wrong falls back to 0 to 1 in both reads, and what a step's field
    /// does to a field it did not set (a range reset, a value put past a new max) is said.
    func testAStepIsJudgedInEachFamilyOnEveryRead() throws {
        let reading = document(#"""
        {"default": {"kind": "gauge", "id": "g", "min": 0, "max": 10, "value": 5},
         "systemMedium": {"kind": "gauge", "id": "g", "min": 0, "max": 100, "value": 5},
         "systemLarge": {"kind": "gauge", "id": "h", "min": -10, "max": 10, "value": 0},
         "accessoryCircular": {"kind": "gauge", "id": "k", "min": 0, "max": 10, "value": 5}}
        """#, #"[{"at": "\#(at(0))", "set": {"g": {"value": 50}, "h": {"max": -20}, "k": {"min": 20}}}]"#)
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        for document in [reading.document, kept.document] {
            func gauge(_ family: WidgetFamilyName) -> WidgetNode.Gauge? {
                if case .gauge(let gauge)? = document.tree(for: family, at: moment(0)) { gauge } else { nil }
            }
            XCTAssertEqual(gauge(.systemSmall)?.value, 10, "the default's bounds")
            XCTAssertEqual(gauge(.systemMedium)?.value, 50, "the medium gauge took another family's bounds")
            XCTAssertEqual(gauge(.systemLarge).map { [$0.min, $0.max, $0.value] }, [0, 1, 0])
            XCTAssertEqual(gauge(.accessoryCircular).map { [$0.min, $0.max, $0.value] }, [0, 1, 1])
        }
        let notes = reading.notes.filter { $0.hasPrefix("timeline") }
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.g.value ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.h.max ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.k.max ") }, "a range a step's min put wrong was not said: \(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.k.value ") }, "a value a step's range moved was not said: \(notes)")
    }

    /// A step is read over the node as kept, so a field the reader clamped there stays clamped
    /// under the step, and the kept copy, which holds the clamped node, draws the same.
    func testAStepIsReadOverTheNodeAsKept() throws {
        let reading = document(#"{"systemSmall": {"kind": "gauge", "id": "g", "min": 0, "max": 10, "value": 50}}"#,
                               #"[{"at": "\#(at(0))", "set": {"g": {"max": 100}}}]"#)
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, [])
        for document in [reading.document, kept.document] {
            guard case .gauge(let gauge)? = document.tree(for: .systemSmall, at: moment(0)) else { return XCTFail("not a gauge") }
            XCTAssertEqual([gauge.min, gauge.max, gauge.value], [0, 100, 10])
        }
        // The other kinds a step sets, each over a field the reader refused or held to its range.
        let others = document(#"""
        {"systemSmall": {"kind": "vstack", "children": [
          {"kind": "text", "id": "t", "text": "\#(String(repeating: "a", count: 500))", "colour": "nope"},
          {"kind": "progress", "id": "p", "value": 5, "colour": "nope"},
          {"kind": "shape", "id": "s", "form": "rectangle", "width": 5000, "height": -3}]}}
        """#, #"[{"at": "\#(at(0))", "set": {"t": {"colour": "signal"}, "p": {"colour": "signal"}, "s": {"colour": "signal"}}}]"#)
        let back = WidgetDocument.read(others.document.text, from: .store)
        XCTAssertEqual(back.notes, [])
        for minute in [-1, 0] {
            XCTAssertEqual(back.document.tree(for: .systemSmall, at: moment(minute)), others.document.tree(for: .systemSmall, at: moment(minute)), "at \(minute)")
        }
    }

    /// A step that sets nothing (an id no node carries, or a field the named node's kind does not
    /// take) holds no place in the spacing or the limit, so the good step beside it stands.
    func testAStepThatSetsNothingTakesNoOtherStepsPlace() throws {
        let tree = #"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#
        let close = document(tree, #"[{"at": "\#(at(0))", "set": {"nobody": {"text": "x"}}}, {"at": "\#(at(1))", "set": {"t": {"width": 4}}}, {"at": "\#(at(2))", "set": {"t": {"text": "good"}}}]"#)
        XCTAssertTrue(close.notes.contains { $0.hasPrefix("timeline[0].set.nobody names no text") }, "\(close.notes)")
        XCTAssertTrue(close.notes.contains { $0.hasPrefix("timeline[1].set.t.width is not a field a step sets on a text") }, "\(close.notes)")
        XCTAssertFalse(close.notes.contains { $0.hasPrefix("timeline[2]") }, "\(close.notes)")
        XCTAssertEqual(close.document.steps.map(\.at), [moment(2)])
        let idle = (0..<WidgetDocument.stepLimit).map { #"{"at": "\#(at($0 * 10))", "set": {"nobody": {"text": "x"}}}"# }
        let many = document(tree, "[" + (idle + [#"{"at": "\#(at(WidgetDocument.stepLimit * 10))", "set": {"t": {"text": "good"}}}"#]).joined(separator: ", ") + "]")
        XCTAssertEqual(many.document.steps.map(\.at), [moment(WidgetDocument.stepLimit * 10)])
        XCTAssertFalse(many.notes.contains { $0.contains("steps a timeline holds") }, "\(many.notes)")
        // A node the reader drops whatever the steps, under a kind it does not know or past the
        // depth, is no step's target either.
        var deep = #"{"kind": "text", "id": "d", "text": "deep"}"#
        for _ in 0..<WidgetDocument.depthLimit { deep = #"{"kind": "vstack", "children": [\#(deep)]}"# }
        let dropped = document(#"{"systemSmall": {"kind": "vstack", "children": [{"kind": "text", "id": "t", "text": "base"}, {"kind": "nope", "children": [{"kind": "text", "id": "u", "text": "x"}]}, \#(deep)]}}"#,
                               #"[{"at": "\#(at(0))", "set": {"u": {"text": "x"}}}, {"at": "\#(at(1))", "set": {"d": {"text": "x"}}}, {"at": "\#(at(2))", "set": {"t": {"text": "good"}}}]"#)
        XCTAssertEqual(dropped.document.steps.map(\.at), [moment(2)], "\(dropped.notes)")
        for reading in [close, many, dropped] {
            XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).document, reading.document)
        }
    }

    /// A chart's markers move at each step, drawn where the step puts them on the mind's read and
    /// on the kept copy's, with nothing said.
    func testAChartStepMovesItsMarker() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[6, 9], [12, 16], [18, 14]]}], "markers": [{"x": 6, "y": 9, "text": "now"}]}}"#,
                               #"[{"at": "\#(at(0))", "set": {"c": {"markers": [{"x": 12, "y": 16, "text": "now"}]}}}, {"at": "\#(at(10))", "set": {"c": {"markers": [{"x": 18, "y": 14, "text": "now"}]}}}]"#)
        XCTAssertEqual(reading.notes, [])
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, [])
        for document in [reading.document, kept.document] {
            func marker(_ minute: Int) -> [Double]? {
                guard case .chart(let chart)? = document.tree(for: .systemSmall, at: moment(minute)) else { return nil }
                return chart.markers.first.map { [$0.at.x, $0.at.y] }
            }
            XCTAssertEqual(marker(-1), [6, 9])
            XCTAssertEqual(marker(0), [12, 16])
            XCTAssertEqual(marker(10), [18, 14])
        }
    }

    /// An axis end the document did not write is the points' own under each step, wider or
    /// narrower than the tree's, and one it wrote holds; nothing is said of an end not written,
    /// and the kept copy draws the same at every moment.
    func testAChartAxisNotWrittenFitsEachStepsPoints() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[6, 9], [24, 14]]}], "y": {"min": 0, "max": 30}}}"#,
                               #"[{"at": "\#(at(0))", "set": {"c": {"series": [{"points": [[0, 5], [30, 20]]}]}}}, {"at": "\#(at(10))", "set": {"c": {"series": [{"points": [[10, 10], [12, 11]]}]}}}]"#)
        XCTAssertEqual(reading.notes, [])
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, [])
        for (minute, x) in [(-1, [6.0, 24]), (0, [0, 30]), (10, [10, 12])] {
            for document in [reading.document, kept.document] {
                guard case .chart(let chart)? = document.tree(for: .systemSmall, at: moment(minute)) else { return XCTFail("not a chart") }
                XCTAssertEqual([chart.x.min, chart.x.max], x, "x at \(minute)")
                XCTAssertEqual([chart.y.min, chart.y.max], [0, 30], "y at \(minute)")
            }
        }
    }

    /// A step that leaves a chart with nothing to draw is not read for it, with a note, and the
    /// step after it lays its fields over the tree's, not over the bad step's.
    func testAChartStepWithNothingToDrawCostsItselfAlone() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[6, 9], [12, 16]]}]}}"#,
                               #"[{"at": "\#(at(0))", "set": {"c": {"series": [{"points": [[1, 1]]}]}}}, {"at": "\#(at(10))", "set": {"c": {"markers": [{"x": 12, "y": 16}]}}}]"#)
        let said = reading.notes.filter { $0.hasPrefix("timeline[0].set.c ") }
        XCTAssertEqual(said, ["timeline[0].set.c leaves families.systemSmall's chart with nothing to draw, so the step's fields for it there were not read"], "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[0].set.c.series[0].points ") }, "\(reading.notes)")
        XCTAssertEqual(reading.document.steps.map(\.at), [moment(10)])
        for document in [reading.document, WidgetDocument.read(reading.document.text, from: .store).document] {
            guard case .chart(let chart)? = document.tree(for: .systemSmall, at: moment(10)) else { return XCTFail("not a chart") }
            XCTAssertEqual(chart.series.first?.points.count, 2)
            XCTAssertEqual(chart.markers.count, 1)
        }
    }

    /// What is advised of a chart as written is advised once, under the tree, and not again under
    /// a step that does not change it; a step that brings its own is advised of it.
    func testAChartsAdviceIsSaidOnceAndAStepsOwnUnderIt() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[6, 9], [12, 16]]}], "x": {"min": 0}}}"#,
                               #"[{"at": "\#(at(0))", "set": {"c": {"markers": [{"x": 6, "y": 9}]}}}, {"at": "\#(at(10))", "set": {"c": {"x": {"min": 6, "max": 30}}}}]"#)
        let runs = reading.advice.filter { $0.contains(".x runs ") }
        XCTAssertEqual(runs.filter { $0.hasPrefix("families.systemSmall.x runs ") }.count, 1, "\(runs)")
        XCTAssertFalse(runs.contains { $0.hasPrefix("timeline[0]") }, "\(runs)")
        XCTAssertEqual(runs.filter { $0.hasPrefix("timeline[1].set.c.x runs ") }.count, 1, "\(runs)")
    }

    /// A chart step's bad fields are refused as the tree's are, each under the step's own path and
    /// again under a later step that sets them again, and the kept copy draws what was taken.
    func testAChartStepsBadFieldsAreSaidUnderEachStep() throws {
        // Nine markers, the first with an x that is not a number.
        let nine = #"[{"x": "a", "y": 1}, "# + (1..<9).map { #"{"x": \#($0), "y": 1}"# }.joined(separator: ", ") + "]"
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[0, 0], [10, 10]]}]}}"#, #"""
        [{"at": "\#(at(0))", "set": {"c": {"series": [{"points": [[0, 0], [5], [1e10, 1], [10, 10]]}], "band": {"points": [[0, 5, 1], [2, 1, 3], [10, 1, 3]]}, "markers": \#(nine)}}},
         {"at": "\#(at(10))", "set": {"c": {"markers": \#(nine)}}}]
        """#)
        let notes = reading.notes
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.c.series[0].points ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.c.band.points ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.c.markers has 9") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.c.markers has 9") }, "a later step's own refusal went unsaid: \(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.c.markers[0] has an x or a y") }, "a later step's own nested refusal went unsaid: \(notes)")
        // The kept copy keeps each step's fields as written and judges them again, saying the same.
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        XCTAssertEqual(kept.notes, notes.filter { $0.hasPrefix("timeline") })
        for minute in [0, 10] {
            XCTAssertEqual(kept.document.tree(for: .systemSmall, at: moment(minute)), reading.document.tree(for: .systemSmall, at: moment(minute)), "at \(minute)")
        }
        guard case .chart(let chart)? = reading.document.tree(for: .systemSmall, at: moment(0)) else { return XCTFail("not a chart") }
        XCTAssertEqual(chart.series.first?.points.count, 2)
        XCTAssertEqual(chart.band?.spans.count, 2)
        XCTAssertEqual(chart.markers.count, WidgetDocument.markLimit - 1)
    }

    /// A chart a step fills with points is charged at that step: the room that holds the chart as
    /// written cuts it when a step's series would not fit, and the steps go with it.
    func testAChartIsChargedAtItsHeaviestStep() throws {
        let gauge = #"{"kind": "gauge", "value": 0.4}"#
        let body = #"{"kind": "vstack", "children": [\#(Array(repeating: gauge, count: 25).joined(separator: ", ")), {"kind": "chart", "id": "c", "series": [{"points": [[0, 0], [99, 5]]}]}]}"#
        let line = (0..<WidgetDocument.pointLimit).map { WidgetNode.Chart.Point(x: Double($0), y: Double($0 % 7)) }
        let heavyChart = WidgetNode.Chart(series: Array(repeating: .init(points: line), count: WidgetDocument.seriesLimit))
        let lightChart = WidgetNode.Chart(series: [.init(points: [.init(x: 0, y: 0), .init(x: 99, y: 5)])], markers: [.init(at: .init(x: 1, y: 1))])
        let left = WidgetArchive.room(entries: WidgetArchive.entryLimit, images: false) - WidgetArchive.stack - 25 * WidgetArchive.cost(.gauge(.init(value: 0)))
        XCTAssertGreaterThanOrEqual(left, WidgetArchive.cost(.chart(lightChart)))
        XCTAssertLessThan(left, WidgetArchive.cost(.chart(heavyChart)))
        let series = "[" + Array(repeating: #"{"points": [\#(line.map { "[\(Int($0.x)), \(Int($0.y))]" }.joined(separator: ", "))]}"#, count: WidgetDocument.seriesLimit).joined(separator: ", ") + "]"
        func steps(heavy: Bool) -> String {
            "[" + (0..<31).map { index in
                let fields = heavy && index == 7 ? #"{"series": \#(series)}"# : #"{"markers": [{"x": 1, "y": 1}]}"#
                return #"{"at": "\#(at(index * 5))", "set": {"c": \#(fields)}}"#
            }.joined(separator: ", ") + "]"
        }
        let heavy = document(#"{"systemLarge": \#(body)}"#, steps(heavy: true))
        XCTAssertEqual(try children(tree(heavy, .systemLarge)).count, 25, "\(heavy.notes)")
        XCTAssertTrue(heavy.notes.contains { $0.hasPrefix("families.systemLarge.children[25] is cut") && $0.contains("32 entries, for its steps,") }, "\(heavy.notes)")
        XCTAssertEqual(heavy.document.steps, [], "a cut chart kept its steps")
        let light = document(#"{"systemLarge": \#(body)}"#, steps(heavy: false))
        XCTAssertEqual(light.notes, [])
        XCTAssertEqual(try children(tree(light, .systemLarge)).count, 26)
        XCTAssertEqual(light.document.steps.count, 31)
    }

    /// An axis end is kept as the document wrote it: a range widened about a flat line is widened
    /// again from what was written, so a step's points draw against the written end alone and
    /// nothing is said of an end nobody wrote; an end written past a point is the points' own.
    func testAnAxisEndIsKeptAsWritten() throws {
        let flat = document(#"{"systemSmall": {"kind": "chart", "id": "rain", "series": [{"points": [[6, 0], [12, 0], [18, 0]]}], "y": {"min": 0}}}"#,
                            #"[{"at": "\#(at(0))", "set": {"rain": {"series": [{"points": [[6, 0], [12, 3], [18, 1]]}]}}}, {"at": "\#(at(10))", "set": {"rain": {"series": [{"points": [[6, 0], [12, 0.3], [18, 0.1]]}]}}}]"#)
        XCTAssertEqual(flat.notes, [])
        let kept = WidgetDocument.read(flat.document.text, from: .store)
        XCTAssertEqual(kept.notes, [])
        for (minute, y) in [(-1, [-0.5, 0.5]), (0, [0, 3]), (10, [0, 0.3])] {
            for document in [flat.document, kept.document] {
                guard case .chart(let chart)? = document.tree(for: .systemSmall, at: moment(minute)) else { return XCTFail("not a chart") }
                XCTAssertEqual(chart.y.min, y[0], accuracy: 1e-9, "y.min at \(minute)")
                XCTAssertEqual(chart.y.max, y[1], accuracy: 1e-9, "y.max at \(minute)")
            }
        }
        let past = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[0, 5], [10, 9]]}], "y": {"min": 8}}}"#,
                            #"[{"at": "\#(at(0))", "set": {"c": {"series": [{"points": [[0, 3], [10, 9]]}]}}}]"#)
        XCTAssertEqual(past.notes.filter { $0.hasPrefix("families.systemSmall.y.min ") }.count, 1, "\(past.notes)")
        XCTAssertEqual(past.notes.filter { $0.hasPrefix("timeline") }, [], "a step was told of an end nobody wrote")
        XCTAssertEqual(WidgetDocument.read(past.document.text, from: .store).notes, [])
    }

    /// A step that leaves its chart nothing to draw teaches the steps after it nothing: a later
    /// step's own consequence is said under that step.
    func testAStepNotReadHearsNothingForTheStepsAfter() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[0, 0], [10, 10]]}], "y": {"labels": [{"at": 10, "text": "10"}]}}}"#,
                               #"[{"at": "\#(at(0))", "set": {"c": {"series": [{"points": [[1, 1]]}]}}}, {"at": "\#(at(10))", "set": {"c": {"series": [{"points": [[0, 0], [10, 5]]}]}}}]"#)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[1].set.c.y.labels[0] ") }, "\(reading.notes)")
        XCTAssertFalse(reading.notes.contains { $0.hasPrefix("timeline[0].set.c.y.labels[0] ") }, "\(reading.notes)")
    }

    /// Advice a step brought is not said again under a later step that brought nothing new.
    func testAStepsAdviceIsNotSaidAgainUnderTheStepsAfter() throws {
        let reading = document(#"{"systemSmall": {"kind": "chart", "id": "c", "series": [{"points": [[6, 9], [12, 16]]}]}}"#, #"""
        [{"at": "\#(at(0))", "set": {"c": {"markers": [{"x": 0, "y": 9}]}}},
         {"at": "\#(at(10))", "set": {"c": {"y": {"labels": [{"at": 10, "text": "10"}]}}}},
         {"at": "\#(at(20))", "set": {"c": {"y": {"labels": [{"at": 12, "text": "12"}]}}}}]
        """#)
        let runs = reading.advice.filter { $0.contains(".x runs ") }
        XCTAssertEqual(runs.count, 1, "\(runs)")
        XCTAssertTrue(runs.first?.hasPrefix("timeline[0].set.c.x runs ") ?? false, "\(runs)")
    }

    /// Steps add up: what an earlier step set stands under a later one that sets other fields.
    func testStepsAddUp() throws {
        let reading = document(#"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#,
                               #"[{"at": "\#(at(0))", "set": {"t": {"colour": "signal"}}}, {"at": "\#(at(10))", "set": {"t": {"text": "later"}}}]"#)
        XCTAssertEqual(reading.notes, [])
        guard case .text(let text)? = reading.document.tree(for: .systemSmall, at: moment(10)) else { return XCTFail("not a text") }
        XCTAssertEqual(text.text, "later")
        XCTAssertEqual(text.colour, .token(.signal))
    }

    /// A field a later step sets again, refused as an earlier step's was, is said under the later
    /// step too; a later step that does not set it is not told of it again.
    func testEachStepIsToldOfItsOwnRefusedFields() throws {
        let reading = document(#"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#,
                               #"[{"at": "\#(at(0))", "set": {"t": {"colour": "nope"}}}, {"at": "\#(at(10))", "set": {"t": {"colour": "nope"}}}, {"at": "\#(at(20))", "set": {"t": {"text": "later"}}}]"#)
        let notes = reading.notes.filter { $0.hasPrefix("timeline") }
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[0].set.t.colour ") }, "\(notes)")
        XCTAssertTrue(notes.contains { $0.hasPrefix("timeline[1].set.t.colour ") }, "\(notes)")
        XCTAssertFalse(notes.contains { $0.hasPrefix("timeline[2]") }, "\(notes)")
    }

    /// A step's words past the lock screen's length, on a default drawn there, are said as the
    /// tree's own words are; and a step's words past the text limit, cut on the mind's read, read
    /// back from the kept copy to the same trees.
    func testAStepsLongWordsAreSaidAndKeptAsRead() throws {
        let long = String(repeating: "a", count: 100), over = String(repeating: "b", count: 500)
        let reading = document(#"{"default": {"kind": "text", "id": "t", "text": "short"}}"#,
                               #"[{"at": "\#(at(0))", "set": {"t": {"text": "\#(long)"}}}, {"at": "\#(at(10))", "set": {"t": {"text": "\#(over)"}}}]"#)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("families.default has a text of \(WidgetDocument.textLimit) characters") }, "\(reading.notes)")
        let kept = WidgetDocument.read(reading.document.text, from: .store)
        for family in [WidgetFamilyName.systemSmall, .accessoryRectangular] {
            for minute in [0, 10] {
                XCTAssertEqual(kept.document.tree(for: family, at: moment(minute)), reading.document.tree(for: family, at: moment(minute)), "\(family) at \(minute)")
            }
        }
    }

    /// `until` is kept to the second, so a step inside the second it loses is dropped on the
    /// mind's read, as every read of the kept copy would drop it.
    func testAStepIsJudgedAgainstUntilToTheSecond() throws {
        let reading = document(#"{"systemSmall": {"kind": "text", "id": "t", "text": "base"}}"#,
                               #"[{"at": "\#(at(0))", "set": {"t": {"text": "kept"}}}, {"at": "2030-06-15T12:10:00.300Z", "set": {"t": {"text": "lost"}}}]"#,
                               until: "2030-06-15T12:10:00.600Z")
        XCTAssertEqual(reading.document.steps.count, 1, "\(reading.notes)")
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("timeline[1]") }, "\(reading.notes)")
        XCTAssertEqual(WidgetDocument.read(reading.document.text, from: .store).document.steps, reading.document.steps)
    }
}
