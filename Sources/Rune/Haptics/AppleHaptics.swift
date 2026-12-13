import Foundation
#if os(macOS)
import AppKit
#elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
import UIKit
#endif

// MARK: - Apple Haptics Playback (`crates/rune/src/platform/macos/haptics.rs` + UIKit)

/// Platform-independent representation of AppKit's `NSHapticFeedbackPattern` so pattern mapping
/// can be unit-tested on any host without touching Force Touch hardware.
public enum MacOSHapticPattern: String, Sendable, Equatable, Hashable {
    case generic
    case alignment
    case levelChange
}

/// Platform-independent representation of AppKit's `NSHapticFeedbackPerformanceTime`.
public enum MacOSHapticPerformanceTime: String, Sendable, Equatable, Hashable {
    case `default`
    case now
    case drawCompleted
}

/// Test seam mirroring upstream `platform/macos/haptics.rs::HapticPerformer`.
public protocol MacOSHapticPerformer: Sendable {
    func performPattern(_ pattern: MacOSHapticPattern, time: MacOSHapticPerformanceTime)
}

/// Cross-platform Apple haptic playback dispatcher.
public enum AppleHaptics {
    /// Maps Rune's semantic `Haptic` to AppKit's `NSHapticFeedbackPattern`, or `nil` for
    /// notification outcomes (AppKit has no notification patterns, matching SwiftUI on macOS).
    public static func macOSPattern(for haptic: Haptic) -> MacOSHapticPattern? {
        switch haptic {
        case .selection, .levelChange:
            return .levelChange
        case .impact(.light), .impact(.soft), .alignment:
            return .alignment
        case .impact(.medium), .impact(.heavy), .impact(.rigid):
            return .generic
        case .success, .warning, .error:
            return nil
        }
    }

    /// Dispatches `haptic` through `performer` with `.now` timing when mapped (`perform_with`).
    @discardableResult
    public static func performWith(_ performer: any MacOSHapticPerformer, haptic: Haptic) -> HapticOutcome {
        guard let pattern = macOSPattern(for: haptic) else {
            return .unsupported
        }
        performer.performPattern(pattern, time: .now)
        return .performed
    }

    /// Plays `haptic` on the active Apple platform (no-op where unsupported).
    @discardableResult
    public static func perform(_ haptic: Haptic) -> HapticOutcome {
        #if os(macOS)
        return performWith(DefaultMacOSHapticPerformer(), haptic: haptic)
        #elseif canImport(UIKit) && !os(watchOS) && !os(tvOS)
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                performUIKit(haptic)
            }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    _ = performUIKit(haptic)
                }
            }
            return .performed
        }
        #else
        return .unsupported
        #endif
    }

    #if canImport(UIKit) && !os(watchOS) && !os(tvOS)
    @MainActor
    private static func performUIKit(_ haptic: Haptic) -> HapticOutcome {
        switch haptic {
        case .selection, .levelChange:
            let gen = UISelectionFeedbackGenerator()
            gen.prepare()
            gen.selectionChanged()
            return .performed
        case .impact(let strength):
            let style: UIImpactFeedbackGenerator.FeedbackStyle
            switch strength {
            case .light: style = .light
            case .medium: style = .medium
            case .heavy: style = .heavy
            case .soft: style = .soft
            case .rigid: style = .rigid
            }
            let gen = UIImpactFeedbackGenerator(style: style)
            gen.prepare()
            gen.impactOccurred()
            return .performed
        case .alignment:
            let gen = UIImpactFeedbackGenerator(style: .light)
            gen.prepare()
            gen.impactOccurred()
            return .performed
        case .success:
            let gen = UINotificationFeedbackGenerator()
            gen.prepare()
            gen.notificationOccurred(.success)
            return .performed
        case .warning:
            let gen = UINotificationFeedbackGenerator()
            gen.prepare()
            gen.notificationOccurred(.warning)
            return .performed
        case .error:
            let gen = UINotificationFeedbackGenerator()
            gen.prepare()
            gen.notificationOccurred(.error)
            return .performed
        }
    }
    #endif
}

#if os(macOS)
private struct DefaultMacOSHapticPerformer: MacOSHapticPerformer {
    func performPattern(_ pattern: MacOSHapticPattern, time: MacOSHapticPerformanceTime) {
        let nsPattern: NSHapticFeedbackManager.FeedbackPattern
        switch pattern {
        case .generic: nsPattern = .generic
        case .alignment: nsPattern = .alignment
        case .levelChange: nsPattern = .levelChange
        }
        let nsTime: NSHapticFeedbackManager.PerformanceTime
        switch time {
        case .default: nsTime = .default
        case .now: nsTime = .now
        case .drawCompleted: nsTime = .drawCompleted
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                NSHapticFeedbackManager.defaultPerformer.perform(nsPattern, performanceTime: nsTime)
            }
        } else {
            DispatchQueue.main.async {
                NSHapticFeedbackManager.defaultPerformer.perform(nsPattern, performanceTime: nsTime)
            }
        }
    }
}
#endif
