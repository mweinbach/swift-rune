import Foundation
#if os(Android)
import Android
#endif

/// Counts a run of presses on a single element path (`crates/rune/src/runtime/input/press_run.rs`),
/// mirroring AppKit's `clickCount` across primary clicks, double-press pairing, and text selection.
public struct PressRun: Sendable {
    /// Maximum per-axis travel (points) allowed between consecutive clicks in a run (`CLICK_SLOP`).
    public static let clickSlop: Float = 4.0

    public struct Last: Sendable, Equatable {
        public var path: String
        public var at: Double
        public var point: Vec2
        public var count: UInt32
        public var button: PointerButton = .primary
        public var touch = false
    }

    public private(set) var last: Last? = nil

    public init() {}

    /// `b` is within `clickSlop` of `a` on each axis.
    public static func withinSlop(_ a: Vec2, _ b: Vec2, touch: Bool = false) -> Bool {
        if touch { return hypot(b.x - a.x, b.y - a.y) <= 40 }
        return abs(b.x - a.x) <= clickSlop && abs(b.y - a.y) <= clickSlop
    }

    /// Drift during a single press is separate from multi-click spacing.
    /// Touch uses the scroll gesture's radial threshold on every platform.
    public static func withinDragSlop(_ a: Vec2, _ b: Vec2, touch: Bool, clickSlop: Float? = nil) -> Bool {
        if touch { return hypot(b.x - a.x, b.y - a.y) <= Slice2ScrollConstants.touchSlop }
        let limit = clickSlop ?? Self.clickSlop
        return abs(b.x - a.x) <= limit && abs(b.y - a.y) <= limit
    }

    /// Whether a press at `point` and `now` follows a press at `was` and `then` within `interval` and slop.
    public static func follows(then: Double, was: Vec2, now: Double, point: Vec2, interval: Double, touch: Bool = false) -> Bool {
        (now - then) <= interval && withinSlop(was, point, touch: touch)
    }

    /// Counts a press on `path` at `now`: increments if it is the same path and follows the previous press,
    /// otherwise resets the run to 1.
    @discardableResult
    public mutating func press(path: String, at now: Double, point: Vec2, interval: Double,
                               touch: Bool = false, button: PointerButton = .primary) -> UInt32 {
        if var cur = last,
           cur.path == path, cur.touch == touch, cur.button == button,
           Self.follows(then: cur.at, was: cur.point, now: now, point: point, interval: interval, touch: touch) {
            cur.at = now
            cur.point = point
            cur.count &+= 1
            last = cur
            return cur.count
        }
        last = Last(path: path, at: now, point: point, count: 1, button: button, touch: touch)
        return 1
    }

    /// Ends the current run of clicks (on drag, secondary/other button, cancel, blur, or key reset).
    public mutating func clear() {
        last = nil
    }

    /// Ends the run unless its last press was on `path`.
    public mutating func keepOn(_ path: String?) {
        if let cur = last, cur.path != path {
            last = nil
        }
    }
}

/// First click of a potential `onDoubleClick` (`on_double_press`) pair (`capture::FirstClick`).
internal struct FirstDoubleClick: Sendable {
    var path: String
    var at: Double
    var point: Vec2
    var touch = false
}

/// Held state for a secondary gesture (`capture::Secondary`).
internal enum SecondaryCapture: Equatable {
    case up
    case held(path: String, link: Int?, left: Bool, touch: Bool = false)
    case dismissed
    indirect case dismissRepost(modal: String, outer: String?, down: Vec2)

    var isHeld: Bool {
        if case .held = self { return true }
        return false
    }
}

/// Consolidated runtime state for Slice 4 input state machines so `Runtime.swift` stores a single field.
internal struct RuntimeInputMachines {
    var pressClicks = PressRun()
    var firstDoubleClick: FirstDoubleClick? = nil
    var currentDoubleClickPair: (downAt: Double, downPoint: Vec2, isSecond: Bool, moved: Bool, left: Bool)? = nil
    var keyReleases = KeyReleases()
    var physicalLogicalKeys: [PhysicalKeyCode: Key] = [:]
    var activePhysicalKey: PhysicalKeyCode? = nil
    /// `Tx.keyInferred()` for the modifier release being routed (`e410b2f23`).
    var activeKeyInferred: Bool = false
    /// Host-reported lock / AltGr / Hyper / XKB Meta flags (`Tx.keyModifierState()`, `39ebfbf6f`).
    var keyModifierState = KeyModifierState()
    var modifierKeys = ModifierKeysState()
    var focusMachine = FocusMachine()
    var appIme = AppImeState()
    var appImeOwner: String?
    var appImeCursors: (generation: UInt64, indices: [Int])?
    var compositionGeneration: UInt64 = 0
    var fieldTap = false
    var hostIme = HostIme()
    var pressedWindowPoint: Vec2? = nil
    var pressedClickSlop: Float?
    var pressedTouch = false

    func insideHeldSlop(_ a: Vec2, _ b: Vec2) -> Bool {
        PressRun.withinDragSlop(a, b, touch: pressedTouch, clickSlop: pressedClickSlop)
    }
    var pressedStillInside: Bool = true
    var pressedLeft: Bool = false
    var pressedButton: PointerButton = .primary
    // A handoff from a native window can produce both hide and blur. Send
    // one physical loss edge unless later keyboard input rearms it.
    var keysLostLatched = false
    var pendingKeysLost = false
    var pendingKeysLostComposition = false
    var pendingKeysLostPrefix = 0
    var pendingKeysLostTime: Double? = nil
    var hasPendingKeyLoss: Bool { pendingKeysLost || pendingKeysLostComposition }

    var hasHeldPhysicalKeys: Bool {
        modifierKeys.heldMask != 0 || keyReleases.heldCount > 0 || !physicalLogicalKeys.isEmpty
    }
    var secondaryCapture: SecondaryCapture = .up
    var controlClick: ControlClickRoute = .ordinary
    var events: [String] = []
    var recordEvents: Bool = true
    var traceChannelsActive: Bool = false
    var osDragSupported: Bool = true
    var currentMods: Mods = .none
    var wheelLock = WheelLock()
    var inputScroll: [String: Float] = [:]
    var nextDragOutId: UInt64 = 1
    /// Delayed `onHoverChange` reports the hover-delay machine has delivered (`Effect::Report`).
    var hoverDelayReports: UInt64 = 0
    var dragEndSink = DragEndSink()
}

/// Thread-safe queue of completed outbound OS drag outcomes delivered by the platform host
/// and drained on the next runtime frame (`crates/rune/src/runtime/drag_out_host.rs`).
public final class DragEndSink: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [(path: String?, outcome: DragOutcome)] = []

    public init() {}

    /// Enqueue a completed outbound drag outcome for the active or named drag path.
    public func push(path: String? = nil, _ outcome: DragOutcome) {
        lock.lock()
        pending.append((path: path, outcome: outcome))
        lock.unlock()
    }

    /// Whether no pending drag-end events are queued.
    public var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return pending.isEmpty
    }

    internal func drain() -> [(path: String?, outcome: DragOutcome)] {
        lock.lock()
        defer { lock.unlock() }
        let items = pending
        pending.removeAll(keepingCapacity: true)
        return items
    }
}
