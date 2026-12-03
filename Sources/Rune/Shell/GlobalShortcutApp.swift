import Foundation

// Hold-to-talk and modifier double-press public API (`shortcuts/mod.rs` `App`/`AppHandle`
// methods added by b95c7652a).

extension App {
    /// Registers a startup global shortcut that reports both press and release phases (for
    /// hold-to-talk). Unregistering while held synthesizes a clean `.released`
    /// (`App::global_shortcut_hold`).
    public func globalShortcutHold(
        _ accelerator: String,
        handler: @escaping @Sendable (inout State, GlobalShortcutEvent, inout Tx) -> Void
    ) -> App<State> {
        enqueueGlobalHold(accelerator, details: .hold(), handler: handler)
    }

    /// Like `globalShortcutHold`, with a stable desktop `id` and user-facing `description` for
    /// Wayland's GlobalShortcuts portal (`App::global_shortcut_hold_named`).
    public func globalShortcutHoldNamed(
        _ accelerator: String,
        id: String,
        description: String,
        handler: @escaping @Sendable (inout State, GlobalShortcutEvent, inout Tx) -> Void
    ) -> App<State> {
        enqueueGlobalHold(accelerator, details: .namedHold(id, description), handler: handler)
    }

    /// Registers a startup modifier double-press shortcut, e.g. `ShortcutModifier.alt` or
    /// `DoublePress(.rightAlt).within(.milliseconds(300))` (`App::global_double_press`).
    ///
    /// Fires when the modifier is tapped twice within its interval without any intervening key.
    /// Backends without modifier-only support (Wayland's portal) report `.unsupported` via
    /// `AppHandle.takeShortcutErrors()`.
    public func globalDoublePress(
        _ trigger: some DoublePressConvertible,
        handler: @escaping @Sendable (inout State, inout Tx) -> Void
    ) -> App<State> {
        let copy = self
        copy.sharedHandle.shared.shortcuts.enqueuePending(
            .success(.doublePress(trigger.doublePress)), details: .default, handler: .press(handler)
        )
        return copy
    }

    /// Like `globalDoublePress`, delivering `.pressed` when the second tap starts and `.released`
    /// when the modifier is released (hold-to-talk after double-tap) (`App::global_double_press_hold`).
    public func globalDoublePressHold(
        _ trigger: some DoublePressConvertible,
        handler: @escaping @Sendable (inout State, GlobalShortcutEvent, inout Tx) -> Void
    ) -> App<State> {
        let copy = self
        copy.sharedHandle.shared.shortcuts.enqueuePending(
            .success(.doublePress(trigger.doublePress)), details: .hold(), handler: .phase(handler)
        )
        return copy
    }

    private func enqueueGlobalHold(
        _ accelerator: String,
        details: ShortcutDetails,
        handler: @escaping @Sendable (inout State, GlobalShortcutEvent, inout Tx) -> Void
    ) -> App<State> {
        let copy = self
        let parsed = Result { try ParsedShortcut.parseOn(accelerator) }
            .mapError { err -> ShortcutError in
                (err as? ShortcutError) ?? .invalidAccelerator(accelerator)
            }
        copy.sharedHandle.shared.shortcuts.enqueuePending(
            parsed.map(ShortcutTrigger.chord), details: details, handler: .phase(handler)
        )
        return copy
    }
}

extension AppHandle {
    /// Registers a global shortcut that delivers both `.pressed` on key-down and `.released` on
    /// key-up (for hold-to-talk). Unregistering while held synthesizes a clean `.released`
    /// (`AppHandle::register_hold_shortcut`).
    @discardableResult
    public func registerHoldShortcut(
        _ shortcut: ParsedShortcut,
        _ handler: @escaping @Sendable (_ state: inout State, _ event: GlobalShortcutEvent, _ tx: inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        shared.shortcuts.register(trigger: .chord(shortcut), details: .hold(), handler: .phase(handler))
    }

    /// Like `registerHoldShortcut`, with a stable desktop `id` and user-facing `description` for
    /// Wayland's GlobalShortcuts portal (`AppHandle::register_hold_shortcut_named`).
    @discardableResult
    public func registerHoldShortcutNamed(
        _ shortcut: ParsedShortcut,
        id: String,
        description: String,
        _ handler: @escaping @Sendable (_ state: inout State, _ event: GlobalShortcutEvent, _ tx: inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        shared.shortcuts.register(trigger: .chord(shortcut), details: .namedHold(id, description), handler: .phase(handler))
    }

    /// Registers a global modifier double-press shortcut (default 350 ms interval, configurable via
    /// `DoublePress.within(_:)`). Cancelled if another key is pressed in between. Returns
    /// `.unsupported` on backends without modifier-only support (`AppHandle::register_double_press`).
    @discardableResult
    public func registerDoublePress(
        _ trigger: some DoublePressConvertible,
        _ handler: @escaping @Sendable (_ state: inout State, _ tx: inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        shared.shortcuts.register(trigger: .doublePress(trigger.doublePress), details: .default, handler: .press(handler))
    }

    /// Like `registerDoublePress`, delivering `.pressed` on the second modifier press and
    /// `.released` when that modifier is released (`AppHandle::register_double_press_hold`).
    @discardableResult
    public func registerDoublePressHold(
        _ trigger: some DoublePressConvertible,
        _ handler: @escaping @Sendable (_ state: inout State, _ event: GlobalShortcutEvent, _ tx: inout Tx) -> Void
    ) -> Result<UInt32, ShortcutError> {
        shared.shortcuts.register(trigger: .doublePress(trigger.doublePress), details: .hold(), handler: .phase(handler))
    }
}
