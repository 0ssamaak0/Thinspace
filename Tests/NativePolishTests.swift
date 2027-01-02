//
//  NativePolishTests.swift
//  ThinspaceTests
//

import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Thinspace

@MainActor
final class NativePolishTests: XCTestCase {
    private func toolbarFixture(suite: String = "Thinspace.Tests." + UUID().uuidString) throws -> AppCoordinator {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: directory)
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        let catalog = AgentCatalog(workspace: NativeWorkspace(root: directory)) { _, _, _, _ in
            AgentInfo(availability: .missing)
        }
        let composer = NativeComposer(provider: .claude, catalog: catalog,
                                      store: NativeHistory(directory: directory), defaults: defaults)
        return AppCoordinator(defaults: defaults, native: composer)
    }

    private func toolbarWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func testEmptyToolbarSpaceReceivesTitleBarClicksInBothViews() async throws {
        let coordinator = try toolbarFixture()
        coordinator.welcomeDidAppear()
        coordinator.selectMode(.native)
        let window = toolbarWindow()
        window.setFrameOrigin(NSPoint(x: -7000, y: -7000))
        window.isExcludedFromWindowsMenu = true
        let host = NSHostingView(rootView: MainWindowView(coordinator: coordinator))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.close() }

        for mode in [ChatMode.native, .web] {
            if mode == .web {
                let browser = coordinator.webViewModel
                browser.navigationDidStart(browser.wkWebView)
                coordinator.selectMode(.web)
            }
            await Task.yield()
            // A reattached SwiftUI scene may already have the correct toolbar.
            window.titlebarAppearsTransparent = true
            coordinator.attachMainToolbar(to: window)
            window.layoutIfNeeded()
            XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
            XCTAssertTrue(window.toolbar?.isVisible == true)
            let top = window.frame.height
            let middle = CGPoint(x: window.frame.width / 2, y: (top + window.contentLayoutRect.maxY) / 2)
            let frameView = try XCTUnwrap(host.superview)
            let target = try XCTUnwrap(frameView.hitTest(frameView.convert(middle, from: nil)))
            // AppKit owns the double-click action, which can differ on each Mac.
            XCTAssertFalse(target.isDescendant(of: host))
            XCTAssertTrue(target.mouseDownCanMoveWindow)
        }
    }

    func testChatViewTitlesKeepExistingPreferences() {
        XCTAssertEqual(ChatMode.allCases, [.native, .web])
        XCTAssertEqual(ChatMode(rawValue: "native")?.title, "Default view")
        XCTAssertEqual(ChatMode(rawValue: "web")?.title, "Web [Legacy]")
        XCTAssertEqual(ChatMode.key, "chatInterface")
    }

    func testSettingsWidthRespectsTheActiveViewAndDoesNotOpenAnyWindows() throws {
        let suite = "Thinspace.Tests.Width." + UUID().uuidString
        let coordinator = try toolbarFixture(suite: suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let chat = UserDefaultsKeys.nativePanelWidth.rawValue
        let web = UserDefaultsKeys.panelWidth.rawValue
        coordinator.setChatBarWidth(520)
        XCTAssertNil(defaults.object(forKey: chat))
        XCTAssertNil(defaults.object(forKey: web))

        coordinator.selectMode(.native)
        coordinator.setChatBarWidth(508.6)
        XCTAssertEqual(defaults.integer(forKey: chat), 509)
        XCTAssertNil(defaults.object(forKey: web))
        XCTAssertNil(coordinator.webSession)

        let browser = coordinator.webViewModel
        browser.navigationDidStart(browser.wkWebView)
        coordinator.selectMode(.web)
        coordinator.setChatBarWidth(392)
        XCTAssertEqual(defaults.integer(forKey: web), 440)
        XCTAssertEqual(defaults.integer(forKey: chat), 509)
        coordinator.setChatBarWidth(750)
        coordinator.selectMode(.native)
        coordinator.setChatBarWidth(.infinity)
        XCTAssertEqual(defaults.integer(forKey: chat), 488)
        XCTAssertEqual(defaults.integer(forKey: web), 750)
        XCTAssertNil(defaults.object(forKey: UserDefaultsKeys.panelHeight.rawValue))
    }

    func testWelcomeWaitsForPresentationAndOnlyRunsOnce() throws {
        let suite = "Thinspace.Tests.Welcome." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = AppCoordinator(defaults: defaults)
        XCTAssertTrue(coordinator.needsWelcome)
        coordinator.showingSetup = true
        coordinator.presentWelcomeIfNeeded()
        XCTAssertFalse(coordinator.showingWelcome)
        coordinator.showingSetup = false
        coordinator.presentWelcomeIfNeeded()
        XCTAssertTrue(coordinator.showingWelcome)
        XCTAssertTrue(coordinator.interfaceLocked)
        XCTAssertTrue(coordinator.needsWelcome, "A request can be interrupted before the sheet appears")
        coordinator.selectMode(.native)
        XCTAssertNil(coordinator.mode)
        coordinator.welcomeDidAppear()
        coordinator.showingWelcome = false
        XCTAssertFalse(coordinator.interfaceLocked)
        XCTAssertFalse(coordinator.needsWelcome)
        let nextLaunch = AppCoordinator(defaults: defaults)
        nextLaunch.presentWelcomeIfNeeded()
        XCTAssertFalse(nextLaunch.showingWelcome)
        XCTAssertNil(nextLaunch.mode)
        XCTAssertNil(nextLaunch.webSession)
    }

    /// Simulate key status without taking focus from another app.
    private final class WelcomeTestWindow: NSWindow {
        var simulatedKey = false
        override var isKeyWindow: Bool { simulatedKey }
    }

    func testWelcomeSheetOpensOnFirstVisibleWindowAndStaysDismissed() async throws {
        let coordinator = try toolbarFixture()
        let window = WelcomeTestWindow(contentRect: NSRect(x: -7000, y: -7000, width: 900, height: 720),
                                       styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.contentView = NSHostingView(rootView: MainWindowView(coordinator: coordinator))
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.contentView = nil
            window.close()
        }
        let becameKey = NSWindow.didBecomeKeyNotification
        NotificationCenter.default.post(name: becameKey, object: window)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(coordinator.showingWelcome)
        XCTAssertTrue(coordinator.needsWelcome)
        window.orderBack(nil)
        window.simulatedKey = true
        NotificationCenter.default.post(name: becameKey, object: window)
        for _ in 0..<80 where window.attachedSheet == nil || coordinator.needsWelcome {
            try await Task.sleep(for: .milliseconds(25))
        }
        let sheet = try XCTUnwrap(window.attachedSheet)
        XCTAssertTrue(coordinator.showingWelcome)
        XCTAssertFalse(coordinator.needsWelcome)
        let expected = WelcomeView.Layout.current.size
        let actual = try XCTUnwrap(sheet.contentView?.bounds.size)
        XCTAssertEqual(actual.width, expected.width, accuracy: 3)
        XCTAssertEqual(actual.height, expected.height, accuracy: 3)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: sheet.windowNumber, context: nil,
                                                characters: "\r", charactersIgnoringModifiers: "\r",
                                                isARepeat: false, keyCode: 36))
        XCTAssertTrue(sheet.performKeyEquivalent(with: enter))
        for _ in 0..<80 where window.attachedSheet != nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(window.attachedSheet)
        NotificationCenter.default.post(name: becameKey, object: window)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(coordinator.showingWelcome)
        XCTAssertNil(coordinator.mode)
    }

    func testWelcomeArtworkFitsTheSheetAndYieldsToTheControlsOnSmallDisplays() throws {
        let desktop = WelcomeView.Layout(visibleSize: CGSize(width: 1440, height: 900))
        XCTAssertEqual(desktop.size, CGSize(width: 768, height: 576))
        let image = try XCTUnwrap(Bundle.main.image(forResource: "WelcomeLandscape"))
        XCTAssertEqual(image.size, CGSize(width: desktop.landscapeWidth, height: desktop.size.height))

        let small = WelcomeView.Layout(visibleSize: CGSize(width: 720, height: 520))
        XCTAssertTrue(small.showsLandscape)
        XCTAssertGreaterThanOrEqual(small.size.width - small.landscapeWidth, 380)
        XCTAssertLessThanOrEqual(small.size.height, 520 - 94)
        XCTAssertLessThanOrEqual(small.landscapeWidth, small.size.height * image.size.width / image.size.height)

        let narrow = WelcomeView.Layout(visibleSize: CGSize(width: 480, height: 460))
        XCTAssertFalse(narrow.showsLandscape)
        XCTAssertLessThan(narrow.size.width, 480)
        XCTAssertLessThan(narrow.size.height, 460)
    }

    func testIconMorphOpensTheIBeamAtTheOriginalSplit() throws {
        for name in ["WelcomeOriginal", "WelcomeIcon"] {
            let image = try XCTUnwrap(Bundle.main.image(forResource: name))
            XCTAssertEqual(image.size, CGSize(width: 136, height: 136))
        }
        let start = IconMorph.Frame(progress: 0)
        XCTAssertEqual(start.cursorOpacity, 0)
        XCTAssertEqual(start.finish, 0)
        XCTAssertEqual(start.cursor.size, CGSize(width: 40, height: 292))
        let end = IconMorph.Frame(progress: 1)
        XCTAssertEqual(end.finish, 1)
        XCTAssertEqual(end.cursor.size, CGSize(width: 124, height: 336))
        var previous = start.cursor
        for sample in 1...100 {
            let frame = IconMorph.Frame(progress: Double(sample) / 100)
            XCTAssertEqual(frame.cursor.midX, 392.32, accuracy: 0.001)
            XCTAssertEqual(frame.cursor.midY, 512, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(frame.cursor.width, previous.width)
            XCTAssertGreaterThanOrEqual(frame.cursor.height, previous.height)
            XCTAssertLessThanOrEqual(frame.finish, frame.cursorOpacity)
            XCTAssertTrue(frame.cursorMask.contains(CGPoint(x: 392.32, y: 512)))
            XCTAssertFalse(frame.cursorMask.contains(CGPoint(x: 352, y: 512)))
            XCTAssertFalse(frame.cursorMask.contains(CGPoint(x: 432, y: 512)))
            previous = frame.cursor
        }
    }

    func testProviderKeysAndCustomizableToolbar() throws {
        let coordinator = try toolbarFixture()
        XCTAssertEqual(LLMProvider.allCases.map(\.switchShortcut), ["1", "2", "3"])
        for provider in LLMProvider.allCases {
            let delegate = MainToolbarDelegate(
                coordinator: coordinator, provider: provider, capabilities: provider.capabilities
            )
            let toolbar = NSToolbar(identifier: MainToolbarDelegate.toolbarIdentifier(for: provider))
            let defaults = delegate.toolbarDefaultItemIdentifiers(toolbar)
            let allowed = delegate.toolbarAllowedItemIdentifiers(toolbar)
            XCTAssertTrue(Set(defaults).isSubset(of: Set(allowed)))
            for id in [NSToolbarItem.Identifier.aiProvider, .aiSearch, .aiMore, .aiDownloads] {
                XCTAssertTrue(defaults.contains(id))
                XCTAssertNotNil(delegate.toolbar(toolbar, itemForItemIdentifier: id, willBeInsertedIntoToolbar: true))
            }
            XCTAssertTrue(allowed.contains(.aiChatBar))
            XCTAssertEqual(allowed.contains(.aiProjects), provider == .claude)
        }
    }

    func testSidebarLeadsDefaultAndRestoredLayoutsWithoutReorderingCustomTools() throws {
        let coordinator = try toolbarFixture()
        let window = toolbarWindow()
        defer { window.close() }
        for mode in ChatMode.allCases {
            for provider in LLMProvider.allCases {
                let delegate = MainToolbarDelegate(
                    coordinator: coordinator, provider: provider,
                    capabilities: mode == .native ? [.newChat, .privateChat, .sidebar] : provider.capabilities,
                    nativeMode: mode == .native
                )
                let toolbar = NSToolbar(identifier: NSToolbar.Identifier(UUID().uuidString))
                toolbar.delegate = delegate
                window.toolbar = toolbar
                defer { window.toolbar = nil }
                let defaults = delegate.toolbarDefaultItemIdentifiers(toolbar)
                XCTAssertEqual(defaults.first, .aiSidebar)
                XCTAssertTrue(delegate.toolbarImmovableItemIdentifiers(toolbar).contains(.aiSidebar))
                let sidebar = try XCTUnwrap(delegate.toolbar(
                    toolbar, itemForItemIdentifier: .aiSidebar, willBeInsertedIntoToolbar: true
                ))
                XCTAssertTrue(sidebar.isNavigational)
                XCTAssertEqual(sidebar.visibilityPriority, .high)
                XCTAssertEqual(sidebar.label, mode == .native ? "Toggle Chat History" : "Toggle Sidebar")
                XCTAssertEqual(sidebar.toolTip, sidebar.label)
                XCTAssertNotNil(sidebar.action)

                let tools: [NSToolbarItem.Identifier] = [.aiChatBar, .space, .aiProvider, .flexibleSpace, .aiPrivateChat]
                for restored in [tools, tools + [.aiSidebar]] {
                    toolbar.itemIdentifiers = restored
                    delegate.positionSidebar(in: toolbar)
                    XCTAssertEqual(toolbar.itemIdentifiers, [.aiSidebar] + tools)
                    let leading = try XCTUnwrap(toolbar.items.first)
                    delegate.positionSidebar(in: toolbar)
                    XCTAssertTrue(toolbar.items.first === leading)
                }
            }
        }
    }

    func testModeAndHistoryChangesKeepTitleHiddenAndProviderCurrent() throws {
        let coordinator = try toolbarFixture()
        let window = toolbarWindow()
        defer { window.close() }
        window.title = "Fixture conversation"
        coordinator.attachMainToolbar(to: window)

        func checkToolbar(_ name: String) throws {
            XCTAssertEqual(window.titleVisibility, .hidden)
            XCTAssertEqual(window.title, "Fixture conversation")
            let toolbar = try XCTUnwrap(window.toolbar)
            XCTAssertTrue(toolbar.allowsUserCustomization)
            XCTAssertEqual(toolbar.itemIdentifiers.first, .aiSidebar)
            let provider = try XCTUnwrap(toolbar.items.first { $0.itemIdentifier == .aiProvider })
            let button = try XCTUnwrap(provider.view as? NSPopUpButton)
            XCTAssertEqual(button.item(at: 0)?.title, name)
            XCTAssertEqual(button.accessibilityLabel(), "Provider")
            XCTAssertEqual(provider.menuFormRepresentation?.title, name)
            let menu = try XCTUnwrap(provider.menuFormRepresentation?.submenu)
            XCTAssertEqual(menu.items.filter { $0.state == .on }.map(\.title), [name])
            let switchTitle = coordinator.isNative ? "Switch to Web [Legacy]" : "Switch to Default view"
            XCTAssertNotNil(menu.item(withTitle: switchTitle))
            if coordinator.isNative { XCTAssertNotNil(button.item(at: 0)?.image) }
        }

        // Simulate a started document before activation so Web never loads a provider home page.
        let web = coordinator.webViewModel
        web.navigationDidStart(web.wkWebView)
        window.titleVisibility = .visible
        coordinator.selectMode(.web)
        try checkToolbar(web.provider.displayName)
        XCTAssertNil(web.wkWebView.url)

        window.titleVisibility = .visible
        coordinator.selectMode(.native, nativeProvider: .claude)
        try checkToolbar("Claude")
        window.titleVisibility = .visible
        coordinator.attachMainToolbar(to: window)
        try checkToolbar("Claude")

        let chat = NativeChat(provider: .gemini, messages: [ChatMessage(role: .user, text: "Saved chat")])
        coordinator.native.open(chat)
        XCTAssertEqual(coordinator.native.chat.id, chat.id)
        XCTAssertEqual(coordinator.activeProvider, .gemini)
        try checkToolbar("Antigravity")
    }

    func testNativeChatSearchRespectsTemporaryModeAndLeavesTheDraftAlone() throws {
        let coordinator = try toolbarFixture()
        coordinator.selectMode(.native)
        let composer = coordinator.native
        composer.text = "A draft to keep"
        composer.setPickerOpen(true)
        coordinator.searchNativeChats()
        XCTAssertTrue(composer.showingHistory)
        XCTAssertTrue(composer.focusHistorySearch)
        XCTAssertFalse(composer.pickerOpen)
        XCTAssertEqual(composer.text, "A draft to keep")
        composer.focusHistorySearch = false
        coordinator.toggleSidebar()
        composer.toggleTemporary()
        coordinator.searchNativeChats()
        XCTAssertFalse(composer.showingHistory)
        XCTAssertFalse(composer.focusHistorySearch)
        composer.toggleTemporary()
        XCTAssertEqual(composer.text, "A draft to keep")
        XCTAssertNil(coordinator.webSession)
    }

    func testNativeMenuMarksAreBundledAndChatGPTUsesWhite() {
        for agent in LLMProvider.allCases {
            let icon = agent.nativeIcon
            XCTAssertTrue(icon.isValid)
            XCTAssertFalse(icon.isTemplate)
            XCTAssertEqual(icon.size, NSSize(width: 16, height: 16))
        }
        XCTAssertEqual(LLMProvider.chatgpt.accent, .white)
        XCTAssertEqual(LLMProvider.chatgpt.surfaceTint, .primary)
    }

    func testRetryDestinationStaysWithTheProvider() throws {
        let adapter = ClaudeProviderAdapter()
        let page = try XCTUnwrap(URL(string: "https://claude.ai/chat/123"))
        let failure = BrowserFailure.navigation(URLError(.notConnectedToInternet), fallback: page, adapter: adapter)
        XCTAssertEqual(failure?.retryURL, page)
        XCTAssertEqual(failure?.symbol, "wifi.slash")
        XCTAssertNil(BrowserFailure.navigation(URLError(.cancelled), fallback: page, adapter: adapter))
        let download = NSError(domain: "WebKitErrorDomain", code: 102)
        XCTAssertNil(BrowserFailure.navigation(download, fallback: page, adapter: adapter))
        for url in ["https://accounts.google.com/login", "https://external.test/", "http://claude.ai/"] {
            XCTAssertNil(BrowserFailure.terminated(URL(string: url), adapter: adapter).retryURL)
        }
    }

    func testFailureAndStaleCallbacks() {
        let model = WebViewModel(provider: .claude, preload: false)
        let webView = model.wkWebView
        XCTAssertNotNil(webView.navigationDelegate)
        XCTAssertNotNil(webView.uiDelegate)
        model.navigationDidStart(webView)
        model.navigationDidFail(webView, error: URLError(.cancelled))
        XCTAssertNil(model.loadFailure)
        model.navigationDidFail(webView, error: URLError(.timedOut))
        XCTAssertNotNil(model.loadFailure)
        XCTAssertFalse(model.isLoading)
        model.navigationDidStart(webView)
        XCTAssertNil(model.loadFailure)
        model.contentProcessDidTerminate(WKWebView())
        XCTAssertNil(model.loadFailure)
        model.contentProcessDidTerminate(webView)
        XCTAssertNotNil(model.loadFailure)
        XCTAssertFalse(model.isLoading)
    }

    func testPrivateStatusRequiresConfirmation() {
        let model = WebViewModel(provider: .gemini, preload: false)
        var tintChanges: [Bool] = []
        model.onPrivateChatStateChanged = { tintChanges.append($0) }
        model.openPrivateChat()
        XCTAssertEqual(model.privateChatStatus, .requesting)
        model.handlePrivateChatState(false)
        XCTAssertEqual(model.privateChatStatus, .requesting)
        XCTAssertFalse(model.isInPrivateChat)
        model.privateChatActivationFailed()
        XCTAssertEqual(model.privateChatStatus, .unconfirmed)
        XCTAssertTrue(tintChanges.isEmpty)
        model.dismissPrivateChatWarning()
        XCTAssertEqual(model.privateChatStatus, .inactive)
        model.handlePrivateChatState(true)
        XCTAssertEqual(model.windowTitle, "Private Chat")
        model.privateChatActivationFailed()
        XCTAssertTrue(model.isInPrivateChat)
        model.handlePrivateChatState(false)
        XCTAssertEqual(tintChanges, [true, false])
    }

    /// The HTTP-looking base URL establishes the fixture's document origin.
    /// No external resources, requests or real messages are involved.
    func testFocusAndCaptureBeforeEditorMountAndDetectDraft() async throws {
        let model = WebViewModel(provider: .claude, preload: false)
        let view = model.wkWebView
        view.frame = NSRect(x: 0, y: 0, width: 500, height: 250)
        let generation = model.beginComposerSession()
        model.focusComposer()
        model.insertCapturedSelection(
            CapturedSelection(text: "example", appName: "Preview", documentLabel: nil),
            generation: generation
        )
        view.loadHTMLString("""
            <title>Fixture conversation</title><main></main>
            <script>
                setTimeout(() => {
                    const editor = document.createElement('textarea');
                    editor.dataset.testid = 'chat-input';
                    document.querySelector('main').appendChild(editor);
                }, 75);
            </script>
            """, baseURL: URL(string: "https://claude.ai/chat/fixture"))
        try await waitForPage(view, condition: "document.activeElement?.value?.includes('example') === true")
        XCTAssertEqual(model.windowTitle, "Fixture conversation")
        let hasDraft = await model.hasUnsentDraft()
        XCTAssertTrue(hasDraft)
        let offset = try await view.evaluateJavaScript("document.activeElement.selectionStart") as? Int
        XCTAssertEqual(offset, 0)
        _ = try await view.evaluateJavaScript("document.activeElement.value = ''")
        let hasClearedDraft = await model.hasUnsentDraft()
        XCTAssertFalse(hasClearedDraft)
    }

    func testDismissalCancelsPendingFocusAndSelection() async throws {
        let model = WebViewModel(provider: .chatgpt, preload: false)
        let generation = model.beginComposerSession()
        model.focusComposer()
        model.insertCapturedSelection(
            CapturedSelection(text: "example", appName: "Preview", documentLabel: nil),
            generation: generation
        )
        model.cancelPendingComposerActions()
        let view = model.wkWebView
        view.loadHTMLString("<textarea id='prompt-textarea'></textarea>", baseURL: URL(string: "https://chatgpt.com/"))
        try await waitForPage(view, condition: "!!document.querySelector('#prompt-textarea') && document.readyState === 'complete'")
        let untouched = try await view.evaluateJavaScript("""
            document.activeElement !== document.querySelector('textarea') && !document.querySelector('textarea').value
            """) as? Bool
        XCTAssertEqual(untouched, true)
    }

    func testCaptureCanReachFirstCommitButNotAReplacementDocument() async {
        let model = WebViewModel(provider: .claude, preload: false)
        let view = model.wkWebView
        let generation = model.beginComposerSession()
        model.navigationDidStart(view)
        XCTAssertEqual(model.composerGeneration, generation)
        model.navigationDidCommit(view)
        model.navigationDidStart(view)
        XCTAssertNotEqual(model.composerGeneration, generation)
        model.insertCapturedSelection(
            CapturedSelection(text: "stale", appName: "Preview", documentLabel: nil),
            generation: generation
        )
        let pending = await model.hasUnsentDraft()
        XCTAssertFalse(pending)
    }

    func testTranscriptHeadingCannotConfirmPrivateChat() async throws {
        for provider in LLMProvider.allCases {
            let model = WebViewModel(provider: provider, preload: false)
            let view = model.wkWebView
            view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
            let adapter = ProviderAdapters.adapter(for: provider)
            let message = provider == .claude ? "You are in an incognito chat" : "You are in a temporary chat"
            view.loadHTMLString("""
                <main><article><h1>\(message)</h1><p role="status">\(message)</p></article></main>
                """, baseURL: adapter.homeURL)
            try await waitForPage(view, condition: """
                document.readyState === 'complete' && !!window.__thinspaceActivatePrivateChat
                """)
            XCTAssertEqual(model.privateChatStatus, .inactive, provider.displayName)
        }
    }

    func testFindCanBeOpenedWithoutAToolbarSearchItem() {
        let model = WebViewModel(provider: .claude, preload: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .resizable], backing: .buffered, defer: true
        )
        let bar = FindBarController(webViewModel: model) {}
        bar.show(in: window)
        XCTAssertTrue(window.titlebarAccessoryViewControllers.contains { $0 === bar })
        bar.close(restoreFocus: true)
        XCTAssertFalse(window.titlebarAccessoryViewControllers.contains { $0 === bar })
    }

    func testSwitchingModesKeepsEachWebEditorAndItsUnsentDraft() async throws {
        for provider in LLMProvider.allCases {
            let model = WebViewModel(provider: provider, preload: false)
            let browser = model.wkWebView
            browser.frame = NSRect(x: 0, y: 0, width: 540, height: 360)
            let html: String
            switch provider {
            case .claude:
                html = "<textarea data-testid='chat-input'>keep this</textarea>"
            case .chatgpt:
                html = "<textarea id='prompt-textarea'>keep this</textarea>"
            case .gemini:
                html = "<rich-textarea><div class='ql-editor' contenteditable='true'>keep this</div></rich-textarea>"
            }
            browser.loadHTMLString(html, baseURL: ProviderAdapters.adapter(for: provider).homeURL)
            let visible = "document.querySelector('textarea,[contenteditable]')?.getBoundingClientRect().height > 0"
            try await waitForPage(browser, condition: visible)
            let hasDraft = await model.hasUnsentDraft()
            XCTAssertTrue(hasDraft, provider.displayName)
            model.setWebModeActive(false)
            try await Task.sleep(for: .milliseconds(130))
            XCTAssertFalse(model.isSuspended)
            model.setWebModeActive(true)
            XCTAssertTrue(browser === model.wkWebView)
            let value = try await browser.evaluateJavaScript("""
                (() => {
                    const f = document.querySelector('textarea,[contenteditable]');
                    return f.value || f.innerText;
                })()
                """)
            XCTAssertEqual(value as? String, "keep this")
        }
    }

    private func waitForPage(_ view: WKWebView, condition: String) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while clock.now < deadline {
            if let result = try? await view.evaluateJavaScript(condition) as? Bool, result { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("WebKit fixture timed out waiting for \(condition)")
    }
}
