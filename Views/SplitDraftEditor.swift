//
//  SplitDraftEditor.swift
//  Thinspace
//

import AppKit
import SwiftUI

/// Preserve selection, input context and undo while the glass changes shape.
struct SplitDraftEditor: NSViewRepresentable {
    let composer: NativeComposer
    let providerName: String
    let presented: Bool
    var heightLimit: CGFloat = Editor.maxHeight
    var onFocusChange: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Measurement { Measurement() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let editor = Editor(frame: .zero)
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.font = Editor.draftFont
        editor.textColor = .labelColor
        // Provider tints can disappear against either appearance of the glass.
        editor.insertionPointColor = .labelColor
        editor.defaultParagraphStyle = Editor.paragraph
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.delegate = editor
        editor.registerForDraggedTypes(editor.acceptableDragTypes)
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        // Don't flash a scroll thumb in the empty field on every summon.
        let needsScroller = !composer.text.isEmpty &&
            context.coordinator.height(for: composer.text, width: max(1, scroll.bounds.width)) >= heightLimit
        if scroll.hasVerticalScroller != needsScroller { scroll.hasVerticalScroller = needsScroller }
        editor.composer = composer
        editor.onFocusChange = onFocusChange
        if editor.isEditable != context.environment.isEnabled {
            editor.isEditable = context.environment.isEnabled
            editor.isSelectable = context.environment.isEnabled
        }
        let editing = composer.editingMessageID != nil
        editor.configureAccessibility(provider: providerName, editing: editing)
        let loadingEdit = editing && editor.draftRevision != composer.draftRevision
        editor.apply(text: composer.text, selection: composer.selection, revision: composer.draftRevision)
        if presented && (loadingEdit || !editor.presented || editor.lastFocus != composer.focusRequest) {
            editor.requestFocus()
        }
        editor.presented = presented
        editor.lastFocus = composer.focusRequest
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let height = context.coordinator.height(for: composer.text, width: max(1, width))
        return CGSize(width: width, height: min(height, heightLimit))
    }

    /// AppKit still has the previous width during SwiftUI's layout pass.
    /// Measure the first few lines with the same TextKit layout as the editor.
    /// NSString's boundingRect omits some fallback fonts' extra leading.
    @MainActor final class Measurement {
        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container = NSTextContainer()
        private var measuredText = ""
        private var measuredHeight = Editor.lineHeight
        private var fillsAllLines = false

        init() {
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        func height(for text: String, width: CGFloat) -> CGFloat {
            // SwiftUI can ask for the same measurement repeatedly during a
            // glass transition. Avoid bridging the TextKit storage each time.
            if measuredText != text {
                measuredText = text
                // Four hard breaks guarantee the cap at every width. Bound
                // the scan so a long single paragraph still goes to TextKit.
                let wasFull = fillsAllLines
                fillsAllLines = Self.hasFourBreaks(text)
                if fillsAllLines {
                    if !wasFull { storage.mutableString.setString("") }
                    return Editor.maxHeight
                }
                let value = text.last?.isNewline == true ? text + " " : text
                storage.setAttributedString(NSAttributedString(
                    string: value,
                    attributes: [.font: Editor.draftFont, .paragraphStyle: Editor.paragraph]
                ))
            } else if fillsAllLines {
                return Editor.maxHeight
            } else if container.size.width == width {
                return measuredHeight
            }
            if container.size.width != width {
                container.size = NSSize(width: width, height: Editor.maxHeight + Editor.lineHeight)
            }
            layout.ensureLayout(for: container)
            let height = ceil(layout.usedRect(for: container).height)
            measuredHeight = min(Editor.maxHeight, max(Editor.lineHeight, height))
            return measuredHeight
        }

        private static func hasFourBreaks(_ text: String) -> Bool {
            var breaks = 0
            for byte in text.utf8.prefix(4096) where byte == 10 {
                breaks += 1
                if breaks == 4 { return true }
            }
            return false
        }
    }

    final class Editor: NSTextView, NSTextViewDelegate {
        static let draftFont = NSFont.systemFont(ofSize: 17)
        static let lineHeight: CGFloat = 26
        static let maxHeight = 4 * lineHeight
        static let paragraph: NSParagraphStyle = {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = lineHeight
            style.alignment = .natural
            style.baseWritingDirection = .natural
            return style
        }()

        weak var composer: NativeComposer?
        var onFocusChange: ((Bool) -> Void)?
        private var accessibilityPrompt: String?
        private let drop = SplitDropTarget()
        var presented = false
        var lastFocus: Int?
        private var applying = false
        private var focusReportPending = false
        private(set) var draftRevision: Int?
        private var beganWithMarkedText = false
        private var insertingLineBreak = false
        private let draftUndo = UndoManager()
        override var undoManager: UndoManager? { draftUndo }

        func configureAccessibility(provider: String, editing: Bool) {
            let prompt = editing ? "Edit message to \(provider)" : "Message \(provider)"
            guard prompt != accessibilityPrompt else { return }
            accessibilityPrompt = prompt
            setAccessibilityLabel(prompt)
            setAccessibilityHelp(editing
                ? "Press Return to resubmit, Shift-Return for a new line, or Escape to cancel editing."
                : "Press Return to send. Press Shift-Return for a new line.")
        }

        override func becomeFirstResponder() -> Bool {
            guard super.becomeFirstResponder() else { return false }
            reportFocusChange()
            return true
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            reportFocusChange()
            return true
        }

        private func reportFocusChange() {
            // The window finishes updating firstResponder after these callbacks.
            guard !focusReportPending else { return }
            focusReportPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.focusReportPending = false
                self.onFocusChange?(self.window?.firstResponder === self)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                // A queued focus request can outlive the click that opens the picker.
                guard let self, self.acceptsInput, self.composer?.pickerOpen == false, self.composer?.focusHistorySearch == false,
                      let window = self.window, window.isKeyWindow,
                      window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor else { return }
                if window.firstResponder === self || window.makeFirstResponder(self) {
                    InteractionMetrics.shared.didFocus()
                }
            }
        }

        func apply(text: String, selection: NSRange, revision: Int) {
            applying = true
            defer { applying = false }
            // An empty draft can still have undo history or marked text from
            // another chat. Never let either follow a change of destination.
            let loadingDraft = draftRevision != revision
            if loadingDraft {
                draftRevision = revision
                if hasMarkedText() {
                    unmarkText()
                    inputContext?.discardMarkedText()
                }
                draftUndo.removeAllActions()
            }
            guard !hasMarkedText() else { return }
            if string != text {
                draftUndo.removeAllActions()
                string = text
                if text.isEmpty {
                    typingAttributes = [.font: Self.draftFont, .paragraphStyle: Self.paragraph,
                                        .foregroundColor: NSColor.labelColor]
                }
            }
            let count = text.utf16.count
            let start = min(selection.location, count)
            let range = NSRange(location: start, length: min(selection.length, count - start))
            let selectionChanged = selectedRange() != range
            if selectionChanged { setSelectedRange(range) }
            if loadingDraft || selectionChanged { scrollRangeToVisible(range) }
        }

        func textDidChange(_ notification: Notification) {
            guard !applying, let composer, draftRevision == composer.draftRevision else { return }
            composer.text = string
            composer.selection = selectedRange()
            enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !applying, let composer, draftRevision == composer.draftRevision,
                  window?.firstResponder === self else { return }
            let range = selectedRange()
            guard composer.selection != range, composer.text == string else { return }
            composer.selection = range
        }

        override func keyDown(with event: NSEvent) {
            // Inspect the event delivered to this view. The input manager can
            // commit marked text before it asks about Return or Escape.
            beganWithMarkedText = hasMarkedText()
            insertingLineBreak = event.modifierFlags.contains(.shift)
            defer {
                beganWithMarkedText = false
                insertingLineBreak = false
            }
            super.keyDown(with: event)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !beganWithMarkedText, !hasMarkedText(), let composer else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                guard !insertingLineBreak else { return false }
                // The editor can still be first responder while the popover opens.
                if acceptsInput, !composer.pickerOpen, composer.canSend { composer.send() }
            case #selector(NSResponder.cancelOperation(_:)):
                guard window?.attachedSheet == nil else { return false }
                if composer.pickerOpen {
                    composer.setPickerOpen(false)
                } else if acceptsInput, composer.editingMessageID != nil {
                    composer.cancelEditing()
                } else {
                    return false
                }
            case #selector(NSResponder.insertTab(_:)):
                window?.selectNextKeyView(self)
            case #selector(NSResponder.insertBacktab(_:)):
                window?.selectPreviousKeyView(self)
            default:
                return false
            }
            return true
        }

        // NSTextView negotiates its own drag operation before SwiftUI's
        // surrounding target sees the drop. In a plain-text view, relying on
        // readSelection alone can reject a file before that method runs.
        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            SplitDropPart.attachmentTypes + [.string] + super.acceptableDragTypes
        }

        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            SplitDropPart.attachmentTypes + super.readablePasteboardTypes
        }

        private var acceptsInput: Bool {
            guard let composer else { return false }
            return presented && isEditable && draftRevision == composer.draftRevision
        }

        private func canHandle(_ sender: NSDraggingInfo) -> Bool {
            // Preserve AppKit's built-in handling for repositioning a selection.
            guard (sender.draggingSource as? NSTextView) !== self else { return false }
            return sender.draggingPasteboard.availableType(from: SplitDropPart.attachmentTypes + [.string]) != nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard canHandle(sender) else { return super.draggingEntered(sender) }
            return drop.begin(sender, composer: composer, enabled: acceptsInput)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard drop.active else { return super.draggingUpdated(sender) }
            return drop.update(sender, composer: composer, enabled: acceptsInput)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard canHandle(sender) else { return super.prepareForDragOperation(sender) }
            return !drop.operation(sender, composer: composer, enabled: acceptsInput).isEmpty
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard canHandle(sender) else { return super.performDragOperation(sender) }
            return drop.perform(sender, composer: composer, enabled: acceptsInput, editor: self)
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            guard drop.active else { return super.draggingExited(sender) }
            drop.end()
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            drop.end()
            super.draggingEnded(sender)
        }

        override func paste(_ sender: Any?) {
            guard acceptsInput else { return }
            if !insertAttachments(from: .general) { super.paste(sender) }
        }

        override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            guard acceptsInput else { return false }
            return insertAttachments(from: pasteboard) || super.readSelection(from: pasteboard, type: type)
        }

        private func insertAttachments(from board: NSPasteboard) -> Bool {
            guard let composer, board.availableType(from: SplitDropPart.attachmentTypes) != nil else { return false }
            SplitDropPart.insert(from: board, to: composer, editor: self)
            // A rejected or duplicate attachment should not fall through
            // into NSTextView's plain-text filename paste.
            return true
        }
    }
}
