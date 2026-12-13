import Foundation
import Rune
#if canImport(Metal)
import Metal
#endif

/// Uniforms matching `fx_firesim_step_kernel` in `RuneFXShaders.swift`.
public struct FireSimKernelParams: Sendable, Equatable {
    public var dt: Float
    public var buoyancy: Float
    public var cooling: Float
    public var smoke: Float

    public init(dt: Float, buoyancy: Float, cooling: Float, smoke: Float) {
        self.dt = dt
        self.buoyancy = buoyancy
        self.cooling = cooling
        self.smoke = smoke
    }
}

/// Uniforms matching `FireSimUniform` (96 bytes) in `firesim` kernels (`RuneFXShaders.fireSimShader`).
public struct FireSimUniform: Sendable, Equatable {
    public var dims: SIMD4<Float>
    public var origin: SIMD4<Float>
    public var shape: SIMD4<Float>
    public var shape2: SIMD4<Float>
    public var fire: SIMD4<Float>
    public var fire2: SIMD4<Float>

    public init(
        dims: SIMD4<Float> = .zero,
        origin: SIMD4<Float> = .zero,
        shape: SIMD4<Float> = .zero,
        shape2: SIMD4<Float> = .zero,
        fire: SIMD4<Float> = .zero,
        fire2: SIMD4<Float> = .zero
    ) {
        self.dims = dims
        self.origin = origin
        self.shape = shape
        self.shape2 = shape2
        self.fire = fire
        self.fire2 = fire2
    }
}

#if canImport(Metal)
/// The 6 Metal compute pipelines backing the stable-fluids fire solver (`curl`, `forces`, `divergence`, `jacobi`, `project`, `advect`).
public struct FireSimPipelines: @unchecked Sendable {
    public let curl: MTLComputePipelineState
    public let forces: MTLComputePipelineState
    public let divergence: MTLComputePipelineState
    public let jacobi: MTLComputePipelineState
    public let project: MTLComputePipelineState
    public let advect: MTLComputePipelineState

    private static let names = ["curl", "forces", "divergence", "jacobi", "project", "advect"]
    public static var count: Int { names.count }

    public init(device: MTLDevice, library: MTLLibrary? = nil,
                pipelineCache: MetalPipelineCache? = nil) throws {
        let lib: MTLLibrary
        if let library {
            lib = library
        } else {
            lib = try ShaderLibraryCache.load(
                named: "fx_firesim",
                source: RuneFXShaders.fireSimShader,
                requiredFunction: "fx_firesim_step_kernel",
                bundle: RuneFXShaders.resourceBundle,
                on: device
            )
        }
        let states = try FxMetalCompiler.compile(Self.names) { name in
            guard let fn = lib.makeFunction(name: name) else {
                throw FxRendererError.shaderCompileFailed("Missing firesim kernel '\(name)'")
            }
            if let pipelineCache {
                let descriptor = MTLComputePipelineDescriptor()
                descriptor.computeFunction = fn
                descriptor.label = name
                return try pipelineCache.makeComputePipelineState(descriptor: descriptor)
            }
            return try device.makeComputePipelineState(function: fn)
        }
        (curl, forces, divergence, jacobi, project, advect) =
            (states[0], states[1], states[2], states[3], states[4], states[5])
    }
}
#endif

/// Claim key identifying a fire simulation grid across frames.
public struct FireSimKey: Sendable, Equatable, Hashable {
    public let seed: UInt32
    public let style: UInt32
    public let width: UInt32
    public let height: UInt32

    public init(seed: UInt32, style: UInt32, width: UInt32, height: UInt32) {
        self.seed = seed
        self.style = style
        self.width = width
        self.height = height
    }
}

/// Which fire a grid serves: the key also records the allocated dimensions.
public struct FireSimClaim: Sendable, Equatable {
    public var key: FireSimKey
    public var origin: SIMD2<Float>
    public var usedFrame: UInt64

    public init(key: FireSimKey, origin: SIMD2<Float>, usedFrame: UInt64) {
        self.key = key
        self.origin = origin
        self.usedFrame = usedFrame
    }

    /// Brief occlusion keeps the grid warm for eight missed frames.
    public func isAlive(at frame: UInt64) -> Bool {
        frame <= usedFrame || frame - usedFrame <= 1 + FireSim.gridGraceFrames
    }
}

/// Where a planned simulation run starts.
public enum FireSimStart: Sendable, Equatable {
    case `continue`(t0: Float)
    case reset(t0: Float)

    public var t0: Float {
        switch self {
        case .continue(let t0), .reset(let t0): return t0
        }
    }

    public var isReset: Bool {
        if case .reset = self { return true }
        return false
    }
}

/// Planned simulation steps for one grid in the current frame.
public struct FireSimPlan: Sendable, Equatable {
    let batch: FireSimClock.Batch
    let frozen: Bool
    public var steps: Int { batch.steps }
    public var start: FireSimStart { batch.start }
    public var warmupRemaining: Int { batch.next.remaining }

    /// The simulation time supplied to the shader for a zero-based step.
    public func time(atStep k: Int) -> Float {
        precondition((0..<steps).contains(k))
        return batch.stepTime(k)
    }

    public let kernelParams: FireSimKernelParams
    public let uniform: FireSimUniform
    public let gridSize: SIMD2<UInt32>
    public let cellSize: Float
}

/// Current lifecycle phase of a fire simulation grid in a frame.
public enum FireSimPhase: Sendable, Equatable {
    case idle
    case planned(FireSimPlan)
    case stepped
}

private final class FireSimGrid: @unchecked Sendable {
    var id: UInt64 = 0
    var claim: FireSimClaim
    let size: SIMD2<UInt32>
    #if canImport(Metal)
    let textures: [MTLTexture]
    let scalars: [MTLTexture]
    #endif
    var currentIndex: Int = 0
    var clock = FireSimClock()
    var refine: FireSimGrid?
    var desired: SIMD2<UInt32> = .zero
    var settledFrames = 0
    var isWarming: Bool {
        if case .planned(let p) = phase, p.start.isReset || p.warmupRemaining > 0 { return true }
        return clock.remaining > 0
    }
    var isPlanned: Bool {
        if case .planned = phase { return true }
        return false
    }
    var finalGrid: FireSimGrid {
        if let refine, case .planned(let p) = refine.phase, p.warmupRemaining == 0 { return refine }
        return self
    }
    var finalIndex: Int {
        if case .planned(let p) = phase { return currentIndex ^ (p.steps & 1) }
        return currentIndex
    }
    var phase: FireSimPhase = .idle

    #if canImport(Metal)
    init(
        claim: FireSimClaim,
        size: SIMD2<UInt32>,
        textures: [MTLTexture],
        scalars: [MTLTexture]
    ) {
        self.claim = claim
        self.size = size
        self.textures = textures
        self.scalars = scalars
    }
    #else
    init(claim: FireSimClaim, size: SIMD2<UInt32>) {
        self.claim = claim
        self.size = size
    }
    #endif
}

/// Fire and smoke simulation planner & ping-pong state manager.
///
/// Matches upstream `crates/rune-fx/src/sim.rs`: fixed `1/60s` steps, capped per frame (`maxSteps = 4`)
/// with initial warmup (`1.2s`) on new grids or time rewinds. Supports both full 6-pass Metal compute
/// solving (`record(commandBuffer:pipelines:)`) and headless CPU stepping (`stepCPU()`).
public final class FireSim: @unchecked Sendable {
    let identity = UUID()
    public static let dt: Float = 1.0 / 60.0
    public static let jacobiIterations: Int = 14
    public static let maxSteps: Int = 4
    public static let warmupSeconds: Float = 1.2
    public static let warmupSteps = 72
    public static let warmupStepsPerFrame = 6
    public static let gridGraceFrames: UInt64 = 8
    public static let refineStableFrames = 12
    public private(set) var syncWarmup = false
    private var warmupBudget: Int { syncWarmup ? Self.warmupSteps : Self.warmupStepsPerFrame }
    public func setSyncWarmup(_ enabled: Bool) { syncWarmup = enabled }
    public static let maxSlots: Int = 80
    public static let slotStride: Int = 256

    #if canImport(Metal)
    private let device: MTLDevice?
    #endif
    private var grids: [FireSimGrid] = []
    private var nextGridID: UInt64 = 0
    public private(set) var frame: UInt64 = 0

    #if canImport(Metal)
    public init(device: MTLDevice? = nil) {
        self.device = device
    }
    #else
    public init() {}
    #endif

    public var gridCount: Int {
        grids.count
    }

    public var pending: Bool {
        grids.contains { $0.isPlanned || $0.refine?.isPlanned == true }
    }

    /// Only visible layers keep an event-driven renderer awake.
    public var warmingUp: Bool {
        grids.contains { $0.claim.usedFrame == frame && ($0.isWarming || $0.refine?.isWarming == true) }
    }

    public func beginFrame() {
        frame &+= 1
        let f = frame
        grids.removeAll { grid in
            guard grid.claim.isAlive(at: f) else { return true }
            grid.phase = .idle
            grid.refine?.phase = .idle
            return false
        }
    }

    /// The stateless convenience API returns the full synchronous schedule. The
    /// frame planner carries its clock between calls and budgets six warmup steps.
    public static func schedule(prev: Float?, target: Float, frozen: Bool) -> (steps: Int, start: FireSimStart) {
        let batch = FireSimClock(time: prev, target: prev).schedule(target, frozen: frozen, budget: warmupSteps)
        return (batch.steps, batch.start)
    }

    /// Pick the nearest unclaimed grid matching `key` to `origin`.
    public static func pickGrid(
        claims: [FireSimClaim],
        key: FireSimKey,
        origin: SIMD2<Float>,
        frame: UInt64
    ) -> Int? {
        var bestIdx: Int?
        var bestDist = Float.greatestFiniteMagnitude
        for (i, c) in claims.enumerated() where c.key == key && c.usedFrame != frame {
            let dx = c.origin.x - origin.x
            let dy = c.origin.y - origin.y
            let d2 = dx * dx + dy * dy
            if d2 < bestDist {
                bestDist = d2
                bestIdx = i
            }
        }
        return bestIdx
    }

    /// Find or allocate the grid for a fire layer covering `domain` (pt) and plan this frame's steps.
    /// Returns `(gridIndex, extentInPt)`.
    public func plan(
        layer: FxLayer,
        params: FireParams,
        domain: FxRect,
        frozen: Bool = false
    ) -> (gridIndex: Int, extent: SIMD2<Float>) {
        let placed = place(layer: layer, params: params, domain: domain, frozen: frozen)
        return (placed.index, placed.extent)
    }

    private func makeGrid(key: FireSimKey, origin: SIMD2<Float>) -> FireSimGrid {
        let size = SIMD2(key.width, key.height)
        let claim = FireSimClaim(key: key, origin: origin, usedFrame: frame)
        #if canImport(Metal)
        let (textures, scalars) = allocateResources(size: size)
        let grid = FireSimGrid(claim: claim, size: size, textures: textures, scalars: scalars)
        #else
        let grid = FireSimGrid(claim: claim, size: size)
        #endif
        nextGridID &+= 1
        grid.id = nextGridID
        return grid
    }

    private func pick(key: FireSimKey, origin: SIMD2<Float>, domain: FxRect,
                      desired: FireGridLayout, frozen: Bool) -> (Int, FireGridLayout)? {
        var best: (index: Int, layout: FireGridLayout)?
        var distance = Float.infinity
        for (index, grid) in grids.enumerated() {
            let c = grid.claim
            guard c.key.seed == key.seed, c.key.style == key.style, c.usedFrame != frame,
                  !frozen || grid.size == desired.size,
                  let layout = desired.reusing(grid.size, for: domain) else { continue }
            let d = origin - c.origin
            let squared = d.x * d.x + d.y * d.y
            if let other = best {
                if squared > distance { continue }
                if squared == distance {
                    let exact = grid.size == desired.size
                    let previousExact = other.layout.size == desired.size
                    if exact != previousExact ? !exact : c.usedFrame <= grids[other.index].claim.usedFrame { continue }
                }
            }
            best = (index, layout)
            distance = squared
        }
        return best
    }

    func place(layer: FxLayer, params: FireParams, domain: FxRect, frozen: Bool) -> FireGridPlacement {
        let desired = FireGridLayout.ideal(for: domain)
        let style: UInt32
        switch params.style {
        case .top: style = 0
        case .border: style = 1
        case .heat: style = 2
        case .embers: style = 3
        }
        let key = FireSimKey(seed: layer.seed, style: style, width: desired.size.x, height: desired.size.y)
        let origin = SIMD2(domain.x + domain.w * 0.5, domain.y + domain.h)
        let index: Int
        var layout: FireGridLayout
        if let found = pick(key: key, origin: origin, domain: domain, desired: desired, frozen: frozen) {
            (index, layout) = found
        } else {
            index = grids.count
            layout = desired
            grids.append(makeGrid(key: key, origin: origin))
        }
        let batch = grids[index].clock.schedule(layer.time, frozen: frozen, budget: warmupBudget)
        if layout.size != desired.size && batch.reset {
            grids[index] = makeGrid(key: key, origin: origin)
            layout = desired
        }
        let grid = grids[index]
        grid.claim.origin = origin
        grid.claim.usedFrame = frame
        if !frozen && batch.next.remaining == 0 && layout.needsRefinement(to: desired) {
            if grid.desired != desired.size {
                grid.desired = desired.size
                grid.settledFrames = 0
                grid.refine = nil
            }
            grid.settledFrames = min(grid.settledFrames + 1, Self.refineStableFrames)
            if grid.settledFrames == Self.refineStableFrames && grid.refine == nil {
                grid.refine = makeGrid(key: key, origin: origin)
            }
        } else {
            grid.settledFrames = 0
            grid.refine = nil
        }
        // Use only leftover steps for the replacement until it can finish in
        // one batch. In that frame, point the draw at the replacement directly.
        if let next = grid.refine {
            next.claim.origin = origin
            next.claim.usedFrame = frame
            let all = next.clock.schedule(layer.time, frozen: false, budget: warmupBudget)
            let topLeft = SIMD2(domain.x, domain.y)
            if all.next.remaining == 0 {
                grid.phase = .idle
                next.phase = Self.phase(all, layer, params, desired, topLeft, false)
                return FireGridPlacement(index: index, origin: topLeft, extent: desired.extent, fadeWidth: domain.w)
            }
            let spare = warmupBudget - batch.steps
            if spare > 0 {
                let partial = next.clock.schedule(layer.time, frozen: false, budget: spare)
                next.phase = Self.phase(partial, layer, params, desired, topLeft, false)
            }
        }
        let (world, fade) = layout.placement(in: domain, desired: desired)
        grid.phase = Self.phase(batch, layer, params, layout, world, frozen)
        return FireGridPlacement(index: index, origin: world, extent: layout.extent, fadeWidth: fade)
    }

    private static func phase(_ batch: FireSimClock.Batch, _ layer: FxLayer, _ params: FireParams,
                              _ grid: FireGridLayout, _ origin: SIMD2<Float>, _ frozen: Bool) -> FireSimPhase {
        guard batch.steps > 0 else { return .idle }
        let r = layer.shape.rect
        let speed = max(params.speed / 1.5, 0.05)
        let rise = min(max(params.height * 2.2, 20.0), 140.0) * sqrt(speed)
        let cooling = 1.15 * rise / max(params.height, 4.0)
        let kp = FireSimKernelParams(dt: Self.dt, buoyancy: rise, cooling: cooling, smoke: max(params.smoke, 0.0) * 0.6)
        let uniform = FireSimUniform(
            dims: SIMD4(Float(grid.size.x), Float(grid.size.y), grid.cell, Self.dt),
            origin: SIMD4(origin.x, origin.y, 0, 0),
            shape: SIMD4(r.x + r.w * 0.5, r.y + r.h * 0.5, r.w * 0.5, r.h * 0.5),
            shape2: SIMD4(layer.shape.radius, Float(layer.seed % 65_536), rise, max(params.scale, 2.0)),
            fire: SIMD4(rise * 3.0, cooling, kp.smoke, 0.25 + 0.6 * params.warp),
            fire2: SIMD4(rise * (0.3 + 1.5 * params.swirl), speed, 1.4, 2.0)
        )
        return .planned(FireSimPlan(batch: batch, frozen: frozen, kernelParams: kp, uniform: uniform,
                                    gridSize: grid.size, cellSize: grid.cell))
    }

    public func plannedSteps(at index: Int) -> Int {
        guard index >= 0 && index < grids.count else { return 0 }
        let grid = grids[index]
        var count = 0
        if case .planned(let p) = grid.phase { count += p.steps }
        if case .planned(let p) = grid.refine?.phase { count += p.steps }
        return count
    }

    public func simTime(at index: Int) -> Float? {
        guard grids.indices.contains(index) else { return nil }
        return grids[index].clock.time
    }

    /// IDs survive pruning and replacement. OpenGL keys its texture sets by these IDs.
    package func gridID(at index: Int) -> UInt64 { grids[index].finalGrid.id }

    package var activeGridIDs: Set<UInt64> {
        var ids: Set<UInt64> = []
        for g in grids {
            ids.insert(g.id)
            if let r = g.refine { ids.insert(r.id) }
        }
        return ids
    }

    /// Complete exactly those plans that reached the backend successfully. A
    /// partial write invalidates that grid and forces a reset before retrying.
    private func recordPlanned(_ encode: (FireSimGrid, FireSimPlan) throws -> Void) rethrows {
        func recordOne(_ grid: FireSimGrid) throws {
            guard case .planned(let plan) = grid.phase else { return }
            do {
                try encode(grid, plan)
                grid.currentIndex ^= plan.steps & 1
                grid.clock = plan.batch.next
                grid.phase = .stepped
            } catch {
                grid.clock = FireSimClock()
                grid.currentIndex = 0
                let reset = grid.clock.schedule(plan.batch.anchor, frozen: plan.frozen, budget: warmupBudget)
                grid.phase = .planned(FireSimPlan(batch: reset, frozen: plan.frozen, kernelParams: plan.kernelParams,
                                                  uniform: plan.uniform, gridSize: plan.gridSize, cellSize: plan.cellSize))
                throw error
            }
        }
        for i in grids.indices {
            let grid = grids[i]
            try recordOne(grid)
            if let refine = grid.refine {
                try recordOne(refine)
                if refine.clock.time != nil && refine.clock.remaining == 0 { grids[i] = refine }
            }
        }
    }

    package func recordPlans(_ encode: (UInt64, FireSimPlan) throws -> Void) rethrows {
        try recordPlanned { try encode($0.id, $1) }
    }

    public func phase(at index: Int) -> FireSimPhase? {
        guard grids.indices.contains(index) else { return nil }
        return grids[index].finalGrid.phase
    }

    /// The ping-pong texture index (`0` or `1`) that will hold the final state for this frame.
    public func finalPingPongIndex(at index: Int) -> Int {
        guard grids.indices.contains(index) else { return 0 }
        return grids[index].finalGrid.finalIndex
    }

    #if canImport(Metal)
    /// The state texture a fire layer should sample this frame (after its planned steps).
    public func finalTexture(at index: Int) -> MTLTexture? {
        guard index >= 0 && index < grids.count else { return nil }
        let g = grids[index].finalGrid
        guard !g.textures.isEmpty else { return nil }
        return g.textures[finalPingPongIndex(at: index)]
    }
    #endif

    /// Advance planned grids on CPU (updates ping-pong state, `simTime`, and `phase`) without GPU encoding.
    @discardableResult
    public func stepCPU() -> Bool {
        guard pending else { return false }
        recordPlanned { _, _ in }
        return true
    }

    #if canImport(Metal)
    /// Record full 6-pass stable-fluids compute solver (`curl`, `forces`, `divergence`, 14x `jacobi`,
    /// `project`, `advect`) for all planned grids onto `commandBuffer`.
    @discardableResult
    public func record(commandBuffer: MTLCommandBuffer, pipelines: FireSimPipelines) -> Bool {
        record(commandBuffer: commandBuffer, pipelines: pipelines, pass: nil)
    }

    @discardableResult
    public func record(commandBuffer: MTLCommandBuffer, pipelines: FireSimPipelines, pass: MTLComputePassDescriptor?) -> Bool {
        guard pending else { return false }

        let compute = pass.map { commandBuffer.makeComputeCommandEncoder(descriptor: $0) } ?? commandBuffer.makeComputeCommandEncoder()
        guard let encoder = compute else { return false }
        encoder.label = "fx firesim"
        let tpg = MTLSize(width: 8, height: 8, depth: 1)

        recordPlanned { g, plan in
            if g.textures.count == 2 && g.scalars.count == 4 {
                let curlTex = g.scalars[0]
                let divTex = g.scalars[1]
                let p0Tex = g.scalars[2]
                let p1Tex = g.scalars[3]
                let wg = MTLSize(
                    width: (Int(g.size.x) + 7) / 8,
                    height: (Int(g.size.y) + 7) / 8,
                    depth: 1
                )
                let count = min(plan.steps, Self.maxSlots)
                for k in 0..<count {
                    let x = g.textures[g.currentIndex ^ (k & 1)]
                    let y = g.textures[g.currentIndex ^ (k & 1) ^ 1]

                    var uniform = plan.uniform
                    uniform.origin.z = plan.time(atStep: k)
                    uniform.origin.w = plan.start.isReset && k == 0 ? 1 : 0
                    encoder.setBytes(&uniform, length: MemoryLayout<FireSimUniform>.stride, index: 0)

                    encoder.setComputePipelineState(pipelines.curl)
                    encoder.setTexture(x, index: 0)
                    encoder.setTexture(curlTex, index: 4)
                    encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)

                    encoder.setComputePipelineState(pipelines.forces)
                    encoder.setTexture(x, index: 0)
                    encoder.setTexture(y, index: 1)
                    encoder.setTexture(curlTex, index: 2)
                    encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)

                    encoder.setComputePipelineState(pipelines.divergence)
                    encoder.setTexture(y, index: 0)
                    encoder.setTexture(divTex, index: 4)
                    encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)

                    encoder.setComputePipelineState(pipelines.jacobi)
                    for j in 0..<Self.jacobiIterations {
                        if (j & 1) == 0 {
                            encoder.setTexture(p0Tex, index: 2)
                            encoder.setTexture(divTex, index: 3)
                            encoder.setTexture(p1Tex, index: 4)
                        } else {
                            encoder.setTexture(p1Tex, index: 2)
                            encoder.setTexture(divTex, index: 3)
                            encoder.setTexture(p0Tex, index: 4)
                        }
                        encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)
                    }

                    encoder.setComputePipelineState(pipelines.project)
                    encoder.setTexture(y, index: 0)
                    encoder.setTexture(x, index: 1)
                    encoder.setTexture(p0Tex, index: 2)
                    encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)

                    encoder.setComputePipelineState(pipelines.advect)
                    encoder.setTexture(x, index: 0)
                    encoder.setTexture(y, index: 1)
                    encoder.dispatchThreadgroups(wg, threadsPerThreadgroup: tpg)

                }
            }
        }

        encoder.endEncoding()
        return true
    }

    /// Record compute passes for all planned grids onto `commandBuffer` using a single custom compute pipeline.
    @discardableResult
    public func record(commandBuffer: MTLCommandBuffer, pipeline: MTLComputePipelineState) -> Bool {
        guard pending else { return false }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return false }
        encoder.label = "fx firesim"
        encoder.setComputePipelineState(pipeline)

        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)

        recordPlanned { g, plan in
            if g.textures.count == 2 {
                var kp = plan.kernelParams
                let gridThreads = MTLSize(width: Int(g.size.x), height: Int(g.size.y), depth: 1)
                for k in 0..<plan.steps {
                    let src = g.textures[g.currentIndex ^ (k & 1)]
                    let dst = g.textures[g.currentIndex ^ (k & 1) ^ 1]
                    encoder.setTexture(src, index: 0)
                    encoder.setTexture(dst, index: 1)
                    encoder.setBytes(&kp, length: MemoryLayout<FireSimKernelParams>.stride, index: 0)
                    encoder.dispatchThreads(gridThreads, threadsPerThreadgroup: threadsPerGroup)
                }
            }
        }

        encoder.endEncoding()
        return true
    }

    private func allocateResources(size: SIMD2<UInt32>) -> ([MTLTexture], [MTLTexture]) {
        guard let device else { return ([], []) }
        func makeTex(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format,
                width: Int(size.x),
                height: Int(size.y),
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private
            let tex = device.makeTexture(descriptor: desc)
            tex?.label = label
            return tex
        }
        guard let a = makeTex(.rgba16Float, "fx sim state a"),
              let b = makeTex(.rgba16Float, "fx sim state b"),
              let curl = makeTex(.r32Float, "fx sim curl"),
              let div = makeTex(.r32Float, "fx sim div"),
              let p0 = makeTex(.r32Float, "fx sim p0"),
              let p1 = makeTex(.r32Float, "fx sim p1") else {
            return ([], [])
        }
        return ([a, b], [curl, div, p0, p1])
    }
    #endif
}
