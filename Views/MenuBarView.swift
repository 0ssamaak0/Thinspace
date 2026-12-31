//
//  MenuBarView.swift
//  Thinspace
//
//  Created by alexcding on 2025-12-13.
//

import SwiftUI
import AppKit

struct MenuBarView: View {
    let coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            Button {
                prepareWindowAction()
                coordinator.openMainWindow()
            } label: {
                Label("Open Thinspace", systemImage: "macwindow")
            }

            Button {
                coordinator.toggleChatBar()
            } label: {
                Label("Toggle Chat Bar", systemImage: "rectangle.bottomhalf.inset.filled")
            }
            .disabled(coordinator.mode == nil || coordinator.showingSetup || coordinator.isConfirmingProviderSwitch)

            Divider()

            Group {
                if coordinator.mode != nil {
                    Button {
                        prepareWindowAction()
                        coordinator.openNewChat()
                    } label: {
                        Label("New Chat", systemImage: "square.and.pencil")
                    }
                    .disabled(!coordinator.capabilities.contains(.newChat))

                    Button {
                        prepareWindowAction()
                        coordinator.togglePrivateChat()
                    } label: {
                        Label(coordinator.privateChatTitle, systemImage: "eye.slash")
                    }
                    .disabled(!coordinator.capabilities.contains(.privateChat))

                    Menu("Provider") {
                        ProviderMenuItems(coordinator: coordinator, includeShortcuts: false)
                    }
                } else {
                    ProviderMenuItems(coordinator: coordinator, includeShortcuts: false)
                }
            }
            .disabled(coordinator.showingSetup || coordinator.interfaceLocked)

            Divider()

            SettingsLink {
                Label("Settings…", systemImage: "gearshape")
            }
            .keyboardShortcut(",", modifiers: .command)

            Divider()

            Button {
                NSApp.terminate(nil)
            } label: {
                Label("Quit Thinspace", systemImage: "power")
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .onAppear(perform: prepareWindowAction)
    }

    private func prepareWindowAction() {
        coordinator.openWindowAction = { id in
            openWindow(id: id)
        }
    }
}

/// Keep the app commands and status menu in sync. Only the app commands
/// register shortcuts so a single key press always has one destination.
struct ProviderMenuItems: View {
    let coordinator: AppCoordinator
    let includeShortcuts: Bool

    var body: some View {
        Group {
            if coordinator.mode != nil {
                ForEach(LLMProvider.allCases) { provider in
                    Toggle(isOn: Binding(
                        get: { coordinator.activeProvider == provider },
                        set: { if $0 { coordinator.switchProvider(to: provider) } }
                    )) {
                        if coordinator.isNative {
                            Label {
                                Text(provider.nativeName)
                            } icon: {
                                Image(nsImage: provider.nativeIcon)
                                    .renderingMode(.original)
                            }
                        } else {
                            Text(provider.displayName)
                        }
                    }
                    .keyboardShortcut(includeShortcuts
                        ? KeyboardShortcut(KeyEquivalent(provider.switchShortcut), modifiers: .command)
                        : nil)
                }

                Divider()

                Button {
                    coordinator.selectMode(coordinator.isNative ? .web : .native)
                } label: {
                    Label(coordinator.isNative ? ChatMode.web.switchTitle : ChatMode.native.switchTitle,
                          systemImage: coordinator.isNative ? "globe" : "bubble.left.and.text.bubble.right")
                }
            }

            Button {
                coordinator.showSetup()
            } label: {
                Label("Setup and Connections…", systemImage: "gearshape")
            }
        }
        .disabled(coordinator.showingSetup || coordinator.interfaceLocked)
    }
}
