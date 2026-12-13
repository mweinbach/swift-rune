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
            || h.onSecondaryClick != nil || h.systemContextMenu != nil || h.onMiddlePress != nil || h.onDrag != nil
            || h.dragOut != nil || h.onPointerDown != nil || h.onPointerUp != nil
            || h.onPointerMove != nil || h.onHover != nil || h.onHoverChange != nil
            || h.onWheel != nil || h.onMagnify != nil || h.onRotate != nil
            || h.onSmartMagnify != nil || h.onButton != nil || h.editLens != nil || h.onLink != nil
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
        return drop.onDropFiles != nil || drop.onDropText != nil || drop.onDropHover != nil || drop.onDropMove != nil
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
            if hasPaintOrder {
                candidates = paintCandidates(at: point)
            } else {
                candidates = pickCandidates.paths(at: point, viewport: viewport,
                                                  order: flatNodes.map(\.path), geometry: hitGeometryByPath)
            }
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
                if !filtering && !allowTransparent && hit.opacity <= 0.001 { continue }
                guard hit.contains(point) else { continue }
                if let idx = nodeByPath[path] {
                    if filtering {
                        guard acceptsPointer(idx, geometry: hit, at: point) else { continue }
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
        guard let fp = focusedPath, let idx = nodeByPath[fp], !subtreeExiting(idx),
              presentedRectByPath[fp] != nil else { return nil }
        let node = flatNodes[idx]
        if !node.el.textLinks.isEmpty {
            guard let link = focusedLinkIndex, node.el.textLinks.indices.contains(link),
                  firstLinkLineRect(atPath: fp, linkIndex: link) != nil else { return nil }
            return node.el.textLinks[link].id
        }
        return node.key
    }

    /// Returns the UTF-8 caret offset under a presented point. Uniform and
    /// non-uniform scaling, text alignment, rotation and scrolling all apply.
    public func textOffsetAt(_ key: String, x: Float, y: Float) -> Int? {
        textOffsetAt(key, x: x, y: y, prepareLayout: false)
    }

    private func textOffsetAt(_ key: String, x: Float, y: Float, prepareLayout: Bool) -> Int? {
        guard x.isFinite, y.isFinite, let idx = liveTextQueryRoot(key) else { return nil }
        // A selector can read a custom editor binding. Resolve it only once
        // for both targeted paragraph preparation and hit testing.
        if prepareLayout && !textRows.isEmpty { fillTextNearNode(idx) }
        syncRetainedHitsForInput()
        let node = flatNodes[idx]
        let point = Vec2(x, y)
        if let edit = node.el.handlers.activeEditLens(in: state)?.get(state) {
            return textCaretHit(node: node, windowPos: point, edit: edit).utf8Offset
        }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let inset = textInsets(node)
        let local: Vec2
        if let turn = hitGeometryByPath[node.path]?.turn {
            guard let unturned = turn.unturnPoint(point) else { return nil }
            local = unturned
        } else {
            local = point
        }
        if let positioned = node.el._cold?.positionedTextPayload {
            let transform = PositionedTransform.pageBox(positioned, inset: inset, rect: rect, scale: scale)
            guard let source = transform.toSource(local.x, local.y) else { return nil }
            return positioned.hit(x: source[0], y: source[1]).caretByte
        }
        guard let metrics = queryTextLayout(node, inset: inset), scale.x > 0, scale.y > 0 else { return nil }
        let shaped = metrics.shaped
        let inner = max(0, rect.width - (inset.left + inset.right) * scale.x)
        let leading = TextBoxGeometry.inlineOffset(
            align: metrics.style.align, wrap: metrics.style.wrap, shaped: shaped,
            innerWidth: inner, textScale: scale.x, pixelScale: pixelScale
        )
        let draw = textSystem.hitTestUTF8Offset(
            in: shaped, localX: (local.x - rect.x - leading) / scale.x - inset.left,
            localY: (local.y - rect.y) / scale.y - inset.top, pixelScale: pixelScale
        )
        let offset = shaped.elided?.contentOffset(forDrawn: draw) ?? draw
        return SelectionMath.floorCharBoundary(in: metrics.content, offset: offset)
    }

    private func queryTextLayout(
        _ node: FlatNode, inset: Sides
    ) -> (content: String, style: TextStyle, shaped: ShapedText)? {
        if let record = nodeTextLayouts[node.nodeId] {
            let box = record.box
            return (box.authText, box.style, box.shaped)
        }
        let el = node.el
        guard let raw = el.liveText?.get() ?? el.plainText ?? el.richSpans?.map(\.text).joined() else { return nil }
        let resolved = ElDisplayResolver.resolveText(el: el, rawText: raw, isSecure: false,
            innerHeight: max(0, node.localSize.y - inset.top - inset.bottom))
        let inner = max(0, node.localSize.x - inset.left - inset.right)
        let width = resolved.style.layoutWrapWidth(inner, scale: pixelScale)
        let shape = resolved.shape(
            using: textSystem, maxWidth: width, pixelScale: pixelScale, emitGlyphs: false, bypassCache: false
        )
        return (resolved.displayedText, resolved.style, shape)
    }

    /// The last laid-out line containing a model byte. A drawn replacement
    /// or composition may wrap, in which case its visual fragments form one
    /// model line and the adjacent line starts remain distinct.
    public func textLine(_ key: String, byteOffset: Int) -> TextLine? {
        guard let index = liveTextQueryRoot(key) else { return nil }
        syncRetainedHitsForInput()
        let node = flatNodes[index]
        let inset = textInsets(node)
        let edit = node.el.handlers.activeEditLens(in: state).map { node.el.withEditDisplayOverrides($0.get(state)) }
        let box = presentedRectByPath[node.path] ?? node.targetRect
        let scale = presentedScales[node.path] ?? Vec2(1, 1)
        let shaped: ShapedText
        let displayed: Int
        let map: DisplayMap?
        let shift: Float
        if let edit {
            let inner = max(0, node.localSize.x - inset.left - inset.right)
            if let record = nodeTextLayouts[node.nodeId], record.isInput, !node.el.hasLineWidgets {
                shaped = record.box.shaped
            } else {
                shaped = inputCaretLayout(node, edit: edit, innerWidth: inner).0
            }
            let mapping = edit.displayMap()
            map = mapping
            displayed = mapping.modelToDisplay(max(0, min(byteOffset, edit.text.utf8.count)))
            shift = edit.multiline ? 0 : (inputScroll[node.path] ?? 0)
        } else {
            // Swift Rune also exposes line geometry for non-editable labels.
            guard let text = queryTextLayout(node, inset: inset) else { return nil }
            shaped = text.shaped
            let offset = max(0, min(text.content.utf8.count, byteOffset))
            displayed = shaped.elided?.drawnOffset(forContent: offset, end: false) ?? offset
            shift = 0
            map = nil
        }
        let count = max(1, shaped.cursorLineCount)
        func byte(_ i: Int) -> Int { shaped.lineUTF8Range(at: i).lowerBound }
        func head(_ i: Int) -> Bool {
            guard i > 0, let map else { return true }
            let at = byte(i)
            return !map.spans.contains { span in
                span.display.lowerBound < at && (at < span.display.upperBound
                    || (span.model.isEmpty && at == span.display.upperBound))
            }
        }
        func model(_ i: Int) -> Int {
            let start = byte(i)
            if let map { return map.displayToModelStart(start) }
            return shaped.elided?.contentOffset(forDrawn: start) ?? start
        }
        var first = shaped.lineIndex(forUTF8Offset: displayed, affinity: .downstream)
        while first > 0 && !head(first) { first -= 1 }
        var last = first
        while last + 1 < count && !head(last + 1) { last += 1 }
        var previous = first - 1
        while previous > 0 && !head(previous) { previous -= 1 }
        let top = shaped.lineTopPt(first)
        let bottom = shaped.lineTopPt(last) + max(1, shaped.lineBoxHeightPt(last))
        let left = edit == nil ? shaped.lineOriginXPt(at: first) : 0
        let width = edit == nil ? shaped.lineInkAdvancePx(at: first, scale: pixelScale) / max(1e-4, pixelScale) : shaped.size.x
        return TextLine(
            rect: [box.x + (inset.left + left - shift) * scale.x, box.y + (inset.top + top) * scale.y,
                   max(0, width) * scale.x, max(0, bottom - top) * scale.y],
            start: model(first), prev: first > 0 ? model(previous) : nil,
            next: last + 1 < count ? model(last + 1) : nil
        )
    }

    /// Read callbacks share side effects with the requesting transaction, but each
    /// declares its own live-only status. A read must not cancel an outer animation.
    /// Returns false after a recovered failure to stop the current batch.
    private func runPickCallback<Value>(
        _ value: Value, tx: inout Tx, dirtied: inout Bool, invoke: (inout Any, Value, inout Tx) -> Bool
    ) -> Bool {
        enterWindowTurn()
        defer { leaveWindowTurn() }
        let outer = tx.takeChainFlags()
        let motion = (tx.commitKind, tx.askedMotion, tx.motionSource, tx.followEdgeRequested, tx.colorMotionSpring)
        defer {
            tx.liveOnlyRequested = outer.live
            tx.localOnlyRequested = outer.local && !outer.live
        }
        var stateBox: Any = state
        let clock = tx.clock
        guard let ran = runGuardedHandler(&tx, at: clock, { txn in
            invoke(&stateBox, value, &txn)
        }) else { return false }
        guard ran, let updated = stateBox as? State else { return true }
        state = updated
        if sharedStateLink != nil, !tx.staysLocal { sharedMutation(tx)?.sharedRead = true }
        if tx.liveOnlyRequested {
            (tx.commitKind, tx.askedMotion, tx.motionSource, tx.followEdgeRequested, tx.colorMotionSpring) = motion
            if !liveSubscriptions.isEmpty { liveLane.set() }
            if tx.requestedFocusKey != nil { dirtyCommit(at: tx.clock) }
        } else {
            dirtied = true
            dirtyCommit(at: tx.clock)
        }
        return true
    }

    /// Run the reads in request order before committing any replacement view.
    /// A read registered inside a callback belongs to the next frame.
    /// Report callback invalidation independently of any pre-existing dirty commit.
    @discardableResult
    internal func runOrderedReads(_ tx: inout Tx) -> Bool {
        var dirtied = false
        let batch = tx.queuedReads
        tx.queuedReads = []
        var snapshot: [ElementInfo]?
        var damage: FrameDamageInfo?
        for item in batch {
            guard let request = item.take() else { continue }
            let completed: Bool
            switch request {
            case .element(let read):
                let hit = elementsAtWithin(read.within, x: read.x, y: read.y, pick: read.pick).first
                completed = runPickCallback(hit, tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .stack(let read):
                let hits = elementsAtWithin(read.within, x: read.x, y: read.y, pick: read.pick)
                completed = runPickCallback(hits, tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .elements(.elements(let callback)):
                if snapshot == nil { snapshot = elements() }
                completed = runPickCallback(snapshot!, tx: &tx, dirtied: &dirtied, invoke: callback)
            case .elements(.damage(let callback)):
                if damage == nil { damage = frameDamage() }
                completed = runPickCallback(damage!, tx: &tx, dirtied: &dirtied, invoke: callback)
            case .layout(let read):
                completed = runPickCallback(windowLayoutNow(read.key), tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .presented(let read):
                completed = runPickCallback(presented(read.key), tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .textOffset(let read):
                let offset = textOffsetAt(read.key, x: read.x, y: read.y, prepareLayout: true)
                completed = runPickCallback(offset, tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .textLine(let read):
                completed = runPickCallback(textLine(read.key, byteOffset: read.byteOffset), tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            case .anchor(let key, let callback):
                completed = runPickCallback(virtualAnchorWide(key), tx: &tx, dirtied: &dirtied, invoke: callback)
            case .staticHTML(let options, let callback):
                let result: Result<StaticHTMLSnapshot, StaticHTMLError>
                do { result = .success(try snapshotStaticHTML(options)) }
                catch { result = .failure(error) }
                completed = runPickCallback(result, tx: &tx, dirtied: &dirtied, invoke: callback)
            case .revealCaret(let read):
                completed = runPickCallback(revealCaret(read.key), tx: &tx, dirtied: &dirtied, invoke: read.invoke)
            }
            if !completed { dirtied = true; break }
            if tx.carriesPanicSignal { return true }
        }

        if !companions.gpu.hosted, !companions.gpu.delivering,
           let reads = tx.runtimeActions.removeValue(forKey: Tx.gpuReadsKey) as? [GpuResourcesRead] {
            // Non-hosted reads are synchronous. Even a captured sample can
            // have changed since the last poll, including an absent sample.
            if !reads.isEmpty { dirtied = true }
            let usage = gpuResourceUsage
            for read in reads {
                guard let callback = read.take() else { continue }
                guard runPickCallback(usage, tx: &tx, dirtied: &dirtied, invoke: callback) else { break }
                if tx.carriesPanicSignal { return true }
            }
        }
        if !tx.queuedReads.isEmpty {
            pendingPickReads.append(contentsOf: tx.queuedReads)
            tx.queuedReads = []
            waker.wake()
        }
        return dirtied
    }

    // Reference paint preserves its own presented colors, corner radii,
    // text metrics and clipping. Only immutable view metadata is missing
    // from a deferred record. Synthetic links and exiting nodes already
    // contain their final data and have no corresponding mounted element.
    internal func completeInspectionDetails(_ info: inout ElementInfo,
                                            pending: NativeFrameInspection.PendingDetails) {
        switch pending {
        case .none: return
        case .native:
            completeNativeAccessibilityRecord(&info)
            completeWave1AElementInfo(&info)
        case .reference:
            guard info.a11yInput == nil, !info.exiting, let index = nodeByPath[info.path],
                  flatNodes.indices.contains(index) else { return }
            let snap = flatNodes[index]
            info.a11yInput = ElementA11yInput(snap.el, modalMember: a11yModalMember(info.path))
            info.testId = snap.el.a11yTestId
            applyInspectionDetails(&info, snap: snap, native: false)
        }
    }

    /// Populates Wave 1A/1B extended inspection fields on an `ElementInfo` produced by the
    /// native `renderFrame(at:)` path (matching the `frame(at:)` path in `Runtime.swift`).
    internal func completeWave1AElementInfo(_ info: inout ElementInfo) {
        guard let idx = nodeByPath[info.path], flatNodes.indices.contains(idx) else { return }
        let snap = flatNodes[idx]
        let el = snap.el
        info.testId = el.a11yTestId
        applyInspectionDetails(&info, snap: snap, native: true)

        // Effective layerOpacity (product down the ancestor chain).
        var effLayerOpacity = el.elLayerOpacity
        var cur = snap.parentIndex
        while let pi = cur, flatNodes.indices.contains(pi) {
            effLayerOpacity *= flatNodes[pi].el.elLayerOpacity
            cur = flatNodes[pi].parentIndex
        }
        info.layerOpacity = effLayerOpacity.clamped(to: 0...1)
        info.backdropBlur = cxSettings.systemReducedTransparency ? 0 : el.backdropBlur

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
        info.wrap = el.wraps()
        info.truncate = el.textStyle.wrap == .ellipsis || el.textStyle.maxLines > 0 || el.isTruncateFadeEnabled
        info.clips = el.layout.clipOverflow || !el.layout.scrollAxes.isEmpty || el.clipRadius != nil
            || el.clipCorners != nil || el.clipFade != nil || el.mask != nil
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
            if !info.secure, !el.hasEditLens, el.liveText != nil || info.truncate {
                // Use the width that chose the cut. The presentation rectangle
                // may still be crossing the old width during a resize.
                let inset = el.textContentInsets(scale: pixelScale)
                let innerWidth = max(0, snap.targetRect.width - inset.left - inset.right)
                let shaped: ShapedText
                if let label = nodeTextLayouts[snap.nodeId], !label.isInput {
                    // Reuse the displayed layout so inspecting a ticker does
                    // not cache a fresh copy of every intermediate value.
                    shaped = label.box.shaped
                } else {
                    let label = ElDisplayResolver.resolveText(
                        el: el, rawText: el.liveText?.get() ?? el.plainText, isSecure: false,
                        innerHeight: max(0, snap.targetRect.height - inset.top - inset.bottom)
                    )
                    shaped = label.shape(
                        using: textSystem, maxWidth: label.style.layoutWrapWidth(innerWidth, scale: pixelScale),
                        pixelScale: pixelScale, emitGlyphs: false, bypassCache: el.liveText != nil
                    )
                }
                info.textSize = [shaped.size.x, shaped.size.y]
                info.drawnText = shaped.drawnText
                info.elision = shaped.elided
                info.textCut = shaped.wasTruncated || shaped.elided != nil
                    || (el.isTruncateFadeEnabled && el.advanceInRun == nil
                        && shaped.size.x * pixelScale > innerWidth * pixelScale + 0.5)
            } else if !info.secure, info.textSize == nil, !info.exiting,
                      let layout = nodeTextLayouts[snap.nodeId], layout.isInput == el.hasEditLens {
                // The plain string cannot recover attributed runs, pill icon
                // widths, inline padding, or the width that chose a wrap.
                let shaped = layout.box.shaped
                info.textSize = [shaped.size.x, shaped.size.y]
                info.textCut = info.elision != nil || shaped.elided != nil || shaped.wasTruncated
            } else if !info.secure && info.textSize == nil {
                let sampleText: String? = {
                    if let editLens = el.handlers.activeEditLens(in: state) {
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
                        emitGlyphs: false, bypassCache: el.liveText != nil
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
        el: borrowing El<State>,
        hasLayerOpacity: Bool,
        snap: FlatNode,
        corners: Corners,
        borderColor: Color,
        editValue: TextEdit?,
        hasTextValue: Bool,
        nodeIsSecure: Bool,
        elementTextSize: [Float]?,
        elementTextCut: Bool,
        modalMember: Bool?,
        deferVirtualDetails: Bool
    ) {
        if !deferVirtualDetails || editValue != nil || nodeIsSecure || info.exiting || info.focused ||
            el.hasEditLens || el.isModal || el.textHighlights != nil || !el.liveBindings.isEmpty ||
            el.attachedSystemMaterial != nil || el.focusWithinFlat || el.focusHighlightColor != nil ||
            el.flightId != nil {
            info.a11yInput = ElementA11yInput(copy el, edit: editValue, modalMember: modalMember)
            if el.isModal, hasScopedModalLayers { applyScopedModalA11yState(&info.a11yInput!, path: snap.path) }
            info.testId = el.a11yTestId
            applyInspectionDetails(&info, snap: snap, native: false)
        }
        // Most frames have no static layer opacity. Avoid walking the full
        // ancestry of every virtual cell when there is nothing to multiply.
        if hasLayerOpacity || info.exiting {
            var effLayerOpacity = el.elLayerOpacity
            var cur = snap.parentIndex
            while let pi = cur, flatNodes.indices.contains(pi) {
                effLayerOpacity *= flatNodes[pi].el.elLayerOpacity
                cur = flatNodes[pi].parentIndex
            }
            info.layerOpacity = effLayerOpacity.clamped(to: 0...1)
        }
        let pad = el.layout.padding
        let bw = el.borderWidth
        info.backdropBlur = cxSettings.systemReducedTransparency ? 0 : el.backdropBlur
        if corners != .zeroValue { info.cornerRadii = corners.array }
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
        if bw != 0 || pad.left != 0 || pad.top != 0 || pad.right != 0 || pad.bottom != 0 {
            info.inset = [pad.left + bw, pad.top + bw, pad.right + bw, pad.bottom + bw]
        }
        info.textSize = nodeIsSecure ? nil : elementTextSize
        info.wrap = el.wraps()
        info.truncate = el.textStyle.wrap == .ellipsis || el.textStyle.maxLines > 0 || el.isTruncateFadeEnabled
        info.textCut = elementTextCut
        // An entering label can be fully transparent at the first paint.
        // Measurement already resolved fallback faces, spans and the final
        // wrap width. Report that layout even when no glyphs were submitted.
        if info.textSize == nil, hasTextValue || editValue != nil, !nodeIsSecure, !info.exiting,
           el.liveText == nil, let layout = nodeTextLayouts[snap.nodeId],
           layout.isInput == (editValue != nil) {
            let shaped = layout.box.shaped
            info.textSize = [shaped.size.x, shaped.size.y]
            info.textCut = elementTextCut || shaped.wasTruncated || shaped.elided != nil
        }
        info.clips = el.layout.clipOverflow || !el.layout.scrollAxes.isEmpty || el.clipRadius != nil
            || el.clipCorners != nil || el.clipFade != nil || el.mask != nil
        if !el.layout.scrollAxes.isEmpty {
            info.scrollAxes = [el.layout.scrollAxes.contains(.horizontal), el.layout.scrollAxes.contains(.vertical)]
        }
        info.raised = el.isRaised
    }
}
