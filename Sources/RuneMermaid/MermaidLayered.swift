#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation
import Rune

/// Sugiyama layered graph layout (`rune_mermaid::layered`).
enum LayeredLayout {
    static let maxMinlen = 8
    private static let maxDummies = 3000

    struct Graph {
        var sizes: [Vec2]
        var edges: [Edge]
        var nodeCluster: [Int?]
        var clusters: [Cluster]
        var ids: [String] = []
        var across = false
    }

    struct Edge {
        var from: Int
        var to: Int
        var label: Vec2?
        var minlen: Int
    }

    struct Cluster {
        var parent: Int?
        var lead: Vec2
        var minSpan: Vec2
    }

    struct Spacing {
        var node: Float
        var rank: Float
        var cluster: Float
    }

    struct Placed {
        var centers: [Vec2]
        var paths: [[Vec2]]
        var labels: [Vec2?]
        var clusters: [(Float, Float, Float, Float)]
    }

    enum NodeKind: Equatable {
        case real(Int)
        case dummy(Int, Bool)

        var isDummyWithLabel: Bool {
            if case let .dummy(_, hasLabel) = self { return hasLabel }
            return false
        }

        var isReal: Bool {
            if case .real = self { return true }
            return false
        }
    }

    struct LNode {
        var kind: NodeKind
        var rank: Int
        var size: Vec2
        var cluster: Int?
        var preds: [Int] = []
        var succs: [Int] = []
    }

    private static let holdWeight: Float = 1000.0
    private static let pinnedWeight: Float = 1e9

    static func layout(_ g: Graph, spacing sp: Spacing) -> Placed? {
        SteadyLayout.layout(ids: g.ids) { held in
            place(g, spacing: sp, held: held)
        }
    }

    private static func place(_ g: Graph, spacing sp: Spacing, held: SteadyMemo?) -> (Placed, SteadyMemo)? {
        let n = g.sizes.count
        var chains: [[Int]] = []
        chains.reserveCapacity(g.clusters.count)
        for c in 0..<g.clusters.count {
            var v: [Int] = []
            var cur: Int? = c
            while let idx = cur {
                if v.count > g.clusters.count { break }
                v.append(idx)
                cur = g.clusters[idx].parent
            }
            v.reverse()
            chains.append(v)
        }
        func chainOf(_ c: Int?) -> [Int] {
            c.map { chains[$0] } ?? []
        }

        // 1. Break cycles via DFS back-edge reversal.
        var out: [[Int]] = Array(repeating: [], count: n)
        for (i, e) in g.edges.enumerated() where e.from != e.to {
            out[e.from].append(i)
        }
        var reversed = Array(repeating: false, count: g.edges.count)
        var state = Array(repeating: 0, count: n)
        for root in 0..<n where state[root] == 0 {
            var stack: [(Int, Int)] = [(root, 0)]
            state[root] = 1
            while !stack.isEmpty {
                let topIdx = stack.count - 1
                let v = stack[topIdx].0
                let k = stack[topIdx].1
                if k < out[v].count {
                    stack[topIdx].1 = k + 1
                    let e = out[v][k]
                    let w = g.edges[e].to
                    if state[w] == 0 {
                        state[w] = 1
                        stack.append((w, 0))
                    } else if state[w] == 1 {
                        reversed[e] = true
                    }
                } else {
                    state[v] = 2
                    stack.removeLast()
                }
            }
        }

        func ends(_ i: Int) -> (Int, Int) {
            let e = g.edges[i]
            return reversed[i] ? (e.to, e.from) : (e.from, e.to)
        }
        let live = (0..<g.edges.count).filter { g.edges[$0].from != g.edges[$0].to }

        // 2. Ranks, doubled so edge labels get their own rank.
        func span(_ i: Int) -> Int {
            2 * min(max(g.edges[i].minlen, 1), maxMinlen)
        }
        var indeg = Array(repeating: 0, count: n)
        var succ: [[Int]] = Array(repeating: [], count: n)
        var pred: [[Int]] = Array(repeating: [], count: n)
        for i in live {
            let (a, b) = ends(i)
            indeg[b] += 1
            succ[a].append(i)
            pred[b].append(i)
        }
        var inTopo = Array(repeating: false, count: n)
        var topo: [Int] = []
        topo.reserveCapacity(n)
        var ready = (0..<n).filter { indeg[$0] == 0 }.reversed().map { $0 }
        while let v = ready.popLast() {
            inTopo[v] = true
            topo.append(v)
            for i in succ[v].reversed() {
                let b = ends(i).1
                indeg[b] -= 1
                if indeg[b] == 0 {
                    ready.append(b)
                }
            }
        }
        for (v, seen) in inTopo.enumerated() where !seen {
            topo.append(v)
        }
        var rank = Array(repeating: 0, count: n)
        for v in topo {
            for i in pred[v] {
                rank[v] = max(rank[v], rank[ends(i).0] + span(i))
            }
        }
        for v in topo.reversed() {
            if pred[v].isEmpty && !succ[v].isEmpty {
                rank[v] = succ[v].map { rank[ends($0).1] - span($0) }.min() ?? rank[v]
            }
        }
        liftIntoClusters(g: g, chains: chains, live: live, ends: ends, pred: pred, topo: topo, span: span, rank: &rank)
        if let m = held {
            for v in topo {
                let floor = max(rank[v], v < m.rank.count ? m.rank[v] : 0)
                rank[v] = pred[v].reduce(floor) { max($0, rank[ends($1).0] + span($1)) }
            }
        }

        // 3. Layered graph with dummy nodes.
        var dummies = 0
        for i in live {
            let (a, b) = ends(i)
            if rank[b] > rank[a] + 1 {
                dummies += rank[b] - (rank[a] + 1)
            }
        }
        if dummies > maxDummies { return nil }

        var nodes: [LNode] = (0..<n).map { v in
            LNode(kind: .real(v), rank: rank[v], size: g.sizes[v], cluster: g.nodeCluster[v])
        }
        var edgeChain: [[Int]] = Array(repeating: [], count: g.edges.count)
        for i in live {
            let (a, b) = ends(i)
            let ca = chainOf(g.nodeCluster[a])
            let cb = chainOf(g.nodeCluster[b])
            let common = zip(ca, cb).prefix(while: { $0 == $1 }).count
            let cluster: Int? = common > 0 ? ca[common - 1] : nil
            let mid = rank[a] + (rank[b] - rank[a]) / 2
            var prev = a
            var chain = [a]
            if rank[a] + 1 < rank[b] {
                for r in (rank[a] + 1)..<rank[b] {
                    let lbl = r == mid ? g.edges[i].label : nil
                    let id = nodes.count
                    nodes.append(LNode(
                        kind: .dummy(i, lbl != nil),
                        rank: r,
                        size: lbl ?? .zero,
                        cluster: cluster,
                        preds: [prev]
                    ))
                    nodes[prev].succs.append(id)
                    chain.append(id)
                    prev = id
                }
            }
            nodes[prev].succs.append(b)
            nodes[b].preds.append(prev)
            chain.append(b)
            edgeChain[i] = chain
        }
        let ranks = (nodes.map(\.rank).max() ?? -1) + 1
        guard ranks > 0 else {
            return (
                Placed(centers: [], paths: [], labels: [], clusters: Array(repeating: (0, 0, 0, 0), count: g.clusters.count)),
                SteadyMemo(rank: rank, along: Array(repeating: nil, count: n), depth: [], ids: g.ids)
            )
        }

        // 4. Order within layers: DFS start + barycenter sweeps.
        var layers: [[Int]] = Array(repeating: [], count: ranks)
        var seen = Array(repeating: false, count: nodes.count)
        var stack: [Int] = []
        for root in 0..<n where !seen[root] {
            stack.append(root)
            while let v = stack.popLast() {
                if seen[v] { continue }
                seen[v] = true
                layers[nodes[v].rank].append(v)
                stack.append(contentsOf: nodes[v].succs.reversed())
            }
        }
        for (v, s) in seen.enumerated() where !s {
            layers[nodes[v].rank].append(v)
        }
        let nodeChains = nodes.map { chainOf($0.cluster) }
        for r in 0..<layers.count {
            let keys = (0..<layers[r].count).map { Float($0) }
            layers[r] = groupedOrder(layers[r], keys: keys, chains: nodeChains)
        }
        let parents = g.clusters.map(\.parent)
        alignClusters(&layers, chains: nodeChains, parents: parents)
        var best = layers
        var pos = [Int](repeating: 0, count: nodes.count)
        var edgePairs: [(Int, Int)] = []
        var bit: [Int] = []
        var bestX = crossings(layers, nodes: nodes, pos: &pos, edges: &edgePairs, bit: &bit)
        for it in 0..<16 {
            if bestX == 0 { break }
            let down = it % 2 == 0
            fillPositions(layers, into: &pos)
            for step in 0..<max(0, ranks - 1) {
                let r = down ? step + 1 : ranks - 2 - step
                let layer = layers[r]
                let keys: [Float] = layer.enumerated().map { (i, v) in
                    let nb = down ? nodes[v].preds : nodes[v].succs
                    if nb.isEmpty { return Float(i) }
                    return nb.reduce(Float(0)) { $0 + Float(pos[$1]) } / Float(nb.count)
                }
                layers[r] = groupedOrder(layer, keys: keys, chains: nodeChains)
                for (i, v) in layers[r].enumerated() {
                    pos[v] = i
                }
            }
            alignClusters(&layers, chains: nodeChains, parents: parents)
            let x = crossings(layers, nodes: nodes, pos: &pos, edges: &edgePairs, bit: &bit)
            if x < bestX {
                bestX = x
                best = layers
            }
        }
        layers = best
        if let m = held {
            holdOrder(&layers, memo: m, realCount: n, chains: nodeChains)
            alignClusters(&layers, chains: nodeChains, parents: parents)
        }

        // 5. Positions along layers via alternating weighted isotonic regressions.
        let seps: [[Float]] = layers.map { layer in
            guard layer.count >= 2 else { return [] }
            return (0..<(layer.count - 1)).map { idx in
                let v0 = layer[idx], v1 = layer[idx + 1]
                let a = nodes[v0], b = nodes[v1]
                let aReal = a.kind.isReal || a.kind.isDummyWithLabel
                let bReal = b.kind.isReal || b.kind.isDummyWithLabel
                let gap = (aReal && bReal) ? sp.node : sp.node * 0.5
                let ca = nodeChains[v0], cb = nodeChains[v1]
                let common = zip(ca, cb).prefix(while: { $0 == $1 }).count
                let closing = Float(ca.count - common) * sp.cluster
                let opening = cb[common...].reduce(Float(0)) { $0 + sp.cluster + g.clusters[$1].lead.x }
                return (a.size.x + b.size.x) * 0.5 + gap + closing + opening
            }
        }
        var x = Array(repeating: Float(0), count: nodes.count)
        for (layer, sep) in zip(layers, seps) {
            var at: Float = 0
            for (i, v) in layer.enumerated() {
                if i > 0 { at += sep[i - 1] }
                x[v] = at
            }
        }
        func floorOf(_ v: Int) -> Float? {
            guard let m = held, v < n, v < m.along.count else { return nil }
            return m.along[v]
        }
        for it in 0..<24 {
            let usePreds = it % 3 != 1
            let useSuccs = it % 3 != 0
            let order: [Int] = it % 2 == 0 ? Array(0..<ranks) : Array((0..<ranks).reversed())
            for r in order {
                let layer = layers[r]
                var want: [Float] = []
                var w: [Float] = []
                want.reserveCapacity(layer.count)
                w.reserveCapacity(layer.count)
                for v in layer {
                    let node = nodes[v]
                    var nb: [Int] = []
                    if usePreds { nb.append(contentsOf: node.preds) }
                    if useSuccs { nb.append(contentsOf: node.succs) }
                    if let heldAt = floorOf(v) {
                        want.append(heldAt)
                        w.append(holdWeight)
                    } else if nb.isEmpty {
                        want.append(x[v])
                        w.append(0.1)
                    } else {
                        let mean = nb.reduce(Float(0)) { $0 + x[$1] } / Float(nb.count)
                        let nodeW: Float = node.kind.isReal ? 1.0 : 4.0
                        want.append(mean)
                        w.append(nodeW * Float(nb.count))
                    }
                }
                let placed = isotonicAbove(want: want, weights: w, sep: seps[r], floors: layer.map(floorOf))
                for (v, p) in zip(layer, placed) {
                    x[v] = p
                }
            }
        }

        // 6. Layer depths.
        var first = Array(repeating: Int.max, count: g.clusters.count)
        var last = Array(repeating: 0, count: g.clusters.count)
        for v in 0..<n {
            for c in nodeChains[v] {
                first[c] = min(first[c], nodes[v].rank)
                last[c] = max(last[c], nodes[v].rank)
            }
        }
        let heights = layers.map { layer in layer.map { nodes[$0].size.y }.max() ?? 0.0 }
        var y = Array(repeating: Float(0), count: ranks)
        var atY: Float = 0.0
        for r in 0..<ranks {
            let opening = (0..<g.clusters.count)
                .filter { first[$0] == r }
                .reduce(Float(0)) { $0 + sp.cluster + g.clusters[$1].lead.y }
            if r > 0 {
                let closing = Float((0..<g.clusters.count).filter { last[$0] == r - 1 && first[$0] != Int.max }.count) * sp.cluster
                atY += heights[r - 1] * 0.5 + sp.rank * 0.5 + closing
            }
            atY += opening
            if r > 0 || opening > 0.0 {
                atY += heights[r] * 0.5
            } else {
                atY = heights[0] * 0.5
            }
            y[r] = atY
        }

        func drawn(_ v: Int) -> Bool {
            nodes[v].kind.isReal || nodes[v].kind.isDummyWithLabel
        }
        func slide(_ v: Int) -> Float {
            !g.across && nodes[v].kind.isReal ? nodes[v].size.x * 0.25 : 0.0
        }
        let baseY = y
        var grown: Float = 0.0
        for r in 1..<ranks {
            var need: Float = 0.0
            for v in layers[r] where drawn(v) {
                for u in nodes[v].preds where drawn(u) {
                    let dx = abs(x[u] - x[v]) - slide(u) - slide(v)
                    let dy = (baseY[r] - nodes[v].size.y * 0.5) - (baseY[r - 1] + nodes[u].size.y * 0.5)
                    need = max(need, 2.0 * dx - dy)
                }
            }
            grown += min(max(need, 0.0), sp.rank)
            y[r] += grown
        }
        if let m = held {
            let fresh = y
            for r in 1..<ranks {
                let was: Float = (r < m.depth.count && r - 1 < m.depth.count) ? (m.depth[r] - m.depth[r - 1]) : 0.0
                y[r] = y[r - 1] + max(fresh[r] - fresh[r - 1], was)
            }
        }

        // 7. Cluster boxes.
        let depthOrder = (0..<g.clusters.count).sorted { chains[$0].count > chains[$1].count }
        func nodeRect(_ xs: [Float], _ v: Int) -> (Float, Float, Float, Float) {
            let cx = xs[v]
            let cy = y[nodes[v].rank]
            let sz = nodes[v].size
            return (cx - sz.x * 0.5, cy - sz.y * 0.5, cx + sz.x * 0.5, cy + sz.y * 0.5)
        }
        func boxesOf(_ xs: [Float]) -> [(Float, Float, Float, Float)] {
            var boxes = Array(repeating: (Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude), count: g.clusters.count)
            for (v, node) in nodes.enumerated() {
                if (node.kind.isReal || node.kind.isDummyWithLabel), let c = node.cluster {
                    let r = nodeRect(xs, v)
                    let b = boxes[c]
                    boxes[c] = (min(b.0, r.0), min(b.1, r.1), max(b.2, r.2), max(b.3, r.3))
                }
            }
            for c in depthOrder {
                let b = boxes[c]
                if b.0 > b.2 { continue }
                let lead = g.clusters[c].lead
                let minSpan = g.clusters[c].minSpan
                var p0 = b.0 - sp.cluster - lead.x
                var p1 = b.1 - sp.cluster - lead.y
                var p2 = b.2 + sp.cluster
                var p3 = b.3 + sp.cluster
                let curW = p2 - p0
                if curW < minSpan.x {
                    let extra = (minSpan.x - curW) * 0.5
                    p0 -= extra
                    p2 += extra
                }
                let curH = p3 - p1
                if curH < minSpan.y {
                    let extra = (minSpan.y - curH) * 0.5
                    p1 -= extra
                    p3 += extra
                }
                boxes[c] = (p0, p1, p2, p3)
                if let p = g.clusters[c].parent {
                    let pb = boxes[p]
                    boxes[p] = (min(pb.0, p0), min(pb.1, p1), max(pb.2, p2), max(pb.3, p3))
                }
            }
            return boxes
        }

        // 8. Push overlapping sibling clusters and loose nodes apart.
        if !g.clusters.isEmpty {
            var members: [[Int]] = Array(repeating: [], count: g.clusters.count)
            for (v, ch) in nodeChains.enumerated() {
                for c in ch {
                    members[c].append(v)
                }
            }
            let pos = positions(layers, count: nodes.count)
            // Store only each cluster's occupied rank span. Reuse the
            // packed lookup for sibling and parent alignment.
            var firstOnRank: [Int] = []
            let spans: [(low: Int, start: Int, count: Int)] = members.map { members in
                let start = firstOnRank.count
                guard let first = members.first else { return (0, start, 0) }
                var low = nodes[first].rank, high = low
                for v in members {
                    low = min(low, nodes[v].rank)
                    high = max(high, nodes[v].rank)
                }
                firstOnRank.append(contentsOf: repeatElement(-1, count: high - low + 1))
                for v in members {
                    let i = start + nodes[v].rank - low
                    if firstOnRank[i] == -1 { firstOnRank[i] = v }
                }
                return (low, start, high - low + 1)
            }
            enum Item {
                case cluster(Int)
                case node(Int)
            }
            func itemNodes(_ it: Item) -> [Int] {
                switch it {
                case let .cluster(c): members[c]
                case let .node(v): [layers[nodes[v].rank][pos[v]]]
                }
            }
            func onRank(_ it: Item, _ r: Int) -> Int? {
                switch it {
                case let .cluster(c):
                    let span = spans[c], offset = r - span.low
                    guard offset >= 0 && offset < span.count else { return nil }
                    let v = firstOnRank[span.start + offset]
                    return v == -1 ? nil : v
                case let .node(v): return nodes[v].rank == r ? v : nil
                }
            }
            func leftOf(_ a: Item, _ b: Item, _ ba: (Float, Float, Float, Float), _ bb: (Float, Float, Float, Float)) -> Bool {
                for u in itemNodes(a) {
                    if let w = onRank(b, nodes[u].rank) {
                        return pos[u] < pos[w]
                    }
                }
                return ba.0 + ba.2 <= bb.0 + bb.2
            }
            // Sibling nodes grouped by parent cluster (0 = top-level, c + 1 = inside cluster c).
            func bucket(_ p: Int?) -> Int { p.map { $0 + 1 } ?? 0 }
            var nodesByParent: [[Int]] = Array(repeating: [], count: g.clusters.count + 1)
            for v in 0..<n {
                nodesByParent[bucket(g.nodeCluster[v])].append(v)
            }

            for _ in 0..<12 {
                let boxes = boxesOf(x)
                var clustersByParent: [[(Int, (Float, Float, Float, Float))]] = Array(repeating: [], count: g.clusters.count + 1)
                for c in 0..<g.clusters.count where boxes[c].0 <= boxes[c].2 {
                    clustersByParent[bucket(g.clusters[c].parent)].append((c, boxes[c]))
                }
                var shift = Array(repeating: Float(0), count: nodes.count)
                var moved = false
                func pushPair(_ a: Item, _ ba: (Float, Float, Float, Float), _ b: Item, _ bb: (Float, Float, Float, Float)) {
                    if ba.1 >= bb.3 || bb.1 >= ba.3 {
                        return
                    }
                    let ((l, bl), (r, br)) = leftOf(a, b, ba, bb) ? ((a, ba), (b, bb)) : ((b, bb), (a, ba))
                    let d = bl.2 + sp.node * 0.5 - br.0
                    if d > 0.5 {
                        let back: Float = held != nil ? 0.0 : d * 0.5
                        let forward: Float = held != nil ? d : d * 0.5
                        for v in itemNodes(l) { shift[v] -= back }
                        for v in itemNodes(r) { shift[v] += forward }
                        moved = true
                    }
                }
                for (p, siblings) in clustersByParent.enumerated() where !siblings.isEmpty {
                    for i in 0..<siblings.count {
                        let (ca, ba) = siblings[i]
                        if i + 1 < siblings.count {
                            for (cb, bb) in siblings[(i + 1)...] {
                                pushPair(.cluster(ca), ba, .cluster(cb), bb)
                            }
                        }
                        for v in nodesByParent[p] {
                            pushPair(.cluster(ca), ba, .node(v), nodeRect(x, v))
                        }
                    }
                }
                for (c, b) in boxes.enumerated() where b.0 <= b.2 {
                    let rLo = max(0, first[c] - 1)
                    let rHi = min(last[c] + 1, max(0, ranks - 1))
                    guard rLo <= rHi else { continue }
                    let lo = b.0 - sp.node * 0.5
                    let hi = b.2 + sp.node * 0.5
                    for r in rLo...rHi {
                        for v in layers[r] {
                            if v < n || x[v] <= lo || x[v] >= hi { continue }
                            guard case let .dummy(e, _) = nodes[v].kind else { continue }
                            let (a, z) = ends(e)
                            if nodeChains[a].contains(c) || nodeChains[z].contains(c) {
                                continue
                            }
                            let isLeft: Bool
                            if let w = onRank(.cluster(c), r) {
                                isLeft = pos[v] < pos[w]
                            } else {
                                isLeft = x[v] < (b.0 + b.2) * 0.5
                            }
                            shift[v] += isLeft ? (lo - x[v]) : (hi - x[v])
                            moved = true
                        }
                    }
                }
                if !moved { break }
                for i in 0..<nodes.count { x[i] += shift[i] }
                for (layer, sep) in zip(layers, seps) {
                    let want = layer.map { x[$0] }
                    let placed = isotonicAbove(
                        want: want,
                        weights: Array(repeating: 1.0, count: layer.count),
                        sep: sep,
                        floors: layer.map(floorOf)
                    )
                    for (v, p) in zip(layer, placed) { x[v] = p }
                }
            }
        }
        let boxes = boxesOf(x)

        // 9. Normalize to origin.
        var loX = Float.greatestFiniteMagnitude
        var loY = Float.greatestFiniteMagnitude
        for (v, node) in nodes.enumerated() {
            loX = min(loX, x[v] - node.size.x * 0.5)
            loY = min(loY, y[node.rank] - node.size.y * 0.5)
        }
        for b in boxes where b.0 <= b.2 {
            loX = min(loX, b.0)
            loY = min(loY, b.1)
        }
        if loX == Float.greatestFiniteMagnitude {
            loX = 0.0
            loY = 0.0
        }
        if held != nil {
            loX = 0.0
            loY = 0.0
        }
        func at(_ v: Int) -> Vec2 {
            Vec2(x[v] - loX, y[nodes[v].rank] - loY)
        }
        let centers = (0..<n).map(at)
        var paths: [[Vec2]] = []
        var labels: [Vec2?] = []
        paths.reserveCapacity(g.edges.count)
        labels.reserveCapacity(g.edges.count)
        for (i, e) in g.edges.enumerated() {
            if e.from == e.to {
                paths.append([at(e.from)])
                labels.append(nil)
                continue
            }
            var pts = edgeChain[i].map(at)
            let lbl = edgeChain[i].first(where: { nodes[$0].kind.isDummyWithLabel }).map(at)
            labels.append(lbl)
            if reversed[i] { pts.reverse() }
            paths.append(pts)
        }
        let clusters = boxes.map { b in
            b.0 <= b.2 ? (b.0 - loX, b.1 - loY, b.2 - loX, b.3 - loY) : (0, 0, 0, 0)
        }
        let memo = SteadyMemo(
            rank: rank,
            along: (0..<n).map { Optional(x[$0] - loX) },
            depth: y.map { $0 - loY },
            ids: g.ids
        )
        return (Placed(centers: centers, paths: paths, labels: labels, clusters: clusters), memo)
    }

    /// A subgraph starts where it's entered: a member nothing leads into ranks with the first member
    /// an edge from outside reaches, not ahead of it, so a subgraph downstream of another sits after
    /// it in its own band of ranks instead of straddling it (`layered::lift_into_clusters`).
    private static func liftIntoClusters(
        g: Graph,
        chains: [[Int]],
        live: [Int],
        ends: (Int) -> (Int, Int),
        pred: [[Int]],
        topo: [Int],
        span: (Int) -> Int,
        rank: inout [Int]
    ) {
        if g.clusters.isEmpty { return }
        func chainOf(_ c: Int?) -> [Int] { c.map { chains[$0] } ?? [] }
        var entry = Array(repeating: Int.max, count: g.clusters.count)
        for i in live {
            let (a, b) = ends(i)
            let from = chainOf(g.nodeCluster[a])
            for c in chainOf(g.nodeCluster[b]) where !from.contains(c) {
                entry[c] = min(entry[c], rank[b])
            }
        }
        var lifted = false
        for v in 0..<rank.count where pred[v].isEmpty {
            let lo = chainOf(g.nodeCluster[v]).map { entry[$0] }.filter { $0 != Int.max }.max()
            if let lo, lo > rank[v] {
                rank[v] = lo
                lifted = true
            }
        }
        if lifted {
            for v in topo {
                for i in pred[v] {
                    rank[v] = max(rank[v], rank[ends(i).0] + span(i))
                }
            }
        }
    }

    private static func holdOrder(_ layers: inout [[Int]], memo: SteadyMemo, realCount n: Int, chains: [[Int]]) {
        func along(_ v: Int) -> Float? {
            guard v < n, v < memo.along.count else { return nil }
            return memo.along[v]
        }
        for r in layers.indices {
            var layer = layers[r]
            let slots = layer.indices.filter { along(layer[$0]) != nil }
            let kept = slots.map { layer[$0] }.sorted { (along($0) ?? 0.0) < (along($1) ?? 0.0) }
            for (slot, v) in zip(slots, kept) {
                layer[slot] = v
            }
            let keys = (0..<layer.count).map { Float($0) }
            layers[r] = groupedOrder(layer, keys: keys, chains: chains)
        }
    }

    private static func positions(_ layers: [[Int]], count: Int) -> [Int] {
        var pos = Array(repeating: 0, count: count)
        fillPositions(layers, into: &pos)
        return pos
    }

    private static func fillPositions(_ layers: [[Int]], into pos: inout [Int]) {
        for layer in layers {
            for (i, v) in layer.enumerated() { pos[v] = i }
        }
    }

    private static func groupedOrder(_ layer: [Int], keys: [Float], chains: [[Int]]) -> [Int] {
        grouped(layer, keys: keys, chains: chains, rank: nil)
    }

    private static func grouped(_ layer: [Int], keys: [Float], chains: [[Int]], rank: [Float]?) -> [Int] {
        func go(_ items: [(Int, Float)], depth: Int) -> [(Int, Float)] {
            var groups: [(Int?, [(Int, Float)])] = []
            groups.reserveCapacity(items.count)
            var index: [Int: Int] = [:]
            for it in items {
                if depth < chains[it.0].count {
                    let c = chains[it.0][depth]
                    if let gi = index[c] {
                        groups[gi].1.append(it)
                    } else {
                        index[c] = groups.count
                        groups.append((c, [it]))
                    }
                } else {
                    groups.append((nil, [it]))
                }
            }
            var keyed: [(Float, Int?, [(Int, Float)])] = groups.map { (c, members) in
                let key = members.reduce(Float(0)) { $0 + $1.1 } / Float(members.count)
                let sortedMembers = c != nil ? go(members, depth: depth + 1) : members
                return (key, c, sortedMembers)
            }
            keyed.sort { $0.0 < $1.0 }
            if let rank {
                let slots = (0..<keyed.count).filter { keyed[$0].1 != nil }
                var held = slots.map { (keyed[$0].1 ?? 0, keyed[$0].2) }
                held.sort { rank[$0.0] < rank[$1.0] }
                for (i, pair) in zip(slots, held) {
                    keyed[i].1 = pair.0
                    keyed[i].2 = pair.1
                }
            }
            return keyed.flatMap(\.2)
        }
        let items = Array(zip(layer, keys))
        return go(items, depth: 0).map(\.0)
    }

    private struct ClusterPair: Hashable {
        let a: Int
        let b: Int
    }

    private static func alignClusters(_ layers: inout [[Int]], chains: [[Int]], parents: [Int?]) {
        let k = parents.count
        if k < 2 { return }
        // Sparse lead[(a, b)] for a < b: layers where a precedes b minus those where b precedes a.
        var lead: [ClusterPair: Int] = [:]
        var meanSum = Array(repeating: Float(0), count: k)
        var meanCount = Array(repeating: 0, count: k)
        var present = Array(repeating: false, count: k)
        var seenLayer: [Int] = []
        for layer in layers {
            let denom = Float(max(layer.count, 1))
            for (i, v) in layer.enumerated() {
                for c in chains[v] {
                    if !present[c] {
                        present[c] = true
                        seenLayer.append(c)
                    }
                    meanSum[c] += Float(i) / denom
                    meanCount[c] += 1
                }
            }
            for idx in 0..<seenLayer.count {
                let a = seenLayer[idx]
                let pa = parents[a]
                if idx + 1 < seenLayer.count {
                    for b in seenLayer[(idx + 1)...] where parents[b] == pa {
                        let key = a < b ? ClusterPair(a: a, b: b) : ClusterPair(a: b, b: a)
                        let delta = a < b ? 1 : -1
                        lead[key, default: 0] += delta
                    }
                }
            }
            for c in seenLayer {
                present[c] = false
            }
            seenLayer.removeAll(keepingCapacity: true)
        }
        var behind = Array(repeating: 0, count: k)
        for (pair, v) in lead {
            if v > 0 {
                behind[pair.a] -= 1
                behind[pair.b] += 1
            } else if v < 0 {
                behind[pair.a] += 1
                behind[pair.b] -= 1
            }
        }
        let rank: [Float] = (0..<k).map { c in
            Float(behind[c]) + 0.5 * meanSum[c] / Float(max(meanCount[c], 1))
        }
        for r in 0..<layers.count {
            let keys = (0..<layers[r].count).map { Float($0) }
            layers[r] = grouped(layers[r], keys: keys, chains: chains, rank: rank)
        }
    }

    static func crossings(_ layers: [[Int]], nodes: [LNode]) -> Int {
        var pos = [Int](repeating: 0, count: nodes.count)
        var edges: [(Int, Int)] = []
        var bit: [Int] = []
        return crossings(layers, nodes: nodes, pos: &pos, edges: &edges, bit: &bit)
    }

    private static func crossings(
        _ layers: [[Int]], nodes: [LNode], pos: inout [Int], edges: inout [(Int, Int)], bit: inout [Int]
    ) -> Int {
        fillPositions(layers, into: &pos)
        var total = 0
        for layer in layers {
            edges.removeAll(keepingCapacity: true)
            for v in layer {
                for w in nodes[v].succs {
                    edges.append((pos[v], pos[w]))
                }
            }
            if edges.count <= 32 {
                for i in 0..<edges.count {
                    let a = edges[i]
                    for j in (i + 1)..<edges.count {
                        let b = edges[j]
                        if (a.0 < b.0 && a.1 > b.1) || (a.0 > b.0 && a.1 < b.1) {
                            total += 1
                        }
                    }
                }
                continue
            }
            // Barth-Junger-Mutzel inversion count over (u, v) sorted ascending.
            edges.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
            let m = (edges.map(\.1).max() ?? 0) + 1
            bit.removeAll(keepingCapacity: true)
            bit.append(contentsOf: repeatElement(0, count: m + 1))
            for (seen, (_, y)) in edges.enumerated() {
                var le = 0
                var idx = y + 1
                while idx > 0 {
                    le += bit[idx]
                    idx &= idx - 1
                }
                total += seen - le
                idx = y + 1
                while idx <= m {
                    bit[idx] += 1
                    idx += idx & -idx
                }
            }
        }
        return total
    }

    private static func isotonicAbove(
        want: [Float],
        weights: [Float],
        sep: [Float],
        floors rawFloors: [Float?]
    ) -> [Float] {
        var gap: Float = 0.0
        var lift: Float = -Float.greatestFiniteMagnitude
        var floors: [Float?] = []
        floors.reserveCapacity(want.count)
        for (i, f) in rawFloors.enumerated() {
            if i > 0 { gap += sep[i - 1] }
            if let f {
                lift = max(lift, f - gap)
            }
            floors.append(lift > -Float.greatestFiniteMagnitude ? lift + gap : nil)
        }
        var curWant = want
        var curW = weights
        while true {
            let placed = isotonic(want: curWant, weights: curW, sep: sep)
            var pinned = false
            for (i, f) in floors.enumerated() {
                if let f, placed[i] < f - 0.01, curW[i] < pinnedWeight {
                    curWant[i] = f
                    curW[i] = pinnedWeight
                    pinned = true
                }
            }
            if !pinned {
                return placed
            }
        }
    }

    static func isotonic(want: [Float], weights: [Float], sep: [Float]) -> [Float] {
        var offset: [Float] = []
        offset.reserveCapacity(want.count)
        var at: Float = 0
        for i in 0..<want.count {
            if i > 0 { at += sep[i - 1] }
            offset.append(at)
        }
        var blocks: [(mean: Float, weight: Float, count: Int)] = []
        for i in 0..<want.count {
            var b = (mean: want[i] - offset[i], weight: max(weights[i], 1e-3), count: 1)
            while let prev = blocks.last {
                if prev.mean <= b.mean { break }
                blocks.removeLast()
                let total = prev.weight + b.weight
                b = ((prev.mean * prev.weight + b.mean * b.weight) / total, total, prev.count + b.count)
            }
            blocks.append(b)
        }
        var out: [Float] = []
        out.reserveCapacity(want.count)
        for b in blocks {
            for _ in 0..<b.count {
                let i = out.count
                out.append(b.mean + offset[i])
            }
        }
        return out
    }
}
#endif
