import RuneMotion

public enum PoseFastPathState: Sendable, Equatable {
    case full
    case armed(ArmedPoseLayer)
    case posePending(armed: ArmedPoseLayer, plan: PosePlan, targetScrollOffset: Vec2, targetTranslation: Vec2)
    case reconcile(authoritativeOffset: Vec2, residualDelta: Vec2, reason: PoseRejectReason)

    public var armed: ArmedPoseLayer? {
        if case let .armed(layer) = self { return layer }
        return nil
    }

    public var armedOrPending: ArmedPoseLayer? {
        if case let .posePending(layer, _, _, _) = self { return layer }
        return armed
    }

    public var pendingPlan: PosePlan? {
        if case let .posePending(_, plan, _, _) = self { return plan }
        return nil
    }
}

public enum PoseFastPathEvent: Sendable, Equatable {
    case arm(ArmedPoseLayer)
    case beginPose(PoseFrameInput)
    case submitSucceeded(encodedFrameId: FrameId)
    case submitSucceededWithStats(encodedFrameId: FrameId, submit: PoseSubmit)
    case submitFailed(encodedFrameId: FrameId, reason: PoseRejectReason)
    case invalidate(reason: PoseRejectReason, authoritativeOffset: Vec2?, residualDelta: Vec2)
    case committedFull
}

public enum PoseFastPathEffect: Sendable, Equatable {
    case none
    case drawPose(PosePlan)
    case retireEncodedPose(encodedFrameId: FrameId, releaseGpu: Bool)
    case releaseGpuBindings
    case requestFullCommit(authoritativeOffset: Vec2?, residualDelta: Vec2, reason: PoseRejectReason)
}

/// Convert edges to a bounded scissor only when integer pixel clipping is exact.
public func outerClipToIntegerScissor(_ outerClipPx: SIMD4<Float>, targetSize: SIMD2<UInt32>)
    throws(PoseRejectReason) -> SIMD4<UInt32> {
    guard targetSize.x > 0, targetSize.y > 0 else { throw .emptyOrClippedOut }
    var clamped = outerClipPx
    for i in 0..<4 {
        guard clamped[i].isFinite else { throw .emptyOrClippedOut }
        clamped[i] = min(Float(targetSize[i % 2]), max(0, clamped[i]))
    }
    guard clamped.z > clamped.x, clamped.w > clamped.y else { throw .emptyOrClippedOut }
    var edges = SIMD4<UInt32>.zero
    for i in 0..<4 {
        let edge = clamped[i].rounded()
        guard abs(clamped[i] - edge) <= 1e-2 else { throw .fractionalOuterClip }
        edges[i] = min(targetSize[i % 2], UInt32(clamping: UInt64(edge)))
    }
    guard edges.z > edges.x, edges.w > edges.y else { throw .emptyOrClippedOut }
    return SIMD4(edges.x, edges.y, edges.z - edges.x, edges.w - edges.y)
}

public func computePoseProjectionFromBase(_ sample: LayerSample, baseScrollOffset: Vec2,
                                          dpiScale: Float) -> SIMD4<Float> {
    let offset = sampleTranslationPx(sample, baseScrollOffset: baseScrollOffset, dpiScale: dpiScale)
    return SIMD4(offset.x == 0 ? 0 : -offset.x, offset.y == 0 ? 0 : -offset.y, 0, 0)
}

public func computePoseProjection(_ sample: LayerSample, content: RetainedLayerContent,
                                  dpiScale: Float) -> SIMD4<Float> {
    computePoseProjectionFromBase(sample, baseScrollOffset: content.baseScrollOffset, dpiScale: dpiScale)
}

private extension ArmedPoseLayer {
    func chromeQuads(at offset: Float) throws(PoseRejectReason) -> [PoseChromeQuad] {
        guard let scrollChrome else { return [] }
        return try scrollChrome.buildPoseQuads(prefixEnd: prefixEnd, retainedLen: retainedLen,
                                                totalInstances: totalInstances, sampleScrollY: offset).quads
    }

    func plan(_ input: PoseFrameInput) throws(PoseRejectReason) -> PosePlan {
        let sample = input.sample
        guard sample.id == layerId, sample.generation == layerGeneration,
              sample.contentId == contentKey.rawValue, input.sceneGen >= sceneGen,
              input.surfaceGen == surfaceGen, input.deviceGen == deviceGen else { throw .generationMismatch }
        guard input.viewport == viewport, presentScale(input.dpiScale).bitPattern == dpiScale.bitPattern
        else { throw .viewportOrDpiChanged }
        guard input.atlasEpoch == atlasEpoch, input.bindingEpoch == bindingEpoch else { throw .atlasOrBindingChanged }
        guard sample.compositing == .direct else { throw .nonDirectCompositing }
        guard sample.isVisible else { throw .emptyOrClippedOut }
        if paintedCoverage.fixedViewportBox && sample.snappedTranslation != .zero { throw .nonDirectCompositing }
        try paintedCoverage.validateDirectPose(instanceCount: Int(retainedLen))
        if let populated = sample.populatedScroll {
            let size = sample.localBounds.size
            guard populated.containsOffset(sample.snappedScrollOffset, viewport: size),
                  paintedCoverage.coversScrollOffset(sample.snappedScrollOffset, viewport: size)
            else { throw .outsidePaintedCoverage }
        }
        guard paintedCoverage.thresholdBounds.admits(Double(sample.scrollOffset.y))
        else { throw .outsidePaintedCoverage }
        try validateVirtualSample(input)
        guard let outer = sampleOuterClipPx(sample, viewport: input.viewport, dpiScale: input.dpiScale)
        else { throw .emptyOrClippedOut }
        let scissor = try outerClipToIntegerScissor(outer, targetSize: input.targetSizePx)
        let chrome = try chromeQuads(at: sample.scrollOffset.y)
        let projection = computePoseProjectionFromBase(sample, baseScrollOffset: baseScrollOffset, dpiScale: dpiScale)
        return PosePlan(encodedFrameId: input.frameId, layerId: layerId, contentKey: contentKey,
                        prefixEnd: prefixEnd, retainedStart: prefixEnd,
                        retainedEnd: presentAdding(prefixEnd, retainedLen), totalInstances: totalInstances,
                        projection: projection, scissorPx: scissor, chrome: chrome)
    }

    func inferredSubmit(for plan: PosePlan) -> PoseSubmit {
        guard let chrome = scrollChrome, let quad = plan.chromeQuads().first else { return .projectionOnly }
        let previous = chrome.evaluate(chrome.logicalScrollYForSample(lastScrollOffset.y))?.thumbInstance
        let unchanged = previous.map { presentInstanceEqual($0, quad.instance) } ?? false
        return .withChromeQuads(wroteProjection: true, chromeQuadsWritten: unchanged ? 0 : 1)
    }
}

/// Re-arm only after the exact encoded frame succeeds. A stale completion
/// retires the outstanding frame and releases its bindings without publishing it.
@discardableResult
public func stepPoseFastPath(_ state: inout PoseFastPathState, event: PoseFastPathEvent,
                             telemetry: inout PoseTelemetry) -> PoseFastPathEffect {
    func settle(_ id: FrameId, _ submit: PoseSubmit?) -> PoseFastPathEffect {
        guard case let .posePending(original, plan, offset, translation) = state else { return .none }
        guard id == plan.encodedFrameId else {
            telemetry.recordRejected(.submitFailed)
            state = .full
            return .retireEncodedPose(encodedFrameId: plan.encodedFrameId, releaseGpu: true)
        }
        var armed = original
        armed.lastFrameId = id
        armed.lastScrollOffset = offset
        armed.lastTranslation = translation
        state = .armed(armed)
        telemetry.recordAdmittedSubmit(submit ?? original.inferredSubmit(for: plan), hasChrome: armed.scrollChrome != nil)
        return .none
    }
    switch event {
    case let .arm(armed):
        do {
            try armed.paintedCoverage.validateDirectPose(instanceCount: Int(armed.retainedLen))
            _ = try armed.chromeQuads(at: armed.lastScrollOffset.y)
            state = .armed(armed)
            return .none
        } catch {
            telemetry.recordRejected(error)
            state = .full
            return .releaseGpuBindings
        }

    case let .beginPose(input):
        if let pending = state.pendingPlan {
            telemetry.recordRejected(.submitFailed)
            state = .full
            return .retireEncodedPose(encodedFrameId: pending.encodedFrameId, releaseGpu: true)
        }
        guard let armed = state.armed else {
            telemetry.recordRejected(.noArmedLayer)
            return .requestFullCommit(authoritativeOffset: nil, residualDelta: .zero, reason: .noArmedLayer)
        }
        do {
            let plan = try armed.plan(input)
            state = .posePending(armed: armed, plan: plan, targetScrollOffset: input.sample.scrollOffset,
                                 targetTranslation: input.sample.snappedTranslation)
            return .drawPose(plan)
        } catch {
            telemetry.recordRejected(error)
            let offset = error == .outsidePaintedCoverage ? input.sample.snappedScrollOffset : nil
            state = offset.map { .reconcile(authoritativeOffset: $0, residualDelta: .zero, reason: error) } ?? .full
            return .requestFullCommit(authoritativeOffset: offset, residualDelta: .zero, reason: error)
        }

    case let .submitSucceeded(id):
        return settle(id, nil)

    case let .submitSucceededWithStats(id, submit):
        return settle(id, submit)

    case let .submitFailed(id, reason):
        telemetry.recordRejected(reason)
        let retire = state.pendingPlan?.encodedFrameId ?? id
        state = .full
        return .retireEncodedPose(encodedFrameId: retire, releaseGpu: true)

    case let .invalidate(reason, authoritativeOffset, residualDelta):
        telemetry.recordRejected(reason)
        let pending = state.pendingPlan
        state = authoritativeOffset.map {
            .reconcile(authoritativeOffset: $0, residualDelta: residualDelta, reason: reason)
        } ?? .full
        if let pending { return .retireEncodedPose(encodedFrameId: pending.encodedFrameId, releaseGpu: true) }
        return .releaseGpuBindings

    case .committedFull:
        state = .full
        return .none
    }
}
