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
    case contentSizeCategoryChanged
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
    public static let contentSizeCategoryChanged = "UIContentSizeCategoryDidChangeNotification"

    /// All UIKit notification names observed by a live `RuneIOSView`, paired with their action.
    public static let observedNotifications: [(name: String, kind: IOSLifecycleNotification)] = [
        (willResignActive, .willResignActive),
        (didBecomeActive, .didBecomeActive),
        (didEnterBackground, .didEnterBackground),
        (willEnterForeground, .willEnterForeground),
        (willTerminate, .willTerminate),
        (didReceiveMemoryWarning, .didReceiveMemoryWarning),
        (reduceMotionChanged, .reduceMotionChanged),
        (contentSizeCategoryChanged, .contentSizeCategoryChanged),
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
        if destroyed || destroyQueued { return }
        if active {
            if event.isDestroy { destroyQueued = true }
            deferred.append(event)
            return
        }
        active = true
        defer {
            active = false
            // Swift has no unwinding; this mirrors `ActiveGuard` clearing leftovers.
            if !deferred.isEmpty {
                deferred.removeAll()
                destroyQueued = false
            }
        }
        func run(_ ev: Event) {
            if destroyed { return }
            if ev.isDestroy {
                destroyed = true
                destroyQueued = false
            }
            handle(ev)
        }
        run(event)
        while !deferred.isEmpty {
            run(deferred.removeFirst())
        }
    }
}
