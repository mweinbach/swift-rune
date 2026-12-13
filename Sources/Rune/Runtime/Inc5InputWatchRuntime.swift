import Foundation
import RuneMotion

private let runeHoverProp = Prop<Float>.custom(0x484F, .opacity, name: "hover")
private let runePressProp = Prop<Float>.custom(0x5052, .opacity, name: "press")

private let hoverTrackPrefix = NodeId.hash("hover:")
private let pressTrackPrefix = NodeId.hash("press:")

/// Hash the same decimal suffix as string interpolation without allocating a string per sample.
private func interactionTrackID(prefix: NodeId, owner: NodeId) -> NodeId {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 20) { digits in
        var start = digits.count
        var remaining = owner.rawValue
        repeat {
            let (quotient, digit) = remaining.quotientAndRemainder(dividingBy: 10)
            start -= 1
            digits[start] = 48 + UInt8(digit)
            remaining = quotient
        } while remaining != 0
        var hash = prefix.rawValue
        for index in start..<digits.count {
            hash = (hash ^ UInt64(digits[index])) &* 0x100000001b3
        }
        return NodeId(hash)
    }
}

extension Runtime {
    // MARK: - Clipboard & Paste Delivery (`Runtime::use_clipboard`, `Tx::request_paste`, `El::on_paste`)

    /// Attaches an explicit `Clipboard` (typically `Clipboard(kind: .memory)` for tests) to this runtime.
    /// Subsequent paste requests use this board unless the host overrides routing again.
    public func useClipboard(_ clipboard: Clipboard) {
        clipboardRouting.hostAnswersPastes = false
        boundClipboard = clipboard
    }

    internal func writeCopyToBoundClipboard(text: String?, rich: RichClipboardPayload?) {
        guard let boundClipboard else { return }
        if let rich {
            boundClipboard.writeRich(rich)
        } else if let text {
            boundClipboard.writeText(text)
        }
    }

    // MARK: - Key Release & Step Controls (`El::on_key_up`, `El::on_step`, `El::on_step_limit`)

    /// Dispatches logical key release to press-time/current focused element + ancestors,
    /// or deepest-first within the active scope when unfocused/at-rest (`Runtime::route_key_up`).
    @discardableResult
    public func keyUp(_ ev: KeyEvent, at now: Double = 0) -> Bool {
        keyUp(ev, fromPhysicalRelease: false, at: now)
    }

    @discardableResult
    internal func keyUp(_ ev: KeyEvent, fromPhysicalRelease: Bool, at now: Double = 0, why: UInt16 = CommitWhy.input) -> Bool {
        if case .media = ev.key, !mediaKeysEnabled { return false }
        if !fromPhysicalRelease, checksPasteOrdering, deferForPaste(.release, at: now, { rt, time in
            _ = rt.keyUp(ev, fromPhysicalRelease: false, at: time, why: why)
        }) { return true }
        let inputMark = beginInputDispatch(at: now, routed: true)
        defer { endInputDispatch(inputMark, queuedAction: true) }
        let physKey = fromPhysicalRelease ? inputMachines.activePhysicalKey : nil
        let composing = isAnyImeComposing
        if inputMachines.keyReleases.eat(composing: composing, physical: physKey, logical: ev.key) {
            return false
        }
        let origin = inputMachines.keyReleases.routeOrigin(physical: physKey, logical: ev.key)
        let pressedIdx = keyReleaseOriginIndex(origin?.focus, press: origin?.modals)
        let focusedIdx = focusedPath.flatMap(currentNodeIndex)
        let secure = hasSecureFocus || [pressedIdx, focusedIdx].compactMap { $0 }.contains { i in
            flatNodes[i].el.isSecure || flatNodes[i].el.handlers.activeEditLens(in: state)?.get(state).isSecure == true
        }
        if let capture = onKeyUpCapture, !playgroundIsTyping() {
            var tx = makeKeyTx(at: now, physicalKey: physKey)
            tx.mods = ev.mods
            let taken = withAppKeyState { capture(&$0, ev, &tx) }
            let consumed = Tx.took(taken, &tx)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: consumed && !tx.liveOnlyRequested,
                    liveOnlyLabel: "onKeyUpCapture", why: why)
            if consumed {
                recordEvent(secure ? "key-up [redacted]" : "key-up \(ev.key)")
                return true
            }
        }
        let activeModalIdx = activeModalPath.flatMap { nodeByPath[$0] }
        let allowedNode: (Int) -> Bool = { self.keyReleaseAllowed($0) }
        // `El.keyLayerUp` (`1e4bd1e79`): heard first with focus outside the active layer; at the
        // layer boundary, after handlers inside it, with focus inside.
        let activeLayer = activeKeyLayer()
        let layerScope = activeLayer.flatMap { focusInsideLayer($0) ? $0 : nil }
        if let l = activeLayer, layerScope == nil, takeKeyLayerUp(l, ev, secure: secure, at: now, why: why) { return true }
        let inLayer: (Int) -> Bool = { i in layerScope.map { self.nodeInsideLayer(i, $0) } ?? true }

        var chain: [Int] = []
        for (start, press) in [(pressedIdx, origin?.modals), (focusedIdx, nil)] {
            var walkIdx: Int? = start
            while let cur = walkIdx, cur < flatNodes.count {
                let allowed = press.map { keyReleaseAllowedAtPress(cur, $0) } ?? allowedNode(cur)
                if !allowed || !inLayer(cur) { break }
                if !chain.contains(cur) { chain.append(cur) }
                if flatNodes[cur].el.isModal { break }
                walkIdx = flatNodes[cur].parentIndex
            }
        }
        let atRest = chain.isEmpty || (activeModalIdx != nil && focusedIdx == activeModalIdx && (pressedIdx == nil || pressedIdx == focusedIdx))
        if atRest {
            for i in inputCandidates(\.keyUps).reversed() where !chain.contains(i) && allowedNode(i) && inLayer(i) && flatNodes[i].el.handlers.onKeyUp != nil {
                chain.append(i)
            }
        } else if let pIdx = pressedIdx, let fIdx = focusedIdx, pIdx != fIdx {
            var sharedRank: [Int: Int] = [:]
            var walkIdx: Int? = fIdx
            var rank = 1
            while let cur = walkIdx, cur < flatNodes.count {
                sharedRank[cur] = rank
                rank += 1
                if flatNodes[cur].el.isModal { break }
                walkIdx = flatNodes[cur].parentIndex
            }
            chain.sort { (sharedRank[$0] ?? 0) < (sharedRank[$1] ?? 0) }
        }

        if let origin, origin.focus == nil && hasReleaseModal {
            // A key pressed while unfocused may have opened a modal. Preserve release
            // delivery to the formerly reachable controls behind that new layer.
            for i in inputCandidates(\.keyUps).reversed() where !chain.contains(i) && !allowedNode(i)
                && keyReleaseAllowedAtPress(i, origin.modals) && inLayer(i) && flatNodes[i].el.handlers.onKeyUp != nil {
                chain.append(i)
            }
        }
        for idx in chain {
            guard idx < flatNodes.count, let onUp = flatNodes[idx].el.handlers.onKeyUp else { continue }
            var tx = makeKeyTx(at: now, physicalKey: physKey, source: idx)
            let taken = Tx.took(invokeInputHandler(&tx, onFailure: true) { state, tx in onUp(&state, ev, &tx) }, &tx)
            applyTx(tx, at: now, markDirtyIfNotLiveOnly: taken && !tx.liveOnlyRequested, why: why)
            if taken {
                let sec = secure || chain.contains(where: {
                    flatNodes[$0].el.isSecure || (flatNodes[$0].el.handlers.activeEditLens(in: state)?.get(state).isSecure == true)
                })
                recordEvent(sec ? "key-up [redacted]" : "key-up \(ev.key)")
                return true
            }
        }
        let sec = secure || chain.contains(where: {
            flatNodes[$0].el.isSecure || (flatNodes[$0].el.handlers.activeEditLens(in: state)?.get(state).isSecure == true)
        })
        if let l = layerScope, takeKeyLayerUp(l, ev, secure: sec, at: now, why: why) { return true }
        recordEvent(sec ? "key-up [redacted]" : "key-up \(ev.key)")
        return false
    }

    internal func handleFocusedStepKey(_ ev: KeyEvent, node: FlatNode, at now: Double) -> Bool {
        guard ev.mods == .none else { return false }
        if let onStep = node.el.handlers.onStep {
            let delta: Int?
            switch ev.key {
            case .arrowLeft, .arrowDown: delta = -1
            case .arrowRight, .arrowUp: delta = 1
            case .pageDown: delta = -10
            case .pageUp: delta = 10
            default: delta = nil
            }
            if let delta {
                focusVisible = true
                var tx = makeTx(at: now, source: node.index)
                invokeInputHandler(&tx) { state, tx in onStep(&state, delta, &tx) }
                applyTx(tx, at: now)
                return true
            }
        }
        if let onLimit = node.el.handlers.onStepLimit {
            switch ev.key {
            case .home:
                focusVisible = true
                var tx = makeTx(at: now, source: node.index)
                invokeInputHandler(&tx) { state, tx in onLimit(&state, false, &tx) }
                applyTx(tx, at: now)
                return true
            case .end:
                focusVisible = true
                var tx = makeTx(at: now, source: node.index)
                invokeInputHandler(&tx) { state, tx in onLimit(&state, true, &tx) }
                applyTx(tx, at: now)
                return true
            default:
                break
            }
        }
        return false
    }

    // MARK: - Trackpad Gestures (`El::on_magnify`, `El::on_rotate`, `El::on_smart_magnify`)

    private func dispatchGestureChain(at windowPos: Vec2, raw: Bool = false, body: (FlatNode, Vec2) -> (handled: Bool, tx: Tx)?) -> Bool {
        pointerPosition = windowPos
        guard let startIdx = raw ? rawGestureStartIndex(at: windowPos) : gestureStartIndex(at: windowPos) else { return false }
        var walkIdx: Int? = startIdx
        while let cur = walkIdx, cur < flatNodes.count {
            let node = flatNodes[cur]
            if !hoverAllowed(cur) || subtreeExiting(cur) { break }
            let local: Vec2
            if let geom = hitGeometryByPath[node.path], let lp = geom.unturnedLocalPoint(for: windowPos) {
                let scale = max(1e-4, node.inheritedScale)
                local = Vec2((lp.x - geom.rect.x) / scale, (lp.y - geom.rect.y) / scale)
            } else {
                let rect = presentedRectByPath[node.path] ?? node.targetRect
                let scale = max(1e-4, node.inheritedScale)
                local = Vec2((windowPos.x - rect.x) / scale, (windowPos.y - rect.y) / scale)
            }
            if let result = body(node, local) {
                var tx = result.tx
                let taken = Tx.took(result.handled, &tx)
                applyTx(tx, at: tx.clock, markDirtyIfNotLiveOnly: taken)
                if taken { return true }
            }
            if node.el.isModal { break }
            walkIdx = node.parentIndex
        }
        return false
    }

    /// Routes a pinch magnification gesture at `windowPos` from innermost element outward (`Runtime::magnify_event`).
    @discardableResult
    public func magnify(_ ev: MagnifyEvent, at windowPos: Vec2, now: Double = 0) -> Bool {
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark) }
        pointerPosition = windowPos
        return deliverMagnify(ev, point: windowPos, hit: windowPos, now: now)
    }

    /// Routes a two-finger rotation gesture at `windowPos` from innermost element outward (`Runtime::rotate_event`).
    @discardableResult
    public func rotate(_ ev: RotateEvent, at windowPos: Vec2, now: Double = 0) -> Bool {
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark) }
        pointerPosition = windowPos
        return deliverRotate(ev, point: windowPos, hit: windowPos, now: now)
    }

    /// Routes a smart-magnify tap at `windowPos` from innermost element outward (`Runtime::smart_magnify`).
    @discardableResult
    public func smartMagnify(at windowPos: Vec2, now: Double = 0) -> Bool {
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark) }
        return dispatchGestureChain(at: windowPos) { node, local in
            guard let handler = node.el.handlers.onSmartMagnify else { return nil }
            var tx = makeTx(at: now, source: node.index)
            let traceTiming = beginInteraction("gesture", 2, node.path)
            defer { endInteraction(traceTiming) }
            let handled = invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in handler(&state, local.x, local.y, &tx) }
            return (handled, tx)
        }
    }

    internal static func fittedPixelsGeometry(
        box: SIMD4<Float>,
        uv: SIMD4<Float>,
        imageWidth: Float,
        imageHeight: Float,
        fit: SurfaceFit?,
        place: SurfacePlace = .centered,
        pixelScale: Float = 1.0,
        snapWeight: Float = 1.0,
        exactSize: SIMD2<Float>? = nil
    ) -> (rect: SIMD4<Float>, uv: SIMD4<Float>) {
        // Box and image size are already expressed in physical pixels.
        _ = pixelScale
        guard let width = UInt32(exactly: imageWidth), let height = UInt32(exactly: imageHeight) else {
            return (box, uv)
        }
        let result = ImagePlacement.fitInExact(
            fit, place: place, rect: box, exactSize: exactSize ?? SIMD2(box.z, box.w),
            size: (width, height), snapWeight: snapWeight
        )
        return (result.rect, ImagePlacement.map(result.uvWindow, into: uv))
    }

    // MARK: - Hover Curves Inheritance & Live Hover Tracks (`El::hover_motion`, `El::hover_motion_within`)

    internal static var hoverProp: Prop<Float> { runeHoverProp }

    internal static func hoverTrackId(_ nid: NodeId) -> NodeId {
        interactionTrackID(prefix: hoverTrackPrefix, owner: nid)
    }

    internal static var pressProp: Prop<Float> { runePressProp }

    internal static func pressTrackId(_ nid: NodeId) -> NodeId {
        interactionTrackID(prefix: pressTrackPrefix, owner: nid)
    }

    internal func applyPressTint(_ node: FlatNode, pressed: Bool, at now: Double, cut: Bool) {
        let nid = node.nodeId
        let trackId = Self.pressTrackId(nid)
        let target: Float = pressed ? 1.0 : 0.0
        if target != 0.0 {
            hoverHold.trackActive(nid)
        }
        lastPressTargetById[nid] = target
        // `ready_from_rest(P_PRESS, 0.0, pressed)`.
        if !liveStore.has(trackId, Self.pressProp) {
            if target == 0.0 { return }
            liveStore.snap(trackId, Self.pressProp, to: 0.0)
        }
        // Retargeting to the target it has is a no-op in the store; skip touching the track.
        guard liveStore.target(trackId, Self.pressProp) != target else { return }
        if cut {
            liveStore.snap(trackId, Self.pressProp, to: target)
        } else if let pm = node.el._cold?.pressMotionAnims {
            liveStore.set(trackId, Self.pressProp, to: target, anim: pressed ? pm.down : pm.up, at: now)
        } else {
            let spring = pressed ? MotionTokens.INSTANT : MotionTokens.SNAPPY
            liveStore.set(trackId, Self.pressProp, to: target, anim: Anim<Float>(curve: .spring(spring)), at: now)
        }
    }

    /// Retargets every press track (the press half of `hover.rs::update_interaction`): a node
    /// that tracks press (`Visual::tracks_press`: a press fill or a press color) goes to 1 while
    /// its element holds a press with the pointer inside (or a middle/secondary button's tint
    /// over it) and is allowed (not inert, not behind a modal), else to 0. The track is readied
    /// from rest (`paint/tracks.rs::ready_from_rest`), goes down on `INSTANT` and comes back up
    /// on `SNAPPY`; a cut lands it. Under Reduce Motion the store fades this opacity track on
    /// `REDUCED_FADE` instead of springing it (upstream `store.rs::animate_raw`).
    internal func syncPressColorTracks(at now: Double, cut: Bool) {
        for i in layoutObservers.pressColors {
            let node = flatNodes[i]
            let pressed = isNodePressedVisually(path: node.path, effectiveInert: node.effectiveInert)
            applyPressTint(node, pressed: pressed, at: now, cut: cut)
        }
        for nid in Array(lastPressTargetById.keys) where nodeIndexById[nid] == nil && exitingSnapshots[nid] == nil {
            liveStore.remove(Self.pressTrackId(nid), Self.pressProp)
            lastPressTargetById.removeValue(forKey: nid)
        }
    }

    internal func makeGroupHoverPredicate(
        presentedRectById: [NodeId: MotionRect] = [:]
    ) -> GroupHoverContext {
        // A freshly mounted group has no sampled track yet. During a hold,
        // use the retained hover path and keyboard focus only. A raw hit here
        // would light the replacement row for a frame before its first sample.
        let held = hoverHold.held && !buttonHoldsPointer()
        let ptrPos = isTouchInput || held ? Vec2(-10000, -10000) : pointerPosition
        let topmostPtrPath: String? = (ptrPos.x > -9000 && ptrPos.y > -9000 && !hitGeometryByPath.isEmpty)
            ? topHoverHit(at: ptrPos)?.node.path
            : nil
        var alonePath: String? = nil
        var sharedHoverKeys: Set<String> = []
        let capture = hoverCapturedPath
        let anchor = hoverSelectionAnchor(captured: capture)
        for i in layoutObservers.hoverGroups {
            let node = flatNodes[i]
            if node.effectiveInert { continue }
            let inside = GroupHoverContext.isPtrInside(
                node,
                ptrPos: ptrPos,
                topmostPtrPath: topmostPtrPath,
                hitGeometryByPath: hitGeometryByPath,
                presentedRectByPath: presentedRectByPath,
                presentedRectById: presentedRectById
            )
            if node.el.isHoverAlone && inside {
                if alonePath == nil || node.path.count > alonePath!.count {
                    alonePath = node.path
                }
            }
            if let k = node.el.hoverGroupShare {
                let focusIn = node.el._cold?.hoverGroupPointer != true && focusVisible && (focusedPath == node.path || (focusedPath?.hasPrefix(node.path + "/") ?? false))
                let pointer = inside && captureAllowsSharedMember(node, key: k, captured: capture, selectionAnchor: anchor)
                let keyboard = focusIn && (capture.map { Self.hoverHolds(outer: node.path, inner: $0) } ?? true)
                if pointer || keyboard { sharedHoverKeys.insert(k) }
            }
        }
        return GroupHoverContext(
            ptrPos: ptrPos,
            hoveredPath: hoveredPath,
            focusVisible: focusVisible,
            focusedPath: focusedPath,
            topmostPtrPath: topmostPtrPath,
            alonePath: alonePath,
            sharedHoverKeys: sharedHoverKeys,
            hitGeometryByPath: hitGeometryByPath,
            presentedRectByPath: presentedRectByPath,
            presentedRectById: presentedRectById
        )
    }

    internal func publishHoverOrder() {
        guard !hoverOrderMatchesPaint else { return }
        func capture(into ids: inout [NodeId]) {
            ids.removeAll(keepingCapacity: true)
            ids.reserveCapacity(flatNodes.count)
            // Read each ID in place. Mapping a key path copies the generic FlatNode.
            flatNodes.withUnsafeBufferPointer { nodes in
                for i in nodes.indices { ids.append(nodes[i].nodeId) }
            }
        }
        capture(into: &builtHoverIds)
        hoverOrderMatchesPaint = true
    }

    internal func rebuildHoverCurves(for nodes: [FlatNode]) {
        inheritedHoverCurvesByPath.removeAll(keepingCapacity: true)
        anchorHoverWithinByKey.removeAll(keepingCapacity: true)
        hoverCurvesById.removeAll(keepingCapacity: true)
        guard layoutObservers.hasHoverCurves else { return }

        var byKey: [String: Int] = [:]
        for (i, n) in nodes.enumerated() {
            if let k = n.key, byKey[k] == nil { byKey[k] = i }
        }
        var resolvedWithin = [(enter: Anim<Float>, exit: Anim<Float>)?](repeating: nil, count: nodes.count)
        var state = [UInt8](repeating: 0, count: nodes.count) // 0=unvisited, 1=visiting, 2=done

        func within(at idx: Int) -> (enter: Anim<Float>, exit: Anim<Float>)? {
            if state[idx] == 2 { return resolvedWithin[idx] }
            if state[idx] == 1 { return nil }
            state[idx] = 1
            let n = nodes[idx]
            var eff = n.el.hoverWithinSpec
            if eff == nil, let anchor = n.el.anchor, let anchorIdx = byKey[anchor.key] {
                eff = within(at: anchorIdx)
            }
            // A valid anchor without a motion curve still falls back to
            // the visual parent, just like a missing anchor.
            if eff == nil, let pIdx = n.parentIndex, nodes.indices.contains(pIdx) {
                eff = within(at: pIdx)
            }
            resolvedWithin[idx] = eff
            state[idx] = 2
            return eff
        }

        for i in 0..<nodes.count {
            let n = nodes[i]
            let effWithin = within(at: i)
            if let effWithin {
                inheritedHoverCurvesByPath[n.path] = effWithin
                if let k = n.key {
                    anchorHoverWithinByKey[k] = effWithin
                }
            }
            // A theme token is a fallback. A view-level inherited override
            // outranks tokens, while a directly authored curve wins over both.
            let curve = n.el.hoverMotionSpec
            let effective = n.el._cold?.hoverMotionIsDefault == true ? effWithin ?? curve : curve ?? effWithin
            if let effective {
                hoverCurvesById[n.nodeId] = effective
            }
        }
    }

    internal static func hoverHitPredicate(_ node: FlatNode) -> Bool {
        if node.el._cold?.hoverPassesBelow == true {
            return false
        }
        let h = node.el.handlers
        let c = node.el._cold
        return node.el.hoverBg != nil || node.el.pressBg != nil || node.el.pressColor != nil ||
               c?.hoverFill != nil || c?.pressFill != nil || c?.hoverBorder != nil || c?.pressBorder != nil || c?.pressOffset != nil ||
               c?.hoverRadius != nil || c?.hoverScale != nil ||
               (node.el.focusable && c?.focusHighlightColor != nil) ||
               node.el.tracksHoverBrightness || node.el.tracksPressBrightness ||
               node.el.isHoverGroup || node.el.isHoverAlone ||
               (!node.el.hasKitHoverDelays && h.onHover != nil) || h.onClick != nil || h.onClickPress != nil ||
               h.onMiddlePress != nil ||
               h.onDrag != nil || h.editLens != nil || node.el.a11yHelp != nil ||
               (!node.el.textLinks.isEmpty && !node.el.isSecure && h.editLens == nil)
    }

    internal func layoutMoving() -> Bool {
        if scene.store.active().contains(where: { _, prop in
            prop == Props.FRAME.id || prop == Props.OFFSET.id || prop == Props.TRAVEL.id
        }) {
            return true
        }
        if !activeFlightIds.isEmpty || !launchedFlightIds.isEmpty || !activeTextFlights.isEmpty {
            return true
        }
        if growthRows.values.contains(where: { $0.track.moving }) {
            return true
        }
        return anyScrollCarries(at: currentTime)
    }

    internal func layoutCarries(nodeIndex: Int) -> Bool {
        var cur: Int? = nodeIndex
        var child: Int?
        while let k = cur, flatNodes.indices.contains(k) {
            let n = flatNodes[k]
            let nid = n.nodeId
            let moves = frameCarries(n, child: child) || scene.store.isAnimating(nid, Props.OFFSET) ||
                scene.store.isAnimating(nid, Props.TRAVEL) || launchedFlightIds.contains(nid)
            if (moves && !fliesToPointer(n)) ||
               growthRows["growth:\(n.path)"]?.track.moving == true ||
               growthRows["fold:\(n.path)"]?.track.moving == true ||
               ((n.el.growthSpec != nil || n.el.foldGlideSpec != nil) &&
                growthRows.contains(where: { ($0.key.hasPrefix("growth:\(n.path)/") || $0.key.hasPrefix("fold:\(n.path)/")) && $0.value.track.moving })) ||
               scrollCarries(path: n.path, at: currentTime) {
                return true
            }
            child = k
            cur = n.parentIndex
        }
        return false
    }

    internal func hoverLive(_ path: String) -> Int? {
        guard let idx = nodeByPath[path], flatNodes.indices.contains(idx) else { return nil }
        return flatNodes.withUnsafeBufferPointer { nodes in
            guard !nodes[idx].effectiveInert else { return nil }
            if case .exiting = scene.phase(nodes[idx].nodeId) { return nil }
            var p = nodes[idx].parentIndex
            while let pi = p, nodes.indices.contains(pi) {
                if case .exiting = scene.phase(nodes[pi].nodeId) { return nil }
                p = nodes[pi].parentIndex
            }
            return idx
        }
    }

    internal func hoverMayHold() -> Bool {
        pointerPosition.x > -9000 &&
        pointerPosition.y > -9000 &&
        !isTouchInput && currentPointerTelemetry.kind != .touch &&
        pressedPath == nil && longPress.active == nil &&
        !hoverHold.released
    }

    /// The pointer moved or pressed, or a hand scrolled: hover follows the pointer through the
    /// layout moving now, until it settles (`hover.rs::release_hover_hold`).
    internal func releaseHoverHold() {
        let wasReleased = hoverHold.released
        let moving = !wasReleased && layoutMoving()
        let before = hoverHold.hold
        hoverHold.release(moving: moving)
        if !wasReleased && before != hoverHold.hold { hoverHold.hoverDirty = true }
    }

    internal func decideHoverHold(
        candidatePath: String?,
        candidateIndex: Int?,
        within: (inside: [String], entering: [Int])? = nil,
        flips: [CarriedHoverFlip]? = nil
    ) -> Bool {
        // A still layout cannot carry a hovered node. With active scene tracks, check the
        // affected hover nodes below without enumerating every unrelated animation.
        guard hoverMayHold(), scene.store.activeTrackCount > 0 || layoutMoving() else { return false }
        if candidatePath != hoveredPath {
            if let cIdx = candidateIndex, layoutCarries(nodeIndex: cIdx) {
                return true
            }
            if let old = hoveredPath, let oldIdx = hoverLive(old), layoutCarries(nodeIndex: oldIdx) {
                return true
            }
        }
        if let within {
            if within.entering.contains(where: { layoutCarries(nodeIndex: $0) }) {
                return true
            }
            if hoverWithinPaths.contains(where: { path in
                !within.inside.contains(path) && (hoverLive(path).map { layoutCarries(nodeIndex: $0) } ?? false)
            }) {
                return true
            }
        }
        // The hover tracks that would change (`hover_flip`): one carried by moving layout holds,
        // except a leave from an element turned inert (`Flip::now`).
        func carried(_ flip: CarriedHoverFlip) -> Bool {
            !flip.forceNow && layoutCarries(nodeIndex: flip.previousIndex)
        }
        if let flips { return flips.contains(where: carried) }
        return visitPendingHoverFlips(carried)
    }

    internal enum HoverDispatchPolicy {
        case always
        case onHoldRelease
        case never
    }

    @discardableResult
    internal func refreshHoverAndSyncTracks(
        at now: Double,
        wallNow: Double? = nil,
        cut: Bool,
        dispatchPolicy: HoverDispatchPolicy = .always
    ) -> Bool {
        let wasHeld = hoverHold.held
        defer {
            interactionFrame.last = interactionStamp()
            interactionFrame.passes &+= 1
            if wasHeld && !hoverHold.held && dispatchPolicy == .always { hoverHold.hoverDirty = true }
        }
        if cut {
            hoverHold.resetHold()
            hoverWithinPaths.removeAll()
            hoverDelays.clear()
            return syncHoverTracks(at: now, cut: true, held: false)
        }
        if hoverHold.released && !layoutMoving() {
            hoverHold.settled()
        }
        let ptrInWindow = !isTouchInput && !pointerHasLeft && pointerPosition.x > -9000 && pointerPosition.y > -9000
        let candidateHit = ptrInWindow ? capturedHoverHit(at: pointerPosition) : nil
        let candidatePath = candidateHit?.node.path
        let candidateIndex = candidateHit?.node.index
        let within = computeHoverWithin()

        let shouldHold = decideHoverHold(
            candidatePath: candidatePath,
            candidateIndex: candidateIndex,
            within: within
        )
        hoverHold.setHeld(shouldHold)

        if let within {
            applyHoverWithin(within.inside, held: shouldHold, at: wallNow ?? currentTime)
        }

        let dispatchHover: Bool = switch dispatchPolicy {
        case .always: true
        case .onHoldRelease: wasHeld
        case .never: false
        }

        if shouldHold {
            if let link = hoveredLink {
                if let i = hoverLive(link.path) {
                    if handCarries(i) && (candidatePath != link.path ||
                                          linkIndex(atPath: link.path, at: pointerPosition) != link.linkIndex) {
                        hoveredLink = nil
                    }
                } else { hoveredLink = nil }
            }
            if let cur = hoveredPath, hoverLive(cur).map({ $0 == candidateIndex || !handCarries($0) }) != true {
                hoveredPath = nil
                hoveredKey = nil
                if dispatchHover {
                    isDispatchingHover = true
                    dispatchHoverCallbacks(to: nil, at: currentTime)
                    isDispatchingHover = false
                }
            }
        } else if ptrInWindow {
            let newHoveredLink: TextLinkTarget? = {
                guard let hitNode = candidateHit?.node,
                      hasActiveTextLinks(hitNode.el),
                      let linkIdx = linkIndex(atPath: hitNode.path, at: pointerPosition),
                      captureAllowsLink(hitNode.path, index: linkIdx) else {
                    return nil
                }
                return TextLinkTarget(path: hitNode.path, key: hitNode.key, linkIndex: linkIdx)
            }()
            if newHoveredLink != hoveredLink {
                hoveredLink = newHoveredLink
            }
            if candidatePath != hoveredPath {
                hoveredPath = candidatePath
                hoveredKey = candidateHit?.node.key
                if dispatchHover {
                    isDispatchingHover = true
                    dispatchHoverCallbacks(to: candidatePath, at: currentTime)
                    isDispatchingHover = false
                }
            }
        }

        return syncHoverTracks(at: now, cut: false, held: shouldHold)
    }

    /// Retargets the hover tracks (the hover half of `hover.rs::update_interaction`). `held` is
    /// the hold `refreshHoverAndSyncTracks` just decided: while layout holds hover, a track whose
    /// target would change waits, except a leave from an element turned inert, which lands now.
    /// An element that drew nothing (a held hover whose row a glide carried out of view) lands
    /// its change rather than fading where nobody sees. A target that doesn't change moves only
    /// under explicit curves (`hoverMotion` / `hoverMotionWithin`), which may carry a velocity or
    /// token; the default curves keep the trajectory the store already has and dirty nothing.
    @discardableResult
    internal func syncHoverTracks(
        at now: Double,
        cut: Bool,
        held: Bool = false
    ) -> Bool {
        // Hit tests read the last build's drawn rects by node. When a commit moved the nodes
        // (or nothing has been built yet), they belong to other elements until the build
        // re-evaluates from fresh geometry (`update_interaction`'s `built_ids` check).
        if !cut && !hoverOrderMatchesPaint { return false }
        if !carriedInteraction.isEmpty { carriedInteraction.removeAll(keepingCapacity: true) }
        carriedPress = nil
        let ctx = hoverFlipContext()
        let nextAlone = ctx.alone.map { flatNodes[$0].nodeId }
        if !held || isTouchInput || pointerHasLeft {
            activeHoverAlone = isTouchInput || pointerHasLeft ? nil : nextAlone
        } else if let id = activeHoverAlone {
            // Keep the previous shadow until geometry settles, unless
            // the element left the active tree or scrolled out by hand.
            let keep = nodeIndexById[id].map { index in
                flatNodes[index].el.isHoverAlone && !subtreeExiting(index) && hoverAllowed(index)
                    && (nextAlone == id || !handCarries(index))
            } ?? false
            if !keep { activeHoverAlone = nil }
        }
        var unseen: [Bool]? = nil
        var retargeted = false
        flatNodes.withUnsafeBufferPointer { nodes in
            for i in layoutObservers.hoverTracks {
                let nid = nodes[i].nodeId
                if case .exiting = scene.phase(nid) { continue }
                let trackId = Self.hoverTrackId(nid)
                let flip = hoverFlip(nodes[i], at: i, ctx)
                let isLit = flip.on
                let target: Float = isLit ? 1.0 : 0.0
                // A leave from an element turned inert lands whatever the hold (`Flip::now`).
                let forceNow = !isLit && !flip.allowed
                let current = hoverTarget(nid)
                let changed = current != target
                // A cut lands every track where it belongs; nothing holds through it.
                if cut {
                    if isLit { hoverHold.trackActive(nid) }
                    if readyHoverFromRest(nid, to: target) {
                        liveStore.snap(trackId, Self.hoverProp, to: target)
                        retargeted = retargeted || changed
                    }
                    lastHoverTargetById[nid] = target
                    continue
                }
                // Under Reduce Motion the store turns any curve but an instant one on this opacity
                // track into `REDUCED_FADE` (`AnimationStore.reducedMotion`, upstream
                // `store.rs::animate_raw` + `PropClass::reduce`), so nothing here snaps for it; and
                // the hold applies whatever the motion setting (`hover.rs:384-385`).
                let curves = hoverCurvesById[nid]
                if !changed {
                    if isLit { hoverHold.trackActive(nid) }
                    // Default hover animations inherit velocity and have no completion token. An
                    // unchanged target preserves its trajectory in the store already; avoid dirtying
                    // the track for that no-op. Custom animations may carry an explicit velocity,
                    // decay or token and must still reach the store.
                    if let curves {
                        if !liveStore.has(trackId, Self.hoverProp) {
                            liveStore.snap(trackId, Self.hoverProp, to: 0.0)
                        }
                        liveStore.set(trackId, Self.hoverProp, to: target, anim: isLit ? curves.enter : curves.exit, at: now)
                    }
                    lastHoverTargetById[nid] = current
                    continue
                }
                if held && !forceNow && (isLit || !handCarries(i)) {
                    lastHoverTargetById[nid] = current
                    continue
                }
                if isLit { hoverHold.trackActive(nid) }
                // Like a native sidebar or menu: the highlight lands with the pointer and fades
                // briefly as it leaves.
                let anim: Anim<Float> = curves.map { isLit ? $0.enter : $0.exit }
                    ?? (isLit ? .instant : Anim<Float>(curve: .tween(duration: 0.1, easing: .easeOut)))
                if readyHoverFromRest(nid, to: target) {
                    retargeted = true
                    // Live-size layout already sampled the store this frame.
                    // An immediate hover landing on a hold wake must be visible
                    // in this very paint, even if no subsequent tick is due.
                    // Leave delayed and token-bearing curves in the scheduler.
                    let immediate = anim.curve == .instant && anim.delay <= 0 && anim.token == 0
                    if immediate || kitHooks.unseenPresence.drewNothing(at: i, nodes: flatNodes, cached: &unseen) {
                        liveStore.snap(trackId, Self.hoverProp, to: target)
                    } else {
                        liveStore.set(trackId, Self.hoverProp, to: target, anim: anim, at: now)
                    }
                }
                lastHoverTargetById[nid] = target
            }
            for i in layoutObservers.groupMotions {
                let nid = nodes[i].nodeId
                if case .exiting = scene.phase(nid) { continue }
                guard let gm = nodes[i].el._cold?.groupMotionAnims, scene.contains(nid) else { continue }
                let (isLit, allowed) = memberHoverFlip(nodes[i], at: i, ctx)
                let target: Float = isLit ? 1.0 : 0.0
                let forceNow = !isLit && !allowed
                let current = scene.store.target(nid, Props.GROUP_LIT) ?? 0.0
                if cut {
                    if isLit { hoverHold.trackActive(nid) }
                    if scene.store.has(nid, Props.GROUP_LIT) || target != 0.0 {
                        scene.set(nid, Props.GROUP_LIT, target)
                        retargeted = retargeted || (current != target)
                    }
                    continue
                }
                if current == target {
                    if isLit { hoverHold.trackActive(nid) }
                    continue
                }
                if held && !forceNow && (isLit || !handCarries(i)) { continue }
                if isLit { hoverHold.trackActive(nid) }
                if !scene.store.has(nid, Props.GROUP_LIT) {
                    if target == 0.0 { continue }
                    scene.set(nid, Props.GROUP_LIT, 0.0)
                }
                scene.store.set(nid, Props.GROUP_LIT, to: target, anim: isLit ? gm.enter : gm.exit, at: scene.now)
                retargeted = true
            }
        }
        // Hover tracks live in a separate store from the scene. Retire them with their
        // owner so a returning virtual row starts at rest, including during a scroll hold.
        for nid in Array(lastHoverTargetById.keys) where nodeIndexById[nid] == nil && exitingSnapshots[nid] == nil {
            liveStore.remove(Self.hoverTrackId(nid), Self.hoverProp)
            lastHoverTargetById.removeValue(forKey: nid)
        }
        if syncInteractionScales(at: now, context: ctx, cut: cut, held: held) { retargeted = true }
        syncPressScale(at: now, cut: cut)
        retainActiveInteractionTracks(changed: &retargeted)
        hoverHold.hoverDirty = false
        return retargeted
    }

    /// Holds primary press capture and marks hover state dirty (`capture.rs::PointerState::hold_press`, `64e388254`).
    internal func holdPress(path: String, key: String?, button: PointerButton, touch: Bool, modified: Mods? = nil) {
        pressedPath = path
        touchPressVisualDue = nil
        modifiedPress = modified
        activatedOnPointerDown = false
        pressedByTouch = touch
        inputMachines.pressedTouch = touch
        inputMachines.pressedClickSlop = nodeByPath[path].flatMap { flatNodes[$0].el.handlers.clickSlop }
        pressedKey = key
        pressedButton = button
        pressedPointerInside = true
        hoverHold.hoverDirty = true
        if button == .primary && modified == nil { beginPressingObservation(path: path) }
    }

    /// Holds secondary press capture and marks hover state dirty (`capture.rs::PointerState::hold_press`, `64e388254`).
    internal func holdSecondaryPress(path: String, link: Int?, left: Bool, touch: Bool = false) {
        inputMachines.secondaryCapture = .held(path: path, link: link, left: left, touch: touch)
        hoverHold.hoverDirty = true
    }

    /// Prunes `hoverHold.activeTracks` and resets any live node's track whose capability was
    /// dropped unless the node is exiting (`hover.rs::retain_active_track`, `64e388254`).
    internal func retainActiveInteractionTracks(changed: inout Bool) {
        guard !hoverHold.activeTracks.isEmpty else { return }
        hoverHold.activeTracks.removeAll { nid in
            if let i = nodeIndexById[nid], flatNodes.indices.contains(i) {
                let n = flatNodes[i]
                let ex = subtreeExiting(i)
                let el = n.el
                let hasHover = el.opensHoverScope
                let hasGroupMotion = el._cold?.groupMotionAnims != nil
                let hasHoverScale = el._cold?.hoverScale != nil
                let hasGroupScale = el._cold?.groupScale != nil
                let hasPress = el.tracksPressTint
                let hasPressScale = el.pressScaleFactor != nil
                let hasPressOffset = el._cold?.pressOffset != nil
                var keep = false

                let hTrackId = Self.hoverTrackId(nid)
                if (liveStore.target(hTrackId, Self.hoverProp) ?? 0.0) != 0.0 {
                    if hasHover || ex {
                        keep = true
                    } else {
                        liveStore.snap(hTrackId, Self.hoverProp, to: 0.0)
                        lastHoverTargetById.removeValue(forKey: nid)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.GROUP_LIT) ?? 0.0) != 0.0 {
                    if hasGroupMotion || ex {
                        keep = true
                    } else {
                        scene.set(nid, Props.GROUP_LIT, 0.0)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.HOVER_SCALE) ?? 1) != 1 {
                    if hasHoverScale || ex { keep = true }
                    else {
                        scene.set(nid, Props.HOVER_SCALE, 1)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.GROUP_SCALE) ?? 1) != 1 {
                    if hasGroupScale || ex { keep = true }
                    else {
                        scene.set(nid, Props.GROUP_SCALE, 1)
                        changed = true
                    }
                }
                let pTrackId = Self.pressTrackId(nid)
                if (liveStore.target(pTrackId, Self.pressProp) ?? 0.0) != 0.0 {
                    if hasPress || ex {
                        keep = true
                    } else {
                        liveStore.snap(pTrackId, Self.pressProp, to: 0.0)
                        lastPressTargetById.removeValue(forKey: nid)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.PRESS_SCALE) ?? 1.0) != 1.0 {
                    if hasPressScale || ex {
                        keep = true
                    } else {
                        scene.store.remove(nid, Props.PRESS_SCALE)
                        pressScaleTrackOwners.remove(nid)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.PRESS_OX) ?? 0.0) != 0.0 {
                    if hasPressOffset || ex {
                        keep = true
                    } else {
                        scene.set(nid, Props.PRESS_OX, 0.0)
                        changed = true
                    }
                }
                if (scene.store.target(nid, Props.PRESS_OY) ?? 0.0) != 0.0 {
                    if hasPressOffset || ex {
                        keep = true
                    } else {
                        scene.set(nid, Props.PRESS_OY, 0.0)
                        changed = true
                    }
                }
                return !keep
            }
            if exitingSnapshots[nid] != nil {
                // Exiting node detached from `flatNodes` keeps its non-rest tracks while fading out.
                let hasNonRest = (liveStore.target(Self.hoverTrackId(nid), Self.hoverProp) ?? 0.0) != 0.0
                    || (scene.store.target(nid, Props.GROUP_LIT) ?? 0.0) != 0.0
                    || (liveStore.target(Self.pressTrackId(nid), Self.pressProp) ?? 0.0) != 0.0
                    || (scene.store.target(nid, Props.PRESS_SCALE) ?? 1.0) != 1.0
                    || (scene.store.target(nid, Props.PRESS_OX) ?? 0.0) != 0.0
                    || (scene.store.target(nid, Props.PRESS_OY) ?? 0.0) != 0.0
                return !hasNonRest
            }
            // Node pruned: retire interaction tracks and unpin from `activeTracks`.
            liveStore.remove(Self.hoverTrackId(nid), Self.hoverProp)
            liveStore.remove(Self.pressTrackId(nid), Self.pressProp)
            lastHoverTargetById.removeValue(forKey: nid)
            lastPressTargetById.removeValue(forKey: nid)
            pressScaleTrackOwners.remove(nid)
            return true
        }
    }

    internal struct GroupHoverContext {
        let ptrPos: Vec2
        let hoveredPath: String?
        let focusVisible: Bool
        let focusedPath: String?
        let topmostPtrPath: String?
        let alonePath: String?
        let sharedHoverKeys: Set<String>
        let hitGeometryByPath: FrameGeometry<HitGeometry>
        let presentedRectByPath: FrameGeometry<MotionRect>
        let presentedRectById: [NodeId: MotionRect]

        static func isPtrInside(
            _ node: borrowing FlatNode,
            ptrPos: Vec2,
            topmostPtrPath: String?,
            hitGeometryByPath: FrameGeometry<HitGeometry>,
            presentedRectByPath: FrameGeometry<MotionRect>,
            presentedRectById: [NodeId: MotionRect]
        ) -> Bool {
            guard ptrPos.x > -9000, ptrPos.y > -9000 else { return false }
            let insideGeom: Bool
            if let geom = hitGeometryByPath[node.path] {
                insideGeom = geom.contains(ptrPos)
            } else {
                let r = presentedRectById[node.nodeId] ?? presentedRectByPath[node.path] ?? node.targetRect
                insideGeom = halfOpenContains(intersectRects(node.clipRect, r), ptrPos)
            }
            guard insideGeom else { return false }
            if let top = topmostPtrPath, !(top == node.path || top.hasPrefix(node.path + "/")) {
                return false
            }
            return true
        }

        func callAsFunction(_ node: FlatNode) -> Bool {
            guard !node.effectiveInert else { return false }
            if let alonePath, alonePath != node.path, alonePath.hasPrefix(node.path + "/") {
                return false
            }
            if let share = node.el.hoverGroupShare { return sharedHoverKeys.contains(share) }
            if hoveredPath == node.path || (hoveredPath?.hasPrefix(node.path + "/") ?? false) {
                return true
            }
            if Self.isPtrInside(
                node,
                ptrPos: ptrPos,
                topmostPtrPath: topmostPtrPath,
                hitGeometryByPath: hitGeometryByPath,
                presentedRectByPath: presentedRectByPath,
                presentedRectById: presentedRectById
            ) {
                return true
            }
            // Every hover group lights while keyboard focus is on it or inside it (upstream
            // 4e215eac #726: `hover_group_focus` is now `hover_group`).
            if node.el.isHoverGroup || node.el.hoverGroupShare != nil,
               node.el._cold?.hoverGroupPointer != true, focusVisible,
               let fp = focusedPath,
               (fp == node.path || fp.hasPrefix(node.path + "/")) {
                return true
            }
            return false
        }
    }
}

// MARK: - `onHoverChange` & `HoverDelays` (`r375`)

extension Runtime {
    private static func hoverWithinHolds(outer: String, inner: String) -> Bool {
        inner == outer || inner.hasPrefix(outer + "/")
    }

    internal func computeHoverWithin() -> (inside: [String], entering: [Int])? {
        computeHoverWithin(knownTop: nil)
    }

    internal func computeHoverWithin(knownTop: FlatNode?) -> (inside: [String], entering: [Int])? {
        let hasAny = !hoverWithinPaths.isEmpty || !hoverDelays.isEmpty || !layoutObservers.hoverChanges.isEmpty
        guard hasAny else { return nil }

        var inside: [String] = []
        var entering: [Int] = []
        if !isTouchInput && !pointerHasLeft && pointerPosition.x > -9000 && pointerPosition.y > -9000 {
            // A real hit surface blocks observers in lower siblings even
            // when it deliberately passes wheel gestures through. Follow
            // its actual parents (including portals), not path prefixes.
            // Swift also supports overlapping, purely passive observers.
            let top = knownTop ?? topHoverHit(at: pointerPosition)?.node
            let observers: [Int]
            if let top, top.el.explicitHit || top.el.hasPointerHandlers ||
                top.el.isSelectable || top.el.isModal || top.el.handlers.onSecondaryClick != nil ||
                top.el.handlers.onButton != nil || top.el.handlers.onPointerMove != nil ||
                top.el.handlers.onHoverChange == nil {
                var chain: [Int] = []
                var i: Int? = top.index
                while let index = i, flatNodes.indices.contains(index) {
                    let node = flatNodes[index]
                    if node.el.handlers.onHoverChange != nil && currentNodeIndex(node.path) == index {
                        chain.append(index)
                    }
                    i = node.parentIndex
                }
                observers = chain.reversed()
            } else {
                observers = layoutObservers.hoverChanges
            }
            var hits: [(index: Int, order: Int)] = []
            let paintedSlots = hitGeometryByPath.indexedValues(at: layoutCommitGen)
            let emptyPaintOrder = !hasPaintOrder
            flatNodes.withUnsafeBufferPointer { nodes in
                for index in observers where hoverAllowed(nodes[index]) {
                    if let geometry = paintedSlots?[index] ?? hitGeometryByPath[nodes[index].path] {
                        if geometry.contains(pointerPosition), acceptsPointer(index, geometry: geometry, at: pointerPosition) {
                            hits.append((index, geometry.paintOrder))
                        }
                    } else if emptyPaintOrder, nodes[index].el.opacity > 0.001, !hoverIsExiting(index),
                              hoverNodeContains(nodes[index]) {
                        hits.append((index, index))
                    }
                }
                if hits.count > 1 { hits.sort { $0.order < $1.order } }
                let captured = hoverCapturedPath
                for hit in hits {
                    let path = nodes[hit.index].path
                    if !hoverWithinPaths.contains(path) {
                        if let captured, !Self.hoverWithinHolds(outer: path, inner: captured) { continue }
                        entering.append(hit.index)
                    }
                    inside.append(path)
                }
            }
        }
        // Secondary capture gates new entries. Only a primary press or
        // long-press drag retains the previous path outside its bounds.
        if !isTouchInput, let captured = pressRetainsHoverCapture ? pressedPath : longPress.active?.path {
            for path in hoverWithinPaths where !inside.contains(path) {
                if Self.hoverWithinHolds(outer: path, inner: captured),
                   let index = hoverLive(path), flatNodes[index].el._cold?.hoverTracksBounds != true {
                    inside.append(path)
                }
            }
        }
        return (inside, entering)
    }

    internal func effectiveHoverDelay(for el: El<State>) -> (enter: Float, leave: Float) {
        if let spec = el.kitHoverDelaysSpec {
            return (Float(spec.enter), Float(spec.leave))
        }
        return el.handlers.hoverDelay
    }

    internal func applyHoverWithin(_ nextInside: [String], held: Bool, at now: Double) {
        var inside = nextInside
        if held {
            inside = hoverWithinPaths.filter { path in
                guard let index = hoverLive(path) else { return false }
                return nextInside.contains(path) || !handCarries(index)
            }
            // Tracking the copy side is independent of hover lighting. A code
            // comparison needs the cell under the pointer for keyboard copy
            // before a wheel run ends. Keep other observers held as usual.
            for path in nextInside where !inside.contains(path) {
                if let index = hoverLive(path), flatNodes[index].el._cold?.followsHandScrollForSelection == true,
                   handCarries(index) {
                    inside.append(path)
                }
            }
        }
        let isDelayed: (String) -> Bool = { path in
            guard let idx = self.nodeByPath[path], self.flatNodes.indices.contains(idx) else { return false }
            let d = self.effectiveHoverDelay(for: self.flatNodes[idx].el)
            return d.enter > 0 || d.leave > 0
        }
        for path in hoverWithinPaths where !inside.contains(path) && !isDelayed(path) {
            if let idx = nodeByPath[path], flatNodes.indices.contains(idx),
               let cb = flatNodes[idx].el.handlers.onHoverChange {
                dispatchHoverChange(path: path, inside: false, handler: cb, at: now)
            }
        }
        for path in inside where !hoverWithinPaths.contains(path) && !isDelayed(path) {
            if let idx = nodeByPath[path], flatNodes.indices.contains(idx),
               let cb = flatNodes[idx].el.handlers.onHoverChange {
                dispatchHoverChange(path: path, inside: true, handler: cb, at: now)
            }
        }
        hoverWithinPaths = inside
        settleHoverDelays(at: now)
    }

    private func dispatchHoverChange(
        path: String,
        inside: Bool,
        handler: (inout State, Bool, inout Tx) -> Void,
        at now: Double
    ) {
        isDispatchingHover = true
        var tx = makeTx(at: now, sourcePath: path)
        let traceTiming = beginInteraction("on_hover_change", 1, path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: path) { state, tx in handler(&state, inside, &tx) }
        if inside, let delay = tx.runtimeActions.removeValue(forKey: "deferHoverEnter") as? Double,
           pressedPath == nil, longPress.active == nil, !hoverPaused, hoverWithinPaths.contains(path),
           let idx = hoverLive(path) {
            let delays = effectiveHoverDelay(for: flatNodes[idx].el)
            if delays.enter > 0 || delays.leave > 0 {
                // nextWakeDeadline reads the wait directly from hoverDelays.
                stepHoverDelay(path, event: .deferEnter(delay: delay, now: now), at: now)
            }
        }
        if !tx.liveOnlyRequested, let idx = nodeByPath[path] {
            perfWatch.meter.handler(.hoverChange, path: path, in: flatNodes[idx].el.handlers)
        }
        // The commit runs after this handler returns, when isDispatchingHover
        // has already cleared. Preserve its cause until selection reconciliation.
        if !tx.liveOnlyRequested { suppressSelectionEffectsFromHoverCommit = true }
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested)
        isDispatchingHover = false
    }

    internal func stepHoverDelay(_ path: String, event: HoverDelayEvent, at now: Double) {
        let effects = hoverDelays.step(path, event: event)
        for effect in effects {
            switch effect {
            case let .report(inside):
                inputMachines.hoverDelayReports &+= 1
                if let idx = nodeByPath[path], flatNodes.indices.contains(idx),
                   let cb = flatNodes[idx].el.handlers.onHoverChange {
                    dispatchHoverChange(path: path, inside: inside, handler: cb, at: now)
                }
            case .wakeAt:
                break // `nextWakeDeadline(after:)` reads `hoverDelays.nextDue()` directly.
            }
        }
    }

    internal func settleHoverDelays(at now: Double) {
        var paths = Set(hoverDelays.paths)
        for path in hoverWithinPaths {
            if let idx = nodeByPath[path], flatNodes.indices.contains(idx) {
                let d = effectiveHoverDelay(for: flatNodes[idx].el)
                if d.enter > 0 || d.leave > 0 {
                    paths.insert(path)
                }
            }
        }
        let mayEnter = pressedPath == nil && longPress.active == nil && !hoverPaused
        for path in paths.sorted() {
            let event: HoverDelayEvent
            if let idx = nodeByPath[path], flatNodes.indices.contains(idx),
               flatNodes[idx].el.handlers.onHoverChange != nil,
               !flatNodes[idx].effectiveInert {
                let d = effectiveHoverDelay(for: flatNodes[idx].el)
                event = .settle(
                    inside: hoverWithinPaths.contains(path),
                    mayEnter: mayEnter,
                    enterDelay: d.enter,
                    leaveDelay: d.leave,
                    now: now
                )
            } else {
                event = .ended
            }
            stepHoverDelay(path, event: event, at: now)
        }
    }

    internal func fireHoverDelays(at now: Double) {
        guard hoverDelays.waiting else { return }
        let inputMark = beginInputDispatch(at: now)
        defer { endInputDispatch(inputMark) }
        let clockNow = now + 1e-6
        for path in hoverDelays.paths {
            stepHoverDelay(path, event: .due(now: clockNow), at: now)
        }
    }

    internal func pressHoverDelays() {
        for path in hoverDelays.paths {
            stepHoverDelay(path, event: .pressed, at: currentTime)
        }
    }

    internal func endHoverDelays(at now: Double) {
        for path in hoverDelays.paths {
            stepHoverDelay(path, event: .ended, at: now)
        }
    }

    /// Removes pruned elements from `hoverWithinPaths`/`hoverDelays` and fires a leave callback
    /// if the pruned element had already heard enter (`hover.rs:189-197`).
    internal func reconcilePrunedHoverWithin(
        prevNodes: [FlatNode],
        prevByPath: [String: Int],
        newByPath: [String: Int],
        cut: Bool,
        at now: Double
    ) {
        // A motion cut (including settleAll) only lands animations. Keep the
        // delivered hover state for surviving rows. Re-entering a stationary
        // menu trigger here would immediately undo a keyboard selection.
        guard !hoverWithinPaths.isEmpty || !hoverDelays.isEmpty else { return }
        // Paint order and timer start order can differ from the previous tree's callback order.
        var missing: Set<Int> = []
        for path in hoverWithinPaths where newByPath[path] == nil {
            if let index = prevByPath[path] { missing.insert(index) }
        }
        for path in hoverDelays.paths where newByPath[path] == nil {
            if let index = prevByPath[path] { missing.insert(index) }
        }
        for i in missing.sorted() {
            let old = prevNodes[i]
            let inside = hoverWithinPaths.firstIndex(of: old.path).map { idx -> Bool in
                hoverWithinPaths.remove(at: idx)
                return true
            } ?? false
            let shown = hoverDelays.forget(old.path)
            let d = effectiveHoverDelay(for: old.el)
            let heard = (d.enter == 0 && d.leave == 0) ? inside : shown
            if heard, let cb = old.el.handlers.onHoverChange {
                // No pointer event asked for this leave (`hover.rs`: `observe_since`): its change is
                // DIRTY even when a commit flushed inside an input entry point prunes it (#970).
                asInputObserver {
                    dispatchHoverChange(path: old.path, inside: false, handler: cb, at: now)
                }
            }
        }
    }
}

extension Runtime {
    internal func dispatchExtraButton(_ button: PointerButton, at point: Vec2, mods: Mods, now: Double) -> Bool {
        dispatchGestureChain(at: point, raw: true) { node, _ in
            guard let handler = node.el.handlers.onButton else { return nil }
            var tx = makePressTx(at: now, button: button, mods: mods, source: node.index)
            let handled = invokeInputHandler(&tx, element: node.path, onFailure: true) { state, tx in handler(&state, button, &tx) }
            return (handled, tx)
        }
    }
}
