//
//  ProviderAdapter.swift
//  Thinspace
//

import Foundation
import WebKit

enum ProviderPage: Equatable {
    case home
    case conversation
    case projects
    case code
    case other
}

enum ProviderURLClassification: Equatable {
    case application
    case authentication
    case media
    case external
}

/// Exact and dot-suffix matching avoids trusting lookalikes such as
/// `claude.ai.example.com` or `evilgoogle.com`.
struct HostPolicy: Sendable {
    let exactHosts: Set<String>
    let domainSuffixes: Set<String>

    init(exactHosts: Set<String> = [], domainSuffixes: Set<String> = []) {
        self.exactHosts = Set(exactHosts.map { Self.normalize($0) })
        self.domainSuffixes = Set(domainSuffixes.map { Self.normalize($0) })
    }

    func contains(_ host: String) -> Bool {
        let candidate = Self.normalize(host)
        if exactHosts.contains(candidate) { return true }
        return domainSuffixes.contains { domain in
            candidate == domain || candidate.hasSuffix(".\(domain)")
        }
    }

    private static func normalize(_ host: String) -> String {
        host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
}

protocol ProviderAdapter {
    var provider: LLMProvider { get }
    var homeURL: URL { get }
    var applicationHosts: HostPolicy { get }
    var authenticationHosts: HostPolicy { get }
    var mediaHosts: HostPolicy { get }
    var conversationObserverSource: String { get }
    var privateChatObserverSource: String { get }
    var privateChatControlSelectors: [String] { get }
    var privateChatMenuToggleSelectors: [String] { get }
    var privateChatMenuCloseSelectors: [String] { get }
    var privateChatMenuItemSelector: String { get }
    var privateChatStartsAtHome: Bool { get }
    var composerRoute: String { get }
    var composerSelectors: [String] { get }
    var composerContainerSelector: String { get }
    var composerAttachmentSelector: String { get }

    func page(for url: URL) -> ProviderPage
    func openNewChat(in webView: WKWebView)
    func exitPrivateChat(in webView: WKWebView)
    func activatePrivateChat(in webView: WKWebView)
    func toggleSidebar(in webView: WKWebView)
    func openNewProject(in webView: WKWebView)
    func projectsURL() -> URL?
    func codeURL() -> URL?
    func openProviderSettings(in webView: WKWebView)
    func focusComposer(in webView: WKWebView)
}

/// JavaScript helper functions shared verbatim across the injected scripts.
/// Interpolated into each script that needs them: every script stays
/// self-contained in the page (no cross-script global), so a missing or late
/// observer script can never turn another script's retry loop into a silent
/// no-op.
enum ProviderJS {
    static let visible = """
    function visible(element) {
        if (!element) return false;
        const style = getComputedStyle(element);
        return style.visibility !== 'hidden' && style.display !== 'none' &&
            element.getClientRects().length > 0;
    }
    """

    /// Raw literal: inside a plain string this regex would need `\\s+`, and
    /// getting that wrong silently turns it into a literal-`s` match.
    static let normalize = #"""
    function normalize(value) {
        return (value || '').replace(/\s+/g, ' ').trim();
    }
    """#

    static func applicationGuard(_ policy: HostPolicy) -> String {
        let exact = policy.exactHosts.sorted().map(quote).joined(separator: ", ")
        let suffixes = policy.domainSuffixes.sorted().map(quote).joined(separator: ", ")
        return #"""
        const host = window.location.hostname.toLowerCase().replace(/\.+$/, '');
        if (!['https:', 'http:'].includes(window.location.protocol) ||
            (![\#(exact)].includes(host) &&
                ![\#(suffixes)].some(domain => host === domain || host.endsWith('.' + domain)))) return;
        """#
    }

    static func quote(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let json = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}

extension ProviderAdapter {
    var capabilities: ProviderCapabilities { provider.capabilities }
    var privateChatStartsAtHome: Bool { false }
    var privateChatMenuToggleSelectors: [String] { [] }
    var privateChatMenuCloseSelectors: [String] { [] }
    var privateChatMenuItemSelector: String { "" }

    /// All three providers bind ⌘⇧O to a new chat. A provider that does not
    /// should override this rather than inherit a keystroke that means
    /// something else on its page.
    func openNewChat(in webView: WKWebView) {
        dispatchKeyboardShortcut(
            key: "o", code: "KeyO", keyCode: 79, shift: true,
            refreshPrivateChat: true, in: webView
        )
    }

    func exitPrivateChat(in webView: WKWebView) {
        openNewChat(in: webView)
    }

    func activatePrivateChat(in webView: WKWebView) {
        runJavaScript(
            "window.__thinspaceActivatePrivateChat?.() ?? false",
            named: "open private chat",
            in: webView
        )
    }

    func classify(_ url: URL) -> ProviderURLClassification {
        guard let host = url.host else { return .external }
        if applicationHosts.contains(host) { return .application }
        if authenticationHosts.contains(host) { return .authentication }
        if mediaHosts.contains(host) { return .media }
        return .external
    }

    func isHomeSurface(_ url: URL) -> Bool {
        page(for: url) == .home
    }

    /// The pages each adapter's `conversationObserverSource` answers `true`
    /// for from the path alone, so native state can agree with the page before
    /// it has loaded. Claude Code counts: it is a full-height app that needs
    /// the expanded Chat Bar just as a conversation does.
    func isConversationSurface(_ url: URL) -> Bool {
        switch page(for: url) {
        case .conversation, .code: return true
        case .home, .projects, .other: return false
        }
    }

    /// Drops a single trailing slash so `/projects/` and `/projects` classify
    /// alike. Shared because all three adapters match paths the same way.
    func normalizedPath(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }

    func allowsMediaCapture(from host: String) -> Bool {
        // CDN/media resource hosts may be loaded in-page, but only the provider's
        // own application origin receives automatic camera/microphone permission.
        applicationHosts.contains(host)
    }

    func openNewProject(in webView: WKWebView) {}
    func projectsURL() -> URL? { nil }
    func codeURL() -> URL? { nil }
    func openProviderSettings(in webView: WKWebView) {}
    func focusComposer(in webView: WKWebView) {
        runJavaScript(
            "window.__thinspaceFocusComposer?.() ?? false",
            named: "focus composer",
            in: webView
        )
    }

    func runJavaScript(_ source: String, named action: String, in webView: WKWebView) {
        webView.evaluateJavaScript(source) { result, error in
            #if DEBUG
            if let error {
                print("[Provider:\(self.provider.rawValue)] \(action) failed: \(error.localizedDescription)")
            } else {
                print("[Provider:\(self.provider.rawValue)] \(action): \(String(describing: result))")
            }
            #endif
        }
    }

    func dispatchKeyboardShortcut(
        key: String,
        code: String,
        keyCode: Int,
        shift: Bool,
        meta: Bool = true,
        refreshPrivateChat: Bool = false,
        in webView: WKWebView
    ) {
        let source = """
        (function() {
            \(refreshPrivateChat ? "window.__thinspaceRefreshPrivateChatState?.();" : "")
            const target = document.activeElement || document.body || document;
            const dispatched = target.dispatchEvent(new KeyboardEvent('keydown', {
                key: \(Self.javaScriptString(key)),
                code: \(Self.javaScriptString(code)),
                keyCode: \(keyCode),
                which: \(keyCode),
                shiftKey: \(shift ? "true" : "false"),
                metaKey: \(meta ? "true" : "false"),
                ctrlKey: false,
                altKey: false,
                bubbles: true,
                cancelable: true,
                composed: true
            }));
            return dispatched;
        })();
        """
        runJavaScript(source, named: "keyboard shortcut \(code)", in: webView)
    }

    func retryingClickScript(selectors: [String]) -> String {
        let encoded = selectors
            .map { "        \(Self.javaScriptString($0))" }
            .joined(separator: ",\n")
        return """
        (function() {
            const selectors = [
        \(encoded)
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
        """
    }

    static func javaScriptString(_ value: String) -> String {
        ProviderJS.quote(value)
    }

}

enum ProviderAdapters {
    static func adapter(for provider: LLMProvider) -> any ProviderAdapter {
        switch provider {
        case .claude: return ClaudeProviderAdapter()
        case .gemini: return GeminiProviderAdapter()
        case .chatgpt: return ChatGPTProviderAdapter()
        }
    }
}
