import RuneMotion

extension Runtime {
    /// Only an already-claimed, single-finger scroll may bypass the view
    /// pass. The physical button stays held after its press is cancelled.
    func touchPanViewport(finger id: UInt64? = nil) -> NodeId? {
        guard let finger = slice2State.touchFinger,
              id == nil || id == finger.id,
              case let .oneFinger(active, _) = sync2921.touchMultiPhase,
              active == finger.id, sync2921.activeTouches.count == 1,
              case let .pan(scroll, horizontal) = finger.mode,
              case let .dragging(dragged, _, axis) = slice2State.touchScroll,
              dragged == scroll, axis == horizontal,
              heldContacts.isEmpty, pendingTouches.isEmpty, touchCaptures.isEmpty,
              !gestureBridge.hasTouch, !gestureBridge.hasMouse, sync2921.activeEdgeDrag == nil,
              pressedPath == nil, pressedTint == nil, !secondaryPointerHeld, !hasActivePointerDrag,
              activeDragOut == nil, appDragState.isIdle, !selectionState.isDraggingSelection,
              !hasNonemptySelection(), !hasPendingInput else { return nil }
        return scroll
    }

    /// Touch offsets include rubber-banding. Only a finite, in-bounds
    /// viewport may reuse the same painted coverage as a wheel scroll.
    func routeTouchScrollToRetainedPose(_ id: NodeId, path: String, index: Int,
                                        previous: SIMD2<Double>) -> Bool {
        guard hasActiveRetainedLayers else { return false }
        let position = preciseScrollOffset(path: path)
        let delta = position - previous
        let movedX = abs(delta.x) > 1e-6
        if movedX && scrollFlow(at: index) != .ltr {
            noteWheelRejectedForPose(.unsupportedSubtree)
            return false
        }
        guard touchOffsetIsCovered(path: path, position: position) else {
            noteWheelRejectedForPose(.outsidePaintedCoverage)
            return false
        }
        return routeWheelToRetainedPose(id, newOffset: Vec2(Float(position.x), Float(position.y)),
                                        residualDelta: Vec2(Float(delta.x), Float(delta.y)),
                                        moved: movedX || abs(delta.y) > 1e-6)
    }

    private func touchOffsetIsCovered(path: String, position: SIMD2<Double>) -> Bool {
        let extent = preciseScrollMax(path: path)
        return position.x.isFinite && position.y.isFinite && extent.x.isFinite && extent.y.isFinite &&
            position.x >= 0 && position.x <= extent.x && position.y >= 0 && position.y <= extent.y
    }

    func requestLazyPoseArmForTouchCoast(_ id: NodeId, path: String, horizontal: Bool) {
        guard !trackpadStopsDead, cxSettings.viewTimeScale > 0, let bridge = presentBridge,
              bridge.hasActiveLayers, bridge.contents.count == 1, let content = bridge.contents.first,
              content.rootNode == id, let index = nodeIndexById[id],
              !horizontal || scrollFlow(at: index) == .ltr else { return }
        let position = preciseScrollOffset(path: path)
        guard touchOffsetIsCovered(path: path, position: position),
              viewportAllowsLazyPoseArm(id, newOffset: Vec2(Float(position.x), Float(position.y)),
                                        content: content) else { return }
        bridge.requestLazyPoseArm()
    }
}

extension Runtime {
    var touchCoastAnimating: Bool {
        slice2State.touchScroll?.coasting == true && isAnimating
    }

    /// Swift retains the scroll animation bit while a finger owns its
    /// viewport. It is safe to skip that tick only if the finger or coast
    /// is the sole source of scrolling.
    func soleTouchScroll(_ viewport: NodeId, horizontal: Bool) -> Bool {
        guard let index = nodeIndexById[viewport], !flatNodes[index].isHidden, !subtreeExiting(index),
              viewportRootObserversClean(index), !dragEdge.running, !hasActiveSelectableEdgeScroll,
              slice2State.autoscroll.active == nil, !keyboardInsetAnimating(),
              scrollRequestsState.isEmpty, scrollGlidingPaths.isEmpty, !scrollStore.isAnimating,
              !hasActiveWheelGlides, !pixelSnapGlides.isEasing,
              scrollNudges.values.allSatisfy({ $0.due() == nil }),
              slice2State.scrollSlacks.values.allSatisfy({ $0.height == 0 }),
              !horizontal || scrollFlow(at: index) == .ltr else { return false }
        let path = flatNodes[index].path
        for (name, mode) in slice2State.scrollModes {
            if name == path && !horizontal { continue }
            switch mode {
            case .rest: break
            case .pinned where name != path: break
            default: return false
            }
        }
        for (name, velocity) in slice2State.scrollHorizontalVelocities
            where (name != path || !horizontal) && velocity != 0 { return false }
        return true
    }

    internal func touchVelocity(_ path: String, horizontal: Bool) -> Float {
        if horizontal { return slice2State.scrollHorizontalVelocities[path] ?? 0 }
        return slice2State.scrollModes[path]?.coast() ?? 0
    }

    func canPoseTouchCoast(_ armed: ArmedPoseLayer) -> Bool {
        guard case let .coasting(id, horizontal) = slice2State.touchScroll, id == armed.rootNode,
              !trackpadStopsDead, cxSettings.viewTimeScale > 0, animSources == AnimSource.scroll,
              rewindRecorder == nil, soleTouchScroll(id, horizontal: horizontal),
              let index = nodeIndexById[id] else { return false }
        let path = flatNodes[index].path
        let position = preciseScrollOffset(path: path)
        let speed = touchVelocity(path, horizontal: horizontal)
        guard touchOffsetIsCovered(path: path, position: position), speed.isFinite, !slice2State.touchCoastOrigin.stopped(speed) else { return false }
        return armed.paintedCoverage.coversScrollOffset(Vec2(Float(position.x), Float(position.y)),
                                                       viewport: armed.baseBounds.size)
    }

    /// Advance one decaying fling against the armed layer. Keep the motion
    /// mode, hand deadline and tick clock unchanged until the plan succeeds.
    /// A rejected pose must leave a full frame exactly one step to perform.
    func stepRetainedPoseWithCoast(at now: Double, size: SIMD2<UInt32>, atlasEpoch: UInt64,
                                   bindingEpoch: UInt64) throws(PoseRejectReason) -> PosePlan {
        guard let bridge = presentBridge else { throw .noArmedLayer }
        if !bridge.hasPendingPoseWheel() && hasActiveWheelGlides {
            return try stepRetainedPoseOnly(size, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch,
                                            elapsed: now - currentTime)
        }
        if bridge.canTakePoseOnlyFrame {
            if touchCoastAnimating { throw .unrelatedDirtyOrCommit }
            return try stepRetainedPoseOnly(size, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch)
        }
        guard bridge.hasBaseStream, bridge.contents.count == 1, let armed = bridge.armedPoseLayer,
              case let .coasting(id, horizontal) = slice2State.touchScroll, canPoseTouchCoast(armed),
              let index = nodeIndexById[id] else { throw .noArmedLayer }
        let elapsed = now - currentTime
        guard elapsed.isFinite, elapsed >= 0 else { throw .unrelatedDirtyOrCommit }
        let dt = Float(min(FrameClock.maxGap, elapsed) * Double(cxSettings.viewTimeScale))
        guard dt.isFinite, dt >= 0 else { throw .unrelatedDirtyOrCommit }
        let path = flatNodes[index].path
        let previous = preciseScrollOffset(path: path)
        var position = previous
        let axis = horizontal ? 0 : 1
        let next = Slice2ScrollConstants.coast(previous[axis], velocity: touchVelocity(path, horizontal: horizontal), dt: dt)
        position[axis] = next.offset
        guard next.velocity.isFinite, touchOffsetIsCovered(path: path, position: position) else {
            throw .outsidePaintedCoverage
        }
        guard !slice2State.touchCoastOrigin.stopped(next.velocity) else { throw .unrelatedDirtyOrCommit }
        let delta = position - previous
        let residual = Vec2(Float(delta.x), Float(delta.y))
        let moved = abs(delta[axis]) > 1e-6
        let offset = Vec2(Float(position.x), Float(position.y))
        let oldTime = currentTime
        currentTime = now
        storePreciseScrollOffset(position, path: path)
        guard routeWheelToRetainedPose(id, newOffset: offset, residualDelta: residual, moved: moved) else {
            currentTime = oldTime
            storePreciseScrollOffset(previous, path: path)
            throw .outsidePaintedCoverage
        }
        let plan: PosePlan
        do {
            plan = try stepRetainedPoseOnly(size, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch)
        } catch {
            currentTime = oldTime
            storePreciseScrollOffset(previous, path: path)
            if moved {
                _ = bridge.sendProperty(.scrollDelta(id: armed.layerId, delta: Vec2(-residual.x, -residual.y)),
                                        nowS: presentClockS)
            }
            bridge.invalidatePose(error, authoritativeOffset: Vec2(Float(previous.x), Float(previous.y)))
            throw error
        }
        let source: ScrollSource = moved ? .momentum : .none
        updateScrollMode(forPath: path, event: .coast(moving: true, source: source))
        noteScrollSource(source, path: path)
        if horizontal {
            slice2State.scrollHorizontalVelocities[path] = next.velocity
            slice2State.touchOverscrollX[path] = offset.x
        } else {
            slice2State.scrollModes[path] = (slice2State.scrollModes[path] ?? .default).toMomentum(next.velocity)
            slice2State.touchOverscrollY[path] = offset.y
        }
        let scaled = cxSettings.scaledTime(at: now)
        if moved && dt > 0 {
            armHandScroll(path: path, at: now, fromFrame: true)
            scrollMovedByHand.insert(path)
        }
        retainedScrollDeferred = path
        steppedScrollClock(at: scaled)
        return plan
    }
}
