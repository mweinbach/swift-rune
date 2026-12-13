import RuneMotion

extension Runtime {
    /// Authored sibling order, before overlays that depend on a later node
    /// move to the top. Ordinary trees already have this order.
    internal static func basePaintPositions(_ nodes: [FlatNode]) -> [Int] {
        let sticky = nodes.contains { $0.isSticky }
        if !sticky && !nodes.contains(where: { $0.zOrder != 0 }) { return Array(nodes.indices) }
        func rank(_ i: Int) -> Int {
            guard sticky else { return 0 }
            if nodes[i].paintTraits.contains(.anchoredOrModal) { return 2 }
            return nodes[i].isSticky ? 1 : 0
        }
        var roots: [Int] = []
        var children: [[Int]] = Array(repeating: [], count: nodes.count)
        for i in nodes.indices {
            if let parent = nodes[i].parentIndex { children[parent].append(i) }
            else { roots.append(i) }
        }
        func before(_ i: Int, _ j: Int) -> Bool {
            (nodes[i].zOrder, rank(i)) < (nodes[j].zOrder, rank(j))
        }
        roots.sort(by: before)
        var stack = Array(roots.reversed())
        var positions = [Int](repeating: 0, count: nodes.count)
        var next = 0
        while let i = stack.popLast() {
            positions[i] = next
            next += 1
            if children[i].count > 1 { children[i].sort(by: before) }
            stack.append(contentsOf: children[i].reversed())
        }
        return positions
    }

    /// An overlay declared in an earlier layer still has to follow both
    /// its anchor and its logical owner. Propagate promotions through chains
    /// of portals and anchors, while preserving the host transform and clip.
    internal func resolvePortalOrder(
        nodes: [FlatNode], byPath: [String: Int], anchors: [Int], portals: [Int],
        order: inout AnchorPaintOrder
    ) {
        let base = Self.basePaintPositions(nodes)
        let candidates = Set(anchors + portals).sorted()
        var lifted: [Int: Int] = [:]
        var nextPass = 1
        for i in nodes.indices where nodes[i].el.isRaised {
            lifted[i] = nextPass
            nextPass += 1
        }
        var dependencies: [(root: Int, source: Int)] = []
        for i in candidates where !order.suppressed.contains(nodes[i].nodeId) {
            if let trigger = order.targets[nodes[i].nodeId] {
                dependencies.append((i, trigger))
            }
            if let path = nodes[i].el.portalMeta?.ownerPath, let owner = byPath[path], owner != i {
                var parent = nodes[owner].parentIndex
                while let p = parent, p > i { parent = nodes[p].parentIndex }
                if parent != i { dependencies.append((i, owner)) }
            }
        }
        func inheritedPass(_ i: Int) -> Int {
            var cursor: Int? = i
            while let j = cursor {
                if let pass = lifted[j] { return pass }
                cursor = nodes[j].parentIndex
            }
            return 0
        }
        // Broken dependency cycles must not spin forever. The placement
        // solver has already suppressed invalid anchor-only cycles.
        for _ in 0..<(candidates.count + lifted.count + 2) {
            var changed = false
            for (i, source) in dependencies {
                if (inheritedPass(i), base[i]) < (inheritedPass(source), base[source]) {
                    lifted[i] = nextPass
                    nextPass += 1
                    changed = true
                }
            }
            for i in lifted.keys.sorted() {
                if let p = nodes[i].parentIndex, inheritedPass(p) > lifted[i]! {
                    lifted[i] = nextPass
                    nextPass += 1
                    changed = true
                }
            }
            if !changed { break }
        }
        order.lifted.removeAll(keepingCapacity: true)
        for (i, pass) in lifted { order.lifted[nodes[i].nodeId] = pass }
    }
}
