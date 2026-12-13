import Foundation

/// Top-down, row-major RGBA values in the chain's grading space. Highlights
/// above reference white and negative components are retained.
public struct RGBAImageF32: Sendable, Equatable {
    public let width, height: UInt32
    public var pixels: [SIMD4<Float>]
    public var size: SIMD2<UInt32> { [width, height] }

    public init(width: UInt32, height: UInt32, pixels: [SIMD4<Float>]) throws {
        self.width = width
        self.height = height
        self.pixels = pixels
        try validate()
    }

    internal func validate() throws {
        guard width > 0, height > 0 else { throw GradeError.zeroDimensions }
        guard UInt64(width) * UInt64(height) == UInt64(pixels.count) else {
            throw GradeError.dimensionMismatch(expected: size, actual: [UInt32(clamping: pixels.count), 1])
        }
    }

    public static func solid(width: UInt32, height: UInt32, rgba: SIMD4<Float>) throws -> Self {
        guard width > 0, height > 0 else { throw GradeError.zeroDimensions }
        let count = UInt64(width) * UInt64(height)
        guard count <= UInt64(Int.max / MemoryLayout<SIMD4<Float>>.stride) else {
            throw GradeError.dimensionMismatch(expected: [width, height], actual: [0, 0])
        }
        return try Self(width: width, height: height, pixels: Array(repeating: rgba, count: Int(count)))
    }

    public func pixel(x: UInt32, y: UInt32) -> SIMD4<Float> {
        let index = UInt64(min(y, height - 1)) * UInt64(width) + UInt64(min(x, width - 1))
        guard index < UInt64(pixels.count) else { return .zero }
        return pixels[Int(index)]
    }
}

public typealias RgbaImageF32 = RGBAImageF32

@inline(__always)
private func gradeLuminance(_ rgb: SIMD3<Float>) -> Float {
    rgb.x * 0.2126 + rgb.y * 0.7152 + rgb.z * 0.0722
}

// Pixel arithmetic preserves NaNs. Parameter sanitizing happens while
// building GradeUniforms and must not replace invalid input channels.
private func gradeUnitInterval(_ value: Float) -> Float {
    value < 0 ? 0 : value > 1 ? 1 : value
}

private func gradeSaturate(_ rgb: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
    guard abs(amount - 1) > 1e-6 else { return rgb }
    let luma = gradeLuminance(rgb)
    return (rgb - luma) * amount + luma
}

private func gradePower(_ value: Float, _ exponent: Float) -> Float {
    if value == 0 { return 0 }
    if abs(exponent - 1) <= 1e-6 { return value }
    return value < 0 ? -powf(-value, exponent) : powf(value, exponent)
}

private func gradePrimary(_ rgb: SIMD3<Float>, _ p: GradeUniforms) -> SIMD3<Float> {
    var result = SIMD3<Float>.zero
    for i in 0..<3 {
        let v = rgb[i] * p.v0.w * p.v3[i]
        let adjusted = v * p.v2[i] + p.v0[i] * (1 - v)
        result[i] = gradePower(adjusted, p.v1[i])
    }
    if abs(p.v1.w - 1) > 1e-6 { result = (result - p.v2.w) * p.v1.w + p.v2.w }
    return gradeSaturate(result, p.v3.w)
}

public func evalPrimary(_ rgb: SIMD3<Float>, params: PrimaryGrade) -> SIMD3<Float> {
    params.isIdentity ? rgb : gradePrimary(rgb, .primary(params))
}

private func gradeCDL(_ rgb: SIMD3<Float>, _ p: GradeUniforms) -> SIMD3<Float> {
    var result = SIMD3<Float>.zero
    for i in 0..<3 {
        let value = max(0, rgb[i] * p.v0[i] + p.v1[i])
        result[i] = gradePower(value, p.v2[i])
    }
    return gradeSaturate(result, p.v0.w)
}

public func evalCDL(_ rgb: SIMD3<Float>, params: ASCCDL) -> SIMD3<Float> {
    params.isIdentity ? rgb : gradeCDL(rgb, .cdl(params))
}

public func evalLUT(_ rgb: SIMD3<Float>, stage: LUTStage) -> SIMD3<Float> {
    guard !stage.isIdentity else { return rgb }
    let graded = stage.lut.sample(rgb, mode: stage.interpolation)
    return rgb + (graded - rgb) * gradeClamped(stage.intensity, 0, 1, 1)
}

private func gradePCG(_ value: UInt32) -> UInt32 {
    let state = value &* 747_796_405 &+ 2_891_336_453
    let shift = (state >> 28) &+ 4
    let word = ((state >> shift) ^ state) &* 277_803_737
    return (word >> 22) ^ word
}

private func gradeGrain(_ rgb: SIMD3<Float>, _ px: UInt32, _ py: UInt32, _ p: GradeUniforms) -> SIMD3<Float> {
    func cell(_ coordinate: UInt32) -> UInt32 {
        let v = Float(coordinate) * p.v0.y
        return v >= Float(UInt32.max) ? UInt32.max : UInt32(v)
    }
    let x = cell(px), y = cell(py)
    func noise(_ channel: UInt32) -> Float {
        let seed = p.u0.x &+ (channel &* 2_654_435_761)
        let h1 = gradePCG(x ^ gradePCG(y ^ gradePCG(seed)))
        let h2 = gradePCG(h1 ^ 0x9e37_79b9)
        let u1 = Float(h1 & 0x00ff_ffff) * (1 / 16_777_215)
        let u2 = Float(h2 & 0x00ff_ffff) * (1 / 16_777_215)
        return u1 + u2 - 1
    }
    let sample = p.u0.y == 1 ? SIMD3(repeating: noise(0)) : SIMD3(noise(0), noise(1), noise(2))
    let luma = gradeUnitInterval(gradeLuminance(rgb))
    let midtone = 4 * luma * (1 - luma)
    let envelope = midtone + (1 - midtone) * p.v0.z
    return rgb + sample * (p.v0.x * 0.12 * envelope)
}

public func evalGrainPixel(_ rgb: SIMD3<Float>, px: UInt32, py: UInt32, params: FilmGrain) -> SIMD3<Float> {
    params.isIdentity ? rgb : gradeGrain(rgb, px, py, .grain(params, size: .zero))
}

/// Separable Gaussian blur with clamped edges. Weights are computed once,
/// then applied to contiguous rows in identical tap order for both axes.
public func evalBlurSeparable(_ src: RGBAImageF32, params: PreviewBlur) -> RGBAImageF32 {
    guard !params.isIdentity, UInt64(src.pixels.count) == UInt64(src.width) * UInt64(src.height) else {
        return src
    }
    let w = Int(src.width), h = Int(src.height)
    let (sigma, radius) = params.kernelParams
    let inverse = 0.5 / (sigma * sigma)
    var weights = [Float]()
    weights.reserveCapacity(2 * radius + 1)
    var sum: Float = 0
    for offset in -radius...radius {
        let f = Float(offset)
        let weight = expf(-(f * f) * inverse)
        weights.append(weight)
        sum += weight
    }
    let scale = 1 / max(sum, 1e-6)
    var horizontal = [SIMD4<Float>](repeating: .zero, count: src.pixels.count)
    for y in 0..<h {
        let row = y * w
        for (tap, weight) in weights.enumerated() {
            let delta = tap - radius
            let start = min(w, max(-delta, 0))
            let end = max(0, min(w - delta, w))
            if start > 0 {
                let edge = src.pixels[row] * weight
                for x in 0..<start { horizontal[row + x] += edge }
            }
            for x in start..<end { horizontal[row + x] += src.pixels[row + x + delta] * weight }
            if end < w {
                let edge = src.pixels[row + w - 1] * weight
                for x in end..<w { horizontal[row + x] += edge }
            }
        }
        for x in 0..<w { horizontal[row + x] *= scale }
    }
    var result = src
    result.pixels = Array(repeating: .zero, count: src.pixels.count)
    for y in 0..<h {
        let row = y * w
        for (tap, weight) in weights.enumerated() {
            let source = min(h - 1, max(0, y + tap - radius)) * w
            for x in 0..<w { result.pixels[row + x] += horizontal[source + x] * weight }
        }
        for x in 0..<w { result.pixels[row + x] *= scale }
    }
    return result
}

private func gradeWipe(_ primary: SIMD4<Float>, _ secondary: SIMD4<Float>,
                       _ uv: SIMD2<Float>, _ p: GradeUniforms) -> SIMD4<Float> {
    let (a, b) = p.u0.y == 1 ? (secondary, primary) : (primary, secondary)
    let position = p.v0.x
    let distance: Float
    switch p.u0.x {
    case 0: distance = uv.x - position
    case 1: distance = uv.y - position
    case 2: distance = (uv.x - position) * p.v1.x + (uv.y - 0.5) * p.v1.y
    case 3: return a + (b - a) * position
    default:
        let diff = a - b
        let alpha = b.w.isNaN || a.w > b.w ? a.w : b.w
        return SIMD4(abs(diff.x) * p.v0.w, abs(diff.y) * p.v0.w, abs(diff.z) * p.v0.w, alpha)
    }
    let t: Float
    if p.v0.y <= 1e-6 {
        t = distance >= 0 ? 1 : 0
    } else {
        let f = gradeUnitInterval((distance + p.v0.y * 0.5) / p.v0.y)
        t = f * f * (3 - 2 * f)
    }
    var out = a + (b - a) * t
    if p.v0.z > 1e-6 && abs(distance) <= p.v0.z * 0.5 {
        var ink = p.v2
        ink.w = 1
        out += (ink - out) * p.v2.w
    }
    return out
}

public func evalWipePixel(primary: SIMD4<Float>, secondary: SIMD4<Float>, uv: SIMD2<Float>,
                          params: WipeComposite) -> SIMD4<Float> {
    gradeWipe(primary, secondary, uv, .wipe(params))
}

/// Evaluate an ordered chain for reference comparisons or a CPU preview.
/// Custom WGSL functions require a GPU. The second image is only checked
/// when an enabled pass actually samples it.
public func evaluateChain(primary: RGBAImageF32, secondary: RGBAImageF32? = nil,
                          chain: GradeChain) throws -> RGBAImageF32 {
    try primary.validate()
    if chain.usesSecondary {
        guard let secondary else { throw GradeError.missingSecondaryInput }
        guard secondary.size == primary.size else {
            throw GradeError.dimensionMismatch(expected: primary.size, actual: secondary.size)
        }
        try secondary.validate()
    }
    var result = primary
    let w = Int(primary.width), h = Int(primary.height)
    func apply(_ body: (SIMD3<Float>, Int) -> SIMD3<Float>) {
        for i in result.pixels.indices {
            let pixel = result.pixels[i]
            let rgb = body(SIMD3(pixel.x, pixel.y, pixel.z), i)
            result.pixels[i] = SIMD4(rgb, pixel.w)
        }
    }
    for stage in chain.stages where !stage.isIdentity {
        switch stage {
        case .primary(let grade):
            let params = GradeUniforms.primary(grade)
            apply { rgb, _ in gradePrimary(rgb, params) }
        case .cdl(let cdl):
            let params = GradeUniforms.cdl(cdl)
            apply { rgb, _ in gradeCDL(rgb, params) }
        case .lut3D(let stage):
            apply { rgb, _ in evalLUT(rgb, stage: stage) }
        case .grain(let grain):
            let params = GradeUniforms.grain(grain, size: primary.size)
            apply { rgb, i in gradeGrain(rgb, UInt32(i % w), UInt32(i / w), params) }
        case .blur(let blur):
            result = evalBlurSeparable(result, params: blur)
        case .wipe(let wipe):
            guard let secondary else { throw GradeError.missingSecondaryInput }
            let params = GradeUniforms.wipe(wipe)
            for y in 0..<h {
                let v = (Float(y) + 0.5) / Float(h)
                for x in 0..<w {
                    let u = (Float(x) + 0.5) / Float(w)
                    let i = y * w + x
                    result.pixels[i] = gradeWipe(result.pixels[i], secondary.pixels[i], [u, v], params)
                }
            }
        case .custom: throw GradeError.unsupportedOnCPU("custom WGSL stage")
        }
    }
    return result
}
