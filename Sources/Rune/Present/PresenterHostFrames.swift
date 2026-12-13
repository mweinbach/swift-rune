import RuneMotion

extension PresentBridge {
    public var latestFrame: PresentedFrame? { executor.latestFrame }
    public var stats: PresentCadenceStats { executor.stats }
    public var hasFenceBackpressure: Bool { executor.hasFenceBackpressure }
    public func frameStatus(_ id: FrameId) -> FrameStatus? { executor.frameStatus(id) }
    public func frameTiming(_ id: FrameId) -> PresenterFrameTiming? { executor.frameTiming(id) }
    public func drainReleasedFences() -> [ResourceFence] { executor.drainReleasedFences() }
    public func drainReleasedFencesBatch(_ limit: Int) -> [ResourceFence] { executor.drainReleasedFencesBatch(limit) }
    public func drainFeedback() -> [PresenterFeedback] {
        var result = localFeedback
        localFeedback = []
        result.append(contentsOf: executor.drainFeedback())
        return result
    }

    public func extendWaitingDrawables(_ out: inout [UInt64]) {
        for pending in pendingPresent {
            if let seq = pending.drawableSeq, !out.contains(seq) { out.append(seq) }
        }
    }

    public func clearPendingConfirmations() { pendingPresent.removeAll(keepingCapacity: true) }

    public func noteHostFrameEncoded(frameSeq: UInt64?, drawableSeq: UInt64?, presentsAt: Double?) {
        guard let id = lastCompositedFrameId else { return }
        noteHostFrameEncodedForId(id, frameSeq: frameSeq, drawableSeq: drawableSeq, presentsAt: presentsAt)
    }

    /// Several host drawables may use the same presentation snapshot. Stamp
    /// its target once and retain all independent completion tokens.
    public func noteHostFrameEncodedForId(_ id: FrameId, frameSeq: UInt64?, drawableSeq: UInt64?, presentsAt: Double?) {
        if let target = presentsAt, lastTargetStampedFrameId != id,
           setFrameTargetPresent(id, targetPresentS: secsForInstant(target)) {
            lastTargetStampedFrameId = id
        }
        guard frameSeq != nil || drawableSeq != nil else { return }
        if pendingPresent.count >= 64 { pendingPresent.removeFirst() }
        pendingPresent.append(PendingHostFrame(frameSeq: frameSeq, drawableSeq: drawableSeq, presentFrameId: id))
    }

    @discardableResult
    public func recordFrameEncoded(_ frameId: FrameId, encoded: FrameEncoded) -> Bool {
        guard let target = encoded.presentsAt else { return false }
        return setFrameTargetPresent(frameId, targetPresentS: secsForInstant(target))
    }

    @discardableResult
    public func recordFramePresented(_ frameId: FrameId, presented: FramePresented) -> Bool {
        guard let time = presented.presentedAt else { return false }
        return confirmPresented(frameId, actualPresentS: secsForInstant(time))
    }

    @discardableResult
    public func recordFramePresentedBySeq(_ presented: FramePresented) -> Bool {
        guard let index = pendingPresent.firstIndex(where: { $0.frameSeq == presented.seq }) else { return false }
        return recordFramePresented(pendingPresent.remove(at: index).presentFrameId, presented: presented)
    }

    @discardableResult
    public func applyDrawableOutcome(_ drawableSeq: UInt64, outcome: PresentedOutcome) -> Bool {
        guard let index = pendingPresent.firstIndex(where: { $0.drawableSeq == drawableSeq }) else { return false }
        let id = pendingPresent.remove(at: index).presentFrameId
        switch outcome {
        case let .presented(.some(actual)):
            return confirmPresented(id, actualPresentS: secsForInstant(actual))
        case .presented(nil):
            retireGpuFrame(id)
            return false
        case .discarded:
            guard !pendingPresent.contains(where: { $0.presentFrameId == id }), frameStatus(id) != .confirmed
            else { return false }
            return markDiscarded(id)
        }
    }

    @discardableResult
    public func setFrameTargetPresent(_ id: FrameId, targetPresentS: Double) -> Bool {
        executor.updateTarget(id, time: targetPresentS)
    }

    @discardableResult
    public func confirmPresented(_ id: FrameId, actualPresentS: Double) -> Bool {
        executor.settle(id, actual: actualPresentS)
    }

    @discardableResult
    public func markDiscarded(_ id: FrameId) -> Bool { executor.settle(id, actual: nil) }
    public func retireGpuFrame(_ id: FrameId) { executor.retire(id) }

    public func selectFrameForQuery(_ query: HitQuery) throws(HitRejectReason)
        -> (frame: PresentedFrame, trust: HitTimestampTrust, targets: SelectedTargets) {
        try executor.selectFrameForQuery(query)
    }

    public func isOccludedByOverlay(_ id: RetainedLayerId, point: Vec2) -> Bool {
        contentFor(id)?.isOccludedAt(point) == true
    }

    public func hitTestPresented(_ query: HitQuery) -> HitOutcome {
        if case .capturedMove = query.kind { return executor.hitTest(query) }
        do {
            let (frame, trust, targets) = try selectFrameForQuery(query)
            let strict = query.staleness == .rejectStaleTargets
            if strict, let (id, expected) = query.expectedTarget { try targets.checkTarget(id, expected: expected) }
            for entry in frame.hitOrder {
                guard entry.clippedRect.contains(query.point),
                      !isOccludedByOverlay(entry.layer, point: query.point) else { continue }
                if strict {
                    try targets.checkLayer(entry.layer, expected: entry.layerGeneration)
                    try targets.checkTarget(entry.target, expected: entry.targetGeneration)
                }
                let local = Vec2(query.point.x - entry.localOrigin.x, query.point.y - entry.localOrigin.y)
                return .hit(HitResult(
                    target: entry.target, targetGeneration: entry.targetGeneration, layer: entry.layer,
                    layerGeneration: entry.layerGeneration, frameId: frame.frameId, sceneGen: frame.sceneGen,
                    surfaceGen: frame.surfaceGen, deviceGen: frame.deviceGen, dpiScale: frame.dpiScale,
                    windowPoint: query.point, localPoint: local, trust: trust
                ))
            }
            return .miss(frameId: frame.frameId, trust: trust)
        } catch { return .rejected(error) }
    }

    public func contentFor(_ id: RetainedLayerId) -> RetainedLayerContent? { contents.first { $0.layerId == id } }

    public func contentForNode(_ node: NodeId) -> RetainedLayerContent? {
        contents.first { content in
            content.rootNode == node || content.targets.contains { $0.nodeId == node }
                || content.wheelTargets.contains { $0.0 == node } || content.helpTargets.contains { $0.0 == node }
        }
    }

    public func presentedContentPose(_ content: RetainedLayerContent, eventTimeS: Double)
        -> (contentDelta: Vec2, rootTranslation: Vec2, clip: SIMD4<Float>)? {
        let query = HitQuery.hover(.zero, eventTimeS: eventTimeS)
        guard let frame = (try? selectFrameForQuery(query).frame) ?? latestFrame,
              let sample = frame.layer(content.layerId) else { return nil }
        let offset = sample.snappedScrollOffset, origin = content.baseScrollOffset
        let translation = sample.snappedTranslation
        let delta = Vec2(translation.x - (offset.x - origin.x), translation.y - (offset.y - origin.y))
        let base = sample.populatedScroll == nil ? sample.clipRect : sample.visibleBounds
        let clip = sample.isVisible ? base?.intersect(frame.viewport)?.edges ?? .zero : .zero
        return (delta, translation, clip)
    }

    public func presentedNodeOffset(_ id: NodeId, eventTimeS: Double) -> Vec2? {
        guard let content = contentForNode(id), let pose = presentedContentPose(content, eventTimeS: eventTimeS)
        else { return nil }
        return content.rootNode == id && content.paintedCoverage.fixedViewportBox
            ? pose.rootTranslation : pose.contentDelta
    }

    public func fallbackPoseFor(_ spec: RetainedLayerSpec) -> FallbackPose {
        let base = prevContent(spec.id)?.baseScrollOffset ?? spec.scroll?.initialOffset ?? .zero
        if let sample = latestFrame?.layer(spec.id) {
            let delta = Vec2(sample.snappedScrollOffset.x - base.x, sample.snappedScrollOffset.y - base.y)
            return FallbackPose(translation: sample.snappedTranslation, opacity: sample.opacity,
                                scrollDelta: delta, forceIsolated: spec.forceIsolated || sample.compositing != .direct,
                                hasActiveMotion: sample.hasActiveMotion)
        }
        return FallbackPose(translation: spec.translation, opacity: spec.opacity,
                            scrollDelta: lastFallbackPoses[spec.id]?.scrollDelta ?? .zero,
                            forceIsolated: spec.forceIsolated || spec.opacity < 1 - 1e-4)
    }

    public func prevContent(_ id: RetainedLayerId) -> RetainedLayerContent? {
        contentFor(id) ?? previousContents[id]
    }

    public func allocContentKey() -> LayerContentKey {
        defer { nextContentKey = nextContentKey.next() }
        return nextContentKey
    }

    public func targetGenerationFor(_ id: TargetId) -> TargetGeneration {
        if let existing = targetGens[id] { return existing }
        targetGens[id] = targetGenFloor
        return targetGenFloor
    }

    func bumpTargetGeneration(_ id: TargetId) {
        targetGens[id] = max(1, targetGenerationFor(id).next())
    }

    @discardableResult
    func layerGenerationFor(_ id: RetainedLayerId, bump: Bool) -> TargetGeneration {
        var next = layerGens[id] ?? layerGenFloor
        if bump { next = max(1, next.next()) }
        layerGens[id] = next
        return next
    }

    public var genTableLens: (layers: Int, targets: Int) { (layerGens.count, targetGens.count) }

    /// Leave a monotonically increasing generation floor when dropping retired
    /// keys so reusing the same ID cannot validate a stale hit.
    func pruneRetiredGenerations(force: Bool) {
        func prune<K>(_ table: inout [K: TargetGeneration], floor: inout TargetGeneration,
                      minimum: Int, live: (K) -> Bool) {
            var removed: [K] = []
            for (key, generation) in table where !live(key) {
                floor = max(floor, TargetGeneration(presentAdding(generation.rawValue)))
                removed.append(key)
            }
            for key in removed { table.removeValue(forKey: key) }
            if table.capacity > max(table.count, minimum) * 4 { table = table.filter { _ in true } }
        }
        if force || layerGens.count > committed.count + lastFallbackPoses.count + 512 {
            prune(&layerGens, floor: &layerGenFloor, minimum: 16) { committed[$0] != nil || lastFallbackPoses[$0] != nil }
        }
        let count = committed.values.reduce(0) { $0 + $1.hitRegions.count }
        if force || targetGens.count > count + 4_096 {
            var live = Set<TargetId>()
            live.reserveCapacity(count)
            for value in committed.values { for region in value.hitRegions { live.insert(region.target) } }
            for content in contents { for binding in content.targets { live.insert(binding.target) } }
            prune(&targetGens, floor: &targetGenFloor, minimum: 64, live: live.contains)
        }
    }
}
