import RuneMotion

/// Local edge geometry of a still-mounted, in-flow child on the two sides
/// of a commit. Its sibling index is the original tree order, independent
/// of the new visual order or RTL mirroring.
internal struct SurvivingSibling: Equatable {
    let oldIndex: Int
    let newIndex: Int
    let oldStart: Float
    let oldEnd: Float
    let newStart: Float
    let newEnd: Float
    var midpoint: Float { 0.5 * (oldStart + oldEnd) }
}

/// Select the nearest surviving edges on either side of a disappearing
/// flex slot. A small stack scans once. Large stacks use a stable midpoint
/// sort and prefix/suffix extrema so many exits share the same search.
internal struct SiblingIndex {
    private struct Best {
        let index: Int
        let tied: Bool
    }
    private let sorted: [SurvivingSibling]
    private let lower: [Best]
    private let upper: [Best]

    init(_ siblings: [SurvivingSibling]) {
        guard siblings.count > 16,
              siblings.allSatisfy({ $0.oldStart.isFinite && $0.oldEnd.isFinite && $0.midpoint.isFinite }) else {
            sorted = siblings
            lower = []
            upper = []
            return
        }
        let sorted = siblings.sorted { $0.midpoint < $1.midpoint }
        self.sorted = sorted
        let n = sorted.count
        var lower: [Best] = []
        lower.reserveCapacity(n)
        lower.append(Best(index: 0, tied: false))
        for i in 1..<n {
            let previous = lower[i - 1]
            let a = sorted[i], b = sorted[previous.index]
            if a.oldEnd > b.oldEnd || (a.oldEnd == b.oldEnd && a.oldStart > b.oldStart) {
                lower.append(Best(index: i, tied: false))
            } else if a.oldEnd == b.oldEnd && a.oldStart == b.oldStart {
                lower.append(Best(index: previous.index, tied: true))
            } else { lower.append(previous) }
        }
        var upper = [Best](repeating: Best(index: n - 1, tied: false), count: n)
        for i in (0..<(n - 1)).reversed() {
            let next = upper[i + 1]
            let a = sorted[i], b = sorted[next.index]
            if a.oldStart < b.oldStart || (a.oldStart == b.oldStart && a.oldEnd < b.oldEnd) {
                upper[i] = Best(index: i, tied: false)
            } else if a.oldStart == b.oldStart && a.oldEnd == b.oldEnd {
                upper[i] = Best(index: i, tied: true)
            } else { upper[i] = next }
        }
        self.lower = lower
        self.upper = upper
    }

    private static func consider(_ candidate: SurvivingSibling, previous: Int, lower: Bool,
                                 winner: inout SurvivingSibling?) {
        guard let best = winner else { winner = candidate; return }
        let better: Bool
        if candidate.oldStart == best.oldStart && candidate.oldEnd == best.oldEnd {
            better = abs(candidate.oldIndex - previous) < abs(best.oldIndex - previous)
        } else if lower {
            better = candidate.oldEnd > best.oldEnd ||
                (candidate.oldEnd == best.oldEnd && candidate.oldStart > best.oldStart)
        } else {
            better = candidate.oldStart < best.oldStart ||
                (candidate.oldStart == best.oldStart && candidate.oldEnd < best.oldEnd)
        }
        if better { winner = candidate }
    }

    private func partition(_ before: (Float) -> Bool) -> Int {
        var low = 0, high = sorted.count
        while low < high {
            let i = low + ((high - low) >> 1)
            if before(sorted[i].midpoint) { low = i + 1 } else { high = i }
        }
        return low
    }

    private func extremum(_ best: Best, through end: Int, previous: Int, lower: Bool) -> SurvivingSibling? {
        let first = sorted[best.index]
        if !best.tied { return first }
        var winner: SurvivingSibling?
        for i in best.index..<end {
            if sorted[i].midpoint != first.midpoint { break }
            Self.consider(sorted[i], previous: previous, lower: lower, winner: &winner)
        }
        return winner
    }

    func neighbors(_ previous: Int, start: Float, mid: Float, exiting: Bool, reverse: Bool)
        -> (lower: SurvivingSibling?, upper: SurvivingSibling?) {
        if lower.isEmpty || !mid.isFinite {
            return Self.scan(sorted, previous: previous, start: start, mid: mid, exiting: exiting, reverse: reverse)
        }
        let first = partition { abs($0 - mid) > 1e-4 && $0 < mid }
        let end = partition { !(abs($0 - mid) > 1e-4 && $0 > mid) }
        var lo = first > 0 ? extremum(lower[first - 1], through: first, previous: previous, lower: true) : nil
        var hi = end < sorted.count ? extremum(upper[end], through: sorted.count, previous: previous, lower: false) : nil
        for index in first..<end {
            let item = sorted[index]
            let before = exiting ? item.oldEnd <= start : (reverse ? item.oldIndex > previous : item.oldIndex < previous)
            if before { Self.consider(item, previous: previous, lower: true, winner: &lo) }
            else { Self.consider(item, previous: previous, lower: false, winner: &hi) }
        }
        return (lo, hi)
    }

    static func scan(_ siblings: [SurvivingSibling], previous: Int, start: Float, mid: Float,
                     exiting: Bool, reverse: Bool) -> (SurvivingSibling?, SurvivingSibling?) {
        var lo: SurvivingSibling?, hi: SurvivingSibling?
        for item in siblings {
            let before: Bool
            if abs(item.midpoint - mid) > 1e-4 { before = item.midpoint < mid }
            else if exiting { before = item.oldEnd <= start }
            else { before = reverse ? item.oldIndex > previous : item.oldIndex < previous }
            if before { consider(item, previous: previous, lower: true, winner: &lo) }
            else { consider(item, previous: previous, lower: false, winner: &hi) }
        }
        return (lo, hi)
    }
}

internal struct RevivedExit {
    let id: NodeId
    let parent: NodeId
    let local: MotionRect
    let ordinal: Int
}

private struct ExitAxis {
    let horizontal: Bool
    let reverse: Bool
    func edges(_ rect: MotionRect) -> (Float, Float) {
        horizontal ? (rect.left, rect.right) : (rect.top, rect.bottom)
    }
}

private struct ExitTarget {
    let id: NodeId
    let parent: Int
    let oldIndex: Int
    let continuing: Bool
    let instant: Bool
}

internal extension El {
    var isCollapsingExit: Bool { runtimeExtra("rune.exit.collapsing") as? Bool == true }
}

extension Runtime {
    private func collapseAxis(_ index: Int) -> ExitAxis? {
        let node = flatNodes[index]
        let style = node.el.layout
        guard !node.isHidden, node.el.growthSpec == nil, node.el.virtualEstimate == nil,
              !node.el.hasCopyableTextStorage, !node.el.hasEditLens, style.displayMode == .flex,
              !style.wrap && !style.wrapReverse else { return nil }
        switch style.direction {
        case .column: return ExitAxis(horizontal: false, reverse: false)
        case .columnReverse: return ExitAxis(horizontal: false, reverse: true)
        case .row: return ExitAxis(horizontal: true, reverse: node.flow == .rtl)
        case .rowReverse: return ExitAxis(horizontal: true, reverse: node.flow == .ltr)
        }
    }

    /// The old tree is no longer mounted. Scene.commit has already made the
    /// presence decision, so an unseen, instant or matched removal cannot
    /// accidentally acquire a frame animation here.
    internal func collapseHeldExits(
        previous: [FlatNode], previousIndex: [NodeId: Int], revived: [RevivedExit],
        specs: [NodeSpec], commit: TxCommit, cut: Bool, motion: MotionSource?
    ) {
        guard !exitPaintSlots.isEmpty, !cut, !commit.lands, !reducedMotion else { return }
        var axes: [Int: ExitAxis] = [:]
        var plans: [ExitTarget] = []
        for (id, slot) in exitPaintSlots {
            guard case .exiting = scene.phase(id), !activeFlightIds.contains(id),
                  let parent = nodeIndexById[slot.parent], let old = exitingSnapshots[id],
                  !old.isHidden, !old.el.layout.isAbsolute else { continue }
            let existing = previousIndex[id] == nil
            let parentEl = flatNodes[parent].el
            let parentInstant = parentEl.hasInstantChanges && !(old.el.hasAnimatedChanges && !old.el.hasInstantChanges)
            let instant = parentInstant || commit.snaps
            if existing {
                guard old.el.isCollapsingExit else { continue }
            } else {
                guard !instant, old.el.exitDelay <= 0,
                      (parentEl.childExitTransition ?? old.el.transition)?.popLayout == false else { continue }
            }
            if axes[parent] == nil {
                guard let axis = collapseAxis(parent) else { continue }
                axes[parent] = axis
            }
            plans.append(ExitTarget(id: id, parent: parent, oldIndex: previousIndex[id] ?? previous.count + slot.ordinal,
                                    continuing: existing, instant: instant))
        }
        if plans.isEmpty { return }
        var byParent: [Int: [SurvivingSibling]] = [:]
        func append(_ id: NodeId, parent: NodeId, index: Int, local: MotionRect) {
            guard let target = nodeIndexById[parent], let axis = axes[target],
                  let i = nodeIndexById[id], flatNodes[i].parentIndex == target,
                  !flatNodes[i].isHidden, !flatNodes[i].el.layout.isAbsolute else { return }
            let old = axis.edges(local)
            let new = axis.edges(flatNodes[i].localRect)
            byParent[target, default: []].append(SurvivingSibling(
                oldIndex: index, newIndex: i, oldStart: old.0, oldEnd: old.1, newStart: new.0, newEnd: new.1))
        }
        for index in previous.indices {
            guard let parent = previous[index].parentIndex, !previous[index].isHidden,
                  !previous[index].el.layout.isAbsolute else { continue }
            append(previous[index].nodeId, parent: previous[parent].nodeId, index: index, local: previous[index].localRect)
        }
        for item in revived.sorted(by: { $0.ordinal < $1.ordinal }) {
            append(item.id, parent: item.parent, index: previous.count + item.ordinal, local: item.local)
        }
        let indexes = byParent.mapValues(SiblingIndex.init)
        for plan in plans {
            guard let axis = axes[plan.parent], var old = exitingSnapshots[plan.id] else { continue }
            let (start, end) = axis.edges(old.localRect)
            let (lo, hi) = indexes[plan.parent]?.neighbors(plan.oldIndex, start: start, mid: 0.5 * (start + end),
                                                          exiting: plan.continuing, reverse: axis.reverse) ?? (nil, nil)
            let seam: Float
            switch (lo, hi) {
            case let (a?, b?): seam = 0.5 * (a.newEnd + b.newStart)
            case let (a?, nil): seam = a.newEnd
            case let (nil, b?): seam = b.newStart
            case (nil, nil): seam = axis.reverse ? end : start
            }
            if axis.horizontal { old.localRect.left = seam; old.localRect.right = seam }
            else { old.localRect.top = seam; old.localRect.bottom = seam }
            let goal = old.localRect
            let prior = scene.store.target(plan.id, Props.FRAME) ?? scene.get(plan.id, Props.FRAME)
            if !plan.continuing || prior != goal {
                let sibling = (hi ?? lo)?.newIndex
                let anim: LayoutAnim
                if plan.continuing && (plan.instant || activeResizeSnap) { anim = .instant }
                else if let sibling, let configured = specs[sibling].layoutAnim { anim = configured }
                else if let motion { anim = LayoutAnim(x: motion.anim, y: motion.anim) }
                else if let explicit = old.el.layoutAnim { anim = explicit }
                else { anim = LayoutAnim(old.el.styleSpring ?? MotionTokens.DEFAULT) }
                scene.setFrame(plan.id, goal, anim)
            }
            if !plan.continuing {
                var content = old.el
                content.runtimeExtras["rune.exit.collapsing"] = true
                old.el = content.clip()
                old.paintTraits.remove([.plainBox, .offscreenGeometry])
            }
            exitingSnapshots[plan.id] = old
        }
    }
}
