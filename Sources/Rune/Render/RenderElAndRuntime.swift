import Foundation
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

// MARK: - Gradients, Clips & Effect Modifiers on `El`

public struct GradientStop: Sendable, Hashable, Codable {
    public var color: Color
    public var offset: Float

    public init(_ color: Color, at offset: Float) {
        self.color = color
        self.offset = offset.clamped(to: 0...1)
    }

    public init(color: Color, offset: Float) {
        self.color = color
        self.offset = offset.clamped(to: 0...1)
    }
}

public enum RadialRadius: Sendable, Hashable, Codable {
    case farthestCorner
    case closestSide
    case farthestSide
    case pixels(Float)
    case xy(Float, Float)
}

internal struct RenderLinearGradientSpec: Sendable, Equatable {
    var angleRadians: Float
    var stops: [GradientStop]
}

internal struct RenderRadialGradientSpec: Sendable, Equatable {
    var center: Vec2
    var radius: RadialRadius
    var stops: [GradientStop]
    /// Non-nil for a conic (sweep) gradient (`GradientGeometry::Conic { from_angle }`): CSS radians,
    /// `0` at 12 o'clock sweeping clockwise. Conic stops share the radial `P_RADIAL` colour springs.
    var conicFromAngle: Float? = nil
}

internal struct RenderBorderGradientSpec: Sendable, Equatable {
    var width: Float
    var top: Color
    var bottom: Color
}

internal struct RenderClipSpec: Sendable, Equatable {
    var clipRect: Bool = false
    var radii: SIMD4<Float>? = nil
    var soft: Float = 0.0
    var fadeLTRB: SIMD4<Float>? = nil
    var fadeLinear: (dir: Vec2, from: Float, to: Float)? = nil
    var cutoutCircle: (cx: Float, cy: Float, radius: Float, feather: Float)? = nil

    static func == (lhs: RenderClipSpec, rhs: RenderClipSpec) -> Bool {
        lhs.clipRect == rhs.clipRect
            && lhs.radii == rhs.radii
            && lhs.soft == rhs.soft
            && lhs.fadeLTRB == rhs.fadeLTRB
            && lhs.fadeLinear?.dir == rhs.fadeLinear?.dir
            && lhs.fadeLinear?.from == rhs.fadeLinear?.from
            && lhs.fadeLinear?.to == rhs.fadeLinear?.to
            && lhs.cutoutCircle?.cx == rhs.cutoutCircle?.cx
            && lhs.cutoutCircle?.cy == rhs.cutoutCircle?.cy
            && lhs.cutoutCircle?.radius == rhs.cutoutCircle?.radius
            && lhs.cutoutCircle?.feather == rhs.cutoutCircle?.feather
    }
}

internal struct RenderEffectSpec: Sendable, Equatable {
    var id: UInt64 = 0
    var bleed: Float = 0.0
    var wantsBackdrop: Bool = false
    var data: SIMD4<Float> = .zero
}

internal enum RenderExtrasKey {
    static let linearGradient = "rune.render.linearGradient"
    static let radialGradient = "rune.render.radialGradient"
    static let borderGradient = "rune.render.borderGradient"
    static let clipSpec = "rune.render.clipSpec"
    static let effectSpec = "rune.render.effectSpec"
    static let shapeTrim = "rune.render.shapeTrim"
    static let cacheEnabled = "rune.render.cacheEnabled"
    static let cacheKey = "rune.render.cacheKey"
    static let hoverGroupFocus = "rune.render.hoverGroupFocus"
    static let continuousCorners = "rune.render.continuousCorners"
}

extension SIMD4 where Scalar == Float {
    func withContinuousCorners(_ continuous: Bool) -> Self {
        continuous ? Self(-abs(x), -abs(y), -abs(z), -abs(w)) : self
    }
}

extension El {
    /// Marks this element's corners and clip mask as Apple continuous superellipses (`El::continuous_corners`).
    public func continuousCorners(_ on: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.continuousCorners] = on
        return copy
    }

    /// Shorthand vertical 2-stop gradient (`El::gradient`).
    public func gradient(_ top: Color, _ bottom: Color) -> Self {
        linearGradient(top: top, bottom: bottom, angleRadians: .pi * 0.5)
    }

    /// Multi-stop linear gradient (`El::linear_gradient`).
    public func linearGradient(angle angleRadians: Float = .pi * 0.5, stops: [GradientStop]) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.linearGradient] = RenderLinearGradientSpec(
            angleRadians: angleRadians,
            stops: stops.sorted { $0.offset < $1.offset }
        )
        return copy
    }

    /// Multi-stop positioned elliptical radial gradient (`El::radial_gradient`).
    public func radialGradient(
        center: Vec2 = Vec2(0.5, 0.5),
        radius: RadialRadius = .farthestCorner,
        stops: [GradientStop]
    ) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.radialGradient] = RenderRadialGradientSpec(
            center: center,
            radius: radius,
            stops: stops.sorted { $0.offset < $1.offset }
        )
        return copy
    }

    /// A conic (sweep) gradient painted over the fill and clipped to the element's rounded corners,
    /// matching CSS `conic-gradient(from <fromAngle>rad at <cx>% <cy>%, ...)` (`El::conic_gradient`).
    ///
    /// `center` is in normalized element coordinates (`(0.5, 0.5)` is the centre). `fromAngle` is in
    /// radians following CSS convention: `0` starts at 12 o'clock and sweeps clockwise (`.pi / 2` at
    /// 3 o'clock). It is applied directly every frame without springing, so wrapping past `2π` never
    /// springs backwards. `stops` are up to 16 positions along `0...1` around one full turn; the stop
    /// colours spring in Oklab like `radialGradient`. A non-finite `center`/`fromAngle` or no finite
    /// stops clears any gradient set earlier.
    public func conicGradient(
        center: Vec2 = Vec2(0.5, 0.5),
        fromAngle: Float = 0,
        stops: [GradientStop]
    ) -> Self {
        var copy = self
        let valid = center.x.isFinite && center.y.isFinite && fromAngle.isFinite
        guard valid, let normalized = normalizeGradientStops(stops) else {
            copy.runtimeExtras[RenderExtrasKey.radialGradient] = nil
            return copy
        }
        copy.runtimeExtras[RenderExtrasKey.radialGradient] = RenderRadialGradientSpec(
            center: center,
            radius: .farthestCorner,
            stops: normalized,
            conicFromAngle: fromAngle
        )
        return copy
    }

    /// `conicGradient` taking upstream-style `(position, color)` pairs (`El::conic_gradient`).
    public func conicGradient(center: Vec2 = Vec2(0.5, 0.5), fromAngle: Float = 0, stops: [(Float, Color)]) -> Self {
        let finite = stops.filter { $0.0.isFinite }
        return conicGradient(center: center, fromAngle: fromAngle, stops: finite.map { GradientStop($0.1, at: $0.0) })
    }

    /// Gradient border (`El::border_gradient`).
    public func borderGradient(width: Float = 1.0, top: Color, bottom: Color) -> Self {
        var copy = border(width, top)
        copy.runtimeExtras[RenderExtrasKey.borderGradient] = RenderBorderGradientSpec(
            width: copy.borderWidth,
            top: top,
            bottom: bottom
        )
        return copy
    }

    /// Per-corner rounded SDF clip (`El::clip_corners`). Negative corners use continuous superellipses.
    public func clipRounded(tl: Float, tr: Float, br: Float, bl: Float) -> Self {
        var copy = clipCorners(Corners(tl, tr, br, bl))
        copy.clipRadius = nil
        var spec = (copy.runtimeExtras[RenderExtrasKey.clipSpec] as? RenderClipSpec) ?? RenderClipSpec()
        spec.clipRect = true
        spec.radii = nil
        copy.runtimeExtras[RenderExtrasKey.clipSpec] = spec
        copy.layout.clipOverflow = true
        return copy
    }

    /// Uniform continuous squircle clip (`El::clip_continuous`).
    public func clipContinuous(_ radius: Float) -> Self {
        clipRounded(tl: -abs(radius), tr: -abs(radius), br: -abs(radius), bl: -abs(radius))
    }

    /// Per-corner clip alias matching `El::clip_corners`.
    public func clipCorners(_ radius: Float) -> Self {
        clipRounded(radius)
    }

    public func clipCorners(tl: Float, tr: Float, br: Float, bl: Float) -> Self {
        clipRounded(tl: tl, tr: tr, br: br, bl: bl)
    }

    /// Directional feathered fade across `[from, to]` points (`El::clip_fade_linear`).
    public func clipFadeLinear(dx: Float, dy: Float, from: Float = 0, to: Float = 24) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.clipSpec] as? RenderClipSpec) ?? RenderClipSpec()
        spec.clipRect = true
        spec.fadeLinear = (Vec2(dx, dy), from, to)
        copy.runtimeExtras[RenderExtrasKey.clipSpec] = spec
        copy.layout.clipOverflow = true
        return copy
    }

    /// Punches a feathered circular cutout through an isolated layer (`El::cutout_circle`).
    public func cutoutCircle(cx: Float, cy: Float, radius: Float, feather: Float = 1.0) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.clipSpec] as? RenderClipSpec) ?? RenderClipSpec()
        spec.cutoutCircle = (cx, cy, max(0, radius), max(1, feather))
        copy.runtimeExtras[RenderExtrasKey.clipSpec] = spec
        copy.isolatedLayer = true
        return copy
    }

    /// Reserves a compositor `EffectSite` slot (`El::effect`).
    public func effect(_ id: UInt64 = 0) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec) ?? RenderEffectSpec()
        spec.id = id
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = spec
        return copy
    }

    /// Expands an effect slot's scissor/quad rectangle by `bleed` points on all sides (`El::effect_bleed`).
    public func effectBleed(_ bleed: Float) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec) ?? RenderEffectSpec()
        spec.bleed = max(0, bleed)
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = spec
        return copy
    }

    /// Requests a backdrop copy before drawing an effect slot (`El::effect_backdrop`).
    public func effectBackdrop(_ on: Bool = true) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec) ?? RenderEffectSpec()
        spec.wantsBackdrop = on
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = spec
        return copy
    }

    /// Passes custom 4-float payload to `EffectSite.data` (`El::effect_data`).
    public func effectData(_ data: SIMD4<Float>) -> Self {
        var copy = self
        var spec = (copy.runtimeExtras[RenderExtrasKey.effectSpec] as? RenderEffectSpec) ?? RenderEffectSpec()
        spec.data = data
        copy.runtimeExtras[RenderExtrasKey.effectSpec] = spec
        return copy
    }

    /// Retains this subtree in a pooled offscreen GPU layer across unchanged/panned frames (`El::cache`).
    public func cache(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.cacheEnabled] = enabled
        return copy
    }

    /// Supplies an explicit cache-invalidation salt mixed into `El.cache()`'s retained key (`El::cache_key`).
    public func cacheKey(_ key: UInt64) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.cacheEnabled] = true
        copy.runtimeExtras[RenderExtrasKey.cacheKey] = key
        return copy
    }

    /// Appends multiple `Shape` draws to this element.
    public func shapes(_ list: [Shape]) -> Self {
        var copy = self
        copy.shapes.append(contentsOf: list)
        return copy
    }

    /// Applies fractional progressive draw `[0, t]` across attached `shapes`.
    public func shapeDrawn(_ t: Float) -> Self {
        shapeTrim(start: 0.0, end: t)
    }

    /// Applies fractional stroke trim `[start, end]` across attached `shapes`.
    public func shapeTrim(start: Float, end: Float) -> Self {
        var copy = self
        copy.runtimeExtras[RenderExtrasKey.shapeTrim] = Vec2(start, end)
        return copy
    }
}

// MARK: - Premultiplied Color & Gradient Helpers

/// Upper bound on gradient stops (`el::visuals::MAX_GRADIENT_STOPS`).
internal let maxElGradientStops = 16

/// Finite stops clamped to `0...1`, sorted, capped at 16; a lone stop is widened to `0` and `1`
/// (`el::visuals::normalize_gradient_stops`). Returns nil when no finite stop remains.
internal func normalizeGradientStops(_ raw: [GradientStop]) -> [GradientStop]? {
    var stops = raw.filter { $0.offset.isFinite }
    guard !stops.isEmpty else { return nil }
    stops = Array(stops.enumerated().sorted { a, b in
        a.element.offset != b.element.offset ? a.element.offset < b.element.offset : a.offset < b.offset
    }.map(\.element).prefix(maxElGradientStops))
    if stops.count == 1 {
        let c = stops[0].color
        stops = [GradientStop(c, at: 0), GradientStop(c, at: 1)]
    }
    return stops
}

@inline(__always)
private func premulSIMD4(_ c: Color, opacity: Float = 1.0, srgb: Bool) -> SIMD4<Float> {
    let v = c.simd4(srgb: srgb)
    let a = (v.w * opacity).clamped(to: 0...1)
    return SIMD4<Float>(v.x * a, v.y * a, v.z * a, a)
}

/// Preserve the transfer curve's exact white endpoint before byte blending a borderless fill.
private func plainFill(_ color: Color, opacity: Float, srgb: Bool) -> SIMD4<Float> {
    var fill = premulSIMD4(color, opacity: opacity, srgb: srgb)
    if srgb && fill.w < 1 {
        if color.r == 1 { fill.x = fill.w }
        if color.g == 1 { fill.y = fill.w }
        if color.b == 1 { fill.z = fill.w }
    }
    return fill
}

internal let radialStopProps: [Prop<MotionColor>] = (0..<16).map {
    Prop<MotionColor>.custom(UInt16(80 + $0), .color, name: "radialStop\($0)")
}
internal let shadowColorProps: [Prop<MotionColor>] = (0..<8).map {
    Prop<MotionColor>.custom(UInt16(120 + $0), .color, name: "shadowColor\($0)")
}

private func resolveRadialRadii(
    _ spec: RadialRadius,
    centerLocal: Vec2,
    size: Vec2
) -> (rx: Float, ry: Float)? {
    guard centerLocal.x.isFinite && centerLocal.y.isFinite && size.x.isFinite && size.y.isFinite else {
        return nil
    }
    switch spec {
    case .farthestCorner:
        let dx = max(centerLocal.x, size.x - centerLocal.x)
        let dy = max(centerLocal.y, size.y - centerLocal.y)
        let r = max(1e-3, hypotf(dx, dy))
        return (r, r)
    case .closestSide:
        let r = max(1e-3, min(min(centerLocal.x, size.x - centerLocal.x), min(centerLocal.y, size.y - centerLocal.y)))
        return (r, r)
    case .farthestSide:
        let r = max(1e-3, max(max(centerLocal.x, size.x - centerLocal.x), max(centerLocal.y, size.y - centerLocal.y)))
        return (r, r)
    case .pixels(let p):
        guard p.isFinite && p > 0 else { return nil }
        return (p, p)
    case .xy(let rx, let ry):
        guard rx.isFinite && ry.isFinite && rx > 0 && ry > 0 else { return nil }
        return (rx, ry)
    }
}

private func emitStopSpans(
    stops: [GradientStop],
    rect: SIMD4<Float>,
    radii: SIMD4<Float>,
    uv: SIMD4<Float>,
    clip: SIMD4<Float>,
    fade: SIMD4<UInt32>,
    soft: Float,
    blurPx: Float = 0,
    opacity: Float,
    srgb: Bool,
    into instances: inout [RenderInstance],
    marks: inout [UInt32]
) {
    guard !stops.isEmpty else { return }
    if stops.count == 1 {
        let c = premulSIMD4(stops[0].color, opacity: opacity, srgb: srgb)
        instances.append(RenderInstance(
            rect: rect,
            radii: radii,
            fill: c,
            border: c,
            params: SIMD4<Float>(0, KIND_RADIAL, soft, 1.0),
            uv: uv,
            clip: clip,
            fade: fade
        ))
        marks.append(0)
        return
    }
    let count = stops.count
    let isRadial = uv.z > 0.0
    let skipsClear = uv.z != 0.0
    let w = rect.z
    let h = rect.w
    let cx = uv.x
    let cy = uv.y
    let rx = uv.z
    let ry = uv.w
    let rmax = min(max(abs(radii.x), max(abs(radii.y), max(abs(radii.z), abs(radii.w)))), min(w * 0.5, h * 0.5))
    let pad = 1.0 + max(0, blurPx) * 2.0

    for j in 0..<(count - 1) {
        let s0 = stops[j]
        let s1 = stops[j + 1]
        let c0 = premulSIMD4(s0.color, opacity: opacity, srgb: srgb)
        let c1 = premulSIMD4(s1.color, opacity: opacity, srgb: srgb)
        if skipsClear && c0.w <= 0.0005 && c1.w <= 0.0005 {
            continue
        }
        let lowerOpen = j > 0
        let upperOpen = j < count - 2
        let t0 = lowerOpen ? (s0.offset + 2.0) : s0.offset
        let t1 = upperOpen ? (s1.offset + 2.0) : s1.offset

        var segRect = rect
        var segRadii = radii
        var segUV = uv
        if isRadial && j < count - 2 {
            var lx0 = max(0.0, floorf(cx - s1.offset * rx - pad))
            var ly0 = max(0.0, floorf(cy - s1.offset * ry - pad))
            var lx1 = min(w, ceilf(cx + s1.offset * rx + pad))
            var ly1 = min(h, ceilf(cy + s1.offset * ry + pad))
            if rmax > 0.0 {
                if lx0 < rmax && (ly0 < rmax || ly1 > h - rmax) { lx0 = 0.0 }
                if lx1 > w - rmax && (ly0 < rmax || ly1 > h - rmax) { lx1 = w }
                if ly0 < rmax && (lx0 < rmax || lx1 > w - rmax) { ly0 = 0.0 }
                if ly1 > h - rmax && (lx0 < rmax || lx1 > w - rmax) { ly1 = h }
                if lx0 == 0.0 && (ly0 == 0.0 || ly1 == h) { lx1 = max(lx1, min(w, 2.0 * rmax)) }
                if lx1 == w && (ly0 == 0.0 || ly1 == h) { lx0 = min(lx0, max(0.0, w - 2.0 * rmax)) }
                if ly0 == 0.0 && (lx0 == 0.0 || lx1 == w) { ly1 = max(ly1, min(h, 2.0 * rmax)) }
                if ly1 == h && (lx0 == 0.0 || lx1 == w) { ly0 = min(ly0, max(0.0, h - 2.0 * rmax)) }
            }
            if lx1 <= lx0 || ly1 <= ly0 {
                continue
            }
            segRect = SIMD4<Float>(rect.x + lx0, rect.y + ly0, lx1 - lx0, ly1 - ly0)
            segRadii = SIMD4<Float>(
                (lx0 == 0.0 && ly0 == 0.0) ? radii.x : 0.0,
                (lx1 == w && ly0 == 0.0) ? radii.y : 0.0,
                (lx1 == w && ly1 == h) ? radii.z : 0.0,
                (lx0 == 0.0 && ly1 == h) ? radii.w : 0.0
            )
            segUV = SIMD4<Float>(cx - lx0, cy - ly0, rx, ry)
        }

        instances.append(RenderInstance(
            rect: segRect,
            radii: segRadii,
            fill: c0,
            border: c1,
            params: SIMD4<Float>(t0, KIND_RADIAL, soft, t1),
            uv: segUV,
            clip: clip,
            fade: fade
        ))
        marks.append(0)
    }
}

@inline(__always)
private func clampSignedCornerRadius(_ radii: SIMD4<Float>, width: Float, height: Float) -> Float {
    let absMax = max(max(abs(radii.x), abs(radii.y)), max(abs(radii.z), abs(radii.w)))
    let clamped = min(absMax, max(0, min(width, height) * 0.5))
    let continuous = radii.x < 0 || radii.y < 0 || radii.z < 0 || radii.w < 0
    return continuous ? -clamped : clamped
}

private func fnvMix(_ h: inout UInt64, _ value: UInt64) {
    var x = h ^ value
    x &*= 0x9E37_79B9_7F4A_7C15
    x ^= x >> 30
    x &*= 0xBF58_476D_1CE4_E5B9
    x ^= x >> 27
    x &*= 0x94D0_49BB_1331_11EB
    x ^= x >> 31
    h = x
}

private func fnvMixFloat(_ h: inout UInt64, _ v: Float) {
    let bits = v == 0 ? 0 : v.bitPattern
    fnvMix(&h, UInt64(bits))
}

private func fnvMixFloat4(_ h: inout UInt64, _ v: SIMD4<Float>) {
    fnvMixFloat(&h, v.x)
    fnvMixFloat(&h, v.y)
    fnvMixFloat(&h, v.z)
    fnvMixFloat(&h, v.w)
}

private func hashCachedLayerContent(
    instances: ArraySlice<RenderInstance>,
    glyphFixups: ArraySlice<(index: Int, normUV: SIMD4<Float>, texW: Float, texH: Float, page: UInt16, forceScaled: Bool)>,
    imageFixups: ArraySlice<(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)>,
    surfacesCount: Int,
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    blurPx: Float,
    srgbBlend: Bool,
    subpixelGeometryHash: UInt32 = 0,
    glyphAtlas: GlyphAtlas,
    imageVersion: (ImageAtlasRegion) -> UInt64,
    userKey: UInt64?
) -> UInt64 {
    var h: UInt64 = 0xCBF2_9CE4_8422_2325
    fnvMix(&h, UInt64(instances.count))
    fnvMix(&h, UInt64(surfacesCount))
    fnvMixFloat(&h, size.x)
    fnvMixFloat(&h, size.y)
    fnvMixFloat(&h, blurPx)
    fnvMix(&h, srgbBlend ? 1 : 0)
    if subpixelGeometryHash != 0 {
        fnvMix(&h, UInt64(subpixelGeometryHash))
    }
    if let uk = userKey {
        fnvMix(&h, 1)
        fnvMix(&h, uk)
    } else {
        fnvMix(&h, 0)
    }
    for inst in instances {
        let kind = Float(Int(inst.params.y.rounded()))
        let relRect = SIMD4<Float>(inst.rect.x - origin.x, inst.rect.y - origin.y, inst.rect.z, inst.rect.w)
        fnvMixFloat4(&h, relRect)
        if kind == KIND_SEGMENT || kind == KIND_TRIANGLE {
            fnvMixFloat4(&h, SIMD4<Float>(inst.radii.x - origin.x, inst.radii.y - origin.y, inst.radii.z - origin.x, inst.radii.w - origin.y))
        } else {
            fnvMixFloat4(&h, inst.radii)
        }
        fnvMixFloat4(&h, inst.fill)
        if kind == KIND_LAYER && inst.border.y != 0 {
            fnvMixFloat4(&h, SIMD4<Float>(inst.border.x, inst.border.y, inst.border.z - origin.x, inst.border.w - origin.y))
        } else {
            fnvMixFloat4(&h, inst.border)
        }
        fnvMixFloat4(&h, inst.params)
        if kind == KIND_TRIANGLE {
            fnvMixFloat4(&h, SIMD4<Float>(inst.uv.x - origin.x, inst.uv.y - origin.y, inst.uv.z, inst.uv.w))
        } else {
            fnvMixFloat4(&h, inst.uv)
        }
        if kind == KIND_IMAGE {
            // Cropped images retain their complete allocation in the border field.
            fnvMix(&h, imageVersion(ImageAtlasRegion(page: Int(inst.params.x), edges: inst.border == .zero ? inst.uv : inst.border)))
        }
        if inst.clip == NO_CLIP {
            fnvMix(&h, 0xDEAD_BEEF)
        } else {
            fnvMixFloat4(&h, SIMD4<Float>(inst.clip.x - origin.x, inst.clip.y - origin.y, inst.clip.z - origin.x, inst.clip.w - origin.y))
        }
        fnvMix(&h, UInt64(inst.fade.x))
        fnvMix(&h, UInt64(inst.fade.y))
        fnvMix(&h, UInt64(inst.fade.z))
        fnvMix(&h, UInt64(inst.fade.w))
    }
    var usedGlyphPages: UInt8 = 0
    for fix in glyphFixups {
        usedGlyphPages |= 1 << fix.page
        fnvMix(&h, UInt64(fix.page))
        fnvMixFloat4(&h, fix.normUV)
        fnvMixFloat(&h, fix.texW)
        fnvMixFloat(&h, fix.texH)
        fnvMix(&h, fix.forceScaled ? 1 : 0)
    }
    if usedGlyphPages != 0 {
        let (size, epoch) = glyphAtlas.pageSignature(usedPages: usedGlyphPages)
        fnvMix(&h, UInt64(size.x))
        fnvMix(&h, UInt64(size.y))
        fnvMix(&h, epoch)
    }
    for fix in imageFixups {
        fnvMixFloat4(&h, fix.texelEdges)
        fnvMixFloat(&h, fix.imgW)
        fnvMixFloat(&h, fix.imgH)
    }
    return h
}

/// Graphics code frequently checks one already-tokenized ASCII span at a time. Only
/// non-ASCII strings need Unicode grapheme segmentation to detect a hard line break.
func hasTextLineBreak(_ text: String) -> Bool {
    text.utf8.withContiguousStorageIfAvailable { bytes in
        for byte in bytes {
            if (0x0A...0x0D).contains(byte) { return true }
            if byte >= 0x80 { return text.contains(where: \.isNewline) }
        }
        return false
    } ?? text.contains(where: \.isNewline)
}

private func intersectClipRects(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4<Float>(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
}

@inline(__always)
private func fadeMagnitude(_ width: Float) -> Float {
    width > STOP_FADE_BIAS ? abs(width - STOP_FADE_BIAS) : abs(width)
}

extension PixelSnap {
    /// Quantizes a device-pixel offset onto the 1/64 px grid so adding it to a snapped integer
    /// coordinate and translating by an integer scroll shift stays bit-exact across `Float` binades
    /// (`runtime/paint/pixel_snap.rs::quantize_px`, commits `59471bc8e` & `5cbe0f9c7`).
    @inline(__always)
    public static func quantizePx(_ v: Float) -> Float {
        abs(v) < 131_072.0 ? ((v * 64.0).rounded() / 64.0 + 0.0) : v
    }

    /// Quantizes `v` (device px) on the device grid against rigid translation `c` (paint containment,
    /// scroll, sticky and growth offsets): both the rigid origin and the 1/64-quantized offset from it
    /// round half-up (`runtime/paint/content.rs::on_grid`, commit `b21a08132`).
    @inline(__always)
    public static func onGridQuantized(_ v: Float, rigid c: Float) -> Float {
        let roundHalfUp: (Float) -> Float = { floor($0 + 0.5) }
        let grid: (Float) -> Float = { ($0 * 64.0).rounded() / 64.0 }
        return roundHalfUp(grid(v - c)) + roundHalfUp(c)
    }

    /// Resting square icon origin on one axis inside a box starting at `lo` with exact extent `span`
    /// and square side `exact` (all device px), snapped against rigid translation `c`
    /// (`runtime/paint/content.rs::icon_on_grid`, commit `b21a08132`).
    @inline(__always)
    public static func iconOnGrid(lo: Float, span: Float, exact: Float, rigid c: Float) -> Float {
        let roundHalfUp: (Float) -> Float = { floor($0 + 0.5) }
        let grid: (Float) -> Float = { ($0 * 64.0).rounded() / 64.0 }
        return roundHalfUp(grid(lo - c) + (grid(span) - grid(exact)) * 0.5) + roundHalfUp(c)
    }

    /// Destination rect (device px) for an inline or pill image of native size `size` fitted inside
    /// `[at.x, at.y, drawn.x, drawn.y]`. At rest, near-1:1 sizes snap to exact native texels and the
    /// origin snaps onto the 1/64-quantized device grid (`runtime/paint/content.rs::inline_image_rect`, `d248a58a7`).
    @inline(__always)
    public static func inlineImageRect(
        at: SIMD2<Float>,
        drawn: SIMD2<Float>,
        size: SIMD2<Float>,
        resting: Bool
    ) -> SIMD4<Float> {
        let w = size.x
        let h = size.y
        let k = min(drawn.x / w, drawn.y / h)
        let dw: Float
        let dh: Float
        if resting && abs(w * k - w) < 0.05 && abs(h * k - h) < 0.05 {
            dw = w
            dh = h
        } else {
            dw = w * k
            dh = h * k
        }
        let x = at.x + (drawn.x - dw) * 0.5
        let y = at.y + (drawn.y - dh) * 0.5
        if resting {
            return SIMD4<Float>(onGridQuantized(x, rigid: 0.0), onGridQuantized(y, rigid: 0.0), dw, dh)
        }
        return SIMD4<Float>(x, y, dw, dh)
    }
}

/// Scales a hairline box (`El.hairline`) by half on its thin axis around its midpoint, matching
/// Chromium's `height: 1px; transform: scaleY(0.5)` (`runtime/paint/pixel_snap.rs::hairline`, `5cbe0f9c7`).
public func snapHairlineRect(_ edges: SIMD4<Float>, exact: SIMD4<Float>) -> (edges: SIMD4<Float>, alpha: Float) {
    let ew = max(0.0, exact.z - exact.x)
    let eh = max(0.0, exact.w - exact.y)
    let isY = eh <= ew
    let extent = PixelSnap.quantizePx(isY ? eh : ew)
    let h = max(floor(extent + 0.5), 1.0)
    var r = edges
    let lo = isY ? r.y : r.x
    if 0.5 * h < 1.0 {
        if isY {
            r.y = lo
            r.w = lo + 1.0
        } else {
            r.x = lo
            r.z = lo + 1.0
        }
        return (r, 0.5 * h)
    }
    let pad = PixelSnap.quantizePx(0.25 * extent)
    if isY {
        r.y = lo + pad
        r.w = lo + 0.5 * h + pad
    } else {
        r.x = lo + pad
        r.z = lo + 0.5 * h + pad
    }
    return (r, 1.0)
}

private func inheritFade(
    width: inout SIMD4<Float>,
    origin: inout SIMD4<Float>,
    rect: SIMD4<Float>,
    own: SIMD4<Float>
) {
    for edge in 0..<4 {
        let inset = edge < 2 ? (rect[edge] - origin[edge]) : (origin[edge] - rect[edge])
        let o = fadeMagnitude(own[edge])
        let w = fadeMagnitude(width[edge])
        // Upstream 0fe180b4b `soft_edges::inherit_fade`: a nested fade inset from the inherited
        // one takes over even when narrower.
        if GrowthCardPaint.ownFadeTakesOver(own: o, inherited: w, inset: inset) {
            width[edge] = own[edge]
            origin[edge] = rect[edge]
        }
    }
}

private func inFade(
    _ r: SIMD4<Float>,
    clip: SIMD4<Float>,
    width: SIMD4<Float>,
    origin: SIMD4<Float>
) -> Bool {
    let w = SIMD4<Float>(
        fadeMagnitude(width.x),
        fadeMagnitude(width.y),
        fadeMagnitude(width.z),
        fadeMagnitude(width.w)
    )
    return (w.x > 0 && r.x < origin.x + w.x && r.z > clip.x)
        || (w.y > 0 && r.y < origin.y + w.y && r.w > clip.y)
        || (w.z > 0 && r.z > origin.z - w.z && r.x < clip.z)
        || (w.w > 0 && r.w > origin.w - w.w && r.y < clip.w)
}

private func insideRounded(_ rect: SIMD4<Float>, mask: SIMD4<Float>, radii: SIMD4<Float>) -> Bool {
    let aa: Float = 1.0
    if rect.z <= rect.x || rect.w <= rect.y { return true }
    if rect.x < mask.x || rect.y < mask.y || rect.z > mask.z || rect.w > mask.w { return false }
    let corners: [(Float, Float, Float, Float, Float)] = [
        (mask.x, mask.y, 1, 1, radii.x),
        (mask.z, mask.y, -1, 1, radii.y),
        (mask.z, mask.w, -1, -1, radii.z),
        (mask.x, mask.w, 1, -1, radii.w)
    ]
    let pts: [(Float, Float)] = [(rect.x, rect.y), (rect.z, rect.y), (rect.z, rect.w), (rect.x, rect.w)]
    for (cx, cy, sx, sy, radius) in corners {
        let e = cornerExtent(radius)
        for (px, py) in pts {
            let dx = (px - cx) * sx
            let dy = (py - cy) * sy
            if dx >= e || dy >= e { continue }
            if !(radius > 0.0 && hypotf(radius - dx, radius - dy) <= radius - aa) {
                return false
            }
        }
    }
    return true
}

private func trimCentralStrip(_ round: inout (rect: SIMD4<Float>, radii: SIMD4<Float>)?, clip: inout SIMD4<Float>) {
    guard let (mask, radii) = round else { return }
    let e = SIMD4<Float>(cornerExtent(radii.x), cornerExtent(radii.y), cornerExtent(radii.z), cornerExtent(radii.w))
    let left = max(e.x, e.w)
    let right = max(e.y, e.z)
    let top = max(e.x, e.y)
    let bottom = max(e.w, e.z)
    let cut = intersectClipRects(clip, mask)
    if cut.z <= cut.x || cut.w <= cut.y
        || (cut.x >= mask.x + left && cut.z <= mask.z - right)
        || (cut.y >= mask.y + top && cut.w <= mask.w - bottom)
    {
        clip = cut
        round = nil
    }
}

private struct RenderClipState {
    var viewportApplies = true
    var rectPt: MotionRect
    var clipPx: SIMD4<Float>
    var fadeWidth: SIMD4<Float> = .zero
    var fadeOrigin: SIMD4<Float> = NO_CLIP
    var fade: SIMD4<UInt32>
    var roundedMask: (rect: SIMD4<Float>, radii: SIMD4<Float>)? = nil
    // Per-axis inherited fade with the nearest scroll viewport's own ramp omitted.
    var withoutScrollWidth: SIMD4<Float> = .zero
    var withoutScrollOrigin: SIMD4<Float> = NO_CLIP
    /// Presented bottom edge (device px) of an enclosing streaming growth row, so bordered cards
    /// marked with `El.growthCard` keep their rounded bottom border intact while growing
    /// (`InhCold::growth_bottom`, upstream 0fe180b4b).
    var growthBottomPx: Float? = nil
}

private typealias PaintHeader = (
    continueSubtree: Bool,
    subtreeDynamic: Bool,
    effOpacity: Float,
    effBlur: Float,
    rectPx: SIMD4<Float>,
    radiiPx: SIMD4<Float>,
    nextInert: Bool,
    nextChildClip: RenderClipState,
    nextChildTransform: PresentedTransform,
    isDissolveScope: Bool,
    needsLayer: Bool,
    outerLayerStarts: [Int],
    cacheEligible: Bool,
    elementIndex: Int,
    layerStartIdx: Int,
    surfaceStartIdx: Int,
    glyphFixupStartIdx: Int,
    imageFixupStartIdx: Int,
    scaleMotion: PaintScaleMotion,
    activeClip: SIMD4<Float>,
    activeFade: SIMD4<UInt32>,
    effScale: Float,
    nodePaintHash: UInt64,
    elideCache: (sig: UInt64, relBounds: SIMD4<Float>, k: Float)?,
    needsFocusRing: Bool,
    effectiveRotate: Float
)

private struct PaintContext {
    var clip: RenderClipState
    var inert: Bool
    var groupHover: Float
    var snap: PixelSnap.Inherit
    var stickyShift: Vec2
    let opacity: Float
    let enclosingOpacity: Float
    let transform: PresentedTransform
    let dissolve: Bool
    let scaleMotion: PaintScaleMotion
    var element: Int?
    let allowRaised: Bool
    let inCache: Bool
    let rotated: Bool
    // Single-child chains can omit paint-branch records and still add logical hit scopes.
    var hitDepth: Int
    /// Composed `El.brightness` multiplier of the ancestors (`InhCold::brightness`).
    var brightness: Float = 1
}

private struct PaintBranch {
    let context: PaintContext
    let childEnd: Int
    var nextChild: Int
    let hasFooter: Bool
    let savedMark: UInt32
    var dynamic: Bool
}

/// A composited layer can reset the renderer's clip and opacity for its inner draws.
/// Pointer geometry keeps the logical clip, turn, and opacity through that layer.
internal struct RenderHitScope {
    var localClip: MotionRect?
    var outerClip: MotionRect?
    var turn: Turn?
    var opacity: Float = 1
    var blur: Float = 0
    var reportedBlur: Float = 0
    var exiting = false
}

private struct SavedRaisedNodeState {
    var childSnap: PixelSnap.Inherit
    var stickyShift: Vec2
    var elementIndex: Int
    var visibleClipPt: MotionRect
    var unclippedClipPx: SIMD4<Float>
    var unclippedFadeWidth: SIMD4<Float>
    var unclippedFadeOrigin: SIMD4<Float>
    var unclippedFade: SIMD4<UInt32>
    var withoutScrollWidth: SIMD4<Float>
    var withoutScrollOrigin: SIMD4<Float>
    var effOpacity: Float
    var enclosingLayerOpacity: Float
    var nextInert: Bool
    var nextChildTransform: PresentedTransform
    var childIsRotated: Bool
    var isDissolveScope: Bool
    var scaleMotionRaw: Int
    var rectPx: SIMD4<Float>
    var boundsClipPx: SIMD4<Float>
    var ownClipRadiiPx: SIMD4<Float>?
    var rotate: Float
    var turnPivot: SIMD2<Float>
    var outerTurnClip: SIMD4<Float>
    /// The subtree brightness a raised child inherits (`InhCold::brightness`).
    var brightness: Float = 1
}

// MARK: - `Runtime.renderFrame(at:)` (Upstream `paint/build.rs` Parity)

extension Runtime {
    /// Evaluates view + layout + motion and builds an upstream-parity 128-byte `RenderFrame` (`render::Instance` + `Clip` + `Effect` + `SystemMaterial`).
    @discardableResult
    public func renderFrame(at now: Double) -> RenderFrame {
        // Capture answers from the last frame run first; this frame then answers new requests
        // (`Tx.captureFrame` / `Tx.captureSubtree`, `a06ef8f49`, `ed5a47449`).
        deliverCaptureAnswers(at: now)
        let built = withRenderFrame(at: now) { settled, frameOut, time in
            if RasterCheck.enabled && !isAnimating {
                return freshRasterCheck(settled, frameOut: frameOut, at: time).frame
            }
            return settled
        }
        fulfillCaptures(after: built)
        return built
    }

    /// Compare a settled paint with a fresh one at the same scene time and view state.
    @discardableResult
    public func checkRestingRaster(at time: Double? = nil) -> RasterCheckReport {
        withRenderFrame(at: time ?? currentTime) { settled, frameOut, time in
            freshRasterCheck(settled, frameOut: frameOut, at: time).report
        }
    }

    private func freshRasterCheck(_ settled: RenderFrame, frameOut: FrameOutput, at time: Double)
        -> (frame: RenderFrame, report: RasterCheckReport) {
        textSystem.forgetRasterState()
        let fresh = buildRenderFrame(frameOut: frameOut, now: time, freshRaster: true)
        return (fresh, RasterCheck.compare(settled, fresh, at: time))
    }

    private func withRenderFrame<T>(at now: Double, finish: (RenderFrame, FrameOutput, Double) -> T) -> T {
        RuntimeIdScope.$current.withValue(runtimeId) {
            Theme.withBlend(srgbBlend) {
                let interactionStart = interactionFrameBegins()
                frameHadCommitted = false
                lastWasSettled = pendingSettledBeforeInput
                pendingSettledBeforeInput = false
                let timer = beginFrameTimers(at: now)
                var (frameOut, animNow) = stepToFrameOutputScaled(at: now, skipFramePoll: timer.alreadyPolled)
                func paint() -> RenderFrame {
                    measureRuntimePhase(.paint) {
                        buildRenderFrame(frameOut: frameOut, now: animNow, publishHitGeometry: true, fromMountedScene: true)
                    }
                }
                var rf = paint()
                for _ in 0..<3 {
                    if !followKeeps(frameOut: &frameOut, at: animNow) { break }
                    rf = paint()
                }
                landUnseenEntrances(on: &scene)
                endUnseenExits(on: &scene)
                kitHooks.unseenPresence.recordPostBuildFilterSeen(nodes: flatNodes)
                frameMovedScrollPaths.removeAll(keepingCapacity: true)
                frameLandingHoldIds.removeAll(keepingCapacity: true)
                finishKeeps(cut: false)
                if (hasMovingScaleSettle || pixelSnapGlides.isEasing) && cxSettings.viewTimeScale > 0.0 {
                    isAnimating = true
                    animSources |= AnimSource.scaleSettle
                } else if !hasMovingScaleSettle && !pixelSnapGlides.isEasing {
                    animSources &= ~AnimSource.scaleSettle
                    if animSources == 0 {
                        isAnimating = false
                    }
                }
                let result = finish(rf, frameOut, animNow)
                finishPostFrameHooks(at: now)
                if rewindRecorder != nil { captureRewindFrame(at: now) }
                if let interactionStart { interactionBuilt(shapedSince: interactionStart) }
                return result
            }
        }
    }

    internal func buildRenderFrame(frameOut: FrameOutput, now: Double, publishHitGeometry: Bool = false,
                                   freshRaster: Bool = false, fromMountedScene: Bool = false) -> RenderFrame {
        syncTextDisplayContext()
        let displayCtx = textSystem.displayContext
        cyclePaint.begin(generation: viewCommitCount)
        paintElementShaders.removeAll(keepingCapacity: true)
        paintShaderClocksActive = false
        if publishHitGeometry { kitHooks.unseenPresence.beginFrame() }
        activePaintedLoopWake = nil
        activePaintedLoopsAnimating = false
        beginAnimatedIconFrame()
        beginPixelPaint()
        defer { finishPixelPaint() }
        beginPaintGlyphFrame(pinnedMask: 0)
        textSystem.beginOutlineFrame()
        let defaultForeground = cxSettings.viewDefaults.textForeground
        var outlineGeneration: UInt64?
        var usedOutlines = false
        var usedLCD = false
        var outlineSupport: [Bool: (outlines: Bool, lcd: Bool)] = [:]

        func supportsLCDMasks() -> Bool {
            guard let prepare = textSystem.outlineRendererSupport else { return false }
            if let known = outlineSupport[true] { return known.lcd }
            let result = prepare(true)
            outlineSupport[true] = result
            return result.lcd
        }

        func supportedOutlineMode(_ requested: FontSmoothing, moving: Bool)
            -> (mode: FontSmoothing, lcdLayout: DisplaySubpixelLayout, lcdFilter: LcdFilterMode)? {
            let mode = requested == .systemDefault ? textSystem.smoothing : requested
            guard mode.isOutlineMode, let prepare = textSystem.outlineRendererSupport else { return nil }
            let desiredSubpixel = displayCtx.effectiveSubpixel(for: mode, dualSourceSupported: true)
            let wantsLCD = desiredSubpixel.isSubpixel
            let support: (outlines: Bool, lcd: Bool)
            if let known = outlineSupport[wantsLCD] {
                support = known
            } else {
                guard moving || wantsLCD else { return nil }
                support = prepare(wantsLCD)
                outlineSupport[wantsLCD] = support
            }
            guard support.outlines else { return nil }
            let activeLayout = support.lcd ? desiredSubpixel : .none
            return (mode.drawn(lcdOK: activeLayout.isSubpixel), activeLayout, displayCtx.effectiveLcdFilter)
        }

        func directOutlineMode(_ requested: FontSmoothing, node: NodeId, moving: Bool)
            -> (mode: FontSmoothing?, lcdLayout: DisplaySubpixelLayout, lcdFilter: LcdFilterMode, lcdMask: Bool) {
            let mode = requested == .systemDefault ? textSystem.smoothing : requested
            guard mode.isOutlineMode, textSystem.outlineRendererSupport != nil else { return (nil, .none, .box3, false) }
            let (path, effects) = textSystem.outlinePaths.step(node: node.rawValue, frame: moving ? .moving : .resting)
            if !effects.isEmpty { elSliceRenderState.cacheScaleFramePending = true }
            let desiredSubpixel = displayCtx.effectiveSubpixel(for: mode, dualSourceSupported: true)
            let wantsLCD = desiredSubpixel.isSubpixel
            guard path.emit == .outline || wantsLCD else { return (nil, .none, .box3, false) }
            guard let resolved = supportedOutlineMode(mode, moving: path.emit == .outline),
                  path.emit == .outline || resolved.lcdLayout.isSubpixel else { return (nil, .none, .box3, false) }
            let bypassRestingAtlas = resolved.lcdLayout.is2DNonStripe
                && (displayCtx.subpixelGeometry?.checkerboardParityFlip == true)
            return (resolved.mode, resolved.lcdLayout, resolved.lcdFilter,
                    path.emit == .atlas && resolved.lcdLayout.isSubpixel && !bypassRestingAtlas)
        }

        elSliceRenderState.cacheScaleFramePending = false
        if publishHitGeometry {
            paintCount &+= 1
            beginCaretBlinkPaintPass()
        }
        defer {
            if publishHitGeometry {
                endCaretBlinkPaintPass()
            }
        }
        let commitGen = UInt64(viewCommitCount)
        if !freshRaster && labelDrawCommit != viewCommitCount {
            labelDraws.removeAll(keepingCapacity: true)
            labelDrawCommit = viewCommitCount
        }
        var nextLabelDraws: [NodeId: RetainedLabelDraws] = [:]
        textFx.beginFrame()
        if !freshRaster {
            swap(&nextLabelDraws, &spareLabelDraws)
            nextLabelDraws.removeAll(keepingCapacity: true)
            if nextLabelDraws.capacity < labelDraws.count { nextLabelDraws.reserveCapacity(labelDraws.count) }
        }

        let scale = max(pixelScale, 0.5)
        let widthPx = max(1, Int((viewport.x * scale).rounded()))
        let heightPx = max(1, Int((viewport.y * scale).rounded()))

        pixelSnapGlides.beginFrame(t: now, size: SIMD2<Float>(Float(widthPx), Float(heightPx)))
        let rootSnap = rootPixelSnap
        // Paint samples one presentation. Borrow its immutable tracks for all nodes.
        let paintScene = scene
        let paintStore = paintScene.store
        let paintLiveStore = liveStore
        let paintMotion = PaintMotionTracks(store: paintStore)
        var carriedScrollCache = publishHitGeometry ? makeCarriedScrollCache() : []
        let presentedById = frameOut.paintNodesById
        var exitingIds: Set<NodeId> = []
        for p in frameOut.nodes where p.isExiting { exitingIds.insert(p.id) }

        let hasHolds = !scrollRequestsState.keeps.isEmpty
        let topology = prepareNativePaintTopology(frameOut, byID: presentedById, holds: hasHolds,
                                                  fromMountedScene: fromMountedScene && exitingIds.isEmpty)
        let presentedSlots = fromMountedScene && exitingIds.isEmpty ? topology.presentedIndexBySlot : []
        let hasSticky = topology.hasSticky
        let hasRaised = topology.hasRaised
        let hasAnimatedTracks = paintStore.activeLen != 0
        let forceFocusRings = cxSettings.viewDefaults.forceFocusRings
        let canPaintFocusRing = focusedPath != nil || forceFocusRings
        let mountedCount = flatNodes.count
        let exitNodesSnapshot = topology.exits
        func renderNode(_ slot: Int) -> FlatNode { slot >= 0 ? flatNodes[slot] : exitNodesSnapshot[~slot] }
        let renderNodes = topology.order.lazy.map(renderNode)
        // Sticky bounds use the committed ancestors visited so far, before their sticky translation.
        var beforeSticky = [MotionRect?](repeating: nil, count: hasSticky ? mountedCount : 0)
        stuckShiftsByPath.removeAll(keepingCapacity: true)
        var newElements: [PaintedElement] = []
        var newCaptured: [Int: CapturedElementReport] = [:]
        if publishHitGeometry {
            swap(&newElements, &spareElementReports)
            newElements.reserveCapacity(frameOut.nodes.count)
        }
        var rasterNodeCount = 0
        var rawPoseByPath: [String: RawPoseNodeData] = [:]
        var movingGrowthPaths: Set<String> = []
        var flightTargets: Set<NodeId> = []
        var flightSources: Set<NodeId> = []
        if publishHitGeometry {
            movingGrowthPaths = movingGrowthPaintPaths()
            for flight in activeTextFlights {
                flightTargets.insert(flight.targetNodeId)
                for node in renderNodes where FlightSelector.selects(flight.state.sourceKey, path: node.path, key: node.key) {
                    flightSources.insert(node.nodeId)
                }
            }
        }
        var hasInheritedFlags = !frameLandingHoldIds.isEmpty
        var newSeenMatched: [String: MatchedSeenSnapshot] = [:]
        // Ordinary mounted nodes already have an immutable path index. Exits may reuse
        // a live path, in which case the final paint-order write must win.
        let indexedGeometry = exitNodesSnapshot.isEmpty && nodeByPath.count == mountedCount
        var newHitGeometries = publishHitGeometry && indexedGeometry
            ? FrameGeometry<HitGeometry>(pathSlots: nodeByPath, layoutGeneration: layoutCommitGen)
            : FrameGeometry(minimumCapacity: publishHitGeometry ? frameOut.nodes.count : 0)
        var newLinkBoxes: [String: [TextLinkBox]] = [:]
        // Only ancestors of the current node can contribute a logical hit clip. Raised
        // subtrees take their parent's scope with them when their paint is deferred.
        var hitScopesByDepth: [RenderHitScope] = []
        if publishHitGeometry {
            swap(&hitScopesByDepth, &paintHitScopes)
            if hitScopesByDepth.isEmpty { hitScopesByDepth.append(RenderHitScope()) }
        }
        defer {
            if publishHitGeometry { swap(&hitScopesByDepth, &paintHitScopes) }
        }
        var newPresentedRects = indexedGeometry
            ? FrameGeometry<MotionRect>(pathSlots: nodeByPath, layoutGeneration: layoutCommitGen)
            : FrameGeometry(minimumCapacity: frameOut.nodes.count)
        var newPresentedScales = PresentedScales(count: mountedCount, byPath: nodeByPath,
                                                 byId: nodeIndexById, hasExits: !exitNodesSnapshot.isEmpty)
        func paintCarriedScroll(_ node: UnsafePointer<FlatNode>) -> Vec2 {
            // Indexed geometry uses live mounted slots. Their enclosing viewport's sum
            // becomes reusable once all its scale and turn ancestors have painted.
            if indexedGeometry, !carriedScrollCache.isEmpty {
                guard let owner = node.pointee.enclosingScrollIndex else { return .zero }
                if let cached = carriedScrollCache[owner] { return cached }
            }
            return carriedScroll(for: node.pointee, scale: { newPresentedScales[$0] }, cache: &carriedScrollCache) { newHitGeometries[$0]?.turn }
        }
        var drawnOverrides: [String: MotionRect] = [:]
        // Raster-only walks omit hit scopes but still need rotated ancestors for drawn bounds.
        var rasterTurns: [Int: Turn] = [:]
        var newRectSpringingById: [NodeId: Bool] = [:]
        let selectableRanges = computeActiveSelectionRangesByPath()
        let markedPaths = Set(selectionState.lastCommittedMarkedTexts.map(\.path))
        var instances: [RenderInstance] = []
        var elidedLayers: [(index: Int, node: UInt64, signature: UInt64)] = []
        var marks: [UInt32] = []
        if publishHitGeometry {
            // Small changes in glyph or shape count should fit without growing both buffers.
            let expected = lastPaintInstanceCount + lastPaintInstanceCount / 8
            instances.reserveCapacity(expected)
            marks.reserveCapacity(expected)
        }
        var newSurfaces: [SurfaceDraw] = []
        var surfaceVideo = SurfaceVideoPaint()
        var currentInheritedMark: UInt32 = 0
        var materials: [MaterialDraw] = []
        var backdropBlurCount = 0

        // Publish normalized glyph pages and image texel edges in the renderer's origin/size ABI.
        var glyphFixups: [GlyphUVFixup] = []
        if publishHitGeometry { swap(&glyphFixups, &paintGlyphFixups) }
        // Zero denotes a padded icon. Positive values are the vertical phase of a native text mask.
        var motionGlyphMasks: [SIMD3<Float>: Float] = [:]
        var imageFixups: [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)] = []

        func closeLayer(start: Int, surfaceStart: Int) {
            let count = instances.count
            let layerOpacity: Float = start < count ? instances[start].fill.w : 1.0
            foldEndLayer(instances: &instances, surfaces: &newSurfaces, marks: &marks,
                         start: start, surfaceStart: surfaceStart)
            // Folding a single draw removes its preceding layer marker.
            // Keep the pending atlas conversion and loop slots attached to the surviving draw.
            if instances.count < count && count == start + 2 {
                if glyphFixups.last?.index == start + 1 { glyphFixups[glyphFixups.count - 1].index = start }
                if imageFixups.last?.index == start + 1 { imageFixups[imageFixups.count - 1].index = start }
                cyclePaint.layerFolded(start: start, opacity: layerOpacity)
            }
        }

        let hasLiveTracks = paintLiveStore.trackLen > 0
        let canHover = hasLiveTracks || hoveredPath != nil || (focusVisible && focusedPath != nil)
            || (pointerPosition.x > -9000 && pointerPosition.y > -9000)
        let canPress = pressedPath != nil || inputMachines.secondaryCapture.isHeld || pressedTint != nil
            || (pressedKey != nil && pressedPointerInside)
        var groupHoverChecker: GroupHoverContext?
        func resolveNodeHoverFrac(_ n: UnsafePointer<FlatNode>, el: UnsafePointer<El<State>>, inert: Bool) -> Float {
            let nid = n.pointee.nodeId
            if !canHover || inert || exitingIds.contains(nid) { return 0.0 }
            // Every hover track has a synced owner, including an outgoing fade.
            // A synced owner without a track rests at zero.
            if lastHoverTargetById[nid] != nil {
                guard hasLiveTracks else { return 0 }
                return (paintLiveStore.get(Runtime.hoverTrackId(nid), Runtime.hoverProp) ?? 0).clamped(to: 0...1)
            }
            if el.pointee.isHoverGroup || el.pointee.hoverGroupShare != nil {
                if groupHoverChecker == nil { groupHoverChecker = makeGroupHoverPredicate() }
                return groupHoverChecker!(n.pointee) ? 1.0 : 0.0
            }
            return hoveredPath == n.pointee.path ? 1.0 : 0.0
        }

        var nodeOwnOpacityById: [NodeId: Float] = [:]
        var loopSamples: [NodeId: LoopSampleResult] = [:]
        var nodeHoverFracById: [NodeId: Float] = [:]
        var nodePressById: [NodeId: (color: Color?, frac: Float)] = [:]
        typealias InteractionScope = (inert: Bool, group: Float, press: (color: Color?, frac: Float))
        func collectHoverAndOwnOpacity(_ n: UnsafePointer<FlatNode>, el: UnsafePointer<El<State>>, scope: InteractionScope) -> InteractionScope {
            let effInert = scope.inert || el.pointee.isInert
            let nid = n.pointee.nodeId
            if let parent = presentedById[nid]?.parent, exitingIds.contains(parent) { exitingIds.insert(nid) }
            var liveOp: Float? = nil
            var liveRect: MotionRect? = nil
            for b in el.pointee.liveBindings {
                let lnid = NodeId.hash("live:\(n.pointee.path):\(b.target)")
                if b.target == .opacity, let v = paintLiveStore.get(lnid, Props.OPACITY) { liveOp = v }
                else if b.target == .rect, let r = paintLiveStore.get(lnid, Props.RECT) { liveRect = r }
            }
            let baseSize = (liveRect ?? presentedById[nid]?.rect ?? n.pointee.targetRect).size
            let loop = loopRuntime.tracks[nid] == nil ? nil : sampleLoopPresentation(id: nid, nodeSize: baseSize, wallNow: currentTime)
            if let loop { loopSamples[nid] = loop }
            let loopOp = loop?.opacity ?? 1.0
            let groupFactor = resolveGroupOpacityFactor(
                nodeId: nid, group: el.pointee.groupOpacity, nodePath: n.pointee.path,
                inheritedGroupFrac: scope.group, sampledRest: paintScene.get(nid, Props.GROUP_REST)
            )
            let ownOp = ((liveOp ?? presentedById[nid]?.opacity ?? el.pointee.opacity) * groupFactor * loopOp).clamped(to: 0...1)
            let ownHoverFrac = resolveNodeHoverFrac(n, el: el, inert: effInert)
            let ownPress: (color: Color?, frac: Float) = {
                if let pc = el.pointee.pressColor {
                    let isPressedNode = isNodePressedVisually(path: n.pointee.path, effectiveInert: effInert || exitingIds.contains(nid))
                    let frac = (paintLiveStore.get(Runtime.pressTrackId(nid), Runtime.pressProp) ?? (isPressedNode ? 1.0 : 0.0)).clamped(to: 0...1)
                    return (pc, frac)
                }
                return scope.press
            }()
            if ownOp != 1 || el.pointee.opacity != 1 { nodeOwnOpacityById[nid] = ownOp }
            if ownHoverFrac != 0 { nodeHoverFracById[nid] = ownHoverFrac }
            if ownPress.color != nil && ownPress.frac != 0 { nodePressById[nid] = ownPress }

            let isGroupScope = el.pointee.isHoverGroup || el.pointee.hoverBg != nil || el.pointee.hoverGroupShare != nil
            return (effInert, isGroupScope ? ownHoverFrac : scope.group, ownPress)
        }
        let hasGroupFades = !elSliceRenderState.groupFadeIds.isEmpty
        let hasGroupOpacity = topology.hasGroupOpacity || hasGroupFades
        // Group opacity follows the current parent in paint order. Raised or dissolving
        // branches can draw out of order or inspect children before the first child paints.
        let needsInteractionPrepass = (hasGroupOpacity && hasRaised) || (topology.hasPressColor && (canPress || hasLiveTracks))
            || !topology.dissolveIndices.isEmpty || !loopRuntime.tracks.isEmpty || !exitingIds.isEmpty
        if needsInteractionPrepass {
            var pending: [(slot: Int, scope: InteractionScope)] = []
            for root in topology.roots.reversed() { pending.append((root, (false, 0, (nil, 0)))) }
            flatNodes.withUnsafeBufferPointer { mountedNodes in
                exitNodesSnapshot.withUnsafeBufferPointer { exitNodes in
                    while let (slot, parent) = pending.popLast() {
                        let nodePtr = slot >= 0 ? (mountedNodes.baseAddress! + slot) : (exitNodes.baseAddress! + (~slot))
                        let scope = nodePtr.pointee.element.withValuePointer { elPtr in
                            collectHoverAndOwnOpacity(nodePtr, el: elPtr, scope: parent)
                        }
                        for child in topology.children(at: slot).reversed() { pending.append((child, scope)) }
                    }
                }
            }
        }

        let hasBrightnessTracks = paintStore.hasTracks(for: brightnessProp)
        /// Composed brightness for this node's own paint and its subtree (`build.rs`'s
        /// `eff_brightness`, inherited through `InhCold::brightness`).
        func paintNodeBrightness(_ n: UnsafePointer<FlatNode>, parent: Float, inert: Bool) -> Float {
            let nid = n.pointee.nodeId
            guard n.pointee.el.runtimeExtraCount > 0 || (hasBrightnessTracks && paintStore.has(nid, brightnessProp)) else {
                return parent
            }
            return n.pointee.element.withValuePointer { elPtr in
                let flatFocus = elPtr.pointee.focusWithinFlat && isFocusWithin(n.pointee.path)
                return paintBrightness(nid: nid, el: elPtr.pointee, parent: parent, flatFocusWithin: flatFocus) {
                    needsInteractionPrepass ? (nodeHoverFracById[nid] ?? 0)
                        : resolveNodeHoverFrac(n, el: elPtr, inert: inert || elPtr.pointee.isInert)
                }
            }
        }
        // Only direct children participate in a dissolve. Scratch indices retain filtered scene order.
        hasDissolve = !topology.dissolveIndices.isEmpty
        var dissolveParentIds: Set<NodeId> = []
        if hasDissolve {
            var scratch = [Bool](repeating: false, count: topology.order.count)
            for index in topology.dissolveIndices {
                let parent = renderNode(topology.order[index])
                for slot in topology.children(of: parent) {
                    let child = renderNode(slot)
                    guard !child.el.isRaised else { continue }
                    let opacity = nodeOwnOpacityById[child.nodeId] ?? child.el.opacity
                    if opacity > 0.001 && opacity < 1 {
                        scratch[index] = true
                        dissolveParentIds.insert(parent.nodeId)
                        break
                    }
                }
            }
            dissolveScratch = scratch
        } else {
            dissolveScratch.removeAll(keepingCapacity: true)
        }

        let hasPresenceFlights = !activeFlightIds.isEmpty || !launchedFlightIds.isEmpty || !unclippedMatchedFlightIds.isEmpty
        let initialClipPt = MotionRect(left: 0, top: 0, right: viewport.x, bottom: viewport.y)
        let rootClip = RenderClipState(rectPt: initialClipPt, clipPx: NO_CLIP, fade: .zero)
        let materialMode = MaterialMode.launchMode
        let useNativeMaterials = nativeMaterials && materialMode != .fallback
        let reducedTransparency = cxSettings.systemReducedTransparency
        var frameFadeStops: SIMD2<Float> = .zero
        var savedNodeStates: [NodeId: SavedRaisedNodeState] = [:]
        var collectedRaisedNodes: [(slot: Int, offset: Int, parentScope: RenderHitScope?)] = []
        var raisedRanges: [(offset: Int, indices: Range<Int>)] = []

        func subtreeContains(_ node: FlatNode, where predicate: (FlatNode) -> Bool) -> Bool {
            if predicate(node) { return true }
            var pending = Array(topology.children(of: node).reversed())
            while let slot = pending.popLast() {
                let child = renderNode(slot)
                if predicate(child) { return true }
                pending.append(contentsOf: topology.children(of: child).reversed())
            }
            return false
        }

        let scaledAnimNow = cxSettings.scaledTime(at: now)
        func hasLiveAnimatedIconOnNode(_ n: UnsafePointer<FlatNode>, el: UnsafePointer<El<State>>) -> Bool {
            guard !reducedMotion, textSystem.hasAnimatedIcons else { return false }
            let nid = n.pointee.nodeId
            if let controlled = controlledIconAnimLive(nodeId: nid, el: el.pointee, icons: el.pointee.iconPayload.map { [$0.0] } ?? [], at: scaledAnimNow) {
                return controlled
            }
            if let (svg, _) = el.pointee.iconPayload {
                let mountT = iconMountTime(node: nid, icon: svg, fallback: scaledAnimNow)
                if textSystem.iconAnimLive(svg, at: scaledAnimNow, mountTime: mountT) {
                    return true
                }
            }
            if let shaped = nodeTextLayouts[nid]?.box.shaped {
                for chip in shaped.pillChips {
                    if let svg = chip.icon,
                       textSystem.iconAnimLive(svg, at: scaledAnimNow, mountTime: iconMountTime(node: nid, icon: svg, fallback: scaledAnimNow)) {
                        return true
                    }
                }
                for inline in shaped.inlineIcons {
                    if let svg = inline.icon,
                       textSystem.iconAnimLive(svg, at: scaledAnimNow, mountTime: iconMountTime(node: nid, icon: svg, fallback: scaledAnimNow)) {
                        return true
                    }
                }
            }
            return false
        }

        @inline(never)
        func hasDynamicInSubtree(_ node: FlatNode) -> Bool {
            subtreeContains(node) { n in
                presentedById[n.nodeId]?.isMoving == true
                || loopSamples[n.nodeId] != nil
                || exitingIds.contains(n.nodeId)
                || activeTextFlights.contains(where: {
                    $0.targetNodeId == n.nodeId || FlightSelector.selects($0.state.sourceKey, path: n.path, key: n.key)
                })
                || (!selectableRanges.isEmpty && selectableRanges[n.path] != nil)
                || (!markedPaths.isEmpty && markedPaths.contains(n.path))
                || n.el.isSecure
                || (n.el.handlers.editLens?.get(state).isSecure == true)
                || (n.el.handlers.editLens != nil && focusedPath == n.path)
                || caretBlinkMachine.isTargetNode(n.nodeId)
                || !n.el.liveBindings.isEmpty
                || n.el.pixelsPayload != nil
                || n.el.surfacePayload != nil
                || n.el.runtimeExtra(RenderExtrasKey.effectSpec) != nil
                || n.el.runtimeExtra("systemMaterial") != nil
                || n.el.backdropBlur > 0
                || (n.el.elementShader.map { $0.usesClock || $0.hasLive } ?? false)
                || withUnsafePointer(to: n) { nPtr in
                    nPtr.pointee.element.withValuePointer { hasLiveAnimatedIconOnNode(nPtr, el: $0) }
                }
            }
        }

        func hasLiveTextInSubtree(_ node: FlatNode) -> Bool {
            subtreeContains(node) { $0.el.liveText != nil }
        }

        func emitTextBackdropsAndPills(
            nodeId: NodeId,
            shaped: ShapedText,
            textLeft: Float,
            textTop: Float,
            sc: Vec2,
            rasterScale: Float,
            localOpacity: Float,
            spanRadius: Float,
            defaultTextColor: Color,
            clipEdges: SIMD4<Float>,
            fade: SIMD4<UInt32>,
            rotated: Bool,
            restingImage: Bool = false,
            cullY: (Float, Float)? = nil
        ) {
            for (bgRect, bgColor) in shaped.backgrounds {
                let c = premulSIMD4(bgColor, opacity: localOpacity, srgb: srgbBlend)
                if c.w <= 0.0005 { continue }
                // Window text culling (P2-21): skip span backgrounds outside the shown band unless rotated/cached.
                if let (lo, hi) = cullY {
                    let by = (textTop + bgRect.y * sc.y) * scale
                    let bh = bgRect.w * sc.y * scale
                    if by + bh < lo || by > hi { continue }
                }
                let r = min(max(0, spanRadius), bgRect.w * 0.5) * min(sc.x, sc.y) * scale
                instances.append(RenderInstance(
                    rect: SIMD4<Float>(
                        (textLeft + bgRect.x * sc.x) * scale,
                        (textTop + bgRect.y * sc.y) * scale,
                        bgRect.z * sc.x * scale,
                        bgRect.w * sc.y * scale
                    ),
                    radii: SIMD4<Float>(repeating: r),
                    fill: c,
                    border: .zero,
                    params: SIMD4<Float>(0, KIND_RECT, 0, 1.0),
                    uv: .zero,
                    clip: clipEdges,
                    fade: fade
                ))
                marks.append(0)
            }
            for chip in shaped.pillChips {
                let chipFill = premulSIMD4(
                    chip.background ?? Color(r: 0.22, g: 0.25, b: 0.32, a: 0.22),
                    opacity: localOpacity,
                    srgb: srgbBlend
                )
                let ringCol = chip.ring.map { premulSIMD4($0.color, opacity: localOpacity, srgb: srgbBlend) } ?? .zero
                let ringW = (chip.ring?.width ?? 0) * scale
                instances.append(RenderInstance(
                    rect: SIMD4<Float>(
                        (textLeft + chip.rect.x * sc.x) * scale,
                        (textTop + chip.rect.y * sc.y) * scale,
                        chip.rect.z * sc.x * scale,
                        chip.rect.w * sc.y * scale
                    ),
                    radii: SIMD4<Float>(repeating: chip.cornerRadius * min(sc.x, sc.y) * scale),
                    fill: chipFill,
                    border: ringCol,
                    params: SIMD4<Float>(ringW, KIND_RECT, 0, 1.0),
                    uv: .zero,
                    clip: clipEdges,
                    fade: fade
                ))
                marks.append(0)
                if let svg = chip.icon, let rect = chip.iconRect {
                    emitMask(svg, rect: rect, color: chip.iconColor ?? defaultTextColor)
                }
            }
            for inline in shaped.inlineIcons {
                if let img = inline.image, img.width > 0, img.height > 0 {
                    let rawBox = deviceRect(inline.rect)
                    let box = PixelSnap.inlineImageRect(
                        at: SIMD2<Float>(rawBox.x, rawBox.y),
                        drawn: SIMD2<Float>(rawBox.z, rawBox.w),
                        size: SIMD2<Float>(Float(img.width), Float(img.height)),
                        resting: restingImage
                    )
                    let region = imagePacker.insert(img)
                    let uv = region.edges
                    let radius = min(inline.cornerRadius * min(sc.x, sc.y) * scale, min(box.z, box.w) / 2)
                    imageFixups.append((instances.count, uv, Float(img.width), Float(img.height)))
                    instances.append(RenderInstance(rect: box, radii: SIMD4(repeating: radius),
                        fill: SIMD4(repeating: localOpacity), params: SIMD4(Float(region.page), KIND_IMAGE, 0, 1), uv: uv, clip: clipEdges, fade: fade))
                    marks.append(0)
                } else if let svg = inline.icon {
                    emitMask(svg, rect: inline.rect, color: inline.color ?? defaultTextColor)
                }
            }

            func deviceRect(_ rect: SIMD4<Float>) -> SIMD4<Float> {
                SIMD4((textLeft + rect.x * sc.x) * scale, (textTop + rect.y * sc.y) * scale,
                      rect.z * sc.x * scale, rect.w * sc.y * scale)
            }
            func emitMask(_ svg: SVGIcon, rect: SIMD4<Float>, color: Color) {
                let pxSize = max(4, Int((min(rect.z, rect.w) * rasterScale * scale).rounded()))
                let dstRect = deviceRect(rect)
                let tint = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                if !reducedMotion, textSystem.iconKind(svg) == .animatedMono,
                   let anim = sampleAnimatedIcon(
                       svg,
                       nodeId: nodeId,
                       pixelSize: pxSize,
                       drawnSize: nil,
                       origin: SIMD2<Float>(dstRect.x, dstRect.y),
                       mirrored: false,
                       color: color,
                       opacity: localOpacity,
                       at: now
                   ) {
                    appendIcon(
                        anim.entry,
                        rect: dstRect,
                        ink: tint,
                        clip: clipEdges,
                        fade: fade,
                        rotated: rotated,
                        animatedRecord: anim.state == .finished ? nil : (nodeId, svg, pxSize, nil, false)
                    )
                    return
                }
                let entry = textSystem.glyphAtlas.rasterizeIcon(svg, pixelSize: pxSize)
                appendIcon(entry, rect: dstRect, ink: tint, clip: clipEdges, fade: fade, rotated: rotated)
            }
        }

        func appendIcon(_ entry: GlyphAtlas.Entry, rect: SIMD4<Float>, ink: SIMD4<Float>,
                        clip: SIMD4<Float>, fade: SIMD4<UInt32>, rotated: Bool = false,
                        turn: Float = 0, forceFiltered: Bool = false,
                        animatedRecord: (node: NodeId, icon: SVGIcon, pixelSize: Int, drawnSize: Float?, mirrored: Bool)? = nil,
                        rotationRecord: (node: NodeId, element: Int, path: String, baseTurn: Float)? = nil) {
            guard entry.uv != .zero else { return }
            let pixels = SIMD2(Float(entry.pixelSize.x), Float(entry.pixelSize.y))
            let near: (Float) -> Bool = { abs($0 - $0.rounded()) < 1.0 / 512 }
            let aligned = !rotated && !forceFiltered && abs(turn) < 1e-6 && near(rect.x) && near(rect.y)
                && abs(rect.z - pixels.x) < 1.0 / 512 && abs(rect.w - pixels.y) < 1.0 / 512
            var box = SIMD4(rect.x.rounded(), rect.y.rounded(), pixels.x, pixels.y)
            var uv = entry.uv
            if !aligned {
                // Linear filtering needs the transparent gutter around a moving, turned, or scaled mask.
                let texel = SIMD2(rect.z, rect.w) / pixels
                let du = (uv.z - uv.x) / pixels.x, dv = (uv.w - uv.y) / pixels.y
                box = rect + SIMD4(-texel.x, -texel.y, 2 * texel.x, 2 * texel.y)
                uv += SIMD4(-du, -dv, du, dv)
                if motionRasterGlyphs != nil { motionGlyphMasks[SIMD3(uv.x, uv.y, Float(entry.page))] = 0 }
            }
            let slotIndex = instances.count
            glyphFixups.append((slotIndex, uv, box.z, box.w, entry.page, !aligned))
            instances.append(RenderInstance(rect: box, radii: .zero, fill: ink, border: .zero,
                                            params: SIMD4(turn, KIND_GLYPH, 0, 1), uv: uv, clip: clip, fade: fade))
            marks.append(0)
            if let rec = animatedRecord {
                cyclePaint.recordIcon(
                    node: rec.node,
                    index: slotIndex,
                    icon: rec.icon,
                    pixelSize: rec.pixelSize,
                    drawnSize: rec.drawnSize,
                    origin: SIMD2<Float>(rect.x, rect.y),
                    mirrored: rec.mirrored,
                    aligned: aligned,
                    rect: box
                )
            }
            if let rot = rotationRecord {
                cyclePaint.recordRotation(
                    node: rot.node,
                    element: rot.element,
                    path: rot.path,
                    index: slotIndex,
                    baseTurn: rot.baseTurn,
                    rect: box,
                    uv: uv
                )
            }
        }

        var labelRasters = TextBoxGeometry.ScaledLabelRasters()
        var previousGlyphInk: SIMD4<Float>?
        var previousInkBucket: UInt8?
        func appendTextGlyph(_ source: PositionedGlyph, rect sourceRect: SIMD4<Float>, ink: SIMD4<Float>,
                             clip: SIMD4<Float>, fade: SIMD4<UInt32>, forceScaled: Bool,
                             outlineMode: FontSmoothing? = nil, desktopOutline: TextOutlineGroup? = nil,
                             lcdLayout: DisplaySubpixelLayout = .none, lcdFilter: LcdFilterMode = .box3,
                             lcdMask: Bool = false, styleMode: FontSmoothing? = nil) {
            let glyph: PositionedGlyph, rect: SIMD4<Float>
            if source.usesInkDilation && ink.w > 0 {
                if previousGlyphInk != ink {
                    previousGlyphInk = ink
                    previousInkBucket = GlyphAtlas.inkBucket(ink / ink.w, encoded: srgbBlend)
                }
                (glyph, rect) = textSystem.glyphAtlas.outlineInk(source, rect: sourceRect, bucket: previousInkBucket)
            } else {
                (glyph, rect) = (source, sourceRect)
            }
            if let outlineMode, let group = glyph.outlineGroup ?? desktopOutline {
                if outlineGeneration == nil { outlineGeneration = textSystem.glyphAtlas.withOutlineStore { $0.generation } }
                if lcdMask, !forceScaled, lcdLayout.isSubpixel, group.generation == outlineGeneration,
                   let sample = textSystem.glyphAtlas.lcdMask(
                       for: group, layout: lcdLayout, filter: lcdFilter, geometry: displayCtx.subpixelGeometry
                   ) {
                    // 2D non-stripe cached R8 atlas masks (modes 10/11/12) are packed 3× horizontally in
                    // [R, G, B] order, so the bitmap sampler reads them with `radii.x = 1.0` (horizontal RGB).
                    // Classic 1D stripes use `lcdLayout.abiCode` (`1` RGB, `2` BGR, `3` VRGB, `4` VBGR).
                    let sampledLayoutCode: Float = lcdLayout.is2DNonStripe ? 1.0 : lcdLayout.abiCode
                    glyphFixups.append((instances.count, sample.uv, rect.z, rect.w, sample.page, forceScaled))
                    instances.append(RenderInstance(rect: rect, radii: SIMD4(sampledLayoutCode, 0, 0, 0), fill: ink,
                        params: SIMD4(0, KIND_GLYPH, 0, textSystem.coverageExponent(ink, mode: outlineMode, srgbBlend: srgbBlend)),
                        uv: sample.uv, clip: clip, fade: fade))
                    marks.append(0)
                    usedLCD = true
                    return
                }
                if group.generation == outlineGeneration, group.appendInstances(into: &instances, marks: &marks, rect: rect, ink: ink,
                                     gamma: textSystem.coverageExponent(ink, mode: outlineMode, srgbBlend: srgbBlend),
                                     subpixelLayout: lcdLayout, lcdFilter: lcdFilter, clip: clip, fade: fade) {
                    usedOutlines = true
                    usedLCD = usedLCD || lcdLayout.isSubpixel
                    return
                }
            }
            let index = instances.count
            let image = colorGlyphImage(glyph)
            let uv: SIMD4<Float>, gamma: Float
            var lcd: Float = 0
            if let image {
                uv = image.region.edges
                gamma = 1
                imageFixups.append((index, image.region.edges, Float(image.pixelSize.x), Float(image.pixelSize.y)))
            } else {
                let sample: (uv: SIMD4<Float>, page: UInt16, gamma: Float)
                let ctLayout = glyph.hasLCDMask ? displayCtx.effectiveSubpixel(for: .clearType, dualSourceSupported: supportsLCDMasks()) : .none
                if glyph.hasLCDMask, !forceScaled, ink.w > 0, ctLayout.isHorizontal,
                   let rgb = textSystem.lcdMask(for: glyph, rect: rect, ink: SIMD4(ink.x / ink.w, ink.y / ink.w, ink.z / ink.w, ink.w), encoded: srgbBlend) {
                    sample = (rgb.uv, rgb.page, 1)
                    usedLCD = true
                    lcd = ctLayout.abiCode
                } else {
                    sample = textSystem.glyphMask(for: glyph, premultipliedInk: ink, encoded: srgbBlend, mode: styleMode ?? outlineMode)
                }
                uv = sample.uv
                gamma = sample.gamma
                if motionRasterGlyphs != nil, glyph.maskShiftY > 0 {
                    motionGlyphMasks[SIMD3(uv.x, uv.y, Float(sample.page))] = glyph.maskShiftY
                }
                glyphFixups.append((index, uv, rect.z, rect.w, sample.page, forceScaled))
            }
            instances.append(RenderInstance(
                rect: rect, radii: SIMD4(lcd, 0, 0, 0),
                fill: image == nil ? ink : SIMD4(repeating: ink.w), border: .zero,
                params: SIMD4(Float(image?.region.page ?? 0), image == nil ? KIND_GLYPH : KIND_IMAGE, 0, gamma),
                uv: uv, clip: clip, fade: fade
            ))
            marks.append(0)
        }

        /// Appends `El.textGradient` glyph draws (Render/TextFxPaint.swift) with their atlas fixups.
        func appendTextFx(_ draw: TextFxDraw, forceScaled: Bool) {
            if let page = draw.glyphPage {
                glyphFixups.append((instances.count, draw.instance.uv, draw.instance.rect.z, draw.instance.rect.w, page, forceScaled))
            } else if let edges = draw.imageEdges {
                imageFixups.append((instances.count, edges, draw.imageSize.x, draw.imageSize.y))
            }
            instances.append(draw.instance)
            marks.append(0)
        }
        /// Inserts `El.textShadow` / `El.textStroke` passes at `start`, behind the text's fills.
        func spliceTextFx(_ draws: [TextFxDraw], at start: Int, glyphFixupStart: Int, imageFixupStart: Int, forceScaled: Bool) {
            guard !draws.isEmpty, start <= instances.count else { return }
            let n = draws.count
            for i in glyphFixupStart..<glyphFixups.count where glyphFixups[i].index >= start { glyphFixups[i].index += n }
            for i in imageFixupStart..<imageFixups.count where imageFixups[i].index >= start { imageFixups[i].index += n }
            var glyphFix: [GlyphUVFixup] = []
            var imageFix: [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)] = []
            for (k, d) in draws.enumerated() {
                if let page = d.glyphPage {
                    glyphFix.append((start + k, d.instance.uv, d.instance.rect.z, d.instance.rect.w, page, forceScaled))
                } else if let edges = d.imageEdges {
                    imageFix.append((start + k, edges, d.imageSize.x, d.imageSize.y))
                }
            }
            glyphFixups.insert(contentsOf: glyphFix, at: min(glyphFixupStart, glyphFixups.count))
            imageFixups.insert(contentsOf: imageFix, at: min(imageFixupStart, imageFixups.count))
            instances.insert(contentsOf: draws.map(\.instance), at: start)
            marks.insert(contentsOf: repeatElement(0, count: n), at: min(start, marks.count))
        }

        #if DEBUG
        // Leave the unoptimized geometry stack frame before invoking the font rasterizer.
        var pendingTextPaint: (() -> Void)?
        #endif

        // Publish resting geometry without running the material painter for clipped boxes
        // and plain fills. Their children still paint with inherited snapping.
        let canProjectGeometry = publishHitGeometry && !hasRaised && !hasHolds && !hasPresenceFlights
            && !hasAnimatedTracks && !canPress && !forceFocusRings && growthRows.isEmpty
            && activeTextFlights.isEmpty && !needsInteractionPrepass && exitingIds.isEmpty

        let hasFrameGrowthSnapOffsets = !slice2State.frameGrowthSnapOffsetsY.isEmpty
        @inline(__always)
        func nodeGrowthSnapOffsetY(_ nodePtr: UnsafePointer<FlatNode>) -> Float {
            let base = nodePtr.pointee.growthRowProjectionY + nodePtr.pointee.growthContentShiftY
            return hasFrameGrowthSnapOffsets
                ? base + (slice2State.frameGrowthSnapOffsetsY[nodePtr.pointee.nodeId] ?? 0)
                : base
        }

        // Sticky constraints use the presented bounds of scroll ancestors, before their own
        // sticky displacement. A sampled local offset does not move the constraint box.
        func stickyShiftAtPresentation(_ node: UnsafePointer<FlatNode>, rect: MotionRect, parent: Vec2,
                                       localOffset: Vec2, inheritedScale: Vec2) -> Vec2 {
            let id = node.pointee.nodeId
            let offset: Vec2 = paintStore.get(id, Props.OFFSET) ?? .zero
            let undo = Vec2(-(offset.x + localOffset.x) * inheritedScale.x,
                            -(offset.y + localOffset.y) * inheritedScale.y)
            let constraint = rect.offsetBy(undo)
            return computeStickyShift(nodeIndex: node.pointee.index, parentStickyShift: parent, nodes: flatNodes,
                rectOf: { $0.nodeId == id ? constraint : beforeSticky[$0.index] ?? $0.targetRect }).shift
        }

        @inline(never)
        func projectGeometry(
            _ slot: Int, _ nodePtr: UnsafePointer<FlatNode>, _ elPtr: UnsafePointer<El<State>>, _ p: Presented,
            _ context: inout PaintContext, isLeaf: Bool
        ) -> Bool {
            let depth = context.hitDepth + 1
            var snap = context.snap
            var stickyShift = context.stickyShift
            let id = nodePtr.pointee.nodeId
            guard nodePtr.pointee.enclosingScrollIndex != nil, context.clip.viewportApplies,
                  !context.inCache, !context.rotated, !context.dissolve, context.scaleMotion == .still,
                  context.transform.scale == Vec2(1, 1), context.transform.anchor == context.transform.anchorTo,
                  context.transform.stillScale == 1, p.phase == .present, !p.isMoving,
                  p.scale == Vec2(1, 1), p.rotate == 0, p.blur == 0, p.opacity == 1,
                  p.revealClip == nil, p.mask.isNone else { return false }
            // Rigid self containment and paint-only offset snapping resolve in the full header.
            guard !context.snap.carriesRigidSnap, !elPtr.pointee.paintContainsSelf,
                  (paintStore.get(id, Props.OFFSET) ?? .zero) == .zero else { return false }
            let base = p.rect.offsetBy(Vec2(context.transform.dx, context.transform.dy))
            var rect = base.offsetBy(context.stickyShift)
            let clip = context.clip.clipPx
            let plainBox = nodePtr.pointee.paintTraits.contains(.plainBox)
            let clipMisses = clip.z < clip.x - 1 || clip.w < clip.y - 1 || clip.z < -1 || clip.w < -1
                || clip.x > Float(widthPx) + 1 || clip.y > Float(heightPx) + 1
            let paintsBox = plainBox && (!isLeaf || (!clipMisses
                && rect.bottom * scale >= max(0, clip.y) - 2 && rect.top * scale <= min(Float(heightPx), clip.w) + 2))
            if !plainBox {
                // Match TextRasterWindow.expanded, allowing padding in either direction.
                // Visible leaves retain their own pixel-snap glide bookkeeping.
                let margin = 2 * max(0, elPtr.pointee.textStyle.size, elPtr.pointee.textStyle.lineHeight ?? 0) + abs(elPtr.pointee.layout.padding.top) + 3 / scale
                guard rect.bottom + margin < max(0, clip.y) / scale ||
                        rect.top - margin > min(Float(heightPx), clip.w) / scale else { return false }
            }
            if let fp = focusedPath, nodePtr.pointee.path == fp || elPtr.pointee.focusRingColor != nil {
                return false
            }
            guard elSliceRenderState.scaleSettles[id] == nil, !elSliceRenderState.groupFadeIds.contains(id),
                  !isActiveVirtualPath(nodePtr.pointee.path),
                  !dissolveParentIds.contains(id), !flightTargets.contains(id), !flightSources.contains(id)
            else { return false }
            let inert = context.inert || elPtr.pointee.isInert
            guard !matchesAuthoredKey(hoveredKey, nodePtr.pointee.key),
                  resolveNodeHoverFrac(nodePtr, el: elPtr, inert: inert) == 0 else { return false }
            let parentScope = context.element != nil ? hitScopesByDepth[depth - 1] : RenderHitScope()
            guard parentScope.turn == nil, !parentScope.exiting else { return false }
            // Distant leaves need no downstream snap state. Composite and faded boxes retain
            // their layer setup, including scopes which might paint a visible child.
            var childClip = context.clip
            if nodePtr.pointee.isSticky {
                childClip.fadeWidth.x = childClip.withoutScrollWidth.x
                childClip.fadeOrigin.x = childClip.withoutScrollOrigin.x
                childClip.fade = packFade(width: childClip.fadeWidth, origin: childClip.fadeOrigin, clip: clip)
            }
            let preEdges = PixelSnap.edgesPx(rect, scale: scale)
            let preDrawClip = childClip.clipPx
            let inPreDrawBand = !clipMisses
                && (nodePtr.pointee.isSticky
                    || (preEdges.w >= max(0, preDrawClip.y) - 2 && preEdges.y <= min(Float(heightPx), preDrawClip.w) + 2
                        && preEdges.z >= max(0, preDrawClip.x) - 2 && preEdges.x <= min(Float(widthPx), preDrawClip.z) + 2))
            if !isLeaf || paintsBox {
                guard (!inPreDrawBand || (childClip.fadeWidth == .zero && childClip.fade == .zero)),
                      context.opacity == 1, snap.layer == 0, paintScene.rest(id) == nil
                else { return false }
                // A rectangular cut through a rounded corner requires a separate layer.
                // Plain containers can otherwise carry the inherited mask unchanged or
                // reduce it to a rectangular clip when it lies in a central strip.
                if childClip.roundedMask != nil {
                    trimCentralStrip(&childClip.roundedMask, clip: &childClip.clipPx)
                    if let mask = childClip.roundedMask?.rect {
                        guard intersectClipRects(childClip.clipPx, mask) == mask else { return false }
                        childClip.clipPx = mask
                    }
                }
            }

            currentInheritedMark = elPtr.pointee.elMark ?? currentInheritedMark
            let nodeIndex = nodePtr.pointee.index
            let nodePath = nodePtr.pointee.path
            if hasSticky { beforeSticky[nodeIndex] = base }
            if nodePtr.pointee.isSticky, nodePtr.pointee.enclosingHScrollIndex != nil, nodeIndexById[id] != nil {
                stickyShift = stickyShiftAtPresentation(nodePtr, rect: base, parent: context.stickyShift,
                                                       localOffset: .zero, inheritedScale: Vec2(1, 1))
                rect = base.offsetBy(stickyShift)
            }
            if stickyShift != .zero { stuckShiftsByPath[nodePath] = stickyShift }
            newPresentedRects.record(rect, at: nodeIndex, path: nodePath)
            newPresentedScales.record(at: nodeIndex, path: nodePath, id: id, scale: Vec2(1, 1), motion: .still)
            if let parent = p.parent, !newRectSpringingById.isEmpty, newRectSpringingById[parent] == true {
                newRectSpringingById[id] = true
            }
            if hasGroupOpacity && (elPtr.pointee.isHoverGroup || elPtr.pointee.hoverBg != nil || elPtr.pointee.hoverGroupShare != nil) { context.groupHover = 0 }
            let order = newElements.count
            let parentClip = Self.screenClipOfParent(inheritedClip: parentScope.localClip, ancestorTurn: nil,
                                                      outerTurnClip: parentScope.outerClip, localTurnClip: parentScope.localClip)
            newHitGeometries.record(HitGeometry(
                paintOrder: order, rect: rect, clipRect: parentScope.localClip ?? rect,
                outerClip: parentScope.outerClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt,
                turn: nil, opacity: parentScope.opacity, isExiting: false,
                hasVisualBlocker: elPtr.pointee.blocksHits(fill: elPtr.pointee.background, border: p.border.map(Color.init) ?? elPtr.pointee.borderColor),
                isInteractiveBlocker: elPtr.pointee.blocksInteractiveHits, parentScreenClip: parentClip
            ), at: nodeIndex, path: nodePath)
            if depth == hitScopesByDepth.count { hitScopesByDepth.append(parentScope) } else { hitScopesByDepth[depth] = parentScope }
            let carried = paintCarriedScroll(nodePtr)
            newElements.append(PaintedElement(
                slot: slot, parentIndex: context.element,
                rect: rect, visible: intersectRects(rect, parentClip ?? initialClipPt),
                opacity: parentScope.opacity, scale: 1,
                blur: parentScope.reportedBlur, radius: abs(p.corners.topLeft), fill: elPtr.pointee.background, liveTextColor: nil,
                hover: 0, press: 0, scrolled: carried, carried: carried,
                stuck: abs(stickyShift.y) >= abs(stickyShift.x) ? stickyShift.y : stickyShift.x,
                focusAllowed: !inert, focused: false, focusVisible: false, inert: inert, moving: false, exiting: false
            ))
            let drawClip = childClip.clipPx
            let edges = PixelSnap.edgesPx(rect, scale: scale)
            let inDrawBand = !clipMisses
                && edges.w >= max(0, drawClip.y) - 2 && edges.y <= min(Float(heightPx), drawClip.w) + 2
                && edges.z >= max(0, drawClip.x) - 2 && edges.x <= min(Float(widthPx), drawClip.z) + 2
            let nodeSticky = Vec2(stickyShift.x - context.stickyShift.x, stickyShift.y - context.stickyShift.y)
            if !inDrawBand && parentScope.blur == 0 {
                kitHooks.unseenPresence.recordFrameNode(
                    p, visible: false, inView: false, geometricallyInView: false,
                    inhOpacity: parentScope.opacity, drawn: rect, ownStickyShift: nodeSticky
                )
            } else {
                kitHooks.unseenPresence.recordNativeFrameNode(p, rect: rect, drawn: rect, scale: Vec2(1, 1), turn: nil,
                    localClip: parentScope.localClip, screenClip: parentClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt,
                    margin: 2 / scale + 3 * parentScope.blur, bypassClip: false, opacity: parentScope.opacity, sticky: nodeSticky)
            }

            childClip.rectPt = intersectRects(childClip.rectPt, rect)
            if !isLeaf || paintsBox {
                snap.grow(nodeGrowthSnapOffsetY(nodePtr))
                if nodePtr.pointee.isSticky {
                    let dySticky = stickyShift.y - context.stickyShift.y
                    snap.scroll(0, by: stickyShift.x - context.stickyShift.x)
                    snap.scroll(1, by: dySticky)
                    if dySticky != 0 { snap.snapPhasePx = 0 }
                }
                let canSnap = !snap.off && elPtr.pointee.isPixelSnapEnabled
                // Off-screen boxes skip pixel-snap glides (matching upstream `build.rs:443-463`).
                let (paintedEdges, parent) = (canSnap && inDrawBand)
                    ? pixelSnapGlides.atRest(id: id, r: edges, rigid: snap.rigidPixels(scale: scale), parent: snap.parent)
                    : (edges, nil)
                if paintsBox, inDrawBand, elPtr.pointee.background.a > 0.001,
                   paintedEdges.w >= max(0, drawClip.y) - 2, paintedEdges.y <= min(Float(heightPx), drawClip.w) + 2,
                   paintedEdges.z >= max(0, drawClip.x) - 2, paintedEdges.x <= min(Float(widthPx), drawClip.z) + 2 {
                    let deviceRect = SIMD4(paintedEdges.x, paintedEdges.y,
                                           max(0, paintedEdges.z - paintedEdges.x), max(0, paintedEdges.w - paintedEdges.y))
                    let corners = p.corners
                    let radii = SIMD4(corners.topLeft, corners.topRight, corners.bottomRight, corners.bottomLeft) * scale
                    let fade = childClip.roundedMask.map { mask in
                        SIMD4<UInt32>(0, 0, 0, packClipRadii(clip: mask.rect, radii: mask.radii))
                    } ?? .zero
                    instances.append(RenderInstance(rect: deviceRect, radii: radii,
                        fill: plainFill(elPtr.pointee.background, opacity: 1, srgb: srgbBlend), border: .zero,
                        params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: drawClip, fade: fade))
                    marks.append(currentInheritedMark)
                }
                let previousRigid = snap.rigid
                snap.off = !canSnap
                snap.steps = snap.steps || elPtr.pointee.motionSnapsEnabled
                if let origin = elPtr.pointee.paintContain { snap.containAt(SIMD2(origin.x, origin.y)) }
                snap.scroll(1, by: nodePtr.pointee.virtualWindowSnapOriginY)
                snap.scroll(0, by: -nodePtr.pointee.scrollShift.x)
                snap.scroll(1, by: -nodePtr.pointee.scrollShift.y)
                if elPtr.pointee.layout.scrollAxes.contains(.vertical) {
                    snap.snapPhasePx += advanceSnapPhase(for: nodePtr.pointee, drawnY: nodePtr.pointee.scrollShift.y, scale: scale)
                }
                snap.parent = parent != nil && snap.rigid == previousRigid && PixelSnap.frames(elPtr.pointee, effectiveFill: elPtr.pointee.background, effectiveBorder: p.border.map(Color.init)) ? parent : nil
            }
            if !isLeaf {
                context.clip = childClip
                context.inert = inert
                context.snap = snap
                context.stickyShift = stickyShift
                context.element = order
                context.hitDepth = depth
            }
            return true
        }

        @inline(never)
        func paintNodeHeader(
            _ slot: Int, _ nodePtr: UnsafePointer<FlatNode>, elPtr: UnsafePointer<El<State>>, effectiveRotate: Float, presented: Presented?, loop: LoopSampleResult?,
            parentClip inheritedClip: RenderClipState,
            snap: inout PixelSnap.Inherit,
            stickyShift: inout Vec2,
            inheritedInert: Bool,
            groupHover: inout Float,
            parentOpacity: Float,
            enclosingLayerOpacity: Float = 1,
            inheritedTransform: PresentedTransform,
            parentIsDissolve: Bool,
            parentScaleMotion: PaintScaleMotion,
            parentElementIndex: Int?,
            hitDepth: Int,
            parentInCache: Bool = false,
            parentIsRotated: Bool = false,
            brightness: Float = 1
        ) -> PaintHeader {
            let nid = nodePtr.pointee.nodeId
            let hasExtras = elPtr.pointee.runtimeExtraCount > 0
            currentInheritedMark = elPtr.pointee.elMark ?? currentInheritedMark
            var parentClip = inheritedClip
            if let edge = elPtr.pointee.stickyConfig?.edge {
                let slot: Int
                switch edge {
                case .left: slot = 0
                case .top: slot = 1
                case .bottom: slot = 3
                }
                parentClip.fadeWidth[slot] = parentClip.withoutScrollWidth[slot]
                parentClip.fadeOrigin[slot] = parentClip.withoutScrollOrigin[slot]
                parentClip.fade = packFade(width: parentClip.fadeWidth, origin: parentClip.fadeOrigin, clip: parentClip.clipPx)
            }
            let geom = paintHeaderResolveGeometryAndStyle(
                nodePtr: nodePtr,
                el: elPtr.pointee,
                presented: presented,
                loop: loop,
                parentClipRectPt: parentClip.rectPt,
                snap: snap,
                stickyShift: &stickyShift,
                inheritedInert: inheritedInert,
                groupHover: &groupHover,
                parentOpacity: parentOpacity,
                inheritedTransform: inheritedTransform,
                parentScaleMotion: parentScaleMotion,
                scale: scale,
                now: now,
                hasSticky: hasSticky,
                hasHolds: hasHolds,
                hasAnimatedTracks: hasAnimatedTracks,
                hasGroupFades: hasGroupFades,
                hasGroupOpacity: hasGroupOpacity,
                needsInteractionPrepass: needsInteractionPrepass,
                canPress: canPress,
                publishHitGeometry: publishHitGeometry,
                isExitingSlot: !topology.exitingSlot.isEmpty && topology.exitingSlot[nid] != nil,
                paintLiveStore: paintLiveStore,
                paintStore: paintStore,
                paintScene: paintScene,
                presentedById: presentedById,
                paintMotion: paintMotion,
                exitingIds: exitingIds,
                nodeHoverFracById: nodeHoverFracById,
                nodeOwnOpacityById: nodeOwnOpacityById,
                nodePressById: nodePressById,
                hasLiveAnimatedIcon: { hasLiveAnimatedIconOnNode(nodePtr, el: elPtr) },
                anchorLookup: { key in renderNodes.first(where: { $0.key == key }) ?? flatNodes.first(where: { $0.key == key }) },
                resolveNodeHoverFrac: { nPtr, elPtr, inertFlag in
                    resolveNodeHoverFrac(nPtr, el: elPtr, inert: inertFlag)
                },
                beforeSticky: &beforeSticky,
                newPresentedRects: &newPresentedRects,
                newPresentedScales: &newPresentedScales,
                newRectSpringingById: &newRectSpringingById,
                newSeenMatched: &newSeenMatched
            )
            let subtreeDynamic = geom.subtreeDynamic
            let liveOpacity = geom.liveOpacity
            let liveTextColor = geom.liveTextColor
            let liveBorderColor = geom.liveBorderColor
            let liveShadowColor = geom.liveShadowColor
            let liveGradientTop = geom.liveGradientTop
            let liveGradientBottom = geom.liveGradientBottom
            let liveTrim = geom.liveTrim
            let snapDisabled = geom.snapDisabled
            let presentedBorder = geom.presentedBorder
            let pinh = geom.pinh
            var inheritedSnap = geom.inheritedSnap
            let loopOffset = geom.loopOffset
            let sc = geom.sc
            let anchor = geom.anchor
            let anchorTo = geom.anchorTo
            let hasOwnScale = geom.hasOwnScale
            let extraScrollY = geom.extraScrollY
            let nextChildTransform = geom.nextChildTransform
            let shifted = geom.shifted
            let effRect = geom.effRect
            let parentShift = geom.parentShift
            let nodeScaleMotion = geom.nodeScaleMotion
            let rasterScale = geom.rasterScale
            let effInert = geom.effInert
            let hoverFrac = geom.hoverFrac
            let ownOpacity = geom.ownOpacity
            let effOpacity = geom.effOpacity
            let effBlur = geom.effBlur
            let isContinuousCorners = geom.isContinuousCorners
            let baseRadii = geom.baseRadii
            let radiiPt = geom.radiiPt
            let radiiPx = geom.radiiPx
            let visibleClipPt = geom.visibleClipPt
            let isExiting = geom.isExiting
            let hovered = geom.hovered
            let pressed = geom.pressed
            let pressTint = geom.pressTint
            let focused = geom.focused
            let effBg = geom.effBg
            let nodePath = nodePtr.pointee.path
            let needsFocusRing = canPaintFocusRing && !elPtr.pointee.noFocusRing && !hasActiveTextLinks(elPtr.pointee) && (
                forceFocusRings
                || elPtr.pointee.focusWithinRing != nil
                || (focused && (focusVisible || elPtr.pointee.role == .textInput))
                || (focusedPath != nil && focusVisible && elPtr.pointee.focusRingColor != nil)
                || (focusedPath != nil && focusVisible && elPtr.pointee._cold?.focusRingFor != nil)
            )

            let myElementIndex = publishHitGeometry ? newElements.count : rasterNodeCount
            if !publishHitGeometry { rasterNodeCount += 1 }
            let parentScope = publishHitGeometry && parentElementIndex != nil ? hitScopesByDepth[hitDepth - 1] : nil
            var turn = parentScope?.turn
            if !publishHitGeometry, !rasterTurns.isEmpty, let parentElementIndex {
                turn = rasterTurns[parentElementIndex]
            }
            let hasOwnTurn = abs(effectiveRotate) > 1e-4
            if hasOwnTurn {
                let pivot = Vec2(effRect.x + effRect.width * elPtr.pointee.origin.x, effRect.y + effRect.height * elPtr.pointee.origin.y)
                let localTurn = Turn.about(pivot, radians: effectiveRotate)
                turn = turn.map { $0.after(localTurn) } ?? localTurn
            }
            let infoRect = turn?.bbox(effRect) ?? effRect
            if !isExiting && (!exitingIds.isEmpty || infoRect != effRect) {
                drawnOverrides[nodePath] = infoRect
            }
            var infoOpacity = effOpacity
            let infoExiting = isExiting || parentScope?.exiting == true
            var loopVisible = false
            if liveVisible, !reducedMotion, !isExiting, let track = loopRuntime.tracks[nid] {
                let home = effRect.offsetBy(Vec2(-loopOffset.x * pinh.scale.x, -loopOffset.y * pinh.scale.y))
                let margin = 2 / scale + 3 * effBlur
                    + (elPtr.pointee.shadows.isEmpty ? 0 : paintShadowMargin(nid, elPtr.pointee.shadows) * pinh.scale.x)
                let localClip = parentScope?.localClip ?? parentClip.rectPt
                let world = turn?.bbox(home) ?? home
                let screen = intersectRects(parentScope?.outerClip ?? initialClipPt, initialClipPt)
                let baseOpacity = (parentScope?.opacity ?? parentOpacity) * (liveOpacity ?? presented?.opacity ?? elPtr.pointee.opacity)
                loopVisible = baseOpacity >= 1.0 / 255.0 && localClip.width > 0 && localClip.height > 0 &&
                    home.right > localClip.left - margin && home.left < localClip.right + margin &&
                    home.bottom > localClip.top - margin && home.top < localClip.bottom + margin &&
                    world.right > screen.left - margin && world.left < screen.right + margin &&
                    world.bottom > screen.top - margin && world.top < screen.bottom + margin
                if loopVisible { schedulePaintedLoop(track, id: nid) }
            }
            let shadows = loopPosedShadows(nid, resolvedShadows(for: nid, authored: elPtr.pointee.shadows))
            let editLens = elPtr.pointee.hasEditLens ? elPtr.pointee.handlers.editLens : nil
            let edit = isExiting ? nil : editLens?.get(state)
            let moving = presented?.isMoving == true
            let growing = !movingGrowthPaths.isEmpty && movingGrowthPaths.contains(nodePath)
            let flightTarget = !flightTargets.isEmpty && flightTargets.contains(nid)
            let inFlight = flightTarget || (!flightSources.isEmpty && flightSources.contains(nid))
            let effectSpec = hasExtras ? (elPtr.pointee.runtimeExtra(RenderExtrasKey.effectSpec) as? RenderEffectSpec) : nil
            if publishHitGeometry {
                let carried = paintCarriedScroll(nodePtr)
                let hitOut = paintHeaderPublishHitAndElement(
                    slot: slot,
                    nodePtr: nodePtr,
                    el: elPtr.pointee,
                    presented: presented,
                    nid: nid,
                    myElementIndex: myElementIndex,
                    parentElementIndex: parentElementIndex,
                    hitDepth: hitDepth,
                    parentScope: parentScope,
                    hasOwnTurn: hasOwnTurn,
                    turn: turn,
                    ownOpacity: ownOpacity,
                    effBlur: effBlur,
                    sc: sc,
                    scale: scale,
                    radiiPt: radiiPt,
                    effBg: effBg,
                    liveBorderColor: liveBorderColor,
                    presentedBorder: presentedBorder,
                    liveTextColor: liveTextColor,
                    liveShadowColor: liveShadowColor,
                    effRect: effRect,
                    infoRect: infoRect,
                    initialClipPt: initialClipPt,
                    visibleClipPt: visibleClipPt,
                    infoExiting: infoExiting,
                    isExiting: isExiting,
                    effInert: effInert,
                    hoverFrac: hoverFrac,
                    hovered: hovered,
                    pressed: pressed,
                    focused: focused,
                    stickyShift: stickyShift,
                    parentShift: parentShift,
                    carried: carried,
                    shadows: shadows,
                    edit: edit,
                    moving: moving,
                    growing: growing,
                    flightTarget: flightTarget,
                    inFlight: inFlight,
                    hasPresenceFlights: hasPresenceFlights,
                    effectSpec: effectSpec,
                    paintLiveStore: paintLiveStore,
                    paintScene: paintScene,
                    hitScopesByDepth: &hitScopesByDepth,
                    newHitGeometries: &newHitGeometries,
                    rawPoseByPath: &rawPoseByPath,
                    hasInheritedFlags: &hasInheritedFlags,
                    newElements: &newElements,
                    newCaptured: &newCaptured
                )
                infoOpacity = hitOut.infoOpacity
            } else if let turn {
                rasterTurns[myElementIndex] = turn
            }
            if moving { hasInheritedFlags = true }

            let isDissolveScope = hasDissolve && dissolveParentIds.contains(nid)
            // A retained table cell can be mounted far beyond its scroll viewport. Keep its
            // geometry and inspection records, but do not resolve glyphs or emit draws below a
            // clip which cannot cover a framebuffer pixel. Layers may render beyond the window.
            let clip = parentClip.clipPx
            let clipMisses = clip.z < clip.x - 1 || clip.w < clip.y - 1
                || (parentClip.viewportApplies && (clip.z < -1 || clip.w < -1
                    || clip.x > Float(widthPx) + 1 || clip.y > Float(heightPx) + 1))
            let canCullToViewport = parentClip.viewportApplies && !parentInCache && !parentIsRotated
                && effectiveRotate == 0 && effBlur == 0 && !elPtr.pointee.isolatedLayer && effectSpec == nil
            // Ordinary box ink and icons can reject distant overscan before
            // snapping, resolving materials, or touching an atlas. Keep geometry above.
            let isLeaf = topology.children(at: slot).isEmpty
            let (clippedBox, clippedSingleLine) = paintHeaderCheckCull(
                el: elPtr.pointee,
                clip: clip,
                clipMisses: clipMisses,
                canCullToViewport: canCullToViewport,
                effRect: effRect,
                sc: sc,
                scale: scale,
                heightPx: heightPx,
                shadowsEmpty: shadows.isEmpty,
                focused: focused
            )
            if clipMisses || clippedSingleLine || clippedBox, isLeaf, !parentInCache, !parentIsRotated,
               elPtr.pointee.surfacePayload == nil, elPtr.pointee.pixelsPayload == nil, elPtr.pointee.role != .textInput,
               editLens == nil, !hasActiveTextLinks(elPtr.pointee), !elPtr.pointee.isSecure,
               (!hasExtras || elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) == nil), activeTextFlights.isEmpty {
                snap = rootSnap
                return (false, subtreeDynamic, effOpacity, effBlur, .zero, .zero, effInert, parentClip, nextChildTransform, isDissolveScope, false, [], false, myElementIndex, 0, 0, 0, 0, nodeScaleMotion, NO_CLIP, .zero, sc.x * scale, 0, nil, false, effectiveRotate)
            }
            if effOpacity <= 0.001 && (!isExiting || parentOpacity == 0) {
                if publishHitGeometry && !isLeaf {
                    let clip = hasExtras ? (elPtr.pointee.runtimeExtra(RenderExtrasKey.clipSpec) as? RenderClipSpec) : nil
                    if elPtr.pointee.layout.clipOverflow || elPtr.pointee.clipRadius != nil || elPtr.pointee.clipCorners != nil
                        || elPtr.pointee.clipFade != nil || clip != nil {
                        parentClip.rectPt = visibleClipPt
                        hitScopesByDepth[hitDepth].localClip = hitScopesByDepth[hitDepth].localClip.map {
                            intersectRects($0, effRect)
                        } ?? effRect
                    }
                }
                snap = rootSnap
                return (false, subtreeDynamic, effOpacity, effBlur, .zero, .zero, effInert, parentClip, nextChildTransform, isDissolveScope, false, [], false, myElementIndex, 0, 0, 0, 0, nodeScaleMotion, NO_CLIP, .zero, sc.x * scale, 0, nil, false, effectiveRotate)
            }

            let exactEdgesPxRaw = snapDisabled
                ? PixelSnap.unquantizedEdgesPx(effRect, scale: scale)
                : PixelSnap.edgesPx(effRect, scale: scale)
            let rawEdgesPx = snapDisabled
                ? PixelSnap.unquantizedEdgesPx(shifted, scale: scale)
                : PixelSnap.edgesPx(shifted, scale: scale)
            if elPtr.pointee.anchor == nil || nodePtr.pointee.isSticky {
                let dySticky = stickyShift.y - parentShift.y
                inheritedSnap.scroll(0, by: stickyShift.x - parentShift.x)
                inheritedSnap.scroll(1, by: dySticky)
                if dySticky != 0 { inheritedSnap.snapPhasePx = 0 }
            }
            let canSnap = !snapDisabled && abs(effectiveRotate) < 1e-6
            let unscaled = abs(sc.x - 1) <= 1e-5 && abs(sc.y - 1) <= 1e-5 && anchor == anchorTo
            let steps = inheritedSnap.steps || elPtr.pointee.motionSnapsEnabled
            // `El.paintContainedSelf` and paint-only whole-pixel offset snapping (`build.rs`,
            // upstream `98a4aa3a1` / `798ef62cd` / `e598e8f9b`).
            let offsetAnimating = paintStore.isAnimating(nid, Props.OFFSET)
            let nodeRigid = paintNodeRigid(
                el: elPtr.pointee, snap: &inheritedSnap,
                inheritedUnitScale: abs(pinh.scale.x - 1) <= 1e-5 && abs(pinh.scale.y - 1) <= 1e-5 && pinh.anchor == pinh.anchorTo,
                inheritedOffset: SIMD2<Float>(pinh.dx, pinh.dy), shifted: shifted,
                canSnap: canSnap, snapDisabled: snapDisabled, inFlight: inFlight, unscaled: unscaled,
                moving: moving, steps: steps, rest: moving && !steps ? paintScene.rest(nid) : nil,
                offsetNow: paintStore.get(nid, Props.OFFSET),
                offsetTarget: offsetAnimating ? paintStore.target(nid, Props.OFFSET) : nil,
                offsetAnimating: offsetAnimating, scale: scale
            )
            let exactEdgesPx = nodeRigid.paintExact(
                exactEdgesPxRaw,
                exactEdges: unscaled && !inFlight ? SIMD4<Float>(shifted.left, shifted.top, shifted.right, shifted.bottom) : nil,
                localSize: SIMD2<Float>(shifted.width, shifted.height),
                scale: scale,
                snapDisabled: snapDisabled
            )
            let rigidPx = inheritedSnap.rigidPixels(scale: scale)
            let opensLayer = hasOwnScale || (elPtr.pointee.anchor != nil && !unscaled)
            let snapLayer = canSnap && opensLayer
                ? pixelSnapGlides.layer(id: nid, r: exactEdgesPx, unscaled: rawEdgesPx, rigid: rigidPx, cached: parentInCache || elPtr.pointee.isolatedLayer)
                : inheritedSnap.layer
            let rest = canSnap && !steps ? paintScene.rest(nid) : nil
            let boxGliding = canSnap && (rest != nil || !unscaled)
            let paintedEdges: SIMD4<Float>
            let snapParent: PixelSnap.Parent?
            if !canSnap {
                (paintedEdges, snapParent) = (exactEdgesPx, nil)
            } else if rest == nil && unscaled {
                (paintedEdges, snapParent) = pixelSnapGlides.atRest(id: nid, r: exactEdgesPx, rigid: rigidPx, parent: inheritedSnap.parent)
            } else {
                let growthRow = !growthRows.isEmpty && (growthRows["growth:\(nodePath)"] != nil || growthRows["fold:\(nodePath)"] != nil)
                let motion: PixelSnap.Motion?
                if nodeRigid.offDRest != .zero, unscaled, !inFlight, elPtr.pointee.anchor == nil,
                   let rest, let exactRest = paintScene.exactRest(nid) {
                    let rRestPaint = PixelSnap.offsetSnapRect(
                        exactEdges: SIMD4<Float>(exactRest.left, exactRest.top, exactRest.right, exactRest.bottom),
                        dRest: nodeRigid.offDRest, localSize: SIMD2<Float>(exactRest.width, exactRest.height), scale: scale)
                    motion = PixelSnap.motionFromPx(now: exactEdgesPx, rest: rRestPaint, restKey: rest, growthRow: growthRow)
                } else {
                    motion = PixelSnap.motion(rect: shifted, rest: rest, scale: scale, anchored: elPtr.pointee.anchor != nil, growthRow: growthRow)
                }
                (paintedEdges, snapParent) = pixelSnapGlides.snapped(
                    id: nid, motion: motion, r: exactEdgesPx, unscaled: unscaled ? exactEdgesPx : rawEdgesPx,
                    snap: nodeRigid.context(rigid: rigidPx, scale: scale), layer: snapLayer, scale: sc.x, parent: inheritedSnap.parent
                )
            }
            let textShifted = inheritedSnap.shifted || nodeRigid.unSnappedOffset(hasOffset: elPtr.pointee.offset != .zero)
            if !isLeaf {
                snap = inheritedSnap
                snap.shifted = textShifted
                snap.off = !canSnap
                snap.steps = steps
                snap.layer = snapLayer
                nodeRigid.handDown(to: &snap, cover: false)
                if let origin = elPtr.pointee.paintContain {
                    snap.containAt(SIMD2<Float>(origin.x, origin.y))
                }
                snap.scroll(1, by: nodePtr.pointee.virtualWindowSnapOriginY)
                snap.scroll(0, by: -nodePtr.pointee.scrollShift.x)
                snap.scroll(1, by: -(nodePtr.pointee.scrollShift.y + extraScrollY))
                if elPtr.pointee.layout.scrollAxes.contains(.vertical) {
                    snap.snapPhasePx += advanceSnapPhase(for: nodePtr.pointee, drawnY: nodePtr.pointee.scrollShift.y + extraScrollY, scale: scale)
                }
                snap.parent = snap.rigid == inheritedSnap.rigid && PixelSnap.frames(elPtr.pointee, effectiveFill: effBg, effectiveBorder: presentedBorder)
                    ? snapParent : nil
            }
            var finalPaintedEdges = paintedEdges
            var hairlineAlpha: Float = 1.0
            if elPtr.pointee._cold?.isHairline == true {
                let hl = snapHairlineRect(finalPaintedEdges, exact: exactEdgesPx)
                finalPaintedEdges = hl.edges
                hairlineAlpha = hl.alpha
            }
            if let gb = parentClip.growthBottomPx, let card = elPtr.pointee.paintGrowthCard,
               let clamped = GrowthCardPaint.clampedBottom(
                   top: finalPaintedEdges.y, bottom: finalPaintedEdges.w, growthBottom: gb,
                   insetBottom: card.insetBottom, minH: card.minH, scale: sc.y * scale)
            {
                // `El::growth_card`: inside a streaming growth row, the card's painted bottom stops
                // at the row's presented bottom; keep its rounded bottom edge crisp and opaque
                // there instead of fading its side borders off into space.
                finalPaintedEdges.w = clamped
                parentClip.fadeWidth.w = 0
                if clamped <= gb + 1.0 {
                    parentClip.clipPx.w = max(parentClip.clipPx.w, clamped + 1.0)
                }
                parentClip.fade = packFade(width: parentClip.fadeWidth, origin: parentClip.fadeOrigin, clip: parentClip.clipPx)
            }
            let rectPx = SIMD4<Float>(finalPaintedEdges.x, finalPaintedEdges.y, max(0, finalPaintedEdges.z - finalPaintedEdges.x), max(0, finalPaintedEdges.w - finalPaintedEdges.y))
            // A plain container can overflow back into view through one of its children.
            // Publish its geometry and propagate its snapped coordinates even when its own
            // box is outside the draw clip. Composited scopes use the full layer setup.
            if clippedBox, !isLeaf, !hasRaised, !isExiting, !isDissolveScope, !parentIsDissolve,
               ownOpacity == 1, parentClip.roundedMask == nil, parentClip.fadeWidth == .zero, parentClip.fade == .zero,
               growthRows.isEmpty, elPtr.pointee.layout.scrollAxes.isEmpty, !elPtr.pointee.layout.clipOverflow || radiiPt == .zero,
               elPtr.pointee.clipRadius == nil, elPtr.pointee.clipCorners == nil, elPtr.pointee.clipFade == nil, elPtr.pointee.gradient == nil,
               elPtr.pointee.borderWidth == 0, elPtr.pointee.borderSides == nil,
               elPtr.pointee.iconPayload == nil, elPtr.pointee.imagePayload == nil, elPtr.pointee.surfacePayload == nil, elPtr.pointee.pixelsPayload == nil,
               elPtr.pointee.liveText == nil, editLens == nil, loop == nil,
               paintedEdges.w < max(0, clip.y) - 2 || paintedEdges.y > min(Float(heightPx), clip.w) + 2 {
                var nextClip = parentClip
                nextClip.rectPt = visibleClipPt
                if elPtr.pointee.layout.clipOverflow {
                    nextClip.clipPx = intersectClipRects(nextClip.clipPx, SIMD4(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w))
                    if publishHitGeometry {
                        hitScopesByDepth[hitDepth].localClip = hitScopesByDepth[hitDepth].localClip.map {
                            intersectRects($0, effRect)
                        } ?? effRect
                    }
                }
                return (true, subtreeDynamic, effOpacity, 0, rectPx, radiiPx, effInert, nextClip,
                        nextChildTransform, false, false, [], false, myElementIndex, 0, 0, 0, 0,
                        nodeScaleMotion, nextClip.clipPx, .zero, sc.x * scale, 0, nil, needsFocusRing, effectiveRotate)
            }
            let boundsClipPx = SIMD4<Float>(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w)
            let hasChildren = hasRaised ? topology.children(at: slot).contains { !renderNode($0).el.isRaised } : !isLeaf
            let cacheAndFade = paintHeaderResolveCacheAndFade(
                el: elPtr.pointee,
                node: nodePtr.pointee,
                nid: nid,
                hasChildren: hasChildren,
                editLensNil: editLens == nil,
                liveTrim: liveTrim,
                baseRadii: baseRadii,
                radiiPt: radiiPt,
                rectPx: rectPx,
                boundsClipPx: boundsClipPx,
                isContinuousCorners: isContinuousCorners,
                sc: sc,
                scale: scale,
                effOpacity: effOpacity,
                ownOpacity: ownOpacity,
                effBg: effBg,
                effBlur: effBlur,
                inheritedSnap: inheritedSnap,
                hovered: hovered,
                pressed: pressed,
                focused: focused,
                nodeScaleMotion: nodeScaleMotion,
                commitGen: commitGen,
                displayGeometryHash: displayCtx.geometryHash,
                now: now,
                hasDynamicInSubtree: { hasDynamicInSubtree(nodePtr.pointee) },
                hasLiveTextInSubtree: { hasLiveTextInSubtree(nodePtr.pointee) },
                brightness: brightness
            )
            let clipSpec = cacheAndFade.clipSpec
            let linearGradSpec = cacheAndFade.linearGradSpec
            let radialGradSpec = cacheAndFade.radialGradSpec
            let borderGradSpec = cacheAndFade.borderGradSpec
            let shapeTrim = cacheAndFade.shapeTrim
            let ownRound = cacheAndFade.ownRound
            let clipFadeLTRB = cacheAndFade.clipFadeLTRB
            let ownFadePx = cacheAndFade.ownFadePx
            let cutoutCirclesList = cacheAndFade.cutoutCirclesList
            let hasCutout = cacheAndFade.hasCutout
            let opacityNeedsLayer = cacheAndFade.opacityNeedsLayer
            let cacheEligible = cacheAndFade.cacheEligible
            let effScale = cacheAndFade.effScale
            let nodePaintHash = cacheAndFade.nodePaintHash
            let elideCache = cacheAndFade.elideCache

            let rectClip = (ownRound == nil && (elPtr.pointee.layout.clipOverflow || (clipSpec?.clipRect ?? false) || clipFadeLTRB != nil || clipSpec?.fadeLinear != nil))
                ? intersectClipRects(parentClip.clipPx, boundsClipPx)
                : parentClip.clipPx
            var mergedFadeWidth = parentClip.fadeWidth
            var mergedFadeOrigin = parentClip.fadeOrigin
            let hasClipScope = elPtr.pointee.layout.clipOverflow || (clipSpec?.clipRect ?? false) || ownRound != nil || clipFadeLTRB != nil || clipSpec?.fadeLinear != nil
            if publishHitGeometry && hasClipScope {
                hitScopesByDepth[hitDepth].localClip = hitScopesByDepth[hitDepth].localClip.map {
                    intersectRects($0, effRect)
                } ?? effRect
            }
            if hasClipScope && ownFadePx != .zero {
                inheritFade(width: &mergedFadeWidth, origin: &mergedFadeOrigin, rect: boundsClipPx, own: ownFadePx)
            }

            let surfaceStartIdx = newSurfaces.count
            let glyphFixupStartIdx = glyphFixups.count
            let imageFixupStartIdx = imageFixups.count
            let markStartIdx = marks.count
            let layerSetup = paintHeaderSetupLayersAndClips(
                el: elPtr.pointee,
                node: nodePtr.pointee,
                nid: nid,
                myElementIndex: myElementIndex,
                parentClip: parentClip,
                effRect: effRect,
                rectPx: rectPx,
                radiiPx: radiiPx,
                boundsClipPx: boundsClipPx,
                visibleClipPt: visibleClipPt,
                sc: sc,
                scale: scale,
                effOpacity: effOpacity,
                enclosingLayerOpacity: enclosingLayerOpacity,
                effBlur: effBlur,
                effInert: effInert,
                hairlineAlpha: hairlineAlpha,
                clipMisses: clipMisses,
                isLeaf: isLeaf,
                hasChildren: hasChildren,
                hasRaised: hasRaised,
                isDissolveScope: isDissolveScope,
                parentIsDissolve: parentIsDissolve,
                parentIsRotated: parentIsRotated,
                reducedTransparency: reducedTransparency,
                nodeScaleMotion: nodeScaleMotion,
                nextChildTransform: nextChildTransform,
                snap: snap,
                stickyShift: stickyShift,
                clipSpec: clipSpec,
                effectSpec: effectSpec,
                linearGradSpec: linearGradSpec,
                radialGradSpec: radialGradSpec,
                borderGradSpec: borderGradSpec,
                ownRound: ownRound,
                ownFadePx: ownFadePx,
                cutoutCirclesList: cutoutCirclesList,
                hasCutout: hasCutout,
                opacityNeedsLayer: opacityNeedsLayer,
                cacheEligible: cacheEligible,
                hasClipScope: hasClipScope,
                effBg: effBg,
                liveBorderColor: liveBorderColor,
                presentedBorder: presentedBorder,
                editSingleLine: edit?.multiline == false,
                initialRectClip: rectClip,
                initialMergedFadeWidth: mergedFadeWidth,
                initialMergedFadeOrigin: mergedFadeOrigin,
                backdropBlurCount: &backdropBlurCount,
                frameFadeStops: &frameFadeStops,
                savedNodeStates: &savedNodeStates,
                instances: &instances,
                marks: &marks,
                now: now
            )
            let blurHole = layerSetup.blurHole
            let layerStartIdx = layerSetup.layerStartIdx
            let innerLayerStartIdx = layerSetup.innerLayerStartIdx
            let outerLayerStarts = layerSetup.outerLayerStarts
            let needsLayer = layerSetup.needsLayer
            let paintEffOpacity = layerSetup.paintEffOpacity
            let localOpacity = layerSetup.localOpacity
            let activeClip = layerSetup.activeClip
            let activeFade = layerSetup.activeFade
            let activeGlyphBaseFade = layerSetup.activeGlyphBaseFade
            var nextChildClip = layerSetup.nextChildClip
            // A streaming (or still-paced) growth row hands its presented bottom to the cards
            // inside it; everything else passes its parent's on (`growth_bottom`, 0fe180b4b).
            nextChildClip.growthBottomPx = parentClip.growthBottomPx
            if !growthRows.isEmpty {
                let key = elPtr.pointee.foldGlideSpec != nil ? "fold:\(nodePath)" : "growth:\(nodePath)"
                if let g = growthRows[key], GrowthCardPaint.rowSetsGrowthBottom(
                    clip: g.edge.clip, overflow: g.edge.overflow, streaming: g.track.streaming, paced: g.track.isPaced)
                {
                    nextChildClip.growthBottomPx = boundsClipPx.w
                }
            }
            let effectEmitted = layerSetup.effectEmitted

            // 2-6. System material, outer drop shadows, background fill, gradients, borders, inset shadows, effect slot
            paintHeaderBoxDecorationsAndEffect(
                el: elPtr.pointee,
                node: nodePtr.pointee,
                nid: nid,
                myElementIndex: myElementIndex,
                effRect: effRect,
                rectPx: rectPx,
                radiiPt: radiiPt,
                radiiPx: radiiPx,
                boundsClipPx: boundsClipPx,
                visibleClipPt: visibleClipPt,
                activeClip: activeClip,
                activeFade: activeFade,
                sc: sc,
                scale: scale,
                widthPx: widthPx,
                heightPx: heightPx,
                isContinuousCorners: isContinuousCorners,
                enclosingLayerOpacity: enclosingLayerOpacity,
                paintEffOpacity: paintEffOpacity,
                localOpacity: localOpacity,
                infoOpacity: infoOpacity,
                effBg: effBg,
                liveBorderColor: liveBorderColor,
                presentedBorder: presentedBorder,
                liveShadowColor: liveShadowColor,
                liveGradientTop: liveGradientTop,
                liveGradientBottom: liveGradientBottom,
                shadows: shadows,
                clipSpec: clipSpec,
                linearGradSpec: linearGradSpec,
                radialGradSpec: radialGradSpec,
                borderGradSpec: borderGradSpec,
                effectSpec: effectSpec,
                effectEmitted: effectEmitted,
                blurHole: blurHole,
                effInert: effInert,
                isExiting: isExiting,
                canCullToViewport: canCullToViewport,
                needsLayer: needsLayer,
                outerLayerStartsEmpty: outerLayerStarts.isEmpty,
                cacheEligible: cacheEligible,
                publishHitGeometry: publishHitGeometry,
                parentInCache: parentInCache,
                parentIsRotated: parentIsRotated,
                hasChildren: hasChildren,
                parentScopeTurnPresent: parentScope?.turn != nil,
                loopVisible: loopVisible,
                loopOpacity: loop?.opacity,
                layerStartIdx: layerStartIdx,
                useNativeMaterials: useNativeMaterials,
                now: now,
                paintStore: paintStore,
                surfaceVideo: &surfaceVideo,
                newSurfaces: &newSurfaces,
                materials: &materials,
                instances: &instances,
                marks: &marks
            )

            // 8. Image (`RGBA8Atlas` / `Pixels` + optional `SurfaceFit`, `pixelsTint`, `imageFilter`, `pixelsWrap`)
            if elPtr.pointee.imagePayload != nil || elPtr.pointee.pixelsPayload != nil {
                paintHeaderImageAndPixels(
                    el: elPtr.pointee,
                    rectPx: rectPx,
                    radiiPx: radiiPx,
                    activeClip: activeClip,
                    activeFade: activeFade,
                    visibleClipPt: visibleClipPt,
                    sc: sc,
                    scale: scale,
                    paintEffOpacity: paintEffOpacity,
                    localOpacity: localOpacity,
                    canSnap: canSnap,
                    inFlight: inFlight,
                    now: now,
                    instances: &instances,
                    marks: &marks,
                    imageFixups: &imageFixups
                )
            }

            // 9. Vector shapes (`Shape` with `trimmed`/`drawn`, `strokeWidth`, `LineCap`)
            @inline(never)
            func paintShape(_ shape: Shape, drawFrac: Float) {
                let effective: Shape
                if let t = shapeTrim {
                    effective = shape.trimmed(start: t.x, end: t.x + (t.y - t.x) * drawFrac)
                } else if drawFrac < 1.0 {
                    effective = shape.drawn(drawFrac)
                } else {
                    effective = shape
                }
                let swScale = scale * sc.x
                let shapeStill = !inFlight && nodeScaleMotion == .still && !boxGliding && unscaled
                let shapeSnaps = canSnap && shapeStill
                let sx: Float
                let sy: Float
                let ox: Float
                let oy: Float
                let atX: Float
                let atY: Float
                if shapeSnaps {
                    atX = PixelSnap.onGridQuantized(exactEdgesPx.x, rigid: rigidPx.x)
                    atY = PixelSnap.onGridQuantized(exactEdgesPx.y, rigid: rigidPx.y)
                } else {
                    atX = rectPx.x + (rectPx.z - (exactEdgesPx.z - exactEdgesPx.x)) * 0.5
                    atY = rectPx.y + (rectPx.w - (exactEdgesPx.w - exactEdgesPx.y)) * 0.5
                }
                if let vb = effective.viewBox {
                    (sx, sy) = (rectPx.z / vb.x, rectPx.w / vb.y)
                    (ox, oy) = (rectPx.x, rectPx.y)
                } else {
                    (sx, sy) = (swScale, scale * sc.y)
                    (ox, oy) = (atX, atY)
                }
                let directTurn = layerSetup.directShapeTurn
                let quantize = shapeSnaps && directTurn == nil
                @inline(__always)
                func shapeAtUpright(_ p: Vec2) -> SIMD2<Float> {
                    if quantize {
                        return SIMD2<Float>(
                            ox + PixelSnap.quantizePx(p.x * sx),
                            oy + PixelSnap.quantizePx(p.y * sy)
                        )
                    }
                    return SIMD2<Float>(ox + p.x * sx, oy + p.y * sy)
                }
                // A pure shape leaf turns its geometry directly about its pivot (`8fd139591`).
                let turnSC = directTurn.map { (sinf($0.angle), cosf($0.angle), $0.pivot) }
                @inline(__always)
                func shapeAt(_ p: Vec2) -> SIMD2<Float> {
                    let q = shapeAtUpright(p)
                    guard let (sin, cos, pivot) = turnSC else { return q }
                    return ShapeGradientPaint.rotPx(q, pivot, sin, cos)
                }
                /// Resolves an upright shape rect `[x, y, w, h]` to device px with rect snapping (`resolve_rect_edges`).
                func rectEdgesPx(_ r: [Float]) -> SIMD4<Float>? {
                    if shapeSnaps {
                        let edgePx: SIMD4<Float>
                        let snapRigid: SIMD2<Float>
                        if effective.viewBox == nil {
                            edgePx = SIMD4<Float>(
                                PixelSnap.snapPx(effRect.left + r[0], scale: scale),
                                PixelSnap.snapPx(effRect.top + r[1], scale: scale),
                                PixelSnap.snapPx(effRect.left + r[0] + r[2], scale: scale),
                                PixelSnap.snapPx(effRect.top + r[1] + r[3], scale: scale)
                            )
                            snapRigid = rigidPx
                        } else {
                            edgePx = SIMD4<Float>(
                                ox + r[0] * sx,
                                oy + r[1] * sy,
                                ox + (r[0] + r[2]) * sx,
                                oy + (r[1] + r[3]) * sy
                            )
                            snapRigid = .zero
                        }
                        let snapped = PixelSnap.snap(edgePx, motion: .zero, rigid: snapRigid, parent: nil) { _, c in c }.0
                        let bw = snapped.z - snapped.x
                        let bh = snapped.w - snapped.y
                        guard bw > 0, bh > 0 else { return nil }
                        return SIMD4<Float>(snapped.x, snapped.y, bw, bh)
                    }
                    let roX = effective.viewBox != nil ? rectPx.x : (shapeStill ? exactEdgesPx.x : atX)
                    let roY = effective.viewBox != nil ? rectPx.y : (shapeStill ? exactEdgesPx.y : atY)
                    let bw = r[2] * sx
                    let bh = r[3] * sy
                    guard bw > 0, bh > 0 else { return nil }
                    return SIMD4<Float>(roX + r[0] * sx, roY + r[1] * sy, bw, bh)
                }

                for op in effective.ops {
                    if ShapeGradientPaint.pushProduction(
                        op, at: shapeAt, atUpright: shapeAtUpright, directTurn: directTurn, rectEdgesPx: rectEdgesPx,
                        origin: SIMD2<Float>(ox, oy), k: SIMD2<Float>(sx, sy), kPx: swScale, opacity: localOpacity,
                        srgb: srgbBlend, clip: activeClip, fade: activeFade, instances: &instances, marks: &marks
                    ) { continue }
                    switch op {
                    case let .stroke(points, closed, strokeWidth, cap, color):
                        guard points.count >= 2 else { continue }
                        let hw = strokeWidth * 0.5 * swScale
                        let rawPad = max(0.5, hw) + 1.0
                        let pad = (quantize && rawPad < 131_072.0) ? (ceil(rawPad * 64.0) / 64.0) : rawPad
                        let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                        let capFlag: Float = cap == .round ? 1.0 : 0.0
                        let segCount = closed ? points.count : (points.count - 1)
                        for sIdx in 0..<segCount {
                            let va = shapeAt(points[sIdx])
                            let vb = shapeAt(points[(sIdx + 1) % points.count])
                            let ax = va.x
                            let ay = va.y
                            let bx = vb.x
                            let by = vb.y
                            let minX = min(ax, bx) - pad
                            let minY = min(ay, by) - pad
                            let maxX = max(ax, bx) + pad
                            let maxY = max(ay, by) + pad
                            instances.append(RenderInstance(
                                rect: SIMD4<Float>(minX, minY, maxX - minX, maxY - minY),
                                radii: SIMD4<Float>(ax, ay, bx, by),
                                fill: col,
                                border: .zero,
                                params: SIMD4<Float>(hw, KIND_SEGMENT, capFlag, 1.0),
                                uv: .zero,
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                    case let .fill(points, color):
                        let tris = Shape.triangulate(points)
                        let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                        for (indices, aaMask) in tris {
                            let v0 = shapeAt(points[indices[0]])
                            let v1 = shapeAt(points[indices[1]])
                            let v2 = shapeAt(points[indices[2]])
                            let minX = min(v0.x, min(v1.x, v2.x))
                            let minY = min(v0.y, min(v1.y, v2.y))
                            let maxX = max(v0.x, max(v1.x, v2.x))
                            let maxY = max(v0.y, max(v1.y, v2.y))
                            instances.append(RenderInstance(
                                rect: SIMD4<Float>(minX, minY, maxX - minX, maxY - minY),
                                radii: SIMD4<Float>(v0.x, v0.y, v1.x, v1.y),
                                fill: col,
                                border: .zero,
                                params: SIMD4<Float>(Float(aaMask), KIND_TRIANGLE, 0, 1.0),
                                uv: SIMD4<Float>(v2.x, v2.y, 0, 0),
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                    case let .fillCompound(contours, rule, color):
                        let (verts, tris) = Shape.triangulateCompound(contours, rule: rule)
                        let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                        for (indices, aaMask) in tris {
                            let v0 = shapeAt(verts[indices[0]])
                            let v1 = shapeAt(verts[indices[1]])
                            let v2 = shapeAt(verts[indices[2]])
                            let minX = min(v0.x, min(v1.x, v2.x))
                            let minY = min(v0.y, min(v1.y, v2.y))
                            let maxX = max(v0.x, max(v1.x, v2.x))
                            let maxY = max(v0.y, max(v1.y, v2.y))
                            instances.append(RenderInstance(
                                rect: SIMD4<Float>(minX, minY, maxX - minX, maxY - minY),
                                radii: SIMD4<Float>(v0.x, v0.y, v1.x, v1.y),
                                fill: col,
                                border: .zero,
                                params: SIMD4<Float>(Float(aaMask), KIND_TRIANGLE, 0, 1.0),
                                uv: SIMD4<Float>(v2.x, v2.y, 0, 0),
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                    case let .fillArea(area, color):
                        let (verts, tris) = area.triangles()
                        let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                        for (indices, aaMask) in tris {
                            let v0 = shapeAt(verts[indices[0]])
                            let v1 = shapeAt(verts[indices[1]])
                            let v2 = shapeAt(verts[indices[2]])
                            let minX = min(v0.x, min(v1.x, v2.x))
                            let minY = min(v0.y, min(v1.y, v2.y))
                            let maxX = max(v0.x, max(v1.x, v2.x))
                            let maxY = max(v0.y, max(v1.y, v2.y))
                            instances.append(RenderInstance(
                                rect: SIMD4<Float>(minX, minY, maxX - minX, maxY - minY),
                                radii: SIMD4<Float>(v0.x, v0.y, v1.x, v1.y),
                                fill: col,
                                border: .zero,
                                params: SIMD4<Float>(Float(aaMask), KIND_TRIANGLE, 0, 1.0),
                                uv: SIMD4<Float>(v2.x, v2.y, 0, 0),
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                    case let .rect(r, radii, color):
                        guard r.count >= 4, r[2] > 0, r[3] > 0 else { continue }
                        let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                        let r4 = SIMD4<Float>(
                            (radii.count > 0 ? radii[0] : 0) * swScale,
                            (radii.count > 1 ? radii[1] : 0) * swScale,
                            (radii.count > 2 ? radii[2] : 0) * swScale,
                            (radii.count > 3 ? radii[3] : 0) * swScale
                        )
                        if directTurn != nil {
                            // A turned rect flattens to its rounded polygon (`push_shape` `Op::Rect` arm).
                            let pts = Shape.roundedRectPoints(r, radii: radii)
                            let px = pts.map(shapeAt)
                            for (indices, aaMask) in Shape.triangulate(pts) {
                                instances.append(ShapeGradientPaint.triangleInstance(
                                    px[indices[0]], px[indices[1]], px[indices[2]], aa: UInt32(aaMask), fill: col,
                                    clip: activeClip, fade: activeFade))
                                marks.append(0)
                            }
                            continue
                        }
                        guard let emittedRect = rectEdgesPx(r) else { continue }
                        instances.append(RenderInstance(
                            rect: emittedRect,
                            radii: r4,
                            fill: col,
                            border: .zero,
                            params: SIMD4<Float>(0, KIND_RECT, 0, 1.0),
                            uv: .zero,
                            clip: activeClip,
                            fade: activeFade
                        ))
                        marks.append(0)
                    case .fillGradient, .fillCompoundGradient, .fillAreaGradient, .rectGradient:
                        continue // painted by `ShapeGradientPaint.pushProduction` above
                    case let .tris(points, colors):
                        let masks = ShapeTriangulate.outerEdgeMasks(forTrianglePoints: points)
                        for t in 0..<masks.count {
                            let color = colors[min(t, colors.count - 1)]
                            let col = premulSIMD4(applyPressColor(pressTint.color, to: color, frac: pressTint.frac), opacity: localOpacity, srgb: srgbBlend)
                            let v0 = shapeAt(points[t * 3])
                            let v1 = shapeAt(points[t * 3 + 1])
                            let v2 = shapeAt(points[t * 3 + 2])
                            let minX = min(v0.x, min(v1.x, v2.x))
                            let minY = min(v0.y, min(v1.y, v2.y))
                            let maxX = max(v0.x, max(v1.x, v2.x))
                            let maxY = max(v0.y, max(v1.y, v2.y))
                            instances.append(RenderInstance(
                                rect: SIMD4<Float>(minX, minY, maxX - minX, maxY - minY),
                                radii: SIMD4<Float>(v0.x, v0.y, v1.x, v1.y),
                                fill: col,
                                border: .zero,
                                params: SIMD4<Float>(Float(masks[t]), KIND_TRIANGLE, 0, 1.0),
                                uv: SIMD4<Float>(v2.x, v2.y, 0, 0),
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                    }
                }
            }

            if !elPtr.pointee.shapes.isEmpty || elPtr.pointee._cold?.shapeBuilder != nil {
                let drawFrac = (presented?.draw ?? 1.0).clamped(to: 0...1)
                for shape in elPtr.pointee.shapes { paintShape(shape, drawFrac: drawFrac) }
                if let builder = elPtr.pointee._cold?.shapeBuilder {
                    paintShape(builder(Vec2(effRect.width, effRect.height), scale), drawFrac: drawFrac)
                }
            }

            // 10. Icon (`SVGIcon`) & TerminalGrid
            if elPtr.pointee.iconPayload != nil || elPtr.pointee.terminalGridPayload != nil {
                paintHeaderIconAndTerminalGrid(
                    el: elPtr.pointee,
                    node: nodePtr.pointee,
                    nid: nid,
                    myElementIndex: myElementIndex,
                    effRect: effRect,
                    rectPx: rectPx,
                    exactEdgesPx: exactEdgesPx,
                    paintedEdges: paintedEdges,
                    activeClip: activeClip,
                    activeFade: activeFade,
                    sc: sc,
                    scale: scale,
                    effBlur: effBlur,
                    localOpacity: localOpacity,
                    pressTint: pressTint,
                    liveTextColor: liveTextColor,
                    defaultForeground: defaultForeground,
                    inheritedSnap: inheritedSnap,
                    canSnap: canSnap,
                    unscaled: unscaled,
                    boxGliding: boxGliding,
                    inFlight: inFlight,
                    nodeScaleMotion: nodeScaleMotion,
                    parentIsRotated: parentIsRotated,
                    parentInCache: parentInCache,
                    hasChildren: hasChildren,
                    publishHitGeometry: publishHitGeometry,
                    loopVisible: loopVisible,
                    loopRotation: loop?.rotation,
                    lcdAvailable: elPtr.pointee.terminalGridPayload != nil ? supportsLCDMasks() : false,
                    now: now,
                    paintStore: paintStore,
                    motionRasterActive: motionRasterGlyphs != nil,
                    motionGlyphMasks: &motionGlyphMasks,
                    instances: &instances,
                    marks: &marks,
                    glyphFixups: &glyphFixups,
                    imageFixups: &imageFixups,
                    usedLCD: &usedLCD
                )
            }

            // 11. Text (`editLens` textInput / `plainText` / `richSpans` / `advanceIn`)
            let isTextFlightTarget = !activeTextFlights.isEmpty && activeTextFlights.contains { $0.targetNodeId == nid }
            func rasterWindow(clip: SIMD4<Float>, originY: Float) -> TextRasterWindow? {
                let margin = effBlur * scale * 3 + (effectSpec?.bleed ?? 0) * max(sc.x, sc.y) * scale + 2
                return TextRasterWindow.paint(top: clip.y, bottom: clip.w, viewport: viewport.y * scale,
                                              origin: originY, scale: sc.y * scale, margin: margin,
                                              transformed: parentIsRotated || abs(effectiveRotate) > 1e-4 ||
                                                parentInCache || cacheEligible || isTextFlightTarget)
            }
            @inline(never)
            func paintField(_ value: TextEdit) {
                var edit = value
                if elPtr.pointee.isSecure {
                    edit.isSecure = true
                    if let revealed = elPtr.pointee.revealedOverride { edit.isRevealed = revealed }
                }
                let textTop = effRect.y + elPtr.pointee.layout.padding.top * sc.y
                let innerW = max(0, (effRect.width - (elPtr.pointee.layout.padding.left + elPtr.pointee.layout.padding.right) * sc.x) / max(1e-4, sc.x))
                let resolvedInput = ElDisplayResolver.resolveInput(
                    el: elPtr.pointee,
                    edit: edit,
                    innerWidth: innerW,
                    pxScale: rasterScale * scale
                )
                let defaultTextColor = liveTextColor ?? elPtr.pointee.textColor ?? defaultForeground
                let textCol = resolvedInput.showingPlaceholder
                    ? elPtr.pointee.fieldPlaceholderColor(foreground: defaultForeground)
                    : defaultTextColor
                let inputClipEdges = intersectClipRects(activeClip, boundsClipPx)
                let inputWindow = rasterWindow(clip: inputClipEdges, originY: textTop * scale)
                let layout = textSystem.layoutInput(
                    text: resolvedInput.renderedString, spans: resolvedInput.spans, pills: resolvedInput.pills,
                    style: resolvedInput.style, maxWidth: resolvedInput.maxWidthForShape,
                    pixelScale: rasterScale * scale, emitGlyphs: !resolvedInput.renderedString.isEmpty,
                    keep: resolvedInput.isSecure ? .secret : .cached,
                    request: Self.paragraphRequest(field: nid, el: elPtr.pointee, edit: edit, resolved: resolvedInput),
                    rasterWindow: inputWindow
                )
                let inputBox = prepareVisibleParagraphs(in: layout, field: nid, window: inputWindow)
                let fieldStyleMode = elPtr.pointee.textStyle.fontSmoothing == .systemDefault ? textSystem.smoothing : elPtr.pointee.textStyle.fontSmoothing
                let (outlineMode, lcdLayout, lcdFilter, lcdMask) = directOutlineMode(elPtr.pointee.textStyle.fontSmoothing, node: nid, moving: nodeScaleMotion != .still)
                let shaped = inputBox.shaped
                let scrollX = computeSingleLineScroll(
                    path: nodePath, edit: edit, shaped: shaped, isFocused: focused,
                    showingPlaceholder: resolvedInput.showingPlaceholder, innerWidthPt: innerW, pixelScale: inputBox.pixelScale
                )
                let textLeft = effRect.x + (elPtr.pointee.layout.padding.left - scrollX) * sc.x
                let forceScaled = nodeScaleMotion != .still
                    || abs(sc.x - rasterScale) > 1e-4
                    || abs(sc.y - rasterScale) > 1e-4
                if resolvedInput.style.hasBlockInsets {
                    RichTextFieldRender.emitBlockDecorations(
                        blocks: resolvedInput.blocks, softBreaks: edit.softBreaks,
                        richStyle: resolvedInput.richStyle, displayText: resolvedInput.showingPlaceholder ? "" : resolvedInput.renderedString, shaped: shaped,
                        textSystem: textSystem, font: resolvedInput.showingPlaceholder ? elPtr.pointee.textStyle : resolvedInput.style, textColor: defaultTextColor,
                        innerW: innerW * sc.x, textOriginX: textLeft, textOriginY: textTop,
                        scaleVec: sc, pxScale: scale, shapingScale: rasterScale * scale,
                        rect: { rect, radius, color in
                            instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: radius),
                                fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                                params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: activeFade))
                            marks.append(0)
                        },
                        glyph: { rect, glyph, color in
                            let ink = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                            appendTextGlyph(glyph, rect: rect, ink: ink, clip: inputClipEdges, fade: activeFade, forceScaled: forceScaled,
                                            outlineMode: outlineMode, lcdLayout: lcdLayout, lcdFilter: lcdFilter, lcdMask: lcdMask, styleMode: fieldStyleMode)
                        }
                    )
                }
                emitTextBackdropsAndPills(
                    nodeId: nid,
                    shaped: shaped,
                    textLeft: textLeft,
                    textTop: textTop,
                    sc: sc,
                    rasterScale: rasterScale,
                    localOpacity: localOpacity,
                    spanRadius: elPtr.pointee.elSpanRadius,
                    defaultTextColor: defaultTextColor,
                    clipEdges: inputClipEdges,
                    fade: activeFade,
                    rotated: parentIsRotated || abs(effectiveRotate) > 1e-4,
                    restingImage: !inheritedSnap.off && nodeScaleMotion == .still && !boxGliding && unscaled && !(parentIsRotated || abs(effectiveRotate) > 1e-4)
                )
                if focused && edit.hasSelection && edit.preedit == nil && !resolvedInput.showingPlaceholder {
                    let displayRange = resolvedInput.selectionRange(for: edit)
                    let color = elPtr.pointee.fieldSelectionColor(foreground: defaultForeground, active: caretWindowFocused)
                    let fill = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                    for box in textSystem.selectionRects(in: shaped, utf8Range: displayRange, pixelScale: inputBox.pixelScale) {
                        let rect = TextBoxGeometry.pixelRect(origin: SIMD2(textLeft, textTop),
                            box: SIMD4(box.x, box.y, max(2, box.z), box.w), k: SIMD2(sc.x, sc.y), pxScale: scale)
                        instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: 2 * scale),
                            fill: fill, border: .zero, params: SIMD4(0, KIND_RECT, 0, 1),
                            uv: .zero, clip: inputClipEdges, fade: activeFade))
                        marks.append(0)
                    }
                }
                let departing = (elPtr.pointee.spellcheck || resolvedInput.showingPlaceholder) && activeTextFlights.contains {
                    FlightSelector.selects($0.state.sourceKey, path: nodePath, key: nodePtr.pointee.key)
                        && $0.state.alphas(target: $0.state.destination, now: now, reducedMotion: reducedMotion).source > 0
                }
                if elPtr.pointee.spellcheck && !resolvedInput.isSecure && !isExiting && !departing {
                    let color = premulSIMD4(FieldSpelling.color, opacity: localOpacity, srgb: srgbBlend)
                    fieldSpelling.paint(edit: edit, focusedPath: focused ? nodePath : nil,
                        now: currentTime, box: inputBox, system: textSystem,
                        origin: Vec2(textLeft, textTop), scale: sc, pixels: scale,
                        clip: inputClipEdges, rotated: parentIsRotated || abs(effectiveRotate) > 1e-4) { marker, radius in
                            instances.append(RenderInstance(rect: marker, radii: SIMD4(repeating: radius), fill: color,
                                border: .zero, params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: activeFade))
                            marks.append(0)
                        }
                } else if focused {
                    fieldSpelling.watch = nil
                }
                let fieldMarks = resolvedInput.showingPlaceholder || resolvedInput.isSecure ? [] : elPtr.pointee.textHighlights ?? []
                for quad in TextHighlightPainter.fieldQuads(
                    marks: fieldMarks, box: inputBox, system: textSystem,
                    origin: Vec2(textLeft, textTop), transform: sc, pixelScale: scale
                ) {
                    instances.append(RenderInstance(
                        rect: quad.rect, radii: SIMD4(repeating: quad.cornerRadius),
                        fill: premulSIMD4(quad.bg, opacity: localOpacity, srgb: srgbBlend),
                        border: quad.ring.map { premulSIMD4($0.color, opacity: localOpacity, srgb: srgbBlend) } ?? .zero,
                        params: SIMD4(quad.ring?.width ?? 0, KIND_RECT, 0, 1),
                        uv: .zero, clip: inputClipEdges, fade: activeFade
                    ))
                    marks.append(0)
                }
                let inputGlyphs: [PositionedGlyph]
                if isTextFlightTarget || (resolvedInput.showingPlaceholder && departing) {
                    inputGlyphs = []
                } else if let paragraphs = inputBox.paragraphs {
                    let top = (inputClipEdges.y / scale - textTop) * paragraphs.scale / max(sc.y, 1e-4)
                    let bottom = (inputClipEdges.w / scale - textTop) * paragraphs.scale / max(sc.y, 1e-4)
                    let allRows = parentIsRotated || abs(effectiveRotate) > 1e-4
                    let rows = allRows ? (-Float.infinity, Float.infinity) : (top, bottom)
                    if paragraphs.waiting { textRows[nid] = rows }
                    inputGlyphs = paragraphs.glyphs(top: rows.0, bottom: rows.1, using: textSystem, inks: inputBox.spanInks)
                } else {
                    inputGlyphs = shaped.glyphs
                }
                for gq in inputGlyphs {
                    if let window = inputWindow,
                       gq.rect.y + gq.rect.w < window.lowerY || gq.rect.y > window.upperY { continue }
                    let gx = (textLeft + gq.rect.x * sc.x) * scale
                    let gy = (textTop + gq.rect.y * sc.y) * scale
                    let gw = max(1.0, gq.rect.z * sc.x * scale)
                    let gh = max(1.0, gq.rect.w * sc.y * scale)
                    if !parentIsRotated, abs(effectiveRotate) <= 1e-4, gx + gw < inputClipEdges.x || gx > inputClipEdges.z { continue }
                    let ink = fieldMarks.last { $0.fg != nil && $0.byteRange.contains(gq.utf8Offset) }?.fg ?? gq.color ?? textCol
                    let gcol = premulSIMD4(ink, opacity: localOpacity, srgb: srgbBlend)
                    appendTextGlyph(gq, rect: SIMD4(gx, gy, gw, gh), ink: gcol,
                                    clip: inputClipEdges, fade: activeFade, forceScaled: forceScaled,
                                    outlineMode: outlineMode, lcdLayout: lcdLayout, lcdFilter: lcdFilter, lcdMask: lcdMask, styleMode: fieldStyleMode)
                }
                if focused {
                    let offset = displayCaretByteOffset(for: edit, showingPlaceholder: resolvedInput.showingPlaceholder)
                    let x: Float
                    let y: Float
                    let width: Float
                    let height: Float
                    var customImeArea: [Float]? = nil
                    if let geoLines = elPtr.pointee.textGeometryLines,
                       let g = TextGeometryLine.caret(lines: geoLines, content: edit.displayString, at: offset) {
                        x = rectPx.x / scale + g.x * sc.x
                        y = rectPx.y / scale + (g.y + g.z * 0.1) * sc.y
                        width = max(1.5, 1.5 * sc.x)
                        height = g.z * 0.8 * sc.y
                        let cyTop = rectPx.y / scale + g.y * sc.y
                        let chFull = g.z * sc.y
                        if let pre = edit.preedit {
                            let base = edit.selectedUTF8Range.lowerBound
                            let activeClause = edit.effectivePreeditClauses().first(where: { $0.isTarget })
                                ?? edit.effectivePreeditClauses().first
                            let ta = activeClause?.utf8Range.lowerBound ?? (pre.cursor?.lowerBound ?? 0)
                            let tb = activeClause?.utf8Range.upperBound ?? (pre.cursor?.upperBound ?? pre.text.utf8.count)
                            let a = TextGeometryLine.caret(lines: geoLines, content: edit.displayString, at: base + ta)
                            let b = tb > ta
                                ? TextGeometryLine.caretEnd(lines: geoLines, content: edit.displayString, at: base + tb)
                                : TextGeometryLine.caret(lines: geoLines, content: edit.displayString, at: base + tb)
                            if let a, let b, abs(a.y - b.y) < 0.5 && b.x > a.x {
                                customImeArea = [rectPx.x / scale + a.x * sc.x, rectPx.y / scale + a.y * sc.y, (b.x - a.x) * sc.x, a.z * sc.y]
                            } else if let a {
                                customImeArea = [rectPx.x / scale + a.x * sc.x, rectPx.y / scale + a.y * sc.y, 2.0 * sc.x, a.z * sc.y]
                            } else {
                                customImeArea = [x, cyTop, 2.0 * sc.x, chFull]
                            }
                        } else {
                            customImeArea = [x, cyTop, 2.0 * sc.x, chFull]
                        }
                    } else {
                        let caret = textSystem.caretRect(in: shaped, utf8Offset: offset, upstream: edit.caretAffinity == .upstream, pixelScale: inputBox.pixelScale)
                        x = textLeft + caret.x * sc.x
                        y = textTop + caret.y * sc.y
                        width = caret.z * sc.x
                        height = caret.w * sc.y
                    }
                    if publishHitGeometry, let report = newCaptured[myElementIndex] {
                        report.info.caret = [x, y, width, height]
                    }
                    if publishHitGeometry && !elPtr.pointee.isSecure && !isExiting {
                        imeArea = customImeArea ?? [x, y, max(2.0, width), height]
                    }
                    let caretRectPx = SIMD4(x * scale, y * scale, max(2, width * scale), height * scale)
                    let caretInClip = caretRectPx.z > 0 && caretRectPx.w > 0
                        && caretRectPx.x + caretRectPx.z > inputClipEdges.x
                        && caretRectPx.x < inputClipEdges.z
                        && caretRectPx.y + caretRectPx.w > inputClipEdges.y
                        && caretRectPx.y < inputClipEdges.w
                    if caretWindowFocused && caretInClip {
                        let fp = CaretFingerprint.forInput(node: nid, edit: edit)
                        let allowBlink = elPtr.pointee.caretBlinkEnabled && !edit.hasSelection && edit.preedit == nil
                        if !publishHitGeometry || caretBlinkVisible(target: fp, allowBlink: allowBlink) {
                            let color = elPtr.pointee.fieldCaretColor(foreground: defaultForeground)
                            instances.append(RenderInstance(
                                rect: caretRectPx,
                                radii: SIMD4(repeating: scale), fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend),
                                border: .zero, params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: activeFade
                            ))
                            marks.append(0)
                        }
                    }
                }
            }
            @inline(never)
            func paintLabel() {
                let resolvedText = ElDisplayResolver.resolveText(
                    el: elPtr.pointee,
                    rawText: elPtr.pointee.plainText,
                    isSecure: elPtr.pointee.isSecure
                )
                let (outlineMode, lcdLayout, lcdFilter, lcdMask) = directOutlineMode(resolvedText.style.fontSmoothing, node: nid, moving: nodeScaleMotion != .still)
                let raster = isTextFlightTarget ? nil : labelRasters.raster(scale: rasterScale, still: nodeScaleMotion == .still)
                let shapeScale = raster == nil ? rasterScale * scale : scale
                let restsExact = TextBoxGeometry.restsExact(
                    isInput: false, scaleStill: nodeScaleMotion == .still && abs(rasterScale - 1) < 1e-5,
                    scale: SIMD2<Float>(sc.x, sc.y)
                )
                let exactOffset = restsExact ? TextBoxGeometry.leafExactOff(
                    rest: snapParent, rigid: inheritedSnap.steady * scale, containPx: inheritedSnap.contain * scale, shifted: textShifted
                ) : .zero
                let pad = elPtr.pointee.layout.padding
                let boxLeft = (paintedEdges.x + exactOffset.x) / scale + pad.left * sc.x
                let textTop = (paintedEdges.y + exactOffset.y) / scale + pad.top * sc.y
                let drawnInnerW = max(0, rectPx.z / scale - (pad.left + pad.right) * sc.x)
                let drawnInnerH = max(0, rectPx.w / scale - (pad.top + pad.bottom) * sc.y)
                let layoutInnerW = max(0, nodePtr.pointee.targetRect.width - pad.left - pad.right)
                let glidingText = boxGliding && unscaled && nodeScaleMotion == .still
                let glide = glidingText ? Vec2(PixelSnap.textGlide(paintedEdges.x), PixelSnap.textGlide(paintedEdges.y)) : .zero
                let glideOffset = glidingText ? SIMD2<Float>(paintedEdges.x - paintedEdges.x.rounded(), paintedEdges.y - paintedEdges.y.rounded()) : .zero
                let restY = textTop * scale - glideOffset.y
                let defaultTextColor = applyPressColor(pressTint.color, to: liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? elPtr.pointee.textColor ?? defaultForeground, frac: pressTint.frac)
                let inkMode = resolvedText.style.fontSmoothing == .systemDefault ? textSystem.smoothing : resolvedText.style.fontSmoothing
                let wrapWidth = TextBoxGeometry.wrapWidth(layoutInnerW, scale: shapeScale)
                let isRotatedScope = parentIsRotated || abs(effectiveRotate) > 1e-4
                let inCacheScope = parentInCache || cacheEligible
                let window = rasterWindow(clip: activeClip, originY: restY)
                var shaped = GlyphAtlas.withBaseInk(defaultTextColor, mode: inkMode, system: textSystem) {
                    #if os(WASI) && RUNE_BROWSER_TEXT
                    if restsExact, glide == .zero, raster == nil, motionRasterGlyphs == nil,
                       !isExiting, !isTextFlightTarget, !isRotatedScope, !inCacheScope, elPtr.pointee.liveText == nil,
                       elPtr.pointee.elRevealWordFade == nil, elPtr.pointee.textHighlights == nil, elPtr.pointee.elStrikes.isEmpty, !hasActiveTextLinks(elPtr.pointee),
                       selectableRanges[nodePath] == nil, let window, let measured = nodeTextLayouts[nid], !measured.isInput,
                       resolvedText.matchesMountedLabel(measured.box, using: textSystem, maxWidth: wrapWidth,
                                                        pixelScale: shapeScale, window: window) {
                        let offset = TextBoxGeometry.inlineOffset(align: elPtr.pointee.textStyle.align, wrap: resolvedText.style.wrap,
                            shaped: measured.box.shaped, innerWidth: drawnInnerW, textScale: sc.x, pixelScale: scale)
                        let current = measured.box.applyingSpanInks(resolvedText.spans)
                        if let painted = textSystem.browserLabelPaint(current, restingXPx: (boxLeft + offset) * scale, fresh: freshRaster) {
                            if current !== measured.box { nodeTextLayouts[nid]?.box = current }
                            return painted
                        }
                    }
                    #endif
                    if glide == .zero, !isExiting, let window, let measured = nodeTextLayouts[nid], !measured.isInput,
                       measured.box.paragraphs == nil,
                       let kept = resolvedText.retainedGlyphLayout(in: measured.box, using: textSystem, maxWidth: wrapWidth,
                                                                   pixelScale: shapeScale, window: window) {
                        if kept !== measured.box { nodeTextLayouts[nid]?.box = kept }
                        return kept.shaped
                    }
                    if !isExiting, let byLineReq = Self.staticByLineParagraphRequest(
                        nodeId: nid, el: elPtr.pointee, style: resolvedText.style,
                        spans: resolvedText.spans, pills: resolvedText.pills
                    ) {
                        let hasSpans = (resolvedText.spans?.isEmpty == false)
                        let shapeMaxW: Float? = (resolvedText.style.wrap == .noWrap && resolvedText.style.maxLines == 0) ? nil : wrapWidth
                        let laid = textSystem.layoutInput(
                            text: hasSpans ? "" : resolvedText.displayedText,
                            spans: resolvedText.spans,
                            pills: resolvedText.pills,
                            style: resolvedText.style,
                            maxWidth: shapeMaxW,
                            pixelScale: shapeScale,
                            emitGlyphs: true,
                            request: byLineReq,
                            rasterWindow: window
                        )
                        let box = prepareVisibleParagraphs(in: laid, field: nid, window: window)
                        nodeTextLayouts[nid] = RetainedLayoutCoordinator.TextLayoutRecord(box: box, isInput: false)
                        return box.shaped
                    }
                    return resolvedText.shape(using: textSystem, maxWidth: wrapWidth, pixelScale: shapeScale,
                                              emitGlyphs: true, glidePx: glide, rasterWindow: window)
                }
                let labelParagraphBox: TextLayoutBox? = (!isExiting && elPtr.pointee.isByLine)
                    ? (nodeTextLayouts[nid]?.box).flatMap { $0.paragraphs != nil ? $0 : nil }
                    : nil
                let textLeft = boxLeft + TextBoxGeometry.inlineOffset(align: elPtr.pointee.textStyle.align,
                    wrap: resolvedText.truncateFade ? .noWrap : resolvedText.style.wrap, shaped: shaped,
                    innerWidth: drawnInnerW, textScale: sc.x, pixelScale: scale)
                let restOrigin = SIMD2<Float>(textLeft * scale - glideOffset.x, restY)
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if restsExact, let native = shaped.desktopRestingText {
                    _ = native.place(&shaped, at: restOrigin.x, atlas: textSystem.glyphAtlas)
                }
                #endif
                let forceScaled = nodeScaleMotion != .still
                    || abs(sc.x - rasterScale) > 1e-4
                    || abs(sc.y - rasterScale) > 1e-4
                var glyphClipEdges = activeClip
                var glyphFade = activeGlyphBaseFade
                if resolvedText.truncateFade || elPtr.pointee.liveText != nil {
                    let baseClipRect = SIMD4<Float>(activeClip.x, activeClip.y, max(0, activeClip.z - activeClip.x), max(0, activeClip.w - activeClip.y))
                    let fadeRes = ElDisplayResolver.truncateFadeParams(
                        el: elPtr.pointee,
                        shaped: shaped,
                        innerW: drawnInnerW,
                        innerH: drawnInnerH,
                        exactInnerWPx: drawnInnerW * scale,
                        layoutInnerW: layoutInnerW,
                        scaleVec: sc,
                        pxScale: scale,
                        textOriginX: boxLeft,
                        textOriginY: textTop,
                        baseClipPx: baseClipRect
                    )
                    glyphClipEdges = SIMD4<Float>(
                        fadeRes.glyphClip.x,
                        fadeRes.glyphClip.y,
                        fadeRes.glyphClip.x + fadeRes.glyphClip.z,
                        fadeRes.glyphClip.y + fadeRes.glyphClip.w
                    )
                    if resolvedText.truncateFade && fadeRes.isTruncated {
                        let (pw, po) = unpackFade(glyphFade)
                        var widths = pw
                        var origins = SIMD4<Float>(
                            activeClip.x - po.x * abs(pw.x),
                            activeClip.y - po.y * abs(pw.y),
                            activeClip.z + po.z * abs(pw.z),
                            activeClip.w + po.w * abs(pw.w)
                        )
                        let bounds = fadeRes.boxBoundsPx
                        let own = fadeRes.glyphFadeLTRB
                        for edge in 0..<4 {
                            let inset = edge < 2 ? (bounds[edge] - origins[edge]) : (origins[edge] - bounds[edge])
                            let o = abs(own[edge])
                            let w = abs(widths[edge])
                            if o > 0 && (w == 0 || o >= w || inset >= w) {
                                widths[edge] = own[edge]
                                origins[edge] = bounds[edge]
                            }
                        }
                        var packed = packFade(width: widths, origin: origins, clip: glyphClipEdges)
                        packed.w = glyphFade.w
                        glyphFade = packed
                    } else if elPtr.pointee.liveText != nil && fadeRes.isTruncated {
                        glyphClipEdges = SIMD4<Float>(
                            fadeRes.glyphClip.x,
                            fadeRes.glyphClip.y,
                            fadeRes.glyphClip.x + fadeRes.glyphClip.z,
                            fadeRes.glyphClip.y + fadeRes.glyphClip.w
                        )
                    }
                }
                let shownMargin = effBlur * scale * 3.0 + (effectSpec.map { $0.bleed * max(sc.x, sc.y) * scale } ?? 0) + 2.0
                let shownY0 = (!isRotatedScope && !inCacheScope) ? max(activeClip.y, -shownMargin) : activeClip.y
                let shownY1 = (!isRotatedScope && !inCacheScope) ? min(activeClip.w, viewport.y * scale + shownMargin) : activeClip.w
                let baseLinePt = resolvedText.style.lineHeight ?? resolvedText.style.size
                let spanMaxPt = resolvedText.spans?.compactMap(\.size).max() ?? 0
                let emPt = max(max(resolvedText.style.size, baseLinePt), spanMaxPt)
                let bandPadPx = 2.0 * emPt * sc.y * scale + 2.0 / max(1e-4, shapeScale)
                let visibleMinY = shownY0 - bandPadPx
                let visibleMaxY = shownY1 + bandPadPx
                var selectionInk: SelectablePaintInk?
                if (!selectableRanges.isEmpty && selectableRanges[nodePath] != nil) || (!markedPaths.isEmpty && markedPaths.contains(nodePath)) {
                    func paintSelection(_ rect: SIMD4<Float>, _ straight: SIMD4<Float>, radius: Float, reach: Float?) {
                        let color = SIMD4(straight.x * straight.w, straight.y * straight.w,
                                          straight.z * straight.w, straight.w)
                        let radii = SIMD4<Float>(repeating: radius)
                        func makeRect(_ box: SIMD4<Float>) -> RenderInstance {
                            RenderInstance(rect: box, radii: radii, fill: color, params: SIMD4(0, KIND_RECT, 0, 1),
                                           clip: glyphClipEdges, fade: glyphFade)
                        }
                        if let reach {
                            let prior = instances.count
                            SelectionRunExtender.join(into: &instances, rect: rect, fill: color, radii: radii,
                                clip: glyphClipEdges, turn: isRotatedScope ? 1 : 0, reach: reach, makePrimitive: makeRect)
                            if instances.count != prior { marks.append(0) }
                        } else {
                            instances.append(makeRect(rect))
                            marks.append(0)
                        }
                    }
                    selectionInk = emitSelectableHighlightIfNeeded(
                        snap: nodePtr.pointee, el: elPtr.pointee, isExiting: isExiting, activeSelectionRanges: selectableRanges,
                        textOriginX: textLeft, textOriginY: textTop, scaleVec: sc, pxScale: scale,
                        localAlpha: localOpacity, shaped: shaped,
                        emitMark: { paintSelection($0, $1, radius: 0, reach: nil) },
                        emitHighlight: { paintSelection($0, $1, radius: $2, reach: $3) }
                    )
                }
                let linkInks: [TextLinkInkRange] = (hasActiveTextLinks(elPtr.pointee) && !isExiting)
                    ? recordAndEmitTextLinks(
                        snap: nodePtr.pointee, el: elPtr.pointee, text: resolvedText.displayedText, authoredText: resolvedText.authoredText,
                        caseMap: resolvedText.caseMap, shaped: shaped, elided: shaped.elided,
                        textOriginX: textLeft, textOriginY: textTop, scaleVec: sc, pxScale: scale, shapeScale: shapeScale,
                        localAlpha: localOpacity, defaultTextColor: defaultTextColor, isFocused: focused,
                        isExiting: isExiting, shouldEmit: !isTextFlightTarget, visClip: visibleClipPt, linkBoxes: &newLinkBoxes
                    ) { rect, radius, fill, border, width in
                        instances.append(RenderInstance(
                            rect: rect, radii: SIMD4(repeating: radius),
                            fill: premulSIMD4(fill, opacity: localOpacity, srgb: srgbBlend),
                            border: premulSIMD4(border, opacity: localOpacity, srgb: srgbBlend),
                            params: SIMD4(width, KIND_RECT, 0, 1), uv: .zero, clip: glyphClipEdges, fade: glyphFade
                        ))
                        marks.append(0)
                    }
                    : []
                emitTextBackdropsAndPills(
                    nodeId: nid,
                    shaped: shaped,
                    textLeft: textLeft,
                    textTop: textTop,
                    sc: sc,
                    rasterScale: rasterScale,
                    localOpacity: localOpacity,
                    spanRadius: elPtr.pointee.elSpanRadius,
                    defaultTextColor: defaultTextColor,
                    clipEdges: activeClip,
                    fade: activeFade,
                    rotated: parentIsRotated || abs(effectiveRotate) > 1e-4,
                    restingImage: !inheritedSnap.off && nodeScaleMotion == .still && !boxGliding && unscaled && !(parentIsRotated || abs(effectiveRotate) > 1e-4),
                    cullY: isRotatedScope ? nil : (visibleMinY, visibleMaxY)
                )
                var combinedHighlights = elPtr.pointee.textHighlights ?? []
                let ringHls = ElDisplayResolver.spanRingHighlights(spanRings: resolvedText.spanRings, spans: resolvedText.spans)
                if !ringHls.isEmpty {
                    combinedHighlights.append(contentsOf: ringHls)
                }
                if !combinedHighlights.isEmpty && !resolvedText.displayedText.isEmpty {
                    let quads = TextHighlightPainter.quads(
                        highlights: combinedHighlights,
                        in: resolvedText.displayedText,
                        shaped: shaped,
                        textSystem: textSystem,
                        pixelScale: scale,
                        origin: .zero
                    )
                    for q in quads {
                        let hlRect = SIMD4<Float>(
                            textLeft * scale + q.rect.x,
                            textTop * scale + q.rect.y,
                            q.rect.z,
                            q.rect.w
                        )
                        if !isRotatedScope && (hlRect.y + hlRect.w < visibleMinY || hlRect.y > visibleMaxY) { continue }
                        let hlRadii = SIMD4<Float>(repeating: q.cornerRadius)
                        let bgColor = premulSIMD4(q.bg, opacity: localOpacity, srgb: srgbBlend)
                        if bgColor.w > 0.0005 {
                            instances.append(RenderInstance(
                                rect: hlRect,
                                radii: hlRadii,
                                fill: bgColor,
                                border: .zero,
                                params: SIMD4<Float>(0, KIND_RECT, 0, 1.0),
                                uv: .zero,
                                clip: activeClip,
                                fade: activeFade
                            ))
                            marks.append(0)
                        }
                        if let ring = q.ring, ring.width > 0 {
                            let ringColor = premulSIMD4(ring.color, opacity: localOpacity, srgb: srgbBlend)
                            if ringColor.w > 0.0005 {
                                instances.append(RenderInstance(
                                    rect: hlRect,
                                    radii: hlRadii,
                                    fill: .zero,
                                    border: ringColor,
                                    params: SIMD4<Float>(ring.width * scale, KIND_RECT, 0, 1.0),
                                    uv: .zero,
                                    clip: activeClip,
                                    fade: activeFade
                                ))
                                marks.append(0)
                            }
                        }
                    }
                }
                if !elPtr.pointee.elStrikes.isEmpty {
                    let strikeQuads = ShellSliceRenderHelpers.strikeQuads(
                        strikes: elPtr.pointee.elStrikes,
                        richSpans: elPtr.pointee.richSpans,
                        text: resolvedText.displayedText,
                        shaped: shaped,
                        textSystem: textSystem,
                        styleSize: elPtr.pointee.textStyle.size,
                        defaultTextColor: defaultTextColor,
                        textOriginX: textLeft,
                        textOriginY: textTop,
                        scaleVec: Vec2(1, 1),
                        pxScale: scale,
                        localAlpha: localOpacity,
                        srgbBlend: srgbBlend
                    )
                    for sq in strikeQuads {
                        if !isRotatedScope && (sq.rect.y + sq.rect.w < visibleMinY || sq.rect.y > visibleMaxY) { continue }
                        instances.append(RenderInstance(
                            rect: sq.rect,
                            radii: .zero,
                            fill: sq.color,
                            border: .zero,
                            params: SIMD4<Float>(0, KIND_RECT, 0, 1.0),
                            uv: .zero,
                            clip: activeClip,
                            fade: activeFade
                        ))
                        marks.append(0)
                    }
                }
                let revealClock = paintStore.nodeTimeScale(nid) != 1.0 ? paintStore.nodeTime(nid) : lastScaledAnimNow
                let wordFadeMask = ((elPtr.pointee.elRevealWordFade ?? -1) >= 0)
                    ? wordRevealStore.mask(for: nid, text: resolvedText.displayedText, shaped: shaped, textSystem: textSystem, pixelScale: scale, now: revealClock)
                    : nil
                let labelHasParagraphs = labelParagraphBox?.paragraphs != nil
                let labelGlyphs: [PositionedGlyph]
                if isTextFlightTarget {
                    labelGlyphs = []
                } else if let pBox = labelParagraphBox, let paragraphs = pBox.paragraphs {
                    let ls = paragraphs.scale
                    let rowPad = 2.0 * emPt * ls + 2.0 / max(1e-4, scale)
                    let rows: (Float, Float) = (!isRotatedScope && abs(sc.y) > 1e-4)
                        ? (
                            ((glyphClipEdges.y / scale - textTop) / sc.y) * ls - rowPad,
                            ((glyphClipEdges.w / scale - textTop) / sc.y) * ls + rowPad
                        )
                        : (-Float.infinity, Float.infinity)
                    if paragraphs.waiting { textRows[nid] = rows }
                    labelGlyphs = paragraphs.glyphs(top: rows.0, bottom: rows.1, using: textSystem, inks: pBox.spanInks)
                } else {
                    labelGlyphs = shaped.glyphs
                }
                // `El.textGradient` / `El.textStroke` / `El.textShadow` (Render/TextFxPaint.swift).
                let labelTextGradient = elPtr.pointee.textGradientSpec
                let labelGlyphEffects = elPtr.pointee.hasGlyphEffects
                let canRetain = !freshRaster && restsExact && !labelHasParagraphs && !forceScaled && !isRotatedScope && !inCacheScope
                    && glide == .zero && raster == nil && outlineMode == nil && !lcdMask
                    && inkMode == textSystem.smoothing && motionRasterGlyphs == nil
                    && elPtr.pointee.liveText == nil && pressTint.frac == 0 && selectionInk == nil
                    && elPtr.pointee.advanceInRun == nil && !elPtr.pointee.isSecure && elPtr.pointee.textHighlights == nil
                    && wordFadeMask == nil && linkInks.isEmpty && !labelGlyphs.isEmpty
                    && shaped.lineGlyphRanges.count == 1
                    && labelTextGradient == nil && !labelGlyphEffects
                let runInk = premulSIMD4(defaultTextColor, opacity: localOpacity, srgb: srgbBlend)
                let visible = SIMD4<Float>(glyphClipEdges.x, shownY0, glyphClipEdges.z, shownY1)
                let emitResets = textSystem.glyphAtlas.resets
                let retained = canRetain ? labelDraws[nid] : nil
                let reused = retained?.replay(
                    shaped: shaped, spans: resolvedText.spans, at: restOrigin, clip: glyphClipEdges, fade: glyphFade, visible: visible,
                    ink: runInk, opacity: localOpacity, baseline: shaped.lineBaselinesPx.first, scale: scale, smoothing: inkMode, srgb: srgbBlend, atlas: textSystem.glyphAtlas,
                    into: &instances, marks: &marks, fixups: &glyphFixups
                ) == true
                if reused {
                    nextLabelDraws[nid] = retained
                } else {
                    let firstDraw = instances.count
                    let firstFixup = glyphFixups.count
                    let firstImageFixup = imageFixups.count
                    var fxGlyphs: [(glyph: PositionedGlyph, rect: SIMD4<Float>, alpha: Float)] = []
                    let gradSampler = labelTextGradient.flatMap { grad in
                        TextGradientSampler(grad, box: SIMD4<Float>(
                            boxLeft * scale - glideOffset.x, restY,
                            max(drawnInnerW, shaped.size.x * sc.x) * scale, max(drawnInnerH, shaped.size.y * sc.y) * scale
                        ), srgb: srgbBlend)
                    }
                    var runBounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
                    let baselines = (restsExact && !labelHasParagraphs) ? TextBoxGeometry.roundedBaselines(originYPx: restOrigin.y, shaped: shaped) : []
                    let placements = TextBoxGeometry.GlyphPlacementBatch(shaped: shaped, atlas: textSystem.glyphAtlas,
                                                                         exact: !freshRaster && !labelHasParagraphs && (restsExact || raster != nil))
                    defer { placements?.finish() }
                    var baselineLine = 0
                    for (index, glyph) in labelGlyphs.enumerated() {
                        let wordAlpha = wordFadeMask?.alpha(for: glyph) ?? 1.0
                        let gAlpha = localOpacity * wordAlpha
                        if gAlpha <= 0.0005 { continue }
                        let (gq, placement) = TextBoxGeometry.paintGlyph(
                            glyph, index: index, shaped: shaped, origin: restOrigin, scale: SIMD2<Float>(sc.x, sc.y), pixelScale: scale,
                            restsExact: restsExact && !labelHasParagraphs, baselines: baselines, line: &baselineLine, atlas: textSystem.glyphAtlas,
                            raster: labelHasParagraphs ? nil : raster, placements: placements
                        )
                        if labelGlyphEffects { fxGlyphs.append((gq, placement, gAlpha)) }
                        if !isRotatedScope && (placement.y + placement.w < shownY0 || placement.y > shownY1 ||
                                               placement.x + placement.z < glyphClipEdges.x || placement.x > glyphClipEdges.z) { continue }
                        if canRetain {
                            runBounds.x = min(runBounds.x, placement.x)
                            runBounds.y = min(runBounds.y, placement.y)
                            runBounds.z = max(runBounds.z, placement.x + placement.z)
                            runBounds.w = max(runBounds.w, placement.y + placement.w)
                        }
                        let glyphBaseColor = selectionInk?.color(for: glyph) ?? linkInkColor(for: glyph, ranges: linkInks) ?? gq.color.map { applyPressColor(pressTint.color, to: $0, frac: pressTint.frac) } ?? defaultTextColor
                        let gcol = premulSIMD4(glyphBaseColor, opacity: gAlpha, srgb: srgbBlend)
                        var desktopOutline: TextOutlineGroup?
                        #if os(Linux) || os(Windows) || os(Android)
                        if outlineMode != nil, let native = shaped.desktopRestingText {
                            while baselineLine + 1 < shaped.lineGlyphRanges.count && index >= shaped.lineGlyphRanges[baselineLine].upperBound {
                                baselineLine += 1
                            }
                            desktopOutline = native.outlineGroup(for: gq, line: baselineLine, shaped: shaped, atlas: textSystem.glyphAtlas)
                        }
                        #endif
                        if let gradSampler, gq.color == nil, selectionInk?.color(for: glyph) == nil,
                           linkInkColor(for: glyph, ranges: linkInks) == nil,
                           let draw = textGradientGlyph(gq, rect: placement, sampler: gradSampler, alpha: gAlpha,
                                                        gamma: { textSystem.coverageExponent($0, mode: inkMode, srgbBlend: srgbBlend) },
                                                        clip: glyphClipEdges, fade: glyphFade) {
                            appendTextFx(draw, forceScaled: forceScaled)
                            continue
                        }
                        appendTextGlyph(gq, rect: placement, ink: gcol, clip: glyphClipEdges, fade: glyphFade,
                                        forceScaled: forceScaled, outlineMode: outlineMode, desktopOutline: desktopOutline,
                                        lcdLayout: lcdLayout, lcdFilter: lcdFilter, lcdMask: lcdMask, styleMode: inkMode)
                    }
                    if labelGlyphEffects, !fxGlyphs.isEmpty {
                        let draws = textEffectDraws(stroke: elPtr.pointee.textStrokeSpec, shadows: elPtr.pointee.textShadowSpecs,
                                                    glyphs: fxGlyphs, pxPerPt: scale * sc.x, srgb: srgbBlend,
                                                    clip: glyphClipEdges, fade: glyphFade)
                        spliceTextFx(draws, at: firstDraw, glyphFixupStart: firstFixup, imageFixupStart: firstImageFixup, forceScaled: forceScaled)
                    }
                    if canRetain, instances.count - firstDraw == labelGlyphs.count,
                       glyphFixups.count - firstFixup == labelGlyphs.count,
                       !lcdLayout.isSubpixel,
                       labelGlyphs.allSatisfy({ !$0.hasLCDMask }),
                       instances[firstDraw...].allSatisfy({ $0.params.y == KIND_GLYPH && $0.radii.x == 0 && $0.radii.w == 0 }) {
                        var draws: [RetainedLabelDraws.Draw] = []
                        var pages: Set<UInt16> = []
                        draws.reserveCapacity(labelGlyphs.count)
                        for fixup in glyphFixups[firstFixup...] {
                            draws.append(.init(instance: instances[fixup.index], page: fixup.page))
                            pages.insert(fixup.page)
                        }
                        let baseEm = max(resolvedText.style.size, resolvedText.style.resolvedLineHeight)
                        let maxEm = resolvedText.spans?.reduce(baseEm) { max($0, $1.size ?? baseEm) } ?? baseEm
                        let margin = max(16.0, 2.0 * maxEm * scale + 4.0)
                        let lead = RetainedLabelDraws.bandPenLead(shaped: shaped, lineRange: 0..<shaped.lineGlyphRanges.count, scale: scale)
                        let ltrUnindented = resolvedText.style.textIndent >= 0
                            && !shaped.primaryIsRTL
                            && elPtr.pointee.textStyle.align == .leading
                        let maxEmPx: Float = lcdLayout.isSubpixel ? 128.0 : 384.0
                        let complete = textSystem.glyphAtlas.pageCount < 8
                            && maxEm * scale <= maxEmPx
                            && textSystem.glyphAtlas.resets == emitResets
                        nextLabelDraws[nid] = RetainedLabelDraws(
                            source: .init(shaped, spans: resolvedText.spans), origin: restOrigin, bounds: runBounds,
                            margin: margin, lead: lead, ltrUnindented: ltrUnindented, complete: complete,
                            ink: runInk, opacity: localOpacity, baseline: shaped.lineBaselinesPx.first, scale: scale,
                            smoothing: inkMode, srgb: srgbBlend, pages: pages, resets: emitResets, draws: draws
                        )
                    }
                }
            }
            @inline(never)
            func finishPaint() {
                paintHeaderFinishOutlineAndMarks(
                    el: elPtr.pointee,
                    nodeIndex: nodePtr.pointee.index,
                    nodePath: nodePath,
                    isExiting: isExiting,
                    effInert: effInert,
                    effRect: effRect,
                    rectPx: rectPx,
                    radiiPx: radiiPx,
                    activeClip: activeClip,
                    activeFade: activeFade,
                    scale: scale,
                    localOpacity: localOpacity,
                    currentInheritedMark: currentInheritedMark,
                    markStartIdx: markStartIdx,
                    instances: &instances,
                    marks: &marks
                )
            }

            if let editLens {
                let value = editLens.get(state)
                #if DEBUG
                pendingTextPaint = {
                    paintField(value)
                    finishPaint()
                }
                #else
                paintField(value)
                finishPaint()
                #endif
            } else if (elPtr.pointee.plainText?.isEmpty == false) || (elPtr.pointee.richSpans?.isEmpty == false) || elPtr.pointee.advanceInRun != nil {
                #if DEBUG
                pendingTextPaint = {
                    paintLabel()
                    finishPaint()
                }
                #else
                paintLabel()
                finishPaint()
                #endif
            } else {
                finishPaint()
            }

            return (true, subtreeDynamic, paintEffOpacity, effBlur, rectPx, radiiPx, effInert, nextChildClip, nextChildTransform, isDissolveScope, needsLayer, outerLayerStarts, cacheEligible, myElementIndex, innerLayerStartIdx, surfaceStartIdx, glyphFixupStartIdx, imageFixupStartIdx, nodeScaleMotion, activeClip, activeFade, effScale, nodePaintHash, elideCache, needsFocusRing, effectiveRotate)
        }

        @inline(never)
        func paintNodeFooter(
            _ nodePtr: UnsafePointer<FlatNode>,
            elPtr: UnsafePointer<El<State>>,
            effectiveRotate: Float,
            needsFocusRing: Bool,
            activeClip: SIMD4<Float>,
            activeFade: SIMD4<UInt32>,
            effOpacity: Float,
            effBlur: Float,
            rectPx: SIMD4<Float>,
            radiiPx: SIMD4<Float>,
            needsLayer: Bool,
            outerLayerStarts: [Int],
            cacheEligible: Bool,
            subtreeDynamic: Bool,
            layerStartIdx: Int,
            surfaceStartIdx: Int,
            glyphFixupStartIdx: Int,
            imageFixupStartIdx: Int,
            effScale: Float,
            nodePaintHash: UInt64,
            elideCache: (sig: UInt64, relBounds: SIMD4<Float>, k: Float)?
        ) {
            let nid = nodePtr.pointee.nodeId
            let localOpacity = ((needsLayer ? 1.0 : effOpacity) * elPtr.pointee.elPaintAlpha).clamped(to: 0...1)

            // 13. Focus ring
            if needsFocusRing {
                let isExiting = !exitingIds.isEmpty && exitingIds.contains(nid)
                let snapPath = nodePtr.pointee.path
                if let overlay = resolvedFocusRingOverlay(
                    el: elPtr.pointee,
                    snapIndex: nodePtr.pointee.index,
                    snapPath: snapPath,
                    isExiting: isExiting,
                    effectiveInert: nodePtr.pointee.effectiveInert,
                    isFocused: focusedPath == snapPath && !isExiting,
                    forceFocusRings: forceFocusRings,
                    defaultRingOutline: cxSettings.viewDefaults.focusRing ?? Outline(width: 2.0, offset: elPtr.pointee.focusRingOffset, color: Tok.accent(0, dark: systemDark)),
                    devRect: rectPx,
                    devRadii: radiiPx,
                    pxScale: scale
                ) {
                    instances.append(RenderInstance(
                        rect: overlay.rect,
                        radii: SIMD4<Float>(
                            overlay.radii.x >= 0 ? overlay.radii.x : abs(radiiPx.x),
                            overlay.radii.y >= 0 ? overlay.radii.y : abs(radiiPx.y),
                            overlay.radii.z >= 0 ? overlay.radii.z : abs(radiiPx.z),
                            overlay.radii.w >= 0 ? overlay.radii.w : abs(radiiPx.w)
                        ),
                        fill: .zero,
                        border: premulSIMD4(overlay.color, opacity: localOpacity, srgb: srgbBlend),
                        params: SIMD4<Float>(overlay.widthPx, KIND_RECT, 0, 1.0),
                        uv: .zero,
                        clip: activeClip,
                        fade: activeFade
                    ))
                    marks.append(0)
                }
            }

            if needsLayer {
                let innerLayerIdx = layerStartIdx
                func truncateLayerChildren(signature: UInt64) {
                    while let last = elidedLayers.last, last.index >= innerLayerIdx {
                        elidedLayers.removeLast()
                    }
                    elidedLayers.append((innerLayerIdx, nid.rawValue, signature))
                    if instances.count > innerLayerIdx + 1 {
                        instances.removeSubrange((innerLayerIdx + 1)..<instances.count)
                        marks.removeSubrange((innerLayerIdx + 1)..<marks.count)
                    }
                    if glyphFixups.count > glyphFixupStartIdx {
                        glyphFixups.removeSubrange(glyphFixupStartIdx..<glyphFixups.count)
                    }
                    if imageFixups.count > imageFixupStartIdx {
                        imageFixups.removeSubrange(imageFixupStartIdx..<imageFixups.count)
                    }
                }
                if cacheEligible && !subtreeDynamic && newSurfaces.count == surfaceStartIdx && innerLayerIdx < instances.count {
                    if let elide = elideCache {
                        truncateLayerChildren(signature: elide.sig)
                        let b0 = floorf(rectPx.x + elide.relBounds.x * elide.k)
                        let b1 = floorf(rectPx.y + elide.relBounds.y * elide.k)
                        let b2 = ceilf(rectPx.x + elide.relBounds.z * elide.k)
                        let b3 = ceilf(rectPx.y + elide.relBounds.w * elide.k)
                        instances[innerLayerIdx].rect = SIMD4<Float>(b0, b1, max(0, b2 - b0), max(0, b3 - b1))
                        instances[innerLayerIdx].params.w = 1.0
                        instances[innerLayerIdx].radii = packU64ToFloat4(nid.rawValue)
                        instances[innerLayerIdx].uv = packU64ToFloat4(elide.sig)
                    } else {
                        let sig = hashCachedLayerContent(
                            instances: instances[(innerLayerIdx + 1)...],
                            glyphFixups: glyphFixups[glyphFixupStartIdx...],
                            imageFixups: imageFixups[imageFixupStartIdx...],
                            surfacesCount: 0,
                            origin: SIMD2<Float>(rectPx.x, rectPx.y),
                            size: SIMD2<Float>(rectPx.z, rectPx.w),
                            blurPx: effBlur * scale,
                            srgbBlend: srgbBlend,
                            subpixelGeometryHash: displayCtx.geometryHash,
                            glyphAtlas: textSystem.glyphAtlas,
                            imageVersion: imagePacker.version(at:),
                            userKey: elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheKey) as? UInt64
                        )
                        var bx0 = rectPx.x
                        var by0 = rectPx.y
                        var bx1 = rectPx.x + rectPx.z
                        var by1 = rectPx.y + rectPx.w
                        for inst in instances[(innerLayerIdx + 1)...] {
                            if inst.rect.z <= 0 || inst.rect.w <= 0 { continue }
                            if inst.params.y == KIND_LAYER_END { continue }
                            let grow = inst.params.z > 0.5 ? (inst.params.z * 3.0 + 1.0) : 0.0
                            bx0 = min(bx0, inst.rect.x - grow)
                            by0 = min(by0, inst.rect.y - grow)
                            bx1 = max(bx1, inst.rect.x + inst.rect.z + grow)
                            by1 = max(by1, inst.rect.y + inst.rect.w + grow)
                        }
                        let layerGrow = effBlur * scale > 0.05 ? ceilf(effBlur * scale * 3.0) : 0.0
                        bx0 = floorf(bx0 - layerGrow)
                        by0 = floorf(by0 - layerGrow)
                        bx1 = ceilf(bx1 + layerGrow)
                        by1 = ceilf(by1 + layerGrow)
                        let cw = max(0, bx1 - bx0)
                        let ch = max(0, by1 - by0)
                        if cw > 4096 || ch > 4096 {
                            elSliceRenderState.nodeCaches.removeValue(forKey: nid)
                        } else {
                            if abs(effectiveRotate) <= 1e-4 {
                                instances[innerLayerIdx].rect = SIMD4<Float>(bx0, by0, cw, ch)
                            }
                            let prev = elSliceRenderState.nodeCaches[nid]
                            let rel = SIMD4<Float>(bx0 - rectPx.x, by0 - rectPx.y, bx1 - rectPx.x, by1 - rectPx.y)
                            elSliceRenderState.nodeCaches[nid] = ElNodeCacheEntry(
                                signature: sig,
                                rasterScale: effScale,
                                scale: prev?.scale ?? effScale,
                                since: prev?.since ?? -.infinity,
                                envScale: scale,
                                isLivePhase: false,
                                relBounds: rel,
                                commitGen: commitGen,
                                paintHash: nodePaintHash
                            )
                        }
                        instances[innerLayerIdx].params.w = 1.0
                        instances[innerLayerIdx].radii = packU64ToFloat4(nid.rawValue)
                        instances[innerLayerIdx].uv = packU64ToFloat4(sig)
                        if residentCacheTracker.isResident(nodeId: nid.rawValue, signature: sig) {
                            truncateLayerChildren(signature: sig)
                        }
                    }
                }
                closeLayer(start: innerLayerIdx, surfaceStart: surfaceStartIdx)
            }
            for outerStart in outerLayerStarts.reversed() {
                closeLayer(start: outerStart, surfaceStart: surfaceStartIdx)
            }
        }

        var branches: [PaintBranch] = []
        var footers: [(slot: Int, header: PaintHeader)] = []

        func finishNode(_ nodePtr: UnsafePointer<FlatNode>, _ h: PaintHeader, dynamic subtreeDynamic: Bool) {
            nodePtr.pointee.element.withValuePointer { elPtr in
                paintNodeFooter(
                    nodePtr,
                    elPtr: elPtr,
                    effectiveRotate: h.effectiveRotate,
                    needsFocusRing: h.needsFocusRing,
                    activeClip: h.activeClip,
                    activeFade: h.activeFade,
                    effOpacity: h.effOpacity,
                    effBlur: h.effBlur,
                    rectPx: h.rectPx,
                    radiiPx: h.radiiPx,
                    needsLayer: h.needsLayer,
                    outerLayerStarts: h.outerLayerStarts,
                    cacheEligible: h.cacheEligible,
                    subtreeDynamic: subtreeDynamic,
                    layerStartIdx: h.layerStartIdx,
                    surfaceStartIdx: h.surfaceStartIdx,
                    glyphFixupStartIdx: h.glyphFixupStartIdx,
                    imageFixupStartIdx: h.imageFixupStartIdx,
                    effScale: h.effScale,
                    nodePaintHash: h.nodePaintHash,
                    elideCache: h.elideCache
                )
            }
        }

        @discardableResult
        func paintSubtree(
            _ rootSlot: Int,
            mountedBase: UnsafePointer<FlatNode>?,
            exitBase: UnsafePointer<FlatNode>?,
            parentClip: RenderClipState,
            inheritedSnap: PixelSnap.Inherit,
            inheritedStickyShift: Vec2 = .zero,
            inheritedInert: Bool,
            parentOpacity: Float,
            enclosingLayerOpacity: Float = 1,
            inheritedTransform: PresentedTransform = .identity,
            parentIsDissolve: Bool = false,
            parentScaleMotion: PaintScaleMotion = .still,
            parentElementIndex: Int? = nil,
            parentHitScope: RenderHitScope? = nil,
            allowRaised: Bool = false,
            parentInCache: Bool = false,
            parentIsRotated: Bool = false,
            parentBrightness: Float = 1
        ) -> Bool {
            if let parentHitScope { hitScopesByDepth[0] = parentHitScope }
            var nextSlot: Int? = rootSlot
            var context = PaintContext(
                clip: parentClip, inert: inheritedInert, groupHover: 0, snap: inheritedSnap, stickyShift: inheritedStickyShift, opacity: parentOpacity, enclosingOpacity: enclosingLayerOpacity,
                transform: inheritedTransform, dissolve: parentIsDissolve, scaleMotion: parentScaleMotion,
                element: parentElementIndex, allowRaised: allowRaised, inCache: parentInCache, rotated: parentIsRotated, hitDepth: 0,
                brightness: parentBrightness
            )
            var dynamic = false
            // Slots address both mounted and exiting nodes throughout this paint. Retain only
            // traversal state on the heap so deep trees also fit native UI thread stacks.
            while let slot = nextSlot {
                nextSlot = nil
                let nodePtr = slot >= 0 ? (mountedBase! + slot) : (exitBase! + (~slot))
                if hasRaised && !context.allowRaised && nodePtr.pointee.el.isRaised {
                    let savedScope = publishHitGeometry && context.element != nil ? hitScopesByDepth[context.hitDepth] : nil
                    collectedRaisedNodes.append((slot, newElements.count, savedScope))
                    dynamic = true
                } else {
                    let savedMark = currentInheritedMark
                    let children = topology.children(at: slot)
                    let nodeId = nodePtr.pointee.nodeId
                    let presented = presentedSlots.isEmpty
                        ? presentedById[nodeId] : frameOut.nodes[presentedSlots[slot]]
                    let loop = loopSamples.isEmpty ? nil : loopSamples[nodeId]
                    let joinedGrowth = !slice2State.joinedRowsWithoutRevealMask.isEmpty && slice2State.joinedRowsWithoutRevealMask.contains(nodeId)
                    let didProject = canProjectGeometry && nodePtr.pointee.paintTraits.contains(.offscreenGeometry) && !joinedGrowth && loop == nil && presented != nil && nodePtr.pointee.element.withValuePointer { elPtr in
                        projectGeometry(slot, nodePtr, elPtr, presented!, &context, isLeaf: children.isEmpty)
                    }
                    if didProject {
                        if let child = children.first {
                            if children.count > 1 || currentInheritedMark != savedMark {
                                branches.append(PaintBranch(context: context, childEnd: children.endIndex,
                                    nextChild: children.startIndex + 1, hasFooter: false, savedMark: savedMark, dynamic: false))
                            }
                            nextSlot = child
                            continue
                        }
                        dynamic = false
                    } else {
                        var groupHover = context.groupHover
                        var snap = context.snap
                        var stickyShift = context.stickyShift
                        let authoredTurn = nodePtr.pointee.el.rotate
                        // A static monochrome icon leaf with a rotation loop turns its glyph directly
                        // via `params.x` without opening a rotated layer, so `loopStep` can step it (`45cbf2fb9`).
                        let isMonoRotIconLeaf: Bool = {
                            guard let (svg, _) = nodePtr.pointee.el.iconPayload,
                                  children.isEmpty,
                                  abs(authoredTurn) <= 1e-4,
                                  abs(presented?.rotate ?? 0) <= 1e-4,
                                  let spec = nodePtr.pointee.el.loopingSpec else { return false }
                            switch spec.kind {
                            case .rotation, .rotationPaced:
                                return textSystem.iconKind(svg) == .mono
                            default:
                                return false
                            }
                        }()
                        let turn = (presented?.rotate ?? authoredTurn) + (isMonoRotIconLeaf ? 0 : (loop?.rotation ?? 0))
                        let nodeBrightness = paintNodeBrightness(nodePtr, parent: context.brightness, inert: context.inert)
                        let firstOwnInstance = instances.count
                        let h: PaintHeader
                        // `paintNodeHeader`'s extracted helpers read `el.rotate`, so the element they see must
                        // carry the effective turn: borrow the authored element only when the turn matches.
                        if turn == authoredTurn && !joinedGrowth {
                            h = nodePtr.pointee.element.withValuePointer { elPtr in
                                let header = paintNodeHeader(
                                    slot, nodePtr, elPtr: elPtr, effectiveRotate: turn, presented: presented, loop: loop,
                                    parentClip: context.clip, snap: &snap, stickyShift: &stickyShift, inheritedInert: context.inert, groupHover: &groupHover, parentOpacity: context.opacity,
                                    enclosingLayerOpacity: context.enclosingOpacity, inheritedTransform: context.transform,
                                    parentIsDissolve: context.dissolve, parentScaleMotion: context.scaleMotion,
                                    parentElementIndex: context.element, hitDepth: context.hitDepth + 1, parentInCache: context.inCache, parentIsRotated: context.rotated,
                                    brightness: nodeBrightness
                                )
                                #if DEBUG
                                if let paint = pendingTextPaint {
                                    pendingTextPaint = nil
                                    paint()
                                }
                                #endif
                                return header
                            }
                        } else {
                            var adjusted = presentedGrowthElement(nodePtr.pointee)
                            adjusted.rotate = turn
                            h = withUnsafePointer(to: adjusted) { elPtr in
                                let header = paintNodeHeader(
                                    slot, nodePtr, elPtr: elPtr, effectiveRotate: turn, presented: presented, loop: loop,
                                    parentClip: context.clip, snap: &snap, stickyShift: &stickyShift, inheritedInert: context.inert, groupHover: &groupHover, parentOpacity: context.opacity,
                                    enclosingLayerOpacity: context.enclosingOpacity, inheritedTransform: context.transform,
                                    parentIsDissolve: context.dissolve, parentScaleMotion: context.scaleMotion,
                                    parentElementIndex: context.element, hitDepth: context.hitDepth + 1, parentInCache: context.inCache, parentIsRotated: context.rotated,
                                    brightness: nodeBrightness
                                )
                                #if DEBUG
                                if let paint = pendingTextPaint {
                                    pendingTextPaint = nil
                                    paint()
                                }
                                #endif
                                return header
                            }
                        }
                        // `build.rs`: brightness scales this node's own instances; children compose it.
                        if abs(nodeBrightness - 1) > 1e-6 {
                            applyInstancesBrightness(&instances, from: firstOwnInstance, brightness: nodeBrightness, srgb: srgbBlend)
                        }
                        if hasRaised, nodeBrightness != 1 { savedNodeStates[nodePtr.pointee.nodeId]?.brightness = nodeBrightness }
                        let needsFooter = h.continueSubtree && (h.needsFocusRing || h.needsLayer || !h.outerLayerStarts.isEmpty)
                        if (h.continueSubtree || publishHitGeometry), let first = children.first {
                            context = PaintContext(
                                clip: h.nextChildClip, inert: h.nextInert, groupHover: groupHover, snap: snap, stickyShift: stickyShift,
                                opacity: h.continueSubtree ? (h.needsLayer ? 1 : h.effOpacity).clamped(to: 0...1) : 0,
                                enclosingOpacity: h.needsLayer ? context.enclosingOpacity * h.effOpacity : context.enclosingOpacity,
                                transform: h.nextChildTransform, dissolve: h.isDissolveScope, scaleMotion: h.scaleMotion,
                                element: h.elementIndex, allowRaised: context.allowRaised || !h.continueSubtree,
                                inCache: context.inCache || h.cacheEligible, rotated: context.rotated || abs(turn) > 1e-4,
                                hitDepth: context.hitDepth + 1,
                                brightness: nodeBrightness
                            )
                            if needsFooter { footers.append((slot, h)) }
                            // A single child can finish directly in its grandparent when this scope
                            // has no deferred paint, mark restoration, or dynamic cache state.
                            if children.count > 1 || needsFooter || currentInheritedMark != savedMark || h.subtreeDynamic {
                                branches.append(PaintBranch(context: context, childEnd: children.endIndex,
                                                            nextChild: children.startIndex + 1, hasFooter: needsFooter,
                                                            savedMark: savedMark, dynamic: h.subtreeDynamic))
                            }
                            nextSlot = first
                            continue
                        }
                        dynamic = h.subtreeDynamic
                        if needsFooter { finishNode(nodePtr, h, dynamic: dynamic) }
                    }
                    currentInheritedMark = savedMark
                }

                while !branches.isEmpty {
                    let i = branches.count - 1
                    if dynamic { branches[i].dynamic = true }
                    let index = branches[i].nextChild
                    if index < branches[i].childEnd {
                        let child = topology.childSlots[index]
                        branches[i].nextChild = index + 1
                        nextSlot = child
                        context = branches[i].context
                        break
                    }
                    let parent = branches.removeLast()
                    dynamic = parent.dynamic
                    if parent.hasFooter {
                        let footer = footers.removeLast()
                        let fPtr = footer.slot >= 0 ? (mountedBase! + footer.slot) : (exitBase! + (~footer.slot))
                        finishNode(fPtr, footer.header, dynamic: dynamic)
                    }
                    currentInheritedMark = parent.savedMark
                }
            }
            return dynamic
        }

        clearPressRestingHits()
        flatNodes.withUnsafeBufferPointer { mountedBuf in
            exitNodesSnapshot.withUnsafeBufferPointer { exitBuf in
                let mountedBase = mountedBuf.baseAddress
                let exitBase = exitBuf.baseAddress
                for root in topology.roots {
                    paintSubtree(root, mountedBase: mountedBase, exitBase: exitBase, parentClip: rootClip, inheritedSnap: rootSnap, inheritedInert: false, parentOpacity: 1.0, allowRaised: false)
                }
                for (slot, offset, parentHitScope) in collectedRaisedNodes {
                    let raisedNode = renderNode(slot)
                    let start = newElements.count
                    var chain: [NodeId] = []
                    var cursor = presentedById[raisedNode.nodeId]?.parent
                    while let pIdx = cursor {
                        chain.append(pIdx)
                        cursor = presentedById[pIdx]?.parent
                    }
                    var reopenedLayers: [(start: Int, surfaceStart: Int)] = []
                    for pIdx in chain.reversed() {
                        guard let st = savedNodeStates[pIdx] else { continue }
                        if abs(st.rotate) > 1e-4 {
                            let sIdx = instances.count
                            let sfIdx = newSurfaces.count
                            var marker = RenderInstance.beginLayer(
                                bounds: st.rectPx,
                                clip: st.outerTurnClip,
                                spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
                            )
                            marker = marker.turned(
                                angle: st.rotate,
                                pivot: st.turnPivot
                            )
                            instances.append(marker)
                            marks.append(0)
                            reopenedLayers.append((sIdx, sfIdx))
                        }
                        if let rPx = st.ownClipRadiiPx {
                            let sIdx = instances.count
                            let sfIdx = newSurfaces.count
                            var marker = RenderInstance.beginLayer(
                                bounds: st.rectPx,
                                clip: st.boundsClipPx,
                                spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
                            )
                            marker.roundClipCorners(rPx)
                            instances.append(marker)
                            marks.append(0)
                            reopenedLayers.append((sIdx, sfIdx))
                        }
                    }
                    if let parentId = presentedById[raisedNode.nodeId]?.parent, let pst = savedNodeStates[parentId] {
                        let raisedParentClip = RenderClipState(
                            rectPt: pst.visibleClipPt,
                            clipPx: pst.unclippedClipPx,
                            fadeWidth: pst.unclippedFadeWidth,
                            fadeOrigin: pst.unclippedFadeOrigin,
                            fade: pst.unclippedFade,
                            roundedMask: nil,
                            withoutScrollWidth: pst.withoutScrollWidth,
                            withoutScrollOrigin: pst.withoutScrollOrigin
                        )
                        paintSubtree(
                            slot,
                            mountedBase: mountedBase,
                            exitBase: exitBase,
                            parentClip: raisedParentClip,
                            inheritedSnap: pst.childSnap,
                            inheritedStickyShift: pst.stickyShift,
                            inheritedInert: pst.nextInert,
                            parentOpacity: pst.effOpacity,
                            enclosingLayerOpacity: pst.enclosingLayerOpacity,
                            inheritedTransform: pst.nextChildTransform,
                            parentIsDissolve: pst.isDissolveScope,
                            parentScaleMotion: PaintScaleMotion(rawValue: pst.scaleMotionRaw) ?? .still,
                            parentElementIndex: pst.elementIndex,
                            parentHitScope: parentHitScope,
                            allowRaised: true,
                            // The raised branch paints outside ancestor caches, inside the reopened turns.
                            parentInCache: false,
                            parentIsRotated: pst.childIsRotated,
                            parentBrightness: pst.brightness
                        )
                    } else {
                        paintSubtree(slot, mountedBase: mountedBase, exitBase: exitBase, parentClip: rootClip, inheritedSnap: rootSnap, inheritedInert: false, parentOpacity: 1.0, allowRaised: true)
                    }
                    if publishHitGeometry { raisedRanges.append((offset, start..<newElements.count)) }
                    for (sIdx, sfIdx) in reopenedLayers.reversed() {
                        closeLayer(start: sIdx, surfaceStart: sfIdx)
                    }
                }
            }
        }

        // Reuse all presented boxes when rotation leaves the bounds numerically unchanged.
        // Exits can have the same path as their replacement, so retain only the live boxes there.
        var newDrawnRectByPath = exitingIds.isEmpty ? newPresentedRects : FrameGeometry(byPath: drawnOverrides)
        if exitingIds.isEmpty {
            for (path, drawn) in drawnOverrides { newDrawnRectByPath[path] = drawn }
        }
        measureTextFlightDestinations(in: newDrawnRectByPath, at: now)

        forEachTextFlightGlyph(at: now) { glyph, rect, ink, clip in
            let clipEdges = SIMD4(clip.x, clip.y, clip.x + clip.z, clip.y + clip.w)
            let resolved = supportedOutlineMode(glyph.outlineGroup?.smoothing ?? .systemDefault, moving: true)
            appendTextGlyph(glyph, rect: rect, ink: SIMD4(ink.x * ink.w, ink.y * ink.w, ink.z * ink.w, ink.w),
                            clip: clipEdges, fade: .zero, forceScaled: true,
                            outlineMode: resolved?.mode,
                            lcdLayout: resolved?.lcdLayout ?? .none,
                            lcdFilter: resolved?.lcdFilter ?? .box3,
                            styleMode: glyph.outlineGroup?.smoothing)
        }

        // Glyph placement uses normalized page-local edges; GPU instances address that page in texels.
        let glyphAtlas = textSystem.glyphAtlas.framePages()
        if motionRasterGlyphs != nil { motionRasterGlyphs = MotionGateRasterGlyphs() }
        for fix in glyphFixups where fix.index < instances.count {
            let page = min(Int(fix.page), glyphAtlas.bases.count - 1)
            let glyphW = Float(glyphAtlas.bases[page].width), glyphH = Float(glyphAtlas.bases[page].height)
            instances[fix.index].params.z = Float(page)
            let u0 = fix.normUV.x * glyphW, v0 = fix.normUV.y * glyphH
            let uw = max(1.0, (fix.normUV.z - fix.normUV.x) * glyphW)
            let vh = max(1.0, (fix.normUV.w - fix.normUV.y) * glyphH)
            let lcdMode = Int(floor(instances[fix.index].radii.x + 0.5))
            let texelsPerPixelX: Float = (lcdMode == 1 || lcdMode == 2) ? 3 : 1
            let texelsPerPixelY: Float = (lcdMode == 3 || lcdMode == 4) ? 3 : 1
            let scaled = fix.forceScaled || abs(uw / texelsPerPixelX - fix.texW) > 0.5 || abs(vh / texelsPerPixelY - fix.texH) > 0.5
            instances[fix.index].uv = SIMD4<Float>(u0, v0, scaled ? uw : 0, scaled ? vh : 0)
            if !motionGlyphMasks.isEmpty, let shift = motionGlyphMasks[SIMD3(fix.normUV.x, fix.normUV.y, Float(fix.page))] {
                let key = MotionGateGrid.ApronKey(instances[fix.index])
                if shift > 0 { motionRasterGlyphs?.shifts[key] = shift }
                else { motionRasterGlyphs?.iconAprons.insert(key) }
            }
        }

        for fix in imageFixups where fix.index < instances.count {
            let edges = fix.texelEdges
            instances[fix.index].uv = SIMD4(edges.x, edges.y, edges.z - edges.x, edges.w - edges.y)
        }
        cyclePaint.syncRotationUVs(from: instances)

        var explicitPaintOrder: NativePaintOrder<State>? = nil
        var nativeReports: NativeFrameReports<State>? = nil
        if publishHitGeometry {
            self.seenMatchedByFlightId = newSeenMatched
            self.hitGeometryByPath = newHitGeometries
            let paintedCount = newElements.count
            if let firstRaised = raisedRanges.first {
                // Preserve paint order before restoring lifted subtrees to tree order for inspection.
                explicitPaintOrder = NativePaintOrder(
                    mounted: flatNodes, exits: exitNodesSnapshot,
                    slots: newElements.map(\.slot), captured: newCaptured
                )
                var order: [Int] = []
                order.reserveCapacity(paintedCount)
                var cursor = 0
                for (offset, indices) in raisedRanges {
                    order.append(contentsOf: cursor..<offset)
                    order.append(contentsOf: indices)
                    cursor = offset
                }
                order.append(contentsOf: cursor..<firstRaised.indices.lowerBound)
                var treeIndex = [Int](repeating: 0, count: order.count)
                for (index, source) in order.enumerated() { treeIndex[source] = index }
                cyclePaint.restoreTreeOrder(treeIndex)
                var reordered: [PaintedElement] = []
                reordered.reserveCapacity(order.count)
                var reorderedCaptured: [Int: CapturedElementReport] = [:]
                for (newIdx, oldIdx) in order.enumerated() {
                    var elem = newElements[oldIdx]
                    elem.parentIndex = elem.parentIndex.map { treeIndex[$0] }
                    reordered.append(elem)
                    if let cap = newCaptured[oldIdx] {
                        cap.info.parentIndex = cap.info.parentIndex.map { treeIndex[$0] }
                        reorderedCaptured[newIdx] = cap
                    }
                }
                newElements = reordered
                newCaptured = reorderedCaptured
            }
            nativeInspection = NativeFrameInspection(
                rawPoseByPath: rawPoseByPath, landingHolds: frameLandingHoldIds,
                elementCount: paintedCount, hasInheritedFlags: hasInheritedFlags, a11yMaterialized: false
            )
            nativeReports = NativeFrameReports(
                mounted: flatNodes, exits: exitNodesSnapshot,
                painted: newElements, captured: newCaptured, trailing: []
            )
        }
        linkBoxesByPath = newLinkBoxes
        if publishHitGeometry, var reports = nativeReports {
            let paintedCount = reports.painted.count
            appendLinkElements(to: &reports, poses: rawPoseByPath)
            publishElementReports(reports)
            publishNativePaintOrder(explicitPaintOrder)
            pickCandidates.didPublishNativeOrder(newHitGeometries, count: paintedCount)
        }
        self.presentedRectByPath = newPresentedRects
        self.presentedScales = newPresentedScales
        self.drawnRectByPath = newDrawnRectByPath
        self.rectSpringingById = newRectSpringingById
        self.surfaces = newSurfaces
        finishSurfaceVideoPaint(surfaceVideo)
        if publishHitGeometry {
            publishHoverOrder()
            let preHoverLive = (animSources & AnimSource.live) != 0
            refreshHoverAfterPaint()
            // A track started during paint/post-paint (such as a hover let go by landing layout)
            // must be folded into `animSources`/`isAnimating` and block `loopStep` (`2162e1b0a`).
            if scene.store.running {
                if scene.store.waitingUntil() == nil && cxSettings.viewTimeScale > 0.0 {
                    isAnimating = true
                    animSources |= AnimSource.tracks
                }
            } else if (!preHoverLive && (animSources & AnimSource.live) != 0) || liveStore.isAnimating {
                if liveStore.isAnimating && cxSettings.viewTimeScale > 0.0 {
                    isAnimating = true
                    animSources |= AnimSource.live
                }
                cyclePaint.otherDeadline()
            }
        }
        if hasOtherPaintDeadline {
            cyclePaint.otherDeadline()
        }
        if activePaintedLoopsAnimating {
            isAnimating = true
            animSources |= AnimSource.loop
        }
        finishAnimatedIconFrame(at: now)
        if paintShaderClocksActive && cxSettings.viewTimeScale > 0 {
            // A visible clocked `El::shader` keeps drawing frames (`AnimSource::SHADER_CLOCK`).
            isAnimating = true
            animSources |= AnimSource.shaderClock
        } else {
            animSources &= ~AnimSource.shaderClock
        }

        let clear = clearColor.simd4(srgb: srgbBlend)
        var output = RenderFrame(
            width: widthPx,
            height: heightPx,
            srgbBlend: srgbBlend,
            clearColor: SIMD4<Float>(clear.x * clear.w, clear.y * clear.w, clear.z * clear.w, clear.w),
            glyphs: glyphAtlas.bases[0],
            glyphPages: glyphAtlas.bases.count > 1 ? glyphAtlas.bases : [],
            glyphGeneration: glyphAtlas.generation,
            images: imagePacker.atlas,
            imageRevision: imagePacker.revision,
            instances: instances,
            marks: marks,
            surfaces: newSurfaces,
            materials: materials,
            fadeStops: frameFadeStops,
            residentTracker: residentCacheTracker,
            subpixelGeometry: displayCtx.profile.subpixelGeometry?.toRenderSubpixelGeometry() ?? .none
        )
        if usedOutlines || (usedLCD && textSystem.glyphAtlas.hasOutlineRecords) {
            output.outlines = textSystem.glyphAtlas.withOutlineStore { $0.snapshot(requestsLCD: usedLCD) }
        }
        // Every fresh mask has a fixup. A retained draw may already hold absolute atlas UVs.
        if glyphAtlas.fills.contains(where: { $0 != nil }) {
            output.knownGlyphMaskUse = !glyphFixups.isEmpty || output.usesGlyphAtlasMasks
        }
        output.glyphPageFills = glyphAtlas.fills
        if glyphAtlas.bases.count == 1 { output.maskFills = glyphAtlas.fills.first ?? nil }
        output.baseGlyphUsedRows = glyphAtlas.baseUsedRows
        output.glyphPageRevisions = glyphAtlas.revisions
        output.rawGlyphPageRevisions = glyphAtlas.rawRevisions
        output.glyphPagePatches = glyphAtlas.patches
        output.rawGlyphPagePatches = glyphAtlas.rawPatches
        output.elidedLayers = elidedLayers
        paintElementShaders = ElementShaderDraw.remap(paintElementShaders, to: output.instances)
        output.elementShaders = paintElementShaders
        imagePacker.publish(into: &output)
        if publishHitGeometry {
            lastPaintInstanceCount = instances.count
            if glyphFixups.capacity / 4 <= max(64, glyphFixups.count) {
                glyphFixups.removeAll(keepingCapacity: true)
                swap(&glyphFixups, &paintGlyphFixups)
            }
        }
        if !freshRaster {
            swap(&labelDraws, &nextLabelDraws)
            nextLabelDraws.removeAll(keepingCapacity: true)
            swap(&nextLabelDraws, &spareLabelDraws)
        }
        return output
    }

    /// Inspects all `KIND_EFFECT` slots in a built `RenderFrame` ahead of the GPU render pass
    /// (`Renderer::effect_sites`, `#2571`), folding enclosing layer opacity and `effectAppliesOpacity`.
    public func effectSites(in frame: RenderFrame) -> [EffectSite] {
        var sites: [EffectSite] = []
        var layerOpacityStack: [Float] = []
        var layerOpacity: Float = 1.0
        for (idx, inst) in frame.instances.enumerated() {
            if inst.params.y == KIND_LAYER {
                layerOpacityStack.append(layerOpacity)
                layerOpacity *= inst.fill.w
            } else if inst.params.y == KIND_LAYER_END {
                layerOpacity = layerOpacityStack.popLast() ?? 1.0
            } else if inst.params.y == KIND_EFFECT {
                let mark = idx < frame.marks.count && frame.marks[idx] != 0
                    ? frame.marks[idx]
                    : (inst.effectMarkValue() ?? 0)
                #if canImport(Metal)
                sites.append(EffectSite(
                    index: UInt32(idx),
                    instance: inst,
                    mark: mark,
                    data: inst.uv,
                    scale: inst.params.w,
                    pixelFormat: .bgra8Unorm,
                    origin: .zero,
                    pixelSize: (frame.width, frame.height),
                    inLayer: !layerOpacityStack.isEmpty,
                    opacity: layerOpacity * inst.fill.w,
                    turn: 0.0,
                    srgbBlend: frame.srgbBlend,
                    backdrop: nil,
                    fadeStops: frame.fadeStops
                ))
                #else
                sites.append(EffectSite(
                    index: UInt32(idx),
                    instance: inst,
                    mark: mark,
                    data: inst.uv,
                    scale: inst.params.w,
                    origin: .zero,
                    pixelSize: (frame.width, frame.height),
                    inLayer: !layerOpacityStack.isEmpty,
                    opacity: layerOpacity * inst.fill.w,
                    turn: 0.0,
                    srgbBlend: frame.srgbBlend,
                    fadeStops: frame.fadeStops
                ))
                #endif
            }
        }
        return sites
    }

    /// Returns the native system material regions collected for a built `RenderFrame` (`Runtime::system_materials`, `#2273`).
    public func systemMaterials(in frame: RenderFrame) -> MaterialFrame {
        MaterialFrame(draws: frame.materials, scale: max(pixelScale, 0.5))
    }

    /// Returns the packed piecewise-linear `ScrollFade::stops` uniform for `frame` (`#1329`).
    public func fadeStops(in frame: RenderFrame) -> SIMD2<Float> {
        frame.fadeStops
    }

    private struct PaintHeaderHitOutput {
        var infoVisible: MotionRect
        var presenceScreenClip: MotionRect
        var infoOpacity: Float
        var infoBlur: Float
    }

    private struct PaintHeaderCacheAndFade {
        var clipSpec: RenderClipSpec?
        var linearGradSpec: RenderLinearGradientSpec?
        var radialGradSpec: RenderRadialGradientSpec?
        var borderGradSpec: RenderBorderGradientSpec?
        var shapeTrim: Vec2?
        var ownRound: (rect: SIMD4<Float>, radii: SIMD4<Float>)?
        var clipFadeLTRB: SIMD4<Float>?
        var ownFadePx: SIMD4<Float>
        var cutoutCirclesList: [(center: Vec2, inner: Float, outer: Float)]
        var hasCutout: Bool
        var opacityNeedsLayer: Bool
        var cacheEligible: Bool
        var effScale: Float
        var nodePaintHash: UInt64
        var elideCache: (sig: UInt64, relBounds: SIMD4<Float>, k: Float)?
    }

    @inline(never)
    private func paintHeaderPublishHitAndElement(
        slot: Int,
        nodePtr: UnsafePointer<FlatNode>,
        el: El<State>,
        presented: Presented?,
        nid: NodeId,
        myElementIndex: Int,
        parentElementIndex: Int?,
        hitDepth: Int,
        parentScope: RenderHitScope?,
        hasOwnTurn: Bool,
        turn: Turn?,
        ownOpacity: Float,
        effBlur: Float,
        sc: Vec2,
        scale: Float,
        radiiPt: SIMD4<Float>,
        effBg: Color,
        liveBorderColor: Color?,
        presentedBorder: Color?,
        liveTextColor: Color?,
        liveShadowColor: Color?,
        effRect: MotionRect,
        infoRect: MotionRect,
        initialClipPt: MotionRect,
        visibleClipPt: MotionRect,
        infoExiting: Bool,
        isExiting: Bool,
        effInert: Bool,
        hoverFrac: Float,
        hovered: Bool,
        pressed: Bool,
        focused: Bool,
        stickyShift: Vec2,
        parentShift: Vec2,
        carried: Vec2,
        shadows: [Shadow],
        edit: TextEdit?,
        moving: Bool,
        growing: Bool,
        flightTarget: Bool,
        inFlight: Bool,
        hasPresenceFlights: Bool,
        effectSpec: RenderEffectSpec?,
        paintLiveStore: AnimationStore,
        paintScene: Scene,
        hitScopesByDepth: inout [RenderHitScope],
        newHitGeometries: inout FrameGeometry<HitGeometry>,
        rawPoseByPath: inout [String: RawPoseNodeData],
        hasInheritedFlags: inout Bool,
        newElements: inout [PaintedElement],
        newCaptured: inout [Int: CapturedElementReport]
    ) -> PaintHeaderHitOutput {
        let node = nodePtr.pointee
        var scope = parentScope ?? RenderHitScope()
        let parentScreenClip = Self.screenClipOfParent(
            inheritedClip: scope.localClip, ancestorTurn: scope.turn,
            outerTurnClip: scope.outerClip, localTurnClip: scope.localClip
        )
        if hasOwnTurn {
            scope.turn = turn
            scope.outerClip = parentScreenClip
            scope.localClip = nil
        }
        scope.opacity *= ownOpacity
        scope.blur += effBlur * max(sc.x, sc.y)
        let infoBlur = (parentScope?.reportedBlur ?? 0) + effBlur * sc.x
        scope.reportedBlur = infoBlur
        let presenceScreenClip = parentScreenClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt
        scope.exiting = infoExiting
        newHitGeometries.record(HitGeometry(
            paintOrder: myElementIndex,
            rect: effRect, clipRect: scope.localClip ?? effRect,
            outerClip: scope.outerClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt,
            turn: scope.turn, opacity: scope.opacity, isExiting: scope.exiting,
            hasVisualBlocker: el.blocksHits(fill: effBg, border: liveBorderColor ?? presentedBorder ?? el.borderColor),
            isInteractiveBlocker: el.blocksInteractiveHits,
            parentScreenClip: parentScreenClip
        ), at: node.index, path: node.path)
        let reportClip = parentScreenClip ?? (turn == nil ? initialClipPt : nil)
        let infoVisible = reportClip.map { intersectRects(infoRect, $0) } ?? infoRect
        let infoOpacity = scope.opacity
        if hitDepth == hitScopesByDepth.count {
            hitScopesByDepth.append(scope)
        } else {
            hitScopesByDepth[hitDepth] = scope
        }

        var pose: RawPoseNodeData?
        if needsPaintPose(node, el: el, rotation: el.rotate, shadows: shadows, growing: growing, inFlight: inFlight) {
            let liveSpatialMoving = el.liveBindings.contains { binding in
                let id = NodeId.hash("live:\(node.path):\(binding.target)")
                switch binding.target {
                case .scale: return paintLiveStore.isMoving(id, Props.SCALE) || isLinearTweenActive(binding.source)
                case .offset: return paintLiveStore.isMoving(id, Props.OFFSET) || isLinearTweenActive(binding.source)
                case .rect: return paintLiveStore.isMoving(id, Props.RECT) || isLinearTweenActive(binding.source)
                default: return false
                }
            }
            pose = inspectPaintedNode(
                node, el: el, rotation: el.rotate, scale: sc.x, shadows: shadows, liveShadowColor: liveShadowColor,
                spatialMoving: moving || liveSpatialMoving, flightTarget: flightTarget, inFlight: inFlight, growthMoving: growing
            )
            rawPoseByPath[node.path] = pose
            if let pose, pose.ownMoving || pose.ownScrolling || pose.ownGrowingRow || pose.ownMotionLive
                || pose.ownLiveIntent != 0 || pose.instantHoverGroupRule {
                hasInheritedFlags = true
            }
        }

        let reportedScroll: Vec2
        if el.layout.scrollAxes.isEmpty {
            reportedScroll = carried
        } else {
            let offset = scrollOffsets[node.path] ?? .zero
            reportedScroll = Vec2(offset.x, offset.y + (slice2State.scrollExtraYByPath[node.path] ?? 0))
        }
        let element = PaintedElement(
            slot: slot, parentIndex: parentElementIndex,
            rect: infoRect, visible: infoVisible,
            opacity: infoOpacity, scale: sc.x, blur: infoBlur, radius: abs(radiiPt.x), fill: effBg,
            liveTextColor: liveTextColor, hover: isExiting ? 0 : (hoverFrac > 0 ? hoverFrac : (hovered ? 1 : 0)),
            press: pressed ? 1 : 0, scrolled: reportedScroll, carried: carried,
            stuck: abs(stickyShift.y) >= abs(stickyShift.x) ? stickyShift.y : stickyShift.x,
            focusAllowed: !effInert, focused: focused, focusVisible: focused && focusVisible,
            inert: effInert || infoExiting, moving: moving, exiting: infoExiting
        )
        newElements.append(element)
        if edit != nil || el.a11yRange != nil {
            newCaptured[myElementIndex] = CapturedElementReport(element.report(node: nodePtr.pointee, pose: pose, edit: edit))
        }
        if el.textHighlights != nil {
            let owner = newCaptured[myElementIndex]?.info ?? element.report(node: nodePtr.pointee, pose: rawPoseByPath[node.path])
            let marks = highlightElementInfos(node: node, owner: owner, ownerIndex: myElementIndex,
                                              rect: effRect, scaleVec: sc, visibleRect: visibleClipPt)
            for mark in marks {
                let markIndex = newElements.count
                newElements.append(PaintedElement.placeholder(parentIndex: mark.parentIndex))
                newCaptured[markIndex] = CapturedElementReport(mark)
            }
        }

        if let presented {
            let flight = (hasPresenceFlights && (activeFlightIds.contains(nid) || launchedFlightIds.contains(nid)
                || unclippedMatchedFlightIds.contains(nid))) || (el.flightId != nil && paintScene.isEdgeAnimating(nid))
            let margin = 2 / scale + 3 * scope.blur + (effectSpec?.bleed ?? 0) * max(sc.x, sc.y)
            let sticky = (el.anchor != nil && !node.isSticky) ? Vec2.zero
                : Vec2(stickyShift.x - parentShift.x, stickyShift.y - parentShift.y)
            kitHooks.unseenPresence.recordNativeFrameNode(
                presented, rect: effRect, drawn: infoRect, scale: sc, turn: scope.turn,
                localClip: scope.localClip, screenClip: presenceScreenClip, margin: margin,
                bypassClip: el.isolatedLayer || flight, opacity: infoOpacity, sticky: sticky
            )
        }
        return PaintHeaderHitOutput(
            infoVisible: infoVisible,
            presenceScreenClip: presenceScreenClip,
            infoOpacity: infoOpacity,
            infoBlur: infoBlur
        )
    }

    @inline(never)
    private func paintHeaderCheckCull(
        el: El<State>,
        clip: SIMD4<Float>,
        clipMisses: Bool,
        canCullToViewport: Bool,
        effRect: MotionRect,
        sc: Vec2,
        scale: Float,
        heightPx: Int,
        shadowsEmpty: Bool,
        focused: Bool
    ) -> (clippedBox: Bool, clippedSingleLine: Bool) {
        var clippedBox = false
        if canCullToViewport,
           effRect.bottom * scale < max(0, clip.y) - 2 || effRect.top * scale > min(Float(heightPx), clip.w) + 2 {
            let iconHeight = el.iconPayload.map { max(1, ($0.1 * scale).rounded()) } ?? 0
            let overhang = max(0, (iconHeight - effRect.height * scale) * 0.5)
            clippedBox = (effRect.bottom * scale < max(0, clip.y) - overhang - 2
                || effRect.top * scale > min(Float(heightPx), clip.w) + overhang + 2)
                && el.plainText == nil && el.richSpans == nil && el.advanceInRun == nil
                && el.terminalGridPayload == nil && el.shapes.isEmpty && shadowsEmpty
                && (el.hasOnlyCulledPaintExtras)
                && el.backdropBlur == 0 && el.elOutline == nil
                && !focused && !el.focusable && el.focusWithinRing == nil && el.anchor == nil
        }
        let clippedSingleLine: Bool
        if !clipMisses, canCullToViewport, sc.y > 0,
           effRect.bottom * scale < max(0, clip.y) || effRect.top * scale > min(Float(heightPx), clip.w),
           el.plainText != nil || el.richSpans != nil,
           el.isTruncateFadeEnabled || (el.textStyle.wrap != .wrap && el.textStyle.maxLines == 0),
           el.liveText == nil, el.advanceInRun == nil, el.pillChips.isEmpty,
           el.iconPayload == nil, el.imagePayload == nil, el.terminalGridPayload == nil, el.shapes.isEmpty, shadowsEmpty,
           el.backdropBlur == 0, el.focusRingColor == nil, el.focusWithinRing == nil, el.elOutline == nil,
           !focused, !el.focusable, el.textHighlights == nil, el.spanRingsSpec.isEmpty, el.elStrikes.isEmpty,
           el.hasOnlyCulledPaintExtras {
            let yScale = max(abs(sc.y) * scale, 0.0625)
            let spans = el.richSpans
            let band = TextRasterWindow(lowerY: max(0, clip.y) / yScale,
                                        upperY: min(Float(heightPx), clip.w) / yScale)
                .expanded(for: el.textStyle, spans: nil, scale: yScale)
            let padding = el.layout.padding.top * yScale
            let outside = effRect.bottom * scale + max(0, padding) < band.lowerY * yScale
                || effRect.top * scale + min(0, padding) > band.upperY * yScale
            clippedSingleLine = outside && el.plainText.map(hasTextLineBreak) != true
                && spans?.contains(where: { $0.pad > 0 || ($0.size ?? 0) > el.textStyle.size || hasTextLineBreak($0.text) }) != true
        } else {
            clippedSingleLine = false
        }
        return (clippedBox, clippedSingleLine)
    }

    @inline(never)
    private func paintHeaderResolveCacheAndFade(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        hasChildren: Bool,
        editLensNil: Bool,
        liveTrim: Vec2?,
        baseRadii: SIMD4<Float>,
        radiiPt: SIMD4<Float>,
        rectPx: SIMD4<Float>,
        boundsClipPx: SIMD4<Float>,
        isContinuousCorners: Bool,
        sc: Vec2,
        scale: Float,
        effOpacity: Float,
        ownOpacity: Float,
        effBg: Color,
        effBlur: Float,
        inheritedSnap: PixelSnap.Inherit,
        hovered: Bool,
        pressed: Bool,
        focused: Bool,
        nodeScaleMotion: PaintScaleMotion,
        commitGen: UInt64,
        displayGeometryHash: UInt32,
        now: Double,
        hasDynamicInSubtree: () -> Bool,
        hasLiveTextInSubtree: () -> Bool,
        brightness: Float = 1
    ) -> PaintHeaderCacheAndFade {
        let clipSpec = el.runtimeExtra(RenderExtrasKey.clipSpec) as? RenderClipSpec
        let linearGradSpec = el.runtimeExtra(RenderExtrasKey.linearGradient) as? RenderLinearGradientSpec
        let radialGradSpec = el.runtimeExtra(RenderExtrasKey.radialGradient) as? RenderRadialGradientSpec
        let borderGradSpec = el.runtimeExtra(RenderExtrasKey.borderGradient) as? RenderBorderGradientSpec
        let shapeTrim = el.runtimeExtra(RenderExtrasKey.shapeTrim) as? Vec2 ?? liveTrim

        let rawClipRadiiPt: SIMD4<Float>? = clipSpec?.radii
            ?? el.clipCorners.map { SIMD4<Float>($0.topLeft, $0.topRight, $0.bottomRight, $0.bottomLeft) }
            ?? el.clipRadius.map { r in
                baseRadii != .zero ? radiiPt : SIMD4<Float>(repeating: r)
            }
            ?? ((el.layout.clipOverflow && radiiPt != .zero) ? radiiPt : nil)
        let ownRound: (rect: SIMD4<Float>, radii: SIMD4<Float>)? = rawClipRadiiPt.map { rawR in
            let half = max(0, min(rectPx.z, rectPx.w) * 0.5)
            func resolveCorner(_ r: Float) -> Float {
                let mag = min(max(0, abs(r)) * scale, half)
                return ((isContinuousCorners || r < 0) && mag > 0) ? -mag : mag
            }
            return (boundsClipPx, SIMD4<Float>(resolveCorner(rawR.x), resolveCorner(rawR.y), resolveCorner(rawR.z), resolveCorner(rawR.w)))
        }
        let growthMaskPt: Float? = {
            guard !growthRows.isEmpty, !slice2State.joinedRowsWithoutRevealMask.contains(nid) else { return nil }
            let key = el.foldGlideSpec != nil ? "fold:\(node.path)" : "growth:\(node.path)"
            guard let gEntry = growthRows[key] else { return nil }
            let t = gEntry.track
            let overflows = gEntry.edge.overflow && (t.streaming || t.isPaced)
            guard gEntry.edge.clip && !overflows else { return nil }
            guard t.h < t.target - 0.01 || t.mask > 0.01 || gEntry.withheld > 0.01 || t.isShuttingFold || (el.foldGlideSpec != nil && abs(t.h - t.target) > 0.25) else {
                return nil
            }
            let withheldMask: Float = gEntry.withheld > 0.01 ? min(gEntry.withheld, gEntry.edge.floor) : 0
            let combinedMask = max(t.mask, withheldMask)
            let featherH: Float
            if combinedMask > 0.01 {
                featherH = combinedMask
            } else if let fg = el.foldGlideSpec?.feather, abs(t.h - t.target) > 0.25 {
                featherH = fg
            } else {
                return nil
            }
            let clamped = min(featherH, max(1, t.h))
            return clamped > 0.01 ? (t.linearEdge ? -clamped : clamped) : nil
        }()
        let clipFadeLTRB: SIMD4<Float>? = clipSpec?.fadeLTRB
            ?? growthMaskPt.map { SIMD4<Float>(0, 0, 0, $0) }
            ?? el.clipFade
        let ownFadePx: SIMD4<Float>
        if let ltrb = clipFadeLTRB {
            ownFadePx = SIMD4<Float>(ltrb.x * scale, ltrb.y * scale, ltrb.z * scale, ltrb.w * scale)
        } else if let lin = clipSpec?.fadeLinear {
            let softDist = -max(0.5, (lin.to - lin.from) * scale)
            if abs(lin.dir.x) >= abs(lin.dir.y) {
                ownFadePx = lin.dir.x >= 0 ? SIMD4<Float>(softDist, 0, 0, 0) : SIMD4<Float>(0, 0, softDist, 0)
            } else {
                ownFadePx = lin.dir.y >= 0 ? SIMD4<Float>(0, softDist, 0, 0) : SIMD4<Float>(0, 0, 0, softDist)
            }
        } else {
            ownFadePx = .zero
        }

        let cutoutCirclesList = el._cold?.cutoutCircles ?? []
        let hasCutout = clipSpec?.cutoutCircle != nil || !cutoutCirclesList.isEmpty
        let hasOverlappingShape = el.shapes.count > 1 || (el.shapes.first?.ops.count ?? 0) > 1 || el._cold?.shapeBuilder != nil
        let opacityNeedsLayer = effOpacity > 0.001 && ownOpacity > 0.001 && ownOpacity < 1.0 && (hasChildren || hasOverlappingShape || (el.iconPayload != nil && effBg.a > 0.001))
        let cacheRequested = (el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool) ?? false
        var cacheEligible = cacheRequested
            && !hasCutout
            && el.backdropBlur <= 0
            && el.runtimeExtra(RenderExtrasKey.effectSpec) == nil
            && el.runtimeExtra("systemMaterial") == nil
            && el.runtimeExtra(RenderExtrasKey.elementShader) == nil
            && !hasDynamicInSubtree()
        let effScale = sc.x * scale
        var nodePaintHash: UInt64 = 0xCBF2_9CE4_8422_2325
        if cacheEligible {
            fnvMixFloat(&nodePaintHash, inheritedSnap.rigid.x)
            fnvMixFloat(&nodePaintHash, inheritedSnap.rigid.y)
            fnvMixFloat(&nodePaintHash, inheritedSnap.snapPhasePx)
            fnvMixFloat(&nodePaintHash, inheritedSnap.steady.x)
            fnvMixFloat(&nodePaintHash, inheritedSnap.steady.y)
            fnvMixFloat(&nodePaintHash, inheritedSnap.contain.x)
            fnvMixFloat(&nodePaintHash, inheritedSnap.contain.y)
            fnvMixFloat(&nodePaintHash, effBlur)
            fnvMixFloat(&nodePaintHash, effOpacity)
            fnvMixFloat(&nodePaintHash, scale)
            fnvMix(&nodePaintHash, srgbBlend ? 1 : 0)
            fnvMix(&nodePaintHash, focusVisible ? 1 : 0)
            fnvMix(&nodePaintHash, inputMachines.focusMachine.enteredByKeys ? 1 : 0)
            fnvMix(&nodePaintHash, hovered ? 1 : 0)
            fnvMix(&nodePaintHash, pressed ? 1 : 0)
            fnvMix(&nodePaintHash, focused ? 1 : 0)
            if displayGeometryHash != 0 {
                fnvMix(&nodePaintHash, UInt64(displayGeometryHash))
            }
            // `layers.rs` hashes the subtree's composed brightness (`pcold.brightness`).
            if brightness != 1 { fnvMixFloat(&nodePaintHash, brightness) }
        }
        var elideCache: (sig: UInt64, relBounds: SIMD4<Float>, k: Float)? = nil
        if cacheEligible, var entry = elSliceRenderState.nodeCaches[nid], entry.commitGen != commitGen {
            if abs(effScale - entry.rasterScale) > 1e-4 {
                let anotherFrame = ElNodeCacheEntry.stepScaleSettle(
                    seenScale: &entry.scale,
                    since: &entry.since,
                    to: effScale,
                    now: now,
                    reset: false,
                    poll: true
                )
                if anotherFrame {
                    entry.isLivePhase = true
                    elSliceRenderState.nodeCaches[nid] = entry
                    elSliceRenderState.cacheScaleFramePending = true
                    cacheEligible = false
                } else {
                    elSliceRenderState.nodeCaches[nid] = entry
                }
            }
        }
        if cacheEligible {
            var width = rectPx.z
            var height = rectPx.w
            if let entry = elSliceRenderState.nodeCaches[nid] {
                let ratio = effScale / max(1e-4, entry.rasterScale)
                width = (entry.relBounds.z - entry.relBounds.x) * ratio
                height = (entry.relBounds.w - entry.relBounds.y) * ratio
            }
            cacheEligible = effScale.isFinite && width > 0 && height > 0
                && ceilf(width) <= 4096 && ceilf(height) <= 4096
        }
        if cacheEligible, var entry = elSliceRenderState.nodeCaches[nid] {
            let sameCommit = (commitGen == entry.commitGen)
            let envSame = abs(scale - entry.envScale) <= 1e-4 && !lastWasSettled
            let scaleDiff = abs(effScale - entry.rasterScale) > 1e-4
            let isResident = residentCacheTracker.isResident(nodeId: nid.rawValue, signature: entry.signature)
            let eligible = sameCommit && scaleDiff && envSame && isResident && !entry.isLivePhase
            let pending = ElNodeCacheEntry.stepScaleSettle(
                seenScale: &entry.scale,
                since: &entry.since,
                to: effScale,
                now: now,
                reset: !envSame,
                poll: eligible
            )
            let scaleSettling = eligible && (pending || nodeScaleMotion == .moving)
            if scaleSettling { elSliceRenderState.cacheScaleFramePending = true }
            let plainLeaf = !hasChildren && el.role == .group && el.plainText == nil && el.richSpans == nil
                && el.iconPayload == nil && el.imagePayload == nil && el.terminalGridPayload == nil
                && editLensNil && el.runtimeExtraCount == 1
            let sameRaster = sameCommit && !scaleDiff && isResident && !entry.isLivePhase && plainLeaf
            if (sameRaster || scaleSettling) && entry.paintHash == nodePaintHash && !hasLiveTextInSubtree() {
                elideCache = (
                    entry.signature,
                    entry.relBounds,
                    effScale / max(1e-4, entry.rasterScale)
                )
            }
            elSliceRenderState.nodeCaches[nid] = entry
        }
        return PaintHeaderCacheAndFade(
            clipSpec: clipSpec,
            linearGradSpec: linearGradSpec,
            radialGradSpec: radialGradSpec,
            borderGradSpec: borderGradSpec,
            shapeTrim: shapeTrim,
            ownRound: ownRound,
            clipFadeLTRB: clipFadeLTRB,
            ownFadePx: ownFadePx,
            cutoutCirclesList: cutoutCirclesList,
            hasCutout: hasCutout,
            opacityNeedsLayer: opacityNeedsLayer,
            cacheEligible: cacheEligible,
            effScale: effScale,
            nodePaintHash: nodePaintHash,
            elideCache: elideCache
        )
    }

    @inline(never)
    private func paintHeaderOwnPaintsCount(
        el: El<State>,
        effBg: Color,
        liveBorderColor: Color?,
        presentedBorder: Color?,
        borderGradSpec: RenderBorderGradientSpec?,
        radialGradSpec: RenderRadialGradientSpec?,
        linearGradSpec: RenderLinearGradientSpec?
    ) -> Int {
        let effBorder = liveBorderColor ?? presentedBorder ?? (borderGradSpec?.top ?? el.borderColor)
        let hasGrad = radialGradSpec != nil || linearGradSpec != nil || el.gradient != nil
        var c = 0
        if !hasGrad && effBg.a > 0.001 { c += 1 }
        if el.borderWidth > 0 && (effBorder.a > 0.001 || borderGradSpec != nil) { c += 1 }
        if hasGrad || el.surfacePayload != nil { c += 1 }
        if !el.shapes.isEmpty || el._cold?.shapeBuilder != nil { c += 1 }
        if el.imagePayload != nil || el.pixelsPayload != nil { c += 1 }
        if !el.shadows.isEmpty { c += 1 }
        if (el.plainText?.isEmpty == false) || (el.richSpans?.isEmpty == false) || el.iconPayload != nil { c += 1 }
        return c
    }

    @inline(never)
    private func paintHeaderBoxDecorationsAndEffect(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        myElementIndex: Int,
        effRect: MotionRect,
        rectPx: SIMD4<Float>,
        radiiPt: SIMD4<Float>,
        radiiPx: SIMD4<Float>,
        boundsClipPx: SIMD4<Float>,
        visibleClipPt: MotionRect,
        activeClip: SIMD4<Float>,
        activeFade: SIMD4<UInt32>,
        sc: Vec2,
        scale: Float,
        widthPx: Int,
        heightPx: Int,
        isContinuousCorners: Bool,
        enclosingLayerOpacity: Float,
        paintEffOpacity: Float,
        localOpacity: Float,
        infoOpacity: Float,
        effBg: Color,
        liveBorderColor: Color?,
        presentedBorder: Color?,
        liveShadowColor: Color?,
        liveGradientTop: Color?,
        liveGradientBottom: Color?,
        shadows: [Shadow],
        clipSpec: RenderClipSpec?,
        linearGradSpec: RenderLinearGradientSpec?,
        radialGradSpec: RenderRadialGradientSpec?,
        borderGradSpec: RenderBorderGradientSpec?,
        effectSpec: RenderEffectSpec?,
        effectEmitted: Bool,
        blurHole: Float?,
        effInert: Bool,
        isExiting: Bool,
        canCullToViewport: Bool,
        needsLayer: Bool,
        outerLayerStartsEmpty: Bool,
        cacheEligible: Bool,
        publishHitGeometry: Bool,
        parentInCache: Bool,
        parentIsRotated: Bool,
        hasChildren: Bool,
        parentScopeTurnPresent: Bool,
        loopVisible: Bool,
        loopOpacity: Float?,
        layerStartIdx: Int,
        useNativeMaterials: Bool,
        now: Double,
        paintStore: AnimationStore,
        surfaceVideo: inout SurfaceVideoPaint,
        newSurfaces: inout [SurfaceDraw],
        materials: inout [MaterialDraw],
        instances: inout [RenderInstance],
        marks: inout [UInt32]
    ) {
        // 2. System material slot registration (ahead of outer shadows so `nativeMaterialHole` clears shadow interior)
        var nativeMaterialHole: Float? = nil
        var paintBg: Color = effBg
        let shapeRadiiPx = radiiPx
        if let mat = el.runtimeExtra("systemMaterial") as? SystemMaterial {
            let blending = (el.runtimeExtra("systemMaterialBlending") as? MaterialBlendingMode) ?? .behindWindow
            let isContinuous = isContinuousCorners || radiiPt.x < 0 || radiiPt.y < 0 || radiiPt.z < 0 || radiiPt.w < 0
            let rPx = MaterialMath.clampRadius(
                [radiiPx.x, radiiPx.y, radiiPx.z, radiiPx.w],
                width: rectPx.z,
                height: rectPx.w
            )
            let materialOpacity = enclosingLayerOpacity * paintEffOpacity * el.elPaintAlpha
            if materials.count < MAX_NATIVE_MATERIALS, visibleClipPt.width > 0, visibleClipPt.height > 0,
               materialOpacity > 0.001 {
                let matDraw = MaterialDraw(
                    id: nid.rawValue,
                    material: mat,
                    blending: blending,
                    rect: MotionRect(
                        left: rectPx.x,
                        top: rectPx.y,
                        right: rectPx.x + rectPx.z,
                        bottom: rectPx.y + rectPx.w
                    ),
                    radius: rPx,
                    continuous: isContinuous,
                    opacity: materialOpacity,
                    params: el._cold?.systemMaterialParams ?? .default
                )
                materials.append(matDraw)
                if useNativeMaterials {
                    nativeMaterialHole = isContinuous ? -rPx : rPx
                    paintBg = .transparent
                }
            }
            if nativeMaterialHole == nil && effBg.a <= 0 {
                let tint = MaterialMath.fallbackFill(material: mat, dark: systemDark)
                paintBg = Color(r: tint.x, g: tint.y, b: tint.z, a: tint.w)
            }
        }

        // 3. Outer drop shadows (`runtime/paint/shadow.rs`)
        let flatFocusWithinShadows = el.focusWithinFlat && !effInert && !isExiting && isFocusWithin(node.path)
        let castsShadow = !flatFocusWithinShadows && !shadows.isEmpty && blurHole == nil && el.attachedSystemMaterial == nil
        let fillA = castsShadow ? paintBg.a : 0.0
        let solidFill = castsShadow && fillA >= 1.0
        let opaqueForBands = solidFill && localOpacity >= 1.0 && linearGradSpec == nil && radialGradSpec == nil && el.gradient == nil && el.surfacePayload == nil
        let seeThroughFill = castsShadow && fillA > 0.0 && fillA < 1.0
        let dimHole: Float? = ((solidFill && localOpacity < 1.0) || seeThroughFill)
            ? clampSignedCornerRadius(shapeRadiiPx, width: rectPx.z, height: rectPx.w)
            : nil
        let shadowHole = nativeMaterialHole ?? blurHole ?? dimHole
        let circularRadiiPx = SIMD4<Float>(abs(shapeRadiiPx.x), abs(shapeRadiiPx.y), abs(shapeRadiiPx.z), abs(shapeRadiiPx.w))

        if !flatFocusWithinShadows {
            for (sIdx, sh) in shadows.enumerated() where !sh.inset {
                let sp = PixelSnap.quantizePx(sh.spread * scale)
                let dx = PixelSnap.quantizePx(sh.x * scale - sp)
                let dy = PixelSnap.quantizePx(sh.y * scale - sp)
                let sr = SIMD4<Float>(
                    rectPx.x + dx,
                    rectPx.y + dy,
                    max(0, rectPx.z + 2 * sp),
                    max(0, rectPx.w + 2 * sp)
                )
                let sradii = SIMD4<Float>(
                    circularRadiiPx.x > 0 ? max(0, circularRadiiPx.x + sp) : 0,
                    circularRadiiPx.y > 0 ? max(0, circularRadiiPx.y + sp) : 0,
                    circularRadiiPx.z > 0 ? max(0, circularRadiiPx.z + sp) : 0,
                    circularRadiiPx.w > 0 ? max(0, circularRadiiPx.w + sp) : 0
                )
                let shColor = ((sIdx == 0 ? liveShadowColor : nil) ?? (sIdx < shadowColorProps.count ? paintStore.get(nid, shadowColorProps[sIdx]).map(Color.init) : nil) ?? sh.color)
                    .scaleAlpha(shadowLoopAlpha(nid, sIdx))
                let fill = premulSIMD4(shColor, opacity: localOpacity, srgb: srgbBlend)
                let ring = (sh.x == 0 && sh.y == 0)
                if sh.blur <= 0.0 && (ring || shadowHole == nil) {
                    if ring && sp <= 0.0 { continue }
                    instances.append(RenderInstance(
                        rect: sr,
                        radii: sradii,
                        fill: ring ? .zero : fill,
                        border: ring ? fill : .zero,
                        params: SIMD4<Float>(ring ? sp : 0.0, KIND_RECT, 0.0, 1.0),
                        uv: .zero,
                        clip: activeClip,
                        fade: activeFade
                    ))
                    marks.append(0)
                    continue
                }
                let casterRel = SIMD4<Float>(0.0 - dx, 0.0 - dy, rectPx.z, rectPx.w)
                let finalRadii: SIMD4<Float>
                let finalUV: SIMD4<Float>
                if let hole = shadowHole {
                    finalRadii = SIMD4<Float>(sradii.x, sradii.y, sradii.z, hole)
                    finalUV = casterRel
                } else {
                    finalRadii = sradii
                    finalUV = .zero
                }
                let shadowInst = RenderInstance(
                    rect: sr,
                    radii: finalRadii,
                    fill: fill,
                    border: .zero,
                    params: SIMD4<Float>(0, KIND_SHADOW, max(0.5, sh.blur * scale * 0.5), 1.0),
                    uv: finalUV,
                    clip: activeClip,
                    fade: activeFade
                )
                if opaqueForBands {
                    PaintBands.pushShadowRel(into: &instances, marks: &marks, inst: shadowInst, casterRel: casterRel, radii: radiiPx)
                } else {
                    instances.append(shadowInst)
                    marks.append(0)
                }
            }
        }

        // 4. Background fill, multi-stop gradients, and borders
        let bwPx = borderGradSpec.map { snapBorderWidthPx($0.width, scale: scale) }
            ?? snapBorderWidthPx(el.borderWidth, scale: scale)
        let softEdge = max(0, (clipSpec?.soft ?? 0) * scale)
        let hasSolidBg = paintBg.a > 0.001 && (!canCullToViewport || needsLayer
            || !outerLayerStartsEmpty || cacheEligible
            || (boundsClipPx.w >= max(0, activeClip.y) - 2 - 3 * softEdge
                && boundsClipPx.y <= min(Float(heightPx), activeClip.w) + 2 + 3 * softEdge
                && boundsClipPx.z >= max(0, activeClip.x) - 2 - 3 * softEdge
                && boundsClipPx.x <= min(Float(widthPx), activeClip.z) + 2 + 3 * softEdge))
        let flatDimLinearGradient: Bool = {
            guard hasSolidBg && paintBg.a >= 0.999 && localOpacity < 0.999 else { return false }
            if case .linear = el.gradient, radialGradSpec == nil, linearGradSpec == nil {
                return true
            }
            return false
        }()
        let hasAnyGradient = radialGradSpec != nil || linearGradSpec != nil || el.gradient != nil
        if hasSolidBg && hasAnyGradient && !flatDimLinearGradient {
            instances.append(RenderInstance(
                rect: rectPx,
                radii: shapeRadiiPx,
                fill: premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend),
                border: .zero,
                params: SIMD4<Float>(0, KIND_RECT, softEdge, 1.0),
                uv: .zero,
                clip: activeClip,
                fade: activeFade
            ))
            marks.append(0)
        }

        if let rGrad = radialGradSpec, let fromAngle = rGrad.conicFromAngle, !rGrad.stops.isEmpty {
            // Conic: `uv` = `[cx, cy, -1, from_angle]` in rect-local device pixels and radians.
            let animatedStops: [GradientStop] = rGrad.stops.prefix(16).enumerated().map { idx, stop in
                let c = paintStore.get(nid, radialStopProps[idx]).map(Color.init) ?? stop.color
                return GradientStop(c, at: stop.offset)
            }
            let tau = 2 * Float.pi
            let from = fromAngle - (fromAngle / tau).rounded(.down) * tau
            let uv = SIMD4<Float>(rGrad.center.x * rectPx.z, rGrad.center.y * rectPx.w, -1.0, from < tau ? from : 0)
            emitStopSpans(
                stops: animatedStops,
                rect: rectPx,
                radii: shapeRadiiPx,
                uv: uv,
                clip: activeClip,
                fade: activeFade,
                soft: softEdge,
                opacity: localOpacity,
                srgb: srgbBlend,
                into: &instances,
                marks: &marks
            )
        } else if let rGrad = radialGradSpec, !rGrad.stops.isEmpty {
            let centerLocal = Vec2(rGrad.center.x * effRect.width, rGrad.center.y * effRect.height)
            if let (rxPt, ryPt) = resolveRadialRadii(rGrad.radius, centerLocal: centerLocal, size: Vec2(effRect.width, effRect.height)) {
                let animatedStops: [GradientStop] = rGrad.stops.prefix(16).enumerated().map { idx, stop in
                    let c = paintStore.get(nid, radialStopProps[idx]).map(Color.init) ?? stop.color
                    return GradientStop(c, at: stop.offset)
                }
                let uv = SIMD4<Float>(centerLocal.x * scale, centerLocal.y * scale, rxPt * scale, ryPt * scale)
                emitStopSpans(
                    stops: animatedStops,
                    rect: rectPx,
                    radii: shapeRadiiPx,
                    uv: uv,
                    clip: activeClip,
                    fade: activeFade,
                    soft: softEdge,
                    blurPx: (clipSpec?.soft ?? 0) * scale,
                    opacity: localOpacity,
                    srgb: srgbBlend,
                    into: &instances,
                    marks: &marks
                )
            }
        } else if let lGrad = linearGradSpec, !lGrad.stops.isEmpty {
            let ux = sinf(lGrad.angleRadians)
            let uy = -cosf(lGrad.angleRadians)
            let span = max(1e-3, abs(ux) * rectPx.z + abs(uy) * rectPx.w)
            let uv = SIMD4<Float>(ux / span, uy / span, 0, 0)
            emitStopSpans(
                stops: Array(lGrad.stops.prefix(16)),
                rect: rectPx,
                radii: shapeRadiiPx,
                uv: uv,
                clip: activeClip,
                fade: activeFade,
                soft: softEdge,
                opacity: localOpacity,
                srgb: srgbBlend,
                into: &instances,
                marks: &marks
            )
        } else if let grad = el.gradient {
            switch grad {
            case let .linear(authoredTop, authoredBottom, angle):
                let top = liveGradientTop ?? authoredTop
                let bottom = liveGradientBottom ?? authoredBottom
                if abs(cosf(angle)) < 0.05 && borderGradSpec == nil {
                    let tRaw = angle >= 0 ? top : bottom
                    let bRaw = angle >= 0 ? bottom : top
                    let tCol = flatDimLinearGradient ? blendColorOver(bottom: paintBg, top: tRaw, srgb: srgbBlend) : tRaw
                    let bCol = flatDimLinearGradient ? blendColorOver(bottom: paintBg, top: bRaw, srgb: srgbBlend) : bRaw
                    instances.append(RenderInstance(
                        rect: rectPx,
                        radii: radiiPx,
                        fill: premulSIMD4(tCol, opacity: localOpacity, srgb: srgbBlend),
                        border: .zero,
                        params: SIMD4<Float>(0, KIND_GRADIENT, softEdge, 1.0),
                        uv: premulSIMD4(bCol, opacity: localOpacity, srgb: srgbBlend),
                        clip: activeClip,
                        fade: activeFade
                    ))
                    marks.append(0)
                } else {
                    let ux = cosf(angle)
                    let uy = sinf(angle)
                    let span = max(1e-3, abs(ux) * rectPx.z + abs(uy) * rectPx.w)
                    emitStopSpans(
                        stops: [GradientStop(top, at: 0), GradientStop(bottom, at: 1)],
                        rect: rectPx,
                        radii: radiiPx,
                        uv: SIMD4<Float>(ux / span, uy / span, 0, 0),
                        clip: activeClip,
                        fade: activeFade,
                        soft: softEdge,
                        opacity: localOpacity,
                        srgb: srgbBlend,
                        into: &instances,
                        marks: &marks
                    )
                }
            case let .radial(authoredInner, authoredOuter):
                let inner = liveGradientTop ?? authoredInner
                let outer = liveGradientBottom ?? authoredOuter
                let uv = SIMD4<Float>(rectPx.z * 0.5, rectPx.w * 0.5, max(1e-3, rectPx.z * 0.5), max(1e-3, rectPx.w * 0.5))
                emitStopSpans(
                    stops: [GradientStop(inner, at: 0), GradientStop(outer, at: 1)],
                    rect: rectPx,
                    radii: radiiPx,
                    uv: uv,
                    clip: activeClip,
                    fade: activeFade,
                    soft: softEdge,
                    opacity: localOpacity,
                    srgb: srgbBlend,
                    into: &instances,
                    marks: &marks
                )
            }
        }

        let effBorderColor = liveBorderColor ?? presentedBorder ?? (borderGradSpec?.top ?? el.borderColor)
        let springingBottom = paintStore.has(nid, Props.BORDER_BOTTOM)
            && (paintStore.isAnimating(nid, Props.BORDER_BOTTOM) || paintStore.isAnimating(nid, Props.BORDER))
        let topPremul = premulSIMD4(effBorderColor, opacity: localOpacity, srgb: srgbBlend)
        let borderBottomColor: Color? = (bwPx > 0 && (borderGradSpec != nil || springingBottom))
            ? (paintStore.get(nid, Props.BORDER_BOTTOM).map(Color.init) ?? borderGradSpec?.bottom ?? effBorderColor)
            : nil
        let borderBottomPremul: SIMD4<Float>? = borderBottomColor.flatMap { c in
            let p = premulSIMD4(c, opacity: localOpacity, srgb: srgbBlend)
            return (borderGradSpec != nil || p != topPremul) ? p : nil
        }

        let fillPaintedByGrad = radialGradSpec != nil || linearGradSpec != nil || el.gradient != nil
        let hasSurface = el.surfacePayload != nil
        let fillDrawnSeparately = fillPaintedByGrad || hasSurface
        if let (surface, fit) = el.surfacePayload {
            if hasSolidBg && !fillPaintedByGrad {
                instances.append(RenderInstance(
                    rect: rectPx, radii: shapeRadiiPx,
                    fill: premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                    params: SIMD4<Float>(0, KIND_RECT, softEdge, 1), uv: .zero, clip: activeClip, fade: activeFade
                ))
                marks.append(0)
            }
            surfaceVideo.snapshot(surface, path: node.path)
            let visible = rectPx.x < activeClip.z && rectPx.y < activeClip.w
                && rectPx.x + rectPx.z > activeClip.x && rectPx.y + rectPx.w > activeClip.y
            if visible {
                surfaceVideo.pull(surface, at: now, wallTime: currentTime, waker: waker)
                newSurfaces.append(SurfaceDraw(
                    surface: surface.placed(el.surfacePlace), fit: fit, beforeInstance: UInt32(instances.count),
                    rect: rectPx, radii: radiiPx, clip: activeClip, clipFade: activeFade, opacity: localOpacity
                ))
            } else {
                surfaceVideo.unpulled(surface)
            }
        }
        if let dash = el.dashedBorder, bwPx > 0 && (effBorderColor.a > 0.001 || (borderBottomColor?.a ?? 0) > 0.001) {
            if hasSolidBg && !fillPaintedByGrad && !hasSurface {
                instances.append(RenderInstance(
                    rect: rectPx,
                    radii: shapeRadiiPx,
                    fill: premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend),
                    border: .zero,
                    params: SIMD4<Float>(0, KIND_RECT, softEdge, 1.0),
                    uv: .zero,
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
            }
            instances.append(RenderInstance(
                rect: rectPx,
                radii: shapeRadiiPx,
                fill: topPremul,
                border: borderBottomPremul ?? topPremul,
                params: SIMD4<Float>(bwPx, KIND_DASHED, softEdge, 1.0),
                uv: SIMD4<Float>(max(1, dash.dash * scale), max(1, dash.gap * scale), dash.phase * scale, 0),
                clip: activeClip,
                fade: activeFade
            ))
            marks.append(0)
        } else if let bottomPremul = borderBottomPremul, bwPx > 0 {
            let bgPremul = fillPaintedByGrad || hasSurface ? .zero : premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend)
            instances.append(RenderInstance(
                rect: rectPx,
                radii: shapeRadiiPx,
                fill: bgPremul,
                border: topPremul,
                params: SIMD4<Float>(bwPx, KIND_GRADIENT, softEdge, 1.0),
                uv: bottomPremul,
                clip: activeClip,
                fade: activeFade
            ))
            marks.append(0)
        } else if (hasSolidBg && !fillDrawnSeparately) || (bwPx > 0 && effBorderColor.a > 0.001) {
            let sidesVec: SIMD4<Float>
            if let s = el.borderSides {
                sidesVec = SIMD4<Float>(
                    snapBorderWidthPx(s.top, scale: scale),
                    snapBorderWidthPx(s.right, scale: scale),
                    snapBorderWidthPx(s.bottom, scale: scale),
                    snapBorderWidthPx(s.left, scale: scale)
                )
            } else {
                sidesVec = .zero
            }
            let fill: SIMD4<Float>
            if fillDrawnSeparately {
                fill = .zero
            } else if el.borderWidth == 0 && bwPx == 0 && sidesVec == .zero {
                fill = plainFill(paintBg, opacity: localOpacity, srgb: srgbBlend)
            } else {
                fill = premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend)
            }
            var rectInst = RenderInstance(
                rect: rectPx,
                radii: shapeRadiiPx,
                fill: fill,
                border: bwPx > 0 ? topPremul : .zero,
                params: SIMD4<Float>(bwPx, KIND_RECT, softEdge, 1.0),
                uv: sidesVec,
                clip: activeClip,
                fade: activeFade
            )
            if (!hasSolidBg || fillDrawnSeparately) && bwPx > 0 && effBorderColor.a > 0.001 && sidesVec == .zero {
                PaintBands.pushRing(into: &instances, marks: &marks, inst: rectInst)
            } else {
                if loopVisible, let spec = el.loopingSpec, case let .opacityCycle(curve) = spec.kind,
                   spec.mode == .wrap, loopRuntime.tracks[nid]?.isActive(at: paintStore.nodeTime(nid)) == true,
                   publishHitGeometry, instances.count == layerStartIdx,
                   !parentInCache, !parentIsRotated, !needsLayer, !hasChildren,
                   !parentScopeTurnPresent,
                   let loopVal = loopOpacity, loopVal > 1e-6,
                   bwPx == 0, sidesVec == .zero,
                   el.isPlainCycleDecoration, let dt = curve.frameInterval(), dt.isFinite,
                   curve.stops.allSatisfy({ $0.fraction.isFinite && $0.opacity.isFinite &&
                       $0.opacity > 0.001 && $0.opacity <= 1 && paintBg.a * $0.opacity > 0.0005 }) {
                    var ink = paintBg.simd4(srgb: srgbBlend)
                    if srgbBlend {
                        if paintBg.r == 1 { ink.x = 1 }
                        if paintBg.g == 1 { ink.y = 1 }
                        if paintBg.b == 1 { ink.z = 1 }
                    }
                    let cycleScale = localOpacity / loopVal
                    let cycleOpacityScale = infoOpacity / loopVal
                    rectInst.fill = SIMD4(ink.x * fill.w, ink.y * fill.w, ink.z * fill.w, fill.w)
                    rectInst.params.w = localOpacity
                    cyclePaint.record(node: nid, element: myElementIndex, path: node.path, index: instances.count,
                                      rect: rectPx, ink: ink, scale: cycleScale, opacityScale: cycleOpacityScale,
                                      curve: curve, interval: dt)
                }
                instances.append(rectInst)
                marks.append(0)
            }
        }

        // 5. Inset shadows
        if !flatFocusWithinShadows {
            for (sIdx, sh) in shadows.enumerated() where sh.inset {
                let sp = sh.spread * scale
                let shColor = ((sIdx == 0 ? liveShadowColor : nil) ?? (sIdx < shadowColorProps.count ? paintStore.get(nid, shadowColorProps[sIdx]).map(Color.init) : nil) ?? sh.color)
                    .scaleAlpha(shadowLoopAlpha(nid, sIdx))
                instances.append(RenderInstance(
                    rect: rectPx,
                    radii: radiiPx,
                    fill: premulSIMD4(shColor, opacity: localOpacity, srgb: srgbBlend),
                    border: .zero,
                    params: SIMD4<Float>(sp, KIND_INSET, max(0, sh.blur * scale), 1.0),
                    uv: SIMD4<Float>(sh.x * scale, sh.y * scale, 0, 0),
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
            }
        }

        // 6. Effect slot (`El.effect`, `runtime/paint/slots.rs`)
        if !effectEmitted, let eff = effectSpec {
            let appliesOpacity = el._cold?.effectAppliesOpacity ?? false
            let slotOpacity = localOpacity.clamped(to: 0...1)
            if !appliesOpacity || slotOpacity > 0.001 {
                let mark32 = UInt32(truncatingIfNeeded: eff.id)
                let packedMark = SIMD4<Float>(
                    Float(mark32 & 0xFFFF),
                    Float((mark32 >> 16) & 0xFFFF),
                    0,
                    0
                )
                let effScale = scale * sc.x
                let slotInst = RenderInstance(
                    rect: rectPx,
                    radii: radiiPx,
                    fill: SIMD4<Float>(0, 0, 0, appliesOpacity ? slotOpacity : 1.0),
                    border: packedMark,
                    params: SIMD4<Float>(eff.wantsBackdrop ? 1.0 : 0.0, KIND_EFFECT, eff.bleed * effScale, effScale),
                    uv: eff.data,
                    clip: activeClip,
                    fade: activeFade
                )
                if appliesOpacity || slotOpacity >= 1.0 {
                    instances.append(slotInst)
                    marks.append(mark32)
                } else {
                    var layerBegin = RenderInstance.beginLayer(
                        bounds: rectPx,
                        clip: activeClip,
                        spec: LayerSpec(opacity: slotOpacity, blend: .sourceOver, blur: 0, clipRadius: 0)
                    )
                    layerBegin.fade = activeFade
                    instances.append(layerBegin)
                    marks.append(0)
                    var innerSlot = slotInst
                    innerSlot.clip = NO_CLIP
                    innerSlot.fade = .zero
                    instances.append(innerSlot)
                    marks.append(mark32)
                    instances.append(RenderInstance.endLayer())
                    marks.append(0)
                }
            }
        }
    }

    @inline(never)
    private func paintHeaderImageAndPixels(
        el: El<State>,
        rectPx: SIMD4<Float>,
        radiiPx: SIMD4<Float>,
        activeClip: SIMD4<Float>,
        activeFade: SIMD4<UInt32>,
        visibleClipPt: MotionRect,
        sc: Vec2,
        scale: Float,
        paintEffOpacity: Float,
        localOpacity: Float,
        canSnap: Bool,
        inFlight: Bool,
        now: Double,
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        imageFixups: inout [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)]
    ) {
        let imageFilterMode = el._cold?.imageFilter ?? .linear
        let pixelsTintColor = el._cold?.pixelsTint
        let pixelsWrapSpec = el._cold?.pixelsWrap
        let imageFlagsBase: UInt32 = (imageFilterMode == .nearest ? IMAGE_FLAG_NEAREST : 0)
            | (pixelsTintColor != nil ? IMAGE_FLAG_TINT : 0)
        let imageFillColor: SIMD4<Float> = pixelsTintColor.map {
            premulSIMD4($0, opacity: localOpacity, srgb: srgbBlend)
        } ?? SIMD4<Float>(localOpacity, localOpacity, localOpacity, localOpacity)

        if let img = el.imagePayload, img.width > 0 && img.height > 0 {
            let region = imagePacker.insert(img)
            let imageEdges = region.edges
            let idx = instances.count
            instances.append(RenderInstance(
                rect: rectPx,
                radii: radiiPx,
                fill: imageFillColor,
                border: .zero,
                params: SIMD4<Float>(Float(region.page), KIND_IMAGE, Float(imageFlagsBase), 1.0),
                uv: imageEdges,
                clip: activeClip,
                fade: activeFade
            ))
            marks.append(0)
            imageFixups.append((idx, imageEdges, Float(img.width), Float(img.height)))
        } else if let px = el.pixelsPayload {
            let visible = paintEffOpacity * el.elPaintAlpha > 0.001 && visibleClipPt.width > 0 && visibleClipPt.height > 0
            if let (region, sz) = placedPixels(px, at: now, visible: visible, box: rectPx,
                                               fit: el.pixelsFitMode, place: el.surfacePlace) {
                let imageEdges = region.edges
                let drawRect: SIMD4<Float>
                let drawUV: SIMD4<Float>
                let drawBorder: SIMD4<Float>
                let drawWrap: Float
                let drawRadii: SIMD4<Float>
                if let wrap = pixelsWrapSpec, wrap.rect.count >= 4 {
                    drawRect = rectPx
                    drawUV = imageEdges
                    drawBorder = SIMD4<Float>(
                        rectPx.x + wrap.rect[0] * sc.x * scale,
                        rectPx.y + wrap.rect[1] * sc.y * scale,
                        wrap.rect[2] * sc.x * scale,
                        wrap.rect[3] * sc.y * scale
                    )
                    switch wrap.mode {
                    case .extend: drawWrap = Float(IMAGE_WRAP_EXTEND)
                    case .repeat: drawWrap = Float(IMAGE_WRAP_REPEAT)
                    case .mirror: drawWrap = Float(IMAGE_WRAP_MIRROR)
                    }
                    drawRadii = radiiPx
                } else {
                    let avgSc = (sc.x + sc.y) * 0.5
                    let pixelsSnapU: Float = (canSnap && !inFlight)
                        ? (1.0 - abs(avgSc - 1.0) * 32.0).clamped(to: 0.0...1.0)
                        : 0.0
                    let fitted = Runtime.fittedPixelsGeometry(
                        box: rectPx,
                        uv: imageEdges,
                        imageWidth: Float(sz.width),
                        imageHeight: Float(sz.height),
                        fit: el.pixelsFitMode,
                        place: el.surfacePlace,
                        pixelScale: scale,
                        snapWeight: pixelsSnapU
                    )
                    drawRect = fitted.rect
                    drawUV = fitted.uv
                    drawBorder = drawUV == imageEdges ? .zero : imageEdges
                    drawWrap = 1.0
                    let maxR = min(drawRect.z, drawRect.w) * 0.5
                    drawRadii = el.pixelsFitMode != nil
                        ? SIMD4<Float>(min(radiiPx.x, maxR), min(radiiPx.y, maxR), min(radiiPx.z, maxR), min(radiiPx.w, maxR))
                        : radiiPx
                }
                let idx = instances.count
                instances.append(RenderInstance(
                    rect: drawRect,
                    radii: drawRadii,
                    fill: imageFillColor,
                    border: drawBorder,
                    params: SIMD4<Float>(Float(region.page), KIND_IMAGE, Float(imageFlagsBase), drawWrap),
                    uv: drawUV,
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
                imageFixups.append((idx, drawUV, Float(sz.width), Float(sz.height)))
            }
        }
    }

    @inline(never)
    private func paintHeaderIconAndTerminalGrid(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        myElementIndex: Int,
        effRect: MotionRect,
        rectPx: SIMD4<Float>,
        exactEdgesPx: SIMD4<Float>,
        paintedEdges: SIMD4<Float>,
        activeClip: SIMD4<Float>,
        activeFade: SIMD4<UInt32>,
        sc: Vec2,
        scale: Float,
        effBlur: Float,
        localOpacity: Float,
        pressTint: (color: Color?, frac: Float),
        liveTextColor: Color?,
        defaultForeground: Color,
        inheritedSnap: PixelSnap.Inherit,
        canSnap: Bool,
        unscaled: Bool,
        boxGliding: Bool,
        inFlight: Bool,
        nodeScaleMotion: PaintScaleMotion,
        parentIsRotated: Bool,
        parentInCache: Bool,
        hasChildren: Bool,
        publishHitGeometry: Bool,
        loopVisible: Bool,
        loopRotation: Float?,
        lcdAvailable: Bool,
        now: Double,
        paintStore: AnimationStore,
        motionRasterActive: Bool,
        motionGlyphMasks: inout [SIMD3<Float>: Float],
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        glyphFixups: inout [GlyphUVFixup],
        imageFixups: inout [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)],
        usedLCD: inout Bool
    ) {
        func appendIcon(
            _ entry: GlyphAtlas.Entry,
            _ rect: SIMD4<Float>,
            _ ink: SIMD4<Float>,
            _ clip: SIMD4<Float>,
            _ fade: SIMD4<UInt32>,
            _ rotated: Bool,
            _ turn: Float,
            _ forceFiltered: Bool,
            _ animatedRecord: (node: NodeId, icon: SVGIcon, pixelSize: Int, drawnSize: Float?, mirrored: Bool)?,
            _ rotationRecord: (node: NodeId, element: Int, path: String, baseTurn: Float)?
        ) {
            guard entry.uv != .zero else { return }
            let pixels = SIMD2(Float(entry.pixelSize.x), Float(entry.pixelSize.y))
            let near: (Float) -> Bool = { abs($0 - $0.rounded()) < 1.0 / 512 }
            let aligned = !rotated && !forceFiltered && abs(turn) < 1e-6 && near(rect.x) && near(rect.y)
                && abs(rect.z - pixels.x) < 1.0 / 512 && abs(rect.w - pixels.y) < 1.0 / 512
            var box = SIMD4(rect.x.rounded(), rect.y.rounded(), pixels.x, pixels.y)
            var uv = entry.uv
            if !aligned {
                let texel = SIMD2(rect.z, rect.w) / pixels
                let du = (uv.z - uv.x) / pixels.x, dv = (uv.w - uv.y) / pixels.y
                box = rect + SIMD4(-texel.x, -texel.y, 2 * texel.x, 2 * texel.y)
                uv += SIMD4(-du, -dv, du, dv)
                if motionRasterActive { motionGlyphMasks[SIMD3(uv.x, uv.y, Float(entry.page))] = 0 }
            }
            let slotIndex = instances.count
            glyphFixups.append((slotIndex, uv, box.z, box.w, entry.page, !aligned))
            instances.append(RenderInstance(rect: box, radii: .zero, fill: ink, border: .zero,
                                            params: SIMD4(turn, KIND_GLYPH, 0, 1), uv: uv, clip: clip, fade: fade))
            marks.append(0)
            if let rec = animatedRecord {
                cyclePaint.recordIcon(
                    node: rec.node,
                    index: slotIndex,
                    icon: rec.icon,
                    pixelSize: rec.pixelSize,
                    drawnSize: rec.drawnSize,
                    origin: SIMD2<Float>(rect.x, rect.y),
                    mirrored: rec.mirrored,
                    aligned: aligned,
                    rect: box
                )
            }
            if let rot = rotationRecord {
                cyclePaint.recordRotation(
                    node: rot.node,
                    element: rot.element,
                    path: rot.path,
                    index: slotIndex,
                    baseTurn: rot.baseTurn,
                    rect: box,
                    uv: uv
                )
            }
        }

        if let (svg, iconSizePt) = el.iconPayload {
            let iconPx = max(1, Int((iconSizePt * scale).rounded()))
            let iconColor = applyPressColor(pressTint.color, to: liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? el.textColor ?? defaultForeground, frac: pressTint.frac)
            let iconKind = textSystem.iconKind(svg)
            let hasRotLoop: Bool = {
                guard let spec = el.loopingSpec else { return false }
                switch spec.kind {
                case .rotation, .rotationPaced: return true
                default: return false
                }
            }()
            if iconKind == .animatedMono, !reducedMotion || iconPlaybackHonoredUnderReducedMotion(nid) {
                let col = premulSIMD4(iconColor, opacity: localOpacity, srgb: srgbBlend)
                let rotated = parentIsRotated || abs(el.rotate) > 1e-4
                let exactSide = min(effRect.width, effRect.height) * scale
                let restingExact = canSnap && !rotated && nodeScaleMotion == .still && unscaled && !boxGliding && !inFlight
                    && abs(exactSide - iconSizePt * scale) < 1.0 / 512.0
                    && abs(paintStore.get(nid, Props.ICON_TURN) ?? el.iconRotation) < 1e-6
                let canvas = restingExact && exactSide > 1e-4 ? max(1, Int(ceil(exactSide - 1.0 / 64.0))) : iconPx
                let drawnSide: Float? = restingExact && exactSide > 1e-4 ? exactSide : nil
                let pw = Float(canvas)
                let ph = Float(canvas)
                let ix: Float
                let iy: Float
                if restingExact && exactSide > 1e-4 {
                    let rigidPx = inheritedSnap.rigidPixels(scale: scale)
                    ix = PixelSnap.iconOnGrid(lo: exactEdgesPx.x, span: effRect.width * scale, exact: exactSide, rigid: rigidPx.x)
                    iy = PixelSnap.iconOnGrid(lo: exactEdgesPx.y, span: effRect.height * scale, exact: exactSide, rigid: rigidPx.y)
                } else {
                    ix = rectPx.x + (rectPx.z - pw) * 0.5
                    iy = rectPx.y + (rectPx.w - ph) * 0.5
                }
                if let anim = sampleAnimatedIcon(
                    svg,
                    nodeId: nid,
                    pixelSize: canvas,
                    drawnSize: drawnSide,
                    origin: SIMD2<Float>(ix, iy),
                    mirrored: node.mirroredInRtl,
                    color: iconColor,
                    opacity: localOpacity,
                    at: now
                ) {
                    appendIcon(
                        anim.entry,
                        SIMD4(ix, iy, Float(anim.entry.pixelSize.x), Float(anim.entry.pixelSize.y)),
                        col,
                        activeClip,
                        activeFade,
                        rotated,
                        0,
                        false,
                        anim.state == .finished ? nil : (nid, svg, canvas, drawnSide, node.mirroredInRtl),
                        nil
                    )
                } else {
                    let placed = textSystem.glyphAtlas.rasterizeIcon(
                        svg,
                        pixelSize: canvas,
                        drawnSize: drawnSide,
                        mirrored: node.mirroredInRtl
                    )
                    appendIcon(
                        placed,
                        SIMD4(ix, iy, Float(placed.pixelSize.x), Float(placed.pixelSize.y)),
                        col,
                        activeClip,
                        activeFade,
                        rotated,
                        0,
                        false,
                        nil,
                        nil
                    )
                }
            } else if iconKind == .color,
               let colorDecoded = textSystem.colorIcons.rasterize(
                svg,
                pixelSize: iconPx,
                currentColor: iconColor,
                oneColor: el.isIconOneColor ? iconColor : nil,
                mirrored: node.mirroredInRtl
            ), let baseMip = colorDecoded.mips.first {
                if hasRotLoop && !reducedMotion {
                    cyclePaint.noteMissed("a rotation on a colour icon")
                }
                let atlas = RGBA8Atlas(width: Int(baseMip.width), height: Int(baseMip.height), texels: [UInt8](baseMip.rgba))
                let region = imagePacker.insert(atlas)
                let imageEdges = region.edges
                let pw = Float(baseMip.width)
                let ph = Float(baseMip.height)
                let ix = rectPx.x + (rectPx.z - pw) * 0.5
                let iy = rectPx.y + (rectPx.w - ph) * 0.5
                let idx = instances.count
                instances.append(RenderInstance(
                    rect: SIMD4<Float>(ix, iy, pw, ph),
                    radii: .zero,
                    fill: SIMD4<Float>(localOpacity, localOpacity, localOpacity, localOpacity),
                    border: .zero,
                    params: SIMD4<Float>(Float(region.page), KIND_IMAGE, 0, 1.0),
                    uv: imageEdges,
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
                imageFixups.append((idx, imageEdges, pw, ph))
            } else {
                let placed = textSystem.glyphAtlas.rasterizeIcon(
                    svg,
                    pixelSize: iconPx,
                    mirrored: node.mirroredInRtl
                )
                let col = premulSIMD4(iconColor, opacity: localOpacity, srgb: srgbBlend)
                let pw = Float(placed.pixelSize.x)
                let ph = Float(placed.pixelSize.y)
                let rotated = parentIsRotated || abs(el.rotate) > 1e-4
                let baseTurn = paintStore.get(nid, Props.ICON_TURN) ?? el.iconRotation
                let rotating = hasRotLoop && !reducedMotion
                    && loopRuntime.tracks[nid]?.isActive(at: paintStore.nodeTime(nid)) == true
                let loopedTurn: Float = hasRotLoop ? (loopRotation ?? 0) : 0
                let iconTurn = baseTurn + loopedTurn
                let exactSide = min(effRect.width, effRect.height) * scale
                let ix: Float, iy: Float
                if canSnap, !rotated, !rotating, nodeScaleMotion == .still, unscaled, !boxGliding, !inFlight,
                   abs(exactSide - iconSizePt * scale) < 1.0 / 512.0,
                   abs(exactSide - pw) < 1.0 / 512.0, pw == ph,
                   abs(iconTurn) < 1e-6 {
                    let rigidPx = inheritedSnap.rigidPixels(scale: scale)
                    ix = PixelSnap.iconOnGrid(lo: exactEdgesPx.x, span: effRect.width * scale, exact: exactSide, rigid: rigidPx.x)
                    iy = PixelSnap.iconOnGrid(lo: exactEdgesPx.y, span: effRect.height * scale, exact: exactSide, rigid: rigidPx.y)
                } else {
                    ix = rectPx.x + (rectPx.z - pw) * 0.5
                    iy = rectPx.y + (rectPx.w - ph) * 0.5
                }
                let rotInLayer = !hasChildren && (el.isolatedLayer || parentInCache || rotated || effBlur > 0.05 || el.backdropBlur > 0)
                let rotEligible = publishHitGeometry && loopVisible && !hasChildren && !rotInLayer
                    && !el.hasAuthoredHandlers && !el.isHit && !el.focusable && el.a11yHelp == nil
                    && !paintStore.isAnimating(nid, Props.ICON_TURN)
                var rotRecord: (node: NodeId, element: Int, path: String, baseTurn: Float)? = nil
                if rotating {
                    if rotEligible {
                        rotRecord = (nid, myElementIndex, node.path, baseTurn)
                    } else if rotInLayer {
                        cyclePaint.noteMissed("a rotation in a layer")
                    }
                }
                appendIcon(placed, SIMD4(ix, iy, pw, ph), col, activeClip, activeFade,
                           rotated, iconTurn, rotating, nil, rotRecord)
            }
        }

        if let grid = el.terminalGridPayload {
            let ink = liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? el.textColor ?? defaultForeground
            let padding = SIMD4<Float>(el.layout.padding.left * sc.x * scale, el.layout.padding.top * sc.y * scale, 0, 0)
            paintTerminalGridInstances(grid, snappedRect: paintedEdges + padding, exactRect: exactEdgesPx + padding,
                                       clip: activeClip, fade: activeFade,
                                       opacity: localOpacity, defaultColor: ink,
                                       into: &instances, marks: &marks, glyphFixups: &glyphFixups, imageFixups: &imageFixups,
                                       lcdAvailable: { lcdAvailable }, usedLCD: &usedLCD)
        }
    }

    @inline(never)
    private func paintHeaderFinishOutlineAndMarks(
        el: El<State>,
        nodeIndex: Int,
        nodePath: String,
        isExiting: Bool,
        effInert: Bool,
        effRect: MotionRect,
        rectPx: SIMD4<Float>,
        radiiPx: SIMD4<Float>,
        activeClip: SIMD4<Float>,
        activeFade: SIMD4<UInt32>,
        scale: Float,
        localOpacity: Float,
        currentInheritedMark: UInt32,
        markStartIdx: Int,
        instances: inout [RenderInstance],
        marks: inout [UInt32]
    ) {
        let outline = el.elOutline
        let focusOverlay = outline != nil && !hasActiveTextLinks(el) ? resolvedFocusRingOverlay(
            el: el,
            snapIndex: nodeIndex,
            snapPath: nodePath,
            isExiting: isExiting,
            effectiveInert: effInert,
            isFocused: focusedPath == nodePath && !isExiting,
            forceFocusRings: cxSettings.viewDefaults.forceFocusRings,
            defaultRingOutline: cxSettings.viewDefaults.focusRing ?? Outline(width: 2.0, offset: el.focusRingOffset, color: Tok.accent(0, dark: systemDark)),
            devRect: rectPx,
            devRadii: radiiPx,
            pxScale: scale
        ) : nil
        if let ol = outline, focusOverlay == nil, localOpacity > 0.0005 {
            let avgScale = effRect.width > 0.001 ? (rectPx.z / (effRect.width * scale)) : 1.0
            if let og = ShellSliceRenderHelpers.resolvedOutlineGeometry(
                outline: ol,
                devRect: rectPx,
                devRadii: radiiPx,
                pxScale: scale,
                avgScale: avgScale
            ) {
                instances.append(RenderInstance(
                    rect: og.rect,
                    radii: og.radii,
                    fill: .zero,
                    border: premulSIMD4(ol.color, opacity: localOpacity, srgb: srgbBlend),
                    params: SIMD4<Float>(og.widthPx, KIND_RECT, 0, 1.0),
                    uv: .zero,
                    clip: activeClip,
                    fade: activeFade
                ))
                marks.append(0)
            }
        }
        if currentInheritedMark != 0, markStartIdx < marks.count {
            for mIdx in markStartIdx..<marks.count where marks[mIdx] == 0 {
                marks[mIdx] = currentInheritedMark
            }
        }
    }

    private struct PaintHeaderGeomStyle {
        var subtreeDynamic: Bool
        var liveOpacity: Float?
        var liveTextColor: Color?
        var liveBorderColor: Color?
        var liveShadowColor: Color?
        var liveGradientTop: Color?
        var liveGradientBottom: Color?
        var liveTrim: Vec2?
        var snapDisabled: Bool
        var presentedBorder: Color?
        var pinh: PresentedTransform
        var inheritedSnap: PixelSnap.Inherit
        var loopOffset: Vec2
        var sc: Vec2
        var anchor: Vec2
        var anchorTo: Vec2
        var hasOwnScale: Bool
        var extraScrollY: Float
        var nextChildTransform: PresentedTransform
        var shifted: MotionRect
        var effRect: MotionRect
        var parentShift: Vec2
        var nodeScaleMotion: PaintScaleMotion
        var rasterScale: Float
        var effInert: Bool
        var hoverFrac: Float
        var ownOpacity: Float
        var effOpacity: Float
        var effBlur: Float
        var isContinuousCorners: Bool
        var baseRadii: SIMD4<Float>
        var radiiPt: SIMD4<Float>
        var radiiPx: SIMD4<Float>
        var visibleClipPt: MotionRect
        var isExiting: Bool
        var hovered: Bool
        var pressed: Bool
        var pressTint: (color: Color?, frac: Float)
        var focused: Bool
        var effBg: Color
    }

    private struct PaintHeaderLayerSetup {
        var blurHole: Float?
        var layerStartIdx: Int
        var innerLayerStartIdx: Int
        var outerLayerStarts: [Int]
        var needsLayer: Bool
        var paintEffOpacity: Float
        var localOpacity: Float
        var activeClip: SIMD4<Float>
        var activeFade: SIMD4<UInt32>
        var activeGlyphBaseFade: SIMD4<UInt32>
        var nextChildClip: RenderClipState
        var effectEmitted: Bool
        /// `(angle, pivot px)` when a pure shape leaf turns directly without a turned layer (`8fd139591`).
        var directShapeTurn: (angle: Float, pivot: SIMD2<Float>)? = nil
    }

    @inline(never)
    private func paintHeaderResolveGeometryAndStyle(
        nodePtr: UnsafePointer<FlatNode>,
        el: El<State>,
        presented: Presented?,
        loop: LoopSampleResult?,
        parentClipRectPt: MotionRect,
        snap: PixelSnap.Inherit,
        stickyShift: inout Vec2,
        inheritedInert: Bool,
        groupHover: inout Float,
        parentOpacity: Float,
        inheritedTransform: PresentedTransform,
        parentScaleMotion: PaintScaleMotion,
        scale: Float,
        now: Double,
        hasSticky: Bool,
        hasHolds: Bool,
        hasAnimatedTracks: Bool,
        hasGroupFades: Bool,
        hasGroupOpacity: Bool,
        needsInteractionPrepass: Bool,
        canPress: Bool,
        publishHitGeometry: Bool,
        isExitingSlot: Bool,
        paintLiveStore: AnimationStore,
        paintStore: AnimationStore,
        paintScene: Scene,
        presentedById: FramePoseIndex,
        paintMotion: PaintMotionTracks,
        exitingIds: Set<NodeId>,
        nodeHoverFracById: [NodeId: Float],
        nodeOwnOpacityById: [NodeId: Float],
        nodePressById: [NodeId: (color: Color?, frac: Float)],
        hasLiveAnimatedIcon: () -> Bool,
        anchorLookup: (String) -> FlatNode?,
        resolveNodeHoverFrac: (UnsafePointer<FlatNode>, UnsafePointer<El<State>>, Bool) -> Float,
        beforeSticky: inout [MotionRect?],
        newPresentedRects: inout FrameGeometry<MotionRect>,
        newPresentedScales: inout PresentedScales,
        newRectSpringingById: inout [NodeId: Bool],
        newSeenMatched: inout [String: MatchedSeenSnapshot]
    ) -> PaintHeaderGeomStyle {
        let node = nodePtr.pointee
        let nid = node.nodeId
        let subtreeDynamic = loop != nil || !el.liveBindings.isEmpty
            || el.surfacePayload != nil
            || el.runtimeExtra(RenderExtrasKey.effectSpec) != nil
            || el.runtimeExtra("systemMaterial") != nil
            || el.backdropBlur > 0
            || hasLiveAnimatedIcon()

        var liveOpacity: Float? = nil
        var liveScale: Vec2? = nil
        var liveBlur: Float? = nil
        var liveOffset: Vec2? = nil
        var liveFill: Color?
        var liveTextColor: Color?
        var liveBorderColor: Color?
        var liveShadowColor: Color?
        var liveGradientTop: Color?
        var liveGradientBottom: Color?
        var liveRect: MotionRect? = nil
        var liveTrim: Vec2? = nil
        let snapDisabled = snap.off || !el.isPixelSnapEnabled
        for b in el.liveBindings {
            let lnid = NodeId.hash("live:\(node.path):\(b.target)")
            if b.target == .opacity, let v = paintLiveStore.get(lnid, Props.OPACITY) { liveOpacity = v }
            else if b.target == .scale, let v = paintLiveStore.get(lnid, Props.SCALE) { liveScale = v }
            else if b.target == .blur, let bl = paintLiveStore.get(lnid, Props.BLUR) { liveBlur = bl.radius }
            else if b.target == .offset, let o = paintLiveStore.get(lnid, Props.OFFSET) { liveOffset = o }
            else if b.target == .trim, let tr = paintLiveStore.get(lnid, Props.OFFSET) { liveTrim = tr }
            else if b.target == .fill { liveFill = presentedLiveColor(lnid) }
            else if b.target == .textColor { liveTextColor = presentedLiveColor(lnid) }
            else if b.target == .borderColor { liveBorderColor = presentedLiveColor(lnid) }
            else if b.target == .shadowColor { liveShadowColor = presentedLiveColor(lnid) }
            else if b.target == .gradientTop { liveGradientTop = presentedLiveColor(lnid) }
            else if b.target == .gradientBottom { liveGradientBottom = presentedLiveColor(lnid) }
            else if b.target == .rect, let r = paintLiveStore.get(lnid, Props.RECT) {
                // `El::live_rect` is in parent points (`el.rs:359`); offset into world space by parent's origin.
                let parentOrigin = presented?.parent.flatMap {
                    (snapDisabled ? paintScene.exactRect($0)?.origin : nil) ?? presentedById[$0]?.rect.origin
                } ?? node.parentIndex.flatMap { flatNodes.indices.contains($0) ? flatNodes[$0].targetRect.origin : nil }
                    ?? .zero
                liveRect = MotionRect(
                    left: parentOrigin.x + r.left,
                    top: parentOrigin.y + r.top,
                    right: parentOrigin.x + r.right,
                    bottom: parentOrigin.y + r.bottom
                )
            }
        }

        let presentedBorder = presented?.border.map(Color.init)
        let presentedRect = (snapDisabled ? paintScene.exactRect(nid) : nil) ?? presented?.rect
        let baseRect = liveRect ?? presentedRect ?? node.targetRect
        let pinh: PresentedTransform
        var inheritedSnap = snap
        inheritedSnap.grow(growthSnapOffsetY(for: node))
        var anchorScaleMotion: PaintScaleMotion = .still
        if let a = el.anchor, let anchorNode = anchorLookup(a.key) {
            inheritedSnap.placeAtAnchor()
            let anchorRect = newPresentedRects[anchorNode.path]
                ?? presentedRectByPath[anchorNode.path]
                ?? anchorNode.zoomedTargetRect
            let anchorParentId = presentedById[anchorNode.nodeId]?.parent
                ?? anchorNode.parentIndex.flatMap { flatNodes.indices.contains($0) ? flatNodes[$0].nodeId : nil }
            let anchorParentPath: String? = anchorParentId.flatMap { (mountedNode($0) ?? exitingSnapshots[$0])?.path }
            let anchorZoom: Float = anchorParentPath.flatMap {
                newPresentedScales[$0]?.x
                    ?? presentedScales[$0]?.x
                    ?? anchorNode.parentIndex.flatMap { flatNodes.indices.contains($0) ? flatNodes[$0].inheritedScale : nil }
            } ?? 1.0
            pinh = AnchorLayoutHelper.anchoredPaintTransform(
                anchor: a,
                baseRect: liveRect ?? paintScene.world(nid) ?? baseRect,
                ownElScale: el.scale,
                hasScaleTrack: anchoredOverlayHasScaleTrack(el, nodeId: nid),
                anchorDrawnRect: anchorRect,
                anchorInheritedZoom: anchorZoom,
                viewport: viewport
            )
            // The overlay and its subtree snap as one rigid unit at its anchored origin (`1820cbf81`).
            let anchorBase = liveRect ?? paintScene.world(nid) ?? baseRect
            let anchorUnscaled = abs(pinh.scale.x - 1.0) <= 1e-5 && abs(pinh.scale.y - 1.0) <= 1e-5
            if anchorUnscaled {
                inheritedSnap.placeAtAnchor(origin: PixelSnap.anchorRigidOrigin(anchorBase.left + pinh.dx, anchorBase.top + pinh.dy, scale: scale))
            }
            if (abs(pinh.scale.x - 1.0) > 1e-5 || abs(pinh.scale.y - 1.0) > 1e-5),
               let aid = anchorParentId {
                if let cached = newPresentedScales.motion(for: aid) {
                    anchorScaleMotion = cached
                } else if let prev = presentedScales.motion(for: aid) {
                    anchorScaleMotion = prev
                } else if paintStore.isAnimating(aid, Props.SCALE)
                    || paintStore.isAnimating(aid, Props.UNIFORM_SCALE)
                    || paintStore.isAnimating(aid, Props.PRESENCE)
                    || paintStore.isAnimating(aid, Props.PRESS_SCALE) {
                    anchorScaleMotion = .moving
                }
            }
        } else {
            pinh = (el.anchor == nil ? inheritedTransform : .identity)
        }
        let loopOffset = loop?.offset ?? .zero
        let pressOff = el._cold?.pressOffset != nil ? pressOffsetValue(for: nid) : .zero
        let lo = Vec2((liveOffset?.x ?? 0) + loopOffset.x + pressOff.x, (liveOffset?.y ?? 0) + loopOffset.y + pressOff.y)
        let baseScale = presented?.scale ?? el.scale
        let baseScNoPress = Vec2(baseScale.x * (loop?.scale ?? 1), baseScale.y * (loop?.scale ?? 1))
        let ownScNoPress = liveScale.map { Vec2(baseScNoPress.x * max(0, $0.x), baseScNoPress.y * max(0, $0.y)) } ?? baseScNoPress
        let pressSc = el.pressScaleFactor == nil ? 1 : pressScaleValue(for: nid)
        let ownSc = Vec2(ownScNoPress.x * pressSc, ownScNoPress.y * pressSc)
        let sc = Vec2(pinh.scale.x * ownSc.x, pinh.scale.y * ownSc.y)
        let scNoPress = Vec2(pinh.scale.x * ownScNoPress.x, pinh.scale.y * ownScNoPress.y)
        let norm = node.anchorAttachNorm ?? el.origin
        let pivot = Vec2(baseRect.x + baseRect.width * norm.x, baseRect.y + baseRect.height * norm.y)
        let ownDx = pinh.dx + lo.x
        let ownDy = pinh.dy + lo.y
        let centre = Vec2(pivot.x + ownDx, pivot.y + ownDy)
        let centreTo = Vec2(
            pinh.anchorTo.x + (centre.x - pinh.anchor.x) * pinh.scale.x,
            pinh.anchorTo.y + (centre.y - pinh.anchor.y) * pinh.scale.y
        )
        let hasOwnScaleNoPress = abs(ownScNoPress.x - 1.0) > 1e-5 || abs(ownScNoPress.y - 1.0) > 1e-5
        let hasOwnScale = hasOwnScaleNoPress || abs(ownSc.x - 1.0) > 1e-5 || abs(ownSc.y - 1.0) > 1e-5
        let (anchor, anchorTo) = hasOwnScale ? (centre, centreTo) : (pinh.anchor, pinh.anchorTo)
        let (anchorRest, anchorRestTo) = hasOwnScaleNoPress ? (centre, centreTo) : (pinh.anchor, pinh.anchorTo)
        let extraScrollY = el.layout.scrollAxes.contains(.vertical) ? slice2State.scrollExtraYByPath[node.path] ?? 0 : 0
        var nextChildTransform = PresentedTransform(
            dx: ownDx,
            dy: ownDy - extraScrollY,
            anchor: anchor,
            anchorTo: anchorTo,
            scale: sc
        )
        let staticOffset = (presented?.rect == nil || liveRect != nil) ? el.offset : .zero
        let shifted = baseRect.offsetBy(Vec2(ownDx + staticOffset.x, ownDy + staticOffset.y))
        let restingRect: MotionRect
        if abs(scNoPress.x - 1.0) > 1e-5 || abs(scNoPress.y - 1.0) > 1e-5 || anchorRest != anchorRestTo {
            restingRect = MotionRect(
                left: anchorRestTo.x + (shifted.left - anchorRest.x) * scNoPress.x,
                top: anchorRestTo.y + (shifted.top - anchorRest.y) * scNoPress.y,
                right: anchorRestTo.x + (shifted.right - anchorRest.x) * scNoPress.x,
                bottom: anchorRestTo.y + (shifted.bottom - anchorRest.y) * scNoPress.y
            )
        } else {
            restingRect = shifted
        }
        var effRect: MotionRect
        if abs(sc.x - 1.0) > 1e-5 || abs(sc.y - 1.0) > 1e-5 || anchor != anchorTo {
            effRect = MotionRect(
                left: anchorTo.x + (shifted.left - anchor.x) * sc.x,
                top: anchorTo.y + (shifted.top - anchor.y) * sc.y,
                right: anchorTo.x + (shifted.right - anchor.x) * sc.x,
                bottom: anchorTo.y + (shifted.bottom - anchor.y) * sc.y
            )
        } else {
            effRect = shifted
        }
        let parentShift = stickyShift
        if hasSticky {
            if !isExitingSlot {
                beforeSticky[node.index] = effRect
            }
            if el.anchor != nil && !node.isSticky {
                stickyShift = .zero
            } else if (node.isSticky || hasHolds) && nodeIndexById[nid] != nil {
                let offset: Vec2 = paintStore.get(nid, Props.OFFSET) ?? .zero
                let undo = Vec2(-(offset.x + lo.x) * pinh.scale.x, -(offset.y + lo.y) * pinh.scale.y)
                let constraint = effRect.offsetBy(undo)
                stickyShift = computeStickyShift(
                    nodeIndex: node.index,
                    parentStickyShift: parentShift,
                    nodes: flatNodes,
                    rectOf: { $0.nodeId == nid ? constraint : beforeSticky[$0.index] ?? $0.targetRect }
                ).shift
            }
            if stickyShift != .zero {
                effRect = effRect.offsetBy(stickyShift)
                stuckShiftsByPath[node.path] = stickyShift
            }
        }
        if el.pressScaleFactor != nil {
            recordPressRestingHit(path: node.path, rect: restingRect.offsetBy(stickyShift), clip: parentClipRectPt, turn: el.rotate)
        }
        let ownScaleSpringMoving = paintMotion.unheldScale.contains(nid)
        let ownLiveScaleMoving = el.liveBindings.contains { b in
            b.target == .scale
                && (paintLiveStore.isMoving(NodeId.hash("live:\(node.path):\(b.target)"), Props.SCALE) || isLinearTweenActive(b.source))
        }
        // A `scale` / `sequence` loop that is playing moves the node's scale (`build.rs` `loop_scale`).
        let ownLoopScaleMoving = loop != nil && !reducedMotion && (loopRuntime.tracks[nid].map { track in
            let lnow = paintStore.nodeTime(nid)
            return track.scale(at: lnow, reduced: false) != nil && track.isActive(at: lnow)
        } ?? false)
        let effectiveParentScaleMotion = max(parentScaleMotion, anchorScaleMotion)
        let nodeScaleMotion = textScaleMotion(
            node: nid, local: ownSc.x, world: sc.x, inherited: effectiveParentScaleMotion,
            live: el.liveBindings.contains(where: { $0.target == .scale }), anchored: el.anchor != nil,
            animating: ownScaleSpringMoving || ownLiveScaleMoving || ownLoopScaleMoving, at: now)
        let restScale = el.anchor != nil && effectiveParentScaleMotion == .still ? pinh.scale.x : pinh.stillScale
        nextChildTransform.stillScale = nodeScaleMotion == .still ? sc.x : restScale
        let rasterScale = nodeScaleMotion.raster(sc: sc.x, rest: restScale)
        let effInert = inheritedInert || el.isInert
        let hoverFrac = needsInteractionPrepass ? (nodeHoverFracById[nid] ?? 0) : withUnsafePointer(to: el) { elPtr in
            resolveNodeHoverFrac(nodePtr, elPtr, effInert)
        }
        let ownOpacity: Float
        if needsInteractionPrepass {
            ownOpacity = nodeOwnOpacityById[nid] ?? 1
        } else {
            let groupFactor = hasGroupFades || node.paintTraits.contains(.groupOpacity)
                ? resolveGroupOpacityFactor(nodeId: nid, group: el.groupOpacity, nodePath: node.path,
                                            inheritedGroupFrac: groupHover, sampledRest: paintScene.get(nid, Props.GROUP_REST))
                : 1
            ownOpacity = ((liveOpacity ?? presented?.opacity ?? el.opacity) * groupFactor).clamped(to: 0...1)
            if hasGroupOpacity && (el.isHoverGroup || el.hoverBg != nil || el.hoverGroupShare != nil) {
                groupHover = hoverFrac
            }
        }
        let effOpacity = (parentOpacity * ownOpacity).clamped(to: 0...1)
        let effBlur = max(0, liveBlur ?? presented?.blur ?? el.blur)
        let isContinuousCorners = (el.runtimeExtra(RenderExtrasKey.continuousCorners) as? Bool) ?? false
        let baseRadii = SIMD4<Float>(
            el.corners.topLeft,
            el.corners.topRight,
            el.corners.bottomRight,
            el.corners.bottomLeft
        )
        let animR = presented?.corners
        let radiiPt = (animR.map { r in
            SIMD4<Float>(r.topLeft, r.topRight, r.bottomRight, r.bottomLeft)
        } ?? baseRadii).withContinuousCorners(isContinuousCorners)
        let radiiPx = radiiPt * scale

        let visibleClipPt = intersectRects(parentClipRectPt, effRect)
        newPresentedRects.record(effRect, at: node.index, path: node.path)
        newPresentedScales.record(at: node.index, path: node.path, id: nid, scale: sc, motion: nodeScaleMotion)

        let isExiting = exitingIds.contains(nid)
        let parentSpringing = !newRectSpringingById.isEmpty && presented?.parent.flatMap { newRectSpringingById[$0] } == true
        let ownSpatialMoving =
            paintMotion.spatial.contains(nid) ||
            (!el.layout.scrollAxes.isEmpty && scrollStore.isMoving(NodeId.hash("scroll:" + node.path), Props.SCROLL))
        if !isExiting {
            if parentSpringing || ownSpatialMoving { newRectSpringingById[nid] = true }
        }
        let flatFocusWithin = el.focusWithinFlat && !effInert && !isExiting && isFocusWithin(node.path)
        let hovered = !flatFocusWithin && !isExiting && (hoverFrac > 0.0005 || (!effInert && matchesAuthoredKey(hoveredKey, node.key)))
        let pressed = canPress && (isNodePressedVisually(path: node.path, effectiveInert: effInert || isExiting)
            || (!effInert && !isExiting && pressedPath != node.path && pressedPointerInside && matchesAuthoredKey(pressedKey, node.key)))
        let pressTint = nodePressById[nid] ?? (nil, 0.0)
        let focused = (focusedPath == node.path) && !isExiting
        let highlightActive = focused && (focusVisible || (el.focusHighlightColor != nil && hoveredHighlightActive))

        // At rest the authored fill preserves exact saturated channel endpoints.
        let animatedFill = presented?.fill.flatMap { fill in
            (presented?.isExiting == true || (hasAnimatedTracks && paintStore.isAnimating(nid, Props.FILL))) ? Color(fill) : nil
        }
        var effBg = liveFill ?? animatedFill ?? el.background
        if pressed, let pbg = el.pressBg {
            effBg = blendColorOver(bottom: effBg, top: pbg, srgb: srgbBlend)
        } else if !flatFocusWithin, let hbg = el.hoverBg {
            let effectiveHover = hoverFrac > 0.0005 ? hoverFrac : (hovered ? 1.0 : 0.0)
            if effectiveHover > 0.0005 {
                effBg = blendColorOver(bottom: effBg, top: hbg.scaleAlpha(effectiveHover), srgb: srgbBlend)
            }
        }
        if highlightActive, let activeFocusFill = el.focusFillColor ?? el.focusHighlightColor {
            effBg = activeFocusFill
        }

        if publishHitGeometry, !isExiting, let fid = el.flightId {
            newSeenMatched[fid] = MatchedSeenSnapshot(
                id: nid, path: node.path, rect: effRect,
                corners: animR ?? el.corners, fill: effBg.motionColor, opacity: effOpacity
            )
            matchedFlightRegistry.recordPrevious(flightId: fid, rect: effRect)
        }

        return PaintHeaderGeomStyle(
            subtreeDynamic: subtreeDynamic,
            liveOpacity: liveOpacity,
            liveTextColor: liveTextColor,
            liveBorderColor: liveBorderColor,
            liveShadowColor: liveShadowColor,
            liveGradientTop: liveGradientTop,
            liveGradientBottom: liveGradientBottom,
            liveTrim: liveTrim,
            snapDisabled: snapDisabled,
            presentedBorder: presentedBorder,
            pinh: pinh,
            inheritedSnap: inheritedSnap,
            loopOffset: loopOffset,
            sc: sc,
            anchor: anchor,
            anchorTo: anchorTo,
            hasOwnScale: hasOwnScale,
            extraScrollY: extraScrollY,
            nextChildTransform: nextChildTransform,
            shifted: shifted,
            effRect: effRect,
            parentShift: parentShift,
            nodeScaleMotion: nodeScaleMotion,
            rasterScale: rasterScale,
            effInert: effInert,
            hoverFrac: hoverFrac,
            ownOpacity: ownOpacity,
            effOpacity: effOpacity,
            effBlur: effBlur,
            isContinuousCorners: isContinuousCorners,
            baseRadii: baseRadii,
            radiiPt: radiiPt,
            radiiPx: radiiPx,
            visibleClipPt: visibleClipPt,
            isExiting: isExiting,
            hovered: hovered,
            pressed: pressed,
            pressTint: pressTint,
            focused: focused,
            effBg: effBg
        )
    }

    @inline(never)
    private func paintHeaderSetupLayersAndClips(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        myElementIndex: Int,
        parentClip: RenderClipState,
        effRect: MotionRect,
        rectPx: SIMD4<Float>,
        radiiPx: SIMD4<Float>,
        boundsClipPx: SIMD4<Float>,
        visibleClipPt: MotionRect,
        sc: Vec2,
        scale: Float,
        effOpacity: Float,
        enclosingLayerOpacity: Float,
        effBlur: Float,
        effInert: Bool,
        hairlineAlpha: Float,
        clipMisses: Bool,
        isLeaf: Bool,
        hasChildren: Bool,
        hasRaised: Bool,
        isDissolveScope: Bool,
        parentIsDissolve: Bool,
        parentIsRotated: Bool,
        reducedTransparency: Bool,
        nodeScaleMotion: PaintScaleMotion,
        nextChildTransform: PresentedTransform,
        snap: PixelSnap.Inherit,
        stickyShift: Vec2,
        clipSpec: RenderClipSpec?,
        effectSpec: RenderEffectSpec?,
        linearGradSpec: RenderLinearGradientSpec?,
        radialGradSpec: RenderRadialGradientSpec?,
        borderGradSpec: RenderBorderGradientSpec?,
        ownRound initialOwnRound: (rect: SIMD4<Float>, radii: SIMD4<Float>)?,
        ownFadePx: SIMD4<Float>,
        cutoutCirclesList: [(center: Vec2, inner: Float, outer: Float)],
        hasCutout: Bool,
        opacityNeedsLayer: Bool,
        cacheEligible: Bool,
        hasClipScope: Bool,
        effBg: Color,
        liveBorderColor: Color?,
        presentedBorder: Color?,
        editSingleLine: Bool,
        initialRectClip: SIMD4<Float>,
        initialMergedFadeWidth: SIMD4<Float>,
        initialMergedFadeOrigin: SIMD4<Float>,
        backdropBlurCount: inout Int,
        frameFadeStops: inout SIMD2<Float>,
        savedNodeStates: inout [NodeId: SavedRaisedNodeState],
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        now: Double
    ) -> PaintHeaderLayerSetup {
        var rectClip = initialRectClip
        var mergedFadeWidth = initialMergedFadeWidth
        var mergedFadeOrigin = initialMergedFadeOrigin
        var ownRound = initialOwnRound

        let savedUnclippedClip = hasClipScope || !el.layout.scrollAxes.isEmpty
            ? intersectClipRects(rectClip, boundsClipPx) : rectClip

        var activeRounded = parentClip.roundedMask
        trimCentralStrip(&activeRounded, clip: &rectClip)
        if !cacheEligible {
            trimCentralStrip(&ownRound, clip: &rectClip)
        }

        // 1. Backdrop blur (`KIND_BACKDROP_BLUR = 13`): emitted ahead of element's layer & shadows (`slots.rs` + `build.rs:654`).
        // Follows `reducedTransparency` (`#2576`) and lifts the legacy 4-slot cap (`#1800`).
        var blurHole: Float? = nil
        if el.backdropBlur > 0, !reducedTransparency,
           visibleClipPt.width > 0, visibleClipPt.height > 0,
           effOpacity * el.elLayerOpacity * el.elPaintAlpha > 0.001 {
            backdropBlurCount += 1
            var blurClip = parentClip.clipPx
            var roundRadii: SIMD4<Float>? = nil
            if let (mask, roundR) = parentClip.roundedMask {
                let cut = intersectClipRects(blurClip, mask)
                if cut == mask {
                    blurClip = mask
                    roundRadii = roundR
                } else {
                    blurClip = cut
                }
            }
            var blurInst = RenderInstance(
                rect: rectPx,
                radii: radiiPx,
                fill: SIMD4<Float>(0, 0, 0, effOpacity * el.elLayerOpacity * el.elPaintAlpha),
                border: .zero,
                params: SIMD4<Float>(el.backdropBlur * sc.x * scale, KIND_BACKDROP_BLUR, 0, sc.x * scale),
                uv: .zero,
                clip: blurClip,
                fade: parentClip.fade
            )
            if let roundR = roundRadii {
                blurInst.roundClipCorners(roundR)
            }
            instances.append(blurInst)
            marks.append(0)
            blurHole = clampSignedCornerRadius(radiiPx, width: rectPx.z, height: rectPx.w)
        }

        let layerStartIdx = instances.count
        var innerLayerStartIdx = layerStartIdx
        var outerLayerStarts: [Int] = []

        var scopeFadeWidth = mergedFadeWidth
        var scopeFadeOrigin = mergedFadeOrigin
        var scopeBaseFade: SIMD4<UInt32> = (scopeFadeWidth != .zero || parentClip.fade != .zero)
            ? packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: rectClip)
            : .zero

        // Outer split 1: preserve a rectangular cut through a rounded corner without recentering corners (`build.rs:661-670`).
        if let (mask, _) = activeRounded ?? ownRound, intersectClipRects(rectClip, mask) != mask {
            outerLayerStarts.append(instances.count)
            var marker = RenderInstance.beginLayer(
                bounds: rectPx,
                clip: rectClip,
                spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
            )
            marker.fade = scopeBaseFade
            instances.append(marker)
            marks.append(0)
            rectClip = NO_CLIP
            scopeFadeWidth = .zero
            scopeFadeOrigin = NO_CLIP
            scopeBaseFade = .zero
        }

        // Outer split 2: nested distinct rounded masks consume ancestor on an outer layer (`build.rs:671-681`).
        if let anc = activeRounded, let own = ownRound, (anc.rect != own.rect || anc.radii != own.radii) {
            outerLayerStarts.append(instances.count)
            var marker = RenderInstance.beginLayer(
                bounds: rectPx,
                clip: anc.rect,
                spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
            )
            marker.fade = packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: anc.rect)
            marker.roundClipCorners(anc.radii)
            instances.append(marker)
            marks.append(0)
            activeRounded = nil
            rectClip = NO_CLIP
            scopeFadeWidth = .zero
            scopeFadeOrigin = NO_CLIP
            scopeBaseFade = .zero
        }

        if let own = ownRound {
            activeRounded = own
        }
        if let (mask, _) = activeRounded {
            rectClip = intersectClipRects(rectClip, mask)
            scopeBaseFade = scopeFadeWidth != .zero
                ? packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: rectClip)
                : .zero
        }

        // Live/truncated text clear of rounded corners can skip isolation and the rounded corner SDF (`build.rs:701-705`).
        var glyphsClear = false
        if let (mask, roundR) = activeRounded,
           ((el.plainText?.isEmpty == false) || (el.richSpans?.isEmpty == false) || el.advanceInRun != nil),
           (el.liveText != nil || el.isTruncateFadeEnabled)
        {
            let textLeft = effRect.x + el.layout.padding.left * sc.x
            let textTop = effRect.y + el.layout.padding.top * sc.y
            let boxW = max(0, effRect.width - (el.layout.padding.left + el.layout.padding.right) * sc.x) * scale
            let boxH = max(0, effRect.height - (el.layout.padding.top + el.layout.padding.bottom) * sc.y) * scale
            let textClipRect = intersectClipRects(rectClip, SIMD4<Float>(textLeft * scale, textTop * scale, textLeft * scale + boxW, textTop * scale + boxH))
            glyphsClear = insideRounded(textClipRect, mask: mask, radii: roundR)
        }

        let ownPaintsCount = paintHeaderOwnPaintsCount(
            el: el,
            effBg: effBg,
            liveBorderColor: liveBorderColor,
            presentedBorder: presentedBorder,
            borderGradSpec: borderGradSpec,
            radialGradSpec: radialGradSpec,
            linearGradSpec: linearGradSpec
        )
        let fadeNeedsLayer = effOpacity > 0.001
            && scopeFadeWidth != .zero
            && inFade(boundsClipPx, clip: rectClip, width: scopeFadeWidth, origin: scopeFadeOrigin)
            && (ownPaintsCount >= 2 || (ownPaintsCount == 1 && hasChildren))
        let roundedTextNeedsLayer = activeRounded != nil && (
            editSingleLine
            || (((el.plainText?.isEmpty == false) || (el.richSpans?.isEmpty == false) || el.advanceInRun != nil)
                && (el.liveText != nil || el.isTruncateFadeEnabled)
                && !glyphsClear)
        )

        let layerOp = el.elLayerOpacity
        let paintEffOpacity = (effOpacity * layerOp).clamped(to: 0...1)
        let layerOpacityNeedsLayer = paintEffOpacity > 0.001 && paintEffOpacity < 0.999 && layerOp < 0.999 && (hasChildren || ownPaintsCount >= 2)
        // `El::shader` isolates its subtree so the fragment shader can sample it (paint/build/layers.rs).
        let ownShader = el.elementShader
        let shaderIsolate = ownShader != nil && paintEffOpacity > 0.001 && rectPx.z > 0 && rectPx.w > 0
        let otherNeedsLayer = el.isolatedLayer || cacheEligible || effBlur > 0.05 || hasCutout || isDissolveScope || parentIsDissolve || opacityNeedsLayer || fadeNeedsLayer || roundedTextNeedsLayer || layerOpacityNeedsLayer || shaderIsolate
        // A pure vector-shape leaf turns its geometry directly instead of opening a turned layer (`8fd139591`).
        let directShapeTurn = abs(el.rotate) > 1e-4 && ShapeGradientPaint.canDirectRotateShape(
            el: el, isLeaf: isLeaf, ownRounded: ownRound != nil, effBlur: effBlur, cacheEligible: cacheEligible,
            needsOtherLayer: otherNeedsLayer, hasClipScope: hasClipScope, effBg: effBg, hasBorderColor: borderGradSpec != nil,
            hasBoxGradient: linearGradSpec != nil || radialGradSpec != nil, hasEffect: effectSpec != nil, isSticky: node.isSticky)
        let needsLayer = otherNeedsLayer || (abs(el.rotate) > 1e-4 && !directShapeTurn)

        var nextChildClip: RenderClipState
        if needsLayer {
            // Inner draws clip tightly to boundsPx inside layer; layer composite applies rounded/feathered mask!
            nextChildClip = RenderClipState(rectPt: visibleClipPt, clipPx: NO_CLIP, fadeWidth: .zero, fadeOrigin: NO_CLIP, fade: .zero, roundedMask: nil)
        } else if hasClipScope {
            var childClip = rectClip
            if ownRound != nil && (el.layout.clipOverflow || (clipSpec?.clipRect ?? false)) {
                childClip = intersectClipRects(childClip, boundsClipPx)
            }
            nextChildClip = RenderClipState(
                rectPt: visibleClipPt,
                clipPx: childClip,
                fadeWidth: scopeFadeWidth,
                fadeOrigin: scopeFadeOrigin,
                fade: scopeBaseFade,
                roundedMask: activeRounded
            )
        } else {
            nextChildClip = RenderClipState(
                rectPt: visibleClipPt,
                clipPx: rectClip,
                fadeWidth: scopeFadeWidth,
                fadeOrigin: scopeFadeOrigin,
                fade: scopeBaseFade,
                roundedMask: activeRounded
            )
        }

        var withoutScrollWidth = parentClip.withoutScrollWidth
        var withoutScrollOrigin = parentClip.withoutScrollOrigin
        if needsLayer || !outerLayerStarts.isEmpty {
            withoutScrollWidth = .zero
            withoutScrollOrigin = NO_CLIP
        } else if ownFadePx != .zero {
            inheritFade(width: &withoutScrollWidth, origin: &withoutScrollOrigin, rect: boundsClipPx, own: ownFadePx)
        }
        nextChildClip.viewportApplies = parentClip.viewportApplies && !needsLayer

        // Keep the outer fade on a sticky edge, including explicit clips between the
        // viewport and its header. Scroll ramps apply to content inside the viewport.
        let axes = el.layout.scrollAxes
        if !axes.isEmpty {
            nextChildClip.clipPx = intersectClipRects(nextChildClip.clipPx, boundsClipPx)
            for slot in 0..<4 where axes.contains(slot == 0 || slot == 2 ? .horizontal : .vertical) {
                withoutScrollWidth[slot] = nextChildClip.fadeWidth[slot]
                withoutScrollOrigin[slot] = nextChildClip.fadeOrigin[slot]
            }
            if let ramp = node.ownScrollFade {
                var widths = ramp.widths * SIMD4<Float>(sc.x, sc.y, sc.x, sc.y) * scale
                let offset = ramp.packedOffsets ?? .zero
                let origin = boundsClipPx + SIMD4<Float>(-abs(widths.x), -abs(widths.y), abs(widths.z), abs(widths.w)) * offset
                let startStops = el.scrollFadeStyle.stops
                let endStops = el.scrollFadeStyle.end?.stops ?? startStops
                if let s = startStops, !s.isEmpty {
                    if frameFadeStops == .zero { frameFadeStops = packFadeStops(s) }
                    if abs(widths.x) > 0 { widths.x = STOP_FADE_BIAS + abs(widths.x) }
                    if abs(widths.y) > 0 { widths.y = STOP_FADE_BIAS + abs(widths.y) }
                }
                if let s = endStops, !s.isEmpty {
                    if frameFadeStops == .zero { frameFadeStops = packFadeStops(s) }
                    if abs(widths.z) > 0 { widths.z = STOP_FADE_BIAS + abs(widths.z) }
                    if abs(widths.w) > 0 { widths.w = STOP_FADE_BIAS + abs(widths.w) }
                }
                inheritFade(width: &nextChildClip.fadeWidth, origin: &nextChildClip.fadeOrigin, rect: origin, own: widths)
                inheritFade(width: &mergedFadeWidth, origin: &mergedFadeOrigin, rect: origin, own: widths)
            }
            nextChildClip.fade = packFade(width: nextChildClip.fadeWidth, origin: nextChildClip.fadeOrigin, clip: nextChildClip.clipPx)
        }
        nextChildClip.withoutScrollWidth = withoutScrollWidth
        nextChildClip.withoutScrollOrigin = withoutScrollOrigin

        let scopeRoundFade: SIMD4<UInt32>
        if !needsLayer, let (mask, roundR) = activeRounded {
            scopeRoundFade = SIMD4<UInt32>(scopeBaseFade.x, scopeBaseFade.y, scopeBaseFade.z, packClipRadii(clip: mask, radii: roundR))
        } else {
            scopeRoundFade = scopeBaseFade
        }
        let activeClip = needsLayer ? NO_CLIP : rectClip
        let activeFade = needsLayer ? SIMD4<UInt32>.zero : scopeRoundFade
        let activeGlyphBaseFade = (needsLayer || glyphsClear) ? (needsLayer ? SIMD4<UInt32>.zero : scopeBaseFade) : scopeRoundFade
        let rawLocalOpacity = needsLayer ? 1.0 : paintEffOpacity
        let localOpacity = (rawLocalOpacity * el.elPaintAlpha * hairlineAlpha).clamped(to: 0...1)

        let turnPivot = SIMD2(rectPx.x + rectPx.z * el.origin.x, rectPx.y + rectPx.w * el.origin.y)
        if hasRaised && !isLeaf {
            savedNodeStates[node.nodeId] = SavedRaisedNodeState(
                childSnap: snap,
                stickyShift: stickyShift,
                elementIndex: myElementIndex,
                visibleClipPt: visibleClipPt,
                unclippedClipPx: savedUnclippedClip,
                unclippedFadeWidth: mergedFadeWidth,
                unclippedFadeOrigin: mergedFadeOrigin,
                unclippedFade: packFade(width: mergedFadeWidth, origin: mergedFadeOrigin, clip: savedUnclippedClip),
                withoutScrollWidth: withoutScrollWidth,
                withoutScrollOrigin: withoutScrollOrigin,
                effOpacity: effOpacity,
                enclosingLayerOpacity: enclosingLayerOpacity,
                nextInert: effInert,
                nextChildTransform: nextChildTransform,
                childIsRotated: parentIsRotated || abs(el.rotate) > 1e-4,
                isDissolveScope: isDissolveScope,
                scaleMotionRaw: nodeScaleMotion.rawValue,
                rectPx: rectPx,
                boundsClipPx: boundsClipPx,
                ownClipRadiiPx: ownRound?.radii,
                rotate: el.rotate,
                turnPivot: turnPivot,
                outerTurnClip: parentClip.clipPx
            )
        }

        // 1b. Self-fading backdrop effect slot (`b171244f2`, `layers.rs:419-442` + `slots.rs::push_backdrop_effect`):
        let ownLayerIsNonOpacity = el.isolatedLayer || cacheEligible || effBlur > 0.05 || abs(el.rotate) > 1e-4
            || hasCutout || isDissolveScope || parentIsDissolve || fadeNeedsLayer || roundedTextNeedsLayer || shaderIsolate
        var effectEmitted = false
        if !ownLayerIsNonOpacity,
           let eff = effectSpec,
           eff.wantsBackdrop,
           el._cold?.effectAppliesOpacity == true {
            effectEmitted = true
            let slotOpacity = (paintEffOpacity * el.elPaintAlpha * hairlineAlpha).clamped(to: 0...1)
            let effectBleedPt = eff.bleed * max(sc.x, sc.y)
            let effectVisible = !clipMisses && (
                (visibleClipPt.width > 0 && visibleClipPt.height > 0)
                || (effectBleedPt > 0
                    && effRect.right + effectBleedPt >= parentClip.rectPt.x
                    && effRect.x - effectBleedPt <= parentClip.rectPt.right
                    && effRect.bottom + effectBleedPt >= parentClip.rectPt.y
                    && effRect.y - effectBleedPt <= parentClip.rectPt.bottom)
            )
            if effectVisible && effOpacity > 0.001 && slotOpacity > 0.001 {
                let mark32 = UInt32(truncatingIfNeeded: eff.id)
                let packedMark = SIMD4<Float>(
                    Float(mark32 & 0xFFFF),
                    Float((mark32 >> 16) & 0xFFFF),
                    0,
                    0
                )
                let effScale = scale * sc.x
                var slotInst = RenderInstance(
                    rect: rectPx,
                    radii: radiiPx,
                    fill: SIMD4<Float>(0, 0, 0, slotOpacity),
                    border: packedMark,
                    params: SIMD4<Float>(1.0, KIND_EFFECT, eff.bleed * effScale, effScale),
                    uv: eff.data,
                    clip: rectClip,
                    fade: scopeBaseFade
                )
                if let (_, roundR) = activeRounded {
                    slotInst.roundClipCorners(roundR)
                }
                instances.append(slotInst)
                marks.append(mark32)
                if blurHole == nil {
                    blurHole = clampSignedCornerRadius(radiiPx, width: rectPx.z, height: rectPx.w)
                }
            }
        }

        if needsLayer {
            var layerFade = scopeBaseFade
            if let (_, roundR) = activeRounded {
                layerFade = SIMD4<UInt32>(layerFade.x, layerFade.y, layerFade.z, packClipRadii(clip: rectClip, radii: roundR))
            }
            var allHoles: [(cx: Float, cy: Float, inner: Float, outer: Float)] = []
            if let hole = clipSpec?.cutoutCircle {
                let f = max(1.0, hole.feather * scale)
                let r = max(0, hole.radius * scale)
                allHoles.append(((effRect.x + hole.cx) * scale, (effRect.y + hole.cy) * scale, r, r + f))
            }
            for hole in cutoutCirclesList {
                let innerPx = max(0, hole.inner * scale)
                let outerPx = max(innerPx + 1.0, hole.outer * scale)
                allHoles.append(((effRect.x + hole.center.x) * scale, (effRect.y + hole.center.y) * scale, innerPx, outerPx))
            }
            // Extra cutout circles nest outside `scopeInst` so each circular hole cuts the composited subtree.
            if allHoles.count > 1 {
                for extraHole in allHoles.dropFirst() {
                    outerLayerStarts.append(instances.count)
                    var holeInst = RenderInstance.beginLayer(
                        bounds: rectPx,
                        clip: rectClip,
                        spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
                    )
                    holeInst.radii = SIMD4<Float>(extraHole.cx, extraHole.cy, extraHole.inner, extraHole.outer)
                    instances.append(holeInst)
                    marks.append(0)
                }
            }
            var scopeInst = RenderInstance.beginLayer(
                bounds: rectPx,
                clip: allHoles.count > 1 ? NO_CLIP : rectClip,
                spec: LayerSpec(opacity: paintEffOpacity, blend: isDissolveScope ? .plusLighter : .sourceOver, blur: effBlur * scale, clipRadius: 0)
            )
            scopeInst.fade = layerFade
            if let firstHole = allHoles.first {
                scopeInst.radii = SIMD4<Float>(firstHole.cx, firstHole.cy, firstHole.inner, firstHole.outer)
            }
            if abs(el.rotate) > 1e-4 {
                scopeInst = scopeInst.turned(
                    angle: el.rotate,
                    pivot: turnPivot
                )
            }
            if shaderIsolate, let shader = ownShader {
                let effScale = max(sc.x * scale, 1e-4)
                let resolved = shader.uniformData.resolve()
                let draw = ElementShaderDraw(
                    layerInstance: UInt32(instances.count),
                    spec: shader.spec,
                    logicalSize: SIMD2<Float>(rectPx.z / effScale, rectPx.w / effScale),
                    elementRect: rectPx,
                    scale: effScale,
                    time: shader.usesClock ? Float(now) : 0,
                    params: resolved.params,
                    paramCount: resolved.count
                )
                if shader.usesClock { paintShaderClocksActive = true }
                scopeInst.params.w = layerShaderParam
                scopeInst.uv = packU64ToFloat4(draw.stateHash)
                paintElementShaders.append(draw)
            }
            innerLayerStartIdx = instances.count
            instances.append(scopeInst)
            marks.append(0)
        }

        return PaintHeaderLayerSetup(
            blurHole: blurHole,
            layerStartIdx: layerStartIdx,
            innerLayerStartIdx: innerLayerStartIdx,
            outerLayerStarts: outerLayerStarts,
            needsLayer: needsLayer,
            paintEffOpacity: paintEffOpacity,
            localOpacity: localOpacity,
            activeClip: activeClip,
            activeFade: activeFade,
            activeGlyphBaseFade: activeGlyphBaseFade,
            nextChildClip: nextChildClip,
            effectEmitted: effectEmitted,
            directShapeTurn: directShapeTurn ? (el.rotate, turnPivot) : nil
        )
    }
}
