import TopoCore
import WebKit
import XCTest

@testable import Topo

/// A Thing's whole page as pictures (`docs/things.md`).
@MainActor
final class ThingCameraTests: XCTestCase {
    private func thing(_ page: String, slug: String = "camera") throws -> Thing {
        try XCTUnwrap(Thing.read([VaultPath("things/\(slug)/index.html")!: "<!doctype html><meta name=viewport content='width=device-width'><style>body{margin:0}</style>" + page]).first)
    }

    private func draw(_ page: String, width: Int = 320, dark: Bool = false) async throws -> ThingCamera.Seen {
        try await ThingCamera.draw(try thing(page), width: width, dark: dark, other: { _, _ in nil }, patience: .seconds(20))
    }

    /// The red, green and blue at a point of a piece, in the page's points.
    private func colour(_ seen: ThingCamera.Seen, _ piece: Int, x: Int, y: Int) throws -> [Int] {
        let image = try XCTUnwrap(UIImage(data: seen.pieces[piece].png)?.cgImage)
        let spot = try XCTUnwrap(image.cropping(to: CGRect(x: x * 2, y: (y - seen.pieces[piece].from) * 2, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(spot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return bytes[0..<3].map { Int($0) > 200 ? 1 : Int($0) < 60 ? 0 : -1 }
    }

    func testALongPageIsPicturedToItsEndInPieces() async throws {
        let seen = try await draw("<div style='height:1500px;background:#f00'></div><div style='height:1000px;background:#0f0'></div><div style='height:100px;background:#00f'></div>")
        XCTAssertEqual(seen.height, 2600)
        XCTAssertEqual(seen.pieces.map(\.from), [0, 940, 1880])
        XCTAssertEqual(seen.pieces.map(\.to), [980, 1920, 2600])
        let sizes = seen.pieces.compactMap { UIImage(data: $0.png)?.cgImage }.map { [$0.width, $0.height] }
        XCTAssertEqual(sizes, [[640, 1960], [640, 1960], [640, 1440]])
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 10), [1, 0, 0])
        XCTAssertEqual(try colour(seen, 1, x: 100, y: 1490), [1, 0, 0])
        XCTAssertEqual(try colour(seen, 1, x: 100, y: 1510), [0, 1, 0])
        XCTAssertEqual(try colour(seen, 2, x: 100, y: 2490), [0, 1, 0])
        XCTAssertEqual(try colour(seen, 2, x: 100, y: 2590), [0, 0, 1])
        XCTAssertEqual(seen.notes, [])
    }

    func testAListThatScrollsInsideAPageIsOpenedOut() async throws {
        let seen = try await draw("<div style='height:100vh;display:flex;flex-direction:column'><div style='height:50px;background:#f00'></div><div style='flex:1;overflow:auto'><div style='height:2000px;background:#0f0'></div><div style='height:60px;background:#00f'></div></div></div>")
        XCTAssertEqual(seen.height, 2110)
        XCTAssertEqual(try colour(seen, seen.pieces.count - 1, x: 100, y: 2100), [0, 0, 1])
    }

    /// Nothing is kept clear for the clock or blurred under it: the page's first row is the picture's.
    func testAPageBeginsAtTheTopOfItsPicture() async throws {
        let seen = try await draw("<div style='height:2px;background:#f00'></div><div id=o style='height:300px;background:#0f0'></div><script>addEventListener('load', () => { const probe = document.createElement('div'); probe.style.paddingTop = 'env(safe-area-inset-top)'; document.body.append(probe); if (innerHeight !== 800 || probe.offsetHeight) o.style.background = '#00f' })</script>")
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 0), [1, 0, 0])
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 3), [0, 1, 0])
    }

    func testWhatDoesNotFitIsSaid() async throws {
        let seen = try await draw("<div id=big style='width:400px'>wide words</div><div style='width:60px;overflow:hidden;white-space:nowrap'>words that are cut short here</div><div style='overflow-x:auto'><div style='width:900px'>a table</div></div>")
        XCTAssertEqual(seen.notes.count, 2, "\(seen.notes)")
        XCTAssertTrue(seen.notes.contains { $0.contains("div#big") && $0.contains("by 80") }, "\(seen.notes)")
        XCTAssertTrue(seen.notes.contains { $0.contains("cut short") && $0.contains("words that are") }, "\(seen.notes)")
    }

    func testTheAppearanceAndWidthAreThoseAskedFor() async throws {
        let page = "<style>:root{color-scheme:light dark}body{height:300px;background:#fff}@media(prefers-color-scheme:dark){body{background:#000}}</style><div id=w style='height:100px'></div><script>if(innerWidth===700)w.style.background='#f00'</script>"
        let light = try await draw(page, width: 700), dark = try await draw(page, dark: true)
        XCTAssertEqual(try colour(light, 0, x: 10, y: 10), [1, 0, 0])
        XCTAssertEqual(try colour(light, 0, x: 10, y: 200), [1, 1, 1])
        XCTAssertEqual(try colour(dark, 0, x: 10, y: 200), [0, 0, 0])
    }

    /// The page the person has, with what it holds, and left as it was.
    func testTheOpenPageIsPicturedAsItStands() async throws {
        let host = ThingHost(try thing("<div id=top style='height:1800px;background:#f00'></div><div style='height:200px;background:#00f'></div>", slug: "live"))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene), frame = CGRect(x: 0, y: 100, width: 320, height: 500)
        window.rootViewController = UIViewController()
        let web = WKWebView(frame: frame, configuration: host.configuration())
        web.navigationDelegate = host
        host.web = web
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        defer { window.isHidden = true; ThingHost.opened["live"] = nil }
        do {
            _ = try await ThingCamera.live("live")
            XCTFail("pictured though it is not open")
        } catch { XCTAssertTrue(error is ThingRefusal) }
        ThingHost.opened["live"] = .init(host: host)
        let loaded = expectation(description: "loaded")
        host.failed = { if $0 == nil { loaded.fulfill() } }
        host.follow(host.thing, attempt: 0)
        await fulfillment(of: [loaded], timeout: 30)
        host.failed = { _ in }
        _ = try await web.callAsyncJavaScript("top.style ? 0 : 0; document.getElementById('top').style.background = '#0f0'", arguments: [:], in: nil, contentWorld: .page)
        web.scrollView.contentOffset.y = 300
        let seen = try await ThingCamera.live("live")
        XCTAssertEqual(seen.height, 2000)
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 10), [0, 1, 0], "changed since it was loaded")
        XCTAssertEqual(try colour(seen, seen.pieces.count - 1, x: 100, y: 1990), [0, 0, 1])
        XCTAssertEqual(web.frame, frame)
        XCTAssertEqual(web.scrollView.contentOffset.y, 300)
        XCTAssertEqual(window.rootViewController?.view.subviews.count, 1)
    }

    /// Drawing one saves nothing and asks nobody.
    func testADrawingSavesNothingAndAsksForNoKey() async throws {
        var made = try thing("<div id=o style='height:100px'></div><script>(async () => { await topo.save([1]); try { await topo.fetch('https://one.example/') } catch (e) { if (String(e).includes('when they open')) o.style.background = '#0f0' } })()</script>")
        made.files["thing.json"] = "{}"
        made.reaches = [try XCTUnwrap(ThingReach(["to": "https://one.example", "for": "x", "key": ["name": "k", "header": "X-Key"]]))]
        let keys = ThingKeys(read: { _ in nil }, write: { _, _ in XCTFail("a key was kept") }, delete: { _ in })
        let seen = try await ThingCamera.draw(made, width: 320, dark: false, other: { _, _ in nil }, fetch: ThingFetch(keys: keys), patience: .seconds(20))
        XCTAssertEqual(try colour(seen, 0, x: 10, y: 10), [0, 1, 0])
    }

    func testTheToolReadsItsWidths() {
        XCTAssertEqual(ThingTool.asked([])?.widths, [])
        XCTAssertEqual(ThingTool.asked(["320", "--appearance", "dark", "700"])?.widths, [320, 700])
        XCTAssertEqual(ThingTool.asked(["--appearance", "dark"])?.dark, true)
        for wrong in [["100"], ["2000"], ["wide"], ["--appearance"], ["--appearance", "red"], ["300", "301", "302", "303", "304"]] { XCTAssertNil(ThingTool.asked(wrong), "\(wrong)") }
        XCTAssertTrue(PreviewFiles.isOurs(PreviewFiles.name(at: Date(), slot: "packing", surface: "w1000p10", mark: "deadbeef")))
    }
}
