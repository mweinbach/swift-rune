import Foundation
#if os(Android)
import CRuneAndroid
#endif

// MARK: - Android Haptic Feedback (platform/android/haptics.rs)

/// `android.view.HapticFeedbackConstants` integer codes used by `View.performHapticFeedback(int)`
/// with no override flags so Android requires no `VIBRATE` permission and honours the system's
/// Touch Feedback setting (`platform/android/haptics.rs`).
public enum AndroidHapticFeedbackConstants {
    /// `HapticFeedbackConstants.LONG_PRESS` (API 3).
    public static let longPress: Int32 = 0
    /// `HapticFeedbackConstants.VIRTUAL_KEY` (API 5).
    public static let virtualKey: Int32 = 1
    /// `HapticFeedbackConstants.KEYBOARD_TAP` (API 8).
    public static let keyboardTap: Int32 = 3
    /// `HapticFeedbackConstants.CLOCK_TICK` (API 21).
    public static let clockTick: Int32 = 4
    /// `HapticFeedbackConstants.CONTEXT_CLICK` (API 23).
    public static let contextClick: Int32 = 6
    /// `HapticFeedbackConstants.CONFIRM` (API 30).
    public static let confirm: Int32 = 16
    /// `HapticFeedbackConstants.REJECT` (API 30).
    public static let reject: Int32 = 17
    /// `HapticFeedbackConstants.SEGMENT_TICK` (API 34).
    public static let segmentTick: Int32 = 26
    /// `HapticFeedbackConstants.SEGMENT_FREQUENT_TICK` (API 34).
    public static let segmentFrequentTick: Int32 = 27
}

/// Complete set of upstream Rune haptic cues including Soft/Rigid impacts and Success/Warning/Error
/// notifications (`crate::Haptic` in upstream `haptics.rs`).
public enum AndroidHapticCue: Hashable, Sendable {
    case selection
    case impactLight
    case impactMedium
    case impactHeavy
    case impactSoft
    case impactRigid
    case notifySuccess
    case notifyWarning
    case notifyError

    /// Maps a Swift-Rune `Haptic` value to its corresponding Android haptic cue.
    public init(_ haptic: Haptic) {
        switch haptic {
        case .selection: self = .selection
        case .impact(.light): self = .impactLight
        case .impact(.medium): self = .impactMedium
        case .impact(.heavy): self = .impactHeavy
        case .impact(.soft): self = .impactSoft
        case .impact(.rigid): self = .impactRigid
        case .success: self = .notifySuccess
        case .warning: self = .notifyWarning
        case .error: self = .notifyError
        case .alignment: self = .impactSoft
        case .levelChange: self = .impactRigid
        }
    }
}

/// 30 ms per-cue coalescing filter matching Rune's haptic cooldown policy so rapid ticks on a
/// slider or scroll wheel never flood `View.performHapticFeedback`.
public struct AndroidHapticCooldown: Sendable {
    /// Minimum interval in seconds between identical haptic cues (`30 ms`).
    public static let defaultIntervalSeconds: Double = 0.03

    public let intervalSeconds: Double
    private var lastFiredAt: [AndroidHapticCue: Double] = [:]

    public init(intervalSeconds: Double = AndroidHapticCooldown.defaultIntervalSeconds) {
        self.intervalSeconds = max(0, intervalSeconds)
    }

    /// Returns `true` if `cue` should fire at `now` and records its timestamp; returns `false` if
    /// an identical cue fired within `intervalSeconds`.
    public mutating func shouldFire(_ cue: AndroidHapticCue, at now: Double) -> Bool {
        if let prev = lastFiredAt[cue], (now - prev) < intervalSeconds {
            return false
        }
        lastFiredAt[cue] = now
        return true
    }

    public mutating func reset() {
        lastFiredAt.removeAll()
    }
}

/// Android haptic mapping, frame-gated FIFO flush, and JNI dispatch (`platform/android/haptics.rs`).
public enum AndroidHaptics {
    /// Maps an `AndroidHapticCue` to the `HapticFeedbackConstants` integer code supported by
    /// `apiLevel` (`android.os.Build.VERSION.SDK_INT`).
    public static func feedbackConstant(for cue: AndroidHapticCue, apiLevel: Int32) -> Int32 {
        switch cue {
        case .selection:
            return apiLevel >= 34
                ? AndroidHapticFeedbackConstants.segmentTick
                : AndroidHapticFeedbackConstants.clockTick
        case .impactLight:
            return AndroidHapticFeedbackConstants.virtualKey
        case .impactMedium:
            return AndroidHapticFeedbackConstants.keyboardTap
        case .impactHeavy:
            return apiLevel >= 23
                ? AndroidHapticFeedbackConstants.contextClick
                : AndroidHapticFeedbackConstants.longPress
        case .impactSoft:
            return apiLevel >= 34
                ? AndroidHapticFeedbackConstants.segmentFrequentTick
                : AndroidHapticFeedbackConstants.clockTick
        case .impactRigid:
            return apiLevel >= 23
                ? AndroidHapticFeedbackConstants.contextClick
                : AndroidHapticFeedbackConstants.keyboardTap
        case .notifySuccess:
            return apiLevel >= 30
                ? AndroidHapticFeedbackConstants.confirm
                : AndroidHapticFeedbackConstants.virtualKey
        case .notifyWarning:
            return AndroidHapticFeedbackConstants.keyboardTap
        case .notifyError:
            return apiLevel >= 30
                ? AndroidHapticFeedbackConstants.reject
                : AndroidHapticFeedbackConstants.longPress
        }
    }

    /// Maps a Swift-Rune `Haptic` to the `HapticFeedbackConstants` integer code for `apiLevel`.
    public static func feedbackConstant(for haptic: Haptic, apiLevel: Int32) -> Int32 {
        feedbackConstant(for: AndroidHapticCue(haptic), apiLevel: apiLevel)
    }

    /// Dispatches drained haptic cues for an Android frame (`haptics::flush_with`).
    ///
    /// When `play` is `true` (a live, visible frame presented on screen), maps each queued cue via
    /// `feedbackConstant(for:apiLevel:)` and passes the `HapticFeedbackConstants` code to `perform`
    /// in FIFO order. When `play` is `false` (missed/detached/paused), discards the drained cues
    /// without invoking `perform`.
    public static func flushWith<S: Sequence>(
        _ cues: S,
        apiLevel: Int32,
        play: Bool,
        perform: (Int32) -> Void
    ) where S.Element == AndroidHapticCue {
        guard play else { return }
        for cue in cues {
            perform(feedbackConstant(for: cue, apiLevel: apiLevel))
        }
    }

    /// Overload accepting Swift-Rune `Haptic` requests directly.
    public static func flushWith<S: Sequence>(
        _ haptics: S,
        apiLevel: Int32,
        play: Bool,
        perform: (Int32) -> Void
    ) where S.Element == Haptic {
        guard play else { return }
        for haptic in haptics {
            perform(feedbackConstant(for: haptic, apiLevel: apiLevel))
        }
    }

    /// Plays the haptic cues a drawn frame queued on the native `RuneView` (upstream f3e914e86:
    /// `TypedPage::take_haptics` drains `core.host.haptics` after every draw). Draining every frame
    /// also keeps the runtime's pending queue bounded when no view bridge is bound.
    public static func flushDrawn(_ haptics: [Haptic]) {
        guard !haptics.isEmpty else { return }
        flushWith(haptics, apiLevel: sdkInt(), play: true) { performNative(constant: $0) }
    }

    /// Reads `android.os.Build.VERSION.SDK_INT` on Android, or returns `0` on non-Android hosts.
    public static func sdkInt() -> Int32 {
        #if os(Android)
        return rune_android_sdk_int()
        #else
        return 0
        #endif
    }

    /// Performs a single `HapticFeedbackConstants` code on the active `RuneView` on Android.
    public static func performNative(constant: Int32) {
        #if os(Android)
        rune_android_perform_haptic(constant)
        #else
        _ = constant
        #endif
    }
}
