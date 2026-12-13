import Foundation

extension FrameDamage {
    @inline(__always)
    static func hasNaN(_ values: SIMD4<Float>) -> Bool {
        values.x.isNaN || values.y.isNaN || values.z.isNaN || values.w.isNaN
    }

    @inline(__always)
    static func layerInPlace(_ instance: RenderInstance) -> Bool {
        instance.params.z.isFinite && instance.params.z <= 0 && instance.border.y == 0 &&
            (instance.params.w == 0 || instance.params.w == 1 || instance.params.w == layerMaskParam
                || instance.params.w == layerFadeStopsParam) &&
            !instance.isAffineLayer && !instance.isPerspectiveLayer && !hasNaN(instance.clip)
    }

    /// Only unchanged, top-level, provably opaque suffix pixels can hide
    /// damage. A clip, fade, effect or incomplete scope must not turn an
    /// unproved overlap into an underdraw.
    static func collectSuffixOccluders(_ old: [RenderInstance], _ new: [RenderInstance], start: Int,
                                       end: Int, size: (UInt32, UInt32), out: inout [PixelRect]) {
        out.removeAll(keepingCapacity: true)
        guard end > 0, size.0 > 0, size.1 > 0 else { return }
        func pixel(_ value: Float, _ limit: UInt32, _ rule: FloatingPointRoundingRule) -> UInt32 {
            UInt32(exactly: min(Float(limit), max(0, value.rounded(rule)))) ?? limit
        }
        func contains(_ a: PixelRect, _ b: PixelRect) -> Bool {
            a.x <= b.x && a.y <= b.y && b.z <= a.z && b.w <= a.w
        }
        func insert(_ r: PixelRect) {
            guard r.x < r.z, r.y < r.w, !out.contains(where: { contains($0, r) }) else { return }
            out.removeAll { contains(r, $0) }
            if out.count < 8 { out.append(r) }
            else if let i = out.indices.min(by: { area64(out[$0]) < area64(out[$1]) }),
                    area64(r) > area64(out[i]) { out[i] = r }
        }
        var verified = false
        defer { if !verified { out.removeAll(keepingCapacity: true) } }
        var depth = 0
        for instance in new.suffix(end) {
            switch instance.primitiveKind {
            case .layer:
                guard layerInPlace(instance) else { return }
                depth += 1
            case .layerEnd:
                guard depth > 0 else { return }
                depth -= 1
            case .effect, .backdropBlur, nil: return
            case .rect where depth == 0:
                if let box = InstanceOcclusion.opaqueBox(instance) {
                    insert(PixelRect(pixel(box.x, size.0, .up), pixel(box.y, size.1, .up),
                                     pixel(box.z, size.0, .down), pixel(box.w, size.1, .down)))
                }
            default: break
            }
        }
        guard depth == 0, !out.isEmpty else { return }

        var unsafeDepth: Int?
        for instance in old.prefix(start) {
            switch instance.primitiveKind {
            case .layer:
                if unsafeDepth == nil && !layerInPlace(instance) { unsafeDepth = depth }
                depth += 1
            case .layerEnd:
                guard depth > 0 else { return }
                depth -= 1
                if unsafeDepth == depth { unsafeDepth = nil }
            default: break
            }
        }
        guard unsafeDepth == nil else { return }
        for stream in [old, new] {
            var remaining = depth
            for instance in stream[start..<(stream.count - end)] {
                switch instance.primitiveKind {
                case .layer:
                    guard layerInPlace(instance) else { return }
                    remaining += 1
                case .layerEnd:
                    guard remaining > 0 else { return }
                    remaining -= 1
                case .backdropBlur, .effect, nil: return
                default: break
                }
            }
            guard remaining == 0 else { return }
        }
        verified = true
    }

    /// Subtract full interior pixels only. Keeping the four fragments
    /// disjoint matters when a color blends with an already-painted target.
    static func subtractOccluders(_ input: [PixelRect], _ occluders: [PixelRect],
                                  scratch: inout [PixelRect]) -> [PixelRect] {
        guard !input.isEmpty, !occluders.isEmpty else { return input }
        var rects = input
        for cover in occluders {
            scratch.removeAll(keepingCapacity: true)
            for r in rects {
                guard let i = intersectRect(r, cover) else { scratch.append(r); continue }
                if r.y < i.y { scratch.append(PixelRect(r.x, r.y, r.z, i.y)) }
                if r.w > i.w { scratch.append(PixelRect(r.x, i.w, r.z, r.w)) }
                if r.x < i.x { scratch.append(PixelRect(r.x, i.y, i.x, i.w)) }
                if r.z > i.z { scratch.append(PixelRect(i.z, i.y, r.z, i.w)) }
            }
            swap(&scratch, &rects)
            if rects.isEmpty { break }
        }
        // A pressure merge can uncover clean pixels. Fold any overlap back
        // in, but keep touching fragments separate so the hole stays open.
        while rects.count > maxRects {
            var best = (waste: UInt64.max, area: UInt64.max, i: 0, j: 1)
            for i in rects.indices {
                let a = area64(rects[i])
                for j in (i + 1)..<rects.count {
                    let total = area64(joinRect(rects[i], rects[j]))
                    let extra = total - min(a, total)
                    let waste = extra - min(extra, area64(rects[j]))
                    if (waste, total) < (best.waste, best.area) { best = (waste, total, i, j) }
                }
            }
            let second = rects.remove(at: best.j)
            var merged = joinRect(rects.remove(at: best.i), second)
            while let index = rects.firstIndex(where: { intersectRect(merged, $0) != nil }) {
                merged = joinRect(merged, rects.remove(at: index))
            }
            rects.append(merged)
        }
        return rects
    }
}
