import RuneMotion

/// Requests are scoped to one commit. Covered polls may contribute the same stack repeatedly.
internal struct LiveTailRequests {
    var inkByStack: [String: Bool] = [:]
    var rooms: [(stack: String, row: String, panel: String)] = []

    mutating func request(_ stack: String, ink: Bool) {
        inkByStack[stack] = ink || inkByStack[stack] == true
    }

    mutating func merge(_ other: Self) {
        for (stack, ink) in other.inkByStack { request(stack, ink: ink) }
        rooms.append(contentsOf: other.rooms)
    }
}

public extension Tx {
    /// Animate a live arrival at the pinned end of this virtual growth stack.
    mutating func growVisibleTail(_ stack: String) { liveTail.request(stack, ink: false) }

    /// Let visible rows crossing each other carry their paint and child exits with them.
    mutating func growVisibleTailWithInk(_ stack: String) { liveTail.request(stack, ink: true) }

    /// Move the common edge of the viewport and the named panel with a newly delivered row.
    mutating func growVisibleTailFrom(_ stack: String, row: String, panel: String) {
        growVisibleTail(stack)
        liveTail.rooms.append((stack, row, panel))
    }
}

internal struct LiveTailWindow {
    let visibleKeys: Set<String>
    let drawnKeys: Set<String>
    let quietMounts: Set<String>
    let ink: Bool
}

internal struct LiveTailLayoutNode<State> {
    let el: El<State>
    let path: String
    let key: String?
    let parentIndex: Int?
    let localRect: MotionRect
    let targetRect: MotionRect
    let nodeId: NodeId
    let instant: Bool
}

extension Runtime {
    /// The first layout has natural row heights and the new panel/viewport edges. Inspect it
    /// before growth clamps it; the last frame still supplies the actual on-screen row faces.
    internal func prepareLiveTails(
        root: El<State>, solved: LayoutEngine.ResultNode, expansion: VirtualExpansionContext,
        previousLists: [String: RuntimeVirtualListState], now: Double, acceptsRequests: Bool
    ) -> [NodeId: MotionRect] {
        slice2State.liveTailWindows.removeAll(keepingCapacity: true)
        let requests = slice2State.activeLiveTail
        guard !previousLists.isEmpty, !expansion.listMeta.isEmpty else { return [:] }
        var targets: [NodeId: MotionRect] = [:]
        var held: Set<NodeId> = []
        for seams in slice2State.joinedRowSeams.values {
            for seam in seams {
                held.insert(seam.top.ink)
                held.insert(seam.bottom.ink)
                if case let .opening(between) = seam.boundary { held.insert(between) }
            }
        }
        var nodes: [LiveTailLayoutNode<State>] = []
        var byPath: [String: Int] = [:]
        typealias Item = (el: El<State>, result: LayoutEngine.ResultNode, path: String, parent: Int?, key: String?)
        var pending: [Item] = [(root, solved, root.storageKeyId.map { "/@\($0)" } ?? "/0", nil, root.storageKeyId)]
        while let item = pending.popLast() {
            let index = nodes.count
            let parent = item.parent.map { nodes[$0] }
            let local = item.result.layout.localRect
            let rect = local.translated(Vec2(parent?.targetRect.x ?? 0, parent?.targetRect.y ?? 0))
            let screenID = item.el.layoutAnim?.travel == .screen ? item.key.map { NodeId.hash("screen:@" + $0) } : nil
            let id = screenID ?? NodeId.hash(item.path)
            if held.contains(id) { targets[id] = rect }
            nodes.append(.init(el: item.el, path: item.path, key: item.key, parentIndex: item.parent, localRect: local,
                               targetRect: rect, nodeId: id,
                               instant: item.el.hasInstantChanges || (parent?.instant == true && !item.el.hasAnimatedChanges)))
            byPath[item.path] = index
            var siblings: [String: Int] = [:]
            var children: [Item] = []
            for i in 0..<min(item.el.children.count, item.result.children.count) {
                let child = item.el.children[i]
                let (segment, key) = layoutPathSegment(keyId: child.storageKeyId, siblingIndex: i, siblingKeysSeen: &siblings)
                let childPath = child.portalMeta?.path(child.storageKeyId) ?? item.path + "/" + segment
                children.append((child, item.result.children[i], childPath, index, key))
            }
            pending.append(contentsOf: children.reversed())
        }

        guard acceptsRequests else { return targets }

        for meta in expansion.listMeta {
            guard let i = byPath[meta.listPath], let p = byPath[meta.scrollPath], nodes[i].parentIndex == p,
                  !nodes[i].instant, let prior = previousLists[meta.listPath], let list = virtualLists[meta.listPath],
                  !list.nested, meta.stickBottom, wasPinnedToBottom.contains(meta.scrollPath),
                  let oldStack = growthStacks[meta.listPath], let oldIndex = nodeByPath[meta.listPath],
                  !flatNodes[oldIndex].isHidden, !nodes[i].el.layout.displayNone, !nodes[p].el.layout.displayNone,
                  let oldView = nodeByPath[meta.scrollPath].map({ flatNodes[$0] }), !oldView.isHidden,
                  let oldViewRect = drawnRectByPath[meta.scrollPath],
                  abs(oldStack.width - nodes[i].localRect.width) <= 0.25, !oldStack.widthHold.defers(at: now)
            else { continue }
            let stack = nodes[i]
            let matches: (String) -> Bool = { selectsElementSelector($0, path: stack.path, key: stack.el.keyId) }
            let selectors = requests.inkByStack.keys.filter(matches)
            guard !selectors.isEmpty else { continue }
            let restOfViewport = nodes[(i + 1)...].prefix { ($0.parentIndex ?? -1) >= p }
            guard !restOfViewport.contains(where: { $0.parentIndex == p && $0.targetRect.bottom > stack.targetRect.bottom })
            else { continue }

            var drawn: Set<String> = []
            for n in flatNodes where n.parentIndex == oldIndex {
                guard !n.isHidden, let key = n.key, let r = drawnRectByPath[n.path], r.height > 0,
                      r.bottom > oldViewRect.top, r.top < oldViewRect.bottom else { continue }
                drawn.insert(key)
            }
            // A pinned list keeps its view when any key survives, including a key above
            // the viewport. Most deliveries keep a drawn row and need no full key scan.
            guard !drawn.isEmpty,
                  drawn.contains(where: { list.rowPlaces.index(of: $0) != nil }) ||
                    prior.lastKeys.contains(where: { list.rowPlaces.index(of: $0) != nil }) else { continue }
            let viewportHeight = nodes[p].localRect.height
            var space = viewportHeight - list.padBottom
            var visible: Set<String> = []
            let gap = virtualGapY(stack.el.layout)
            for key in list.lastKeys.reversed() {
                if space <= 0 { break }
                let h = list.rowHeight(forKey: key, estimated: meta.estimate)
                if h > 0 { visible.insert(key) }
                space -= h + gap
            }
            // A dock can open or close independently of the arrival. Only a requested
            // panel handoff needs to match both a new row and a measured panel.
            if abs(viewportHeight - oldView.targetRect.height) >= 1 / 64,
               let room = requests.rooms.last(where: { matches($0.stack) }) {
                guard visible.contains(room.row), prior.rowPlaces.index(of: room.row) == nil,
                      stageTailHandoff(nodes: nodes, stack: i, viewport: p, row: room.row, panel: room.panel)
                else { continue }
            }
            let mounted = Set(prior.lastMountedSnapshot?.mountedKeys ?? [])
            slice2State.liveTailWindows[stack.path] = LiveTailWindow(
                visibleKeys: visible, drawnKeys: drawn,
                quietMounts: visible.filter { prior.rowPlaces.index(of: $0) != nil && !mounted.contains($0) },
                ink: selectors.contains { requests.inkByStack[$0] == true }
            )
            // The next row after a named face can become the row that opens its seam.
            var selector: String?
            var followsFace = false
            for node in nodes[(i + 1)...].prefix(while: { ($0.parentIndex ?? -1) >= i }) {
                if node.parentIndex == i {
                    if followsFace { targets[node.nodeId] = node.targetRect }
                    selector = node.el.joinedRowFaceKey
                    followsFace = selector != nil
                }
                if let key = selector, selectsElementSelector(key, path: node.path, key: node.key) {
                    targets[node.nodeId] = node.targetRect
                    selector = nil
                }
            }
        }
        return targets
    }
}

extension Runtime {
    /// While unprompted changes normally snap, an explicit transition on a new
    /// live growth row begins with its growth. Keep every other mount at rest.
    func prepareTailMounts(_ nodes: [FlatNode], specs: inout [NodeSpec]) -> Bool {
        guard !slice2State.liveTailWindows.isEmpty, nodes.count == specs.count else { return false }
        var any = false
        for i in nodes.indices {
            guard specs[i].transition != nil else { continue }
            specs[i].snapMount = true
            let node = nodes[i]
            guard let p = node.parentIndex, let key = node.key, !node.isHidden,
                  let window = slice2State.liveTailWindows[nodes[p].path],
                  window.visibleKeys.contains(key), !window.quietMounts.contains(key),
                  node.el.transition != nil, !node.el.hasInstantChanges, !scene.hasNode(node.nodeId)
            else { continue }
            let gKey = (node.el.foldGlideSpec == nil ? "growth:" : "fold:") + node.path
            if growthRows[gKey]?.track.moving == true {
                specs[i].snapMount = false
                any = true
            }
        }
        return any
    }

    /// Carry changes only inside previously drawn rows that cross, resize, or touch a crossing.
    func carryLiveTailInk(
        window: LiveTailWindow, colorSpring: Spring?, rows: [Int], previous: [NodeId], reorder: VirtualRowReorder,
        nodes: [FlatNode], specs: inout [NodeSpec]
    ) -> [ReorderedRowSlide] {
        var springs: [ReorderedRowSlide] = []
        let positions = Dictionary(uniqueKeysWithValues: previous.enumerated().map { ($0.element, $0.offset) })
        for (ordinal, i) in rows.enumerated() {
            let row = nodes[i]
            guard let key = row.key, window.drawnKeys.contains(key), window.visibleKeys.contains(key) else { continue }
            let crosses = reorder.jump(for: row.nodeId) != 0
            let growth = growthRows[(row.el.foldGlideSpec == nil ? "growth:" : "fold:") + row.path]
            let shifts = crosses || (window.ink && growth?.track.moving == true)
            let joins = window.ink && (row.el.joinedRowFaceKey != nil || [-1, 1].contains { delta in
                let k = ordinal + delta
                let new = rows.indices.contains(k) ? nodes[rows[k]].nodeId : nil
                if let new, reorder.jump(for: new) != 0 { return true }
                guard let prior = positions[row.nodeId] else { return false }
                let old = previous.indices.contains(prior + delta) ? previous[prior + delta] : nil
                return old != new
            })
            guard shifts || joins else { continue }
            var insetByParent: [Int: Float] = [:]
            var instantNodes: Set<Int> = []
            var springByNode: [Int: Spring] = [:]
            for j in i..<nodes.count {
                let node = nodes[j]
                guard j == i || (node.parentIndex ?? -1) >= i else { break }
                let el = node.el
                let parent = node.parentIndex
                if el.hasInstantChanges || (!el.hasAnimatedChanges && parent.map(instantNodes.contains) == true) {
                    instantNodes.insert(j)
                    continue
                }
                let spring = el.styleSpring ?? parent.flatMap { springByNode[$0] } ?? MotionTokens.DEFAULT
                springByNode[j] = spring
                if window.ink && el.hasChildExitOverride { slice2State.liveTailExitParents.insert(node.nodeId) }
                let rides = window.ink && shifts
                if rides {
                    specs[j].styleSpring = spring
                    specs[j].colorSpring = colorSpring ?? spring
                    specs[j].paintSpring = colorSpring ?? spring
                    specs[j].opacityAnim = el.opacityMotionAnim ?? el.kitOpacityAnim
                    specs[j].offsetAnim = el.offsetMotionAnim
                    specs[j].rotateAnim = el.rotateMotionAnim
                    specs[j].rotateYAnim = el.rotateYMotionAnim
                    specs[j].rotateXAnim = el.rotateXMotionAnim
                    specs[j].scaleAnim = el.scaleMotionAnim
                    specs[j].animateOffset = true
                } else if joins {
                    specs[j].cornerSpring = spring
                }

                guard shifts, j != i, let parent, !el.hasLiveRectBinding, el._cold?.rideBottomMinTop == nil,
                      !activeFlightIds.contains(node.nodeId),
                      !launchedFlightIds.contains(node.nodeId), scene.hasNode(node.nodeId) else { continue }
                if j == parent + 1, let old = scene.get(node.nodeId, Props.FRAME) {
                    let dy = old.y - node.localRect.y
                    if abs(dy) > 1.0 / 64.0 { insetByParent[parent] = dy }
                }
                guard let inset = insetByParent[parent] else { continue }
                let remaining = growth.map {
                    slice2State.liveContentSlides.follow(node: node.nodeId, row: row.nodeId, growth: $0.track, dy: inset)
                } ?? inset
                if abs(remaining) > 1.0 / 64.0 {
                    springs.append(ReorderedRowSlide(id: node.nodeId, jump: remaining, targetOffset: specs[j].offset,
                                                     spring: spring, prevOff: scene.get(node.nodeId, Props.OFFSET) ?? .zero,
                                                     prevVel: scene.store.velocity(node.nodeId, Props.OFFSET)))
                }
            }
        }
        return springs
    }
}
