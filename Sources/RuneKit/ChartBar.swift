#if !RuneKitCoreOnly || RuneKitChart
import Foundation
import Rune

// MARK: - BarChart (`crates/rune-kit/src/chart/bar.rs`, upstream 34f4a980b)

/// Categories compared by one value each: upright bars over a value axis (the default), or
/// `horizontal()` rows of name, bar and value. Bars grow from zero, so negative values point
/// the other way. Non-finite values draw no bar (`rune_kit::BarChart`).
///
/// ```swift
/// BarChart<S>("langs")
///     .label("Files by language")
///     .bar("Rust", 412.0)
///     .bar("TypeScript", 180.0)
///     .bar("Markdown", 64.0)
///     .horizontal()
///     .build(k)
/// ```
public struct BarChart<State> {
    public var key: String
    internal var labelText: String?
    internal var barList: [(String, Float)] = []
    internal var isHorizontal: Bool = false
    internal var rangeValue: (Float, Float)?
    internal var heightValue: Float = 160.0
    internal var colorValue: Color?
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
    public func label(_ l: String) -> BarChart<State> {
        var copy = self; copy.labelText = kitNonblank(l); return copy
    }

    /// Adds a category and its value.
    public func bar(_ name: String, _ value: Float) -> BarChart<State> {
        var copy = self; copy.barList.append((name, value)); return copy
    }

    /// Adds categories and their values.
    public func bars<S: Sequence, T: StringProtocol>(_ bars: S) -> BarChart<State> where S.Element == (T, Float) {
        var copy = self; copy.barList.append(contentsOf: bars.map { (String($0.0), $0.1) }); return copy
    }

    /// One row per category: its name, its bar growing to the right and its value at the end.
    public func horizontal() -> BarChart<State> {
        var copy = self; copy.isHorizontal = true; return copy
    }

    /// The value axis's ends; by default the data's, taking in zero and rounded out.
    public func range(_ lo: Float, _ hi: Float) -> BarChart<State> {
        var copy = self; copy.rangeValue = (lo, hi); return copy
    }

    /// Upright: the plot's height in points (160 by default). Horizontal: ignored, each row
    /// is a label line tall.
    public func height(_ h: Float) -> BarChart<State> {
        var copy = self; copy.heightValue = Float.maximum(h, 1.0); return copy
    }

    /// The bars' colour; the theme's accent by default.
    public func color(_ c: Color) -> BarChart<State> {
        var copy = self; copy.colorValue = c; return copy
    }

    /// How ticks, values and the readout write values (two decimals at most by default).
    public func format(_ f: @escaping (Float) -> String) -> BarChart<State> {
        var copy = self; copy.formatFn = f; return copy
    }

    /// The category under the pointer, from `onHover`: the others dim and, upright, its name
    /// and value read out above the plot.
    public func hovered(_ i: Int?) -> BarChart<State> {
        var copy = self; copy.hoveredIndex = i; return copy
    }

    /// Called with the category the pointer enters, and `nil` when it leaves the chart.
    public func onHover(_ f: @escaping (inout State, Int?) -> Void) -> BarChart<State> {
        var copy = self; copy.hoverFn = chartHover(f); return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let ink = colorValue ?? chartSeriesColor(k, 0)
        let hovered = hoveredIndex.flatMap { $0 >= 0 && $0 < barList.count ? $0 : nil }
        let tint: (Int) -> Color = { i in
            if let h = hovered, h != i { return ink.alpha(ink.a * 0.45) }
            return ink
        }
        let scale = ChartScale(barList.lazy.map { $0.1 }, range: rangeValue)
        var root: El<State> = col().key(key).role(.group).wFull().gap(6.0)
        if let l = labelText {
            root = root.label(l)
        }
        if isHorizontal {
            return root.child(rows(k, scale, tint))
        }
        let n = barList.count
        let zero = (1.0 - scale.frac(0.0)) * chartView
        let half = 0.35 * chartView / Float(max(n, 1))
        var marks = Shape()
        for (i, (_, v)) in barList.enumerated() {
            if !v.isFinite { continue }
            let x = chartBandX(i, n)
            let y = (1.0 - scale.frac(v)) * chartView
            marks = marks.fill([[x - half, zero], [x + half, zero], [x + half, y], [x - half, y]], color: tint(i))
        }
        if hoverFn != nil || hovered != nil {
            var head: El<State> = row().key("readout").h(k.textSize(16)).gap(6.0).centerY()
            if let i = hovered {
                let (name, v) = barList[i]
                head = head
                    .child(text(name).font(chartLabelFont(k)).color(k.c.textWeak).singleLine())
                    .child(text(chartShow(formatFn, v)).font(chartLabelFont(k)).color(k.c.textBase).singleLine())
            }
            root = root.child(head)
        }
        let format = formatFn
        let frame = ChartFrame<State>(
            key: key,
            scale: scale,
            labels: barList.map { $0.0 },
            items: barList.map { "\($0.0): \(chartShow(format, $0.1))" },
            bands: n,
            height: heightValue,
            format: formatFn,
            hover: hoverFn
        )
        return root.child(frame.build(k, marks: marks))
    }

    /// Horizontal bars: a name column, the bars from a shared zero, and each value at its row's end.
    internal func rows(_ k: Kit, _ scale: ChartScale, _ tint: (Int) -> Color) -> El<State> {
        let font = chartLabelFont(k)
        let lh = chartLineHeight(font)
        let zero = scale.frac(0.0) * chartView
        var names: El<State> = col().key("names").gap(4.0).a11yHidden()
        var bars: El<State> = col().key("bands").role(.list).grow(1.0).minW(0.0).gap(4.0)
        for (i, (name, v)) in barList.enumerated() {
            names = names.child(text(name).font(font).color(k.c.textWeak).singleLine().h(lh))
            var shape = Shape()
            if v.isFinite {
                let x = scale.frac(v) * chartView
                shape = shape.fill([[zero, 15.0], [x, 15.0], [x, 85.0], [zero, 85.0]], color: tint(i))
            }
            let value = chartShow(formatFn, v)
            var line: El<State> = row()
                .key("\(key)-band-\(i)")
                .role(.listItem)
                .label("\(name): \(value)")
                .positionInSet(i + 1, size: barList.count)
                .h(lh)
                .gap(6.0)
                .centerY()
                .child(canvas(shape.viewBox(chartView, chartView)).grow(1.0).minW(0.0).hFull().a11yHidden())
                .child(text(value).font(font).color(k.c.textBase).singleLine().a11yHidden())
            if let h = hoverFn {
                line = h(line, i)
            }
            bars = bars.child(line)
        }
        var body: El<State> = row()
            .key("\(key)-plot")
            .wFull()
            .gap(8.0)
            .itemsStart()
            .child(names)
            .child(bars)
        if let h = hoverFn {
            body = h(body, nil)
        }
        return body
    }
}
#endif
