#if canImport(Metal)
@preconcurrency import Metal

/// The mip, aspect and texel origin used by a transfer command.
public struct MetalTextureCopy {
    public let resource: MetalTextureResource
    public let mip: UInt32
    public let origin: GpuOrigin3D
    public let aspect: GpuTextureAspect

    public init(_ resource: MetalTextureResource, mip: UInt32 = 0, origin: GpuOrigin3D = .zero,
                aspect: GpuTextureAspect = .all) {
        self.resource = resource
        self.mip = mip
        self.origin = origin
        self.aspect = aspect
    }

    fileprivate var volume: Bool { resource.plan.target.dimension == .d3 }
    fileprivate var place: MetalWriteCheck.Place {
        .init(target: resource.plan.target, usage: resource.plan.usage, mip: mip, aspect: aspect, origin: origin)
    }

    fileprivate var options: MTLBlitOption {
        guard resource.plan.target.format.isCombinedDepthStencil else { return [] }
        switch aspect {
        case .depthOnly: return .depthFromDepthStencil
        case .stencilOnly: return .stencilFromDepthStencil
        default: return []
        }
    }

    fileprivate func position(_ image: Int) -> (slice: Int, origin: MTLOrigin) {
        let offset = Int(origin.z) + image
        return (volume ? 0 : offset, .init(x: Int(origin.x), y: Int(origin.y), z: volume ? offset : 0))
    }

    fileprivate func range(_ size: GpuExtent3D) -> LazyTextureInit.SubresourceRange {
        .init(baseMip: mip, mips: 1, baseLayer: volume ? 0 : origin.z, layers: volume ? 1 : size.depthOrArrayLayers)
    }

    fileprivate func virtualSize(_ size: GpuExtent3D) -> GpuExtent3D {
        MetalWriteCheck.clampCopySizeToMipVirtual(textureSize: resource.plan.target.size, mip: mip,
                                                   origin: origin, size: size)
    }
}

/// A batch shares a blit encoder until an uninitialized read requires a
/// render pass. Resource lifetimes extend through GPU completion.
public final class MetalBlitCommands {
    private typealias Check = MetalWriteCheck

    private final class References: @unchecked Sendable {
        var textures: [ObjectIdentifier: MetalTextureResource] = [:]
        let encodedUses = MetalSubmissionKeep()
        var buffers: [MetalBufferStore.Snapshot] = []

        func retain(_ texture: MetalTextureResource) {
            let key = ObjectIdentifier(texture)
            guard textures[key] == nil else { return }
            if let uses = texture.uses { encodedUses.use(uses) }
            textures[key] = texture
        }

        func release() {
            encodedUses.clearForReuse()
            textures = [:]
            buffers = []
        }

        deinit { release() }
    }

    private let commands: MTLCommandBuffer
    private let textureActions: MetalSharedActions
    private let references = References()
    private let clear: MetalTextureClearEncoder
    private var encoder: MTLBlitCommandEncoder?
    private var active = true

    fileprivate init(_ commands: MTLCommandBuffer, textureActions: MetalSharedActions) {
        self.textureActions = textureActions
        self.commands = commands
        clear = .init(device: commands.device)
    }

    private func checkOpen() throws {
        guard active && commands.status == .notEnqueued else {
            throw GpuValidationError("Metal copy batch is no longer open")
        }
    }

    private func blit() throws -> MTLBlitCommandEncoder {
        if let encoder { return encoder }
        guard let encoder = commands.makeRuneBlitCommandEncoder() else {
            throw GpuCapturedError.outOfMemory("Metal could not open a copy encoder")
        }
        encoder.label = "Rune copies"
        self.encoder = encoder
        return encoder
    }

    private func endBlit() {
        encoder?.endEncoding()
        encoder = nil
    }

    fileprivate func finish() {
        endBlit()
        active = false
        if !references.buffers.isEmpty || !references.textures.isEmpty {
            textureActions.encodedUses.append(contentsOf: references.encodedUses)
            commands.addCompletedHandler { [references] _ in references.release() }
        }
    }

    private func side(_ store: MetalBufferStore) -> Check.BufferSide {
        .init(size: UInt64(store.size), usage: store.usage)
    }

    private func buffer(_ store: MetalBufferStore, writing: Bool) throws -> MTLBuffer {
        let view = store.snapshot()
        guard let raw = view.metalBuffer, raw.device === commands.device else {
            throw GpuValidationError("Copy buffer belongs to a different Metal device")
        }
        if writing { store.pinForGPUWrite() }
        references.buffers.append(view)
        return raw
    }

    private func checkDevice(_ resource: MetalTextureResource) throws {
        guard resource.texture.device === commands.device else {
            throw GpuValidationError("Copy texture belongs to a different Metal device")
        }
    }

    /// A full overwrite does not depend on the original contents. For all
    /// other accesses clear exactly the uninitialized layers in the range.
    private func prepare(_ image: MetalTextureCopy, size: GpuExtent3D, writing: Bool) throws {
        let resource = image.resource
        references.retain(resource)
        guard let tracker = resource.initialization else { return }
        if writing && Check.isFullMip(target: resource.plan.target, mip: image.mip,
                                      origin: image.origin, size: size) { return }
        let range = image.range(size)
        if resource.plan.shared {
            try textureActions.read(resource, range) { cell in
                endBlit()
                try resource.clearShared(cell, on: commands, with: clear)
            }
            return
        }
        guard tracker.hasUninit else { return }
        for layer in range.baseLayer..<(range.baseLayer + range.layers)
            where tracker.isUninit(.init(mip: image.mip, layer: layer)) {
            endBlit()
            try clear.clear(commands, texture: resource.texture, format: resource.plan.target.format,
                            range: .init(baseMipLevel: image.mip, mipLevelCount: 1,
                                         baseArrayLayer: layer, arrayLayerCount: 1),
                            initialization: tracker)
        }
    }

    public func copyBuffer(from source: MetalBufferStore, offset: UInt64 = 0,
                           to destination: MetalBufferStore, destinationOffset: UInt64 = 0,
                           size: UInt64? = nil) throws {
        try checkOpen()
        let count = try Check.checkBufferCopy(src: side(source), from: offset, dst: side(destination),
                                              to: destinationOffset, size: size, same: source === destination).get()
        guard count > 0 else { return }
        let src = try buffer(source, writing: false)
        let dst = try buffer(destination, writing: true)
        try blit().copy(from: src, sourceOffset: Int(offset), to: dst,
                        destinationOffset: Int(destinationOffset), size: Int(count))
    }

    public func clearBuffer(_ destination: MetalBufferStore, offset: UInt64 = 0, size: UInt64? = nil) throws {
        try checkOpen()
        let count = try Check.checkClearBuffer(buffer: side(destination), offset: offset, size: size).get()
        guard count > 0 else { return }
        let dst = try buffer(destination, writing: true)
        try blit().fill(buffer: dst, range: Int(offset)..<Int(offset + count), value: 0)
    }

    public func clearTexture(_ destination: MetalTextureResource,
                             range: GpuImageSubresourceRange = .init()) throws {
        try checkOpen()
        try checkDevice(destination)
        endBlit()
        if destination.plan.shared {
            guard let plan = try GpuTextureClear.plan(destination.plan.target,
                hasRenderTarget: destination.plan.needsRenderTarget, range: range) else { return }
            try clear.clear(commands, texture: destination.texture, format: destination.plan.target.format,
                            range: range)
            textureActions.initialize(destination, plan.subresources)
        } else {
            try clear.clear(commands, texture: destination.texture, format: destination.plan.target.format,
                            range: range, initialization: destination.initialization)
        }
        references.retain(destination)
    }

    public func copyBufferToTexture(from source: MetalBufferStore, layout: GpuTexelCopyLayout,
                                    to destination: MetalTextureCopy, size: GpuExtent3D) throws {
        try transfer(source, layout: layout, texture: destination, direction: .bufferToTexture, size: size)
    }

    public func copyTextureToBuffer(from source: MetalTextureCopy, to destination: MetalBufferStore,
                                    layout: GpuTexelCopyLayout, size: GpuExtent3D) throws {
        try transfer(destination, layout: layout, texture: source, direction: .textureToBuffer, size: size)
    }

    private func transfer(_ store: MetalBufferStore, layout: GpuTexelCopyLayout,
                          texture image: MetalTextureCopy, direction: Check.Direction, size: GpuExtent3D) throws {
        try checkOpen()
        try checkDevice(image.resource)
        guard let span = try Check.checkTexelCopy(place: image.place, direction: direction, buffer: side(store),
                                                   layout: layout, size: size).get() else { return }
        let upload = direction == .bufferToTexture
        let raw = try buffer(store, writing: !upload)
        try prepare(image, size: size, writing: upload)
        let encoder = try blit()
        let extent = image.virtualSize(size)
        let count = Int(extent.depthOrArrayLayers)
        let area = MTLSize(width: Int(extent.width), height: Int(extent.height), depth: image.volume ? count : 1)
        let row = image.resource.plan.target.dimension == .d1 ? 0 : span.row
        let perImage = area.depth > 1 ? span.image : 0
        for index in 0..<(image.volume ? 1 : count) {
            let at = image.position(index)
            let offset = span.offset + index * span.image
            if upload {
                encoder.copy(from: raw, sourceOffset: offset, sourceBytesPerRow: row, sourceBytesPerImage: perImage,
                             sourceSize: area, to: image.resource.texture, destinationSlice: at.slice,
                             destinationLevel: Int(image.mip), destinationOrigin: at.origin, options: image.options)
            } else {
                encoder.copy(from: image.resource.texture, sourceSlice: at.slice, sourceLevel: Int(image.mip),
                             sourceOrigin: at.origin, sourceSize: area, to: raw, destinationOffset: offset,
                             destinationBytesPerRow: row, destinationBytesPerImage: perImage, options: image.options)
            }
        }
        if upload { image.resource.initialized(image.range(size), in: textureActions) }
    }

    public func copyTexture(from source: MetalTextureCopy, to destination: MetalTextureCopy,
                            size: GpuExtent3D) throws {
        try checkOpen()
        try checkDevice(source.resource)
        try checkDevice(destination.resource)
        let same = source.resource.texture === destination.resource.texture
        guard try Check.checkTextureCopy(src: source.place, dst: destination.place, same: same, size: size).get()
        else { return }
        try prepare(source, size: size, writing: false)
        try prepare(destination, size: size, writing: true)
        let encoder = try blit()
        let volume = source.volume && destination.volume
        let count = Int(size.depthOrArrayLayers)
        for index in 0..<(volume ? 1 : count) {
            let src = source.position(index)
            let dst = destination.position(index)
            encoder.copy(from: source.resource.texture, sourceSlice: src.slice, sourceLevel: Int(source.mip),
                         sourceOrigin: src.origin,
                         sourceSize: .init(width: Int(size.width), height: Int(size.height), depth: volume ? count : 1),
                         to: destination.resource.texture, destinationSlice: dst.slice,
                         destinationLevel: Int(destination.mip), destinationOrigin: dst.origin)
        }
        destination.resource.initialized(destination.range(size), in: textureActions)
    }
}

public extension MetalRecordedCommands {
    /// All transfers use the exact buffer generations visible at encoding time.
    /// The encoder is closed before returning to the caller, including on error.
    func withBlits<R>(_ body: (MetalBlitCommands) throws -> R) throws -> R {
        try withExclusivePass {
            let batch = MetalBlitCommands(commandBuffer, textureActions: textureActions)
            defer { batch.finish() }
            return try body(batch)
        }
    }
}
#endif
