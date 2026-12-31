import SwiftUI

/// The two Icon Composer exports share the same glass capsule. Reveal the
/// cursor from its center so the bar stays still as the ends open out.
struct IconMorph: View, Animatable {
    static let duration = 1.05
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let frame = Frame(progress: progress)
            context.scaleBy(x: size.width / 1024, y: size.height / 1024)
            let bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)

            if frame.finish < 1 {
                context.draw(Image("WelcomeOriginal"), in: bounds)
                if frame.cursorOpacity > 0 {
                    var reveal = context
                    reveal.clip(to: frame.cursorMask)
                    reveal.opacity = frame.cursorOpacity
                    reveal.draw(Image("WelcomeIcon"), in: bounds)
                }
            }
            if frame.finish > 0 {
                context.opacity = frame.finish
                context.draw(Image("WelcomeIcon"), in: bounds)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    struct Frame {
        let progress: Double

        private func phase(_ start: Double, _ end: Double) -> Double {
            let t = min(1, max(0, (progress - start) / (end - start)))
            return t * t * (3 - 2 * t)
        }

        var cursorOpacity: Double { phase(0, 0.25) }
        var finish: Double { phase(0.29, 1) }

        // Open the tips first. The wider, refracted stem appears with the
        // lens as the full icon fades in.
        var cursorMask: Path {
            let rect = cursor
            let tipHeight = 400 - rect.minY
            let rounding = CGSize(width: 13, height: 13)
            var path = Path()
            path.addRoundedRect(in: rect.divided(atDistance: tipHeight, from: .minYEdge).slice,
                                cornerSize: rounding)
            path.addRect(CGRect(x: rect.midX - 20, y: 386, width: 40, height: 252))
            path.addRoundedRect(in: rect.divided(atDistance: tipHeight, from: .maxYEdge).slice,
                                cornerSize: rounding)
            return path
        }

        var cursor: CGRect {
            // The original split is 33% of the way along the 704-point bar.
            let center = 160 + 704 * 0.33
            let height = 292 + 44 * phase(0.04, 0.48)
            let width = 40 + 84 * phase(0.26, 0.81)
            return CGRect(x: center - width / 2, y: 512 - height / 2, width: width, height: height)
        }
    }
}
