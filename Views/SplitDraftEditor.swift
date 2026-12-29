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
    let accent: NSColor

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
        editor.defaultParagraphStyle = Editor.paragraph
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.delegate = editor
        editor.registerForDraggedTypes(editor.acceptableDragTypes)
        editor.setAccessibilityHelp("Press Return to send. Press Shift-Return for a new line.")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        // Don't flash a scroll thumb in the empty field on every summon.
        let needsScroller = (composer.text as NSString).length > 0 &&
            context.coordinator.height(for: composer.text, width: max(1, scroll.bounds.width)) >= Editor.maxHeight
        if scroll.hasVerticalScroller != needsScroller { scroll.hasVerticalScroller = needsScroller }
        editor.composer = composer
        editor.setAccessibilityLabel("Message \(providerName)")
        editor.insertionPointColor = accent
        editor.apply(text: composer.text, selection: composer.selection, revision: composer.draftRevision)
        if presented && (!editor.presented || editor.lastFocus != composer.focusRequest) {
            editor.requestFocus()
        }
        editor.presented = presented
        editor.lastFocus = composer.focusRequest
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let height = context.coordinator.height(for: composer.text, width: max(1, width))
        return CGSize(width: width, height: height)
    }

    /// AppKit still has the previous width during SwiftUI's layout pass.
    /// Measure the first few lines with the same TextKit layout as the editor.
    /// NSString's boundingRect omits some fallback fonts' extra leading.
    @MainActor final class Measurement {
        private let storage = NSTextStorage()
        private let layout = NSLayoutManager()
        private let container = NSTextContainer()

        init() {
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            storage.addLayoutManager(layout)
        }

        func height(for text: String, width: CGFloat) -> CGFloat {
            let value = text.last?.isNewline == true ? text + " " : text
            if storage.string != value {
                storage.setAttributedString(NSAttributedString(
                    string: value,
                    attributes: [.font: Editor.draftFont, .paragraphStyle: Editor.paragraph]
                ))
            }
            if container.size.width != width {
                container.size = NSSize(width: width, height: Editor.maxHeight + Editor.lineHeight)
            }
            layout.ensureLayout(for: container)
            let height = ceil(layout.usedRect(for: container).height)
            return min(Editor.maxHeight, max(Editor.lineHeight, height))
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
        private let drop = SplitDropTarget()
        var presented = false
        var lastFocus: Int?
        private var applying = false
        private var draftRevision: Int?
        private var insertingLineBreak = false
        private let draftUndo = UndoManager()
        override var undoManager: UndoManager? { draftUndo }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { requestFocus() }
        }

        func requestFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.presented, self.isEditable, let window = self.window, window.isKeyWindow,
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
            if draftRevision != revision {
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
            let count = (text as NSString).length
            let start = min(selection.location, count)
            let range = NSRange(location: start, length: min(selection.length, count - start))
            if selectedRange() != range {
                setSelectedRange(range)
                scrollRangeToVisible(range)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !applying, let composer, draftRevision == composer.draftRevision else { return }
            composer.text = string
            composer.selection = selectedRange()
            enclosingScrollView?.invalidateIntrinsicContentSize()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !applying, let composer, draftRevision == composer.draftRevision,
                  window?.firstResponder === self,
                  composer.text == string else { return }
            composer.selection = selectedRange()
        }

        override func keyDown(with event: NSEvent) {
            // Inspect the event delivered to this view. The input manager can
            // commit marked text before it asks the delegate about Return.
            insertingLineBreak = event.modifierFlags.contains(.shift) || hasMarkedText()
            defer { insertingLineBreak = false }
            super.keyDown(with: event)
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !hasMarkedText(), let composer else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                guard !insertingLineBreak else { return false }
                if draftRevision == composer.draftRevision, composer.canSend { composer.send() }
            case #selector(NSResponder.cancelOperation(_:)) where composer.pickerOpen:
                composer.setPickerOpen(false)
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
            drop.end(composer)
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            drop.end(composer)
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
