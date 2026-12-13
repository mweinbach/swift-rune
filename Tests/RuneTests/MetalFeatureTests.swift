import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif

@Suite("Metal feature reporting and native formats")
struct MetalFeatureTests {
    private let samples = MetalSampleCounts(x2: true, x4: true, x8: true)
    private typealias F = GpuRequiredFeatures

    @Test func hardwareFamilyAndCompilerReports() {
        var caps = MetalCapabilities()
        #expect(caps.maxColorAttachments == 4)
        #expect(caps.maxColorAttachmentBytesPerSample == 16)
        #expect(caps.maxBindingArrayElementsPerShaderStage == 31)
        #expect(caps.maxBindingArraySamplerElementsPerShaderStage == 16)
        #expect(caps.features == [.immediates, .depth32FloatStencil8, .depthClipControl, .pipelineCache,
                                  .clearTexture, .externalTexture])
        caps.apple1 = true
        caps.mslVersion = .init(2, 2)
        #expect(!caps.features.contains(.shaderF16))
        caps.mslVersion = .init(2, 3)
        #expect(caps.features.contains(.shaderF16))
        caps.apple2 = true
        #expect(caps.maxColorAttachments == 8)
        #expect(caps.maxColorAttachmentBytesPerSample == 32)
        #expect(caps.features.contains([.textureCompressionETC2, .textureCompressionASTC]))
        #expect(!caps.features.contains(.textureCompressionASTCHdr))
        #expect(!caps.features.contains(.indirectFirstInstance))
        caps.apple3 = true
        caps.argumentBuffersTier2 = true
        #expect(caps.features.contains([.indirectFirstInstance, .rg11b10UfloatRenderable,
                                        .textureCompressionASTCSliced3D, .bufferBindingArray]))
        #expect(!caps.features.contains(.textureBindingArray))
        caps.mslVersion = .init(3, 0)
        #expect(caps.features.contains([.textureBindingArray, .partiallyBoundBindingArray,
                                        .storageTextureArrayNonUniformIndexing]))
        #expect(!caps.features.contains(.storageResourceBindingArray))
        caps.apple4 = true
        caps.apple6 = true
        #expect(caps.maxColorAttachmentBytesPerSample == 64)
        #expect(caps.maxBindingArrayElementsPerShaderStage == 1_000_000)
        #expect(caps.maxBindingArraySamplerElementsPerShaderStage == 128)
        #expect(caps.features.contains([.textureCompressionASTCHdr, .storageResourceBindingArray]))
        #expect(!caps.features.contains(.textureCompressionBC))
        #expect(!caps.features.contains(.float32Filterable))
        caps.apple7 = true
        #expect(caps.maxBindingArraySamplerElementsPerShaderStage == 1_024)
        caps.apple9 = true
        #expect(caps.maxBindingArraySamplerElementsPerShaderStage == 500_000)
        #expect(caps.features.contains(.float32Filterable))
        #expect(!caps.features.contains(.experimentalRayQuery))
        caps.supportsRaytracing = true
        caps.timestampQuery = true
        caps.timestampAtDrawBoundary = true
        caps.timestampAtDispatchBoundary = true
        caps.mac2 = true
        #expect(caps.features == .metal)
    }

    @Test func captureProxyAndOlderMacReportsRespectExplicitNegatives() {
        var mac = MetalCapabilities()
        mac.mac2 = true
        mac.mslVersion = .init(3, 1)
        #expect(mac.maxColorAttachments == 8)
        #expect(mac.maxColorAttachmentBytesPerSample == 128)
        #expect(mac.features.contains([.textureCompressionBC, .textureCompressionBCSliced3D, .float32Filterable]))
        #expect(mac.features.intersection([.textureCompressionASTC, .textureCompressionETC2]).isEmpty)
        mac.float32Filtering = false
        mac.bcTextureCompression = false
        #expect(mac.features.intersection([.textureCompressionBC, .textureCompressionBCSliced3D, .float32Filterable]).isEmpty)
        mac.supportsRaytracing = true
        mac.mslVersion = .init(2, 3)
        #expect(!mac.features.contains(.experimentalRayQuery))
        mac.mslVersion = .init(2, 4)
        #expect(mac.features.contains(.experimentalRayQuery))
        mac.mac2 = false
        mac.metal3 = true
        #expect(mac.maxColorAttachments == 8)
        #expect(!mac.features.contains(.textureBindingArray))
    }

    @Test func counterFeatureSetsRequireAllRelevantSamplingBoundaries() {
        var caps = MetalCapabilities()
        caps.statisticCounterSet = true
        caps.timestampAtDrawBoundary = true
        caps.timestampAtDispatchBoundary = true
        #expect(caps.features.intersection([.timestampQuery, .timestampQueryInsideEncoders, .timestampQueryInsidePasses]).isEmpty)
        caps.timestampQuery = true
        caps.timestampAtDrawBoundary = false
        #expect(caps.features.contains([.timestampQuery, .timestampQueryInsideEncoders]))
        #expect(!caps.features.contains(.timestampQueryInsidePasses))
        caps.timestampAtDrawBoundary = true
        #expect(caps.features.contains(.timestampQueryInsidePasses))
        caps.timestampAtDispatchBoundary = false
        #expect(!caps.features.contains(.timestampQueryInsidePasses))
    }

    @Test func coreFormatsHaveCompleteAndConsistentMetadata() {
        let core: [(GpuTextureFormat, UInt)] = [
            (.r8Unorm, 10), (.r8Snorm, 12), (.r8Uint, 13), (.r8Sint, 14),
            (.r16Uint, 23), (.r16Sint, 24), (.r16Float, 25), (.rg8Unorm, 30),
            (.rg8Snorm, 32), (.rg8Uint, 33), (.rg8Sint, 34), (.r32Uint, 53),
            (.r32Sint, 54), (.r32Float, 55), (.rg16Uint, 63), (.rg16Sint, 64),
            (.rg16Float, 65), (.rgba8Unorm, 70), (.rgba8UnormSrgb, 71), (.rgba8Snorm, 72),
            (.rgba8Uint, 73), (.rgba8Sint, 74), (.bgra8Unorm, 80), (.bgra8UnormSrgb, 81),
            (.rgb10a2Unorm, 90), (.rgb10a2Uint, 91), (.rg11b10Ufloat, 92), (.rgb9e5Ufloat, 93),
            (.rg32Uint, 103), (.rg32Sint, 104), (.rg32Float, 105), (.rgba16Uint, 112),
            (.rgba16Sint, 113), (.rgba16Float, 115), (.rgba32Uint, 123), (.rgba32Sint, 124),
            (.rgba32Float, 125), (.stencil8, 253), (.depth16Unorm, 250),
            (.depth24Plus, 252), (.depth24PlusStencil8, 260), (.depth32Float, 252),
        ]
        #expect(core.count == 42)
        #expect(Set(core.map(\.0)) == Set(GpuTextureFormat.allCases.filter { $0.isSupported(by: []) }))
        for (format, value) in core {
            #expect(format.metalPixelFormatValue == value)
            let info = format.features(adapter: [], samples: samples)
            #expect(info.allowedUsages.contains(.sampleAndCopy))
            #expect(!info.allowedUsages.contains(.storageAtomic))
            #expect(!info.flags.contains(.storageAtomic))
        }
        let unsupported: Set<GpuTextureFormat> = [
            .nv12, .p010, .r64Uint, .r16Snorm, .rg16Snorm, .rgba16Snorm, .r16Unorm, .rg16Unorm, .rgba16Unorm,
        ]
        let all = F(rawValue: UInt64.max)
        #expect(Set(GpuTextureFormat.allCases.filter { !$0.isSupported(by: all) }) == unsupported)
        for f in unsupported { #expect(f.features(adapter: all, samples: samples) == .init()) }
        #expect(GpuTextureFormat.depth32FloatStencil8.features(adapter: []) == .init())
        for f in [GpuTextureFormat.depth24PlusStencil8, .depth32FloatStencil8] {
            #expect(f.metalViewFormatValue(.stencil8, aspect: .stencilOnly) == 261)
            #expect(f.metalViewFormatValue(.depth32Float, aspect: .depthOnly) == 260)
            #expect(f.metalViewFormatValue(.r8Unorm, aspect: .plane0) == nil)
            #expect(f.blockCopySize() == nil)
            #expect(f.blockCopySize(aspect: .stencilOnly) == 1)
        }
        #expect(GpuTextureFormat.depth24PlusStencil8.blockCopySize(aspect: .depthOnly) == nil)
        #expect(GpuTextureFormat.depth32FloatStencil8.blockCopySize(aspect: .depthOnly) == 4)
        #expect(GpuTextureFormat.depth16Unorm.blockCopySize(aspect: .depthOnly) == 2)
        #expect(GpuTextureFormat.p010.blockCopySize(aspect: .plane1) == 4)
        #expect(GpuTextureFormat.nv12.blockCopySize(aspect: .plane1) == 2)
        #expect(GpuTextureFormat.rgba8Unorm.metalViewFormatValue(.rgba8UnormSrgb) == 71)
    }

    @Test func compressedFormatsRequireTheExactFamilyAndOnlyPermitSamplingAndCopying() {
        let compressed = GpuTextureFormat.allCases.filter(\.isCompressed)
        #expect(compressed.count == 66)
        #expect(Set(compressed.compactMap(\.metalPixelFormatValue)).count == compressed.count)
        for format in compressed {
            let required = format.requiredFeatures
            #expect(required.rawValue.nonzeroBitCount == 1)
            #expect(format.features(adapter: F.metal.subtracting(required), samples: samples) == .init())
            let enabled = format.features(adapter: required, samples: samples)
            #expect(enabled.allowedUsages == .sampleAndCopy)
            #expect(enabled.flags == .filterable)
            #expect(!format.removingSrgbSuffix().isSRGB)
            #expect(format.blockCopySize() == 8 || format.blockCopySize() == 16)
        }
        let ldr: [UInt] = [204, 205, 206, 207, 208, 210, 211, 212, 213, 214, 215, 216, 217, 218]
        for (index, block) in GpuASTCBlock.allCases.enumerated() {
            for channel in GpuASTCChannel.allCases {
                let format = GpuTextureFormat.astc(block: block, channel: channel)
                #expect(format.compression == .astc(block, channel))
                #expect(format.blockCopySize() == 16)
                let expected = channel == .hdr ? ldr[index] + 18 : channel == .unormSrgb ? ldr[index] - 18 : ldr[index]
                #expect(format.metalPixelFormatValue == expected)
                #expect(format.requiredFeatures == (channel == .hdr ? .textureCompressionASTCHdr : .textureCompressionASTC))
            }
        }
    }

    @Test func flagsKeepStorageFilteringAndRenderabilityIndependent() {
        for format in [GpuTextureFormat.r32Float, .rg32Float, .rgba32Float] {
            let baseline = format.features(adapter: [], samples: samples)
            #expect(baseline.flags.intersection([.filterable, .blendable, .multisampleResolve]).isEmpty)
            #expect(baseline.allowedUsages.contains([.renderAttachment, .storageBinding, .transientAttachment]))
            #expect(baseline.flags.contains(.storageReadWrite) == (format == .r32Float))
            #expect(format.features(adapter: .float32Filterable).flags.contains(.filterable))
        }
        for format in [GpuTextureFormat.rgb9e5Ufloat, .rg11b10Ufloat] {
            let flags = format.features(adapter: [], samples: samples)
            #expect(flags == .init(allowedUsages: .sampleAndCopy, flags: .filterable))
        }
        let packed = GpuTextureFormat.rg11b10Ufloat.features(adapter: .rg11b10UfloatRenderable, samples: samples)
        #expect(packed.allowedUsages.contains([.renderAttachment, .storageBinding]))
        #expect(packed.flags.contains([.filterable, .blendable, .multisampleResolve, .multisampleX8]))
        #expect(!packed.flags.contains(.storageReadWrite))
        for format in [GpuTextureFormat.stencil8, .depth16Unorm, .depth24Plus, .depth24PlusStencil8,
                       .depth32Float, .depth32FloatStencil8, .rgb10a2Uint] {
            let supported = format.features(adapter: .metal, samples: samples)
            #expect(supported.flags == samples.flags)
            #expect(!supported.allowedUsages.contains(.storageBinding))
        }
        for format in [GpuTextureFormat.rgba8UnormSrgb, .bgra8UnormSrgb, .rgb10a2Unorm] {
            let supported = format.features(adapter: .metal, samples: samples)
            #expect(!supported.allowedUsages.contains(.storageBinding))
            #expect(supported.flags.contains([.blendable, .filterable, .multisampleResolve]))
        }
        for format in [GpuTextureFormat.r8Uint, .rg16Sint, .rg32Uint, .rgba32Sint, .r32Sint] {
            let flags = format.features(adapter: .metal, samples: samples).flags
            #expect(flags.intersection([.blendable, .filterable, .multisampleResolve]).isEmpty)
            #expect(flags.sampleCountSupported(8))
            #expect(!flags.sampleCountSupported(16))
            #expect(flags.contains(.storageReadWrite) == (format == .r32Sint))
        }
    }

    @Test func vertexAttributeTableExcludesOnlyDoublePrecision() {
        let unsupported = GpuVertexFormat.allCases.filter { !$0.isSupported }
        #expect(GpuVertexFormat.allCases.count == 45)
        #expect(unsupported == [.float64, .float64x2, .float64x3, .float64x4])
        #expect(Set(GpuVertexFormat.allCases.compactMap(\.metalVertexFormatValue)).count == 41)
        #expect(GpuVertexFormat.unorm8x4Bgra.metalVertexFormatValue == 42)
        #expect(GpuVertexFormat.float16.metalVertexFormatValue == 53)
        #expect(GpuVertexFormat.float32x3.metalVertexFormatValue == 30)
        #expect(GpuVertexFormat.uint32x4.metalVertexFormatValue == 39)
    }

    #if canImport(Metal)
    @Test func metadataMatchesActualMetalDescriptorTypes() {
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let capabilities = MetalCapabilities(device: device)
        #expect(capabilities.features.isSubset(of: .metal))
        #expect(capabilities.timestampQuery == MetalDeviceCapabilities.supportsTimestampQueries(device))
        let limits = GpuDeviceLimits.metal(device)
        #expect(limits.maxColorAttachments == capabilities.maxColorAttachments)
        #expect(limits.maxColorAttachmentBytesPerSample == capabilities.maxColorAttachmentBytesPerSample)
        #expect(limits.maxBufferSize <= UInt64(device.maxBufferLength))
        #expect(GpuTextureFormat.etc2Rgba8Unorm.metalPixelFormat?.rawValue == 178)
        #expect(GpuTextureFormat.rgb10a2Unorm.metalPixelFormat == .rgb10a2Unorm)
        #expect(GpuTextureFormat.rgba16Float.metalPixelFormat == .rgba16Float)
        #expect(GpuTextureFormat.depth24Plus.metalPixelFormat == .depth32Float)
        #expect(GpuTextureFormat.depth24PlusStencil8.metalViewFormat(aspect: .stencilOnly) == .x32_stencil8)
        #expect(GpuVertexFormat.float32x3.metalVertexFormat == .float3)
    }
    #endif
}
