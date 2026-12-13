// crates/rune/src/runtime/paint/soft_edges.rs
// The sign and stop bias carry the transfer curve. Distances and widths
// below are in device pixels, before the half-float command packing.
@inline(__always)
private func sameFadeKind(_ a: Float, _ b: Float) -> Bool {
    (a > STOP_FADE_BIAS) == (b > STOP_FADE_BIAS) && (a < 0) == (b < 0)
}

@inline(__always)
private func withFadeTag(_ template: Float, _ extent: Float) -> Float {
    let e = min(max(extent, 0), 65_504)
    if template > STOP_FADE_BIAS {
        let tagged = STOP_FADE_BIAS + e
        return tagged > STOP_FADE_BIAS ? tagged : e
    }
    return template < 0 ? -e : e
}

@inline(__always)
private func fadeDistance(_ edge: Int, _ clip: SIMD4<Float>, _ origin: SIMD4<Float>) -> Float {
    edge < 2 ? clip[edge] - origin[edge] : origin[edge] - clip[edge]
}

/// Preserve both the darker boundary and the deeper opaque endpoint
/// when nested ramps cross. Choosing only one ramp can flash at a threshold.
func inheritFade(
    width: inout SIMD4<Float>,
    origin: inout SIMD4<Float>,
    clip: SIMD4<Float>,
    rect: SIMD4<Float>,
    own: SIMD4<Float>
) {
    guard own != .zero else { return }
    for edge in 0..<4 {
        let inner = fadeMagnitude(own[edge])
        guard inner > 0, inner.isFinite else { continue }
        let outer = fadeMagnitude(width[edge])
        let outside = fadeDistance(edge, clip, origin)
        if outer <= 0 || !outer.isFinite || outside >= outer {
            width[edge] = own[edge]
            origin[edge] = rect[edge]
            continue
        }
        let a = max(0, outside), b = max(0, fadeDistance(edge, clip, rect))
        let outerEnd = outer - a, innerEnd = inner - b
        if innerEnd <= 0 || (b * outer >= a * inner && innerEnd <= outerEnd) { continue }
        if GrowthCardPaint.ownFadeTakesOver(own: inner, inherited: outer, outerDistance: a, innerDistance: b) {
            width[edge] = sameFadeKind(width[edge], own[edge]) ? own[edge] : withFadeTag(width[edge], inner)
            origin[edge] = rect[edge]
        } else {
            let end = max(outerEnd, innerEnd)
            let ratio = innerEnd > outerEnd ? outer / outerEnd : inner / innerEnd
            let effective = min(end * ratio, 65_504)
            let distance = max(effective - end, 0)
            width[edge] = withFadeTag(width[edge], effective)
            origin[edge] = edge < 2 ? clip[edge] - distance : clip[edge] + distance
        }
    }
}

/// Only edges with two simultaneously active, differently tagged ramps
/// need isolation. A flush scrollport keeps its inherited curve on that edge.
func mixedFadeOverlapMask(
    width: SIMD4<Float>, origin: SIMD4<Float>, clip: SIMD4<Float>,
    rect: SIMD4<Float>, own: SIMD4<Float>, scroll: Bool = false
) -> UInt8 {
    guard width != .zero, own != .zero else { return 0 }
    var mask: UInt8 = 0
    for edge in 0..<4 where !sameFadeKind(width[edge], own[edge]) {
        let outer = fadeMagnitude(width[edge]), inner = fadeMagnitude(own[edge])
        guard outer > 0, outer.isFinite, inner > 0, inner.isFinite else { continue }
        let distance = fadeDistance(edge, clip, origin)
        if distance.isFinite && distance < outer && (!scroll || abs(distance) > 0.5)
            && fadeDistance(edge, clip, rect) < inner {
            mask |= 1 << edge
        }
    }
    return mask
}

/// Move just the conflicting inherited edges to a separate composite.
/// Other edges keep one fade, including identical coincident corners.
func isolateMixedFade(
    bounds: SIMD4<Float>, outerClip: SIMD4<Float>, width: inout SIMD4<Float>,
    origin: inout SIMD4<Float>, clip: SIMD4<Float>, rect: SIMD4<Float>, own: SIMD4<Float>,
    scroll: Bool
) -> RenderInstance? {
    let mask = mixedFadeOverlapMask(width: width, origin: origin, clip: clip, rect: rect,
                                    own: own, scroll: scroll)
    guard mask != 0 else { return nil }
    var layerClip = NO_CLIP, layerOrigin = NO_CLIP, layerWidth = SIMD4<Float>.zero
    for edge in 0..<4 where mask & (1 << edge) != 0 {
        layerClip[edge] = outerClip[edge]
        layerWidth[edge] = width[edge]
        layerOrigin[edge] = origin[edge]
        width[edge] = 0
        origin[edge] = NO_CLIP[edge]
    }
    var marker = RenderInstance.beginLayer(bounds: bounds, clip: layerClip)
    marker.fade = packFade(width: layerWidth, origin: layerOrigin, clip: layerClip)
    return marker
}
