//
//  NativePolishTests.swift
//  ThinspaceTests
//

import AppKit
import WebKit
import XCTest
@testable import Thinspace

@MainActor
final class NativePolishTests: XCTestCase {
    func testProviderKeysAndCustomizableToolbar() {
        let coordinator = AppCoordinator.shared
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
