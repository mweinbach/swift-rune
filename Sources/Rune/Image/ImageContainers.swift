import Foundation

/// Extract a PNG representation only after checking the entire ICNS directory.
/// A malformed trailing entry invalidates the container even if an earlier
/// entry happened to contain a decodable image.
enum IconContainer {
    static let signature = Array("icns".utf8)
    static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]

    static func image(_ data: Data, limits: ImageLimits) throws -> Data {
        guard data.starts(with: signature) else { return data }
        let invalid = ImageLoadError("invalid ICNS container or no supported PNG representation")
        let best: Range<Int>? = try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func size(_ offset: Int) -> UInt32 {
                let high = UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                return high | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
            }
            guard bytes.count >= 8, Int(exactly: size(4)) == bytes.count else { throw invalid }
            var start = 8
            var largest: Range<Int>?
            var area: UInt64 = 0
            var sawPNG = false
            while start < bytes.count {
                guard bytes.count - start >= 8, let count = Int(exactly: size(start + 4)),
                      count >= 8, count <= bytes.count - start else { throw invalid }
                let body = (start + 8)..<(start + count)
                if bytes[body].starts(with: pngSignature) {
                    sawPNG = true
                    if body.count >= 24 {
                        let width = size(body.lowerBound + 16)
                        let height = size(body.lowerBound + 20)
                        let candidate = UInt64(width) * UInt64(height)
                        if candidate > area, limits.fits(width: width, height: height) {
                            largest = body
                            area = candidate
                        }
                    }
                }
                start += count
            }
            if largest == nil {
                #if canImport(ImageIO)
                // Swift also supports older Apple icon families with native
                // representations only. ImageIO applies the same source limits.
                if !sawPNG && bytes.count > 8 { return nil }
                #endif
                throw invalid
            }
            return largest
        }
        guard let best else { return data }
        let offset = data.startIndex
        return data.subdata(in: (offset + best.lowerBound)..<(offset + best.upperBound))
    }
}

/// Decode a PNG strike or icon into unassociated, standard sRGB bytes.
public func pngRGBA8(_ data: Data) throws -> (width: UInt32, height: UInt32, rgba: [UInt8]) {
    guard data.starts(with: IconContainer.pngSignature) else { throw ImageLoadError("invalid PNG signature") }
    let image = try DecodedImage.decode(data: data, id: "png", stillOnly: true)
    if let first = image.frames.first {
        return (first.width, first.height, image.gamut.straightSRGB(Array(first.rgba)))
    }
    guard let pixels = image.toRGBA() else { throw ImageLoadError("PNG has no pixels") }
    return pixels
}

/// Failable PNG decoding for callers which can fall back to another glyph representation.
public func pngRGBABytes(_ data: Data) -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
    try? pngRGBA8(data)
}

extension ImageCache {
    /// Read a font through the same local URL validation and bounded handle used for images.
    public static func fontFile(_ url: String) throws(ImageLoadError) -> Data {
        let path = try filePath(for: url).get()
        do { return try readRegularFile(URL(fileURLWithPath: path)) }
        catch { throw error.error }
    }
}
