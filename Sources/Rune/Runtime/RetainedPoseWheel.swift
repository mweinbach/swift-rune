import RuneMotion

extension Runtime {
    /// A direct wheel sample already changed the runtime's authoritative
    /// offset. Mirror only the difference still missing from the presenter.
    /// Returning false leaves all ordinary scroll paths intact.
    @discardableResult
    internal func routeWheelToRetainedPose(_ viewportId: NodeId, newOffset: Vec2, residualDelta: Vec2,
                                            moved: Bool) -> Bool {
        do {
            _ = try routeWheelToRetainedPoseChecked(viewportId, newOffset: newOffset,
                                                    residualDelta: residualDelta, moved: moved)
            return true
        } catch { return false }
    }

    /// Return the exact delta sent so a failed wheel sample can be undone.
    func routeWheelToRetainedPoseChecked(_ viewportId: NodeId, newOffset: Vec2, residualDelta: Vec2,
                                         moved: Bool) throws(PoseRejectReason) -> Vec2 {
        guard let bridge = presentBridge, bridge.hasActiveLayers else { throw .noArmedLayer }
        bridge.recordPoseWheelFrame()
        guard let armed = bridge.armedPoseLayer else {
            if bridge.contents.count == 1, let content = bridge.contents.first,
               content.rootNode == viewportId, viewportAllowsLazyPoseArm(viewportId, newOffset: newOffset, content: content) {
                bridge.requestLazyPoseArm()
            }
            bridge.recordPoseRejection(.noArmedLayer)
            throw .noArmedLayer
        }

        func invalidate(_ reason: PoseRejectReason, authoritative: Bool = true) -> PoseRejectReason {
            if reason == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
            else { bridge.clearLazyPoseArm() }
            _ = bridge.invalidatePose(reason, authoritativeOffset: authoritative ? newOffset : nil,
                                      residualDelta: residualDelta)
            return reason
        }
        guard armed.rootNode == viewportId else { throw invalidate(.scrollChainHandoff) }
        guard let index = nodeIndexById[viewportId], viewportRootObserversClean(index) else {
            throw invalidate(.unsupportedSubtree)
        }
        guard capturedDrawnRectsUnsubscribed else { throw invalidate(.unsupportedSubtree) }
        let offset = preciseScrollOffset(path: flatNodes[index].path)
        do { try verifyArmedVirtualWindowLive(armed, candidateScroll: (offset.x, offset.y)) }
        catch { throw invalidate(error, authoritative: error == .outsidePaintedCoverage) }
        guard armed.paintedCoverage.coversScrollOffset(newOffset, viewport: armed.baseBounds.size) else {
            throw invalidate(.outsidePaintedCoverage)
        }
        var sent: Vec2 = .zero
        if moved {
            // The ordinary host wake calculation takes the same deadline. A
            // pose-only pass skips it, so keep the scroll hold scheduled.
            updateScrollHoldWake(at: nowClock())
            let prev = bridge.latestFrame?.layer(armed.layerId)?.scrollOffset ?? armed.lastScrollOffset
            sent = Vec2(newOffset.x - prev.x, newOffset.y - prev.y)
            _ = bridge.sendProperty(.scrollDelta(id: armed.layerId, delta: sent), nowS: presentClockS)
        }
        bridge.setPendingPoseWheel(true)
        return sent
    }

    internal func noteWheelRejectedForPose(_ reason: PoseRejectReason) {
        guard let bridge = presentBridge, bridge.hasActiveLayers else { return }
        bridge.recordPoseWheelFrame()
        if reason != .outsidePaintedCoverage { bridge.clearLazyPoseArm() }
        _ = bridge.invalidatePose(reason)
    }

    internal func finishRetainedPoseWheelBurst() {
        guard let bridge = presentBridge else { return }
        bridge.setPendingPoseWheel(false)
        if bridge.takePoseBurstHoverRefresh() { hoverHold.hoverDirty = true }
    }

    internal func flushDeferredRetainedScroll(at now: Double) {
        guard let path = retainedScrollDeferred else { return }
        retainedScrollDeferred = nil
        guard nodeByPath[path] != nil else { return }
        if scrollRequiresCommit {
            directScrolledPaths.insert(path)
            requestInstantGeometryCommit()
            dirtyCommit(at: now, external: false, why: scrollCommitWhy)
        } else {
            directScrolledPaths.remove(path)
            updateScrollPositions(at: now)
        }
    }

    func viewportAllowsLazyPoseArm(_ viewportId: NodeId, newOffset: Vec2,
                                            content: RetainedLayerContent) -> Bool {
        guard let index = nodeIndexById[viewportId], viewportRootObserversClean(index) else { return false }
        do {
            if try structuralVirtualListForViewport(index) != nil {
                return coverageAllowsRefillArm(content.paintedCoverage, instanceCount: content.instances.count)
            }
            try content.paintedCoverage.validateDirectPose(instanceCount: content.instances.count)
            return content.paintedCoverage.coversScrollOffset(newOffset, viewport: content.baseBounds.size)
        } catch { return false }
    }

    func viewportRootObserversClean(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        guard el._cold?.virtualRowsSource == nil, el._cold?.virtualItemsSource == nil,
              el.scrollSnapSpec == nil else { return false }
        let handlers = el.handlers
        if hasNonVisibleRowsObserver(el, viewportRoot: true) { return false }
        if let chrome = handlers.scrollChrome,
           chrome.snapshotVerticalNative(now: nowClock()) == nil || scrollChromeAnimating(index) { return false }
        return true
    }
}
