import SwiftUI

/// The AppKit editor, popover anchor and hit targets keep their final size.
/// Only the glass changes shape. Controls appear once they have room.
struct LiquidLauncher<Model: View, Plus: View, Draft: View, Drag: View>: View {
    var phase: CGFloat
    let glass: Glass
    let backing: Color
    let rim: Color
    let lineWidth: CGFloat
    let dropTarget: Bool
    @ViewBuilder let model: Model
    @ViewBuilder let plus: Plus
    @ViewBuilder let draft: Draft
    @ViewBuilder let drag: Drag
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        VStack(spacing: ChatBarLens.rowSpacing) {
            model
                .anchorPreference(key: SelectorBounds.self, value: .bounds) { $0 }
                .modifier(LensVisibility(phase: phase, opacity: \.modelOpacity))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .background { drag }

            HStack(alignment: .bottom, spacing: ChatBarLens.gap) {
                plus.modifier(LensVisibility(phase: phase, opacity: \.plusOpacity))
                draft
                    .modifier(LensVisibility(phase: phase, opacity: \.draftOpacity))
                    .overlay {
                        let shape = RoundedRectangle(cornerRadius: ChatBarLens.button / 2, style: .continuous)
                        Group {
                            if dropTarget {
                                shape.strokeBorder(rim, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                            } else {
                                shape.strokeBorder(rim, lineWidth: lineWidth)
                            }
                        }
                        .modifier(LensVisibility(phase: phase, opacity: \.rimOpacity))
                        .allowsHitTesting(false)
                    }
            }
        }
        .backgroundPreferenceValue(SelectorBounds.self) { selector in
            GeometryReader { proxy in
                let width = selector.map { proxy[$0].width } ?? 0
                LensGlass(phase: phase, size: proxy.size, modelWidth: width, glass: glass, backing: backing)
                    .environment(\.layoutDirection, .leftToRight)
                    .scaleEffect(x: direction == .rightToLeft ? -1 : 1, y: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct SelectorBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

/// Animate just the foreground alpha. Keep the editor and its layout outside
/// the render loop, even when the draft is several lines tall.
private struct LensVisibility: ViewModifier, Animatable {
    var phase: CGFloat
    let opacity: KeyPath<ChatBarLens, CGFloat>

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(ChatBarLens(phase)[keyPath: opacity])
    }
}

private struct LensGlass: View, Animatable {
    var phase: CGFloat
    let size: CGSize
    let modelWidth: CGFloat
    let glass: Glass
    let backing: Color
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    var body: some View {
        let lens = ChatBarLens(phase)
        let surfaces = lens.surfaces(in: size, modelWidth: modelWidth)
        let path = surfaces.contour
        GlassEffectContainer(spacing: ChatBarLens.mergeDistance) {
            ZStack {
                Color.clear
                element(surfaces.draft)
                if !surfaces.plus.isEmpty { element(surfaces.plus) }
                if !surfaces.model.isEmpty { element(surfaces.model) }
            }
        }
        .overlay {
            // One fill prevents dark seams where the tinted surfaces overlap.
            let opaque = solid || contrast == .increased
            path.fill(backing).opacity(opaque ? 1 : 0.28 + 0.72 * lens.fill)
            if !opaque, lens.phase > 0, lens.highlight > 0 {
                if lens.fill < 1 {
                    path.fill(Self.sheen).opacity(1 - lens.fill)
                }
                let outline = surfaces.overlap ? path.normalized(eoFill: false) : path
                outline.stroke(scheme == .dark ? Self.darkEdge : Self.lightEdge, lineWidth: 0.95)
                    .opacity(lens.highlight)
            }
        }
        .opacity(lens.glassOpacity)
    }

    private func element(_ rect: CGRect) -> some View {
        Color.clear
            .frame(width: rect.width, height: rect.height)
            .glassEffect(glass, in: .rect(cornerRadius: rect.lensRadius, style: .continuous))
            .position(x: rect.midX, y: rect.midY)
    }

    private static let sheen = LinearGradient(
        colors: [.white.opacity(0.19), .white.opacity(0.035), .clear, .white.opacity(0.055)],
        startPoint: .top, endPoint: .bottom
    )
    // A soft underside keeps the moving edge visible over pale wallpapers.
    private static let lightEdge = LinearGradient(
        colors: [.white.opacity(0.82), .black.opacity(0.08), .black.opacity(0.21)],
        startPoint: .top, endPoint: .bottom
    )
    private static let darkEdge = LinearGradient(
        colors: [.white.opacity(0.74), .white.opacity(0.26), .white.opacity(0.55)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}

private extension CGRect {
    var lensRadius: CGFloat { min(ChatBarLens.button, width, height) / 2 }
}

private extension ChatBarLens.Surfaces {
    var overlap: Bool {
        !plus.isEmpty && (draft.intersects(plus) || draft.intersects(model))
    }

    var contour: Path {
        var path = Path()
        func add(_ r: CGRect) {
            guard !r.isEmpty else { return }
            let radius = r.lensRadius
            path.addRoundedRect(in: r, cornerSize: CGSize(width: radius, height: radius), style: .continuous)
        }
        add(draft)
        add(plus)
        add(model)
        return path
    }
}
