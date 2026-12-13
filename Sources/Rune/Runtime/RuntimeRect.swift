// crates/rune/src/runtime/rect.rs

/// Edge coordinates, [left, top, right, bottom]. An intersection of
/// separated rectangles remains inverted, as required by the clip tests.
enum RuntimeRect {
    // The reference renderer retains the second edge on a tie. Signed zero
    // matters for cache keys even when the coordinates compare equal.
    @inline(__always)
    private static func lower(_ a: Float, _ b: Float) -> Float {
        a == b ? b : Float.minimum(a, b)
    }

    @inline(__always)
    private static func upper(_ a: Float, _ b: Float) -> Float {
        a == b ? b : Float.maximum(a, b)
    }

    @inline(__always)
    static func union(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(lower(a.x, b.x), lower(a.y, b.y),
              upper(a.z, b.z), upper(a.w, b.w))
    }

    @inline(__always)
    static func intersect(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(upper(a.x, b.x), upper(a.y, b.y),
              lower(a.z, b.z), lower(a.w, b.w))
    }

    @inline(__always)
    static func edges(xywh: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(xywh.x, xywh.y, xywh.x + xywh.z, xywh.y + xywh.w)
    }

    @inline(__always)
    static func union(_ a: SIMD4<Float>, xywh: SIMD4<Float>) -> SIMD4<Float> {
        union(a, edges(xywh: xywh))
    }

    @inline(__always)
    static func inset(_ edge: SIMD4<Float>, by amount: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(edge.x + amount.x, edge.y + amount.y, edge.z - amount.z, edge.w - amount.w)
    }

    @inline(__always)
    static func union<T: FixedWidthInteger>(_ a: SIMD4<T>, _ b: SIMD4<T>) -> SIMD4<T> {
        SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }
}
