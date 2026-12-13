import RuneMotion

public extension El {
    /// Let an enclosing row or canvas supply the cursor for disabled
    /// controls in this subtree. Explicit cursor choices still win.
    func noDisabledCursor(_ enabled: Bool = true) -> Self {
        var copy = self
        if enabled || suppressesDisabledCursor {
            copy.ensureCold().runtimeExtras["noDisabledCursor"] = enabled ? true : nil
        }
        return copy
    }
}

extension El {
    /// A scripted cursor region can supply a pointer even where no control
    /// handles a hit. Keep it transparent to clicks and hover events.
    package consuming func standaloneCursor(_ cursor: Cursor) -> Self {
        var copy = self.cursor(cursor)
        copy.ensureCold().runtimeExtras["standaloneCursor"] = true
        return copy
    }

    var suppressesDisabledCursor: Bool { runtimeExtra("noDisabledCursor") as? Bool == true }

    var hasControlRole: Bool {
        switch role {
        case .button, .checkbox, .combobox, .gridCell, .link, .menuItem, .menuItemCheckbox,
             .menuItemRadio, .option, .radio, .searchbox, .slider, .spinbutton, .switchControl,
             .tab, .textInput, .treeItem:
            return true
        default:
            return false
        }
    }

    var controlsCursor: Bool {
        if hasControlRole || hasEditLens || appDragSource != nil || attachedDragOutItem != nil { return true }
        guard hasAuthoredHandlers else { return false }
        let h = handlers
        return h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil
            || h.onDrag != nil || h.dragOut != nil
    }
}

extension Runtime {
    private func textboxDisabled(_ index: Int) -> Bool {
        let n = flatNodes[index]
        guard n.el.role == .textInput, !n.el.hasEditLens else { return false }
        var found = false
        for i in (index + 1)..<flatNodes.count {
            let child = flatNodes[i]
            if (child.parentIndex ?? -1) < index { break }
            if child.el.hasEditLens {
                found = true
                if !isNodeDisabled(i) { return false }
            }
        }
        return found
    }

    private func disabledControl(_ index: Int) -> Bool {
        flatNodes[index].el.controlsCursor && (isNodeDisabled(index) || textboxDisabled(index))
    }

    private func disabledCursorSuppressed(_ index: Int) -> Bool {
        var item: Int? = index
        while let i = item, flatNodes.indices.contains(i) {
            if flatNodes[i].el.suppressesDisabledCursor { return true }
            item = flatNodes[i].parentIndex
        }
        return false
    }

    private func explicitCursor(_ index: Int) -> Cursor? {
        let el = flatNodes[index].el
        if let selected = el.attachedCursor { return selected }
        return el.isSelectable && selectableLive(index) ? .text : nil
    }

    private func disabledControlCursor(_ index: Int) -> Cursor? {
        var item: Int? = index
        while let i = item, flatNodes.indices.contains(i) {
            if (i == index || disabledControl(i)), let cursor = explicitCursor(i) { return cursor }
            item = flatNodes[i].parentIndex
        }
        return nil
    }

    private func cursorAncestor(_ parent: Int, of child: Int) -> Bool {
        var item: Int? = child
        while let i = item, i >= parent, flatNodes.indices.contains(i) {
            if i == parent { return true }
            item = flatNodes[i].parentIndex
        }
        return false
    }

    /// Resolve the live cursor separately from press and hover. A disabled
    /// button may show a forbidden cursor without becoming a click target.
    /// The point index includes nodes without handlers, so both passes can
    /// reuse one ordered candidate list even on dense canvases.
    private func cursorTarget(at point: Vec2) -> Int? {
        syncRetainedHitsForInput()
        guard blockingModal(at: point) == nil else { return nil }
        let paths = paintCandidates(at: point)
        typealias Candidate = (index: Int, rank: Int)
        var primary: Candidate?
        var secondary: [(hit: Candidate, source: Int)] = []
        var disabledOverride: Candidate?
        var decoration: Candidate?
        var baseRank: Int?
        var fallbackCursor: Int?
        for rank in paths.indices.reversed() {
            let path = paths[rank]
            guard let i = nodeByPath[path], flatNodes.indices.contains(i), hoverAllowed(i),
                  let hit = hitGeometryByPath[path], hit.contains(point),
                  acceptsPointer(i, geometry: hit, at: point) else { continue }
            let node = flatNodes[i]
            let el = node.el
            let disabled = isNodeDisabled(i) || textboxDisabled(i)
            let hasLink = hasActiveTextLinks(el) && !disabled
            let linkOnly = hasLink && !el.isSelectable && linkIndex(atPath: path, at: point) == nil
            if disabled, el.controlsCursor,
               (cxSettings.viewDefaults.disabledCursor != nil && !disabledCursorSuppressed(i))
                || disabledControlCursor(i) != nil {
                disabledOverride = disabledOverride ?? (i, rank)
                continue
            }
            if !linkOnly, primaryPressHitPredicate(node) || el.isWindowDrag || el.noWindowDrag
                || el._cold?.windowResizeEdge != nil || el.role == .textInput || hasLink
                || (el.isSelectable && selectableLive(i)) {
                primary = (i, rank)
                break
            }
            // Image placeholders can carry their own cursor before their
            // pixels or preview gesture arrive. They do not claim a press.
            let imageCursor = el.role == .image && el.attachedCursor != nil && !disabled
            if !linkOnly, hit.isInteractiveBlocker || Self.hoverHitPredicate(node) || imageCursor
                || el._cold?.imageMenu != nil || el.handlers.onSecondaryClick != nil || el.handlers.onMiddlePress != nil
                || el.handlers.onPointerMove != nil || el.handlers.onHoverChange != nil {
                baseRank = rank
                var item: Int? = i
                while let j = item, flatNodes.indices.contains(j) {
                    if explicitCursor(j) != nil {
                        secondary.append(((i, rank), j))
                        break
                    }
                    item = flatNodes[j].parentIndex
                }
            } else if !disabled, el.attachedCursor != nil {
                decoration = decoration ?? (i, rank)
                // Bare Swift cursors work on the root. Scripted regions can
                // also opt into this fallback even when nested.
                if fallbackCursor == nil, node.parentIndex == nil || el.runtimeExtra("standaloneCursor") as? Bool == true {
                    fallbackCursor = i
                }
            }
        }
        // An observer inheriting the primary target's own cursor must
        // not mask a grip or a more specific hit painted underneath.
        var target = primary
        for candidate in secondary {
            if let primary, cursorAncestor(candidate.source, of: primary.index) { continue }
            target = candidate.hit
            break
        }
        // A decoration only overrides a real hit painted below it. The
        // cursor on a disabled control also applies in otherwise empty space.
        if let decoration, let rank = target?.rank ?? baseRank, decoration.rank > rank {
            target = decoration
        }
        if let disabledOverride, disabledOverride.rank > (target?.rank ?? -1) {
            return disabledOverride.index
        }
        return target?.index ?? fallbackCursor
    }

    internal func cursorOrigin() -> Int? { cursorOrigin(at: pointerPosition) }

    private func cursorOrigin(at point: Vec2) -> Int? {
        if selectionState.isDraggingSelection { return selectionHolderNode() }
        if let press = pressedPath ?? longPress.active?.path {
            guard let i = nodeByPath[press], flatNodes.indices.contains(i), hoverAllowed(i),
                  !subtreeExiting(i) else { return nil }
            return i
        }
        if let held = heldHover(), let i = held, flatNodes.indices.contains(i) { return i }
        return cursorTarget(at: point)
    }

    private func inputUsesPointer(_ index: Int, at point: Vec2) -> Bool {
        let el = flatNodes[index].el
        guard el.hasEditLens else { return false }
        let dragging = activeDrag?.isTextSelectionDrag == true
        let stationary = inputMachines.currentDoubleClickPair?.moved == false
        if el.handlers.onLink != nil, !dragging || (stationary && pressedLink?.fieldID != nil),
           fieldLink(flatNodes[index], at: point) != nil { return true }
        return el.handlers.onPillPress != nil && !inputMachines.currentMods.shift && (!dragging || stationary)
            && inputPillAt(index, x: point.x, y: point.y) != nil
    }

    internal func routedCursor() -> Cursor {
        resolvedCursor(at: pointerPosition).cursor
    }

    private func resolvedCursor(at point: Vec2) -> (cursor: Cursor, owner: Int?, link: Int?) {
        let inside = point.x >= 0 && point.y >= 0
            && point.x < viewport.x && point.y < viewport.y
        if let override = cursorOverride { return (inside || hookPointer != nil ? override : .default, nil, nil) }
        guard inside else { return (.default, nil, nil) }
        if let pan = slice2State.autoscroll.cursor { return (pan, nil, nil) }
        guard var i = cursorOrigin(at: point) else { return (.default, nil, nil) }
        let leaf = flatNodes[i].el
        if inputTextDrag?.active == true, let cursor = inputDragCursor(i, at: point) { return (cursor, i, nil) }
        if leaf.attachedCursor == nil, leaf.hasEditLens || leaf.role == .textInput || leaf.role == .searchbox,
           !isNodeDisabled(i) && !textboxDisabled(i) {
            if let cursor = inputDragCursor(i, at: point) { return (cursor, i, nil) }
            return (inputUsesPointer(i, at: point) ? .pointer : .text, i, nil)
        }
        if !selectionState.isDraggingSelection, !isNodeDisabled(i),
           leaf.isSelectable || leaf.attachedCursor == nil,
           let cursor = linkCursor(atPath: flatNodes[i].path, at: point) {
            return (cursor, i, linkIndex(atPath: flatNodes[i].path, at: point))
        }
        if explicitCursor(i) == nil, let edge = bareResizeEdge(flatNodes[i]) {
            return (TitlebarResizeEdges.cursor(for: edge), i, nil)
        }
        if leaf.attachedCursor == nil, !isNodeDisabled(i), leaf.role == .link || leaf.a11yHref != nil {
            return (.pointer, i, nil)
        }
        let defaults = cxSettings.viewDefaults
        while true {
            if let cursor = explicitCursor(i) { return (cursor, i, nil) }
            if disabledControl(i) {
                if let cursor = disabledControlCursor(i) { return (cursor, i, nil) }
                if !disabledCursorSuppressed(i) {
                    if let cursor = defaults.disabledCursor { return (cursor, i, nil) }
                    if defaults.pressCursor != nil { return (.default, i, nil) }
                }
            } else if let press = defaults.pressCursor {
                if isNodeDisabled(i) || textboxDisabled(i) {
                    if !disabledCursorSuppressed(i) { return (.default, i, nil) }
                } else {
                    let handlers = flatNodes[i].el.handlers
                    if handlers.onClick != nil || handlers.onClickPress != nil || handlers.onDoubleClick != nil {
                        return (press, i, nil)
                    }
                }
            }
            guard let p = flatNodes[i].parentIndex else { return (.default, i, nil) }
            i = p
        }
    }
}

extension Runtime {
    /// Query presentation geometry without synthesizing a move or invoking
    /// input callbacks. This also supports out-of-order UIKit region queries.
    func pointerTarget(at point: Vec2) -> PointerTarget {
        guard point.x >= 0, point.y >= 0, point.x < viewport.x, point.y < viewport.y else { return .init() }
        let resolved = resolvedCursor(at: point)
        var target = PointerTarget(cursor: resolved.cursor)
        guard let i = resolved.owner, flatNodes.indices.contains(i) else { return target }
        let node = flatNodes[i]
        target.targetID = node.nodeId.rawValue
        let z = zoom()
        let presentation = scene.presented(node.nodeId)
        let drawnScale = abs(presentation?.scale.y ?? 1)
        var corner: Float = 0
        if let link = resolved.link {
            target.targetID ^= (UInt64(link) &+ 1) &* 0x9e37_79b9_7f4a_7c15
            corner = 4
        } else if let r = presentation?.radius {
            corner = max(r.topLeft, r.topRight, r.bottomLeft, r.bottomRight) * drawnScale
        }
        if corner.isFinite && corner > 0 { target.cornerRadius = corner * z }
        if let geometry = hitGeometryByPath[node.path] {
            let base = geometry.turn?.bbox(geometry.rect) ?? geometry.rect
            let clip = geometry.parentScreenClip ?? geometry.outerClip
            var left = max(base.left, clip.left), top = max(base.top, clip.top)
            var right = min(base.right, clip.right), bottom = min(base.bottom, clip.bottom)
            if let link = resolved.link, let box = drawnLinkRect(atPath: node.path, linkIndex: link, point: point) {
                left = max(left, box[0])
                top = max(top, box[1])
                right = min(right, box[0] + box[2])
                bottom = min(bottom, box[1] + box[3])
            }
            let rect = SIMD4(left, top, right - left, bottom - top)
            target.rect = PointerTarget.scaled(rect, radius: corner, zoom: z)?.0
        }
        if resolved.cursor == .text {
            let line = node.el.textStyle.linePx() * drawnScale * z
            target.beamLength = node.el.plainText != nil && line.isFinite && line > 0 ? line : target.rect?.w
        }
        return target
    }

    func currentPointerTarget() -> PointerTarget { pointerTarget(at: pointerPosition) }

    @discardableResult
    func windowPointerHover(_ p: Vec2, telemetry: PointerTelemetry, at time: Double) -> Bool {
        guard let point = mapWindowPoint(p) else { return observePointerLeave(at: time) }
        return dispatchPlatformHover(at: point, time: time, telemetry: telemetry)
    }
}
