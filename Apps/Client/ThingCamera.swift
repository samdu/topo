#if os(iOS)
import SwiftUI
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
        if CGFloat(measured.height) > size.height + 1 { seen.notes.append("they have \(Int(above)) to \(Int(above + size.height)) of the page's \(seen.height) points on the screen; the rest is not pictured") }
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

        var notes: [String] {
            [("runs past the right edge", wide), ("cut short", cut), ("scrolls inside the page", inside)]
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
        for _ in 0..<8 {
            let before = web.bounds.height, wanted = min(tallest, before + measured.need).rounded(.up)
            guard wanted > before + 1 else { break }
            _ = try await measure(web, .mark)
            web.frame.size.height = wanted
            web.layoutIfNeeded()
            var still = try await settle(web, host, within: .seconds(3), trouble: trouble)
            measured = try await measure(web, .judge)
            if measured.shut {
                web.frame.size.height = before
                web.layoutIfNeeded()
                still = try await settle(web, host, within: .seconds(3), trouble: trouble)
                measured = try await measure(web)
            }
            settled = settled && still
        }
        let view = web.bounds.size, height = max(view.height, measured.height.rounded(.up))
        var seen = Seen(width: Int(view.width), height: Int(height))
        // What the view does not have is scrolled to.
        var top: CGFloat = 0, bottom: CGFloat = 0
        repeat {
            try Task.checkCancellation()
            let scrolled = min(top, height - view.height)
            web.scrollView.contentOffset.y = scrolled
            let rect = CGRect(x: 0, y: top - scrolled, width: view.width, height: min(piece, view.height - (top - scrolled)))
            bottom = top + rect.height
            seen.pieces.append(.init(png: try await picture(web, rect), from: Int(top), to: Int(bottom)))
            top = bottom - overlap
        } while bottom < height && seen.pieces.count < most
        if !settled { seen.notes.append("it was still loading, asking or moving when this was taken") }
        if bottom < height { seen.notes.append("the rest, from \(Int(bottom)) to \(Int(height)) points, is not pictured") }
        if height > view.height { seen.notes.append("it was scrolled for these, so what stays put as it scrolls is in more than one") }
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

    /// Waits until the page is loaded, nothing it asked for is out, and its layout has held still.
    private static func settle(_ web: WKWebView, _ host: ThingHost, within patience: Duration, trouble: () -> String?) async throws -> Bool {
        let end = ContinuousClock.now + patience
        var last: Measure?, still = 0
        while ContinuousClock.now < end {
            if trouble() != nil { return false }
            if host.isReady, !web.isLoading, let now = try? await measure(web) {
                still = now == last ? still + 1 : 0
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

    /// `mark` holds what there is to scroll, and `judge` finds which of it a taller view did not open.
    private enum Asking: String { case plain, mark, judge }

    private static func measure(_ web: WKWebView, _ asking: Asking = .plain) async throws -> Measure {
        let said: String = try await answer { said in
            web.callAsyncJavaScript(script, arguments: ["asking": asking.rawValue], in: nil, in: .defaultClient) { result in said(result.map { $0 as? String ?? "" }) }
        }
        guard let measure = try? JSONDecoder().decode(Measure.self, from: Data(said.utf8)) else { throw ThingRefusal(words: "the page could not be measured") }
        return measure
    }

    private static let script = """
    const camera = globalThis.topoCamera ??= {shut: new Set(), was: new Map(), over: 0, high: 0, page: false};
    const wide = [], cut = [], inside = [], told = new Set(), left = new Map();
    const few = all => all.length > 6 ? [...all.slice(0, 6), 'and ' + (all.length - 6) + ' more'] : all;
    const name = e => {
      const text = (e.innerText || e.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ');
      return e.tagName.toLowerCase() + (e.id ? '#' + e.id : '') + (text ? ' "' + (text.length > 40 ? text.slice(0, 39) + '…' : text) + '"' : '');
    };
    const sideways = e => { for (let p = e.parentElement; p && p !== document.body; p = p.parentElement) if (getComputedStyle(p).overflowX !== 'visible') return true; return false; };
    const words = e => [...e.childNodes].some(n => n.nodeType === 3 && n.data.trim());
    for (const e of [...document.querySelectorAll('body *')].slice(0, 4000)) {
      const box = e.getBoundingClientRect();
      if (!box.width || !box.height) continue;
      const style = getComputedStyle(e);
      if (style.visibility === 'hidden') continue;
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
    const height = Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0), over = Math.max(0, height - innerHeight);
    let shut = false;
    if (asking === 'mark') Object.assign(camera, {was: left, over, high: innerHeight});
    if (asking === 'judge') {
      for (const [e, was] of camera.was) if (!camera.shut.has(e) && (left.get(e) ?? 0) > was - 1) { camera.shut.add(e); shut = true; }
      // A page whose own height does not go by the view's has all the view gained.
      if (!camera.page && camera.over > 1 && over > Math.max(0, camera.over - (innerHeight - camera.high)) + 1) camera.page = shut = true;
    }
    const need = Math.max(camera.page || over <= 1 ? 0 : over, ...[...left].filter(([e]) => !camera.shut.has(e)).map(([, hidden]) => hidden));
    return JSON.stringify({height, need, shut, wide: few(wide), cut: few(cut), inside: few(inside)});
    """
}
#endif
