import AppKit
import SwiftUI

struct ModeSetupView: View {
    let coordinator: AppCoordinator
    @State private var choice: ChatMode?
    @State private var selected: LLMProvider?
    @Environment(\.dismiss) private var dismiss
    private var catalog: AgentCatalog { coordinator.native.catalog }
    private var activeChoice: ChatMode? { choice ?? coordinator.mode }
    private var recommended: LLMProvider? {
        let saved = coordinator.native.provider
        if catalog[saved].availability == .ready { return saved }
        return LLMProvider.allCases.first { catalog[$0].availability == .ready }
    }
    private var agent: LLMProvider? { selected ?? recommended }
    private var canContinue: Bool {
        if activeChoice == .web { return true }
        return activeChoice == .native && agent.map { catalog[$0].availability == .ready } == true
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 18) {
                    VStack(spacing: 6) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable().frame(width: 64, height: 64)
                        Text("Choose how to chat").font(.system(size: 27, weight: .semibold))
                        Text("You can change this anytime from the Provider menu.")
                            .foregroundStyle(.secondary)
                    }
                    if geo.size.width >= 528 {
                        HStack(alignment: .top, spacing: 14) { modeCard(.web); modeCard(.native) }
                    } else {
                        VStack(spacing: 8) { modeCard(.web); modeCard(.native) }
                    }
                    VStack(spacing: 8) {
                        HStack {
                            Text("Native connections").fontWeight(.semibold)
                            Spacer()
                            Button("Check Again", systemImage: "arrow.clockwise") {
                                catalog.refreshAll()
                            }
                            .buttonStyle(.borderless)
                            .disabled(LLMProvider.allCases.contains(where: { catalog[$0].availability == .checking }))
                        }.padding(.horizontal, 4)
                        VStack(spacing: 0) {
                            ForEach(LLMProvider.allCases) { provider in
                                if provider != LLMProvider.allCases.first { Divider().padding(.leading, 39) }
                                agentRow(provider)
                            }
                        }
                        .background(.background.opacity(0.65), in: .rect(cornerRadius: 16))
                        .overlay { RoundedRectangle(cornerRadius: 16).stroke(.quaternary) }
                        Text("Native uses your CLI accounts and works in ~/Thinspace. Provider usage limits apply.")
                            .font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        if coordinator.mode != nil {
                            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                        }
                        Spacer()
                        Button(continueTitle) {
                            guard let mode = activeChoice else { return }
                            if coordinator.mode != nil { dismiss() }
                            coordinator.selectMode(mode, nativeProvider: agent)
                        }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .disabled(!canContinue)
                    }.controlSize(.large)
                }
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if coordinator.mode == .native { selected = coordinator.native.provider }
            catalog.refreshAll()
        }
    }

    private var continueTitle: String {
        switch activeChoice {
        case .web: "Continue with Web"
        case .native: agent.map { "Continue with " + $0.cliName } ?? "Continue with Native"
        case nil: "Continue"
        }
    }

    private func modeCard(_ mode: ChatMode) -> some View {
        let chosen = activeChoice == mode
        return Button {
            choice = mode
            if mode == .native, let selected, catalog[selected].availability != .ready { self.selected = nil }
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Image(systemName: mode == .web ? "globe" : "bubble.left.and.text.bubble.right")
                        .font(.system(size: 20)).foregroundStyle(.tint)
                    Text(mode.title).font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary.opacity(0.45))
                        .font(.title2)
                }
                Text(mode == .web ? "Use the full Claude, Gemini and ChatGPT websites." :
                    "Chat with an installed CLI in a native window with file previews.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).lineSpacing(2)
            }
            .padding(16).frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
            .background(chosen ? Color.accentColor.opacity(0.095) : Color(nsColor: .controlBackgroundColor).opacity(0.5),
                        in: .rect(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18).stroke(chosen ? Color.accentColor : .secondary.opacity(0.18),
                                                          lineWidth: chosen ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 18))
        }.buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func agentRow(_ provider: LLMProvider) -> some View {
        let info = catalog[provider]
        let chosen = agent == provider && activeChoice == .native
        return HStack(spacing: 10) {
            Button {
                choice = .native
                selected = provider
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : .secondary.opacity(0.45))
                    Text(provider.cliName).fontWeight(.medium)
                    if !info.version.isEmpty { Text(info.version).font(.caption).foregroundStyle(.secondary) }
                    Spacer(minLength: 4)
                    switch info.availability {
                    case .checking: ProgressView().controlSize(.mini)
                    case .ready: Image(systemName: "checkmark").foregroundStyle(.green).fontWeight(.semibold)
                    default: EmptyView()
                    }
                    Text(info.availability.label).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(info.availability != .ready)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            .help(info.executable?.path ?? provider.executableName)
            if info.availability == .signedOut {
                LoginHelp(provider: provider)
            } else if info.availability == .missing {
                Link("Install", destination: provider.setupURL).font(.callout)
            }
        }
        .padding(.horizontal, 14).frame(minHeight: 44)
    }
}

private struct LoginHelp: View {
    let provider: LLMProvider
    @State private var open = false
    var body: some View {
        Button("How to sign in", systemImage: "questionmark.circle") { open.toggle() }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sign in to \(provider.cliName)").font(.headline)
                    Text("Run this in Terminal, finish signing in and choose Check Again.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(provider.loginCommand).monospaced().textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(provider.loginCommand, forType: .string)
                        }
                    }
                }.padding().frame(width: 295)
            }
    }
}

private extension LLMProvider {
    var setupURL: URL {
        switch self {
        case .claude: URL(string: "https://code.claude.com/docs/en/setup")!
        case .chatgpt: URL(string: "https://developers.openai.com/codex/cli/")!
        case .gemini: URL(string: "https://antigravity.google/docs/cli/")!
        }
    }
}
