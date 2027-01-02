import SwiftUI

/// Per transcript. Changing a selection invalidates only the affected AppKit
/// highlights, never the SwiftUI stack or its Markdown views.
@MainActor
final class ReplySelection {
    let rows = NSHashTable<ReplyRowView>.weakObjects()
    private(set) var message: UUID?
    private(set) var anchor: ReplyPosition?
    private(set) var focus: ReplyPosition?

    var range: Range<ReplyPosition>? {
        guard let anchor, let focus, anchor != focus else { return nil }
        return min(anchor, focus)..<max(anchor, focus)
    }

    func set(_ message: UUID?, from anchor: ReplyPosition?, to focus: ReplyPosition?) {
        guard self.message != message || self.anchor != anchor || self.focus != focus else { return }
        self.message = message
        self.anchor = anchor
        self.focus = focus
        for row in rows.allObjects where row.window != nil { highlight(row) }
    }

    func highlight(_ row: ReplyRowView) {
        let block = row.content.block.id
        guard message == row.message, let range, range.lowerBound.block <= block, block <= range.upperBound.block else {
            row.highlight = nil
            return
        }
        row.highlight = range.intersection(block: block, length: row.content.text.value.length)
    }

    func clear() { set(nil, from: nil, to: nil) }
}

struct ReplySelectionSurface: NSViewRepresentable {
    let selection: ReplySelection
    let cache: NativeReplyCache
    let parser: NativeMarkdownParser

    func makeNSView(context: Context) -> ReplySelectionView {
        ReplySelectionView(selection: selection, cache: cache, parser: parser)
    }

    func updateNSView(_ view: ReplySelectionView, context: Context) {
        view.enabled = context.environment.isEnabled
    }
}

final class ReplySelectionView: NSView, NSUserInterfaceValidations {
    let selection: ReplySelection
    let cache: NativeReplyCache
    let parser: NativeMarkdownParser
    var enabled = true {
        didSet {
            if !enabled && oldValue { stopTracking(); selection.clear() }
        }
    }
    private var dragPoint: CGPoint?
    private var link: (URL, OpenURLAction)?
    private var timer: Timer?

    init(selection: ReplySelection, cache: NativeReplyCache, parser: NativeMarkdownParser) {
        self.selection = selection
        self.cache = cache
        self.parser = parser
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .cursorUpdate, .mouseMoved],
                                       owner: self))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard enabled, NSApp.currentEvent?.type != .scrollWheel, super.hitTest(point) != nil,
              row(at: convert(point, from: superview)) != nil else { return nil }
        return self
    }

    private func row(at point: CGPoint, dragging message: UUID? = nil) -> ReplyRowView? {
        var nearest: ReplyRowView?
        var best = CGFloat.infinity
        for row in selection.rows.allObjects where row.window === window && !row.isHiddenOrHasHiddenAncestor {
            if let message, row.message != message { continue }
            let local = row.convert(point, from: self)
            let distance = max(0, -local.y, local.y - row.bounds.height)
            if distance < best {
                if message == nil {
                    guard distance <= 5, !row.toolbars.contains(where: { $0.contains(local) }) else { continue }
                }
                best = distance
                nearest = row
            }
        }
        return nearest
    }

    private struct Hit {
        let row: ReplyRowView
        let line: ReplyLine
        let local: CGPoint
        let position: ReplyPosition

        var character: Int? {
            guard line.frame.contains(local) else { return nil }
            return line.glyphs.first { $0.frame.contains(local) }?.range.lowerBound
        }

        @MainActor var link: (URL, OpenURLAction)? {
            guard let index = character, let action = row.openURL,
                  let url = row.content.text.value.attribute(.link, at: index, effectiveRange: nil) as? URL else { return nil }
            return (url, action)
        }
    }

    private func hit(at point: CGPoint, dragging message: UUID? = nil) -> Hit? {
        guard let row = row(at: point, dragging: message) else { return nil }
        let local = row.convert(point, from: self)
        guard let line = row.closestLine(to: local) else { return nil }
        let offset: Int
        if message != nil && local.y < 0 { offset = 0 }
        else if message != nil && local.y > row.bounds.height { offset = row.content.text.value.length }
        else { offset = line.offset(at: local.x) }
        return Hit(row: row, line: line, local: local, position: .init(block: row.content.block.id, offset: offset))
    }

    override func cursorUpdate(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = hit(at: point) else { super.cursorUpdate(with: event); return }
        (hit.link == nil ? NSCursor.iBeam : NSCursor.pointingHand).set()
    }

    override func mouseMoved(with event: NSEvent) { cursorUpdate(with: event) }

    override func mouseDown(with event: NSEvent) {
        stopTracking()
        guard let hit = hit(at: convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        let message = hit.row.message
        if event.clickCount >= 2 {
            selectUnit(hit, paragraph: event.clickCount >= 3)
        } else if event.modifierFlags.contains(.shift), selection.message == message, let anchor = selection.anchor {
            selection.set(message, from: anchor, to: hit.position)
        } else {
            selection.set(message, from: hit.position, to: hit.position)
            link = hit.link
        }
    }

    private func selectUnit(_ hit: Hit, paragraph: Bool) {
        let text = hit.row.content.text.value
        guard text.length > 0 else { return }
        let index = hit.character ?? min(hit.position.offset, text.length - 1)
        let range = paragraph ? (text.string as NSString).paragraphRange(for: NSRange(location: index, length: 0))
                              : text.doubleClick(at: index)
        selection.set(hit.row.message, from: .init(block: hit.position.block, offset: range.location),
                      to: .init(block: hit.position.block, offset: NSMaxRange(range)))
    }

    override func mouseDragged(with event: NSEvent) {
        link = nil
        dragPoint = event.locationInWindow
        updateDrag()
    }

    override func mouseUp(with event: NSEvent) {
        defer { stopTracking() }
        if dragPoint != nil {
            dragPoint = event.locationInWindow
            updateDrag()
        } else if let (url, action) = link, hit(at: convert(event.locationInWindow, from: nil))?.link?.0 == url {
            action(url)
        }
    }

    private func updateDrag() {
        guard let dragPoint, let message = selection.message, let anchor = selection.anchor else { return }
        var point = convert(dragPoint, from: nil)
        let visible = visibleRect
        point.y = max(visible.minY, min(visible.maxY, point.y))
        if let hit = hit(at: point, dragging: message) {
            selection.set(message, from: anchor, to: hit.position)
        }

        // Mouse-drag events stop when the pointer rests beyond the viewport.
        // Keep scrolling there, and recompute against newly mounted rows.
        if scrollStep == 0 {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrollDrag() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
    }

    private var scrollStep: CGFloat {
        guard let dragPoint, let message = selection.message else { return 0 }
        let y = convert(dragPoint, from: nil).y
        let visible = visibleRect
        // A drag is scoped to the reply where it started. Stop at its
        // boundaries instead of scrolling past it into unrelated messages.
        func reachedEdge(_ block: NativeReplyBlock?, top: Bool) -> Bool {
            guard let block, let row = selection.rows.allObjects.first(where: {
                $0.message == message && $0.content.block.id == block.id && $0.window === window
            }) else { return false }
            let frame = convert(row.bounds, from: row)
            return top ? frame.minY >= visible.minY : frame.maxY <= visible.maxY
        }
        if y < visible.minY + 12 && visible.minY > bounds.minY {
            if reachedEdge(cache.reply(for: message)?.blocks.first, top: true) { return 0 }
            return -min(20, (visible.minY + 12 - y) / 3)
        }
        if y > visible.maxY - 12 && visible.maxY < bounds.maxY {
            if reachedEdge(cache.reply(for: message)?.blocks.last, top: false) { return 0 }
            return min(20, (y - visible.maxY + 12) / 3)
        }
        return 0
    }

    private func scrollDrag() {
        let step = scrollStep
        if step != 0 { scrollToVisible(visibleRect.offsetBy(dx: 0, dy: step)) }
        updateDrag()
    }

    private func stopTracking() {
        dragPoint = nil
        link = nil
        timer?.invalidate()
        timer = nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopTracking(); selection.clear() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resignFirstResponder() -> Bool {
        stopTracking()
        selection.clear()
        return super.resignFirstResponder()
    }

    override func selectAll(_ sender: Any?) {
        guard let message = selection.message, let blocks = cache.reply(for: message)?.blocks,
              let first = blocks.first, let last = blocks.last else { return }
        selection.set(message, from: .init(block: first.id, offset: 0), to: .init(block: last.id, offset: .max))
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }
    override func moveLeftAndModifySelection(_ sender: Any?) { extend(.character, forward: false) }
    override func moveRightAndModifySelection(_ sender: Any?) { extend(.character, forward: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { extend(.line, forward: false) }
    override func moveDownAndModifySelection(_ sender: Any?) { extend(.line, forward: true) }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { extend(.word, forward: false) }
    override func moveWordRightAndModifySelection(_ sender: Any?) { extend(.word, forward: true) }
    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) { extend(.paragraph, forward: false) }
    override func moveParagraphForwardAndModifySelection(_ sender: Any?) { extend(.paragraph, forward: true) }

    private enum Unit { case character, word, paragraph, line }

    private func extend(_ unit: Unit, forward: Bool) {
        guard let message = selection.message, let anchor = selection.anchor, let focus = selection.focus else { return }
        let rows = selection.rows.allObjects.filter { $0.message == message && $0.window === window }
            .sorted { $0.content.block.id < $1.content.block.id }
        guard let index = rows.firstIndex(where: { $0.content.block.id == focus.block }) else { return }
        let step = forward ? 1 : -1
        var row = rows[index]
        let text = row.content.text.value
        let offset = min(text.length, focus.offset)
        let string = text.string as NSString
        let next: Int
        if unit == .line {
            let lines = row.lines
            guard let current = lines.lastIndex(where: { $0.range.lowerBound <= offset }) else { return }
            let x = lines[current].glyphs.first { $0.range.contains(offset) }?.frame.minX ?? lines[current].frame.maxX
            if lines.indices.contains(current + step) {
                next = lines[current + step].offset(at: x)
            } else {
                guard rows.indices.contains(index + step) else { return }
                row = rows[index + step]
                guard let line = forward ? row.lines.first : row.lines.last else { return }
                next = line.offset(at: x)
            }
        } else if offset == (forward ? text.length : 0) {
            guard rows.indices.contains(index + step) else { return }
            row = rows[index + step]
            next = forward ? 0 : row.content.text.value.length
        } else if unit == .word {
            next = text.nextWord(from: offset, forward: forward)
        } else {
            let position = forward ? offset : offset - 1
            let range = unit == .paragraph ? string.paragraphRange(for: NSRange(location: position, length: 1))
                                           : string.rangeOfComposedCharacterSequence(at: position)
            next = forward ? NSMaxRange(range) : range.location
        }
        selection.set(message, from: anchor, to: .init(block: row.content.block.id, offset: next))
        if let line = row.lines.last(where: { $0.range.lowerBound <= next }) {
            scrollToVisible(convert(line.frame, from: row))
        }
    }

    var selectedText: NSAttributedString? {
        guard let message = selection.message, let range = selection.range else { return nil }
        return range.copiedText(message: message, cache: cache, parser: parser)
    }

    @objc func copy(_ sender: Any?) {
        copySelection(to: .general)
    }

    func copySelection(to pasteboard: NSPasteboard) {
        guard let selectedText, selectedText.length > 0 else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([selectedText])
    }

    @objc private func share(_ sender: Any?) {
        guard let selectedText else { return }
        NSSharingServicePicker(items: [selectedText]).show(relativeTo: visibleRect, of: self, preferredEdge: .maxY)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let hit = hit(at: convert(event.locationInWindow, from: nil)) else { return nil }
        window?.makeFirstResponder(self)
        let position = ReplyPosition(block: hit.position.block, offset: hit.character ?? hit.position.offset)
        if selection.message != hit.row.message || selection.range?.contains(position) != true {
            selectUnit(hit, paragraph: false)
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Share…", action: #selector(share(_:)), keyEquivalent: "")
        return menu
    }

    func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) || item.action == #selector(share(_:)) { return selection.range != nil }
        return selection.message != nil
    }
}
