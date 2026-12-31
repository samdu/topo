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
                .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: live.inset) }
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
        PlaceProbe.variant = variant; PlaceProbe.frames = [:]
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
            for _ in 0..<Int(up / 200) { scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentOffset.y - 200), animated: false); try await pause(30) }
            try await pause(300)
        }
        let before = reading(live), belowBefore = live.below
        try await change(live)
        try await pause(700)
        let after = reading(live)
        let kept = before.flatMap { b in PlaceProbe.frames.first { $0.key.sequence == b.0 }?.value }
        func f(_ r: CGRect?) -> String { r.map { "y \(Int($0.minY)) h \(Int($0.height))" } ?? "not made" }
        print("[place] v\(variant) \(up == nil ? "end" : "up \(Int(up!))") \(name): turn \(before?.0 ?? -1) \(f(before?.1)) below \(Int(belowBefore)) -> that turn \(f(kept)); reading \(after?.0 ?? -1) \(f(after?.1)) below \(Int(live.below))")
    }

    func testWhereTheReaderGoes() async throws {
        for variant in 0...4 {
            for up: CGFloat? in [nil, 3000, 9000] {
                try await run(variant, up: up, "nothing") { _ in }
                try await run(variant, up: up, "divider 500 to 320") { live in
                    for w in stride(from: 490, through: 320, by: -10) { live.size.width = CGFloat(w); try await self.pause(30) }
                }
                try await run(variant, up: up, "divider 500 to 320 and back") { live in
                    for w in Array(stride(from: 490, through: 320, by: -10)) + Array(stride(from: 330, through: 500, by: 10)) { live.size.width = CGFloat(w); try await self.pause(30) }
                }
                try await run(variant, up: up, "one step 500 to 900") { $0.size.width = 900 }
                try await run(variant, up: up, "turned") { $0.size = CGSize(width: 800, height: 500) }
                try await run(variant, up: up, "turned, animated") { live in withAnimation(.easeInOut(duration: 0.4)) { live.size = CGSize(width: 800, height: 500) } }
                try await run(variant, up: up, "height 800 to 500") { live in
                    for h in stride(from: 790, through: 500, by: -10) { live.size.height = CGFloat(h); try await self.pause(30) }
                }
                try await run(variant, up: up, "keyboard") { live in withAnimation(.easeOut(duration: 0.25)) { live.inset = 400 } }
                try await run(variant, up: up, "keyboard up and down") { live in
                    withAnimation(.easeOut(duration: 0.25)) { live.inset = 400 }
                    try await self.pause(600)
                    withAnimation(.easeOut(duration: 0.25)) { live.inset = 100 }
                }
            }
        }
    }
}
