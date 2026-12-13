#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal

/// The four SDR formats differ in both byte order and hardware transfer.
/// All other renderable destinations need floating-point intermediates.
enum MetalLayerFormat {
    static func asGpu(_ format: MTLPixelFormat) -> GpuTextureFormat {
        switch format {
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8Unorm_srgb: .bgra8UnormSrgb
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8Unorm_srgb: .rgba8UnormSrgb
        default: .rgba16Float
        }
    }

    static func matching(_ surface: MTLPixelFormat, srgbBlend: Bool) -> MTLPixelFormat {
        switch LayerPolicy.format(for: asGpu(surface), srgbBlend: srgbBlend) {
        case .bgra8Unorm: .bgra8Unorm
        case .bgra8UnormSrgb: .bgra8Unorm_srgb
        case .rgba8Unorm: .rgba8Unorm
        case .rgba8UnormSrgb: .rgba8Unorm_srgb
        default: .rgba16Float
        }
    }
}
#endif
