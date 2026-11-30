import Foundation
#if canImport(simd)
import simd
#endif

// MARK: - Global Image Constants & Per-Load Decode Limits (`rune_image::limits`, `rune_image::readback`, `rune_image::place`)

/// Largest total pixel count Rune decodes by default (`8192 × 8192`, 256 MiB as RGBA8).
public let IMAGE_MAX_PIXELS: UInt64 = UInt64(IMAGE_MAX_SIDE) * UInt64(IMAGE_MAX_SIDE)

/// Largest decoded raster buffer Rune allocates: 256 MiB.
public let IMAGE_MAX_ALLOC: UInt64 = 256 * 1024 * 1024

/// Maximum retained atlas pages when evicting unshown slots across frames (`IMAGE_ATLAS_MAX_PAGES`).
public let IMAGE_ATLAS_MAX_PAGES: Int = 16

/// Maximum retained decoded CPU pixel bytes across atlas pages (64 MiB: 16 full 1024×1024 pages).
public let IMAGE_ATLAS_MAX_BYTES: Int = 64 * 1024 * 1024

/// Maximum retained slot entries in `ImageAtlas` (`IMAGE_ATLAS_MAX_SLOTS`).
public let IMAGE_ATLAS_MAX_SLOTS: Int = 4096

/// Rows a shelf page starts with (`IMAGE_PAGE_START_ROWS`).
public let IMAGE_PAGE_START_ROWS: UInt32 = 128

/// Structured decode failure distinguishing "not found" from corrupt/oversized/unsupported errors (`rune_image::DecodeFailure`).
public struct DecodeFailure: Error, Sendable, Equatable, CustomStringConvertible {
    public let error: ImageLoadError
    public let isNotFound: Bool

    public init(_ error: ImageLoadError, isNotFound: Bool = false) {
        self.error = error
        self.isNotFound = isNotFound
    }

    public init(_ message: String, isNotFound: Bool = false) {
        self.error = ImageLoadError(message)
        self.isNotFound = isNotFound
    }

    public static func notFound(_ message: String) -> DecodeFailure {
        DecodeFailure(ImageLoadError(message), isNotFound: true)
    }

    public var description: String { error.description }
}

/// Borrowed or owned pixel data ready for off-thread PNG encoding (`rune_image::CopyPixels`).
public enum CopyPixels: Sendable, Equatable {
    /// Straight-alpha sRGB RGBA8 (`width * height * 4` bytes, rows top first).
    case straight(width: UInt32, height: UInt32, bytes: [UInt8])
    /// Mip-0 linear-premultiplied sRGB RGBA8 (`width * height * 4` bytes, rows top first)
    /// requiring `LinearMipGenerator.straightRGBA` un-premultiplication off the UI thread.
    case premulMip0(width: UInt32, height: UInt32, bytes: [UInt8])

    public var width: UInt32 {
        switch self {
        case .straight(let w, _, _), .premulMip0(let w, _, _): return w
        }
    }

    public var height: UInt32 {
        switch self {
        case .straight(_, let h, _), .premulMip0(_, let h, _): return h
        }
    }

    public var bytes: [UInt8] {
        switch self {
        case .straight(_, _, let b), .premulMip0(_, _, let b): return b
        }
    }

    /// Converts to straight-alpha sRGB RGBA8 if currently premultiplied mip-0.
    public func toStraightRGBA() -> [UInt8] {
        switch self {
        case .straight(_, _, let b):
            return b
        case .premulMip0(_, _, let b):
            return LinearMipGenerator.straightRGBA(b)
        }
    }
}

public extension ImageLimits {
    /// Rune's global raster decode limits (8192 px per side, 67,108,864 pixels, 256 MiB, eager animation).
    static func new() -> ImageLimits {
        ImageLimits(
            maxSide: IMAGE_MAX_SIDE,
            maxPixels: IMAGE_MAX_PIXELS,
            maxAlloc: IMAGE_MAX_ALLOC,
            streamAnimationsOver: nil
        )
    }

    /// Caps both image width and height to at most `maxSide` pixels (clamped to `IMAGE_MAX_SIDE` = 8192).
    func withMaxSide(_ maxSide: UInt32) -> ImageLimits {
        var copy = self
        copy.maxSide = min(maxSide, IMAGE_MAX_SIDE)
        return copy
    }

    /// Caps total decoded pixel count (`width * height`) to at most `maxPixels` (clamped to `8192 * 8192`).
    func withMaxPixels(_ maxPixels: UInt64) -> ImageLimits {
        var copy = self
        copy.maxPixels = min(maxPixels, IMAGE_MAX_PIXELS)
        return copy
    }

    /// Caps decoded raster buffer bytes to at most `maxAlloc` (clamped to 256 MiB).
    func withMaxAlloc(_ maxAlloc: UInt64) -> ImageLimits {
        var copy = self
        copy.maxAlloc = min(maxAlloc, IMAGE_MAX_ALLOC)
        return copy
    }

    /// Opts into memory-bounded animation streaming when full decoded frames exceed `bytes` (clamped to 256 MiB).
    func withStreamAnimationsOver(_ bytes: UInt64) -> ImageLimits {
        var copy = self
        copy.streamAnimationsOver = min(bytes, IMAGE_MAX_ALLOC)
        return copy
    }

    /// Clamped maximum side against Rune's global ceiling (`8192`).
    var effectiveMaxSide: UInt32 {
        min(maxSide, IMAGE_MAX_SIDE)
    }

    /// Clamped maximum alloc against Rune's global ceiling (`256 MiB`).
    var effectiveMaxAlloc: UInt64 {
        min(maxAlloc, IMAGE_MAX_ALLOC)
    }

    /// Tightest total pixel budget implied by `maxSide`, `maxPixels`, and `maxAlloc / 4`.
    var effectiveMaxPixels: UInt64 {
        let clampedSide = UInt64(effectiveMaxSide)
        let sideSq = clampedSide &* clampedSide
        let clampedPixels = min(maxPixels, IMAGE_MAX_PIXELS)
        let allocPx = effectiveMaxAlloc / 4
        return min(min(clampedPixels, sideSq), allocPx)
    }

    /// Pixel count limit for `rav1d`'s `Dav1dSettings::frame_size_limit`.
    /// Returns `nil` when the effective pixel budget is zero (caller must reject before decoding).
    var rav1dFrameSizeLimit: UInt32? {
        let px = effectiveMaxPixels
        return px == 0 ? nil : UInt32(clamping: px)
    }

    /// Whether this matches Rune's global default limits (`ImageLimits.new()`).
    var isDefault: Bool {
        effectiveMaxSide == IMAGE_MAX_SIDE
            && min(maxPixels, IMAGE_MAX_PIXELS) == IMAGE_MAX_PIXELS
            && effectiveMaxAlloc == IMAGE_MAX_ALLOC
            && streamAnimationsOver == nil
    }

    /// Returns whether `width × height` at `bytesPerPixel` fits within `maxSide`, `maxPixels`, and `maxAlloc` without overflow.
    func fits(width: UInt32, height: UInt32, bytesPerPixel: UInt64 = 4) -> Bool {
        let sideCap = effectiveMaxSide
        guard width > 0, height > 0, width <= sideCap, height <= sideCap else {
            return false
        }
        let pixels = UInt64(width) &* UInt64(height)
        guard pixels <= min(maxPixels, IMAGE_MAX_PIXELS) else {
            return false
        }
        let (bytes, overflow) = pixels.multipliedReportingOverflow(by: bytesPerPixel)
        return !overflow && bytes <= effectiveMaxAlloc
    }
}

// MARK: - Sub-Pixel / Non-Finite Safe Image Placement (`rune_image::pixels::{fit, fit_in}`)

/// Safe image placement and crop-window geometry matching `rune_image::pixels::{fit, fit_in}`.
public enum ImagePlacement: Sendable {
    /// Where an image of `size` texels draws in `rect` (`[x, y, w, h]`, device pixels) and which
    /// normalized window `[x0, y0, x1, y1]` of it shows.
    /// Safe against sub-pixel (`< 1.0`), zero, negative, and non-finite boxes (`#1610`).
    public static func fit(
        _ fit: SurfaceFit?,
        place: SurfacePlace = .centered,
        rect: SIMD4<Float>,
        size: (UInt32, UInt32)
    ) -> (rect: SIMD4<Float>, uvWindow: SIMD4<Float>) {
        fitIn(fit, place: place, rect: rect, size: size, snapWeight: 1.0)
    }

    /// Placement with continuous blend `snapWeight` between exact and pixel-snapped rest layout.
    public static func fitIn(
        _ fit: SurfaceFit?,
        place: SurfacePlace = .centered,
        rect: SIMD4<Float>,
        size: (UInt32, UInt32),
        snapWeight: Float
    ) -> (rect: SIMD4<Float>, uvWindow: SIMD4<Float>) {
        let whole = SIMD4<Float>(0, 0, 1, 1)
        let x = rect.x
        let y = rect.y
        let w = rect.z
        let h = rect.w
        let iw = Float(size.0)
        let ih = Float(size.1)
        guard let fit, iw > 0, ih > 0, w.isFinite, h.isFinite, w > 0, h > 0 else {
            return (rect, whole)
        }
        if fit == .stretch {
            return (rect, whole)
        }
        let (kx, ky) = place.share
        let u: Float
        if abs(w - w.rounded()) < 1.0 / 512.0 && abs(h - h.rounded()) < 1.0 / 512.0 && !snapWeight.isNaN {
            u = min(max(snapWeight, 0.0), 1.0)
        } else {
            u = 0.0
        }
        func blend(_ exact: SIMD4<Float>, _ snapped: SIMD4<Float>) -> SIMD4<Float> {
            if u <= 0.0 { return exact }
            if u >= 1.0 { return snapped }
            return exact + (snapped - exact) * u
        }
        func window(span: Float, share: Float) -> (Float, Float) {
            if share == 0.5 {
                return ((1.0 - span) * 0.5, (1.0 + span) * 0.5)
            }
            let a = (1.0 - span) * share
            return (a, a + span)
        }

        if place.unscaled {
            let dw = min(iw, w)
            let dh = min(ih, h)
            let sx = dw / iw
            let sy = dh / ih
            let (x0, x1) = window(span: sx, share: kx)
            let (y0, y1) = window(span: sy, share: ky)
            let exact = SIMD4<Float>(x + (w - dw) * kx, y + (h - dh) * ky, dw, dh)
            let snapped = SIMD4<Float>(x + ((w - dw) * kx).rounded(), y + ((h - dh) * ky).rounded(), dw, dh)
            return (blend(exact, snapped), SIMD4<Float>(x0, y0, x1, y1))
        }

        if fit == .fit {
            let k = min(w / iw, h / ih)
            let minW = min(w, 1.0)
            let minH = min(h, 1.0)
            let dw = min(max(iw * k, minW), w)
            let dh = min(max(ih * k, minH), h)
            let exact = SIMD4<Float>(x + (w - dw) * kx, y + (h - dh) * ky, dw, dh)
            if u <= 0.0 {
                return (exact, whole)
            }
            let sw = min(max((iw * k).rounded(), minW), w)
            let sh = min(max((ih * k).rounded(), minH), h)
            let snapped = SIMD4<Float>(x + ((w - sw) * kx).rounded(), y + ((h - sh) * ky).rounded(), sw, sh)
            return (blend(exact, snapped), whole)
        }

        let k = max(w / iw, h / ih)
        guard k > 0.0 && k.isFinite else {
            return (rect, whole)
        }
        let sx = min(max(w / (iw * k), 0.0), 1.0)
        let sy = min(max(h / (ih * k), 0.0), 1.0)
        let (x0, x1) = window(span: sx, share: kx)
        let (y0, y1) = window(span: sy, share: ky)
        return (rect, SIMD4<Float>(x0, y0, x1, y1))
    }
}
