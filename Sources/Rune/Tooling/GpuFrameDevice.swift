import Foundation
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#endif

/// Device used by one capture session. Make and recycle textures on the
/// capture thread. The device stays alive while any lent texture is retained.
public final class GpuFrameDevice {
    let renderer: OffscreenGPURenderer
    public var adapter: DisplayGpuAdapter { renderer.adapter }
    #if canImport(Metal)
    public var metalDevice: MTLDevice { renderer.metal.device }
    #elseif canImport(CRuneOffscreenGL)
    let pass: OpaquePointer
    #endif

    public init(_ renderer: OffscreenGPURenderer) throws {
        self.renderer = renderer
        #if !canImport(Metal) && canImport(CRuneOffscreenGL)
        try renderer.context.makeCurrent()
        var error = [CChar](repeating: 0, count: 512)
        guard let pass = rune_gl_pass_open(OffscreenGLContext.resolve, &error, 512) else {
            throw Self.glError(error)
        }
        self.pass = pass
        #endif
    }

    #if !canImport(Metal) && canImport(CRuneOffscreenGL)
    static func glError(_ buffer: [CChar]) -> ToolingError {
        .invalidArgument(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
    }

    deinit {
        do {
            try renderer.context.makeCurrent()
            rune_gl_pass_close(pass)
        } catch {
            rune_gl_pass_abandon(pass)
        }
    }
    #endif

    public func makeTexture(_ request: GpuFrameRequest, extraUsage: GpuTextureUsage = []) throws -> GpuFrameTexture {
        try makeTexture(width: request.width, height: request.height, format: request.format,
                        usage: request.requiredUsage.union(extraUsage))
    }

    public func makeTexture(width: Int, height: Int, format: GpuTextureFormat,
                            usage: GpuTextureUsage = .renderAttachment) throws -> GpuFrameTexture {
        try makeTexture(width: width, height: height, format: format, usage: usage, mipLevelCount: 1)
    }

    /// A mipmapped GPU target can be filled by a capture and filtered before
    /// the resulting texture is returned to the caller.
    public func makeTexture(width: Int, height: Int, format: GpuTextureFormat,
                            usage: GpuTextureUsage, mipLevelCount: Int) throws -> GpuFrameTexture {
        guard (1...16_384).contains(width), (1...16_384).contains(height),
              width <= Int.max / 8 / height else {
            throw ToolingError.invalidArgument("Invalid capture texture dimensions \(width)x\(height)")
        }
        try GpuCapturePlan.validate(format, encode: .native)
        guard (1...(Int.bitWidth - max(width, height).leadingZeroBitCount)).contains(mipLevelCount) else {
            throw ToolingError.invalidArgument("Invalid capture mip count \(mipLevelCount)")
        }
        return try GpuFrameTexture(device: self, width: width, height: height, format: format,
                                   usage: usage, mipLevelCount: mipLevelCount)
    }

    #if canImport(Metal)
    /// Import an app-owned render target, including an IOSurface-backed texture.
    public func wrap(_ texture: MTLTexture, usage: GpuTextureUsage) throws -> GpuFrameTexture {
        try GpuFrameTexture(device: self, texture: texture, usage: usage)
    }
    #endif
}

/// An owned, single-sample 2D texture on the capture device.
public final class GpuFrameTexture {
    public let device: GpuFrameDevice
    public let width: Int
    public let height: Int
    public let format: GpuTextureFormat
    public let usage: GpuTextureUsage
    public var size: (Int, Int) { (width, height) }

    #if canImport(Metal)
    public let metalTexture: MTLTexture
    #elseif canImport(CRuneOffscreenGL)
    let target: RuneGLPassTarget
    public var glTexture: UInt32 { target.texture }
    public var glFramebuffer: UInt32 { target.framebuffer }
    #endif
    public let mipLevelCount: Int

    fileprivate init(device: GpuFrameDevice, width: Int, height: Int, format: GpuTextureFormat,
                     usage: GpuTextureUsage, mipLevelCount: Int) throws {
        self.device = device
        self.mipLevelCount = mipLevelCount
        self.width = width
        self.height = height
        self.format = format
        self.usage = usage
        #if canImport(Metal)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: try Self.metalFormat(format), width: width, height: height, mipmapped: false
        )
        desc.storageMode = .private
        desc.mipmapLevelCount = mipLevelCount
        desc.usage = Self.metalUsage(usage)
        if mipLevelCount > 1 { desc.usage.insert(.renderTarget) }
        guard let texture = device.metalDevice.makeTexture(descriptor: desc) else {
            throw OffscreenRenderError.capture("Cannot allocate a \(width)x\(height) \(format) Metal capture texture")
        }
        if mipLevelCount > 1 {
            guard let commands = device.renderer.metal.commandQueue.makeCommandBuffer() else {
                throw OffscreenRenderError.capture("Cannot initialize the Metal mip target")
            }
            try MetalDeviceCapabilities.clearTexture(commandBuffer: commands, texture: texture, format: format)
            commands.commit()
        }
        metalTexture = texture
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        var buffer = [CChar](repeating: 0, count: 512)
        var target = RuneGLPassTarget()
        let ok = mipLevelCount == 1
            ? rune_gl_pass_target(device.pass, Self.glFormat(format), Int32(width), Int32(height),
                                  0, &target, &buffer, 512)
            : rune_gl_pass_mip_target(device.pass, Self.glFormat(format), Int32(width), Int32(height),
                                      Int32(mipLevelCount), &target, &buffer, 512)
        guard ok != 0 else {
            throw GpuFrameDevice.glError(buffer)
        }
        self.target = target
        #else
        throw OffscreenRenderError.unavailable("This platform has no capture texture backend")
        #endif
    }

    #if canImport(Metal)
    fileprivate init(device: GpuFrameDevice, texture: MTLTexture, usage: GpuTextureUsage) throws {
        guard texture.device === device.metalDevice, texture.textureType == .type2D, texture.sampleCount == 1,
              !texture.isFramebufferOnly, texture.usage.isEmpty || texture.usage.contains(Self.metalUsage(usage)) else {
            throw ToolingError.invalidArgument("Expected a single-sample Metal 2D texture on the capture device with compatible usage")
        }
        let format: GpuTextureFormat
        switch texture.pixelFormat {
        case .rgba8Unorm: format = .rgba8Unorm
        case .rgba8Unorm_srgb: format = .rgba8UnormSrgb
        case .bgra8Unorm: format = .bgra8Unorm
        case .bgra8Unorm_srgb: format = .bgra8UnormSrgb
        case .rgb10a2Unorm: format = .rgb10a2Unorm
        case .rgba16Float: format = .rgba16Float
        default: throw ToolingError.invalidArgument("Unsupported Metal capture texture format")
        }
        self.device = device
        self.width = texture.width
        self.height = texture.height
        self.format = format
        self.usage = usage
        self.mipLevelCount = texture.mipmapLevelCount
        self.metalTexture = texture
    }

    static func metalFormat(_ format: GpuTextureFormat) throws -> MTLPixelFormat {
        switch format {
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8UnormSrgb: .rgba8Unorm_srgb
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8UnormSrgb: .bgra8Unorm_srgb
        case .rgb10a2Unorm: .rgb10a2Unorm
        case .rgba16Float: .rgba16Float
        default: throw ToolingError.invalidArgument("Unsupported Metal capture texture format \(format)")
        }
    }

    private static func metalUsage(_ usage: GpuTextureUsage) -> MTLTextureUsage {
        var flags: MTLTextureUsage = []
        if usage.contains(.renderAttachment) { flags.insert(.renderTarget) }
        if usage.contains(.textureBinding) { flags.insert(.shaderRead) }
        if usage.contains(.storageBinding) { flags.insert(.shaderWrite) }
        return flags
    }
    #elseif canImport(CRuneOffscreenGL)
    static func glFormat(_ format: GpuTextureFormat) -> RuneGLPassFormat {
        switch format {
        case .rgba8UnormSrgb, .bgra8UnormSrgb: RuneGLPassSRGBA8
        case .rgb10a2Unorm: RuneGLPassRGB10A2
        case .rgba16Float: RuneGLPassRGBA16F
        default: RuneGLPassRGBA8
        }
    }

    deinit {
        do {
            try device.renderer.context.makeCurrent()
            var owned = target
            rune_gl_pass_delete_target(device.pass, &owned)
        } catch {
            // Destruction of a lost context releases its attachments.
        }
    }
    #endif

    /// Tightly packed, top-down bytes in the requested texture format. Render-only
    /// sinks can leave COPY_SRC off their textures and skip this transfer entirely.
    public func readRaw() throws -> [UInt8] {
        guard usage.contains(.copySrc) else {
            throw ToolingError.invalidArgument("Reading a capture texture requires copySrc usage")
        }
        let stride = width * (format == .rgba16Float ? 8 : 4)
        #if canImport(Metal)
        let padded = (stride + 255) & ~255
        let metal = device.renderer.metal
        guard let staging = metal.device.makeBuffer(length: padded * height, options: .storageModeShared),
              let commands = metal.commandQueue.makeCommandBuffer(),
              let copy = commands.makeRuneBlitCommandEncoder() else {
            throw OffscreenRenderError.capture("Cannot allocate a Metal readback buffer")
        }
        copy.copy(from: metalTexture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: staging,
                  destinationOffset: 0, destinationBytesPerRow: padded, destinationBytesPerImage: padded * height)
        copy.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        var bytes = [UInt8](repeating: 0, count: stride * height)
        bytes.withUnsafeMutableBytes { dst in
            for y in 0..<height {
                dst.baseAddress!.advanced(by: y * stride).copyMemory(
                    from: staging.contents().advanced(by: y * padded), byteCount: stride
                )
            }
        }
        return bytes
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        var bytes = [UInt8](repeating: 0, count: stride * height)
        var error = [CChar](repeating: 0, count: 512)
        if format == .rgba16Float {
            let count = width * height * 4
            var floats = [Float](repeating: 0, count: count)
            guard rune_gl_pass_read_float(device.pass, target, &floats, count, &error, 512) != 0 else {
                throw GpuFrameDevice.glError(error)
            }
            for y in 0..<height {
                let source = (height - 1 - y) * width * 4
                for x in 0..<(width * 4) {
                    CapturePixels.put16(f32ToF16Bits(floats[source + x]), into: &bytes, at: y * stride + x * 2)
                }
            }
        } else {
            let read = format == .rgb10a2Unorm ? rune_gl_pass_read_rgb10a2 : rune_gl_pass_read
            guard read(device.pass, target, &bytes, stride * height, &error, 512) != 0 else {
                throw GpuFrameDevice.glError(error)
            }
            for y in 0..<(height / 2) {
                let other = (height - 1 - y) * stride
                for x in 0..<stride { bytes.swapAt(y * stride + x, other + x) }
            }
            if format == .bgra8Unorm || format == .bgra8UnormSrgb {
                for i in Swift.stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }
            }
        }
        return bytes
        #else
        throw OffscreenRenderError.unavailable("This platform has no capture texture backend")
        #endif
    }
}
