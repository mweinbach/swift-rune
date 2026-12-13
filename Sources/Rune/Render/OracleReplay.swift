import RuneRef

private func lanes(_ v: SIMD4<Float>) -> [Float] { [v.x, v.y, v.z, v.w] }

public extension OraclePrimitive {
    /// Capture an emitted GPU instance for replay with the originating inspector node.
    static func fromInstance(_ p: RenderInstance, node: UInt32, source: String) -> Self {
        let ordinaryLayer = p.params.y == KIND_LAYER && !p.isAffineLayer && !p.isPerspectiveLayer
        let clipRadii = unpackClipRadii(p.fade.w)
        let (width, offset) = unpackFade([p.fade.x, p.fade.y, p.fade.z, p.fade.w])
        var origin = p.clip
        var fade = width
        for edge in 0..<4 {
            origin[edge] += offset[edge] * abs(width[edge]) * (edge < 2 ? -1 : 1)
            if p.fade.z & (0x80 << (edge * 8)) != 0 {
                fade[edge] += STOP_FADE_BIAS
            }
        }
        return Self(node: node, source: source, rect: lanes(p.rect), radii: lanes(p.radii), fill: lanes(p.fill),
                    border: ordinaryLayer ? clipRadii : lanes(p.border), params: lanes(p.params), uv: lanes(p.uv),
                    clip: lanes(p.clip), fade: fade, fadeOrigin: lanes(origin),
                    turn: ordinaryLayer && p.border.y != 0 ? [p.border.y, p.border.z, p.border.w] : nil,
                    clipRadii: !ordinaryLayer && p.fade.w != 0 ? clipRadii : nil)
    }
}

extension RenderInstance {
    /// Only called for a validated scene. A projected layer stores matrix
    /// coefficients in border, independently of the rounded clip in fade.w.
    init(validatedOracle p: OraclePrimitive) {
        let clip = SIMD4<Float>(p.clip)
        var fade = packFade(width: SIMD4(p.fade), origin: SIMD4(p.fadeOrigin ?? p.clip), clip: clip)
        let isGlyph = p.params[1] == KIND_GLYPH
        let isLayer = p.params[1] == KIND_LAYER
        let ordinaryLayer = isLayer && p.params[3] != layerAffineParam && p.params[3] != layerPerspectiveParam
        var border = SIMD4<Float>(p.border)
        if ordinaryLayer {
            border = p.turn.map { SIMD4(0, $0[0], $0[1], $0[2]) } ?? .zero
        }
        if let radii = p.clipRadii ?? (ordinaryLayer ? p.border : nil) {
            fade.w = packClipRadii(clip: clip, radii: SIMD4(radii))
        }
        // Oracle scenes have a single R8 atlas. Older captures may contain
        // page or outline selectors in the glyph's radii and params.z.
        var params = SIMD4<Float>(p.params)
        if isGlyph { params.z = 0 }
        self.init(rect: SIMD4(p.rect), radii: isGlyph ? .zero : SIMD4(p.radii),
                  fill: SIMD4(p.fill), border: border, params: params, uv: SIMD4(p.uv),
                  clip: clip, fade: fade)
    }
}

public extension RenderFrame {
    /// Translate a replay into the production renderer's native instance and atlas layout.
    init(oracle scene: OracleScene, glyphGeneration: UInt64 = 1) throws {
        try scene.validate()
        let atlas = R8Atlas(width: Int(scene.atlas.width), height: Int(scene.atlas.height), texels: scene.atlas.data)
        self.init(width: Int(scene.width), height: Int(scene.height), srgbBlend: false,
                  clearColor: SIMD4(scene.clear), glyphs: atlas, glyphGeneration: glyphGeneration,
                  instances: scene.primitives.map(RenderInstance.init(validatedOracle:)))
    }
}
