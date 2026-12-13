import Foundation
#if os(Linux) && canImport(CRuneDesktopImages)
import CRuneDesktopImages
#endif

/// Checks the encoded dimensions separately from the output, preserving the native
/// decoder for formats with platform-specific extensions such as ICNS and HEIF.
internal struct RasterDecodePlan {
    let width: UInt32
    let height: UInt32
    let targetWidth: UInt32
    let targetHeight: UInt32
    let orientation: UInt8
    let color: ImageICCTransform.Classification
    let modern: ModernImageCodec?
    private let png: Bool
    private let jpeg: Bool
    private let webP: Bool
    private let explicitCICP: Bool

    init(_ data: Data, maxPx: UInt32?, limits: ImageLimits) throws {
        let bytes = Array(data)
        png = bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        jpeg = bytes.starts(with: [255, 216])
        webP = bytes.count >= 12 && bytes.starts(with: "RIFF".utf8) && bytes[8..<12].elementsEqual("WEBP".utf8)
        let avif = AvifLimits.ftypBrand(bytes)
        let jxl = bytes.starts(with: [255, 10]) || bytes.starts(with: ImageHeaderValidator.jxlContainerSig)
        modern = avif == .still ? .avif : (jxl ? .jpegXL : nil)
        let known = png || jpeg || webP || jxl || avif != nil || ImageHeaderValidator.isICO(bytes) ||
            bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) || bytes.starts(with: "BM".utf8)
        let validation: ImageLimits
        if maxPx == nil { validation = limits }
        else if png || jpeg { validation = limits.forWebScaledPreflight }
        else { validation = limits.forSourceDecode }
        let profile: Data?
        if avif == .still {
            let info = try AvifLimits.inspectWithDimensions(bytes, limits: validation)
            (width, height) = info.dimensions
            profile = info.icc
        } else if known {
            (width, height) = try ImageHeaderValidator.probeDimensions(bytes, limits: validation)
            profile = ImageICCTransform.extractEmbeddedProfile(bytes)
        } else {
            (width, height) = (0, 0)
            profile = nil
        }
        (targetWidth, targetHeight) = LinearMipGenerator.scaledDimensions(
            width: width, height: height, maxPx: maxPx ?? 0
        )
        if known && !limits.fits(width: targetWidth, height: targetHeight) {
            throw ImageError("image exceeds pixel budget")
        }
        if avif == .still { orientation = AvifLimits.orientation(bytes)?.code ?? 1 }
        else { orientation = png || jpeg ? RasterProbe(bytes).exifOrientation : 1 }
        let cicp = png ? ImageICCTransform.pngCICPGamut(bytes) : nil
        explicitCICP = cicp != nil
        if avif == .still {
            // AVIF and JPEG XL are always exported as straight-alpha sRGB.
            color = .init(gamut: .srgb, transform: profile.flatMap(ImageICCTransform.toSRGB))
        } else {
            color = ImageICCTransform.classify(icc: profile, cicp: cicp)
        }
    }

    var pngOrientation: UInt8 { png ? orientation : 1 }
    var canUseNativeResize: Bool { isScaled && (png || jpeg) }

    var isScaled: Bool { width != targetWidth || height != targetHeight }

    func validateFallback(limits: ImageLimits) throws {
        if width > 0 && !limits.sourceFitsAlloc(width: width, height: height) {
            throw ImageError("image exceeds source allocation budget")
        }
    }

    /// Host codecs normally color-convert into sRGB. When a source can be stored in
    /// its declared gamut, remove the conversion metadata from the decoder input only.
    /// The cache key continues to hash the original encoded bytes and limits.
    func nativeInput(_ data: Data) -> Data {
        guard color.gamut != .srgb || explicitCICP else { return data }
        let bytes = Array(data)
        if png {
            var out = Data(bytes.prefix(8))
            var pos = 8
            while bytes.count - pos >= 12 {
                let count = bytes[pos..<(pos + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard let size = Int(exactly: count), size <= bytes.count - pos - 12 else { return data }
                let type = String(decoding: bytes[(pos + 4)..<(pos + 8)], as: UTF8.self)
                if type == "IDAT" { break }
                if !["iCCP", "cICP", "sRGB", "cHRM", "gAMA"].contains(type) {
                    out.append(contentsOf: bytes[pos..<(pos + 12 + size)])
                }
                pos += 12 + size
            }
            out.append(contentsOf: bytes[pos...])
            return out
        }
        if jpeg {
            var out = Data(bytes.prefix(2))
            var pos = 2
            while pos < bytes.count && bytes[pos] == 255 {
                let start = pos
                while pos < bytes.count && bytes[pos] == 255 { pos += 1 }
                guard pos < bytes.count else { return data }
                let marker = bytes[pos]
                pos += 1
                if marker == 0xda || marker == 0xd9 {
                    pos = start
                    break
                }
                if marker == 1 || (0xd0...0xd8).contains(marker) {
                    out.append(contentsOf: bytes[start..<pos])
                    continue
                }
                guard bytes.count - pos >= 2 else { return data }
                let size = Int(bytes[pos]) << 8 | Int(bytes[pos + 1])
                guard size >= 2, size <= bytes.count - pos else { return data }
                let end = pos + size
                if marker != 0xe2 || !bytes[(pos + 2)..<end].starts(with: "ICC_PROFILE\0".utf8) {
                    out.append(contentsOf: bytes[start..<end])
                }
                pos = end
            }
            out.append(contentsOf: bytes[pos...])
            return out
        }
        if webP, bytes.count >= 30, bytes[12..<16].elementsEqual("VP8X".utf8) {
            var out = Data(bytes.prefix(12))
            var pos = 12
            while let chunk = ImageHeaderValidator.readRiffChunk(bytes, start: pos, end: bytes.count) {
                if !bytes[pos..<(pos + 4)].elementsEqual("ICCP".utf8) {
                    out.append(contentsOf: bytes[pos..<chunk.next])
                }
                pos = chunk.next
            }
            guard out.count >= 30, let size = UInt32(exactly: out.count - 8) else { return data }
            out[20] &= ~UInt8(0x20)
            withUnsafeBytes(of: size.littleEndian) { out.replaceSubrange(4..<8, with: $0) }
            return out
        }
        return data
    }

    func decodeScaled(
        _ data: Data, id: String, limits: ImageLimits, alive: () -> Bool
    ) throws -> DecodedImage? {
        guard isScaled, png || jpeg,
              let output = try decodeRows(data, limits: limits, cover: nil, alive: alive) else { return nil }
        let frame = AnimatedImageFrame(
            width: output.width, height: output.height, rgba: Data(output.rgba), durationSeconds: 0.1
        )
        return DecodedImage(
            id: id, width: output.width, height: output.height, mips: [], frames: [frame],
            gamut: color.gamut, generateMips: limits.mips
        )
    }

    /// JPEG's IDCT scale must still cover the shorter side. PNG can skip the
    /// outside strips entirely, retaining only a row and the final thumbnail.
    func decodeScaledCover(_ data: Data, px: UInt32, limits: ImageLimits) throws -> [UInt8]? {
        let short = min(width, height)
        guard short > px else { return nil }
        if png {
            let bigShrink = max(width, height) >= 2048 && short >= 4 * px
            if !bigShrink && limits.sourceFitsAlloc(width: width, height: height) { return nil }
        } else if !jpeg { return nil }
        guard let scaled = try decodeRows(data, limits: limits, cover: px, alive: { true }) else { return nil }
        // Keep source gamut during PNG area filtering. JPEG rows are converted
        // after IDCT and before any further reduction of the cropped square.
        return jpeg ? scaled.rgba : color.gamut.straightSRGB(scaled.rgba)
    }

    private func decodeRows(
        _ data: Data, limits: ImageLimits, cover: UInt32?, alive: () -> Bool
    ) throws -> (width: UInt32, height: UInt32, rgba: [UInt8])? {
        #if os(Linux) && canImport(CRuneDesktopImages)
        return try withoutActuallyEscaping(alive) { alive in
            let rows = DecodeRows(plan: self, cover: cover, maxAlloc: limits.maxSourceAlloc, alive: alive)
            let targetWidth = cover ?? self.targetWidth
            let targetHeight = cover ?? self.targetHeight
            var diagnostic = [CChar](repeating: 0, count: 256)
            let capacity = diagnostic.count
            let result = data.withUnsafeBytes { bytes in
                rune_image_decode_rows(
                    bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count,
                    width, height, targetWidth, targetHeight, limits.maxSourceAlloc, {
                        context, w, h, channels, pixels, count in
                        guard let context, let pixels else { return 0 }
                        let rows = Unmanaged<DecodeRows>.fromOpaque(context).takeUnretainedValue()
                        do {
                            try rows.consume(w, h, channels, UnsafeBufferPointer(start: pixels, count: count))
                            return 1
                        } catch {
                            rows.error = error
                            return 0
                        }
                    }, Unmanaged.passUnretained(rows).toOpaque(), &diagnostic, capacity
                )
            }
            if result < 0 { return nil }
            if let error = rows.error { throw error }
            guard result > 0, let filter = rows.filter else {
                let message = String(decoding: diagnostic.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                throw ImageError(message.isEmpty ? "Scaled decoder returned no rows" : message)
            }
            guard alive() else { throw ImageError("image decode cancelled") }
            return try Self.applyOrientation(
                width: targetWidth, height: targetHeight, rgba: filter.finish(), orientation: orientation
            )
        }
        #else
        return nil
        #endif
    }

    #if os(Linux) && canImport(CRuneDesktopImages)
    private final class DecodeRows {
        let plan: RasterDecodePlan
        let alive: () -> Bool
        var filter: ImageRowDownsampler?
        var error: Error?

        let cover: UInt32?
        let maxAlloc: UInt64
        var row: UInt32 = 0
        private var crop = SIMD2<UInt32>.zero

        init(plan: RasterDecodePlan, cover: UInt32?, maxAlloc: UInt64, alive: @escaping () -> Bool) {
            self.plan = plan
            self.cover = cover
            self.maxAlloc = maxAlloc
            self.alive = alive
        }

        func consume(_ width: UInt32, _ height: UInt32, _ channels: Int32, _ samples: UnsafeBufferPointer<UInt8>) throws {
            let side = min(width, height)
            let toSRGB = cover != nil && plan.jpeg && plan.color.gamut != .srgb
            if filter == nil {
                if cover != nil {
                    if plan.jpeg, UInt64(width) * UInt64(height) > maxAlloc / 4 {
                        throw ImageError("JPEG exceeds source allocation budget")
                    }
                    crop = RasterCover.sensorOrigin(width, height, orientation: plan.orientation)
                }
                filter = try ImageRowDownsampler(
                    width: cover == nil ? width : side, height: cover == nil ? height : side,
                    targetWidth: cover ?? plan.targetWidth, targetHeight: cover ?? plan.targetHeight,
                    opaque: channels == 3 && !toSRGB
                )
            }
            defer { row += 1 }
            if cover != nil, row < crop.y || row - crop.y >= side { return }
            let start = Int(crop.x) * Int(channels)
            let count = Int(cover == nil ? width : side) * Int(channels)
            guard start + count <= samples.count else { throw ImageError("Incomplete image row") }
            let samples = UnsafeBufferPointer(rebasing: samples[start..<(start + count)])
            guard let filter else { throw ImageError("Missing row filter") }
            if filter.rowsFed.isMultiple(of: 64) && !alive() { throw ImageError("image decode cancelled") }
            if toSRGB {
                var rgba = [UInt8]()
                rgba.reserveCapacity(Int(side) * 4)
                for i in stride(from: 0, to: samples.count, by: Int(channels)) {
                    rgba.append(contentsOf: samples[i..<(i + 3)])
                    rgba.append(255)
                }
                let row = plan.color.gamut.straightSRGB(rgba)
                try row.withUnsafeBufferPointer { try filter.push($0) }
            } else if let transform = plan.color.transform {
                var row = Array(samples)
                if channels == 3 { transform.applyRGB(&row) } else { transform.applyRGBA(&row) }
                try row.withUnsafeBufferPointer { try filter.push($0) }
            } else {
                try filter.push(samples)
            }
        }
    }
    #endif

    /// Map the encoded raster into upright coordinates after filtering. The same
    /// eight EXIF transforms apply to JPEG and PNG eXIf records.
    static func applyOrientation(
        width: UInt32, height: UInt32, rgba: [UInt8], orientation: UInt8
    ) throws -> (width: UInt32, height: UInt32, rgba: [UInt8]) {
        guard width > 0, height > 0, rgba.count.isMultiple(of: 4),
              UInt64(width) * UInt64(height) == UInt64(rgba.count / 4) else {
            throw ImageError("RGBA image dimensions or byte length are invalid")
        }
        guard (2...8).contains(orientation) else { return (width, height, rgba) }
        let w = Int(width), h = Int(height)
        let outWidth = orientation >= 5 ? h : w
        var out = [UInt8](repeating: 0, count: rgba.count)
        for y in 0..<h {
            for x in 0..<w {
                let to: (Int, Int)
                switch orientation {
                case 2: to = (w - 1 - x, y)
                case 3: to = (w - 1 - x, h - 1 - y)
                case 4: to = (x, h - 1 - y)
                case 5: to = (y, x)
                case 6: to = (h - 1 - y, x)
                case 7: to = (h - 1 - y, w - 1 - x)
                default: to = (y, w - 1 - x)
                }
                let src = (y * w + x) * 4
                let dst = (to.1 * outWidth + to.0) * 4
                for c in 0..<4 { out[dst + c] = rgba[src + c] }
            }
        }
        return (UInt32(outWidth), orientation >= 5 ? width : height, out)
    }
}
