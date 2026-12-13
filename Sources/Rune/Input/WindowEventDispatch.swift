// crates/rune/src/window/host/{app,events/window/mod}.rs

public typealias WindowEventHandler<State> = (inout State, WindowEvent, inout Tx) -> Bool

struct WindowEventOutcome: Equatable {
    var consumed = false
    var redraw = false
    var syncHost = false
}

/// Lazily allocated because most windows do not register a native input hook.
final class WindowInputHooks<State> {
    var handler: WindowEventHandler<State>?
    var pointerMap: PointerMap<State>?
    var invalidWindowScale = false
    var lastPosition: Vec2?
    var cursor: Cursor?
    var modifiers: Mods = .none
    var scale: Double?
}

extension Tx {
    fileprivate static let windowDragAction = "window.drag"
    fileprivate static let windowCursorAction = "window.cursor"

    fileprivate struct CursorChange {
        let cursor: Cursor?
    }

    /// Begin moving the native window during a primary press.
    public mutating func dragWindow() {
        runtimeActions[Self.windowDragAction] = true
    }

    /// Override the element cursor until the pointer leaves the window.
    /// Pass `nil` to return to element-driven cursor selection immediately.
    public mutating func setCursor(_ cursor: Cursor?) {
        runtimeActions[Self.windowCursorAction] = CursorChange(cursor: cursor)
    }

    fileprivate var changesWindow: Bool {
        if pointerModeSet != nil || dragResizeWindowEdge != nil || windowTitle != nil
            || minimizeOrder != nil || quitRequested || cancelPointerRequested
            || toggleMaximizedRequested || toggleFullScreenRequested || setFullScreenRequest != nil {
            return true
        }
        return resizeAnchorRequest != nil || windowSizeLimitsRequest != nil || windowAspectRatioRequest != nil
            || hasWindowAppearanceRequest || documentEditedRequest != nil || representedFileRequest != nil
            || !openFilesRequests.isEmpty || !openUrlThenRequests.isEmpty
            || !historyRequests.isEmpty || confirmLeaveRequest != nil
    }
}

extension Runtime {
    var inputHooks: WindowInputHooks<State> {
        if let windowInputHooks { return windowInputHooks }
        let hooks = WindowInputHooks<State>()
        windowInputHooks = hooks
        return hooks
    }

    var onWindowEvent: WindowEventHandler<State>? {
        get { windowInputHooks?.handler }
        set {
            if newValue != nil || windowInputHooks != nil { inputHooks.handler = newValue }
        }
    }

    var hookPointer: Vec2? {
        get { windowInputHooks?.lastPosition }
        set {
            if newValue != nil || windowInputHooks != nil { inputHooks.lastPosition = newValue }
        }
    }

    var cursorOverride: Cursor? { windowInputHooks?.cursor }

    func clearWindowPointer() {
        windowInputHooks?.lastPosition = nil
        windowInputHooks?.cursor = nil
    }

    func applyWindowInput(_ tx: Tx) {
        if tx.runtimeActions[Tx.windowDragAction] != nil { kitHooks.titlebar.action = .drag }
        if let change = tx.runtimeActions[Tx.windowCursorAction] as? Tx.CursorChange {
            inputHooks.cursor = change.cursor
        }
    }

    func changesWindowPointer(_ tx: Tx) -> Bool {
        if tx.runtimeActions[Tx.windowDragAction] != nil { return true }
        if let mode = tx.pointerModeSet, mode != requestedPointerMode { return true }
        if let change = tx.runtimeActions[Tx.windowCursorAction] as? Tx.CursorChange {
            return change.cursor != cursorOverride
        }
        return false
    }

    /// A hook can consume all motion. The following button must still report
    /// the most recent native position, independently of widget hover.
    var windowHookPosition: Vec2? {
        if let hookPointer { return hookPointer }
        guard pointerPosition.x >= 0, pointerPosition.y >= 0 else { return nil }
        let factor = zoom()
        return Vec2(pointerPosition.x * factor, pointerPosition.y * factor)
    }

    @discardableResult
    func runWindowEvent(_ event: WindowEvent, at now: Double? = nil) -> WindowEventOutcome {
        guard let hooks = windowInputHooks, let handler = hooks.handler else { return WindowEventOutcome() }
        switch event {
        case .pointerMoved(let x, let y, _, _, _): hooks.lastPosition = Vec2(x, y)
        case .pointerLeft: clearWindowPointer()
        case .modifiersChanged(let mods): hooks.modifiers = mods
        case .scaleFactorChanged(let scale): hooks.scale = scale
        default: break
        }
        var result = WindowEventOutcome()
        var liveOnly = false
        let stale = updateIf(at: now) { state, tx in
            let initialActions = tx.runtimeActions.count
            result.consumed = handler(&state, event, &tx)
            liveOnly = tx.liveOnlyRequested
            result.syncHost = tx.runtimeActions.count != initialActions || tx.changesWindow
            return result.consumed && !liveOnly
        }
        result.redraw = stale || (result.consumed && liveOnly)
        return result
    }

    /// Synchronize shell requests even when the event passes through. Native hosts
    /// can synchronously move/resize a window only while handling the button press.
    func interceptWindowEvent(
        _ event: WindowEvent, at now: Double,
        redraw: (() -> Void)? = nil,
        synchronize: () -> Bool
    ) -> Bool {
        let result = runWindowEvent(event, at: now)
        if result.redraw {
            redraw?()
            waker.wake()
        }
        let left = if case .pointerLeft = event { true } else { false }
        if result.syncHost || left, !synchronize() { return true }
        return result.consumed && event.isConsumable
    }
}
