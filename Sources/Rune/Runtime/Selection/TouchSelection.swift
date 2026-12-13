import Foundation
import RuneMotion

private struct HandleBounds {
    var bounds: SIMD4<Float>?

    mutating func include(_ box: SIMD4<Float>) {
        if let old = bounds {
            bounds = SIMD4(min(old.x, box.x), min(old.y, box.y), max(old.z, box.z), max(old.w, box.w))
        } else { bounds = box }
    }

    mutating func include(_ boxes: [MotionRect], in layout: WindowSelectionLayout) {
        for box in boxes {
            if let r = layout.clipped(box) {
                include(SIMD4(r.x, r.y, r.x + r.z, r.y + r.w))
            }
        }
    }

    mutating func finish(_ a: TouchHandleAnchor, _ b: TouchHandleAnchor?) -> SIMD4<Float> {
        if let bounds { return bounds }
        if a.visible { include(SIMD4(a.x, a.top, a.x, a.bottom)) }
        if let b, b.visible { include(SIMD4(b.x, b.top, b.x, b.bottom)) }
        return bounds ?? .zero
    }
}

private extension WindowSelectionLayout {
    func touchAnchor(_ byte: Int, side: TextAffinity, using system: TextSystem) -> TouchHandleAnchor {
        let caret = flow.caret(byte, affinity: side, using: system, pixelScale: pixelScale)
        let x = flow.origin.x + (caret.x - flow.origin.x) * scale.x
        let top = flow.origin.y + (caret.y - flow.origin.y) * scale.y
        let bottom = top + (caret.w > 0 ? caret.w : flow.shaped?.lineHeight ?? 0) * scale.y
        let visible = clip.width > 0 && clip.height > 0 && x >= clip.left - 1 && x <= clip.right + 1
            && bottom > clip.top + 1 && top < clip.bottom - 1
        return TouchHandleAnchor(x: x * zoom, top: top * zoom, bottom: bottom * zoom, visible: visible)
    }
}

extension Runtime {
    /// Focused fields take precedence. A native handle may be clipped while
    /// the middle of a selected range is still visible.
    public func touchSelectionSnapshot() -> TouchSelectionSnapshot? {
        fieldTouchSelectionSnapshot() ?? selectableTouchSelectionSnapshot()
    }

    private func touchField() -> (Int, TextEdit)? {
        guard let i = focusedInputNodeIndex(), !selectionSubtreeExiting(i), !isNodeDisabled(i),
              let lens = flatNodes[i].el.handlers.activeEditLens(in: state) else { return nil }
        let el = flatNodes[i].el
        var edit = lens.get(state)
        guard edit.preedit == nil else { return nil }
        if el.isSecure {
            edit.isSecure = true
            if let revealed = el.revealedOverride { edit.isRevealed = revealed }
        }
        el.applyEditDisplayOverrides(to: &edit)
        return (i, edit)
    }

    /// Geometry shared by touch handles and native dictionary lookup.
    /// All byte offsets here are in the field's displayed string.
    func fieldSelectionLayout(_ i: Int, edit: TextEdit) -> (WindowSelectionLayout, Int) {
        let node = flatNodes[i]
        let hit = hitGeometryByPath[node.path]
        let rect = hit?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
        let screen = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        let clip = intersectRects(intersectRects(screen, rect), hit?.parentScreenClip ?? hit?.clipRect ?? node.clipRect)
        let pad = textInsets(node)
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let width = max(0, node.targetRect.width - pad.left - pad.right)
        let (input, caret) = inputCaretLayout(node, edit: edit, innerWidth: width)
        let custom = node.el.textGeometryLines.flatMap {
            TextGeometryLine.editingLayout($0, content: edit.display().text, style: node.el.textStyle, scale: pixelScale)
        }
        let scrollX = edit.multiline ? 0 : inputMachines.inputScroll[node.path] ?? 0
        let x = rect.left + (custom == nil ? (pad.left - scrollX) * scale.x : 0)
        let y = rect.top + (custom == nil ? pad.top * scale.y : 0)
        let flow = BrowseFlow(index: i, text: edit.display().text, origin: Vec2(x, y), shaped: custom ?? input)
        let layout = WindowSelectionLayout(flow: flow, box: rect, clip: clip, scale: scale, zoom: zoom(), pixelScale: pixelScale)
        return (layout, caret)
    }

    private func fieldTouchSelectionSnapshot() -> TouchSelectionSnapshot? {
        guard let (i, edit) = touchField() else { return nil }
        let low = min(edit.anchor, edit.cursor), high = max(edit.anchor, edit.cursor)
        let readOnly = isNodeReadOnly(i)
        if readOnly && low == high { return nil }
        let (layout, caret) = fieldSelectionLayout(i, edit: edit)
        let revision = selectionState.coordinator.touchSelectionRevision
        var bounds = HandleBounds()
        if low == high {
            let start = layout.touchAnchor(caret, side: edit.caretAffinity, using: textSystem)
            return TouchSelectionSnapshot(kind: .fieldCaret, start: start, end: nil,
                contentRect: bounds.finish(start, nil), editable: true, canCopy: false,
                canSelectAll: !edit.text.isEmpty, revision: revision)
        }
        let (a, b) = edit.displaySelectionRange(low, high)
        let start = layout.touchAnchor(a, side: .downstream, using: textSystem)
        let end = layout.touchAnchor(b, side: .upstream, using: textSystem)
        if a < b { bounds.include(layout.rangeBoxes(a..<b, using: textSystem), in: layout) }
        return TouchSelectionSnapshot(kind: .fieldRange, start: start, end: end,
            contentRect: bounds.finish(start, end), editable: !readOnly, canCopy: !edit.isSecure,
            canSelectAll: !edit.text.isEmpty, revision: revision)
    }

    private func selectableTouchSelectionSnapshot() -> TouchSelectionSnapshot? {
        guard !touchInSelectDrag(), !isSelectionUIHidden(), let active = selectionState.coordinator.phase.selection,
              hasNonemptySelection() else { return nil }
        let anchor: Int?, focus: Int?
        if active.hostOwned {
            anchor = liveNode(active.path)
            focus = liveNode(active.far?.path ?? active.path)
        } else {
            guard let a = selectionHolderEnd(), let b = focusHolderEnd(a) else { return nil }
            anchor = a.mountedIdx
            focus = b.mountedIdx
        }
        let backward = virtualSelectionBackward()
        let (first, last) = backward ? (focus, anchor) : (anchor, focus)
        let (startByte, endByte) = backward ? (active.focus, active.anchor) : (active.anchor, active.focus)
        let start = first.map { windowSelectionLayout($0).touchAnchor(startByte, side: .downstream, using: textSystem) } ?? .hidden
        let end = last.map { windowSelectionLayout($0).touchAnchor(endByte, side: .upstream, using: textSystem) } ?? .hidden
        var bounds = HandleBounds()
        for (path, range) in computeActiveSelectionRangesByPath() {
            guard let i = liveNode(path) else { continue }
            let layout = windowSelectionLayout(i)
            bounds.include(layout.rangeBoxes(range, using: textSystem), in: layout)
        }
        return TouchSelectionSnapshot(kind: .selectableRange, start: start, end: end,
            contentRect: bounds.finish(start, end), editable: false, canCopy: true, canSelectAll: false,
            revision: selectionState.coordinator.touchSelectionRevision)
    }

    /// Capture the opposite endpoint. Dragging a selection handle through
    /// that point must leave at least one scalar (or the entire pill) selected.
    @discardableResult
    public func touchHandleGrab(_ handle: TouchSelectionHandle, windowX: Float, windowY: Float) -> Bool {
        let coordinator = selectionState.coordinator
        selectionState.edgeScroll.stop()
        coordinator.handleDrag = .idle
        guard windowX.isFinite, windowY.isFinite else { return false }
        let k = max(zoom(), 0.0001)
        let pos = Vec2(windowX / k, windowY / k)
        if let (i, edit) = touchField() {
            let lo = min(edit.anchor, edit.cursor), hi = max(edit.anchor, edit.cursor)
            if handle == .caret ? !isNodeReadOnly(i) : lo < hi {
                coordinator.handleDrag = .field(path: flatNodes[i].path, handle: handle,
                    fixed: handle == .start ? hi : lo, pos: pos)
                return true
            }
        }
        guard handle != .caret, !isSelectionUIHidden(), var active = coordinator.phase.selection,
              hasNonemptySelection(), selectionHolderEnd() != nil else { return false }
        if (handle == .end) == virtualSelectionBackward() {
            if var far = active.far {
                swap(&active.path, &far.path)
                swap(&active.content, &far.content)
                swap(&active.anchorEnd, &far.end)
                active.far = far
            }
            swap(&active.anchor, &active.focus)
            active.originStart = active.anchor
            active.originEnd = active.anchor
            replaceActiveSelection(active)
            sealBetween()
        }
        coordinator.handleDrag = .selectable(handle: handle, pos: pos)
        return true
    }

    @discardableResult
    public func touchHandleDrag(windowX: Float, windowY: Float) -> Bool {
        guard windowX.isFinite, windowY.isFinite else { touchHandleRelease(); return false }
        let coordinator = selectionState.coordinator
        let k = max(zoom(), 0.0001)
        let point = Vec2(windowX / k, windowY / k)
        switch coordinator.handleDrag {
        case .idle, .host: return false
        case let .field(path, handle, fixed, _):
            coordinator.handleDrag = .field(path: path, handle: handle, fixed: fixed, pos: point)
        case let .selectable(handle, _): coordinator.handleDrag = .selectable(handle: handle, pos: point)
        }
        let changed = dragTouchHandleView(at: currentTime)
        if coordinator.handleDrag.position != nil { moveSelectionHandleEdge(point) }
        return changed
    }

    public func touchHandleRelease() {
        let coordinator = selectionState.coordinator
        if case .field(_, .caret, _, _) = coordinator.handleDrag { coordinator.touchSelectionRevision &+= 1 }
        coordinator.handleDrag = .idle
        selectionState.edgeScroll.stop()
    }

    func dragTouchHandleView(at now: Double) -> Bool {
        switch selectionState.coordinator.handleDrag {
        case .idle, .host: return false
        case let .field(path, handle, fixed, pos):
            fillTextNearPath(path)
            return dragFieldHandle(path: path, handle: handle, fixed: fixed, point: pos, at: now)
        case let .selectable(handle, pos):
            fillTextNearPath(focusedPath)
            guard dragSelectableHandle(handle, point: pos) else { return false }
            dispatchSelectionChanges(at: now)
            dirtyCommit(at: now, external: false, why: CommitWhy.input)
            return true
        }
    }

    private static func stopBeside(_ fixed: Int, in text: String, before: Bool) -> Int? {
        let n = text.utf8.count
        let at = SelectionMath.floorCharBoundary(in: text, offset: min(n, fixed))
        if before { return at > 0 ? SelectionMath.floorCharBoundary(in: text, offset: at - 1) : nil }
        guard at < n else { return nil }
        let scalar = text.unicodeScalars[text.utf8.index(text.utf8.startIndex, offsetBy: at)]
        return at + scalar.utf8.count
    }

    private func dragFieldHandle(path: String, handle: TouchSelectionHandle, fixed: Int, point: Vec2, at now: Double) -> Bool {
        guard focusedPath == path, let i = focusedInputNodeIndex(),
              let lens = flatNodes[i].el.handlers.activeEditLens(in: state) else { touchHandleRelease(); return false }
        let node = flatNodes[i]
        var edit = lens.get(state)
        guard edit.preedit == nil else { return false }
        let before = (edit.anchor, edit.cursor)
        let hit = inputHit(node: node, windowPos: point, edit: edit, glyph: false).hit
        let at = hit.utf8Offset
        if handle == .caret {
            guard !isNodeReadOnly(i) else { return false }
            edit.setCaret(at)
            edit.caretAffinity = hit.affinity
        } else {
            let fixed = min(fixed, edit.text.utf8.count)
            let start = handle == .start
            guard var stop = Self.stopBeside(fixed, in: edit.text, before: start) else { return false }
            for pill in edit.pills where stop > pill.range.lowerBound && stop < pill.range.upperBound {
                stop = start ? pill.range.lowerBound : pill.range.upperBound
            }
            edit.setSelection(anchor: fixed, focus: start ? min(at, stop) : max(at, stop))
        }
        guard before != (edit.anchor, edit.cursor) else { return false }
        writeEdit(edit, through: lens, source: i)
        notifyInputSelectionChange(node.el, at: now)
        requestInstantGeometryCommit()
        dirtyCommit(at: now, external: false, why: CommitWhy.input)
        return true
    }

    private func dragSelectableHandle(_ handle: TouchSelectionHandle, point: Vec2) -> Bool {
        guard let holder = selectionHolderEnd(), var selection = selectionState.coordinator.phase.selection else {
            touchHandleRelease()
            return false
        }
        let fixed = selection.anchor, order = selectionTreeOrder(of: holder)
        var target: Int, offset: Int
        if let group = holder.groupPath {
            guard let hit = groupPointTarget(groupPath: group, anchorOrder: order, snaps: selectableSnapshots(), at: point) else { return false }
            target = hit.idx
            offset = hit.offset
        } else {
            guard let i = holder.mountedIdx else { return false }
            target = i
            offset = selectableHitOffset(node: flatNodes[i], windowPos: point)
        }
        guard let text = selectableNodeText(flatNodes[target]) else { return false }
        let land = selectionTreeOrder(mountedIdx: target)
        let start = handle == .start
        if start ? (land > order || land == order && offset >= fixed) : (land < order || land == order && offset <= fixed) {
            guard let i = holder.mountedIdx, let stop = Self.stopBeside(fixed, in: holder.text, before: start) else { return false }
            target = i
            offset = stop
        } else if (start && land < order && offset == text.utf8.count && fixed == 0)
                    || (!start && land > order && offset == 0 && fixed == holder.text.utf8.count) {
            let hasMiddle = holder.groupPath.flatMap(liveNode).map { g in
                selectionGroupTexts(g).contains { j in
                    let p = selectionTreeOrder(mountedIdx: j)
                    return p > min(order, land) && p < max(order, land) && selectableNodeText(flatNodes[j])?.isEmpty == false
                }
            } ?? false
            if !hasMiddle {
                guard let stop = Self.stopBeside(offset, in: text, before: start) else { return false }
                offset = stop
            }
        }
        let path = flatNodes[target].path
        guard selection.focus != offset || (selection.far?.path ?? selection.path) != path else { return false }
        selection.focus = offset
        selection.far = holder.path == path ? nil : SelectionFar(path: path, content: text, end: virtualEnd(forPath: path, offset: offset))
        replaceActiveSelection(selection)
        sealBetween()
        return true
    }
}
