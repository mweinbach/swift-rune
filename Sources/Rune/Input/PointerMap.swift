/// Invert an application's presentation transform for pointer input.
/// The callback receives logical window points before zoom. Returning nil
/// means the point misses the presented surface.
public typealias PointerMap<State> = (State, Vec2) -> Vec2?

@inline(__always)
private func finitePoint(_ point: Vec2) -> Vec2? {
    point.x.isFinite && point.y.isFinite ? point : nil
}

extension Runtime {
    /// Installs a state-dependent map for window events. View-space entry
    /// points, popup rectangles and file drops retain their existing units.
    public func setPointerMap(_ transform: @escaping PointerMap<State>) {
        inputHooks.pointerMap = transform
    }

    public func clearPointerMap() { windowInputHooks?.pointerMap = nil }
    public func hasPointerMap() -> Bool { windowInputHooks?.pointerMap != nil }

    func installPointerMap(_ transform: PointerMap<State>?) {
        if let transform { setPointerMap(transform) } else { clearPointerMap() }
    }

    /// The renderer can keep a safe scale while a native window is being
    /// resized. An invalid physical scale has no inverse for input.
    func noteInputWindowScale(_ scale: Float) {
        if !(scale.isFinite && scale > 0) { inputHooks.invalidWindowScale = true }
        else { windowInputHooks?.invalidWindowScale = false }
    }

    public func mapWindowPoint(_ x: Float, _ y: Float) -> Vec2? {
        guard let point = finitePoint(Vec2(x, y)) else { return nil }
        if let transform = windowInputHooks?.pointerMap {
            return transform(state, point).flatMap(finitePoint)
        }
        let factor = zoom()
        guard factor.isFinite && factor > 0 else { return nil }
        return finitePoint(Vec2(x / factor, y / factor))
    }

    public func mapWindowPoint(_ point: Vec2) -> Vec2? { mapWindowPoint(point.x, point.y) }

    /// Physical pixels are divided by the native scale before calling a
    /// custom map. The default path uses the combined scale exactly once.
    public func mapPhysicalPoint(_ x: Double, _ y: Double) -> Vec2? {
        guard x.isFinite, y.isFinite, windowInputHooks?.invalidWindowScale != true else { return nil }
        let transform = windowInputHooks?.pointerMap
        let factor = transform == nil ? inputScale() : windowScale()
        guard factor.isFinite && factor > 0,
              let point = finitePoint(Vec2(Float(x) / factor, Float(y) / factor)) else { return nil }
        if let transform { return transform(state, point).flatMap(finitePoint) }
        return point
    }

    /// A native host may have already decoded the normal zoom-adjusted
    /// coordinates. Recover window points only when a custom map is active.
    func mapHostViewPoint(_ point: Vec2) -> Vec2? {
        guard hasPointerMap() else { return finitePoint(point) }
        let factor = zoom()
        return mapWindowPoint(point.x * factor, point.y * factor)
    }

    @discardableResult
    func observePointerLeave(at now: Double) -> Bool {
        guard !pointerPositionLocked,
              pointer() != nil || hoveredPath != nil || appDragState.hasHover else { return false }
        if inputMachines.pressedLeft && !appDragState.hasHover { return false }
        pointerLeave(at: now)
        if inputMachines.pressedLeft {
            pressedPointerInside = false
            inputMachines.pressedStillInside = false
            if hoveredPath != nil {
                hoveredPath = nil
                hoveredKey = nil
                hoveredLink = nil
                _ = dispatchHoverCallbacks(to: nil, at: now)
            }
        }
        return true
    }

    @discardableResult
    func observeMappedPointer(_ point: Vec2?, mods: Mods, at now: Double) -> Bool {
        guard let point else { return observePointerLeave(at: now) }
        return observePointer(at: point, mods: mods, at: now)
    }

    @discardableResult
    public func windowPointerMove(_ x: Float, _ y: Float, at now: Double? = nil) -> Bool {
        observeMappedPointer(mapWindowPoint(x, y), mods: inputMachines.currentMods, at: now ?? currentTime)
    }

    @discardableResult
    public func windowPointerMove(to point: Vec2, mods: Mods? = nil, at now: Double? = nil) -> Bool {
        observeMappedPointer(mapWindowPoint(point), mods: mods ?? inputMachines.currentMods, at: now ?? currentTime)
    }

    /// A mapped surface can vanish while a button is held. Finish a drag at
    /// the last valid view position, without synthesizing an in-bounds click.
    @discardableResult
    func releaseOffPlane(_ button: PointerButton, mods: Mods, at now: Double) -> Bool {
        if pointerPositionLocked {
            buttonUp(at: .zero, button: button, mods: mods, at: now)
            return true
        }
        let active = pointerCaptured || pressing() || pressActivations.held(button) != nil
            || slice2State.autoscroll.active != nil
            || selectionState.isDraggingSelection || pressedLink != nil
        let previous = pointer()
        _ = observePointerLeave(at: now)
        guard active else { return false }
        if button == .secondary { secondaryAbandon() }
        if pressedLink?.button == button { pressedLink = nil }
        if pressedPath == nil && selectionState.isDraggingSelection {
            cancelPointer(at: now)
        } else if let last = previous {
            pointerPosition = last
            pressedPointerInside = false
            inputMachines.pressedStillInside = false
            buttonUp(at: last, button: button, mods: mods, at: now)
        } else {
            cancelPointer(at: now)
        }
        if !pressing() && !pointerCaptured { pointerLeave(at: now) }
        return true
    }

    @discardableResult
    func dispatchMappedButton(_ point: Vec2?, button: PointerButton, pressed: Bool, mods: Mods, at now: Double) -> Bool {
        guard let point else {
            if pressed {
                _ = observePointerLeave(at: now)
                return false
            }
            return releaseOffPlane(button, mods: mods, at: now)
        }
        if pressed {
            buttonDown(at: point, button: button, mods: mods, at: now)
        } else {
            restorePointerAfterReentry(point)
            buttonUp(at: point, button: button, mods: mods, at: now)
        }
        return true
    }

    private func restorePointerAfterReentry(_ point: Vec2) {
        guard inputMachines.pressedLeft else { return }
        inputMachines.pressedLeft = false
        if let path = pressedPath {
            pressedPointerInside = pressRestingContains(path: path, at: point)
            inputMachines.pressedStillInside = pressedPointerInside
        }
    }

    /// Route after the raw window hook. A macOS Control-click retains the
    /// button selected at press time, even if the release misses the surface.
    @discardableResult
    func dispatchMappedHostButton(
        at point: Vec2?, button: PointerButton, pressed: Bool, mods: Mods,
        controlClickIsSecondary: Bool = false, at now: Double
    ) -> Bool {
        guard let point else {
            if pressed {
                _ = observePointerLeave(at: now)
                return false
            }
            let secondary = button == .primary && inputMachines.controlClick == .secondary
            if button == .primary { inputMachines.controlClick = .ordinary }
            return releaseOffPlane(secondary ? .secondary : button, mods: mods, at: now)
        }
        if pressed {
            hostPointerDown(at: point, button: button, mods: mods,
                            controlClickIsSecondary: controlClickIsSecondary, at: now)
        } else {
            restorePointerAfterReentry(point)
            hostPointerUp(at: point, button: button, mods: mods, at: now)
        }
        return true
    }

    @discardableResult
    public func windowPointerDown(_ x: Float, _ y: Float, at now: Double? = nil) -> Bool {
        windowButtonDown(x, y, .primary, at: now)
    }

    @discardableResult
    public func windowPointerUp(_ x: Float, _ y: Float, at now: Double? = nil) -> Bool {
        windowButtonUp(x, y, .primary, at: now)
    }

    @discardableResult
    public func windowSecondaryDown(_ x: Float, _ y: Float, at now: Double? = nil) -> Bool {
        windowButtonDown(x, y, .secondary, at: now)
    }

    @discardableResult
    public func windowSecondaryUp(_ x: Float, _ y: Float, at now: Double? = nil) -> Bool {
        windowButtonUp(x, y, .secondary, at: now)
    }

    @discardableResult
    public func windowButtonDown(_ x: Float, _ y: Float, _ button: PointerButton, mods: Mods? = nil, at now: Double? = nil) -> Bool {
        dispatchMappedButton(mapWindowPoint(x, y), button: button, pressed: true, mods: mods ?? inputMachines.currentMods, at: now ?? currentTime)
    }

    @discardableResult
    public func windowButtonUp(_ x: Float, _ y: Float, _ button: PointerButton, mods: Mods? = nil, at now: Double? = nil) -> Bool {
        dispatchMappedButton(mapWindowPoint(x, y), button: button, pressed: false, mods: mods ?? inputMachines.currentMods, at: now ?? currentTime)
    }

    @discardableResult
    public func windowWheel(_ x: Float, _ y: Float, _ dy: Float, at now: Double? = nil) -> Bool {
        windowWheelXY(x, y, 0, dy, at: now)
    }

    /// The hit position follows the surface. Deltas stay in zoom-adjusted
    /// view points, including when the surface is tilted or foreshortened.
    @discardableResult
    public func windowWheelXY(_ x: Float, _ y: Float, _ dx: Float, _ dy: Float, at now: Double? = nil) -> Bool {
        guard dx.isFinite && dy.isFinite, let point = mapWindowPoint(x, y) else { return false }
        let factor = zoom()
        guard factor.isFinite && factor > 0 else { return false }
        wheelXY(point.x, point.y, dx / factor, dy / factor, now: now ?? currentTime)
        return true
    }

    @discardableResult
    public func windowTouch(id: UInt64, phase: TouchPhase, at point: Vec2, time: Double) -> Bool {
        dispatchMappedTouch(id: id, phase: phase, at: mapWindowPoint(point), time: time)
    }

    @discardableResult
    public func windowTouch(_ id: UInt64, _ phase: TouchPhase, _ x: Float, _ y: Float, _ time: Double) -> Bool {
        windowTouch(id: id, phase: phase, at: Vec2(x, y), time: time)
    }
}
