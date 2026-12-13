import RuneMotion

public extension El {
    /// Press inside selected text to move it, copy it to another field,
    /// or drag it to another application. Secure fields never export text.
    func dragSelection(_ enabled: Bool) -> Self {
        guard hasEditLens else { return self }
        var copy = self
        copy.ensureCold().dragSelectionEnabled = enabled
        return copy
    }
}

struct InputDropCaret: Hashable {
    let path: String
    let byte: Int
    let side: TextAffinity
}

/// Keep only the original position and range during a pointer drag. The
/// payload is materialized once the destination has been determined.
final class InputTextDrag {
    let source: String
    let selection: Range<Int>
    let readOnly: Bool
    let down: Vec2
    let threshold: Float
    var active = false
    var target: InputDropCaret?
    var outsideAttempted = false

    init(source: String, selection: Range<Int>, readOnly: Bool, down: Vec2, threshold: Float) {
        self.source = source
        self.selection = selection
        self.readOnly = readOnly
        self.down = down
        self.threshold = threshold
    }
}

struct TransferredTextMove {
    let range: Range<Int>
    let text: String
}

extension Runtime {
    var textDragDropCaret: InputDropCaret? {
        if let drag = inputTextDrag, drag.active { return drag.target }
        return externalTextCaret
    }

    func textDragDropCaret(for path: String) -> InputDropCaret? {
        guard let caret = textDragDropCaret, caret.path == path else { return nil }
        return caret
    }

    func setExternalTextCaret(_ caret: InputDropCaret?) {
        guard externalTextCaret != caret else { return }
        externalTextCaret = caret
        redrawPressFeedback()
    }

    private func textDragCopies(_ mods: Mods) -> Bool {
        keyPlatform == .mac ? mods.alt : mods.ctrl
    }

    func canDropTextIntoInput(_ index: Int) -> Bool {
        guard flatNodes.indices.contains(index), !subtreeExiting(index), hoverAllowed(index),
              !isNodeDisabled(index) else { return false }
        let node = flatNodes[index]
        return !node.isHidden && node.el.hasEditAccess && !isReadOnlyField(node.el)
            && node.el.handlers.activeEditLens(in: state) != nil
    }

    private func exportableInput(_ index: Int) -> TextEdit? {
        guard flatNodes.indices.contains(index), !subtreeExiting(index), hoverAllowed(index),
              !isNodeDisabled(index) else { return nil }
        let node = flatNodes[index]
        guard !node.isHidden, !node.el.isSecure, !node.el.inheritsSecureText,
              node.el._cold?.dragSelectionEnabled != false,
              let edit = node.el.handlers.activeEditLens(in: state)?.get(state),
              !edit.isSecure, edit.hasSelection, edit.preedit == nil else { return nil }
        return edit
    }

    private func pointInInputSelection(_ index: Int, at point: Vec2) -> Range<Int>? {
        guard flatNodes.indices.contains(index), focusedPath == flatNodes[index].path,
              let edit = exportableInput(index) else { return nil }
        let path = flatNodes[index].path
        let local = hitGeometryByPath[path]?.turn?.unturn(point) ?? point
        fillTextNearNode(index)
        let layout = fieldSelectionGeometry(primaryOnly: true)
        guard layout.path == path, layout.boxes.contains(where: { box in
            box.count == 4 && local.x >= box[0] && local.x <= box[0] + box[2]
                && local.y >= box[1] && local.y <= box[1] + box[3]
        }) else { return nil }
        return edit.selectedUTF8Range
    }

    func armInputTextDrag(_ index: Int, at point: Vec2, direct: Bool, mods: Mods) -> Bool {
        guard !mods.shift, !inputMachines.currentMods.shift, clickCount == 1,
              currentPointerTelemetry.kind != .touch,
              let selected = pointInInputSelection(index, at: point) else { return false }
        let node = flatNodes[index]
        if direct {
            if node.el.handlers.onInputPress != nil { return false }
            if node.el.handlers.onPillPress != nil && inputPillAt(index, x: point.x, y: point.y) != nil { return false }
        }
        inputTextDrag = InputTextDrag(source: node.path, selection: selected,
                                      readOnly: !node.el.hasEditAccess || isReadOnlyField(node.el),
                                      down: point, threshold: node.el.handlers.dragThreshold ?? DragItem.defaultThreshold)
        caretBlinkMachine.activity()
        return true
    }

    func inputDropCaret(_ index: Int, at point: Vec2) -> InputDropCaret? {
        guard canDropTextIntoInput(index) else { return nil }
        fillTextNearNode(index)
        let node = flatNodes[index]
        guard let edit = node.el.handlers.activeEditLens(in: state)?.get(state) else { return nil }
        let hit = inputHit(node: node, windowPos: point, edit: edit, glyph: false).hit
        return InputDropCaret(path: node.path, byte: edit.snapDropOffset(hit.utf8Offset), side: hit.affinity)
    }

    private func inputDropTarget(_ drag: InputTextDrag, at point: Vec2) -> InputDropCaret? {
        guard let top = hitTestDetailed(at: point, predicate: { [self] in admitsNodeHit($0) }),
              let i = textboxInput(top.node.index), let target = inputDropCaret(i, at: point) else { return nil }
        if target.path == drag.source && target.byte >= drag.selection.lowerBound &&
            target.byte <= drag.selection.upperBound { return nil }
        return target
    }

    func moveInputTextDrag(to point: Vec2, at now: Double) {
        guard let drag = inputTextDrag else { return }
        if !drag.active {
            guard DragItem.pastThreshold(from: drag.down, to: point, threshold: drag.threshold) else { return }
            drag.active = true
            inputMachines.pressClicks.clear()
            inputMachines.currentDoubleClickPair = nil
            pressedLink = nil
        }
        guard let index = currentNodeIndex(drag.source), exportableInput(index) != nil else {
            cancelInputTextDrag()
            return
        }
        let old = drag.target
        if appDragInViewport(point) {
            drag.outsideAttempted = false
            drag.target = inputDropTarget(drag, at: point)
        } else {
            drag.target = nil
            if !drag.outsideAttempted {
                drag.outsideAttempted = true
                _ = handoffInputTextDrag(at: point, now: now)
            }
        }
        if old != drag.target { redrawPressFeedback() }
    }

    @discardableResult
    func cancelInputTextDrag() -> Bool {
        guard inputTextDrag != nil else { return false }
        inputTextDrag = nil
        releaseInputTextDrag()
        return true
    }

    private func releaseInputTextDrag() {
        primaryPointerHeld = false
        pressedPath = nil
        pressedKey = nil
        pressedTint = nil
        pressedLink = nil
        pressedPointerInside = false
        inputMachines.currentDoubleClickPair = nil
        armedDragOut = nil
        redrawPressFeedback()
    }

    func finishInputTextDrag(at point: Vec2, mods: Mods, now: Double) -> Bool {
        guard let drag = inputTextDrag else { return false }
        inputTextDrag = nil
        releaseInputTextDrag()
        guard let index = currentNodeIndex(drag.source), let edit = exportableInput(index),
              edit.selectedUTF8Range == drag.selection else { return true }
        let node = flatNodes[index]
        if !drag.active {
            guard let lens = node.el.handlers.activeEditLens(in: state) else { return true }
            var updated = edit
            let hit = textCaretHit(node: node, windowPos: point, edit: edit)
            updated.setCursor(hit, extendSelection: mods.shift)
            writeEdit(updated, through: lens, source: index)
            if updated.selectionDiffers(from: edit) { notifyInputSelectionChange(node.el, at: now) }
            caretBlinkMachine.activity()
            pendingCaretFollow = true
            dirtyCommit(at: now, why: CommitWhy.input, inputChange: false)
            return true
        }
        guard appDragInViewport(point) else { return true }
        let copy = drag.readOnly || isReadOnlyField(node.el) || textDragCopies(mods)
        if let target = inputDropTarget(drag, at: point) {
            applyInputTextDrag(drag, to: target, copy: copy, at: now)
        } else if hitTestDetailed(at: point, predicate: { $0.el.handlers.drop?.onDropText != nil }) != nil {
            let plain = node.el._cold?.pillCopyTextLookup.map { edit.selectedWithPills($0) } ?? edit.selectedText
            if !plain.isEmpty { _ = dropText(plain, at: point, mods: mods, at: now) }
        }
        return true
    }

    func inputDragCursor(_ index: Int, at point: Vec2) -> Cursor? {
        if let drag = inputTextDrag, drag.active {
            return drag.target != nil && (drag.readOnly || textDragCopies(inputMachines.currentMods)) ? .copy : .default
        }
        guard activeDrag == nil, !inputMachines.currentMods.shift, pointInInputSelection(index, at: point) != nil
            else { return nil }
        return .default
    }

    @discardableResult
    func handoffInputTextDrag(at point: Vec2, now: Double) -> Bool {
        guard inputMachines.osDragSupported, let drag = inputTextDrag, drag.active,
              let index = currentNodeIndex(drag.source), let edit = exportableInput(index),
              edit.selectedUTF8Range == drag.selection else { return false }
        let node = flatNodes[index]
        let plain = node.el._cold?.pillCopyTextLookup.map { edit.selectedWithPills($0) } ?? edit.selectedText
        guard !plain.isEmpty else { return false }
        var item = DragItem().text(plain)
        if edit.isRichEnabled {
            let html = edit.toHTML(range: drag.selection)
            if !html.isEmpty { item = item.data("text/html", html) }
        }
        let canMove = !drag.readOnly && canDropTextIntoInput(index)
        if canMove { item = item.allowMove() }
        let bounds = presentedRectByPath[drag.source] ?? node.targetRect
        let rect = Self.dragOutVisibleRect(bounds: bounds, clip: dragOutParentClip(path: drag.source))
        let start = DragOutStart(item: item, rect: rect, bounds: bounds, press: point, key: node.key)
        inputTextDrag = nil
        let ok = beginDragOut(start, path: drag.source, now: now, onStart: node.el.handlers.onDragStart,
                              onEnd: node.el.handlers.onDragOutEnd, deferred: true)
        if ok && canMove {
            dragOutSessions.last?.pendingTextMove = TransferredTextMove(range: drag.selection, text: plain)
        }
        return ok
    }

    func finishTransferredText(_ source: TransferredTextMove, path: String, at now: Double) {
        guard let index = currentNodeIndex(path), exportableInput(index) != nil else { return }
        _ = mutateDropInput(path, at: now) { edit in
            guard !edit.isSecure, edit.selectedUTF8Range == source.range,
                  edit.selectedText.utf8.elementsEqual(source.text.utf8) else { return false }
            return edit.deleteDragSource(source.range)
        }
    }
}
