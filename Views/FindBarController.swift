//
//  FindBarController.swift
//  Thinspace
//

import AppKit

/// The titlebar accessory is independent of the toolbar's saved layout.
@MainActor
final class FindBarController: NSTitlebarAccessoryViewController, NSSearchFieldDelegate {
    private let webViewModel: WebViewModel
    private let onClose: () -> Void
    private let search = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private var navigation: NSSegmentedControl?
    private weak var window: NSWindow?
    private weak var previousResponder: NSResponder?
    private var query = ""
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0

    var isVisible: Bool {
        window?.isVisible == true && window?.isMiniaturized == false
    }

    init(webViewModel: WebViewModel, onClose: @escaping () -> Void) {
        self.webViewModel = webViewModel
        self.onClose = onClose
        super.init(nibName: nil, bundle: nil)
        layoutAttribute = .bottom
        automaticallyAdjustsSize = false
        fullScreenMinHeight = 38
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 38))

        search.placeholderString = "Find on Page"
        search.setAccessibilityLabel("Find on Page")
        search.delegate = self
        search.target = self
        search.action = #selector(searchChanged)
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)

        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.alignment = .right

        let buttons = NSSegmentedControl(
            images: [
                NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous Match")!,
                NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next Match")!
            ],
            trackingMode: .momentary,
            target: self,
            action: #selector(navigate(_:))
        )
        buttons.setToolTip("Previous Match (⇧⌘G)", forSegment: 0)
        buttons.setToolTip("Next Match (⌘G)", forSegment: 1)
        buttons.isEnabled = false
        navigation = buttons

        let done = NSButton(title: "Done", target: self, action: #selector(closeAction))
        done.bezelStyle = .toolbar
        done.keyEquivalent = "\u{1b}"

        let row = NSStackView(views: [search, status, buttons, done])
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)
        let preferredSearchWidth = search.widthAnchor.constraint(equalToConstant: 220)
        preferredSearchWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            search.widthAnchor.constraint(greaterThanOrEqualToConstant: 104),
            preferredSearchWidth,
            status.widthAnchor.constraint(greaterThanOrEqualToConstant: 66)
        ])
        view = container
    }

    func show(in window: NSWindow) {
        self.window = window
        previousResponder = window.firstResponder
        window.addTitlebarAccessoryViewController(self)
        focusSearch()
    }

    func isAttached(to window: NSWindow) -> Bool {
        self.window === window
    }

    func focusSearch() {
        search.selectText(nil)
    }

    func close(restoreFocus: Bool) {
        searchTask?.cancel()
        searchGeneration += 1
        if !query.isEmpty {
            webViewModel.clearFind()
        }
        guard let window else { return }
        let searchHadFocus = search.currentEditor() != nil ||
            (window.firstResponder as? NSView)?.isDescendant(of: view) == true
        if let index = window.titlebarAccessoryViewControllers.firstIndex(where: { $0 === self }) {
            window.removeTitlebarAccessoryViewController(at: index)
        }
        if restoreFocus, searchHadFocus {
            if let previous = previousResponder as? NSView, previous.window === window,
               window.makeFirstResponder(previous) {
                return
            }
            if webViewModel.wkWebView.window === window {
                window.makeFirstResponder(webViewModel.wkWebView)
            }
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        searchChanged()
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            closeAction()
        case #selector(NSResponder.insertNewline(_:)):
            findAgain(forward: NSApp.currentEvent?.modifierFlags.contains(.shift) != true)
        default:
            return false
        }
        return true
    }

    func findAgain(forward: Bool) {
        if query.isEmpty {
            focusSearch()
        } else {
            find(forward: forward, after: .zero)
        }
    }

    @objc private func closeAction() { onClose() }

    @objc private func navigate(_ sender: NSSegmentedControl) {
        findAgain(forward: sender.selectedSegment == 1)
    }

    @objc private func searchChanged() {
        guard search.stringValue != query else { return }
        query = search.stringValue
        status.stringValue = ""
        navigation?.isEnabled = !query.isEmpty
        if query.isEmpty {
            searchTask?.cancel()
            searchGeneration += 1
            webViewModel.clearFind()
        } else {
            find(forward: true, after: .milliseconds(150))
        }
    }

    private func find(forward: Bool, after delay: Duration) {
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        searchTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard let self, !Task.isCancelled, self.isVisible else { return }
            let webView = self.webViewModel.wkWebView
            self.webViewModel.findInPage(self.query, forward: forward) { [weak self, weak webView] found in
                guard let self, generation == self.searchGeneration,
                      self.webViewModel.wkWebView === webView else { return }
                self.status.stringValue = found ? "" : "No matches"
            }
        }
    }
}
