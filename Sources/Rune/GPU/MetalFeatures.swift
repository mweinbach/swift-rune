#if canImport(Metal)
import Foundation
@preconcurrency import Metal
#endif

public extension GpuRequiredFeatures {
    static let timestampQueryInsideEncoders = Self(rawValue: 1 << 16)
    static let timestampQueryInsidePasses = Self(rawValue: 1 << 17)
    static let indirectFirstInstance = Self(rawValue: 1 << 18)
    static let depth32FloatStencil8 = Self(rawValue: 1 << 19)
    static let depthClipControl = Self(rawValue: 1 << 20)
    static let pipelineCache = Self(rawValue: 1 << 21)
    static let clearTexture = Self(rawValue: 1 << 22)
    static let externalTexture = Self(rawValue: 1 << 23)
    static let float32Filterable = Self(rawValue: 1 << 24)
    static let rg11b10UfloatRenderable = Self(rawValue: 1 << 25)
    static let shaderF16 = Self(rawValue: 1 << 26)
    static let textureCompressionBC = Self(rawValue: 1 << 27)
    static let textureCompressionBCSliced3D = Self(rawValue: 1 << 28)
    static let textureCompressionETC2 = Self(rawValue: 1 << 29)
    static let textureCompressionASTC = Self(rawValue: 1 << 30)
    static let textureCompressionASTCHdr = Self(rawValue: 1 << 31)
    static let textureCompressionASTCSliced3D = Self(rawValue: 1 << 32)
    static let sampledTextureAndStorageBufferArrayNonUniformIndexing = Self(rawValue: 1 << 33)
    static let storageTextureArrayNonUniformIndexing = Self(rawValue: 1 << 34)
    static let partiallyBoundBindingArray = Self(rawValue: 1 << 35)
    static let textureFormat16bitNorm = Self(rawValue: 1 << 36)

    /// The full set compiled into the Metal backend. A device advertises the
    /// subset selected by its actual family, counter and language capabilities.
    static let metal: Self = [
        .timestampQuery, .timestampQueryInsideEncoders, .timestampQueryInsidePasses,
        .indirectFirstInstance, .immediates, .depth32FloatStencil8, .depthClipControl,
        .pipelineCache, .clearTexture, .externalTexture, .float32Filterable,
        .rg11b10UfloatRenderable, .shaderF16, .textureCompressionBC,
        .textureCompressionBCSliced3D, .textureCompressionETC2, .textureCompressionASTC,
        .textureCompressionASTCHdr, .textureCompressionASTCSliced3D,
        .textureBindingArray, .bufferBindingArray, .storageResourceBindingArray,
        .sampledTextureAndStorageBufferArrayNonUniformIndexing,
        .storageTextureArrayNonUniformIndexing, .partiallyBoundBindingArray, .experimentalRayQuery,
    ]
}

/// Device facts are kept separate from feature policy so recorded adapter
/// reports can be replayed and checked on every host.
public struct MetalCapabilities: Sendable, Equatable {
    public var timestampQuery = false
    public var timestampAtBlitBoundary = false
    public var timestampAtDrawBoundary = false
    public var timestampAtDispatchBoundary = false
    public var statisticCounterSet = false
    public var apple1 = false
    public var apple2 = false
    public var apple3 = false
    public var apple4 = false
    public var apple6 = false
    public var apple7 = false
    public var apple9 = false
    public var mac2 = false
    public var metal3 = false
    public var float32Filtering: Bool?
    public var bcTextureCompression: Bool?
    public var argumentBuffersTier2 = false
    public var supportsRaytracing = false
    public var mslVersion = MetalShaderVersion(0, 0)

    public init() {}

    public var supportsFloat32Filterable: Bool { float32Filtering ?? (mac2 || apple9) }
    public var supportsIndirectFirstInstance: Bool { apple3 || mac2 || metal3 }
    public var supportsRG11B10UfloatRenderable: Bool { apple3 || mac2 || metal3 }
    public var supportsShaderF16: Bool { (apple1 || mac2 || metal3) && mslVersion >= MetalShaderVersion(2, 3) }
    public var supportsTextureCompressionBC: Bool { bcTextureCompression ?? mac2 }
    public var supportsTimestampQueryInsideEncoders: Bool { timestampQuery }
    public var supportsTimestampQueryInsidePasses: Bool {
        timestampQuery && timestampAtDrawBoundary && timestampAtDispatchBoundary
    }
    public var supportsTextureBindingArray: Bool {
        argumentBuffersTier2 && (apple3 || mac2 || metal3) && mslVersion >= GpuBindingArrays.minimumTextureMSL
    }
    public var supportsBufferBindingArray: Bool {
        argumentBuffersTier2 && mslVersion >= GpuBindingArrays.minimumBufferMSL
    }
    public var supportsStorageResourceBindingArray: Bool {
        supportsTextureBindingArray && (apple6 || mac2 || metal3)
    }
    public var supportsRayQuery: Bool { supportsRaytracing && mslVersion >= MetalShaderVersion(2, 4) }
    public var maxColorAttachments: UInt32 { (apple2 || mac2 || metal3) ? 8 : 4 }
    public var maxColorAttachmentBytesPerSample: UInt32 {
        if apple4 { return 64 }
        if apple2 { return 32 }
        if mac2 { return 8 * 16 }
        return 16
    }

    public var maxBindingArrayElementsPerShaderStage: UInt32 {
        argumentBuffersTier2 ? 1_000_000 : (apple4 ? 96 : 31)
    }
    public var maxBindingArraySamplerElementsPerShaderStage: UInt32 {
        if apple9 { return 500_000 }
        if apple7 || mac2 { return 1_024 }
        if apple6 { return 128 }
        return 16
    }

    public var features: GpuRequiredFeatures {
        var result: GpuRequiredFeatures = [
            .immediates, .depth32FloatStencil8, .depthClipControl, .pipelineCache, .clearTexture, .externalTexture,
        ]
        if timestampQuery { result.formUnion([.timestampQuery, .timestampQueryInsideEncoders]) }
        if supportsTimestampQueryInsidePasses { result.insert(.timestampQueryInsidePasses) }
        if supportsIndirectFirstInstance { result.insert(.indirectFirstInstance) }
        if supportsFloat32Filterable { result.insert(.float32Filterable) }
        if supportsRG11B10UfloatRenderable { result.insert(.rg11b10UfloatRenderable) }
        if supportsShaderF16 { result.insert(.shaderF16) }
        if supportsTextureCompressionBC { result.formUnion([.textureCompressionBC, .textureCompressionBCSliced3D]) }
        if apple2 { result.formUnion([.textureCompressionETC2, .textureCompressionASTC]) }
        if apple6 { result.insert(.textureCompressionASTCHdr) }
        if apple3 { result.insert(.textureCompressionASTCSliced3D) }
        if supportsTextureBindingArray {
            result.formUnion([
                .textureBindingArray, .sampledTextureAndStorageBufferArrayNonUniformIndexing,
                .storageTextureArrayNonUniformIndexing, .partiallyBoundBindingArray,
            ])
        }
        if supportsBufferBindingArray { result.insert(.bufferBindingArray) }
        if supportsStorageResourceBindingArray { result.insert(.storageResourceBindingArray) }
        if supportsRayQuery { result.insert(.experimentalRayQuery) }
        return result
    }

    #if canImport(Metal)
    public init(device: MTLDevice, includeCounters: Bool = true) {
        if includeCounters {
            let counters = MetalCounterCapabilities(device: device)
            timestampQuery = counters.timestampStage
            timestampAtBlitBoundary = counters.blitBoundary
            timestampAtDrawBoundary = counters.drawBoundary
            timestampAtDispatchBoundary = counters.dispatchBoundary
            statisticCounterSet = counters.statisticSet
        }
        apple1 = device.supportsFamily(.apple1)
        apple2 = device.supportsFamily(.apple2)
        apple3 = device.supportsFamily(.apple3)
        apple4 = device.supportsFamily(.apple4)
        apple6 = device.supportsFamily(.apple6)
        apple7 = device.supportsFamily(.apple7)
        apple9 = device.supportsFamily(.apple9)
        mac2 = device.supportsFamily(.mac2)
        metal3 = device.supportsFamily(.metal3)
        // Capture proxies on recent operating systems can omit individual
        // getters. Only fall back to the family table for absent properties.
        func has(_ property: String) -> Bool { device.responds(to: NSSelectorFromString(property)) }
        if has("supports32BitFloatFiltering") { float32Filtering = device.supports32BitFloatFiltering }
        if has("supportsBCTextureCompression") { bcTextureCompression = device.supportsBCTextureCompression }
        supportsRaytracing = has("supportsRaytracing") && device.supportsRaytracing
            && has("supportsRaytracingFromRender") && device.supportsRaytracingFromRender
        argumentBuffersTier2 = has("argumentBuffersSupport") && device.argumentBuffersSupport == .tier2
        mslVersion = .selected(on: device)
    }
    #endif
}
