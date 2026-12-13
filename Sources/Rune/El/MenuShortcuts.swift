// crates/rune/src/el/handlers/observers.rs and runtime/input/focus/access_keys.rs

enum MenuKeyRoute { case activation, eager, fallback }

extension ElementHandlers {
    public var menuBarKey: ((inout State, KeyEvent, inout Tx) -> Bool)? {
        get { menuKeys[.activation]?.action() }
        set { menuKeys[.activation] = newValue.map(KeyHandler.init) }
    }

    public var menuShortcut: ((inout State, KeyEvent, inout Tx) -> Bool)? {
        get { menuKeys[.eager]?.action() }
        set { menuKeys[.eager] = newValue.map(KeyHandler.init) }
    }

    public var menuShortcutFallback: ((inout State, KeyEvent, inout Tx) -> Bool)? {
        get { menuKeys[.fallback]?.action() }
        set { menuKeys[.fallback] = newValue.map(KeyHandler.init) }
    }
}

extension El {
    /// Window-wide menu shortcut before text, control and app key handling.
    /// Repeats and IME composition bypass this route.
    public func onMenuShortcut(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        onMenuShortcutHandler(KeyHandler(handler))
    }

    public func onMenuShortcutHandler(_ handler: KeyHandler) -> Self {
        var copy = self
        copy.handlers.menuKeys[.eager] = handler
        return copy
    }

    /// Menu shortcut for an unhandled key after the focused control and app.
    /// Repeats and IME composition bypass this route.
    public func onMenuShortcutFallback(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        onMenuShortcutFallbackHandler(KeyHandler(handler))
    }

    public func onMenuShortcutFallbackHandler(_ handler: KeyHandler) -> Self {
        var copy = self
        copy.handlers.menuKeys[.fallback] = handler
        return copy
    }
}
