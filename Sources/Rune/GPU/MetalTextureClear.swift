#if canImport(Metal)
@preconcurrency import Metal

/// Reusable, owner-thread clear encoder. Renderable images use a load clear.
/// Shapes that cannot be attached use a bounded, reusable zero buffer.
public final class MetalTextureClearEncoder {
    public let device: MTLDevice
    private var zeros: MTLBuffer?

    public init(device: MTLDevice) { self.device = device }

    public func clear(
        _ commands: MTLCommandBuffer, texture: MTLTexture, format: GpuTextureFormat,
        range: GpuImageSubresourceRange = .init(), initialization: LazyTextureInit.Tracker? = nil
    ) throws {
        guard commands.device === device, texture.device === device else {
            throw GpuValidationError("CommandEncoder::clear_texture: texture and commands must use the same device")
        }
        guard let target = MetalWriteCheck.Target(texture: texture, format: format) else {
            throw GpuValidationError("CommandEncoder::clear_texture: texture format or dimensions are invalid")
        }
        let renderable = texture.usage.contains(.renderTarget) || texture.usage.isEmpty
        guard let plan = try GpuTextureClear.plan(target, hasRenderTarget: renderable, range: range) else { return }
        switch plan.mode {
        case .renderPass:
            for slice in plan.layers {
                for mip in plan.mips {
                    try Self.render(commands, texture, Int(mip), Int(slice), plan.aspect)
                }
            }
        case let .bufferCopy(blockBytes, blockWidth, blockHeight):
            guard !texture.isFramebufferOnly else {
                throw GpuValidationError("CommandEncoder::clear_texture: cannot blit to a framebuffer-only image")
            }
            // Validate every pitch before beginning a single blit transaction.
            let uploads = try plan.mips.map { mip in
                let extent = GpuTextureClear.mipExtent(base: target.size, dimension: target.dimension, mip: mip)
                guard let layout = GpuTextureClear.bufferCopyLayout(mipWidth: extent.width, blockBytes: blockBytes,
                                                                    blockWidth: blockWidth, blockHeight: blockHeight)
                else {
                    throw GpuValidationError("CommandEncoder::clear_texture: mip \(mip) row exceeds the zero-fill buffer")
                }
                return (Int(mip), extent, layout)
            }
            let buffer = try zeroBuffer()
            guard let blit = commands.makeRuneBlitCommandEncoder() else {
                throw GpuValidationError("CommandEncoder::clear_texture: Metal could not create a blit encoder")
            }
            blit.label = "rune.clear_texture"
            for (level, extent, layout) in uploads {
                let height = Int(extent.height)
                for layer in plan.layers {
                    for z in 0..<Int(extent.depthOrArrayLayers) {
                        for y in stride(from: 0, to: height, by: layout.stripRows) {
                            let rows = min(height - y, layout.stripRows)
                            let size = MTLSize(width: Int(extent.width), height: rows, depth: 1)
                            blit.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: layout.bytesPerRow,
                                      sourceBytesPerImage: 0, sourceSize: size, to: texture,
                                      destinationSlice: Int(layer), destinationLevel: level,
                                      destinationOrigin: MTLOrigin(x: 0, y: y, z: z))
                        }
                    }
                }
            }
            blit.endEncoding()
        }
        _ = initialization?.step(.writeFull(plan.subresources))
    }

    private func zeroBuffer() throws -> MTLBuffer {
        if let zeros { return zeros }
        guard let buffer = device.makeBuffer(length: GpuTextureClear.zeroBufferBytes, options: .storageModeShared) else {
            throw GpuCapturedError.outOfMemory("Metal could not allocate the zero-fill buffer")
        }
        buffer.label = "rune.clear_texture.zeros"
        buffer.contents().initializeMemory(as: UInt8.self, repeating: 0, count: buffer.length)
        zeros = buffer
        return buffer
    }

    static func render(
        _ commands: MTLCommandBuffer, _ texture: MTLTexture, _ mip: Int, _ layer: Int,
        _ aspect: GpuTextureClear.Aspect
    ) throws {
        let pass = MTLRenderPassDescriptor()
        if aspect.includesDepth {
            pass.depthAttachment.texture = texture
            pass.depthAttachment.level = mip
            pass.depthAttachment.slice = layer
            pass.depthAttachment.loadAction = .clear
            pass.depthAttachment.clearDepth = 0
            pass.depthAttachment.storeAction = .store
        }
        if aspect.includesStencil {
            pass.stencilAttachment.texture = texture
            pass.stencilAttachment.level = mip
            pass.stencilAttachment.slice = layer
            pass.stencilAttachment.loadAction = .clear
            pass.stencilAttachment.clearStencil = 0
            pass.stencilAttachment.storeAction = .store
        }
        if aspect == .color {
            pass.colorAttachments[0].texture = texture
            pass.colorAttachments[0].level = mip
            pass.colorAttachments[0].slice = layer
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            pass.colorAttachments[0].storeAction = .store
        }
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else {
            throw GpuValidationError("CommandEncoder::clear_texture: Metal could not create a clear render encoder")
        }
        encoder.label = "rune.clear_attachment"
        encoder.endEncoding()
    }
}

public extension MetalDeviceCapabilities {
    static func clearTexture(
        commandBuffer: MTLCommandBuffer, texture: MTLTexture, format: GpuTextureFormat,
        range: GpuImageSubresourceRange = .init(), initialization: LazyTextureInit.Tracker? = nil
    ) throws {
        try MetalTextureClearEncoder(device: commandBuffer.device)
            .clear(commandBuffer, texture: texture, format: format, range: range, initialization: initialization)
    }
}
#endif
