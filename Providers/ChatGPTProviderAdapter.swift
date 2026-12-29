//
//  ChatGPTProviderAdapter.swift
//  Thinspace
//

import Foundation
import WebKit

struct ChatGPTProviderAdapter: ProviderAdapter {
    let provider: LLMProvider = .chatgpt
    let homeURL = URL(string: "https://chatgpt.com/")!
    let applicationHosts = HostPolicy(domainSuffixes: ["chatgpt.com"])
    let authenticationHosts = HostPolicy(
        exactHosts: [
            "auth0.openai.com",
            "accounts.google.com",
            "appleid.apple.com",
            "login.live.com",
            "login.microsoftonline.com"
        ],
        domainSuffixes: ["auth.openai.com"]
    )
    let mediaHosts = HostPolicy(
        domainSuffixes: ["oaistatic.com", "oaiusercontent.com"]
    )
    let privateChatStartsAtHome = true

    func page(for url: URL) -> ProviderPage {
        guard let host = url.host, applicationHosts.contains(host) else { return .other }
        let path = normalizedPath(url.path)
        if path == "/" { return .home }
        if path.hasPrefix("/c/") ||
            (path.hasPrefix("/g/") && path.contains("/c/")) {
            return .conversation
        }
        return .other
    }

    func toggleSidebar(in webView: WKWebView) {
        dispatchKeyboardShortcut(
            key: "s", code: "KeyS", keyCode: 83, shift: true, in: webView
        )
    }

    let composerRoute = "path === '/' || /^\\/(c|g)(\\/|$)/.test(path)"
    let composerSelectors = [
        "#prompt-textarea",
        #"[data-composer-markdown][role="textbox"][contenteditable]:not([contenteditable="false"])"#,
        #"[data-testid="composer-text-input"]"#,
        #"[data-testid="composer-text-input"] [contenteditable]:not([contenteditable="false"])"#,
        #"""
        :is([data-type="unified-composer"], [data-type="composer"], [data-testid="composer"],
            [data-testid="composer-container"], #composer-background)
            :is(.ProseMirror, [role="textbox"])[contenteditable]:not([contenteditable="false"])
        """#,
        #"""
        :is([data-composer-input], [data-composer-input-layout], [data-composer-body])
            .ProseMirror[role="textbox"][contenteditable]:not([contenteditable="false"])
        """#,
        #"form textarea[name="prompt-textarea"]"#
    ]
    let composerContainerSelector = #"""
    form, [data-testid="composer"], [data-type="composer"], [data-type="unified-composer"],
    [data-testid="composer-container"], [data-composer-body], #composer-background
    """#
    let composerAttachmentSelector = #"""
    [data-testid^="attachment-preview"], [data-testid^="file-thumbnail"],
    button[aria-label^="Remove file" i], button[aria-label^="Remove attachment" i]
    """#

    let conversationObserverSource = """
    function isInProviderConversation() {
        const path = window.location.pathname;
        if (path.startsWith('/c/')) return true;
        if (path.startsWith('/g/') && path.includes('/c/')) return true;
        return document.querySelector(
            '[data-testid^="conversation-turn-"], [data-message-author-role]'
        ) !== null;
    }
    """

    let privateChatControlSelectors = [
        #"[data-testid="temporary-chat-button"], [data-testid="temporary-chat-toggle"]"#,
        #"button[aria-label="Temporary" i], button[title="Temporary" i]"#,
        #"button[aria-label*="temporary chat" i], button[title*="temporary chat" i]"#,
        #"[role="button"][aria-label*="temporary chat" i]"#
    ]
    let privateChatMenuItemSelector = #"""
    [role="menuitem"], [role="menuitemradio"], [role="menuitemcheckbox"], [role="option"]
    """#

    let privateChatObserverSource = #"""
    function detectProviderPrivateChatState() {
        const temporary = new URLSearchParams(window.location.search).get('temporary-chat');
        if (temporary === 'true') return true;
        if (temporary === 'false') return false;
        return privateChatStateFromControls() ?? privateChatIndicator(
            '[data-testid="temporary-chat-banner"], [data-testid="temporary-chat-indicator"]',
            /^temporary chat( is on)?$/i
        );
    }
    """#
}
