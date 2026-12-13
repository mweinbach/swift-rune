import RuneRef

/// Color conversion at the boundary of native-pixel storage and sRGB-only clients.
extension ColorGamut {
    /// Transform linear RGB without clipping, preserving out-of-range primaries for wide-gamut targets.
    public func linearToSRGB(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        switch self {
        case .srgb: return rgb
        case .displayP3: return ImagePrimaries.displayP3.linearToSRGB(rgb)
        case .bt2020: return ImagePrimaries.bt2020.linearToSRGB(rgb)
        }
    }

    /// Input is sRGB-encoded, with linear premultiplication for mip bytes only.
    internal func straightSRGB(_ bytes: [UInt8], premultiplied: Bool = false) -> [UInt8] {
        if self == .srgb { return premultiplied ? LinearMipGenerator.straightRGBA(bytes) : bytes }
        var result = bytes
        for i in stride(from: 0, to: bytes.count - bytes.count % 4, by: 4) {
            let alpha = bytes[i + 3]
            let factor: Float = premultiplied ? (alpha == 0 ? 0 : 255 / Float(alpha)) : 1
            let value = linearToSRGB(SIMD3(LinearMipGenerator.srgbToLinear(bytes[i]),
                                          LinearMipGenerator.srgbToLinear(bytes[i + 1]),
                                          LinearMipGenerator.srgbToLinear(bytes[i + 2])) * factor)
            for c in 0..<3 { result[i + c] = LinearMipGenerator.linearToSrgb(value[c]) }
        }
        return result
    }
}

/// Pixel formats used by platform icons, drag previews and clipboard adapters.
/// These byte-oriented transforms apply straight-alpha arithmetic without linearization.
public enum PixelConversion {
    public static func premultiply(_ rgba: [UInt8], into output: inout [UInt8]) {
        let end = min(rgba.count, output.count)
        for i in stride(from: 0, to: end - end % 4, by: 4) {
            let alpha = UInt16(rgba[i + 3])
            for c in 0..<3 { output[i + c] = UInt8((UInt16(rgba[i + c]) * alpha + 127) / 255) }
            output[i + 3] = rgba[i + 3]
        }
    }

    public static func overWhite(_ rgba: SIMD4<UInt8>) -> SIMD3<UInt8> {
        let alpha = UInt16(rgba.w)
        let inverse = (255 - alpha) * 255
        func blend(_ x: UInt8) -> UInt8 { UInt8((UInt16(x) * alpha + inverse + 127) / 255) }
        return SIMD3(blend(rgba.x), blend(rgba.y), blend(rgba.z))
    }

    public static func toBGRAPremul(_ rgba: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: rgba.count - rgba.count % 4)
        premultiply(rgba, into: &result)
        for i in stride(from: 0, to: result.count, by: 4) {
            result.swapAt(i, i + 2)
        }
        return result
    }

    /// A native-endian array of bytes suitable for an ARGB8888 surface.
    public static func toARGB8888Premul(_ rgba: [UInt8]) -> [UInt8] {
        #if _endian(little)
        return toBGRAPremul(rgba)
        #else
        var result = toBGRAPremul(rgba)
        for i in stride(from: 0, to: result.count, by: 4) {
            result.swapAt(i, i + 3)
            result.swapAt(i + 1, i + 2)
        }
        return result
        #endif
    }

    public static func toBGRXOnWhite(_ rgba: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(rgba.count)
        for i in stride(from: 0, to: rgba.count - rgba.count % 4, by: 4) {
            let color = overWhite(SIMD4(rgba[i], rgba[i + 1], rgba[i + 2], rgba[i + 3]))
            result += [color.z, color.y, color.x, 255]
        }
        return result
    }
}
