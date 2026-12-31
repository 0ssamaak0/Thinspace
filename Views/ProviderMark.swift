import AppKit
import DeveloperToolsSupport
import SwiftUI

extension LLMProvider {
    var nativeName: String {
        switch self {
        case .claude: "Claude"
        case .gemini: "Antigravity"
        case .chatgpt: "ChatGPT"
        }
    }

    var accent: Color {
        switch self {
        case .claude: Color(red: 0.88, green: 0.38, blue: 0.14)
        case .gemini: .blue
        case .chatgpt: .white
        }
    }

    // A white accent needs a neutral foreground on light surfaces.
    var surfaceTint: Color { self == .chatgpt ? .primary : accent }

    func labelColor(in scheme: ColorScheme) -> Color {
        switch self {
        case .chatgpt: .primary
        case .claude: scheme == .dark ? Color(red: 1, green: 0.67, blue: 0.49)
                                      : Color(red: 0.60, green: 0.24, blue: 0.10)
        case .gemini: scheme == .dark ? Color(red: 0.52, green: 0.76, blue: 1)
                                      : Color(red: 0.08, green: 0.31, blue: 0.67)
        }
    }

    fileprivate var nativeMark: ImageResource {
        switch self {
        case .claude: .providerClaude
        case .gemini: .providerAntigravity
        case .chatgpt: .providerChatGPT
        }
    }

    @MainActor
    var nativeIcon: NSImage {
        let icon = NSImage(resource: nativeMark)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }
}

struct ProviderMark: View {
    let provider: LLMProvider
    let size: CGFloat

    var body: some View {
        Image(provider.nativeMark)
            .renderingMode(.original)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(Text(verbatim: provider.nativeName))
    }
}
