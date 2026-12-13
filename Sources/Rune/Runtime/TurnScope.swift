// crates/rune/src/app/hooks.rs and runtime/shared_state.rs
struct WindowTurnHooks<State> {
    let enter: (inout State, String?) -> Void
    let leave: (inout State, String?) -> Void

    // A dev snapshot is restored before the window runtime exists.
    static func restore(_ state: inout State, hooks: Self?, _ body: (inout State) -> Void) {
        hooks?.enter(&state, nil)
        defer { hooks?.leave(&state, nil) }
        body(&state)
    }
}

extension App {
    /// Bracket every call into the model, including views, input and shared
    /// window callbacks. Installing either form replaces any previous scope.
    public func turnScope(
        enter: @escaping (inout State) -> Void,
        leave: @escaping (inout State) -> Void
    ) -> Self {
        turnScopeWithKey(enter: { state, _ in enter(&state) }, leave: { state, _ in leave(&state) })
    }

    /// The key matches Cx.windowKey and Tx.windowKey. The same key is passed
    /// to both hooks, even if the body changes the window key or reports a panic.
    public func turnScopeWithKey(
        enter: @escaping (inout State, String?) -> Void,
        leave: @escaping (inout State, String?) -> Void
    ) -> Self {
        var copy = self
        copy.turnScopeHook = nil
        copy.turnHooks = WindowTurnHooks(enter: enter, leave: leave)
        return copy
    }
}

extension AppWindowSpec {
    public func turnScope(
        enter: @escaping (inout State) -> Void,
        leave: @escaping (inout State) -> Void
    ) -> Self {
        turnScopeWithKey(enter: { state, _ in enter(&state) }, leave: { state, _ in leave(&state) })
    }

    public func turnScopeWithKey(
        enter: @escaping (inout State, String?) -> Void,
        leave: @escaping (inout State, String?) -> Void
    ) -> Self {
        var copy = self
        let hooks = WindowTurnHooks(enter: enter, leave: leave)
        copy.appSpec.turnHooks = hooks
        // The original App builder can have its own scope. Apply a spec
        // override after its runtime configuration, including on macOS.
        let configure = configureRuntime
        copy.configureRuntime = { object in
            configure?(object)
            guard let runtime = object as? Runtime<State> else { return }
            runtime.turnScope = nil
            runtime.turnHooks = hooks
        }
        copy.desktopBuilder = desktopBuilder?.turnScopeWithKey(enter: enter, leave: leave)
        return copy
    }
}

extension Runtime {
    // Bind on entry. A view, its poll and every handler in a frame see the
    // same active state. A nested dispatch on this runtime reuses the turn.
    @inline(__always) internal func enterWindowTurn() {
        webModelAccess?.depth += 1
        guard turnHooks != nil || overlayTurn != nil else { return }
        turnDepth += 1
        guard turnDepth == 1 else { return }
        overlayTurn?(true)
        guard let hooks = turnHooks else { return }
        if sharedStateLink != nil { syncSharedStateRevision() }
        activeTurnKey = windowKey
        runningTurnHook = true
        hooks.enter(&state, activeTurnKey)
        runningTurnHook = false
    }

    @inline(__always) internal func leaveWindowTurn() {
        // The leave hook still has an exclusive borrow after turnDepth reaches zero.
        defer { webModelAccess?.depth -= 1 }
        guard turnHooks != nil || overlayTurn != nil else { return }
        precondition(turnDepth > 0)
        turnDepth -= 1
        guard turnDepth == 0 else { return }
        defer { overlayTurn?(false) }
        guard let hooks = turnHooks else { return }
        runningTurnHook = true
        hooks.leave(&state, activeTurnKey)
        runningTurnHook = false
        activeTurnKey = nil
        // Never publish the per-window state while it is swapped in. Hooks
        // alone can update bookkeeping, but must not invalidate every peer.
        if let peer = sharedStateLink as? SharedStatePeer<State> {
            peer.shared.publish(state, from: peer, notify: turnNeedsNotification)
        }
        turnNeedsNotification = false
    }

    /// State handed to callbacks that can be entered directly by a host.
    /// Both normal returns and throwing callbacks unwind the scope.
    internal var turnState: State {
        _read {
            enterWindowTurn()
            defer { leaveWindowTurn() }
            yield state
        }
        _modify {
            enterWindowTurn()
            defer { leaveWindowTurn() }
            yield &state
        }
    }

    /// Browser surfaces can finish a frame outside Runtime.frame.
    internal func inspectDrawn(_ inspector: ((Runtime<State>) -> Void)?) {
        guard let inspector else { return }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        inspector(self)
    }

    internal func withTurnRead<Result>(_ body: (State) throws -> Result) rethrows -> Result {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        return try body(state)
    }
}
