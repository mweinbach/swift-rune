/// Item indices visible after applying sticky cover and any explicit viewport insets.
/// Empty ranges are normalized to zero. Fractional alignment has a one-point tolerance.
public struct VisibleRows: Equatable, Sendable {
    public var overlapping: Range<Int>
    public var fullyVisible: Range<Int>

    public init(overlapping: Range<Int> = 0..<0, fullyVisible: Range<Int> = 0..<0) {
        self.overlapping = overlapping
        self.fullyVisible = fullyVisible
    }
}

public typealias VisibleRowsDetailHandler = StateHandler<VisibleRows, Bool>

extension El {
    /// Report changes in the range wholly contained by the list's unobscured viewport.
    public func onFullyVisibleRows(_ handler: @escaping (inout State, Range<Int>) -> Bool,
                                   file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.fullyVisibleRows, file, line, column)
        copy.handlers.onFullyVisibleRows = handler
        return copy
    }

    public func onFullyVisibleRowsHandler(_ handler: VisibleRowsHandler,
                                          file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onFullyVisibleRows(handler.call, file: file, line: line, column: column)
    }

    /// Report changes in either the overlapping or the fully visible item range.
    public func onVisibleRowsDetail(_ handler: @escaping (inout State, VisibleRows) -> Bool,
                                   file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = self
        copy.handlers.registerSite(.visibleRowsDetail, file, line, column)
        copy.handlers.onVisibleRowsDetail = handler
        return copy
    }

    public func onVisibleRowsDetailHandler(_ handler: VisibleRowsDetailHandler,
                                           file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        onVisibleRowsDetail(handler.call, file: file, line: line, column: column)
    }

    /// Reserve space at the start and end of the viewport along the list's axis.
    /// Active sticky cover and explicit insets combine by taking their maximum per edge.
    public func visibleRowsInset(_ start: Float, _ end: Float) -> Self {
        guard start.isFinite, end.isFinite else { return self }
        var copy = self
        copy.ensureCold().virtualVisibleInset = Vec2(max(0, start), max(0, end))
        return copy
    }

    public func visibleRowsInset(start: Float, end: Float) -> Self {
        visibleRowsInset(start, end)
    }
}
