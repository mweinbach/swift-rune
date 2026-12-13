import RuneMotion

private extension PresenterCommittedLayer {
    init(spec: RetainedLayerSpec, content: RetainedLayerContent, generation: TargetGeneration, hitRegions: [HitRegion]) {
        self.init(generation: generation, contentKey: content.key, contentHash: content.contentHash,
                  baseBounds: content.baseBounds, baseClip: content.baseClip,
                  translation: spec.translation, opacity: spec.opacity, forceIsolated: spec.forceIsolated,
                  pinnedForComposition: spec.pinnedForComposition, scroll: spec.scroll,
                  lastScrollImpulseSeq: spec.scrollImpulse?.seq, resourceFences: spec.resourceFences,
                  hitRegions: hitRegions)
    }

    func descriptor(_ id: RetainedLayerId) -> RetainedLayerDesc {
        var layer = RetainedLayerDesc(id: id, generation: generation, localBounds: baseBounds, clipRect: baseClip)
            .withContentId(contentKey.rawValue)
            .withTranslation(translation)
            .withOpacity(opacity)
            .withForceIsolated(forceIsolated)
            .withPinnedForComposition(pinnedForComposition)
            .withHitRegions(hitRegions)
        layer.scroll = scroll
        layer.resourceFences = resourceFences
        return layer
    }
}

extension PresentBridge {
    private typealias Candidate = (spec: RetainedLayerSpec, content: RetainedLayerContent)
    private typealias Rejected = (id: RetainedLayerId, traits: LayerTraits, reason: FallbackReason, duplicate: Bool)

    /// Reconcile captures in paint order. A removed layer's buffers survive one
    /// additional paint so a fallback can preserve its last visible pose.
    @discardableResult
    public func commitCaptures(viewport: PresentRect, dpiScale: Float, nowS: Double) -> PresentedFrame? {
        var eligible: [Candidate] = []
        var rejected: [Rejected] = []
        eligible.reserveCapacity(eligibleCaptureCount)
        lastFallbackPoses.removeAll(keepingCapacity: true)
        for capture in frameCaptures {
            switch capture {
            case let .eligible(spec, content):
                eligible.append((spec, content))
            case let .fallback(id, traits, reason, pose, duplicate):
                if !duplicate { lastFallbackPoses[id] = pose }
                // A supported fallback was drawn directly into the base stream.
                // Drop any previous layer via the ordinary removal path without
                // publishing an unsupported-layer rejection.
                if !traits.isEligible { rejected.append((id, traits, reason, duplicate)) }
            }
        }
        frameCaptures.removeAll(keepingCapacity: true)
        if !eligible.isEmpty { ensureExecutorMode(eligible.contains { $0.spec.preferThreaded }) }

        let scale = presentScale(dpiScale)
        let resized = self.viewport != viewport || self.dpiScale.bitPattern != scale.bitPattern
        self.viewport = viewport
        self.dpiScale = scale

        for old in previousContents.values { capturePool.recycle(old) }
        previousContents.removeAll(keepingCapacity: true)
        let order = eligible.map { $0.spec.id }
        let live = Set(order)
        for old in contents {
            if live.contains(old.layerId) { capturePool.recycle(old) }
            else { previousContents[old.layerId] = old }
        }
        contents.removeAll(keepingCapacity: true)
        contents.reserveCapacity(eligible.count)
        pinnedGlyphPages = eligible.reduce(0) { $0 | $1.content.glyphPagesMask }

        let frame: PresentedFrame?
        if needsSnapshot || executor.state.needsSnapshot {
            frame = commitSnapshot(eligible, rejected, nowS: nowS)
        } else {
            frame = commitPatch(eligible, rejected, order: order, live: live, resized: resized, nowS: nowS)
        }
        committedOrder = order
        builtThisFrame = true
        pruneRetiredGenerations(force: false)
        updateGauge()
        return frame
    }

    private func reportFallback(_ fallback: Rejected) {
        let rejection = FallbackRejection(layer: fallback.id, reason: fallback.reason)
        pushPresenterFeedback(.layerFallback(rejection), into: &localFeedback)
    }

    @discardableResult
    private func retireLayer(_ id: RetainedLayerId, old: PresenterCommittedLayer) -> TargetGeneration {
        for region in old.hitRegions { bumpTargetGeneration(region.target) }
        return layerGenerationFor(id, bump: true)
    }

    private func commitSnapshot(_ eligible: [Candidate], _ rejected: [Rejected], nowS: Double) -> PresentedFrame? {
        var old = committed
        committed = [:]
        committed.reserveCapacity(eligible.count)
        var impulses: [PatchOp] = []
        for (spec, content) in eligible {
            let previous = old.removeValue(forKey: spec.id)
            let generation = previous?.generation ?? layerGenerationFor(spec.id, bump: false)
            let regions = capturePool.hitRegions(for: content.targets)
            committed[spec.id] = PresenterCommittedLayer(spec: spec, content: content, generation: generation,
                                                       hitRegions: regions)
            if let impulse = spec.scrollImpulse, spec.scroll != nil, previous?.lastScrollImpulseSeq != impulse.seq {
                impulses.append(.property(.scrollImpulse(id: spec.id, velocity: impulse.velocity)))
            }
            contents.append(content)
        }
        for (id, old) in old { retireLayer(id, old: old) }
        for fallback in rejected { reportFallback(fallback) }
        let frame = rebuildSnapshot(nowS: nowS)
        guard !impulses.isEmpty else { return frame }
        return submitPatch(impulses, nowS: nowS) ?? frame
    }

    private func commitPatch(_ eligible: [Candidate], _ rejected: [Rejected], order: [RetainedLayerId],
                             live: Set<RetainedLayerId>, resized: Bool, nowS: Double) -> PresentedFrame? {
        var ops: [PatchOp] = []
        if resized { ops.append(.structural(.setViewport(viewport: viewport, dpiScale: dpiScale))) }
        for fallback in rejected {
            guard !fallback.duplicate, let old = committed.removeValue(forKey: fallback.id) else {
                reportFallback(fallback)
                continue
            }
            let generation = retireLayer(fallback.id, old: old)
            // Submitting an unsupported replacement retires the old compositor
            // layer and reports the rejection through the normal feedback path.
            let desc = RetainedLayerDesc(id: fallback.id, generation: generation, localBounds: old.baseBounds,
                                         clipRect: old.baseClip).withTraits(fallback.traits)
            ops.append(.structural(.insert(layer: desc)))
        }
        for id in committed.keys.filter({ !live.contains($0) }) {
            if let old = committed.removeValue(forKey: id) { retireLayer(id, old: old) }
            ops.append(.structural(.remove(id: id)))
        }
        for (index, candidate) in eligible.enumerated() {
            let (spec, content) = candidate
            let id = spec.id
            let previous = committed[id]
            let regions = capturePool.hitRegions(for: content.targets)
            let inserting = previous == nil || (previous?.scroll == nil) != (spec.scroll == nil)
            let generation: TargetGeneration
            if let previous, !inserting, previous.hitRegions == regions {
                generation = previous.generation
            } else {
                generation = layerGenerationFor(id, bump: previous != nil)
            }
            var next = PresenterCommittedLayer(spec: spec, content: content, generation: generation, hitRegions: regions)
            if let previous, !inserting {
                appendChanges(spec: spec, old: previous, next: next, into: &ops)
                next.lastScrollImpulseSeq = previous.lastScrollImpulseSeq
            } else {
                ops.append(.structural(.insert(layer: next.descriptor(id), index: index)))
            }
            if let impulse = spec.scrollImpulse, let scroll = spec.scroll, previous?.lastScrollImpulseSeq != impulse.seq {
                ops.append(.property(.scrollImpulse(id: id, velocity: impulse.velocity, decay: scroll.decay)))
                next.lastScrollImpulseSeq = impulse.seq
            }
            committed[id] = next
            contents.append(content)
        }
        if order.count > 1 && committedOrder != order {
            for (i, id) in order.enumerated() { ops.append(.structural(.reorder(id: id, newIndex: i))) }
        }
        guard !ops.isEmpty else { return sampleOrLatest(nowS) }
        return submitPatch(ops, nowS: nowS, recover: true) ?? latestFrame
    }

    private func appendChanges(spec: RetainedLayerSpec, old: PresenterCommittedLayer,
                               next: PresenterCommittedLayer, into ops: inout [PatchOp]) {
        let id = spec.id
        if old.baseBounds != next.baseBounds {
            ops.append(.structural(.updateBounds(id: id, localBounds: next.baseBounds, clipRect: next.baseClip)))
        } else if old.baseClip != next.baseClip {
            ops.append(.property(.setClip(id: id, clipRect: next.baseClip)))
        }
        if old.contentHash != next.contentHash || old.contentKey != next.contentKey {
            ops.append(.structural(.markContentDirty(id: id, contentId: next.contentKey.rawValue)))
        }
        if old.resourceFences != next.resourceFences {
            ops.append(.structural(.updateResourceFences(id: id, fences: next.resourceFences)))
        }
        if old.hitRegions != next.hitRegions {
            ops.append(.structural(.replaceHitRegions(id: id, generation: next.generation, hitRegions: next.hitRegions)))
        }
        if old.translation.x.bitPattern != next.translation.x.bitPattern ||
            old.translation.y.bitPattern != next.translation.y.bitPattern {
            ops.append(.property(.setTranslation(id: id, target: next.translation, spring: spec.translationSpring)))
        }
        if old.opacity.bitPattern != next.opacity.bitPattern || old.forceIsolated != next.forceIsolated {
            ops.append(.property(.setOpacity(id: id, target: next.opacity, spring: spec.opacitySpring,
                                             forceIsolated: next.forceIsolated)))
        }
        if old.pinnedForComposition != next.pinnedForComposition {
            ops.append(.property(.setPinnedForComposition(id: id, pinned: next.pinnedForComposition)))
        }
        if let scroll = next.scroll, old.scroll?.populated != scroll.populated {
            ops.append(.property(.setPopulatedRange(id: id, populated: scroll.populated)))
        }
    }

    private func rebuildSnapshot(nowS: Double) -> PresentedFrame? {
        sceneGen = sceneGen.next()
        let layers = contents.compactMap { committed[$0.layerId]?.descriptor($0.layerId) }
        let snapshot = SceneSnapshot(sceneGen: sceneGen, surfaceGen: surfaceGen, deviceGen: deviceGen,
                                     nextSeq: nextSeq, viewport: viewport, dpiScale: dpiScale, layers: layers)
        needsSnapshot = false
        do { return try executor.submit(snapshot, at: nowS) }
        catch {
            rebuildExecutor(false)
            needsSnapshot = false
            return try? executor.submit(snapshot, at: nowS)
        }
    }

    private func submitPatch(_ ops: [PatchOp], nowS: Double, recover: Bool = false) -> PresentedFrame? {
        let seq = nextSeq
        nextSeq &+= 1
        sceneGen = sceneGen.next()
        let patch = ScenePatch(seq: seq, sceneGen: sceneGen, surfaceGen: surfaceGen, deviceGen: deviceGen, ops: ops)
        do { return try executor.submit(patch, at: nowS, expected: seq) }
        catch {
            if error == .stopped { rebuildExecutor(false) }
            guard recover || error == .stopped else { return nil }
            return rebuildSnapshot(nowS: nowS)
        }
    }

    @discardableResult
    public func sendProperty(_ update: PropertyUpdate, nowS: Double) -> PresentedFrame? {
        if contents.isEmpty { isManualActive = true }
        return submitPatch([.property(update)], nowS: nowS)
    }

    @discardableResult
    public func applyExternalPatch(_ patch: ScenePatch, nowS: Double) throws(PatchApplyError) -> PresentedFrame? {
        if contents.isEmpty { isManualActive = true }
        let frame = try executor.submit(patch, at: nowS, expected: nextSeq)
        nextSeq = patch.endSeq &+ 1
        sceneGen = patch.sceneGen
        return frame
    }
}
