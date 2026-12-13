import Foundation
import RuneMotion

// MARK: - Unseen Presence Runtime (`crates/rune/src/runtime/motion/unseen_presence.rs`)

internal struct UnseenPresenceState: Sendable {
    struct Node: Sendable {
        var origin: Vec2
        var scrollIndex: Int?
        var parent: NodeId?
    }

    struct Scroll: Sendable {
        var path: String
        var origin: Vec2
        var offset: Vec2

        func contentPosition(of point: Vec2) -> Vec2 {
            Vec2(point.x - origin.x + offset.x, point.y - origin.y + offset.y)
        }
    }

    var indexById: [NodeId: Int] = [:]
    var nodes: [Node] = []
    var scrolls: [Int: Scroll] = [:]

    func node(_ id: NodeId) -> Node? {
        indexById[id].map { nodes[$0] }
    }

    /// Compare in each commit's scroll content coordinates. Viewport indices may change
    /// during a reorder, while their paths remain stable.
    func stayedInScrollSpace(_ old: Node, new: Node, in next: Self) -> Bool {
        let before = old.scrollIndex.flatMap { scrolls[$0] }
        let after = new.scrollIndex.flatMap { next.scrolls[$0] }
        guard before?.path == after?.path else { return false }
        let a = before?.contentPosition(of: old.origin) ?? old.origin
        let b = after?.contentPosition(of: new.origin) ?? new.origin
        return abs(a.x - b.x) <= 1.5 && abs(a.y - b.y) <= 1.5
    }
}

fileprivate let kitVirtualSpacerKey = "kitVirtualSpacer"

extension El {
    /// Marks a list rows container with its full logical item keys so `UnseenPresence` knows when a filter replaced what the reader saw (`VirtualList::replaced_view`).
    public func kitFilterKeys(_ keys: [String]) -> Self {
        var copy = self
        copy.kitFilterKeysValue = keys.isEmpty ? nil : keys
        return copy
    }

    /// Marks an element as a virtual list spacer so `GrowthStack` does not track or hold closing space for it.
    public func kitVirtualSpacer(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.runtimeExtras[kitVirtualSpacerKey] = enabled
        return copy
    }

    internal var isKitVirtualSpacer: Bool {
        (runtimeExtras[kitVirtualSpacerKey] as? Bool) ?? false
    }
}

/// Tracks last-frame visibility and inherited opacity for `unseen_presence.rs` parity:
/// - offscreen/invisible nodes mount and update colors at once (`entersUnseen`)
/// - offscreen/faded-out exiting nodes unmount instead of running invisible exits (`endUnseenExits`)
/// - already-mounted unseen rows in a filtered list that replaced the viewport re-enter with a fade (`reenterUnseenRow`).
internal struct KitUnseenPresenceState {
    struct PaintedNode {
        var parent: NodeId?
        var visible: Bool
        var inView: Bool
        var geometricallyInView: Bool
        var inheritedOpacity: Float
        var drawn: MotionRect
        var stickyShift: Vec2

        mutating func update(_ sample: Self) {
            let saw = inView || sample.inView
            let onScreen = geometricallyInView || sample.geometricallyInView
            self = sample
            inView = saw
            geometricallyInView = onScreen
        }
    }

    /// Retained paint order lets adjacent draws update consecutive slots directly. The ID
    /// index also addresses raised nodes, matched flights, and duplicate draws out of order.
    struct PaintedFrame {
        struct Entry {
            var id: NodeId
            var sample: PaintedNode
            var frame: UInt64
        }
        private var entries: [Entry] = []
        private var indices: [NodeId: Int] = [:]
        private var frame: UInt64 = 0
        private var seen = 0
        private var cursor = 0

        mutating func begin() {
            // Limit retained slots as a virtual list visits new rows. Keep capacity for
            // ordinary window sizes so steady scrolling does not repeatedly reallocate.
            if seen < entries.count / 2 || frame == .max {
                let keep = entries.count <= 4096
                entries.removeAll(keepingCapacity: keep)
                indices.removeAll(keepingCapacity: keep)
            }
            frame &+= 1
            cursor = 0
            seen = 0
        }

        private func index(of id: NodeId) -> Int? {
            guard let i = indices[id], entries[i].frame == frame else { return nil }
            return i
        }

        subscript(id: NodeId) -> PaintedNode? {
            index(of: id).map { entries[$0].sample }
        }

        mutating func record(_ id: NodeId, sample: PaintedNode) {
            let i: Int
            if cursor < entries.count && entries[cursor].id == id {
                i = cursor
            } else if let existing = indices[id] {
                i = existing
            } else {
                indices[id] = entries.count
                entries.append(Entry(id: id, sample: sample, frame: frame))
                cursor = entries.count
                seen += 1
                return
            }
            cursor = i + 1
            if entries[i].frame == frame {
                entries[i].sample.update(sample)
            } else {
                entries[i].frame = frame
                entries[i].sample = sample
                seen += 1
            }
        }

        mutating func updateOpacity(_ id: NodeId, opacity: Float) {
            guard let i = index(of: id) else { return }
            entries[i].sample.inheritedOpacity = opacity
            entries[i].sample.inView = entries[i].sample.geometricallyInView && opacity >= (1.0 / 512.0)
        }

        func visibleAncestors() -> Set<NodeId> {
            var ancestors: Set<NodeId> = []
            for entry in entries where entry.frame == frame && entry.sample.inView {
                var parent = entry.sample.parent
                while let id = parent, ancestors.insert(id).inserted {
                    parent = self[id]?.parent
                }
            }
            return ancestors
        }
    }

    private(set) var frameById = PaintedFrame()
    private(set) var offscreenEntrances: [NodeId] = []
    var hasBuilt = false
    private var filterContainerIndices: [Int] = []
    var prevFilterStateById: [NodeId: (keys: [String], seenChildKeys: Set<String>)] = [:]

    mutating func beginFrame() {
        frameById.begin()
        offscreenEntrances.removeAll(keepingCapacity: true)
    }

    mutating func recordFrameNode(
        _ node: Presented, visible: Bool, inView: Bool, geometricallyInView: Bool,
        inhOpacity: Float, drawn: MotionRect, ownStickyShift: Vec2
    ) {
        hasBuilt = true
        let sample = PaintedNode(parent: node.parent, visible: visible, inView: inView,
                                 geometricallyInView: geometricallyInView, inheritedOpacity: inhOpacity,
                                 drawn: drawn, stickyShift: ownStickyShift)
        frameById.record(node.id, sample: sample)
        if node.phase == .entering && !geometricallyInView { offscreenEntrances.append(node.id) }
    }

    /// Native paint already computed the transformed bounds and inherited clip. Filter bleed
    /// counts when choosing a drawn anchor, while an entrance needs strictly positive coverage.
    mutating func recordNativeFrameNode(
        _ node: Presented, rect: MotionRect, drawn: MotionRect, scale: Vec2, turn: Turn?,
        localClip: MotionRect?, screenClip: MotionRect, margin: Float,
        bypassClip: Bool, opacity: Float, sticky: Vec2
    ) {
        var clip = localClip
        if let reveal = node.revealClip { clip = clip.map { intersectRects($0, reveal) } ?? reveal }
        if !node.mask.isNone {
            let inset = node.mask.inset
            let masked = MotionRect(left: rect.left + inset.left * scale.x, top: rect.top + inset.top * scale.y,
                                    right: rect.right - inset.right * scale.x, bottom: rect.bottom - inset.bottom * scale.y)
            clip = clip.map { intersectRects($0, masked) } ?? masked
        }

        func overlaps(_ bounds: MotionRect, _ clip: MotionRect, _ margin: Float) -> Bool {
            clip.width > 0 && clip.height > 0 && bounds.right >= clip.left - margin
                && bounds.left <= clip.right + margin && bounds.bottom >= clip.top - margin
                && bounds.top <= clip.bottom + margin
        }

        let visible = bypassClip || (overlaps(drawn, screenClip, margin)
            && (clip.map { overlaps(rect, $0, margin) } ?? true))
        let geometricallyInView: Bool
        if bypassClip {
            geometricallyInView = true
        } else {
            let local = clip.map { intersectRects(rect, $0) } ?? rect
            let showing = intersectRects(turn?.bbox(local) ?? local, screenClip)
            geometricallyInView = local.width > 0 && local.height > 0 && showing.width > 0.001 && showing.height > 0.001
        }
        recordFrameNode(node, visible: visible, inView: opacity >= (1.0 / 512.0) && geometricallyInView,
                        geometricallyInView: geometricallyInView, inhOpacity: opacity,
                        drawn: drawn, ownStickyShift: sticky)
    }

    mutating func updateCycleOpacity(_ id: NodeId, opacity: Float) {
        frameById.updateOpacity(id, opacity: opacity)
    }

    /// Marks ancestors of seen nodes as seen (`mark_ancestors`), matching `unseen_presence.rs`.
    func markAncestors<S>(_ nodes: [Runtime<S>.FlatNode], _ flags: inout [Bool]) {
        guard flags.count == nodes.count else { return }
        for i in nodes.indices.reversed() {
            if flags[i], let p = nodes[i].parentIndex, p < i {
                flags[p] = true
            }
        }
    }

    /// Per node of `prevNodes`: neither it nor anything under it drew in the last frame.
    func drewNothing<S>(nodes: [Runtime<S>.FlatNode]) -> [Bool] {
        guard hasBuilt, !nodes.isEmpty else { return [] }
        var hidden: [Bool] = []
        drewNothing(nodes: nodes, in: nodes.indices, into: &hidden)
        return hidden
    }

    /// A hover change usually concerns one visible node. An invisible container can still
    /// have visible children, so share the full projection if a query needs that information.
    func drewNothing<S>(at index: Int, nodes: [Runtime<S>.FlatNode], cached: inout [Bool]?) -> Bool {
        guard hasBuilt else { return false }
        if let cached { return cached[index] }
        let sample = frameById[nodes[index].nodeId]
        if (sample?.inheritedOpacity ?? 1) < (1.0 / 512.0) { return true }
        if sample?.visible == true { return false }
        let next = index + 1
        if next == nodes.count || nodes[next].parentIndex != index { return true }
        let hidden = drewNothing(nodes: nodes)
        cached = hidden
        return hidden[index]
    }

    /// A complete preorder subtree has the same draw flags as that part of the full tree.
    private func drewNothing<S>(nodes: [Runtime<S>.FlatNode], in range: Range<Int>, into hidden: inout [Bool]) {
        hidden.removeAll(keepingCapacity: true)
        hidden.append(contentsOf: repeatElement(true, count: range.count))
        let start = range.lowerBound
        for i in range.reversed() {
            let sample = frameById[nodes[i].nodeId]
            if !hidden[i - start] || sample?.visible == true {
                // A child can overflow a clipped or transparent parent's own bounds.
                // Propagate its draw before applying this node's opacity cutoff.
                if let parent = nodes[i].parentIndex, parent >= start && parent < i { hidden[parent - start] = false }
                hidden[i - start] = (sample?.inheritedOpacity ?? 1) < (1.0 / 512.0)
            }
        }
    }

    /// With instant motion only departing nodes need a draw test. Walk their prior
    /// subtrees once, including any visible descendants that survived a reparent.
    func hiddenOmissions<S>(nodes: [Runtime<S>.FlatNode], omitted: [Int]) -> [NodeId] {
        guard !omitted.isEmpty else { return [] }
        if omitted.count > nodes.count / 4 {
            // A wholesale replacement costs less as a linear traversal and preserves
            // the original unmount order without sorting the entire departing tree.
            var departed = [Bool](repeating: false, count: nodes.count)
            for i in omitted { departed[i] = true }
            let hidden = drewNothing(nodes: nodes)
            return nodes.indices.compactMap { departed[$0] && hidden[$0] ? nodes[$0].nodeId : nil }
        }
        let indices = omitted.sorted()
        var hidden: [Bool] = []
        var output: [NodeId] = []
        var next = 0
        while next < indices.count {
            let start = indices[next]
            var end = start + 1
            while end < nodes.count, let parent = nodes[end].parentIndex, parent >= start && parent < end {
                end += 1
            }
            drewNothing(nodes: nodes, in: start..<end, into: &hidden)
            while next < indices.count && indices[next] < end {
                let i = indices[next]
                if hidden[i - start] { output.append(nodes[i].nodeId) }
                next += 1
            }
        }
        return output
    }

    /// Per node of `newNodes`: neither it nor anything under it drew last frame, and none of its
    /// swept path lands in sight (inside window + ancestor clips, non-transparent) in this layout.
    func unseenBeforeAndAfter<S>(
        prevNodes: [Runtime<S>.FlatNode],
        previousIndexById: [NodeId: Int],
        newNodes: [Runtime<S>.FlatNode],
        scrolls: [String: Vec2],
        scrollMax: [String: Vec2],
        wasPinnedToBottom: Set<String>,
        viewport: Vec2,
        shadowMargin: (NodeId, [Shadow]) -> Float
    ) -> (unseenNew: [Bool], unseenPrevIds: Set<NodeId>) {
        let nothing = drewNothing(nodes: prevNodes)
        guard !nothing.isEmpty else { return ([], []) }

        var unseenPrevIds: Set<NodeId> = []
        for i in prevNodes.indices where nothing[i] {
            unseenPrevIds.insert(prevNodes[i].nodeId)
        }

        let mounts = newNodes.count > prevNodes.count
        if unseenPrevIds.isEmpty && !mounts {
            return ([], unseenPrevIds)
        }

        let windowRect = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        var inner: [(clip: MotionRect, shiftMin: Vec2, shiftMax: Vec2)] = Array(
            repeating: (windowRect, .zero, .zero),
            count: newNodes.count
        )
        var after = Array(repeating: false, count: newNodes.count)
        var alpha = Array(repeating: Float(1.0), count: newNodes.count)

        for i in newNodes.indices {
            let n = newNodes[i]
            let el = n.el
            let hasLoopOrLiveOpacity = el.loopingSpec != nil || el.liveBindings.contains { $0.target == .opacity }
            let ownOpacity: Float
            if hasLoopOrLiveOpacity {
                ownOpacity = 1.0
            } else {
                // A group can reveal by hover or focus during a layout spring.
                // Keep its actions moving with it even while they rest hidden.
                let maximum = el.groupOpacity.map { max(0, $0.rest, $0.hovered) } ?? 1
                ownOpacity = el.opacity * maximum
            }
            let parentAlpha: Float = {
                if let p = n.parentIndex, p < i { return alpha[p] }
                return 1.0
            }()
            alpha[i] = ownOpacity * parentAlpha

            let (parentClip, parentShiftMin, parentShiftMax): (MotionRect, Vec2, Vec2) = {
                if let p = n.parentIndex, el.anchor == nil {
                    if p < i {
                        return inner[p]
                    } else {
                        after[i] = true
                        return (windowRect, .zero, .zero)
                    }
                }
                return (windowRect, .zero, .zero)
            }()

            // A stuck ancestor draws where it's held, not where scrolling puts it: subtract last
            // frame's own sticky shift so it and its children stay inside the viewport clip.
            let previousPaint = frameById[n.nodeId]
            let ownSticky = previousPaint?.stickyShift ?? .zero
            let stickyMin = Vec2(parentShiftMin.x - ownSticky.x, parentShiftMin.y - ownSticky.y)
            let stickyMax = Vec2(parentShiftMax.x - ownSticky.x, parentShiftMax.y - ownSticky.y)

            // `n.targetRect` is already in scrolled window coordinates after `shiftFlatAndSpecsForScrollDeltas`,
            // while descendants also need scroll-range sweep for scrolled children.
            let t = n.targetRect
            let r = MotionRect(
                left: t.left - stickyMax.x,
                top: t.top - stickyMax.y,
                right: t.right - stickyMin.x,
                bottom: t.bottom - stickyMin.y
            )
            let swept: MotionRect
            if let oldIdx = previousIndexById[n.nodeId],
               prevNodes[oldIdx].targetRect.width > 0 || prevNodes[oldIdx].targetRect.height > 0,
               let drawn = previousPaint?.drawn {
                swept = MotionRect(
                    left: min(drawn.left, r.left),
                    top: min(drawn.top, r.top),
                    right: max(drawn.right, r.right),
                    bottom: max(drawn.bottom, r.bottom)
                )
            } else {
                swept = r
            }

            let margin = shadowMargin(n.nodeId, el.shadows) + el.blur * 3.0 + (el.focusable ? 4.0 : 0.0)

            if alpha[i] >= (1.0 / 512.0),
               parentClip.width > 0, parentClip.height > 0,
               swept.right > parentClip.left - margin,
               swept.left < parentClip.right + margin,
               swept.bottom > parentClip.top - margin,
               swept.top < parentClip.bottom + margin {
                after[i] = true
            }

            let nextClip: MotionRect
            if el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil || el.clipFade != nil || !el.layout.scrollAxes.isEmpty {
                nextClip = el.childClipAxes.intersect(parentClip, swept)
            } else {
                nextClip = parentClip
            }

            // Include child-scroll slack if this node scrolls
            var nextMin = stickyMin
            var nextMax = stickyMax
            if !el.layout.scrollAxes.isEmpty {
                let off = scrolls[n.path] ?? .zero
                let maxExt = scrollMax[n.path] ?? .zero
                let ox0 = el.layout.scrollAxes.contains(.horizontal) ? off.x : 0
                let ox1 = ox0.clamped(to: 0...max(0, maxExt.x))
                let oy0 = el.layout.scrollAxes.contains(.vertical) ? off.y : 0
                let oy1 = (el.layout.stickBottom && wasPinnedToBottom.contains(n.path))
                    ? max(0, maxExt.y)
                    : oy0.clamped(to: 0...max(0, maxExt.y))
                // `targetRect` of children has `-off` applied in `.ltr` and `+off` in `.rtl`;
                // clamping difference captures scroll correction on the matching sign.
                let dx0 = (n.flow == .rtl) ? (ox0 - ox1) : (ox1 - ox0)
                let dy0 = oy1 - oy0
                nextMin = Vec2(nextMin.x + min(0, dx0), nextMin.y + min(0, dy0))
                nextMax = Vec2(nextMax.x + max(0, dx0), nextMax.y + max(0, dy0))
            }

            inner[i] = (nextClip, nextMin, nextMax)
        }

        markAncestors(newNodes, &after)

        let unseenNew: [Bool] = newNodes.indices.map { i in
            !after[i] && (previousIndexById[newNodes[i].nodeId].map { nothing[$0] } ?? true)
        }
        return (unseenNew, unseenPrevIds)
    }

    /// Detects list containers whose key set changed and dropped all previously seen row keys (`replaced_view`),
    /// returning the set of row container `NodeId`s that replaced what the reader saw.
    mutating func updateFilterReplacedContainers<S>(newNodes: [Runtime<S>.FlatNode], filterIndices: [Int]) -> Set<NodeId> {
        var replaced: Set<NodeId> = []
        var next: [NodeId: (keys: [String], seenChildKeys: Set<String>)] = [:]
        filterContainerIndices = filterIndices
        for i in filterIndices {
            let node = newNodes[i]
            guard let keys = node.el.kitFilterKeysValue, !keys.isEmpty else { continue }
            if isFilterReplaced(containerId: node.nodeId, newKeys: keys) {
                replaced.insert(node.nodeId)
            }
            // Painting supplies the set of visible keys for the next commit.
            next[node.nodeId] = (keys, [])
        }
        prevFilterStateById = next
        return replaced
    }

    /// True when `containerId` has filter keys that changed and dropped every seen row from the prior build.
    func isFilterReplaced(containerId: NodeId, newKeys: [String]?) -> Bool {
        guard let keys = newKeys, !keys.isEmpty, let prev = prevFilterStateById[containerId] else { return false }
        guard prev.keys != keys else { return false }
        let newKeySet = Set(keys)
        return !prev.seenChildKeys.contains { newKeySet.contains($0) }
    }

    /// Updates `seenChildKeys` for tracked filter containers after the new rows have painted.
    mutating func recordPostBuildFilterSeen<S>(nodes: [Runtime<S>.FlatNode]) {
        guard !prevFilterStateById.isEmpty else { return }
        for idx in filterContainerIndices where nodes.indices.contains(idx) {
            let n = nodes[idx]
            guard prevFilterStateById[n.nodeId] != nil else { continue }
            let prefix = n.path + "/"
            var seenRows: Set<String> = []
            for j in (idx + 1)..<nodes.count {
                let child = nodes[j]
                guard child.path.hasPrefix(prefix) else { break }
                guard child.parentIndex == idx, let k = child.key else { continue }
                let painted = frameById[child.nodeId]
                let rowSaw = painted?.visible == true && (painted?.inheritedOpacity ?? 1.0) >= (1.0 / 512.0)
                if rowSaw {
                    // Option row keys look like `"\(listKey)-option-\(optID)"`; strip prefix if present.
                    if let range = k.range(of: "-option-") {
                        seenRows.insert(String(k[range.upperBound...]))
                    } else {
                        seenRows.insert(k)
                    }
                }
            }
            if let existing = prevFilterStateById[n.nodeId] {
                prevFilterStateById[n.nodeId] = (keys: existing.keys, seenChildKeys: seenRows)
            }
        }
    }
}

extension Runtime {
    internal func isNodeInViewForUnseen(
        el: El<State>,
        isActiveFlight: Bool,
        visibleRect: MotionRect
    ) -> Bool {
        if el.isolatedLayer || isActiveFlight { return true }
        let winRect = MotionRect(left: 0, top: 0, right: viewport.x, bottom: viewport.y)
        let winClip = intersectRects(visibleRect, winRect)
        return winClip.width > 0.001 && winClip.height > 0.001
    }

    private func unseenShadowMargin(_ id: NodeId, _ shadows: [Shadow]) -> Float {
        guard !shadows.isEmpty || hasRetreatingShadows(id) else { return 0 }
        return paintShadowMargin(id, shadows)
    }

    /// Mounts hidden by a group land with their authored presence complete.
    /// Existing members must still follow their parent's layout springs, so
    /// this mask is separate from the swept-visibility test.
    private func restGroupHidden(_ index: Int) -> Bool {
        var i = index
        var alpha: Float = 1
        while true {
            if let group = flatNodes[i].el.groupOpacity {
                alpha *= max(0, group.rest)
                if alpha < 1.0 / 512 { return true }
            }
            guard let parent = flatNodes[i].parentIndex, parent < i else { return false }
            i = parent
        }
    }

    internal func applyUnseenPresenceAfterCommit(
        specs: [NodeSpec],
        cut: Bool
    ) -> Bool {
        guard specs.count == flatNodes.count else { return false }

        var didReenter = false

        // 1. `end_unseen_exits`: unseen nodes omitted in this commit have nothing visible to exit-fade.
        endUnseenExits(on: &scene)

        var replacedParents: Set<NodeId>?
        let winRect = MotionRect(left: 0, top: 0, right: viewport.x, bottom: viewport.y)
        var next = UnseenPresenceState()
        next.indexById = nodeIndexById
        next.nodes.reserveCapacity(specs.count)
        let heldIndices = Set(scrollRequestsState.keeps.compactMap { keep in
            keep.hold.flatMap { nodeByPath[$0.path] }
        })
        let hasSticky = !cut && (!heldIndices.isEmpty || layoutObservers.hasStickyNodes)
        var cumSticky = hasSticky ? [Vec2](repeating: .zero, count: flatNodes.count) : []
        // `scene.commit` already wrote every resting property and frame directly when
        // no animation tracks or screen-travel paths exist in the scene.
        let mayNeedLandUnseen = scene.hasTrackOrTravel
        for i in flatNodes.indices {
            let id = specs[i].id
            let scrollIndex: Int?
            let traits = layoutObservers.authored[i]
            if !traits.contains(.scrollViewport) {
                scrollIndex = flatNodes[i].enclosingVScrollIndex ?? flatNodes[i].enclosingHScrollIndex
            } else {
                scrollIndex = i
                let path = flatNodes[i].path
                next.scrolls[i] = .init(path: path, origin: specs[i].rect.origin,
                                        offset: scrollOffsets[path] ?? .zero)
            }
            let snapshot = UnseenPresenceState.Node(origin: specs[i].rect.origin, scrollIndex: scrollIndex, parent: specs[i].parent)
            next.nodes.append(snapshot)

            guard !cut else { continue }

            var mySticky = Vec2.zero
            if hasSticky {
                let sticky = flatNodes[i].isSticky
                let parentShift = !sticky && flatNodes[i].paintTraits.contains(.anchoredOrModal) && flatNodes[i].el.anchor != nil
                    ? .zero : (flatNodes[i].parentIndex.map { cumSticky[$0] } ?? .zero)
                mySticky = sticky || heldIndices.contains(i)
                    ? computeStickyShift(nodeIndex: i, parentStickyShift: parentShift,
                                         nodes: flatNodes, rectOf: { $0.targetRect }).shift
                    : parentShift
                cumSticky[i] = mySticky
            }
            let clip = intersectRects(flatNodes[i].clipRect, specs[i].rect.offsetBy(mySticky))
            let winClip = intersectRects(clip, winRect)
            let inViewNow = (winClip.width > 0.001 && winClip.height > 0.001) || (traits.contains(.isolatedOrTransition) && flatNodes[i].el.isolatedLayer)

            // Reviving an existing exit takes the already-present slot path
            // through Scene.commit, so complete its hidden entrance here too.
            if traits.contains(.isolatedOrTransition), unseenPresence.indexById[id] == nil,
               scene.phase(id) == .entering, flatNodes[i].el.flightId == nil, restGroupHidden(i) {
                scene.enterNow(id)
            }

            if !inViewNow {
                // 2. `enters_unseen`: newly mounted nodes clipped out of view land immediately at rest.
                if traits.contains(.isolatedOrTransition), let trans = flatNodes[i].el.transition,
                   unseenPresence.indexById[id] == nil, !waitingForFirstGrowthStep(i),
                   scene.phase(id) == .entering,
                   trans.insertion.pointOffset == .zero,
                   trans.insertion.relativeOffset == .zero {
                    scene.enterNow(id)
                }

                // 3. `unseen_before_and_after`: rows staying unseen snap their layout frame and visuals
                // so offscreen reflow/colour changes do not animate invisibly (`unseen_presence.rs`).
                if mayNeedLandUnseen, scene.mayNeedLandUnseen(id), kitHooks.unseenPresence.frameById[id]?.inView == false {
                    // A shadow still in motion can be the only part of a node
                    // inside the viewport. Test against the actual clip, including
                    // a zero-area clip which admits no bleed.
                    let el = flatNodes[i].el
                    let bleed = unseenShadowMargin(id, el.shadows) + el.blur * 3 + (el.focusable ? 4 : 0)
                    if bleed > 0 {
                        let limit = intersectRects(flatNodes[i].clipRect, winRect)
                        let box = specs[i].rect.offsetBy(mySticky)
                        if limit.width > 0, limit.height > 0,
                           box.right > limit.left - bleed, box.left < limit.right + bleed,
                           box.bottom > limit.top - bleed, box.top < limit.bottom + bleed { continue }
                    }
                    let parentOrigin: Vec2
                    if let parent = flatNodes[i].parentIndex, specs[parent].id == specs[i].parent {
                        parentOrigin = specs[parent].rect.origin
                    } else {
                        parentOrigin = specs[i].parent.flatMap { nodeIndexById[$0] }.map { specs[$0].rect.origin } ?? .zero
                    }
                    let rect = specs[i].rect
                    let localFrame = MotionRect(
                        left: rect.left - parentOrigin.x,
                        top: rect.top - parentOrigin.y,
                        right: rect.right - parentOrigin.x,
                        bottom: rect.bottom - parentOrigin.y
                    )
                    scene.landUnseen(specs[i], localFrame: localFrame)
                }
            } else if !reducedMotion,
                      specs[i].transition != nil,
                      kitHooks.unseenPresence.frameById[id]?.inView == false,
                      let parent = specs[i].parent,
                      let previous = unseenPresence.node(id),
                      !unseenPresence.stayedInScrollSpace(previous, new: snapshot, in: next) {
                // Only a previously unseen transition moving into view can need the set of
                // replaced parents. Preserve the prior motion parent across matched flights.
                if replacedParents == nil {
                    var parents: Set<NodeId> = []
                    for oldId in exitingSnapshots.keys
                    where kitHooks.unseenPresence.frameById[oldId]?.inView == true {
                        if let oldParent = unseenPresence.node(oldId)?.parent { parents.insert(oldParent) }
                    }
                    replacedParents = parents
                }
                if replacedParents?.contains(parent) == true {
                    scene.reenter(id)
                    didReenter = true
                }
            }
        }

        unseenPresence = next
        return didReenter
    }

    private func waitingForFirstGrowthStep(_ i: Int) -> Bool {
        guard let parent = flatNodes[i].parentIndex, virtualLists[flatNodes[parent].path] != nil else { return false }
        let key = (flatNodes[i].el.foldGlideSpec == nil ? "growth:" : "fold:") + flatNodes[i].path
        guard let growth = growthRows[key]?.track else { return false }
        return growth.h <= 1e-4 && growth.target > 1e-4
    }

    internal func landUnseenEntrances(on scene: inout Scene) {
        // Only a newly mounted virtual row can be discarded based on its first
        // painted rectangle. A normal child may start outside its parent's
        // clip by design and enter through the clip as its offset animates.
        guard !virtualLists.isEmpty else { return }
        for id in kitHooks.unseenPresence.offscreenEntrances {
            guard let i = nodeIndexById[id], let parent = flatNodes[i].parentIndex,
                  virtualLists[flatNodes[parent].path] != nil,
                  let sample = kitHooks.unseenPresence.frameById[id],
                  !sample.geometricallyInView, scene.phase(id) == .entering else { continue }
            // A growing row's zero-height mount precedes its first growth step.
            if sample.drawn.height <= 1e-4, waitingForFirstGrowthStep(i) { continue }
            scene.enterNow(id)
            traceLandings?.nextBuild(id)
        }
    }

    /// A hidden parent may still paint a visible child outside its bounds.
    func endUnseenExits(on scene: inout Scene) {
        guard kitHooks.unseenPresence.hasBuilt, !exitingSnapshots.isEmpty else { return }
        var ancestors: Set<NodeId>?
        for id in exitingSnapshots.keys {
            guard case .exiting = scene.phase(id),
                  !activeFlightIds.contains(id), !launchedFlightIds.contains(id),
                  !unclippedMatchedFlightIds.contains(id),
                  let previous = kitHooks.unseenPresence.frameById[id],
                  !previous.visible || previous.inheritedOpacity < (1.0 / 512.0) else { continue }
            if ancestors == nil { ancestors = kitHooks.unseenPresence.frameById.visibleAncestors() }
            if ancestors?.contains(id) == false {
                if let traceLandings, let exit = exitingSnapshots[id] {
                    traceLandings.noteGone(exit.path)
                }
                scene.unmount(id)
            }
        }
    }

    /// Applies `unseen_presence.rs` rules right before `scene.commit`:
    /// - offscreen/invisible nodes land mount transitions and colors at once
    /// - previously unseen kept rows in a filtered view that replaced what was seen re-enter with a fade
    /// - returns newly-omitted nodes that drew nothing last frame so they can be unmounted cleanly after commit.
    func applyUnseenPresenceBeforeCommit(
        prevNodes: [FlatNode],
        previousIndexById: [NodeId: Int],
        specs: inout [NodeSpec],
        cut: Bool,
        activeFlightIds: Set<NodeId>,
        snappedWordReveals: inout Set<Int>
    ) -> [NodeId] {
        guard kitHooks.unseenPresence.hasBuilt,
              specs.count == flatNodes.count,
              !prevNodes.isEmpty else {
            return []
        }
        let replacedContainers = kitHooks.unseenPresence.updateFilterReplacedContainers(
            newNodes: flatNodes, filterIndices: layoutObservers.filterContainers
        )
        // The swept-visibility pass can only suppress these motion fields or re-enter a
        // replacement. An instant scroll remount with none of them needs only to retire
        // previously invisible omissions. A flight remains independently owned.
        if replacedContainers.isEmpty && layoutObservers.wordReveals.isEmpty && !specs.contains(where: {
            $0.transition != nil || $0.layoutAnim != nil || $0.styleSpring != nil
        }) {
            guard !cut else { return [] }
            let omitted = exitingSnapshots.keys.compactMap { id in
                activeFlightIds.contains(id) ? nil : previousIndexById[id]
            }
            return kitHooks.unseenPresence.hiddenOmissions(nodes: prevNodes, omitted: omitted)
        }
        let (unseenNew, unseenPrevIds) = kitHooks.unseenPresence.unseenBeforeAndAfter(
            prevNodes: prevNodes,
            previousIndexById: previousIndexById,
            newNodes: flatNodes,
            scrolls: scrollOffsets,
            scrollMax: scrollMaxExtents,
            wasPinnedToBottom: wasPinnedToBottom,
            viewport: viewport,
            shadowMargin: unseenShadowMargin
        )

        if !layoutObservers.groupOpacity.isEmpty {
            for i in specs.indices where previousIndexById[specs[i].id] == nil && specs[i].transition != nil {
                if flatNodes[i].el.flightId == nil, restGroupHidden(i) {
                    specs[i].snapMount = true
                    traceLandings?.unseen.insert(specs[i].id)
                }
            }
        }
        if unseenNew.count == flatNodes.count {
            for i in flatNodes.indices {
                let node = flatNodes[i]
                let nid = node.nodeId
                let entersUnseen = unseenNew[i] && node.el.flightId == nil
                if entersUnseen {
                    if layoutObservers.authored[i].contains(.wordReveal) { snappedWordReveals.insert(i) }
                    traceLandings?.unseen.insert(nid)
                    specs[i].transition = nil
                    specs[i].layoutAnim = nil
                    specs[i].styleSpring = nil
                    continue
                }
                if !cut && !reducedMotion,
                   !unseenPrevIds.isEmpty,
                   unseenPrevIds.contains(nid),
                   let pIdx = node.parentIndex,
                   replacedContainers.contains(flatNodes[pIdx].nodeId),
                   scene.hasNode(nid),
                   !node.el.hasInstantChanges {
                    if case .exiting = scene.phase(nid) {
                        continue
                    }
                    scene.setTransition(nid, specs[i].transition ?? Transition.opacity)
                    scene.reenter(nid)
                }
            }
        }

        guard !cut else { return [] }
        var omittedUnseen: [NodeId] = []
        for prev in prevNodes {
            let nid = prev.nodeId
            if nodeIndexById[nid] == nil,
               unseenPrevIds.contains(nid),
               !activeFlightIds.contains(nid) {
                omittedUnseen.append(nid)
            }
        }
        return omittedUnseen
    }

    func unmountOmittedUnseenNodes(_ ids: [NodeId], on scene: inout Scene) {
        for id in ids {
            scene.unmount(id)
        }
    }

}
