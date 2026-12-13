import Foundation

// MARK: - Overlay pointer observation (`runtime/input/pointer.rs` `Runtime::observe_pointer`)

extension Runtime {
    /// Whether node `i` (drawn geometry, else its resting layout rect) holds window point `p`
    /// (`hit.rs` `Runtime::node_contains`). The off-window sentinel holds nothing.
    func observedNodeContains(_ i: Int, _ p: Vec2) -> Bool {
        guard p.x > -9000, p.y > -9000, flatNodes.indices.contains(i) else { return false }
        let n = flatNodes[i]
        if let geom = hitGeometryByPath[n.path] {
            return geom.contains(p)
        }
        return halfOpenContains(intersectRects(n.clipRect, presentedRectByPath[n.path] ?? n.targetRect), p)
    }

    /// Only the top hit and its containing ancestors receive movement. Freeze
    /// the list before running user code so layout changes cannot change the
    /// remaining recipients. Overlay observation uses this same dispatch.
    func pointerMoveTargets(at point: Vec2) -> [(node: FlatNode, localPoint: Vec2)] {
        guard layoutObservers.hasPointerMove, let top = pointerMoveTop(at: point) else { return [] }
        return pointerMoveTargets(at: point, top: top.node.index)
    }

    func pointerMoveTop(at point: Vec2) -> (node: FlatNode, rect: MotionRect)? {
        hitTest(at: point, ignoreBlockers: true, predicate: {
            !$0.isHidden && self.hoverAllowed($0) && self.admitsNodeHit($0)
                && !self.subtreeExiting($0.index)
        })
    }

    func pointerMoveTargets(at point: Vec2, top: Int) -> [(node: FlatNode, localPoint: Vec2)] {
        guard flatNodes.indices.contains(top) else { return [] }
        var result: [(node: FlatNode, localPoint: Vec2)] = []
        var next: Int? = top
        while let i = next {
            let node = flatNodes[i]
            next = node.ancestorIndex
            guard node.el.hasAuthoredHandlers, node.el.handlers.onPointerMove != nil,
                  hoverAllowed(node), !node.isHidden, !subtreeExiting(i),
                  observedNodeContains(i, point) else { continue }
            if let geometry = hitGeometryByPath[node.path] {
                guard acceptsPointer(i, geometry: geometry, at: point) else { continue }
            } else if node.el.opacity <= 0.001 { continue }
            guard let local = contactPosition(i, window: point) else { continue }
            result.append((node, local))
        }
        if result.count > 1 {
            result.sort { a, b in
                let first = hitGeometryByPath[a.node.path]?.paintOrder ?? a.node.index
                let second = hitGeometryByPath[b.node.path]?.paintOrder ?? b.node.index
                return first == second ? a.node.index < b.node.index : first < second
            }
        }
        return result
    }

    private func observedVisualChange(from before: Vec2, to after: Vec2) -> Bool {
        guard before != after else { return false }
        let obs = layoutObservers
        let count = obs.hoverTracks.count + obs.pressColors.count + obs.pressScales.count
            + obs.interactionScales.count + obs.pressOffsets.count
        if count == 0 { return false }
        func changed(_ i: Int) -> Bool {
            guard flatNodes.indices.contains(i), hoverAllowed(i), !flatNodes[i].isHidden else { return false }
            return observedNodeContains(i, before) != observedNodeContains(i, after)
        }
        // Sparse attributes are cheaper to walk directly. With many visual
        // targets, query both cells so leaving a previously drawn edge wakes too.
        if count <= 64 || !hasPaintOrder {
            return obs.hoverTracks.contains(where: changed) || obs.pressColors.contains(where: changed)
                || obs.pressScales.contains(where: changed) || obs.interactionScales.contains(where: changed)
                || obs.pressOffsets.contains(where: changed)
        }
        func crossesEdge(at point: Vec2) -> Bool {
            guard point.x > -9000, point.y > -9000 else { return false }
            return paintCandidates(at: point).contains { path in
                guard let i = nodeByPath[path], obs.authored.indices.contains(i) else { return false }
                let traits = obs.authored[i]
                return (traits.contains(.hoverTrack) || traits.contains(.pressColor) || traits.contains(.pressScale)
                    || traits.contains(.interactionScale) || traits.contains(.pressOffset)) && changed(i)
            }
        }
        return crossesEdge(at: before) || crossesEdge(at: after)
    }

    /// Element `node` drags out through the OS (`drag_out_host.rs` `Runtime::drags_out`).
    private func observedDragsOut(_ node: FlatNode) -> Bool {
        inputMachines.osDragSupported && (node.el.handlers.dragOut != nil || node.el.attachedDragOutItem != nil)
    }

    /// Element `node`'s `onDrag` hears a press of `button` (`gesture.rs` `Runtime::drags_with`):
    /// it has `onDrag`, doesn't drag out, and takes the button (`takes_button`).
    private func observedDragsWith(_ node: FlatNode, _ button: PointerButton) -> Bool {
        node.el.handlers.onDrag != nil && !observedDragsOut(node)
            && (button == .primary || node.el.handlers.pointerButtons?.accepts(button) == true)
    }

    /// The held press's move queues an action (`pointer.rs` `move_pointer` after the press check):
    /// a text field drag-selection queues `Action::Focus` on every move (`input_drag`), and a press
    /// on an element that drags with its button queues `Action::Drag`.
    private func observedHeldPressQueuesMove(to point: Vec2) -> Bool {
        // A long press owns its drag separately from a regular active drag.
        // Its handler also observes pressure, contact and tilt changes at rest.
        if let held = longPress.active {
            let previous = held.drag.telemetry
            return point != held.drag.window || dragTelemetry(previous) != previous
        }
        guard let drag = activeDrag, let idx = nodeByPath[drag.path], flatNodes.indices.contains(idx) else { return false }
        let node = flatNodes[idx]
        if drag.isTextSelectionDrag {
            // `input_drag`: the field is still live and still a field.
            return node.el.handlers.editLens != nil
        }
        return observedDragsWith(node, drag.button)
    }

    /// `apply_within` (`hover.rs:144-158`) queues `Action::HoverChange` for each element left or
    /// entered, except one whose `hover_delay` is set: its delay machine reports instead. An element
    /// no longer in the tree has no delay and hears its leave.
    private func observedWithinChangeQueues(before: [String], after: [String]) -> Bool {
        let delayed: (String) -> Bool = { path in
            guard let idx = self.nodeByPath[path], self.flatNodes.indices.contains(idx) else { return false }
            let d = self.effectiveHoverDelay(for: self.flatNodes[idx].el)
            return d.enter > 0 || d.leave > 0
        }
        if before.contains(where: { !after.contains($0) && !delayed($0) }) { return true }
        return after.contains { !before.contains($0) && !delayed($0) }
    }

    /// Overlay observation: moves the pointer to `pos` like `pointerMove` and returns whether the
    /// move needs a frame (`Runtime::observe_pointer`). A duplicate observation, or a move that
    /// leaves hover pixels, help, queued handlers and the press capture unchanged, returns `false`
    /// so idle monitor/winit pointer events don't present unchanged frames.
    ///
    /// Rune answers "did `pointer_move` queue anything" (`queue.len() != queued`). It queues an
    /// action for a pointer-move handler, a newly hovered element, a hover focus change, an
    /// `onHoverChange` enter/leave, a held drag's or text field drag-selection's move, and a drag-out
    /// the move starts; the Swift runtime runs those handlers synchronously, so the same events are
    /// detected around the move.
    @discardableResult
    public func observePointer(at pos: Vec2, mods: Mods = .none, at now: Double) -> Bool {
        let was = pointerPosition
        if pointerPositionLocked { return false }
        if was == pos && !pointerMetricsChanged && !inputMachines.pressedLeft && !appDragState.preview.pointerLeft {
            return false
        }
        let visualChanged = observedVisualChange(from: was, to: pos)
        // Reaching or leaving a help element starts or ends its tooltip's wait.
        let helpChanged = helpTargetChanges(at: pos)
        // `Action::Focus` (field drag-selection) or `Action::Drag` (`has_drag && drag_move`).
        let heldQueued = observedHeldPressQueuesMove(to: pos)
        let hoveredBefore = hoveredPath
        let withinBefore = hoverWithinPaths
        let focusBefore = (focusedPath, hoveredHighlightActive)
        let captureInside = pressedPath != nil && pressedPointerInside
        let dragOutsBefore = inputMachines.nextDragOutId
        let delayReportsBefore = inputMachines.hoverDelayReports
        let selectionBefore = selectionState.coordinator.phase

        var moveQueued = false
        dispatchPointerMove(to: pos, mods: mods, at: now, moveDispatched: &moveQueued)

        // `Action::DragStart`: the move carried an armed drag-out past its threshold (`start_drag_out`).
        let dragOutQueued = inputMachines.nextDragOutId != dragOutsBefore
        // `Action::Hover` when what's hovered changes to an element.
        let hoverQueued = hoveredPath != hoveredBefore && hoveredPath != nil
        // `Action::HoverChange` for elements entered or left (`apply_within`): an element with a
        // hover delay queues none there; its delay machine's reports (`Effect::Report`) do.
        let withinQueued = observedWithinChangeQueues(before: withinBefore, after: hoverWithinPaths)
            || inputMachines.hoverDelayReports != delayReportsBefore
        // `Action::HoverFocus` when a highlight row takes or gives up hover focus.
        let focusQueued = focusBefore.0 != focusedPath || focusBefore.1 != hoveredHighlightActive
        let queued = moveQueued || heldQueued || dragOutQueued || hoverQueued || withinQueued || focusQueued
        let captureChanged = (pressedPath != nil && pressedPointerInside) != captureInside
        let selectionChanged = selectionBefore != selectionState.coordinator.phase
        return visualChanged || helpChanged || queued || captureChanged || selectionChanged || hasQueuedAppDragActions || isAppDragging()
    }

    /// Native overlays are presented in window space. Synthetic injection
    /// uses logical overlay coordinates and bypasses the custom pointer map.
    @discardableResult
    func overlayObserveWindowPointer(at point: Vec2, mods: Mods, at now: Double) -> Bool {
        guard let mapped = mapWindowPoint(point) else { return observePointerLeave(at: now) }
        return overlayObservePointer(at: mapped, mods: mods, at: now)
    }

    func windowReleaseLost(at point: Vec2, at now: Double) {
        guard let mapped = mapWindowPoint(point) else {
            cancelPointer(at: now)
            return
        }
        pointerReleaseLost(at: mapped, at: now)
    }

    /// An overlay host saw the pointer at view point `pos` (`overlay/input.rs`
    /// `Overlay::observe_pointer`). Inside the canvas, or while a button holds the pointer, it is
    /// observed (`observePointer`); outside, a pointer the runtime still has leaves. Returns whether
    /// the overlay needs a frame (its `dirty` flag). The host starts a drag-out the move asked for
    /// after the frame it then draws (`takeDragOutStart`).
    @discardableResult
    public func overlayObservePointer(at pos: Vec2, mods: Mods = .none, at now: Double) -> Bool {
        if pointerCaptured || (pos.x >= 0 && pos.y >= 0 && pos.x < viewport.x && pos.y < viewport.y) {
            return observePointer(at: pos, mods: mods, at: now)
        }
        if pointerPosition.x > -9000, pointerPosition.y > -9000 {
            pointerLeave(at: now)
            return true
        }
        return false
    }
}

// MARK: - Shift+click on a text field (`selection/click.rs` `Runtime::input_down`)

extension Runtime {
    /// A press on text field `node` with Shift held (`mods`, or the modifiers last reported through
    /// `physicalInput`) extends the selection from its anchor: it ends any run of presses and
    /// counts as a single click, so Shift+click right after a click never selects a word
    /// (`input_click.presses.clear(); 1`). `nil` when the press counts clicks as usual.
    internal func shiftClickCount(node: FlatNode, mods: Mods) -> UInt32? {
        guard node.el.handlers.editLens != nil, mods.shift || inputMachines.currentMods.shift else { return nil }
        inputMachines.pressClicks.clear()
        return 1
    }
}
