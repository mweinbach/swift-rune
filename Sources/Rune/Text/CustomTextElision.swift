// Custom providers own the geometry of every proposed cut as well as the original label.
import Foundation

extension TextSystem {
    /// Keep native fallback and elision separate. A provider that accepts the
    /// label can decline the Unicode ellipsis while still supporting ASCII.
    func customDisplayLayout(
        _ text: String, style: TextStyle, maxWidth: Float?, pixelScale: Float
    ) -> ShapedText? {
        guard let provider = measurer else { return nil }
        let scale = pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1
        let bytes = text.utf8.count
        let lines = max(0, style.maxLines)
        let clamped = lines > 0
        let truncate = !clamped && style.wrap == .ellipsis && maxWidth != nil
        let widthPx = maxWidth.map { max(0, $0) * scale } ?? .greatestFiniteMagnitude
        let options = style.elide == .middle ? style.middleTruncate : nil
        let endMode = style.elide == .end || options?.tailGraphemes == 0
        func layout(_ content: String) -> CustomTextLayout? {
            Self.customLayout(content, using: provider, style: style, maxWidth: maxWidth, pixelScale: scale)
        }
        func fullLayout() -> ShapedText? {
            layout(text)?.shaped(text, style: style, constrained: maxWidth != nil)
        }
        guard (truncate || clamped) && !text.isEmpty else { return fullLayout() }

        // The provider owns each proposed layout, including the sample.
        // Reuse the same bounded UTF-8 windows as the native shapers.
        struct Declined: Error {}
        guard let (base, probeEnd) = try? BoundedElision.probe(
            text: text, style: style, pills: [], scale: scale,
            width: maxWidth == nil ? nil : widthPx, endMode: endMode,
            measure: { end in
                let probe: String
                if end < bytes {
                    let index = text.utf8.index(text.startIndex, offsetBy: end)
                    probe = String(text[..<index])
                } else {
                    probe = text
                }
                guard let measured = layout(probe) else { throw Declined() }
                return measured.shaped(probe, style: style, constrained: maxWidth != nil)
            }
        ) else { return nil }
        let limit = clamped ? lines : nil
        func uncut() -> ShapedText? { probeEnd == bytes ? base : fullLayout() }
        if base.elisionFits(style: style, scale: scale, maxWidth: widthPx, lines: limit,
                            checkAllLines: !endMode) { return uncut() }

        let preferred = options?.ellipsis ?? TextElision.ellipsis
        var markers = [preferred]
        if !preferred.isEmpty {
            if preferred != "..." { markers.append("...") }
            markers.append("")
        }
        for marker in markers {
            var declined = false
            func measure(_ cut: TextElision) -> ShapedText {
                guard !declined else { return base }
                let display = cut.drawnString(from: text)
                let trial: CustomTextLayout?
                if truncate {
                    trial = Self.tryLayoutCustom(display, using: provider, style: style, width: .maxContent,
                        wrap: .noWrap, align: .start, exactLines: nil, scale: scale)
                } else {
                    trial = layout(display)
                }
                guard let trial else {
                    declined = true
                    return base
                }
                var shaped = trial.shaped(display, style: style, constrained: clamped && maxWidth != nil)
                shaped.elided = cut
                shaped.wasTruncated = true
                return shaped
            }
            let requested = MiddleTruncate(tailGraphemes: options?.tailGraphemes, ellipsis: marker)
            var result: ShapedText?
            if truncate || !endMode {
                result = TextElision.search(text: text, pills: [], style: style, scale: scale,
                    maxWidth: widthPx, lines: limit, options: requested, measure: measure)?.0
            }
            if !declined && result == nil && clamped && base.lineCount > 0 {
                result = computeClamped(authText: text, pills: [], lines: lines, full: base,
                    maxWPx: widthPx, scale: scale, style: style, marker: marker,
                    probeEnd: probeEnd, measure: measure).0
            }
            if !declined { return result ?? uncut() }
        }
        return uncut()
    }
}
