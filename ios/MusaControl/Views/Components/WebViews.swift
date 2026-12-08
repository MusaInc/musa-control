import SwiftUI
import WebKit

/// Gives a WKWebView the gateway's short-lived web-session cookie so pages
/// served under /control (noVNC host, static builds) are authorised.
@MainActor
enum WebSessionCookie {
    private static var issuedAt: Date?
    static func install(client: GatewayClient, into store: WKHTTPCookieStore) async throws {
        if let t = issuedAt, Date().timeIntervalSince(t) < 6 * 3600 { return }
        let s = try await client.send("POST", "/api/web-session", [:], as: WebSession.self)
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: s.cookie.name, .value: s.cookie.value, .domain: client.host, .path: s.cookie.path,
            .expires: Date().addingTimeInterval(s.cookie.maxAge),
        ]
        // Secure everywhere except an SSH machine's loopback tunnel (plain
        // http://127.0.0.1, already inside the encrypted SSH connection).
        if s.cookie.secure ?? true { props[.secure] = "TRUE" }
        props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        if let c = HTTPCookie(properties: props) { await store.setCookie(c) }
        issuedAt = Date()
    }
    static func reset() { issuedAt = nil }
}

// MARK: - Live previews

/// Serves mcpreview://<port>/<path> from the gateway's authenticated proxy to
/// a project's local dev server, so absolute asset paths keep working.
final class PreviewSchemeHandler: NSObject, WKURLSchemeHandler {
    let client: GatewayClient
    private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    var onConsole: ((String) -> Void)?
    let owner: String?
    init(client: GatewayClient, owner: String? = nil) { self.client = client; self.owner = owner }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let port = url.host else { task.didFailWithError(URLError(.badURL)); return }
        let path = url.path.isEmpty ? "/" : url.path
        let prefix = owner.map { "/api/agents/" + $0.pathSegment } ?? "/api"
        var req = client.request(task.request.httpMethod ?? "GET", "\(prefix)/proxy/\(port)\(path.hasPrefix("/") ? path : "/" + path)", timeout: 60)
        if let q = url.query, let u = req.url, var c = URLComponents(url: u, resolvingAgainstBaseURL: false) { c.percentEncodedQuery = q; req.url = c.url }
        req.httpBody = task.request.httpBody
        for (k, v) in task.request.allHTTPHeaderFields ?? [:] where !["Authorization", "Host"].contains(k) { req.setValue(v, forHTTPHeaderField: k) }
        let key = ObjectIdentifier(task)
        tasks[key] = Task {
            do {
                let (data, http) = try await client.transport.send(req)
                var headers = http.allHeaderFields as? [String: String] ?? [:]
                headers.removeValue(forKey: "Content-Encoding"); headers.removeValue(forKey: "content-encoding")
                headers["Content-Length"] = String(data.count)
                let resp = HTTPURLResponse(url: url, statusCode: http.statusCode, httpVersion: "HTTP/1.1", headerFields: headers)!
                await MainActor.run {
                    guard self.tasks[key] != nil else { return }
                    task.didReceive(resp); task.didReceive(data); task.didFinish()
                    self.tasks[key] = nil
                }
            } catch {
                await MainActor.run { if self.tasks[key] != nil { task.didFailWithError(error); self.tasks[key] = nil } }
            }
        }
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) { tasks[ObjectIdentifier(task)]?.cancel(); tasks[ObjectIdentifier(task)] = nil }
}

@MainActor
@Observable
final class PreviewController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var console: [String] = []
    var loading = false
    var canGoBack = false
    var canGoForward = false
    var title = ""
    var currentURL: URL?
    var error: String?
    @ObservationIgnored weak var webView: WKWebView?

    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        if let s = message.body as? String { console.append(s); if console.count > 300 { console.removeFirst(console.count - 300) } }
    }
    func reload() { webView?.reload() }
    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) { loading = true; error = nil }
    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        currentURL = w.url
        canGoBack = w.canGoBack; canGoForward = w.canGoForward
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        loading = false; title = w.title ?? ""; currentURL = w.url
        canGoBack = w.canGoBack; canGoForward = w.canGoForward
    }
    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { loading = false; error = e.localizedDescription }
    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loading = false; error = e.localizedDescription }

    func snapshot() async -> UIImage? {
        guard let w = webView else { return nil }
        return try? await w.takeSnapshot(configuration: nil)
    }
}

struct PreviewWebView: UIViewRepresentable {
    @Environment(AppModel.self) private var app
    let url: URL
    let controller: PreviewController
    var needsCookie = false

    static let consoleHook = """
    (function(){ const send = (lvl, args) => { try { window.webkit.messageHandlers.console.postMessage(lvl + ': ' + Array.from(args).map(a => { try { return typeof a === 'string' ? a : JSON.stringify(a) } catch { return String(a) } }).join(' ')) } catch(e){} };
      for (const l of ['log','warn','error','info']) { const o = console[l]; console[l] = function(){ send(l, arguments); o.apply(console, arguments) } }
      window.addEventListener('error', e => send('error', [e.message + ' @ ' + (e.filename||'') + ':' + (e.lineno||'')]));
      window.addEventListener('unhandledrejection', e => send('error', ['Unhandled rejection: ' + (e.reason && e.reason.message || e.reason)])); })();
    """

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(PreviewSchemeHandler(client: app.client), forURLScheme: "mcpreview")
        cfg.userContentController.add(controller, name: "console")
        cfg.userContentController.addUserScript(WKUserScript(source: Self.consoleHook, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.navigationDelegate = controller
        w.isInspectable = true
        w.allowsBackForwardNavigationGestures = true
        controller.webView = w
        load(w)
        return w
    }
    func load(_ w: WKWebView) {
        if needsCookie {
            Task { try? await WebSessionCookie.install(client: app.client, into: w.configuration.websiteDataStore.httpCookieStore); w.load(URLRequest(url: url)) }
        } else { w.load(URLRequest(url: url)) }
    }
    func updateUIView(_ w: WKWebView, context: Context) {
        if w.url?.absoluteString.hasPrefix(url.absoluteString) != true && !controller.loading { load(w) }
    }
    static func dismantleUIView(_ w: WKWebView, coordinator: ()) { w.configuration.userContentController.removeScriptMessageHandler(forName: "console") }
}
