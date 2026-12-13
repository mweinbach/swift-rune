import Foundation
import RuneRef

/// Extract the largest centered square of the upright first frame. The result is
/// exactly px × px straight-alpha RGBA8 in sRGB, suitable for icons and avatars.
/// Source decode limits remain independent of the output size and allocation.
public func rasterRGBACover(_ data: Data, px: UInt32, limits: ImageLimits = .new()) throws -> [UInt8] {
    do {
        return try RasterCover.decode(data, px: px, limits: limits)
    } catch let failure as ImageError {
        throw failure
    } catch {
        throw ImageError(String(describing: error))
    }
}

public func rasterRGBACover(_ bytes: [UInt8], px: UInt32, limits: ImageLimits = .new()) throws -> [UInt8] {
    try rasterRGBACover(Data(bytes), px: px, limits: limits)
}

extension ImageCache {
    /// The raster counterpart of svgRgbaCover.
    public static func rasterRgbaCover(_ data: Data, px: UInt32, limits: ImageLimits = .new()) throws -> [UInt8] {
        try rasterRGBACover(data, px: px, limits: limits)
    }
}

internal enum RasterCover {
    static func decode(_ data: Data, px: UInt32, limits: ImageLimits) throws -> [UInt8] {
        guard px != 0 else { throw ImageError("invalid raster cover size") }
        guard limits.fits(width: px, height: px), px <= IMAGE_MAX_SIDE else {
            throw ImageError("image exceeds pixel budget")
        }
        guard !data.isEmpty else { throw ImageError("empty image input") }
        guard !ImageCache.isSVGContent(data) else {
            throw ImageError("SVG images are not raster images. Use svgRgbaCover instead.")
        }
        guard !data.starts(with: KTX2Codec.signature) else {
            throw ImageError("KTX2 block-compressed textures are not supported by rasterRGBACover")
        }

        let limits = limits.withFirstFrameOnly(true).withMips(false).withGpuOnly(false)
        let source = limits.forSourceDecode
        let data = try IconContainer.image(data, limits: source)
        let plan = try RasterDecodePlan(data, maxPx: px, limits: limits)
        let png = data.starts(with: IconContainer.pngSignature)
        let animatedPNG = png && AnimatedPNG.isAnimated(data)
        var maxDimension: Int?
        if !animatedPNG {
            // Some native PNG readers expand gray to RGB across the full width.
            // With a tight byte limit, expand only the selected columns instead.
            let cropBeforeExpansion = png && UInt64(plan.width) * 4 > limits.maxSourceAlloc
                && data.dropFirst(24).first == 8
            if !cropBeforeExpansion, let result = try plan.decodeScaledCover(data, px: px, limits: limits) {
                return result
            }
            if png {
                do {
                    return try pngRows(data, px: px, plan: plan, limits: limits)
                } catch PortablePNG.Error.unsupportedFormat {
                    // Adam7 and extended pixel formats use the platform codec.
                }
            }
            #if canImport(ImageIO) && canImport(CoreGraphics)
            if data.starts(with: [0xff, 0xd8]) {
                let short = min(plan.width, plan.height)
                for divisor: UInt32 in [8, 4, 2] where (short + divisor - 1) / divisor >= px {
                    let width = (plan.width + divisor - 1) / divisor
                    let height = (plan.height + divisor - 1) / divisor
                    guard limits.sourceFitsAlloc(width: width, height: height) else {
                        throw ImageError("image exceeds source allocation budget")
                    }
                    maxDimension = Int(max(width, height))
                    break
                }
            }
            #endif
        }
        let decoded = try DecodedImage.decode(data: data, id: "cover", maxDimension: maxDimension,
                                              limits: source, stillOnly: true)
        guard let frame = decoded.frames.first else {
            guard let rgba = decoded.toRGBA() else { throw ImageError("image contains no frames") }
            return try finish(width: rgba.0, height: rgba.1, rgba: rgba.2, gamut: .srgb, px: px)
        }
        // The APNG compositor combines patches in sensor coordinates. Native
        // still-image readers and the animated WebP cursor already orient once.
        let upright = try RasterDecodePlan.applyOrientation(
            width: frame.width, height: frame.height, rgba: Array(frame.rgba),
            orientation: animatedPNG ? plan.orientation : 1
        )
        return try finish(width: upright.width, height: upright.height, rgba: upright.rgba, gamut: decoded.gamut, px: px)
    }

    /// For an odd number of discarded columns or rows, the extra pixel must
    /// come off the far edge after applying the EXIF transform.
    static func sensorOrigin(_ width: UInt32, _ height: UInt32, orientation: UInt8) -> SIMD2<UInt32> {
        if width > height {
            let flipped = orientation == 2 || orientation == 3 || orientation == 7 || orientation == 8
            return SIMD2((width - height + (flipped ? 1 : 0)) / 2, 0)
        }
        let flipped = orientation == 3 || orientation == 4 || orientation == 6 || orientation == 7
        return SIMD2(0, (height - width + (flipped ? 1 : 0)) / 2)
    }

    private static func pngRows(
        _ data: Data, px: UInt32, plan: RasterDecodePlan, limits: ImageLimits
    ) throws -> [UInt8] {
        let w = plan.width, h = plan.height
        let side = min(w, h)
        let large = side > px && (max(w, h) >= 2048 && side >= 4 * px
            || !limits.sourceFitsAlloc(width: w, height: h))
        guard large || limits.sourceFitsAlloc(width: w, height: h) else {
            throw ImageError("image exceeds source allocation budget")
        }
        let size = large ? px : side
        let origin = sensorOrigin(w, h, orientation: plan.orientation)
        let first = Int(origin.x)
        var filter: ImageRowDownsampler?
        var square = [UInt8]()
        if !large { square.reserveCapacity(Int(side) * Int(side) * 4) }
        var y: UInt32 = 0
        try PortablePNG.decodeRows(data, width: Int(w), height: Int(h),
                                   maxRowBytes: Int(clamping: limits.maxSourceAlloc),
                                   columns: first..<(first + Int(side)), rgbWhenOpaque: large) { pixels in
            defer { y += 1 }
            guard y >= origin.y, y - origin.y < side else { return }
            let opaque = pixels.count == Int(side) * 3
            if large, filter == nil {
                filter = try ImageRowDownsampler(
                    width: side, height: side, targetWidth: px, targetHeight: px, opaque: opaque
                )
            }
            if let transform = plan.color.transform {
                var converted = Array(pixels)
                if opaque { transform.applyRGB(&converted) } else { transform.applyRGBA(&converted) }
                if let filter { try converted.withUnsafeBufferPointer { try filter.push($0) } }
                else { square.append(contentsOf: converted) }
            } else if let filter {
                try filter.push(pixels)
            } else {
                square.append(contentsOf: pixels)
            }
        }
        if let filter { square = try filter.finish() }
        let upright = try RasterDecodePlan.applyOrientation(
            width: size, height: size, rgba: square, orientation: plan.orientation
        )
        return try finish(width: size, height: size, rgba: upright.rgba, gamut: plan.color.gamut, px: px)
    }

    static func finish(
        width: UInt32, height: UInt32, rgba: [UInt8], gamut: ColorGamut, px: UInt32
    ) throws -> [UInt8] {
        guard width > 0, height > 0, rgba.count.isMultiple(of: 4),
              UInt64(width) * UInt64(height) == UInt64(rgba.count / 4) else {
            throw ImageError("invalid raster cover source")
        }
        let side = min(width, height)
        var crop: [UInt8]
        if width == height { crop = rgba }
        else {
            let x = Int(width - side) / 2, top = Int(height - side) / 2, size = Int(side)
            crop = []
            crop.reserveCapacity(size * size * 4)
            for y in top..<(top + size) {
                let start = (y * Int(width) + x) * 4
                crop.append(contentsOf: rgba[start..<(start + size * 4)])
            }
        }
        crop = gamut.straightSRGB(crop)
        if side == px { return crop }
        if side > px {
            let filter = try ImageRowDownsampler(
                width: side, height: side, targetWidth: px, targetHeight: px, opaque: false
            )
            return try crop.withUnsafeBufferPointer { try filter.resample($0) }
        }
        return enlarge(crop, side: Int(side), target: Int(px))
    }

    /// Bilinear interpolation at pixel centers in linear light. Associate
    /// color with opacity for the four taps only, avoiding hidden-color fringes.
    private static func enlarge(_ source: [UInt8], side: Int, target: Int) -> [UInt8] {
        let taps: [(Int, Int, Double)] = (0..<target).map { i in
            let t = max(0, min(Double(side - 1), (Double(i) + 0.5) * Double(side) / Double(target) - 0.5))
            let low = Int(t)
            return (low, min(low + 1, side - 1), t - Double(low))
        }
        let linear = LinearMipGenerator.srgbToLinearTable.map(Double.init)
        func sample(_ x: Int, _ y: Int, _ weight: Double) -> SIMD4<Double> {
            let index = (y * side + x) * 4
            let factor = (Double(source[index + 3]) / 255) * weight
            return SIMD4(linear[Int(source[index])], linear[Int(source[index + 1])],
                         linear[Int(source[index + 2])], 1) * factor
        }
        var out = [UInt8]()
        out.reserveCapacity(target * target * 4)
        for (y0, y1, fy) in taps {
            for (x0, x1, fx) in taps {
                var sum = sample(x0, y0, (1 - fx) * (1 - fy))
                sum += sample(x1, y0, fx * (1 - fy))
                sum += sample(x0, y1, (1 - fx) * fy)
                sum += sample(x1, y1, fx * fy)
                // Match the row filter's normalized Float quantization, including half-byte ties.
                let alpha = UInt8(clamping: Int((Float(sum.w) * 255).rounded()))
                if alpha == 0 { out.append(contentsOf: [0, 0, 0, 0]) }
                else {
                    let inverse = 1 / sum.w
                    for channel in 0..<3 { out.append(LinearMipGenerator.linearToSrgb(Float(sum[channel] * inverse))) }
                    out.append(alpha)
                }
            }
        }
        return out
    }
}
