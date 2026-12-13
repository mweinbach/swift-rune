#if !RuneKitCoreOnly || RuneKitChart
import Foundation
import Rune

// MARK: - LineChart (`crates/rune-kit/src/chart/line.rs`, upstream 34f4a980b)

/// One line of a `LineChart` (`chart::line::Series`).
internal struct ChartSeries: Sendable, Equatable {
    var name: String
    var values: [Float]
    var color: Color?
}

/// One or more series of values over shared x labels (days, runs, versions), each drawn as a
/// line through the centres of equal x bands, with value ticks on the left and the labels under
/// their bands. A non-finite value (`Float.nan`) leaves a gap in its line (`rune_kit::LineChart`).
///
/// ```swift
/// LineChart<S>("cpu")
///     .label("CPU and memory")
///     .labels(["Mon", "Tue", "Wed", "Thu", "Fri"])
///     .series("CPU", [12.0, 30.0, 22.0, 41.0, 35.0])
///     .series("Memory", [40.0, 42.0, 45.0, 44.0, 50.0])
///     .format { String(format: "%.0f%%", $0) }
///     .hovered(s.hover)
///     .onHover { s, i in s.hover = i }
///     .build(k)
/// ```
public struct LineChart<State> {
    public var key: String
    internal var labelText: String?
    internal var xLabels: [String] = []
    internal var maxXLabels: Int?
    internal var seriesList: [ChartSeries] = []
    internal var rangeValue: (Float, Float)?
    internal var heightValue: Float = 160.0
    internal var widthValue: Float = 2.0
    internal var formatFn: ChartFormat = chartPlain
    internal var hoveredIndex: Int?
    internal var hoverFn: ChartHover<State>?

    /// `key` names the chart's elements; give each chart on screen its own.
    public init(_ key: String) {
        self.key = key
    }

    /// `key` names the chart's elements; give each chart on screen its own.
    public init(key: String) {
        self.key = key
    }

    /// The accessible name (what the chart shows).
    public func label(_ l: String) -> LineChart<State> {
        var copy = self; copy.labelText = kitNonblank(l); return copy
    }

    /// Limit the number of x-axis labels. The default is 12, reduced as needed to
    /// fit the plot. Zero hides the axis and leaves every data point interactive.
    public func maxXLabels(_ limit: Int) -> Self {
        var copy = self
        copy.maxXLabels = max(0, limit)
        return copy
    }

    /// The x labels, one per value; the series' longest sets how many bands there are.
    public func labels<S: Sequence>(_ labels: S) -> LineChart<State> where S.Element: StringProtocol {
        var copy = self; copy.xLabels = labels.map { String($0) }; return copy
    }

    /// Adds a series in the next theme colour.
    public func series(_ name: String, _ values: [Float]) -> LineChart<State> {
        var copy = self; copy.seriesList.append(ChartSeries(name: name, values: values, color: nil)); return copy
    }

    /// Adds a series in its own colour.
    public func seriesColored(_ name: String, _ values: [Float], _ color: Color) -> LineChart<State> {
        var copy = self; copy.seriesList.append(ChartSeries(name: name, values: values, color: color)); return copy
    }

    /// The value axis's ends; by default the data's, taking in zero and rounded out.
    public func range(_ lo: Float, _ hi: Float) -> LineChart<State> {
        var copy = self; copy.rangeValue = (lo, hi); return copy
    }

    /// The plot's height in points (160 by default); the chart fills its width.
    public func height(_ h: Float) -> LineChart<State> {
        var copy = self; copy.heightValue = Float.maximum(h, 1.0); return copy
    }

    /// The lines' width in points (2 by default).
    public func lineWidth(_ w: Float) -> LineChart<State> {
        var copy = self; copy.widthValue = w; return copy
    }

    /// How ticks and the readout write values (two decimals at most by default).
    public func format(_ f: @escaping (Float) -> String) -> LineChart<State> {
        var copy = self; copy.formatFn = f; return copy
    }

    /// The x index under the pointer, from `onHover`: draws a guide, marks each series' point
    /// and reads their values out above the plot.
    public func hovered(_ i: Int?) -> LineChart<State> {
        var copy = self; copy.hoveredIndex = i; return copy
    }

    /// Called with the x index the pointer enters, and `nil` when it leaves the plot.
    public func onHover(_ f: @escaping (inout State, Int?) -> Void) -> LineChart<State> {
        var copy = self; copy.hoverFn = chartHover(f); return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let n = max(seriesList.map { $0.values.count }.max() ?? 0, xLabels.count)
        let scale = ChartScale(seriesList.lazy.flatMap { $0.values }, range: rangeValue)
        func color(_ i: Int, _ s: ChartSeries) -> Color { s.color ?? chartSeriesColor(k, i) }
        let hovered = hoveredIndex.flatMap { $0 >= 0 && $0 < n ? $0 : nil }
        func y(_ v: Float) -> Float { (1.0 - scale.frac(v)) * chartView }
        var marks = Shape()
        if let i = hovered {
            let x = chartBandX(i, n)
            marks = marks.line([x, 0.0], [x, chartView], width: 1.0, cap: .butt, color: k.c.borderBase)
        }
        for (si, s) in seriesList.enumerated() {
            let ink = color(si, s)
            for run in chartRuns(s.values) {
                let pts: [[Float]] = run.map { [chartBandX($0.0, n), y($0.1)] }
                marks = pts.count == 1
                    ? chartDot(marks, pts[0], widthValue * 2.0, ink)
                    : marks.stroke(pts, width: widthValue, color: ink)
            }
            if let i = hovered, i < s.values.count, s.values[i].isFinite {
                marks = chartDot(marks, [chartBandX(i, n), y(s.values[i])], widthValue * 3.5, ink)
            }
        }

        var root: El<State> = col().key(key).role(.group).wFull().gap(6.0)
        if let l = labelText {
            root = root.label(l)
        }
        // The readout replaces the legend while hovered, so the plot doesn't move.
        let header = seriesList.count > 1 || hoverFn != nil || hovered != nil
        if header {
            var head: El<State> = row().key("readout").h(k.textSize(16)).gap(12.0).centerY().minW(0.0)
            if let i = hovered, i < xLabels.count {
                head = head.child(text(xLabels[i]).font(chartLabelFont(k)).color(k.c.textWeak).singleLine())
            }
            for (si, s) in seriesList.enumerated() {
                let words: String
                if let i = hovered {
                    words = "\(s.name) \(value(s, i))"
                } else if seriesList.count > 1 {
                    words = s.name
                } else {
                    continue
                }
                head = head.child(chartKeyItem(k, color(si, s), words))
            }
            root = root.child(head)
        }
        let frame = ChartFrame<State>(
            key: key,
            scale: scale,
            labels: xLabels,
            items: (0..<n).map { item($0) },
            bands: n,
            height: heightValue,
            format: formatFn,
            hover: hoverFn,
            maxXLabels: maxXLabels,
            autoFitX: true
        )
        return root.child(frame.build(k, marks: marks))
    }

    /// Series `s`'s value at `i`, a dash where it has none.
    internal func value(_ s: ChartSeries, _ i: Int) -> String {
        chartShow(formatFn, i >= 0 && i < s.values.count ? s.values[i] : .nan)
    }

    /// What assistive technology reads for band `i`: `Tue: CPU 30%, Memory 42%`.
    internal func item(_ i: Int) -> String {
        var item = i < xLabels.count ? xLabels[i] : String(i + 1)
        item.reserveCapacity(32 + seriesList.count * 16)
        item += ": "
        for (index, series) in seriesList.enumerated() {
            if index > 0 { item += ", " }
            item += series.name
            item += " "
            item += value(series, i)
        }
        return item
    }
}

/// A round dot `d` points across at `at` (a zero-length round-capped stroke) (`line::dot`).
internal func chartDot(_ s: Shape, _ at: [Float], _ d: Float, _ ink: Color) -> Shape {
    s.line(at, [at[0] + 1e-3, at[1]], width: d, cap: .round, color: ink)
}

/// The runs of consecutive finite values, with their indices (`line::runs`).
internal func chartRuns(_ values: [Float]) -> [[(Int, Float)]] {
    var out: [[(Int, Float)]] = []
    var cur: [(Int, Float)] = []
    for (i, v) in values.enumerated() {
        if v.isFinite {
            cur.append((i, v))
        } else if !cur.isEmpty {
            out.append(cur)
            cur = []
        }
    }
    if !cur.isEmpty { out.append(cur) }
    return out
}
#endif
