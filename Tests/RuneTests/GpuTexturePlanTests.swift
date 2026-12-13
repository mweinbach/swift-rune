import Testing
@testable import Rune

@Suite("Texture allocation and subresource views")
struct GpuTexturePlanTests {
    typealias Target = MetalWriteCheck.Target

    @Test func coreFormatsCreateWithoutOptionalFeaturesAndMapDefaultViews() throws {
        let core = GpuTextureFormat.allCases.filter { $0.requiredFeatures.isEmpty }
        #expect(core.count == 42)
        for format in core {
            let target = Target(format: format, size: .init(width: 4, height: 4))
            let usage: GpuTextureUsage = format.isDepthStencil ? [.renderAttachment, .textureBinding] : .sampleAndCopy
            let plan = try GpuTexturePlan(target, usage: usage, features: [])
            let view = try plan.view()
            #expect(view.isWhole && view.format == format && view.dimension == .d2)
            #expect(view.range == .single(mip: 0, layer: 0))
            #expect(!plan.shared)
            #expect(plan.needsPixelFormatView == format.isCombinedDepthStencil)
            #expect(plan.lazyClear == (format.isDepthStencil && !format.isCombinedDepthStencil))
        }
    }

    @Test func sharedRenderTargetsAreInitiallyZeroAndPrivateTargetsAreDeferred() throws {
        let usage: GpuTextureUsage = [.renderAttachment, .textureBinding, .copyDst]
        for format: GpuTextureFormat in [.r8Unorm, .rgba8Unorm] {
            let target = Target(format: format, size: .init(width: 128, height: 64))
            let apple = try GpuTexturePlan(target, usage: usage, features: [], sharedTextures: true)
            let discrete = try GpuTexturePlan(target, usage: usage, features: [], sharedTextures: false)
            #expect(apple.shared == (format == .r8Unorm))
            #expect(apple.lazyClear == (format != .r8Unorm))
            #expect(!discrete.shared && discrete.lazyClear)
            let sampled = try GpuTexturePlan(target, usage: .textureBinding, features: [], sharedTextures: true)
            #expect(sampled.shared && !sampled.needsRenderTarget && !sampled.lazyClear)
        }
    }

    @Test func aliasesHonorFormatDeclarationsLayerCountsAndRemainingMipRanges() throws {
        let target = Target(format: .rgba8Unorm, size: .init(width: 32, height: 32, depthOrArrayLayers: 12), mips: 6)
        let plan = try GpuTexturePlan(target, usage: .textureBinding, features: [], viewFormats: [.rgba8UnormSrgb])
        #expect(plan.needsPixelFormatView)
        #expect(try plan.view().dimension == .d2Array)
        #expect(try !plan.view(dimension: .cubeArray).isWhole)
        let alias = try plan.view(format: .rgba8UnormSrgb, dimension: .cube,
                                  range: .init(baseMipLevel: 2, baseArrayLayer: 6))
        #expect(alias.range == .init(baseMip: 2, mips: 4, baseLayer: 6, layers: 6))
        #expect(!alias.isWhole)
        let single = try plan.view(dimension: .d2, range: .init(baseArrayLayer: 7, arrayLayerCount: 1))
        #expect(single.range.baseLayer == 7 && single.range.layers == 1)
        #expect(throws: GpuValidationError.self) { try plan.view(dimension: .d3) }
        #expect(throws: GpuValidationError.self) { try plan.view(dimension: .cube) }
        #expect(throws: GpuValidationError.self) { try plan.view(format: .r8Unorm) }
        for range: GpuImageSubresourceRange in [
            .init(baseMipLevel: 6), .init(baseArrayLayer: 12), .init(mipLevelCount: 0),
            .init(baseArrayLayer: 1, arrayLayerCount: .max), .init(baseMipLevel: 1, mipLevelCount: .max),
            .init(arrayLayerCount: 0), .init(aspect: .depthOnly)
        ] {
            #expect(throws: GpuValidationError.self) { try plan.view(range: range) }
        }
        let plain = try GpuTexturePlan(target, usage: .textureBinding, features: [])
        #expect(throws: GpuValidationError.self) { try plain.view(format: .rgba8UnormSrgb) }
        #expect(throws: GpuValidationError.self) {
            try GpuTexturePlan(target, usage: .textureBinding, features: [], viewFormats: [.bgra8Unorm])
        }
    }

    @Test func multisampleAndVolumeValidationRunBeforeMetalAllocation() throws {
        var target = Target(format: .rgba8Unorm, size: .init(width: 8, height: 8), samples: 4)
        let counts = MetalSampleCounts(x4: true)
        let msaa = try GpuTexturePlan(target, usage: .renderAttachment, features: [], samples: counts)
        #expect(msaa.lazyClear)
        #expect(throws: GpuValidationError.self) { try GpuTexturePlan(target, usage: .renderAttachment, features: []) }
        #expect(throws: GpuValidationError.self) {
            try GpuTexturePlan(target, usage: .textureBinding, features: [], samples: counts)
        }
        target.mips = 2
        #expect(throws: GpuValidationError.self) {
            try GpuTexturePlan(target, usage: .renderAttachment, features: [], samples: counts)
        }
        target.samples = 1
        target.dimension = .d3
        target.size.depthOrArrayLayers = 32
        target.mips = 6
        let volume = try GpuTexturePlan(target, usage: .textureBinding, features: [])
        #expect(volume.dimension == .d3 && volume.layers == 1)
        #expect(try volume.view().range.layers == 1)
        var limits = GpuDeviceLimits.defaults
        limits.maxTextureDimension3D = 16
        #expect(throws: GpuValidationError.self) {
            try GpuTexturePlan(target, usage: .textureBinding, features: [], limits: limits)
        }
        target.dimension = .d2
        #expect(throws: GpuValidationError.self) { try GpuTexturePlan(target, usage: .textureBinding, features: []) }
        target.mips = 1
        target.size.width = 0
        #expect(throws: GpuValidationError.self) { try GpuTexturePlan(target, usage: .textureBinding, features: []) }
    }

    @Test func compressedFamiliesRequireFeaturesAndChooseStorageAcrossTheMipTail() throws {
        for format in GpuTextureFormat.allCases where format.isCompressed {
            let block = format.blockDimensions
            let size = GpuExtent3D(width: block.width * 4, height: block.height * 4)
            let maxMip = UInt32(UInt32.bitWidth - max(size.width, size.height).leadingZeroBitCount)
            let target = Target(format: format, size: size, mips: maxMip)
            #expect(throws: GpuValidationError.self) {
                try GpuTexturePlan(target, usage: .sampleAndCopy, features: [])
            }
            for unified in [true, false] {
                // Compressed uploads can use replaceRegion on physical
                // Apple Silicon. Reading back still requires private blits.
                let sampled = try GpuTexturePlan(target, usage: [.copyDst, .textureBinding],
                                                 features: format.requiredFeatures, sharedTextures: unified)
                let copyable = try GpuTexturePlan(target, usage: .sampleAndCopy,
                                                  features: format.requiredFeatures, sharedTextures: unified)
                #expect(sampled.shared == unified)
                #expect(!copyable.shared)
                for plan in [sampled, copyable] {
                    #expect(!plan.lazyClear)
                    #expect(try plan.view(range: .init(baseMipLevel: maxMip - 1)).range.mips == 1)
                }
            }
            #expect(throws: GpuValidationError.self) {
                try GpuTexturePlan(target, usage: .renderAttachment, features: .metal)
            }
        }
    }
}
