import RuneMotion

extension Runtime {
    // A long-press on selectable text begins as a Copy menu. Only that
    // gesture can convert to a drag. A field or an app menu keeps its press.
    func beginHoldSelectionDrag(origin: Vec2, at now: Double) {
        dismissFrontTextMenu()
        selectionState.armedForDrift = nil
        selectionState.dragStartPos = origin
        selectionState.coordinator.phase.resumeDrag(unit: .word)
        selectionState.isDraggingSelection = true
        selectionState.coordinator.touchSelectionRevision &+= 1
        dirtyCommit(at: now, external: false, why: CommitWhy.input)
    }

    func moveHoldSelectionDrag(to point: Vec2, at now: Double) {
        pointerPosition = point
        let before = selectionState.coordinator.phase.selection
        _ = handleSelectablePointerMove(to: point, mods: .none, at: now)
        if selectionState.coordinator.phase.selection != before {
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
        }
    }

    func endHoldSelectionDrag(at point: Vec2, cancelled: Bool, at now: Double) {
        if !cancelled { moveHoldSelectionDrag(to: point, at: now) }
        selectionState.edgeScroll.stop()
        selectionState.isDraggingSelection = false
        selectionState.suppressedClickOnRelease = false
        selectionState.coordinator.phase.endDrag()
        selectionState.coordinator.touchSelectionRevision &+= 1
        if !cancelled, let content = copySelectionContent() {
            enqueueSelectionCopyMenu(content, at: point)
        }
        dirtyCommit(at: now, external: false, why: CommitWhy.input)
    }
}
