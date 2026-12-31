//
//  AppCoordinator.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI
import AppKit

extension Notification.Name {
    static let openMainWindow = Notification.Name("openMainWindow")
}

@MainActor
@Observable
final class AppCoordinator {
    /// The one coordinator for the process. The global hotkey handler runs
    /// outside SwiftUI's view graph and needs a stable reference; anything
    /// resolved per-call there would build a second coordinator, and with it a
    /// second WebView and Chat Bar panel.
    static let shared = AppCoordinator()

    private var chatBar: ChatBarPanel?
    private static weak var attachedMainWindow: NSWindow?
    @ObservationIgnored private var providerSwitchTask: Task<Void, Never>?
    @ObservationIgnored private weak var providerSwitchSheet: NSWindow?
    private(set) var isConfirmingProviderSwitch = false
    @ObservationIgnored private var mainToolbarDelegate: MainToolbarDelegate?
    @ObservationIgnored private weak var toolbarWindow: NSWindow?
    // AppKit synchronizes equal identifiers across windows and only autosaves
    // to the standard suite. Isolate coordinators using another defaults suite.
    private let toolbarNamespace: String
    @ObservationIgnored
    private var findBar: FindBarController?
    @ObservationIgnored
    private var downloadsPopover: NSPopover?
    /// Written once in `init` and read only by `deinit`, which is nonisolated.
    @ObservationIgnored
    nonisolated(unsafe) private var openMainWindowObserver: NSObjectProtocol?
    /// Runs against the main window the moment its root view attaches, so a
    /// newly created window can be placed without polling for its arrival.
    @ObservationIgnored private var pendingWindowAttachAction: ((NSWindow) -> Void)?

    // A native-only launch should not allocate a browser, install website
    // scripts or open a persistent site data store.
    @ObservationIgnored private(set) var webSession: WebViewModel?
    var webViewModel: WebViewModel {
        if let webSession { return webSession }
        let model = WebViewModel(preload: mode == .web)
        if mode != .web { model.setWebModeActive(false) }
        model.onDidSuspend = { [weak self] in
            if self?.mode == .web { self?.releaseChatBarIfIdle() }
        }
        webSession = model
        return model
    }

    let native: NativeComposer
    private(set) var replyActivity: NativeReplyActivity?
    @ObservationIgnored private var replyFocusObservers: [NotificationCenter.ObservationToken] = []
    private(set) var mode: ChatMode?
    var showingSetup = false
    var showingWelcome = false
    private let defaults: UserDefaults
    var isNative: Bool { mode == .native }
    var isPrivate: Bool { isNative ? native.isTemporary : mode == .web && webViewModel.isInPrivateChat }
    var privateChatTitle: String {
        if isNative { return native.isTemporary ? "Exit Temporary Chat" : "Temporary Chat" }
        return isPrivate ? "Exit Private Chat" : "Private Chat"
    }
    var interfaceLocked: Bool { showingWelcome || isConfirmingProviderSwitch || (isNative && native.generating) }

    /// Assigned from both MainWindowView and MenuBarView onAppear; last writer
    /// wins deliberately, since each captures `openWindow` from its own scene.
    /// No view reads this, so it is untracked — a future body read would not
    /// invalidate.
    @ObservationIgnored
    var openWindowAction: ((String) -> Void)?
    var alwaysOnTop = UserDefaults.standard.bool(
        forKey: UserDefaultsKeys.alwaysOnTop.rawValue
    )

    var activeProvider: LLMProvider { mode == .web ? webViewModel.provider : native.provider }
    var capabilities: ProviderCapabilities {
        switch mode {
        case nil: []
        case .web: webViewModel.capabilities
        case .native: [.newChat, .privateChat, .sidebar]
        }
    }
    var canGoBack: Bool { mode == .web && webViewModel.canGoBack }
    var canGoForward: Bool { mode == .web && webViewModel.canGoForward }

    init(defaults: UserDefaults = .standard, native: NativeComposer? = nil) {
        self.defaults = defaults
        toolbarNamespace = defaults === UserDefaults.standard ? "" : UUID().uuidString + "."
        let savedMode = defaults.string(forKey: ChatMode.key).flatMap(ChatMode.init(rawValue:))
        mode = savedMode
        self.native = native ?? NativeComposer(defaults: defaults)
        // Opening a conversation from history can also change the native provider.
        self.native.onProviderChange = { [weak self] in
            guard let self, self.isNative else { return }
            self.rebuildMainToolbar()
            self.chatBar?.providerDidSwitch()
        }
        if savedMode == .web { _ = webViewModel }
        if savedMode == .native { self.native.activate() }
        openMainWindowObserver = NotificationCenter.default.addObserver(
            forName: .openMainWindow,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openMainWindow()
            }
        }
    }

    deinit {
        if let openMainWindowObserver {
            NotificationCenter.default.removeObserver(openMainWindowObserver)
        }
    }

    // MARK: - What's new

    var needsWelcome: Bool { !defaults.bool(forKey: UserDefaultsKeys.hasSeenWelcome20.rawValue) }

    func presentWelcomeIfNeeded() {
        guard needsWelcome, !showingSetup, !interfaceLocked, !native.presented else { return }
        showingWelcome = true
    }

    func welcomeDidAppear() {
        defaults.set(true, forKey: UserDefaultsKeys.hasSeenWelcome20.rawValue)
    }

    var canShowWhatsNew: Bool { !showingSetup && !showingWelcome && !isConfirmingProviderSwitch }

    func showWhatsNew() {
        guard canShowWhatsNew else { return }
        openMainWindow { [weak self] window in
            guard window.attachedSheet == nil else { return }
            self?.showingWelcome = true
        }
    }

    // MARK: - Reply status

    private var allowsReplyActivity: Bool {
        mode?.usesLiveActivities == true &&
        defaults.object(forKey: UserDefaultsKeys.nativeLiveActivities.rawValue) as? Bool != false
    }

    func testReplyActivity() {
        guard allowsReplyActivity, !native.generating else { return }
        updateReplyVisibility()
        replyActivity?.test(provider: native.provider, chatID: native.chat.id)
    }

    func attachReplyActivity(_ activity: NativeReplyActivity) {
        replyActivity?.dismiss()
        replyActivity = activity
        native.onDiscardChat = { [weak activity] id in
            if activity?.turn?.chatID == id { activity?.dismiss() }
        }
        native.onReplyActivity = { [weak self] event in
            guard let self else { return }
            guard self.allowsReplyActivity else { self.replyActivity?.dismiss(); return }
            if event.phase == .loading { self.updateReplyVisibility() }
            self.replyActivity?.receive(event)
        }
        observeReplyFocus()
    }

    // The nonactivating Chat Bar can be the only visible chat while another
    // app owns the menu bar. Conversely, minimizing the last window can leave
    // Thinspace active with no chat on screen.
    private func updateReplyVisibility(leaving window: NSWindow? = nil, resigning: Bool = false) {
        guard let replyActivity else { return }
        func visible(_ candidate: NSWindow?) -> Bool {
            guard let candidate, candidate !== window else { return false }
            return candidate.isVisible && !candidate.isMiniaturized
        }
        let panelOpen = chatBar?.shouldDismissOnToggle == true && visible(chatBar)
        let focused = !resigning && NSApp.isActive && (visible(toolbarWindow) ||
            (NSApp.keyWindow !== chatBar && visible(NSApp.keyWindow)))
        replyActivity.setChatVisible(!NSApp.isHidden && (panelOpen || focused))
    }

    private func observeReplyFocus() {
        guard replyFocusObservers.isEmpty else { return }
        let center = NotificationCenter.default
        // Request during the transition. Once the last window has disappeared
        // ActivityKit can reject a new request with a visibility error.
        replyFocusObservers = [
            center.addObserver(of: NSApplication.self, for: .willResignActive) { [weak self] _ in
                self?.updateReplyVisibility(resigning: true)
            },
            center.addObserver(of: NSApplication.self, for: .willHide) { [weak self] _ in
                self?.replyActivity?.setChatVisible(false)
            },
            center.addObserver(of: NSApplication.self, for: .didBecomeActive) { [weak self] _ in
                self?.updateReplyVisibility()
            },
            center.addObserver(of: NSApplication.self, for: .didUnhide) { [weak self] _ in
                self?.updateReplyVisibility()
            },
            center.addObserver(of: NSWindow.self, for: .willMiniaturize) { [weak self] message in
                self?.updateReplyVisibility(leaving: message.window)
            },
            center.addObserver(of: NSWindow.self, for: .willClose) { [weak self] message in
                self?.updateReplyVisibility(leaving: message.window)
            },
            center.addObserver(of: NSWindow.self, for: .didDeminiaturize) { [weak self] _ in
                self?.updateReplyVisibility()
            },
            center.addObserver(of: NSWindow.self, for: .didBecomeKey) { [weak self] _ in
                self?.updateReplyVisibility()
            }
        ]
    }

    func openReply(_ url: URL) {
        guard isNative, let id = replyActivity?.chatID(for: url) else { return }
        showingWelcome = false
        if native.chat.id != id {
            guard !native.isTemporary, !native.generating,
                  let saved = native.conversations.first(where: { $0.id == id }) else { return }
            native.open(saved)
        }
        if replyActivity?.current?.phase != .loading { replyActivity?.dismiss() }
        openMainWindow()
    }

    // MARK: - Provider

    func selectMode(_ next: ChatMode, nativeProvider: LLMProvider? = nil) {
        guard !interfaceLocked else { return }
        showingSetup = false
        if mode == next {
            if next == .native {
                if let nativeProvider, nativeProvider != native.provider { switchProvider(to: nativeProvider) }
                else { native.refresh() }
            }
            return
        }
        let wasFloating = chatBar?.shouldDismissOnToggle == true
        providerSwitchTask?.cancel()
        closeFindBar(restoreFocus: false)
        downloadsPopover?.performClose(nil)
        if let bar = chatBar {
            endChatBarSummon()
            bar.dismissImmediately()
            releaseChatBarIfIdle()
        }
        mode = next
        defaults.set(next.rawValue, forKey: ChatMode.key)
        if !next.usesLiveActivities { replyActivity?.dismiss() }
        if defaults === UserDefaults.standard {
            let hideDock = !next.usesLiveActivities && defaults.bool(forKey: UserDefaultsKeys.hideDockIcon.rawValue)
            NSApp.setActivationPolicy(hideDock ? .accessory : .regular)
        }
        if next == .web {
            webViewModel.setWebModeActive(true)
        } else {
            webSession?.setWebModeActive(false)
            native.activate(selecting: nativeProvider)
        }
        rebuildMainToolbar()
        if wasFloating { showChatBar() }
    }

    func showSetup() {
        guard !interfaceLocked else { return }
        openMainWindow()
        if mode != nil { showingSetup = true }
    }

    func switchProvider(to provider: LLMProvider) {
        guard mode != nil, !interfaceLocked else { return }
        if isNative {
            guard native.provider != provider else { return }
            native.switchProvider(provider)
            return
        }
        providerSwitchTask?.cancel()
        providerSwitchTask = nil
        let source = activeProvider
        guard provider != source else { return }

        let origin = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow
        providerSwitchTask = Task { [weak self, weak origin] in
            guard let self, !Task.isCancelled else { return }
            let hasDraft = await self.webViewModel.hasUnsentDraft()
            guard !Task.isCancelled, self.activeProvider == source else { return }
            self.providerSwitchTask = nil

            if hasDraft {
                self.confirmProviderSwitch(to: provider, from: source, in: origin)
            } else {
                self.applyProviderSwitch(to: provider)
            }
        }
    }

    private func confirmProviderSwitch(
        to provider: LLMProvider,
        from source: LLMProvider,
        in origin: NSWindow?
    ) {
        let present: (NSWindow) -> Void = { [weak self] window in
            guard let self else { return }
            let alert = NSAlert()
            alert.messageText = "Switch to \(provider.displayName)?"
            alert.informativeText = "Switching providers will discard any unsent draft in \(source.displayName)."
            let discard = alert.addButton(withTitle: "Discard Draft and Switch")
            discard.hasDestructiveAction = true
            discard.keyEquivalent = ""
            let cancel = alert.addButton(withTitle: "Cancel")
            alert.layout()
            let sheet = alert.window
            sheet.defaultButtonCell = cancel.cell as? NSButtonCell
            self.providerSwitchSheet = sheet

            let escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak sheet] event in
                if let sheet, event.window === sheet, event.charactersIgnoringModifiers == "\u{1b}",
                   let parent = sheet.sheetParent {
                    parent.endSheet(sheet, returnCode: .cancel)
                    return nil
                }
                return event
            }
            alert.beginSheetModal(for: window) { [weak self] response in
                if let escapeMonitor {
                    NSEvent.removeMonitor(escapeMonitor)
                }
                guard let self else { return }
                self.providerSwitchSheet = nil
                self.isConfirmingProviderSwitch = false
                guard response == .alertFirstButtonReturn, self.activeProvider == source else { return }
                self.applyProviderSwitch(to: provider)
            }
        }

        let visibleWindow = [origin, Self.mainWindow(), chatBar].compactMap { $0 }
            .first { $0.isVisible && !$0.isMiniaturized }
        if let visibleWindow {
            isConfirmingProviderSwitch = true
            NSApp.activate(ignoringOtherApps: true)
            present(visibleWindow)
        } else if Self.mainWindow() != nil || openWindowAction != nil {
            isConfirmingProviderSwitch = true
            openMainWindow(whenReady: present)
        }
    }

    private func cancelProviderSwitchSheet(in window: NSWindow) {
        if let sheet = providerSwitchSheet, sheet.sheetParent === window {
            window.endSheet(sheet, returnCode: .cancel)
        }
    }

    private func applyProviderSwitch(to provider: LLMProvider) {
        closeFindBar(restoreFocus: false)
        downloadsPopover?.performClose(nil)

        webViewModel.switchProvider(to: provider)
        rebuildMainToolbar()
        // providerDidSwitch() is what repaints the Chat Bar tint; it must
        // accompany every webViewModel.switchProvider(to:) call.
        chatBar?.providerDidSwitch()
    }

    // MARK: - Navigation

    func goBack() { webViewModel.goBack() }
    func goForward() { webViewModel.goForward() }
    func goHome() { if mode == .web { webViewModel.loadHome() } }
    func reload() { if isNative { native.refresh() } else if mode == .web { webViewModel.reload() } }
    func openNewChat() {
        guard capabilities.contains(.newChat) else { return }
        openMainWindow()
        if isNative { native.newChat() } else { webViewModel.openNewChat() }
    }
    func openPrivateChat() {
        guard capabilities.contains(.privateChat) else { return }
        openMainWindow()
        if isNative { native.toggleTemporary() } else { webViewModel.openPrivateChat() }
    }
    func togglePrivateChat() {
        guard capabilities.contains(.privateChat) else { return }
        if chatBar?.shouldDismissOnToggle != true { openMainWindow() }
        if isNative { native.toggleTemporary() } else { webViewModel.startOrExitPrivateChat() }
    }
    func openNewProject() { webViewModel.openNewProject() }
    func openProjects() { webViewModel.loadProjects() }
    func openClaudeCode() { webViewModel.loadClaudeCode() }
    func toggleSidebar() {
        if isNative {
            if !native.isTemporary {
                if chatBar?.shouldDismissOnToggle == true { openMainWindow() }
                native.showingHistory.toggle()
                if !native.showingHistory { native.requestFocus() }
            }
        } else if mode == .web { webViewModel.toggleSidebar() }
    }
    func openProviderSettings() { webViewModel.openProviderSettings() }

    func searchNativeChats() {
        guard isNative, !native.isTemporary, !showingSetup else { return }
        native.setPickerOpen(false)
        native.showingHistory = true
        native.focusHistorySearch = true
        if chatBar?.shouldDismissOnToggle == true { openMainWindow() }
    }

    // MARK: - Find in Page

    func showFindBar() {
        guard mode == .web else { return }
        openMainWindow { [weak self] window in
            guard let self else { return }
            if let findBar, findBar.isAttached(to: window) {
                findBar.focusSearch()
                return
            }
            closeFindBar(restoreFocus: false)
            let findBar = FindBarController(webViewModel: webViewModel) { [weak self] in
                self?.closeFindBar()
            }
            self.findBar = findBar
            findBar.show(in: window)
        }
    }

    func findAgain(forward: Bool) {
        if let findBar, findBar.isVisible {
            findBar.findAgain(forward: forward)
        } else {
            showFindBar()
        }
    }

    private func closeFindBar(restoreFocus: Bool = true) {
        findBar?.close(restoreFocus: restoreFocus)
        findBar = nil
    }

    func showDownloads() {
        guard mode == .web else { return }
        if downloadsPopover?.isShown == true {
            downloadsPopover?.performClose(nil)
            return
        }
        openMainWindow { [weak self] window in
            guard let self else { return }
            let popover = NSPopover()
            popover.behavior = .transient
            popover.delegate = mainToolbarDelegate
            popover.contentViewController = NSHostingController(
                rootView: DownloadsView(center: webViewModel.downloads)
            )
            downloadsPopover = popover

            let item = window.toolbar?.visibleItems?.first { $0.itemIdentifier == .aiDownloads }
            if let button = item?.view {
                popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
            } else if let content = window.contentView {
                let anchor = NSRect(x: content.bounds.maxX - 20, y: content.bounds.maxY, width: 1, height: 1)
                popover.show(relativeTo: anchor, of: content, preferredEdge: .minY)
            }
        }
    }

    fileprivate func downloadsPopoverDidClose(_ popover: NSPopover) {
        if downloadsPopover === popover {
            downloadsPopover = nil
        }
    }

    // MARK: - Toolbar

    /// Attaches the capability-driven toolbar for the active provider. Each
    /// provider gets its own autosaved customization layout.
    func attachMainToolbar(to window: NSWindow) {
        Self.attachedMainWindow = window
        toolbarWindow = window
        let onReady = pendingWindowAttachAction
        pendingWindowAttachAction = nil
        defer { onReady?(window) }

        // SwiftUI can reattach the same window and toolbar after changing scenes.
        // Keep the title for the Window menu and VoiceOver, hidden in the titlebar.
        if window.titleVisibility != .hidden { window.titleVisibility = .hidden }
        if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
        guard mode != nil else {
            window.toolbar = nil
            mainToolbarDelegate = nil
            return
        }
        let layout = isNative
            ? NSToolbar.Identifier("Thinspace.Native." + activeProvider.rawValue)
            : MainToolbarDelegate.toolbarIdentifier(for: activeProvider)
        let expectedIdentifier = toolbarNamespace + layout
        if let toolbar = window.toolbar, toolbar.identifier == expectedIdentifier,
           let mainToolbarDelegate, toolbar.delegate === mainToolbarDelegate { return }

        let delegate = MainToolbarDelegate(
            coordinator: self,
            provider: activeProvider,
            capabilities: capabilities, nativeMode: isNative
        )
        let toolbar = NSToolbar(identifier: expectedIdentifier)
        toolbar.delegate = delegate
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = toolbarNamespace.isEmpty
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        delegate.positionSidebar(in: toolbar)

        // A transparent, full-size-content titlebar is what gives the toolbar
        // its Liquid Glass treatment: the material needs the window surface
        // behind it to cast a shadow and refract. An opaque titlebar flattens
        // the pills into plain buttons.
        //
        // The web content is kept out from under it by the safe area in
        // MainWindowView, not by shrinking the titlebar — provider pages put
        // their own controls at the top and those collided with the toolbar.
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)

        mainToolbarDelegate = delegate
    }

    private func rebuildMainToolbar() {
        guard let window = toolbarWindow else { return }
        attachMainToolbar(to: window)
    }

    // MARK: - Zoom

    func zoomIn() { zoom(.larger) { $0.zoomIn() } }
    func zoomOut() { zoom(.smaller) { $0.zoomOut() } }
    func resetZoom() { zoom(.reset) { $0.resetZoom() } }

    private func zoom(_ adjustment: NativeTextSize.Adjustment, web: (WebViewModel) -> Void) {
        switch mode {
        case .native: NativeTextSize.adjust(adjustment, in: defaults)
        case .web: web(webViewModel)
        case nil: break
        }
    }

    func handleNativeZoom(_ event: NSEvent) -> Bool {
        guard isNative, let adjustment = NativeTextSize.shortcut(event),
              let window = event.window, window === Self.attachedMainWindow || window === chatBar,
              window.attachedSheet == nil else { return false }
        NativeTextSize.adjust(adjustment, in: defaults)
        return true
    }

    /// Settings write path. Deliberately does not resume a suspended session;
    /// the persisted value is applied when the web view is rebuilt.
    func setPageZoom(_ zoom: Double) { webViewModel.setZoom(zoom) }

    // MARK: - Always on Top

    func toggleAlwaysOnTop() {
        alwaysOnTop.toggle()
        UserDefaults.standard.set(
            alwaysOnTop,
            forKey: UserDefaultsKeys.alwaysOnTop.rawValue
        )
        applyAlwaysOnTop()
    }

    func applyAlwaysOnTop() {
        Self.mainWindow()?.level = alwaysOnTop ? .floating : .normal
        // The Chat Bar is always floating by design.
    }

    // MARK: - Chat Bar

    func showChatBar() {
        guard mode != nil, !showingSetup else { openMainWindow(); return }
        showingWelcome = false
        InteractionMetrics.shared.beginSummon()
        if isNative { native.setPickerOpen(false) } else { webViewModel.resumeIfSuspended() }
        closeMainWindow()

        // Begun before the panel is presented, while the source app still holds
        // focus. Only the focus reads happen here; the rest of the walk runs
        // off the main thread while the panel appears.
        let generation = isNative ? native.draftRevision : webViewModel.beginComposerSession()
        let summonedMode = mode
        let capture = SelectionCaptureService.shared.beginCapture()

        let bar = prepareChatBar()
        bar.presentAnimated()
        updateReplyVisibility()
        bar.focusComposer()

        // Requested only after the composer focus is queued, which is itself
        // deferred a turn: the result lands on the main queue behind it, so
        // focusing cannot move the caret back off the top of the quotation. A
        // result that outlives this presentation is dropped.
        capture?.deliver { [weak self] selection in
            guard let self,
                  SelectionCaptureService.shared.isEnabled,
                  self.chatBar?.isKeyWindow == true,
                  self.chatBar?.shouldDismissOnToggle == true else { return }
            guard self.mode == summonedMode else { return }
            if self.isNative {
                if self.native.draftRevision == generation { self.native.capture(selection) }
            } else {
                self.webViewModel.insertCapturedSelection(selection, generation: generation)
            }
        }
    }

    private func ensureChatBar() -> ChatBarPanel {
        if let chatBar { return chatBar }

        let selectedMode = mode
        let session: ChatBarSession = isNative ? .native(native) : .web(webViewModel)
        let contentView = ChatBarView(
            session: session,
            onExpandToMain: { [weak self] in
                self?.expandToMainWindow()
            },
            onComposerLayout: { [weak self] height in
                DispatchQueue.main.async {
                    guard self?.mode == selectedMode else { return }
                    self?.chatBar?.updateComposerLayout(height: height)
                }
            }
        )
        let hostingView = NSHostingView(rootView: contentView)
        let bar = ChatBarPanel(
            contentView: hostingView,
            session: session,
            onRequestDismiss: { [weak self] in
                self?.hideChatBar()
            }
        )
        chatBar = bar
        return bar
    }

    private func prepareChatBar() -> ChatBarPanel {
        let wasCreated = chatBar == nil
        let bar = ensureChatBar()
        bar.prepareForPresentation()
        bar.positionForPresentation(force: wasCreated)
        return bar
    }

    func resetChatBarPosition() {
        chatBar?.positionForPresentation(force: true)
    }

    func setChatBarWidth(_ width: CGFloat) {
        guard let mode else { return }
        let native = mode == .native
        let key = (native ? UserDefaultsKeys.nativePanelWidth : .panelWidth).rawValue
        let target = ChatBarPanel.boundedWidth(width.rounded(), native: native)
        if defaults.double(forKey: key) != target { defaults.set(target, forKey: key) }
        chatBar?.applyContentWidth(target)
    }

    func hideChatBar() {
        endChatBarSummon()
        if let chatBar {
            cancelProviderSwitchSheet(in: chatBar)
            chatBar.dismissAnimated()
            updateReplyVisibility()
        }
    }

    private func endChatBarSummon() {
        InteractionMetrics.shared.endSummon()
        if mode == .web && chatBar?.isVisible == true {
            webViewModel.cancelPendingComposerActions()
        }
    }

    /// The panel and its whole hosting stack are only worth their memory while
    /// the session is live; once it suspends, a dismissed panel is released
    /// and rebuilt — indistinguishably — on the next summon. A panel the user
    /// has not dismissed is left alone and retried on the next suspension.
    private func releaseChatBarIfIdle() {
        guard let bar = chatBar, bar.isReleasableWhenIdle else { return }
        bar.prepareForIdleRelease()
        bar.delegate = nil
        // Without close() the panel stays in NSApp's window list and nothing
        // is reclaimed. applicationShouldTerminateAfterLastWindowClosed
        // returns false, so this cannot terminate the app.
        bar.close()
        chatBar = nil
        webSession?.onConversationStarted = nil
        webSession?.onPrivateChatStateChanged = nil
    }

    func closeMainWindow() {
        closeFindBar(restoreFocus: false)
        downloadsPopover?.performClose(nil)
        if let window = Self.mainWindow() {
            cancelProviderSwitchSheet(in: window)
            webSession?.cancelDialog(in: window)
            window.orderOut(nil)
        }
    }

    func toggleChatBar() {
        if let chatBar, chatBar.shouldDismissOnToggle {
            hideChatBar()
        } else {
            showChatBar()
        }
    }

    func expandToMainWindow() {
        let targetScreen = chatBar.flatMap { bar -> NSScreen? in
            let center = NSPoint(x: bar.frame.midX, y: bar.frame.midY)
            return NSScreen.screen(containing: center)
        } ?? NSScreen.main

        openMainWindow(on: targetScreen)
    }

    func openMainWindow(
        on targetScreen: NSScreen? = nil,
        whenReady: ((NSWindow) -> Void)? = nil
    ) {
        endChatBarSummon()
        if mode == .web { webViewModel.resumeIfSuspended() }
        if let chatBar, !chatBar.isReleasableWhenIdle {
            cancelProviderSwitchSheet(in: chatBar)
            chatBar.dismissImmediately()
        }
        if isNative && !native.focusHistorySearch { native.requestFocus() }

        let hideDockIcon = UserDefaults.standard.bool(
            forKey: UserDefaultsKeys.hideDockIcon.rawValue
        )
        if !hideDockIcon || mode?.usesLiveActivities == true {
            NSApp.setActivationPolicy(.regular)
        }

        if let window = Self.mainWindow() {
            if let targetScreen {
                centerWindow(window, on: targetScreen)
            }
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            whenReady?(window)
            window.level = alwaysOnTop ? .floating : .normal
        } else if let openWindowAction {
            if targetScreen != nil || whenReady != nil {
                let priorAction = pendingWindowAttachAction
                pendingWindowAttachAction = { [weak self] window in
                    guard let self else { return }
                    priorAction?(window)
                    if let targetScreen {
                        self.centerWindow(window, on: targetScreen)
                    }
                    self.applyAlwaysOnTop()
                    if let whenReady {
                        DispatchQueue.main.async { whenReady(window) }
                    }
                }
            }
            openWindowAction(Constants.mainWindowIdentifier)
            applyAlwaysOnTop()
        }

        NSApp.activate(ignoringOtherApps: true)
    }

    static func mainWindow() -> NSWindow? {
        let windows = NSApp.windows
        if let attachedMainWindow, windows.contains(where: { $0 === attachedMainWindow }) {
            return attachedMainWindow
        }
        return windows.first {
            ($0.identifier?.rawValue == Constants.mainWindowIdentifier ||
             $0.title == Constants.mainWindowTitle) && !($0 is NSPanel)
        }
    }

    private func centerWindow(_ window: NSWindow, on screen: NSScreen) {
        window.setFrameOrigin(screen.centerPoint(for: window.frame.size))
    }

}

extension AppCoordinator {
    struct Constants {
        /// The SwiftUI scene id of the main window. Both `openWindow(id:)` and
        /// the `mainWindow()` lookup key on this one value — they must agree,
        /// or "open main window" from the menu bar silently stops working.
        static let mainWindowIdentifier = "main"
        static let mainWindowTitle = "Thinspace"
    }
}

extension LLMProvider {
    var switchShortcut: Character {
        switch self {
        case .claude: "1"
        case .gemini: "2"
        case .chatgpt: "3"
        }
    }
}

// MARK: - NSToolbar Identifiers

/// These strings, and the toolbar identifier below, keep the app's pre-rename
/// "aichat" prefix on purpose: NSToolbar autosaves each user's customized
/// layout under them, and renaming would silently reset every saved toolbar.
extension NSToolbarItem.Identifier {
    static let aiBack = NSToolbarItem.Identifier("aichat.back")
    static let aiForward = NSToolbarItem.Identifier("aichat.forward")
    static let aiHome = NSToolbarItem.Identifier("aichat.home")
    static let aiNewChat = NSToolbarItem.Identifier("aichat.newChat")
    static let aiPrivateChat = NSToolbarItem.Identifier("aichat.privateChat")
    static let aiNewProject = NSToolbarItem.Identifier("aichat.newProject")
    static let aiProjects = NSToolbarItem.Identifier("aichat.projects")
    static let aiClaudeCode = NSToolbarItem.Identifier("aichat.claudeCode")
    static let aiSidebar = NSToolbarItem.Identifier("aichat.sidebar")
    static let aiSearch = NSToolbarItem.Identifier("aichat.search")
    static let aiAlwaysOnTop = NSToolbarItem.Identifier("aichat.alwaysOnTop")
    static let aiChatBar = NSToolbarItem.Identifier("aichat.chatBar")
    static let aiProviderSettings = NSToolbarItem.Identifier("aichat.providerSettings")
    static let aiProvider = NSToolbarItem.Identifier("aichat.provider")
    static let aiDownloads = NSToolbarItem.Identifier("aichat.downloads")
    static let aiMore = NSToolbarItem.Identifier("aichat.more")
}

/// Capability-driven toolbar for the active provider. A new instance is
/// created when the provider changes so unsupported items never leak between
/// provider layouts.
@MainActor
final class MainToolbarDelegate: NSObject, NSToolbarDelegate, NSToolbarItemValidation, NSMenuItemValidation, NSPopoverDelegate {
    private weak var coordinator: AppCoordinator?
    private let provider: LLMProvider
    private let capabilities: ProviderCapabilities
    private let nativeMode: Bool
    private var lastPinnedState: Bool?
    private var sidebarLabel: String { nativeMode ? "Toggle Chat History" : "Toggle Sidebar" }

    /// Keeps the pre-rename prefix: it is the autosave key for each
    /// provider's customized layout.
    static func toolbarIdentifier(for provider: LLMProvider) -> NSToolbar.Identifier {
        NSToolbar.Identifier("AIChatMainToolbar.\(provider.rawValue)")
    }

    init(
        coordinator: AppCoordinator,
        provider: LLMProvider,
        capabilities: ProviderCapabilities, nativeMode: Bool = false
    ) {
        self.nativeMode = nativeMode
        self.coordinator = coordinator
        self.provider = provider
        self.capabilities = capabilities
        super.init()
    }

    func toolbarDefaultItemIdentifiers(
        _ toolbar: NSToolbar
    ) -> [NSToolbarItem.Identifier] {
        if nativeMode { return [.aiSidebar, .aiProvider, .flexibleSpace, .aiNewChat, .aiChatBar, .aiMore] }
        var identifiers: [NSToolbarItem.Identifier] = capabilities.contains(.sidebar) ? [.aiSidebar] : []
        identifiers.append(contentsOf: [.aiBack, .aiProvider, .flexibleSpace])
        if capabilities.contains(.newChat) {
            identifiers.append(.aiNewChat)
        }
        identifiers.append(contentsOf: [.aiSearch, .aiDownloads, .aiMore])
        return identifiers
    }

    // AppKit restores the saved items when the toolbar attaches. Preserve the
    // user's ordering and spacers, including layouts saved before Web had a toggle.
    func positionSidebar(in toolbar: NSToolbar) {
        guard capabilities.contains(.sidebar) else { return }
        let current = toolbar.itemIdentifiers
        if current.first == .aiSidebar, !current.dropFirst().contains(.aiSidebar) { return }
        toolbar.itemIdentifiers = [.aiSidebar] + current.filter { $0 != .aiSidebar }
    }

    func toolbarImmovableItemIdentifiers(_ toolbar: NSToolbar) -> Set<NSToolbarItem.Identifier> {
        capabilities.contains(.sidebar) ? [.aiSidebar] : []
    }

    func toolbarAllowedItemIdentifiers(
        _ toolbar: NSToolbar
    ) -> [NSToolbarItem.Identifier] {
        if nativeMode {
            return [.aiSidebar, .aiProvider, .aiNewChat, .aiChatBar, .aiMore, .aiPrivateChat,
                    .aiAlwaysOnTop, .flexibleSpace, .space]
        }
        var identifiers: [NSToolbarItem.Identifier] = [
            .aiBack,
            .aiForward,
            .aiHome,
            .aiProvider,
            .aiSearch,
            .aiDownloads,
            .aiMore,
            .aiAlwaysOnTop,
            .aiChatBar,
            .space,
            .flexibleSpace
        ]

        if capabilities.contains(.newChat) {
            identifiers.append(.aiNewChat)
        }
        if capabilities.contains(.privateChat) {
            identifiers.append(.aiPrivateChat)
        }
        if capabilities.contains(.sidebar) {
            identifiers.append(.aiSidebar)
        }
        if capabilities.contains(.newProject) {
            identifiers.append(.aiNewProject)
        }
        if capabilities.contains(.projects) {
            identifiers.append(.aiProjects)
        }
        if capabilities.contains(.claudeCode) {
            identifiers.append(.aiClaudeCode)
        }
        if capabilities.contains(.providerSettings) {
            identifiers.append(.aiProviderSettings)
        }
        return identifiers
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch itemIdentifier {
        case .aiBack:
            return makeItem(
                itemIdentifier,
                symbol: "chevron.left",
                label: "Back",
                action: #selector(backAction)
            )
        case .aiForward:
            return makeItem(
                itemIdentifier,
                symbol: "chevron.right",
                label: "Forward",
                action: #selector(forwardAction)
            )
        case .aiHome:
            return makeItem(
                itemIdentifier,
                symbol: "house",
                label: "Home",
                action: #selector(homeAction)
            )
        case .aiProvider:
            return makeProviderItem()
        case .aiNewChat:
            let item = makeItem(
                itemIdentifier,
                symbol: "square.and.pencil",
                label: "New Chat",
                action: #selector(newChatAction)
            )
            if nativeMode { item.toolTip = "New Chat (⌘N)" }
            return item
        case .aiPrivateChat:
            let item = makeItem(
                itemIdentifier,
                symbol: "eye.slash",
                label: nativeMode ? "Temporary Chat" : "Private Chat",
                action: #selector(privateChatAction)
            )
            if nativeMode { updateTemporaryChatItem(item, initializing: true) }
            return item
        case .aiNewProject:
            return makeItem(
                itemIdentifier,
                symbol: "folder.badge.plus",
                label: "New Project",
                action: #selector(newProjectAction)
            )
        case .aiProjects:
            return makeItem(
                itemIdentifier,
                symbol: "folder",
                label: "Projects",
                action: #selector(projectsAction)
            )
        case .aiClaudeCode:
            return makeItem(
                itemIdentifier,
                symbol: "chevron.left.forwardslash.chevron.right",
                label: "Claude Code",
                action: #selector(claudeCodeAction)
            )
        case .aiSidebar:
            let item = makeItem(
                itemIdentifier,
                symbol: "sidebar.left",
                label: sidebarLabel,
                action: #selector(sidebarAction)
            )
            item.isNavigational = true
            item.visibilityPriority = .high
            return item
        case .aiSearch:
            return makeItem(
                itemIdentifier,
                symbol: "magnifyingglass",
                label: "Find on Page",
                action: #selector(findAction)
            )
        case .aiDownloads:
            return makeDownloadsItem(isInserted: flag)
        case .aiMore:
            return makeMoreItem()
        case .aiAlwaysOnTop:
            let pinned = coordinator?.alwaysOnTop ?? false
            lastPinnedState = pinned
            return makeItem(
                itemIdentifier,
                symbol: pinned ? "pin.fill" : "pin",
                label: "Always on Top",
                action: #selector(alwaysOnTopAction)
            )
        case .aiChatBar:
            return makeItem(
                itemIdentifier,
                symbol: nativeMode ? "rectangle.on.rectangle" : "bubble.left",
                label: "Chat Bar",
                action: #selector(chatBarAction)
            )
        case .aiProviderSettings:
            return makeItem(
                itemIdentifier,
                symbol: "gearshape",
                label: "\(provider.displayName) Settings",
                action: #selector(providerSettingsAction)
            )
        default:
            return nil
        }
    }

    private var canToggleSidebar: Bool {
        capabilities.contains(.sidebar) && (!nativeMode || coordinator?.native.isTemporary == false)
    }

    private func updateTemporaryChatItem(_ item: NSToolbarItem, initializing: Bool = false) {
        guard let coordinator else { return }
        let title = coordinator.privateChatTitle
        let changed = item.label != title
        guard initializing || changed else { return }
        item.toolTip = "\(title) (⇧⌘N)"
        guard changed else { return }
        item.label = title
        item.image = NSImage(systemSymbolName: coordinator.native.isTemporary ? "eye.slash.fill" : "eye.slash",
                             accessibilityDescription: title)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(sidebarAction): return canToggleSidebar
        case #selector(privateChatAction):
            if nativeMode, let coordinator, item.title != coordinator.privateChatTitle {
                item.title = coordinator.privateChatTitle
            }
            return coordinator?.interfaceLocked == false
        case #selector(switchProviderAction(_:)), #selector(modeAction), #selector(setupAction):
            return coordinator?.interfaceLocked == false
        default: return true
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case .aiBack:
            return coordinator?.canGoBack ?? false
        case .aiForward:
            return coordinator?.canGoForward ?? false
        case .aiAlwaysOnTop:
            let pinned = coordinator?.alwaysOnTop ?? false
            if pinned != lastPinnedState {
                lastPinnedState = pinned
                item.image = NSImage(
                    systemSymbolName: pinned ? "pin.fill" : "pin",
                    accessibilityDescription: "Always on Top"
                )
            }
            return true
        case .aiNewChat:
            return capabilities.contains(.newChat) && coordinator?.interfaceLocked != true
        case .aiPrivateChat:
            if nativeMode { updateTemporaryChatItem(item) }
            return capabilities.contains(.privateChat) && coordinator?.interfaceLocked != true
        case .aiSidebar:
            return canToggleSidebar
        case .aiNewProject:
            return capabilities.contains(.newProject)
        case .aiProjects:
            return capabilities.contains(.projects)
        case .aiClaudeCode:
            return capabilities.contains(.claudeCode)
        case .aiProviderSettings:
            return capabilities.contains(.providerSettings)
        default:
            return true
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let popover = notification.object as? NSPopover {
            coordinator?.downloadsPopoverDidClose(popover)
        }
    }

    // MARK: Actions

    @objc private func backAction() { coordinator?.goBack() }
    @objc private func forwardAction() { coordinator?.goForward() }
    @objc private func homeAction() { coordinator?.goHome() }
    @objc private func newChatAction() { coordinator?.openNewChat() }
    @objc private func privateChatAction() { coordinator?.openPrivateChat() }
    @objc private func newProjectAction() { coordinator?.openNewProject() }
    @objc private func projectsAction() { coordinator?.openProjects() }
    @objc private func claudeCodeAction() { coordinator?.openClaudeCode() }
    @objc private func sidebarAction() { coordinator?.toggleSidebar() }
    @objc private func alwaysOnTopAction() { coordinator?.toggleAlwaysOnTop() }
    @objc private func providerSettingsAction() {
        coordinator?.openProviderSettings()
    }
    @objc private func findAction() { coordinator?.showFindBar() }
    @objc private func downloadsAction() { coordinator?.showDownloads() }
    @objc private func switchProviderAction(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String, let provider = LLMProvider(rawValue: name) {
            coordinator?.switchProvider(to: provider)
        }
    }

    @objc private func modeAction() { coordinator?.selectMode(nativeMode ? .web : .native) }
    @objc private func setupAction() { coordinator?.showSetup() }

    @objc private func chatBarAction() {
        coordinator?.showChatBar()
    }

    // MARK: Item Factory

    private func makeItem(
        _ identifier: NSToolbarItem.Identifier,
        symbol: String,
        label: String,
        action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: label
        )
        item.isBordered = true
        item.target = self
        item.action = action
        return item
    }

    private func makeProviderItem() -> NSToolbarItem {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.bezelStyle = .toolbar
        let title = nativeMode ? provider.nativeName : provider.displayName
        button.addItem(withTitle: title)
        if nativeMode {
            button.imagePosition = .imageLeading
            button.item(at: 0)?.image = provider.nativeIcon
        }
        button.setAccessibilityLabel("Provider")
        button.setAccessibilityValue(title)
        for choice in LLMProvider.allCases {
            button.menu?.addItem(providerMenuItem(choice))
        }
        if let menu = button.menu { addModeItems(to: menu) }
        button.sizeToFit()

        let item = NSToolbarItem(itemIdentifier: .aiProvider)
        item.label = title
        item.paletteLabel = "Provider"
        item.toolTip = "Switch Provider"
        item.visibilityPriority = .high
        item.view = button

        let overflow = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        LLMProvider.allCases.forEach { menu.addItem(providerMenuItem($0)) }
        addModeItems(to: menu)
        overflow.submenu = menu
        item.menuFormRepresentation = overflow
        return item
    }

    private func addModeItems(to menu: NSMenu) {
        menu.addItem(.separator())
        menu.addItem(menuItem(nativeMode ? ChatMode.web.switchTitle : ChatMode.native.switchTitle,
                              symbol: nativeMode ? "globe" : "bubble.left.and.text.bubble.right",
                              action: #selector(modeAction)))
        menu.addItem(menuItem("Setup and Connections…", symbol: "gearshape", action: #selector(setupAction)))
    }

    private func providerMenuItem(_ choice: LLMProvider) -> NSMenuItem {
        let item = menuItem(nativeMode ? choice.nativeName : choice.displayName, action: #selector(switchProviderAction(_:)))
        if nativeMode { item.image = choice.nativeIcon }
        item.representedObject = choice.rawValue
        item.state = choice == provider ? .on : .off
        return item
    }

    private func makeDownloadsItem(isInserted: Bool) -> NSToolbarItem {
        let item = makeItem(
            .aiDownloads,
            symbol: "arrow.down.circle",
            label: "Downloads",
            action: #selector(downloadsAction)
        )
        let button = NSButton(image: item.image ?? NSImage(), target: self, action: item.action)
        button.bezelStyle = .toolbar
        button.setAccessibilityLabel("Downloads")
        button.sizeToFit()
        item.view = button
        item.menuFormRepresentation = menuItem("Downloads", action: #selector(downloadsAction))

        if isInserted, let center = coordinator?.webViewModel.downloads {
            observeDownloads(center, for: item)
        }
        return item
    }

    private func observeDownloads(_ center: DownloadCenter, for item: NSToolbarItem) {
        let (active, fraction) = withObservationTracking {
            let active = center.hasActiveDownloads
            return (active, active ? center.activeFractionCompleted : nil)
        } onChange: { [weak self, weak center, weak item] in
            Task { @MainActor in
                if let self, let center, let item {
                    self.observeDownloads(center, for: item)
                }
            }
        }
        let badge: NSItemBadge?
        let progress: String?
        if let fraction, fraction.isFinite {
            let percent = Int((fraction * 100).rounded())
            badge = .text("\(percent)%")
            progress = "\(percent)% complete"
        } else if active {
            badge = .indicator
            progress = "In progress"
        } else {
            badge = nil
            progress = nil
        }
        if item.badge != badge {
            item.badge = badge
        }
        let toolTip = progress.map { "Downloads (\($0))" } ?? "Downloads"
        if item.toolTip != toolTip {
            item.toolTip = toolTip
            item.view?.setAccessibilityHelp(progress)
        }
    }

    private func makeMoreItem() -> NSToolbarItem {
        let menu = NSMenu()
        if capabilities.contains(.privateChat) {
            menu.addItem(menuItem(nativeMode ? "Temporary Chat" : "Private Chat", symbol: "eye.slash", action: #selector(privateChatAction)))
        }
        if capabilities.contains(.sidebar) {
            menu.addItem(menuItem(sidebarLabel, symbol: "sidebar.left", action: #selector(sidebarAction)))
        }
        if capabilities.contains(.projects) {
            menu.addItem(menuItem("Projects", symbol: "folder", action: #selector(projectsAction)))
        }
        if capabilities.contains(.newProject) {
            menu.addItem(menuItem("New Project", symbol: "folder.badge.plus", action: #selector(newProjectAction)))
        }
        if capabilities.contains(.claudeCode) {
            menu.addItem(menuItem("Claude Code", symbol: "chevron.left.forwardslash.chevron.right", action: #selector(claudeCodeAction)))
        }
        if capabilities.contains(.providerSettings) {
            menu.addItem(menuItem("\(provider.displayName) Settings", symbol: "gearshape", action: #selector(providerSettingsAction)))
        }
        menu.addItem(.separator())
        menu.addItem(menuItem("Show Chat Bar", symbol: nativeMode ? "rectangle.on.rectangle" : "bubble.left",
                              action: #selector(chatBarAction)))

        addModeItems(to: menu)
        let item = NSMenuToolbarItem(itemIdentifier: .aiMore)
        item.label = "More"
        item.paletteLabel = "More"
        item.toolTip = "More Actions"
        item.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More Actions")
        item.menu = menu
        item.showsIndicator = false
        item.isBordered = true
        return item
    }

    private func menuItem(
        _ title: String,
        symbol: String? = nil,
        action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        if let symbol {
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        return item
    }
}
