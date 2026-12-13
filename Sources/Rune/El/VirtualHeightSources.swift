extension El {
    /// Known item extents replace the uniform estimate until layout measures the
    /// row. Changing a supplied height invalidates the previous measurement.
    public func virtualRowHeights(_ height: @escaping (State, Int) -> Float?) -> Self {
        var copy = self
        copy.runtimeExtras["virtualRowHeights"] = height
        return copy
    }

    /// Hash everything the height callback depends on. When the version, keys
    /// and display metrics match, the runtime can reuse the preceding scan.
    public func virtualRowHeightsVersion<H: Hashable>(_ version: H) -> Self {
        var copy = self
        copy.runtimeExtras["virtualRowHeightsVersion"] = UInt64(bitPattern: Int64(version.hashValue))
        return copy
    }

    /// Heuristic estimates fill only unmeasured rows and never invalidate a
    /// measurement. A known height takes precedence over an estimate.
    public func virtualRowEstimates(_ estimate: @escaping (State, Int) -> Float?) -> Self {
        var copy = self
        copy.runtimeExtras["virtualRowEstimates"] = estimate
        return copy
    }

    public func virtualRowEstimatesVersion<H: Hashable>(_ version: H) -> Self {
        var copy = self
        copy.runtimeExtras["virtualRowEstimatesVersion"] = UInt64(bitPattern: Int64(version.hashValue))
        return copy
    }

    public func virtualRowHeightsErased(_ height: @escaping (StateRef, Int) -> Float?) -> Self {
        virtualRowHeights { height(StateRef($0), $1) }
    }

    public func virtualRowEstimatesErased(_ estimate: @escaping (StateRef, Int) -> Float?) -> Self {
        virtualRowEstimates { estimate(StateRef($0), $1) }
    }

    public func virtualRowsErased(
        count: Int, estimatedRowHeight: Float,
        key: @escaping (StateRef, Int) -> String, build: @escaping (StateRef, Int) -> El<State>
    ) -> Self {
        virtualRows(count: count, estimatedRowHeight: estimatedRowHeight,
            key: { key(StateRef($0), $1) }, build: { build(StateRef($0), $1) })
    }

    public func virtualColsErased(
        count: Int, estimatedColWidth: Float,
        key: @escaping (StateRef, Int) -> String, build: @escaping (StateRef, Int) -> El<State>
    ) -> Self {
        virtualCols(count: count, estimatedColWidth: estimatedColWidth,
            key: { key(StateRef($0), $1) }, build: { build(StateRef($0), $1) })
    }

    public func virtualGridErased(
        count: Int, cellSize: (width: Float, height: Float),
        key: @escaping (StateRef, Int) -> String, build: @escaping (StateRef, Int) -> El<State>
    ) -> Self {
        virtualGrid(count: count, cellSize: cellSize,
            key: { key(StateRef($0), $1) }, build: { build(StateRef($0), $1) })
    }
}
