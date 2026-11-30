/// A mask draw keeps its page-local UVs until every glyph page in this frame is known.
internal typealias GlyphUVFixup = (
    index: Int, normUV: SIMD4<Float>, texW: Float, texH: Float, page: UInt16, forceScaled: Bool
)

/// Rasterized, fully visible label runs can move by whole device pixels without changing mask placement.
/// Shaping and hit geometry still run before this point. Retain the source buffers so changing
/// the glyphs or their exact resting pens invalidates a replay through copy-on-write.
internal struct RetainedLabelDraws {
    struct Draw {
        var instance: RenderInstance
        var page: UInt16
    }

    struct Source {
        private let glyphs: [PositionedGlyph]
        private let inkSpans: GlyphPaintSpans
        #if canImport(CoreText) && canImport(CoreGraphics)
        private let pens: [GlyphPen]
        private let placements: TextBoxGeometry.GlyphPlacements?
        #endif

        init(_ shape: ShapedText, spans: [TextSpan]?) {
            glyphs = shape.glyphs
            inkSpans = GlyphPaintSpans(spans)
            #if canImport(CoreText) && canImport(CoreGraphics)
            pens = shape.glyphPens
            placements = shape.glyphPlacements
            #endif
        }

        func matches(_ shape: ShapedText, spans: [TextSpan]?) -> Bool {
            #if canImport(CoreText) && canImport(CoreGraphics)
            guard placements === shape.glyphPlacements, sameStorage(pens, shape.glyphPens) else { return false }
            #endif
            return sameStorage(glyphs, shape.glyphs) && inkSpans == GlyphPaintSpans(spans)
        }

        private func sameStorage<T>(_ a: [T], _ b: [T]) -> Bool {
            a.count == b.count && a.withUnsafeBufferPointer { lhs in
                b.withUnsafeBufferPointer { $0.baseAddress == lhs.baseAddress }
            }
        }
    }

    var source: Source
    var origin: SIMD2<Float>
    var bounds: SIMD4<Float>
    var ink: SIMD4<Float>
    // Span colors come from the retained glyphs. Their alpha can change even if default ink is clear.
    var opacity: Float
    var baseline: Float?
    var scale: Float
    var smoothing: FontSmoothing
    var srgb: Bool
    var pages: Set<UInt16>
    var resets: UInt64
    var draws: [Draw]

    /// Maximum coordinate magnitude eligible for exact whole-pixel translation reuse (`quads.rs::MAX_COORD`).
    private static let maxCoord: Float = 8_388_608.0

    func replay(
        shaped: ShapedText, spans: [TextSpan]?, at origin: SIMD2<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        visible: SIMD4<Float>, ink: SIMD4<Float>, opacity: Float, baseline: Float?, scale: Float, smoothing: FontSmoothing, srgb: Bool,
        atlas: GlyphAtlas, into instances: inout [RenderInstance], marks: inout [UInt32], fixups: inout [GlyphUVFixup]
    ) -> Bool {
        guard self.ink == ink, self.opacity == opacity, self.baseline == baseline, self.scale == scale, self.smoothing == smoothing, self.srgb == srgb,
              source.matches(shaped, spans: spans) else { return false }
        guard let delta = Self.translationDelta(from: self.origin, to: origin, bounds: bounds, draws: draws, visible: visible),
              atlas.retainPages(pages, since: resets) else { return false }
        let dx = delta.x
        let dy = delta.y
        let allIn = bounds.x + dx >= visible.x && bounds.y + dy >= visible.y
            && bounds.z + dx <= visible.z && bounds.w + dy <= visible.w
        if allIn {
            for draw in draws {
                var glyph = draw.instance
                if dx != 0 { glyph.rect.x += dx }
                if dy != 0 { glyph.rect.y += dy }
                glyph.clip = clip
                glyph.fade = fade
                fixups.append((instances.count, glyph.uv, glyph.rect.z, glyph.rect.w, draw.page, false))
                instances.append(glyph)
                marks.append(0)
            }
            return true
        }
        for draw in draws {
            let x0 = draw.instance.rect.x + dx
            let y0 = draw.instance.rect.y + dy
            let x1 = x0 + draw.instance.rect.z
            let y1 = y0 + draw.instance.rect.w
            if y1 < visible.y || y0 > visible.w || x1 < visible.x || x0 > visible.z {
                continue
            }
            var glyph = draw.instance
            if dx != 0 { glyph.rect.x = x0 }
            if dy != 0 { glyph.rect.y = y0 }
            glyph.clip = clip
            glyph.fade = fade
            fixups.append((instances.count, glyph.uv, glyph.rect.z, glyph.rect.w, draw.page, false))
            instances.append(glyph)
            marks.append(0)
        }
        return true
    }

    /// Computes exact whole-pixel translation `(dx, dy)` between cached `oldOrigin` and `newOrigin`
    /// (`runtime/paint/quads.rs::translation_delta`, commit `eeb2a18f3`).
    internal static func translationDelta(
        from oldOrigin: SIMD2<Float>,
        to newOrigin: SIMD2<Float>,
        bounds: SIMD4<Float>,
        draws: [Draw],
        visible: SIMD4<Float>
    ) -> SIMD2<Float>? {
        func axisDelta(_ oldVal: Float, _ newVal: Float, minB: Float, maxB: Float, isY: Bool) -> Float? {
            if oldVal.bitPattern == newVal.bitPattern { return 0 }
            let d = newVal - oldVal
            guard d.isFinite, d != 0, d.rounded(.towardZero) == d,
                  oldVal + d == newVal,
                  abs(newVal) < maxCoord, abs(oldVal) < maxCoord,
                  (newVal * 256.0).truncatingRemainder(dividingBy: 1.0) == 0 else {
                return nil
            }
            // Reject translations crossing near zero where floor/trunc rounding changes sign.
            let safeFast = (oldVal >= 0 && newVal >= 0) || (minB > 4 && minB + d > 4) || (maxB < -4 && maxB + d < -4)
            if !safeFast {
                let clipLo = isY ? visible.y : visible.x
                let clipHi = isY ? visible.w : visible.z
                let crossedVisible = draws.contains { draw in
                    let p0 = isY ? draw.instance.rect.y : draw.instance.rect.x
                    let p1 = p0 + (isY ? draw.instance.rect.w : draw.instance.rect.z)
                    return min(p0, p0 + d) <= 4 && max(p1, p1 + d) >= -4
                        && p1 + d + 1 >= clipLo && p0 + d - 1 <= clipHi
                }
                if crossedVisible { return nil }
            }
            return d
        }
        guard let dx = axisDelta(oldOrigin.x, newOrigin.x, minB: bounds.x, maxB: bounds.z, isY: false),
              let dy = axisDelta(oldOrigin.y, newOrigin.y, minB: bounds.y, maxB: bounds.w, isY: true) else {
            return nil
        }
        return SIMD2<Float>(dx, dy)
    }
}
