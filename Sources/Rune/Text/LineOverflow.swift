import RuneMotion

extension TextLayoutBox {
    /// Distance from the viewport start to the far edge of an overflowing
    /// nowrap row. The caret needs two points at the trailing end of a field.
    internal func nowrapScrollEdge(
        x: Float, width: Float, viewport: Float, left: Float, right: Float,
        rtl: Bool, input: Bool
    ) -> Float? {
        let pad: Float = input ? 2 : 0
        if rtl {
            let low = shaped.lineExtent(scale: pixelScale).lowerBound
            guard low < -0.5 else { return nil }
            return viewport - (x + left + low.rounded(.down) - max(left, pad))
        }
        let full = paragraphs.map { $0.fullWidth / pixelScale } ?? shaped.size.x
        guard full > max(0, width - left - right) + 0.5 else { return nil }
        return x + left + full.rounded(.up) + max(right, pad)
    }

    /// Distance beyond the leaf's left and right edges, in layout points.
    /// A wide code row must scroll with surrounding prose without forcing
    /// the prose itself to lay out at the code row's intrinsic width.
    internal func lineOutset(width: Float, left: Float, right: Float, input: Bool) -> Vec2 {
        let nowrap = style.hasNowrapLine
        guard nowrap || style.hasOutdent else { return .zero }
        let range = shaped.lineExtent(scale: pixelScale)
        var high = range.upperBound
        if nowrap {
            let full = paragraphs.map { $0.fullWidth / pixelScale } ?? shaped.size.x
            high = max(high, full + max(input ? 2 : 0, right))
        }
        return Vec2(max(0, -left - range.lowerBound), max(0, left + high - width))
    }
}

extension Runtime {
    /// Shared by hit testing, paint culling and input clipping. The element's
    /// own layout rect stays unchanged, so local coordinates remain stable.
    internal func textOutset(_ el: borrowing El<State>, id: NodeId, width: Float, scale: Float) -> Vec2 {
        guard scale > 0, !el.textStyle.lineLayouts.isEmpty || el.textStyle.textIndent < 0,
              let record = nodeTextLayouts[id] else { return .zero }
        let pad = el.layout.padding
        let extra = record.box.lineOutset(width: width / scale, left: pad.left, right: pad.right, input: record.isInput)
        return Vec2(extra.x * scale, extra.y * scale)
    }
}

extension MotionRect {
    @inline(__always)
    internal func expandedHorizontally(_ amount: Vec2) -> MotionRect {
        MotionRect(left: left - amount.x, top: top, right: right + amount.y, bottom: bottom)
    }
}
