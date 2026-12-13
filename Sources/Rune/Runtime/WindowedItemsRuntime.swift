/// A stationary, finite version can use as many frames as it needs when
/// the pending set shrinks. Back off a producer which changes the target
/// every frame, preserving a token so a canceled wake cannot revive it.
internal struct ItemWindowFill: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case filling(stagnant: Int, previous: Int, best: Int, resumes: Int)
        case waiting(attempt: UInt64, due: Double, best: Int, resumes: Int)
        case stalled
    }

    private(set) var phase: Phase = .idle
    private var nextAttempt: UInt64 = 0

    var isFilling: Bool {
        if case .filling = phase { return true }
        return false
    }

    var wake: (attempt: UInt64, due: Double)? {
        if case let .waiting(token, deadline, _, _) = phase { return (token, deadline) }
        return nil
    }

    func resuming(at now: Double) -> Bool { wake.map { now >= $0.due } ?? false }
    mutating func reset() { phase = .idle }

    mutating func resume(attempt: UInt64, now: Double) -> Bool {
        guard case let .waiting(token, deadline, best, resumes) = phase,
              token == attempt, now >= deadline else { return false }
        phase = .filling(stagnant: 0, previous: .max, best: best, resumes: resumes)
        return true
    }

    mutating func step(now: Double, wanted: Bool, missing: Int, versionChanged: Bool) -> Bool {
        guard wanted else { reset(); return false }
        switch phase {
        case .idle:
            phase = .filling(stagnant: versionChanged ? 1 : 0, previous: missing, best: missing, resumes: 0)
            return true
        case let .filling(count, previous, best, resumes):
            let stagnant = !versionChanged && missing < previous ? 0 : count + 1
            if stagnant <= 12 {
                phase = .filling(stagnant: stagnant, previous: missing, best: min(missing, best), resumes: resumes)
                return true
            }
            let tries = missing < best ? 0 : resumes
            guard tries < 3 else { phase = .stalled; return false }
            nextAttempt &+= 1
            phase = .waiting(attempt: nextAttempt, due: now + 0.05 * Double(1 << tries),
                             best: min(missing, best), resumes: tries + 1)
            return false
        case .waiting, .stalled:
            return false
        }
    }
}

internal struct MountedWindowItem<State> {
    let element: El<State>
    let memoIds: Set<MemoEntryID>
    let reads: MemoReadSet
    let nested: Bool
    let portal: Bool
}

/// An item plan belongs to a measurement. A failed remount or a size query
/// can discard its plan without disturbing the last committed window.
internal struct AppItemWindow<State> {
    let source: WindowedItemSource<State>
    let version: UInt64
    let desired: [String]
    let pending: ArraySlice<String>
    let pinned: String?
    let mounted: [String: MountedWindowItem<State>]
}

internal final class AppItemWindows<State> {
    var live: [String: AppItemWindow<State>] = [:]
    var fill = ItemWindowFill()
    func reset() {
        live = [:]
        fill.reset()
    }

    func needsRemount(at now: Double, visible: (String) -> Bool, focusedItem: (String) -> String?) -> Bool {
        guard !live.isEmpty else { return false }
        let wanted = live.contains { path, window in
            visible(path) && (window.source.version() != window.version || !window.pending.isEmpty ||
                window.pinned != nil && focusedItem(path) != window.pinned)
        }
        guard wanted else { fill.reset(); return false }
        if let wake = fill.wake { return fill.resume(attempt: wake.attempt, now: now) }
        return fill.phase != .stalled
    }

    func publish(
        _ plans: [String: AppItemWindow<State>], now: Double, remount: Bool,
        visible: (String) -> Bool, focusedItem: (String) -> String?
    ) {
        if !remount { fill.reset() }
        live = plans
        guard !live.isEmpty else { fill.reset(); return }
        // A builder may publish a new generation during this very pass.
        // Likewise, focus may move after the plan was measured. Neither
        // should require an unrelated input event to display the new set.
        var wanted = false, changed = false, missing = 0
        for (path, window) in live where visible(path) {
            if window.source.version() != window.version { changed = true }
            if window.pinned != nil && focusedItem(path) != window.pinned { wanted = true }
            missing += window.pending.count
        }
        _ = fill.step(now: now, wanted: wanted || changed || missing > 0,
                      missing: missing, versionChanged: changed)
    }
}

extension Runtime {
    internal func windowItemContainerVisible(path: String) -> Bool {
        guard let i = nodeByPath[path], flatNodes.indices.contains(i) else { return false }
        return !flatNodes[i].isHidden && !subtreeExiting(i)
    }

    /// Walk the actual parent edges so a slash in a key cannot pin its
    /// shorter sibling. This also recovers the pin after hidden caches drop.
    internal func focusedWindowItem(path: String) -> String? {
        guard let focus = focusedPath, var i = nodeByPath[focus], flatNodes.indices.contains(i),
              let root = nodeByPath[path], root < i, root >= 0,
              flatNodes[root].el._cold?.virtualItemsSource?.window != nil else { return nil }
        while let parent = flatNodes[i].ancestorIndex {
            if parent == root { return flatNodes[i].el.keyId }
            if parent < root { break }
            i = parent
        }
        return nil
    }

    /// Window culling is not a semantic deletion. Retire the exact old
    /// subtree immediately even when its element declares an exit motion.
    internal func unmountCulledItems(
        previous: [FlatNode], pass: MeasurePassResult
    ) {
        guard !windowedItems.live.isEmpty else { return }
        var leaving: Set<String> = []
        var retired: Set<MemoEntryID> = []
        for (path, window) in windowedItems.live {
            guard let next = pass.virtualExpansion.itemPlans[path] else { continue }
            for (key, item) in window.mounted where next.mounted[key] == nil {
                leaving.insert(path + "/@" + (item.element.storageKeyId ?? key))
                retired.formUnion(item.memoIds)
            }
        }
        if pass.isVirtualRemount && !retired.isEmpty { memo.removeEntries(keys: retired) }
        guard !leaving.isEmpty else { return }
        var ancestor: Int?
        for (i, node) in previous.enumerated() {
            if let base = ancestor, (node.ancestorIndex ?? -1) < base { ancestor = nil }
            if ancestor == nil && leaving.contains(node.path) { ancestor = i }
            if ancestor != nil && pass.indexById[node.nodeId] == nil { scene.unmount(node.nodeId) }
        }
    }

    internal func expandWindowedItems(
        _ element: inout El<State>, source: WindowedItemSource<State>,
        path: String, remount: Bool, forceAll: Bool, geometry: MemoGeometry, envHash: UInt64,
        pass: UInt64, context: inout VirtualExpansionContext
    ) {
        let prior = windowedItems.live[path]
        let version = source.version()
        let sameSource = prior?.source.identity == source.identity
        let budget = source.budget().map { max(1, $0) }
        let desired: [String]
        var pending: ArraySlice<String>
        if let prior, sameSource, prior.version == version {
            desired = prior.desired
            pending = prior.pending
        } else {
            let raw = source.keys()
            var seen: Set<String> = []
            var keys: [String] = []
            var entering: [String] = []
            keys.reserveCapacity(raw.count)
            for key in raw {
                guard seen.insert(key).inserted else {
                    let warning = "duplicate virtual item key \(String(reflecting: key)) under \(String(reflecting: path)). Give items unique keys."
                    context.duplicateKeys.append(.init(key: key, parentPath: path, siblingCount: raw.count, message: warning))
                    context.warnings.append(warning)
                    continue
                }
                keys.append(key)
                if prior?.mounted[key] == nil { entering.append(key) }
            }
            if budget != nil, entering.count > 1 {
                // Sample once. Swift's stable sort preserves paint order for
                // tied priorities, including all nonfinite values.
                var scored = entering.map { (key: $0, score: source.priority($0)) }
                scored.sort { left, right in
                    guard left.score.isFinite else { return false }
                    guard right.score.isFinite else { return true }
                    if left.score == 0 && right.score == 0 {
                        return left.score.sign == .minus && right.score.sign == .plus
                    }
                    return left.score < right.score
                }
                entering = scored.map(\.key)
            }
            desired = keys
            pending = entering[...]
        }
        let n = forceAll ? pending.count : min(pending.count, budget ?? .max)
        let admitted = Set(pending.prefix(n))
        pending = pending.dropFirst(n)
        if pending.isEmpty { pending = [] }
        var order = desired.filter { prior?.mounted[$0] != nil || admitted.contains($0) }
        let focused = focusedWindowItem(path: path)
        let pinned = focused.flatMap { desired.contains($0) ? nil : $0 }
        if let pinned { order.append(pinned) }

        var mounted: [String: MountedWindowItem<State>] = [:]
        var children: [El<State>] = []
        mounted.reserveCapacity(order.count)
        children.reserveCapacity(order.count)
        MemoScope.withVirtualListScope(cache: memo, envHash: envHash, geometry: geometry, pass: pass) { scope in
            for key in order {
                let item: MountedWindowItem<State>
                if remount, sameSource, let cached = prior?.mounted[key], cached.reads.holds(against: geometry) {
                    memo.touchEntries(ids: cached.memoIds, pass: pass)
                    cached.reads.replayWallWakes(into: geometry.wallClock)
                    item = cached
                } else {
                    scope.resetForVirtualRow()
                    scope.virtualRow = (path, key)
                    if remount { context.rebuiltWindows.insert(path) }
                    let (raw, tracked) = trackedReads { source.build(key) }
                    var candidate = raw.key(key)
                    if expandRetainedRow(&candidate, preflight: remount) {
                        if remount {
                            noteRemountBlocked(list: path, row: candidate)
                            context.remountHitNestedVirtual = true
                            return
                        }
                        retainedRegions.hasRowRegions = true
                    }
                    let itemPath = path + "/@" + (candidate.storageKeyId ?? key)
                    if !KeyDiagnostics.storageIsClean(candidate) {
                        let repaired = KeyDiagnostics.repair(candidate, at: itemPath, onDuplicate: {
                            context.duplicateKeys.append($0)
                        }) { context.keyRenames.append($0) }
                        context.keyDiagnostics.append(contentsOf: repaired.warnings)
                        candidate = repaired.tree
                    }
                    if candidate._cold?.handlersBox?.value.onPathBind != nil || !candidate.children.isEmpty {
                        bindAuthoredPaths(&candidate, path: itemPath)
                    }
                    let nested = treeContainsVirtual(candidate)
                    if nested && remount {
                        noteRemountBlocked(list: path, row: candidate)
                        context.remountHitNestedVirtual = true
                        return
                    }
                    if !candidate.children.isEmpty { candidate.sealMemo() }
                    let portal = candidate._cold?.portalData?.entries.isEmpty == false
                        || candidate.memoLayoutChildren?.traits.contains(.portal) == true
                    item = MountedWindowItem(element: candidate, memoIds: scope.allTouchedScopedIds,
                        reads: scope.topLevelReads.including(tracked), nested: nested, portal: portal)
                }
                if !item.reads.isEmpty { memo.appendViewReads(item.reads, pass: pass) }
                if item.portal { context.hasPortals = true }
                mounted[key] = item
                children.append(item.element)
            }
        }
        guard !context.remountHitNestedVirtual else { return }
        context.itemPlans[path] = AppItemWindow(source: source, version: version, desired: desired,
            pending: pending, pinned: pinned, mounted: mounted)
        element.children = children
    }
}
