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

            Divider()

            Button {
                prepareWindowAction()
                coordinator.openNewChat()
            } label: {
                Label("New Chat", systemImage: "square.and.pencil")
            }
            .disabled(!coordinator.capabilities.contains(.newChat))

            Button {
                prepareWindowAction()
                coordinator.openPrivateChat()
            } label: {
                Label("Private Chat", systemImage: "eye.slash")
            }
            .disabled(!coordinator.capabilities.contains(.privateChat))

            Menu("Provider") {
                ForEach(LLMProvider.allCases) { provider in
                    Button {
                        prepareWindowAction()
                        coordinator.switchProvider(to: provider)
                    } label: {
                        if coordinator.activeProvider == provider {
                            Label(provider.displayName, systemImage: "checkmark")
                        } else {
                            Text(provider.displayName)
                        }
                    }
                }
            }

            Divider()

            SettingsLink {
                Label("Settings...", systemImage: "gearshape")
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
