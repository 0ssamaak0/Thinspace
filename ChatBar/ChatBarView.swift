//
//  ChatBarView.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI

// Keep a stable action identity for the lifetime of the panel.
private final class ChatBarExpansion {
    let perform: () -> Void

    init(_ perform: @escaping () -> Void) { self.perform = perform }
}

private extension EnvironmentValues {
    @Entry var expandNativeChatBar: ChatBarExpansion? = nil
}

/// An invisible drag region that initiates window dragging on mouseDown
struct WindowDragView: NSViewRepresentable {
    @Environment(\.expandNativeChatBar) private var expand

    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {
        nsView.onDoubleClick = expand?.perform
    }
}

class WindowDragNSView: NSView {
    var onDoubleClick: (() -> Void)? {
        didSet {
            guard (oldValue == nil) != (onDoubleClick == nil) else { return }
            toolTip = onDoubleClick == nil ? nil : "Drag to move. Double-click to open in the main window."
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupTrackingArea()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupTrackingArea()
    }

    private func setupTrackingArea() {
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.openHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            onDoubleClick()
            return
        }
        NSCursor.closedHand.set()
        window?.performDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.openHand.set()
    }
}

/// Only one of these sessions is mounted in a panel. Each owns its input
/// and response views for the full lifetime of the panel.
@MainActor
enum ChatBarSession {
    case web(WebViewModel)
    case native(NativeComposer)

    var browser: WebViewModel? {
        if case .web(let model) = self { return model }
        return nil
    }
    var composer: NativeComposer? {
        if case .native(let model) = self { return model }
        return nil
    }
    var provider: LLMProvider {
        switch self {
        case .web(let browser): browser.provider
        case .native(let composer): composer.provider
        }
    }
    var isPrivate: Bool { composer?.isTemporary ?? browser?.isInPrivateChat ?? false }
    // Websites have a complete panel even before the first turn. The floating
    // composer grows a header only once it has a conversation to display.
    var showsExpandButton: Bool { composer?.hasConversation ?? true }
}

struct ChatBarView: View {
    let session: ChatBarSession
    private var native: NativeComposer? { session.composer }
    private let expansion: ChatBarExpansion
    private var onExpandToMain: () -> Void { expansion.perform }
    let onComposerLayout: (CGFloat?) -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    init(session: ChatBarSession, onExpandToMain: @escaping () -> Void, onComposerLayout: @escaping (CGFloat?) -> Void) {
        self.session = session
        self.expansion = ChatBarExpansion(onExpandToMain)
        self.onComposerLayout = onComposerLayout
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                switch session {
                case .native(let composer):
                    NativeChatSurface(composer: composer, compact: true) { onComposerLayout($0) }
                        .accessibilityActions {
                            if !session.showsExpandButton {
                                Button("Open in Main Window", action: onExpandToMain)
                            }
                        }
                        .background {
                            // Leave the launcher gaps clear and the provider-tinted glass rim exposed.
                            if composer.hasConversation {
                                Color(nsColor: .windowBackgroundColor)
                                    .opacity(reduceTransparency || contrast == .increased ? 1 : 0.72)
                                    .allowsHitTesting(false)
                            }
                        }
                case .web(let browser):
                    BrowserSurface(model: browser, compact: true)
                }
            }
            .onChange(of: native?.hasConversation, initial: true) { onComposerLayout(nil) }
            .onChange(of: native?.isTemporary) { onComposerLayout(nil) }
            .onChange(of: session.browser?.isInConversation) { onComposerLayout(nil) }

            if let browser = session.browser {
                expandButton.padding(16)

                WindowDragView()
                    .frame(height: Constants.dragRegionHeight)
                    .padding(.leading, Constants.dragRegionLeading)
                    .padding(.trailing, Constants.dragRegionTrailing)
                    .padding(.top, browser.privateChatStatus == .inactive ? 16 : 32)
                    .help("Move Chat Bar")
            } else if session.showsExpandButton {
                // Keep the AppKit drag surface out of the button's hit area.
                HStack(spacing: 9) {
                    WindowDragView()
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                    expandButton
                }
                .frame(height: Constants.dragRegionHeight)
                .padding(.top, 7)
                .padding(.trailing, 9)
            }
        }
        // Share the action with the heading and the blank space beside the picker.
        .environment(\.expandNativeChatBar, native == nil ? nil : expansion)
    }

    private var expandButton: some View {
        Button(action: onExpandToMain) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: Constants.expandSize, height: Constants.expandSize)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("ChatBarExpandButton")
        .accessibilityLabel("Open in Main Window")
        .help("Open in Main Window")
    }

    private enum Constants {
        static let expandSize: CGFloat = 34
        static let dragRegionLeading: CGFloat = 80
        static let dragRegionTrailing: CGFloat = 160
        static let dragRegionHeight: CGFloat = 38
    }
}
