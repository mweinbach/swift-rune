import RuneMotion

/// A notched wheel targets an offset, but the one that must fit the paint
/// certificate is the next sample. The target may be several windows away.
struct RetainedWheelSample {
    var path: String
    var curve: WheelEase
    var before: SIMD2<Double>
    var after: SIMD2<Double>
    var clock: Double
    var elapsed: Double
    var pins: Bool

    var lands: Bool { pins || curve.isDone }
    var moved: Bool { abs(after.y - before.y) > 1e-6 }
}

extension Runtime {
    var wheelEasePoseActive: Bool {
        guard let armed = presentBridge?.poseState.armedOrPending,
              let index = nodeIndexById[armed.rootNode] else { return false }
        return wheelCurvesY[flatNodes[index].path] != nil
    }

    @discardableResult
    func routeWheelNotchToRetainedPose(_ id: NodeId, path: String, moved: Bool) -> Bool {
        guard let bridge = presentBridge, bridge.hasActiveLayers else { return false }
        let position = preciseScrollOffset(path: path)
        let current = Vec2(Float(position.x), Float(position.y))
        guard let armed = bridge.armedPoseLayer else {
            let aim = Vec2(current.x, Float(wheelTargetY64(for: path)))
            if bridge.contents.count == 1, let content = bridge.contents.first, content.rootNode == id,
               viewportAllowsLazyPoseArm(id, newOffset: current, content: content)
                || viewportAllowsLazyPoseArm(id, newOffset: aim, content: content) {
                bridge.requestLazyPoseArm()
            }
            bridge.recordPoseWheelFrame()
            bridge.recordPoseRejection(.noArmedLayer)
            return false
        }

        func reject(_ reason: PoseRejectReason, authoritative: Bool = true) -> Bool {
            bridge.recordPoseWheelFrame()
            if reason == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
            else { bridge.clearLazyPoseArm() }
            bridge.invalidatePose(reason, authoritativeOffset: authoritative ? current : nil)
            return false
        }
        guard armed.rootNode == id else { return reject(.scrollChainHandoff) }
        do { try verifyArmedVirtualWindowLive(armed, candidateScroll: (position.x, position.y)) }
        catch { return reject(error, authoritative: error == .outsidePaintedCoverage) }
        guard let index = nodeIndexById[id], viewportRootObserversClean(index),
              capturedDrawnRectsUnsubscribed else { return reject(.unsupportedSubtree) }
        if moved {
            updateScrollHoldWake(at: nowClock())
            if wheelCurvesY[path] != nil {
                isAnimating = true
                animSources |= AnimSource.scroll
            }
        }
        return true
    }

    /// Do not consume time, handlers, animation state or input during a gate
    /// probe. A failed probe has to leave a normal frame exactly one step.
    func previewRetainedWheel(_ armed: ArmedPoseLayer, elapsed: Double?)
        throws(PoseRejectReason) -> RetainedWheelSample {
        guard wheelGlides, !settled, cxSettings.viewTimeScale > 0,
              animSources & ~AnimSource.scroll == 0, rewindRecorder == nil, !dragEdge.running,
              !hasActiveSelectableEdgeScroll, slice2State.autoscroll.active == nil,
              slice2State.touchScroll == nil, scrollRequestsState.isEmpty, scrollGlidingPaths.isEmpty,
              !scrollStore.isAnimating, wheelCurvesX.isEmpty, wheelCurvesY.count == 1
        else { throw .unrelatedDirtyOrCommit }
        guard let index = nodeIndexById[armed.rootNode] else { throw .generationMismatch }
        let node = flatNodes[index], path = node.path
        guard var curve = wheelCurvesY[path] else { throw .unrelatedDirtyOrCommit }
        let position = preciseScrollOffset(path: path)
        let extent = preciseScrollMax(path: path)
        guard !node.isHidden, !subtreeExiting(index), viewportRootObserversClean(index),
              scrollNudges[path]?.due() == nil, slice2State.scrollHeldByPath[path] != true,
              (slice2State.scrollSlacks[path]?.height ?? 0) == 0, slice2State.scrollSlacks[path]?.moving != true,
              slice2State.scrollModes[path]?.hand.laid == nil,
              (slice2State.scrollHorizontalVelocities[path] ?? 0) == 0,
              position.x.isFinite, position.y.isFinite, extent.x.isFinite, extent.y.isFinite,
              position.x >= 0, position.x <= extent.x, position.y >= 0, position.y <= extent.y
        else { throw .unsupportedSubtree }
        for (other, mode) in slice2State.scrollModes where other != path {
            switch mode {
            case .rest, .pinned: break
            default: throw .unrelatedDirtyOrCommit
            }
        }
        guard scrollNudges.values.allSatisfy({ $0.due() == nil }),
              slice2State.scrollHorizontalVelocities.values.allSatisfy({ $0 == 0 }),
              slice2State.scrollSlacks.values.allSatisfy({ $0.height == 0 })
        else { throw .unrelatedDirtyOrCommit }

        let wallNow = elapsed == nil ? wallClock() : nil
        let gap = elapsed ?? wallNow.map { max(1e-6, $0 - currentTime) } ?? FrameClock.resumeStep
        guard gap.isFinite, gap >= 0 else { throw .unrelatedDirtyOrCommit }
        let step = min(gap, curve.fresh ? FrameClock.resumeStep : FrameClock.maxGap)
        let dt = Double(Float(step * Double(cxSettings.viewTimeScale)))
        guard dt.isFinite, dt >= 0 else { throw .unrelatedDirtyOrCommit }
        let follows = node.el.layout.stickBottom && curve.toEnd
        var next = position
        next.y = curve.sampledOffset(from: position.y, limit: extent.y, scale: Double(inputScale()),
                                     followsBottom: follows, dt: dt, catchUp: false)
        try verifyArmedVirtualWindowLive(armed, candidateScroll: (next.x, next.y))
        guard armed.paintedCoverage.coversScrollOffset(Vec2(Float(next.x), Float(next.y)),
                                                       viewport: armed.baseBounds.size)
        else { throw .outsidePaintedCoverage }
        let clock = wallNow.map { max($0, currentTime) } ?? currentTime + step
        return RetainedWheelSample(path: path, curve: curve, before: position, after: next,
                                   clock: clock, elapsed: dt, pins: follows && next.y == extent.y)
    }

    /// Stage only the two values used by the presenter. Commit the curve and
    /// hand deadline after the frame is accepted. If binding validation fails
    /// reverse exactly the delta the presenter received, which may differ from
    /// the runtime's residual after a fractional sample.
    func stepRetainedWheel(_ armed: ArmedPoseLayer, bridge: PresentBridge, elapsed: Double?,
                           size: SIMD2<UInt32>, atlasEpoch: UInt64, bindingEpoch: UInt64)
        throws(PoseRejectReason) -> PosePlan {
        let sample: RetainedWheelSample
        do { sample = try previewRetainedWheel(armed, elapsed: elapsed) }
        catch {
            bridge.recordPoseWheelFrame()
            if error == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
            else { bridge.clearLazyPoseArm() }
            bridge.invalidatePose(error)
            throw error
        }
        let oldClock = currentTime
        currentTime = sample.clock
        storePreciseScrollOffset(sample.after, path: sample.path)
        let offset = Vec2(Float(sample.after.x), Float(sample.after.y))
        let delta = Vec2(0, Float(sample.after.y - sample.before.y))
        let sent: Vec2
        do {
            sent = try routeWheelToRetainedPoseChecked(armed.rootNode, newOffset: offset,
                                                       residualDelta: delta, moved: sample.moved)
        } catch {
            currentTime = oldClock
            storePreciseScrollOffset(sample.before, path: sample.path)
            updateScrollHoldWake(at: nowClock())
            throw error
        }
        let plan: PosePlan
        do {
            plan = try commitRetainedPose(size, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch)
        } catch {
            currentTime = oldClock
            storePreciseScrollOffset(sample.before, path: sample.path)
            updateScrollHoldWake(at: nowClock())
            if sent != .zero {
                _ = bridge.sendProperty(.scrollDelta(id: armed.layerId, delta: Vec2(-sent.x, -sent.y)),
                                        nowS: presentClockS)
            }
            if error == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
            else { bridge.clearLazyPoseArm() }
            throw error
        }
        if sample.lands {
            wheelCurvesY.removeValue(forKey: sample.path)
            if sample.pins { wasPinnedToBottom.insert(sample.path) }
            animSources &= ~AnimSource.scroll
            isAnimating = animSources != 0 || bridge.isAnimating
        } else {
            wheelCurvesY[sample.path] = sample.curve
            animSources |= AnimSource.scroll
            isAnimating = true
        }
        if sample.moved { markScrollMovedByHand(path: sample.path, trackHover: false) }
        if sample.elapsed > 0 && (sample.moved || !sample.lands) {
            armHandScroll(path: sample.path, at: sample.clock, fromFrame: true)
        }
        retainedScrollDeferred = sample.path
        steppedScrollClock(at: cxSettings.scaledTime(at: sample.clock))
        return plan
    }
}
