import Foundation
import RuneRef

/// Integrate light in linear RGB with premultiplied alpha, so moving
/// transparent edges keep their color instead of blending toward black.
struct ShutterAccumulator {
    private(set) var width = 0
    private(set) var height = 0
    private(set) var sampleCount = 0
    private var sums: [SIMD4<Float>] = []
    var capacity: Int { sums.capacity * 4 }

    mutating func clear() { sampleCount = 0 }

    mutating func begin(width: Int, height: Int) {
        self.width = width
        self.height = height
        sampleCount = 0
        let count = width * height
        if sums.count == count {
            sums.withUnsafeMutableBufferPointer { $0.update(repeating: .zero) }
        } else {
            sums.removeAll(keepingCapacity: true)
            sums.append(contentsOf: repeatElement(.zero, count: count))
        }
    }

    /// A scripted resize restarts the exposure in the new target's coordinates.
    mutating func accumulate(_ frame: Frame) {
        if sampleCount == 0 || frame.width != width || frame.height != height {
            begin(width: frame.width, height: frame.height)
        }
        accumulateRaw(frame.rgba, format: .rgba8Unorm, premultiplied: false, srgbBlend: true)
    }

    mutating func accumulateRaw(
        _ bytes: [UInt8], format: GpuTextureFormat, premultiplied: Bool, srgbBlend: Bool
    ) {
        if format == .rgba16Float || format == .rgb10a2Unorm {
            let bpp = format == .rgba16Float ? 8 : 4
            for p in 0..<min(sums.count, bytes.count / bpp) {
                var pixel = format == .rgba16Float
                    ? CapturePixels.unpackHalf(bytes, p * 8)
                    : CapturePixels.unpack10(CapturePixels.read32(bytes, p * 4))
                if !premultiplied {
                    let a = pixel.w
                    pixel *= a
                    pixel.w = a
                }
                sums[p] += pixel
            }
        } else {
            let bgra = format == .bgra8Unorm || format == .bgra8UnormSrgb
            let encoded = format == .bgra8UnormSrgb || format == .rgba8UnormSrgb
            let lut = CapturePixels.srgbDecodeTable
            for p in 0..<min(sums.count, bytes.count / 4) {
                let offset = p * 4
                let r = bytes[offset + (bgra ? 2 : 0)]
                let g = bytes[offset + 1]
                let b = bytes[offset + (bgra ? 0 : 2)]
                let alpha = bytes[offset + 3]
                let a = Float(alpha) / 255
                if !encoded && srgbBlend && premultiplied && alpha < 255 {
                    // Legacy sRGB blending premultiplies in transfer-encoded
                    // space. Undo that operation before decoding the channels.
                    guard alpha > 0 else { continue }
                    let inv = 1 / Float(alpha)
                    func decode(_ c: UInt8) -> Float {
                        Color.extendedSrgbDecode(min(1, Float(c) * inv)) * a
                    }
                    sums[p] += SIMD4(decode(r), decode(g), decode(b), a)
                } else if encoded || srgbBlend {
                    let k: Float = premultiplied ? 1 : a
                    sums[p] += SIMD4(lut[Int(r)] * k, lut[Int(g)] * k, lut[Int(b)] * k, a)
                } else {
                    let k: Float = (premultiplied ? 1 : a) / 255
                    sums[p] += SIMD4(Float(r) * k, Float(g) * k, Float(b) * k, a)
                }
            }
        }
        sampleCount += 1
    }

    @inline(__always)
    private func resolved(_ src: SIMD4<Float>, inv: Float, premultiplied: Bool) -> SIMD4<Float> {
        if premultiplied { return src * inv }
        let a = src.w * inv
        guard a > 0, a.isFinite else { return .zero }
        var pixel = src * (inv / a)
        pixel.w = a
        return pixel
    }

    func resolveLinearF32(premultiplied: Bool) -> [Float] {
        var out = [Float](repeating: 0, count: sums.count * 4)
        guard sampleCount > 0 else { return out }
        let inv = 1 / Float(sampleCount)
        for p in sums.indices {
            let pixel = resolved(sums[p], inv: inv, premultiplied: premultiplied)
            for c in 0..<4 { out[p * 4 + c] = pixel[c] }
        }
        return out
    }

    func resolveRGBA64LE(encode: CaptureEncode) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: sums.count * 8)
        guard sampleCount > 0 else { return out }
        let inv = 1 / Float(sampleCount)
        for p in sums.indices {
            let pixel = resolved(sums[p], inv: inv, premultiplied: false)
            if pixel.w > 0 { CapturePixels.writeEncoded(pixel, encode: encode, into: &out, at: p * 8) }
        }
        return out
    }

    func resolveSRGBA8() -> [UInt8] {
        resolveTargetBytes(format: .rgba8UnormSrgb, premultiplied: false, srgbBlend: false)
    }

    func frame() -> Frame { Frame(width: width, height: height, rgba: resolveSRGBA8()) }

    func resolveTargetBytes(format: GpuTextureFormat, premultiplied: Bool, srgbBlend: Bool) -> [UInt8] {
        let bpp = format == .rgba16Float ? 8 : 4
        var out = [UInt8](repeating: 0, count: sums.count * bpp)
        guard sampleCount > 0 else { return out }
        let inv = 1 / Float(sampleCount)
        let bgra = format == .bgra8Unorm || format == .bgra8UnormSrgb
        let encoded = format == .bgra8UnormSrgb || format == .rgba8UnormSrgb
        let gammaPremul = !encoded && srgbBlend && premultiplied
        for p in sums.indices {
            let dst = p * bpp
            if format == .rgba16Float {
                let rgba = resolved(sums[p], inv: inv, premultiplied: premultiplied)
                for c in 0..<4 {
                    CapturePixels.put16(f32ToF16Bits(rgba[c]), into: &out, at: dst + c * 2)
                }
            } else if format == .rgb10a2Unorm {
                let rgba = resolved(sums[p], inv: inv, premultiplied: premultiplied)
                var packed: UInt32 = 0
                for c in 0..<4 {
                    let channel = CapturePixels.unit(rgba[c]) * (c == 3 ? 3 : 1023)
                    packed |= UInt32(channel.rounded()) << (c * 10)
                }
                for j in 0..<4 { out[dst + j] = UInt8(truncatingIfNeeded: packed >> (j * 8)) }
            } else {
                let rgba = resolved(sums[p], inv: inv, premultiplied: premultiplied && !gammaPremul)
                let a = CapturePixels.unit(rgba.w)
                for c in 0..<3 {
                    var channel = CapturePixels.unit(rgba[c])
                    if encoded || srgbBlend { channel = Color.extendedSrgbEncode(channel) }
                    if gammaPremul { channel *= a }
                    out[dst + (bgra ? 2 - c : c)] = CapturePixels.byte(channel)
                }
                out[dst + 3] = CapturePixels.byte(a)
            }
        }
        return out
    }
}
