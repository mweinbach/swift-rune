import Foundation
#if os(Android)
import Android
#endif

// MARK: - Glyph outline strokes and drop shadows (upstream 49a215ed3)
//
// `El::text_stroke` / `El::text_shadow` (rune `el/text.rs`, `el/text_spec.rs`) and the per-glyph
// stroke / shadow masks of `rune-text/src/raster/effects.rs`.
//
// Upstream strokes each glyph's vector outline with tiny-skia's stroker (round joins, centred width
// `2 × width_px`) and unions it with the fill. That union is the Minkowski sum of the glyph with a
// disc of radius `width_px`, so the Swift port dilates the glyph's anti-aliased coverage mask by a
// disc instead: identical geometry with round joins, and it works for every raster backend
// (CoreText, DirectWrite, FreeType/Pango, browser masks, colour glyph alpha) without per-backend
// outline extraction. Shadows reuse the same silhouette and the exact separable Gaussian of
// `blur_alpha`.

/// Maximum authored glyph stroke width in points (`MAX_TEXT_STROKE_WIDTH`, `El::text_stroke`).
public let maxTextStrokeWidth: Float = 16.0
/// Maximum authored glyph shadow blur radius in points (`MAX_TEXT_SHADOW_BLUR`, `El::text_shadow`).
public let maxTextShadowBlur: Float = 32.0

/// A glyph outline stroke drawn behind the text fill (``El/textStroke(_:_:)``, `rune::TextStroke`).
///
/// `width` is the outer outline thickness in points (clamped to `0.0...16.0`).
public struct TextStroke: Sendable, Hashable {
    public var width: Float
    public var color: Color

    public init(width: Float, color: Color) {
        self.width = width
        self.color = color
    }

    public init(_ width: Float, _ color: Color) {
        self.init(width: width, color: color)
    }
}

/// A CSS-style drop shadow drawn behind text glyphs (``El/textShadow(_:_:_:_:)``, `rune::TextShadow`).
///
/// `x` and `y` are the shadow offset in points (positive right/down). `blur` is the CSS
/// `text-shadow` blur radius in points (`blur = 2σ`, clamped to `0.0...32.0`; `0` draws a crisp
/// hard drop shadow).
public struct TextShadow: Sendable, Hashable {
    public var x: Float
    public var y: Float
    /// Twice the Gaussian's standard deviation, in points (CSS blur radius).
    public var blur: Float
    public var color: Color

    public init(x: Float = 0, y: Float = 0, blur: Float = 0, color: Color = .transparent) {
        self.x = x
        self.y = y
        self.blur = blur
        self.color = color
    }

    public init(_ x: Float, _ y: Float, _ blur: Float, _ color: Color) {
        self.init(x: x, y: y, blur: blur, color: color)
    }
}

/// Per-glyph mask effect (`rune_text::GlyphEffect`, `raster/effects.rs`).
public enum GlyphEffect: Sendable, Hashable {
    /// Stroked glyph outline expanding `widthPx` device pixels outward from the contour (round
    /// joins and caps) so drawing it behind the fill yields a crisp `widthPx` outline with no
    /// interior seam.
    case stroke(widthPx: Float)
    /// Glyph silhouette (unioned with `strokePx` when positive), optionally blurred by CSS blur
    /// radius `blurPx` (`sigma = blurPx * 0.5`).
    case shadow(strokePx: Float, blurPx: Float)

    /// Glyph key tag for a stroked outline mask (`STROKE_KEY`).
    public static let strokeKey: UInt8 = 0x20
    /// Glyph key tag for a drop-shadow mask (`SHADOW_KEY`).
    public static let shadowKey: UInt8 = 0x21
    /// Maximum single-glyph mask dimension (px) rasterized for a stroke or blurred shadow
    /// (`MAX_EFFECT_DIM`).
    public static let maxEffectDim: Int = 1024
    /// Maximum Gaussian blur standard deviation in device pixels (`MAX_SIGMA_PX`).
    public static let maxSigmaPx: Float = 32.0

    /// `(tag, packed quantized radii)` atlas cache key (`GlyphEffect::key_bits`).
    public var keyBits: (UInt8, UInt32) {
        switch self {
        case let .stroke(widthPx):
            return (Self.strokeKey, UInt32(Self.quantizePx(widthPx)) << 16)
        case let .shadow(strokePx, blurPx):
            let s = UInt32(Self.quantizePx(strokePx))
            let b = UInt32(Self.quantizePx(blurPx))
            return (Self.shadowKey, (s << 16) | b)
        }
    }

    /// Whether this is a soft shadow (`blur_px >= 2`), which upstream places on whole pixels.
    public var isSoftBlur: Bool {
        if case let .shadow(_, blurPx) = self { return blurPx >= 2.0 }
        return false
    }

    /// Quantizes a non-negative device-pixel radius/width to 1/16 px steps (`quantize_px`).
    public static func quantizePx(_ px: Float) -> UInt16 {
        guard px.isFinite, px > 0 else { return 0 }
        return UInt16(min(max((px * 16).rounded(), 1), 65535))
    }

    /// The silhouette dilation radius in device pixels (stroke width, or the shadow's stroke).
    var dilationPx: Float {
        switch self {
        case let .stroke(widthPx): return max(0, widthPx)
        case let .shadow(strokePx, _): return max(0, strokePx)
        }
    }

    /// Gaussian standard deviation in device pixels (`0` for strokes and hard shadows).
    var sigmaPx: Float {
        if case let .shadow(_, blurPx) = self, blurPx.isFinite, blurPx > 0 { return min(blurPx * 0.5, Self.maxSigmaPx) }
        return 0
    }
}

/// A grayscale glyph-effect coverage mask placed relative to its source glyph mask.
public struct GlyphEffectMask: Sendable, Equatable {
    /// Row-major coverage, `width × height` bytes.
    public var data: [UInt8]
    public var width: Int
    public var height: Int
    /// Pixels added to the left / top of the source mask (the effect's outward pad).
    public var padLeft: Int
    public var padTop: Int
}

public enum GlyphEffects {
    /// Separable 1D Gaussian blur of a `w × h` alpha mask by standard deviation `sigma` (device px),
    /// expanding the mask by `radius = ceil(3 * sigma)` on every side. Returns `(data, bw, bh, rad)`
    /// (`raster::effects::blur_alpha`).
    public static func blurAlpha(_ src: [UInt8], width w: Int, height h: Int, sigma inSigma: Float)
        -> (data: [UInt8], width: Int, height: Int, radius: Int)?
    {
        let sigma = min(inSigma, GlyphEffect.maxSigmaPx)
        guard sigma.isFinite, sigma > 0, w > 0, h > 0, src.count >= w * h else { return nil }
        let rad = Int(max((3 * sigma).rounded(.up), 1))
        let bw = w + 2 * rad, bh = h + 2 * rad
        guard bw <= GlyphEffect.maxEffectDim, bh <= GlyphEffect.maxEffectDim,
              bw + 2 <= GlyphAtlas.atlasSize, bh + 2 <= GlyphAtlas.atlasSize else { return nil }
        let r = rad
        let invTwoS2 = -0.5 / (sigma * sigma)
        var kernel = [Float](repeating: 0, count: r + 1)
        var sum: Float = 1
        kernel[0] = 1
        if r >= 1 {
            for i in 1...r {
                let g = exp(Float(i * i) * invTwoS2)
                kernel[i] = g
                sum += 2 * g
            }
        }
        let invSum = 1 / sum
        for k in kernel.indices { kernel[k] *= invSum }

        // Horizontal pass: `src` (w × h) -> `tmp` (bw × h), offset by `r` in x.
        var tmp = [Float](repeating: 0, count: bw * h)
        src.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let srow = y * w, drow = y * bw
                    for bx in 0..<bw {
                        let sx = bx - r
                        var acc: Float = (sx >= 0 && sx < w) ? Float(s[srow + sx]) * kernel[0] : 0
                        let lo = max(sx - r, 0)
                        let hi = max(min(sx + r + 1, w), 0)
                        if lo < hi {
                            for x in lo..<hi where x != sx {
                                acc += Float(s[srow + x]) * kernel[abs(x - sx)]
                            }
                        }
                        t[drow + bx] = acc
                    }
                }
            }
        }

        // Vertical pass: `tmp` (bw × h) -> `dst` (bw × bh), offset by `r` in y.
        var dst = [UInt8](repeating: 0, count: bw * bh)
        var accum = [Float](repeating: 0, count: bw)
        tmp.withUnsafeBufferPointer { t in
            dst.withUnsafeMutableBufferPointer { d in
                for by in 0..<bh {
                    let sy = by - r
                    let lo = max(sy - r, 0)
                    let hi = max(min(sy + r + 1, h), 0)
                    if lo >= hi { continue }
                    for i in 0..<bw { accum[i] = 0 }
                    for y in lo..<hi {
                        let k = kernel[abs(y - sy)]
                        let srow = y * bw
                        for i in 0..<bw { accum[i] += t[srow + i] * k }
                    }
                    let orow = by * bw
                    for i in 0..<bw { d[orow + i] = UInt8(min(max(accum[i], 0), 255) + 0.5) }
                }
            }
        }
        return (dst, bw, bh, rad)
    }

    /// Dilates a `w × h` anti-aliased coverage mask by a disc of radius `radius` device pixels:
    /// the coverage of the glyph unioned with its round-joined outward stroke (`stroke_path` +
    /// `rasterize_union`). Each covered texel `q` places an edge estimate `0.5 - cov(q)` px from
    /// its centre; output coverage is `clamp(radius + 0.5 - min_q(|p - q| + 0.5 - cov(q)), 0, 1)`,
    /// which reduces to the source coverage at `radius = 0`. Returns the padded mask and the pad.
    public static func dilate(_ src: [UInt8], width w: Int, height h: Int, radius: Float)
        -> (data: [UInt8], width: Int, height: Int, pad: Int)?
    {
        guard w > 0, h > 0, src.count >= w * h, radius.isFinite else { return nil }
        let r = max(radius, 0)
        let pad = Int(r.rounded(.up)) + 1
        let bw = w + 2 * pad, bh = h + 2 * pad
        guard bw <= GlyphEffect.maxEffectDim, bh <= GlyphEffect.maxEffectDim,
              bw + 2 <= GlyphAtlas.atlasSize, bh + 2 <= GlyphAtlas.atlasSize else { return nil }
        // Offsets inside the disc that can still reach coverage (|d| <= r + 1).
        let reach = r + 1
        var offsets: [(dx: Int, dy: Int, dist: Float)] = []
        for dy in -pad...pad {
            for dx in -pad...pad {
                let d = (Float(dx * dx + dy * dy)).squareRoot()
                if d <= reach { offsets.append((dx, dy, d)) }
            }
        }
        var best = [Float](repeating: .infinity, count: bw * bh)
        src.withUnsafeBufferPointer { s in
            best.withUnsafeMutableBufferPointer { b in
                for y in 0..<h {
                    for x in 0..<w {
                        let c = s[y * w + x]
                        if c == 0 { continue }
                        let edge: Float = 0.5 - Float(c) / 255
                        let cx = x + pad, cy = y + pad
                        for o in offsets {
                            let i = (cy + o.dy) * bw + (cx + o.dx)
                            let v = o.dist + edge
                            if v < b[i] { b[i] = v }
                        }
                    }
                }
            }
        }
        var out = [UInt8](repeating: 0, count: bw * bh)
        var any = false
        for i in 0..<(bw * bh) {
            let d = best[i]
            if !d.isFinite { continue }
            let a = min(max(r + 0.5 - d, 0), 1)
            if a > 0 {
                out[i] = UInt8((a * 255).rounded())
                if out[i] != 0 { any = true }
            }
        }
        return any ? (out, bw, bh, pad) : nil
    }

    /// Builds the stroke or shadow mask for a source glyph coverage mask
    /// (`TextSystem::push_effect_glyph`): strokes dilate by `widthPx`; shadows dilate by
    /// `strokePx` (the union with the stroke), then blur by `sigma = blurPx / 2`.
    public static func mask(_ effect: GlyphEffect, source: [UInt8], width w: Int, height h: Int) -> GlyphEffectMask? {
        guard w > 0, h > 0, source.count >= w * h else { return nil }
        let r = effect.dilationPx
        let base: (data: [UInt8], width: Int, height: Int, pad: Int)?
        if r > 0 {
            base = dilate(source, width: w, height: h, radius: r)
        } else {
            let tight = Array(source[0..<(w * h)])
            base = tight.contains(where: { $0 != 0 }) ? (tight, w, h, 0) : nil
        }
        guard let base else { return nil }
        let sigma = effect.sigmaPx
        if sigma > 0.05 {
            guard let blurred = blurAlpha(base.data, width: base.width, height: base.height, sigma: sigma) else { return nil }
            return GlyphEffectMask(data: blurred.data, width: blurred.width, height: blurred.height,
                                   padLeft: base.pad + blurred.radius, padTop: base.pad + blurred.radius)
        }
        return GlyphEffectMask(data: base.data, width: base.width, height: base.height, padLeft: base.pad, padTop: base.pad)
    }
}

// MARK: - El API (`el/text.rs`)

internal enum TextFxExtrasKey {
    static let stroke = "rune.textfx.stroke"
    static let shadows = "rune.textfx.shadows"
    static let gradient = "rune.textfx.gradient"
}

extension El {
    /// Whether this element carries text (`El.text.is_some()` upstream).
    @inline(__always)
    internal var carriesTextSpec: Bool {
        plainText != nil || richSpans != nil || advanceInRun != nil
    }

    /// Outlines each glyph by `width` points outside its contour in `color`, drawn behind the glyph
    /// fills (matching CSS `paint-order: stroke fill`) so neighbouring glyphs never cover each
    /// other's fills and thin strokes stay crisp (`El::text_stroke`).
    ///
    /// `width` is clamped to `0.0...16.0` points; non-finite, non-positive, or transparent values
    /// clear any existing stroke without allocating state on plain text.
    public func textStroke(_ width: Float, _ color: Color) -> Self {
        var copy = self
        copy.setTextStroke(width, color)
        return copy
    }

    /// ``textStroke(_:_:)`` in place (`El::set_text_stroke`).
    public mutating func setTextStroke(_ width: Float, _ color: Color) {
        guard carriesTextSpec else { return }
        if width.isFinite, width > 0, color.a > 0 {
            let next = TextStroke(width: min(width, maxTextStrokeWidth), color: color)
            if textStrokeSpec != next { runtimeExtras[TextFxExtrasKey.stroke] = next }
        } else if runtimeExtra(TextFxExtrasKey.stroke) != nil {
            runtimeExtras.removeValue(forKey: TextFxExtrasKey.stroke)
        }
    }

    /// Draws a CSS-style drop shadow behind each glyph, offset by `(dx, dy)` points with CSS blur
    /// radius `blur` (`blur = 2σ`, clamped to `0.0...32.0`; `0` draws a crisp hard drop shadow).
    /// Repeated calls stack shadows in order. Non-finite parameters or transparent colours are
    /// ignored without allocating state (`El::text_shadow`).
    public func textShadow(_ dx: Float, _ dy: Float, _ blur: Float, _ color: Color) -> Self {
        var copy = self
        copy.addTextShadow(TextShadow(x: dx, y: dy, blur: blur, color: color))
        return copy
    }

    /// Appends multiple glyph drop shadows (see ``textShadow(_:_:_:_:)``, `El::text_shadows`).
    public func textShadows<S: Sequence>(_ shadows: S) -> Self where S.Element == TextShadow {
        var copy = self
        for sh in shadows { copy.addTextShadow(sh) }
        return copy
    }

    /// Appends one glyph drop shadow in place (`El::add_text_shadow`).
    public mutating func addTextShadow(_ shadow: TextShadow) {
        guard shadow.x.isFinite, shadow.y.isFinite, shadow.blur.isFinite, shadow.color.a > 0, carriesTextSpec else { return }
        let norm: (Float) -> Float = { $0 == 0 ? 0 : $0 }
        let sh = TextShadow(x: norm(shadow.x), y: norm(shadow.y),
                            blur: norm(min(max(shadow.blur, 0), maxTextShadowBlur)), color: shadow.color)
        var list = textShadowSpecs
        list.append(sh)
        runtimeExtras[TextFxExtrasKey.shadows] = list
    }

    /// Removes all glyph drop shadows added via ``textShadow(_:_:_:_:)`` or ``textShadows(_:)``
    /// (`El::clear_text_shadows`).
    public mutating func clearTextShadows() {
        if runtimeExtra(TextFxExtrasKey.shadows) != nil {
            runtimeExtras.removeValue(forKey: TextFxExtrasKey.shadows)
        }
    }

    /// Fills this text element's glyphs with a linear ``TextGradient`` mapped across the element's
    /// text box, matching CSS `background: linear-gradient(...); background-clip: text;
    /// -webkit-text-fill-color: transparent` (`El::text_gradient`, upstream 3d3438bcd).
    ///
    /// The gradient spans all wrapped lines seamlessly while preserving kerning, text selection,
    /// inline spans, ``textStroke(_:_:)``, ``textShadow(_:_:_:_:)``, and opacity. Passing an empty
    /// gradient clears any existing text gradient without allocating state on plain text.
    public func textGradient(_ gradient: TextGradient) -> Self {
        var copy = self
        copy.setTextGradient(gradient.isEmpty ? nil : gradient)
        return copy
    }

    /// ``textGradient(_:)`` in place; pass `nil` or an empty gradient to restore flat ink
    /// (`El::set_text_gradient`).
    public mutating func setTextGradient(_ gradient: TextGradient?) {
        guard carriesTextSpec else { return }
        if let next = gradient, !next.isEmpty {
            if textGradientSpec != next { runtimeExtras[TextFxExtrasKey.gradient] = next }
        } else if runtimeExtra(TextFxExtrasKey.gradient) != nil {
            runtimeExtras.removeValue(forKey: TextFxExtrasKey.gradient)
        }
    }

    /// The authored glyph stroke (`TextCold::text_stroke`).
    public var textStrokeSpec: TextStroke? { runtimeExtra(TextFxExtrasKey.stroke) as? TextStroke }
    /// The authored glyph drop shadows in order (`TextCold::text_shadows`).
    public var textShadowSpecs: [TextShadow] { (runtimeExtra(TextFxExtrasKey.shadows) as? [TextShadow]) ?? [] }
    /// The authored text gradient (`TextCold::text_gradient`).
    public var textGradientSpec: TextGradient? { runtimeExtra(TextFxExtrasKey.gradient) as? TextGradient }

    /// Mirrors the text gradient for right-to-left layout (`flatten.rs`: `grad.mirror_x()` when
    /// `mirror`). Called from `mirrorElVisual`.
    internal mutating func mirrorTextGradientX() {
        guard var grad = textGradientSpec else { return }
        grad.mirrorX()
        runtimeExtras[TextFxExtrasKey.gradient] = grad
    }

    /// Whether this text fills its glyphs with a linear gradient (`TextSpec::has_text_gradient`).
    public var hasTextGradient: Bool { textGradientSpec.map { !$0.isEmpty } ?? false }

    /// Whether this text carries a visible glyph outline stroke or drop shadow
    /// (`TextSpec::has_glyph_effects`).
    public var hasGlyphEffects: Bool {
        guard runtimeExtraCount > 0 else { return false }
        if let st = textStrokeSpec, st.width > 0, st.color.a > 0 { return true }
        return textShadowSpecs.contains { $0.color.a > 0 }
    }

    /// Maximum outward visual bleed in points caused by the stroke and shadows beyond normal glyph
    /// bounds (`0` for plain text, `TextSpec::effect_bleed_pt`).
    public var textEffectBleedPt: Float {
        guard runtimeExtraCount > 0 else { return 0 }
        let stroke = textStrokeSpec.flatMap { $0.width > 0 && $0.color.a > 0 ? $0.width : nil } ?? 0
        let shadow = textShadowSpecs.filter { $0.color.a > 0 }
            .reduce(Float(0)) { max($0, max(abs($1.x), abs($1.y)) + $1.blur * 1.5 + stroke) }
        let bleed = max(stroke, shadow)
        return bleed > 0 ? bleed + 1 : 0
    }
}
