// Mirrors runtime/paint/build/layers.rs. Reuse the same playback clock,
// filtering and image residency as a Pixels element.
extension Runtime {
    internal func resolveShaderTextures(
        _ shader: ElementShader, element: El<State>, box: SIMD4<Float>,
        exactEdges: SIMD4<Float>, snaps: Bool, scale: Vec2, at time: Double
    ) -> [ElementShaderTexture] {
        let averageScale = (scale.x + scale.y) * 0.5
        let snap = snaps ? min(1, max(0, 1 - abs(averageScale - 1) * 32)) : 0
        let exactSize = SIMD2(max(0, exactEdges.z - exactEdges.x), max(0, exactEdges.w - exactEdges.y))
        let filter = element._cold?.imageFilter ?? .linear
        var result = [ElementShaderTexture](repeating: .init(), count: maxShaderTextures)
        for (slot, input) in shader.textures.enumerated() {
            let pixels = input.pixels
            guard let sample = imagePlayback.sample(pixels, at: time),
                  sample.width != 0, sample.height != 0,
                  let draw = ImageDrawGeometry(
                    box: box, exactSize: exactSize, size: (sample.width, sample.height),
                    fit: input.fit, place: element.surfacePlace, snapWeight: snap,
                    tile: nil, scale: SIMD2(scale.x, scale.y)
                  ) else {
                idlePaint.unkeepableImage = true
                continue
            }
            recordPixelPresentation(pixels, sample, at: time)
            guard let image = imagePacker.placeIfReady(
                sample, for: pixels.id, drawnSize: draw.mipSize, filter: filter,
                source: pixels, retain: false
            ) else {
                idlePaint.unkeepableImage = true
                continue
            }
            let bounds = image.region.edges
            let aw = bounds.z - bounds.x, ah = bounds.w - bounds.y
            let crop = draw.crop
            let atlasUV, placement: SIMD4<Float>
            if draw.snapCropOrigin {
                let uv = draw.uv(in: bounds)
                atlasUV = SIMD4(uv.x, uv.y, min(uv.z, bounds.z) - uv.x, min(uv.w, bounds.w) - uv.y)
                placement = SIMD4(draw.rect.x - box.x, draw.rect.y - box.y, draw.rect.z, draw.rect.w)
            } else {
                // Filter fractional crops against the entire atlas slot.
                atlasUV = SIMD4(bounds.x, bounds.y, aw, ah)
                placement = SIMD4(draw.rect.x - box.x - crop.x * draw.mipSize.x,
                                  draw.rect.y - box.y - crop.y * draw.mipSize.y,
                                  draw.mipSize.x, draw.mipSize.y)
            }
            result[slot] = ElementShaderTexture(
                page: UInt32(image.region.page),
                atlasUV: atlasUV,
                placeRect: placement,
                size: SIMD2(Float(sample.width), Float(sample.height)),
                flags: image.flags | (filter == .nearest ? IMAGE_FLAG_NEAREST : 0),
                contentTag: SIMD2(pixels.id, imagePacker.version(at: image.region))
            )
        }
        return result
    }
}
