/// Solved grid geometry in the unrounded local coordinate system.
public struct DetailedGridInfo: Sendable, Equatable {
    public var columns: DetailedGridTracksInfo
    public var rows: DetailedGridTracksInfo
    public var items: [DetailedGridItemsInfo]

    var retainedBytes: Int {
        columns.retainedBytes + rows.retainedBytes +
            items.capacity * MemoryLayout<DetailedGridItemsInfo>.stride
    }
}

public struct DetailedGridTracksInfo: Sendable, Equatable {
    public var negativeImplicitTracks: Int
    public var explicitTracks: Int
    public var positiveImplicitTracks: Int
    public var positions: [Line<Float>]
    /// Consecutive zero-based ranges hidden by auto-fit.
    public var collapsedTracks: [Range<Int>]

    var retainedBytes: Int {
        positions.capacity * MemoryLayout<Line<Float>>.stride +
            collapsedTracks.capacity * MemoryLayout<Range<Int>>.stride
    }
}

/// One-based grid lines occupied by an in-flow item.
public struct DetailedGridItemsInfo: Sendable, Equatable {
    public var rowStart: Int
    public var rowEnd: Int
    public var columnStart: Int
    public var columnEnd: Int

    public init(rowStart: Int, rowEnd: Int, columnStart: Int, columnEnd: Int) {
        self.rowStart = rowStart
        self.rowEnd = rowEnd
        self.columnStart = columnStart
        self.columnEnd = columnEnd
    }
}
