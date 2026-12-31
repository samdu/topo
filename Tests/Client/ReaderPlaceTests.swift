import SwiftUI
import TopoCore
import UIKit
import XCTest

@testable import Topo

/// Where a reader is after the transcript is laid out at another size: as a divider's drag, a fold, a
/// turn of the device and the keyboard do it, over rows of a line and rows taller than the screen.
@MainActor
final class ReaderPlaceTests: XCTestCase {
    @MainActor @Observable final class Pane {
        var size = CGSize(width: 500, height: 800)
        var inset: CGFloat = 100
        var landed: [Turn] = []
        var writing: Turn?
        var jumps = 0
        var draft: Draft?
        @ObservationIgnored let made = TranscriptView.MadeRows()
    }

    private struct Hosted: View {
        let pane: Pane
        let turns: [Turn]

        var body: some View {
            TranscriptView(turns: turns + pane.landed, writing: pane.writing, draft: pane.draft, jumps: pane.jumps, made: pane.made)
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: pane.inset) }
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 60) }
                .frame(width: pane.size.width, height: pane.size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
        }
    }

    private func reply(_ i: Int, _ text: String) -> Turn {
        Turn(ref: TurnRef(device: DeviceID("phone"), sequence: Int64(i)), parents: [], role: .assistant, text: text,
             at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(i)")
    }

    private var turns: [Turn] {
        (1...200).map { i in
            let words = "Turn \(i). " + String(repeating: "The bins go out on Tuesday, the plants on the stairs want water, and the post is by the door. ", count: 1 + i * 7 % 5)
            let text = i.isMultiple(of: 2) ? Array(repeating: words, count: 1 + i * 5 % 12).joined(separator: "\n\n") : "Question \(i), and a few more words to it"
            return Turn(ref: TurnRef(device: DeviceID("phone"), sequence: Int64(i)), parents: [], role: i.isMultiple(of: 2) ? .assistant : .person,
                        text: text, at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(i)")
        }
    }

    private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    private func scrollView(in window: UIWindow) throws -> UIScrollView {
        func all(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
        return try XCTUnwrap(all(window).max { $0.contentSize.height < $1.contentSize.height })
    }

    /// Opens at the end, scrolls `up` from it as a finger does, changes the pane, and says where the
    /// words that were on the line are from it: nothing for a reader who was at the end and is.
    private func check(up: CGFloat, _ name: String, on pane: Pane = Pane(), endsAtTheEnd: Bool = false, _ change: (Pane) async throws -> Void) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: turns))
        window.isHidden = false
        defer { window.isHidden = true }
        try await pause(600)
        if up > 0 {
            // SwiftUI hears of a finger from the scroll view's delegate.
            let scroll = try scrollView(in: window)
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            for _ in 0..<Int(up / 200) {
                scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 200), animated: false)
                try await pause(30)
            }
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try await pause(300)
        }
        let made = pane.made, was = ReaderPlace.of(made.frames, seen: made.seen)
        try await change(pane)
        try await pause(900)
        let at = "up \(Int(up)), \(name)"
        if endsAtTheEnd { return XCTAssertLessThan(abs(made.seen.below), ReaderPlace.near, "\(at): the end is not on the screen") }
        switch try XCTUnwrap(was, at) {
        case .end:
            XCTAssertEqual(up, 0, "\(at): the scroll up did not leave the end")
            XCTAssertLessThan(abs(made.seen.below), ReaderPlace.near, "\(at): the end is not on the screen")
        case .row(let id, let down):
            XCTAssertGreaterThan(up, 0, "\(at): it did not open at its end")
            let frame = try XCTUnwrap(made.frames[id], "\(at): the turn being read is not made; kept \(made.place), shows \(String(describing: ReaderPlace.of(made.frames, seen: made.seen))), \(made.phase)")
            XCTAssertEqual(frame.minY + down * frame.height, made.seen.size.height * ReaderPlace.line, accuracy: 3, at)
        }
    }

    private let places: [CGFloat] = [0, 800, 1400, 3000, 9000]

    func testADividersDragKeepsTheReadersPlace() async throws {
        for up in places {
            try await check(up: up, "a point wider") { $0.size.width = 501 }
            try await check(up: up, "narrower at once") { $0.size.width = 320 }
            try await check(up: up, "narrower and back, as the halves follow the line") { pane in
                for width in [440.0, 380, 320, 380, 440, 500] { pane.size.width = width; try await self.pause(150) }
            }
            try await check(up: up, "wider with every frame") { pane in
                for width in stride(from: 510.0, through: 680, by: 10) { pane.size.width = width; try await self.pause(30) }
            }
        }
    }

    func testATurnOfTheDeviceKeepsTheReadersPlace() async throws {
        for up in places {
            try await check(up: up, "turned") { pane in
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
            }
            try await check(up: up, "turned and back") { pane in
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
                try await self.pause(900)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 500, height: 800) }
            }
        }
    }

    /// Room taken under the turns brings the end up with it, and leaves one further up where they are.
    func testRoomTakenUnderTheTurnsKeepsTheReadersPlace() async throws {
        try await check(up: 0, "the keyboard") { $0.inset = 400 }
        try await check(up: 0, "a shorter pane") { pane in
            for height in stride(from: 790.0, through: 500, by: -10) { pane.size.height = height; try await self.pause(30) }
        }
        for up in places.dropFirst() {
            try await check(up: up, "the keyboard and away") { pane in
                pane.inset = 400
                try await self.pause(500)
                pane.inset = 100
            }
        }
    }

    /// The line is another place once the pane is another height, so the place is taken again.
    func testANudgeOfTheDividerAfterTheKeyboardMovesNothing() async throws {
        for up in places.dropFirst() {
            let pane = Pane()
            var before: CGRect?, id: AnyHashable?
            try await check(up: up, "the keyboard, then a point wider", on: pane) { pane in
                pane.inset = 400
                try await self.pause(700)
                guard case .row(let row, _) = pane.made.place else { return XCTFail("up \(Int(up)): no turn is being read") }
                (id, before) = (row, pane.made.frames[row])
                pane.size.width = 501
                try await self.pause(900)
                XCTAssertEqual(try XCTUnwrap(pane.made.frames[row]).minY, try XCTUnwrap(before).minY, accuracy: 3, "up \(Int(up))")
                pane.inset = 100
            }
            XCTAssertNotNil(id)
        }
    }

    /// A turn that lands is followed by a reader at the end, and by one in the middle of a layout.
    func testATurnThatLandsIsTheEnd() async throws {
        try await check(up: 0, "a turn landed") { $0.landed = [self.reply(201, String(repeating: "A new reply. ", count: 80))] }
        try await check(up: 0, "a turn landed as the pane narrows") { pane in
            pane.size.width = 400
            try await self.pause(100)
            pane.landed = [self.reply(201, String(repeating: "A new reply. ", count: 80))]
        }
    }

    /// Back at the end by the way back, the row they were reading has no hold on the next layout.
    func testTheWayBackThenALayoutIsStillTheEnd() async throws {
        for up in places.dropFirst() {
            let pane = Pane()
            try await check(up: up, "then the way back", on: pane, endsAtTheEnd: true) { pane in
                pane.jumps += 1
                try await self.pause(1200)
                pane.inset = 400
                try await self.pause(700)
                pane.size.width = 420
                try await self.pause(700)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 600) }
            }
        }
    }

    /// The keyboard has the words from the row and gives them back: a reader further up is left there,
    /// and one at the end is kept at it. A turn sent takes either to it.
    func testTheKeyboardLeavesAReaderFurtherUpAndASentTurnDoesNot() async throws {
        func draft(_ text: String, typing: Bool, sending: Bool = false) -> Draft {
            Draft(text: .constant(text), typing: .constant(typing), sending: sending, row: typing)
        }
        for up in places {
            try await check(up: up, "typed and left") { pane in
                pane.draft = draft("", typing: false)
                try await self.pause(300)
                (pane.inset, pane.draft) = (400, draft("", typing: true))
                try await self.pause(500)
                pane.draft = draft("bins", typing: true)
                try await self.pause(300)
                (pane.inset, pane.draft) = (100, draft("bins", typing: false))
                try await self.pause(500)
            }
        }
        try await check(up: 3000, "sent", endsAtTheEnd: true) { pane in
            pane.draft = draft("bins", typing: true)
            try await self.pause(300)
            pane.draft = draft("bins", typing: false, sending: true)
        }
    }

    /// The keyboard as it rises: its room taken in an animation, with the draft's own scroll to the
    /// end in the same pass. The end stays over it, and the device turned then still has the chat.
    func testTheEndIsOverARisingKeyboardAndAfterATurnWithItUp() async throws {
        func draft(typing: Bool) -> Draft { Draft(text: .constant(""), typing: .constant(typing), row: typing) }
        for turned in [false, true] {
            let pane = Pane()
            pane.draft = draft(typing: false)
            try await check(up: 0, turned ? "turned with the keyboard up" : "the keyboard rising", on: pane) { pane in
                pane.draft = draft(typing: true)
                withAnimation(.easeInOut(duration: 0.25)) { pane.inset = 400 }
                guard turned else { return }
                try await self.pause(1500)
                withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 600) }
            }
        }
    }

    /// A reply growing at the end moves nobody who is reading further up.
    func testAReplyBeingWrittenMovesNobodyFurtherUp() async throws {
        for up in places.dropFirst() {
            let pane = Pane()
            pane.writing = reply(201, "A new")
            try await check(up: up, "a reply growing", on: pane) { pane in
                for count in stride(from: 10, through: 200, by: 10) {
                    pane.writing = self.reply(201, String(repeating: "A new reply. ", count: count))
                    try await self.pause(30)
                }
            }
        }
    }

    /// Scratch: what a reply growing at the end does, with the fix and without.
    func scratchGrowthAtTheEnd() async throws {
        let pane = Pane()
        pane.writing = reply(201, "A new")
        try await check(up: 0, "growing", on: pane) { pane in
            for count in stride(from: 10, through: 200, by: 10) {
                pane.writing = self.reply(201, String(repeating: "A new reply. ", count: count))
                try await self.pause(30)
                print("[grow] off \(PlaceLog.off) \(count) below \(Int(pane.made.seen.below)) \(pane.made.place)")
            }
        }
    }

    /// Scratch: turned and back with the fix off, as it is, and with nobody put back while the width
    /// changes. What is drawn is judged by the made rows and by the pixels, never by the content's size.
    func testScratchTurnedAndBack() async throws {
        struct Count { var runs = 0, bad = 0, blank = 0, phantom = 0, wrong = 0, worst = 0, slow = 0, traced = 0, woken = 0, stillBlank = 0 }
        var counts: [String: Count] = [:]
        defer { (PlaceLog.off, PlaceLog.held, PlaceLog.wakes) = (false, false, false) }
        let last = AnyHashable(TurnRef(device: DeviceID("phone"), sequence: 200))
        for round in 1...200 {
            for up in round <= 80 ? [0.0, 800] : [0.0] {
                for arm in round <= 80 ? ["heldwake", "nowwake"] : ["nowwake"] {
                    (PlaceLog.off, PlaceLog.held, PlaceLog.wakes) = (false, arm.hasPrefix("held"), arm.hasSuffix("wake"))
                    let key = "\(arm)/\(Int(up))"
                    var count = counts[key] ?? Count()
                    let pane = Pane(), made = pane.made
                    Trace.lines = []; Trace.start = Date()
                    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                    let window = UIWindow(windowScene: scene)
                    window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
                    window.rootViewController = UIHostingController(rootView: Hosted(pane: pane, turns: turns))
                    window.isHidden = false
                    defer { window.isHidden = true; window.rootViewController = nil }
                    try await pause(600)
                    let scroll = try scrollView(in: window)
                    if up > 0 {
                        scroll.delegate?.scrollViewWillBeginDragging?(scroll)
                        for _ in 0..<4 { scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 200), animated: false); try await pause(30) }
                        scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
                        try await pause(300)
                    }
                    let was = made.place
                    func isMade(_ id: AnyHashable) -> Bool { (id.base as? TurnRef).map { made.turns.contains($0) } ?? false }
                    func off() -> CGFloat? {
                        switch was {
                        case .end: isMade(last) ? made.frames[last].map { $0.maxY - made.seen.size.height } : nil
                        case .row(let id, let down): isMade(id) ? made.frames[id].map { $0.minY + down * $0.height - made.seen.size.height * ReaderPlace.line } : nil
                        }
                    }
                    func right() -> Bool { off().map { abs($0) < ReaderPlace.near } ?? false }
                    func picture() -> UIImage {
                        UIGraphicsImageRenderer(size: CGSize(width: 500, height: 800)).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: false) }
                    }
                    /// Whether no dark pixel is drawn in the pane.
                    func isBlank() -> Bool {
                        var pixels = [UInt8](repeating: 255, count: 250 * 400)
                        pixels.withUnsafeMutableBytes { bytes in
                            let context = CGContext(data: bytes.baseAddress, width: 250, height: 400, bitsPerComponent: 8, bytesPerRow: 250,
                                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                            context?.draw(picture().cgImage!, in: CGRect(x: 0, y: 0, width: 250, height: 400))
                        }
                        let light = pixels.reduce(0) { $0 + Int($1) } / pixels.count
                        return !pixels.contains { abs(Int($0) - light) > 60 }
                    }
                    func state() -> String { "off \(off().map { "\(Int($0))" } ?? "not made") blank \(isBlank()) place \(made.place) below \(Int(made.seen.below)) frames \(made.frames.count) turns \(made.turns.count) settle \(made.settle != nil) phase \(made.phase) offset \(Int(scroll.contentOffset.y)) of \(Int(scroll.contentSize.height))" }
                    if round == 1 { print("[bad] \(key) at rest: \(state())") }
                    var wrong = 0
                    func watch(_ ms: Int) async throws {
                        let start = Date(); var at = start
                        while Date().timeIntervalSince(start) * 1000 < Double(ms) {
                            try await pause(15)
                            let now = Date()
                            if !right() { wrong += Int(now.timeIntervalSince(at) * 1000) }
                            at = now
                        }
                    }
                    Trace.add("== turn"); withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 800, height: 500) }
                    try await watch(1100)
                    Trace.add("== back"); withAnimation(.easeInOut(duration: 0.4)) { pane.size = CGSize(width: 500, height: 800) }
                    try await watch(1600)
                    let blank = isBlank()
                    count.woken += made.woken
                    count.runs += 1; count.wrong += wrong; count.worst = max(count.worst, wrong)
                    if wrong > 200 { count.slow += 1 }
                    if blank { count.blank += 1 }
                    if right(), abs(made.seen.below) > ReaderPlace.near, up == 0 { count.phantom += 1 }
                    if made.woken > 0 {
                        print("[woken] \(key) round \(round) times \(made.woken) right \(right()) blank \(blank): \(state())")
                        if count.traced < 3 { count.traced += 1; for line in Trace.lines.suffix(80) { print("[trace \(key) \(round)] \(line)") } }
                    }
                    if blank || !right() {
                        count.bad += 1
                        if arm != "off" || blank {
                            print("[bad] \(key) round \(round) wrong \(wrong) ms: \(state())")
                            if let folder = ProcessInfo.processInfo.environment["PLACE_SHOTS"] {
                                try picture().pngData()?.write(to: URL(fileURLWithPath: "\(folder)/bad-\(arm)-\(Int(up))-\(round).png"))
                            }
                            let trace = Trace.lines
                            try await pause(1000); print("[bad]   1 s later: \(state())")
                            // The picture can miss what is drawn; the rows made say it.
                            if made.turns.isEmpty { count.stillBlank += 1 }
                            for step in 0..<4 where made.turns.isEmpty {
                                let way = (round + step) % 4
                                made.tryout?(way)
                                try await pause(700)
                                print("[wake] way \(way) \(made.turns.isEmpty ? "no" : "yes") right \(right()) \(key) \(round)")
                            }
                            if count.traced < 3 { count.traced += 1; for line in trace { print("[trace \(key) \(round)] \(line)") } }
                        }
                    }
                    counts[key] = count
                }
            }
            if round.isMultiple(of: 10) { for (key, count) in counts.sorted(by: { $0.key < $1.key }) { print("[count] \(round) \(key) \(count)") } }
        }
    }
}
