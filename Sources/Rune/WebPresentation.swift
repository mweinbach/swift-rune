/// Wheel and active touch-pan input may reuse the current scroll layer.
/// A full update always wins over later events in the same turn.
enum WebFrameTouch: Equatable, Sendable {
    case untouched, scrollOnly, full

    static var wheelOnly: Self { .scrollOnly }
    var isScrollOnly: Bool { self == .scrollOnly }

    var isUntouched: Bool { self == .untouched }

    mutating func markFull() { self = .full }

    @discardableResult
    mutating func markFullIf(_ dirty: Bool) -> Bool {
        if dirty { markFull() }
        return dirty
    }

    mutating func markScroll() {
        if isUntouched { self = .scrollOnly }
    }

    mutating func markWheel() { markScroll() }

    mutating func take() -> Self {
        defer { self = .untouched }
        return self
    }
}

enum WebFrameDecision: Equatable, Sendable {
    case full, poseOnly, loopOnly
}

struct WebPoseGate: Equatable, Sendable {
    var draw: WebDrawMode
    var touch: WebFrameTouch
    var hasActiveRetained: Bool
    var runtimeAllowsPose: Bool
    var checkingGPU = false
    var compositorDrawsOwn = false
    var compositorAnimating = false
    var srgbMatches = true
    var inCanvasDirty = false
}

struct WebLoopGate: Equatable, Sendable {
    var draw: WebDrawMode
    var touch: WebFrameTouch
    var hasBusyRetained = false
    var checkingGPU = false
    var compositorDrawsOwn = false
    var compositorAnimating = false
    var srgbMatches = true
    var inCanvasDirty = false
    var hasPendingNativeViewFocus = false

    var allowed: Bool {
        draw == .gpu && touch.isUntouched && !hasBusyRetained && !checkingGPU &&
            !compositorDrawsOwn && !compositorAnimating && srgbMatches &&
            !inCanvasDirty && !hasPendingNativeViewFocus
    }
}

struct WebPoseArmGate: Equatable, Sendable {
    var isLoopFrame = false
    var hasActiveRetained = false
    var hasDirtyImages = false
    var compositorDrawsOwn = false
    var checkingGPU = false
    var surfaceSize: SIMD2<UInt32> = .zero
    var hasSurfaces = false
    var hasElementShaders = false
    var hasLayerMasks = false
    var hasMaterials = false
    var hasPendingCaptures = false
    var hasPendingInputOrStale = false
}

extension WebMath {
    static func decideWebFramePath(_ gate: WebPoseGate) -> WebFrameDecision {
        guard gate.draw == .gpu, gate.hasActiveRetained, gate.touch != .full, gate.runtimeAllowsPose,
              !gate.checkingGPU, !gate.compositorDrawsOwn, !gate.compositorAnimating,
              gate.srgbMatches, !gate.inCanvasDirty else { return .full }
        return .poseOnly
    }

    static func decideWebFramePathWithLoop(
        _ pose: WebPoseGate, hasBusyRetained: Bool, hasPendingNativeViewFocus: Bool
    ) -> WebFrameDecision {
        if decideWebFramePath(pose) == .poseOnly { return .poseOnly }
        let gate = WebLoopGate(draw: pose.draw, touch: pose.touch, hasBusyRetained: hasBusyRetained,
                               checkingGPU: pose.checkingGPU, compositorDrawsOwn: pose.compositorDrawsOwn,
                               compositorAnimating: pose.compositorAnimating, srgbMatches: pose.srgbMatches,
                               inCanvasDirty: pose.inCanvasDirty, hasPendingNativeViewFocus: hasPendingNativeViewFocus)
        return gate.allowed ? .loopOnly : .full
    }

    static func canAttemptWebPoseArm(_ gate: WebPoseArmGate) -> Bool {
        !gate.isLoopFrame && gate.hasActiveRetained && !gate.hasDirtyImages &&
            !gate.compositorDrawsOwn && !gate.checkingGPU && gate.surfaceSize.x > 0 && gate.surfaceSize.y > 0 &&
            !gate.hasSurfaces && !gate.hasElementShaders && !gate.hasLayerMasks && !gate.hasMaterials &&
            !gate.hasPendingCaptures && !gate.hasPendingInputOrStale
    }

    static func shouldRecordPresentedWithPose(drawn: Bool, moving: Bool, stale: Bool,
                                             hasWindowFrame: Bool, poseOnly: Bool, hasBusyRetained: Bool) -> Bool {
        shouldRecordPresented(drawn: drawn, moving: moving, stale: stale, hasWindowFrame: hasWindowFrame) &&
            !poseOnly && !hasBusyRetained
    }
}

/// An arming packet carries a complete, unprojected scene after its header and
/// optional scrollbar patches. Subsequent poses reuse the resident GPU buffers.
/// The 16-byte projection is the only dynamic uniform in a pose-only submission.
struct WebPosePacket {
    static let magic: UInt32 = 0x31505352 // RSP1
    static let headerBytes = 72
    static let patchBytes = 132
    let serial: UInt32
    let size: SIMD2<UInt32>
    let arm: Bool
    let writes: PoseWrites

    var byteCount: Int { Self.headerBytes + writes.changed.nonzeroBitCount * Self.patchBytes }

    /// Writes the wrapper, leaving room for the regular packet directly after it.
    func write(to target: UnsafeMutableRawPointer) {
        let plan = writes.plan
        let clip = plan.clampedScissor(to: size)
        let projection = plan.projection
        let header: [UInt32] = [
            Self.magic, size.x, size.y, arm ? 1 : 0, serial, plan.totalInstances,
            plan.retainedStart, plan.retainedEnd, clip.x, clip.y, clip.z, clip.w,
            projection.x.bitPattern, projection.y.bitPattern, projection.z.bitPattern, projection.w.bitPattern,
            UInt32(writes.changed.nonzeroBitCount), UInt32(byteCount)
        ]
        header.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var offset = Self.headerBytes
        writes.forEachChrome { quad in
            target.storeBytes(of: quad.slot, toByteOffset: offset, as: UInt32.self)
            withUnsafeBytes(of: quad.instance) { raw in
                target.advanced(by: offset + 4).copyMemory(from: raw.baseAddress!, byteCount: raw.count)
            }
            offset += Self.patchBytes
        }
    }
}

/// Swift owns the immutable draw stream and admission proofs. JavaScript
/// owns the actual device and acknowledges a packet only after a successful
/// WebGL draw or WebGPU queue submission. No WASM pointers survive a call.
final class WebPresentationRenderer: PoseRenderer {
    let gpuPose = PoseGpuState()
    var enabled = false
    var checkingGPU = false
    var touch = WebFrameTouch.untouched
    private(set) var swapGeneration: UInt64 = 1
    private(set) var viewport = SIMD2<UInt32>.zero
    private(set) var packet: WebPosePacket?
    private(set) var serial: UInt32 = 0
    var lastPresented: SettledWindowFrame?
    var candidate: SettledWindowFrame?
    var skipped = false
    var pendingReport: (started: Double, updated: Double)?

    // Recheck on the submission path. A device reset or validation pass can
    // make a renderer unavailable after the initial frame-path decision.
    func posePreflightBlocker(compositorDrawsOwn: Bool) -> PoseRejectReason? {
        guard enabled else { return .surfaceOrDeviceLost }
        return compositorDrawsOwn || checkingGPU ? .compositorOrEffectPass : nil
    }

    func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool {
        enabled && layout.format == swapGeneration && layout.viewport == viewport
    }

    func preparePoseResources(_ input: PoseArmInput) -> UInt64? {
        // The browser pose packet currently replays direct instance runs only.
        // Preserve the ordinary compositing path for stationary layer scopes.
        guard enabled, viewport == input.viewport, MemoryLayout<RenderInstance>.stride == 128,
              !InstanceBytes.hasLayerOrEffect(input.frame.instances[...]) else { return nil }
        serial &+= 1
        return swapGeneration
    }

    func releasePoseResources() { packet = nil }

    func setViewport(_ size: SIMD2<UInt32>) {
        guard size != viewport else { return }
        viewport = size
        invalidate()
    }

    func invalidate() {
        swapGeneration &+= 1
        disarmPose()
        lastPresented = nil
        candidate = nil
        pendingReport = nil
        packet = nil
        touch.markFull()
    }

    /// Returns the static arm scene or the ordinary fallback. Pose-only calls
    /// return the shell for host bookkeeping, without serializing its instances.
    func prepare(_ frame: RenderFrame) -> RenderFrame {
        packet = nil
        let input = gpuPose.stagedArm
        let ordinary = ordinaryFrameAfterPose(frame) {
            consumeStagedPose(frame: frame, viewport: viewport) { plan, _ in
                guard let writes = gpuPose.writes(plan) else { return nil }
                packet = WebPosePacket(serial: serial, size: viewport, arm: input != nil, writes: writes)
                return writes.submit
            }
        }
        return ordinary ?? input?.frame ?? frame
    }

    func finish(success: Bool) {
        if success {
            if let packet { gpuPose.didSubmit(packet.writes) }
            lastPresented = candidate
        } else {
            disarmPose()
            lastPresented = nil
        }
        packet = nil
        candidate = nil
    }
}

extension Runtime {
    /// The browser can skip a UI step only when the selected GPU, viewport,
    /// blend state and every retained resource still describe the same canvas.
    func webRetainedFrame(_ renderer: WebPresentationRenderer, at now: Double, touch: WebFrameTouch,
                          own: Bool, moving: Bool, inCanvasDirty: Bool, build: () -> RenderFrame) -> RenderFrame {
        if retainedHostSubmission != nil { abortRetainedHostDraw() }
        if let bridge = presentBridge {
            bridge.syncSurfaceSwapGen(renderer.swapGeneration)
            if bridge.hasActiveLayers {
                let reason: PoseRejectReason?
                do {
                    try canPoseOnlyFrame(allowTouchCoast: true)
                    reason = nil
                } catch { reason = error }
                let gate = WebPoseGate(draw: .gpu, touch: touch, hasActiveRetained: true, runtimeAllowsPose: reason == nil,
                    checkingGPU: renderer.checkingGPU, compositorDrawsOwn: own, compositorAnimating: moving,
                    srgbMatches: retainedFrame?.srgbBlend == srgbBlend, inCanvasDirty: inCanvasDirty)
                if WebMath.decideWebFramePath(gate) == .poseOnly, let shell = retainedFrame {
                    let rejects = bridge.poseTelemetry.rejectedTotal
                    do {
                        let plan = try tryStepRetainedPoseOnly(
                            renderer, shell: shell, coastAt: now,
                            hostBlocker: renderer.posePreflightBlocker(compositorDrawsOwn: own))
                        currentTime = max(currentTime, now)
                        frameHadCommitted = false
                        retainedHostSubmission = RetainedHostSubmission(id: plan.encodedFrameId, kind: .poseOnly,
                                                                       renderer: renderer)
                        renderer.stagePoseOp(.poseOnly(plan), fallback: { [weak self, weak renderer] in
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
                    recordPoseGateRejection(wheelOnly: touch.isScrollOnly, otherInput: touch == .full,
                        runtimePose: reason, resizeOrMoving: false,
                        compOrSRGB: own || moving || !gate.srgbMatches || gate.checkingGPU || inCanvasDirty)
                }
            }
        }
        renderer.clearStagedPose()
        var frame = build()
        guard let bridge = presentBridge else { return frame }
        bridge.syncSurfaceSwapGen(renderer.swapGeneration)
        if syncRetainedPresentForUpload(), let current = retainedFrame { frame = current }
        saveOrdinarySubmission(renderer)
        let gate = WebPoseArmGate(hasActiveRetained: bridge.hasActiveLayers,
            hasDirtyImages: !imagePacker.dirtyImages.isNone, compositorDrawsOwn: own,
            checkingGPU: renderer.checkingGPU, surfaceSize: renderer.viewport, hasSurfaces: !frame.surfaces.isEmpty,
            hasElementShaders: !frame.elementShaders.isEmpty, hasLayerMasks: !frame.filters.isEmpty,
            hasMaterials: !frame.materials.isEmpty, hasPendingCaptures: hasPendingFrameCaptures || hasPendingSubtreeCaptures,
            hasPendingInputOrStale: hasPendingInput || isStale || !retainedScrollObserversSettled())
        if WebMath.canAttemptWebPoseArm(gate) { maybeStageArmRetainedPose(renderer, frame: frame) }
        return frame
    }
}
