import RuneMotion

extension Runtime {
    func earliestChromeHoldWake(at now: Double) -> Double? {
        var earliest: Double?
        for i in layoutObservers.scrollReports where flatNodes.indices.contains(i) {
            guard let driver = flatNodes[i].el.handlers.scrollChrome,
                  let due = driver.postPoseHoldWake(at: now), due.isFinite, due > now else { continue }
            earliest = min(earliest ?? due, due)
        }
        return earliest
    }

    /// Pose-only scroll cannot advance width, tint, opacity or the delayed
    /// hover strip, including Swift Live animations on their own timelines.
    private func chromeNodeAnimating(_ node: borrowing FlatNode) -> Bool {
        if scene.store.isNodeAnimating(node.nodeId) { return true }
        for binding in node.el.liveBindings {
            let id = NodeId.hash("live:\(node.path):\(binding.target)")
            if liveStore.isNodeAnimating(id) { return true }
        }
        return false
    }

    func scrollChromeAnimating(_ viewport: Int) -> Bool {
        guard let outer = flatNodes[viewport].parentIndex else { return false }
        for i in (outer + 1)..<retainedSubtreeEnd(outer)
            where flatNodes[i].parentIndex == outer && flatNodes[i].key == "scroll-bar" {
            for j in i..<retainedSubtreeEnd(i) where chromeNodeAnimating(flatNodes[j]) { return true }
        }
        return false
    }

    /// Refuse a stationary capture before touching paint indices if a sibling
    /// scrollbar cannot supply a verified template on this frame.
    func retainedScrollChromeBlocksOpen(_ viewport: Int) -> Bool {
        let node = flatNodes[viewport]
        guard let driver = node.el.handlers.scrollChrome else { return false }
        guard !node.isHidden, !node.effectiveInert, !subtreeExiting(viewport),
              node.el.handlers.onScrollOffset == nil, scrollOffsets[node.path] != nil,
              abs(slice2State.scrollSlacks[node.path]?.height ?? 0) <= 1e-5,
              let snap = driver.snapshotVerticalNative(now: nowClock()),
              !scrollChromeAnimating(viewport) else { return true }
        if !snap.visible {
            // A hidden overlay has no painted GPU slot in which to reveal a thumb.
            let spec = snap.spec
            let length = spec.viewportSize.y - spec.topOffset - 2 * spec.inset
            if spec.maxScroll.y > 0.5 && length >= spec.minThumb { return true }
        }
        if let parent = node.parentIndex {
            for i in (parent + 1)..<retainedSubtreeEnd(parent)
                where flatNodes[i].parentIndex == parent && flatNodes[i].key == "scroll-bar-x" {
                return true
            }
        }
        return false
    }

    /// A transient reveal is worth another arming attempt during this gesture.
    /// Unsupported two-axis bars and arrows cannot become eligible by settling.
    func retainedScrollChromeRevealing(_ viewport: Int) -> Bool {
        let node = flatNodes[viewport]
        guard !node.el.layout.scrollAxes.isEmpty, !node.isHidden, !node.effectiveInert,
              !subtreeExiting(viewport), node.el.handlers.onScrollOffset == nil,
              let driver = node.el.handlers.scrollChrome, scrollOffsets[node.path] != nil,
              abs(slice2State.scrollSlacks[node.path]?.height ?? 0) <= 1e-5 else { return false }
        if let parent = node.parentIndex {
            for i in (parent + 1)..<retainedSubtreeEnd(parent) {
                let key = flatNodes[i].key
                if (flatNodes[i].parentIndex == parent && key == "scroll-bar-x") ||
                    key == "arrow-start" || key == "arrow-end" { return false }
            }
        }
        if scrollChromeAnimating(viewport) { return true }
        let now = nowClock()
        guard wheelCurvesY[node.path] != nil || inputMachines.wheelLock.activePhased(at: now),
              let snap = driver.snapshotVerticalNative(now: now), snap.overlay, !snap.visible
        else { return false }
        let spec = snap.spec
        return spec.maxScroll.y > 0.5 &&
            spec.viewportSize.y - spec.topOffset - 2 * spec.inset >= spec.minThumb
    }

    /// Before capture extraction every thumb span is still in raw traversal
    /// coordinates. A failed preflight must fall back before any indices move.
    func retainedScrollChromeNeedsRetry(
        _ capture: OpenRetainedCapture, bridge: PresentBridge, instances: [RenderInstance],
        geometry: FrameGeometry<HitGeometry>
    ) -> Bool {
        guard capture.fixedViewportBox, capture.spec.scroll != nil, capture.spec.scrollImpulse == nil,
              let root = mountedNode(capture.rootNode), let driver = root.el.handlers.scrollChrome else { return false }
        return certifiedScrollChrome(root, driver: driver, bridge: bridge, zSlot: capture.instStart,
                                     baseScrollY: capture.bakedScrollOffset.y, extraction: RetainedExtraction(),
                                     base: instances, geometry: geometry) == nil
    }

    /// The track and thumb must be independent siblings of the scrolling
    /// content. Refuse the fast path unless the evaluated bar exactly matches
    /// the draw and the pointer target published by this paint.
    internal func certifyRetainedScrollChrome(_ bridge: PresentBridge, extraction: RetainedExtraction,
                                              base: [RenderInstance], geometry: FrameGeometry<HitGeometry>) {
        for i in bridge.frameCaptures.indices {
            guard case let .eligible(spec, captured) = bridge.frameCaptures[i],
                  let root = mountedNode(captured.rootNode), let driver = root.el.handlers.scrollChrome else { continue }
            var content = captured
            content.scrollChrome = certifiedScrollChrome(root, driver: driver, bridge: bridge,
                                                         zSlot: captured.zSlot, baseScrollY: captured.baseScrollOffset.y,
                                                         extraction: extraction, base: base, geometry: geometry)
            if content.scrollChrome == nil { content.paintedCoverage.hasPoseBlockingDescendants = true }
            bridge.frameCaptures[i] = .eligible(spec: spec, content: content)
        }
    }

    private func certifiedScrollChrome(_ root: FlatNode, driver: any ScrollChromeDriver, bridge: PresentBridge,
                                       zSlot: Int, baseScrollY: Float, extraction: RetainedExtraction,
                                       base: [RenderInstance], geometry: FrameGeometry<HitGeometry>) -> ArmedScrollChrome? {
        guard !root.effectiveInert, root.el.handlers.onScrollOffset == nil,
              let offset = scrollOffsets[root.path], abs(slice2State.scrollSlacks[root.path]?.height ?? 0) <= 1e-5,
              let snap = driver.snapshotVerticalNative(now: nowClock()), pixelScale.isFinite, pixelScale > 0,
              let parent = root.parentIndex else { return nil }
        let outer = flatNodes[parent]
        guard !outer.effectiveInert, outer.enclosingScrollIndex == nil,
              let outerHit = geometry[outer.path], outerHit.turn == nil, !outerHit.isExiting,
              outer.activeClipFades.allSatisfy({ $0.widths == .zero }), !outer.el.hasLayerAffine,
              (outer.el.clipRadius ?? 0) == 0, outer.el.clipCorners?.array.allSatisfy({ $0 == 0 }) != false,
              abs(outer.inheritedScale - 1) <= 1e-5 else { return nil }
        let origin = scene.exactRect(outer.nodeId) ?? outerHit.rect
        var trackIndex: Int?
        for i in (parent + 1)..<retainedSubtreeEnd(parent) where flatNodes[i].parentIndex == parent {
            if flatNodes[i].key == "scroll-bar-x" { return nil }
            if flatNodes[i].key == "scroll-bar" {
                guard trackIndex == nil, i > root.index else { return nil }
                trackIndex = i
            }
        }
        guard let track = trackIndex else { return nil }
        var thumbIndex: Int?, slotIndex: Int?, stripIndex: Int?, hoverIndex: Int?
        var indices: Set<NodeId> = []
        for i in track..<retainedSubtreeEnd(track) {
            let node = flatNodes[i]
            guard geometry[node.path]?.isExiting != true, !chromeNodeAnimating(node) else { return nil }
            indices.insert(node.nodeId)
            switch node.key {
            case "thumb-slot" where node.parentIndex == track:
                guard slotIndex == nil else { return nil }
                slotIndex = i
            case "thumb" where node.parentIndex == slotIndex:
                guard thumbIndex == nil else { return nil }
                thumbIndex = i
            case "press-strip" where node.parentIndex == track || node.parentIndex == slotIndex:
                guard stripIndex == nil else { return nil }
                stripIndex = i
            case "press-hover" where node.parentIndex == track || node.parentIndex == slotIndex:
                guard hoverIndex == nil else { return nil }
                hoverIndex = i
            case "arrow-start", "arrow-end": return nil
            default: break
            }
        }
        guard let slot = slotIndex, let thumb = thumbIndex else { return nil }
        let press: Int
        if let hoverIndex, let hit = geometry[flatNodes[hoverIndex].path], hit.opacity > 0.001 {
            press = hoverIndex
        } else {
            press = stripIndex ?? (snap.spec.thumbOnly ? slot : track)
        }
        let pressHit = geometry[flatNodes[press].path]
        let clip = pressHit?.parentScreenClip.map { PresentRect($0).edges } ?? presentViewport.edges
        var count = 0, first: Int?
        for (node, start, end, opened) in bridge.chromePaintSpans where indices.contains(node) {
            guard !opened, end >= start else { return nil }
            count += Int(clamping: end - start)
            if node == flatNodes[thumb].nodeId, end - start == 1 {
                first = extraction.position(Int(clamping: start))
            }
        }
        var template: RenderInstance?
        if snap.visible {
            guard count == 1, let first, first >= zSlot, base.indices.contains(first),
                  base[first].primitiveKind == .rect, base[first].fade == .zero else { return nil }
            template = base[first]
        } else if count != 0 { return nil }
        let result = ArmedScrollChrome(
            spec: snap.spec, outerOrigin: SIMD2(Double(origin.left), Double(origin.top)), hitClipPt: clip,
            dpiScale: pixelScale, armLogicalScrollY: offset.y, armBaseScrollY: baseScrollY,
            overlay: snap.overlay, trackNode: flatNodes[track].nodeId, slotNode: flatNodes[slot].nodeId,
            thumbNode: flatNodes[thumb].nodeId, pressNode: flatNodes[press].nodeId,
            baseThumbSlot: first.map(UInt32.init), thumbTemplate: template
        )
        guard let eval = result.evaluate(offset.y) else { return nil }
        if snap.visible {
            guard let draw = eval.thumbInstance, let template, presentInstanceEqual(draw, template),
                  let pressHit, let bounds = PresentRect(pressHit.rect).intersect(PresentRect(pressHit.clipRect))?
                    .intersect(PresentRect(pressHit.outerClip)) else { return nil }
            for i in 0..<4 where abs(bounds.edges[i] - eval.pressHitRectPt[i]) > 1e-2 { return nil }
        }
        return result
    }

    internal func applyEvaluatedScrollChrome(_ root: NodeId, chrome: ArmedScrollChrome, eval: EvaluatedScrollChrome,
                                             consumeScrollMode: Bool, geomChanged: Bool) {
        guard let node = mountedNode(root), let offset = scrollOffsets[node.path] else { return }
        let size = scrollViewportSizes[node.path] ?? node.targetRect.size
        var source = consumeScrollMode ? takeScrollSource(path: node.path) : ScrollSource.none
        if consumeScrollMode, source == .none { source = .direct }
        var position = ScrollPos(offset: Vec2(offset.x, eval.logicalScrollY), max: scrollMaxExtents[node.path] ?? .zero,
                                 viewport: size, drawn: size, direction: node.flow == .rtl ? .rtl : .ltr, source: source)
        position.max64 = preciseScrollMax(path: node.path)
        if consumeScrollMode {
            scrollWatchBindings[node.path]?.chrome?.told = position
            scrollMovedByHand.remove(node.path)
        } else {
            scrollWatchBindings[node.path]?.chrome?.told = nil
        }
        guard geomChanged else { return }
        if let driver = node.el.handlers.scrollChrome {
            let now = nowClock()
            driver.commitPoseScroll(position, slotLocalRect: eval.slotLocalRect, thumbLocalRect: eval.thumbLocalRect,
                                    overlay: chrome.overlay, now: now)
            if driver.postPoseHoldWake(at: now) != nil { updateScrollHoldWake(at: now) }
        }
        func box(_ r: SIMD4<Float>) -> MotionRect { .fromXYWH(r.x, r.y, max(0, r.z), max(0, r.w)) }
        func land(_ id: NodeId, _ rect: MotionRect) {
            scene.landFrame(id, rect)
            // The Swift live binding uses a distinct motion store. Its
            // source revision stayed quiet, so land the sampled value too.
            if let node = mountedNode(id), let binding = node.el.liveBindings.first(where: { $0.target == .rect }) {
                let propID = NodeId.hash("live:\(node.path):\(binding.target)")
                liveStore.snap(propID, Props.RECT, to: rect)
            }
        }
        land(chrome.slotNode, box(eval.slotLocalRect))
        land(chrome.thumbNode, box(eval.thumbLocalRect))
        if chrome.spec.thumbOnly, chrome.pressNode != chrome.slotNode {
            land(chrome.pressNode, box([0, 0, eval.slotLocalRect.z, eval.slotLocalRect.w]))
        }
        scene.present()
        func project(_ id: NodeId, _ rect: SIMD4<Float>) {
            guard let node = mountedNode(id) else { return }
            let path = node.path
            let value = box(rect)
            drawnRectByPath[path] = value
            presentedRectByPath[path] = value
            let clip = id == chrome.pressNode ? eval.pressHitRectPt : chrome.hitClipPt
            let bounds = PresentRect.fromEdges(clip.x, clip.y, clip.z, clip.w)
            if var hit = hitGeometryByPath[path] {
                hit.rect = value
                hit.clipRect = bounds.motionRect
                hitGeometryByPath[path] = hit
            }
            let visible = PresentRect(value).intersect(bounds) ?? .zero
            func update(_ info: inout ElementInfo) {
                info.rect = [value.left, value.top, value.width, value.height]
                info.visible = [visible.x, visible.y, visible.w, visible.h]
            }
            if let i = nativeElementReports?.painted.lastIndex(where: { $0.slot == node.index }) {
                nativeElementReports?.painted[i].rect = value
                nativeElementReports?.painted[i].visible = visible.motionRect
                if nativeElementReports?.captured[i] != nil { update(&nativeElementReports!.captured[i]!.info) }
            } else if nativeElementReports == nil, let i = lastElements.lastIndex(where: { $0.path == path }) {
                update(&lastElements[i])
            }
        }
        project(chrome.slotNode, eval.slotDrawnXywhPt)
        project(chrome.thumbNode, eval.thumbDrawnXywhPt)
        if chrome.spec.thumbOnly { project(chrome.pressNode, eval.pressDrawnXywhPt) }
    }

    internal func syncPresentedScrollChromeForInput() {
        guard !pointerCaptured, let bridge = presentBridge, bridge.hasActiveLayers, bridge.needsInputChromeSync,
              let (node, chrome, eval) = bridge.syncInputChromeAt(presentEventTimeS) else { return }
        applyEvaluatedScrollChrome(node, chrome: chrome, eval: eval, consumeScrollMode: false, geomChanged: true)
    }

    internal func reconcileRetiredPoseFrame() {
        defer { syncCapturedDrawnRectsLatest() }
        retainedFrameReady = false
        if let id = presentBridge?.contents.first?.rootNode, let node = mountedNode(id) {
            scrollWatchBindings[node.path]?.chrome?.told = nil
        }
        guard !flatNodes.isEmpty, !hasPendingCommit, let old = lastFrameOutput else { return }
        tellScrollOffsetsAfterSceneFrame(at: currentTime, instant: false)
        updateScrollPositions(at: currentTime)
        scene.present()
        // Paint uses the frozen frame poses. Re-sample the translated scene
        // without ticking tracks or consuming any completion events twice.
        var frame = old
        for index in frame.nodes.indices {
            let pose = frame.nodes[index]
            guard let landed = scene.presented(pose.id), landed != pose else { continue }
            frame.nodes[index] = landed
            frame.byId[pose.id] = landed
        }
        lastFrameOutput = frame
        _ = buildRenderFrame(frameOut: frame, now: lastScaledAnimNow, publishHitGeometry: true,
                             fromMountedScene: true)
    }

    internal func retireAndReconcileFailedPose(_ id: FrameId, reason: PoseRejectReason) {
        presentBridge?.notePoseSubmitFailed(id, reason: reason)
        reconcileRetiredPoseFrame()
    }
}
