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
        case nil: AppCoordinator.Constants.mainWindowTitle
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
        .background(Color(nsColor: .windowBackgroundColor).ignoresSafeArea())
        .background(WindowAccessor(title: title, coordinator: coordinator))
        .sheet(isPresented: $coordinator.showingWelcome, onDismiss: restoreEditorFocus) {
            WelcomeView { coordinator.showingWelcome = false }
                .onAppear { coordinator.welcomeDidAppear() }
        }
        .sheet(isPresented: $coordinator.showingSetup, onDismiss: restoreEditorFocus) {
            ModeSetupView(coordinator: coordinator)
                .frame(width: 615, height: 610)
        }
        .onAppear {
            coordinator.openWindowAction = { id in openWindow(id: id) }
        }
    }

    private func restoreEditorFocus() {
        guard coordinator.isNative, !coordinator.native.presented,
              !coordinator.native.showingHistory || coordinator.native.isTemporary else { return }
        coordinator.native.requestFocus()
    }
}

/// Keep the Window menu title current without asking SwiftUI to add a visible
/// navigation title alongside the AppKit toolbar.
private struct WindowAccessor: NSViewRepresentable {
    let title: String
    let coordinator: AppCoordinator

    func makeNSView(context: Context) -> WindowAwareView {
        let view = WindowAwareView()
        view.configuration = self
        return view
    }

    func updateNSView(_ nsView: WindowAwareView, context: Context) {
        nsView.configuration = self
        nsView.configureWindow()
    }

    final class WindowAwareView: NSView {
        var configuration: WindowAccessor?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            configureWindow()
            guard let window, !(window is NSPanel), configuration?.coordinator.needsWelcome == true else { return }
            center.addObserver(self, selector: #selector(windowBecameKey),
                               name: NSWindow.didBecomeKeyNotification, object: window)
            if window.isKeyWindow { windowBecameKey() }
        }

        @objc private func windowBecameKey() {
            guard let window, let coordinator = configuration?.coordinator else { return }
            guard coordinator.needsWelcome else {
                NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: window)
                return
            }
            Task { @MainActor [weak window, weak coordinator] in
                guard let coordinator else { return }
                // A login launch briefly orders the window in before hiding it.
                if coordinator.mode != nil && UserDefaults.standard.bool(forKey: UserDefaultsKeys.hideWindowAtLaunch.rawValue) {
                    try? await Task.sleep(for: .seconds(ThinspaceApp.Constants.hideWindowDelay + 0.08))
                }
                guard let window, window.isKeyWindow, window.isVisible,
                      !window.isMiniaturized, window.attachedSheet == nil else { return }
                coordinator.presentWelcomeIfNeeded()
            }
        }

        func configureWindow() {
            guard let configuration, let window, !(window is NSPanel) else { return }
            configuration.coordinator.attachMainToolbar(to: window)
            if window.title != configuration.title { window.title = configuration.title }
        }
    }
}
