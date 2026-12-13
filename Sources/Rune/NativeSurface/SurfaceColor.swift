import Foundation

extension SurfaceColorInfo {
    /// The low bits are shared by the Metal, GL and WebGPU surface shaders.
    internal var flags: UInt32 {
        let coefficients: UInt32 = switch matrix {
        case .bt601: 0
        case .bt709: 1
        case .bt2020: 4
        }
        let primaries: UInt32 = switch gamut {
        case .srgb: 0
        case .displayP3: 2
        case .bt2020: 8
        }
        return coefficients | primaries
    }

    /// Convert unnormalized plane samples to source RGB. Range conversion
    /// precedes transfer decoding and applies to the sampled P010 words.
    internal func ycbcr(y: Float, cb: Float, cr: Float, format: SurfacePixelFormat) -> SIMD3<Float> {
        let luma, u, v: Float
        switch format {
        case .nv12Video:
            luma = (y - 16) / 219
            u = (cb - 128) / 224
            v = (cr - 128) / 224
        case .p010Video:
            luma = (y - 4_096) / 56_064
            u = (cb - 32_768) / 57_344
            v = (cr - 32_768) / 57_344
        case .p010Full:
            luma = y / 65_472
            u = (cb - 32_768) / 65_472
            v = (cr - 32_768) / 65_472
        case .nv12Full, .bgra, .rgba, .rgba16Float:
            luma = y / 255
            u = (cb - 128) / 255
            v = (cr - 128) / 255
        }
        let (kr, kb) = matrix.redAndBlueWeights
        let r = luma + 2 * (1 - kr) * v
        let b = luma + 2 * (1 - kb) * u
        let g = (luma - kr * r - kb * b) / (1 - kr - kb)
        return SIMD3(r, g, b)
    }

    internal func decode(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        switch transfer {
        case .linear: return rgb
        case .hlg: return SurfaceHDR.hlgToLinearEDR(rgb, gamut: gamut)
        case .pq, .srgb, .bt709:
            func component(_ x: Float) -> Float { ByteFrame.transferToLinear(min(max(x, 0), 1), transfer) }
            return SIMD3(component(rgb.x), component(rgb.y), component(rgb.z))
        }
    }

    internal static func srgbEncode(_ x: Float) -> Float {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        return x <= 0.003_130_8 ? 12.92 * x : min(1, 1.055 * powf(x, 1 / 2.4) - 0.055)
    }

    /// Smart Invert operates in display sRGB after filtering, while preserving
    /// alpha. In linear targets, convert straight channels to sRGB and back
    /// before multiplying by alpha and the placement mask.
    internal static func inverted(_ sample: SIMD4<Float>, srgbBlend: Bool) -> SIMD4<Float> {
        let alpha = sample.w
        func channel(_ x: Float) -> Float {
            if srgbBlend { return max(0, alpha - x) }
            guard alpha > 0 else { return x }
            return ByteFrame.transferToLinear(1 - srgbEncode(x / alpha), .srgb) * alpha
        }
        return SIMD4(channel(sample.x), channel(sample.y), channel(sample.z), alpha)
    }

    /// Map highlights in the source primaries to preserve hue, then convert to
    /// the working gamut. A linear render target can keep out-of-range values.
    internal func convert(_ rgb: SIMD3<Float>, hdr: SIMD4<Float>, srgbBlend: Bool) -> SIMD3<Float> {
        if srgbBlend && transfer == .srgb && gamut == .srgb {
            return SIMD3(min(1, max(0, rgb.x)), min(1, max(0, rgb.y)), min(1, max(0, rgb.z)))
        }
        var linear = decode(rgb)
        if transfer.isHDR { linear = SurfaceHDR.toneMap(linear, uniform: hdr) }
        linear = gamut.linearToSRGB(linear)
        if !srgbBlend { return linear }
        return SIMD3(Self.srgbEncode(linear.x), Self.srgbEncode(linear.y), Self.srgbEncode(linear.z))
    }
}
