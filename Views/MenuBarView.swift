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
            .disabled(coordinator.interfaceLocked || !coordinator.capabilities.contains(.newChat))

            Button {
                prepareWindowAction()
                coordinator.togglePrivateChat()
            } label: {
                Label(coordinator.privateChatTitle, systemImage: "eye.slash")
            }
            .disabled(coordinator.interfaceLocked || !coordinator.capabilities.contains(.privateChat))

            Menu("Provider") {
                ForEach(LLMProvider.allCases) { provider in
                    Button {
                        prepareWindowAction()
                        coordinator.switchProvider(to: provider)
                    } label: {
                        if coordinator.mode != nil && coordinator.activeProvider == provider {
                            Label(coordinator.isNative ? provider.cliName : provider.displayName, systemImage: "checkmark")
                        } else {
                            Text(coordinator.isNative ? provider.cliName : provider.displayName)
                        }
                    }
                }
                .disabled(coordinator.interfaceLocked || coordinator.mode == nil)
                Divider()
                if coordinator.mode != nil {
                    Button(coordinator.isNative ? "Switch to Web" : "Switch to Native") {
                        coordinator.selectMode(coordinator.isNative ? .web : .native)
                    }
                    .disabled(coordinator.interfaceLocked)
                }
                Button("Setup and Connections…") {
                    coordinator.showSetup()
                }
                .disabled(coordinator.interfaceLocked)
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
