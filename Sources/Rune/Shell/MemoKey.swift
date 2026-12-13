/// A reusable name for an element, memo or tracked region.
///
/// Return the same spelling from both methods. Cache lookups use
/// `memoKeyString()`. If a caller has a separate canonical key, Rune only
/// asks for it when assigning an element's key. Ordinary Swift strings
/// already share their backing storage across these calls.
public protocol IntoMemoKey {
    func memoKeyString() -> String
    func intoMemoKey() -> String
}

extension IntoMemoKey {
    public func intoMemoKey() -> String { memoKeyString() }
}

extension String: IntoMemoKey {
    public func memoKeyString() -> String { self }
}

extension Substring: IntoMemoKey {
    public func memoKeyString() -> String { String(self) }
}

extension El {
    @_disfavoredOverload
    public consuming func key(
        _ id: some IntoMemoKey, file: String = #fileID, line: UInt = #line, column: UInt = #column
    ) -> Self {
        key(id.intoMemoKey(), file: file, line: line, column: column)
    }
}

@_disfavoredOverload
public func memo<State, Deps: Equatable>(
    _ id: some IntoMemoKey, deps: Deps, cache: MemoCache? = nil,
    file: String = #fileID, line: UInt = #line, column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    let target = cache ?? MemoScope.activeCache ?? .shared
    return target.getOrBuildMemo(
        rawId: id.memoKeyString(), materializeKey: { id.intoMemoKey() }, deps: deps,
        callerFile: file, callerLine: line, callerColumn: column, build: build
    ).element
}

@_disfavoredOverload
public func memo<State, Deps: Equatable>(
    _ id: some IntoMemoKey, _ deps: Deps, cache: MemoCache? = nil,
    file: String = #fileID, line: UInt = #line, column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    memo(id, deps: deps, cache: cache, file: file, line: line, column: column, build: build)
}

@_disfavoredOverload
public func memoWithHash<State>(
    _ id: some IntoMemoKey, _ versionHash: UInt64, cache: MemoCache? = nil,
    file: String = #fileID, line: UInt = #line, column: UInt = #column,
    build: () -> El<State>
) -> El<State> {
    memo(id, deps: versionHash, cache: cache, file: file, line: line, column: column, build: build)
}

@_disfavoredOverload
public func region<State>(
    _ id: some IntoMemoKey, cache: MemoCache? = nil, build: () -> El<State>
) -> El<State> {
    regionWith(id, inputs: true, cache: cache, build: build)
}

@_disfavoredOverload
public func regionWith<State, Inputs: Equatable>(
    _ id: some IntoMemoKey, inputs: Inputs, cache: MemoCache? = nil, build: () -> El<State>
) -> El<State> {
    let target = cache ?? MemoScope.activeCache ?? .shared
    return target.getOrBuildRegion(
        rawId: id.memoKeyString(), materializeKey: { id.intoMemoKey() }, inputs: inputs, build: build
    ).element
}
