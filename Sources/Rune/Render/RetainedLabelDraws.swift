import RuneMotion

/// A mask draw keeps its page-local UVs until every glyph page in this frame is known.
internal typealias GlyphUVFixup = (
    index: Int, normUV: SIMD4<Float>, texW: Float, texH: Float, page: UInt16, forceScaled: Bool
)

/// Fully captured label runs can move by whole device pixels without changing mask placement.
/// Shaping and hit geometry still run before this point. Retain the source buffers so changing
/// the glyphs or their exact resting pens invalidates a replay through copy-on-write.
internal struct RetainedLabelDraws {
    /// The clip and fade travel with the current frame. Keep only the
    /// mask draw's immutable fields and its page-local coordinates.
    /// Paired lanes avoid the trailing alignment padding of SIMD4.
    struct Draw {
        private var xy: SIMD2<Float>
        private let size: SIMD2<Float>
        private let uvStart: SIMD2<Float>
        private let uvEnd: SIMD2<Float>
        private let rg: SIMD2<Float>
        private let ba: SIMD2<Float>
        let gamma: Float
        let page: UInt16
        private let lcd: UInt16

        @inline(__always)
        init(instance: RenderInstance, page: UInt16) {
            self.init(rect: instance.rect, uv: instance.uv, fill: instance.fill, gamma: instance.params.w,
                      page: page, lcd: UInt16(exactly: instance.radii.x) ?? 0)
        }

        @inline(__always)
        init(rect: SIMD4<Float>, uv: SIMD4<Float>, fill: SIMD4<Float>, gamma: Float, page: UInt16, lcd: UInt16 = 0) {
            xy = SIMD2(rect.x, rect.y)
            size = SIMD2(rect.z, rect.w)
            uvStart = SIMD2(uv.x, uv.y)
            uvEnd = SIMD2(uv.z, uv.w)
            rg = SIMD2(fill.x, fill.y)
            ba = SIMD2(fill.z, fill.w)
            self.gamma = gamma
            self.page = page
            self.lcd = lcd
        }

        var rect: SIMD4<Float> { SIMD4(xy.x, xy.y, size.x, size.y) }

        mutating func setLocalOrigin(_ origin: SIMD2<Float>) { xy = origin }

        /// Texture page selection is resolved in the frame's UV fixup
        /// pass after all glyph and image draws have been assembled.
        @inline(__always)
        func materialize(rect: SIMD4<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> RenderInstance {
            RenderInstance(rect: rect, radii: SIMD4(Float(lcd), 0, 0, 0),
                           fill: SIMD4(rg.x, rg.y, ba.x, ba.y), border: .zero,
                           params: SIMD4(0, KIND_GLYPH, 0, gamma),
                           uv: SIMD4(uvStart.x, uvStart.y, uvEnd.x, uvEnd.y), clip: clip, fade: fade)
        }
    }

    /// Charge table entries and capacities because replacing a long label
    /// with a short one can leave unused storage in the reused buffer.
    static let slotBytes = MemoryLayout<(NodeId, RetainedLabelDraws)>.stride
    var bufferBytes: Int {
        Self.slotBytes + PaintKeep.bytes(draws) + pages.capacity * MemoryLayout<UInt16>.stride
    }

    struct Budget {
        private(set) var count = 0
        private(set) var bytes = 0
        private let maxCount: Int
        private let maxBytes: Int

        init(idle: Bool = false) {
            maxCount = idle ? ParagraphDraws.idleEntries : ParagraphDraws.maxEntries
            maxBytes = idle ? ParagraphDraws.idleBytes : ParagraphDraws.maxBytes
        }

        func admits(_ glyphs: Int) -> Bool {
            count < maxCount && glyphs <= (maxBytes - bytes) / MemoryLayout<Draw>.stride
        }

        mutating func keep(_ item: RetainedLabelDraws?, for node: NodeId, in kept: inout [NodeId: RetainedLabelDraws]) {
            guard let item, count < maxCount, item.bufferBytes <= maxBytes - bytes else { return }
            if let old = kept.updateValue(item, forKey: node) {
                bytes -= old.bufferBytes
            } else {
                count += 1
            }
            bytes += item.bufferBytes
        }
    }

    struct Source {
        private let glyphs: [PositionedGlyph]
        private let lineRanges: [Range<Int>]
        private let baselines: [Float]
        private let inkSpans: GlyphPaintSpans
        private let textEpoch: UInt64
        #if canImport(CoreText) && canImport(CoreGraphics)
        private let pens: [GlyphPen]
        private let placements: TextBoxGeometry.GlyphPlacements?
        #endif

        init(_ shape: ShapedText, spans: [TextSpan]?, textEpoch: UInt64 = 0) {
            self.textEpoch = textEpoch
            glyphs = shape.glyphs
            lineRanges = shape.lineGlyphRanges
            baselines = shape.lineBaselinesPx
            inkSpans = GlyphPaintSpans(spans)
            #if canImport(CoreText) && canImport(CoreGraphics)
            pens = shape.glyphPens
            placements = shape.glyphPlacements
            #endif
        }

        func matches(_ shape: ShapedText, spans: [TextSpan]?, textEpoch: UInt64 = 0) -> Bool {
            // Wrapping can change a later line's pen or baseline while
            // leaving the first baseline and the glyph storage intact.
            guard self.textEpoch == textEpoch, lineRanges == shape.lineGlyphRanges,
                  baselines == shape.lineBaselinesPx else { return false }
            #if canImport(CoreText) && canImport(CoreGraphics)
            guard placements === shape.glyphPlacements, sameStorage(pens, shape.glyphPens) else { return false }
            #endif
            guard inkSpans == GlyphPaintSpans(spans) else { return false }
            if sameStorage(glyphs, shape.glyphs) { return true }
            // Clamping and truncation can rebuild a byte-identical run.
            // Compare only ordinary atlas masks. Native paint dependencies
            // that aren't part of PositionedGlyph equality need identity.
            return glyphs == shape.glyphs && glyphs.allSatisfy(\.canPackForReplay)
                && shape.glyphs.allSatisfy(\.canPackForReplay)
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
    /// The last clip that omitted glyphs. Reclip a full run against each
    /// new viewport. A partial band must wait for fresh glyphs when it moves.
    var clippedTo: SIMD4<Float>? = nil
    var containsAllGlyphs = false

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
            #if os(Linux) || os(Windows) || os(Android)
            if let line = shaped.desktopRestingText?.qualityLine(at: li) {
                // The visible ink may extend left of a non-negative pen.
                // Only crossing the pen's zero changes its tie rounding.
                if let offset = line.sourceByteOffset, let cell = line.native.cells[offset] {
                    minX = min(minX, line.native.runOriginPx(for: cell, originX: line.originX))
                } else {
                    for cell in line.native.cells.values {
                        minX = min(minX, line.native.runOriginPx(for: cell, originX: line.originX))
                    }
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
        atlas: GlyphAtlas, textEpoch: UInt64 = 0, tk: Float = 1.0, raster: Float = 1.0,
        into instances: inout [RenderInstance], marks: inout [UInt32], fixups: inout [GlyphUVFixup]
    ) -> Bool {
        guard complete,
              self.ink == ink, self.opacity == opacity, self.baseline == baseline, self.scale == scale, self.smoothing == smoothing, self.srgb == srgb,
              source.matches(shaped, spans: spans, textEpoch: textEpoch) else { return false }
        if !containsAllGlyphs, let clippedTo, clippedTo != visible || self.origin != origin { return false }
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
              atlas.retainPages(pages, since: resets, glyphs: shaped.glyphs) else { return false }
        let dx = delta.x
        let dy = delta.y
        let allIn = bounds.x + dx >= visible.x && bounds.y + dy >= visible.y
            && bounds.z + dx <= visible.z && bounds.w + dy <= visible.w
        if allIn {
            for draw in draws {
                var rect = draw.rect
                if dx != 0 { rect.x += dx }
                if dy != 0 { rect.y += dy }
                let glyph = draw.materialize(rect: rect, clip: clip, fade: fade)
                fixups.append((instances.count, glyph.uv, glyph.rect.z, glyph.rect.w, draw.page, false))
                instances.append(glyph)
                marks.append(0)
            }
            return true
        }
        for draw in draws {
            let x0 = draw.rect.x + dx
            let y0 = draw.rect.y + dy
            let x1 = x0 + draw.rect.z
            let y1 = y0 + draw.rect.w
            if y1 < visible.y || y0 > visible.w || x1 < visible.x || x0 > visible.z {
                continue
            }
            var rect = draw.rect
            if dx != 0 { rect.x = x0 }
            if dy != 0 { rect.y = y0 }
            let glyph = draw.materialize(rect: rect, clip: clip, fade: fade)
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
                    let y0 = draw.rect.y
                    let y1 = y0 + draw.rect.w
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
