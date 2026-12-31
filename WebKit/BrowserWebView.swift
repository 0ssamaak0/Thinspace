//
//  BrowserWebView.swift
//  Thinspace
//

import AppKit
import SwiftUI
import WebKit

/// Hosts whichever WebView is currently owned by WebViewModel. A WebView can
/// move between the main window and Chat Bar; ownership tracking prevents an
/// off-screen host from stealing a newly rebuilt WebView during a provider switch.
@MainActor
struct BrowserWebView: NSViewRepresentable {
    let webViewModel: WebViewModel
    /// Recorded, never retained. Reading `wkWebView` during body evaluation is
    /// what registers the Observation dependency that invalidates this host
    /// when the model swaps WebViews; holding the object itself would keep a
    /// suspended or replaced WebView — and its WebContent process — alive
    /// until SwiftUI next re-evaluated a hidden window's body. Do not delete
    /// this property or move the read out of `init`: ChatBarView.body has no
    /// other observable read, so the Chat Bar host would silently stop being
    /// invalidated on provider switch and suspend/resume.
    private let webViewIdentity: ObjectIdentifier

    init(webViewModel: WebViewModel) {
        self.webViewModel = webViewModel
        webViewIdentity = ObjectIdentifier(webViewModel.wkWebView)
    }

    func makeNSView(context: Context) -> BrowserWebViewContainer {
        BrowserWebViewContainer(
            webView: webViewModel.wkWebView,
            webViewModel: webViewModel
        )
    }

    func updateNSView(_ container: BrowserWebViewContainer, context: Context) {
        // Compared against the live model value, not the recorded identity: a
        // stale cached view value must not swap the container back to a
        // WebView the model has already moved past.
        let current = webViewModel.wkWebView
        if container.webView !== current {
            container.swapWebView(to: current)
        }
    }

    final class Delegate: NSObject, WKNavigationDelegate, WKUIDelegate {
        private weak var webViewModel: WebViewModel?
        private var activeDialog: Dialog?

        init(webViewModel: WebViewModel) {
            self.webViewModel = webViewModel
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            cancelDialog(for: webView)
            webViewModel?.navigationDidStart(webView)
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            webViewModel?.navigationDidCommit(webView)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webViewModel?.navigationDidFinish(webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            webViewModel?.navigationDidFail(webView, error: error)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            webViewModel?.navigationDidFail(webView, error: error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            cancelDialog(for: webView)
            webViewModel?.contentProcessDidTerminate(webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if navigationAction.shouldPerformDownload {
                decisionHandler(.download)
                return
            }

            // This catches ordinary same-frame link clicks as well as target=_blank.
            // Subframes remain untouched so provider resources can load normally.
            let isTopLevel = navigationAction.targetFrame?.isMainFrame ?? true
            if isTopLevel, webViewModel?.shouldOpenExternally(url) == true {
                openExternally(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            guard let url = navigationAction.request.url else { return nil }
            if webViewModel?.shouldOpenExternally(url) == true {
                openExternally(url)
            } else {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        /// The asynchronous variant: the synchronous `open(_:)` blocks the main
        /// thread on Launch Services while it resolves and launches the handler.
        private func openExternally(_ url: URL) {
            NSWorkspace.shared.open(
                url,
                configuration: NSWorkspace.OpenConfiguration(),
                completionHandler: nil
            )
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }

        func webView(
            _ webView: WKWebView,
            navigationResponse: WKNavigationResponse,
            didBecome download: WKDownload
        ) {
            webViewModel?.downloads.track(download)
        }

        func webView(
            _ webView: WKWebView,
            navigationAction: WKNavigationAction,
            didBecome download: WKDownload
        ) {
            webViewModel?.downloads.track(download)
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping () -> Void
        ) {
            guard let window = activeWindow(for: webView) else {
                completionHandler()
                return
            }
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "OK")
            presentSheet(alert.window, for: webView, in: window, begin: alert.beginSheetModal) { _ in
                completionHandler()
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (Bool) -> Void
        ) {
            guard let window = activeWindow(for: webView) else {
                completionHandler(false)
                return
            }
            let alert = NSAlert()
            alert.messageText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            presentSheet(alert.window, for: webView, in: window, begin: alert.beginSheetModal) { response in
                completionHandler(response == .alertFirstButtonReturn)
            }
        }

        func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping (String?) -> Void
        ) {
            guard let window = activeWindow(for: webView) else {
                completionHandler(nil)
                return
            }
            let alert = NSAlert()
            alert.messageText = prompt
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            let textField = NSTextField(
                frame: NSRect(x: 0, y: 0, width: 240, height: 24)
            )
            textField.stringValue = defaultText ?? ""
            alert.accessoryView = textField
            alert.window.initialFirstResponder = textField
            presentSheet(alert.window, for: webView, in: window, begin: alert.beginSheetModal) { response in
                guard response == .alertFirstButtonReturn else {
                    completionHandler(nil)
                    return
                }
                textField.validateEditing()
                completionHandler(textField.stringValue)
            }
        }

        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping (WKPermissionDecision) -> Void
        ) {
            let trusted = webViewModel?.allowsMediaCapture(from: origin.host) == true
            decisionHandler(trusted ? .grant : .prompt)
        }

        func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping ([URL]?) -> Void
        ) {
            guard let window = activeWindow(for: webView) else {
                completionHandler(nil)
                return
            }
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.canChooseFiles = true
            presentSheet(panel, for: webView, in: window, begin: panel.beginSheetModal) { response in
                completionHandler(response == .OK ? panel.urls : nil)
            }
        }

        func cancelDialog(for webView: WKWebView) {
            guard let dialog = activeDialog, dialog.webView === webView else { return }
            activeDialog = nil
            dialog.cancel()
        }

        private func activeWindow(for webView: WKWebView) -> NSWindow? {
            guard let webViewModel, webView === webViewModel.wkWebView,
                  let window = webView.window, window.isVisible, window.isKeyWindow,
                  window.attachedSheet == nil, activeDialog == nil else { return nil }
            return window
        }

        private func presentSheet(
            _ sheet: NSWindow,
            for webView: WKWebView,
            in window: NSWindow,
            begin: (NSWindow, @escaping (NSApplication.ModalResponse) -> Void) -> Void,
            completion: @escaping (NSApplication.ModalResponse) -> Void
        ) {
            let dialog = Dialog(webView: webView, window: window, sheet: sheet, completion: completion)
            activeDialog = dialog
            let center = NotificationCenter.default
            for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                let observer = center.addObserver(forName: name, object: window, queue: .main) {
                    [weak self, weak webView, weak window] _ in
                    MainActor.assumeIsolated {
                        guard let webView else { return }
                        if name != NSWindow.didChangeOcclusionStateNotification || window?.isVisible != true {
                            self?.cancelDialog(for: webView)
                        }
                    }
                }
                dialog.observers.append(observer)
            }
            begin(window) { [weak self] response in
                if self?.activeDialog === dialog {
                    self?.activeDialog = nil
                }
                dialog.finish(response)
            }
        }

        /// AppKit can call its completion when we dismiss a sheet during teardown.
        /// Clearing our completion first makes that callback safe to re-enter.
        @MainActor
        final class Dialog {
            weak var webView: WKWebView?
            private weak var window: NSWindow?
            private weak var sheet: NSWindow?
            private var completion: ((NSApplication.ModalResponse) -> Void)?
            var observers: [NSObjectProtocol] = []

            init(
                webView: WKWebView,
                window: NSWindow,
                sheet: NSWindow,
                completion: @escaping (NSApplication.ModalResponse) -> Void
            ) {
                self.webView = webView
                self.window = window
                self.sheet = sheet
                self.completion = completion
            }

            func finish(_ response: NSApplication.ModalResponse) {
                takeCompletion()?(response)
            }

            func cancel() {
                guard let completion = takeCompletion() else { return }
                if let window, let sheet, window.attachedSheet === sheet {
                    if let panel = sheet as? NSOpenPanel {
                        panel.cancel(nil)
                    } else {
                        window.endSheet(sheet, returnCode: .cancel)
                    }
                }
                completion(.cancel)
            }

            private func takeCompletion() -> ((NSApplication.ModalResponse) -> Void)? {
                let callback = completion
                completion = nil
                for observer in observers {
                    NotificationCenter.default.removeObserver(observer)
                }
                observers.removeAll()
                return callback
            }
        }
    }
}

final class BrowserWebViewContainer: NSView {
    private(set) var webView: WKWebView
    private weak var webViewModel: WebViewModel?
    private var windowObservers: [NSObjectProtocol] = []

    init(
        webView: WKWebView,
        webViewModel: WebViewModel
    ) {
        self.webView = webView
        self.webViewModel = webViewModel
        super.init(frame: .zero)
        autoresizesSubviews = true
        webViewModel.registerHost(self)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        windowObservers.forEach(NotificationCenter.default.removeObserver)
    }

    func swapWebView(to newWebView: WKWebView) {
        guard webView !== newWebView else { return }
        let retainedOwnership = webViewModel?.isHostOwner(self) == true
        if webView.superview === self {
            cancelActiveDialog()
            webView.removeFromSuperview()
        }
        webView = newWebView

        if retainedOwnership || window?.isKeyWindow == true {
            attachWebView()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow, webView.superview === self {
            cancelActiveDialog()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowObservers.forEach(NotificationCenter.default.removeObserver)
        windowObservers.removeAll()
        guard let window else { return }

        // Expanding a nonactivating panel can order the main window on
        // screen before macOS makes it key. Don't leave its browser in a
        // hidden panel while waiting for the user to click the window.
        for event in [NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification] {
            windowObservers.append(NotificationCenter.default.addObserver(
                forName: event, object: window, queue: .main
            ) { [weak self] _ in
                self?.attachIfPresented()
            })
        }
        attachIfPresented()
    }

    private func attachIfPresented() {
        guard let window else { return }
        if window.isKeyWindow || (window.isVisible && webView.window?.isVisible != true) {
            attachWebView()
        }
    }

    override func layout() {
        super.layout()
        if webView.superview === self, webView.frame != bounds {
            webView.frame = bounds
        }
    }

    private func attachWebView() {
        guard let webViewModel else { return }
        let attached = webView.superview === self
        if attached && webViewModel.isHostOwner(self) { return }
        webViewModel.claimHost(self)
        guard !attached else { return }
        cancelActiveDialog()
        webView.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    private func cancelActiveDialog() {
        (webView.uiDelegate as? BrowserWebView.Delegate)?.cancelDialog(for: webView)
    }
}

/// A weak slot in WebViewModel's host registry. See the registry fields on
/// `WebViewModel` for the memory invariant it exists to uphold.
final class WeakBrowserContainer {
    weak var value: BrowserWebViewContainer?
    init(_ value: BrowserWebViewContainer) { self.value = value }
}
