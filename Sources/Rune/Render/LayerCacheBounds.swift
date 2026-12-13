import Foundation

/// Grow the cached element's rectangle to include the clipped ink of all
/// its children. A turned scope's clip is in its parent's coordinates.
func cachedLayerBounds(_ initial: SIMD4<Float>, _ instances: ArraySlice<RenderInstance>) -> SIMD4<Float> {
    var edges = initial
    var turns: [Turn?] = []
    func project(_ r: SIMD4<Float>, through turn: Turn?) -> SIMD4<Float> {
        guard let turn else { return r }
        let projected = turn.bbox(.fromXYWH(r.x, r.y, r.z - r.x, r.w - r.y))
        return SIMD4(projected.left, projected.top, projected.right, projected.bottom)
    }
    for item in instances {
        if item.params.y == KIND_LAYER_END {
            _ = turns.popLast()
            continue
        }
        let parent = turns.last ?? nil
        var bound: SIMD4<Float>
        if item.params.y == KIND_LAYER {
            let own = item.layerTransform.map { transform -> Turn in
                let h = transform.toHomography()
                return Turn(a: h[0], b: h[1], c: h[3], d: h[4], tx: h[2], ty: h[5],
                            wx: h[6], wy: h[7], w: h[8])
            }
            if let own {
                turns.append(parent?.after(own) ?? own)
            } else {
                turns.append(parent)
            }
            let grow = ceilf(3 * layerBlurSigma(item.params.z))
            let r = item.rect
            let rect = SIMD4(r.x - grow, r.y - grow, r.x + r.z + grow, r.y + r.w + grow)
            let extent = project(rect, through: own)
            bound = SIMD4(max(extent.x, item.clip.x), max(extent.y, item.clip.y),
                          min(extent.z, item.clip.z), min(extent.w, item.clip.w))
        } else {
            bound = item.layerBoundsNonScope()
        }
        guard bound.z > bound.x && bound.w > bound.y else { continue }
        let value = project(bound, through: parent)
        guard value.z > value.x && value.w > value.y else { continue }
        edges = SIMD4(min(edges.x, value.x), min(edges.y, value.y),
                      max(edges.z, value.z), max(edges.w, value.w))
    }
    return edges
}
