import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

public let RENDER_DOWNSAMPLE_USAGES: GpuTextureUsage = [.textureBinding, .renderAttachment]

public enum MipmapError: LocalizedError, Equatable, Sendable, CustomStringConvertible {
    case unsupportedFormat(GpuTextureFormat)
    case unsupportedDimension(GpuTextureDimension)
    case multisampled(UInt32)
    case missingUsage(required: GpuTextureUsage, actual: GpuTextureUsage)
    case invalidTexture
    case deviceMismatch

    public var description: String {
        switch self {
        case .unsupportedFormat(let format):
            "generate_mipmaps: unsupported texture format \(format.rawValue) with the enabled device features"
        case .unsupportedDimension(let dimension):
            "generate_mipmaps: unsupported texture dimension \(dimension)"
        case .multisampled(let count):
            "generate_mipmaps: cannot generate mipmaps for a multisampled texture (\(count) samples)"
        case .missingUsage(let required, let actual):
            "generate_mipmaps: render pass requires usages \(required), got \(actual)"
        case .invalidTexture:
            "generate_mipmaps: texture handle is invalid"
        case .deviceMismatch:
            "generate_mipmaps: device, command encoder and texture belong to different devices"
        }
    }

    public var errorDescription: String? { description }
}

public func supportsMetalBlitFormat(_ format: GpuTextureFormat, features: GpuRequiredFeatures) -> Bool {
    switch format.formatClass {
    case .colorLinearFull, .rgb10a2Unorm: true
    case .rg11b10Ufloat: features.contains(.rg11b10UfloatRenderable)
    case .float32Single, .float32Multi: features.contains(.float32Filterable)
    default: false
    }
}

public func supportsRenderDownsampleFormat(_ format: GpuTextureFormat, features: GpuRequiredFeatures) -> Bool {
    if supportsMetalBlitFormat(format, features: features) { return true }
    switch format.formatClass {
    case .colorSrgb: return true
    case .norm16Unorm, .norm16Snorm: return features.contains(.textureFormat16bitNorm)
    default: return false
    }
}

/// Builds each mip from the immediately preceding level. Only linear color
/// formats use the hardware blit. A sampled render pass linearizes sRGB before
/// filtering and the destination attachment re-encodes the result.
public final class MipmapGenerator {
    public enum Strategy: Sendable, Equatable {
        case metalBlit, renderPass
    }

    public static func validateMetalBlit(
        format: GpuTextureFormat, dimension: GpuTextureDimension, sampleCount: UInt32,
        features: GpuRequiredFeatures
    ) throws {
        guard sampleCount <= 1 else { throw MipmapError.multisampled(sampleCount) }
        guard dimension != .d1 else { throw MipmapError.unsupportedDimension(dimension) }
        guard supportsMetalBlitFormat(format, features: features) else { throw MipmapError.unsupportedFormat(format) }
    }

    public static func selectStrategy(
        nativeMetal: Bool, format: GpuTextureFormat, dimension: GpuTextureDimension,
        sampleCount: UInt32, mipLevelCount: UInt32, usage: GpuTextureUsage, features: GpuRequiredFeatures
    ) throws -> Strategy? {
        guard sampleCount <= 1 else { throw MipmapError.multisampled(sampleCount) }
        guard dimension != .d1 else { throw MipmapError.unsupportedDimension(dimension) }
        if nativeMetal && supportsMetalBlitFormat(format, features: features) {
            return mipLevelCount > 1 ? .metalBlit : nil
        }
        guard supportsRenderDownsampleFormat(format, features: features) else {
            throw MipmapError.unsupportedFormat(format)
        }
        guard dimension == .d2 else { throw MipmapError.unsupportedDimension(dimension) }
        guard mipLevelCount > 1 else { return nil }
        guard usage.contains(RENDER_DOWNSAMPLE_USAGES) else {
            throw MipmapError.missingUsage(required: RENDER_DOWNSAMPLE_USAGES, actual: usage)
        }
        return .renderPass
    }

    #if canImport(Metal)
    let backend: MetalMipmapBackend

    public init(device: MTLDevice, features: GpuRequiredFeatures? = nil) {
        backend = MetalMipmapBackend(device: device, features: features)
    }

    public convenience init(device: GpuFrameDevice) {
        self.init(device: device.metalDevice)
    }
    #elseif canImport(CRuneOffscreenGL)
    let backend: GLMipmapBackend

    public init(device: GpuFrameDevice) {
        backend = GLMipmapBackend(device: device)
    }
    #else
    private init() {}
    #endif

    public var cachedPipelineCount: Int {
        #if canImport(Metal) || canImport(CRuneOffscreenGL)
        backend.cachedPipelineCount
        #else
        0
        #endif
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    /// Record the mip chain before the command buffer or capture is submitted.
    public func generate(_ commands: GpuFrameCommands, texture: GpuFrameTexture) throws {
        guard texture.device === commands.device else { throw MipmapError.deviceMismatch }
        guard !commands.committed else { throw MipmapError.invalidTexture }
        #if canImport(Metal)
        try generate(commands.commandBuffer, texture: texture.metalTexture, format: texture.format, usage: texture.usage)
        #else
        try backend.generate(texture)
        #endif
    }
    #endif
}

#if canImport(Metal) || canImport(CRuneOffscreenGL)
/// One-shot entry point. Reuse a generator to share the format-specific pipelines across frames.
public func generateMipmaps(
    device: GpuFrameDevice, commands: GpuFrameCommands, texture: GpuFrameTexture
) throws {
    guard device === commands.device else { throw MipmapError.deviceMismatch }
    try MipmapGenerator(device: device).generate(commands, texture: texture)
}
#endif
