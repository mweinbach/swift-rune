// Port of upstream `crates/rune-text/src/icon/{view_box.rs, stroke_scale.rs, dash.rs, clip.rs}`:
// - Non-square / non-zero-origin SVG `viewBox` resolution with `preserveAspectRatio="xMidYMid meet"` (#2350 / be1f363fb)
// - Per-element SVG stroke scaling `El.iconStrokeScale` + `SVGStrokeScale.quantize` / `scaleSVGStrokes` (#2916 / d9b9d6303)
// - Monochrome SVG `stroke-dasharray`, `stroke-dashoffset`, `pathLength` + SMIL dash interpolation (#2538 / 690693693)
// - Monochrome SVG `<clipPath>` & `clip-path="url(#...)"` mask rasterization (#2762 / b8b5857b0)

import Foundation
#if os(Android)
import Android
#endif

// MARK: - 1. SVG ViewBox Resolution & `xMidYMid meet` Mapping (`icon/view_box.rs`)

public enum SVGViewBox: Sendable {
    public static let maxViewDim: Float = 16_384.0
    public static let maxRootAttrs: Int = 64

    public struct Rect: Sendable, Equatable, Hashable {
        public var minX: Float
        public var minY: Float
        public var width: Float
        public var height: Float

        public init(minX: Float = 0, minY: Float = 0, width: Float, height: Float) {
            self.minX = minX
            self.minY = minY
            self.width = width
            self.height = height
        }

        public var array: [Float] { [minX, minY, width, height] }
    }

    internal struct RootAttr {
        var name: String
        var value: String
        var rawSlice: String
    }

    internal struct RootSVG {
        var tagStart: String.Index
        var tagEnd: String.Index
        var selfClosing: Bool
        var attrs: [RootAttr]
    }

    /// Resolves an icon's `[minX, minY, width, height]` viewBox: if `body` is a single root
    /// `<svg ...>` carrying a `viewBox` attribute, that attribute is authoritative (an invalid or
    /// zero-sized `viewBox` disables rendering and returns `nil`); otherwise falls back to the square
    /// `[0, 0, view, view]` box from `SVGIcon.viewBox`.
    public static func resolve(body: String?, view: Float) -> Rect? {
        if let body, let root = parseRootSVG(body),
           let attr = root.attrs.first(where: { $0.name == "viewBox" }) {
            return parseViewBoxAttr(attr.value)
        }
        if view.isFinite && view > 0 && view <= maxViewDim {
            return Rect(minX: 0, minY: 0, width: view, height: view)
        }
        return nil
    }

    /// Maps `viewBox` into a square `size × size` device-pixel box following SVG's default
    /// `preserveAspectRatio="xMidYMid meet"`.
    internal static func transform(_ vb: Rect, size: Float) -> GTransform {
        let s: Float
        let ox: Float
        let oy: Float
        if vb.width == vb.height {
            s = size / vb.width
            ox = 0
            oy = 0
        } else if vb.width > vb.height {
            s = size / vb.width
            ox = 0
            oy = (size - vb.height * s) * 0.5
        } else {
            s = size / vb.height
            ox = (size - vb.width * s) * 0.5
            oy = 0
        }
        let tx = vb.minX == 0 ? ox : ox - vb.minX * s
        let ty = vb.minY == 0 ? oy : oy - vb.minY * s
        if tx == 0 && ty == 0 {
            return GTransform.scale(s, s)
        }
        return GTransform(xx: s, xy: 0, yx: 0, yy: s, tx: tx, ty: ty)
    }

    /// Public 2D affine coefficients `(scale, tx, ty)` for `preserveAspectRatio="xMidYMid meet"`.
    public static func meetTransform(_ vb: Rect, size: Float) -> (scale: Float, tx: Float, ty: Float) {
        let t = transform(vb, size: size)
        return (t.xx, t.tx, t.ty)
    }

    /// Rewrites or wraps `body` into a complete `px × px` square SVG document carrying the resolved
    /// `viewBox` so colour icons apply the exact same `xMidYMid meet` fitting as monochrome icons.
    public static func svgDocument(body: String, viewBox vb: Rect, px: UInt32) -> String {
        if let root = parseRootSVG(body) {
            var out = String(body[..<root.tagStart])
            out += "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(px)\" height=\"\(px)\" viewBox=\"\(vb.minX) \(vb.minY) \(vb.width) \(vb.height)\""
            let skip: Set<String> = ["xmlns", "xmlns:xlink", "width", "height", "x", "y", "viewBox", "preserveAspectRatio"]
            for a in root.attrs where !skip.contains(a.name) {
                out.append(" ")
                out.append(a.rawSlice)
            }
            out.append(root.selfClosing ? "/>" : ">")
            out.append(contentsOf: body[root.tagEnd...])
            return out
        }
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"\(px)\" height=\"\(px)\" viewBox=\"\(vb.minX) \(vb.minY) \(vb.width) \(vb.height)\">\(body)</svg>"
    }

    /// Parses an SVG `viewBox` attribute: four finite numbers `min-x min-y width height` separated by
    /// whitespace and/or at most one comma between adjacent numbers, with positive `width`/`height` <= `maxViewDim`.
    public static func parseViewBoxAttr(_ raw: String) -> Rect? {
        let bytes = Array(raw.utf8)
        var i = 0
        var nums: [Float] = []
        nums.reserveCapacity(4)

        func skipWS() {
            while i < bytes.count && isXMLWS(bytes[i]) { i += 1 }
        }

        for slot in 0..<4 {
            skipWS()
            if slot > 0 && i < bytes.count && bytes[i] == UInt8(ascii: ",") {
                i += 1
                skipWS()
            }
            let start = i
            if i < bytes.count && (bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-")) {
                i += 1
            }
            var hasDigits = false
            while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
                hasDigits = true
                i += 1
            }
            if i < bytes.count && bytes[i] == UInt8(ascii: ".") {
                i += 1
                while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 {
                    hasDigits = true
                    i += 1
                }
            }
            guard hasDigits else { return nil }
            if i < bytes.count && (bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E")) {
                var j = i + 1
                if j < bytes.count && (bytes[j] == UInt8(ascii: "+") || bytes[j] == UInt8(ascii: "-")) {
                    j += 1
                }
                let expStart = j
                while j < bytes.count && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
                guard j > expStart else { return nil }
                i = j
            }
            let token = String(decoding: bytes[start..<i], as: UTF8.self)
            guard let v = Float(token), v.isFinite else { return nil }
            nums.append(v)
        }
        skipWS()
        guard i == bytes.count else { return nil }
        let w = nums[2], h = nums[3]
        guard w > 0, h > 0, w <= maxViewDim, h <= maxViewDim else { return nil }
        return Rect(minX: nums[0], minY: nums[1], width: w, height: h)
    }

    internal static func parseRootSVG(_ body: String) -> RootSVG? {
        var idx = body.startIndex
        func skipLeadingNoise() {
            while idx < body.endIndex {
                while idx < body.endIndex && body[idx].isWhitespace { idx = body.index(after: idx) }
                if body[idx...].hasPrefix("<!--") {
                    if let r = body[idx...].range(of: "-->") { idx = r.upperBound; continue }
                    return
                }
                if body[idx...].hasPrefix("<?") {
                    if let r = body[idx...].range(of: "?>") { idx = r.upperBound; continue }
                    return
                }
                if body[idx...].hasPrefix("<!") {
                    if let r = body[idx...].firstIndex(of: ">") { idx = body.index(after: r); continue }
                    return
                }
                break
            }
        }
        skipLeadingNoise()
        guard body[idx...].hasPrefix("<svg") else { return nil }
        let tagStart = idx
        let afterName = body.index(idx, offsetBy: 4)
        if afterName < body.endIndex {
            let next = body[afterName]
            guard next.isWhitespace || next == ">" || next == "/" else { return nil }
        }
        var cur = afterName
        var attrs: [RootAttr] = []
        var selfClosing = false
        while cur < body.endIndex {
            while cur < body.endIndex && body[cur].isWhitespace { cur = body.index(after: cur) }
            guard cur < body.endIndex else { return nil }
            if body[cur] == ">" {
                let tagEnd = body.index(after: cur)
                return RootSVG(tagStart: tagStart, tagEnd: tagEnd, selfClosing: false, attrs: attrs)
            }
            if body[cur...].hasPrefix("/>") {
                selfClosing = true
                let tagEnd = body.index(cur, offsetBy: 2)
                return RootSVG(tagStart: tagStart, tagEnd: tagEnd, selfClosing: selfClosing, attrs: attrs)
            }
            guard attrs.count < maxRootAttrs else { return nil }
            let attrStart = cur
            while cur < body.endIndex && !body[cur].isWhitespace && body[cur] != "=" && body[cur] != ">" && body[cur] != "/" {
                cur = body.index(after: cur)
            }
            let name = String(body[attrStart..<cur])
            guard !name.isEmpty else { return nil }
            while cur < body.endIndex && body[cur].isWhitespace { cur = body.index(after: cur) }
            guard cur < body.endIndex, body[cur] == "=" else { return nil }
            cur = body.index(after: cur)
            while cur < body.endIndex && body[cur].isWhitespace { cur = body.index(after: cur) }
            guard cur < body.endIndex, body[cur] == "\"" || body[cur] == "'" else { return nil }
            let quote = body[cur]
            cur = body.index(after: cur)
            let valStart = cur
            while cur < body.endIndex && body[cur] != quote { cur = body.index(after: cur) }
            guard cur < body.endIndex else { return nil }
            let value = String(body[valStart..<cur])
            cur = body.index(after: cur)
            attrs.append(RootAttr(name: name, value: value, rawSlice: String(body[attrStart..<cur])))
        }
        return nil
    }

    private static func isXMLWS(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D
    }
}

// MARK: - 2. Per-Element SVG Stroke Scaling (`icon/stroke_scale.rs`)

public enum SVGStrokeScale: Sendable {
    public static let denom: Float = 256.0
    public static let defaultQ: UInt16 = 256
    public static let maxScale: Float = 64.0
    public static let maxQ: UInt16 = UInt16(maxScale * denom)

    /// Quantizes `scale` onto a 1/256 grid clamped to `[1/256, 64.0]`. Non-finite or non-positive
    /// values fall back to `(256, 1.0)` (`stroke_scale::quantize`, upstream #2916).
    public static func quantize(_ scale: Float) -> (q: UInt16, scale: Float) {
        guard scale.isFinite, scale > 0, scale != 1.0 else {
            return (defaultQ, 1.0)
        }
        let clamped = min(scale, maxScale)
        let raw = (clamped * denom).rounded()
        let q = UInt16(min(max(raw, 1.0), Float(maxQ)))
        if q == defaultQ {
            return (defaultQ, 1.0)
        }
        return (q, Float(q) / denom)
    }

    /// Multiplies a single SVG/CSS `stroke-width` length value by `scale`, preserving unit suffixes
    /// (`px`, `pt`, `em`, `%`, ...). Returns `nil` for `inherit`, `unset`, `0`, or invalid values.
    public static func scaleLengthValue(_ raw: String, scale: Float) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let lower = s.lowercased()
        if lower == "inherit" || lower == "unset" { return nil }
        if lower == "initial" { return formatDouble(Double(scale)) }

        let bytes = Array(s.utf8)
        var i = 0
        if i < bytes.count && (bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-")) { i += 1 }
        let intStart = i
        while i < bytes.count && bytes[i] >= 48 && bytes[i] <= 57 { i += 1 }
        let hasInt = i > intStart
        var hasFrac = false
        if i < bytes.count && bytes[i] == UInt8(ascii: ".") {
            let fracStart = i + 1
            var j = fracStart
            while j < bytes.count && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
            if j > fracStart { hasFrac = true; i = j } else if hasInt { i += 1 }
        }
        guard hasInt || hasFrac else { return nil }
        if i < bytes.count && (bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E")) {
            var j = i + 1
            if j < bytes.count && (bytes[j] == UInt8(ascii: "+") || bytes[j] == UInt8(ascii: "-")) { j += 1 }
            let expStart = j
            while j < bytes.count && bytes[j] >= 48 && bytes[j] <= 57 { j += 1 }
            if j > expStart { i = j }
        }
        let numStr = String(decoding: bytes[0..<i], as: UTF8.self)
        let unit = String(decoding: bytes[i..<bytes.count], as: UTF8.self)
        if !unit.isEmpty && unit != "%" && !unit.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }) {
            return nil
        }
        guard let val = Double(numStr), val.isFinite, val > 0 else { return nil }
        let scaled = val * Double(scale)
        guard scaled.isFinite, scaled > 0 else { return nil }
        return formatDouble(scaled) + unit
    }

    /// Rewrites an SVG document so stroked elements have their `stroke-width` multiplied by `scale`,
    /// preserving elements with `vector-effect="non-scaling-stroke"` (`stroke_scale::scale_svg_strokes`).
    public static func scaleSVGStrokes(_ doc: String, scale: Float) -> String {
        let (_, qScale) = quantize(scale)
        guard qScale != 1.0 else { return doc }

        var out = ""
        out.reserveCapacity(doc.utf8.count + 64)
        var i = doc.startIndex
        while i < doc.endIndex {
            guard let lt = doc[i...].firstIndex(of: "<") else {
                out.append(contentsOf: doc[i...])
                break
            }
            out.append(contentsOf: doc[i..<lt])
            i = lt
            let rem = doc[i...]
            if rem.hasPrefix("<!--") {
                if let end = rem.range(of: "-->")?.upperBound {
                    out.append(contentsOf: doc[i..<end]); i = end; continue
                }
                out.append(contentsOf: rem); break
            }
            if rem.hasPrefix("</") || rem.hasPrefix("<?") || rem.hasPrefix("<!") {
                if let gt = rem.firstIndex(of: ">") {
                    let next = doc.index(after: gt)
                    out.append(contentsOf: doc[i..<next]); i = next; continue
                }
                out.append(contentsOf: rem); break
            }
            guard let gt = findTagEnd(in: doc, from: i) else {
                out.append("<"); i = doc.index(after: i); continue
            }
            let tagEnd = doc.index(after: gt)
            let tagSlice = String(doc[i..<tagEnd])
            out.append(rewriteTagStrokeWidth(tagSlice, scale: qScale))
            i = tagEnd
        }
        return out
    }

    private static func findTagEnd(in s: String, from start: String.Index) -> String.Index? {
        var cur = s.index(after: start)
        var quote: Character? = nil
        while cur < s.endIndex {
            let c = s[cur]
            if let q = quote {
                if c == q { quote = nil }
            } else if c == "\"" || c == "'" {
                quote = c
            } else if c == ">" {
                return cur
            }
            cur = s.index(after: cur)
        }
        return nil
    }

    private static func rewriteTagStrokeWidth(_ tag: String, scale: Float) -> String {
        let lower = tag.lowercased()
        if lower.contains("non-scaling-stroke") { return tag }
        var result = tag
        // Rewrite presentation attribute `stroke-width="..."` or `stroke-width='...'`.
        result = rewriteAttr(in: result, name: "stroke-width", scale: scale)
        // Rewrite inline `style="..."` `stroke-width:` declarations.
        result = rewriteInlineStyle(in: result, scale: scale)
        return result
    }

    private static func rewriteAttr(in tag: String, name: String, scale: Float) -> String {
        guard let range = tag.range(of: name) else { return tag }
        var cur = range.upperBound
        while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
        guard cur < tag.endIndex, tag[cur] == "=" else { return tag }
        cur = tag.index(after: cur)
        while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
        guard cur < tag.endIndex, tag[cur] == "\"" || tag[cur] == "'" else { return tag }
        let quote = tag[cur]
        let valStart = tag.index(after: cur)
        guard let valEnd = tag[valStart...].firstIndex(of: quote) else { return tag }
        let rawVal = String(tag[valStart..<valEnd])
        guard let scaled = scaleLengthValue(rawVal, scale: scale) else { return tag }
        var copy = tag
        copy.replaceSubrange(valStart..<valEnd, with: scaled)
        return copy
    }

    private static func rewriteInlineStyle(in tag: String, scale: Float) -> String {
        guard let range = tag.range(of: "style") else { return tag }
        var cur = range.upperBound
        while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
        guard cur < tag.endIndex, tag[cur] == "=" else { return tag }
        cur = tag.index(after: cur)
        while cur < tag.endIndex && tag[cur].isWhitespace { cur = tag.index(after: cur) }
        guard cur < tag.endIndex, tag[cur] == "\"" || tag[cur] == "'" else { return tag }
        let quote = tag[cur]
        let valStart = tag.index(after: cur)
        guard let valEnd = tag[valStart...].firstIndex(of: quote) else { return tag }
        let styleBody = String(tag[valStart..<valEnd])
        var changed = false
        let rewritten = styleBody.split(separator: ";", omittingEmptySubsequences: false).map { decl -> String in
            let s = String(decl)
            guard let colon = s.firstIndex(of: ":") else { return s }
            let prop = stripCSSComments(String(s[..<colon])).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard prop == "stroke-width" else { return s }
            let rhs = String(s[s.index(after: colon)...])
            let (core, imp) = splitCSSImportant(rhs)
            let cleaned = stripCSSComments(core)
            guard let scaled = scaleLengthValue(cleaned, scale: scale) else { return s }
            changed = true
            let suffix = imp.isEmpty ? "" : " " + imp
            return "\(s[..<colon]):\(scaled)\(suffix)"
        }.joined(separator: ";")
        guard changed else { return tag }
        var copy = tag
        copy.replaceSubrange(valStart..<valEnd, with: rewritten)
        return copy
    }

    private static func stripCSSComments(_ s: String) -> String {
        var out = ""
        var i = s.startIndex
        while i < s.endIndex {
            if s[i...].hasPrefix("/*") {
                if let end = s[i...].range(of: "*/")?.upperBound { i = end; continue }
                break
            }
            out.append(s[i])
            i = s.index(after: i)
        }
        return out
    }

    private static func splitCSSImportant(_ val: String) -> (String, String) {
        let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bang = trimmed.lastIndex(of: "!") {
            let after = trimmed[trimmed.index(after: bang)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if after.lowercased() == "important" {
                return (String(trimmed[..<bang]).trimmingCharacters(in: .whitespacesAndNewlines), String(trimmed[bang...]))
            }
        }
        return (trimmed, "")
    }

    private static func formatDouble(_ v: Double) -> String {
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        if s.isEmpty || s == "-0" { return "0" }
        return s
    }
}

public extension El {
    /// Quantized stroke scale resolved from Wave 1A `El.iconStrokeScale(_:)` (`1.0` when unset).
    var iconStrokeScaleValue: Float {
        SVGStrokeScale.quantize(_cold?.iconStrokeScale ?? 1.0).scale
    }
}

// MARK: - 3. SVG Stroke Dashing (`icon/dash.rs`)

public enum SVGStrokeDash: Sendable {
    public static let maxDashArray = 32
    public static let maxDashVal: Float = 65_536.0
    public static let maxDashSegments = 2048

    /// Normalized SVG `stroke-dasharray`: empty means `none`, otherwise even count `2...32`.
    public struct DashArray: Sendable, Equatable, Hashable {
        public var values: [Float]

        public static let none = DashArray(values: [])

        public var isNone: Bool { values.isEmpty }

        public init(values: [Float]) {
            self.values = values
        }
    }

    /// Resolved stroke dashing parameters.
    public struct Spec: Sendable, Equatable {
        public var array: DashArray
        public var offset: Float
        public var pathLength: Float?

        public init(array: DashArray = .none, offset: Float = 0, pathLength: Float? = nil) {
            self.array = array
            self.offset = offset
            self.pathLength = pathLength
        }
    }

    /// Normalized SVG viewport diagonal `sqrt(w^2 + h^2) / sqrt(2)` for resolving `%` lengths.
    public static func viewBoxDiagonal(_ vb: SVGViewBox.Rect) -> Float {
        Float(hypot(Double(vb.width), Double(vb.height)) * (1.0 / Double(2.0).squareRoot()))
    }

    /// Parses an SVG `pathLength` attribute (non-negative finite `<number>`).
    public static func parsePathLength(_ raw: String) -> Float? {
        guard let v = Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              v.isFinite, v >= 0 else { return nil }
        return min(v, maxDashVal)
    }

    /// Parses a single SVG dash length or offset (supporting `%` against `diagonal`).
    public static func parseLength(_ raw: String, diagonal: Float, allowNegative: Bool) -> Float? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let resolved: Float
        if s.hasSuffix("%") {
            guard let pct = Float(s.dropLast().trimmingCharacters(in: .whitespaces)), pct.isFinite else { return nil }
            resolved = pct * 0.01 * diagonal
        } else {
            let trimmed = s.hasSuffix("px") ? String(s.dropLast(2)) : s
            guard let v = Float(trimmed.trimmingCharacters(in: .whitespaces)), v.isFinite else { return nil }
            resolved = v
        }
        guard resolved.isFinite else { return nil }
        if !allowNegative && resolved < 0 { return nil }
        return min(max(resolved, -maxDashVal), maxDashVal)
    }

    /// Parses `stroke-dasharray`, repeating odd-length lists to even length and capping at 32 entries.
    public static func parseDashArray(_ raw: String, diagonal: Float) -> DashArray? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "none" {
            return DashArray.none
        }
        let tokens = trimmed
            .replacingOccurrences(of: ",", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
        guard !tokens.isEmpty else { return DashArray.none }
        var vals: [Float] = []
        for tok in tokens {
            guard let v = parseLength(String(tok), diagonal: diagonal, allowNegative: false) else {
                return nil
            }
            vals.append(v)
            if vals.count > maxDashArray { return nil }
        }
        if vals.count % 2 == 1 {
            guard vals.count * 2 <= maxDashArray else { return nil }
            vals.append(contentsOf: vals)
        }
        return DashArray(values: vals)
    }

    /// Parses `stroke-dashoffset`.
    public static func parseDashOffset(_ raw: String, diagonal: Float) -> Float? {
        parseLength(raw, diagonal: diagonal, allowNegative: true)
    }

    /// Interpolates two dash arrays for SMIL animation (`dash.rs`): repeats mismatched even lists to
    /// their LCM (within `maxDashArray`), falling back to a discrete midpoint step otherwise.
    public static func interpolate(_ a: DashArray, _ b: DashArray, t: Float) -> DashArray {
        let clampedT = min(max(t, 0), 1)
        if a.isNone || b.isNone {
            return clampedT < 0.5 ? a : b
        }
        let la = a.values.count
        let lb = b.values.count
        let lcmLen = lcm(la, lb)
        guard lcmLen <= maxDashArray else {
            return clampedT < 0.5 ? a : b
        }
        var out: [Float] = []
        out.reserveCapacity(lcmLen)
        for i in 0..<lcmLen {
            let va = a.values[i % la]
            let vb = b.values[i % lb]
            out.append(max(0, va + (vb - va) * clampedT))
        }
        return DashArray(values: out)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a), y = abs(b)
        while y != 0 { let r = x % y; x = y; y = r }
        return max(1, x)
    }

    private static func lcm(_ a: Int, _ b: Int) -> Int {
        (a / gcd(a, b)) * b
    }

    internal enum Outcome {
        case solid
        case empty
        case dashed([GEl])
    }

    /// Measures flattened path arc length for `pathLength` scaling (`dash::measure_path_length`).
    internal static func measurePathLength(_ els: [GEl], resScale: Float = 1.0) -> Double {
        let poly = flattenContours(els, tolerance: 0.5 / max(resScale, 0.0625))
        var total = 0.0
        for contour in poly {
            guard contour.count >= 2 else { continue }
            for i in 1..<contour.count {
                total += Double(hypot(contour[i].x - contour[i - 1].x, contour[i].y - contour[i - 1].y))
            }
        }
        return total
    }

    /// Applies SVG `stroke-dasharray`, `stroke-dashoffset`, and `pathLength` to `[GEl]` (`dash.rs`).
    internal static func dashPath(
        _ els: [GEl],
        spec: Spec,
        cap: GLineCap,
        resScale: Float = 1.0
    ) -> Outcome {
        guard !spec.array.isNone else { return .solid }
        let rawVals = spec.array.values
        let rawSum = rawVals.reduce(0.0) { $0 + Double($1) }
        guard rawSum > 0 else { return .solid }

        let tol = 0.5 / max(resScale, 0.0625)
        let contours = flattenContours(els, tolerance: tol)
        var totalLen = 0.0
        for contour in contours where contour.count >= 2 {
            for i in 1..<contour.count {
                totalLen += Double(hypot(contour[i].x - contour[i - 1].x, contour[i].y - contour[i - 1].y))
            }
        }
        guard totalLen > 0 else { return .empty }

        let factor: Double
        if let pl = spec.pathLength {
            if pl == 0 {
                // Zero pathLength with non-zero dash array draws solid per Chromium/SVG2.
                return .solid
            }
            factor = totalLen / Double(pl)
        } else {
            factor = 1.0
        }

        let scaled = rawVals.map { Float(Double($0) * factor) }
        let intervalLen = scaled.reduce(0.0) { $0 + Double($1) }
        guard intervalLen > 0 else { return .solid }

        let estSegments = (totalLen / intervalLen) * Double(scaled.count / 2)
        if !estSegments.isFinite || estSegments > Double(maxDashSegments) {
            let allOnZero = stride(from: 0, to: scaled.count, by: 2).allSatisfy { scaled[$0] == 0 }
            return (allOnZero && cap == .butt) ? .empty : .solid
        }

        var phase = (Double(spec.offset) * factor).truncatingRemainder(dividingBy: intervalLen)
        if phase < 0 { phase += intervalLen }

        // Find starting interval index & remaining length in that interval.
        var startIdx = 0
        var remPhase = phase
        while startIdx < scaled.count && remPhase >= Double(scaled[startIdx]) {
            remPhase -= Double(scaled[startIdx])
            startIdx = (startIdx + 1) % scaled.count
        }
        let startRemain = max(0.0, Double(scaled[startIdx]) - remPhase)

        var result: [GEl] = []
        for contour in contours where contour.count >= 2 {
            var idx = startIdx
            var remain = startRemain
            var drawing = (idx % 2 == 0)
            var currentSubpathOpen = false

            for sIdx in 1..<contour.count {
                var p0 = contour[sIdx - 1]
                let p1 = contour[sIdx]
                var segLen = Double(hypot(p1.x - p0.x, p1.y - p0.y))
                if segLen <= 1e-7 { continue }
                let ux = Double(p1.x - p0.x) / segLen
                let uy = Double(p1.y - p0.y) / segLen

                while segLen > 1e-7 {
                    if remain <= 1e-7 {
                        idx = (idx + 1) % scaled.count
                        remain = Double(scaled[idx])
                        let nextDrawing = (idx % 2 == 0)
                        if nextDrawing && remain == 0 && cap != .butt {
                            // Zero-length on-dash with round/square cap draws a dot.
                            result.append(.move(p0))
                            result.append(.line(p0))
                        }
                        drawing = nextDrawing
                        currentSubpathOpen = false
                        continue
                    }
                    let step = min(segLen, remain)
                    let nextPt = GPoint(
                        x: Float(Double(p0.x) + ux * step),
                        y: Float(Double(p0.y) + uy * step)
                    )
                    if drawing {
                        if !currentSubpathOpen {
                            result.append(.move(p0))
                            currentSubpathOpen = true
                        }
                        result.append(.line(nextPt))
                    } else {
                        currentSubpathOpen = false
                    }
                    p0 = nextPt
                    segLen -= step
                    remain -= step
                }
            }
        }
        return result.isEmpty ? .empty : .dashed(result)
    }

    private static func flattenContours(_ els: [GEl], tolerance: Float) -> [[GPoint]] {
        var contours: [[GPoint]] = []
        var cur: [GPoint] = []
        var first = GPoint(x: 0, y: 0)
        var prev = GPoint(x: 0, y: 0)

        func flush() {
            if cur.count >= 2 { contours.append(cur) }
            cur.removeAll(keepingCapacity: true)
        }

        for el in els {
            switch el {
            case .move(let p):
                flush()
                first = p; prev = p
                cur.append(p)
            case .line(let p):
                if cur.isEmpty { cur.append(prev) }
                cur.append(p)
                prev = p
            case .quad(let c, let p):
                if cur.isEmpty { cur.append(prev) }
                flattenQuad(p0: prev, p1: c, p2: p, tol: tolerance, depth: 0, into: &cur)
                prev = p
            case .cubic(let c1, let c2, let p):
                if cur.isEmpty { cur.append(prev) }
                flattenCubic(p0: prev, p1: c1, p2: c2, p3: p, tol: tolerance, depth: 0, into: &cur)
                prev = p
            case .conic(let c, let p, _):
                if cur.isEmpty { cur.append(prev) }
                flattenQuad(p0: prev, p1: c, p2: p, tol: tolerance, depth: 0, into: &cur)
                prev = p
            case .close:
                if !cur.isEmpty {
                    if prev != first { cur.append(first) }
                    flush()
                    prev = first
                }
            }
        }
        flush()
        return contours
    }

    private static func flattenQuad(p0: GPoint, p1: GPoint, p2: GPoint, tol: Float, depth: Int, into out: inout [GPoint]) {
        let dx = p1.x * 0.5 - (p0.x + p2.x) * 0.25
        let dy = p1.y * 0.5 - (p0.y + p2.y) * 0.25
        if depth < 8 && max(abs(dx), abs(dy)) > tol {
            let m01 = GPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
            let m12 = GPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            let mid = GPoint(x: (m01.x + m12.x) * 0.5, y: (m01.y + m12.y) * 0.5)
            flattenQuad(p0: p0, p1: m01, p2: mid, tol: tol, depth: depth + 1, into: &out)
            flattenQuad(p0: mid, p1: m12, p2: p2, tol: tol, depth: depth + 1, into: &out)
        } else {
            out.append(p2)
        }
    }

    private static func flattenCubic(p0: GPoint, p1: GPoint, p2: GPoint, p3: GPoint, tol: Float, depth: Int, into out: inout [GPoint]) {
        let d1x = abs((p0.x + (p3.x - p0.x) / 3.0) - p1.x)
        let d1y = abs((p0.y + (p3.y - p0.y) / 3.0) - p1.y)
        let d2x = abs((p0.x + (p3.x - p0.x) * (2.0 / 3.0)) - p2.x)
        let d2y = abs((p0.y + (p3.y - p0.y) * (2.0 / 3.0)) - p2.y)
        if depth < 8 && max(max(d1x, d1y), max(d2x, d2y)) > tol {
            let m01 = GPoint(x: (p0.x + p1.x) * 0.5, y: (p0.y + p1.y) * 0.5)
            let m12 = GPoint(x: (p1.x + p2.x) * 0.5, y: (p1.y + p2.y) * 0.5)
            let m23 = GPoint(x: (p2.x + p3.x) * 0.5, y: (p2.y + p3.y) * 0.5)
            let m012 = GPoint(x: (m01.x + m12.x) * 0.5, y: (m01.y + m12.y) * 0.5)
            let m123 = GPoint(x: (m12.x + m23.x) * 0.5, y: (m12.y + m23.y) * 0.5)
            let mid = GPoint(x: (m012.x + m123.x) * 0.5, y: (m012.y + m123.y) * 0.5)
            flattenCubic(p0: p0, p1: m01, p2: m012, p3: mid, tol: tol, depth: depth + 1, into: &out)
            flattenCubic(p0: mid, p1: m123, p2: m23, p3: p3, tol: tol, depth: depth + 1, into: &out)
        } else {
            out.append(p3)
        }
    }
}

// MARK: - 4. SVG `<clipPath>` & `clip-path="url(#...)"` (`icon/clip.rs`)

public enum SVGClipPath: Sendable {
    public static let maxClipPaths = 64
    public static let maxClipShapes = 64
    public static let maxClipDepth = 8
    public static let maxScanElements = 1024
    public static let maxLayers = 16

    public enum Units: Sendable, Equatable {
        case userSpaceOnUse
        case objectBoundingBox
    }

    public struct BBox: Sendable, Equatable {
        public var minX: Float
        public var minY: Float
        public var maxX: Float
        public var maxY: Float

        public static let empty = BBox(
            minX: .infinity,
            minY: .infinity,
            maxX: -.infinity,
            maxY: -.infinity
        )

        public init(minX: Float, minY: Float, maxX: Float, maxY: Float) {
            self.minX = minX
            self.minY = minY
            self.maxX = maxX
            self.maxY = maxY
        }

        public var isNonEmpty: Bool {
            minX.isFinite && minY.isFinite && maxX.isFinite && maxY.isFinite && maxX > minX && maxY > minY
        }

        public mutating func include(x: Float, y: Float) {
            guard x.isFinite, y.isFinite else { return }
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }

        public mutating func formUnion(_ other: BBox) {
            guard other.minX <= other.maxX && other.minY <= other.maxY else { return }
            minX = min(minX, other.minX)
            minY = min(minY, other.minY)
            maxX = max(maxX, other.maxX)
            maxY = max(maxY, other.maxY)
        }

        internal func toTransform() -> GTransform? {
            guard isNonEmpty else { return nil }
            return GTransform(xx: maxX - minX, xy: 0, yx: 0, yy: maxY - minY, tx: minX, ty: minY)
        }
    }

    internal struct ClipShape {
        var tag: String
        var transform: GTransform?
        var evenOdd: Bool
        var clipPathID: String?
    }

    internal struct ClipDef {
        var units: Units
        var transform: GTransform?
        var clipPathID: String?
        var shapes: [ClipShape]
    }

    internal struct ClipDefs {
        var defs: [String: ClipDef] = [:]
        var isEmpty: Bool { defs.isEmpty }
    }

    /// Parses `clip-path="url(#id)"` (single/double/unquoted), returning `id` or `nil`.
    public static func parseClipURL(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.lowercased().hasPrefix("url("), s.hasSuffix(")") else { return nil }
        var inner = String(s.dropFirst(4).dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        if (inner.hasPrefix("\"") && inner.hasSuffix("\"")) || (inner.hasPrefix("'") && inner.hasSuffix("'")) {
            guard inner.count >= 2 else { return nil }
            inner = String(inner.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard inner.hasPrefix("#") else { return nil }
        let id = String(inner.dropFirst())
        return id.isEmpty ? nil : id
    }

    /// Collects all `<clipPath id="...">` definitions anywhere in `body`.
    internal static func collectDefs(from body: String) -> ClipDefs {
        var result = ClipDefs()
        guard body.contains("clipPath") else { return result }

        var activeID: String? = nil
        var activeDef: ClipDef? = nil
        var skipDepth = 0
        var scanned = 0

        for rawChunk in body.split(separator: ">") {
            scanned += 1
            if scanned > maxScanElements { break }
            let trimmed = rawChunk.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("<!"), !trimmed.hasPrefix("<?") else { continue }

            if trimmed.hasPrefix("</") {
                let endName = trimmed.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
                if endName == "clipPath" {
                    if let id = activeID, let def = activeDef {
                        if result.defs[id] == nil && result.defs.count < maxClipPaths {
                            result.defs[id] = def
                        }
                    }
                    activeID = nil
                    activeDef = nil
                    skipDepth = 0
                } else if activeID != nil && skipDepth > 0 {
                    skipDepth -= 1
                }
                continue
            }

            let isSelfClosing = trimmed.hasSuffix("/")
            let bodyTag = trimmed.hasPrefix("<") ? trimmed.dropFirst() : trimmed[...]
            let tagName = bodyTag.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map(String.init) ?? ""

            if tagName == "clipPath" && activeID == nil {
                guard let id = extractAttr(trimmed, "id"), !id.isEmpty else { continue }
                let units: Units = (extractAttr(trimmed, "clipPathUnits") == "objectBoundingBox")
                    ? .objectBoundingBox : .userSpaceOnUse
                let tr = extractAttr(trimmed, "transform").flatMap(GaneshIcon.parseSVGTransform)
                let nested = extractAttr(trimmed, "clip-path").flatMap(parseClipURL)
                let def = ClipDef(units: units, transform: tr, clipPathID: nested, shapes: [])
                if isSelfClosing {
                    if result.defs[id] == nil && result.defs.count < maxClipPaths {
                        result.defs[id] = def
                    }
                } else {
                    activeID = id
                    activeDef = def
                }
                continue
            }

            if activeID != nil {
                if skipDepth > 0 {
                    if !isSelfClosing { skipDepth += 1 }
                    continue
                }
                let hidden = extractAttr(trimmed, "display") == "none" || extractAttr(trimmed, "visibility") == "hidden"
                if hidden {
                    if !isSelfClosing { skipDepth = 1 }
                    continue
                }
                let shapeTags: Set<String> = ["rect", "circle", "ellipse", "polygon", "polyline", "path", "line"]
                if shapeTags.contains(tagName), (activeDef?.shapes.count ?? maxClipShapes) < maxClipShapes {
                    let tr = extractAttr(trimmed, "transform").flatMap(GaneshIcon.parseSVGTransform)
                    let evenOdd = extractAttr(trimmed, "clip-rule") == "evenodd"
                    let nested = extractAttr(trimmed, "clip-path").flatMap(parseClipURL)
                    activeDef?.shapes.append(ClipShape(tag: trimmed, transform: tr, evenOdd: evenOdd, clipPathID: nested))
                } else if !isSelfClosing && tagName == "g" {
                    // <g> is not a valid direct clipPath shape child per SVG 1.1; skip its subtree.
                    skipDepth = 1
                }
            }
        }
        return result
    }

    /// Rasterizes the coverage mask for `clipPathID` onto a `px × px` buffer.
    /// Returns `nil` when the ID does not exist (treated as unclipped per SVG spec), or a zero-filled
    /// buffer when the `<clipPath>` is empty or clipped out.
    internal static func rasterizeMask(
        id: String,
        defs: ClipDefs,
        targetBBox: BBox,
        ctm: GTransform,
        px: Int,
        visiting: inout Set<String>,
        depth: Int = 0
    ) -> [UInt8]? {
        guard depth < maxClipDepth else { return [UInt8](repeating: 0, count: px * px) }
        guard let def = defs.defs[id] else { return nil }
        guard !visiting.contains(id) else { return [UInt8](repeating: 0, count: px * px) }
        visiting.insert(id)
        defer { visiting.remove(id) }

        var mask = [UInt8](repeating: 0, count: px * px)
        guard !def.shapes.isEmpty else { return mask }

        var baseCTM = ctm
        if let tr = def.transform {
            baseCTM = GTransform.then(tr, baseCTM)
        }
        if def.units == .objectBoundingBox {
            guard let bboxTr = targetBBox.toTransform() else { return mask }
            baseCTM = GTransform.then(bboxTr, baseCTM)
        }

        var tmp = [UInt8](repeating: 0, count: px * px)
        for shape in def.shapes {
            let shapeCTM = shape.transform.map { GTransform.then($0, baseCTM) } ?? baseCTM
            guard let built = GaneshIcon.resolvedShape(shape.tag) else { continue }
            for i in 0..<tmp.count { tmp[i] = 0 }
            GaneshArea.renderShape(
                built,
                ctm: shapeCTM,
                pen: nil,
                evenOdd: shape.evenOdd,
                px: px,
                out: &tmp
            )
            if let childClip = shape.clipPathID,
               let childMask = rasterizeMask(
                   id: childClip,
                   defs: defs,
                   targetBBox: GaneshIcon.shapeBBox(built),
                   ctm: shapeCTM,
                   px: px,
                   visiting: &visiting,
                   depth: depth + 1
               ) {
                intersect(&tmp, with: childMask)
            }
            // Union shapes inside the same <clipPath>.
            for i in 0..<mask.count {
                let a = UInt32(mask[i]), b = UInt32(tmp[i])
                mask[i] = UInt8(min(255, a + b - (a * b + 127) / 255))
            }
        }

        if let outerClip = def.clipPathID,
           let outerMask = rasterizeMask(
               id: outerClip,
               defs: defs,
               targetBBox: targetBBox,
               ctm: ctm,
               px: px,
               visiting: &visiting,
               depth: depth + 1
           ) {
            intersect(&mask, with: outerMask)
        }
        return mask
    }

    internal static func intersect(_ dst: inout [UInt8], with mask: [UInt8]) {
        let n = min(dst.count, mask.count)
        for i in 0..<n {
            dst[i] = UInt8((UInt32(dst[i]) * UInt32(mask[i]) + 127) / 255)
        }
    }

    internal static func extractAttr(_ tag: String, _ name: String) -> String? {
        let patterns = [" \(name)=\"", " \(name)='", "\t\(name)=\"", "\n\(name)=\""]
        for pat in patterns {
            if let r = tag.range(of: pat) {
                let quote = pat.last!
                if let end = tag[r.upperBound...].firstIndex(of: quote) {
                    return String(tag[r.upperBound..<end])
                }
            }
        }
        return nil
    }
}
