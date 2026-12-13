import Foundation
import RuneMotion
import RuneRef

extension Runtime {
    /// Use the native stop splitter for reference frames too. Its interior radial
    /// spans may cover a smaller rectangle with the center rebased to that rect.
    func referenceGradient(
        linear: RenderLinearGradientSpec?, radial: RenderRadialGradientSpec?, node: borrowing FlatNode,
        rect: SIMD4<Float>, radii: SIMD4<Float>, scale: Float, slant: Float, turn: Float,
        opacity: Float, clip: SIMD4<Float>, _ emit: (Primitive) -> Void
    ) {
        let id = node.nodeId
        var uv: SIMD4<Float>
        let stops: [GradientStop]
        if let radial, !radial.stops.isEmpty {
            let center = Vec2(radial.center.x * rect.z, radial.center.y * rect.w)
            if let angle = radial.conicFromAngle {
                uv = SIMD4(center.x, center.y, -1, paintConicAngle(angle, node: node, sample: paintLoop(for: node)))
            } else {
                let size = Vec2(rect.z / scale, rect.w / scale)
                guard let (rx, ry) = resolveRadialRadii(radial.radius, centerLocal: Vec2(center.x / scale, center.y / scale), size: size) else { return }
                uv = SIMD4(center.x, center.y, rx * scale, ry * scale)
            }
            stops = radial.stops.prefix(16).enumerated().map { index, stop in
                let ink = scene.get(id, radialStopProps[index]).map(Color.init) ?? stop.color
                return GradientStop(ink, at: stop.offset)
            }
        } else if let linear, !linear.stops.isEmpty {
            let ux = sinf(linear.angleRadians), uy = -cosf(linear.angleRadians)
            let length = max(1e-3, abs(ux) * rect.z + abs(uy) * rect.w)
            uv = SIMD4(ux / length, uy / length, 0, slant)
            stops = linear.stops.prefix(16).enumerated().map { index, stop in
                let ink = scene.get(id, radialStopProps[index]).map(Color.init) ?? stop.color
                return GradientStop(ink, at: stop.offset)
            }
        } else { return }
        var spans: [RenderInstance] = []
        var marks: [UInt32] = []
        emitStopSpans(stops: stops, rect: rect, radii: radii, uv: uv,
                      clip: SIMD4(clip.x, clip.y, clip.x + clip.z, clip.y + clip.w), fade: .zero,
                      soft: 0.5, opacity: opacity, srgb: srgbBlend, into: &spans, marks: &marks)
        for span in spans {
            emit(.multiGradientStop(rect: span.rect, radii: span.radii, startColor: span.fill,
                                    endColor: span.border, positions: SIMD2(span.params.x, span.params.w),
                                    uv: span.uv, clip: clip, turn: turn))
        }
    }
}

extension TextSystem {
    /// Styled marks share the native renderer’s shaping, projection, clipping and
    /// reveal logic. The legacy line primitives take straight RGBA and size clips.
    func referenceStyledLines(
        _ decorations: [TextDecoration], in shaped: ShapedText, spans: [TextSpan]?, content: String,
        caseMap: TextCaseMapping? = nil, defaultColor: Color, fontSize: Float, shapeScale: Float,
        origin: SIMD2<Float>, glide: SIMD2<Float> = .zero, stretch: SIMD2<Float>,
        opacity: Float, srgb: Bool, clip: SIMD4<Float>, turn: Float,
        reveal: WordRevealFade? = nil, now: Double = 0, _ emit: (Primitive) -> Void
    ) {
        guard !decorations.isEmpty else { return }
        let edges = SIMD4(clip.x, clip.y, clip.x + clip.z, clip.y + clip.w)
        paintStyledLines(decorations, in: shaped, spans: spans, content: content, caseMap: caseMap,
                         defaultColor: defaultColor, fontSize: fontSize, shapeScale: shapeScale, origin: origin,
                         glide: glide, stretch: stretch, opacity: opacity, srgb: srgb, clip: edges, fade: .zero,
                         reveal: reveal, now: now) { line in
            let alpha = line.fill.w
            guard alpha > 0 else { return }
            let ink = SIMD4(line.fill.x / alpha, line.fill.y / alpha, line.fill.z / alpha, alpha)
            if line.params.y == KIND_DASHED {
                var primitive = Primitive.styledLine(rect: line.rect, color: ink, thickness: line.params.x,
                                                     pattern: line.uv, clip: clip)
                primitive.turn = turn
                emit(primitive)
            } else {
                emit(.roundedRect(rect: line.rect, fill: ink, clip: clip, turn: turn))
            }
        }
    }
}
