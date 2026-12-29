//
//  GeminiProviderAdapter.swift
//  Thinspace
//

import Foundation
import WebKit

struct GeminiProviderAdapter: ProviderAdapter {
    let provider: LLMProvider = .gemini
    let homeURL = URL(string: "https://gemini.google.com/app")!
    let applicationHosts = HostPolicy(exactHosts: ["gemini.google.com"])
    /// Google sign-in bounces through consent and account-management hosts
    /// before returning to Gemini. Any of these reached as a top-level
    /// navigation must stay in-app or the login flow breaks.
    let authenticationHosts = HostPolicy(
        exactHosts: [
            "accounts.google.com",
            "consent.google.com",
            "myaccount.google.com",
            "accounts.youtube.com"
        ],
        domainSuffixes: ["accounts.google.com"]
    )
    let mediaHosts = HostPolicy(
        domainSuffixes: ["googleapis.com", "gstatic.com", "googleusercontent.com"]
    )

    func page(for url: URL) -> ProviderPage {
        guard let host = url.host, applicationHosts.contains(host) else { return .other }
        var path = normalizedPath(url.path)
        if let account = path.range(of: #"^/u/[0-9]+(?=/app(?:/|$))"#, options: .regularExpression) {
            path.removeSubrange(account)
        }
        if path == "/" || path == "/app" { return .home }
        if path.hasPrefix("/app/") { return .conversation }
        return .other
    }

    func toggleSidebar(in webView: WKWebView) {
        let source = retryingClickScript(
            selectors: [
                "button[aria-label*=\"Main menu\" i]",
                "button[aria-label*=\"Open sidebar\" i]",
                "button[aria-label*=\"Close sidebar\" i]",
                "button[aria-label*=\"sidebar\" i]",
                "button[data-test-id=\"side-nav-toggle\"]"
            ]
        )
        runJavaScript(source, named: "toggle sidebar", in: webView)
    }

    let composerRoute = #"path === '/' || /^\/(?:u\/[0-9]+\/)?app(\/|$)/.test(path)"#
    let composerSelectors = [
        #"rich-textarea .ql-editor[contenteditable]:not([contenteditable="false"])"#,
        #"rich-textarea [contenteditable]:not([contenteditable="false"], .ql-clipboard)"#,
        #"""
        :is(input-area-v2, input-area, .input-area-container, [data-test-id="input-area"])
            :is(.ql-editor, [role="textbox"])[contenteditable]:not([contenteditable="false"])
        """#,
        #"rich-textarea textarea"#
    ]
    let composerContainerSelector = #"""
    form, input-area-v2, input-area, fieldset.input-area-fieldset, .input-area-container, .input-area,
    [data-test-id="input-area"], [data-test-id="input-area-container"]
    """#
    let composerAttachmentSelector = #"""
    [data-test-id*="file-preview" i], [data-test-id*="attachment-chip" i],
    file-carousel img, file-carousel [role="listitem"],
    button[aria-label^="Remove file" i], button[aria-label^="Remove attachment" i]
    """#

    let conversationObserverSource = #"""
    function isInProviderConversation() {
        const path = window.location.pathname;
        if (/^\/(?:u\/[0-9]+\/)?app\/.+/.test(path)) return true;
        const scroller = document.querySelector(
            'infinite-scroller[data-test-id="chat-history-container"]'
        );
        if (!scroller) return false;
        if (scroller.querySelector('response-container')) return true;
        return scroller.querySelector(
            '[aria-label="Good response"], [aria-label="Bad response"]'
        ) !== null;
    }
    """#

    let privateChatControlSelectors = [
        #"[data-test-id="temp-chat-button"], [data-test-id="temporary-chat"]"#,
        #"button[aria-label*="temporary chat" i], button[title*="temporary chat" i]"#,
        #"[role="button"][aria-label*="temporary chat" i]"#
    ]
    let privateChatMenuToggleSelectors = [
        #"button[aria-label*="Main menu" i]"#,
        #"button[aria-label*="Open sidebar" i]"#,
        #"button[data-test-id="side-nav-toggle"]"#
    ]
    let privateChatMenuCloseSelectors = [
        #"button[aria-label*="Close sidebar" i]"#,
        #"button[aria-label*="Close menu" i]"#
    ]

    let privateChatObserverSource = #"""
    function detectProviderPrivateChatState() {
        return privateChatStateFromControls() ?? privateChatIndicator(
            '[data-test-id="temporary-chat-banner"], [data-test-id="temporary-chat-indicator"]',
            /^temporary chat( is on)?$/i
        );
    }
    """#
}
