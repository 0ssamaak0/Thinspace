//
//  AboutSettingsSection.swift
//  Thinspace
//

import SwiftUI

struct AboutSettingsSection: View {
    let coordinator: AppCoordinator
    @State private var showingNotices = false

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var body: some View {
        Section {
            VStack(spacing: 8) {
                Image("WelcomeIcon")
                    .resizable()
                    .frame(width: 84, height: 84)
                    .shadow(color: .black.opacity(0.13), radius: 8, y: 4)
                    .accessibilityHidden(true)
                Text("Thinspace")
                    .font(.title.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 4)
                Text("Version \(version) (\(build))")
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("What’s New…") { coordinator.showWhatsNew() }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(!coordinator.canShowWhatsNew)
                    .padding(.top, 6)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
        }

        Section("Project") {
            Link(destination: URL(string: "https://github.com/0ssamaak0/Thinspace/releases")!) {
                Label("Releases", systemImage: "arrow.up.right.square")
            }
            Link(destination: URL(string: "https://github.com/0ssamaak0/Thinspace")!) {
                Label("Source Code", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            if let url = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") {
                Button("Third-Party Notices…", systemImage: "doc.text") { showingNotices = true }
                    .buttonStyle(.link)
                    .sheet(isPresented: $showingNotices) {
                        NoticesView(url: url)
                    }
            }
        }
    }
}

private struct NoticesView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var notices = ""

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Third-Party Notices").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            ScrollView {
                Text(verbatim: notices)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(14)
            }
            .background(.background, in: .rect(cornerRadius: 12))
        }
        .padding(20)
        .frame(width: 550, height: 418)
        .task {
            notices = (try? String(contentsOf: url, encoding: .utf8)) ?? "Couldn’t open the bundled notices."
        }
        .onExitCommand { dismiss() }
    }
}
