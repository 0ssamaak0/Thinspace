import AppKit

/// Shared by the native transcript, View menu, Chat Bar and Appearance settings.
enum NativeTextSize {
    static let key = UserDefaultsKeys.nativeTextSize.rawValue
    static let defaultSize = 17
    static let range = 13...22

    static func clamped(_ points: Int) -> Int {
        min(range.upperBound, max(range.lowerBound, points))
    }

    enum Adjustment { case larger, smaller, reset }

    static func adjust(_ adjustment: Adjustment, in defaults: UserDefaults) {
        let current = clamped(defaults.object(forKey: key) as? Int ?? defaultSize)
        let next = switch adjustment {
        case .larger: current + 1
        case .smaller: current - 1
        case .reset: defaultSize
        }
        defaults.set(clamped(next), forKey: key)
    }

    static func shortcut(_ event: NSEvent) -> Adjustment? {
        guard event.type == .keyDown else { return nil }
        let flags = event.modifierFlags.intersection([.command, .shift, .control, .option])
        guard flags == .command || flags == [.command, .shift] else { return nil }
        switch event.charactersIgnoringModifiers {
        case "+", "=": return .larger
        case "-", "−": return flags == .command ? .smaller : nil
        case "0": return flags == .command ? .reset : nil
        default: return nil
        }
    }
}
