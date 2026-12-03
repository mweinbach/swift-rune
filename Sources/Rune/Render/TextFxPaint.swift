import Foundation
import RuneRef

// MARK: - Text gradient + glyph effect paint (upstream 3d3438bcd, 49a215ed3)
//
// `runtime/paint/content/text/gradient.rs` (per-glyph linear gradient shading + bounded RGBA cache)
// and `runtime/paint/content/text/effects.rs` (shadow and stroke passes behind glyph fills).

/// Maximum cached gradient-shaded glyph RGBA entries per runtime (`MAX_GRADIENT_GLYPH_ENTRIES`).
internal let maxGradientGlyphEntries: Int = 1024
/// Maximum cached RGBA pixel bytes across gradient-shaded glyphs, 8 MiB (`MAX_GRADIENT_GLYPH_BYTES`).
internal let maxGradientGlyphBytes: Int = 8 * 1024 * 1024
/// Unused frames before an idle gradient glyph entry is pruned (`IDLE_PRUNE_FRAMES`).
private let textFxIdlePruneFrames: UInt64 = 64

/// One draw produced by the text-effect painters, appended by the label painter with its fixup.
internal struct TextFxDraw {
    var instance: RenderInstance
    /// Glyph atlas page for `KIND_GLYPH` effect masks (normalized `instance.uv`).
    var glyphPage: UInt16?
    /// Image atlas texel edges and pixel size for `KIND_IMAGE` gradient glyphs.
    var imageEdges: SIMD4<Float>?
    var imageSize: SIMD2<Float> = .zero
}

/// A glyph coverage mask copied out of the alpha atlas (`Atlas::copy_glyph_mask`).
internal struct TextFxGlyphMask {
    var bytes: [UInt8]
    var width: Int
    var height: Int
    var page: UInt16
    var origin: SIMD2<Int>
}

/// Precomputed per-text linear gradient evaluator in device-pixel space (`LinearSampler`).
internal struct TextGradientSampler {
    var stops: [(Float, SIMD4<Float>)]
    var gradHash: UInt64
    var boxX: Float, boxY: Float, boxW: Float, boxH: Float
    var cx: Float, cy: Float, gx: Float, gy: Float
    var srgb: Bool

    /// A sampler over `box` (`[x, y, w, h]` in the same space as glyph rects), `nil` when empty.
    init?(_ grad: TextGradient, box: SIMD4<Float>, srgb: Bool) {
        guard !grad.isEmpty else { return nil }
        stops = grad.stops.prefix(maxGradientStops).map { ($0.position, srgb ? $0.color.premulSRGB(1) : $0.color.premul(1)) }
        gradHash = grad.stableHash
        boxW = max(box.z, 1)
        boxH = max(box.w, 1)
        boxX = box.x
        boxY = box.y
        let (dx, dy) = (sin(grad.angle), -cos(grad.angle))
        let span = max(abs(dx) * boxW + abs(dy) * boxH, 1e-3)
        cx = boxW * 0.5
        cy = boxH * 0.5
        gx = dx / span
        gy = dy / span
        self.srgb = srgb
    }

    @inline(__always)
    func sampleT(_ tIn: Float) -> SIMD4<Float> {
        let t = min(max(tIn, 0), 1)
        if t <= stops[0].0 { return stops[0].1 }
        for i in 0..<(stops.count - 1) {
            let (t0, a) = stops[i]
            let (t1, b) = stops[i + 1]
            if t <= t1 {
                if t1 <= t0 + 1e-6 { return b }
                let u = min(max((t - t0) / (t1 - t0), 0), 1)
                return a + (b - a) * u
            }
        }
        return stops[stops.count - 1].1
    }

    @inline(__always)
    func sampleRel(_ relX: Float, _ relY: Float) -> SIMD4<Float> {
        sampleT(0.5 + (relX - cx) * gx + (relY - cy) * gy)
    }

    /// Straight sRGB RGBA for a glyph coverage mask whose top-left sits at `(relX, relY)` inside
    /// the gradient box (`shade_glyph_rgba`).
    func shadeGlyphRGBA(_ mask: [UInt8], width w: Int, height h: Int, relX: Float, relY: Float, gamma: Float) -> [UInt8] {
        var lut = [Float](repeating: 0, count: 256)
        let linear = abs(gamma - 1) < 1e-5
        for v in 0..<256 { lut[v] = linear ? Float(v) / 255 : pow(Float(v) / 255, gamma) }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        for ly in 0..<h {
            let py = relY + Float(ly) + 0.5
            let tY = 0.5 + (py - cy) * gy
            let row = ly * w
            for lx in 0..<w {
                let m = mask[row + lx]
                if m == 0 { continue }
                let cov = lut[Int(m)]
                let px = relX + Float(lx) + 0.5
                let pm = sampleT(tY + (px - cx) * gx)
                let pa = pm.w
                let a = min(max(pa * cov, 0), 1)
                if a <= 0 || pa <= 1e-6 { continue }
                let inv = 1 / pa
                var r = min(max(pm.x * inv, 0), 1)
                var g = min(max(pm.y * inv, 0), 1)
                var b = min(max(pm.z * inv, 0), 1)
                if !srgb {
                    r = RefShader.linearToSRGB(r)
                    g = RefShader.linearToSRGB(g)
                    b = RefShader.linearToSRGB(b)
                }
                let dst = (row + lx) * 4
                rgba[dst] = UInt8((r * 255).rounded())
                rgba[dst + 1] = UInt8((g * 255).rounded())
                rgba[dst + 2] = UInt8((b * 255).rounded())
                rgba[dst + 3] = UInt8((a * 255).rounded())
            }
        }
        return rgba
    }
}

/// Bounded per-runtime cache of gradient-shaded glyph RGBA buffers (`GradientGlyphCache`).
internal final class GradientGlyphCache: @unchecked Sendable {
    struct Key: Hashable {
        var atlasClock: UInt64
        var page: UInt16
        var ux: Int32, uy: Int32
        var w: UInt16, h: UInt16
        var srgb: Bool
        var relXQ: Int32, relYQ: Int32
        var boxWQ: UInt32, boxHQ: UInt32
        var gradHash: UInt64
        var gammaBits: UInt32
    }

    private struct Entry {
        var pixels: RGBA8Atlas
        var bytes: Int
        var lastFrame: UInt64
    }

    private var entries: [Key: Entry] = [:]
    private(set) var bytes: Int = 0
    private var frame: UInt64 = 0
    private var lastAtlasClock: UInt64 = 0
    private var maxEntries = maxGradientGlyphEntries
    private var maxBytes = maxGradientGlyphBytes

    var count: Int { entries.count }

    func beginFrame() { frame &+= 1 }

    /// Drops every cached shaded glyph image (`clear`).
    func clear() {
        entries = [:]
        bytes = 0
    }

    /// Prunes entries idle for more than 64 frames (`rest`).
    func rest() {
        guard !entries.isEmpty else { return }
        let cutoff = frame > textFxIdlePruneFrames ? frame - textFxIdlePruneFrames : 0
        for (key, e) in entries where e.lastFrame < cutoff {
            bytes -= e.bytes
            entries.removeValue(forKey: key)
        }
        bytes = max(0, bytes)
    }

    /// Test hook: shrinks the limits and evicts to fit (`set_limits`).
    func setLimits(_ entries: Int, _ bytes: Int) {
        maxEntries = entries
        maxBytes = bytes
        evictToFit(0)
    }

    private func evictToFit(_ incoming: Int) {
        while (entries.count > maxEntries || (incoming > 0 && entries.count >= maxEntries)
               || bytes + incoming > maxBytes) && !entries.isEmpty {
            guard let oldest = entries.min(by: { $0.value.lastFrame < $1.value.lastFrame })?.key else { break }
            if let removed = entries.removeValue(forKey: oldest) { bytes = max(0, bytes - removed.bytes) }
        }
    }

    func getOrShade(_ key: Key, shade: () -> RGBA8Atlas?) -> RGBA8Atlas? {
        if lastAtlasClock != key.atlasClock {
            entries.removeAll()
            bytes = 0
            lastAtlasClock = key.atlasClock
        }
        if var hit = entries[key] {
            hit.lastFrame = frame
            entries[key] = hit
            return hit.pixels
        }
        guard let pixels = shade() else { return nil }
        let size = pixels.texels.count
        if maxEntries > 0, size <= maxBytes {
            evictToFit(size)
            if entries.count < maxEntries, bytes + size <= maxBytes {
                bytes += size
                entries[key] = Entry(pixels: pixels, bytes: size, lastFrame: frame)
            }
        }
        return pixels
    }
}

/// Per-runtime text effect state: the gradient glyph cache and placed stroke / shadow masks
/// (`PaintState::gradient_glyphs` + the effect entries of the alpha atlas map).
internal final class TextFxPaintState: @unchecked Sendable {
    struct EffectKey: Hashable {
        var page: UInt16
        var x: Int32, y: Int32
        var w: UInt16, h: UInt16
        var pageGen: UInt64
        var tag: UInt8
        var bits: UInt32
    }

    let gradientGlyphs = GradientGlyphCache()
    private var effects: [EffectKey: (entry: GlyphAtlas.Entry, pad: SIMD2<Int>)?] = [:]
    private var effectResets: UInt64 = 0
    /// Effect masks rasterized so far (`Atlas::rasterized` for effect entries).
    private(set) var effectsRasterized: Int = 0
    private var frames: UInt64 = 0
    /// Atlas page bytes copied during this frame (`page_data` scratch).
    private var pageScratch: [UInt16: [UInt8]] = [:]

    func beginFrame() {
        frames &+= 1
        gradientGlyphs.beginFrame()
        pageScratch.removeAll(keepingCapacity: true)
        if frames % textFxIdlePruneFrames == 0 { gradientGlyphs.rest() }
    }

    /// Copies `glyph`'s grayscale coverage mask out of its alpha atlas page (`copy_glyph_mask`).
    func glyphMask(_ glyph: PositionedGlyph, atlas: GlyphAtlas) -> TextFxGlyphMask? {
        if glyph.colorGlyphIndex != nil { return nil }
        let pageW = Int(atlas.pagePixelSize.x), pageH = Int(atlas.pagePixelSize.y)
        guard pageW > 0, pageH > 0 else { return nil }
        let ux = Int((glyph.uv.x * Float(pageW)).rounded()), uy = Int((glyph.uv.y * Float(pageH)).rounded())
        let w = Int(((glyph.uv.z - glyph.uv.x) * Float(pageW)).rounded())
        let h = Int(((glyph.uv.w - glyph.uv.y) * Float(pageH)).rounded())
        guard ux >= 0, uy >= 0, w > 0, h > 0, ux + w <= pageW else { return nil }
        let data: [UInt8]
        if let cached = pageScratch[glyph.atlasPage] {
            data = cached
        } else {
            guard let page = atlas.pageData(Int(glyph.atlasPage)) else { return nil }
            pageScratch[glyph.atlasPage] = page
            data = page
        }
        guard (uy + h) * pageW <= data.count else { return nil }
        var out = [UInt8](repeating: 0, count: w * h)
        var any = false
        data.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for row in 0..<h {
                    let s = (uy + row) * pageW + ux, d = row * w
                    for x in 0..<w {
                        let v = src[s + x]
                        dst[d + x] = v
                        if v != 0 { any = true }
                    }
                }
            }
        }
        return any ? TextFxGlyphMask(bytes: out, width: w, height: h, page: glyph.atlasPage, origin: SIMD2(ux, uy)) : nil
    }

    /// The placed stroke or shadow mask for `mask` (`push_effect_glyph`), rasterized once per
    /// atlas generation.
    func effectMask(_ effect: GlyphEffect, for mask: TextFxGlyphMask, atlas: GlyphAtlas) -> (entry: GlyphAtlas.Entry, pad: SIMD2<Int>)? {
        let resets = UInt64(atlas.resets)
        if resets != effectResets {
            effects.removeAll()
            effectResets = resets
        }
        let (tag, bits) = effect.keyBits
        let key = EffectKey(page: mask.page, x: Int32(mask.origin.x), y: Int32(mask.origin.y),
                            w: UInt16(clamping: mask.width), h: UInt16(clamping: mask.height),
                            pageGen: atlas.pageGen(mask.page), tag: tag, bits: bits)
        if let cached = effects[key] {
            if let placed = cached { atlas.touch(page: placed.entry.page, texels: UInt32(placed.entry.pixelSize.x * placed.entry.pixelSize.y)) }
            return cached
        }
        guard let raster = GlyphEffects.mask(effect, source: mask.bytes, width: mask.width, height: mask.height),
              let entry = atlas.placeMask(width: raster.width, height: raster.height, bitmap: raster.data) else {
            effects[key] = .some(nil)
            return nil
        }
        effectsRasterized += 1
        let placed = (entry: entry, pad: SIMD2(raster.padLeft, raster.padTop))
        // Placing may evict pages; key by the source page's generation after placement too.
        effects[key] = placed
        return placed
    }

    /// Emits one shadow or stroke pass for `glyphs` (`emit_effect_pass`): each glyph's effect mask
    /// tinted `color` (premultiplied) with linear coverage, offset by `offset` device pixels.
    func effectPass(_ effect: GlyphEffect, glyphs: [(glyph: PositionedGlyph, rect: SIMD4<Float>, alpha: Float)],
                    offset: SIMD2<Float>, color: SIMD4<Float>, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
                    atlas: GlyphAtlas, into draws: inout [TextFxDraw]) {
        for g in glyphs {
            guard g.alpha > 0, let mask = glyphMask(g.glyph, atlas: atlas),
                  let placed = effectMask(effect, for: mask, atlas: atlas) else { continue }
            let sx = g.rect.z / Float(mask.width), sy = g.rect.w / Float(mask.height)
            let rect = SIMD4<Float>(g.rect.x - Float(placed.pad.x) * sx + offset.x,
                                    g.rect.y - Float(placed.pad.y) * sy + offset.y,
                                    Float(placed.entry.pixelSize.x) * sx,
                                    Float(placed.entry.pixelSize.y) * sy)
            if rect.y > clip.w || rect.y + rect.w < clip.y || rect.x > clip.z || rect.x + rect.z < clip.x { continue }
            draws.append(TextFxDraw(
                instance: RenderInstance(rect: rect, radii: .zero, fill: color * g.alpha, border: .zero,
                                         params: SIMD4(0, KIND_GLYPH, 0, 1), uv: placed.entry.uv, clip: clip, fade: fade),
                glyphPage: placed.entry.page))
        }
    }
}

extension Runtime {
    /// Shades `glyph` with `sampler` (reusing the gradient glyph cache across frames) and returns a
    /// `KIND_IMAGE` draw carrying `alpha` (element opacity × reveal fade) (`emit_gradient_glyph`).
    internal func textGradientGlyph(_ glyph: PositionedGlyph, rect: SIMD4<Float>, sampler: TextGradientSampler,
                                    alpha: Float, gamma: (SIMD4<Float>) -> Float,
                                    clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> TextFxDraw? {
        guard alpha > 0, rect.z > 0, rect.w > 0 else { return nil }
        let atlas = textSystem.glyphAtlas
        let relX = rect.x - sampler.boxX, relY = rect.y - sampler.boxY
        let centerFill = sampler.sampleRel(relX + rect.z * 0.5, relY + rect.w * 0.5)
        let g = gamma(centerFill)
        let pageW = Float(atlas.pagePixelSize.x), pageH = Float(atlas.pagePixelSize.y)
        @inline(__always) func quant(_ v: Float) -> Int32 { Int32(clamping: Int((v * 16).rounded())) }
        let key = GradientGlyphCache.Key(
            atlasClock: UInt64(atlas.resets) &* 0x1_0000 &+ atlas.pageGen(glyph.atlasPage),
            page: glyph.atlasPage,
            ux: Int32((glyph.uv.x * pageW).rounded()), uy: Int32((glyph.uv.y * pageH).rounded()),
            w: UInt16(clamping: Int(rect.z.rounded())), h: UInt16(clamping: Int(rect.w.rounded())),
            srgb: sampler.srgb, relXQ: quant(relX), relYQ: quant(relY),
            boxWQ: UInt32(max((sampler.boxW * 16).rounded(), 1)), boxHQ: UInt32(max((sampler.boxH * 16).rounded(), 1)),
            gradHash: sampler.gradHash, gammaBits: g.bitPattern)
        let fx = textFx
        guard let pixels = fx.gradientGlyphs.getOrShade(key, shade: {
            guard let mask = fx.glyphMask(glyph, atlas: atlas) else { return nil }
            // Shade in device space: one mask texel spans `rect.z / mask.width` device pixels.
            let rgba = sampler.shadeGlyphRGBA(mask.bytes, width: mask.width, height: mask.height,
                                              relX: relX, relY: relY, gamma: g)
            return RGBA8Atlas(width: mask.width, height: mask.height, texels: rgba)
        }) else { return nil }
        let region = imagePacker.insert(pixels)
        return TextFxDraw(
            instance: RenderInstance(rect: rect, radii: .zero, fill: SIMD4(repeating: alpha), border: .zero,
                                     params: SIMD4(Float(region.page), KIND_IMAGE, 0, 1), uv: region.edges, clip: clip, fade: fade),
            imageEdges: region.edges, imageSize: SIMD2(Float(pixels.width), Float(pixels.height)))
    }

    /// Shadow passes (authored order, furthest behind first) then the stroke pass for one text's
    /// glyphs (`paint_text_effects`). `pxPerPt` converts authored points to device pixels; each
    /// glyph's `alpha` carries the element opacity and reveal fade.
    internal func textEffectDraws(stroke: TextStroke?, shadows: [TextShadow],
                                  glyphs: [(glyph: PositionedGlyph, rect: SIMD4<Float>, alpha: Float)],
                                  pxPerPt: Float, srgb: Bool,
                                  clip: SIMD4<Float>, fade: SIMD4<UInt32>) -> [TextFxDraw] {
        let atlas = textSystem.glyphAtlas
        let visibleStroke = stroke.flatMap { $0.width > 0 && $0.color.a > 0 ? $0 : nil }
        let strokePx = (visibleStroke?.width ?? 0) * pxPerPt
        var draws: [TextFxDraw] = []
        for sh in shadows where sh.color.a > 0 {
            textFx.effectPass(.shadow(strokePx: strokePx, blurPx: sh.blur * pxPerPt), glyphs: glyphs,
                              offset: SIMD2(sh.x * pxPerPt, sh.y * pxPerPt),
                              color: srgb ? sh.color.premulSRGB(1) : sh.color.premul(1),
                              clip: clip, fade: fade, atlas: atlas, into: &draws)
        }
        if let st = visibleStroke {
            textFx.effectPass(.stroke(widthPx: strokePx), glyphs: glyphs, offset: .zero,
                              color: srgb ? st.color.premulSRGB(1) : st.color.premul(1),
                              clip: clip, fade: fade, atlas: atlas, into: &draws)
        }
        return draws
    }
}
