#if !RuneKitCoreOnly || RuneKitChart
import Rune

/// A chart reports the width of its plot after the y-axis has taken its
/// space. Keep that measurement local to the window that produced it.
internal struct ChartPlotWidths {
    private var widths: [KitSourceKey: Float] = [:]

    static func slot() -> RuntimeSlot<Self> {
        runtimeSlot(Self.init, rest: { cache, _ in cache = Self() })
    }

    func width(for key: String) -> Float? { widths[KitSourceKey(key)] }

    mutating func update(_ key: String, width: Float) -> Bool {
        guard width.isFinite && width > 0 else { return false }
        let name = KitSourceKey(key)
        if let previous = widths[name] {
            if abs(previous - width) <= 0.5 { return false }
        } else if widths.count >= 512 {
            widths.removeAll(keepingCapacity: true)
        }
        widths[name] = width
        return true
    }
}

internal struct ChartLabel: Equatable, Sendable {
    enum Alignment: Equatable, Sendable { case start, center, end }
    let index: Int
    let alignment: Alignment

    static let defaultLimit = 12
    static let minimumGap: Float = 8

    /// The first and last labels get extra room on the inside edge when
    /// centering them within their own bands would overhang the plot.
    static func span(
        _ index: Int, bands: Int, width: Float, plot: Float
    ) -> (alignment: Alignment, start: Float, end: Float) {
        let band = plot / Float(max(1, bands))
        let width = width.isFinite ? max(0, width) : 0
        if bands > 1 && width > band {
            if index == 0 { return (.start, 0, width) }
            if index == bands - 1 { return (.end, plot - width, plot) }
        }
        let center = (Float(index) + 0.5) * band
        return (.center, center - width * 0.5, center + width * 0.5)
    }

    /// Select regularly spaced labels, with a preference for including
    /// both endpoints when the chart only has room for two labels.
    static func plan(
        bands: Int, widths rawWidths: [Float?], plot: Float?, limit: Int? = nil, gap: Float = minimumGap
    ) -> [Self] {
        let cap = limit ?? defaultLimit
        guard bands > 0, cap > 0 else { return [] }
        let widths = rawWidths.prefix(bands)
        guard let first = widths.firstIndex(where: { $0 != nil }),
              let last = widths.lastIndex(where: { $0 != nil }) else { return [] }
        let minimumStride = chartLabelStride(bands, cap)
        guard let plot, plot.isFinite, plot > 0 else {
            let estimate = stride(from: 0, to: widths.count, by: minimumStride).compactMap { i in
                widths[i] == nil ? nil : Self(index: i, alignment: .center)
            }
            return estimate.isEmpty ? [Self(index: first, alignment: .center)] : estimate
        }

        func measured(_ i: Int) -> (alignment: Alignment, start: Float, end: Float) {
            span(i, bands: bands, width: widths[i] ?? 0, plot: plot)
        }
        let firstSpan = measured(first)
        let start = Self(index: first, alignment: firstSpan.alignment)
        if first == last || cap == 1 { return [start] }

        let gap = gap.isFinite ? max(0, gap) : 0
        // Preserve f32 addition order at exactly fitting label boundaries.
        func requiredStart(after edge: Float) -> Float { edge + gap - 0.001 }
        let band = plot / Float(bands)
        func strideForWidth(_ width: Float) -> Int {
            let proposed = (max(0, requiredStart(after: width)) / band).rounded(.up)
            return proposed >= Float(bands) ? bands : max(1, Int(proposed))
        }

        var step = minimumStride
        if widths.count == bands, band > 0 {
            var narrowest: Float = .infinity
            var complete = true
            for width in widths {
                guard let width else { complete = false; break }
                if width.isFinite { narrowest = min(narrowest, max(0, width)) }
            }
            if complete && narrowest.isFinite { step = max(step, strideForWidth(narrowest)) }
        }

        var placed: [Self] = []
        placed.reserveCapacity(min(cap, (widths.count - 1) / step + 1))
        func fits(_ step: Int) -> Bool {
            placed.removeAll(keepingCapacity: true)
            var previous: Float?
            for i in stride(from: 0, to: widths.count, by: step) where widths[i] != nil {
                let span = measured(i)
                if let previous {
                    if span.start < requiredStart(after: previous) { return false }
                    if i < bands - 1 && span.end > plot + 0.5 { return false }
                }
                if placed.count >= cap { return false }
                placed.append(Self(index: i, alignment: span.alignment))
                previous = span.end
            }
            return true
        }

        // A conservative jump from the widest label caps the search cost
        // on large inputs with very uneven label widths.
        var probes = 0
        while !fits(step) {
            guard step < bands else { placed.removeAll(); break }
            step += 1
            probes += 1
            if probes == 64 && band > 0 {
                let widest = widths.reduce(Float(0)) { best, width in
                    guard let width, width.isFinite else { return best }
                    return max(best, width)
                }
                step = max(step, strideForWidth(1.5 * widest))
            }
        }
        if placed.isEmpty { placed.append(start) }
        let endSpan = measured(last)
        let end = Self(index: last, alignment: endSpan.alignment)
        if placed.count <= 2 {
            if (first == 0 || firstSpan.start >= -0.5),
               (last == bands - 1 || endSpan.end <= plot + 0.5),
               endSpan.start >= requiredStart(after: firstSpan.end) {
                return [start, end]
            }
        } else if placed.count < cap, last == bands - 1, let previous = placed.last?.index,
                  previous < last, last - previous >= step - step / 3,
                  endSpan.start >= requiredStart(after: measured(previous).end) {
            placed.append(end)
        }
        return placed
    }
}

extension ChartFrame {
    /// Changes in measured width only trigger another view pass when the
    /// selected labels or their alignment would actually change.
    internal func fittedPlot(_ plot: El<State>, kit: Kit, font: TextStyle) -> El<State> {
        var body: El<State> = col().grow(1).minW(0)
        if maxXLabels == 0 { return body.child(plot) }

        let bands = self.bands, key = self.key, limit = maxXLabels
        let widths: [Float?] = labels.prefix(bands).map { words in
            words.isEmpty ? nil : TextMeasure.measure(words, style: font).x
        }
        let slot = widths.contains { $0 != nil } ? ChartPlotWidths.slot() : nil
        let width = slot?.value.width(for: key)
        let plan = ChartLabel.plan(bands: bands, widths: widths, plot: width, limit: limit)

        if bands > 1, let slot {
            body = body.child(plot.onLayoutAny { rect, tx in
                if !slot.value.update(key, width: rect[2]) ||
                    ChartLabel.plan(bands: bands, widths: widths, plot: rect[2], limit: limit) == plan {
                    tx.liveOnly()
                }
            })
        } else {
            body = body.child(plot)
        }

        var axis: El<State> = row().key("x-axis").wFull().pt(4).a11yHidden()
        if !plan.isEmpty { axis = axis.minH(chartLineHeight(font)) }
        let fraction = 1 / Float(max(1, bands))
        var cursor = 0
        for index in 0..<bands {
            var cell: El<State> = row().wFrac(fraction).minW(0)
            if cursor < plan.count && plan[cursor].index == index {
                switch plan[cursor].alignment {
                case .start: cell = cell.justifyStart()
                case .center: cell = cell.justifyCenter()
                case .end: cell = cell.justifyEnd()
                }
                cursor += 1
                cell = cell.child(text(labels[index]).key("\(key)-x-\(index)")
                    .font(font).color(kit.c.textWeak).singleLine().shrink(0))
            }
            axis = axis.child(cell)
        }
        return body.child(axis)
    }
}
#endif
