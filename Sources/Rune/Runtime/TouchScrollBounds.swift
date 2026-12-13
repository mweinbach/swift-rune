import RuneMotion

extension Runtime {
    /// Publish the visual offset and the fraction lost by its Float projection
    /// together. Neither a pan nor a rebound consumes the other axis.
    internal func storePreciseScrollOffset(_ offset: SIMD2<Double>, path: String) {
        let projected = Vec2(Float(offset.x), Float(offset.y))
        scrollCommands.store(offset, path: path)
        scrollOffsets[path] = projected
        scrollStore.snap(NodeId.hash("scroll:" + path), Props.SCROLL, to: projected)
    }

    internal func rememberTouchBounds() {
        guard let touch = slice2State.touchScroll, !touch.coasting,
              let index = nodeIndexById[touch.id] else {
            slice2State.touchBounds = nil
            return
        }
        let path = flatNodes[index].path
        let extent = preciseScrollMax(path: path)
        let offset = preciseScrollOffset(path: path)
        slice2State.touchBounds = (touch.id, touch.horizontal, touch.horizontal ? extent.x : extent.y,
                                   touch.horizontal ? offset.x : offset.y)
    }

    /// Translate an anchor in raw pan coordinates before applying resistance.
    /// The preliminary extent assumes insertions/removals before the anchor.
    /// A simultaneous change below it is reconciled after measurement.
    @discardableResult
    internal func shiftScrollAnchor(path: String, horizontal: Bool, delta: Double,
                                    limit: Double? = nil) -> SIMD2<Double> {
        var position = preciseScrollOffset(path: path)
        guard delta != 0, delta.isFinite else { return position }
        let axis = horizontal ? 0 : 1
        let before = position[axis]
        let active = isTouchOwning(path: path, horizontal: horizontal)
        let rubber = allowsRubberBand(path: path, horizontal: horizontal)
        if active, let touch = slice2State.touchScroll, !touch.coasting || !rubber {
            let saved = slice2State.touchBounds
            let oldMax: Double
            if !touch.coasting, let saved, saved.id == touch.id, saved.horizontal == horizontal {
                oldMax = saved.maximum
            } else {
                oldMax = preciseScrollMax(path: path)[axis]
            }
            let nextMax = oldMax > 0 ? max(oldMax + delta, 0) : 0
            let raw = touch.coasting ? before : TrackpadMomentum.invRubberBand(before, max: oldMax)
            if rubber {
                position[axis] = TouchScrollMachine.rubberBand(raw + delta, max: nextMax)
            } else {
                position[axis] = min(nextMax, max(0, raw + delta))
                // Unlike an elastic origin, a clamped origin moves only by
                // the amount actually consumed. Publish that extent so the
                // next bounds reconciliation won't apply the shift twice.
                if !touch.coasting {
                    TouchScrollMachine.step(&slice2State.touchScroll,
                        .anchorShift(id: touch.id, horizontal: horizontal, delta: position[axis] - raw))
                    slice2State.touchBounds = (touch.id, horizontal, nextMax, position[axis])
                }
                if horizontal {
                    scrollMaxExtents[path]?.x = Float(nextMax)
                } else {
                    scrollMaxExtents[path]?.y = Float(nextMax)
                    wideScrollLayouts[path]?.maximum = nextMax
                }
                if horizontal { slice2State.touchOverscrollX[path] = Float(position[axis]) }
                else { slice2State.touchOverscrollY[path] = Float(position[axis]) }
            }
        } else if active && before < 0 {
            position[axis] += delta
        } else {
            position[axis] = max(0, before + delta)
            if let limit, !active { position[axis] = min(position[axis], max(0, limit)) }
        }
        let actual = position[axis] - before
        if abs(actual) > 1e-6 {
            if !horizontal { noteSnapPhaseAnchorShift(viewport: path, delta: actual) }
            noteScrollSource(.programmatic, path: path)
        }
        if var aims = scrollOffsetAims[path], var target = aims.lanes[axis] {
            target.aim = max(0, target.aim + Float(delta))
            aims.lanes[axis] = target
            scrollOffsetAims[path] = aims
        }
        storePreciseScrollOffset(position, path: path)
        return position
    }

    /// A newly committed extent may pass through a held edge. Rebase after
    /// publication so speculative virtual remeasurement cannot shift the hand.
    internal func reconcileTouchBoundsAfterCommit() {
        guard let touch = slice2State.touchScroll, !touch.coasting,
              let index = nodeIndexById[touch.id], !flatNodes[index].isHidden else { return }
        let path = flatNodes[index].path
        let extent = preciseScrollMax(path: path)
        rebaseTouchHold(id: touch.id, path: path, horizontal: touch.horizontal,
                        overflow: touch.horizontal ? extent.x : extent.y)
    }

    internal func rebaseTouchHold(id: NodeId, path: String, horizontal: Bool, overflow: Double) {
        let limit = max(0, overflow)
        let prior = slice2State.touchBounds.flatMap { $0.id == id && $0.horizontal == horizontal ? $0 : nil }
        let oldMax = prior?.maximum ?? limit
        let simulated: Bool
        switch slice2State.trackpad {
        case .panning(let target, let across, _, _):
            simulated = target == id && across == horizontal
        case .armed:
            if case .held(let target, _, let across) = slice2State.touchScroll {
                simulated = target == id && across == horizontal
            } else {
                simulated = false
            }
        case .idle:
            simulated = false
        }
        // A real finger can still pull to refresh when motion is reduced.
        // The synthetic trackpad and explicit settle cuts clamp immediately.
        let clamp = (settled && viewCommitCount > 1) || (reducedMotion && simulated)
            || !allowsRubberBand(path: path, horizontal: horizontal)
        var cur = preciseScrollOffset(path: path)
        let offset = horizontal ? cur.x : cur.y
        let next = clamp ? min(max(0, offset), limit) : offset
        slice2State.touchBounds = (id, horizontal, limit, next)
        let oldOffset = prior?.offset ?? offset
        guard oldMax != limit || oldOffset != next || next != offset else { return }
        let raw = TrackpadMomentum.invRubberBand(oldOffset, max: oldMax)
        if horizontal { slice2State.touchOverscrollX[path] = Float(next) }
        else { slice2State.touchOverscrollY[path] = Float(next) }
        if next != offset {
            if horizontal {
                cur.x = next
                slice2State.touchOverscrollX[path] = nil
            } else {
                cur.y = next
                slice2State.touchOverscrollY[path] = nil
            }
            storePreciseScrollOffset(cur, path: path)
        }
        let correction = TrackpadMomentum.invRubberBand(next, max: limit) - raw
        if correction.isFinite && abs(correction) > 1e-6 {
            TouchScrollMachine.step(&slice2State.touchScroll, .anchorShift(
                id: id, horizontal: horizontal, delta: correction))
        }
    }
}
