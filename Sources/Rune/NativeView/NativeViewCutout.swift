import RuneMotion

/// A surface painted above a native view, clipped to the host in local points.
/// Radius order is top left, top right, bottom right, bottom left.
struct NativeViewCutout: Equatable, Sendable {
    var rect: SIMD4<Double>
    var radii: SIMD4<Double> = .zero

    static func clipped(_ surfaces: [Occluder], to frame: SIMD4<Double>, scale: Float) -> [Self] {
        guard frame.z > 0, frame.w > 0 else { return [] }
        let s = Double(scale.isFinite ? max(0.001, scale) : 0.001)
        return surfaces.compactMap { surface -> Self? in
            let values = surface.rect
            guard values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else { return nil }
            let left = Double(values[0]) / s - frame.x, top = Double(values[1]) / s - frame.y
            let right = Double(values[0] + values[2]) / s - frame.x
            let bottom = Double(values[1] + values[3]) / s - frame.y
            let x = max(0, left), y = max(0, top), r = min(right, frame.z), b = min(bottom, frame.w)
            guard right.isFinite, bottom.isFinite, r > x, b > y else { return nil }
            let w = r - x, h = b - y
            let lCut = x > left + 0.01, tCut = y > top + 0.01
            let rCut = r < right - 0.01, bCut = b < bottom - 0.01
            let trimmed = [lCut || tCut, rCut || tCut, rCut || bCut, lCut || bCut]
            var radii = SIMD4<Double>.zero
            for i in 0..<min(4, surface.radii.count) where !trimmed[i] && surface.radii[i].isFinite {
                radii[i] = Double(abs(surface.radii[i])) / s
            }
            // Scale all four radii together when adjacent corners would meet.
            var factor = 1.0
            for (span, sum) in [(w, radii.x + radii.y), (w, radii.z + radii.w),
                                (h, radii.x + radii.w), (h, radii.y + radii.z)] where sum > span {
                factor = min(factor, span / sum)
            }
            return Self(rect: SIMD4(x, y, w, h), radii: radii * factor)
        }
    }

    func contains(_ x: Double, _ y: Double) -> Bool {
        let l = x - rect.x, t = y - rect.y, r = rect.z - l, b = rect.w - t
        guard min(l, t, r, b) >= 0 else { return false }
        for (dx, dy, radius) in [(l, t, radii.x), (r, t, radii.y), (r, b, radii.z), (l, b, radii.w)]
            where dx < radius && dy < radius {
            let a = radius - dx, c = radius - dy
            return a * a + c * c <= radius * radius
        }
        return true
    }
}

/// A single plan drives both host masking and pointer routing. Even-odd paths
/// preserve rounded corners, but overlapping holes would reveal each other.
/// In that case subtract their bounds and keep only disjoint visible areas.
struct NativeViewMask: Equatable, Sendable {
    typealias Rect = SIMD4<Double>
    enum Plan: Equatable, Sendable {
        case none, fullyOccluded, evenOdd
        case visible([Rect])
    }

    let cutouts: [NativeViewCutout]
    let plan: Plan
    static let maxRects = 1024

    init(frame: Rect = .zero, occluders: [Occluder] = [], scale: Float = 1) {
        let holes = NativeViewCutout.clipped(occluders, to: frame, scale: scale)
        cutouts = holes
        guard !holes.isEmpty else { plan = .none; return }
        if holes.contains(where: {
            $0.radii == .zero && $0.rect.x <= 0.01 && $0.rect.y <= 0.01 &&
                $0.rect.x + $0.rect.z >= frame.z - 0.01 && $0.rect.y + $0.rect.w >= frame.w - 0.01
        }) {
            plan = .fullyOccluded
            return
        }
        for i in holes.indices {
            let a = holes[i].rect
            for item in holes[(i + 1)...] {
                let b = item.rect
                if a.x < b.x + b.z && a.x + a.z > b.x && a.y < b.y + b.w && a.y + a.w > b.y {
                    let visible = Self.subtract(Rect(0, 0, frame.z, frame.w), holes)
                    plan = visible.isEmpty ? .fullyOccluded : .visible(visible)
                    return
                }
            }
        }
        plan = .evenOdd
    }

    func occludes(x: Double, y: Double) -> Bool {
        switch plan {
        case .none: return false
        case .fullyOccluded: return true
        case .evenOdd: return cutouts.contains { $0.contains(x, y) }
        case .visible(let parts):
            return !parts.contains { x >= $0.x && y >= $0.y && x < $0.x + $0.z && y < $0.y + $0.w }
        }
    }

    static func subtract(_ base: Rect, _ holes: [NativeViewCutout]) -> [Rect] {
        guard base.z > 0, base.w > 0 else { return [] }
        var parts = [base], next = [Rect]()
        func subtractOne(_ hole: Rect) -> Bool {
            next.removeAll(keepingCapacity: true)
            for p in parts {
                let right = p.x + p.z, bottom = p.y + p.w
                let x = max(p.x, hole.x), y = max(p.y, hole.y)
                let r = min(right, hole.x + hole.z), b = min(bottom, hole.y + hole.w)
                if r <= x || b <= y {
                    next.append(p)
                } else {
                    if p.y < y { next.append(Rect(p.x, p.y, p.z, y - p.y)) }
                    if b < bottom { next.append(Rect(p.x, b, p.z, bottom - b)) }
                    if p.x < x { next.append(Rect(p.x, y, x - p.x, b - y)) }
                    if r < right { next.append(Rect(r, y, right - r, b - y)) }
                }
                if next.count > maxRects { return false }
            }
            return true
        }

        func bounds(from index: Int) -> Rect {
            var result = holes[index].rect
            for item in holes[(index + 1)...] {
                let p = item.rect
                let x = min(result.x, p.x), y = min(result.y, p.y)
                result = Rect(x, y, max(result.x + result.z, p.x + p.z) - x,
                              max(result.y + result.w, p.y + p.w) - y)
            }
            return result
        }

        for i in holes.indices {
            if !subtractOne(holes[i].rect) {
                // A conservative union may hide extra pixels, never expose a
                // covered native widget or give it events through an overlay.
                if !subtractOne(bounds(from: i)) {
                    parts = [base]
                    _ = subtractOne(bounds(from: 0))
                }
                return next
            }
            swap(&parts, &next)
            if parts.isEmpty { break }
        }
        return parts
    }
}
