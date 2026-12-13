import RuneMotion

/// Maps positions from the original contiguous traversal through capture
/// extraction and in-place fallback isolation. Equal slots are resolved by
/// surface order so footage below a retained layer stays below it.
struct RetainedExtraction {
    struct Span {
        var raw: Range<Int>
        var surfaces: Range<Int>
        var base: Range<Int>
        var inset: Int
        var retained = true
    }
    var spans: [Span] = []

    func position(_ raw: Int, surface: Int? = nil) -> Int? {
        var shift = 0
        for span in spans {
            if raw < span.raw.lowerBound { break }
            if let surface {
                if surface < span.surfaces.lowerBound { break }
                if span.surfaces.contains(surface) {
                    return span.base.lowerBound + span.inset + max(0, raw - span.raw.lowerBound)
                }
            }
            if raw < span.raw.upperBound {
                if span.base.isEmpty { return nil }
                return span.base.lowerBound + span.inset + raw - span.raw.lowerBound
            }
            shift += span.base.count - span.raw.count
        }
        return raw + shift
    }
}

extension Runtime {
    private func makeRetainedContent(_ span: RetainedPaintRange, baseIndex: Int, surfaceSlot: Int,
                                     group: RetainedHitGroup, bridge: PresentBridge,
                                     coverage: PaintedCoverage, certificate: VirtualWindowCertificate?,
                                     instances: ArraySlice<RenderInstance>, marks: ArraySlice<UInt32>)
        -> RetainedLayerContent {
        let cap = span.capture
        var draws = bridge.takePooledInstanceArc(instances.count)
        draws.append(contentsOf: instances)
        var tags = bridge.takePooledMarkArc(marks.count)
        tags.append(contentsOf: marks)
        let hash = hashRetainedContent(dpiScale: cap.dpiScale, baseBounds: cap.baseBounds, baseClip: cap.baseClip,
                                       baseScrollOffset: cap.bakedScrollOffset, instances: draws)
        let key: LayerContentKey
        if let previous = bridge.prevContent(cap.spec.id), previous.contentHash == hash,
           previous.marks == tags, instancesBytesEq(previous.instances, draws) {
            key = previous.key
            draws = previous.instances
            tags = previous.marks ?? []
        } else {
            key = bridge.allocContentKey()
        }
        var content = RetainedLayerContent(
            key: key, layerId: cap.spec.id, rootNode: cap.rootNode, baseBounds: cap.baseBounds, baseClip: cap.baseClip,
            baseScrollOffset: cap.bakedScrollOffset, dpiScale: cap.dpiScale, instances: draws, marks: tags,
            zSlot: baseIndex, surfaceSlot: surfaceSlot, hitSlot: cap.hitStart, wheelSlot: cap.wheelStart,
            helpSlot: cap.helpStart, dropSlot: cap.dropStart, overlaySlot: cap.overlayStart,
            overlayOccluders: bridge.takePooledOverlayOccluders(),
            targets: bridge.takePooledTargets(group.entries.count), wheelTargets: bridge.takePooledWheelTargets(1),
            helpTargets: bridge.takePooledHelpTargets(1), overlayLocalRects: bridge.takePooledOverlayLocalRects(1),
            // A partially drawn capture still participates in this frame,
            // but cannot keep its pages pinned against the recovery redraw.
            glyphPagesMask: retainedPaint?.incompleteCaptures.contains(cap.spec.id) == true ? 0 : glyphPagesMask(draws),
            paintedCoverage: coverage, virtualWindow: certificate, contentHash: hash
        )
        fillRetainedTargets(&content, group: group, bridge: bridge)
        return content
    }

    private func appendRetainedFallback(_ span: RetainedPaintRange, pose: FallbackPose,
                                        instances: ArraySlice<RenderInstance>, marks: ArraySlice<UInt32>,
                                        base: inout [RenderInstance], tags: inout [UInt32],
                                        surfaces: inout [SurfaceDraw], materials: inout [MaterialDraw],
                                        hiddenSurfaces: inout Set<Int>, hiddenMaterials: inout Set<Int>) -> Int {
        let cap = span.capture, scale = cap.dpiScale
        let bounds = cap.baseBounds.translated(pose.translation)
        let delta = SIMD2((pose.translation.x - pose.scrollDelta.x) * scale,
                          (pose.translation.y - pose.scrollDelta.y) * scale).rounded(.toNearestOrAwayFromZero)
        let clip = cap.spec.scroll == nil ? cap.outerClipPx :
            intersectInstanceClip((bounds.edges * scale).rounded(.toNearestOrAwayFromZero), outerClipPx: cap.outerClipPx)
        let surfaceIndices = cap.surfaceStart..<span.surfaceEnd
        let materialIndices = cap.materialStart..<span.materialEnd
        guard pose.opacity > 0, clip.z > clip.x, clip.w > clip.y else {
            hiddenSurfaces.formUnion(surfaceIndices)
            hiddenMaterials.formUnion(materialIndices)
            return 0
        }
        let isolate = (pose.forceIsolated || pose.opacity < 1 - 1e-4) && (!instances.isEmpty || !surfaceIndices.isEmpty)
        let mark = marks.first ?? 0
        if isolate {
            let rect = (SIMD4(bounds.x, bounds.y, bounds.w, bounds.h) * scale).rounded(.toNearestOrAwayFromZero)
            base.append(.beginLayer(bounds: rect, clip: clip, spec: LayerSpec(opacity: presentClamp(pose.opacity, 0, 1))))
            tags.append(mark)
        }
        let start = base.count
        let needsClip = appendTranslatedContent(instances, shift: delta, clip: clip, into: &base)
        if needsClip && !isolate {
            let rect = (SIMD4(bounds.x, bounds.y, bounds.w, bounds.h) * scale).rounded(.toNearestOrAwayFromZero)
            base.insert(.beginLayer(bounds: rect, clip: clip), at: start)
            tags.append(mark)
        }
        tags.append(contentsOf: marks)
        for i in surfaceIndices {
            surfaces[i].rect += SIMD4(delta.x, delta.y, 0, 0)
            let moved = surfaces[i].clip + SIMD4(delta.x, delta.y, delta.x, delta.y)
            surfaces[i].clip = intersectInstanceClip(moved, outerClipPx: clip)
        }
        for i in materialIndices {
            materials[i].rect = materials[i].rect.offsetBy(Vec2(delta.x / scale, delta.y / scale))
            materials[i].opacity *= pose.opacity
        }
        if delta != .zero {
            let slots = (base.count - instances.count)..<base.count
            for i in cap.shaderStart..<span.shaderEnd {
                let hint = slots.lowerBound + Int(paintElementShaders[i].layerInstance) - instances.startIndex
                paintElementShaders[i].translate(dx: delta.x, dy: delta.y, in: &base, subtree: slots, hint: hint)
            }
        }
        if isolate || needsClip {
            base.append(.endLayer())
            tags.append(mark)
        }
        return isolate || needsClip ? 1 : 0
    }

    /// Keep the base stream independent from the immutable retained capture
    /// arrays. Deferring extraction until now preserves native glyph and image
    /// fixes, exact layer boundaries and the existing paint cache.
    internal func finishRetainedPaint(instances: inout [RenderInstance], marks: inout [UInt32],
                                      surfaces: inout [SurfaceDraw], materials: inout [MaterialDraw],
                                      elided: inout [(index: Int, node: UInt64, signature: UInt64)],
                                      elements: [PaintedElement], geometry: FrameGeometry<HitGeometry>,
                                      drawn: FrameGeometry<MotionRect>, links: [String: [TextLinkBox]]) -> PresentedFrame? {
        guard let bridge = presentBridge else { return nil }
        let time = presentClockS
        guard let paint = retainedPaint, !paint.pending.isEmpty else {
            if bridge.isManualActive && bridge.contents.isEmpty { return bridge.sampleOrLatest(time) }
            let frame = bridge.commitCaptures(viewport: presentViewport, dpiScale: pixelScale, nowS: time)
            bridge.clearBaseStream()
            if retainedPaint?.keepGestureArm == true { bridge.requestSameGestureRearm() }
            _ = bridge.takeBuiltThisFrame()
            return frame
        }

        var base: [RenderInstance] = [], tags: [UInt32] = []
        var cursor = 0
        var extraction = RetainedExtraction()
        var hiddenSurfaces = Set<Int>(), hiddenMaterials = Set<Int>()
        if marks.count < instances.count { marks.append(contentsOf: repeatElement(0, count: instances.count - marks.count)) }
        func appendBase(until end: Int) {
            guard end > cursor else { return }
            base.append(contentsOf: instances[cursor..<end])
            tags.append(contentsOf: marks[cursor..<end])
            cursor = end
        }

        for span in paint.pending {
            let cap = span.capture
            let start = min(max(cursor, cap.instStart), instances.count)
            let end = min(max(start, span.instEnd), instances.count)
            appendBase(until: start)
            let range = start..<end
            let begin = base.count
            let traits = retainedLateTraits(span, instances: instances[range])
            var fallback: FallbackPose?
            var coverage: PaintedCoverage?
            var certificate: VirtualWindowCertificate?
            if traits.isEligible {
                var measured = retainedCoverage(cap, instances: instances[range])
                certificate = buildVirtualWindowCertificate(cap, coverage: &measured)
                // Check before copying any buffers or translating hit targets.
                // A late blocker leaves the raw draws in the base stream with
                // the same outer clip as an ordinary runtime-painted viewport.
                if cap.fixedViewportBox, cap.spec.scrollImpulse == nil,
                   !bridge.fallbackPoseFor(cap.spec).hasActiveMotion,
                   measured.hasPoseBlockingDescendants || measured.hasInnerLayersOrEffects ||
                   measured.enclosingLayerDepth > 0 || measured.clipProvenance != .provenFixedRect ||
                   retainedScrollChromeNeedsRetry(cap, bridge: bridge, instances: instances, geometry: geometry) {
                    noteRetainedPassthrough(cap.nodeIndex, bridge: bridge)
                    fallback = FallbackPose()
                } else {
                    coverage = measured
                }
            } else {
                fallback = bridge.fallbackPoseFor(cap.spec)
            }
            let group = prepareRetainedHits(span, painted: elements, geometry: geometry, links: links, fallback: fallback)
            paint.hitGroups.append(group)
            var inset = 0
            if let pose = fallback {
                let reason = traits.firstUnsupported ?? .stickyOverlap
                inset = appendRetainedFallback(span, pose: pose, instances: instances[range], marks: marks[range],
                                               base: &base, tags: &tags, surfaces: &surfaces, materials: &materials,
                                               hiddenSurfaces: &hiddenSurfaces, hiddenMaterials: &hiddenMaterials)
                bridge.frameCaptures.append(.fallback(id: cap.spec.id, traits: traits, reason: reason,
                                                      pose: pose, duplicateId: cap.duplicateId))
            } else if let coverage {
                let content = makeRetainedContent(span, baseIndex: begin, surfaceSlot: cap.surfaceStart - hiddenSurfaces.count,
                                                  group: group, bridge: bridge, coverage: coverage, certificate: certificate,
                                                  instances: instances[range], marks: marks[range])
                captureRetainedDrawnRects(cap, drawn: drawn)
                bridge.frameCaptures.append(.eligible(spec: cap.spec, content: content))
                for entry in group.entries { paint.keptLayerByNode[entry.id] = content.key }
            }
            extraction.spans.append(.init(raw: range, surfaces: cap.surfaceStart..<span.surfaceEnd,
                                          base: begin..<base.count, inset: inset, retained: fallback == nil))
            cursor = end
        }
        appendBase(until: instances.count)
        paint.pending.removeAll(keepingCapacity: true)
        for i in surfaces.indices where !hiddenSurfaces.contains(i) {
            let before = Int(clamping: surfaces[i].beforeInstance)
            surfaces[i].beforeInstance = UInt32(clamping: extraction.position(before, surface: i) ?? base.count)
        }
        if !hiddenSurfaces.isEmpty { surfaces = surfaces.indices.compactMap { hiddenSurfaces.contains($0) ? nil : surfaces[$0] } }
        if !hiddenMaterials.isEmpty { materials = materials.indices.compactMap { hiddenMaterials.contains($0) ? nil : materials[$0] } }
        elided = elided.compactMap { item in
            guard let slot = extraction.position(item.index) else { return nil }
            return (slot, item.node, item.signature)
        }
        paint.baseElidedSlots = elided.map { UInt32(clamping: $0.index) }
        instances = base
        marks = tags
        populateRetainedOccluders(bridge, paint: paint, painted: elements, geometry: geometry)
        certifyRetainedScrollChrome(bridge, extraction: extraction, base: instances, geometry: geometry)
        var sampled = bridge.commitCaptures(viewport: presentViewport, dpiScale: pixelScale, nowS: time)
        _ = bridge.takeBuiltThisFrame()
        if !bridge.contents.isEmpty, var frame = sampled {
            syncViewportScrollOffsetsAfterCommit(bridge, frame: &frame, nowS: time)
            bridge.saveBaseAndComposite(
                frame, instances: &instances, marks: &marks, overlayHits: &retainedOverlayHits, trackMarks: true,
                surfaceOffsets: surfaces.map(\.beforeInstance),
                shaderOffsets: paintElementShaders.compactMap { extraction.position(Int(clamping: $0.layerInstance)).map(UInt32.init) },
                maskOffsets: (paintLayerFilters.layerMasks.map(\.layerInstance) +
                              paintLayerFilters.layerDropShadows.map(\.layerInstance)).compactMap {
                    extraction.position(Int(clamping: $0)).map(UInt32.init)
                }
            )
            applyCompositeShifts(bridge, surfaces: &surfaces, elided: &elided)
            sampled = frame
        } else {
            bridge.clearBaseStream()
            if paint.keepGestureArm { bridge.requestSameGestureRearm() }
        }
        cyclePaint.applyRetainedExtraction(extraction, shifts: bridge.shifts)
        dotPaint.applyRetainedExtraction(extraction, bridge: bridge)
        if let state = versionedShapeState, state.recording {
            state.remap(extraction, shifts: bridge.shifts)
        }
        for i in dotPaint.slots.indices {
            guard let base = extraction.position(dotPaint.slots[i].first) else {
                cyclePaint.markRetainedConflict()
                continue
            }
            dotPaint.slots[i].first = Int(clamping: bridge.shifts.offsetFor(UInt32(clamping: base)))
        }
        return sampled
    }

    private func applyCompositeShifts(_ bridge: PresentBridge, surfaces: inout [SurfaceDraw],
                                      elided: inout [(index: Int, node: UInt64, signature: UInt64)]) {
        for i in surfaces.indices where bridge.baseSurfaceOffsets.indices.contains(i) {
            surfaces[i].beforeInstance = bridge.shifts.surfaceOffsetFor(i, baseBefore: bridge.baseSurfaceOffsets[i])
        }
        if let slots = retainedPaint?.baseElidedSlots {
            for i in elided.indices where slots.indices.contains(i) {
                elided[i].index = Int(clamping: bridge.shifts.offsetFor(slots[i]))
            }
        }
    }

    @discardableResult
    internal func recomposeRetainedFrame(_ bridge: PresentBridge, frame: PresentedFrame) -> Bool {
        guard frame.viewport == presentViewport, frame.dpiScale == presentScale(pixelScale),
              var output = retainedFrame.take() else { return false }
        // The instance property invalidates upload receipts on mutation.
        // Separate its exclusive access from the parallel marks buffer.
        var tags: [UInt32] = []
        swap(&tags, &output.marks)
        let fingerprint = bridge.shifts.fingerprint
        let changed = bridge.recompositeFromBase(frame, instances: &output.instances, marks: &tags,
                                                 overlayHits: &retainedOverlayHits, trackMarks: true)
        swap(&tags, &output.marks)
        guard changed else {
            retainedFrame = output
            return false
        }
        applyCompositeShifts(bridge, surfaces: &output.surfaces, elided: &output.elidedLayers)
        cyclePaint.recomposited(shifted: fingerprint != bridge.shifts.fingerprint)
        output.elementShaders = ElementShaderDraw.remap(output.elementShaders, to: output.instances)
        output.filters.remap(to: output.instances)
        output.refreshStickyMarkerHashes()
        surfaces = output.surfaces
        retainedFrame = output
        projectRetainedHitGeometry(frame)
        return true
    }
}
