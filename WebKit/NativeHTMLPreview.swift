import Combine
import WebKit

/// One short-lived, offline demo. Never reuse the browser's data store, user
/// scripts, message handlers, URL handlers, or delegates for generated HTML.
@MainActor
final class NativeHTMLPreview: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    nonisolated static let maximumBytes = 8 * 1024 * 1024

    enum State: Equatable {
        case idle, loading, ready
        case failed(String)
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var webView: WKWebView?
    private var preparation: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var initialNavigation: WKNavigation?
    private var allowedShell = false
    private var allowedFrame = false

    /// Called only in response to Run or Retry. No file or URL is accepted.
    func load(_ html: String) {
        close()
        guard !html.isEmpty, html.utf8.count <= Self.maximumBytes else {
            state = .failed("Preview requires a nonempty HTML file up to 8 MB.")
            return
        }
        state = .loading
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            self?.fail("The demo took too long to start.")
        }
        preparation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            guard let rules = await Self.blockingRules() else {
                if !Task.isCancelled { self?.fail("Couldn’t enable the offline preview.") }
                return
            }
            guard !Task.isCancelled else { return }
            guard let shell = await Self.document(html), !Task.isCancelled else { return }
            self?.start(shell, rules: rules)
        }
    }

    func close() {
        preparation?.cancel()
        preparation = nil
        timeout?.cancel()
        timeout = nil
        initialNavigation = nil
        allowedShell = false
        allowedFrame = false
        if let view = webView {
            view.stopLoading()
            view.uiDelegate = nil
            view.navigationDelegate = nil
            // Discard timers and scripts even if SwiftUI still retains the view.
            view.loadHTMLString("", baseURL: nil)
            webView = nil
        }
        state = .idle
    }

    private func fail(_ message: String) {
        close()
        state = .failed(message)
    }

    // The rule set contains no user data. Install it before loading even the
    // wrapper. Fail closed if WebKit can't compile it, and permit retry.
    private static var cachedRules: WKContentRuleList?

    private static func blockingRules() async -> WKContentRuleList? {
        if let cachedRules { return cachedRules }
        let json = #"""
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^about:srcdoc$"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^data:image/","resource-type":["image"]},"action":{"type":"ignore-previous-rules"}}
        ]
        """#
        cachedRules = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "Thinspace-Offline-Preview-v1", encodedContentRuleList: json
        )
        return cachedRules
    }

    private func start(_ shell: String, rules: WKContentRuleList) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.securityRestrictionMode = .lockdown
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.writingToolsBehavior = .none
        configuration.userContentController.add(rules)
        // The fetch policy alone does not govern WebRTC connections. Remove
        // peer connection constructors before page code runs in every frame.
        configuration.userContentController.addUserScript(WKUserScript(source: """
            for (const key of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
                Object.defineProperty(globalThis, key, { value: undefined, configurable: false, writable: false });
            }
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))

        let view = DemoWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        webView = view
        initialNavigation = view.loadHTMLString(shell, baseURL: nil)
        if initialNavigation == nil { fail("Couldn’t load the demo.") }
    }

    nonisolated private static func document(_ html: String) async -> String? {
        // The sandbox omits allow-same-origin, so the demo cannot access its
        // parent. srcdoc inherits the wrapper policy and adds a ban on frames.
        let policy = """
        default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; \
        connect-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; worker-src 'none'
        """
        let child = """
        <!doctype html><meta charset="utf-8"><meta http-equiv="X-DNS-Prefetch-Control" content="off">
        <meta http-equiv="Content-Security-Policy" content="frame-src 'none'; child-src 'none'">
        \(html)
        """
        let prefix = """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(policy); frame-src about:">
        <meta http-equiv="X-DNS-Prefetch-Control" content="off"><meta name="color-scheme" content="light dark">
        <style>*{margin:0;border:0}iframe{display:block;width:100vw;height:100vh}</style></head>
        <body><iframe sandbox="allow-scripts" referrerpolicy="no-referrer"
          allow="camera 'none'; microphone 'none'; geolocation 'none'; display-capture 'none'; clipboard-read 'none'; clipboard-write 'none'; autoplay 'none'; fullscreen 'none'"
          srcdoc="
        """
        let suffix = "\"></iframe></body></html>"
        // ASCII delimiters never occur inside a multibyte UTF-8 scalar.
        // Escape once, without building four full copies of a large demo.
        var shell = [UInt8]()
        shell.reserveCapacity(prefix.utf8.count + child.utf8.count + suffix.utf8.count)
        shell += prefix.utf8
        for (index, byte) in child.utf8.enumerated() {
            if index.isMultiple(of: 65_536), Task.isCancelled { return nil }
            switch byte {
            case UInt8(ascii: "&"): shell += "&amp;".utf8
            case UInt8(ascii: "\""): shell += "&quot;".utf8
            case UInt8(ascii: "<"): shell += "&lt;".utf8
            case UInt8(ascii: ">"): shell += "&gt;".utf8
            default: shell.append(byte)
            }
        }
        shell += suffix.utf8
        return String(decoding: shell, as: UTF8.self)
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard view === webView, state == .loading, !action.shouldPerformDownload,
              let frame = action.targetFrame, let url = action.request.url?.absoluteString else {
            decisionHandler(.cancel)
            return
        }
        if frame.isMainFrame, !allowedShell, url == "about:blank" {
            allowedShell = true
            decisionHandler(.allow)
        } else if !frame.isMainFrame, !allowedFrame, action.sourceFrame.isMainFrame, url == "about:srcdoc" {
            allowedFrame = true
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard view === webView, navigation === initialNavigation else { return }
        timeout?.cancel()
        timeout = nil
        state = .ready
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard view === webView, navigation === initialNavigation else { return }
        fail("Couldn’t load the demo.")
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webView(view, didFail: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        guard view === webView else { return }
        fail("WebKit stopped the demo.")
    }

    // The sandbox excludes modals. WKUIDelegate's default implementations
    // additionally suppress alerts and cancel JavaScript prompts and confirms.
    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ view: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        completionHandler(nil)
    }

    func webView(_ view: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }

    func webView(_ view: WKWebView, requestGeolocationPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

private final class DemoWebView: WKWebView {
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { false }
}
