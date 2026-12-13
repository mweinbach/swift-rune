import RuneMotion
import RuneRef

extension Runtime {
    /// The reference and native paths share the same tooltip state machine,
    /// shaping, card positioning and motion. Upload its small overlay before
    /// freezing the atlas so masks first seen on this frame are present.
    @inline(never)
    func paintDrawnHelp(
        at now: Double, elements: [PaintedElement], geometry: FrameGeometry<HitGeometry>,
        rects: FrameGeometry<MotionRect>, scales: PresentedScales, links: [String: [TextLinkBox]],
        instances: inout [RenderInstance], marks: inout [UInt32], glyphFixups: inout [GlyphUVFixup],
        alreadyPublished: Bool = false
    ) {
        guard layoutObservers.hasDrawnHelp || !helpState.hits.isEmpty || helpState.tipState != .idle
                || helpState.leaving != nil || !helpState.regions.isEmpty else { return }
        if !alreadyPublished {
            pickCandidates.invalidate()
            publishDrawnHelp(geometry: geometry, scales: scales, links: links, count: elements.count,
                             nodeAt: { elements[$0].slot })
        }
        var commands: [Primitive] = []
        var pages: [Int: UInt16] = [:]
        updateHelp(at: now, primitives: &commands, recordGlyphPage: { pages[$0] = $1 },
                   geometry: geometry, rects: rects)
        func premul(_ c: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
        }
        for (idx, p) in commands.enumerated() {
            let clip = SIMD4(p.clip.x, p.clip.y, p.clip.x + p.clip.z, p.clip.y + p.clip.w)
            var inst = RenderInstance(rect: p.rect, radii: p.radii, fill: premul(p.fill), border: .zero,
                                      params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: clip, fade: .zero)
            switch p.kind {
            case .roundedRect:
                inst.border = premul(p.border)
                inst.params.x = p.params.x
            case .triangle:
                inst.params = SIMD4(p.params.x, KIND_TRIANGLE, 0, 1)
                inst.radii = p.uv
                inst.uv = SIMD4(p.fadeOrigin.x, p.fadeOrigin.y, 0, 0)
            case .dropShadow:
                let spread = p.params.z
                let (dx, dy) = (p.uv.x, p.uv.y)
                inst.rect = SIMD4(p.border.x + dx - spread, p.border.y + dy - spread,
                                  p.border.z + 2 * spread, p.border.w + 2 * spread)
                guard inst.rect.z > 0, inst.rect.w > 0 else { continue }
                inst.radii = SIMD4(repeating: max(0, p.radii.x + spread))
                if p.params.x > 0 {
                    inst.params = SIMD4(0, KIND_SHADOW, max(0.5, p.params.x * 0.5), 1)
                } else if p.params.w != 0 && spread > 0 && dx == 0 && dy == 0 {
                    inst.border = inst.fill
                    inst.fill = .zero
                    inst.params.x = spread
                }
            case .glyph:
                inst.params = SIMD4(0, KIND_GLYPH, 0, p.params.w)
                inst.uv = p.uv
                glyphFixups.append((instances.count, p.uv, p.rect.z, p.rect.w, pages[idx] ?? 0, p.params.z == 0))
            case .image:
                inst.params = SIMD4(p.params.x, KIND_IMAGE, p.params.z, 1)
                inst.uv = SIMD4(p.uv.x, p.uv.y, p.uv.z - p.uv.x, p.uv.w - p.uv.y)
            default:
                continue
            }
            instances.append(inst)
            marks.append(0)
        }
    }
}
