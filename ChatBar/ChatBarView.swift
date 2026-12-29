//
//  ChatBarView.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI

/// An invisible drag region that initiates window dragging on mouseDown
struct WindowDragView: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

class WindowDragNSView: NSView {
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
}

struct ChatBarView: View {
    let session: ChatBarSession
    private var native: NativeComposer? { session.composer }
    let onExpandToMain: () -> Void
    let onComposerLayout: (CGFloat?) -> Void
    @State private var hovering = false

    private var standalone: Bool { native?.hasConversation == false }

    private var showWindowControls: Bool {
        (native?.presented ?? true) && (!standalone || hovering) && native?.isDropTargeted != true
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Group {
                switch session {
                case .native(let composer):
                    NativeChatSurface(composer: composer, compact: true) { onComposerLayout($0) }
                case .web(let browser):
                    BrowserSurface(model: browser, compact: true)
                }
            }
            .onChange(of: standalone, initial: true) { onComposerLayout(nil) }
            .onChange(of: native?.isTemporary) { onComposerLayout(nil) }
            .onChange(of: native?.pickerOpen) { onComposerLayout(nil) }
            .onChange(of: session.browser?.isInConversation) { onComposerLayout(nil) }

            // Expand button
            Button(action: onExpandToMain) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open in Main Window")
            .help("Open in Main Window")
            .padding(standalone ? 6 : 16)
            .allowsHitTesting(showWindowControls)
            .opacity(showWindowControls ? 1 : 0)
            .animation(.easeOut(duration: 0.13), value: showWindowControls)

            // Leave provider-owned controls at either side interactive.
            VStack {
                HStack {
                    Spacer().frame(width: standalone ? 0 : Constants.dragRegionLeading)
                    WindowDragView()
                        .frame(maxWidth: standalone ? 38 : .infinity,
                               maxHeight: Constants.dragRegionHeight)
                        .overlay {
                            if standalone {
                                Image(systemName: "circle.grid.2x2.fill")
                                    .font(.system(size: 12))
                                    .frame(width: 32, height: 32)
                                    .glassEffect(in: .circle)
                                    .allowsHitTesting(false)
                            }
                        }
                        .help("Move Chat Bar")
                    Spacer()
                        .frame(width: standalone ? nil : Constants.dragRegionTrailing)
                }
                .padding(.top, standalone ? 4 :
                         (native != nil || session.browser?.privateChatStatus == .inactive ? Constants.dragRegionTopPadding : 32))
                Spacer()
            }
            .allowsHitTesting(showWindowControls)
            .opacity(showWindowControls ? 1 : 0)
            .animation(.easeOut(duration: 0.13), value: showWindowControls)
        }
        .onHover { hovering = $0 }
    }

    private enum Constants {
        static let dragRegionLeading: CGFloat = 80
        static let dragRegionTrailing: CGFloat = 160
        static let dragRegionHeight: CGFloat = 38
        static let dragRegionTopPadding: CGFloat = 16
    }
}
