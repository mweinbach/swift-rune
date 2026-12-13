extension El {
    /// Opts a horizontal-only scroller into ordinary vertical mouse-wheel input.
    /// A closer vertical viewport with room and an active page wheel run both take precedence.
    public var scrollXWheelEnabled: Bool { _cold?.scrollXWheelEnabled ?? false }

    @discardableResult
    public func scrollXWheel(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.setScrollXWheel(enabled)
        return copy
    }

    public mutating func setScrollXWheel(_ enabled: Bool) {
        guard enabled || _cold != nil else { return }
        ensureCold().scrollXWheelEnabled = enabled
    }
}

extension Runtime {
    /// Select an axis after handlers decline a wheel delta. A diagonal trackpad opening
    /// waits for one point of travel, retaining both fractions. A pure axis starts immediately.
    internal func pickWheelAxis(gesture: AttemptToken, dx: Float, dy: Float, event ev: WheelEvent,
                                phased: Bool, rubberBand: Bool, at point: Vec2,
                                start: WheelStart, now: Double) -> (horizontal: Bool, dx: Float, dy: Float)? {
        inputMachines.wheelLock.syncGesture(gesture)
        if !phased, !ev.precise, !ev.mods.ctrl, !ev.mods.shift, ev.dx == 0, ev.dy != 0, ev.dy.isFinite,
           let across = horizontalWheelTarget(at: point, start: start, delta: ev.dy, vertical: true, now: now) {
            let node = flatNodes[across]
            return (inputMachines.wheelLock.repick(gesture, acrossPath: node.path), node.flow == .rtl ? -ev.dy : ev.dy, 0)
        }
        if let locked = inputMachines.wheelLock.keepsAxis(gesture, dx: dx, dy: dy, phased: phased) {
            return (locked, dx, dy)
        }
        let precise = phased && ev.precise && !ev.notch
        var dx = dx, dy = dy
        if precise {
            guard let opening = inputMachines.wheelLock.opening(gesture, dx: dx, dy: dy) else { return nil }
            dx = opening.x
            dy = opening.y
        }
        var path: String?
        if abs(dx) > abs(dy) {
            if let across = horizontalWheelTarget(at: point, start: start, delta: dx, vertical: false, now: now) {
                path = flatNodes[across].path
            } else {
                let edge = scrollChain(at: point, axis: .horizontal, start: start)
                if precise, let target = edge.path {
                    // An outward push at an edge must not lock out a reversal.
                    guard rubberBand, edge.behavior.allowsRubberBand,
                          edge.behavior.stopsChaining ||
                            scrollContainerAt(at: point, axis: .vertical, start: start) == nil else {
                        inputMachines.wheelLock.setOwner(gesture, .unpicked)
                        return nil
                    }
                    path = target
                } else if edge.behavior.stopsChaining {
                    if precise { inputMachines.wheelLock.setOwner(gesture, .unpicked) }
                    return nil
                }
            }
        }
        return (inputMachines.wheelLock.repick(gesture, acrossPath: path), dx, dy)
    }

    /// Resolve horizontal intent using the glide's queued destination, and permit one
    /// explicit wheelScrolls handoff while walking up from the original gesture target.
    private func horizontalWheelTarget(at point: Vec2, start: WheelStart, delta: Float,
                                       vertical: Bool, now: Double) -> Int? {
        if vertical,
           let path = inputMachines.wheelLock.verticalTarget(at: now, x: point.x, y: point.y, dy: delta),
           let i = nodeByPath[path], !flatNodes[i].effectiveInert,
           flatNodes[i].el.layout.scrollAxes.contains(.vertical), hoverAllowed(i), !subtreeExiting(i) {
            return nil
        }
        var next: Int?
        switch start {
        case .unknown: next = gestureStartIndex(at: point)
        case .at(let hit): next = hit
        }
        var handed = false
        while let i = next, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            let axes = node.el.layout.scrollAxes
            if !node.effectiveInert, hoverAllowed(i), !subtreeExiting(i), let extent = scrollMaxExtents[node.path] {
                if vertical ? (axes == .horizontal && node.el.scrollXWheelEnabled) : axes.contains(.horizontal) {
                    let current = wheelTargetX64(for: node.path)
                    let advancing = (vertical || node.flow != .rtl) ? delta < 0 : delta > 0
                    if extent.x > 0, advancing ? current + 0.5 < Double(extent.x) : current > 0.5 { return i }
                    if node.el.overscrollX.stopsChaining { return vertical ? i : nil }
                } else if vertical, axes.contains(.vertical) {
                    let y = wheelTargetY64(for: node.path)
                    let maximum = wideScrollLayouts[node.path]?.maximum ?? Double(extent.y)
                    if delta > 0 ? y > 0 : y < maximum { return nil }
                    if node.el.overscrollY.stopsChaining { return nil }
                }
            }
            if !handed, let key = node.el.wheelScrollsTarget,
               let target = wheelScrollViewport(from: i, key: key), target != i {
                handed = true
                next = target
            } else {
                next = node.parentIndex
            }
        }
        return nil
    }
}
