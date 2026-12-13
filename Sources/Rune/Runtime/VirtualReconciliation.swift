/// Large lists briefly mix old and current extents during active reflow. The
/// retained values keep the scrollbar continuous until the current viewport,
/// anchor, exact requests and a small offscreen budget have been reconciled.
internal struct VirtualReconciliation: Sendable {
    static let threshold = 256
    static let offscreenBudget = 64
    var layers: Set<VirtualHeightInput> = []
    var measuredCutoff: UInt32?
    var preferAbove = true
    var measuredEnvironment: UInt64?
    var priorityVisited = 0
    var exactVisited = 0
    var offscreenVisited = 0

    mutating func resetCounts() {
        priorityVisited = 0
        exactVisited = 0
        offscreenVisited = 0
    }
}

internal enum VirtualExactNeed: Equatable, Sendable {
    case none
    case through(Int)
    case all

    mutating func include(_ row: Int) {
        switch self {
        case .none: self = .through(row)
        case .through(let prior): self = .through(max(prior, row))
        case .all: break
        }
    }
}

extension RuntimeVirtualListState {
    /// A reorder or a fallback to eager scanning cannot leave a mix of key
    /// spaces. Materialize stale measurements before remapping by stable key.
    mutating func finishDeferredHeights() {
        if let cutoff = reconciliation.measuredCutoff {
            measuredByKey.clearObsoleteMeasurements(before: cutoff)
        }
        measuredByKey.discardStaleGeneration()
        for layer in reconciliation.layers { heightScans[layer] = nil }
        reconciliation.layers.removeAll()
        reconciliation.measuredCutoff = nil
    }

    mutating func reconcileHeights(
        estimated: Float, pinned: Bool, focus: Int?, selection: Set<Int>, exact: VirtualExactNeed,
        allowOffscreen: Bool, height: (VirtualHeightInput, Int) -> Float?
    ) {
        let count = lastKeys.count
        let layers = reconciliation.layers
        let cutoff = reconciliation.measuredCutoff
        func refresh(_ requested: Range<Int>) -> Int {
            let range = requested.clamped(to: 0..<count)
            guard !range.isEmpty, measuredByKey.hasStaleExtents else { return 0 }
            return measuredByKey.reconcile(range, layers: layers, measuredCutoff: cutoff, height: height)
        }

        let anchor = lastAnchorKey.flatMap { rowPlaces.index(of: $0) }
        let oldTop = anchor.map { computeOffsets(estimated: estimated).prefix.wide($0) }
        var priority = 0
        for row in [anchor, pinnedHeader, focus].compactMap({ $0 }) + Array(selection) {
            priority += refresh(row..<(row + 1))
        }
        priority += refresh(lastMountedRange)
        func bounds() -> Range<Int> {
            let prefix = computeOffsets(estimated: estimated).prefix
            let drift = anchor.map { prefix.wide($0) - (oldTop ?? 0) } ?? 0
            let current = camera ?? Double(lastCommittedOffsetY ?? 0)
            let target = max(0, current + drift)
            var selection = self
            selection.camera = target
            let window = selection.overscanBounds(
                offset: Float(target), viewport: viewport, prefix: prefix, count: count, pinned: pinned
            )
            return window.targetLo..<window.targetHi
        }
        // A changed height can expose more neighbors. Bound this pass, then
        // let normal measurement retries handle further changes to the view.
        for _ in 0..<3 where measuredByKey.hasStaleExtents {
            let visible = bounds()
            if let header = computePinnedHeader(mounted: visible) { priority += refresh(header..<(header + 1)) }
            let visited = refresh(visible)
            priority += visited
            if visited == 0 { break }
        }
        reconciliation.priorityVisited = priority

        let exactCount: Int
        switch exact {
        case .all: exactCount = refresh(0..<count)
        case .through(let row): exactCount = refresh(0..<min(count, row + 1))
        case .none: exactCount = 0
        }
        reconciliation.exactVisited = exactCount

        if allowOffscreen, exact == .none, measuredByKey.hasStaleExtents {
            let visible = bounds()
            let limit = VirtualReconciliation.offscreenBudget
            var budget = limit
            let firstAbove = reconciliation.preferAbove
            reconciliation.preferAbove.toggle()
            for above in [firstAbove, !firstAbove] {
                let side = above ? 0..<visible.lowerBound : visible.upperBound..<count
                while budget > 0,
                      let run = measuredByKey.firstStale(in: side, fromEnd: above) {
                    let n = min(run.count, budget)
                    let range = above ? (run.upperBound - n)..<run.upperBound : run.lowerBound..<(run.lowerBound + n)
                    let visited = refresh(range)
                    if visited == 0 { break }
                    budget -= visited
                }
            }
            reconciliation.offscreenVisited = limit - budget
        }
        if !measuredByKey.hasStaleExtents {
            reconciliation.layers.removeAll()
            reconciliation.measuredCutoff = nil
        }
    }
}

extension Runtime {
    /// Reconcile an entire prefix only when a command makes it observable.
    internal func exactVirtualNeed(
        _ list: RuntimeVirtualListState, path: String
    ) -> VirtualExactNeed {
        func matches(_ key: String) -> Bool {
            guard !key.isEmpty else { return false }
            // Bottom, page and absolute-offset targets name the viewport or list
            // itself. A containing scope alone does not select either of them.
            func selects(_ path: String) -> Bool {
                let leaf = VirtualRowKeyEncoding.components(path).last.flatMap { part in
                    part.first == "@" ? VirtualRowKeyEncoding.authoredComponent(part.dropFirst()) : nil
                }
                return selectsElementSelector(key, path: path, key: leaf)
            }
            return selects(list.scrollPath) || selects(path)
        }
        if pendingScrollBottoms.contains(where: { matches($0.key) })
            || pendingScrollPages.contains(where: { matches($0.key) }) { return .all }
        var need = VirtualExactNeed.none
        func include(_ key: String) {
            if let row = Self.virtualRevealRow(key, in: list.rowPlaces, path: path) { need.include(row) }
        }
        for request in scrollRequestsState.reveals where request.viewport == list.scrollPath {
            if request.atEnd { return .all }
            include(request.key)
        }
        // A scoped reveal may name the list below its scrolling ancestor.
        for request in pendingScrollReveals where Self.inScrollRevealScope(request.scope, path: path) {
            include(request.key)
        }
        for request in pendingScrollOffsets {
            if request.anchor || request.centerAnchor {
                include(request.key)
            } else if (list.axis.horizontal ? request.x64 != nil : request.y64 != nil), matches(request.key) {
                return .all
            }
        }
        return need
    }
}

extension Runtime {
    var virtualMeasureEnvironment: UInt64 {
        var environment = Hasher()
        environment.combine(pixelScale)
        environment.combine(cxSettings.zoomState.k)
        environment.combine(cxSettings.languagesGen)
        return UInt64(bitPattern: Int64(environment.finalize()))
    }

    /// Return false to use the eager path for first layout, key changes, grids,
    /// right-to-left layout or lists small enough to refresh in one pass.
    internal func reconcileVirtualSources(
        _ element: borrowing El<State>, list: inout RuntimeVirtualListState,
        path: String, metrics: UInt64, previousKeys: [String], remount: Bool,
        estimated: Float, pinned: Bool, forceAll: Bool, allowOffscreen: Bool,
        exact: VirtualExactNeed?, pass: UInt64
    ) -> Bool {
        let measureKey = virtualMeasureEnvironment
        let oldMeasureKey = list.reconciliation.measuredEnvironment
        list.reconciliation.measuredEnvironment = measureKey
        list.reconciliation.resetCounts()
        let invalidMeasurements = oldMeasureKey != nil && oldMeasureKey != measureKey
        let count = list.lastKeys.count
        let hasPrior = !list.heightScans.isEmpty || list.measuredByKey.resolvedCount > 0
        let canDefer = hasPrior && !forceAll && count > VirtualReconciliation.threshold && !list.axis.isGrid
            && list.lastKeys == previousKeys && element.explicitDir != .rtl
            && nodeByPath[path].map { flatNodes[$0].flow != .rtl } != false
        let known = element.runtimeExtra("virtualRowHeights") as? (State, Int) -> Float?
        let estimate = element.runtimeExtra("virtualRowEstimates") as? (State, Int) -> Float?
        let removedSource = (known == nil && list.heightScans[.known] != nil)
            || (estimate == nil && list.heightScans[.estimate] != nil)
        guard canDefer, !removedSource else {
            if list.measuredByKey.hasStaleExtents { list.finishDeferredHeights() }
            if invalidMeasurements { list.measuredByKey.invalidateAllMeasurements() }
            return false
        }

        var layers = list.reconciliation.layers
        var needsGeneration = invalidMeasurements
        for input in [VirtualHeightInput.known, .estimate] {
            guard input == .known ? known != nil : estimate != nil else { continue }
            let version = element.runtimeExtra(input.storageKey + "Version") as? UInt64
            if let prior = list.heightScans[input],
               prior.version == version && prior.metrics == metrics && prior.count == count,
               version != nil || remount, prior.reads.allSatisfy({ $0.allHold() }) {
                continue
            }
            needsGeneration = true
            layers.insert(input)
            list.heightScans[input] = VirtualHeightScan(version: version, metrics: metrics, count: count, reads: [])
        }
        if needsGeneration {
            let generation = list.measuredByKey.invalidateExtents()
            if invalidMeasurements { list.reconciliation.measuredCutoff = generation }
            list.reconciliation.layers = layers
            list.reconciliation.preferAbove = true
        }
        if list.measuredByKey.hasStaleExtents {
            let focus = focusedKey.flatMap { list.rowPlaces.index(ofAuthoredKey: $0) }
            let selection = Set(virtualSelectionPinnedRows(path).compactMap { list.rowPlaces.index(of: $0) })
            let need = exact ?? exactVirtualNeed(list, path: path)
            let whole = element.layout.wholeRows
            let (_, tracked) = trackedReads {
                for layer in layers {
                    for prior in list.heightScans[layer]?.reads ?? [] { prior.read() }
                }
                list.reconcileHeights(
                    estimated: estimated, pinned: pinned, focus: focus, selection: selection, exact: need,
                    allowOffscreen: allowOffscreen && !needsGeneration
                ) { layer, row in
                    let callback = layer == .known ? known : estimate
                    return layer.normalized(callback?(state, row), wholeRows: whole)
                }
            }
            for layer in layers { list.heightScans[layer]?.reads = tracked.isEmpty ? [] : [tracked] }
        }
        for scan in list.heightScans.values {
            for recorded in scan.reads {
                recorded.read()
                memo.appendViewReads(recorded.memoReads, pass: pass)
            }
        }
        return true
    }
}
