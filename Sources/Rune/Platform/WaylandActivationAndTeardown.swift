import Foundation

// =============================================================================
// Wayland Self-Activation (`platform/wayland/activation.rs`),
// Per-Seat Input Serial Tracker (`platform/wayland/serial.rs`),
// Graceful Teardown (`platform/wayland/teardown.rs`),
// and Shared-Display Wake Scheduler (`window/wayland_wake.rs`)
// =============================================================================

// MARK: - Wayland Activation (`xdg_activation_v1`)

/// Pure state machine and protocol request-order seam for non-blocking Wayland
/// `xdg_activation_v1` window self-activation.
public enum WaylandActivation {
    /// Fallback timeout (2 seconds) for an in-flight `xdg_activation_token_v1` request
    /// when a compositor advertises `xdg_activation_v1` but never sends `done`.
    public static let tokenTimeout: TimeInterval = 2.0

    /// Triggering user input captured on Wayland for requesting an `xdg_activation_token_v1`.
    public struct InputContext: Sendable, Equatable, Hashable {
        /// `wl_seat` global name that produced `serial`.
        public var seat: UInt32
        /// Input serial from the triggering pointer button, key event, or touch down.
        public var serial: UInt32
        /// Protocol ID of the source `wl_surface` where the input occurred, if known.
        public var sourceSurface: UInt32?

        public init(seat: UInt32, serial: UInt32, sourceSurface: UInt32? = nil) {
            self.seat = seat
            self.serial = serial
            self.sourceSurface = sourceSurface
        }
    }

    /// Lifecycle state of one Wayland window's non-blocking self-activation request.
    public enum State: Sendable, Equatable {
        /// No `xdg_activation_token_v1` request is currently in flight.
        case idle
        /// One `xdg_activation_token_v1` request (`attempt`) has been committed on the
        /// Wayland wire and is waiting for `done` until `deadline` (monotonic seconds).
        case pending(attempt: AttemptToken, deadline: Double)

        public var isPending: Bool {
            if case .pending = self { return true }
            return false
        }

        public var deadline: Double? {
            if case .pending(_, let deadline) = self { return deadline }
            return nil
        }

        public var attempt: AttemptToken? {
            if case .pending(let attempt, _) = self { return attempt }
            return nil
        }
    }

    /// Inputs driving `step` for one Wayland window's activation.
    public enum Event: Sendable, Equatable {
        /// Caller asked to open/activate or focus this window.
        case activate(
            token: String?,
            input: InputContext?,
            canRequestToken: Bool,
            now: Double
        )
        /// Compositor answered `xdg_activation_token_v1.done { token }` for `attempt`.
        case tokenDone(attempt: AttemptToken, token: String)
        /// Token request for `attempt` failed to commit/flush, its seat vanished, or display failed.
        case tokenFailed(attempt: AttemptToken)
        /// Event-loop turn reached `now` (monotonic seconds).
        case tick(now: Double)
        /// Window is closing, hiding, releasing, or entering terminal GPU loss.
        case cancel
    }

    /// Side effects emitted by `step` in execution order.
    public enum Effect: Sendable, Equatable {
        /// Destroy the `xdg_activation_token_v1` proxy belonging to `attempt`, if still live.
        case destroyToken(attempt: AttemptToken)
        /// Commit a new non-blocking `xdg_activation_token_v1` request tagged with `attempt`.
        case requestToken(attempt: AttemptToken, input: InputContext)
        /// Call `xdg_activation_v1.activate(token, target_surface)`.
        case activate(token: String)
        /// Fall back to `request_user_attention(Informational)`.
        case requestAttention
    }

    /// Result of flushing a newly committed `xdg_activation_token_v1` request without blocking.
    public enum StartFlush: Sendable, Equatable {
        case sent
        case fatal
    }

    /// Advances one Wayland window's activation state machine.
    public static func step(seq: inout Seq, state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (let cur, .activate(token: .some(let token), input: _, canRequestToken: _, now: _)):
            state = .idle
            var out = Effects<Effect>.none
            if case .pending(let attempt, _) = cur {
                out.push(.destroyToken(attempt: attempt))
            }
            if !token.isEmpty {
                out.push(.activate(token: token))
            } else {
                out.push(.requestAttention)
            }
            return out

        case (let cur, .activate(token: nil, input: .some(let input), canRequestToken: true, now: let now)):
            var out = Effects<Effect>.none
            if case .pending(let attempt, _) = cur {
                out.push(.destroyToken(attempt: attempt))
            }
            let attempt = seq.nextAttempt()
            state = .pending(attempt: attempt, deadline: now + tokenTimeout)
            out.push(.requestToken(attempt: attempt, input: input))
            return out

        case (let cur, .activate(token: nil, input: _, canRequestToken: _, now: _)):
            state = .idle
            var out = Effects<Effect>.none
            if case .pending(let attempt, _) = cur {
                out.push(.destroyToken(attempt: attempt))
            }
            out.push(.requestAttention)
            return out

        case (.pending(let cur, _), .tokenDone(let attempt, let token)) where cur == attempt:
            state = .idle
            let next: Effect = token.isEmpty ? .requestAttention : .activate(token: token)
            return .two(.destroyToken(attempt: attempt), next)

        case (.pending(let cur, _), .tokenFailed(let attempt)) where cur == attempt:
            state = .idle
            return .two(.destroyToken(attempt: attempt), .requestAttention)

        case (.pending(let attempt, let deadline), .tick(let now)) where now >= deadline:
            state = .idle
            return .two(.destroyToken(attempt: attempt), .requestAttention)

        case (.pending(let attempt, _), .cancel):
            state = .idle
            return .one(.destroyToken(attempt: attempt))

        default:
            return .none
        }
    }

    /// Issues one `xdg_activation_token_v1` request in protocol order without blocking in a
    /// roundtrip. Returns `true` when the request is in flight awaiting `done`, or `false` after
    /// destroying the token proxy if the flush hit a fatal connection error.
    ///
    /// `serial` is optional (`7515dc393`): an external-link token requested without captured input
    /// omits `set_serial` and still sets the source surface.
    public static func beginTokenRequest<W: WaylandActivationWire>(
        wire: inout W,
        serial: UInt32?,
        appId: String?
    ) -> Bool {
        wire.getActivationToken()
        if let serial {
            wire.setSerial(serial)
        }
        wire.setSurface()
        if let appId, !appId.isEmpty {
            wire.setAppId(appId)
        }
        wire.commit()
        switch wire.flushStart() {
        case .sent:
            return true
        case .fatal:
            wire.drainPending()
            wire.destroyToken()
            wire.drainPending()
            wire.flush()
            return false
        }
    }
}

/// Wire seam for one non-blocking `xdg_activation_token_v1` request so protocol request order
/// is verified off-screen on every host.
public protocol WaylandActivationWire {
    mutating func getActivationToken()
    mutating func setSerial(_ serial: UInt32)
    mutating func setSurface()
    mutating func setAppId(_ appId: String)
    mutating func commit()
    mutating func flushStart() -> WaylandActivation.StartFlush
    mutating func destroyToken()
    mutating func drainPending()
    mutating func flush()
}

// MARK: - Shared Wayland Queue Drain Helper (`platform/wayland.rs::drain_queue`, `7ab486a43`)

/// Shared non-blocking event-queue drain helper deduped across Wayland wire subsystems
/// (`platform/wayland.rs::drain_queue`, `7ab486a43`).
public enum WaylandQueueDrain {
    /// Result of one `dispatch_pending` call on a Wayland `EventQueue`.
    public enum DispatchResult: Sendable, Equatable {
        case events(Int)
        case badMessage
        case backendError
    }

    /// Detailed outcome matching `layer_shell/globals.rs::DrainResult` (`9fd4eb80a`).
    public struct DrainResult: Sendable, Equatable {
        public var any: Bool
        public var fatal: Bool

        public init(any: Bool, fatal: Bool) {
            self.any = any
            self.fatal = fatal
        }
    }

    /// Dispatches all already-queued events without reading the socket, ignoring unknown-opcode
    /// `.badMessage`s and returning `false` on a backend error (`platform/wayland.rs::drain_queue`).
    @discardableResult
    public static func drainQueue(_ dispatchPending: () -> DispatchResult) -> Bool {
        !drainQueueDetailed(dispatchPending).fatal
    }

    /// Detailed variant returning both whether any events/messages were drained and whether a
    /// fatal backend error occurred (`layer_shell/globals.rs::drain_queue`, `9fd4eb80a`).
    public static func drainQueueDetailed(_ dispatchPending: () -> DispatchResult) -> DrainResult {
        var any = false
        while true {
            switch dispatchPending() {
            case .events(0):
                return DrainResult(any: any, fatal: false)
            case .events, .badMessage:
                any = true
            case .backendError:
                return DrainResult(any: any, fatal: true)
            }
        }
    }
}

// MARK: - Wayland Teardown (`platform/wayland/teardown.rs`)

/// Graceful Wayland teardown constants, subsystem order, and bounded `wl_display.sync` outcome.
public enum WaylandTeardown {
    /// Maximum time teardown waits for the compositor to acknowledge `wl_display.sync` (250 ms).
    public static let syncTimeout: TimeInterval = 0.250

    /// Wayland global subsystems torn down strictly before `wl_display` closes
    /// (`platform/wayland/teardown.rs::shutdown_globals`, `71add23e5` & `9fd4eb80a`).
    public enum Subsystem: String, Sendable, Equatable, Hashable {
        case primarySelection
        case foreign
        case drop
        case backdrop
        case presentation
        case popup
        case output
        case serial
        case activation
        case transient
    }

    /// Release helpers before the SDL display disconnects. Output and
    /// activation state are tracked by the Swift hosts alongside the
    /// shared protocol objects.
    public static let subsystemShutdownOrder: [Subsystem] = [
        .primarySelection,
        .foreign,
        .drop,
        .backdrop,
        .presentation,
        .popup,
        .output,
        .serial,
        .activation,
        .transient,
    ]

    /// Result of a bounded Wayland teardown sync roundtrip.
    public enum SyncOutcome: Sendable, Equatable {
        /// The compositor answered `wl_callback.done`; every preceding destroy request was processed.
        case answered
        /// The display handle is not a Wayland display (e.g. X11).
        case notWayland
        /// The display connection had already failed or returned an I/O or protocol error.
        case failed
        /// The compositor did not answer before the timeout expired.
        case timedOut
    }
}

// MARK: - Wayland Shared-Display Wake Scheduler (`window/wayland_wake.rs`)

/// Scheduling state machine for Wayland layer-shell / secondary queues on winit's shared `wl_display`.
public enum WaylandWakeScheduler {
    public enum State: Sendable, Equatable {
        /// No live Wayland layer surface; `wake_on_wayland_read` is off.
        case inactive
        /// At least one Wayland layer surface / display watch is live and idle.
        case watching
        /// A `LayerPending` ping is already in flight to drain queued events.
        case wakeQueued
    }

    public enum Event: Sendable, Equatable {
        case aboutToWait(wakeOnRead: Bool, hasPendingEvents: Bool)
        case wakeReceived
        case exiting
    }

    public enum Effect: Sendable, Equatable {
        case setWakeOnRead(Bool)
        case sendWake
    }

    /// Advances the Wayland queue wake scheduler for `event`.
    public static func step(state: inout State, event: Event) -> Effects<Effect> {
        switch (state, event) {
        case (.inactive, .aboutToWait(wakeOnRead: false, hasPendingEvents: false)):
            return .none
        case (.inactive, .aboutToWait(wakeOnRead: false, hasPendingEvents: true)):
            return .one(.sendWake)
        case (.inactive, .aboutToWait(wakeOnRead: true, hasPendingEvents: false)):
            state = .watching
            return .one(.setWakeOnRead(true))
        case (.inactive, .aboutToWait(wakeOnRead: true, hasPendingEvents: true)):
            state = .wakeQueued
            return .two(.setWakeOnRead(true), .sendWake)

        case (.watching, .aboutToWait(wakeOnRead: true, hasPendingEvents: false)):
            return .none
        case (.watching, .aboutToWait(wakeOnRead: true, hasPendingEvents: true)):
            state = .wakeQueued
            return .one(.sendWake)
        case (.watching, .aboutToWait(wakeOnRead: false, hasPendingEvents: false)):
            state = .inactive
            return .one(.setWakeOnRead(false))
        case (.watching, .aboutToWait(wakeOnRead: false, hasPendingEvents: true)):
            state = .inactive
            return .two(.setWakeOnRead(false), .sendWake)

        case (.wakeQueued, .aboutToWait(wakeOnRead: true, hasPendingEvents: true)):
            return .none
        case (.wakeQueued, .aboutToWait(wakeOnRead: true, hasPendingEvents: false)):
            state = .watching
            return .none
        case (.wakeQueued, .aboutToWait(wakeOnRead: false, hasPendingEvents: false)):
            state = .inactive
            return .one(.setWakeOnRead(false))
        case (.wakeQueued, .aboutToWait(wakeOnRead: false, hasPendingEvents: true)):
            state = .inactive
            return .two(.setWakeOnRead(false), .sendWake)

        case (.wakeQueued, .wakeReceived):
            state = .watching
            return .none
        case (.inactive, .wakeReceived), (.watching, .wakeReceived):
            return .none

        case (.inactive, .exiting):
            return .none
        case (.watching, .exiting), (.wakeQueued, .exiting):
            state = .inactive
            return .one(.setWakeOnRead(false))
        }
    }
}

// MARK: - Shared Per-Seat Wayland Input Serial Tracker (`platform/wayland/serial.rs`)

/// Wayland wire object ID of a `wl_surface`.
public typealias WaylandSurfaceId = UInt32

/// Pure per-display seat capability and input serial state machine.
public enum WaylandSerial {
    /// Input device kind that produced a Wayland serial.
    public enum InputKind: Sendable, Equatable, Hashable {
        case pointer
        case touch
        case keyboard
    }

    /// Captured input serial with its owning `wl_seat` global name and device kind.
    public struct CapturedSerial: Sendable, Equatable, Hashable {
        public var seat: UInt32
        public var serial: UInt32
        public var kind: InputKind

        public init(seat: UInt32, serial: UInt32, kind: InputKind) {
            self.seat = seat
            self.serial = serial
            self.kind = kind
        }
    }

    /// Inputs driving `SerialState`.
    public enum Event: Sendable, Equatable {
        case seatAdded(seat: UInt32)
        case seatRemoved(seat: UInt32)
        case capabilities(seat: UInt32, pointer: Bool, touch: Bool, keyboard: Bool)
        case pointerEnter(seat: UInt32, surface: WaylandSurfaceId)
        case pointerLeave(seat: UInt32, surface: WaylandSurfaceId)
        case pointerButton(seat: UInt32, serial: UInt32, pressed: Bool)
        case touchDown(seat: UInt32, surface: WaylandSurfaceId, id: Int32, serial: UInt32)
        case touchUp(seat: UInt32, id: Int32)
        case touchCancel(seat: UInt32)
        case keyboardEnter(seat: UInt32, surface: WaylandSurfaceId)
        case keyboardLeave(seat: UInt32, surface: WaylandSurfaceId)
        case keyboardKey(seat: UInt32, serial: UInt32, pressed: Bool)
        /// A registered window lost keyboard focus (reported by the host even if a compositor did
        /// not emit `wl_keyboard.enter` / `leave` on the secondary `wl_keyboard` proxy, `7515dc393`).
        case windowFocusLost(surface: WaylandSurfaceId)
        /// A registered `wl_surface` was destroyed; discard any focus or serial pointing at it
        /// (`7515dc393`).
        case surfaceDestroyed(surface: WaylandSurfaceId)
    }

    /// Proxy lifecycle actions emitted by `step`.
    public enum Effect: Sendable, Equatable {
        case getPointer(seat: UInt32)
        case releasePointer(seat: UInt32)
        case getTouch(seat: UInt32)
        case releaseTouch(seat: UInt32)
        case getKeyboard(seat: UInt32)
        case releaseKeyboard(seat: UInt32)
    }

    private struct PressEntry: Sendable, Equatable {
        var surface: WaylandSurfaceId?
        var serial: UInt32
        var order: UInt64
    }

    private struct InputEntry: Sendable, Equatable {
        var surface: WaylandSurfaceId?
        var serial: UInt32
        var kind: InputKind
        var order: UInt64
    }

    private struct SeatSerials: Sendable, Equatable {
        var hasPointer = false
        var hasTouch = false
        var hasKeyboard = false
        var pointerFocus: WaylandSurfaceId?
        var keyboardFocus: WaylandSurfaceId?
        var pointerPress: PressEntry?
        var lastTouchPress: PressEntry?
        var keyboardPress: PressEntry?
        var lastInput: InputEntry?
    }

    /// Pure per-display seat capability & serial state machine.
    public struct State: Sendable, Equatable {
        private var seats: [UInt32: SeatSerials] = [:]
        private var nextOrder: UInt64 = 0

        public init() {}

        private mutating func bumpOrder() -> UInt64 {
            nextOrder &+= 1
            return nextOrder
        }

        /// Returns the most recent press/touch-down serial matching `surface` for
        /// `wl_data_device.start_drag` (never returning key or button-release serials).
        public func latestForSurface(_ surface: WaylandSurfaceId) -> CapturedSerial? {
            var exact: (UInt64, CapturedSerial)?
            var fallback: (UInt64, CapturedSerial)?

            func consider(_ slot: inout (UInt64, CapturedSerial)?, _ order: UInt64, _ cap: CapturedSerial) {
                if slot == nil || order > slot!.0 {
                    slot = (order, cap)
                }
            }

            for (seat, info) in seats {
                if let p = info.pointerPress {
                    let cap = CapturedSerial(seat: seat, serial: p.serial, kind: .pointer)
                    if p.surface == surface {
                        consider(&exact, p.order, cap)
                    } else if p.surface == nil {
                        consider(&fallback, p.order, cap)
                    }
                }
                if let t = info.lastTouchPress {
                    let cap = CapturedSerial(seat: seat, serial: t.serial, kind: .touch)
                    if t.surface == surface {
                        consider(&exact, t.order, cap)
                    }
                }
            }
            return (exact ?? fallback)?.1
        }

        /// Popup grabs need a press on their precise owner. A keyboard
        /// invocation may open a menu, but cannot initiate a pointer drag.
        public func latestPopupGrabForSurface(_ surface: WaylandSurfaceId) -> CapturedSerial? {
            var best: (UInt64, CapturedSerial)?
            for (seat, info) in seats {
                func consider(_ entry: PressEntry?, _ kind: InputKind) {
                    guard let entry, entry.surface == surface,
                          best == nil || entry.order > best!.0 else { return }
                    best = (entry.order, CapturedSerial(seat: seat, serial: entry.serial, kind: kind))
                }
                consider(info.pointerPress, .pointer)
                consider(info.lastTouchPress, .touch)
                consider(info.keyboardPress, .keyboard)
            }
            return best?.1
        }

        /// Returns the most recent input serial across all seats (pointer press/release,
        /// keyboard press/release, or touch down), for selection requests such as `set_selection`.
        public func latestInput() -> CapturedSerial? {
            var best: (UInt64, CapturedSerial)?
            for (seat, info) in seats {
                if let entry = info.lastInput {
                    let cap = CapturedSerial(seat: seat, serial: entry.serial, kind: entry.kind)
                    if best == nil || entry.order > best!.0 {
                        best = (entry.order, cap)
                    }
                }
            }
            return best?.1
        }

        /// Returns the most recent input serial across all seats together with the source
        /// `wl_surface` where the input occurred, for requesting an `xdg_activation_v1` token.
        public func latestActivationInput() -> WaylandActivation.InputContext? {
            var best: (UInt64, WaylandActivation.InputContext)?
            for (seat, info) in seats {
                if let entry = info.lastInput {
                    let ctx = WaylandActivation.InputContext(
                        seat: seat,
                        serial: entry.serial,
                        sourceSurface: entry.surface
                    )
                    if best == nil || entry.order > best!.0 {
                        best = (entry.order, ctx)
                    }
                }
            }
            return best?.1
        }

        /// Drains pending events into `self` without blocking, then returns the latest
        /// drag-start press serial for `surface`.
        public mutating func drainPendingAndRead<S: Sequence>(
            surface: WaylandSurfaceId,
            pending: S
        ) -> CapturedSerial? where S.Element == Event {
            for ev in pending {
                _ = WaylandSerial.step(state: &self, event: ev)
            }
            return latestForSurface(surface)
        }

        fileprivate mutating func apply(_ event: Event) -> [Effect] {
            var effects: [Effect] = []
            switch event {
            case .seatAdded(let seat):
                if seats[seat] == nil {
                    seats[seat] = SeatSerials()
                }
            case .seatRemoved(let seat):
                if let info = seats.removeValue(forKey: seat) {
                    if info.hasPointer { effects.append(.releasePointer(seat: seat)) }
                    if info.hasTouch { effects.append(.releaseTouch(seat: seat)) }
                    if info.hasKeyboard { effects.append(.releaseKeyboard(seat: seat)) }
                }
            case .capabilities(let seat, let pointer, let touch, let keyboard):
                var info = seats[seat] ?? SeatSerials()
                if pointer && !info.hasPointer {
                    info.hasPointer = true
                    effects.append(.getPointer(seat: seat))
                } else if !pointer && info.hasPointer {
                    info.hasPointer = false
                    info.pointerFocus = nil
                    info.pointerPress = nil
                    if info.lastInput?.kind == .pointer {
                        info.lastInput = nil
                    }
                    effects.append(.releasePointer(seat: seat))
                }
                if touch && !info.hasTouch {
                    info.hasTouch = true
                    effects.append(.getTouch(seat: seat))
                } else if !touch && info.hasTouch {
                    info.hasTouch = false
                    info.lastTouchPress = nil
                    if info.lastInput?.kind == .touch {
                        info.lastInput = nil
                    }
                    effects.append(.releaseTouch(seat: seat))
                }
                if keyboard && !info.hasKeyboard {
                    info.hasKeyboard = true
                    effects.append(.getKeyboard(seat: seat))
                } else if !keyboard && info.hasKeyboard {
                    info.hasKeyboard = false
                    info.keyboardFocus = nil
                    info.keyboardPress = nil
                    if info.lastInput?.kind == .keyboard {
                        info.lastInput = nil
                    }
                    effects.append(.releaseKeyboard(seat: seat))
                }
                seats[seat] = info
            case .pointerEnter(let seat, let surface):
                var info = seats[seat] ?? SeatSerials()
                info.pointerFocus = surface
                seats[seat] = info
            case .pointerLeave(let seat, let surface):
                if var info = seats[seat] {
                    if info.pointerFocus == surface {
                        info.pointerFocus = nil
                    }
                    if let last = info.lastInput, last.kind == .pointer,
                       last.surface == surface || last.surface == nil {
                        info.lastInput = nil
                    }
                    seats[seat] = info
                }
            case .pointerButton(let seat, let serial, let pressed):
                let order = bumpOrder()
                var info = seats[seat] ?? SeatSerials()
                info.lastInput = InputEntry(
                    surface: info.pointerFocus,
                    serial: serial,
                    kind: .pointer,
                    order: order
                )
                if pressed {
                    info.pointerPress = PressEntry(
                        surface: info.pointerFocus,
                        serial: serial,
                        order: order
                    )
                }
                seats[seat] = info
            case .touchDown(let seat, let surface, id: _, let serial):
                let order = bumpOrder()
                var info = seats[seat] ?? SeatSerials()
                info.lastTouchPress = PressEntry(surface: surface, serial: serial, order: order)
                info.lastInput = InputEntry(
                    surface: surface,
                    serial: serial,
                    kind: .touch,
                    order: order
                )
                seats[seat] = info
            case .touchUp, .touchCancel:
                // Lifting or cancelling a finger keeps `lastTouchPress` for drag start without
                // maintaining an unbounded per-touch-id map (`platform/wayland/serial.rs`, `5a3d1d898`).
                break
            case .keyboardEnter(let seat, let surface):
                var info = seats[seat] ?? SeatSerials()
                info.keyboardFocus = surface
                seats[seat] = info
            case .keyboardLeave(let seat, let surface):
                if var info = seats[seat] {
                    if info.keyboardFocus == surface {
                        info.keyboardFocus = nil
                    }
                    if info.keyboardPress?.surface == surface || info.keyboardPress?.surface == nil {
                        info.keyboardPress = nil
                    }
                    if let last = info.lastInput, last.kind == .keyboard,
                       last.surface == surface || last.surface == nil {
                        info.lastInput = nil
                    }
                    seats[seat] = info
                }
            case .keyboardKey(let seat, let serial, let pressed):
                let order = bumpOrder()
                var info = seats[seat] ?? SeatSerials()
                if pressed {
                    info.keyboardPress = PressEntry(surface: info.keyboardFocus, serial: serial, order: order)
                }
                info.lastInput = InputEntry(
                    surface: info.keyboardFocus,
                    serial: serial,
                    kind: .keyboard,
                    order: order
                )
                seats[seat] = info
            case .windowFocusLost(let surface):
                for (seat, var info) in seats {
                    if info.keyboardFocus == surface {
                        info.keyboardFocus = nil
                    }
                    if info.keyboardPress?.surface == surface || info.keyboardPress?.surface == nil {
                        info.keyboardPress = nil
                    }
                    if let last = info.lastInput, last.kind == .keyboard,
                       last.surface == surface || last.surface == nil {
                        info.lastInput = nil
                    }
                    seats[seat] = info
                }
            case .surfaceDestroyed(let surface):
                for (seat, var info) in seats {
                    if info.pointerFocus == surface { info.pointerFocus = nil }
                    if info.keyboardFocus == surface { info.keyboardFocus = nil }
                    if info.pointerPress?.surface == surface { info.pointerPress = nil }
                    if info.lastTouchPress?.surface == surface { info.lastTouchPress = nil }
                    if info.keyboardPress?.surface == surface { info.keyboardPress = nil }
                    if info.lastInput?.surface == surface { info.lastInput = nil }
                    seats[seat] = info
                }
            }
            return effects
        }
    }

    /// Advances `state` by `event` and returns proxy creation/release effects.
    public static func step(state: inout State, event: Event) -> [Effect] {
        state.apply(event)
    }
}
