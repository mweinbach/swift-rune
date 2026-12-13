import Foundation
#if canImport(ImageIO) && canImport(CoreGraphics)
import ImageIO
import CoreGraphics
#endif

internal protocol RasterAnimationCursor: AnyObject {
    var retainedBytes: Int { get }
    var loopCount: Int { get }
    var maxDimension: Int? { get }
    func finish(_ raw: AnimatedImageFrame, transform: ImageICCTransform?) throws -> AnimatedImageFrame
    /// Composite the next source canvas. Seeking over intermediate frames
    /// does not require applying ICC profiles, scaling or building mips.
    func nextRawFrame() throws -> AnimatedImageFrame?
}

extension RasterAnimationCursor {
    func finish(_ raw: AnimatedImageFrame, transform: ImageICCTransform?) throws -> AnimatedImageFrame {
        try ImageThumbnail.finish(raw, maxPx: maxDimension.map { UInt32(clamping: $0) }, transform: transform)
    }

    func nextFrame() throws -> AnimatedImageFrame? {
        guard let frame = try nextRawFrame() else { return nil }
        return try finish(frame, transform: nil)
    }
}

internal enum RasterAnimation {
    /// A patch is temporary straight RGBA. The composited canvas receives
    /// the sole mip pyramid after color conversion and scaling.
    static func decodePatch(_ data: Data, width: Int, height: Int) throws -> Data {
        #if canImport(ImageIO) && canImport(CoreGraphics)
        // Decode only the independent still, so ImageIO never has to retain
        // the full animation or apply the canvas profile to a partial frame.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              CGImageSourceGetCount(source) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height else {
            throw ImageError("Failed to decode animation patch")
        }
        return try DecodedImage.straightRGBA(image, byteCount: width * height * 4)
        #elseif canImport(CRuneDesktopImages)
        let (patch, frames, _) = try DesktopImageCodec.decodeFrames(data, maxDimension: nil, alive: { true })
        guard frames.count == 1, patch.width == width, patch.height == height else {
            throw ImageError("Animation patch size differs from frame rectangle")
        }
        return patch.rgba
        #else
        throw ImageError("Animation patch requires a native decoder")
        #endif
    }

    static func open(
        _ data: Data, format: AnimationScanner.Format, maxPx: UInt32?, limits: ImageLimits
    ) throws -> any RasterAnimationCursor {
        let maxDimension = maxPx.map { Int(clamping: $0) }
        switch format {
        case .gif: return try AnimatedGIF(data, maxDimension: maxDimension, limits: limits)
        case .png: return AnimatedPNG.Cursor(data, maxDimension: maxDimension, limits: limits)
        case .webp:
            #if canImport(CRuneDesktopImages) || (canImport(ImageIO) && canImport(CoreGraphics))
            return try AnimatedWebP(data, maxDimension: maxDimension, limits: limits)
            #else
            throw ImageError("WebP requires a native decoder")
            #endif
        }
    }

    static func decodeIfNeeded(
        _ data: Data, id: String, maxPx: UInt32?, limits: ImageLimits, stillOnly: Bool,
        color: ImageICCTransform.Classification, alive: () -> Bool
    ) throws -> DecodedImage? {
        let firstOnly = limits.firstFrameOnly || stillOnly
        guard firstOnly || maxPx != nil || color.transform != nil
            || limits.streamAnimationsOver != nil || limits.effectiveMaxAlloc < IMAGE_MAX_ALLOC,
              let format = AnimationScanner.sniff(data),
              let ends = AnimationScanner.scanEnds(data, format: format), !ends.isEmpty else { return nil }
        #if !canImport(CRuneDesktopImages) && !(canImport(ImageIO) && canImport(CoreGraphics))
        if format == .webp { return nil }
        #endif
        guard alive() else { throw ImageError("image decode cancelled") }
        let (w, h) = try ImageHeaderValidator.probeDimensions(
            Array(data), limits: maxPx == nil ? limits : limits.forSourceDecode
        )
        let (outW, outH) = LinearMipGenerator.scaledDimensions(width: w, height: h, maxPx: maxPx ?? 0)
        guard limits.fits(width: outW, height: outH),
              let stored = DecodedImage.animationStorage(width: outW, height: outH, generateMips: limits.mips) else {
            throw ImageError("Animation is too large")
        }
        let cap = min(limits.effectiveMaxAlloc, limits.streamAnimationsOver ?? IMAGE_MAX_ALLOC)
        let frameBytes = max(1, UInt64(outW) * UInt64(outH) * 16 / 3)
        // Swift retains straight frames for direct access in addition to the
        // atlas pyramid. Keep the existing total storage bound for those.
        let resident = stored + UInt64(MemoryLayout<AnimatedImageFrame>.stride)
        let maxFrames = min(cap / frameBytes, UInt64(LinearMipGenerator.maxDecodedBytes) / resident)
        let exceedsBudget = ends.count > 1 && UInt64(ends.count) > maxFrames
        // PNG patches receive their inherited profile when they are decoded.
        let transform = format == .png ? nil : color.transform
        guard firstOnly || exceedsBudget || transform != nil || w != outW || h != outH else { return nil }
        let cursor = try open(data, format: format, maxPx: maxPx, limits: limits)
        guard let first = try cursor.nextRawFrame() else { throw ImageError("Animation contains no frames") }
        guard alive() else { throw ImageError("image decode cancelled") }
        let poster = try cursor.finish(first, transform: transform)
        var frames = [poster]
        var stream: StreamAnimationMotion?
        if !firstOnly && !exceedsBudget {
            while frames.count < ends.count {
                guard alive() else { throw ImageError("image decode cancelled") }
                // A truncated tail still leaves its successfully decoded prefix.
                guard let raw = try? cursor.nextRawFrame() else { break }
                guard alive() else { throw ImageError("image decode cancelled") }
                frames.append(try cursor.finish(raw, transform: transform))
            }
        }
        #if !os(WASI)
        if !firstOnly, exceedsBudget, limits.streamAnimationsOver != nil {
            stream = StreamAnimationMotion(
                format: format, encodedBytes: data, maxPx: maxPx, limits: limits, iccTransform: transform,
                ends: ends, plays: cursor.loopCount > 0 ? UInt32(clamping: cursor.loopCount) : nil
            )
        }
        #endif
        return DecodedImage(
            id: id, width: poster.width, height: poster.height, mips: [],
            frames: frames, loopCount: cursor.loopCount, streamMotion: stream, gamut: color.gamut, prepared: [], generateMips: limits.mips, animationSource: true
        )
    }
}
