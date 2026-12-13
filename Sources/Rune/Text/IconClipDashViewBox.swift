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

    /// Rewrites an SVG document so every stroked element's effective `stroke-width` (explicit
    /// presentation attribute, inline `style="..."`, `<style>` block, or SVG's default `1`) is
    /// multiplied by `scale`, while preserving elements with `vector-effect="non-scaling-stroke"` at
    /// their unscaled (or ancestor-inherited) `stroke-width` (`stroke_scale::scale_svg_strokes`).
    public static func scaleSVGStrokes(_ doc: String, scale: Float) -> String {
        let (_, qScale) = quantize(scale)
        guard qScale != 1.0 else { return doc }

        let bytes = Array(doc.utf8)
        let n = bytes.count
        var out = ""
        out.reserveCapacity(n + 64)
        var inheritedSW: [String?] = []
        var seenRootSVG = false
        var i = 0

        func slice(_ lo: Int, _ hi: Int) -> String {
            guard lo < hi, lo >= 0, hi <= n else { return "" }
            return String(decoding: bytes[lo..<hi], as: UTF8.self)
        }

        func hasPrefix(_ pat: [UInt8], at pos: Int) -> Bool {
            guard pos + pat.count <= n else { return false }
            for k in 0..<pat.count where bytes[pos + k] != pat[k] { return false }
            return true
        }

        func findSequence(_ pat: [UInt8], from pos: Int) -> Int? {
            guard !pat.isEmpty, pos + pat.count <= n else { return nil }
            let limit = n - pat.count
            var p = pos
            while p <= limit {
                if bytes[p] == pat[0] {
                    var ok = true
                    for k in 1..<pat.count where bytes[p + k] != pat[k] {
                        ok = false; break
                    }
                    if ok { return p }
                }
                p += 1
            }
            return nil
        }

        let commentOpen = Array("<!--".utf8), commentClose = Array("-->".utf8)
        let piOpen = Array("<?".utf8), piClose = Array("?>".utf8)
        let cdataOpen = Array("<![CDATA[".utf8), cdataClose = Array("]]>".utf8)

        while i < n {
            var lt = i
            while lt < n && bytes[lt] != 0x3C { lt += 1 } // '<'
            if lt >= n {
                out.append(slice(i, n))
                break
            }
            out.append(slice(i, lt))
            i = lt

            if hasPrefix(commentOpen, at: i) {
                let end = findSequence(commentClose, from: i + 4).map { $0 + 3 } ?? n
                out.append(slice(i, end)); i = end; continue
            }
            if hasPrefix(piOpen, at: i) {
                let end = findSequence(piClose, from: i + 2).map { $0 + 2 } ?? n
                out.append(slice(i, end)); i = end; continue
            }
            if hasPrefix(cdataOpen, at: i) {
                let end = findSequence(cdataClose, from: i + 9).map { $0 + 3 } ?? n
                out.append(slice(i, end)); i = end; continue
            }
            if i + 1 < n && bytes[i + 1] == 0x21 { // "<!"
                var gt = i + 2
                while gt < n && bytes[gt] != 0x3E { gt += 1 }
                let end = gt < n ? gt + 1 : n
                out.append(slice(i, end)); i = end; continue
            }
            if i + 1 < n && bytes[i + 1] == 0x2F { // "</"
                var gt = i + 2
                while gt < n && bytes[gt] != 0x3E { gt += 1 }
                let end = gt < n ? gt + 1 : n
                _ = inheritedSW.popLast()
                out.append(slice(i, end)); i = end; continue
            }

            guard let parsed = parseOpenTag(bytes: bytes, start: i) else {
                out.append("<")
                i += 1
                continue
            }

            let isRootSVG = !seenRootSVG && parsed.tagName == "svg"
            if isRootSVG { seenRootSVG = true }

            var attrSW: String? = nil
            var styleSW: String? = nil
            var nonScaling = false
            for a in parsed.attrs {
                if a.name == "stroke-width" {
                    attrSW = a.value
                } else if a.name == "vector-effect" {
                    if a.value.trimmingCharacters(in: .whitespacesAndNewlines) == "non-scaling-stroke" {
                        nonScaling = true
                    }
                } else if a.name == "style" {
                    if let v = cssDeclValue(a.value, target: "stroke-width") {
                        styleSW = v
                    }
                    if let ve = cssDeclValue(a.value, target: "vector-effect"),
                       ve.trimmingCharacters(in: .whitespacesAndNewlines) == "non-scaling-stroke" {
                        nonScaling = true
                    }
                }
            }

            let parentRaw: String? = inheritedSW.last ?? nil
            let ownRaw = styleSW ?? attrSW
            let ownExplicit = ownRaw != nil
            let ownInheritedVal: String? = ownRaw.flatMap { v in
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                let low = t.lowercased()
                if low == "inherit" || low == "unset" { return nil }
                if low == "initial" { return "1" }
                return t
            }
            let effectiveRaw = ownInheritedVal ?? parentRaw

            let closeStart = parsed.selfClosing ? (parsed.tagEnd - 2) : (parsed.tagEnd - 1)
            var cursor = i
            for a in parsed.attrs {
                if !nonScaling && a.name == "stroke-width" {
                    if let scaled = scaleLengthValue(a.value, scale: qScale) {
                        out.append(slice(cursor, a.valStart))
                        out.append(scaled)
                        cursor = a.valEnd
                    }
                } else if !nonScaling && a.name == "style" {
                    let rewritten = scaleCSSDeclarations(a.value, scale: qScale)
                    if rewritten != a.value {
                        out.append(slice(cursor, a.valStart))
                        out.append(rewritten)
                        cursor = a.valEnd
                    }
                }
            }
            out.append(slice(cursor, closeStart))

            if nonScaling && !ownExplicit {
                out.append(" stroke-width=\"")
                out.append(parentRaw ?? "1")
                out.append("\"")
            } else if isRootSVG && !nonScaling && !ownExplicit {
                out.append(" stroke-width=\"")
                out.append(formatDouble(Double(qScale)))
                out.append("\"")
            }

            out.append(slice(closeStart, parsed.tagEnd))
            i = parsed.tagEnd

            if !parsed.selfClosing {
                if parsed.tagName.lowercased() == "style" {
                    let closePos = findStyleClose(bytes: bytes, start: i) ?? n
                    let body = slice(i, closePos)
                    out.append(scaleStyleElementBody(body, scale: qScale))
                    i = closePos
                    if i < n {
                        var gt = i
                        while gt < n && bytes[gt] != 0x3E { gt += 1 }
                        let end = gt < n ? gt + 1 : n
                        out.append(slice(i, end))
                        i = end
                    }
                } else {
                    inheritedSW.append(effectiveRaw)
                }
            }
        }
        return out
    }

    private struct TagAttr {
        var name: String
        var value: String
        var valStart: Int
        var valEnd: Int
    }

    private struct ParsedOpenTag {
        var tagEnd: Int
        var selfClosing: Bool
        var tagName: String
        var attrs: [TagAttr]
    }

    private static func isASCIIWhitespace(_ b: UInt8) -> Bool {
        b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x0C
    }

    private static func parseOpenTag(bytes: [UInt8], start: Int) -> ParsedOpenTag? {
        let n = bytes.count
        var i = start + 1
        let nameStart = i
        while i < n && !isASCIIWhitespace(bytes[i]) && bytes[i] != 0x3E && bytes[i] != 0x2F {
            i += 1
        }
        guard i > nameStart else { return nil }
        let tagName = String(decoding: bytes[nameStart..<i], as: UTF8.self)
        var attrs: [TagAttr] = []
        while true {
            while i < n && isASCIIWhitespace(bytes[i]) { i += 1 }
            guard i < n else { return nil }
            if bytes[i] == 0x3E { // '>'
                return ParsedOpenTag(tagEnd: i + 1, selfClosing: false, tagName: tagName, attrs: attrs)
            }
            if bytes[i] == 0x2F && i + 1 < n && bytes[i + 1] == 0x3E { // "/>"
                return ParsedOpenTag(tagEnd: i + 2, selfClosing: true, tagName: tagName, attrs: attrs)
            }
            let attrStart = i
            while i < n && !isASCIIWhitespace(bytes[i]) && bytes[i] != 0x3D && bytes[i] != 0x3E && bytes[i] != 0x2F {
                i += 1
            }
            if i == attrStart {
                i += 1
                continue
            }
            let name = String(decoding: bytes[attrStart..<i], as: UTF8.self)
            while i < n && isASCIIWhitespace(bytes[i]) { i += 1 }
            if i >= n || bytes[i] != 0x3D { // '='
                continue
            }
            i += 1
            while i < n && isASCIIWhitespace(bytes[i]) { i += 1 }
            guard i < n, bytes[i] == 0x22 || bytes[i] == 0x27 else { return nil } // '"' or '\''
            let quote = bytes[i]
            i += 1
            let valStart = i
            while i < n && bytes[i] != quote { i += 1 }
            guard i < n else { return nil }
            let valEnd = i
            let value = String(decoding: bytes[valStart..<valEnd], as: UTF8.self)
            i += 1
            attrs.append(TagAttr(name: name, value: value, valStart: valStart, valEnd: valEnd))
        }
    }

    private static func findStyleClose(bytes: [UInt8], start: Int) -> Int? {
        let n = bytes.count
        let styleLower: [UInt8] = Array("style".utf8)
        var i = start
        while i + 8 <= n {
            if bytes[i] == 0x3C && bytes[i + 1] == 0x2F {
                var match = true
                for k in 0..<5 {
                    let b = bytes[i + 2 + k]
                    let low = (b >= 65 && b <= 90) ? (b + 32) : b
                    if low != styleLower[k] { match = false; break }
                }
                if match {
                    var j = i + 7
                    while j < n && isASCIIWhitespace(bytes[j]) { j += 1 }
                    if j < n && bytes[j] == 0x3E { return i }
                }
            }
            i += 1
        }
        return nil
    }

    private static func scaleStyleElementBody(_ body: String, scale: Float) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<![CDATA["), trimmed.hasSuffix("]]>") {
            let innerStart = trimmed.index(trimmed.startIndex, offsetBy: 9)
            let innerEnd = trimmed.index(trimmed.endIndex, offsetBy: -3)
            return "<![CDATA[" + scaleCSSStylesheet(String(trimmed[innerStart..<innerEnd]), scale: scale) + "]]>"
        }
        return scaleCSSStylesheet(body, scale: scale)
    }

    private static func skipCSSComment(_ bytes: [UInt8], from start: Int) -> Int {
        var i = start + 2
        while i + 1 < bytes.count {
            if bytes[i] == 0x2A && bytes[i + 1] == 0x2F { return i + 2 } // "*/"
            i += 1
        }
        return bytes.count
    }

    private static func skipCSSString(_ bytes: [UInt8], from start: Int) -> Int {
        let quote = bytes[start]
        var i = start + 1
        while i < bytes.count {
            if bytes[i] == 0x5C { i = min(bytes.count, i + 2); continue } // '\\'
            if bytes[i] == quote { return i + 1 }
            i += 1
        }
        return bytes.count
    }

    private static func scaleCSSStylesheet(_ css: String, scale: Float) -> String {
        let bytes = Array(css.utf8)
        let n = bytes.count
        var out = ""
        out.reserveCapacity(n + 16)
        var i = 0
        var copied = 0

        func slice(_ lo: Int, _ hi: Int) -> String {
            guard lo < hi, lo >= 0, hi <= n else { return "" }
            return String(decoding: bytes[lo..<hi], as: UTF8.self)
        }

        while i < n {
            let b = bytes[i]
            if b == 0x2F && i + 1 < n && bytes[i + 1] == 0x2A {
                i = skipCSSComment(bytes, from: i)
            } else if b == 0x22 || b == 0x27 {
                i = skipCSSString(bytes, from: i)
            } else if b == 0x7B { // '{'
                let blockStart = i + 1
                var depth = 1
                var nested = false
                var j = blockStart
                while j < n && depth > 0 {
                    let c = bytes[j]
                    if c == 0x2F && j + 1 < n && bytes[j + 1] == 0x2A {
                        j = skipCSSComment(bytes, from: j)
                    } else if c == 0x22 || c == 0x27 {
                        j = skipCSSString(bytes, from: j)
                    } else if c == 0x7B {
                        depth += 1; nested = true; j += 1
                    } else if c == 0x7D { // '}'
                        depth -= 1
                        if depth == 0 { break }
                        j += 1
                    } else {
                        j += 1
                    }
                }
                let inner = slice(blockStart, j)
                out.append(slice(copied, blockStart))
                if nested {
                    out.append(scaleCSSStylesheet(inner, scale: scale))
                } else {
                    out.append(scaleCSSDeclarations(inner, scale: scale))
                }
                if j < n {
                    out.append("}")
                    i = j + 1
                } else {
                    i = j
                }
                copied = i
            } else {
                i += 1
            }
        }
        out.append(slice(copied, n))
        return out
    }

    private static func findCSSColon(_ declBytes: [UInt8]) -> Int? {
        var i = 0
        while i < declBytes.count {
            let b = declBytes[i]
            if b == 0x2F && i + 1 < declBytes.count && declBytes[i + 1] == 0x2A {
                i = skipCSSComment(declBytes, from: i)
            } else if b == 0x22 || b == 0x27 {
                i = skipCSSString(declBytes, from: i)
            } else if b == 0x3A { // ':'
                return i
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func scaleCSSDeclarations(_ decls: String, scale: Float) -> String {
        let bytes = Array(decls.utf8)
        let n = bytes.count
        var out = ""
        out.reserveCapacity(n + 16)
        var start = 0
        var i = 0

        while i <= n {
            let atEnd = (i == n)
            if !atEnd {
                if bytes[i] == 0x2F && i + 1 < n && bytes[i + 1] == 0x2A {
                    i = skipCSSComment(bytes, from: i); continue
                }
                if bytes[i] == 0x22 || bytes[i] == 0x27 {
                    i = skipCSSString(bytes, from: i); continue
                }
                if bytes[i] != 0x3B { // ';'
                    i += 1; continue
                }
            }
            let declBytes = Array(bytes[start..<i])
            let declStr = String(decoding: declBytes, as: UTF8.self)
            if let colon = findCSSColon(declBytes) {
                let propRaw = String(decoding: declBytes[0..<colon], as: UTF8.self)
                let prop = stripCSSComments(propRaw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if prop == "stroke-width" {
                    let valSlice = String(decoding: declBytes[(colon + 1)...], as: UTF8.self)
                    let (valCore, important) = splitCSSImportant(valSlice)
                    if let scaled = scaleLengthValue(stripCSSComments(valCore), scale: scale) {
                        out.append(String(decoding: declBytes[0...colon], as: UTF8.self))
                        var wsEnd = valSlice.startIndex
                        while wsEnd < valSlice.endIndex && valSlice[wsEnd].isWhitespace {
                            wsEnd = valSlice.index(after: wsEnd)
                        }
                        out.append(contentsOf: valSlice[..<wsEnd])
                        out.append(scaled)
                        if !important.isEmpty {
                            out.append(" ")
                            out.append(important)
                        }
                    } else {
                        out.append(declStr)
                    }
                } else {
                    out.append(declStr)
                }
            } else {
                out.append(declStr)
            }
            if !atEnd {
                out.append(";")
                i += 1
                start = i
            } else {
                break
            }
        }
        return out
    }

    private static func cssDeclValue(_ decls: String, target: String) -> String? {
        let bytes = Array(decls.utf8)
        let n = bytes.count
        let targetLow = target.lowercased()
        var start = 0
        var i = 0
        var found: String? = nil

        while i <= n {
            let atEnd = (i == n)
            if !atEnd {
                if bytes[i] == 0x2F && i + 1 < n && bytes[i + 1] == 0x2A {
                    i = skipCSSComment(bytes, from: i); continue
                }
                if bytes[i] == 0x22 || bytes[i] == 0x27 {
                    i = skipCSSString(bytes, from: i); continue
                }
                if bytes[i] != 0x3B {
                    i += 1; continue
                }
            }
            let declBytes = Array(bytes[start..<i])
            if let colon = findCSSColon(declBytes) {
                let propRaw = String(decoding: declBytes[0..<colon], as: UTF8.self)
                let prop = stripCSSComments(propRaw).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if prop == targetLow {
                    let valSlice = String(decoding: declBytes[(colon + 1)...], as: UTF8.self)
                    let (valCore, _) = splitCSSImportant(valSlice)
                    let val = stripCSSComments(valCore).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !val.isEmpty { found = val }
                }
            }
            if !atEnd {
                i += 1
                start = i
            } else {
                break
            }
        }
        return found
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
    public static let maxDashSubdivisions = 8192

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
            resolved = pct * (diagonal / 100.0)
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
    public static func parseDashArray(
        _ raw: String, diagonal: Float, isDelta: Bool = false
    ) -> DashArray? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "none" { return isDelta ? nil : DashArray.none }
        var vals: [Float] = []
        var afterComma = false
        let bytes = trimmed.utf8
        var i = bytes.startIndex
        while i != bytes.endIndex {
            let byte = bytes[i]
            if byte == 44 {
                guard !afterComma, !vals.isEmpty else { return nil }
                afterComma = true
                bytes.formIndex(after: &i)
            } else if byte == 32 || (9...13).contains(byte) {
                bytes.formIndex(after: &i)
            } else {
                guard vals.count < maxDashArray else { return nil }
                let start = i
                while i != bytes.endIndex && bytes[i] != 44 && bytes[i] != 32 && !(9...13).contains(bytes[i]) {
                    bytes.formIndex(after: &i)
                }
                let token = String(decoding: bytes[start..<i], as: UTF8.self)
                guard let v = parseLength(token, diagonal: diagonal, allowNegative: isDelta) else { return nil }
                vals.append(v)
                afterComma = false
            }
        }
        guard !afterComma, !vals.isEmpty else { return nil }
        if !vals.count.isMultiple(of: 2) {
            guard vals.count <= maxDashArray / 2 else { return nil }
            vals += vals
        }
        return DashArray(values: vals)
    }

    public static func parseDashOffset(_ raw: String, diagonal: Float) -> Float? {
        parseLength(raw, diagonal: diagonal, allowNegative: true)
    }

    /// Repeat shorter dash lists to matching period. A pair whose common period
    /// exceeds the fixed SVG limit switches discretely, as does the keyword none.
    private static func commonPeriod(_ a: DashArray, _ b: DashArray) -> Int? {
        guard (1...maxDashArray).contains(a.values.count),
              (1...maxDashArray).contains(b.values.count) else { return nil }
        let period = lcm(a.values.count, b.values.count)
        return period <= maxDashArray ? period : nil
    }

    internal static func equivalent(_ a: DashArray, _ b: DashArray) -> Bool {
        if a.isNone && b.isNone { return true }
        guard let n = commonPeriod(a, b) else { return false }
        return (0..<n).allSatisfy {
            abs(a.values[$0 % a.values.count] - b.values[$0 % b.values.count]) <= 1e-6
        }
    }

    internal static func distance(_ a: DashArray, _ b: DashArray) -> Float {
        guard let n = commonPeriod(a, b) else { return 0 }
        var sum: Float = 0
        for i in 0..<n {
            let d = b.values[i % b.values.count] - a.values[i % a.values.count]
            sum += d * d
        }
        return sum.squareRoot()
    }

    public static func interpolate(
        _ a: DashArray, _ b: DashArray, t: Float, isDelta: Bool = false
    ) -> DashArray {
        let fraction = min(max(t, 0), 1)
        guard let n = commonPeriod(a, b) else { return fraction < 0.5 ? a : b }
        let lower = isDelta ? -maxDashVal : 0
        var values = [Float]()
        values.reserveCapacity(n)
        for i in 0..<n {
            let from = a.values[i % a.values.count]
            let to = b.values[i % b.values.count]
            let value = from + (to - from) * fraction
            values.append(min(max(value.isFinite ? value : to, lower), maxDashVal))
        }
        return DashArray(values: values)
    }

    internal static func adding(
        _ base: DashArray, _ delta: DashArray, clampNonnegative: Bool
    ) -> DashArray? {
        guard let n = commonPeriod(base, delta) else { return nil }
        let lower = clampNonnegative ? 0 : -maxDashVal
        var values = [Float]()
        values.reserveCapacity(n)
        for i in 0..<n {
            let value = base.values[i % base.values.count] + delta.values[i % delta.values.count]
            guard value.isFinite else { return nil }
            values.append(min(max(value, lower), maxDashVal))
        }
        return DashArray(values: values)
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

    /// Measures all contours using one budget for both source verbs and subdivision.
    /// Returning nil lets the caller render a solid stroke on malformed or costly geometry.
    internal static func measurePathLength(
        _ els: [GEl], resScale: Float = 1.0, budget: inout Int
    ) -> Double? {
        measuredContours(els, resScale: resScale, budget: &budget)?.length
    }

    internal static func measurePathLength(_ els: [GEl], resScale: Float = 1.0) -> Double {
        var budget = maxDashSubdivisions
        return measurePathLength(els, resScale: resScale, budget: &budget) ?? .nan
    }

    internal static func dashPath(
        _ els: [GEl], spec: Spec, cap: GLineCap, resScale: Float = 1.0
    ) -> Outcome {
        let raw = spec.array.values
        guard (2...maxDashArray).contains(raw.count), raw.count.isMultiple(of: 2),
              raw.allSatisfy({ $0.isFinite && $0 >= 0 }), spec.offset.isFinite else { return .solid }
        let rawSum = raw.reduce(0.0) { $0 + Double($1) }
        guard rawSum > 0, rawSum.isFinite else { return .solid }
        var budget = maxDashSubdivisions
        guard let measured = measuredContours(els, resScale: resScale, budget: &budget),
              measured.length > 0 else { return .solid }
        let total = measured.length
        let factor: Double
        if let length = spec.pathLength {
            guard length.isFinite, length >= 0 else { return .solid }
            if length == 0 {
                if spec.offset != 0 { return .empty }
                if raw[0] > 0 { return .solid }
                if cap == .butt { return .empty }
                // Only a zero-length dot at the origin should survive this scale.
                factor = 4 * total / rawSum
            } else {
                factor = total / Double(length)
            }
        } else {
            factor = 1
        }
        guard factor.isFinite, factor > 0 else { return .solid }
        let intervals = raw.map { Double(Float(Double($0) * factor)) }
        let period = intervals.reduce(0, +)
        let offset = Float(Double(spec.offset) * factor)
        guard period.isFinite, period > 0, offset.isFinite else { return .solid }
        let estimated = total / period * Double(intervals.count / 2)
        guard estimated.isFinite, estimated <= Double(maxDashSegments) else {
            let dots = stride(from: 0, to: intervals.count, by: 2).allSatisfy { intervals[$0] == 0 }
            return dots && cap == .butt ? .empty : .solid
        }

        var phase = Double(offset).truncatingRemainder(dividingBy: period)
        if phase < 0 { phase += period }
        if phase >= period { phase = 0 }
        var start = 0
        while phase > 0 && start < intervals.count && phase >= intervals[start] {
            phase -= intervals[start]
            start += 1
        }
        if start == intervals.count { start = 0; phase = 0 }
        let startRemaining = intervals[start] - phase
        var result: [GEl] = []
        // A cap on actual transitions also bounds degenerate paths with many short contours.
        var transitions = maxDashSegments * 2 + maxDashSubdivisions
        for contour in measured.contours {
            var index = start
            var remaining = startRemaining
            var drawing = false
            var arc: Float = 0
            for i in 1..<contour.count {
                let from = contour[i - 1]
                let to = contour[i]
                let delta = to - from
                // Match contour-length accumulation exactly. Mixing Float totals and
                // per-edge Double lengths paints a stray cap at an integral pathLength.
                let through = arc + delta.length
                let length = Double(through) - Double(arc)
                arc = through
                if length == 0 { continue }
                var consumed = 0.0
                var point = from
                while consumed < length {
                    if remaining == 0 {
                        guard transitions > 0 else { return .solid }
                        transitions -= 1
                        if intervals[index] == 0 && index.isMultiple(of: 2) && cap != .butt {
                            result.append(.move(point))
                            result.append(.line(point))
                        }
                        index = (index + 1) % intervals.count
                        remaining = intervals[index]
                        drawing = false
                        continue
                    }
                    let left = length - consumed
                    let step = min(left, remaining)
                    consumed = step == left ? length : consumed + step
                    remaining -= step
                    let next = consumed == length ? to : from + delta * Float(consumed / length)
                    if index.isMultiple(of: 2) {
                        if !drawing { result.append(.move(point)); drawing = true }
                        result.append(.line(next))
                    }
                    point = next
                }
            }
        }
        return result.isEmpty ? .empty : .dashed(result)
    }

    private static func measuredContours(
        _ els: [GEl], resScale: Float, budget: inout Int
    ) -> (contours: [[GPoint]], length: Double)? {
        guard resScale.isFinite, resScale > 0 else { return nil }
        let tolerance = 0.5 * (1 / resScale)
        guard tolerance.isFinite, tolerance > 0 else { return nil }
        var contours: [[GPoint]] = []
        var points: [GPoint] = []
        var origin = GPoint.zero
        var previous = GPoint.zero
        var total: Double = 0
        var current: Float = 0

        func finite(_ p: GPoint) -> Bool { p.x.isFinite && p.y.isFinite }

        func finish() {
            if points.count > 1 {
                contours.append(points)
                total += Double(current)
            }
            current = 0
            points = []
        }

        func append(_ p: GPoint) -> Bool {
            let distance = (p - previous).length
            current += distance
            guard current.isFinite else { return false }
            if points.isEmpty { points.append(previous) }
            points.append(p)
            previous = p
            return true
        }

        // Match the parameter precision used by path measurement. Both recursive
        // halves draw against the same fuel, including subsequent curves and contours.
        func curve(_ p0: GPoint, _ a: GPoint, _ b: GPoint?, _ p: GPoint, _ low: Int, _ high: Int) -> Bool {
            guard finite(a), finite(p) else { return false }
            let needsSplit: Bool
            if let b {
                guard finite(b) else { return false }
                let first = p0 + (p - p0) * (1.0 / 3.0) - a
                let second = p0 + (p - p0) * (2.0 / 3.0) - b
                guard finite(first), finite(second) else { return false }
                needsSplit = max(abs(first.x), abs(first.y), abs(second.x), abs(second.y)) > tolerance
            } else {
                let delta = a * 0.5 - (p0 + p) * 0.25
                guard finite(delta) else { return false }
                needsSplit = max(abs(delta.x), abs(delta.y)) > tolerance
            }
            if !needsSplit || high - low < 1024 { return append(p) }
            guard budget > 0 else { return false }
            budget -= 1
            let half = (low + high) >> 1
            let left = (p0 + a) * 0.5
            if let b {
                let middle = (a + b) * 0.5
                let right = (b + p) * 0.5
                let u = (left + middle) * 0.5
                let v = (middle + right) * 0.5
                let split = (u + v) * 0.5
                return curve(p0, left, u, split, low, half) && curve(split, v, right, p, half, high)
            }
            let right = (a + p) * 0.5
            let split = (left + right) * 0.5
            return curve(p0, left, nil, split, low, half) && curve(split, right, nil, p, half, high)
        }

        for element in els {
            guard budget > 0 else { return nil }
            budget -= 1
            switch element {
            case .move(let p):
                guard finite(p) else { return nil }
                finish()
                origin = p
                previous = p
                points.append(p)
            case .line(let p):
                guard append(p) else { return nil }
            case .quad(let a, let p), .conic(let a, let p, _):
                guard curve(previous, a, nil, p, 0, 0x3fff_ffff) else { return nil }
            case .cubic(let a, let b, let p):
                guard curve(previous, a, b, p, 0, 0x3fff_ffff) else { return nil }
            case .close:
                if !points.isEmpty {
                    guard previous == origin || append(origin) else { return nil }
                    finish()
                }
            }
        }
        finish()
        return total.isFinite ? (contours, total) : nil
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
