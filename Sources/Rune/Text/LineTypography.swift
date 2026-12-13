import Foundation

/// Resolve range overrides once per paragraph. A baseline shift does not split a native
/// shaping run, so kerning, bidi, optional features and clusters survive across the shift.
struct RunTypography {
    let styles: [SpanStyle]
    let adjustsHeight: Bool
    let adjustsSpacing: Bool
    let adjustsFont: Bool
    let tracked: Bool
    private let zeroSize: [Range<Int>]

    init(text: String, spans: [TextSpan]?, style: TextStyle, tracked: Bool? = nil) {
        self.tracked = tracked ?? (style.features.isEmpty || ShapingFeatures(css: style.features).tracked)
        var invisible: [Range<Int>] = []
        if let spans {
            var start = 0
            for span in spans {
                let end = start + span.text.utf8.count
                if start < end, (span.size ?? style.size) <= 0 { invisible.append(start..<end) }
                start = end
            }
        }
        zeroSize = invisible
        let all = TextSpan.spanStyles(in: spans) + style.spanStyles
        styles = all.isEmpty ? [] : SpanStyle.flatten(SpanStyle.sanitize(all, in: text))
        adjustsHeight = style.lineHeightMode != .relative ||
            styles.contains { $0.spanLineHeightMode != nil || ($0.spanBaselineOffset ?? 0) != 0 }
        adjustsSpacing = styles.contains { $0.spanLetterSpacing != nil }
        adjustsFont = styles.contains { $0.spanFamily != nil || !$0.spanFeatures.isEmpty }
    }

    @inline(__always)
    func at(_ byte: Int) -> SpanStyle? {
        guard !styles.isEmpty else { return nil }
        let i = partitionPoint(styles) { $0.end <= byte }
        return i < styles.count && styles[i].start <= byte ? styles[i] : nil
    }

    @inline(__always)
    func spacing(_ byte: Int, _ character: Character, default fallback: Float) -> Float {
        let value: Float
        if adjustsSpacing, let override = at(byte)?.spanLetterSpacing { value = override }
        else if !zeroSize.isEmpty {
            let i = partitionPoint(zeroSize) { $0.upperBound <= byte }
            value = i < zeroSize.count && zeroSize[i].contains(byte) ? 0 : fallback
        } else { value = fallback }
        guard value != 0, !character.isASCII, character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else { return value }
        return Self.isFormatControl(scalar) ? 0 : value
    }

    /// Standalone, default-ignorable format controls do not advance under tracking.
    /// ZWJ and ZWNJ attach to their neighbors and must not split a cluster.
    static func isFormatControl(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00AD, 0x061C, 0x200B, 0x200E, 0x200F, 0x202A...0x202E,
             0x2060...0x2064, 0x2066...0x2069, 0xFEFF:
            return true
        default: return false
        }
    }

    func visit(_ range: Range<Int>, _ apply: (Range<Int>, SpanStyle?) -> Void) {
        var start = range.lowerBound
        var i = partitionPoint(styles) { $0.end <= start }
        while i < styles.count && styles[i].start < range.upperBound {
            let spec = styles[i]
            if start < spec.start { apply(start..<spec.start, nil); start = spec.start }
            let end = min(spec.end, range.upperBound)
            if start < end { apply(start..<end, spec) }
            start = end
            i += 1
        }
        if start < range.upperBound { apply(start..<range.upperBound, nil) }
    }
}

/// Signed device-pixel shift from the line's shared baseline. Positive is down.
/// Keep only nonzero shifts, in logical order, independent of bidi visual order.
struct RunBaseline: Equatable, Sendable {
    var range: Range<Int>
    var deltaPx: Float

    @inline(__always)
    static func offset(_ runs: [RunBaseline], at byte: Int) -> Float {
        guard !runs.isEmpty else { return 0 }
        let i = partitionPoint(runs) { $0.range.upperBound <= byte }
        return i < runs.count && runs[i].range.contains(byte) ? runs[i].deltaPx : 0
    }

    /// Split a decoration at baseline transitions and leave selection geometry continuous.
    static func fragments(_ range: Range<Int>, in runs: [Self]) -> [Self] {
        guard !range.isEmpty else { return [] }
        var out: [Self] = []
        var start = range.lowerBound
        var i = partitionPoint(runs) { $0.range.upperBound <= start }
        while i < runs.count && runs[i].range.lowerBound < range.upperBound {
            let run = runs[i]
            if start < run.range.lowerBound {
                out.append(Self(range: start..<run.range.lowerBound, deltaPx: 0))
                start = run.range.lowerBound
            }
            let end = min(range.upperBound, run.range.upperBound)
            if start < end { out.append(Self(range: start..<end, deltaPx: run.deltaPx)) }
            start = end
            i += 1
        }
        if start < range.upperBound { out.append(Self(range: start..<range.upperBound, deltaPx: 0)) }
        return out
    }

    static func append(_ run: Self, to out: inout [Self]) {
        guard run.deltaPx != 0, !run.range.isEmpty else { return }
        if let last = out.last, last.range.upperBound == run.range.lowerBound && last.deltaPx == run.deltaPx {
            out[out.count - 1].range = last.range.lowerBound..<run.range.upperBound
        } else {
            out.append(run)
        }
    }
}

/// Quantize each participating font box before unioning its over- and under-baseline
/// extents. Top-aligned runs then place their own baseline relative to the line top.
struct LineTypography {
    private var over: Float?
    private var under: Float?
    private var topHeight: Float = 0
    private var topRuns: [RunBaseline] = []
    private var shifted: [RunBaseline] = []
    private let mode: LineHeightMode
    private let linePx: Float
    private let scale: Float

    init(style: TextStyle, scale: Float) {
        mode = style.lineHeightMode
        linePx = style.resolvedLineHeight * scale
        self.scale = scale
    }

    mutating func add(range: Range<Int>, ascent: Float, descent: Float, relativePx: Float?,
                      overrides: RunTypography) {
        overrides.visit(range) { bytes, spec in
            let runMode = spec?.spanLineHeightMode ?? mode
            let height: Float
            switch runMode {
            case .relative: height = relativePx ?? linePx
            case .fontMetrics: height = max(0, ascent + descent)
            case .absolute, .topAligned: height = linePx
            }
            let authoredRise = (spec?.spanBaselineOffset ?? 0) * scale
            let rise = authoredRise.isFinite ? authoredRise : 0
            let box = InlineCodeBox.quantizedBox(ascentPx: ascent, descentPx: descent, lineHeightPx: height)
            if rise != 0 {
                shifted.append(RunBaseline(range: bytes, deltaPx: -rise))
                guard spec?.expandsLineHeight == true else { return }
            } else if runMode == .topAligned {
                topRuns.append(RunBaseline(range: bytes, deltaPx: box.over))
                topHeight = max(topHeight, height)
                return
            }
            over = max(over ?? -.infinity, box.over + rise)
            under = max(under ?? -.infinity, box.under - rise)
        }
    }

    struct Placement {
        let growth: (over: Float, under: Float)
        let baselines: [RunBaseline]
    }

    func place(strutOver: Float) -> Placement {
        // An empty line still carries the paragraph strut, even in FontMetrics mode.
        // The strut remains a floor when only a small/superscript child is present.
        let floor = mode == .fontMetrics && over != nil ? Float.zero : linePx
        let baseline: Float
        let height: Float
        if let over, let under {
            baseline = floor == 0 ? over : max(over, strutOver)
            height = max(topHeight, baseline + (floor == 0 ? under : max(under, floor - strutOver)))
        } else {
            baseline = strutOver
            height = max(topHeight, floor)
        }
        var positions: [RunBaseline] = []
        if !topRuns.isEmpty || !shifted.isEmpty {
            let ordered = topRuns.map { RunBaseline(range: $0.range, deltaPx: $0.deltaPx - baseline) } + shifted
            for run in ordered.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                RunBaseline.append(run, to: &positions)
            }
        }
        let extraOver = baseline - strutOver
        return Placement(growth: (extraOver, height - linePx - extraOver), baselines: positions)
    }
}

extension ShapedText {
    @inline(__always)
    func runBaselineDeltaPx(at byte: Int) -> Float {
        RunBaseline.offset(runBaselines, at: byte)
    }
}
