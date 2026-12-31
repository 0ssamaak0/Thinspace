//
//  WebViewModel.swift
//  Thinspace
//

import AppKit
import Foundation
import Observation
import WebKit

/// Measures continuous time out of view, using a monotonic clock. Time spent
/// reading or typing in a visible page must never count toward suspension.
struct BackgroundSessionCountdown {
    static let timeout: TimeInterval = 15 * 60
    private var hiddenSince: TimeInterval?

    mutating func reset() {
        hiddenSince = nil
    }

    mutating func remainingTime(isVisible: Bool, now: TimeInterval) -> TimeInterval? {
        if isVisible {
            hiddenSince = nil
            return nil
        }
        let start = hiddenSince ?? now
        hiddenSince = start
        return max(0, Self.timeout - (now - start))
    }
}

final class ConsoleLogHandler: NSObject, WKScriptMessageHandler {
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        if let body = message.body as? String {
            print("[WebView] \(body)")
        }
    }
}

private final class PageStateHandler: NSObject, WKScriptMessageHandler {
    weak var model: WebViewModel?

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        // Ignore outgoing sessions, embedded frames and sign-in pages.
        guard let model, message.webView === model.wkWebView,
              message.frameInfo.isMainFrame,
              model.isProviderHost(message.frameInfo.securityOrigin.host) else { return }
        guard let body = message.body as? [String: Bool] else { return }
        switch message.name {
        case UserScripts.conversationStateHandler:
            if let state = body["inConversation"] { model.handleConversationState(state) }
        case UserScripts.privateChatStateHandler:
            if body["activationFailed"] == true {
                model.privateChatActivationFailed()
            } else if let state = body["inPrivateChat"] {
                model.handlePrivateChatState(state)
            }
        case UserScripts.composerFocusHandler:
            if body["focused"] == true { InteractionMetrics.shared.didFocus() }
        default: break
        }
    }
}

/// Owns the single active provider session. Provider login state lives in a
/// separate persistent WebKit data store, while inactive providers have no
/// WKWebView or WebContent process.
@MainActor
@Observable
final class WebViewModel {
    /// Stable identity for the provider's persistent WebKit store. Internal so
    /// the app's tests can verify separation without exposing storage publicly.
    /// A `switch` rather than a lookup table so adding a provider fails to
    /// compile instead of trapping the first time that provider is selected.
    nonisolated static func dataStoreIdentifier(for provider: LLMProvider) -> UUID {
        switch provider {
        case .claude: return UUID(uuidString: "A1C4A7DE-9F3E-4B48-96C5-7C680CB57401")!
        case .gemini: return UUID(uuidString: "6E3B9C21-D4F8-4A75-AD12-8519B7E26002")!
        case .chatgpt: return UUID(uuidString: "C8F2D5A4-7B19-4E63-AB20-94D7F6103003")!
        }
    }

    private(set) var provider: LLMProvider
    var capabilities: ProviderCapabilities { provider.capabilities }

    /// Changes identity whenever the provider changes or an idle session resumes.
    private(set) var wkWebView: WKWebView
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isAtHome = true
    private(set) var isLoading = true
    private(set) var isInConversation = false
    private(set) var privateChatStatus = PrivateChatStatus.inactive {
        didSet {
            if (oldValue == .active) != isInPrivateChat {
                endingPrivateChat = false
                onPrivateChatStateChanged?(isInPrivateChat)
            }
        }
    }
    var isInPrivateChat: Bool { privateChatStatus == .active }
    private(set) var endingPrivateChat = false
    private(set) var loadProgress: Double = 0
    private(set) var loadFailure: BrowserFailure?
    private(set) var pageTitle = ""
    var windowTitle: String {
        if isInPrivateChat { return "Private Chat" }
        return isInConversation && !pageTitle.isEmpty ? pageTitle : "Thinspace"
    }
    let downloads = DownloadCenter()
    private(set) var isSuspended = false

    var onConversationStarted: (() -> Void)?
    var onPrivateChatStateChanged: ((Bool) -> Void)?
    /// Fired after an idle suspension completes, so the owner can release
    /// resources that only matter while the session is live (the Chat Bar
    /// panel). Deliberately a callback: the model must not reach into
    /// AppCoordinator and pull window construction into itself.
    var onDidSuspend: (() -> Void)?

    private var adapter: any ProviderAdapter
    private let pageStateHandler: PageStateHandler
    // Navigation starts before SwiftUI mounts either host. A session-owned
    // delegate also keeps downloads and pending sheets alive during a move.
    @ObservationIgnored private lazy var browserCoordinator =
        BrowserWebView.Delegate(webViewModel: self)
    private var titleObserver: NSKeyValueObservation?
    private var progressObserver: NSKeyValueObservation?
    private var privateChatTimeout: Task<Void, Never>?
    private(set) var documentCommitted = false
    private var backObserver: NSKeyValueObservation?
    private var forwardObserver: NSKeyValueObservation?
    private var urlObserver: NSKeyValueObservation?
    private var loadingObserver: NSKeyValueObservation?
    private var inactivityTimer: Timer?
    private var waitingForDownload = false
    private var webModeActive = true
    private var hasStarted = false
    private var inactiveSuspensionCheck: Task<Void, Never>?
    private var occlusionObserver: NSObjectProtocol?
    private var backgroundCountdown = BackgroundSessionCountdown()
    private var suspendedURL: URL?
    private var pendingPrivateChatProvider: LLMProvider?

    /// Main window and Chat Bar both retain a representable. These records
    /// track which containers last displayed this model — without retaining
    /// them — and let the model push a replacement WebView to every live host.
    ///
    /// The broadcast matters for memory: both containers outlive every
    /// provider switch, and whichever one is off-screen would otherwise keep
    /// the previous `WKWebView` — and its WebContent process — alive until
    /// SwiftUI happened to re-run `updateNSView` on a hidden window.
    ///
    /// Entries are weak and filtered on access, so a deallocated container
    /// needs no explicit removal. `@ObservationIgnored` is required: `claimHost`
    /// runs while SwiftUI is attaching the view, and mutating observed state
    /// there would invalidate mid-update.
    @ObservationIgnored
    private var hosts: [WeakBrowserContainer] = []
    @ObservationIgnored
    private var hostOwner: WeakBrowserContainer?
    /// One generation per summon and destination. Native selection reads can
    /// finish after a reload, a new chat or dismissal. Only the initial page
    /// commit on a cold summon may inherit the pending request.
    @ObservationIgnored private(set) var composerGeneration = 0
    private var composerRequested = false
    private var pendingSelection: CapturedSelection?
    private var pendingFocus = false

    init(provider requestedProvider: LLMProvider? = nil, preload: Bool = true) {
        let storedProvider = UserDefaults.standard
            .string(forKey: LLMProvider.defaultsKey)
            .flatMap(LLMProvider.init(rawValue:))
        let selectedProvider = requestedProvider ?? storedProvider ?? .claude
        let selectedAdapter = ProviderAdapters.adapter(for: selectedProvider)
        let handler = PageStateHandler()

        provider = selectedProvider
        adapter = selectedAdapter
        pageStateHandler = handler
        wkWebView = Self.makeFullWebView(
            provider: selectedProvider,
            adapter: selectedAdapter,
            handler: handler
        )

        pageStateHandler.model = self
        setupObservers()
        if preload {
            UserDefaults.standard.set(selectedProvider.rawValue, forKey: LLMProvider.defaultsKey)
            loadHome()
        } else {
            isLoading = false
        }
        observeOcclusionChanges()
    }

    // In practice this never runs: the one instance is owned by
    // AppCoordinator.shared for the process lifetime. The model is only ever
    // referenced from the main actor, so a hypothetical last release happens
    // there too; assumeIsolated documents and enforces that.
    deinit {
        MainActor.assumeIsolated {
            inactivityTimer?.invalidate()
            inactiveSuspensionCheck?.cancel()
            privateChatTimeout?.cancel()
            if let occlusionObserver {
                NotificationCenter.default.removeObserver(occlusionObserver)
            }
            teardownObservers()
            detachAndStop(wkWebView)
        }
    }

    // MARK: - Provider session

    func setWebModeActive(_ active: Bool) {
        webModeActive = active
        if active {
            inactiveSuspensionCheck?.cancel()
            inactiveSuspensionCheck = nil
            if hasStarted {
                resumeIfSuspended()
            } else {
                UserDefaults.standard.set(provider.rawValue, forKey: LLMProvider.defaultsKey)
                loadHome()
            }
        } else {
            cancelPendingComposerActions()
            cancelPrivateChatRequest()
            browserCoordinator.cancelDialog(for: wkWebView)
            updateSessionVisibility()
        }
    }

    /// Tears down the current provider's only WebView, then creates the selected
    /// provider at its home page. Only cookies/site data survive via its data store.
    func switchProvider(to newProvider: LLMProvider) {
        resetInactivityTimer()
        guard newProvider != provider else {
            resumeIfSuspended()
            return
        }

        pendingPrivateChatProvider = nil
        suspendedURL = nil
        teardownObservers()
        detachAndStop(wkWebView)

        provider = newProvider
        adapter = ProviderAdapters.adapter(for: newProvider)
        UserDefaults.standard.set(newProvider.rawValue, forKey: LLMProvider.defaultsKey)
        isSuspended = false
        hasStarted = false
        resetNavigationState(loading: webModeActive)
        wkWebView = Self.makeFullWebView(
            provider: newProvider,
            adapter: adapter,
            handler: pageStateHandler
        )
        setupObservers()
        notifyHostsOfWebViewChange()
        if webModeActive { loadHome() }
    }

    /// Removes website records for every provider store and rebuilds the
    /// active session so no authenticated in-memory page survives the reset.
    func clearAllWebsiteData(completion: @escaping () -> Void = {}) {
        let group = DispatchGroup()
        let dataTypes = WKWebsiteDataStore.allWebsiteDataTypes()

        for provider in LLMProvider.allCases {
            group.enter()
            Self.transientWebsiteDataStore(for: provider).removeData(
                ofTypes: dataTypes,
                modifiedSince: .distantPast
            ) {
                group.leave()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.rebuildActiveSessionAndLoadHome()
            completion()
        }
    }

    // MARK: - Navigation and provider actions

    func loadHome() {
        resumeIfSuspended()
        cancelPrivateChatRequest()
        isAtHome = true
        canGoBack = false
        isInConversation = false
        loadPage(adapter.homeURL)
    }

    private func loadPage(_ url: URL) {
        guard webModeActive else { return }
        if !hasStarted {
            hasStarted = true
            resetInactivityTimer()
        }
        cancelPendingComposerActions()
        documentCommitted = false
        loadFailure = nil
        loadProgress = 0
        isLoading = true
        wkWebView.load(URLRequest(url: url))
    }

    func goBack() {
        resumeIfSuspended()
        guard wkWebView.canGoBack else { return }
        cancelPendingComposerActions()
        cancelPrivateChatRequest()
        isAtHome = false
        wkWebView.goBack()
    }

    func goForward() {
        resumeIfSuspended()
        guard wkWebView.canGoForward else { return }
        cancelPendingComposerActions()
        cancelPrivateChatRequest()
        wkWebView.goForward()
    }

    func reload() {
        resumeIfSuspended()
        cancelPendingComposerActions()
        cancelPrivateChatRequest()
        if let failure = loadFailure {
            loadPage(failure.retryURL ?? adapter.homeURL)
        } else {
            wkWebView.reload()
        }
    }

    func openNewChat() {
        guard !endingPrivateChat else { return }
        resumeIfSuspended()
        cancelPendingComposerActions()
        cancelPrivateChatRequest()
        if !documentCommitted || wkWebView.isLoading || loadFailure != nil {
            loadHome()
        } else if isInPrivateChat {
            endingPrivateChat = true
            privateChatTimeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard let self, self.endingPrivateChat else { return }
                self.endingPrivateChat = false
            }
            adapter.exitPrivateChat(in: wkWebView)
        } else {
            adapter.openNewChat(in: wkWebView)
        }
    }

    func startOrExitPrivateChat() {
        if isInPrivateChat { openNewChat() } else { openPrivateChat() }
    }

    func openPrivateChat() {
        resumeIfSuspended()
        guard capabilities.contains(.privateChat), !isInPrivateChat,
              privateChatStatus != .requesting else { return }

        cancelPendingComposerActions()
        privateChatStatus = .requesting
        privateChatTimeout = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.privateChatActivationFailed()
        }
        let atHome = wkWebView.url.map(adapter.isHomeSurface) == true
        if loadFailure != nil || (adapter.privateChatStartsAtHome && !atHome) {
            pendingPrivateChatProvider = provider
            loadPage(adapter.homeURL)
        } else if !documentCommitted || wkWebView.isLoading {
            pendingPrivateChatProvider = provider
        } else {
            adapter.activatePrivateChat(in: wkWebView)
        }
    }

    func toggleSidebar() {
        resumeIfSuspended()
        guard capabilities.contains(.sidebar) else { return }
        adapter.toggleSidebar(in: wkWebView)
    }

    func openNewProject() {
        resumeIfSuspended()
        guard capabilities.contains(.newProject) else { return }
        adapter.openNewProject(in: wkWebView)
    }

    func loadProjects() {
        resumeIfSuspended()
        guard capabilities.contains(.projects), let url = adapter.projectsURL() else { return }
        cancelPrivateChatRequest()
        loadPage(url)
    }

    func loadClaudeCode() {
        resumeIfSuspended()
        guard capabilities.contains(.claudeCode), let url = adapter.codeURL() else { return }
        cancelPrivateChatRequest()
        loadPage(url)
    }

    func openProviderSettings() {
        resumeIfSuspended()
        guard capabilities.contains(.providerSettings) else { return }
        adapter.openProviderSettings(in: wkWebView)
    }

    func findInPage(
        _ query: String,
        forward: Bool,
        completion: @escaping (Bool) -> Void
    ) {
        guard !query.isEmpty else {
            completion(false)
            return
        }
        resumeIfSuspended()
        let configuration = WKFindConfiguration()
        configuration.backwards = !forward
        configuration.caseSensitive = false
        configuration.wraps = true
        wkWebView.find(query, configuration: configuration) { result in
            completion(result.matchFound)
        }
    }

    func clearFind() {
        guard !isSuspended else { return }
        wkWebView.find("", configuration: WKFindConfiguration()) { _ in }
    }

    /// Never exchange drafts across providers. If the editor cannot be
    /// inspected safely, let the user decide whether to discard the page.
    func hasUnsentDraft() async -> Bool {
        guard !isSuspended else { return false }
        if pendingSelection != nil { return true }
        let view = wkWebView
        guard let url = view.url, adapter.classify(url) == .application else { return false }
        let result = try? await view.evaluateJavaScript("window.__thinspaceHasUnsentDraft?.() ?? true")
        guard view === wkWebView, view.url == url else { return true }
        return result as? Bool ?? true
    }

    func beginComposerSession() -> Int {
        cancelPendingComposerActions()
        return composerGeneration
    }

    func focusComposer() {
        guard webModeActive else { return }
        resumeIfSuspended()
        composerRequested = true
        pendingFocus = true
        flushPendingComposerActions()
    }

    func insertCapturedSelection(_ selection: CapturedSelection, generation: Int) {
        guard webModeActive, generation == composerGeneration else { return }
        pendingSelection = selection
        flushPendingComposerActions()
    }

    func cancelDialog(in window: NSWindow) {
        guard wkWebView.window === window else { return }
        browserCoordinator.cancelDialog(for: wkWebView)
    }

    func cancelPendingComposerActions() {
        composerGeneration += 1
        pendingSelection = nil
        cancelWebComposerFocus()
    }

    func cancelWebComposerFocus() {
        pendingFocus = false
        let needsCancellation = documentCommitted && composerRequested
        composerRequested = false
        guard needsCancellation else { return }
        wkWebView.evaluateJavaScript("window.__thinspaceCancelComposerActions?.()", completionHandler: nil)
    }

    private func performInsertCapturedSelection(_ selection: CapturedSelection) {
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "text": selection.text,
            "source": selection.sourceLabel
        ]), let payload = String(data: data, encoding: .utf8) else { return }

        // Guarded because the bridge is absent until the provider page has
        // loaded, and the WebView may be showing a non-provider page.
        wkWebView.evaluateJavaScript(
            """
            if (window.__thinspaceInsertSelection) {
                window.__thinspaceInsertSelection(\(payload));
            }
            """,
            completionHandler: nil
        )
    }

    private func flushPendingComposerActions() {
        guard documentCommitted, pendingFocus || pendingSelection != nil else { return }
        // Never send a selection to an authentication page or subframe.
        guard let url = wkWebView.url, url.scheme == "https",
              adapter.classify(url) == .application else {
            pendingFocus = false
            pendingSelection = nil
            return
        }
        if pendingFocus {
            pendingFocus = false
            adapter.focusComposer(in: wkWebView)
        }
        if let selection = pendingSelection {
            pendingSelection = nil
            performInsertCapturedSelection(selection)
        }
    }

    // MARK: - Browser policy API

    func shouldOpenExternally(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if ["about", "blob", "data", "javascript"].contains(scheme) { return false }
        guard scheme == "http" || scheme == "https" else { return true }
        return adapter.classify(url) == .external
    }

    func isProviderHost(_ host: String) -> Bool {
        adapter.applicationHosts.contains(host)
    }

    func allowsMediaCapture(from host: String) -> Bool {
        adapter.allowsMediaCapture(from: host)
    }

    // MARK: - Conversation state

    func handleConversationState(_ inConversation: Bool) {
        guard isInConversation != inConversation else { return }
        isInConversation = inConversation
        if inConversation {
            onConversationStarted?()
        }
    }

    func handlePrivateChatState(_ inPrivateChat: Bool) {
        if inPrivateChat {
            guard !endingPrivateChat else { return }
            privateChatTimeout?.cancel()
            pendingPrivateChatProvider = nil
            if !isInPrivateChat { privateChatStatus = .active }
        } else if isInPrivateChat {
            privateChatStatus = .inactive
        }
    }

    private func cancelPrivateChatRequest() {
        endingPrivateChat = false
        pendingPrivateChatProvider = nil
        privateChatTimeout?.cancel()
        privateChatTimeout = nil
        if privateChatStatus == .requesting && documentCommitted {
            wkWebView.evaluateJavaScript("window.__thinspaceCancelPrivateChatActivation?.()", completionHandler: nil)
        }
        if privateChatStatus == .unconfirmed || privateChatStatus == .requesting {
            privateChatStatus = .inactive
        }
    }

    func privateChatActivationFailed() {
        guard privateChatStatus == .requesting else { return }
        cancelPrivateChatRequest()
        privateChatStatus = .unconfirmed
    }

    func dismissPrivateChatWarning() {
        if privateChatStatus == .unconfirmed { privateChatStatus = .inactive }
    }

    // MARK: - Main-frame navigation

    func navigationDidStart(_ webView: WKWebView) {
        guard webView === wkWebView else { return }
        if !hasStarted {
            hasStarted = true
            resetInactivityTimer()
        }
        if documentCommitted { cancelPendingComposerActions() }
        loadFailure = nil
        loadProgress = 0
        isLoading = true
        documentCommitted = false
    }

    func navigationDidCommit(_ webView: WKWebView) {
        guard webView === wkWebView else { return }
        let home = webView.url.map(adapter.isHomeSurface) == true
        if isInPrivateChat { privateChatStatus = .inactive }
        documentCommitted = true
        isAtHome = home
        refreshTitle()
        // The script is installed at document start. Let it watch for the
        // editor immediately, without waiting for images or other resources.
        flushPendingComposerActions()
    }

    func navigationDidFinish(_ webView: WKWebView) {
        guard webView === wkWebView else { return }
        isLoading = false
        loadProgress = 1
        refreshTitle()
        performPendingPrivateChatIfReady()
        if !webModeActive { updateSessionVisibility() }
    }

    func navigationDidFail(_ webView: WKWebView, error: Error) {
        guard webView === wkWebView else { return }
        guard let failure = BrowserFailure.navigation(error, fallback: webView.url, adapter: adapter) else {
            // A cancelled provisional load leaves the current document intact.
            if !webView.isLoading, webView.url != nil {
                documentCommitted = true
                flushPendingComposerActions()
            }
            return
        }
        showFailure(failure)
    }

    func contentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === wkWebView else { return }
        showFailure(.terminated(webView.url, adapter: adapter))
    }

    private func showFailure(_ failure: BrowserFailure) {
        if let window = wkWebView.window, let responder = window.firstResponder as? NSView,
           responder === wkWebView || responder.isDescendant(of: wkWebView) {
            window.makeFirstResponder(nil)
        }
        documentCommitted = false
        loadFailure = failure
        isLoading = false
        pageTitle = ""
        cancelPendingComposerActions()
        cancelPrivateChatRequest()
        privateChatStatus = .inactive
        if !webModeActive { updateSessionVisibility() }
    }

    private func refreshTitle() {
        let title = wkWebView.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if title != pageTitle { pageTitle = title }
    }

    // MARK: - Inactivity suspension

    func resetInactivityTimer() {
        backgroundCountdown.reset()
        updateSessionVisibility()
    }

    /// Called on visibility changes as well as timer expiry. Repeated hidden
    /// notifications preserve the deadline; returning to view cancels it.
    func updateSessionVisibility() {
        inactivityTimer?.invalidate()
        inactivityTimer = nil
        guard hasStarted, !isSuspended else { return }
        guard webModeActive else {
            suspendInactiveWebSessionIfSafe()
            return
        }
        guard let remaining = backgroundCountdown.remainingTime(
            isVisible: hasObservableWindow,
            now: ProcessInfo.processInfo.systemUptime
        ) else { return }
        guard remaining > 0 else {
            guard !deferSuspensionForDownload() else { return }
            suspend()
            onDidSuspend?()
            return
        }
        inactivityTimer = Timer.scheduledTimer(
            withTimeInterval: remaining,
            repeats: false
        ) { [weak self] _ in
            DispatchQueue.main.async {
                self?.updateSessionVisibility()
            }
        }
    }

    private func deferSuspensionForDownload() -> Bool {
        guard downloads.hasActiveDownloads else { return false }
        if !waitingForDownload {
            waitingForDownload = true
            withObservationTracking {
                _ = downloads.hasActiveDownloads
            } onChange: { [weak self] in
                Task { @MainActor in
                    self?.waitingForDownload = false
                    self?.updateSessionVisibility()
                }
            }
        }
        return true
    }

    private func suspendInactiveWebSessionIfSafe() {
        guard !isLoading, !isInPrivateChat, inactiveSuspensionCheck == nil,
              !deferSuspensionForDownload() else { return }
        let view = wkWebView
        inactiveSuspensionCheck = Task { @MainActor [weak self] in
            guard let self else { return }
            let hasDraft = await self.hasUnsentDraft()
            guard !Task.isCancelled else { return }
            self.inactiveSuspensionCheck = nil
            guard !hasDraft, !self.webModeActive, self.wkWebView === view,
                  !self.isLoading, !self.isInPrivateChat,
                  !self.deferSuspensionForDownload() else { return }
            self.suspend()
            self.onDidSuspend?()
        }
    }

    /// Start the countdown when the app leaves view, and restore a suspended
    /// page when uncovered, including returns that bypass the Dock/hotkey.
    private func observeOcclusionChanges() {
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeOcclusionStateNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue; assumeIsolated keeps the call
            // synchronous instead of deferring it a turn through a Task.
            MainActor.assumeIsolated {
                guard let self, self.webModeActive else { return }
                if self.hasObservableWindow {
                    self.resumeIfSuspended()
                } else {
                    self.updateSessionVisibility()
                }
            }
        }
    }

    /// A window that is merely ordered-in still reports `isVisible == true`
    /// while it sits behind another app, on another Space, or under Hide.
    /// Occlusion state is what actually reflects whether the page can be seen.
    private var hasObservableWindow: Bool {
        // The shared model can initialize before SwiftUI creates NSApplication.
        guard let app = NSApp else { return false }
        return app.windows.contains {
            $0.isVisible
                && !$0.isMiniaturized
                && $0.level <= .floating
                && $0.occlusionState.contains(.visible)
        }
    }

    private func suspend() {
        // Restored on resume so reclaiming memory never costs the user their place.
        suspendedURL = wkWebView.url.flatMap { url in
            url.scheme == "http" || url.scheme == "https" ? url : nil
        }
        isSuspended = true
        pendingPrivateChatProvider = nil
        teardownObservers()
        detachAndStop(wkWebView)
        wkWebView = Self.makeIdleWebView(provider: provider)
        resetNavigationState(loading: false)
        notifyHostsOfWebViewChange()
    }

    func resumeIfSuspended() {
        guard webModeActive else { return }
        guard isSuspended else {
            resetInactivityTimer()
            return
        }
        isSuspended = false
        resetInactivityTimer()
        let restoredURL = suspendedURL ?? adapter.homeURL
        suspendedURL = nil
        resetNavigationState(loading: true)
        isAtHome = adapter.isHomeSurface(restoredURL)
        // Seeded from the URL so a Chat Bar summoned into a restored
        // conversation is sized before it is presented, instead of expanding
        // over the live page once the load finishes. Routed through the
        // handler, not assigned: a hidden panel ignores the callback and reads
        // the state when it is next prepared, and a visible one still expands.
        // The page's first publish agrees for these paths, so it adds nothing.
        handleConversationState(adapter.isConversationSurface(restoredURL))
        wkWebView = Self.makeFullWebView(
            provider: provider,
            adapter: adapter,
            handler: pageStateHandler
        )
        setupObservers()
        wkWebView.load(URLRequest(url: restoredURL))
        notifyHostsOfWebViewChange()
    }

    // MARK: - Shared zoom

    func zoomIn() {
        resumeIfSuspended()
        setZoom(PageZoom.stepUp(from: wkWebView.pageZoom))
    }

    func zoomOut() {
        resumeIfSuspended()
        setZoom(PageZoom.stepDown(from: wkWebView.pageZoom))
    }

    func resetZoom() {
        resumeIfSuspended()
        setZoom(PageZoom.defaultZoom)
    }

    /// The one write path for zoom: snaps to the ladder, applies, persists.
    func setZoom(_ zoom: Double) {
        let snapped = PageZoom.nearest(to: zoom)
        wkWebView.pageZoom = snapped
        UserDefaults.standard.set(snapped, forKey: UserDefaultsKeys.pageZoom.rawValue)
    }

    // MARK: - WebView lifecycle

    private func rebuildActiveSessionAndLoadHome() {
        teardownObservers()
        detachAndStop(wkWebView)
        isSuspended = false
        hasStarted = false
        pendingPrivateChatProvider = nil
        suspendedURL = nil
        resetNavigationState(loading: webModeActive)
        wkWebView = Self.makeFullWebView(
            provider: provider,
            adapter: adapter,
            handler: pageStateHandler
        )
        setupObservers()
        notifyHostsOfWebViewChange()
        if webModeActive { loadHome() }
    }

    // MARK: - Host registry

    func registerHost(_ container: BrowserWebViewContainer) {
        hosts = hosts.filter { $0.value != nil && $0.value !== container }
        hosts.append(WeakBrowserContainer(container))
    }

    func claimHost(_ container: BrowserWebViewContainer) {
        registerHost(container)
        hostOwner = WeakBrowserContainer(container)
    }

    func isHostOwner(_ container: BrowserWebViewContainer) -> Bool {
        hostOwner?.value === container
    }

    /// Hands the replacement WebView to every mounted host immediately. Without
    /// this the off-screen host keeps the previous WebView alive until SwiftUI
    /// next re-runs its update, which is not guaranteed to be prompt for a
    /// hidden window. Iterates a local copy: `swapWebView` re-enters the model
    /// (attach → claim → register) and mutates `hosts` mid-broadcast.
    private func notifyHostsOfWebViewChange() {
        let webView = wkWebView
        let entries = hosts.filter { $0.value != nil }
        hosts = entries
        for entry in entries {
            entry.value?.swapWebView(to: webView)
        }
    }

    private func resetNavigationState(loading: Bool) {
        inactiveSuspensionCheck?.cancel()
        inactiveSuspensionCheck = nil
        canGoBack = false
        canGoForward = false
        isAtHome = true
        isLoading = loading
        isInConversation = false
        documentCommitted = false
        cancelPendingComposerActions()
        pageTitle = ""
        loadFailure = nil
        loadProgress = 0
        cancelPrivateChatRequest()
        privateChatStatus = .inactive
    }

    private func detachAndStop(_ webView: WKWebView) {
        browserCoordinator.cancelDialog(for: webView)
        webView.stopLoading()
        webView.removeFromSuperview()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: UserScripts.composerFocusHandler)
        controller.removeScriptMessageHandler(forName: UserScripts.conversationStateHandler)
        controller.removeScriptMessageHandler(forName: UserScripts.privateChatStateHandler)
        #if DEBUG
        controller.removeScriptMessageHandler(forName: UserScripts.consoleLogHandler)
        #endif
        controller.removeAllUserScripts()
    }

    private static func makeFullWebView(
        provider: LLMProvider,
        adapter: any ProviderAdapter,
        handler: PageStateHandler
    ) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore(for: provider)
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true

        for script in UserScripts.createAllScripts(for: adapter) {
            configuration.userContentController.addUserScript(script)
        }
        for name in [UserScripts.conversationStateHandler, UserScripts.privateChatStateHandler,
                     UserScripts.composerFocusHandler] {
            configuration.userContentController.add(handler, name: name)
        }
        #if DEBUG
        configuration.userContentController.add(
            ConsoleLogHandler(),
            name: UserScripts.consoleLogHandler
        )
        #endif

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.allowsMagnification = true

        let savedZoom = UserDefaults.standard.double(forKey: UserDefaultsKeys.pageZoom.rawValue)
        webView.pageZoom = PageZoom.nearest(to: savedZoom)
        return webView
    }

    private static func makeIdleWebView(provider: LLMProvider) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = websiteDataStore(for: provider)
        return WKWebView(frame: .zero, configuration: configuration)
    }

    /// Only the active provider's store is cached. Suspend/resume cycles reuse
    /// one store object instead of standing up a second networking session for
    /// the same identifier, while switching providers still drops the previous
    /// store so the provider left behind keeps nothing alive. Main-thread only.
    private static var cachedStore: (provider: LLMProvider, store: WKWebsiteDataStore)?

    private static func websiteDataStore(for provider: LLMProvider) -> WKWebsiteDataStore {
        if let cachedStore, cachedStore.provider == provider {
            return cachedStore.store
        }
        let store = WKWebsiteDataStore(forIdentifier: dataStoreIdentifier(for: provider))
        cachedStore = (provider, store)
        return store
    }

    /// Website data is removed through short-lived stores for the providers that
    /// are not active, so clearing never promotes an inactive provider's store
    /// into the cache.
    private static func transientWebsiteDataStore(
        for provider: LLMProvider
    ) -> WKWebsiteDataStore {
        if let cachedStore, cachedStore.provider == provider {
            return cachedStore.store
        }
        return WKWebsiteDataStore(forIdentifier: dataStoreIdentifier(for: provider))
    }

    private func teardownObservers() {
        titleObserver?.invalidate()
        progressObserver?.invalidate()
        titleObserver = nil
        progressObserver = nil
        backObserver?.invalidate()
        forwardObserver?.invalidate()
        urlObserver?.invalidate()
        loadingObserver?.invalidate()
        backObserver = nil
        forwardObserver = nil
        urlObserver = nil
        loadingObserver = nil
    }

    private func setupObservers() {
        teardownObservers()

        wkWebView.navigationDelegate = browserCoordinator
        wkWebView.uiDelegate = browserCoordinator
        // All six callbacks read the current value on the next main queue
        // turn, so KVO need not capture a new value with each notification.
        titleObserver = wkWebView.observe(\.title, options: []) { [weak self] view, _ in
            DispatchQueue.main.async {
                guard let self, view === self.wkWebView, self.documentCommitted else { return }
                self.refreshTitle()
            }
        }
        progressObserver = wkWebView.observe(\.estimatedProgress, options: []) { [weak self] view, _ in
            DispatchQueue.main.async {
                guard let self, view === self.wkWebView, self.isLoading else { return }
                let progress = view.estimatedProgress
                if progress != self.loadProgress { self.loadProgress = progress }
            }
        }

        // Change deliveries only. Every caller registers these against a freshly
        // built WKWebView whose state the model has already seeded —
        // resetNavigationState on the rebuild paths, the declared defaults in
        // init — so .initial would only re-assert known values, and for
        // isLoading it would assert the wrong one (a new webview reports false
        // while a load is about to start).
        //
        // Same-value writes are skipped: @Observable's setter notifies
        // unconditionally, and a redundant canGoBack write rebuilds the whole
        // App Scene command tree.
        backObserver = wkWebView.observe(\.canGoBack, options: []) {
            [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, webView === self.wkWebView else { return }
                let canGoBack = !self.isAtHome && webView.canGoBack
                if canGoBack != self.canGoBack { self.canGoBack = canGoBack }
            }
        }
        forwardObserver = wkWebView.observe(\.canGoForward, options: []) {
            [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, webView === self.wkWebView else { return }
                let canGoForward = webView.canGoForward
                if canGoForward != self.canGoForward {
                    self.canGoForward = canGoForward
                }
            }
        }
        loadingObserver = wkWebView.observe(\.isLoading, options: []) {
            [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, webView === self.wkWebView else { return }
                let isLoading = webView.isLoading && self.loadFailure == nil
                if isLoading != self.isLoading {
                    self.isLoading = isLoading
                    if !isLoading, !self.webModeActive { self.updateSessionVisibility() }
                }
            }
        }
        urlObserver = wkWebView.observe(\.url, options: []) {
            [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, webView === self.wkWebView, let url = webView.url else { return }
                let atHome = self.adapter.isHomeSurface(url)
                if atHome != self.isAtHome { self.isAtHome = atHome }
                let canGoBack = !atHome && webView.canGoBack
                if canGoBack != self.canGoBack { self.canGoBack = canGoBack }
            }
        }
    }

    private func performPendingPrivateChatIfReady() {
        guard pendingPrivateChatProvider == provider, privateChatStatus == .requesting,
              let url = wkWebView.url, adapter.classify(url) == .application,
              !adapter.privateChatStartsAtHome || adapter.isHomeSurface(url) else { return }
        pendingPrivateChatProvider = nil
        adapter.activatePrivateChat(in: wkWebView)
    }
}
