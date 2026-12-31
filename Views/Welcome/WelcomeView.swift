import KeyboardShortcuts
import SwiftUI

struct WelcomeView: View {
    let continueAction: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    // Keep the landscape's horizon in view and leave room for the feature
    // descriptions when macOS has less space available for the sheet.
    struct Layout {
        let size: CGSize
        let landscapeWidth: CGFloat

        init(visibleSize: CGSize) {
            let width = min(768, max(400, visibleSize.width - 40))
            let height = min(576, max(320, visibleSize.height - 94))
            size = CGSize(width: width, height: height)
            landscapeWidth = min(floor(height * 9 / 16), max(0, width - 380))
        }

        @MainActor static var current: Layout {
            let screen = AppCoordinator.mainWindow()?.screen ?? NSScreen.main
            return Layout(visibleSize: screen?.visibleFrame.size ?? CGSize(width: 1000, height: 800))
        }

        var isShort: Bool { size.height < 500 }
        var showsLandscape: Bool { landscapeWidth >= 176 }
    }

    private var accent: Color {
        scheme == .dark ? Color(red: 0.44, green: 0.78, blue: 1.0)
                        : Color(red: 0.08, green: 0.32, blue: 0.78)
    }

    private var paper: Color {
        scheme == .dark ? Color(red: 0.085, green: 0.103, blue: 0.145)
                        : Color(red: 0.982, green: 0.989, blue: 1.0)
    }

    var body: some View {
        let layout = Layout.current
        HStack(spacing: 0) {
            if layout.showsLandscape {
                WelcomeArtwork(width: layout.landscapeWidth, height: layout.size.height)
            }
            ScrollView {
                features
                    .padding(.horizontal, 32)
                    .padding(.bottom, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    if !layout.showsLandscape {
                        WelcomeMark().frame(width: 44, height: 44)
                    }
                    Text("What’s new in \(Text("2.0").foregroundStyle(accent))")
                        .font(.system(size: 27, weight: .bold))
                        .tracking(-0.65)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 32)
                .padding(.top, layout.isShort ? 18 : 30)
                .padding(.bottom, layout.isShort ? 14 : 23)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(paper)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button(action: continueAction) {
                    Text("Continue")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(.capsule)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(Color(red: 0.08, green: 0.32, blue: 0.81))
                .keyboardShortcut(.defaultAction)
                .padding(.horizontal, 32)
                .padding(.top, 14)
                .padding(.bottom, layout.isShort ? 16 : 26)
                .background(paper)
            }
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .frame(maxWidth: .infinity)
            .background(paper)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .onExitCommand(perform: continueAction)
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 20) {
            feature(Image(systemName: "bubble.left.and.bubble.right"), "Two ways to chat",
                    "\(ChatMode.native.title) uses Codex, Claude Code or Antigravity. \(ChatMode.web.title) opens the original sites.")
            let shortcut = KeyboardShortcuts.getShortcut(for: .bringToFront)
            let instruction = shortcut == nil ? "Set a shortcut in Settings." : "Open from any app."
            feature(Image(systemName: "slider.horizontal.3"), "Liquid Glass Chat Bar",
                    "\(instruction) Drop in files, pick a model and adjust thinking effort with a slider.",
                    shortcut: shortcut)
            feature(Image(systemName: "text.page"), "Interactive answers",
                    "Read formatted code, math and Markdown. Try HTML demos, preview images and save files.")
            feature(Image(systemName: "clock.arrow.circlepath"), "One searchable history",
                    "Find, copy or edit prompts across providers. Temporary Chat skips Thinspace history.")
            if ChatMode.native.usesLiveActivities {
                feature(Image("ReplyArc"), "Silent Live Activities",
                        "Click a Live Activity to return to the chat. The main window shows usage and reset times.")
            } else {
                feature(Image(systemName: "gauge.with.dots.needle.67percent"), "Usage at a glance",
                        "See remaining usage and reset times in the main window when your provider reports them.")
            }
        }
    }

    private func feature(_ symbol: Image, _ title: String, _ detail: String,
                         shortcut: KeyboardShortcuts.Shortcut? = nil) -> some View {
        HStack(alignment: .top, spacing: 14) {
            symbol
                .font(.system(size: 23, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(accent.gradient)
                .frame(width: 30, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 16, weight: .semibold))
                    if let shortcut {
                        Text(shortcut.description)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.10), in: .rect(cornerRadius: 5))
                            .accessibilityLabel("Shortcut \(shortcut.description)")
                    }
                }
                Text(detail)
                    .font(.system(size: 14))
                    .foregroundStyle(.primary.opacity(contrast == .increased ? 1 : 0.78))
                    .lineSpacing(1.5)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct WelcomeArtwork: View {
    let width: CGFloat
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let scale = min(width / 324, height / 576)
        VStack(spacing: 0) {
            WelcomeMark()
                .frame(width: 154 * scale, height: 154 * scale)
                .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.13),
                        radius: 11 * scale, y: 7 * scale)
                .padding(.bottom, 18 * scale)
            VStack(spacing: 3 * scale) {
                Text("Welcome to")
                    .font(.system(size: max(12, 16 * scale), weight: .medium))
                    .foregroundStyle(.opacity(0.78))
                Text("Thinspace")
                    .font(.system(size: 44 * scale, weight: .semibold, design: .serif))
                    .tracking(-1.6 * scale)
            }
            .foregroundStyle(scheme == .dark ? Color.white : Color(red: 0.04, green: 0.13, blue: 0.32))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
        }
        .frame(width: width, height: height * 0.62)
        .frame(height: height, alignment: .top)
        .background {
            Image("WelcomeLandscape")
                .resizable()
                .scaledToFill()
                .accessibilityHidden(true)
        }
        .clipped()
    }
}

// Only the icon participates in the transition. The poster and the text
// remain static even when the animation is replayed.
private struct WelcomeMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = 0.0
    @State private var replay = 0

    var body: some View {
        if reduceMotion {
            Image("WelcomeIcon").resizable().accessibilityHidden(true)
        } else {
            Button { replay += 1 } label: {
                IconMorph(progress: progress)
                    .contentShape(.rect(cornerRadius: 24))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Replay the Thinspace icon animation")
            .help("Replay animation")
            .task(id: replay) {
                progress = 0
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                withAnimation(.linear(duration: IconMorph.duration)) { progress = 1 }
            }
        }
    }
}
