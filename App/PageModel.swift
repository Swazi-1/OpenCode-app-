import Observation
import SwiftUI
import WebKit

/// Owns the web page: login, loading, reconnecting, files, links and pop-ups.
@MainActor
@Observable
final class PageModel: NSObject {
    enum State: Equatable { case connecting, ready, failed(String) }
    struct Shared: Identifiable { let id = UUID(); let url: URL }

    private(set) var state = State.connecting
    private(set) var online = true
    private(set) var current: URL?
    private(set) var color: UIColor?
    private(set) var scheme: ColorScheme?
    var shared: Shared?
    /// The last look, on top of the page until the page is drawn.
    private(set) var picture: UIImage?

    @ObservationIgnored var server: Server?
    @ObservationIgnored private var job: Task<Void, Never>?
    /// While the first check runs. A page that is already loading waits for its answer.
    @ObservationIgnored private var checking = false
    /// The server refused the login. Nothing is tried again by itself until the user does something.
    @ObservationIgnored private var refused = false
    @ObservationIgnored private var crashes: [Date] = []
    @ObservationIgnored private var downloads: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var colorWatch: NSKeyValueObservation?

    @ObservationIgnored private(set) lazy var web: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.userContentController.addUserScript(WKUserScript(source: Self.clipboardScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        config.userContentController.addScriptMessageHandler(ClipboardBridge(owner: self), contentWorld: .page, name: "clipboard")
        config.userContentController.addUserScript(WKUserScript(source: Self.selectionScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.bounces = false
        // The page keeps itself clear of the notch and the home bar.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        colorWatch = web.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] web, _ in
            MainActor.assumeIsolated { self?.take(web.underPageBackgroundColor) }
        }
        return web
    }()

    /// Whether the page can draw with the graphics chip. nil until known.
    private(set) var fast: Bool?

    /// Connected through the encrypted address.
    var secure: Bool { current != nil && current == pass?.url }

    private var pass: OutsidePass? { Keychain.outside }

    private var login: Login? {
        guard let server, let password = Keychain.password else { return nil }
        return Login(username: server.username, password: password)
    }

    // MARK: The last look

    /// Once, when the app starts.
    func showLastLook() {
        guard web.url == nil, let last = LastLook.picture else { return }
        picture = last
        if let color = LastLook.color { take(color) }
        Task {
            // Gone as soon as the page is drawn, and never in the way for long.
            let script = "return !!document.querySelector('[aria-label=\"Claude look\"]') && !document.querySelector('#claude-cover')"
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(100))
                if case .failed = state { break }
                // The page asks something, for example to enable a plugin: that must be seen.
                let asks = "return !!document.querySelector('[role=dialog],[role=alertdialog]')"
                if state == .ready, await says(script) { break }
                if state == .ready, await says(asks) { break }
            }
            // The greeting and the chat come a moment after the colours.
            try? await Task.sleep(for: .milliseconds(250))
            picture = nil
        }
    }

    private func says(_ script: String) async -> Bool {
        (try? await web.callAsyncJavaScript(script, contentWorld: .page) as? Bool) ?? false
    }

    /// When the app is left.
    func saveLook() {
        guard state == .ready, picture == nil, !checking, web.window != nil, web.bounds.width > 0 else { return }
        let image = UIGraphicsImageRenderer(bounds: web.bounds).image { _ in
            _ = web.drawHierarchy(in: web.bounds, afterScreenUpdates: false)
        }
        LastLook.save(image, page: web.url, color: color)
    }

    // MARK: Connecting

    func connect() {
        job?.cancel()
        job = Task {
            guard let server, let login else {
                state = .failed("The saved password is missing. Choose Change server and type it again.")
                return
            }
            state = .connecting
            refused = false
            checking = true
            defer { if !Task.isCancelled { checking = false } }
            do {
                let early = await loadEarly()
                let found = try await Connection.open(server, login: login, pass: pass)
                if let early, found.url == current, found.cookies.first(where: { $0.name == Self.loginCookie })?.value == early, !earlyFailed {
                    online = true
                } else {
                    await show(found)
                }
                // Get the outside key if there is none yet, or a changed outside address.
                if found.url == server.home, let new = await Connection.pair(server.home, login: login, old: pass, name: UIDevice.current.model), new != pass {
                    Keychain.outside = new
                }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func fail(_ error: any Error) {
        checking = false
        online = false
        state = .failed(error.localizedDescription)
        let problem = error as? ConnectError
        refused = problem?.needsUser ?? false
        // OpenCode is restarting: open it as soon as it is back.
        if problem == .serverDown { keepTrying(from: nil) }
    }

    private static let loginCookie = "oc_webui"
    @ObservationIgnored private var earlyFailed = false

    /// Opens the encrypted page at once with the login from last time, while the server is still being
    /// checked. Gives that login back, or nil if there is none yet.
    private func loadEarly() async -> String? {
        earlyFailed = false
        guard let url = pass?.url, let host = url.host() else { return nil }
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies().filter { $0.domain == host }
        guard !Task.isCancelled, cookies.contains(where: { $0.name == "__Host-oc_device" && $0.value == pass?.key }),
              let login = cookies.first(where: { $0.name == Self.loginCookie }) else { return nil }
        // After a fresh start, go back to the page that the saved picture shows.
        let last = LastLook.page
        let target = web.url == nil && last?.host() == host ? Address.move(last, from: url, to: url) : Address.move(web.url, from: current, to: url)
        current = url
        web.load(URLRequest(url: target))
        return login.value
    }

    /// After a network change or on return to the app. Leaves the page alone while its address still works.
    func recheck() {
        guard state != .connecting, !checking, !refused else { return }
        guard state == .ready, let old = current else { return connect() }
        keepTrying(from: old)
    }

    /// Until the server answers. `old` is the address of the page that stays open meanwhile, if any.
    private func keepTrying(from old: URL?) {
        job?.cancel()
        job = Task {
            guard let server, let login else { return }
            if old == nil { try? await Task.sleep(for: .seconds(2)) }
            var pause = 1.0, tries = 0
            while !Task.isCancelled {
                // A short gap in the network is no reason to move an encrypted page to the slow home address.
                let homeToo = old == nil || old != pass?.url || tries >= 3
                tries += 1
                do {
                    let found = try await Connection.open(server, login: login, pass: pass, current: old, homeToo: homeToo)
                    if found.url == old { online = true } else { await show(found) }
                    return
                } catch let error as ConnectError where error.needsUser {
                    // The password was changed. Asking on would only get this phone blocked.
                    if !Task.isCancelled { fail(error) }
                    return
                } catch {}
                if Task.isCancelled { return }
                online = false
                try? await Task.sleep(for: .seconds(pause))
                pause = min(pause * 2, 30)
            }
        }
    }

    private func show(_ found: Connected) async {
        let cookies = web.configuration.websiteDataStore.httpCookieStore
        for cookie in found.cookies { await cookies.setCookie(cookie) }
        if found.url == pass?.url, let host = found.url.host(), let cookie = HTTPCookie(properties: [
            .name: "__Host-oc_device", .value: pass?.key ?? "", .domain: host, .path: "/", .secure: true,
            .expires: Date(timeIntervalSinceNow: 31_536_000), HTTPCookiePropertyKey("HttpOnly"): true, .sameSitePolicy: HTTPCookieStringPolicy.sameSiteStrict,
        ]) { await cookies.setCookie(cookie) }
        guard !Task.isCancelled else { return }
        let target = Address.move(web.url, from: current, to: found.url)
        current = found.url
        online = true
        web.load(URLRequest(url: target))
    }

    static func clearLogin() async {
        LastLook.forget()
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: [WKWebsiteDataTypeCookies], modifiedSince: .distantPast)
    }

    private func take(_ new: UIColor?) {
        guard let new else { return }
        var white: CGFloat = 0, alpha: CGFloat = 0
        guard new.getWhite(&white, alpha: &alpha), alpha > 0.9 else { return }
        color = new
        scheme = white < 0.5 ? .dark : .light
    }

    fileprivate func isOurs(_ origin: WKSecurityOrigin) -> Bool {
        guard let current else { return false }
        let port = current.port ?? (current.scheme == "https" ? 443 : 80)
        let other = origin.port == 0 ? (origin.protocol == "https" ? 443 : 80) : origin.port
        return origin.host == current.host() && origin.protocol == current.scheme && port == other
    }

    private func isOurs(_ url: URL) -> Bool {
        url.host() == current?.host() && url.port == current?.port && url.scheme == current?.scheme
    }

    // MARK: Text selection

    /// The page draws its own text and lays invisible text over it for VoiceOver. A long press would
    /// select that hidden layer across the whole screen. Fields you type in stay selectable.
    static let selectionScript = """
    (() => {
      const style = document.createElement("style");
      style.textContent = "* { -webkit-user-select: none !important; -webkit-touch-callout: none !important; }"
        + " input, textarea, [contenteditable], [contenteditable] * { -webkit-user-select: text !important; }";
      (document.head || document.documentElement).append(style);
    })();
    """

    // MARK: Clipboard

    /// Safari hides the clipboard from http pages, which would break the copy buttons at home.
    static let clipboardScript = """
    (() => {
      if (navigator.clipboard) return;
      const send = (m) => window.webkit.messageHandlers.clipboard.postMessage(m);
      const clipboard = {
        writeText: async (text) => { await send({ kind: "copy", text: String(text) }); },
        readText: async () => (await send({ kind: "paste" })) || "",
        write: async (items) => {
          for (const item of items) {
            if (!item.types.includes("text/plain")) continue;
            return clipboard.writeText(await (await item.getType("text/plain")).text());
          }
          throw new DOMException("Only text can be copied", "NotAllowedError");
        },
      };
      Object.defineProperty(navigator, "clipboard", { value: clipboard, configurable: true });
    })();
    """
}

/// Separate object, because the web view keeps a strong hold on its message handlers.
private final class ClipboardBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: PageModel?
    init(owner: PageModel) { self.owner = owner }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let owner, message.frameInfo.isMainFrame, owner.isOurs(message.frameInfo.securityOrigin),
              let body = message.body as? [String: Any] else { return replyHandler(nil, "Not allowed") }
        switch body["kind"] as? String {
        case "copy":
            UIPasteboard.general.string = body["text"] as? String ?? ""
            replyHandler(true, nil)
        case "paste": replyHandler(UIPasteboard.general.string ?? "", nil)
        default: replyHandler(nil, "Unknown request")
        }
    }
}

// MARK: - Loading, links and files

extension PageModel: WKNavigationDelegate, WKDownloadDelegate {
    /// The page has its own loading outline, so show it as soon as it is there.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { state = .ready }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        state = .ready
        Task {
            let script = "try { return !!(await navigator.gpu?.requestAdapter()) } catch { return false }"
            fast = try? await webView.callAsyncJavaScript(script, contentWorld: .page) as? Bool
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        // A newer load replaced this one, or it became a download.
        if code == NSURLErrorCancelled || code == 102 { return }
        // The check that is still running decides where to go instead.
        if checking {
            earlyFailed = true
            return
        }
        online = false
        state = .failed(error.localizedDescription)
    }

    /// iOS stopped the page, usually to free memory. Load it again, but not forever.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        crashes = crashes.filter { $0.timeIntervalSinceNow > -60 } + [Date()]
        if crashes.count > 3 {
            state = .failed("The page keeps running out of memory. Close other apps and try again.")
        } else {
            connect()
        }
    }

    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPBasic else { return (.performDefaultHandling, nil) }
        // The password only ever goes to the saved server, and only once per request.
        let port = current?.port ?? (current?.scheme == "https" ? 443 : 80)
        guard let login, challenge.previousFailureCount == 0, space.host == current?.host(), space.port == port,
              space.protocol == current?.scheme else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(user: login.username, password: login.password, persistence: .forSession))
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.shouldPerformDownload { return .download }
        guard let url = action.request.url else { return .cancel }
        guard action.targetFrame?.isMainFrame == true, ["http", "https", "mailto", "tel"].contains(url.scheme ?? ""), !isOurs(url) else { return .allow }
        await UIApplication.shared.open(url)
        return .cancel
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        // "Service Unavailable" during a restart is not the page.
        if response.isForMainFrame, let http = response.response as? HTTPURLResponse, http.statusCode >= 500 {
            if checking { earlyFailed = true } else { fail(ConnectError.serverDown) }
            return .cancel
        }
        return response.canShowMIMEType ? .allow : .download
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: (suggestedFilename as NSString).lastPathComponent)
        downloads[ObjectIdentifier(download)] = file
        return file
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let file = downloads.removeValue(forKey: ObjectIdentifier(download)) { shared = Shared(url: file) }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads.removeValue(forKey: ObjectIdentifier(download))
        Task { _ = await ask("Download failed", error.localizedDescription, cancel: false) }
    }
}

// MARK: - Pop-ups, camera and microphone

extension PageModel: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") { UIApplication.shared.open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        // iOS itself still asks before the first use.
        isOurs(origin) ? .grant : .deny
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        _ = await ask("OpenCode", message, cancel: false)
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await ask("OpenCode", message, cancel: true) != nil
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        await ask("OpenCode", prompt, cancel: true, field: defaultText ?? "")
    }

    /// nil means cancelled.
    private func ask(_ title: String, _ message: String, cancel: Bool, field: String? = nil) async -> String? {
        var top = web.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let top else { return nil }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            if let field { alert.addTextField { $0.text = field } }
            if cancel { alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) }) }
            alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak alert] _ in done.resume(returning: alert?.textFields?.first?.text ?? "") })
            top.present(alert, animated: true)
        }
    }
}

struct PageView: UIViewRepresentable {
    let model: PageModel
    func makeUIView(context: Context) -> WKWebView { model.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
