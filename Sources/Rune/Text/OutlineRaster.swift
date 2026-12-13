import Foundation
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

// MARK: - Outline Instance & Constants (rune::text::outline)

/// A glyph drawn from its GPU/CPU quadratic outline record (`rune::text::outline::Outline`).
public struct GlyphOutline: Sendable, Hashable {
    /// Text weight multiplier aligning Windfoil's exact curve integration with CoreText flattening.
    public static let textWeight: Double = 0.93
    static func dilation(ppem: Float, inkBucket: UInt8, ttHinted: Bool = false) -> Double {
        let coefficient = 0.0058.addingProduct(Double(min(4, inkBucket)) * 0.25, 0.010000000000000002)
        return min(Double(Float(0.3)), Double(ppem) * coefficient) * (ttHinted ? 0.5 : textWeight)
    }
    /// Maximum rest-pixel offset applied by CoreGraphics hint transforms.
    public static let hintReach: Float = 1.5

    /// Baseline origin in device pixels `[x, y]`.
    public var pen: SIMD2<Float>
    /// Rest pixels per font unit.
    public var scale: Float
    /// Device pixels per rest pixel.
    public var zoom: Float
    /// Outline store record index.
    public var record: UInt32
    /// Hint transform record index (`0` for none).
    public var hint: UInt32
    /// Dilation radius in rest pixels.
    public var radius: Float
    /// Coverage function selector:
    /// - `0`: Windfoil grayscale box filter
    /// - `1`: Slug 2-ray grayscale
    /// - `2`: Direct outline subpixel (RGB/BGR/VRGB/VBGR + box3/fir5/light5)
    /// - `3`: Horizontal 3×-wide R8 atlas fill, box-3 (`[1/3, 1/3, 1/3]`)
    /// - `4`: Composite native multi-glyph tile
    /// - `5`: Horizontal 3×-wide R8 atlas fill, 5-tap FIR FreeType (`(8, 77, 86, 77, 8) / 256`)
    /// - `6`: Horizontal 3×-wide R8 atlas fill, 5-tap FIR Light/Gibson (`(1, 2, 3, 2, 1) / 9`)
    /// - `7`: Vertical 3×-tall R8 atlas fill, box-3 (`[1/3, 1/3, 1/3]`)
    /// - `8`: Vertical 3×-tall R8 atlas fill, 5-tap FIR FreeType (`(8, 77, 86, 77, 8) / 256`)
    /// - `9`: Vertical 3×-tall R8 atlas fill, 5-tap FIR Light/Gibson (`(1, 2, 3, 2, 1) / 9`)
    /// - `10`: Horizontal 3×-wide `[R, G, B]` R8 atlas fill, 2D subpixel single-tier analytic box
    /// - `11`: Horizontal 3×-wide `[R, G, B]` R8 atlas fill, 2D subpixel smooth 2-tier `fir5` defringing
    /// - `12`: Horizontal 3×-wide `[R, G, B]` R8 atlas fill, 2D subpixel crisp 2-tier `light5` defringing
    public var coverage: UInt32

    public init(
        pen: SIMD2<Float>,
        scale: Float,
        zoom: Float,
        record: UInt32,
        hint: UInt32 = 0,
        radius: Float = 0,
        coverage: UInt32 = 0
    ) {
        self.pen = pen
        self.scale = scale
        self.zoom = zoom
        self.record = record
        self.hint = hint
        self.radius = radius
        self.coverage = coverage
    }

    /// Extra rest-pixel mask bbox padding `(padX, padY)` needed so 5-tap LCD FIR filter
    /// tails (`±2/3 px` from outer subpixels) or 2D subpixel geometry offsets/2-tier outer radii
    /// (`10, 11, 12`) never clip at glyph mask edges.
    public static func firPadding(forCoverage coverage: UInt32) -> (padX: Float, padY: Float) {
        switch coverage {
        case 5, 6: return (1.0, 0.0)
        case 8, 9: return (0.0, 1.0)
        case 10, 11, 12: return (1.0, 1.0)
        default: return (0.0, 0.0)
        }
    }

    /// Device-pixel bounding rect `[x, y, w, h]` holding every pixel touched by `bbox` (in font units, y up).
    public func rect(bbox: SIMD4<Float>) -> SIMD4<Float> {
        rect(bbox: bbox, padX: 0, padY: 0)
    }

    /// Device-pixel bounding rect `[x, y, w, h]` with optional extra rest-pixel padding `(padX, padY)`
    /// (for example `(1, 0)` or `(0, 1)` when using a 5-tap LCD FIR filter).
    public func rect(bbox: SIMD4<Float>, padX: Float, padY: Float) -> SIMD4<Float> {
        let s = scale
        let r = radius
        let z = zoom
        let reach: Float = hint != 0 ? Self.hintReach : 0
        let px = max(0, padX)
        let py = max(0, padY)
        let x0 = bbox[0] * s - r - 1.0 - px
        let x1 = bbox[2] * s + r + 1.0 + px
        let y0 = bbox[1] * s - reach - 1.0 - py
        let y1 = bbox[3] * s + 2.0 * r + reach + 1.0 + py
        return SIMD4<Float>(pen[0] + x0 * z, pen[1] - y1 * z, (x1 - x0) * z, (y1 - y0) * z)
    }
}

/// Luminance- and panel-aware outline stem-darkening helpers reusing Windfoil's monotone
/// directional dilation (`GlyphOutline.radius`) without rebuilding outline curves.
public enum OutlineDilation: Sendable {
    /// Hard safety cap in rest pixels so thin dark strokes gain legibility on bright OLEDs
    /// without closing small counters.
    public static let maxOLEDRadius: Double = 0.16

    /// Subtle FreeType CFF/autofit-inspired stem-darkening radius (in rest pixels) for OLED
    /// grayscale rendering:
    /// - Bright ink (`inkLinearLuma >= 0.5`, e.g. white-on-black OLED) returns `0.0` to avoid
    ///   amplifying emissive OLED halation and blooming.
    /// - Dark ink (`inkLinearLuma < 0.5`, e.g. dark-on-light OLED) adds modest small-ppem stem
    ///   darkening (~`0.10–0.13 px` at 9–16 ppem, `scale = 1.0`), tapering smoothly to `0.0` by
    ///   `32 ppem` and scaling down at HiDPI (`scale >= 2.0`).
    public static func oledRadius(
        ppem: Float,
        inkLinearLuma: Double,
        scale: Float = 1.0,
        enabled: Bool = true
    ) -> Double {
        guard enabled, ppem.isFinite, ppem > 0, inkLinearLuma.isFinite, scale.isFinite, scale > 0 else {
            return 0.0
        }
        let luma = min(1.0, max(0.0, inkLinearLuma))
        guard luma < 0.5 else { return 0.0 }
        let p = Double(ppem)
        guard p < 32.0 else { return 0.0 }

        let base: Double
        if p < 8.0 {
            base = 0.12 * (p / 8.0)
        } else if p <= 16.0 {
            let u = (p - 12.0) / 4.0
            base = 0.13 - 0.01 * u * u
        } else {
            let t = (p - 16.0) / 16.0
            let smooth = 1.0 - t * t * (3.0 - 2.0 * t)
            base = 0.12 * smooth
        }

        let darkness = 1.0 - luma * 2.0
        let s = Double(scale)
        let scaleFactor = s <= 1.0 ? 1.0 : max(0.35, 1.0 / s.squareRoot())
        return min(maxOLEDRadius, max(0.0, base * darkness * scaleFactor))
    }

    /// Convenience overload mapping Rune's 5-level ink luminance bucket (`0...4`) to linear luma.
    public static func oledRadius(
        ppem: Float,
        inkBucket: UInt8,
        scale: Float = 1.0,
        enabled: Bool = true
    ) -> Double {
        oledRadius(ppem: ppem, inkLinearLuma: Double(min(4, inkBucket)) * 0.25, scale: scale, enabled: enabled)
    }

    /// Windfoil `.windfoil` dilation radius with optional OLED halation damping:
    /// when `oledHalationCompensation` is enabled, suppresses macOS's 2.7× bright-ink over-dilation
    /// (`bucket >= 2 -> 0.0`) and bounds dark-ink dilation to the smaller of macOS classic dark
    /// dilation and the OLED stem-darkening curve.
    public static func appleDilation(
        ppem: Float,
        inkBucket: UInt8,
        ttHinted: Bool = false,
        oledHalationCompensation: Bool = false,
        scale: Float = 1.0
    ) -> Double {
        guard oledHalationCompensation else {
            return GlyphOutline.dilation(ppem: ppem, inkBucket: inkBucket, ttHinted: ttHinted)
        }
        let bucket = min(4, inkBucket)
        guard bucket < 2 else { return 0.0 }
        let darkClassic = GlyphOutline.dilation(ppem: ppem, inkBucket: 0, ttHinted: ttHinted)
        let oled = oledRadius(ppem: ppem, inkBucket: bucket, scale: scale, enabled: true)
        return min(darkClassic, oled)
    }

    /// CoreGraphics / `AppleClassicGlyph` dilation radius with optional OLED halation damping
    /// (without Windfoil's `0.93` curve-integration factor).
    public static func appleClassicRadius(
        ppem: Float,
        inkBucket: UInt8,
        oledHalationCompensation: Bool = false,
        scale: Float = 1.0
    ) -> Double {
        let bucket = min(4, inkBucket)
        let standard = min(Double(Float(0.3)), Double(ppem) * (0.0058 + Double(bucket) * 0.0025))
        guard oledHalationCompensation else { return standard }
        guard bucket < 2 else { return 0.0 }
        let darkClassic = min(Double(Float(0.3)), Double(ppem) * 0.0058)
        let oled = oledRadius(ppem: ppem, inkBucket: bucket, scale: scale, enabled: true)
        return min(darkClassic, oled)
    }
}

/// How an outline is grid-fitted before storing (`rune::text::outline::Hinting`).
public enum OutlineHinting: Sendable, Equatable, Hashable {
    case none
    case trueType(ppem: Float)
    case auto(ppem: Float)
    case vertical(ppem: Float)

    public static func fromKey(_ bits: UInt64) -> Self {
        guard bits != 0 else { return .none }
        let ppem = Float(bitPattern: UInt32(truncatingIfNeeded: bits))
        switch bits >> 32 {
        case 0: return .trueType(ppem: ppem)
        case 1: return .auto(ppem: ppem)
        case 2: return .vertical(ppem: ppem)
        default: return .none
        }
    }

    public func key() -> UInt64 {
        switch self {
        case .none:
            return 0
        case .trueType(let ppem):
            return UInt64(ppem.bitPattern)
        case .auto(let ppem):
            return (1 << 32) | UInt64(ppem.bitPattern)
        case .vertical(let ppem):
            return (2 << 32) | UInt64(ppem.bitPattern)
        }
    }
}

// MARK: - Outline Path & Band Builder (rune::text::outline::build)

/// Vector outline command in glyph/font space (`y` up).
public enum OutlinePathCommand: Sendable, Equatable {
    case moveTo(SIMD2<Double>)
    case lineTo(SIMD2<Double>)
    case quadTo(SIMD2<Double>, SIMD2<Double>)
    case curveTo(SIMD2<Double>, SIMD2<Double>, SIMD2<Double>)
    case close
}

/// Built outline record ready for upload to `OutlineStore` (`rune::text::outline::build::Built`).
public struct BuiltOutline: Sendable, Equatable {
    public var texels: [SIMD4<UInt32>]
    /// Ink box in font units before dilation: `[x0, y0, x1, y1]` (y up).
    public var bbox: SIMD4<Float>
    public var upem: Float

    public init(texels: [SIMD4<UInt32>], bbox: SIMD4<Float>, upem: Float = 0) {
        self.texels = texels
        self.bbox = bbox
        self.upem = upem
    }
}

public enum OutlineBuilder {
    static let targetPerBand = 10
    static let maxBands = 64
    static let sortMin = 4
    static let connectorBit: UInt32 = 1 << 8

    struct Quad {
        var x0, y0, cx, cy, x1, y1: Double
    }

    struct Element {
        var q: Quad
        var code: UInt32

        var isConnector: Bool { (code & OutlineBuilder.connectorBit) != 0 }
        var yRange: (Double, Double) { (min(q.y0, q.y1), max(q.y0, q.y1)) }
        var xMax: Double { max(q.x0, max(q.cx, q.x1)) }
    }

    /// Builds `commands` (in font space scaled by `unit`, leaning by `skew = tan(angle)`) into
    /// dilated monotone pieces and row bands, or `nil` for an empty outline.
    public static func build<S: Sequence>(
        commands: S,
        unit: Double = 1.0,
        skew: Double = 0.0,
        upem: Float = 0.0
    ) -> BuiltOutline? where S.Element == OutlinePathCommand {
        var texels: [SIMD4<UInt32>] = []
        guard let built = buildInto(commands: commands, unit: unit, skew: skew, upem: upem, texels: &texels)
        else { return nil }
        return BuiltOutline(texels: texels, bbox: built.bbox, upem: built.upem)
    }

    static func buildInto<S: Sequence>(
        commands: S,
        unit: Double = 1.0,
        skew: Double = 0.0,
        upem: Float = 0.0,
        texels: inout [SIMD4<UInt32>]
    ) -> ExtractedOutline? where S.Element == OutlinePathCommand {
        texels.removeAll(keepingCapacity: true)
        var ctrs = contours(commands, unit: unit, skew: skew)
        guard !ctrs.allSatisfy(\.isEmpty) else { return nil }
        if signedArea(ctrs) < 0 {
            ctrs = reverse(ctrs)
        }
        var elements: [Element] = []
        for c in ctrs {
            dilationElements(c, into: &elements)
        }
        var x0 = Double.greatestFiniteMagnitude
        var y0 = Double.greatestFiniteMagnitude
        var x1 = -Double.greatestFiniteMagnitude
        var y1 = -Double.greatestFiniteMagnitude
        for c in ctrs {
            for q in c {
                x0 = min(x0, min(q.x0, min(q.cx, q.x1)))
                y0 = min(y0, min(q.y0, min(q.cy, q.y1)))
                x1 = max(x1, max(q.x0, max(q.cx, q.x1)))
                y1 = max(y1, max(q.y0, max(q.cy, q.y1)))
            }
        }
        guard x1 >= x0 && y1 >= y0 else { return nil }
        bands(elements, y0: y0, y1: y1, texels: &texels)
        return ExtractedOutline(
            bbox: SIMD4<Float>(Float(x0), Float(y0), Float(x1), Float(y1)),
            upem: upem
        )
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    /// Extracts font-unit `OutlinePathCommand`s from a CoreText glyph (`CTFontCreatePathForGlyph`).
    public static func commands(font: CTFont, glyph: CGGlyph) -> [OutlinePathCommand] {
        var commands: [OutlinePathCommand] = []
        self.commands(font: font, glyph: glyph, into: &commands)
        return commands
    }

    static func commands(font: CTFont, glyph: CGGlyph, into storage: inout [OutlinePathCommand]) {
        storage.removeAll(keepingCapacity: true)
        guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return }
        let upem = Double(CTFontGetUnitsPerEm(font))
        let fontSize = Double(CTFontGetSize(font))
        let toFontUnits = fontSize > 0 ? upem / fontSize : 1.0

        var out: [OutlinePathCommand] = []
        swap(&out, &storage)
        path.applyWithBlock { elemPtr in
            let elem = elemPtr.pointee
            func pt(_ idx: Int) -> SIMD2<Double> {
                let p = elem.points[idx]
                return SIMD2<Double>(Double(p.x) * toFontUnits, Double(p.y) * toFontUnits)
            }
            switch elem.type {
            case .moveToPoint:
                out.append(.moveTo(pt(0)))
            case .addLineToPoint:
                out.append(.lineTo(pt(0)))
            case .addQuadCurveToPoint:
                out.append(.quadTo(pt(0), pt(1)))
            case .addCurveToPoint:
                out.append(.curveTo(pt(0), pt(1), pt(2)))
            case .closeSubpath:
                out.append(.close)
            @unknown default:
                break
            }
        }
        swap(&out, &storage)
    }
    #endif

    private static func contours<S: Sequence>(
        _ commands: S,
        unit: Double,
        skew: Double
    ) -> [[Quad]] where S.Element == OutlinePathCommand {
        func mapPt(_ v: SIMD2<Double>) -> SIMD2<Double> {
            SIMD2<Double>((v.x + v.y * skew) * unit, v.y * unit)
        }
        var out: [[Quad]] = []
        var cur = SIMD2<Double>.zero
        var start = SIMD2<Double>.zero
        var isOpen = false

        func closeCurrent() {
            guard !out.isEmpty, !out[out.count - 1].isEmpty else { return }
            out[out.count - 1].append(Quad(
                x0: cur.x, y0: cur.y,
                cx: (cur.x + start.x) * 0.5, cy: (cur.y + start.y) * 0.5,
                x1: start.x, y1: start.y
            ))
        }

        for cmd in commands {
            switch cmd {
            case .moveTo(let a):
                if isOpen { closeCurrent() }
                let mapped = mapPt(a)
                cur = mapped
                start = mapped
                isOpen = true
                out.append([])
            case .lineTo(let a):
                let mapped = mapPt(a)
                if !out.isEmpty {
                    out[out.count - 1].append(Quad(
                        x0: cur.x, y0: cur.y,
                        cx: (cur.x + mapped.x) * 0.5, cy: (cur.y + mapped.y) * 0.5,
                        x1: mapped.x, y1: mapped.y
                    ))
                }
                cur = mapped
            case .quadTo(let c1, let a):
                let mc1 = mapPt(c1)
                let ma = mapPt(a)
                if !out.isEmpty {
                    out[out.count - 1].append(Quad(
                        x0: cur.x, y0: cur.y,
                        cx: mc1.x, cy: mc1.y,
                        x1: ma.x, y1: ma.y
                    ))
                }
                cur = ma
            case .curveTo(let c1, let c2, let a):
                let mc1 = mapPt(c1)
                let mc2 = mapPt(c2)
                let ma = mapPt(a)
                if !out.isEmpty {
                    cubicQuads([cur, mc1, mc2, ma], into: &out[out.count - 1])
                }
                cur = ma
            case .close:
                if isOpen { closeCurrent() }
                cur = start
                isOpen = false
            }
        }
        if isOpen { closeCurrent() }
        return out
    }

    static func cubicQuadError(_ p: [SIMD2<Double>]) -> Double {
        let dx = p[3].x - 3.0 * p[2].x + 3.0 * p[1].x - p[0].x
        let dy = p[3].y - 3.0 * p[2].y + 3.0 * p[1].y - p[0].y
        return hypot(dx, dy) * 3.0.squareRoot() / 36.0
    }

    private static func cubicQuads(_ p: [SIMD2<Double>], into out: inout [Quad]) {
        let needed = ceil(cbrt(cubicQuadError(p) / 0.1))
        cubicQuads(p, parts: Int(min(16, max(1, needed))), into: &out)
    }

    static func cubicQuads(_ p: [SIMD2<Double>], parts n: Int, into out: inout [Quad]) {
        func at(_ t: Double) -> SIMD2<Double> {
            let u = 1.0 - t
            let w0 = u * u * u
            let w1 = 3.0 * u * u * t
            let w2 = 3.0 * u * t * t
            let w3 = t * t * t
            return p[0] * w0 + p[1] * w1 + p[2] * w2 + p[3] * w3
        }

        func tangent(_ t: Double) -> SIMD2<Double> {
            let u = 1.0 - t
            let a = (p[1] - p[0]) * (u * u)
            let b = (p[2] - p[1]) * (2.0 * u * t)
            let c = (p[3] - p[2]) * (t * t)
            return (a + b + c) * 3.0
        }

        for i in 0..<n {
            let t0 = Double(i) / Double(n)
            let t1 = Double(i + 1) / Double(n)
            let a = at(t0)
            let b = at(t1)
            let ta = tangent(t0)
            let tb = tangent(t1)
            let den = ta.x * tb.y - ta.y * tb.x
            var c: SIMD2<Double>
            if abs(den) > 1e-12 {
                let s = ((b.x - a.x) * tb.y - (b.y - a.y) * tb.x) / den
                c = a + ta * s
            } else {
                let m = at((t0 + t1) * 0.5)
                c = m * 2.0 - (a + b) * 0.5
            }
            let chord = hypot(b.x - a.x, b.y - a.y)
            let off = hypot(c.x - (a.x + b.x) * 0.5, c.y - (a.y + b.y) * 0.5)
            if !(abs(den) > 1e-12 && off <= chord * 2.0) {
                let m = at((t0 + t1) * 0.5)
                c = m * 2.0 - (a + b) * 0.5
            }
            out.append(Quad(x0: a.x, y0: a.y, cx: c.x, cy: c.y, x1: b.x, y1: b.y))
        }
    }

    static func signedArea(_ contours: [[Quad]]) -> Double {
        func cross(_ ax: Double, _ ay: Double, _ bx: Double, _ by: Double) -> Double {
            ax * by - ay * bx
        }
        var sum = 0.0
        for c in contours {
            for q in c {
                sum += 2.0 * cross(q.x0, q.y0, q.cx, q.cy)
                    + cross(q.x0, q.y0, q.x1, q.y1)
                    + 2.0 * cross(q.cx, q.cy, q.x1, q.y1)
            }
        }
        return sum / 6.0
    }

    static func reverse(_ contours: [[Quad]]) -> [[Quad]] {
        contours.map { c in
            c.reversed().map { q in
                Quad(x0: q.x1, y0: q.y1, cx: q.cx, cy: q.cy, x1: q.x0, y1: q.y0)
            }
        }
    }

    static func code(x: Int32, y: Int32) -> UInt32 {
        UInt32(bitPattern: (x + 1) | (y << 2))
    }

    private static func directionCode(_ q: Quad) -> UInt32 {
        func sign(_ v: Float) -> Int32 { v > 0 ? 1 : (v < 0 ? -1 : 0) }
        let dx = Float(q.x1) - Float(q.x0)
        let dy = Float(q.y1) - Float(q.y0)
        return code(x: sign(dy), y: 1 - sign(dx))
    }

    private static func extremumT(_ p0: Double, _ p1: Double, _ p2: Double) -> Double? {
        let a = p0 - 2.0 * p1 + p2
        guard a != 0 else { return nil }
        let t = (p0 - p1) / a
        return (t > 0.0 && t < 1.0) ? t : nil
    }

    private static func subdivide(_ q: Quad, t: Double) -> (Quad, Quad) {
        func lerp(_ a: Double, _ b: Double) -> Double { a + (b - a) * t }
        let x01 = lerp(q.x0, q.cx)
        let y01 = lerp(q.y0, q.cy)
        let x12 = lerp(q.cx, q.x1)
        let y12 = lerp(q.cy, q.y1)
        let xm = lerp(x01, x12)
        let ym = lerp(y01, y12)
        return (
            Quad(x0: q.x0, y0: q.y0, cx: x01, cy: y01, x1: xm, y1: ym),
            Quad(x0: xm, y0: ym, cx: x12, cy: y12, x1: q.x1, y1: q.y1)
        )
    }

    static func monotone(_ q: Quad, into out: inout [Quad]) {
        let tx = extremumT(q.x0, q.cx, q.x1)
        let ty = extremumT(q.y0, q.cy, q.y1)
        let ts: [Double]
        switch (tx, ty) {
        case (.some(let a), .some(let b)):
            ts = a <= b ? [a, b] : [b, a]
        case (.some(let a), .none):
            ts = [a]
        case (.none, .some(let b)):
            ts = [b]
        case (.none, .none):
            ts = []
        }
        var rest = q
        var consumed = 0.0
        for t in ts {
            let local = (t - consumed) / (1.0 - consumed)
            guard local > 0.0 && local < 1.0 else { continue }
            let (l, r) = subdivide(rest, t: local)
            out.append(l)
            rest = r
            consumed = t
        }
        out.append(rest)
    }

    private static func dilationElements(_ contour: [Quad], into out: inout [Element]) {
        guard !contour.isEmpty else { return }
        var pieces: [(Quad, UInt32)] = []
        for q in contour {
            if q.x0 == q.x1 && q.y0 == q.y1 {
                pieces.append((q, code(x: 0, y: 1)))
                continue
            }
            var split: [Quad] = []
            monotone(q, into: &split)
            for s in split {
                pieces.append((s, directionCode(s)))
            }
        }
        let n = pieces.count
        for i in 0..<n {
            let (q, c) = pieces[i]
            if q.y0 != q.cy || q.y0 != q.y1 {
                out.append(Element(q: q, code: c | (c << 4)))
            }
            let next = pieces[(i + 1) % n].1
            if next != c {
                let conn = Quad(x0: q.x1, y0: q.y1, cx: q.x1, cy: q.y1, x1: q.x1, y1: q.y1)
                out.append(Element(q: conn, code: c | (next << 4) | connectorBit))
            }
        }
    }

    private static func bands(_ elements: [Element], y0: Double, y1: Double, texels: inout [SIMD4<UInt32>]) {
        let n = elements.count
        var r = n <= targetPerBand ? 1 : min(maxBands, (n + targetPerBand - 1) / targetPerBand)
        let invH = (r > 1 && y1 > y0) ? Double(r) / (y1 - y0) : 0.0
        if invH == 0.0 { r = 1 }

        func bandIndex(_ y: Double) -> Int {
            guard invH != 0.0 else { return 0 }
            return min(r - 1, max(0, Int(floor((y - y0) * invH))))
        }

        var buckets = [[Int]](repeating: [], count: r)
        for (k, e) in elements.enumerated() {
            let (lo, hi) = e.yRange
            if e.isConnector {
                buckets[bandIndex(lo)].append(k)
            } else {
                for b in bandIndex(lo)...bandIndex(hi) {
                    buckets[b].append(k)
                }
            }
        }

        encodeBucketsInto(&buckets, elements: elements, y0: y0, invH: invH, texels: &texels)
    }

    static func encodeBuckets(
        _ buckets: inout [[Int]], elements: [Element], y0: Double, invH: Double, capacity: Int = 0
    ) -> [SIMD4<UInt32>] {
        var texels: [SIMD4<UInt32>] = []
        if capacity > 0 { texels.reserveCapacity(capacity) }
        encodeBucketsInto(&buckets, elements: elements, y0: y0, invH: invH, texels: &texels)
        return texels
    }

    private static func encodeBucketsInto(
        _ buckets: inout [[Int]], elements: [Element], y0: Double, invH: Double,
        texels: inout [SIMD4<UInt32>]
    ) {
        @inline(__always) func bits(_ v: Double) -> UInt32 { Float(v).bitPattern }
        let r = buckets.count
        let count = buckets.reduce(1 + r) { $0 + 2 * $1.count }
        if count > texels.capacity { texels.reserveCapacity(count) }
        texels.append(SIMD4(1, UInt32(r), bits(y0), bits(invH)))
        texels.append(contentsOf: repeatElement(.zero, count: r))

        for b in 0..<r {
            if buckets[b].count > sortMin {
                buckets[b].sort { elements[$0].xMax > elements[$1].xMax }
            }
            texels[1 + b] = SIMD4<UInt32>(UInt32(texels.count), UInt32(buckets[b].count), 0, 0)
            for k in buckets[b] {
                let e = elements[k]
                texels.append(SIMD4<UInt32>(bits(e.q.x0), bits(e.q.y0), bits(e.q.cx), bits(e.q.cy)))
                texels.append(SIMD4<UInt32>(bits(e.q.x1), bits(e.q.y1), e.code, bits(e.xMax)))
            }
        }
    }
}

// MARK: - Outline Store (rune::text::outline::store)

public enum OutlineSupport: Sendable, Equatable {
    case untried
    case drawn
    /// The CPU painter can fill masks in parallel but cannot emit a direct outline.
    case masksOnly
    case unavailable

    public var drawsOutlines: Bool { self == .untried || self == .drawn }
    public var queuesFills: Bool { self == .masksOnly || self == .drawn }
}

/// An immutable copy-on-write view of the packed glyph curves used by a frame.
/// Records append within a generation. A renderer can upload just the rows
/// touched since its previous snapshot, even when intermediate frames were skipped.
public struct RenderOutlineAtlas: Sendable {
    public let storeID: UUID
    public let generation: UInt64
    let payload: OutlineAtlasPayload
    public var texels: [SIMD4<UInt32>] { payload.materialized() }
    public let usedTexels: Int
    public let requestsLCD: Bool

    init(storeID: UUID, generation: UInt64, texels: [SIMD4<UInt32>], usedTexels: Int,
         requestsLCD: Bool, base: Int = 0, sources: OutlineSources? = nil) {
        self.storeID = storeID
        self.generation = generation
        self.usedTexels = usedTexels
        self.requestsLCD = requestsLCD
        payload = OutlineAtlasPayload(base: base, values: texels, used: usedTexels, sources: sources)
    }

    public func makeStore() -> OutlineStore { OutlineStore(snapshot: self) }
}

public final class OutlineStore: @unchecked Sendable {
    public static let width: UInt32 = 1024
    public static let minRows: UInt32 = 4
    static let activeSoftRows: UInt32 = 256
    #if os(WASI)
    public static let maxRows: UInt32 = 512
    public static let maxGlyphs: Int = 12_288
    #else
    public static let maxRows: UInt32 = 2048
    /// Hard cap on entries in `OutlineStore.glyphs` (outlined glyphs + cached empty misses, upstream `971658ecd`).
    public static let maxGlyphs: Int = 32_768
    #endif
    /// Cap on cached empty/`nil` entries pruned in place without invalidating live GPU outlines (`971658ecd`).
    public static let maxEmptyGlyphs: Int = 8_192

    public struct Key: Hashable, Sendable, Equatable {
        public var font: UInt64
        public var index: UInt32
        public var glyph: UInt32
        public var coords: UInt64
        public var skew: UInt8
        public var hinted: UInt64

        public init(
            font: UInt64,
            index: UInt32 = 0,
            glyph: UInt32,
            coords: UInt64 = 0,
            skew: UInt8 = 0,
            hinted: UInt64 = 0
        ) {
            self.font = font
            self.index = index
            self.glyph = glyph
            self.coords = coords
            self.skew = skew
            self.hinted = hinted
        }
    }

    public struct Glyph: Sendable, Equatable {
        public var record: UInt32
        public var bbox: SIMD4<Float>
        public var upem: Float

        public init(record: UInt32, bbox: SIMD4<Float>, upem: Float) {
            self.record = record
            self.bbox = bbox
            self.upem = upem
        }
    }

    public enum Found: Sendable, Equatable {
        case outline(Glyph)
        case empty
        case full
    }

    private let storage: OutlineTexels
    private var sources = OutlineSources()
    private var used: Int { storage.used }
    private var glyphs: [Key: Glyph?] = [:]
    private var emptyGlyphs: Int = 0
    /// All 11 floats live in the hash table. Keys compare the exact bit
    /// patterns, including negative zero, without an extra array allocation.
    private struct HintKey: Hashable {
        let a, b, c, d, e, f, g, h, i, j, k: UInt32

        init(_ v: [Double]) {
            a = Float(v[0]).bitPattern
            b = Float(v[1]).bitPattern
            c = Float(v[2]).bitPattern
            d = Float(v[3]).bitPattern
            e = Float(v[4]).bitPattern
            f = Float(v[5]).bitPattern
            g = Float(v[6]).bitPattern
            h = Float(v[7]).bitPattern
            i = Float(v[8]).bitPattern
            j = Float(v[9]).bitPattern
            k = Float(v[10]).bitPattern
        }

        var bits: [UInt32] { [a, b, c, d, e, f, g, h, i, j, k] }
    }
    private var hints: [HintKey: UInt32] = [:]
    private var full: Bool = false
    /// Runtime maximum texture rows clamped by device texture size (`9d4b4636f`).
    public private(set) var maxTextureRows: UInt32 = OutlineStore.maxRows
    #if os(Linux) || os(Windows) || os(Android)
    var desktopCoverage = DesktopOutlineCoverageCache()
    #endif
    let storeID = UUID()
    public private(set) var generation: UInt64 = 0
    public private(set) var support: OutlineSupport = .untried

    /// Diagram records and text share packed outline storage. The diagram
    /// cap and reserved headroom keep an ineligible path from forcing a reset.
    private var cachedDiagrams: DiagramPathCache?
    public private(set) var diagramTexelsUsed = 0
    public private(set) var maxDiagramTexels = 131_072

    public var diagramCache: DiagramPathCache {
        if let cachedDiagrams { return cachedDiagrams }
        let cache = DiagramPathCache()
        cachedDiagrams = cache
        return cache
    }

    public var remainingTexels: Int {
        max(0, Int(maxTextureRows * Self.width) - max(1, used))
    }

    public func hasHeadroom(_ neededTexels: Int, reserveTexels: Int) -> Bool {
        let available = remainingTexels
        guard neededTexels >= 0, neededTexels <= available else { return false }
        return max(0, reserveTexels) <= available - neededTexels
    }

    public func setMaxDiagramTexels(_ limit: Int) {
        maxDiagramTexels = max(0, limit)
    }

    public func hasDiagramTexelBudget(_ neededTexels: Int) -> Bool {
        neededTexels >= 0 && neededTexels <= maxDiagramTexels - diagramTexelsUsed
    }

    func canResolve(_ spec: DiagramPathSpec, compiled: CompiledDiagramPath, budget: PathBudget) -> Bool {
        let cache = cachedDiagrams ?? DiagramPathCache()
        if cache.resident(spec, generation: generation, touch: false) != nil { return true }
        let needed = compiled.stats.texelCount
        return cache.canCache(spec, compiled) && cache.canTrackResident(spec)
            && hasDiagramTexelBudget(needed) && hasHeadroom(needed, reserveTexels: budget.minStoreHeadroomTexels)
    }

    public func resolveDiagramPath(
        _ spec: DiagramPathSpec, transform: DiagramPathTransform, budget: PathBudget = .default
    ) -> DiagramPathResolution {
        guard support.drawsOutlines else { return .fallback(.outlinesUnavailable) }
        let scale: Float
        switch spec.classifyPreflight(transform: transform, budget: budget) {
        case .failure(let reason): return .fallback(reason)
        case .success(let value): scale = value
        }
        let cache = diagramCache
        if let hit = cache.resident(spec, generation: generation, touch: true) {
            if let reason = hit.stats.rejection(bbox: hit.bbox, scale: scale, budget: budget) {
                return .fallback(reason)
            }
            return .analytic(ResolvedAnalyticPath(record: hit.record, bbox: hit.bbox, scale: scale, stats: hit.stats))
        }
        if let reason = cache.lookupRejection(spec, budget: budget) { return .fallback(reason) }

        let compiled: CompiledDiagramPath
        let insert: Bool
        if let hit = cache.lookupCompiled(spec) {
            if let reason = hit.stats.rejection(bbox: hit.bbox, scale: scale, budget: budget) {
                return .fallback(reason)
            }
            compiled = hit
            insert = false
        } else {
            guard cache.canTrackResident(spec), cache.maxEntries > 0, diagramTexelsUsed < maxDiagramTexels else {
                return .fallback(.outlineStoreCapacity)
            }
            cache.noteMiss()
            switch OutlineBuilder.compileDiagramPath(spec, scale: scale, budget: budget) {
            case .failure(let reason):
                cache.recordRejection(spec, reason: reason, budget: budget)
                return .fallback(reason)
            case .success(let built):
                compiled = built
                insert = true
            }
        }
        let needed = compiled.texels.count
        guard (!insert || cache.canCache(spec, compiled)), cache.canTrackResident(spec),
              hasDiagramTexelBudget(needed), hasHeadroom(needed, reserveTexels: budget.minStoreHeadroomTexels),
              let record = push(compiled.texels, relative: true) else { return .fallback(.outlineStoreCapacity) }
        sources.rememberDiagram(spec, scale: scale, budget: budget, at: record, count: needed)
        diagramTexelsUsed += needed
        if insert {
            let admitted = cache.insertCompiled(spec, compiled: compiled)
            assert(admitted)
        }
        cache.record(spec, generation: generation, index: record, compiled: compiled)
        return .analytic(ResolvedAnalyticPath(record: record, bbox: compiled.bbox, scale: scale, stats: compiled.stats))
    }

    /// Number of cached entries (outlines + empty misses).
    public var cachedGlyphCount: Int { glyphs.count }
    /// Number of cached empty (`nil`) entries.
    public var cachedEmptyGlyphCount: Int { emptyGlyphs }

    /// Clamps the store's row ceiling to a device's maximum 2D texture dimension (`9d4b4636f`).
    public func setMaxTextureRows(_ rows: UInt32) {
        maxTextureRows = max(1, min(Self.maxRows, rows))
        if used > Int(maxTextureRows * Self.width) { full = true }
    }

    private func pruneEmptyGlyphsIfNeeded() {
        guard emptyGlyphs >= Self.maxEmptyGlyphs || glyphs.count >= Self.maxGlyphs else { return }
        if emptyGlyphs > 0 {
            glyphs = glyphs.filter { $0.value != nil }
            emptyGlyphs = 0
        }
    }

    public init() {
        storage = OutlineTexels()
    }

    public init(texels: [SIMD4<UInt32>]) {
        storage = OutlineTexels(texels)
    }

    fileprivate init(snapshot: RenderOutlineAtlas) {
        let values = snapshot.texels
        storage = OutlineTexels(values, used: min(snapshot.usedTexels, values.count))
    }

    func nativeGlyph(_ key: Key, source: () -> NativeOutlinePath?) -> Found {
        nativeGlyph(key) { _ in source() }
    }

    func nativeGlyph(_ key: Key, source: (inout [OutlinePathCommand]) -> NativeOutlinePath?) -> Found {
        if let cached = glyphs[key] { return cached.map(Found.outline) ?? .empty }
        return OutlineExtractionScratch.borrow { commands, texels in
            guard let path = source(&commands),
                  let built = OutlineBuilder.buildInto(commands: path.commands, upem: path.upem, texels: &texels)
            else { return recordEmpty(key) }
            let result = insertGlyphTexels(key, texels: texels, meta: built)
            if case .outline(let glyph) = result {
                sources.rememberGlyph(path, at: glyph.record, count: texels.count)
            }
            return result
        }
    }

    public func glyph(_ key: Key, build: () -> BuiltOutline?) -> Found {
        if let cached = glyphs[key] { return cached.map(Found.outline) ?? .empty }
        guard let built = build() else { return recordEmpty(key) }
        return insertGlyphTexels(key, texels: built.texels, meta: .init(bbox: built.bbox, upem: built.upem))
    }

    func glyphWith(
        _ key: Key,
        scratch: inout [SIMD4<UInt32>],
        build: (inout [SIMD4<UInt32>]) -> ExtractedOutline?
    ) -> Found {
        if let cached = glyphs[key] { return cached.map(Found.outline) ?? .empty }
        guard let meta = build(&scratch) else { return recordEmpty(key) }
        return insertGlyphTexels(key, texels: scratch, meta: meta)
    }

    private func recordEmpty(_ key: Key) -> Found {
        pruneEmptyGlyphsIfNeeded()
        if glyphs.count < Self.maxGlyphs {
            glyphs[key] = .some(nil)
            emptyGlyphs += 1
        }
        syncTableBytes()
        return .empty
    }

    private func insertGlyphTexels(_ key: Key, texels: [SIMD4<UInt32>], meta: ExtractedOutline) -> Found {
        if glyphs.count >= Self.maxGlyphs {
            pruneEmptyGlyphsIfNeeded()
            syncTableBytes()
            if glyphs.count >= Self.maxGlyphs {
                full = true
                return .full
            }
        }
        guard let record = push(texels, relative: true) else { return .full }
        let glyph = Glyph(record: record, bbox: meta.bbox, upem: meta.upem)
        glyphs[key] = .some(glyph)
        syncTableBytes()
        return .outline(glyph)
    }

    public func hint(_ values: [Double]) -> UInt32 {
        precondition(values.count == 11)
        let key = HintKey(values)
        if let at = hints[key] { return at }
        let bits = key.bits
        guard let at = push(Self.hintTexels(bits), relative: false) else { return 0 }
        hints[key] = at
        syncTableBytes()
        sources.rememberHint(bits, at: at)
        return at
    }

    static func hintTexels(_ bits: [UInt32]) -> [SIMD4<UInt32>] {
        [
            SIMD4(bits[0], bits[1], bits[2], bits[3]),
            SIMD4(bits[4], bits[5], bits[6], bits[7]),
            SIMD4(bits[8], bits[9], bits[10], 0),
        ]
    }

    /// A native text tile may contain overhanging neighbors or combining marks.
    /// Its descriptor preserves shaping order and each source glyph's pixel crop.
    func fill(for tile: DesktopOutlineTile) -> OutlineFillParams? {
        guard tile.generation == generation, let first = tile.components.first else { return nil }
        if tile.components.count == 1 {
            var fill = first.fill
            fill.pen += SIMD2(Float(first.rect.x), Float(first.rect.y))
            return fill
        }
        guard tile.components.count <= 64 else { return nil }
        var packed: [SIMD4<UInt32>] = [SIMD4(UInt32(tile.components.count), 0, 0, 0)]
        packed.reserveCapacity(1 + tile.components.count * 3)
        for part in tile.components {
            let r = part.rect, f = part.fill
            let pen = f.pen + SIMD2(Float(r.x), Float(r.y))
            packed.append(SIMD4(UInt32(r.x), UInt32(r.y), UInt32(r.z), UInt32(r.w)))
            packed.append(SIMD4(pen.x.bitPattern, pen.y.bitPattern, f.scale.bitPattern, f.radius.bitPattern))
            packed.append(SIMD4(f.record, f.hint, f.coverage, 0))
        }
        guard let record = push(packed, relative: false) else { return nil }
        sources.rememberGroup(packed, at: record)
        let subpixel2D = tile.components.first(where: { OutlineCover.is2DSubpixelCoverage($0.fill.coverage) })?.fill.subpixel2D
            ?? tile.subpixel2D
        return OutlineFillParams(record: record, scale: 1, pen: .zero, coverage: 4, subpixel2D: subpixel2D)
    }

    func push(_ incoming: [SIMD4<UInt32>], relative: Bool) -> UInt32? {
        guard let address = storage.push(incoming, relative: relative, limitRows: maxTextureRows) else {
            full = true
            return nil
        }
        return address
    }

    private func clearRecords(keepingCapacity: Bool) {
        sources = OutlineSources()
        generation &+= 1
        diagramTexelsUsed = 0
        cachedDiagrams?.clearResidents()
        full = false
        glyphs.removeAll(keepingCapacity: keepingCapacity)
        emptyGlyphs = 0
        hints.removeAll(keepingCapacity: keepingCapacity)
        syncTableBytes()
        #if os(Linux) || os(Windows) || os(Android)
        desktopCoverage.clear()
        #endif
    }

    /// Restart only after all queued records from the previous frame are unpinned.
    @discardableResult
    public func beginFrame(pinned: Bool) -> Bool {
        acceptCompletedUploads()
        guard full && !pinned else { return false }
        storage.reset(maxRows: maxTextureRows, clearStorage: false)
        clearRecords(keepingCapacity: true)
        return true
    }

    /// Release all records and return to CPU storage. A full release also
    /// forgets compiled diagram paths. The device's row limit is retained.
    public func release() {
        releaseKeepingBacking()
        _ = storage.setBacking(.cpu)
        cachedDiagrams?.release()
    }

    /// Drop resident records without changing the renderer or its path cache.
    public func releaseKeepingBacking() {
        storage.clear()
        clearRecords(keepingCapacity: false)
    }

    public var backing: OutlineBacking { storage.backing }
    public var hasFullCPUTexels: Bool { storage.base == 0 }
    public var gpuUploadedTexels: Int { storage.base }
    public var gpuUploadedRows: UInt32 { storage.uploadedRows }
    public var usedLen: Int { storage.used }
    public var cpuTexelBytes: Int { storage.cpuTexelBytes }
    var cpuTableBytes: Int {
        glyphs.capacity * (MemoryLayout<(Key, Glyph?)>.stride + 1)
            + hints.capacity * (MemoryLayout<(HintKey, UInt32)>.stride + 1)
    }
    var cpuHeapBytes: Int { cpuTexelBytes + cpuTableBytes }
    var trackedHeapBytes: Int64 { storage.trackedBytes }
    var trackedTexelBytes: Int64 { trackedHeapBytes - Int64(storage.tableBytes) }
    private func syncTableBytes() { storage.accountTables(cpuTableBytes) }

    public func hasCPURecord(_ record: UInt32, hint: UInt32 = 0) -> Bool {
        storage.hasRecord(record, hint: hint)
    }

    /// Returns true if CPU fallback invalidated GPU-only record addresses.
    @discardableResult
    public func setBacking(_ backing: OutlineBacking) -> Bool {
        guard storage.setBacking(backing) else { return false }
        clearRecords(keepingCapacity: true)
        return true
    }

    func acceptCompletedUploads() {
        if backing == .gpu { storage.acceptUpload(through: sources.uploaded) }
    }

    func requiresRebuild(_ fill: OutlineFillParams) -> Bool {
        !hasFullCPUTexels && (fill.coverage == 4 || !hasCPURecord(fill.record, hint: fill.hint))
    }

    func rebuiltFill(_ fill: OutlineFillParams) -> (OutlineStore, OutlineFillParams)? {
        sources.rebuiltFill(fill)
    }

    var sourceBytes: Int { sources.bytes }

    public func cpuResidencyBytes() -> OwnerResidency { storage.cpuResidencyBytes() }

    public func trimUnused() {
        acceptCompletedUploads()
        cachedDiagrams?.trimUnused(generation: generation)
        storage.trimUnused()
        if glyphs.capacity > max(64, glyphs.count * 2) {
            glyphs = Dictionary(uniqueKeysWithValues: glyphs.map { ($0.key, $0.value) })
        }
        if hints.capacity > max(16, hints.count * 2) {
            hints = Dictionary(uniqueKeysWithValues: hints.map { ($0.key, $0.value) })
        }
        syncTableBytes()
    }

    public func usedTexels() -> ArraySlice<SIMD4<UInt32>> {
        guard hasFullCPUTexels else { return [] }
        return storage.values.prefix(used)
    }

    public func texel(_ i: UInt32) -> SIMD4<UInt32> { storage.texel(i) }

    public var hasRecords: Bool { used > 1 }
    public var hasDirtyTexels: Bool { storage.dirty != nil }
    var exceedsActiveSoftRows: Bool { rows > Self.activeSoftRows }
    var recoverySources: OutlineSources { sources }
    var glyphEntries: Int { glyphs.count }
    var hintEntries: Int { hints.count }
    func bumpGeneration() { generation &+= 1 }

    public func snapshot(requestsLCD: Bool = false) -> RenderOutlineAtlas? {
        guard hasRecords || requestsLCD else { return nil }
        var values = storage.values
        if backing == .cpu {
            let padded = Int(rows) * Int(Self.width)
            if values.count < padded {
                values.append(contentsOf: repeatElement(.zero, count: padded - values.count))
            }
        }
        return RenderOutlineAtlas(
            storeID: storeID, generation: generation, texels: values, usedTexels: used, requestsLCD: requestsLCD,
            base: storage.base, sources: backing == .gpu ? sources : nil
        )
    }

    public func setSupport(_ support: OutlineSupport) {
        self.support = support
    }

    public var rows: UInt32 { storage.rows }

    /// The supplied byte span is valid only for the duration of the callback.
    /// A throwing upload keeps the full dirty range pending.
    public func drainDirtyRects(
        _ upload: (UInt32, UInt32, UInt32, UInt32, UnsafeRawBufferPointer) throws -> Void
    ) rethrows {
        try storage.drainDirtyRects(upload)
    }

    public func takeDirty() -> (UInt32, [UInt8])? { storage.takeDirty() }
    public func clearDirty() { storage.clearDirty() }

    /// Returns true when a GPU-only prefix forces a fresh store generation.
    @discardableResult
    public func invalidate() -> Bool {
        guard storage.invalidate() else { return false }
        clearRecords(keepingCapacity: true)
        return true
    }

    public func reset() {
        storage.reset(maxRows: maxTextureRows, clearStorage: true)
        clearRecords(keepingCapacity: true)
    }
}

// MARK: - RasterPath State Machine (rune::text::outline::path)

/// Per-text rasterization mode machine (`Still`, `Moving`, `Landing`).
public enum OutlineRasterPath: Sendable, Equatable {
    case still
    case moving
    case landing

    public enum Frame: Sendable, Equatable {
        case resting
        case moving
    }

    public enum PathEffect: Sendable, Equatable {
        case placeMasks
    }

    public enum Emit: Sendable, Equatable {
        case atlas
        case outline
    }

    public mutating func step(_ frame: Frame) -> [PathEffect] {
        switch (self, frame) {
        case (_, .moving):
            self = .moving
            return []
        case (.moving, .resting):
            self = .landing
            return [.placeMasks]
        case (.landing, .resting), (.still, .resting):
            self = .still
            return []
        }
    }

    public var emit: Emit {
        switch self {
        case .still: return .atlas
        case .moving, .landing: return .outline
        }
    }
}

/// Frame-to-frame `OutlineRasterPath` tracker keyed by node ID.
public struct OutlinePaths: Sendable {
    private var now: [UInt64: OutlineRasterPath] = [:]
    private var last: [UInt64: OutlineRasterPath] = [:]

    /// Only the current draws can still reference the outline store.
    internal var isEmpty: Bool { now.isEmpty }

    public init() {}

    public mutating func beginFrame() {
        swap(&now, &last)
        now.removeAll(keepingCapacity: true)
    }

    public mutating func trim() {
        if now.capacity > max(32, 2 * now.count) {
            now = Dictionary(uniqueKeysWithValues: now.map { ($0.key, $0.value) })
        }
        if last.capacity > max(32, 2 * last.count) {
            last = Dictionary(uniqueKeysWithValues: last.map { ($0.key, $0.value) })
        }
    }

    public mutating func keepMoving(_ node: UInt64) {
        last.removeValue(forKey: node)
        now[node] = .moving
    }

    public mutating func step(node: UInt64, frame: OutlineRasterPath.Frame) -> (OutlineRasterPath, [OutlineRasterPath.PathEffect]) {
        if let existing = now[node] {
            return (existing, [])
        }
        var path = last.removeValue(forKey: node) ?? .still
        let effects = path.step(frame)
        if path != .still {
            now[node] = path
        }
        return (path, effects)
    }
}
