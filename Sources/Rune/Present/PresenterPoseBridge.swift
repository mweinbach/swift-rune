import RuneMotion

extension PresentBridge {
    public var armedPoseLayer: ArmedPoseLayer? { poseState.armed }
    public var pendingPosePlan: PosePlan? { poseState.pendingPlan }
    public var alreadyAttemptedArmForCurrentRev: Bool { baseStreamRev == 0 || lastArmAttemptedRev == baseStreamRev }
    public var wantsLazyPoseArm: Bool { (lazyPoseArm?.remaining ?? 0) > 0 }
    public var canTakePoseOnlyFrame: Bool {
        armedPoseLayer != nil && hasBaseStream && contents.count == POSE_MAX_ARMED_LAYERS
            && (pendingPoseWheel || hasUncompositedFrame || isAnimating)
    }
    public var needsInputChromeSync: Bool {
        chromePoseDirty || poseState.armedOrPending?.scrollChrome != nil
    }

    public func requestLazyPoseArm() { lazyPoseArm = (POSE_MAX_REARM_COMMITS, baseStreamRev) }
    public func requestSameGestureRearm() { requestLazyPoseArm() }
    public func clearLazyPoseArm() { lazyPoseArm = nil }

    func noteRearmCommitAdvanced() {
        guard let arm = lazyPoseArm, baseStreamRev != arm.requestedAtRev &+ 1 else { return }
        lazyPoseArm = arm.remaining > 1 ? (arm.remaining - 1, arm.requestedAtRev) : nil
    }

    public func markArmAttemptedForCurrentRev() {
        lastArmAttemptedRev = baseStreamRev
        clearLazyPoseArm()
    }
    public func noteArmDeferredForCurrentRev() { lastArmAttemptedRev = baseStreamRev }
    public func takePoseBurstHoverRefresh() -> Bool {
        defer { poseBurstNeedsHoverRefresh = false }
        return poseBurstNeedsHoverRefresh
    }
    public func recordPoseWheelFrame() { poseTelemetry.recordWheelFrame() }
    public func recordPoseRejection(_ reason: PoseRejectReason) { poseTelemetry.recordRejected(reason) }
    public func hasPendingPoseWheel() -> Bool { pendingPoseWheel }
    public func setPendingPoseWheel(_ pending: Bool) { pendingPoseWheel = pending }

    /// Validate retained geometry against the exact stream that will be bound.
    /// Planning is pure. Commit only after the renderer has accepted the plan.
    public func planArmSingleLayer(_ frame: PresentedFrame, targetSizePx: SIMD2<UInt32>,
                                   atlasEpoch: UInt64, bindingEpoch: UInt64) throws(PoseRejectReason)
        -> (armed: ArmedPoseLayer, plan: PosePlan) {
        guard let content = contents.first, let sample = frame.layers.first else {
            throw lastFallbackPoses.isEmpty ? .noArmedLayer : .unsupportedSubtree
        }
        guard contents.count <= POSE_MAX_ARMED_LAYERS, frame.layers.count <= POSE_MAX_ARMED_LAYERS
        else { throw .multipleRetainedLayers }
        guard sample.id == content.layerId else { throw .generationMismatch }
        guard sample.compositing == .direct else { throw .nonDirectCompositing }
        guard sample.isVisible else { throw .emptyOrClippedOut }
        let coverage = content.paintedCoverage
        if coverage.fixedViewportBox && sample.snappedTranslation != .zero { throw .nonDirectCompositing }
        try coverage.validateDirectPose(instanceCount: content.instances.count)
        let size = sample.localBounds.size
        if sample.populatedScroll != nil && !coverage.coversScrollOffset(sample.snappedScrollOffset, viewport: size) {
            throw .outsidePaintedCoverage
        }
        guard coverage.thresholdBounds.admits(Double(sample.scrollOffset.y)) else { throw .outsidePaintedCoverage }
        if let certificate = content.virtualWindow {
            guard certificate.validateStatic(rootNode: content.rootNode, viewport: frame.viewport, dpiScale: frame.dpiScale)
            else { throw .generationMismatch }
            guard certificate.admits(raw: sample.scrollOffset, snapped: sample.snappedScrollOffset,
                                     viewport: size) else { throw .outsidePaintedCoverage }
        }
        guard let outer = sampleOuterClipPx(sample, viewport: frame.viewport, dpiScale: frame.dpiScale)
        else { throw .emptyOrClippedOut }
        let scissor = try outerClipToIntegerScissor(outer, targetSize: targetSizePx)
        guard let prefix = UInt32(exactly: min(content.zSlot, baseInstances.count)),
              let retained = UInt32(exactly: content.instances.count),
              let total = UInt32(exactly: baseInstances.count + content.instances.count) else {
            throw .resourceBudgetExceeded
        }
        var quads: [PoseChromeQuad] = []
        if let chrome = content.scrollChrome {
            if let slot = chrome.baseThumbSlot {
                guard baseInstances.indices.contains(Int(slot)), let template = chrome.thumbTemplate,
                      presentInstanceEqual(template, baseInstances[Int(slot)]) else { throw .unsupportedSubtree }
            }
            quads = try chrome.buildPoseQuads(prefixEnd: prefix, retainedLen: retained, totalInstances: total,
                                              sampleScrollY: sample.scrollOffset.y).quads
        }
        let armed = ArmedPoseLayer(
            layerId: content.layerId, layerGeneration: sample.generation, rootNode: content.rootNode,
            contentKey: content.key, sceneGen: frame.sceneGen, surfaceGen: frame.surfaceGen, deviceGen: frame.deviceGen,
            viewport: frame.viewport, dpiScale: presentScale(frame.dpiScale), baseBounds: content.baseBounds,
            prefixEnd: prefix, retainedLen: retained, totalInstances: total, baseScrollOffset: content.baseScrollOffset,
            paintedCoverage: coverage, virtualWindow: content.virtualWindow, scrollChrome: content.scrollChrome,
            atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch, lastFrameId: frame.frameId,
            lastScrollOffset: sample.scrollOffset, lastTranslation: sample.snappedTranslation
        )
        let plan = PosePlan(
            encodedFrameId: frame.frameId, layerId: content.layerId, contentKey: content.key, prefixEnd: prefix,
            retainedStart: prefix, retainedEnd: presentAdding(prefix, retained), totalInstances: total,
            projection: computePoseProjection(sample, content: content, dpiScale: frame.dpiScale),
            scissorPx: scissor, chrome: quads
        )
        return (armed, plan)
    }

    @discardableResult
    public func commitArmedPose(_ armed: ArmedPoseLayer) -> PoseFastPathEffect {
        pendingPoseWheel = false
        clearLazyPoseArm()
        return stepPoseFastPath(&poseState, event: .arm(armed), telemetry: &poseTelemetry)
    }

    public func tryBeginPoseFrame(nowS: Double, viewport: PresentRect, dpiScale: Float, targetSizePx: SIMD2<UInt32>,
                                  atlasEpoch: UInt64, bindingEpoch: UInt64,
                                  overlayHits: inout [SIMD4<Float>]) throws(PoseRejectReason) -> PosePlan {
        pendingPoseWheel = false
        func reject(_ reason: PoseRejectReason) -> PoseRejectReason {
            invalidatePose(reason)
            return reason
        }
        guard contents.count == POSE_MAX_ARMED_LAYERS, hasBaseStream else {
            throw reject(contents.isEmpty ? .noArmedLayer : .multipleRetainedLayers)
        }
        guard let frame = sampleOrLatest(nowS) else { throw reject(.noArmedLayer) }
        guard frame.layers.count == POSE_MAX_ARMED_LAYERS else {
            throw reject(frame.layers.isEmpty ? .emptyOrClippedOut : .multipleRetainedLayers)
        }
        let input = PoseFrameInput(frameId: frame.frameId, sceneGen: frame.sceneGen, surfaceGen: frame.surfaceGen,
                                   deviceGen: frame.deviceGen, viewport: viewport, dpiScale: presentScale(dpiScale),
                                   targetSizePx: targetSizePx, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch,
                                   sample: frame.layers[0])
        switch stepPoseFastPath(&poseState, event: .beginPose(input), telemetry: &poseTelemetry) {
        case let .drawPose(plan):
            poseBurstNeedsHoverRefresh = true
            if contents[0].scrollChrome != nil { chromePoseDirty = true }
            if !contents[0].overlayLocalRects.isEmpty {
                splicePresentedOverlayHits(baseOverlayHits, frame: frame, contents: contents, outOverlayHits: &overlayHits)
            }
            return plan
        case let .requestFullCommit(_, _, reason):
            if reason == .outsidePaintedCoverage { requestSameGestureRearm() }
            throw reason
        case let .retireEncodedPose(id, _):
            retireRejectedPose(id)
            throw .submitFailed
        case .none, .releaseGpuBindings:
            throw .noArmedLayer
        }
    }

    public func notePoseSubmitSucceeded(_ encodedFrameId: FrameId) {
        finishSubmit(.submitSucceeded(encodedFrameId: encodedFrameId), id: encodedFrameId)
    }

    public func notePoseSubmitSucceededWithStats(_ encodedFrameId: FrameId, stats: PoseSubmit) {
        finishSubmit(.submitSucceededWithStats(encodedFrameId: encodedFrameId, submit: stats), id: encodedFrameId)
    }

    private func finishSubmit(_ event: PoseFastPathEvent, id: FrameId) {
        switch stepPoseFastPath(&poseState, event: event, telemetry: &poseTelemetry) {
        case .none: lastCompositedFrameId = id
        case let .retireEncodedPose(stale, _): retireRejectedPose(stale)
        default: break
        }
    }

    private func retireRejectedPose(_ frameId: FrameId) {
        markDiscarded(frameId)
        retireGpuFrame(frameId)
    }

    public func notePoseSubmitFailed(_ encodedFrameId: FrameId, reason: PoseRejectReason) {
        let event = PoseFastPathEvent.submitFailed(encodedFrameId: encodedFrameId, reason: reason)
        let effect = stepPoseFastPath(&poseState, event: event, telemetry: &poseTelemetry)
        if case let .retireEncodedPose(stale, _) = effect { retireRejectedPose(stale) }
        else { retireRejectedPose(encodedFrameId) }
    }

    @discardableResult
    public func invalidatePose(_ reason: PoseRejectReason, authoritativeOffset: Vec2? = nil,
                               residualDelta: Vec2 = .zero) -> PoseFastPathEffect {
        pendingPoseWheel = false
        let event = PoseFastPathEvent.invalidate(reason: reason, authoritativeOffset: authoritativeOffset,
                                                 residualDelta: residualDelta)
        let effect = stepPoseFastPath(&poseState, event: event, telemetry: &poseTelemetry)
        if case let .retireEncodedPose(stale, _) = effect { retireRejectedPose(stale) }
        return effect
    }

    func resetPoseToFullQuiet() {
        pendingPoseWheel = false
        poseBurstNeedsHoverRefresh = false
        lastAppliedChrome = nil
        if let plan = pendingPosePlan { retireRejectedPose(plan.encodedFrameId) }
        stepPoseFastPath(&poseState, event: .committedFull, telemetry: &poseTelemetry)
    }

    private func chromeForFrame(_ frame: PresentedFrame) -> (NodeId, ArmedScrollChrome, EvaluatedScrollChrome)? {
        guard contents.count == POSE_MAX_ARMED_LAYERS, let content = contents.first,
              let chrome = content.scrollChrome, let sample = frame.layer(content.layerId),
              let evaluated = chrome.evaluate(chrome.logicalScrollYForSample(sample.scrollOffset.y)) else { return nil }
        return (content.rootNode, chrome, evaluated)
    }

    public func evaluatePresentedChromeAt(_ eventTimeS: Double) -> (NodeId, ArmedScrollChrome, EvaluatedScrollChrome)? {
        guard let selected = try? selectFrameForQuery(.hover(.zero, eventTimeS: eventTimeS)) else { return nil }
        return chromeForFrame(selected.frame)
    }

    private func syncChrome(root: NodeId, chrome: ArmedScrollChrome, evaluated: EvaluatedScrollChrome) -> Bool {
        let bits = evaluated.logicalScrollY.bitPattern
        if let previous = lastAppliedChrome, previous.node == root, previous.bits == bits { return false }
        var oldY = chrome.armLogicalScrollY
        if let previous = lastAppliedChrome, previous.node == root { oldY = Float(bitPattern: previous.bits) }
        if let slot = chrome.baseThumbSlot, let instance = evaluated.thumbInstance,
           baseInstances.indices.contains(Int(slot)) {
            baseInstances[Int(slot)] = instance
        }
        if chrome.spec.thumbOnly && !contents.isEmpty {
            let previous = chrome.evaluate(oldY).flatMap(ArmedScrollChrome.pressPresentRect)
            let next = ArmedScrollChrome.pressPresentRect(evaluated)
            if let previous, let i = contents[0].overlayOccluders.firstIndex(of: previous) {
                if let next { contents[0].overlayOccluders[i] = next }
                else { contents[0].overlayOccluders.remove(at: i) }
            } else if let next, !contents[0].overlayOccluders.contains(next) {
                contents[0].overlayOccluders.append(next)
            }
        }
        lastAppliedChrome = (root, bits)
        return true
    }

    public func syncInputChromeAt(_ eventTimeS: Double) -> (NodeId, ArmedScrollChrome, EvaluatedScrollChrome)? {
        guard let (node, chrome, eval) = evaluatePresentedChromeAt(eventTimeS),
              syncChrome(root: node, chrome: chrome, evaluated: eval) else { return nil }
        return (node, chrome, eval)
    }

    public func applyPoseChromeForFrame(_ frameId: FrameId) -> (NodeId, ArmedScrollChrome, EvaluatedScrollChrome, Bool)? {
        guard let frame = latestFrame, frame.frameId == frameId || !frame.isDiscarded,
              let (node, chrome, eval) = chromeForFrame(frame) else { return nil }
        return (node, chrome, eval, syncChrome(root: node, chrome: chrome, evaluated: eval))
    }
}
