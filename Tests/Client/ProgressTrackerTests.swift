import XCTest

@testable import Topo

/// Review Focus 1: the pane's tracker JSON read field by field, a bad field costing itself and
/// nothing else, and nothing reaching a view unchecked.
final class ProgressTrackerTests: XCTestCase {
    private func read(_ json: String) -> ProgressTracker.Reading {
        ProgressTracker.read(Data(json.utf8))
    }

    func testWhatIsCutOrDroppedSaysSo() throws {
        let long = String(repeating: "s", count: 70)
        let reading = read(#"{"title": "Two\nlines", "steps": [{"label": "A\nB", "state": "done"}], "owner": {"session": "\#(long)", "address": 3}}"#)
        let tracker = try XCTUnwrap(reading.tracker)
        XCTAssertEqual(tracker.title, "Two")
        XCTAssertEqual(tracker.steps[0].label, "A")
        XCTAssertEqual(tracker.owner.session.count, ProgressTracker.sessionLimit)
        XCTAssertEqual(tracker.owner.address, "")
        for prefix in ["tracker.title is more than one line", "tracker.steps[0].label is more than one line",
                       "tracker.owner.session is 70 characters", "tracker.owner.address is not text"] {
            XCTAssertTrue(reading.notes.contains { $0.hasPrefix(prefix) }, "no note \(prefix): \(reading.notes)")
        }
    }

    func testReadsTheWikiExampleWhole() throws {
        let reading = read(TrackerFixtures.wiki)
        XCTAssertEqual(reading.notes, [])
        let tracker = try XCTUnwrap(reading.tracker)
        XCTAssertEqual(tracker.id, "b36e250e")
        XCTAssertEqual(tracker.title, "macOS update on buddybox")
        XCTAssertEqual(tracker.steps.map(\.state), [.done, .running, .waiting])
        XCTAssertEqual(tracker.steps[0].note, "26.1 → 26.2 available")
        XCTAssertEqual(tracker.steps[0].at, Date(timeIntervalSince1970: 1_793_580_000))
        XCTAssertNil(tracker.steps[2].at)
        XCTAssertEqual(tracker.current, 1)
        XCTAssertEqual(tracker.state, .running)
        XCTAssertEqual(tracker.eta, Date(timeIntervalSince1970: 1_793_590_200))
        XCTAssertNil(tracker.ended)
        XCTAssertEqual(tracker.owner.session, "mac-update")
        XCTAssertEqual(tracker.fraction, 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(tracker.focus.label, "Download")
        XCTAssertTrue(tracker.isRunning)
        // A stepped tracker gives none of the live fields, and their absence costs nothing.
        XCTAssertEqual(tracker.phase, "")
        XCTAssertNil(tracker.phaseFraction)
        XCTAssertNil(tracker.phaseEta)
        XCTAssertNil(tracker.staleAfter)
    }

    func testReadsAReporterGoneStaleAsEnded() throws {
        let reading = read(TrackerFixtures.stale)
        XCTAssertEqual(reading.notes, [])
        let tracker = try XCTUnwrap(reading.tracker)
        XCTAssertEqual(tracker.state, .stale)
        XCTAssertFalse(tracker.isRunning, "a tracker gone quiet is not one still going")
        XCTAssertEqual(tracker.ended, Date(timeIntervalSince1970: 1_797_375_316.9092095))
        XCTAssertEqual(tracker.phase, "[4/5] app build · starting")
        XCTAssertNil(tracker.phaseFraction, "the pane's null: a phase that cannot be counted")
        XCTAssertNil(tracker.phaseEta)
        XCTAssertEqual(tracker.staleAfter, 300)
        XCTAssertEqual(tracker.focus.label, "app build")
    }

    func testReadsAReportersLiveFields() throws {
        let reading = read(TrackerFixtures.live)
        XCTAssertEqual(reading.notes, [])
        let tracker = try XCTUnwrap(reading.tracker)
        XCTAssertEqual(tracker.state, .running)
        XCTAssertEqual(tracker.phase, "[5/5] IPA pack · packing")
        XCTAssertEqual(try XCTUnwrap(tracker.phaseFraction), 0.4077, accuracy: 1e-9)
        XCTAssertEqual(tracker.phaseEta, Date(timeIntervalSince1970: 1_797_375_420))
        XCTAssertEqual(tracker.staleAfter, 300)
        XCTAssertEqual(tracker.fraction, 4.0 / 5.0, accuracy: 1e-9, "the steps' share stands apart from the phase's")
    }

    func testEachBadLiveFieldCostsItself() throws {
        let long = String(repeating: "p", count: 90)
        for (fields, field) in [(#""phase": 3"#, "phase"), (#""phase": "\#(long)""#, "phase"), (#""phase": "a\nb""#, "phase"),
                                (#""fraction": 1.5"#, "fraction"), (#""fraction": -0.1"#, "fraction"), (#""fraction": true"#, "fraction"),
                                (#""fraction": "half""#, "fraction"), (#""phase_eta": "soon""#, "phase_eta"), (#""phase_eta": 5"#, "phase_eta"),
                                (#""stale_after": 5"#, "stale_after"), (#""stale_after": 100000"#, "stale_after"), (#""stale_after": false"#, "stale_after")] {
            let reading = read(#"{"title": "t", "steps": [{"label": "a", "state": "running"}], "state": "running", \#(fields)}"#)
            let tracker = try XCTUnwrap(reading.tracker, fields)
            XCTAssertEqual(tracker.state, .running, fields)
            XCTAssertEqual(tracker.steps.count, 1, fields)
            XCTAssertTrue(reading.notes.contains { $0.hasPrefix("tracker.\(field) ") }, "no note for \(fields): \(reading.notes)")
            XCTAssertLessThanOrEqual(tracker.phase.count, ProgressTracker.phaseLimit, fields)
            XCTAssertFalse(tracker.phase.contains("\n"), fields)
            XCTAssertNil(tracker.phaseFraction, fields)
            XCTAssertNil(tracker.phaseEta, fields)
            XCTAssertNil(tracker.staleAfter, fields)
        }
        XCTAssertEqual(read(#"{"title": "t", "steps": ["a"], "phase": "a\nb"}"#).tracker?.phase, "a")
        XCTAssertEqual(read(#"{"title": "t", "steps": ["a"], "phase": "\#(long)"}"#).tracker?.phase.count, ProgressTracker.phaseLimit)
    }

    func testRoundTripsThroughCodable() throws {
        for json in [TrackerFixtures.wiki, TrackerFixtures.stale, TrackerFixtures.live] {
            let tracker = try XCTUnwrap(read(json).tracker)
            let data = try ProgressTracker.encoder.encode(tracker)
            XCTAssertEqual(try ProgressTracker.decoder.decode(ProgressTracker.self, from: data), tracker)
            // The encoded form reads back through the judge too, whole and with nothing to note:
            // it carries the pane's own names for the live fields.
            let again = ProgressTracker.read(data)
            XCTAssertEqual(again.notes, [])
            XCTAssertEqual(again.tracker, tracker)
        }
    }

    func testNoStepsIsUnreadable() {
        for json in [#"{"title": "x"}"#, #"{"title": "x", "steps": []}"#, #"{"title": "x", "steps": "no"}"#, "[]", "nope"] {
            let reading = read(json)
            XCTAssertNil(reading.tracker, json)
            XCTAssertFalse(reading.notes.isEmpty, json)
        }
        XCTAssertNil(read(#"{"kind": "decision", "steps": ["a"]}"#).tracker)
    }

    func testEachBadFieldCostsItself() throws {
        let json = """
        {"id": 7, "title": "\(String(repeating: "t", count: 80))\\nsecond line",
         "steps": ["Plain string", {"label": "\(String(repeating: "L", count: 50))", "state": "exploded", "note": "\(String(repeating: "n", count: 90))", "at": "yesterday"},
                   {"state": "done"}, 5, {"label": "Last", "state": "waiting", "note": "one\\ntwo"}],
         "current": 99, "state": "paused", "eta": true, "started": 1e30, "updated": null, "owner": "me"}
        """
        let reading = read(json)
        let tracker = try XCTUnwrap(reading.tracker, reading.notes.joined(separator: "; "))
        XCTAssertEqual(tracker.id, "")
        XCTAssertEqual(tracker.title.count, 70)
        XCTAssertEqual(tracker.steps.count, 3, "the step with no label and the number were dropped, the rest kept")
        XCTAssertEqual(tracker.steps[0].label, "Plain string")
        XCTAssertEqual(tracker.steps[1].label.count, 40)
        XCTAssertEqual(tracker.steps[1].state, .waiting)
        XCTAssertEqual(tracker.steps[1].note.count, 80)
        XCTAssertNil(tracker.steps[1].at)
        XCTAssertEqual(tracker.steps[2].note, "one")
        XCTAssertEqual(tracker.state, .running, "derived from the steps")
        XCTAssertEqual(tracker.current, 0, "derived: the first waiting step")
        XCTAssertNil(tracker.eta)
        XCTAssertEqual(tracker.owner, ProgressTracker.Owner())
        for field in ["id", "title", "steps[1].label", "steps[1].state", "steps[1].note", "steps[1].at", "steps[2].label", "steps[3]",
                      "steps[4].note", "current", "state", "eta", "started", "owner"] {
            XCTAssertTrue(reading.notes.contains { $0.hasPrefix("tracker.\(field) ") }, "no note for \(field): \(reading.notes)")
        }
    }

    func testCurrentOutsideStepsIsDerived() throws {
        let failed = try XCTUnwrap(read(TrackerFixtures.tracker(steps: [("a", "done"), ("b", "failed"), ("c", "waiting")], current: 7)).tracker)
        XCTAssertEqual(failed.current, 1, "the last running or failed step")
        XCTAssertEqual(failed.state, .running, "as given; the pane derives it")
        let allDone = try XCTUnwrap(read(TrackerFixtures.tracker(steps: [("a", "done"), ("b", "skipped")], current: -1, state: "done")).tracker)
        XCTAssertEqual(allDone.current, 1, "the last step when none runs or waits")
        XCTAssertEqual(allDone.fraction, 1)
        let missing = try XCTUnwrap(read(#"{"steps": [{"label": "a", "state": "done"}, {"label": "b"}]}"#).tracker)
        XCTAssertEqual(missing.current, 1)
        XCTAssertEqual(missing.state, .running)
        XCTAssertEqual(missing.title, "")
    }

    /// `current` names a step as the document wrote it, so a dropped step before
    /// it does not move the focus onto the step after.
    func testCurrentNamesTheStepAsWrittenWhenAnEarlierOneIsDropped() throws {
        let tracker = try XCTUnwrap(read(#"{"title": "Job", "steps": [0, {"label": "Download", "state": "running", "note": "Fetching"}, {"label": "Install"}], "current": 1}"#).tracker)
        XCTAssertEqual(tracker.steps.map(\.label), ["Download", "Install"])
        XCTAssertEqual(tracker.current, 0)
        XCTAssertEqual(tracker.focus.note, "Fetching")
        let dropped = read(#"{"title": "Job", "steps": [0, {"label": "Download", "state": "running"}], "current": 0}"#)
        XCTAssertEqual(dropped.tracker?.current, 0, "the dropped step's index is derived from the steps")
        XCTAssertTrue(dropped.notes.contains { $0.hasPrefix("tracker.current") }, "\(dropped.notes)")
    }

    func testStateDerivedWhenMissing() throws {
        XCTAssertEqual(try XCTUnwrap(read(#"{"steps": [{"label": "a", "state": "failed"}]}"#).tracker).state, .failed)
        XCTAssertEqual(try XCTUnwrap(read(#"{"steps": [{"label": "a", "state": "done"}, {"label": "b", "state": "skipped"}]}"#).tracker).state, .done)
        XCTAssertEqual(try XCTUnwrap(read(#"{"steps": [{"label": "a", "state": "done"}, {"label": "b"}]}"#).tracker).state, .running)
    }

    func testTwentyOneStepsKeepsTwenty() throws {
        let steps = (1...21).map { ("step \($0)", "waiting") }
        let reading = read(TrackerFixtures.tracker(steps: steps))
        XCTAssertEqual(try XCTUnwrap(reading.tracker).steps.count, 20)
        XCTAssertTrue(reading.notes.contains { $0.hasPrefix("tracker.steps[20] ") })
    }

    func testTimesOutsideTheEpochRangeAreRefused() throws {
        let reading = read(#"{"steps": [{"label": "a", "at": 1793580000000}], "eta": -5, "started": 1793580000, "updated": 1793580001}"#)
        let tracker = try XCTUnwrap(reading.tracker)
        XCTAssertNil(tracker.steps[0].at, "milliseconds are not a time")
        XCTAssertNil(tracker.eta)
        XCTAssertEqual(tracker.updated, Date(timeIntervalSince1970: 1_793_580_001))
    }
}
