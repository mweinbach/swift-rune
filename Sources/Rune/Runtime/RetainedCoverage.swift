import RuneMotion

extension Runtime {
    static func boundedCaptureWindow(spec: RetainedLayerSpec, bounds: PresentRect, offset: Vec2,
                                     axes: ScrollAxes, scale: Float)
        -> (interval: PopulatedRange, cull: SIMD4<Float>, mask: UInt8) {
        guard let scroll = spec.scroll else { return (.vertical(0, 0), NO_CLIP, 0) }
        let pop = scroll.populated
        let x = pop.maxX > pop.minX, y = pop.maxY > pop.minY
        let mask: UInt8
        if x || y {
            mask = (x ? POSE_AXIS_X : 0) | (y ? POSE_AXIS_Y : 0)
        } else {
            mask = (axes.contains(.horizontal) ? POSE_AXIS_X : 0)
                | (axes.contains(.vertical) || !axes.contains(.horizontal) ? POSE_AXIS_Y : 0)
        }
        func span(_ start: Float, _ end: Float, _ at: Float, _ size: Float, _ origin: Float)
            -> (low: Float, high: Float, from: Float, to: Float) {
            let base = origin - at
            if end <= start {
                return (start, end, (base + start - 64) * scale, (base + start + size + 64) * scale)
            }
            let extra = max(size * POSE_MAX_CAPTURE_OVERSCAN_VP, POSE_MIN_CAPTURE_OVERSCAN_PT)
            let lo = max(start, at - extra)
            let hi = max(lo, min(end, at + size + extra))
            return (lo, hi, (base + min(lo, at)) * scale, (base + max(hi, at + size)) * scale)
        }
        let h = span(pop.minX, pop.maxX, offset.x, bounds.w, bounds.x)
        let v = span(pop.minY, pop.maxY, offset.y, bounds.h, bounds.y)
        return (PopulatedRange(minX: h.low, maxX: h.high, minY: v.low, maxY: v.high),
                SIMD4(h.from, v.from, h.to, v.to), mask)
    }

    /// Capture a bounded overscan interval instead of relying on the window's
    /// normal viewport clip. Never claim arbitrary unseen rows after overflow.
    func retainedCullRect(_ instanceCount: Int) -> SIMD4<Float>? {
        guard let bridge = presentBridge, let cap = bridge.openCapture, cap.childrenActive else { return nil }
        if cap.spec.scroll != nil, cap.earlyFallback == nil,
           instanceCount - cap.instStart > POSE_MAX_RETAINED_INSTANCES {
            bridge.openCapture?.budgetExceeded = true
            return cap.outerClipPx
        }
        return cap.cullRectPx
    }

    func noteUnpaintedRetained(_ rect: SIMD4<Float>, clip: SIMD4<Float>) {
        guard let bridge = presentBridge, bridge.openCapture?.childrenActive == true,
              bridge.openCapture?.earlyFallback == nil else { return }
        bridge.openCapture?.noteUnpaintedPx(intersectInstanceClip(rect, outerClipPx: clip))
    }

    func noteRetainedTextBand(_ rect: MotionRect, clip: SIMD4<Float>, lower: Float, upper: Float,
                              waiting: Bool) {
        guard let cap = presentBridge?.openCapture, cap.spec.scroll != nil, cap.childrenActive else { return }
        let px = PresentRect(rect).edges * cap.dpiScale
        if waiting {
            // Unshaped paragraph bands cannot be certified by the advertised
            // content height, even if their virtual row is already mounted.
            presentBridge?.openCapture?.hasPoseBlockingDescendants = true
            let top = cap.baseBounds.y * cap.dpiScale
            let bottom = cap.baseBounds.bottom * cap.dpiScale
            noteUnpaintedRetained([px.x, px.y, px.z, min(px.w, top)], clip: clip)
            noteUnpaintedRetained([px.x, max(px.y, bottom), px.z, px.w], clip: clip)
        } else {
            if px.y < lower { noteUnpaintedRetained([px.x, px.y, px.z, lower], clip: clip) }
            if px.w > upper { noteUnpaintedRetained([px.x, upper, px.z, px.w], clip: clip) }
        }
    }

    func retainedCoverage(_ cap: OpenRetainedCapture, instances: some Collection<RenderInstance>) -> PaintedCoverage {
        var left = Float.infinity, top = Float.infinity, right = -Float.infinity, bottom = -Float.infinity
        var provenance = ClipProvenance.provenFixedRect
        for draw in instances where draw.primitiveKind != .layerEnd {
            if !cap.childrenActive && draw.fade != .zero { provenance = .ambiguousOuterClip }
            let rect = draw.rect / cap.dpiScale
            let x = rect.x - cap.baseBounds.x + cap.bakedScrollOffset.x
            let y = rect.y - cap.baseBounds.y + cap.bakedScrollOffset.y
            guard x.isFinite, y.isFinite, rect.z.isFinite, rect.w.isFinite else { continue }
            left = min(left, x)
            top = min(top, y)
            right = max(right, x + rect.z)
            bottom = max(bottom, y + rect.w)
        }
        let bounds = right >= left && bottom >= top ? PresentRect.fromEdges(left, top, right, bottom) : .zero
        var interval = cap.provenInterval
        if cap.spec.scroll == nil {
            interval = PopulatedRange(minX: bounds.x, maxX: bounds.right, minY: bounds.y, maxY: bounds.bottom)
        }
        var blocked = cap.hasPoseBlockingDescendants || cap.budgetExceeded
        var culled = cap.culledAny
        if let root = mountedNode(cap.rootNode), cap.spec.scroll != nil {
            for (path, list) in virtualLists where list.scrollPath == root.path {
                guard let index = nodeByPath[path] else { blocked = true; continue }
                let range = list.lastMountedRange
                guard !range.isEmpty, range.upperBound <= list.lastKeys.count else { blocked = true; continue }
                let prefix = list.computeOffsets(estimated: flatNodes[index].el.effectiveVirtualEstimate).prefix
                let origin = Double(list.top) + Double(list.padTop)
                let minOffset = Float(origin + prefix.wide(range.lowerBound))
                let maxOffset = Float(origin + list.rowEndWide(range.upperBound, prefix: prefix))
                if list.axis.horizontal {
                    if range.lowerBound > 0 { interval.minX = max(interval.minX, minOffset); culled = true }
                    if range.upperBound < list.lastKeys.count { interval.maxX = min(interval.maxX, maxOffset); culled = true }
                } else {
                    if range.lowerBound > 0 { interval.minY = max(interval.minY, minOffset); culled = true }
                    if range.upperBound < list.lastKeys.count { interval.maxY = min(interval.maxY, maxOffset); culled = true }
                }
                if list.isRebased { blocked = true }
            }
        }
        let boundsY = viewportThresholdBounds(cap.nodeIndex)
        if boundsY == nil { blocked = true }
        return PaintedCoverage(
            paintedInterval: interval, paintedBounds: bounds, culledAny: culled, enclosingLayerDepth: cap.layerDepth,
            hasInnerLayersOrEffects: sliceHasLayersOrEffects(instances), hasPoseBlockingDescendants: blocked,
            clipProvenance: provenance, scrollAxesMask: cap.scrollAxesMask, fixedViewportBox: cap.fixedViewportBox,
            thresholdBounds: boundsY ?? .unconstrained
        )
    }
}
