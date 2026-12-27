#if os(iOS)
import SwiftUI
import WebKit

/// One Thing's web view. A page of the memory's own is served from the snapshot `Memory` holds,
/// under an address that is that Thing's alone, and reaches no network; a live page is loaded from
/// its address and stays on its host.
struct ThingPage: View {
    var thing: Thing
    /// Keeps what the page saved over the text it had read, and answers whether it was kept.
    var keep: (_ text: String, _ read: String?) -> Bool
    @State private var leaving: URL?
    @State private var failure: String?
    @State private var attempt = 0
    @Environment(\.openURL) private var openURL

    var body: some View {
        ThingWeb(thing: thing, attempt: attempt, keep: keep, leave: { leaving = $0 }, failed: { failure = $0 })
            .ignoresSafeArea(.container, edges: .bottom)
            .overlay {
                if let failure {
                    ContentUnavailableView {
                        Label("\(thing.title) didn't load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try again") { self.failure = nil; attempt += 1 }
                    }
                    .background(.background)
                }
            }
            .confirmationDialog("Open \(leaving?.host() ?? "this link") in the browser?", isPresented: Binding {
                leaving != nil
            } set: { if !$0 { leaving = nil } }, titleVisibility: .visible, presenting: leaving) { url in
                Button("Open") { openURL(url) }
            }
    }
}

private struct ThingWeb: UIViewRepresentable {
    var thing: Thing
    var attempt: Int
    var keep: (String, String?) -> Bool
    var leave: (URL) -> Void
    var failed: (String?) -> Void

    func makeCoordinator() -> ThingHost { ThingHost(thing) }

    func makeUIView(context: Context) -> WKWebView {
        let host = context.coordinator
        let web = WKWebView(frame: .zero, configuration: host.configuration())
        web.navigationDelegate = host
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        #if DEBUG
        web.isInspectable = true
        #endif
        host.web = web
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let host = context.coordinator
        host.keep = keep
        host.leave = leave
        host.failed = failed
        host.follow(thing, attempt: attempt)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: ThingHost) {
        web.stopLoading()
        web.configuration.userContentController.removeAllScriptMessageHandlers()
    }
}

/// The browser store every live page shares, so a sign-in on one lasts from page to page until
/// Topo is closed or the login ends.
@MainActor
final class ThingSession {
    static let shared = ThingSession()
    private(set) var store = WKWebsiteDataStore.nonPersistent()

    init(login: LoginLife = .shared) {
        login.onEnd { [weak self] in self?.store = .nonPersistent() }
    }
}

/// What stands behind a Thing's page: its files, what it may load, where it may go and what it
/// may keep.
@MainActor
final class ThingHost: NSObject, WKURLSchemeHandler, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    static let scheme = "topo-thing"
    static let handler = "topoSave"

    /// Nothing off the Thing's own address: no request, frame, form or socket.
    static let policy = "default-src 'none'; script-src \(scheme): 'unsafe-inline' 'unsafe-eval'; style-src \(scheme): 'unsafe-inline'; "
        + "img-src \(scheme): data: blob:; font-src \(scheme): data:; media-src \(scheme): data: blob:; connect-src \(scheme):; "
        + "frame-src 'none'; form-action 'none'; base-uri 'none'"

    /// `topo.load()` is what was saved, or null; `topo.save(value)` keeps a JSON value; and a
    /// `topo:data` event on the window carries a value that changed from outside the page. `read`
    /// is the text the page last had, by any of the three, and goes with each save: only the page
    /// knows which version it has seen, since one on its way to it has not been. `topo:text` is
    /// how the app hands it one. Text that is not JSON has been read all the same, or no save
    /// could ever put it right.
    static let bridge = """
    (() => {
      let read = null;
      window.addEventListener('topo:text', (event) => {
        read = event.detail;
        window.dispatchEvent(new CustomEvent('topo:data', {detail: read === null ? null : JSON.parse(read)}));
      });
      window.topo = Object.freeze({
        load: async () => {
          const kept = await fetch('data.json', {cache: 'no-store'});
          const text = kept.ok ? await kept.text() : null;
          read = text;
          return text === null ? null : JSON.parse(text);
        },
        save: async (value) => {
          const text = JSON.stringify(value === undefined ? null : value), was = read;
          read = text;
          try {
            return await window.webkit.messageHandlers.\(handler).postMessage({text, read: was});
          } catch (error) {
            if (read === text) read = was;
            throw error;
          }
        }
      });
    })();
    """

    /// A peer connection is the one way off a page that its policy does not name.
    static let noPeers = "for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) delete window[name];"

    private(set) var thing: Thing
    weak var web: WKWebView?
    var keep: (String, String?) -> Bool = { _, _ in false }
    var leave: (URL) -> Void = { _ in }
    var failed: (String?) -> Void = { _ in }
    private var attempt: Int?

    private let session: ThingSession

    init(_ thing: Thing, session: ThingSession = .shared) {
        self.thing = thing
        self.session = session
    }

    func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        // Nothing a page of the memory's own leaves in the browser outlives it: what it keeps is
        // in the memory.
        configuration.websiteDataStore = thing.address == nil ? .nonPersistent() : session.store
        configuration.allowsInlineMediaPlayback = true
        if thing.address == nil {
            configuration.setURLSchemeHandler(self, forURLScheme: Self.scheme)
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: Self.handler)
            configuration.userContentController.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            configuration.userContentController.addUserScript(WKUserScript(source: Self.noPeers, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        return configuration
    }

    static func home(of thing: Thing) -> URL? { thing.address ?? URL(string: "\(scheme)://\(thing.slug)/") }

    /// Loads the page the first time, when its own files changed and when it is asked for again,
    /// and hands it what was saved elsewhere.
    func follow(_ next: Thing, attempt asked: Int) {
        let was = thing
        thing = next
        if attempt != asked || was.source != next.source {
            attempt = asked
            if let home = Self.home(of: next) { web?.load(URLRequest(url: home)) }
        } else if next.address == nil, next.files[Thing.data] != was.files[Thing.data],
                  next.files[Thing.data] == nil || next.files[Thing.data] != saved {
            hand(next.files[Thing.data])
        }
        if next.files[Thing.data] != saved { saved = nil }
    }

    /// Hands the page the text its `data.json` holds, or that there is none.
    private func hand(_ text: String?) {
        web?.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('topo:text', {detail: text}))",
                                 arguments: ["text": text ?? NSNull()], in: nil, in: .page)
    }

    /// What this page last saved, which it is not told of.
    private var saved: String?

    // MARK: Its files

    /// The file a request is for: the Thing's own, at its own address, and nothing else.
    static func file(for url: URL, of thing: Thing) -> (name: String, text: String)? {
        guard url.scheme == scheme, url.host() == thing.slug else { return nil }
        let path = url.path(percentEncoded: false)
        let name = path.isEmpty || path == "/" ? Thing.page : String(path.dropFirst())
        return thing.files[name].map { (name, $0) }
    }

    static func type(of name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html"
        case "css": "text/css"
        case "js", "mjs": "text/javascript"
        case "json": "application/json"
        case "svg": "image/svg+xml"
        default: "text/plain"
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        let file = Self.file(for: url, of: thing)
        let headers = ["Content-Type": "\(file.map { Self.type(of: $0.name) } ?? "text/plain"); charset=utf-8",
                       "Content-Security-Policy": Self.policy, "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: file == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return task.didFailWithError(URLError(.badServerResponse)) }
        task.didReceive(response)
        task.didReceive(Data((file?.text ?? "").utf8))
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    // MARK: Where it may go

    enum Way: Equatable { case stay, ask, refuse }

    /// A page of the memory's own stays at its own address; a live one stays on its host, whose
    /// frames are its own business. A link the person follows off either is asked about.
    static func way(to url: URL, of thing: Thing, mainFrame: Bool, link: Bool) -> Way {
        if let address = thing.address {
            if !mainFrame { return .stay }
            if url.scheme == "https", url.host() == address.host(), url.port == address.port { return .stay }
        } else if url.scheme == scheme, url.host() == thing.slug {
            return .stay
        }
        return link && (url.scheme == "https" || url.scheme == "http") ? .ask : .refuse
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        // A link for a new window has no frame, and there is no other window: it is a way off.
        let main = action.targetFrame?.isMainFrame ?? true
        switch Self.way(to: url, of: thing, mainFrame: main, link: action.navigationType == .linkActivated) {
        case .stay: return .allow
        case .ask: leave(url)
        case .refuse: break
        }
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { failed(nil) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        // A load another one replaced, or one this refused, is no failure of the page's.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        failed(error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    // MARK: What it may keep

    /// Why a value cannot be kept, or nil.
    static func refusal(of text: String) -> String? {
        if text.utf8.count > Thing.dataBytes { return "that is over the \(Thing.dataBytes / 1024) KB a Thing may keep" }
        if (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) == nil { return "that is not JSON" }
        return nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == Self.scheme, origin.host == thing.slug,
              let body = message.body as? [String: Any], let text = body["text"] as? String else { return (nil, "not this Thing's page") }
        if let refusal = Self.refusal(of: text) { return (nil, refusal) }
        guard keep(text, body["read"] as? String) else {
            hand(thing.files[Thing.data])
            return (nil, "what was saved has changed since this page read it; topo:data has it as it is now")
        }
        saved = text
        return (true, nil)
    }
}
#endif
