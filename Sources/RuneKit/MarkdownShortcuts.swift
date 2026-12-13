import Foundation
import Rune

/// A key sequence occupies a single inline slot. The authored code and
/// directional isolates remain in the model for search, selection and copy.
internal struct MarkdownShortcuts {
    struct Hit {
        let code: Range<Int>
        let leading: Range<Int>?
        let trailing: Range<Int>?
        let strokes: MarkdownShortcutParser.Strokes
        let struck: Bool

        var fullRange: Range<Int> {
            (leading?.lowerBound ?? code.lowerBound)..<(trailing?.upperBound ?? code.upperBound)
        }
    }

    private(set) var hits: [Hit] = []
    private var suppressed: Set<Range<Int>> = []
    var isEmpty: Bool { hits.isEmpty }

    func suppresses(_ span: MarkdownStyleSpan) -> Bool {
        !suppressed.isEmpty && (span.style == .code || span.style == .codePad)
            && suppressed.contains(span.start..<span.end)
    }

    init(_ inline: MarkdownInline, style: MarkdownStyle, streaming: Bool) {
        guard style.shortcutKeycaps, inline.spans.contains(where: { $0.style == .code }) else { return }
        let ranges = inline.spans.filter { $0.style == .code && $0.start >= 0 && $0.start < $0.end }
            .sorted { $0.start < $1.start }
        let pads = inline.spans.filter { $0.style == .codePad && $0.start >= 0 && $0.start < $0.end }
        let strikes = inline.spans.filter { $0.style == .strike }.sorted { $0.start < $1.start }
        let links = inline.links.sorted { $0.start < $1.start }
        var before: [Int: Range<Int>] = [:]
        var after: [Int: Range<Int>] = [:]
        for pad in pads {
            let range = pad.start..<pad.end
            before[pad.end] = range
            after[pad.start] = range
        }
        var linkIndex = 0
        var strikeIndex = 0
        var text = inline.text
        text.withUTF8 { bytes in
            for span in ranges where span.end <= bytes.count && span.end - span.start <= 48 {
                let code = span.start..<span.end
                while linkIndex < links.count && links[linkIndex].end <= span.start { linkIndex += 1 }
                if linkIndex < links.count && links[linkIndex].start < span.end { continue }
                let leading = before[span.start]
                let trailing = after[span.end]
                if streaming && trailing == nil && span.end >= bytes.count { continue }
                let raw = String(decoding: bytes[code], as: UTF8.self)
                guard let strokes = MarkdownShortcutParser.strokes(raw) else { continue }
                while strikeIndex < strikes.count && strikes[strikeIndex].end <= span.start { strikeIndex += 1 }
                let struck = strikeIndex < strikes.count && strikes[strikeIndex].start < span.end
                hits.append(Hit(code: code, leading: leading, trailing: trailing, strokes: strokes, struck: struck))
                suppressed.insert(code)
                if let leading { suppressed.insert(leading) }
                if let trailing { suppressed.insert(trailing) }
            }
        }
    }

    private struct Geometry {
        let side: Float
        let pad: Float
        let radius: Float
        let gap: Float
        let strokeGap: Float
        let outer: Float = 1
        let font: TextStyle

        init(_ style: MarkdownStyle, _ textFont: TextStyle) {
            let ratio = min(2, max(0.75, textFont.size / 14))
            side = max(12, (17 * ratio).rounded())
            pad = (9 * ratio).rounded() * 0.5
            radius = (8 * ratio).rounded() * 0.5
            gap = (5 * ratio).rounded() * 0.5
            strokeGap = (14 * ratio).rounded() * 0.5
            let size = (42 * ratio).rounded() * 0.25
            font = TextStyle(size: size, weight: 530, lineHeight: size, letterSpacing: 0.05 * ratio,
                             family: style.body.family, features: "\"tnum\", \"lnum\"")
        }

        func capWidth(_ label: String) -> Float {
            guard label.unicodeScalars.count > 1 else { return side }
            let measured = TextMeasure.measure(label, style: font).x
            let width = measured.isFinite ? max(0, measured) : 0
            return max(side, ((width + 2 * pad) * 2).rounded(.up) * 0.5)
        }

        func width(_ item: Hit) -> Float {
            var total = 2 * outer + Float(max(0, item.strokes.count - 1)) * strokeGap
            for stroke in item.strokes {
                total += Float(max(0, stroke.count - 1)) * gap
                for cap in stroke { total += capWidth(cap) }
            }
            return total
        }

        func opticalOffset(_ label: String) -> Vec2 {
            guard label.unicodeScalars.count == 1, label.first?.isWhitespace == false else { return .zero }
            let ratio = font.size / 11
            if let ink = Rune.ink(label, style: font) {
                let measured = TextMeasure.measure(label, style: font)
                let center = ink.centre()
                let x = label == "↑" || label == "↓" ? center.x : ink.optical(pull: 0.3).x
                var y = measured.y * 0.5 - center.y
                switch label {
                case ",", ".", ";": y = min(0, max(-1.25 * ratio, y))
                case "'", "\"": y = min(1.75 * ratio, max(0, y))
                default: break
                }
                return Vec2(measured.x * 0.5 - x, y)
            }
            let delta: Float
            switch label {
            case "`": delta = 3.5
            case "⌃", "^": delta = 2
            case "'", "\"": delta = 1.75
            case "⏎", "↵", "⇧": delta = 0.5
            case "←", "→", "[", "]", "/", "\\", "-": delta = -0.5
            case "+", "=": delta = -0.75
            case "~", ":": delta = -1
            case ",", ".", ";": delta = -1.25
            default: delta = 0
            }
            return Vec2(0, delta * ratio)
        }
    }

    /// Caller highlights have the same rank as passive source matches. A
    /// keyed or current highlight wins even if a passive match comes later.
    typealias Highlight = (item: TextHighlight, rank: UInt8)

    func applying<State>(
        to element: El<State>, text: String, highlights: [Highlight],
        style: MarkdownStyle, font: TextStyle, color: Color
    ) -> El<State> {
        guard !hits.isEmpty else { return element }
        let g = Geometry(style, font)
        let baseInk = style.inlineCodeText ?? color
        var hidden: [Range<Int>] = []
        var replaced: [(Range<Int>, String)] = []
        var result = element
        let bytes = text.utf8
        func conceal(_ range: Range<Int>?) {
            guard let range, range.upperBound <= bytes.count else { return }
            let pad = bytes.dropFirst(range.lowerBound).prefix(range.count)
            if let first = pad.indices.first(where: { pad[$0...].starts(with: MarkdownInline.pad.utf8) }) {
                let at = bytes.distance(from: bytes.startIndex, to: first)
                hidden.append(at..<(at + MarkdownInline.pad.utf8.count))
            }
        }
        for (index, item) in hits.enumerated() {
            conceal(item.leading)
            replaced.append((item.code, "\u{2060}"))
            conceal(item.trailing)
            var best: Highlight?
            for match in highlights where match.item.byteRange.overlaps(item.code) && match.rank >= (best?.rank ?? 0) {
                best = match
            }
            let fill = best?.item.bg ?? style.codeBg
            let ink = best?.item.fg ?? baseInk
            let ring = best?.item.ring ?? style.shortcutBorder.map { TextRing(color: $0, width: 0.5) }
            let slot = InlineBox(width: g.width(item), height: g.side, align: .textCenter)
            var group: El<State> = row().key("sc\(index)").transition(.none).dir(.ltr)
                .px(g.outer).centerY().inert().a11yHidden()
            var flatIndex = 0
            func cap(_ name: String) -> El<State> {
                let offset = g.opticalOffset(name)
                var key: El<State> = row().key("k\(flatIndex)").w(g.capWidth(name)).h(g.side)
                    .center().rounded(g.radius).bg(fill)
                flatIndex += 1
                if let ring {
                    key = key.shadow(Shadow(y: 0, blur: 0, spread: max(0.5, ring.width), color: ring.color, inset: true))
                }
                var label: El<State> = Rune.text(name).font(g.font).color(ink).offset(offset.x, offset.y)
                if item.struck { label = label.strike(0..<name.utf8.count) }
                return key.child(label)
            }
            if item.strokes.count == 1 {
                group = group.gap(g.gap).children(item.strokes[0].map(cap))
            } else {
                group = group.gap(g.strokeGap)
                for (i, stroke) in item.strokes.enumerated() {
                    group = group.child(row().key("s\(i)").gap(g.gap).centerY().children(stroke.map(cap)))
                }
            }
            result = result.inline(at: item.code.lowerBound, slot: slot, child: group)
        }
        result = result.replaceRanges(replaced)
        return hidden.isEmpty ? result : result.conceal(hidden)
    }

    func contentWidths(
        _ widths: (Float, Float), spans: [TextSpan], style: MarkdownStyle, font: TextStyle
    ) -> (Float, Float) {
        guard !hits.isEmpty else { return widths }
        let geometry = Geometry(style, font)
        var natural = widths.1
        var widest: Float = 0
        var reader = MarkdownSpanReader(spans)
        for item in hits {
            let sub = reader.slice(item.fullRange)
            let old = TextMeasure.measure(sub.map(\.text).joined(), spans: sub, style: font).x
            let width = geometry.width(item)
            natural += width - old
            widest = max(widest, width)
        }
        natural = max(natural, widest)
        return (max(min(widths.0, natural), widest), natural)
    }
}
