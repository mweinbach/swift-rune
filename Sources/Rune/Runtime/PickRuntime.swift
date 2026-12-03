import Foundation
import RuneMotion

// MARK: - Stack Picking, Element Queries & Deferred Tx Reads (`crates/rune/src/runtime/pick.rs`, `elements.rs`)

extension Runtime {
    /// Collects `El.data(_:)` values from node `index` up through its ancestors, nearest first.
    internal func collectUserDataChain(from index: Int) -> [any Sendable] {
        var chain: [any Sendable] = []
        var cur: Int? = index
        while let i = cur, flatNodes.indices.contains(i) {
            if let data = flatNodes[i].el._cold?.userData {
                chain.append(data)
            }
            cur = flatNodes[i].parentIndex
        }
        return chain
    }

    /// Builds a `Picked` value with full drawn rect, unscaled local coordinates, and ancestor data chain.
    internal func makePicked(index: Int, at windowPoint: Vec2) -> Picked {
        let node = flatNodes[index]
        let rect: MotionRect
        let localPt: Vec2
        if let hit = hitGeometryByPath[node.path] {
            rect = hit.rect
            let unturned = hit.unturnedLocalPoint(for: windowPoint) ?? windowPoint
            let scale = max(1e-4, node.inheritedScale)
            localPt = Vec2((unturned.x - rect.x) / scale, (unturned.y - rect.y) / scale)
        } else {
            rect = presentedRectByPath[node.path] ?? node.targetRect
            let scale = max(1e-4, node.inheritedScale)
            localPt = Vec2((windowPoint.x - rect.x) / scale, (windowPoint.y - rect.y) / scale)
        }
        return Picked(
            path: node.path,
            key: node.key,
            rect: [rect.left, rect.top, rect.width, rect.height],
            local: [localPt.x, localPt.y],
            dataChain: collectUserDataChain(from: index)
        )
    }

    /// Whether node `i` qualifies as an interactive hit target (`Pick::interactive`).
    internal func isInteractivePickTarget(_ i: Int) -> Bool {
        let node = flatNodes[i]
        if node.effectiveInert || subtreeExiting(i) || !hoverAllowed(i) { return false }
        let el = node.el
        if el.a11yDisabled { return false }
        if el.explicitHit || el.focusable || el.isSelectable || el.isModal || el.isWindowDrag
            || el.role == .textInput || el.attachedDragOutItem != nil || el.appDragSource != nil || el._cold?.windowResizeEdge != nil {
            return true
        }
        if !el.textLinks.isEmpty { return true }
        guard el.hasAuthoredHandlers else { return false }
        let h = el.handlers
        return h.onClick != nil || h.onClickPress != nil || h.onDoubleClick != nil
            || h.onSecondaryClick != nil || h.onMiddlePress != nil || h.onDrag != nil
            || h.dragOut != nil || h.onPointerDown != nil || h.onPointerUp != nil
            || h.onPointerMove != nil || h.onHover != nil || h.onHoverChange != nil
            || h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil
            || h.onSmartMagnify != nil || h.editLens != nil || h.onLink != nil
            || h.onLinkSecondary != nil || h.pointerLockHandler != nil || !h.edgeDrags.isEmpty
    }

    /// Whether node `i` qualifies as a drop target (`Pick::drop_targets`).
    internal func isDropPickTarget(_ i: Int) -> Bool {
        let node = flatNodes[i]
        if node.effectiveInert || subtreeExiting(i) || !hoverAllowed(i) { return false }
        let el = node.el
        if el.a11yDisabled { return false }
        // In-app payload drop targets are drop hits too (`hit.rs` `h.drop.is_some() || h.app_drop.is_some()`).
        if el.appDropTarget != nil { return true }
        guard el.hasAuthoredHandlers, let drop = el.handlers.drop else { return false }
        return drop.onDropFiles != nil || drop.onDropHover != nil || drop.onDropMove != nil
            || drop.onDropHoverWithin != nil || drop.onDropMoveWithin != nil
            || drop.acceptsDrag != nil || drop.dropFeedback != nil
    }

    /// All elements under `(x, y)` in front-to-back paint order (`Runtime::elements_at`).
    public func elementsAt(_ x: Float, _ y: Float) -> [Picked] {
        elementsAtWithin(nil, x: x, y: y, pick: .default)
    }

    /// All elements under `(x, y)` matching `pick` in front-to-back paint order (`Runtime::elements_at_with`).
    public func elementsAtWith(_ x: Float, _ y: Float, pick: Pick) -> [Picked] {
        elementsAtWithin(nil, x: x, y: y, pick: pick)
    }

    /// All elements inside `within` under `(x, y)` in front-to-back paint order (`Runtime::elements_at_in`).
    public func elementsAtIn(_ within: String, x: Float, y: Float) -> [Picked] {
        elementsAtWithin(within, x: x, y: y, pick: .default)
    }

    /// All elements inside `within` under `(x, y)` matching `pick` in front-to-back paint order (`Runtime::elements_at_in_with`).
    public func elementsAtInWith(_ within: String, x: Float, y: Float, pick: Pick) -> [Picked] {
        elementsAtWithin(within, x: x, y: y, pick: pick)
    }

    /// Shared stack-picking implementation matching `crates/rune/src/runtime/pick.rs`.
    internal func elementsAtWithin(_ within: String?, x: Float, y: Float, pick: Pick) -> [Picked] {
        guard x.isFinite, y.isFinite else { return [] }
        let scopePath: String?
        if let within {
            guard let found = flatNodes.first(where: { selectsElementSelector(within, path: $0.path, key: $0.key) }) else {
                return []
            }
            scopePath = found.path
        } else {
            scopePath = nil
        }

        let point = Vec2(x, y)
        let filtering = pick.onlyInteractive || pick.onlyDropTargets
        let allowTransparent = pick.includeTransparent && !filtering

        let candidates: [String]
        if !hitGeometryByPath.isEmpty {
            let order = hasPaintOrder ? paintOrderPaths : flatNodes.map(\.path)
            candidates = pickCandidates.paths(at: point, viewport: viewport, order: order, geometry: hitGeometryByPath)
        } else {
            candidates = flatNodes.map(\.path)
        }

        var results: [Picked] = []
        var seen: Set<String> = []
        for path in candidates.reversed() {
            if let scopePath, !Self.pickPathInScope(path, scope: scopePath) { continue }
            guard !seen.contains(path) else { continue }
            if !hitGeometryByPath.isEmpty {
                guard let hit = hitGeometryByPath[path], !hit.isExiting else { continue }
                if !allowTransparent && hit.opacity <= 0.001 { continue }
                guard hit.contains(point) else { continue }
                if let idx = nodeByPath[path] {
                    if filtering {
                        let matchInteractive = pick.onlyInteractive && isInteractivePickTarget(idx)
                        let matchDrop = pick.onlyDropTargets && isDropPickTarget(idx)
                        if !(matchInteractive || matchDrop) { continue }
                    }
                    seen.insert(path)
                    results.append(makePicked(index: idx, at: point))
                } else if !filtering {
                    // Published / synthetic hit geometry whose node is no longer in `flatNodes`
                    // (e.g. uncommitted rebuild before next render or unit-injected paint order).
                    seen.insert(path)
                    let rect = hit.rect
                    let unturned = hit.unturnedLocalPoint(for: point) ?? point
                    let localPt = Vec2(unturned.x - rect.x, unturned.y - rect.y)
                    let key: String? = {
                        guard let atRange = path.range(of: "/@", options: .backwards) else { return nil }
                        let suffix = String(path[atRange.upperBound...])
                        return suffix.contains("/") ? nil : suffix
                    }()
                    results.append(Picked(
                        path: path,
                        key: key,
                        rect: [rect.left, rect.top, rect.width, rect.height],
                        local: [localPt.x, localPt.y],
                        dataChain: []
                    ))
                }
            } else {
                guard let idx = nodeByPath[path] else { continue }
                let node = flatNodes[idx]
                if subtreeExiting(idx) { continue }
                if !allowTransparent && node.el.opacity <= 0.001 { continue }
                let rect = presentedRectByPath[path] ?? node.targetRect
                guard halfOpenContains(rect, point) else { continue }
                if filtering {
                    let matchInteractive = pick.onlyInteractive && isInteractivePickTarget(idx)
                    let matchDrop = pick.onlyDropTargets && isDropPickTarget(idx)
                    if !(matchInteractive || matchDrop) { continue }
                }
                seen.insert(path)
                results.append(makePicked(index: idx, at: point))
            }
        }
        return results
    }

    private static func pickPathInScope(_ path: String, scope: String) -> Bool {
        if path == scope { return true }
        guard path.hasPrefix(scope) else { return false }
        return path[path.index(path.startIndex, offsetBy: scope.count)] == "/"
    }

    /// Presented key of the currently focused element, if mounted (`Runtime::presented_focus_key`).
    public func presentedFocusKey() -> String? {
        guard let fp = focusedPath, let idx = nodeByPath[fp] else { return nil }
        return flatNodes[idx].key
    }

    /// Hit-tests the UTF-8 byte offset inside text element `key` at window point `(x, y)` (`Runtime::text_offset_at`).
    public func textOffsetAt(_ key: String, x: Float, y: Float) -> Int? {
        guard x.isFinite, y.isFinite else { return nil }
        guard let idx = flatNodes.firstIndex(where: { selectsElementSelector(key, path: $0.path, key: $0.key) }) else {
            return nil
        }
        let node = flatNodes[idx]
        if node.el.isSecure { return nil }
        let pt = Vec2(x, y)
        if let editLens = node.el.handlers.editLens {
            let edit = editLens.get(state)
            if edit.isSecure { return nil }
            return textCaretHit(node: node, windowPos: pt, edit: edit).utf8Offset
        }
        if let posText = node.el._cold?.positionedTextPayload {
            let rect = presentedRectByPath[node.path] ?? node.targetRect
            let lx = x - rect.x
            let ly = y - rect.y
            return Self.positionedTextOffsetAt(posText, localX: lx, localY: ly)
        }
        let plain: String?
        if let p = node.el.plainText {
            plain = p
        } else if let spans = node.el.richSpans {
            plain = spans.map(\.text).joined()
        } else if let lt = node.el.liveText {
            plain = lt.get()
        } else {
            plain = nil
        }
        guard let text = plain else { return nil }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let contentX = rect.x + node.el.layout.padding.left + node.el.borderWidth
        let contentY = rect.y + node.el.layout.padding.top + node.el.borderWidth
        let maxW = max(0, rect.width - node.el.layout.padding.left - node.el.layout.padding.right - node.el.borderWidth * 2)
        let shaped = textSystem.shape(
            text: text,
            style: node.el.textStyle,
            maxWidth: node.el.textStyle.wrap == .noWrap ? nil : maxW,
            pixelScale: pixelScale,
            emitGlyphs: false
        )
        let off = textSystem.hitTestUTF8Offset(in: shaped, localX: x - contentX, localY: y - contentY, pixelScale: pixelScale)
        return max(0, min(text.utf8.count, off))
    }

    /// Queries the visual line metrics containing `byteOffset` in text element `key` (`Runtime::text_line`).
    public func textLine(_ key: String, byteOffset: Int) -> TextLine? {
        guard let idx = flatNodes.firstIndex(where: { selectsElementSelector(key, path: $0.path, key: $0.key) }) else {
            return nil
        }
        let node = flatNodes[idx]
        if node.el.isSecure { return nil }
        let clampedOffset = max(0, byteOffset)
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let padL = node.el.layout.padding.left + node.el.borderWidth
        let padT = node.el.layout.padding.top + node.el.borderWidth
        let maxW = max(0, rect.width - padL - node.el.layout.padding.right - node.el.borderWidth)

        let text: String
        // A field showing concealed/replaced ranges or line-widget gaps reads its drawn layout
        // (`Runtime::text_line` over the node's text layout, 226090a5e/8f48c9eb7).
        var drawn: (edit: TextEdit, resolved: ElResolvedInput)? = nil
        if let editLens = node.el.handlers.editLens {
            let edit = editLens.get(state)
            if edit.isSecure { return nil }
            text = edit.text
            let shown = node.el.withEditDisplayOverrides(edit)
            if shown.hasDisplayTransforms || node.el.hasLineWidgets {
                drawn = (shown, ElDisplayResolver.resolveInput(el: node.el, edit: shown, innerWidth: maxW, pxScale: pixelScale))
            }
        } else if let p = node.el.plainText {
            text = p
        } else if let spans = node.el.richSpans {
            text = spans.map(\.text).joined()
        } else if let lt = node.el.liveText {
            text = lt.get()
        } else {
            return nil
        }

        let offset = min(clampedOffset, text.utf8.count)
        var shaped = textSystem.shape(
            text: text,
            style: node.el.textStyle,
            maxWidth: node.el.textStyle.wrap == .noWrap ? nil : maxW,
            pixelScale: pixelScale,
            emitGlyphs: false
        )
        var lineOffset = offset
        var modelStart: (Int) -> Int = { $0 }
        if let (edit, resolved) = drawn {
            shaped = textSystem.shape(text: resolved.renderedString, spans: resolved.spans, pills: resolved.pills,
                                      style: resolved.style, maxWidth: resolved.maxWidthForShape,
                                      pixelScale: pixelScale, emitGlyphs: false)
            if !resolved.lineWidgets.isEmpty {
                shaped = shaped.withLineWidgetGaps(resolved.lineWidgets, scale: pixelScale).shaped
            }
            lineOffset = min(edit.displayIndex(forUTF8Offset: offset), resolved.renderedString.utf8.count)
            if edit.hasDisplayTransforms { modelStart = { edit.modelIndex($0) } }
        }
        let lineHeight = max(1.0, shaped.lineHeight > 0 ? shaped.lineHeight : (node.el.textStyle.lineHeight ?? (node.el.textStyle.size * 1.25)))
        var lines: [(start: Int, end: Int, x: Float, y: Float, width: Float)] = []
        #if canImport(CoreText) && canImport(CoreGraphics)
        for line in shaped.lineStrings {
            let end = line.utf8Start + line.text.utf8.count
            lines.append((start: line.utf8Start, end: end, x: line.originX, y: line.originY, width: shaped.size.x))
        }
        #else
        for line in shaped.portableLines {
            let end = line.utf8Start + line.text.utf8.count
            let w = line.charOffsets.last ?? shaped.size.x
            lines.append((start: line.utf8Start, end: end, x: line.originX, y: line.originY, width: w))
        }
        #endif
        if lines.isEmpty {
            return TextLine(
                rect: [rect.x + padL, rect.y + padT, shaped.size.x, lineHeight],
                start: 0,
                prev: nil,
                next: nil
            )
        }
        var chosenIdx = 0
        // A byte where a wrapped line ends and the next begins sits on the next line.
        if drawn != nil, let wrapped = lines.indices.dropFirst().first(where: {
            lines[$0].start == lineOffset && lines[$0 - 1].end == lineOffset
        }) {
            chosenIdx = wrapped
        } else {
        for (i, line) in lines.enumerated() {
            if lineOffset >= line.start && lineOffset <= line.end {
                chosenIdx = i
                break
            }
            if lineOffset > line.end {
                chosenIdx = i
            }
        }
        }
        let chosen = lines[chosenIdx]
        let lx = rect.x + padL + chosen.x
        let ly = rect.y + padT + chosen.y
        return TextLine(
            rect: [lx, ly, max(0, chosen.width), lineHeight],
            start: modelStart(chosen.start),
            prev: chosenIdx > 0 ? modelStart(lines[chosenIdx - 1].start) : nil,
            next: (chosenIdx + 1 < lines.count) ? modelStart(lines[chosenIdx + 1].start) : nil
        )
    }

    internal static func positionedTextOffsetAt(_ text: PositionedText, localX: Float, localY: Float) -> Int? {
        guard !text.entries.isEmpty else { return 0 }
        var totalBytes = 0
        var ranges: [(start: Int, end: Int, entry: PositionedText.Entry)] = []
        for entry in text.entries {
            let start = totalBytes
            let end = start + entry.text.utf8.count
            ranges.append((start, end, entry))
            totalBytes = end
        }
        guard totalBytes > 0 else { return 0 }
        var best = ranges[0]
        var bestDist = Float.greatestFiniteMagnitude
        for r in ranges {
            let lh = r.entry.style.lineHeight ?? (r.entry.style.size * 1.25)
            let estW = Float(max(1, r.entry.text.count)) * r.entry.style.size * 0.6
            let cx = r.entry.x + estW * 0.5
            let cy = r.entry.y + lh * 0.5
            let dx = localX - cx
            let dy = (localY - cy) * 2.0
            let dist = dx * dx + dy * dy
            if dist < bestDist {
                bestDist = dist
                best = r
            }
        }
        let estW = max(1.0, Float(max(1, best.entry.text.count)) * best.entry.style.size * 0.6)
        let frac = ((localX - best.entry.x) / estW).clamped(to: 0...1)
        let count = best.end - best.start
        let chosen = best.start + Int((Float(count) * frac).rounded())
        return max(0, min(totalBytes, chosen))
    }

    /// Runs all Wave 1A/1B deferred `Tx` reads (`multiPickReads`, `elementsReads`, `layoutReads`,
    /// `presentedReads`, `textOffsetReads`, `textLineReads`) alongside `pickReads`.
    internal func runSync2921TxReads(_ tx: inout Tx) {
        var guardIterations = 0
        while guardIterations < 32 && (
            !tx.pickReads.isEmpty
                || !tx.multiPickReads.isEmpty
                || !tx.elementsReads.isEmpty
                || !tx.layoutReads.isEmpty
                || !tx.presentedReads.isEmpty
                || !tx.textOffsetReads.isEmpty
                || !tx.textLineReads.isEmpty
        ) {
            guardIterations += 1
            if !tx.pickReads.isEmpty {
                let batch = tx.pickReads
                tx.pickReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let picked = elementsAtWithin(read.within, x: read.x, y: read.y, pick: read.pick).first
                    var stateBox: Any = state
                    if read.invoke(&stateBox, picked, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.multiPickReads.isEmpty {
                let batch = tx.multiPickReads
                tx.multiPickReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let picked = elementsAtWithin(read.within, x: read.x, y: read.y, pick: read.pick)
                    var stateBox: Any = state
                    if read.invoke(&stateBox, picked, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.elementsReads.isEmpty {
                let batch = tx.elementsReads
                tx.elementsReads.removeAll(keepingCapacity: true)
                let snap = elements()
                for read in batch {
                    var stateBox: Any = state
                    if read.invoke(&stateBox, snap, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.layoutReads.isEmpty {
                let batch = tx.layoutReads
                tx.layoutReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let rect = flatNodes.first(where: { selectsElementSelector(read.key, path: $0.path, key: $0.key) })
                        .map { [$0.targetRect.left, $0.targetRect.top, $0.targetRect.width, $0.targetRect.height] }
                    var stateBox: Any = state
                    if read.invoke(&stateBox, rect, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.presentedReads.isEmpty {
                let batch = tx.presentedReads
                tx.presentedReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let pres = presented(read.key)
                    var stateBox: Any = state
                    if read.invoke(&stateBox, pres, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.textOffsetReads.isEmpty {
                let batch = tx.textOffsetReads
                tx.textOffsetReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let off = textOffsetAt(read.key, x: read.x, y: read.y)
                    var stateBox: Any = state
                    if read.invoke(&stateBox, off, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
            if !tx.textLineReads.isEmpty {
                let batch = tx.textLineReads
                tx.textLineReads.removeAll(keepingCapacity: true)
                for read in batch {
                    let line = textLine(read.key, byteOffset: read.byteOffset)
                    var stateBox: Any = state
                    if read.invoke(&stateBox, line, &tx), let updated = stateBox as? State {
                        state = updated
                    }
                }
            }
        }
    }

    /// Populates Wave 1A/1B extended inspection fields on an `ElementInfo` produced by the
    /// native `renderFrame(at:)` path (matching the `frame(at:)` path in `Runtime.swift`).
    internal func completeWave1AElementInfo(_ info: inout ElementInfo) {
        guard let idx = nodeByPath[info.path], flatNodes.indices.contains(idx) else { return }
        let snap = flatNodes[idx]
        let el = snap.el
        info.testId = el.a11yTestId

        // Effective layerOpacity (product down the ancestor chain).
        var effLayerOpacity = el.elLayerOpacity
        var cur = snap.parentIndex
        while let pi = cur, flatNodes.indices.contains(pi) {
            effLayerOpacity *= flatNodes[pi].el.elLayerOpacity
            cur = flatNodes[pi].parentIndex
        }
        info.layerOpacity = effLayerOpacity.clamped(to: 0...1)
        info.backdropBlur = el.backdropBlur

        let c = el.corners
        if c.maxMagnitude > 0 {
            info.cornerRadii = [c.topLeft, c.topRight, c.bottomRight, c.bottomLeft]
        } else if info.radius > 0 {
            info.cornerRadii = [info.radius, info.radius, info.radius, info.radius]
        }

        let pad = el.layout.padding
        let bw = el.borderWidth
        info.borderColor = bw > 0 ? el.borderColor : nil
        info.inset = [pad.left + bw, pad.top + bw, pad.right + bw, pad.bottom + bw]
        info.wrap = el.textStyle.wrap != .noWrap
        info.truncate = el.textStyle.wrap == .ellipsis || el.textStyle.maxLines > 0 || el.isTruncateFadeEnabled
        info.clips = el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil
        info.scrollAxes = [el.layout.scrollAxes.contains(.horizontal), el.layout.scrollAxes.contains(.vertical)]
        info.raised = el.isRaised

        let hasTextPayload = el.handlers.editLens != nil
            || el.plainText != nil
            || el.liveText != nil
            || el.richSpans != nil
            || info.text != nil
        if hasTextPayload {
            let st = el.textStyle
            let familyName: String? = {
                switch st.family {
                case .systemUI: return nil
                case .monospace: return "monospace"
                case .systemMono: return "ui-monospace"
                case .custom(let s): return s
                }
            }()
            info.textStyle = ResolvedTextStyle(
                family: familyName,
                size: st.size,
                weight: st.weight,
                lineHeight: st.lineHeight ?? (st.size * 1.25),
                tracking: st.letterSpacing,
                italic: st.italic
            )
            if !info.secure && info.textSize == nil {
                let sampleText: String? = {
                    if let editLens = el.handlers.editLens {
                        let edit = editLens.get(state)
                        return edit.isSecure ? nil : edit.text
                    }
                    if let p = el.plainText { return p }
                    if let spans = el.richSpans { return spans.map(\.text).joined() }
                    if let lt = el.liveText { return lt.get() }
                    return info.text
                }()
                if let sampleText {
                    let maxW = max(0, info.rect[2] - (pad.left + pad.right + 2 * bw))
                    let shaped = textSystem.shape(
                        text: sampleText,
                        style: st,
                        maxWidth: st.wrap == .noWrap ? nil : maxW,
                        pixelScale: pixelScale,
                        emitGlyphs: false
                    )
                    info.textSize = [shaped.size.x, shaped.size.y]
                    info.textCut = info.elision != nil || (info.truncate && shaped.size.x > maxW + 0.5)
                }
            }
        }
    }

    /// Out-of-line helper called from `Runtime.buildRefScene` so Wave 1A/1B `ElementInfo` fields
    /// do not enlarge `emitNodeEnter`'s debug stack frame.
    @inline(never)
    internal func applyWave1AInfoOnEmit(
        _ info: inout ElementInfo,
        snap: FlatNode,
        corners: Corners,
        borderColor: Color,
        editValue: TextEdit?,
        hasTextValue: Bool,
        nodeIsSecure: Bool,
        elementTextSize: [Float]?,
        elementTextCut: Bool,
        modalMember: Bool?
    ) {
        let el = snap.el
        info.a11yInput = ElementA11yInput(el, edit: editValue, modalMember: modalMember)
        if el.isModal, hasScopedModalLayers { applyScopedModalA11yState(&info.a11yInput!, path: snap.path) }
        info.testId = el.a11yTestId
        var effLayerOpacity = el.elLayerOpacity
        var cur = snap.parentIndex
        while let pi = cur, flatNodes.indices.contains(pi) {
            effLayerOpacity *= flatNodes[pi].el.elLayerOpacity
            cur = flatNodes[pi].parentIndex
        }
        let pad = el.layout.padding
        let bw = el.borderWidth
        info.layerOpacity = effLayerOpacity.clamped(to: 0...1)
        info.backdropBlur = el.backdropBlur
        info.cornerRadii = [corners.topLeft, corners.topRight, corners.bottomRight, corners.bottomLeft]
        info.borderColor = bw > 0 ? borderColor : nil
        if editValue != nil || hasTextValue || el.richSpans != nil {
            let st = el.textStyle
            let familyName: String? = {
                switch st.family {
                case .systemUI: return nil
                case .monospace: return "monospace"
                case .systemMono: return "ui-monospace"
                case .custom(let s): return s
                }
            }()
            info.textStyle = ResolvedTextStyle(
                family: familyName,
                size: st.size,
                weight: st.weight,
                lineHeight: st.lineHeight ?? (st.size * 1.25),
                tracking: st.letterSpacing,
                italic: st.italic
            )
        }
        info.inset = [pad.left + bw, pad.top + bw, pad.right + bw, pad.bottom + bw]
        info.textSize = nodeIsSecure ? nil : elementTextSize
        info.wrap = el.textStyle.wrap != .noWrap
        info.truncate = el.textStyle.wrap == .ellipsis || el.textStyle.maxLines > 0 || el.isTruncateFadeEnabled
        info.textCut = elementTextCut
        info.clips = el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil
        info.scrollAxes = [el.layout.scrollAxes.contains(.horizontal), el.layout.scrollAxes.contains(.vertical)]
        info.raised = el.isRaised
    }
}
