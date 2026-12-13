import Foundation

public struct GradePassReport: Sendable, Equatable {
    public let passesExecuted: Int
    public let bypassed: Bool
    public let intermediateFormat: GpuTextureFormat
    public let poolStats: TargetPoolStats
    public let pipelineStats: PipelineCacheStats
}

#if canImport(Metal) || canImport(CRuneGL)
#if canImport(Metal)
import Metal
#else
import CRuneGL
#endif

public enum GradeInput {
    case texture2D(view: GradeTexture, size: SIMD2<UInt32>)
    case imported(ImportedSurface)
    case external(ExternalSurface)
    case rawExternal(texture: ExternalTexture, size: SIMD2<UInt32>)

    public static func texture2D(_ view: GradeTexture) -> Self { .texture2D(view: view, size: view.size) }

    public var size: SIMD2<UInt32> {
        switch self {
        case .texture2D(_, let size), .rawExternal(_, let size): size
        case .external(let surface): [surface.dimensions.0, surface.dimensions.1]
        case .imported(let image): [image.uprightSize.0, image.uprightSize.1]
        }
    }

    #if canImport(Metal)
    fileprivate func encodeWait(on command: MTLCommandBuffer) {
        switch self {
        case .texture2D: break
        case .imported(let image): image.encodeWait(on: command)
        case .external(let surface): surface.bindingResource?.encodeWait(on: command)
        case .rawExternal(let texture, _): texture.bindingResource?.encodeWait(on: command)
        }
    }
    #endif

    fileprivate var plain: GradeTexture? {
        if case .texture2D(let view, _) = self { view } else { nil }
    }
}

public struct GradeOutput {
    public var view: GradeTexture
    public var format: GpuTextureFormat
    public var size: SIMD2<UInt32>

    public init(view: GradeTexture, format: GpuTextureFormat, size: SIMD2<UInt32>) {
        self.view = view
        self.format = format
        self.size = size
    }

    public init(_ view: GradeTexture) {
        self.init(view: view, format: view.format, size: view.size)
    }
}

internal enum GradeBinding {
    case texture(GradeTexture, GradeTexture?)
    case surface(ImportedSurface)
}

/// A reusable command encoder with bounded intermediate, pipeline and LUT
/// caches. Use from one render thread. For OpenGL the originating context
/// must remain current for all operations, including resource destruction.
public final class GradeRunner {
    private let device: GradeDevice
    private let pool: TargetPool<GradeTexture>
    private let pipelines: GradeResourceCache<PipelineKey, GradeProgram>
    private let luts: GradeResourceCache<UInt64, GradeTexture>
    public private(set) var config: GradeConfig

    private init(backend: GradeDevice, config: GradeConfig) {
        self.device = backend
        self.config = config
        pool = TargetPool(budgetBytes: config.poolBudgetBytes)
        pipelines = GradeResourceCache(limit: config.maxCachedPipelines)
        luts = GradeResourceCache(limit: config.maxCachedLUTs)
    }

    #if canImport(Metal)
    public convenience init(device: MTLDevice, queue: MTLCommandQueue? = nil, config: GradeConfig = .init()) throws {
        try self.init(backend: GradeDevice(device: device, queue: queue), config: config)
    }

    public static func forAdapter(device: MTLDevice, queue: MTLCommandQueue? = nil) throws -> GradeRunner {
        try GradeRunner(device: device, queue: queue)
    }
    #else
    public convenience init(glResolver: RuneGLResolve, config: GradeConfig = .init()) throws {
        try self.init(backend: GradeDevice(resolve: glResolver), config: config)
    }

    public static func forAdapter(glResolver: RuneGLResolve) throws -> GradeRunner {
        let backend = try GradeDevice(resolve: glResolver)
        let canRender = (try? backend.makeTexture(size: [1, 1], format: .rgba16Float)) != nil
        return GradeRunner(backend: backend, config: .forAdapter(
            canRenderRGBA16F: canRender, canSampleRGBA16F: canRender, canFilterRGBA16F: canRender))
    }
    #endif

    public var intermediateFormat: GpuTextureFormat { config.intermediateFormat }
    public var poolStats: TargetPoolStats { pool.stats }
    public var pipelineStats: PipelineCacheStats { pipelines.stats }
    public var cachedLUTCount: Int { luts.count }

    public func setPoolBudgetBytes(_ bytes: UInt64) {
        config.poolBudgetBytes = bytes
        pool.setBudgetBytes(bytes)
    }

    public func clearPool() { pool.clear() }

    public func makeTarget(width: UInt32, height: UInt32, format: GpuTextureFormat? = nil) throws -> GradeTexture {
        guard width != 0 && height != 0 else { throw GradeError.zeroDimensions }
        return try device.makeTexture(size: [width, height], format: format ?? intermediateFormat)
    }

    /// Upload a working-space image for sampling in subsequent chains.
    public func upload(_ image: RGBAImageF32, format: GpuTextureFormat? = nil) throws -> GradeTexture {
        try image.validate()
        let texture = try makeTarget(width: image.width, height: image.height, format: format)
        try device.upload(image.pixels, to: texture)
        return texture
    }

    /// Reading a completed target may synchronize with the GPU.
    public func readback(_ texture: GradeTexture) throws -> RGBAImageF32 {
        try device.readback(texture)
    }

    /// Encode and submit in queue order. For imported textures the caller
    /// owns the importer and submits its pending resources after the draw.
    @discardableResult
    public func encode(primary: GradeInput, secondary: GradeInput? = nil, chain: GradeChain,
                       output: GradeOutput) throws -> GradePassReport {
        let command = try device.makeCommand()
        #if canImport(Metal)
        primary.encodeWait(on: command)
        if chain.usesSecondary { secondary?.encodeWait(on: command) }
        #endif
        let report = try encode(command, primary: primary, secondary: secondary, chain: chain, output: output)
        device.submit(command, importer: nil)
        return report
    }

    #if canImport(Metal)
    /// Encode into an existing command buffer without committing it.
    /// Use the queue supplied to the initializer, encode producer waits
    /// before grading, and submit this buffer through your SurfaceImporter.
    @discardableResult
    public func encode(commandBuffer: MTLCommandBuffer, primary: GradeInput,
                       secondary: GradeInput? = nil, chain: GradeChain,
                       output: GradeOutput) throws -> GradePassReport {
        try encode(commandBuffer, primary: primary, secondary: secondary, chain: chain, output: output)
    }
    #endif

    /// Keep external textures, frame leases, GPU waits, and submission in
    /// one turn. A surface without a current frame returns nil.
    @discardableResult
    public func runExternalSingleTurn(importer: SurfaceImporter, primary: NativeSurface,
                                      secondary: NativeSurface? = nil, options: ExternalTextureOptions = .init(),
                                      chain: GradeChain, output: GradeOutput) throws -> GradePassReport? {
        func resolve(_ surface: NativeSurface) throws -> GradeInput? {
            do {
                return try importer.importExternal(surface, options: options).map(GradeInput.external)
            } catch {
                do {
                    return try importer.import(surface).map(GradeInput.imported)
                } catch { throw GradeError.externalTextureFailed(String(describing: error)) }
            }
        }
        guard let a = try resolve(primary) else { return nil }
        #if !canImport(Metal)
        // GL draws are immediate. Even an error in a later stage may
        // leave a successful earlier pass referencing an imported image.
        defer { importer.submit() }
        #endif
        let b = try secondary.flatMap(resolve)
        let command = try device.makeCommand()
        #if canImport(Metal)
        importer.encodeWaits(on: command)
        #endif
        let report = try encode(command, primary: a, secondary: b, chain: chain, output: output)
        #if canImport(Metal)
        device.submit(command, importer: importer)
        #endif
        return report
    }

    private func encode(_ command: GradeCommand, primary: GradeInput, secondary: GradeInput?,
                        chain: GradeChain, output: GradeOutput) throws -> GradePassReport {
        let count: Int
        do {
            defer { pool.releaseAll() }
            count = try execute(command, primary: primary, secondary: secondary, chain: chain, output: output)
        }
        return GradePassReport(passesExecuted: count, bypassed: chain.isIdentity,
                               intermediateFormat: intermediateFormat, poolStats: poolStats, pipelineStats: pipelineStats)
    }

    private func execute(_ command: GradeCommand, primary: GradeInput, secondary: GradeInput?,
                         chain: GradeChain, output: GradeOutput) throws -> Int {
        let size = output.size
        guard size.x > 0, size.y > 0 else { throw GradeError.zeroDimensions }
        guard size == output.view.size else {
            throw GradeError.dimensionMismatch(expected: size, actual: output.view.size)
        }
        guard output.format == output.view.format else { throw GradeError.gpu("grade target format mismatch") }
        guard !chain.usesSecondary || secondary != nil else { throw GradeError.missingSecondaryInput }
        let format = intermediateFormat
        let steps = try chain.schedule(size: size, ingestPrimary: primary.plain == nil)
        func intermediate() throws -> GradeTexture {
            let slot = try pool.acquireOne(width: size.x, height: size.y, format: format) {
                try device.makeTexture(size: size, format: format)
            }
            guard let texture = pool.view(slot) else { throw GradeError.zeroDimensions }
            return texture
        }

        var pass = 0
        var second = secondary?.plain
        if chain.usesSecondary, let secondary, second == nil {
            let dst = try intermediate()
            try ingest(command, secondary, space: chain.space, target: dst)
            second = dst
            pass += 1
        }
        var targets: [GradeTexture] = []
        if steps.count >= 2 { targets.append(try intermediate()) }
        if steps.count >= 3 { targets.append(try intermediate()) }
        var source = primary.plain
        for (index, step) in steps.enumerated() {
            let target = index + 1 == steps.count ? output.view : targets[index % 2]
            if case .input = step {
                try ingest(command, primary, space: chain.space, target: target)
            } else {
                guard let source else { throw GradeError.gpu("missing grading source") }
                try draw(command, step, source: source, second: second, target: target, index: pass)
            }
            source = target
            pass += 1
        }
        return pass
    }

    private func ingest(_ command: GradeCommand, _ input: GradeInput, space: GradingSpace,
                        target: GradeTexture) throws {
        let shader: BuiltInPass
        var uniforms: GradeUniforms
        let binding: GradeBinding
        switch input {
        case .texture2D(let texture, _):
            shader = .blit
            uniforms = .init()
            binding = .texture(texture, nil)
        case .imported(let image):
            shader = .ingest
            uniforms = .ingest(image, space: space)
            binding = .surface(image)
        case .external(let surface):
            try ingest(command, .rawExternal(texture: surface.externalTexture, size: [surface.size.0, surface.size.1]),
                       space: space, target: target)
            return
        case .rawExternal(let texture, _):
            guard let image = texture.bindingResource else {
                throw GradeError.externalTextureFailed("external texture has been destroyed")
            }
            shader = .external
            uniforms = .external(image, descriptor: texture.descriptor)
            binding = .surface(image)
        }
        #if !canImport(Metal)
        if case .surface(let image) = binding, image.glTextures?.storageFormat == .bgra { uniforms.v3.w = 1 }
        #endif
        try drawBuiltin(command, shader, uniforms, binding, target)
    }

    private func draw(_ command: GradeCommand, _ step: GradeStep, source: GradeTexture, second: GradeTexture?,
                      target: GradeTexture, index: Int) throws {
        switch step {
        case .input: throw GradeError.gpu("unexpected ingest in a grading stage")
        case .builtin(let shader, let uniforms):
            try drawBuiltin(command, shader, uniforms, .texture(source, shader == .wipe ? second : nil), target)
        case .lut(let stage):
            let lut = try luts.get(stage.lut.contentHash) { try uploadLUT(stage.lut) }
            let shader: BuiltInPass = stage.interpolation == .tetrahedral ? .lutTetrahedral : .lutTrilinear
            try drawBuiltin(command, shader, .lut(stage), .texture(source, lut), target)
        case .custom(let custom):
            let key = PipelineKey.forCustom(custom, format: target.format)
            let program = try pipelines.get(key) {
                do {
                    #if canImport(Metal)
                    return try device.compile(.custom(custom, features: device.shaderFeatures), format: target.format)
                    #else
                    return try device.compile(.custom(custom), format: target.format)
                    #endif
                } catch { throw GradeError.invalidCustomShader(String(describing: error)) }
            }
            var uniforms = GradeUniforms.custom(custom)
            uniforms.u0 = [target.size.x, target.size.y, UInt32(clamping: index), 0]
            try device.draw(command, program: program, uniforms: uniforms, binding: .texture(source, second), target: target)
        }
    }

    private func drawBuiltin(_ command: GradeCommand, _ shader: BuiltInPass, _ uniforms: GradeUniforms,
                             _ binding: GradeBinding, _ target: GradeTexture) throws {
        let program = try pipelines.get(.forBuiltin(shader, format: target.format)) {
            try device.compile(.builtin(shader), format: target.format)
        }
        try device.draw(command, program: program, uniforms: uniforms, binding: binding, target: target)
    }

    /// Lay out each blue slice in a grid for integer texel access. This
    /// keeps even 65³ LUTs below the minimum 2D limit on GLES 3.
    private func uploadLUT(_ lut: LUT3D) throws -> GradeTexture {
        let n = Int(lut.size), columns = Int(ceil(sqrt(Double(lut.size))))
        let width = n * columns, height = n * ((n + columns - 1) / columns)
        var data = [SIMD4<Float>](repeating: .zero, count: width * height)
        for (i, rgb) in lut.data.enumerated() {
            let slice = i / (n * n)
            let x = (slice % columns) * n + i % n
            let y = (slice / columns) * n + (i / n) % n
            data[y * width + x] = SIMD4(rgb, 1)
        }
        let texture = try device.makeTexture(size: [UInt32(width), UInt32(height)], format: config.lutFormat)
        try device.upload(data, to: texture)
        return texture
    }
}
#endif

internal func gradeUnorm(_ value: Float) -> UInt8 {
    guard value.isFinite else { return 0 }
    return UInt8((min(max(value, 0), 1) * 255).rounded())
}
