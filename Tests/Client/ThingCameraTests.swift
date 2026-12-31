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

    /// What is in the strip two pieces share is in both, at the same place.
    func testPiecesMeet() async throws {
        let seen = try await draw("<div style='height:950px;background:#f00'></div><div style='height:20px;background:#00f'></div><div style='height:630px;background:#0f0'></div>")
        for piece in 0...1 {
            XCTAssertEqual(try colour(seen, piece, x: 100, y: 945), [1, 0, 0])
            XCTAssertEqual(try colour(seen, piece, x: 100, y: 960), [0, 0, 1])
            XCTAssertEqual(try colour(seen, piece, x: 100, y: 975), [0, 1, 0])
        }
    }

    /// A box with a height of its own is not opened by a taller view, and leaves no blank page behind it.
    func testABoxThatStaysShutIsSaidAndNotGrownFor() async throws {
        let rows = "<div style='height:1800px;background:#0f0'></div>"
        let log = try await draw("<div style='height:100px'></div><div id=log style='max-height:300px;overflow:auto'>\(rows)</div>")
        XCTAssertEqual(log.height, 800)
        XCTAssertEqual(log.pieces.count, 1)
        XCTAssertTrue(log.notes.contains { $0.contains("div#log") && $0.contains("0 to 300 of its 1800") }, "\(log.notes)")
        let field = try await draw("<textarea id=note rows=6></textarea><script>note.value = 'line\\n'.repeat(60)</script>")
        XCTAssertEqual(field.height, 800)
        XCTAssertTrue(field.notes.contains { $0.contains("textarea#note") }, "\(field.notes)")
        // Beside a list that is opened, a taller one that is not adds nothing.
        let both = try await draw("<div style='height:100vh;display:flex;flex-direction:column'><div id=log style='height:200px;flex:none;overflow:auto'>\(rows)\(rows)</div><div style='flex:1;overflow:auto'><div style='height:1000px;background:#f00'></div></div></div>")
        XCTAssertEqual(both.height, 1200)
        XCTAssertEqual(try colour(both, 1, x: 100, y: 1190), [1, 0, 0])
    }

    /// A first screen as tall as the view would take every point the view gains.
    func testAPageThatGrowsWithItsViewIsScrolledThrough() async throws {
        let seen = try await draw("<div style='height:100vh;background:#f00'></div><div style='height:1000px;background:#0f0'></div><div style='height:60px;background:#00f'></div>")
        XCTAssertEqual(seen.height, 1860)
        XCTAssertEqual(seen.pieces.last?.to, 1860)
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 700), [1, 0, 0])
        XCTAssertEqual(try colour(seen, 1, x: 100, y: 1000), [0, 1, 0])
        XCTAssertEqual(try colour(seen, seen.pieces.count - 1, x: 100, y: 1850), [0, 0, 1])
    }

    private func rows(_ range: Range<Int>, height: Int = 40) -> String {
        range.map { "<div class=row style='height:\(height)px;background:rgb(\($0 % 16 * 16),\($0 / 16 * 32),255)'></div>" }.joined()
    }

    /// The rows that are in some picture from top to bottom.
    private func whole(_ seen: ThingCamera.Seen, height: Int = 40) throws -> Set<Int> {
        var found: Set<Int> = []
        for piece in seen.pieces {
            let image = try XCTUnwrap(UIImage(data: piece.png)?.cgImage)
            var bytes = [UInt8](repeating: 0, count: image.height * 4)
            let context = try XCTUnwrap(CGContext(data: &bytes, width: 1, height: image.height, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: -200, y: 0, width: image.width, height: image.height))
            var row: Int?, run = 0
            for y in 0..<image.height {
                let (red, green, blue) = (Int(bytes[y * 4]), Int(bytes[y * 4 + 1]), Int(bytes[y * 4 + 2]))
                let here = blue > 245 ? (red + 8) / 16 + (green + 16) / 32 * 16 : nil
                run = here == row ? run + 1 : 1
                row = here
                if let here, run >= height * 2 - 2 { found.insert(here) }
            }
        }
        return found
    }

    /// A page scrolled through is all there, whatever scrolls it, covers its edges or waits to be seen.
    func testAPageScrolledThroughLosesNothing() async throws {
        let bars = "<div style='position:sticky;top:0;height:56px;background:#000'></div><div style='position:fixed;bottom:0;left:0;right:0;height:64px;background:#000'></div>"
        let map = "<div style='height:60vh;background:#000'></div>", first = "<div style='height:100vh;background:#000'></div>"
        let fade = "<style>.row{opacity:0;transition:opacity 1.3s}.row.in{opacity:1}</style><script>addEventListener('load', () => { const o = new IntersectionObserver(all => all.forEach(e => e.isIntersecting && e.target.classList.add('in'))); document.querySelectorAll('.row').forEach(e => o.observe(e)) })</script>"
        let pinned = "<div style='position:sticky;top:0;height:40vh;background:#000'></div>"
        let floating = "<div style='position:fixed;top:12px;left:16px;right:16px;height:48px;background:#000'></div><div style='position:fixed;bottom:20px;left:16px;right:16px;height:60px;background:#000'></div>"
        for (name, page) in [("pinned", pinned + rows(0..<60)),
                             ("pushed", map + "<section><div style='position:sticky;top:0;height:280px;background:#000'></div>\(rows(0..<4))</section>" + rows(4..<60)),
                             ("floating", floating + map + rows(0..<60) + "<div style='height:100px'></div>"),
                             ("bars", bars + map + rows(0..<60) + "<div style='height:64px'></div>"),
                             ("the body scrolls", "<style>html,body{height:100%;overflow-x:hidden}</style>" + first + rows(0..<40)),
                             ("fades in", fade + first + rows(0..<40))] {
            let seen = try await draw(page), missing = Set(0..<(page.contains("rgb(176,96,255)") ? 60 : 40)).subtracting(try whole(seen))
            XCTAssertEqual(missing, [], "\(name): \(seen.pieces.map { [$0.from, $0.to] }) \(seen.notes)")
            XCTAssertFalse(seen.notes.contains { $0.contains("not pictured") }, "\(name): \(seen.notes)")
        }
    }

    /// Rows that come as the end is reached are pictured, or said to be missing.
    func testAPageThatGrowsAsItIsScrolledIsFollowed() async throws {
        let more = "<div id=end style='height:1px'></div><script>let n = 20; const row = i => { const d = document.createElement('div'); d.style.cssText = `height:40px;background:rgb(${i % 16 * 16},${(i >> 4) * 32},255)`; end.before(d) }; new IntersectionObserver(all => { if (all[0].isIntersecting) for (let k = 0; k < 20 && n < 60; k++) row(n++) }).observe(end)</script>"
        let seen = try await draw("<div style='height:100vh;background:#000'></div>" + rows(0..<20) + more)
        XCTAssertEqual(Set(0..<60).subtracting(try whole(seen)), [], "\(seen.pieces.map { [$0.from, $0.to] }) \(seen.notes)")
        XCTAssertEqual(seen.height, 3201)
    }

    /// Each time the view changes, none of the elements marked is there any more.
    func testAPageThatMakesItselfAgainIsNotGrownFor() async throws {
        let seen = try await draw("<div id=o></div><script>const make = () => { o.innerHTML = '<div style=\"max-height:300px;overflow:auto\"><div style=\"height:1800px\"></div></div>' }; make(); addEventListener('resize', make)</script>")
        XCTAssertEqual(seen.height, 800)
        XCTAssertEqual(seen.pieces.count, 1)
    }

    func testAPageLockedOnlyWhileItLoadsIsNotSaidToBeLocked() async throws {
        let seen = try await draw("<style>body.wait{overflow:hidden}</style><div style='height:1500px'></div><script>document.body.className = 'wait'; setTimeout(() => { document.body.className = '' }, 200)</script>")
        XCTAssertFalse(seen.notes.contains { $0.contains("cannot scroll") }, "\(seen.notes)")
    }

    func testAListWithNoRoomAndAPageNobodyCanScrollAreSaid() async throws {
        let none = try await draw("<div style='height:300px;display:flex;flex-direction:column'><div style='height:300px;flex:none'></div><div id=list style='flex:1;min-height:0;overflow:auto'><div style='height:500px'></div></div></div>")
        XCTAssertTrue(none.notes.contains { $0.contains("div#list") && $0.contains("0 to 0 of its 500") }, "\(none.notes)")
        let locked = try await draw("<style>html,body{height:100%;overflow:hidden}</style><div style='height:1500px'></div>")
        XCTAssertTrue(locked.notes.contains { $0.contains("cannot scroll") }, "\(locked.notes)")
    }

    /// WebKit never answers for such a page. The drawing ends all the same, and its view goes.
    func testAPageThatNeverRestsIsGivenUpOnAndLetGo() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let page = try thing("<p>busy</p><script>for(;;){}</script>"), windows = scene.windows.count
        func drawing(_ patience: Duration) -> Task<ThingCamera.Seen, any Error> {
            Task { try await ThingCamera.draw(page, width: 320, dark: false, other: { _, _ in nil }, patience: patience) }
        }
        for cancelled in [false, true] {
            weak var web: WKWebView?
            let task = drawing(.seconds(2))
            for _ in 0..<50 where web == nil {
                try await Task.sleep(for: .milliseconds(20))
                autoreleasepool { web = scene.windows.first { $0.windowLevel == .normal - 1 }?.rootViewController?.view.subviews.compactMap { $0 as? WKWebView }.first }
            }
            XCTAssertNotNil(web)
            if cancelled {
                try await Task.sleep(for: .seconds(4))
                task.cancel()
            }
            let began = ContinuousClock.now
            do {
                _ = try await task.value
                XCTFail("pictured though it never rests")
            } catch { XCTAssertEqual(error is CancellationError, cancelled, "\(error)") }
            XCTAssertLessThan(ContinuousClock.now - began, cancelled ? .seconds(2) : .seconds(25))
            for _ in 0..<50 where web != nil { try await Task.sleep(for: .milliseconds(100)) }
            XCTAssertNil(web, "its process runs on")
            XCTAssertEqual(scene.windows.count, windows)
        }
    }

    func testALivePageIsNotDrawn() async throws {
        let live = try XCTUnwrap(Thing.read([VaultPath("things/live/thing.json")!: #"{"url": "https://one.example/"}"#]).first)
        do {
            _ = try await ThingCamera.draw(live, width: 320, dark: false, other: { _, _ in nil })
            XCTFail("drawn")
        } catch { XCTAssertTrue((error as? ThingRefusal)?.words.contains("live page") == true, "\(error)") }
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

    /// What the person has on the screen, with what the page holds, and left as it was: a page sees
    /// itself resized or scrolled.
    func testTheOpenPageIsPicturedAsItStands() async throws {
        let host = ThingHost(try thing("<div id=top style='height:1800px;background:#f00'></div><div id=list style='height:200px;overflow:auto'><div style='height:900px'></div></div><script>let n = 0; addEventListener('resize', () => n++); addEventListener('scroll', () => n++, true)</script>", slug: "live"))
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
        // Scrolled before the view has the page's height, it is put back to the top.
        for _ in 0..<100 where web.scrollView.contentSize.height < 2000 { try await Task.sleep(for: .milliseconds(50)) }
        web.scrollView.contentOffset.y = 300
        _ = try await web.callAsyncJavaScript("list.scrollTop = 250; await new Promise(done => setTimeout(done, 300)); n = 0", arguments: [:], in: nil, contentWorld: .page)
        let seen = try await ThingCamera.live("live")
        XCTAssertEqual(seen.height, 2000)
        XCTAssertEqual(seen.pieces.map { [$0.from, $0.to] }, [[300, 800]])
        XCTAssertEqual(try colour(seen, 0, x: 100, y: 310), [0, 1, 0], "changed since it was loaded")
        XCTAssertTrue(seen.notes.contains { $0.contains("300 to 800 of the page's 2000") }, "\(seen.notes)")
        XCTAssertTrue(seen.notes.contains { $0.contains("div#list") && $0.contains("250 to 450 of its 900") }, "\(seen.notes)")
        let after = try await web.callAsyncJavaScript("await new Promise(done => setTimeout(done, 300)); return n + ' ' + list.scrollTop", arguments: [:], in: nil, contentWorld: .page) as? String
        XCTAssertEqual(after, "0 250")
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
