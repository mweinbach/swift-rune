import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

// MARK: - GPU Springs (gpu/springs.rs)

/// Splits wall-clock seconds into integer whole seconds and sub-second fraction
/// so `vs_springs` subtracts `(int(time.x) - int(s.start.x))` without float precision loss.
@inlinable
public func splitSpringTime(_ timeSeconds: Double) -> SIMD2<Float> {
    let clamped = max(0.0, timeSeconds)
    let whole = floor(clamped)
    let wholeInt = Int32(min(whole, Double(Int32.max)))
    let frac = Float(clamped - Double(wholeInt))
    return SIMD2<Float>(Float(wholeInt), frac)
}

/// 48-byte GPU spring track matching `SpringTrack` in `RenderShaders.shaderMSL` (`gpu/springs.wgsl`).
///
/// `kind`: `0` = settled/constant, `1` = underdamped, `2` = critically damped, `3` = overdamped.
public struct GPUSpringTrack: Sendable, Equatable {
    public var abcd: SIMD4<Float>
    public var rates: SIMD2<Float>
    public var goal: Float
    public var kind: UInt32
    public var start: SIMD2<Float>
    public var duration: Float
    public var pad: Float

    public init(
        abcd: SIMD4<Float> = .zero,
        rates: SIMD2<Float> = .zero,
        goal: Float = 0,
        kind: UInt32 = 0,
        start: SIMD2<Float> = .zero,
        duration: Float = 0
    ) {
        self.abcd = abcd
        self.rates = rates
        self.goal = goal
        self.kind = kind
        self.start = start
        self.duration = duration
        self.pad = 0
    }

    public static func constant(_ goal: Float) -> GPUSpringTrack {
        GPUSpringTrack(goal: goal, kind: 0)
    }

    /// Compiles closed-form GPU spring coefficients matching `Spring.sample(from:velocity:target:at:)`.
    public init(
        spring: Spring,
        initial: Float,
        velocity: Float = 0,
        goal: Float,
        startSeconds: Double = 0,
        epsilon: Float = 1e-4
    ) {
        let a = initial - goal
        let settle = spring.settlingDuration(from: initial, velocity: velocity, target: goal, epsilon: epsilon)
        if settle <= 0 || (abs(a) < 1e-6 && abs(velocity) < 1e-5) {
            self = .constant(goal)
            return
        }
        let omega = spring.omega
        let zeta = spring.dampingRatio
        let start = splitSpringTime(startSeconds)
        if abs(zeta - 1.0) < 1e-4 {
            let b = velocity + omega * a
            self.init(
                abcd: SIMD4<Float>(a, b, velocity, -omega * b),
                rates: SIMD2<Float>(omega, 0),
                goal: goal,
                kind: 2,
                start: start,
                duration: settle
            )
        } else if zeta < 1.0 {
            let sigma = zeta * omega
            let omegaD = omega * sqrtf(max(1e-8, 1.0 - zeta * zeta))
            let b = (velocity + sigma * a) / omegaD
            self.init(
                abcd: SIMD4<Float>(a, b, b * omegaD - sigma * a, -(a * omegaD + sigma * b)),
                rates: SIMD2<Float>(sigma, omegaD),
                goal: goal,
                kind: 1,
                start: start,
                duration: settle
            )
        } else {
            let s = sqrtf(max(1e-8, zeta * zeta - 1.0))
            let r1 = -omega * (zeta - s)
            let r2 = -omega * (zeta + s)
            let c1 = (velocity - r2 * a) / (r1 - r2)
            let c2 = a - c1
            self.init(
                abcd: SIMD4<Float>(c1, c2, r1, r2),
                rates: .zero,
                goal: goal,
                kind: 3,
                start: start,
                duration: settle
            )
        }
    }

    /// Wall-clock timestamp (`start + duration`) when the track settles (`0` if already constant).
    public func settleAt() -> Double {
        if kind == 0 || duration <= 0 {
            return 0
        }
        return Double(Int32(start.x)) + Double(start.y) + Double(duration)
    }

    /// CPU mirror of `spring_sample` in `gpu/springs.wgsl`.
    public func sample(at timeSeconds: Double) -> (position: Float, velocity: Float) {
        let now = splitSpringTime(timeSeconds)
        let whole = Float(Int32(now.x) - Int32(start.x))
        let t = max(whole + (now.y - start.y), 0.0)
        if kind == 0 || t >= duration {
            return (goal, 0.0)
        }
        if kind == 1 {
            let e = expf(-rates.x * t)
            let co = cosf(rates.y * t)
            let si = sinf(rates.y * t)
            return (
                goal + e * (abcd.x * co + abcd.y * si),
                e * (abcd.z * co + abcd.w * si)
            )
        }
        if kind == 2 {
            let e = expf(-rates.x * t)
            return (
                goal + (abcd.x + abcd.y * t) * e,
                (abcd.z + abcd.w * t) * e
            )
        }
        let e1 = expf(max(-87.0, abcd.z * t))
        let e2 = expf(max(-87.0, abcd.w * t))
        return (
            goal + abcd.x * e1 + abcd.y * e2,
            abcd.x * abcd.z * e1 + abcd.y * abcd.w * e2
        )
    }
}

/// 144-byte GPU spring node (`x`, `y`, `opacity`) evaluated per instance in `vs_springs`.
public struct GPUSpringNode: Sendable, Equatable {
    public var x: GPUSpringTrack
    public var y: GPUSpringTrack
    public var opacity: GPUSpringTrack

    public init(
        x: GPUSpringTrack = GPUSpringTrack(),
        y: GPUSpringTrack = GPUSpringTrack(),
        opacity: GPUSpringTrack = GPUSpringTrack(goal: 1)
    ) {
        self.x = x
        self.y = y
        self.opacity = opacity
    }

    public func settleAt() -> Double {
        max(x.settleAt(), max(y.settleAt(), opacity.settleAt()))
    }
}

// MARK: - Gaussian Layer Blur Math (`render/layer_blur.rs`)

public enum LayerBlurConstants {
    public static let maxSigma: Float = 64.0
    public static let maxTaps: Int = ShaderConstants.LAYER_BLUR_TAPS
    public static let maxReduction: Int = 8
}

/// Bilinear-reduced symmetric Gaussian tap kernel for `layer_blur_fs`.
public struct LayerBlurKernel: Sendable, Equatable {
    public let reduction: Int
    public let reductionScale: SIMD2<Float>
    public let reducedSize: (width: Int, height: Int)
    /// Pairs `(offsetInWorkTexels, weight)`. Index `0` is center `(0, w0)`.
    public let taps: [SIMD2<Float>]
    public let verticalTaps: [SIMD2<Float>]

    public static func == (lhs: LayerBlurKernel, rhs: LayerBlurKernel) -> Bool {
        lhs.reduction == rhs.reduction
            && lhs.reductionScale == rhs.reductionScale
            && lhs.reducedSize.width == rhs.reducedSize.width
            && lhs.reducedSize.height == rhs.reducedSize.height
            && lhs.taps == rhs.taps
            && lhs.verticalTaps == rhs.verticalTaps
    }

    public init(
        reduction: Int,
        reductionScale: SIMD2<Float> = SIMD2<Float>(1, 1),
        reducedSize: (width: Int, height: Int) = (0, 0),
        taps: [SIMD2<Float>],
        verticalTaps: [SIMD2<Float>]? = nil
    ) {
        self.reduction = reduction
        self.reductionScale = reductionScale
        self.reducedSize = reducedSize
        self.taps = taps
        self.verticalTaps = verticalTaps ?? taps
    }

    public static func make(sigma: Float) -> LayerBlurKernel {
        let clamped = max(layerBlurSigma(sigma), 0.001)
        let reduction = min(max(clamped / 3.0, 1.0), Float(LayerBlurConstants.maxReduction))
        let variance = (reduction * reduction - 1.0) * 0.25
        let eff = sqrt(max(1e-6, clamped * clamped - variance)) / reduction
        let taps = makeAxisTaps(effectiveSigma: eff)
        return LayerBlurKernel(
            reduction: max(1, Int(ceilf(reduction))),
            reductionScale: SIMD2<Float>(reduction, reduction),
            reducedSize: (0, 0),
            taps: taps,
            verticalTaps: taps
        )
    }

    public static func make(sigma: Float, width: Int, height: Int) -> LayerBlurKernel {
        make(sigma: sigma, size: SIMD2(Float(max(1, width)), Float(max(1, height))))
    }

    static func make(sigma: Float, size: SIMD2<Float>) -> LayerBlurKernel {
        let clamped = max(layerBlurSigma(sigma), 0.001)
        let reduction = min(max(clamped / 3.0, 1.0), Float(LayerBlurConstants.maxReduction))
        let w = size.x
        let h = size.y
        let rw = max(1, Int(ceilf(w / reduction)))
        let rh = max(1, Int(ceilf(h / reduction)))
        let sx = w / Float(rw)
        let sy = h / Float(rh)
        let vx = (sx * sx - 1.0) * 0.25
        let vy = (sy * sy - 1.0) * 0.25
        let ex = sqrt(max(1e-6, clamped * clamped - vx)) / sx
        let ey = sqrt(max(1e-6, clamped * clamped - vy)) / sy
        return LayerBlurKernel(
            reduction: (Float(rw) != w || Float(rh) != h) ? max(2, Int(ceilf(max(sx, sy)))) : 1,
            reductionScale: SIMD2<Float>(sx, sy),
            reducedSize: (rw, rh),
            taps: makeAxisTaps(effectiveSigma: ex),
            verticalTaps: makeAxisTaps(effectiveSigma: ey)
        )
    }

    private static func makeAxisTaps(effectiveSigma: Float) -> [SIMD2<Float>] {
        if effectiveSigma < 0.05 {
            return [SIMD2<Float>(0, 1)]
        }
        let radius = min(Int(ceilf(effectiveSigma * 3.0)), LayerBlurConstants.maxTaps * 2 - 2)
        var rawWeights = [Float](repeating: 0, count: radius + 1)
        let invTwoVar = 0.5 / (effectiveSigma * effectiveSigma)
        var total: Float = 1.0
        rawWeights[0] = 1.0
        if radius >= 1 {
            for k in 1...radius {
                let w = expf(-Float(k * k) * invTwoVar)
                rawWeights[k] = w
                total += 2.0 * w
            }
        }
        for k in 0...radius {
            rawWeights[k] /= total
        }
        var taps: [SIMD2<Float>] = [SIMD2<Float>(0, rawWeights[0])]
        var i = 1
        while i <= radius && taps.count < LayerBlurConstants.maxTaps {
            if i + 1 <= radius {
                let w1 = rawWeights[i]
                let w2 = rawWeights[i + 1]
                let w = w1 + w2
                if w > 1e-6 {
                    let offset = Float(i) + w2 / w
                    taps.append(SIMD2<Float>(offset, w))
                }
                i += 2
            } else {
                if rawWeights[i] > 1e-6 {
                    taps.append(SIMD2<Float>(Float(i), rawWeights[i]))
                }
                i += 1
            }
        }
        return taps
    }
}

// MARK: - Backdrop Blur Constants & Level Schedule (`render/backdrop_blur.rs`)

public enum BackdropBlurSchedule {
    public static let mips: Int = 7
    public static let slotBytes: UInt64 = 256
    public static let slotsPerRecord: Int = mips + 1
    public static let step: Int = 1 << (mips - 1) // 64
    public static let sigmas: [Float] = [1.58, 4.53, 9.62, 19.51, 39.15, 78.36, 156.2]

    /// Computes the next uniform-slot capacity for `count` blur records without exceeding
    /// `maxBufferSize` or the `UInt32` dynamic-offset range (`backdrop_blur::target_capacity`, `#1800`).
    public static func targetCapacity(current: Int, count: Int, maxBufferSize: UInt64) -> Int {
        if count <= current { return current }
        let stride = UInt64(slotsPerRecord) * slotBytes
        let maxCap = Int(min(maxBufferSize, UInt64(UInt32.max)) / stride)
        var nextPow2 = 1
        while nextPow2 < count && nextPow2 <= (Int.max >> 1) {
            nextPow2 <<= 1
        }
        let wanted = nextPow2 >= count ? nextPow2 : Int.max
        return max(min(max(wanted, MAX_BACKDROP_BLURS), maxCap), current)
    }

    public static func targetCapacity(needed: Int) -> Int {
        targetCapacity(current: 0, count: needed, maxBufferSize: UInt64(UInt32.max))
    }

    /// Packed 64-byte uniform buffer matching `BlurLevel` in `backdrop_blur.wgsl` / `backdrop_composite.wgsl`.
    public struct Uniforms: Sendable, Equatable {
        public var w: SIMD4<Float>
        public var region: SIMD4<Float>
        public var map: SIMD4<Float>
        public var place: SIMD4<Float>

        public init(
            w: SIMD4<Float> = .zero,
            region: SIMD4<Float> = .zero,
            map: SIMD4<Float> = .zero,
            place: SIMD4<Float> = .zero
        ) {
            self.w = w
            self.region = region
            self.map = map
            self.place = place
        }
    }

    public struct LevelStep: Sendable, Equatable {
        public let level: Int
        public let blend: Float
    }

    /// Maps `(sigma, top)` to the up-chain start level `n` (`1...top`, running `n + 1` down passes
    /// and `n` up passes) and the variance-linear crossfade share of level `n` (`render/backdrop_blur.rs`).
    public static func levels(sigma: Float, top: Int = mips - 1) -> (count: Int, topBlend: Float) {
        let maxTop = min(max(top, 1), sigmas.count - 1)
        let s = min(max(sigma, sigmas[0]), sigmas[maxTop])
        let n = (1...maxTop).first(where: { s <= sigmas[$0] }) ?? maxTop
        let a = sigmas[n - 1]
        let b = sigmas[n]
        let share = min(max((s * s - a * a) / (b * b - a * a), 0.0), 1.0)
        return (n, share)
    }
}

#if canImport(Metal)
@preconcurrency import Metal
import RuneStaging

// MARK: - GPU Spring Bindings

/// Holds device buffers `(spring_nodes, spring_ids)` and tracks active GPU spring settle deadline.
public final class GPUSpringBindings {
    public private(set) var nodes: [GPUSpringNode]
    public private(set) var ids: [UInt32]
    public private(set) var nodesBuffer: MTLBuffer?
    public private(set) var idsBuffer: MTLBuffer?
    public private(set) var settleAt: Double

    public init(device: MTLDevice, nodes: [GPUSpringNode] = [], ids: [UInt32] = []) {
        self.nodes = nodes
        self.ids = ids
        self.settleAt = nodes.reduce(0.0) { max($0, $1.settleAt()) }
        rebuildBuffers(device: device)
    }

    public func hasActiveMotion(at timeSeconds: Double) -> Bool {
        settleAt > timeSeconds
    }

    public func update(device: MTLDevice, nodes: [GPUSpringNode], ids: [UInt32]) {
        self.nodes = nodes
        self.ids = ids
        self.settleAt = nodes.reduce(0.0) { max($0, $1.settleAt()) }
        rebuildBuffers(device: device)
    }

    /// Updates a single spring node in-place without regenerating instance buffers.
    public func updateNode(index: Int, node: GPUSpringNode) {
        guard index >= 0 && index < nodes.count else { return }
        nodes[index] = node
        settleAt = nodes.reduce(0.0) { max($0, $1.settleAt()) }
        if let buf = nodesBuffer {
            let offset = index * MemoryLayout<GPUSpringNode>.stride
            if offset + MemoryLayout<GPUSpringNode>.stride <= buf.length {
                let ptr = buf.contents().advanced(by: offset).assumingMemoryBound(to: GPUSpringNode.self)
                ptr.pointee = node
            }
        }
    }

    private func rebuildBuffers(device: MTLDevice) {
        let nodeBytes = max(1, nodes.count) * MemoryLayout<GPUSpringNode>.stride
        if !nodes.isEmpty {
            if let existing = nodesBuffer, existing.length >= nodeBytes {
                nodes.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(existing.contents(), base, nodes.count * MemoryLayout<GPUSpringNode>.stride)
                    }
                }
            } else {
                nodesBuffer = nodes.withUnsafeBytes { raw in
                    device.makeBuffer(bytes: raw.baseAddress!, length: nodeBytes, options: .storageModeShared)
                }
            }
        }
        let idBytes = max(1, ids.count) * MemoryLayout<UInt32>.stride
        if !ids.isEmpty {
            if let existing = idsBuffer, existing.length >= idBytes {
                ids.withUnsafeBytes { raw in
                    if let base = raw.baseAddress {
                        memcpy(existing.contents(), base, ids.count * MemoryLayout<UInt32>.stride)
                    }
                }
            } else {
                idsBuffer = ids.withUnsafeBytes { raw in
                    device.makeBuffer(bytes: raw.baseAddress!, length: idBytes, options: .storageModeShared)
                }
            }
        }
    }
}

// MARK: - Layer Target Pool & LRU Cache (`render/layers.rs` + `#819`)

public struct LayerTextureSlot {
    public let texture: MTLTexture
    public let width: Int
    public let height: Int
    public let byteSize: Int
    public var lastUsedFrame: UInt64

    public init(texture: MTLTexture, lastUsedFrame: UInt64 = 0) {
        self.texture = texture
        self.width = texture.width
        self.height = texture.height
        self.byteSize = texture.width * texture.height * Self.bytesPerPixel(texture.pixelFormat)
        self.lastUsedFrame = lastUsedFrame
    }

    static func bytesPerPixel(_ format: MTLPixelFormat) -> Int {
        switch format {
        case .rgba16Float: 8
        case .rgba32Float: 16
        default: 4
        }
    }
}

public struct LayerDrawPlan: Sendable, Equatable {
    public var targetIndex: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var originX: Float
    public var originY: Float
    public var cacheKey: UInt64
    public var cacheable: Bool
    public var drawIndices: [Int]
}

private extension Array {
    mutating func swapRemove(_ index: Int) -> Element {
        let lastIndex = count - 1
        if index != lastIndex {
            swapAt(index, lastIndex)
        }
        return removeLast()
    }
}

/// A caller can hold an encoded command buffer without submitting it. Resources it references
/// may be reused on the same queue after commit, or on any queue after completion.
private final class MetalLayerSubmission: @unchecked Sendable {
    weak var command: MTLCommandBuffer?
    private let lock = NSLock()
    private var completed = false

    init(_ buffer: MTLCommandBuffer) {
        command = buffer
        buffer.addCompletedHandler { [weak self] finished in
            guard let self else { return }
            lock.lock()
            completed = finished.status == .completed
            lock.unlock()
        }
    }

    func canFollow(on queue: MTLCommandQueue?, command next: MTLCommandBuffer? = nil) -> Bool {
        if let command {
            if command === next { return true }
            switch command.status {
            case .completed: return true
            case .committed, .scheduled: return command.commandQueue === queue
            default: return false
            }
        }
        lock.lock()
        defer { lock.unlock() }
        return completed
    }
}

/// Manages bounded SDR or floating-point layer render targets, monolithic and tiled LRU layer caching, and `#819` GPU give-back on rest.
public final class LayersPool {
    let shadowMasks = MetalShadowMasks()
    let blurAtlas = MetalBlurAtlas()
    private let cpu = RenderHeapStorage(RenderHeapStorage.layers)
    var cpuGaugeBytes: Int { cpu.bytes }

    private func syncCpuGauge() {
        var bytes = DamageMemory.bytes(targetSlots) + DamageMemory.bytes(preparedScopes)
        bytes += DamageMemory.bytes(preparedCutouts) + DamageMemory.bytes(retainedList)
        bytes += DamageMemory.bytes(spare) + DamageMemory.bytes(inUse)
        bytes += DamageMemory.bytes(planSlotHeld) + DamageMemory.bytes(planner.dispositions)
        bytes += RenderHeapStorage.mapBytes(resident) + RenderHeapStorage.mapBytes(residentTiles)
        bytes += RenderHeapStorage.mapBytes(beginInstanceToScopeIndex) + blurAtlas.cpuBytes
        cpu.set(bytes)
    }

    func advanceLayerAge() {
        frameNumber &+= 1
        guard !spare.isEmpty, frameNumber & 15 == 0 else { return }
        let previous = spare.count
        spare.removeAll { frameNumber &- $0.lastUsedFrame >= LayerPoolLimits.spareTrimGraceFrames }
        if let grace = sparePolicy.excessTrimGraceFrames {
            while spare.count > LayerPoolLimits.warmSpareTargets,
                  let oldest = spare.indices.min(by: { spare[$0].lastUsedFrame < spare[$1].lastUsedFrame }),
                  frameNumber &- spare[oldest].lastUsedFrame >= grace {
                _ = spare.swapRemove(oldest)
            }
        }
        guard spare.count < previous else { return }
        if spare.isEmpty && retainedList.isEmpty && inUse.isEmpty &&
            tiles.liveCount == 0 && tiles.retainedCount == 0 && !targetSlots.contains(where: { $0 != nil }) {
            descriptors.trim(all: true)
        }
        syncCpuGauge()
    }
    public struct TargetEntry {
        public var slot: LayerTextureSlot
        public var contentSize: SIMD2<Float>
        public var cache: (UInt64, UInt64)?
        public var blurPasses: Int = 0
        var blur: MetalLayerBlurScratch?
        var bytes: Int { slot.byteSize + (blur?.textureBytes ?? 0) }
        var rendered: LayerRenderReuse.Stamp = .zero
    }

    public private(set) var cacheBudgetBytes: Int = Int(DEFAULT_LAYER_CACHE_BUDGET)
    private var budgetSync = LayerPolicy.BudgetSync.automatic(applied: UInt64(DEFAULT_LAYER_CACHE_BUDGET))
    private(set) var layerFormat: MTLPixelFormat = .rgba16Float
    var layerBytesPerPixel: UInt64 { UInt64(LayerTextureSlot.bytesPerPixel(layerFormat)) }
    var sparePolicy: SparePolicy = .standard
    private var spareBudgetBytes: Int { Int(sparePolicy.maxBytesForBpp(layerBytesPerPixel)) }

    /// A format change retires every dependent target, including parked layers
    /// and tiles. Publish the empty set before the next runtime cache walk.
    func selectLayerFormat(_ format: MTLPixelFormat) {
        guard layerFormat != format else { return }
        giveBack(all: true)
        layerFormat = format
        if let automatic = budgetSync.step(observed: UInt64(cacheBudgetBytes), bpp: layerBytesPerPixel) {
            cacheBudgetBytes = Int(automatic)
        }
        planSlotHeld.removeAll()
    }
    public private(set) var frameNumber: UInt64 = 0
    public private(set) var peakBytes: UInt64 = 0
    public var planner = LayerPlanner()
    /// Compiled `El.shader` pipelines (bounded LRU, `element_shader::Cache`), created on first use.
    var elementShaderCache: MetalElementShaderCache?
    var elementShaderWake: Waker?
    var syncElementShaders = false

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        blurAtlas.collectGpuResources(into: &usage)
        shadowMasks.collectGpuResources(into: &usage)
        for case let entry? in targetSlots {
            usage.add(entry.slot.texture, to: .layerTargetsLive)
            entry.blur?.collect(into: &usage)
        }
        for slot in inUse { usage.add(slot.texture, to: .layerTargetsLive) }
        for entry in retainedList {
            usage.add(entry.slot.texture, to: .layerTargetsRetained)
            entry.blur?.collect(into: &usage)
        }
        for slot in spare { usage.add(slot.texture, to: .layerTargetsSpare) }
        tiles.collectGpuResources(into: &usage)
        descriptors.collect(into: &usage)
    }

    public var spareCount: Int { spare.count }
    public var retainedCount: Int { retainedList.count + tiles.retainedCount }
    public var inUseCount: Int {
        managedByPlanner
            ? targetSlots.reduce(0) { $0 + ($1 != nil ? 1 : 0) } + inUse.count + tiles.liveCount
            : inUse.count
    }

    private var targetSlots: [TargetEntry?] = []
    private var preparedScopes: [LayerPlanScope] = []
    private(set) var preparedCutouts: [InlineCutoutDraw] = []

    func cutoutIndex(at scope: Int) -> Int? {
        guard preparedScopes.indices.contains(scope),
              case .root(let index) = preparedScopes[scope].inlineCutout else { return nil }
        return Int(index)
    }
    private var retainedList: [TargetEntry] = []
    private var spare: [LayerTextureSlot] = []
    private var inUse: [LayerTextureSlot] = []
    private var managedByPlanner: Bool = false
    private var extraInUseBytes: Int = 0
    private final class CacheOwner {}
    private let cacheOwner = CacheOwner()
    private weak var tracker: ResidentLayerTracker?
    private var hasRuntime = false
    private var resident: [UInt64: UInt64] = [:]
    private var residentTiles: [UInt64: ResidentTileEntry] = [:]
    private let tiles = MetalLayerTiles()
    private let descriptors = MetalLayerSlabs()
    var descriptorWrites: UInt64 { descriptors.writes }
    var descriptorSkips: UInt64 { descriptors.skips }
    var descriptorLanes: Int { descriptors.laneCount }

    func beginLayerDescriptors(device: MTLDevice, command: MTLCommandBuffer,
                               context: LayerDescriptorContext) -> MetalLayerDescriptorFrame? {
        descriptors.begin(device: device, command: command, dispositions: planner.dispositions,
                          tiles: tiles.liveCount, context: context)
    }

    private var layerImages = LayerImageDependencies()
    private var admittedLayer = false
    weak var drawingQueue: MTLCommandQueue?
    private var previousSubmission: MetalLayerSubmission?
    private(set) var planRevision: UInt64 = 0
    private var keptPlan: (key: LayerPlanGuard, revision: UInt64)?
    private(set) var keptFrames: UInt64 = 0
    private var planSlotHeld: [LayerHeld?] = []
    private var lastLayerCount: Int = 0
    private var beginInstanceToScopeIndex: [Int: Int] = [:]

    private var retainedHits: UInt64 = 0
    private var retainedMisses: UInt64 = 0
    private var evictions: UInt64 = 0
    private var allocations: UInt64 = 0
    private var lastFrameExtraPasses: Int = 0

    public init(cacheBudgetBytes: Int = Int(DEFAULT_LAYER_CACHE_BUDGET)) {
        self.cacheBudgetBytes = max(0, cacheBudgetBytes)
    }

    deinit {
        tracker?.release(cacheOwner)
    }

    public func registerTracker(_ next: ResidentLayerTracker?) {
        if tracker !== next || hasRuntime != (next != nil) {
            tracker?.release(cacheOwner)
            giveBack(all: true)
            tracker = next
            hasRuntime = next != nil
        }
        if next?.acquire(for: cacheOwner) == true {
            next?.publish(resident, tiles: residentTiles, from: cacheOwner)
            publishAvailability()
        }
    }

    func canUseTextures(in command: MTLCommandBuffer?) -> Bool {
        previousSubmission?.canFollow(on: command?.commandQueue ?? drawingQueue, command: command) != false
    }

    func recordUse(of command: MTLCommandBuffer) {
        guard previousSubmission?.command !== command else { return }
        previousSubmission = MetalLayerSubmission(command)
        publishAvailability()
    }

    func discardUnorderedSubmission() {
        giveBack(all: true)
        previousSubmission = nil
        publishAvailability()
    }

    private func publishAvailability() {
        if let previousSubmission, let queue = drawingQueue {
            tracker?.setAvailability({ previousSubmission.canFollow(on: queue) }, from: cacheOwner)
        } else {
            tracker?.setAvailability(nil, from: cacheOwner)
        }
    }

    /// A prebuilt frame can only omit children that this pool can still draw.
    func missingLayer(in frame: RenderFrame) -> UInt64? {
        frame.elidedLayers.first { required in
            guard frame.residentTracker != nil, tracker === frame.residentTracker,
                  resident[required.node] == required.signature,
                  frame.instances.indices.contains(required.index) else { return true }
            guard let entry = residentTiles[required.node] else { return false }
            let item = frame.instances[required.index], clip = item.clip, r = item.rect
            let visible = SIMD4(max(0, clip.x), max(0, clip.y), min(Float(frame.width), clip.z), min(Float(frame.height), clip.w))
            return !entry.covers(signature: required.signature,
                edges: SIMD4(r.x, r.y, r.x + r.z, r.y + r.w), visible: visible)
        }?.node
    }

    public func recordExtraPass(_ count: Int = 1) {
        lastFrameExtraPasses += max(0, count)
    }

    public func recordCacheMiss() {
        retainedMisses &+= 1
    }

    public func setCacheBudget(_ bytes: Int) {
        planRevision &+= 1
        cacheBudgetBytes = max(0, bytes)
        budgetSync = .explicit
        tiles.retire { spare.append($0) }
        let targetCachedBytes = targetSlots.reduce(0) { $0 + (($1?.cache != nil) ? ($1?.bytes ?? 0) : 0) }
        let retainedBytes = retainedList.reduce(0) { $0 + $1.bytes }
        if targetCachedBytes + retainedBytes + tiles.bytes > cacheBudgetBytes {
            for sIdx in targetSlots.indices {
                if let entry = targetSlots[sIdx], entry.cache != nil {
                    retainedList.append(entry)
                    targetSlots[sIdx] = nil
                }
            }
        }
        evictRetainedToBudget()
        syncResidentCaches(into: tracker)
    }

    private func currentHeldBytes() -> Int {
        let targetsTotal = targetSlots.reduce(0) { $0 + ($1?.bytes ?? 0) }
        let retainedTotal = retainedList.reduce(0) { $0 + $1.bytes }
        let spareTotal = spare.reduce(0) { $0 + $1.byteSize }
        let inUseTotal = inUse.reduce(0) { $0 + $1.byteSize }
        if managedByPlanner {
            return targetsTotal + retainedTotal + spareTotal + inUseTotal + extraInUseBytes + tiles.bytes + blurAtlas.bytes
        }
        return inUseTotal + retainedTotal + extraInUseBytes
    }

    private func updatePeakBytes() {
        let total = UInt64(max(0, currentHeldBytes()))
        if total > peakBytes {
            peakBytes = total
        }
    }

    public func beginFrame() {
        advanceLayerAge()
        lastFrameExtraPasses = 0
        releaseInUse()
        if managedByPlanner {
            peakBytes = 0
            updatePeakBytes()
        } else {
            let retainedTotal = retainedList.reduce(0) { $0 + $1.bytes }
            peakBytes = UInt64(max(0, retainedTotal))
        }
    }

    /// Remember only settled plans. A newly admitted cache changes a
    /// render into a hit on the next scan, and tiles have independent
    /// residency, placement and visibility rules.
    func rememberLayerPlan(_ key: LayerPlanGuard?) {
        guard let key, !preparedScopes.isEmpty, !preparedScopes.contains(where: { $0.blur > 0 }), tiles.active.isEmpty,
              targetSlots.count == preparedScopes.count,
              planner.dispositions.count == preparedScopes.count else {
            keptPlan = nil
            return
        }
        keptPlan = (key, planRevision)
    }

    func keepLayerPlan(_ key: LayerPlanGuard?, tracker next: ResidentLayerTracker?) -> Bool {
        guard let key, let keptPlan, key == keptPlan.key,
              planRevision == keptPlan.revision, tracker === next,
              hasRuntime == (next != nil), tiles.active.isEmpty,
              targetSlots.count == preparedScopes.count,
              planner.dispositions.count == preparedScopes.count else { return false }
        for (index, disposition) in planner.dispositions.enumerated() {
            switch disposition {
            case .skip, .inline: continue
            case .cached(_, let cache):
                guard let key = cache, let held = targetSlots[index]?.cache,
                      key == held else { return false }
            case .render(_, let cache):
                guard cache == nil, let target = targetSlots[index], target.cache == nil else { return false }
            }
        }
        registerTracker(next)
        releaseInUse()
        advanceLayerAge()
        keptFrames &+= 1
        lastFrameExtraPasses = 0
        peakBytes = 0
        for (index, disposition) in planner.dispositions.enumerated() {
            switch disposition {
            case .skip, .inline: continue
            case .cached:
                retainedHits &+= 1
                targetSlots[index]?.slot.lastUsedFrame = frameNumber
            case .render:
                targetSlots[index]?.slot.lastUsedFrame = frameNumber
            }
        }
        updatePeakBytes()
        return true
    }

    public func endFrame() {
        defer { syncCpuGauge() }
        shadowMasks.endFrame()
        releaseInUse()
    }

    func splitsLayer(_ range: Range<Int>, restoringInlineClips: Bool = false) -> Bool {
        guard restoringInlineClips else { return LayerScopeScan.splitsLayer(range, scopes: preparedScopes) }
        for (i, layer) in preparedScopes.enumerated() {
            let begin = Int(layer.begin), end = Int(layer.end)
            let enters = begin < range.lowerBound && range.lowerBound <= end
            let leaves = begin < range.upperBound && range.upperBound <= end
            if enters || leaves {
                guard enters && leaves, planner.dispositions.indices.contains(i),
                      planner.dispositions[i] == .inline else { return true }
            }
        }
        return false
    }

    public func scopeIndex(forBeginInstance index: Int) -> Int? {
        beginInstanceToScopeIndex[index]
    }

    public func targetEntry(at scopeIndex: Int) -> TargetEntry? {
        guard scopeIndex >= 0 && scopeIndex < targetSlots.count else { return nil }
        return targetSlots[scopeIndex]
    }

    /// Re-evaluate atlas dependencies even when an unchanged instance
    /// stream can use the previous layer plan. An unsubmitted, failed or
    /// differently ordered command invalidates the pool in selectCache.
    func renderStamps(in frame: RenderFrame, directImages: Bool) -> [LayerRenderReuse.Stamp] {
        LayerRenderReuse.signatures(frame, scopes: preparedScopes,
            format: MetalLayerFormat.asGpu(layerFormat), directImages: directImages,
            dispositions: planner.dispositions)
    }

    func renderedTarget(at index: Int, stamps: [LayerRenderReuse.Stamp]) -> TargetEntry? {
        guard stamps.indices.contains(index), stamps[index] != .zero,
              let entry = targetEntry(at: index), entry.rendered == stamps[index],
              entry.cache == nil else { return nil }
        return entry
    }

    func setRendered(_ stamp: LayerRenderReuse.Stamp, at index: Int) {
        if targetSlots.indices.contains(index) { targetSlots[index]?.rendered = stamp }
    }

    func clearRendered() {
        blurAtlas.clearRendered()
        shadowMasks.trim(all: true)
        keptPlan = nil
        for i in targetSlots.indices { targetSlots[i]?.rendered = .zero }
    }

    func blurScratch(at index: Int?) -> MetalLayerBlurScratch {
        guard let index, targetSlots.indices.contains(index), targetSlots[index] != nil else {
            return MetalLayerBlurScratch()
        }
        if let current = targetSlots[index]?.blur { return current }
        let made = MetalLayerBlurScratch()
        targetSlots[index]?.blur = made
        return made
    }

    func recordBlur(at index: Int?, passes: Int, created: UInt64) {
        allocations &+= created
        recordExtraPass(passes)
        if let index, targetSlots.indices.contains(index) {
            targetSlots[index]?.blurPasses = passes
        }
        updatePeakBytes()
    }

    func trimBlurScratch(all: Bool) {
        for index in targetSlots.indices where targetSlots[index]?.blur != nil {
            let hit: Bool
            if planner.dispositions.indices.contains(index), case .cached = planner.dispositions[index] {
                hit = true
            } else {
                hit = false
            }
            if all || hit {
                targetSlots[index]?.blur = nil
                targetSlots[index]?.blurPasses = 0
            } else {
                targetSlots[index]?.blur?.trim()
            }
        }
        for index in retainedList.indices {
            retainedList[index].blur = nil
            retainedList[index].blurPasses = 0
        }
    }

    public func updateTargetTexture(at scopeIndex: Int, texture: MTLTexture) {
        guard scopeIndex >= 0 && scopeIndex < targetSlots.count, var entry = targetSlots[scopeIndex] else { return }
        entry.slot = LayerTextureSlot(texture: texture, lastUsedFrame: frameNumber)
        entry.rendered = .zero
        targetSlots[scopeIndex] = entry
        updatePeakBytes()
    }

    public func syncResidentCaches(into tracker: ResidentLayerTracker?) {
        guard self.tracker === tracker else { return }
        resident.removeAll(keepingCapacity: true)
        for entry in retainedList {
            if let (node, sig) = entry.cache {
                resident[node] = sig
            }
        }
        for entry in targetSlots {
            if let (node, sig) = entry?.cache {
                resident[node] = sig
            }
        }
        residentTiles = tiles.residentEntries()
        for (key, entry) in residentTiles { resident[key] = entry.signature }
        layerImages.trim(retaining: resident)
        tracker?.publish(resident, tiles: residentTiles, from: cacheOwner)
    }

    func tiledLayer(at index: Int) -> MetalLayerTiles.Active? { tiles.active[index] }

    func finishTiles(at scopeIndex: Int) {
        guard tiles.active[scopeIndex]?.encoded == false else { return }
        tiles.finish(scope: scopeIndex)
        admittedLayer = true
        syncResidentCaches(into: tracker)
    }

    func recordImages(in frame: RenderFrame, direct: Bool) {
        guard admittedLayer else { return }
        admittedLayer = false
        if direct || frame.residentTracker == nil {
            layerImages.record(frame, direct: direct, resident: resident)
        }
    }

    func validateImages(in frame: RenderFrame) {
        invalidateImages(layerImages.changed(in: frame))
    }

    func invalidateImages(_ pages: Set<Int>?) {
        if hasRuntime && pages == nil {
            giveBack(all: false, residentCaches: false)
            return
        }
        let affected = layerImages.affected(by: pages)
        guard !affected.isEmpty else { return }
        planRevision &+= 1
        tiles.retire { spare.append($0) }
        evictions &+= UInt64(tiles.drop(where: { affected[$0.key.node] == $0.key.signature },
                                      recycle: { spare.append($0) }))
        for index in targetSlots.indices {
            guard let entry = targetSlots[index], let (node, signature) = entry.cache,
                  affected[node] == signature else { continue }
            spare.append(entry.slot)
            targetSlots[index] = nil
            evictions &+= 1
        }
        for index in retainedList.indices.reversed() {
            guard let (node, signature) = retainedList[index].cache,
                  affected[node] == signature else { continue }
            spare.append(retainedList.swapRemove(index).slot)
            evictions &+= 1
        }
        trimSpare(budget: spareBudgetBytes)
        syncResidentCaches(into: tracker)
    }

    func finishCachedLayer(at scopeIndex: Int, node: UInt64, signature: UInt64) {
        guard targetSlots.indices.contains(scopeIndex), targetSlots[scopeIndex] != nil else { return }
        admittedLayer = true
        targetSlots[scopeIndex]?.cache = (node, signature)
        resident[node] = signature
        tracker?.markResident(nodeId: node, signature: signature, from: cacheOwner)
    }

    private static func turnedBounds(_ r: SIMD4<Float>, angle: Float, pivot: SIMD2<Float>) -> SIMD4<Float> {
        let sn = sinf(angle)
        let c = cosf(angle)
        var out = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
        let corners: [(Float, Float)] = [(r.x, r.y), (r.z, r.y), (r.x, r.w), (r.z, r.w)]
        for (x, y) in corners {
            let dx = x - pivot.x
            let dy = y - pivot.y
            let qx = pivot.x + c * dx - sn * dy
            let qy = pivot.y + sn * dx + c * dy
            out.x = min(out.x, qx)
            out.y = min(out.y, qy)
            out.z = max(out.z, qx)
            out.w = max(out.w, qy)
        }
        return out
    }

    public func preparePlan(instances: [RenderInstance], viewport: SIMD2<Float>, isolate: Bool = true) {
        prepareLayers(device: nil, instances: instances, viewport: viewport, isolate: isolate, tracker: nil)
    }

    public func prepareLayers(
        device: MTLDevice?,
        instances: [RenderInstance],
        viewport: SIMD2<Float>,
        isolate: Bool = true,
        tracker: ResidentLayerTracker? = nil,
        motionBlurs: [LayerMotionBlurDraw] = [],
        dropShadows: [LayerDropShadowDraw] = [],
        surfacePositions: [UInt32] = []
    ) {
        prepareLayers(device: device, instances: instances, viewport: viewport,
                      isolate: isolate, tracker: tracker, motionBlurs: motionBlurs,
                      dropShadows: dropShadows, surfacePositions: surfacePositions,
                      inlineCutouts: { _ in [] })
    }

    func prepareLayers(
        device: MTLDevice?,
        instances: [RenderInstance],
        viewport: SIMD2<Float>,
        isolate: Bool,
        tracker: ResidentLayerTracker?,
        motionBlurs: [LayerMotionBlurDraw],
        dropShadows: [LayerDropShadowDraw],
        surfacePositions: [UInt32],
        atlasFormat: MTLPixelFormat? = nil,
        inlineCutouts: (inout [LayerPlanScope]) -> [InlineCutoutDraw]
    ) {
        // Mirrors `Renderer::prepare_layers` + `commit` + `paint_layers` (`layers.rs:336-634`).
        managedByPlanner = true
        registerTracker(tracker)
        planRevision &+= 1
        tiles.retire { spare.append($0) }
        releaseInUse()
        advanceLayerAge()
        lastFrameExtraPasses = 0
        peakBytes = 0
        updatePeakBytes()

        for sIdx in targetSlots.indices {
            if let entry = targetSlots[sIdx], entry.cache != nil {
                retainedList.append(entry)
                targetSlots[sIdx] = nil
            }
        }

        var retainedKeys = [UInt64: UInt64](minimumCapacity: retainedList.count)
        for entry in retainedList {
            if let key = entry.cache { retainedKeys[key.0] = key.1 }
        }
        let scan = LayerScopeScan(instances: instances, viewport: viewport,
                                  retained: retainedKeys, motionBlurs: motionBlurs, dropShadows: dropShadows)
        beginInstanceToScopeIndex = scan.indices
        var scopes = scan.scopes
        preparedCutouts = inlineCutouts(&scopes)
        preparedScopes = scopes
        if let device {
            let consumed = blurAtlas.prepare(device: device, scopes: scopes, effects: scan.effects,
                surfacePositions: surfacePositions, format: layerFormat, root: atlasFormat ?? layerFormat,
                viewport: SIMD2(UInt32(exactly: viewport.x.rounded(.up)) ?? 0,
                                UInt32(exactly: viewport.y.rounded(.up)) ?? 0),
                enabled: isolate && atlasFormat != nil)
            for index in consumed { scopes[index].planned = .hidden }
        } else { blurAtlas.clear() }
        if !preparedCutouts.isEmpty {
            // The draw still owns the original clip and leaf indices. The
            // texture planner alone skips every consumed scope in the chain.
            for i in scopes.indices where scopes[i].inlineCutout != .none {
                scopes[i].planned = .hidden
            }
        }

        while targetSlots.count > scopes.count {
            if let entry = targetSlots.popLast() ?? nil {
                var parked = entry.slot
                parked.lastUsedFrame = entry.slot.lastUsedFrame
                spare.append(parked)
                trimSpare(budget: spareBudgetBytes)
            }
        }
        while targetSlots.count < scopes.count {
            targetSlots.append(nil)
        }

        if scopes.isEmpty {
            trimRetained(activeBytes: 0)
            if lastLayerCount > 0 {
                planner.settle(len: 0, retained: retainedList.count, spare: spare.count)
            }
            planSlotHeld.removeAll(keepingCapacity: true)
            lastLayerCount = 0
            updatePeakBytes()
            syncResidentCaches(into: tracker)
            return
        }

        if let dev = device {
            let maxTarget = UInt32(MetalTextureLimits.max2D(on: dev))
            if !tiles.active.isEmpty || tiles.retainedCount > 0 || scopes.contains(where: { $0.cache != nil }) {
                var mono: [UInt64: MonolithicCacheInfo] = [:]
                for entry in retainedList {
                    guard let key = entry.cache else { continue }
                    mono[key.0] = MonolithicCacheInfo(signature: key.1, bytes: UInt64(entry.bytes))
                }
                let result = tiles.prepare(scan: scan, instances: instances, surfacePositions: surfacePositions,
                    monolithic: mono, frame: frameNumber, budget: cacheBudgetBytes,
                    dimension: min(UInt32(LayerPoolLimits.maxDimension), maxTarget), isolate: isolate, bpp: layerBytesPerPixel,
                    acquire: { size in
                        self.acquireRetainedTarget(device: dev, width: Int(size.x), height: Int(size.y),
                                                   format: self.layerFormat, bucketed: false)
                    }, recycle: { self.spare.append($0) })
                for index in result.hidden { scopes[index].planned = .hidden }
                if !result.nodes.isEmpty {
                    for index in retainedList.indices.reversed() {
                        guard let cache = retainedList[index].cache, result.nodes.contains(cache.0) else { continue }
                        spare.append(retainedList.swapRemove(index).slot)
                        evictions &+= 1
                    }
                }
                retainedHits &+= result.hits
                retainedMisses &+= result.misses
                evictions &+= result.evictions
                trimSpare(budget: spareBudgetBytes)
            }
            let slotHeld: [LayerHeld?] = targetSlots.map { entry in
                guard let entry else { return nil }
                return LayerHeld(
                    size: SIMD2<UInt32>(UInt32(entry.slot.width), UInt32(entry.slot.height)),
                    bytes: UInt64(entry.bytes),
                    cache: entry.cache,
                    lastUsed: entry.slot.lastUsedFrame
                )
            }
            let retainedHeld: [LayerHeld] = retainedList.map { entry in
                LayerHeld(
                    size: SIMD2<UInt32>(UInt32(entry.slot.width), UInt32(entry.slot.height)),
                    bytes: UInt64(entry.bytes),
                    cache: entry.cache,
                    lastUsed: entry.slot.lastUsedFrame
                )
            }
            let spareHeld: [LayerHeld] = spare.map { slot in
                LayerHeld(
                    size: SIMD2<UInt32>(UInt32(slot.width), UInt32(slot.height)),
                    bytes: UInt64(slot.byteSize),
                    cache: nil,
                    lastUsed: slot.lastUsedFrame
                )
            }
            let snap = LayerPoolSnapshot(slots: slotHeld, retained: retainedHeld, spare: spareHeld, bpp: layerBytesPerPixel)
            planner.decide(
                plan: scopes,
                pools: snap,
                budget: UInt64(max(0, cacheBudgetBytes - tiles.bytes)),
                isolate: isolate,
                maxDim: UInt32(LayerPoolLimits.maxDimension),
                maxTarget: maxTarget,
                maxCaches: max(0, MAX_RETAINED_TARGETS - tiles.count),
                rangesIncludeContents: true
            )
            for move in planner.targetMoves {
                switch move {
                case .dropSlot(let slot):
                    targetSlots[slot] = nil
                case .swap(let first, let later, _):
                    targetSlots.swapAt(first, later)
                case .pool(.park(let slot)):
                    if slot < targetSlots.count, var entry = targetSlots[slot] {
                        targetSlots[slot] = nil
                        entry.cache = nil
                        spare.append(entry.slot)
                    }
                case .pool(.set(let slot, let from)):
                    if slot < targetSlots.count {
                        switch from {
                        case .retained(let at):
                            if at < retainedList.count {
                                targetSlots[slot] = retainedList.swapRemove(at)
                            }
                        case .spare(let at):
                            if at < spare.count {
                                let reused = spare.swapRemove(at)
                                targetSlots[slot] = TargetEntry(
                                    slot: reused,
                                    contentSize: SIMD2<Float>(Float(reused.width), Float(reused.height)),
                                    cache: nil
                                )
                            }
                        }
                    }
                case .pool(.create(let slot, let size)):
                    if slot < targetSlots.count {
                        let limit = Int(maxTarget)
                        let w = min(max(Int(size.x), 1), limit)
                        let h = min(max(Int(size.y), 1), limit)
                        let desc = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: layerFormat,
                            width: w,
                            height: h,
                            mipmapped: false
                        )
                        desc.usage = [.renderTarget, .shaderRead]
                        desc.storageMode = .private
                        if let tex = dev.makeTexture(descriptor: desc) {
                            tex.label = "rune.layer.target"
                            allocations &+= 1
                            targetSlots[slot] = TargetEntry(
                                slot: LayerTextureSlot(texture: tex, lastUsedFrame: frameNumber),
                                contentSize: SIMD2<Float>(Float(w), Float(h)),
                                cache: nil
                            )
                        }
                    }
                case .pool(.unblur(let slot)):
                    if slot < targetSlots.count {
                        targetSlots[slot]?.blur = nil
                        targetSlots[slot]?.blurPasses = 0
                    }
                case .pool(.drop(let kept)):
                    switch kept {
                    case .retained(let at):
                        if at < retainedList.count {
                            let dropped = retainedList.swapRemove(at)
                            evictions &+= 1
                            if let (nid, _) = dropped.cache {
                                notifyEvicted(nid)
                            }
                        }
                    case .spare(let at):
                        if at < spare.count {
                            _ = spare.swapRemove(at)
                        }
                    }
                }
                updatePeakBytes()
            }
            for (i, disp) in planner.dispositions.enumerated() where i < targetSlots.count {
                switch disp {
                case .cached(_, let cache):
                    targetSlots[i]?.cache = cache
                    if cache != nil {
                        targetSlots[i]?.slot.lastUsedFrame = frameNumber
                        retainedHits &+= 1
                    }
                case .render(let rect, let cache):
                    // Preparation can reserve a texture without encoding any of its children.
                    targetSlots[i]?.cache = nil
                    targetSlots[i]?.slot.lastUsedFrame = frameNumber
                    targetSlots[i]?.contentSize = SIMD2<Float>(rect.z, rect.w)
                    if cache != nil {
                        retainedMisses &+= 1
                    }
                case .inline, .skip:
                    break
                }
                updatePeakBytes()
            }
        } else {
            for sIdx in planSlotHeld.indices where planSlotHeld[sIdx]?.cache != nil {
                planSlotHeld[sIdx] = nil
            }
            while planSlotHeld.count > scopes.count { planSlotHeld.removeLast() }
            while planSlotHeld.count < scopes.count { planSlotHeld.append(nil) }
            let retainedHeld = retainedList.map {
                LayerHeld(
                    size: SIMD2<UInt32>(UInt32($0.slot.width), UInt32($0.slot.height)),
                    bytes: UInt64($0.bytes),
                    cache: $0.cache,
                    lastUsed: $0.slot.lastUsedFrame
                )
            }
            let spareHeld = spare.map {
                LayerHeld(
                    size: SIMD2<UInt32>(UInt32($0.width), UInt32($0.height)),
                    bytes: UInt64($0.byteSize),
                    cache: nil,
                    lastUsed: $0.lastUsedFrame
                )
            }
            planner.decide(
                plan: scopes,
                pools: LayerPoolSnapshot(slots: planSlotHeld, retained: retainedHeld, spare: spareHeld, bpp: layerBytesPerPixel),
                budget: UInt64(cacheBudgetBytes),
                isolate: isolate,
                maxDim: UInt32(LayerPoolLimits.maxDimension),
                rangesIncludeContents: true
            )
            for (i, disp) in planner.dispositions.enumerated() {
                switch disp {
                case .render(let r, let c), .cached(let r, let c):
                    planSlotHeld[i] = LayerHeld(size: LayerPlannerConstants.bucketOf(r).bucket, cache: c,
                                                lastUsed: frameNumber, bpp: layerBytesPerPixel)
                case .inline, .skip:
                    planSlotHeld[i] = nil
                }
            }
        }

        if scopes.count < lastLayerCount {
            planner.settle(len: scopes.count, retained: retainedList.count, spare: spare.count)
        }
        lastLayerCount = scopes.count
        updatePeakBytes()
        syncResidentCaches(into: tracker)
    }

    public func releaseInUse() {
        guard !inUse.isEmpty else { return }
        for var slot in inUse {
            slot.lastUsedFrame = frameNumber
            spare.append(slot)
        }
        inUse.removeAll(keepingCapacity: true)
        trimSpare(budget: spareBudgetBytes)
    }

    /// Acquires a bounded `rgba16Float` target (`[1, 4096]`) from the spare pool or allocates a new GPU texture.
    public func acquireTarget(
        device: MTLDevice,
        width: Int,
        height: Int,
        format: MTLPixelFormat = .rgba16Float,
        label: String = "rune.layer.target",
        bucketed: Bool = true
    ) -> MTLTexture? {
        let rawW = min(max(width, 1), LayerPoolLimits.maxDimension)
        let rawH = min(max(height, 1), LayerPoolLimits.maxDimension)
        let w = bucketed ? min(((rawW + 63) / 64) * 64, LayerPoolLimits.maxDimension) : rawW
        let h = bucketed ? min(((rawH + 63) / 64) * 64, LayerPoolLimits.maxDimension) : rawH
        let spareMatch: (LayerTextureSlot) -> Bool
        if bucketed {
            let bucket = SIMD2<UInt32>(UInt32(w), UInt32(h))
            let reqW = UInt32(rawW)
            let reqH = UInt32(rawH)
            spareMatch = { slot in
                slot.texture.pixelFormat == format &&
                LayerPlannerConstants.sizeFits(
                    size: SIMD2<UInt32>(UInt32(slot.width), UInt32(slot.height)),
                    width: reqW,
                    height: reqH,
                    bucket: bucket
                )
            }
        } else {
            spareMatch = { slot in
                slot.width == w && slot.height == h && slot.texture.pixelFormat == format
            }
        }
        if let idx = spare.firstIndex(where: spareMatch) {
            var slot = spare.remove(at: idx)
            slot.lastUsedFrame = frameNumber
            inUse.append(slot)
            updatePeakBytes()
            return slot.texture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.label = label
        allocations &+= 1
        let slot = LayerTextureSlot(texture: tex, lastUsedFrame: frameNumber)
        inUse.append(slot)
        updatePeakBytes()
        return tex
    }

    /// Acquires a standalone `rgba16Float` render target for retained layer caching (caller owns until stored).
    public func acquireRetainedTarget(
        device: MTLDevice,
        width: Int,
        height: Int,
        format: MTLPixelFormat = .rgba16Float,
        bucketed: Bool = true
    ) -> MTLTexture? {
        let rawW = min(max(width, 1), LayerPoolLimits.maxDimension)
        let rawH = min(max(height, 1), LayerPoolLimits.maxDimension)
        let w = bucketed ? min(((rawW + 63) / 64) * 64, LayerPoolLimits.maxDimension) : rawW
        let h = bucketed ? min(((rawH + 63) / 64) * 64, LayerPoolLimits.maxDimension) : rawH
        let spareMatch: (LayerTextureSlot) -> Bool
        if bucketed {
            let bucket = SIMD2<UInt32>(UInt32(w), UInt32(h))
            let reqW = UInt32(rawW)
            let reqH = UInt32(rawH)
            spareMatch = { slot in
                slot.texture.pixelFormat == format &&
                LayerPlannerConstants.sizeFits(
                    size: SIMD2<UInt32>(UInt32(slot.width), UInt32(slot.height)),
                    width: reqW,
                    height: reqH,
                    bucket: bucket
                )
            }
        } else {
            spareMatch = { slot in
                slot.width == w && slot.height == h && slot.texture.pixelFormat == format
            }
        }
        if let idx = spare.firstIndex(where: spareMatch) {
            let slot = spare.remove(at: idx)
            extraInUseBytes += slot.byteSize
            updatePeakBytes()
            extraInUseBytes -= slot.byteSize
            return slot.texture
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: w,
            height: h,
            mipmapped: false
        )
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        tex.label = "rune.layer.retained"
        allocations &+= 1
        let bytes = w * h * LayerTextureSlot.bytesPerPixel(format)
        extraInUseBytes += bytes
        updatePeakBytes()
        extraInUseBytes -= bytes
        return tex
    }

    public func detachInUse(_ texture: MTLTexture) {
        if let idx = inUse.firstIndex(where: { $0.texture === texture }) {
            inUse.remove(at: idx)
        }
    }

    public func recycleTarget(_ texture: MTLTexture) {
        if let idx = inUse.firstIndex(where: { $0.texture === texture }) {
            inUse.remove(at: idx)
        }
        spare.append(LayerTextureSlot(texture: texture, lastUsedFrame: frameNumber))
        trimSpare(budget: spareBudgetBytes)
    }

    public func lookupRetained(key: UInt64, signature: UInt64? = nil, width: Int, height: Int) -> MTLTexture? {
        guard let idx = retainedList.firstIndex(where: { $0.cache?.0 == key }) else {
            retainedMisses &+= 1
            return nil
        }
        let w = min(max(width, 1), LayerPoolLimits.maxDimension)
        let h = min(max(height, 1), LayerPoolLimits.maxDimension)
        if let sig = signature, retainedList[idx].cache?.1 != sig {
            retainedMisses &+= 1
            return nil
        }
        guard retainedList[idx].slot.width >= w && retainedList[idx].slot.height >= h else {
            retainedMisses &+= 1
            return nil
        }
        retainedList[idx].slot.lastUsedFrame = frameNumber
        retainedHits &+= 1
        return retainedList[idx].slot.texture
    }

    public func claimRetained(key: UInt64, signature: UInt64) -> (texture: MTLTexture, contentSize: SIMD2<Float>)? {
        if let idx = targetSlots.firstIndex(where: { $0?.cache?.0 == key && $0?.cache?.1 == signature }),
           var entry = targetSlots[idx] {
            entry.slot.lastUsedFrame = frameNumber
            targetSlots[idx] = entry
            retainedHits &+= 1
            return (entry.slot.texture, entry.contentSize)
        }
        guard let idx = retainedList.firstIndex(where: { $0.cache?.0 == key && $0.cache?.1 == signature }) else {
            retainedMisses &+= 1
            return nil
        }
        retainedList[idx].slot.lastUsedFrame = frameNumber
        retainedHits &+= 1
        return (retainedList[idx].slot.texture, retainedList[idx].contentSize)
    }

    public func storeRetained(
        key: UInt64,
        signature: UInt64 = 0,
        texture: MTLTexture,
        contentWidth: Int? = nil,
        contentHeight: Int? = nil
    ) {
        let slot = LayerTextureSlot(texture: texture, lastUsedFrame: frameNumber)
        if slot.byteSize > cacheBudgetBytes {
            spare.append(slot)
            trimSpare(budget: spareBudgetBytes)
            notifyEvicted(key)
            return
        }
        if let prevIdx = retainedList.firstIndex(where: { $0.cache?.0 == key }) {
            let previous = retainedList.swapRemove(prevIdx)
            spare.append(previous.slot)
        }
        let cw = Float(contentWidth ?? texture.width)
        let ch = Float(contentHeight ?? texture.height)
        retainedList.append(
            TargetEntry(
                slot: slot,
                contentSize: SIMD2<Float>(cw, ch),
                cache: (key, signature)
            )
        )
        evictRetainedToBudget()
        syncResidentCaches(into: tracker)
    }

    func trimUnused(bytesPerPixel: Int) {
        defer { syncCpuGauge() }
        if !blurAtlas.active { blurAtlas.clear() }
        shadowMasks.trim(all: false)
        trimBlurScratch(all: false)
        descriptors.trim(all: false)
        let stamp = frameNumber
        tiles.trimUnused(frame: stamp, grace: LayerPoolLimits.retainedTrimGraceFrames)
        let budget = LayerPoolLimits.warmSpareBytes(bytesPerPixel: bytesPerPixel)
        retainedList.removeAll { stamp &- $0.slot.lastUsedFrame >= LayerPoolLimits.retainedTrimGraceFrames }
        spare.removeAll {
            stamp &- $0.lastUsedFrame >= LayerPoolLimits.spareTrimGraceFrames || $0.byteSize > budget
        }
        trimSpare(budget: budget, maximumCount: LayerPoolLimits.warmSpareTargets)
        syncResidentCaches(into: tracker)
    }

    /// Window rest preserves the caches referenced by the last frame's elided geometry.
    func giveBackForWindowRest(all: Bool) {
        defer { syncCpuGauge() }
        blurAtlas.clear()
        shadowMasks.trim(all: all)
        trimBlurScratch(all: all)
        descriptors.trim(all: all)
        planRevision &+= 1
        releaseInUse()
        spare.removeAll()
        tiles.trimUnused(frame: frameNumber, grace: 1)
        if managedByPlanner {
            retainedList.removeAll()
            if all {
                for i in targetSlots.indices where targetSlots[i]?.cache == nil {
                    targetSlots[i] = nil
                }
            }
        } else {
            retainedList.removeAll { $0.slot.lastUsedFrame != frameNumber }
        }
        syncResidentCaches(into: tracker)
    }

    /// Gives back temporary or cached GPU memory (`#819` GPU give-back on window rest / hide).
    ///
    /// - `all == false` (idle rest): trims spare buffers down to 8 MiB and drops retained caches if `!residentCaches`.
    /// - `all == true` (window occluded/hidden): releases all spare and retained textures immediately.
    public func giveBack(all: Bool = false, residentCaches: Bool = false) {
        defer { syncCpuGauge() }
        blurAtlas.clear()
        shadowMasks.trim(all: all)
        trimBlurScratch(all: all)
        descriptors.trim(all: all)
        planRevision &+= 1
        releaseInUse()
        if all {
            spare.removeAll()
            retainedList.removeAll()
            targetSlots.removeAll()
            preparedScopes.removeAll()
            preparedCutouts.removeAll()
            notifyCleared()
            return
        }
        if !residentCaches {
            for index in targetSlots.indices {
                if let entry = targetSlots[index], entry.cache != nil {
                    spare.append(entry.slot)
                    targetSlots[index] = nil
                }
            }
            retainedList.removeAll()
            notifyCleared()
        }
        trimSpare(budget: LayerPoolLimits.restingSpareBudgetBytes)
    }

    public func stats() -> LayerStats {
        if managedByPlanner {
            let activeCount = targetSlots.reduce(0) { $0 + ($1 != nil ? 1 : 0) }
            let activeBytes = targetSlots.reduce(0) { $0 + ($1?.bytes ?? 0) }
            let retainedBytes = retainedList.reduce(0) { $0 + $1.bytes }
            let inUseBytes = inUse.reduce(0) { $0 + $1.byteSize }
            let liveCachedCount = targetSlots.reduce(0) { $0 + (($1?.cache != nil) ? 1 : 0) }
            let liveCachedBytes = targetSlots.reduce(0) { $0 + (($1?.cache != nil) ? ($1?.bytes ?? 0) : 0) }
            return LayerStats(
                targets: activeCount + retainedList.count + inUse.count + tiles.count + blurAtlas.pageCount,
                bytes: UInt64(max(0, activeBytes + retainedBytes + inUseBytes + tiles.bytes + blurAtlas.textureBytes)),
                extraPasses: lastFrameExtraPasses,
                allocations: allocations,
                cachedLayers: liveCachedCount + retainedList.count + tiles.count,
                cachedBytes: UInt64(max(0, liveCachedBytes + retainedBytes + tiles.bytes)),
                hits: retainedHits,
                misses: retainedMisses,
                evictions: evictions
            )
        }
        let cached = retainedList.reduce(0) { $0 + $1.bytes }
        let spareBytes = spare.reduce(0) { $0 + $1.byteSize }
        let live = inUse.reduce(0) { $0 + $1.byteSize } + spareBytes
        return LayerStats(
            targets: inUse.count + spare.count + retainedList.count,
            bytes: UInt64(max(0, live + cached)),
            extraPasses: lastFrameExtraPasses,
            allocations: allocations,
            cachedLayers: retainedList.count,
            cachedBytes: UInt64(max(0, cached)),
            hits: retainedHits,
            misses: retainedMisses,
            evictions: evictions
        )
    }

    private func trimRetained(activeBytes: Int) {
        let available = max(0, cacheBudgetBytes - max(0, activeBytes))
        var total = retainedList.reduce(0) { $0 + $1.bytes }
        evictions &+= UInt64(tiles.trim(budget: max(0, available - total),
            maximum: MAX_RETAINED_TARGETS - retainedList.count, recycle: { spare.append($0) }))
        while (total + tiles.bytes > available || retainedList.count + tiles.count > MAX_RETAINED_TARGETS),
              !retainedList.isEmpty {
            let oldestIdx = retainedList.indices.min {
                retainedList[$0].slot.lastUsedFrame < retainedList[$1].slot.lastUsedFrame
            }!
            let removed = retainedList.swapRemove(oldestIdx)
            total -= removed.bytes
            spare.append(removed.slot)
            evictions &+= 1
            if let (nid, _) = removed.cache {
                notifyEvicted(nid)
            }
        }
        trimSpare(budget: spareBudgetBytes)
    }

    private func evictRetainedToBudget() {
        trimRetained(activeBytes: 0)
    }

    private func notifyEvicted(_ key: UInt64) {
        resident.removeValue(forKey: key)
        tracker?.evict(nodeId: key, from: cacheOwner)
    }

    private func notifyCleared() {
        admittedLayer = false
        layerImages = LayerImageDependencies()
        resident.removeAll(keepingCapacity: true)
        residentTiles.removeAll(keepingCapacity: true)
        tiles.removeAll()
        tracker?.publish([:], from: cacheOwner)
    }

    @discardableResult
    func trimSpareToWarm(all: Bool = false) -> Bool {
        let previous = spare.count
        let bytes = all ? 0 : LayerPoolLimits.warmSpareBytes(bytesPerPixel: Int(layerBytesPerPixel))
        trimSpare(budget: bytes, maximumCount: all ? 0 : LayerPoolLimits.warmSpareTargets)
        if previous != spare.count { syncCpuGauge() }
        return previous != spare.count
    }

    private func trimSpare(budget: Int, maximumCount: Int = MAX_SPARE_TARGETS) {
        let maximumCount = min(maximumCount, sparePolicy.maxTargets)
        let budget = min(budget, spareBudgetBytes)
        spare.removeAll { $0.byteSize > budget }
        var total = spare.reduce(0) { $0 + $1.byteSize }
        while (total > budget || spare.count > maximumCount) && !spare.isEmpty {
            let oldestIdx = spare.indices.min {
                spare[$0].lastUsedFrame < spare[$1].lastUsedFrame
            }!
            let victim = spare.swapRemove(oldestIdx)
            total -= victim.byteSize
        }
    }
}

// MARK: - Shader Library Loader & Precompiled Metallib Lookup

/// Loads precompiled `.metallib` libraries when bundled, otherwise compiles and caches MSL source per `MTLDevice`.
public enum ShaderLibraryCache {
    struct Load: Hashable {
        let bundleURL: URL
        let name: String
        let usedPrecompiled: Bool
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        let modules = GpuShaderModuleCache<Key, MTLLibrary>()
        let pipelines = DevicePipelineRegistry()
        let fullscreen = GpuShaderModuleCache<FullscreenKey, MTLRenderPipelineState>(entryBytes: WGPU_CPU_PIPELINE_BYTES)
        let allowPrecompiled: Bool
        var observedLoads: Set<Load>?

        init(allowPrecompiled: Bool = true) { self.allowPrecompiled = allowPrecompiled }
    }

    private struct Key: Hashable {
        let deviceId: ObjectIdentifier
        let name: String
        let bundleURL: URL
        let sourceHash: UInt64
        let entry: String
        let allowPrecompiled: Bool
    }

    private struct FullscreenKey: Hashable {
        let module: Key
        let fragment: String
        let format: MTLPixelFormat
    }

    private struct Request {
        let box: Box
        let key: Key
        let device: MTLDevice
        let bundle: Bundle?
        let source: String

        init(named name: String, source: String, requiredFunction: String, bundle: Bundle?, device: MTLDevice) {
            let override = ShaderSourceRegistry.shared.override(named: name)
            self.source = override ?? source
            self.device = device
            self.bundle = bundle
            self.box = DevicePipelineRegistry.isBypassed ? Box(allowPrecompiled: false) : testCache ?? sharedCache
            self.key = Key(deviceId: ObjectIdentifier(device), name: name,
                           bundleURL: (bundle ?? .runeModule).bundleURL,
                           sourceHash: MetallibManifest.sourceHash(self.source),
                           entry: requiredFunction,
                           allowPrecompiled: self.box.allowPrecompiled && override == nil && PrecompiledMetallib.isEnabled)
        }

        func load(_ allowPrecompiled: Bool) throws -> (library: MTLLibrary, usedPrecompiled: Bool) {
            let result = try box.pipelines.withShaderBuild(device: key.deviceId) {
                try PrecompiledMetallib.loadLibraryWithOrigin(
                    named: key.name, source: source, requiredFunction: key.entry, bundle: bundle,
                    allowPrecompiled: key.allowPrecompiled && allowPrecompiled, on: device)
            }
            if box !== sharedCache {
                box.lock.withLock {
                    _ = box.observedLoads?.insert(Load(bundleURL: key.bundleURL, name: key.name,
                                                       usedPrecompiled: result.usedPrecompiled))
                }
            }
            return result
        }

        func reject(_ library: MTLLibrary) {
            guard box === sharedCache else { return }
            PrecompiledMetallib.reject(library, on: device, named: key.name, source: key.sourceHash, entry: key.entry)
        }
    }

    private static let sharedCache = Box()
    @TaskLocal private static var testCache: Box?

    static func register(on device: MTLDevice) -> DevicePipelineGuard {
        let box = testCache ?? sharedCache
        let id = ObjectIdentifier(device)
        return box.pipelines.register(id) { [weak box] in
            guard let box else { return }
            box.modules.drop(where: { $0.deviceId == id }, forgetRefusals: true)
            box.fullscreen.drop { $0.module.deviceId == id }
            if box === sharedCache {
                MetalElementShaderCache.evict(device: device)
                PrecompiledMetallib.release(on: device, named: nil)
            }
        }
    }

    static func pipelineCount(device: MTLDevice, named family: String? = nil) -> Int {
        (testCache ?? sharedCache).pipelines.count(for: ObjectIdentifier(device), family: family)
    }

    /// Exercises the regular loader against a fresh cache and reports the libraries resolved in this scope.
    static func loadsForTesting(allowPrecompiled: Bool = true, _ body: () throws -> Void) rethrows -> Set<Load> {
        let cache = Box(allowPrecompiled: allowPrecompiled)
        cache.observedLoads = []
        try $testCache.withValue(cache, operation: body)
        return cache.lock.withLock { cache.observedLoads ?? [] }
    }

    public static func load(
        named name: String,
        source: String,
        requiredFunction: String,
        bundle: Bundle? = nil,
        on device: MTLDevice
    ) throws -> MTLLibrary {
        try loadWithOrigin(named: name, source: source, requiredFunction: requiredFunction,
                           bundle: bundle, on: device).library
    }

    static func loadWithOrigin(
        named name: String,
        source: String,
        requiredFunction: String,
        bundle: Bundle? = nil,
        on device: MTLDevice
    ) throws -> (library: MTLLibrary, usedPrecompiled: Bool) {
        let request = Request(named: name, source: source, requiredFunction: requiredFunction,
                              bundle: bundle, device: device)
        return try request.box.modules.resolve(for: request.key, load: request.load)
    }

    /// Build all states for one library before publishing them together.
    /// A driver may accept the file but reject a function specialization
    /// or the pipeline itself. Retry exactly once from its matching source.
    static func makeState<Value>(
        named name: String, source: String, requiredFunction: String,
        bundle: Bundle? = nil, on device: MTLDevice, variant: AnyHashable? = nil,
        pipelineCount: Int = 1,
        build: (MTLLibrary, Bool) throws -> Value
    ) throws -> Value {
        let request = Request(named: name, source: source, requiredFunction: requiredFunction,
                              bundle: bundle, device: device)
        func make() throws -> Value {
            try request.box.modules.makeState(for: request.key, load: request.load,
                                              onReject: request.reject, build: build)
        }
        guard let variant else {
            return try request.box.pipelines.withShaderBuild(device: request.key.deviceId, make)
        }
        return try request.box.pipelines.resolve(
            device: request.key.deviceId, family: name, module: request.key, variant: variant,
            pipelineCount: pipelineCount, build: make)
    }

    /// Shared post-startup pipelines link functions already held by a
    /// renderer. Retain both functions for exactly as long as their identity
    /// participates in the cache key.
    static func linkedState(
        on device: MTLDevice, vertex: MTLFunction, fragment: MTLFunction,
        format: MTLPixelFormat, additive: Bool, build: () throws -> MTLRenderPipelineState
    ) throws -> MTLRenderPipelineState {
        let registry = (testCache ?? sharedCache).pipelines
        let result = try registry.resolve(
            device: ObjectIdentifier(device), family: "shader",
            module: [ObjectIdentifier(vertex), ObjectIdentifier(fragment)],
            variant: [format.rawValue, additive ? 1 : 0]
        ) { (vertex, fragment, try build()) }
        return result.2
    }

    /// Fullscreen passes use the same binary retry and module identity as
    /// the main shaders. Sharing the final PSO also preserves warm-up across
    /// windows that use the same device and attachment format.
    static func fullscreenState(named name: String, source: String, vertex: String, fragment: String,
                                format: MTLPixelFormat, on device: MTLDevice) throws -> MTLRenderPipelineState {
        let request = Request(named: name, source: source, requiredFunction: vertex, bundle: nil, device: device)
        let key = FullscreenKey(module: request.key, fragment: fragment, format: format)
        func link() throws -> (library: MTLRenderPipelineState, usedPrecompiled: Bool) {
            try request.box.modules.makeState(
                for: request.key, load: request.load, onReject: request.reject
            ) { library, binary in
                guard let vs = library.makeFunction(name: vertex), let fs = library.makeFunction(name: fragment) else {
                    throw MetalRenderer.RendererError.shaderCompileFailed("Missing entry points in " + name)
                }
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vs
                desc.fragmentFunction = fs
                desc.colorAttachments[0].pixelFormat = format
                return (try device.makeRenderPipelineState(descriptor: desc), binary)
            }
        }
        let registry = request.box.pipelines
        if registry.isRegistered(request.key.deviceId) {
            return try registry.resolve(device: request.key.deviceId, family: name,
                                        module: request.key, variant: key) { try link().library }
        }
        // Standalone Metal shader helpers can outlive individual windows.
        return try request.box.fullscreen.resolve(for: key) { _ in try link() }.library
    }

    static func withCompiler<T>(on device: MTLDevice, _ build: () throws -> T) rethrows -> T {
        try (testCache ?? sharedCache).pipelines.withShaderBuild(device: ObjectIdentifier(device), build)
    }

    static func trimModules(on device: MTLDevice, at now: ContinuousClock.Instant = .now) {
        let box = testCache ?? sharedCache
        let id = ObjectIdentifier(device)
        box.pipelines.shaderBuilds(for: id)?.trim(at: now) { effect in
            // The Metal renderer retains ready PSOs. It needs no additional
            // renderer-local library handles once a sibling has drained them.
            if effect == .purge { box.modules.drop { $0.deviceId == id } }
        }
    }

    static func resetManifest() {
        sharedCache.pipelines.invalidate()
        sharedCache.modules.drop(where: { _ in true }, forgetRefusals: true)
        sharedCache.fullscreen.drop(where: { _ in true }, forgetRefusals: true)
    }

    /// Public invalidation hook for hot-reloading compiled Metal libraries.
    public static func invalidate(device: MTLDevice? = nil, named: String? = nil) {
        invalidateForTesting(device: device, named: named)
    }

    public static func invalidateForTesting(device: MTLDevice? = nil, named: String? = nil) {
        let box = testCache ?? sharedCache
        let id = device.map { ObjectIdentifier($0) }
        box.pipelines.invalidate(device: id, family: named)
        if named == "shader" {
            for dependent in ["shader_windfoil", "shader_windfoil_rgb", "extended_paint"] {
                box.pipelines.invalidate(device: id, family: dependent)
            }
        }
        box.fullscreen.drop {
            (id == nil || $0.module.deviceId == id) && (named == nil || $0.module.name == named)
        }
        dropModules(device: device, named: named, releaseBinaries: true)
    }

    static func dropModules(device: MTLDevice?, named: String? = nil, releaseBinaries: Bool) {
        let box = testCache ?? sharedCache
        let id = device.map { ObjectIdentifier($0) }
        if named == nil, let id { box.pipelines.shaderBuilds(for: id)?.release() }
        box.modules.drop {
            (id == nil || $0.deviceId == id) && (named == nil || $0.name == named)
        }
        if releaseBinaries, box === sharedCache { PrecompiledMetallib.release(on: device, named: named) }
    }
}

// MARK: - Gaussian Layer Blur Pipeline (`render/layer_blur.rs`)

/// Compiles specialized `layerBlurMSL` pipelines (`LBLUR_MODE` 0/2 with `LBLUR_ADDITIVE`, 3 reconstructs) and runs H/V separable blur.
public final class LayerBlurPipeline {
    var frameDraws: FrameDrawCounters?
    private let pipelineBlur: MTLRenderPipelineState
    private let pipelineBlurAdditive: MTLRenderPipelineState
    private let pipelinePrefilter: MTLRenderPipelineState
    private let pipelineResample: MTLRenderPipelineState
    private let pipelinePrefilterAdditive: MTLRenderPipelineState
    private let linearSampler: MTLSamplerState
    let pixelFormat: MTLPixelFormat

    public init(device: MTLDevice, pixelFormat: MTLPixelFormat = .rgba16Float) throws {
        self.pixelFormat = pixelFormat
        let prepared = try ShaderLibraryCache.makeState(
            named: "layer_blur", source: RenderShaders.layerBlurMSL,
            requiredFunction: "layer_blur_vs", on: device, variant: pixelFormat, pipelineCount: 5
        ) { library, _ in
            guard let vs = library.makeFunction(name: "layer_blur_vs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing shader entry points in layer_blur")
            }

            func makeSpecialized(mode: UInt32, additive: Bool) throws -> MTLRenderPipelineState {
                let constants = MTLFunctionConstantValues()
                var modeVar = mode
                var addVar = additive
                constants.setConstantValue(&modeVar, type: .uint, index: 0)
                constants.setConstantValue(&addVar, type: .bool, index: 1)
                let fs = try library.makeFunction(name: "layer_blur_fs", constantValues: constants)
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vs
                desc.fragmentFunction = fs
                desc.colorAttachments[0].pixelFormat = pixelFormat
                return try device.makeRenderPipelineState(descriptor: desc)
            }

            let pipelineBlur = try makeSpecialized(mode: 0, additive: false)
            let pipelineBlurAdditive = try makeSpecialized(mode: 0, additive: true)
            let pipelinePrefilter = try makeSpecialized(mode: 2, additive: false)
            let pipelinePrefilterAdditive = try makeSpecialized(mode: 2, additive: true)
            let pipelineResample = try makeSpecialized(mode: 3, additive: false)
            return (pipelineBlur: pipelineBlur,
                    pipelineBlurAdditive: pipelineBlurAdditive,
                    pipelinePrefilter: pipelinePrefilter,
                    pipelinePrefilterAdditive: pipelinePrefilterAdditive,
                    pipelineResample: pipelineResample)
        }
        self.pipelineBlur = prepared.pipelineBlur
        self.pipelineBlurAdditive = prepared.pipelineBlurAdditive
        self.pipelinePrefilter = prepared.pipelinePrefilter
        self.pipelinePrefilterAdditive = prepared.pipelinePrefilterAdditive
        self.pipelineResample = prepared.pipelineResample

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        self.linearSampler = device.makeSamplerState(descriptor: sampDesc)!
    }

    /// Blur an entire texture. The layer encoder also supplies its logical
    /// content size so allocation padding stays outside the filter footprint.
    public func encode(
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        pool: LayersPool,
        source: MTLTexture,
        sigma: Float,
        additive: Bool = false
    ) -> MTLTexture? {
        encode(device: device, commandBuffer: commandBuffer, pool: pool, source: source,
               sigma: sigma, additive: additive,
               logicalSize: SIMD2(Float(source.width), Float(source.height)), scopeIndex: nil)
    }

    func encode(
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        pool: LayersPool,
        source: MTLTexture,
        sigma: Float,
        additive: Bool,
        logicalSize: SIMD2<Float>,
        scopeIndex: Int?
    ) -> MTLTexture? {
        guard layerBlurSigma(sigma) >= 0.05 else { return source }
        guard logicalSize.x.isFinite, logicalSize.y.isFinite,
              logicalSize.x > 0, logicalSize.y > 0 else { return nil }
        let size = SIMD2(min(logicalSize.x, Float(source.width)), min(logicalSize.y, Float(source.height)))
        let key = LayerBlurWorkPlan.Key(size: size, sigma: sigma, additive: additive)
        let scratch = pool.blurScratch(at: scopeIndex)
        let previousAllocations = scratch.allocations
        guard let plan = scratch.prepare(device: device, command: commandBuffer,
                                         source: source, format: pixelFormat, key: key),
              let primary = scratch.primary else { return nil }

        let destination: MTLTexture
        if source.usage.contains(.renderTarget), source.pixelFormat == pixelFormat {
            destination = source
        } else {
            guard let texture = pool.acquireTarget(device: device, width: source.width, height: source.height,
                                                   format: pixelFormat, label: "rune.lblur.final",
                                                   bucketed: false) else { return nil }
            destination = texture
        }
        var input = source
        let count = plan.passCount
        for pass in 0..<count {
            let output: MTLTexture
            if pass == count - 1 { output = destination }
            else if pass == 1, let work = scratch.secondary { output = work }
            else { output = primary }

            let pipeline: MTLRenderPipelineState
            switch plan.mode(pass) {
            case 2: pipeline = additive ? pipelinePrefilterAdditive : pipelinePrefilter
            case 3: pipeline = pipelineResample
            default: pipeline = pass == 0 && additive ? pipelineBlurAdditive : pipelineBlur
            }
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = output
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            descriptor.colorAttachments[0].storeAction = .store
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
                if destination !== source { pool.recycleTarget(destination) }
                return nil
            }
            frameDraws?.addPass()
            let extent = plan.outputSize(pass)
            encoder.setViewport(MTLViewport(originX: 0, originY: 0,
                                            width: Double(extent.x), height: Double(extent.y),
                                            znear: 0, zfar: 1))
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(input, index: 0)
            encoder.setFragmentSamplerState(linearSampler, index: 0)
            scratch.bind(encoder, pass: pass, plan: plan)
            frameDraws?.addDraws()
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            input = output
        }
        pool.recordBlur(at: scopeIndex, passes: count, created: scratch.allocations &- previousAllocations)
        return destination
    }
}

// MARK: - Backdrop Dual-Kawase Pyramid & Composite (`render/backdrop_blur.rs`)

/// 7-mip Jimenez/tent backdrop blur pass + masked rounded composite (`MAX_BACKDROP_BLURS = 4`).
public final class BackdropBlurPass {
    var frameDraws: FrameDrawCounters?
    private var pipelineDown: MTLRenderPipelineState
    private var pipelineUp: MTLRenderPipelineState
    // A backdrop replaces pixels by geometric coverage. An ordinary source-over
    // blend would darken the background and increase alpha at every re-blur.
    private struct CompositePair {
        let erase: MTLRenderPipelineState
        let add: MTLRenderPipelineState

        init(_ device: MTLDevice, library: MTLLibrary, format: MTLPixelFormat) throws {
            guard let vertex = library.makeFunction(name: "backdrop_composite_vs"),
                  let fragment = library.makeFunction(name: "backdrop_composite_fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing backdrop_composite entry points")
            }
            func pipeline(_ mode: BlendMode) throws -> MTLRenderPipelineState {
                let desc = MTLRenderPipelineDescriptor()
                desc.vertexFunction = vertex
                desc.fragmentFunction = fragment
                let attachment = desc.colorAttachments[0]!
                attachment.pixelFormat = format
                blendModeState(mode).apply(to: attachment)
                return try device.makeRenderPipelineState(descriptor: desc)
            }
            erase = try pipeline(.dstOut)
            add = try pipeline(.plusLighter)
        }
    }
    private var compositeLibrary: MTLLibrary
    private var compositesByFormat: [MTLPixelFormat: CompositePair]
    private let whiteMask: MTLTexture

    private static func compile(_ device: MTLDevice, library: MTLLibrary, formats: [MTLPixelFormat]) throws
        -> [MTLPixelFormat: CompositePair] {
        var result: [MTLPixelFormat: CompositePair] = [:]
        for format in formats {
            result[format] = try CompositePair(device, library: library, format: format)
        }
        return result
    }

    private let samplerLinear: MTLSamplerState

    func collectGpuResources(into usage: inout GpuResourceUsage, active: Bool) {
        usage.add(backdropCopy, to: .backdropCopies, pinnedBackdrop: active)
        usage.add(whiteMask, to: .backdropBlurPyramid, pinnedBackdrop: active)
        for texture in downMips { usage.add(texture, to: .backdropBlurPyramid, pinnedBackdrop: active) }
        for texture in upMips { usage.add(texture, to: .backdropBlurPyramid, pinnedBackdrop: active) }
    }

    private var downMips: [MTLTexture] = []
    private var upMips: [MTLTexture] = []
    private var pyramidWidth: Int = 0
    private var pyramidHeight: Int = 0
    private var backdropCopy: MTLTexture?
    let copier = MetalBackdropCopy()

    struct Snapshot {
        let texture: MTLTexture
        let origin: SIMD2<UInt32>
        let inLayer: Bool
    }

    public init(device: MTLDevice) throws {
        let blur = try ShaderLibraryCache.makeState(
            named: "backdrop_blur", source: RenderShaders.backdropBlurMSL,
            requiredFunction: "backdrop_blur_vs", on: device, variant: 0, pipelineCount: 2
        ) { blurLib, _ in
            guard let blurVS = blurLib.makeFunction(name: "backdrop_blur_vs"),
                  let downFS = blurLib.makeFunction(name: "backdrop_blur_down"),
                  let upFS = blurLib.makeFunction(name: "backdrop_blur_up") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing shader entry points in backdrop_blur")
            }

            let downDesc = MTLRenderPipelineDescriptor()
            downDesc.vertexFunction = blurVS
            downDesc.fragmentFunction = downFS
            downDesc.colorAttachments[0].pixelFormat = .rgba16Float
            let pipelineDown = try device.makeRenderPipelineState(descriptor: downDesc)

            let upDesc = MTLRenderPipelineDescriptor()
            upDesc.vertexFunction = blurVS
            upDesc.fragmentFunction = upFS
            upDesc.colorAttachments[0].pixelFormat = .rgba16Float
            let pipelineUp = try device.makeRenderPipelineState(descriptor: upDesc)
            return (pipelineDown: pipelineDown,
                    pipelineUp: pipelineUp)
        }
        self.pipelineDown = blur.pipelineDown
        self.pipelineUp = blur.pipelineUp

        let composite = try ShaderLibraryCache.makeState(
            named: "backdrop_composite", source: RenderShaders.backdropCompositeMSL,
            requiredFunction: "backdrop_composite_vs", on: device, variant: 0, pipelineCount: 6
        ) { compLib, _ in
            (compLib, try Self.compile(device, library: compLib,
                                      formats: [.bgra8Unorm, .bgra8Unorm_srgb, .rgba16Float]))
        }
        self.compositeLibrary = composite.0
        self.compositesByFormat = composite.1
        let mask = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                           width: 1, height: 1, mipmapped: false)
        mask.usage = [.shaderRead]
        guard let white = device.makeTexture(descriptor: mask) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "backdrop mask", width: 1, height: 1)
        }
        white.label = "rune.backdrop.coverage"
        var value = UInt32.max
        white.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &value, bytesPerRow: 4)
        self.whiteMask = white

        let samp = MTLSamplerDescriptor()
        samp.minFilter = .linear
        samp.magFilter = .linear
        samp.sAddressMode = .clampToEdge
        samp.tAddressMode = .clampToEdge
        self.samplerLinear = device.makeSamplerState(descriptor: samp)!
    }

    /// Recompiles backdrop blur and/or composite pipelines before swapping them atomically.
    public func reload(device: MTLDevice, blurSource: String? = nil, compositeSource: String? = nil) throws {
        var newDown: MTLRenderPipelineState?
        var newUp: MTLRenderPipelineState?
        if let blurSource {
            let blurLib = try MetalShaderVersion.makeLibrary(source: blurSource, on: device)
            guard let blurVS = blurLib.makeFunction(name: "backdrop_blur_vs"),
                  let downFS = blurLib.makeFunction(name: "backdrop_blur_down"),
                  let upFS = blurLib.makeFunction(name: "backdrop_blur_up") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing backdrop_blur entry points")
            }
            let downDesc = MTLRenderPipelineDescriptor()
            downDesc.vertexFunction = blurVS
            downDesc.fragmentFunction = downFS
            downDesc.colorAttachments[0].pixelFormat = .rgba16Float
            newDown = try device.makeRenderPipelineState(descriptor: downDesc)

            let upDesc = MTLRenderPipelineDescriptor()
            upDesc.vertexFunction = blurVS
            upDesc.fragmentFunction = upFS
            upDesc.colorAttachments[0].pixelFormat = .rgba16Float
            newUp = try device.makeRenderPipelineState(descriptor: upDesc)
        }

        if let compositeSource {
            let library = try MetalShaderVersion.makeLibrary(source: compositeSource, on: device)
            let pairs = try Self.compile(device, library: library, formats: Array(compositesByFormat.keys))
            self.compositeLibrary = library
            self.compositesByFormat = pairs
        }
        if let newDown, let newUp {
            self.pipelineDown = newDown
            self.pipelineUp = newUp
        }
    }

    /// Drops retained pyramid mip textures (`#819` give-back on window rest/occlusion).
    public func giveBack() {
        preparedGroup = nil
        pyramidEpoch = 0
        retention = BackdropRetention()
        downMips.removeAll()
        upMips.removeAll()
        pyramidWidth = 0
        pyramidHeight = 0
        backdropCopy = nil
    }

    private func ensureBackdropCopy(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat) -> MTLTexture? {
        if let existing = backdropCopy,
           existing.width == width,
           existing.height == height,
           existing.pixelFormat == format {
            return existing
        }
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: max(1, width),
            height: max(1, height),
            mipmapped: false
        )
        desc.usage = [.shaderRead, .renderTarget]
        desc.storageMode = .private
        let tex = device.makeTexture(descriptor: desc)
        tex?.label = "rune.backdrop.copy"
        backdropCopy = tex
        return tex
    }

    func reservePyramid(device: MTLDevice, need: SIMD2<UInt32>) {
        let limit = Int(GpuDeviceLimits.metalTextureDimension(device))
        ensurePyramid(device: device, needWidth: Int(need.x), needHeight: Int(need.y),
                      capWidth: limit, capHeight: limit)
    }

    private func ensurePyramid(device: MTLDevice, needWidth: Int, needHeight: Int, capWidth: Int, capHeight: Int) {
        let size = BackdropBlurSchedule.pyramidTargetSize(
            have: SIMD2(UInt32(pyramidWidth), UInt32(pyramidHeight)),
            need: SIMD2(UInt32(needWidth), UInt32(needHeight)),
            cap: SIMD2(UInt32(capWidth), UInt32(capHeight)))
        let w = Int(size.x), h = Int(size.y)
        if w == pyramidWidth && h == pyramidHeight && downMips.count == BackdropBlurSchedule.mips
            && upMips.count == BackdropBlurSchedule.mips - 1 {
            return
        }
        downMips.removeAll(keepingCapacity: true)
        upMips.removeAll(keepingCapacity: true)
        pyramidWidth = w
        pyramidHeight = h
        for level in 0..<BackdropBlurSchedule.mips {
            let mw = max(1, w >> level)
            let mh = max(1, h >> level)
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: mw,
                height: mh,
                mipmapped: false
            )
            desc.usage = [.renderTarget, .shaderRead]
            desc.storageMode = .private
            if let tex = device.makeTexture(descriptor: desc) {
                tex.label = "rune.backdrop.down.\(level)"
                downMips.append(tex)
            }
            if level < BackdropBlurSchedule.mips - 1, let upTex = device.makeTexture(descriptor: desc) {
                upTex.label = "rune.backdrop.up.\(level)"
                upMips.append(upTex)
            }
        }
    }

    /// Encodes a single `KIND_BACKDROP_BLUR` instance: copies the bounded region from `source`, runs the
    /// `(n + 1)` down / `n` up pyramid passes with `(2 << n)` origin alignment, and composites with rounded SDF clip.
    private var preparedGroup: Int?
    private var retention = BackdropRetention()
    private var nextEpoch: UInt64 = 0
    private(set) var pyramidEpoch: UInt64 = 0
    private(set) var preparedBatches = 0
    private(set) var preparedPasses = 0
    private(set) var composites = 0

    func beginFrame() {
        preparedGroup = nil
        preparedBatches = 0
        preparedPasses = 0
        composites = 0
    }

    func endFrame(used: Bool) {
        if retention.shouldRelease(used: used) { giveBack() }
    }

    /// Map the source pixel origin to the packed tile's padded top-left.
    /// First-level reads use source coordinates. The rest of the filter
    /// and the final composite use a common pyramid coordinate space.
    private func uniforms(plan: BackdropBlurSchedule.Plan, tile: BackdropBlurSchedule.Tile,
                          source: MTLTexture, offset: SIMD2<Float>, first: Bool,
                          snapshot: Snapshot? = nil, blend: Float = 1) -> BackdropBlurSchedule.Uniforms {
        let extent = SIMD2<Float>(Float(pyramidWidth * 2), Float(pyramidHeight * 2))
        let origin = tile.origin - SIMD2(Float(tile.tileOrigin.x * 2), Float(tile.tileOrigin.y * 2))
        let r = plan.region
        let uv: SIMD4<Float>, map: SIMD4<Float>
        if first, let snapshot {
            // The first filter pass addresses a cropped source. Clamp at the
            // original texel centres, as a padded texture may have extra rows.
            let shift = (snapshot.inLayer ? offset : .zero) - SIMD2(Float(snapshot.origin.x), Float(snapshot.origin.y))
            let size = SIMD2(Float(snapshot.texture.width), Float(snapshot.texture.height))
            let lo = SIMD2(max(0.5, r.x), max(0.5, r.y))
            let hi = SIMD2(min(Float(source.width) - 0.5, r.z), min(Float(source.height) - 0.5, r.w))
            let a = (lo + shift) / size
            let b = (hi + shift) / size
            let c = (origin + shift) / size
            uv = SIMD4(a.x, a.y, max(a.x, b.x), max(a.y, b.y))
            map = SIMD4(extent.x / size.x, extent.y / size.y, c.x, c.y)
        } else {
            uv = SIMD4((r.x - origin.x) / extent.x, (r.y - origin.y) / extent.y,
                       (r.z - origin.x) / extent.x, (r.w - origin.y) / extent.y)
            map = SIMD4(1, 1, 0, 0)
        }
        return BackdropBlurSchedule.Uniforms(w: SIMD4(blend, 0, 0, 0), region: uv, map: map,
                                            place: SIMD4(offset.x + origin.x, offset.y + origin.y, extent.x, extent.y))
    }

    /// The copy covers each member's source plus the bilinear guard. All
    /// blocks share a copy pass, then exactly one render pass per mip.
    private func prepare(_ record: BackdropBlurPacking.Record, device: MTLDevice,
                         commandBuffer: MTLCommandBuffer, source: MTLTexture, offset: SIMD2<Float>,
                         snapshot pooled: Snapshot?) -> Bool {
        if record.first >= 0, preparedGroup == record.first, pyramidEpoch != 0 { return true }
        preparedGroup = nil
        pyramidEpoch = 0
        let members = record.group.members
        let levels = members.reduce(0) { max($0, record.inputs[$1].plan.levels) }
        reservePyramid(device: device, need: record.size)
        guard downMips.count == BackdropBlurSchedule.mips, upMips.count == BackdropBlurSchedule.mips - 1,
              let head = members.first else { return false }
        var bounds = record.inputs[head].plan.region
        let local = members.map { index -> SIMD4<Float> in
            let r = record.inputs[index].plan.region
            bounds = SIMD4(min(bounds.x, r.x), min(bounds.y, r.y), max(bounds.z, r.z), max(bounds.w, r.w))
            return r + SIMD4(-0.5, -0.5, 0.5, 0.5)
        }
        let snapshot: Snapshot
        let shift: SIMD2<Float>
        if let pooled, pooled.texture.pixelFormat == source.pixelFormat,
           bounds.x + offset.x >= Float(pooled.origin.x), bounds.y + offset.y >= Float(pooled.origin.y),
           bounds.z + offset.x <= Float(pooled.origin.x) + Float(pooled.texture.width),
           bounds.w + offset.y <= Float(pooled.origin.y) + Float(pooled.texture.height) {
            // A shared frame texture is owned by the renderer. Long-lived
            // references here would prevent an inactive format from retiring.
            backdropCopy = nil
            snapshot = pooled
            shift = offset
        } else {
            // Standalone passes and layers reaching beyond the window still
            // read their full local content, even with a cropped root.
            let prior = backdropCopy.map { SIMD2(UInt32($0.width), UInt32($0.height)) }
            guard let window = BackdropCopyWindow(bounds: bounds, viewport: [UInt32(source.width), UInt32(source.height)],
                                                   retaining: prior),
                  let copy = ensureBackdropCopy(device: device, width: Int(window.size.x), height: Int(window.size.y),
                                                format: source.pixelFormat) else { return false }
            snapshot = Snapshot(texture: copy, origin: window.origin, inLayer: false)
            shift = .zero
        }
        let areas = local.map { $0 + SIMD4(shift.x, shift.y, shift.x, shift.y) }
        guard copier.encode(commandBuffer, source: source, into: snapshot.texture, origin: shift,
                            copyOrigin: snapshot.origin, inLayer: snapshot.inLayer, areas: areas) else { return false }
        let size = SIMD2(UInt32(pyramidWidth), UInt32(pyramidHeight))
        for pass in 0...(levels * 2) {
            let down = pass <= levels, mip = down ? pass : levels * 2 - pass
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = down ? downMips[mip] : upMips[mip]
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) else { return false }
            frameDraws?.addPass()
            enc.setRenderPipelineState(down ? pipelineDown : pipelineUp)
            enc.setFragmentSamplerState(samplerLinear, index: 0)
            if down {
                enc.setFragmentTexture(mip == 0 ? snapshot.texture : downMips[mip - 1], index: 0)
            } else {
                enc.setFragmentTexture(downMips[mip], index: 1)
            }
            for (index, tile) in zip(members, record.group.tiles) {
                let plan = record.inputs[index].plan
                guard down ? mip <= plan.levels : mip < plan.levels else { continue }
                let start = !down && mip + 1 == plan.levels
                if !down { enc.setFragmentTexture(start ? downMips[mip + 1] : upMips[mip + 1], index: 0) }
                let s = BackdropBlurSchedule.tileLevelScissor(region: plan.region, tile: tile, pyramid: size,
                                                              batched: members.count > 1, mip: mip)
                enc.setScissorRect(MTLScissorRect(x: Int(s.x), y: Int(s.y), width: Int(s.z), height: Int(s.w)))
                var u = uniforms(plan: plan, tile: tile, source: source, offset: offset,
                                 first: pass == 0, snapshot: snapshot, blend: start ? plan.share : 1)
                enc.setFragmentBytes(&u, length: MemoryLayout<BackdropBlurSchedule.Uniforms>.stride, index: 0)
                frameDraws?.addDraws()
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            enc.endEncoding()
        }
        nextEpoch &+= 1
        if nextEpoch == 0 { nextEpoch = 1 }
        pyramidEpoch = nextEpoch
        preparedGroup = record.first
        preparedBatches += 1
        preparedPasses += levels * 2 + 1
        return true
    }

    public func encode(
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        target: MTLTexture,
        targetFormat: MTLPixelFormat,
        instanceIndex: Int,
        instance: RenderInstance,
        instanceBuffer: MTLBuffer,
        globalsBuffer: MTLBuffer,
        viewport: SIMD2<Float>,
        originOffset: SIMD2<Float>
    ) {
        encode(device: device, commandBuffer: commandBuffer, source: source, target: target,
               targetFormat: targetFormat, instanceIndex: instanceIndex, instance: instance,
               instanceBuffer: instanceBuffer, viewport: viewport, originOffset: originOffset) {
            $0.setVertexBuffer(globalsBuffer, offset: 0, index: 1)
            $0.setFragmentBuffer(globalsBuffer, offset: 0, index: 1)
        }
    }

    func encode(
        device: MTLDevice,
        commandBuffer: MTLCommandBuffer,
        source: MTLTexture,
        target: MTLTexture,
        targetFormat: MTLPixelFormat,
        instanceIndex: Int,
        instance: RenderInstance,
        instanceBuffer: MTLBuffer,
        viewport: SIMD2<Float>,
        originOffset: SIMD2<Float>,
        prepared: BackdropBlurPacking.Record? = nil,
        cachedEpoch: UInt64 = 0,
        filterPipeline: MTLRenderPipelineState? = nil,
        snapshot: Snapshot? = nil,
        scissor: MTLScissorRect? = nil,
        bindGlobals: (MTLRenderCommandEncoder) -> Void
    ) {
        encode(device: device, commandBuffer: commandBuffer, source: source, target: target,
               targetFormat: targetFormat, instance: instance, originOffset: originOffset, prepared: prepared,
               cachedEpoch: cachedEpoch, filterPipeline: filterPipeline, snapshot: snapshot, scissor: scissor) { encoder in
            encoder.setVertexBuffer(instanceBuffer, offset: instanceIndex * MemoryLayout<RenderInstance>.stride, index: 0)
            bindGlobals(encoder)
        }
    }

    func encode(
        device: MTLDevice, commandBuffer: MTLCommandBuffer, source: MTLTexture, target: MTLTexture,
        targetFormat: MTLPixelFormat, instance: RenderInstance, originOffset: SIMD2<Float>,
        prepared: BackdropBlurPacking.Record? = nil,
        cachedEpoch: UInt64 = 0,
        filterPipeline: MTLRenderPipelineState? = nil,
        snapshot: Snapshot? = nil,
        scissor: MTLScissorRect? = nil,
        bindInputs: (MTLRenderCommandEncoder) -> Void
    ) {
        guard instance.params.x > 0, instance.fill.w > 0,
              FrameDamage.finite(instance.rect), FrameDamage.finite(instance.clip),
              originOffset.x.isFinite, originOffset.y.isFinite,
              source.width > 0, source.height > 0 else { return }
        let clipEdge: (Float, Float, Int) -> Int = { v, o, maxV in
            Int(min(max(v - o, 0), Float(maxV)))
        }
        var compX0 = clipEdge(floorf(max(instance.rect.x, instance.clip.x)), originOffset.x, target.width)
        var compY0 = clipEdge(floorf(max(instance.rect.y, instance.clip.y)), originOffset.y, target.height)
        var compX1 = clipEdge(ceilf(min(instance.rect.x + instance.rect.z, instance.clip.z)), originOffset.x, target.width)
        var compY1 = clipEdge(ceilf(min(instance.rect.y + instance.rect.w, instance.clip.w)), originOffset.y, target.height)
        if let scissor {
            compX0 = max(compX0, scissor.x)
            compY0 = max(compY0, scissor.y)
            compX1 = min(compX1, scissor.x + scissor.width)
            compY1 = min(compY1, scissor.y + scissor.height)
        }
        if compX1 <= compX0 || compY1 <= compY0 { return }

        let record: BackdropBlurPacking.Record
        if let prepared {
            record = prepared
        } else {
            var local = instance
            local.rect.x -= originOffset.x
            local.rect.y -= originOffset.y
            guard let plan = BackdropBlurSchedule.planRegion(local, viewport: (UInt32(source.width), UInt32(source.height)))
            else { return }
            record = .single(plan)
        }
        if cachedEpoch != 0 {
            guard pyramidEpoch == cachedEpoch, prepared != nil, !upMips.isEmpty else { return }
        } else {
            guard prepare(record, device: device, commandBuffer: commandBuffer, source: source, offset: originOffset,
                          snapshot: snapshot)
            else { return }
        }

        if compositesByFormat[targetFormat] == nil {
            compositesByFormat[targetFormat] = try? CompositePair(device, library: compositeLibrary, format: targetFormat)
        }
        guard let pipelines = compositesByFormat[targetFormat] else { return }

        var compUniform = uniforms(plan: record.plan, tile: record.tile, source: source,
                                   offset: originOffset, first: false)
        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = target
        rpd.colorAttachments[0].loadAction = .load
        rpd.colorAttachments[0].storeAction = .store
        if let enc = commandBuffer.makeRenderCommandEncoder(descriptor: rpd) {
            frameDraws?.addPass()
            enc.setScissorRect(MTLScissorRect(x: compX0, y: compY0, width: compX1 - compX0, height: compY1 - compY0))
            enc.setRenderPipelineState(pipelines.erase)
            bindInputs(enc)
            enc.setFragmentTexture(whiteMask, index: 0)
            enc.setFragmentSamplerState(samplerLinear, index: 0)
            enc.setFragmentBytes(&compUniform, length: MemoryLayout<BackdropBlurSchedule.Uniforms>.stride, index: 0)
            frameDraws?.addDraws()
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.setRenderPipelineState(filterPipeline ?? pipelines.add)
            enc.setFragmentTexture(upMips[0], index: 0)
            frameDraws?.addDraws()
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            composites += 1
            enc.endEncoding()
        }
    }
}

// MARK: - Reused GPU Staging & Atlas Uploader (`render/upload.rs` + `#830`)

private protocol MetalAtlasPage {
    var width: Int { get }
    var height: Int { get }
    var texels: [UInt8] { get }
    var metalByteCount: Int { get }
    var sparseMasks: SparseMaskSnapshot? { get }
}
extension R8Atlas: MetalAtlasPage {
    fileprivate var metalByteCount: Int { texelCount }
}
extension RGBA8Atlas: MetalAtlasPage {
    fileprivate var metalByteCount: Int { texelCount }
    fileprivate var sparseMasks: SparseMaskSnapshot? { nil }
}

private extension Array {
    func sharesStorage(with other: Self) -> Bool {
        count == other.count && withUnsafeBufferPointer { lhs in
            other.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
        }
    }
}

public final class AtlasUploader {
    var retainCPUForHandover = false
    var frameWritePool: (queue: MTLCommandQueue, pool: Staging)? {
        didSet { syncStagingCpuGauge() }
    }
    private let stagingCpu = RenderHeapStorage(RenderHeapStorage.staging)
    var stagingCpuGaugeBytes: Int { stagingCpu.bytes }
    func syncStagingCpuGauge() { stagingCpu.set(frameWritePool?.pool.cpuHeapBytes() ?? 0) }
    let glyphPackRecorder = GlyphPackRecorder()
    var compactGlyphsEnabled = true
    var promoteUnitImages = true
    private var imagePromotionScratch: [RenderInstance] = []
    /// A pose borrows the atlas bindings recorded at arm time. Ordinary
    /// submissions invalidate that borrow even if page numbers are recycled.
    private(set) var bindingGeneration: UInt64 = 0
    private var instancePrepareSequence: UInt64 = 0
    // Even a cache hit can switch the selected buffer, so count attempts
    // independently of the atlas binding and allocation generations.
    var prepareSequence: UInt64 { bindingGeneration &+ instancePrepareSequence }
    public private(set) var glyphTexture: MTLTexture?
    public private(set) var glyphGeneration: UInt64 = 0
    public private(set) var glyphSize: SIMD2<Int> = .zero

    public private(set) var glyphTextures: [MTLTexture] = []
    private(set) var glyphTextureRows = GlyphTextureRows()
    private(set) var glyphUploadBytes: UInt64 = 0
    private var lastGlyphUploadRegion: MTLRegion?
    private static let emptyGlyphPage = R8Atlas()
    private static let emptyImagePage = RGBA8Atlas()
    public private(set) var imageTexture: MTLTexture?
    public private(set) var imageTextures: [MTLTexture] = []
    public private(set) var imageRevision: UInt64 = 0
    public private(set) var imageSize: SIMD2<Int> = .zero
    private(set) var lastImageUploadRegion: MTLRegion?
    private(set) var imageUploadBytes: UInt64 = 0
    private weak var atlasRuntime: ResidentLayerTracker?
    private var hasAtlasRuntime = false
    private struct AtlasReader {
        weak var command: MTLCommandBuffer?

        var pending: Bool {
            guard let command else { return false }
            return command.status != .completed && command.status != .error
        }

        static func record(_ command: MTLCommandBuffer, in readers: inout [Self]) {
            readers.removeAll { !$0.pending }
            if !readers.contains(where: { $0.command === command }) {
                readers.append(Self(command: command))
            }
        }
    }
    private var glyphUploads: [PageUpload] = []
    /// Keeps readers with the specific texture they reference, even if another page is replaced.
    private final class PageUpload {
        let texture: MTLTexture
        // Same allocation and lifetime as the original page. Switching between
        // sRGB and UNORM views does not need pixelFormatView usage on Metal.
        lazy var plainView: MTLTexture? = texture.makeTextureView(pixelFormat: .rgba8Unorm)
        var readers: [AtlasReader] = []
        var ring: PageTextureRing<PageUpload>?
        var revision: UInt64?
        var lastChange: (from: UInt64, to: UInt64, region: MTLRegion)?
        // Manually constructed frames may change their bytes without incrementing the revision.
        var manualPixels: [UInt8]?
        var sparse: SparseMaskStamp?
        var fillCompletion: (receipt: OutlineMaskReceipt, local: OutlineMaskReceipt)?
        var deferred = false

        init(texture: MTLTexture) { self.texture = texture }

        func matches(revision: UInt64, runtime: Bool, pixels: @autoclosure () -> [UInt8]) -> Bool {
            guard self.revision == revision else { return false }
            guard let manualPixels else { return runtime }
            guard !runtime else { return false }
            return manualPixels.sharesStorage(with: pixels())
        }
    }
    private var imageUploads: [PageUpload] = []

    func plainImageView(_ image: MTLTexture, page: Int) -> MTLTexture? {
        guard image.pixelFormat == .rgba8Unorm_srgb, imageUploads.indices.contains(page),
              imageUploads[page].texture === image else { return nil }
        return imageUploads[page].plainView
    }
    let directImages = ImagePageUploads()
    var nativeImageBindings: ImageTextureBindings? {
        didSet { resetImagePages() }
    }

    private func overlayNativeImages() {
        guard let bindings = nativeImageBindings else { return }
        for (index, view) in bindings.views.enumerated() {
            guard imageTextures.indices.contains(index), let view,
                  let texture = view.texture.view(view.level, as: MetalImageTexture.self) else { continue }
            imageTextures[index] = texture.view
        }
    }

    /// Each runtime counts revisions locally. A new runtime may supply different pixels
    /// at the same revision while outstanding commands still use the previous textures.
    func selectRuntime(_ next: ResidentLayerTracker?) {
        guard atlasRuntime !== next || hasAtlasRuntime != (next != nil) else { return }
        bindingGeneration &+= 1
        atlasRuntime = next
        hasAtlasRuntime = next != nil
        glyphTexture = nil
        if !directImages.binding { resetImagePages() }
        glyphUploads.removeAll()
        glyphTextures.removeAll()
        glyphTextureRows = GlyphTextureRows()
        lastImageUploadRegion = nil
    }

    private var batches = InstanceBatchTables()
    public var imageBatches: [(Range<Int>, RenderBatchBind)] { batches.imageBatches }
    public var effects: [(Int, RenderInstance)] { batches.effects }
    public private(set) var batchRuns: UInt64 = 0
    var batchKinds: [RunKind] { batches.kinds }
    var firstLayer: Int? { batches.firstLayer }
    var usesMissingImagePage: Bool { batches.usesMissingImagePage }
    var usesMissingGlyphPage: Bool { batches.firstMissingGlyph != nil }
    private var lastBatchInstances: [RenderInstance]?
    private var standInImage: MTLTexture?

    private struct InstanceUpload {
        var buffer: MTLBuffer
        var baseline: InstanceUploadBaseline
        var compact: MetalCompactGlyphStorage
        let promotedImages: Bool
        weak var reader: MTLCommandBuffer?
        var prepared: Bool
        var cooldown = BufferCooldown()
        var needsRewrite = false
        var layerGeometry: UInt64 = 0

        var inUse: Bool {
            guard let reader else { return false }
            return reader.status != .completed && reader.status != .error
        }

        /// Idle command slots can still hold a large previous frame. Replace
        /// only unused storage and force its next write to repopulate it.
        mutating func trimStorage(at now: TimeInterval?, liveCount: Int) -> Bool {
            guard !inUse else { return false }
            let compactChanged = compact.trim(at: now)
            let stride = InstanceBytes.stride
            guard let target = cooldown.trim(
                currentBytes: buffer.length, usedBytes: min(baseline.count, liveCount) * stride,
                minBytes: 256 * stride, stride: stride
            ) else { return compactChanged }
            return shrink(to: target) || compactChanged
        }

        mutating func prepare(count: Int) -> Bool {
            guard !inUse, let target = cooldown.demand(
                count: count, currentBytes: buffer.length, stride: InstanceBytes.stride,
                allocationFloor: 256 * InstanceBytes.stride
            ) else { return false }
            return shrink(to: target)
        }

        private mutating func shrink(to capacity: Int) -> Bool {
            guard let replacement = buffer.device.makeBuffer(
                length: capacity * InstanceBytes.stride, options: .storageModeShared
            ) else { return false }
            replacement.label = buffer.label
            buffer = replacement
            cooldown.reallocated()
            needsRewrite = true
            prepared = false
            return true
        }
    }

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        recordFrameWriteResidency(in: &usage)
        // Page zero aliases the first texture in each array.
        for texture in glyphTextures { usage.add(texture, to: .glyphAtlas) }
        usage.glyphPageSizes = glyphTextures.map { SIMD2($0.width, $0.height) }
        usage.imagePageBytes = imageTextures.enumerated().map { index, texture in
            if let bytes = nativeImageBindings?.pageBytes[index] {
                if bytes > 0 { usage[.imageAtlas].add(bytes: bytes) }
                return bytes
            }
            guard texture !== standInImage else { return 0 }
            usage.add(texture, to: .imageAtlas)
            var copies = 1
            if imageUploads.indices.contains(index), let ring = imageUploads[index].ring {
                for spare in ring.spares {
                    usage.add(spare.texture.texture, to: .imageAtlas)
                    copies += 1
                }
            }
            return UInt64(copies) * UInt64(texture.width) * UInt64(texture.height) * 4
        }
        usage.add(standInImage, to: .imageAtlas)
        for pending in retiringUploads?.payloads ?? [] {
            for buffer in pending.buffers { usage[.instanceBuffers].add(bytes: UInt64(buffer.length)) }
        }
        for upload in instanceUploads {
            usage[.instanceBuffers].add(bytes: UInt64(upload.buffer.length))
            upload.compact.collectGpuResources(into: &usage)
        }
    }

    var uploadStats = InstanceUploadStats()
    private(set) var activeOcclusion = InstanceOcclusion()
    private(set) var activeCompact: MetalCompactGlyphBinding?
    private var batchPrefix: (instances: [RenderInstance], diff: InstanceDiffOutcome)?

    private weak var lastInstanceBuffer: MTLBuffer?

    private var lastInstanceBaseline: InstanceUploadBaseline? {
        guard let lastInstanceBuffer else { return nil }
        return instanceUploads.first { $0.buffer === lastInstanceBuffer }?.baseline
    }

    /// A ring slot's receipt describes its own last upload. Do not
    /// authorize a keep using a delta from a different command slot.
    func layerGeometry(for instances: [RenderInstance]) -> UInt64 {
        guard let lastInstanceBuffer,
              let upload = instanceUploads.first(where: { $0.buffer === lastInstanceBuffer }),
              !upload.needsRewrite,
              upload.baseline.shadow?.sharesStorage(with: instances) == true else { return 0 }
        return upload.layerGeometry
    }

    public func lastInstances() -> [RenderInstance]? { lastInstanceBaseline?.shadow }
    /// Match the actual upload underlying a retained color texture. Other
    /// encoders may have replaced this buffer since that texture was drawn.
    func lastInstances(generation: UInt64) -> [RenderInstance]? {
        guard let baseline = lastInstanceBaseline, baseline.stream?.generation == generation else { return nil }
        return baseline.shadow
    }
    public func heldInstances(paint: UInt64, length: Int) -> [RenderInstance]? {
        lastInstanceBaseline?.heldInstances(paint: paint, length: length)
    }

    @discardableResult
    func demoteQuietUploads(at now: TimeInterval?) -> Bool {
        defer { syncUploadGauge() }
        frameWritePool?.pool.trimOversized()
        trimImageSpares()
        activeCompact = nil
        imagePromotionScratch.removeAll()
        batches.trimUnused()
        if now == nil {
            lastBatchInstances = nil
            batchPrefix = nil
        }
        let liveCount = lastInstanceBaseline?.count ?? 0
        var replaced = false
        for index in instanceUploads.indices {
            let current = instanceUploads[index].buffer === lastInstanceBuffer
            if instanceUploads[index].trimStorage(at: now, liveCount: liveCount), current {
                replaced = true
                lastInstanceBuffer = nil
            }
            let oldCapacity = instanceUploads[index].baseline.shadowCapacity
            let dropped = instanceUploads[index].baseline.trimUnused(at: now)
            if dropped || oldCapacity != instanceUploads[index].baseline.shadowCapacity {
                lastBatchInstances = nil
                batchPrefix = nil
            }
        }
        if replaced {
            bindingGeneration &+= 1
            lastBatchInstances = nil
            batchPrefix = nil
            batches.invalidate()
        }
        return replaced
    }

    private var instanceUploads: [InstanceUpload] = []

    /// Only retain immutable Metal allocations. The CPU baseline and slot
    /// bookkeeping can be reclaimed as soon as the host goes to sleep.
    private struct RetiringUpload: @unchecked Sendable {
        let buffers: [MTLBuffer]
    }
    private var retiringUploads: WindowGpuRetirement<RetiringUpload>?

    var pendingRetirementCount: Int { retiringUploads?.payloads.count ?? 0 }

    func retireInstanceUploads() {
        for upload in instanceUploads where upload.inUse {
            guard let reader = upload.reader else { continue }
            if retiringUploads == nil {
                retiringUploads = WindowGpuRetirement { object in
                    guard let command = object as? MTLCommandBuffer else { return true }
                    let status = command.status
                    return status == .completed || status == .error
                }
            }
            let lease = RetiringUpload(buffers: [upload.buffer] + upload.compact.retirementBuffers)
            retiringUploads?.retire(reader, payload: lease)
        }
        instanceUploads.removeAll()
        forgetInstances()
    }
    private let uploadMemory = InstanceUploadMemory()
    var uploadGaugeBytes: Int { uploadMemory.bytes }

    private func syncUploadGauge() {
        var bytes = batches.heapBytes + DamageMemory.bytes(imagePromotionScratch)
        for slot in instanceUploads { bytes += slot.baseline.retainedBytes }
        uploadMemory.set(bytes)
    }

    public init() {}

    public func ensureGlobalsBuffer(device: MTLDevice, globals: RenderGlobals) -> MTLBuffer? {
        var g = globals
        let buffer = device.makeBuffer(bytes: &g, length: MemoryLayout<RenderGlobals>.stride, options: .storageModeShared)
        buffer?.label = "rune.render.globals"
        return buffer
    }

    /// Prepares an upload. Supply the reading command buffer when encoding it into a draw.
    public func ensureInstanceBuffer(device: MTLDevice, instances: [RenderInstance]) -> MTLBuffer? {
        ensureInstanceBuffer(device: device, instances: instances, readBy: nil)
    }

    /// Preserve the bytes read by previously encoded ranges, including commands that
    /// callers have not submitted yet. Ranges from the same frame share one upload.
    public func ensureInstanceBuffer(
        device: MTLDevice, instances: [RenderInstance], readBy command: MTLCommandBuffer?
    ) -> MTLBuffer? {
        ensureInstanceBuffer(device: device, frame: RenderFrame(width: 1, height: 1, instances: instances),
                             viewport: SIMD2(1, 1), format: .invalid, readBy: command)
    }

    func ensureInstanceBuffer(
        device: MTLDevice, frame: RenderFrame, viewport: SIMD2<Int>, format: MTLPixelFormat,
        compactPipeline: MetalCompactGlyphPipelines? = nil, promoteImages: Bool = false,
        readBy command: MTLCommandBuffer?
    ) -> MTLBuffer? {
        instancePrepareSequence &+= 1
        defer { syncUploadGauge() }
        let instances = frame.instances
        let stream = frame.instanceStream
        let available: (InstanceUpload) -> Bool = { $0.buffer.device === device && !$0.inUse }
        if let index = instanceUploads.firstIndex(where: {
            $0.buffer.device === device && ($0.reader === command || !$0.inUse)
                && !$0.needsRewrite && !$0.cooldown.hasDeferredShrink
                && $0.compact.canReuse(compactPipeline) && $0.promotedImages == promoteImages
                && $0.baseline.shadow?.sharesStorage(with: instances) == true
        }) {
            let fences = frame.surfaces.map(\.beforeInstance)
            if fences != instanceUploads[index].baseline.environment.surfaceFences {
                instanceUploads[index].baseline.occlusion.rebuild(instances, fences: fences)
                instanceUploads[index].baseline.environment.surfaceFences = fences
            }
            activeOcclusion = instanceUploads[index].baseline.occlusion
            activeCompact = instanceUploads[index].compact.binding(compactPipeline)
            if glyphPackRecorder.isEnabled, !instanceUploads[index].prepared,
               command == nil || instanceUploads[index].reader !== command {
                var logical = GlyphPackStats()
                logical.logical = classifyLogicalInstances(instances)
                logical.cpuInstancesCapBytes = UInt64(instances.capacity * WIDE_INSTANCE_BYTES)
                logical.gpuInstancesCapBytes = UInt64(instanceUploads[index].buffer.length)
                glyphPackRecorder.merge(logical)
            }
            instanceUploads[index].prepared = command == nil
            instanceUploads[index].reader = command
            instanceUploads[index].baseline.lastUsed = ProcessInfo.processInfo.systemUptime
            instanceUploads[index].baseline.stream = stream
            let resident = instanceUploads[index].buffer
            let generation = instanceUploads[index].baseline.environment.bufferGen
            instanceUploads[index].baseline.environment = UploadEnvironment(
                frame, device: UInt64(UInt(bitPattern: ObjectIdentifier(device))),
                bufferGen: generation, bufferSize: resident.length, viewport: viewport, targetFormat: UInt64(format.rawValue), glyphTextureRows: glyphTextureRows)
            lastInstanceBuffer = resident
            return resident
        }

        let needed = max(1, instances.count) * MemoryLayout<RenderInstance>.stride
        let base = stream?.patchBase ?? stream?.proof?.baseStreamGen
        // Prefer the exact previous stream, without ever changing memory that a
        // pending command (including one not yet submitted) could still read.
        let reusable = instanceUploads.firstIndex {
            base != nil && $0.baseline.stream?.generation == base && available($0) && $0.buffer.length >= needed
        } ?? instanceUploads.firstIndex { available($0) && $0.buffer.length >= needed }
        let index = reusable ?? instanceUploads.firstIndex(where: available)
        let buffer: MTLBuffer
        if let reusable {
            if instanceUploads[reusable].prepare(count: instances.count) {
                bindingGeneration &+= 1
                batches.invalidate()
                lastBatchInstances = nil
            }
            buffer = instanceUploads[reusable].buffer
        } else {
            let stride = MemoryLayout<RenderInstance>.stride
            let current = index.map { instanceUploads[$0].buffer.length / stride } ?? 0
            let capacity = grownBufferCapacity(current: current, count: max(1, instances.count),
                                               stride: stride) * stride
            guard let created = device.makeBuffer(length: capacity, options: .storageModeShared) else { return nil }
            created.label = "rune.render.instances"
            buffer = created
        }
        let compatible = reusable.flatMap {
            !instanceUploads[$0].needsRewrite && instanceUploads[$0].promotedImages == promoteImages ? $0 : nil
        }
        let previous = compatible.map { instanceUploads[$0].baseline }
        let env = UploadEnvironment(frame, device: UInt64(UInt(bitPattern: ObjectIdentifier(device))),
                                    bufferGen: previous?.environment.bufferGen ?? UploadSerial.next(),
                                    bufferSize: buffer.length, viewport: viewport, targetFormat: UInt64(format.rawValue), glyphTextureRows: glyphTextureRows)
        var plan = InstanceWritePlan(previous: previous, instances: instances, stream: stream,
                                     environment: env, deviceChanged: compatible == nil,
                                     strict: uploadStats.verify, keepShadow: true)
        let priorGeometry = compatible.map { instanceUploads[$0].layerGeometry } ?? 0
        let canKeep = priorGeometry != 0 && plan.keepsLayerGeometry(previousCount: previous?.count)
        let geometry = plan.baseline.flat ? 0 : (canKeep ? priorGeometry : UploadSerial.next())
        var compact = compatible.map { instanceUploads[$0].compact } ?? MetalCompactGlyphStorage()
        let delta = compact.submit(device: device, instances: instances, previous: previous,
                                   dirty: plan.spans, pipeline: compactPipeline)
        let hints = promoteImages ? plan.scans(for: delta.wideWrites) : []
        plan.spans = delta.wideWrites
        activeCompact = compact.binding(compactPipeline)
        for (index, span) in plan.spans.enumerated() {
            let hint: SpanImageScan = hints.indices.contains(index) ? hints[index] : .provenNone
            writePromoted(instances[span], start: span.lowerBound, scratch: &imagePromotionScratch, scan: hint) {
                offset, bytes in
                if let address = bytes.baseAddress {
                    buffer.contents().advanced(by: offset).copyMemory(from: address, byteCount: bytes.count)
                }
            }
        }
        uploadStats.record(plan)
        glyphPackRecorder.recordUpload(instances: instances, plan: plan, compact: delta)
        if let held = previous?.shadow, lastBatchInstances?.sharesStorage(with: held) == true {
            batchPrefix = (instances, plan.outcome)
        } else {
            batchPrefix = nil
        }
        activeOcclusion = plan.baseline.occlusion
        let upload = InstanceUpload(buffer: buffer, baseline: plan.baseline, compact: compact,
                                    promotedImages: promoteImages, reader: command, prepared: command == nil,
                                    cooldown: reusable.map { instanceUploads[$0].cooldown } ?? BufferCooldown(),
                                    layerGeometry: geometry)
        if let index {
            instanceUploads[index] = upload
        } else {
            instanceUploads.append(upload)
        }
        lastInstanceBuffer = buffer
        return buffer
    }

    /// A shared plan may run on several devices. Only skip restoring the
    /// promoted masks when this exact texture also completed its own command.
    func recordGlyphFill(_ plan: OutlineMaskPlan, page: Int, command: MTLCommandBuffer) {
        guard glyphUploads.indices.contains(page) else { return }
        let upload = glyphUploads[page]
        if upload.fillCompletion?.receipt === plan.receipt,
           upload.fillCompletion?.local.acknowledged == true { return }
        let local = OutlineMaskReceipt()
        upload.fillCompletion = (plan.receipt, local)
        command.addCompletedHandler { [receipt = plan.receipt] buffer in
            guard buffer.status == .completed else { return }
            local.acknowledge()
            receipt.acknowledge()
        }
    }

    func glyphPageChange(index: Int) -> (from: UInt64, to: UInt64, region: MTLRegion)? {
        guard glyphUploads.indices.contains(index) else { return nil }
        return glyphUploads[index].lastChange
    }

    public func syncGlyphAtlas(device: MTLDevice, atlas: R8Atlas, generation: UInt64) -> MTLTexture? {
        try? syncGlyphPages(device: device, frame: RenderFrame(width: 1, height: 1, glyphs: atlas, glyphGeneration: generation)).first
    }

    /// A deferred page receives its base bitmap here; the mask compute pass fills the reserved rectangles.
    func syncGlyphPages(device: MTLDevice, frame: RenderFrame, deferred: Bool = false) throws -> [MTLTexture] {
        bindingGeneration &+= 1
        let hasPages = !frame.baseGlyphPages.isEmpty
        let pages: [R8Atlas]
        if deferred {
            pages = hasPages ? frame.baseGlyphPages : [frame.baseGlyphAtlas]
        } else {
            pages = hasPages ? frame.glyphPages : [frame.glyphs]
        }
        let plans = deferred ? (frame.glyphPageFills.isEmpty ? frame.maskFills.map { [$0] } ?? [] : frame.glyphPageFills) : []
        var rows = glyphTextureRows
        rows.prepare(frame)
        try Self.updatePages(device: device, pages: pages, empty: Self.emptyGlyphPage,
                             kind: .r8Unorm, namedPages: hasPages, revision: frame.glyphGeneration,
                             pageRevisions: deferred ? frame.rawGlyphPageRevisions : frame.glyphPageRevisions,
                             patches: deferred ? frame.rawGlyphPagePatches : frame.glyphPagePatches, deferredPlans: plans, fallbackPatch: nil,
                             slots: &glyphUploads, textures: &glyphTextures,
                             bytesWritten: &glyphUploadBytes, lastRegion: &lastGlyphUploadRegion, heights: rows)
        glyphTextureRows = rows
        glyphTexture = glyphTextures[0]
        glyphSize = SIMD2(glyphTextures[0].width, glyphTextures[0].height)
        glyphGeneration = frame.glyphGeneration
        return glyphTextures
    }

    /// Rust's base bind group uses a transparent stand-in for an unallocated image page.
    func missingImageTexture(device: MTLDevice) throws -> MTLTexture {
        if let standInImage, standInImage.device.registryID == device.registryID { return standInImage }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Missing image page", width: 1, height: 1)
        }
        var clear: UInt32 = 0
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
        standInImage = texture
        return texture
    }

    public func syncImageAtlas(device: MTLDevice, atlas: RGBA8Atlas, revision: UInt64 = 1) -> MTLTexture? {
        try? requiredImagePages(device: device, pages: [], fallback: atlas, revision: revision, patch: nil).first
    }

    /// A command can remain unsubmitted across a subsequent frame preparation.
    func atlasesRead(by command: MTLCommandBuffer) {
        for upload in glyphUploads { AtlasReader.record(command, in: &upload.readers) }
        for upload in imageUploads {
            AtlasReader.record(command, in: &upload.readers)
        }
    }

    public func syncImagePages(
        device: MTLDevice,
        pages: [RGBA8Atlas],
        fallback: RGBA8Atlas,
        revision: UInt64 = 1
    ) -> [MTLTexture] {
        (try? requiredImagePages(device: device, pages: pages, fallback: fallback, revision: revision, patch: nil)) ?? []
    }

    func requiredImagePages(
        device: MTLDevice, pages: [RGBA8Atlas], fallback: RGBA8Atlas, revision: UInt64, patch: ImageAtlasPatch?,
        pageRevisions: [UInt64] = [], pagePatches: [ImageAtlasPatch?] = []
    ) throws -> [MTLTexture] {
        bindingGeneration &+= 1
        if directImages.binding {
            guard directImages.current != nil, !imageTextures.isEmpty else { throw ImageUploadError.stalePublication }
            return imageTextures
        }
        if directImages.populated { resetImagePages() }
        let filtered = nativeImageBindings?.resolve(
            pages: pages, fallback: fallback, revision: revision, pageRevisions: pageRevisions, retainingCPU: retainCPUForHandover)
        // Mutable pages may retain the prior texture array when their
        // revisions match. Undo any previous immutable overlays first.
        if let bindings = nativeImageBindings {
            imageUploadBytes &+= bindings.uploadedBytes
            for index in bindings.changed where imageUploads.indices.contains(index) {
                if imageTextures.indices.contains(index) { imageTextures[index] = imageUploads[index].texture }
            }
        }
        let atlases = filtered ?? (pages.isEmpty ? [fallback] : pages)
        try Self.updatePages(device: device, pages: atlases, empty: Self.emptyImagePage,
                             kind: .rgba8Unorm_srgb, namedPages: !pages.isEmpty, revision: revision,
                             pageRevisions: pageRevisions, patches: pagePatches, deferredPlans: [], fallbackPatch: patch,
                             slots: &imageUploads, textures: &imageTextures, bytesWritten: &imageUploadBytes,
                             lastRegion: &lastImageUploadRegion, directWrites: frameWritePool?.pool)
        overlayNativeImages()
        if !retainCPUForHandover {
            ImageTextureBindings.finishTails(in: pages, fallback: fallback, native: nativeImageBindings)
        }
        imageTexture = imageTextures[0]
        imageSize = SIMD2(imageTextures[0].width, imageTextures[0].height)
        imageRevision = revision
        return imageTextures
    }

    private static func updatePages<Page: MetalAtlasPage>(
        device: MTLDevice, pages atlases: [Page], empty: Page, kind: MTLPixelFormat, namedPages: Bool, revision: UInt64,
        pageRevisions: [UInt64], patches: [ImageAtlasPatch?], deferredPlans: [OutlineMaskPlan?], fallbackPatch: ImageAtlasPatch?,
        slots: inout [PageUpload], textures: inout [MTLTexture], bytesWritten: inout UInt64, lastRegion: inout MTLRegion?,
        heights: GlyphTextureRows = GlyphTextureRows(), directWrites: Staging? = nil
    ) throws {
        let glyph = kind == .r8Unorm
        let shared = !glyph && usesSharedTextures(device)
        let channels = glyph ? 1 : 4
        let name = glyph ? "Glyph atlas" : "Image atlas"
        let versioned = pageRevisions.count == atlases.count
        let runtime = versioned || (!namedPages && fallbackPatch != nil)
        var uploads = slots
        if uploads.count > atlases.count { uploads.removeLast(uploads.count - atlases.count) }
        var pending: [(index: Int, region: MTLRegion)] = []
        var replaced = uploads.count != slots.count

        // Validate and reserve all pages before changing any previously published texture.
        for (index, input) in atlases.enumerated() {
            let resource = namedPages ? "\(name) page \(index)" : name
            try MetalTextureLimits.validate(width: input.width, height: input.height, resource: resource, on: device)
            let allowsEmpty = namedPages || (glyph && input.width == 1 && input.height == 1)
            let expected = input.width * input.height * channels
            guard input.metalByteCount == expected || (allowsEmpty && input.metalByteCount == 0) else {
                throw MetalTextureSizeError.byteCount(resource: resource, expected: expected, actual: input.metalByteCount)
            }
            let atlas = input.metalByteCount == 0 ? empty : input
            // Validate the public logical page first. Only the physical row
            // prefix is allocated, transferred and subsequently patched.
            let height = heights.height(index, limit: atlas.height)
            let current = uploads.indices.contains(index) ? uploads[index] : nil
            let pageRevision = versioned ? pageRevisions[index] : revision
            let deferred = deferredPlans.indices.contains(index) && deferredPlans[index] != nil
            var region = MTLRegionMake2D(0, 0, atlas.width, height)
            if let current, current.texture.device.registryID == device.registryID,
               current.texture.width == atlas.width, current.texture.height == height {
                if let sparse = atlas.sparseMasks {
                    if let completion = current.fillCompletion, completion.local.acknowledged {
                        current.sparse?.promoted = completion.receipt
                    }
                    if (current.deferred == deferred || sparse.preserves(current.sparse)),
                       !sparse.needsReset(since: current.sparse) {
                        if current.sparse == sparse.stamp { continue }
                        if !current.readers.contains(where: \.pending) {
                            pending.append((index, region))
                            continue
                        }
                    }
                    // A fresh texture also invalidates the GPU outline fill
                    // prefix when a page is recycled or an old frame replays.
                } else if current.sparse == nil, current.deferred == deferred,
                          current.matches(revision: pageRevision, runtime: runtime, pixels: atlas.texels) {
                    continue
                } else if shared, versioned, current.texture.storageMode == .shared,
                          let source = (atlas as? RGBA8Atlas)?.sparseImages {
                    let patch = patches.indices.contains(index) ? patches[index] : nil
                    let incremental = current.manualPixels == nil && patch != nil &&
                        current.revision == patch?.fromRevision && !source.pending.isEmpty
                    let choice = try writableSharedImage(current, disjoint: incremental && source.allDisjoint) {
                        guard incremental else { return nil }
                        let writes = source.pending.map(\.rect)
                        return ImagePatchSet(writes: writes, usedRows: source.usedRows,
                                             coversAll: source.slotsCovered(by: writes))
                    }
                    if choice.page !== current {
                        uploads[index] = choice.page
                        replaced = true
                    }
                    if choice.preserved, incremental, let e = patch?.edges,
                       e.x >= 0, e.y >= 0, e.x < e.z, e.y < e.w, e.z <= atlas.width, e.w <= height {
                        region = MTLRegionMake2D(e.x, e.y, e.z - e.x, e.w - e.y)
                    }
                    pending.append((index, region))
                    continue
                } else if current.sparse == nil, !current.readers.contains(where: \.pending) {
                    let hint = versioned && patches.indices.contains(index) ? patches[index] : (!namedPages ? fallbackPatch : nil)
                    if current.deferred == deferred, current.manualPixels == nil, let hint, hint.fromRevision == current.revision {
                        let e = hint.edges
                        if e.x >= 0, e.y >= 0, e.x < e.z, e.y < e.w, e.z <= atlas.width, e.w <= height {
                            region = MTLRegionMake2D(e.x, e.y, e.z - e.x, e.w - e.y)
                        }
                    }
                    pending.append((index, region))
                    continue
                }
            }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: kind, width: atlas.width, height: height, mipmapped: false
            )
            desc.usage = glyph ? [.shaderRead, .renderTarget] : [.shaderRead]
            desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw MetalRenderer.RendererError.textureAllocationFailed(resource: resource, width: atlas.width, height: height)
            }
            texture.label = "rune.\(name).\(index)"
            let upload = PageUpload(texture: texture)
            // Growing an idle shared R8 page can retain both uploaded bitmap
            // rows and completed Windfoil masks without a GPU copy encoder.
            if glyph, let current, let sparse = atlas.sparseMasks,
               current.texture.height < height, current.texture.width == atlas.width,
               !current.readers.contains(where: \.pending),
               !sparse.needsReset(since: current.sparse) {
                var stamp = current.sparse
                if let completion = current.fillCompletion, completion.local.acknowledged {
                    stamp?.promoted = completion.receipt
                }
                if (current.deferred == deferred || sparse.preserves(stamp)),
                   let copy = SharedTextureRows(source: current.texture, destination: texture,
                                                bytesPerPixel: 1, rows: current.texture.height) {
                    copy.transfer(from: current.texture, to: texture, initialized: true)
                    upload.sparse = stamp
                }
            }
            if current == nil { uploads.append(upload) } else { uploads[index] = upload }
            replaced = true
            pending.append((index, region))
        }

        var scratch: [UInt8] = []
        for (index, region) in pending {
            let atlas = atlases[index].metalByteCount == 0 ? empty : atlases[index]
            let upload = uploads[index]
            let next = versioned ? pageRevisions[index] : revision
            upload.deferred = deferredPlans.indices.contains(index) && deferredPlans[index] != nil
            if let sparse = atlas.sparseMasks {
                writeSparse(sparse, to: upload, scratch: &scratch, bytesWritten: &bytesWritten, lastRegion: &lastRegion)
                upload.revision = next
                continue
            }
            if versioned, let source = (atlas as? RGBA8Atlas)?.sparseImages {
                var transferred: UInt64 = 0
                func write(_ rect: SIMD4<Int>, bytes: [UInt8]) {
                    bytes.withUnsafeBytes { buffer in
                        guard let base = buffer.baseAddress else { return }
                        upload.texture.replace(region: MTLRegionMake2D(rect.x, rect.y, rect.z, rect.w),
                                               mipmapLevel: 0, withBytes: base, bytesPerRow: rect.z * 4)
                    }
                    transferred &+= UInt64(bytes.count)
                    if shared {
                        directWrites?.recordDirectWrite(UInt64(bytes.count))
                        ImageUploadThreadCounters.increment(\.textureWrites)
                    }
                }
                if patches.indices.contains(index), let patch = patches[index],
                   upload.manualPixels == nil, upload.revision == patch.fromRevision, !source.pending.isEmpty {
                    source.uploads(incremental: true) {
                        upload.ring?.record(SIMD4<UInt32>(clamping: $0))
                        write($0, bytes: $1)
                    }
                } else {
                    upload.ring?.recordFullOverwrite()
                    let rows = max(1, 65536 / (source.width * 4))
                    for start in stride(from: 0, to: source.height, by: rows) {
                        let range = start..<min(start + rows, source.height)
                        write(SIMD4(0, start, source.width, range.count), bytes: source.makeRows(range))
                    }
                }
                upload.lastChange = upload.revision.map { ($0, next, region) }
                upload.revision = next
                upload.manualPixels = nil
                bytesWritten &+= transferred
                lastRegion = region
                continue
            }
            // A dense or caller-owned replacement has no sparse predecessor.
            upload.ring = nil
            atlas.texels.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress else { return }
                upload.texture.replace(
                    region: region, mipmapLevel: 0,
                    withBytes: base.advanced(by: (region.origin.y * atlas.width + region.origin.x) * channels),
                    bytesPerRow: atlas.width * channels
                )
            }
            upload.lastChange = upload.revision.map { ($0, next, region) }
            upload.revision = next
            upload.manualPixels = runtime ? nil : atlas.texels
            bytesWritten &+= UInt64(region.size.width * region.size.height * channels)
            lastRegion = region
        }
        if replaced {
            slots = uploads
            textures = uploads.map(\.texture)
        }
    }

    /// Keep only the live bitmaps and the largest transfer scratch on the
    /// CPU. A fresh texture needs a defined zero baseline even on devices
    /// that leave recycled texture bytes undefined.
    private static func writeSparse(
        _ source: SparseMaskSnapshot, to upload: PageUpload, scratch: inout [UInt8],
        bytesWritten: inout UInt64, lastRegion: inout MTLRegion?
    ) {
        let height = upload.texture.height
        if upload.sparse == nil {
            let rows = min(height, max(1, (64 * 1024) / source.width))
            let blank = [UInt8](repeating: 0, count: source.width * rows)
            blank.withUnsafeBytes { bytes in
                for y in stride(from: 0, to: height, by: rows) {
                    let region = MTLRegionMake2D(0, y, source.width, min(rows, height - y))
                    upload.texture.replace(region: region, mipmapLevel: 0, withBytes: bytes.baseAddress!,
                                           bytesPerRow: source.width)
                }
            }
            bytesWritten &+= UInt64(source.width * height)
            lastRegion = MTLRegionMake2D(0, 0, source.width, height)
        }
        source.upload(since: upload.sparse, scratch: &scratch) { rect, bytes in
            let region = MTLRegionMake2D(rect.x, rect.y, rect.z, rect.w)
            upload.texture.replace(region: region, mipmapLevel: 0, withBytes: bytes.baseAddress!,
                                   bytesPerRow: rect.z)
            bytesWritten &+= UInt64(bytes.count)
            lastRegion = region
        }
        upload.sparse = source.stamp
        upload.fillCompletion = nil
        source.stamp.acknowledge()
    }

    /// Shrinks oversized staging buffers back down (`#819` GPU give-back).
    public func trimUploads() {
        defer { syncUploadGauge() }
        frameWritePool?.pool.trim()
        demoteQuietUploads(at: ProcessInfo.processInfo.systemUptime)
        batchPrefix = nil
        lastBatchInstances = nil
        var keptBytes = 0, keptCount = 0
        instanceUploads.sort {
            $0.buffer.length + $0.compact.allocatedBytes < $1.buffer.length + $1.compact.allocatedBytes
        }
        let current = lastInstanceBuffer
        var discardedCurrent = false
        instanceUploads.removeAll { upload in
            guard !upload.inUse else { return false }
            let bytes = upload.buffer.length + upload.compact.allocatedBytes
            if keptCount >= Staging.idleKeepChunks || bytes > Staging.idleKeepBytes - keptBytes {
                if upload.buffer === current { discardedCurrent = true }
                return true
            }
            keptBytes += bytes
            keptCount += 1
            return false
        }
        if discardedCurrent {
            lastInstanceBuffer = nil
            bindingGeneration &+= 1
            batches.invalidate()
        }
    }

    public func forgetInstances() {
        defer { syncUploadGauge() }
        lastInstanceBuffer = nil
        activeCompact = nil
        activeOcclusion.giveBack()
        batchPrefix = nil
        instanceUploads.removeAll { !$0.inUse }
        lastBatchInstances = nil
        batches.invalidate()
    }

    /// Computes minimal page-binding batch ranges matching `render::upload::Renderer::batch_instances`.
    /// Plain rects/shadows/gradients inherit the active batch; only `KIND_IMAGE` (`params.x`) and
    /// `KIND_GLYPH` (`params.z`) start a new batch when the bound page changes.
    public func prepareBatches(
        instances: [RenderInstance],
        glyphPageCount: Int = 1,
        imagePageCount: Int = 1
    ) {
        let pageCounts = SIMD2(glyphPageCount, imagePageCount)
        let previous = lastBatchInstances
        let diff = batchPrefix?.instances.sharesStorage(with: instances) == true ? batchPrefix?.diff : nil
        batchPrefix = nil
        if pageCounts == batches.pageCounts, previous?.sharesStorage(with: instances) == true {
            return
        }
        if batches.prepare(instances, counts: pageCounts, diff: diff, previous: previous) {
            batchRuns &+= 1
        }
        lastBatchInstances = instances
        syncUploadGauge()
    }
}

extension AtlasUploader {
    func resetImagePages() {
        directImages.forget()
        nativeImageBindings?.clear()
        imageTexture = nil
        imageTextures.removeAll()
        imageUploads.removeAll()
        lastImageUploadRegion = nil
        imageSize = .zero
        imageRevision = 0
        bindingGeneration &+= 1
    }

    private struct ImagePatchSet {
        let writes: [SIMD4<UInt32>]
        let usedRows: UInt32
        let coversAll: Bool
    }

    /// Rotate only when an actual sample can race a write. Metal binds the
    /// texture and its sampler separately on every draw. Keeping a spare never
    /// restores a prior frame's glyph atlas, uniforms or outline bindings.
    private static func writableSharedImage(
        _ previous: PageUpload, disjoint: Bool, patches: () -> ImagePatchSet?
    ) throws -> (page: PageUpload, preserved: Bool) {
        func idle(_ page: PageUpload) -> Bool { !page.readers.contains(where: \.pending) }
        if disjoint || idle(previous) {
            previous.ring?.trimExcess(idle: idle)
            return (previous, true)
        }
        let texture = previous.texture
        let ring = previous.ring ?? PageTextureRing<PageUpload>(
            width: UInt32(texture.width), height: UInt32(texture.height))
        let spare = ring.takeLatest(idle: idle)
        let next: PageUpload
        if let spare { next = spare.texture }
        else {
            let size = SIMD2(texture.width, texture.height)
            next = PageUpload(texture: try blankImagePage(device: texture.device, size: size))
        }

        var preserved = false
        if let input = patches() {
            preserved = true
            let missed = ring.catchup(from: spare?.sequence ?? 0, incoming: input.writes,
                                      usedRows: input.usedRows, slotsCovered: input.coversAll)
            for rect in missed {
                guard copySharedTextureRect(from: texture, to: next.texture, rect: rect, bytesPerPixel: 4) else {
                    preserved = false
                    break
                }
                ImageUploadThreadCounters.increment(\.ringCatchupBytes, by: UInt64(rect.z) * UInt64(rect.w) * 4)
            }
        }
        // Only the active slot owns the ring. The old texture retains its
        // command-buffer references until the driver has finished sampling.
        previous.ring = nil
        ring.park(previous, idle: idle)
        next.ring = ring
        next.readers.removeAll(keepingCapacity: true)
        next.revision = preserved ? previous.revision : nil
        next.lastChange = nil
        next.manualPixels = nil
        ImageUploadThreadCounters.increment(\.ringRotations)
        return (next, preserved)
    }

    @discardableResult
    func trimImageSpares() -> Bool {
        var dropped = false
        for page in imageUploads {
            guard let ring = page.ring else { continue }
            if ring.trimIdle(idle: { !$0.readers.contains(where: \.pending) }) { dropped = true }
            if ring.spares.isEmpty { page.ring = nil }
        }
        return dropped
    }

    var imageSpareUsage: (count: Int, bytes: UInt64) {
        var count = 0
        var bytes: UInt64 = 0
        for page in imageUploads {
            guard let ring = page.ring else { continue }
            count += ring.spares.count
            bytes &+= UInt64(ring.spares.count) * UInt64(ring.width) * UInt64(ring.height) * 4
        }
        return (count, bytes)
    }

    private func publishDirect(_ uploads: [PageUpload], incremental: Bool = false) {
        imageUploads = uploads
        if incremental, imageTextures.count == uploads.count {
            for index in directImages.changedPages where uploads.indices.contains(index) {
                var texture = uploads[index].texture
                if let bindings = nativeImageBindings, bindings.views.indices.contains(index),
                   let view = bindings.views[index],
                   let native = view.texture.view(view.level, as: MetalImageTexture.self) {
                    texture = native.view
                }
                imageTextures[index] = texture
            }
        } else {
            imageTextures = uploads.map { $0.texture }
            overlayNativeImages()
        }
        imageTexture = imageTextures.first
        imageSize = directImages.firstSize
        imageRevision = directImages.current?.generation ?? 0
        bindingGeneration &+= 1
    }

    func uploadDirect(device: MTLDevice, images: inout ImageAtlas, retainingCPU: Bool) throws -> UploadedImages {
        guard !directImages.binding else { throw ImageUploadError.activeDraw }
        let placeholder = try missingImageTexture(device: device)
        let incremental = directImages.populated
        let shared = usesSharedTextures(device)
        var next: [PageUpload] = []
        if incremental { swap(&next, &imageUploads) }
        lastImageUploadRegion = nil
        let publication: UploadedImages
        do {
            publication = try directImages.upload(
                &images, limit: MetalTextureLimits.max2D(on: device), retainingCPU: retainingCPU,
                native: nativeImageBindings,
                resize: { count in
                    if next.count > count { next.removeLast(next.count - count) }
                    while next.count < count { next.append(PageUpload(texture: placeholder)) }
                },
                preparePage: { index, size, action, atlas in
                    guard let size else {
                        next[index] = PageUpload(texture: placeholder)
                        return false
                    }
                    let previous = next[index]
                    if action == .keep, previous.texture !== placeholder,
                       previous.texture.device.registryID == device.registryID,
                       previous.texture.width == size.x, previous.texture.height == size.y {
                        guard atlas.pageNeedsUpload(index) else { return true }
                        if shared && previous.texture.storageMode == .shared {
                            let choice = try Self.writableSharedImage(
                                previous, disjoint: atlas.pageWritesAllDisjoint(index)
                            ) {
                                var writes: [SIMD4<UInt32>] = []
                                guard atlas.peekPendingWriteRects(index, &writes) else { return nil }
                                return ImagePatchSet(writes: writes, usedRows: atlas.pageUsedRows(index),
                                                     coversAll: atlas.pageSlotsCoveredBy(index, writes))
                            }
                            next[index] = choice.page
                            if !choice.preserved || atlas.pages[index].fullUpload {
                                choice.page.ring?.recordFullOverwrite()
                            }
                            return choice.preserved
                        }
                        if !previous.readers.contains(where: \.pending) { return true }
                    }
                    // A new allocation discards the old ring. Replay every
                    // live slot on resize, device switch or managed storage.
                    next[index] = PageUpload(texture: try Self.blankImagePage(device: device, size: size))
                    return false
                },
                write: { index, rect, bytes in
                    let region = MTLRegionMake2D(rect.x, rect.y, rect.z, rect.w)
                    bytes.withUnsafeBytes { raw in
                        next[index].texture.replace(region: region, mipmapLevel: 0,
                                                    withBytes: raw.baseAddress!, bytesPerRow: rect.z * 4)
                    }
                    next[index].ring?.record(SIMD4<UInt32>(clamping: rect))
                    ImageUploadThreadCounters.increment(\.textureWrites)
                    if shared { self.frameWritePool?.pool.recordDirectWrite(UInt64(bytes.count)) }
                    self.lastImageUploadRegion = region
                })
        } catch {
            resetImagePages()
            throw error
        }
        imageUploadBytes &+= publication.uploadedBytes
        publishDirect(next, incremental: incremental)
        return publication
    }

    func pruneDirect(device: MTLDevice, atlas: ImageAtlas) throws -> Bool {
        guard !directImages.binding else { throw ImageUploadError.activeDraw }
        guard directImages.populated else { return false }
        let placeholder = try missingImageTexture(device: device)
        var next = imageUploads
        let dropped = try directImages.prune(atlas, native: nativeImageBindings, resize: { count in
            next.removeLast(next.count - count)
        }, discard: { index in
            next[index] = PageUpload(texture: placeholder)
        })
        if dropped || next.count != imageUploads.count { publishDirect(next) }
        let trimmed = trimImageSpares()
        return dropped || trimmed
    }

    private static func blankImagePage(device: MTLDevice, size: SIMD2<Int>) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: size.x, height: size.y, mipmapped: false)
        desc.usage = [.shaderRead]
        desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        guard let texture = device.makeTexture(descriptor: desc) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(
                resource: "Image page", width: size.x, height: size.y)
        }
        ImageUploadThreadCounters.increment(\.texturesCreated)
        // Holes around sparse slots sample transparent. Keep the temporary
        // zero page bounded even for very large standalone images.
        let stride = size.x * 4
        let rows = min(size.y, max(1, 65_536 / stride))
        [UInt8](repeating: 0, count: rows * stride).withUnsafeBytes { raw in
            for y in Swift.stride(from: 0, to: size.y, by: rows) {
                let region = MTLRegionMake2D(0, y, size.x, min(rows, size.y - y))
                texture.replace(region: region, mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: stride)
            }
        }
        return texture
    }
}
#endif
