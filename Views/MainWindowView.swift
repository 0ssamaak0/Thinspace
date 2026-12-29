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

    private var title: String {
        switch coordinator.mode {
        case nil: "Thinspace"
        case .web: coordinator.webViewModel.windowTitle
        case .native: coordinator.native.isTemporary ? "Temporary Chat" : coordinator.native.chat.title
        }
    }

    var body: some View {
        @Bindable var coordinator = coordinator
        Group {
            switch coordinator.mode {
            case nil: ModeSetupView(coordinator: coordinator)
            case .web: BrowserSurface(model: coordinator.webViewModel)
            case .native: NativeChatSurface(composer: coordinator.native)
            }
        }
        .navigationTitle(title)
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .background(WindowAccessor { window in
            coordinator.attachMainToolbar(to: window)
        })
        .sheet(isPresented: $coordinator.showingSetup) {
            ModeSetupView(coordinator: coordinator)
                .frame(width: 615, height: 610)
        }
        .onAppear {
            coordinator.openWindowAction = { id in openWindow(id: id) }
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
