import Foundation
#if canImport(CRuneDesktopImages) && !os(macOS)
import CRuneDesktopImages
#endif

/// Header preflight is shared with browser and ImageIO builds. Native desktop
/// decoders use exact preflight dimensions, including the larger source limits
/// when the caller has requested a scaled thumbnail.
internal enum ModernImageCodec: Sendable {
    case avif
    case jpegXL

    static func workingMemoryBudget(width: UInt32, height: UInt32) -> Int {
        let pixels = UInt64(width) * UInt64(height)
        let cap: UInt64 = 4 * 1024 * 1024 * 1024
        let bytes = 16 * 1024 * 1024 + min(cap / 64, pixels) * 64
        return Int(clamping: min(bytes, cap))
    }

    #if canImport(CRuneDesktopImages) && !os(macOS)
    private var code: Int32 {
        Int32(self == .avif ? RUNE_IMAGE_AVIF : RUNE_IMAGE_JXL)
    }

    var hasSystemDecoder: Bool { rune_image_modern_available(code) != 0 }
    #endif

    func decode(
        _ data: Data, id: String, plan: RasterDecodePlan, limits: ImageLimits, alive: () -> Bool
    ) throws -> DecodedImage? {
        #if canImport(CRuneDesktopImages) && !os(macOS)
        let working = Self.workingMemoryBudget(width: plan.width, height: plan.height)
        let pixels = UInt64(plan.width) * UInt64(plan.height)
        guard pixels > 0, pixels <= UInt64(Int.max / 4) else {
            throw ImageError("image exceeds pixel budget")
        }
        let byteCount = Int(pixels) * 4
        guard let allocation = malloc(byteCount) else { throw ImageError("image exceeds memory budget") }
        var w = plan.width
        var h = plan.height
        let status = data.withUnsafeBytes { input in
            rune_image_decode_modern(
                code, input.bindMemory(to: UInt8.self).baseAddress, input.count,
                &w, &h, working, allocation.assumingMemoryBound(to: UInt8.self), byteCount
            )
        }
        guard status == 1 else {
            free(allocation)
            // A platform codec may be available without an optional system library.
            if status == -1 { return nil }
            throw ImageError(self == .avif ? "invalid AVIF image" : "invalid JPEG XL image")
        }
        let bytes = Data(bytesNoCopy: allocation, count: byteCount, deallocator: .free)
        guard alive() else { throw ImageError("image decode cancelled") }
        let orientation = self == .avif ? plan.orientation : 1
        let transposed = (w != plan.width) != (orientation >= 5)
        let tw = transposed ? plan.targetHeight : plan.targetWidth
        let th = transposed ? plan.targetWidth : plan.targetHeight
        guard limits.fits(width: tw, height: th) else { throw ImageError("image exceeds pixel budget") }
        let output: Data
        if plan.isScaled || plan.color.transform != nil || orientation != 1 {
            var rgba = Array(bytes)
            plan.color.transform?.applyRGBA(&rgba)
            if orientation != 1 {
                (w, h, rgba) = try RasterDecodePlan.applyOrientation(width: w, height: h, rgba: rgba,
                                                                     orientation: orientation)
            }
            if plan.isScaled {
                do {
                    (_, _, rgba) = try LinearMipGenerator.downsampleRGBATo(
                        width: w, height: h, bytes: rgba, targetWidth: tw, targetHeight: th,
                        maxSourceSide: limits.maxSourceSide
                    )
                } catch let error as ImageLoadError {
                    throw ImageError(error.message)
                }
            }
            output = Data(rgba)
        } else {
            output = bytes
        }
        guard alive() else { throw ImageError("image decode cancelled") }
        let frame = AnimatedImageFrame(decodedWidth: tw, height: th, rgba: output, durationSeconds: 0.1)
        return DecodedImage(id: id, width: tw, height: th, mips: [], frames: [frame], gamut: .srgb, generateMips: limits.mips)
        #else
        return nil
        #endif
    }
}
