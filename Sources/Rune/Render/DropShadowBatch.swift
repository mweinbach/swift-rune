/// Stable source-over order matters when the four simultaneous texture
/// slots run out. Later batches may refer to masks from an earlier pass.
struct DropShadowBatch {
    var uniforms = DropShadowCompositeUniforms()
    var indices: [Int8] = []

    static func plan(_ draw: LayerDropShadowDraw, content: SIMD4<Float>,
                     mapping: [SIMD4<Float>], size: [SIMD4<Float>], slots: [Int8]) -> [Self] {
        var result: [Self] = []
        var batch = Self()
        let accumulate: Float = mapping.count > MAX_DROP_SHADOW_BLUR_SLOTS ? 1 : 0
        batch.uniforms.reach = draw.reachPx
        batch.uniforms.originMeta = SIMD4(content.x, content.y, 0, accumulate)
        for (index, item) in draw.shadows.enumerated() {
            let slot = slots[index]
            var local = -1
            if slot >= 0 {
                if let i = batch.indices.firstIndex(of: slot) {
                    local = i
                } else {
                    if batch.indices.count == MAX_DROP_SHADOW_BLUR_SLOTS {
                        result.append(batch)
                        batch = Self()
                        batch.uniforms.reach = draw.reachPx
                        batch.uniforms.originMeta = SIMD4(content.x, content.y, 0, accumulate)
                    }
                    local = batch.indices.count
                    batch.indices.append(slot)
                    batch.uniforms.blurMap[local] = mapping[Int(slot)]
                    batch.uniforms.blurSize[local] = size[Int(slot)]
                }
            }
            let i = Int(batch.uniforms.originMeta.z)
            batch.uniforms.shadowGeo[i] = SIMD4(item.offsetPx.x, item.offsetPx.y, Float(local), 0)
            batch.uniforms.shadowColor[i] = item.color
            batch.uniforms.originMeta.z += 1
        }
        if batch.uniforms.originMeta.z > 0 { result.append(batch) }
        return result
    }
}
