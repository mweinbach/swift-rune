import Foundation
#if os(Android)
import Android
#endif
import RuneMotion
import RuneRef

public let layerAffineParam: Float = 3
public let layerMaskParam: Float = 4
public let layerPerspectiveParam: Float = 5
public let layerMotionBlurParam: Float = 6
public let layerScrollFadeBlurParam: Float = 7
public let layerFadeStopsParam: Float = 9
public let LAYER_FADE_STOPS_PARAM = layerFadeStopsParam

extension RenderInstance {
    /// A matched flight may outlive its scrollport. Keep its explicit
    /// transfer curve on the enclosing marker while another viewport
    /// supplies the frame-wide curve.
    public func withFadeStops(_ stops: SIMD2<Float>) -> Self {
        guard params.y == KIND_LAYER else { return self }
        var result = self
        result.params.w = layerFadeStopsParam
        result.fill.x = stops.x
        result.fill.y = stops.y
        return result
    }

    public var layerFadeStops: SIMD2<Float>? {
        params.y == KIND_LAYER && params.w == layerFadeStopsParam ? SIMD2(fill.x, fill.y) : nil
    }
}

/// A forward transform and its coordinate conventions in the shared render stream.
public enum RenderLayerTransform: Sendable, Equatable {
    case rotation(angle: Float, pivot: SIMD2<Float>)
    case affine([Float])
    case perspective([Float])

    internal var matrix: LayerTransform {
        switch self {
        case let .affine(coefficients): return LayerTransform(affine: coefficients.count == 6 ? coefficients : [0,0,0,0,0,0])
        case let .perspective(coefficients): return LayerTransform(homography: coefficients.count == 9 ? coefficients : Array(repeating: 0, count: 9))
        case let .rotation(angle, pivot):
            let c = cosf(angle), s = sinf(angle)
            let dx = pivot.x - (c * pivot.x - s * pivot.y)
            let dy = pivot.y - (s * pivot.x + c * pivot.y)
            return LayerTransform(affine: [c, -s, s, c, dx, dy])
        }
    }

    public var isFinite: Bool {
        switch self {
        case let .rotation(angle, pivot): return angle.isFinite && pivot.x.isFinite && pivot.y.isFinite
        case let .affine(m): return m.count == 6 && m.allSatisfy(\.isFinite)
        case let .perspective(h): return h.count == 9 && h.allSatisfy(\.isFinite)
        }
    }

    public var isSingular: Bool {
        if case .rotation = self { return !isFinite }
        return matrix.inverse == nil
    }

    public func toMatrix() -> [Float] {
        switch self {
        case let .rotation(angle, pivot):
            let s = sin(angle), c = cos(angle)
            return [c, -s, s, c, pivot.x - c * pivot.x + s * pivot.y, pivot.y - s * pivot.x - c * pivot.y]
        case let .affine(m): return m
        case let .perspective(h): return perspectiveApproxAffine(h)
        }
    }

    public func toHomography() -> [Float] {
        if case let .perspective(h) = self { return h }
        let m = toMatrix()
        guard m.count == 6 else { return Array(repeating: 0, count: 9) }
        return [m[0],m[1],m[4],m[2],m[3],m[5],0,0,1]
    }

    public func forwardBounds(_ edges: SIMD4<Float>) -> SIMD4<Float> {
        switch self {
        case let .rotation(angle, pivot): return RenderInstance.turnedBounds(edges, angle: angle, pivot: pivot)
        case let .affine(m): return affineBounds(edges, m)
        case let .perspective(h): return perspectiveBounds(edges, h)
        }
    }

    public func hashBits() -> [UInt32] {
        var words = [UInt32](repeating: 0, count: 10)
        let values: [Float]
        switch self {
        case let .rotation(angle, pivot): words[0] = 1; values = [angle,pivot.x,pivot.y]
        case let .affine(m): words[0] = 2; values = m
        case let .perspective(h): words[0] = 3; values = h
        }
        for (i, value) in values.prefix(9).enumerated() { words[i + 1] = value == 0 ? 0 : value.bitPattern }
        return words
    }

    public func bounds(_ edges: SIMD4<Float>) -> SIMD4<Float>? {
        if case let .rotation(angle, pivot) = self {
            return RenderInstance.turnedBounds(edges, angle: angle, pivot: pivot)
        }
        let transform = matrix
        guard transform.inverse != nil else { return nil }
        return transform.bounds(edges)
    }

    public func inverseBounds(_ edges: SIMD4<Float>) -> SIMD4<Float>? {
        guard isFinite else { return nil }
        if case let .rotation(angle, pivot) = self {
            return RenderInstance.turnedBounds(edges, angle: -angle, pivot: pivot)
        }
        return matrix.inverse?.bounds(edges)
    }

    public func project(_ point: SIMD2<Float>) -> SIMD2<Float>? { matrix.project(point) }
    public func unproject(_ point: SIMD2<Float>) -> SIMD2<Float>? {
        if case let .affine(m) = self { return unturnPoint2x3(m, point) }
        return matrix.inverse?.project(point)
    }
}

/// Conjugate a homography by a translation so that moving an entire subtree
/// preserves the local pivot of a projected layer. All arithmetic before
/// storage is double precision to limit cancellation on large scroll offsets.
public func translateHomography3x3(_ h: [Float], dx: Float, dy: Float) -> [Float] {
    precondition(h.count == 9)
    let m = h.map(Double.init)
    let x = Double(dx), y = Double(dy)
    let w = m[8] - m[6] * x - m[7] * y
    let a = m[0] + x * m[6], b = m[1] + x * m[7]
    let c = m[3] + y * m[6], d = m[4] + y * m[7]
    let tx = m[2] - m[0] * x - m[1] * y + x * w
    let ty = m[5] - m[3] * x - m[4] * y + y * w
    let result = [a, b, tx, c, d, ty, m[6], m[7], w].map(Float.init)
    return result.allSatisfy(\.isFinite) ? result : Array(repeating: 0, count: 9)
}

public func homographyJacobian2x2(_ h: [Float], at point: SIMD2<Float>) -> SIMD4<Double> {
    precondition(h.count == 9)
    let m = h.map(Double.init), x = Double(point.x), y = Double(point.y)
    if m[6] == 0 && m[7] == 0 && m[8] == 1 { return SIMD4(m[0], m[1], m[3], m[4]) }
    let w = m[6] * x + m[7] * y + m[8]
    guard w.isFinite, w > 1e-6 else { return .zero }
    let sx = (m[0] * x + m[1] * y + m[2]) / w
    let sy = (m[3] * x + m[4] * y + m[5]) / w
    return SIMD4(m[0] - sx*m[6], m[1] - sx*m[7], m[3] - sy*m[6], m[4] - sy*m[7]) / w
}

extension RenderInstance {
    public var isAffineLayer: Bool { params.y == KIND_LAYER && params.w == layerAffineParam }
    public var isPerspectiveLayer: Bool { params.y == KIND_LAYER && params.w == layerPerspectiveParam }

    public var layerTransform: RenderLayerTransform? {
        guard params.y == KIND_LAYER else { return nil }
        if isAffineLayer { return .affine([border.x, border.y, border.z, border.w, uv.x, uv.y]) }
        if isPerspectiveLayer {
            return .perspective([border.x, border.y, uv.x, border.z, border.w, uv.y, fill.x, fill.y, fill.z])
        }
        if border.y != 0 { return .rotation(angle: border.y, pivot: SIMD2(border.z, border.w)) }
        return nil
    }

    public func affine(_ matrix: [Float]) -> Self {
        guard params.y == KIND_LAYER, matrix.count == 6 else { return self }
        var result = self
        result.params.w = layerAffineParam
        result.border = SIMD4(matrix[0], matrix[1], matrix[2], matrix[3])
        result.uv.x = matrix[4]
        result.uv.y = matrix[5]
        return result
    }

    public func perspective(_ matrix: [Float]) -> Self {
        guard params.y == KIND_LAYER, matrix.count == 9 else { return self }
        var result = self
        result.params.w = layerPerspectiveParam
        result.border = SIMD4(matrix[0], matrix[1], matrix[3], matrix[4])
        result.uv.x = matrix[2]
        result.uv.y = matrix[5]
        result.fill = SIMD4(matrix[6], matrix[7], matrix[8], fill.w)
        return result
    }

    public func withLayerTransform(_ transform: RenderLayerTransform) -> Self {
        switch transform {
        case let .rotation(angle, pivot): return turned(angle: angle, pivot: pivot)
        case let .affine(coefficients): return affine(coefficients)
        case let .perspective(coefficients): return perspective(coefficients)
        }
    }

    private var layerFlags: UInt16 {
        params.y == KIND_LAYER ? UInt16(exactly: params.x) ?? 0 : 0
    }

    public var layerBlend: RenderBlend { layerFlags & 1 == 0 ? .sourceOver : .plusLighter }
    public var layerBlendMode: BlendMode { BlendMode(rawValue: UInt8((layerFlags >> 1) & 0x7f)) ?? .normal }
    public func withBlendMode(_ mode: BlendMode) -> Self {
        guard params.y == KIND_LAYER else { return self }
        var result = self
        result.params.x = Float((layerFlags & 0x101) | (UInt16(mode.rawValue) << 1))
        return result
    }

    /// Keeps a transparent backing even for an otherwise inline layer.
    public var layerIsolated: Bool { layerFlags & 0x100 != 0 }

    public func withIsolated(_ isolated: Bool) -> Self {
        guard params.y == KIND_LAYER else { return self }
        var result = self
        result.params.x = Float(isolated ? layerFlags | 0x100 : layerFlags & ~0x100)
        return result
    }

    public func isolated() -> Self { withIsolated(true) }

    /// Tangent of an effect slot's horizontal lean, in the same coordinate
    /// system as the signed distance field used for the element's box.
    public var effectSlant: Float { params.y == KIND_EFFECT ? border.z : 0 }

    public var boxSlant: Float {
        if params.y == KIND_RECT && uv.z == 0 && uv.w < 0 { return uv.x }
        if params.y == KIND_RADIAL && uv.z == 0 { return uv.w }
        return 0
    }

    public func slant(_ tangent: Float) -> Self {
        guard tangent.isFinite, tangent != 0, rect.w > 0, rect.z > 0 else { return self }
        var result = self
        let t = min(rect.z / rect.w, max(-rect.z / rect.w, tangent))
        if params.y == KIND_RECT && (uv == .zero || boxSlant != 0) {
            result.uv = SIMD4(t, 0, 0, -1)
        } else if params.y == KIND_RADIAL && uv.z == 0 {
            result.uv.w = t
        } else if params.y == KIND_EFFECT {
            result.border.z = t
        }
        return result
    }
}

extension RenderLayerTransform {
    var requiresMatrix: Bool {
        if case .rotation = self { return false }
        return true
    }
}

extension El {
    /// The scrolling fast path only handles plain, axis-aligned paint.
    var requiresExtendedPaint: Bool {
        guard _cold != nil else { return false }
        return hasLayerAffine || hasPerspectiveTransform || slant != 0 || mask != nil || blendMode != .normal
            || motionBlur != nil || colorMatrix != nil || backdropColorMatrix != nil
            || shadowOutside || dotCycleSpec != nil || !textDecorations.isEmpty || liveBindings.contains {
                $0.target == .rotateY || $0.target == .rotateX || $0.target == .motionBlur || $0.target == .motionBlurAffine
            }
    }

    func resolveLayerTransform(rotateX: Float? = nil, rotateY: Float, pivot: SIMD2<Float>, scale: Float) -> RenderLayerTransform? {
        if !hasLayerAffine && !hasTransform3D && (rotateX ?? self.rotateX) == 0 && rotateY == 0 {
            return abs(rotate) > 1e-6 ? .rotation(angle: rotate, pivot: pivot) : nil
        }
        guard let t = resolvedTurn(
            rotate: rotate, rotateX: rotateX, rotateY: rotateY, pivot: Vec2(pivot.x, pivot.y), pixelsPerPoint: scale
        ) else { return nil }
        if t.isAffine { return .affine([t.a, t.b, t.c, t.d, t.tx, t.ty]) }
        return .perspective(t.homography)
    }
}

/// A constant normal-distance outline must also expand horizontally along
/// the tilted sides. Clamp the tangent against the original box first.
func slantedOutline(_ outer: SIMD4<Float>, of box: SIMD4<Float>, tangent: Float)
    -> (rect: SIMD4<Float>, uv: SIMD4<Float>) {
    guard tangent != 0, tangent.isFinite, box.z > 0, box.w > 0 else { return (outer, .zero) }
    let t = max(-box.z / box.w, min(box.z / box.w, tangent))
    let g = (outer.w - box.w) * 0.5
    let dx = g * (sqrtf(1 + t * t) + abs(t))
    return (SIMD4(box.x - dx, outer.y, max(0, box.z + 2 * dx), outer.w), SIMD4(t, 0, 0, -1))
}
