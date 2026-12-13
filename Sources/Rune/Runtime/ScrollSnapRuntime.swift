import RuneMotion

extension Runtime {
    /// A plain request chooses the nearest target. Keyboard paging, wheel
    /// notches and flings also supply an origin and a direction.
    internal func snapOffset(
        path: String, horizontal h: Bool, raw: Double, start: Double? = nil, direction: Double = 0
    ) -> Double {
        guard let snap = scrollSnaps[path], snap.active(h) else { return raw }
        let hit = snap.resolve(h, intended: raw, position: preciseScrollOffset(path: path),
                               maximum: preciseScrollMax(path: path), start: start, direction: direction)
        snap.record(h, hit: hit)
        return hit?.offset ?? raw
    }

    /// Prefer an alignment that keeps the requested content visible. A
    /// virtual estimate has no candidate geometry until its row is mounted.
    internal func snapReveal(
        path: String, horizontal h: Bool, raw: Double, start: Double, size: Double,
        viewport: Double, margin: Double, estimated: Bool
    ) -> Double {
        guard let snap = scrollSnaps[path], snap.active(h) else { return raw }
        guard !estimated else {
            snap.record(h, hit: nil)
            return raw
        }
        let current = preciseScrollOffset(path: path)
        let maximum = preciseScrollMax(path: path)
        let limit = maximum[h ? 0 : 1]
        var hit = snap.resolve(h, intended: raw, position: current, maximum: maximum)
        let effective = min(margin, max(0, 0.5 * (viewport - size)))
        let low = start + size + effective - viewport
        let high = start - effective
        if low <= high {
            let lo = min(limit, max(0, low))
            let hi = min(limit, max(0, high))
            let snapped = hit?.offset ?? raw
            var opposite: Double?
            if snapped < lo - 0.5 && hi > raw + 0.5 { opposite = hi }
            if snapped > hi + 0.5 && lo < raw - 0.5 { opposite = lo }
            if let opposite,
               let other = snap.resolve(h, intended: opposite, position: current,
                                        maximum: maximum, preferPrevious: false),
               other.offset >= lo - 0.5 && other.offset <= hi + 0.5 {
                hit = other
            }
        }
        snap.record(h, hit: hit)
        return hit?.offset ?? raw
    }

    internal func directWheelSnap(path: String, horizontal h: Bool, start: Double, offset: Double) -> Double {
        guard let snap = scrollSnaps[path], snap.active(h) else { return offset }
        let lane = snap.lane(h)
        lane.gliding = false
        if inputMachines.wheelLock.phased {
            lane.pending = .phased
        } else if !wheelGlides {
            return snapOffset(path: path, horizontal: h, raw: offset, start: start, direction: offset - start)
        } else if lane.pending == .idle || lane.pending == .nearest {
            lane.pending = .from(start)
        }
        return offset
    }

    internal func finishPhasedWheelSnaps(at now: Double) {
        var due = false
        for snap in scrollSnaps.values {
            for lane in [snap.x, snap.y] where lane.pending == .phased {
                lane.pending = .nearest
                due = true
            }
        }
        if due { wakeAt(now) }
    }

    internal func holdScrollSnap(path: String, horizontal h: Bool) {
        guard let snap = scrollSnaps[path], snap.active(h) else { return }
        snap.record(h, hit: nil)
        snap.lane(h).pending = .held
    }

    /// Project a fling's natural coast once, then travel directly to its
    /// snap target. A miss in proximity mode preserves ordinary decay.
    internal func startScrollSnapFling(path: String, horizontal h: Bool, velocity: Float,
                                      stopVelocity: Float = 1, at now: Double) -> Bool {
        guard let snap = scrollSnaps[path], snap.active(h) else { return false }
        let position = preciseScrollOffset(path: path)
        let maximum = preciseScrollMax(path: path)
        let offset = position[h ? 0 : 1]
        guard offset >= -1e-4, offset <= maximum[h ? 0 : 1] + 1e-4 else { return false }
        let v = velocity.isFinite ? velocity : 0
        let projected = offset + ScrollSnapResolver.flingDistance(v, stopVelocity: stopVelocity)
        let direction = abs(v) >= 40 ? Double(v) : 0
        let result = snap.resolve(h, intended: projected, position: position, maximum: maximum,
                                  start: offset, direction: direction)
        snap.record(h, hit: result)
        guard let result else { return false }
        if applySnap(snap, h, hit: result, animate: !trackpadStopsDead, velocity: v, at: now) {
            updateScrollPositions(at: now)
        }
        return true
    }

    private func snapMoving(_ snap: ScrollSnapViewport, _ h: Bool) -> Bool {
        if h ? wheelCurvesX[snap.path] != nil : wheelCurvesY[snap.path] != nil { return true }
        let id = NodeId.hash("scroll:" + snap.path)
        guard scrollStore.isMoving(id, Props.SCROLL),
              let value = scrollStore.get(id, Props.SCROLL),
              let target = scrollStore.target(id, Props.SCROLL) else { return false }
        let velocity: Vec2 = scrollStore.velocity(id, Props.SCROLL) ?? .zero
        let distance = h ? value.x - target.x : value.y - target.y
        return abs(distance) > 1e-4 || abs(h ? velocity.x : velocity.y) > 1e-4
    }

    private func applySnap(
        _ snap: ScrollSnapViewport, _ h: Bool, hit: ScrollSnapHit, animate: Bool, velocity: Float, at now: Double
    ) -> Bool {
        let path = snap.path
        let axis = h ? 0 : 1
        let old = preciseScrollOffset(path: path)
        let delta = abs(old[axis] - hit.offset)
        guard delta > 1e-6 else { return false }
        let glide = animate && delta > 0.1 && !reducedMotion
        let aim = Float(hit.offset)
        applyScrollOffsetRequest(path: path, x: h ? aim : nil, y: h ? nil : aim,
            glide: glide ? MotionTokens.GLIDE : nil, cut: !glide,
            animNow: cxSettings.scaledTime(at: now), holdHover: false, preJump: false,
            initialVelocity: velocity)
        let lane = snap.lane(h)
        lane.gliding = glide && snapMoving(snap, h)
        if lane.gliding { return false }
        if let landed = scrollOffsets[path], (h ? landed.x : landed.y) == aim {
            var precise = old
            precise[axis] = hit.offset
            scrollCommands.store(precise, path: path)
        }
        noteScrollSource(abs(velocity) > 1 ? .momentum : .programmatic, path: path)
        scrollMovedSinceLastFrame = true
        return true
    }

    /// Retain the last alignment across a reflow and wait for held input
    /// before resolving pending motions. Called after requests and before
    /// sampling the scroll tracks, so a replacement glide starts this frame.
    internal func settleScrollSnaps(at now: Double) -> Bool {
        var moved = false
        for snap in scrollSnaps.values {
            var held = false
            let path = snap.path
            let maximum = preciseScrollMax(path: path)
            for h in [true, false] where snap.active(h) {
                let lane = snap.lane(h)
                if let touch = slice2State.touchScroll, touch.id == snap.id, touch.horizontal == h {
                    if touch.coasting { lane.wasCoasting = true } else { held = true }
                    continue
                }
                let heldBySelection = selectionState.edgeScroll.view == SelectionEdgeView(path: path, horizontal: h)
                let heldByDrag = dragEdge.pump.holds(snap.id, axis: h ? 0 : 1)
                // Middle-button autoscroll can have a different owner for each
                // axis. Keep both lanes free to move through snap points until
                // the pointer session ends, including a pause in its dead zone.
                let auto = slice2State.autoscroll.active
                let heldByAutoscroll = (h ? auto?.horizontal : auto?.vertical) == path
                if lane.pending == .phased
                    || (lane.pending == .held && (heldBySelection || heldByDrag || heldByAutoscroll)) {
                    held = true
                    continue
                }
                let position = preciseScrollOffset(path: path)
                let offset = position[h ? 0 : 1]
                if lane.pending != .idle {
                    var start: Double?
                    if case .from(let origin) = lane.pending, abs(offset - origin) > 1e-6 { start = origin }
                    let result = snap.resolve(h, intended: offset, position: position, maximum: maximum,
                                              start: start, direction: offset - (start ?? offset))
                    snap.record(h, hit: result)
                    lane.wasCoasting = false
                    if let result {
                        moved = applySnap(snap, h, hit: result, animate: !trackpadStopsDead, velocity: 0, at: now) || moved
                    }
                    continue
                }
                if snapMoving(snap, h) {
                    if snap.layoutChanged && lane.gliding, let old = lane.target,
                       let hit = snap.previous(h, intended: old.offset, position: position,
                                               maximum: maximum, checkCross: false),
                       abs(old.offset - hit.offset) > 1e-4 {
                        lane.target = hit
                        let id = NodeId.hash("scroll:" + path)
                        let speed: Vec2 = scrollStore.velocity(id, Props.SCROLL) ?? .zero
                        moved = applySnap(snap, h, hit: hit, animate: true, velocity: h ? speed.x : speed.y, at: now) || moved
                    }
                    continue
                }
                lane.gliding = false
                if lane.wasCoasting {
                    lane.wasCoasting = false
                    let hit = snap.resolve(h, intended: offset, position: position, maximum: maximum)
                    snap.record(h, hit: hit)
                    if let hit {
                        moved = applySnap(snap, h, hit: hit, animate: !trackpadStopsDead, velocity: 0, at: now) || moved
                    }
                    continue
                }
                guard snap.layoutChanged, h || !wasPinnedToBottom.contains(path) else { continue }
                let aligned = lane.target.map { abs($0.offset - offset) <= ScrollSnapViewport.settleTolerance } ?? false
                if snap.mandatory || aligned {
                    let hit = snap.previous(h, intended: offset, position: position, maximum: maximum,
                                            checkCross: !snap.active(!h))
                        ?? snap.resolve(h, intended: offset, position: position, maximum: maximum)
                    snap.record(h, hit: hit)
                    if let hit {
                        moved = applySnap(snap, h, hit: hit, animate: false, velocity: 0, at: now) || moved
                    }
                } else if !snap.initialized {
                    let hit = snap.resolve(h, intended: offset, position: position, maximum: maximum)
                    if let hit, abs(hit.offset - offset) <= ScrollSnapViewport.settleTolerance {
                        snap.record(h, hit: hit)
                    }
                }
            }
            if !held {
                snap.layoutChanged = false
                snap.initialized = true
            }
        }
        return moved
    }

    /// Wait until both axes rest. An explicit first nil differs from the
    /// absence of a prior report, so an unsnapped viewport also reports once.
    internal func reportScrollSnaps(at now: Double) {
        guard !scrollSnaps.isEmpty else { return }
        for i in layoutObservers.scrollReports {
            let node = flatNodes[i]
            guard let report = node.el.scrollSnapReport, let snap = scrollSnaps[node.path],
                  !subtreeExiting(i), slice2State.touchScroll?.id != snap.id,
                  snap.x.pending == .idle, snap.y.pending == .idle,
                  !snapMoving(snap, true), !snapMoving(snap, false) else { continue }
            let position = preciseScrollOffset(path: node.path)
            guard position != snap.lastPosition else { continue }
            snap.lastPosition = position
            let id = snap.settledID(position: position, maximum: preciseScrollMax(path: node.path))
            let key = id.flatMap { nodeIndexById[$0] }.flatMap { flatNodes[$0].key }
            if let previous = snap.reported, previous == key { continue }
            snap.reported = .some(key)
            var changed = false
            if let scope = turnScope {
                scope(&state) { changed = report(&$0, key) }
            } else {
                changed = report(&turnState, key)
            }
            if changed { dirtyCommit(at: now, inputChange: false) }
        }
    }
}
