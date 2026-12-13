import Foundation
import RuneMotion
import RunePerf

struct PresenterCommittedLayer {
    var generation: TargetGeneration
    var contentKey: LayerContentKey
    var contentHash: UInt64
    var baseBounds: PresentRect
    var baseClip: PresentRect
    var translation: Vec2
    var opacity: Float
    var forceIsolated: Bool
    var pinnedForComposition: Bool
    var scroll: ScrollConfig?
    var lastScrollImpulseSeq: UInt64?
    var resourceFences: [ResourceFence]
    var hitRegions: [HitRegion]
}

struct PendingHostFrame {
    var frameSeq: UInt64?
    var drawableSeq: UInt64?
    var presentFrameId: FrameId
}

/// The host-side owner of retained captures and the base paint stream. Scene
/// updates, drawable bookkeeping and input projection all use the same frame
/// identity. A separate executor may sample animation while the host is busy.
public final class PresentBridge {
    private static let gauge = MemoryGauge.heap("rune.present.bridge")
    private let lease = MemoryLease.empty(gauge: PresentBridge.gauge)
    private let hostWake: PresenterHostWake
    let virtualClock: Bool
    var executor: any PresenterBackend
    var refreshHz: Double = 120
    var viewport: PresentRect
    var dpiScale: Float
    var nextSeq: UInt64 = 1
    var nextContentKey: LayerContentKey = 1
    var needsSnapshot = true
    var lastSurfaceSwapGen: UInt64?
    var lastTargetStampedFrameId: FrameId?
    var builtThisFrame = false
    public internal(set) var hasBaseStream = false
    var previousContents: [RetainedLayerId: RetainedLayerContent] = [:]
    let capturePool = CaptureBufferPool()
    var lastFallbackPoses: [RetainedLayerId: FallbackPose] = [:]
    var layerGens: [RetainedLayerId: TargetGeneration] = [:]
    var targetGens: [TargetId: TargetGeneration] = [:]
    var layerGenFloor: TargetGeneration = 1
    var targetGenFloor: TargetGeneration = 1
    var committed: [RetainedLayerId: PresenterCommittedLayer] = [:]
    var committedOrder: [RetainedLayerId] = []
    var splicedCaptures: [PresenterCaptureSpan] = []
    var pendingPresent: [PendingHostFrame] = []
    var localFeedback: [PresenterFeedback] = []
    var pendingPoseWheel = false
    var lazyPoseArm: (remaining: UInt8, requestedAtRev: UInt64)?
    var lastArmAttemptedRev: UInt64 = 0
    var poseBurstNeedsHoverRefresh = false
    var chromePoseDirty = false
    var lastAppliedChrome: (node: NodeId, bits: UInt32)?

    public let epoch: Double
    public internal(set) var sceneGen: SceneGeneration = 0
    public internal(set) var surfaceGen: SurfaceGeneration = 1
    public internal(set) var deviceGen: DeviceGeneration = 1
    public internal(set) var lastCompositedFrameId: FrameId?
    public internal(set) var threadedSpawnCount: UInt64 = 0
    public internal(set) var pinnedGlyphPages: UInt32 = 0
    public internal(set) var poseState = PoseFastPathState.full
    public internal(set) var poseTelemetry = PoseTelemetry()
    public internal(set) var baseStreamRev: UInt64 = 0
    public internal(set) var isManualActive = false

    public var openCapture: OpenRetainedCapture?
    public var frameCaptures: [CapturedLayer] = []
    public var drainedZSlots: [Int] = []
    public var chromePaintSpans: [(NodeId, UInt32, UInt32, Bool)] = []
    public var contents: [RetainedLayerContent] = []
    public var baseInstances: [RenderInstance] = []
    public var baseMarks: [UInt32]?
    public var baseOverlayHits: [SIMD4<Float>] = []
    public var baseSurfaceOffsets: [UInt32] = []
    public var baseShaderOffsets: [UInt32] = []
    public var baseMaskOffsets: [UInt32] = []
    public var shifts = CompositeShifts()

    public init(viewport: PresentRect, dpiScale: Float, virtualClock: Bool = false,
                preferThreaded: Bool = false, epoch: Double = ProcessInfo.processInfo.systemUptime) {
        self.viewport = viewport
        self.dpiScale = presentScale(dpiScale)
        self.virtualClock = virtualClock
        self.epoch = epoch
        hostWake = PresenterHostWake()
        executor = Self.makeBackend(viewport: viewport, scale: self.dpiScale, virtualClock: virtualClock,
                                    threaded: preferThreaded, epoch: epoch, refresh: 120, wake: hostWake)
        if isThreaded { threadedSpawnCount = 1 }
    }

    deinit { executor.shutdown() }

    private static func makeBackend(viewport: PresentRect, scale: Float, virtualClock: Bool, threaded: Bool,
                                    epoch: Double, refresh: Double, wake: PresenterHostWake) -> any PresenterBackend {
        var config = PresenterConfig().withRefreshHz(refresh)
        if virtualClock { config = config.withPresentLeadS(0) }
        #if !os(WASI)
        if threaded {
            return ThreadedPresenter(config: config, viewport: viewport, dpiScale: scale,
                                     pacing: .displayClock(epoch: epoch)) { _ in wake.signal() }
        }
        #endif
        return InlinePresenter.withCpuTiming(config: config, viewport: viewport, dpiScale: scale)
    }

    func ensureExecutorMode(_ threaded: Bool) {
        #if !os(WASI)
        if threaded != isThreaded { rebuildExecutor(threaded) }
        #endif
    }

    func rebuildExecutor(_ threaded: Bool) {
        executor.shutdown()
        hostWake.clear()
        executor = Self.makeBackend(viewport: viewport, scale: dpiScale, virtualClock: virtualClock,
                                    threaded: threaded, epoch: epoch, refresh: refreshHz, wake: hostWake)
        if isThreaded { threadedSpawnCount = presentAdding(threadedSpawnCount) }
        needsSnapshot = true
        lastCompositedFrameId = nil
        lastTargetStampedFrameId = nil
        pendingPresent.removeAll(keepingCapacity: true)
    }

    public func secsForInstant(_ instant: Double) -> Double { max(0, instant - epoch) }
    public var wallNowS: Double { secsForInstant(ProcessInfo.processInfo.systemUptime) }
    public var isThreaded: Bool { !(executor is InlinePresenter) }
    public var workerWakeups: UInt64 { executor.workerWakeups }
    public var activeFenceCount: Int { executor.activeFenceCount }
    public var hasActiveLayers: Bool { !contents.isEmpty || isManualActive }
    public var hasBusyLayers: Bool {
        if isManualActive || openCapture != nil || needsSnapshot { return true }
        if contents.isEmpty { return isAnimating }
        return !hasBaseStream || lastCompositedFrameId == nil || isAnimating || hasUncompositedFrame
    }

    public var hasPendingConfirmations: Bool { pendingPresent.contains { $0.drawableSeq != nil } }
    public var isAnimating: Bool { !executor.state.isIdle || (isThreaded && hasUncompositedFrame) }
    public var hasUncompositedFrame: Bool {
        guard hasBaseStream, !contents.isEmpty, let frame = latestFrame else { return false }
        return frame.frameId != lastCompositedFrameId
    }
    public var nextWakeDeadline: Double? {
        guard let due = (executor as? InlinePresenter)?.nextWakeTime else { return nil }
        guard due.isFinite && due >= 0 else { return epoch }
        let deadline = epoch + due
        return deadline.isFinite ? deadline : nil
    }
    public var eligibleCaptureCount: Int {
        frameCaptures.reduce(0) { total, entry in
            if case .eligible = entry { return total + 1 }
            return total
        }
    }

    public func hasCapturedId(_ id: RetainedLayerId) -> Bool {
        frameCaptures.contains { capture in
            switch capture {
            case let .eligible(spec, _): spec.id == id
            case let .fallback(other, _, _, _, _): other == id
            }
        }
    }

    public func drainedAfter(_ layerStart: Int) -> Bool { drainedZSlots.contains { $0 > layerStart } }

    public func attachHostWaker(_ waker: Waker) { hostWake.attach(waker) }
    public func setRefreshHz(_ hz: Double) {
        if hz.isFinite && hz > 0 && abs(hz - refreshHz) > 0.5 { refreshHz = min(1_000, max(1, hz)) }
    }

    public func sampleOrLatest(_ nowS: Double) -> PresentedFrame? {
        hostWake.clear()
        if let p = executor as? InlinePresenter, !p.isIdle { p.advanceTo(nowS) }
        return latestFrame
    }

    public func syncSurfaceSwapGen(_ generation: UInt64) {
        if let previous = lastSurfaceSwapGen, previous != generation { notifySurfaceChanged() }
        lastSurfaceSwapGen = generation
    }

    private func resetSurfaceState() {
        needsSnapshot = true
        clearPendingConfirmations()
        lastTargetStampedFrameId = nil
        if poseState.armedOrPending != nil { invalidatePose(.surfaceOrDeviceLost) }
    }

    public func notifySurfaceChanged() {
        surfaceGen = surfaceGen.next()
        resetSurfaceState()
        executor.invalidateSurface(surfaceGen)
    }

    public func notifyDeviceLost() {
        deviceGen = deviceGen.next()
        resetSurfaceState()
        executor.invalidateDevice(deviceGen)
    }

    /// Drop captures from an aborted paint without consuming the last committed stream.
    public func resetRetryPass() {
        openCapture = nil
        frameCaptures.removeAll(keepingCapacity: true)
        drainedZSlots.removeAll(keepingCapacity: true)
        chromePaintSpans.removeAll(keepingCapacity: true)
        chromePoseDirty = false
        lastAppliedChrome = nil
    }

    public func beginPaint(instances: inout [RenderInstance], marks: inout [UInt32], overlayHits: inout [SIMD4<Float>]) {
        resetRetryPass()
        builtThisFrame = false
        resetPoseToFullQuiet()
        if hasBaseStream {
            swap(&instances, &baseInstances)
            if baseMarks != nil { swap(&marks, &baseMarks!) }
            swap(&overlayHits, &baseOverlayHits)
            hasBaseStream = false
        }
    }

    public func takeBuiltThisFrame() -> Bool {
        defer { builtThisFrame = false }
        return builtThisFrame
    }

    public func clearBaseStream() {
        hasBaseStream = false
        baseInstances.removeAll(keepingCapacity: true)
        baseMarks = nil
        baseOverlayHits.removeAll(keepingCapacity: true)
        baseSurfaceOffsets.removeAll(keepingCapacity: true)
        baseShaderOffsets.removeAll(keepingCapacity: true)
        baseMaskOffsets.removeAll(keepingCapacity: true)
        shifts.clear()
        splicedCaptures.removeAll(keepingCapacity: true)
        lastCompositedFrameId = nil
        lazyPoseArm = nil
        chromePoseDirty = false
        resetPoseToFullQuiet()
    }

    public func takePooledInstanceArc(_ minCap: Int) -> [RenderInstance] { capturePool.takeInstances(minCap) }
    public func takePooledMarkArc(_ minCap: Int) -> [UInt32] { capturePool.takeMarks(minCap) }
    public func takePooledTargets(_ minCap: Int) -> [RetainedTargetBinding] { capturePool.takeTargets(minCap) }
    public func takePooledWheelTargets(_ minCap: Int) -> [(NodeId, PresentRect)] { capturePool.takeWheels(minCap) }
    public func takePooledHelpTargets(_ minCap: Int) -> [(NodeId, PresentRect, Int, Int?)] {
        capturePool.takeHelps(minCap)
    }
    public func takePooledOverlayLocalRects(_ minCap: Int) -> [PresentRect] { capturePool.takeOverlays(minCap) }
    public func takePooledOverlayOccluders() -> [PresentRect] { capturePool.takeOccluders() }
    public var pooledInstanceArcCount: Int { capturePool.instanceCount }

    public var approxHeapBytes: Int {
        let live = contents.reduce(0) { $0 + $1.approxHeapBytes }
        let retired = previousContents.values.reduce(0) { $0 + $1.approxHeapBytes }
        let base = baseInstances.capacity * MemoryLayout<RenderInstance>.stride
            + (baseMarks?.capacity ?? 0) * MemoryLayout<UInt32>.stride
        let offsets = baseSurfaceOffsets.capacity + baseShaderOffsets.capacity + baseMaskOffsets.capacity
        let positions = offsets * 4 + splicedCaptures.capacity * MemoryLayout<PresenterCaptureSpan>.stride
            + pendingPresent.capacity * MemoryLayout<PendingHostFrame>.stride
        let gens = layerGens.capacity * MemoryLayout<(RetainedLayerId, TargetGeneration)>.stride
            + targetGens.capacity * MemoryLayout<(TargetId, TargetGeneration)>.stride
        return live + retired + base + positions + gens + capturePool.approxHeapBytes
    }

    func updateGauge() { lease.set(Int64(approxHeapBytes)) }

    /// Release unused capture buffers without disarming an active scroll
    /// or dropping the pending request to arm the next retained pose.
    public func trimUnused() {
        trimCaptureStorage()
        pruneRetiredGenerations(force: false)
        updateGauge()
    }

    private func trimCaptureStorage() {
        previousContents.removeAll(keepingCapacity: previousContents.capacity <= 16)
        capturePool.clear()
        func trim<T>(_ values: inout [T], limit: Int) {
            if values.capacity > limit && values.capacity > values.count {
                values = values.map { $0 }
            }
        }
        trim(&frameCaptures, limit: 16)
        trim(&drainedZSlots, limit: 16)
        chromePaintSpans.removeAll(keepingCapacity: chromePaintSpans.capacity <= 16)
        if !hasBaseStream {
            if baseInstances.capacity > 256 { baseInstances = [] }
            if baseOverlayHits.capacity > 64 { baseOverlayHits = [] }
        }
        if baseSurfaceOffsets.isEmpty { trim(&baseSurfaceOffsets, limit: 32) }
        if baseShaderOffsets.isEmpty { trim(&baseShaderOffsets, limit: 32) }
        if baseMaskOffsets.isEmpty { trim(&baseMaskOffsets, limit: 32) }
        if splicedCaptures.isEmpty { trim(&splicedCaptures, limit: 32) }
        if lastFallbackPoses.isEmpty && lastFallbackPoses.capacity > 16 { lastFallbackPoses = [:] }
    }

    @discardableResult
    public func rest(idleRest: Bool) -> Bool {
        clearLazyPoseArm()
        resetPoseToFullQuiet()
        trimCaptureStorage()
        pruneRetiredGenerations(force: true)
        if idleRest, contents.isEmpty, lastFallbackPoses.isEmpty, !isAnimating,
           !hasPendingConfirmations, activeFenceCount == 0 {
            isManualActive = false
            localFeedback = []
            shutdown()
            return true
        }
        updateGauge()
        return false
    }

    public func shutdown() {
        executor.shutdown()
        pendingPresent = []
        openCapture = nil
        frameCaptures = []
        drainedZSlots = []
        chromePaintSpans = []
        contents = []
        previousContents = [:]
        capturePool.clear()
        clearBaseStream()
        baseInstances = []
        baseOverlayHits = []
        splicedCaptures = []
        lastFallbackPoses = [:]
        committed = [:]
        committedOrder = []
        pruneRetiredGenerations(force: true)
        lastTargetStampedFrameId = nil
        pinnedGlyphPages = 0
        isManualActive = false
        lease.set(0)
    }
}
