#if !RuneKitCoreOnly || RuneKitChart
import Foundation
import Rune

// MARK: - Data charts (`crates/rune-kit/src/chart/mod.rs`, upstream 34f4a980b)
//
// Data charts drawn from app values: `LineChart` (one or more series over shared x labels)
// and `BarChart` (categories, upright or on their side).
//
// Charts read only kit tokens, so they follow the theme's light and dark palettes: series take
// the accent and then the status colours in turn, gridlines `borderWeak`, labels `textWeak`.
// Points sit at the centres of equal x bands, which also serve as hover targets. Hover is the
// app's state, as a `Tooltip`'s `open` is: pass it back with `.hovered(i)` and update it from
// `.onHover { s, i in .. }`; the chart then draws a guide and a readout of that index.

/// Attaches the app's hover handler to a band (`i`, on entry) or to the plot (`nil`, on
/// leaving it) (`chart::Hover`).
internal typealias ChartHover<State> = (El<State>, Int?) -> El<State>

/// Formats a value for axis ticks and readouts (`chart::Format`).
internal typealias ChartFormat = (Float) -> String

/// `chart::hover`: a band reports its index once when the pointer enters it; the plot reports
/// `nil` when the pointer leaves it.
internal func chartHover<State>(_ f: @escaping (inout State, Int?) -> Void) -> ChartHover<State> {
    { e, at in
        if let i = at {
            // Rust `on_hover` runs once on entry; Swift `onHover` also reports the exit.
            return e.onHover { s, inside, _ in
                if inside { f(&s, i) }
            }
        }
        return e.onHoverChange { s, inside, _ in
            if !inside { f(&s, nil) }
        }
    }
}

/// A round step near `raw`: 1, 2 or 5 times a power of ten (`chart::nice`).
internal func chartNice(_ raw: Float) -> Float {
    let p = powf(10.0, floorf(log10f(max(raw, 1e-9))))
    let m = raw / p
    let k: Float
    if m <= 1.0 {
        k = 1.0
    } else if m <= 2.0 {
        k = 2.0
    } else if m <= 5.0 {
        k = 5.0
    } else {
        k = 10.0
    }
    return p * k
}

/// A value axis: its ends, rounded out to whole steps and taking in zero, and the ticks between
/// (`chart::Scale`).
internal struct ChartScale: Sendable, Equatable {
    var lo: Float
    var hi: Float
    var ticks: [Float]

    /// The scale over the finite `values` (zero and one when there are none), or over `range`.
    init<S: Sequence>(_ values: S, range: (Float, Float)?) where S.Element == Float {
        let lo: Float
        let hi: Float
        let step: Float
        if let r = range, r.0.isFinite, r.1.isFinite, r.0 != r.1 {
            lo = min(r.0, r.1)
            hi = max(r.0, r.1)
            step = chartNice((hi - lo) / 4.0)
        } else {
            var dataLo: Float = 0.0
            var dataHi: Float = 0.0
            for v in values where v.isFinite {
                dataLo = min(dataLo, v)
                dataHi = max(dataHi, v)
            }
            if dataHi - dataLo < 1e-9 { dataHi = dataLo + 1.0 }
            step = chartNice((dataHi - dataLo) / 4.0)
            lo = (dataLo / step).rounded(.down) * step
            hi = (dataHi / step).rounded(.up) * step
        }
        let first = (lo / step - 1e-3).rounded(.up)
        var ticks: [Float] = []
        for k in 0..<12 {
            let t = (first + Float(k)) * step
            if !(t <= hi + step * 1e-3) { break }
            ticks.append(abs(t) < step * 1e-3 ? 0.0 : t)
        }
        self.lo = lo
        self.hi = hi
        self.ticks = ticks
    }

    /// Where `v` falls between the ends, 0 at `lo` and 1 at `hi` (clamped).
    func frac(_ v: Float) -> Float {
        let f = (v - lo) / (hi - lo)
        return min(max(f, 0.0), 1.0)
    }
}

/// Series `i`'s colour: the accent, then success, warning, danger and info, then round again
/// (`chart::series_color`).
internal func chartSeriesColor(_ k: Kit, _ i: Int) -> Color {
    let c = k.c
    return [c.iconAccent, c.success.icon, c.warning.icon, c.danger.icon, c.info.icon][i % 5]
}

/// Up to two decimals, without trailing zeros (`1.5`, `20`, `-0.25`) (`chart::plain`).
internal func chartPlain(_ v: Float) -> String {
    if !v.isFinite { return "–" }
    var s = String(format: "%.2f", Double(v))
    while s.hasSuffix("0") { s.removeLast() }
    while s.hasSuffix(".") { s.removeLast() }
    return s == "-0" ? "0" : s
}

/// `v` through the app's format, or a dash for a gap (a non-finite value), which no format sees
/// (`chart::show`).
internal func chartShow(_ format: ChartFormat, _ v: Float) -> String {
    v.isFinite ? format(v) : "–"
}

/// `chart::label_font`: the kit's small text on a 16pt line, with tabular figures.
internal func chartLabelFont(_ k: Kit) -> TextStyle {
    let t = k.ty.small.lh(k.textSize(16))
    return t.features.isEmpty ? t.features("'tnum' 1") : t
}

/// Every how many bands an x label shows, so at most `max` of `n` do (`chart::label_stride`).
internal func chartLabelStride(_ n: Int, _ maxLabels: Int) -> Int {
    let m = max(maxLabels, 1)
    return (max(1, n) - 1) / m + 1
}

/// The line height of a chart label font (`TextStyle::line_height`).
internal func chartLineHeight(_ font: TextStyle) -> Float {
    font.lineHeight ?? font.linePx()
}

/// A coloured key and its text: `● name` or `● name value` (`chart::key_item`).
internal func chartKeyItem<State>(_ k: Kit, _ color: Color, _ words: String) -> El<State> {
    row()
        .gap(4.0)
        .centerY()
        .child(el().size(8.0, 8.0).rounded(2.0).bg(color).a11yHidden())
        .child(text(words).font(chartLabelFont(k)).color(k.c.textBase).singleLine())
}

/// The plot's coordinates: `[0, 100]` both ways, y down (`chart::VIEW`).
internal let chartView: Float = 100.0

/// The x of band `i`'s centre in `chartView` units (`chart::band_x`).
internal func chartBandX(_ i: Int, _ n: Int) -> Float {
    (Float(i) + 0.5) / Float(max(n, 1)) * chartView
}

/// The frame shared by line and upright bar charts: y ticks on the left, gridlines and `marks`
/// in the plot, x labels under their bands, and a band per x label. Assistive technology reads
/// the bands as a list whose items say their label and values (`items`); with a hover handler
/// they are also the hover targets (`chart::Frame`).
internal struct ChartFrame<State> {
    var key: String
    var scale: ChartScale
    var labels: [String]
    var items: [String]
    var bands: Int
    var height: Float
    var format: ChartFormat
    var hover: ChartHover<State>?
    var maxXLabels: Int? = nil
    var autoFitX: Bool = false

    func build(_ k: Kit, marks: Shape) -> El<State> {
        let c = k.c
        let font = chartLabelFont(k)
        let lh = chartLineHeight(font)
        let s = scale
        var grid = Shape()
        for t in s.ticks {
            let y = (1.0 - s.frac(t)) * chartView
            let ink = (t == 0.0 && s.lo < 0.0) ? c.borderBase : c.borderWeak
            grid = grid.line([0.0, y], [chartView, y], width: 1.0, cap: .butt, color: ink)
        }
        // Each label is a line tall and centred on its gridline: the column starts half a line
        // above the plot, and fixed spacers put each label's top at its line's height.
        var axis: El<State> = col()
            .key("y-axis")
            .h(height + lh)
            .offset(0.0, -lh / 2.0)
            .mr(6.0)
            .itemsEnd()
            .a11yHidden()
        var top: Float = 0.0
        for (i, t) in s.ticks.reversed().enumerated() {
            let at = (1.0 - s.frac(t)) * height
            axis = axis.child(el().h(max(at - top, 0.0)))
            axis = axis.child(
                text(format(t)).key("y-\(i)").font(font).color(c.textWeak).singleLine().h(lh)
            )
            top = max(at, top) + lh
        }
        var plot: El<State> = el()
            .key("\(key)-plot")
            .wFull()
            .h(height)
            .child(
                canvas(grid.viewBox(chartView, chartView)).key("grid").absolute(x: 0.0, y: 0.0)
                    .wFull().hFull().a11yHidden()
            )
            .child(
                canvas(marks.viewBox(chartView, chartView)).key("marks").absolute(x: 0.0, y: 0.0)
                    .wFull().hFull().a11yHidden()
            )
        let n = max(bands, 1)
        var hits: El<State> = row().key("bands").role(.list).absolute(x: 0.0, y: 0.0).wFull().hFull()
        for (i, item) in items.enumerated() {
            let band: El<State> = el()
                .key("\(key)-band-\(i)")
                .role(.listItem)
                .label(item)
                .positionInSet(i + 1, size: bands)
                .wFrac(1.0 / Float(n))
                .hFull()
            hits = hits.child(hover.map { $0(band, i) } ?? band)
        }
        plot = plot.child(hits)
        if let h = hover {
            plot = h(plot, nil)
        }
        if autoFitX {
            return row().key("frame").wFull().itemsStart()
                .child(axis).child(fittedPlot(plot, kit: k, font: font))
        }
        let stride = chartLabelStride(bands, ChartLabel.defaultLimit)
        var xs: El<State> = row().key("x-axis").wFull().pt(4.0).a11yHidden()
        for i in 0..<bands {
            let words = i % stride == 0 ? (i < labels.count ? labels[i] : "") : ""
            xs = xs.child(
                row()
                    .wFrac(1.0 / Float(n))
                    .justifyCenter()
                    .child(text(words).font(font).color(c.textWeak).singleLine())
            )
        }
        return row()
            .key("frame")
            .wFull()
            .itemsStart()
            .child(axis)
            .child(col().grow(1.0).minW(0.0).child(plot).child(xs))
    }
}
#endif
