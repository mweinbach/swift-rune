import Foundation

/// Convert the composited canvas to the working gamut before filtering.
internal enum ImageThumbnail {
    static func size(width: Int, height: Int, maxDimension: Int?) -> (width: Int, height: Int) {
        let (w, h) = LinearMipGenerator.scaledDimensions(
            width: UInt32(width), height: UInt32(height), maxPx: UInt32(clamping: maxDimension ?? 0)
        )
        return (Int(w), Int(h))
    }

    static func finish(
        _ frame: AnimatedImageFrame, maxPx: UInt32?, transform: ImageICCTransform?
    ) throws -> AnimatedImageFrame {
        try finish(frame, maxPx: maxPx, transform: transform, orientation: 1) { $1.applyRGBA(&$0) }
    }

    /// Work in encoded coordinates until the entire canvas has been filtered.
    /// Rotating only the output avoids a full-size second canvas for thumbnails.
    static func finish(
        _ frame: AnimatedImageFrame, maxPx: UInt32?, transform: ImageICCTransform?, orientation: UInt8,
        convert: (inout [UInt8], ImageICCTransform) -> Void
    ) throws -> AnimatedImageFrame {
        let (w, h) = LinearMipGenerator.scaledDimensions(
            width: frame.width, height: frame.height, maxPx: maxPx ?? 0
        )
        let resize = w != frame.width || h != frame.height
        guard resize || transform != nil || orientation != 1 else { return frame }

        func filtered(_ bytes: UnsafeBufferPointer<UInt8>) throws -> [UInt8] {
            let filter = try ImageRowDownsampler(
                width: frame.width, height: frame.height, targetWidth: w, targetHeight: h, opaque: false
            )
            return try filter.resample(bytes)
        }

        let rgba: [UInt8]
        if let transform {
            var bytes = Array(frame.rgba)
            convert(&bytes, transform)
            rgba = resize ? try bytes.withUnsafeBufferPointer(filtered) : bytes
        } else if resize {
            rgba = try frame.rgba.withUnsafeBytes { try filtered($0.bindMemory(to: UInt8.self)) }
        } else {
            rgba = Array(frame.rgba)
        }
        let upright = try RasterDecodePlan.applyOrientation(width: w, height: h, rgba: rgba, orientation: orientation)
        return AnimatedImageFrame(
            width: upright.width, height: upright.height, rgba: Data(upright.rgba),
            durationSeconds: frame.durationSeconds
        )
    }
}
