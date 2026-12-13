import Foundation

/// Browser slot geometry is expressed in CSS pixels. Keep identifiers as
/// strings to avoid losing high bits at JavaScript's safe integer boundary.
struct WebNativeViewPlan: Equatable, Encodable {
    var id: NativeViewId
    var clipFrame, innerFrame: SIMD4<Double>
    var radius, opacity: Double
    var inert, fullyOccluded: Bool
    var clipPath: String?
    var zIndex: Int

    static func build(_ draws: [NativeViewDraw], scale: Float, documentOffset: Double = 0) -> [Self] {
        var plans: [Self] = []
        for index in NativeViewDraw.lastIndices(draws) {
            let draw = draws[index]
            guard (0..<4).allSatisfy({ draw.rect[$0].isFinite }),
                  draw.rect.z > 0, draw.rect.w > 0 else { continue }
            let state = NativeViewAppliedState(draw, scale: scale)
            var clip = state.clipFrame
            let path = state.mask.cssPath(width: clip.z, height: clip.w)
            if documentOffset.isFinite { clip.y += documentOffset }
            var inner = state.innerFrame
            for i in 0..<4 {
                clip[i] = rounded(clip[i])
                inner[i] = rounded(inner[i])
            }
            guard clip.z > 0, clip.w > 0 else { continue }
            let limit = min(state.innerFrame.z, state.innerFrame.w) * 0.5
            let radius = rounded(max(0, min(limit, state.radius)))
            plans.append(Self(id: state.viewId, clipFrame: clip, innerFrame: inner,
                radius: radius < 0.05 ? 0 : radius, opacity: rounded(state.alpha, by: 1000),
                inert: draw.inert, fullyOccluded: state.mask.plan == .fullyOccluded,
                clipPath: path, zIndex: plans.count + 1))
        }
        return plans
    }

    private enum Keys: String, CodingKey { case id, c, i, r, o, `in`, occ, cp, z }

    func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: Keys.self)
        try values.encode(String(id.rawValue), forKey: .id)
        try values.encode(clipFrame, forKey: .c)
        try values.encode(innerFrame, forKey: .i)
        if radius >= 0.05 { try values.encode(radius, forKey: .r) }
        if opacity < 0.999 { try values.encode(opacity, forKey: .o) }
        if inert { try values.encode(true, forKey: .in) }
        if fullyOccluded { try values.encode(true, forKey: .occ) }
        try values.encodeIfPresent(clipPath, forKey: .cp)
        try values.encode(zIndex, forKey: .z)
    }

    fileprivate static func rounded(_ value: Double, by scale: Double = 100) -> Double {
        let result = (value * scale).rounded() / scale
        return result.isFinite && result != 0 ? result : 0
    }
}

extension NativeViewMask {
    /// Emit SVG commands without locale-sensitive separators or trailing zeroes.
    func cssPath(width: Double, height: Double) -> String? {
        func n(_ value: Double) -> String {
            let text = String(WebNativeViewPlan.rounded(value))
            return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
        }
        func rect(_ p: Rect) -> String {
            "M\(n(p.x)) \(n(p.y))H\(n(p.x + p.z))V\(n(p.y + p.w))H\(n(p.x))Z"
        }
        func arc(_ radius: Double, _ x: Double, _ y: Double) -> String {
            guard radius > 0 else { return "" }
            return "A\(n(radius)) \(n(radius)) 0 0 1 \(n(x)) \(n(y))"
        }
        func cutout(_ hole: NativeViewCutout) -> String {
            let p = hole.rect, r = hole.radii
            guard r != .zero else { return rect(p) }
            let x = p.x, y = p.y, right = x + p.z, bottom = y + p.w
            var d = "M\(n(x + r.x)) \(n(y))H\(n(right - r.y))"
            d += arc(r.y, right, y + r.y)
            d += "V\(n(bottom - r.z))" + arc(r.z, right - r.z, bottom)
            d += "H\(n(x + r.w))" + arc(r.w, x, bottom - r.w)
            d += "V\(n(y + r.x))" + arc(r.x, x + r.x, y)
            return d + "Z"
        }
        switch plan {
        case .none: return nil
        case .fullyOccluded: return "inset(50%)"
        case .evenOdd:
            let parts = [rect(Rect(0, 0, width, height))] + cutouts.map(cutout)
            return "path(evenodd, '" + parts.joined(separator: " ") + "')"
        case .visible(let parts):
            return "path(nonzero, '" + parts.map(rect).joined(separator: " ") + "')"
        }
    }
}
