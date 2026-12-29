//
//  ClaudeProviderAdapter.swift
//  Thinspace
//

import Foundation
import WebKit

struct ClaudeProviderAdapter: ProviderAdapter {
    let provider: LLMProvider = .claude
    let homeURL = URL(string: "https://claude.ai/new")!
    let applicationHosts = HostPolicy(domainSuffixes: ["claude.ai"])
    let authenticationHosts = HostPolicy(
        exactHosts: ["accounts.google.com"],
        domainSuffixes: ["anthropic.com"]
    )
    let mediaHosts = HostPolicy(
        domainSuffixes: ["claudeusercontent.com", "anthropic.com", "googleapis.com", "gstatic.com"]
    )
    let privateChatStartsAtHome = true

    func page(for url: URL) -> ProviderPage {
        guard let host = url.host, applicationHosts.contains(host) else { return .other }
        let path = normalizedPath(url.path)
        if path == "/" || path == "/new" { return .home }
        if path == "/projects" || path.hasPrefix("/projects/") { return .projects }
        if path == "/code" || path.hasPrefix("/code/") { return .code }
        if path == "/chat" || path.hasPrefix("/chat/") { return .conversation }
        return .other
    }

    func exitPrivateChat(in webView: WKWebView) {
        let currentURL = webView.url
        webView.callAsyncJavaScript(
            "return await window.__thinspaceExitPrivateChat?.() ?? false;",
            arguments: [:],
            in: nil,
            in: .page,
            completionHandler: { [weak webView] result in
                guard (try? result.get()) as? Bool != true,
                      let webView, webView.url == currentURL, !webView.isLoading else { return }
                webView.load(URLRequest(url: homeURL))
            }
        )
    }

    func toggleSidebar(in webView: WKWebView) {
        if page(for: webView.url ?? homeURL) == .code {
            let source = clickScript(
                selectors: [
                    "[data-sidebar=\"trigger\"]",
                    "button[aria-label*=\"toggle sidebar\" i]",
                    "button[aria-label*=\"open sidebar\" i]",
                    "button[aria-label*=\"close sidebar\" i]",
                    "button[title*=\"sidebar\" i]",
                    "button[data-testid*=\"sidebar\" i]"
                ],
                actionName: "Claude Code sidebar"
            )
            webView.evaluateJavaScript(source) { result, _ in
                if result as? Bool != true {
                    dispatchKeyboardShortcut(
                        key: "b", code: "KeyB", keyCode: 66, shift: false, in: webView
                    )
                }
            }
        } else {
            dispatchKeyboardShortcut(
                key: ".", code: "Period", keyCode: 190, shift: false, in: webView
            )
        }
    }

    func openNewProject(in webView: WKWebView) {
        dispatchKeyboardShortcut(
            key: "i", code: "KeyI", keyCode: 73, shift: true, in: webView
        )
    }

    func projectsURL() -> URL? {
        URL(string: "https://claude.ai/projects")
    }

    func codeURL() -> URL? {
        URL(string: "https://claude.ai/code")
    }

    func openProviderSettings(in webView: WKWebView) {
        dispatchKeyboardShortcut(
            key: ",", code: "Comma", keyCode: 188, shift: true, in: webView
        )
    }

    let composerRoute = "path === '/' || path === '/new' || /^\\/(chat|code|projects)(\\/|$)/.test(path)"
    let composerSelectors = [
        #"div.ProseMirror[contenteditable="true"]"#,
        #"[data-testid="chat-input"][contenteditable="true"]"#,
        #"textarea[data-testid="chat-input"]"#,
        #"main textarea[placeholder*="Message" i]"#,
        #"main textarea[placeholder*="Reply" i]"#,
        #"main textarea[placeholder*="Ask Claude" i]"#
    ]
    let composerContainerSelector = #"fieldset, form, [data-testid="chat-input-container"]"#
    let composerAttachmentSelector = #"""
    [data-testid*="attachment-thumbnail" i], [data-testid*="attachment-preview" i],
    [data-testid*="attachment-chip" i], button[aria-label^="Remove file" i],
    button[aria-label^="Remove attachment" i]
    """#

    /// The path answers first, before any DOM query. Claude Code answers
    /// `true`: the Chat Bar expands for it as for a conversation, and a `true`
    /// disconnects the observer, where a `false` would keep it connected and
    /// rescanning the whole page for message nodes while a session streams.
    let conversationObserverSource = """
    function isInProviderConversation() {
        const path = window.location.pathname;
        if (path === '/chat' || path.startsWith('/chat/')) return true;
        if (path === '/code' || path.startsWith('/code/')) return true;
        if (document.querySelector('[data-testid="conversation-turn"]')) return true;
        if (document.querySelector('[data-is-streaming="true"]')) return true;
        const main = document.querySelector('main');
        if (!main) return false;
        return main.querySelectorAll('article, [data-turn], [class*="Message"]').length >= 2;
    }
    """

    private static let chatHeader = #"header, [role="banner"], [data-testid="chat-header"]"#
    private static let ghostIcon = #"""
    svg[data-icon="ghost" i], svg[data-lucide="ghost" i], svg.lucide-ghost,
    svg[data-testid="ghost-icon" i], svg[aria-label="Incognito" i]
    """#

    var privateChatControlSelectors: [String] {
        [
            #"[data-testid="incognito-chat-button"]"#,
            #"[data-testid*="incognito" i][data-testid*="toggle" i], [data-testid="incognito-mode-button"]"#,
            #":is(button,[role="button"],[role="switch"]):is([aria-label*="incognito" i],[title*="incognito" i],[aria-label*="private chat" i],[title*="private chat" i])"#,
            ":is(\(Self.chatHeader)) :is(button,[role=\"button\"],[role=\"switch\"]):is([aria-labelledby],[aria-describedby],:has(\(Self.ghostIcon)))"
        ]
    }

    let privateChatMenuItemSelector = #"""
    [role="dialog"] button, [role="alertdialog"] button
    """#

    var privateChatObserverSource: String {
        #"""
        function isProviderPrivateChatControl(control) {
            return !!control.closest(\#(ProviderJS.quote(Self.chatHeader))) &&
                !!control.querySelector(\#(ProviderJS.quote(Self.ghostIcon)));
        }

        function detectProviderPrivateChatState() {
            const path = window.location.pathname.replace(/\/$/, '') || '/';
            const onHome = path === '/' || path === '/new';
            return privateChatStateFromControls() ?? privateChatIndicator(
                '[data-testid="incognito-chat-banner"], [data-testid="incognito-chat-indicator"], [data-testid="incognito-mode-banner"]',
                /^(?:incognito (?:chat|mode)|private chat)(?: is (?:on|active|enabled))?[.!]?$/i
            ) ?? (onHome ? privateChatIndicator(
                'main h1, main [role="status"], main [role="status"] h2',
                /^(?:you(?: are|[’']re) in (?:an )?incognito (?:chat|mode)|incognito mode is (?:on|active|enabled))[.!]?$/i
            ) : null) ?? (
                controls(['a[role="button"][aria-label="Use incognito" i]']).size ? false : null
            );
        }
        """#
    }

    /// One-shot click: the Bool result feeds toggleSidebar's ⌘B fallback,
    /// so this must not retry and must not always return true.
    private func clickScript(selectors: [String], actionName: String) -> String {
        let encoded = selectors.map { Self.javaScriptString($0) }.joined(separator: ",")
        return """
        (function() {
            const selectors = [\(encoded)];
            for (const selector of selectors) {
                const element = document.querySelector(selector);
                if (element) {
                    element.click();
                    console.log('[Thinspace] \(actionName) toggled');
                    return true;
                }
            }
            return false;
        })();
        """
    }
}
