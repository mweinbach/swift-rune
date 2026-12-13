/// A full-width header followed by a run of equally sized tiles. The header
/// height is an estimate until the row has actually been laid out.
public struct GridSection: Equatable, Hashable, Sendable {
    public var count: Int
    public var headerHeight: Float?
    public var sticky: Bool

    public init(count: Int, headerHeight: Float? = nil, sticky: Bool = false) {
        self.count = max(0, count)
        self.headerHeight = headerHeight
        self.sticky = sticky
    }

    public init(_ count: Int) { self.init(count: count) }

    public func headerHeight(_ points: Float) -> Self {
        var copy = self
        copy.headerHeight = points
        return copy
    }

    public func sticky(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.sticky = enabled
        return copy
    }
}

/// Section and tile indexes are zero based. A header is its own item in
/// the flat sequence used by visible-row callbacks.
public enum GridSectionItem: Equatable, Hashable, Sendable {
    case header(Int)
    case tile(section: Int, index: Int)
}

internal struct GridFullRow: Hashable, Sendable {
    let item: Int
    let height: Float?

    init(item: Int, height: Float? = nil) {
        self.item = item
        self.height = height.map { $0.isFinite ? max(1, $0) : 1 }
    }
}

private struct CompiledGridSections {
    var count = 0
    var headers: [GridFullRow] = []
    var sticky: [Int] = []

    init(_ sections: some Sequence<GridSection>) {
        headers.reserveCapacity(sections.underestimatedCount)
        for section in sections {
            guard count < Int.max else { break }
            headers.append(GridFullRow(item: count, height: section.headerHeight))
            if section.sticky { sticky.append(count) }
            count += 1 + min(Int.max - count - 1, max(0, section.count))
        }
    }

    static func resolve(_ item: Int, headers: [GridFullRow]) -> GridSectionItem {
        var lo = 0, hi = headers.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if headers[mid].item <= item { lo = mid + 1 } else { hi = mid }
        }
        let section = lo - 1
        let index = item - headers[section].item - 1
        return index < 0 ? .header(section) : .tile(section: section, index: index)
    }
}

extension El {
    /// Marks existing flat item indexes as full-width breaks. Each break
    /// finishes the preceding tile row and starts a fresh row after it.
    public func virtualGridFullRows(_ indices: some Sequence<Int>) -> Self {
        var copy = self
        let rows = Set(indices.filter { $0 >= 0 }).sorted().map { GridFullRow(item: $0) }
        copy.virtualGridBreaks = rows.isEmpty ? nil : rows
        return copy
    }

    /// Builds only the visible grid sections and overscan, plus a pinned
    /// header when the current sticky section begins outside that window.
    public func virtualGridSections(
        sections: some Sequence<GridSection>, cellSize: (width: Float, height: Float),
        key: @escaping (State, GridSectionItem) -> String,
        build: @escaping (State, GridSectionItem) -> El<State>
    ) -> Self {
        let compiled = CompiledGridSections(sections)
        let headers = compiled.headers
        var copy = virtualGrid(count: compiled.count, cellSize: cellSize,
            key: { key($0, CompiledGridSections.resolve($1, headers: headers)) },
            build: { build($0, CompiledGridSections.resolve($1, headers: headers)) })
        copy.virtualGridBreaks = headers.isEmpty ? nil : headers
        copy.virtualStickyHeaderRows = compiled.sticky.isEmpty ? nil : compiled.sticky
        return copy
    }

    public func virtualGridSections(
        _ sections: some Sequence<GridSection>, _ cellSize: (width: Float, height: Float),
        key: @escaping (State, GridSectionItem) -> String,
        build: @escaping (State, GridSectionItem) -> El<State>
    ) -> Self {
        virtualGridSections(sections: sections, cellSize: cellSize, key: key, build: build)
    }

    public func virtualGridSectionsErased(
        sections: some Sequence<GridSection>, cellSize: (width: Float, height: Float),
        key: @escaping (StateRef, GridSectionItem) -> String,
        build: @escaping (StateRef, GridSectionItem) -> El<State>
    ) -> Self {
        virtualGridSections(sections: sections, cellSize: cellSize,
            key: { key(StateRef($0), $1) }, build: { build(StateRef($0), $1) })
    }

    internal var virtualGridBreaks: [GridFullRow]? {
        get { _cold?.runtimeExtras["virtualGridBreaks"] as? [GridFullRow] }
        set { ensureCold().runtimeExtras["virtualGridBreaks"] = newValue }
    }
}
