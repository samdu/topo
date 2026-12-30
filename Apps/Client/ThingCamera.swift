#if os(iOS)
import SwiftUI
import TopoCore
import WebKit

/// A Thing's page as pictures the mind can Read: the whole of it with nothing left to scroll, cut
/// into pieces, with what does not fit said in words beside them. `live` is the page the person has
/// open, as it stands; `draw` opens the Thing again behind the app at a width asked for.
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

    /// A piece's height and what it repeats of the one before, in points, at two pixels a point: a
    /// model is shown an image whole up to 2,576 pixels a side and 4,784 patches of 28 pixels
    /// square, and a request with over 20 images takes none over 2,000 a side.
    static let piece: CGFloat = 980
    static let overlap: CGFloat = 40
    static let scale: CGFloat = 2
    static let most = 10
    /// The widths a Thing is drawn at.
    nonisolated static let widths: ClosedRange<Int> = 240...1000
    /// How long a page has to load and fetch what it shows; a first read of 1Password takes some of it.
    static let patience: Duration = .seconds(30)

    /// The page open for `slug`, with what it holds now: scrolled, ticked or half filled in. It is
    /// made as tall as its content for a moment, under a picture of itself.
    static func live(_ slug: String, patience: Duration = .seconds(3)) async throws -> Seen {
        guard let host = ThingHost.opened[slug]?.host, let web = host.web, let around = web.superview, web.window != nil else {
            throw ThingRefusal(words: "it is not open in front of them; topo thing show \(slug) opens it, and topo thing draw \(slug) draws it without")
        }
        guard UIApplication.shared.applicationState == .active else { throw ThingRefusal(words: "Topo is not on the screen") }
        guard !host.isPictured else { throw ThingRefusal(words: "its picture is being taken already") }
        host.isPictured = true
        let frame = web.frame, offset = web.scrollView.contentOffset
        let cover = web.snapshotView(afterScreenUpdates: false)
        if let cover {
            cover.frame = frame
            around.insertSubview(cover, aboveSubview: web)
        }
        let raise = lay(web)
        defer {
            raise()
            web.frame = frame
            web.scrollView.contentOffset = offset
            cover?.removeFromSuperview()
            host.isPictured = false
        }
        return try await take(web, host, within: patience)
    }

    /// `thing` opened afresh, `width` points wide, where the person does not see it. It saves
    /// nothing, and asks for no key: an address whose key they have not given refuses it.
    static func draw(_ thing: Thing, width: Int, dark: Bool, other: @escaping @MainActor @Sendable (_ name: String, _ slug: String) async -> Data?,
                     fetch: ThingFetch = ThingFetch(), patience: Duration = patience) async throws -> Seen {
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
        _ = lay(web)
        defer {
            web.stopLoading()
            host.end()
            web.configuration.userContentController.removeAllScriptMessageHandlers()
            window.isHidden = true
        }
        host.follow(thing, attempt: 0)
        let seen = try await take(web, host, within: patience, trouble: { trouble })
        if let trouble { throw ThingRefusal(words: trouble) }
        return seen
    }

    // MARK: The whole of it

    /// Has the page begin at the view's own top edge with nothing blurred there, which a scroll
    /// view does to what is under a bar or the clock. What it answers with puts that back.
    private static func lay(_ web: WKWebView) -> () -> Void {
        let scroll = web.scrollView, adjusts = scroll.contentInsetAdjustmentBehavior
        let edges = [scroll.topEdgeEffect, scroll.bottomEdgeEffect, scroll.leftEdgeEffect, scroll.rightEdgeEffect], hidden = edges.map(\.isHidden)
        scroll.contentInsetAdjustmentBehavior = .never
        edges.forEach { $0.isHidden = true }
        return {
            scroll.contentInsetAdjustmentBehavior = adjusts
            for (edge, was) in zip(edges, hidden) { edge.isHidden = was }
        }
    }

    private struct Measure: Decodable, Equatable {
        var height: Double
        var hidden: Double
        var wide: [String]
        var cut: [String]
    }

    private static func take(_ web: WKWebView, _ host: ThingHost, within patience: Duration, trouble: () -> String? = { nil }) async throws -> Seen {
        let settled = try await settle(web, host, within: patience, trouble: trouble)
        web.scrollView.contentOffset = .zero
        let tallest = CGFloat(most) * (piece - overlap) + overlap
        var measured = try await measure(web)
        // A page or a list in it that scrolls is made room for, and is measured again once it has it.
        for _ in 0..<5 {
            let wanted = min(tallest, max(measured.height, web.bounds.height + measured.hidden).rounded(.up))
            guard wanted > web.bounds.height + 1 else { break }
            web.frame.size.height = wanted
            web.layoutIfNeeded()
            _ = try await settle(web, host, within: .seconds(1), trouble: trouble)
            measured = try await measure(web)
        }
        let size = web.bounds.size
        var seen = Seen(width: Int(size.width), height: Int(max(size.height, measured.height + measured.hidden)))
        var top: CGFloat = 0
        repeat {
            try Task.checkCancellation()
            let rect = CGRect(x: 0, y: top, width: size.width, height: min(piece, size.height - top))
            seen.pieces.append(.init(png: try await picture(web, rect), from: Int(rect.minY), to: Int(rect.maxY)))
            top = rect.maxY - overlap
        } while top + overlap < size.height && seen.pieces.count < most
        if !settled { seen.notes.append("it was still loading or asking when this was taken") }
        if let last = seen.pieces.last, last.to < seen.height { seen.notes.append("the rest, from \(last.to) to \(seen.height) points, is not pictured") }
        if !measured.wide.isEmpty { seen.notes.append("runs past the right edge: " + measured.wide.joined(separator: "; ")) }
        if !measured.cut.isEmpty { seen.notes.append("cut short: " + measured.cut.joined(separator: "; ")) }
        return seen
    }

    private static func picture(_ web: WKWebView, _ rect: CGRect) async throws -> Data {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        let image = try await web.takeSnapshot(configuration: configuration)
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

    private static func measure(_ web: WKWebView) async throws -> Measure {
        let said = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
        guard let said, let measure = try? JSONDecoder().decode(Measure.self, from: Data(said.utf8)) else { throw ThingRefusal(words: "the page could not be measured") }
        return measure
    }

    /// `hidden` is the most any list inside the page has left to scroll.
    private static let script = """
    const wide = [], cut = [], told = new Set();
    let hidden = 0;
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
      if (/auto|scroll/.test(style.overflowY)) hidden = Math.max(hidden, e.scrollHeight - e.clientHeight);
      else if (style.overflowX !== 'visible' && words(e) && e.clientWidth && (e.scrollWidth > e.clientWidth + 1 || e.scrollHeight > e.clientHeight + 1) && cut.length < 6) cut.push(name(e));
      if (box.right > innerWidth + 1 && !sideways(e)) {
        if (!told.has(e.parentElement) && wide.length < 6) wide.push(name(e) + ' by ' + Math.round(box.right - innerWidth));
        told.add(e);
      }
    }
    return JSON.stringify({height: Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0), hidden: hidden > 1 ? hidden : 0, wide, cut});
    """
}
#endif
