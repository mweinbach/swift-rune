import RuneMotion

/// A press can reserve a selection anchor while a link, marker or other
/// clickable view still owns the click. Only an actual drag promotes it.
struct PendingTextSelection {
    enum Kind { case held, marker, groupSpace }
    var start: ActiveSelection
    var prior: ActiveSelection?
    var kind: Kind
    var touch: Bool
    var slop: Float?
}

extension Runtime {
    func armTextSelection(_ start: ActiveSelection, kind: PendingTextSelection.Kind,
                          at position: Vec2, touch: Bool = false, slop: Float? = nil) {
        let prior = selectionState.coordinator.phase.selection.flatMap { selection in
            kind != .groupSpace && selection.anchor == selection.focus && selection.far == nil ? selection : nil
        }
        selectionState.coordinator.phase.clear()
        selectionState.isDraggingSelection = false
        selectionState.suppressedClickOnRelease = false
        selectionState.dragStartPos = position
        selectionState.armedForDrift = PendingTextSelection(
            start: start, prior: prior, kind: kind, touch: touch, slop: slop)
        syncSelectionPins()
    }

    /// A list marker is a non-copyable affordance for the item's first
    /// selectable text. Its click has byte offset zero, never a byte in the
    /// marker itself.
    func selectionMarkerAnchor(at position: Vec2) -> FlatNode? {
        let hits = hitTestAll(at: position) { $0.el.a11yRawRole == "list-marker" || $0.el.isA11yHidden }
        for hit in hits {
            guard let item = hit.node.parentIndex, hit.node.index == item + 1 else { continue }
            let li = flatNodes[item]
            let checkbox = li.el.role == .checkbox && li.el.handlers.onClick == nil
                && li.parentIndex.map { flatNodes[$0].el.role == .list } == true
            guard li.el.role == .listItem || checkbox, selectionAllowed(item), !selectionSubtreeExiting(item) else { continue }
            for i in (hit.node.index + 1)..<flatNodes.count {
                let node = flatNodes[i]
                if !node.path.hasPrefix(li.path + "/") { break }
                if !node.path.hasPrefix(hit.node.path + "/") && selectableLive(i) { return node }
            }
        }
        return nil
    }

    func markerKeepsCaretFocus() -> Bool {
        guard let arm = selectionState.armedForDrift, arm.kind == .marker,
              let i = nodeByPath[arm.start.path], let host = caretBrowsingHost(of: i) else { return false }
        return focusedPath == flatNodes[host].path
    }

    private func blocksSelectionArm(_ node: borrowing FlatNode, inGroup: Bool) -> Bool {
        let el = node.el
        let h = el.handlers
        if h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil || h.onDrag != nil
            || h.dragOut != nil || el.appDragSource != nil || el.attachedDragOutItem != nil
            || h.pointerLockHandler != nil || h.hasLongPress || h.editLens != nil || el.role == .textInput
            || (el.role == .button && (inGroup || el.explicitHit)) || el.isWindowDrag
            || isLineWidgetChild(node) || (!el.textLinks.isEmpty && !isNodeDisabled(node.index))
            || el.preservesTextSelection { return true }
        if inGroup {
            return el.focusable || el.explicitHit || el.isModal || h.onTouch != nil || h.onGestureArena != nil
                || h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil || h.onSmartMagnify != nil
                || el._cold?.imageMenu != nil || el.isSelectable
        }
        return el.focusable && el.layout.scrollAxes.isEmpty && !el.isModal && !el.isSelectionGroup && !el.isCaretBrowsingHost
    }

    /// The hit chain already incorporates paint order, clips, inert and
    /// modal exclusion. Keep drags in the innermost visible selection group.
    func armGroupSpace(at position: Vec2, interactive: FlatNode?) -> Bool {
        let hits = hitTestAll(at: position) { _ in true }
        guard let group = hits.first(where: { $0.node.el.isSelectionGroup })?.node,
              selectionAllowed(group.index), !selectionSubtreeExiting(group.index) else { return false }
        let prefix = group.path + "/"
        if let top = hits.first(where: { $0.node.path == group.path || $0.node.path.hasPrefix(prefix) }),
           !isSelectionEnabledInSubtree(at: top.node.index) { return false }
        var visited = Set<Int>()
        for candidate in hits.map({ $0.node.index }) + [interactive?.index].compactMap({ $0 }) {
            let start = flatNodes[candidate]
            guard start.path == group.path || start.path.hasPrefix(prefix) || group.path.hasPrefix(start.path + "/") else {
                if primaryPressHitPredicate(start) || start.el.explicitHit { return false }
                continue
            }
            var cursor: Int? = candidate
            while let i = cursor, visited.insert(i).inserted {
                let n = flatNodes[i]
                if blocksSelectionArm(n, inGroup: n.path.hasPrefix(prefix)) { return false }
                cursor = n.parentIndex
            }
        }
        guard let anchor = groupPointTarget(groupPath: group.path, anchorOrder: nil, snaps: selectableSnapshots(), at: position),
              let text = selectableNodeText(flatNodes[anchor.idx]) else { return false }
        let at = min(anchor.offset, text.utf8.count)
        let start = ActiveSelection(path: flatNodes[anchor.idx].path, content: text,
                                    anchor: at, focus: at, origin: (at, at))
        armTextSelection(start, kind: .groupSpace, at: position)
        return true
    }
}
