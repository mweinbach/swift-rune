import Foundation

/// Converts decoded NV12, P010, packed byte and half-float pictures into upright
/// opaque sRGB thumbnails. The orientation always maps output to coded pixels.
public enum VideoNV12Converter {
    private static let lutSteps = 4096
    private static let bt709ToSRGB: [UInt8] = (0...lutSteps).map {
        let x = Float($0) / Float(lutSteps)
        return quantize(ByteFrame.bt709ToSRGB(x))
    }

    @inline(__always)
    private static func quantize(_ x: Float) -> UInt8 {
        guard x > 0 else { return 0 }
        return x >= 1 ? 255 : UInt8((x * 255).rounded())
    }

    @inline(__always)
    private static func lookup(_ x: Float) -> UInt8 {
        bt709ToSRGB[Int((min(1, max(0, x)) * Float(lutSteps)).rounded())]
    }

    @inline(__always)
    private static func encode(_ rgb: SIMD3<Float>, color: SurfaceColorInfo, hdr: SIMD4<Float>) -> SIMD4<UInt8> {
        if color.transfer == .bt709 && color.gamut == .srgb {
            return SIMD4(lookup(rgb.x), lookup(rgb.y), lookup(rgb.z), 255)
        }
        let result = color.convert(rgb, hdr: hdr, srgbBlend: true)
        return SIMD4(quantize(result.x), quantize(result.y), quantize(result.z), 255)
    }

    @inline(__always)
    private static func sourceCoord(orient: Orient, bw: Int, bh: Int, x: Int, y: Int) -> (Int, Int) {
        let (column, row) = orient.swaps ? (y, x) : (x, y)
        return (orient.m00 + orient.m01 < 0 ? bw - 1 - column : column,
                orient.m10 + orient.m11 < 0 ? bh - 1 - row : row)
    }

    public static func byteFrameToRGBA(
        _ frame: ByteFrame,
        orient: Orient = .up
    ) -> Result<(width: UInt32, height: UInt32, rgba: [UInt8]), NativeSurfaceError> {
        bytePlanesToRGBA(width: frame.width, height: frame.height, format: frame.format,
                         color: frame.color, planes: frame.planes, orient: orient)
    }

    /// Thumbnail decoders may return odd apertures with rounded-up chroma sizes.
    /// Native surface imports keep their stricter even-dimension contract.
    public static func bytePlanesToRGBA(
        width: UInt32, height: UInt32, format: SurfacePixelFormat, color: SurfaceColorInfo,
        planes: [Data], orient: Orient = .up, hdrPeakNits: Float? = nil
    ) -> Result<(width: UInt32, height: UInt32, rgba: [UInt8]), NativeSurfaceError> {
        guard width > 0, height > 0 else {
            return .failure(.importFailed("decoded an empty frame"))
        }
        guard width <= MAX_FRAME_DIMENSION, height <= MAX_FRAME_DIMENSION else {
            return .failure(.dimensionsOutOfRange(width: width, height: height))
        }
        guard orient.isValid else { return .failure(.importFailed("invalid thumbnail orientation")) }
        let bw = Int(width), bh = Int(height)
        let (displayWidth, displayHeight) = orient.upright(width: width, height: height)
        let uw = Int(displayWidth), uh = Int(displayHeight)
        let planar = format.isBiplanar
        let stride = format.rowBytesPerPixel
        let chromaSamples = ((bw + 1) / 2) * 2
        let primaryCount = UInt64(bw) * UInt64(bh) * UInt64(stride)
        guard let primary = planes.first, UInt64(primary.count) >= primaryCount else {
            return .failure(.importFailed("decoded \(format) buffer is truncated"))
        }
        if planar {
            guard planes.count > 1 else {
                return .failure(.importFailed("decoded \(format) buffer is missing chroma plane"))
            }
            guard planes[1].count >= chromaSamples * ((bh + 1) / 2) * stride else {
                return .failure(.importFailed("decoded \(format) buffer is truncated"))
            }
        }
        let chroma = planar ? planes[1] : Data()
        let hdr = SurfaceHDR.uniform(transfer: color.transfer, peakNits: hdrPeakNits, headroom: 1)
        var output = [UInt8](repeating: 0, count: uw * uh * 4)
        output.withUnsafeMutableBytes { dst in
            primary.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
                chroma.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    @inline(__always)
                    func word(_ plane: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
                        UInt32(plane[offset]) | (UInt32(plane[offset + 1]) << 8)
                    }
                    @inline(__always)
                    func pixel(_ sx: Int, _ sy: Int) -> SIMD4<UInt8> {
                        let i = (sy * bw + sx) * stride
                        let rgb: SIMD3<Float>
                        if planar {
                            let j = ((sy / 2) * chromaSamples + (sx / 2) * 2) * stride
                            if stride == 2 {
                                rgb = color.ycbcr(y: Float(word(a, i)), cb: Float(word(b, j)),
                                                  cr: Float(word(b, j + 2)), format: format)
                            } else {
                                rgb = color.ycbcr(y: Float(a[i]), cb: Float(b[j]), cr: Float(b[j + 1]), format: format)
                            }
                        } else if format == .rgba16Float {
                            rgb = SIMD3(unpackSurfaceF16(word(a, i)), unpackSurfaceF16(word(a, i + 2)),
                                        unpackSurfaceF16(word(a, i + 4)))
                        } else {
                            let red = a[format == .bgra ? i + 2 : i]
                            let blue = a[format == .bgra ? i : i + 2]
                            if color.transfer == .srgb && color.gamut == .srgb {
                                return SIMD4(red, a[i + 1], blue, 255)
                            }
                            rgb = SIMD3(Float(red), Float(a[i + 1]), Float(blue)) / 255
                        }
                        return encode(rgb, color: color, hdr: hdr)
                    }
                    if orient == .up {
                        for y in 0..<bh {
                            for x in 0..<bw {
                                dst.storeBytes(of: pixel(x, y), toByteOffset: (y * bw + x) * 4, as: SIMD4<UInt8>.self)
                            }
                        }
                    } else {
                        for y in 0..<uh {
                            for x in 0..<uw {
                                let source = sourceCoord(orient: orient, bw: bw, bh: bh, x: x, y: y)
                                dst.storeBytes(of: pixel(source.0, source.1),
                                               toByteOffset: (y * uw + x) * 4, as: SIMD4<UInt8>.self)
                            }
                        }
                    }
                }
            }
        }
        return .success((displayWidth, displayHeight, output))
    }
}

/// Interleaved 32-bit float PCM helper (`crates/rune-media/src/video/pcm.rs`).
public enum VideoPCM {
    /// Decodes native-endian `Float` samples from `bytes` without requiring alignment,
    /// dropping any trailing partial sample (`decode_f32_samples`).
    public static func decodeF32Samples(_ bytes: [UInt8]) -> [Float] {
        let count = bytes.count / 4
        guard count > 0 else { return [] }
        var out = [Float]()
        out.reserveCapacity(count)
        for i in 0..<count {
            let off = i * 4
            var bits: UInt32 = 0
            withUnsafeMutableBytes(of: &bits) { dst in
                dst[0] = bytes[off]
                dst[1] = bytes[off + 1]
                dst[2] = bytes[off + 2]
                dst[3] = bytes[off + 3]
            }
            out.append(Float(bitPattern: bits))
        }
        return out
    }
}
