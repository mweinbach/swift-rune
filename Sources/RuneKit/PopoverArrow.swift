import Rune

let defaultPopoverArrowSize: Float = 6

/// Fit the arrow's base against the straight part of the rounded panel.
func arrowSpan(
    edgeLength: Float, radius: Float, size: Float, align: Align, anchorCenter: Float?
) -> (center: Float, halfBase: Float)? {
    guard size.isFinite, size > 0, edgeLength.isFinite, edgeLength > 0 else { return nil }
    let lo = min(max(0, radius), edgeLength / 2)
    let hi = edgeLength - lo
    let half = min(size, max(0, hi - lo) / 2)
    guard half > 0 else { return nil }
    let minCenter = lo + half
    let maxCenter = hi - half
    let center: Float
    if minCenter >= maxCenter {
        center = (lo + hi) / 2
    } else if let anchorCenter, anchorCenter.isFinite {
        center = max(minCenter, min(maxCenter, anchorCenter))
    } else {
        center = switch align {
        case .start: minCenter
        case .center: (lo + hi) / 2
        case .end: maxCenter
        }
    }
    return (center, half)
}

struct PopoverArrow {
    var side: Side
    var align: Align
    var size: Float
    var radius: Float
    var fill: Color
    var border: Color
    var borderWidth: Float = 1

    private var horizontal: Bool { side == .top || side == .bottom }
    private var opaque: Bool { fill.a >= 1 - Float.ulpOfOne }
    private var hasBorder: Bool { borderWidth > 0 && border.a > 0 }
    private var overlap: Float { opaque && hasBorder ? borderWidth : 0 }

    private func crossSpan(_ key: String) -> Vec2? {
        let index = horizontal ? 0 : 1
        let span: Vec2?? = windowLayoutWith(key) { bounds -> Vec2? in
            guard bounds.count >= 4, bounds[index].isFinite, bounds[index + 2].isFinite else { return nil }
            return Vec2(bounds[index], bounds[index + 2])
        }
        return span ?? nil
    }

    func shape(_ half: Float, offset: Float) -> Shape {
        let halfWidth = borderWidth * 0.5
        let tipInset = hasBorder ? min(halfWidth, half * 0.5) : 0
        // Work along the panel edge and outward from its base, then rotate to the resolved side.
        func point(_ along: Float, _ outward: Float) -> Vec2 {
            let cross = offset + along
            switch side {
            case .bottom: return Vec2(cross, half - outward)
            case .top: return Vec2(cross, overlap + outward)
            case .right: return Vec2(half - outward, cross)
            case .left: return Vec2(overlap + outward, cross)
            }
        }
        let tip = point(half, half - tipInset)
        var shape = Shape()
        if fill.a > 0 {
            shape = shape.fill([point(0, 0), tip, point(2 * half, 0)], color: fill)
            // Cover the panel border at an opaque seam. A translucent fill
            // would double its alpha where the arrow overlaps the panel.
            if opaque, hasBorder, 2 * half > borderWidth {
                let p = point(halfWidth, side == .bottom || side == .right ? 0 : -borderWidth)
                let rect: [Float] = horizontal
                    ? [p.x, p.y, 2 * half - borderWidth, borderWidth]
                    : [p.x, p.y, borderWidth, 2 * half - borderWidth]
                shape = shape.rect(rect, color: fill)
            }
        }
        if hasBorder {
            let base: Float = opaque ? -halfWidth : 0
            shape = shape.strokeWith([point(0, base), tip, point(2 * half, base)],
                                     closed: false, width: borderWidth, cap: .round, color: border)
        }
        return shape
    }

    func build<State>(anchor: String, panel: String) -> El<State>? {
        guard size > 0, fill.a > 0 || hasBorder else { return nil }
        let trigger = crossSpan(anchor)
        let base: El<State> = el().key("arrow").unmirrored().a11yHidden()
        if let bounds = crossSpan(panel) {
            let target = trigger.map { $0.x + $0.y / 2 - bounds.x }
            guard let (center, half) = arrowSpan(edgeLength: bounds.y, radius: radius, size: size,
                                                  align: align, anchorCenter: target) else { return nil }
            let arrow = base.shape(shape(half, offset: 0))
            switch side {
            case .bottom: return arrow.pin(top: -half, left: center - half).size(2 * half, half + overlap)
            case .top: return arrow.pin(bottom: -half, left: center - half).size(2 * half, half + overlap)
            case .right: return arrow.pin(top: center - half, left: -half).size(half + overlap, 2 * half)
            case .left: return arrow.pin(top: center - half, right: -half).size(half + overlap, 2 * half)
            }
        }
        // Before the first layout read, paint the aligned arrow into a strip.
        let strip = base.shapeWith { available, _ in
            let edge = horizontal ? available.x : available.y
            guard let (center, half) = arrowSpan(edgeLength: edge, radius: radius, size: size,
                                                  align: align, anchorCenter: nil) else { return Shape() }
            return shape(half, offset: center - half)
        }
        switch side {
        case .bottom: return strip.pin(top: -size, right: 0, left: 0).h(size + overlap)
        case .top: return strip.pin(right: 0, bottom: -size, left: 0).h(size + overlap)
        case .right: return strip.pin(top: 0, bottom: 0, left: -size).w(size + overlap)
        case .left: return strip.pin(top: 0, right: -size, bottom: 0).w(size + overlap)
        }
    }
}
