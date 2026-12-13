import RuneMotion

/// Touchscreen releases and synthesized desktop trackpad momentum share
/// the same decay curve but have distinct thresholds at the end of a coast.
enum CoastOrigin: Sendable {
    case finger, trackpad

    static let minimumTouchFling: Float = 250

    static func fingerRelease(_ velocity: Float) -> Float {
        velocity.isFinite && abs(velocity) >= minimumTouchFling ? velocity : 0
    }

    var stopVelocity: Float { self == .finger ? 10 : 1 }

    func stopped(_ velocity: Float) -> Bool {
        switch self {
        case .finger: abs(velocity) < stopVelocity
        case .trackpad: abs(velocity) <= stopVelocity
        }
    }
}

/// Finger-space momentum captured before halting a viewport. A slow tail
/// should stay tappable even when a gesture was still technically coasting.
struct CaughtScroll: Equatable {
    let id: NodeId
    let horizontal: Bool
    let velocity: Float

    func releaseVelocity(_ release: Float, down: Double, lift: Double) -> Float {
        guard release.isFinite, velocity.isFinite, down.isFinite, lift.isFinite,
              (0...0.45).contains(lift - down), abs(release) >= CoastOrigin.minimumTouchFling,
              velocity != 0, velocity.sign == release.sign else { return release }
        return (release + velocity * 0.5).clamped(to: -8000...8000)
    }
}

extension Runtime {
    /// Re-grabbing a stretched viewport should resume the original finger
    /// travel without applying the nonlinear rubber band to it twice.
    func touchPanOrigin(_ path: String, horizontal: Bool) -> Double {
        let axis = horizontal ? 0 : 1
        let offset = preciseScrollOffset(path: path)[axis]
        guard allowsRubberBand(path: path, horizontal: horizontal) else { return offset }
        return TrackpadMomentum.invRubberBand(offset, max: preciseScrollMax(path: path)[axis])
    }

    func caughtScroll(vertical: Int?, across: Int?) -> CaughtScroll? {
        func active(_ i: Int?, _ horizontal: Bool) -> CaughtScroll? {
            guard let i else { return nil }
            let node = flatNodes[i]
            let path = node.path
            let axis = horizontal ? 0 : 1
            let offset = preciseScrollOffset(path: path)[axis]
            let maximum = preciseScrollMax(path: path)[axis]
            let coast = horizontal ? slice2State.scrollHorizontalVelocities[path] ?? 0
                : slice2State.scrollModes[path]?.coast() ?? 0
            let v = coast.isFinite ? coast : 0
            guard abs(v) >= 120 || offset < -0.5 || offset > maximum + 0.5 else { return nil }
            return CaughtScroll(id: node.nodeId, horizontal: horizontal,
                                velocity: horizontal && scrollFlow(at: i) == .rtl ? v : -v)
        }
        if let across, let last = slice2State.touchScroll, last.horizontal,
           last.id == flatNodes[across].nodeId {
            return active(across, true) ?? active(vertical, false)
        }
        return active(vertical, false) ?? active(across, true)
    }

    /// Never swallow a drag thumb, a window control, or a hit on a separate
    /// layer that only passes wheel events through to the moving viewport.
    func shouldCatch(_ motion: CaughtScroll, at pos: Vec2) -> Bool {
        guard !autoscrollActive, !pointerCaptured, pressedPath == nil,
              !selectionState.isDraggingSelection, blockingModal(at: pos) == nil,
              !isBareTitlebarDragRegion(at: pos) else { return false }
        guard let path = primaryTargetPath(at: pos), let target = nodeByPath[path] else {
            return pos.y >= kitHooks.titlebar.nativeBand
        }
        guard bareResizeEdge(flatNodes[target]) == nil, let owner = nodeIndexById[motion.id] else {
            return false
        }
        var current: Int? = target
        while let i = current {
            if i == owner { return true }
            let node = flatNodes[i]
            if claimDragsWithPrimary(i) ||
                (node.el.handlers.touchAtOnce && node.el.appDragSource?.payload != nil) {
                return false
            }
            current = node.parentIndex
        }
        return false
    }
}
