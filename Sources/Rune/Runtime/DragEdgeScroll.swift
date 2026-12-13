import RuneMotion

internal final class DragEdgeScroll {
    typealias Pump = EdgeScrollPump<NodeId>
    var sequence = EdgeScrollSeq()
    var pump = Pump.idle

    func step(_ event: Pump.Event) -> [Pump.Effect] {
        pump.step(event, policy: .drag, sequence: &sequence)
    }

    var active: Bool { if case .idle = pump { return false }; return true }
    var running: Bool { pump.running }

    func stop() {
        pump = .idle
    }
}

extension Runtime {
    private typealias DragPump = EdgeScrollPump<NodeId>

    private var hasPointerEdgeDrag: Bool {
        guard let drag = activeDrag, !drag.isTextSelectionDrag, !selectionState.isDraggingSelection else { return false }
        return drag.callbacks != nil
    }

    /// A resting edge still watches for content growth, without a wake or an
    /// animation. Active drags may originate in a different window.
    internal var dragEdgeScrollActive: Bool { dragEdge.active }

    internal func dragEdgeMoved(to point: Vec2, at now: Double) {
        let payload = appDragState.store.isGloballyActive
        guard payload || hasPointerEdgeDrag else {
            if dragEdge.active { dragEdge.stop() }
            return
        }
        let targets = dragEdgeTargets(at: point, payload: payload)
        let effects = dragEdge.step(.moved(now, targets))
        if !dragEdge.active { dragEdge.stop() }
        applyDragEdge(effects, at: now)
    }

    internal func stepDragEdge(at now: Double) {
        guard dragEdge.active else { return }
        let payload = appDragState.store.isGloballyActive
        guard payload || hasPointerEdgeDrag else { dragEdge.stop(); return }
        guard let attempt = dragEdge.pump.attempt else { return }
        let targets = dragEdgeTargets(at: pointerPosition, payload: payload)
        applyDragEdge(dragEdge.step(.due(attempt, now, targets)), at: now)
    }

    /// Run only after presented hit geometry reflects the scroll. Reusing
    /// the prior hit tree would send the final drop to the previous row.
    internal func laidDragEdge(at now: Double) {
        guard dragEdge.active else { return }
        let payload = appDragState.store.isGloballyActive
        guard payload || hasPointerEdgeDrag else { dragEdge.stop(); return }
        if case .laying = dragEdge.pump { applyDragEdge(dragEdge.step(.laid), at: now) }
        guard case .atEnd(let rest) = dragEdge.pump else { return }
        let changed = rest.enumerated().contains { axis, stopped in
            guard let stopped else { return false }
            guard let i = nodeIndexById[stopped.key] else { return true }
            return preciseScrollMax(path: flatNodes[i].path)[axis] != stopped.maximum
        }
        if changed {
            let targets = dragEdgeTargets(at: pointerPosition, payload: payload)
            applyDragEdge(dragEdge.step(.extent(now, targets)), at: now)
        }
    }

    private func dragEdgeTargets(at point: Vec2, payload: Bool) -> [DragPump.Target?] {
        guard point.x >= 0, point.y >= 0, point.x < viewport.x, point.y < viewport.y,
              let start = gestureStartIndex(at: point) else { return [nil, nil] }
        return [
            dragEdgeTarget(from: start, horizontal: true, coordinate: point.x, payload: payload),
            dragEdgeTarget(from: start, horizontal: false, coordinate: point.y, payload: payload)
        ]
    }

    private func dragEdgeTarget(
        from start: Int, horizontal h: Bool, coordinate: Float, payload: Bool
    ) -> DragPump.Target? {
        var index: Int? = start
        var handed = false
        var fallback: DragPump.Target?
        let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        while let i = index {
            let node = flatNodes[i]
            if !node.effectiveInert, hoverAllowed(i), !subtreeExiting(i),
               node.el.layout.scrollAxes.contains(h ? .horizontal : .vertical),
               let config = node.el.dragAutoScroll ?? (payload ? DragAutoScroll() : nil),
               config.isEnabled && (payload || config.allowsPointerDrag) {
                let geometry = hitGeometryByPath[node.path]
                let rect = geometry?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
                let clip = geometry?.parentScreenClip ?? node.clipRect
                let visible = intersectRects(intersectRects(rect, clip), window)
                let toward = config.speed(coordinate, edgeStart: h ? visible.left : visible.top,
                                          edgeEnd: h ? visible.right : visible.bottom)
                if toward != 0 {
                    let speed = h && node.flow == .rtl ? -toward : toward
                    let maximum = preciseScrollMax(path: node.path)[h ? 0 : 1]
                    let offset = preciseScrollOffset(path: node.path)[h ? 0 : 1]
                    let room = max(0, speed > 0 ? maximum - offset : offset)
                    let target = DragPump.Target(key: node.nodeId, speed: speed, room: room, offset: offset, maximum: maximum)
                    if target.moving { return target }
                    if fallback == nil { fallback = target }
                }
            }
            if !handed, let key = node.el.wheelScrollsTarget,
               let handoff = wheelScrollViewport(from: i, key: key), handoff != i {
                index = handoff
                handed = true
            } else {
                index = node.parentIndex
            }
        }
        return fallback
    }

    private func applyDragEdge(_ effects: [DragPump.Effect], at now: Double) {
        var moved = false
        for effect in effects {
            switch effect {
            case .wakeAt(let due):
                wakeAt(due)
            case .follow:
                refreshDragAfterScroll(at: now)
            case let .scroll(axis, key, by):
                guard let i = nodeIndexById[key] else { continue }
                let path = flatNodes[i].path
                if moveHeldScroll(path: path, axis: axis, by: by) { moved = true }
            }
        }
        guard moved else { return }
        if scrollRequiresCommit {
            requestInstantGeometryCommit()
            dirtyCommit(at: now, external: false, why: scrollCommitWhy)
        } else {
            updateScrollPositions(at: now)
        }
    }

    /// The press remains held while its viewport moves. Other motion on
    /// this axis is cancelled, and snap resolution waits for release.
    @discardableResult
    internal func moveHeldScroll(path: String, axis: Int, by: Double) -> Bool {
        if axis == 1 { foldScrollSlack(path: path) }
        let maxOffset = preciseScrollMax(path: path)[axis]
        var position = preciseScrollOffset(path: path)
        let next = min(maxOffset, max(0, position[axis] + by))
        guard next != position[axis] else { return false }
        position[axis] = next
        let horizontal = axis == 0
        cancelWheelGlides(for: path, vertical: !horizontal, horizontal: horizontal)
        if !horizontal { scrollRequestsState.cancelGlide(viewport: path) }
        applyScrollOffsetRequest(path: path, x: horizontal ? Float(next) : nil, y: horizontal ? nil : Float(next),
                                 glide: nil, cut: true, animNow: lastScaledAnimNow, holdHover: false)
        scrollCommands.store(position, path: path)
        if !horizontal {
            let pin = by > 0 && next >= maxOffset - 0.5 && !scrollCommands.released.contains(path)
                && nodeByPath[path].map { flatNodes[$0].el.layout.stickBottom } == true
            updateScrollMode(forPath: path, event: pin ? .pin : .rest)
            if pin { wasPinnedToBottom.insert(path) } else { wasPinnedToBottom.remove(path) }
        }
        noteScrollSource(.direct, path: path)
        holdScrollSnap(path: path, horizontal: horizontal)
        frameMovedScrollPaths.insert(path)
        scrollMovedByHand.insert(path)
        if scrollRequiresCommit { directScrolledPaths.insert(path) }
        scrollMovedSinceLastFrame = true
        return true
    }

    private func refreshDragAfterScroll(at now: Double) {
        let point = pointerPosition
        guard point.x >= 0, point.y >= 0, point.x < viewport.x, point.y < viewport.y else { return }
        if appDragState.store.isGloballyActive {
            appDragPointerMove(to: point)
            flushAppDragFrameWork(at: now)
            return
        }
        guard let drag = activeDrag, let callbacks = drag.callbacks, hasPointerEdgeDrag else { return }
        let index = nodeByPath[drag.path]
        let dx = point.x - drag.startWindow.x
        let dy = point.y - drag.startWindow.y
        var local = Vec2(drag.startLocal.x + dx, drag.startLocal.y + dy)
        if let index {
            let node = flatNodes[index]
            let geometry = hitGeometryByPath[drag.path]
            let rect = geometry?.rect ?? presentedRectByPath[drag.path] ?? node.targetRect
            let unturned = geometry?.turn?.unturnPoint(point) ?? point
            let scale = max(1e-4, node.inheritedScale)
            local = Vec2((unturned.x - rect.x) / scale, (unturned.y - rect.y) / scale)
        }
        sendHeldDrag(drag, callbacks, phase: .move, window: point, mods: drag.mods, at: now,
                     syntheticLocal: local)
    }
}
