// Shared-state redraw selection, crates/rune/src/platform/web_math/islands.rs.
extension App {
    /// Limit shared-state redraws of the primary web canvas to changes in the
    /// selected value. Include every part of the model the view depends on.
    /// Local input, animations, transactions and explicit redraws remain active.
    /// Native hosts ignore this setting.
    public func redrawWhen<Key: Hashable>(_ select: @escaping (State) -> Key) -> Self {
        var copy = self
        copy.webRedrawKey = { select($0).hashValue }
        return copy
    }
}

extension WebIsland {
    /// Rebuild this canvas for shared updates only when the selected value
    /// changes. Without a selector, Rune checks the last view's tracked reads.
    public func redrawWhen<Key: Hashable>(_ select: @escaping (State) -> Key) -> Self {
        var copy = self
        copy.webRedrawKey = { select($0).hashValue }
        return copy
    }
}

/// Only a committing root view can replace these observations. Relayouts and
/// measure-only passes must leave a pending sibling update visible.
internal final class WebRedrawFilter<State> {
    let key: ((State) -> Int)?
    private var lastKey: Int?
    private var reads = MemoReadSet()
    var version: UInt64 = 0

    init(key: ((State) -> Int)?) {
        self.key = key
    }

    func record<Result>(_ runtime: Runtime<State>, _ build: () -> Result) -> Result {
        if let key {
            let result = build()
            lastKey = runtime.panicRecovery.isPanicked ? nil : key(runtime.state)
            return result
        }
        let scope = MemoScope.current
        scope?.recordWebRows = true
        defer { scope?.recordWebRows = false }
        let (result, tracked) = trackedReads(build)
        reads = runtime.panicRecovery.isPanicked ? MemoReadSet()
            : (scope?.topLevelReads ?? MemoReadSet()).including(tracked)
        return result
    }

    func unchanged(_ runtime: Runtime<State>) -> Bool {
        guard !runtime.panicRecovery.isPanicked else { return false }
        if let key { return lastKey.map { key(runtime.state) == $0 } ?? false }
        return reads.hasTracked && reads.holds(against: nil)
    }
}

extension Runtime {
    func webSharedUpdateUnchanged() -> Bool {
        guard let webRedraw else { return false }
        if webRedraw.key == nil { return webRedraw.unchanged(self) }
        enterWindowTurn()
        defer { leaveWindowTurn() }
        return webRedraw.unchanged(self)
    }
}
