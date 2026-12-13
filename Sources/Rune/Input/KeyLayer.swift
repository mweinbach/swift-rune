import Foundation

// =============================================================================
// Upstream 1e4bd1e79 — `El::key_layer` / `El::key_layer_up` popup key routing
// (crates/rune/src/el/focus.rs, runtime/input/focus/keys.rs, runtime/input/keys.rs,
// runtime/input/gesture.rs, runtime/input/directional_focus.rs).
// =============================================================================

/// The key layer boundary for the key-down currently being routed (`keys.rs` `layer_scope`).
///
/// `scope` is set only while focus is inside the active layer, so every focused-routing stage
/// (preview, `onKey`, default button, `onEscape`, Tab, focus groups, directional focus) stays
/// inside it. `tried` records that the boundary handler already heard this key (Escape runs it
/// early, before a field's blur or a modal's dismissal).
internal struct KeyLayerRouteState: Sendable, Equatable {
    var scope: Int? = nil
    var tried: Bool = false
}

public extension El {
    /// Keyboard layer for an open popup while another element keeps focus (`El::key_layer`).
    ///
    /// At most one key layer is active: the last mounted, non-exiting, input-reachable element in
    /// tree order (layers inside an `El.inert` subtree or behind an active modal are inactive).
    /// When focus is outside the active layer, key-down events route to `handler` first (before
    /// `El.onKeyPreview`, `El.onKey`, text editing, button Space/Return, Tab and scroll):
    /// returning `true` consumes the key, while `false` falls through to normal focused routing.
    /// When focus is inside the layer, normal focused routing runs inside the layer with `handler`
    /// at the layer boundary. Does not make this element focusable or a Tab stop.
    func keyLayer(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.keyLayer = handler
        return copy
    }

    /// Key-up counterpart to `El.keyLayer` (`El::key_layer_up`): receives key releases first when
    /// focus is outside the active key layer, or at the layer boundary after handlers inside the
    /// layer when focus is inside it. Returning `true` consumes the release; `false` falls through.
    /// Opts the window into key-up routing (`Runtime.wantsKeyUp`).
    func keyLayerUp(_ handler: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.keyLayerUp = handler
        return copy
    }
}

extension Runtime {
    /// Some element hears key releases (`El.onKeyUp` or `El.keyLayerUp`), so a host maps them to
    /// logical keys (`RuntimeCore::wants_key_up`; `prune.rs` counts `key_layer_up` since `1e4bd1e79`).
    public var wantsKeyUp: Bool {
        if onKeyUpCapture != nil || needsCommit { return true }
        return inputCandidates(\.keyUps).contains { index in
            let node = flatNodes[index]
            guard node.el.hasAuthoredHandlers else { return false }
            let h = node.el.handlers
            return h.onKeyUp != nil || h.keyLayerUp != nil
        }
    }

    /// The active key layer, if any: the last mounted, non-exiting, input-reachable node in tree
    /// order with `El.keyLayer` or `El.keyLayerUp` (`focus/keys.rs::active_key_layer`). Layers inside
    /// an `El.inert` subtree or behind an active modal are inactive.
    internal func activeKeyLayer() -> Int? {
        for i in inputCandidates(\.keyLayers).reversed() {
            guard flatNodes[i].el.hasAuthoredHandlers else { continue }
            let hasLayer = flatNodes[i].el.handlers.keyLayer != nil || flatNodes[i].el.handlers.keyLayerUp != nil
            guard hasLayer, hoverAllowed(i), !subtreeExiting(i) else { continue }
            return i
        }
        return nil
    }

    /// Whether node `i` is `layer` or inside it (`node_inside_layer`).
    internal func nodeInsideLayer(_ i: Int, _ layer: Int) -> Bool {
        guard flatNodes.indices.contains(i), flatNodes.indices.contains(layer) else { return false }
        return Self.keyLayerPathInside(flatNodes[i].path, flatNodes[layer].path)
    }

    /// Whether the focused element (including a scrolled-out virtual input) is `layer` or inside it.
    internal func focusInsideLayer(_ layer: Int) -> Bool {
        guard let p = focusedPath, flatNodes.indices.contains(layer) else { return false }
        return Self.keyLayerPathInside(p, flatNodes[layer].path)
    }

    private static func keyLayerPathInside(_ p: String, _ root: String) -> Bool {
        if p == root || root.isEmpty { return true }
        guard p.count > root.count, p.hasPrefix(root) else { return false }
        return p[p.index(p.startIndex, offsetBy: root.count)] == "/"
    }

    /// Whether node `i` is within the key-down's layer boundary (always, outside a layer).
    internal func keyLayerAllows(_ i: Int) -> Bool {
        guard let layer = keyLayerRoute.scope else { return true }
        return nodeInsideLayer(i, layer)
    }

    /// Runs `layer`'s `El.keyLayer` handler, returning whether it consumed `ev` (`run_key_layer`).
    internal func runKeyLayer(
        _ layer: Int,
        _ ev: KeyEvent,
        physicalKey: PhysicalKeyCode?,
        isRepeat: Bool,
        at now: Double
    ) -> Bool {
        guard flatNodes.indices.contains(layer), let f = flatNodes[layer].el.handlers.keyLayer else { return false }
        let prevDir = sync2921.activeKeyDirection
        sync2921.activeKeyDirection = flatNodes[layer].flow == .rtl ? .rtl : .ltr
        defer { sync2921.activeKeyDirection = prevDir }
        var tx = makeKeyTx(at: now, physicalKey: physicalKey, isRepeat: isRepeat, source: layer)
        let taken = invokeInputHandler(&tx, onFailure: true) { state, tx in f(&state, ev, &tx) }
        let consumed = Tx.took(taken, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: consumed && !tx.liveOnlyRequested, liveOnlyLabel: "keyLayer")
        return consumed
    }

    /// Opens the key-down's layer scope (`keys.rs`): with focus outside the active layer, the
    /// layer hears the key first and `true` means it took it. With focus inside, records the
    /// boundary so focused routing stays in the layer.
    internal func beginKeyLayerRoute(_ ev: KeyEvent, physicalKey: PhysicalKeyCode?, isRepeat: Bool, at now: Double) -> Bool {
        keyLayerRoute = KeyLayerRouteState()
        guard let layer = activeKeyLayer() else { return false }
        if focusInsideLayer(layer) {
            keyLayerRoute.scope = layer
            return false
        }
        return runKeyLayer(layer, ev, physicalKey: physicalKey, isRepeat: isRepeat, at: now)
    }

    /// Escape inside the layer reaches the boundary handler before a field's blur, a modal's
    /// dismissal or focus navigation (after the in-layer `El.onEscape` surface).
    internal func runKeyLayerEscape(_ ev: KeyEvent, physicalKey: PhysicalKeyCode?, isRepeat: Bool, at now: Double) -> Bool {
        guard ev.key == .escape, let layer = keyLayerRoute.scope, !keyLayerRoute.tried else { return false }
        keyLayerRoute.tried = true
        return runKeyLayer(layer, ev, physicalKey: physicalKey, isRepeat: isRepeat, at: now)
    }

    /// A key the focused element inside the layer passed on reaches the boundary handler before the
    /// window's `onKey`.
    internal func runKeyLayerBoundary(_ ev: KeyEvent, physicalKey: PhysicalKeyCode?, isRepeat: Bool, at now: Double) -> Bool {
        guard let layer = keyLayerRoute.scope, !keyLayerRoute.tried else { return false }
        keyLayerRoute.tried = true
        return runKeyLayer(layer, ev, physicalKey: physicalKey, isRepeat: isRepeat, at: now)
    }

    /// Runs `layer`'s `El.keyLayerUp` handler, logging and returning whether it consumed `ev`
    /// (`take_key_layer_up`).
    internal func takeKeyLayerUp(_ layer: Int, _ ev: KeyEvent, secure: Bool, at now: Double, why: UInt16) -> Bool {
        guard flatNodes.indices.contains(layer), let f = flatNodes[layer].el.handlers.keyLayerUp else { return false }
        let prevDir = sync2921.activeKeyDirection
        sync2921.activeKeyDirection = flatNodes[layer].flow == .rtl ? .rtl : .ltr
        defer { sync2921.activeKeyDirection = prevDir }
        var tx = makeKeyTx(at: now, physicalKey: inputMachines.activePhysicalKey, source: layer)
        let taken = invokeInputHandler(&tx, onFailure: true) { state, tx in f(&state, ev, &tx) }
        let consumed = Tx.took(taken, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: consumed, why: why)
        if consumed {
            recordEvent(secure ? "key-up [redacted]" : "key-up \(ev.key)")
        }
        return consumed
    }
}
