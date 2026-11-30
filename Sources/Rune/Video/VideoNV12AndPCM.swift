import Foundation

/// Pure-Swift NV12/BGRA to upright opaque sRGB RGBA8 conversion for video thumbnails
/// (`crates/rune-media/src/video/nv12.rs`).
///
/// Colour equations (limited/full range, BT.601/BT.709 matrix, BT.709-to-sRGB transfer) and
/// orientation mapping match `video.wgsl` / `SurfaceRenderer.mslSource`.
public enum VideoNV12Converter {
    private static let lutSteps: Int = 4096

    /// Precomputed 4097-entry BT.709 optical transfer -> sRGB 8-bit encoding LUT (matches `video.wgsl`).
    private static let bt709ToSRGB: [UInt8] = {
        var lut = [UInt8](repeating: 0, count: lutSteps + 1)
        for i in 0...lutSteps {
            let x = Float(i) / Float(lutSteps)
            let linear: Float
            if x < 0.081 {
                linear = x / 4.5
            } else {
                linear = powf((x + 0.099) / 1.099, 1.0 / 0.45)
            }
            let v = min(max(linear, 0.0), 1.0)
            let srgb: Float
            if v <= 0.003_130_8 {
                srgb = v * 12.92
            } else {
                srgb = 1.055 * powf(v, 1.0 / 2.4) - 0.055
            }
            lut[i] = UInt8((min(max(srgb, 0.0), 1.0) * 255.0).rounded())
        }
        return lut
    }()

    @inline(__always)
    private static func linearToSRGB(_ v: Float) -> Float {
        if v <= 0.003_130_8 {
            return v * 12.92
        }
        return 1.055 * powf(v, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    private static func encodeChannel(_ v: Float, transfer: SurfaceTransfer) -> UInt8 {
        let x = min(max(v, 0.0), 1.0)
        switch transfer {
        case .srgb:
            return UInt8((x * 255.0).rounded())
        case .bt709:
            return bt709ToSRGB[Int((x * Float(lutSteps)).rounded())]
        case .linear:
            return UInt8((min(max(linearToSRGB(x), 0.0), 1.0) * 255.0).rounded())
        }
    }

    @inline(__always)
    private static func sourceCoord(orient: Orient, bw: Int, bh: Int, x: Int, y: Int) -> (Int, Int) {
        let m0 = Int(orient.m00.rounded())
        let m1 = Int(orient.m01.rounded())
        let m2 = Int(orient.m10.rounded())
        let m3 = Int(orient.m11.rounded())
        let sx: Int
        switch (m0, m1) {
        case (1, 0): sx = x
        case (-1, 0): sx = bw - 1 - x
        case (0, 1): sx = y
        case (0, -1): sx = bw - 1 - y
        default: sx = min(x, bw - 1)
        }
        let sy: Int
        switch (m2, m3) {
        case (1, 0): sy = x
        case (-1, 0): sy = bh - 1 - x
        case (0, 1): sy = y
        case (0, -1): sy = bh - 1 - y
        default: sy = min(y, bh - 1)
        }
        return (sx, sy)
    }

    /// Converts `frame` (NV12 limited/full, BGRA, or RGBA) into upright opaque sRGB RGBA8, applying `orient`
    /// in one pass (`byte_frame_to_rgba`).
    public static func byteFrameToRGBA(
        _ frame: ByteFrame,
        orient: Orient = .up
    ) -> Result<(width: UInt32, height: UInt32, rgba: [UInt8]), NativeSurfaceError> {
        guard frame.width > 0, frame.height > 0 else {
            return .failure(.importFailed("decoded an empty frame"))
        }
        let bw = Int(frame.width)
        let bh = Int(frame.height)
        let (uwU32, uhU32) = orient.upright(width: frame.width, height: frame.height)
        let uw = Int(uwU32)
        let uh = Int(uhU32)
        let transfer = frame.color.transfer

        switch frame.format {
        case .nv12Video, .nv12Full:
            guard frame.planes.count >= 2 else {
                return .failure(.importFailed("decoded NV12 buffer is missing chroma plane"))
            }
            let luma = frame.planes[0]
            let chroma = frame.planes[1]
            let chromaW = (bw + 1) / 2
            let chromaH = (bh + 1) / 2
            let chromaStride = chromaW * 2
            guard luma.count >= bw * bh, chroma.count >= chromaStride * chromaH else {
                return .failure(.importFailed("decoded NV12 buffer is truncated"))
            }
            let limited = frame.format == .nv12Video
            let (kr, kb): (Float, Float) = frame.color.matrix == .bt601 ? (0.299, 0.114) : (0.2126, 0.0722)
            let kg = 1.0 - kr - kb
            let rCr = 2.0 * (1.0 - kr)
            let bCb = 2.0 * (1.0 - kb)

            var out = [UInt8](repeating: 0, count: uw * uh * 4)
            luma.withUnsafeBytes { lumaRaw in
                chroma.withUnsafeBytes { chromaRaw in
                    let yPtr = lumaRaw.bindMemory(to: UInt8.self)
                    let uvPtr = chromaRaw.bindMemory(to: UInt8.self)
                    for y in 0..<uh {
                        let rowOff = y * uw * 4
                        for x in 0..<uw {
                            let (sx, sy) = sourceCoord(orient: orient, bw: bw, bh: bh, x: x, y: y)
                            var yv = Float(yPtr[sy * bw + sx]) / 255.0
                            let ci = (sy / 2) * chromaStride + (sx / 2) * 2
                            var cb = Float(uvPtr[ci]) / 255.0 - 128.0 / 255.0
                            var cr = Float(uvPtr[ci + 1]) / 255.0 - 128.0 / 255.0
                            if limited {
                                yv = (yv - 16.0 / 255.0) * (255.0 / 219.0)
                                cb *= 255.0 / 224.0
                                cr *= 255.0 / 224.0
                            }
                            let r = yv + rCr * cr
                            let b = yv + bCb * cb
                            let g = (yv - kr * r - kb * b) / kg
                            let dst = rowOff + x * 4
                            out[dst] = encodeChannel(r, transfer: transfer)
                            out[dst + 1] = encodeChannel(g, transfer: transfer)
                            out[dst + 2] = encodeChannel(b, transfer: transfer)
                            out[dst + 3] = 255
                        }
                    }
                }
            }
            return .success((uwU32, uhU32, out))

        case .bgra:
            guard let src = frame.planes.first, src.count >= bw * bh * 4 else {
                return .failure(.importFailed("decoded BGRA buffer is truncated"))
            }
            var out = [UInt8](repeating: 0, count: uw * uh * 4)
            src.withUnsafeBytes { srcRaw in
                let ptr = srcRaw.bindMemory(to: UInt8.self)
                for y in 0..<uh {
                    let rowOff = y * uw * 4
                    for x in 0..<uw {
                        let (sx, sy) = sourceCoord(orient: orient, bw: bw, bh: bh, x: x, y: y)
                        let si = (sy * bw + sx) * 4
                        let dst = rowOff + x * 4
                        switch transfer {
                        case .srgb:
                            out[dst] = ptr[si + 2]
                            out[dst + 1] = ptr[si + 1]
                            out[dst + 2] = ptr[si]
                            out[dst + 3] = 255
                        case .bt709, .linear:
                            out[dst] = encodeChannel(Float(ptr[si + 2]) / 255.0, transfer: transfer)
                            out[dst + 1] = encodeChannel(Float(ptr[si + 1]) / 255.0, transfer: transfer)
                            out[dst + 2] = encodeChannel(Float(ptr[si]) / 255.0, transfer: transfer)
                            out[dst + 3] = 255
                        }
                    }
                }
            }
            return .success((uwU32, uhU32, out))

        case .rgba:
            guard let src = frame.planes.first, src.count >= bw * bh * 4 else {
                return .failure(.importFailed("decoded RGBA buffer is truncated"))
            }
            var out = [UInt8](repeating: 0, count: uw * uh * 4)
            src.withUnsafeBytes { srcRaw in
                let ptr = srcRaw.bindMemory(to: UInt8.self)
                for y in 0..<uh {
                    let rowOff = y * uw * 4
                    for x in 0..<uw {
                        let (sx, sy) = sourceCoord(orient: orient, bw: bw, bh: bh, x: x, y: y)
                        let si = (sy * bw + sx) * 4
                        let dst = rowOff + x * 4
                        switch transfer {
                        case .srgb:
                            out[dst] = ptr[si]
                            out[dst + 1] = ptr[si + 1]
                            out[dst + 2] = ptr[si + 2]
                            out[dst + 3] = 255
                        case .bt709, .linear:
                            out[dst] = encodeChannel(Float(ptr[si]) / 255.0, transfer: transfer)
                            out[dst + 1] = encodeChannel(Float(ptr[si + 1]) / 255.0, transfer: transfer)
                            out[dst + 2] = encodeChannel(Float(ptr[si + 2]) / 255.0, transfer: transfer)
                            out[dst + 3] = 255
                        }
                    }
                }
            }
            return .success((uwU32, uhU32, out))
        }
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
