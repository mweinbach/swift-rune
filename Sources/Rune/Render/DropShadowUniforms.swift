import Foundation

// Inline, 16-byte-aligned vectors for the public uniform ABI on deployment
// targets predating Swift's InlineArray. Each block contains only SIMD4s.
private protocol DropShadowUniformRows: RandomAccessCollection, MutableCollection, Sendable
    where Element == SIMD4<Float>, Index == Int {}

extension DropShadowUniformRows {
    public var startIndex: Int { 0 }
    public var endIndex: Int { MemoryLayout<Self>.size / MemoryLayout<Element>.stride }

    public subscript(position: Int) -> Element {
        get {
            precondition(indices.contains(position))
            return withUnsafeBytes(of: self) {
                $0.load(fromByteOffset: position * MemoryLayout<Element>.stride, as: Element.self)
            }
        }
        set {
            precondition(indices.contains(position))
            withUnsafeMutableBytes(of: &self) {
                $0.storeBytes(of: newValue, toByteOffset: position * MemoryLayout<Element>.stride, as: Element.self)
            }
        }
    }
}

public struct DropShadowRows4: DropShadowUniformRows {
    private var a = SIMD4<Float>.zero, b = SIMD4<Float>.zero, c = SIMD4<Float>.zero, d = SIMD4<Float>.zero
    public init() {}
}

public struct DropShadowRows16: DropShadowUniformRows {
    private var a = DropShadowRows4(), b = DropShadowRows4(), c = DropShadowRows4(), d = DropShadowRows4()
    public init() {}
}

public struct DropShadowRows128: DropShadowUniformRows {
    private var a = DropShadowRows16(), b = DropShadowRows16(), c = DropShadowRows16(), d = DropShadowRows16()
    private var e = DropShadowRows16(), f = DropShadowRows16(), g = DropShadowRows16(), h = DropShadowRows16()
    public init() {}
}

public struct DropShadowBlurUniforms: Sendable {
    public var config = SIMD4<Float>.zero
    public var mapping = SIMD4<Float>.zero
    public var srcInfo = SIMD4<Float>.zero
    public var taps = DropShadowRows128()
    public init() {}
}

public struct DropShadowCompositeUniforms: Sendable {
    public var reach = SIMD4<Float>.zero
    public var originMeta = SIMD4<Float>.zero
    public var blurMap = DropShadowRows4()
    public var blurSize = DropShadowRows4()
    public var shadowGeo = DropShadowRows16()
    public var shadowColor = DropShadowRows16()
    public init() {}
}

/// Pair adjacent Gaussian samples at their weighted centroid. Each pair
/// needs just one linear texture lookup per side of the center sample.
public func buildGaussianUniforms(_ sigma: Float) -> DropShadowBlurUniforms {
    let sigma = min(MAX_DROP_SHADOW_SIGMA, max(0.001, sigma.isFinite ? sigma : 0))
    let radius = Int((3 * sigma).rounded(.up))
    func weight(_ x: Int) -> Float {
        let d = Float(x) / sigma
        return expf(-0.5 * d * d)
    }
    var oneSide: Float = 0
    for x in 1...radius { oneSide += weight(x) }
    let sum = 1 + 2 * oneSide
    var u = DropShadowBlurUniforms()
    u.taps[0].y = 1 / sum
    var count = 1
    for x in stride(from: 1, through: radius, by: 2) {
        let a = weight(x), b = x == radius ? 0 : weight(x + 1)
        let w = a + b
        if w > 0 {
            u.taps[count] = SIMD4(Float(x) + b / w, w / sum, 0, 0)
            count += 1
        }
    }
    u.config.w = Float(count)
    return u
}

extension DropShadowBlurUniforms {
    /// Large kernels first average the covered alpha into a smaller texture.
    /// The box prefilter's variance is removed separately on each axis.
    static func passes(size: SIMD2<UInt32>, sigma: Float, srcInfo: SIMD4<Float>,
                       additive: Bool) -> [Self] {
        let sigma = min(MAX_DROP_SHADOW_SIGMA, max(0.001, sigma.isFinite ? sigma : 0))
        let (pad, padded, reduced) = dropShadowBlurDimensions(contentSize: size, sigma: sigma)
        let scale = padded / reduced
        let direct = reduced == padded
        func pass(mode: Float, pitch: Float, axis: SIMD2<Float>) -> Self {
            let variance = (pitch * pitch - 1) * 0.25
            let effective = direct ? sigma : max(1e-6, sigma * sigma - variance).squareRoot() / pitch
            var u = mode == 2 ? Self() : buildGaussianUniforms(effective)
            u.config = SIMD4(reduced.x, reduced.y, mode, u.config.w)
            u.mapping = SIMD4(axis.x, axis.y, pad, additive ? 1 : 0)
            u.srcInfo = srcInfo
            return u
        }
        var result: [Self] = []
        if !direct { result.append(pass(mode: 2, pitch: 1, axis: scale)) }
        result.append(pass(mode: direct ? 3 : 0, pitch: scale.x, axis: [1, 1]))
        result.append(pass(mode: 1, pitch: scale.y, axis: [1, 1]))
        return result
    }
}
