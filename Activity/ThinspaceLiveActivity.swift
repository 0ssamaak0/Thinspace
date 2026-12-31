import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ThinspaceLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ReplyActivityAttributes.self) { context in
            let reply = ReplyPresentation(attributes: context.attributes, state: context.state.phase)
            reply.summary
                .padding()
                .widgetURL(reply.url)
        } dynamicIsland: { context in
            let reply = ReplyPresentation(attributes: context.attributes, state: context.state.phase)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    reply.summary
                }
            } compactLeading: {
                reply.mark(size: 18)
                    .accessibilityLabel(Text(verbatim: reply.provider.name))
            } compactTrailing: {
                reply.status()
                    .accessibilityLabel(Text(reply.phase.title))
            } minimal: {
                reply.minimal
            }
            .keylineTint(reply.provider.color)
            .widgetURL(reply.url)
        }
    }
}

private struct ReplyPresentation {
    let attributes: ReplyActivityAttributes
    let state: ReplyPhase

    var url: URL? {
        ReplyActivityLink.url(for: attributes.turnID)
    }

    var provider: (name: String, color: Color) {
        switch attributes.provider {
        case "claude": ("Claude", Color(red: 0.88, green: 0.38, blue: 0.14))
        case "gemini": ("Antigravity", .blue)
        case "chatgpt": ("ChatGPT", .white)
        default: ("Thinspace", .primary)
        }
    }

    var phase: (title: LocalizedStringKey, symbol: String?, color: Color) {
        switch state {
        case .loading: ("Responding…", nil, provider.color)
        case .ready: ("Reply ready", "checkmark.circle.fill", provider.color)
        case .failed: ("Reply failed", "exclamationmark.triangle.fill", .orange)
        case .stopped: ("Reply stopped", "stop.circle.fill", .secondary)
        }
    }

    func mark(size: CGFloat) -> some View {
        ReplyMark(size: size, color: provider.color, needsContrast: attributes.provider == "chatgpt")
    }

    func status(expanded: Bool = false) -> some View {
        let size: CGFloat = expanded ? 22 : 18
        let needsContrast = attributes.provider == "chatgpt" && [.loading, .ready].contains(state)
        return Group {
            if let symbol = phase.symbol {
                Image(systemName: symbol)
                    .font(.system(size: expanded ? 17 : 14, weight: .semibold))
                    .foregroundStyle(phase.color)
            } else {
                ReplyProgressRing(color: phase.color, diameter: expanded ? 18 : 15)
            }
        }
        .frame(width: size, height: size)
        .background(needsContrast ? Color.black : .clear, in: Circle())
    }

    var minimal: some View {
        Group {
            if state == .loading {
                mark(size: 18)
            } else {
                status()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: provider.name))
        .accessibilityValue(Text(phase.title))
    }

    var summary: some View {
        HStack(spacing: 10) {
            mark(size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: provider.name)
                    .font(.headline)
                Text(phase.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            status(expanded: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: provider.name))
        .accessibilityValue(Text(phase.title))
    }
}

private struct ReplyMark: View {
    let size: CGFloat
    let color: Color
    let needsContrast: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image("MenuBarIcon")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(needsContrast && scheme == .light ? Color.black : .clear, in: Circle())
    }
}

/// The two paths in ReplyArc share a center. Rotate the track and its
/// 240° highlight together without sending timer updates to ActivityKit.
private struct ReplyProgressRing: View {
    let color: Color
    let diameter: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image("ReplyArc")
            .resizable()
            .symbolRenderingMode(.palette)
            .foregroundStyle(color, color.opacity(0.23))
            .symbolEffect(.rotate.clockwise.wholeSymbol,
                          options: .repeat(.continuous).speed(1.8), isActive: !reduceMotion)
            .frame(width: diameter, height: diameter)
            .accessibilityElement(children: .ignore)
    }
}
