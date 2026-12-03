import Foundation
#if canImport(UIKit) && os(iOS)
import UIKit
#endif

// iOS UIKit haptic feedback dispatch (`crates/rune/src/platform/ios/haptics.rs`, upstream 7587a9ef8).
//
// Pure semantic-to-UIKit mapping and the drain-once flush helper compile everywhere so tests verify
// every `Haptic` variant, raw UIKit enum constant, generator cache slot and visibility gating
// without a device. The UIKit glue (`IOSHapticEngine`) caches one generator per family/style per
// view, preferring the iOS 17.5+ view-bound initializers so feedback follows the view's window.

/// Pure UIKit feedback target mapped from a semantic Rune `Haptic` (`IosHapticKind`).
public enum IOSHapticKind: Sendable, Hashable {
    /// `UISelectionFeedbackGenerator.selectionChanged()`.
    case selection
    /// `UIImpactFeedbackGenerator(style:).impactOccurred()` with raw `UIImpactFeedbackStyle`.
    case impact(Int)
    /// `UINotificationFeedbackGenerator.notificationOccurred(_:)` with raw `UINotificationFeedbackType`.
    case notification(Int)
}

public enum IOSHaptics {
    /// `UIImpactFeedbackStyleLight` (`0`).
    public static let impactLight = 0
    /// `UIImpactFeedbackStyleMedium` (`1`).
    public static let impactMedium = 1
    /// `UIImpactFeedbackStyleHeavy` (`2`).
    public static let impactHeavy = 2
    /// `UIImpactFeedbackStyleSoft` (`3`, iOS 13+).
    public static let impactSoft = 3
    /// `UIImpactFeedbackStyleRigid` (`4`, iOS 13+).
    public static let impactRigid = 4

    /// `UINotificationFeedbackTypeSuccess` (`0`).
    public static let notificationSuccess = 0
    /// `UINotificationFeedbackTypeWarning` (`1`).
    public static let notificationWarning = 1
    /// `UINotificationFeedbackTypeError` (`2`).
    public static let notificationError = 2

    /// Number of `UIImpactFeedbackStyle` variants cached per engine.
    public static let impactStyleCount = 5

    /// Maps a semantic `Haptic` to its UIKit generator family and raw enum value (`map_haptic`).
    ///
    /// Swift's `ImpactStrength` has no distinct Soft/Rigid members (`.soft`/`.rigid` alias Light/Heavy),
    /// so the Soft/Rigid styles are reachable only through `IOSHapticKind.impact` directly.
    /// `levelChange` plays as selection and `alignment` as a light impact, matching `AppleHaptics`.
    public static func map(_ haptic: Haptic) -> IOSHapticKind {
        switch haptic {
        case .selection, .levelChange: return .selection
        case .impact(let strength):
            switch strength {
            case .light: return .impact(impactLight)
            case .medium: return .impact(impactMedium)
            case .heavy: return .impact(impactHeavy)
            }
        case .alignment: return .impact(impactLight)
        case .success: return .notification(notificationSuccess)
        case .warning: return .notification(notificationWarning)
        case .error: return .notification(notificationError)
        }
    }

    /// Cache slot in `0..<impactStyleCount` for a raw `UIImpactFeedbackStyle` (`impact_slot`).
    public static func impactSlot(_ style: Int) -> Int? {
        (impactLight...impactRigid).contains(style) ? style : nil
    }

    /// Dispatches drained haptics for an iOS frame (`flush_with`).
    ///
    /// When `play` is true (a live, visible, presented frame) each haptic is mapped and passed to
    /// `perform` in FIFO order; otherwise (missed drawable, suspended, detached) they are consumed
    /// and discarded without calling `perform`.
    public static func flush<S: Sequence>(_ haptics: S, play: Bool, perform: (IOSHapticKind) -> Void) where S.Element == Haptic {
        guard play else { return }
        for haptic in haptics { perform(map(haptic)) }
    }

    /// Drains `queue` exactly once: plays when `play`, discards otherwise.
    public static func flush(_ queue: inout HapticQueue, play: Bool, perform: (IOSHapticKind) -> Void) {
        flush(queue.take(), play: play, perform: perform)
    }
}

#if canImport(UIKit) && os(iOS)
/// Lazily instantiated per-view UIKit feedback generators (`HapticEngine`).
///
/// Prefers the iOS 17.5+ view-bound initializers (`init(view:)` / `init(style:view:)`) and falls back
/// to the classic initializers on older systems.
@MainActor
public final class IOSHapticEngine {
    private var selection: UISelectionFeedbackGenerator?
    private var notification: UINotificationFeedbackGenerator?
    private var impact: [UIImpactFeedbackGenerator?] = Array(repeating: nil, count: IOSHaptics.impactStyleCount)

    public init() {}

    /// Drains and plays (or discards) every queued haptic for `view`.
    public func flush(_ queue: inout HapticQueue, play: Bool, view: UIView) {
        IOSHaptics.flush(&queue, play: play) { perform($0, view: view) }
    }

    /// Plays one mapped feedback kind for `view`.
    public func perform(_ kind: IOSHapticKind, view: UIView) {
        switch kind {
        case .selection:
            let gen = selection ?? Self.makeSelection(view)
            selection = gen
            gen.prepare()
            gen.selectionChanged()
        case .impact(let style):
            guard let slot = IOSHaptics.impactSlot(style),
                  let feedbackStyle = UIImpactFeedbackGenerator.FeedbackStyle(rawValue: style) else { return }
            let gen = impact[slot] ?? Self.makeImpact(feedbackStyle, view)
            impact[slot] = gen
            gen.prepare()
            gen.impactOccurred()
        case .notification(let raw):
            guard let type = UINotificationFeedbackGenerator.FeedbackType(rawValue: raw) else { return }
            let gen = notification ?? Self.makeNotification(view)
            notification = gen
            gen.prepare()
            gen.notificationOccurred(type)
        }
    }

    private static func makeSelection(_ view: UIView) -> UISelectionFeedbackGenerator {
        if #available(iOS 17.5, *) { return UISelectionFeedbackGenerator(view: view) }
        return UISelectionFeedbackGenerator()
    }

    private static func makeNotification(_ view: UIView) -> UINotificationFeedbackGenerator {
        if #available(iOS 17.5, *) { return UINotificationFeedbackGenerator(view: view) }
        return UINotificationFeedbackGenerator()
    }

    private static func makeImpact(_ style: UIImpactFeedbackGenerator.FeedbackStyle, _ view: UIView) -> UIImpactFeedbackGenerator {
        if #available(iOS 17.5, *) { return UIImpactFeedbackGenerator(style: style, view: view) }
        return UIImpactFeedbackGenerator(style: style)
    }
}
#endif
