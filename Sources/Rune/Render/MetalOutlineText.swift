#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal
import RuneStaging

/// Windfoil is installed only for a draw that requested vector or LCD glyphs.
internal final class MetalOutlineText {
    private struct PipelineKey: Hashable, Sendable {
        let format: MTLPixelFormat
        let additive: Bool
        let dualSource: Bool
        let replacing: Bool
    }

    private let device: MTLDevice
    private var fragments: [Bool: MTLFunction] = [:]
    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    private var refused: Set<PipelineKey> = []
    private var pending: [PipelineKey: OutlinePipelineBuild<Prepared>] = [:]
    private var binaryFragments: Set<Bool> = []
    /// Only a host that polls the worker on wake may opt into deferred LCD.
    var asyncSubpixel = false
    var subpixelPending: Bool { !pending.isEmpty }
    func subpixelPending(for format: MTLPixelFormat) -> Bool {
        pending[PipelineKey(format: format, additive: false, dualSource: true, replacing: false)] != nil
    }
    var installed: Bool { fragments[false] != nil }
    /// Reuse the ordinary LCD fragment's color management, fade and dual
    /// outputs. A frame cannot compact LCD until that path is also ready.
    var compactLCDFragment: MTLFunction? { fragments[true] }
    var support: OutlineSupport {
        if installed { return .drawn }
        return refused.contains(where: { !$0.dualSource && !$0.replacing }) ? .unavailable : .untried
    }
    var uberShader: String {
        if installed { return binaryFragments.contains(false) ? "windfoil (precompiled)" : "windfoil (compiled)" }
        return support == .unavailable ? "unavailable" : "classic"
    }

    private var texture: MTLTexture?
    private var dummyTexture: MTLTexture?
    private var storeID: UUID?
    private var generation: UInt64 = 0
    private var usedTexels = 0

    private struct Reader {
        weak var command: MTLCommandBuffer?

        var pending: Bool {
            guard let command else { return false }
            return command.status != .completed && command.status != .error
        }
    }

    private var readers: [Reader] = []
    private var prefixCopy: MetalOutlineAtlasFill.FillCommand?
    private(set) var uploadBytes: UInt64 = 0
    private(set) var vectorDrawBatches: UInt64 = 0
    private(set) var lcdDrawBatches: UInt64 = 0

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        usage.add(texture, to: .glyphOutlines)
        usage.add(dummyTexture, to: .glyphOutlines)
    }

    init(device: MTLDevice) { self.device = device }

    private struct Prepared: @unchecked Sendable {
        let fragment: MTLFunction
        let pipeline: MTLRenderPipelineState
        let precompiled: Bool
    }

    /// Keep every mutable dictionary on the drawing thread. Only the
    /// device and immutable functions cross the compilation boundary.
    private struct Inputs: @unchecked Sendable {
        let device: MTLDevice
        let vertex: MTLFunction
        let key: PipelineKey
        let cached: MTLFunction?
        let precompiled: Bool
        #if DEBUG
        let refuse = ShaderRefusal.windfoil
        #endif

        func compile() throws -> Prepared {
            #if DEBUG
            if refuse { _ = try device.makeLibrary(source: ShaderRefusal.invalidMSL, options: nil) }
            #endif
            func link(_ fragment: MTLFunction, fromBinary: Bool) throws -> Prepared {
                let state = try RenderFrameEngine.makePipeline(
                    device: device, vert: vertex, frag: fragment, format: key.format,
                    additive: key.additive, dualSource: key.dualSource, replacing: key.replacing)
                return Prepared(fragment: fragment, pipeline: state, precompiled: fromBinary)
            }
            if let cached, !precompiled { return try link(cached, fromBinary: false) }
            return try ShaderLibraryCache.makeState(
                named: key.dualSource ? "shader_windfoil_rgb" : "shader_windfoil",
                source: RenderShaders.windfoilMSL(dualSource: key.dualSource),
                requiredFunction: "fs_windfoil", on: device,
                variant: [AnyHashable(key), AnyHashable(ObjectIdentifier(vertex))]
            ) { library, fromBinary in
                if let cached, fromBinary { return try link(cached, fromBinary: true) }
                let values = MTLFunctionConstantValues()
                var subpixel = key.dualSource
                values.setConstantValue(&subpixel, type: .bool, index: 0)
                let fragment = try library.makeFunction(name: "fs_windfoil", constantValues: values)
                return try link(fragment, fromBinary: fromBinary)
            }
        }
    }

    private func accept(_ result: Result<Prepared, Error>, for key: PipelineKey) -> MTLRenderPipelineState? {
        switch result {
        case .success(let prepared):
            fragments[key.dualSource] = prepared.fragment
            if prepared.precompiled { binaryFragments.insert(key.dualSource) }
            else { binaryFragments.remove(key.dualSource) }
            pipelines[key] = prepared.pipeline
            return prepared.pipeline
        case .failure(let error):
            refused.insert(key)
            let mode = key.dualSource ? "subpixel blending" : "vector glyphs"
            RuneStandardIO.error("Rune Metal: \(mode) unavailable for \(key.format) (\(error)).\n")
            return nil
        }
    }

    func pipeline(vertex: MTLFunction, format: MTLPixelFormat, additive: Bool,
                  dualSource: Bool, replacing: Bool = false, wake: Waker? = nil) -> MTLRenderPipelineState? {
        let key = PipelineKey(format: format, additive: additive, dualSource: dualSource, replacing: replacing)
        if let cached = pipelines[key] { return cached }
        if refused.contains(key) { return nil }
        if let current = pending[key] {
            // A hosted draw adopts a completed compile at the frame boundary
            // in pollSubpixel. Never switch pipelines halfway through a draw.
            // A capture with no wake must instead join the outstanding build.
            guard wake == nil, let result = current.take(wait: true) else { return nil }
            pending[key] = nil
            return accept(result, for: key)
        }
        let inputs = Inputs(device: device, vertex: vertex, key: key, cached: fragments[dualSource],
                            precompiled: binaryFragments.contains(dualSource))
        if dualSource, asyncSubpixel, let wake {
            pending[key] = OutlinePipelineBuild(wake: wake) { try inputs.compile() }
            return nil
        }
        return accept(Result { try inputs.compile() }, for: key)
    }

    func pollSubpixel() -> Bool {
        guard !pending.isEmpty else { return false }
        var changed = false
        for (key, job) in pending {
            guard let result = job.take() else { continue }
            pending[key] = nil
            _ = accept(result, for: key)
            changed = true
        }
        return changed
    }

    func vertexChanged() {
        pending.removeAll()
        pipelines.removeAll(keepingCapacity: true)
        refused.removeAll(keepingCapacity: true)
    }

    /// Compiles a fresh Windfoil outline fragment function & cached PSOs before swapping them in.
    func reload(vertex: MTLFunction, dualSource: Bool, source: String) throws {
        let library = try MetalShaderVersion.makeLibrary(source: source, on: device)
        let values = MTLFunctionConstantValues()
        var subpixel = dualSource
        values.setConstantValue(&subpixel, type: .bool, index: 0)
        let fragment = try library.makeFunction(name: "fs_windfoil", constantValues: values)

        var rebuilt: [PipelineKey: MTLRenderPipelineState] = [:]
        for key in pipelines.keys where key.dualSource == dualSource {
            rebuilt[key] = try RenderFrameEngine.makePipeline(
                device: device,
                vert: vertex,
                frag: fragment,
                format: key.format,
                additive: key.additive,
                dualSource: key.dualSource,
                replacing: key.replacing
            )
        }
        pending = pending.filter { $0.key.dualSource != dualSource }
        binaryFragments.remove(dualSource)
        fragments[dualSource] = fragment
        for (k, v) in rebuilt {
            pipelines[k] = v
        }
        refused = refused.filter { $0.dualSource != dualSource }
    }

    func sync(_ atlas: RenderOutlineAtlas, readBy command: MTLCommandBuffer) throws -> MTLTexture {
        let width = Int(OutlineStore.width)
        let rows = (atlas.usedTexels + width - 1) / width
        let failure = MetalRenderer.RendererError.textureAllocationFailed(resource: "Glyph outlines", width: width, height: rows)
        guard atlas.usedTexels > 0, rows <= Int(OutlineStore.maxRows) else { throw failure }
        readers.removeAll { !$0.pending }
        let sameGeneration = texture != nil && storeID == atlas.storeID && generation == atlas.generation
            && prefixCopy?.precedes(command) != false
        let changes = !sameGeneration || usedTexels < atlas.usedTexels
        let previous = texture
        let replace = previous == nil || previous!.height < rows || (changes && !readers.isEmpty)
        let current: MTLTexture
        if replace {
            var capacity = 1
            while capacity < rows { capacity *= 2 }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Uint, width: width,
                                                                height: capacity, mipmapped: false)
            desc.usage = .shaderRead
            // Paravirtual Apple GPUs drop texels from shared sampled textures (`8da223116`).
            desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
            guard let next = device.makeTexture(descriptor: desc) else {
                throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Glyph outlines", width: width, height: capacity)
            }
            next.label = "Rune glyph outlines"
            current = next
        } else {
            current = previous!
        }
        if replace || changes {
            let stride = MemoryLayout<SIMD4<UInt32>>.stride
            if atlas.payload.sources != nil {
                var start = sameGeneration ? usedTexels : 0
                // Only the old immutable prefix is copied on the GPU. Writing the
                // non-overlapping tail first keeps sub-row appends tightly packed.
                var blit: MTLBlitCommandEncoder?
                if replace && start > 0 {
                    if let previous, readers.isEmpty, prefixCopy?.completed != false,
                       let copy = SharedTextureRows(source: previous, destination: current,
                                                    bytesPerPixel: stride, rows: (start + width - 1) / width) {
                        copy.transfer(from: previous, to: current, initialized: true)
                    } else {
                        blit = command.makeRuneBlitCommandEncoder()
                        if blit == nil { start = 0 }
                    }
                }
                guard let tail = atlas.payload.uploadData(after: start) else {
                    blit?.endEncoding()
                    throw failure
                }
                tail.values.withUnsafeBytes { bytes in
                    OutlineTexels.rectangles(start..<atlas.usedTexels) { x, y, w, h, range in
                        let source = bytes.baseAddress!.advanced(by: (range.lowerBound - tail.base) * stride)
                        current.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0,
                                        withBytes: source, bytesPerRow: w * stride)
                    }
                }
                if let blit, let previous {
                    OutlineTexels.rectangles(0..<start) { x, y, w, h, _ in
                        let origin = MTLOrigin(x: x, y: y, z: 0)
                        blit.copy(from: previous, sourceSlice: 0, sourceLevel: 0,
                                  sourceOrigin: origin, sourceSize: MTLSize(width: w, height: h, depth: 1),
                                  to: current, destinationSlice: 0, destinationLevel: 0, destinationOrigin: origin)
                    }
                    blit.endEncoding()
                    prefixCopy = MetalOutlineAtlasFill.FillCommand(command)
                } else {
                    prefixCopy = nil
                }
                uploadBytes &+= UInt64((atlas.usedTexels - start) * stride)
            } else {
                // Preserve complete padded CPU snapshots and their row-aligned API.
                let texels = atlas.texels
                guard texels.count >= rows * width else { throw failure }
                let start = replace || !sameGeneration ? 0 : usedTexels / width
                let bytesPerRow = width * stride
                texels.withUnsafeBytes { bytes in
                    current.replace(region: MTLRegionMake2D(0, start, width, rows - start), mipmapLevel: 0,
                                    withBytes: bytes.baseAddress!.advanced(by: start * bytesPerRow), bytesPerRow: bytesPerRow)
                }
                uploadBytes &+= UInt64((rows - start) * bytesPerRow)
                prefixCopy = nil
            }
            if replace {
                texture = current
                readers.removeAll(keepingCapacity: true)
            }
            storeID = atlas.storeID
            generation = atlas.generation
            usedTexels = atlas.usedTexels
        }
        if let sources = atlas.payload.sources, sources.uploaded < atlas.usedTexels {
            if prefixCopy == nil {
                atlas.acknowledgeUpload()
            } else {
                let used = atlas.usedTexels
                command.addCompletedHandler { buffer in
                    if buffer.status == .completed { sources.acceptUpload(through: used) }
                }
            }
        }
        if !readers.contains(where: { $0.command === command }) { readers.append(Reader(command: command)) }
        return current
    }

    /// Lazily provides a 1x1 zero RGBA32Uint texture for bitmap-only LCD frames without uploading a curve atlas.
    func dummyOutlineTexture() throws -> MTLTexture {
        if let existing = dummyTexture { return existing }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Uint, width: 1, height: 1, mipmapped: false)
        desc.usage = .shaderRead
        desc.storageMode = MetalSharedTexturePolicy.cpuWritableSampledStorage(on: device)
        guard let tex = device.makeTexture(descriptor: desc) else {
            throw MetalRenderer.RendererError.textureAllocationFailed(resource: "Glyph outlines stand-in", width: 1, height: 1)
        }
        tex.label = "Rune glyph outlines stand-in"
        var zero = SIMD4<UInt32>.zero
        withUnsafeBytes(of: &zero) { bytes in
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0,
                        withBytes: bytes.baseAddress!, bytesPerRow: MemoryLayout<SIMD4<UInt32>>.stride)
        }
        dummyTexture = tex
        return tex
    }

    func recordDraw(dualSource: Bool) {
        vectorDrawBatches &+= 1
        if dualSource { lcdDrawBatches &+= 1 }
    }

    func giveBack() {
        texture = nil
        dummyTexture = nil
        storeID = nil
        prefixCopy = nil
        readers.removeAll()
        usedTexels = 0
    }
}
#endif
