import Testing
@testable import Rune

@Suite("Metal shared texture storage")
struct GpuSharedTextureTests {
    typealias Policy = MetalSharedTexturePolicy

    @Test func devicePolicyLeavesParavirtualAndDiscreteAllocationsPrivate() {
        for name in ["Apple Paravirtual device", "Apple PARAVIRTUAL Device GPU", "paravirtual"] {
            #expect(Policy.isParavirtualDevice(name))
            #expect(!Policy.deviceSupportsSharedTextures(appleFamily: true, name: name))
        }
        for name in ["Intel Iris Plus", "Apple", "AMD Radeon Pro", ""] {
            #expect(!Policy.isParavirtualDevice(name))
            #expect(!Policy.deviceSupportsSharedTextures(appleFamily: false, name: name))
        }
        #expect(Policy.deviceSupportsSharedTextures(appleFamily: true, name: "Apple M4 Max"))
    }

    @Test func compressedZeroingIncludesEdgeBlocksAndVirtualMips() throws {
        for format in GpuTextureFormat.allCases where format.isCompressed {
            let block = try #require(format.blockCopySize())
            let (w, h) = format.blockDimensions
            for width in [1, w, w + 1, 65_536] {
                let layout = try #require(MetalSharedZeroLayout(width: width, blockBytes: block,
                                                                format: format, scratch: 65_536))
                #expect(layout.pitch == Int((width + w - 1) / w * block))
                #expect(layout.stripHeight > 0 && layout.stripHeight.isMultiple(of: Int(h)))
                #expect(layout.bytesPerImage(height: 1) == layout.pitch)
                #expect(layout.bytesPerImage(height: Int(h) + 1) == layout.pitch * 2)
                #expect(layout.bytesPerImage(height: layout.stripHeight) <= max(65_536, layout.pitch))
            }
        }
    }

    @Test func onlyWritableTwoDimensionalR8AtlasesCanRenderIntoSharedStorage() {
        func shared(_ format: GpuTextureFormat, _ usage: GpuTextureUsage,
                    dimension: GpuTextureDimension = .d2, samples: UInt32 = 1, apple: Bool = true) -> Bool {
            let target = MetalWriteCheck.Target(format: format, dimension: dimension,
                                                size: .init(width: 1024, height: 512), samples: samples)
            return Policy.useSharedTexture(deviceSupports: apple, target: target, usage: usage)
        }
        let sampled: GpuTextureUsage = [.textureBinding, .copyDst]
        let atlas = sampled.union(.renderAttachment)
        #expect(shared(.r8Unorm, atlas))
        #expect(shared(.r8Unorm, [.copyDst, .renderAttachment]))
        #expect(shared(.rgba8UnormSrgb, sampled))
        #expect(!shared(.r8Unorm, atlas, apple: false))
        #expect(!shared(.r8Unorm, atlas, dimension: .d1))
        #expect(!shared(.r8Unorm, atlas, dimension: .d3))
        #expect(!shared(.r8Unorm, atlas, samples: 4))
        #expect(!shared(.r8Unorm, atlas.union(.storageBinding)))
        #expect(!shared(.r8Unorm, atlas.union(.copySrc)))
        #expect(!shared(.r8Unorm, [.renderAttachment, .textureBinding]))
        #expect(!shared(.rgba8Unorm, atlas))
        #expect(!shared(.depth32Float, sampled))
        for format in GpuTextureFormat.allCases where format.isCompressed {
            #expect(shared(format, sampled))
            #expect(!shared(format, sampled, apple: false))
            #expect(!shared(format, sampled.union(.copySrc)))
            #expect(!shared(format, sampled.union(.renderAttachment)))
        }
    }
}

extension GpuSharedTextureTests {
    @Test func overlappingTextureViewsMapWritesAndDiscardsToTheirPhysicalSlices() throws {
        let parent = LazyTextureInit.Tracker(mips: 8, layers: 16)
        let region = try #require(parent.view(.init(baseMip: 1, mips: 5, baseLayer: 9, layers: 2)))
        let slice = try #require(region.view(.single(mip: 1, layer: 1)))
        let sibling = try #require(parent.view(.single(mip: 2, layer: 10)))
        let local: LazyTextureInit.Subresource = .init(mip: 0, layer: 0)
        #expect(slice.step(.read(.single(mip: 0, layer: 0))) == [.clearSubresource(local)])
        #expect(!parent.isUninit(.init(mip: 2, layer: 10)))
        #expect(!sibling.hasUninit && !slice.hasUninit)
        #expect(region.hasUninit && parent.hasUninit)
        sibling.markDiscarded(local)
        #expect(slice.hasUninit)
        #expect(slice.step(.attach(sub: local, load: .load, store: .store)) == [.promoteLoadToClear])
        #expect(!sibling.hasUninit)
        #expect(region.view(.init(baseMip: 4, mips: .max, baseLayer: 0, layers: 1)) == nil)
        #expect(region.view(.single(mip: 0, layer: 2)) == nil)
        _ = region.step(.writeFull(.init(baseMip: 0, mips: .max, baseLayer: 0, layers: .max)))
        #expect(!region.hasUninit)
        #expect(parent.isUninit(.init(mip: 6, layer: 10)))
        #expect(parent.isUninit(.init(mip: 1, layer: 11)))
        #expect(parent.isUninit(.init(mip: 0, layer: 9)))
    }
}
