import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("GPU texture clear planning")
struct GpuTextureClearTests {
    typealias Clear = GpuTextureClear
    typealias Target = MetalWriteCheck.Target

    private func target(
        _ format: GpuTextureFormat, _ dimension: GpuTextureDimension = .d2, samples: UInt32 = 1
    ) -> Target {
        .init(format: format, dimension: dimension,
              size: .init(width: 64, height: dimension == .d1 ? 1 : 32, depthOrArrayLayers: 6),
              mips: samples > 1 ? 1 : 7, samples: samples)
    }

    @Test func renderPassCoversOnlySelectedMipLevelsAndFaces() throws {
        let rgba = target(.rgba8Unorm)
        let whole = try #require(try Clear.plan(rgba, hasRenderTarget: true))
        #expect(whole.mode == .renderPass)
        #expect(whole.mips == 0..<7)
        #expect(whole.layers == 0..<6)
        #expect(whole.aspect == .color)
        let range = GpuImageSubresourceRange(baseMipLevel: 2, mipLevelCount: 3, baseArrayLayer: 4)
        let selected = try #require(try Clear.plan(rgba, hasRenderTarget: true, range: range))
        #expect(selected.subresources == .init(baseMip: 2, mips: 3, baseLayer: 4, layers: 2))
        let msaa = try #require(try Clear.plan(target(.rgba16Float, samples: 4), hasRenderTarget: true))
        #expect(msaa.mips == 0..<1 && msaa.layers == 0..<6 && msaa.mode == .renderPass)
    }

    @Test func bufferCopyCoversPackedCompressedVolumeAndSingleAxisImages() throws {
        let cases: [(Target, Clear.Mode)] = [
            (target(.r8Unorm, .d1), .bufferCopy(blockBytes: 1, blockWidth: 1, blockHeight: 1)),
            (target(.rgba16Float, .d3), .bufferCopy(blockBytes: 8, blockWidth: 1, blockHeight: 1)),
            (target(.rgb9e5Ufloat), .bufferCopy(blockBytes: 4, blockWidth: 1, blockHeight: 1)),
            (target(.bc4RUnorm), .bufferCopy(blockBytes: 8, blockWidth: 4, blockHeight: 4)),
            (target(.astc10x6Hdr), .bufferCopy(blockBytes: 16, blockWidth: 10, blockHeight: 6)),
        ]
        for (image, expected) in cases {
            for attachment in [false, true] {
                let result = try #require(try Clear.plan(image, hasRenderTarget: attachment))
                #expect(result.mode == expected)
                #expect(result.layers == (image.dimension == .d3 ? 0..<1 : 0..<6))
            }
        }
    }

    @Test func depthAndStencilCanBeClearedTogetherOrIndependently() throws {
        for format in [GpuTextureFormat.depth24PlusStencil8, .depth32FloatStencil8] {
            let image = target(format)
            let all = try #require(try Clear.plan(image, hasRenderTarget: true))
            #expect(all.aspect == .depthStencil)
            let depth = try #require(try Clear.plan(image, hasRenderTarget: true, range: .init(aspect: .depthOnly)))
            #expect(depth.aspect.includesDepth && !depth.aspect.includesStencil)
            let stencil = try #require(try Clear.plan(image, hasRenderTarget: true, range: .init(aspect: .stencilOnly)))
            #expect(!stencil.aspect.includesDepth && stencil.aspect.includesStencil)
        }
        #expect(Clear.Aspect(format: .depth16Unorm) == .depth)
        #expect(Clear.Aspect(format: .depth24Plus) == .depth)
        #expect(Clear.Aspect(format: .stencil8) == .stencil)
        #expect(Clear.Aspect(format: .rgba8Unorm) == .color)
        for (format, aspect) in [(GpuTextureFormat.depth16Unorm, GpuTextureAspect.stencilOnly),
                                 (.stencil8, .depthOnly), (.rgba8Unorm, .depthOnly), (.bc1RgbaUnorm, .plane1),
                                 (.nv12, .plane2)] {
            #expect(throws: ClearTextureError.missingAspect(format: format, aspect: aspect)) {
                _ = try Clear.plan(target(format), hasRenderTarget: true, range: .init(aspect: aspect))
            }
        }
    }

    @Test func overflowingRangesFailInOrderAndExplicitEmptyRangesAreNoOps() throws {
        let image = target(.rgba8Unorm)
        let invalid = GpuImageSubresourceRange(baseMipLevel: 1, mipLevelCount: .max,
                                               baseArrayLayer: .max, arrayLayerCount: 1)
        #expect(throws: ClearTextureError.invalidMipRange(mips: 7, base: 1, count: .max)) {
            _ = try Clear.plan(image, hasRenderTarget: true, range: invalid)
        }
        #expect(throws: ClearTextureError.invalidLayerRange(layers: 6, base: .max, count: 1)) {
            _ = try Clear.plan(image, hasRenderTarget: true, range: .init(baseArrayLayer: .max, arrayLayerCount: 1))
        }
        #expect(throws: ClearTextureError.invalidMipRange(mips: 7, base: 7, count: nil)) {
            _ = try Clear.plan(image, hasRenderTarget: true, range: .init(baseMipLevel: 7))
        }
        #expect(throws: ClearTextureError.invalidLayerRange(layers: 1, base: 1, count: nil)) {
            _ = try Clear.plan(target(.rgba32Float, .d3), hasRenderTarget: false, range: .init(baseArrayLayer: 1))
        }
        #expect(try Clear.plan(image, hasRenderTarget: true, range: .init(baseMipLevel: 7, mipLevelCount: 0)) == nil)
        #expect(try Clear.plan(image, hasRenderTarget: true, range: .init(baseArrayLayer: 6, arrayLayerCount: 0)) == nil)
        #expect(throws: ClearTextureError.invalidLayerRange(layers: 6, base: 7, count: 0)) {
            _ = try Clear.plan(image, hasRenderTarget: false, range: .init(baseArrayLayer: 7, arrayLayerCount: 0))
        }
    }

    @Test func invalidModesAreRejectedEvenWhenTheByteCountIsZero() {
        for image in [target(.depth16Unorm), target(.depth24PlusStencil8), target(.stencil8),
                      target(.rgba8Unorm, samples: 4), target(.nv12), target(.p010)] {
            let failure = ClearTextureError.noValidClearMode(format: image.format, dimension: image.dimension,
                                                            sampleCount: image.samples)
            #expect(throws: failure) { _ = try Clear.plan(image, hasRenderTarget: false) }
            #expect(throws: failure) {
                _ = try Clear.plan(image, hasRenderTarget: false, range: .init(mipLevelCount: 0))
            }
            #expect(failure.description.contains("clear_texture"))
        }
    }

    @Test func rowPitchAndStripBudgetUseCheckedBlockArithmetic() {
        func layout(_ w: UInt32, _ bytes: UInt32, _ bw: UInt32, _ bh: UInt32, _ zero: Int) -> Clear.BufferCopyLayout? {
            Clear.bufferCopyLayout(mipWidth: w, blockBytes: bytes, blockWidth: bw, blockHeight: bh, zerosLength: zero)
        }
        #expect(layout(5, 1, 1, 1, 32) == .init(bytesPerRow: 8, stripRows: 4))
        #expect(layout(3, 3, 1, 1, 64) == .init(bytesPerRow: 12, stripRows: 5))
        #expect(layout(9, 16, 4, 4, 100) == .init(bytesPerRow: 48, stripRows: 8))
        #expect(layout(64, 8, 4, 4, 127) == nil)
        #expect(layout(64, 8, 4, 4, 128) == .init(bytesPerRow: 128, stripRows: 4))
        #expect(layout(0, 4, 1, 1, 32) == nil)
        #expect(layout(4, 0, 1, 1, 32) == nil)
        #expect(layout(4, 4, 0, 1, 32) == nil)
        #expect(layout(4, 4, 1, 0, 32) == nil)
        #expect(layout(.max, .max, 1, 1, .max) == nil)
        #expect(layout(1, 4, 1, 8, .max) == nil)
    }

    @Test func mipExtentKeepsArrayLayersSeparateFromVolumeDepth() {
        let base = GpuExtent3D(width: 101, height: 27, depthOrArrayLayers: 12)
        #expect(Clear.mipExtent(base: base, dimension: .d1, mip: 2) == .init(width: 25, height: 1))
        #expect(Clear.mipExtent(base: base, dimension: .d2, mip: 2) == .init(width: 25, height: 6))
        #expect(Clear.mipExtent(base: base, dimension: .d3, mip: 2) == .init(width: 25, height: 6, depthOrArrayLayers: 3))
        #expect(Clear.mipExtent(base: base, dimension: .d3, mip: .max) == .init(width: 1, height: 1))
    }

    #if canImport(Metal)
    @Test func hardwareClearsUseBothRenderAndBlitPathsAndRespectMipsAndLayers() throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory,
              let queue = device.makeCommandQueue() else { return }
        let clear = MetalTextureClearEncoder(device: device)
        for attachment in [false, true] {
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 8, height: 8, mipmapped: true)
            desc.textureType = .type2DArray
            desc.arrayLength = 2
            desc.storageMode = .shared
            desc.usage = attachment ? [.renderTarget, .shaderRead] : .shaderRead
            let texture = try #require(device.makeTexture(descriptor: desc))
            let tracker = LazyTextureInit.Tracker(mips: 4, layers: 2)
            for mip in 0..<4 {
                let side = 8 >> mip
                try MetalDeviceCapabilities.writeTexture(
                    texture, format: .r8Unorm, usage: .copyDst, mip: UInt32(mip),
                    size: .init(width: UInt32(side), height: UInt32(side), depthOrArrayLayers: 2),
                    layout: .init(bytesPerRow: UInt32(side), rowsPerImage: UInt32(side)),
                    data: [UInt8](repeating: 171, count: side * side * 2))
            }
            let commands = try #require(queue.makeCommandBuffer())
            try clear.clear(commands, texture: texture, format: .r8Unorm,
                            range: .init(baseMipLevel: 1, mipLevelCount: 2, baseArrayLayer: 1),
                            initialization: tracker)
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            for layer in 0..<2 {
                for mip in 0..<4 {
                    let side = 8 >> mip
                    let cleared = layer == 1 && (1...2).contains(mip)
                    let sub = LazyTextureInit.Subresource(mip: UInt32(mip), layer: UInt32(layer))
                    #expect(tracker.isUninit(sub) != cleared)
                    var bytes = [UInt8](repeating: 255, count: side * side)
                    bytes.withUnsafeMutableBytes { raw in
                        texture.getBytes(raw.baseAddress!, bytesPerRow: side, bytesPerImage: 0,
                                         from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: mip, slice: layer)
                    }
                    #expect(bytes.allSatisfy { $0 == (cleared ? 0 : 171) })
                }
            }
        }
    }
    @Test func hardwarePreservesTheUnselectedDepthOrStencilAspect() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float_stencil8,
                                                            width: 4, height: 4, mipmapped: false)
        desc.storageMode = .private
        desc.usage = .renderTarget
        let texture = try #require(device.makeTexture(descriptor: desc))
        let read = try #require(device.makeBuffer(length: 512, options: .storageModeShared))
        for aspect in [GpuTextureAspect.depthOnly, .stencilOnly, .all] {
            let commands = try #require(queue.makeCommandBuffer())
            let fill = MTLRenderPassDescriptor()
            fill.depthAttachment.texture = texture
            fill.depthAttachment.loadAction = .clear
            fill.depthAttachment.clearDepth = 0.75
            fill.depthAttachment.storeAction = .store
            fill.stencilAttachment.texture = texture
            fill.stencilAttachment.loadAction = .clear
            fill.stencilAttachment.clearStencil = 71
            fill.stencilAttachment.storeAction = .store
            let initial = try #require(commands.makeRenderCommandEncoder(descriptor: fill))
            initial.endEncoding()
            try MetalDeviceCapabilities.clearTexture(commandBuffer: commands, texture: texture,
                                                       format: .depth32FloatStencil8, range: .init(aspect: aspect))
            let blit = try #require(commands.makeBlitCommandEncoder())
            for (index, option) in [MTLBlitOption.depthFromDepthStencil, .stencilFromDepthStencil].enumerated() {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                          sourceSize: MTLSize(width: 1, height: 1, depth: 1), to: read, destinationOffset: 256 * index,
                          destinationBytesPerRow: 256, destinationBytesPerImage: 256, options: option)
            }
            blit.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            #expect(read.contents().load(as: Float.self) == (aspect == .stencilOnly ? 0.75 : 0))
            #expect(read.contents().load(fromByteOffset: 256, as: UInt8.self) == (aspect == .depthOnly ? 71 : 0))
        }
    }
    #endif
}
