// examples/cursed-settings/src/gfx.rs
import Rune
import RuneDemoRendering
import RuneFX
import RuneLight

/// Draw unlit controls in order, interleaving effects at marked boundaries.
/// A lit window has one composited lighting result and its effects follow it.
struct CursedPaint {
    let source: RenderFrame
    var main: [RenderInstance] = []
    var base: [RenderInstance] = []
    var text: [RenderInstance] = []
    var cache: [RenderInstance] = []
    var cursor: [RenderInstance] = []
    var primitives: [Prim] = []
    var ordered: [(at: Int, layer: FxLayer)] = []
    var positions: [CursedEffect.Anchor: Int] = [:]
    var lighting: LightScene?
    let opacity: Float

    static func flattened(_ instances: [RenderInstance], marks: [UInt32],
                          visit: (RenderInstance, UInt32) -> Void) {
        var opacity: Float = 1
        var stack: [Float] = []
        for (i, instance) in instances.enumerated() {
            switch instance.params.y {
            case KIND_LAYER:
                stack.append(opacity)
                opacity *= instance.fill.w.isFinite ? min(max(instance.fill.w, 0), 1) : 1
            case KIND_LAYER_END:
                opacity = stack.popLast() ?? 1
            default:
                visit(CursedGfx.applyOpacity(instance, opacity), i < marks.count ? marks[i] : 0)
            }
        }
    }

    init(_ frame: RenderFrame, effects: CursedEffects, scale: Float) {
        source = frame
        opacity = effects.lit
        let lit = opacity > 0.002
        main.reserveCapacity(frame.instances.count)
        Self.flattened(frame.instances, marks: frame.marks) { q, mark in
            let node = CursedNode(rawValue: mark & 0xffff) ?? .none
            if node == .cursor {
                cursor.append(q)
                return
            }
            if positions[.under(node)] == nil { positions[.under(node)] = main.count }
            if effects.flushing && node == .cache {
                cache.append(q)
            } else {
                main.append(q)
                if lit {
                    if q.params.y == KIND_GLYPH {
                        text.append(q)
                    } else {
                        base.append(q)
                        let material = CursedMaterial(rawValue: (mark >> 16) & 0xff) ?? .flat
                        if let primitive = Self.primitive(q, material, scale) { primitives.append(primitive) }
                    }
                }
            }
            positions[.over(node)] = main.count
        }
        positions[.top] = main.count
        if lit {
            var lights = effects.lights
            if lights.isEmpty { lights.append(Light.point(0, 0, 1).intensity(0)) }
            lighting = LightScene(prims: primitives, lights: lights, settings: effects.settings)
        }
        for effect in effects.layers {
            if let position = positions[effect.anchor] {
                ordered.append((lit ? main.count : position, effect.layer))
            }
        }
        // Stable sort keeps the authored order for effects at a shared anchor.
        ordered.sort { $0.at < $1.at }
    }

    private static func primitive(_ q: RenderInstance, _ material: CursedMaterial, _ s: Float) -> Prim? {
        guard q.params.y == KIND_RECT, q.fill.w >= 0.02, material != .flat else { return nil }
        let rgb = SIMD3(q.fill.x, q.fill.y, q.fill.z) / q.fill.w
        let shape = Prim.fromRune(rect: q.rect, radii: q.radii).albedo(rgb)
        switch material {
        case .flat: return nil
        case .card:
            return shape.raised(5 * s).bevel(width: 5 * s, height: 1.5 * s).gloss(0.45, roughness: 0.45)
        case .control:
            return shape.on(5 * s).raised(2.5 * s).bevel(width: 4 * s, height: 1.2 * s).gloss(0.6, roughness: 0.35)
        case .selection:
            return shape.raised(1.5 * s).bevel(width: 4 * s, height: 0.8 * s).gloss(0.5, roughness: 0.4)
        }
    }

    func paint(_ instances: [RenderInstance]) -> ScaledPaint {
        var frame = source
        frame.instances = instances
        frame.marks = []
        return ScaledPaint(frame: frame, scale: 1)
    }

    func draw(_ passes: any DemoPasses, scale: Float) throws {
        let ui = paint(main)
        var offset = ordered.first?.at ?? main.count
        try passes.paint(ui, range: 0..<offset, to: .scene, load: .clear(source.clearColor))
        if let lighting {
            let color = source.clearColor
            let a = max(color.w, 1e-4)
            let clear = SIMD4(color.x / a, color.y / a, color.z / a, 1)
            try passes.paint(paint(base), range: base.indices, to: .base, load: .clear(clear))
            try passes.paint(paint(text), range: text.indices, to: .text, load: .clear(.zero))
            try passes.light(lighting, base: .base, text: .text, to: .run)
            if opacity < 1 {
                try passes.combine(.copy, .scene, .scene, to: .spare, clip: NO_CLIP)
                try passes.combine(.lit, .run, .spare, to: .scene, clip: NO_CLIP, opacity: opacity)
            } else {
                try passes.combine(.lit, .run, .run, to: .scene, clip: NO_CLIP)
            }
        }
        if !cache.isEmpty {
            try passes.paint(paint(cache), range: cache.indices, to: .run, load: .clear(.zero))
        }
        if !ordered.isEmpty {
            // The sidebar frosts the copy directly using the lens shader's
            // local taps. Lab and Showreel opt into the full blur pyramid.
            try passes.effects(ordered.map(\.layer), scale: scale, clip: NO_CLIP,
                               hasSource: !cache.isEmpty, mask: false, blurBackdrop: false) { i in
                let end = ordered[i].at
                if end > offset {
                    try passes.paint(ui, range: offset..<end, to: .scene, load: .load)
                    offset = end
                }
            }
        }
        if offset < main.count {
            try passes.paint(ui, range: offset..<main.count, to: .scene, load: .load)
        }
        if !cursor.isEmpty {
            try passes.paint(paint(cursor), range: cursor.indices, to: .scene, load: .load)
        }
        try passes.combine(.resolve, .scene, .scene, to: .output, clip: NO_CLIP)
    }
}
