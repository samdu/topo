import SwiftUI
import TopoCore
import UIKit
import XCTest

@testable import Topo

@MainActor
final class PlaceProbeTests: XCTestCase {
    @MainActor @Observable final class Live {
        var size = CGSize(width: 500, height: 800)
        var inset: CGFloat = 100
        @ObservationIgnored var geometry: [CGFloat] = []
        @ObservationIgnored var below: CGFloat = .infinity
        @ObservationIgnored weak var window: UIWindow?
        func scrollView() -> UIScrollView? {
            func all(_ view: UIView) -> [UIScrollView] { ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all) }
            return window.flatMap { all($0).max { $0.contentSize.height < $1.contentSize.height } }
        }
    }

    struct Hosted: View {
        let live: Live
        let turns: [Turn]
        var body: some View {
            TranscriptView(turns: turns)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height - $0.visibleRect.maxY } action: { live.below = $1 }
                .onScrollPhaseChange { PlaceProbe.log.append("\($1)") }
                .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentSize.height, $0.contentOffset.y, $0.containerSize.height, $0.contentInsets.top, $0.contentInsets.bottom] }
                    action: { live.geometry = $1 }
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: live.inset) }
                .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: 60) }
                .frame(width: live.size.width, height: live.size.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .ignoresSafeArea()
        }
    }

    /// Replies of one to twelve paragraphs, some taller than the screen.
    private var turns: [Turn] {
        (1...200).map { i in
            let words = "Turn \(i). " + String(repeating: "The bins go out on Tuesday, the plants on the stairs want water, and the post is by the door. ", count: 1 + i * 7 % 5)
            let text = i.isMultiple(of: 2) ? Array(repeating: words, count: 1 + i * 5 % 12).joined(separator: "\n\n") : "Question \(i), and a few more words to it"
            return Turn(ref: TurnRef(device: DeviceID("phone"), sequence: Int64(i)), parents: [], role: i.isMultiple(of: 2) ? .assistant : .person,
                        text: text, at: Date(timeIntervalSince1970: 1_700_000_000), nonce: "n\(i)")
        }
    }

    private func pause(_ ms: Int) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    /// The turn over a line a third down the screen: what is being read.
    private func reading(_ live: Live) -> (Int64, CGRect)? {
        let line = live.size.height / 3
        return PlaceProbe.frames.filter { $0.value.minY <= line && $0.value.maxY > line }.min { $0.value.minY > $1.value.minY }.map { ($0.key.sequence, $0.value) }
    }

    private func run(_ variant: Int, up: CGFloat?, _ name: String, _ change: (Live) async throws -> Void) async throws {
        PlaceProbe.variant = variant; PlaceProbe.frames = [:]; PlaceProbe.log = []
        let live = Live()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        window.rootViewController = UIHostingController(rootView: Hosted(live: live, turns: turns))
        window.isHidden = false; live.window = window
        defer { window.isHidden = true }
        try await pause(600)
        let scroll = try XCTUnwrap(live.scrollView())
        if let up {
            // As a finger scrolls: SwiftUI hears it from the scroll view's delegate.
            scroll.delegate?.scrollViewWillBeginDragging?(scroll)
            for _ in 0..<Int(up / 200) { scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 200), animated: false); try await pause(30) }
            scroll.delegate?.scrollViewDidEndDragging?(scroll, willDecelerate: false)
            try await pause(300)
        }
        let before = reading(live), belowBefore = live.below
        let said = PlaceProbe.log.suffix(4).joined(separator: ","); PlaceProbe.log = []
        try await change(live)
        try await pause(700)
        let after = reading(live)
        let kept = before.flatMap { b in PlaceProbe.frames.first { $0.key.sequence == b.0 }?.value }
        func f(_ r: CGRect?) -> String { r.map { "y \(Int($0.minY)) h \(Int($0.height))" } ?? "not made" }
        print("[place] v\(variant) \(up == nil ? "end" : "up \(Int(up!))") \(name): turn \(before?.0 ?? -1) \(f(before?.1)) below \(Int(belowBefore)) -> that turn \(f(kept)); reading \(after?.0 ?? -1) \(f(after?.1)) below \(Int(live.below)) [\(said) | \(PlaceProbe.log.suffix(4).joined(separator: ",")) | \(live.geometry.map { Int($0) })]")
    }

    private func steps(_ live: Live, _ widths: [CGFloat], _ ms: Int, traced: String? = nil) async throws {
        for w in widths {
            live.size.width = w; try await pause(ms)
            if let traced { print("[trace] \(traced) w \(Int(w)) content,offset,container,top,bottom \(live.geometry.map { Int($0) }) reading \(reading(live)?.0 ?? -1)") }
        }
    }

    func testWhereTheReaderGoes() async throws {
        for variant in [0, 2, 3, 5, 6, 7] {
            for up: CGFloat? in [nil, 800, 3000, 9000] {
                try await run(variant, up: up, "one point wider") { $0.size.width = 501 }
                try await run(variant, up: up, "500 to 320, one step") { $0.size.width = 320 }
                try await run(variant, up: up, "500 to 320, 10 pt each 30 ms") { try await self.steps($0, Array(stride(from: 490, through: 320, by: -10)), 30, traced: variant == 0 || variant == 6 ? "v\(variant) \(up ?? 0)" : nil) }
                try await run(variant, up: up, "500 to 320, 60 pt each 200 ms") { try await self.steps($0, [440, 380, 320], 200) }
                try await run(variant, up: up, "500 to 680, 10 pt each 30 ms") { try await self.steps($0, Array(stride(from: 510, through: 680, by: 10)), 30) }
                try await run(variant, up: up, "500 to 320 and back, 60 pt each 200 ms") { try await self.steps($0, [440, 380, 320, 380, 440, 500], 200) }
                try await run(variant, up: up, "turned") { $0.size = CGSize(width: 800, height: 500) }
                for i in 1...3 { try await run(variant, up: up, "turned, animated \(i)") { live in withAnimation(.easeInOut(duration: 0.4)) { live.size = CGSize(width: 800, height: 500) } } }
                try await run(variant, up: up, "turned and back, animated") { live in
                    withAnimation(.easeInOut(duration: 0.4)) { live.size = CGSize(width: 800, height: 500) }
                    try await self.pause(900)
                    withAnimation(.easeInOut(duration: 0.4)) { live.size = CGSize(width: 500, height: 800) }
                }
                try await run(variant, up: up, "height 800 to 500, 10 pt each 30 ms") { live in
                    for h in stride(from: 790, through: 500, by: -10) { live.size.height = CGFloat(h); try await self.pause(30) }
                }
            }
        }
    }
}
