#if canImport(CRuneGL) && !canImport(Metal)
import CRuneGL
import Foundation

/// GL_TEXTURE_2D image on the current GL context. Row zero corresponds to
/// the first scanline of a grading image. Borrowed names remain caller-owned.
public final class GradeTexture {
    public let size: SIMD2<UInt32>
    public let format: GpuTextureFormat
    public var texture: UInt32 { target.texture }
    public var framebuffer: UInt32 { target.framebuffer }
    fileprivate var target: RuneGLPassTarget
    fileprivate let owner: GradeDevice?

    public init(texture: UInt32, framebuffer: UInt32 = 0, width: UInt32, height: UInt32,
                format: GpuTextureFormat) throws {
        guard width != 0, height != 0 else { throw GradeError.zeroDimensions }
        guard let w = Int32(exactly: width), let h = Int32(exactly: height) else {
            throw GradeError.gpu("invalid grading target size")
        }
        size = [width, height]
        self.format = format
        target = RuneGLPassTarget(texture: texture, framebuffer: framebuffer, width: w, height: h)
        owner = nil
    }

    fileprivate init(owner: GradeDevice, target: RuneGLPassTarget, format: GpuTextureFormat) {
        self.owner = owner
        self.target = target
        self.format = format
        size = [UInt32(target.width), UInt32(target.height)]
    }

    deinit {
        if let owner { rune_gl_pass_delete_target(owner.device, &target) }
    }
}

internal struct GradeCommand {}

internal final class GradeProgram {
    private let owner: GradeDevice
    fileprivate let program: OpaquePointer

    fileprivate init(owner: GradeDevice, program: OpaquePointer) {
        self.owner = owner
        self.program = program
    }

    deinit { rune_gl_pass_delete_program(owner.device, program) }
}

internal final class GradeDevice {
    fileprivate let device: OpaquePointer

    private static func error(_ data: [CChar]) -> GradeError {
        .gpu(String(decoding: data.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    init(resolve: RuneGLResolve) throws {
        var error = [CChar](repeating: 0, count: 1024)
        guard let device = rune_gl_pass_open(resolve, &error, 1024) else { throw Self.error(error) }
        self.device = device
    }

    deinit { rune_gl_pass_close(device) }

    func makeCommand() throws -> GradeCommand { GradeCommand() }
    func submit(_ command: GradeCommand, importer: SurfaceImporter?) { importer?.submit() }

    private func glFormat(_ format: GpuTextureFormat) throws -> RuneGLPassFormat {
        switch format {
        case .rgba16Float: RuneGLPassRGBA16F
        case .rgba32Float: RuneGLPassRGBA32F
        case .rgba8Unorm, .bgra8Unorm: RuneGLPassRGBA8
        case .rgba8UnormSrgb, .bgra8UnormSrgb: RuneGLPassSRGBA8
        default: throw GradeError.gpu("unsupported grading target format \(format)")
        }
    }

    func makeTexture(size: SIMD2<UInt32>, format: GpuTextureFormat) throws -> GradeTexture {
        let limit = UInt32(max(0, rune_gl_pass_max_texture_size(device)))
        guard size.x <= limit, size.y <= limit else { throw GradeError.gpu("grading texture exceeds GL limits") }
        var target = RuneGLPassTarget()
        var error = [CChar](repeating: 0, count: 1024)
        guard rune_gl_pass_target(device, try glFormat(format), Int32(size.x), Int32(size.y), 1,
                                  &target, &error, 1024) != 0 else { throw Self.error(error) }
        return GradeTexture(owner: self, target: target, format: format)
    }

    func compile(_ shader: GradeShader, format: GpuTextureFormat) throws -> GradeProgram {
        _ = try glFormat(format)
        var error = [CChar](repeating: 0, count: 4096)
        guard let program = rune_gl_pass_program(device, GradeShader.glVertex, shader.glFragment, &error, 4096)
        else { throw Self.error(error) }
        return GradeProgram(owner: self, program: program)
    }

    private func check(_ texture: GradeTexture) throws {
        if let owner = texture.owner, owner !== self { throw GradeError.gpu("different grading context") }
    }

    func upload(_ pixels: [SIMD4<Float>], to texture: GradeTexture) throws {
        try check(texture)
        let format = try glFormat(texture.format)
        let t = texture.target
        guard pixels.count == Int(t.width) * Int(t.height) else { throw GradeError.gpu("invalid grading pixel count") }
        var error = [CChar](repeating: 0, count: 1024)
        func write(_ buffer: UnsafeRawBufferPointer) throws {
            guard rune_gl_pass_update_texture_region(device, t.texture, format, 0, 0, t.width, t.height,
                                                      buffer.baseAddress, &error, 1024) != 0 else {
                throw Self.error(error)
            }
        }
        switch texture.format {
        case .rgba16Float:
            try pixels.withUnsafeBytes { src in
                let clamped = src.bindMemory(to: Float.self).map { min(max($0, -65504), 65504) }
                try clamped.withUnsafeBytes(write)
            }
        case .rgba32Float: try pixels.withUnsafeBytes(write)
        default:
            try pixels.withUnsafeBytes { src in
                let bytes = src.bindMemory(to: Float.self).map { gradeUnorm($0) }
                try bytes.withUnsafeBytes(write)
            }
        }
    }

    func readback(_ texture: GradeTexture) throws -> RGBAImageF32 {
        try check(texture)
        let t = texture.target
        let size = UInt64(texture.size.x) * UInt64(texture.size.y)
        guard max(t.width, t.height) <= rune_gl_pass_max_texture_size(device),
              size <= UInt64(Int.max / MemoryLayout<SIMD4<Float>>.stride) else {
            throw GradeError.gpu("grading readback exceeds GL limits")
        }
        var pixels = [SIMD4<Float>](repeating: .zero, count: Int(size))
        var error = [CChar](repeating: 0, count: 1024)
        switch texture.format {
        case .rgba16Float, .rgba32Float:
            let ok = pixels.withUnsafeMutableBytes { dst in
                rune_gl_pass_read_float(device, t, dst.bindMemory(to: Float.self).baseAddress, Int(size) * 4, &error, 1024)
            }
            guard ok != 0 else { throw Self.error(error) }
        default:
            var bytes = [UInt8](repeating: 0, count: Int(size) * 4)
            guard rune_gl_pass_read(device, t, &bytes, Int(size) * 4, &error, 1024) != 0 else { throw Self.error(error) }
            pixels.withUnsafeMutableBytes { dst in
                let floats = dst.bindMemory(to: Float.self)
                for i in bytes.indices { floats[i] = Float(bytes[i]) / 255 }
            }
        }
        return try RGBAImageF32(width: texture.size.x, height: texture.size.y, pixels: pixels)
    }

    func draw(_ command: GradeCommand, program: GradeProgram, uniforms: GradeUniforms,
              binding: GradeBinding, target: GradeTexture) throws {
        try check(target)
        let textures: [UInt32]
        switch binding {
        case let .texture(source, second):
            try check(source)
            if let second { try check(second) }
            textures = [source.texture, second?.texture ?? source.texture]
        case .surface(let image):
            guard let planes = image.glTextures, let first = planes.texture,
                  !image.format.isBiplanar || planes.chroma != nil else {
                throw GradeError.externalTextureFailed("grading requires SurfaceImporter(glResolver:) on the current GL context")
            }
            textures = [first, planes.chroma ?? first]
        }
        guard !textures.contains(0), !textures.contains(target.texture) else {
            throw GradeError.gpu("grade stage needs distinct source and destination textures")
        }
        var error = [CChar](repeating: 0, count: 1024)
        let srgb = target.format == .rgba8UnormSrgb || target.format == .bgra8UnormSrgb
        let ok = withUnsafeBytes(of: uniforms) { bytes in
            rune_gl_pass_draw(device, program.program, target.framebuffer, target.target.width, target.target.height,
                              textures, textures.count, bytes.baseAddress, bytes.count,
                              srgb ? RuneGLPassReplaceSRGB : RuneGLPassReplace, &error, 1024)
        }
        guard ok != 0 else { throw Self.error(error) }
        withExtendedLifetime(binding) {}
    }
}
#endif
