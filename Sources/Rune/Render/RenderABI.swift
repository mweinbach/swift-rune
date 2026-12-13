import Foundation
import RuneRef

// MARK: - Core Render ABI Constants (upstream `crates/rune/src/render.rs`)

public let KIND_RECT: Float = Float(ShaderConstants.KIND_RECT_U8)
public let KIND_SHADOW: Float = Float(ShaderConstants.KIND_SHADOW_U8)
public let KIND_GLYPH: Float = Float(ShaderConstants.KIND_GLYPH_U8)
public let KIND_INSET: Float = Float(ShaderConstants.KIND_INSET_U8)
public let KIND_GRADIENT: Float = Float(ShaderConstants.KIND_GRADIENT_U8)
public let KIND_SEGMENT: Float = Float(ShaderConstants.KIND_SEGMENT_U8)
public let KIND_TRIANGLE: Float = Float(ShaderConstants.KIND_TRIANGLE_U8)
public let KIND_IMAGE: Float = Float(ShaderConstants.KIND_IMAGE_U8)
public let KIND_LAYER: Float = Float(ShaderConstants.KIND_LAYER_U8)
public let KIND_LAYER_END: Float = Float(ShaderConstants.KIND_LAYER_END_U8)
public let KIND_DASHED: Float = Float(ShaderConstants.KIND_DASHED_U8)
public let KIND_RADIAL: Float = Float(ShaderConstants.KIND_RADIAL_U8)
public let KIND_EFFECT: Float = 12
public let KIND_BACKDROP_BLUR: Float = 13

/// Primitive kind stored in `RenderInstance.params.y` (`render::Kind`).
public enum RenderPrimitiveKind: UInt8, Sendable, Equatable, Hashable, CaseIterable {
    case rect = 0
    case shadow = 1
    case glyph = 2
    case inset = 3
    case gradient = 4
    case segment = 5
    case triangle = 6
    case image = 7
    case layer = 8
    case layerEnd = 9
    case dashed = 10
    case radial = 11
    case effect = 12
    case backdropBlur = 13

    @inlinable
    public var floatValue: Float { Float(rawValue) }

    /// Exact conversion from `RenderInstance.params.y` matching upstream `Kind::from_f32`.
    @inlinable
    public static func fromFloat(_ v: Float) -> RenderPrimitiveKind? {
        guard v.isFinite else { return nil }
        let rounded = v.rounded(.towardZero)
        guard rounded == v, rounded >= 0, rounded <= 13 else { return nil }
        return RenderPrimitiveKind(rawValue: UInt8(rounded))
    }

    /// Which fields of a `RenderInstance` carry premultiplied colour/opacity (`Kind::opacity_fields`, `#2148`).
    @inlinable
    public var opacityFields: InstanceOpacityFields {
        switch self {
        case .rect:
            return InstanceOpacityFields(fill: true, border: true, uv: false, paramsW: true)
        case .gradient:
            return InstanceOpacityFields(fill: true, border: true, uv: true, paramsW: true)
        case .dashed, .radial:
            return InstanceOpacityFields(fill: true, border: true, uv: false, paramsW: false)
        case .shadow, .glyph, .inset, .segment, .triangle, .image, .layer, .backdropBlur:
            return InstanceOpacityFields(fill: true, border: false, uv: false, paramsW: false)
        case .layerEnd, .effect:
            return InstanceOpacityFields(fill: false, border: false, uv: false, paramsW: false)
        }
    }
}

/// Colour/opacity fields scaled when folding layer opacity or GPU springs (`render::OpacityFields`, `#2148`).
public struct InstanceOpacityFields: Sendable, Equatable, Hashable {
    public var fill: Bool
    public var border: Bool
    public var uv: Bool
    public var paramsW: Bool

    @inlinable
    public init(fill: Bool, border: Bool, uv: Bool, paramsW: Bool) {
        self.fill = fill
        self.border = border
        self.uv = uv
        self.paramsW = paramsW
    }
}

/// Thirty-two 32-bit words in one renderer instance, also used by spring and damage updates.
public enum InstanceWord {
    public static let rect = 0
    public static let rectY = rect + 1
    public static let radii = 4
    public static let fill = 8..<12
    public static let border = 12..<16
    public static let params = 16
    public static let paramsW = params + 3
    public static let uv = 20
    public static let clip = 24
    public static let clipY0 = clip + 1
    public static let clipY1 = clip + 3
    public static let fade = 28
}

/// Device-pixel point pairs stored in a `RenderInstance` besides `rect.xy` and closed `clip` edges (`render/instance/place.rs`).
public struct InstancePoints: Sendable, Equatable, Hashable {
    public var radiiXY: Bool
    public var radiiZW: Bool
    public var borderXY: Bool
    public var borderZW: Bool
    public var uvXY: Bool

    public static let none = InstancePoints()

    @inlinable
    public init(
        radiiXY: Bool = false,
        radiiZW: Bool = false,
        borderXY: Bool = false,
        borderZW: Bool = false,
        uvXY: Bool = false
    ) {
        self.radiiXY = radiiXY
        self.radiiZW = radiiZW
        self.borderXY = borderXY
        self.borderZW = borderZW
        self.uvXY = uvXY
    }

    /// Bitmask of 32-bit word indices in `RenderInstance` holding device-pixel y-coordinates besides `rect.y` and `clip`.
    @inlinable
    public func yWordsMask() -> UInt32 {
        var mask: UInt32 = 0
        if radiiXY { mask |= 1 << (InstanceWord.radii + 1) }
        if radiiZW { mask |= 1 << (InstanceWord.radii + 3) }
        if borderXY { mask |= 1 << (InstanceWord.border.lowerBound + 1) }
        if borderZW { mask |= 1 << (InstanceWord.border.lowerBound + 3) }
        if uvXY { mask |= 1 << (InstanceWord.uv + 1) }
        return mask
    }
}

/// Image sampling / tint bitmask stored in `RenderInstance.params.z` for `KIND_IMAGE` (`shader_consts`).
public let IMAGE_FLAG_PREMULTIPLIED: UInt32 = ShaderConstants.IMAGE_FLAG_PREMULTIPLIED
public let IMAGE_FLAG_TINT: UInt32 = ShaderConstants.IMAGE_FLAG_TINT
public let IMAGE_FLAG_NEAREST: UInt32 = ShaderConstants.IMAGE_FLAG_NEAREST
public let IMAGE_FLAG_DISPLAY_P3: UInt32 = ShaderConstants.IMAGE_FLAG_DISPLAY_P3
public let IMAGE_FLAG_LINEAR: UInt32 = ShaderConstants.IMAGE_FLAG_LINEAR
public let IMAGE_FLAG_BT2020: UInt32 = ShaderConstants.IMAGE_FLAG_BT2020
/// Counteract system Smart Invert in display space for exempt media.
/// Bit 5 remains reserved for Swift's BT.2020 image primaries.
public let IMAGE_FLAG_INVERT: UInt32 = ShaderConstants.IMAGE_FLAG_INVERT
/// Every texel in this image slot has alpha 1.
public let IMAGE_FLAG_OPAQUE: UInt32 = ShaderConstants.IMAGE_FLAG_OPAQUE

extension ColorGamut {
    var renderImageFlag: UInt32 {
        switch self {
        case .srgb: 0
        case .displayP3: IMAGE_FLAG_DISPLAY_P3
        case .bt2020: IMAGE_FLAG_BT2020
        }
    }
}

/// Image wrap modes stored in `RenderInstance.params.w` for `KIND_IMAGE` (`shader_consts`, `#2091`).
public let IMAGE_WRAP_EXTEND: UInt32 = ShaderConstants.IMAGE_WRAP_EXTEND
public let IMAGE_WRAP_REPEAT: UInt32 = ShaderConstants.IMAGE_WRAP_REPEAT
public let IMAGE_WRAP_MIRROR: UInt32 = ShaderConstants.IMAGE_WRAP_MIRROR

/// Bias added to a fade width to tag an edge as using `ScrollFade.stops` (`render::STOP_FADE_BIAS`, `#1329`).
public let STOP_FADE_BIAS: Float = 131_072.0

/// Exact interior shadow plateau of the 4-tap Gaussian shadow integral (`shader_consts::SHADOW_INSIDE`).
public let SHADOW_INSIDE: Float = ShaderConstants.SHADOW_INSIDE

public let CONTINUOUS_K: Float = ShaderConstants.CONTINUOUS_K
public let NO_CLIP = SIMD4<Float>(-1e6, -1e6, 1e6, 1e6)
public let MAX_BACKDROP_BLURS: Int = BackdropPyramid.maxRecords
public let DEFAULT_LAYER_CACHE_BUDGET: UInt64 = LayerPolicy.defaultBudget

/// How far a corner of `radius` reaches along each edge (`render::corner_extent`).
/// Negative radii draw Apple's continuous corner, reaching `|radius| * CONTINUOUS_K`.
@inlinable
public func cornerExtent(_ radius: Float) -> Float {
    radius < 0 ? -radius * CONTINUOUS_K : radius
}

/// Reserve a high-word namespace per image or glyph atlas. GPU and web
/// upload receipts may outlive the runtime that produced them.
internal enum ImageAtlasRevisionSeed {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var nextSeed: UInt64 = 1

    static func allocate() -> UInt64 {
        lock.lock()
        let seed = nextSeed
        nextSeed &+= 1
        lock.unlock()
        return (seed << 32) | 1
    }
}

/// Layer composite blend mode (`render::Blend`).
public enum RenderBlend: UInt8, Sendable, Equatable {
    case sourceOver = 0
    case plusLighter = 1
}

public enum ClipCurve: UInt8, Hashable, Sendable {
    case circular, continuous
}

public let maxLayerBlurSigma: Float = 64

public func layerBlurSigma(_ value: Float) -> Float {
    value > 0 ? min(value, maxLayerBlurSigma) : 0
}

/// Specification for an isolated rendering scope (`render::LayerSpec`).
public struct LayerSpec: Sendable, Equatable {
    public var opacity: Float
    public var blend: RenderBlend
    public var clipCurve: ClipCurve
    public var blur: Float
    public var clipRadius: Float

    public init(
        opacity: Float = 1.0,
        blend: RenderBlend = .sourceOver,
        blur: Float = 0.0,
        clipRadius: Float = 0.0,
        clipCurve: ClipCurve = .circular
    ) {
        self.opacity = opacity
        self.blend = blend
        self.blur = blur
        self.clipRadius = clipRadius
        self.clipCurve = clipCurve
    }
}

/// Resource/pass counters for diagnostics (`render::LayerStats`).
public struct LayerStats: Sendable, Equatable {
    public var targets: Int = 0
    public var bytes: UInt64 = 0
    public var extraPasses: Int = 0
    public var allocations: UInt64 = 0
    public var cachedLayers: Int = 0
    public var cachedBytes: UInt64 = 0
    public var hits: UInt64 = 0
    public var misses: UInt64 = 0
    public var evictions: UInt64 = 0

    public init(
        targets: Int = 0,
        bytes: UInt64 = 0,
        extraPasses: Int = 0,
        allocations: UInt64 = 0,
        cachedLayers: Int = 0,
        cachedBytes: UInt64 = 0,
        hits: UInt64 = 0,
        misses: UInt64 = 0,
        evictions: UInt64 = 0
    ) {
        self.targets = targets
        self.bytes = bytes
        self.extraPasses = extraPasses
        self.allocations = allocations
        self.cachedLayers = cachedLayers
        self.cachedBytes = cachedBytes
        self.hits = hits
        self.misses = misses
        self.evictions = evictions
    }
}

/// The common 32-byte shader payload. Swift's production pipelines append a projection vector.
@frozen public struct PaintGlobals: Sendable, Equatable, BitwiseCopyable {
    public var viewport: SIMD2<Float>
    public var pad: SIMD2<Float>
    public var flags: SIMD4<Float>

    public init(viewport: SIMD2<Float> = .zero, pad: SIMD2<Float> = .zero, flags: SIMD4<Float> = .zero) {
        self.viewport = viewport
        self.pad = pad
        self.flags = flags
    }
}

/// Native 48-byte uniform block extending PaintGlobals with the current projection.
public struct RenderGlobals: Sendable, Equatable, BitwiseCopyable {
    public var viewport: SIMD2<Float>
    public var pad: SIMD2<Float>
    public var flags: SIMD4<Float>
    public var projection: SIMD4<Float>

    public var paintGlobals: PaintGlobals {
        get { PaintGlobals(viewport: viewport, pad: pad, flags: flags) }
        set { viewport = newValue.viewport; pad = newValue.pad; flags = newValue.flags }
    }

    public init(
        viewport: SIMD2<Float> = .zero,
        pad: SIMD2<Float> = .zero,
        flags: SIMD4<Float> = .zero,
        projection: SIMD4<Float> = .zero
    ) {
        self.viewport = viewport
        self.pad = pad
        self.flags = flags
        self.projection = projection
    }
}

/// Packed 64-byte 2D subpixel geometry uniform block (`4 × SIMD4<Float>`) shared across
/// Metal, OpenGL/GLES, and CPU Boot for non-stripe subpixel arrangements.
///
/// Each channel vector packs `(offsetX, offsetY, filterRadiusX, filterRadiusY)` in logical
/// pixel units (`offsetX > 0` = screen right / outline `+X`, `offsetY > 0` = screen down /
/// outline `-Y`). `params` packs `(strength, checkerboardParityFlip ? 1.0 : 0.0, parityFlipVertical ? 1.0 : 0.0, 0.0)`.
public struct RenderSubpixelGeometry: Sendable, Equatable, Hashable {
    public var red: SIMD4<Float>
    public var green: SIMD4<Float>
    public var blue: SIMD4<Float>
    public var params: SIMD4<Float>

    public static let none = RenderSubpixelGeometry()

    @inlinable
    public init(
        red: SIMD4<Float> = .zero,
        green: SIMD4<Float> = .zero,
        blue: SIMD4<Float> = .zero,
        params: SIMD4<Float> = .zero
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.params = params
    }

    /// True when a non-zero 2D subpixel geometry is configured.
    @inlinable
    public var isActive: Bool {
        self != .none
    }
}

// MARK: - 128-byte Upstream Instance ABI (`render::Instance`)

/// One instance in device pixels, matching upstream `render::Instance` (128 bytes, 8 x 16-byte vectors).
public struct RenderInstance: Sendable, Equatable, BitwiseCopyable {
    public var rect: SIMD4<Float>
    public var radii: SIMD4<Float>
    public var fill: SIMD4<Float>
    /// Cropped images carry their full source texel edges `[left, top, right, bottom]` here.
    /// Right and bottom are exclusive. Zero bounds use the image UV rectangle.
    public var border: SIMD4<Float>
    /// `[borderWidth / flag, kind, shadowSigma / bleed / soft, glyphGamma / scale / t1]`
    public var params: SIMD4<Float>
    /// Images use texel-space `[x, y, width, height]`, including fractional crops and signed spans.
    public var uv: SIMD4<Float>
    /// Clip bounds `[x0, y0, x1, y1]` in device pixels.
    public var clip: SIMD4<Float>
    /// Packed clip fade widths (f16 LTRB), origin offsets (4x unorm8), and packed rounded clip radii (`fade[3]`).
    public var fade: SIMD4<UInt32>

    public init(
        rect: SIMD4<Float> = .zero,
        radii: SIMD4<Float> = .zero,
        fill: SIMD4<Float> = .zero,
        border: SIMD4<Float> = .zero,
        params: SIMD4<Float> = .zero,
        uv: SIMD4<Float> = .zero,
        clip: SIMD4<Float> = NO_CLIP,
        fade: SIMD4<UInt32> = .zero
    ) {
        self.rect = rect
        self.radii = radii
        self.fill = fill
        self.border = border
        self.params = params
        self.uv = uv
        self.clip = clip
        self.fade = fade
    }

    public static let zero = RenderInstance(clip: .zero)

    /// Applies a uniform signed clip radius (negative = continuous corners) into `fade[3]`.
    public mutating func roundClip(_ radius: Float) {
        roundClipCorners(SIMD4<Float>(repeating: radius))
    }

    public mutating func roundClip(_ radius: Float, curve: ClipCurve) {
        let r: Float = radius.isFinite && radius > 0 ? radius : 0
        roundClip(curve == .continuous ? -r : r)
    }

    /// Packs per-corner signed clip radii `[tl, tr, br, bl]` into `fade[3]`.
    public mutating func roundClipCorners(_ radii: SIMD4<Float>) {
        fade.w = packClipRadii(clip: clip, radii: radii)
    }

    /// Begins an isolated scope (`Instance::begin_layer`).
    public static func beginLayer(
        bounds: SIMD4<Float>,
        clip: SIMD4<Float>,
        spec: LayerSpec = LayerSpec()
    ) -> RenderInstance {
        var inst = RenderInstance(
            rect: bounds,
            radii: .zero,
            fill: SIMD4<Float>(0, 0, 0, min(max(spec.opacity, 0), 1)),
            border: .zero,
            params: SIMD4<Float>(
                spec.blend == .plusLighter ? 1.0 : 0.0,
                KIND_LAYER,
                layerBlurSigma(spec.blur),
                0.0
            ),
            uv: .zero,
            clip: clip,
            fade: .zero
        )
        inst.roundClip(spec.clipRadius, curve: spec.clipCurve)
        return inst
    }

    /// Turns this layer composite `angle` radians clockwise about `pivot` (device pixels).
    public func turned(angle: Float, pivot: SIMD2<Float>) -> RenderInstance {
        var copy = self
        copy.border = SIMD4<Float>(0, angle, pivot.x, pivot.y)
        return copy
    }

    /// Closes an isolated scope (`Instance::end_layer`).
    public static func endLayer() -> RenderInstance {
        RenderInstance(
            rect: .zero,
            radii: .zero,
            fill: .zero,
            border: .zero,
            params: SIMD4<Float>(0, KIND_LAYER_END, 0, 0),
            uv: .zero,
            clip: .zero,
            fade: .zero
        )
    }

    /// Decoded `RenderPrimitiveKind` for `params.y`.
    @inlinable
    public var primitiveKind: RenderPrimitiveKind? {
        RenderPrimitiveKind.fromFloat(params.y)
    }

    /// The `El.effect` tag carried by a `KIND_EFFECT` record, or `nil` for any other primitive kind (`Instance::effect_mark`, `#2560`).
    @inlinable
    public func effectMarkValue() -> UInt32? {
        guard primitiveKind == .effect else { return nil }
        return effectMark(self)
    }

    public var isLCDGlyph: Bool {
        guard params.y == KIND_GLYPH else { return false }
        if radii.w > 0 {
            // A negative gamma is an atlas job, where mode 4 denotes a grouped tile.
            return (1.5..<2.5).contains(border.w) || (params.w >= 0 && (3.5..<4.5).contains(border.w))
        }
        return radii.x > 0.5 && !(uv.z > 0) && params.x == 0
    }

    /// Scales only the colour and opacity fields of this instance by `opacity`, leaving non-colour payloads untouched
    /// (`Instance::scale_opacity`, `#2148`). Mirrors `springs.wgsl`.
    public mutating func scaleOpacity(_ opacity: Float) {
        if opacity == 1.0 { return }
        guard let kind = primitiveKind else { return }
        let f = kind.opacityFields
        if isPerspectiveLayer || layerFadeStops != nil { fill.w *= opacity }
        else if f.fill { fill *= opacity }
        if f.border { border *= opacity }
        if f.uv { uv *= opacity }
        if f.paramsW { params.w *= opacity }
    }

    /// Which fields of this instance hold device-pixel points (`render/instance/place.rs`).
    public func points() -> InstancePoints {
        guard let kind = primitiveKind else { return .none }
        switch kind {
        case .segment:
            return InstancePoints(radiiXY: true, radiiZW: true)
        case .triangle:
            return InstancePoints(radiiXY: true, radiiZW: true, uvXY: true)
        case .glyph:
            return InstancePoints(radiiXY: radii.w > 0.0)
        case .image:
            return InstancePoints(borderXY: params.w > 1.5)
        case .layer:
            return InstancePoints(radiiXY: params.w != 1.0 && radii.w > 0.0, borderZW: !isAffineLayer && !isPerspectiveLayer && border.y != 0.0)
        case .rect, .shadow, .inset, .gradient, .dashed, .radial, .layerEnd, .effect, .backdropBlur:
            return .none
        }
    }

    /// Moves every geometry point this instance places by `(dx, dy)` device pixels, leaving `clip` untouched (`Instance::translate_geometry`).
    public mutating func translateGeometry(dx: Float, dy: Float) {
        let p = points()
        if dx != 0 { rect.x += dx }
        if dy != 0 { rect.y += dy }
        if p.radiiXY {
            if dx != 0 { radii.x += dx }
            if dy != 0 { radii.y += dy }
        }
        if p.radiiZW {
            if dx != 0 { radii.z += dx }
            if dy != 0 { radii.w += dy }
        }
        if p.borderXY {
            if dx != 0 { border.x += dx }
            if dy != 0 { border.y += dy }
        }
        if p.borderZW {
            if dx != 0 { border.z += dx }
            if dy != 0 { border.w += dy }
        }
        if p.uvXY {
            if dx != 0 { uv.x += dx }
            if dy != 0 { uv.y += dy }
        }
        if dx != 0 || dy != 0 {
            if isAffineLayer {
                uv.x += dx - (border.x * dx + border.y * dy)
                uv.y += dy - (border.z * dx + border.w * dy)
            } else if isPerspectiveLayer, case let .perspective(h) = layerTransform {
                self = perspective(translateHomography3x3(h, dx: dx, dy: dy))
            }
        }
    }

    /// Moves every point this instance places by `(dx, dy)` device pixels, including closed `clip` edges (`Instance::translate`).
    public mutating func translate(dx: Float, dy: Float) {
        translateGeometry(dx: dx, dy: dy)
        let openEdge: Float = 1e6
        if abs(clip.x) < openEdge && dx != 0 { clip.x += dx }
        if abs(clip.y) < openEdge && dy != 0 { clip.y += dy }
        if abs(clip.z) < openEdge && dx != 0 { clip.z += dx }
        if abs(clip.w) < openEdge && dy != 0 { clip.w += dy }
    }

    /// Hashes this instance relative to `origin` so translated instances produce identical hashes (`Instance::hash_relative`).
    public func hashRelative(origin: SIMD2<Float>, into hasher: inout Hasher) {
        // Match Rust's saturating as-i64 casts even for overflowing projections.
        @inline(__always) func quantize(_ value: Double) -> Int64 {
            if value.isNaN { return 0 }
            if value >= Double(Int64.max) { return .max }
            if value <= Double(Int64.min) { return .min }
            return Int64(value.rounded())
        }
        @inline(__always) func q(_ v: Float) -> Int64 { quantize(Double(v * 64)) }
        let p = points()
        hasher.combine(q(rect.x - origin.x))
        hasher.combine(q(rect.y - origin.y))
        hasher.combine(q(rect.z))
        hasher.combine(q(rect.w))
        func combineField(_ v: SIMD4<Float>, xy: Bool, zw: Bool) {
            if xy {
                hasher.combine(q(v.x - origin.x))
                hasher.combine(q(v.y - origin.y))
            } else {
                hasher.combine(v.x.bitPattern)
                hasher.combine(v.y.bitPattern)
            }
            if zw {
                hasher.combine(q(v.z - origin.x))
                hasher.combine(q(v.w - origin.y))
            } else {
                hasher.combine(v.z.bitPattern)
                hasher.combine(v.w.bitPattern)
            }
        }
        combineField(radii, xy: p.radiiXY, zw: p.radiiZW)
        if isPerspectiveLayer, case let .perspective(h) = layerTransform {
            let relative = translateHomography3x3(h, dx: -origin.x, dy: -origin.y)
            func small(_ v: Float) -> Int64 { quantize(Double(v) * 1024) }
            hasher.combine(relative[6] == 0 ? UInt32(0) : relative[6].bitPattern)
            hasher.combine(relative[7] == 0 ? UInt32(0) : relative[7].bitPattern)
            hasher.combine(small(relative[8]))
            hasher.combine(fill.w.bitPattern)
            for index in [0, 1, 3, 4] { hasher.combine(small(relative[index])) }
            combineField(params, xy: false, zw: false)
            hasher.combine(q(relative[2]))
            hasher.combine(q(relative[5]))
            hasher.combine(uv.z.bitPattern)
            hasher.combine(uv.w.bitPattern)
        } else {
            combineField(fill, xy: false, zw: false)
            combineField(border, xy: p.borderXY, zw: p.borderZW)
            combineField(params, xy: false, zw: false)
            if isAffineLayer {
                hasher.combine(q(uv.x + (border.x * origin.x + border.y * origin.y - origin.x)))
                hasher.combine(q(uv.y + (border.z * origin.x + border.w * origin.y - origin.y)))
                hasher.combine(uv.z.bitPattern)
                hasher.combine(uv.w.bitPattern)
            } else {
                combineField(uv, xy: p.uvXY, zw: false)
            }
        }
        let openEdge: Float = 1e6
        let clipVals = [clip.x, clip.y, clip.z, clip.w]
        for (k, edge) in clipVals.enumerated() {
            if abs(edge) < openEdge {
                hasher.combine(q(edge - (k & 1 == 0 ? origin.x : origin.y)))
            } else {
                hasher.combine(edge.bitPattern)
            }
        }
        hasher.combine(fade.x)
        hasher.combine(fade.y)
        hasher.combine(fade.z)
        hasher.combine(fade.w)
    }

    // MARK: - Canonical Quad, Layer & Damage Bounds (`render/instance.rs`, `#1224`)

    @inline(__always)
    private static func clampBand(rect: SIMD4<Float>, uv: SIMD4<Float>, lo: SIMD2<Float>, hi: SIMD2<Float>) -> SIMD4<Float> {
        let bx0 = max(lo.x, rect.x + uv.x)
        let by0 = max(lo.y, rect.y + uv.y)
        let bx1 = max(bx0, min(hi.x, rect.x - uv.z))
        let by1 = max(by0, min(hi.y, rect.y + uv.w))
        return SIMD4<Float>(bx0, by0, bx1, by1)
    }

    @inline(__always)
    private static func turnedGlyphBounds(_ rect: SIMD4<Float>, angle: Float) -> SIMD4<Float> {
        let s = sinf(angle)
        let c = cosf(angle)
        let w = abs(c) * rect.z + abs(s) * rect.w
        let h = abs(s) * rect.z + abs(c) * rect.w
        let x0 = rect.x + (rect.z - w) * 0.5
        let y0 = rect.y + (rect.w - h) * 0.5
        return SIMD4<Float>(x0, y0, x0 + w, y0 + h)
    }

    /// Upright bounding box of edges `[x0, y0, x1, y1]` turned `angle` radians clockwise about `pivot`.
    @inline(__always)
    public static func turnedBounds(_ r: SIMD4<Float>, angle: Float, pivot: SIMD2<Float>) -> SIMD4<Float> {
        let sn = sinf(angle)
        let c = cosf(angle)
        var minX = Float.infinity
        var minY = Float.infinity
        var maxX = -Float.infinity
        var maxY = -Float.infinity
        let corners: [(Float, Float)] = [(r.x, r.y), (r.z, r.y), (r.x, r.w), (r.z, r.w)]
        for (x, y) in corners {
            let dx = x - pivot.x
            let dy = y - pivot.y
            let qx = pivot.x + c * dx - sn * dy
            let qy = pivot.y + sn * dx + c * dy
            if qx < minX { minX = qx }
            if qy < minY { minY = qy }
            if qx > maxX { maxX = qx }
            if qy > maxY { maxY = qy }
        }
        return SIMD4<Float>(minX, minY, maxX, maxY)
    }

    private func boundsCore(damage: Bool, glyphRotPad: Float) -> SIMD4<Float>? {
        let kind = params.y
        if kind == KIND_RECT {
            let grow = ShaderConstants.GROW_RECT_PAD + params.z * ShaderConstants.GROW_RECT_SOFT
            let lo = SIMD2<Float>(rect.x - grow, rect.y - grow)
            let hi = damage
                ? SIMD2<Float>(rect.x + rect.z + grow, rect.y + rect.w + grow)
                : SIMD2<Float>(lo.x + rect.z + 2.0 * grow, lo.y + rect.w + 2.0 * grow)
            return uv.z < 0.0 ? Self.clampBand(rect: rect, uv: uv, lo: lo, hi: hi) : SIMD4<Float>(lo.x, lo.y, hi.x, hi.y)
        }
        if kind == KIND_GLYPH {
            if params.x != 0.0 {
                let tb = Self.turnedGlyphBounds(rect, angle: params.x)
                return SIMD4<Float>(tb.x - glyphRotPad, tb.y - glyphRotPad, tb.z + glyphRotPad, tb.w + glyphRotPad)
            }
            return SIMD4<Float>(rect.x, rect.y, rect.x + rect.z, rect.y + rect.w)
        }
        if kind == KIND_LAYER_END { return nil }
        if kind > ShaderConstants.UBER_MAX_KIND_THRESHOLD && (!damage || (kind != KIND_EFFECT && kind != KIND_BACKDROP_BLUR)) { return nil }
        let grow: Float
        switch primitiveKind {
        case .shadow: grow = params.z * ShaderConstants.GROW_SHADOW_SIGMA + ShaderConstants.GROW_SHADOW_PAD
        case .inset, .segment, .triangle, .image, .layer, .backdropBlur: grow = ShaderConstants.GROW_FLAT
        case .effect: grow = max(0.0, params.z) + 1.0
        default: grow = ShaderConstants.GROW_RECT_PAD + params.z * ShaderConstants.GROW_RECT_SOFT
        }
        let lo = SIMD2<Float>(rect.x - grow, rect.y - grow)
        let hi = damage
            ? SIMD2<Float>(rect.x + rect.z + grow, rect.y + rect.w + grow)
            : SIMD2<Float>(lo.x + rect.z + 2.0 * grow, lo.y + rect.w + 2.0 * grow)
        if kind == KIND_SHADOW && uv.z < 0.0 {
            return Self.clampBand(rect: rect, uv: uv, lo: lo, hi: hi)
        }
        if kind == KIND_LAYER, let transform = layerTransform {
            return transform.bounds(SIMD4(lo.x, lo.y, hi.x, hi.y))
        }
        return SIMD4<Float>(lo.x, lo.y, hi.x, hi.y)
    }

    /// Axis-aligned device-pixel bounds `[x0, y0, x1, y1]` of the quad drawn by `base_vs`, before clipping (`#1224`).
    public func quadBounds() -> SIMD4<Float>? {
        boundsCore(damage: false, glyphRotPad: 0.0)
    }

    /// Pre-clip device-pixel bounds for partial damage (`quadBounds` plus `KIND_EFFECT` and `KIND_BACKDROP_BLUR`, `#1224`).
    public func damageQuadBounds() -> SIMD4<Float>? {
        boundsCore(damage: true, glyphRotPad: 0.0)
    }

    /// Device-pixel bounds `[x0, y0, x1, y1]` this instance contributes to an enclosing isolated layer,
    /// intersected with `clip` (`Instance::layer_bounds`, `#1224`).
    public func layerBounds() -> SIMD4<Float> {
        if params.y == KIND_LAYER || params.y == KIND_LAYER_END { return .zero }
        return layerBoundsNonScope()
    }

    /// Faster path for callers that have already handled both layer markers.
    public func layerBoundsNonScope() -> SIMD4<Float> {
        let kind = params.y
        let raw: SIMD4<Float>
        if kind == KIND_GLYPH && params.x != 0.0 {
            raw = Self.turnedGlyphBounds(rect, angle: params.x)
        } else {
            let grow: Float
            if kind == KIND_GLYPH {
                grow = ShaderConstants.GROW_GLYPH
            } else if kind == KIND_SHADOW {
                grow = params.z * ShaderConstants.GROW_SHADOW_SIGMA + ShaderConstants.GROW_SHADOW_PAD
            } else if kind == KIND_EFFECT {
                grow = params.z + 1.0
            } else if kind == KIND_RECT || kind == KIND_GRADIENT || kind == KIND_DASHED || kind == KIND_RADIAL {
                grow = ShaderConstants.GROW_RECT_PAD + params.z * ShaderConstants.GROW_RECT_SOFT
            } else {
                grow = ShaderConstants.GROW_FLAT
            }
            let lo = SIMD2<Float>(rect.x - grow, rect.y - grow)
            let hi = SIMD2<Float>(rect.x + rect.z + grow, rect.y + rect.w + grow)
            if (kind == KIND_RECT || kind == KIND_SHADOW) && uv.z < 0.0 {
                raw = Self.clampBand(rect: rect, uv: uv, lo: lo, hi: hi)
            } else {
                raw = SIMD4<Float>(lo.x, lo.y, hi.x, hi.y)
            }
        }
        return SIMD4<Float>(
            max(raw.x, clip.x),
            max(raw.y, clip.y),
            min(raw.z, clip.z),
            min(raw.w, clip.w)
        )
    }

    /// Rasterized pixel bounds `[x0, y0, x1, y1)` within a `width × height` target (`Instance::pixel_bounds`, `#1224`).
    public func pixelBounds(width w: Int32, height h: Int32) -> SIMD4<Int32> {
        guard clip.z > clip.x, clip.w > clip.y,
              let b = boundsCore(damage: false, glyphRotPad: 1.0) else { return .zero }
        func first(_ v: Float) -> Float { ceilf(v - 0.5) }
        let x0 = max(0.0, max(first(b.x), floorf(clip.x - 0.5)))
        let y0 = max(0.0, max(first(b.y), floorf(clip.y - 0.5)))
        let x1 = min(Float(w), min(first(b.z), ceilf(clip.z + 0.5)))
        let y1 = min(Float(h), min(first(b.w), ceilf(clip.w + 0.5)))
        guard x1 > x0 && y1 > y0 else { return .zero }
        // Float(Int32.max) rounds up to 2^31. Clamp before the
        // narrow conversion, even on a very large synthetic viewport.
        return SIMD4<Int32>(Int32(x0), Int32(y0), Int32(exactly: x1) ?? w, Int32(exactly: y1) ?? h)
    }
}

/// Losslessly encodes a `UInt64` across 4 `Float` lanes using 16-bit integer chunks (free of NaN hazards).
@inline(__always)
public func packU64ToFloat4(_ value: UInt64) -> SIMD4<Float> {
    SIMD4<Float>(
        Float(value & 0xFFFF),
        Float((value >> 16) & 0xFFFF),
        Float((value >> 32) & 0xFFFF),
        Float((value >> 48) & 0xFFFF)
    )
}

/// Decodes a `UInt64` previously encoded with `packU64ToFloat4(_:)`.
@inline(__always)
public func unpackFloat4ToU64(_ v: SIMD4<Float>) -> UInt64 {
    let a = UInt64(max(0, min(65535, Int(v.x.rounded()))))
    let b = UInt64(max(0, min(65535, Int(v.y.rounded()))))
    let c = UInt64(max(0, min(65535, Int(v.z.rounded()))))
    let d = UInt64(max(0, min(65535, Int(v.w.rounded()))))
    return a | (b << 16) | (c << 32) | (d << 48)
}

/// Tracks which `(nodeId, signature)` cached layers are currently resident in GPU `LayersPool` memory so
/// `Runtime` can elide unchanged cached subtrees (`cache_layer.rs`).
public final class ResidentLayerTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [UInt64: UInt64] = [:]
    private var tiles: [UInt64: ResidentTileEntry] = [:]
    private weak var publisher: AnyObject?
    private var nestedElision = true

    /// CPU offscreen subscenes are rasterized independently. Their inner
    /// cache scopes must include the original drawing commands.
    var supportsNestedElision: Bool {
        lock.lock()
        defer { lock.unlock() }
        return nestedElision
    }
    private var available: (@Sendable () -> Bool)?
    private var residencyRevision: UInt64 = 0

    /// Finishing a GPU upload may make an unchanged paint eligible for
    /// elision. Eviction requires the opposite, a fresh command stream with
    /// the previously elided children. A pending Metal submission may also
    /// change usability without publishing a different set of layers.
    func idleResidency() -> (revision: UInt64, available: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (residencyRevision, available?() != false)
    }

    private func insertLocked(nodeId: UInt64, signature: UInt64) {
        let changed = entries.updateValue(signature, forKey: nodeId) != signature
        if tiles.removeValue(forKey: nodeId) != nil || changed { residencyRevision &+= 1 }
    }

    private func removeLocked(nodeId: UInt64) {
        if entries.removeValue(forKey: nodeId) != nil {
            tiles.removeValue(forKey: nodeId)
            residencyRevision &+= 1
        }
    }

    public init() {}

    public func isResident(nodeId: UInt64, signature: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[nodeId] == signature && tiles[nodeId] == nil && available?() != false
    }

    /// A tiled cache is only resident for a specific viewport. Check both
    /// the snapped layer extent and each intersecting coordinate together
    /// under the owner lock, so an eviction cannot split the two reads.
    enum Coverage { case missing, monolithic, tiled }

    func coverage(nodeId: UInt64, signature: UInt64, edges: SIMD4<Float>,
                  visible: SIMD4<Float>, allowTiles: Bool) -> Coverage {
        lock.lock()
        defer { lock.unlock() }
        guard entries[nodeId] == signature, available?() != false else { return .missing }
        if let tile = tiles[nodeId] {
            guard allowTiles, tile.covers(signature: signature, edges: edges, visible: visible) else {
                return .missing
            }
            return .tiled
        }
        guard edges.z - edges.x <= 4096 && edges.w - edges.y <= 4096 else { return .missing }
        return .monolithic
    }

    public func markResident(nodeId: UInt64, signature: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        insertLocked(nodeId: nodeId, signature: signature)
    }

    public func evict(nodeId: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        removeLocked(nodeId: nodeId)
    }

    public func replaceAll(with active: [UInt64: UInt64]) {
        lock.lock()
        defer { lock.unlock() }
        if publisher != nil || !nestedElision || entries != active || !tiles.isEmpty { residencyRevision &+= 1 }
        publisher = nil
        nestedElision = true
        available = nil
        entries = active
        tiles.removeAll()
    }

    /// A viewport may migrate between devices. Only its current cache owner can
    /// publish residency or clear entries during context teardown.
    func acquire(for owner: AnyObject) -> Bool {
        acquire(for: owner, supportsNestedElision: true)
    }

    func acquire(for owner: AnyObject, supportsNestedElision: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if publisher === owner { return false }
        residencyRevision &+= 1
        publisher = owner
        nestedElision = supportsNestedElision
        available = nil
        entries.removeAll(keepingCapacity: true)
        tiles.removeAll(keepingCapacity: true)
        return true
    }

    func publish(_ active: [UInt64: UInt64], from owner: AnyObject) {
        publish(active, tiles: [:], from: owner)
    }

    func publish(_ active: [UInt64: UInt64], tiles tiled: [UInt64: ResidentTileEntry], from owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        guard publisher === owner else { return }
        var next = active
        for (node, entry) in tiled where next[node] != entry.signature { next[node] = entry.signature }
        if entries != next || tiles != tiled { residencyRevision &+= 1 }
        entries = next
        tiles = tiled
    }

    func setAvailability(_ check: (@Sendable () -> Bool)?, from owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        if publisher === owner { available = check }
    }

    func markResident(nodeId: UInt64, signature: UInt64, from owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        if publisher === owner { insertLocked(nodeId: nodeId, signature: signature) }
    }

    func evict(nodeId: UInt64, from owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        if publisher === owner { removeLocked(nodeId: nodeId) }
    }

    func release(_ owner: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        if publisher === owner {
            residencyRevision &+= 1
            publisher = nil
            nestedElision = true
            available = nil
            entries.removeAll()
            tiles.removeAll()
        }
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        if !entries.isEmpty { residencyRevision &+= 1 }
        entries.removeAll()
        tiles.removeAll()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return available?() == false ? 0 : entries.count
    }

    public var isEmpty: Bool { count == 0 }
}

// MARK: - IEEE-754 f16 + Fade & Clip Radii Packing

@inline(__always)
public func f32ToF16Bits(_ value: Float) -> UInt16 {
    OraclePrimitive.float32To16Bits(value)
}

@inline(__always)
public func f16BitsToF32(_ bits: UInt16) -> Float {
    OraclePrimitive.float16BitsTo32(bits)
}

/// Bit-exact pure-u32 IEEE-754 binary16 decoder matching `unpack_f16` in `clip.wgsl` (`#1564`, `#1778`).
@inline(__always)
public func unpackF16(_ h: UInt32) -> Float {
    let sign = (h & 0x8000) << 16
    let exp = (h >> 10) & 0x1F
    let mant = h & 0x03FF
    let sub = sign | (Float(mant) * (1.0 / 16_777_216.0)).bitPattern
    let norm = sign | ((exp &+ 112) << 23) | (mant << 13)
    let infNan = sign | 0x7F80_0000 | (mant << 13) | (mant != 0 ? 0x0040_0000 : 0)
    let bits: UInt32 = (exp == 0) ? sub : ((exp == 31) ? infNan : norm)
    return Float(bitPattern: bits)
}

/// Bit-exact pure-u32 pair binary16 decoder matching `unpack_f16x2` in `clip.wgsl` (`#1564`).
@inline(__always)
public func unpackF16x2(_ packed: UInt32) -> SIMD2<Float> {
    SIMD2<Float>(unpackF16(packed & 0xFFFF), unpackF16(packed >> 16))
}

/// Packs up to 3 interior `ScrollFadeStop` points into 2 exact 24-bit integer floats (`1/200` quantization)
/// for `RenderGlobals.flags.zw` (`ScrollFade::stops`, `#1329`).
public func packFadeStops(_ stops: [ScrollFadeStop]) -> SIMD2<Float> {
    var pts = stops
        .filter { $0.t.isFinite && $0.alpha.isFinite }
        .prefix(3)
        .map { (min(max($0.t, 0.0), 1.0), min(max($0.alpha, 0.0), 1.0)) }
        .sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 < rhs.1
        }
    var maxA: Float = 0.0
    for idx in pts.indices {
        maxA = max(maxA, pts[idx].1)
        pts[idx].1 = maxA
    }
    var arr: [(Float, Float)] = [(1.0, 1.0), (1.0, 1.0), (1.0, 1.0)]
    for (idx, pt) in pts.enumerated() {
        arr[idx] = pt
    }
    @inline(__always) func q(_ v: Float) -> UInt32 {
        UInt32((min(max(v, 0.0), 1.0) * 200.0).rounded())
    }
    let lo = q(arr[0].0) | (q(arr[0].1) << 8) | (q(arr[1].0) << 16)
    let hi = q(arr[1].1) | (q(arr[2].0) << 8) | (q(arr[2].1) << 16)
    return SIMD2<Float>(Float(lo), Float(hi))
}

/// Unpacks `RenderGlobals.flags.zw` into the 4-element piecewise-linear stop arrays `(ts, ys)` (`clip.wgsl`).
@inline(__always)
public func unpackFadeStops(_ stops: SIMD2<Float>) -> (ts: SIMD4<Float>, ys: SIMD4<Float>) {
    let lo = UInt32(max(0.0, stops.x) + 0.5)
    let hi = UInt32(max(0.0, stops.y) + 0.5)
    let inv: Float = 1.0 / 200.0
    let ts = SIMD4<Float>(
        Float(lo & 0xFF),
        Float((lo >> 16) & 0xFF),
        Float((hi >> 8) & 0xFF),
        200.0
    ) * inv
    let ys = SIMD4<Float>(
        Float((lo >> 8) & 0xFF),
        Float(hi & 0xFF),
        Float((hi >> 16) & 0xFF),
        200.0
    ) * inv
    return (ts, ys)
}

/// Evaluates `ScrollFade::stops` piecewise-linear ramp matching `clip.wgsl::ramp_stops` (`#1329`).
@inline(__always)
public func rampFadeStops(_ d: Float, fade: Float, ts: SIMD4<Float>, ys: SIMD4<Float>) -> Float {
    if fade == 0.0 {
        return min(max(d + 0.5, 0.0), 1.0)
    }
    let w = abs(fade)
    if d >= w { return 1.0 }
    if d <= 0.0 { return 0.0 }
    let x = d / w
    var px: Float = 0.0
    var py: Float = 0.0
    for k in 0..<4 {
        let nx = ts[k]
        let ny = ys[k]
        if x <= nx {
            let span = nx - px
            if span > 1e-6 {
                let t = (x - px) / span
                return py + (ny - py) * t
            }
            return ny
        }
        px = nx
        py = ny
    }
    return 1.0
}

/// Packs per-edge soft/linear/stops clip fade widths and inward origin offsets (`render::pack_fade`, `#1329`).
/// Width > `STOP_FADE_BIAS` tags an edge as using explicit stops (bit 7 of its offset byte); offsets quantize to 7 bits (`0..127`).
public func packFade(
    width: SIMD4<Float>,
    origin: SIMD4<Float>,
    clip: SIMD4<Float>
) -> SIMD4<UInt32> {
    var halves = SIMD4<UInt32>.zero
    var offsets: UInt32 = 0
    for edge in 0..<4 {
        let isStops = width[edge] > STOP_FADE_BIAS
        let rawW = isStops ? (width[edge] - STOP_FADE_BIAS) : width[edge]
        halves[edge] = UInt32(f32ToF16Bits(min(max(rawW, -65504.0), 65504.0)))
        let distance = edge < 2 ? (clip[edge] - origin[edge]) : (origin[edge] - clip[edge])
        let w = abs(rawW)
        let offset: Float = w > 0 ? min(max(0.0, distance / w), 1.0) : 0.0
        let byte = min(UInt32(offset * 127.0 + 0.5), 127) | (isStops ? 0x80 : 0)
        offsets |= byte << (edge * 8)
    }
    return SIMD4<UInt32>(halves[0] | (halves[1] << 16), halves[2] | (halves[3] << 16), offsets, 0)
}

/// Decodes widths and normalized 7-bit origin offsets from packed `fade` (`render::unpack_fade`, `#1329`).
public func unpackFade(_ fade: SIMD4<UInt32>) -> (width: SIMD4<Float>, offset: SIMD4<Float>) {
    let w = SIMD4<Float>(
        f16BitsToF32(UInt16(fade.x & 0xFFFF)),
        f16BitsToF32(UInt16((fade.x >> 16) & 0xFFFF)),
        f16BitsToF32(UInt16(fade.y & 0xFFFF)),
        f16BitsToF32(UInt16((fade.y >> 16) & 0xFFFF))
    )
    let o = SIMD4<Float>(
        Float(fade.z & 0x7F) / 127.0,
        Float((fade.z >> 8) & 0x7F) / 127.0,
        Float((fade.z >> 16) & 0x7F) / 127.0,
        Float((fade.z >> 24) & 0x7F) / 127.0
    )
    return (w, o)
}

/// Packs per-corner signed clip radii `[tl, tr, br, bl]` into `RenderInstance.fade.w` (`render::pack_clip_radii`).
public func packClipRadii(clip: SIMD4<Float>, radii: SIMD4<Float>) -> UInt32 {
    typealias ABI = ShaderConstants
    let width = clip.z - clip.x, height = clip.w - clip.y
    guard width > 0, height > 0 else { return 0 }
    let half = min(width, height) * 0.5
    let maxUniform = Float(bitPattern: ABI.CLIP_RADII_MIXED_TAG - 1)
    let limit = min(half, maxUniform)
    var clamped = SIMD4<Float>.zero
    for edge in 0..<4 where !radii[edge].isNaN {
        let r = min(abs(radii[edge]), limit)
        clamped[edge] = radii[edge] < 0 && r > 0 ? -r : r
    }
    if clamped[0] == clamped[1] && clamped[1] == clamped[2] && clamped[2] == clamped[3] {
        return clamped[0] == 0.0 ? 0 : clamped[0].bitPattern
    }
    let continuous = clamped.min() < 0
    let coarse = max(-clamped.min(), clamped.max()) > Float(ABI.CLIP_RADII_LANE_MASK) * ABI.CLIP_RADII_FINE_STEP
    let invStep: Float = 1 / (coarse ? ABI.CLIP_RADII_COARSE_STEP : ABI.CLIP_RADII_FINE_STEP)
    var bits: UInt32 = ABI.CLIP_RADII_MIXED_TAG
        | (continuous ? ABI.CLIP_RADII_CONTINUOUS_BIT : 0)
        | (coarse ? ABI.CLIP_RADII_COARSE_BIT : 0)
    for idx in 0..<4 {
        let q = UInt32(min((abs(clamped[idx]) * invStep).rounded(), Float(ABI.CLIP_RADII_LANE_MASK)))
        bits |= q << (idx * Int(ABI.CLIP_RADII_LANE_BITS))
    }
    return bits
}

/// Decodes `RenderInstance.fade.w` into four signed corner radii `[tl, tr, br, bl]`.
public func unpackClipRadii(_ w: UInt32) -> SIMD4<Float> {
    typealias ABI = ShaderConstants
    if w == 0 {
        return .zero
    }
    if (w & ABI.CLIP_RADII_MIXED_TAG) != ABI.CLIP_RADII_MIXED_TAG {
        return SIMD4<Float>(repeating: Float(bitPattern: w))
    }
    let step: Float = (w & ABI.CLIP_RADII_COARSE_BIT) != 0 ? ABI.CLIP_RADII_COARSE_STEP : ABI.CLIP_RADII_FINE_STEP
    let sign: Float = (w & ABI.CLIP_RADII_CONTINUOUS_BIT) != 0 ? -1.0 : 1.0
    func corner(_ idx: Int) -> Float {
        let q = (w >> (idx * Int(ABI.CLIP_RADII_LANE_BITS))) & ABI.CLIP_RADII_LANE_MASK
        return q == 0 ? 0.0 : Float(q) * step * sign
    }
    return SIMD4<Float>(corner(0), corner(1), corner(2), corner(3))
}

@inlinable
public func effectMark(_ instance: RenderInstance) -> UInt32 {
    // A supplied frame may carry malformed floats. Match the saturating
    // Rust float-to-unsigned cast before combining the two packed halves.
    func half(_ value: Float) -> UInt32 {
        if !(value > 0) { return 0 }
        if value >= Float(UInt32.max) { return 0xffff }
        return UInt32(value) & 0xffff
    }
    return half(instance.border.x) | (half(instance.border.y) << 16)
}

@inlinable
public func packU64F32(_ v: UInt64) -> SIMD4<Float> {
    SIMD4<Float>(
        Float(v & 0xFFFF),
        Float((v >> 16) & 0xFFFF),
        Float((v >> 32) & 0xFFFF),
        Float((v >> 48) & 0xFFFF)
    )
}

@inlinable
public func unpackU64F32(_ a: SIMD4<Float>) -> UInt64 {
    (UInt64(a.x) & 0xFFFF)
        | ((UInt64(a.y) & 0xFFFF) << 16)
        | ((UInt64(a.z) & 0xFFFF) << 32)
        | ((UInt64(a.w) & 0xFFFF) << 48)
}

/// Closes a runtime scope, folding empty, single-draw and disjoint groups back into the direct path (`render::end_layer`).
public func foldEndLayer(
    instances: inout [RenderInstance],
    surfaces: inout [SurfaceDraw],
    marks: inout [UInt32],
    start: Int,
    surfaceStart: Int
) {
    let primitives = instances.count - start - 1
    let videos = surfaces.count - surfaceStart
    let scope = instances[start]
    let unmasked: Bool
    if primitives == 1 {
        unmasked = instances[start + 1].clip == NO_CLIP && instances[start + 1].fade == .zero
    } else if videos == 1 {
        unmasked = surfaces[surfaceStart].clip == NO_CLIP && surfaces[surfaceStart].clipFade == .zero
    } else {
        unmasked = true
    }
    let transferClip = scope.fade.w == 0 && unmasked
    let fadedEffect = primitives == 1
        && (instances[start + 1].params.y == KIND_EFFECT || instances[start + 1].params.y == KIND_BACKDROP_BLUR)
        && scope.fill.w != 1.0
    if !fadedEffect
        && primitives + videos <= 1
        && (primitives + videos == 0 || (scope.border.y == 0 && scope.radii == .zero))
        && scope.params.x == 0
        && scope.params.z == 0
        && (scope.params.w == 0 || (primitives + videos == 0 && (scope.isAffineLayer || scope.isPerspectiveLayer || scope.layerFadeStops != nil)))
        && (transferClip || (scope.clip == NO_CLIP && scope.fade == .zero))
    {
        let opacity = scope.fill.w
        if primitives == 1 {
            var inst = instances[start + 1]
            if transferClip {
                inst.clip = scope.clip
                inst.fade = scope.fade
            }
            inst.scaleOpacity(opacity)
            instances[start + 1] = inst
        }
        if videos == 1 {
            if transferClip {
                surfaces[surfaceStart].clip = scope.clip
                surfaces[surfaceStart].clipFade = scope.fade
            }
            surfaces[surfaceStart].opacity *= opacity
            if surfaces[surfaceStart].beforeInstance > 0 {
                surfaces[surfaceStart].beforeInstance -= 1
            }
        }
        instances.remove(at: start)
        if marks.count > start {
            marks.remove(at: start)
        }
    } else if videos == 0, primitives >= 2,
              DisjointLayerFold.apply(&instances, start: start, count: primitives) {
        if marks.indices.contains(start) { marks.remove(at: start) }
    } else {
        instances.append(.endLayer())
        if start < marks.count {
            marks.append(marks[start])
        }
    }
}

// MARK: - Effect Slots (`EffectSite` / `EffectHook` / `EffectPhase` / `EffectBackdropHook`)

#if canImport(Metal)
import Metal
#endif

/// Where a compositor is asked to draw an effect slot (`MetalRenderer.drawRangeWith` / `drawWith*`).
public struct EffectSite {
    public var slant: Float { instance.effectSlant }
    /// Swift compositor callbacks number effects in order, starting at zero.
    public let index: UInt32
    /// Position in the frame's full instance stream, including non-effect draws.
    /// Use this to match an authored `EffectSlot.index` (Rust `EffectSite::index`).
    public internal(set) var instanceIndex: UInt32
    public let instance: RenderInstance
    public let mark: UInt32
    public let data: SIMD4<Float>
    public let scale: Float
    public let pixelSize: (width: Int, height: Int)
    public let origin: SIMD2<Float>
    /// Storage of the color attachment sampled and blended by the hook.
    /// Both the root and an isolated group may use the same format.
    public internal(set) var format: GpuTextureFormat
    public let inLayer: Bool
    public let opacity: Float
    public let turn: Float
    public let srgbBlend: Bool
    /// Packed explicit scroll-fade stops (`Globals::flags.zw`), matching `EffectSite::fade_stops`.
    public let fadeStops: SIMD2<Float>
    /// The scissor Rune set for the slot (`[x, y, width, height]` in this pass's target pixels):
    /// its clip rectangle, cut to the region the frame redraws. A hook that sets a scissor of its
    /// own keeps inside this one: on a partial frame (`Compositor.partialFrames`), drawing outside
    /// it would paint over pixels the frame keeps from the last (`EffectSite::scissor`, `73a372dd6`).
    public internal(set) var scissor: SIMD4<UInt32> = .zero
    #if canImport(Metal)
    public let pixelFormat: MTLPixelFormat
    public let backdrop: MTLTexture?

    public init(
        index: UInt32,
        instance: RenderInstance,
        mark: UInt32,
        data: SIMD4<Float>,
        scale: Float,
        pixelFormat: MTLPixelFormat,
        origin: SIMD2<Float>,
        pixelSize: (width: Int, height: Int),
        inLayer: Bool,
        opacity: Float = 1.0,
        turn: Float = 0.0,
        srgbBlend: Bool,
        backdrop: MTLTexture?,
        fadeStops: SIMD2<Float> = .zero
    ) {
        self.index = index
        self.instanceIndex = index
        self.instance = instance
        self.mark = mark
        self.data = data
        self.scale = scale
        self.pixelFormat = pixelFormat
        switch pixelFormat {
        case .bgra8Unorm: format = .bgra8Unorm
        case .bgra8Unorm_srgb: format = .bgra8UnormSrgb
        case .rgba8Unorm: format = .rgba8Unorm
        case .rgba8Unorm_srgb: format = .rgba8UnormSrgb
        case .rgb10a2Unorm: format = .rgb10a2Unorm
        case .rgba16Float: format = .rgba16Float
        case _ where pixelFormat.compactWideColor != nil: format = .rgba16Float
        case .rgba32Float: format = .rgba32Float
        default:
            format = GpuTextureFormat.allCases.first { $0.metalPixelFormat == pixelFormat }
                ?? (srgbBlend ? .rgba8Unorm : .rgba8UnormSrgb)
        }
        self.origin = origin
        self.pixelSize = pixelSize
        self.inLayer = inLayer
        self.opacity = opacity
        self.turn = turn
        self.srgbBlend = srgbBlend
        self.backdrop = backdrop
        self.fadeStops = fadeStops
    }
    #else
    public init(
        index: UInt32,
        instance: RenderInstance,
        mark: UInt32,
        data: SIMD4<Float>,
        scale: Float,
        origin: SIMD2<Float>,
        pixelSize: (width: Int, height: Int),
        inLayer: Bool,
        opacity: Float = 1.0,
        turn: Float = 0.0,
        srgbBlend: Bool,
        fadeStops: SIMD2<Float> = .zero,
        format: GpuTextureFormat? = nil
    ) {
        self.format = format ?? (srgbBlend ? .rgba8Unorm : .rgba8UnormSrgb)
        self.index = index
        self.instanceIndex = index
        self.instance = instance
        self.mark = mark
        self.data = data
        self.scale = scale
        self.origin = origin
        self.pixelSize = pixelSize
        self.inLayer = inLayer
        self.opacity = opacity
        self.turn = turn
        self.srgbBlend = srgbBlend
        self.fadeStops = fadeStops
    }
    #endif
}

#if canImport(Metal)
public enum EffectPhase {
    /// Outside any active render command encoder, after target->backdrop copy completes.
    case backdrop(MTLCommandBuffer)
    /// Inside the open render command encoder at the slot's painter position (scissor already clipped).
    case draw(MTLRenderCommandEncoder)
}

public typealias EffectHook = (MTLRenderCommandEncoder, EffectSite) -> Void
public typealias EffectBackdropHook = (EffectPhase, EffectSite) -> Void
#endif

// MARK: - RenderFrame (Full Upstream Frame Payload)

/// All writes between two published snapshots of the runtime's image texture.
internal struct ImageAtlasPatch: Sendable {
    let fromRevision: UInt64
    var edges: SIMD4<Int>

    mutating func include(_ rect: SIMD4<Int>) {
        edges = RuntimeRect.union(edges, rect)
    }
}

internal typealias GlyphAtlasPatch = ImageAtlasPatch

/// Complete device-pixel frame built by `Runtime.renderFrame(at:)` matching upstream `render::Instance`.
public struct RenderFrame: Sendable {
    /// Captures whose children the painter omitted in favor of a resident texture.
    /// A frame captured on another device cannot recreate those pixels on its own.
    var elidedLayers: [(index: Int, node: UInt64, signature: UInt64)] = []
    public var width: Int
    public var height: Int
    public var srgbBlend: Bool
    public var clearColor: SIMD4<Float>
    internal private(set) var baseGlyphAtlas: R8Atlas
    internal var maskFills: OutlineMaskPlan?
    internal private(set) var baseGlyphPages: [R8Atlas] = []
    internal var glyphPageFills: [OutlineMaskPlan?] = []
    internal var glyphPageRevisions: [UInt64] = []
    // Separate appends from invalidations. Public atlas mutation clears
    // this evidence along with the incremental texture upload receipts.
    internal var glyphGlobalClock: UInt64?
    internal var glyphPageEpochs: [UInt64] = []
    internal var glyphOverwriteEpochs: [UInt64] = []
    internal var glyphRasterized: UInt64 = 0
    internal var rawGlyphPageRevisions: [UInt64] = []
    internal var rawGlyphPagePatches: [GlyphAtlasPatch?] = []
    internal var glyphPagePatches: [GlyphAtlasPatch?] = []
    internal var baseGlyphUsedRows: Int?
    internal var glyphPageRows: [GlyphPageRows] = []

    private mutating func invalidateGlyphReceipts() {
        baseGlyphUsedRows = nil
        glyphPageRows = []
        glyphPageRevisions = []
        glyphGlobalClock = nil
        glyphPageEpochs = []
        glyphOverwriteEpochs = []
        glyphRasterized = 0
        rawGlyphPageRevisions = []
        rawGlyphPagePatches = []
        glyphPagePatches = []
    }

    /// Separate glyph mask textures in painter page order, including page zero when paged.
    public var glyphPages: [R8Atlas] {
        get {
            guard !glyphPageFills.isEmpty else { return baseGlyphPages }
            return baseGlyphPages.enumerated().map { i, base in
                glyphPageFills.indices.contains(i) ? glyphPageFills[i]?.cpuAtlas() ?? base : base
            }
        }
        set {
            baseGlyphPages = newValue
            maskFills = nil
            glyphPageFills = []
            invalidateGlyphReceipts()
        }
    }
    /// The primary mask texture. Each glyph instance selects a texture in `glyphPages`
    /// with `params.z` and uses page-local texel coordinates. Call `flattenedGlyphPages()`
    /// to obtain a matching single texture and rebased draw list for a legacy renderer.
    public var glyphs: R8Atlas {
        get { maskFills?.cpuAtlas() ?? glyphPageFills.first.flatMap { $0 }?.cpuAtlas() ?? baseGlyphPages.first ?? baseGlyphAtlas }
        set {
            baseGlyphAtlas = newValue
            if !baseGlyphPages.isEmpty { baseGlyphPages[0] = newValue }
            maskFills = nil
            if !glyphPageFills.isEmpty { glyphPageFills[0] = nil }
            invalidateGlyphReceipts()
        }
    }
    public var glyphGeneration: UInt64 { didSet { invalidateGlyphReceipts() } }
    /// Vector glyph curves for Windfoil and the optional RGB coverage pass.
    public var outlines: RenderOutlineAtlas?
    internal var imagePatch: ImageAtlasPatch?
    // Only the runtime can vouch for a partial upload. Editing a public frame invalidates its receipts.
    internal var imagePageRevisions: [UInt64] = []
    internal var imagePagePatches: [ImageAtlasPatch?] = []
    // Exact dirty subregions of each atlas allocation. A frame edited through
    // its public image properties cannot vouch for either its slots or bytes.
    internal var imageDamage: DirtyImages = .whole
    // The atlas owner and its residency scope travel with value copies. Replay and
    // overlay submissions must keep head textures pinned until command handoff.
    internal var imageAtlasID: UInt64?
    /// Unbudgeted atlases also publish a structural identity. A same-layout
    /// shelf write can change pixels without changing instance UV addresses.
    internal var imageLayoutSource: UInt64?
    internal var imageLayoutGeneration: UInt64?
    internal var imageBudgetScope: UInt64?
    private mutating func invalidateImagePatches() {
        imagePatch = nil
        imageLayoutSource = nil
        imageLayoutGeneration = nil
        imagePageRevisions = []
        imagePagePatches = []
        imageDamage = .whole
    }

    public var images: RGBA8Atlas {
        didSet { invalidateImagePatches() }
    }
    public var imagePages: [RGBA8Atlas] {
        didSet { invalidateImagePatches() }
    }
    public var imageRevision: UInt64 {
        didSet { invalidateImagePatches() }
    }
    // The runtime records whether a direct-text frame can leave pending atlas jobs for its
    // next resting draw. Public instance edits require checking the replacement draw list.
    internal var knownGlyphMaskUse: Bool?
    internal var usesGlyphAtlasMasks: Bool {
        knownGlyphMaskUse ?? instances.contains { $0.params.y == KIND_GLYPH && $0.radii.w == 0 }
    }
    /// True when any bitmap glyph instance requests LCD subpixel sampling (`radii.x` in `1...4`, `radii.w == 0`).
    internal var hasBitmapLCDGlyphs: Bool {
        instances.contains { inst in
            !(inst.radii.w > 0) && inst.isLCDGlyph
        }
    }
    /// True when any direct outline glyph instance requests 2D subpixel geometry compositing (`radii.w > 0`, `border.w == 2`, `uv.x == 5`).
    internal var hasDirect2DSubpixelOutlines: Bool {
        instances.contains { inst in
            inst.params.y == KIND_GLYPH
                && inst.radii.w > 0
                && abs(inst.border.w - 2.0) < 0.5
                && abs(inst.uv.x - 5.0) < 0.5
        }
    }
    /// True when the frame requests LCD subpixel compositing via `outlines.requestsLCD`, direct 2D subpixel outlines (`uv.x == 5`), or bitmap LCD masks.
    internal var requestsLCD: Bool {
        outlines?.requestsLCD == true || hasDirect2DSubpixelOutlines || hasBitmapLCDGlyphs
    }
    internal var instanceStream: InstanceStream?
    public var instances: [RenderInstance] {
        didSet {
            instanceStream = nil
            knownGlyphMaskUse = nil
            baseGlyphUsedRows = nil
            glyphPageRows = []
        }
    }
    public var marks: [UInt32]
    public var surfaces: [SurfaceDraw]
    /// Material geometry for the host. Frames without native materials still report these draws
    /// and include their fallback fills in `instances`.
    public var materials: [MaterialDraw]
    /// Packed explicit scroll-fade stops (`Runtime.fadeStops`, `Globals.flags.zw`, `#1329`).
    public var fadeStops: SIMD2<Float>
    public var residentTracker: ResidentLayerTracker?
    /// Packed 2D subpixel geometry uniforms for non-stripe displays (PenTile, QD-OLED, S-Stripe, WOLED, custom).
    public var subpixelGeometry: RenderSubpixelGeometry
    /// Custom `El.shader` passes for this frame's layer markers (`Runtime::element_shaders`).
    public var elementShaders: [ElementShaderDraw] = []
    public var filters = FrameFilters()

    public init(
        width: Int,
        height: Int,
        srgbBlend: Bool = false,
        clearColor: SIMD4<Float> = SIMD4<Float>(0, 0, 0, 1),
        glyphs: R8Atlas = R8Atlas(),
        glyphPages: [R8Atlas] = [],
        glyphGeneration: UInt64 = 1,
        outlines: RenderOutlineAtlas? = nil,
        images: RGBA8Atlas = RGBA8Atlas(),
        imagePages: [RGBA8Atlas] = [],
        imageRevision: UInt64 = 1,
        instances: [RenderInstance] = [],
        marks: [UInt32] = [],
        surfaces: [SurfaceDraw] = [],
        materials: [MaterialDraw] = [],
        fadeStops: SIMD2<Float> = .zero,
        residentTracker: ResidentLayerTracker? = nil,
        subpixelGeometry: RenderSubpixelGeometry = .none
    ) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.srgbBlend = srgbBlend
        self.clearColor = clearColor
        self.baseGlyphAtlas = glyphs
        self.baseGlyphPages = glyphPages
        self.glyphGeneration = glyphGeneration
        self.outlines = outlines
        self.images = images
        self.imagePages = imagePages
        self.imageRevision = imageRevision
        self.instances = instances
        self.marks = marks
        self.surfaces = surfaces
        self.materials = materials
        self.fadeStops = fadeStops
        self.residentTracker = residentTracker
        self.subpixelGeometry = subpixelGeometry
    }
}
