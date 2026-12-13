#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation
import Rune

/// Static, self-contained SVG serialization for a laid-out Mermaid `MermaidScene` (`canvas/svg.rs`).
///
/// Emits plain SVG 1.1 geometry (`<rect>`, `<path>`, `<text>`/`<tspan>`) with no scripts,
/// embedded images, external fonts, or `url()` references so the output is safe for rich copy,
/// HTML/DOCX/PDF export, and lightbox save-as-SVG.
enum MermaidSVG {
    private static let textSystem = TextSystem(glyphAtlas: GlyphAtlas())

    /// Serializes `scene` styled by `paint` into a self-contained static SVG document.
    static func render(_ scene: MermaidScene, paint: MermaidTheme, framed: Bool) -> String {
        let titleFont = mermaidTitleFont(paint)
        let titleM = scene.title.map { measureText($0, font: titleFont) }
        let titleH: Float = titleM.map { $0.size.y + CanvasConstants.titleGap } ?? 0.0
        let contentW: Float = titleM.map { max(scene.size.x, $0.size.x) } ?? scene.size.x
        let contentH: Float = scene.size.y + titleH
        let pad: Float = framed ? CanvasConstants.cardPad : 0.0
        let totalW: Float = max(contentW + 2.0 * pad, 1.0)
        let totalH: Float = max(contentH + 2.0 * pad, 1.0)

        var out = ""
        out.reserveCapacity(2048 + scene.ops.count * 64 + scene.labels.count * 96)
        out.append(#"<svg xmlns="http://www.w3.org/2000/svg" width=""#)
        fmtNum(&out, totalW)
        out.append(#"" height=""#)
        fmtNum(&out, totalH)
        out.append(#"" viewBox="0 0 "#)
        fmtNum(&out, totalW)
        out.append(" ")
        fmtNum(&out, totalH)
        out.append("\">\n")

        if framed {
            let bw: Float = 0.5
            out.append(#"  <rect x="0.25" y="0.25" width=""#)
            fmtNum(&out, max(totalW - bw, 0.0))
            out.append(#"" height=""#)
            fmtNum(&out, max(totalH - bw, 0.0))
            out.append(#"" rx="6" ry="6""#)
            pushPaintAttr(&out, attr: "fill", paint.surface)
            if paint.surfaceBorder.a > 1e-4 {
                pushPaintAttr(&out, attr: "stroke", paint.surfaceBorder)
                out.append(#" stroke-width="0.5""#)
            }
            out.append("/>\n")
        }

        if let t = titleM {
            let lbl = CanvasLabel(
                text: t.text,
                code: t.code,
                at: Vec2((totalW - t.size.x) * 0.5, pad),
                size: t.size,
                font: titleFont,
                color: paint.text,
                wrap: t.wrap,
                align: .center
            )
            emitLabel(&out, indent: "  ", lbl)
        }

        let dx = (totalW - scene.size.x) * 0.5
        let dy = pad + titleH
        let scaled = abs(scene.scale - 1.0) > 1e-4
        let shifted = abs(dx) > 1e-3 || abs(dy) > 1e-3
        out.append("  <g")
        if shifted || scaled {
            out.append(#" transform=""#)
            if shifted {
                out.append("translate(")
                fmtNum(&out, dx)
                out.append(" ")
                fmtNum(&out, dy)
                out.append(")")
            }
            if scaled {
                if shifted { out.append(" ") }
                out.append("scale(")
                fmtNum(&out, scene.scale)
                out.append(")")
            }
            out.append("\"")
        }
        out.append(">\n")

        let ox = scene.opsOffset.x
        let oy = scene.opsOffset.y
        for op in scene.ops {
            emitOp(&out, op, ox: ox, oy: oy)
        }
        for l in scene.labels {
            emitLabel(&out, indent: "    ", l)
        }

        out.append("  </g>\n</svg>\n")
        return out
    }

    private static func emitOp(_ out: inout String, _ op: CanvasOp, ox: Float, oy: Float) {
        switch op {
        case let .fill(points, color):
            if points.count < 3 || color.a <= 1e-4 { return }
            out.append(#"    <path d=""#)
            pushPoints(&out, points, closed: true, ox: ox, oy: oy)
            out.append("\"")
            pushPaintAttr(&out, attr: "fill", color)
            out.append("/>\n")
        case let .stroke(points, closed, width, cap, color):
            if points.count < 2 || !width.isFinite || width <= 0.0 || color.a <= 1e-4 { return }
            out.append(#"    <path d=""#)
            pushPoints(&out, points, closed: closed, ox: ox, oy: oy)
            out.append(#"" fill="none""#)
            pushPaintAttr(&out, attr: "stroke", color)
            out.append(#" stroke-width=""#)
            fmtNum(&out, width)
            out.append(#"" stroke-linecap=""#)
            switch cap {
            case .round: out.append("round")
            case .butt: out.append("butt")
            case .square: out.append("square")
            }
            out.append(#"" stroke-linejoin="round"/>"#)
            out.append("\n")
        }
    }

    private static func pushPoints(_ out: inout String, _ points: [Vec2], closed: Bool, ox: Float, oy: Float) {
        for (i, p) in points.enumerated() {
            out.append(i == 0 ? "M" : "L")
            fmtNum(&out, p.x + ox)
            out.append(" ")
            fmtNum(&out, p.y + oy)
            if i + 1 < points.count {
                out.append(" ")
            }
        }
        if closed {
            out.append(" Z")
        }
    }

    private static func measureLines(_ text: String, font: TextStyle, maxWidth: Float?) -> [(Range<Int>, Float)] {
        guard !text.isEmpty else { return [] }
        var effStyle = font
        if maxWidth != nil && effStyle.wrap == .noWrap {
            effStyle.wrap = .wrap
        }
        let shaped = textSystem.shape(
            text: text,
            spans: nil,
            style: effStyle,
            maxWidth: maxWidth,
            pixelScale: 1.0,
            emitGlyphs: false
        )
        let visual = textSystem.visualLines(in: shaped)
        let baselineOffset = (shaped.lineHeight - font.size) * 0.5 + font.size * 0.8
        let utf8 = Array(text.utf8)
        let count = utf8.count
        return visual.map { line in
            let start = min(max(line.utf8Start, 0), count)
            var end = min(max(line.utf8End, start), count)
            while end > start && (utf8[end - 1] == UInt8(ascii: "\n") || utf8[end - 1] == UInt8(ascii: "\r")) {
                end -= 1
            }
            return (start..<end, line.originY + baselineOffset)
        }
    }

    private static func sliceUTF8(_ s: String, _ range: Range<Int>) -> Substring {
        let utf8 = s.utf8
        let total = utf8.count
        let lo = min(max(range.lowerBound, 0), total)
        let hi = min(max(range.upperBound, lo), total)
        let start = utf8.index(utf8.startIndex, offsetBy: lo)
        let end = utf8.index(utf8.startIndex, offsetBy: hi)
        return s[start..<end]
    }

    private static func emitLabel(_ out: inout String, indent: String, _ l: CanvasLabel) {
        if l.text.isEmpty || l.color.a <= 1e-4 { return }
        let lines = measureLines(l.text, font: l.font, maxWidth: l.wrap ? (l.size.x + 2.0) : nil)
        if lines.isEmpty { return }

        let anchorX: Float
        let anchor: String
        switch l.align {
        case .center:
            anchorX = l.at.x + l.size.x * 0.5
            anchor = "middle"
        case .trailing:
            anchorX = l.at.x + l.size.x
            anchor = "end"
        case .leading, .justified:
            anchorX = l.at.x
            anchor = "start"
        }
        let family = svgFontFamily(l.font.family)

        if lines.count == 1 {
            let (range, baseline) = lines[0]
            if range.isEmpty { return }
            out.append(indent)
            out.append(#"<text x=""#)
            fmtNum(&out, anchorX)
            out.append(#"" y=""#)
            fmtNum(&out, l.at.y + baseline)
            out.append("\"")
            pushTextAttrs(&out, color: l.color, font: l.font, family: family, anchor: anchor)
            out.append(">")
            pushRuns(&out, label: l, range: range)
            out.append("</text>\n")
            return
        }

        out.append(indent)
        out.append(#"<text x=""#)
        fmtNum(&out, anchorX)
        out.append("\"")
        pushTextAttrs(&out, color: l.color, font: l.font, family: family, anchor: anchor)
        out.append(">")
        for (range, baseline) in lines {
            if range.isEmpty { continue }
            out.append(#"<tspan x=""#)
            fmtNum(&out, anchorX)
            out.append(#"" y=""#)
            fmtNum(&out, l.at.y + baseline)
            out.append("\">")
            pushRuns(&out, label: l, range: range)
            out.append("</tspan>")
        }
        out.append("</text>\n")
    }

    /// `label`'s text in `range`, its code in nested monospace `<tspan>`s.
    private static func pushRuns(_ out: inout String, label l: CanvasLabel, range: Range<Int>) {
        var at = range.lowerBound
        let mono = svgFontFamily(.monospace)
        for r in l.code.ranges where r.upperBound > range.lowerBound && r.lowerBound < range.upperBound {
            let s = max(r.lowerBound, range.lowerBound)
            let e = min(r.upperBound, range.upperBound)
            if s > at {
                pushXmlEscaped(&out, sliceUTF8(l.text, at..<s))
            }
            out.append(#"<tspan font-family=""#)
            pushXmlEscaped(&out, mono[...])
            out.append(#"" font-size=""#)
            fmtNum(&out, MermaidCode.monoSize(l.font))
            out.append("\">")
            pushXmlEscaped(&out, sliceUTF8(l.text, s..<e))
            out.append("</tspan>")
            at = e
        }
        if range.upperBound > at {
            pushXmlEscaped(&out, sliceUTF8(l.text, at..<range.upperBound))
        }
    }

    private static func pushTextAttrs(_ out: inout String, color: Color, font: TextStyle, family: String, anchor: String) {
        pushPaintAttr(&out, attr: "fill", color)
        out.append(#" font-family=""#)
        pushXmlEscaped(&out, family[...])
        out.append(#"" font-size=""#)
        fmtNum(&out, font.size)
        out.append("\"")
        if abs(font.weight - 400.0) >= 0.5 {
            out.append(#" font-weight=""#)
            fmtNum(&out, font.weight.rounded())
            out.append("\"")
        }
        if font.italic {
            out.append(#" font-style="italic""#)
        }
        if anchor != "start" {
            out.append(#" text-anchor=""#)
            out.append(anchor)
            out.append("\"")
        }
    }

    private static func svgFontFamily(_ family: FontFamily) -> String {
        switch family {
        case .systemUI:
            return "system-ui, -apple-system, 'Segoe UI', Roboto, Helvetica, Arial, sans-serif"
        case .monospace, .systemMono:
            return "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace"
        case let .custom(list):
            var result = ""
            var cleaned = ""
            for raw in list.split(separator: ",") {
                cleaned.removeAll(keepingCapacity: true)
                for scalar in raw.unicodeScalars where scalar.properties.generalCategory != .control {
                    switch scalar {
                    case "\"", "'", ";", "(", ")", "<", ">": continue
                    default: cleaned.unicodeScalars.append(scalar)
                    }
                }
                let name = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                if name.isEmpty || name.range(of: "url", options: .caseInsensitive) != nil { continue }
                if result.isEmpty { result.reserveCapacity(list.utf8.count + 16) }
                else { result.append(", ") }
                let quoted = name.contains(where: \.isWhitespace)
                if quoted { result.append("'") }
                result.append(name)
                if quoted { result.append("'") }
            }
            if result.isEmpty { return "system-ui, sans-serif" }
            result.append(", sans-serif")
            return result
        }
    }

    private static func pushPaintAttr(_ out: inout String, attr: String, _ c: Color) {
        if c.a <= 1e-4 {
            out.append(" \(attr)=\"none\"")
            return
        }
        func ch(_ v: Float) -> UInt8 {
            let s = InkFlattener.enc(v)
            return UInt8(min(max((s * 255.0).rounded(), 0.0), 255.0))
        }
        let hex = "0123456789abcdef"
        let digits = Array(hex)
        func appendHex(_ byte: UInt8) {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        out.append(" \(attr)=\"#")
        appendHex(ch(c.r))
        appendHex(ch(c.g))
        appendHex(ch(c.b))
        out.append("\"")
        let a = min(max(c.a, 0.0), 1.0)
        if a < 0.999 {
            out.append(" \(attr)-opacity=\"")
            fmtAlpha(&out, a)
            out.append("\"")
        }
    }

    static func fmtNum(_ out: inout String, _ v: Float) {
        if !v.isFinite {
            out.append("0")
            return
        }
        // Clamp scaled value within exact Double->Int64 bounds so extreme finite Floats never trap.
        let clamped = min(max((Double(v) * 100.0).rounded(), -9_007_199_254_740_991.0), 9_007_199_254_740_991.0)
        let scaled = Int64(clamped)
        if scaled == 0 {
            out.append("0")
            return
        }
        if scaled < 0 {
            out.append("-")
        }
        let mag = scaled.magnitude
        let whole = mag / 100
        let frac = mag % 100
        out.append(String(whole))
        if frac != 0 {
            out.append(".")
            if frac < 10 {
                out.append("0")
                out.append(String(frac))
            } else if frac % 10 == 0 {
                out.append(String(frac / 10))
            } else {
                out.append(String(frac))
            }
        }
    }

    private static func fmtAlpha(_ out: inout String, _ a: Float) {
        if !a.isFinite {
            out.append("0")
            return
        }
        let clamped = min(max(Double(a), 0.0), 1.0)
        let scaled = Int64((clamped * 1000.0).rounded())
        if scaled <= 0 {
            out.append("0")
            return
        }
        let whole = scaled / 1000
        let frac = scaled % 1000
        out.append(String(whole))
        if frac != 0 {
            out.append(".")
            let d1 = frac / 100
            let d2 = (frac / 10) % 10
            let d3 = frac % 10
            out.append(String(d1))
            if d3 != 0 {
                out.append(String(d2))
                out.append(String(d3))
            } else if d2 != 0 {
                out.append(String(d2))
            }
        }
    }

    private static func pushXmlEscaped(_ out: inout String, _ text: Substring) {
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\"": out.append("&quot;")
            case "'": out.append("&#39;")
            default:
                if scalar.value < 0x20 && scalar.value != 0x09 && scalar.value != 0x0A && scalar.value != 0x0D {
                    continue
                }
                out.unicodeScalars.append(scalar)
            }
        }
    }
}
#endif
