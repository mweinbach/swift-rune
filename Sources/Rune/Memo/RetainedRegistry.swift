import Foundation

/// The UI thread owns the registry. Only the weak publication handles and
/// ingress queue cross a thread boundary.
internal final class RetainedRegistry<State> {
    struct Mount {
        let spec: RetainedSpec<State>
        let path: String
        let generation: UInt64
        var duplicate = false
        var windowReadAxes: WindowReadAxes = []
        var isLive: Bool { spec.owner?.generation == generation }
    }

    let queue = RegionIngress()
    var mounted: [UInt64: Mount] = [:]
    var stats = RetainedStats()
    var environment: ResizeBuildEnv?
    var viewport: Vec2 = .zero
    var textEpoch: UInt64 = 0
    var lastSpliceOrder: [UInt64] = []
    var seen = false
    private var staged: Set<UInt64> = []
    private(set) var stagedDuplicates: Set<UInt64> = []

    var stagedAxes: [UInt64: WindowReadAxes] = [:]
    private(set) var windowReadAxes: WindowReadAxes = []
    private var unmountedAxes: WindowReadAxes = []

    private func refreshWindowReads() {
        windowReadAxes = mounted.values.reduce(into: unmountedAxes) { $0.formUnion($1.windowReadAxes) }
    }

    func beginExpansion() {
        stagedAxes.removeAll(keepingCapacity: true)
        unmountedAxes = []
        staged.removeAll(keepingCapacity: true)
        stagedDuplicates.removeAll(keepingCapacity: true)
    }

    func stage(_ id: UInt64) {
        if !staged.insert(id).inserted { stagedDuplicates.insert(id) }
    }

    /// Expansion stages the ID on the host itself before flattening gives
    /// the host an address. Checking both together proves the exact path
    /// even when that region was unmounted during the previous commit.
    func permitsSiblingRestore(_ id: UInt64, host: borrowing El<State>,
                               at address: FlatChildPaths.Address) -> Bool {
        guard let cold = host._cold, cold.retainedRegion?.id == id,
              cold.retainedChildIndex != nil, address.key != nil,
              address.key == host.storageKeyId else { return false }
        return staged.contains(id) && !stagedDuplicates.contains(id)
            && mounted[id]?.path != address.path
    }

    var hasRowRegions = false
    var previousGeometry: LayoutEngine.ResultNode?
    var independentSolve: IndependentRegionSolve?
    var lastComputedNodes: Int?
    var lastSubtreeNodes = 0
    var pending: Bool { !mounted.isEmpty && queue.hasPending }
    private(set) var memory = RuntimeCacheGauge()
    private var geometryNodes = 0

    // The Swift registry has no second path-to-ID table. It owns two ID
    // sets for staging and keeps the last solved geometry for local splices.
    var estimatedBytes: Int {
        var bytes = queue.estimatedBytes + PaintKeep.bytes(mounted) + PaintKeep.bytes(lastSpliceOrder)
        bytes += PaintKeep.bytes(stagedAxes)
        bytes += (staged.capacity + stagedDuplicates.capacity) * MemoryLayout<UInt64>.stride
        bytes += geometryNodes * MemoryLayout<LayoutEngine.ResultNode>.stride
        for entry in mounted.values {
            if entry.path.utf8.count >= MemoryLayout<String>.size { bytes += entry.path.utf8.count }
            bytes += entry.spec.owner?.estimatedBytes ?? 0
        }
        return bytes
    }

    func trimUnused(idleRest: Bool = false) {
        guard memory.lease != nil || seen || !mounted.isEmpty else { return }
        if mounted.contains(where: { !$0.value.isLive }) {
            mounted = mounted.filter { $0.value.isLive }
            refreshWindowReads()
            if mounted.isEmpty {
                seen = false
                previousGeometry = nil
                geometryNodes = 0
            }
        }
        let removed = queue.prune { mounted[$0.id]?.generation == $0.generation }
        stats.staleDropped &+= UInt64(removed)
        if idleRest {
            queue.rest()
            PaintKeep.shrinkDict(&mounted, maxCapacity: 16)
            PaintKeep.shrinkDict(&stagedAxes, maxCapacity: 8)
            PaintKeep.shrinkSet(&staged, maxCapacity: 8)
            PaintKeep.shrinkSet(&stagedDuplicates, maxCapacity: 8)
            PaintKeep.shrinkArray(&lastSpliceOrder, maxCapacity: 8)
        }
        memory.set(RuntimeCacheGauge.retained, estimatedBytes)
    }

    deinit {
        // Cleanup callbacks may inspect process gauges synchronously.
        memory.release()
        for mount in mounted.values { mount.spec.owner?.disconnect(generation: mount.generation) }
    }

    func owns(_ token: RegionToken) -> Bool {
        guard let key = token.key, let mount = mounted[key.id] else { return false }
        return mount.generation == key.generation
    }

    func drain() -> [UInt64] {
        guard !mounted.isEmpty else { return [] }
        var ids: [UInt64] = []
        for key in queue.drain() {
            if let mount = mounted[key.id], mount.generation == key.generation, mount.isLive {
                ids.append(key.id)
            } else {
                stats.staleDropped &+= 1
            }
        }
        return ids
    }

    func fallback(_ reason: RetainedFallbackReason) {
        stats.fallbacks &+= 1
        stats.lastFallback = reason
    }

    func snapshot() -> RetainedStats {
        var out = stats
        for mount in mounted.values {
            guard let owner = mount.spec.owner, owner.generation == mount.generation else { continue }
            out.mounted += 1
            out.liveSubscriptions += owner.liveSubscriptions
        }
        return out
    }

    /// Only mount nodes that survived the final measure pass. In particular
    /// do not connect speculative rows or a discarded zoom/settle pass.
    func publish(_ runtime: Runtime<State>) {
        guard seen || !mounted.isEmpty || !windowReadAxes.isEmpty else { return }
        var previous = mounted
        mounted = [:]
        mounted.reserveCapacity(previous.count)
        for index in runtime.layoutObservers.retainedHosts {
            let node = runtime.flatNodes[index]
            guard let spec = node.el._cold?.retainedRegion else { continue }
            let axes = stagedAxes[spec.id] ?? previous[spec.id]?.windowReadAxes ?? []
            guard let owner = spec.owner else {
                unmountedAxes.formUnion(axes)
                continue
            }
            if mounted[spec.id] != nil {
                mounted[spec.id]?.duplicate = true
                continue
            }
            let old = previous.removeValue(forKey: spec.id)
            guard let generation = owner.mount(in: queue, samePath: old?.path == node.path,
                                               wake: runtime.liveLane.waker) else {
                unmountedAxes.formUnion(axes)
                continue
            }
            mounted[spec.id] = Mount(spec: spec, path: node.path, generation: generation, windowReadAxes: axes)
        }
        for gone in previous.values { gone.spec.owner?.disconnect(generation: gone.generation) }
        stagedAxes.removeAll(keepingCapacity: true)
        refreshWindowReads()
        seen = !mounted.isEmpty
        if !seen { previousGeometry = nil }
        environment = runtime.currentResizeBuildEnv()
        viewport = runtime.viewport
        textEpoch = runtime.textSystem.textEpoch
        // The root is inline. Estimate child storage from the already
        // flattened count, without a second tree walk after each splice.
        geometryNodes = previousGeometry == nil ? 0 : max(0, runtime.flatNodes.count - 1)
        memory.set(RuntimeCacheGauge.retained, estimatedBytes)
    }
}

extension El {
    internal var mayHaveRetained: Bool {
        let flags = subtreeTraits
        return flags.contains(.retainedRegion) || flags.contains(.uncheckedChildren)
    }
}

extension Runtime {
    /// Mutate state read only by retained regions. If the callback supplies
    /// no live token for this window, a full rebuild preserves correctness.
    @discardableResult
    public func updateRetained(at now: Double? = nil, _ change: (inout State, inout Tx) -> Void) -> Bool {
        updateIf(at: now) { state, tx in
            change(&state, &tx)
            tx.retainedOnlyRequested = true
            return true
        }
    }

    internal func retainedBlocker(_ kind: TxCommit) -> RetainedFallbackReason? {
        guard commitCount != 0, !flatNodes.isEmpty, !kind.lands, playgroundHost == nil,
              !checkingLiveOnly else { return .globalBlocked }
        if fitHeight || fitWidth { return .contentSizingWindow }
        if hasActiveExitingNodes { return .exitingNodesActive }
        if resizeReadMovedFlag { return .layoutBoundsChanged }
        guard let cached = cachedResizeBuild else { return .globalBlocked }
        if retainedRegions.environment != currentResizeBuildEnv()
            || retainedRegions.viewport != viewport || retainedRegions.textEpoch != textSystem.textEpoch
            || windowSizeMovedSinceBuild(cached) {
            return .environmentChanged
        }
        if !pixelsAspectSnapIds.isEmpty { return .unsupportedSubtree }
        return nil
    }

    /// Current mount and subscription counts, with per-window commit counters.
    public func retainedStats() -> RetainedStats { retainedRegions.snapshot() }

    internal var lastRetainedSpliceOrder: [UInt64] { retainedRegions.lastSpliceOrder }

    internal func regionContext() -> Cx<State> {
        var (cx, _) = makeViewCx(focusedCaret: cxSettings.lastCommittedCaret,
                                 collector: LayoutReadCollector(rects: layoutSeen.rects), layoutSource: self)
        cx.envState.defaults = cxSettings.viewDefaults
        cx.envState.titlebar = cxSettings.titlebarOverride
        cx.envState.zoom = cxSettings.zoomState.k
        cx.envState.timeScale = cxSettings.viewTimeScale
        cx.reducedMotion = reducedMotion
        return cx
    }

    internal func buildRegion(_ spec: RetainedSpec<State>, cx: inout Cx<State>, captureReads: Bool = true) -> El<State> {
        cx.providedScope = spec.provided
        // The region identity, not its position or builder closure, owns the
        // namespace. Two regions can use identical application memo IDs.
        let scope = MemoScope.current
        // Keep each host's reads independent so a successful local splice
        // can drop a previous dependency as well as acquire a new one.
        let collector = cx.layoutCollector
        let saved = collector.windowReadAxes
        let replayed = scope?.windowReadAxes
        collector.windowReadAxes = []
        scope?.windowReadAxes = []
        defer {
            if captureReads {
                let reads = collector.windowReadAxes.union(scope?.windowReadAxes ?? [])
                retainedRegions.stagedAxes[spec.id, default: []].formUnion(reads)
            }
            collector.windowReadAxes = saved
            if let replayed { scope?.windowReadAxes = replayed }
        }
        scope?.prefixStack.append("\u{1f}retained.\(spec.id)")
        defer { _ = scope?.prefixStack.popLast() }
        return withProvided(spec.provided) {
            withKeyboardCues(accessKeys.visible) { spec.build(state, &cx) }
        }
    }

    /// Visit the immutable authored tree first and copy only ancestors of
    /// mounted regions. Cached memo templates must not retain expanded children.
    private func expandedRegions(in source: borrowing El<State>, cx: inout Cx<State>, depth: Int) -> El<State>? {
        guard depth < 128, source.mayHaveRetained else { return nil }
        if source._cold?.retainedRegion == nil,
           let memo = source.memoLayoutChildren, memo.matches(source.children),
           !memo.traits.contains(.retainedRegion) { return nil }
        var changed: El<State>?
        if let spec = source._cold?.retainedRegion, source._cold?.retainedChildIndex == nil {
            var inner = cx
            inner.envState.markedTexts = []
            inner.envState.reads = CxReadsLog()
            inner.envState.captionColor = nil
            let child = buildRegion(spec, cx: &inner)
            if let color = inner.envState.captionColor { cx.envState.captionColor = color }
            cx.envState.titlebar = inner.envState.titlebar
            cx.absorb(inner)
            retainedRegions.seen = true
            retainedRegions.stage(spec.id)
            var host = copy source
            let cold = host.ensureCold()
            cold.retainedChildIndex = host.children.count
            cold.retainedPathBinding = source._cold?.handlersBox?.value.onPathBind != nil
            host.pushChild(child)
            changed = host
        }
        // A prebuilt virtual list still holds its entire model. Admit only
        // the rows selected by the window pass, including a pinned header.
        let deferRows = source.virtualEstimate != nil && source.virtualRowsSource == nil
        let count = deferRows ? 0 : (changed?.children.count ?? source.children.count)
        for i in 0..<count {
            let replacement: El<State>?
            if i < source.children.count {
                replacement = expandedRegions(in: source.children[i], cx: &cx, depth: depth + 1)
            } else if let host = changed {
                replacement = expandedRegions(in: host.children[i], cx: &cx, depth: depth + 1)
            } else {
                continue
            }
            if let replacement {
                if changed == nil { changed = copy source }
                changed!.children[i] = replacement
            }
        }
        changed?.refreshChildTraits()
        if changed?.memoLayoutChildren != nil {
            if let owner = source.memoLayoutChildren, owner.matches(source.children),
               let plan = owner.retainedSiblings, plan.canAttach(to: source) {
                changed!.ensureCold().expandedSiblingSource = owner
            }
            changed!.memoLayoutChildren = nil
            changed!.memoRegionReused = false
        }
        return changed
    }

    internal func expandRetainedRegions(_ root: consuming El<State>, cx: inout Cx<State>) -> El<State> {
        if let tree = expandedRegions(in: root, cx: &cx, depth: 0) {
            return tree
        }
        return root
    }

    /// During a tentative remount only inspect the child flags. A new
    /// retained owner requires a full build and must run its callback once,
    /// in the accepted pass. Unchecked Swift child mutations need a scan.
    private static func needsRegionExpansion(_ row: borrowing El<State>, depth: Int) -> Bool {
        if row._cold?.retainedRegion != nil && row._cold?.retainedChildIndex == nil { return true }
        guard row.virtualEstimate == nil || row.virtualRowsSource != nil else { return false }
        let traits = row.subtreeTraits
        if traits.contains(.retainedRegion) { return true }
        guard traits.contains(.uncheckedChildren) else { return false }
        guard depth < 128 else { return true }
        for i in row.children.indices where needsRegionExpansion(row.children[i], depth: depth + 1) {
            return true
        }
        return false
    }

    internal func expandRetainedRow(_ row: inout El<State>, preflight: Bool = false) -> Bool {
        guard row.mayHaveRetained else { return false }
        if preflight { return Self.needsRegionExpansion(row, depth: 0) }
        var cx = regionContext()
        guard let tree = expandedRegions(in: row, cx: &cx, depth: 0) else { return false }
        row = tree
        return true
    }

    /// Check the current builders against the committed children. Debug
    /// verification is opt-in and never updates the cache or the mount queue.
    public func verifyRetainedRegions() -> [String] {
        #if DEBUG
        var warnings: [String] = []
        let scope = MemoBuildScope(cache: memo, envHash: lastViewMemoEnvHash,
                                   geometry: currentMemoGeometry(), pass: memo.currentPass)
        scope.isVerificationDryRun = true
        scope.verificationState = state
        let tracked = TrackedRecorder.pause()
        defer { TrackedRecorder.resume(tracked) }
        MemoScope.$current.withValue(scope) {
            for id in retainedRegions.mounted.keys.sorted() {
                guard let mount = retainedRegions.mounted[id], mount.isLive,
                      let index = nodeByPath[mount.path],
                      let childIndex = flatNodes[index].el._cold?.retainedChildIndex,
                      flatNodes[index].el.children.indices.contains(childIndex) else { continue }
                var cx = regionContext()
                let fresh = buildRegion(mount.spec, cx: &cx, captureReads: false)
                let old = flatNodes[index].el.children[childIndex]
                if let diff = MemoDifference.first(old, fresh, state: state) {
                    warnings.append("rune: stale retained region #\(id) at \(mount.path)\(diff.path) (\(diff.kind))")
                }
            }
        }
        return warnings
        #else
        return []
        #endif
    }
}
