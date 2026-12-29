//
//  InteractionMetrics.swift
//  Thinspace
//

import os

/// Inspect the Chat Bar in Instruments' Points of Interest track. The first
/// interval ends when AppKit starts revealing the panel. The second ends
/// when the native or website editor confirms focus. Neither contains user content.
@MainActor
final class InteractionMetrics {
    static let shared = InteractionMetrics()

    private let signposter = OSSignposter(
        subsystem: "com.0ssamaak0.thinspace", category: .pointsOfInterest
    )
    private var presentation: OSSignpostIntervalState?
    private var focus: OSSignpostIntervalState?

    func beginSummon() {
        endSummon()
        guard signposter.isEnabled else { return }
        let id = signposter.makeSignpostID()
        presentation = signposter.beginInterval("Summon to reveal", id: id)
        focus = signposter.beginInterval("Summon to focus", id: id)
    }

    func willReveal() {
        if let presentation {
            signposter.endInterval("Summon to reveal", presentation)
            self.presentation = nil
        }
    }

    func didFocus() {
        if let focus {
            signposter.endInterval("Summon to focus", focus)
            self.focus = nil
        }
    }

    func endSummon() {
        if let presentation {
            signposter.endInterval("Summon to reveal", presentation, "Cancelled")
            self.presentation = nil
        }
        if let focus {
            signposter.endInterval("Summon to focus", focus, "Cancelled")
            self.focus = nil
        }
    }
}
