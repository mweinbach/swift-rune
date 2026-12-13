import RuneMotion

public struct LayerSample: Sendable, Equatable {
    public var id: RetainedLayerId
    public var contentId: UInt64?
    public var localBounds: PresentRect
    public var clipRect: PresentRect
    public var screenBounds: PresentRect
    public var visibleBounds: PresentRect?
    public var populatedScroll: PopulatedRange?
    public var translation: Vec2
    public var snappedTranslation: Vec2
    public var translationVelocity: Vec2
    public var scrollOffset: Vec2
    public var snappedScrollOffset: Vec2
    public var scrollVelocity: Vec2
    public var compositing: CompositingMode
    public var opacity: Float
    public var generation: TargetGeneration
    public var clampedEdges: ClampedEdges
    public var hasActiveMotion: Bool
    public var pinnedForComposition: Bool

    public init(id: RetainedLayerId, contentId: UInt64? = nil, localBounds: PresentRect = .zero,
                clipRect: PresentRect = .zero, screenBounds: PresentRect = .zero,
                visibleBounds: PresentRect? = nil, populatedScroll: PopulatedRange? = nil,
                translation: Vec2 = .zero, snappedTranslation: Vec2 = .zero, translationVelocity: Vec2 = .zero,
                scrollOffset: Vec2 = .zero, snappedScrollOffset: Vec2 = .zero, scrollVelocity: Vec2 = .zero,
                compositing: CompositingMode = .direct, opacity: Float = 1, generation: TargetGeneration = 0,
                clampedEdges: ClampedEdges = [], hasActiveMotion: Bool = false,
                pinnedForComposition: Bool = false) {
        self.id = id
        self.contentId = contentId
        self.localBounds = localBounds
        self.clipRect = clipRect
        self.screenBounds = screenBounds
        self.visibleBounds = visibleBounds
        self.populatedScroll = populatedScroll
        self.translation = translation
        self.snappedTranslation = snappedTranslation
        self.translationVelocity = translationVelocity
        self.scrollOffset = scrollOffset
        self.snappedScrollOffset = snappedScrollOffset
        self.scrollVelocity = scrollVelocity
        self.compositing = compositing
        self.opacity = opacity
        self.generation = generation
        self.clampedEdges = clampedEdges
        self.hasActiveMotion = hasActiveMotion
        self.pinnedForComposition = pinnedForComposition
    }

    /// An isolated group applies opacity once, after all children are drawn.
    public var childOpacityScale: Float { 1 }

    public var requiresIsolationTarget: Bool {
        if case let .isolatedGroup(alpha) = compositing { return alpha > 0 }
        return false
    }

    public var isVisible: Bool { visibleBounds != nil && opacity > 0 }
}

public struct HitEntry: Sendable, Equatable {
    public var target: TargetId
    public var layer: RetainedLayerId
    public var clippedRect: PresentRect
    public var localOrigin: Vec2
    public var targetGeneration: TargetGeneration
    public var layerGeneration: TargetGeneration
    public var localIdx: UInt32
    public var hitTestInvisible: Bool

    public init(target: TargetId, layer: RetainedLayerId, clippedRect: PresentRect, localOrigin: Vec2,
                targetGeneration: TargetGeneration, layerGeneration: TargetGeneration, localIdx: UInt32 = 0,
                hitTestInvisible: Bool = false) {
        self.target = target
        self.layer = layer
        self.clippedRect = clippedRect
        self.localOrigin = localOrigin
        self.targetGeneration = targetGeneration
        self.layerGeneration = layerGeneration
        self.localIdx = localIdx
        self.hitTestInvisible = hitTestInvisible
    }
}

public enum DamageReason: Sendable, Equatable {
    case layerInserted, layerMoved, layerOpacityChanged, layerScrolled
    case layerContentChanged, layerReordered, layerRemoved, fullReset
}

public struct DamageRect: Sendable, Equatable {
    public var rect: PresentRect
    public var reason: DamageReason

    public init(rect: PresentRect, reason: DamageReason) {
        self.rect = rect
        self.reason = reason
    }
}

public enum TimestampKind: Sendable, Equatable {
    case predicted, confirmed
}

public struct PresenterFrameTiming: Sendable, Equatable {
    public var sampleTimeS: Double
    public var targetPresentS: Double
    public var confirmedPresentS: Double?
    public var kind: TimestampKind

    public init(sampleTimeS: Double, targetPresentS: Double, confirmedPresentS: Double? = nil,
                kind: TimestampKind = .predicted) {
        self.sampleTimeS = sampleTimeS
        self.targetPresentS = targetPresentS
        self.confirmedPresentS = confirmedPresentS
        self.kind = kind
    }

    public var displayTimeS: Double { confirmedPresentS ?? targetPresentS }
}

public enum FrameStatus: Sendable, Equatable {
    case submitted, confirmed, discarded
}

/// An immutable snapshot on publication. Later confirmations copy only frame metadata.
public struct PresentedFrame: Sendable, Equatable {
    public var frameId: FrameId
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var dpiScale: Float
    public var viewport: PresentRect
    public var timing: PresenterFrameTiming
    public var status: FrameStatus
    public var layers: [LayerSample]
    public var hitOrder: [HitEntry]
    public var damage: [DamageRect]
    public var prefetchHints: [PrefetchHint]
    public var resourceFences: [ResourceFence]
    public var hasActiveMotion: Bool

    public init(frameId: FrameId, sceneGen: SceneGeneration, surfaceGen: SurfaceGeneration,
                deviceGen: DeviceGeneration, dpiScale: Float, viewport: PresentRect,
                timing: PresenterFrameTiming, status: FrameStatus = .submitted, layers: [LayerSample] = [],
                hitOrder: [HitEntry] = [], damage: [DamageRect] = [], prefetchHints: [PrefetchHint] = [],
                resourceFences: [ResourceFence] = [], hasActiveMotion: Bool = false) {
        self.frameId = frameId
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.dpiScale = dpiScale
        self.viewport = viewport
        self.timing = timing
        self.status = status
        self.layers = layers
        self.hitOrder = hitOrder
        self.damage = damage
        self.prefetchHints = prefetchHints
        self.resourceFences = resourceFences
        self.hasActiveMotion = hasActiveMotion
    }

    public var isConfirmed: Bool { status == .confirmed }
    public var isDiscarded: Bool { status == .discarded }
    public var displayTimeS: Double { timing.displayTimeS }
    public func layer(_ id: RetainedLayerId) -> LayerSample? { layers.first { $0.id == id } }
    public var totalDamageArea: Float { damage.reduce(0) { $0 + $1.rect.area } }

    public var approxHeapBytes: Int {
        layers.capacity * MemoryLayout<LayerSample>.stride
        + hitOrder.capacity * MemoryLayout<HitEntry>.stride
        + damage.capacity * MemoryLayout<DamageRect>.stride
        + prefetchHints.capacity * MemoryLayout<PrefetchHint>.stride
        + resourceFences.capacity * MemoryLayout<ResourceFence>.stride
    }
}

/// Throwing terminates the worker, wakes pending sync calls and releases its resources.
public typealias PresenterFrameObserver = @Sendable (PresentedFrame) throws -> Void

/// A fixed window which drops invalid and negative durations.
private struct PresenterSampleWindow: Sendable {
    private static let capacity = 128
    private var values = [Double]()
    private var position = 0

    mutating func push(_ value: Double) {
        guard value.isFinite, value >= 0 else { return }
        if values.count < Self.capacity { values.append(value) }
        else { values[position] = value }
        position = (position + 1) % Self.capacity
    }

    func percentile(_ quantile: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let q = quantile.isFinite ? min(1, max(0, quantile)) : 0
        return values.sorted()[Int((Double(values.count - 1) * q).rounded())]
    }
}

@inline(__always)
func presentAdding<T: FixedWidthInteger & UnsignedInteger>(_ count: T, _ delta: T = 1) -> T {
    let (value, overflow) = count.addingReportingOverflow(delta)
    return overflow ? .max : value
}

public struct PresentCadenceStats: Sendable {
    public var submittedFrames: UInt64 = 0
    public var confirmedFrames: UInt64 = 0
    public var discardedFrames: UInt64 = 0
    public var missedDeadlines: UInt64 = 0
    public var wakeups: UInt64 = 0
    public var patchesApplied: UInt64 = 0
    public var snapshotsApplied: UInt64 = 0
    public var snapshotRecoveries: UInt64 = 0
    public var coalescedPropertyUpdates: UInt64 = 0
    public var fallbackLayers: UInt64 = 0
    public var scrollClamps: UInt64 = 0
    public var lastDirtyArea: Float = 0
    public var lastSampleTimeS: Double?
    private var cpuMs = PresenterSampleWindow()
    private var gpuMs = PresenterSampleWindow()
    private var intervalMs = PresenterSampleWindow()

    public init() {}

    mutating func recordFrame(sampleTimeS: Double, dirtyArea: Float, cpuMs: Double?) {
        submittedFrames = presentAdding(submittedFrames)
        lastDirtyArea = dirtyArea
        if let prev = lastSampleTimeS, sampleTimeS > prev {
            intervalMs.push((sampleTimeS - prev) * 1_000)
        }
        lastSampleTimeS = sampleTimeS
        if let cpuMs { self.cpuMs.push(cpuMs) }
    }

    public mutating func recordGpuMs(_ value: Double) { gpuMs.push(value) }
    public var cpuP50Ms: Double? { cpuMs.percentile(0.50) }
    public var cpuP99Ms: Double? { cpuMs.percentile(0.99) }
    public var gpuP50Ms: Double? { gpuMs.percentile(0.50) }
    public var gpuP99Ms: Double? { gpuMs.percentile(0.99) }
    public var intervalP50Ms: Double? { intervalMs.percentile(0.50) }
    public var intervalP99Ms: Double? { intervalMs.percentile(0.99) }
}

public struct PresenterConfig: Sendable, Equatable {
    public var frameIntervalS: Double
    public var presentLeadS: Double?
    public var historyCapacity: Int
    public var maxConfirmLagS: Double
    public var maxInFlightGpuFrames: Int
    public var maxExtrapolationS: Double
    public var prefetchRefillS: Float
    public var snapPolicy: SnapPolicy
    public var channelCapacity: Int
    public var maxCatchupTicks: Int

    public init(frameIntervalS: Double = 1 / 120, presentLeadS: Double? = nil,
                historyCapacity: Int = DEFAULT_HISTORY_CAPACITY,
                maxConfirmLagS: Double = DEFAULT_MAX_CONFIRM_LAG_S,
                maxInFlightGpuFrames: Int = DEFAULT_MAX_IN_FLIGHT_GPU_FRAMES,
                maxExtrapolationS: Double = DEFAULT_MAX_EXTRAPOLATION_S, prefetchRefillS: Float = 0.05,
                snapPolicy: SnapPolicy = .wholeDevicePixelWhenSettled,
                channelCapacity: Int = DEFAULT_CHANNEL_CAPACITY,
                maxCatchupTicks: Int = DEFAULT_MAX_CATCHUP_TICKS) {
        self.frameIntervalS = frameIntervalS
        self.presentLeadS = presentLeadS
        self.historyCapacity = historyCapacity
        self.maxConfirmLagS = maxConfirmLagS
        self.maxInFlightGpuFrames = maxInFlightGpuFrames
        self.maxExtrapolationS = maxExtrapolationS
        self.prefetchRefillS = prefetchRefillS
        self.snapPolicy = snapPolicy
        self.channelCapacity = channelCapacity
        self.maxCatchupTicks = maxCatchupTicks
    }

    public func withRefreshHz(_ hz: Double) -> Self {
        var c = self
        if hz.isFinite && hz > 0 { c.frameIntervalS = min(1, max(0.001, 1 / hz)) }
        return c
    }

    public func withPresentLeadS(_ seconds: Double) -> Self {
        var c = self
        c.presentLeadS = seconds.isFinite ? min(1, max(0, seconds)) : 0
        return c
    }

    public func withHistoryCapacity(_ capacity: Int) -> Self {
        var c = self
        c.historyCapacity = min(MAX_HISTORY_CAPACITY, max(1, capacity))
        return c
    }

    public func withMaxConfirmLagS(_ seconds: Double) -> Self {
        var c = self
        c.maxConfirmLagS = seconds.isFinite ? min(5, max(0, seconds)) : 0
        return c
    }

    public func withMaxInFlightGpuFrames(_ count: Int) -> Self {
        var c = self
        c.maxInFlightGpuFrames = min(MAX_HISTORY_CAPACITY, max(1, count))
        return c
    }

    public func withMaxExtrapolationS(_ seconds: Double) -> Self {
        var c = self
        c.maxExtrapolationS = seconds.isFinite ? min(HARD_MAX_EXTRAPOLATION_S, max(0, seconds)) : 0
        return c
    }

    public func withPrefetchRefillS(_ seconds: Float) -> Self {
        var c = self
        c.prefetchRefillS = seconds.isFinite ? max(0, seconds) : 0
        return c
    }

    public func withSnapPolicy(_ policy: SnapPolicy) -> Self {
        var c = self
        c.snapPolicy = policy
        return c
    }

    public func withChannelCapacity(_ capacity: Int) -> Self {
        var c = self
        c.channelCapacity = max(1, capacity)
        return c
    }

    public func withMaxCatchupTicks(_ ticks: Int) -> Self {
        var c = self
        c.maxCatchupTicks = max(1, ticks)
        return c
    }

    var safeIntervalS: Double {
        frameIntervalS.isFinite && frameIntervalS > 0 ? min(1, max(0.001, frameIntervalS)) : 1 / 120
    }
    var safePresentLeadS: Double {
        guard let lead = presentLeadS, lead.isFinite else { return safeIntervalS }
        return min(1, max(0, lead))
    }
    var safeHistoryCapacity: Int { min(MAX_HISTORY_CAPACITY, max(1, historyCapacity)) }
    var safeMaxConfirmLagS: Double {
        maxConfirmLagS.isFinite ? min(5, max(0, maxConfirmLagS)) : DEFAULT_MAX_CONFIRM_LAG_S
    }
    var safeMaxInFlightGpuFrames: Int { min(MAX_HISTORY_CAPACITY, max(1, maxInFlightGpuFrames)) }
    var safeMaxExtrapolationS: Double {
        maxExtrapolationS.isFinite ? min(HARD_MAX_EXTRAPOLATION_S, max(0, maxExtrapolationS)) : 0
    }
}
