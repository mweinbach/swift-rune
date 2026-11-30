import Foundation

/// Receiver for parsed SVG 2 path data commands (`rune_core::shape::SvgPathSink`).
public protocol SvgPathSink {
    var isEmpty: Bool { get }
    mutating func moveTo(_ p: Vec2)
    mutating func lineTo(_ p: Vec2)
    mutating func quadTo(_ c: Vec2, _ p: Vec2)
    mutating func curveTo(_ c1: Vec2, _ c2: Vec2, _ p: Vec2)
    mutating func arcTo(
        from: Vec2,
        rx: Float,
        ry: Float,
        angle: Float,
        large: Bool,
        sweep: Bool,
        to: Vec2
    )
    mutating func close()
}

/// SVG 2 path data (`d`) lexer, parser, and arc-to-cubic converter (`crates/rune-core/src/shape/svg_path.rs`).
///
/// Follows the W3C SVG 2 Path Data grammar and Blink/Chromium error handling: stops at the first
/// syntax error or non-finite value while preserving every valid command parsed before it.
public enum SvgPathParser {
    private struct Lexer {
        let bytes: [UInt8]
        var i: Int = 0

        @inline(__always)
        func peek() -> UInt8? {
            i < bytes.count ? bytes[i] : nil
        }

        mutating func skipWS() {
            while let b = peek(), b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C {
                i += 1
            }
        }

        mutating func skipCommaWS() {
            skipWS()
            if peek() == 0x2C { // ','
                i += 1
                skipWS()
            }
        }

        func atNumber() -> Bool {
            guard let b = peek() else { return false }
            return (b >= 0x30 && b <= 0x39) || b == 0x2E || b == 0x2D || b == 0x2B
        }

        mutating func digits() -> Int {
            let start = i
            while let b = peek(), b >= 0x30 && b <= 0x39 {
                i += 1
            }
            return i - start
        }

        mutating func number() -> Float? {
            let start = i
            if let b = peek(), b == 0x2D || b == 0x2B {
                i += 1
            }
            var mantissa = digits()
            if peek() == 0x2E { // '.'
                i += 1
                mantissa += digits()
            }
            if mantissa == 0 {
                i = start
                return nil
            }
            if let b = peek(), b == 0x65 || b == 0x45 { // 'e' / 'E'
                let mark = i
                i += 1
                if let sb = peek(), sb == 0x2D || sb == 0x2B {
                    i += 1
                }
                if digits() == 0 {
                    i = mark
                }
            }
            let v = SvgPathParser.blinkNumber(bytes[start..<i])
            skipCommaWS()
            return v.isFinite ? v : nil
        }

        mutating func flag() -> Bool? {
            guard let b = peek() else { return nil }
            let val: Bool
            if b == 0x30 {
                val = false
            } else if b == 0x31 {
                val = true
            } else {
                return nil
            }
            i += 1
            skipCommaWS()
            return val
        }

        mutating func pair() -> Vec2? {
            guard let x = number(), let y = number() else { return nil }
            return Vec2(x, y)
        }
    }

    private enum CurveKind {
        case cubic
        case quad
    }

    @inline(__always)
    private static func add(_ a: Vec2, _ b: Vec2) -> Vec2 {
        Vec2(a.x + b.x, a.y + b.y)
    }

    @inline(__always)
    private static func reflect(about: Vec2, of: Vec2) -> Vec2 {
        Vec2(2.0 * about.x - of.x, 2.0 * about.y - of.y)
    }

    @inline(__always)
    private static func isAsciiAlpha(_ b: UInt8) -> Bool {
        (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }

    @inline(__always)
    private static func isAsciiLower(_ b: UInt8) -> Bool {
        b >= 0x61 && b <= 0x7A
    }

    @inline(__always)
    private static func toAsciiUpper(_ b: UInt8) -> UInt8 {
        isAsciiLower(b) ? (b &- 32) : b
    }

    /// Parses SVG 2 path data `d` into `out`. Returns `true` if the entire string was valid,
    /// or `false` after stopping at the first syntax error (preserving earlier commands).
    @discardableResult
    public static func parse<S: SvgPathSink>(_ d: String, into out: inout S) -> Bool {
        var p = Lexer(bytes: Array(d.utf8))
        var cur = Vec2(0, 0)
        var start = Vec2(0, 0)
        var control: (CurveKind, Vec2)? = nil
        var cmd: UInt8 = 0
        p.skipWS()
        while let c = p.peek() {
            if isAsciiAlpha(c) {
                if out.isEmpty && c != 0x4D && c != 0x6D { // 'M' / 'm'
                    return false
                }
                cmd = c
                p.i += 1
                p.skipWS()
            } else if !p.atNumber() || cmd == 0 || cmd == 0x5A || cmd == 0x7A {
                return false
            }
            let rel = isAsciiLower(cmd)
            let origin = rel ? cur : Vec2(0, 0)
            var nextControl: (CurveKind, Vec2)? = nil
            switch toAsciiUpper(cmd) {
            case 0x4D: // 'M'
                guard let pair = p.pair() else { return false }
                cur = add(pair, origin)
                start = cur
                out.moveTo(cur)
                cmd = rel ? 0x6C : 0x4C // 'l' / 'L'
            case 0x5A: // 'Z'
                out.close()
                cur = start
            case 0x4C: // 'L'
                guard let pair = p.pair() else { return false }
                cur = add(pair, origin)
                out.lineTo(cur)
            case 0x48: // 'H'
                guard let x = p.number() else { return false }
                cur.x = x + origin.x
                out.lineTo(cur)
            case 0x56: // 'V'
                guard let y = p.number() else { return false }
                cur.y = y + origin.y
                out.lineTo(cur)
            case 0x43: // 'C'
                guard let p1 = p.pair(), let p2 = p.pair(), let p3 = p.pair() else { return false }
                let c1 = add(p1, origin)
                let c2 = add(p2, origin)
                let to = add(p3, origin)
                out.curveTo(c1, c2, to)
                nextControl = (.cubic, c2)
                cur = to
            case 0x53: // 'S'
                let c1: Vec2
                if case let (.cubic, prev)? = control {
                    c1 = reflect(about: cur, of: prev)
                } else {
                    c1 = cur
                }
                guard let p2 = p.pair(), let p3 = p.pair() else { return false }
                let c2 = add(p2, origin)
                let to = add(p3, origin)
                out.curveTo(c1, c2, to)
                nextControl = (.cubic, c2)
                cur = to
            case 0x51: // 'Q'
                guard let p1 = p.pair(), let p2 = p.pair() else { return false }
                let c = add(p1, origin)
                let to = add(p2, origin)
                out.quadTo(c, to)
                nextControl = (.quad, c)
                cur = to
            case 0x54: // 'T'
                let c: Vec2
                if case let (.quad, prev)? = control {
                    c = reflect(about: cur, of: prev)
                } else {
                    c = cur
                }
                guard let p2 = p.pair() else { return false }
                let to = add(p2, origin)
                out.quadTo(c, to)
                nextControl = (.quad, c)
                cur = to
            case 0x41: // 'A'
                guard let rx = p.number(), let ry = p.number(), let angle = p.number(),
                      let large = p.flag(), let sweep = p.flag(),
                      let rawTo = p.pair() else {
                    return false
                }
                let to = add(rawTo, origin)
                if rx == 0.0 || ry == 0.0 {
                    out.lineTo(to)
                } else if to != cur {
                    out.arcTo(from: cur, rx: rx, ry: ry, angle: angle, large: large, sweep: sweep, to: to)
                }
                cur = to
            default:
                return false
            }
            control = nextControl
            p.skipCommaWS()
        }
        return true
    }

    /// Blink-compatible `GenericParseNumber` float parser matching `svg_path.rs::blink_number`.
    internal static func blinkNumber(_ slice: ArraySlice<UInt8>) -> Float {
        var idx = slice.startIndex
        let end = slice.endIndex
        var sign: Float = 1.0
        if idx < end {
            if slice[idx] == 0x2D {
                sign = -1.0
                idx += 1
            } else if slice[idx] == 0x2B {
                idx += 1
            }
        }
        var expStart = end
        for k in idx..<end {
            if slice[k] == 0x65 || slice[k] == 0x45 {
                expStart = k
                break
            }
        }
        var dotIdx = expStart
        for k in idx..<expStart {
            if slice[k] == 0x2E {
                dotIdx = k
                break
            }
        }
        var firstNonZero = dotIdx
        for k in idx..<dotIdx {
            if slice[k] != 0x30 {
                firstNonZero = k
                break
            }
        }
        var intSum: Float = 0.0
        var mul: Float = 1.0
        if firstNonZero < dotIdx {
            var k = dotIdx - 1
            while true {
                intSum += mul * Float(slice[k] &- 0x30)
                mul *= 10.0
                if k == firstNonZero { break }
                k -= 1
            }
        }
        var decSum: Float = 0.0
        var frac: Float = 1.0
        if dotIdx + 1 < expStart {
            for k in (dotIdx + 1)..<expStart {
                frac *= 0.1
                decSum += Float(slice[k] &- 0x30) * frac
            }
        }
        let number = (intSum + decSum) * sign
        guard expStart + 1 < end else { return number }
        let expStr = String(decoding: slice[(expStart + 1)..<end], as: UTF8.self)
        guard let exp = Int(expStr) else {
            return slice[expStart + 1] == 0x2D ? (0.0 * sign) : (Float.infinity * sign)
        }
        if exp == 0 || number == 0.0 {
            return number
        }
        return number * Float(pow(10.0, Double(exp)))
    }

    internal static func parseIntoPath(_ d: String) -> Path {
        var sink = PathSink()
        _ = parse(d, into: &sink)
        return sink.path
    }

    private struct PathSink: SvgPathSink {
        var path = Path()
        var subpathStart = Vec2(0, 0)
        var afterClose = false

        var isEmpty: Bool { path.subpaths.isEmpty }

        mutating func ensureOpen() {
            if afterClose {
                path = path.moveTo(subpathStart)
                afterClose = false
            }
        }

        mutating func moveTo(_ p: Vec2) {
            path = path.moveTo(p)
            subpathStart = p
            afterClose = false
        }

        mutating func lineTo(_ p: Vec2) {
            ensureOpen()
            path = path.lineTo(p)
        }

        mutating func quadTo(_ c: Vec2, _ p: Vec2) {
            ensureOpen()
            path = path.quadTo(c, p)
        }

        mutating func curveTo(_ c1: Vec2, _ c2: Vec2, _ p: Vec2) {
            ensureOpen()
            path = path.cubicTo(c1, c2, p)
        }

        mutating func arcTo(
            from: Vec2,
            rx: Float,
            ry: Float,
            angle: Float,
            large: Bool,
            sweep: Bool,
            to: Vec2
        ) {
            ensureOpen()
            SvgPathParser.arcToCubics(
                path: &path,
                from: from,
                rx: rx,
                ry: ry,
                angleDeg: angle,
                largeArc: large,
                sweep: sweep,
                to: to
            )
        }

        mutating func close() {
            path = path.close()
            afterClose = true
        }
    }

    /// W3C SVG 2 Appendix B.2.4 / B.2.5 elliptical arc to <= 90-degree cubic Bézier segments.
    private static func arcToCubics(
        path: inout Path,
        from: Vec2,
        rx rawRx: Float,
        ry rawRy: Float,
        angleDeg: Float,
        largeArc: Bool,
        sweep: Bool,
        to: Vec2
    ) {
        var rx = abs(Double(rawRx))
        var ry = abs(Double(rawRy))
        if !rx.isFinite || !ry.isFinite || rx == 0.0 || ry == 0.0 {
            path = path.lineTo(to)
            return
        }

        let phi = Double(angleDeg) * (.pi / 180.0)
        let sinPhi = sin(phi)
        let cosPhi = cos(phi)

        let dx2 = (Double(from.x) - Double(to.x)) * 0.5
        let dy2 = (Double(from.y) - Double(to.y)) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rx2 = rx * rx
        var ry2 = ry * ry
        if rx2 == 0.0 || ry2 == 0.0 {
            path = path.lineTo(to)
            return
        }
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p
        let lambda = x1p2 / rx2 + y1p2 / ry2
        if !lambda.isFinite {
            path = path.lineTo(to)
            return
        }
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
            rx2 = rx * rx
            ry2 = ry * ry
        }

        let denom = rx2 * y1p2 + ry2 * x1p2
        let prod = rx2 * ry2
        if !prod.isFinite || denom <= 0.0 || !denom.isFinite {
            path = path.lineTo(to)
            return
        }
        let num = max(prod - denom, 0.0)
        let coef = sqrt(num / denom) * (largeArc == sweep ? -1.0 : 1.0)
        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * -(ry * x1p / rx)

        let midX = (Double(from.x) + Double(to.x)) * 0.5
        let midY = (Double(from.y) + Double(to.y)) * 0.5
        let cx = cosPhi * cxp - sinPhi * cyp + midX
        let cy = sinPhi * cxp + cosPhi * cyp + midY
        let maxCoord = Double(Float.greatestFiniteMagnitude) * 0.25
        if !cx.isFinite || !cy.isFinite || rx > maxCoord || ry > maxCoord || abs(cx) > maxCoord || abs(cy) > maxCoord {
            path = path.lineTo(to)
            return
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry
        let theta1 = atan2(uy, ux)
        var dtheta = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        let tau = 2.0 * Double.pi
        if !sweep && dtheta > 0.0 {
            dtheta -= tau
        } else if sweep && dtheta < 0.0 {
            dtheta += tau
        }
        if abs(dtheta) < 1e-9 || !dtheta.isFinite {
            path = path.lineTo(to)
            return
        }

        let segs = Int(max(ceil(abs(dtheta) / (Double.pi * 0.5)), 1.0))
        let delta = dtheta / Double(segs)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        @inline(__always)
        func map(_ x: Double, _ y: Double) -> Vec2 {
            Vec2(
                Float(cx + cosPhi * rx * x - sinPhi * ry * y),
                Float(cy + sinPhi * rx * x + cosPhi * ry * y)
            )
        }

        for i in 0..<segs {
            let t0 = theta1 + Double(i) * delta
            let t1 = t0 + delta
            let s0 = sin(t0), c0 = cos(t0)
            let s1 = sin(t1), c1 = cos(t1)
            let cp1 = map(c0 - alpha * s0, s0 + alpha * c0)
            let cp2 = map(c1 + alpha * s1, s1 - alpha * c1)
            let end = (i + 1 == segs) ? to : map(c1, s1)
            if cp1.x.isFinite && cp1.y.isFinite
                && cp2.x.isFinite && cp2.y.isFinite
                && end.x.isFinite && end.y.isFinite
            {
                path = path.cubicTo(cp1, cp2, end)
            } else {
                path = path.lineTo(to)
                return
            }
        }
    }
}

/// Top-level convenience matching `rune_core::shape::parse_svg_path`.
@discardableResult
public func parseSvgPath<S: SvgPathSink>(_ d: String, into out: inout S) -> Bool {
    SvgPathParser.parse(d, into: &out)
}
