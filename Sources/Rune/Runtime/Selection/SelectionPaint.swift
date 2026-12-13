/// Only selections and marks participate in vertical seam removal. Keep
/// their slots separate from ordinary fills, even if the colors coincide.
/// Instances live in the enclosing frame's local buffer, including during
/// isolated scale, drag and subtree paints.
struct SelectionRectIndices {
    private(set) var slots: [Int] = []

    mutating func record(_ slot: Int) {
        slots.append(slot)
    }

    mutating func truncate(at count: Int) {
        while let last = slots.last, last >= count { slots.removeLast() }
    }

    mutating func shift(from start: Int, by delta: Int) {
        guard delta != 0 else { return }
        for position in slots.indices.reversed() {
            guard slots[position] >= start else { break }
            slots[position] = max(0, slots[position] + delta)
        }
    }

    /// Rounding a pair of adjoining lines or growing a chip can make two
    /// translucent rectangles overlap. Preserve same-line fragments and
    /// independent columns, and keep whichever line was painted first.
    func clamp<P: SelectionPaintRect>(
        _ rect: inout SIMD4<Float>, against out: [P], fill: SIMD4<Float>, clip: SIMD4<Float>,
        skipping skip: Int? = nil
    ) {
        for index in slots.reversed() {
            guard rect.w > 0 else { return }
            guard index != skip, out.indices.contains(index) else { continue }
            let old = out[index]
            guard old.selectionIsRect, old.params.x == 0, old.fill == fill, old.clip == clip else { continue }
            Self.trim(&rect, against: old.rect)
        }
    }

    static func trim(_ rect: inout SIMD4<Float>, against other: SIMD4<Float>) {
        guard other.w > 0, other.x < rect.x + rect.z, other.x + other.z > rect.x,
              abs(rect.y - other.y) >= 0.5 * min(other.w, rect.w) else { return }
        let bottom = rect.y + rect.w
        if other.y < rect.y && other.y + other.w > rect.y {
            rect.y = other.y + other.w
            rect.w = max(0, bottom - rect.y)
        } else if other.y > rect.y && other.y < bottom {
            rect.w = other.y - rect.y
        }
    }

    @discardableResult
    mutating func append<P: SelectionPaintRect>(_ primitive: P, into out: inout [P]) -> Bool {
        var next = primitive
        clamp(&next.rect, against: out, fill: primitive.fill, clip: primitive.clip)
        guard next.rect.w > 0 else { return false }
        record(out.count)
        out.append(next)
        return true
    }
}
