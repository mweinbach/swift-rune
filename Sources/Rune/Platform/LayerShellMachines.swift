import Foundation

// =============================================================================
// Wayland `zwlr_layer_shell_v1` State Machines
// (`platform/layer_shell_machine.rs` & `platform/layer_shell_machine/*.rs`)
// =============================================================================

/// Pure cross-platform `zwlr_layer_shell_v1` surface lifecycle, input, IME,
/// activation, frame-callback, output tracking, and connection machines.
public enum LayerShellExclusiveZone {
    /// Returns `-1` for `.fullDisplay` overlays so they cover bars/panels,
    /// and `0` for all other placements (`ExclusiveZone::Auto`).
    public static func value(for placement: OverlayPlacement?) -> Int32 {
        ExclusiveZone.auto.resolve(placement)
    }

    /// Resolves an explicit `ExclusiveZone` policy for `placement` (`ExclusiveZone::resolve`, `ae992b12f`).
    public static func value(for placement: OverlayPlacement?, zone: ExclusiveZone) -> Int32 {
        zone.resolve(placement)
    }
}

// MARK: - Layer-Shell Readiness with Close-Sync Output-Unplug Detection

public enum LayerShellCloseKind: Sendable, Equatable, Hashable {
    /// Compositor closed the surface while its output stayed, or display connection failed.
    case closed
    /// The `wl_output` the surface belonged to was removed (`wl_registry.global_remove`).
    case outputGone
}

public enum LayerShellLifecycleEvent: Sendable, Equatable {
    case configure(width: UInt32, height: UInt32)
    /// The buffer scale it prefers: fractional when `wp_fractional_scale_v1` + `wp_viewporter`
    /// are active, otherwise whole integer (`ae6e40434`).
    case scale(LayerShellSurfaceScale)
    case closed
    case closeSyncDone
    case outputRemoved
    case connectionFailed
}

public enum LayerShellLifecycleEffect: Sendable, Equatable {
    /// Send a `wl_display.sync` callback to distinguish output removal from compositor close.
    case sendCloseSync
}

/// Tracks the post-close `wl_display.sync` callback across a single dispatch turn so a
/// `wl_callback.done` arriving in the same read as `wl_registry.global_remove` defers
/// `closeSyncDone` until after `reconcileOutput` (`platform/layer_shell.rs::CloseSyncState`, `e2ea98996`).
public enum LayerShellCloseSyncState: Sendable, Equatable {
    case idle
    case pending(callbackId: UInt64)
    case answered
}

/// Bounded `(wl_output protocolId, globalName)` history for outputs released on `GlobalRemove`
/// while a sibling layer surface's queue still holds `wl_surface.enter` / `wl_surface.leave`
/// (`platform/layer_shell/globals.rs::ReleasedOutputs`, `e2ea98996`).
public final class LayerShellReleasedOutputs: @unchecked Sendable {
    public static let maxEntries: Int = 16

    private let lock = NSLock()
    private var ring: [(protoId: UInt32, name: UInt32)] = []

    public init() {}

    public func note(protoId: UInt32, name: UInt32) {
        lock.withLock {
            ring.removeAll { $0.protoId == protoId }
            if ring.count >= Self.maxEntries {
                ring.removeFirst()
            }
            ring.append((protoId, name))
        }
    }

    public func forget(protoId: UInt32) {
        lock.withLock {
            ring.removeAll { $0.protoId == protoId }
        }
    }

    public func lookup(protoId: UInt32) -> UInt32? {
        lock.withLock {
            ring.reversed().first { $0.protoId == protoId }?.name
        }
    }
}

/// Models Wayland `GlobalsState`/`SharedGlobals` output binding and release tracking
/// (`platform/layer_shell/globals.rs`, `r574`).
///
/// Binding a replacement `wl_output` that reuses a deleted client `protocol_id` deliberately
/// retains the prior `(protoId, oldName)` entry in `releasedOutputs` so peer layer surfaces
/// draining buffered pre-release `enter`/`leave`/`closed` events still resolve the old output.
public final class LayerShellOutputRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var boundOutputs: [UInt32: UInt32] = [:] // globalName -> protoId
    public let releasedOutputs: LayerShellReleasedOutputs

    public init(releasedOutputs: LayerShellReleasedOutputs = LayerShellReleasedOutputs()) {
        self.releasedOutputs = releasedOutputs
    }

    /// Binds `globalName` onto `protoId` without forgetting prior released entries for `protoId`.
    public func bind(globalName: UInt32, protoId: UInt32) {
        lock.withLock {
            boundOutputs[globalName] = protoId
        }
    }

    /// Removes `globalName` on `wl_registry.global_remove` and records `(protoId, globalName)`.
    @discardableResult
    public func globalRemove(globalName: UInt32) -> UInt32? {
        let protoId: UInt32? = lock.withLock {
            boundOutputs.removeValue(forKey: globalName)
        }
        if let protoId {
            releasedOutputs.note(protoId: protoId, name: globalName)
        }
        return protoId
    }

    /// Returns the currently bound protocol ID for `globalName`, if live.
    public func protocolId(for globalName: UInt32) -> UInt32? {
        lock.withLock { boundOutputs[globalName] }
    }
}

public enum LayerShellLifecycleState: Sendable, Equatable {
    case configuring(scale: LayerShellSurfaceScale?)
    case ready(width: UInt32?, height: UInt32?, scale: LayerShellSurfaceScale?)
    case closing
    case ended(LayerShellCloseKind)

    public static let initial: LayerShellLifecycleState = .configuring(scale: nil)

    public var isConfigured: Bool {
        switch self {
        case .ready, .ended: return true
        case .configuring, .closing: return false
        }
    }

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isClosing: Bool {
        if case .closing = self { return true }
        return false
    }

    public var isClosed: Bool {
        if case .ended = self { return true }
        return false
    }

    public var closeKind: LayerShellCloseKind? {
        if case .ended(let kind) = self { return kind }
        return nil
    }

    public var size: (UInt32, UInt32)? {
        if case .ready(let w?, let h?, _) = self { return (w, h) }
        return nil
    }

    public mutating func takeSize() -> (UInt32, UInt32)? {
        if case .ready(let w?, let h?, let scale) = self {
            self = .ready(width: nil, height: nil, scale: scale)
            return (w, h)
        }
        return nil
    }

    public mutating func takeScale() -> LayerShellSurfaceScale? {
        switch self {
        case .configuring(let s?):
            self = .configuring(scale: nil)
            return s
        case .ready(let w, let h, let s?):
            self = .ready(width: w, height: h, scale: nil)
            return s
        case .configuring(nil), .ready(_, _, nil), .closing, .ended:
            return nil
        }
    }
}

public enum LayerShellLifecycleMachine {
    /// Configure wait timeout (2 seconds) matching `platform/layer_shell.rs`.
    public static let configureTimeout: TimeInterval = 2.0

    public static func step(
        state: inout LayerShellLifecycleState,
        event: LayerShellLifecycleEvent
    ) -> Effects<LayerShellLifecycleEffect> {
        switch (state, event) {
        case (.ended, _):
            return .none
        case (_, .outputRemoved):
            state = .ended(.outputGone)
            return .none
        case (_, .connectionFailed):
            state = .ended(.closed)
            return .none
        case (.configuring, .closed), (.ready, .closed):
            state = .closing
            return .one(.sendCloseSync)
        case (.closing, .closeSyncDone):
            state = .ended(.closed)
            return .none
        case (.closing, .closed), (.closing, .configure), (.closing, .scale),
             (.configuring, .closeSyncDone), (.ready, .closeSyncDone):
            return .none
        case (.configuring(let scale), .configure(let w, let h)):
            state = .ready(width: w, height: h, scale: scale)
            return .none
        case (.ready(_, _, let scale), .configure(let w, let h)):
            state = .ready(width: w, height: h, scale: scale)
            return .none
        case (.configuring, .scale(let s)):
            state = .configuring(scale: s)
            return .none
        case (.ready(let w, let h, _), .scale(let s)):
            state = .ready(width: w, height: h, scale: s)
            return .none
        }
    }
}

// MARK: - Layer-Shell Keyboard Focus, Compose, Keymap & Policy

public enum LayerShellKeyboard {
    public static let maxKeymapBytes: UInt32 = 16 * 1024 * 1024

    public enum FocusState: Sendable, Equatable {
        case unfocused
        case focused
        /// `release_keys` blurred the overlay, compositor may never send `wl_keyboard.leave`.
        case released

        public var isFocused: Bool { self == .focused }
    }

    public enum FocusEvent: Sendable, Equatable {
        case enterOurs
        case enterOther
        case leaveOurs
        case keyboardGone
        case released
        case requested
    }

    public enum FocusEffect: Sendable, Equatable {
        case focus(Bool)
    }

    public struct ModState: Sendable, Equatable {
        public var depressed: UInt32
        public var latched: UInt32
        public var locked: UInt32
        public var group: UInt32

        public init(depressed: UInt32 = 0, latched: UInt32 = 0, locked: UInt32 = 0, group: UInt32 = 0) {
            self.depressed = depressed
            self.latched = latched
            self.locked = locked
            self.group = group
        }
    }

    public enum ComposeOutcome: Sendable, Equatable {
        case nothing
        case composing
        case composed(String?)
        case cancelled
    }

    public enum ComposeAction: Sendable, Equatable {
        case feed
        case resetAndBypass
        case bypass
    }

    /// Upstream `KeyPolicy` for `zwlr_layer_surface_v1` keyboard interactivity.
    public enum LayerKeyPolicy: Sendable, Equatable {
        case none
        case exclusive
        case onDemand

        public init(overlayPolicy: OverlayKeyPolicy) {
            switch overlayPolicy {
            case .none: self = .none
            case .nonActivating: self = .onDemand
            case .activating, .exclusive: self = .exclusive
            }
        }
    }

    public static func stepFocus(state: inout FocusState, event: FocusEvent) -> Effects<FocusEffect> {
        switch (state, event) {
        case (.unfocused, .enterOurs):
            state = .focused
            return .one(.focus(true))
        case (.focused, .enterOther), (.focused, .leaveOurs), (.focused, .keyboardGone):
            state = .unfocused
            return .one(.focus(false))
        case (.focused, .released):
            state = .released
            return .one(.focus(false))
        case (.released, .requested), (.released, .enterOurs):
            state = .focused
            return .one(.focus(true))
        case (.released, .enterOther), (.released, .leaveOurs), (.released, .keyboardGone):
            state = .unfocused
            return .none
        default:
            return .none
        }
    }

    public static func composeAction(pressed: Bool, isRepeat: Bool, mods: Mods) -> ComposeAction {
        if !pressed || isRepeat {
            return .bypass
        } else if mods.cmd || mods.ctrl || mods.logo {
            return .resetAndBypass
        } else {
            return .feed
        }
    }

    /// Resolves compose locale using POSIX precedence (`LC_ALL` > `LC_CTYPE` > `LANG` > `"C"`).
    public static func composeLocale(env: (String) -> String?) -> String {
        for key in ["LC_ALL", "LC_CTYPE", "LANG"] {
            if let value = env(key), !value.isEmpty, !value.utf8.contains(0) {
                return value
            }
        }
        return "C"
    }

    private static func isControlScalar(_ scalar: UnicodeScalar) -> Bool {
        scalar.value < 0x20 || (scalar.value >= 0x7F && scalar.value <= 0x9F)
    }

    private static func hasControlScalar(_ s: String) -> Bool {
        s.unicodeScalars.contains(where: isControlScalar)
    }

    /// Translates an XKB key press into Rune's logical `KeyEvent`.
    public static func keyEventFrom(
        named: Key?,
        utf32: UInt32,
        text: String,
        mods: Mods,
        usPhysicalChar: Character? = nil
    ) -> KeyEvent? {
        let key: Key
        if let named {
            key = named
        } else if mods.cmd {
            guard let scalar = UnicodeScalar(utf32), !isControlScalar(scalar) else { return nil }
            let ch = Character(scalar)
            if ch == " " {
                key = .text(" ")
            } else if !scalar.isASCII, let us = usPhysicalChar {
                key = .command(us)
            } else {
                let lower = String(ch).lowercased()
                key = .command(lower.first ?? ch)
            }
        } else {
            guard !text.isEmpty, !hasControlScalar(text) else { return nil }
            key = .text(text)
        }
        return KeyEvent(key: key, mods: mods)
    }

    /// Applies an XKB compose outcome to key translation.
    public static func keyEventWithCompose(
        compose: ComposeOutcome,
        named: Key?,
        utf32: UInt32,
        text: String,
        mods: Mods,
        usPhysicalChar: Character? = nil
    ) -> KeyEvent? {
        switch compose {
        case .nothing:
            return keyEventFrom(named: named, utf32: utf32, text: text, mods: mods, usPhysicalChar: usPhysicalChar)
        case .composing:
            return nil
        case .composed(let composed?):
            guard !composed.isEmpty, !hasControlScalar(composed) else { return nil }
            return KeyEvent(key: .text(composed), mods: mods)
        case .composed(nil):
            return nil
        case .cancelled:
            guard let named, named != .escape else { return nil }
            return KeyEvent(key: named, mods: mods)
        }
    }

    /// Computes physical key text for an XKB key event matching `window/keys.rs::pick_typed_text`.
    public static func physicalText(
        pressed: Bool,
        compose: ComposeOutcome,
        stateUtf8: String,
        symUtf8: String
    ) -> String? {
        guard pressed else { return nil }
        switch compose {
        case .composing, .cancelled:
            return nil
        case .composed(let composed):
            guard let composed, !composed.isEmpty else { return nil }
            return composed
        case .nothing:
            if !stateUtf8.isEmpty && !hasControlScalar(stateUtf8) {
                return stateUtf8
            }
            return symUtf8.isEmpty ? nil : symUtf8
        }
    }

    /// On-demand requires `zwlr_layer_surface_v1` v4; exclusive works on every version.
    public static func canRequestKeys(policy: LayerKeyPolicy, layerVersion: UInt32) -> Bool {
        switch policy {
        case .none: return false
        case .onDemand: return layerVersion >= 4
        case .exclusive: return true
        }
    }

    /// The `zwlr_layer_surface_v1` keyboard interactivity mode for `policy` on `layerVersion`
    /// (`layer_shell_machine/keyboard.rs::interactivity`, `83558a9fc`).
    ///
    /// - `.none` always uses `.none`.
    /// - `.onDemand` uses `.onDemand` on layer-shell v4+ even when `holdKeys` is false, because
    ///   `on_demand` does not steal focus on map: it lets the compositor grant keyboard focus when
    ///   the user clicks the surface. On v1-3, where `on_demand` does not exist, it stays `.none`.
    /// - `.exclusive` uses `.exclusive` only while `holdKeys` is true (on every layer-shell
    ///   version) and `.none` otherwise so showing alone never steals exclusive keyboard focus.
    public static func interactivity(
        policy: LayerKeyPolicy,
        layerVersion: UInt32,
        holdKeys: Bool
    ) -> KeyboardInteractivity {
        guard canRequestKeys(policy: policy, layerVersion: layerVersion) else {
            return .none
        }
        switch policy {
        case .none: return .none
        case .onDemand: return .onDemand
        case .exclusive: return holdKeys ? .exclusive : .none
        }
    }

    /// Whether `release_keys` has anything to drop: the policy must be requestable on the bound
    /// layer-shell version, so an on-demand surface on v1-3 never commits a spurious `None`
    /// (`layer_shell/surface.rs::release_keys`, `83558a9fc`).
    public static func canReleaseKeys(policy: LayerKeyPolicy, layerVersion: UInt32) -> Bool {
        canRequestKeys(policy: policy, layerVersion: layerVersion)
    }

    public static func supportsKeys(policy: LayerKeyPolicy, layerVersion: UInt32, hasSeat: Bool) -> Bool {
        canRequestKeys(policy: policy, layerVersion: layerVersion) && hasSeat
    }

    /// Converts a Wayland evdev wire key into XKB keycode space (`key + 8`), returning `nil`
    /// when `key > UInt32.max - 8` so overflowing keys are dropped instead of wrapping onto
    /// keycode `7` or trapping (`layer_shell_machine/keyboard.rs::xkb_keycode`, `5a3d1d898`).
    public static func xkbKeycode(for wireKey: UInt32) -> UInt32? {
        let (code, overflow) = wireKey.addingReportingOverflow(8)
        return overflow ? nil : code
    }

    /// Reads a `wl_keyboard.keymap` payload of `size` bytes, truncating at first NUL and validating UTF-8.
    public static func decodeKeymap(
        size: UInt32,
        readAt: (inout [UInt8], UInt64) -> Bool
    ) -> String? {
        guard size > 0, size <= maxKeymapBytes else { return nil }
        guard let count = Int(exactly: size) else { return nil }
        var buf = [UInt8](repeating: 0, count: count)
        guard readAt(&buf, 0) else { return nil }
        if let nul = buf.firstIndex(of: 0) {
            buf.removeSubrange(nul...)
        }
        guard !buf.isEmpty else { return nil }
        return String(bytes: buf, encoding: .utf8)
    }
}

// MARK: - Layer-Shell Held-Key Auto-Repeat

public enum LayerShellRepeat {
    public enum Policy: Sendable, Equatable {
        case `repeat`(delay: Double, interval: Double)
        case disabled

        /// 25 keys/s after 200 ms, matching winit until `wl_keyboard.repeat_info` arrives.
        public static let `default`: Policy = .repeat(delay: 0.200, interval: 0.040)

        public static func fromWayland(rate: Int32, delayMs: Int32) -> Policy {
            if rate <= 0 { return .disabled }
            let intervalNs = max(UInt64(1_000_000_000) / UInt64(rate), 1)
            let interval = Double(intervalNs) / 1_000_000_000.0
            let delay = Double(max(delayMs, 0)) / 1000.0
            return .repeat(delay: delay, interval: interval)
        }
    }

    public enum State: Sendable, Equatable {
        case idle(policy: Policy)
        case holding(delay: Double, interval: Double, key: UInt32, attempt: AttemptToken, due: Double)

        public static let initial: State = .idle(policy: .default)

        public var deadline: Double? {
            if case .holding(_, _, _, _, let due) = self { return due }
            return nil
        }

        public var attempt: AttemptToken? {
            if case .holding(_, _, _, let attempt, _) = self { return attempt }
            return nil
        }

        public var key: UInt32? {
            if case .holding(_, _, let key, _, _) = self { return key }
            return nil
        }
    }

    public enum Event: Sendable, Equatable {
        case repeatInfo(rate: Int32, delayMs: Int32)
        case press(key: UInt32, repeats: Bool, now: Double)
        case release(key: UInt32)
        case stop
        case keyboardGone
        case due(attempt: AttemptToken, now: Double)
    }

    public enum Effect: Sendable, Equatable {
        case `repeat`(key: UInt32)
        case wakeAt(Double)
    }

    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.idle, .repeatInfo(let rate, let delayMs)):
            state = .idle(policy: .fromWayland(rate: rate, delayMs: delayMs))
            return .none
        case (.holding(_, _, let key, let attempt, let due), .repeatInfo(let rate, let delayMs)):
            switch Policy.fromWayland(rate: rate, delayMs: delayMs) {
            case .disabled:
                state = .idle(policy: .disabled)
            case .repeat(let delay, let interval):
                state = .holding(delay: delay, interval: interval, key: key, attempt: attempt, due: due)
            }
            return .none
        case (_, .press(_, repeats: false, _)):
            return .none
        case (.idle(policy: .disabled), .press):
            return .none
        case (.idle(policy: .repeat(let delay, let interval)), .press(let key, repeats: true, let now)),
             (.holding(let delay, let interval, _, _, _), .press(let key, repeats: true, let now)):
            let attempt = seq.nextAttempt()
            let due = now + delay
            state = .holding(delay: delay, interval: interval, key: key, attempt: attempt, due: due)
            return .one(.wakeAt(due))
        case (.holding(let delay, let interval, let held, _, _), .release(let key)) where held == key:
            state = .idle(policy: .repeat(delay: delay, interval: interval))
            return .none
        case (.holding(let delay, let interval, _, _, _), .stop):
            state = .idle(policy: .repeat(delay: delay, interval: interval))
            return .none
        case (_, .keyboardGone):
            state = .initial
            return .none
        case (.holding(let delay, let interval, let key, let armed, let due), .due(let attempt, let now))
            where armed == attempt && now >= due:
            let nextAttempt = seq.nextAttempt()
            let nextDue = now + interval
            state = .holding(delay: delay, interval: interval, key: key, attempt: nextAttempt, due: nextDue)
            return .two(.repeat(key: key), .wakeAt(nextDue))
        default:
            return .none
        }
    }
}

// MARK: - Layer-Shell Pointer & Wheel Axis Accumulation (`pointer.rs`)

public enum LayerShellPointer {
    public static let wheelLinePoints: Float = 120.0
    public static let fingerPointsPerAxisUnit: Double = 120.0 / 10.0

    public enum Axis: Sendable, Equatable {
        case vertical
        case horizontal
    }

    public enum AxisSource: Sendable, Equatable {
        case wheel
        case finger
        case continuous
        case wheelTilt
    }

    public struct WheelInput: Sendable, Equatable {
        public var dx: Float
        public var dy: Float
        public var ticks: Float?
        public var mods: Mods
        public var phase: GesturePhase
        public var precise: Bool
        public var notch: Bool
        public var pinch: Bool

        public init(
            dx: Float,
            dy: Float,
            ticks: Float? = nil,
            mods: Mods = .none,
            phase: GesturePhase = .changed,
            precise: Bool = false,
            notch: Bool = false,
            pinch: Bool = true
        ) {
            self.dx = dx
            self.dy = dy
            self.ticks = ticks
            self.mods = mods
            self.phase = phase
            self.precise = precise
            self.notch = notch
            self.pinch = pinch
        }
    }

    public struct AxisAccum: Sendable, Equatable {
        public var absolute: Double = 0
        public var value120: Int32 = 0
        public var discrete: Int32 = 0
        public var stop: Bool = false

        public init() {}
        public var hasMotion: Bool { value120 != 0 || discrete != 0 || absolute != 0 }
    }

    public struct PendingFrame: Sendable, Equatable {
        public var horizontal = AxisAccum()
        public var vertical = AxisAccum()
        public var source: AxisSource?

        public init() {}
    }

    public enum State: Sendable, Equatable {
        case idle(pending: PendingFrame?)
        case active(pending: PendingFrame?)

        public static let initial: State = .idle(pending: nil)
    }

    public enum Event: Sendable, Equatable {
        case axis(axis: Axis, value: Double)
        case axisSource(AxisSource)
        case axisDiscrete(axis: Axis, discrete: Int32)
        case axisValue120(axis: Axis, value120: Int32)
        case axisStop(axis: Axis)
        case frame(mods: Mods, framed: Bool)
        case reset
    }

    public enum Effect: Sendable, Equatable {
        case wheel(WheelInput)
    }

    /// Rescales a non-precise wheel delta from `wheelLinePoints` to `wheelLine`.
    public static func applyWheelLine(_ wheel: WheelInput, wheelLine: Float?) -> WheelInput {
        var copy = wheel
        if !copy.precise, let line = wheelLine {
            if copy.dx != 0 { copy.dx = (copy.dx / wheelLinePoints) * line }
            if copy.dy != 0 { copy.dy = (copy.dy / wheelLinePoints) * line }
        }
        return copy
    }

    /// Maximum magnitude allowed for a sanitized Wayland wire coordinate or scroll delta
    /// (`layer_shell_machine/pointer.rs::CLEAN_WIRE_LIMIT`, `5a3d1d898`).
    public static let cleanWireLimit: Float = 1_000_000.0

    /// Sanitizes a Wayland wire `Double` (pointer surface coord, touch position, or axis delta)
    /// into a finite `Float` clamped to `[-cleanWireLimit, cleanWireLimit]`, mapping NaN and
    /// infinities to `0.0` (`layer_shell_machine/pointer.rs::clean_wire`, `5a3d1d898`).
    public static func cleanWire(_ value: Double) -> Float {
        guard value.isFinite else { return 0.0 }
        let clamped = min(max(value, -Double(cleanWireLimit)), Double(cleanWireLimit))
        return Float(clamped)
    }

    /// Maps Linux `input-event-codes.h` pointer button codes to `PointerButton?`.
    public static func buttonFromLinux(_ code: UInt32) -> PointerButton? {
        switch code {
        case 0x110: return .primary    // BTN_LEFT
        case 0x111: return .secondary  // BTN_RIGHT
        case 0x112: return .middle     // BTN_MIDDLE
        case 0x113, 0x116: return .back // BTN_SIDE | BTN_BACK
        case 0x114, 0x115: return .forward // BTN_EXTRA | BTN_FORWARD
        default: return nil
        }
    }

    private static func mutatePending(_ state: inout State, _ body: (inout PendingFrame) -> Void) {
        switch state {
        case .idle(let p):
            var frame = p ?? PendingFrame()
            body(&frame)
            state = .idle(pending: frame)
        case .active(let p):
            var frame = p ?? PendingFrame()
            body(&frame)
            state = .active(pending: frame)
        }
    }

    private static func takePending(_ state: inout State) -> (active: Bool, frame: PendingFrame?) {
        switch state {
        case .idle(let p):
            state = .idle(pending: nil)
            return (false, p)
        case .active(let p):
            state = .active(pending: nil)
            return (true, p)
        }
    }

    private static func saturatingAdd(_ a: Int32, _ b: Int32) -> Int32 {
        let (res, overflow) = a.addingReportingOverflow(b)
        if !overflow { return res }
        return b >= 0 ? Int32.max : Int32.min
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch event {
        case .reset:
            state = .idle(pending: nil)
            return .none
        case .axis(let axis, let value):
            // Sanitize per wire event so NaN, Inf, or 1e300 never reaches a WheelInput (`5a3d1d898`).
            let cleaned = Double(cleanWire(value))
            mutatePending(&state) { f in
                if axis == .horizontal { f.horizontal.absolute += cleaned }
                else { f.vertical.absolute += cleaned }
            }
            return .none
        case .axisSource(let source):
            mutatePending(&state) { $0.source = source }
            return .none
        case .axisDiscrete(let axis, let discrete):
            mutatePending(&state) { f in
                if axis == .horizontal { f.horizontal.discrete = saturatingAdd(f.horizontal.discrete, discrete) }
                else { f.vertical.discrete = saturatingAdd(f.vertical.discrete, discrete) }
            }
            return .none
        case .axisValue120(let axis, let value120):
            mutatePending(&state) { f in
                if axis == .horizontal { f.horizontal.value120 = saturatingAdd(f.horizontal.value120, value120) }
                else { f.vertical.value120 = saturatingAdd(f.vertical.value120, value120) }
            }
            return .none
        case .axisStop(let axis):
            mutatePending(&state) { f in
                if axis == .horizontal { f.horizontal.stop = true }
                else { f.vertical.stop = true }
            }
            return .none
        case .frame(let mods, let framed):
            let (active, maybeFrame) = takePending(&state)
            guard let frame = maybeFrame else { return .none }
            let h = frame.horizontal
            let v = frame.vertical
            let hasValue120 = h.value120 != 0 || v.value120 != 0
            let hasDiscrete = h.discrete != 0 || v.discrete != 0
            let anyStop = h.stop || v.stop
            let allMovingStopped = anyStop && (!h.hasMotion || h.stop) && (!v.hasMotion || v.stop)

            let rawDx: Float
            let rawDy: Float
            let rawTicks: Float?
            let precise: Bool
            let notch: Bool
            if hasValue120 {
                rawDx = -Float(h.value120) * (wheelLinePoints / 120.0)
                rawDy = -Float(v.value120) * (wheelLinePoints / 120.0)
                rawTicks = -Float(v.value120) / 120.0
                precise = false
                notch = (h.value120 % 120 == 0) && (v.value120 % 120 == 0)
            } else if hasDiscrete {
                rawDx = -Float(h.discrete) * wheelLinePoints
                rawDy = -Float(v.discrete) * wheelLinePoints
                rawTicks = -Float(v.discrete)
                precise = false
                notch = true
            } else {
                let gain: Double = (frame.source == .finger || frame.source == .continuous)
                    ? fingerPointsPerAxisUnit
                    : 1.0
                rawDx = Float(-h.absolute * gain)
                rawDy = Float(-v.absolute * gain)
                rawTicks = nil
                precise = true
                notch = false
            }

            let moved = rawDx != 0 || rawDy != 0
            if !moved && (!allMovingStopped || !active) {
                if allMovingStopped { state = .idle(pending: nil) }
                return .none
            }

            let phased = framed
                && !hasValue120
                && !hasDiscrete
                && frame.source != .wheel
                && frame.source != .wheelTilt

            let phase: GesturePhase
            if allMovingStopped {
                state = .idle(pending: nil)
                phase = .ended
            } else if !phased {
                state = .idle(pending: nil)
                phase = .changed
            } else if active {
                phase = .changed
            } else {
                state = .active(pending: nil)
                phase = .began
            }

            func clean(_ v: Float) -> Float { v == 0 ? 0 : v }
            // Shift turns unphased mouse-wheel frames horizontal; phased finger and continuous
            // scrolls keep their axes in `onWheel` (unhandled deltas still go through
            // `shiftScrollDelta`) (`0e519728c`).
            let shiftTurn = mods.shift && !mods.ctrl && rawDx == 0 && !phased
            let dx = shiftTurn ? clean(rawDy) : clean(rawDx)
            let dy = shiftTurn ? 0 : clean(rawDy)
            let ticks = shiftTurn ? nil : rawTicks.map(clean)

            return .one(.wheel(WheelInput(
                dx: dx,
                dy: dy,
                ticks: ticks,
                mods: mods,
                phase: phase,
                precise: precise,
                notch: notch,
                pinch: true
            )))
        }
    }
}

// MARK: - Layer-Shell `zwp_text_input_v3` IME State Machine (`text_input.rs`)

public enum LayerShellTextInput {
    public struct CursorRect: Sendable, Equatable, Hashable {
        public var x: Int32
        public var y: Int32
        public var width: Int32
        public var height: Int32

        public init(x: Int32, y: Int32, width: Int32, height: Int32) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public static func fromLogical(_ area: [Float]) -> CursorRect {
            guard area.count == 4 else { return CursorRect(x: 0, y: 0, width: 0, height: 0) }
            func r(_ v: Float) -> Int32 { v.isFinite ? Int32(v.rounded()) : 0 }
            func nonneg(_ v: Float) -> Int32 { v.isFinite ? Int32(max(v.rounded(), 0)) : 0 }
            return CursorRect(x: r(area[0]), y: r(area[1]), width: nonneg(area[2]), height: nonneg(area[3]))
        }
    }

    public struct ImeSyncStep: Sendable, Equatable {
        public var setAllowed: Bool?
        public var cancel: Bool
        public var setPurpose: ImePurpose?
        public var cursorArea: [Float]?

        public init(
            setAllowed: Bool? = nil,
            cancel: Bool = false,
            setPurpose: ImePurpose? = nil,
            cursorArea: [Float]? = nil
        ) {
            self.setAllowed = setAllowed
            self.cancel = cancel
            self.setPurpose = setPurpose
            self.cursorArea = cursorArea
        }
    }

    /// Ordered native window IME calls produced by `syncIme` for one `ImeSyncStep`
    /// (`input/host_events.rs::ImeOp`, `#2960`).
    public enum ImeOp: Sendable, Equatable {
        case cancel
        case setAllowed(Bool)
        case setPurpose(ImePurpose)
        case setCursorArea([Float])
    }

    /// Expands `step` into the host window IME calls to issue, given whether IME was already
    /// enabled before `step` (`input/host_events.rs::ime_ops`, `#2960`).
    ///
    /// Enabling from a disabled state skips a redundant `setAllowed(false)`, while resetting an
    /// already-enabled session (for example switching between editable fields) still toggles
    /// `false -> true` to drop any prior composition.
    public static func imeOps(wasEnabled: Bool, step: ImeSyncStep) -> [ImeOp] {
        var ops: [ImeOp] = []
        if step.cancel { ops.append(.cancel) }
        guard wasEnabled || step.setAllowed == true else { return ops }
        if let allowed = step.setAllowed {
            if !allowed || wasEnabled { ops.append(.setAllowed(false)) }
            if allowed {
                if let purpose = step.setPurpose { ops.append(.setPurpose(purpose)) }
                ops.append(.setAllowed(true))
            }
        } else if let purpose = step.setPurpose {
            ops.append(.setPurpose(purpose))
        }
        if let area = step.cursorArea { ops.append(.setCursorArea(area)) }
        return ops
    }

    /// Host-side IME sync state deduplicating enable/purpose/cursor updates across frames (`input/host_events.rs::ImeSync`, `#2942`).
    public struct HostImeSync: Sendable, Equatable {
        private var enabled: Bool = false
        private var sentArea: [Float]? = nil
        private var sentScale: Float? = nil
        /// Last IME purpose published to the host window, or `nil` when unknown after `clear()`.
        public private(set) var purpose: ImePurpose? = .normal

        public init() {}

        private var parked = false
        private var focusGeneration: UInt64?
        private var composing = false
        private var deadKeys = DeadKeyMachine()

        internal var deadKeyPending: Bool { deadKeys.state == .pending }

        @discardableResult
        internal mutating func stepDeadKey(_ event: DeadKeyEvent) -> Bool {
            deadKeys.step(event) == .swallowEscape
        }

        /// XKB dead-key symbols form disjoint ranges. Do not interpret
        /// ordinary dead-key releases as cancellation or text insertion.
        internal mutating func stepKeysym(_ symbol: UInt32, pressed: Bool, repeated: Bool) -> Bool {
            if symbol == 0xff1b {
                return stepDeadKey(pressed ? .escapePress(repeat: repeated) : .escapeRelease)
            }
            guard pressed else { return stepDeadKey(.otherRelease) }
            switch symbol {
            case 0xff20, 0xfe50...0xfe6f, 0xfe80...0xfe8c, 0xfe90...0xfe93:
                return stepDeadKey(.deadKeyPress)
            case 0xffe1...0xffee, 0xff7e, 0xff7f, 0xfe01...0xfe13:
                return stepDeadKey(.modifierPress)
            default: return stepDeadKey(.otherPress(repeat: repeated))
            }
        }

        /// Pending compose keys require cancellation even when no text
        /// context is attached. Keep that request separate from activation.
        internal mutating func sync<State>(
            _ runtime: Runtime<State>, area: [Float]?, focused: Bool, scale: Float,
            keepWarm: Bool = false, nativeComposeActive: Bool = false
        ) -> ImeSyncStep {
            let generation = runtime.keymapState.focusGeneration
            let moved = focusGeneration.map { $0 != generation } ?? false
            focusGeneration = generation
            let press = runtime.inputMachines.hostIme.deadKeyReset
            runtime.inputMachines.hostIme.deadKeyReset = false
            let cancelDeadKey = ((moved || press) && deadKeyPending)
                || ((moved || press || !focused) && nativeComposeActive)
            var reset = runtime.consumeImeReset()
            if moved {
                reset = reset || composing || runtime.inputMachines.hostIme.emptyPreedit
                runtime.inputMachines.hostIme.emptyPreedit = false
            }
            if moved || press { deadKeys.step(.reset) }
            var result = step(reset: reset, area: area, purpose: runtime.effectiveImePurpose,
                              secureFocus: runtime.hasSecureFocus, focused: focused, scale: scale,
                              keepWarm: keepWarm)
            if cancelDeadKey { result.cancel = true }
            if result.cancel || result.setAllowed != nil { runtime.inputMachines.hostIme.emptyPreedit = false }
            composing = enabled && runtime.hasActiveOrQueuedImeComposition()
            return result
        }
        public var isEnabled: Bool { enabled }
        public var isOsAssociated: Bool { enabled || parked }
        public var isParked: Bool { parked }

        /// Reserve an idle default input context after startup, without giving
        /// the OS a text target or accepting composition for the window.
        public mutating func parkFromDisabled() {
            if !isOsAssociated { parked = true }
        }

        /// A layout switch can detach an IME before the next Rune frame.
        public mutating func noteOsDetached() {
            if parked { parked = false }
        }

        public mutating func clear() {
            enabled = false
            parked = false
            focusGeneration = nil
            composing = false
            deadKeys.step(.reset)
            sentArea = nil
            sentScale = nil
            if purpose != .normal { purpose = nil }
        }

        public mutating func step(
            reset: Bool,
            area: [Float]?,
            purpose nextPurpose: ImePurpose = .normal,
            secureFocus: Bool,
            focused: Bool,
            scale: Float,
            keepWarm: Bool = false
        ) -> ImeSyncStep {
            let associated = isOsAssociated
            let allowed = area != nil && !secureFocus && focused
            let park = !allowed && keepWarm && !secureFocus && focused && associated
            let activeReset = reset && (enabled || (allowed && !associated))
            let changed = (activeReset && allowed) || (allowed || park) != associated
            let setAllowed: Bool? = changed ? allowed || park : nil
            let resetDeadKey = reset || enabled != allowed || changed || !focused
            let cancelDeadKey = resetDeadKey && deadKeyPending
            if resetDeadKey { deadKeys.step(.reset) }
            if activeReset || !allowed { composing = false }
            if enabled != allowed || changed {
                sentArea = nil
                sentScale = nil
            }
            enabled = allowed
            parked = park
            let setPurpose: ImePurpose?
            if allowed && purpose != nextPurpose {
                purpose = nextPurpose
                setPurpose = nextPurpose
            } else {
                setPurpose = nil
            }
            let cursorArea: [Float]?
            if enabled, let a = area, sentArea != a || sentScale != scale {
                sentArea = a
                sentScale = scale
                cursorArea = a
            } else {
                cursorArea = nil
            }
            return ImeSyncStep(setAllowed: setAllowed, cancel: activeReset || cancelDeadKey, setPurpose: setPurpose, cursorArea: cursorArea)
        }
    }

    public enum Desired: Sendable, Equatable {
        case disabled
        case enabled(cursorRect: CursorRect?)
    }

    public struct Preedit: Sendable, Equatable {
        public var text: String
        public var cursorBegin: Int?
        public var cursorEnd: Int?

        public init(text: String, cursor: (Int, Int)? = nil) {
            self.text = text
            self.cursorBegin = cursor?.0
            self.cursorEnd = cursor?.1
        }

        public var cursorRange: Range<Int>? {
            guard let b = cursorBegin, let e = cursorEnd else { return nil }
            return min(b, e)..<max(b, e)
        }
    }

    public enum State: Sendable, Equatable {
        case outside(desired: Desired, purpose: ImePurpose)
        case enteredDisabled(purpose: ImePurpose)
        case enteredEnabled(
            sentRect: CursorRect?,
            sentPurpose: ImePurpose,
            pendingPreedit: Preedit?,
            pendingCommit: String?,
            composing: Bool
        )

        public static let initial: State = .outside(desired: .disabled, purpose: .normal)
    }

    public enum Event: Sendable, Equatable {
        case enter(ours: Bool)
        case leave(ours: Bool)
        case preedit(text: String?, cursorBegin: Int32, cursorEnd: Int32)
        case commit(text: String?)
        case done
        case sync(ImeSyncStep)
        case drain
        case gone
    }

    public enum Effect: Sendable, Equatable {
        case enable
        case disable
        case setContentType(ImePurpose)
        case setCursorRectangle(CursorRect)
        case commit
        case ime(Ime)
        case resetCompose

        /// Backwards-compatible alias for `.setContentType(.normal)`.
        public static let setContentTypeNormal: Effect = .setContentType(.normal)
    }

    /// Maps `ImePurpose` to Wayland `zwp_text_input_v3.set_content_type` `(ContentHint, ContentPurpose)`.
    public static func waylandContentType(for purpose: ImePurpose) -> (hint: UInt32, purpose: UInt32) {
        switch purpose {
        case .normal: return (0, 0)
        case .password: return (0x40, 9)
        case .terminal: return (0, 12)
        }
    }

    /// Validates `zwp_text_input_v3.preedit_string` cursor UTF-8 byte offsets against char boundaries.
    public static func validatePreeditCursor(text: String, cursorBegin: Int32, cursorEnd: Int32) -> (Int, Int)? {
        guard !text.isEmpty, cursorBegin >= 0 else { return nil }
        let utf8 = text.utf8
        let begin = Int(cursorBegin)
        guard begin <= utf8.count, isCharBoundary(text, utf8Offset: begin) else { return nil }
        let end: Int
        if cursorEnd >= 0 {
            let candidate = Int(cursorEnd)
            if candidate <= utf8.count && isCharBoundary(text, utf8Offset: candidate) {
                end = candidate
            } else {
                end = begin
            }
        } else {
            end = begin
        }
        return (begin, end)
    }

    private static func isCharBoundary(_ text: String, utf8Offset: Int) -> Bool {
        let utf8 = text.utf8
        guard utf8Offset >= 0 && utf8Offset <= utf8.count else { return false }
        if utf8Offset == 0 || utf8Offset == utf8.count { return true }
        let idx = utf8.index(utf8.startIndex, offsetBy: utf8Offset)
        return idx.samePosition(in: text.unicodeScalars) != nil
    }

    private static func pushEnable(
        _ effects: inout Effects<Effect>,
        purpose: ImePurpose,
        rect: CursorRect?,
        emitIme: Bool
    ) {
        effects.push(.enable)
        effects.push(.setContentType(purpose))
        if let rect { effects.push(.setCursorRectangle(rect)) }
        effects.push(.commit)
        if emitIme { effects.push(.ime(.enabled)) }
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch event {
        case .enter(ours: true):
            let prev = state
            switch prev {
            case .outside(desired: .disabled, let purpose), .enteredDisabled(let purpose):
                state = .enteredDisabled(purpose: purpose)
                return .none
            case .outside(desired: .enabled(let rect), let purpose):
                state = .enteredEnabled(
                    sentRect: rect,
                    sentPurpose: purpose,
                    pendingPreedit: nil,
                    pendingCommit: nil,
                    composing: false
                )
                var effects = Effects<Effect>.none
                pushEnable(&effects, purpose: purpose, rect: rect, emitIme: true)
                return effects
            case .enteredEnabled(let sentRect, let sentPurpose, _, _, _):
                state = .enteredEnabled(
                    sentRect: sentRect,
                    sentPurpose: sentPurpose,
                    pendingPreedit: nil,
                    pendingCommit: nil,
                    composing: false
                )
                var effects = Effects<Effect>.none
                pushEnable(&effects, purpose: sentPurpose, rect: sentRect, emitIme: true)
                return effects
            }

        case .enter(ours: false), .leave(ours: true):
            let prev = state
            switch prev {
            case .outside:
                return .none
            case .enteredDisabled(let purpose):
                state = .outside(desired: .disabled, purpose: purpose)
                return .none
            case .enteredEnabled(let sentRect, let sentPurpose, _, _, _):
                state = .outside(desired: .enabled(cursorRect: sentRect), purpose: sentPurpose)
                var effects = Effects<Effect>.two(.disable, .commit)
                effects.push(.ime(.disabled))
                return effects
            }

        case .leave(ours: false):
            return .none

        case .preedit(let rawText, let cursorBegin, let cursorEnd):
            if case .enteredEnabled(let sentRect, let sentPurpose, _, let pendingCommit, let composing) = state {
                let text = rawText ?? ""
                let cursor = validatePreeditCursor(text: text, cursorBegin: cursorBegin, cursorEnd: cursorEnd)
                state = .enteredEnabled(
                    sentRect: sentRect,
                    sentPurpose: sentPurpose,
                    pendingPreedit: Preedit(text: text, cursor: cursor),
                    pendingCommit: pendingCommit,
                    composing: composing
                )
            }
            return .none

        case .commit(let rawText):
            if case .enteredEnabled(let sentRect, let sentPurpose, let pendingPreedit, _, let composing) = state {
                let filtered = rawText.flatMap { $0.isEmpty ? nil : $0 }
                state = .enteredEnabled(
                    sentRect: sentRect,
                    sentPurpose: sentPurpose,
                    pendingPreedit: pendingPreedit,
                    pendingCommit: filtered,
                    composing: composing
                )
            }
            return .none

        case .done:
            guard case .enteredEnabled(let sentRect, let sentPurpose, let rawPreedit, let commit, let wasComposing) = state else {
                return .none
            }
            let preedit = rawPreedit.flatMap { $0.text.isEmpty ? nil : $0 }
            let hadCommit = commit != nil
            var effects = Effects<Effect>.none
            if hadCommit || preedit != nil {
                effects.push(.resetCompose)
            }
            if let text = commit {
                effects.push(.ime(.commit(text)))
            }
            let nowComposing: Bool
            if let p = preedit {
                nowComposing = true
                effects.push(.ime(.preedit(ImePreedit(text: p.text, cursorUTF8: p.cursorRange))))
            } else {
                nowComposing = false
                if wasComposing && !hadCommit {
                    effects.push(.ime(.preedit(ImePreedit(text: "", cursorUTF8: nil))))
                }
            }
            state = .enteredEnabled(
                sentRect: sentRect,
                sentPurpose: sentPurpose,
                pendingPreedit: nil,
                pendingCommit: nil,
                composing: nowComposing
            )
            return effects

        case .sync(let sync):
            let rect = sync.cursorArea.map(CursorRect.fromLogical)
            // Compose runs independently of text_input_v3 focus. Cancel it
            // before mutating the wire state, even when the surface is outside.
            var effects = Effects<Effect>.none
            if sync.cancel { effects.push(.resetCompose) }
            switch state {
            case .outside(var desired, var purpose):
                if let p = sync.setPurpose { purpose = p }
                if sync.setAllowed == false {
                    desired = .disabled
                } else if sync.setAllowed == true {
                    desired = .enabled(cursorRect: rect)
                } else if case .enabled = desired, let r = rect {
                    desired = .enabled(cursorRect: r)
                }
                state = .outside(desired: desired, purpose: purpose)
                return effects

            case .enteredDisabled(var purpose):
                if let p = sync.setPurpose { purpose = p }
                if sync.setAllowed == true {
                    state = .enteredEnabled(
                        sentRect: rect,
                        sentPurpose: purpose,
                        pendingPreedit: nil,
                        pendingCommit: nil,
                        composing: false
                    )
                    pushEnable(&effects, purpose: purpose, rect: rect, emitIme: true)
                    return effects
                }
                state = .enteredDisabled(purpose: purpose)
                return effects

            case .enteredEnabled(let sentRect, let sentPurpose, let pendingPreedit, let pendingCommit, let composing):
                let nextPurpose = sync.setPurpose ?? sentPurpose
                if sync.setAllowed == false {
                    state = .enteredDisabled(purpose: nextPurpose)
                    effects.push(.disable)
                    effects.push(.commit)
                    effects.push(.ime(.disabled))
                    return effects
                } else if sync.setAllowed == true {
                    let nextRect = rect ?? sentRect
                    state = .enteredEnabled(
                        sentRect: nextRect,
                        sentPurpose: nextPurpose,
                        pendingPreedit: nil,
                        pendingCommit: nil,
                        composing: false
                    )
                    effects.push(.disable)
                    effects.push(.commit)
                    pushEnable(&effects, purpose: nextPurpose, rect: nextRect, emitIme: false)
                    return effects
                } else {
                    var updatedPurpose = sentPurpose
                    var updatedRect = sentRect
                    if nextPurpose != sentPurpose {
                        updatedPurpose = nextPurpose
                        effects.push(.setContentType(nextPurpose))
                    }
                    if let r = rect, sentRect != r {
                        updatedRect = r
                        effects.push(.setCursorRectangle(r))
                    }
                    if updatedPurpose != sentPurpose || updatedRect != sentRect {
                        effects.push(.commit)
                        state = .enteredEnabled(
                            sentRect: updatedRect,
                            sentPurpose: updatedPurpose,
                            pendingPreedit: pendingPreedit,
                            pendingCommit: pendingCommit,
                            composing: composing
                        )
                    }
                    return effects
                }
            }

        case .drain:
            switch state {
            case .outside(_, let purpose):
                state = .outside(desired: .disabled, purpose: purpose)
                return .none
            case .enteredDisabled:
                return .none
            case .enteredEnabled(_, let sentPurpose, _, _, _):
                state = .enteredDisabled(purpose: sentPurpose)
                return .two(.disable, .commit)
            }

        case .gone:
            state = .initial
            return .none
        }
    }
}

// MARK: - Layer-Shell Activation (`layer_shell_machine/activation.rs`)

public protocol LayerShellActivationWire {
    mutating func getActivationToken()
    mutating func setSerial(_ serial: UInt32)
    mutating func setSurface()
    mutating func commit()
    mutating func flushStart() -> LayerShellActivation.StartFlush
    mutating func destroyToken()
    mutating func destroyActivation()
    mutating func drainPending()
    mutating func flush()
}

public enum LayerShellActivation {
    public static let timeout: TimeInterval = 2.0

    public enum InputEvent: Sendable, Equatable {
        case pointerButton(serial: UInt32, inside: Bool, pressed: Bool)
        case key(serial: UInt32, focused: Bool, pressed: Bool)
        case keyboardEnter(serial: UInt32, ours: Bool)
        case touchDown(serial: UInt32, ours: Bool)
        case reset
    }

    public enum InputSerial: Sendable, Equatable {
        case none
        case recorded(UInt32)

        public mutating func step(_ event: InputEvent) {
            switch event {
            case .pointerButton(let serial, inside: true, pressed: true),
                 .key(let serial, focused: true, pressed: true),
                 .keyboardEnter(let serial, ours: true),
                 .touchDown(let serial, ours: true):
                self = .recorded(serial)
            case .reset:
                self = .none
            default:
                break
            }
        }

        public var value: UInt32? {
            if case .recorded(let s) = self { return s }
            return nil
        }
    }

    public enum StartFlush: Sendable, Equatable {
        case sent
        case fatal
    }

    public enum TokenPoll: Sendable, Equatable {
        case pending
        case done(String?)
    }

    public enum State: Sendable, Equatable {
        case pending(deadline: Double)
        case finished

        public var isPending: Bool {
            if case .pending = self { return true }
            return false
        }

        public var deadline: Double? {
            if case .pending(let d) = self { return d }
            return nil
        }
    }

    public enum Event: Sendable, Equatable {
        case done(String)
        case failed
        case tick(now: Double)
        case cancel
    }

    public enum Effect: Sendable, Equatable {
        case complete(String?)
    }

    public static func beginRequest<W: LayerShellActivationWire>(
        wire: inout W,
        serial: UInt32?,
        closed: Bool
    ) -> Bool {
        if closed { return false }
        wire.getActivationToken()
        if let serial { wire.setSerial(serial) }
        wire.setSurface()
        wire.commit()
        switch wire.flushStart() {
        case .sent:
            return true
        case .fatal:
            finishRequest(wire: &wire)
            return false
        }
    }

    public static func finishRequest<W: LayerShellActivationWire>(wire: inout W) {
        wire.drainPending()
        wire.destroyToken()
        wire.destroyActivation()
        wire.drainPending()
        wire.flush()
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.finished, _):
            return .none
        case (.pending, .done(let token)):
            state = .finished
            return .one(.complete(token.isEmpty ? nil : token))
        case (.pending, .failed), (.pending, .cancel):
            state = .finished
            return .one(.complete(nil))
        case (.pending(let deadline), .tick(let now)) where now >= deadline:
            state = .finished
            return .one(.complete(nil))
        case (.pending, .tick):
            return .none
        }
    }
}

// MARK: - Compose Table Cache, Frame Callback, Globals Pool, Surface Output, Watch & Connection

/// Bounded per-locale LRU cache for XKB compose tables (`compose_cache.rs`).
public struct LayerShellComposeTableCache<T: Sendable>: Sendable {
    public static var maxLocales: Int { 8 }

    public enum Compiled: Sendable {
        case primary(T)
        case fallbackC(T?)
        case miss
    }

    public let cap: Int
    private var entries: [(String, T?)] = []

    public init(cap: Int = 8) {
        self.cap = max(cap, 1)
    }

    public var count: Int { entries.count }
    public func contains(_ locale: String) -> Bool { entries.contains(where: { $0.0 == locale }) }
    public mutating func clear() { entries.removeAll() }

    public mutating func insert(_ locale: String, table: T?) {
        if let idx = entries.firstIndex(where: { $0.0 == locale }) {
            entries.remove(at: idx)
        }
        while entries.count >= cap {
            entries.removeFirst()
        }
        entries.append((locale, table))
    }

    public mutating func get(_ locale: String) -> T?? {
        guard let idx = entries.firstIndex(where: { $0.0 == locale }) else { return nil }
        let entry = entries.remove(at: idx)
        entries.append(entry)
        return .some(entry.1)
    }

    public mutating func resolve(_ locale: String, compile: (String) -> T?) -> T? {
        if let cached = get(locale) { return cached }
        let tryC = (locale != "C") && !contains("C")
        let compiled: Compiled
        if let table = compile(locale) {
            compiled = .primary(table)
        } else if tryC {
            compiled = .fallbackC(compile("C"))
        } else {
            compiled = .miss
        }
        switch compiled {
        case .primary(let table):
            insert(locale, table: table)
            return table
        case .fallbackC(let maybeC):
            insert("C", table: maybeC)
            if locale != "C" { insert(locale, table: maybeC) }
            return maybeC
        case .miss where locale == "C":
            insert("C", table: nil)
            return nil
        case .miss:
            let fallback: T?
            if let cachedC = get("C") {
                fallback = cachedC
            } else {
                let c = compile("C")
                insert("C", table: c)
                fallback = c
            }
            insert(locale, table: fallback)
            return fallback
        }
    }
}

/// Thread-scoped XKB compose compilation counter shared strictly between one calling thread and
/// the off-thread warm workers it spawns (`platform/layer_shell/compose.rs::CompileCounter`,
/// `ae6332a67`).
public final class LayerShellComposeCompileCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int = 0

    public init() {}

    public func record() {
        lock.withLock { value += 1 }
    }

    public var count: Int {
        lock.withLock { value }
    }
}

/// Per-thread XKB compose pool whose `tableCompilations` counter tracks only compilations started
/// on the calling thread and its own background warm workers, never sibling threads (`ae6332a67`).
public final class LayerShellComposeThreadPool: @unchecked Sendable {
    private final class PendingJob: @unchecked Sendable {
        let condition = NSCondition()
        var finished = false
        var compiled: LayerShellComposeTableCache<String>.Compiled = .miss
    }

    private let lock = NSLock()
    private var cache: LayerShellComposeTableCache<String>
    private var pending: [String: PendingJob] = [:]
    private var compiles = LayerShellComposeCompileCounter()

    public init(cap: Int = LayerShellComposeTableCache<String>.maxLocales) {
        self.cache = LayerShellComposeTableCache<String>(cap: cap)
    }

    private static let threadLocalKey = "dev.rune.LayerShellComposeThreadPool.current"

    /// Returns the calling thread's dedicated compose pool, creating one lazily on first use.
    public static func current() -> LayerShellComposeThreadPool {
        let locals = RuneExecutionContext.locals
        if let existing = locals[threadLocalKey] as? LayerShellComposeThreadPool {
            return existing
        }
        let created = LayerShellComposeThreadPool()
        locals[threadLocalKey] = created
        return created
    }

    /// Number of table compilations performed on this thread or by warm workers it spawned.
    public var tableCompilations: Int {
        lock.withLock { compiles.count }
    }

    /// Clears cached locales and replaces this thread's counter so prior in-flight workers cannot
    /// pollute a subsequent measurement (`compose.rs::clear_cache_for_test`, `ae6332a67`).
    public func clearCache() {
        lock.withLock {
            cache.clear()
            pending.removeAll()
            compiles = LayerShellComposeCompileCounter()
        }
    }

    /// Starts warming `locale` off-thread using a clone of this thread's `CompileCounter`.
    public func warm(
        locale: String,
        compile: @escaping @Sendable (String) -> String? = LayerShellComposeThreadPool.defaultCompile
    ) {
        let (job, counter, tryC): (PendingJob?, LayerShellComposeCompileCounter, Bool) = lock.withLock {
            if cache.contains(locale) || pending[locale] != nil {
                return (nil, compiles, false)
            }
            let job = PendingJob()
            pending[locale] = job
            let shouldTryC = (locale != "C") && !cache.contains("C")
            return (job, compiles, shouldTryC)
        }
        guard let job else { return }

        let work: @Sendable () -> Void = {
            let compiled = Self.compileForLocale(locale, tryC: tryC, counter: counter, compile: compile)
            job.condition.lock()
            job.compiled = compiled
            job.finished = true
            job.condition.broadcast()
            job.condition.unlock()
        }

        #if os(WASI)
        work()
        #else
        Thread.detachNewThread {
            work()
        }
        #endif
    }

    /// Resolves `locale`, waiting for an in-flight warm worker if one was launched on this thread,
    /// otherwise compiling synchronously into this thread's counter.
    public func waitTable(
        forLocale locale: String,
        compile: @escaping @Sendable (String) -> String? = LayerShellComposeThreadPool.defaultCompile
    ) -> String? {
        let job: PendingJob? = lock.withLock {
            if cache.get(locale) != nil {
                return nil
            }
            return pending[locale]
        }

        if let job {
            job.condition.lock()
            while !job.finished {
                job.condition.wait()
            }
            let compiled = job.compiled
            job.condition.unlock()

            return lock.withLock {
                pending.removeValue(forKey: locale)
                return absorb(locale: locale, compiled: compiled, compile: compile)
            }
        }

        return lock.withLock {
            if let cached = cache.get(locale) {
                return cached
            }
            let counter = compiles
            return cache.resolve(locale) { loc in
                counter.record()
                return compile(loc)
            }
        }
    }

    /// Default deterministic compose table compiler for portable testing (`"C"` & UTF-8 locales).
    public static func defaultCompile(_ locale: String) -> String? {
        locale.isEmpty ? nil : "compose-table:\(locale)"
    }

    private static func compileForLocale(
        _ locale: String,
        tryC: Bool,
        counter: LayerShellComposeCompileCounter,
        compile: (String) -> String?
    ) -> LayerShellComposeTableCache<String>.Compiled {
        counter.record()
        if let table = compile(locale) {
            return .primary(table)
        }
        if tryC {
            counter.record()
            return .fallbackC(compile("C"))
        }
        return .miss
    }

    private func absorb(
        locale: String,
        compiled: LayerShellComposeTableCache<String>.Compiled,
        compile: (String) -> String?
    ) -> String? {
        switch compiled {
        case .primary(let table):
            cache.insert(locale, table: table)
            return table
        case .fallbackC(let maybeC):
            cache.insert("C", table: maybeC)
            if locale != "C" { cache.insert(locale, table: maybeC) }
            return maybeC
        case .miss where locale == "C":
            cache.insert("C", table: nil)
            return nil
        case .miss:
            let fallback: String?
            if let cachedC = cache.get("C") {
                fallback = cachedC
            } else {
                compiles.record()
                let c = compile("C")
                cache.insert("C", table: c)
                fallback = c
            }
            cache.insert(locale, table: fallback)
            return fallback
        }
    }
}

/// Phase of one in-flight `wl_display.sync` callback (`platform/layer_shell/sync.rs::Phase`, `7ab486a43`).
public enum LayerShellHideSyncPhase: Sendable, Equatable {
    case pending(callbackId: UInt64)
    case answered
    case failed

    public var isLive: Bool {
        if case .pending = self { return true }
        return false
    }

    public var callbackId: UInt64? {
        if case .pending(let id) = self { return id }
        return nil
    }
}

/// Tracks `wl_surface.frame` callback across presentations (`frame_callback.rs`).
public enum LayerShellFrameCallback {
    public enum State: Sendable, Equatable {
        case ready(next: UInt64)
        case pending(id: UInt64)

        public static let initial: State = .ready(next: 1)

        public var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
    }

    public enum Event: Sendable, Equatable {
        case request
        case done(UInt64)
        case reset
    }

    public enum Effect: Sendable, Equatable {
        case request(UInt64)
    }

    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.ready(let next), .request):
            state = .pending(id: next)
            return .one(.request(next))
        case (.pending(let id), .request):
            let next = max(id &+ 1, 1)
            state = .pending(id: next)
            return .one(.request(next))
        case (.pending(let id), .done(let done)) where done == id:
            state = .ready(next: max(id &+ 1, 1))
            return .none
        case (.ready, .done), (.pending, .done):
            return .none
        case (.ready(let next), .reset):
            state = .ready(next: next)
            return .none
        case (.pending(let id), .reset):
            state = .ready(next: max(id &+ 1, 1))
            return .none
        }
    }
}

/// Output ownership for a Wayland layer surface (`output.rs`).
public enum LayerShellSurfaceOutput: Sendable, Equatable {
    case pinned(UInt32)
    case follow(on: [UInt32], lastLeft: UInt32?)

    public init(outputId: UInt32?) {
        if let id = outputId {
            self = .pinned(id)
        } else {
            self = .follow(on: [], lastLeft: nil)
        }
    }

    public var followsEnterLeave: Bool {
        if case .follow = self { return true }
        return false
    }

    public mutating func enter(_ output: UInt32) {
        if case .follow(var on, let lastLeft) = self {
            on.removeAll { $0 == output }
            on.append(output)
            self = .follow(on: on, lastLeft: lastLeft)
        }
    }

    public mutating func leave(_ output: UInt32) {
        if case .follow(var on, _) = self {
            on.removeAll { $0 == output }
            self = .follow(on: on, lastLeft: output)
        }
    }

    public mutating func reconcileLiveOutputs(_ isLive: (UInt32) -> Bool) -> Bool {
        switch self {
        case .pinned(let id):
            return !isLive(id)
        case .follow(var on, var lastLeft):
            if on.isEmpty {
                return lastLeft.map { !isLive($0) } ?? false
            }
            on.removeAll { id in
                let live = isLive(id)
                if !live { lastLeft = id }
                return !live
            }
            self = .follow(on: on, lastLeft: lastLeft)
            return on.isEmpty
        }
    }

    public var current: UInt32? {
        switch self {
        case .pinned(let id): return id
        case .follow(let on, let lastLeft): return on.last ?? lastLeft
        }
    }
}

/// Weak per-display pool and shared-queue drain generation tracker (`globals_pool.rs`).
public final class LayerShellDisplayPool<T: AnyObject>: @unchecked Sendable {
    private struct WeakBox {
        weak var value: T?
        let id: ObjectIdentifier
    }

    private let lock = NSLock()
    private var entries: [UInt: WeakBox] = [:]

    public init() {}

    public func acquire(
        key: UInt,
        isAlive: (T) -> Bool,
        create: () -> T?
    ) -> T? {
        lock.lock()
        if let box = entries[key] {
            if let existing = box.value, isAlive(existing) {
                lock.unlock()
                return existing
            }
            entries.removeValue(forKey: key)
        }
        lock.unlock()

        guard let created = create() else { return nil }
        let chosen: T
        lock.lock()
        if let box = entries[key], let existing = box.value, isAlive(existing) {
            chosen = existing
        } else {
            entries[key] = WeakBox(value: created, id: ObjectIdentifier(created))
            chosen = created
        }
        lock.unlock()
        return chosen
    }

    public func release(key: UInt, object: T) {
        let targetId = ObjectIdentifier(object)
        lock.lock()
        if entries[key]?.id == targetId {
            entries.removeValue(forKey: key)
        }
        lock.unlock()
    }

    public var count: Int {
        lock.withLock { entries.count }
    }
}

/// Tracks inner-queue drains on a shared Wayland connection (`globals_pool.rs`).
public final class LayerShellDrainTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var innerDrainGen: UInt64 = 0

    public init() {}

    public func noteInnerDrain(moved: Int) {
        guard moved > 0 else { return }
        lock.withLock { innerDrainGen &+= 1 }
    }

    public var generation: UInt64 {
        lock.withLock { innerDrainGen }
    }

    public func hasPending(seenGen: UInt64, cQueuePending: Bool) -> Bool {
        cQueuePending || seenGen != generation
    }
}

/// Keeps a display connection's `LayerShellSharedGlobals` alive across overlay hide/show cycles
/// without retaining per-surface Wayland objects (`platform/layer_shell/globals.rs`, `9fd4eb80a`).
public struct LayerShellSharedGlobalsHandle: Sendable {
    public let globals: LayerShellSharedGlobals

    public init(_ globals: LayerShellSharedGlobals) {
        self.globals = globals
    }
}

/// Shared per-display Wayland registry, lazy singleton bindings (`zwlr_layer_shell_v1`,
/// `wp_cursor_shape_manager_v1`, `zwp_idle_inhibit_manager_v1`, `zwp_text_input_manager_v3`,
/// `xdg_activation_v1`), behind-window blur managers (`ext_background_effect_manager_v1` /
/// `org_kde_kwin_blur_manager`), and output release history (`9fd4eb80a` & `1f3a96306`).
public final class LayerShellSharedGlobals: @unchecked Sendable {
    /// Advertised Wayland global descriptor `(name, interface, version)`.
    public struct AdvertisedGlobal: Sendable, Equatable, Hashable {
        public var name: UInt32
        public var interface: String
        public var version: UInt32

        public init(name: UInt32, interface: String, version: UInt32) {
            self.name = name
            self.interface = interface
            self.version = version
        }
    }

    public let displayKey: UInt
    public let drainTracker = LayerShellDrainTracker()
    public let releasedOutputs = LayerShellReleasedOutputs()

    private let lock = NSLock()
    private var advertised: [AdvertisedGlobal]
    private var boundSingletons: [String: (name: UInt32, version: UInt32)] = [:]
    private var blurInitialized: Bool = false
    private var extBlurGlobalName: UInt32?
    private var extBlurCapable: Bool = false
    private var kdeBlurGlobalName: UInt32?
    private var blurCapabilityGen: UInt64 = 0
    private var globalsDirty: Bool = true
    private var fatal: Bool = false
    private var pendingQueueEvents: Int = 0
    private var blurBindCount: Int = 0
    private var idleInhibitBindCount: Int = 0
    private var flushCount: Int = 0

    public init(displayKey: UInt, advertisedGlobals: [AdvertisedGlobal] = []) {
        self.displayKey = displayKey
        self.advertised = advertisedGlobals
    }

    /// Acquires (or reuses) the shared globals for `displayKey` from `pool` without requiring
    /// `zwlr_layer_shell_v1` (`SharedGlobals::acquire_display`, `9fd4eb80a`).
    public static func acquireDisplay(
        displayKey: UInt,
        pool: LayerShellDisplayPool<LayerShellSharedGlobals>,
        advertisedGlobals: [AdvertisedGlobal] = []
    ) -> LayerShellSharedGlobals? {
        pool.acquire(key: displayKey, isAlive: { !$0.isDead }) {
            LayerShellSharedGlobals(displayKey: displayKey, advertisedGlobals: advertisedGlobals)
        }
    }

    /// Acquires (or reuses) the shared globals for `displayKey` and lazily binds
    /// `zwlr_layer_shell_v1` (max v4), returning `nil` if unadvertised or dead (`9fd4eb80a`).
    public static func acquireLayerShell(
        displayKey: UInt,
        pool: LayerShellDisplayPool<LayerShellSharedGlobals>,
        advertisedGlobals: [AdvertisedGlobal] = []
    ) -> (globals: LayerShellSharedGlobals, shellVersion: UInt32)? {
        guard let shared = acquireDisplay(
            displayKey: displayKey,
            pool: pool,
            advertisedGlobals: advertisedGlobals
        ), let version = shared.bindLayerShell() else {
            return nil
        }
        return (shared, version)
    }

    public func handle() -> LayerShellSharedGlobalsHandle {
        LayerShellSharedGlobalsHandle(self)
    }

    public var isDead: Bool {
        lock.withLock { fatal }
    }

    /// Number of times a blur manager (`ext` or `kde`) was bound on this display.
    public var totalBlurBinds: Int {
        lock.withLock { blurBindCount }
    }

    /// Number of times `zwp_idle_inhibit_manager_v1` was bound on this display.
    public var totalIdleInhibitBinds: Int {
        lock.withLock { idleInhibitBindCount }
    }

    /// Number of flushes issued by blur updates on this display.
    public var totalBlurFlushes: Int {
        lock.withLock { flushCount }
    }

    /// Lazily binds `zwlr_layer_shell_v1` (at most once while advertised).
    public func bindLayerShell() -> UInt32? {
        bindSingleton(interface: "zwlr_layer_shell_v1", maxVersion: 4)
    }

    /// True while `zwp_idle_inhibit_manager_v1` (version >= 1) is advertised in the shared
    /// registry, without binding the manager (`1f3a96306`).
    public func hasIdleInhibitManager() -> Bool {
        lock.withLock {
            guard !fatal else { return false }
            return advertised.contains { $0.interface == "zwp_idle_inhibit_manager_v1" && $0.version >= 1 }
        }
    }

    /// Lazily binds `zwp_idle_inhibit_manager_v1` (at most once while advertised, `1f3a96306`).
    public func bindIdleInhibitManager() -> UInt32? {
        lock.withLock {
            guard !fatal else { return nil }
            if let existing = boundSingletons["zwp_idle_inhibit_manager_v1"] {
                return existing.version
            }
            guard let found = advertised.first(where: { $0.interface == "zwp_idle_inhibit_manager_v1" && $0.version >= 1 }) else {
                return nil
            }
            let ver = min(found.version, 1)
            boundSingletons["zwp_idle_inhibit_manager_v1"] = (found.name, ver)
            idleInhibitBindCount += 1
            return ver
        }
    }

    /// Generic lazy singleton bind matching `SharedGlobals::bind_singleton` (`9fd4eb80a`).
    public func bindSingleton(interface: String, maxVersion: UInt32) -> UInt32? {
        lock.withLock {
            guard !fatal else { return nil }
            if let existing = boundSingletons[interface] {
                return existing.version
            }
            guard let found = advertised.first(where: { $0.interface == interface && $0.version >= 1 }) else {
                return nil
            }
            let ver = min(found.version, maxVersion)
            boundSingletons[interface] = (found.name, ver)
            return ver
        }
    }

    /// Binds `ext_background_effect_manager_v1` (preferred, strictly v1, bumping `drainTracker` for
    /// its initial `capabilities` roundtrip) or `org_kde_kwin_blur_manager` at most once per
    /// display, returning the current blur capability generation (`9fd4eb80a`).
    @discardableResult
    public func ensureBlurBound(initialExtCapabilities: UInt32 = 0) -> UInt64 {
        var didExtRoundtrip = false
        let gen: UInt64 = lock.withLock {
            if blurInitialized || fatal {
                return blurCapabilityGen
            }
            blurInitialized = true
            if let ext = advertised.first(where: { $0.interface == "ext_background_effect_manager_v1" && $0.version >= 1 }) {
                extBlurGlobalName = ext.name
                blurBindCount += 1
                let nextCapable = WaylandBackdropPolicy.extCapabilitiesHasBlur(initialExtCapabilities)
                if extBlurCapable != nextCapable {
                    extBlurCapable = nextCapable
                    blurCapabilityGen &+= 1
                }
                globalsDirty = false
                didExtRoundtrip = true
            } else if let kde = advertised.first(where: { $0.interface == "org_kde_kwin_blur_manager" && $0.version >= 1 }) {
                kdeBlurGlobalName = kde.name
                blurBindCount += 1
            }
            return blurCapabilityGen
        }
        if didExtRoundtrip {
            drainTracker.noteInnerDrain(moved: 1)
        }
        return gen
    }

    /// Delivers a runtime `ext_background_effect_manager_v1.capabilities` event on the shared queue.
    public func onExtBlurCapabilities(_ rawBits: UInt32) {
        lock.withLock {
            guard !fatal, extBlurGlobalName != nil else { return }
            let next = WaylandBackdropPolicy.extCapabilitiesHasBlur(rawBits)
            if extBlurCapable != next {
                extBlurCapable = next
                blurCapabilityGen &+= 1
            }
            globalsDirty = true
            pendingQueueEvents += 1
        }
    }

    /// Advertises a hot-plugged global on the shared registry.
    public func onGlobalAdded(_ global: AdvertisedGlobal) {
        lock.withLock {
            advertised.removeAll { $0.name == global.name }
            advertised.append(global)
            globalsDirty = true
            pendingQueueEvents += 1
        }
    }

    /// Handles `wl_registry.global_remove` for any bound singleton or blur manager.
    public func onGlobalRemoved(name: UInt32) {
        lock.withLock {
            advertised.removeAll { $0.name == name }
            for (iface, entry) in boundSingletons where entry.name == name {
                boundSingletons.removeValue(forKey: iface)
            }
            if extBlurGlobalName == name {
                extBlurGlobalName = nil
                if extBlurCapable {
                    extBlurCapable = false
                    blurCapabilityGen &+= 1
                }
            }
            if kdeBlurGlobalName == name {
                kdeBlurGlobalName = nil
                blurCapabilityGen &+= 1
            }
            globalsDirty = true
            pendingQueueEvents += 1
        }
    }

    /// Marks the shared display connection dead and clears blur capability (`mark_blur_dead`, `9fd4eb80a`).
    public func markBlurDead() {
        lock.withLock {
            fatal = true
            if extBlurCapable || kdeBlurGlobalName != nil {
                extBlurCapable = false
                kdeBlurGlobalName = nil
                blurCapabilityGen &+= 1
            }
            globalsDirty = false
            pendingQueueEvents = 0
        }
    }

    /// Drains any pending blur/registry events on the shared globals queue and returns the
    /// active blur protocol together with the current capability generation (`dispatch_blur`).
    public func dispatchBlur() -> (protocol: WaylandBackdropPolicy.CompositorProtocol, capabilityGen: UInt64) {
        lock.withLock {
            if !fatal {
                globalsDirty = false
                pendingQueueEvents = 0
            }
            let proto: WaylandBackdropPolicy.CompositorProtocol
            if fatal {
                proto = .none
            } else {
                proto = WaylandBackdropPolicy.chooseProtocol(
                    hasExt: extBlurGlobalName != nil,
                    extBlurCapable: extBlurCapable,
                    hasKde: kdeBlurGlobalName != nil
                )
            }
            return (proto, blurCapabilityGen)
        }
    }

    public func blurNeedsWakeOnRead() -> Bool {
        lock.withLock {
            !fatal && extBlurGlobalName != nil
        }
    }

    public func blurHasPendingEvents(lastCapabilityGen: UInt64) -> Bool {
        lock.withLock {
            guard !fatal else { return false }
            return globalsDirty || blurCapabilityGen != lastCapabilityGen || pendingQueueEvents > 0
        }
    }

    public func flushBlur() {
        lock.withLock {
            guard !fatal else { return }
            flushCount += 1
        }
    }
}

/// Dead-connection and socket-watch classification (`layer_shell_machine::connection`).
public enum LayerShellConnection {
    public enum WatchPoll: Sendable, Equatable {
        case timedOut
        case interrupted
        case error
        case ready(readable: Bool, hangupOrError: Bool, invalid: Bool)
    }

    public enum WatchAction: Sendable, Equatable {
        case `continue`
        case wake
        case wakeAndStop
        case stop
    }

    public enum ErrorKind: Sendable, Equatable {
        case wouldBlock
        case `protocol`
        case io
    }

    public enum TurnAction: Sendable, Equatable {
        case `continue`
        case stopClosed
        case failAndClose
        case alreadyClosed
    }

    public static func watchAction(_ poll: WatchPoll) -> WatchAction {
        switch poll {
        case .timedOut, .interrupted: return .continue
        case .error: return .stop
        case .ready(_, _, invalid: true): return .stop
        case .ready(_, hangupOrError: true, invalid: false): return .wakeAndStop
        case .ready(readable: true, hangupOrError: false, invalid: false): return .wake
        case .ready(readable: false, hangupOrError: false, invalid: false): return .continue
        }
    }

    public static func isFatal(_ kind: ErrorKind) -> Bool {
        kind != .wouldBlock
    }

    public static func turnAction(
        wasClosed: Bool,
        error: ErrorKind?,
        nowClosed: Bool
    ) -> TurnAction {
        if wasClosed { return .alreadyClosed }
        if let error, isFatal(error) { return .failAndClose }
        if nowClosed { return .stopClosed }
        return .continue
    }
}

/// Wayland reader watch loop (`layer_shell_machine::watch_loop`).
public enum LayerShellWatchLoop {
    public enum Poll: Sendable, Equatable {
        case stop
        case readable
        case interrupted
        case error
    }

    public enum Dispatch: Sendable, Equatable {
        case events(Int)
        case wouldBlock
        case error
    }

    public static func run<D: LayerShellWatchLoopDriver>(driver: inout D) {
        while !driver.stopped() {
            let outcome: Dispatch
            if let guardToken = driver.prepareRead() {
                switch driver.poll(guardToken) {
                case .stop, .error:
                    driver.cancelRead(guardToken)
                    return
                case .interrupted:
                    driver.cancelRead(guardToken)
                    continue
                case .readable:
                    outcome = driver.read(guardToken)
                }
            } else {
                outcome = driver.dispatchInnerQueue()
            }
            switch outcome {
            case .events(0), .wouldBlock:
                break
            case .events:
                driver.wakeAndWait()
            case .error:
                return
            }
        }
    }

    /// Tears down a foreign-display Wayland watch by signalling stop and joining the reader thread
    /// unconditionally (skipping only if called from the reader thread itself), so a foreign
    /// `wl_display*` is never disconnected while the reader thread is still polling it
    /// (`platform/wayland/drop/watch.rs::WaylandWatch::drop`, `5a3d1d898`).
    @discardableResult
    public static func shutdownForeignDisplayWatch(
        isSelfThread: Bool,
        markStoppedAndWake: () -> Void,
        joinReader: () -> Void
    ) -> Bool {
        markStoppedAndWake()
        guard !isSelfThread else { return false }
        joinReader()
        return true
    }
}

public protocol LayerShellWatchLoopDriver {
    associatedtype Guard
    func stopped() -> Bool
    mutating func prepareRead() -> Guard?
    mutating func cancelRead(_ guardToken: Guard)
    mutating func dispatchInnerQueue() -> LayerShellWatchLoop.Dispatch
    mutating func poll(_ guardToken: Guard) -> LayerShellWatchLoop.Poll
    mutating func read(_ guardToken: Guard) -> LayerShellWatchLoop.Dispatch
    mutating func wakeAndWait()
}
