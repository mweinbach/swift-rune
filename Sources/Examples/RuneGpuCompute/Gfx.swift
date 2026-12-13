import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif
import Rune

/// Constants, ABI uniforms, and CPU reference helpers for `RuneGpuCompute`
/// (`examples/gpu-compute/src/gfx.rs`, `#2995`).
public enum GpuComputeGfx {
    /// The effect slot's mark (`SLOT` in `examples/gpu-compute/src/gfx.rs`).
    public static let slot: UInt32 = 1
    /// Effect slot size in logical points (`WIDTH`, `HEIGHT`).
    public static let width: Float = 320.0
    public static let height: Float = 200.0
    /// Texture resolution in pixels: the slot at 2x (`SIZE = [640, 400]`).
    public static let textureSize = SIMD2<UInt32>(640, 400)

    /// Where the pipeline binary archive cache lives between launches (`cache_file`).
    public static func cacheFile(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        AppDirs.resolve(appId: "gpu-compute", environment: environment)
            .cache
            .appendingPathComponent("pipelines.bin")
    }

    /// Expected indirect workgroup counts written by `compute_size` (`(size + 7) / 8`).
    public static func expectedWorkgroups(
        for size: SIMD2<UInt32> = textureSize
    ) -> GpuComputeDispatchCounts {
        GpuComputeDispatchCounts(
            x: (size.x + 7) / 8,
            y: (size.y + 7) / 8,
            z: 1
        )
    }

    /// Pure-Swift CPU reference matching `compute_draw` in `GpuComputeShaders.computeMSL`.
    public static func samplePatternColor(
        x: UInt32,
        y: UInt32,
        height: UInt32 = textureSize.y,
        time: Float
    ) -> SIMD4<Float> {
        let invH = height > 0 ? Float(height) : 1.0
        let px = Float(x) / invH
        let py = Float(y) / invH
        let v = Float(Foundation.sin(Double(px * 9.0 + time)))
            + Float(Foundation.sin(Double((py * 7.0 - time) * 1.3)))
            + Float(Foundation.sin(Double((px + py) * 6.0 + time * 0.7)))
        let r = 0.5 + 0.5 * Float(Foundation.cos(Double(0.0 + v * 1.7)))
        let g = 0.5 + 0.5 * Float(Foundation.cos(Double(2.1 + v * 1.7)))
        let b = 0.5 + 0.5 * Float(Foundation.cos(Double(4.2 + v * 1.7)))
        return SIMD4<Float>(r, g, b, 1.0)
    }
}

/// Uniform buffer passed to `compute_size` and `compute_draw` (16-byte aligned).
/// Mirrors WGSL `struct Params { size: vec2<u32>, time: f32, pad: f32 }`.
public struct GpuComputeParams: Sendable, Equatable {
    public var size: SIMD2<UInt32>
    public var time: Float
    public var pad: Float

    public init(size: SIMD2<UInt32> = GpuComputeGfx.textureSize, time: Float = 0, pad: Float = 0) {
        self.size = size
        self.time = time
        self.pad = pad
    }
}

/// Indirect threadgroup count buffer matching `MTLDispatchThreadgroupsIndirectArguments` (12 bytes).
/// Mirrors WGSL `array<u32, 3>`.
public struct GpuComputeDispatchCounts: Sendable, Equatable {
    public var x: UInt32
    public var y: UInt32
    public var z: UInt32

    public init(x: UInt32 = 0, y: UInt32 = 0, z: UInt32 = 0) {
        self.x = x
        self.y = y
        self.z = z
    }
}

/// Uniform placement struct passed to `paint_vs` and `paint_fs` (32 bytes, 16-byte aligned).
/// Mirrors WGSL `struct Place { rect: vec4<f32>, viewport: vec2<f32>, encoded: f32, pad: f32 }`.
public struct GpuComputePlace: Sendable, Equatable {
    public var rect: SIMD4<Float>
    public var viewport: SIMD2<Float>
    public var encoded: Float
    public var pad: Float

    public init(
        rect: SIMD4<Float>,
        viewport: SIMD2<Float>,
        encoded: Float,
        pad: Float = 0
    ) {
        self.rect = rect
        self.viewport = viewport
        self.encoded = encoded
        self.pad = pad
    }
}

/// Metal Shading Language translations of `COMPUTE` and `PAINT` from `examples/gpu-compute/src/gfx.rs`.
public enum GpuComputeShaders {
    public static let computeMSL = """
    #include <metal_stdlib>
    using namespace metal;

    struct Params {
        uint2 size;
        float time;
        float pad;
    };

    // Writes the workgroup counts `compute_draw` runs with: the GPU sizes the work.
    kernel void compute_size(
        constant Params& params [[buffer(0)]],
        device uint* counts [[buffer(1)]],
        uint gid [[thread_position_in_grid]]
    ) {
        if (gid != 0u) { return; }
        counts[0] = (params.size.x + 7u) / 8u;
        counts[1] = (params.size.y + 7u) / 8u;
        counts[2] = 1u;
    }

    kernel void compute_draw(
        constant Params& params [[buffer(0)]],
        texture2d<float, access::write> image [[texture(0)]],
        uint2 id [[thread_position_in_grid]]
    ) {
        if (id.x >= params.size.x || id.y >= params.size.y) { return; }
        float2 p = float2(id) / float(params.size.y);
        float t = params.time;
        float v = sin(p.x * 9.0f + t)
                + sin((p.y * 7.0f - t) * 1.3f)
                + sin((p.x + p.y) * 6.0f + t * 0.7f);
        float3 c = 0.5f + 0.5f * cos(float3(0.0f, 2.1f, 4.2f) + v * 1.7f);
        image.write(float4(c, 1.0f), id);
    }
    """

    public static let paintMSL = """
    #include <metal_stdlib>
    using namespace metal;

    struct Place {
        float4 rect;
        float2 viewport;
        float encoded;
        float pad;
    };

    struct PaintOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex PaintOut paint_vs(
        uint i [[vertex_id]],
        constant Place& place [[buffer(0)]]
    ) {
        float2 corner = float2(float(i & 1u), float(i >> 1u));
        float2 at = (place.rect.xy + corner * place.rect.zw) / place.viewport * 2.0f - 1.0f;
        PaintOut out;
        out.position = float4(at.x, -at.y, 0.0f, 1.0f);
        out.uv = corner;
        return out;
    }

    fragment float4 paint_fs(
        PaintOut in [[stage_in]],
        constant Place& place [[buffer(0)]],
        texture2d<float> image [[texture(0)]],
        sampler filtering [[sampler(0)]]
    ) {
        float3 c = image.sample(filtering, in.uv).rgb;
        // The pattern is sRGB-encoded; a linear frame's target encodes on write.
        float3 rgb = place.encoded > 0.5f ? c : pow(max(c, float3(0.0f)), float3(2.2f));
        return float4(rgb, 1.0f);
    }
    """
}

#if canImport(Metal)

public enum GpuComputeEngineError: Error, CustomStringConvertible {
    case missingShaderFunction(String)
    case resourceAllocationFailed(String)

    public var description: String {
        switch self {
        case .missingShaderFunction(let name):
            return "Missing Metal shader entry point '\(name)' in RuneGpuCompute"
        case .resourceAllocationFailed(let resource):
            return "Failed to allocate Metal \(resource) for RuneGpuCompute"
        }
    }
}

/// Pipelines, indirect dispatch buffers, and pattern texture owned for one `DeviceKey`
/// (`examples/gpu-compute/src/gfx.rs::Engine`).
public final class GpuComputeEngine: @unchecked Sendable {
    public let key: DeviceKey
    public let sizePipeline: MTLComputePipelineState
    public let drawPipeline: MTLComputePipelineState
    public let paramsBuffer: MTLBuffer
    public let countsBuffer: MTLBuffer
    public let texture: MTLTexture
    public let sampler: MTLSamplerState
    public let binaryArchiveSaved: Bool

    private let paintVertex: MTLFunction
    private let paintFragment: MTLFunction
    private let paintLock = NSLock()
    private var paintPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    public init(device: MTLDevice, key: DeviceKey, cacheFile: URL? = nil) throws {
        self.key = key

        let archive: MTLBinaryArchive? = Self.openBinaryArchive(device: device, cacheFile: cacheFile)

        let computeLibrary = try device.makeLibrary(source: GpuComputeShaders.computeMSL, options: nil)
        guard let sizeFn = computeLibrary.makeFunction(name: "compute_size") else {
            throw GpuComputeEngineError.missingShaderFunction("compute_size")
        }
        guard let drawFn = computeLibrary.makeFunction(name: "compute_draw") else {
            throw GpuComputeEngineError.missingShaderFunction("compute_draw")
        }

        let sizeDesc = MTLComputePipelineDescriptor()
        sizeDesc.label = "gpu-compute.size"
        sizeDesc.computeFunction = sizeFn
        if let archive {
            sizeDesc.binaryArchives = [archive]
            try? archive.addComputePipelineFunctions(descriptor: sizeDesc)
        }
        self.sizePipeline = try device.makeComputePipelineState(
            descriptor: sizeDesc,
            options: [],
            reflection: nil
        )

        let drawDesc = MTLComputePipelineDescriptor()
        drawDesc.label = "gpu-compute.draw"
        drawDesc.computeFunction = drawFn
        if let archive {
            drawDesc.binaryArchives = [archive]
            try? archive.addComputePipelineFunctions(descriptor: drawDesc)
        }
        self.drawPipeline = try device.makeComputePipelineState(
            descriptor: drawDesc,
            options: [],
            reflection: nil
        )

        guard let paramsBuf = device.makeBuffer(
            length: MemoryLayout<GpuComputeParams>.stride,
            options: .storageModeShared
        ) else {
            throw GpuComputeEngineError.resourceAllocationFailed("params buffer")
        }
        paramsBuf.label = "gpu-compute.params"
        self.paramsBuffer = paramsBuf

        guard let countsBuf = device.makeBuffer(
            length: MemoryLayout<GpuComputeDispatchCounts>.stride,
            options: .storageModeShared
        ) else {
            throw GpuComputeEngineError.resourceAllocationFailed("counts buffer")
        }
        countsBuf.label = "gpu-compute.counts"
        self.countsBuffer = countsBuf

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: Int(GpuComputeGfx.textureSize.x),
            height: Int(GpuComputeGfx.textureSize.y),
            mipmapped: false
        )
        texDesc.usage = [.shaderWrite, .shaderRead]
        texDesc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: texDesc) else {
            throw GpuComputeEngineError.resourceAllocationFailed("pattern texture")
        }
        tex.label = "gpu-compute.pattern"
        self.texture = tex

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        guard let samp = device.makeSamplerState(descriptor: sampDesc) else {
            throw GpuComputeEngineError.resourceAllocationFailed("sampler")
        }
        self.sampler = samp

        let paintLibrary = try device.makeLibrary(source: GpuComputeShaders.paintMSL, options: nil)
        guard let vs = paintLibrary.makeFunction(name: "paint_vs") else {
            throw GpuComputeEngineError.missingShaderFunction("paint_vs")
        }
        guard let fs = paintLibrary.makeFunction(name: "paint_fs") else {
            throw GpuComputeEngineError.missingShaderFunction("paint_fs")
        }
        self.paintVertex = vs
        self.paintFragment = fs

        // Pre-build the window's formats ahead of the first frame; layer formats build on demand.
        var initialPipelines: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for format: MTLPixelFormat in [.bgra8Unorm, .bgra8Unorm_srgb, .rgba8Unorm_srgb] {
            initialPipelines[format] = try Self.makePaintPipeline(
                vertex: vs,
                fragment: fs,
                format: format,
                device: device,
                archive: archive
            )
        }
        self.paintPipelines = initialPipelines

        if let archive, let cacheFile {
            self.binaryArchiveSaved = Self.saveBinaryArchive(archive, to: cacheFile)
        } else {
            self.binaryArchiveSaved = false
        }
    }

    /// Returns (and caches) the paint render pipeline matching the active pass's pixel format.
    public func paintPipeline(
        for format: MTLPixelFormat,
        device: MTLDevice
    ) throws -> MTLRenderPipelineState {
        paintLock.lock()
        if let existing = paintPipelines[format] {
            paintLock.unlock()
            return existing
        }
        paintLock.unlock()
        let pipeline = try Self.makePaintPipeline(
            vertex: paintVertex,
            fragment: paintFragment,
            format: format,
            device: device,
            archive: nil
        )
        paintLock.lock()
        paintPipelines[format] = pipeline
        paintLock.unlock()
        return pipeline
    }

    private static func makePaintPipeline(
        vertex: MTLFunction,
        fragment: MTLFunction,
        format: MTLPixelFormat,
        device: MTLDevice,
        archive: MTLBinaryArchive?
    ) throws -> MTLRenderPipelineState {
        let desc = MTLRenderPipelineDescriptor()
        desc.label = "gpu-compute.paint.\(format.rawValue)"
        desc.vertexFunction = vertex
        desc.fragmentFunction = fragment
        desc.colorAttachments[0].pixelFormat = format
        if let archive {
            desc.binaryArchives = [archive]
            try? archive.addRenderPipelineFunctions(descriptor: desc)
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    private static func openBinaryArchive(
        device: MTLDevice,
        cacheFile: URL?
    ) -> MTLBinaryArchive? {
        guard let cacheFile else { return nil }
        if FileManager.default.fileExists(atPath: cacheFile.path) {
            let loadDesc = MTLBinaryArchiveDescriptor()
            loadDesc.url = cacheFile
            if let existing = try? device.makeBinaryArchive(descriptor: loadDesc) {
                return existing
            }
        }
        let freshDesc = MTLBinaryArchiveDescriptor()
        freshDesc.url = nil
        return try? device.makeBinaryArchive(descriptor: freshDesc)
    }

    private static func saveBinaryArchive(_ archive: MTLBinaryArchive, to file: URL) -> Bool {
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try archive.serialize(to: file)
            return FileManager.default.fileExists(atPath: file.path)
        } catch {
            return false
        }
    }

    /// Builds an engine on `gpu`'s device from a worker thread; returns `nil` once the device is lost.
    public static func buildOn(_ gpu: GpuHandle, cacheFile: URL?) -> GpuComputeEngine? {
        gpu.with { device, _ in
            try? GpuComputeEngine(device: device, key: gpu.key, cacheFile: cacheFile)
        } ?? nil
    }
}

private final class LockedEngineSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: GpuComputeEngine?

    func store(_ value: GpuComputeEngine) {
        lock.lock()
        engine = value
        lock.unlock()
    }

    func take() -> GpuComputeEngine? {
        lock.lock()
        defer { lock.unlock() }
        let out = engine
        engine = nil
        return out
    }

    func takeIfMatching(_ key: DeviceKey) -> GpuComputeEngine? {
        lock.lock()
        defer { lock.unlock() }
        guard let current = engine, current.key == key else { return nil }
        engine = nil
        return current
    }

    var isPopulated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return engine != nil
    }
}

#endif

/// Paints the compute shader's texture at `GpuComputeGfx.slot`; Rune draws everything else
/// (`examples/gpu-compute/src/gfx.rs::Pattern`).
public final class PatternCompositor: Compositor, @unchecked Sendable {
    public typealias State = GpuComputeState

    public let cacheFile: URL?
    public let preferAsyncBuild: Bool

    public private(set) var key: DeviceKey?
    public private(set) var time: Float = 0
    public private(set) var dispatchCount: Int = 0
    public private(set) var paintCount: Int = 0
    public private(set) var lastObservedCounts: GpuComputeDispatchCounts?

    #if canImport(Metal)
    private var prewarmed = LockedEngineSlot()
    private var built = LockedEngineSlot()
    private var engine: GpuComputeEngine?

    public var hasEngine: Bool { engine != nil }
    public var hasPendingWorkerEngine: Bool { built.isPopulated }
    public var hasPrewarmedEngine: Bool { prewarmed.isPopulated }
    public var savedBinaryArchive: Bool { engine?.binaryArchiveSaved ?? false }
    #else
    #if canImport(CRuneGL)
    private var gl: PatternGL?
    public var hasEngine: Bool { gl != nil }
    #else
    public var hasEngine: Bool { false }
    #endif
    public var hasPendingWorkerEngine: Bool { false }
    public var hasPrewarmedEngine: Bool { false }
    public var savedBinaryArchive: Bool { false }
    #endif

    public init(
        cacheFile: URL? = nil,
        preferAsyncBuild: Bool = !ToolingProcessArgs.isHeadless()
    ) {
        self.cacheFile = cacheFile
        self.preferAsyncBuild = preferAsyncBuild
    }

    public var features: CompositorFeatures {
        #if canImport(Metal)
        return .requiresMetal
        #else
        return []
        #endif
    }

    public var isAnimating: Bool {
        // The pattern moves; until the engine lands, frames pick it up as soon as it does.
        true
    }

    /// Starts prewarming the compute & paint pipelines on macOS before the first window opens
    /// using `prewarmGpuWith(_:)` (`#2991`).
    public func startPrewarm() {
        #if canImport(Metal)
        let target = prewarmed
        let cache = cacheFile
        prewarmGpuWith { gpu in
            if let engine = GpuComputeEngine.buildOn(gpu, cacheFile: cache), !gpu.isLost {
                target.store(engine)
            }
        }
        #endif
    }

    public func render(frame: CompositorFrame<GpuComputeState>) {
        #if canImport(Metal)
        guard let device = frame.device,
              let commandBuffer = frame.commandBuffer else {
            frame.drawUI()
            return
        }

        if key != frame.deviceKey {
            key = frame.deviceKey
            engine = nil
            // A slot of this device's own: a worker still building on an earlier device leaves its
            // engine where nobody looks and cannot replace this device's.
            built = LockedEngineSlot()
            if let warm = prewarmed.takeIfMatching(frame.deviceKey) {
                engine = warm
            } else if preferAsyncBuild, let gpu = frame.gpuHandle() {
                let slot = built
                let cache = cacheFile
                DispatchQueue.global(qos: .userInitiated).async {
                    if let constructed = GpuComputeEngine.buildOn(gpu, cacheFile: cache), !gpu.isLost {
                        slot.store(constructed)
                    }
                }
            } else {
                engine = try? GpuComputeEngine(
                    device: device,
                    key: frame.deviceKey,
                    cacheFile: cacheFile
                )
            }
        }

        if engine == nil, let warm = prewarmed.takeIfMatching(frame.deviceKey) {
            engine = warm
        }
        if let constructed = built.take(), constructed.key == key {
            engine = constructed
        }

        guard let activeEngine = engine else {
            frame.drawUI()
            return
        }

        time += frame.dt
        var params = GpuComputeParams(
            size: GpuComputeGfx.textureSize,
            time: time,
            pad: 0
        )
        withUnsafeBytes(of: &params) { raw in
            guard let base = raw.baseAddress else { return }
            frame.writeBuffer(activeEngine.paramsBuffer, offset: 0, bytes: base, length: raw.count)
        }

        // Pass 1: GPU computes the indirect workgroup counts (`@compute @workgroup_size(1)`).
        if let sizeEncoder = commandBuffer.makeComputeCommandEncoder() {
            sizeEncoder.label = "gpu-compute.size"
            sizeEncoder.setComputePipelineState(activeEngine.sizePipeline)
            sizeEncoder.setBuffer(activeEngine.paramsBuffer, offset: 0, index: 0)
            sizeEncoder.setBuffer(activeEngine.countsBuffer, offset: 0, index: 1)
            sizeEncoder.dispatchThreadgroups(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
            )
            sizeEncoder.endEncoding()
        }

        // Pass 2: Indirect compute dispatch (`@compute @workgroup_size(8, 8)`) renders the pattern.
        if let drawEncoder = commandBuffer.makeComputeCommandEncoder() {
            drawEncoder.label = "gpu-compute.draw"
            drawEncoder.setComputePipelineState(activeEngine.drawPipeline)
            drawEncoder.setBuffer(activeEngine.paramsBuffer, offset: 0, index: 0)
            drawEncoder.setTexture(activeEngine.texture, index: 0)
            drawEncoder.dispatchThreadgroups(
                indirectBuffer: activeEngine.countsBuffer,
                indirectBufferOffset: 0,
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
            )
            drawEncoder.endEncoding()
            dispatchCount += 1
        }

        // Record latest GPU-written indirect counts once completed (or inspectable after wait).
        let countsBuf = activeEngine.countsBuffer
        commandBuffer.addCompletedHandler { [weak self] _ in
            let ptr = countsBuf.contents().bindMemory(to: UInt32.self, capacity: 3)
            self?.lastObservedCounts = GpuComputeDispatchCounts(x: ptr[0], y: ptr[1], z: ptr[2])
        }

        // Paint UI and blit the computed texture inside Rune's pass at `GpuComputeGfx.slot`.
        do {
            try frame.drawUI { [weak self] pass in
                guard pass.site.mark == GpuComputeGfx.slot,
                      let encoder = pass.metalEncoder else {
                    return
                }
                let r = pass.site.instance.rect
                var place = GpuComputePlace(
                    rect: SIMD4<Float>(
                        r.x - pass.site.origin.x,
                        r.y - pass.site.origin.y,
                        r.z,
                        r.w
                    ),
                    viewport: SIMD2<Float>(
                        Float(pass.site.pixelSize.width),
                        Float(pass.site.pixelSize.height)
                    ),
                    encoded: pass.site.srgbBlend ? 1.0 : 0.0,
                    pad: 0.0
                )
                let pipeline = try activeEngine.paintPipeline(
                    for: pass.site.pixelFormat,
                    device: device
                )
                encoder.setRenderPipelineState(pipeline)
                encoder.setVertexBytes(
                    &place,
                    length: MemoryLayout<GpuComputePlace>.stride,
                    index: 0
                )
                encoder.setFragmentBytes(
                    &place,
                    length: MemoryLayout<GpuComputePlace>.stride,
                    index: 0
                )
                encoder.setFragmentTexture(activeEngine.texture, index: 0)
                encoder.setFragmentSamplerState(activeEngine.sampler, index: 0)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                self?.paintCount += 1
            }
        } catch {
            frame.drawUI()
        }
        #else
        time += frame.dt
        #if canImport(CRuneGL)
        guard let target = frame.openGL else { frame.drawUI(); return }
        do {
            if key != frame.deviceKey {
                gl?.abandon()
                gl = nil
                key = frame.deviceKey
            }
            let engine = try gl ?? PatternGL(target)
            gl = engine
            try engine.encode(time)
            if engine.usesCompute { dispatchCount += 1 }
            lastObservedCounts = engine.indirectCounts
            try frame.drawUI { [weak self] pass in
                guard pass.site.mark == GpuComputeGfx.slot else { return }
                try engine.paint(pass)
                self?.paintCount += 1
            }
        } catch {
            frame.drawUI()
        }
        #else
        frame.drawUI()
        #endif
        #endif
    }

    public func releaseGpu() {
        #if canImport(Metal)
        engine = nil
        built = LockedEngineSlot()
        prewarmed = LockedEngineSlot()
        #elseif canImport(CRuneGL)
        gl = nil
        lastObservedCounts = nil
        #endif
        key = nil
    }
}
