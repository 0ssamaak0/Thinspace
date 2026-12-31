import SwiftUI

/// The fresh Chat Bar grows from its center. All the glass and foreground
/// timings are functions of one phase, so closing retraces the same path.
nonisolated struct ChatBarLens {
    static let openDuration: TimeInterval = 0.32
    static let closeDuration: TimeInterval = 0.225
    static let button: CGFloat = 58
    static let gap: CGFloat = 9
    static let selectorHeight: CGFloat = 42
    static let rowSpacing: CGFloat = 10
    static let mergeDistance: CGFloat = 8

    let phase: CGFloat

    init(_ phase: CGFloat) {
        self.phase = min(1, max(0, phase))
    }

    var glassOpacity: CGFloat { ramp(0, 0.12) }
    var draftOpacity: CGFloat { ramp(0.505, 0.69) }
    var plusOpacity: CGFloat { ramp(0.62, 0.84) }
    var rimOpacity: CGFloat { ramp(0.775, 0.94) }
    var modelOpacity: CGFloat { ramp(0.84, 0.99) }
    var fill: CGFloat { ramp(0.30, 0.86) }
    var highlight: CGFloat { 1 - ramp(0.69, 0.98) }

    struct Surfaces {
        let draft: CGRect
        let plus: CGRect
        let model: CGRect
    }

    func surfaces(in size: CGSize, modelWidth: CGFloat) -> Surfaces {
        let button = Self.button
        let leading = button + Self.gap
        let top = Self.selectorHeight + Self.rowSpacing
        let width = max(size.width, leading + 1)
        let height = max(size.height, top + button)
        let label = min(width, max(0, modelWidth))
        let center = width / 2

        // Once settled, layout changes (typing, attachments or resizing) need
        // just the three final rectangles. No animation clock runs at rest.
        if phase >= 0.885 {
            return Surfaces(
                draft: CGRect(x: leading, y: top, width: width - leading, height: height - top),
                plus: CGRect(x: 0, y: height - button, width: button, height: button),
                model: CGRect(x: center - label / 2, y: 0, width: label, height: Self.selectorHeight)
            )
        }

        // Accelerate out of the bead and settle with zero velocity and
        // acceleration. The tiny swell goes away before the first text appears.
        let seed = 24 + (button - 24) * ramp(0, 0.165)
        let t = min(1, max(0, (phase - 0.035) / 0.59))
        let span = seed + (width - button) * t * t * (6 - 8 * t + 3 * t * t)
        let left = (width - span) / 2
        let split = leading * ramp(0.33, 0.79)
        let swell = 2.4 * (ramp(0.12, 0.25) - ramp(0.25, 0.46))
        let depth = seed + (height - top - button) * ramp(0.15, 0.50) + swell
        let bottom = height - (button - seed) / 2
        let draft = CGRect(x: left + split, y: bottom - depth, width: span - split, height: depth)

        // The other surfaces start inside the draft. Skip the coincident glass
        // and outline work until the leading end is ready to separate.
        guard phase > 0.33 else { return Surfaces(draft: draft, plus: .zero, model: .zero) }
        let plus = CGRect(x: left, y: height - button, width: button, height: button)
        let bulb = 34 + 10 * ramp(0.36, 0.58)
        let w = min(label, bulb + (label - 44) * ramp(0.59, 0.885))
        let h = 28 + (Self.selectorHeight - 28) * ramp(0.35, 0.72)
        let y = draft.minY + Self.selectorHeight / 2 - top * ramp(0.335, 0.745) - h / 2
        let model = CGRect(x: center - w / 2, y: y, width: w, height: h)
        return Surfaces(draft: draft, plus: plus, model: model)
    }

    private func ramp(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        if phase <= start { return 0 }
        if phase >= end { return 1 }
        let u = (phase - start) / (end - start)
        return u * u * (3 - 2 * u)
    }
}

/// SwiftUI normally blends consecutive linear animations. When a shortcut
/// reverses the morph, use the displayed position as the new starting point
/// and spend only the remaining fraction of the full duration.
nonisolated struct LensTiming: CustomAnimation {
    let duration: TimeInterval

    struct Progress<V: VectorArithmetic>: AnimationStateKey {
        static var defaultValue: Self { Self() }

        private var position: V = .zero
        private var origin: V = .zero
        private var start: TimeInterval = 0

        mutating func redirect(at time: TimeInterval) {
            start = time
            origin = position
        }

        mutating func sample(to target: V, at time: TimeInterval, duration: TimeInterval) -> V? {
            var offset = target - origin
            let travel = duration * min(1, offset.magnitudeSquared.squareRoot())
            guard travel > 0, time < start + travel else { return nil }
            offset.scale(by: max(0, time - start) / travel)
            position = origin + offset
            return position
        }
    }

    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        context.state[Progress<V>.self].sample(to: value, at: time, duration: duration)
    }

    func shouldMerge<V: VectorArithmetic>(previous: Animation, value: V, time: TimeInterval,
                                          context: inout AnimationContext<V>) -> Bool {
        context.state[Progress<V>.self].redirect(at: time)
        return true
    }
}
