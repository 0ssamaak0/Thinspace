import AppKit
import SwiftUI

/// The panel is reused between Chat Bar summons. Resolve the monochrome
/// colors in its current appearance, including changes while it is open.
enum PrivateChatStyle {
    static let accent = Color(nsColor: monochrome())
    static let panelTint = monochrome(alpha: 0.50)

    /// Opposite appearance for the entire input surface. Keep the transcript,
    /// panel and other windows in the user's chosen appearance.
    struct Composer {
        let colorScheme: ColorScheme
        let surface: Color
        let ink: Color
        let backing: Color

        init(window: ColorScheme, opaque: Bool) {
            colorScheme = window == .dark ? .light : .dark
            surface = window == .dark ? .white : .black
            ink = window == .dark ? .black : .white
            backing = opaque ? surface : surface.opacity(0.94)
        }
    }

    private static func monochrome(alpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let color: NSColor = dark ? .white : .black
            return color.withAlphaComponent(alpha)
        }
    }
}

extension View {
    /// A popover can extend past the composer onto a window of the opposite
    /// appearance. Give its controls the same contrast as the input surface.
    @ViewBuilder func composerPopover(_ style: PrivateChatStyle.Composer?) -> some View {
        if let style {
            self.presentationBackground(style.backing).preferredColorScheme(style.colorScheme)
        } else {
            self
        }
    }
}
