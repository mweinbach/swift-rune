#if canImport(Metal)
import Foundation
import Metal

/// A single-sample 2D Metal texture. The wrapper retains caller-provided
/// views, so the same source and output can be shared with other passes.
public final class GradeTexture {
    public let size: SIMD2<UInt32>
    public let format: GpuTextureFormat
    public let texture: MTLTexture

    public init(texture: MTLTexture) throws {
        guard texture.textureType == .type2D else { throw GradeError.gpu("grading requires a 2D texture") }
        size = [UInt32(texture.width), UInt32(texture.height)]
        self.texture = texture
        format = switch texture.pixelFormat {
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8Unorm_srgb: .rgba8UnormSrgb
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8Unorm_srgb: .bgra8UnormSrgb
        case .rgba16Float: .rgba16Float
        case .rgba32Float: .rgba32Float
        default: throw GradeError.gpu("unsupported Metal grading texture format")
        }
    }
}

internal typealias GradeCommand = MTLCommandBuffer
internal typealias GradeProgram = MTLRenderPipelineState

internal final class GradeDevice {
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let sampler: MTLSamplerState
    var shaderFeatures: GpuRequiredFeatures {
        MetalCapabilities(device: device, includeCounters: false).features
    }

    init(device: MTLDevice, queue: MTLCommandQueue?) throws {
        self.device = device
        let descriptor = MTLSamplerDescriptor()
        descriptor.minFilter = .linear
        descriptor.magFilter = .linear
        descriptor.sAddressMode = .clampToEdge
        descriptor.tAddressMode = .clampToEdge
        guard let queue = queue ?? device.makeCommandQueue(), queue.device === device,
              let sampler = device.makeSamplerState(descriptor: descriptor) else {
            throw GradeError.gpu("could not create Metal grading queue or sampler")
        }
        self.queue = queue
        self.sampler = sampler
    }

    func makeCommand() throws -> GradeCommand {
        guard let command = queue.makeCommandBuffer() else { throw GradeError.gpu("no Metal grading command buffer") }
        return command
    }

    func submit(_ command: GradeCommand, importer: SurfaceImporter?) {
        if let importer { importer.submit(command) }
        else { command.commit() }
    }

    private func metalFormat(_ format: GpuTextureFormat) throws -> MTLPixelFormat {
        switch format {
        case .rgba16Float: .rgba16Float
        case .rgba32Float: .rgba32Float
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8UnormSrgb: .rgba8Unorm_srgb
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8UnormSrgb: .bgra8Unorm_srgb
        default: throw GradeError.gpu("unsupported grading target format \(format)")
        }
    }

    func makeTexture(size: SIMD2<UInt32>, format: GpuTextureFormat) throws -> GradeTexture {
        let width = Int(size.x), height = Int(size.y)
        try MetalTextureLimits.validate(width: width, height: height, resource: "Grading target", on: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: try metalFormat(format),
                                                                  width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw GradeError.gpu("cannot allocate Metal grading texture")
        }
        return try GradeTexture(texture: texture)
    }

    func compile(_ shader: GradeShader, format: GpuTextureFormat) throws -> GradeProgram {
        do {
            let library = try MetalShaderVersion.makeLibrary(source: shader.metal, on: device)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "gradeVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "gradeFragment")
            descriptor.colorAttachments[0]?.pixelFormat = try metalFormat(format)
            return try device.makeRenderPipelineState(descriptor: descriptor)
        } catch { throw GradeError.gpu(String(describing: error)) }
    }

    /// Private textures work on both discrete and unified-memory systems.
    /// Transfers use row-aligned shared buffers, leaving the GPU working
    /// set private and avoiding synchronous texture replacement.
    private func staging(_ texture: GradeTexture) throws -> (MTLBuffer, Int) {
        guard texture.texture.device === device else { throw GradeError.gpu("different grading device") }
        let componentSize = texture.format == .rgba32Float ? 4 : texture.format == .rgba16Float ? 2 : 1
        let stride = (texture.texture.width * 4 * componentSize + 255) & ~255
        guard let buffer = device.makeBuffer(length: stride * texture.texture.height, options: .storageModeShared)
        else { throw GradeError.gpu("cannot allocate Metal grading transfer buffer") }
        return (buffer, stride)
    }

    func upload(_ pixels: [SIMD4<Float>], to texture: GradeTexture) throws {
        let dst = texture.texture
        guard pixels.count == dst.width * dst.height else { throw GradeError.gpu("invalid grading pixel count") }
        let (buffer, stride) = try staging(texture)
        let bgra = texture.format == .bgra8Unorm || texture.format == .bgra8UnormSrgb
        for y in 0..<dst.height {
            let row = buffer.contents().advanced(by: y * stride)
            for x in 0..<dst.width {
                let p = pixels[y * dst.width + x]
                switch texture.format {
                case .rgba16Float:
                    for i in 0..<4 {
                        let value = f32ToF16Bits(min(max(p[i], -65504), 65504))
                        row.storeBytes(of: value, toByteOffset: (4 * x + i) * 2, as: UInt16.self)
                    }
                case .rgba32Float:
                    row.storeBytes(of: p, toByteOffset: 16 * x, as: SIMD4<Float>.self)
                default:
                    let bytes = SIMD4(gradeUnorm(bgra ? p.z : p.x), gradeUnorm(p.y),
                                      gradeUnorm(bgra ? p.x : p.z), gradeUnorm(p.w))
                    row.storeBytes(of: bytes, toByteOffset: 4 * x, as: SIMD4<UInt8>.self)
                }
            }
        }
        let command = try makeCommand()
        guard let blit = command.makeRuneBlitCommandEncoder() else { throw GradeError.gpu("no Metal upload encoder") }
        blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: stride, sourceBytesPerImage: buffer.length,
                  sourceSize: MTLSize(width: dst.width, height: dst.height, depth: 1),
                  to: dst, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        command.commit()
    }

    func readback(_ texture: GradeTexture) throws -> RGBAImageF32 {
        let src = texture.texture
        let (buffer, stride) = try staging(texture)
        let command = try makeCommand()
        guard let blit = command.makeRuneBlitCommandEncoder() else { throw GradeError.gpu("no Metal readback encoder") }
        blit.copy(from: src, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: src.width, height: src.height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: stride, destinationBytesPerImage: buffer.length)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw GradeError.gpu("Metal grading readback failed") }
        var pixels: [SIMD4<Float>] = []
        pixels.reserveCapacity(src.width * src.height)
        let bgra = texture.format == .bgra8Unorm || texture.format == .bgra8UnormSrgb
        for y in 0..<src.height {
            let row = buffer.contents().advanced(by: y * stride)
            for x in 0..<src.width {
                switch texture.format {
                case .rgba16Float:
                    var p = SIMD4<Float>.zero
                    for i in 0..<4 {
                        p[i] = f16BitsToF32(row.load(fromByteOffset: (4 * x + i) * 2, as: UInt16.self))
                    }
                    pixels.append(p)
                case .rgba32Float: pixels.append(row.load(fromByteOffset: 16 * x, as: SIMD4<Float>.self))
                default:
                    let p = row.load(fromByteOffset: 4 * x, as: SIMD4<UInt8>.self)
                    pixels.append(SIMD4(Float(bgra ? p.z : p.x), Float(p.y), Float(bgra ? p.x : p.z), Float(p.w)) / 255)
                }
            }
        }
        return try RGBAImageF32(width: texture.size.x, height: texture.size.y, pixels: pixels)
    }

    func draw(_ command: GradeCommand, program: GradeProgram, uniforms: GradeUniforms,
              binding: GradeBinding, target: GradeTexture) throws {
        let first: MTLTexture, second: MTLTexture
        switch binding {
        case let .texture(source, other):
            first = source.texture
            second = other?.texture ?? first
        case .surface(let image):
            guard let plane = image.planes.first, !image.format.isBiplanar || image.chroma != nil else {
                throw GradeError.externalTextureFailed("missing Metal grading source plane")
            }
            first = plane
            second = image.chroma ?? first
            image.retainUntilCompleted(command)
        }
        guard command.device === device, first.device === device, second.device === device,
              target.texture.device === device, first !== target.texture, second !== target.texture else {
            throw GradeError.gpu("grading requires distinct source and target textures on one device")
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0]?.texture = target.texture
        pass.colorAttachments[0]?.loadAction = .dontCare
        pass.colorAttachments[0]?.storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw GradeError.gpu("no Metal grading render encoder")
        }
        encoder.setRenderPipelineState(program)
        withUnsafeBytes(of: uniforms) { bytes in
            encoder.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 0)
        }
        encoder.setFragmentTexture(first, index: 0)
        encoder.setFragmentTexture(second, index: 1)
        encoder.setFragmentSamplerState(sampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
    }
}
#endif
