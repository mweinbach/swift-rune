import RuneMotion

/// X Shape uses physical signed origins and unsigned extents. Rounding each
/// edge after scaling preserves fractional hit targets on HiDPI displays.
enum X11OverlayInput {
    static func rect(_ r: MotionRect, scale: Float) -> SIMD4<Int32>? {
        guard !r.left.isNaN, !r.top.isNaN, !r.right.isNaN, !r.bottom.isNaN,
              scale.isFinite, scale > 0 else { return nil }
        let x = min(Float(Int16.max), max(0, (r.left * scale).rounded(.down)))
        let y = min(Float(Int16.max), max(0, (r.top * scale).rounded(.down)))
        let w = min(Float(UInt16.max), (r.right * scale).rounded(.up) - x)
        let h = min(Float(UInt16.max), (r.bottom * scale).rounded(.up) - y)
        guard w > 0 && h > 0 else { return nil }
        return SIMD4(Int32(x), Int32(y), Int32(w), Int32(h))
    }
}

/// Compare the projected shape before allocating or contacting the window
/// server. A failed update leaves the last acknowledged region intact.
struct OverlayInputShape {
    private(set) var requiresRetry = false
    private var all: Bool?
    private var last: [SIMD4<Int32>] = []
    private var scratch: [SIMD4<Int32>] = []

    @discardableResult
    mutating func apply(
        _ regions: [MotionRect], all: Bool, x11Scale: Float?,
        submit: ([SIMD4<Int32>]) -> Bool
    ) -> Bool {
        func projected(_ r: MotionRect) -> SIMD4<Int32>? {
            if let scale = x11Scale { return X11OverlayInput.rect(r, scale: scale) }
            return LayerShellPlacement.inputRect([r.left, r.top, r.right, r.bottom])
        }
        requiresRetry = false
        if self.all == all {
            if all { return false }
            var index = 0
            for r in regions {
                guard let rect = projected(r) else { continue }
                guard index < last.count, last[index] == rect else {
                    index = -1
                    break
                }
                index += 1
            }
            if index == last.count { return false }
        }
        scratch.removeAll(keepingCapacity: true)
        if !all {
            for r in regions {
                if let rect = projected(r) { scratch.append(rect) }
            }
        }
        guard submit(scratch) else {
            requiresRetry = true
            return false
        }
        swap(&last, &scratch)
        self.all = all
        return true
    }
}
