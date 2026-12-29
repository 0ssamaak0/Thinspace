//
//  MainWindowView.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI
import AppKit

struct MainWindowView: View {
    let coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        BrowserSurface(model: coordinator.webViewModel)
            .navigationTitle(coordinator.webViewModel.windowTitle)
            // The provider page starts below the toolbar. Only the backing
            // extends under the glass.
            .background {
                Color(nsColor: .windowBackgroundColor)
                    .ignoresSafeArea()
            }
            .background(WindowAccessor { window in
                coordinator.attachMainToolbar(to: window)
            })
            .onAppear {
                coordinator.openWindowAction = { id in
                    openWindow(id: id)
                }
            }
    }
}

/// A zero-size NSViewRepresentable that delivers its hosting NSWindow to a
/// callback as soon as the view is attached to one. Used to wire up the
/// custom NSToolbar without polling NSApp.windows.
private struct WindowAccessor: NSViewRepresentable {
    let onAttach: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowAwareView()
        view.onAttach = onAttach
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowAwareView: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window, !(window is NSPanel) {
                onAttach?(window)
            }
        }
    }
}
