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
    /// Conservative glyph-bearing window `(2.0 * em * s + 4.0).max(16.0)` around `0.0` (`quads.rs::QuadMeta::margin`, `64e388254`).
    var margin: Float
    /// Minimum `[x, y]` origin needed to keep every glyph pen in the band non-negative (`quads.rs::QuadMeta::lead`, `64e388254`).
    var lead: SIMD2<Float>
    var ltrUnindented: Bool
    /// False if the atlas overflowed, em exceeded the direct cap, or the atlas reset mid-emit (`quads.rs::Entry::complete`, `64e388254`).
    var complete: Bool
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
    private static let maxCoord: Float = 16_384.0

    /// Minimum `[x, y]` origin needed to keep every glyph pen in `lineRange` non-negative
    /// (`content/text/mod.rs::band_pen_lead`, `64e388254`).
    internal static func bandPenLead(shaped: ShapedText, lineRange: Range<Int>, scale: Float) -> SIMD2<Float> {
        var minX: Float = 0.0
        var minY: Float = 0.0
        let lo = max(0, lineRange.lowerBound)
        let hi = min(shaped.lineGlyphRanges.count, lineRange.upperBound)
        for li in lo..<hi {
            let base = li < shaped.lineBaselinesPx.count ? shaped.lineBaselinesPx[li] : 0.0
            minY = min(minY, base - 0.5)
            let range = shaped.lineGlyphRanges[li]
            #if canImport(CoreText) && canImport(CoreGraphics)
            if shaped.glyphPens.count == shaped.glyphs.count {
                for gi in range where gi < shaped.glyphPens.count {
                    let pen = shaped.glyphPens[gi]
                    if pen.sizePx <= 1e-4 { continue }
                    minX = min(minX, pen.xPx)
                    minY = min(minY, base + pen.yOffsetPx - 0.5)
                }
                continue
            }
            #endif
            for gi in range where gi < shaped.glyphs.count {
                let g = shaped.glyphs[gi]
                minX = min(minX, g.rect.x * scale)
                minY = min(minY, g.rect.y * scale - 0.5)
            }
        }
        return SIMD2<Float>(minX < 0.0 ? (-minX + 1.0 / 256.0) : 0.0, max(0.0, -minY))
    }

    func replay(
        shaped: ShapedText, spans: [TextSpan]?, at origin: SIMD2<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        visible: SIMD4<Float>, ink: SIMD4<Float>, opacity: Float, baseline: Float?, scale: Float, smoothing: FontSmoothing, srgb: Bool,
        atlas: GlyphAtlas, tk: Float = 1.0, raster: Float = 1.0,
        into instances: inout [RenderInstance], marks: inout [UInt32], fixups: inout [GlyphUVFixup]
    ) -> Bool {
        guard complete,
              self.ink == ink, self.opacity == opacity, self.baseline == baseline, self.scale == scale, self.smoothing == smoothing, self.srgb == srgb,
              source.matches(shaped, spans: spans) else { return false }
        guard let delta = Self.translationDelta(
            from: self.origin,
            to: origin,
            bounds: bounds,
            margin: margin,
            lead: lead,
            ltrUnindented: ltrUnindented,
            draws: draws,
            visible: visible,
            tk: tk,
            raster: raster
        ),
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
    /// (`runtime/paint/quads.rs::translation_delta`, `64e388254`).
    internal static func translationDelta(
        from oldOrigin: SIMD2<Float>,
        to newOrigin: SIMD2<Float>,
        bounds: SIMD4<Float>,
        margin: Float = 16.0,
        lead: SIMD2<Float> = .zero,
        ltrUnindented: Bool = true,
        draws: [Draw],
        visible: SIMD4<Float>,
        tk: Float = 1.0,
        raster: Float = 1.0
    ) -> SIMD2<Float>? {
        let sameX = oldOrigin.x.bitPattern == newOrigin.x.bitPattern
        let sameY = oldOrigin.y.bitPattern == newOrigin.y.bitPattern
        if sameX && sameY {
            return .zero
        }
        // Non-unit zoom scales glyph offsets around `origin`; empty entries match only at `oldOrigin`.
        if draws.isEmpty || tk != 1.0 || raster != 1.0 {
            return nil
        }
        let m = margin
        let dx: Float
        if sameX {
            dx = 0
        } else {
            let d = newOrigin.x - oldOrigin.x
            guard d.isFinite, d != 0, d.rounded(.towardZero) == d,
                  oldOrigin.x + d == newOrigin.x,
                  abs(newOrigin.x) < maxCoord, abs(oldOrigin.x) < maxCoord,
                  (newOrigin.x * 256.0).truncatingRemainder(dividingBy: 1.0) == 0 else {
                return nil
            }
            let safeSign = (ltrUnindented && oldOrigin.x >= lead.x && newOrigin.x >= lead.x)
                || (bounds.x > m && bounds.x + d > m)
                || (bounds.z < -m && bounds.z + d < -m)
            if !safeSign {
                return nil
            }
            dx = d
        }
        let dy: Float
        if sameY {
            dy = 0
        } else {
            let d = newOrigin.y - oldOrigin.y
            guard d.isFinite, d != 0, d.rounded(.towardZero) == d,
                  oldOrigin.y + d == newOrigin.y,
                  abs(newOrigin.y) < maxCoord, abs(oldOrigin.y) < maxCoord,
                  (newOrigin.y * 256.0).truncatingRemainder(dividingBy: 1.0) == 0 else {
                return nil
            }
            let safeFast = (oldOrigin.y >= lead.y && newOrigin.y >= lead.y)
                || (bounds.y > m && bounds.y + d > m)
                || (bounds.w < -m && bounds.w + d < -m)
            if !safeFast {
                let crossedVisible = draws.contains { draw in
                    let y0 = draw.instance.rect.y
                    let y1 = y0 + draw.instance.rect.w
                    return min(y0, y0 + d) <= m && max(y1, y1 + d) >= -m
                        && y1 + d + 1 >= visible.y && y0 + d - 1 <= visible.w
                }
                if crossedVisible {
                    return nil
                }
            }
            dy = d
        }
        return SIMD2<Float>(dx, dy)
    }
}
