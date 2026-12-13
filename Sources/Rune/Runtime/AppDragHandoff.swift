import RuneMotion

extension Tx {
    /// Offer the current typed payload session to the OS using this item. Empty
    /// items and hosts without external drag support leave the session running.
    public mutating func handoffDragOut(_ item: DragItem) {
        if !item.isEmpty { runtimeActions["appDrag.handoff"] = item }
    }
}

/// Fallbacks survive a virtual source being recycled before the pointer exits.
/// The provider itself remains lazy so an in-app drop never fulfills a promise.
internal struct AppDragHandoff<State> {
    var key: String?
    var bounds: MotionRect
    var visible: MotionRect
    var press: Vec2
    var grab: Vec2
    var provider: ((State) -> DragItem?)?
    var attached: DragItem?
    var onStart: ((inout State, inout Tx) -> Void)?
    var onEnd: ((inout State, DragOutcome, inout Tx) -> Void)?
    var attempted = false

    var canDragOut: Bool { provider != nil || attached != nil }
}

extension Runtime {
    internal func captureAppDragHandoff(_ index: Int, at point: Vec2, grab: Vec2) -> AppDragHandoff<State> {
        let node = flatNodes[index]
        let bounds = sourceDragRect(index) ?? node.targetRect
        let visible = Self.dragOutVisibleRect(bounds: bounds, clip: dragOutParentClip(path: node.path))
        let press: Vec2
        if case .pending(_, let origin, _) = appDragState.phase { press = origin } else { press = point }
        return AppDragHandoff(
            key: node.key, bounds: bounds, visible: visible, press: press, grab: grab,
            provider: osDragSupported ? node.el.handlers.dragOut : nil,
            attached: osDragSupported ? node.el.attachedDragOutItem : nil,
            onStart: node.el.handlers.onDragStart, onEnd: node.el.handlers.onDragOutEnd
        )
    }

    internal func resetAppDragOutsideHandoff() {
        appDragState.handoff?.attempted = false
    }

    /// At most one attempt per excursion, even when the provider declines.
    @discardableResult
    internal func tryHandoffAppDragToDragOut(at point: Vec2, now: Double) -> Bool {
        guard osDragSupported, ownsActiveAppDrag,
              case .dragging(_, let path, _, _) = appDragState.phase,
              var info = appDragState.handoff, !info.attempted else { return false }
        if let i = nodeByPath[path], !subtreeExiting(i) {
            info = captureAppDragHandoff(i, at: point, grab: info.grab)
        }
        guard info.canDragOut else { return false }
        appDragState.handoff?.attempted = true
        guard let item = withTurnRead({ info.provider?($0) }) ?? info.attached, !item.isEmpty else { return false }
        return completeAppDragHandoff(item, point: point, now: now)
    }

    @discardableResult
    internal func handoffActiveAppDrag(with item: DragItem, at now: Double) -> Bool {
        guard osDragSupported, !item.isEmpty, ownsActiveAppDrag else { return false }
        let point = pointer() ?? appDragState.handoff?.press ?? .zero
        return completeAppDragHandoff(item, point: point, now: now)
    }

    private func completeAppDragHandoff(_ item: DragItem, point: Vec2, now: Double) -> Bool {
        let s = appDragState
        guard case .dragging(let id, let path, _, _) = s.phase,
              var info = s.handoff, s.store.take(ifId: id) != nil else { return false }
        if let i = nodeByPath[path], !subtreeExiting(i) {
            let live = captureAppDragHandoff(i, at: point, grab: info.grab)
            info.visible = live.visible
            info.bounds = live.bounds
            info.onStart = live.onStart ?? info.onStart
            info.onEnd = live.onEnd ?? info.onEnd
        }
        // The crop is in the original window, while the image hotspot follows
        // the pointer that now owns the external drag.
        let shifted = MotionRect.fromXYWH(point.x - info.grab.x, point.y - info.grab.y,
                                           info.bounds.width, info.bounds.height)
        let request = DragOutStart(item: item, rect: info.visible, bounds: shifted, press: point, key: info.key)
        dragEdge.stop()
        appDragPointerLeave()
        primaryPointerHeld = false
        pressActivations.end(.primary)
        s.handoff = nil
        for effect in stepAppDrag(&s.phase, .handoff) {
            if case .finish(_, let source, let outcome) = effect { queueAppDrag(.end(path: source, outcome: outcome)) }
        }
        // A synchronous desktop drag can end before Rune builds another frame.
        // Pair leave and payload-end before invoking the OS start callback.
        flushAppDragFrameWork(at: now)
        return beginDragOut(request, path: path, now: now, onStart: info.onStart, onEnd: info.onEnd)
    }
}
