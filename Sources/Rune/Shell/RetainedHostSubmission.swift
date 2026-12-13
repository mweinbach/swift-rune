/// The host keeps this decision alive through the swap. In particular, a
/// threaded presenter can sample another frame between encode and completion.
internal struct RetainedHostSubmission {
    internal enum Kind {
        case ordinary
        case arm(ArmedPoseLayer)
        case poseOnly
    }

    var id: FrameId
    var kind: Kind
    weak var renderer: (any PoseRenderer)?
}

extension Runtime {
    internal func syncRetainedPresentMeta(refreshHz: Double?) {
        guard let bridge = presentBridge else { return }
        bridge.attachHostWaker(waker)
        if let refreshHz { bridge.setRefreshHz(refreshHz) }
        if let meter = surfaceMeter { bridge.syncSurfaceSwapGen(meter.totalsSnapshot().configures) }
    }

    /// Overlays draw to surfaces owned by the host. They share loop patching
    /// with windows but do not arm a pose that the host cannot acknowledge.
    func overlayHostFrame(_ renderer: any PoseRenderer, at now: Double, gate: OverlayLoopGate,
                          build: () -> RenderFrame) -> RenderFrame {
        let untouched = retainedHostTouch.onlyLoops()
        guard presentBridge == nil else { return build() }
        return hostCycleFrame(renderer, at: now, mayPatch: untouched && gate.allowed,
                              compositorDrawsOwn: gate.hasCompositor, build: build)
    }

    private func hostCycleFrame(_ renderer: any PoseRenderer, at now: Double, mayPatch: Bool,
                                 compositorDrawsOwn: Bool, build: () -> RenderFrame) -> RenderFrame {
        var mayPatch = mayPatch
        if renderer.gpuPose.staged != nil || renderer.gpuPose.armed != nil {
            // A renderer may have just served a different window's
            // retained stream. Rebuild its baseline on this drawable.
            renderer.disarmPose()
            mayPatch = false
        }
        #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
        if let gl = renderer as? PortableGLRenderer, gl.hasSubtreeReadbacks { mayPatch = false }
        #endif
        return cycleFrame(renderer, at: now, mayPatch: mayPatch, compositorDrawsOwn: compositorDrawsOwn,
                          build: build)
    }

    /// CPU hosts may patch a clean motion frame, but cannot execute a GPU
    /// pose submission. Refuse the shortcut before advancing the frame clock
    /// when the native surface needs a full redraw.
    func cpuHostFrame(_ owner: AnyObject, at now: Double, firstFrameReady: Bool, fullRepaint: Bool,
                      gate: LoopGate = LoopGate(), virtualClock: Bool = false, compositorDrawsOwn: Bool = false,
                      build: () -> RenderFrame) -> RenderFrame {
        let touch = retainedHostTouch.takeTouch()
        var conditions = gate
        conditions.untouched = touch == .untouched
        conditions.windowFramePending = conditions.windowFramePending || hasPendingWindowFrame
        conditions.nativeBlocking = conditions.nativeBlocking || !firstFrameReady || fullRepaint || virtualClock
            || !hostDotCycles.isEmpty || !nativeViews().isEmpty || hasPendingInput
        let decision = decideFramePath(conditions, PoseGate(touch: touch, hasActiveRetained: hasActiveRetainedLayers,
            hasBusyRetained: hasBusyRetainedLayers, runtimeAllowsPose: false, compositorDrawsOwn: compositorDrawsOwn))
        if hasActiveRetainedLayers {
            let rejection: PoseRejectReason?
            do { try canPoseOnlyFrame(); rejection = nil } catch { rejection = error }
            recordPoseGateRejection(wheelOnly: touch == .wheelOnly, otherInput: touch == .other,
                                    runtimePose: rejection, resizeOrMoving: gate.liveResize || gate.frameMoving,
                                    compOrSRGB: compositorDrawsOwn)
        }
        return cycleFrame(owner, at: now, mayPatch: decision == .loopOnly, compositorDrawsOwn: compositorDrawsOwn,
                          build: build)
    }

    private func cycleFrame(_ renderer: AnyObject, at now: Double, mayPatch: Bool,
                            compositorDrawsOwn: Bool, build: () -> RenderFrame) -> RenderFrame {
        if mayPatch, !compositorDrawsOwn, let commands = paintCommands,
           commands.hostRenderer === renderer, var previous = commands.hostFrame {
            // Take ownership first so in-place writes don't copy the old
            // instance array solely because we held a spare reference.
            commands.hostFrame = nil
            let patched = FrameStageEmitter.withStage(.paint) {
                paintCycleTick(frame: &previous, serial: commands.serial, commit: cyclePaint.generation, at: now)
            }
            if patched {
                commands.hostFrame = previous
                return previous
            }
        }
        let frame = build()
        if presentBridge == nil, !compositorDrawsOwn, canKeepCycleFrame(frame) {
            paintCommands?.hostRenderer = renderer
            paintCommands?.hostFrame = frame
        }
        return frame
    }

    /// Select a pose before running a full UI frame. Ordinary rendering
    /// remains the source of truth for image, atlas and layout changes.
    internal func retainedHostFrame(_ renderer: any PoseRenderer, at now: Double, refreshHz: Double?,
                                    gate: LoopGate = LoopGate(), compositorDrawsOwn: Bool = false,
                                    hasAlpha: Bool = false, build: () -> RenderFrame) -> RenderFrame {
        if retainedHostSubmission != nil { abortRetainedHostDraw() }
        guard let bridge = presentBridge else {
            var gate = gate
            gate.untouched = retainedHostTouch.onlyLoops()
            let frame = hostCycleFrame(renderer, at: now, mayPatch: gate.allowed,
                                       compositorDrawsOwn: compositorDrawsOwn, build: build)
            if presentBridge != nil {
                syncRetainedPresentMeta(refreshHz: refreshHz)
                saveOrdinarySubmission(renderer)
            }
            return frame
        }
        syncRetainedPresentMeta(refreshHz: refreshHz)
        let touch = retainedHostTouch.takeTouch()
        var gate = gate
        gate.untouched = touch == .untouched
        gate.windowFramePending = gate.windowFramePending || pendingWindowFrame != nil
        gate.nativeBlocking = gate.nativeBlocking || !hostDotCycles.isEmpty
        let blocked = hasAlpha || compositorDrawsOwn
        if bridge.hasActiveLayers {
            let reason: PoseRejectReason?
            do {
                try canPoseOnlyFrame()
                reason = nil
            } catch { reason = error }
            let srgbMatches = retainedFrame?.srgbBlend == srgbBlend
            let decision = decideFramePath(gate, PoseGate(
                touch: touch, hasActiveRetained: true, hasBusyRetained: bridge.hasBusyLayers || wheelEasePoseActive,
                runtimeAllowsPose: reason == nil, compositorDrawsOwn: blocked, srgbMatches: srgbMatches
            ))
            if decision == .poseOnly, let shell = retainedFrame {
                let rejects = bridge.poseTelemetry.rejectedTotal
                do {
                    let plan = try tryStepRetainedPoseOnly(
                        renderer, shell: shell, hostBlocker: blocked ? .compositorOrEffectPass : nil)
                    frameHadCommitted = false
                    currentTime = max(currentTime, now)
                    retainedHostSubmission = RetainedHostSubmission(id: plan.encodedFrameId, kind: .poseOnly,
                                                                    renderer: renderer)
                    renderer.stagePoseOp(.poseOnly(plan), fallback: { [weak self, weak renderer] in
                        // Only evaluated when a resource was lost between
                        // preflight and actual encoding. Rebuild the selected
                        // scroll before the renderer tries its ordinary path.
                        guard let self else { return shell }
                        self.retainedHostSubmission = nil
                        self.retireAndReconcileFailedPose(plan.encodedFrameId, reason: .submitFailed)
                        if let renderer { self.saveOrdinarySubmission(renderer) }
                        return self.retainedFrame ?? shell
                    })
                    return shell
                } catch {
                    if bridge.poseTelemetry.rejectedTotal == rejects { bridge.recordPoseRejection(error) }
                }
            } else {
                recordPoseGateRejection(wheelOnly: touch == .wheelOnly, otherInput: touch == .other,
                                         runtimePose: reason, resizeOrMoving: gate.liveResize || gate.frameMoving,
                                         compOrSRGB: blocked || !srgbMatches)
            }
        }

        renderer.clearStagedPose()
        var frame = build()
        if syncRetainedPresentForUpload(), let current = retainedFrame { frame = current }
        saveOrdinarySubmission(renderer)
        if !blocked { maybeStageArmRetainedPose(renderer, frame: frame) }
        return frame
    }

    internal func saveOrdinarySubmission(_ renderer: any PoseRenderer) {
        if let id = lastCompositedPresentFrameId {
            retainedHostSubmission = RetainedHostSubmission(id: id, kind: .ordinary, renderer: renderer)
        }
    }

    /// A transient host failure should not strand the current gesture on
    /// normal frames once a new baseline is available.
    func invalidateArmedPoseFromHost(_ reason: PoseRejectReason) {
        guard let bridge = presentBridge else { return }
        let rearm = bridge.wantsLazyPoseArm || bridge.hasPendingPoseWheel() ||
            wheelEasePoseActive || touchCoastAnimating
        if case .full = bridge.poseState { bridge.recordPoseRejection(reason) }
        else { bridge.invalidatePose(reason) }
        if rearm { bridge.requestSameGestureRearm() }
    }

    internal func tryStepRetainedPoseOnly(_ renderer: any PoseRenderer,
                                         shell: RenderFrame, coastAt now: Double? = nil,
                                         hostBlocker: PoseRejectReason? = nil) throws(PoseRejectReason) -> PosePlan {
        let sampling = FrameStageEmitter.begin(.motion)
        defer { sampling.end() }
        if let hostBlocker {
            invalidateArmedPoseFromHost(hostBlocker)
            throw hostBlocker
        }
        let size = SIMD2(UInt32(clamping: shell.width), UInt32(clamping: shell.height))
        guard size.x > 0, size.y > 0, let armed = presentBridge?.armedPoseLayer,
              renderer.canPreflightPose(layerId: armed.layerId, contentKey: armed.contentKey, viewport: size)
        else {
            invalidateArmedPoseFromHost(.atlasOrBindingChanged)
            throw .atlasOrBindingChanged
        }
        let (atlas, binding) = renderer.poseEpochs()
        let plan: PosePlan
        if let now {
            plan = try stepRetainedPoseWithCoast(at: now, size: size, atlasEpoch: atlas, bindingEpoch: binding)
        } else {
            plan = try stepRetainedPoseOnly(size, atlasEpoch: atlas, bindingEpoch: binding)
        }
        guard renderer.canExecutePosePlan(plan) else {
            renderer.disarmPose()
            retireAndReconcileFailedPose(plan.encodedFrameId, reason: .atlasOrBindingChanged)
            throw .atlasOrBindingChanged
        }
        return plan
    }

    internal func maybeStageArmRetainedPose(_ renderer: any PoseRenderer, frame: RenderFrame) {
        guard let bridge = presentBridge, wantsPendingPoseArm,
              retainedScrollObserversSettled(), capturedDrawnRectsUnsubscribed,
              !hasPostCompositeOverlays,
              bridge.hasActiveLayers, let sample = bridge.latestFrame,
              sample.frameId == bridge.lastCompositedFrameId, frame.width > 0, frame.height > 0,
              frame.surfaces.isEmpty, frame.elementShaders.isEmpty, frame.layerMasks.isEmpty,
              frame.filters.isEmpty, frame.materials.isEmpty, frame.elidedLayers.isEmpty,
              frame.imageRevision == imagePacker.revision, !hasPendingFrameCaptures, !hasPendingSubtreeCaptures
        else { return }
        let size = SIMD2(UInt32(clamping: frame.width), UInt32(clamping: frame.height))
        let (atlas, binding) = renderer.poseEpochs()
        guard let (armed, plan) = try? bridge.planArmSingleLayer(sample, targetSizePx: size,
                                                                atlasEpoch: atlas, bindingEpoch: binding),
              let content = bridge.contentFor(plan.layerId) else {
            bridge.noteArmDeferredForCurrentRev()
            return
        }
        let revision = bridge.baseStreamRev
        if bridge.armedPoseLayer != nil,
           renderer.isArmedFor(layerId: plan.layerId, contentKey: plan.contentKey,
                               baseStreamRev: revision, viewport: size) { return }
        let split = Int(plan.prefixEnd)
        let input = PoseArmInput(frame: frame, prefix: Array(bridge.baseInstances.prefix(split)),
                                 retained: content.instances, suffix: Array(bridge.baseInstances.dropFirst(split)),
                                 plan: plan, baseStreamRev: revision)
        guard input.valid else {
            bridge.noteArmDeferredForCurrentRev()
            return
        }
        renderer.stagePoseArm(input)
        bridge.markArmAttemptedForCurrentRev()
        retainedHostSubmission = RetainedHostSubmission(id: plan.encodedFrameId, kind: .arm(armed), renderer: renderer)
    }

    /// Called only after the platform successfully submitted the encoded
    /// frame. Both a late GPU refusal and an acquisition error retire the pose.
    internal func noteRetainedFrameEncoded(frameSeq: UInt64?, drawableSeq: UInt64?, presentsAt: Double?,
                                           includeFrameSeqWithoutDrawable: Bool = false) {
        guard let bridge = presentBridge else { return }
        let submission = retainedHostSubmission.take()
        guard let id = submission?.id ?? lastCompositedPresentFrameId else { return }
        if let submission {
            let renderer = submission.renderer
            switch submission.kind {
            case .ordinary: break
            case .poseOnly:
                guard let stats = renderer?.takeLastPoseSubmit() else {
                    renderer?.disarmPose()
                    retireAndReconcileFailedPose(id, reason: .submitFailed)
                    return
                }
                bridge.notePoseSubmitSucceededWithStats(id, stats: stats)
            case .arm(var armed):
                guard let renderer, renderer.takeLastPoseSubmit() != nil, renderer.isPoseArmed() else {
                    renderer?.disarmPose()
                    bridge.recordPoseRejection(.submitFailed)
                    break
                }
                // Allocating the retained stream can advance both epochs.
                // Pin the identities of the resources the GPU actually used.
                (armed.atlasEpoch, armed.bindingEpoch) = renderer.poseEpochs()
                if bridge.commitArmedPose(armed) != .none {
                    renderer.disarmPose()
                    bridge.recordPoseRejection(.submitFailed)
                }
            }
        }
        bridge.noteHostFrameEncodedForId(id, frameSeq: drawableSeq == nil && !includeFrameSeqWithoutDrawable ? nil : frameSeq,
                                         drawableSeq: drawableSeq, presentsAt: presentsAt)
        if drawableSeq == nil { bridge.retireGpuFrame(id) }
    }

    internal func abortRetainedHostDraw() {
        guard let submission = retainedHostSubmission.take() else { return }
        submission.renderer?.disarmPose()
        guard let bridge = presentBridge else { return }
        if case .poseOnly = submission.kind {
            retireAndReconcileFailedPose(submission.id, reason: .submitFailed)
        } else {
            bridge.markDiscarded(submission.id)
            bridge.retireGpuFrame(submission.id)
        }
    }

    internal func retainedPresentDeviceLost(_ renderer: (any PoseRenderer)?) {
        paintCommands?.hostFrame = nil
        paintCommands?.hostRenderer = nil
        abortRetainedHostDraw()
        renderer?.disarmPose()
        presentBridge?.notifyDeviceLost()
    }
}
