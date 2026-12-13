import Foundation
#if os(Windows) && canImport(CRuneDesktopText)
import CRuneDesktopText
#endif

/// Paint-only overrides applied after retrieving the canonical shape. Geometry
/// and native face caches stay shared between fill, stroke and shadow passes.
internal struct GlyphEmission: Sendable {
    var element: Color?
    var inks: TextSpanInkMap?
    var effect: GlyphEffect?
    var effects: GlyphEffectEmitter?
    var active: Bool { element != nil || effect != nil }

    func place(_ input: ShapedText, using system: TextSystem) -> ShapedText {
        guard !input.glyphs.isEmpty else { return input }
        var output = input
        if let element, let inks {
            output = input.applyingSpanInks(nil, using: inks)
            for i in output.glyphs.indices where output.glyphs[i].color == nil {
                output.glyphs[i].color = element
            }
            GlyphAtlas.withBaseInk(element, mode: system.smoothing, system: system) {
                output.applyScopedGlyphMasks(in: system.glyphAtlas)
            }
            #if os(Windows) || (os(WASI) && canImport(CRuneDesktopText))
            // Direct calls return final quads. Resolve the luminance bucket
            // once, then remove the original tile's deferred gamma selector.
            for i in output.glyphs.indices {
                let g = output.glyphs[i]
                guard let ink = g.color else { continue }
                let result = system.glyphMask(for: g, ink: SIMD4(ink.r, ink.g, ink.b, ink.a), encoded: false)
                output.glyphs[i].uv = result.uv
                output.glyphs[i].atlasPage = result.page
                #if os(Windows)
                output.glyphs[i].windowsMask = nil
                #else
                output.glyphs[i].browserMask = nil
                #endif
            }
            #endif
        }
        if let effect, let effects {
            effects.place(effect, glyphs: &output.glyphs, in: system.glyphAtlas)
        }
        return output
    }
}

internal final class GlyphEffectEmitter: @unchecked Sendable {
    private let lock = NSLock()
    private var cache = TextFxPaintState()
    func trim() { lock.withLock { cache = TextFxPaintState() } }

    func place(_ effect: GlyphEffect, glyphs: inout [PositionedGlyph], in atlas: GlyphAtlas) {
        lock.withLock {
            for index in glyphs.indices {
                let source = glyphs[index]
                guard let placed = cache.effectMask(effect, for: source, atlas: atlas) else { continue }
                let sx = source.rect.z / Float(placed.source.x), sy = source.rect.w / Float(placed.source.y)
                let box = SIMD4(source.rect.x - Float(placed.pad.x) * sx,
                                source.rect.y - Float(placed.pad.y) * sy,
                                Float(placed.entry.pixelSize.x) * sx, Float(placed.entry.pixelSize.y) * sy)
                glyphs[index] = PositionedGlyph(rect: box, uv: placed.entry.uv, color: source.color,
                                                atlasPage: placed.entry.page, utf8Offset: source.utf8Offset)
            }
        }
    }
}

extension TextSystem {
    /// Set the element and span colors for subsequent direct glyph placements.
    /// Pass nil to restore the colors attached to each shaped run.
    public func setGlyphInks(_ element: Color?, spans: [TextSpan] = []) {
        let map = element == nil ? nil : TextSpanInkMap(spans)
        updateGlyphEmission { $0.element = element; $0.inks = map }
    }

    public func setGlyphInks(_ element: Color, _ spans: [TextSpan]) { setGlyphInks(element, spans: spans) }

    /// Set colors by UTF-8 byte offset without building text or layout spans.
    /// Disjoint runs keep the caller's storage. For overlapping ranges the
    /// last declared color wins, just like the element color-span builder.
    public func setGlyphColorInks(_ element: Color, _ spans: [ColorSpan]) {
        var end = 0
        let disjoint = spans.allSatisfy { span in
            guard span.start >= end, span.start < span.end else { return false }
            end = span.end
            return true
        }
        let inks = TextSpanInkMap.compact(disjoint ? spans : flattenColorSpans(spans))
        updateGlyphEmission { $0.element = element; $0.inks = inks }
    }

    public func setGlyphColorInks(_ element: Color, spans: [ColorSpan]) {
        setGlyphColorInks(element, spans)
    }

    /// Apply a stroke or shadow to subsequent direct placements. Passing nil
    /// resumes normal fill placement without invalidating shaped geometry.
    public func setGlyphEffect(_ effect: GlyphEffect?) {
        updateGlyphEmission { state in
            if effect != nil && state.effects == nil { state.effects = GlyphEffectEmitter() }
            state.effect = effect
        }
    }

    /// Cache fingerprint of the current placement context. Layout, position
    /// and inks belong to the caller's key. A changed key retires only quads.
    public func emitKey(glidePx: Vec2 = .zero) -> UInt64 {
        emitKey(glidePx: glidePx, globalOnly: false)
    }

    /// Pair with per-page generations for retained draws whose glyph pages are known.
    public func emitKeyGlobal(glidePx: Vec2 = .zero) -> UInt64 {
        emitKey(glidePx: glidePx, globalOnly: true)
    }

    private func emitKey(glidePx: Vec2, globalOnly: Bool) -> UInt64 {
        var hash = Hasher()
        let epochs = glyphAtlas.emissionEpochs(globalOnly: globalOnly)
        hash.combine(epochs.pages)
        hash.combine(epochs.colors)
        hash.combine(textEpoch)
        hash.combine(smoothing)
        hash.combine(cachedEmissionPipeline)
        hash.combine(displayContext)
        hash.combine(subpixelOrder())
        hash.combine(outlineGliding)
        hash.combine(glidePx.x.bitPattern)
        hash.combine(glidePx.y.bitPattern)
        if let effect = glyphEmission?.effect {
            let bits = effect.keyBits
            hash.combine(bits.0)
            hash.combine(bits.1)
        }
        return UInt64(truncatingIfNeeded: hash.finalize())
    }

    /// The effective renderer and panel can change between two frames.
    public func hasPendingSmoothingChange() -> Bool {
        fontSmoothing().isLCD && frameSmoothing() != smoothing
    }

    public func directWrite() -> Bool {
        #if os(Windows) && canImport(CRuneDesktopText)
        return (smoothing == .directWrite || smoothing == .clearType) && rune_windows_direct_write_available() != 0
        #else
        return false
        #endif
    }

    public func touchQuad(_ page: UInt16, texels: UInt32) { glyphAtlas.touch(page: page, texels: texels) }
    public func touchQuad(_ page: UInt16, _ texels: UInt32) { touchQuad(page, texels: texels) }

    /// Y displacement in device pixels by (texel X, texel Y, page) float bits.
    public func glyphShifts() -> [SIMD3<UInt32>: Float] { glyphAtlas.glyphShifts() }
}
