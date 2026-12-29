//
//  SelectionCapture.swift
//  Thinspace
//

import AppKit
import ApplicationServices

/// What the user had selected in another application when the Chat Bar opened.
struct CapturedSelection: Sendable {
    let text: String
    let appName: String
    /// File name, page URL, or window title — whichever the source app exposes.
    let documentLabel: String?

    /// The attribution shown above the quoted text, e.g. `Preview · paper.pdf`.
    var sourceLabel: String {
        guard let documentLabel, !documentLabel.isEmpty else { return appName }
        return "\(appName) · \(documentLabel)"
    }
}

/// Reads the selected text out of the frontmost application over the
/// Accessibility API.
///
/// Every entry point is gated on the `captureSelectedText` preference. While it
/// is off nothing is observed, no Accessibility call is made, and the system
/// permission prompt is never shown — enabling the toggle is the only thing in
/// the app that can trigger it.
@MainActor
final class SelectionCaptureService {
    static let shared = SelectionCaptureService()

    private var activationObserver: NSObjectProtocol?
    private var lastActiveApp: (pid: pid_t, name: String)?

    private init() {}

    var isEnabled: Bool {
        UserDefaults.standard.bool(
            forKey: UserDefaultsKeys.captureSelectedText.rawValue
        )
    }

    /// Reflects the granted permission without ever prompting for it.
    var isTrusted: Bool { AXIsProcessTrusted() }

    var isReady: Bool { isEnabled && isTrusted }

    // MARK: - Lifecycle

    /// Called at launch and whenever the preference changes. Tracking exists so
    /// a selection stays attributable after its app has been backgrounded.
    func syncWithPreference() {
        isEnabled ? startTracking() : stopTracking()
    }

    /// Shows the system Accessibility prompt. Reachable only from the Settings
    /// toggle, so a user who leaves the feature off never sees it.
    @discardableResult
    func requestPermission() -> Bool {
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
    }

    func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func startTracking() {
        guard activationObserver == nil else { return }
        // Seeded because the feature can be switched on while another app is
        // already frontmost, before any activation notification arrives.
        recordActivation(NSWorkspace.shared.frontmostApplication)
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.recordActivation(
                    notification.userInfo?[NSWorkspace.applicationUserInfoKey]
                        as? NSRunningApplication
                )
            }
        }
    }

    private func stopTracking() {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        lastActiveApp = nil
    }

    private func recordActivation(_ app: NSRunningApplication?) {
        guard let app,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        lastActiveApp = (app.processIdentifier, app.localizedName ?? "Unknown App")
    }

    // MARK: - Capture

    /// Snapshot the source app before the panel becomes key. Give its focused
    /// element and window one short, batched read. A slow app gets a second
    /// chance on the worker without holding up presentation.
    func beginCapture() -> SelectionCapture? {
        guard isReady, !NSApp.isActive else { return nil }
        recordActivation(NSWorkspace.shared.frontmostApplication)
        guard let source = lastActiveApp else { return nil }
        let snapshot = AccessibilityReader.focusSnapshot(pid: source.pid, timeout: 0.015)
        return SelectionCapture {
            AccessibilityReader.selection(source: source, snapshot: snapshot)
        }
    }
}

/// A capture in flight. The walk starts on creation, so it overlaps the Chat
/// Bar's presentation instead of delaying it.
final class SelectionCapture: @unchecked Sendable {
    private let group = DispatchGroup()
    /// Written once on the global queue before `group.leave()`, and read only
    /// by the block `group.notify` submits after that leave. Dispatch orders the
    /// read after the write, so the two never overlap.
    private var result: CapturedSelection?

    init(resolve: @escaping @Sendable () -> CapturedSelection?) {
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            result = resolve()
            group.leave()
        }
    }

    /// Hands a found selection to `completion` on the main queue, behind every
    /// block already queued there when this is called — even when the walk has
    /// already finished. Nothing is delivered when nothing was found.
    func deliver(_ completion: @escaping @MainActor (CapturedSelection) -> Void) {
        group.notify(queue: .main) { [self] in
            guard let result else { return }
            MainActor.assumeIsolated { completion(result) }
        }
    }
}

private enum AccessibilityReader {
    /// Immutable AX references handed off from the main thread to one worker.
    struct FocusSnapshot: @unchecked Sendable {
        let focused: AXUIElement?
        let window: AXUIElement?
    }

    static let messagingTimeout: Float = 0.10
    static let maximumCharacters = 20_000
    /// Bounds the walk up to the containing window for elements that do not
    /// answer `kAXWindowAttribute` directly.
    static let maximumParentHops = 12
    /// Bounds the descendant search. A hit is fast — Safari answers in 12 nodes
    /// — but a miss walks the whole budget, and summoning the Chat Bar with
    /// nothing selected is the common case. This ceiling is therefore paid on
    /// ordinary hotkey presses — off the main thread, but still as reads the
    /// source app has to answer — and is kept low on purpose.
    static let maximumSearchNodes = 80
    static let maximumSearchDepth = 10

    /// A web area answers for its own selection, and its children are the whole
    /// page. Descending into one would enumerate a DOM over IPC.
    static let webAreaRole = "AXWebArea"

    /// Window chrome cannot hold a page selection, and not descending into it is
    /// most of what keeps the search cheap. A selection in Safari's address bar
    /// still resolves, through the focused-element path that runs first.
    static let chromeRoles: Set<String> = [
        kAXToolbarRole, kAXMenuBarRole, kAXMenuBarItemRole, kAXButtonRole,
        kAXPopUpButtonRole, kAXImageRole, kAXCheckBoxRole, kAXRadioButtonRole,
        kAXSliderRole, kAXProgressIndicatorRole
    ]

    static func focusSnapshot(pid: pid_t, timeout: Float) -> FocusSnapshot {
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, timeout) == .success else {
            return FocusSnapshot(focused: nil, window: nil)
        }
        let values = multipleValues(application, [
            kAXFocusedUIElementAttribute,
            kAXFocusedWindowAttribute
        ])
        return FocusSnapshot(focused: uiElement(values[0]), window: uiElement(values[1]))
    }

    static func selection(
        source: (pid: pid_t, name: String),
        snapshot: FocusSnapshot
    ) -> CapturedSelection? {
        // Setting the system-wide timeout bounds all subsequent tree reads.
        // Focus may already have moved. Never quote a different app.
        let systemFocus = systemWideFocusedElement()
        let targets = snapshot.focused == nil && snapshot.window == nil
            ? focusSnapshot(pid: source.pid, timeout: messagingTimeout) : snapshot
        if let focused = targets.focused,
           let selection = selection(from: focused, appName: source.name) {
            return selection
        }
        if let focused = systemFocus, pid(of: focused) == source.pid,
           !(targets.focused.map { CFEqual($0, focused) } ?? false),
           let selection = selection(from: focused, appName: source.name) {
            return selection
        }

        // A Safari page selection belongs to its web area, which need not
        // be the focused element.
        guard let window = targets.window,
              let text = searchForSelectedText(under: window) else { return nil }
        return CapturedSelection(
            text: truncated(text),
            appName: source.name,
            documentLabel: documentLabel(ofWindow: window)
        )
    }

    /// Breadth-first and tightly bounded. The web area holding a page selection
    /// sits only a few levels under the window, so this finds it quickly or not
    /// at all rather than crawling a whole UI tree over IPC.
    private static func searchForSelectedText(under window: AXUIElement) -> String? {
        var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
        var visited = 0

        while visited < queue.count, visited < maximumSearchNodes {
            let (element, depth) = queue[visited]
            visited += 1

            // Read first, so chrome costs one call instead of three. An unknown
            // role is kept; only roles known to be chrome are skipped.
            let role = string(element, kAXRoleAttribute)
            if let role, chromeRoles.contains(role) { continue }

            if let text = selectedText(of: element) { return text }

            guard depth < maximumSearchDepth else { continue }
            // Stopping at the web area is what keeps a miss cheap: its children
            // are the rendered page, and expanding them would turn a fruitless
            // search into thousands of cross-process reads.
            if role == webAreaRole { continue }

            for child in children(element).prefix(maximumSearchNodes - queue.count) {
                queue.append((child, depth + 1))
            }
        }
        return nil
    }

    private static func selection(
        from element: AXUIElement,
        appName: String
    ) -> CapturedSelection? {
        guard let text = selectedText(startingAt: element) else { return nil }

        return CapturedSelection(
            text: truncated(text),
            appName: appName,
            documentLabel: documentLabel(for: element)
        )
    }

    /// WebKit hosts report the selection on the enclosing web area rather than
    /// on whichever node holds focus, so an empty answer is retried up the
    /// parent chain before giving up. The three attributes each hop needs are
    /// fetched in one round trip instead of two or three.
    private static func selectedText(startingAt element: AXUIElement) -> String? {
        var current = element
        for _ in 0...maximumParentHops {
            let values = multipleValues(current, [
                kAXSelectedTextAttribute,
                "AXSelectedTextMarkerRange",
                kAXParentAttribute
            ])
            if let text = nonEmpty(values[0] as? String) { return text }
            if let range = values[1],
               let text = stringForTextMarkerRange(range, of: current) {
                return text
            }
            guard let parentRef = values[2],
                  CFGetTypeID(parentRef) == AXUIElementGetTypeID() else { break }
            current = (parentRef as! AXUIElement)
        }
        return nil
    }

    /// Native text views answer `AXSelectedText`. WebKit does not implement it
    /// for general web content and exposes the selection as a text-marker range
    /// instead, which has to be resolved to a string through a parameterized
    /// attribute — this is the route VoiceOver uses to read a Safari selection.
    private static func selectedText(of element: AXUIElement) -> String? {
        if let text = nonEmpty(string(element, kAXSelectedTextAttribute)) { return text }

        guard let range = value(element, "AXSelectedTextMarkerRange") else { return nil }
        return stringForTextMarkerRange(range, of: element)
    }

    private static func stringForTextMarkerRange(
        _ range: CFTypeRef,
        of element: AXUIElement
    ) -> String? {
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element,
            "AXStringForTextMarkerRange" as CFString,
            range,
            &result
        ) == .success else { return nil }
        return nonEmpty(result as? String)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// `AXDocument` is what document-based apps expose: a file URL in Preview,
    /// TextEdit and Pages, the page URL in Safari. Apps that set no document,
    /// such as Terminal and Mail, fall back to their window title.
    private static func documentLabel(for element: AXUIElement) -> String? {
        guard let window = containingWindow(of: element) else { return nil }
        return documentLabel(ofWindow: window)
    }

    private static func documentLabel(ofWindow window: AXUIElement) -> String? {
        if let document = string(window, kAXDocumentAttribute),
           let url = URL(string: document) {
            guard url.isFileURL else { return document }
            let name = url.lastPathComponent
            return name.removingPercentEncoding ?? name
        }
        return string(window, kAXTitleAttribute)
    }

    private static func containingWindow(of element: AXUIElement) -> AXUIElement? {
        if let window = self.element(element, kAXWindowAttribute) { return window }

        var current = element
        for _ in 0..<maximumParentHops {
            guard let parent = self.element(current, kAXParentAttribute) else { return nil }
            if string(parent, kAXRoleAttribute) == kAXWindowRole { return parent }
            current = parent
        }
        return nil
    }

    private static func truncated(_ text: String) -> String {
        guard text.count > maximumCharacters else { return text }
        return String(text.prefix(maximumCharacters)) + "\n… (truncated)"
    }

    // MARK: - Attribute helpers

    private static func systemWideFocusedElement() -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        _ = AXUIElementSetMessagingTimeout(systemWide, messagingTimeout)
        return element(systemWide, kAXFocusedUIElementAttribute)
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(
            element,
            attribute as CFString,
            &result
        ) == .success else { return nil }
        return result
    }

    private static func element(
        _ element: AXUIElement,
        _ attribute: String
    ) -> AXUIElement? {
        uiElement(value(element, attribute))
    }

    private static func uiElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    /// One round trip for several attributes. A failed attribute comes back as
    /// an AXValue error placeholder; those map to nil so callers see exactly
    /// what the single-attribute helpers would have returned.
    private static func multipleValues(
        _ element: AXUIElement,
        _ attributes: [String]
    ) -> [CFTypeRef?] {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(
            element,
            attributes as CFArray,
            AXCopyMultipleAttributeOptions(),
            &raw
        ) == .success,
              let values = raw as [AnyObject]?,
              values.count == attributes.count else {
            return [CFTypeRef?](repeating: nil, count: attributes.count)
        }
        return values.map { entry in
            let ref = entry as CFTypeRef
            if CFGetTypeID(ref) == AXValueGetTypeID(),
               AXValueGetType((ref as! AXValue)) == .axError {
                return nil
            }
            return ref
        }
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func pid(of element: AXUIElement) -> pid_t? {
        var result: pid_t = 0
        guard AXUIElementGetPid(element, &result) == .success else { return nil }
        return result
    }
}
