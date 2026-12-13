import Foundation
#if os(Android)
import Android
#endif

// Stable across processes and languages. Render markers carry this hash so a
// side-table-only change invalidates retained layers and damage comparisons.
struct FilterHash {
    private(set) var value: UInt64 = 0

    mutating func word(_ w: UInt64) {
        value = ((value << 5 | value >> 59) ^ w) &* 0x517c_c1b7_2722_0a95
    }

    mutating func scalar(_ v: Float) { word(v == 0 ? 0 : UInt64(v.bitPattern)) }

    mutating func vector<V: SIMD>(_ v: V) where V.Scalar == Float {
        for i in v.indices { scalar(v[i]) }
    }
}

func cleanFilterValue(_ v: Float) -> Float { v.isFinite && v != 0 ? v : 0 }

func cleanFilterVector<V: SIMD>(_ v: V) -> V where V.Scalar == Float {
    var result = v
    for i in v.indices { result[i] = cleanFilterValue(v[i]) }
    return result
}

/// A linear alpha mask is evaluated once on the flattened layer, so overlapping
/// children stay opaque relative to one another.
public struct LayerMaskDraw: Sendable, Equatable {
    public static let maxStops = 16
    public var layerInstance: UInt32
    public private(set) var boxRect: SIMD4<Float>
    public let angle: Float
    public let stops: [SIMD2<Float>]
    public var stopCount: Int { stops.count }

    public init(layerInstance: UInt32, boxRect: SIMD4<Float>, angle: Float, stops: [(Float, Float)]) {
        self.layerInstance = layerInstance
        self.boxRect = cleanFilterVector(boxRect)
        self.angle = cleanFilterValue(angle)
        func unit(_ v: Float) -> Float { v > 0 ? min(1, v) : 0 }
        self.stops = stops.prefix(Self.maxStops).map { SIMD2(unit($0.0), unit($0.1)) }
    }

    public var stateHash: UInt64 {
        var h = FilterHash()
        h.vector(boxRect)
        h.scalar(angle)
        h.word(UInt64(stopCount))
        for stop in stops { h.vector(stop) }
        return h.value
    }

    public mutating func translate(dx: Float, dy: Float) {
        boxRect.x += dx
        boxRect.y += dy
    }

    public var centerAndAxis: (center: SIMD2<Float>, axis: SIMD2<Float>) {
        let direction = SIMD2(sin(angle), -cos(angle))
        let span = abs(direction.x) * max(0, boxRect.z) + abs(direction.y) * max(0, boxRect.w)
        let center = SIMD2(boxRect.x + boxRect.z * 0.5, boxRect.y + boxRect.w * 0.5)
        return (center, direction / max(span, 1e-3))
    }

    public func evalAlpha(_ pos: SIMD2<Float>) -> Float {
        guard var prev = stops.first, let last = stops.last else { return 1 }
        let (center, axis) = centerAndAxis
        let d = pos - center
        let t = 0.5 + d.x * axis.x + d.y * axis.y
        if t < prev.x { return prev.y }
        if t >= last.x { return last.y }
        for next in stops.dropFirst() {
            if t < next.x {
                let span = next.x - prev.x
                let u = span > 1e-6 ? max(0, min(1, (t - prev.x) / span)) : 0
                return max(0, min(1, prev.y + (next.y - prev.y) * u))
            }
            prev = next
        }
        return last.y
    }

    public func toUniforms() -> [SIMD4<Float>] {
        let (center, axis) = centerAndAxis
        var data = [SIMD4<Float>](repeating: .zero, count: 10)
        data[0] = SIMD4(center.x, center.y, axis.x, axis.y)
        data[1].x = Float(stopCount)
        for (i, stop) in stops.enumerated() {
            let slot = 2 + (i >> 1)
            let lane = (i & 1) * 2
            data[slot][lane] = stop.x
            data[slot][lane + 1] = stop.y
        }
        return data
    }
}

/// Pixel displacements over the shutter interval. Each point has velocity
/// offset + linear × (point − pivot), clamped in length to the device limit.
public struct LayerMotionBlurDraw: Sendable, Equatable {
    public static let maxMotionBlurRadius: Float = 128
    public static let minMotionBlurPx: Float = 0.25
    public static let maxMotionBlurTaps = 64

    public var layerInstance: UInt32
    public private(set) var boxRect: SIMD4<Float>
    public private(set) var pivot: SIMD2<Float>
    public let offset: SIMD2<Float>
    public let linear: SIMD4<Float>
    public let maxRadius: Float
    public let smoothShutter: Bool
    public let reachPx: SIMD2<Float>

    public init?(layerInstance: UInt32, boxRect: SIMD4<Float>, pivot: SIMD2<Float>,
                 offset: SIMD2<Float>, linear: SIMD4<Float>, maxRadius: Float, smoothShutter: Bool) {
        self.layerInstance = layerInstance
        let r = cleanFilterVector(boxRect)
        self.boxRect = r
        let pivot = cleanFilterVector(pivot)
        self.pivot = pivot
        let offset = cleanFilterVector(offset)
        self.offset = offset
        let linear = cleanFilterVector(linear)
        self.linear = linear
        let cap = min(Self.maxMotionBlurRadius, cleanFilterValue(maxRadius))
        guard cap >= Self.minMotionBlurPx, r.z > 0, r.w > 0 else { return nil }
        self.maxRadius = cap
        self.smoothShutter = smoothShutter
        var reach = SIMD2<Float>.zero
        var maxLen: Float = 0
        for p in [SIMD2(r.x, r.y), SIMD2(r.x + r.z, r.y), SIMD2(r.x, r.y + r.w),
                  SIMD2(r.x + r.z, r.y + r.w), pivot] {
            let v = Self.field(p - pivot, offset: offset, linear: linear)
            let (clamped, len) = Self.clamped(v, cap)
            maxLen = max(maxLen, len)
            reach.x = max(reach.x, abs(clamped.x))
            reach.y = max(reach.y, abs(clamped.y))
        }
        guard maxLen >= Self.minMotionBlurPx else { return nil }
        self.reachPx = SIMD2(min(reach.x, cap), min(reach.y, cap)) * 0.5
    }

    public var stateHash: UInt64 {
        var h = FilterHash()
        h.vector(boxRect)
        h.vector(pivot)
        h.vector(offset)
        h.vector(linear)
        h.scalar(maxRadius)
        h.word(smoothShutter ? 1 : 0)
        h.vector(reachPx)
        return h.value
    }

    private static func field(_ d: SIMD2<Float>, offset: SIMD2<Float>, linear m: SIMD4<Float>) -> SIMD2<Float> {
        let x = offset.x + m.x * d.x + m.y * d.y
        let y = offset.y + m.z * d.x + m.w * d.y
        return SIMD2(x, y)
    }

    private static func clamped(_ v: SIMD2<Float>, _ cap: Float) -> (SIMD2<Float>, Float) {
        let length = hypot(v.x, v.y)
        guard length.isFinite, length > 0 else { return (.zero, 0) }
        return length > cap ? (v * (cap / length), cap) : (v, length)
    }

    public static func composeFields(
        parentPivot: SIMD2<Float>, parentOffset: SIMD2<Float>, parentLinear: SIMD4<Float>,
        childPivot: SIMD2<Float>, childOffset: SIMD2<Float>, childLinear: SIMD4<Float>
    ) -> (offset: SIMD2<Float>, linear: SIMD4<Float>) {
        let parent = field(childPivot - parentPivot, offset: parentOffset, linear: parentLinear)
        return (cleanFilterVector(childOffset + parent), cleanFilterVector(childLinear + parentLinear))
    }

    public mutating func translate(dx: Float, dy: Float) {
        boxRect.x += dx
        boxRect.y += dy
        pivot += SIMD2(dx, dy)
    }

    private func velocityAndLength(_ pos: SIMD2<Float>) -> (SIMD2<Float>, Float) {
        Self.clamped(Self.field(pos - pivot, offset: offset, linear: linear), maxRadius)
    }

    public func velocity(at pos: SIMD2<Float>) -> SIMD2<Float> { velocityAndLength(pos).0 }

    private static func taps(_ length: Float) -> Int {
        length < minMotionBlurPx ? 1 : max(3, min(maxMotionBlurTaps, Int(ceil(length))))
    }

    public func tapCount(at pos: SIMD2<Float>) -> Int { Self.taps(velocityAndLength(pos).1) }

    /// Inclusive lower and exclusive upper bounds, in device pixels.
    public var smearBounds: SIMD4<Float> {
        SIMD4(boxRect.x - reachPx.x, boxRect.y - reachPx.y,
              boxRect.x + boxRect.z + reachPx.x, boxRect.y + boxRect.w + reachPx.y)
    }

    public func sample(at pos: SIMD2<Float>, pixel: (SIMD2<Float>) -> SIMD4<Float>) -> SIMD4<Float> {
        let (velocity, length) = velocityAndLength(pos)
        let n = Self.taps(length)
        if n == 1 { return pixel(pos) }
        var total = SIMD4<Float>.zero
        var sum: Float = 0
        let invN = 1 / Float(n)
        for i in 0..<n {
            let t = (Float(i) + 0.5) * invN - 0.5
            let weight = smoothShutter ? 0.5 * (1 + cos(2 * Float.pi * t)) : 1
            total += pixel(pos - t * velocity) * weight
            sum += weight
        }
        return total / max(1e-4, sum)
    }

    public func evalBoxCoverage(_ pos: SIMD2<Float>) -> Float {
        sample(at: pos) { p in
            let r = boxRect
            let inside = p.x >= r.x && p.x < r.x + r.z && p.y >= r.y && p.y < r.y + r.w
            return SIMD4(repeating: inside ? 1 : 0)
        }.w
    }

    public func toUniforms() -> [SIMD4<Float>] {
        [SIMD4(pivot.x, pivot.y, offset.x, offset.y), linear,
         SIMD4(reachPx.x, reachPx.y, maxRadius, smoothShutter ? 1 : 0)]
    }
}

public struct BackdropFilterDraw: Sendable, Equatable {
    public var instance: UInt32
    public let matrix: ColorMatrix

    public init(instance: UInt32, matrix: ColorMatrix) {
        self.instance = instance
        self.matrix = matrix.canonicalized()
    }

    public var stateHash: UInt64 {
        // Rust hashes a [u32; 20] as a length-prefixed slice of native bytes.
        var h = FilterHash()
        let values = matrix.toArray()
        h.word(UInt64(values.count))
        for value in values {
            let bits = value == 0 ? 0 : value.bitPattern
            for b in 0..<4 { h.word(UInt64((bits >> (8 * b)) & 255)) }
        }
        return h.value
    }

    public var preservesAlpha: Bool {
        matrix.red.w == 0 && matrix.green.w == 0 && matrix.blue.w == 0
            && matrix.alpha.w == 1 && matrix.offset.w == 0
    }

    public func toUniforms() -> [SIMD4<Float>] {
        var rows: [SIMD4<Float>] = []
        for i in 0..<4 {
            rows.append(SIMD4(matrix.red[i], matrix.green[i], matrix.blue[i], matrix.alpha[i]))
        }
        rows.append(matrix.offset)
        return rows
    }
}
