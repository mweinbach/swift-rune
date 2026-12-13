import Foundation

extension Runtime {
    internal var wantsPresentFeedback: Bool { hasActiveRetainedLayers }
    internal var hasPendingPresentConfirmations: Bool { presentBridge?.hasPendingConfirmations ?? false }
    internal var hasUncompositedRetainedFrame: Bool { presentBridge?.hasUncompositedFrame ?? false }
    internal var retainedPresentAnimating: Bool { presentBridge?.isAnimating == true || wheelEasePoseActive }
    internal var retainedPresentWakeDeadline: Double? {
        guard let bridge = presentBridge, let deadline = bridge.nextWakeDeadline else { return nil }
        return max(0, deadline - bridge.epoch)
    }

    internal var lastCompositedPresentFrameId: FrameId? {
        guard let bridge = presentBridge else { return nil }
        return bridge.pendingPosePlan?.encodedFrameId ?? bridge.lastCompositedFrameId
    }

    internal var hasPostCompositeOverlays: Bool {
        !activeFlightIds.isEmpty || !launchedFlightIds.isEmpty || activeAppDrag() != nil
            || helpState.drawn != nil || helpState.leaving != nil
    }

    internal func bakedScrollOffsetForCapture(_ rootNode: NodeId, spec: RetainedLayerSpec) -> Vec2 {
        guard let path = mountedNode(rootNode)?.path, let offset = scrollOffsets[path] else {
            return spec.scroll?.initialOffset ?? .zero
        }
        // Swift opens capture before inheriting the viewport's snap at
        // child paint. Sample that same pure transition here. Reading the
        // stored hold would select the previous frame after a pose burst.
        let extra = slice2State.scrollExtraYByPath[path] ?? 0
        let sample = childScrollSample(path: path, extraY: extra, scale: presentScale(pixelScale))
        return Vec2(offset.x, Float(sample.drawn))
    }

    /// The committed stream already contains the viewport offset at paint
    /// time. Align the presenter track before projecting the new stream.
    internal func syncViewportScrollOffsetsAfterCommit(_ bridge: PresentBridge, frame: inout PresentedFrame,
                                                       nowS: Double) {
        for content in bridge.contents {
            guard let path = mountedNode(content.rootNode)?.path, scrollOffsets[path] != nil,
                  let sample = frame.layer(content.layerId) else { continue }
            // A full paint can use either the 1/64-device-pixel scene grid
            // or whole pixels. Keep the precise track for either matching
            // projection. A different baked offset may encode a pinned hold.
            let scale = presentScale(pixelScale)
            let logical = preciseScrollOffset(path: path)
            func target(_ logical: Double, _ baked: Float) -> Float {
                let y = Float(logical)
                if Float(PixelHold.grid(logical, scale)) == baked { return y }
                return abs((y * scale).rounded() / scale - baked) <= 1e-4 ? y : baked
            }
            let delta = Vec2(target(logical.x, content.baseScrollOffset.x) - sample.scrollOffset.x,
                             target(logical.y, content.baseScrollOffset.y) - sample.scrollOffset.y)
            // A single representable step can cross a strict observer cut.
            guard delta != .zero else { continue }
            if let moved = bridge.sendProperty(.scrollDelta(id: content.layerId, delta: delta), nowS: nowS) {
                frame = moved
            }
        }
    }

    /// Reuse the underlying retained stream on animation-only frames. Swift
    /// builds an ordinary RenderFrame whenever the cached pass is unavailable.
    @discardableResult
    internal func stepRetainedPresentAfterMotion(ordinaryMotion: Bool = false) -> Bool {
        guard let bridge = presentBridge else { return false }
        let allowReuse = !isStale && !frameHadCommitted && !ordinaryMotion && !hasDirtyShapeForMode() &&
            !textSystem.glyphAtlas.missedThisFrame &&
            animSources & ~AnimSource.retainedPresent == 0 && !hasPostCompositeOverlays &&
            !isTooltipWaiting && hostDotCycles.isEmpty
        if !allowReuse { retainedFrameReady = false }
        if !bridge.takeBuiltThisFrame(), bridge.hasActiveLayers,
           let frame = bridge.sampleOrLatest(presentClockS), frame.frameId != bridge.lastCompositedFrameId {
            if allowReuse {
                retainedFrameReady = recomposeRetainedFrame(bridge, frame: frame)
                if retainedFrameReady {
                    hoverHold.hoverDirty = true
                    refreshHoverAfterPaint()
                }
            }
        }
        // An explicit property update may already have recomposited before
        // this tick. A moving layer entering a resting pointer still needs
        // to start the tooltip delay against its new presentation.
        if retainedFrameReady && layoutObservers.hasDrawnHelp &&
            (nativeHelp || helpTargetChanges(at: pointerPosition)) {
            retainedFrameReady = false
        }
        return bridge.isAnimating
    }

    @discardableResult
    internal func syncRetainedPresentForUpload(explicit: Bool = false) -> Bool {
        // Explicit caller-authored properties and patches target the already
        // published base, including any just-spliced loop and shape commands.
        // Only a speculative upload must refuse a concurrent ordinary paint.
        guard let bridge = presentBridge, !hasPostCompositeOverlays, !textSystem.glyphAtlas.missedThisFrame,
              explicit || (!isStale && !frameHadCommitted && !hasDirtyShapeForMode() &&
                            animSources & ~AnimSource.retainedPresent == 0),
              bridge.hasActiveLayers, let frame = bridge.sampleOrLatest(presentClockS),
              frame.frameId != bridge.lastCompositedFrameId else { return false }
        if !hostDotCycles.isEmpty, let output = lastFrameOutput {
            // A newly moving layer can cover dots that used to live in a
            // host animation layer. Repaint now to return them to GPU order.
            _ = RuntimeIdScope.$current.withValue(runtimeId) {
                Theme.withBlend(srgbBlend) {
                    buildRenderFrame(frameOut: output, now: lastScaledAnimNow,
                                     publishHitGeometry: true, fromMountedScene: true)
                }
            }
            retainedFrameReady = retainedFrame != nil
            return retainedFrameReady
        }
        retainedFrameReady = recomposeRetainedFrame(bridge, frame: frame)
        if retainedFrameReady { versionedShapeState?.output = retainedFrame }
        return retainedFrameReady
    }

    /// Gate the cheap pose-only submission before consuming any UI work.
    internal func canPoseOnlyFrame(allowTouchCoast: Bool = false) throws(PoseRejectReason) {
        guard let bridge = presentBridge else { throw .noArmedLayer }
        guard capturedDrawnRectsUnsubscribed else { throw .unsupportedSubtree }
        guard !textSystem.glyphAtlas.missedThisFrame else { throw .unrelatedDirtyOrCommit }
        let ready = bridge.canTakePoseOnlyFrame
        let wheel = !bridge.hasPendingPoseWheel() && hasActiveWheelGlides
        if wheel {
            guard bridge.hasBaseStream, bridge.contents.count == 1,
                  let armed = bridge.armedPoseLayer else { throw .noArmedLayer }
            _ = try previewRetainedWheel(armed, elapsed: nil)
        }
        let coast = allowTouchCoast && touchCoastAnimating && !ready && !wheel && bridge.hasBaseStream &&
            bridge.contents.count == 1 && bridge.armedPoseLayer.map(canPoseTouchCoast) == true
        if touchCoastAnimating && !coast { throw .unrelatedDirtyOrCommit }
        guard ready || coast || wheel else { throw .noArmedLayer }
        if let armed = bridge.armedPoseLayer { try verifyArmedVirtualWindowLive(armed, candidateScroll: nil) }
        let pan = touchPanViewport()
        if (pointerCaptured && pan == nil) || activeDrag != nil || activeDragOut != nil || hasNonemptySelection() {
            throw .dragOrResizeActive
        }
        let now = nowClock()
        let timerDue = caretBlinkMachine.isPulsing || (caretBlinkWakeDeadline().map { $0 <= now } ?? false)
            || isTooltipWaiting
            || (activePaintedLoopWake.map { $0 <= now } ?? false)
            || (scrollHoldWake.map { $0 <= now } ?? false)
            || (pollWakeDeadline().map { $0 <= now } ?? false)
        if hasPendingCommit || hasPendingInput || hasPendingActions || livePending || timerDue || hasDirtyVersionedShape() ||
            hasPendingFrameCaptures || hasPendingAfterPresented || hasPendingSubtreeCaptures {
            throw .unrelatedDirtyOrCommit
        }
        if hasPostCompositeOverlays { throw .postCompositeOverlay }
        if !imagePacker.dirtyImages.isNone { throw .compositorOrEffectPass }
        if let frame = retainedFrame,
           frame.imageRevision != imagePacker.revision || !frame.surfaces.isEmpty ||
           !frame.elementShaders.isEmpty || !frame.filters.isEmpty ||
           !frame.materials.isEmpty || !frame.layerMasks.isEmpty {
            throw .compositorOrEffectPass
        }
        let scrolling = pan.map { id in
            id == bridge.armedPoseLayer?.rootNode &&
                soleTouchScroll(id, horizontal: slice2State.touchScroll?.horizontal == true)
        } ?? false
        let allowed = AnimSource.retainedPresent | (scrolling || coast || wheel ? AnimSource.scroll : 0)
        if animSources & ~allowed != 0 || (isAnimating && !bridge.isAnimating && !coast && !scrolling && !wheel) {
            throw .unrelatedDirtyOrCommit
        }
    }

    internal func stepRetainedPoseOnly(_ targetSizePx: SIMD2<UInt32>, atlasEpoch: UInt64,
                                       bindingEpoch: UInt64, elapsed: Double? = nil) throws(PoseRejectReason) -> PosePlan {
        if let bridge = presentBridge, !bridge.hasPendingPoseWheel(), hasActiveWheelGlides,
           bridge.hasBaseStream, bridge.contents.count == 1, let armed = bridge.armedPoseLayer {
            return try stepRetainedWheel(armed, bridge: bridge, elapsed: elapsed, size: targetSizePx,
                                         atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch)
        }
        return try commitRetainedPose(targetSizePx, atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch)
    }

    func commitRetainedPose(_ targetSizePx: SIMD2<UInt32>, atlasEpoch: UInt64, bindingEpoch: UInt64)
        throws(PoseRejectReason) -> PosePlan {
        guard let bridge = presentBridge else { throw .noArmedLayer }
        if let armed = bridge.armedPoseLayer {
            do { try verifyArmedVirtualWindowLive(armed, candidateScroll: nil) }
            catch {
                if error == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
                else { bridge.clearLazyPoseArm() }
                _ = bridge.invalidatePose(error)
                throw error
            }
        }
        let plan = try bridge.tryBeginPoseFrame(nowS: presentClockS, viewport: presentViewport,
                                               dpiScale: pixelScale, targetSizePx: targetSizePx,
                                               atlasEpoch: atlasEpoch, bindingEpoch: bindingEpoch,
                                               overlayHits: &retainedOverlayHits)
        if let (node, chrome, eval, changed) = bridge.applyPoseChromeForFrame(plan.encodedFrameId) {
            applyEvaluatedScrollChrome(node, chrome: chrome, eval: eval, consumeScrollMode: true, geomChanged: changed)
        }
        if let frame = bridge.latestFrame { projectRetainedHitGeometry(frame, plan: plan) }
        hoverHold.hoverDirty = true
        return plan
    }

    internal func recordPoseGateRejection(wheelOnly: Bool, otherInput: Bool, runtimePose: PoseRejectReason?,
                                          resizeOrMoving: Bool, compOrSRGB: Bool) {
        let activeGlide = wheelEasePoseActive || touchCoastAnimating
        guard let bridge = presentBridge, bridge.canTakePoseOnlyFrame || wheelOnly || activeGlide else { return }
        let reason: PoseRejectReason
        if let runtimePose, runtimePose != .noArmedLayer { reason = runtimePose }
        else if resizeOrMoving { reason = .dragOrResizeActive }
        else if compOrSRGB { reason = .compositorOrEffectPass }
        else if otherInput { reason = .unrelatedDirtyOrCommit }
        else { reason = runtimePose ?? .unrelatedDirtyOrCommit }
        if reason == .outsidePaintedCoverage { bridge.requestSameGestureRearm() }
        if activeGlide && bridge.armedPoseLayer != nil {
            bridge.invalidatePose(reason)
        } else {
            bridge.recordPoseRejection(reason)
        }
    }
}
