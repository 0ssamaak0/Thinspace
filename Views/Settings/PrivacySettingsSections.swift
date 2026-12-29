//
//  PrivacySettingsSections.swift
//  Thinspace
//

import SwiftUI
import AppKit

struct PrivacySettingsSections: View {
    let coordinator: AppCoordinator

    @State private var showingResetAlert = false
    @State private var isClearing = false

    var body: some View {
        Section {
            LabeledContent("Reset Website Data") {
                if isClearing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button("Reset…", role: .destructive) {
                        showingResetAlert = true
                    }
                }
            }
            .alert("Reset Website Data?", isPresented: $showingResetAlert) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive, action: clearWebsiteData)
            } message: {
                Text("This clears website data for Claude, Gemini, and ChatGPT. You will need to sign in to each provider again.")
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Resetting websites leaves CLI sign-ins and native chat history unchanged.")
        }
        Section {
            LabeledContent("Native workspace") {
                Button("Open ~/Thinspace") {
                    let workspace = coordinator.native.catalog.workspace
                    if (try? workspace.prepare()) != nil { NSWorkspace.shared.open(workspace.root) }
                }
            }
        } header: {
            Text("Native Chats")
        } footer: {
            Text("Remove a saved chat from its sidebar menu. Temporary Chat skips Thinspace history. The CLI or provider may retain messages. Files you save separately will remain.")
        }
    }

    private func clearWebsiteData() {
        isClearing = true
        // clearAllWebsiteData completes via group.notify(queue: .main).
        coordinator.webViewModel.clearAllWebsiteData {
            isClearing = false
        }
    }
}
