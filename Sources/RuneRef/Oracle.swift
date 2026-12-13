import Foundation

/// Upstream `rune-ref` oracle constant (`NO_CLIP`).
public let oracleNoClip: [Float] = [-1e6, -1e6, 1e6, 1e6]

/// Errors thrown by `OracleScene.validate()` matching upstream `Scene::validate()`.
public enum OracleValidationError: Error, Sendable, Equatable, CustomStringConvertible {
    case message(String)

    public var description: String {
        switch self {
        case .message(let msg): return msg
        }
    }
}

/// Faithful port of `rune_ref::Primitive` with JSON replay schema parity (`node`, `source`, `fade_origin`, `turn`).
public struct OraclePrimitive: Codable, Sendable, Equatable {
    public var node: UInt32
    public var source: String
    public var rect: [Float]
    public var radii: [Float]
    public var fill: [Float]
    /// Border paint; for a layer (kind 8), signed per-corner clip radii `[tl, tr, br, bl]`.
    public var border: [Float]
    public var params: [Float]
    public var uv: [Float]
    /// Scissor box `[x0, y0, x1, y1]` in device pixels.
    public var clip: [Float]
    public var fade: [Float]
    public var fadeOrigin: [Float]?
    /// For a layer (kind 8), `[turn, pivot_x, pivot_y]`.
    public var turn: [Float]?
    /// Signed per-corner rounded-clip radii `[tl, tr, br, bl]` (`RenderInstance.fade.w`). Layers
    /// also carry theirs in `border` for saved replays.
    public var clipRadii: [Float]?

    enum CodingKeys: String, CodingKey {
        case node, source, rect, radii, fill, border, params, uv, clip, fade
        case fadeOrigin = "fade_origin"
        case turn
        case clipRadii = "clip_radii"
    }

    public init(
        node: UInt32,
        source: String,
        rect: [Float],
        radii: [Float],
        fill: [Float],
        border: [Float],
        params: [Float],
        uv: [Float],
        clip: [Float],
        fade: [Float],
        fadeOrigin: [Float]? = nil,
        turn: [Float]? = nil,
        clipRadii: [Float]? = nil
    ) {
        self.node = node
        self.source = source
        self.rect = rect
        self.radii = radii
        self.fill = fill
        self.border = border
        self.params = params
        self.uv = uv
        self.clip = clip
        self.fade = fade
        self.fadeOrigin = fadeOrigin
        self.turn = turn
        self.clipRadii = clipRadii
    }

    /// Converts a Swift `RuneRef.Primitive` (straight alpha, `[x, y, w, h]` clip) into an `OraclePrimitive`.
    public static func fromInstance(_ p: Primitive, node: UInt32 = 0, source: String = "") -> OraclePrimitive {
        fromInstance(p, atlasWidth: 1, atlasHeight: 1, node: node, source: source)
    }

    /// Supply the glyph atlas dimensions to convert normalized UV edges back to oracle texels.
    public static func fromInstance(
        _ p: Primitive, atlasWidth: Float, atlasHeight: Float, node: UInt32 = 0, source: String = ""
    ) -> OraclePrimitive {
        func premul(_ v: SIMD4<Float>) -> [Float] {
            let a = min(max(v.w, 0), 1)
            return [v.x * a, v.y * a, v.z * a, a]
        }
        let clipBox: [Float] = if p.clip == RefGenerator.noClip {
            oracleNoClip
        } else {
            [p.clip.x, p.clip.y, p.clip.x + p.clip.z, p.clip.y + p.clip.w]
        }
        let fadeArr: [Float] = [p.fade.x, p.fade.y, p.fade.z, p.fade.w]
        let originArr: [Float]? = p.fade.z != 0 ? [p.fadeOrigin.x, p.fadeOrigin.y, p.fadeOrigin.x, p.fadeOrigin.y] : nil
        let isLayer = p.params.y == 8.0
        let turnArr: [Float]? = (isLayer && p.turn != 0)
            ? [p.turn, p.rect.x + p.rect.z * 0.5, p.rect.y + p.rect.w * 0.5]
            : nil
        let borderArr: [Float]
        if p.params.y == Float(PrimitiveKind.image.rawValue) || p.layerTransform != nil {
            borderArr = [p.border.x, p.border.y, p.border.z, p.border.w]
        } else {
            borderArr = isLayer ? [0, 0, 0, 0] : premul(p.border)
        }
        var paramsArr = [p.params.x, p.params.y, p.params.z, p.params.w]
        let uvArr: [Float]
        if isLayer {
            paramsArr = [p.params.z, 8, p.params.w, p._pad]
            uvArr = [p.uv.x, p.uv.y, p.uv.z, p.uv.w]
        } else if p.params.y == Float(PrimitiveKind.glyph.rawValue) {
            let nativeSize = p.params.z == 1
            uvArr = [p.uv.x * atlasWidth, p.uv.y * atlasHeight,
                     nativeSize ? 0 : (p.uv.z - p.uv.x) * atlasWidth,
                     nativeSize ? 0 : (p.uv.w - p.uv.y) * atlasHeight]
            paramsArr = [p.turn, p.params.y, 0, p.params.w]
        } else {
            uvArr = p.params.y == 4.0 ? premul(p.border) : [p.uv.x, p.uv.y, p.uv.z, p.uv.w]
        }
        return OraclePrimitive(
            node: node,
            source: source,
            rect: [p.rect.x, p.rect.y, p.rect.z, p.rect.w],
            radii: isLayer ? [0, 0, 0, 0] : [p.radii.x, p.radii.y, p.radii.z, p.radii.w],
            fill: isLayer ? [p.fill.x, p.fill.y, p.fill.z, p.params.x] : premul(p.fill),
            border: borderArr,
            params: paramsArr,
            uv: uvArr,
            clip: clipBox,
            fade: fadeArr,
            fadeOrigin: originArr,
            turn: turnArr,
            clipRadii: isLayer ? [p.radii.x, p.radii.y, p.radii.z, p.radii.w] : nil
        )
    }

    /// Converts this `OraclePrimitive` into a Swift `RuneRef.Primitive` for `RefScene` interop.
    public func toInstance() -> Primitive {
        toInstance(atlasWidth: 1.0, atlasHeight: 1.0)
    }

    /// Converts this `OraclePrimitive` into a Swift `RuneRef.Primitive`, normalizing glyph UVs by `atlasWidth` / `atlasHeight`.
    public func toInstance(atlasWidth: Float, atlasHeight: Float) -> Primitive {
        func unpremul(_ c: [Float]) -> SIMD4<Float> {
            guard c.count == 4 else { return .zero }
            let a = min(max(c[3], 0), 1)
            if a <= 1e-6 { return .zero }
            return SIMD4<Float>(min(1, c[0] / a), min(1, c[1] / a), min(1, c[2] / a), a)
        }
        let kind = params.count > 1 ? params[1] : 0
        var rectVec = SIMD4<Float>(rect[0], rect[1], rect[2], rect[3])
        var radiiOut = SIMD4<Float>(radii[0], radii[1], radii[2], radii[3])
        var fillOut = unpremul(fill)
        var borderOut = unpremul(border)
        var paramsOut = SIMD4<Float>(params[0], kind, params[2], params[3])
        var uvOut = SIMD4<Float>(uv[0], uv[1], uv[2], uv[3])
        var turnOut: Float = turn?.first ?? 0
        let clipRect: SIMD4<Float> = if clip == oracleNoClip {
            RefGenerator.noClip
        } else if clip.count == 4 {
            SIMD4<Float>(clip[0], clip[1], max(0, clip[2] - clip[0]), max(0, clip[3] - clip[1]))
        } else {
            RefGenerator.noClip
        }

        switch Int(kind.rounded()) {
        case 1:
            // Oracle stores the caster. The reference primitive stores a padded drawing quad and the caster separately.
            borderOut = rectVec
            paramsOut = SIMD4<Float>(params[2] * 2.0, 1.0, 0.0, 0.0)
            rectVec = Primitive.dropShadow(rect: borderOut, color: fillOut, blur: paramsOut.x, clip: clipRect).rect
            uvOut = .zero
        case 2:
            // OraclePrimitive glyph: uv = [u0, v0, uw, vh] in texels, params[0] = turn, params[3] = gamma
            radiiOut = .zero
            let uw = uv[2] > 0 ? uv[2] : rect[2]
            let vh = uv[3] > 0 ? uv[3] : rect[3]
            let aw = max(atlasWidth, 1.0)
            let ah = max(atlasHeight, 1.0)
            uvOut = SIMD4<Float>(uv[0] / aw, uv[1] / ah, (uv[0] + uw) / aw, (uv[1] + vh) / ah)
            paramsOut = SIMD4<Float>(0.0, 2.0, uv[2] <= 0 ? 1 : 0, params[3])
            turnOut = params[0]
        case 3:
            // OraclePrimitive insetShadow: params[0] = spread, params[2] = sigma
            paramsOut = SIMD4<Float>(params[2] * 2.0, 3.0, params[0], 0.0)
        case 4:
            // OraclePrimitive linearGradient: uv = end stop color, params[2] = soft
            borderOut = unpremul(uv)
            paramsOut = SIMD4<Float>(params[0], 4.0, .pi * 0.5, 0.0)
            uvOut = .zero
        case 7 where border.count == 4:
            borderOut = SIMD4<Float>(border[0], border[1], border[2], border[3])
        case 8:
            // OraclePrimitive layerBegin: fill[3] = opacity, clipRadii/border = clip radii, params[0] = additive, params[2] = blur
            fillOut = .zero
            let cr = (clipRadii?.count == 4 ? clipRadii! : (layerTransform == nil ? border : [0, 0, 0, 0]))
            radiiOut = SIMD4<Float>(cr[0], cr[1], cr[2], cr[3])
            borderOut = .zero
            paramsOut = SIMD4<Float>(fill.count == 4 ? fill[3] : 1.0, 8.0, params[0], params[2])
        case 10:
            // OraclePrimitive dashedRing: uv = [dash, gap, phase, 0]
            paramsOut = SIMD4<Float>(params[0], 10.0, uv[0], uv[1])
            uvOut = SIMD4<Float>(uv[2], 0.0, 0.0, 0.0)
        case 11:
            // OraclePrimitive radial: uv.xy is rect-relative center
            if uv[2] > 0 {
                uvOut = SIMD4<Float>(rect[0] + uv[0], rect[1] + uv[1], uv[2], uv[3])
            }
        case 12:
            // OraclePrimitive kind 12 = effect slot no-op (RefScene maps 12 to backdropBlur, 13 to effectSlot)
            paramsOut.y = Float(PrimitiveKind.effectSlot.rawValue)
        default:
            break
        }

        // OraclePrimitive.fade encodes 4-edge LTRB ramp widths; RefScene.fade is directional [dx, dy, invSpan, minAlpha].
        var result = Primitive(
            rect: rectVec,
            radii: radiiOut,
            fill: fillOut,
            border: borderOut,
            params: paramsOut,
            uv: uvOut,
            clip: clipRect,
            fade: .zero,
            fadeOrigin: .zero,
            turn: turnOut
        )
        if kind == 8, let transform = layerTransform {
            if transform.isAffine {
                result = result.affine([border[0], border[1], border[2], border[3], uv[0], uv[1]])
            } else {
                result = result.perspective(transform.rows.map(Float.init))
            }
        }
        return result
    }

    /// IEEE-754 binary32 -> binary16 -> binary32 round-to-nearest-even (matches `half::f16::from_f32`).
    @inlinable
    public static func float32To16Bits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exp = Int((bits >> 23) & 0xff)
        let frac = bits & 0x007f_ffff
        if exp == 0xff {
            if frac == 0 { return sign | 0x7c00 }
            return sign | 0x7e00 | UInt16(frac >> 13)
        }
        let unbiased = exp - 127
        if unbiased > 15 {
            return sign | 0x7c00
        }
        if unbiased >= -14 {
            let hExp = UInt32(unbiased + 15)
            let roundBit = (frac >> 12) & 1
            let sticky = (frac & 0x0fff) != 0 ? UInt32(1) : UInt32(0)
            var hMant = frac >> 13
            let lsb = hMant & 1
            if roundBit != 0 && (sticky != 0 || lsb != 0) {
                hMant += 1
            }
            if hMant >= 0x0400 {
                let nextExp = hExp + 1
                if nextExp >= 31 {
                    return sign | 0x7c00
                }
                return sign | UInt16(nextExp << 10)
            }
            return sign | UInt16((hExp << 10) | (hMant & 0x03ff))
        }
        // Values just above the 2^-25 tie round up to the first subnormal.
        if unbiased >= -25 {
            let mant = frac | 0x0080_0000
            let shift = (-14 - unbiased) + 13
            let base = mant >> shift
            let remMask = (UInt32(1) << shift) - 1
            let rem = mant & remMask
            let halfWay = UInt32(1) << (shift - 1)
            var hMant = base
            if rem > halfWay || (rem == halfWay && (base & 1) != 0) {
                hMant += 1
            }
            if hMant >= 0x0400 {
                return sign | 0x0400
            }
            return sign | UInt16(hMant)
        }
        return sign
    }

    @inlinable
    public static func float16BitsTo32(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exp = Int((bits >> 10) & 0x1f)
        let frac = UInt32(bits & 0x03ff)
        if exp == 0 {
            if frac == 0 {
                return Float(bitPattern: sign)
            }
            var m = frac
            var e: Int = 127 - 14
            while (m & 0x0400) == 0 {
                m <<= 1
                e -= 1
            }
            m &= 0x03ff
            return Float(bitPattern: sign | (UInt32(e) << 23) | (m << 13))
        }
        if exp == 31 {
            let f = frac == 0 ? 0 : ((frac << 13) | 0x0040_0000)
            return Float(bitPattern: sign | 0x7f80_0000 | f)
        }
        let fExp = UInt32(exp + 127 - 15) << 23
        return Float(bitPattern: sign | fExp | (frac << 13))
    }

    /// Bias added to a fade width to tag an edge as using `ScrollFade.stops` (`STOP_FADE_BIAS`, `#1329`).
    public static let stopFadeBias: Float = 131_072.0

    /// Upstream `rune::render::pack_fade` (`#1329`: 7-bit origin offsets `0..127` + bit-7 explicit stops tag).
    public static func packFade(width: [Float], origin: [Float], clip: [Float]) -> [UInt32] {
        var halves: [UInt32] = [0, 0, 0, 0]
        var offsets: UInt32 = 0
        for edge in 0..<4 {
            let isStops = width[edge] > stopFadeBias
            let rawW = isStops ? (width[edge] - stopFadeBias) : width[edge]
            let clamped = min(max(rawW, -65504.0), 65504.0)
            halves[edge] = UInt32(float32To16Bits(clamped))
            let distance = edge < 2 ? (clip[edge] - origin[edge]) : (origin[edge] - clip[edge])
            let w = abs(rawW)
            let offset = w > 0.0 ? min(max(distance / w, 0.0), 1.0) : 0.0
            let byte = min(UInt32(offset * 127.0 + 0.5), 127) | (isStops ? 0x80 : 0)
            offsets |= byte << UInt32(edge * 8)
        }
        return [halves[0] | (halves[1] << 16), halves[2] | (halves[3] << 16), offsets, 0]
    }

    /// Upstream `rune::render::unpack_fade` (`#1329`: 7-bit origin offsets masked with `0x7F` / `127.0`).
    public static func unpackFade(_ fade: [UInt32]) -> (width: [Float], offset: [Float]) {
        var widths: [Float] = []
        var offsets: [Float] = []
        widths.reserveCapacity(4)
        offsets.reserveCapacity(4)
        for e in 0..<4 {
            let bits = UInt16(truncatingIfNeeded: fade[e / 2] >> UInt32((e % 2) * 16))
            widths.append(float16BitsTo32(bits))
            offsets.append(Float((fade[2] >> UInt32(e * 8)) & 0x7F) / 127.0)
        }
        return (widths, offsets)
    }

    /// Returns a 4-bit edge mask whose bit `e` is set when edge `e` carries the bit-7 `ScrollFade.stops` tag (`#1329`).
    public static func unpackFadeStopMask(_ fade: [UInt32]) -> UInt8 {
        var mask: UInt8 = 0
        for e in 0..<4 {
            if ((fade[2] >> UInt32(e * 8)) & 0x80) != 0 {
                mask |= UInt8(1 << e)
            }
        }
        return mask
    }

    /// Upstream `rune::render::pack_clip_radii`.
    public static func packClipRadii(clip: [Float], radii: [Float]) -> UInt32 {
        let width = clip[2] - clip[0], height = clip[3] - clip[1]
        guard width > 0, height > 0 else { return 0 }
        let half = min(width, height) * 0.5
        let cap = Float(bitPattern: 0x5FFF_FFFF)
        let clamped: [Float] = radii.map { radius in
            if radius.isNaN { return 0 }
            let r = min(min(abs(radius), half), cap)
            return (radius < 0.0 && r > 0.0) ? -r : r
        }
        if clamped[0] == clamped[1] && clamped[1] == clamped[2] && clamped[2] == clamped[3] {
            return clamped[0] == 0.0 ? 0 : clamped[0].bitPattern
        }
        let continuous = clamped.contains { $0 < 0.0 }
        let maxR = clamped.reduce(0.0) { max($0, abs($1)) }
        let coarse = maxR > 63.5
        let invStep: Float = coarse ? 0.5 : 2.0
        var bits: UInt32 = 0x6000_0000
            | (continuous ? 0x8000_0000 : 0)
            | (coarse ? 0x1000_0000 : 0)
        for idx in 0..<4 {
            let q = UInt32(min(max(roundf(abs(clamped[idx]) * invStep), 0.0), 127.0))
            bits |= q << UInt32(idx * 7)
        }
        return bits
    }

    /// Upstream `rune::render::unpack_clip_radii`.
    public static func unpackClipRadii(_ w: UInt32) -> [Float] {
        if w == 0 { return [0, 0, 0, 0] }
        if (w & 0x6000_0000) != 0x6000_0000 {
            let v = Float(bitPattern: w)
            return [v, v, v, v]
        }
        let step: Float = (w & 0x1000_0000) != 0 ? 2.0 : 0.5
        let sign: Float = (w & 0x8000_0000) != 0 ? -1.0 : 1.0
        return (0..<4).map { idx in
            let q = (w >> UInt32(idx * 7)) & 0x7F
            return q == 0 ? 0.0 : Float(q) * step * sign
        }
    }

    /// Creates a kind-8 layer scope that punches a circular hole (`El::cutout_circles` / nested layer holes).
    /// `radii` carries `[centerX, centerY, innerRadius, outerRadius]` in device pixels.
    public static func layerHole(
        node: UInt32 = 0,
        source: String = "layer/hole",
        rect: [Float],
        center: (Float, Float),
        innerRadius: Float,
        outerRadius: Float,
        clip: [Float] = oracleNoClip,
        opacity: Float = 1.0
    ) -> OraclePrimitive {
        OraclePrimitive(
            node: node,
            source: source,
            rect: rect,
            radii: [center.0, center.1, innerRadius, outerRadius],
            fill: [0.0, 0.0, 0.0, opacity],
            border: [0.0, 0.0, 0.0, 0.0],
            params: [0.0, 8.0, 0.0, 0.0],
            uv: [0.0, 0.0, 0.0, 0.0],
            clip: clip,
            fade: [0.0, 0.0, 0.0, 0.0]
        )
    }

    /// Creates a matching kind-9 layer close primitive for `OracleScene`.
    public static func layerEnd(
        node: UInt32 = 0,
        source: String = "layer/end",
        clip: [Float] = oracleNoClip
    ) -> OraclePrimitive {
        OraclePrimitive(
            node: node,
            source: source,
            rect: [0.0, 0.0, 0.0, 0.0],
            radii: [0.0, 0.0, 0.0, 0.0],
            fill: [0.0, 0.0, 0.0, 0.0],
            border: [0.0, 0.0, 0.0, 0.0],
            params: [0.0, 9.0, 0.0, 0.0],
            uv: [0.0, 0.0, 0.0, 0.0],
            clip: clip,
            fade: [0.0, 0.0, 0.0, 0.0]
        )
    }
}

/// Faithful port of `rune_ref::Atlas`.
public struct OracleAtlas: Codable, Sendable, Equatable {
    public var width: UInt32
    public var height: UInt32
    public var data: [UInt8]

    public init(width: UInt32, height: UInt32, data: [UInt8]) {
        self.width = width
        self.height = height
        self.data = data
    }

    @inline(__always)
    func load(_ x: Int32, _ y: Int32) -> Float {
        guard x >= 0, y >= 0, UInt32(x) < width, UInt32(y) < height else { return 0 }
        let at = UInt64(y) * UInt64(width) + UInt64(x)
        guard at < UInt64(data.count) else { return 0 }
        return Float(data[Int(at)]) / 255.0
    }
}

/// Faithful port of `rune_ref::Scene` supporting JSON replay (`serde_json` schema).
public struct OracleScene: Codable, Sendable, Equatable {
    public static let maxLayerDepth = 16

    public var width: UInt32
    public var height: UInt32
    public var clear: [Float]
    public var primitives: [OraclePrimitive]
    public var atlas: OracleAtlas

    public init(width: UInt32, height: UInt32, clear: [Float], primitives: [OraclePrimitive], atlas: OracleAtlas) {
        self.width = width
        self.height = height
        self.clear = clear
        self.primitives = primitives
        self.atlas = atlas
    }

    public func validate() throws {
        if width == 0 || height == 0 || width > 4096 || height > 4096 {
            throw OracleValidationError.message("viewport must be 1..=4096")
        }
        if primitives.count > 65536
            || atlas.width == 0
            || atlas.height == 0
            || atlas.width > 2048
            || atlas.height > 2048
            || atlas.data.count != Int(atlas.width) * Int(atlas.height)
        {
            throw OracleValidationError.message("invalid atlas or primitive count")
        }
        func isValidColor(_ c: [Float]) -> Bool {
            guard c.count == 4 else { return false }
            guard c.allSatisfy({ $0.isFinite && $0 >= 0.0 && $0 <= 1.0 }) else { return false }
            return c[0] <= c[3] && c[1] <= c[3] && c[2] <= c[3]
        }
        if !isValidColor(clear) {
            throw OracleValidationError.message("clear must be premultiplied linear RGBA")
        }
        var layerDepth = 0
        for p in primitives {
            guard p.rect.count == 4, p.radii.count == 4, p.fill.count == 4, p.border.count == 4,
                  p.params.count == 4, p.uv.count == 4, p.clip.count == 4, p.fade.count == 4 else {
                throw OracleValidationError.message("invalid primitive \(p.node) (\(p.source))")
            }
            if let fo = p.fadeOrigin, fo.count != 4 {
                throw OracleValidationError.message("invalid primitive \(p.node) (\(p.source))")
            }
            if let t = p.turn, t.count != 3 {
                throw OracleValidationError.message("invalid primitive \(p.node) (\(p.source))")
            }
            if let cr = p.clipRadii, cr.count != 4 {
                throw OracleValidationError.message("invalid primitive \(p.node) (\(p.source))")
            }

            if p.params[1] == 8.0 {
                if layerDepth == Self.maxLayerDepth || p.params[2] != 0.0 {
                    throw OracleValidationError.message("unsupported layer \(p.node) (\(p.source))")
                }
                let p0ok = p.params[0] == 0.0 || p.params[0] == 1.0
                let p3ok = [Float(0), 1, 3, 5].contains(p.params[3])
                let cachedBad = p.params[3] == 1.0 && (p.radii + p.uv).contains {
                    !$0.isFinite || $0 < 0.0 || $0 > 65535.0 || $0.truncatingRemainder(dividingBy: 1.0) != 0.0
                }
                if !p0ok || !p3ok || cachedBad {
                    throw OracleValidationError.message("invalid layer \(p.node) (\(p.source))")
                }
                layerDepth += 1
            } else if p.params[1] == 9.0 {
                if layerDepth == 0 {
                    throw OracleValidationError.message("unbalanced layer end \(p.node) (\(p.source))")
                }
                layerDepth -= 1
            }

            let allScalars = p.rect + p.radii + p.fill + p.border + p.params + p.uv + p.clip + p.fade + (p.fadeOrigin ?? p.clip)
            let anyOutOfRange = allScalars.contains { !$0.isFinite || abs($0) > 1e6 }
            // Kinds 7 (image) and 13 (backdrop blur) are not implemented in the scalar oracle
            // and stay rejected.
            let validKind = [0, 1, 2, 3, 4, 5, 6, 8, 9, 10, 11, 12].contains(where: { p.params[1] == Float($0) })
            // Triangles (kind 6), layers (kind 8, expanded by children), layer ends (kind 9)
            // and effect slots (kind 12) may have an empty rect.
            let allowsEmptyRect = p.params[1] == 6.0 || p.params[1] == 8.0 || p.params[1] == 9.0 || p.params[1] == 12.0
            let badEmptySize = !allowsEmptyRect && (p.rect[2] <= 0.0 || p.rect[3] <= 0.0)
            let badNegativeSize = p.rect[2] < 0.0 || p.rect[3] < 0.0
            // A negative fade width is a linear ramp.
            // Negative corner radii select Apple continuous corners (`sdContinuous`).
            // A layer's `radii` are its hole, whose centre may lie anywhere.
            let badRadii = p.params[1] == 8.0 && p.params[3] != 1.0 && (p.radii[2] < 0.0 || p.radii[3] < p.radii[2])
            // A glyph's params[0] is a signed turn; an inset shadow's params[0] is a signed spread.
            let badParams = (p.params[0] < 0.0 && p.params[1] != 2.0 && p.params[1] != 3.0) || p.params[2] < 0.0
            let badFill = p.params[1] == 8 && p.params[3] == 5 ? !(0...1).contains(p.fill[3]) : !isValidColor(p.fill)
            let badBorder: Bool = if p.params[1] == 8.0 {
                p.params[3] != 3 && p.params[3] != 5 && p.border.contains { $0 < 0.0 } && p.border.contains { $0 > 0.0 }
            } else if p.params[1] == 12.0 {
                // Effect slots carry their 32-bit mark as two 16-bit floats in `border[0..2]`.
                false
            } else {
                !isValidColor(p.border)
            }
            let badClipRadii = p.clipRadii.map { r in
                r.contains { !$0.isFinite || abs($0) > 1e6 }
                    || (r.contains { $0 < 0.0 } && r.contains { $0 > 0.0 })
            } ?? false
            let badTurn = p.turn.map { t in
                p.params[1] != 8.0
                    || p.params[3] != 0.0
                    || t[0] == 0.0
                    || t.contains { !$0.isFinite || abs($0) > 1e6 }
            } ?? false
            let badKind1 = p.params[1] == 1.0 && p.uv[2] > 0.0 && p.uv[3] <= 0.0
            let badKind4 = p.params[1] == 4.0 && !isValidColor(p.uv)
            let badKind10 = p.params[1] == 10.0 && (p.uv[0] <= 0.0 || p.uv[1] <= 0.0)
            let badKind11 = p.params[1] == 11.0 && (p.uv[2] < 0.0 || (p.uv[2] > 0 && p.uv[3] <= 0))
            let badKind2 = p.params[1] == 2.0 && (p.params[3] <= 0.0 || p.uv.contains { $0 < 0.0 })

            if anyOutOfRange || badEmptySize || badNegativeSize || badRadii || !validKind
                || badParams || badFill || badBorder || badClipRadii || badTurn
                || badKind1 || badKind4 || badKind10 || badKind11 || badKind2 {
                throw OracleValidationError.message("invalid primitive \(p.node) (\(p.source))")
            }
        }
        if layerDepth != 0 {
            throw OracleValidationError.message("unclosed layer scope")
        }
    }

    /// Converts an upstream `OracleScene` into a `RefScene` for Swift `MetalRenderer` execution.
    public func toRefScene() -> RefScene {
        let ca = clear.count == 4 ? min(max(clear[3], 0), 1) : 1
        let clearStraight: SIMD4<Float> = if ca > 1e-6 {
            SIMD4<Float>(min(1, clear[0] / ca), min(1, clear[1] / ca), min(1, clear[2] / ca), ca)
        } else {
            .zero
        }
        let aw = Float(max(1, atlas.width))
        let ah = Float(max(1, atlas.height))
        return RefScene(
            width: Int(width),
            height: Int(height),
            srgbBlend: false,
            clearColor: clearStraight,
            glyphs: R8Atlas(width: Int(atlas.width), height: Int(atlas.height), texels: atlas.data),
            primitives: primitives.map { $0.toInstance(atlasWidth: aw, atlasHeight: ah) }
        )
    }
}

/// Faithful port of `rune_ref::Frame` with per-operation sRGB quantization, layer turns, provenance, and BLAKE3 hashing.
public struct OracleFrame: Sendable, Equatable {
    public let width: UInt32
    public let height: UInt32
    public var rgba: [UInt8]
    public var owners: [Int?]?

    public init(width: UInt32, height: UInt32, provenance: Bool = true) {
        precondition(width > 0 && height > 0 && width <= 4096 && height <= 4096)
        self.width = width
        self.height = height
        let n = Int(width) * Int(height)
        self.rgba = [UInt8](repeating: 0, count: n * 4)
        self.owners = provenance ? [Int?](repeating: nil, count: n) : nil
    }

    public mutating func render(_ scene: OracleScene) {
        precondition(width == scene.width && height == scene.height)
        let clear = Self.encode4(scene.clear[0], scene.clear[1], scene.clear[2], scene.clear[3])
        let n = Int(width) * Int(height)
        owners?.withUnsafeMutableBufferPointer { ids in
            ids.update(repeating: nil)
        }
        rgba.withUnsafeMutableBufferPointer { buf in
            for i in 0..<n {
                let base = i * 4
                buf[base] = clear.0
                buf[base + 1] = clear.1
                buf[base + 2] = clear.2
                buf[base + 3] = clear.3
            }
            Self.renderRange(
                target: Target(
                    origin: (0, 0),
                    size: (width, height),
                    scissor: (0, 0, width, height),
                    pixels: .srgb(buf)
                ),
                owners: &owners,
                scene: scene,
                range: 0..<scene.primitives.count,
                ctx: OracleLayer.LayerCtx.root((width, height)),
                additive: false
            )
        }
    }

    private enum TargetPixels {
        case srgb(UnsafeMutableBufferPointer<UInt8>)
        case linear(UnsafeMutableBufferPointer<(Float, Float, Float, Float)>)
    }

    private struct Target {
        var origin: (Int32, Int32)
        var size: (UInt32, UInt32)
        var scissor: (UInt32, UInt32, UInt32, UInt32)
        var pixels: TargetPixels

        @inline(__always)
        func reborrow(scissor: (UInt32, UInt32, UInt32, UInt32)) -> Target {
            Target(origin: origin, size: size, scissor: scissor, pixels: pixels)
        }

        @inline(__always)
        func blend(at: Int, col: (Float, Float, Float, Float), additive: Bool) {
            @inline(__always)
            func combine(_ dst: (Float, Float, Float, Float)) -> (Float, Float, Float, Float) {
                if additive {
                    return (col.0 + dst.0, col.1 + dst.1, col.2 + dst.2, col.3 + dst.3)
                } else {
                    let invA = 1.0 - col.3
                    return (
                        col.0 + dst.0 * invA,
                        col.1 + dst.1 * invA,
                        col.2 + dst.2 * invA,
                        col.3 + dst.3 * invA
                    )
                }
            }
            switch pixels {
            case .srgb(let rgba):
                let idx = at * 4
                let dst = OracleFrame.decode4(rgba[idx], rgba[idx + 1], rgba[idx + 2], rgba[idx + 3])
                let out = combine(dst)
                let enc = OracleFrame.encode4(out.0, out.1, out.2, out.3)
                rgba[idx] = enc.0
                rgba[idx + 1] = enc.1
                rgba[idx + 2] = enc.2
                rgba[idx + 3] = enc.3
            case .linear(let buf):
                buf[at] = combine(buf[at])
            }
        }
    }

    private static func renderRange(
        target: Target,
        owners: inout [Int?]?,
        scene: OracleScene,
        range: Range<Int>,
        ctx: OracleLayer.LayerCtx,
        additive: Bool
    ) {
        var cursor = range.lowerBound
        let end = range.upperBound
        let (ox, oy) = target.origin
        let (tw, th) = target.size
        let scissor = target.scissor

        @inline(__always)
        func clampEdge(_ v: Float, _ o: Int32, _ maxVal: UInt32) -> UInt32 {
            UInt32(min(max(v - Float(o), 0.0), Float(maxVal)))
        }

        while cursor < end {
            let p = scene.primitives[cursor]
            if p.params[1] == 8.0 {
                let close = OracleLayer.findLayerClose(scene.primitives, start: cursor, end: end)
                let clipRadii = p.clipRadii ?? p.border
                let inline = !additive
                    && p.params[3] == 0.0
                    && p.fill[3] == 1.0
                    && p.params[0] == 0.0
                    && p.params[2] == 0.0
                    && OracleShader.packClipRadii(p.clip, clipRadii) == 0
                    && OracleLayer.isScissorClip(p.clip, p.fade)
                    && p.radii[3] == 0.0
                    && p.turn == nil
                if inline {
                    let subScissor: (UInt32, UInt32, UInt32, UInt32)
                    if p.clip == oracleNoClip {
                        subScissor = scissor
                    } else {
                        subScissor = (
                            max(clampEdge(floorf(p.clip[0]), ox, tw), scissor.0),
                            max(clampEdge(floorf(p.clip[1]), oy, th), scissor.1),
                            min(clampEdge(ceilf(p.clip[2]), ox, tw), scissor.2),
                            min(clampEdge(ceilf(p.clip[3]), oy, th), scissor.3)
                        )
                    }
                    if subScissor.2 > subScissor.0 && subScissor.3 > subScissor.1 {
                        renderRange(
                            target: target.reborrow(scissor: subScissor),
                            owners: &owners,
                            scene: scene,
                            range: (cursor + 1)..<close,
                            ctx: ctx.inlineChild(p.clip),
                            additive: false
                        )
                    }
                } else if p.fill[3] > 0.0 {
                    let scope = OracleLayer.planScope(scene.primitives, start: cursor, close: close, parent: ctx)
                    if scope.visible {
                        let (lx, ly, rx, ry) = scope.target
                        let lw = UInt32(rx - lx)
                        let lh = UInt32(ry - ly)
                        // Isolated layers accumulate in linear float (matching GPU Rgba16Float);
                        // PlusLighter blends children additively inside and saturates before compositing.
                        let layerAdditive = p.params[0] == 1.0
                        var layerBuf = [(Float, Float, Float, Float)](repeating: (0, 0, 0, 0), count: Int(lw) * Int(lh))
                        var layerOwners: [Int?]? = owners != nil ? [Int?](repeating: nil, count: Int(lw) * Int(lh)) : nil
                        layerBuf.withUnsafeMutableBufferPointer { lbuf in
                            renderRange(
                                target: Target(
                                    origin: (lx, ly),
                                    size: (lw, lh),
                                    scissor: (0, 0, lw, lh),
                                    pixels: .linear(lbuf)
                                ),
                                owners: &layerOwners,
                                scene: scene,
                                range: (cursor + 1)..<close,
                                ctx: scope.childCtx,
                                additive: layerAdditive
                            )
                        }

                        let transform = p.layerTransform
                        let inverse = transform?.inverse
                        let activeTurn: (Float, Float, Float, (Float, Float))? = p.turn.flatMap { t in
                            guard t[0] != 0 else { return nil }
                            let (s, c) = OracleMath.sinCos(t[0])
                            return (t[0], s, c, (t[1], t[2]))
                        }
                        let x0: UInt32
                        let y0: UInt32
                        let x1: UInt32
                        let y1: UInt32
                        if transform != nil || activeTurn != nil {
                            let source = [Float(lx) - 1, Float(ly) - 1, Float(rx) + 1, Float(ry) + 1]
                            let quad: [Float]
                            if let transform {
                                quad = transform.bounds(source) ?? [0, 0, 0, 0]
                            } else if let (angle, _, _, pivot) = activeTurn {
                                quad = OracleLayer.turnedBounds(source, angle: angle, pivot: pivot)
                            } else {
                                quad = source
                            }
                            x0 = max(clampEdge(floorf(quad[0]), ox, tw), scissor.0)
                            y0 = max(clampEdge(floorf(quad[1]), oy, th), scissor.1)
                            x1 = min(clampEdge(ceilf(quad[2]), ox, tw), scissor.2)
                            y1 = min(clampEdge(ceilf(quad[3]), oy, th), scissor.3)
                        } else {
                            x0 = max(UInt32(max(lx - ox, 0)), scissor.0)
                            y0 = max(UInt32(max(ly - oy, 0)), scissor.1)
                            x1 = min(UInt32(max(rx - ox, 0)), scissor.2)
                            y1 = min(UInt32(max(ry - oy, 0)), scissor.3)
                        }
                        let alpha = min(max(p.fill[3], 0.0), 1.0)
                        if x0 < x1 && y0 < y1 {
                            for y in y0..<y1 {
                                let sy = Float(oy + Int32(y)) + 0.5
                                for x in x0..<x1 {
                                    let sx = Float(ox + Int32(x)) + 0.5
                                    let cov = alpha * OracleShader.layerClipCoverage(p, screen: (sx, sy))
                                    if cov <= 0.0 { continue }
                                    let at = Int(y * tw + x)
                                    let src: (Float, Float, Float, Float)
                                    let srcOwner: Int?
                                    if activeTurn != nil || inverse != nil {
                                        let ux: Float, uy: Float
                                        if let inverse {
                                            guard let pos = inverse.project(SIMD2(sx, sy)) else { continue }
                                            ux = pos.x - Float(lx) - 0.5
                                            uy = pos.y - Float(ly) - 0.5
                                        } else if let (_, sn, cs, pivot) = activeTurn {
                                            let qx = sx - pivot.0
                                            let qy = sy - pivot.1
                                            ux = pivot.0 + cs * qx + sn * qy - Float(lx) - 0.5
                                            uy = pivot.1 + cs * qy - sn * qx - Float(ly) - 0.5
                                        } else {
                                            continue
                                        }
                                        guard ux >= -1, uy >= -1, ux <= Float(lw), uy <= Float(lh) else { continue }
                                        let bx = floorf(ux)
                                        let by = floorf(uy)
                                        let fx = ux - bx
                                        let fy = uy - by
                                        @inline(__always)
                                        func texel(_ tx: Int32, _ ty: Int32) -> (Float, Float, Float, Float) {
                                            if tx < 0 || ty < 0 || tx >= Int32(lw) || ty >= Int32(lh) {
                                                return (0, 0, 0, 0)
                                            }
                                            let c = layerBuf[Int(UInt32(ty) * lw + UInt32(tx))]
                                            if layerAdditive {
                                                return (
                                                    min(max(c.0, 0.0), 1.0),
                                                    min(max(c.1, 0.0), 1.0),
                                                    min(max(c.2, 0.0), 1.0),
                                                    min(max(c.3, 0.0), 1.0)
                                                )
                                            }
                                            return c
                                        }
                                        let ix = Int32(bx)
                                        let iy = Int32(by)
                                        let a = texel(ix, iy)
                                        let b = texel(ix + 1, iy)
                                        let c = texel(ix, iy + 1)
                                        let d = texel(ix + 1, iy + 1)
                                        let omfx = 1.0 - fx
                                        let omfy = 1.0 - fy
                                        src = (
                                            (a.0 * omfx + b.0 * fx) * omfy + (c.0 * omfx + d.0 * fx) * fy,
                                            (a.1 * omfx + b.1 * fx) * omfy + (c.1 * omfx + d.1 * fx) * fy,
                                            (a.2 * omfx + b.2 * fx) * omfy + (c.2 * omfx + d.2 * fx) * fy,
                                            (a.3 * omfx + b.3 * fx) * omfy + (c.3 * omfx + d.3 * fx) * fy
                                        )
                                        if let lIds = layerOwners {
                                            @inline(__always)
                                            func pick(_ tx: Int32, _ ty: Int32) -> Int? {
                                                if tx < 0 || ty < 0 || tx >= Int32(lw) || ty >= Int32(lh) {
                                                    return nil
                                                }
                                                return lIds[Int(UInt32(ty) * lw + UInt32(tx))]
                                            }
                                            let nx = Int32(roundf(ux))
                                            let ny = Int32(roundf(uy))
                                            srcOwner = pick(nx, ny)
                                                ?? pick(ix, iy)
                                                ?? pick(ix + 1, iy)
                                                ?? pick(ix, iy + 1)
                                                ?? pick(ix + 1, iy + 1)
                                        } else {
                                            srcOwner = nil
                                        }
                                    } else {
                                        let lAt = Int(UInt32(oy + Int32(y) - ly) * lw + UInt32(ox + Int32(x) - lx))
                                        let c = layerBuf[lAt]
                                        if layerAdditive {
                                            src = (
                                                min(max(c.0, 0.0), 1.0),
                                                min(max(c.1, 0.0), 1.0),
                                                min(max(c.2, 0.0), 1.0),
                                                min(max(c.3, 0.0), 1.0)
                                            )
                                        } else {
                                            src = c
                                        }
                                        srcOwner = layerOwners?[lAt]
                                    }
                                    let col = (src.0 * cov, src.1 * cov, src.2 * cov, src.3 * cov)
                                    if col.3 <= 0.0 { continue }
                                    target.blend(at: at, col: col, additive: additive)
                                    if owners != nil {
                                        owners![at] = srcOwner ?? cursor
                                    }
                                }
                            }
                        }
                    }
                }
                cursor = close + 1
                continue
            }
            if p.params[1] == 9.0 {
                cursor += 1
                continue
            }
            if scissor.0 < scissor.2 && scissor.1 < scissor.3 {
                for y in scissor.1..<scissor.3 {
                    let sy = Float(oy + Int32(y)) + 0.5
                    for x in scissor.0..<scissor.2 {
                        let sx = Float(ox + Int32(x)) + 0.5
                        let col = OracleShader.fragment(p, atlas: scene.atlas, screen: (sx, sy))
                        if col.3 <= 0.0 { continue }
                        let at = Int(y * tw + x)
                        target.blend(at: at, col: col, additive: additive)
                        if owners != nil {
                            owners![at] = cursor
                        }
                    }
                }
            }
            cursor += 1
        }
    }

    public func hash() -> String {
        Blake3.hashHex(rgba)
    }

    public func blame(_ scene: OracleScene, x: UInt32, y: UInt32) -> OraclePrimitive? {
        guard x < width, y < height, let owners else { return nil }
        guard let index = owners[Int(y * width + x)] else { return nil }
        guard index >= 0 && index < scene.primitives.count else { return nil }
        return scene.primitives[index]
    }

    @inline(__always)
    static func encode(_ c: [Float]) -> [UInt8] {
        let q = encode4(c[0], c[1], c[2], c[3])
        return [q.0, q.1, q.2, q.3]
    }

    @inline(__always)
    private static func encodeChannel(_ raw: Float, isAlpha: Bool) -> UInt8 {
        let clamped = min(max(raw, 0.0), 1.0)
        let encoded: Float
        if isAlpha {
            encoded = clamped
        } else if clamped <= 0.0031308 {
            encoded = clamped * 12.92
        } else {
            encoded = 1.055 * OracleMath.unitPower(clamped, 1.0 / 2.4) - 0.055
        }
        return UInt8(roundf(encoded * 255.0))
    }

    @inline(__always)
    private static func encode4(_ r: Float, _ g: Float, _ b: Float, _ a: Float) -> (UInt8, UInt8, UInt8, UInt8) {
        (
            encodeChannel(r, isAlpha: false),
            encodeChannel(g, isAlpha: false),
            encodeChannel(b, isAlpha: false),
            encodeChannel(a, isAlpha: true)
        )
    }

    // Resolve the 256 possible destination bytes once, before blending.
    private static let linearRGB: [Float] = (0...255).map { byte in
        let v = Float(byte) / 255
        if v <= 0.04045 { return v / 12.92 }
        return OracleMath.unitPower((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func decode4(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ a: UInt8) -> (Float, Float, Float, Float) {
        (
            linearRGB[Int(r)],
            linearRGB[Int(g)],
            linearRGB[Int(b)],
            Float(a) / 255
        )
    }
}

public struct OraclePixelBlame: Codable, Sendable, Equatable {
    public var x: UInt32
    public var y: UInt32
    public var expected: [UInt8]
    public var actual: [UInt8]
    public var node: UInt32?
    public var source: String?
}

public struct OracleDifference: Codable, Sendable, Equatable {
    public var maxChannel: UInt8
    public var outlierPixels: Int
    public var first: OraclePixelBlame?

    enum CodingKeys: String, CodingKey {
        case maxChannel = "max_channel"
        case outlierPixels = "outlier_pixels"
        case first
    }
}

public enum Oracle {
    /// Strict per-channel gate matching `rune_ref::compare`.
    public static func compare(scene: OracleScene, cpu: OracleFrame, gpu: [UInt8], tolerance: UInt8) -> OracleDifference {
        precondition(cpu.rgba.count == gpu.count)
        var diff = OracleDifference(maxChannel: 0, outlierPixels: 0, first: nil)
        let pixelCount = gpu.count / 4
        for at in 0..<pixelCount {
            let base = at * 4
            let a = [cpu.rgba[base], cpu.rgba[base + 1], cpu.rgba[base + 2], cpu.rgba[base + 3]]
            let b = [gpu[base], gpu[base + 1], gpu[base + 2], gpu[base + 3]]
            let d = max(
                max(UInt8(abs(Int(a[0]) - Int(b[0]))), UInt8(abs(Int(a[1]) - Int(b[1])))),
                max(UInt8(abs(Int(a[2]) - Int(b[2]))), UInt8(abs(Int(a[3]) - Int(b[3]))))
            )
            diff.maxChannel = max(diff.maxChannel, d)
            if d <= tolerance { continue }
            diff.outlierPixels += 1
            if diff.first == nil {
                let x = UInt32(at) % cpu.width
                let y = UInt32(at) / cpu.width
                let p = cpu.blame(scene, x: x, y: y)
                diff.first = OraclePixelBlame(
                    x: x,
                    y: y,
                    expected: a,
                    actual: b,
                    node: p?.node,
                    source: p?.source
                )
            }
        }
        return diff
    }
}
