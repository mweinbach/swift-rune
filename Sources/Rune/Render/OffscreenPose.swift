// crates/rune/src/render/offscreen.rs
extension OffscreenGPURenderer {
    var poseBackend: (any PoseRenderer)? {
        #if canImport(Metal)
        metal
        #elseif canImport(CRuneOffscreenGL)
        gl
        #else
        nil
        #endif
    }

    private func submitOffscreenPose<State>(
        _ runtime: Runtime<State>, frame: RenderFrame, target: Offscreen, renderer: any PoseRenderer
    ) throws -> PoseSubmit {
        let commands = try GpuFrameCommands(target.texture)
        _ = try commands.render(frame, into: target.texture, compositor: nil, runtime: runtime,
                                at: runtime.currentTime, dt: 0, updateMs: 0)
        // A rejected staged pose can fall back to an ordinary host draw. The
        // offscreen caller needs a failure so it can explicitly recompose.
        guard let stats = renderer.takeLastPoseSubmit(), renderer.isPoseArmed() else {
            throw PoseRejectReason.submitFailed
        }
        try target.copy(commands)
        try commands.commit()
        return stats
    }

    /// Upload the current retained layer and its fixed siblings once. The
    /// runtime must already have painted a single directly composited layer.
    @discardableResult
    public func armRetainedPoseToOffscreen<State>(
        _ runtime: Runtime<State>, target: Offscreen
    ) throws(PoseRejectReason) -> PosePlan {
        guard target.texture.device.renderer === self, let renderer = poseBackend else { throw .surfaceOrDeviceLost }
        guard runtime.retainedScrollObserversSettled(), runtime.capturedDrawnRectsUnsubscribed
        else { throw .unsupportedSubtree }
        guard let bridge = runtime.presentBridge, let sample = bridge.latestFrame,
              let frame = runtime.retainedFrame else { throw .noArmedLayer }
        guard frame.width == target.width, frame.height == target.height else { throw .viewportOrDpiChanged }
        let size = SIMD2(UInt32(target.width), UInt32(target.height))
        let (atlas, bindings) = renderer.poseEpochs()
        let candidate = try bridge.planArmSingleLayer(sample, targetSizePx: size,
                                                       atlasEpoch: atlas, bindingEpoch: bindings)
        let plan = candidate.plan
        guard let content = bridge.contentFor(plan.layerId) else { throw .noArmedLayer }
        let split = Int(plan.prefixEnd)
        let input = PoseArmInput(frame: frame, prefix: Array(bridge.baseInstances.prefix(split)),
                                 retained: content.instances, suffix: Array(bridge.baseInstances.dropFirst(split)),
                                 plan: plan, baseStreamRev: bridge.baseStreamRev)
        guard input.valid else { throw .unsupportedSubtree }
        renderer.stagePoseArm(input)
        do {
            _ = try submitOffscreenPose(runtime, frame: frame, target: target, renderer: renderer)
            var armed = candidate.armed
            // Arming can replace the atlas or bind new resources.
            (armed.atlasEpoch, armed.bindingEpoch) = renderer.poseEpochs()
            guard bridge.commitArmedPose(armed) == .none else { throw PoseRejectReason.submitFailed }
        } catch {
            renderer.disarmPose()
            bridge.recordPoseRejection(.submitFailed)
            throw .submitFailed
        }
        return plan
    }

    /// Draw a scroll step from the armed stream. No view commit, CPU repaint
    /// or instance upload is performed on the admitted path.
    public func stepRetainedPoseToOffscreen<State>(
        _ runtime: Runtime<State>, target: Offscreen
    ) throws(PoseRejectReason) -> (plan: PosePlan, submit: PoseSubmit) {
        try runtime.canPoseOnlyFrame()
        guard target.texture.device.renderer === self, let renderer = poseBackend else { throw .surfaceOrDeviceLost }
        guard let frame = runtime.retainedFrame else { throw .noArmedLayer }
        guard frame.width == target.width, frame.height == target.height else { throw .viewportOrDpiChanged }
        let plan = try runtime.tryStepRetainedPoseOnly(renderer, shell: frame)
        renderer.stagePoseOp(.poseOnly(plan))
        do {
            let stats = try submitOffscreenPose(runtime, frame: frame, target: target, renderer: renderer)
            runtime.presentBridge?.notePoseSubmitSucceededWithStats(plan.encodedFrameId, stats: stats)
            return (plan, stats)
        } catch {
            renderer.disarmPose()
            runtime.retireAndReconcileFailedPose(plan.encodedFrameId, reason: .submitFailed)
            throw .submitFailed
        }
    }
}
