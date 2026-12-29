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

struct ChatBarView: View {
    let webViewModel: WebViewModel
    let onExpandToMain: () -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            BrowserSurface(model: webViewModel, compact: true)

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
            .padding(16)

            // Leave provider-owned controls at either side interactive.
            VStack {
                HStack {
                    Spacer()
                        .frame(width: Constants.dragRegionLeading)
                    WindowDragView()
                        .frame(maxWidth: .infinity, maxHeight: Constants.dragRegionHeight)
                    Spacer()
                        .frame(width: Constants.dragRegionTrailing)
                }
                .padding(.top, webViewModel.privateChatStatus == .inactive ? Constants.dragRegionTopPadding : 32)
                Spacer()
            }
        }
    }

    private enum Constants {
        static let dragRegionLeading: CGFloat = 80
        static let dragRegionTrailing: CGFloat = 160
        static let dragRegionHeight: CGFloat = 38
        static let dragRegionTopPadding: CGFloat = 16
    }
}
