/// How the wrapped lines of a label flow across columns.
public enum ColumnPolicy: Sendable, Hashable {
    /// Minimize the height of the tallest column, filling earlier tracks first.
    case balanced
    /// Fill each track to the supplied height. Keep overflow in the last track.
    case sequential
}

public struct TextColumns: Sendable, Hashable {
    public static let single = TextColumns(1, 0)
    public static let `default` = single
    public let count: Int
    public let gap: Float
    public private(set) var columnPolicy: ColumnPolicy
    public var isActive: Bool { count > 1 }

    public init(_ count: Int, _ gap: Float, policy: ColumnPolicy = .balanced) {
        self.count = min(Int(UInt16.max), max(1, count))
        self.gap = count > 1 && gap.isFinite && gap > 0 ? gap : 0
        self.columnPolicy = count > 1 ? policy : .balanced
    }

    public init(count: Int, gap: Float, policy: ColumnPolicy = .balanced) {
        self.init(count, gap, policy: policy)
    }

    public static func new(_ count: Int, _ gap: Float) -> Self { Self(count, gap) }

    public func policy(_ policy: ColumnPolicy) -> Self {
        guard isActive else { return self }
        var result = self
        result.columnPolicy = policy
        return result
    }

    public func hashBits() -> (UInt16, UInt32, UInt8) {
        (UInt16(count), gap.bitPattern, columnPolicy == .balanced ? 0 : 1)
    }
}

public extension TextStyle {
    /// Text flows across equal-width tracks. Gaps use logical points.
    var textColumns: TextColumns {
        get { _ext.value.textColumns }
        set {
            if newValue != textColumns { _ext.modify { $0.textColumns = newValue } }
        }
    }

    internal var columnHeight: Float? {
        get { _ext.value.columnHeight }
        set {
            if newValue != columnHeight { _ext.modify { $0.columnHeight = newValue } }
        }
    }
}

public extension El {
    /// Balance wrapped label text across equal-width columns.
    func textColumns(_ count: Int, _ gap: Float) -> Self {
        textColumnsWith(count, gap, .balanced)
    }

    func textColumns(_ count: Int, gap: Float, policy: ColumnPolicy = .balanced) -> Self {
        textColumnsWith(count, gap, policy)
    }

    func textColumnsWith(_ count: Int, _ gap: Float, _ policy: ColumnPolicy) -> Self {
        var copy = self
        copy.setTextColumns(TextColumns(count, gap, policy: policy))
        return copy
    }

    @discardableResult
    mutating func setTextColumns(_ config: TextColumns) -> Self {
        guard !hasEditLens, plainText != nil || richSpans != nil || liveText != nil else { return self }
        if config.isActive {
            textStyle.wrap = .wrap
            if isTruncateFadeEnabled { isTruncateFadeEnabled = false }
        }
        textStyle.textColumns = config
        return self
    }
}

/// One track of a single text layout. Coordinates are device pixels and
/// ranges refer to reading order, including for right-to-left text.
public struct ColumnSlice: Sendable, Hashable {
    public let lines: Range<Int>
    public let x: Float
    public let yOffset: Float
    public let colWidth: Float
    public let height: Float
    public let byteRange: Range<Int>
}

/// Shape once at the column width and move only whole lines. The underlying
/// layout keeps its original byte indices and bidi ordering.
public final class ColumnLayout: Sendable {
    public let layout: ShapedText
    public let columns: [ColumnSlice]
    public let config: TextColumns
    public let colWidth: Float
    public let gapPx: Float
    public let width: Float
    public let fullWidth: Float
    public let height: Float
    public let isRTL: Bool
    public let scale: Float

    public var columnCount: Int { columns.count }

    public static func columnWidthFor(_ maxWidth: Float?, config: TextColumns, scale: Float) -> Float? {
        guard let w = maxWidth, config.isActive else { return maxWidth }
        let n = Float(config.count)
        return max(0, (w - config.gap * scale * (n - 1)) / n)
    }

    public init(
        layout: ShapedText, config: TextColumns, scale requestedScale: Float,
        maxWidth: Float? = nil, maxHeight: Float? = nil, maxLines: Int = 0
    ) {
        let scale = requestedScale > 0 && requestedScale.isFinite ? requestedScale : 1
        self.scale = scale
        self.layout = layout
        self.config = config
        let count = config.count
        let rtl = layout.primaryIsRTL
        isRTL = rtl
        gapPx = config.gap * scale
        let gutters = gapPx * Float(count - 1)
        let hasContent = !layout.drawnText.isEmpty || !layout.inlineIcons.isEmpty || !layout.pillChips.isEmpty
        let measured = hasContent ? layout.size.x * scale : 0
        let longest = hasContent ? max(measured, layout.lineAdvancesPx.lazy.map(\.widthPx).max() ?? 0) : 0
        let track = Self.columnWidthFor(maxWidth, config: config, scale: scale) ?? longest
        colWidth = track
        let visible = maxLines > 0 ? min(layout.lineCount, maxLines) : layout.lineCount
        let bounds = (0..<visible).map { i -> (Float, Float) in
            let top = layout.lineTopPt(i) * scale
            return (top, top + max(0, layout.lineBoxHeightPt(i) * scale))
        }
        let ranges: [Range<Int>]
        switch config.columnPolicy {
        case .balanced: ranges = Self.partitionBalanced(bounds, count: count)
        case .sequential: ranges = Self.partitionSequential(bounds, count: count, maxHeight: maxHeight)
        }
        var result = [ColumnSlice]()
        result.reserveCapacity(ranges.count)
        var maxHeightPx: Float = 0
        for (i, rows) in ranges.enumerated() {
            let top = bounds[rows.lowerBound].0
            let h = max(0, bounds[rows.upperBound - 1].1 - top)
            let x = Float(rtl ? count - 1 - i : i) * (track + gapPx)
            let start = layout.lineUTF8Range(at: rows.lowerBound).lowerBound
            let end = layout.lineUTF8Range(at: rows.upperBound - 1).upperBound
            result.append(ColumnSlice(lines: rows, x: x, yOffset: -top, colWidth: track,
                                      height: h, byteRange: start..<max(start, end)))
            maxHeightPx = max(maxHeightPx, h)
        }
        columns = result
        height = maxHeightPx
        // Multiplying the maximum ink width by the track count keeps
        // shrink-to-fit measurement stable on the following layout pass.
        width = result.isEmpty || (result.count == 1 && measured == 0) ? 0 : Float(count) * measured + gutters
        fullWidth = result.isEmpty || (result.count == 1 && longest == 0) ? 0 : Float(count) * max(track, longest) + gutters
    }

    public static func build(
        _ layout: ShapedText, config: TextColumns, scale: Float, maxWidth: Float? = nil,
        maxHeight: Float? = nil, maxLines: Int = 0
    ) -> ColumnLayout {
        ColumnLayout(layout: layout, config: config, scale: scale,
                     maxWidth: maxWidth, maxHeight: maxHeight, maxLines: maxLines)
    }

    public func columnForLine(_ line: Int) -> ColumnSlice? {
        var lo = 0
        var hi = columns.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if columns[mid].lines.upperBound <= line { lo = mid + 1 }
            else { hi = mid }
        }
        guard lo < columns.count, columns[lo].lines.contains(line) else { return nil }
        return columns[lo]
    }

    public func columnForByte(_ offset: Int, affinity: TextAffinity = .downstream) -> ColumnSlice? {
        let line = layout.lineIndex(forUTF8Offset: offset, affinity: affinity)
        return columnForLine(line) ?? columns.last
    }

    /// A gutter belongs to the nearer edge for caret hit tests. An exact
    /// tie resolves to the physically left column in either writing direction.
    public func columnForX(_ x: Float) -> ColumnSlice? {
        var nearest: ColumnSlice?
        var distance = Float.infinity
        for column in columns {
            let d = max(0, column.x - x, x - column.x - column.colWidth)
            if d == 0 { return column }
            if d < distance || (d == distance && column.x < (nearest?.x ?? .infinity)) {
                nearest = column
                distance = d
            }
        }
        return nearest
    }

    internal static func partitionSequential(
        _ bounds: [(Float, Float)], count: Int, maxHeight: Float?
    ) -> [Range<Int>] {
        guard !bounds.isEmpty else { return [] }
        guard count > 1, let cap = maxHeight, cap.isFinite else { return [0..<bounds.count] }
        return split(bounds, count: count, limit: max(0, Double(cap)) + 1 / 32)
    }

    internal static func partitionBalanced(_ bounds: [(Float, Float)], count: Int) -> [Range<Int>] {
        guard !bounds.isEmpty else { return [] }
        guard count > 1, bounds.count > 1 else { return [0..<bounds.count] }

        var lo = bounds.lazy.map { max(0, Double($0.1) - Double($0.0)) }.max() ?? 0
        var hi = max(lo, Double(bounds[bounds.count - 1].1) - Double(bounds[0].0))
        // Greedy packing is monotone in the height limit. Count without
        // allocating candidate ranges at each step of the binary search.
        func fits(_ limit: Double) -> Bool {
            var used = 1
            var top = Double(bounds[0].0)
            for (start, bottom) in bounds where Double(bottom) - top > limit {
                used += 1
                if used > count { return false }
                top = Double(start)
            }
            return true
        }
        for _ in 0..<48 {
            let mid = lo + (hi - lo) / 2
            if mid == hi || mid == lo { break }
            if fits(mid) { hi = mid } else { lo = mid }
        }
        return split(bounds, count: count, limit: hi + 1e-5 * max(1, hi))
    }

    private static func split(_ bounds: [(Float, Float)], count: Int, limit: Double) -> [Range<Int>] {
        let total = bounds.count
        var output: [Range<Int>] = []
        output.reserveCapacity(min(count, total))
        var start = 0
        while start < total {
            if output.count + 1 == count { output.append(start..<total); break }
            var end = start + 1
            while end < total && Double(bounds[end].1) - Double(bounds[start].0) <= limit { end += 1 }
            output.append(start..<end)
            start = end
        }
        return output
    }
}
