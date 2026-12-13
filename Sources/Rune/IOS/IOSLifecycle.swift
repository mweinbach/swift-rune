import Foundation

// Host-testable lifetime gate, reentrant event pump, UIKit lifecycle notification names, and
// Dynamic Type `UIContentSizeCategory` mapping for `RuneIOSView`
// (`crates/rune/src/platform/ios/lifecycle.rs`, upstream 763a7ba7a + e130c780c).
//
// Compiled on every platform so cross-thread wake liveness, monotonic teardown phases
// (`live -> destroying -> deallocating`), FIFO reentrant event deferral, Dynamic Type scaling
// across every `UIContentSizeCategory`, and lifecycle notification decoding are verified
// off-device.

/// Semantic UIKit system notification recognized by `RuneIOSView` (`LifecycleNotification`).
public enum IOSLifecycleNotification: Sendable, Equatable, Hashable, CaseIterable {
    case willResignActive
    case didBecomeActive
    case didEnterBackground
    case willEnterForeground
    case willTerminate
    case didReceiveMemoryWarning
    case reduceMotionChanged
    case increasedContrastChanged
    case reducedTransparencyChanged
    case contentSizeCategoryChanged
    case boldTextChanged
    case buttonShapesChanged
    case differentiateWithoutColorChanged
    case invertColorsChanged
    case largeContentViewerEnabledChanged
    case systemTimeZoneChanged
    case currentLocaleChanged
    case systemClockChanged
    case significantTimeChanged
}

/// UIKit lifecycle notification names, Dynamic Type mapping and text-scale sanitizing.
public enum IOSLifecycle {
    /// Default iOS Dynamic Type scale factor (`UIContentSizeCategoryLarge`, 17 pt body).
    public static let defaultTextScale: Float = PlatformTextScale.default

    public static let willResignActive = "UIApplicationWillResignActiveNotification"
    public static let didBecomeActive = "UIApplicationDidBecomeActiveNotification"
    public static let didEnterBackground = "UIApplicationDidEnterBackgroundNotification"
    public static let willEnterForeground = "UIApplicationWillEnterForegroundNotification"
    public static let willTerminate = "UIApplicationWillTerminateNotification"
    public static let didReceiveMemoryWarning = "UIApplicationDidReceiveMemoryWarningNotification"
    public static let reduceMotionChanged = "UIAccessibilityReduceMotionStatusDidChangeNotification"
    public static let increasedContrastChanged = "UIAccessibilityDarkerSystemColorsStatusDidChangeNotification"
    public static let reducedTransparencyChanged = "UIAccessibilityReduceTransparencyStatusDidChangeNotification"
    public static let contentSizeCategoryChanged = "UIContentSizeCategoryDidChangeNotification"
    public static let boldTextChanged = "UIAccessibilityBoldTextStatusDidChangeNotification"
    public static let buttonShapesChanged = "UIAccessibilityButtonShapesEnabledStatusDidChangeNotification"
    public static let differentiateWithoutColorChanged = "UIAccessibilityShouldDifferentiateWithoutColorDidChangeNotification"
    public static let invertColorsChanged = "UIAccessibilityInvertColorsStatusDidChangeNotification"
    public static let largeContentViewerEnabledChanged = "UILargeContentViewerInteractionEnabledStatusDidChangeNotification"
    public static let systemTimeZoneChanged = "NSSystemTimeZoneDidChangeNotification"
    public static let currentLocaleChanged = "NSCurrentLocaleDidChangeNotification"
    public static let systemClockChanged = "NSSystemClockDidChangeNotification"
    public static let significantTimeChanged = "UIApplicationSignificantTimeChangeNotification"

    /// All UIKit notification names observed by a live `RuneIOSView`, paired with their action.
    public static let observedNotifications: [(name: String, kind: IOSLifecycleNotification)] = [
        (willResignActive, .willResignActive),
        (didBecomeActive, .didBecomeActive),
        (didEnterBackground, .didEnterBackground),
        (willEnterForeground, .willEnterForeground),
        (willTerminate, .willTerminate),
        (didReceiveMemoryWarning, .didReceiveMemoryWarning),
        (reduceMotionChanged, .reduceMotionChanged),
        (increasedContrastChanged, .increasedContrastChanged),
        (reducedTransparencyChanged, .reducedTransparencyChanged),
        (contentSizeCategoryChanged, .contentSizeCategoryChanged),
        (boldTextChanged, .boldTextChanged),
        (buttonShapesChanged, .buttonShapesChanged),
        (differentiateWithoutColorChanged, .differentiateWithoutColorChanged),
        (invertColorsChanged, .invertColorsChanged),
        (largeContentViewerEnabledChanged, .largeContentViewerEnabledChanged),
        (systemTimeZoneChanged, .systemTimeZoneChanged),
        (currentLocaleChanged, .currentLocaleChanged),
        (systemClockChanged, .systemClockChanged),
        (significantTimeChanged, .significantTimeChanged),
    ]

    /// Decodes a UIKit `NSNotification.Name` raw string into an `IOSLifecycleNotification`.
    public static func notification(fromName name: String) -> IOSLifecycleNotification? {
        observedNotifications.first(where: { $0.name == name })?.kind
    }

    /// Maps an iOS `UIContentSizeCategory` string (raw `UICTContentSizeCategory*` values and
    /// symbolic `UIContentSizeCategory*` names) to a Dynamic Type text scale relative to Apple's
    /// default 17 pt `Large` body size. `nil` for `Unspecified` and unrecognized strings.
    public static func contentSizeCategoryToTextScale(_ category: String) -> Float? {
        PlatformTextScale.fromIOSCategory(category)
    }

    /// Sanitizes an iOS Dynamic Type text scale, clamping positive finite values into
    /// `PlatformTextScale.minScale...maxScale` and falling back to `1.0` for invalid values.
    public static func sanitizeTextScale(_ scale: Float) -> Float {
        PlatformTextScale.sanitize(scale) ?? defaultTextScale
    }
}

/// Monotonic lifecycle gate shared across threads for one `RuneIOSView` (`ViewGate`).
///
/// Transitions only advance forward:
/// - `live`: normal operation; queued wakes and strong retains are both allowed.
/// - `destroying`: teardown has been accepted or deferred; async wakes, timers, display-link
///   ticks and notification observers are blocked immediately so teardown cannot re-enter,
///   while UIKit overrides may still safely use the view until `deinit`.
/// - `deallocating`: `deinit` has begun; neither wakes nor retains are allowed.
public final class IOSViewGate: @unchecked Sendable {
    public enum Phase: UInt8, Sendable, Comparable {
        case live = 0
        case destroying = 1
        case deallocating = 2

        public static func < (lhs: Phase, rhs: Phase) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private let lock = NSLock()
    private var current: Phase = .live

    public init() {}

    public var phase: Phase {
        lock.lock(); defer { lock.unlock() }
        return current
    }

    /// `true` while the view has not entered teardown (destroy or deinit).
    public var isWakeAlive: Bool { phase == .live }

    /// `true` while it is safe to retain the view (before deinit).
    public var canRetain: Bool { phase < .deallocating }

    /// Marks teardown started. Never downgrades `deallocating`.
    public func markDestroying() { advance(to: .destroying) }

    /// Marks deinit started, blocking both wakes and any further retains.
    public func markDeallocating() { advance(to: .deallocating) }

    private func advance(to next: Phase) {
        lock.lock(); defer { lock.unlock() }
        if current < next { current = next }
    }
}

/// Events an `IOSEventPump` treats as terminal teardown.
public protocol IOSPumpEvent {
    var isDestroy: Bool { get }
}

/// Single-threaded reentrant event queue for `RuneIOSView` (`EventPump`).
///
/// When an app callback (`onReady`, focus loss, touch handler, or a synchronous UIKit hook)
/// re-enters the view's dispatch while an outer event is running, the nested event is queued
/// FIFO and drained by the active outer call once the current event finishes, instead of
/// re-entering half-applied state or silently dropping teardown or detach events. Events
/// arriving after a destroy event has been accepted (or queued) are dropped.
public final class IOSEventPump<Event: IOSPumpEvent> {
    private var active = false
    private var destroyed = false
    private var destroyQueued = false
    private var deferred: [Event] = []

    public init() {}

    /// `true` once a destroy event has run.
    public var isDestroyed: Bool { destroyed }

    /// Dispatches `event` immediately if idle, or defers it to the active outer dispatch when
    /// called reentrantly.
    public func dispatch(_ event: Event, _ handle: (Event) -> Void) {
        dispatchHandled(event) { handle($0); return true }
    }

    /// A rejected destroy has not torn down the host. Let the next safe
    /// callback retry it rather than permanently latching a failed delivery.
    public func dispatchHandled(_ event: Event, _ handle: (Event) -> Bool) {
        guard !destroyed && !destroyQueued else { return }
        if active {
            if event.isDestroy { destroyQueued = true }
            deferred.append(event)
            return
        }
        active = true
        defer { active = false }
        run(event, handle)
        drain(handle)
    }

    /// UIKit can detach or release a surface during a synchronous geometry
    /// query. Finish the read before replaying callbacks, even if it throws.
    public func guardRead<Value>(_ read: () throws -> Value, drain handle: (Event) -> Void) rethrows -> Value? {
        guard !active, !destroyed, !destroyQueued else { return nil }
        active = true
        defer {
            drain { handle($0); return true }
            active = false
        }
        return try read()
    }

    private func run(_ event: Event, _ handle: (Event) -> Bool) {
        guard !destroyed else { return }
        if event.isDestroy {
            destroyed = true
            destroyQueued = false
        }
        if !handle(event) && event.isDestroy { destroyed = false }
    }

    private func drain(_ handle: (Event) -> Bool) {
        var index = 0
        while index < deferred.count {
            let next = deferred[index]
            index += 1
            run(next, handle)
        }
        deferred.removeAll(keepingCapacity: true)
    }
}
