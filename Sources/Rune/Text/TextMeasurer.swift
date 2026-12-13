// Plain-leaf provider integration for rune-text/src/measurer/mod.rs.
import Foundation

public extension TextSystem {
    @discardableResult
    func withMeasurer(_ value: any TextMeasurer) -> Self {
        setMeasurer(value)
        return self
    }

    /// The returned layout owns its geometry. A declined request, rich text,
    /// or invalid UTF-8 boundary continues through the native text engine.
    func tryLayoutCustom(
        _ text: String, style: TextStyle, width: TextWidth, wrap: PlainWrap,
        align: PlainAlign, exactLines: Bool? = nil, scale: Float = 1
    ) -> CustomTextLayout? {
        Self.tryLayoutCustom(text, using: measurer, style: style, width: width, wrap: wrap,
                             align: align, exactLines: exactLines, scale: scale)
    }

    internal static func tryLayoutCustom(
        _ text: String, using measurer: (any TextMeasurer)?, style: TextStyle,
        width: TextWidth, wrap: PlainWrap, align: PlainAlign, exactLines: Bool?, scale: Float
    ) -> CustomTextLayout? {
        guard let measurer, style.align != .justified, style.direction != .rtl,
              style.spanStyles.isEmpty, style.spanBoxSpacers.isEmpty,
              style.inlineBoxSpacers.isEmpty, style.noWrapRanges.isEmpty,
              style.lineLayouts.isEmpty, style.textIndent == 0, style.placeholderIndent == 0,
              style.hangingIndent == .none, style.paragraphBlocks.allSatisfy({ $0 == .paragraph })
        else { return nil }
        let request = TextMeasureRequest(display: text, style: style, width: width, wrap: wrap,
                                         align: align, exactLines: exactLines, scale: scale)
        guard let measured = measurer.layout(request), measured.validRanges(in: text) else { return nil }
        return CustomTextLayout(measured, scale: request.scale)
    }

    internal func customLayout(
        _ text: String, style: TextStyle, maxWidth: Float?, pixelScale: Float,
        width: TextWidth? = nil, exact: Bool? = nil
    ) -> CustomTextLayout? {
        Self.customLayout(text, using: measurer, style: style, maxWidth: maxWidth, pixelScale: pixelScale,
                          width: width, exact: exact)
    }

    internal static func customLayout(
        _ text: String, using measurer: (any TextMeasurer)?, style: TextStyle, maxWidth: Float?,
        pixelScale: Float, width: TextWidth? = nil, exact: Bool? = nil
    ) -> CustomTextLayout? {
        let alignment: PlainAlign
        switch style.align {
        case .leading: alignment = .start
        case .center: alignment = .center
        case .trailing: alignment = .end
        case .justified: return nil
        }
        let wrapping: PlainWrap
        if maxWidth == nil && width != .minContent || style.wrap != .wrap { wrapping = .noWrap }
        else { wrapping = style.wrapAnywhere ? .anywhere : .word }
        return tryLayoutCustom(text, using: measurer, style: style, width: width ?? maxWidth.map(TextWidth.atMost) ?? .maxContent,
                               wrap: wrapping, align: alignment, exactLines: exact, scale: pixelScale)
    }
}

private extension MeasuredText {
    func validRanges(in text: String) -> Bool {
        let bytes = Array(text.utf8)
        func valid(_ i: Int) -> Bool {
            i == bytes.count || (bytes.indices.contains(i) && bytes[i] & 0xc0 != 0x80)
        }
        var end = 0
        for line in lines {
            guard line.bytes.lowerBound >= end,
                  valid(line.bytes.lowerBound), valid(line.bytes.upperBound) else { return false }
            end = line.bytes.upperBound
            for stop in line.carets {
                guard stop.byte >= line.bytes.lowerBound, stop.byte <= end, valid(stop.byte) else { return false }
            }
            for cluster in line.clusters {
                guard cluster.bytes.lowerBound >= line.bytes.lowerBound, cluster.bytes.upperBound <= end,
                      valid(cluster.bytes.lowerBound), valid(cluster.bytes.upperBound) else { return false }
            }
        }
        return true
    }
}

extension CustomTextLayout {
    func shaped(_ content: String, style: TextStyle, constrained: Bool) -> ShapedText {
        let bytes = Array(content.utf8)
        let lines = measured.lines
        let h = clampedHeight(maxLines: style.maxLines, style: style, exact: style.exactLines)
        let w = constrained ? width : fullWidth
        var result = ShapedText(
            size: Vec2(TextBoxGeometry.textWidth(w) / scale, h / scale), lineCount: lines.count,
            lineHeight: style.resolvedLineHeight, glyphs: [], underlines: [], backgrounds: []
        )
        result.custom = self
        result.drawnText = content
        result.wasTruncated = style.maxLines > 0 && lines.count > style.maxLines
        result.portableLines.reserveCapacity(lines.count)
        result.lineAdvancesPx.reserveCapacity(lines.count)
        for line in lines {
            let s = String(decoding: bytes[line.bytes], as: UTF8.self)
            let left = line.xSpan.0
            var positions = Array(repeating: Float(0), count: line.bytes.count + 1)
            for c in line.clusters {
                let start = c.bytes.lowerBound - line.bytes.lowerBound
                let end = c.bytes.upperBound - line.bytes.lowerBound
                positions[start] = c.x.lowerBound - left
                positions[end] = c.x.upperBound - left
            }
            for c in line.carets { positions[c.byte - line.bytes.lowerBound] = c.x - left }
            let top = line.top.isFinite ? line.top : 0
            let height = line.height.isFinite ? max(0, line.height) : 0
            let advance = line.advance.isFinite ? max(0, line.advance) : 0
            let full = line.fullAdvance.isFinite ? max(advance, line.fullAdvance) : advance
            result.portableLines.append((line.bytes.lowerBound, s, top, left, positions))
            result.lineAdvancesPx.append((full * scale, (full - advance) * scale))
            result.grownLineTopsPt.append(top)
            result.grownLineHeightsPt.append(height)
            result.lineBaselinesPx.append(line.baseline.isFinite ? line.baseline * scale : 0)
        }
        result.grownLineMetricHeightsPt = result.grownLineHeightsPt
        if let final = result.lineAdvancesPx.last {
            result.lastLineWidthPx = final.widthPx
            result.lastLineTrailingWsPx = final.trailingWsPx
            result.lastLineAdvancePx = final.widthPx - final.trailingWsPx
            result.hangingAdvancePx = final.widthPx
        }
        return result
    }
}

public extension TextLayoutBox {
    var custom: CustomTextLayout? { shaped.custom }
}

extension TextGeometryLine {
    /// App-drawn fields publish scalar stops, whereas editing and selection
    /// address UTF-8 bytes. Convert complete rows into the same logical-point
    /// geometry used for provider-owned cursor movement and hit testing.
    /// Reject stale or partial rows after a text update.
    static func editingLayout(
        _ lines: [Self], content: String, style: TextStyle, scale: Float
    ) -> ShapedText? {
        guard !lines.isEmpty else { return nil }
        let bytes = content.utf8
        var rows = [MeasuredLine]()
        rows.reserveCapacity(lines.count)
        var previous = 0
        for (i, line) in lines.enumerated() {
            let span = line.range
            guard span.lowerBound == previous, span.upperBound <= bytes.count,
                  line.rect.count >= 4, line.rect[3] > 0, line.rect.allSatisfy(\.isFinite),
                  !line.carets.isEmpty, line.carets.allSatisfy(\.isFinite) else { return nil }
            let start = bytes.index(bytes.startIndex, offsetBy: previous)
            let end = bytes.index(bytes.startIndex, offsetBy: span.upperBound)
            guard let word = String(validating: bytes[start..<end], as: UTF8.self),
                  line.carets.count == word.unicodeScalars.count + 1 else { return nil }
            let hard = word.last?.isNewline == true
            let soft = !hard && i + 1 < lines.count
            var byte = previous
            var stops = [CaretStop(byte: byte, x: line.carets[0])]
            var clusters = [VisualCluster]()
            var scalar = 0
            for ch in word {
                if hard && ch.isNewline { break }
                let next = byte + ch.utf8.count
                let a = line.carets[scalar]
                scalar += ch.unicodeScalars.count
                let b = line.carets[scalar]
                clusters.append(VisualCluster(bytes: byte..<next, x: min(a, b)..<max(a, b)))
                stops.append(CaretStop(byte: next, side: soft && next == span.upperBound ? .upstream : .downstream, x: b))
                byte = next
            }
            rows.append(MeasuredLine(bytes: previous..<byte, end: hard ? .hardBreak : soft ? .softWrap : .endOfText,
                                     top: line.rect[1], height: line.rect[3], baseline: line.rect[1] + line.rect[3] * 0.8,
                                     advance: line.rect[2], fullAdvance: line.rect[2], clusters: clusters, carets: stops))
            previous = span.upperBound
        }
        guard previous == bytes.count else { return nil }
        return CustomTextLayout(MeasuredText(lines: rows), scale: scale)
            .shaped(content, style: style, constrained: false)
    }
}
