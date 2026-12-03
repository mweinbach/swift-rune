// Behavior-level port of upstream `7a0e834c6` ("scope winit key repeat to live focused winit
// windows", #3158): vendored winit's Wayland `wl_keyboard` repeat lifecycle
// (`vendor/winit/.../wayland/seat/keyboard/mod.rs`, guarded upstream by
// `platform/wayland/keyboard_repeat_tests.rs`). Swift has no winit; this pure machine carries the
// same rules for any Swift host that drives `wl_keyboard` repeat itself, and is tested headless.
//
// Rules: foreign surfaces sharing the Wayland connection (e.g. layer-shell overlays) never arm the
// window repeat timer; a running repeat stops once its window is closed or unfocused instead of
// waking the loop at the repeat rate; default cadence stays 40 ms gap after a 200 ms delay.

/// Window-scoped `wl_keyboard` key-repeat lifecycle (winit `KeyboardState` + `KeyboardData`).
public enum WaylandKeymapRepeatScope {
    /// A host window identity (`WindowId` from `make_wid(&surface)`).
    public typealias WindowID = UInt64

    /// winit `RepeatInfo`.
    public enum RepeatInfo: Sendable, Equatable {
        case `repeat`(gap: Double, delay: Double)
        case disable

        /// `RepeatInfo::default()`: 25 Hz (40 ms gap) after 200 ms.
        public static let `default`: RepeatInfo = .repeat(gap: 0.040, delay: 0.200)

        /// `WlKeyboardEvent::RepeatInfo { rate, delay }` (`rate == 0` disables).
        public static func fromWayland(rate: Int32, delayMs: Int32) -> RepeatInfo {
            guard rate > 0 else { return .disable }
            let gapMicros = 1_000_000 / UInt64(rate)
            return .repeat(gap: Double(gapMicros) / 1_000_000.0, delay: Double(max(delayMs, 0)) / 1000.0)
        }
    }

    /// The host's live windows: present in `windows` and not marked `closed` in `window_requests`.
    public struct Windows: Sendable, Equatable {
        public var live: Set<WindowID>
        public var closed: Set<WindowID>

        public init(live: Set<WindowID> = [], closed: Set<WindowID> = []) {
            self.live = live
            self.closed = closed
        }

        public func contains(_ id: WindowID) -> Bool { live.contains(id) }
    }

    public struct State: Sendable, Equatable {
        /// `KeyboardData::window_id`.
        public var windowID: WindowID?
        /// `KeyboardState::current_repeat` (XKB keycode).
        public var currentRepeat: UInt32?
        /// `KeyboardState::repeat_token.is_some()`.
        public var timerArmed: Bool
        public var repeatInfo: RepeatInfo
        /// `SeatState::modifiers_pending` (GNOME modifiers-before-enter workaround).
        public var modifiersPending: Bool

        public init(
            windowID: WindowID? = nil,
            currentRepeat: UInt32? = nil,
            timerArmed: Bool = false,
            repeatInfo: RepeatInfo = .default,
            modifiersPending: Bool = false
        ) {
            self.windowID = windowID
            self.currentRepeat = currentRepeat
            self.timerArmed = timerArmed
            self.repeatInfo = repeatInfo
            self.modifiersPending = modifiersPending
        }

        public static let initial = State()
    }

    public enum Event: Sendable, Equatable {
        case enter(surface: WindowID)
        case leave(surface: WindowID)
        /// `keycode` is the XKB keycode (wire key + 8); `repeats` is `keymap.key_repeats(key)`.
        case pressed(keycode: UInt32, repeats: Bool)
        case released(keycode: UInt32, repeats: Bool)
        case modifiers
        case repeatInfo(rate: Int32, delayMs: Int32)
        /// The armed calloop repeat timer fired.
        case timer
    }

    public enum Effect: Sendable, Equatable {
        /// `key_input(window, key, state, repeat)`.
        case key(window: WindowID, keycode: UInt32, pressed: Bool, isRepeat: Bool)
        /// `WindowEvent::ModifiersChanged` for `window`.
        case modifiers(window: WindowID)
        /// (Re)arm the repeat timer to fire after `seconds` (`Timer::from_duration` / `ToDuration`).
        case armTimer(after: Double)
        /// Remove the armed repeat timer (`loop_handle.remove(token)`).
        case disarmTimer
    }

    /// `stop_repeat`: drops the current repeat and removes its timer.
    private static func stopRepeat(_ state: inout State, _ effects: inout Effects<Effect>) {
        state.currentRepeat = nil
        if state.timerArmed {
            state.timerArmed = false
            effects.push(.disarmTimer)
        }
    }

    /// `focused_window_id`: the focused window only while it is live and not closed; clears a
    /// stale `window_id` otherwise.
    public static func focusedWindowID(_ state: inout State, windows: Windows) -> WindowID? {
        guard let id = state.windowID else { return nil }
        if windows.live.contains(id) && !windows.closed.contains(id) { return id }
        state.windowID = nil
        return nil
    }

    public static func step(state: inout State, windows: Windows, event: Event) -> Effects<Effect> {
        var effects = Effects<Effect>.none
        switch event {
        case .enter(let surface):
            // Drop any repeat even when entering a surface the host does not own.
            stopRepeat(&state, &effects)
            guard windows.contains(surface) else {
                state.windowID = nil
                return effects
            }
            state.windowID = surface
            if state.modifiersPending {
                state.modifiersPending = false
                effects.push(.modifiers(window: surface))
            }
        case .leave(let surface):
            stopRepeat(&state, &effects)
            guard windows.contains(surface) else {
                if let current = state.windowID, current == surface || !windows.contains(current) {
                    state.windowID = nil
                }
                return effects
            }
            state.windowID = nil
        case .pressed(let keycode, let repeats):
            guard let window = focusedWindowID(&state, windows: windows) else {
                stopRepeat(&state, &effects)
                return effects
            }
            effects.push(.key(window: window, keycode: keycode, pressed: true, isRepeat: false))
            guard case .repeat(_, let delay) = state.repeatInfo, repeats else { return effects }
            stopRepeat(&state, &effects)
            state.currentRepeat = keycode
            state.timerArmed = true
            effects.push(.armTimer(after: delay))
        case .timer:
            guard state.timerArmed else { return effects }
            let focused = focusedWindowID(&state, windows: windows)
            guard let keycode = state.currentRepeat, let window = focused else {
                state.currentRepeat = nil
                state.timerArmed = false
                return effects
            }
            effects.push(.key(window: window, keycode: keycode, pressed: true, isRepeat: true))
            switch state.repeatInfo {
            case .repeat(let gap, _):
                effects.push(.armTimer(after: gap))
            case .disable:
                state.currentRepeat = nil
                state.timerArmed = false
            }
        case .released(let keycode, let repeats):
            if let window = focusedWindowID(&state, windows: windows) {
                effects.push(.key(window: window, keycode: keycode, pressed: false, isRepeat: false))
            }
            if state.repeatInfo != .disable && repeats && state.currentRepeat == keycode {
                stopRepeat(&state, &effects)
            }
        case .modifiers:
            if let window = focusedWindowID(&state, windows: windows) {
                effects.push(.modifiers(window: window))
            } else {
                state.modifiersPending = true
            }
        case .repeatInfo(let rate, let delayMs):
            let info = RepeatInfo.fromWayland(rate: rate, delayMs: delayMs)
            if info == .disable { stopRepeat(&state, &effects) }
            state.repeatInfo = info
        }
        return effects
    }
}
