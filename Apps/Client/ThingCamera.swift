#if os(iOS)
import SwiftUI
import TopoCore
import WebKit

/// A Thing's page as pictures the mind can Read, cut into pieces, with what does not fit or is not
/// in them said in words. `live` is what the person has on the screen, which it leaves alone; `draw`
/// opens the Thing again behind the app at a width asked for, and has the whole page.
@MainActor
enum ThingCamera {
    struct Seen: Sendable {
        struct Piece: Sendable {
            var png: Data
            var from: Int
            var to: Int
        }
        var width: Int
        /// The whole page's height in points, which the pieces cover but for a page past `most`.
        var height: Int
        var pieces: [Piece] = []
        /// What does not fit, or was not there yet, a line each.
        var notes: [String] = []
    }

    /// A piece's height and what it repeats of the one before, in points, at two pixels a point:
    /// Claude 4.7 and later are shown an image whole up to 2,576 pixels a side and 4,784 patches of
    /// 28 pixels square, and a request with over 20 images takes none over 3,000 a side.
    static let piece: CGFloat = 980
    static let overlap: CGFloat = 40
    static let scale: CGFloat = 2
    static let most = 10
    /// The widths a Thing is drawn at, the most being what a whole piece can have within those patches.
    nonisolated static let widths: ClosedRange<Int> = 240...950
    /// How long a page has to load and fetch what it shows; a first read of 1Password takes some of it.
    static let patience: Duration = .seconds(30)

    /// How long WebKit has to answer one question. A page whose script never ends never does.
    static let answering: Duration = .seconds(8)

    /// What the person has on the screen of the page open for `slug`. The page is not resized or
    /// scrolled for it, which its own scripts would see; what is out of sight is said in words.
    static func live(_ slug: String) async throws -> Seen {
        guard let host = ThingHost.opened[slug]?.host, let web = host.web, web.window != nil else {
            throw ThingRefusal(words: "it is not open in front of them; topo thing show \(slug) opens it, and topo thing draw \(slug) draws it without")
        }
        guard UIApplication.shared.applicationState == .active else { throw ThingRefusal(words: "Topo is not on the screen") }
        let measured = try await measure(web), size = web.bounds.size, above = max(0, web.scrollView.contentOffset.y)
        var seen = Seen(width: Int(size.width), height: Int(max(measured.height, size.height)))
        var top: CGFloat = 0, bottom: CGFloat = 0
        repeat {
            let rect = CGRect(x: 0, y: top, width: size.width, height: min(piece, size.height - top))
            seen.pieces.append(.init(png: try await picture(web, rect), from: Int(above + rect.minY), to: Int(above + rect.maxY)))
            (top, bottom) = (rect.maxY - overlap, rect.maxY)
        } while bottom < size.height && seen.pieces.count < most
        if !host.isReady || web.isLoading { seen.notes.append("it was still loading or asking when this was taken") }
        if CGFloat(measured.height) > size.height + 1 { seen.notes.append("it is scrolled to \(Int(above)) to \(Int(above + size.height)) of the page's \(seen.height) points; the rest is not pictured") }
        seen.notes += measured.notes
        return seen
    }

    /// `thing` opened afresh, `width` points wide, where the person does not see it. It saves
    /// nothing, and asks for no key: an address whose key they have not given refuses it.
    static func draw(_ thing: Thing, width: Int, dark: Bool, other: @escaping @MainActor @Sendable (_ name: String, _ slug: String) async -> Data?,
                     fetch: ThingFetch = ThingFetch(), patience: Duration = patience) async throws -> Seen {
        // One more window on a live page would be one more in the browser store they are signed in with.
        guard thing.address == nil else { throw ThingRefusal(words: "it is a live page, which is not drawn; topo thing look \(thing.slug) pictures it once they have it open") }
        guard UIApplication.shared.applicationState == .active,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first(where: { $0.activationState == .foregroundActive })
        else { throw ThingRefusal(words: "Topo is not on the screen, and a page is drawn only while it is") }
        let host = ThingHost(thing, fetch: fetch)
        host.isDrawing = true
        host.other = other
        var trouble: String?
        host.failed = { trouble = $0 }
        host.keep = { _, _, answer in answer(.kept) }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: CGFloat(width), height: 800), configuration: host.configuration())
        web.navigationDelegate = host
        web.backgroundColor = .systemBackground
        host.web = web
        // Under the app's own window, so it is laid out and run as a page on the screen is.
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .normal - 1
        window.rootViewController = UIViewController()
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.isUserInteractionEnabled = false
        window.accessibilityElementsHidden = true
        window.rootViewController?.view.addSubview(web)
        window.isHidden = false
        // Its page has the whole of it, as beside the chat, and not what the screen's own edges leave.
        let edges = window.safeAreaInsets
        window.rootViewController?.additionalSafeAreaInsets = UIEdgeInsets(top: -edges.top, left: -edges.left, bottom: -edges.bottom, right: -edges.right)
        window.layoutIfNeeded()
        lay(web)
        defer {
            web.stopLoading()
            host.end()
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            // The page's process ends with its view, which nothing may go on holding.
            web.removeFromSuperview()
            window.rootViewController = nil
            window.isHidden = true
        }
        host.follow(thing, attempt: 0)
        let seen = try await take(web, host, within: patience, trouble: { trouble })
        if let trouble { throw ThingRefusal(words: trouble) }
        return seen
    }

    // MARK: The whole of it

    /// Has the page begin at the view's own top edge with nothing blurred there, which a scroll
    /// view does to what is under a bar or the clock.
    private static func lay(_ web: WKWebView) {
        let scroll = web.scrollView
        scroll.contentInsetAdjustmentBehavior = .never
        [scroll.topEdgeEffect, scroll.bottomEdgeEffect, scroll.leftEdgeEffect, scroll.rightEdgeEffect].forEach { $0.isHidden = true }
    }

    private struct Measure: Decodable, Equatable {
        var height: Double
        /// The points a taller view may yet bring in, of the page or of a list in it.
        var need: Double
        /// Something was found that a taller view does not open.
        var shut: Bool
        var wide: [String]
        var cut: [String]
        var inside: [String]
        /// More about the page as a whole, a sentence each.
        var also: [String]
        /// How many of its transitions and animations have yet to end.
        var moving: Int
        /// Where it is scrolled to, and what stays put over the view's top and bottom.
        var at: Double
        var above: Double
        var below: Double

        var notes: [String] {
            also + [("runs past the right edge", wide), ("cut short", cut), ("scrolls inside the page", inside)]
                .filter { !$0.1.isEmpty }.map { $0.0 + ": " + $0.1.joined(separator: "; ") }
        }
    }

    private static func take(_ web: WKWebView, _ host: ThingHost, within patience: Duration, trouble: () -> String?) async throws -> Seen {
        var settled = try await settle(web, host, within: patience, trouble: trouble)
        web.scrollView.contentOffset = .zero
        let tallest = CGFloat(most) * (piece - overlap) + overlap
        var measured = try await measure(web)
        // The page, and a list in it that has the height left over, is made room for. A box with a
        // height of its own, or a page as tall as its view and more, only grows with the view: that
        // is put back, and is not tried for again.
        let last = ContinuousClock.now + .seconds(20)
        for _ in 0..<8 where ContinuousClock.now < last {
            let before = web.bounds.height, wanted = min(tallest, before + measured.need).rounded(.up)
            guard wanted > before + 1 else { break }
            _ = try await measure(web, .mark)
            web.frame.size.height = wanted
            web.layoutIfNeeded()
            var still = try await settle(web, host, within: .seconds(2), trouble: trouble)
            measured = try await measure(web, .judge)
            if measured.shut {
                web.frame.size.height = before
                web.layoutIfNeeded()
                still = try await settle(web, host, within: .seconds(2), trouble: trouble)
                measured = try await measure(web)
            }
            settled = settled && still
        }
        let view = web.bounds.size
        var seen = Seen(width: Int(view.width), height: 0), done: CGFloat = 0, height: CGFloat = 0, scrolled = false
        // What the view does not have is scrolled to, past what stays put over the page's edges.
        var place = try await measure(web, .place)
        while true {
            try Task.checkCancellation()
            height = max(view.height, place.height.rounded(.up))
            let at = CGFloat(place.at), ends = at + view.height >= height - 1
            let from = at < 1 ? 0 : at + place.above, to = ends ? height : at + view.height - place.below
            if from > done + 1 { seen.notes.append("\(Int(done)) to \(Int(from)) points is not pictured: the page would not stay scrolled there") }
            while done < to - 1, seen.pieces.count < most {
                let start = max(from, done - overlap), rect = CGRect(x: 0, y: start - at, width: view.width, height: min(piece, to - start))
                seen.pieces.append(.init(png: try await picture(web, rect), from: Int(start), to: Int(start + rect.height)))
                done = start + rect.height
            }
            guard done < height - 1, seen.pieces.count < most else { break }
            let was = done
            scrolled = true
            // What stays put may be there only once the page is scrolled.
            for _ in 0..<2 {
                _ = try await measure(web, .place, to: max(0, done - overlap - place.above))
                let still = try await settle(web, host, within: .seconds(2), trouble: trouble)
                settled = settled && still
                place = try await measure(web, .place)
                if place.at < 1 || place.at + place.above <= done { break }
            }
            guard place.at + view.height - (place.at + view.height >= place.height - 1 ? 0 : place.below) > was + 1 else { break }
        }
        measured = try await measure(web)
        height = max(height, measured.height.rounded(.up))
        seen.height = Int(height)
        if !settled { seen.notes.append("it was still loading, asking or moving when this was taken") }
        if done < height - 1 { seen.notes.append("the rest, from \(Int(done)) to \(Int(height)) points, is not pictured") }
        if scrolled { seen.notes.append("it was scrolled for these, so what stays put as it scrolls can be in one and not in the next") }
        seen.notes += measured.notes
        return seen
    }

    private static func picture(_ web: WKWebView, _ rect: CGRect) async throws -> Data {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        let image: UIImage = try await answer { said in
            web.takeSnapshot(with: configuration) { image, error in said(image.map { .success($0) } ?? .failure(error ?? CocoaError(.featureUnsupported))) }
        }
        let format = UIGraphicsImageRendererFormat()
        (format.scale, format.opaque) = (scale, true)
        let ground = UIColor.systemBackground.resolvedColor(with: web.traitCollection)
        return UIGraphicsImageRenderer(size: rect.size, format: format).pngData { context in
            ground.setFill()
            context.fill(CGRect(origin: .zero, size: rect.size))
            image.draw(in: CGRect(origin: .zero, size: rect.size))
        }
    }

    /// Waits until the page is loaded, nothing it asked for is out, and it has held still.
    private static func settle(_ web: WKWebView, _ host: ThingHost, within patience: Duration, trouble: () -> String?) async throws -> Bool {
        let end = ContinuousClock.now + patience
        var last: Measure?, still = 0
        while ContinuousClock.now < end {
            if trouble() != nil { return false }
            if host.isReady, !web.isLoading, let now = try? await measure(web) {
                still = now == last && now.moving == 0 ? still + 1 : 0
                last = now
                if still >= 3 { return true }
            } else {
                still = 0
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    /// WebKit's answer to `ask`, or a refusal after `answering`: its own calls answer by a callback
    /// that a busy page holds back for good, and that a cancelled task would wait for all the same.
    private static func answer<Answer: Sendable>(_ ask: (@escaping @MainActor (Result<Answer, any Error>) -> Void) -> Void) async throws -> Answer {
        let once = Once<Answer>()
        let late = Task {
            try? await Task.sleep(for: answering)
            once.give(.failure(ThingRefusal(words: "the page is too busy to be pictured: a script of its own may never end")))
        }
        defer { late.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting in
                once.wait(waiting)
                ask { once.give($0) }
            }
        } onCancel: {
            Task { @MainActor in once.give(.failure(CancellationError())) }
        }
    }

    @MainActor
    private final class Once<Answer: Sendable> {
        private var given: Result<Answer, any Error>?
        private var waiting: CheckedContinuation<Answer, any Error>?

        func wait(_ continuation: CheckedContinuation<Answer, any Error>) {
            if let given { continuation.resume(with: given) } else { waiting = continuation }
        }

        func give(_ answer: Result<Answer, any Error>) {
            guard given == nil else { return }
            given = answer
            waiting?.resume(with: answer)
            waiting = nil
        }
    }

    /// `mark` holds what there is to scroll, and `judge` finds which of it a taller view did not
    /// open. `place` scrolls the page, if it is told where, and says what covers its edges.
    private enum Asking: String { case plain, mark, judge, place }

    private static func measure(_ web: WKWebView, _ asking: Asking = .plain, to: CGFloat? = nil) async throws -> Measure {
        let said: String = try await answer { said in
            web.callAsyncJavaScript(script, arguments: ["asking": asking.rawValue, "to": to.map { Double($0) } ?? -1], in: nil, in: .defaultClient) { result in said(result.map { $0 as? String ?? "" }) }
        }
        guard let measure = try? JSONDecoder().decode(Measure.self, from: Data(said.utf8)) else { throw ThingRefusal(words: "the page could not be measured") }
        return measure
    }

    private static let script = """
    const camera = globalThis.topoCamera ??= {shut: new Set(), was: new Map(), all: 0, over: 0, high: 0, page: false, stop: false, start: innerHeight, locked: false};
    const wide = [], cut = [], inside = [], also = [], told = new Set(), left = new Map();
    const few = all => all.length > 6 ? [...all.slice(0, 6), 'and ' + (all.length - 6) + ' more'] : all;
    const name = e => {
      const text = (e.innerText || e.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ');
      return e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') + (text ? ' "' + (text.length > 40 ? text.slice(0, 39) + '…' : text) + '"' : '');
    };
    const sideways = e => { for (let p = e.parentElement; p && p !== document.body; p = p.parentElement) if (getComputedStyle(p).overflowX !== 'visible') return true; return false; };
    const words = e => [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim());
    const root = document.documentElement, body = document.body;
    // The body scrolls by itself only where the page around it is told not to go by it.
    const own = body && getComputedStyle(root).overflowY !== 'visible' && /auto|scroll|hidden/.test(getComputedStyle(body).overflowY) && body.scrollHeight > body.clientHeight + 1;
    const all = [...document.querySelectorAll('body *')], bars = [];
    if (all.length > 4000) also.push('only the first 4000 of its ' + all.length + ' elements were looked at for what does not fit');
    if (own) left.set(body, body.scrollHeight - body.clientHeight);
    for (const e of all.slice(0, 4000)) {
      const box = e.getBoundingClientRect();
      if (!box.width) continue;
      const style = getComputedStyle(e);
      if (style.visibility === 'hidden') continue;
      // A list left no height at all is the one most worth saying.
      if (!box.height && !(/auto|scroll/.test(style.overflowY) && e.scrollHeight > 1)) continue;
      // What stays put over the page: a fixed box, or a sticky one at its own edge, which counts as
      // still held there while the end of its section pushes it off. One as tall as the view is its ground.
      const sticky = style.position === 'sticky', top = parseFloat(style.top), bottom = parseFloat(style.bottom);
      const high = sticky && box.top - top < 1, low = sticky && innerHeight - box.bottom - bottom < 1;
      if ((style.position === 'fixed' || high || low) && style.opacity !== '0' && box.width > innerWidth / 2 && box.height < innerHeight * 0.9 && box.bottom > 0 && box.top < innerHeight)
        bars.push(high ? {top, bottom: top + box.height} : low ? {top: innerHeight - bottom - box.height, bottom: innerHeight - bottom} : box);
      if (/auto|scroll/.test(style.overflowY)) {
        if (e.scrollHeight > e.clientHeight + 1) {
          left.set(e, e.scrollHeight - e.clientHeight);
          inside.push(name(e) + ' shows ' + Math.round(e.scrollTop) + ' to ' + Math.round(e.scrollTop + e.clientHeight) + ' of its ' + e.scrollHeight);
        }
      } else if (style.overflowX !== 'visible' && words(e) && e.clientWidth && (e.scrollWidth > e.clientWidth + 1 || e.scrollHeight > e.clientHeight + 1)) cut.push(name(e));
      if (box.right > innerWidth + 1 && !sideways(e)) {
        if (!told.has(e.parentElement)) wide.push(name(e) + ' by ' + Math.round(box.right - innerWidth));
        told.add(e);
      }
    }
    const height = Math.max(root.scrollHeight, body ? body.scrollHeight : 0), over = Math.max(0, height - innerHeight);
    const total = over + [...left].reduce((sum, [, hidden]) => sum + hidden, 0);
    let shut = false;
    if (asking === 'mark') Object.assign(camera, {was: left, all: total, over, high: innerHeight});
    if (asking === 'judge') {
      for (const [e, was] of camera.was) if (!camera.shut.has(e) && (left.get(e) ?? 0) > was - 1) { camera.shut.add(e); shut = true; }
      // A page whose own height does not go by the view's has all the view gained.
      if (!camera.page && camera.over > 1 && over > Math.max(0, camera.over - (innerHeight - camera.high)) + 1) camera.page = shut = true;
      // One that makes its elements again has none of those marked: there is as much to scroll as before.
      if (!shut && total > camera.all - 1) camera.stop = shut = true;
    }
    // Where the page is, by what has the most to scroll. WebKit can answer with a place past the end,
    // which is not where it is shown.
    const outer = document.scrollingElement ?? root, room = e => Math.max(0, e.scrollHeight - (e === outer ? innerHeight : e.clientHeight));
    const scroller = own && room(body) > room(outer) ? body : outer;
    if (asking === 'place' && to >= 0) scroller.scrollTo({top: Math.min(to, room(scroller)), behavior: 'instant'});
    const at = Math.min(scroller.scrollTop, room(scroller));
    // Clear of every bar, by the half of the view it is in, wherever in it the bar floats.
    let above = 0, below = 0;
    for (const box of bars) {
      if (box.top + box.bottom < innerHeight) above = Math.max(above, box.bottom);
      else below = Math.max(below, innerHeight - box.top);
    }
    if (above + below > innerHeight * 0.85) { also.push('what stays put leaves almost none of the page to see, and some of it is behind that in these'); above = below = 0; }
    const [rootY, bodyY] = [root, body].map(e => e ? getComputedStyle(e).overflowY : 'visible');
    // By the page as it was opened: made taller, it may have nothing to scroll.
    if (!camera.high || innerHeight === camera.start) camera.locked = over > 1 && /hidden|clip/.test(own ? bodyY : rootY !== 'visible' ? rootY : bodyY);
    if (camera.locked) also.push('the page is longer than its view and its overflow is hidden, so the person cannot scroll to what is past their screen');
    const moving = document.getAnimations().filter(a => a.playState === 'running' && Number.isFinite(a.effect?.getComputedTiming().endTime)).length;
    const need = camera.stop ? 0 : Math.max(camera.page || over <= 1 ? 0 : over, ...[...left].filter(([e]) => !camera.shut.has(e)).map(([, hidden]) => hidden));
    return JSON.stringify({height, need, shut, moving, at, above, below, wide: few(wide), cut: few(cut), inside: few(inside), also});
    """
}
#endif
