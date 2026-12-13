import RuneMotion

/// Indices refer to the unfixed native paint streams. Capture is deferred
/// until UV fixups finish so an atlas page can grow during the same paint.
struct RetainedPaintRange {
    var capture: OpenRetainedCapture
    var instEnd: Int
    var surfaceEnd: Int
    var hitEnd: Int
    var materialEnd: Int
    var shaderEnd: Int
    var maskEnd: Int
}

struct RetainedPaintCursor {
    var instance: Int
    var surface: Int
    var hit: Int
    var material: Int
    var shader: Int
    var mask: Int
}

final class RetainedPaintState {
    var pending: [RetainedPaintRange] = []
    var seenIDs: Set<RetainedLayerId> = []
    var hitGroups: [RetainedHitGroup] = []
    var drawnRectGroups: [RetainedDrawnRectGroup] = []
    var drawnRectEntries: [(MotionRect, DrawnRectSink)] = []
    var projected: FrameId?
    var projectedScene: SceneGeneration?
    var keptLayerByNode: [NodeId: LayerContentKey] = [:]
    var baseElidedSlots: [UInt32] = []
    var baseCycleSlots: [Int] = []
    // Only one retained capture can be open. Nested requests fall back
    // before changing this serial, so omissions accrue to the owner.
    var openingAtlasMisses: UInt64 = 0
    var incompleteCaptures: Set<RetainedLayerId> = []
    var keepGestureArm = false

    func reset() {
        pending.removeAll(keepingCapacity: true)
        seenIDs.removeAll(keepingCapacity: true)
        keepGestureArm = false
        incompleteCaptures.removeAll(keepingCapacity: true)
        hitGroups.removeAll(keepingCapacity: true)
        drawnRectGroups.removeAll(keepingCapacity: true)
        drawnRectEntries.removeAll(keepingCapacity: true)
        keptLayerByNode.removeAll(keepingCapacity: true)
        projected = nil
        projectedScene = nil
        baseElidedSlots.removeAll(keepingCapacity: true)
        baseCycleSlots.removeAll(keepingCapacity: true)
    }
}

extension Runtime {
    internal func shiftRetainedDotInsertion(at index: Int, count: Int) {
        guard let paint = retainedPaint else { return }
        for i in paint.pending.indices {
            if paint.pending[i].capture.instStart >= index {
                paint.pending[i].capture.instStart += count
                paint.pending[i].instEnd += count
            }
        }
        if let bridge = presentBridge {
            for i in bridge.chromePaintSpans.indices where bridge.chromePaintSpans[i].1 >= index {
                bridge.chromePaintSpans[i].1 &+= UInt32(clamping: count)
                bridge.chromePaintSpans[i].2 &+= UInt32(clamping: count)
            }
        }
    }

    internal func beginRetainedPaint(instances: inout [RenderInstance], marks: inout [UInt32]) {
        retainedFrameReady = false
        retainedFrame = nil
        retainedPaint?.reset()
        guard let bridge = presentBridge else { return }
        bridge.beginPaint(instances: &instances, marks: &marks, overlayHits: &retainedOverlayHits)
        instances.removeAll(keepingCapacity: true)
        marks.removeAll(keepingCapacity: true)
        retainedOverlayHits.removeAll(keepingCapacity: true)
    }

    /// A transient blocker may clear in the current wheel gesture. Limit the
    /// retry to the viewport that actually owns the deferred fill or overlay.
    internal func noteRetainedPassthrough(_ viewport: Int, bridge: PresentBridge) {
        guard bridge.wantsLazyPoseArm, let paint = retainedPaint, !paint.keepGestureArm else { return }
        if retainedScrollChromeRevealing(viewport) {
            paint.keepGestureArm = true
        } else if let (_, list) = try? structuralVirtualListForViewport(viewport) {
            paint.keepGestureArm = list.missingOverscanRows > 0 || list.wantsMoreFrames
        }
    }

    internal func openRetainedLayer(_ idx: Int, spec authored: RetainedLayerSpec, bounds: MotionRect,
                                    clipPx: SIMD4<Float>, layerDepth: Int, traits: LayerTraits,
                                    isolated: Bool, cursor: RetainedPaintCursor, rounded: RoundedClipMask? = nil) -> Bool {
        let node = flatNodes[idx]
        if retainedPaint == nil { retainedPaint = RetainedPaintState() }
        guard let paint = retainedPaint else { return false }
        let duplicate = !paint.seenIDs.insert(authored.id).inserted
        if let bridge = presentBridge, bridge.openCapture != nil {
            let traits = authored.traits.union(.stickyOverlap)
            bridge.frameCaptures.append(.fallback(id: authored.id, traits: traits,
                                                  reason: traits.firstUnsupported ?? .stickyOverlap,
                                                  pose: bridge.fallbackPoseFor(authored), duplicateId: duplicate))
            return false
        }
        let scale = presentScale(pixelScale)
        let outer = intersectInstanceClip(clipPx, outerClipPx: presentViewport.edges * scale)
        let base = PresentRect(bounds)
        let clip = PresentRect.fromEdges(outer.x / scale, outer.y / scale, outer.z / scale, outer.w / scale)
        let spec = effectiveRetainedScrollSpec(idx, baseBounds: base, spec: authored)
        let offset = bakedScrollOffsetForCapture(node.nodeId, spec: spec)
        let window = Self.boundedCaptureWindow(spec: spec, bounds: base, offset: offset,
                                               axes: node.el.layout.scrollAxes, scale: scale)
        let pose = presentBridge?.fallbackPoseFor(spec) ?? FallbackPose(
            translation: spec.translation, opacity: spec.opacity, forceIsolated: spec.forceIsolated)
        let stationary = !isolated && !node.el.layout.scrollAxes.isEmpty && spec.scroll != nil
            && spec.translation == .zero && spec.translationSpring == nil
            && abs(spec.opacity - 1) <= 1e-4 && spec.opacitySpring == nil && !spec.forceIsolated
            && pose.translation == .zero && abs(pose.opacity - 1) <= 1e-4 && !pose.forceIsolated
        var initial = traits.union(spec.traits)
        if let mask = rounded {
            // A stationary viewport limits every posed child to this same
            // rectangle. Include both edge positions to avoid admitting a
            // fractional corner that the snap pass could move into the mask.
            var effective = clipPx
            if stationary {
                let exact = base.edges * scale
                let snapped = PixelSnap.edgesPx(bounds, scale: scale)
                let hull = SIMD4(min(exact.x, snapped.x), min(exact.y, snapped.y),
                                 max(exact.z, snapped.z), max(exact.w, snapped.w))
                effective = intersectClipRects(effective, hull)
            }
            var candidate: RoundedClipMask? = mask
            RoundedClipGeometry.trim(&candidate, clip: &effective, narrow: false)
            if candidate != nil { initial.insert(.nonRectangularClip) }
        }
        let detected = retainedSubtreeTraits(idx, initial: initial)
        var combined = detected.traits
        if duplicate { combined.insert(.stickyOverlap) }
        let reason = combined.firstUnsupported
        let fixed = reason == nil && stationary
        if fixed, spec.scrollImpulse == nil, !pose.hasActiveMotion,
           detected.blocksPose || layerDepth > 0 || retainedScrollChromeBlocksOpen(idx) {
            // A real viewport already painted at its authoritative scroll
            // offset must not inherit the previous capture's scroll delta.
            let bridge = ensurePresentBridge()
            noteRetainedPassthrough(idx, bridge: bridge)
            bridge.frameCaptures.append(.fallback(id: spec.id, traits: .supported2D, reason: .stickyOverlap,
                                                  pose: FallbackPose(), duplicateId: duplicate))
            return false
        }
        let bridge = ensurePresentBridge(reason == nil && spec.preferThreaded)
        paint.openingAtlasMisses = textSystem.glyphAtlas.missed
        bridge.openCapture = OpenRetainedCapture(
            nodeIndex: idx, rootNode: node.nodeId, spec: spec, layerDepth: layerDepth,
            instStart: cursor.instance, surfaceStart: cursor.surface, hitStart: cursor.hit,
            shaderStart: cursor.shader, maskStart: cursor.mask, materialStart: cursor.material,
            baseBounds: base, baseClip: clip, outerClipPx: outer, cullRectPx: window.cull, dpiScale: scale,
            bakedScrollOffset: offset, provenInterval: window.interval, scrollAxesMask: window.mask,
            fixedViewportBox: fixed, childrenActive: !fixed, cyclesActive: !fixed,
            earlyTraits: combined, hasPoseBlockingDescendants: detected.blocksPose,
            earlyFallback: reason, duplicateId: duplicate
        )
        return !fixed
    }

    /// Leave the viewport's own fill, border and wheel handler in the base
    /// stream. Its scrolling descendants begin a separate contiguous span.
    internal func activateRetainedChildren(_ cursor: RetainedPaintCursor, rootNeedsLayer: Bool) {
        guard let bridge = presentBridge, var capture = bridge.openCapture, !capture.childrenActive else { return }
        if rootNeedsLayer {
            capture.fixedViewportBox = false
        } else {
            capture.instStart = cursor.instance
            capture.surfaceStart = cursor.surface
            capture.hitStart = cursor.hit
            capture.shaderStart = cursor.shader
            capture.maskStart = cursor.mask
            capture.materialStart = cursor.material
        }
        capture.childrenActive = true
        capture.cyclesActive = true
        bridge.openCapture = capture
    }

    internal func closeRetainedLayer(_ cursor: RetainedPaintCursor) {
        guard let bridge = presentBridge, let capture = bridge.openCapture, let paint = retainedPaint else { return }
        bridge.openCapture = nil
        if textSystem.glyphAtlas.missed != paint.openingAtlasMisses {
            paint.incompleteCaptures.insert(capture.spec.id)
        }
        if cursor.instance > capture.instStart { bridge.drainedZSlots.append(capture.instStart) }
        paint.pending.append(RetainedPaintRange(
            capture: capture, instEnd: cursor.instance, surfaceEnd: cursor.surface, hitEnd: cursor.hit,
            materialEnd: cursor.material, shaderEnd: cursor.shader, maskEnd: cursor.mask
        ))
    }

    internal func retainedSubtreeEnd(_ idx: Int) -> Int {
        var end = idx + 1
        while end < flatNodes.count, let parent = flatNodes[end].parentIndex, parent >= idx { end += 1 }
        return end
    }

    // An external overlay or its clipping boundary would be left behind by
    // a pose that only translates the root's retained slice.
    private func hasOverlayDependingOnRetainedSubtree(_ subtree: Range<Int>) -> Bool {
        for (id, target) in anchorPaintOrder.targets {
            guard let owner = nodeIndexById[id], !subtree.contains(owner),
                  let anchor = flatNodes[owner].el.anchor, !subtreeExiting(owner) else { continue }
            if !anchor.backdrop, subtree.contains(target) { return true }
            if let boundary = anchorPaintOrder.boundaries[id],
               subtree.contains(boundary), !subtreeExiting(boundary) { return true }
        }
        return false
    }

    private func retainedSubtreeTraits(_ root: Int, initial: LayerTraits) -> (traits: LayerTraits, blocksPose: Bool) {
        var traits = initial
        let subtree = root..<retainedSubtreeEnd(root)
        var blocked = hasOverlayDependingOnRetainedSubtree(subtree)
        let axes = flatNodes[root].el.layout.scrollAxes
        for i in subtree {
            let node = flatNodes[i], el = node.el
            // DOM images and native views are not part of the retained
            // draw stream and cannot move with its projection.
            if el.surfacePayload != nil || el._cold?.nativeView != nil || el._cold?.webImageUrl != nil {
                traits.insert(.externalSurface)
            }
            if el.slant != 0 || el.hasPerspectiveTransform || el.hasLayerAffine { traits.insert(.projective3D) }
            // clipX/clipY store a zero fade to distinguish a rectangular
            // clipping scope from an unbounded element. No feather is drawn.
            let shapedRoot = i == root && ((el.clipRadius ?? 0) != 0 ||
                el.clipCorners?.array.contains(where: { $0 != 0 }) == true || (el.clipFade ?? .zero) != .zero)
            // The inner offset and its edge fade do not change when the
            // outer viewport translates along a perpendicular axis.
            let innerAxes = el.layout.scrollAxes
            let orthogonal = i > root && !axes.isEmpty && !innerAxes.isEmpty && axes.isDisjoint(with: innerAxes)
            if shapedRoot || (!orthogonal && (node.ownScrollFade?.widths ?? .zero) != .zero) ||
               el._cold?.cutoutCircles?.isEmpty == false || el._cold?.mask != nil ||
               el._cold?.motionBlur != nil || el.hasAlphaCast { traits.insert(.nonRectangularClip) }
            if el.backdropBlur > 0 || el._cold?.systemMaterialParams != nil { traits.insert(.backdropBlur) }
            if node.isSticky || el.portalMeta != nil ||
                (i > root && (el.isRaised || el.anchor != nil || el._cold?.retainedLayerSpec != nil)) {
                traits.insert(.stickyOverlap)
            }
            if el._cold?.virtualItemsSource != nil || el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true ||
                hasNonVisibleRowsObserver(el, viewportRoot: i == root && !axes.isEmpty,
                                          orthogonalScroll: orthogonal) { blocked = true }
            // A certified virtual list may report a stable visible range.
            // The certificate validates its parent, coverage and row bounds.
            if el._cold?.virtualRowsSource != nil || el._cold?.handlersBox?.value.onVisibleRows != nil {
                if i == root || virtualLists[node.path]?.scrollPath != flatNodes[root].path { blocked = true }
            }
            if el.isImeCursor {
                if inputMachines.appIme.isComposing { traits.insert(.composingIme) }
                if node.path == focusedPath { blocked = true }
            }
            if let h = el._cold?.handlersBox?.value {
                if let lens = h.activeEditLens(in: state) {
                    let edit = lens.get(state)
                    if edit.preedit != nil { traits.insert(.composingIme) }
                    if edit.focused || node.path == focusedPath { blocked = true }
                }
                if h.drop != nil || h.dropFileHandles != nil { traits.insert(.stickyOverlap) }
                if i > root && !orthogonal && h.scrollChrome != nil { blocked = true }
            }
            if i > root && !orthogonal && !innerAxes.isEmpty { blocked = true }
        }
        return (traits, blocked)
    }

    internal func retainedLateTraits(_ span: RetainedPaintRange, instances: ArraySlice<RenderInstance>) -> LayerTraits {
        let cap = span.capture
        var traits = cap.earlyTraits
        if span.surfaceEnd > cap.surfaceStart { traits.insert(.externalSurface) }
        if span.materialEnd > cap.materialStart { traits.insert(.backdropBlur) }
        if span.shaderEnd > cap.shaderStart || span.maskEnd > cap.maskStart { traits.insert(.nonRectangularClip) }
        for draw in instances {
            switch draw.primitiveKind {
            case .backdropBlur: traits.insert(.backdropBlur)
            case .effect: traits.insert(.externalSurface)
            case .layer:
                if draw.border.y != 0 { traits.insert(.projective3D) }
                if draw.params.z > 0 { traits.insert(.backdropBlur) }
            case .layerEnd: continue
            default: break
            }
            if !cap.childrenActive && draw.fade != .zero { traits.insert(.nonRectangularClip) }
        }
        return traits
    }
}
