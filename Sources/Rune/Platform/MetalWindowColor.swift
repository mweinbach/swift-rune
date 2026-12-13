// Physical CAMetalLayer presentation. All translucent and intermediate
// render targets keep alpha-capable formats even in compact mode.
#if canImport(Metal) && canImport(QuartzCore) && (os(macOS) || os(iOS) || os(tvOS) || os(visionOS))
import CoreGraphics
@preconcurrency import Metal
@preconcurrency import QuartzCore

struct MetalWindowColor {
    let format: MTLPixelFormat
    let colorSpace: SurfaceColorSpace

    init(_ layer: CAMetalLayer, wide: Bool, srgbBlend: Bool, depth: WideColorDepth) {
        guard wide else {
            format = srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
            colorSpace = .auto
            return
        }
        let logical: SurfaceColorSpace = srgbBlend ? .extendedSrgb : .extendedSrgbLinear
        if depth == .compact, layer.isOpaque, let device = layer.device,
           let compact = CompactWideColorFormat.resolve(
                compact: true, supportsBgr10Xr: supportsBgr10Xr(device), format: .rgba16Float,
                alphaMode: .opaque, colorSpace: logical
           ), let pixel = compact.pixelFormat {
            format = pixel
            colorSpace = compact.layerColorSpace
        } else {
            format = .rgba16Float
            colorSpace = logical
        }
    }

    func matches(_ layer: CAMetalLayer) -> Bool {
        guard layer.pixelFormat == format else { return false }
        if colorSpace == .auto { return true }
        let expected = colorSpace == .extendedSrgb ? CGColorSpace.extendedSRGB : CGColorSpace.extendedLinearSRGB
        guard layer.wantsExtendedDynamicRangeContent, let actual = layer.colorspace?.name else { return false }
        return CFEqual(actual, expected)
    }

    /// Returns true when this reconfigured the layer, so pacing and
    /// retained-image state can be invalidated with the same generation.
    @discardableResult
    func apply(to layer: CAMetalLayer) -> Bool {
        if matches(layer) { return false }
        if colorSpace == .auto {
            layer.pixelFormat = format
        } else {
            guard let tag = colorSpace.cgColorSpace else { return false }
            if format != layer.pixelFormat { layer.pixelFormat = format }
            MetalSurfaceHDR.apply(tag, wantsEDR: true, to: layer)
        }
        return true
    }
}
#endif
