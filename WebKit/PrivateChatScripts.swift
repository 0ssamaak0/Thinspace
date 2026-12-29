//
//  PrivateChatScripts.swift
//  Thinspace
//

extension UserScripts {
    static func privateChatObserverSource(for adapter: any ProviderAdapter) -> String {
        let controlSelectors = adapter.privateChatControlSelectors
            .map(ProviderJS.quote).joined(separator: ", ")
        let menuToggleSelectors = adapter.privateChatMenuToggleSelectors
            .map(ProviderJS.quote).joined(separator: ", ")
        let menuCloseSelectors = adapter.privateChatMenuCloseSelectors
            .map(ProviderJS.quote).joined(separator: ", ")
        return #"""
        (function() {
            if (window.__thinspacePrivateChatObserverInstalled) return;
            window.__thinspacePrivateChatObserverInstalled = true;

            \#(ProviderJS.visible)
            \#(ProviderJS.normalize)
            const controlSelectors = [\#(controlSelectors)];
            const menuToggleSelectors = [\#(menuToggleSelectors)];
            const menuCloseSelectors = [\#(menuCloseSelectors)];
            const menuItemSelector = \#(ProviderJS.quote(adapter.privateChatMenuItemSelector));
            const clickable = 'button, [role="button"], [role="switch"], [role^="menuitem"], [role="option"]';
            const excluded = '[hidden], [aria-hidden="true"], [inert], article, [contenteditable], [role="log"], ' +
                '[data-message-author-role], [data-message-id], [data-testid^="conversation-turn"], ' +
                '[data-testid="user-message"], [data-testid="assistant-message"], [data-turn], ' +
                '.font-claude-message, user-query, model-response, response-container';
            const modeName = '(?:(?:temporary|incognito)(?: (?:chat|mode))?|private (?:chat|mode))';
            const enterMode = new RegExp('^(?:turn on|enable|enter|start) (?:(?:an?|the) )?' + modeName + '$', 'i');
            const exitMode = new RegExp('^(?:turn off|disable|exit|leave|end|stop using) (?:(?:an?|the) )?' + modeName + '$', 'i');
            const modeControlName = new RegExp('^(?:(?:toggle|use) )?' + modeName + '$', 'i');
            let lastState = null;
            let burstScheduled = false;
            let clearUnknownAfterBurst = false;
            let activationTimer = 0;
            let activation = null;
            let verifyingExit = false;
            let observedURL = window.location.href;

            function isChatRoute() {
                const path = window.location.pathname.replace(/\/$/, '') || '/';
                return \#(adapter.composerRoute);
            }

            function elementNames(element) {
                const text = Array.from(element.childNodes, node => node.textContent).join(' ');
                const names = [element.getAttribute('aria-label'), element.getAttribute('title'),
                    text, element.textContent];
                for (const attribute of ['aria-labelledby', 'aria-describedby']) {
                    for (const id of normalize(element.getAttribute(attribute)).split(' ').filter(Boolean)) {
                        const label = document.getElementById(id);
                        if (label && (attribute === 'aria-labelledby' || label.getAttribute('role') === 'tooltip')) {
                            names.push(label.textContent);
                        }
                    }
                }
                return names.map(normalize).filter(Boolean);
            }

            function controlNames(control) {
                return elementNames(control).map(name => name.replace(/(?: \([^)]*\))?[.!]?$/, ''));
            }

            function controls(selectors) {
                const matches = new Set();
                for (const selector of selectors) {
                    for (const element of document.querySelectorAll(selector)) {
                        const control = element.closest(clickable) || element.querySelector(clickable);
                        if (control && !control.closest(excluded) && visible(control)) matches.add(control);
                    }
                }
                return matches;
            }

            function explicitControlState(control) {
                const state = control.getAttribute('aria-pressed') ??
                    control.getAttribute('aria-checked') ?? control.getAttribute('data-state');
                if (/^(true|on|checked|active)$/i.test(state)) return true;
                if (/^(false|off|unchecked|inactive)$/i.test(state)) return false;

                const names = controlNames(control);
                if (names.some(name => exitMode.test(name))) return true;
                if (names.some(name => enterMode.test(name))) return false;
                return null;
            }

            function privateChatStateFromControls() {
                let inactive = false;
                for (const control of controls(controlSelectors)) {
                    if (!isPrivateControl(control)) continue;
                    const state = explicitControlState(control);
                    if (state === true) return true;
                    if (state === false) inactive = true;
                }
                return inactive ? false : null;
            }

            function privateChatIndicator(selector, activeName) {
                for (const element of document.querySelectorAll(selector)) {
                    if (element.closest(clickable + ', a[href], [role="dialog"], [role="tooltip"], ' + excluded) ||
                        !visible(element)) continue;
                    if (elementNames(element).some(name => activeName.test(name))) return true;
                }
                return null;
            }

            \#(adapter.privateChatObserverSource)

            function post(message) {
                try {
                    window.webkit.messageHandlers.\#(privateChatStateHandler).postMessage(message);
                } catch (_) {}
            }

            function detect() {
                if (!isChatRoute()) return false;
                try {
                    return detectProviderPrivateChatState();
                } catch (_) {
                    return null;
                }
            }

            // A same-URL mode change can happen while an upload is preparing.
            // Submission checks the current controls again at the point of use.
            window.__thinspacePrivateState = detect;

            function publish(state, force = false) {
                if (state === null || (!force && state === lastState)) return;
                lastState = state;
                post({ inPrivateChat: state });
            }

            function scheduleBurst(clearUnknown = false) {
                clearUnknownAfterBurst ||= clearUnknown;
                if (burstScheduled) return;
                burstScheduled = true;
                for (const delay of [75, 250, 600]) {
                    setTimeout(() => publish(detect()), delay);
                }
                setTimeout(function() {
                    burstScheduled = false;
                    const state = detect();
                    publish(state === null && clearUnknownAfterBurst && !verifyingExit ? false : state);
                    clearUnknownAfterBurst = false;
                }, 1200);
            }

            window.__thinspaceRefreshPrivateChatState = function() {
                scheduleBurst(lastState === true);
            };

            function cancelActivation() {
                activation = null;
                clearTimeout(activationTimer);
                activationTimer = 0;
            }

            window.__thinspaceCancelPrivateChatActivation = cancelActivation;
            window.addEventListener('pagehide', cancelActivation);

            function isPrivateControl(control) {
                const testID = control.getAttribute('data-testid') ||
                    control.getAttribute('data-test-id') || '';
                return /temp(orary)?[-_ ]?chat|incognito|private[-_ ]?chat/i.test(testID) ||
                    controlNames(control).some(name =>
                        modeControlName.test(name) || enterMode.test(name) || exitMode.test(name)
                    ) || (typeof isProviderPrivateChatControl === 'function' && isProviderPrivateChatControl(control));
            }

            function enabled(control) {
                return !control.disabled && control.getAttribute('aria-disabled') !== 'true';
            }

            window.__thinspaceExitPrivateChat = function() {
                if (verifyingExit) return false;
                const control = Array.from(controls(controlSelectors)).find(control =>
                    enabled(control) && controlNames(control).some(name => exitMode.test(name))
                );
                if (!control) return false;
                verifyingExit = true;
                return new Promise(function(resolve) {
                    control.click();
                    const deadline = Date.now() + 1500;
                    function verify() {
                        if (detect() === false) {
                            verifyingExit = false;
                            publish(false);
                            resolve(true);
                        } else if (Date.now() >= deadline) {
                            verifyingExit = false;
                            resolve(false);
                        } else {
                            setTimeout(verify, 100);
                        }
                    }
                    verify();
                });
            };

            function closeActivationMenu(request) {
                if (!request.menuToggle) return;
                const close = Array.from(controls(menuCloseSelectors)).find(enabled);
                if (close) close.click();
                else if (request.menuToggle.isConnected && visible(request.menuToggle) &&
                    request.menuToggle.getAttribute('aria-expanded') === 'true') request.menuToggle.click();
            }

            function attemptActivation() {
                const request = activation;
                if (!request) return;
                const state = detect();
                if (state === true) {
                    cancelActivation();
                    publish(true, true);
                    closeActivationMenu(request);
                    return;
                }
                if (!isChatRoute() || Date.now() >= request.deadline ||
                    (!request.control && request.path !== window.location.pathname)) {
                    cancelActivation();
                    publish(state);
                    post({ activationFailed: true });
                    closeActivationMenu(request);
                    return;
                }

                if (!request.control) {
                    const control = Array.from(controls(controlSelectors)).find(
                        control => enabled(control) && isPrivateControl(control)
                    );
                    if (control) {
                        request.control = control;
                        control.click();
                    } else if (!request.menuToggle) {
                        const toggle = Array.from(controls(menuToggleSelectors)).find(enabled);
                        if (toggle && toggle.getAttribute('aria-expanded') !== 'true') {
                            request.menuToggle = toggle;
                            toggle.click();
                        }
                    }
                } else if (menuItemSelector && !request.menuItemClicked) {
                    const item = Array.from(controls([menuItemSelector])).find(control =>
                        control !== request.control && enabled(control) &&
                        controlNames(control).some(name => /^temporary( chat)?$/i.test(name) || enterMode.test(name))
                    );
                    if (item) {
                        request.menuItemClicked = true;
                        item.click();
                    }
                }
                if (activation === request) activationTimer = setTimeout(attemptActivation, 100);
            }

            window.__thinspaceActivatePrivateChat = function() {
                cancelActivation();
                activation = {
                    path: window.location.pathname,
                    deadline: Date.now() + 4500,
                    control: null,
                    menuToggle: null,
                    menuItemClicked: false
                };
                attemptActivation();
                return true;
            };

            document.addEventListener('click', function(event) {
                const control = event.target instanceof Element
                    ? event.target.closest(clickable + ', a[href]')
                    : null;
                if (!control) return;
                if (isPrivateControl(control) || (lastState === true &&
                    elementNames(control).some(name => /\bnew chat\b/i.test(name)))) {
                    scheduleBurst(lastState === true);
                }
            }, true);

            function routeDidChange() {
                const currentURL = window.location.href;
                scheduleBurst(currentURL !== observedURL);
                observedURL = currentURL;
            }

            for (const method of ['pushState', 'replaceState']) {
                const original = history[method];
                history[method] = function() {
                    const previousURL = window.location.href;
                    const result = original.apply(this, arguments);
                    if (window.location.href !== previousURL) routeDidChange();
                    return result;
                };
            }
            window.addEventListener('popstate', routeDidChange);
            window.addEventListener('pageshow', function() {
                publish(detect(), true);
                routeDidChange();
            });

            function start() {
                publish(detect());
                scheduleBurst();
            }

            if (document.readyState === 'loading') {
                document.addEventListener('DOMContentLoaded', start, { once: true });
            } else {
                start();
            }
        })();
        """#
    }
}
