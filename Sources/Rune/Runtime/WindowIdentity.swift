// crates/rune/src/runtime/system_settings.rs and el/tx/window.rs
extension Cx {
    public var windowKey: String? { envState.windowKey }
}

extension Tx {
    static let userCloseSlot = "window.userClose"

    mutating func requestUserClose() { runtimeActions[Self.userCloseSlot] = true }

    static let windowKeySlot = "window.key"
    static let windowFocusSlot = "window.focus"
    public var windowKey: String? { runtimeActions[Self.windowKeySlot] as? String }

    /// Request focus without opening hidden or unknown windows. The last
    /// request across the primary and its child windows takes precedence.
    public mutating func focusWindow(_ key: String) {
        runtimeActions[Self.windowFocusSlot] = (order: windowRequestOrder(), key: key)
    }
}

extension Runtime {
    public func takeUserCloseRequest() -> Bool {
        defer { userCloseRequested = false }
        return userCloseRequested
    }

    public func setWindowKey(_ key: String?) {
        guard windowKey != key else { return }
        windowKey = key
        // Keep environment-dependent memo and retained subtree versions
        // distinct even when a runtime returns to a previously used key.
        cxSettings.languagesGen &+= 1
        markNeedsCommit()
    }

    func queueFocusWindow(_ request: (order: UInt64, key: String)) {
        if request.order >= (pendingWindowFocus?.order ?? 0) { pendingWindowFocus = request }
    }

    public func takeFocusWindow() -> (order: UInt64, key: String)? {
        defer { pendingWindowFocus = nil }
        return pendingWindowFocus
    }
}
