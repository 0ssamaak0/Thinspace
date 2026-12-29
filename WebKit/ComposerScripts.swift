//
//  ComposerScripts.swift
//  Thinspace
//

extension UserScripts {
    static func composerSource(for adapter: any ProviderAdapter) -> String {
        let selectors = adapter.composerSelectors.map(ProviderJS.quote).joined(separator: ", ")
        return #"""
        (function() {
            if (window.__thinspaceFocusComposer) return;

            \#(ProviderJS.visible)
            const selectors = [\#(selectors)];
            const containerSelector = \#(ProviderJS.quote(adapter.composerContainerSelector));
            const attachmentSelector = \#(ProviderJS.quote(adapter.composerAttachmentSelector));
            let pending = null;
            let observer = null;
            let retryTimer = 0;
            let allowInsertion = true;
            let insertionPath = window.location.pathname;
            let focusedComposer = null;
            let composing = false;
            let applying = false;

            function isComposerRoute() {
                const path = window.location.pathname.replace(/\/$/, '') || '/';
                return \#(adapter.composerRoute);
            }

            function isPlain(element) {
                return element.tagName === 'TEXTAREA';
            }

            function findComposer(forFocus = true) {
                for (const selector of selectors) {
                    for (const element of document.querySelectorAll(selector)) {
                        if (!isPlain(element) && !element.isContentEditable) continue;
                        if (element.closest('[hidden], [aria-hidden="true"]') || !visible(element)) continue;
                        if (forFocus && (element.disabled || element.readOnly ||
                            element.closest('[inert], [aria-disabled="true"]'))) continue;
                        return element;
                    }
                }
                return null;
            }

            function hasAttachments(composer) {
                if (composer.querySelector('img, [contenteditable="false"]')) return true;
                const container = composer.closest('form') ||
                    composer.closest(containerSelector) || composer.parentElement;
                if (!container) return false;
                for (const input of container.querySelectorAll('input[type="file"]')) {
                    if (input.files?.length) return true;
                }
                return Array.from(container.querySelectorAll(attachmentSelector)).some(visible);
            }

            function contentOf(composer) {
                if (isPlain(composer)) return composer.value;
                return (composer.textContent || '').replace(/[\u200B\uFEFF]/g, '').trim();
            }

            window.__thinspaceHasUnsentDraft = function() {
                if (!isComposerRoute()) return false;
                const composer = findComposer(false);
                return !!composer && (composing || !!contentOf(composer) || hasAttachments(composer));
            };

            function stopWaiting() {
                pending = null;
                observer?.disconnect();
                observer = null;
                clearTimeout(retryTimer);
                retryTimer = 0;
            }

            function cancel() {
                stopWaiting();
                allowInsertion = false;
                focusedComposer = null;
            }

            window.__thinspaceCancelComposerActions = cancel;
            window.addEventListener('pagehide', cancel);

            for (const eventType of ['pointerdown', 'keydown', 'beforeinput', 'input']) {
                document.addEventListener(eventType, function(event) {
                    if (event.isTrusted && !applying) cancel();
                }, true);
            }
            document.addEventListener('compositionstart', function() {
                composing = true;
                cancel();
            }, true);
            document.addEventListener('compositionend', function() {
                composing = false;
            }, true);
            document.addEventListener('focusin', function(event) {
                if (applying) return;
                if ((pending && event.target !== findComposer()) ||
                    (focusedComposer && event.target !== focusedComposer)) cancel();
            }, true);

            function insertPlain(composer, quotation) {
                const original = composer.value;
                const start = composer.selectionStart;
                const end = composer.selectionEnd;
                const direction = composer.selectionDirection;
                const value = original + quotation;
                const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
                setter.call(composer, value);
                composer.dispatchEvent(new InputEvent('input', {
                    inputType: 'insertText', data: quotation, bubbles: true
                }));
                if (composer.value === value && document.activeElement === composer) {
                    composer.setSelectionRange(start, end, direction);
                }
            }

            function moveCaretToStart(composer) {
                const selection = window.getSelection();
                if (!selection) return;
                const range = document.createRange();
                range.selectNodeContents(composer);
                range.collapse(true);
                selection.removeAllRanges();
                selection.addRange(range);
            }

            function insertRich(composer, quotation) {
                moveCaretToStart(composer);
                let accepted = false;
                try {
                    const data = new DataTransfer();
                    data.setData('text/plain', quotation);
                    const event = new ClipboardEvent('paste', {
                        clipboardData: data, bubbles: true, cancelable: true
                    });
                    // A consumed paste may commit asynchronously. Never
                    // issue a second insertion for that event.
                    accepted = !composer.dispatchEvent(event) || !!contentOf(composer);
                } catch (_) {}
                if (!accepted && document.activeElement === composer) {
                    try {
                        document.execCommand('insertText', false, quotation);
                    } catch (_) {}
                }
                if (contentOf(composer) && document.activeElement === composer) {
                    moveCaretToStart(composer);
                }
            }

            function insertQuote(composer, payload) {
                if (hasAttachments(composer)) return;
                const quotation = '\n\n\n--- ' + payload.source + ' ---\n' + payload.text;
                if (isPlain(composer)) {
                    if (!composer.value.includes(quotation)) insertPlain(composer, quotation);
                } else if (!contentOf(composer)) {
                    insertRich(composer, quotation);
                }
            }

            function publishFocus() {
                try {
                    window.webkit.messageHandlers.\#(composerFocusHandler).postMessage({ focused: true });
                } catch (_) {}
            }

            function attempt() {
                if (!pending) return;
                const request = pending;
                if (!isComposerRoute() || request.path !== window.location.pathname ||
                    Date.now() >= request.deadline) {
                    cancel();
                    return;
                }

                const composer = findComposer();
                if (!composer) return;
                const active = document.activeElement;
                if (active && active !== composer &&
                    (active.matches('input, textarea, select, [role="textbox"]') ||
                        active.isContentEditable || active.closest('[role="dialog"]'))) {
                    cancel();
                    return;
                }
                applying = true;
                try {
                    if (active !== composer) composer.focus({ preventScroll: true });
                    if (document.activeElement !== composer) return;
                    stopWaiting();
                    focusedComposer = composer;
                    if (request.focus) publishFocus();
                    if (request.payload && allowInsertion) insertQuote(composer, request.payload);
                } finally {
                    applying = false;
                }
            }

            function retry() {
                retryTimer = 0;
                attempt();
                if (pending) retryTimer = setTimeout(retry, 150);
            }

            function requestAction(focus, payload) {
                if (!isComposerRoute() || composing) return false;
                const path = window.location.pathname;
                if (payload && (!allowInsertion || insertionPath !== path)) return false;
                if (focus) {
                    if (pending && pending.path !== path) stopWaiting();
                    allowInsertion = true;
                    insertionPath = path;
                }
                if (!pending) {
                    pending = {
                        path: path,
                        deadline: Date.now() + 4000,
                        focus: false,
                        payload: null
                    };
                }
                pending.focus ||= focus;
                pending.payload ||= payload;
                attempt();
                if (!pending || observer) return true;

                // Observe the document so a composer can appear before load
                // finishes. The timer also catches visibility changes from CSS.
                observer = new MutationObserver(attempt);
                observer.observe(document, {
                    childList: true,
                    subtree: true,
                    attributes: true,
                    attributeFilter: ['class', 'style', 'hidden', 'inert', 'contenteditable',
                        'disabled', 'readonly', 'aria-hidden', 'aria-disabled']
                });
                retryTimer = setTimeout(retry, 150);
                return true;
            }

            window.__thinspaceFocusComposer = function() {
                return requestAction(true, null);
            };
            window.__thinspaceInsertSelection = function(payload) {
                if (typeof payload?.text !== 'string' || !payload.text) return false;
                return requestAction(false, payload);
            };
        })();
        """#
    }
}
