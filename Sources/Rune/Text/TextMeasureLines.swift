import Foundation

/// A visual line's source bytes and vertical bounds in logical points.
public struct MeasuredLineMetrics: Equatable, Sendable {
    public let range: Range<Int>
    public let baseline: Float
    public let blockMin: Float
    public let blockMax: Float

    public init(range: Range<Int>, baseline: Float, blockMin: Float, blockMax: Float) {
        self.range = range
        self.baseline = baseline
        self.blockMin = blockMin
        self.blockMax = blockMax
    }
}

extension TextMeasure {
    /// Capture this window's provider for a geometry query that might happen on another thread.
    public static func activeMeasurer() -> (any TextMeasurer)? {
        ThreadTextMeasurer.current.readContext { $0.measurer }
    }

    /// Visual lines and their baselines, excluding trailing CR and LF bytes.
    public static func measureLines(
        _ text: String, style: TextStyle, maxWidth: Float? = nil
    ) -> [(Range<Int>, Float)] {
        measureLineMetrics(text, style: style, maxWidth: maxWidth).map { ($0.range, $0.baseline) }
    }

    public static func measureLineMetricsWith(
        _ text: String, style: TextStyle, maxWidth: Float? = nil, options: RichLayoutOptions
    ) -> [MeasuredLineMetrics] {
        measureLineMetrics(text, style: options.applying(to: style, wrapping: maxWidth != nil), maxWidth: maxWidth)
    }

    public static func measureLineMetrics(
        _ text: String, style: TextStyle, maxWidth: Float? = nil
    ) -> [MeasuredLineMetrics] {
        guard !text.isEmpty else { return [] }
        var effective = style
        if maxWidth != nil && effective.wrap == .noWrap { effective.wrap = .wrap }
        let bytes = Array(text.utf8)
        func content(_ start: Int, _ end: Int) -> Range<Int> {
            let start = min(max(0, start), bytes.count)
            var end = min(max(start, end), bytes.count)
            while end > start, bytes[end - 1] == 0x0A || bytes[end - 1] == 0x0D { end -= 1 }
            return start..<end
        }
        return ThreadTextMeasurer.current.withSystem { system in
            if effective.direction != .rtl,
               let custom = system.customLayout(text, style: effective, maxWidth: maxWidth, pixelScale: 1, exact: true) {
                return custom.measured.lines.map { line in
                    let top = line.top.isFinite ? line.top : 0
                    let height = line.height.isFinite && line.height > 0 ? line.height : 0
                    return MeasuredLineMetrics(range: content(line.bytes.lowerBound, line.bytes.upperBound),
                                               baseline: line.baseline, blockMin: top, blockMax: top + height)
                }
            }
            let shaped = system.shapeForLineMeasurement(text, style: effective, maxWidth: maxWidth)
            let lines = system.visualLines(in: shaped)
            return lines.enumerated().map { i, line in
                let top = shaped.lineTopPt(i)
                let baseline = i < shaped.lineBaselinesPx.count ? shaped.lineBaselinesPx[i] : top + style.size * 0.8
                return MeasuredLineMetrics(range: content(line.utf8Start, line.utf8End),
                                           baseline: baseline, blockMin: top, blockMax: top + shaped.lineBoxHeightPt(i))
            }
        }
    }

    /// Horizontal offset of the downstream caret in a single unwrapped line.
    public static func measureByteXWith(
        _ lineText: String, byte: Int, style: TextStyle, options: RichLayoutOptions = .init()
    ) -> Float {
        guard !lineText.isEmpty else { return 0 }
        return ThreadTextMeasurer.current.withSystem { system in
            byteX(lineText, byte: byte, style: style, options: options, system: system, measurer: system.measurer)
        }
    }

    /// An explicit nil always uses the native shaper, regardless of the ambient provider.
    public static func measureByteXWithMeasurer(
        _ lineText: String, byte: Int, style: TextStyle, options: RichLayoutOptions = .init(),
        measurer: (any TextMeasurer)?
    ) -> Float {
        guard !lineText.isEmpty else { return 0 }
        return ThreadTextMeasurer.current.withSystem { system in
            byteX(lineText, byte: byte, style: style, options: options, system: system, measurer: measurer)
        }
    }

    private static func byteX(
        _ text: String, byte: Int, style: TextStyle, options: RichLayoutOptions, system: TextSystem,
        measurer: (any TextMeasurer)?
    ) -> Float {
        let at = SelectionMath.floorCharBoundary(in: text, offset: byte)
        let effective = options.applying(to: style, wrapping: false)
        let x: Float
        if effective.direction != .rtl,
           let custom = TextSystem.customLayout(text, using: measurer, style: effective,
                                                maxWidth: nil, pixelScale: 1, exact: true) {
            x = custom.caret(at: at, side: .downstream, size: 0).x
        } else {
            let shaped = system.shapeForLineMeasurement(text, style: effective, maxWidth: nil)
            x = system.caretRect(in: shaped, utf8Offset: at, upstream: false, pixelScale: 1).x
        }
        return x.isFinite ? max(0, x) : 0
    }
}
