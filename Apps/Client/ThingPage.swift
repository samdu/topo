#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// One Thing's web view. A page of the memory's own is served from the snapshot `Memory` holds, and
/// what is not in it, a picture or a font, from its folder,
/// under an address that is that Thing's alone, loads nothing from elsewhere, and asks through `topo.fetch`, which
/// goes to the addresses the Thing names; a live page is loaded from its address and stays on its host.
struct ThingPage: View {
    var thing: Thing
    /// Keeps what the page saved over the text it had read, and answers once it is known.
    var keep: ThingHost.Keep
    @State private var leaving: URL?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var question: ThingQuestion?
    @State private var detailsShown = false
    @State private var keysChanged = false
    @Environment(\.thingIsShown) private var isShown
    @Environment(\.openURL) private var openURL

    var body: some View {
        ThingWeb(thing: thing, attempt: attempt, keep: keep, leave: { leaving = $0 }, failed: { failure = $0 }, ask: { question = $0 })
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
            // One behind the chat asks once it is brought forward.
            .sheet(item: Binding { isShown ? question : nil } set: { if isShown { question = $0 } }) { ThingKeySheet(question: $0) }
            .sheet(isPresented: $detailsShown) {
                if keysChanged { (keysChanged, attempt) = (false, attempt + 1) }
            } content: {
                ThingDetails(thing: thing) { keysChanged = true }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Details", systemImage: "info.circle") { detailsShown = true }
                        .accessibilityIdentifier("thing-details")
                }
            }
    }
}

private struct ThingWeb: UIViewRepresentable {
    var thing: Thing
    var attempt: Int
    var keep: ThingHost.Keep
    var leave: (URL) -> Void
    var failed: (String?) -> Void
    var ask: (ThingQuestion?) -> Void

    func makeCoordinator() -> ThingHost { ThingHost(thing) }

    func makeUIView(context: Context) -> WKWebView {
        let host = context.coordinator
        let web = WKWebView(frame: .zero, configuration: host.configuration())
        web.navigationDelegate = host
        // A long press would load a link's page to show it, and a link off the page asks first.
        web.allowsLinkPreview = false
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        #if DEBUG
        web.isInspectable = true
        #endif
        host.web = web
        ThingHost.opened[thing.slug] = ThingHost.Opened(host: host)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        let host = context.coordinator
        host.keep = keep
        host.leave = leave
        host.failed = failed
        host.other = context.environment.thingRecords.file
        // A page loaded again ends its questions, which may be in the middle of this update.
        host.ask = { question in Task { ask(question) } }
        host.follow(thing, attempt: attempt)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: ThingHost) {
        web.stopLoading()
        if ThingHost.opened[coordinator.thing.slug]?.host === coordinator { ThingHost.opened[coordinator.thing.slug] = nil }
        coordinator.end()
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
    static let fetcher = "topoFetch"
    /// The most requests a page has out at once, those waiting on a key among them.
    static let together = 8

    typealias Keep = (_ text: String, _ read: String?, _ answer: @escaping (Memory.Kept) -> Void) -> Void

    /// Nothing off the Thing's own address: no request, frame, form or socket, nor what a playlist
    /// of its own names elsewhere.
    static let policy = "default-src 'none'; script-src \(scheme): 'unsafe-inline' 'unsafe-eval'; style-src \(scheme): 'unsafe-inline'; "
        + "img-src \(scheme): data: blob:; font-src \(scheme): data:; media-src \(scheme): data: blob:; connect-src \(scheme):; "
        + "frame-src 'none'; form-action 'none'; base-uri 'none'"

    /// What the policy does not name, a connection made ahead of a request it would refuse
    /// (`<link rel="preconnect">`), refused with every other address that is not the page's.
    static let wall = #"[{"trigger": {"url-filter": "^[a-z]+://"}, "action": {"type": "block"}}, "#
        + #"{"trigger": {"url-filter": "^\#(scheme)://"}, "action": {"type": "ignore-previous-rules"}}]"#
    private static var built: WKContentRuleList?

    private static func buildWall() async throws -> WKContentRuleList {
        if let built { return built }
        guard let list = try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: scheme, encodedContentRuleList: wall)
        else { throw CocoaError(.featureUnsupported) }
        built = list
        return list
    }

    /// `topo.load()` is what was saved, or null; `topo.save(value)` keeps a JSON value, and is done
    /// when it is in the file; and a `topo:data` event on the window carries a value that changed
    /// from outside the page. `topo.fetch` is `fetch`, sent by the app (`ThingFetch`).
    ///
    /// `read` is the text the page last had, by any of the three, and goes with each save: only the
    /// page knows which version it has seen. `topo:text` is how the app hands it one, and the page
    /// has seen it when a listener has looked at the event's `detail`; a page that has none is
    /// loaded again, or its next save would write over what it never took in, but once for the same
    /// text until it takes one in or a save of its own is kept: one that saves as it opens would be refused and
    /// loaded for ever. Text that is not JSON
    /// has been read all the same, or no save could ever put it right. A load that something
    /// overtook is made again.
    static let bridge = """
    (() => {
      let read = null, turn = 0, loads = 0, asks = 0, leaving = false;
      const key = 'topo:again';
      const parsed = (text) => text === null ? null : JSON.parse(text.replace(/^\\uFEFF/, ''));
      const settled = () => { if (!leaving) { try { sessionStorage.removeItem(key); } catch {} } };
      const again = (text) => {
        const mark = JSON.stringify([text]);
        try {
          if (sessionStorage.getItem(key) === mark) return;
          sessionStorage.setItem(key, mark);
        } catch { return; }
        leaving = true;
        location.reload();
      };
      window.addEventListener('topo:text', (event) => {
        const text = event.detail, before = loads;
        let value = null, taken = false;
        turn += 1;
        try { value = parsed(text); } catch { read = text; return; }
        const told = new CustomEvent('topo:data');
        Object.defineProperty(told, 'detail', {get: () => {
          if (!taken) { taken = true; read = text; settled(); }
          return value;
        }});
        window.dispatchEvent(told);
        if (!taken && loads === before) again(text);
      });
      window.topo = Object.freeze({
        load: async () => {
          let text, began;
          loads += 1;
          do {
            began = turn;
            const kept = await fetch('/data.json', {cache: 'no-store'});
            text = kept.ok ? new TextDecoder('utf-8', {ignoreBOM: true}).decode(await kept.arrayBuffer()) : null;
          } while (began !== turn);
          read = text;
          return parsed(text);
        },
        save: async (value) => {
          const text = JSON.stringify(value === undefined ? null : value), was = read;
          turn += 1;
          read = text;
          try {
            const kept = await window.webkit.messageHandlers.\(handler).postMessage({text, read: was});
            settled();
            return kept;
          } catch (error) {
            if (read === text) read = was;
            throw error;
          }
        },
        fetch: async (input, init) => {
          const asked = new Request(input, init), signal = asked.signal;
          signal.throwIfAborted();
          const body = ['GET', 'HEAD'].includes(asked.method) ? '' : new Uint8Array(await asked.arrayBuffer()).toBase64();
          signal.throwIfAborted();
          const app = window.webkit.messageHandlers.\(fetcher), id = performance.timeOrigin + ' ' + (asks += 1);
          let stop;
          const stopped = new Promise((_, refuse) => {
            stop = () => { app.postMessage({cancel: id}).catch(() => {}); refuse(signal.reason); };
            signal.addEventListener('abort', stop, {once: true});
          });
          let got;
          try {
            got = await Promise.race([stopped, app.postMessage({id, url: asked.url, method: asked.method, headers: Object.fromEntries(asked.headers), body})]);
          } finally { signal.removeEventListener('abort', stop); }
          return new Response([204, 205, 304].includes(got.status) ? null : Uint8Array.fromBase64(got.body), {status: got.status, headers: got.headers});
        }
      });
    })();
    """

    struct Opened { weak var host: ThingHost? }
    /// The pages in the person's view of the Things, for a picture of one (`ThingCamera`).
    static var opened: [String: Opened] = [:]
    var isPictured = false
    /// Drawn for the mind and not opened by the person, who is asked nothing.
    var isDrawing = false
    /// Loaded, with nothing it asked for still out.
    var isReady: Bool { shown && fetches.isEmpty && reading.isEmpty }

    private(set) var thing: Thing
    weak var web: WKWebView?
    var keep: Keep = { _, _, answer in answer(.gone) }
    var leave: (URL) -> Void = { _ in }
    var failed: (String?) -> Void = { _ in }
    /// Reads one of the Thing's files that is not text.
    var other: @MainActor @Sendable (_ name: String, _ slug: String) async -> Data? = { _, _ in nil }
    /// The page's requests waiting on such a read, those behind the ones being read, and how many are:
    /// each can be `Thing.otherBytes` in this process, and a page can ask for one again and again.
    private var reading: Set<ObjectIdentifier> = []
    private var behind: [(id: ObjectIdentifier, name: String, task: any WKURLSchemeTask, url: URL)] = []
    private var reads = 0
    static let readsTogether = 2
    /// Puts a question to the person, or takes away the one there.
    var ask: (ThingQuestion?) -> Void = { _ in }
    private let fetch: ThingFetch
    private var fetches: [String: Task<Void, Never>] = [:]
    /// Which load of the page the next request is of: a load's requests end with it.
    private var load = 0
    /// The question put, those behind it, and the addresses the person gave no key for since the
    /// Thing was opened, which it does not ask about again: a page that loads itself again, every
    /// minute it may be, does not bring a question back.
    private var questions: [ThingQuestion] = []
    private var declined: Set<ThingAddress> = []
    private var attempt: Int?
    private var walling: Task<Void, Never>?
    private var walled = false
    /// Whether the page has been drawn since it was last asked for, and when it last died.
    private var shown = false
    private var died: Date?
    /// What stood at the last refusal, none since a save was kept, and the hand waiting its second.
    private var refused: String??
    private var handing: Task<Void, Never>?

    private let session: ThingSession

    init(_ thing: Thing, session: ThingSession = .shared, fetch: ThingFetch = ThingFetch()) {
        self.thing = thing
        self.fetch = fetch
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
            configuration.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: Self.fetcher)
            configuration.userContentController.addUserScript(WKUserScript(source: Self.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true))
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
            declined = []
            open()
        } else if next.address == nil, next.files[Thing.data] != was.files[Thing.data] {
            hand(next.files[Thing.data])
        }
    }

    /// Loads the page's address; one of the memory's own only once the wall is up.
    private func open() {
        shown = false
        end()
        guard thing.address == nil, !walled else {
            if let home = Self.home(of: thing) { web?.load(URLRequest(url: home)) }
            return
        }
        guard walling == nil else { return }
        walling = Task { [weak self] in
            defer { self?.walling = nil }
            do {
                let wall = try await Self.buildWall()
                guard let self, let web = self.web else { return }
                web.configuration.userContentController.add(wall)
                self.walled = true
                self.open()
            } catch {
                self?.failed("It could not be closed off from the network, so it was not opened.")
            }
        }
    }

    /// Hands the page the text its `data.json` holds, or that there is none.
    /// Hands a refused page what stands. One refused again over the same text has not taken it in,
    /// and may be saving at each hand: it is handed that once a second and no faster. What the page
    /// had read says nothing here, since it is the refused text until the page hears of the refusal.
    private func handBack(_ current: String?) {
        let again = refused == .some(current)
        refused = .some(current)
        guard again else { return hand(current) }
        guard handing == nil else { return }
        handing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            handing = nil
            // A save kept since, or a change handed since, is newer to the page than this.
            let stands = thing.files[Thing.data]
            guard refused == .some(stands) else { return }
            hand(stands)
        }
    }

    private func hand(_ text: String?) {
        web?.callAsyncJavaScript("window.dispatchEvent(new CustomEvent('topo:text', {detail: text}))",
                                 arguments: ["text": text ?? NSNull()], in: nil, in: .page)
    }

    // MARK: Its files

    /// The file a request is for: the Thing's own, at its own address, and nothing else.
    static func file(for url: URL, of thing: Thing) -> (name: String, text: String)? {
        name(for: url, of: thing).flatMap { name in thing.files[name].map { (name, $0) } }
    }

    private static func name(for url: URL, of thing: Thing) -> String? {
        guard url.scheme == scheme, url.host() == thing.slug else { return nil }
        let path = url.path(percentEncoded: false)
        return path.isEmpty || path == "/" ? Thing.page : String(path.dropFirst())
    }

    static func type(of name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html"
        case "css": "text/css"
        case "js", "mjs": "text/javascript"
        case "json": "application/json"
        case "svg": "image/svg+xml"
        case "wasm": "application/wasm"
        case "woff2": "font/woff2"
        case let other: UTType(filenameExtension: other)?.preferredMIMEType ?? "text/plain"
        }
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url else { return task.didFailWithError(URLError(.badURL)) }
        if let file = Self.file(for: url, of: thing) {
            return serve(Data(file.text.utf8), as: Self.type(of: file.name) + "; charset=utf-8", to: task, at: url)
        }
        guard let name = Self.name(for: url, of: thing), thing.others[name] != nil else { return serve(nil, as: "text/plain", to: task, at: url) }
        reading.insert(ObjectIdentifier(task))
        behind.append((ObjectIdentifier(task), name, task, url))
        readNext()
    }

    private func readNext() {
        while reads < Self.readsTogether, !behind.isEmpty {
            let next = behind.removeFirst(), slug = thing.slug, other = other
            reads += 1
            Task { [weak self] in
                let data = await other(next.name, slug)
                guard let self else { return }
                reads -= 1
                // One the page has let go of may not be answered.
                if reading.remove(next.id) != nil { serve(data, as: Self.type(of: next.name), to: next.task, at: next.url) }
                readNext()
            }
        }
    }

    private func serve(_ data: Data?, as type: String, to task: any WKURLSchemeTask, at url: URL) {
        // A player asks how long a sound is before it plays it.
        let headers = ["Content-Type": type, "Content-Length": "\(data?.count ?? 0)", "Content-Security-Policy": Self.policy, "X-DNS-Prefetch-Control": "off", "Cache-Control": "no-store"]
        guard let response = HTTPURLResponse(url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return task.didFailWithError(URLError(.badServerResponse)) }
        task.didReceive(response)
        task.didReceive(data ?? Data())
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        reading.remove(ObjectIdentifier(task))
        behind.removeAll { $0.id == ObjectIdentifier(task) }
    }

    // MARK: Where it may go

    enum Way: Equatable { case stay, ask, refuse }

    /// A page of the memory's own stays at its own address; a live one stays on its host, whose
    /// frames are its own business. A link the person follows off either is asked about.
    static func way(to url: URL, of thing: Thing, mainFrame: Bool, link: Bool) -> Way {
        if let address = thing.address {
            if !mainFrame { return .stay }
            if url.scheme?.lowercased() == "https", url.host()?.lowercased() == address.host()?.lowercased(), url.port ?? 443 == address.port ?? 443 { return .stay }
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
        case .stay:
            guard action.targetFrame == nil else { return .allow }
            webView.load(action.request)
        case .ask: leave(url)
        case .refuse:
            // An address that only sends on to another host would be a blank page.
            if main, !shown, let host = url.host(), thing.address != nil {
                failed("It goes on to \(host), which is not the address this Thing names.")
            }
        }
        return .cancel
    }

    /// A page that loads itself again leaves what it had asked for behind.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { end() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        shown = true
        failed(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        let error = error as NSError
        // A load another one replaced, or one this refused, is no failure of the page's.
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain" && error.code == 102 { return }
        failed(error.localizedDescription)
    }

    /// A page that dies is loaded again, once: one that dies on loading would do it for ever, and
    /// the Thing left open is opened by every launch.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        defer { died = Date() }
        if let died, Date().timeIntervalSince(died) < 60 {
            end()
            return failed("It keeps stopping.")
        }
        open()
    }

    // MARK: What it may keep

    /// Why a value cannot be kept, or nil.
    static func refusal(of text: String) -> String? {
        if text.utf8.count > Thing.dataBytes { return "that is over the \(Thing.dataBytes / 1024) KB a Thing may keep" }
        if (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) == nil { return "that is not JSON" }
        return nil
    }

    /// Taken with a reply handler and not as an `async` method, which would start each on a thread
    /// of its own and could swap two quick saves.
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        let origin = message.frameInfo.securityOrigin
        guard message.frameInfo.isMainFrame, origin.protocol == Self.scheme, origin.host == thing.slug,
              let body = message.body as? [String: Any] else { return replyHandler(nil, "not this Thing's page") }
        if message.name == Self.fetcher { return send(body, answer: replyHandler) }
        guard let text = body["text"] as? String else { return replyHandler(nil, "that is no value") }
        if let refusal = Self.refusal(of: text) { return replyHandler(nil, refusal) }
        // The page has this already, and a load straight after is served it.
        thing.files[Thing.data] = text
        keep(text, body["read"] as? String) { [weak self] kept in
            switch kept {
            case .kept:
                self?.refused = .none
                replyHandler(true, nil)
            case .gone: replyHandler(nil, "this Thing is not in the memory")
            case .stands(let current):
                self?.thing.files[Thing.data] = current
                self?.handBack(current)
                replyHandler(nil, "what was saved has changed since this page read it; topo:data has it as it is now")
            }
        }
    }

    // MARK: What it may ask

    private func send(_ body: [String: Any], answer: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        if let gone = body["cancel"] as? String {
            fetches["\(load) \(gone)"]?.cancel()
            return answer(true, nil)
        }
        guard fetches.count < Self.together else { return answer(nil, "too many requests at once; wait for some to answer") }
        guard let asked = ThingAsk(body) else { return answer(nil, "that is no request topo.fetch can send") }
        // The page's own name for it, by which it calls it off.
        let id = "\(load) \(body["id"] as? String ?? UUID().uuidString)"
        guard fetches[id] == nil else { return answer(nil, "that is no request topo.fetch can send") }
        fetches[id] = Task { [weak self, fetch] in
            defer { self?.fetches[id] = nil }
            do {
                guard let thing = self?.thing else { return answer(nil, "this Thing has gone") }
                let got = try await fetch.answer(asked, for: { self?.thing ?? Thing(slug: "", title: "", symbol: "", files: [:]) },
                                                 ask: { try await self?.key(for: $0, of: thing) })
                answer(["status": got.status, "headers": got.headers, "body": got.body.base64EncodedString()], nil)
            } catch let refusal as ThingRefusal {
                answer(nil, refusal.words)
            } catch {
                answer(nil, "it was not sent")
            }
        }
    }

    /// The key the person gives for an address that has none, once for all that wait on it. One in
    /// 1Password is looked up first, so what they are asked has its names and is there to be read.
    private func key(for reach: ThingReach, of thing: Thing) async throws -> String? {
        guard !Task.isCancelled, !declined.contains(reach.address) else { return nil }
        guard !isDrawing else { throw ThingRefusal(words: "the person has not given or allowed the key for \(reach.address.host) yet; they are asked when they open this Thing") }
        var names: ThingSecrets.Named?
        if let item = reach.key?.item, !questions.contains(where: { $0.reach == reach }) {
            names = try await fetch.secrets.names(of: item)
            // Another request may have been answered in the meantime.
            if let kept = try? fetch.keys.kept(for: reach, of: thing.slug) { return kept }
            guard !Task.isCancelled, !declined.contains(reach.address) else { return nil }
        }
        let question = question(for: reach, of: thing, names: names), id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { question.wait($0, as: id) }
        } onCancel: {
            Task { @MainActor in question.leave(id) }
        }
    }

    /// The one standing for `reach`, or a new one behind those there.
    private func question(for reach: ThingReach, of thing: Thing, names: ThingSecrets.Named?) -> ThingQuestion {
        if let standing = questions.first(where: { $0.reach == reach }) { return standing }
        let question = ThingQuestion(slug: thing.slug, title: thing.title, reach: reach, names: names, keys: fetch.keys)
        question.ended = { [weak self, weak question] given in
            guard let self, let question else { return }
            if given == nil { declined.insert(reach.address) }
            questions.removeAll { $0 === question }
            ask(questions.first)
        }
        questions.append(question)
        if questions.count == 1 { ask(question) }
        return question
    }

    /// Ends what the page as it was had asked for.
    func end() {
        fetches.values.forEach { $0.cancel() }
        // The next load's have places of their own, and may have the same names.
        fetches = [:]
        load += 1
        let kept = declined
        questions.forEach { $0.answer(nil) }
        // Ended is not declined.
        declined = kept
    }
}
#endif
