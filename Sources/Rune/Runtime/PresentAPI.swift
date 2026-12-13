/// Public diagnostics and controls for the lazy retained-layer presenter.
/// Reading an inactive presenter never starts a worker or allocates a bridge.
extension Runtime {
    public func presentHasActiveExecutor() -> Bool { presentBridge != nil }
    public func presentIsThreaded() -> Bool { presentBridge?.isThreaded ?? false }
    public func presentWorkerWakeups() -> UInt64 { presentBridge?.workerWakeups ?? 0 }
    public func presentLatestFrame() -> PresentedFrame? { presentBridge?.latestFrame }
    public func presentFrameStatus(_ id: FrameId) -> FrameStatus? { presentBridge?.frameStatus(id) }
    public func presentFrameTiming(_ id: FrameId) -> PresenterFrameTiming? { presentBridge?.frameTiming(id) }
    public func presentStats() -> PresentCadenceStats? { presentBridge?.stats }
    public func presentLayerContent(_ id: RetainedLayerId) -> RetainedLayerContent? {
        presentBridge?.contentFor(id)
    }

    /// Preserve query rejection metadata even when modal isolation turns a
    /// geometrical hit into a miss.
    public func presentHitTest(_ query: HitQuery) -> HitOutcome {
        guard let bridge = presentBridge else { return .rejected(.noPresentedFrame) }
        let point = query.point
        let blocked = activeModalPath != nil && !modalMemberPaths.contains { path in
            if hitGeometryByPath[path]?.contains(point) == true { return true }
            guard let rect = presentedRectByPath[path] ?? nodeByPath[path].map({ flatNodes[$0].targetRect })
            else { return false }
            return halfOpenContains(rect, point)
        }
        guard blocked || scopedModalBlocksHit(at: point) else { return bridge.hitTestPresented(query) }
        do {
            let match = try bridge.selectFrameForQuery(query)
            return .miss(frameId: match.frame.frameId, trust: match.trust)
        } catch { return .rejected(error) }
    }

    @discardableResult
    public func presentSendProperty(_ update: PropertyUpdate) -> PresentedFrame? {
        let now = presentClockS
        let frame = ensurePresentBridge(false).sendProperty(update, nowS: now)
        syncRetainedPresentForUpload(explicit: true)
        return frame
    }

    @discardableResult
    public func presentApplyPatch(_ patch: ScenePatch) throws(PatchApplyError) -> PresentedFrame? {
        let now = presentClockS
        let frame = try ensurePresentBridge(false).applyExternalPatch(patch, nowS: now)
        syncRetainedPresentForUpload(explicit: true)
        return frame
    }

    @discardableResult
    public func presentSetFrameTargetPresent(_ id: FrameId, targetPresentS: Double) -> Bool {
        presentBridge?.setFrameTargetPresent(id, targetPresentS: targetPresentS) ?? false
    }

    @discardableResult
    public func presentConfirmFrame(_ id: FrameId, actualPresentS: Double) -> Bool {
        presentBridge?.confirmPresented(id, actualPresentS: actualPresentS) ?? false
    }

    @discardableResult
    public func presentMarkDiscarded(_ id: FrameId) -> Bool {
        presentBridge?.markDiscarded(id) ?? false
    }

    @discardableResult
    public func presentRecordFrameEncoded(_ id: FrameId, encoded: FrameEncoded) -> Bool {
        presentBridge?.recordFrameEncoded(id, encoded: encoded) ?? false
    }

    @discardableResult
    public func presentRecordFramePresented(_ id: FrameId, presented: FramePresented) -> Bool {
        presentBridge?.recordFramePresented(id, presented: presented) ?? false
    }

    @discardableResult
    public func presentRecordFramePresentedBySeq(_ presented: FramePresented) -> Bool {
        presentBridge?.recordFramePresentedBySeq(presented) ?? false
    }

    public func presentHasFenceBackpressure() -> Bool { presentBridge?.hasFenceBackpressure ?? false }
    public func presentDrainFeedback() -> [PresenterFeedback] { presentBridge?.drainFeedback() ?? [] }
    public func presentDrainReleasedFences() -> [ResourceFence] { presentBridge?.drainReleasedFences() ?? [] }
    public func presentDrainReleasedFencesBatch(_ limit: Int) -> [ResourceFence] {
        presentBridge?.drainReleasedFencesBatch(max(0, limit)) ?? []
    }

    public func presentPoseTelemetry() -> PoseTelemetry { presentBridge?.poseTelemetry ?? PoseTelemetry() }
    public func presentPoseState() -> PoseFastPathState { presentBridge?.poseState ?? .full }
    public func presentViewCommits() -> UInt64 { perfWatch.meter.viewCommits }

    public func presentArmPoseHeadless(_ targetSizePx: SIMD2<UInt32>) throws(PoseRejectReason) -> PosePlan {
        guard retainedScrollObserversSettled(), capturedDrawnRectsUnsubscribed else { throw .unsupportedSubtree }
        guard let bridge = presentBridge, let frame = bridge.latestFrame else { throw .noArmedLayer }
        let (armed, plan) = try bridge.planArmSingleLayer(frame, targetSizePx: targetSizePx, atlasEpoch: 1, bindingEpoch: 1)
        guard bridge.commitArmedPose(armed) == .none else { throw .unsupportedSubtree }
        return plan
    }

    public func presentStepPoseHeadless(_ targetSizePx: SIMD2<UInt32>) throws(PoseRejectReason) -> PosePlan {
        try canPoseOnlyFrame()
        let plan = try stepRetainedPoseOnly(targetSizePx, atlasEpoch: 1, bindingEpoch: 1)
        presentBridge?.notePoseSubmitSucceeded(plan.encodedFrameId)
        return plan
    }

    public func presentShutdown() {
        abortRetainedHostDraw()
        clearRetainedPaint()
        let bridge = presentBridge
        retainedScrollDeferred = nil
        presentBridge = nil
        bridge?.shutdown()
    }
}
