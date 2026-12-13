import Foundation
import Rune
#if canImport(Metal)
import Metal
#endif

public enum LightRendererError: Error, Sendable {
    case metalUnavailable
    case shaderCompileFailed(String)
}

#if canImport(Metal)
/// The GI pass's intermediate buffers, for inspection and visualisation. All are `.rgba16Float`.
public struct LightInspect: @unchecked Sendable {
    public let field: MTLTexture
    public let emission: MTLTexture
    public let occluders: MTLTexture
    public let merged: [MTLTexture]
    public let own: [MTLTexture]
    public let fluence: MTLTexture
    public let giSize: (UInt32, UInt32)
    public let texel: Float
    public let fieldSize: (UInt32, UInt32)
}

public typealias Inspect = LightInspect

public final class LightRenderer: @unchecked Sendable {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public private(set) var width: UInt32
    public private(set) var height: UInt32
    public private(set) var fieldSize: (UInt32, UInt32)
    public private(set) var giSize: (UInt32, UInt32)
    public let outputFormat: MTLPixelFormat
    public private(set) var outputResolve: OutputResolve = .sdrOpaque
    public var effectiveOutputResolve: OutputResolve {
        outputResolve.effective(for: LightOutputFormat(outputFormat))
    }

    public func setOutputResolve(_ value: OutputResolve) {
        outputResolve = value.sanitized()
    }

    /// When enabled, also traces each GI cascade's own interval without merging for `inspect().own`.
    public var inspectCascades: Bool = false
    /// Compute passes recorded by the last `render` call.
    public private(set) var computePasses: UInt32 = 0

    public internal(set) var gbufPipeline: MTLRenderPipelineState
    public internal(set) var fieldPipeline: MTLComputePipelineState
    public internal(set) var shadowPipeline: MTLComputePipelineState
    public internal(set) var giScenePipeline: MTLComputePipelineState
    public internal(set) var giCascadePipeline: MTLComputePipelineState
    public internal(set) var giFluencePipeline: MTLComputePipelineState
    public internal(set) var compositePipeline: MTLRenderPipelineState
    public let linearSampler: MTLSamplerState
    private var streamedField: MTLComputePipelineState?
    private var resolvingComposite: MTLRenderPipelineState?
    public private(set) var lastRenderError: Error?

    public enum LightShaderPass: String, Sendable, Equatable, CaseIterable {
        case gbuffer
        case field
        case shadow
        case giScene = "gi_scene"
        case giCascade = "gi_cascade"
        case giFluence = "gi_fluence"
        case composite
    }

    /// Compile-before-swap hot reload for a `RuneLight` shader pass. Leaves active pipelines untouched on compile error.
    public func reload(pass: LightShaderPass, source: String) throws {
        let key = "light_\(pass.rawValue)"
        ShaderSourceRegistry.shared.setOverride(named: key, source: source)
        ShaderLibraryCache.invalidate(device: device, named: key)
        let lib = try device.makeLibrary(source: source, options: nil)
        switch pass {
        case .gbuffer:
            guard let vs = lib.makeFunction(name: "gbuffer_vertex"),
                  let fs = lib.makeFunction(name: "gbuffer_fragment") else {
                throw LightRendererError.shaderCompileFailed("Missing gbuffer entry points")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = .rgba16Float
            desc.colorAttachments[1].pixelFormat = .r32Uint
            self.gbufPipeline = try device.makeRenderPipelineState(descriptor: desc)
        case .field:
            guard let fn = lib.makeFunction(name: "field_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing field_kernel")
            }
            self.fieldPipeline = try device.makeComputePipelineState(function: fn)
            streamedField = fieldPipeline
        case .shadow:
            guard let fn = lib.makeFunction(name: "shadow_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing shadow_kernel")
            }
            self.shadowPipeline = try device.makeComputePipelineState(function: fn)
        case .giScene:
            guard let fn = lib.makeFunction(name: "gi_scene_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing gi_scene_kernel")
            }
            self.giScenePipeline = try device.makeComputePipelineState(function: fn)
        case .giCascade:
            guard let fn = lib.makeFunction(name: "gi_cascade_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing gi_cascade_kernel")
            }
            self.giCascadePipeline = try device.makeComputePipelineState(function: fn)
        case .giFluence:
            guard let fn = lib.makeFunction(name: "gi_fluence_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing gi_fluence_kernel")
            }
            self.giFluencePipeline = try device.makeComputePipelineState(function: fn)
        case .composite:
            guard let vs = lib.makeFunction(name: "composite_vertex"),
                  let fs = lib.makeFunction(name: "composite_fragment") else {
                throw LightRendererError.shaderCompileFailed("Missing composite entry points")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            desc.colorAttachments[0].pixelFormat = outputFormat
            self.compositePipeline = try device.makeRenderPipelineState(descriptor: desc)
            resolvingComposite = compositePipeline
        }
    }

    private let frameBuffer: MTLBuffer
    private var primBuffer: MTLBuffer
    private var primCapacity: Int
    private let lightBuffer: MTLBuffer
    private let cascadeUniformBuffers: [MTLBuffer]
    private let ownUniformBuffers: [MTLBuffer]

    private var gb0Tex: MTLTexture
    private var gb1Tex: MTLTexture
    private var fieldTex: MTLTexture
    private var visTex: MTLTexture
    private var airTex: MTLTexture

    private let blackTex: MTLTexture
    private var giEmitTex: MTLTexture?
    private var giOccTex: MTLTexture?
    private var giFluenceTex: MTLTexture?
    private var giMergedTexs: [MTLTexture] = []
    private var giOwnTexs: [MTLTexture] = []

    internal var resourceIdentities: (frame: ObjectIdentifier, light: ObjectIdentifier, prim: ObjectIdentifier, gb0: ObjectIdentifier, vis: ObjectIdentifier) {
        (
            ObjectIdentifier(frameBuffer),
            ObjectIdentifier(lightBuffer),
            ObjectIdentifier(primBuffer),
            ObjectIdentifier(gb0Tex),
            ObjectIdentifier(visTex)
        )
    }

    /// Whether the Metal device supports stage-boundary timestamp counter sampling.
    public let supportsTimestamps: Bool
    /// Made lazily on the first timed frame (`Timing.swift`).
    internal var counterSampleBuffer: MTLCounterSampleBuffer?
    internal let timingLock = NSLock()
    /// Record pass times: set by `setTiming(_:)` or the first `readTimings(commandBuffer:)`.
    internal var timingEnabled: Bool = false
    /// Whether the last recorded frame wrote timestamps.
    internal var lastFrameTimed: Bool = false
    /// Whether the last timed frame ran GI; without it the GI counter samples aren't written.
    internal var timedGI: Bool = false
    internal weak var lastCommandBuffer: MTLCommandBuffer?

    internal var hasCounterSampleBuffer: Bool {
        counterSampleBuffer != nil
    }

    /// `width`×`height` device px output in `outputFormat`. Float targets (`.rgba16Float`, `.rgba32Float`)
    /// use the requested resolve mode. Normalized targets use the SDR shoulder,
    /// with manual sRGB encoding and ±1 LSB dither for ordinary UNORM attachments.
    /// Pass times are recorded only once timing is on (`setTiming(_:)`) and the device supports timestamps.
    public init(
        device: MTLDevice? = MTLCreateSystemDefaultDevice(),
        width: UInt32,
        height: UInt32,
        outputFormat: MTLPixelFormat = .bgra8Unorm
    ) throws {
        guard let device, let queue = device.makeCommandQueue() else {
            throw LightRendererError.metalUnavailable
        }
        self.device = device
        self.commandQueue = queue
        self.width = max(width, 1)
        self.height = max(height, 1)
        self.outputFormat = outputFormat
        let sizes = LightFrameUniforms.sizes(self.width, self.height)
        self.fieldSize = sizes.field
        self.giSize = sizes.gi

        func makeLib(_ source: String, _ name: String, requiredFunction: String) throws -> MTLLibrary {
            do {
                return try ShaderLibraryCache.load(
                    named: "light_\(name)",
                    source: source,
                    requiredFunction: requiredFunction,
                    bundle: RuneLightShaders.resourceBundle,
                    on: device
                )
            } catch {
                throw LightRendererError.shaderCompileFailed("\(name): \(error)")
            }
        }

        let gbufLib = try makeLib(RuneLightShaders.gbufferShader, "gbuffer", requiredFunction: "gbuffer_vertex")
        guard let gbufVs = gbufLib.makeFunction(name: "gbuffer_vertex"),
              let gbufFs = gbufLib.makeFunction(name: "gbuffer_fragment") else {
            throw LightRendererError.shaderCompileFailed("Missing gbuffer entry points")
        }
        let gbufDesc = MTLRenderPipelineDescriptor()
        gbufDesc.vertexFunction = gbufVs
        gbufDesc.fragmentFunction = gbufFs
        gbufDesc.colorAttachments[0].pixelFormat = .rgba16Float
        gbufDesc.colorAttachments[1].pixelFormat = .r32Uint
        self.gbufPipeline = try device.makeRenderPipelineState(descriptor: gbufDesc)

        func makeCompute(_ source: String, _ fn: String, _ name: String) throws -> MTLComputePipelineState {
            let lib = try makeLib(source, name, requiredFunction: fn)
            guard let kernel = lib.makeFunction(name: fn) else {
                throw LightRendererError.shaderCompileFailed("Missing \(fn) kernel")
            }
            return try device.makeComputePipelineState(function: kernel)
        }

        self.fieldPipeline = try makeCompute(RuneLightShaders.fieldShader, "field_kernel", "field")
        self.shadowPipeline = try makeCompute(RuneLightShaders.shadowShader, "shadow_kernel", "shadow")
        self.giScenePipeline = try makeCompute(RuneLightShaders.giSceneShader, "gi_scene_kernel", "gi_scene")
        self.giCascadePipeline = try makeCompute(RuneLightShaders.giCascadeShader, "gi_cascade_kernel", "gi_cascade")
        self.giFluencePipeline = try makeCompute(RuneLightShaders.giFluenceShader, "gi_fluence_kernel", "gi_fluence")

        let compLib = try makeLib(RuneLightShaders.compositeShader, "composite", requiredFunction: "composite_vertex")
        guard let compVs = compLib.makeFunction(name: "composite_vertex"),
              let compFs = compLib.makeFunction(name: "composite_fragment") else {
            throw LightRendererError.shaderCompileFailed("Missing composite entry points")
        }
        let compDesc = MTLRenderPipelineDescriptor()
        compDesc.vertexFunction = compVs
        compDesc.fragmentFunction = compFs
        compDesc.colorAttachments[0].pixelFormat = outputFormat
        self.compositePipeline = try device.makeRenderPipelineState(descriptor: compDesc)

        let smpDesc = MTLSamplerDescriptor()
        smpDesc.minFilter = .linear
        smpDesc.magFilter = .linear
        smpDesc.sAddressMode = .clampToEdge
        smpDesc.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: smpDesc) else {
            throw LightRendererError.metalUnavailable
        }
        self.linearSampler = sampler

        let cap = 256
        guard let frameBuffer = device.makeBuffer(
                  length: MemoryLayout<LightFrameUniforms>.stride,
                  options: .storageModeShared
              ),
              let primBuffer = Self.makePrimBuffer(device: device, capacity: cap),
              let lightBuffer = device.makeBuffer(
                  length: maxLights * MemoryLayout<Light>.stride,
                  options: .storageModeShared
              ) else {
            throw LightRendererError.metalUnavailable
        }
        self.frameBuffer = frameBuffer
        self.primBuffer = primBuffer
        self.primCapacity = cap
        self.lightBuffer = lightBuffer

        func makeCascadeBuffers(merge: UInt32) throws -> [MTLBuffer] {
            var list: [MTLBuffer] = []
            list.reserveCapacity(Int(lightCascades))
            for n in 0..<lightCascades {
                var u = CascadeUniforms(level: n, count: lightCascades, merge: merge)
                guard let buf = device.makeBuffer(
                    bytes: &u,
                    length: MemoryLayout<CascadeUniforms>.stride,
                    options: .storageModeShared
                ) else {
                    throw LightRendererError.metalUnavailable
                }
                list.append(buf)
            }
            return list
        }
        self.cascadeUniformBuffers = try makeCascadeBuffers(merge: 1)
        self.ownUniformBuffers = try makeCascadeBuffers(merge: 0)

        let blackDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        blackDesc.usage = [.shaderRead]
        blackDesc.storageMode = .shared
        guard let black = device.makeTexture(descriptor: blackDesc) else {
            throw LightRendererError.metalUnavailable
        }
        var zeros = [UInt16](repeating: 0, count: 4)
        black.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zeros, bytesPerRow: 8)
        self.blackTex = black

        let targets = try Self.makeTargets(
            device: device,
            width: self.width,
            height: self.height,
            fieldSize: self.fieldSize
        )
        self.gb0Tex = targets.gb0
        self.gb1Tex = targets.gb1
        self.fieldTex = targets.field
        self.visTex = targets.vis
        self.airTex = targets.air

        self.supportsTimestamps = device.supportsCounterSampling(.atStageBoundary)
            && (device.counterSets?.contains(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue }) ?? false)
        self.counterSampleBuffer = nil
    }

    /// Only viewport-owned textures change on resize. Cached pipelines
    /// (including live replacements), uniform buffers and timing stay valid.
    package func resize(width: UInt32, height: UInt32) throws {
        let w = max(width, 1), h = max(height, 1)
        guard w != self.width || h != self.height else { return }
        let sizes = LightFrameUniforms.sizes(w, h)
        let next = try Self.makeTargets(device: device, width: w, height: h, fieldSize: sizes.field)
        self.width = w
        self.height = h
        fieldSize = sizes.field
        gb0Tex = next.gb0
        gb1Tex = next.gb1
        fieldTex = next.field
        visTex = next.vis
        airTex = next.air
        if giSize != sizes.gi {
            giSize = sizes.gi
            giEmitTex = nil
            giOccTex = nil
            giFluenceTex = nil
            giMergedTexs.removeAll()
            giOwnTexs.removeAll()
        }
    }

    private static func makePrimBuffer(device: MTLDevice, capacity: Int) -> MTLBuffer? {
        device.makeBuffer(
            length: max(capacity, 1) * MemoryLayout<Prim>.stride,
            options: .storageModeShared
        )
    }

    private static func makeTexture(
        device: MTLDevice,
        format: MTLPixelFormat,
        width: UInt32,
        height: UInt32,
        arrayLength: Int = 1,
        usage: MTLTextureUsage
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: Int(max(width, 1)),
            height: Int(max(height, 1)),
            mipmapped: false
        )
        if arrayLength > 1 {
            desc.textureType = .type2DArray
            desc.arrayLength = arrayLength
        }
        desc.usage = usage
        desc.storageMode = .private
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw LightRendererError.metalUnavailable
        }
        return tex
    }

    private static func makeTargets(
        device: MTLDevice,
        width: UInt32,
        height: UInt32,
        fieldSize: (UInt32, UInt32)
    ) throws -> (gb0: MTLTexture, gb1: MTLTexture, field: MTLTexture, vis: MTLTexture, air: MTLTexture) {
        let rt: MTLTextureUsage = [.renderTarget, .shaderRead]
        let st: MTLTextureUsage = [.shaderWrite, .shaderRead]
        let gb0 = try makeTexture(device: device, format: .rgba16Float, width: width, height: height, usage: rt)
        let gb1 = try makeTexture(device: device, format: .r32Uint, width: width, height: height, usage: rt)
        let field = try makeTexture(device: device, format: .rgba16Float, width: fieldSize.0, height: fieldSize.1, usage: st)
        let vis = try makeTexture(device: device, format: .rgba16Float, width: fieldSize.0, height: fieldSize.1, arrayLength: 2, usage: st)
        let air = try makeTexture(device: device, format: .rgba16Float, width: fieldSize.0, height: fieldSize.1, arrayLength: 2, usage: st)
        return (gb0, gb1, field, vis, air)
    }

    private func ensureGITargets() throws {
        if giFluenceTex != nil { return }
        let st: MTLTextureUsage = [.shaderWrite, .shaderRead]
        giEmitTex = try Self.makeTexture(device: device, format: .rgba16Float, width: giSize.0, height: giSize.1, usage: st)
        giOccTex = try Self.makeTexture(device: device, format: .rgba16Float, width: giSize.0, height: giSize.1, usage: st)
        giFluenceTex = try Self.makeTexture(device: device, format: .rgba16Float, width: giSize.0, height: giSize.1, usage: st)
        giMergedTexs = try (0..<Int(lightCascades)).map { _ in
            try Self.makeTexture(device: device, format: .rgba16Float, width: giSize.0 * 2, height: giSize.1 * 2, usage: st)
        }
    }

    private func ensureOwnTargets() throws {
        if !giOwnTexs.isEmpty { return }
        let st: MTLTextureUsage = [.shaderWrite, .shaderRead]
        giOwnTexs = try (0..<Int(lightCascades)).map { _ in
            try Self.makeTexture(device: device, format: .rgba16Float, width: giSize.0 * 2, height: giSize.1 * 2, usage: st)
        }
    }

    public func buildFrameUniforms(scene: LightScene) -> LightFrameUniforms {
        let packed = packFrameResolve(format: LightOutputFormat(outputFormat), resolve: outputResolve)
        return LightFrameUniforms.make(scene: scene, width: width, height: height,
                                       fieldSize: fieldSize, giSize: giSize,
                                       resolve: packed, extraEmission: scene.emission != nil)
    }

    public func hasActiveLighting(_ scene: LightScene) -> Bool {
        let anyEmit = scene.prims.contains { ($0.flags & flagEmissive) != 0 } || scene.emission != nil
        return !(scene.lights.isEmpty && !(anyEmit && scene.settings.gi != nil))
    }

    // Keep the shipped libraries hot for ordinary SDR and one-tile batches.
    // Compile the extra kernels on their first use, before recording any passes.
    private func preparePipelines(streamed: Bool, resolve: Bool) throws {
        if streamed && streamedField == nil {
            let lib = try ShaderLibraryCache.load(named: "light_field_streamed",
                source: RuneLightShaders.streamedFieldShader, requiredFunction: "field_kernel",
                bundle: RuneLightShaders.resourceBundle, on: device)
            guard let kernel = lib.makeFunction(name: "field_kernel") else {
                throw LightRendererError.shaderCompileFailed("Missing streamed field kernel")
            }
            streamedField = try device.makeComputePipelineState(function: kernel)
        }
        if resolve && resolvingComposite == nil {
            let lib = try ShaderLibraryCache.load(named: "light_composite_resolve",
                source: RuneLightShaders.resolvingCompositeShader, requiredFunction: "composite_fragment",
                bundle: RuneLightShaders.resourceBundle, on: device)
            guard let vertex = lib.makeFunction(name: "composite_vertex"),
                  let fragment = lib.makeFunction(name: "composite_fragment") else {
                throw LightRendererError.shaderCompileFailed("Missing output resolve shader")
            }
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vertex
            desc.fragmentFunction = fragment
            desc.colorAttachments[0].pixelFormat = outputFormat
            resolvingComposite = try device.makeRenderPipelineState(descriptor: desc)
        }
    }

    /// Records the lighting passes into `commandBuffer`. Returns `false` if there are no lights and no GI emitters.
    @discardableResult
    public func render(
        scene: LightScene,
        commandBuffer: MTLCommandBuffer,
        baseTexture: MTLTexture,
        textTexture: MTLTexture,
        targetTexture: MTLTexture
    ) -> Bool {
        lastRenderError = nil
        guard hasActiveLighting(scene) else {
            computePasses = 0
            lastFrameTimed = false
            return false
        }

        let streamed = scene.prims.count > lightFieldTile * lightFieldTile
        let resolve = effectiveOutputResolve != .sdrOpaque
        do {
            if scene.prims.count > primCapacity {
                let limit = min(device.maxBufferLength / MemoryLayout<Prim>.stride, Int(UInt32.max))
                guard let nextCap = nextStorageCapacity(current: primCapacity, needed: scene.prims.count,
                                                        maxCapacity: limit),
                      let resized = Self.makePrimBuffer(device: device, capacity: nextCap) else {
                    throw LightRendererError.metalUnavailable
                }
                primBuffer = resized
                primCapacity = nextCap
            }
            try preparePipelines(streamed: streamed, resolve: resolve)
        } catch {
            lastRenderError = error
            computePasses = 0
            lastFrameTimed = false
            return false
        }

        if !scene.prims.isEmpty {
            _ = scene.prims.withUnsafeBytes { raw in
                memcpy(primBuffer.contents(), raw.baseAddress!, raw.count)
            }
        }
        let nl = min(scene.lights.count, maxLights)
        if nl > 0 {
            _ = scene.lights.prefix(nl).withUnsafeBytes { raw in
                memcpy(lightBuffer.contents(), raw.baseAddress!, raw.count)
            }
        }

        var frameU = buildFrameUniforms(scene: scene)
        let giEnabled = (frameU.counts.w & 1) != 0
        if giEnabled {
            do {
                try ensureGITargets()
                if inspectCascades {
                    try ensureOwnTargets()
                }
            } catch {
                lastRenderError = error
                computePasses = 0
                lastFrameTimed = false
                return false
            }
        }
        memcpy(frameBuffer.contents(), &frameU, MemoryLayout<LightFrameUniforms>.stride)

        let frameTimed = timing() && supportsTimestamps
        if frameTimed && counterSampleBuffer == nil {
            counterSampleBuffer = Self.makeCounterSampleBuffer(device: device)
        }
        let activeSampleBuffer: MTLCounterSampleBuffer? = frameTimed ? counterSampleBuffer : nil
        lastFrameTimed = activeSampleBuffer != nil
        timedGI = false

        var passes: UInt32 = 0

        func attachComputeTimestamps(_ desc: MTLComputePassDescriptor, start: Int, end: Int) {
            guard let activeSampleBuffer else { return }
            desc.sampleBufferAttachments[0]?.sampleBuffer = activeSampleBuffer
            desc.sampleBufferAttachments[0]?.startOfEncoderSampleIndex = start
            desc.sampleBufferAttachments[0]?.endOfEncoderSampleIndex = end
        }
        func attachRenderTimestamps(_ desc: MTLRenderPassDescriptor, start: Int, end: Int) {
            guard let activeSampleBuffer else { return }
            desc.sampleBufferAttachments[0]?.sampleBuffer = activeSampleBuffer
            desc.sampleBufferAttachments[0]?.startOfVertexSampleIndex = start
            desc.sampleBufferAttachments[0]?.endOfFragmentSampleIndex = end
        }

        // 1. Surface GBuffer pass
        let gPassDesc = MTLRenderPassDescriptor()
        gPassDesc.colorAttachments[0].texture = gb0Tex
        gPassDesc.colorAttachments[0].loadAction = .clear
        gPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 1e4, green: 0, blue: 0, alpha: 0)
        gPassDesc.colorAttachments[0].storeAction = .store
        gPassDesc.colorAttachments[1].texture = gb1Tex
        gPassDesc.colorAttachments[1].loadAction = .clear
        gPassDesc.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        gPassDesc.colorAttachments[1].storeAction = .store
        attachRenderTimestamps(gPassDesc, start: 0, end: 1)
        if let gEnc = commandBuffer.makeRenderCommandEncoder(descriptor: gPassDesc) {
            gEnc.label = "light surface"
            if !scene.prims.isEmpty {
                gEnc.setRenderPipelineState(gbufPipeline)
                gEnc.setVertexBuffer(frameBuffer, offset: 0, index: 0)
                gEnc.setVertexBuffer(primBuffer, offset: 0, index: 1)
                gEnc.setFragmentBuffer(frameBuffer, offset: 0, index: 0)
                gEnc.setFragmentBuffer(primBuffer, offset: 0, index: 1)
                gEnc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: scene.prims.count)
            }
            gEnc.endEncoding()
        }

        // 2 & 3. Distance field (16x16 workgroup tile culling) + soft shadows (8x8)
        let fPassDesc = MTLComputePassDescriptor()
        attachComputeTimestamps(fPassDesc, start: 2, end: 3)
        if let fEnc = commandBuffer.makeComputeCommandEncoder(descriptor: fPassDesc) {
            fEnc.label = "light field"
            fEnc.setComputePipelineState(streamed ? (streamedField ?? fieldPipeline) : fieldPipeline)
            fEnc.setBuffer(frameBuffer, offset: 0, index: 0)
            fEnc.setBuffer(primBuffer, offset: 0, index: 1)
            fEnc.setTexture(fieldTex, index: 0)
            let tg = MTLSize(width: lightFieldTile, height: lightFieldTile, depth: 1)
            let ng = MTLSize(
                width: max((Int(fieldSize.0) + lightFieldTile - 1) / lightFieldTile, 1),
                height: max((Int(fieldSize.1) + lightFieldTile - 1) / lightFieldTile, 1),
                depth: 1
            )
            fEnc.dispatchThreadgroups(ng, threadsPerThreadgroup: tg)
            fEnc.endEncoding()
            passes += 1
        }
        let sPassDesc = MTLComputePassDescriptor()
        attachComputeTimestamps(sPassDesc, start: 4, end: 5)
        if let sEnc = commandBuffer.makeComputeCommandEncoder(descriptor: sPassDesc) {
            sEnc.label = "light shadows"
            sEnc.setComputePipelineState(shadowPipeline)
            sEnc.setBuffer(frameBuffer, offset: 0, index: 0)
            sEnc.setBuffer(lightBuffer, offset: 0, index: 1)
            sEnc.setTexture(fieldTex, index: 0)
            sEnc.setTexture(gb0Tex, index: 1)
            sEnc.setTexture(visTex, index: 2)
            sEnc.setTexture(airTex, index: 3)
            sEnc.setSamplerState(linearSampler, index: 0)
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let ng = MTLSize(
                width: max((Int(fieldSize.0) + 7) / 8, 1),
                height: max((Int(fieldSize.1) + 7) / 8, 1),
                depth: 1
            )
            sEnc.dispatchThreadgroups(ng, threadsPerThreadgroup: tg)
            sEnc.endEncoding()
            passes += 1
        }

        // 4. Radiance cascades GI (scene media -> cascades top down -> fluence)
        if giEnabled,
           let emitTex = giEmitTex,
           let occTex = giOccTex,
           let fluTex = giFluenceTex,
           giMergedTexs.count == Int(lightCascades) {
            timedGI = (activeSampleBuffer != nil)
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let giGroups = MTLSize(
                width: max((Int(giSize.0) + 7) / 8, 1),
                height: max((Int(giSize.1) + 7) / 8, 1),
                depth: 1
            )
            let casGroups = MTLSize(
                width: max((Int(giSize.0) * 2 + 7) / 8, 1),
                height: max((Int(giSize.1) * 2 + 7) / 8, 1),
                depth: 1
            )

            let scPassDesc = MTLComputePassDescriptor()
            attachComputeTimestamps(scPassDesc, start: 6, end: 7)
            if let scEnc = commandBuffer.makeComputeCommandEncoder(descriptor: scPassDesc) {
                scEnc.label = "gi scene"
                scEnc.setComputePipelineState(giScenePipeline)
                scEnc.setBuffer(frameBuffer, offset: 0, index: 0)
                scEnc.setBuffer(primBuffer, offset: 0, index: 1)
                scEnc.setBuffer(lightBuffer, offset: 0, index: 2)
                scEnc.setTexture(visTex, index: 0)
                scEnc.setTexture(scene.emission ?? blackTex, index: 1)
                scEnc.setTexture(emitTex, index: 2)
                scEnc.setTexture(occTex, index: 3)
                scEnc.setSamplerState(linearSampler, index: 0)
                scEnc.dispatchThreadgroups(giGroups, threadsPerThreadgroup: tg)
                scEnc.endEncoding()
                passes += 1
            }

            for k in 0..<Int(lightCascades) {
                let n = Int(lightCascades) - 1 - k
                let upperTex = (n + 1 < Int(lightCascades)) ? giMergedTexs[n + 1] : blackTex
                let cCasPassDesc = MTLComputePassDescriptor()
                attachComputeTimestamps(cCasPassDesc, start: 8 + 2 * n, end: 9 + 2 * n)
                if let cEnc = commandBuffer.makeComputeCommandEncoder(descriptor: cCasPassDesc) {
                    cEnc.label = "gi cascade \(n)"
                    cEnc.setComputePipelineState(giCascadePipeline)
                    cEnc.setBuffer(frameBuffer, offset: 0, index: 0)
                    cEnc.setBuffer(cascadeUniformBuffers[n], offset: 0, index: 1)
                    cEnc.setTexture(emitTex, index: 0)
                    cEnc.setTexture(occTex, index: 1)
                    cEnc.setTexture(fieldTex, index: 2)
                    cEnc.setTexture(upperTex, index: 3)
                    cEnc.setTexture(gb0Tex, index: 4)
                    cEnc.setTexture(giMergedTexs[n], index: 5)
                    cEnc.setSamplerState(linearSampler, index: 0)
                    cEnc.dispatchThreadgroups(casGroups, threadsPerThreadgroup: tg)
                    cEnc.endEncoding()
                    passes += 1
                }
            }

            let flPassDesc = MTLComputePassDescriptor()
            attachComputeTimestamps(flPassDesc, start: 18, end: 19)
            if let flEnc = commandBuffer.makeComputeCommandEncoder(descriptor: flPassDesc) {
                flEnc.label = "gi fluence"
                flEnc.setComputePipelineState(giFluencePipeline)
                flEnc.setBuffer(frameBuffer, offset: 0, index: 0)
                flEnc.setTexture(giMergedTexs[0], index: 0)
                flEnc.setTexture(fluTex, index: 1)
                flEnc.dispatchThreadgroups(giGroups, threadsPerThreadgroup: tg)
                flEnc.endEncoding()
                passes += 1
            }

            if inspectCascades && giOwnTexs.count == Int(lightCascades) {
                if let ownEnc = commandBuffer.makeComputeCommandEncoder() {
                    ownEnc.label = "gi inspect"
                    ownEnc.setComputePipelineState(giCascadePipeline)
                    ownEnc.setBuffer(frameBuffer, offset: 0, index: 0)
                    ownEnc.setTexture(emitTex, index: 0)
                    ownEnc.setTexture(occTex, index: 1)
                    ownEnc.setTexture(fieldTex, index: 2)
                    ownEnc.setTexture(blackTex, index: 3)
                    ownEnc.setTexture(gb0Tex, index: 4)
                    ownEnc.setSamplerState(linearSampler, index: 0)
                    for k in 0..<Int(lightCascades) {
                        let n = Int(lightCascades) - 1 - k
                        ownEnc.setBuffer(ownUniformBuffers[n], offset: 0, index: 1)
                        ownEnc.setTexture(giOwnTexs[n], index: 5)
                        ownEnc.dispatchThreadgroups(casGroups, threadsPerThreadgroup: tg)
                    }
                    ownEnc.endEncoding()
                    passes += 1
                }
            }
        }

        // 5. Full-res composite pass
        let fluenceInput = (giEnabled ? giFluenceTex : nil) ?? blackTex
        let cPassDesc = MTLRenderPassDescriptor()
        cPassDesc.colorAttachments[0].texture = targetTexture
        cPassDesc.colorAttachments[0].loadAction = .clear
        cPassDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        cPassDesc.colorAttachments[0].storeAction = .store
        attachRenderTimestamps(cPassDesc, start: 20, end: 21)
        if let cEnc = commandBuffer.makeRenderCommandEncoder(descriptor: cPassDesc) {
            cEnc.label = "light composite"
            cEnc.setRenderPipelineState(resolve ? (resolvingComposite ?? compositePipeline) : compositePipeline)
            cEnc.setFragmentBuffer(frameBuffer, offset: 0, index: 0)
            cEnc.setFragmentBuffer(primBuffer, offset: 0, index: 1)
            cEnc.setFragmentBuffer(lightBuffer, offset: 0, index: 2)
            cEnc.setFragmentTexture(baseTexture, index: 0)
            cEnc.setFragmentTexture(textTexture, index: 1)
            cEnc.setFragmentTexture(gb0Tex, index: 2)
            cEnc.setFragmentTexture(gb1Tex, index: 3)
            cEnc.setFragmentTexture(visTex, index: 4)
            cEnc.setFragmentTexture(airTex, index: 5)
            cEnc.setFragmentTexture(fluenceInput, index: 6)
            cEnc.setFragmentTexture(fieldTex, index: 7)
            cEnc.setFragmentSamplerState(linearSampler, index: 0)
            cEnc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            cEnc.endEncoding()
        }

        computePasses = passes
        lastCommandBuffer = commandBuffer
        return true
    }

    public var visibilityTexture: MTLTexture {
        visTex
    }

    public func inspect() -> LightInspect {
        let blacks = [MTLTexture](repeating: blackTex, count: Int(lightCascades))
        return LightInspect(
            field: fieldTex,
            emission: giEmitTex ?? blackTex,
            occluders: giOccTex ?? blackTex,
            merged: giMergedTexs.isEmpty ? blacks : giMergedTexs,
            own: giOwnTexs.isEmpty ? blacks : giOwnTexs,
            fluence: giFluenceTex ?? blackTex,
            giSize: giSize,
            texel: 1.0 / giScale,
            fieldSize: fieldSize
        )
    }
}
#elseif canImport(CRuneGL) && (os(Linux) || os(Windows))
public typealias LightRenderer = LightGLRenderer
#else
public final class LightRenderer: @unchecked Sendable {
    public init(width: UInt32, height: UInt32) throws {
        throw LightRendererError.metalUnavailable
    }
}
#endif
