/// CPU-side mask and outline residency uses the shared owner accounting model.
public typealias AtlasCpuResidency = OwnerResidency

/// A deferred GPU read can outlive its transaction. Copies of a transaction share the
/// same one-shot callback so replaying a command never invokes an application closure twice.
internal final class GpuResourcesRead {
    typealias Body = (inout Any, GpuResourceUsage?, inout Tx) -> Bool
    private var body: Body?
    init(_ body: @escaping Body) { self.body = body }
    func take() -> Body? {
        defer { body = nil }
        return body
    }
}

extension Tx {
    internal static let gpuReadsKey = "rune.readGpuResources"
    internal var gpuResourceReads: [GpuResourcesRead] {
        get { runtimeActions[Self.gpuReadsKey] as? [GpuResourcesRead] ?? [] }
        set { runtimeActions[Self.gpuReadsKey] = newValue.isEmpty ? nil : newValue }
    }

    /// Requests a renderer resource snapshot after this transaction. CPU-only and
    /// headless windows return their last available snapshot, or nil.
    public mutating func readGpuResources<State>(
        _ body: @escaping (inout State, GpuResourceUsage?, inout Tx) -> Void
    ) {
        gpuResourceReads.append(GpuResourcesRead { erased, sample, tx in
            guard var typed = erased as? State else { return false }
            body(&typed, sample, &tx)
            erased = typed
            return true
        })
    }

    /// The state is type erased for callbacks that cannot name their window's state.
    public mutating func readGpuResourcesErased(
        _ body: @escaping (inout Any, GpuResourceUsage?, inout Tx) -> Void
    ) {
        gpuResourceReads.append(GpuResourcesRead { erased, sample, tx in
            body(&erased, sample, &tx)
            return true
        })
    }

    /// Ask the host to release the window-sized texture used for partial damage updates.
    public mutating func releaseDamageCopy() {
        runtimeActions["rune.releaseDamageCopy"] = true
    }
}

internal final class GpuRuntimeRequests {
    weak var handle: WindowHandle?
    let allocations: GpuAllocationSites?
    var snapshot: GpuResourceUsage? {
        didSet { allocations?.publish(snapshot, owner: self) }
    }
    var hosted = false
    var residency: WindowResidency?
    var releaseDamage = false
    var pending: [GpuResourcesRead] = []
    var prewarm: [ShaderSpec] = []
    var delivering = false

    init(allocations: GpuAllocationSites? = GpuAllocationSites.enabled) {
        self.allocations = allocations
    }

    deinit {
        allocations?.publish(nil, owner: self)
    }
}

extension Runtime {
    func attachGpuWindowHandle(_ handle: WindowHandle) {
        companions.gpu.handle = handle
        attachSystemChromeHandle(handle)
    }

    public var residencyWindowID: UInt64 { runtimeId }
    public var gpuResourceUsage: GpuResourceUsage? { companions.gpu.snapshot }
    public var hasPendingGpuResourceReads: Bool { !companions.gpu.pending.isEmpty }

    public func setGpuResourceUsage(_ sample: GpuResourceUsage?) {
        companions.gpu.snapshot = sample
        companions.gpu.handle?.setGpuResourceUsage(sample)
    }

    public func setGpuResourcesHosted(_ hosted: Bool) {
        companions.gpu.hosted = hosted
        if !hosted {
            companions.gpu.snapshot = nil
            companions.gpu.handle?.syncGpuSnapshots(nil, usage: nil)
            setGpuResidency(nil)
            if hasPendingGpuResourceReads { waker.wake() }
        }
    }

    public func takeReleaseDamageCopy() -> Bool {
        defer { companions.gpu.releaseDamage = false }
        return companions.gpu.releaseDamage
    }

    internal func latchGpuRequests(_ tx: Tx) {
        if tx.runtimeActions["rune.releaseDamageCopy"] as? Bool == true {
            companions.gpu.releaseDamage = true
        }
        if let specs = tx.runtimeActions[Tx.prewarmKey] as? [ShaderSpec] {
            mergePrewarmSpecs(&companions.gpu.prewarm, specs)
        }
        if let reads = tx.runtimeActions[Tx.gpuReadsKey] as? [GpuResourcesRead], !reads.isEmpty {
            companions.gpu.pending.append(contentsOf: reads)
            if !companions.gpu.hosted { waker.wake() }
        }
    }

    /// Deliver only the requests that were pending on entry. A callback requesting another
    /// snapshot waits for the next frame's sample and cannot trigger unbounded recursion.
    @discardableResult
    public func deliverGpuResourceReads(_ sample: GpuResourceUsage?, at now: Double? = nil) -> Bool {
        let gpu = companions.gpu
        guard !gpu.pending.isEmpty, !gpu.delivering else { return false }
        gpu.delivering = true
        defer { gpu.delivering = false }
        let batch = gpu.pending
        gpu.pending = []
        var delivered = false
        for read in batch {
            guard let callback = read.take() else { continue }
            update(at: now) { state, tx in
                var erased: Any = state
                if callback(&erased, sample, &tx), let next = erased as? State {
                    state = next
                    delivered = true
                }
            }
        }
        return delivered
    }
}

extension Runtime {
    /// Merge the current CPU glyph backing with the latest device sample. A headless window
    /// still has its own identity and a useful CPU-only snapshot.
    public func residencySnapshot() -> WindowResidency {
        var result = companions.gpu.residency ?? WindowResidency(windowID: runtimeId)
        if result.windowID == 0 {
            var identified = WindowResidency(deviceEpoch: result.deviceEpoch, windowID: runtimeId)
            for (key, value) in result.owners { identified[key] = value }
            result = identified
        }
        result[.cpuGlyphAtlas] = textSystem.glyphAtlas.cpuResidency()
        return result
    }

    public func setGpuResidency(_ snapshot: WindowResidency?) {
        companions.gpu.residency = snapshot
        if snapshot == nil { removeWindowResidency(runtimeId) }
    }

    /// Rest, trim and tracked frames publish all counters from a single walk.
    /// The runtime adds fresh CPU glyph backing before publishing the pair.
    func publishGpuSnapshots(_ usage: GpuResourceUsage?) {
        let handle = companions.gpu.handle
        let sample = usage?.residencySample(
            detail: handle?.residencyDetail() ?? .owners,
            imagePages: usage?.imagePageBytes == nil ? nil : imagePacker.residencyPages(),
            glyphs: textSystem.glyphAtlas
        )
        companions.gpu.snapshot = usage
        setGpuResidency(sample?.residency)
        let residency = residencySnapshot()
        handle?.syncGpuSnapshots(ResidencySample(residency: residency, layerPools: sample?.layerPools), usage: usage)
        publishWindowResidency(residency)
    }

    @discardableResult
    private func serviceGpuRequests(
        at now: Double,
        releaseDamage: () -> Void,
        sample: () -> GpuResourceUsage?
    ) -> Bool {
        if takeReleaseDamageCopy() { releaseDamage() }
        let pending = hasPendingGpuResourceReads
        let tracking = residencyTrackingEnabled()
        guard pending || tracking || companions.gpu.allocations != nil else { return false }
        let usage = sample()
        if tracking {
            publishGpuSnapshots(usage)
        } else { setGpuResourceUsage(usage) }
        return pending && deliverGpuResourceReads(usage, at: now)
    }

    @discardableResult
    public func serviceGpuResources(_ renderer: OffscreenGPURenderer?, at now: Double) -> Bool {
        syncPrewarmShaders(renderer)
        let statusChanged = renderer.map { syncShaderStatusesFrom($0.syncElementShaderStatuses) } ?? false
        return serviceGpuRequests(at: now, releaseDamage: { renderer?.releaseDamageCopy() },
                           sample: { renderer?.gpuResourceUsage(windowID: runtimeId) }) || statusChanged
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @discardableResult
    internal func serviceGpuResources(_ renderer: MetalRenderer?, at now: Double) -> Bool {
        syncPrewarmShaders(renderer)
        let statusChanged = renderer.map { syncShaderStatusesFrom($0.syncElementShaderStatuses) } ?? false
        return serviceGpuRequests(at: now, releaseDamage: { renderer?.releaseDamageCopy() },
                           sample: { renderer?.gpuResourceUsage(windowID: runtimeId) }) || statusChanged
    }
    #endif

    #if canImport(CRuneGL)
    @discardableResult
    internal func serviceGpuResources(_ renderer: PortableGLRenderer?, at now: Double) -> Bool {
        syncPrewarmShaders(renderer)
        let statusChanged = renderer.map { syncShaderStatusesFrom($0.syncElementShaderStatuses) } ?? false
        return serviceGpuRequests(at: now, releaseDamage: { renderer?.releaseDamageCopy() },
                           sample: { renderer?.gpuResourceUsage(windowID: runtimeId) }) || statusChanged
    }
    #endif
}
