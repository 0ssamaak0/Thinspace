//
//  ProviderArchitectureTests.swift
//  ThinspaceTests
//

import Foundation
import AppKit
import JavaScriptCore
import KeyboardShortcuts
import SwiftUI
import WebKit
import XCTest
@testable import Thinspace

final class BackgroundSessionCountdownTests: XCTestCase {
    func testTimeSpentVisibleDoesNotShortenTheBackgroundGracePeriod() {
        var countdown = BackgroundSessionCountdown()
        XCTAssertNil(countdown.remainingTime(isVisible: true, now: 0))
        // Read a page for twenty minutes, then switch away for three minutes.
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 1200), 900)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 1380), 720)
    }

    func testRepeatedHiddenNotificationsDoNotExtendTheDeadline() {
        var countdown = BackgroundSessionCountdown()
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 0), 900)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 600), 300)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 900), 0)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 1000), 0)
    }

    func testReturningToViewStartsAFreshGracePeriodOnTheNextHide() {
        var countdown = BackgroundSessionCountdown()
        _ = countdown.remainingTime(isVisible: false, now: 0)
        XCTAssertNil(countdown.remainingTime(isVisible: true, now: 899))
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 1000), 900)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 1180), 720)
    }

    func testExplicitResumeResetsAnExpiredCountdown() {
        var countdown = BackgroundSessionCountdown()
        _ = countdown.remainingTime(isVisible: false, now: 0)
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 900), 0)
        countdown.reset()
        // A summon can resume before its window has been ordered on screen.
        XCTAssertEqual(countdown.remainingTime(isVisible: false, now: 950), 900)
    }
}

private class RecordingWebView: WKWebView {
    private(set) var evaluatedScripts: [String] = []
    private(set) var loadedRequests: [URLRequest] = []

    override func evaluateJavaScript(
        _ javaScriptString: String,
        completionHandler: (@MainActor @Sendable (Any?, (any Error)?) -> Void)? = nil
    ) {
        evaluatedScripts.append(javaScriptString)
        completionHandler?(true, nil)
    }

    override func load(_ request: URLRequest) -> WKNavigation? {
        loadedRequests.append(request)
        return nil
    }
}

/// Reports a claude.ai/code URL so adapter actions that branch on the current
/// page exercise their Code-page path.
private final class CodePageWebView: RecordingWebView {
    override var url: URL? { URL(string: "https://claude.ai/code") }
}

private final class PrivateExitWebView: RecordingWebView {
    var exitedInPlace = false
    private(set) var exitScript: String?

    override func __callAsyncJavaScript(
        _ functionBody: String,
        arguments: [String: Any]?,
        inFrame frame: WKFrameInfo?,
        in contentWorld: WKContentWorld,
        completionHandler: (@MainActor @Sendable (Any?, (any Error)?) -> Void)? = nil
    ) {
        exitScript = functionBody
        completionHandler?(exitedInPlace, nil)
    }
}

final class LLMProviderTests: XCTestCase {
    func testProviderIdentityIsStableAndComplete() {
        XCTAssertEqual(LLMProvider.allCases, [.claude, .gemini, .chatgpt])
        XCTAssertEqual(LLMProvider.claude.id, "claude")
        XCTAssertEqual(LLMProvider.gemini.id, "gemini")
        XCTAssertEqual(LLMProvider.chatgpt.id, "chatgpt")
        XCTAssertEqual(LLMProvider.claude.displayName, "Claude")
        XCTAssertEqual(LLMProvider.gemini.displayName, "Gemini")
        XCTAssertEqual(LLMProvider.chatgpt.displayName, "ChatGPT")
        XCTAssertEqual(LLMProvider.defaultsKey, "activeLLMProvider")
    }

    @MainActor
    func testSettingsProviderNamesFollowTheActiveMode() {
        let providers: [LLMProvider] = [.claude, .gemini, .chatgpt]
        XCTAssertEqual(providers.map { ChatMode.native.settingsProviderName($0) },
                       ["Claude", "Antigravity", "ChatGPT"])
        XCTAssertEqual(providers.map { ChatMode.web.settingsProviderName($0) },
                       ["Claude", "Gemini", "ChatGPT"])
    }

    func testChatBarInitialShortcutIsOptionSpace() {
        XCTAssertEqual(
            KeyboardShortcuts.Name.bringToFront.initialShortcut,
            KeyboardShortcuts.Shortcut(.space, modifiers: [.option])
        )
    }

    func testClaudeCapabilitiesIncludeItsProviderSpecificSurfaces() {
        let capabilities = LLMProvider.claude.capabilities

        XCTAssertTrue(capabilities.contains(.newChat))
        XCTAssertTrue(capabilities.contains(.privateChat))
        XCTAssertTrue(capabilities.contains(.sidebar))
        XCTAssertTrue(capabilities.contains(.projects))
        XCTAssertTrue(capabilities.contains(.newProject))
        XCTAssertTrue(capabilities.contains(.claudeCode))
        XCTAssertTrue(capabilities.contains(.providerSettings))
    }

    func testGeminiCapabilitiesStayMinimal() {
        let capabilities = LLMProvider.gemini.capabilities

        XCTAssertTrue(capabilities.contains(.newChat))
        XCTAssertTrue(capabilities.contains(.privateChat))
        XCTAssertTrue(capabilities.contains(.sidebar))
        XCTAssertFalse(capabilities.contains(.projects))
        XCTAssertFalse(capabilities.contains(.newProject))
        XCTAssertFalse(capabilities.contains(.claudeCode))
        XCTAssertFalse(capabilities.contains(.providerSettings))
    }

    func testChatGPTCapabilitiesStayMinimal() {
        let capabilities = LLMProvider.chatgpt.capabilities

        XCTAssertTrue(capabilities.contains(.newChat))
        XCTAssertTrue(capabilities.contains(.privateChat))
        XCTAssertTrue(capabilities.contains(.sidebar))
        XCTAssertFalse(capabilities.contains(.projects))
        XCTAssertFalse(capabilities.contains(.newProject))
        XCTAssertFalse(capabilities.contains(.claudeCode))
        XCTAssertFalse(capabilities.contains(.providerSettings))
    }

    func testAdapterFactoryKeepsProviderIdentity() {
        for provider in LLMProvider.allCases {
            XCTAssertEqual(ProviderAdapters.adapter(for: provider).provider, provider)
        }
    }

    func testProviderDataStoresHaveDistinctStableIdentities() {
        let claudeIdentifier = WebViewModel.dataStoreIdentifier(for: .claude)
        let geminiIdentifier = WebViewModel.dataStoreIdentifier(for: .gemini)
        let chatGPTIdentifier = WebViewModel.dataStoreIdentifier(for: .chatgpt)

        XCTAssertEqual(
            claudeIdentifier,
            UUID(uuidString: "A1C4A7DE-9F3E-4B48-96C5-7C680CB57401")
        )
        XCTAssertEqual(
            geminiIdentifier,
            UUID(uuidString: "6E3B9C21-D4F8-4A75-AD12-8519B7E26002")
        )
        XCTAssertEqual(
            chatGPTIdentifier,
            UUID(uuidString: "C8F2D5A4-7B19-4E63-AB20-94D7F6103003")
        )
        XCTAssertEqual(Set([claudeIdentifier, geminiIdentifier, chatGPTIdentifier]).count, 3)
        XCTAssertEqual(claudeIdentifier, WebViewModel.dataStoreIdentifier(for: .claude))
        XCTAssertEqual(geminiIdentifier, WebViewModel.dataStoreIdentifier(for: .gemini))
        XCTAssertEqual(chatGPTIdentifier, WebViewModel.dataStoreIdentifier(for: .chatgpt))
    }
}

final class ChatBarPresentationTests: XCTestCase {
    private func panelDefaults() throws -> UserDefaults {
        let suite = "Thinspace.Tests.Panel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor
    func testNativeAndWebRestoreIndependentPanelSizes() throws {
        let defaults = try panelDefaults()
        XCTAssertEqual(ChatBarPanel.storedContentSize(native: true, defaults: defaults).width, 488)
        XCTAssertEqual(ChatBarPanel.storedContentSize(native: false, defaults: defaults).width, 620)

        defaults.set(760, forKey: UserDefaultsKeys.panelWidth.rawValue)
        defaults.set(410, forKey: UserDefaultsKeys.panelHeight.rawValue)
        XCTAssertEqual(
            ChatBarPanel.storedContentSize(native: true, defaults: defaults),
            NSSize(width: 488, height: ChatBarPanel.Constants.defaultHeight)
        )

        defaults.set(400, forKey: UserDefaultsKeys.nativePanelWidth.rawValue)
        XCTAssertEqual(ChatBarPanel.storedContentSize(native: true, defaults: defaults).width, 400)
        XCTAssertEqual(
            ChatBarPanel.storedContentSize(native: false, defaults: defaults),
            NSSize(width: 760, height: 410)
        )
    }

    @MainActor
    func testStoredPanelWidthsClampToBoundsAndRecoverFromInvalidValues() throws {
        let defaults = try panelDefaults()
        for native in [true, false] {
            let key = (native ? UserDefaultsKeys.nativePanelWidth : .panelWidth).rawValue
            defaults.set(100, forKey: key)
            XCTAssertEqual(ChatBarPanel.storedContentSize(native: native, defaults: defaults).width,
                           native ? 384 : 440, key)
            defaults.set(1200, forKey: key)
            XCTAssertEqual(ChatBarPanel.storedContentSize(native: native, defaults: defaults).width,
                           900, key)
            for invalid in [0, -1, Double.nan, Double.infinity] {
                defaults.set(invalid, forKey: key)
                XCTAssertEqual(ChatBarPanel.storedContentSize(native: native, defaults: defaults).width,
                               native ? 488 : 620, "\(key) = \(invalid)")
            }
        }
    }

    @MainActor
    func testSettingsWidthKeepsTheChosenAnchorAndTranscriptHeight() {
        let start = NSRect(x: 200, y: 125, width: 508, height: 527)
        for position in PanelPosition.allCases {
            let frame = ChatBarPanel.frameForWidth(646, from: start, position: position, visible: nil)
            XCTAssertEqual(frame.width, 666)
            XCTAssertEqual(frame.height, start.height)
            XCTAssertEqual(frame.minY, start.minY)
            switch position {
            case .bottomLeft, .rememberLast: XCTAssertEqual(frame.minX, start.minX)
            case .bottomCenter: XCTAssertEqual(frame.midX, start.midX)
            case .bottomRight: XCTAssertEqual(frame.maxX, start.maxX)
            }

            // A secondary display may have negative global coordinates.
            let screen = NSRect(x: -1250, y: 0, width: 1250, height: 850)
            for x in [-1249.0, -510.0] {
                let edge = NSRect(x: x, y: start.minY, width: start.width, height: start.height)
                let resized = ChatBarPanel.frameForWidth(900, from: edge, position: position, visible: screen)
                XCTAssertTrue(screen.contains(resized))
                XCTAssertEqual(resized.height, start.height)
            }
        }
    }

    func testNativeGlassKeepsItsProviderTintsDistinctFromPrivateChat() {
        let colors: [LLMProvider: NSColor] = [.chatgpt: .white, .gemini: .systemBlue, .claude: .systemOrange]
        for (provider, color) in colors {
            let tint = ChatBarPanel.Constants.normalChatTintColor(for: provider, native: true)
            XCTAssertEqual(tint, color.withAlphaComponent(tint.alphaComponent), provider.displayName)
            XCTAssertGreaterThanOrEqual(tint.alphaComponent, 0.30, provider.displayName)
            XCTAssertLessThan(tint.alphaComponent, ChatBarPanel.Constants.privateChatTintColor.alphaComponent)
        }
    }

    @MainActor
    func testPrivateChatTintAndComposerFollowAppearanceChanges() throws {
        let tint = ChatBarPanel.Constants.privateChatTintColor
        let appearances: [(NSAppearance.Name, ColorScheme)] = [
            (.aqua, .light), (.darkAqua, .dark),
            (.accessibilityHighContrastAqua, .light), (.accessibilityHighContrastDarkAqua, .dark),
            (.vibrantLight, .light), (.vibrantDark, .dark)
        ]
        for (name, scheme) in appearances {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let expected: CGFloat = scheme == .dark ? 1 : 0
                let rgb = tint.usingColorSpace(.sRGB)
                XCTAssertEqual(rgb?.redComponent, expected, name.rawValue)
                XCTAssertEqual(rgb?.greenComponent, expected, name.rawValue)
                XCTAssertEqual(rgb?.blueComponent, expected, name.rawValue)
                XCTAssertEqual(rgb?.alphaComponent, 0.50, name.rawValue)
            }
            var environment = EnvironmentValues()
            environment.colorScheme = scheme
            let accent: Float = scheme == .dark ? 1 : 0
            let style = PrivateChatStyle.Composer(window: scheme, opaque: false)
            let opaque = PrivateChatStyle.Composer(window: scheme, opaque: true)
            XCTAssertEqual(style.colorScheme, scheme == .dark ? .light : .dark)
            XCTAssertEqual(style.backing.resolve(in: environment).opacity, 0.94, accuracy: 0.001)
            XCTAssertEqual(opaque.backing, style.surface)
            for (color, expected) in [(PrivateChatStyle.accent, accent), (style.surface, accent), (style.ink, 1 - accent)] {
                let resolved = color.resolve(in: environment)
                XCTAssertEqual(resolved.red, expected, accuracy: 0.001)
                XCTAssertEqual(resolved.green, expected, accuracy: 0.001)
                XCTAssertEqual(resolved.blue, expected, accuracy: 0.001)
                XCTAssertEqual(resolved.opacity, 1)
            }
        }
    }

    @MainActor
    func testHidingMainWindowDoesNotTerminateChatBarApp() {
        XCTAssertFalse(
            AppDelegate().applicationShouldTerminateAfterLastWindowClosed(
                NSApplication.shared
            )
        )
    }

    func testGlassChromeAndSpringAnimationsStayRestrained() {
        XCTAssertEqual(ChatBarPanel.Constants.glassRimWidth, 10)
        XCTAssertEqual(ChatBarPanel.Constants.chromeExpansion, 20)
        XCTAssertEqual(ChatBarPanel.Constants.innerCornerRadius, 20)
        XCTAssertLessThanOrEqual(ChatBarPanel.Constants.showOpacityDuration, 0.14)
        XCTAssertLessThanOrEqual(ChatBarPanel.Constants.hideDuration, 0.15)
        XCTAssertLessThanOrEqual(
            ChatBarPanel.Constants.hideOpacityDuration,
            ChatBarPanel.Constants.hideDuration
        )
        XCTAssertLessThanOrEqual(ChatBarPanel.Constants.reducedMotionShowDuration, 0.12)
        XCTAssertLessThanOrEqual(ChatBarPanel.Constants.reducedMotionHideDuration, 0.10)
        XCTAssertEqual(
            ChatBarPanel.Constants.privateChatTintColor.alphaComponent,
            0.50,
            accuracy: 0.001
        )

        let expectedNormalTints: [LLMProvider: NSColor] = [
            .gemini: NSColor.systemBlue.withAlphaComponent(0.10),
            .claude: NSColor.systemOrange.withAlphaComponent(0.10),
            .chatgpt: NSColor.white.withAlphaComponent(0.10)
        ]
        for (provider, expectedColor) in expectedNormalTints {
            let tint = ChatBarPanel.Constants.normalChatTintColor(for: provider)
            XCTAssertEqual(tint.alphaComponent, 0.10, accuracy: 0.001)
            XCTAssertEqual(tint, expectedColor, provider.displayName)
        }
    }

    func testShowSpringsAreCriticallyDampedWithoutOvershoot() {
        let mass = ChatBarPanel.Constants.springMass

        let glassOmega = sqrt(ChatBarPanel.Constants.showSpringStiffness / mass)
        let glassZeta = ChatBarPanel.Constants.showSpringDamping / (2 * mass * glassOmega)
        XCTAssertGreaterThanOrEqual(glassZeta, 1.0)
        XCTAssertLessThan(ChatBarPanel.Constants.showSpringInitialVelocity, glassOmega)

        let contentOmega = sqrt(ChatBarPanel.Constants.contentSpringStiffness / mass)
        let contentZeta = ChatBarPanel.Constants.contentSpringDamping / (2 * mass * contentOmega)
        XCTAssertGreaterThanOrEqual(contentZeta, 1.0)
        XCTAssertLessThan(ChatBarPanel.Constants.contentSpringInitialVelocity, contentOmega)
    }

    func testPivotedScaleTransformStaysInsideWindowBoundsAcrossSizes() {
        let sizes = [
            CGSize(width: 320, height: 170),
            CGSize(width: 520, height: 220),
            CGSize(width: 520, height: 620)
        ]
        let anchors = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 0.5, y: 0.5)
        ]

        for size in sizes {
            let bounds = CGRect(origin: .zero, size: size)
            let scaleY = ChatBarPanel.adaptiveVerticalScale(
                forHeight: size.height,
                travel: ChatBarPanel.Constants.showVerticalTravel
            )
            XCTAssertGreaterThanOrEqual(scaleY, ChatBarPanel.Constants.minVerticalScale)
            XCTAssertLessThanOrEqual(scaleY, ChatBarPanel.Constants.maxVerticalScale)

            for anchor in anchors {
                let transform = ChatBarPanel.pivotedScaleTransform(
                    bounds: bounds,
                    anchorPoint: anchor,
                    scaleX: ChatBarPanel.Constants.showHorizontalScale,
                    scaleY: scaleY,
                    pivot: ChatBarPanel.Constants.animationPivot
                )
                let affine = CATransform3DGetAffineTransform(transform)
                let anchorOffset = CGPoint(
                    x: anchor.x * size.width,
                    y: anchor.y * size.height
                )

                let corners = [
                    CGPoint(x: 0, y: 0),
                    CGPoint(x: size.width, y: 0),
                    CGPoint(x: 0, y: size.height),
                    CGPoint(x: size.width, y: size.height)
                ]

                for corner in corners {
                    let relative = CGPoint(
                        x: corner.x - anchorOffset.x,
                        y: corner.y - anchorOffset.y
                    )
                    let transformed = relative.applying(affine)
                    let mapped = CGPoint(
                        x: transformed.x + anchorOffset.x,
                        y: transformed.y + anchorOffset.y
                    )
                    XCTAssertGreaterThanOrEqual(mapped.x, -0.001)
                    XCTAssertLessThanOrEqual(mapped.x, size.width + 0.001)
                    XCTAssertGreaterThanOrEqual(mapped.y, -0.001)
                    XCTAssertLessThanOrEqual(mapped.y, size.height + 0.001)
                }

                // Top edge starts lower than final height so the panel blooms upward.
                let topRelative = CGPoint(
                    x: size.width * 0.5 - anchorOffset.x,
                    y: size.height - anchorOffset.y
                )
                let mappedTopY = topRelative.applying(affine).y + anchorOffset.y
                XCTAssertLessThan(mappedTopY, size.height - 10)
            }
        }
    }

    func testGlassChromeGrowsOutsideThePersistedContentBox() {
        let contentSize = NSSize(width: 500, height: 459)
        let panelSize = ChatBarPanel.panelSize(forContentSize: contentSize)

        XCTAssertEqual(panelSize, NSSize(width: 520, height: 479))
        XCTAssertEqual(
            ChatBarPanel.contentSize(forPanelSize: panelSize),
            contentSize
        )

        let contentOrigin = NSPoint(x: 300, y: 50)
        let panelOrigin = ChatBarPanel.panelOrigin(
            forContentOrigin: contentOrigin
        )
        XCTAssertEqual(panelOrigin, NSPoint(x: 290, y: 40))
        XCTAssertEqual(
            ChatBarPanel.contentOrigin(forPanelOrigin: panelOrigin),
            contentOrigin
        )
    }
}

final class ProviderUserScriptTests: XCTestCase {
    func testEveryProviderInstallsItsPrivateChatDetector() {
        for provider in LLMProvider.allCases {
            let adapter = ProviderAdapters.adapter(for: provider)
            let privateChatScripts = UserScripts.createAllScripts(for: adapter).filter {
                $0.source.contains("__thinspacePrivateChatObserverInstalled")
            }

            XCTAssertEqual(privateChatScripts.count, 1, provider.displayName)
            XCTAssertTrue(
                privateChatScripts[0].source.contains(adapter.privateChatObserverSource),
                provider.displayName
            )
            XCTAssertTrue(
                privateChatScripts[0].source.contains(UserScripts.privateChatStateHandler),
                provider.displayName
            )
        }
    }

    func testEveryProviderPrivateChatObserverHasValidJavaScriptSyntax() throws {
        let context = try XCTUnwrap(JSContext())

        for provider in LLMProvider.allCases {
            let adapter = ProviderAdapters.adapter(for: provider)
            let source = try XCTUnwrap(
                UserScripts.createAllScripts(for: adapter).first {
                    $0.source.contains("__thinspacePrivateChatObserverInstalled")
                }?.source
            )
            let encodedData = try JSONSerialization.data(
                withJSONObject: source,
                options: .fragmentsAllowed
            )
            let encodedSource = try XCTUnwrap(
                String(data: encodedData, encoding: .utf8)
            )

            context.exception = nil
            context.evaluateScript("new Function(\(encodedSource));")
            XCTAssertNil(context.exception, provider.displayName)
        }
    }

    /// The conversation observer and the activation scripts interpolate shared
    /// Swift-side JS snippets; a broken interpolation would kill the feature
    /// silently, since WebKit drops an unparseable user script without error.
    func testEveryProviderConversationObserverHasValidJavaScriptSyntax() throws {
        let context = try XCTUnwrap(JSContext())

        for provider in LLMProvider.allCases {
            let adapter = ProviderAdapters.adapter(for: provider)
            let source = try XCTUnwrap(
                UserScripts.createAllScripts(for: adapter).first {
                    $0.source.contains("__thinspaceConversationObserverInstalled")
                }?.source
            )
            XCTAssertTrue(
                source.contains("new MutationObserver(onMutations)"),
                provider.displayName
            )

            let encodedData = try JSONSerialization.data(
                withJSONObject: source,
                options: .fragmentsAllowed
            )
            let encodedSource = try XCTUnwrap(
                String(data: encodedData, encoding: .utf8)
            )
            context.exception = nil
            context.evaluateScript("new Function(\(encodedSource));")
            XCTAssertNil(context.exception, provider.displayName)
        }
    }

    func testClaudePrivateChatExitLoadsNormalHomeOnlyWhenInPlaceExitFails() {
        let adapter = ClaudeProviderAdapter()
        for exitedInPlace in [true, false] {
            let webView = PrivateExitWebView()
            webView.exitedInPlace = exitedInPlace
            adapter.exitPrivateChat(in: webView)
            XCTAssertTrue(webView.exitScript?.contains("__thinspaceExitPrivateChat") == true)
            XCTAssertEqual(webView.loadedRequests.last?.url, exitedInPlace ? nil : adapter.homeURL)
        }
    }

    func testOtherProvidersRefreshPrivateStateAfterNewChatShortcut() {
        for provider in [LLMProvider.gemini, .chatgpt] {
            let webView = RecordingWebView()
            ProviderAdapters.adapter(for: provider).exitPrivateChat(in: webView)
            XCTAssertTrue(webView.loadedRequests.isEmpty, provider.displayName)
            XCTAssertTrue(webView.evaluatedScripts.last?.contains("__thinspaceRefreshPrivateChatState") == true)
        }
    }

    /// Claude Code and conversations must answer from the path before any DOM
    /// query: a `true` disconnects the observer, and on Claude Code the
    /// fallback scan would otherwise sweep the page on every streamed batch.
    func testClaudeConversationDetectorAnswersFromThePathBeforeTheDOM() throws {
        let detector = ClaudeProviderAdapter().conversationObserverSource

        for path in ["/code", "/code/session-id", "/chat/thread-id"] {
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript("""
            var window = { location: { pathname: '\(path)' } };
            var document = {
                querySelector: function() { throw new Error('DOM queried'); },
                querySelectorAll: function() { throw new Error('DOM queried'); }
            };
            """)
            context.evaluateScript(detector)
            let result = context.evaluateScript("isInProviderConversation()")
            XCTAssertNil(context.exception, path)
            XCTAssertEqual(result?.toBool(), true, path)
        }

        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        var window = { location: { pathname: '/new' } };
        var document = { querySelector: function() { return null; } };
        """)
        context.evaluateScript(detector)
        let result = context.evaluateScript("isInProviderConversation()")
        XCTAssertNil(context.exception)
        XCTAssertEqual(result?.toBool(), false)
    }

    func testPrivateActivationRequiresEvidenceAndReportsFailure() throws {
        for provider in LLMProvider.allCases {
            let context = try observerContext(for: provider)
            XCTAssertTrue(context.evaluateScript("window.__thinspaceActivatePrivateChat()").toBool())
            context.evaluateScript("advance(1000)")
            XCTAssertEqual(context.evaluateScript("control.clicks").toInt32(), 1)
            XCTAssertFalse(context.evaluateScript("posts.some(message => message.inPrivateChat === true)").toBool())
            context.evaluateScript("advance(4000)")
            XCTAssertTrue(context.evaluateScript("posts.some(message => message.activationFailed)").toBool())
            XCTAssertNil(context.exception, provider.displayName)
        }
    }

    func testPrivateObserverPublishesConfirmedStateAndClearsItOnExit() throws {
        for provider in LLMProvider.allCases {
            let context = try observerContext(for: provider)
            context.evaluateScript("""
            window.__thinspaceActivatePrivateChat();
            control.attrs['aria-pressed'] = 'true';
            advance(150);
            """)
            XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool(), provider.displayName)
            context.evaluateScript("""
            control = null;
            history.pushState(null, '', '/settings');
            advance(1300);
            """)
            XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat === false").toBool(), provider.displayName)
            XCTAssertFalse(context.evaluateScript("posts.some(message => message.activationFailed)").toBool())
            XCTAssertNil(context.exception)
        }
    }

    func testPrivateObserverDoesNotOptimisticallyFlipOnProviderClick() throws {
        for provider in LLMProvider.allCases {
            let context = try observerContext(for: provider)
            context.evaluateScript("advance(1300); control.click(); advance(1300)")
            XCTAssertFalse(context.evaluateScript("posts.some(message => message.inPrivateChat === true)").toBool())
            context.evaluateScript("control.attrs['aria-pressed'] = 'true'; control.click(); advance(1300)")
            XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool())
            XCTAssertNil(context.exception, provider.displayName)
        }
    }

    func testChatGPTDropsPrivateStateAfterQueryOnlyHistoryTransition() throws {
        let context = try observerContext(for: .chatgpt)
        context.evaluateScript("""
        control.attrs = { 'aria-label': 'Temporary' };
        history.pushState(null, '', '/?temporary-chat=true');
        advance(1300);
        """)
        XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool())
        context.evaluateScript("history.back(); advance(1300)")
        XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat === false").toBool())
        XCTAssertNil(context.exception)
    }

    func testPrivateStateClearsWhenSamePageExitHasAlreadyRemovedEvidence() throws {
        for refresh in ["window.__thinspaceRefreshPrivateChatState()", "control.click()"] {
            let context = try observerContext(for: .chatgpt)
            context.evaluateScript("""
            control.attrs['aria-pressed'] = 'true';
            control.click();
            advance(1300);
            """)
            XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool())
            context.evaluateScript("""
            delete control.attrs['aria-pressed'];
            \(refresh);
            advance(1300);
            """)
            XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat === false").toBool())
            XCTAssertNil(context.exception)
        }
    }

    func testClaudeActivatesIncognitoModeToggleAndConfirmsItsExitLabel() throws {
        let context = try observerContext(for: .claude)
        context.evaluateScript("""
        control.attrs = { 'aria-label': 'Turn on Incognito mode' };
        control.click = function() {
            this.clicks++;
            this.attrs['aria-label'] = 'Exit incognito mode';
        };
        window.__thinspaceActivatePrivateChat();
        advance(150);
        """)
        XCTAssertEqual(context.evaluateScript("control.clicks").toInt32(), 1)
        XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool())
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === true").toBool())
        XCTAssertNil(context.exception)
    }

    func testClaudeActivatesFromUseIncognitoLinkAndFindsVisibleExitButtons() throws {
        let context = try claudeIncognitoContext()
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === false").toBool())
        XCTAssertFalse(context.evaluateScript("posts.some(message => message.inPrivateChat === true)").toBool())
        context.evaluateScript("window.__thinspaceActivatePrivateChat(); advance(250)")
        XCTAssertEqual(context.evaluateScript("link.clicks").toInt32(), 1)
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === true").toBool())
        XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat === true").toBool())
        XCTAssertNil(context.exception)
    }

    func testClaudeExitVerifiesThatTheNormalChatControlReturns() throws {
        for exitWorks in [true, false] {
            let context = try claudeIncognitoContext()
            context.setObject(exitWorks, forKeyedSubscript: "exitWorks" as NSString)
            context.evaluateScript("""
            window.__thinspaceActivatePrivateChat();
            advance(250);
            let exitResult;
            window.__thinspaceExitPrivateChat().then(result => { exitResult = result; });
            advance(1700);
            """)
            XCTAssertEqual(context.evaluateScript("exitClicks").toInt32(), 1)
            XCTAssertTrue(context.evaluateScript("exitResult === exitWorks").toBool())
            XCTAssertEqual(context.evaluateScript("window.__thinspacePrivateState()").toBool(), !exitWorks)
            XCTAssertNil(context.exception)
        }
    }

    private func claudeIncognitoContext() throws -> JSContext {
        let context = try observerContext(for: .claude)
        context.evaluateScript("""
        let privateMode = false;
        let exitClicks = 0;
        const link = new Element('A', { role: 'button', 'aria-label': 'Use incognito' });
        link.clicks = 0;
        link.closest = selector => {
            if (selector.startsWith('[hidden]')) return privateMode ? link : null;
            return selector.includes('[role="button"]') ? link : null;
        };
        link.click = () => { link.clicks++; privateMode = true; };
        const exitButtons = [new Element('BUTTON', { 'aria-label': 'Exit incognito' }),
            new Element('BUTTON', { 'aria-label': 'Exit incognito' })];
        for (const button of exitButtons) {
            button.click = () => { exitClicks++; if (exitWorks) privateMode = false; };
        }
        document.querySelectorAll = selector => {
            if (selector.includes('[aria-label="Use incognito" i]')) return [link];
            if (selector.includes('[aria-label*="incognito" i]')) {
                return privateMode ? [link, ...exitButtons] : [link];
            }
            return [];
        };
        """)
        XCTAssertNil(context.exception)
        return context
    }

    func testClaudeFindsIconOnlyHeaderControlButRequiresProviderState() throws {
        let context = try observerContext(for: .claude)
        context.evaluateScript("""
        const header = new Element('HEADER');
        const ghost = new Element('svg');
        const closest = control.closest.bind(control);
        control.attrs = {};
        const tooltip = new Element('DIV', { role: 'tooltip' });
        tooltip.textContent = 'Toggle incognito mode';
        document.getElementById = id => id === 'incognito-tooltip' ? tooltip : null;
        const button = control;
        control = null;
        button.closest = selector => selector.startsWith('header,') ? header : closest(selector);
        button.querySelector = selector => selector.includes('data-icon="ghost"') ? ghost : null;
        document.querySelectorAll = selector => selector.includes(':has(') ? [button] : [];
        window.__thinspaceActivatePrivateChat();
        advance(250);
        """)
        XCTAssertEqual(context.evaluateScript("button.clicks").toInt32(), 1)
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === null").toBool())
        XCTAssertFalse(context.evaluateScript("posts.some(message => message.inPrivateChat === true)").toBool())
        context.evaluateScript("""
        button.attrs['aria-describedby'] = 'incognito-tooltip';
        button.attrs['aria-pressed'] = 'true';
        advance(150);
        """)
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === true").toBool())
        XCTAssertNil(context.exception)
    }

    func testClaudeIgnoresIncognitoInstructionAndConfirmsActiveBanner() throws {
        let context = try observerContext(for: .claude)
        context.evaluateScript("""
        control = null;
        const heading = new Element('H1');
        const findControls = document.querySelectorAll;
        document.querySelectorAll = selector => selector.startsWith('main h1') ? [heading] : findControls(selector);
        heading.textContent = 'How to use incognito mode';
        """)
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === null").toBool())
        context.evaluateScript("heading.textContent = 'You are in incognito mode'")
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === true").toBool())
        context.evaluateScript("""
        const article = new Element('ARTICLE');
        heading.closest = selector => selector.includes('article') ? article : null;
        """)
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === null").toBool())
        context.evaluateScript("history.pushState(null, '', '/chat/example')")
        context.evaluateScript("heading.closest = () => null")
        XCTAssertTrue(context.evaluateScript("window.__thinspacePrivateState() === null").toBool())
        XCTAssertNil(context.exception)
    }

    func testPrivateActivationCancellationPreventsALateClick() throws {
        let context = try observerContext(for: .chatgpt)
        context.evaluateScript("""
        const oldControl = control;
        control = null;
        window.__thinspaceActivatePrivateChat();
        window.__thinspaceCancelPrivateChatActivation();
        control = oldControl;
        advance(5000);
        """)
        XCTAssertEqual(context.evaluateScript("control.clicks").toInt32(), 0)
        XCTAssertFalse(context.evaluateScript("posts.some(message => message.activationFailed)").toBool())
        XCTAssertNil(context.exception)
    }

    func testGeminiClosesSidebarItOpenedAfterConfirmation() throws {
        let context = try observerContext(for: .gemini)
        let adapter = GeminiProviderAdapter()
        context.setObject(adapter.privateChatMenuToggleSelectors[0], forKeyedSubscript: "openMenuSelector" as NSString)
        context.setObject(adapter.privateChatMenuCloseSelectors[0], forKeyedSubscript: "closeMenuSelector" as NSString)
        context.evaluateScript("""
        let sidebarOpen = false;
        const toggle = new Element('BUTTON');
        toggle.click = () => { sidebarOpen = !sidebarOpen; };
        const findControls = document.querySelectorAll;
        document.querySelectorAll = selector => {
            if (selector === openMenuSelector && !sidebarOpen) return [toggle];
            if (selector === closeMenuSelector && sidebarOpen) return [toggle];
            return sidebarOpen ? findControls(selector) : [];
        };
        window.__thinspaceActivatePrivateChat();
        advance(150);
        control.attrs['aria-pressed'] = 'true';
        advance(150);
        """)
        XCTAssertFalse(context.evaluateScript("sidebarOpen").toBool())
        XCTAssertTrue(context.evaluateScript("posts.at(-1).inPrivateChat").toBool())
        XCTAssertNil(context.exception)
    }

    private func observerContext(for provider: LLMProvider) throws -> JSContext {
        let adapter = ProviderAdapters.adapter(for: provider)
        let context = try webScriptContext(at: adapter.homeURL)
        let selector = try XCTUnwrap(adapter.privateChatControlSelectors.first)
        let controlName = provider == .claude ? "Incognito chat" : "Temporary chat"
        context.setObject(selector, forKeyedSubscript: "controlSelector" as NSString)
        context.setObject(controlName, forKeyedSubscript: "controlName" as NSString)
        context.evaluateScript("""
        var control = new Element('BUTTON', { 'aria-label': controlName, 'aria-pressed': 'false' });
        control.clicks = 0;
        control.click = function() {
            this.clicks++;
            document.emit('click', { target: this, isTrusted: true });
        };
        document.querySelectorAll = selector => selector === controlSelector && control ? [control] : [];
        """)
        context.evaluateScript(try userScript(for: adapter, containing: "__thinspacePrivateChatObserverInstalled"))
        XCTAssertNil(context.exception, provider.displayName)
        return context
    }
}

final class ProviderActionScriptTests: XCTestCase {
    func testNewChatDispatchesOneBubblingKeyboardEvent() throws {
        for provider in LLMProvider.allCases {
            let webView = RecordingWebView()
            ProviderAdapters.adapter(for: provider).openNewChat(in: webView)
            let context = try XCTUnwrap(JSContext())
            context.evaluateScript("""
            var delivered = [];
            function KeyboardEvent(type, options) { Object.assign(this, { type }, options); }
            function target(name, parent) {
                return { dispatchEvent: function(event) {
                    delivered.push([name, event.type, event.code, event.metaKey, event.shiftKey]);
                    if (parent && event.bubbles) parent.dispatchEvent(event);
                    return true;
                } };
            }
            var window = target('window', null);
            var document = target('document', window);
            document.body = target('body', document);
            document.activeElement = target('composer', document.body);
            """)
            context.evaluateScript(try XCTUnwrap(webView.evaluatedScripts.last))
            XCTAssertEqual(context.evaluateScript("delivered.map(row => row.join(':')).join(',')").toString(),
                "composer:keydown:KeyO:true:true,body:keydown:KeyO:true:true,document:keydown:KeyO:true:true,window:keydown:KeyO:true:true",
                provider.displayName)
            XCTAssertNil(context.exception)
        }
    }

    func testEveryProviderCallsTheSameComposerBridge() {
        for provider in LLMProvider.allCases {
            let webView = RecordingWebView()
            ProviderAdapters.adapter(for: provider).focusComposer(in: webView)
            XCTAssertEqual(webView.evaluatedScripts, ["window.__thinspaceFocusComposer?.() ?? false"])
        }
    }

    func testGeminiToggleSidebarEmitsGoldenScript() {
        let webView = RecordingWebView()
        GeminiProviderAdapter().toggleSidebar(in: webView)

        XCTAssertEqual(webView.evaluatedScripts.last, #"""
        (function() {
            const selectors = [
                "button[aria-label*=\"Main menu\" i]",
                "button[aria-label*=\"Open sidebar\" i]",
                "button[aria-label*=\"Close sidebar\" i]",
                "button[aria-label*=\"sidebar\" i]",
                "button[data-test-id=\"side-nav-toggle\"]"
            ];
            let tries = 0;
            function attempt() {
                for (const selector of selectors) {
                    const button = document.querySelector(selector);
                    if (button) { button.click(); return; }
                }
                if (++tries < 40) setTimeout(attempt, 75);
            }
            attempt();
            return true;
        })();
        """#)
    }

    /// Regression test for the JSONSerialization abort: encoding a bare String
    /// as a JSON top level raised an uncatchable NSInvalidArgumentException on
    /// every Code-page sidebar toggle. The one-shot script must keep returning
    /// a real Bool so the ⌘B fallback stays reachable.
    func testClaudeCodeSidebarToggleEmitsOneShotClickScript() {
        let webView = CodePageWebView()
        ClaudeProviderAdapter().toggleSidebar(in: webView)

        let script = webView.evaluatedScripts.last ?? ""
        XCTAssertTrue(script.contains(#""[data-sidebar=\"trigger\"]""#))
        XCTAssertTrue(script.contains("console.log('[Thinspace] Claude Code sidebar toggled');"))
        XCTAssertTrue(script.contains("return false;"))
        XCTAssertFalse(script.contains("setTimeout"), "the click script must stay one-shot")
    }
}

final class ComposerBridgeTests: XCTestCase {
    func testFocusWaitsForComposerMutationBeforeDocumentFinishesLoading() throws {
        for provider in LLMProvider.allCases {
            let context = try composerContext(for: provider)
            context.evaluateScript("""
            window.__thinspaceFocusComposer();
            mountComposer(new Element('DIV', {}, true));
            """)
            XCTAssertEqual(context.evaluateScript("document.readyState").toString(), "loading")
            XCTAssertTrue(context.evaluateScript("document.activeElement === composer").toBool(), provider.displayName)
            XCTAssertEqual(context.evaluateScript("posts.filter(message => message.focused).length").toInt32(), 1)
            context.evaluateScript("advance(5000)")
            XCTAssertEqual(context.evaluateScript("composer.focusCalls").toInt32(), 1)
            XCTAssertNil(context.exception, provider.displayName)
        }
    }

    func testUserInteractionAndCancellationStopQueuedActions() throws {
        for cancellation in [
            "document.emit('keydown', { isTrusted: true })",
            "document.emit('pointerdown', { isTrusted: true })",
            "document.emit('compositionstart', { isTrusted: true })",
            "window.__thinspaceCancelComposerActions()",
            "advance(4100)",
            "history.pushState(null, '', '/settings')"
        ] {
            let context = try composerContext(for: .chatgpt)
            context.evaluateScript("""
            window.__thinspaceFocusComposer();
            window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selected text' });
            \(cancellation);
            mountComposer(new HTMLTextAreaElement());
            advance(5000);
            """)
            XCTAssertEqual(context.evaluateScript("composer.focusCalls").toInt32(), 0, cancellation)
            XCTAssertEqual(context.evaluateScript("composer.value").toString(), "", cancellation)
            XCTAssertNil(context.exception)
        }
    }

    func testPlainDraftKeepsSelectionAndAttachmentOnlyDraftIsDetected() throws {
        let context = try composerContext(for: .chatgpt)
        context.evaluateScript("""
        mountComposer(new HTMLTextAreaElement());
        window.__thinspaceFocusComposer();
        composer.value = 'Existing draft';
        composer.setSelectionRange(2, 5, 'backward');
        window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selection' });
        advance(5000);
        """)
        XCTAssertEqual(context.evaluateScript("composer.value").toString(), "Existing draft\n\n\n--- Preview ---\nSelection")
        XCTAssertEqual(context.evaluateScript("JSON.stringify(composer.range)").toString(), #"[2,5,"backward"]"#)
        context.evaluateScript("""
        composer.value = '';
        composer.form = new Element('FORM');
        composer.form.querySelectorAll = selector =>
            selector === 'input[type="file"]' ? [{ files: ['attachment'] }] : [];
        """)
        XCTAssertTrue(context.evaluateScript("window.__thinspaceHasUnsentDraft()").toBool())
        XCTAssertNil(context.exception)
    }

    func testRichDraftAndUserTypingAreLeftAlone() throws {
        let context = try composerContext(for: .claude)
        context.evaluateScript("""
        mountComposer(new Element('DIV', {}, true));
        composer.textContent = 'Rich draft';
        window.__thinspaceFocusComposer();
        window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selection' });
        """)
        XCTAssertEqual(context.evaluateScript("composer.textContent").toString(), "Rich draft")
        XCTAssertEqual(context.evaluateScript("document.commands").toInt32(), 0)

        context.evaluateScript("""
        composer.textContent = '';
        window.__thinspaceFocusComposer();
        document.emit('keydown', { isTrusted: true });
        window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selection' });
        advance(5000);
        """)
        XCTAssertEqual(context.evaluateScript("document.commands").toInt32(), 0)
        XCTAssertEqual(context.evaluateScript("composer.textContent").toString(), "")
        XCTAssertNil(context.exception)
    }

    func testConsumedRichPasteNeverFallsBackOrResetsCaretLater() throws {
        let context = try composerContext(for: .claude)
        context.evaluateScript("""
        mountComposer(new Element('DIV', {}, true));
        composer.dispatchEvent = event => {
            setTimeout(() => { composer.textContent = event.clipboardData.text; }, 25);
            return false;
        };
        window.__thinspaceFocusComposer();
        window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selection' });
        const originalCaretMoves = selection.moves;
        advance(5000);
        """)
        XCTAssertEqual(context.evaluateScript("composer.textContent").toString(), "\n\n\n--- Preview ---\nSelection")
        XCTAssertEqual(context.evaluateScript("document.commands").toInt32(), 0)
        XCTAssertTrue(context.evaluateScript("selection.moves === originalCaretMoves").toBool())
        XCTAssertNil(context.exception)
    }

    func testLoginSurfacesAndOtherHostsCannotBeTargeted() throws {
        let adapter = ProviderAdapters.adapter(for: .chatgpt)
        for address in ["https://accounts.google.com/signin", "https://chatgpt.com/auth/login"] {
            let url = try XCTUnwrap(URL(string: address))
            let context = try webScriptContext(at: url)
            context.evaluateScript(try userScript(for: adapter, containing: "__thinspaceFocusComposer"))
            let result = context.evaluateScript("window.__thinspaceFocusComposer?.() ?? false")
            XCTAssertFalse(result?.toBool() ?? true, address)
            XCTAssertNil(context.exception)
        }
    }

    func testLateSelectionDoesNotMoveToAnotherConversation() throws {
        let context = try composerContext(for: .chatgpt)
        context.evaluateScript("""
        mountComposer(new HTMLTextAreaElement());
        window.__thinspaceFocusComposer();
        history.pushState(null, '', '/c/another-thread');
        mountComposer(new HTMLTextAreaElement());
        window.__thinspaceInsertSelection({ source: 'Preview', text: 'Selection' });
        """)
        XCTAssertEqual(context.evaluateScript("composer.value").toString(), "")
        XCTAssertEqual(context.evaluateScript("composer.focusCalls").toInt32(), 0)
        XCTAssertNil(context.exception)
    }

    private func composerContext(for provider: LLMProvider) throws -> JSContext {
        let adapter = ProviderAdapters.adapter(for: provider)
        let context = try webScriptContext(at: adapter.homeURL)
        let selector = try XCTUnwrap(adapter.composerSelectors.first)
        context.setObject(selector, forKeyedSubscript: "composerSelector" as NSString)
        context.evaluateScript("""
        var composer = null;
        function mountComposer(element) {
            composer = element;
            for (const observer of observers) observer.callback();
        }
        document.readyState = 'loading';
        document.querySelectorAll = selector => selector === composerSelector && composer ? [composer] : [];
        """)
        context.evaluateScript(try userScript(for: adapter, containing: "__thinspaceFocusComposer"))
        XCTAssertNil(context.exception)
        return context
    }
}

private func userScript(for adapter: any ProviderAdapter, containing marker: String) throws -> String {
    try XCTUnwrap(UserScripts.createAllScripts(for: adapter).first { $0.source.contains(marker) }?.source)
}

private func webScriptContext(at url: URL) throws -> JSContext {
    let context = try XCTUnwrap(JSContext())
    context.setObject(url.absoluteString, forKeyedSubscript: "fixtureURL" as NSString)
    context.setObject(url.host, forKeyedSubscript: "fixtureHost" as NSString)
    context.setObject(url.path, forKeyedSubscript: "fixturePath" as NSString)
    context.evaluateScript("""
    let clock = 0;
    let nextTimer = 0;
    const timers = new Map();
    Date.now = () => clock;
    function setTimeout(callback, delay) {
        const id = ++nextTimer;
        timers.set(id, { callback, at: clock + delay });
        return id;
    }
    function clearTimeout(id) { timers.delete(id); }
    function advance(delay) {
        const end = clock + delay;
        for (;;) {
            const next = Array.from(timers.entries()).sort((a, b) => a[1].at - b[1].at)[0];
            if (!next || next[1].at > end) break;
            timers.delete(next[0]);
            clock = next[1].at;
            next[1].callback();
        }
        clock = end;
    }

    const posts = [];
    const observers = new Set();
    function MutationObserver(callback) {
        this.callback = callback;
        this.observe = () => observers.add(this);
        this.disconnect = () => observers.delete(this);
    }

    const listeners = {};
    function Element(tagName, attrs = {}, isContentEditable = false) {
        this.tagName = tagName;
        this.attrs = attrs;
        this.focusCalls = 0;
        this.isContentEditable = isContentEditable;
        this.childNodes = [];
        this.textContent = '';
    }
    Element.prototype.getAttribute = function(name) { return this.attrs[name] ?? null; };
    Element.prototype.getClientRects = function() { return [1]; };
    Element.prototype.querySelector = function() { return null; };
    Element.prototype.querySelectorAll = function() { return []; };
    Element.prototype.matches = function() { return false; };
    Element.prototype.closest = function(selector) {
        if (selector === 'form') return this.form || null;
        return selector.startsWith('button') && this.tagName === 'BUTTON' ? this : null;
    };
    Element.prototype.focus = function() {
        this.focusCalls++;
        document.activeElement = this;
        document.emit('focusin', { target: this, isTrusted: true });
    };
    Element.prototype.dispatchEvent = function() {};

    class HTMLTextAreaElement extends Element {
        constructor() { super('TEXTAREA'); this.setSelectionRange(0, 0, 'none'); }
        set value(value) { this.rawValue = value; this.setSelectionRange(value.length, value.length, 'none'); }
        get value() { return this.rawValue || ''; }
        setSelectionRange(start, end, direction) {
            this.selectionStart = start;
            this.selectionEnd = end;
            this.selectionDirection = direction;
            this.range = [start, end, direction];
        }
    }
    function InputEvent() {}
    function DataTransfer() { this.setData = (_, value) => { this.text = value; }; }
    function ClipboardEvent(_, options) { Object.assign(this, options); }
    function URLSearchParams(search) {
        const params = new Map(search.slice(1).split('&').map(entry => entry.split('=')));
        this.get = key => params.get(key) ?? null;
    }
    function getComputedStyle() { return { visibility: 'visible', display: 'block' }; }

    const selection = {
        moves: 0,
        removeAllRanges: function() {},
        addRange: function() { this.moves++; }
    };
    const window = {
        location: { href: fixtureURL, hostname: fixtureHost, protocol: 'https:',
            pathname: fixturePath || '/', search: '' },
        addEventListener: (type, listener) => { (listeners[type] ||= []).push(listener); },
        getSelection: () => selection,
        webkit: { messageHandlers: {
            privateChatState: { postMessage: message => posts.push(message) },
            composerFocus: { postMessage: message => posts.push(message) }
        } }
    };
    const document = {
        readyState: 'complete',
        activeElement: new Element('BODY'),
        addEventListener: (type, listener) => { (listeners[type] ||= []).push(listener); },
        emit: (type, event) => { for (const listener of listeners[type] || []) listener(event); },
        querySelectorAll: () => [],
        createRange: () => ({ selectNodeContents: function() {}, collapse: function() {} }),
        commands: 0,
        execCommand: function() { this.commands++; return true; }
    };
    function navigate(path) {
        window.location.pathname = path.split('?')[0];
        window.location.search = path.includes('?') ? path.slice(path.indexOf('?')) : '';
        window.location.href = 'https://' + window.location.hostname + path;
    }
    const history = {
        pushState: function(_, __, path) { navigate(path); },
        replaceState: function(_, __, path) { navigate(path); },
        back: function() {
            navigate('/');
            for (const listener of listeners.popstate || []) listener();
        }
    };
    """)
    XCTAssertNil(context.exception)
    return context
}

final class HostPolicyTests: XCTestCase {
    func testExactHostsAllowOnlyTheExactNormalizedHost() {
        let policy = HostPolicy(exactHosts: ["Gemini.Google.Com."])

        XCTAssertTrue(policy.contains("gemini.google.com"))
        XCTAssertTrue(policy.contains("GEMINI.GOOGLE.COM."))
        XCTAssertFalse(policy.contains("www.gemini.google.com"))
        XCTAssertFalse(policy.contains("gemini.google.com.example.org"))
        XCTAssertFalse(policy.contains("evilgemini.google.com"))
    }

    func testDomainSuffixesAllowApexAndDotDelimitedSubdomains() {
        let policy = HostPolicy(domainSuffixes: ["anthropic.com"])

        XCTAssertTrue(policy.contains("anthropic.com"))
        XCTAssertTrue(policy.contains("console.anthropic.com"))
        XCTAssertTrue(policy.contains("deep.console.anthropic.com"))
        XCTAssertFalse(policy.contains("notanthropic.com"))
        XCTAssertFalse(policy.contains("anthropic.com.example.org"))
    }

    func testEmptyPolicyRejectsEveryHost() {
        let policy = HostPolicy()

        XCTAssertFalse(policy.contains("claude.ai"))
        XCTAssertFalse(policy.contains(""))
    }
}

final class ProviderRoutingTests: XCTestCase {
    private let claude = ClaudeProviderAdapter()
    private let gemini = GeminiProviderAdapter()
    private let chatGPT = ChatGPTProviderAdapter()

    func testClaudeRoutesKnownSurfaces() throws {
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/")), .home)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/new/")), .home)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/chat/thread-id")), .conversation)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/projects")), .projects)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/projects/project-id")), .projects)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/code/session-id")), .code)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai/settings")), .other)
        XCTAssertEqual(claude.page(for: try url("https://claude.ai.example.org/chat/id")), .other)
    }

    func testGeminiRoutesKnownSurfaces() throws {
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/")), .home)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/app/")), .home)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/app/thread-id")), .conversation)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/u/0/app")), .home)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/u/1/app/thread-id")), .conversation)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com/settings")), .other)
        XCTAssertEqual(gemini.page(for: try url("https://gemini.google.com.example.org/app/id")), .other)
    }

    func testChatGPTRoutesKnownSurfaces() throws {
        XCTAssertEqual(chatGPT.page(for: try url("https://chatgpt.com/")), .home)
        XCTAssertEqual(chatGPT.page(for: try url("https://chatgpt.com/c/thread-id")), .conversation)
        XCTAssertEqual(
            chatGPT.page(for: try url("https://chatgpt.com/g/gpt-id/c/thread-id")),
            .conversation
        )
        XCTAssertEqual(chatGPT.page(for: try url("https://chatgpt.com/settings")), .other)
        XCTAssertEqual(chatGPT.page(for: try url("https://chatgpt.com.example.org/c/id")), .other)
    }

    /// Resume seeds conversation state from these answers before the page
    /// loads; each must match what the in-page detector reports for the path.
    func testConversationSurfacesMatchTheInPageDetectorPaths() throws {
        XCTAssertTrue(claude.isConversationSurface(try url("https://claude.ai/chat/thread-id")))
        XCTAssertTrue(claude.isConversationSurface(try url("https://claude.ai/code")))
        XCTAssertTrue(claude.isConversationSurface(try url("https://claude.ai/code/session-id")))
        XCTAssertFalse(claude.isConversationSurface(try url("https://claude.ai/new")))
        XCTAssertFalse(claude.isConversationSurface(try url("https://claude.ai/projects")))
        XCTAssertFalse(claude.isConversationSurface(try url("https://claude.ai/settings")))

        XCTAssertTrue(gemini.isConversationSurface(try url("https://gemini.google.com/app/thread-id")))
        XCTAssertFalse(gemini.isConversationSurface(try url("https://gemini.google.com/app")))

        XCTAssertTrue(chatGPT.isConversationSurface(try url("https://chatgpt.com/c/thread-id")))
        XCTAssertTrue(
            chatGPT.isConversationSurface(try url("https://chatgpt.com/g/gpt-id/c/thread-id"))
        )
        XCTAssertFalse(chatGPT.isConversationSurface(try url("https://chatgpt.com/")))
    }

    func testClaudeClassifiesApplicationAuthenticationMediaAndExternalURLs() throws {
        XCTAssertEqual(claude.classify(try url("https://claude.ai/new")), .application)
        XCTAssertEqual(claude.classify(try url("https://accounts.google.com/signin")), .authentication)
        XCTAssertEqual(claude.classify(try url("https://api.anthropic.com/login")), .authentication)
        XCTAssertEqual(claude.classify(try url("https://cdn.claudeusercontent.com/file")), .media)
        XCTAssertEqual(claude.classify(try url("https://claude.ai.example.org/new")), .external)
    }

    func testGeminiClassifiesApplicationAuthenticationMediaAndExternalURLs() throws {
        XCTAssertEqual(gemini.classify(try url("https://gemini.google.com/app")), .application)
        XCTAssertEqual(gemini.classify(try url("https://accounts.google.com/signin")), .authentication)
        XCTAssertEqual(gemini.classify(try url("https://lh3.googleusercontent.com/image")), .media)
        XCTAssertEqual(gemini.classify(try url("https://evilgoogle.com/app")), .external)
    }

    /// Google sign-in redirects through these before returning to Gemini.
    /// Classifying any of them `.external` hands the flow to the default
    /// browser mid-login and the user never gets back to a signed-in app.
    func testGeminiKeepsGoogleSignInRedirectsInApp() throws {
        XCTAssertEqual(
            gemini.classify(try url("https://consent.google.com/ui")),
            .authentication
        )
        XCTAssertEqual(
            gemini.classify(try url("https://myaccount.google.com/signinoptions")),
            .authentication
        )
        XCTAssertEqual(
            gemini.classify(try url("https://accounts.youtube.com/accounts/CheckConnection")),
            .authentication
        )
        // The lookalike guard must still hold for the widened policy.
        XCTAssertEqual(
            gemini.classify(try url("https://consent.google.com.evil.com/ui")),
            .external
        )
    }

    func testChatGPTClassifiesApplicationAuthenticationMediaAndExternalURLs() throws {
        XCTAssertEqual(chatGPT.classify(try url("https://chatgpt.com/")), .application)
        XCTAssertEqual(chatGPT.classify(try url("https://beta.chatgpt.com/c/id")), .application)
        XCTAssertEqual(chatGPT.classify(try url("https://auth.openai.com/authorize")), .authentication)
        XCTAssertEqual(chatGPT.classify(try url("https://auth0.openai.com/authorize")), .authentication)
        XCTAssertEqual(chatGPT.classify(try url("https://accounts.google.com/signin")), .authentication)
        XCTAssertEqual(chatGPT.classify(try url("https://appleid.apple.com/auth")), .authentication)
        XCTAssertEqual(
            chatGPT.classify(try url("https://login.microsoftonline.com/common/oauth2")),
            .authentication
        )
        XCTAssertEqual(
            chatGPT.classify(try url("https://login.live.com/oauth20_authorize.srf")),
            .authentication
        )
        XCTAssertEqual(chatGPT.classify(try url("https://cdn.oaistatic.com/assets/app.js")), .media)
        XCTAssertEqual(chatGPT.classify(try url("https://files.oaiusercontent.com/file")), .media)
        XCTAssertEqual(chatGPT.classify(try url("https://evilchatgpt.com/c/id")), .external)
        XCTAssertEqual(chatGPT.classify(try url("https://chatgpt.com.example.org/c/id")), .external)
    }

    func testChatGPTPrivateChatStartsFromHomeBeforeFindingTemporaryControl() {
        XCTAssertTrue(chatGPT.capabilities.contains(.privateChat))
        XCTAssertTrue(chatGPT.privateChatStartsAtHome)
    }

    func testProviderSpecificDestinationURLsAndPrivateChatEntry() {
        XCTAssertEqual(claude.homeURL.absoluteString, "https://claude.ai/new")
        XCTAssertEqual(claude.projectsURL()?.absoluteString, "https://claude.ai/projects")
        XCTAssertEqual(claude.codeURL()?.absoluteString, "https://claude.ai/code")
        XCTAssertTrue(claude.privateChatStartsAtHome)

        XCTAssertEqual(gemini.homeURL.absoluteString, "https://gemini.google.com/app")
        XCTAssertNil(gemini.projectsURL())
        XCTAssertNil(gemini.codeURL())
        XCTAssertFalse(gemini.privateChatStartsAtHome)

        XCTAssertEqual(chatGPT.homeURL.absoluteString, "https://chatgpt.com/")
        XCTAssertNil(chatGPT.projectsURL())
        XCTAssertNil(chatGPT.codeURL())
        XCTAssertTrue(chatGPT.privateChatStartsAtHome)
    }

    private func url(_ string: String) throws -> URL {
        try XCTUnwrap(URL(string: string))
    }
}

final class PageZoomTests: XCTestCase {
    func testLadderIsStrictlyAscendingAndAnchored() {
        XCTAssertEqual(PageZoom.ladder, PageZoom.ladder.sorted())
        XCTAssertEqual(Set(PageZoom.ladder).count, PageZoom.ladder.count)
        XCTAssertTrue(PageZoom.ladder.contains(PageZoom.defaultZoom))
        XCTAssertEqual(PageZoom.minimum, 0.5)
        XCTAssertEqual(PageZoom.maximum, 2.0)
    }

    func testStepsWalkAdjacentStopsAndClampAtTheEnds() {
        for (below, above) in zip(PageZoom.ladder, PageZoom.ladder.dropFirst()) {
            XCTAssertEqual(PageZoom.stepUp(from: below), above)
            XCTAssertEqual(PageZoom.stepDown(from: above), below)
        }
        XCTAssertEqual(PageZoom.stepUp(from: PageZoom.maximum), PageZoom.maximum)
        XCTAssertEqual(PageZoom.stepDown(from: PageZoom.minimum), PageZoom.minimum)
    }

    func testStepsFromOffLadderValuesReachTheSurroundingStops() {
        XCTAssertEqual(PageZoom.stepUp(from: 0.97), 1.0)
        XCTAssertEqual(PageZoom.stepDown(from: 0.97), 0.85)
    }

    func testNearestSnapsLegacyAndOutOfRangeValues() {
        XCTAssertEqual(PageZoom.nearest(to: 0), 1.0)
        XCTAssertEqual(PageZoom.nearest(to: -1), 1.0)
        XCTAssertEqual(PageZoom.nearest(to: 0.97), 1.0)
        XCTAssertEqual(PageZoom.nearest(to: 0.6), 0.5)
        XCTAssertEqual(PageZoom.nearest(to: 1.4), 1.5)
        XCTAssertEqual(PageZoom.nearest(to: 3.7), 2.0)
        // Equidistant between 1.15 and 1.25 resolves to the smaller stop.
        XCTAssertEqual(PageZoom.nearest(to: 1.2), 1.15)
    }

    func testNearestIsIdempotentOnEveryStop() {
        for stop in PageZoom.ladder {
            XCTAssertEqual(PageZoom.nearest(to: stop), stop)
        }
    }
}

/// Covers how a capture hands its result back. The Accessibility reads
/// themselves need a permission the test host does not have.
final class SelectionCaptureDeliveryTests: XCTestCase {
    private static let sample = CapturedSelection(
        text: "quoted",
        appName: "Preview",
        documentLabel: "paper.pdf"
    )

    func testWalkRunsOffTheMainThreadAndDeliveryRunsOnIt() {
        let walkedOffMain = expectation(description: "walked off the main thread")
        let delivered = expectation(description: "delivered")

        let capture = SelectionCapture {
            if !Thread.isMainThread { walkedOffMain.fulfill() }
            return Self.sample
        }
        capture.deliver { selection in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(selection.sourceLabel, "Preview · paper.pdf")
            delivered.fulfill()
        }
        wait(for: [walkedOffMain, delivered], timeout: 2, enforceOrder: true)
    }

    /// The walk often finishes while the panel is still being presented, before
    /// the composer focus is queued. Delivery must still land behind that
    /// focus, or focusing moves the caret back off the top of the quotation.
    func testDeliveryQueuesBehindEarlierMainQueueWorkWhenTheWalkAlreadyFinished() {
        let capture = SelectionCapture { Self.sample }
        let walkFinished = expectation(description: "walk finished")
        capture.deliver { _ in walkFinished.fulfill() }
        wait(for: [walkFinished], timeout: 2)

        let focused = expectation(description: "composer focus")
        let inserted = expectation(description: "selection delivered")
        DispatchQueue.main.async { focused.fulfill() }
        capture.deliver { _ in inserted.fulfill() }
        wait(for: [focused, inserted], timeout: 2, enforceOrder: true)
    }

    func testNothingIsDeliveredWhenNothingWasFound() {
        let capture = SelectionCapture { nil }
        let delivered = expectation(description: "delivered")
        delivered.isInverted = true
        capture.deliver { _ in delivered.fulfill() }
        wait(for: [delivered], timeout: 0.3)
    }
}
