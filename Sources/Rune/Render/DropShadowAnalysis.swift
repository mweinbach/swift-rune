import Foundation

/// Tight *unsnapped* bounds are stable during a fractional pan. Clipping and
/// snapping at each nested layer would otherwise change the apparent size of
/// the silhouette as the parent crosses a pixel boundary.
struct DropShadowAnalysis {
    private struct Scope {
        var edges: SIMD4<Float>
        let marker: UInt32
        let clip: SIMD4<Float>
        let transform: RenderLayerTransform?
        let grow: Float
        let reach: SIMD4<Float>
        let hidden: Bool
    }

    private(set) var bounds: [UInt32: SIMD4<Float>] = [:]

    init(_ instances: [RenderInstance], draws: [LayerDropShadowDraw],
         motion: [LayerMotionBlurDraw]) {
        guard !draws.isEmpty else { return }
        var shadows: [UInt32: LayerDropShadowDraw] = [:]
        var smear: [UInt32: SIMD2<Float>] = [:]
        for draw in draws { shadows[draw.layerInstance] = draw }
        for blur in motion { smear[blur.layerInstance] = blur.reachPx }
        var stack: [Scope] = []

        func visible(_ e: SIMD4<Float>) -> Bool { e.z > e.x && e.w > e.y }
        func edges(_ rect: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w)
        }
        func union(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
            if !visible(a) { return b }
            if !visible(b) { return a }
            return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
        }
        func include(_ e: SIMD4<Float>) {
            if visible(e), !stack.isEmpty, let parent = stack.last, !parent.hidden {
                stack[stack.count - 1].edges = union(parent.edges, e)
            }
        }
        for (index, item) in instances.enumerated() {
            if item.params.y == KIND_LAYER {
                let marker = UInt32(index)
                let shadow = shadows[marker]
                if stack.isEmpty && shadow == nil { continue }
                var raw = edges(item.rect)
                if let shadow { raw = union(raw, edges(shadow.boxRect)) }
                let turn = item.layerTransform
                let hidden = stack.last?.hidden == true || item.fill.w <= 0 || !visible(item.clip)
                    || turn?.isSingular == true
                let offset = (smear[marker] ?? .zero).rounded(.up)
                let reach = (shadow?.reachPx ?? .zero).rounded(.up)
                    + SIMD4(offset.x, offset.y, offset.x, offset.y)
                stack.append(Scope(edges: raw, marker: marker, clip: item.clip, transform: turn,
                                   grow: ceilf(3 * layerBlurSigma(item.params.z)), reach: reach, hidden: hidden))
            } else if item.params.y == KIND_LAYER_END {
                guard let scope = stack.popLast(), !scope.hidden, visible(scope.edges) else { continue }
                if shadows[scope.marker] != nil { bounds[scope.marker] = scope.edges }
                let r = scope.reach, g = scope.grow, clip = scope.clip
                var e = scope.edges + SIMD4(-g, -g, g, g)
                if let transform = scope.transform {
                    guard let b = transform.bounds(e), visible(b) else { continue }
                    e = b
                } else {
                    e = SIMD4(max(e.x, clip.x - g - r.z), max(e.y, clip.y - g - r.w),
                              min(e.z, clip.z + g + r.x), min(e.w, clip.w + g + r.y))
                    if !visible(e) { continue }
                }
                include(e + SIMD4(-r.x, -r.y, r.z, r.w))
            } else if !stack.isEmpty {
                include(item.layerBoundsNonScope())
            }
        }
    }

    /// A clipped source is keyed by the rendered area because pixels outside
    /// it were not captured. Otherwise the cache can follow even subpixel pans.
    func content(_ index: UInt32, rendered rect: SIMD4<Float>) -> (rect: SIMD4<Float>, clipped: Bool) {
        guard let e = bounds[index], rect.x <= e.x + 0.5, rect.y <= e.y + 0.5,
              rect.x + rect.z >= e.z - 0.5, rect.y + rect.w >= e.w - 0.5 else { return (rect, true) }
        return (SIMD4(e.x, e.y, max(1, ceilf(e.z - e.x)), max(1, ceilf(e.w - e.y))), false)
    }
}
