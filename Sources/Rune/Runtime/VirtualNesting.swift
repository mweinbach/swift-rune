import Foundation

// MARK: - Nested virtual lists (`#956`) & landing unmounted virtual rows (`#972`)
//
// Upstream: `crates/rune/src/el/virtual_list.rs` (`VirtualList::{nested, tail, at, locate}`),
// `runtime/commit/measure.rs` (`top`/`tail` from the laid-out list, the `nested` test),
// `runtime/scroll/offset.rs` (`anchor_offset`'s virtual-row fallback and the landing re-commits).

/// An anchored jump (`Tx.scrollKeyTo`) the runtime places again once the virtual rows it lands
/// on have mounted (`scroll_to_offsets`' landing loop).
internal struct ScrollKeyLanding: Equatable, Sendable {
    /// Landing re-commits a jump takes at most (`for _ in 0..3` in `scroll_to_offsets`).
    static let maxRounds: Int = 3

    var request: ScrollOffsetRequest
    /// How many landing re-commits have placed it again so far.
    var round: Int
}

/// The anchored jumps of the last commit, and those queued to be placed again by the next.
internal struct ScrollKeyLandings: Equatable, Sendable {
    /// Jumps the commit in progress landed (`anchors` in `scroll_to_offsets`).
    var landed: [ScrollKeyLanding] = []
    /// Jumps the next commit places again from its layout.
    var pending: [ScrollKeyLanding] = []

    /// Whether a landing re-commit is due.
    var awaiting: Bool { !pending.isEmpty }
    var refining: Bool { !landed.isEmpty && landed.allSatisfy { $0.round > 0 } }

    /// Takes the jumps queued for this commit, ahead of the commit's own requests.
    mutating func take(_ requests: [ScrollOffsetRequest]) -> [ScrollKeyLanding] {
        let again = pending
        pending.removeAll(keepingCapacity: true)
        landed.removeAll(keepingCapacity: true)
        return again + requests.map { ScrollKeyLanding(request: $0, round: 0) }
    }

    /// Notes an anchored jump the commit landed.
    mutating func land(_ landing: ScrollKeyLanding) {
        landed.append(landing)
    }

    /// After the commit: while the jumps moved a virtual window (`virtual_window_changed`), each
    /// is placed again by the next commit, up to `maxRounds` times. Returns whether one is queued.
    mutating func finish(windowsMoved: Bool) -> Bool {
        defer { landed.removeAll(keepingCapacity: true) }
        guard windowsMoved else { return false }
        pending = landed.compactMap { l in
            l.round < ScrollKeyLanding.maxRounds ? ScrollKeyLanding(request: l.request, round: l.round + 1) : nil
        }
        return !pending.isEmpty
    }
}

extension Runtime {
    /// A list in a row of another list windows against that list's viewport too: another list's
    /// path is a strict ancestor of `path`, under the same scroll path (`measure.rs`, `nested`).
    static func virtualListIsNested<Paths: Sequence>(path: String, scrollPath: String, lists: Paths) -> Bool
        where Paths.Element == String {
        lists.contains { p in p.hasPrefix(scrollPath) && path.hasPrefix(p + "/") }
    }

    /// Records where the laid-out list `listIdx` starts in the content of its viewport `scrollIdx`
    /// (`VirtualList::top`) and, for a nested list, what the viewport's content holds under it, for
    /// its window while the viewport holds its end (`VirtualList::tail`) (`measure.rs`).
    static func measureVirtualPlacement(
        _ v: inout RuntimeVirtualListState,
        listIdx: Int,
        scrollIdx: Int,
        nodes: [FlatNode]
    ) {
        let list = nodes[listIdx].unscrolledRect
        let scroll = nodes[scrollIdx].unscrolledRect
        // A horizontal list stands along X (`measure_virtuals`: `c_pos - s_pos`).
        let h = v.axis.horizontal
        v.top = max(0, h ? list.left - scroll.left : list.top - scroll.top)
        if v.nested {
            var bottom: Float = 0
            for n in nodes where n.parentIndex == scrollIdx {
                let r = n.unscrolledRect
                bottom = max(bottom, h ? r.left + r.width : r.top + r.height)
            }
            v.tail = max(0, bottom - (h ? list.left + list.width : list.top + list.height))
        }
    }

    /// Try the literal selector first, then a mark anywhere under the named row.
    internal func mountedScrollAnchor(key: String, center: Bool = false) -> (index: Int, top: Float)? {
        func find(scope: String?, mark: String) -> (Int, Float)? {
            func inside(_ index: Int) -> Bool {
                guard let scope else { return true }
                var ancestor = flatNodes[index].parentIndex
                while let p = ancestor {
                    let n = flatNodes[p]
                    if selectsElementSelector(scope, path: n.path, key: n.key) { return true }
                    ancestor = n.parentIndex
                }
                return false
            }
            if let i = flatNodes.indices.first(where: { i in
                let n = flatNodes[i]
                return selectsElementSelector(mark, path: n.path, key: n.key) && inside(i) && !subtreeExiting(i)
            }) {
                let rect = flatNodes[i].targetRect
                return (i, center ? rect.top + rect.height * 0.5 : rect.top)
            }
            return highlightTargetWithNode(selector: mark, inlineMetrics: center, including: {
                inside($0) && !self.subtreeExiting($0)
            }).map { ($0.nodeIndex, center ? ($0.rect.top + $0.rect.bottom) * 0.5 : $0.rect.top) }
        }
        if let target = find(scope: nil, mark: key) { return target }
        let decoded = VirtualRowSelector.decodedPath(key)
        if !key.utf8.elementsEqual(decoded.utf8), let target = find(scope: nil, mark: decoded) { return target }
        for slash in decoded.utf8.indices.reversed() where decoded.utf8[slash] == 0x2F {
            let scope = String(decoded[..<slash])
            let mark = String(decoded[decoded.utf8.index(after: slash)...])
            if let target = find(scope: scope, mark: mark) { return target }
        }
        return nil
    }

    /// Resolve an element or text mark using its mounted geometry. Before
    /// mounting we can only estimate the containing row. Its actual mark
    /// is positioned by the next landing after the window changes.
    internal func anchoredScrollOffset(_ request: ScrollOffsetRequest) -> (viewport: Int, offset: Double)? {
        let center = request.centerAnchor
        let at = request.y64 ?? 0
        if let target = mountedScrollAnchor(key: request.key, center: center) {
            var owner: Int? = target.index
            while let index = owner, !flatNodes[index].el.layout.scrollAxes.contains(.vertical) {
                owner = flatNodes[index].parentIndex
            }
            guard let owner else { return nil }
            let viewport = flatNodes[owner]
            let rect = MotionRect.fromXYWH(0, target.top, 0, 0)
            let top = revealContentTop(node: target.index, rect: rect, viewport: owner,
                                       offset: scrollOffsets[viewport.path]?.y ?? 0)
            let raw = max(0, top - at)
            let scale = Double(max(1, pixelScale))
            return (owner, center ? (raw * scale).rounded() / scale : raw)
        }
        guard let row = resolveVirtualRowBounds(forKey: request.key, scope: nil) else { return nil }
        return (row.vIdx, max(0, row.itemTop + (center ? row.itemH * 0.5 : 0) - at))
    }

    /// After a commit: while the anchored jumps it landed moved a virtual window, the next commit
    /// (at once, so the rows the jump mounts show without fading in) places them again.
    internal func finishScrollKeyLandings(anyVirtualList: Bool) {
        guard !scrollKeyLandings.landed.isEmpty else { return }
        // The first landing shifts the window. Subsequent passes close a
        // visible gap only. Overscan has a separate, bounded frame budget.
        let moved = anyVirtualList && anyVirtualListNeedsWindow(visibleOnly: scrollKeyLandings.refining)
        if scrollKeyLandings.finish(windowsMoved: moved) {
            // A jump is at once, and so are the rows it mounts: none fades in where it lands.
            requestInstantGeometryCommit()
            needsCommit = true
            // The jump moved a virtual window (`virtual_window_changed`, frame.rs:672): `VIRTUAL`.
            commitWhyPending |= CommitWhy.virtual
        }
    }
}
