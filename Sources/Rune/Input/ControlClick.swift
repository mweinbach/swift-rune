/// The primary button is paired by its physical down event. Releasing Control
/// or moving over a different element before mouse-up cannot change the route.
internal enum ControlClickRoute {
    case ordinary, primary, secondary
}

public extension El {
    /// Keep Control + primary down as a primary press on macOS. Descendants
    /// inherit the choice up to a modal boundary.
    func controlClickPresses(_ enabled: Bool = true) -> Self {
        if !enabled && !hasAuthoredHandlers { return self }
        var copy = self
        copy.handlers.controlClickPresses = enabled
        return copy
    }

    func onMiddlePress(_ handler: TxHandler) -> Self { onMiddlePress(handler.action()) }

    func onMiddlePress(_ handler: @escaping (inout State) -> Void) -> Self {
        onMiddlePress(TxHandler(handler))
    }
}

extension Runtime {
    internal func controlClickPresses(at point: Vec2) -> Bool {
        let point = pointerPositionLocked ? pointerPosition : point
        guard blockingModal(at: point) == nil, let hit = hitTest(at: point, predicate: { _ in true }) else { return false }
        var current: Int? = hit.node.index
        while let i = current, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if node.isHidden || subtreeExiting(i) || !hoverAllowed(i) { return false }
            if node.el.hasAuthoredHandlers && node.el.handlers.controlClickPresses { return true }
            if node.el.isModal { return false }
            current = node.ancestorIndex
        }
        return false
    }

    /// Mouse input from desktop and web hosts uses matched down and up
    /// events, including secondary release. Swift's direct pointerDown API
    /// retains its immediate secondary action for scripted clients.
    internal func hostPointerDown(
        at point: Vec2, button: PointerButton, mods: Mods, controlClickIsSecondary: Bool, at now: Double
    ) {
        if button == .primary {
            inputMachines.controlClick = controlClickIsSecondary && mods.ctrl
                ? (controlClickPresses(at: point) ? .primary : .secondary) : .ordinary
        }
        if button == .secondary || (button == .primary && inputMachines.controlClick == .secondary) {
            secondaryDown(at: point, mods: mods, at: now)
        } else {
            pointerDown(at: point, button: button, mods: mods, at: now)
        }
    }

    internal func hostPointerUp(at point: Vec2, button: PointerButton, mods: Mods, at now: Double) {
        let remapped = button == .primary && inputMachines.controlClick == .secondary
        if button == .primary { inputMachines.controlClick = .ordinary }
        if button == .secondary || remapped {
            secondaryUp(at: point, mods: mods, at: now)
        } else {
            pointerUp(at: point, button: button, mods: mods, at: now)
        }
    }
}
