import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension View {
    /// The host is the drag destination behind the transcript, the controls
    /// and the transparent gaps between them. It never overlays the editor.
    @MainActor func splitDropTarget(composer: NativeComposer, enabled: Bool) -> some View {
        SplitDropSurface(content: self, composer: composer, enabled: enabled)
    }
}

private struct SplitDropSurface<Content: View>: NSViewRepresentable {
    let content: Content
    let composer: NativeComposer
    let enabled: Bool

    func makeNSView(context: Context) -> Host {
        let host = Host(rootView: content)
        host.sizingOptions = []
        host.registerForDraggedTypes(SplitDropPart.attachmentTypes + [.string])
        return host
    }

    func updateNSView(_ host: Host, context: Context) {
        host.composer = composer
        host.enabled = enabled
        host.rootView = content
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class Host: NSHostingView<Content> {
        weak var composer: NativeComposer?
        var enabled = false
        private let drop = SplitDropTarget()

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            drop.begin(sender, composer: composer, enabled: enabled)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            drop.update(sender, composer: composer, enabled: enabled)
        }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            !drop.operation(sender, composer: composer, enabled: enabled).isEmpty
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            drop.perform(sender, composer: composer, enabled: enabled)
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { drop.end(composer) }
        override func draggingEnded(_ sender: NSDraggingInfo) { drop.end(composer) }
    }
}

/// A drag stays bound to the draft that accepted it. The editor and its
/// surrounding AppKit view both use this state machine and pasteboard decoder.
@MainActor
final class SplitDropTarget {
    private var revision: Int?
    var active: Bool { revision != nil }

    func begin(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        guard enabled, let composer,
              sender.draggingPasteboard.availableType(from: SplitDropPart.attachmentTypes + [.string]) != nil else {
            return []
        }
        revision = composer.draftRevision
        return update(sender, composer: composer, enabled: enabled)
    }

    func operation(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        guard enabled, let composer, revision == composer.draftRevision else { return [] }
        let allowed = sender.draggingSourceOperationMask
        if allowed.contains(.copy) { return .copy }
        return allowed.contains(.link) ? .link : []
    }

    func update(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool) -> NSDragOperation {
        let op = operation(sender, composer: composer, enabled: enabled)
        if composer?.isDropTargeted != !op.isEmpty { composer?.isDropTargeted = !op.isEmpty }
        return op
    }

    func perform(_ sender: NSDraggingInfo, composer: NativeComposer?, enabled: Bool,
                 editor: SplitDraftEditor.Editor? = nil) -> Bool {
        defer { end(composer) }
        guard !operation(sender, composer: composer, enabled: enabled).isEmpty, let composer else { return false }
        let board = sender.draggingPasteboard
        let parts = SplitDropPart.read(board)
        let accepted = SplitDropPart.apply(parts, to: composer, editor: editor)
        if parts.count < (board.pasteboardItems?.count ?? 1), composer.error == nil {
            composer.error = "Some items couldn’t be read. Use + to select local files."
        }
        return accepted
    }

    func end(_ composer: NativeComposer?) {
        guard active else { return }
        revision = nil
        composer?.isDropTargeted = false
    }
}

/// One representation per dragged item. In particular, Finder supplies a file
/// reference, a display name and sometimes an image preview for the same file.
enum SplitDropPart: Sendable {
    case file(URL)
    case text(String)
    case image(Data)

    static let attachmentTypes: [NSPasteboard.PasteboardType] = [
        .fileURL, .URL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier), NSPasteboard.PasteboardType(UTType.webP.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier)
    ]

    static func decode(_ bytes: Data, type: UTType) -> Self? {
        if type.conforms(to: .url) {
            guard let url = URL(dataRepresentation: bytes, relativeTo: nil) else { return nil }
            if url.isFileURL { return .file((url as NSURL).filePathURL ?? url) }
            guard ["https", "http"].contains(url.scheme?.lowercased()) else { return nil }
            return .text(url.absoluteString)
        }
        if type.conforms(to: .image) {
            if [.png, .jpeg, .gif, .webP].contains(type) { return .image(bytes) }
            guard let bitmap = NSBitmapImageRep(data: bytes),
                  let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
            return .image(png)
        }
        if type.conforms(to: .plainText),
           let text = String(data: bytes, encoding: .utf8) {
            return .text(text)
        }
        return nil
    }

    static func read(_ board: NSPasteboard) -> [Self] {
        (board.pasteboardItems ?? []).compactMap { item in
            for kind in attachmentTypes + [.string] where item.types.contains(kind) {
                guard let type = UTType(kind.rawValue), let data = item.data(forType: kind) else { continue }
                if let part = decode(data, type: type) { return part }
            }
            return nil
        }
    }

    @MainActor @discardableResult
    static func apply(_ parts: [Self], to composer: NativeComposer, editor: SplitDraftEditor.Editor? = nil) -> Bool {
        guard !parts.isEmpty else { return false }
        var files: [URL] = []
        var strings: [String] = []
        for part in parts {
            switch part {
            case .file(let url): files.append(url)
            case .text(let value): strings.append(value)
            case .image(let data): composer.pasteImage(data)
            }
        }
        if !files.isEmpty { composer.addFiles(files) }
        let text = strings.joined(separator: "\n")
        if !text.isEmpty {
            let current = editor ?? (NSApp?.keyWindow?.firstResponder as? SplitDraftEditor.Editor)
            if let current, current.composer === composer, current.isEditable, current.string == composer.text {
                current.breakUndoCoalescing()
                current.insertText(text, replacementRange: current.selectedRange())
                current.breakUndoCoalescing()
            } else if let range = Range(composer.selection, in: composer.text) {
                let caret = composer.selection.location + text.utf16.count
                composer.text.replaceSubrange(range, with: text)
                composer.selection = NSRange(location: caret, length: 0)
            }
        }
        composer.requestFocus()
        return true
    }
}
