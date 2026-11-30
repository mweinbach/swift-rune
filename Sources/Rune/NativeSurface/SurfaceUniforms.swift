import Foundation

/// Pure-UInt32 IEEE-754 binary16 -> binary32 decoder matching `video.wgsl` `unpack_f16` (`#1564`, `#1778`).
public func unpackSurfaceF16(_ h: UInt32) -> Float {
    let sign = (h & 0x8000) << 16
    let exp = (h >> 10) & 0x1F
    let mant = h & 0x03FF
    if exp == 0 {
        let mag = Float(mant) * (1.0 / 16_777_216.0)
        return Float(bitPattern: sign | mag.bitPattern)
    }
    if exp == 31 {
        let qnan: UInt32 = mant != 0 ? 0x0040_0000 : 0
        return Float(bitPattern: sign | 0x7F80_0000 | (mant << 13) | qnan)
    }
    return Float(bitPattern: sign | ((exp + 112) << 23) | (mant << 13))
}

/// Decodes two packed IEEE-754 half floats from a single `UInt32` (`video.wgsl` `unpack_f16x2`).
public func unpackSurfaceF16x2(_ packed: UInt32) -> SIMD2<Float> {
    SIMD2<Float>(unpackSurfaceF16(packed & 0xFFFF), unpackSurfaceF16(packed >> 16))
}

/// Decodes `video.wgsl` clip fade widths and 7-bit edge offsets with bit-7 stop-tag linear fallback (`#1329`).
///
/// Each byte of `fade.z` encodes:
/// - bit 7 (`0x80`): stop-tagged edge -> degrade to linear ramp (`-abs(width)`) because native surfaces carry no stop table.
/// - bits 0..6 (`0x7F`): 7-bit offset (`>= 127` -> hard edge `1.0`, else `Float(off) / 127.0`).
public func unpackSurfaceFade(_ fade: SIMD4<UInt32>) -> (width: SIMD4<Float>, offset: SIMD4<Float>) {
    let lo = unpackSurfaceF16x2(fade.x)
    let hi = unpackSurfaceF16x2(fade.y)
    var widths = SIMD4<Float>(lo.x, lo.y, hi.x, hi.y)
    var offsets = SIMD4<Float>.zero
    if fade.z != 0 {
        for edge in 0..<4 {
            let rawOff = (fade.z >> UInt32(edge * 8)) & 0xFF
            let isStops = (rawOff & 0x80) != 0
            let offU = rawOff & 0x7F
            if isStops {
                widths[edge] = -abs(widths[edge])
            }
            offsets[edge] = offU >= 127 ? 1.0 : (Float(offU) / 127.0)
        }
    }
    return (widths, offsets)
}

/// Computes `video.wgsl` `u.color.z` transfer code (`0` sRGB->lin, `1` BT.709->lin, `2` pass-through, `3` BT.709->sRGB, `#1927`).
public func surfaceTransferCode(transfer: SurfaceTransfer, srgbBlend: Bool) -> Float {
    if srgbBlend {
        return transfer == .bt709 ? 3.0 : 2.0
    }
    switch transfer {
    case .srgb: return 0.0
    case .bt709: return 1.0
    case .linear: return 2.0
    }
}

extension SurfaceDraw {
    internal func imageGeometry(frame: NativeSurfaceVideoFrame) -> (rect: SIMD4<Float>, exact: Bool) {
        let upright = frame.orient.upright(width: frame.size.0, height: frame.size.1)
        let image = surface.place.imageRect(forNode: rect, imageSize: upright, fit: fit)
        let exact = abs(image.z - Float(upright.0)) < 0.001 && abs(image.w - Float(upright.1)) < 0.001
            && abs(image.x - image.x.rounded()) < 0.001 && abs(image.y - image.y.rounded()) < 0.001
        return (image, exact)
    }

    /// Shared GLSL uniform layout for native GL and WebGL byte-backed surfaces.
    internal func glUniforms(frame: NativeSurfaceVideoFrame, mirrored: Bool, srgbBlend: Bool,
                             width: Int, height: Int) -> [SIMD4<Float>] {
        let (image, exact) = imageGeometry(frame: frame)
        let (widths, offsets) = unpackSurfaceFade(clipFade)
        let transferCode = surfaceTransferCode(transfer: frame.color.transfer, srgbBlend: srgbBlend)
        // Zero source dims under `.nearest` keep GLSL's tap count at 1x1 (`#2826`).
        let sampleW: Float = surface.imageFilter == .nearest ? 0 : Float(frame.size.0)
        let sampleH: Float = surface.imageFilter == .nearest ? 0 : Float(frame.size.1)
        return [
            SIMD4(Float(width), Float(height), 0, 0), rect, image, radii, clip, fade, SIMD4(fadeOrigin.x, fadeOrigin.y, 0, 0),
            SIMD4(Float(frame.format.rawValue), Float(frame.color.matrix.rawValue), transferCode, opacity),
            SIMD4(exact ? 1 : 0, sampleW, sampleH, mirrored ? 1 : 0),
            SIMD4(frame.orient.m00, frame.orient.m01, frame.orient.m10, frame.orient.m11),
            widths, offsets, unpackClipRadii(clipFade.w)
        ]
    }
}
