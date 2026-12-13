import RuneMotion

extension Runtime {
    /// Holds a native selection handle near a viewport edge. The caller owns
    /// endpoint updates. Reading the status leaves the accumulated delta intact,
    /// while an update consumes it.
    @discardableResult
    public func virtualSelectionEdgeScrollUpdate(_ group: String, windowX: Float, windowY: Float) -> VirtualEdgeScrollStatus {
        guard windowX.isFinite, windowY.isFinite, let i = resolveSelectionGroup(group) else {
            virtualSelectionEdgeScrollStop()
            return virtualSelectionEdgeScrollStatus()
        }
        let coordinator = selectionState.coordinator
        let scale = max(zoom(), 0.0001)
        let point = Vec2(windowX / scale, windowY / scale)
        coordinator.handleDrag = .host(groupPath: flatNodes[i].path, pos: point)
        moveSelectionHandleEdge(point)
        let result = virtualSelectionEdgeScrollStatus()
        coordinator.edgeScrollDelta = .zero
        return result
    }

    @discardableResult
    public func virtualSelectionEdgeScrollUpdate(_ group: String, _ point: Vec2) -> VirtualEdgeScrollStatus {
        virtualSelectionEdgeScrollUpdate(group, windowX: point.x, windowY: point.y)
    }

    public func virtualSelectionEdgeScrollStatus() -> VirtualEdgeScrollStatus {
        let coordinator = selectionState.coordinator
        return VirtualEdgeScrollStatus(active: coordinator.handleDrag.isHost && selectionState.edgeScroll.isRunning,
            revision: coordinator.edgeScrollRevision, delta: coordinator.edgeScrollDelta)
    }

    public func virtualSelectionEdgeScrollStop() {
        let coordinator = selectionState.coordinator
        if coordinator.handleDrag.isHost {
            coordinator.handleDrag = .idle
            selectionState.edgeScroll.stop()
        }
        coordinator.edgeScrollDelta = .zero
    }
}
