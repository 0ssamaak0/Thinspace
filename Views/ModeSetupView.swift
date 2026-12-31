import AppKit
import SwiftUI

struct ModeSetupView: View {
    let coordinator: AppCoordinator
    @State private var choice: ChatMode?
    @State private var selected: LLMProvider?
    @Environment(\.dismiss) private var dismiss
    private var catalog: AgentCatalog { coordinator.native.catalog }
    private var activeChoice: ChatMode? { choice ?? coordinator.mode }
    private var checking: Bool {
        LLMProvider.allCases.contains { catalog[$0].availability == .checking }
    }

    private var agent: LLMProvider? {
        // Keep an explicit choice stable while Check Again updates individual rows.
        if let selected { return catalog[selected].availability == .ready ? selected : nil }
        let saved = coordinator.native.provider
        if catalog[saved].availability == .ready { return saved }
        return LLMProvider.allCases.first { catalog[$0].availability == .ready }
    }

    private var canContinue: Bool {
        !coordinator.interfaceLocked && (activeChoice == .web || (activeChoice == .native && agent != nil))
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 528
            let inset: CGFloat = wide ? 28 : 18
            let content = options(wide: wide).padding(.horizontal, inset)
            VStack(spacing: 14) {
                ViewThatFits(in: .vertical) {
                    content.fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        content
                    }
                }
                actions.padding(.horizontal, inset)
            }
            .padding(.vertical, 18)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            if coordinator.mode == .native { selected = coordinator.native.provider }
            catalog.refreshAll()
        }
    }

    private func options(wide: Bool) -> some View {
        let cards = wide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            : AnyLayout(VStackLayout(spacing: 8))
        return VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 52, height: 52)
                    .accessibilityHidden(true)
                Text("Choose how to chat").font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Switch views anytime in the Provider menu.")
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)

            cards {
                modeCard(.native)
                modeCard(.web)
            }
            connections
        }
    }

    private var actions: some View {
        HStack {
            if coordinator.mode != nil {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Spacer()
            Button(continueTitle) {
                guard canContinue, let mode = activeChoice else { return }
                if coordinator.mode != nil { dismiss() }
                coordinator.selectMode(mode, nativeProvider: mode == .native ? agent : nil)
            }
            .keyboardShortcut(.defaultAction)
            .buttonStyle(.borderedProminent)
            .disabled(!canContinue)
        }
        .controlSize(.large)
    }

    private var continueTitle: String {
        switch activeChoice {
        case .web: "Continue with " + ChatMode.web.title
        case .native: agent.map { "Continue with " + $0.nativeName } ?? "Continue with " + ChatMode.native.title
        case nil: "Continue"
        }
    }

    private func modeCard(_ mode: ChatMode) -> some View {
        let chosen = activeChoice == mode
        return Button {
            choice = mode
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Image(systemName: mode == .web ? "globe" : "bubble.left.and.text.bubble.right")
                        .font(.system(size: 20)).foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text(mode.title).font(.system(size: 17, weight: .semibold))
                    Spacer()
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(chosen ? Color.accentColor : Color.secondary.opacity(0.45))
                        .font(.title2)
                        .accessibilityHidden(true)
                }
                Text(mode == .web ? "Use the Claude, Gemini, or ChatGPT website." :
                    "Use a command-line tool to chat and preview files.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading).lineSpacing(2)
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 102, alignment: .topLeading)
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

    private var connections: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(ChatMode.native.title) providers").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Check Again", systemImage: "arrow.clockwise") {
                    catalog.refreshAll()
                }
                .buttonStyle(.borderless)
                .disabled(checking)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(LLMProvider.allCases) { provider in
                    if provider != LLMProvider.allCases.first { Divider().padding(.leading, 70) }
                    NativeConnectionRow(provider: provider, info: catalog[provider],
                                        chosen: activeChoice == .native && agent == provider) {
                        selected = provider
                        choice = .native
                    }
                }
            }
            .background(.background.opacity(0.65), in: .rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).stroke(.quaternary) }

            Group {
                if activeChoice == .native, agent == nil {
                    if checking {
                        Text("Checking connections… You can select any ready provider.")
                    } else if LLMProvider.allCases.contains(where: { catalog[$0].availability == .ready }) {
                        Text("Select a ready provider to continue. To retry your previous provider, click Check Again.")
                    } else {
                        Text("Set up a provider and click Check Again, or choose \(ChatMode.web.title).")
                    }
                } else {
                    Text("\(ChatMode.native.title) uses your command-line accounts in ~/Thinspace. Provider usage limits apply.")
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            .lineLimit(2...)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
        }
    }
}

private struct NativeConnectionRow: View {
    let provider: LLMProvider
    let info: AgentInfo
    let chosen: Bool
    let select: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if info.availability == .ready {
                Button(action: select) { details }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                    .accessibilityHint("Selects this provider for \(ChatMode.native.title).")
            } else {
                details
            }
            if info.availability == .signedOut {
                LoginHelp(provider: provider)
            } else if info.availability == .missing {
                Link("Install", destination: provider.setupURL)
                    .font(.callout)
                    .accessibilityLabel("Install \(provider.cliName)")
            } else if case .failed = info.availability {
                Link("Setup Guide", destination: provider.setupURL)
                    .font(.callout).fixedSize()
                    .accessibilityLabel("Setup guide for \(provider.cliName)")
            }
        }
        .padding(.horizontal, 14)
    }

    private var details: some View {
        HStack(spacing: 10) {
            Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(chosen ? Color.accentColor : Color.secondary.opacity(0.45))
                .frame(width: 16)
                .opacity(info.availability == .ready ? 1 : 0)
                .accessibilityHidden(true)
            ProviderMark(provider: provider, size: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.nativeName).fontWeight(.medium)
                Text(info.version.isEmpty ? provider.cliName : "\(provider.cliName) \(info.version)")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                switch info.availability {
                case .checking: ProgressView().controlSize(.mini).accessibilityHidden(true)
                case .ready: Image(systemName: "checkmark").foregroundStyle(.green).accessibilityHidden(true)
                case .failed: Image(systemName: "exclamationmark.triangle").accessibilityHidden(true)
                default: EmptyView()
                }
                Text(info.availability.label)
            }
            .font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
        }
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .help(info.executable?.path ?? provider.executableName)
    }
}

private struct LoginHelp: View {
    let provider: LLMProvider
    @State private var open = false
    var body: some View {
        Button("Sign In…") { open.toggle() }
            .font(.callout).buttonStyle(.borderless)
            .help("Show Terminal sign-in instructions")
            .accessibilityLabel("How to sign in to \(provider.cliName)")
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sign in to \(provider.cliName)").font(.headline)
                    Text("Run this command in Terminal. After signing in, return to Thinspace and click Check Again.")
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Text(provider.loginCommand).monospaced().textSelection(.enabled)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            if NSPasteboard.general.setString(provider.loginCommand, forType: .string) {
                                open = false
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityLabel("Copy sign-in command")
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
