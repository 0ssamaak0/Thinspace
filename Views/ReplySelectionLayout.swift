import SwiftUI

struct ReplyLayoutKey: PreferenceKey {
    struct Value {
        var labels: Text.LayoutKey.Value = []
        var toolbars: [Anchor<CGRect>] = []
    }

    static var defaultValue: Value { Value() }

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.labels += next.labels
        value.toolbars += next.toolbars
    }
}

extension View {
    func replyLabel() -> some View {
        backgroundPreferenceValue(Text.LayoutKey.self) { labels in
            Color.clear.preference(key: ReplyLayoutKey.self, value: .init(labels: labels))
        }
    }
}

struct ReplySelectionRow: NSViewRepresentable {
    let message: UUID
    let selection: ReplySelection
    let content: ReplyContent
    let layout: ReplyLayoutKey.Value
    let geometry: GeometryProxy

    func makeNSView(context: Context) -> ReplyRowView {
        ReplyRowView(message: message, content: content)
    }

    func updateNSView(_ view: ReplyRowView, context: Context) {
        view.message = message
        view.openURL = context.environment.openURL
        view.toolbars = layout.toolbars.map { geometry[$0] }
        view.configure(content, labels: layout.labels.map { .init(layout: $0.layout, origin: geometry[$0.origin]) })
        selection.rows.add(view)
        selection.highlight(view)
    }
}

/// Use the actual SwiftUI labels. Resolve lines on interaction and inspect
/// individual glyphs only at selection endpoints.
final class ReplyRowView: NSView {
    struct Label: Equatable {
        let layout: Text.Layout
        let origin: CGPoint
    }

    var message: UUID
    var openURL: OpenURLAction?
    var toolbars: [CGRect] = []
    private(set) var content: ReplyContent
    private var labels: [Label] = []
    private var cachedLines: [ReplyLine]?
    var highlight: Range<Int>? {
        didSet { if oldValue != highlight { needsDisplay = true } }
    }

    init(message: UUID, content: ReplyContent) {
        self.message = message
        self.content = content
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(_ content: ReplyContent, labels: [Label]) {
        guard self.content !== content || self.labels != labels else { return }
        self.content = content
        self.labels = labels
        cachedLines = nil
        if highlight != nil { needsDisplay = true }
    }

    var lines: [ReplyLine] {
        if let cachedLines { return cachedLines }
        let text = content.text
        let string = text.value.string as NSString
        let lines = zip(labels, text.fragments).flatMap {
            ReplyLine.lines(in: $0, range: $1, string: string)
        }
        cachedLines = lines
        return lines
    }

    func closestLine(to point: CGPoint) -> ReplyLine? {
        // Prefer the same line even when well into the margin. Horizontal
        // distance breaks ties between cells in a table row.
        func distance(_ line: ReplyLine) -> (CGFloat, CGFloat) {
            let frame = line.frame
            return (max(0, frame.minY - point.y, point.y - frame.maxY),
                    max(0, frame.minX - point.x, point.x - frame.maxX))
        }
        return lines.min { distance($0) < distance($1) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let highlight else { return }
        NSColor.selectedContentBackgroundColor.withAlphaComponent(0.28).setFill()
        let path = NSBezierPath()
        for line in lines where dirtyRect.intersects(line.frame) && highlight.overlaps(line.range) {
            if highlight.lowerBound <= line.range.lowerBound && highlight.upperBound >= line.range.upperBound {
                path.appendRect(line.frame)
            } else {
                for glyph in line.glyphs where highlight.overlaps(glyph.range) {
                    path.appendRect(glyph.frame)
                }
            }
        }
        path.fill()
    }
}

final class ReplyLine {
    struct Glyph {
        let frame: CGRect
        let range: Range<Int>
        let rtl: Bool
    }

    let frame: CGRect
    private(set) var range: Range<Int>
    private let line: Text.Layout.Line
    private let origin: CGPoint
    private let zero: Text.Layout.CharacterIndex
    private let base: Int

    private init(_ line: Text.Layout.Line, origin: CGPoint, range: Range<Int>,
                 zero: Text.Layout.CharacterIndex, base: Int) {
        self.line = line
        self.origin = origin
        self.range = range
        self.zero = zero
        self.base = base
        self.frame = line.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
    }

    static func lines(in label: ReplyRowView.Label, range: Range<Int>, string: NSString) -> [ReplyLine] {
        // SwiftUI resets CharacterIndex after a hard newline, but continues
        // counting through soft wraps. NSString also handles CRLF as one break.
        func firstIndex(_ line: Text.Layout.Line) -> Text.Layout.CharacterIndex? {
            line.lazy.compactMap { $0.characterIndices.min() }.min()
        }
        guard !range.isEmpty, let zero = label.layout.lazy.compactMap(firstIndex).first else { return [] }
        var result: [ReplyLine] = []
        var base = range.lowerBound
        var end = base
        var next = base
        for line in label.layout {
            let first = firstIndex(line) ?? zero
            if first == zero {
                base = next
                guard base < range.upperBound else { break }
                string.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: base, length: 0))
                end = min(end, range.upperBound)
            }
            let start = base + zero.distance(to: first)
            guard start >= base, start <= end else { continue }
            if let last = result.last, start > last.range.lowerBound, start < last.range.upperBound {
                last.range = last.range.lowerBound..<start
            }
            result.append(ReplyLine(line, origin: label.origin, range: start..<end, zero: zero, base: base))
        }
        return result
    }

    // One glyph can span several UTF-16 units (emoji or ligatures), and
    // several glyphs can share an index. Bound them in logical string order.
    lazy var glyphs: [Glyph] = {
        var slices: [(Int, CGRect, Bool)] = []
        for run in line {
            for (slice, index) in zip(run, run.characterIndices) {
                let offset = base + zero.distance(to: index)
                guard range.contains(offset) else { continue }
                let rect = slice.typographicBounds.rect
                let frame = CGRect(x: rect.minX + origin.x, y: self.frame.minY,
                                   width: rect.width, height: self.frame.height)
                slices.append((offset, frame, run.layoutDirection == .rightToLeft))
            }
        }
        slices.sort { $0.0 < $1.0 }
        var result: [Glyph] = []
        for (start, rect, rtl) in slices.reversed() {
            if let last = result.last, last.range.lowerBound == start {
                result[result.count - 1] = Glyph(frame: rect.union(last.frame), range: last.range, rtl: rtl)
            } else {
                let end = result.last?.range.lowerBound ?? range.upperBound
                result.append(Glyph(frame: rect, range: start..<end, rtl: rtl))
            }
        }
        return result.reversed()
    }()

    func offset(at x: CGFloat) -> Int {
        func distance(_ glyph: Glyph) -> CGFloat { max(0, glyph.frame.minX - x, x - glyph.frame.maxX) }
        guard let hit = glyphs.min(by: { distance($0) < distance($1) }) else { return range.lowerBound }
        return (x < hit.frame.midX) != hit.rtl ? hit.range.lowerBound : hit.range.upperBound
    }
}
