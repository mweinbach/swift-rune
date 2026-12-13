import Foundation

/// Shared layer walk for Metal and the portable retained-tile planner.
/// Bounds inside a transform use local space. The outer clip is projected
/// exactly once, then descendants inherit that local frame.
struct LayerScopeScan {
    private(set) var scopes: [LayerPlanScope] = []
    private(set) var indices: [Int: Int] = [:]
    private(set) var topScopes: [ClosedRange<UInt32>] = []
    private(set) var effects: [UInt32] = []

    /// A subrange is independently encoded and cannot inherit an open
    /// isolation target from another range. Marker endpoints are inclusive.
    static func splitsLayer(_ range: Range<Int>, scopes: [LayerPlanScope]) -> Bool {
        for scope in scopes {
            let start = Int(scope.begin), end = Int(scope.end)
            if start < range.lowerBound && range.lowerBound <= end { return true }
            if start < range.upperBound && range.upperBound <= end { return true }
        }
        return false
    }

    private static func unionEdges(_ a: inout SIMD4<Float>, _ b: SIMD4<Float>) {
        if b.z <= b.x || b.w <= b.y { return }
        if a.z <= a.x || a.w <= a.y {
            a = b
            return
        }
        a.x = min(a.x, b.x)
        a.y = min(a.y, b.y)
        a.z = max(a.z, b.z)
        a.w = max(a.w, b.w)
    }

    private static func visible(_ e: SIMD4<Float>) -> Bool { e.z > e.x && e.w > e.y }

    private static func snapped(_ e: SIMD4<Float>) -> SIMD4<Float> {
        visible(e) ? SIMD4(floorf(e.x), floorf(e.y), ceilf(e.z), ceilf(e.w)) : .zero
    }

    private static func intersection(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
    }

    private static func expand(_ e: SIMD4<Float>, by x: Float, _ y: Float) -> SIMD4<Float> {
        SIMD4(e.x - x, e.y - y, e.z + x, e.w + y)
    }

    private static func clipped(_ scope: LayerPlanScope, _ viewport: SIMD2<Float>,
                                _ rx: Float, _ ry: Float, cachedWindow: SIMD4<Float>?) -> SIMD4<Float> {
        if scope.planned == .hidden { return .zero }
        let clip = scope.free ? scope.frame : intersection(scope.clip, scope.limit)
        guard visible(clip) else { return .zero }
        let grow = ceilf(3 * scope.blur)
        let e = scope.edges
        let clamped = intersection(expand(e, by: grow, grow), expand(clip, by: grow + rx, grow + ry))
        if scope.free {
            // A full-viewport quad with NO_CLIP includes the shader's
            // 1 px AA fringe. Keep it through spring overshoot, too.
            if visible(clamped), grow == 0, rx == 0, ry == 0,
               e.x >= -1, e.y >= -1, e.z <= viewport.x + 1, e.w <= viewport.y + 1 {
                return snapped(e)
            }
            return snapped(clamped)
        }
        let s = scope.support
        let frame = cachedWindow ?? SIMD4(0, 0, viewport.x, viewport.y)
        return snapped(intersection(clamped, expand(frame, by: s, s)))
    }

    init(instances: [RenderInstance], viewport: SIMD2<Float>, retained: [UInt64: UInt64] = [:],
         motionBlurs: [LayerMotionBlurDraw] = [], dropShadows: [LayerDropShadowDraw] = []) {
        var halo: [UInt32: SIMD4<Float>] = [:]
        for draw in dropShadows { halo[draw.layerInstance] = draw.reachPx.rounded(.up) }
        var smear: [UInt32: SIMD2<Float>] = [:]
        for draw in motionBlurs { smear[draw.layerInstance] = draw.reachPx }
        var stack: [Int] = []
        var cacheWindows: [SIMD4<Float>?] = []
        for (idx, inst) in instances.enumerated() {
            let kind = inst.params.y
            if kind == KIND_LAYER {
                let parent = stack.last
                let parentCachedHit: Bool = parent.map { pIdx in
                    if let key = scopes[pIdx].cache {
                        return retained[key.0] == key.1
                    }
                    return false
                } ?? false
                let opacity = min(max(inst.fill.w, 0.0), 1.0)
                var planned: LayerPlanPlanned
                if opacity <= 0.0 || !(inst.clip.z > inst.clip.x && inst.clip.w > inst.clip.y) {
                    planned = .hidden
                } else if let pIdx = parent {
                    switch scopes[pIdx].planned {
                    case .hidden: planned = .hidden
                    case .covered: planned = .covered
                    case .inline: planned = parentCachedHit ? .covered : .inline
                    }
                } else {
                    planned = .inline
                }

                let parentFree = parent.map { scopes[$0].free } ?? false
                let rawLimit: SIMD4<Float> = parent.map { pIdx in
                    let p = scopes[pIdx]
                    if p.cache != nil { return p.edges }
                    let effective = Self.intersection(p.clip, p.limit)
                    guard Self.visible(effective) else { return .zero }
                    let reach = smear[p.begin] ?? .zero
                    let grow = ceilf(3 * p.blur) + ceilf(max(reach.x, reach.y))
                    let h = halo[p.begin] ?? .zero
                    return Self.expand(effective, by: grow, grow) + SIMD4(-h.z, -h.w, h.x, h.y)
                } ?? NO_CLIP
                let sigma = layerBlurSigma(inst.params.z)
                // `params.w`: 1 = `El.cache` layer, 2 = `El.shader` layer (`LAYER_SHADER_PARAM`).
                let isCached = inst.params.w >= 0.5 && inst.params.w < 1.5
                let isShaded = inst.params.w == layerShaderParam || inst.params.w == layerMaskParam || inst.params.w == layerMotionBlurParam || inst.params.w == layerScrollFadeBlurParam || inst.params.w == layerDropShadowParam
                let cacheKey: (UInt64, UInt64)? = isCached
                    ? (unpackFloat4ToU64(inst.radii), unpackFloat4ToU64(inst.uv))
                    : nil
                let transform = inst.layerTransform
                let free = (transform != nil) || parentFree
                let frame: SIMD4<Float>
                if free {
                    let outer: SIMD4<Float>
                    if let pIdx = parent, parentFree {
                        outer = scopes[pIdx].frame
                    } else {
                        let support = parent.map { scopes[$0].support } ?? 0.0
                        outer = SIMD4<Float>(-support, -support, viewport.x + support, viewport.y + support)
                    }
                    let shown = SIMD4<Float>(
                        max(outer.x, inst.clip.x),
                        max(outer.y, inst.clip.y),
                        min(outer.z, inst.clip.z),
                        min(outer.w, inst.clip.w)
                    )
                    if let transform, shown.z > shown.x, shown.w > shown.y {
                        frame = transform.inverseBounds(shown) ?? .zero
                    } else {
                        frame = shown
                    }
                } else {
                    frame = .zero
                }
                if transform?.isSingular == true || (free && !Self.visible(frame)) { planned = .hidden }
                let limit = parentFree ? NO_CLIP : rawLimit
                let parentSupport = parent.map { scopes[$0].support } ?? 0.0
                let reach = smear[UInt32(idx)] ?? .zero
                let shadow = halo[UInt32(idx)] ?? .zero
                let scope = LayerPlanScope(
                    begin: UInt32(idx),
                    end: UInt32(idx + 1),
                    parent: parent,
                    edges: SIMD4<Float>(inst.rect.x, inst.rect.y, inst.rect.x + inst.rect.z, inst.rect.y + inst.rect.w),
                    vis: .zero,
                    clip: inst.clip,
                    limit: limit,
                    fade: inst.fade, fadeStops: inst.layerFadeStops,
                    opacity: opacity,
                    blend: inst.layerBlend,
                    blendMode: inst.layerBlendMode, isolated: inst.layerIsolated,
                    blur: sigma,
                    support: parentSupport + ceilf(3.0 * sigma) + ceilf(max(reach.x, reach.y)) + shadow.max(),
                    cache: cacheKey,
                    planned: planned,
                    transform: transform,
                    free: free,
                    frame: frame,
                    hole: isCached ? .zero : inst.radii,
                    shader: isShaded
                )
                let sIdx = scopes.count
                indices[idx] = sIdx
                scopes.append(scope)
                stack.append(sIdx)
                // A retained raster can move. Include child clips that are
                // currently offscreen but lie inside an allocated tile.
                let active = parent.flatMap { scopes[$0].cache == nil ? cacheWindows.last ?? nil : scopes[$0].edges }
                cacheWindows.append(active)
            } else if kind == KIND_LAYER_END {
                // A stray end closes nothing (`b5d991dda`).
                guard let openIdx = stack.popLast() else { continue }
                scopes[openIdx].end = UInt32(idx)
                let scope = scopes[openIdx]
                if scope.parent == nil { topScopes.append(scope.begin...scope.end) }
                let reach = smear[scope.begin] ?? .zero
                let rx = ceilf(reach.x), ry = ceilf(reach.y)
                let h = halo[scope.begin] ?? .zero
                var forClip = scope
                if h != .zero {
                    let incoming = Self.intersection(scope.clip, scope.limit)
                    if Self.visible(incoming) {
                        forClip.clip = incoming + SIMD4(-h.z, -h.w, h.x, h.y)
                        forClip.limit = NO_CLIP
                    }
                }
                var vis = Self.clipped(forClip, viewport, rx, ry, cachedWindow: cacheWindows.removeLast())
                let start = instances[Int(scope.begin)]
                if start.scrollStripEdge != nil, Self.visible(vis) {
                    // Child paint can cover the entire viewport. The sampled
                    // strip requires only its own padded capture rectangle.
                    let r = start.rect
                    vis = Self.intersection(vis, SIMD4(r.x, r.y, r.x + r.z, r.y + r.w))
                }
                scopes[openIdx].vis = vis
                if !Self.visible(vis) { scopes[openIdx].planned = .hidden }
                scopes[openIdx].edges = scope.cache == nil ? vis : Self.snapped(scope.edges)
                if let parent = scope.parent, scopes[parent].cache == nil, scopes[openIdx].planned != .hidden {
                    var bounds = scopes[openIdx].edges
                    if let transform = scope.transform, Self.visible(bounds) {
                        bounds = transform.bounds(bounds) ?? .zero
                    }
                    if Self.visible(bounds) {
                        Self.unionEdges(&scopes[parent].edges, Self.expand(bounds, by: rx, ry) + SIMD4(-h.x, -h.y, h.z, h.w))
                    }
                }
            } else {
                if kind == KIND_EFFECT || kind == KIND_BACKDROP_BLUR { effects.append(UInt32(idx)) }
                if let at = stack.last, scopes[at].cache == nil {
                    Self.unionEdges(&scopes[at].edges, inst.layerBoundsNonScope())
                }
            }
        }
        // Unclosed layer scopes (and any inner layers inside them) draw nothing (`b5d991dda`).
        LayerPlannerConstants.hideUnclosed(plan: &scopes, open: &stack, instanceCount: instances.count)
    }
}
