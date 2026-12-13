import Foundation
#if os(Android)
import Android
#endif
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
        self.offset = offset.isFinite ? offset.clamped(to: 0...1) : offset
    }

    public init(color: Color, offset: Float) {
        self.color = color
        self.offset = offset.isFinite ? offset.clamped(to: 0...1) : offset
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
    var fallback: EffectFallback?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.bleed == rhs.bleed && lhs.wantsBackdrop == rhs.wantsBackdrop
            && lhs.fallback == rhs.fallback && lhs.data.indices.allSatisfy { lhs.data[$0].bitPattern == rhs.data[$0].bitPattern }
    }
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

    /// Multi-stop gradients share one overlay. Setting a new kind, even
    /// with invalid geometry, retires the previously installed overlay.
    private mutating func resetGradientOverlay() {
        guard _cold?.runtimeExtras.isEmpty == false else { return }
        runtimeExtras[RenderExtrasKey.linearGradient] = nil
        runtimeExtras[RenderExtrasKey.radialGradient] = nil
    }

    internal var gradientOverlayStops: [GradientStop]? {
        if let radial = runtimeExtra(RenderExtrasKey.radialGradient) as? RenderRadialGradientSpec {
            return radial.stops
        }
        return (runtimeExtra(RenderExtrasKey.linearGradient) as? RenderLinearGradientSpec)?.stops
    }

    /// Multi-stop linear gradient using a CSS angle in radians.
    public func linearGradient(angle angleRadians: Float = .pi * 0.5, stops: [GradientStop]) -> Self {
        var copy = self
        copy.resetGradientOverlay()
        guard angleRadians.isFinite, let stops = normalizeGradientStops(stops) else { return copy }
        copy.runtimeExtras[RenderExtrasKey.linearGradient] = RenderLinearGradientSpec(
            angleRadians: angleRadians, stops: stops
        )
        return copy
    }

    @_disfavoredOverload
    public func linearGradient(angle: Float, stops: [(Float, Color)]) -> Self {
        linearGradient(angle: angle, stops: stops.map { GradientStop($0.1, at: $0.0) })
    }

    /// Multi-stop positioned elliptical radial gradient in logical points.
    public func radialGradient(
        center: Vec2 = Vec2(0.5, 0.5),
        radius: RadialRadius = .farthestCorner,
        stops: [GradientStop]
    ) -> Self {
        var copy = self
        copy.resetGradientOverlay()
        guard resolveRadialRadii(radius, centerLocal: center, size: Vec2(1, 1)) != nil,
              let stops = normalizeGradientStops(stops) else { return copy }
        copy.runtimeExtras[RenderExtrasKey.radialGradient] = RenderRadialGradientSpec(
            center: center, radius: radius, stops: stops
        )
        return copy
    }

    @_disfavoredOverload
    public func radialGradient(center: Vec2, radius: RadialRadius, stops: [(Float, Color)]) -> Self {
        radialGradient(center: center, radius: radius, stops: stops.map { GradientStop($0.1, at: $0.0) })
    }

    public func radialGradient(center: Vec2, radius: Float, stops: [(Float, Color)]) -> Self {
        radialGradient(center: center, radius: .pixels(radius), stops: stops)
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
        copy.resetGradientOverlay()
        guard center.x.isFinite, center.y.isFinite, fromAngle.isFinite,
              let normalized = normalizeGradientStops(stops) else { return copy }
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
    // Keep only the first 16 after sorting, including declaration order at
    // hard stops. A public mutable stop or decoded payload may be unclamped.
    var stops: [GradientStop] = []
    stops.reserveCapacity(min(maxElGradientStops, max(2, raw.count)))
    for value in raw where value.offset.isFinite {
        var stop = value
        stop.offset = value.offset.clamped(to: 0...1)
        if stops.count == maxElGradientStops && stop.offset >= stops[maxElGradientStops - 1].offset { continue }
        let index = stops.firstIndex { $0.offset > stop.offset } ?? stops.endIndex
        if stops.count == maxElGradientStops { stops.removeLast() }
        stops.insert(stop, at: index)
    }
    guard let first = stops.first else { return nil }
    if stops.count == 1 {
        stops[0].offset = 0
        stops.append(GradientStop(first.color, at: 1))
    }
    return stops
}

@inline(__always)
internal func premulSIMD4(_ c: Color, opacity: Float = 1.0, srgb: Bool) -> SIMD4<Float> {
    let v = c.simd4(srgb: srgb)
    let a = (v.w * opacity).clamped(to: 0...1)
    return SIMD4<Float>(v.x * a, v.y * a, v.z * a, a)
}

/// Preserve the transfer curve's exact white endpoint before byte blending a borderless fill.
internal func plainFill(_ color: Color, opacity: Float, srgb: Bool) -> SIMD4<Float> {
    var fill = premulSIMD4(color, srgb: srgb)
    let alpha = opacity.clamped(to: 0...1)
    if srgb && fill.w * alpha < 1 {
        if color.r == 1 { fill.x = fill.w }
        if color.g == 1 { fill.y = fill.w }
        if color.b == 1 { fill.z = fill.w }
    }
    return fill * alpha
}

internal let radialStopProps: [Prop<MotionColor>] = (0..<16).map {
    Prop<MotionColor>.custom(UInt16(80 + $0), .color, name: "radialStop\($0)")
}
internal let shadowColorProps: [Prop<MotionColor>] = (0..<8).map {
    Prop<MotionColor>.custom(UInt16(120 + $0), .color, name: "shadowColor\($0)")
}

func resolveRadialRadii(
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

func emitStopSpans(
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
        let relRect = kind == KIND_LAYER_END ? SIMD4<Float>.zero :
            SIMD4<Float>(inst.rect.x - origin.x, inst.rect.y - origin.y, inst.rect.z, inst.rect.w)
        fnvMixFloat4(&h, relRect)
        if kind == KIND_SEGMENT || kind == KIND_TRIANGLE {
            fnvMixFloat4(&h, SIMD4<Float>(inst.radii.x - origin.x, inst.radii.y - origin.y, inst.radii.z - origin.x, inst.radii.w - origin.y))
        } else {
            fnvMixFloat4(&h, inst.radii)
        }
        let matrix = inst.isAffineLayer || inst.isPerspectiveLayer
        var local = inst
        if matrix { local.translate(dx: -origin.x, dy: -origin.y) }
        fnvMixFloat4(&h, local.fill)
        if kind == KIND_LAYER && !matrix && inst.border.y != 0 {
            fnvMixFloat4(&h, SIMD4<Float>(inst.border.x, inst.border.y, inst.border.z - origin.x, inst.border.w - origin.y))
        } else {
            fnvMixFloat4(&h, local.border)
        }
        fnvMixFloat4(&h, inst.params)
        if kind == KIND_TRIANGLE {
            fnvMixFloat4(&h, SIMD4<Float>(inst.uv.x - origin.x, inst.uv.y - origin.y, inst.uv.z, inst.uv.w))
        } else {
            fnvMixFloat4(&h, local.uv)
        }
        if kind == KIND_IMAGE {
            // Wrapped draws use border for screen-space tile geometry.
            let bounds = inst.params.w < 2 && inst.border != .zero ? inst.border : inst.uv
            fnvMix(&h, imageVersion(ImageAtlasRegion(page: Int(inst.params.x), edges: bounds)))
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

func intersectClipRects(_ a: SIMD4<Float>, _ b: SIMD4<Float>) -> SIMD4<Float> {
    RuntimeRect.intersect(a, b)
}

@inline(__always)
func fadeMagnitude(_ width: Float) -> Float {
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
        onGridQuantized(v, rigid: c, shift: floor(c + 0.5))
    }

    @inline(__always)
    static func onGridQuantized(_ v: Float, rigid c: Float, shift: Float) -> Float {
        floor(((v - c) * 64).rounded() / 64 + 0.5) + shift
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
        translatedInlineImageRect(at: at, glide: .zero, drawn: drawn, size: size, resting: resting)
    }

    /// A rigid translation preserves image scale. Snap the resting origin
    /// first, then add the same subpixel translation used for the glyphs.
    static func translatedInlineImageRect(
        at: SIMD2<Float>, glide: SIMD2<Float>, drawn: SIMD2<Float>, size: SIMD2<Float>, resting: Bool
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
            return SIMD4<Float>(onGridQuantized(x - glide.x, rigid: 0) + glide.x,
                                onGridQuantized(y - glide.y, rigid: 0) + glide.y, dw, dh)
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

func insideRounded(_ rect: SIMD4<Float>, mask: SIMD4<Float>, radii: SIMD4<Float>) -> Bool {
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
            if hypotf(e - dx, e - dy) > e - aa {
                return false
            }
        }
    }
    return true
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
    /// During a section handoff the outgoing header bottom is a hard
    /// occlusion boundary. A contiguous box ending there has no visible ink.
    var pushedHeader = false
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
    effectiveRotate: Float,
    hasOwnTurn: Bool,
    tileViewport: SIMD4<Float>?,
    atlasMisses: UInt64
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
    var skipRaster = false
    let rotated: Bool
    // Single-child chains can omit paint-branch records and still add logical hit scopes.
    var hitDepth: Int
    /// Composed `El.brightness` multiplier of the ancestors (`InhCold::brightness`).
    var brightness: Float = 1
    var colorMatrix: InheritedColorMatrix? = nil
}

private struct ScrollFadeLayerScope {
    let viewport, start, surface, firstFooter, draw: Int
}

private struct StickyFadeScope {
    let draw, start: Int
    let mask: UInt8
}

private struct PaintBranch {
    let context: PaintContext
    let childEnd: Int
    var nextChild: Int
    let hasFooter: Bool
    var retainedRoot = false
    var scrollLayer: ScrollFadeLayerScope?
    var stickyFade: StickyFadeScope?
    let savedMark: UInt32
    var dynamic: Bool
}

/// A composited layer can reset the renderer's clip and opacity for its inner draws.
/// Pointer geometry keeps the logical clip, turn, and opacity through that layer.
internal struct RenderHitScope {
    var presenceScale: Float = 1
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
    var layerTransform: RenderLayerTransform?
    var outerTurnClip: SIMD4<Float>
    /// The subtree brightness a raised child inherits (`InhCold::brightness`).
    var brightness: Float = 1
    var colorMatrix: InheritedColorMatrix? = nil
}

// MARK: - `Runtime.renderFrame(at:)` (Upstream `paint/build.rs` Parity)

extension Runtime {
    /// Evaluates view + layout + motion and builds an upstream-parity 128-byte `RenderFrame` (`render::Instance` + `Clip` + `Effect` + `SystemMaterial`).
    @discardableResult
    public func renderFrame(at now: Double) -> RenderFrame {
        renderFrame(at: now, gpuSubtrees: false)
    }

    internal func renderFrame(at now: Double, gpuSubtrees: Bool) -> RenderFrame {
        let now = loopCheck?.prediction?.wall ?? now
        // Capture answers from the last frame run first; this frame then answers new requests
        // (`Tx.captureFrame` / `Tx.captureSubtree`, `a06ef8f49`, `ed5a47449`).
        deliverCaptureAnswers(at: now)
        let built = withRenderFrame(at: now) { settled, frameOut, time in
            if RasterCheck.enabled && !isAnimating {
                return freshRasterCheck(settled, frameOut: frameOut, at: time).frame
            }
            return settled
        }
        loopCheck?.referenceFrame = built
        loopCheck?.painted(built)
        fulfillCaptures(after: built, gpuSubtrees: gpuSubtrees)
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
        let fresh = retryRigidPaint {
            buildRenderFrame(frameOut: frameOut, now: time, freshRaster: true)
        }
        return (fresh, RasterCheck.compare(settled, fresh, at: time))
    }

    /// Reconcile a publication during a drawable wait at the original
    /// sample time. The host still submits one frame and polls exactly once.
    /// A native material transition changes the pixels under a fixed
    /// layout. Repaint that layout at the same animation sample without
    /// polling, running timers or dispatching another view commit.
    internal func repaintWindowMaterials() -> RenderFrame? {
        guard let output = lastFrameOutput else { return nil }
        abortRetainedHostDraw()
        retainedFrameReady = false
        residentCacheTracker.replaceAll(with: [:])
        enterWindowTurn()
        defer { leaveWindowTurn() }
        return RuntimeIdScope.$current.withValue(runtimeId) {
            Theme.withBlend(srgbBlend) {
                buildRenderFrame(frameOut: output, now: lastScaledAnimNow,
                                 publishHitGeometry: true, fromMountedScene: true)
            }
        }
    }

    internal func latchPostAcquireLive() -> RenderFrame? {
        guard livePending else { return nil }
        let committed = frameHadCommitted
        let moving = isAnimating
        let sources = animSources
        let refreshed = withRenderFrame(at: currentTime, postAcquireLive: true) { frame, _, _ in frame }
        frameHadCommitted = frameHadCommitted || committed
        isAnimating = isAnimating || moving
        animSources |= sources
        return refreshed
    }

    private func withRenderFrame<T>(at now: Double, postAcquireLive: Bool = false,
                                    finish: (RenderFrame, FrameOutput, Double) -> T) -> T {
        let lifecycle = postAcquireLive ? nil : headlessLifecycle
        lifecycle?.beforeFrame(self, now: now)
        defer { lifecycle?.afterFrame(self, now: now) }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        return RuntimeIdScope.$current.withValue(runtimeId) {
            Theme.withBlend(srgbBlend) {
                if !postAcquireLive {
                    lastWasSettled = pendingSettledBeforeInput
                    pendingSettledBeforeInput = false
                } else {
                    frameHadCommitted = false
                }
                let timer = postAcquireLive ? nil : beginMeasuredFrame(at: now)
                let interactionStart = postAcquireLive ? nil : interactionFrameBegins()
                let alreadyPolled = timer?.alreadyPolled ?? true
                let split = postAcquireLive ? nil : prepareAnimationStep(at: now)
                var (frameOut, animNow) = stepToFrameOutputScaled(
                    at: now, splitStep: split, skipFramePoll: alreadyPolled, postAcquireLive: postAcquireLive)
                func paint() -> RenderFrame {
                    if !postAcquireLive, let result = tryIdlePaint(frameOut) { return result }
                    if retainedFrameReady {
                        retainedFrameReady = false
                        if !frameHadCommitted, !hasPendingCommit, let retainedFrame { return retainedFrame }
                    }
                    let result = measureRuntimePhase(.paint) {
                        buildRenderFrame(frameOut: frameOut, now: animNow, publishHitGeometry: true, fromMountedScene: true)
                    }
                    rememberIdlePaint(result)
                    return result
                }
                var rf = paint()
                for _ in 0..<3 {
                    if !followKeeps(frameOut: &frameOut, at: animNow) { break }
                    rf = retryRigidPaint { paint() }
                }
                landUnseenEntrances(on: &scene)
                endUnseenExits(on: &scene)
                kitHooks.unseenPresence.recordPostBuildFilterSeen(nodes: flatNodes)
                frameMovedScrollPaths.removeAll(keepingCapacity: true)
                frameLandingHoldIds.removeAll(keepingCapacity: true)
                finishKeeps(cut: false)
                // Capturing the new view can start a presenter spring after
                // the ordinary motion step. Keep the host awake from its
                // first sample and drop the source as soon as it settles.
                if presentBridge != nil || animSources & AnimSource.retainedPresent != 0 {
                    if retainedPresentAnimating && cxSettings.viewTimeScale > 0 {
                        animSources |= AnimSource.retainedPresent
                        isAnimating = true
                    } else {
                        animSources &= ~AnimSource.retainedPresent
                    }
                }
                if (hasMovingScaleSettle || pixelSnapGlides.isEasing) && cxSettings.viewTimeScale > 0.0 {
                    isAnimating = true
                    animSources |= AnimSource.scaleSettle
                } else if !hasMovingScaleSettle && !pixelSnapGlides.isEasing {
                    animSources &= ~AnimSource.scaleSettle
                    if animSources == 0 {
                        isAnimating = false
                    }
                }
                // The first paint of the new interval happened while the
                // viewport was still marked as moving. Store the settled
                // stamp before finishPostFrameHooks queues its reports.
                if !postAcquireLive, idlePaint.stamp == nil, awaitingThresholdArm {
                    rememberIdlePaint(rf)
                }
                let result = finish(rf, frameOut, animNow)
                if postAcquireLive {
                    noteAtlasMissRecovery()
                    finishRevealMotion(at: now)
                } else {
                    finishPostFrameHooks(at: now)
                    if rewindRecorder != nil { captureRewindFrame(at: now) }
                    if let timer {
                        endMeasuredFrame(at: now, viewCommitsAtStart: timer.viewCommits,
                                         drawn: makeIdleDrawnSnapshot(rf))
                    }
                }
                if let interactionStart { interactionBuilt(shapedSince: interactionStart) }
                return result
            }
        }
    }

    internal func buildRenderFrame(frameOut: FrameOutput, now: Double, publishHitGeometry: Bool = false,
                                   freshRaster: Bool = false, fromMountedScene: Bool = false,
                                   paintingPreview: Bool = false, referenceProjection: Bool = false,
                                   isolatedTarget: IsolatedPaintTarget? = nil) -> RenderFrame {
        if publishHitGeometry { idlePaint.invalidate() }
        if !paintingPreview { syncTextDisplayContext() }
        let displayCtx = textSystem.displayContext
        cyclePaint.begin(generation: viewCommitCount)
        beginDotCyclePaint(publish: publishHitGeometry, freshRaster: freshRaster)
        paintElementShaders.removeAll(keepingCapacity: true)
        paintLayerFilters = FrameFilters()
        paintShaderClocksActive = false
        if publishHitGeometry {
            kitHooks.unseenPresence.beginFrame()
            nativeViewState?.radii.removeAll(keepingCapacity: true)
        }
        activePaintedLoopWake = nil
        activePaintedLoopsAnimating = false
        beginAnimatedIconFrame()
        if paintingPreview {
            beginPreviewPixels()
        } else {
            beginPixelPaint()
            strokeMeshCache.beginFrame()
            beginPaintGlyphFrame(pinnedMask: presentBridge?.pinnedGlyphPages ?? 0)
            if publishHitGeometry && !freshRaster { textSystem.glyphCache.beginFrame() }
            textSystem.beginOutlineFrame()
        }
        defer {
            if !paintingPreview {
                strokeMeshCache.endFrame()
                finishPixelPaint()
            }
        }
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

        func directOutlineMode(_ requested: FontSmoothing, node: NodeId, moving: Bool, gradient: Bool = false)
            -> (mode: FontSmoothing?, lcdLayout: DisplaySubpixelLayout, lcdFilter: LcdFilterMode, lcdMask: Bool) {
            let mode = requested == .systemDefault ? textSystem.smoothing : requested
            guard !gradient, mode.isOutlineMode, textSystem.outlineRendererSupport != nil else { return (nil, .none, .box3, false) }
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
        let mismatchesBeforePaint = paintKeepMismatches
        if publishHitGeometry {
            paintCount &+= 1
            paintKeepLastKept = 0
            paintKeepLastMisses = 0
            beginCaretBlinkPaintPass()
        }
        defer {
            if publishHitGeometry {
                endCaretBlinkPaintPass()
            }
        }
        let commitGen = UInt64(viewCommitCount)
        let commands: NativePaintCommands?
        if publishHitGeometry && !freshRaster && !paintingPreview {
            if paintCommands == nil { paintCommands = NativePaintCommands() }
            commands = paintCommands
            commands?.begin(commit: viewCommitCount, serial: cyclePaint.serial)
        } else { commands = nil }
        // A new commit can rebuild an identical label. Only consult the
        // immediately preceding tree, then check the actual glyphs and atlas.
        let updatesLabels = !freshRaster && !paintingPreview && isolatedTarget == nil
        let retainDraws = updatesLabels && allowsRetainedDraws
        var retainingPass = retainDraws
        let sameLabelCommit = labelDrawCommit == viewCommitCount
        let adjacentLabelCommit = labelDrawCommit &+ 1 == viewCommitCount
        if updatesLabels {
            labelDrawCommit = viewCommitCount
            paragraphDraws?.beginFrame()
        }
        var nextLabelDraws: [NodeId: RetainedLabelDraws] = [:]
        var labelBudget = RetainedLabelDraws.Budget()
        textFx.beginFrame()
        if updatesLabels {
            swap(&nextLabelDraws, &spareLabelDraws)
            nextLabelDraws.removeAll(keepingCapacity: true)
            if nextLabelDraws.capacity < labelDraws.count { nextLabelDraws.reserveCapacity(labelDraws.count) }
        }

        let scale = isolatedTarget?.scale ?? max(pixelScale, 0.5)
        let isolatedRoot = isolatedTarget?.root ?? .identity
        let (widthPx, heightPx) = OffscreenGPURenderer.clampedDimsPx(
            viewport, scale: scale, maxDimension: offscreenExtentLimit ?? Int.max
        )

        pixelSnapGlides.beginFrame(t: now, size: SIMD2<Float>(Float(widthPx), Float(heightPx)))
        startRigidPaint()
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

        // A lifted header still owns its clip after the keep request drains.
        let hasHolds = !scrollRequestsState.keeps.isEmpty || !foldHeaders.isEmpty
        let topology = prepareNativePaintTopology(frameOut, byID: presentedById, holds: hasHolds,
                                                  fromMountedScene: fromMountedScene && exitingIds.isEmpty)
        let presentedSlots = fromMountedScene && exitingIds.isEmpty ? topology.presentedIndexBySlot : []
        let hasSticky = topology.hasSticky
        stickySnap.begin(tracking: hasSticky || hasHolds)
        let anchorOrder = anchorPaintOrder
        let hasRaised = topology.hasRaised || !anchorOrder.lifted.isEmpty || !activeFlightIds.isEmpty
        func liftedMatch(_ node: borrowing FlatNode) -> Bool {
            activeFlightIds.contains(node.nodeId) && (launchedFlightIds.contains(node.nodeId) ||
                (node.el.flightId != nil && node.el._cold?.matchedInPlace != true))
        }
        let hasAnimatedTracks = paintStore.activeLen != 0
        let forceFocusRings = cxSettings.viewDefaults.forceFocusRings
        let canPaintFocusRing = focusedPath != nil || forceFocusRings
        let mountedCount = flatNodes.count
        let exitNodesSnapshot = topology.exits
        func renderNode(_ slot: Int) -> FlatNode { slot >= 0 ? flatNodes[slot] : exitNodesSnapshot[~slot] }
        let renderNodes = topology.order.lazy.map(renderNode)
        // Sticky bounds use the committed ancestors visited so far, before their sticky translation.
        var beforeSticky = [MotionRect?](repeating: nil, count: hasSticky ? mountedCount : 0)
        // Headers sort after the rows they protect. Only the header keeps the
        // original parent clip, including during a section push-off.
        var stickyHeaderClips = [Int: RenderClipState]()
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
        var flightDestinations: [NodeId: (clip: MotionRect, fade: SIMD4<UInt32>)] = [:]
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
            return carriedScroll(for: node.pointee, scale: { newPresentedScales[$0] }, cache: &carriedScrollCache,
                                 live: isolatedTarget == nil && !paintingPreview && !freshRaster) { newHitGeometries[$0]?.turn }
        }
        var drawnOverrides: [String: MotionRect] = [:]
        // Raster-only walks omit hit scopes but still need rotated ancestors for drawn bounds.
        var rasterTurns: [Int: Turn] = [:]
        var newRectSpringingById: [NodeId: Bool] = [:]
        let selectableRanges = paintedSelectionRanges()
        var instances: [RenderInstance] = []
        var selectionRects = SelectionRectIndices()
        let completeCapture = isolatedTarget != nil || requiresCompleteCaptureFrame
        var elidedLayers: [(index: Int, node: UInt64, signature: UInt64)] = []
        var marks: [UInt32] = []
        let publishesRetained = publishHitGeometry && !freshRaster
        let cpuOwners = publishesRetained ? beginCpuPaint() : nil
        let shapeMode: PassiveShapeMode = publishesRetained ? passiveShapeMode : .peek
        let shapePaint = publishesRetained ? beginVersionedShapeFrame() : nil
        if publishesRetained && presentBridge != nil { beginRetainedPaint(instances: &instances, marks: &marks) }
        if publishHitGeometry {
            // Small changes in glyph or shape count should fit without growing both buffers.
            PaintKeep.reserveTwin(&instances, live: lastPaintInstanceCount)
            PaintKeep.reserveTwin(&marks, live: lastPaintInstanceCount)
        }
        var newSurfaces: [SurfaceDraw] = []
        var surfaceVideo = SurfaceVideoPaint()
        var currentInheritedMark: UInt32 = 0
        var materials: [MaterialDraw] = []
        var materialFallbacks = Set<UInt64>()
        var backdropBlurCount = 0

        // Publish normalized glyph pages and image texel edges in the renderer's origin/size ABI.
        var glyphFixups: [GlyphUVFixup] = []
        if publishHitGeometry { swap(&glyphFixups, &paintGlyphFixups) }
        // Zero denotes a padded icon. Positive values are the vertical phase of a native text mask.
        var motionGlyphMasks: [SIMD3<Float>: Float] = [:]
        var motionGlyphCrops: [Int: SIMD2<Float>] = [:]
        var glideProbe = GlyphAtlas.GlideProbe()
        if motionRasterGlyphs != nil { motionPixelProbes.removeAll(keepingCapacity: true) }
        var imageFixups: [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)] = []

        var retainedLayerDepth = 0
        func retainedCursor() -> RetainedPaintCursor {
            RetainedPaintCursor(instance: instances.count, surface: newSurfaces.count, hit: newElements.count,
                                material: materials.count, shader: paintElementShaders.count,
                                mask: paintLayerFilters.layerMasks.count + paintLayerFilters.layerDropShadows.count)
        }

        func closeStickyFade(_ scope: StickyFadeScope) {
            guard scope.start < instances.count else { return }
            paintLayerFilters.layerScrollFadeBlurs[scope.draw].exemptRanges.append(
                .init(start: UInt32(scope.start), end: UInt32(instances.count), edgeMask: scope.mask))
        }

        func closeScrollFade(_ layer: ScrollFadeLayerScope) {
            if !paintLayerFilters.layerScrollFadeBlurs[layer.draw].exemptRanges.isEmpty {
                paintLayerFilters.layerScrollFadeBlurs[layer.draw].finishStickyRanges()
                instances[layer.start].uv = packU64ToFloat4(paintLayerFilters.layerScrollFadeBlurs[layer.draw].stateHash)
            }
            closeLayer(start: layer.start, surfaceStart: layer.surface)
        }

        func closeLayer(start: Int, surfaceStart: Int) {
            if publishesRetained, presentBridge?.drainedAfter(start) == true {
                // A single draw inside an extracted subtree is not the
                // ancestor's only draw once the sampled group is spliced.
                instances.append(.endLayer())
                marks.append(marks.indices.contains(start) ? marks[start] : 0)
                return
            }
            let count = instances.count
            let primitives = count - start - 1
            if (2...8).contains(primitives), instances[start].fill.w == 1,
               cyclePaint.movesLayerContents(after: start)
                || commands?.scrolls.contains(where: { $0.start > start || $0.end > start }) == true
                || (publishesRetained && (retainedPaint?.pending.last?.instEnd ?? 0) > start) {
                // Preserve moving and retained spans whose geometry can change
                // before the next proof that all children are disjoint.
                instances.append(.endLayer())
                if marks.indices.contains(start) { marks.append(marks[start]) }
                return
            }
            let layerOpacity = instances[start].fill.w
            foldEndLayer(instances: &instances, surfaces: &newSurfaces, marks: &marks,
                         start: start, surfaceStart: surfaceStart)
            guard instances.count < count else { return }
            shapePaint?.discardFoldedLayer(start: start)
            guard primitives > 0 else {
                selectionRects.truncate(at: instances.count)
                cpuOwners?.truncate(at: instances.count)
                return
            }
            selectionRects.shift(from: start + 1, by: -1)
            cpuOwners?.layerFolded(at: start, primitives: primitives)
            commands?.layerFolded(at: start)
            // Every surviving child loses the scope header, including
            // glyphs awaiting normalization against the final atlas height.
            for i in glyphFixups.indices.reversed() {
                guard glyphFixups[i].index > start else { break }
                glyphFixups[i].index -= 1
            }
            for i in imageFixups.indices.reversed() {
                guard imageFixups[i].index > start else { break }
                imageFixups[i].index -= 1
            }
            cyclePaint.layerFolded(start: start, opacity: layerOpacity, primitives: primitives)
            for i in dotPaint.slots.indices.reversed() {
                guard dotPaint.slots[i].first > start else { break }
                dotPaint.slots[i].first -= 1
                dotPaint.slots[i].opacity *= layerOpacity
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
        var loopSamples: [NodeId: (sample: LoopSampleResult, baseOpacity: Float)] = [:]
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
            let loopOp = loop?.opacity ?? 1.0
            let groupFactor = resolveGroupOpacityFactor(
                nodeId: nid, group: el.pointee.groupOpacity, nodePath: n.pointee.path,
                inheritedGroupFrac: scope.group, sampledRest: paintScene.get(nid, Props.GROUP_REST)
            )
            let baseOpacity = (liveOp ?? presentedById[nid]?.opacity ?? el.pointee.opacity) * groupFactor
            // The loop can sample zero and still need its next tick. A hidden
            // hover group, on the other hand, suppresses the entire cycle.
            if let loop { loopSamples[nid] = (loop, baseOpacity) }
            let ownOp = (baseOpacity * loopOp).clamped(to: 0...1)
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

            let isGroupScope = el.pointee.opensHoverScope
            return (effInert, isGroupScope ? ownHoverFrac : scope.group, ownPress)
        }
        let hasGroupFades = !elSliceRenderState.groupFadeIds.isEmpty
        let hasGroupOpacity = topology.hasGroupOpacity || hasGroupFades
        // A cache samples all its descendants before walking them. Its opacity
        // contributions can depend on a hover group outside the cached subtree.
        let samplesGroups = hasGroupOpacity && (hasRaised || !elSliceRenderState.nodeCaches.isEmpty ||
            renderNodes.contains { $0.el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true })
        let needsInteractionPrepass = samplesGroups || (topology.hasPressColor && (canPress || hasLiveTracks))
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
            paintMasks.dissolve.reset(count: topology.order.count)
            for index in topology.dissolveIndices {
                let parent = renderNode(topology.order[index])
                for slot in topology.children(of: parent) {
                    let child = renderNode(slot)
                    guard !child.el.isRaised && anchorOrder.lifted[child.nodeId] == nil else { continue }
                    let opacity = nodeOwnOpacityById[child.nodeId] ?? child.el.opacity
                    if opacity > 0.001 && opacity < 1 {
                        paintMasks.dissolve[index] = true
                        dissolveParentIds.insert(parent.nodeId)
                        break
                    }
                }
            }
        } else {
            paintMasks.dissolve.reset()
        }

        let hasPresenceFlights = !activeFlightIds.isEmpty || !launchedFlightIds.isEmpty || !unclippedMatchedFlightIds.isEmpty
        let initialClipPt = MotionRect(left: 0, top: 0, right: viewport.x, bottom: viewport.y)
        let rootClip = RenderClipState(rectPt: initialClipPt, clipPx: NO_CLIP, fade: .zero)
        let materialMode = MaterialMode.launchMode
        let useNativeMaterials = nativeMaterials && materialMode != .fallback
        let reducedTransparency = cxSettings.systemReducedTransparency
        let systemInvert = invertColors()
        var frameFadeStops: SIMD2<Float> = .zero
        // A newly mounted viewport may still be fully transparent. Its
        // curve owns the frame even when the raised flight is the only
        // visible consumer. Consult the mounted tree before walking
        // departing/raised nodes, in tree order rather than paint order.
        if hasPresenceFlights {
            var first = Int.max
            for path in scrollViewportSizes.keys {
                guard let i = nodeByPath[path], i < first, i < flatNodes.count,
                      !flatNodes[i].el.layout.scrollAxes.isEmpty else { continue }
                let scroll = flatNodes[i].el
                let style = scroll.scrollFadeStyle
                guard let stops = style.stops ?? style.edge(width: scroll.scrollEdgeFadeWidth, end: true).0.stops,
                      !stops.isEmpty else { continue }
                frameFadeStops = packFadeStops(stops)
                first = i
            }
        }
        var savedNodeStates: [NodeId: SavedRaisedNodeState] = [:]
        var collectedRaisedNodes: [(slot: Int, offset: Int, parentScope: RenderHitScope?, flight: RenderClipState?)] = []
        var raisedRanges: [(offset: Int, indices: Range<Int>)] = []
        var nestedRaises = false
        var uploadPrefixLimit = Int.max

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
            if let (svg, _) = el.pointee.iconPayload,
               iconLiveForCache(svg, nodeId: nid, at: scaledAnimNow) { return true }
            if let shaped = nodeTextLayouts[nid]?.box.shaped {
                for chip in shaped.pillChips {
                    if let svg = chip.icon,
                       iconLiveForCache(svg, nodeId: nid, inline: chip.playback, at: scaledAnimNow) {
                        return true
                    }
                }
                for inline in shaped.inlineIcons {
                    if let svg = inline.icon,
                       iconLiveForCache(svg, nodeId: nid, inline: InlineIconPlayback(inline.pill), at: scaledAnimNow) {
                        return true
                    }
                }
            } else {
                for chip in el.pointee.pillChips {
                    if let svg = chip.icon?.svg,
                       iconLiveForCache(svg, nodeId: nid, inline: InlineIconPlayback(chip), at: scaledAnimNow) {
                        return true
                    }
                }
            }
            return false
        }

        var tracksMaterials = useNativeMaterials || tracksWindowsMaterials
        #if os(Linux)
        tracksMaterials = tracksMaterials || windowEffects.wayland.materialsEnabled
        #endif

        let mayPatchScroll = commands != nil && animSources & AnimSource.scroll != 0 && !hasHolds && !hasPresenceFlights &&
            activeTextFlights.isEmpty && exitNodesSnapshot.isEmpty && launchScrollById.isEmpty
        let mayPatchOpacity = commands != nil && !hasRaised && !hasHolds && !hasPresenceFlights &&
            activeTextFlights.isEmpty && exitNodesSnapshot.isEmpty &&
            layoutObservers.drawn.isEmpty && layoutObservers.drawnRect.isEmpty && layoutObservers.visible.isEmpty &&
            (paintStore.activeLen > 0 || paintLiveStore.activeLen > 0 || liveLane.dirty)
        var cacheEnvironment: UInt64?
        @inline(never)
        func layerInputs(_ node: FlatNode) -> CacheLayerInputs {
            if cacheEnvironment == nil { cacheEnvironment = cacheEnvironmentHash() }
            var inputs = CacheLayerInputs(hash: cacheEnvironment ?? 0)
            inputs.live = subtreeContains(node) { n in
                let id = n.nodeId
                if presentedById[id]?.isMoving == true || (paintStore.activeLen != 0 && paintStore.isNodeAnimating(id))
                    || loopRuntime.runs(id, at: paintStore.nodeTime(id), reducedMotion: reducedMotion) || exitingIds.contains(id)
                    || (!n.isHidden && n.el.dotCycleSpec.map { !$0.held(reducedMotion) && $0.hasAnimatedDots } == true)
                    || activeTextFlights.contains(where: {
                        $0.targetNodeId == id || FlightSelector.selects($0.state.sourceKey, path: n.path, key: n.key)
                    }) {
                    return true
                }
                return withUnsafePointer(to: n) { ptr in
                    n.element.withValuePointer { el in
                        if hasLiveAnimatedIconOnNode(ptr, el: el) { return true }
                        let descendant = id != node.nodeId
                        sampleCacheInputs(&inputs, node: n, el: el.pointee, descendant: descendant,
                            tracksMaterials: tracksMaterials, reducedTransparency: reducedTransparency,
                            selection: selectableRanges[n.path], marks: selectionState.marks(at: n.path))
                        if inputs.live { return true }
                        let bindings = el.pointee.liveBindings
                        if (!bindings.isEmpty && (descendant || bindings.contains { $0.target != .scale && $0.target != .offset }))
                            || el.pointee._cold?.shapeBuilder?.isVersioned == true {
                            inputs.checkContent = true
                        }
                        let hover = needsInteractionPrepass ? nodeHoverFracById[id] ?? 0
                            : resolveNodeHoverFrac(ptr, el: el, inert: n.effectiveInert)
                        let press = canPress && isNodePressedVisually(path: n.path, effectiveInert: n.effectiveInert)
                        let focused = focusedPath == n.path
                        let tracks = interactionPaint(n, hover: hover, pressed: press, focused: focused,
                            flatFocusWithin: el.pointee.focusWithinFlat && isFocusWithin(n.path))
                        if tracks.focused { inputs.include(id, .ownerFocus, 1) }
                        if let tint = nodePressById[id], let color = tint.color {
                            inputs.includeFloat(id, .pressTint, tint.frac)
                            inputs.includeFloat(id, .pressTint, color.r)
                            inputs.includeFloat(id, .pressTint, color.g)
                            inputs.includeFloat(id, .pressTint, color.b)
                            inputs.includeFloat(id, .pressTint, color.a)
                        }
                        if tracks.hover != 0 { inputs.includeFloat(id, .hover, tracks.hover) }
                        if tracks.press != 0 { inputs.includeFloat(id, .press, tracks.press) }
                        if tracks.group != 0 { inputs.includeFloat(id, .group, tracks.group) }
                        if focused && hoveredHighlightActive && el.pointee.focusHighlightColor != nil {
                            inputs.include(id, .highlight, 1)
                        }
                        if let opacity = nodeOwnOpacityById[id] { inputs.includeFloat(id, .opacity, opacity) }
                        if hasBrightnessTracks, let value = paintStore.get(id, brightnessProp) {
                            inputs.includeFloat(id, .brightness, value)
                        }
                        return false
                    }
                }
            }
            return inputs
        }

        func emitTextBackdropsAndPills(
            nodeId: NodeId,
            invertInline: Bool,
            shaped: ShapedText,
            textLeft: Float,
            textTop: Float,
            sc: Vec2,
            rasterScale: Float,
            localOpacity: Float,
            spanRadius: Float,
            backgroundRings: [Int: TextRing] = [:],
            defaultTextColor: Color,
            clipEdges: SIMD4<Float>,
            fade: SIMD4<UInt32>,
            rotated: Bool,
            reveal: InlineReveal? = nil,
            restingImage: Bool = false,
            imageGlide: SIMD2<Float> = .zero,
            cullY: (Float, Float)? = nil
        ) {
            for (index, (bgRect, bgColor)) in shaped.backgrounds.enumerated() {
                let c = premulSIMD4(bgColor, opacity: localOpacity, srgb: srgbBlend)
                let ring = backgroundRings[index]
                let border = ring.map { premulSIMD4($0.color, opacity: localOpacity, srgb: srgbBlend) } ?? .zero
                if c.w <= 0.0005 && border.w <= 0.0005 { continue }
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
                    border: border,
                    params: SIMD4<Float>((ring?.width ?? 0) * scale, KIND_RECT, 0, 1.0),
                    uv: .zero,
                    clip: clipEdges,
                    fade: fade
                ))
                marks.append(0)
            }
            for chip in shaped.pillChips {
                let alpha = localOpacity * (reveal?.alpha(chip.pillIndex) ?? 1)
                guard alpha > 0.0005 else { continue }
                let chipFill = premulSIMD4(
                    chip.background ?? Color(r: 0.22, g: 0.25, b: 0.32, a: 0.22),
                    opacity: alpha,
                    srgb: srgbBlend
                )
                let ringCol = chip.ring.map { premulSIMD4($0.color, opacity: alpha, srgb: srgbBlend) } ?? .zero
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
                    params: SIMD4<Float>(ringW, KIND_RECT, 0, ringW > 0 ? alpha : 1),
                    uv: .zero,
                    clip: clipEdges,
                    fade: fade
                ))
                marks.append(0)
                if let svg = chip.icon, let rect = chip.iconRect {
                    emitMask(svg, rect: rect, color: chip.iconColor ?? defaultTextColor, alpha: alpha, inline: chip.playback)
                }
            }
            let inlineFlag: UInt32 = invertInline ? IMAGE_FLAG_INVERT : 0
            for inline in shaped.inlineIcons {
                if let pixels = inline.pixelSource {
                    guard let image = placedInlinePixels(pixels, at: now, box: deviceRect(inline.rect),
                        clipEdges: clipEdges, resting: restingImage, rotated: rotated, glide: imageGlide) else { continue }
                    let rect = image.rect
                    let radius = min(inline.cornerRadius * min(sc.x, sc.y) * scale, min(rect.z, rect.w) * 0.5)
                    let region = image.region
                    imageFixups.append((instances.count, region.edges, image.size.x, image.size.y))
                    instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: radius),
                        fill: SIMD4(repeating: localOpacity),
                        params: SIMD4(Float(region.page), KIND_IMAGE, Float(image.flags | inlineFlag), 1),
                        uv: region.edges, clip: clipEdges, fade: fade))
                    marks.append(0)
                } else if let img = inline.image, img.width > 0, img.height > 0 {
                    let rawBox = deviceRect(inline.rect)
                    let box = PixelSnap.translatedInlineImageRect(
                        at: SIMD2<Float>(rawBox.x, rawBox.y), glide: imageGlide,
                        drawn: SIMD2<Float>(rawBox.z, rawBox.w),
                        size: SIMD2<Float>(Float(img.width), Float(img.height)),
                        resting: restingImage
                    )
                    let region = imagePacker.insert(img)
                    let uv = region.edges
                    let radius = min(inline.cornerRadius * min(sc.x, sc.y) * scale, min(box.z, box.w) / 2)
                    imageFixups.append((instances.count, uv, Float(img.width), Float(img.height)))
                    instances.append(RenderInstance(rect: box, radii: SIMD4(repeating: radius),
                        fill: SIMD4(repeating: localOpacity), params: SIMD4(Float(region.page), KIND_IMAGE, Float(inlineFlag), 1), uv: uv, clip: clipEdges, fade: fade))
                    marks.append(0)
                } else if let svg = inline.icon {
                    emitMask(svg, rect: inline.rect, color: inline.color ?? defaultTextColor,
                             alpha: localOpacity * (reveal?.alpha(inline.pillIndex) ?? 1),
                             inline: InlineIconPlayback(inline.pill))
                }
            }

            if !shaped.underlines.isEmpty || !shaped.strikethroughs.isEmpty {
                let placement = TextDecorationPlacement(
                    shaped: shaped, textOrigin: SIMD2(textLeft, textTop),
                    scale: SIMD2(sc.x, sc.y), pxScale: scale, roundedBaselines: [], glideOffPx: .zero)
                func emitLine(_ rect: SIMD4<Float>, _ color: Color) {
                    let ink = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                    guard ink.w > 0.0005 else { return }
                    if let (lo, hi) = cullY, rect.y + rect.w < lo || rect.y > hi { return }
                    instances.append(RenderInstance(rect: rect, radii: .zero, fill: ink,
                        params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: clipEdges, fade: fade))
                    marks.append(0)
                }
                for (i, underline) in shaped.underlines.enumerated() {
                    let color = shaped.underlineColors.indices.contains(i) ? shaped.underlineColors[i] : nil
                    let end = shaped.underlineLineEndsPt.indices.contains(i) ? shaped.underlineLineEndsPt[i] : nil
                    emitLine(placement.underline(underline, lineEndPt: end), color ?? defaultTextColor)
                }
                for strike in shaped.strikethroughs { emitLine(placement.line(strike), defaultTextColor) }
            }

            func deviceRect(_ rect: SIMD4<Float>) -> SIMD4<Float> {
                SIMD4((textLeft + rect.x * sc.x) * scale, (textTop + rect.y * sc.y) * scale,
                      rect.z * sc.x * scale, rect.w * sc.y * scale)
            }
            func emitMask(_ svg: SVGIcon, rect: SIMD4<Float>, color: Color, alpha: Float, inline: InlineIconPlayback?) {
                let side = min(rect.z, rect.w) * rasterScale * scale
                guard alpha > 0.0005, side.isFinite, side > 0 else { return }
                let pxSize = max(4, Int(min(8192, side).rounded()))
                let dstRect = deviceRect(rect)
                if let atlas = textSystem.inlineColorImage(svg, pixels: pxSize, color: color) {
                    let region = imagePacker.insert(atlas)
                    imageFixups.append((instances.count, region.edges, Float(atlas.width), Float(atlas.height)))
                    instances.append(RenderInstance(rect: dstRect, radii: .zero, fill: SIMD4(repeating: alpha),
                        params: SIMD4(Float(region.page), KIND_IMAGE, 0, 1), uv: region.edges, clip: clipEdges, fade: fade))
                    marks.append(0)
                    return
                }
                let tint = premulSIMD4(color, opacity: alpha, srgb: srgbBlend)
                if textSystem.iconKind(svg) == .animatedMono,
                   let anim = sampleAnimatedIcon(
                       svg,
                       nodeId: nodeId, inline: inline,
                       pixelSize: pxSize,
                       drawnSize: nil,
                       origin: SIMD2<Float>(dstRect.x, dstRect.y),
                       mirrored: false,
                       color: color,
                       opacity: alpha,
                       at: now
                   ) {
                    appendIcon(
                        anim.entry,
                        rect: dstRect,
                        ink: tint,
                        clip: clipEdges,
                        fade: fade,
                        rotated: rotated,
                        animatedRecord: anim.state == .finished ? nil : (nodeId, svg, pxSize, nil, false),
                        inline: inline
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
                        inline: InlineIconPlayback? = nil,
                        rotationRecord: (node: NodeId, element: Int, path: String, baseTurn: Float)? = nil) {
            guard entry.uv != .zero else { return }
            let pixels = SIMD2(max(1, Float(entry.pixelSize.x)), max(1, Float(entry.pixelSize.y)))
            let near: (Float) -> Bool = { abs($0 - $0.rounded()) < 1.0 / 512 }
            let aligned = !rotated && !forceFiltered && turn == 0 && near(rect.x) && near(rect.y)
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
                    icon: rec.icon, inline: inline,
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
                    let sampledLayoutCode = displayCtx.maskLayoutCode(lcdLayout)
                    glyphFixups.append((instances.count, sample.uv, rect.z, rect.w, sample.page, forceScaled))
                    instances.append(RenderInstance(rect: rect, radii: SIMD4(sampledLayoutCode, 0, 0, 0), fill: ink,
                        params: SIMD4(0, KIND_GLYPH, 0, textSystem.coverageExponent(ink, mode: outlineMode, srgbBlend: srgbBlend)),
                        uv: sample.uv, clip: clip, fade: fade))
                    marks.append(0)
                    usedLCD = true
                    return
                }
                let directLayout = displayCtx.directOutlineLayout(lcdLayout)
                if group.generation == outlineGeneration, group.appendInstances(into: &instances, marks: &marks, rect: rect, ink: ink,
                                     gamma: textSystem.coverageExponent(ink, mode: outlineMode, srgbBlend: srgbBlend),
                                     subpixelLayout: directLayout, lcdFilter: lcdFilter, clip: clip, fade: fade) {
                    usedOutlines = true
                    usedLCD = usedLCD || directLayout.isSubpixel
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
                    lcd = displayCtx.maskLayoutCode(ctLayout)
                } else {
                    sample = textSystem.glyphMask(for: glyph, premultipliedInk: ink, encoded: srgbBlend, mode: styleMode ?? outlineMode)
                }
                uv = sample.uv
                gamma = sample.gamma
                if motionRasterGlyphs != nil, glyph.maskShiftY > 0 {
                    motionGlyphMasks[SIMD3(uv.x, uv.y, Float(sample.page))] = glyph.maskShiftY
                    let crop = textSystem.glyphAtlas.motionCrop(glyph, probe: &glideProbe)
                    if crop != .zero { motionGlyphCrops[index] = crop }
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
            selectionRects.shift(from: start, by: n)
            instances.insert(contentsOf: draws.map(\.instance), at: start)
            marks.insert(contentsOf: repeatElement(0, count: n), at: min(start, marks.count))
        }

        #if DEBUG
        // Leave the unoptimized geometry stack frame before invoking the font rasterizer.
        var pendingTextPaint: (() -> Void)?
        #endif

        // Publish resting geometry without running the material painter for clipped boxes
        // and plain fills. Their children still paint with inherited snapping.
        let canProjectGeometry = publishHitGeometry && isolatedTarget?.cropBounds == nil && !hasRaised && !hasHolds && !hasPresenceFlights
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
                rectOf: { $0.nodeId == id ? constraint : beforeSticky[$0.index] ?? $0.targetRect }, recordPin: true).shift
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
                  p.scale == Vec2(1, 1), p.rotate == 0, p.rotateY == 0, p.rotateX == 0, p.blur == 0, p.opacity == 1,
                  !elPtr.pointee.requiresExtendedPaint,
                  p.revealClip == nil, p.mask.isNone else { return false }
            if hasSticky, let parent = nodePtr.pointee.parentIndex,
               nodePtr.pointee.index == parent + 1, flatNodes[parent].el.stickyConfig?.fade != nil {
                return false
            }
            // Rigid self containment and paint-only offset snapping resolve in the full header.
            guard !context.snap.carriesRigidSnap, !elPtr.pointee.paintContainsSelf,
                  (paintStore.get(id, Props.OFFSET) ?? .zero) == .zero else { return false }
            let base = p.rect.offsetBy(Vec2(context.transform.dx, context.transform.dy))
            var rect = base.offsetBy(context.stickyShift)
            let clip = context.clip.clipPx
            let plainBox = nodePtr.pointee.paintTraits.contains(.plainBox)
            let clipMisses = !(clip.z > clip.x && clip.w > clip.y) || clip.z < -1 || clip.w < -1
                || clip.x > Float(widthPx) + 1 || clip.y > Float(heightPx) + 1
            let paintsBox = plainBox && (!isLeaf || (!clipMisses
                && rect.bottom * scale >= max(0, clip.y) - 2 && rect.top * scale <= min(Float(heightPx), clip.w) + 2))
            // Reuse the last empty text span and its snapped edges. The
            // ordinary projection guards above rule out changes to ink
            // without a commit. The active scroll band must still match.
            let band = SIMD2(max(0, clip.y), min(Float(heightPx), clip.w))
            let labelKeep = !plainBox && isLeaf && !nodePtr.pointee.isSticky && retainingPass
                ? commands?.boxes : nil
            let keptLabel = labelKeep?.keptLabel(id, bounds: rect, span: band, scale: scale)
            let copyEdges = verifyPaintKeep ? nil : keptLabel
            if !plainBox && copyEdges == nil {
                // Match TextRasterWindow.expanded, allowing padding in either direction.
                // Visible leaves retain their own pixel-snap glide bookkeeping.
                let margin = 2 * max(0, elPtr.pointee.textStyle.size, elPtr.pointee.textStyle.lineHeight ?? 0) + abs(elPtr.pointee.layout.padding.top) + 3 / scale
                guard rect.bottom + margin < band.x / scale || rect.top - margin > band.y / scale else {
                    #if DEBUG
                    if keptLabel != nil { paintKeepMismatch(id, "clipped text") }
                    #endif
                    return false
                }
            }
            if let fp = focusedPath, nodePtr.pointee.path == fp || elPtr.pointee.drawsCustomFocusRing {
                return false
            }
            guard elSliceRenderState.scaleSettles[id] == nil, !elSliceRenderState.groupFadeIds.contains(id),
                  !isActiveVirtualPath(nodePtr.pointee.path),
                  !dissolveParentIds.contains(id), !flightTargets.contains(id), !flightSources.contains(id)
            else { return false }
            let inert = context.inert || nodePtr.pointee.effectiveInert || elPtr.pointee.isInert
            guard !matchesAuthoredKey(hoveredKey, nodePtr.pointee.key),
                  resolveNodeHoverFrac(nodePtr, el: elPtr, inert: inert) == 0 else { return false }
            let parentScope = context.element != nil ? hitScopesByDepth[depth - 1] : RenderHitScope()
            guard parentScope.turn == nil, !parentScope.exiting else { return false }
            // Distant leaves need no downstream snap state. Composite and faded boxes retain
            // their layer setup, including scopes which might paint a visible child.
            var childClip = context.clip
            if nodePtr.pointee.isSticky,
               let edge = resolvedHorizontalSticky(of: nodePtr.pointee, in: flatNodes) {
                let slot = edge.fadeSlot
                childClip.fadeWidth[slot] = childClip.withoutScrollWidth[slot]
                childClip.fadeOrigin[slot] = childClip.withoutScrollOrigin[slot]
                childClip.fade = packFade(width: childClip.fadeWidth, origin: childClip.fadeOrigin, clip: clip)
            }
            let preEdges = copyEdges ?? PixelSnap.edgesPx(rect, scale: scale)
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
                // First remove any corners outside the surviving rectangle.
                if childClip.roundedMask != nil {
                    RoundedClipGeometry.trim(&childClip.roundedMask, clip: &childClip.clipPx, narrow: true)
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
            let nodeSticky = StickyMath.own(stickyShift, parent: context.stickyShift)
            if nodeSticky != .zero { stuckShiftsByPath[nodePath] = nodeSticky }
            newPresentedRects.record(rect, at: nodeIndex, path: nodePath)
            newPresentedScales.record(at: nodeIndex, path: nodePath, id: id, scale: Vec2(1, 1), motion: .still)
            if let parent = p.parent, !newRectSpringingById.isEmpty, newRectSpringingById[parent] == true {
                newRectSpringingById[id] = true
            }
            if hasGroupOpacity && (elPtr.pointee.opensHoverScope) { context.groupHover = 0 }
            let order = newElements.count
            let parentClip = Self.screenClipOfParent(inheritedClip: parentScope.localClip, ancestorTurn: nil,
                                                      outerTurnClip: parentScope.outerClip, localTurnClip: parentScope.localClip)
            let textOverflow = textOutset(elPtr.pointee, id: id, width: rect.width, scale: 1)
            newHitGeometries.record(HitGeometry(
                paintOrder: order, rect: rect, clipRect: parentScope.localClip ?? initialClipPt,
                outerClip: parentScope.outerClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt,
                turn: nil, opacity: parentScope.opacity, isExiting: false,
                hasVisualBlocker: elPtr.pointee.blocksHits(fill: elPtr.pointee.background, border: p.border.map(Color.init) ?? elPtr.pointee.borderColor),
                isInteractiveBlocker: elPtr.pointee.blocksInteractiveHits, parentScreenClip: parentClip,
                slant: elPtr.pointee.slant, textOutset: textOverflow
            ), at: nodeIndex, path: nodePath)
            if depth == hitScopesByDepth.count { hitScopesByDepth.append(parentScope) } else { hitScopesByDepth[depth] = parentScope }
            let carried = paintCarriedScroll(nodePtr)
            newElements.append(PaintedElement(
                slot: slot, parentIndex: context.element,
                rect: rect, visible: intersectRects(rect, parentClip ?? initialClipPt),
                opacity: parentScope.opacity, scale: 1,
                blur: parentScope.reportedBlur, radius: abs(p.corners.topLeft), fill: elPtr.pointee.background, liveTextColor: nil,
                hover: 0, press: 0, scrolled: carried, carried: carried,
                stuckXY: nodeSticky,
                focusAllowed: !inert, focused: false, focusVisible: false, inert: inert, moving: false, exiting: false
            ))
            let drawClip = childClip.clipPx
            let edges = nodePtr.pointee.isSticky ? PixelSnap.edgesPx(rect, scale: scale) : preEdges
            if let labelKeep {
                if keptLabel != nil {
                    paintKeepLastKept += 1
                    #if DEBUG
                    if keptLabel != edges { paintKeepMismatch(id, "clipped text edges") }
                    #endif
                }
                labelKeep.recordEmpty(id, .label(bounds: rect, span: band, scale: scale, edges: edges))
            }
            let inDrawBand = !clipMisses
                && edges.w >= max(0, drawClip.y) - 2 && edges.y <= min(Float(heightPx), drawClip.w) + 2
                && edges.z >= max(0, drawClip.x) - 2 && edges.x <= min(Float(widthPx), drawClip.z) + 2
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
                    stickySnap.apply(to: &snap, id: id, delta: dySticky)
                }
                let canSnap = !snap.off && elPtr.pointee.isPixelSnapEnabled
                let rigid = snap.rigidPixels(scale: scale)
                let corrected = snap.inScroll && inDrawBand ? snap.resolveScrollPose(
                    scene: paintScene, id: id, shifted: rect, localHeight: nodePtr.pointee.localRect.height,
                    edges: edges, raw: edges, rigidPx: rigid.y, off: 0, origin: nil,
                    parentAnchor: .zero, parentScale: 1, ownScale: false, worldScale: 1,
                    unscaled: true, disabled: !canSnap, layerRigid: nil, scale: scale
                )?.edges ?? edges : edges
                // Off-screen boxes skip pixel-snap glides (matching upstream `build.rs:443-463`).
                let (paintedEdges, parent) = (canSnap && inDrawBand)
                    ? pixelSnapGlides.atRest(id: id, r: corrected, rigid: rigid, parent: snap.parent, capThin: elPtr.pointee.layout.isAbsolute, shift: snap.shiftPixels(rigid))
                    : (corrected, nil)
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
                    var box = RenderInstance(rect: deviceRect, radii: radii,
                        fill: plainFill(elPtr.pointee.background, opacity: 1, srgb: srgbBlend), border: .zero,
                        params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: drawClip, fade: fade)
                    if fade.w != 0 { resolveCornerCoverage(rect: deviceRect, radii: &box.radii, clip: drawClip, mask: &box.fade.w, layer: false) }
                    instances.append(box)
                    marks.append(currentInheritedMark)
                }
                let previousSnap = snap
                snap.off = !canSnap
                snap.steps = snap.steps || elPtr.pointee.motionSnapsEnabled
                if let origin = elPtr.pointee.paintContain { snap.containAt(SIMD2(origin.x, origin.y)) }
                inheritScroll(nodePtr.pointee, extraY: 0, scale: scale, snap: &snap)
                snap.parent = parent != nil && snap.sharesGrid(with: previousSnap) && PixelSnap.frames(elPtr.pointee, effectiveFill: elPtr.pointee.background, effectiveBorder: p.border.map(Color.init)) ? parent : nil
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
            parentElided: Bool = false,
            parentIsRotated: Bool = false,
            brightness: Float = 1, colorMatrix: InheritedColorMatrix? = nil
        ) -> PaintHeader {
            if topology.hasAnchors, elPtr.pointee.anchor != nil {
                uploadPrefixLimit = min(uploadPrefixLimit, instances.count)
            }
            let nid = nodePtr.pointee.nodeId
            let hasExtras = elPtr.pointee.runtimeExtraCount > 0
            currentInheritedMark = elPtr.pointee.elMark ?? currentInheritedMark
            var parentClip = inheritedClip
            if let sticky = elPtr.pointee.stickyConfig, sticky.edge != nil {
                if let slot = sticky.vertical?.fadeSlot {
                    parentClip.fadeWidth[slot] = parentClip.withoutScrollWidth[slot]
                    parentClip.fadeOrigin[slot] = parentClip.withoutScrollOrigin[slot]
                }
                if let slot = resolvedHorizontalSticky(of: nodePtr.pointee, in: flatNodes)?.fadeSlot {
                    parentClip.fadeWidth[slot] = parentClip.withoutScrollWidth[slot]
                    parentClip.fadeOrigin[slot] = parentClip.withoutScrollOrigin[slot]
                }
                parentClip.fade = packFade(width: parentClip.fadeWidth, origin: parentClip.fadeOrigin, clip: parentClip.clipPx)
            }
            let effectiveRotateY = presentedRotateY(elPtr.pointee, path: nodePtr.pointee.path, presented: presented)
            let effectiveRotateX = presentedRotateX(elPtr.pointee, path: nodePtr.pointee.path, presented: presented)
            let flying = flightTargets.contains(nid) || flightSources.contains(nid) || activeFlightIds.contains(nid)
            let allowPresenceScale: Bool
            if let presented, abs(presented.scale.x - 1) > 1e-5, !flying,
               effectiveRotate == 0, effectiveRotateY == 0, effectiveRotateX == 0, !elPtr.pointee.hasTransform3D, loop?.scale == nil,
               !parentInCache, !parentIsDissolve, !dissolveParentIds.contains(nid),
               !topology.children(at: slot).isEmpty, rendererKind() == .gpu, snapshotRecorder == nil,
               PresenceScale.eligible(el: elPtr.pointee, presented: presented, scene: paintScene, store: paintStore) {
                // Walk the actual paint tree, including surviving exit
                // descendants that are no longer in the mounted preorder.
                allowPresenceScale = !subtreeContains(nodePtr.pointee) { PresenceScale.blocks($0) }
            } else {
                allowPresenceScale = false
            }
            let geom = paintHeaderResolveGeometryAndStyle(
                nodePtr: nodePtr,
                inFlight: flying,
                allowPresenceScale: allowPresenceScale,
                isolatedRoot: isolatedTarget?.rootID == nodePtr.pointee.nodeId,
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
                anchorLookup: { key in
                    if let target = anchorOrder.targets[nid] { return flatNodes[target] }
                    return renderNodes.first(where: { matchesAuthoredKey($0.key, key) })
                        ?? flatNodes.first(where: { matchesAuthoredKey($0.key, key) })
                },
                resolveNodeHoverFrac: { nPtr, elPtr, inertFlag in
                    resolveNodeHoverFrac(nPtr, el: elPtr, inert: inertFlag)
                },
                beforeSticky: &beforeSticky,
                newPresentedRects: &newPresentedRects,
                newPresentedScales: &newPresentedScales,
                newRectSpringingById: &newRectSpringingById,
                newSeenMatched: &newSeenMatched
            )
            if publishHitGeometry, let fid = elPtr.pointee.flightId {
                newSeenMatched[fid]?.matchedClip = MatchedFlightClip.Seen.points(
                    clip: parentClip.clipPx, width: parentClip.fadeWidth, origin: parentClip.fadeOrigin,
                    scale: scale, stops: frameFadeStops, turned: parentIsRotated
                )
            }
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
            var visibleClipPt = geom.visibleClipPt
            let isExiting = geom.isExiting
            if publishesRetained, slot >= 0, !isExiting, let spec = elPtr.pointee._cold?.retainedLayerSpec {
                var traits = LayerTraits.supported2D
                if effBlur > 0 { traits.insert(.backdropBlur) }
                if parentClip.fade != .zero { traits.insert(.nonRectangularClip) }
                if parentIsRotated || abs(effectiveRotate) > 1e-5 || effectiveRotateX != 0 || effectiveRotateY != 0
                    || elPtr.pointee.hasTransform3D { traits.insert(.projective3D) }
                if parentInCache || elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true {
                    traits.insert(.stickyOverlap)
                }
                let opened = openRetainedLayer(slot, spec: spec, bounds: effRect, clipPx: parentClip.clipPx,
                                               layerDepth: retainedLayerDepth, traits: traits,
                                               isolated: elPtr.pointee.isolatedLayer, cursor: retainedCursor(),
                                               rounded: parentClip.roundedMask)
                if opened {
                    if presentBridge?.openCapture?.earlyFallback == nil { parentClip.roundedMask = nil }
                    parentClip.clipPx = NO_CLIP
                    parentClip.viewportApplies = false
                    parentClip.rectPt = effRect
                    visibleClipPt = effRect
                }
            }
            let hovered = geom.hovered
            let pressed = geom.pressed
            let pressTint = geom.pressTint
            let focused = geom.focused
            let effBg = geom.effBg
            let nodePath = nodePtr.pointee.path
            let needsFocusRing = canPaintFocusRing && !elPtr.pointee.noFocusRing && !hasActiveTextLinks(elPtr.pointee) && (
                forceFocusRings
                || elPtr.pointee.focusWithinRing != nil
                || (focused && focusVisible)
                || ((focusVisible || elPtr.pointee.showsRingForAllInputs) && elPtr.pointee.drawsCustomFocusRing)
            )

            let myElementIndex = publishHitGeometry ? newElements.count : rasterNodeCount
            if !publishHitGeometry { rasterNodeCount += 1 }
            let parentScope = publishHitGeometry && parentElementIndex != nil ? hitScopesByDepth[hitDepth - 1] : nil
            var turn = parentScope?.turn
            if !publishHitGeometry, !rasterTurns.isEmpty, let parentElementIndex {
                turn = rasterTurns[parentElementIndex]
            }
            let pivot = Vec2(effRect.x + effRect.width * elPtr.pointee.origin.x, effRect.y + effRect.height * elPtr.pointee.origin.y)
            let localTurn = geom.presenceScale?.turn() ?? elPtr.pointee.resolvedTurn(
                rotate: effectiveRotate, rotateX: effectiveRotateX, rotateY: effectiveRotateY, pivot: pivot, pixelsPerPoint: 1
            )
            let hasOwnTurn = localTurn != nil
            if let localTurn { turn = turn.map { $0.after(localTurn) } ?? localTurn }
            let infoRect = turn?.bbox(effRect) ?? effRect
            if !isExiting && (!exitingIds.isEmpty || infoRect != effRect) {
                drawnOverrides[nodePath] = infoRect
            }
            var infoOpacity = effOpacity
            let infoExiting = isExiting || parentScope?.exiting == true
            // A shimmer's only child cancels the horizontal motion of its clipping
            // window. Judge it at the same resting place, under the window's outer clip.
            var counterOffset: Vec2?
            if loop != nil, let index = nodePtr.pointee.parentIndex, flatNodes.indices.contains(index) {
                let parent = flatNodes[index]
                if parent.el.children.count == 1, parent.el.clipFade != nil,
                   let parentLoop = loopSamples[parent.nodeId]?.sample,
                   sidewaysSlide(parent.el.loopingSpec), sidewaysSlide(elPtr.pointee.loopingSpec),
                   !loopRuntime.held(nid, reducedMotion: reducedMotion),
                   !loopRuntime.held(parent.nodeId, reducedMotion: reducedMotion) {
                    counterOffset = parentLoop.offset
                }
            }
            var loopVisible = false
            if liveVisible, !isExiting, let track = loopRuntime.tracks[nid],
               !track.heldStill(at: paintStore.nodeTime(nid), reducedMotion: reducedMotion) {
                let net = Vec2(loopOffset.x + (counterOffset?.x ?? 0), loopOffset.y + (counterOffset?.y ?? 0))
                let home = effRect.offsetBy(Vec2(-net.x * pinh.scale.x, -net.y * pinh.scale.y))
                let margin = 2 / scale + 3 * effBlur
                    + (elPtr.pointee.shadows.isEmpty && !hasRetreatingShadows(nid)
                        ? 0 : paintShadowMargin(nid, elPtr.pointee.shadows) * pinh.scale.x)
                let scope = counterOffset != nil && hitDepth >= 2 && publishHitGeometry ? hitScopesByDepth[hitDepth - 2] : parentScope
                let localClip = scope?.localClip ?? (counterOffset != nil ? initialClipPt : parentClip.rectPt)
                let world = turn?.bbox(home) ?? home
                let screen = intersectRects(scope?.outerClip ?? initialClipPt, initialClipPt)
                let baseOpacity = (parentScope?.opacity ?? parentOpacity) *
                    (loopSamples[nid]?.baseOpacity ?? liveOpacity ?? presented?.opacity ?? elPtr.pointee.opacity)
                loopVisible = baseOpacity >= 1.0 / 255.0 && localClip.width > 0 && localClip.height > 0 &&
                    home.right > localClip.left - margin && home.left < localClip.right + margin &&
                    home.bottom > localClip.top - margin && home.top < localClip.bottom + margin &&
                    world.right > screen.left - margin && world.left < screen.right + margin &&
                    world.bottom > screen.top - margin && world.top < screen.bottom + margin
                if loopVisible {
                    commands?.visibleLoops.append(nid)
                    schedulePaintedLoop(track, id: nid)
                }
            }
            let posed = loopPosedShadows(nid, resolvedShadows(for: nid, authored: elPtr.pointee.shadows))
            let hideFades = elPtr.pointee.focusWithinFlat && !effInert && !isExiting && isFocusWithin(nodePath)
            let shadows = StickyMath.appendingShadows(
                to: hideFades ? posed : appendingRetreatingShadows(nid, to: posed),
                sticky: elPtr.pointee.stickyConfig, shift: StickyMath.own(stickyShift, parent: parentShift)
            )
            let editLens = !infoExiting && elPtr.pointee.hasEditLens
                ? elPtr.pointee.handlers.activeEditLens(in: state) : nil
            let edit = editLens?.get(state)
            let moving = presented?.isMoving == true || paintMotion.spatial.contains(nid)
            let growing = !movingGrowthPaths.isEmpty && movingGrowthPaths.contains(nodePath)
            let flightTarget = !flightTargets.isEmpty && flightTargets.contains(nid)
            let inFlight = flying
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
                    tilt: Vec2(effectiveRotateX, effectiveRotateY),
                    presenceScale: geom.presenceScale?.factor ?? 1,
                    turn: turn,
                    ownOpacity: ownOpacity,
                    effBlur: effBlur,
                    sc: sc,
                    scale: scale,
                    radiiPt: radiiPt,
                    reportRadius: geom.reportRadius,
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
                    moving: moving || (!newRectSpringingById.isEmpty && newRectSpringingById[nid] == true),
                    growing: growing,
                    flightTarget: flightTarget,
                    inFlight: inFlight,
                    hasPresenceFlights: hasPresenceFlights,
                    effectSpec: effectSpec,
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
            let emptyClip = !(clip.z > clip.x && clip.w > clip.y)
            let clipMisses = emptyClip
                || (parentClip.viewportApplies && (clip.z < -1 || clip.w < -1
                    || clip.x > Float(widthPx) + 1 || clip.y > Float(heightPx) + 1))
            let canCullToViewport = parentClip.viewportApplies && !parentInCache && !parentIsRotated
                && !hasOwnTurn && !elPtr.pointee.requiresExtendedPaint && effBlur == 0 && !elPtr.pointee.isolatedLayer && effectSpec == nil
            // Ordinary box ink and icons can reject distant overscan before
            // snapping, resolving materials, or touching an atlas. Keep geometry above.
            let isLeaf = topology.children(at: slot).isEmpty
            // A posed overscan leaf still runs hit, visibility and retained
            // bookkeeping. Reuse only its empty raster span. This avoids
            // rescanning text and span runs on each rigid wheel sample.
            let leafKeep = isLeaf && canCullToViewport && !clipMisses && !parentClip.pushedHeader
                && !focused && shadows.isEmpty && sc.y == 1 && !isExiting && !subtreeDynamic
                && nodePtr.pointee.paintTraits.contains(.offscreenGeometry) && retainingPass
                ? commands?.boxes : nil
            let band = SIMD2(max(0, clip.y), min(Float(heightPx), clip.w))
            let keptLeaf = leafKeep?.keptLeaf(nid, bounds: effRect, band: band, scale: scale)
            let culled: BoxCommandKeep.RasterCull?
            if let keptLeaf, !verifyPaintKeep {
                culled = keptLeaf
            } else if canCullToViewport && (!clipMisses || !isLeaf) {
                culled = paintHeaderCheckCull(
                    el: elPtr.pointee,
                    clip: clip,
                    pushedHeader: parentClip.pushedHeader,
                    effRect: effRect,
                    sc: sc,
                    scale: scale,
                    heightPx: heightPx,
                    shadowsEmpty: shadows.isEmpty,
                    focused: focused
                )
                #if DEBUG
                if let keptLeaf, keptLeaf != culled { paintKeepMismatch(nid, "clipped leaf") }
                #endif
            } else {
                culled = nil
            }
            let retainedBand = publishesRetained ? retainedCullRect(instances.count) : nil
            let beyondCapture = retainedBand.map { band in
                effRect.bottom * scale < band.y - 2 || effRect.top * scale > band.w + 2
                    || effRect.right * scale < band.x - 2 || effRect.left * scale > band.z + 2
            } ?? false
            // Isolated macro shots keep the scene at its original window
            // origin until after snapping. Reject distant ink against the
            // padded crop, retaining filters and transformed overhangs.
            let outsideCrop: Bool
            if let isolatedTarget, let crop = isolatedTarget.cropBounds, canCullToViewport,
               !focused, !elPtr.pointee.drawsCustomFocusRing, loop == nil {
                outsideCrop = ScaledRegion.misses(crop, node: effRect, clip: clip, scale: scale,
                    transform: sc, strokeScale: nodePtr.pointee.screenScale.strokeScale(sc),
                    element: elPtr.pointee, shadows: shadows, measured: isolatedTarget.measuredLines[nid])
            } else { outsideCrop = false }
            if clipMisses || culled != nil || beyondCapture || outsideCrop, isLeaf, !parentInCache, !parentIsRotated,
               elPtr.pointee.surfacePayload == nil, elPtr.pointee.pixelsPayload == nil, elPtr.pointee.role != .textInput,
               editLens == nil, !hasActiveTextLinks(elPtr.pointee), !elPtr.pointee.isSecure, !elPtr.pointee.inheritsSecureText,
               (!hasExtras || elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) == nil), activeTextFlights.isEmpty {
                if let leafKeep, let culled {
                    if keptLeaf != nil { paintKeepLastKept += 1 }
                    leafKeep.recordEmpty(nid, .leaf(culled))
                }
                if retainedBand != nil { noteUnpaintedRetained(PresentRect(effRect).edges * scale, clip: clip) }
                if let shapePaint, !isExiting, elPtr.pointee._cold?.shapeBuilder?.isVersioned == true,
                   presentBridge?.openCapture == nil, loop == nil, ownOpacity == 1, effOpacity == 1 {
                    shapePaint.slots[nid] = .init(index: slot, range: 0..<0, base: 0..<0, context: nil,
                        brightness: 1, matrix: nil, mark: 0, overlaps: false, isolateSensitive: false,
                        inLayer: false, independent: true)
                }
                snap = rootSnap
                return (false, subtreeDynamic, effOpacity, effBlur, .zero, .zero, effInert, parentClip, nextChildTransform, isDissolveScope, false, [], false, myElementIndex, 0, 0, 0, 0, nodeScaleMotion, NO_CLIP, .zero, sc.x * scale, 0, nil, false, effectiveRotate, hasOwnTurn, nil, 0)
            }
            // A degenerate clip has no coverage, even at fractional coordinates.
            // Preserve the clip for all children instead of opening isolated
            // or cache layers that would reset the inherited clip to NO_CLIP.
            if emptyClip || nodePtr.pointee.isHidden || turn?.isSingular == true || (effOpacity <= 0.001 && (!isExiting || parentOpacity == 0)) {
                if publishHitGeometry && !isLeaf {
                    let clip = hasExtras ? (elPtr.pointee.runtimeExtra(RenderExtrasKey.clipSpec) as? RenderClipSpec) : nil
                    if elPtr.pointee.layout.clipOverflow || elPtr.pointee.clipRadius != nil || elPtr.pointee.clipCorners != nil
                        || elPtr.pointee.clipFade != nil || clip != nil {
                        parentClip.rectPt = elPtr.pointee.childClipAxes.intersect(parentClip.rectPt, effRect)
                        hitScopesByDepth[hitDepth].localClip = elPtr.pointee.childClipAxes.intersect(hitScopesByDepth[hitDepth].localClip, effRect)
                    }
                }
                snap = rootSnap
                return (false, subtreeDynamic, effOpacity, effBlur, .zero, .zero, effInert, parentClip, nextChildTransform, isDissolveScope, false, [], false, myElementIndex, 0, 0, 0, 0, nodeScaleMotion, NO_CLIP, .zero, sc.x * scale, 0, nil, false, effectiveRotate, hasOwnTurn, nil, 0)
            }

            let exactEdgesPxRaw = snapDisabled
                ? PixelSnap.unquantizedEdgesPx(effRect, scale: scale)
                : PixelSnap.edgesPx(effRect, scale: scale)
            var rawEdgesPx = snapDisabled
                ? PixelSnap.unquantizedEdgesPx(shifted, scale: scale)
                : PixelSnap.edgesPx(shifted, scale: scale)
            if elPtr.pointee.anchor == nil || nodePtr.pointee.isSticky {
                let dySticky = stickyShift.y - parentShift.y
                inheritedSnap.scroll(0, by: stickyShift.x - parentShift.x)
                if nodePtr.pointee.isSticky || dySticky != 0 {
                    stickySnap.apply(to: &inheritedSnap, id: nid, delta: dySticky)
                }
            }
            let baseCanSnap = !snapDisabled && !hasOwnTurn
            let canSnap = baseCanSnap && counterOffset == nil
            let unscaled = abs(sc.x - 1) <= 1e-5 && abs(sc.y - 1) <= 1e-5 && anchor == anchorTo
            let steps = inheritedSnap.steps || elPtr.pointee.motionSnapsEnabled
            // `El.paintContainedSelf` and paint-only whole-pixel offset snapping (`build.rs`,
            // upstream `98a4aa3a1` / `798ef62cd` / `e598e8f9b`).
            let offsetAnimating = paintStore.isAnimating(nid, Props.OFFSET)
            let marquee = loop != nil && marqueeSnaps(nodePtr.pointee)
            if marquee { inheritedSnap.parent = nil }
            let nodeRigid = paintNodeRigid(
                el: elPtr.pointee, path: nodePath, snap: &inheritedSnap,
                inheritedUnitScale: abs(pinh.scale.x - 1) <= 1e-5 && abs(pinh.scale.y - 1) <= 1e-5 && pinh.anchor == pinh.anchorTo,
                inheritedOffset: SIMD2<Float>(pinh.dx, pinh.dy), shifted: shifted,
                canSnap: baseCanSnap, snapDisabled: snapDisabled, inFlight: inFlight, unscaled: unscaled,
                moving: moving, steps: steps, rest: moving && !steps ? paintScene.rest(nid) : nil,
                offsetNow: marquee ? paintScene.get(nid, Props.OFFSET) : paintStore.get(nid, Props.OFFSET),
                offsetTarget: offsetAnimating ? paintStore.target(nid, Props.OFFSET) : nil,
                offsetAnimating: offsetAnimating, scale: scale, marquee: marquee
            )
            var exactEdgesPx = nodeRigid.paintExact(
                exactEdgesPxRaw,
                exactEdges: unscaled && !inFlight ? nodeRigid.offsetEdges(
                    shifted: shifted, presented: presented?.rect, exact: paintScene.exactRect(nid)) : nil,
                localSize: SIMD2<Float>(shifted.width, shifted.height),
                scale: scale,
                snapDisabled: snapDisabled
            )
            let rigidPx = inheritedSnap.rigidPixels(scale: scale)
            let scrollPose = !inFlight && inheritedSnap.inScroll ? inheritedSnap.resolveScrollPose(
                scene: paintScene, id: nid, shifted: shifted, localHeight: nodePtr.pointee.localRect.height,
                edges: exactEdgesPx, raw: rawEdgesPx, rigidPx: rigidPx.y, off: nodeRigid.offDRest.y,
                origin: elPtr.pointee.origin.y, parentAnchor: SIMD2(pinh.anchor.y, pinh.anchorTo.y),
                parentScale: pinh.scale.y, ownScale: hasOwnScale, worldScale: sc.y,
                unscaled: unscaled, disabled: snapDisabled,
                layerRigid: pixelSnapGlides.layerRigidY(inheritedSnap.layer), scale: scale, stickyY: stickyShift.y
            ) : nil
            if let scrollPose {
                exactEdgesPx = scrollPose.edges
                rawEdgesPx = scrollPose.unscaled
            }
            let opensLayer = hasOwnScale || (elPtr.pointee.anchor != nil && !unscaled)
            let snapLayer = canSnap && opensLayer
                ? pixelSnapGlides.layer(id: nid, r: exactEdgesPx, unscaled: rawEdgesPx, rigid: rigidPx, cached: parentInCache || elPtr.pointee.isolatedLayer,
                                        scale: sc.x, shiftIntY: inheritedSnap.phaseShift, shift: inheritedSnap.shiftPixels(rigidPx))
                : inheritedSnap.layer
            var rest = canSnap && !steps ? paintScene.rest(nid) : nil
            if canSnap && !steps && elPtr.pointee.hasMovingSizeFraction(store: paintLiveStore, path: nodePath) {
                var final = rest ?? nodePtr.pointee.targetRect.offsetBy(Vec2(pinh.dx, pinh.dy))
                elPtr.pointee.applyLiveSizeFractions(&final, store: paintLiveStore, path: nodePath, resting: true)
                rest = final
            }
            let positionGliding = canSnap && (rest != nil || !unscaled)
            let rigidGliding = canSnap ? inheritedSnap.rigidGliding : PixelSnap.RigidAxes()
            let boxGliding = positionGliding || rigidGliding.any
            let paintedEdges: SIMD4<Float>
            let snapParent: PixelSnap.Parent?
            if !canSnap {
                (paintedEdges, snapParent) = (exactEdgesPx, nil)
            } else if rest == nil && unscaled {
                (paintedEdges, snapParent) = pixelSnapGlides.atRest(id: nid, r: exactEdgesPx, rigid: rigidPx,
                    parent: inheritedSnap.parent, capThin: elPtr.pointee.layout.isAbsolute, shift: inheritedSnap.shiftPixels(rigidPx))
            } else {
                let growthRow = !growthRows.isEmpty && (growthRows["growth:\(nodePath)"] != nil || growthRows["fold:\(nodePath)"] != nil)
                let motion: PixelSnap.Motion?
                if nodeRigid.offDRest != .zero || scrollPose != nil, unscaled, !inFlight, elPtr.pointee.anchor == nil,
                   let rest, let (exactRest, exactRestY) = paintScene.exactRestWithYF64(nid) {
                    let rRestPaint = inheritedSnap.exactRestEdges(
                        rest: rest, exact: exactRest, exactY: exactRestY,
                        pose: scrollPose, off: nodeRigid.offDRest, rigidPx: rigidPx.y, scale: scale)
                    motion = PixelSnap.motionFromPx(now: exactEdgesPx, rest: rRestPaint, restKey: rest, growthRow: growthRow)
                } else {
                    motion = PixelSnap.motion(rect: shifted, rest: rest, scale: scale, anchored: elPtr.pointee.anchor != nil, growthRow: growthRow)
                }
                (paintedEdges, snapParent) = pixelSnapGlides.snapped(
                    id: nid, motion: motion, r: exactEdgesPx, unscaled: unscaled ? exactEdgesPx : rawEdgesPx,
                    snap: nodeRigid.context(rigid: rigidPx, scale: scale, capThin: elPtr.pointee.layout.isAbsolute, shift: inheritedSnap.shiftPixels(rigidPx)),
                    layer: snapLayer, scale: sc.x, parent: inheritedSnap.parent
                )
            }
            let textShifted = inheritedSnap.shifted || nodeRigid.unSnappedOffset(hasOffset: elPtr.pointee.offset != .zero)
            if !isLeaf {
                snap = inheritedSnap
                snap.shifted = textShifted
                // A counter-slide itself moves freely. Its stationary contents still
                // share the original text's grid and any ancestral offset correction.
                snap.off = !baseCanSnap
                snap.steps = steps
                snap.layer = snapLayer
                nodeRigid.handDown(to: &snap, cover: false)
                if let origin = elPtr.pointee.paintContain {
                    snap.containAt(SIMD2<Float>(origin.x, origin.y))
                }
                inheritScroll(nodePtr.pointee, extraY: extraScrollY, scale: scale, snap: &snap)
                snap.parent = snap.sharesGrid(with: inheritedSnap) && PixelSnap.frames(elPtr.pointee, effectiveFill: effBg, effectiveBorder: presentedBorder)
                    ? snapParent : nil
            }
            var finalPaintedEdges = paintedEdges
            if canSnap, unscaled, snapLayer == 0, !inFlight, elPtr.pointee.anchor == nil,
               !growthRows.isEmpty, !elPtr.pointee.hasMovingSizeFraction(store: paintLiveStore, path: nodePath),
               let bottom = snappedGrowthBottom(nodePtr.pointee, phase: inheritedSnap, pose: scrollPose,
                    rest: rest, presentedTop: shifted.top, exactBottom: exactEdgesPx.w, rigidY: rigidPx.y,
                    restOffset: nodeRigid.offDRest.y, scale: scale) {
                finalPaintedEdges.w = bottom
            }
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
            if culled?.isBox == true || outsideCrop, !isLeaf, !hasRaised, !isExiting, !isDissolveScope, !parentIsDissolve,
               ownOpacity == 1, parentClip.roundedMask == nil, parentClip.fadeWidth == .zero, parentClip.fade == .zero,
               growthRows.isEmpty, elPtr.pointee.layout.scrollAxes.isEmpty, !elPtr.pointee.layout.clipOverflow || radiiPt == .zero,
               elPtr.pointee.clipRadius == nil, elPtr.pointee.clipCorners == nil, elPtr.pointee.clipFade == nil, elPtr.pointee.gradient == nil,
               elPtr.pointee.borderWidth == 0, elPtr.pointee.borderSides == nil,
               elPtr.pointee.iconPayload == nil, elPtr.pointee.imagePayload == nil, elPtr.pointee.surfacePayload == nil, elPtr.pointee.pixelsPayload == nil,
               elPtr.pointee.liveText == nil, editLens == nil, loop == nil,
               outsideCrop || paintedEdges.w < max(0, clip.y) - 2 || paintedEdges.y > min(Float(heightPx), clip.w) + 2 {
                var nextClip = parentClip
                nextClip.rectPt = elPtr.pointee.childClipAxes.intersect(parentClip.rectPt, effRect)
                if elPtr.pointee.layout.clipOverflow {
                    nextClip.clipPx = intersectClipRects(nextClip.clipPx, SIMD4(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w))
                    if publishHitGeometry {
                        hitScopesByDepth[hitDepth].localClip = elPtr.pointee.childClipAxes.intersect(hitScopesByDepth[hitDepth].localClip, effRect)
                    }
                }
                return (true, subtreeDynamic, effOpacity, 0, rectPx, radiiPx, effInert, nextClip,
                        nextChildTransform, false, false, [], false, myElementIndex, 0, 0, 0, 0,
                        nodeScaleMotion, nextClip.clipPx, .zero, sc.x * scale, 0, nil, needsFocusRing, effectiveRotate, hasOwnTurn, nil, 0)
            }
            var boundsClipPx = SIMD4<Float>(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w)
            let counter = loop != nil && slot >= 0 ? counterSlide(of: slot) : nil
            var slideAnchor: SlideAnchor?
            if counter != nil, unscaled, !inFlight {
                let offset = paintScene.get(nid, Props.OFFSET) ?? .zero
                let here = SlideAnchor(rect: shifted, offset: offset, scale: scale,
                    width: Snap.grid(nodePtr.pointee.localRect.width, scale: scale), y: SIMD2(boundsClipPx.y, boundsClipPx.w))
                let previous = commands?.slideAnchors[nid]
                let anchor = previous.flatMap { here.matches($0, exact: exactEdgesPx) ? $0 : nil } ?? here
                slideAnchor = anchor
                commands?.slideAnchors[nid] = anchor
                boundsClipPx = anchor.pose(at: offset)
            }
            let hasChildren = hasRaised ? topology.children(at: slot).contains {
                let child = renderNode($0)
                return !child.el.isRaised && anchorOrder.lifted[child.nodeId] == nil && !liftedMatch(child)
            } : !isLeaf
            // Keep the untransformed outer viewport for coverage tests. The
            // inner cache pass clears its clip so newly exposed tiles can
            // rasterize geometry just outside the current viewport.
            var tileViewport: SIMD4<Float>?
            if hasExtras, (elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool) == true,
               !parentIsRotated, !hasOwnTurn, !isDissolveScope, effBlur == 0,
               elPtr.pointee.blendMode == .normal, rendererKind() != .cpu {
                var margin: Float = 2
                for shadow in shadows where !shadow.inset {
                    let bleed = max(abs(shadow.x), abs(shadow.y)) + shadow.blur * 1.5 + shadow.spread
                    margin = max(margin, bleed * sc.x * scale + 2)
                }
                tileViewport = SIMD4(floorf(max(0, clip.x) - margin), floorf(max(0, clip.y) - margin),
                                     ceilf(min(Float(widthPx), clip.z) + margin),
                                     ceilf(min(Float(heightPx), clip.w) + margin))
            }
            let cacheAndFade = paintHeaderResolveCacheAndFade(
                el: elPtr.pointee,
                node: nodePtr.pointee,
                nid: nid,
                hasChildren: hasChildren,
                hasLoop: loop != nil && !loopRuntime.held(nid, reducedMotion: reducedMotion),
                liveTrim: liveTrim,
                baseRadii: baseRadii,
                radiiPt: geom.clipRadiiPt,
                interaction: geom.box.tracks,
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
                tileViewport: tileViewport,
                layerInputs: { parentElided ? CacheLayerInputs(live: true) : layerInputs(nodePtr.pointee) },
                brightness: brightness, colorMatrix: colorMatrix
            )
            let clipSpec = cacheAndFade.clipSpec
            let linearGradSpec = cacheAndFade.linearGradSpec
            let radialGradSpec = cacheAndFade.radialGradSpec
            let borderGradSpec = cacheAndFade.borderGradSpec
            let shapeTrim = cacheAndFade.shapeTrim
            var ownRound = cacheAndFade.ownRound
            if let mask = ownRound, elPtr.pointee._cold?.clipInScrollEnabled == true {
                let clipped = stationaryScrollMask(
                    mask.rect, node: nodePtr.pointee, scale: scale, snapDisabled: snapDisabled
                ) { newPresentedRects[$0.path] }
                ownRound = (clipped, mask.radii)
            }
            let clipFadeLTRB = cacheAndFade.clipFadeLTRB
            let ownFadePx = cacheAndFade.ownFadePx
            let cutoutCirclesList = cacheAndFade.cutoutCirclesList
            let hasCutout = cacheAndFade.hasCutout
            let opacityNeedsLayer = cacheAndFade.opacityNeedsLayer
            let cacheEligible = cacheAndFade.cacheEligible && !completeCapture
                && elPtr.pointee._cold?.clipInScrollEnabled != true
                && ((!parentIsRotated && !hasOwnTurn && !parentInCache) || residentCacheTracker.supportsNestedElision)
            let effScale = cacheAndFade.effScale
            let nodePaintHash = cacheAndFade.nodePaintHash
            let elideCache = cacheEligible ? cacheAndFade.elideCache : nil

            let scopedClip = elPtr.pointee.childClipAxes.edges(boundsClipPx, within: parentClip.clipPx)
            let rectClip = (ownRound == nil && (elPtr.pointee.layout.clipOverflow || (clipSpec?.clipRect ?? false) || clipFadeLTRB != nil || clipSpec?.fadeLinear != nil))
                ? intersectClipRects(parentClip.clipPx, scopedClip)
                : parentClip.clipPx
            let hasClipScope = elPtr.pointee.layout.clipOverflow || (clipSpec?.clipRect ?? false) || ownRound != nil || clipFadeLTRB != nil || clipSpec?.fadeLinear != nil
            if publishHitGeometry && hasClipScope {
                hitScopesByDepth[hitDepth].localClip = elPtr.pointee.childClipAxes.intersect(hitScopesByDepth[hitDepth].localClip, effRect)
            }

            let surfaceStartIdx = newSurfaces.count
            let glyphFixupStartIdx = glyphFixups.count
            // Layer extraction can reuse a previous sibling's instance indices.
            // A vertical mask crop belongs only to the node being sampled.
            if !motionGlyphCrops.isEmpty { motionGlyphCrops.removeAll(keepingCapacity: true) }
            let imageFixupStartIdx = imageFixups.count
            let markStartIdx = marks.count
            let childVisibleClip = hasClipScope && elPtr.pointee.childClipAxes != .both
                ? elPtr.pointee.childClipAxes.intersect(parentClip.rectPt, effRect) : visibleClipPt
            // A subtree may remain mounted outside its scroll viewport or
            // inside a retained layer. Its shader must not keep ticking the
            // display while clipped. Include the blur and paint bleed band.
            var shaderClockVisible = false
            if elPtr.pointee.elementShader?.usesClock == true, !clipMisses, turn?.isSingular != true {
                let margin = 2 / scale + 3 * effBlur + (effectSpec?.bleed ?? 0) * max(sc.x, sc.y)
                let screen = intersectRects(parentScope?.outerClip ?? initialClipPt, initialClipPt)
                let local = parentClip.rectPt
                shaderClockVisible = screen.width > 0 && screen.height > 0 &&
                    infoRect.right >= screen.left - margin && infoRect.left <= screen.right + margin &&
                    infoRect.bottom >= screen.top - margin && infoRect.top <= screen.bottom + margin &&
                    local.width > 0 && local.height > 0 &&
                    effRect.right >= local.left - margin && effRect.left <= local.right + margin &&
                    effRect.bottom >= local.top - margin && effRect.top <= local.bottom + margin
            }
            let layerSetup = paintHeaderSetupLayersAndClips(
                el: elPtr.pointee, effectiveRotateX: effectiveRotateX, effectiveRotateY: effectiveRotateY, presenceScale: geom.presenceScale,
                turnAllowed: !needsFocusRing && shadows.isEmpty, paintStore: paintStore,
                shadows: shadows, liveShadowColor: liveShadowColor, hideShadows: hideFades,
                node: nodePtr.pointee,
                nid: nid,
                myElementIndex: myElementIndex,
                parentClip: parentClip,
                effRect: effRect,
                rectPx: rectPx,
                radiiPx: radiiPx,
                boundsClipPx: boundsClipPx,
                visibleClipPt: childVisibleClip,
                sc: sc,
                scale: scale,
                effOpacity: effOpacity,
                enclosingLayerOpacity: enclosingLayerOpacity,
                effBlur: effBlur,
                effInert: effInert,
                hairlineAlpha: hairlineAlpha,
                clipMisses: clipMisses, shaderClockVisible: shaderClockVisible,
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
                editSingleLine: edit.map { elPtr.pointee.fieldSingleLine ?? !$0.multiline } ?? false,
                exactEdges: exactEdgesPx, inFlight: inFlight,
                initialRectClip: rectClip,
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
            var nextChildClip = layerSetup.nextChildClip
            if publishHitGeometry, elPtr.pointee.foldGlideSpec != nil, !foldHeaders.isEmpty,
               var clip = hitScopesByDepth[hitDepth].localClip {
                clip.top = max(clip.top, nextChildClip.clipPx.y / scale)
                hitScopesByDepth[hitDepth].localClip = clip
            }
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
            // Keep walking for geometry, accessibility and input. No glyph
            // lookup, image upload, or shape tessellation is needed when a
            // resident raster supplies this node's pixels. Materials still
            // publish their current frame and opacity to the window host.
            if commands != nil, slot >= 0, loopVisible, !hasPresenceFlights, marquee || counter != nil,
               canSnap || (snapDisabled && counter != nil), unscaled, !boxGliding, !inFlight, !isExiting, !parentInCache, !cacheEligible,
               !parentIsRotated, !hasOwnTurn, !needsLayer, outerLayerStarts.isEmpty, !parentElided,
               effBlur == 0, parentClip.roundedMask == nil, inheritedSnap.layer == 0 {
                beginSlide(at: slot, counter: counter, anchor: slideAnchor, snapDisabled: snapDisabled, outer: parentClip.clipPx,
                    fade: parentClip.fadeWidth, origin: parentClip.fadeOrigin, own: ownFadePx,
                    clip: nextChildClip.clipPx, packed: nextChildClip.fade, scale: scale, start: instances.count)
            }
            let header: PaintHeader = (true, subtreeDynamic, paintEffOpacity, effBlur, rectPx, radiiPx, effInert, nextChildClip, nextChildTransform, isDissolveScope, needsLayer, outerLayerStarts, cacheEligible, myElementIndex, innerLayerStartIdx, surfaceStartIdx, glyphFixupStartIdx, imageFixupStartIdx, nodeScaleMotion, activeClip, activeFade, effScale, nodePaintHash, elideCache, needsFocusRing, effectiveRotate, hasOwnTurn, tileViewport, cacheEligible ? textSystem.glyphAtlas.missed : 0)
            let skipRaster = parentElided || elideCache != nil
            if skipRaster && elPtr.pointee.runtimeExtra("systemMaterial") == nil { return header }

            cyclePaint.openSlide?.drawn.append(boundsClipPx)
            var opacityLabel: (Color, FontSmoothing)?
            let boxStart = instances.count
            var ringStart = boxStart
            let iconsBeforeNode = cyclePaint.iconSlots.count
            let surfaceStart = newSurfaces.count
            // 2-6. System material, outer drop shadows, background fill, gradients, borders, inset shadows, effect slot
            // Color transforms and deferred mask scopes apply after the box
            // commands. A translucent caster cannot hide its shadow interior.
            let opaqueMatrix = colorMatrix.map { inherited in
                let m = inherited.matrix
                return m.red.w == 0 && m.green.w == 0 && m.blue.w == 0 &&
                    m.alpha.w.isFinite && m.offset.w.isFinite && m.alpha.w + m.offset.w >= 1
            } ?? true
            let canOccludeShadow = opaqueMatrix && ownFadePx == .zero &&
                parentClip.roundedMask == nil && parentClip.fadeWidth == .zero &&
                activeFade.x == 0 && activeFade.y == 0 && activeFade.z == 0 &&
                PaintBands.ownRoundPreservesOpaqueCaster(rectPx, radii: radiiPx, own: ownRound)
            paintHeaderBoxDecorationsAndEffect(
                canOccludeShadow: canOccludeShadow,
                boxSnap: inheritedSnap,
                boxes: !retainingPass || skipRaster || parentInCache || cacheEligible || subtreeDynamic || isExiting
                    || layerSetup.directShapeTurn != nil ? nil : commands?.boxes,
                directTurn: layerSetup.directShapeTurn,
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
                interaction: geom.box,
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
                loopSample: loop,
                layerStartIdx: layerStartIdx,
                useNativeMaterials: useNativeMaterials,
                now: now,
                paintStore: paintStore,
                surfaceVideo: &surfaceVideo,
                newSurfaces: &newSurfaces,
                materials: &materials,
                materialFallbacks: &materialFallbacks,
                ringStart: &ringStart,
                instances: &instances,
                marks: &marks
            )
            let ringEnd = instances.count

            if skipRaster { return header }

            // 8. Dot indicators and terminal cells paint below the node's shapes.
            if let dots = elPtr.pointee.dotCycleSpec {
                let el = elPtr.pointee
                let filtered = brightness != 1 || colorMatrix != nil ||
                    el.runtimeExtra(BrightnessExtrasKey.hover) != nil ||
                    el.runtimeExtra(BrightnessExtrasKey.press) != nil || paintStore.isMoving(nid, brightnessProp)
                let nativeSafe = !inFlight && !isDissolveScope && !parentIsDissolve &&
                    abs(sc.x - 1) <= 1e-5 && abs(sc.y - 1) <= 1e-5 &&
                    parentOpacity >= 0.9999 && enclosingLayerOpacity >= 0.9999 &&
                    paintEffOpacity >= 0.9999 && effBlur == 0 && el.backdropBlur == 0 &&
                    parentClip.roundedMask == nil && ownRound == nil && el.slant == 0 &&
                    !hasCutout && el.mask == nil && el.blendMode == .normal &&
                    el.motionBlur == nil && !el.hasAlphaCast && el.elementShader == nil && effectSpec == nil
                paintDotCycle(
                    dots, node: nid, path: nodePath, rect: rectPx, clip: activeClip, fade: activeFade,
                    viewport: SIMD2(Float(widthPx), Float(heightPx)), continuous: isContinuousCorners,
                    mirrorX: nodePtr.pointee.flow == .rtl, opacity: localOpacity, baseOpacity: infoOpacity,
                    exiting: isExiting, transformed: hasOwnTurn || parentIsRotated || parentScope?.turn != nil,
                    filtered: filtered, isolated: needsLayer || !outerLayerStarts.isEmpty,
                    cache: cacheEligible || parentInCache, nativeSafe: nativeSafe,
                    retain: publishHitGeometry && retainingPass && !isExiting,
                    mark: currentInheritedMark, instances: &instances, marks: &marks
                )
            }
            let otherStart = instances.count
            if let grid = elPtr.pointee.terminalGridPayload {
                let el = elPtr.pointee
                let ink = liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? el.textColor ?? defaultForeground
                let padding = SIMD4<Float>(el.layout.padding.left * sc.x * scale, el.layout.padding.top * sc.y * scale, 0, 0)
                paintTerminalGridInstances(grid, snappedRect: paintedEdges + padding, exactRect: exactEdgesPx + padding,
                                           clip: activeClip, fade: activeFade,
                                           opacity: localOpacity, defaultColor: ink, flow: nodePtr.pointee.flow,
                                           into: &instances, marks: &marks, glyphFixups: &glyphFixups, imageFixups: &imageFixups,
                                           lcdAvailable: { supportsLCDMasks() }, usedLCD: &usedLCD)
            }

            // 9. Vector shapes (`Shape` with `trimmed`/`drawn`, `strokeWidth`, `LineCap`)
            if !elPtr.pointee.shapes.isEmpty || elPtr.pointee._cold?.shapeBuilder != nil {
                let context = ShapePaintContext(
                    drawFrac: (presented?.draw ?? 1.0).clamped(to: 0...1),
                    shapeTrim: shapeTrim, scale: scale, sc: sc,
                    nonScalingStrokes: nodePtr.pointee.screenScale.preservesStrokeWidth(sc),
                    // A rigid scroll changes the group's origin, not the shape's
                    // local geometry. Only independent motion disables local snapping.
                    shapeStill: !inFlight && nodeScaleMotion == .still && rest == nil && unscaled,
                    canSnap: canSnap, exactEdgesPx: exactEdgesPx, rigidPx: rigidPx,
                    rectPx: rectPx, effRect: effRect, directTurn: layerSetup.directShapeTurn,
                    localOpacity: localOpacity, activeClip: activeClip, activeFade: activeFade,
                    pressTint: pressTint, shapeSnapShift: inheritedSnap.shiftPixels(rigidPx)
                )
                let keep = retainingPass && !skipRaster && !parentInCache && !cacheEligible &&
                    !isExiting && !isDissolveScope && !parentIsDissolve && loop == nil &&
                    !referenceProjection ? commands?.shapes : nil
                for (index, shape) in elPtr.pointee.shapes.enumerated() {
                    if paintShape(shape, node: nid, index: index, keep: keep, context: context,
                                  instances: &instances, marks: &marks,
                                  allowDiagramOutlines: !paintingPreview && !referenceProjection).usedOutlines {
                        usedOutlines = true
                    }
                }
                if let builder = elPtr.pointee._cold?.shapeBuilder {
                    let first = instances.count
                    let shape = builder.resolve(size: context.size, scale: scale, mode: shapeMode)
                    if paintShape(shape, node: nid, index: -1, keep: builder.isVersioned ? nil : keep,
                                  context: context, instances: &instances, marks: &marks,
                                  allowDiagramOutlines: !paintingPreview && !referenceProjection).usedOutlines {
                        usedOutlines = true
                    }
                    if let shapePaint, builder.isVersioned, isLeaf, !isExiting, !parentInCache,
                       !cacheEligible, !isDissolveScope, !parentIsDissolve, loop == nil,
                       presentBridge?.openCapture == nil, !inFlight, !effectEmitted,
                       elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true {
                        let range = first..<instances.count
                        let layer = needsLayer || !outerLayerStarts.isEmpty
                        let isolate = elPtr.pointee.isolatedLayer || ownOpacity < 1 || effOpacity < 1 ||
                            elPtr.pointee.elLayerOpacity < 1
                        // Rounded clips and fades live in the emitted instance
                        // lanes, so the exact same coverage is available later.
                        let independent = !layer && !isolate && !parentIsRotated && !hasOwnTurn &&
                            context.directTurn == nil && effBlur == 0
                        shapePaint.slots[nid] = .init(index: slot, range: range, base: range, context: context,
                            brightness: brightness, matrix: colorMatrix?.matrix, mark: currentInheritedMark,
                            overlaps: shape.overlaps, isolateSensitive: isolate, inLayer: layer, independent: independent)
                    }
                }
            }

            // Images overlay shapes. Resolve box corners only for box and image
            // draws, leaving the grid and vector shapes with the active clip.
            let imageStart = instances.count
            if elPtr.pointee.imagePayload != nil || elPtr.pointee.pixelsPayload != nil {
                paintHeaderImageAndPixels(
                    node: nid, keep: !retainingPass || skipRaster || parentInCache || cacheEligible || isExiting ? nil : commands?.pixels,
                    el: elPtr.pointee,
                    rectPx: rectPx,
                    exactSize: SIMD2(max(0, exactEdgesPx.z - exactEdgesPx.x), max(0, exactEdgesPx.w - exactEdgesPx.y)),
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

            if activeFade.w != 0 || (needsLayer && instances[innerLayerStartIdx].fade.w != 0) {
                resolveBoxCoverage(instances: &instances, from: boxStart, excluding: otherStart..<imageStart,
                                   surfaces: &newSurfaces,
                                   surfaceStart: surfaceStart, layer: needsLayer && activeFade.w == 0 ? innerLayerStartIdx : nil)
            }

            // 10. Icon, positioned text, and ordinary text are mutually exclusive.
            if elPtr.pointee.iconPayload != nil {
                paintHeaderIcon(
                    el: elPtr.pointee,
                    node: nodePtr.pointee,
                    nid: nid,
                    myElementIndex: myElementIndex,
                    effRect: effRect,
                    rectPx: rectPx,
                    exactEdgesPx: exactEdgesPx,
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
                    now: now,
                    paintStore: paintStore,
                    motionRasterActive: motionRasterGlyphs != nil,
                    motionGlyphMasks: &motionGlyphMasks,
                    instances: &instances,
                    marks: &marks,
                    glyphFixups: &glyphFixups,
                    imageFixups: &imageFixups
                )
            }

            // A rectangle page overlays a document painted elsewhere.
            // Explicit Swift entries retain their per-entry glyph styling.
            @inline(never)
            func positionedContent(_ page: PositionedText) {
                let foreground = liveTextColor ?? elPtr.pointee.textColor ?? defaultForeground
                if page.page != nil {
                    let clip = SIMD4(activeClip.x, activeClip.y,
                                     max(0, activeClip.z - activeClip.x), max(0, activeClip.w - activeClip.y))
                    let glide = (positionGliding || rigidGliding.x) && unscaled && nodeScaleMotion == .still
                        ? PixelSnap.textGlide(paintedEdges.x) : 0
                    let caret = paintPositionedPage(
                        page, node: nodePtr.pointee, rect: rectPx, clip: clip, scale: sc,
                        decorationScale: inFlight ? Vec2(1, 1) : sc, px: scale, foreground: foreground,
                        ranges: selectableRanges, exiting: isExiting, glide: glide, observed: publishHitGeometry,
                        links: &newLinkBoxes, recordHit: { _, _, _ in },
                        emit: { box, ink, radius, caretAlpha, ring, selection in
                            let start = instances.count
                            let primitive = RenderInstance(
                                rect: box, radii: SIMD4(repeating: radius),
                                fill: premulSIMD4(ink, opacity: localOpacity * (caretAlpha ?? 1), srgb: srgbBlend),
                                border: ring.map { premulSIMD4($0.color, opacity: localOpacity, srgb: srgbBlend) } ?? .zero,
                                params: SIMD4(ring?.width ?? 0, KIND_RECT, 0, ring == nil ? 1 : localOpacity),
                                clip: activeClip, fade: activeFade)
                            if selection {
                                guard selectionRects.append(primitive, into: &instances) else { return }
                            } else { instances.append(primitive) }
                            marks.append(0)
                            if caretAlpha != nil { recordCaretPulse(range: start..<instances.count, ink: ink) }
                        })
                    if publishHitGeometry, let report = newCaptured[myElementIndex] { report.info.caret = caret }
                    return
                }
                let sx: Float, sy: Float
                if let vb = page.viewBox, vb.x > 0, vb.y > 0 {
                    sx = rectPx.z / vb.x
                    sy = rectPx.w / vb.y
                } else {
                    sx = sc.x * scale
                    sy = sc.y * scale
                }
                for entry in page.entries where !entry.text.isEmpty {
                    let ink = applyPressColor(pressTint.color, to: entry.color ?? foreground, frac: pressTint.frac)
                    let fill = premulSIMD4(ink, opacity: localOpacity, srgb: srgbBlend)
                    let shaped = textSystem.shape(text: entry.text, style: entry.style, maxWidth: nil,
                                                  pixelScale: scale, emitGlyphs: true)
                    for glyph in shaped.glyphs {
                        let r = glyph.rect
                        let bounds = SIMD4(rectPx.x + (entry.x + r.x) * sx, rectPx.y + (entry.y + r.y) * sy,
                                           r.z * sx, r.w * sy)
                        appendTextGlyph(glyph, rect: bounds, ink: fill, clip: activeClip, fade: activeFade,
                                        forceScaled: sx != scale || sy != scale)
                    }
                }
            }
            if elPtr.pointee.iconPayload == nil, let page = elPtr.pointee._cold?.positionedTextPayload {
                positionedContent(page)
            }

            // 11. Text (`editLens` textInput / `plainText` / `richSpans` / `advanceIn`)
            let isTextFlightTarget = !activeTextFlights.isEmpty && activeTextFlights.contains { $0.targetNodeId == nid }
            if isTextFlightTarget, reducedMotion, !isExiting {
                let screenClip = newHitGeometries[nodePtr.pointee.path]?.parentScreenClip ?? parentClip.rectPt
                flightDestinations[nid] = (screenClip, parentClip.fade)
            }
            func rasterWindow(clip: SIMD4<Float>, originY: Float, bleed: Float = 0) -> TextRasterWindow? {
                let margin = effBlur * scale * 3 + (effectSpec?.bleed ?? 0) * max(sc.x, sc.y) * scale + 2 + bleed
                if let band = retainedBand, !parentIsRotated, !hasOwnTurn, !parentInCache, !cacheEligible,
                   !isTextFlightTarget, sc.y > 0 {
                    let lower = max(clip.y - bleed, band.y - margin)
                    let upper = min(clip.w + bleed, band.w + margin)
                    return TextRasterWindow(lowerY: (lower - originY) / (sc.y * scale),
                                            upperY: (upper - originY) / (sc.y * scale))
                }
                return TextRasterWindow.paint(top: clip.y - bleed, bottom: clip.w + bleed, viewport: viewport.y * scale,
                                              origin: originY, scale: sc.y * scale, margin: margin,
                                              transformed: parentIsRotated || hasOwnTurn ||
                                                parentInCache || cacheEligible || isTextFlightTarget)
            }
            @inline(never)
            /// A caret slot covers only the rectangles from this paint,
            /// with the original ink retained for future pulse samples.
            func recordCaretPulse(range: Range<Int>, ink: Color) {
                guard !range.isEmpty, publishesRetained, liveVisible, !isExiting, textDragDropCaret == nil,
                      case let .pulsing(target, started, period, _) = caretBlinkMachine.phase,
                      target.node == nid, localOpacity.isFinite, localOpacity > 0,
                      snapshotRecorder == nil, !completeCapture, !paintingPreview,
                      presentBridge?.openCapture == nil, cyclePaint.openSlide == nil,
                      !parentInCache, !cacheEligible,
                      elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool != true,
                      elPtr.pointee.loopingSpec == nil, elPtr.pointee.liveBindings.isEmpty,
                      !scene.store.isAnimating(nid, Props.OPACITY) else { return }
                var ancestor = nodePtr.pointee.parentIndex
                while let i = ancestor, flatNodes.indices.contains(i) {
                    let parent = flatNodes[i]
                    if parent.el.loopingSpec != nil ||
                        parent.el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool == true { return }
                    ancestor = parent.parentIndex
                }
                if cyclePaint.caretPulse != nil {
                    cyclePaint.caretPulse = nil
                    return
                }
                let rects = range.map { ($0, instances[$0].rect) }
                cyclePaint.caretPulse = CaretPulseSlot(
                    node: nodePtr.pointee.index, nodeID: nid, target: target, started: started, period: period,
                    ink: ink, opacity: localOpacity, srgb: srgbBlend, foldScale: 1,
                    rects: rects, invalidatedKeep: false)
            }
            func paintField(_ value: TextEdit) {
                var edit = value
                if elPtr.pointee.isSecure {
                    edit.isSecure = true
                    if let revealed = elPtr.pointee.revealedOverride { edit.isRevealed = revealed }
                }
                let inset = textInsets(nodePtr.pointee)
                let textTop = effRect.y + inset.top * sc.y
                let innerW = max(0, (effRect.width - (inset.left + inset.right) * sc.x) / max(1e-4, sc.x))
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
                let extra: Vec2
                if let isolatedTarget {
                    // The scratch atlas starts empty, so its layout cache
                    // cannot supply the mounted input's line extents.
                    extra = ScaledRegion.textOutset(elPtr.pointee, width: effRect.width * scale,
                        scale: sc.x * scale, measured: isolatedTarget.measuredLines[nid]) ?? .zero
                } else {
                    extra = textOutset(elPtr.pointee, id: nid, width: effRect.width * scale, scale: sc.x * scale)
                }
                let inputBounds = boundsClipPx + SIMD4(-extra.x, 0, extra.y, 0)
                var fieldClip = activeClip
                if extra != .zero, !needsLayer {
                    fieldClip.x = parentClip.clipPx.x
                    fieldClip.z = parentClip.clipPx.z
                }
                var inputClipEdges = intersectClipRects(fieldClip, inputBounds)
                let inputWindow = rasterWindow(clip: inputClipEdges, originY: textTop * scale)
                let layout = textSystem.layoutInput(
                    text: resolvedInput.renderedString, spans: resolvedInput.spans, pills: resolvedInput.pills,
                    style: resolvedInput.style, maxWidth: resolvedInput.maxWidthForShape,
                    pixelScale: rasterScale * scale, emitGlyphs: !resolvedInput.renderedString.isEmpty,
                    keep: resolvedInput.isSecure ? .secret : .cached,
                    request: Self.paragraphRequest(field: nid, el: elPtr.pointee, edit: edit, resolved: resolvedInput),
                    rasterWindow: inputWindow,
                    maskedDisplay: resolvedInput.maskedDisplay && !resolvedInput.showingPlaceholder
                )
                let inputBox = prepareVisibleParagraphs(in: layout, field: nid, window: inputWindow)
                let fieldStyleMode = elPtr.pointee.textStyle.fontSmoothing == .systemDefault ? textSystem.smoothing : elPtr.pointee.textStyle.fontSmoothing
                let (outlineMode, lcdLayout, lcdFilter, lcdMask) = directOutlineMode(elPtr.pointee.textStyle.fontSmoothing, node: nid, moving: nodeScaleMotion != .still)
                let shaped = inputBox.shaped
                let scrollX = computeSingleLineScroll(
                    path: nodePath, edit: edit, shaped: shaped, isFocused: focused,
                    showingPlaceholder: resolvedInput.showingPlaceholder, innerWidthPt: innerW, pixelScale: inputBox.pixelScale
                )
                var inputFade = activeFade
                if resolvedInput.isSingleLine && inputFade.w != 0 { inputClipEdges = activeClip }
                if resolvedInput.needsSingleLineClip(shaped, innerWidth: innerW, scale: inputBox.pixelScale, scroll: scrollX) {
                    inputClipEdges.x = max(inputClipEdges.x, boundsClipPx.x + inset.left * sc.x * scale)
                    inputClipEdges.z = min(inputClipEdges.z, boundsClipPx.z - inset.right * sc.x * scale)
                    if inputClipEdges != activeClip { inputFade.w = 0 }
                }
                let textLeft = effRect.x + (inset.left - scrollX) * sc.x
                let forceScaled = nodeScaleMotion != .still
                    || abs(sc.x - rasterScale) > 1e-4
                    || abs(sc.y - rasterScale) > 1e-4
                if let fills = elPtr.pointee._cold?.lineFills, !resolvedInput.isSecure, !resolvedInput.showingPlaceholder {
                    LineFillGeometry.paint(fills, shaped: shaped,
                        origin: Vec2(textLeft * scale, textTop * scale), width: innerW * sc.x * scale,
                        scale: Vec2(sc.x * scale, sc.y * scale), localScale: Vec2(sc.x, sc.y),
                        clipY: (inputClipEdges.y, inputClipEdges.w)) { rect, radius, color in
                        instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: radius),
                            fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                            params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: inputFade))
                        marks.append(0)
                    }
                }
                if !resolvedInput.storedBlocks.isEmpty {
                    RichTextFieldRender.emitBlockDecorations(
                        blocks: resolvedInput.storedBlocks, softBreaks: edit.softBreaks,
                        richStyle: resolvedInput.richStyle, displayText: resolvedInput.showingPlaceholder ? "" : resolvedInput.renderedString, shaped: shaped,
                        textSystem: textSystem, font: resolvedInput.showingPlaceholder ? elPtr.pointee.textStyle : resolvedInput.style, textColor: defaultTextColor,
                        innerW: innerW * sc.x, textOriginX: textLeft, textOriginY: textTop,
                        scaleVec: sc, pxScale: scale, shapingScale: rasterScale * scale,
                        rect: { rect, radius, color in
                            instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: radius),
                                fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                                params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: inputFade))
                            marks.append(0)
                        },
                        glyph: { rect, glyph, color in
                            let ink = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                            appendTextGlyph(glyph, rect: rect, ink: ink, clip: inputClipEdges, fade: inputFade, forceScaled: forceScaled,
                                            outlineMode: outlineMode, lcdLayout: lcdLayout, lcdFilter: lcdFilter, lcdMask: lcdMask, styleMode: fieldStyleMode)
                        }
                    )
                }
                // Paint the field selection above block fills but under rich text and its
                // inline media, matching the reference frame and the paint snapshot.
                if focused {
                    resolvedInput.forEachSelection(edit) { displayRange in
                        let color = elPtr.pointee.fieldSelectionColor(foreground: defaultForeground, active: caretWindowFocused)
                        let fill = premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend)
                        for box in textSystem.selectionRects(in: shaped, utf8Range: displayRange, pixelScale: inputBox.pixelScale) {
                            let rect = TextBoxGeometry.pixelRect(origin: SIMD2(textLeft, textTop),
                                box: SIMD4(box.x, box.y, max(2, box.z), box.w), k: SIMD2(sc.x, sc.y), pxScale: scale)
                            let selection = RenderInstance(rect: rect, radii: SIMD4(repeating: 2 * scale),
                                fill: fill, border: .zero, params: SIMD4(0, KIND_RECT, 0, 1),
                                uv: .zero, clip: inputClipEdges, fade: inputFade)
                            if selectionRects.append(selection, into: &instances) { marks.append(0) }
                        }
                    }
                }
                emitTextBackdropsAndPills(
                    nodeId: nid,
                    invertInline: systemInvert && (elPtr.pointee._cold?.ignoresInvertColors ?? true),
                    shaped: shaped,
                    textLeft: textLeft,
                    textTop: textTop,
                    sc: sc,
                    rasterScale: rasterScale,
                    localOpacity: localOpacity,
                    spanRadius: elPtr.pointee.elSpanRadius,
                    defaultTextColor: defaultTextColor,
                    clipEdges: inputClipEdges,
                    fade: inputFade,
                    rotated: parentIsRotated || hasOwnTurn,
                    restingImage: !inheritedSnap.off && nodeScaleMotion == .still && !boxGliding && unscaled && !(parentIsRotated || hasOwnTurn)
                )
                let departing = (elPtr.pointee.spellcheck || resolvedInput.showingPlaceholder) && activeTextFlights.contains {
                    FlightSelector.selects($0.state.sourceKey, path: nodePath, key: nodePtr.pointee.key)
                        && $0.state.alphas(target: $0.state.destination, now: now, reducedMotion: reducedMotion).source > 0
                }
                if (elPtr.pointee.spellcheck || edit.spellcheckEnabled) && !resolvedInput.isSecure
                    && !elPtr.pointee.inheritsSecureText && !isExiting && !departing
                    && !(nodeIndexById[nid].map(isNodeReadOnly) ?? elPtr.pointee.a11yReadOnly) {
                    let color = premulSIMD4(FieldSpelling.color, opacity: localOpacity, srgb: srgbBlend)
                    fieldSpelling.paint(edit: elPtr.pointee.withEditDisplayOverrides(edit), exclusions: elPtr.pointee.spellExclusions(for: edit),
                        focusedPath: focused ? nodePath : nil,
                        now: currentTime, box: inputBox, system: textSystem,
                        origin: Vec2(textLeft, textTop), scale: sc, pixels: scale,
                        clip: inputClipEdges, rotated: parentIsRotated || hasOwnTurn) { marker, radius in
                            instances.append(RenderInstance(rect: marker, radii: SIMD4(repeating: radius), fill: color,
                                border: .zero, params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: inputFade))
                            marks.append(0)
                        }
                } else if focused {
                    fieldSpelling.watch = nil
                }
                let fieldMarks = resolvedInput.showingPlaceholder || resolvedInput.isSecure || elPtr.pointee.inheritsSecureText
                    ? [] : (elPtr.pointee.textHighlights ?? []).projected(on: elPtr.pointee.withEditDisplayOverrides(edit))
                for quad in TextHighlightPainter.fieldQuads(
                    marks: fieldMarks, box: inputBox, system: textSystem,
                    origin: Vec2(textLeft, textTop), transform: sc, pixelScale: scale
                ) {
                    instances.append(RenderInstance(
                        rect: quad.rect, radii: SIMD4(repeating: quad.cornerRadius),
                        fill: premulSIMD4(quad.bg, opacity: localOpacity, srgb: srgbBlend),
                        border: quad.ring.map { premulSIMD4($0.color, opacity: localOpacity, srgb: srgbBlend) } ?? .zero,
                        params: SIMD4(quad.ring?.width ?? 0, KIND_RECT, 0, 1),
                        uv: .zero, clip: inputClipEdges, fade: inputFade
                    ))
                    marks.append(0)
                }
                if !isTextFlightTarget, !resolvedInput.showingPlaceholder, !resolvedInput.isSecure,
                   elPtr.pointee.hasFieldTextDecorations {
                    let stretch = SIMD2(sc.x, sc.y) * (scale / max(inputBox.pixelScale, 1e-5))
                    textSystem.paintStyledLines(
                        elPtr.pointee.displayTextDecorations(elPtr.pointee.withEditDisplayOverrides(edit)),
                        in: shaped, spans: resolvedInput.spans,
                        content: resolvedInput.renderedString, defaultColor: defaultTextColor, fontSize: resolvedInput.style.size,
                        shapeScale: inputBox.pixelScale, origin: SIMD2(textLeft, textTop) * scale,
                        stretch: stretch, opacity: localOpacity, srgb: srgbBlend, clip: inputClipEdges, fade: inputFade
                    ) { line in
                        instances.append(line)
                        marks.append(0)
                    }
                }
                let placeholderAlpha = resolvedInput.showingPlaceholder
                    ? flightLaunches?.placeholderAlpha(nid, now: now, reduced: reducedMotion) ?? 1 : 1
                let inputGlyphs: ArraySlice<PositionedGlyph>
                if isTextFlightTarget || (resolvedInput.showingPlaceholder && departing) || placeholderAlpha <= 0 {
                    inputGlyphs = []
                } else if let paragraphs = inputBox.paragraphs {
                    let top = (inputClipEdges.y / scale - textTop) * paragraphs.scale / max(sc.y, 1e-4)
                    let bottom = (inputClipEdges.w / scale - textTop) * paragraphs.scale / max(sc.y, 1e-4)
                    let allRows = parentIsRotated || hasOwnTurn
                    let rows = allRows ? (-Float.infinity, Float.infinity) : (top, bottom)
                    if paragraphs.waiting { textRows[nid] = rows }
                    inputGlyphs = paragraphs.glyphs(top: rows.0, bottom: rows.1, using: textSystem, inks: inputBox.spanInks)[...]
                } else if publishHitGeometry, !freshRaster, !resolvedInput.isSecure,
                          inputBox.rasterWindow == nil, resolvedInput.lineWidgets.isEmpty,
                          !parentIsRotated, !hasOwnTurn, sc.y > 1e-4, !shaped.glyphs.isEmpty {
                    let pad = 2 * max(resolvedInput.style.size, resolvedInput.style.resolvedLineHeight) + 2
                    inputGlyphs = textSystem.glyphCache.paintedBand(
                        shaped, owner: inputBox, keep: .cached,
                        top: (inputClipEdges.y / scale - textTop) / sc.y - pad,
                        bottom: (inputClipEdges.w / scale - textTop) / sc.y + pad,
                        resets: textSystem.glyphAtlas.resets
                    ).glyphs
                } else {
                    inputGlyphs = shaped.glyphs[...]
                }
                for gq in inputGlyphs {
                    if let window = inputWindow,
                       gq.rect.y + gq.rect.w < window.lowerY || gq.rect.y > window.upperY { continue }
                    let gx = (textLeft + gq.rect.x * sc.x) * scale
                    let gy = (textTop + gq.rect.y * sc.y) * scale
                    let gw = max(1.0, gq.rect.z * sc.x * scale)
                    let gh = max(1.0, gq.rect.w * sc.y * scale)
                    if !parentIsRotated, !hasOwnTurn, gx + gw < inputClipEdges.x || gx > inputClipEdges.z { continue }
                    let ink = fieldMarks.last { $0.fg != nil && $0.byteRange.contains(gq.utf8Offset) }?.fg ?? gq.color ?? textCol
                    let gcol = premulSIMD4(ink, opacity: localOpacity * placeholderAlpha, srgb: srgbBlend)
                    appendTextGlyph(gq, rect: SIMD4(gx, gy, gw, gh), ink: gcol,
                                    clip: inputClipEdges, fade: inputFade, forceScaled: forceScaled,
                                    outlineMode: outlineMode, lcdLayout: lcdLayout, lcdFilter: lcdFilter, lcdMask: lcdMask, styleMode: fieldStyleMode)
                }
                if !fieldMarks.isEmpty && !isTextFlightTarget {
                    TextHighlightPainter.carets(fieldMarks, text: resolvedInput.renderedString, shaped: shaped,
                        system: textSystem, origin: Vec2(textLeft, textTop), transform: sc,
                        layoutScale: inputBox.pixelScale, pixelScale: scale) { bar, color in
                        if bar.visible(inEdges: inputClipEdges) {
                            instances.append(RenderInstance(rect: bar.rect, radii: SIMD4(repeating: bar.radius),
                                fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend),
                                params: SIMD4(0, KIND_RECT, 0, 1), clip: inputClipEdges, fade: inputFade))
                            marks.append(0)
                        }
                    }
                }
                let drop = isExiting ? nil : textDragDropCaret(for: nodePtr.pointee.path)
                if focused || drop != nil {
                    let offset = drop.map { min(edit.displayIndex(forUTF8Offset: $0.byte), resolvedInput.displayString.utf8.count) }
                        ?? displayCaretByteOffset(for: edit, showingPlaceholder: resolvedInput.showingPlaceholder)
                    let x: Float
                    let y: Float
                    let width: Float
                    let height: Float
                    var customImeArea: [Float]? = nil
                    if let geoLines = elPtr.pointee.textGeometryLines,
                       let g = TextGeometryLine.caret(lines: geoLines, content: resolvedInput.displayString, at: offset) {
                        x = rectPx.x / scale + g.x * sc.x
                        y = rectPx.y / scale + (g.y + g.z * 0.1) * sc.y
                        width = max(1.5, 1.5 * sc.x)
                        height = g.z * 0.8 * sc.y
                        let cyTop = rectPx.y / scale + g.y * sc.y
                        let chFull = g.z * sc.y
                        if let pre = edit.preedit {
                            let base = edit.displayPreeditStart()
                            let activeClause = edit.effectivePreeditClauses().first(where: { $0.isTarget })
                                ?? edit.effectivePreeditClauses().first
                            let ta = activeClause?.utf8Range.lowerBound ?? (pre.cursor?.lowerBound ?? 0)
                            let tb = activeClause?.utf8Range.upperBound ?? (pre.cursor?.upperBound ?? pre.text.utf8.count)
                            let a = TextGeometryLine.caret(lines: geoLines, content: resolvedInput.displayString, at: base + ta)
                            let b = tb > ta
                                ? TextGeometryLine.caretEnd(lines: geoLines, content: resolvedInput.displayString, at: base + tb)
                                : TextGeometryLine.caret(lines: geoLines, content: resolvedInput.displayString, at: base + tb)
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
                        let caret = textSystem.caretRect(in: shaped, utf8Offset: offset, upstream: (drop?.side ?? edit.caretAffinity) == .upstream, pixelScale: inputBox.pixelScale)
                        x = textLeft + caret.x * sc.x
                        y = textTop + caret.y * sc.y
                        width = caret.z * sc.x
                        height = caret.w * sc.y
                    }
                    let style = elPtr.pointee._cold?.caretStyle
                    let drawn = DrawnCaret(line: SIMD4(x, y, width, height), originX: textLeft, scale: sc,
                                           pixelScale: scale, style: style, customLine: customImeArea != nil)
                    if publishHitGeometry, let report = newCaptured[myElementIndex] {
                        report.info.caret = style == nil ? [x, y, width, height] : drawn.points(scale)
                    }
                    if publishHitGeometry && !resolvedInput.isSecure && !isExiting && focused && drop == nil {
                        imeArea = customImeArea ?? (style == nil ? [x, y, max(2.0, width), height] : drawn.points(scale))
                    }
                    let caretInClip = drawn.visible(inEdges: inputClipEdges)
                    if (drop != nil || caretWindowFocused) && (caretInClip || !edit.secondaryCaretsStorage.isEmpty) {
                        let fp = CaretFingerprint.forInput(node: nid, edit: edit)
                        let allowBlink = drop == nil && elPtr.pointee.caretBlinkEnabled && !edit.hasSelection && edit.preedit == nil
                        let alpha = publishHitGeometry && drop == nil ? caretBlinkAlpha(target: fp, allowBlink: allowBlink, pulse: style?.pulse) : 1
                        if alpha > 0 || caretBlinkMachine.isPulsing {
                            let start = instances.count
                            let color = elPtr.pointee.fieldCaretColor(foreground: defaultForeground)
                            let fill = premulSIMD4(color, opacity: localOpacity * alpha, srgb: srgbBlend)
                            func paintCaret(_ bar: DrawnCaret) {
                                instances.append(RenderInstance(
                                    rect: bar.rect, radii: SIMD4(repeating: bar.radius), fill: fill,
                                    border: .zero, params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: inputClipEdges, fade: inputFade
                                ))
                                marks.append(0)
                            }
                            if caretInClip && (drop != nil || !edit.hasSelection || edit.isComposing) { paintCaret(drawn) }
                            if drop == nil && !resolvedInput.isSecure && edit.preedit == nil {
                                textSystem.secondaryCaretRects(for: edit, in: shaped, origin: Vec2(textLeft, textTop),
                                    scale: sc, layoutScale: inputBox.pixelScale, pixelScale: scale, style: style, paintCaret)
                            }
                            if allowBlink { recordCaretPulse(range: start..<instances.count, ink: color) }
                        }
                    }
                }
            }
            @inline(never)
            func paintLabel() {
                let pad = textInsets(nodePtr.pointee)
                let resolvedText = ElDisplayResolver.resolveText(
                    el: elPtr.pointee,
                    rawText: elPtr.pointee.plainText,
                    isSecure: elPtr.pointee.isSecure,
                    innerHeight: max(0, nodePtr.pointee.targetRect.height - pad.top - pad.bottom)
                )
                let isRotatedScope = parentIsRotated || hasOwnTurn
                let labelTextGradient = elPtr.pointee.textGradientSpec
                let motion = TextPaintGlide(
                    left: paintedEdges.x, top: paintedEdges.y, translating: positionGliding, rigid: rigidGliding,
                    scaling: nodeScaleMotion != .still, rotated: isRotatedScope,
                    covered: inFlight || isTextFlightTarget, gradient: labelTextGradient != nil,
                    directGlides: textSystem.drawsOutlineGlides, outlineGliding: textSystem.outlineGliding
                )
                let (outlineMode, lcdLayout, lcdFilter, lcdMask) = directOutlineMode(
                    resolvedText.style.fontSmoothing, node: nid, moving: motion.movingOutline,
                    gradient: labelTextGradient != nil
                )
                let glide = motion.phase
                let glideOffset = motion.offset
                // Atlas masks use the font's phase bins. An analytic glyph is translated
                // after shaping, retaining the precise pen as the box passes between bins.
                let outlineGlide = outlineMode != nil && !lcdMask
                // Zoom moves a screen-sized label's pivot without changing its
                // raster. Even an x phase can change a glyph's covered rows.
                // Preserve subpixel phases on axes moved by a real scroll.
                let screenLabel = nodePtr.pointee.screenScale.screenText && !elPtr.pointee.isScreenBox && !inFlight
                let rasterGlide: Vec2 = outlineGlide ? .zero : Vec2(
                    screenLabel && !inheritedSnap.rigidGliding.x ? 0 : glide.x,
                    screenLabel && !inheritedSnap.rigidGliding.y ? 0 : glide.y
                )
                let raster = isTextFlightTarget ? nil : labelRasters.raster(scale: rasterScale, still: nodeScaleMotion == .still)
                let shapeScale = raster == nil ? rasterScale * scale : scale
                let restsExact = TextBoxGeometry.restsExact(
                    isInput: false, scaleStill: nodeScaleMotion == .still && abs(rasterScale - 1) < 1e-5,
                    scale: SIMD2<Float>(sc.x, sc.y)
                )
                let exactOffset = restsExact ? TextBoxGeometry.leafExactOff(
                    rest: snapParent, rigid: inheritedSnap.steady * scale, containPx: inheritedSnap.contain * scale, shifted: textShifted
                ) : .zero
                let boxLeft = (paintedEdges.x + exactOffset.x) / scale + pad.left * sc.x
                let textTop = (paintedEdges.y + exactOffset.y) / scale + pad.top * sc.y
                let drawnInnerW = max(0, rectPx.z / scale - (pad.left + pad.right) * sc.x)
                let drawnInnerH = max(0, rectPx.w / scale - (pad.top + pad.bottom) * sc.y)
                let layoutInnerW = max(0, nodePtr.pointee.targetRect.width - pad.left - pad.right)
                let restY = textTop * scale - glideOffset.y
                let defaultTextColor = applyPressColor(pressTint.color, to: liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? elPtr.pointee.textColor ?? defaultForeground, frac: pressTint.frac)
                let inkMode = resolvedText.style.fontSmoothing == .systemDefault ? textSystem.smoothing : resolvedText.style.fontSmoothing
                if let path = elPtr.pointee.textPathSpec {
                    guard !isTextFlightTarget, localOpacity > 0 else { return }
                    let curved = TextPathPaint(
                        system: textSystem, spec: path, source: resolvedText,
                        compact: elPtr.pointee.displayedColors(resolvedText).map(TextSpanInkMap.compact),
                        ink: defaultTextColor,
                        origin: Vec2(boxLeft * scale - glideOffset.x + glide.x, restY + glide.y),
                        bounds: Vec2(drawnInnerW * scale, drawnInnerH * scale),
                        pixelsPerPoint: scale * sc.x, raster: shapeScale, clip: activeClip
                    )
                    for item in curved.draws {
                        let foreground = item.glyph.color.map {
                            applyPressColor(pressTint.color, to: $0, frac: pressTint.frac)
                        } ?? defaultTextColor
                        let ink = premulSIMD4(foreground, opacity: localOpacity, srgb: srgbBlend)
                        // Glyph instances carry their angle directly. An image
                        // uses that lane for its page, so only rotated color
                        // glyphs require a turned composite.
                        let wrap = item.angle != 0 && item.glyph.colorGlyphIndex != nil
                        if wrap {
                            let pivot = SIMD2(item.rect.x + 0.5 * item.rect.z, item.rect.y + 0.5 * item.rect.w)
                            var marker = RenderInstance.beginLayer(bounds: item.rect, clip: activeClip)
                                .turned(angle: item.angle, pivot: pivot)
                            marker.fade = activeFade
                            instances.append(marker)
                            marks.append(0)
                        }
                        let slot = instances.count
                        appendTextGlyph(item.glyph, rect: item.rect, ink: ink, clip: wrap ? NO_CLIP : activeClip,
                                        fade: wrap ? .zero : activeFade, forceScaled: true, styleMode: curved.smoothing)
                        if wrap {
                            instances.append(.endLayer())
                            marks.append(0)
                        } else if slot < instances.count && instances[slot].params.y == KIND_GLYPH {
                            instances[slot].params.x = item.angle
                        }
                    }
                    return
                }
                if mayPatchOpacity { opacityLabel = (defaultTextColor, inkMode) }
                let wrapWidth = resolvedText.style.layoutWrapWidth(layoutInnerW, scale: shapeScale)
                let inCacheScope = parentInCache || cacheEligible
                // An adjacent commit can leave a plain measurement on a by-line
                // label. Promoting it to a glyph layout would drop the paragraph
                // runs and shift their baselines even when the text did not change.
                let byLineReq = !isExiting && elPtr.pointee.isByLine ? Self.staticByLineParagraphRequest(
                    nodeId: nid, el: elPtr.pointee, style: resolvedText.style,
                    spans: resolvedText.spans, pills: resolvedText.pills
                ) : nil
                let textBleed = elPtr.pointee.textPaintBleedPt * max(sc.x, sc.y) * scale
                let window = rasterWindow(clip: activeClip, originY: restY, bleed: textBleed)
                let compactInks = elPtr.pointee.displayedColors(resolvedText).map(TextSpanInkMap.compact)
                var replayBox: TextLayoutBox?
                var shaped = GlyphAtlas.withBaseInk(defaultTextColor, mode: inkMode, system: textSystem) {
                    #if os(WASI) && RUNE_BROWSER_TEXT
                    if compactInks == nil, restsExact, glide == .zero, raster == nil, motionRasterGlyphs == nil,
                       !isExiting, !isTextFlightTarget, !isRotatedScope, !inCacheScope, elPtr.pointee.liveText == nil,
                       elPtr.pointee.elRevealWordFade == nil, elPtr.pointee.textHighlights == nil, elPtr.pointee.elStrikes.isEmpty,
                       elPtr.pointee.textDecorations.isEmpty, !hasActiveTextLinks(elPtr.pointee),
                       selectableRanges[nodePath] == nil, let window, let measured = nodeTextLayouts[nid], !measured.isInput,
                       byLineReq == nil,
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
                    if elPtr.pointee.liveText != nil && !elPtr.pointee.isByLine && !resolvedText.isSecure {
                        let box = paintLiveLabel(resolvedText, id: nid, width: wrapWidth, scale: shapeScale,
                                                 glide: rasterGlide, window: window, exiting: isExiting)
                        if box.rasterWindow == nil { replayBox = box }
                        return box.shaped
                    }
                    if byLineReq == nil, glide == .zero, !isExiting, let window,
                       let measured = nodeTextLayouts[nid], !measured.isInput,
                       measured.box.paragraphs == nil,
                       let kept = resolvedText.retainedGlyphLayout(in: measured.box, using: textSystem, maxWidth: wrapWidth,
                                                                   pixelScale: shapeScale, window: window) {
                        if kept !== measured.box { nodeTextLayouts[nid]?.box = kept }
                        if kept.rasterWindow == nil { replayBox = kept }
                        return kept.shaped
                    }
                    if let byLineReq {
                        let shapeMaxW: Float? = (resolvedText.style.wrap == .noWrap && resolvedText.style.maxLines == 0) ? nil : wrapWidth
                        let laid = textSystem.layoutInput(
                            text: resolvedText.displayedText,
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
                                              emitGlyphs: true, glidePx: rasterGlide, rasterWindow: window)
                }
                if let compactInks {
                    // Rasterize with the resolved foreground without changing the
                    // measured text key or attaching style runs to the layout.
                    GlyphAtlas.withBaseInk(defaultTextColor, mode: inkMode, system: textSystem) {
                        shaped = shaped.applyingSpanInks(nil, using: compactInks)
                        shaped.applyScopedGlyphMasks(in: textSystem.glyphAtlas)
                    }
                    replayBox = nil
                }
                let labelParagraphBox: TextLayoutBox? = (!isExiting && elPtr.pointee.isByLine)
                    ? (nodeTextLayouts[nid]?.box).flatMap { $0.paragraphs != nil ? $0 : nil }
                    : nil
                let textLeft = boxLeft + TextBoxGeometry.inlineOffset(align: elPtr.pointee.textStyle.align,
                    wrap: resolvedText.truncateFade ? .noWrap : resolvedText.style.wrap, shaped: shaped,
                    innerWidth: drawnInnerW, textScale: sc.x, pixelScale: scale)
                let slide = cyclePaint.openSlide
                var restOrigin = SIMD2<Float>(textLeft * scale - glideOffset.x, restY)
                // Keep the fractional pen phase independent of the current
                // whole-pixel translation, even at non-binary display scales.
                if slide != nil { restOrigin.x = PixelSnap.quantizePx(restOrigin.x) }
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if restsExact, let native = shaped.desktopRestingText,
                   native.place(&shaped, at: restOrigin.x, atlas: textSystem.glyphAtlas) {
                    // The glyphs now carry pen-phase-specific mask UVs.
                    replayBox = nil
                }
                #endif
                let forceScaled = nodeScaleMotion != .still
                    || abs(sc.x - rasterScale) > 1e-4
                    || abs(sc.y - rasterScale) > 1e-4
                var glyphClipEdges = activeClip
                var glyphFade = activeFade
                if resolvedText.truncateFade || elPtr.pointee.liveText != nil ||
                    elPtr.pointee.textStyle.wrap == .ellipsis || shaped.elided != nil {
                    let baseClipRect = SIMD4<Float>(activeClip.x, activeClip.y, max(0, activeClip.z - activeClip.x), max(0, activeClip.w - activeClip.y))
                    let fadeRes = ElDisplayResolver.truncateFadeParams(
                        el: elPtr.pointee,
                        shaped: shaped,
                        innerW: drawnInnerW,
                        innerH: drawnInnerH,
                        exactInnerWPx: max(0, exactEdgesPx.z - exactEdgesPx.x - (pad.left + pad.right) * sc.x * scale),
                        exactInnerHPx: max(0, exactEdgesPx.w - exactEdgesPx.y - (pad.top + pad.bottom) * sc.y * scale),
                        layoutInnerW: layoutInnerW,
                        layoutInnerH: max(0, nodePtr.pointee.targetRect.height - pad.top - pad.bottom),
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
                    if fadeRes.isTruncated {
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
                    }
                    if glyphClipEdges != activeClip { glyphFade.w = 0 }
                }
                let shownMargin = effBlur * scale * 3.0 + (effectSpec.map { $0.bleed * max(sc.x, sc.y) * scale } ?? 0) + 2.0
                let windowTop = retainedBand?.y ?? 0
                let windowBottom = retainedBand?.w ?? (viewport.y * scale)
                let shownY0 = (!isRotatedScope && !inCacheScope) ? max(glyphClipEdges.y, windowTop - shownMargin) : glyphClipEdges.y
                let shownY1 = (!isRotatedScope && !inCacheScope) ? min(glyphClipEdges.w, windowBottom + shownMargin) : glyphClipEdges.w
                let baseLinePt = resolvedText.style.lineHeight ?? resolvedText.style.size
                let spanMaxPt = resolvedText.spans?.compactMap(\.size).max() ?? 0
                let emPt = max(max(resolvedText.style.size, baseLinePt), spanMaxPt)
                let bandPadPx = 2.0 * emPt * sc.y * scale + textBleed + 2.0 / max(1e-4, shapeScale)
                let visibleMinY = shownY0 - bandPadPx
                let visibleMaxY = shownY1 + bandPadPx
                if let fills = elPtr.pointee._cold?.lineFills, !resolvedText.isSecure {
                    LineFillGeometry.paint(fills, shaped: shaped, caseMap: resolvedText.caseMap,
                        origin: Vec2(boxLeft * scale, textTop * scale), width: drawnInnerW * scale,
                        scale: Vec2(sc.x * scale, sc.y * scale), localScale: Vec2(sc.x, sc.y),
                        clipY: (glyphClipEdges.y, glyphClipEdges.w)) { rect, radius, color in
                        instances.append(RenderInstance(rect: rect, radii: SIMD4(repeating: radius),
                            fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                            params: SIMD4(0, KIND_RECT, 0, 1), uv: .zero, clip: glyphClipEdges, fade: glyphFade))
                        marks.append(0)
                    }
                }
                var selectionInk: SelectablePaintInk?
                // Selection and mark backgrounds are emitted separately. Only
                // a foreground override invalidates the ordinary glyph draws.
                let textMarks = selectionState.marks(at: nodePath)
                if (!selectableRanges.isEmpty && selectableRanges[nodePath] != nil) || textMarks != nil {
                    let joinStart = glyphFade != activeFade ? instances.count : 0
                    func paintSelection(_ rect: SIMD4<Float>, _ straight: SIMD4<Float>, radius: Float, reach: Float?) {
                        let color = SIMD4(straight.x * straight.w, straight.y * straight.w,
                                          straight.z * straight.w, straight.w)
                        let radii = SIMD4<Float>(repeating: radius)
                        func makeRect(_ box: SIMD4<Float>) -> RenderInstance {
                            RenderInstance(rect: box, radii: radii, fill: color, params: SIMD4(0, KIND_RECT, 0, 1),
                                           clip: glyphClipEdges, fade: glyphFade)
                        }
                        if let reach, (shaped.columns?.columnCount ?? 1) <= 1 {
                            let prior = instances.count
                            SelectionRunExtender.join(into: &instances, indices: &selectionRects,
                                rect: rect, fill: color, radii: radii, clip: glyphClipEdges,
                                turn: isRotatedScope ? 1 : 0, reach: reach, joinFrom: joinStart, makePrimitive: makeRect)
                            if instances.count != prior { marks.append(0) }
                        } else if selectionRects.append(makeRect(rect), into: &instances) {
                            marks.append(0)
                        }
                    }
                    selectionInk = emitSelectableHighlightIfNeeded(
                        snap: nodePtr.pointee, el: elPtr.pointee, isExiting: isExiting, activeSelectionRanges: selectableRanges,
                        textOriginX: textLeft, textOriginY: textTop, scaleVec: sc, pxScale: scale,
                        localAlpha: localOpacity, shaped: shaped,
                        marks: textMarks, markClip: glyphClipEdges,
                        emitMark: { paintSelection($0, $1, radius: 0, reach: nil) },
                        emitHighlight: { paintSelection($0, $1, radius: $2, reach: $3) }
                    )
                }
                var linkDecorations = LinkDecorations()
                let linkInks: [TextLinkInkRange] = (hasActiveTextLinks(elPtr.pointee) && !isExiting)
                    ? recordAndEmitTextLinks(
                        snap: nodePtr.pointee, el: elPtr.pointee, text: resolvedText.displayedText, authoredText: resolvedText.authoredText,
                        caseMap: resolvedText.caseMap, shaped: &shaped, pills: resolvedText.pills,
                        textOriginX: textLeft, textOriginY: textTop, scaleVec: sc, pxScale: scale, shapeScale: shapeScale,
                        localAlpha: localOpacity, defaultTextColor: defaultTextColor, isFocused: focused,
                        isExiting: isExiting, shouldEmit: !isTextFlightTarget, visClip: visibleClipPt,
                        linkBoxes: &newLinkBoxes, decorations: &linkDecorations
                    )
                    : []
                linkDecorations.apply(to: &shaped, spans: resolvedText.spans, spanRings: resolvedText.spanRings,
                                      engine: textSystem, pixelScale: shapeScale)
                let revealClock = paintStore.nodeTimeScale(nid) != 1.0 ? paintStore.nodeTime(nid) : lastScaledAnimNow
                let revealPhase = (elPtr.pointee.elRevealWordFade ?? -1) >= 0 ? wordRevealStore.phases[nid]?.fade : nil
                if !resolvedText.style.spanBoxSpacers.isEmpty, !resolvedText.isSecure, !isTextFlightTarget {
                    let stretch = SIMD2(sc.x, sc.y) * (scale / max(shapeScale, 1e-5))
                    BoxDecorations.paint(resolvedText.style, in: shaped, engine: textSystem,
                        shapeScale: shapeScale, origin: restOrigin, glide: glideOffset, stretch: stretch
                    ) { rect, radii, fill, border, width, sides, byte in
                        guard rect.x < glyphClipEdges.z, rect.y < glyphClipEdges.w,
                              rect.x + rect.z > glyphClipEdges.x, rect.y + rect.w > glyphClipEdges.y else { return }
                        let alpha = localOpacity * (revealPhase?.alpha(atUTF8Byte: byte, now: revealClock) ?? 1)
                        instances.append(RenderInstance(rect: rect, radii: radii,
                            fill: premulSIMD4(fill, opacity: alpha, srgb: srgbBlend),
                            border: premulSIMD4(border, opacity: alpha, srgb: srgbBlend),
                            params: SIMD4(width, KIND_RECT, 0, width > 0 ? alpha : 1), uv: sides ?? .zero,
                            clip: glyphClipEdges, fade: glyphFade))
                        marks.append(0)
                    }
                }
                emitTextBackdropsAndPills(
                    nodeId: nid,
                    invertInline: systemInvert && (elPtr.pointee._cold?.ignoresInvertColors ?? true),
                    shaped: shaped,
                    textLeft: textLeft,
                    textTop: textTop,
                    sc: sc,
                    rasterScale: rasterScale,
                    localOpacity: localOpacity,
                    spanRadius: elPtr.pointee.elSpanRadius, backgroundRings: linkDecorations.rings,
                    defaultTextColor: defaultTextColor,
                    clipEdges: glyphClipEdges,
                    fade: glyphFade,
                    rotated: parentIsRotated || hasOwnTurn,
                    reveal: InlineReveal(revealPhase, time: revealClock, pills: resolvedText.pills, elided: shaped.elided),
                    restingImage: canSnap && !inFlight && nodeScaleMotion == .still && !positionGliding && unscaled && !(parentIsRotated || hasOwnTurn),
                    imageGlide: glideOffset,
                    cullY: isRotatedScope ? nil : (visibleMinY, visibleMaxY)
                )
                let combinedHighlights = (elPtr.pointee.textHighlights ?? []).projected(on: resolvedText.caseMap)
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
                                clip: glyphClipEdges,
                                fade: glyphFade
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
                                    clip: glyphClipEdges,
                                    fade: glyphFade
                                ))
                                marks.append(0)
                            }
                        }
                    }
                }
                if !elPtr.pointee.elStrikes.isEmpty {
                    let strikeQuads = ShellSliceRenderHelpers.strikeQuads(
                        strikes: elPtr.pointee.elStrikes.compactMap { item in
                            var strike = item
                            if let source = resolvedText.caseMap {
                                strike.byteRange = source.displayedRange(forSourceUTF8Range: item.byteRange)
                            }
                            return strike.byteRange.isEmpty ? nil : strike
                        },
                        richSpans: resolvedText.spans,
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
                            clip: glyphClipEdges,
                            fade: glyphFade
                        ))
                        marks.append(0)
                    }
                }
                let plainParagraphs = labelParagraphBox != nil && elPtr.pointee.hasPlainParagraphBytes(resolvedText)
                let wordFadeMask = ((elPtr.pointee.elRevealWordFade ?? -1) >= 0)
                    ? wordRevealStore.mask(for: nid, text: resolvedText.displayedText, shaped: shaped,
                                           textSystem: textSystem, pixelScale: scale, now: revealClock,
                                           identityBytes: plainParagraphs)
                    : nil
                if !isTextFlightTarget, !elPtr.pointee.textDecorations.isEmpty {
                    let stretch = SIMD2(sc.x, sc.y) * (scale / max(shapeScale, 1e-5))
                    textSystem.paintStyledLines(
                        elPtr.pointee.displayTextDecorations(nil), in: shaped, spans: resolvedText.spans,
                        content: resolvedText.displayedText, caseMap: resolvedText.caseMap,
                        defaultColor: defaultTextColor, fontSize: resolvedText.style.size, shapeScale: shapeScale,
                        origin: restOrigin, glide: glideOffset, stretch: stretch, opacity: localOpacity,
                        srgb: srgbBlend, clip: glyphClipEdges, fade: glyphFade,
                        reveal: wordFadeMask == nil ? nil : wordRevealStore.phases[nid]?.fade, now: revealClock
                    ) { line in
                        instances.append(line)
                        marks.append(0)
                    }
                }
                let labelHasParagraphs = labelParagraphBox?.paragraphs != nil
                if retainedBand != nil {
                    noteRetainedTextBand(effRect, clip: activeClip, lower: visibleMinY, upper: visibleMaxY,
                                         waiting: labelParagraphBox?.paragraphs?.waiting == true)
                }
                let labelGlyphs: [PositionedGlyph]
                var paragraphPlan: ParagraphDraws.Plan?
                if isTextFlightTarget {
                    labelGlyphs = []
                } else if let pBox = labelParagraphBox, let paragraphs = pBox.paragraphs {
                    let ls = paragraphs.scale
                    let rowPad = 2.0 * emPt * ls + 2.0 / max(1e-4, scale)
                    let rows: (Float, Float) = (!isRotatedScope && abs(sc.y) > 1e-4)
                        ? (
                            (((max(glyphClipEdges.y, retainedBand?.y ?? glyphClipEdges.y) - textBleed) / scale - textTop) / sc.y) * ls - rowPad,
                            (((min(glyphClipEdges.w, retainedBand?.w ?? glyphClipEdges.w) + textBleed) / scale - textTop) / sc.y) * ls + rowPad
                        )
                        : (-Float.infinity, Float.infinity)
                    if paragraphs.waiting { textRows[nid] = rows }
                    // Paragraphs are independent layouts. A fading suffix needs byte
                    // lookups, but already settled prefixes keep their exact masks.
                    if plainParagraphs, retainingPass, !isExiting, !isRotatedScope,
                       !inCacheScope, slide == nil, !forceScaled, sc.x == 1, sc.y == 1,
                       glide == .zero, raster == nil, motionRasterGlyphs == nil, outlineMode == nil, !lcdMask,
                       pressTint.frac == 0, selectionInk == nil, linkInks.isEmpty, browseFocusPath != nodePath,
                       shaped.elided == nil, elPtr.pointee.textGradientSpec == nil, !elPtr.pointee.hasGlyphEffects,
                       elPtr.pointee.textHighlights?.contains(where: { $0.fg != nil }) != true,
                       emPt * scale <= 384, paragraphDraws?.enabled != false {
                        if paragraphDraws == nil { paragraphDraws = ParagraphDraws() }
                        paragraphPlan = ParagraphDraws.Plan(paragraphs, inks: compactInks ?? pBox.spanInks, rows: rows,
                                                          system: textSystem, reveal: revealPhase)
                        labelGlyphs = []
                    } else {
                        labelGlyphs = paragraphs.glyphs(top: rows.0, bottom: rows.1, using: textSystem, inks: compactInks ?? pBox.spanInks)
                    }
                } else {
                    labelGlyphs = shaped.glyphs
                }
                // `El.textGradient` / `El.textStroke` / `El.textShadow` (Render/TextFxPaint.swift).
                let labelGlyphEffects = elPtr.pointee.hasGlyphEffects
                let canRetain = retainingPass && !isExiting && slide == nil && restsExact && !labelHasParagraphs && !forceScaled && !isRotatedScope && !inCacheScope
                    && glide == .zero && raster == nil && outlineMode == nil && !lcdMask
                    && inkMode == textSystem.smoothing && motionRasterGlyphs == nil
                    && pressTint.frac == 0 && selectionInk == nil && browseFocusPath != nodePath
                    && elPtr.pointee.advanceInRun == nil && !resolvedText.isSecure && elPtr.pointee.textHighlights == nil
                    && wordFadeMask == nil && linkInks.isEmpty && !labelGlyphs.isEmpty
                    && !shaped.lineGlyphRanges.isEmpty
                    && labelTextGradient == nil && !labelGlyphEffects
                let runInk = premulSIMD4(defaultTextColor, opacity: localOpacity, srgb: srgbBlend)
                let visible = SIMD4<Float>(glyphClipEdges.x, shownY0, glyphClipEdges.z, shownY1)
                let emitResets = textSystem.glyphAtlas.resets
                let emitKey = canRetain ? textSystem.emitKeyGlobal() : 0
                // A fresh callback can dirty the element without changing any glyph.
                // Replay validates the shaped run, spans, ink, pens and atlas below.
                var retained = canRetain && (sameLabelCommit || adjacentLabelCommit)
                    ? labelDraws.removeValue(forKey: nid) : nil
                let replayStart = instances.count
                let reused = retained?.replay(
                    shaped: shaped, spans: resolvedText.spans, at: restOrigin, clip: glyphClipEdges, fade: glyphFade, visible: visible,
                    ink: runInk, opacity: localOpacity, baseline: shaped.lineBaselinesPx.first, scale: scale, smoothing: inkMode, srgb: srgbBlend, atlas: textSystem.glyphAtlas,
                    textEpoch: emitKey, into: &instances, marks: &marks, fixups: &glyphFixups
                ) == true
                if reused, let count = retained?.draws.count, retained?.containsAllGlyphs == true {
                    retained?.clippedTo = instances.count - replayStart == count ? nil : visible
                }
                if canRetain && publishHitGeometry {
                    if reused { paintKeepLastKept += 1 } else { paintKeepLastMisses += 1 }
                }
                if reused && !verifyPaintKeep {
                    labelBudget.keep(retained, for: nid, in: &nextLabelDraws)
                } else {
                    #if DEBUG
                    // Replay is isolated to these three buffers. Roll it back
                    // before generating the verification draw into the frame.
                    let expected = reused ? Array(instances[replayStart...]) : []
                    let pages = glyphFixups.suffix(expected.count).map(\.page)
                    instances.removeLast(expected.count)
                    marks.removeLast(expected.count)
                    glyphFixups.removeLast(expected.count)
                    #endif
                    let firstDraw = instances.count
                    let firstFixup = glyphFixups.count
                    let firstImageFixup = imageFixups.count
                    let run: (glyphs: ArraySlice<PositionedGlyph>, first: Int)
                    if publishHitGeometry, !freshRaster, let replayBox, !labelGlyphs.isEmpty,
                       !resolvedText.isSecure, !isRotatedScope, !labelGlyphEffects,
                       sc.y > 1e-4, raster == nil, glide == .zero {
                        run = textSystem.glyphCache.paintedBand(
                            shaped, owner: replayBox, keep: .cached,
                            top: (visibleMinY - restOrigin.y) / (sc.y * scale),
                            bottom: (visibleMaxY - restOrigin.y) / (sc.y * scale),
                            resets: emitResets
                        )
                    } else {
                        run = (labelGlyphs[...], 0)
                    }
                    var culledGlyphs = labelGlyphs.count - run.glyphs.count
                    // A whole, ordinary run can move through a viewport without
                    // emitting glyphs again. Preserve off-clip masks separately
                    // so they never enter the visible command stream.
                    let captureCulled = canRetain && !reused && culledGlyphs == 0
                        && !lcdLayout.isSubpixel && labelBudget.admits(labelGlyphs.count)
                    var omitted: [(at: Int, draw: RetainedLabelDraws.Draw)] = []
                    var fxGlyphs: [(glyph: PositionedGlyph, rect: SIMD4<Float>, alpha: Float)] = []
                    let gradSampler = labelTextGradient.flatMap { grad in
                        TextGradientSampler(grad, box: SIMD4<Float>(
                            boxLeft * scale - glideOffset.x, restY,
                            max(drawnInnerW, shaped.size.x * sc.x) * scale, max(drawnInnerH, shaped.size.y * sc.y) * scale
                        ), srgb: srgbBlend)
                    }
                    var runBounds = SIMD4<Float>(.infinity, .infinity, -.infinity, -.infinity)
                    let baselines = (restsExact && !labelHasParagraphs) ? TextBoxGeometry.roundedBaselines(originYPx: restOrigin.y, shaped: shaped) : []
                    let exactPlacement = (!freshRaster || isolatedTarget != nil) && !labelHasParagraphs
                        && (restsExact || raster != nil)
                    let placements = TextBoxGeometry.GlyphPlacementBatch(shaped: shaped, atlas: textSystem.glyphAtlas,
                                                                         exact: exactPlacement)
                    defer { placements?.finish() }
                    var baselineLine = 0
                    let paragraphPaint = ParagraphDraws.Paint(
                        origin: restOrigin, visible: visible, clip: glyphClipEdges, fade: glyphFade,
                        ink: runInk, opacity: localOpacity, scale: scale, smoothing: inkMode,
                        srgb: srgbBlend, epoch: textSystem.textEpoch
                    )
                    for pieceIndex in 0..<(paragraphPlan?.pieces.count ?? 1) {
                        let pieceStart = instances.count, fixupStart = glyphFixups.count
                        #if DEBUG
                        var checkedParagraph: ParagraphDraws.Verification?
                        #endif
                        let piece: ParagraphDraws.Piece?
                        let glyphs: ArraySlice<PositionedGlyph>
                        if let plan = paragraphPlan {
                            let paragraph = plan.pieces[pieceIndex]
                            piece = ParagraphDraws.Piece(node: nid, paragraph: paragraph, plan: plan)
                            if let piece, paragraphDraws?.replay(
                                piece, paint: paragraphPaint, atlas: textSystem.glyphAtlas, into: &instances,
                                marks: &marks, fixups: &glyphFixups
                            ) == true {
                                if !verifyPaintKeep { continue }
                                #if DEBUG
                                checkedParagraph = ParagraphDraws.Verification(
                                    start: pieceStart, fixupStart: fixupStart, instances: &instances,
                                    marks: &marks, fixups: &glyphFixups
                                )
                                #endif
                            }
                            glyphs = plan.layout.glyphs(of: paragraph, inks: plan.inks)[...]
                        } else {
                            piece = nil
                            glyphs = run.glyphs
                        }
                        for (offset, glyph) in glyphs.enumerated() {
                            let index = run.first + offset
                            let wordAlpha = wordFadeMask?.alpha(for: glyph) ?? 1.0
                            let gAlpha = localOpacity * wordAlpha
                            if gAlpha <= 0.0005 { continue }
                            let (gq, positioned) = TextBoxGeometry.paintGlyph(
                                glyph, index: index, shaped: shaped, origin: restOrigin, scale: SIMD2<Float>(sc.x, sc.y), pixelScale: scale,
                                restsExact: restsExact && !labelHasParagraphs, baselines: baselines, line: &baselineLine, atlas: textSystem.glyphAtlas,
                                raster: labelHasParagraphs ? nil : raster, placements: placements
                            )
                            var placement = positioned
                            if outlineGlide {
                                placement.x += glide.x
                                placement.y += glide.y
                            }
                            // A device-aligned glyph can pick up a few ulps converting
                            // back from points. Keep those pixels integral across slides.
                            if slide != nil, abs(placement.x - placement.x.rounded()) < 1.0 / 256 {
                                placement.x = placement.x.rounded()
                            }
                            if labelGlyphEffects { fxGlyphs.append((gq, placement, gAlpha)) }
                            let culled = !isRotatedScope && (placement.y + placement.w < shownY0 || placement.y > shownY1 ||
                                placement.x + placement.z < glyphClipEdges.x || placement.x > glyphClipEdges.z)
                            if let slide {
                                let edges = SIMD4(placement.x, placement.y, placement.x + placement.z, placement.y + placement.w)
                                slide.glyphs.append((edges, !culled))
                            }
                            if culled {
                                culledGlyphs += 1
                                if !captureCulled || !gq.canPackForReplay || gq.hasLCDMask { continue }
                            }
                            if canRetain {
                                runBounds.x = min(runBounds.x, placement.x)
                                runBounds.y = min(runBounds.y, placement.y)
                                runBounds.z = max(runBounds.z, placement.x + placement.z)
                                runBounds.w = max(runBounds.w, placement.y + placement.w)
                            }
                            let glyphBaseColor = selectionInk?.color(for: glyph) ?? linkInkColor(for: glyph, ranges: linkInks) ?? gq.color.map { applyPressColor(pressTint.color, to: $0, frac: pressTint.frac) } ?? defaultTextColor
                            let gcol = premulSIMD4(glyphBaseColor, opacity: gAlpha, srgb: srgbBlend)
                            if culled {
                                let sample = textSystem.glyphMask(for: gq, premultipliedInk: gcol, encoded: srgbBlend, mode: inkMode)
                                omitted.append((index, .init(rect: placement, uv: sample.uv, fill: gcol,
                                                            gamma: sample.gamma, page: sample.page)))
                                continue
                            }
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
                        if let piece {
                            #if DEBUG
                            if let checkedParagraph {
                                if checkedParagraph.matches(instances[pieceStart...], glyphFixups[fixupStart...]) {
                                    continue
                                }
                                paintKeepMismatch(nid, "paragraph")
                            }
                            #endif
                            paragraphDraws?.store(
                                piece, paint: paragraphPaint, glyphs: glyphs, resets: emitResets,
                                atlas: textSystem.glyphAtlas, instances: instances[pieceStart...],
                                fixups: glyphFixups[fixupStart...]
                            )
                        }
                    }
                    if labelGlyphEffects, !fxGlyphs.isEmpty {
                        let draws = textEffectDraws(stroke: elPtr.pointee.textStrokeSpec, shadows: elPtr.pointee.textShadowSpecs,
                                                    glyphs: fxGlyphs, pxPerPt: scale * sc.x, srgb: srgbBlend,
                                                    clip: glyphClipEdges, fade: glyphFade)
                        spliceTextFx(draws, at: firstDraw, glyphFixupStart: firstFixup, imageFixupStart: firstImageFixup, forceScaled: forceScaled)
                    }
                    #if DEBUG
                    if reused, expected.elementsEqual(instances[firstDraw...]),
                       pages.elementsEqual(glyphFixups[firstFixup...].map(\.page)) {
                        labelBudget.keep(retained, for: nid, in: &nextLabelDraws)
                    } else if reused {
                        paintKeepMismatch(nid, "glyph")
                    }
                    #endif
                    let emitted = labelGlyphs.count - culledGlyphs
                    if !reused, canRetain, emitted > 0, !textSystem.glyphAtlas.missedThisFrame,
                       labelBudget.admits(emitted), instances.count - firstDraw == emitted,
                       glyphFixups.count - firstFixup == emitted,
                       !lcdLayout.isSubpixel,
                       labelGlyphs.allSatisfy({ !$0.hasLCDMask }),
                       instances[firstDraw...].allSatisfy({ $0.params.y == KIND_GLYPH && $0.radii.x == 0 && $0.radii.w == 0 }) {
                        // Reuse a superseded run's storage if the previous frame
                        // owns it uniquely. Copies held by observers remain valid.
                        var draws = retained?.draws ?? []
                        var pages = retained?.pages ?? []
                        retained = nil
                        let full = omitted.count == culledGlyphs
                        let count = full ? labelGlyphs.count : emitted
                        draws.removeAll(keepingCapacity: draws.capacity <= max(16, count * 2))
                        pages.removeAll(keepingCapacity: pages.capacity <= max(8, count * 2))
                        draws.reserveCapacity(count)
                        if full && !omitted.isEmpty {
                            var clipped = 0, visibleIndex = firstFixup
                            for i in 0..<count {
                                if clipped < omitted.count && omitted[clipped].at == i {
                                    let draw = omitted[clipped].draw
                                    draws.append(draw)
                                    pages.insert(draw.page)
                                    clipped += 1
                                } else {
                                    let fixup = glyphFixups[visibleIndex]
                                    draws.append(.init(instance: instances[fixup.index], page: fixup.page))
                                    pages.insert(fixup.page)
                                    visibleIndex += 1
                                }
                            }
                        } else {
                            for fixup in glyphFixups[firstFixup...] {
                                draws.append(.init(instance: instances[fixup.index], page: fixup.page))
                                pages.insert(fixup.page)
                            }
                        }
                        let baseEm = max(resolvedText.style.size, resolvedText.style.resolvedLineHeight)
                        let maxEm = resolvedText.spans?.reduce(baseEm) { max($0, $1.size ?? baseEm) } ?? baseEm
                        let margin = max(16.0, 2.0 * maxEm * scale + 4.0)
                        let lead = RetainedLabelDraws.bandPenLead(shaped: shaped, lineRange: 0..<shaped.lineGlyphRanges.count, scale: scale)
                        let ltrUnindented = !resolvedText.style.hasOutdent
                            && !shaped.primaryIsRTL
                            && elPtr.pointee.textStyle.align == .leading
                        let maxEmPx: Float = lcdLayout.isSubpixel ? 128.0 : 384.0
                        let complete = textSystem.glyphAtlas.pageCount < GlyphAtlas.maxOverflowPages
                            && maxEm * scale <= maxEmPx
                            && textSystem.glyphAtlas.pagesAreIntact(pages, since: emitResets)
                            && textSystem.emitKeyGlobal() == emitKey
                        let replacement = RetainedLabelDraws(
                            source: .init(shaped, spans: resolvedText.spans, textEpoch: emitKey),
                            origin: restOrigin, bounds: runBounds,
                            margin: margin, lead: lead, ltrUnindented: ltrUnindented, complete: complete,
                            ink: runInk, opacity: localOpacity, baseline: shaped.lineBaselinesPx.first, scale: scale,
                            smoothing: inkMode, srgb: srgbBlend, pages: pages, resets: emitResets, draws: draws,
                            clippedTo: culledGlyphs == 0 ? nil : visible, containsAllGlyphs: full
                        )
                        labelBudget.keep(replacement, for: nid, in: &nextLabelDraws)
                    }
                }
                if !isTextFlightTarget && !resolvedText.isSecure && !elPtr.pointee.inheritsSecureText && !combinedHighlights.isEmpty {
                    TextHighlightPainter.carets(combinedHighlights, text: resolvedText.displayedText,
                        shaped: shaped, system: textSystem, origin: Vec2(textLeft, textTop), transform: sc,
                        layoutScale: shapeScale, pixelScale: scale, glide: glideOffset.x) { bar, color in
                        if bar.visible(inEdges: glyphClipEdges) {
                            instances.append(RenderInstance(rect: bar.rect, radii: SIMD4(repeating: bar.radius),
                                fill: premulSIMD4(color, opacity: localOpacity, srgb: srgbBlend),
                                params: SIMD4(0, KIND_RECT, 0, 1), clip: glyphClipEdges, fade: glyphFade))
                            marks.append(0)
                        }
                    }
                }
                if !isExiting && !isTextFlightTarget && !resolvedText.isSecure && browseFocusPath == nodePath,
                   let (drawn, ink, _, geometry, caretAlpha) = browseCaretPaint(on: nodePtr.pointee, shaped: shaped,
                        origin: Vec2(textLeft, textTop), scale: sc,
                        shapeScale: shapeScale, pixelScale: scale, foreground: defaultTextColor,
                        observed: publishHitGeometry, glide: glideOffset.x, clipEdges: glyphClipEdges) {
                    if publishHitGeometry, let report = newCaptured[myElementIndex] {
                        report.info.caret = geometry
                    }
                    if ink.a > 0 && caretAlpha > 0 {
                        let start = instances.count
                        let fill = premulSIMD4(ink, opacity: localOpacity * caretAlpha, srgb: srgbBlend)
                        instances.append(RenderInstance(rect: drawn.rect, radii: SIMD4(repeating: drawn.radius),
                            fill: fill, params: SIMD4(0, KIND_RECT, 0, 1), clip: glyphClipEdges, fade: glyphFade))
                        marks.append(0)
                        recordCaretPulse(range: start..<instances.count, ink: ink)
                    }
                }
            }
            @inline(never)
            func finishPaint() {
                if motionRasterGlyphs != nil, !parentInCache, !cacheEligible, unscaled,
                   nodeScaleMotion == .still || (nodeScaleMotion == .moving && abs(nextChildTransform.stillScale - 1) <= 1e-5),
                   !parentIsRotated, !hasOwnTurn, !inFlight, elPtr.pointee.paintGrowthCard == nil {
                    let exact = SIMD4(shifted.left, shifted.top, shifted.right, shifted.bottom) * scale
                    motionPixelProbes[nid] = MotionGatePixelProbe(
                        exact: exact, box: finalPaintedEdges, instances: instances,
                        glyphs: glyphFixups[glyphFixupStartIdx...], icon: elPtr.pointee.iconPayload != nil,
                        masks: motionGlyphMasks, crops: motionGlyphCrops
                    )
                }
                paintHeaderFinishOutlineAndMarks(
                    el: elPtr.pointee,
                    strokeScale: nodePtr.pointee.screenScale.strokeScale(sc),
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
                if loopVisible, commands != nil, let spec = elPtr.pointee.loopingSpec,
                   case let .opacityCycle(curve) = spec.kind, spec.mode == .wrap, let value = loop?.opacity,
                   cyclePaint.slots.last?.node != nid, !isExiting, !hasOwnTurn, !parentIsRotated,
                   !parentInCache, !cacheEligible, !inFlight, !isDissolveScope, !parentIsDissolve,
                   effBlur == 0, outerLayerStarts.isEmpty, cyclePaint.openSlide == nil,
                   brightness == 1, colorMatrix == nil {
                    recordCycleRange(node: nodePtr.pointee, element: myElementIndex, curve: curve, value: value,
                                     opacity: infoOpacity, paint: needsLayer ? paintEffOpacity : localOpacity,
                                     layer: needsLayer, leaf: !hasChildren,
                                     start: needsLayer ? innerLayerStartIdx : boxStart, end: instances.count,
                                     ring: ringStart..<ringEnd, icons: iconsBeforeNode, fill: effBg, border: liveBorderColor ?? presentedBorder)
                }
                if mayPatchOpacity, let commands, !parentInCache, !cacheEligible, !subtreeDynamic, !isExiting,
                   !hasOwnTurn, !parentIsRotated, !inFlight, outerLayerStarts.isEmpty,
                   brightness == 1, colorMatrix == nil, !isDissolveScope, !parentIsDissolve {
                    recordOpacity(commands, node: nodePtr.pointee, element: myElementIndex,
                                  parentOpacity: parentOpacity, ownOpacity: ownOpacity,
                                  layer: needsLayer, leaf: isLeaf, start: needsLayer ? innerLayerStartIdx : boxStart,
                                  end: instances.count, fill: effBg, border: liveBorderColor ?? presentedBorder,
                                  label: opacityLabel)
                }
            }

            if elPtr.pointee.iconPayload != nil || elPtr.pointee._cold?.positionedTextPayload != nil {
                finishPaint()
            } else if let value = edit {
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

            return header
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
            atlasMisses: UInt64,
            subtreeDynamic: Bool,
            layerStartIdx: Int,
            surfaceStartIdx: Int,
            glyphFixupStartIdx: Int,
            imageFixupStartIdx: Int,
            effScale: Float,
            nodePaintHash: UInt64,
            tileViewport: SIMD4<Float>?,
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
                    defaultRingOutline: defaultFocusRingOutline,
                    devRect: rectPx,
                    devRadii: radiiPx,
                    pxScale: scale
                ) {
                    let ring = slantedOutline(overlay.rect, of: rectPx, tangent: elPtr.pointee.slant)
                    instances.append(RenderInstance(
                        rect: ring.rect,
                        radii: SIMD4<Float>(
                            overlay.radii.x >= 0 ? overlay.radii.x : abs(radiiPx.x),
                            overlay.radii.y >= 0 ? overlay.radii.y : abs(radiiPx.y),
                            overlay.radii.z >= 0 ? overlay.radii.z : abs(radiiPx.z),
                            overlay.radii.w >= 0 ? overlay.radii.w : abs(radiiPx.w)
                        ),
                        fill: .zero,
                        border: premulSIMD4(overlay.color, opacity: localOpacity, srgb: srgbBlend),
                        params: SIMD4<Float>(overlay.widthPx, KIND_RECT, 0, 1.0),
                        uv: ring.uv,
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
                        selectionRects.truncate(at: instances.count)
                        cpuOwners?.truncate(at: instances.count)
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
                    } else if instances.count == innerLayerIdx + 1 || textSystem.glyphAtlas.missed != atlasMisses {
                        // An incomplete layer must draw its available content
                        // without publishing that raster for future paints.
                        elSliceRenderState.nodeCaches.removeValue(forKey: nid)
                        residentCacheTracker.evict(nodeId: nid.rawValue)
                    } else {
                        var sig = hashCachedLayerContent(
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
                            imageVersion: imagePacker.samplingVersion(at:),
                            userKey: elPtr.pointee.runtimeExtra(RenderExtrasKey.cacheKey) as? UInt64
                        )
                        let bounds = cachedLayerBounds(
                            SIMD4(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w),
                            instances[(innerLayerIdx + 1)...])
                        let layerGrow = ceilf(3 * layerBlurSigma(instances[innerLayerIdx].params.z))
                        let bx0 = floorf(bounds.x - layerGrow)
                        let by0 = floorf(bounds.y - layerGrow)
                        let bx1 = ceilf(bounds.z + layerGrow)
                        let by1 = ceilf(bounds.w + layerGrow)
                        let cw = max(0, bx1 - bx0)
                        let ch = max(0, by1 - by0)
                        let edges = SIMD4(bx0, by0, bx1, by1)
                        let tileable = tileViewport != nil && layerGrow == 0 &&
                            instances[innerLayerIdx].layerBlend != .plusLighter &&
                            instances[innerLayerIdx].layerBlendMode == .normal && canTileCacheBounds(edges)
                        if !tileable && (cw > 4096 || ch > 4096) {
                            elSliceRenderState.nodeCaches.removeValue(forKey: nid)
                            residentCacheTracker.evict(nodeId: nid.rawValue)
                        } else {
                            // A small layer may be tiled when the remaining
                            // monolithic budget is tight. Include its phase
                            // too, so a later tile never joins an older raster
                            // at a different subpixel position.
                            if tileable {
                                fnvMix(&sig, UInt64(bitPattern: Int64(((rectPx.x - bx0) * 64).rounded())))
                                fnvMix(&sig, UInt64(bitPattern: Int64(((rectPx.y - by0) * 64).rounded())))
                            }
                            if sig == 0 { sig = 1 }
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
                            instances[innerLayerIdx].params.w = 1.0
                            instances[innerLayerIdx].radii = packU64ToFloat4(nid.rawValue)
                            instances[innerLayerIdx].uv = packU64ToFloat4(sig)
                            if residentCacheTracker.coverage(nodeId: nid.rawValue, signature: sig, edges: edges,
                                visible: tileViewport ?? .zero, allowTiles: tileable) != .missing {
                                truncateLayerChildren(signature: sig)
                            }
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
            if cyclePaint.openSlide?.root == nodePtr.pointee.index { cyclePaint.closeOpenSlide(endIndex: instances.count) }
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
                    atlasMisses: h.atlasMisses,
                    subtreeDynamic: subtreeDynamic,
                    layerStartIdx: h.layerStartIdx,
                    surfaceStartIdx: h.surfaceStartIdx,
                    glyphFixupStartIdx: h.glyphFixupStartIdx,
                    imageFixupStartIdx: h.imageFixupStartIdx,
                    effScale: h.effScale,
                    nodePaintHash: h.nodePaintHash,
                    tileViewport: h.tileViewport,
                    elideCache: h.elideCache
                )
                if h.needsLayer, let slot = cyclePaint.slots.last, slot.node == nodePtr.pointee.nodeId,
                   let patch = slot.patch, patch.isolated {
                    patch.length = instances.count - slot.index
                    if cyclePaint.iconSlots.count != patch.iconStart { patch.reason = "a cycle with a nested loop" }
                }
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
            parentBrightness: Float = 1,
            parentColorMatrix: InheritedColorMatrix? = nil
        ) -> Bool {
            if let parentHitScope { hitScopesByDepth[0] = parentHitScope }
            var nextSlot: Int? = rootSlot
            var context = PaintContext(
                clip: parentClip, inert: inheritedInert, groupHover: 0, snap: inheritedSnap, stickyShift: inheritedStickyShift, opacity: parentOpacity, enclosingOpacity: enclosingLayerOpacity,
                transform: inheritedTransform, dissolve: parentIsDissolve, scaleMotion: parentScaleMotion,
                element: parentElementIndex, allowRaised: allowRaised, inCache: parentInCache, rotated: parentIsRotated, hitDepth: 0,
                brightness: parentBrightness, colorMatrix: parentColorMatrix
            )
            var dynamic = false
            // Slots address both mounted and exiting nodes throughout this paint. Retain only
            // traversal state on the heap so deep trees also fit native UI thread stacks.
            while let slot = nextSlot {
                nextSlot = nil
                let nodePtr = slot >= 0 ? (mountedBase! + slot) : (exitBase! + (~slot))
                if !stickyHeaderClips.isEmpty, let headerClip = stickyHeaderClips.removeValue(forKey: slot) {
                    context.clip = headerClip
                }
                // The viewport fill was emitted before the progressive blur
                // scope. Sticky and elevated siblings composite after it.
                if let branch = branches.indices.last, let layer = branches[branch].scrollLayer,
                   branches[branch].context.hitDepth == context.hitDepth,
                   nodePtr.pointee.isSticky || nodePtr.pointee.el.isRaised ||
                    nodePtr.pointee.paintTraits.contains(.anchoredOrModal) || nodePtr.pointee.el._cold?.modalTrap == true {
                    closeScrollFade(layer)
                    branches[branch].scrollLayer = nil
                }
                if hasRaised && !context.allowRaised &&
                    (nodePtr.pointee.el.isRaised || anchorOrder.lifted[nodePtr.pointee.nodeId] != nil || liftedMatch(nodePtr.pointee)) {
                    let savedScope = publishHitGeometry && context.element != nil ? hitScopesByDepth[context.hitDepth] : nil
                    let flight = liftedMatch(nodePtr.pointee) ? context.clip : nil
                    uploadPrefixLimit = min(uploadPrefixLimit, instances.count)
                    collectedRaisedNodes.append((slot, newElements.count, savedScope, flight))
                    dynamic = true
                } else {
                    let savedMark = currentInheritedMark
                    let children = topology.children(at: slot)
                    let nodeId = nodePtr.pointee.nodeId
                    let presented = presentedSlots.isEmpty
                        ? presentedById[nodeId] : frameOut.nodes[presentedSlots[slot]]
                    let loop = loopSamples.isEmpty ? nil : loopSamples[nodeId]?.sample
                    let joinedGrowth = !slice2State.joinedRowsWithoutRevealMask.isEmpty && slice2State.joinedRowsWithoutRevealMask.contains(nodeId)
                    let opensRetained = publishesRetained && slot >= 0 && nodePtr.pointee.el._cold?.retainedLayerSpec != nil
                    if opensRetained {
                        retainedLayerDepth = footers.reduce(0) { count, entry in
                            count + (entry.header.needsLayer ? 1 : 0) + entry.header.outerLayerStarts.count
                        }
                    }
                    let didProject = canProjectGeometry && !opensRetained && presentBridge?.openCapture == nil
                        && nodePtr.pointee.paintTraits.contains(.offscreenGeometry) && !joinedGrowth && loop == nil && presented != nil && nodePtr.pointee.element.withValuePointer { elPtr in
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
                                  nodePtr.pointee.el._cold?.liveRotationBinding == nil,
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
                        let baseTurn = presentedRotation(nodePtr.pointee.el, path: nodePtr.pointee.path,
                                                         base: presented?.rotate ?? authoredTurn)
                        let turn = baseTurn + (isMonoRotIconLeaf ? 0 : (loop?.rotation ?? 0))
                        let nodeBrightness = paintNodeBrightness(nodePtr, parent: context.brightness, inert: context.inert)
                        let nodeMatrix = InheritedColorMatrix.resolve(
                            nodePtr.pointee.el.colorMatrix, parent: context.colorMatrix,
                            smartInvert: systemInvert ? nodePtr.pointee.el._cold?.ignoresInvertColors : nil
                        )
                        // Direct sticky siblings close the scope above. A nested sticky
                        // subtree remains in the stream for the other edges, and is
                        // drawn sharp over only the strips that it is pinned to.
                        var stickyFade: StickyFadeScope?
                        if nodePtr.pointee.isSticky, !paintLayerFilters.layerScrollFadeBlurs.isEmpty,
                           let config = nodePtr.pointee.el.stickyConfig,
                           let layer = branches.last(where: { $0.scrollLayer != nil })?.scrollLayer,
                           !footers[layer.firstFooter...].contains(where: {
                               $0.header.needsLayer || !$0.header.outerLayerStarts.isEmpty
                           }) {
                            var mask: UInt8 = 0
                            if let edge = config.vertical, nodePtr.pointee.enclosingVScrollIndex == layer.viewport {
                                mask |= 1 << edge.fadeSlot
                            }
                            if let edge = config.horizontal, nodePtr.pointee.enclosingHScrollIndex == layer.viewport {
                                mask |= 1 << edge.fadeSlot
                            }
                            if mask != 0 {
                                stickyFade = .init(draw: layer.draw, start: instances.count, mask: mask)
                            }
                        }
                        let firstOwnInstance = instances.count
                        let firstOwnSurface = newSurfaces.count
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
                                    parentElementIndex: context.element, hitDepth: context.hitDepth + 1, parentInCache: context.inCache, parentElided: context.skipRaster, parentIsRotated: context.rotated,
                                    brightness: nodeBrightness, colorMatrix: nodeMatrix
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
                                    parentElementIndex: context.element, hitDepth: context.hitDepth + 1, parentInCache: context.inCache, parentElided: context.skipRaster, parentIsRotated: context.rotated,
                                    brightness: nodeBrightness, colorMatrix: nodeMatrix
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
                        cpuOwners?.record(nodeId, slot: slot, from: firstOwnInstance, to: instances.count,
                                          surface: newSurfaces.count > firstOwnSurface)
                        if let shapePaint, nodePtr.pointee.el._cold?.shapeBuilder?.isVersioned == true,
                           footers.contains(where: { $0.header.needsLayer || !$0.header.outerLayerStarts.isEmpty }) {
                            shapePaint.slots[nodeId]?.inLayer = true
                            shapePaint.slots[nodeId]?.independent = false
                        }
                        // `build.rs`: brightness scales this node's own instances; children compose it.
                        if abs(nodeBrightness - 1) > 1e-6 {
                            applyInstancesBrightness(&instances, from: firstOwnInstance, brightness: nodeBrightness, srgb: srgbBlend)
                        }
                        if let nodeMatrix {
                            applyInstancesColorMatrix(&instances, from: firstOwnInstance, matrix: nodeMatrix.matrix, srgb: srgbBlend)
                            if hasRaised { savedNodeStates[nodePtr.pointee.nodeId]?.colorMatrix = nodeMatrix }
                        }
                        if hasRaised, nodeBrightness != 1 { savedNodeStates[nodePtr.pointee.nodeId]?.brightness = nodeBrightness }
                        let retainedRoot = opensRetained && presentBridge?.openCapture?.nodeIndex == slot
                        if publishesRetained, let bridge = presentBridge, slot >= 0, !bridge.hasBaseStream,
                           let key = nodePtr.pointee.key, key == "thumb" || key == "thumb-slot" || key == "press-strip" || key == "scroll-bar" {
                            bridge.chromePaintSpans.append((nodeId, UInt32(clamping: firstOwnInstance),
                                                            UInt32(clamping: instances.count), h.needsLayer || !h.outerLayerStarts.isEmpty))
                        }
                        if retainedRoot { activateRetainedChildren(retainedCursor(), rootNeedsLayer: h.needsLayer || !h.outerLayerStarts.isEmpty) }
                        var scrollSlot = false
                        if mayPatchScroll, let commands, slot >= 0, h.continueSubtree, !children.isEmpty,
                           !context.inCache, !context.rotated, !context.skipRaster, !h.cacheEligible, !h.needsLayer,
                           !h.hasOwnTurn, !h.subtreeDynamic, h.outerLayerStarts.isEmpty, h.effScale == scale,
                           context.enclosingOpacity == 1, context.snap.rigid == .zero, !context.snap.carriesRigidSnap, context.snap.snapPhasePx == 0 {
                            scrollSlot = beginScrollSlot(commands, node: nodePtr.pointee, element: h.elementIndex,
                                start: instances.count, snap: snap, clip: h.nextChildClip.clipPx, scale: scale)
                        }
                        let slideRoot = cyclePaint.openSlide?.root == slot
                        let needsFooter = h.continueSubtree && (scrollSlot || slideRoot || h.needsFocusRing || h.needsLayer || !h.outerLayerStarts.isEmpty)
                        if (h.continueSubtree || publishHitGeometry), let first = children.first {
                            context = PaintContext(
                                clip: h.nextChildClip, inert: h.nextInert, groupHover: groupHover, snap: snap, stickyShift: stickyShift,
                                opacity: h.continueSubtree ? (h.needsLayer ? 1 : h.effOpacity).clamped(to: 0...1) : 0,
                                enclosingOpacity: h.needsLayer ? context.enclosingOpacity * h.effOpacity : context.enclosingOpacity,
                                transform: h.nextChildTransform, dissolve: h.isDissolveScope, scaleMotion: h.scaleMotion,
                                element: h.elementIndex,
                                allowRaised: !h.continueSubtree || (context.allowRaised && anchorOrder.lifted.isEmpty),
                                inCache: context.inCache || h.cacheEligible,
                                skipRaster: context.skipRaster || h.elideCache != nil,
                                rotated: context.rotated || h.hasOwnTurn,
                                hitDepth: context.hitDepth + 1,
                                brightness: nodeBrightness, colorMatrix: nodeMatrix
                            )
                            if hasSticky, slot >= 0, slot + 1 < mountedCount,
                               flatNodes[slot + 1].isSticky,
                               let rowClip = clipBelowStickyHeader(
                                section: slot, context: context, poses: presentedById,
                                beforeSticky: beforeSticky, scale: scale) {
                                stickyHeaderClips[slot + 1] = context.clip
                                context.clip = rowClip
                            }
                            if retainedRoot, let cap = presentBridge?.openCapture, cap.spec.scroll != nil {
                                // Preserve inner clips. Only the capture's own
                                // scroll viewport is applied by the presenter.
                                context.clip.viewportApplies = false
                                context.clip.clipPx = NO_CLIP
                                context.clip.rectPt = cap.baseBounds.motionRect
                                if cap.earlyFallback == nil { context.clip.roundedMask = nil }
                                if publishHitGeometry { hitScopesByDepth[context.hitDepth].localClip = nil }
                            }
                            var scrollLayer: ScrollFadeLayerScope?
                            if !reducedTransparency, h.continueSubtree, h.elideCache == nil,
                               !context.inCache, !context.skipRaster, snapshotRecorder == nil,
                               nodePtr.pointee.el.scrollFadeStyle.hasBlur,
                               let ramp = computeScrollFadeSpec(for: nodePtr.pointee),
                               let marker = openScrollFadeBlur(nodePtr.pointee, ramp: ramp, clip: &context.clip,
                                                               scale: h.effScale, start: UInt32(instances.count)) {
                                scrollLayer = .init(viewport: slot, start: instances.count, surface: newSurfaces.count,
                                                    firstFooter: footers.count + (needsFooter ? 1 : 0),
                                                    draw: paintLayerFilters.layerScrollFadeBlurs.count - 1)
                                instances.append(marker)
                                marks.append(0)
                            }
                            if needsFooter { footers.append((slot, h)) }
                            // A single child can finish directly in its grandparent when this scope
                            // has no deferred paint, mark restoration, or dynamic cache state.
                            if children.count > 1 || retainedRoot || needsFooter || scrollLayer != nil || stickyFade != nil || currentInheritedMark != savedMark || h.subtreeDynamic {
                                branches.append(PaintBranch(context: context, childEnd: children.endIndex,
                                                            nextChild: children.startIndex + 1, hasFooter: needsFooter, retainedRoot: retainedRoot, scrollLayer: scrollLayer, stickyFade: stickyFade,
                                                            savedMark: savedMark, dynamic: h.subtreeDynamic))
                            }
                            nextSlot = first
                            continue
                        }
                        dynamic = h.subtreeDynamic
                        if needsFooter { finishNode(nodePtr, h, dynamic: dynamic) }
                        if let stickyFade { closeStickyFade(stickyFade) }
                        if retainedRoot { closeRetainedLayer(retainedCursor()) }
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
                    if let layer = parent.scrollLayer {
                        closeScrollFade(layer)
                    }
                    if parent.hasFooter {
                        let footer = footers.removeLast()
                        let fPtr = footer.slot >= 0 ? (mountedBase! + footer.slot) : (exitBase! + (~footer.slot))
                        if mayPatchScroll, let commands, let i = commands.scrolls.indices.last,
                           commands.scrolls[i].viewport == footer.slot, !dynamic {
                            commands.scrolls[i].end = instances.count
                            commands.scrolls[i].last = newElements.count
                        }
                        finishNode(fPtr, footer.header, dynamic: dynamic)
                    }
                    if let stickyFade = parent.stickyFade { closeStickyFade(stickyFade) }
                    if parent.retainedRoot { closeRetainedLayer(retainedCursor()) }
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
                    paintSubtree(root, mountedBase: mountedBase, exitBase: exitBase, parentClip: rootClip, inheritedSnap: rootSnap, inheritedInert: false, parentOpacity: 1.0, inheritedTransform: isolatedRoot, allowRaised: false)
                }
                if !anchorOrder.lifted.isEmpty {
                    collectedRaisedNodes.sort {
                        anchorOrder.rank(renderNode($0.slot).nodeId) < anchorOrder.rank(renderNode($1.slot).nodeId)
                    }
                }
                // The lifted pass reopens parent layers with a different
                // clip. Only the first pass owns reusable command ranges.
                retainingPass = false
                var raisedIndex = 0
                while raisedIndex < collectedRaisedNodes.count {
                    let (slot, offset, savedHitScope, match) = collectedRaisedNodes[raisedIndex]
                    raisedIndex += 1
                    let countBefore = collectedRaisedNodes.count
                    let raisedNode = renderNode(slot)
                    let start = newElements.count
                    var parentHitScope = savedHitScope
                    var flightClip = match
                    var flightSeen: MatchedFlightClip.Seen?
                    if var clip = match {
                        let id = raisedNode.nodeId
                        if launchedFlightIds.contains(id) {
                            let target = clip
                            clip = rootClip
                            if let slot = flightLaunches?.slot(for: id), let pose = presentedById[id] {
                                let travel = paintScene.get(id, Props.TRAVEL) ?? Vec2(1, 1)
                                let slotClip = slot.paint(
                                    currentTop: pose.rect.y, destinationTop: raisedNode.targetRect.y,
                                    height: pose.rect.height, travel: travel, pixels: scale, zoom: 1,
                                    destination: target.clipPx, topWidth: target.fadeWidth.y, topOrigin: target.fadeOrigin.y
                                )
                                clip.clipPx = slotClip.clip
                                clip.fadeWidth = slotClip.width
                                clip.fadeOrigin = slotClip.origin
                                let points = MatchedFlightClip.points(slotClip.clip, scale: scale)
                                let shown = intersectRects(initialClipPt, MatchedFlightClip.rect(points))
                                clip.rectPt = shown
                                flightLaunches?.noteDrawnClip(shown, for: id)
                                clip.fade = packFade(width: clip.fadeWidth, origin: clip.fadeOrigin, clip: clip.clipPx)
                            }
                        } else if unclippedMatchedFlightIds.contains(id) {
                            clip = rootClip
                        } else if raisedNode.el._cold?.interpolateMatchedClip == true, let fid = raisedNode.el.flightId,
                                  let source = committedMatchedByFlightId[fid], source.id == id {
                            let travel = paintScene.get(id, Props.TRAVEL) ?? Vec2(1, 1)
                            flightSeen = MatchedFlightClip.apply(
                                from: source.matchedClip, travel: travel, viewport: viewport, scale: scale,
                                clip: &clip.clipPx, width: &clip.fadeWidth, origin: &clip.fadeOrigin, stops: frameFadeStops
                            )
                            if let carried = flightSeen?.stops, frameFadeStops == .zero { frameFadeStops = carried }
                            let points = MatchedFlightClip.points(clip.clipPx, scale: scale)
                            clip.rectPt = intersectRects(initialClipPt, MatchedFlightClip.rect(points))
                            clip.fade = packFade(width: clip.fadeWidth, origin: clip.fadeOrigin, clip: clip.clipPx)
                            clip.roundedMask = nil
                        }
                        flightClip = clip
                        parentHitScope = RenderHitScope(localClip: clip.rectPt)
                    }
                    var cursor = match == nil ? presentedById[raisedNode.nodeId]?.parent : nil
                    while let pIdx = cursor {
                        orderAboveScratch.append(pIdx)
                        cursor = presentedById[pIdx]?.parent
                    }
                    var reopenedLayers: [(start: Int, surfaceStart: Int)] = []
                    // A second viewport can own the frame-wide curve. Apply
                    // the flight's inherited edges exactly once outside its
                    // content, leaving its descendants free to add new ramps.
                    if let stops = flightSeen?.stops, stops != frameFadeStops, snapshotRecorder == nil,
                       var inherited = flightClip, inherited.clipPx.z > inherited.clipPx.x,
                       inherited.clipPx.w > inherited.clipPx.y {
                        let rect = presentedById[raisedNode.nodeId]?.rect ?? raisedNode.targetRect
                        let bounds = SIMD4(rect.x, rect.y, rect.width, rect.height) * scale
                        var marker = RenderInstance.beginLayer(bounds: bounds, clip: inherited.clipPx).withFadeStops(stops)
                        marker.fade = inherited.fade
                        reopenedLayers.append((instances.count, newSurfaces.count))
                        instances.append(marker)
                        marks.append(0)
                        inherited.clipPx = NO_CLIP
                        inherited.fade = .zero
                        inherited.fadeWidth = .zero
                        inherited.fadeOrigin = NO_CLIP
                        flightClip = inherited
                    }
                    for pIdx in orderAboveScratch.reversed() {
                        guard let st = savedNodeStates[pIdx] else { continue }
                        if let transform = st.layerTransform {
                            let sIdx = instances.count
                            let sfIdx = newSurfaces.count
                            var marker = RenderInstance.beginLayer(
                                bounds: st.rectPx,
                                clip: st.outerTurnClip,
                                spec: LayerSpec(opacity: 1.0, blend: .sourceOver, blur: 0, clipRadius: 0)
                            )
                            marker = marker.withLayerTransform(transform)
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
                    orderAboveScratch.removeAll(keepingCapacity: true)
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
                            parentClip: flightClip ?? raisedParentClip,
                            inheritedSnap: match == nil ? pst.childSnap : rootSnap,
                            inheritedStickyShift: pst.stickyShift,
                            inheritedInert: pst.nextInert,
                            parentOpacity: match == nil ? pst.effOpacity : 1,
                            enclosingLayerOpacity: match == nil ? pst.enclosingLayerOpacity : 1,
                            inheritedTransform: pst.nextChildTransform,
                            parentIsDissolve: pst.isDissolveScope,
                            parentScaleMotion: PaintScaleMotion(rawValue: pst.scaleMotionRaw) ?? .still,
                            parentElementIndex: pst.elementIndex,
                            parentHitScope: parentHitScope,
                            allowRaised: true,
                            // The raised branch paints outside ancestor caches, inside the reopened turns.
                            parentInCache: false,
                            parentIsRotated: pst.childIsRotated,
                            parentBrightness: pst.brightness, parentColorMatrix: pst.colorMatrix
                        )
                    } else {
                        paintSubtree(slot, mountedBase: mountedBase, exitBase: exitBase, parentClip: flightClip ?? rootClip, inheritedSnap: rootSnap, inheritedInert: false, parentOpacity: 1.0, inheritedTransform: isolatedRoot, parentHitScope: parentHitScope, allowRaised: true)
                    }
                    if publishHitGeometry {
                        if let fid = raisedNode.el.flightId, let flightSeen {
                            newSeenMatched[fid]?.matchedClip = flightSeen
                        }
                        raisedRanges.append((offset, start..<newElements.count))
                    }
                    if countBefore != collectedRaisedNodes.count {
                        nestedRaises = true
                        collectedRaisedNodes[raisedIndex...].sort {
                            anchorOrder.rank(renderNode($0.slot).nodeId) < anchorOrder.rank(renderNode($1.slot).nodeId)
                        }
                    }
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
        if flightLaunches != nil {
            stepLaunchClearance(in: newDrawnRectByPath, geometry: newHitGeometries, now: now)
        }
        measureTextFlightDestinations(in: newDrawnRectByPath, at: now)

        forEachTextFlightGlyph(at: now, screenClip: { flightDestinations[$0]?.clip }) { glyph, rect, ink, clip, target in
            let fade = target.flatMap { flightDestinations[$0]?.fade } ?? .zero
            let clipEdges = SIMD4(clip.x, clip.y, clip.x + clip.z, clip.y + clip.w)
            let resolved = supportedOutlineMode(glyph.outlineGroup?.smoothing ?? .systemDefault, moving: true)
            appendTextGlyph(glyph, rect: rect, ink: SIMD4(ink.x * ink.w, ink.y * ink.w, ink.z * ink.w, ink.w),
                            clip: clipEdges, fade: fade, forceScaled: true,
                            outlineMode: resolved?.mode,
                            lcdLayout: resolved?.lcdLayout ?? .none,
                            lcdFilter: resolved?.lcdFilter ?? .box3,
                            styleMode: glyph.outlineGroup?.smoothing)
        }

        // A moving row can cross the pointer on this very frame. Wait
        // for the hover hold and any retained projection before choosing
        // the tooltip, otherwise a passing row owns it for one frame.
        let deferHelp = publishHitGeometry && layoutObservers.hasDrawnHelp &&
            ((publishesRetained && retainedPaint?.pending.isEmpty == false) || hoverHold.held || layoutMoving())
        if publishHitGeometry && !deferHelp {
            paintDrawnHelp(at: now, elements: newElements, geometry: newHitGeometries, rects: newPresentedRects,
                           scales: newPresentedScales, links: newLinkBoxes, instances: &instances,
                           marks: &marks, glyphFixups: &glyphFixups)
        }
        func appendPreview() {
            if !paintingPreview, let preview = drawAppDragPreview(at: now) {
                preview.appendNative(instances: &instances, marks: &marks, surfaces: &newSurfaces,
                                     shaders: &paintElementShaders, filters: &paintLayerFilters, fadeStops: &frameFadeStops)
            }
        }
        if !deferHelp { appendPreview() }
        // Retained extraction needs texel UVs now. Every allocated mask page
        // has the target extent, so we can resolve the base stream without
        // draining pending atlas fills before the tooltip's glyphs are known.
        let earlyPages = deferHelp ? nil : textSystem.glyphAtlas.framePages()
        if !deferHelp { cpuOwners?.masksReady() }
        if motionRasterGlyphs != nil { motionRasterGlyphs = MotionGateRasterGlyphs() }
        func resolveGlyphs(from first: Int, in atlas: GlyphAtlas.PageSnapshot?) {
            guard first < glyphFixups.count else { return }
            let lastPage = (atlas?.bases.count ?? textSystem.glyphAtlas.pageCount) - 1
            let pageSize = textSystem.glyphAtlas.pagePixelSize
            for fix in glyphFixups[first...] where fix.index < instances.count {
                let page = min(Int(fix.page), lastPage)
                let glyphW = Float(atlas?.bases[page].width ?? pageSize.x)
                let glyphH = Float(atlas?.bases[page].height ?? pageSize.y)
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
        }
        resolveGlyphs(from: 0, in: earlyPages)

        for fix in imageFixups where fix.index < instances.count {
            let edges = fix.texelEdges
            instances[fix.index].uv = SIMD4(edges.x, edges.y, edges.z - edges.x, edges.w - edges.y)
        }
        cyclePaint.syncRotationUVs(from: instances)
        var retainedSample: PresentedFrame?
        var explicitPaintOrder: NativePaintOrder<State>? = nil
        var nativeReports: NativeFrameReports<State>? = nil
        if publishHitGeometry {
            self.seenMatchedByFlightId = newSeenMatched
            restoreInteractionHitRects(&newHitGeometries)
            if publishesRetained, presentBridge != nil {
                retainedSample = finishRetainedPaint(instances: &instances, marks: &marks, surfaces: &newSurfaces,
                                                     materials: &materials, elided: &elidedLayers, elements: newElements,
                                                     geometry: newHitGeometries, drawn: newDrawnRectByPath, links: newLinkBoxes)
            }
            publishedSystemMaterials = materials
            publishedMaterialFallbacks = materialFallbacks
            finishSystemMaterials(native: useNativeMaterials)
            // Test against the composited z order, including translated
            // retained content above an otherwise eligible native dot.
            resolveHostDotCycles(instances: &instances, marks: &marks, surfaces: &newSurfaces, elidedLayers: &elidedLayers)
            if !freshRaster { dotPaint.finishKeep() }
            self.publishInteractionGeometry(newHitGeometries)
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
                if !anchorOrder.lifted.isEmpty {
                    raisedRanges.sort { a, b in
                        if a.offset != b.offset { return a.offset < b.offset }
                        let lhs = a.indices.first.map { newElements[$0].slot } ?? Int.max
                        let rhs = b.indices.first.map { newElements[$0].slot } ?? Int.max
                        return lhs < rhs
                    }
                }
                if nestedRaises {
                    // A nested offset belongs to its own parent's emitted
                    // range, so a single insert into the base pass is unsafe.
                    let positions = Self.basePaintPositions(flatNodes)
                    func position(_ index: Int) -> Int {
                        let slot = newElements[index].slot
                        return positions.indices.contains(slot) ? positions[slot] : Int.max
                    }
                    order = newElements.indices.sorted { position($0) < position($1) }
                } else {
                    for (offset, indices) in raisedRanges {
                        order.append(contentsOf: cursor..<offset)
                        order.append(contentsOf: indices)
                        cursor = offset
                    }
                    order.append(contentsOf: cursor..<firstRaised.indices.lowerBound)
                }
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
                elementCount: paintedCount, hasInheritedFlags: hasInheritedFlags, pendingDetails: .native
            )
            nativeReports = NativeFrameReports(
                mounted: flatNodes, exits: exitNodesSnapshot,
                painted: newElements, captured: newCaptured, trailing: [], nativePixelScale: scale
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
        publishPresentedRects(newPresentedRects)
        self.presentedScales = newPresentedScales
        self.drawnRectByPath = newDrawnRectByPath
        self.rectSpringingById = newRectSpringingById
        if let retainedSample {
            projectRetainedHitGeometry(retainedSample)
        } else if deferHelp {
            pickCandidates.invalidate()
            publishDrawnHelp(geometry: hitGeometryByPath, scales: presentedScales, links: linkBoxesByPath,
                             count: newElements.count, nodeAt: { newElements[$0].slot })
        }
        let preHoverLive = (animSources & AnimSource.live) != 0
        if publishHitGeometry {
            publishHoverOrder()
            stepScrollNudges(at: currentTime)
            refreshHoverAfterPaint()
        }
        let glyphAtlas: GlyphAtlas.PageSnapshot
        if let earlyPages {
            glyphAtlas = earlyPages
        } else {
            let first = glyphFixups.count
            paintDrawnHelp(at: now, elements: newElements, geometry: hitGeometryByPath, rects: presentedRectByPath,
                           scales: presentedScales, links: linkBoxesByPath, instances: &instances,
                           marks: &marks, glyphFixups: &glyphFixups, alreadyPublished: true)
            appendPreview()
            glyphAtlas = textSystem.glyphAtlas.framePages()
            cpuOwners?.masksReady()
            resolveGlyphs(from: first, in: glyphAtlas)
        }
        self.surfaces = newSurfaces
        if publishHitGeometry && (nativeViewState != nil || !layoutObservers.nativeViews.isEmpty) {
            collectNativeViewDraws()
        }
        finishSurfaceVideoPaint(surfaceVideo)
        if publishHitGeometry {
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
                // An already running opacity spring was recorded above. A
                // post-paint launch has no matching slot until the next paint.
                if !preHoverLive { cyclePaint.otherDeadline() }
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

        let clear = nativeClear(instances.first, width: widthPx, height: heightPx,
                                publishing: publishHitGeometry && !paintingPreview && !referenceProjection)
        var output = RenderFrame(
            width: widthPx,
            height: heightPx,
            srgbBlend: srgbBlend,
            clearColor: clear,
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
        output.publishGlyphReceipts(glyphAtlas, atlas: textSystem.glyphAtlas)
        output.elidedLayers = elidedLayers
        paintElementShaders = ElementShaderDraw.remap(paintElementShaders, to: output.instances)
        output.elementShaders = paintElementShaders
        paintLayerFilters.remap(to: output.instances)
        output.filters = paintLayerFilters
        output.refreshStickyMarkerHashes()
        if !paintingPreview { imagePacker.publish(into: &output) }
        if publishHitGeometry {
            if let commands, !commands.opacity.isEmpty {
                finishOpacitySlots(commands, instances: output.instances, elements: newElements)
            }
            if let commands, !commands.scrolls.isEmpty {
                finishScrollSlots(commands, instances: output.instances, elements: newElements)
            }
            if !cyclePaint.slots.isEmpty { finishCycleRanges(output.instances, elements: newElements) }
            if !cyclePaint.slides.isEmpty { finishSlides(output.instances, elements: newElements) }
            lastPaintInstanceCount = instances.count
            uploadPrefixTracker.finish(
                &output, paint: paintCount, scale: scale, viewport: SIMD2(viewport.x, viewport.y),
                textEmitKey: textSystem.emitKey(), glyphResets: textSystem.glyphAtlas.resets,
                eligible: retainDraws && !hasPresenceFlights && activeTextFlights.isEmpty
                    && !textSystem.glyphAtlas.missedThisFrame
                    && mismatchesBeforePaint == paintKeepMismatches,
                strict: paintKeepStrict, prefixLimit: uploadPrefixLimit,
                suffixFloor: hasRaised || topology.hasAnchors ? .max : 0, retained: true)
            if glyphFixups.capacity / 4 <= max(64, glyphFixups.count) {
                glyphFixups.removeAll(keepingCapacity: true)
                swap(&glyphFixups, &paintGlyphFixups)
            }
        }
        if publishHitGeometry { presentedFadeStops = frameFadeStops }
        if publishesRetained, presentBridge?.hasBaseStream == true { retainedFrame = output }
        finishVersionedShapeFrame(shapePaint, output: output, eligible: !hasRaised && !hasPresenceFlights &&
            !textSystem.glyphAtlas.missedThisFrame &&
            activeTextFlights.isEmpty && !hasHolds && mismatchesBeforePaint == paintKeepMismatches)
        if updatesLabels {
            swap(&labelDraws, &nextLabelDraws)
            nextLabelDraws.removeAll(keepingCapacity: true)
            swap(&nextLabelDraws, &spareLabelDraws)
            paragraphDraws?.shareBudget(with: labelBudget)
            syncTextQuadGauge(drawBytes: labelBudget.bytes)
        }
        if publishHitGeometry {
            logPaintKeep(enabled: retainDraws)
            if paintCount == 1 || paintCount.isMultiple(of: 16) { syncPaintGauge() }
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
    public func fadeStops() -> SIMD2<Float> { presentedFadeStops }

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
        tilt: Vec2,
        presenceScale: Float,
        turn: Turn?,
        ownOpacity: Float,
        effBlur: Float,
        sc: Vec2,
        scale: Float,
        radiiPt: SIMD4<Float>,
        reportRadius: Float,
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
        scope.presenceScale *= presenceScale
        let effectiveScale = sc.x * scope.presenceScale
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
        let textOverflow = textOutset(el, id: nid, width: effRect.width, scale: sc.x)
        newHitGeometries.record(HitGeometry(
            paintOrder: myElementIndex,
            // The hit box itself is checked separately. Ink such as an
            // inline icon may overflow the layout box into the inherited clip.
            rect: effRect, clipRect: scope.localClip ?? (scope.turn?.inverseBounds(initialClipPt) ?? initialClipPt),
            outerClip: scope.outerClip.map { intersectRects($0, initialClipPt) } ?? initialClipPt,
            turn: scope.turn, opacity: scope.opacity, isExiting: scope.exiting,
            hasVisualBlocker: el.blocksHits(fill: effBg, border: liveBorderColor ?? presentedBorder ?? el.borderColor),
            isInteractiveBlocker: el.blocksInteractiveHits,
            parentScreenClip: parentScreenClip, slant: el.slant, textOutset: textOverflow
        ), at: node.index, path: node.path)
        if el._cold?.nativeView != nil, !infoExiting {
            ensureNativeViews().radii[node.nodeId] = radiiPt
        }
        let reportClip = parentScreenClip ?? (turn == nil ? initialClipPt : nil)
        let infoVisible = reportClip.map { intersectRects(infoRect, $0) } ?? infoRect
        let infoOpacity = scope.opacity
        if hitDepth == hitScopesByDepth.count {
            hitScopesByDepth.append(scope)
        } else {
            hitScopesByDepth[hitDepth] = scope
        }

        var pose: RawPoseNodeData?
        if tilt != .zero || needsPaintPose(node, el: el, rotation: el.rotate, shadows: shadows, growing: growing, inFlight: inFlight) {
            pose = inspectPaintedNode(
                node, el: el, rotation: el.rotate, tilt: tilt, scale: effectiveScale, shadows: shadows,
                liveShadowColor: liveShadowColor, loopAlphaApplied: false, spatialMoving: moving, flightTarget: flightTarget, inFlight: inFlight, growthMoving: growing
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
        let sticky = (el.anchor != nil && !node.isSticky) ? Vec2.zero
            : StickyMath.own(stickyShift, parent: parentShift)
        // Modal isolation belongs to this node's report. Its children can be
        // members of the modal even when their host is blocked.
        let blocked = effInert || node.effectiveInert
        let element = PaintedElement(
            slot: slot, parentIndex: parentElementIndex,
            rect: infoRect, visible: infoVisible,
            opacity: infoOpacity, scale: effectiveScale, blur: infoBlur, radius: reportRadius, fill: effBg,
            liveTextColor: liveTextColor, hover: isExiting ? 0 : (hoverFrac > 0 ? hoverFrac : (hovered ? 1 : 0)),
            press: pressed ? 1 : 0, scrolled: reportedScroll, carried: carried,
            stuckXY: sticky,
            focusAllowed: !blocked, focused: focused, focusVisible: focused && focusVisible,
            inert: blocked || infoExiting, moving: moving, exiting: infoExiting
        )
        newElements.append(element)
        if edit != nil || el.a11yRange != nil || browseFocusPath == node.path {
            newCaptured[myElementIndex] = CapturedElementReport(element.report(node: nodePtr.pointee, pose: pose, edit: edit, nativePixelScale: scale))
        }
        if el.textHighlights != nil {
            let owner = newCaptured[myElementIndex]?.info ?? element.report(node: nodePtr.pointee, pose: rawPoseByPath[node.path], nativePixelScale: scale)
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
        pushedHeader: Bool,
        effRect: MotionRect,
        sc: Vec2,
        scale: Float,
        heightPx: Int,
        shadowsEmpty: Bool,
        focused: Bool
    ) -> BoxCommandKeep.RasterCull? {
        let visible = SIMD2(max(0, clip.y), min(Float(heightPx), clip.w))
        let underHeader = pushedHeader && effRect.bottom * scale <= clip.y
        if underHeader || effRect.bottom * scale < max(0, clip.y) - 2 || effRect.top * scale > min(Float(heightPx), clip.w) + 2 {
            let iconHeight = el.iconPayload.map { max(1, ($0.1 * scale).rounded()) } ?? 0
            let overhang = max(0, (iconHeight - effRect.height * scale) * 0.5)
            let clippedBox = ((underHeader && overhang == 0) || effRect.bottom * scale < max(0, clip.y) - overhang - 2
                || effRect.top * scale > min(Float(heightPx), clip.w) + overhang + 2)
                && el.plainText == nil && el.richSpans == nil && el.advanceInRun == nil
                && el.terminalGridPayload == nil && el.shapes.isEmpty && shadowsEmpty
                && (el.hasOnlyCulledPaintExtras)
                && el.backdropBlur == 0 && el.elOutline == nil
                && !focused && !el.focusable && !el.drawsCustomFocusRing && el.anchor == nil
            if clippedBox {
                return .init(isBox: true, band: visible, scale: scale,
                             limits: SIMD2(visible.x - overhang - 2, visible.y + overhang + 2), padding: 0)
            }
        }
        if sc.y > 0,
           effRect.bottom * scale < max(0, clip.y) || effRect.top * scale > min(Float(heightPx), clip.w),
           el.plainText != nil || el.richSpans != nil,
           el.isTruncateFadeEnabled || (el.textStyle.wrap != .wrap && el.textStyle.maxLines == 0),
           el.liveText == nil, el.advanceInRun == nil, el.pillChips.isEmpty,
           el.iconPayload == nil, el.imagePayload == nil, el.terminalGridPayload == nil, el.shapes.isEmpty, shadowsEmpty,
           el.backdropBlur == 0, !el.drawsCustomFocusRing, el.elOutline == nil,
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
            if outside && el.plainText.map(hasTextLineBreak) != true
                && spans?.contains(where: { $0.pad > 0 || ($0.size ?? 0) > el.textStyle.size || hasTextLineBreak($0.text) }) != true {
                return .init(isBox: false, band: visible, scale: scale,
                             limits: SIMD2(band.lowerY * yScale, band.upperY * yScale), padding: padding)
            }
        }
        return nil
    }

    @inline(never)
    private func paintHeaderResolveCacheAndFade(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        hasChildren: Bool,
        hasLoop: Bool,
        liveTrim: Vec2?,
        baseRadii: SIMD4<Float>,
        radiiPt: SIMD4<Float>,
        interaction: InteractionPaint,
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
        tileViewport: SIMD4<Float>?,
        layerInputs: () -> CacheLayerInputs,
        brightness: Float = 1, colorMatrix: InheritedColorMatrix? = nil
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
                let mag = min(max(0, abs(r)) * sc.x * scale, half)
                return ((isContinuousCorners || r < 0) && mag > 0) ? -mag : mag
            }
            return (boundsClipPx, SIMD4<Float>(resolveCorner(rawR.x), resolveCorner(rawR.y), resolveCorner(rawR.z), resolveCorner(rawR.w)))
        }
        let growthMaskPt: Float? = {
            guard !growthRows.isEmpty, !slice2State.joinedRowsWithoutRevealMask.contains(nid) else { return nil }
            let key = el.foldGlideSpec != nil ? "fold:\(node.path)" : "growth:\(node.path)"
            return growthRows[key]?.signedFeather
        }()
        let fallbackFade: SIMD4<Float>?
        if let reveal = el.growthReveal, el.isStreaming, growthRows["growth:" + node.path] != nil {
            fallbackFade = reveal.authoredFade
        } else {
            fallbackFade = el.clipFade
        }
        let clipFadeLTRB: SIMD4<Float>? = clipSpec?.fadeLTRB
            ?? growthMaskPt.map { SIMD4<Float>(0, 0, 0, $0) }
            ?? fallbackFade
        let ownFadePx: SIMD4<Float>
        if el.clipFadeOnlyWhileMoving && !clipFadeActive(nid) {
            ownFadePx = .zero
        } else if let ltrb = clipFadeLTRB {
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
        let opacityNeedsLayer = effOpacity > 0.001 && ownOpacity > 0.001 &&
            (ownOpacity < 1 || (hasLoop && el.cycleNeedsIsolation)) &&
            (hasChildren || hasOverlappingShape || (el.iconPayload != nil && effBg.a > 0.001))
        let cacheRequested = (el.runtimeExtra(RenderExtrasKey.cacheEnabled) as? Bool) ?? false
        // A shader and a cache use the same marker tag and UV payload.
        // A static shader still owns its own marker, even on a cache hit.
        let inputs = cacheRequested && !hasCutout && el.elementShader == nil ? layerInputs() : CacheLayerInputs(live: true)
        var cacheEligible = !inputs.live
        let effScale = sc.x * scale
        var nodePaintHash: UInt64 = 0xCBF2_9CE4_8422_2325
        if cacheEligible {
            // Integer scrolling translates the complete bitmap. Only a change
            // of subpixel phase can affect the local raster.
            let rigid = inheritedSnap.rigid * scale
            fnvMixFloat(&nodePaintHash, rigid.x - floorf(rigid.x))
            fnvMixFloat(&nodePaintHash, rigid.y - floorf(rigid.y))
            fnvMixFloat(&nodePaintHash, inheritedSnap.snapPhasePx)
            if inheritedSnap.inScroll {
                fnvMix(&nodePaintHash, inheritedSnap.phaseError.bitPattern)
                fnvMix(&nodePaintHash, inheritedSnap.exactPhase.bitPattern)
                fnvMix(&nodePaintHash, UInt64(bitPattern: inheritedSnap.phaseShift))
                fnvMix(&nodePaintHash, inheritedSnap.scrollError.bitPattern)
                fnvMix(&nodePaintHash, inheritedSnap.scrollRigidError.bitPattern)
                if let anchor = inheritedSnap.exactAnchor {
                    fnvMix(&nodePaintHash, anchor.x.bitPattern)
                    fnvMix(&nodePaintHash, anchor.y.bitPattern)
                }
            }
            fnvMixFloat(&nodePaintHash, inheritedSnap.steady.x)
            fnvMixFloat(&nodePaintHash, inheritedSnap.steady.y)
            fnvMixFloat(&nodePaintHash, inheritedSnap.contain.x)
            fnvMixFloat(&nodePaintHash, inheritedSnap.contain.y)
            fnvMixFloat(&nodePaintHash, effBlur)
            fnvMixFloat(&nodePaintHash, effOpacity)
            fnvMixFloat(&nodePaintHash, scale)
            fnvMix(&nodePaintHash, srgbBlend ? 1 : 0)
            fnvMix(&nodePaintHash, inputs.hash)
            fnvMix(&nodePaintHash, hovered ? 1 : 0)
            fnvMix(&nodePaintHash, pressed ? 1 : 0)
            fnvMixFloat(&nodePaintHash, interaction.group)
            fnvMixFloat(&nodePaintHash, interaction.hover)
            fnvMixFloat(&nodePaintHash, interaction.press)
            fnvMix(&nodePaintHash, focused ? 1 : 0)
            if displayGeometryHash != 0 {
                fnvMix(&nodePaintHash, UInt64(displayGeometryHash))
            }
            // `layers.rs` hashes the subtree's composed brightness (`pcold.brightness`).
            if brightness != 1 { fnvMixFloat(&nodePaintHash, brightness) }
            if let colorMatrix {
                for value in colorMatrix.matrix.toArray() { fnvMixFloat(&nodePaintHash, value) }
            }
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
            var edges = SIMD4(rectPx.x, rectPx.y, rectPx.x + rectPx.z, rectPx.y + rectPx.w)
            if let entry = elSliceRenderState.nodeCaches[nid] {
                let ratio = effScale / max(1e-4, entry.rasterScale)
                edges = SIMD4(rectPx.x, rectPx.y, rectPx.x, rectPx.y) + entry.relBounds * ratio
            }
            let width = ceilf(edges.z - edges.x), height = ceilf(edges.w - edges.y)
            cacheEligible = effScale.isFinite && width > 0 && height > 0
                && ((width <= 4096 && height <= 4096) || (tileViewport != nil && canTileCacheBounds(edges)))
        }
        if cacheEligible, var entry = elSliceRenderState.nodeCaches[nid] {
            let sameCommit = (commitGen == entry.commitGen)
            let envSame = abs(scale - entry.envScale) <= 1e-4 && !lastWasSettled
            let scaleDiff = abs(effScale - entry.rasterScale) > 1e-4
            let rawEdges = SIMD4(rectPx.x, rectPx.y, rectPx.x, rectPx.y) + entry.relBounds
            let edges = SIMD4(floorf(rawEdges.x), floorf(rawEdges.y), ceilf(rawEdges.z), ceilf(rawEdges.w))
            let coverage = residentCacheTracker.coverage(nodeId: nid.rawValue, signature: entry.signature,
                edges: edges, visible: tileViewport ?? .zero, allowTiles: tileViewport != nil)
            let samePhase = tileViewport == nil || (rawEdges.x == rawEdges.x.rounded() && rawEdges.y == rawEdges.y.rounded())
            let isResident = coverage != .missing && samePhase
            let eligible = sameCommit && scaleDiff && envSame && coverage == .monolithic
                && !inputs.screenUnits && !entry.isLivePhase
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
            let sameRaster = sameCommit && !scaleDiff && isResident && !entry.isLivePhase
            if (sameRaster || scaleSettling) && entry.paintHash == nodePaintHash && !inputs.checkContent {
                elideCache = (
                    entry.signature,
                    entry.relBounds,
                    scaleDiff ? effScale / max(1e-4, entry.rasterScale) : 1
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
        if el.imagePayload != nil || el.pixelsPayload != nil || el.dotCycleSpec != nil { c += 1 }
        if !el.shadows.isEmpty { c += 1 }
        if (el.plainText?.isEmpty == false) || (el.richSpans?.isEmpty == false) || el.iconPayload != nil { c += 1 }
        return c
    }

    @inline(never)
    private func paintHeaderBoxDecorationsAndEffect(
        canOccludeShadow: Bool,
        boxSnap: PixelSnap.Inherit,
        boxes: BoxCommandKeep?,
        directTurn: RotatedBoxPaint.Turn?,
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
        interaction: InteractionPaint.Box,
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
        loopSample: LoopSampleResult?,
        layerStartIdx: Int,
        useNativeMaterials: Bool,
        now: Double,
        paintStore: AnimationStore,
        surfaceVideo: inout SurfaceVideoPaint,
        newSurfaces: inout [SurfaceDraw],
        materials: inout [MaterialDraw],
        materialFallbacks: inout Set<UInt64>,
        ringStart: inout Int,
        instances: inout [RenderInstance],
        marks: inout [UInt32]
    ) {
        // Record only the decorations. Layers, native materials and animation
        // slots have separate side effects, and never enter a copied span.
        let start = instances.count
        let origin = SIMD2(rectPx.x, rectPx.y)
        var sample: BoxCommandKeep.Sample?
        var shadowBands: [BoxCommandKeep.ShadowSpan] = []
        var clipped: BoxCommandKeep.Culled?
        #if DEBUG
        var keptEmpty = false
        var expected: [RenderInstance]?
        #endif
        defer {
            if let boxes, let clipped {
                if instances.count == start {
                    boxes.recordEmpty(nid, clipped)
                }
                #if DEBUG
                if keptEmpty && instances.count != start { paintKeepMismatch(nid, "empty background") }
                #endif
            }
            if let boxes, let sample, instances.count > start {
                #if DEBUG
                if let expected, !instances[start...].elementsEqual(expected) { paintKeepMismatch(nid, "box") }
                #endif
                boxes.record(nid, sample: sample, at: origin, clip: activeClip,
                             fade: activeFade, commands: instances[start...], bands: shadowBands)
            }
        }
        // A clipped container still establishes a child clip (including
        // rounded corners). Skip only its own decoration pass, and only
        // after a matching pass proved that no commands were emitted.
        if let boxes, hasChildren, canCullToViewport, !needsLayer, outerLayerStartsEmpty,
           effBg.a > 0.001, shadows.isEmpty, el.borderWidth == 0, el.gradient == nil,
           (boundsClipPx.w < max(0, activeClip.y) - 2 || boundsClipPx.y > min(Float(heightPx), activeClip.w) + 2
            || boundsClipPx.z < max(0, activeClip.x) - 2 || boundsClipPx.x > min(Float(widthPx), activeClip.z) + 2),
           el.runtimeExtra("systemMaterial") == nil, el.surfacePayload == nil, effectSpec == nil, blurHole == nil,
           linearGradSpec == nil, radialGradSpec == nil, borderGradSpec == nil, (clipSpec?.soft ?? 0) == 0 {
            let proof = BoxCommandKeep.Culled.background(bounds: boundsClipPx, clip: activeClip, width: widthPx, height: heightPx)
            clipped = proof
            if boxes.keptEmpty(nid, proof) {
                #if DEBUG
                keptEmpty = true
                #endif
                paintKeepLastKept += 1
                if !verifyPaintKeep { return }
            }
        }
        // Shadow bands are re-cut against the current clip on replay.
        if let boxes, !shadows.contains(where: \.isAlphaCast),
           shadows.isEmpty || canOccludeShadow,
           effBg.a > 0.001 || el.borderWidth > 0 || !shadows.isEmpty || el.gradient != nil,
           el.runtimeExtra("systemMaterial") == nil, el.loopingSpec == nil, loopRuntime.tracks[nid] == nil,
           el.surfacePayload == nil, effectSpec == nil, blurHole == nil, !el.focusWithinFlat,
           linearGradSpec == nil, radialGradSpec == nil, borderGradSpec == nil,
           liveGradientTop == nil, liveGradientBottom == nil, interaction.gradientKeep == 1,
           !paintStore.has(nid, Props.BORDER_BOTTOM),
           boundsClipPx.w >= max(0, activeClip.y), boundsClipPx.y <= min(Float(heightPx), activeClip.w),
           boundsClipPx.z >= max(0, activeClip.x), boundsClipPx.x <= min(Float(widthPx), activeClip.z) {
            var inks = shadows
            for index in inks.indices where index < el.shadows.count {
                if let ink = (index == 0 ? liveShadowColor : nil)
                    ?? (index < shadowColorProps.count ? paintStore.get(nid, shadowColorProps[index]).map(Color.init) : nil),
                   ink != inks[index].color { inks[index].color = ink }
            }
            let key = BoxCommandKeep.Sample(
                size: SIMD2(rectPx.z, rectPx.w), radii: radiiPx, scale: scale,
                stretch: sc, opacity: localOpacity, background: effBg,
                border: liveBorderColor ?? presentedBorder ?? el.borderColor,
                softness: clipSpec?.soft ?? 0, srgb: srgbBlend, shadows: inks,
                screenStroke: node.screenScale.nonScalingStrokes)
            sample = key
            if let record = boxes.match(nid, sample: key, damage: node.damage, at: origin,
                                        snap: boxSnap, glides: pixelSnapGlides) {
                paintKeepLastKept += 1
                boxes.replay(record, at: origin, clip: activeClip, fade: activeFade,
                             into: &instances, marks: &marks, bands: &shadowBands)
                if !verifyPaintKeep { return }
                #if DEBUG
                shadowBands.removeAll(keepingCapacity: true)
                expected = Array(instances[start...])
                marks.removeLast(instances.count - start)
                instances.removeSubrange(start...)
                #endif
            } else { paintKeepLastMisses += 1 }
        }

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
            if materials.count < maxNativeMaterials, visibleClipPt.width > 0, visibleClipPt.height > 0,
               materialOpacity > 0.001 {
                var matDraw = MaterialDraw(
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
                if useNativeMaterials {
                    nativeMaterialHole = isContinuous ? -rPx : rPx
                    paintBg = .transparent
                }
                // Windows supplies the theme brush below the UI target.
                // Keep the authored tint in the UI. An opaque fill has no
                // use for a compositor visual or a punched shadow.
                if !useNativeMaterials && tracksWindowsMaterials && effBg.a * materialOpacity < 1 {
                    matDraw.windowsBackdrop = true
                    if windowsAcrylicMaterials { nativeMaterialHole = isContinuous ? -rPx : rPx }
                }
                #if os(Linux)
                // Keep the authored tint above the compositor's blurred
                // background. An opaque fill needs neither a hole nor blur.
                if !useNativeMaterials && windowEffects.wayland.materialsEnabled && effBg.a * materialOpacity < 1 {
                    nativeMaterialHole = isContinuous ? -rPx : rPx
                    if materialOpacity >= WaylandBlurRegionMath.minMaterialOpacity {
                        matDraw.waylandBlurClip = activeClip
                    }
                }
                #endif
                materials.append(matDraw)
            } else if visibleClipPt.width > 0, visibleClipPt.height > 0, materialOpacity > 0.001 {
                materialFallbacks.insert(nid.rawValue)
            }
            if nativeMaterialHole == nil && effBg.a <= 0 && interaction.gradientKeep == 1 {
                let tint = MaterialMath.fallbackFill(material: mat, dark: systemDark)
                paintBg = Color(r: tint.x, g: tint.y, b: tint.z, a: tint.w)
            }
        }

        // 3. Outer drop shadows (`runtime/paint/shadow.rs`)
        // Shadows use local points, including the inherited and animated element scale.
        let shadowScale = scale * sc.x
        let flatFocusWithinShadows = el.focusWithinFlat && !effInert && !isExiting && isFocusWithin(node.path)
        let hasShadows = shadows.contains { !$0.inset && !$0.isAlphaCast }
            && (!el.shadows.isEmpty || hasRetreatingShadows(nid) || el.shadowOutside)
        let castsShadow = hasShadows && nativeMaterialHole == nil && blurHole == nil && (el.attachedSystemMaterial == nil || el.shadowOutside)
        let fillA = castsShadow ? paintBg.a : 0.0
        let solidFill = castsShadow && fillA >= 1.0
        let opaqueForBands = canOccludeShadow && el.slant == 0 && solidFill && localOpacity >= 1.0 && linearGradSpec == nil && radialGradSpec == nil && el.gradient == nil && el.surfacePayload == nil
        let seeThroughFill = castsShadow && (fillA > 0.0 || el.shadowOutside) && fillA < 1.0
        let dimHole: Float? = el.slant == 0 && ((solidFill && localOpacity < 1.0) || seeThroughFill)
            ? clampSignedCornerRadius(shapeRadiiPx, width: rectPx.z, height: rectPx.w)
            : nil
        let shadowHole = nativeMaterialHole ?? blurHole ?? dimHole
        let circularRadiiPx = SIMD4<Float>(abs(shapeRadiiPx.x), abs(shapeRadiiPx.y), abs(shapeRadiiPx.z), abs(shapeRadiiPx.w))

        for (sIdx, sh) in shadows.enumerated() where !sh.inset && !sh.isAlphaCast && (!flatFocusWithinShadows || sIdx >= el.shadows.count) {
            let sp = PixelSnap.quantizePx(sh.spread * shadowScale)
            let dx = PixelSnap.quantizePx(sh.x * shadowScale - sp)
            let dy = PixelSnap.quantizePx(sh.y * shadowScale - sp)
            let sr = SIMD4<Float>(
                rectPx.x + dx,
                rectPx.y + dy,
                max(0, rectPx.z + 2 * sp),
                max(0, rectPx.w + 2 * sp)
            )
            guard sr.z > 0, sr.w > 0 else { continue }
            if canCullToViewport && !needsLayer && outerLayerStartsEmpty && !cacheEligible && sample == nil {
                // An offscreen caster can still cast into the clip. Match the
                // shadow quad's three-sigma pad in *scaled* device pixels.
                let pad = 3 * max(0.5, sh.blur * shadowScale * 0.5) + 2
                if sr.x + sr.z + pad < max(0, activeClip.x)
                    || sr.y + sr.w + pad < max(0, activeClip.y)
                    || sr.x - pad > min(Float(widthPx), activeClip.z)
                    || sr.y - pad > min(Float(heightPx), activeClip.w) { continue }
            }
            let sradii = SIMD4<Float>(
                circularRadiiPx.x > 0 ? max(0, circularRadiiPx.x + sp) : 0,
                circularRadiiPx.y > 0 ? max(0, circularRadiiPx.y + sp) : 0,
                circularRadiiPx.z > 0 ? max(0, circularRadiiPx.z + sp) : 0,
                circularRadiiPx.w > 0 ? max(0, circularRadiiPx.w + sp) : 0
            )
            let shColor = sIdx >= el.shadows.count ? sh.color
                : ((sIdx == 0 ? liveShadowColor : nil) ?? (sIdx < shadowColorProps.count ? paintStore.get(nid, shadowColorProps[sIdx]).map(Color.init) : nil) ?? sh.color)
                .scaleAlpha(shadowLoopAlpha(nid, sIdx))
            guard shColor.a > 0 else { continue }
            let fill = premulSIMD4(shColor, opacity: localOpacity, srgb: srgbBlend)
            let ring = (sh.x == 0 && sh.y == 0)
            let casterRel = SIMD4<Float>(-dx, -dy, rectPx.z, rectPx.w)
            if sh.blur <= 0.0 && (ring || shadowHole == nil) {
                if ring && sp <= 0.0 { continue }
                let crisp = RenderInstance(
                    rect: sr,
                    radii: sradii,
                    fill: ring ? .zero : fill,
                    border: ring ? fill : .zero,
                    params: SIMD4<Float>(ring ? sp : 0.0, KIND_RECT, 0.0, 1.0),
                    uv: .zero,
                    clip: activeClip,
                    fade: activeFade
                )
                if ring {
                    PaintBands.pushRing(into: &instances, marks: &marks, inst: crisp)
                } else if opaqueForBands {
                    let first = instances.count - start
                    PaintBands.pushShadowRel(into: &instances, marks: &marks, inst: crisp,
                                             casterRel: casterRel, radii: shapeRadiiPx)
                    if sample != nil {
                        shadowBands.append(.init(range: first..<(instances.count - start), caster: casterRel))
                    }
                } else {
                    instances.append(crisp)
                    marks.append(0)
                }
                continue
            }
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
                params: SIMD4<Float>(0, KIND_SHADOW, max(0.5, sh.blur * shadowScale * 0.5), 1.0),
                uv: finalUV,
                clip: activeClip,
                fade: activeFade
            )
            if opaqueForBands {
                let first = instances.count - start
                PaintBands.pushShadowRel(into: &instances, marks: &marks, inst: shadowInst, casterRel: casterRel, radii: shapeRadiiPx)
                if sample != nil {
                    shadowBands.append(.init(range: first..<(instances.count - start), caster: casterRel))
                }
            } else {
                instances.append(shadowInst)
                marks.append(0)
            }
        }

        // 4. Background fill, multi-stop gradients, and borders
        let slantUV: SIMD4<Float> = el.slant == 0 ? .zero : SIMD4(el.slant, 0, 0, -1)
        let borderScale: Float = node.screenScale.strokeScale(sc)
        let bwPx = snapBorderWidthPx(borderGradSpec?.width ?? el.borderWidth, scale: scale) * borderScale
        let softEdge = max(0, (clipSpec?.soft ?? 0) * scale)
        let hasSolidBg = paintBg.a > 0.001 && (!canCullToViewport || needsLayer
            || !outerLayerStartsEmpty || cacheEligible
            || (boundsClipPx.w >= max(0, activeClip.y) - 2 - 3 * softEdge
                && boundsClipPx.y <= min(Float(heightPx), activeClip.w) + 2 + 3 * softEdge
                && boundsClipPx.z >= max(0, activeClip.x) - 2 - 3 * softEdge
                && boundsClipPx.x <= min(Float(widthPx), activeClip.z) + 2 + 3 * softEdge))
        let flatDimLinearGradient: Bool = {
            guard interaction.gradientKeep > 0.0005 && el.slant == 0 && hasSolidBg && paintBg.a >= 0.999 && localOpacity < 0.999 else { return false }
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
                uv: slantUV,
                clip: activeClip,
                fade: activeFade
            ))
            marks.append(0)
        }

        if interaction.gradientKeep > 0.0005 {
            let gradientOpacity = localOpacity * interaction.gradientKeep
            if let rGrad = radialGradSpec, let fromAngle = rGrad.conicFromAngle, !rGrad.stops.isEmpty {
                // Conic: `uv` = `[cx, cy, -1, from_angle]` in rect-local device pixels and radians.
                let animatedStops: [GradientStop] = rGrad.stops.prefix(16).enumerated().map { idx, stop in
                    let c = paintStore.get(nid, radialStopProps[idx]).map(Color.init) ?? stop.color
                    return GradientStop(c, at: stop.offset)
                }
                let from = paintConicAngle(fromAngle, node: node, sample: loopSample)
                let uv = SIMD4<Float>(rGrad.center.x * rectPx.z, rGrad.center.y * rectPx.w, -1, from)
                emitStopSpans(
                    stops: animatedStops,
                    rect: rectPx,
                    radii: shapeRadiiPx,
                    uv: uv,
                    clip: activeClip,
                    fade: activeFade,
                    soft: softEdge,
                    opacity: gradientOpacity,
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
                        opacity: gradientOpacity,
                        srgb: srgbBlend,
                        into: &instances,
                        marks: &marks
                    )
                }
            } else if let lGrad = linearGradSpec, !lGrad.stops.isEmpty {
                let ux = sinf(lGrad.angleRadians)
                let uy = -cosf(lGrad.angleRadians)
                let span = max(1e-3, abs(ux) * rectPx.z + abs(uy) * rectPx.w)
                let uv = SIMD4<Float>(ux / span, uy / span, 0, el.slant)
                let colors = lGrad.stops.prefix(16).enumerated().map { idx, stop in
                    let ink = paintStore.get(nid, radialStopProps[idx]).map(Color.init) ?? stop.color
                    return GradientStop(ink, at: stop.offset)
                }
                emitStopSpans(
                    stops: colors,
                    rect: rectPx,
                    radii: shapeRadiiPx,
                    uv: uv,
                    clip: activeClip,
                    fade: activeFade,
                    soft: softEdge,
                    opacity: gradientOpacity,
                    srgb: srgbBlend,
                    into: &instances,
                    marks: &marks
                )
            } else if let grad = el.gradient {
                switch grad {
                case let .linear(authoredTop, authoredBottom, angle):
                    let top = (liveGradientTop ?? authoredTop).scaleAlpha(interaction.gradientKeep)
                    let bottom = (liveGradientBottom ?? authoredBottom).scaleAlpha(interaction.gradientKeep)
                    if el.slant == 0 && abs(cosf(angle)) < 0.05 && borderGradSpec == nil {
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
                            uv: SIMD4<Float>(ux / span, uy / span, 0, el.slant),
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
                        opacity: gradientOpacity,
                        srgb: srgbBlend,
                        into: &instances,
                        marks: &marks
                    )
                }
            }
        }

        let effBorderColor = liveBorderColor ?? presentedBorder ?? (borderGradSpec?.top ?? el.borderColor)
        let movingBottom = paintStore.isAnimating(nid, Props.BORDER_BOTTOM)
        let springingBottom = movingBottom || (paintStore.has(nid, Props.BORDER_BOTTOM) && paintStore.isAnimating(nid, Props.BORDER))
        let topPremul = premulSIMD4(effBorderColor, opacity: localOpacity, srgb: srgbBlend)
        // A settled motion value has passed through OKLab. Use the authored
        // stop at rest to keep its linear RGB bits intact.
        let animatedBottom = movingBottom ? paintStore.get(nid, Props.BORDER_BOTTOM).map(Color.init) : nil
        let borderBottomColor: Color? = (bwPx > 0 && (borderGradSpec != nil || springingBottom))
            ? (animatedBottom ?? borderGradSpec?.bottom ?? el.borderColor)
            : nil
        let borderBottomPremul: SIMD4<Float>? = borderBottomColor.flatMap { c in
            let stop = interaction.tracks.border(c, el)
            let p = premulSIMD4(stop.color, opacity: localOpacity, srgb: srgbBlend)
            return ((borderGradSpec != nil && stop.weight < 1) || p != topPremul) ? p : nil
        }

        let fillPaintedByGrad = radialGradSpec != nil || linearGradSpec != nil || el.gradient != nil
        let hasSurface = el.surfacePayload != nil
        let fillDrawnSeparately = fillPaintedByGrad || hasSurface
        if let (surface, fit) = el.surfacePayload {
            if hasSolidBg && !fillPaintedByGrad {
                instances.append(RenderInstance(
                    rect: rectPx, radii: shapeRadiiPx,
                    fill: premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend), border: .zero,
                    params: SIMD4<Float>(0, KIND_RECT, softEdge, 1), uv: slantUV, clip: activeClip, fade: activeFade
                ))
                marks.append(0)
            }
            surfaceVideo.snapshot(surface, path: node.path)
            let visible = rectPx.x < activeClip.z && rectPx.y < activeClip.w
                && rectPx.x + rectPx.z > activeClip.x && rectPx.y + rectPx.w > activeClip.y
            if visible {
                surfaceVideo.pull(surface, at: now, wallTime: currentTime, waker: waker,
                                  drawnPixels: SurfaceVideoPaint.drawnPixelSize(width: rectPx.z, height: rectPx.w))
                newSurfaces.append(SurfaceDraw(
                    surface: surface.placed(el.surfacePlace, imageFilter: el._cold?.imageFilter),
                    fit: fit, beforeInstance: UInt32(instances.count),
                    rect: rectPx, radii: radiiPx, clip: activeClip, clipFade: activeFade, opacity: localOpacity
                ).withInvertColors(invertColors() && el.smartInvertExempt))
            } else {
                surfaceVideo.unpulled(surface)
            }
        }
        if let overlay = interaction.overlay {
            instances.append(RenderInstance(
                rect: rectPx, radii: shapeRadiiPx, fill: premulSIMD4(overlay, opacity: localOpacity, srgb: srgbBlend),
                params: SIMD4(0, KIND_RECT, softEdge, 1), uv: slantUV, clip: activeClip, fade: activeFade
            ))
            marks.append(0)
        }
        let hasArea = rectPx.z > 0 && rectPx.w > 0
        let hasBorder = hasArea && bwPx > 0 && max(topPremul.w, borderBottomPremul?.w ?? 0) > 0.0005
        let sides = bwPx > 0 ? el.borderSides.map { s in
            SIMD4(snapBorderWidthPx(s.top, scale: scale), snapBorderWidthPx(s.right, scale: scale),
                  snapBorderWidthPx(s.bottom, scale: scale), snapBorderWidthPx(s.left, scale: scale)) * borderScale
        } : nil
        let hasInset = shadows.contains { $0.inset }
        let apart = hasBorder && el.dashedBorder == nil && hasInset
        let dashed = hasBorder && el.dashedBorder != nil
        // A side-specific or gradient border already uses the UV lanes.
        // Paint its leaning background once, then draw the border upright.
        let upright = el.slant != 0 && hasBorder && (sides != nil || borderBottomPremul != nil)
            && el.dashedBorder == nil
        let separateSlant = upright && !fillDrawnSeparately && hasSolidBg
        ringStart = instances.count
        let ring = RenderInstance(
            rect: rectPx, radii: shapeRadiiPx, fill: .zero, border: bwPx > 0 ? topPremul : .zero,
            params: SIMD4(bwPx, borderBottomPremul == nil ? KIND_RECT : KIND_GRADIENT, softEdge, localOpacity),
            uv: borderBottomPremul ?? sides ?? slantUV, clip: activeClip, fade: activeFade
        )
        if (separateSlant || apart || dashed) && hasSolidBg && !fillDrawnSeparately {
            var under = ring
            under.fill = premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend)
            under = BorderPaint.fillUnder(under, shrink: apart)
            if upright || dashed { under.uv = slantUV }
            if under.rect.z > 0 && under.rect.w > 0 {
                instances.append(under)
                marks.append(0)
            }
        }
        if let directTurn {
            RotatedBoxPaint.push(rect: rectPx, radii: radiiPx,
                fill: premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend),
                border: topPremul, width: bwPx, opacity: localOpacity, turn: directTurn,
                clip: activeClip, fade: activeFade, instances: &instances, marks: &marks)
        } else if hasArea && !apart && !dashed && ((hasSolidBg && !fillDrawnSeparately) || hasBorder) {
            let sidesVec = sides ?? .zero
            let fill: SIMD4<Float>
            if fillDrawnSeparately || separateSlant {
                fill = .zero
            } else if el.borderWidth == 0 && bwPx == 0 && sidesVec == .zero {
                fill = plainFill(paintBg, opacity: localOpacity, srgb: srgbBlend)
            } else {
                fill = premulSIMD4(paintBg, opacity: localOpacity, srgb: srgbBlend)
            }
            var rectInst = ring
            rectInst.fill = fill
            if fill == .zero && hasBorder && sides == nil && borderBottomPremul == nil && el.slant == 0 {
                PaintBands.pushRing(into: &instances, marks: &marks, inst: rectInst)
            } else {
                if loopVisible, let spec = el.loopingSpec, case let .opacityCycle(curve) = spec.kind,
                   spec.mode == .wrap, loopRuntime.tracks[nid]?.isActive(at: paintStore.nodeTime(nid)) == true,
                   publishHitGeometry, instances.count == layerStartIdx,
                   !parentInCache, !parentIsRotated, !needsLayer, !hasChildren,
                   !parentScopeTurnPresent,
                   let loopVal = loopSample?.opacity, loopVal > 1e-6,
                   bwPx == 0, sidesVec == .zero, el.slant == 0,
                   el.isPlainCycleDecoration, let stops = curve.paintBounds, curve.frameInterval()?.isFinite != false,
                   (infoOpacity / loopVal) * stops.lowerBound > 0.001,
                   (localOpacity / loopVal) * stops.lowerBound > 0.001,
                   paintBg.a * (localOpacity / loopVal) * stops.lowerBound > 0.000501 {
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
                                      curve: curve, interval: curve.frameInterval())
                }
                instances.append(rectInst)
                marks.append(0)
            }
        }

        // 5. Inset shadows cover the padding box and lie under the ring.
        if hasInset {
            let inner = BorderPaint.insetBox(rectPx, shapeRadiiPx, by: sides ?? SIMD4(repeating: bwPx))
            if inner.rect.z > 0 && inner.rect.w > 0 {
                for (sIdx, sh) in shadows.enumerated() where sh.inset && !sh.isAlphaCast && (!flatFocusWithinShadows || sIdx >= el.shadows.count) {
                    let shColor = sIdx >= el.shadows.count ? sh.color
                        : ((sIdx == 0 ? liveShadowColor : nil) ?? (sIdx < shadowColorProps.count ? paintStore.get(nid, shadowColorProps[sIdx]).map(Color.init) : nil) ?? sh.color)
                        .scaleAlpha(shadowLoopAlpha(nid, sIdx))
                    guard shColor.a > 0 else { continue }
                    instances.append(BorderPaint.insetShadow(
                        sh, fill: premulSIMD4(shColor, opacity: localOpacity, srgb: srgbBlend),
                        inner: inner, scale: shadowScale, clip: activeClip, fade: activeFade
                    ))
                    marks.append(0)
                }
            }
        }
        if apart {
            if sides == nil && borderBottomPremul == nil && el.slant == 0 {
                PaintBands.pushRing(into: &instances, marks: &marks, inst: ring)
            } else {
                instances.append(ring)
                marks.append(0)
            }
        }
        if dashed, let dash = el.dashedBorder {
            instances.append(RenderInstance(
                rect: rectPx, radii: shapeRadiiPx, fill: topPremul, border: borderBottomPremul ?? topPremul,
                params: SIMD4(bwPx, KIND_DASHED, softEdge, 1),
                uv: SIMD4(dash.dash * borderScale * scale, dash.gap * borderScale * scale,
                          paintDashPhase(dash.phase, length: dash.dash + dash.gap, node: node, sample: loopSample) * borderScale * scale, 0),
                clip: activeClip, fade: activeFade
            ))
            marks.append(0)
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
                    el.slant,
                    0
                )
                let effScale = scale * sc.x
                var slotInst = RenderInstance(
                    rect: rectPx,
                    radii: radiiPx,
                    fill: SIMD4<Float>(0, 0, 0, appliesOpacity ? slotOpacity : 1.0),
                    border: packedMark,
                    params: SIMD4<Float>(eff.wantsBackdrop ? 1.0 : 0.0, KIND_EFFECT, eff.bleed * effScale, effScale),
                    uv: eff.data,
                    clip: activeClip,
                    fade: activeFade
                )
                slotInst.applyEffectFallback(eff.fallback, scale: scale, transformScale: sc.x)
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
        node: NodeId, keep: PixelCommandKeep?, el: El<State>,
        rectPx: SIMD4<Float>,
        exactSize: SIMD2<Float>,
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
        let imageFlagsBase: UInt32 = (imageFilterMode == .nearest ? IMAGE_FLAG_NEAREST : 0)
            | (pixelsTintColor != nil ? IMAGE_FLAG_TINT : 0)
            | el.smartInvertImageFlag(invertColors())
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
            let avgSc = (sc.x + sc.y) * 0.5
            let snapWeight: Float = (canSnap && !inFlight)
                ? (1.0 - abs(avgSc - 1.0) * 32.0).clamped(to: 0.0...1.0)
                : 0.0
            if let draw = pixelCommand(
                px, node: node, keep: keep, el: el, box: rectPx, exactSize: exactSize,
                radii: radiiPx, color: imageFillColor, flags: imageFlagsBase, clip: activeClip,
                fade: activeFade, scale: SIMD2(sc.x, sc.y) * scale, snap: snapWeight, visible: visible, at: now
            ) {
                let idx = instances.count
                instances.append(draw.command)
                marks.append(0)
                imageFixups.append((idx, draw.command.uv, draw.size.x, draw.size.y))
            }
        }
    }

    @inline(never)
    private func paintHeaderIcon(
        el: El<State>,
        node: FlatNode,
        nid: NodeId,
        myElementIndex: Int,
        effRect: MotionRect,
        rectPx: SIMD4<Float>,
        exactEdgesPx: SIMD4<Float>,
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
        now: Double,
        paintStore: AnimationStore,
        motionRasterActive: Bool,
        motionGlyphMasks: inout [SIMD3<Float>: Float],
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        glyphFixups: inout [GlyphUVFixup],
        imageFixups: inout [(index: Int, texelEdges: SIMD4<Float>, imgW: Float, imgH: Float)]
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
            let pixels = SIMD2(max(1, Float(entry.pixelSize.x)), max(1, Float(entry.pixelSize.y)))
            let near: (Float) -> Bool = { abs($0 - $0.rounded()) < 1.0 / 512 }
            let aligned = !rotated && !forceFiltered && turn == 0 && near(rect.x) && near(rect.y)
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
                let rotated = parentIsRotated || abs(el.rotate) > 1e-6 || el.hasLayerAffine || el.hasPerspectiveTransform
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
                        mirrored: node.mirroredInRtl,
                        strokeScale: el.iconStrokeScaleValue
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
                mirrored: node.mirroredInRtl,
                strokeScale: el.iconStrokeScaleValue
            ), let baseMip = colorDecoded.mips.first {
                if hasRotLoop && !loopRuntime.held(nid, reducedMotion: reducedMotion) {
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
                    fill: SIMD4<Float>(repeating: min(1, max(0, iconColor.a * localOpacity))),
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
                    mirrored: node.mirroredInRtl,
                    strokeScale: el.iconStrokeScaleValue
                )
                let col = premulSIMD4(iconColor, opacity: localOpacity, srgb: srgbBlend)
                let pw = Float(placed.pixelSize.x)
                let ph = Float(placed.pixelSize.y)
                let rotated = parentIsRotated || abs(el.rotate) > 1e-6 || el.hasLayerAffine || el.hasPerspectiveTransform
                let baseTurn = paintStore.get(nid, Props.ICON_TURN) ?? el.iconRotation
                let rotating = hasRotLoop && !loopRuntime.held(nid, reducedMotion: reducedMotion)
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

    }

    @inline(never)
    private func paintHeaderFinishOutlineAndMarks(
        el: El<State>,
        strokeScale: Float,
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
            defaultRingOutline: defaultFocusRingOutline,
            devRect: rectPx,
            devRadii: radiiPx,
            pxScale: scale
        ) : nil
        if let ol = outline, focusOverlay == nil, localOpacity > 0.0005 {
            let avgScale = strokeScale
            if let og = ShellSliceRenderHelpers.resolvedOutlineGeometry(
                outline: ol,
                devRect: rectPx,
                devRadii: radiiPx,
                pxScale: scale,
                avgScale: avgScale
            ) {
                let ring = slantedOutline(og.rect, of: rectPx, tangent: el.slant)
                instances.append(RenderInstance(
                    rect: ring.rect,
                    radii: og.radii,
                    fill: .zero,
                    border: premulSIMD4(ol.color, opacity: localOpacity, srgb: srgbBlend),
                    params: SIMD4<Float>(og.widthPx, KIND_RECT, 0, 1.0),
                    uv: ring.uv,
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
        var presenceScale: PresenceScale?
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
        var reportRadius: Float
        var radiiPx: SIMD4<Float>
        var visibleClipPt: MotionRect
        var isExiting: Bool
        var hovered: Bool
        var pressed: Bool
        var pressTint: (color: Color?, frac: Float)
        var focused: Bool
        var effBg: Color
        var box: InteractionPaint.Box
        var clipRadiiPt: SIMD4<Float>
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
        var nextChildClip: RenderClipState
        var effectEmitted: Bool
        /// `(angle, pivot px)` when a pure shape leaf turns directly without a turned layer (`8fd139591`).
        var directShapeTurn: (angle: Float, pivot: SIMD2<Float>)? = nil
    }

    @inline(never)
    private func paintHeaderResolveGeometryAndStyle(
        nodePtr: UnsafePointer<FlatNode>,
        inFlight: Bool,
        allowPresenceScale: Bool,
        isolatedRoot: Bool,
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
        let subtreeDynamic = loop != nil || el.surfacePayload != nil
            || el.runtimeExtra(RenderExtrasKey.effectSpec) != nil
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
        var liveSpatialMoving = false
        var ownLiveScaleMoving = false
        for b in el.liveBindings {
            let lnid = NodeId.hash("live:\(node.path):\(b.target)")
            // Track geometry in the same pass that samples it. Drawn-layout
            // observers and pose inspection both consume this information.
            switch b.target {
            case .rotation, .rotateY, .rotateX:
                liveSpatialMoving = liveSpatialMoving || paintLiveStore.isMoving(lnid, Props.ROTATE) || isLinearTweenActive(b.source)
            case .width, .height:
                liveSpatialMoving = liveSpatialMoving || paintLiveStore.isMoving(lnid, b.target.sizeProp) || isLinearTweenActive(b.source)
            case .widthFrac, .heightFrac:
                liveSpatialMoving = liveSpatialMoving || paintLiveStore.isMoving(lnid, Props.UNIFORM_SCALE) || isLinearTweenActive(b.source)
            case .scale:
                ownLiveScaleMoving = paintLiveStore.isMoving(lnid, Props.SCALE) || isLinearTweenActive(b.source)
                liveSpatialMoving = liveSpatialMoving || ownLiveScaleMoving
            case .offset:
                liveSpatialMoving = liveSpatialMoving || paintLiveStore.isMoving(lnid, Props.OFFSET) || isLinearTweenActive(b.source)
            case .rect:
                liveSpatialMoving = liveSpatialMoving || paintLiveStore.isMoving(lnid, Props.RECT) || isLinearTweenActive(b.source)
            default: break
            }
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
        var pinh: PresentedTransform
        var inheritedSnap = snap
        inheritedSnap.grow(growthSnapOffsetY(for: node))
        var anchorScaleMotion: PaintScaleMotion = .still
        var anchorMoving = false
        if let a = el.anchor, let anchorNode = anchorLookup(a.key) {
            anchorMoving = newRectSpringingById[anchorNode.nodeId] == true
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
                ownElScale: el.authoredScale,
                hasScaleTrack: anchoredOverlayHasScaleTrack(el, nodeId: nid),
                anchorDrawnRect: anchorRect,
                anchorInheritedZoom: anchorZoom,
                viewport: viewport, windowBounds: anchorWindowBounds(),
                boundaryRect: resolvedBoundary(for: nid) { newPresentedRects[$0.path] }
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
                    || paintStore.isAnimating(aid, Props.PRESS_SCALE)
                    || paintStore.isAnimating(aid, Props.HOVER_SCALE) || paintStore.isAnimating(aid, Props.GROUP_SCALE) {
                    anchorScaleMotion = .moving
                }
            }
        } else {
            pinh = (el.anchor == nil ? inheritedTransform : .identity)
        }
        let loopOffset = loop?.offset ?? .zero
        let pressOff = el._cold?.pressOffset != nil ? pressOffsetValue(for: nid) : .zero
        // syncLoopOffsetsToScene has already included the slide in the presented
        // position. Adding it again would double the sweep and its rounding error.
        let slide = presented != nil && liveRect == nil && elSliceRenderState.loopOffsetSyncedIds.contains(nid)
            ? Vec2.zero : loopOffset
        let lo = Vec2((liveOffset?.x ?? 0) + slide.x + pressOff.x, (liveOffset?.y ?? 0) + slide.y + pressOff.y)
        let effInert = inheritedInert || el.isInert
        let hoverFrac = needsInteractionPrepass ? (nodeHoverFracById[nid] ?? 0) : withUnsafePointer(to: el) { elPtr in
            resolveNodeHoverFrac(nodePtr, elPtr, effInert)
        }
        var ownOpacity: Float
        if needsInteractionPrepass {
            ownOpacity = nodeOwnOpacityById[nid] ?? 1
        } else {
            let groupFactor = hasGroupFades || node.paintTraits.contains(.groupOpacity)
                ? resolveGroupOpacityFactor(nodeId: nid, group: el.groupOpacity, nodePath: node.path,
                                            inheritedGroupFrac: groupHover, sampledRest: paintScene.get(nid, Props.GROUP_REST))
                : 1
            ownOpacity = ((liveOpacity ?? presented?.opacity ?? el.opacity) * groupFactor).clamped(to: 0...1)
            if hasGroupOpacity && (el.opensHoverScope) {
                groupHover = hoverFrac
            }
        }
        if hasSticky, !isExitingSlot, let parent = node.parentIndex,
           el.stickyConfig?.reveal != nil || (node.index == parent + 1 && flatNodes[parent].el.stickyConfig?.fade != nil) {
            ownOpacity *= stickyChildOpacity(node: node, presented: presentedById, store: paintStore)
        }
        let effOpacity = (parentOpacity * ownOpacity).clamped(to: 0...1)
        let effBlur = max(0, liveBlur ?? presented?.blur ?? el.blur)
        let norm = node.anchorAttachNorm ?? el.origin
        let pivot = Vec2(baseRect.x + baseRect.width * norm.x, baseRect.y + baseRect.height * norm.y)
        var ownDx = pinh.dx + lo.x
        var ownDy = pinh.dy + lo.y
        var centre = Vec2(pivot.x + ownDx, pivot.y + ownDy)
        // The subtree target already includes its live offset. Carry the
        // matching untransformed anchor into the child transformation.
        if isolatedRoot { pinh.anchor = centre }
        let centreTo = Vec2(
            pinh.anchorTo.x + (centre.x - pinh.anchor.x) * pinh.scale.x,
            pinh.anchorTo.y + (centre.y - pinh.anchor.y) * pinh.scale.y
        )
        let layerOpacity = ownOpacity * el.elLayerOpacity
        let presenceScale: PresenceScale?
        if allowPresenceScale, let presented, effOpacity > 0.001,
           layerOpacity > 0.001, layerOpacity < 1, effBlur == 0,
           abs(interactionScale(el, id: nid) - 1) <= 1e-5 {
            presenceScale = PresenceScale(factor: presented.scale.x, pivot: centreTo)
        } else { presenceScale = nil }
        let baseScale = presenceScale == nil ? (presented?.scale ?? el.authoredScale) : Vec2(1, 1)
        let baseScNoPress = Vec2(baseScale.x * (loop?.scale ?? 1), baseScale.y * (loop?.scale ?? 1))
        let scaled = liveScale.map { Vec2(baseScNoPress.x * max(0, $0.x), baseScNoPress.y * max(0, $0.y)) } ?? baseScNoPress
        let fit = el.screenFit(node.screenScale, inherited: pinh.scale, own: scaled, inFlight: inFlight)
        let screenText = fit == .text
        if fit == .box {
            // The pivot follows the inherited transform. Carry that movement
            // as translation so descendants snap and rasterize in screen units.
            let shift = Vec2(centreTo.x - centre.x, centreTo.y - centre.y)
            ownDx += shift.x
            ownDy += shift.y
            pinh.dx += shift.x
            pinh.dy += shift.y
            pinh.scale = Vec2(1, 1)
            pinh.stillScale = 1
            pinh.anchor = .zero
            pinh.anchorTo = .zero
            centre = centreTo
            inheritedSnap.rebaseScreenBox(shifted: shift != .zero)
        }
        let ownScNoPress = screenText ? Vec2(1 / pinh.scale.x, 1 / pinh.scale.y) : scaled
        let hoverAndGroup = screenText ? 1 : hoverAndGroupScale(el, id: nid)
        let pressSc = (screenText || el.pressScaleFactor == nil ? 1 : pressScaleValue(for: nid)) * hoverAndGroup
        let ownSc = Vec2(ownScNoPress.x * pressSc, ownScNoPress.y * pressSc)
        let sc = screenText ? Vec2(1, 1) : Vec2(pinh.scale.x * ownSc.x, pinh.scale.y * ownSc.y)
        let scNoPress = screenText ? sc : Vec2(pinh.scale.x * ownScNoPress.x, pinh.scale.y * ownScNoPress.y)
        let hasOwnScaleNoPress = abs(ownScNoPress.x - 1.0) > 1e-5 || abs(ownScNoPress.y - 1.0) > 1e-5
        let hasOwnScale = hasOwnScaleNoPress || abs(ownSc.x - 1.0) > 1e-5 || abs(ownSc.y - 1.0) > 1e-5
        let (anchor, anchorTo) = hasOwnScale ? (centre, centreTo) : (pinh.anchor, pinh.anchorTo)
        let (anchorRest, anchorRestTo) = hasOwnScaleNoPress ? (centre, centreTo) : (pinh.anchor, pinh.anchorTo)
        let extraScrollY = el.layout.scrollAxes.contains(.vertical) ? slice2State.scrollExtraYByPath[node.path] ?? 0 : 0
        // A live rectangle replaces the laid-out frame in its parent's
        // coordinate system. Descendant scene positions still include the
        // original origin, so carry only the replacement delta down the tree.
        let childOriginShift: Vec2
        if let liveRect {
            let authored = presentedRect ?? node.targetRect
            childOriginShift = Vec2(liveRect.left - authored.left, liveRect.top - authored.top)
        } else { childOriginShift = .zero }
        var nextChildTransform = PresentedTransform(
            dx: ownDx + childOriginShift.x,
            dy: ownDy + childOriginShift.y - extraScrollY,
            anchor: anchor,
            anchorTo: anchorTo,
            scale: sc
        )
        let staticOffset = (presented?.rect == nil || liveRect != nil) ? el.offset : .zero
        var shifted = baseRect.offsetBy(Vec2(ownDx + staticOffset.x, ownDy + staticOffset.y))
        el.applyLiveSizeFractions(&shifted, store: paintLiveStore, path: node.path)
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
        var flightLanding: MotionRect?
        if inFlight, let presented, let pose = matchedFlightPose(
            node, current: presented.rect, shift: Vec2(ownDx, ownDy),
            inherited: pinh, ownScale: ownSc, origin: norm
        ) {
            effRect = pose.drawn
            flightLanding = pose.landing
        } else if abs(sc.x - 1.0) > 1e-5 || abs(sc.y - 1.0) > 1e-5 || anchor != anchorTo {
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
                    rectOf: { $0.nodeId == nid ? constraint : beforeSticky[$0.index] ?? $0.targetRect }, recordPin: true
                ).shift
            }
            if stickyShift != .zero {
                effRect = effRect.offsetBy(stickyShift)
            }
            if stickyShift != parentShift, el.anchor == nil || node.isSticky {
                stuckShiftsByPath[node.path] = StickyMath.own(stickyShift, parent: parentShift)
            }
        }
        if el.pressScaleFactor != nil {
            let resting = hoverAndGroup == 1 ? restingRect : MotionRect(
                left: centreTo.x + (restingRect.left - centreTo.x) * hoverAndGroup,
                top: centreTo.y + (restingRect.top - centreTo.y) * hoverAndGroup,
                right: centreTo.x + (restingRect.right - centreTo.x) * hoverAndGroup,
                bottom: centreTo.y + (restingRect.bottom - centreTo.y) * hoverAndGroup
            )
            recordPressRestingHit(path: node.path, rect: resting.offsetBy(stickyShift), clip: parentClipRectPt, turn: el.rotate)
        }
        let ownScaleSpringMoving = presenceScale == nil && paintMotion.unheldScale.contains(nid)
        // A `scale` / `sequence` loop that is playing moves the node's scale (`build.rs` `loop_scale`).
        let ownLoopScaleMoving = loop != nil && (loopRuntime.tracks[nid].map { track in
            let lnow = paintStore.nodeTime(nid)
            return track.scale(at: lnow, reduced: reducedMotion) != nil && track.runs(at: lnow, reducedMotion: reducedMotion)
        } ?? false)
        let effectiveParentScaleMotion = fit == .box ? PaintScaleMotion.still : max(parentScaleMotion, anchorScaleMotion)
        let nodeScaleMotion: PaintScaleMotion = screenText ? .still : textScaleMotion(
            node: nid, local: ownSc.x, world: sc.x, inherited: effectiveParentScaleMotion,
            live: el.liveBindings.contains(where: { $0.target == .scale }), anchored: el.anchor != nil,
            animating: ownScaleSpringMoving || ownLiveScaleMoving || ownLoopScaleMoving, at: now)
        let restScale = el.anchor != nil && effectiveParentScaleMotion == .still ? pinh.scale.x : pinh.stillScale
        nextChildTransform.stillScale = nodeScaleMotion == .still ? sc.x : restScale
        let rasterScale = nodeScaleMotion.raster(sc: sc.x, rest: restScale)
        let isContinuousCorners = (el.runtimeExtra(RenderExtrasKey.continuousCorners) as? Bool) ?? false
        let baseRadii = SIMD4<Float>(
            el.corners.topLeft,
            el.corners.topRight,
            el.corners.bottomRight,
            el.corners.bottomLeft
        )
        let animR = presented?.corners
        let clipRadiiPt = (animR.map { r in
            SIMD4<Float>(r.topLeft, r.topRight, r.bottomRight, r.bottomLeft)
        } ?? baseRadii).withContinuousCorners(isContinuousCorners)

        let visibleClipPt = intersectRects(parentClipRectPt, effRect)
        newPresentedRects.record(effRect, at: node.index, path: node.path)
        newPresentedScales.record(at: node.index, path: node.path, id: nid, scale: sc, motion: nodeScaleMotion)

        let isExiting = exitingIds.contains(nid)
        let parentSpringing = !newRectSpringingById.isEmpty && presented?.parent.flatMap { newRectSpringingById[$0] } == true
        let ownSpatialMoving =
            liveSpatialMoving || anchorMoving || inFlight || paintMotion.spatial.contains(nid) ||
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
        let paint = interactionPaint(node, hover: hoverFrac, pressed: pressed, focused: focused, flatFocusWithin: flatFocusWithin)
        let box = paint.box(liveFill ?? animatedFill ?? el.background, el, highlight: highlightActive, srgb: srgbBlend)
        let effBg = box.fill
        if el.groupColor != nil, paint.group > 0 {
            let rest = liveTextColor ?? paintStore.get(nid, Props.TEXT_COLOR).map(Color.init) ?? el.textColor ?? cxSettings.viewDefaults.textForeground
            liveTextColor = paint.text(rest, el)
        }
        if el.borderWidth > 0 || el.borderSides != nil {
            let top = liveBorderColor ?? presentedBorder ?? el.borderColor
            let stroke = paint.border(top, el)
            if stroke.weight > 0 { liveBorderColor = stroke.color }
        }
        // The box radius follows geometry even with non-scaling strokes.
        // Keep clipRadiiPt local until the clip resolves its own shape.
        let localRadii = paint.radius(el).map {
            SIMD4<Float>(repeating: $0).withContinuousCorners(isContinuousCorners)
        } ?? clipRadiiPt
        let radiiPt = localRadii * sc.x
        let radiiPx = radiiPt * scale

        if publishHitGeometry, !isExiting, let fid = el.flightId {
            newSeenMatched[fid] = MatchedSeenSnapshot(
                id: nid, path: node.path, rect: effRect,
                corners: animR ?? el.corners, fill: effBg.motionColor, opacity: effOpacity,
                landing: flightLanding?.offsetBy(stickyShift)
            )
            matchedFlightRegistry.recordPrevious(flightId: fid, rect: effRect)
        }

        return PaintHeaderGeomStyle(
            presenceScale: presenceScale,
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
            reportRadius: abs(localRadii.x),
            radiiPx: radiiPx,
            visibleClipPt: visibleClipPt,
            isExiting: isExiting,
            hovered: hovered,
            pressed: pressed,
            pressTint: pressTint,
            focused: focused,
            effBg: effBg,
            box: box,
            clipRadiiPt: clipRadiiPt
        )
    }

    /// Pin the section's first child against the same presented bounds as
    /// sticky placement. Siblings must not show through a translucent header.
    /// When the next section pushes the header away only the clip remains.
    @inline(never)
    private func clipBelowStickyHeader(
        section: Int, context: PaintContext, poses: FramePoseIndex,
        beforeSticky: [MotionRect?], scale: Float
    ) -> RenderClipState? {
        let index = section + 1
        let header = flatNodes[index]
        guard header.parentIndex == section,
              case .top(let inset) = header.el.stickyConfig?.vertical,
              header.el.stickyConfig?.tail != true,
              let viewport = header.enclosingVScrollIndex else { return nil }
        let scroll = flatNodes[viewport]
        let style = scroll.el.scrollFadeStyle
        let width = scroll.el.scrollEdgeFadeWidth
        guard style.belowSticky, width > 0, let presented = poses[header.nodeId] else { return nil }
        let transform = context.transform
        let t = transform.scale
        let own: Vec2 = scene.store.get(header.nodeId, Props.OFFSET) ?? .zero
        let x = presented.rect.left - own.x + transform.dx
        let y = presented.rect.top - own.y + transform.dy
        let rect = MotionRect.fromXYWH(
            transform.anchorTo.x + (x - transform.anchor.x) * t.x,
            transform.anchorTo.y + (y - transform.anchor.y) * t.y,
            presented.rect.width * t.x, presented.rect.height * t.y)
        let viewportRect = beforeSticky[viewport] ?? scroll.targetRect
        let band = max(viewportRect.top, scroll.clipRect.top) + inset
        let shift = computeStickyShift(
            nodeIndex: index, parentStickyShift: context.stickyShift, nodes: flatNodes,
            rectOf: { $0.index == index ? rect : beforeSticky[$0.index] ?? $0.targetRect }).shift
        guard shift.y > context.stickyShift.y else { return nil }
        let pushed = rect.top + shift.y < band - 1e-5
        let hidden = Double(band - rect.top - context.stickyShift.y)
        let k = scale * t.y
        let ramp: (width: Float, offset: Float) = pushed
            ? (0, 0) : ScrollEdgeMath.edgeRamp(style: style, width: width * k, hidden: hidden, scale: k)
        guard pushed || ramp.width != 0 else { return nil }
        var bottom = (rect.bottom + shift.y) * scale
        // Match the header's own snap eligibility. A turned header paints
        // at its unsnapped coordinates, even if the section is axis-aligned.
        if !context.snap.off, !context.rotated, header.el.isPixelSnapEnabled, abs(t.y - 1) <= 1e-5,
           presented.rotate == 0, !header.el.hasLayerAffine, !header.el.hasTransform3D,
           presentedRotateX(header.el, path: header.path, presented: presented) == 0,
           presentedRotateY(header.el, path: header.path, presented: presented) == 0 {
            bottom = stickySnap.headerBottom(bottom, viewport: viewport, fallback: context.snap,
                                              shift: shift.y - context.stickyShift.y, pushed: pushed, scale: scale)
        }
        var clip = context.clip
        guard !pushed || bottom > clip.clipPx.y else { return nil }
        clip.clipPx.y = max(clip.clipPx.y, bottom)
        clip.pushedHeader = pushed
        clip.rectPt.top = max(clip.rectPt.top, bottom / scale)
        clip.fadeWidth.y = style.stops != nil && ramp.width != 0 ? STOP_FADE_BIAS + abs(ramp.width) : ramp.width
        clip.fadeOrigin.y = ramp.width == 0 ? NO_CLIP.y : bottom - ramp.offset * abs(ramp.width)
        clip.fade = packFade(width: clip.fadeWidth, origin: clip.fadeOrigin, clip: clip.clipPx)
        return clip
    }

    /// Move each active ramp from the child clips to the outer blur composite.
    /// This keeps the input pixels sharp and prevents the blur kernel from
    /// leaking opaque content into an explicit zero-alpha stop.
    @inline(never)
    private func openScrollFadeBlur(
        _ node: FlatNode, ramp: EdgeFadeSpec, clip: inout RenderClipState, scale: Float, start: UInt32
    ) -> RenderInstance? {
        let viewport = clip.clipPx
        let style = node.el.scrollFadeStyle
        let width = node.el.scrollEdgeFadeWidth
        let hidden = SIMD4<Float>(scrollFadeDistances(for: node))
        var edges = [ScrollFadeBlurEdge](repeating: .init(), count: 4)
        var fade = SIMD4<Float>.zero
        var origin = viewport
        for edge in 0..<4 where ramp.widths[edge] != 0 && hidden[edge] > 0 {
            let (edgeStyle, w) = style.edge(width: width, end: edge >= 2)
            guard w > 0, edgeStyle.blur > 0, !(edge == 1 && edgeStyle.belowSticky) else { continue }
            let stripWidth = edgeStyle.feather ? min(w, hidden[edge]) : w
            let full = edgeStyle.fullAt > 0 ? edgeStyle.fullAt : Float(ScrollEdgeMath.fadeInExtent)
            let strength = edgeStyle.feather ? stripWidth / w : min(1, hidden[edge] / full)
            let blur = ScrollFadeBlurEdge(stripWidthPx: min(65504, stripWidth * scale),
                                          sigmaEdgePx: min(64, edgeStyle.blur * scale * strength))
            if blur.isActive {
                edges[edge] = blur
                fade[edge] = clip.fadeWidth[edge]
                origin[edge] = clip.fadeOrigin[edge]
            }
        }
        guard let draw = LayerScrollFadeBlurDraw(layerInstance: start, clipRect: viewport, edges: edges) else { return nil }
        for edge in 0..<4 where edges[edge].isActive {
            clip.fadeWidth[edge] = clip.withoutScrollWidth[edge]
            clip.fadeOrigin[edge] = clip.withoutScrollOrigin[edge]
        }
        clip.fade = packFade(width: clip.fadeWidth, origin: clip.fadeOrigin, clip: viewport)
        let rect = SIMD4(viewport.x, viewport.y, viewport.z - viewport.x, viewport.w - viewport.y)
        var marker = RenderInstance.beginLayer(bounds: rect, clip: viewport)
        marker.fade = packFade(width: fade, origin: origin, clip: viewport)
        if let (mask, radii) = clip.roundedMask, mask == viewport {
            marker.roundClipCorners(radii)
            clip.roundedMask = nil
        }
        marker.params.w = layerScrollFadeBlurParam
        marker.uv = packU64ToFloat4(draw.stateHash)
        paintLayerFilters.layerScrollFadeBlurs.append(draw)
        return marker
    }

    @inline(never)
    private func paintHeaderSetupLayersAndClips(
        el: El<State>, effectiveRotateX: Float, effectiveRotateY: Float, presenceScale: PresenceScale?,
        turnAllowed: Bool, paintStore: AnimationStore,
        shadows: [Shadow], liveShadowColor: Color?, hideShadows: Bool,
        node: FlatNode,
        nid: NodeId,
        myElementIndex: Int,
        parentClip inheritedClip: RenderClipState,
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
        clipMisses: Bool, shaderClockVisible: Bool,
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
        exactEdges: SIMD4<Float>, inFlight: Bool,
        initialRectClip: SIMD4<Float>,
        backdropBlurCount: inout Int,
        frameFadeStops: inout SIMD2<Float>,
        savedNodeStates: inout [NodeId: SavedRaisedNodeState],
        instances: inout [RenderInstance],
        marks: inout [UInt32],
        now: Double
    ) -> PaintHeaderLayerSetup {
        let turnPivot = SIMD2(rectPx.x + rectPx.z * el.origin.x, rectPx.y + rectPx.w * el.origin.y)
        let layerTransform = presenceScale?.transform(pixelsPerPoint: scale)
            ?? el.resolveLayerTransform(rotateX: effectiveRotateX, rotateY: effectiveRotateY, pivot: turnPivot, scale: scale)
        var parentClip = inheritedClip
        var rectClip = initialRectClip
        var mergedFadeWidth = parentClip.fadeWidth
        var mergedFadeOrigin = parentClip.fadeOrigin
        var ownRound = initialOwnRound
        var outerLayerStarts: [Int] = []
        if hasClipScope && ownFadePx != .zero {
            let scoped = el.childClipAxes.edges(boundsClipPx, within: parentClip.clipPx)
            let next = intersectClipRects(rectClip, scoped)
            if let marker = isolateMixedFade(
                bounds: rectPx, outerClip: parentClip.clipPx, width: &mergedFadeWidth, origin: &mergedFadeOrigin,
                clip: next, rect: boundsClipPx, own: ownFadePx, scroll: !el.layout.scrollAxes.isEmpty
            ) {
                outerLayerStarts.append(instances.count)
                instances.append(marker)
                marks.append(0)
                parentClip.fadeWidth = mergedFadeWidth
                parentClip.fadeOrigin = mergedFadeOrigin
                parentClip.fade = packFade(width: mergedFadeWidth, origin: mergedFadeOrigin, clip: parentClip.clipPx)
            }
            inheritFade(width: &mergedFadeWidth, origin: &mergedFadeOrigin, clip: next, rect: boundsClipPx, own: ownFadePx)
        }
        let ownPaintsCount = paintHeaderOwnPaintsCount(
            el: el,
            effBg: effBg,
            liveBorderColor: liveBorderColor,
            presentedBorder: presentedBorder,
            borderGradSpec: borderGradSpec,
            radialGradSpec: radialGradSpec,
            linearGradSpec: linearGradSpec
        ) + (el.shadows.isEmpty && hasRetreatingShadows(nid) ? 1 : 0)
        // A backdrop samples and paints at its own opacity. Rounded and
        // faded clips apply in the unturned local coordinate system.
        // Keep these inside an opaque turn so neither pass attenuates twice.
        let paintsGroupOpacity = opacityNeedsLayer ||
            (el.elLayerOpacity < 1 && (hasChildren || ownPaintsCount >= 2))
        // Blur and backdrop sampling happen in local space before the turn.
        // Keeping the turn outside also lets CPU admission diagnose the turn
        // before inspecting any inner blur or backdrop operations.
        let separateTurn = layerTransform != nil && (
            effBlur > 0.05 || (el.backdropBlur > 0 && !reducedTransparency) ||
            (paintsGroupOpacity && (ownRound != nil || ownFadePx != .zero ||
                (effectSpec?.wantsBackdrop == true && el._cold?.effectAppliesOpacity == true))))
        if separateTurn, let layerTransform {
            var marker = RenderInstance.beginLayer(bounds: rectPx, clip: parentClip.clipPx)
                .withLayerTransform(layerTransform)
            if presenceScale != nil { marker.fill.x = 1 }
            marker.fade = parentClip.fade
            if let mask = parentClip.roundedMask {
                marker.clip = intersectClipRects(parentClip.clipPx, mask.rect)
                marker.roundClipCorners(mask.radii)
            }
            outerLayerStarts.append(instances.count)
            instances.append(marker)
            marks.append(0)
            parentClip = RenderClipState(viewportApplies: false, rectPt: effRect, clipPx: NO_CLIP, fade: .zero)
            rectClip = ownRound == nil && hasClipScope ? el.childClipAxes.edges(boundsClipPx, within: NO_CLIP) : NO_CLIP
            mergedFadeWidth = .zero
            mergedFadeOrigin = NO_CLIP
            if ownFadePx != .zero {
                inheritFade(width: &mergedFadeWidth, origin: &mergedFadeOrigin,
                            clip: rectClip, rect: boundsClipPx, own: ownFadePx)
            }
        }

        let savedUnclippedClip = hasClipScope || !el.layout.scrollAxes.isEmpty
            ? intersectClipRects(rectClip, boundsClipPx) : rectClip

        var activeRounded = parentClip.roundedMask
        RoundedClipGeometry.trim(&activeRounded, clip: &rectClip, narrow: true)
        if !cacheEligible && RoundedClipGeometry.trim(&ownRound, clip: &rectClip, narrow: false) {
            RoundedClipGeometry.trim(&activeRounded, clip: &rectClip, narrow: true)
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
            if let matrix = el.backdropColorMatrix, matrix.isFinite, !matrix.isIdentity {
                let filter = BackdropFilterDraw(instance: UInt32(instances.count), matrix: matrix)
                blurInst.params.z = backdropFilterParam
                blurInst.uv = packU64ToFloat4(filter.stateHash)
                paintLayerFilters.backdropFilters.append(filter)
            }
            instances.append(blurInst)
            marks.append(0)
            blurHole = clampSignedCornerRadius(radiiPx, width: rectPx.z, height: rectPx.w)
        }

        let layerStartIdx = outerLayerStarts.first ?? instances.count
        var innerLayerStartIdx = layerStartIdx

        // A contained rounded clip already enforces every ancestor corner.
        // Resolve this after the backdrop sample, before any enclosing layers.
        if !cacheEligible, let outer = activeRounded, let inner = ownRound {
            let cut = intersectClipRects(outer.rect, inner.rect)
            if cut.z <= cut.x || cut.w <= cut.y {
                rectClip = intersectClipRects(rectClip, cut)
                activeRounded = nil
                ownRound = nil
            } else if RoundedClipGeometry.contains(outer, inner) {
                activeRounded = nil
            }
        }
        if let mask = (activeRounded ?? ownRound)?.rect {
            let cut = intersectClipRects(rectClip, mask)
            if cut.z <= cut.x || cut.w <= cut.y {
                rectClip = cut
                activeRounded = nil
                ownRound = nil
            }
        }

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

        if let (mask, _) = activeRounded {
            rectClip = intersectClipRects(rectClip, mask)
            scopeBaseFade = scopeFadeWidth != .zero
                ? packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: rectClip)
                : .zero
        }

        // Live/truncated text clear of rounded corners can skip isolation and the rounded corner SDF (`build.rs:701-705`).
        // Each non-uniform filter acts on the flattened subtree. Transfer the
        // inherited clip and fade to the outermost composite exactly once.
        if effOpacity * el.elLayerOpacity > 0.001, rectPx.z > 0, rectPx.w > 0,
           rectClip.z > rectClip.x, rectClip.w > rectClip.y {
            func openFilter(_ tag: Float, _ hash: UInt64, opacity: Float = 1) {
                var marker = RenderInstance.beginLayer(
                    bounds: rectPx, clip: rectClip,
                    spec: LayerSpec(opacity: opacity, blend: .sourceOver, blur: 0, clipRadius: 0)
                )
                marker.fade = scopeBaseFade
                if let (_, corners) = activeRounded { marker.roundClipCorners(corners) }
                marker.params.w = tag
                marker.uv = packU64ToFloat4(hash)
                outerLayerStarts.append(instances.count)
                instances.append(marker)
                marks.append(0)
                rectClip = NO_CLIP
                scopeBaseFade = .zero
                scopeFadeWidth = .zero
                scopeFadeOrigin = NO_CLIP
                activeRounded = nil
            }
            // Shadow the flattened result of any mask or motion blur. The
            // inherited clip belongs on the outer composite and the element's
            // own rounded clip stays inside, shaping the silhouette.
            if !hideShadows, !shadows.isEmpty,
               let draw = resolveDropShadows(shadows, authoredCount: el.shadows.count,
                                             liveShadowColor: liveShadowColor, paintStore: paintStore,
                                             node: nid, layerInstance: UInt32(instances.count),
                                             boxRect: rectPx, scale: sc.x * scale) {
                openFilter(layerDropShadowParam, draw.stateHash)
                paintLayerFilters.layerDropShadows.append(draw)
            }
            if let own = ownRound {
                activeRounded = own
                rectClip = intersectClipRects(rectClip, own.rect)
                scopeBaseFade = packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: rectClip)
            }
            if let mask = el.mask {
                if let alpha = mask.uniformAlpha {
                    openFilter(0, 0, opacity: alpha)
                } else {
                    let draw = LayerMaskDraw(layerInstance: UInt32(instances.count), boxRect: rectPx,
                                             angle: mask.angle, stops: mask.stops)
                    openFilter(layerMaskParam, draw.stateHash)
                    paintLayerFilters.layerMasks.append(draw)
                }
            }
            if let draw = resolveMotionBlur(el, path: node.path, nodeID: nid, layerInstance: UInt32(instances.count),
                                            boxRect: rectPx, scale: sc.x * scale) {
                openFilter(layerMotionBlurParam, draw.stateHash)
                paintLayerFilters.layerMotionBlurs.append(draw)
            }
        }

        let fadeNeedsLayer = effOpacity > 0.001
            && scopeFadeWidth != .zero
            && inFade(boundsClipPx, clip: rectClip, width: scopeFadeWidth, origin: scopeFadeOrigin)
            && (ownPaintsCount >= 2 || (ownPaintsCount == 1 && hasChildren))
        let roundedTextNeedsLayer = activeRounded.map { mask in
            self.roundedTextNeedsLayer(node, singleLine: editSingleLine, flight: inFlight,
                                  bounds: boundsClipPx, exact: exactEdges, sc: sc, scale: scale,
                                  clip: rectClip, mask: mask)
        } ?? false

        let layerOp = el.elLayerOpacity
        let paintEffOpacity = (effOpacity * layerOp).clamped(to: 0...1)
        let layerOpacityNeedsLayer = paintEffOpacity > 0.001 && paintEffOpacity < 0.999 && layerOp < 0.999 && (hasChildren || ownPaintsCount >= 2)
        // `El::shader` isolates its subtree so the fragment shader can sample it (paint/build/layers.rs).
        let ownShader = el.elementShader
        let shaderIsolate = ownShader != nil && paintEffOpacity * enclosingLayerOpacity > 0.001 && rectPx.z > 0 && rectPx.w > 0
        let requiresMatrix = layerTransform?.requiresMatrix == true
        let blendIsolate = el.blendMode != .normal && outerLayerStarts.isEmpty
        let otherNeedsLayer = requiresMatrix || blendIsolate || el.isolatedLayer || cacheEligible || effBlur > 0.05 || hasCutout || isDissolveScope || parentIsDissolve || opacityNeedsLayer || fadeNeedsLayer || roundedTextNeedsLayer || layerOpacityNeedsLayer || shaderIsolate
        // Turn the geometry of a plain leaf directly. The hit-test transform stays
        // in the tree even when no turned offscreen layer is opened for paint.
        let direct: DirectLeafTurn?
        if case .rotation = layerTransform, turnAllowed, isLeaf, !hasChildren, !hasClipScope,
           !separateTurn, !inFlight, !node.isSticky, !blendIsolate, !el.isolatedLayer,
           !cacheEligible, !hasCutout, !shaderIsolate, !isDissolveScope, !parentIsDissolve,
           effBlur <= 0, ownRound == nil, clipSpec == nil, effectSpec == nil,
           borderGradSpec == nil, linearGradSpec == nil, radialGradSpec == nil {
            direct = DirectLeafTurn.resolve(el, node: nid, store: paintStore, background: effBg,
                border: liveBorderColor ?? presentedBorder ?? el.borderColor, radii: radiiPx,
                hairlineAlpha: hairlineAlpha, inheritedRound: activeRounded != nil, needsOtherLayer: otherNeedsLayer)
        } else {
            direct = nil
        }
        let isolateOverlap = direct?.overlap == true && paintEffOpacity > 0.001
            && (paintEffOpacity < 0.999 || activeRounded != nil || scopeFadeWidth != .zero)
        let needsLayer = otherNeedsLayer || isolateOverlap || (layerTransform != nil && direct == nil)

        // A rounded border already antialiases its own outside edge. In
        // an ordinary opacity/cache group, keep this mask on its children
        // so the completed border is not attenuated a second time.
        let borderOwnsRound = needsLayer && inheritedClip.roundedMask == nil &&
            effBlur == 0 && !isDissolveScope && !parentIsDissolve && !roundedTextNeedsLayer &&
            !fadeNeedsLayer && !shaderIsolate && !blendIsolate && scopeFadeWidth == .zero &&
            el.borderWidth > 0 && radiiPx != .zero && el._cold?.clipInScrollEnabled != true &&
            ownRound?.rect == boundsClipPx && activeRounded?.rect == ownRound?.rect &&
            activeRounded?.radii == ownRound?.radii
        let outerMask = needsLayer && !borderOwnsRound

        var nextChildClip: RenderClipState
        if outerMask {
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

        if el.foldGlideSpec != nil,
           let topPx = liftedFoldClipTopPx(node.path, top: boundsClipPx.y, bottom: boundsClipPx.w, scale: sc.y * scale) {
            nextChildClip.clipPx.y = max(nextChildClip.clipPx.y, topPx)
            nextChildClip.rectPt.top = max(nextChildClip.rectPt.top, topPx / scale)
        }

        var withoutScrollWidth = parentClip.withoutScrollWidth
        var withoutScrollOrigin = parentClip.withoutScrollOrigin
        if needsLayer || !outerLayerStarts.isEmpty {
            withoutScrollWidth = .zero
            withoutScrollOrigin = NO_CLIP
        } else if ownFadePx != .zero {
            inheritFade(width: &withoutScrollWidth, origin: &withoutScrollOrigin,
                        clip: nextChildClip.clipPx, rect: boundsClipPx, own: ownFadePx)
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
            if let ramp = node.el.layout.stickBottom ? computeScrollFadeSpec(for: node) : node.ownScrollFade {
                var widths = ramp.widths * SIMD4<Float>(sc.x, sc.y, sc.x, sc.y) * scale
                for i in 0..<4 { widths[i] = widths[i].clamped(to: -65504...65504) }
                let offset = ramp.packedOffsets ?? .zero
                let origin = boundsClipPx + SIMD4<Float>(-abs(widths.x), -abs(widths.y), abs(widths.z), abs(widths.w)) * offset
                let startStops = el.scrollFadeStyle.stops
                let endStops = el.scrollFadeStyle.edge(width: el.scrollEdgeFadeWidth, end: true).0.stops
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
                let scrollClip = nextChildClip.clipPx
                if let marker = isolateMixedFade(
                    bounds: rectPx, outerClip: rectClip, width: &nextChildClip.fadeWidth,
                    origin: &nextChildClip.fadeOrigin, clip: scrollClip, rect: origin, own: widths, scroll: true
                ) {
                    outerLayerStarts.append(instances.count)
                    instances.append(marker)
                    marks.append(0)
                    for edge in 0..<4 where nextChildClip.fadeWidth[edge] != scopeFadeWidth[edge] {
                        scopeFadeWidth[edge] = 0
                        scopeFadeOrigin[edge] = NO_CLIP[edge]
                        withoutScrollWidth[edge] = 0
                        withoutScrollOrigin[edge] = NO_CLIP[edge]
                        mergedFadeWidth[edge] = 0
                        mergedFadeOrigin[edge] = NO_CLIP[edge]
                    }
                    scopeBaseFade = packFade(width: scopeFadeWidth, origin: scopeFadeOrigin, clip: rectClip)
                }
                inheritFade(width: &nextChildClip.fadeWidth, origin: &nextChildClip.fadeOrigin,
                            clip: scrollClip, rect: origin, own: widths)
                inheritFade(width: &mergedFadeWidth, origin: &mergedFadeOrigin,
                            clip: nextChildClip.clipPx, rect: origin, own: widths)
            }
            nextChildClip.fade = packFade(width: nextChildClip.fadeWidth, origin: nextChildClip.fadeOrigin, clip: nextChildClip.clipPx)
        }
        // A scrollport or a lifted fold can now clear the last inherited arc.
        // Keep this child's own coverage intact and only trim its descendants.
        if nextChildClip.roundedMask != nil {
            RoundedClipGeometry.trim(&nextChildClip.roundedMask, clip: &nextChildClip.clipPx, narrow: true)
            nextChildClip.fade = packFade(width: nextChildClip.fadeWidth, origin: nextChildClip.fadeOrigin,
                                          clip: nextChildClip.clipPx)
        }
        nextChildClip.withoutScrollWidth = withoutScrollWidth
        nextChildClip.withoutScrollOrigin = withoutScrollOrigin

        let scopeRoundFade: SIMD4<UInt32>
        if !outerMask, let (mask, roundR) = activeRounded {
            scopeRoundFade = SIMD4<UInt32>(scopeBaseFade.x, scopeBaseFade.y, scopeBaseFade.z, packClipRadii(clip: mask, radii: roundR))
        } else {
            scopeRoundFade = scopeBaseFade
        }
        let activeClip = outerMask ? NO_CLIP : rectClip
        let activeFade = outerMask ? SIMD4<UInt32>.zero : scopeRoundFade
        let rawLocalOpacity = needsLayer ? 1.0 : paintEffOpacity
        let localOpacity = (rawLocalOpacity * el.elPaintAlpha * hairlineAlpha).clamped(to: 0...1)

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
                childIsRotated: parentIsRotated || layerTransform != nil,
                isDissolveScope: isDissolveScope,
                scaleMotionRaw: nodeScaleMotion.rawValue,
                rectPx: rectPx,
                boundsClipPx: boundsClipPx,
                ownClipRadiiPx: ownRound?.radii,
                layerTransform: layerTransform,
                outerTurnClip: inheritedClip.clipPx
            )
        }

        // 1b. Self-fading backdrop effect slot (`b171244f2`, `layers.rs:419-442` + `slots.rs::push_backdrop_effect`):
        let ownLayerIsNonOpacity = el.isolatedLayer || cacheEligible || effBlur > 0.05
            || (layerTransform != nil && !separateTurn) || blendIsolate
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
                    el.slant,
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
                slotInst.applyEffectFallback(eff.fallback, scale: scale, transformScale: sc.x)
                if let (_, roundR) = activeRounded {
                    slotInst.roundClipCorners(roundR)
                }
                instances.append(slotInst)
                marks.append(mark32)
                if blurHole == nil, el.slant == 0 {
                    blurHole = clampSignedCornerRadius(radiiPx, width: rectPx.z, height: rectPx.w)
                }
            }
        }

        if needsLayer {
            var layerFade = scopeBaseFade
            if !borderOwnsRound, let (_, roundR) = activeRounded {
                layerFade = SIMD4<UInt32>(layerFade.x, layerFade.y, layerFade.z, packClipRadii(clip: rectClip, radii: roundR))
            }
            var allHoles: [SIMD4<Float>] = []
            if let hole = clipSpec?.cutoutCircle {
                let f = max(1.0, hole.feather * scale)
                let r = max(0, hole.radius * scale)
                allHoles.append(SIMD4((effRect.x + hole.cx) * scale, (effRect.y + hole.cy) * scale, r, r + f))
            }
            for hole in cutoutCirclesList {
                let factor = sc.x * scale
                allHoles.append(SIMD4(rectPx.x + hole.center.x * factor, rectPx.y + hole.center.y * sc.y * scale,
                                      hole.inner * factor, hole.outer * factor))
            }
            // The first hole takes the inherited clip and fade. Marker order
            // matches the authored order, with at most one clip evaluation.
            // A transformed, filtered or cached scope needs its own marker.
            let separateCutouts = !allHoles.isEmpty && (shaderIsolate || cacheEligible || effBlur > 0.05 ||
                (direct == nil && !separateTurn && layerTransform != nil))
            let outerHoles = separateCutouts ? allHoles[...] : allHoles.dropLast()
            for (index, hole) in outerHoles.enumerated() {
                outerLayerStarts.append(instances.count)
                var marker = RenderInstance.beginLayer(bounds: rectPx, clip: index == 0 ? rectClip : NO_CLIP)
                marker.fade = index == 0 ? layerFade : .zero
                marker.radii = hole
                instances.append(marker)
                marks.append(0)
            }
            var scopeInst = RenderInstance.beginLayer(
                bounds: rectPx,
                clip: outerHoles.isEmpty ? rectClip : NO_CLIP,
                spec: LayerSpec(opacity: paintEffOpacity, blend: isDissolveScope ? .plusLighter : .sourceOver, blur: effBlur * scale, clipRadius: 0)
            )
            scopeInst.fade = outerHoles.isEmpty ? layerFade : .zero
            if !separateCutouts, let last = allHoles.last { scopeInst.radii = last }
            if direct == nil, !separateTurn, let layerTransform {
                scopeInst = scopeInst.withLayerTransform(layerTransform)
                if presenceScale != nil { scopeInst.fill.x = 1 }
                // The marker's tag and UV slots can describe a transform,
                // a cached bitmap or a custom shader. A matrix around a cached
                // or shaded layer therefore needs its own outer scope.
                if requiresMatrix && (shaderIsolate || cacheEligible) {
                    outerLayerStarts.append(instances.count)
                    scopeInst.params.x = 0
                    instances.append(scopeInst)
                    marks.append(0)
                    scopeInst = RenderInstance.beginLayer(
                        bounds: rectPx, clip: NO_CLIP,
                        spec: LayerSpec(opacity: 1, blend: isDissolveScope ? .plusLighter : .sourceOver, blur: 0, clipRadius: 0)
                    )
                }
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
                    paramCount: resolved.count,
                    pending: shader.pendingMode,
                    textures: shader.hasTextures ? resolveShaderTextures(
                        shader, element: el, box: rectPx, exactEdges: exactEdges,
                        snaps: !snap.off && el.isPixelSnapEnabled, scale: sc, at: now
                    ) : []
                )
                if shaderClockVisible { paintShaderClocksActive = true }
                scopeInst.params.w = layerShaderParam
                scopeInst.uv = packU64ToFloat4(draw.stateHash)
                paintElementShaders.append(draw)
            }
            innerLayerStartIdx = instances.count
            instances.append(scopeInst)
            marks.append(0)
        }

        if el.blendMode != .normal, let start = outerLayerStarts.first ?? (needsLayer ? innerLayerStartIdx : nil) {
            instances[start] = instances[start].withBlendMode(el.blendMode)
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
            nextChildClip: nextChildClip,
            effectEmitted: effectEmitted,
            directShapeTurn: direct != nil ? (el.rotate, turnPivot) : nil
        )
    }
}

// A corner already covered by the primitive's distance field must not have its
// coverage multiplied a second time by the clip. A composite layer instead owns
// that edge, so only fill-only shapes can surrender their own rounded corners.
private func resolveBoxCoverage(
    instances: inout [RenderInstance], from first: Int, excluding: Range<Int>, surfaces: inout [SurfaceDraw],
    surfaceStart: Int, layer: Int?
) {
    let scope = layer.map { instances[$0] }
    if let scope, scope.params.z > 0 || scope.params.w >= 1.5 { return }
    for i in first..<instances.count where !excluding.contains(i) {
        var item = instances[i]
        let fillOnly = scope == nil || item.params.x == 0
        switch item.primitiveKind {
        case .rect:
            guard fillOnly, item.params.z <= 0.5, !(item.uv.z == 0 && item.uv.w < 0) else { continue }
        case .gradient:
            guard fillOnly, item.params.z <= 0.5 else { continue }
        case .radial:
            guard item.params.z <= 0.5, !(item.uv.z == 0 && item.uv.w != 0) else { continue }
        case .dashed:
            guard scope == nil, item.uv.w <= 0.5, item.params.z <= 0.5 else { continue }
        case .inset, .backdropBlur:
            guard scope == nil else { continue }
        case .image: break
        default: continue
        }
        var mask = scope?.fade.w ?? item.fade.w
        resolveCornerCoverage(rect: item.rect, radii: &item.radii, clip: scope?.clip ?? item.clip,
                              mask: &mask, layer: scope != nil)
        if scope == nil { item.fade.w = mask }
        instances[i] = item
    }
    for i in surfaceStart..<surfaces.count {
        var surface = surfaces[i]
        var mask = scope?.fade.w ?? surface.clipFade.w
        resolveCornerCoverage(rect: surface.rect, radii: &surface.radii, clip: scope?.clip ?? surface.clip,
                              mask: &mask, layer: scope != nil)
        if scope == nil { surface.clipFade.w = mask }
        surfaces[i] = surface
    }
}

private func resolveCornerCoverage(
    rect: SIMD4<Float>, radii: inout SIMD4<Float>, clip: SIMD4<Float>, mask: inout UInt32, layer: Bool
) {
    guard mask != 0, rect.z > 0, rect.w > 0, clip.z > clip.x, clip.w > clip.y else { return }
    let original = unpackClipRadii(mask)
    var residual = original
    let limit = min(rect.z, rect.w) * 0.5
    let right = rect.x + rect.z, bottom = rect.y + rect.w
    let d = SIMD4(rect.x - clip.x, rect.y - clip.y, clip.z - right, clip.w - bottom)
    let eps: Float = 0.0001
    let halfWidth = (min(right, clip.z) - max(rect.x, clip.x)) * 0.5
    let halfHeight = (min(bottom, clip.w) - max(rect.y, clip.y)) * 0.5
    for k in 0..<4 {
        let r = abs(original[k]), s = min(abs(radii[k]), limit)
        guard r > 0, s > 0, radii[k].isFinite, original[k].sign == radii[k].sign else { continue }
        let dx = d[k == 0 || k == 3 ? 0 : 2], dy = d[k < 2 ? 1 : 3]
        let extent = cornerExtent(original[k])
        if layer {
            // A viewport may remove the opposite corners while leaving
            // this arc in the layer mask at its original center. Applying
            // both distance fields would square its edge coverage.
            guard abs(dx) <= eps, abs(dy) <= eps, s <= r + eps,
                  r <= min(halfWidth, halfHeight) + eps,
                  extent <= halfWidth || (abs(d.x) <= eps && abs(d.z) <= eps),
                  extent <= halfHeight || (abs(d.y) <= eps && abs(d.w) <= eps) else { continue }
            radii[k] = 0
            continue
        }
        guard dx >= -eps, dy >= -eps, dx < 1, dy < 1, r <= min(halfWidth, halfHeight),
              extent <= halfWidth || (d.x <= 0 && d.z <= 0),
              extent <= halfHeight || (d.y <= 0 && d.w <= 0) else { continue }
        if dx <= eps && dy <= eps {
            if s + eps >= r { residual[k] = 0 }
        } else if original[k] > 0 {
            let delta = max(0, r - s)
            if hypotf(max(0, delta - dx), max(0, delta - dy)) <= delta + eps { residual[k] = 0 }
        } else if s + min(dx, dy) + eps >= r {
            residual[k] = 0
        }
    }
    guard original != residual else { return }
    let packed = packClipRadii(clip: clip, radii: residual)
    let quantized = unpackClipRadii(packed)
    if (0..<4).allSatisfy({ residual[$0] == 0 || quantized[$0] == original[$0] }) { mask = packed }
}

internal func sidewaysSlide(_ spec: LoopSpec?) -> Bool {
    switch spec?.kind {
    case let .slide(a, b), let .slideEased(a, b, _), let .slidePaced(a, b, _, _):
        return a.y == 0 && b.y == 0
    default: return false
    }
}
