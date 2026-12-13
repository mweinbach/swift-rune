import Foundation

/// Instanced filter geometry consumed by the atlas WGSL program.
@frozen public struct BlurAtlasQuad: Sendable, Equatable {
    public var dstRect: SIMD4<Float>
    public var srcRect: SIMD4<Float>
    public var taps0: SIMD4<Float>
    public var taps1: SIMD4<Float>
    public var taps2: SIMD4<Float>

    public init(dstRect: SIMD4<Float>, srcRect: SIMD4<Float>,
                taps0: SIMD4<Float> = .zero, taps1: SIMD4<Float> = .zero, taps2: SIMD4<Float> = .zero) {
        self.dstRect = dstRect
        self.srcRect = srcRect
        self.taps0 = taps0
        self.taps1 = taps1
        self.taps2 = taps2
    }
}

@frozen public struct BlurPassUniform: Sendable, Equatable {
    public var config: SIMD4<Float>
    public init(config: SIMD4<Float>) { self.config = config }
}

/// Layout signature used to check the packaged atlas vertex and filter programs.
public func blurAtlasABIHash() -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    func mix(_ word: UInt64) { hash = (hash ^ word) &* 0x0000_0100_0000_01b3 }
    mix(0x424c_5552_4154_4c53)
    mix(UInt64(MemoryLayout<BlurAtlasQuad>.stride))
    mix(UInt64(MemoryLayout<BlurPassUniform>.stride))
    let offsets = [\BlurAtlasQuad.dstRect, \.srcRect, \.taps0, \.taps1, \.taps2]
    mix(UInt64(offsets.count))
    for (index, field) in offsets.enumerated() {
        guard let offset = MemoryLayout<BlurAtlasQuad>.offset(of: field) else { return 0 }
        mix(UInt64(offset))
        mix(UInt64(index))
    }
    return hash
}

/// Weights and paired bilinear offsets for the two-dimensional composite.
public func makeSmallTaps(_ sigma: Float) -> (Float, SIMD4<Float>) {
    let s = max(0.001, min(1.33, layerBlurSigma(sigma)))
    let radius = min(4, Int(ceilf(3 * s)))
    func weight(_ x: Int) -> Float {
        let distance = Float(x) / s
        return expf(-0.5 * distance * distance)
    }
    var total: Float = 0
    for i in 1...radius { total += weight(i) }
    total = 1 + 2 * total
    var pairs = SIMD4<Float>.zero
    for i in stride(from: 1, through: radius, by: 2) {
        let second = i < radius ? weight(i + 1) : 0
        let pair = weight(i) + second
        if pair > 0 {
            pairs[i - 1] = Float(i) + second / pair
            pairs[i] = pair / total
        }
    }
    return (1 / total, pairs)
}

/// The shader evaluates wide kernels from their exponent and normalization
/// directly when the coefficients do not fit into five paired taps.
public func makeBlurQuad(_ dstRect: SIMD4<Float>, _ srcRect: SIMD4<Float>, sigma: Float) -> BlurAtlasQuad {
    let s = max(0.001, layerBlurSigma(sigma))
    let radius = min(48, Int(ceilf(3 * s)))
    let exponent = -0.5 / (s * s)
    func weight(_ x: Int) -> Float { expf(Float(x * x) * exponent) }
    var total: Float = 0
    for i in 1...radius { total += weight(i) }
    total = 1 + 2 * total
    var result = BlurAtlasQuad(dstRect: dstRect, srcRect: srcRect)
    if radius > 10 {
        result.taps0 = [exponent, 1 / total, Float(radius), 0]
        result.taps2.w = -1
        return result
    }
    var packed = SIMD16<Float>.zero
    var count = 0
    packed[0] = 1 / total
    for i in stride(from: 1, through: radius, by: 2) {
        let second = i < radius ? weight(i + 1) : 0
        let pair = weight(i) + second
        if pair > 0 {
            packed[1 + 2 * count] = Float(i) + second / pair
            packed[2 + 2 * count] = pair / total
            count += 1
        }
    }
    result.taps0 = [packed[0], packed[1], packed[2], packed[3]]
    result.taps1 = [packed[4], packed[5], packed[6], packed[7]]
    result.taps2 = [packed[8], packed[9], packed[10], Float(count)]
    return result
}

func atlasAdjustedSigma(_ sigma: Float, full: Float, reduced: Float) -> Float {
    let s = max(0.001, layerBlurSigma(sigma))
    let scale = full / max(1, reduced)
    return sqrtf(max(1e-6, s * s - (scale * scale - 1) * 0.25)) / scale
}

/// Prefilter, horizontal blur, vertical blur and reconstruction for a
/// reduced-resolution tile. Each axis accounts for its own sampling variance.
public func makeReducedQuads(_ fullRect: SIMD4<Float>, _ reducedRect: SIMD4<Float>,
                             sigma: Float) -> [BlurAtlasQuad] {
    func adjusted(_ axis: Int) -> Float {
        atlasAdjustedSigma(sigma, full: fullRect[axis], reduced: reducedRect[axis])
    }
    return [
        BlurAtlasQuad(dstRect: reducedRect, srcRect: fullRect),
        makeBlurQuad(reducedRect, reducedRect, sigma: adjusted(2)),
        makeBlurQuad(reducedRect, reducedRect, sigma: adjusted(3)),
        BlurAtlasQuad(dstRect: fullRect, srcRect: reducedRect)
    ]
}
