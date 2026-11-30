import Foundation
import RuneMotion
#if os(macOS)
import CoreGraphics
#endif

// MARK: - Programmatic Pointer Mode (`crates/rune/src/input/pointer_input.rs`, `runtime/input/pointer_lock.rs`, `window/pointer_lock.rs`)

/// How a window constrains the OS pointer (`rune::PointerGrab`, `#2924`).
public enum PointerGrab: Sendable, Equatable, Hashable {
    /// The pointer moves freely across the screen.
    case none
    /// The pointer stays inside the window's client area while keeping normal element hit-testing
    /// and handlers alongside raw motion/button streams. Unsupported on macOS (reports `.none`).
    case confined
    /// The pointer is locked for relative mouse-look; cursor motion arrives as raw logical-point
    /// deltas (`Tx.takeRawPointerMotion()`) and mouse button presses are diverted from elements
    /// into `Tx.takeRawPointerButtons()`. Falls back to `.confined` where unsupported (e.g. X11).
    case locked
}

/// Per-window programmatic pointer grab and cursor visibility mode (`rune::PointerMode`, `#2924`).
public struct PointerMode: Sendable, Equatable, Hashable {
    /// How the window constrains the OS pointer.
    public var grab: PointerGrab
    /// Whether the window hides the OS cursor while focused.
    public var hidden: Bool

    /// Free, visible pointer (`.none`, `hidden: false`).
    public static let free = PointerMode(grab: .none, hidden: false)

    public init(grab: PointerGrab = .none, hidden: Bool = false) {
        self.grab = grab
        self.hidden = hidden
    }

    /// Free pointer with a hidden cursor (`.none`, `hidden: true`).
    public static func hidden() -> PointerMode {
        PointerMode(grab: .none, hidden: true)
    }

    /// Confined pointer with a visible cursor (`.confined`, `hidden: false`).
    public static func confined() -> PointerMode {
        PointerMode(grab: .confined, hidden: false)
    }

    /// Locked pointer with a hidden cursor (`.locked`, `hidden: true`).
    public static func locked() -> PointerMode {
        PointerMode(grab: .locked, hidden: true)
    }

    /// Returns a copy with `grab` set.
    public func withGrab(_ grab: PointerGrab) -> PointerMode {
        var copy = self
        copy.grab = grab
        return copy
    }

    /// Returns a copy with `hidden` set.
    public func withHidden(_ hidden: Bool) -> PointerMode {
        var copy = self
        copy.hidden = hidden
        return copy
    }

    /// Whether the pointer is grabbed or hidden (not free).
    public var isTaken: Bool {
        grab != .none || hidden
    }

    /// Compact 3-bit encoding for memo environment hashes (`0...5`).
    internal var encodedUInt8: UInt8 {
        let g: UInt8
        switch grab {
        case .none: g = 0
        case .confined: g = 1
        case .locked: g = 2
        }
        return g | (hidden ? 4 : 0)
    }
}

/// A mouse button press or release recorded while programmatic pointer mode is active (`rune::PointerButtonEvent`, `#2924`).
public struct PointerButtonEvent: Sendable, Equatable, Hashable {
    /// Which mouse button changed state.
    public var button: PointerButton
    /// `true` on press (down), `false` on release (up).
    public var pressed: Bool

    public init(button: PointerButton, pressed: Bool) {
        self.button = button
        self.pressed = pressed
    }

    /// Creates a button-down event (`pressed: true`).
    public static func down(_ button: PointerButton) -> PointerButtonEvent {
        PointerButtonEvent(button: button, pressed: true)
    }

    /// Creates a button-up event (`pressed: false`).
    public static func up(_ button: PointerButton) -> PointerButtonEvent {
        PointerButtonEvent(button: button, pressed: false)
    }
}

/// Host grant policy for pointer lock and programmatic pointer mode (`runtime/input/pointer_lock.rs::LockPolicy`).
public enum PointerLockPolicy: Sendable, Equatable {
    /// Host does not support pointer lock (iOS, Android, native overlays, embedded).
    case unsupported
    /// Desktop / headless host: declarative primary press locks immediately; programmatic mode awaits host confirmation.
    case immediate
    /// Browser host (W3C Pointer Lock API): declarative press enters `.pending`; programmatic mode stays `.free`.
    case async

    public static var defaultForTarget: PointerLockPolicy {
        #if os(iOS) || os(Android)
        return .unsupported
        #elseif os(WASI)
        return .async
        #else
        return .immediate
        #endif
    }
}

/// Phase of programmatic per-window pointer mode (`ProgrammaticState`).
public enum ProgrammaticPointerState: Sendable, Equatable {
    /// App asks for a free, visible pointer (`PointerMode.free`).
    case free
    /// App asks for a non-free mode, suspended while unfocused; automatically re-acquires on focus return.
    case suspended(requested: PointerMode)
    /// App asks for a non-free mode while focused; `applied` is last confirmed by the desktop host.
    case active(requested: PointerMode, applied: PointerMode)

    public var requested: PointerMode {
        switch self {
        case .free:
            return .free
        case .suspended(let requested), .active(let requested, _):
            return requested
        }
    }

    public var applied: PointerMode {
        switch self {
        case .active(_, let applied):
            return applied
        case .free, .suspended:
            return .free
        }
    }
}

/// Inputs that advance `ProgrammaticPointerState`.
public enum ProgrammaticPointerEvent: Sendable, Equatable {
    case set(mode: PointerMode, focused: Bool, supported: Bool)
    case focus(focused: Bool, supported: Bool)
    case applied(PointerMode)
    case unsupported
}

/// Side effect owed by `stepProgrammaticPointerMode`.
public enum ProgrammaticPointerEffect: Sendable, Equatable {
    case sync
}

/// Pure state transition for programmatic per-window pointer mode (`step_programmatic`).
public func stepProgrammaticPointerMode(
    state: inout ProgrammaticPointerState,
    event: ProgrammaticPointerEvent
) -> [ProgrammaticPointerEffect] {
    switch event {
    case .unsupported:
        let wasActive: Bool
        if case .active = state { wasActive = true } else { wasActive = false }
        state = .free
        return wasActive ? [.sync] : []

    case .set(let mode, let focused, let supported):
        if !supported {
            state = .free
            return []
        }
        if !mode.isTaken {
            let wasActive: Bool
            if case .active = state { wasActive = true } else { wasActive = false }
            state = .free
            return wasActive ? [.sync] : []
        }
        switch (state, focused) {
        case (.free, false):
            state = .suspended(requested: mode)
            return []
        case (.free, true):
            state = .active(requested: mode, applied: .free)
            return [.sync]
        case (.suspended(let requested), false) where requested == mode:
            return []
        case (.suspended, false):
            state = .suspended(requested: mode)
            return []
        case (.suspended, true):
            state = .active(requested: mode, applied: .free)
            return [.sync]
        case (.active(let requested, _), true) where requested == mode:
            return []
        case (.active(_, let applied), true):
            state = .active(requested: mode, applied: applied)
            return [.sync]
        case (.active, false):
            state = .suspended(requested: mode)
            return [.sync]
        }

    case .focus(let focused, let supported):
        if !supported {
            let wasActive: Bool
            if case .active = state { wasActive = true } else { wasActive = false }
            state = .free
            return wasActive ? [.sync] : []
        }
        switch (state, focused) {
        case (.suspended(let requested), true):
            state = .active(requested: requested, applied: .free)
            return [.sync]
        case (.active(let requested, _), false):
            state = .suspended(requested: requested)
            return [.sync]
        default:
            return []
        }

    case .applied(let applied):
        if case .active(let requested, _) = state {
            state = .active(requested: requested, applied: applied)
        }
        return []
    }
}

/// Unified effective grab and active programmatic mode handed to desktop window hosts (`PointerDesire`).
public struct PointerDesire: Sendable, Equatable {
    public var grab: PointerGrab
    public var programmatic: PointerMode?

    public init(grab: PointerGrab, programmatic: PointerMode?) {
        self.grab = grab
        self.programmatic = programmatic
    }
}

/// OS cursor grab target mirroring `winit::window::CursorGrabMode`.
public enum CursorGrabTarget: Sendable, Equatable {
    case none
    case confined
    case locked
}

/// Combined errors when `PointerGrab.locked` fails both `.locked` and `.confined` fallback.
public struct PointerGrabError<E: Error>: Error {
    public var locked: E
    public var confined: E

    public init(locked: E, confined: E) {
        self.locked = locked
        self.confined = confined
    }
}
extension PointerGrabError: Equatable where E: Equatable {}
extension PointerGrabError: Sendable where E: Sendable {}

/// Per-window OS grab cache (`window/pointer_lock.rs::WindowPointerGrab`).
public struct WindowPointerGrab: Sendable, Equatable {
    public private(set) var target: PointerGrab = .none
    public private(set) var actual: PointerGrab = .none

    public init() {}

    /// Applies `target` through `setGrab` with platform fallback semantics:
    /// - `.locked`: tries `.locked`, falls back to `.confined`, returns `.failure(PointerGrabError)` if both fail.
    /// - `.confined`: tries `.confined` only (never upgrades to `.locked`), returns `.success(.none)` if unsupported (e.g. macOS).
    /// - `.none`: calls `.none`, ignoring errors.
    public static func applyGrabMode<E: Error>(
        _ target: PointerGrab,
        setGrab: (CursorGrabTarget) -> Result<Void, E>
    ) -> Result<PointerGrab, PointerGrabError<E>> {
        switch target {
        case .locked:
            switch setGrab(.locked) {
            case .success:
                return .success(.locked)
            case .failure(let lockedErr):
                switch setGrab(.confined) {
                case .success:
                    return .success(.confined)
                case .failure(let confinedErr):
                    return .failure(PointerGrabError(locked: lockedErr, confined: confinedErr))
                }
            }
        case .confined:
            switch setGrab(.confined) {
            case .success:
                return .success(.confined)
            case .failure:
                return .success(.none)
            }
        case .none:
            _ = setGrab(.none)
            return .success(.none)
        }
    }

    /// Resolves window cursor accounting for pointer lock / hidden programmatic mode and window focus.
    public static func resolveCursor(_ cursor: Cursor, hideCursor: Bool, focused: Bool) -> Cursor {
        if hideCursor && focused {
            return .hidden
        }
        if cursor == .hidden && !focused {
            return .default
        }
        return cursor
    }

    /// Scales raw OS motion deltas into logical points.
    public static func scaleMotion(
        dx: Double,
        dy: Double,
        scaleFactor: Double,
        isLogicalPoints: Bool
    ) -> Vec2 {
        let div = isLogicalPoints ? 1.0 : max(scaleFactor, Double.leastNonzeroMagnitude)
        return Vec2(Float(dx / div), Float(dy / div))
    }

    /// Synchronizes `runtime`'s unified pointer grab/mode state with the window's `setGrab` seam.
    @discardableResult
    public mutating func sync<S, E: Error>(
        runtime: Runtime<S>,
        focused: Bool,
        setGrab: (CursorGrabTarget) -> Result<Void, E>
    ) -> PointerGrabError<E>? {
        runtime.syncPointerFocus(focused)
        let desire = runtime.pointerGrabDesire(focused: focused)
        var lockedFailure: PointerGrabError<E>? = nil
        if desire.grab != target {
            switch Self.applyGrabMode(desire.grab, setGrab: setGrab) {
            case .success(let actualGrab):
                target = desire.grab
                actual = actualGrab
            case .failure(let errs):
                target = desire.grab
                actual = .none
                lockedFailure = errs
            }
        }
        if let req = desire.programmatic {
            let appliedGrab: PointerGrab = req.grab == .none ? .none : actual
            runtime.reportAppliedPointerMode(PointerMode(grab: appliedGrab, hidden: req.hidden))
        } else {
            runtime.reportAppliedPointerMode(.free)
        }
        return lockedFailure
    }
}

/// Shared raw pointer input buffer drained by `Tx.takeRawPointerMotion()` / `Tx.takeRawPointerButtons()`.
internal final class RawPointerInputBuffer: @unchecked Sendable {
    var motion: Vec2 = .zero
    var buttons: [PointerButtonEvent] = []

    var isEmpty: Bool {
        motion == .zero && buttons.isEmpty
    }

    func pushMotion(dx: Float, dy: Float) {
        motion = Vec2(motion.x + dx, motion.y + dy)
    }

    func pushButton(_ button: PointerButton, pressed: Bool) {
        buttons.append(PointerButtonEvent(button: button, pressed: pressed))
    }

    func takeMotion() -> Vec2 {
        let out = motion
        motion = .zero
        return out
    }

    func takeButtons() -> [PointerButtonEvent] {
        let out = buttons
        buttons.removeAll(keepingCapacity: true)
        return out
    }
}

#if os(macOS)
internal enum MacOSPointerGrabError: Error, Sendable, Equatable {
    case unsupported
    case cgError(Int32)
}

internal enum MacOSPointerGrab {
    /// Applies a `CursorGrabTarget` on macOS: `.locked` disassociates mouse and cursor position,
    /// `.confined` returns `.unsupported` (reported as `PointerGrab.none`), `.none` re-associates.
    static func apply(_ target: CursorGrabTarget) -> Result<Void, MacOSPointerGrabError> {
        switch target {
        case .locked:
            let err = CGAssociateMouseAndMouseCursorPosition(boolean_t(0))
            return err == .success ? .success(()) : .failure(.cgError(err.rawValue))
        case .confined:
            return .failure(.unsupported)
        case .none:
            _ = CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
            return .success(())
        }
    }
}
#endif
