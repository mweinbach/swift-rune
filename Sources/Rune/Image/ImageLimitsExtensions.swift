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
public let IMAGE_ATLAS_MAX_PAGES: Int = 10

/// Maximum retained decoded CPU pixel bytes across atlas pages (40 MiB for 10 full 1024×1024 pages).
public let IMAGE_ATLAS_MAX_BYTES: Int = 40 * 1024 * 1024

/// Maximum retained slot entries in `ImageAtlas` (`IMAGE_ATLAS_MAX_SLOTS`).
public let IMAGE_ATLAS_MAX_SLOTS: Int = 2560

/// Rows a shelf page starts with (`IMAGE_PAGE_START_ROWS`).
public let IMAGE_PAGE_START_ROWS: UInt32 = 64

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

    func withMaxSourceSide(_ side: UInt32) -> Self {
        var copy = self
        copy.maxSourceSide = side
        return copy
    }

    func withMaxSourcePixels(_ pixels: UInt64) -> Self {
        var copy = self
        copy.maxSourcePixels = pixels
        return copy
    }

    func withMaxSourceAlloc(_ bytes: UInt64) -> Self {
        var copy = self
        copy.maxSourceAlloc = bytes
        return copy
    }

    func withMips(_ enabled: Bool) -> Self {
        var copy = self
        copy.mips = enabled
        return copy
    }

    func withGpuOnly(_ enabled: Bool) -> Self {
        var copy = self
        copy.gpuOnly = enabled
        return copy
    }

    func withGPUOnly(_ enabled: Bool) -> Self { withGpuOnly(enabled) }

    func withFirstFrameOnly(_ enabled: Bool) -> Self {
        var copy = self
        copy.firstFrameOnly = enabled
        return copy
    }

    func sourceFitsDimensions(width: UInt32, height: UInt32) -> Bool {
        width > 0 && height > 0 && width <= maxSourceSide && height <= maxSourceSide
            && UInt64(width) * UInt64(height) <= maxSourcePixels
    }

    func sourceFitsAlloc(width: UInt32, height: UInt32, bytesPerPixel: UInt64 = 4) -> Bool {
        guard sourceFitsDimensions(width: width, height: height) else { return false }
        let (size, overflow) = (UInt64(width) * UInt64(height)).multipliedReportingOverflow(by: bytesPerPixel)
        return !overflow && size <= maxSourceAlloc
    }

    /// Opts into memory-bounded animation streaming when full decoded frames exceed `bytes` (clamped to 256 MiB).
    func withStreamAnimationsOver(_ bytes: UInt64) -> ImageLimits {
        var copy = self
        copy.streamAnimationsOver = min(bytes, IMAGE_MAX_ALLOC)
        return copy
    }

    /// Clamped maximum side against Rune's global ceiling (`8192`).
    var effectiveMaxSide: UInt32 {
        usesSourceBudget ? maxSide : min(maxSide, IMAGE_MAX_SIDE)
    }

    /// Clamped maximum alloc against Rune's global ceiling (`256 MiB`).
    var effectiveMaxAlloc: UInt64 {
        usesSourceBudget ? maxAlloc : min(maxAlloc, IMAGE_MAX_ALLOC)
    }

    /// Tightest total pixel budget implied by `maxSide`, `maxPixels`, and `maxAlloc / 4`.
    var effectiveMaxPixels: UInt64 {
        let clampedSide = UInt64(effectiveMaxSide)
        let sideSq = clampedSide &* clampedSide
        let clampedPixels = usesSourceBudget ? maxPixels : min(maxPixels, IMAGE_MAX_PIXELS)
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
            && maxSourceSide == IMAGE_MAX_SIDE
            && maxSourcePixels == IMAGE_MAX_PIXELS
            && maxSourceAlloc == IMAGE_MAX_ALLOC
            && streamAnimationsOver == nil && !firstFrameOnly && mips && !gpuOnly
    }

    /// Returns whether `width × height` at `bytesPerPixel` fits within `maxSide`, `maxPixels`, and `maxAlloc` without overflow.
    func fits(width: UInt32, height: UInt32, bytesPerPixel: UInt64 = 4) -> Bool {
        let sideCap = effectiveMaxSide
        guard width > 0, height > 0, width <= sideCap, height <= sideCap else {
            return false
        }
        let pixels = UInt64(width) &* UInt64(height)
        guard pixels <= (usesSourceBudget ? maxPixels : min(maxPixels, IMAGE_MAX_PIXELS)) else {
            return false
        }
        let (bytes, overflow) = pixels.multipliedReportingOverflow(by: bytesPerPixel)
        return !overflow && bytes <= effectiveMaxAlloc
    }
}
