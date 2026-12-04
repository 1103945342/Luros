import Foundation
import LurosCore
import LurosProtocol
import UIKit
import WebKit

/// Serves sibling static assets (`.js`, `.css`, images, fonts) for multi-file plugin UIs
/// over `luros-plugin://` using pure `URLResponse` so sandboxed iOS 17+ `WebContent`
/// processes never need direct `file://` read permissions outside the app container.
private final class PluginPanelSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "luros-plugin"

    private let rootURL: URL
    private let canonicalRootPath: String

    init(rootURL: URL) {
        self.rootURL = rootURL
        if let resolved = Self.realpathString(rootURL.path) {
            self.canonicalRootPath = resolved
        } else {
            self.canonicalRootPath = rootURL.standardizedFileURL.path
        }
        super.init()
    }

    func webView(_: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        var relPath = url.path
        while relPath.hasPrefix("/") {
            relPath.removeFirst()
        }
        if relPath.isEmpty {
            relPath = "ui/index.html"
        }

        let candidate = rootURL.appendingPathComponent(relPath)
        guard let resolved = Self.realpathString(candidate.path),
              resolved == canonicalRootPath || resolved.hasPrefix(canonicalRootPath + "/"),
              let data = try? Data(contentsOf: URL(fileURLWithPath: resolved))
        else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }

        let (mime, encoding) = Self.mimeAndEncoding(for: URL(fileURLWithPath: resolved).pathExtension.lowercased())
        let response = URLResponse(
            url: url,
            mimeType: mime,
            expectedContentLength: data.count,
            textEncodingName: encoding
        )
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_: WKWebView, stop _: WKURLSchemeTask) {}

    private static func realpathString(_ path: String) -> String? {
        guard !path.contains("\0"), let ptr = realpath(path, nil) else { return nil }
        defer { free(ptr) }
        return String(cString: ptr)
    }

    private static func mimeAndEncoding(for ext: String) -> (String, String?) {
        switch ext {
        case "html", "htm": return ("text/html", "utf-8")
        case "js", "mjs": return ("application/javascript", "utf-8")
        case "css": return ("text/css", "utf-8")
        case "json": return ("application/json", "utf-8")
        case "svg": return ("image/svg+xml", "utf-8")
        case "png": return ("image/png", nil)
        case "jpg", "jpeg": return ("image/jpeg", nil)
        case "gif": return ("image/gif", nil)
        case "webp": return ("image/webp", nil)
        case "woff2": return ("font/woff2", nil)
        case "woff": return ("font/woff", nil)
        case "ttf": return ("font/ttf", nil)
        default: return ("application/octet-stream", nil)
        }
    }
}

/// Sandboxed `WKWebView` host for a plugin's standalone UI panel (`ui/index.html`).
/// Exposes `window.luros.invoke(method, payload)` and theme CSS variables to the page.
final class PluginWebPanelController: UIViewController, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    private let record: InstalledPluginRecord
    private let panelEntry: String
    private let onSendPrompt: ((String) -> Void)?
    private var webView: WKWebView!
    private var eventObserverToken: UUID?
    private var terminationRetries = 0
    private var showingErrorPage = false
    /// When the last load was asked for, so a dead content process cannot be
    /// reloaded in a tight loop: WebKit relaunches it on every load, and each
    /// launch that fails would otherwise come straight back here.
    private var lastLoadAt = Date.distantPast
    /// Set once a page has actually rendered, which tells a page that failed
    /// from a content process that never started.
    private var hasRenderedContent = false

    init(
        record: InstalledPluginRecord,
        entry: String? = nil,
        onSendPrompt: ((String) -> Void)? = nil
    ) {
        self.record = record
        self.panelEntry = entry ?? record.manifest.ui?.entry ?? "ui/index.html"
        self.onSendPrompt = onSendPrompt
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        if let token = eventObserverToken {
            PluginRuntimeEngine.shared.removeUIEventObserver(token)
        }
        webView?.configuration.userContentController.removeScriptMessageHandler(forName: "lurosPlugin")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = record.manifest.localizedName()
        view.backgroundColor = .systemBackground

        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(
                image: UIImage(systemName: "arrow.clockwise"),
                style: .plain,
                target: self,
                action: #selector(reloadPluginAndPage)
            ).then { $0.accessibilityLabel = String(localized: "Reload Plugin") },
            UIBarButtonItem(
                image: UIImage(systemName: "doc.text.magnifyingglass"),
                style: .plain,
                target: self,
                action: #selector(openLogs)
            ).then { $0.accessibilityLabel = String(localized: "Plugin Logs") },
        ]

        let controller = WKUserContentController()
        controller.addScriptMessageHandler(self, contentWorld: .page, name: "lurosPlugin")
        controller.addUserScript(WKUserScript(
            source: Self.bridgeScript(
                pluginID: record.manifest.id,
                pluginName: record.manifest.localizedName(),
                version: record.manifest.version,
                dark: traitCollection.userInterfaceStyle == .dark
            ),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.setURLSchemeHandler(
            PluginPanelSchemeHandler(rootURL: record.directory),
            forURLScheme: PluginPanelSchemeHandler.scheme
        )

        let initialBounds = view.bounds.width > 0 && view.bounds.height > 0
            ? view.bounds
            : UIScreen.main.bounds
        webView = WKWebView(frame: initialBounds, configuration: config)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground
        webView.navigationDelegate = self
        view.addSubview(webView)

        eventObserverToken = PluginRuntimeEngine.shared.addUIEventObserver { [weak self] pluginID, _, payload in
            guard let self, pluginID == self.record.manifest.id else { return }
            let encoded = (try? String(decoding: JSONEncoder().encode(payload), as: UTF8.self)) ?? "null"
            Task { @MainActor [weak self] in
                self?.webView?.evaluateJavaScript("window.__lurosEmitEvent && window.__lurosEmitEvent(\(encoded));")
            }
        }

        loadPanel()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if webView.frame != view.bounds, view.bounds.width > 0, view.bounds.height > 0 {
            webView.frame = view.bounds
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        webView?.evaluateJavaScript("window.__lurosApplyTheme && window.__lurosApplyTheme(\(isDark ? "true" : "false"));")
    }

    private func loadPanel() {
        showingErrorPage = false
        lastLoadAt = Date()
        let cleanEntry = panelEntry.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let entryURL = record.directory.appendingPathComponent(cleanEntry)
        guard FileManager.default.fileExists(atPath: entryURL.path) else {
            renderErrorPage(message: "UI entry file not found: \(panelEntry)")
            return
        }
        guard let rawHTML = try? String(contentsOf: entryURL, encoding: .utf8) else {
            renderErrorPage(message: "Unable to read UI entry: \(panelEntry)")
            return
        }

        let entryDir = entryURL.deletingLastPathComponent()
        let siblingFiles = (try? FileManager.default.contentsOfDirectory(atPath: entryDir.path)) ?? []
        let hasSiblingAssets = siblingFiles.contains { name in
            name != entryURL.lastPathComponent && !name.hasPrefix(".")
        }

        var baseURL: URL?
        if hasSiblingAssets {
            let relDir = (cleanEntry as NSString).deletingLastPathComponent
            var comps = URLComponents()
            comps.scheme = PluginPanelSchemeHandler.scheme
            comps.host = "plugin"
            comps.path = relDir.isEmpty ? "/" : "/\(relDir)/"
            baseURL = comps.url
        }

        let html = Self.injectThemeStyle(into: rawHTML, dark: traitCollection.userInterfaceStyle == .dark)
        webView.loadHTMLString(html, baseURL: baseURL)
    }

    /// A failure the page cannot show, because there is nothing to show it in.
    /// A content process that never started fails every `loadHTMLString` the
    /// same way — WebKit logs `Invalid connection identifier` and the reload
    /// starts another launch — so the second page would be as blank as the
    /// first while each attempt costs a process launch. Told natively then.
    private func renderErrorPage(message: String) {
        guard !showingErrorPage else { return }
        showingErrorPage = true
        guard hasRenderedContent else {
            showNativeFailure(message)
            return
        }
        let fallback = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>
        <body style="font-family:-apple-system;padding:24px;background:var(--luros-bg,#f4f5f7);color:var(--luros-fg,#141519);">
        <h3>\(Self.escapeHTML(record.manifest.localizedName()))</h3>
        <p style="opacity:0.75;word-break:break-word;">\(Self.escapeHTML(message))</p>
        </body></html>
        """
        webView.loadHTMLString(fallback, baseURL: nil)
    }

    private var nativeFailureLabel: UILabel?

    /// The panel's report when there is no web view to draw it: hiding the
    /// view and labelling the page keeps the reason on screen and stops the
    /// loading.
    private func showNativeFailure(_ message: String) {
        webView.isHidden = true
        let label: UILabel
        if let existing = nativeFailureLabel {
            label = existing
        } else {
            label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .preferredFont(forTextStyle: .body)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .secondaryLabel
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
                label.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            ])
            nativeFailureLabel = label
        }
        let text = "\(record.manifest.localizedName())\n\n\(message)"
        label.text = text
        label.accessibilityLabel = text
    }

    @objc private func reloadPluginAndPage() {
        terminationRetries = 0
        Task { [weak self] in
            guard let self else { return }
            _ = try? await PluginHostClient.shared.reload(pluginID: record.manifest.id)
            await MainActor.run {
                self.loadPanel()
            }
        }
    }

    @objc private func openLogs() {
        let controller = PluginLogsController(pluginID: record.manifest.id, pluginTitle: record.manifest.localizedName())
        navigationController?.pushViewController(controller, animated: true)
    }

    // MARK: - WKScriptMessageHandlerWithReply

    func userContentController(
        _: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String
        else {
            return (nil, "Invalid bridge payload")
        }

        switch action {
        case "invoke":
            guard let method = body["method"] as? String else {
                return (nil, "Missing method")
            }
            let payload = Self.anyToJSONValue(body["payload"])
            do {
                let result = try await PluginHostClient.shared.invokeUIMessage(
                    pluginID: record.manifest.id,
                    method: method,
                    payload: payload
                )
                return (PluginJSContext.jsonValueToJSObject(result), nil)
            } catch {
                return (nil, error.localizedDescription)
            }

        case "reload":
            do {
                let targetID = (body["pluginId"] as? String) ?? record.manifest.id
                let summary = try await PluginHostClient.shared.reload(pluginID: targetID)
                let reply: [String: Any] = ["state": summary.state.rawValue, "error": summary.lastError ?? NSNull()]
                return (reply, nil)
            } catch {
                return (nil, error.localizedDescription)
            }

        case "listPlugins":
            let summaries = await PluginHostClient.shared.listSummaries()
            let list: [[String: Any]] = summaries.map { s in
                [
                    "id": s.manifest.id,
                    "name": s.manifest.localizedName(),
                    "version": s.manifest.version,
                    "enabled": s.enabled,
                    "state": s.state.rawValue,
                    "error": s.lastError ?? NSNull(),
                    "tools": s.toolNames,
                    "hooks": s.hookNames,
                ]
            }
            return (list, nil)

        case "getLogs":
            let targetID = body["pluginId"] as? String
            let limit = (body["limit"] as? Int) ?? 80
            let logs = await PluginHostClient.shared.recentLogs(pluginID: targetID, limit: limit)
            let list: [[String: Any]] = logs.map {
                ["timestamp": $0.timestamp, "level": $0.level, "pluginID": $0.pluginID, "message": $0.message]
            }
            return (list, nil)

        case "sendPrompt":
            if let text = body["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                await MainActor.run {
                    self.onSendPrompt?(text)
                }
                return (["ok": true], nil)
            }
            return (nil, "Empty prompt")

        default:
            return (nil, "Unsupported bridge action: \(action)")
        }
    }

    // MARK: - Navigation Guard & Failure Recovery

    func webView(
        _: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        if url.scheme == PluginPanelSchemeHandler.scheme
            || url.isFileURL
            || url.scheme == "about"
            || url.scheme == "data"
        {
            decisionHandler(.allow)
            return
        }
        if navigationAction.navigationType == .linkActivated {
            UIApplication.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
        terminationRetries = 0
        hasRenderedContent = true
        let isDark = traitCollection.userInterfaceStyle == .dark
        webView.evaluateJavaScript("window.__lurosApplyTheme && window.__lurosApplyTheme(\(isDark ? "true" : "false"));")
    }

    func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        renderErrorPage(message: error.localizedDescription)
    }

    func webView(_: WKWebView, didFail _: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorCancelled { return }
        renderErrorPage(message: error.localizedDescription)
    }

    /// WebKit has already launched a replacement process when this arrives, and
    /// the reload that follows is what turned a failure into a loop. A page
    /// that never rendered is not reloaded at all; one that did gets two
    /// tries, no closer than three seconds apart.
    func webViewWebContentProcessDidTerminate(_: WKWebView) {
        guard hasRenderedContent,
              terminationRetries < 2,
              Date().timeIntervalSince(lastLoadAt) >= 3
        else {
            renderErrorPage(message: String(localized: "The page stopped: its web process did not start."))
            return
        }
        terminationRetries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.loadPanel()
        }
    }

    private static func injectThemeStyle(into html: String, dark: Bool) -> String {
        let style = """
        <style id="luros-theme-vars">:root{--luros-bg:\(dark ? "#0e0f12" : "#f4f5f7");--luros-card:\(dark ? "#1a1c22" : "#ffffff");--luros-fg:\(dark ? "#f2f3f7" : "#141519");--luros-muted:\(dark ? "#9aa0ae" : "#656c7a");--luros-accent:\(dark ? "#4da3ff" : "#007aff");--luros-border:\(dark ? "rgba(255,255,255,0.12)" : "rgba(0,0,0,0.09)");}</style>
        """
        if let range = html.range(of: "<head>", options: .caseInsensitive) {
            var copy = html
            copy.insert(contentsOf: "\n" + style + "\n", at: range.upperBound)
            return copy
        }
        return style + html
    }

    static func bridgeScript(pluginID: String, pluginName: String, version: String, dark: Bool) -> String {
        let idJSON = jsonString(pluginID)
        let nameJSON = jsonString(pluginName)
        let verJSON = jsonString(version)
        return """
        (function() {
            var listeners = [];
            window.__lurosEmitEvent = function(payload) {
                listeners.forEach(function(cb) { try { cb(payload); } catch (e) {} });
            };

            window.luros = {
                plugin: { id: \(idJSON), name: \(nameJSON), version: \(verJSON) },
                invoke: function(method, payload) {
                    return window.webkit.messageHandlers.lurosPlugin.postMessage({
                        action: 'invoke',
                        method: String(method),
                        payload: payload === undefined ? null : payload
                    });
                },
                reload: function(pluginId) {
                    return window.webkit.messageHandlers.lurosPlugin.postMessage({
                        action: 'reload',
                        pluginId: pluginId || \(idJSON)
                    });
                },
                listPlugins: function() {
                    return window.webkit.messageHandlers.lurosPlugin.postMessage({ action: 'listPlugins' });
                },
                getLogs: function(pluginId, limit) {
                    return window.webkit.messageHandlers.lurosPlugin.postMessage({
                        action: 'getLogs',
                        pluginId: pluginId || null,
                        limit: limit || 80
                    });
                },
                sendPrompt: function(text) {
                    return window.webkit.messageHandlers.lurosPlugin.postMessage({
                        action: 'sendPrompt',
                        text: String(text || '')
                    });
                },
                onEvent: function(cb) {
                    if (typeof cb === 'function') listeners.push(cb);
                }
            };

            function applyTheme(isDark) {
                var root = document.documentElement;
                if (!root || !root.style) return;
                root.style.setProperty('--luros-bg', isDark ? '#0e0f12' : '#f4f5f7');
                root.style.setProperty('--luros-card', isDark ? '#1a1c22' : '#ffffff');
                root.style.setProperty('--luros-fg', isDark ? '#f2f3f7' : '#141519');
                root.style.setProperty('--luros-muted', isDark ? '#9aa0ae' : '#656c7a');
                root.style.setProperty('--luros-accent', isDark ? '#4da3ff' : '#007aff');
                root.style.setProperty('--luros-border', isDark ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.09)');
                root.dataset.theme = isDark ? 'dark' : 'light';
            }
            window.__lurosApplyTheme = applyTheme;
            var initialDark = \(dark ? "true" : "false");
            if (document.documentElement) {
                applyTheme(initialDark);
            } else {
                document.addEventListener('DOMContentLoaded', function() { applyTheme(initialDark); }, { once: true });
            }
        })();
        """
    }

    private static func jsonString(_ text: String) -> String {
        if let data = try? JSONEncoder().encode(text), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "\"\""
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func anyToJSONValue(_ obj: Any?) -> JSONValue {
        guard let obj, !(obj is NSNull) else { return .null }
        if let b = obj as? Bool { return .bool(b) }
        if let n = obj as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        }
        if let s = obj as? String { return .string(s) }
        if let arr = obj as? [Any] { return .array(arr.map { anyToJSONValue($0) }) }
        if let dict = obj as? [String: Any] {
            var out: [String: JSONValue] = [:]
            for (k, v) in dict { out[k] = anyToJSONValue(v) }
            return .object(out)
        }
        return .string(String(describing: obj))
    }
}
