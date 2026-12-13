import Foundation
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Text box geometry shared by layout, measuring and paint, ported from upstream
/// `runtime/commit/text_layout.rs` (`text_width`, `FIT_SLACK`, #934 / #948),
/// `runtime/paint/build.rs` + `paint/content.rs` (`LeafBox::exact_off`, #935 / #963) and
/// `runtime/selection/text_marks.rs` (`pixel_rect`, #935).
public enum TextBoxGeometry {
    /// `px` device pixels rounded up to a 64th of one, the unit Chromium's layout keeps a text
    /// run's width in (`LayoutUnit`): a label is as wide as its glyphs, so what follows it sits
    /// where Chromium puts it, never up to a pixel further on (`text_layout::text_width`, #934).
    @inline(__always)
    public static func textWidth(_ px: Float) -> Float {
        max(0, ((px - 1e-3) * 64.0).rounded(.up)) / 64.0
    }

    /// A text box's width in points from its widest line, `maxLineWidthPt` points at `scale`: as wide
    /// as that line to a 64th of a device pixel, `text_width(w * scale) / scale` (`compute_layout`,
    /// `TextSystem::measure`, #934). The portable (headless) shaper sizes its boxes with it, so it is
    /// compiled and tested on every platform.
    @inline(__always)
    public static func boxWidth(maxLineWidthPt: Float, scale: Float) -> Float {
        let s = max(scale, 1e-4)
        return textWidth(maxLineWidthPt * s) / s
    }

    /// Unwrapped lines keep their intrinsic layout. Place that layout between the padded
    /// edges, including when it overflows the box (upstream `text_layout::text_x`).
    static func inlineOffset(align: TextAlign, wrap: TextWrap, shaped: ShapedText, innerWidth: Float,
                             textScale: Float = 1, pixelScale: Float) -> Float {
        guard wrap == .noWrap else { return 0 }
        let rtl = shaped.forcedDirection.map { $0 == .rtl } ?? shaped.primaryIsRTL
        switch (align, rtl) {
        case (.leading, false), (.justified, false), (.trailing, true): return 0
        default: break
        }
        let space = innerWidth - boxWidth(maxLineWidthPt: shaped.size.x * textScale, scale: pixelScale)
        return align == .center ? space * 0.5 : space
    }

    /// Device px a text may run past the width it wraps at and still fit: `textWidth` can round
    /// a box up to 1e-3 px under its text, and points to device px and back loses a little more,
    /// so a text laid out again in its own shrink-to-fit box would otherwise wrap its last word.
    /// Blink compares both in the same `LayoutUnit`s, where they're equal
    /// (`text_layout::FIT_SLACK`, #948).
    public static let fitSlack: Float = 1.0 / 256.0

    /// The wrap width in points a text lays out at inside `w` points at `scale`: `w * scale +
    /// FIT_SLACK` device px (`compute_layout` / `relayout::lay_out_text`, #948).
    @inline(__always)
    public static func wrapWidth(_ w: Float?, scale: Float) -> Float? {
        guard let w else { return nil }
        let s = max(scale, 1e-4)
        return (w * s + fitSlack) / s
    }

    /// Where a text's exact box rests against where its snapped box rests (device px), its paint
    /// containment's rounding in (`LeafBox::exact_off`, `build.rs`). Pass the steady translation
    /// in device pixels so scrolling and gliding rows carry their laid-out glyphs with the box.
    /// Zero under an `El.offset` here or above (`pixel_snap::Inherit.shifted`,
    /// #963): a translation, as a CSS transform is, moves a text with its box.
    public static func leafExactOff(
        rest: PixelSnap.Parent?,
        rigid: SIMD2<Float>,
        containPx: SIMD2<Float>,
        shifted: Bool
    ) -> SIMD2<Float> {
        if shifted { return .zero }
        let o = rest?.exactOff(rigid: rigid) ?? .zero
        let c = containPx
        return SIMD2<Float>(
            o.x + (c.x + 0.5).rounded(.down) - c.x,
            o.y + (c.y + 0.5).rounded(.down) - c.y
        )
    }

    /// Whether a text lays out from its exact resting place (`content.rs`): only when its scale is
    /// still and whole (`scale_motion == Still`, `sc ~ 1`) and it isn't a field, which keeps its
    /// snapped box, shared by its caret and selection.
    @inline(__always)
    public static func restsExact(isInput: Bool, scaleStill: Bool, scale: SIMD2<Float>) -> Bool {
        scaleStill && abs(scale.x - 1.0) < 1e-5 && abs(scale.y - 1.0) < 1e-5 && !isInput
    }

    /// A highlight's box (device px `x, y, w, h`) from text at `origin` (points) drawn `k` times
    /// its size, `box` its layout box in points (`x, y, w, h`), its edges on the device grid, as
    /// Chromium snaps a selection's rect: hard-edged wherever the text's origin falls
    /// (`text_marks::pixel_rect`, #935).
    public static func pixelRect(origin: SIMD2<Float>, box: SIMD4<Float>, k: SIMD2<Float>, pxScale s: Float) -> SIMD4<Float> {
        let x0 = ((origin.x + box.x * k.x) * s).rounded()
        let y0 = ((origin.y + box.y * k.y) * s).rounded()
        let x1 = ((origin.x + (box.x + box.z) * k.x) * s).rounded()
        let y1 = ((origin.y + (box.y + box.w) * k.y) * s).rounded()
        return SIMD4<Float>(x0, y0, x1 - x0, y1 - y0)
    }

    /// Round each shaped baseline where it lands from the text's fractional absolute origin (#935).
    public static func roundedBaselines(originYPx: Float, shaped: ShapedText) -> [Float] {
        shaped.lineBaselinesPx.map { PixelSnap.roundHalfUp(originYPx + $0) }
    }

    /// A glyph quad's top (device px) on line `line`, `localTopPx` its top in the shaped text
    /// (device px from the layout's top): its baseline where `roundedBaselines` lands it, the glyph
    /// where it sits against its own baseline.
    @inline(__always)
    public static func glyphTop(localTopPx: Float, line: Int, roundedBaselines: [Float], shaped: ShapedText) -> Float {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        // A native line mask starts on an integer raster row even when its font reports
        // a fractional ascent. Preserve that row relative to the snapped absolute baseline.
        return roundedBaselines[line] + PixelSnap.roundHalfUp(localTopPx - shaped.lineBaselinesPx[line])
        #else
        roundedBaselines[line] + (localTopPx - shaped.lineBaselinesPx[line])
        #endif
    }
}

extension TextBoxGeometry {
    /// Keep the unsnapped fraction until the individual glyph's pen has been added.
    /// Rounding the run and glyph separately shifts some glyphs by a quarter pixel.
    /// Native mask phases occupy the same atlas tile at a given whole origin.
    static func outlineResidualX(origin: Float, pixel: Float, phase: UInt8, glide: Float) -> Int16 {
        let delta = origin - pixel - Float(phase) / 60 + (glide * 4).rounded() / 4
        return Int16(exactly: (delta * 1024).rounded()) ?? 0
    }

    static func outlinePenY(anchor: Float, ascent: Float, tileY: Float) -> Float {
        (anchor - ascent).rounded() - PixelSnap.roundHalfUp(-ascent) - tileY
    }

    /// Quantize a Skia pen to Parley's 1/256 px grid, then pick its nearest quarter pixel.
    /// Windows and Windfoil both round ties upward, including negative positions.
    @inline(__always)
    public static func quarterPen(_ at: Float) -> (fx: Float, phase: UInt8) {
        guard at.isFinite else { return (0, 0) }
        // Beyond 2^23 a Float already represents whole pixels; scaling it can overflow.
        if abs(at) >= 8_388_608 { return (at, 0) }
        let aligned = (at * 256).rounded() / 256
        let quarters = ((aligned + 0.125) * 4).rounded(.down)
        let fx = (quarters / 4.0).rounded(.down)
        return (fx, UInt8(quarters - fx * 4.0))
    }
}

#if canImport(CoreText) && canImport(CoreGraphics)
/// A shaped glyph's face and exact pen (shaping px from the layout's left, its glide in), kept so
/// paint can round the pen at its absolute place (`glyph_emit.rs`, #935).
internal struct GlyphPen {
    let font: CTFont
    let glyph: CGGlyph
    let sizePx: Float
    var xPx: Float
    let glideX: Float
    let binY: UInt8
    let smoothing: FontSmoothing
    let isColor: Bool
    var yOffsetPx: Float = 0
    var phase: UInt8 = 0
    var bearingX: Float = 0
    var maskTexels: UInt32 = 0
}
#endif

extension TextBoxGeometry {
    /// A layout retains its initial phase per glyph and at most one alternative phase per
    /// index. The atlas pins the relevant shelves once per draw before UVs are reused.
    final class GlyphPlacements: @unchecked Sendable {
        fileprivate struct Alternate {
            let phase: UInt8
            let ppem: Float
            let entry: GlyphAtlas.Entry
        }
        fileprivate struct Alternates {
            var values: [Int: Alternate] = [:]
            var pages: UInt8 = 0
            var generation: UInt64 = 0
        }
        fileprivate let sourcePages: UInt8
        fileprivate let sourceGeneration: UInt64
        fileprivate let lock = NSLock()
        fileprivate var alternates = Alternates()

        func retainSource(in atlas: GlyphAtlas) -> Bool {
            atlas.retainGlyphPlacements(sourcePages, since: sourceGeneration)
        }

        init(glyphs: [PositionedGlyph], since generation: UInt64) {
            sourcePages = glyphs.reduce(into: UInt8(0)) { mask, glyph in mask |= 1 << glyph.atlasPage }
            sourceGeneration = generation
        }
    }

    final class GlyphPlacementBatch {
        fileprivate let source: GlyphPlacements
        fileprivate let atlas: GlyphAtlas
        fileprivate var alternates: GlyphPlacements.Alternates
        fileprivate var changed = false
        private(set) var reusedTexels = SIMD8<UInt32>.zero
        fileprivate let generation: UInt64

        init?(shaped: ShapedText, atlas: GlyphAtlas, exact: Bool) {
            #if canImport(CoreText) && canImport(CoreGraphics)
            guard exact, let source = shaped.glyphPlacements,
                  source.retainSource(in: atlas) else { return nil }
            self.source = source
            self.atlas = atlas
            self.generation = atlas.resets
            var previous = source.lock.withLock { source.alternates }
            let oldPages = previous.pages
            if previous.pages != 0 {
                let live = atlas.retainSurvivingPages(previous.pages, since: previous.generation)
                if live != previous.pages {
                    previous.values = previous.values.filter { live & (1 << $0.value.entry.page) != 0 }
                    previous.pages = live
                }
            }
            self.alternates = previous
            self.changed = oldPages != previous.pages
            #else
            return nil
            #endif
        }

        func finish() {
            if changed {
                alternates.generation = generation
                source.lock.withLock { source.alternates = alternates }
            }
        }

        fileprivate func touch(_ page: UInt16, _ area: UInt32) {
            let slot = Int(page)
            if slot < 8 { reusedTexels[slot] += min(UInt32.max - reusedTexels[slot], area) }
        }

        fileprivate func cached(index: Int, phase: UInt8, ppem: Float) -> GlyphAtlas.Entry? {
            guard let hit = alternates.values[index], hit.phase == phase, hit.ppem == ppem else { return nil }
            let entry = hit.entry
            atlas.touchMask(entry)
            touch(entry.page, UInt32(entry.pixelSize.x * entry.pixelSize.y))
            return entry
        }

        fileprivate func keep(_ entry: GlyphAtlas.Entry, index: Int, phase: UInt8, ppem: Float) {
            alternates.values[index] = .init(phase: phase, ppem: ppem, entry: entry)
            alternates.pages |= 1 << entry.page
            changed = true
        }
    }

    /// Snap the resting pen as CoreGraphics or Skia does, then apply movement in quarters.
    /// Keep the phase in sixtieths, which represents all of CoreGraphics' quantisation steps.
    static func glyphPen(at x: Float, ppem: Float, glide: Float, smoothing: FontSmoothing) -> (pixel: Float, phase: UInt8) {
        let rest: (pixel: Float, phase: UInt8)
        if smoothing.isOutlineMode || smoothing == .directWrite || smoothing == .clearType {
            let (pixel, phase) = quarterPen(x)
            rest = (pixel, phase * 15)
        } else {
            rest = TextCoreTextMatch.glyphX(x, ppem: ppem)
        }
        let phases = TextCoreTextMatch.phases
        let delta = Float(rest.phase) + (glide * 4).rounded() * (phases / 4)
        guard delta.isFinite else { return rest }
        let whole = floorf(delta / phases)
        return (rest.pixel + whole, UInt8(exactly: delta - whole * phases) ?? 0)
    }

    /// Quantize glide separately from the resting pen. A small negative pen and
    /// a negative sub-phase glide must still produce the same bits as rest.
    static func glyphPenY(at y: Float, glide: Float) -> (pixel: Float, phase: UInt8) {
        let phases = Float(GlyphAtlas.glidePhases)
        let position = y.rounded() * phases + (glide * phases).rounded() + 0
        guard position.isFinite else { return (0, 0) }
        let pixel = floorf(position / phases)
        return (pixel, UInt8(exactly: position - pixel * phases) ?? 0)
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    /// Glyph `g` (shaped at `shapeScale`) of a text laid out from `originXPx` (device px, possibly
    /// fractional). The quad starts on a whole pixel and its mask carries the phase selected by
    /// the rasterizer. Colour glyphs always round to a whole pixel.
    static func placedGlyph(
        _ g: PositionedGlyph,
        pen: GlyphPen,
        originXPx: Float,
        shapeScale s: Float,
        atlas: GlyphAtlas,
        placements: GlyphPlacementBatch? = nil,
        index: Int = 0
    ) -> (xPx: Float, glyph: PositionedGlyph) {
        let at = originXPx + pen.xPx
        if pen.isColor {
            let bearing = g.rect.x * s - pen.xPx.rounded()
            return (at.rounded() + bearing, g)
        }
        let (fx, phase) = glyphPen(at: at, ppem: pen.sizePx, glide: pen.glideX, smoothing: pen.smoothing)
        if let placements, phase == pen.phase {
            placements.atlas.touchMask(g, area: pen.maskTexels)
            placements.touch(g.atlasPage, pen.maskTexels)
            return (fx + pen.bearingX, g)
        }
        let entry: GlyphAtlas.Entry
        if let previous = placements?.cached(index: index, phase: phase, ppem: pen.sizePx) {
            entry = previous
        } else {
            guard let placed = atlas.rasterizeGlyph(font: pen.font, glyph: pen.glyph, fontSizePx: pen.sizePx,
                phaseX: phase, subpixelYBin: pen.binY, smoothing: pen.smoothing,
                inkBucket: g.classicInk?.source.bucket ?? g.outlineGroup?.inkVariant?.bucket ?? 0),
                placed.pixelSize.x > 0, placed.pixelSize.y > 0 else { return (originXPx + g.rect.x * s, g) }
            entry = placed
            placements?.keep(placed, index: index, phase: phase, ppem: pen.sizePx)
        }
        var out = g
        out.uv = entry.uv
        out.atlasPage = entry.page
        out.classicInk = entry.classicInk
        out.outlineGroup = entry.outlineGroup
        out.rect.z = Float(entry.pixelSize.x) / s
        out.rect.w = Float(entry.pixelSize.y) / s
        return (fx + entry.bearingPx.x, out)
    }
    #endif
}

extension TextBoxGeometry {
    /// Adjacent labels usually share the current zoom, so they can reuse resized CoreText faces.
    struct ScaledLabelRasters {
        private var last: ScaledGlyphRaster?

        mutating func raster(scale: Float, still: Bool) -> ScaledGlyphRaster? {
            if let last, last.factor == scale, last.still == still { return last }
            guard let raster = ScaledGlyphRaster(scale: scale, still: still) else { return nil }
            last = raster
            return raster
        }
    }

    /// Rasterize the original run's glyph IDs at a different ppem. The shaper's advances,
    /// line breaks and baselines are in layout pixels; only `glyph_emit.rs` scales them.
    final class ScaledGlyphRaster {
        let factor: Float
        let still: Bool
        #if canImport(CoreText) && canImport(CoreGraphics)
        private var fonts: [CTFont: CTFont] = [:]
        #endif

        init?(scale: Float, still: Bool) {
            #if canImport(CoreText) && canImport(CoreGraphics)
            guard scale.isFinite, scale > 0, abs(scale - 1) > 1e-5 else { return nil }
            self.factor = scale
            self.still = still
            #else
            return nil
            #endif
        }

        #if canImport(CoreText) && canImport(CoreGraphics)
        func place(_ source: PositionedGlyph, pen: GlyphPen, baseline: Float, origin: SIMD2<Float>,
                   screenScale: SIMD2<Float>, pixelScale: Float, atlas: GlyphAtlas,
                   index: Int, placements: GlyphPlacementBatch?)
            -> (glyph: PositionedGlyph, rect: SIMD4<Float>)? {
            func resizedFont() -> CTFont {
                if let known = fonts[pen.font] { return known }
                let font = CTFontCreateCopyWithAttributes(pen.font, CGFloat(pen.sizePx * factor), nil, nil)
                fonts[pen.font] = font
                return font
            }
            let rOrigin = still ? origin : .zero
            let x = rOrigin.x + pen.xPx * factor
            let y = ((rOrigin.y + baseline * factor).rounded() + pen.yOffsetPx * factor).rounded()
            let ppem = pen.sizePx * factor
            let at: SIMD2<Float>, size: SIMD2<Float>
            var glyph: PositionedGlyph
            if pen.isColor {
                guard let entry = atlas.rasterizeColorGlyph(font: resizedFont(), glyph: pen.glyph, fontSizePx: ppem) else { return nil }
                at = SIMD2(x.rounded(), y) + entry.bearingPx
                size = SIMD2(Float(entry.pixelSize.x), Float(entry.pixelSize.y))
                glyph = PositionedGlyph(rect: .zero, colorGlyph: entry, color: source.color, utf8Offset: source.utf8Offset)
            } else {
                let placed = glyphPen(at: x, ppem: ppem, glide: 0, smoothing: pen.smoothing)
                let entry: GlyphAtlas.Entry
                if let previous = placements?.cached(index: index, phase: placed.phase, ppem: ppem) {
                    entry = previous
                } else {
                    guard let mask = atlas.rasterizeGlyph(font: resizedFont(), glyph: pen.glyph, fontSizePx: ppem,
                        phaseX: placed.phase, smoothing: pen.smoothing,
                        inkBucket: source.classicInk?.source.bucket ?? source.outlineGroup?.inkVariant?.bucket ?? 0),
                        mask.pixelSize.x > 0, mask.pixelSize.y > 0 else { return nil }
                    entry = mask
                    placements?.keep(mask, index: index, phase: placed.phase, ppem: ppem)
                }
                at = SIMD2(placed.pixel, y) + entry.bearingPx
                size = SIMD2(Float(entry.pixelSize.x), Float(entry.pixelSize.y))
                glyph = source
                glyph.uv = entry.uv
                glyph.atlasPage = entry.page
                glyph.classicInk = entry.classicInk
                glyph.outlineGroup = entry.outlineGroup
            }
            let relative = at - rOrigin
            glyph.rect = SIMD4(relative.x, relative.y, size.x, size.y) / (pixelScale * factor)
            let zoom = screenScale / factor
            let topLeft = origin + relative * zoom
            return (glyph, SIMD4(topLeft.x, topLeft.y, size.x * zoom.x, size.y * zoom.y))
        }
        #endif
    }

    /// Places a shaped quad on the same absolute baseline and pen for the CPU and Metal paint paths.
    static func paintGlyph(
        _ source: PositionedGlyph, index: Int, shaped: ShapedText,
        origin: SIMD2<Float>, scale: SIMD2<Float>, pixelScale: Float,
        restsExact: Bool, baselines: [Float], line: inout Int, atlas: GlyphAtlas, raster: ScaledGlyphRaster? = nil,
        placements: GlyphPlacementBatch? = nil
    ) -> (glyph: PositionedGlyph, rect: SIMD4<Float>) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if let raster, shaped.glyphPens.count == shaped.glyphs.count, shaped.glyphPens.indices.contains(index) {
            while line + 1 < shaped.lineGlyphRanges.count && index >= shaped.lineGlyphRanges[line].upperBound { line += 1 }
            if shaped.lineBaselinesPx.indices.contains(line),
               let placed = raster.place(source, pen: shaped.glyphPens[index], baseline: shaped.lineBaselinesPx[line],
                                         origin: origin, screenScale: scale, pixelScale: pixelScale, atlas: atlas,
                                         index: index, placements: placements) {
                return placed
            }
        }
        #endif
        var glyph = source
        var x = origin.x + glyph.rect.x * scale.x * pixelScale
        if restsExact {
            (x, glyph) = restingGlyph(glyph, index: index, shaped: shaped, originXPx: origin.x, pxScale: pixelScale,
                                      atlas: atlas, placements: placements)
        }
        var y = origin.y + glyph.rect.y * scale.y * pixelScale
        if !baselines.isEmpty {
            let ranges = shaped.lineGlyphRanges
            while line + 1 < ranges.count && index >= ranges[line].upperBound { line += 1 }
            if line < baselines.count {
                y = glyphTop(localTopPx: glyph.rect.y * pixelScale, line: line, roundedBaselines: baselines, shaped: shaped)
            }
        }
        return (glyph, SIMD4<Float>(x, y, glyph.rect.z * scale.x * pixelScale, glyph.rect.w * scale.y * pixelScale))
    }

    /// Glyph `index` of `shaped` (shaped at `pxScale`) for a text laid out from `originXPx` (device
    /// px): its quad's left edge and the mask drawn for its absolute pen phase (`placedGlyph`).
    /// Without its pens (a text that isn't CoreText-shaped) it
    /// keeps the shaped quad.
    static func restingGlyph(
        _ g: PositionedGlyph,
        index: Int,
        shaped: ShapedText,
        originXPx: Float,
        pxScale: Float,
        atlas: GlyphAtlas,
        placements: GlyphPlacementBatch? = nil
    ) -> (xPx: Float, glyph: PositionedGlyph) {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.glyphPens.count == shaped.glyphs.count, index >= 0, index < shaped.glyphPens.count {
            return placedGlyph(g, pen: shaped.glyphPens[index], originXPx: originXPx, shapeScale: pxScale,
                               atlas: atlas, placements: placements, index: index)
        }
        #endif
        return (originXPx + g.rect.x * pxScale, g)
    }
}

/// Where a text's decorations land (device px `x, y, w, h`), from their shaped rects (points from
/// the text's top-left): upright at its own size each rounds to whole device pixels at its
/// absolute place, against its line's baseline as its glyphs round it (`decorations.rs:101-104`,
/// `:133-134`, #935), and a glide moves it after; scaled, it scales with the text.
struct TextDecorationPlacement {
    let shaped: ShapedText
    /// The text's origin as drawn (points), its glide in.
    let textOrigin: SIMD2<Float>
    let scale: SIMD2<Float>
    let pxScale: Float
    let roundedBaselines: [Float]
    let glideOffPx: SIMD2<Float>

    var onGrid: Bool { abs(scale.x - 1.0) < 1e-5 && abs(scale.y - 1.0) < 1e-5 }

    /// Where the text lays out from (device px): its drawn origin less its glide.
    var restOriginPx: SIMD2<Float> { textOrigin * pxScale - glideOffPx }

    /// How far (device px) line `yPt`'s baseline moved when it rounded where it lands.
    func baselineMove(centreYPt: Float) -> Float {
        let n = min(roundedBaselines.count, shaped.lineBaselinesPx.count)
        guard n > 0, shaped.lineHeight > 0 else { return 0 }
        // Its line by the shaped line tops, so lines inline code grew (#983) find theirs too.
        let line = min(n - 1, shaped.lineIndex(atLocalY: centreYPt, lineCount: n))
        return roundedBaselines[line] - (restOriginPx.y + shaped.lineBaselinesPx[line])
    }

    private func scaled(_ r: SIMD4<Float>) -> SIMD4<Float> {
        SIMD4<Float>(
            (textOrigin.x + r.x * scale.x) * pxScale,
            (textOrigin.y + r.y * scale.y) * pxScale,
            r.z * scale.x * pxScale,
            r.w * scale.y * pxScale
        )
    }

    /// A box whose four edges round where they land (span backgrounds, pill chips).
    func edges(_ r: SIMD4<Float>) -> SIMD4<Float> {
        guard onGrid else { return scaled(r) }
        let o = restOriginPx
        let dy = baselineMove(centreYPt: r.y + r.w * 0.5)
        let l = (o.x + r.x * pxScale).rounded(), rr = (o.x + (r.x + r.z) * pxScale).rounded()
        let t = (o.y + r.y * pxScale + dy).rounded(), b = (o.y + (r.y + r.w) * pxScale + dy).rounded()
        return SIMD4<Float>(l + glideOffPx.x, t + glideOffPx.y, rr - l, b - t)
    }

    /// A box that keeps its size and rounds its top-left where it lands (icons, images).
    func origin(_ r: SIMD4<Float>) -> SIMD4<Float> {
        guard onGrid else { return scaled(r) }
        let o = restOriginPx
        let dy = baselineMove(centreYPt: r.y + r.w * 0.5)
        return SIMD4<Float>(
            (o.x + r.x * pxScale).rounded() + glideOffPx.x,
            (o.y + r.y * pxScale + dy).rounded() + glideOffPx.y,
            r.z * pxScale,
            r.w * pxScale
        )
    }

    /// A horizontal line (strikethrough): its ends and top round where they land, its thickness kept.
    func line(_ r: SIMD4<Float>) -> SIMD4<Float> {
        guard onGrid else { return scaled(r) }
        let o = restOriginPx
        let dy = baselineMove(centreYPt: r.y)
        let l = (o.x + r.x * pxScale).rounded(), rr = (o.x + (r.x + r.z) * pxScale).rounded()
        return SIMD4<Float>(l + glideOffPx.x, (o.y + r.y * pxScale + dy).rounded() + glideOffPx.y, rr - l, r.w * pxScale)
    }

    /// An underline: its edges from `underline_edges` (always, `decorations.rs:134`), its top
    /// rounded where it lands upright at its own size, its thickness kept.
    func underline(_ u: SIMD4<Float>, lineEndPt: Float?) -> SIMD4<Float> {
        var r = line(u)
        let k = scale.x * pxScale
        let ox = onGrid ? restOriginPx.x : textOrigin.x * pxScale
        let end = lineEndPt ?? (u.x + u.z)
        let (l, rr) = TextDecorations.underlineEdges(lineEndPx: end * k, originX: ox, startX: u.x * k, endX: (u.x + u.z) * k)
        let gx: Float = onGrid ? glideOffPx.x : 0
        r.x = l + gx
        r.z = rr - l
        return r
    }
}

extension PixelSnap.Parent {
    /// How far its exact resting top-left sits from where it rests snapped (device px), `rigid`
    /// as it was snapped with: where a text inside lays out from, at rest and through a glide
    /// alike (`pixel_snap::Parent::exact_off`, #935).
    public func exactOff(rigid: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(
            rest.exact[0] + rigid[0] - rest.at[0] - PixelSnap.roundHalfUp(rigid[0]),
            rest.exact[1] + rigid[1] - rest.at[1] - PixelSnap.roundHalfUp(rigid[1])
        )
    }
}
