#if !os(WASI) || !RUNE_BROWSER_ASSETS
import Foundation
import Rune

enum RouteConstants {
    static let nodeGap: Float = 5.0
    static let clusterGap: Float = 2.0
    static let labelGap: Float = 2.0
    static let portGap: Float = 14.0
}

struct EdgeRoute {
    var curve: [Vec2]
    var tipStart: Vec2
    var tipEnd: Vec2
    var dirStart: Vec2
    var dirEnd: Vec2
    var label: Vec2?
}

struct RouteCtx {
    private typealias CachedRoute = ([Vec2], Vec2?)

    let placed: LayeredLayout.Placed
    var sizes: [Vec2]
    var shapes: [NodeShape]
    let labels: [Vec2?]
    let across: Bool
    var ends: [(Int, Int)]
    var centers: [Vec2]
    var outlines: [[Vec2]]
    var slots: [[Float?]] = []
    var homes: [[Int]] = []
    var stops: [Int] = []
    private var twins: [Bool]
    private var nodeBoxes: [(Float, Float, Float, Float)]
    private var nodeGrid: SpatialGrid
    private var labelRects: [(Int, (Float, Float, Float, Float))]
    private var labelGrid: SpatialGrid
    private var clusterRects: [(Int, (Float, Float, Float, Float))]
    private var clusterGrid: SpatialGrid
    private var cachedFlip: Bool = false
    private var cached: [CachedRoute?] = []

    init(
        placed: LayeredLayout.Placed,
        sizes: [Vec2],
        shapes: [NodeShape],
        labels: [Vec2?],
        across: Bool,
        ends: [(Int, Int)],
        rectRadius: Float = FlowchartGeometry.default.rectRadius
    ) {
        self.placed = placed
        self.sizes = sizes
        self.shapes = shapes
        self.labels = labels
        self.across = across
        self.ends = ends
        self.centers = placed.centers
        let swap: (Vec2) -> Vec2 = { p in across ? Vec2(p.y, p.x) : p }
        self.outlines = (0..<sizes.count).map { v in
            ShapeRenderer.outline(shape: shapes[v], center: swap(placed.centers[v]), size: sizes[v], rectRadius: rectRadius).map(swap)
        }
        self.twins = RouteMath.computeTwins(ends)
        let nodeBoxes: [(Float, Float, Float, Float)] = (0..<sizes.count).map { v in
            let c = placed.centers[v]
            let s = swap(sizes[v])
            return (
                c.x - s.x * 0.5 - RouteConstants.nodeGap,
                c.y - s.y * 0.5 - RouteConstants.nodeGap,
                c.x + s.x * 0.5 + RouteConstants.nodeGap,
                c.y + s.y * 0.5 + RouteConstants.nodeGap
            )
        }
        self.nodeBoxes = nodeBoxes
        self.nodeGrid = SpatialGrid(boxes: nodeBoxes)
        let labelRects: [(Int, (Float, Float, Float, Float))] = (0..<labels.count).compactMap { j in
            guard let at = placed.labels[j], let s = labels[j] else { return nil }
            return (j, (at.x - s.x * 0.5, at.y - s.y * 0.5, at.x + s.x * 0.5, at.y + s.y * 0.5))
        }
        self.labelRects = labelRects
        self.labelGrid = SpatialGrid(items: labelRects) { $0.1 }
        let clusterRects: [(Int, (Float, Float, Float, Float))] = placed.clusters.enumerated().compactMap { (c, b) in
            guard b != (0, 0, 0, 0) else { return nil }
            let g = RouteConstants.clusterGap
            return (c, (b.0 - g, b.1 - g, b.2 + g, b.3 + g))
        }
        self.clusterRects = clusterRects
        self.clusterGrid = SpatialGrid(items: clusterRects) { $0.1 }
    }

    func withHomes(_ nodeHomes: [[Int]], chains: [[Int]]) -> RouteCtx {
        var copy = self
        copy.homes = nodeHomes + stops.map { chains[$0] }
        return copy
    }

    private func inHome(_ v: Int, _ c: Int) -> Bool {
        v < homes.count && homes[v].contains(c)
    }

    func withClusterEnds(_ on: [(Int?, Int?)]) -> RouteCtx {
        var copy = self
        var boxes: [(Int, Int)] = []
        for (i, pair) in on.prefix(ends.count).enumerated() {
            for (k, cOpt) in [pair.0, pair.1].enumerated() {
                guard let c = cOpt, c < placed.clusters.count else { continue }
                let b = placed.clusters[c]
                if b == (0, 0, 0, 0) { continue }
                let v: Int
                if let existing = boxes.first(where: { $0.0 == c }) {
                    v = existing.1
                } else {
                    let ctr = Vec2((b.0 + b.2) * 0.5, (b.1 + b.3) * 0.5)
                    let sz = copy.screen(Vec2(b.2 - b.0, b.3 - b.1))
                    let shape = NodeShape.rect
                    copy.outlines.append(ShapeRenderer.outline(shape: shape, center: copy.screen(ctr), size: sz).map { copy.screen($0) })
                    copy.centers.append(ctr)
                    copy.sizes.append(sz)
                    copy.shapes.append(shape)
                    let idx = copy.sizes.count - 1
                    boxes.append((c, idx))
                    copy.stops.append(c)
                    v = idx
                }
                if k == 0 {
                    copy.ends[i].0 = v
                } else {
                    copy.ends[i].1 = v
                }
            }
        }
        if !boxes.isEmpty {
            copy.twins = RouteMath.computeTwins(copy.ends)
        }
        return copy
    }

    func withTitles(_ titleBoxes: [(Float, Float, Float, Float)]) -> RouteCtx {
        var copy = self
        let count = copy.labelRects.count
        copy.labelRects.removeAll { $0.0 == Int.max }
        for box in titleBoxes {
            let r = across ? (box.1, box.0, box.3, box.2) : box
            copy.labelRects.append((Int.max, r))
        }
        if !titleBoxes.isEmpty || count != copy.labelRects.count {
            copy.labelGrid = SpatialGrid(items: copy.labelRects) { $0.1 }
        }
        return copy
    }

    func fanned(flip: Bool) -> RouteCtx {
        var copy = self
        var natural = Array(repeating: Vec2.zero, count: ends.count)
        var sides = Array(repeating: (0, 0), count: ends.count)
        var cachedRoutes: [CachedRoute?] = Array(repeating: nil, count: ends.count)
        copy.slots = Array(repeating: [nil, nil], count: ends.count)
        // Fanning one end may change the departure lane at the other.
        // Use the original ports as the run centers on both passes.
        for pass in 0..<2 {
            var list: [MermaidFan.Endpoint] = []
            list.reserveCapacity(2 * ends.count)
            for (i, pair) in ends.enumerated() {
                let (from, to) = pair
                if from == to || i >= placed.paths.count || placed.paths[i].count < 2 { continue }
                let route = cachedRoutes[i] ?? copy.routeAnchors(i, flip: flip)
                cachedRoutes[i] = route
                let anchors = route.0
                let n = anchors.count
                if pass == 0 {
                    let s0 = ieeeSign(anchors[1].y - anchors[0].y)
                    let s1 = ieeeSign(anchors[n - 1].y - anchors[n - 2].y)
                    sides[i] = (-s0 > 0 ? -1 : 1, s1 > 0 ? -1 : 1)
                    natural[i] = Vec2(anchors[0].x, anchors[n - 1].x)
                }
                list.append(.init(node: from, side: sides[i].0, portX: natural[i].x,
                                  departure: MermaidFan.departure(anchors, fromStart: true), edge: i, which: 0))
                list.append(.init(node: to, side: sides[i].1, portX: natural[i].y,
                                  departure: MermaidFan.departure(anchors, fromStart: false), edge: i, which: 1))
            }
            list.sort {
                if $0.node != $1.node { return $0.node < $1.node }
                if $0.side != $1.side { return $0.side < $1.side }
                return $0.portX < $1.portX
            }
            var changed = false
            var start = 0
            while start < list.count {
                var end = start + 1
                let node = list[start].node
                while end < list.count && list[end].node == node && list[end].side == list[start].side {
                    end += 1
                }
                let group = Array(list[start..<end])
                let xs = MermaidFan.spread(group: group, center: centers[node].x, reach: fanReach(node))
                for (x, item) in zip(xs, group) {
                    let previous = copy.slots[item.edge][item.which] ?? item.portX
                    if group.count > 1 || abs(x - item.portX) > 0.5 {
                        copy.slots[item.edge][item.which] = x
                    }
                    if abs(x - previous) > 0.5 {
                        cachedRoutes[item.edge] = nil
                        changed = true
                    }
                }
                start = end
            }
            if !changed { break }
        }
        copy.cachedFlip = flip
        copy.cached = cachedRoutes
        return copy
    }

    private func slot(_ i: Int) -> (Float?, Float?) {
        guard i < slots.count else { return (nil, nil) }
        return (slots[i][0], slots[i][1])
    }

    func screen(_ p: Vec2) -> Vec2 {
        across ? Vec2(p.y, p.x) : p
    }

    /// Rightmost intersection in screen coordinates, including curved self-loop anchors.
    func rightOutlineX(_ v: Int, at y: Float) -> Float {
        let polygon = outlines[v]
        var best: Float?
        for i in polygon.indices {
            let a = screen(polygon[i]), b = screen(polygon[(i + 1) % polygon.count])
            if (a.y - y) * (b.y - y) > 0 || abs(a.y - b.y) < 1e-4 { continue }
            let x = a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
            best = max(best ?? x, x)
        }
        return best ?? (screen(centers[v]).x + sizes[v].x / 2)
    }

    func size(_ v: Int) -> Vec2 {
        screen(sizes[v])
    }

    private func flatSide(_ v: Int) -> Bool {
        switch shapes[v] {
        case .cylinder, .linedCylinder: !across
        default: shapes[v].isFlat
        }
    }

    private func shapeReach(_ v: Int) -> Float {
        let half = size(v).x * 0.5
        if flatSide(v) { return max(half - 10.0, half * 0.5) }
        switch shapes[v] {
        case .stadium where !across: return max(half - size(v).y * 0.5 - 2.0, half * 0.4)
        case .hexagon where !across: return max(half - size(v).y * 0.25 - 6.0, half * 0.4)
        case .diamond, .hexagon: return half * 0.6
        default: return half * 0.45
        }
    }

    /// LR and RL arrows use the central side point of ordinary nodes. The
    /// fan is still free to separate several ends sharing this face.
    private func portReach(_ v: Int) -> Float {
        across && v < sizes.count - stops.count ? 0 : shapeReach(v)
    }

    private func fanReach(_ v: Int) -> Float {
        let reach = shapeReach(v)
        return flatSide(v) ? max(reach, size(v).x * 0.5 - 6.0) : reach
    }

    private func port(_ v: Int, x: Float, s: Float) -> Vec2 {
        let c = centers[v].x
        let r = portReach(v)
        return portWithin(v, x: min(max(x, c - r), c + r), s: s)
    }

    private func portWithin(_ v: Int, x: Float, s: Float) -> Vec2 {
        let c = centers[v]
        let r = fanReach(v)
        let clampedX = min(max(x, c.x - r), c.x + r)
        let poly = outlines[v]
        var best: Float? = nil
        if !poly.isEmpty {
            for i in 0..<poly.count {
                let a = poly[i]
                let b = poly[(i + 1) % poly.count]
                if (a.x - clampedX) * (b.x - clampedX) > 0.0 || abs(a.x - b.x) < 1e-4 {
                    continue
                }
                let y = a.y + (b.y - a.y) * (clampedX - a.x) / (b.x - a.x)
                if let bY = best {
                    if (y - bY) * s > 0.0 { best = y }
                } else {
                    best = y
                }
            }
        }
        if let y = best, (y - c.y) * s >= 0.0 {
            return Vec2(clampedX, y)
        }
        let t = ShapeRenderer.boundary(shape: shapes[v], center: screen(c), size: sizes[v], toward: screen(Vec2(clampedX, c.y + s * 1e4)))
        return screen(t)
    }

    private func clearOf(_ v: Int, p: Vec2, gap: Float) -> Bool {
        let c = centers[v]
        let s = size(v)
        if abs(p.x - c.x) > s.x * 0.5 + gap || abs(p.y - c.y) > s.y * 0.5 + gap {
            return true
        }
        let poly = outlines[v]
        if RouteMath.inside(poly, p) { return false }
        for i in 0..<poly.count {
            if RouteMath.segDist(p, poly[i], poly[(i + 1) % poly.count]) <= gap {
                return false
            }
        }
        return true
    }

    private func isClear(
        edge: Int, a: Vec2, b: Vec2, ends: (Int, Int), startSlope: Float = 0, endSlope: Float = 0
    ) -> Bool {
        let q = (min(a.x, b.x) - 1e-3, min(a.y, b.y) - 1e-3, max(a.x, b.x) + 1e-3, max(a.y, b.y) + 1e-3)
        var nodes: [Int] = []
        nodeGrid.query(q) { v in
            if v != ends.0 && v != ends.1 && SpatialBox.overlaps(nodeBoxes[v], q) {
                nodes.append(v)
            }
        }
        if nodes.count > 1 {
            nodes.sort()
            var deduped: [Int] = []
            deduped.reserveCapacity(nodes.count)
            for v in nodes where deduped.last != v {
                deduped.append(v)
            }
            nodes = deduped
        }
        var boxes: [(Float, Float, Float, Float)] = []
        labelGrid.query(q) { idx in
            let (j, r) = labelRects[idx]
            if j != edge && SpatialBox.overlaps(r, q) && !boxes.contains(where: { $0 == r }) {
                boxes.append(r)
            }
        }
        let (from, to) = self.ends[edge]
        var foreignBoxes: [(Float, Float, Float, Float)] = []
        clusterGrid.query(q) { idx in
            let (c, r) = clusterRects[idx]
            if SpatialBox.overlaps(r, q) && !inHome(from, c) && !inHome(to, c) && !foreignBoxes.contains(where: { $0 == r }) {
                foreignBoxes.append(r)
            }
        }
        if nodes.isEmpty && boxes.isEmpty && foreignBoxes.isEmpty {
            return true
        }
        return RouteMath.cubicSamplesOk(a, b, startSlope: startSlope, endSlope: endSlope) { p in
            for v in nodes {
                if !clearOf(v, p: p, gap: RouteConstants.nodeGap) { return false }
            }
            for r in boxes {
                if p.x >= r.0 && p.x <= r.2 && p.y >= r.1 && p.y <= r.3 { return false }
            }
            for r in foreignBoxes {
                if p.x >= r.0 && p.x <= r.2 && p.y >= r.1 && p.y <= r.3 { return false }
            }
            return true
        }
    }

    private func ieeeSign(_ v: Float) -> Float {
        v.sign == .minus ? -1.0 : 1.0
    }

    func route(_ i: Int, flip: Bool, insets: (Float, Float)) -> EdgeRoute {
        var anchors: [Vec2]
        let at: Vec2?
        if flip == cachedFlip, i < cached.count, let hit = cached[i] {
            (anchors, at) = hit
        } else {
            (anchors, at) = routeAnchors(i, flip: flip)
        }
        let n = anchors.count
        let s0 = ieeeSign(anchors[1].y - anchors[0].y)
        let s1 = ieeeSign(anchors[n - 1].y - anchors[n - 2].y)
        let tipStart = anchors[0]
        let tipEnd = anchors[n - 1]
        if abs(anchors[1].y - anchors[0].y) > insets.0 + 4.0 {
            anchors[0].y += s0 * insets.0
        }
        if abs(anchors[n - 1].y - anchors[n - 2].y) > insets.1 + 4.0 {
            anchors[n - 1].y -= s1 * insets.1
        }
        return EdgeRoute(
            curve: curve(for: i, anchors: anchors).map { screen($0) },
            tipStart: screen(tipStart),
            tipEnd: screen(tipEnd),
            dirStart: screen(Vec2(0, -s0)),
            dirEnd: screen(Vec2(0, s1)),
            label: at.map { screen($0) }
        )
    }

    private func curve(for edge: Int, anchors: [Vec2]) -> [Vec2] {
        var slopes = RouteMath.anchorSlopes(anchors)
        for k in anchors.indices.dropLast() where slopes[k] != 0 || slopes[k + 1] != 0 {
            if !isClear(edge: edge, a: anchors[k], b: anchors[k + 1], ends: ends[edge],
                        startSlope: slopes[k], endSlope: slopes[k + 1]) {
                slopes[k] = 0
                slopes[k + 1] = 0
            }
        }
        return RouteMath.curve(anchors, slopes: slopes)
    }

    private func routeAnchors(_ i: Int, flip: Bool) -> ([Vec2], Vec2?) {
        var path = placed.paths[i]
        if flip { path.reverse() }
        let label = placed.labels[i]
        let twin = twins[i]
        let labelAt = label.flatMap { l in path.firstIndex(of: l) }
        var anchors = computeAnchors(i, path: path, all: twin, at: nil)
        var at = label

        if let l = label, let sz = labels[i], !twin {
            let line = curve(for: i, anchors: anchors)
            func upright(_ p: Vec2) -> Bool {
                if let a = RouteMath.along(line, y: p.y - sz.y * 0.5),
                   let b = RouteMath.along(line, y: p.y + sz.y * 0.5) {
                    return abs(a - b) < 1.0
                }
                return false
            }
            if let xOn = RouteMath.along(line, y: l.y),
               upright(Vec2(xOn, l.y)),
               labelFits(i, p: Vec2(xOn, l.y), size: sz) {
                at = Vec2(xOn, l.y)
            } else {
                anchors = computeAnchors(i, path: path, all: false, at: labelAt)
                if let k = anchors.firstIndex(of: l), k > 0, k + 1 < anchors.count {
                    let previous = anchors[k - 1], next = anchors[k + 1]
                    let s = ieeeSign(next.y - previous.y)
                    let h = sz.y * 0.5 * s
                    let outside = l.x < min(previous.x, next.x) - 0.5 || l.x > max(previous.x, next.x) + 0.5
                    func fits(_ x: Float) -> Bool {
                        (abs(l.x - x) <= 8 || outside) &&
                            (l.y - h - previous.y) * s > 4 && (next.y - l.y - h) * s > 4 &&
                            labelFits(i, p: Vec2(x, l.y), size: sz) &&
                            isClear(edge: i, a: previous, b: Vec2(x, l.y - h), ends: ends[i]) &&
                            isClear(edge: i, a: Vec2(x, l.y + h), b: next, ends: ends[i])
                    }
                    let x = [next.x, previous.x].first(where: fits) ?? l.x
                    at = Vec2(x, l.y)
                    anchors.replaceSubrange(k...k, with: [Vec2(x, l.y - h), Vec2(x, l.y + h)])
                }
            }
        }
        return (anchors, at)
    }

    private func computeAnchors(_ i: Int, path: [Vec2], all: Bool, at: Int?) -> [Vec2] {
        func keep(_ k: Int) -> Bool { all || k == at }
        let (from, to) = ends[i]
        let n = path.count
        let endsPair = (from, to)
        let s0 = ieeeSign(path[1].y - path[0].y)
        let s1 = ieeeSign(path[n - 1].y - path[n - 2].y)
        if !all && at == nil, let pair = direct(i, path: path, s0: s0, s1: s1) {
            return pair
        }
        let sl = slot(i)
        let start = sl.0.map { portWithin(from, x: $0, s: s0) } ?? port(from, x: path[1].x, s: s0)
        let end = sl.1.map { portWithin(to, x: $0, s: -s1) } ?? port(to, x: path[n - 2].x, s: -s1)
        if !all && at == nil && s0 == s1, let lane = singleLane(i, path: path, a: start, b: end, s: s0) {
            return lane
        }
        var pts = path
        pts[0] = start
        pts[n - 1] = end

        var kept = [0]
        var k = 0
        while k < n - 1 {
            let stop = ((k + 1)..<n).first(where: { $0 == n - 1 || keep($0) }) ?? (n - 1)
            let next = ((k + 1)...stop).reversed().first(where: { $0 == k + 1 || isClear(edge: i, a: pts[k], b: pts[$0], ends: endsPair) }) ?? (k + 1)
            kept.append(next)
            k = next
        }
        var out = kept.map { pts[$0] }
        let m = out.count
        func near(_ node: Int, toward: Vec2, sign: Float, slot: Float?) -> Vec2? {
            let center = centers[node].x
            let reach = portReach(node)
            let span = reach > 0 ? reach : shapeReach(node)
            let aim = reach > 0 ? toward.x : center
            var xs = (0...8).map { k in center - span + 2 * span * Float(k) / 8 }
            xs.append(min(max(aim, center - span), center + span))
            xs.sort {
                let lhs = abs($0 - aim), rhs = abs($1 - aim)
                return lhs == rhs ? $0 < $1 : lhs < rhs
            }
            if let slot { xs.insert(slot, at: 0) }
            for x in xs {
                let p = portWithin(node, x: x, s: sign)
                if isClear(edge: i, a: p, b: toward, ends: endsPair) { return p }
            }
            return nil
        }
        if let p = near(from, toward: out[1], sign: s0, slot: sl.0) { out[0] = p }
        if let q = near(to, toward: out[m - 2], sign: -s1, slot: sl.1) { out[m - 1] = q }
        return out
    }

    /// Route a long bypass on a single lane with gentle entry and exit ramps.
    /// Both the tip and the inset stroke must clear the intervening obstacles.
    private func singleLane(_ i: Int, path: [Vec2], a: Vec2, b: Vec2, s: Float) -> [Vec2]? {
        let span = (b.y - a.y) * s
        guard span >= 24, path.count >= 3 else { return nil }
        let pair = ends[i]
        func clear(_ p: Vec2, _ q: Vec2) -> Bool {
            isClear(edge: i, a: p, b: q, ends: pair)
        }
        func clearRamp(_ p: Vec2, _ direction: Float, _ q: Vec2) -> Bool {
            clear(p, q) && clear(Vec2(p.x, p.y + direction * 6), q)
        }
        func ramp(_ p: Vec2, _ x: Float, _ direction: Float, _ cap: Float) -> Float? {
            let dx = abs(x - p.x)
            let low = min(max(0.75 * dx, 20), cap), high = min(max(2.8 * dx, 52), cap)
            guard high >= low - 0.001 else { return nil }
            for k in (0..<12).reversed() {
                let distance = low + (high - low) * Float(k) / 11
                guard clearRamp(p, direction, Vec2(x, p.y + direction * distance)) else { continue }
                let eased = max(distance * 0.92, low)
                if k < 11, clearRamp(p, direction, Vec2(x, p.y + direction * eased)) { return eased }
                return distance
            }
            return nil
        }
        if abs(b.x - a.x) >= 0.5 {
            var best: (distance: Float, bend: Vec2)?
            if let d = ramp(b, a.x, -s, span - 4) {
                let p = Vec2(a.x, b.y - s * d)
                if clear(a, p) { best = (d, p) }
            }
            if let d = ramp(a, b.x, s, span - 4), d >= best?.distance ?? 0 {
                let p = Vec2(b.x, a.y + s * d)
                if clear(p, b) { best = (d, p) }
            }
            if let best { return [a, best.bend, b] }
        }
        let interior = path.dropFirst().dropLast()
        func cost(_ x: Float) -> Float { abs(x - a.x) + abs(x - b.x) }
        let lanes = interior.map(\.x).sorted { cost($0) < cost($1) }
        var previous: Float?
        for x in lanes {
            if let previous, abs(previous - x) < 1 { continue }
            previous = x
            guard abs(x - a.x) >= 0.5 && abs(x - b.x) >= 0.5 else { continue }
            var low = Float.infinity, high = -Float.infinity
            for p in interior where abs(p.x - x) < 2 {
                let u = min(span, max(0, (p.y - a.y) * s))
                low = min(low, u)
                high = max(high, u)
            }
            let mid = low <= high ? (low + high) * 0.5 : span * 0.5
            guard var d1 = ramp(a, x, s, min(max(mid, 24), span * 0.8)),
                  var d2 = ramp(b, x, -s, min(max(span - mid, 24), span * 0.8)) else { continue }
            if d1 + d2 > span {
                let ratio = span / (d1 + d2)
                d1 *= ratio
                d2 *= ratio
            }
            let first = Vec2(x, a.y + s * d1), last = Vec2(x, b.y - s * d2)
            if clearRamp(a, s, first) && clearRamp(b, -s, last) && clear(first, last) {
                return abs(last.y - first.y) < 1 ? [a, first, b] : [a, first, last, b]
            }
        }
        return nil
    }

    private func direct(_ i: Int, path: [Vec2], s0: Float, s1: Float) -> [Vec2]? {
        let tries = 16
        let (from, to) = ends[i]
        let c0 = centers[from].x, c1 = centers[to].x
        let r0 = portReach(from), r1 = portReach(to)
        var xs = path.dropFirst().dropLast().map(\.x)
        xs.append(contentsOf: [c0, c1, c0 - r0, c0 + r0, c1 - r1, c1 + r1])
        var xa: [Float] = []
        var xb: [Float] = []
        xa.reserveCapacity(min(xs.count, 16))
        xb.reserveCapacity(min(xs.count, 16))
        for x in xs {
            let a = min(max(x, c0 - r0), c0 + r0)
            if !xa.contains(where: { $0.bitPattern == a.bitPattern }) {
                xa.append(a)
            }
            let b = min(max(x, c1 - r1), c1 + r1)
            if !xb.contains(where: { $0.bitPattern == b.bitPattern }) {
                xb.append(b)
            }
        }
        var pairs: [(Float, Float)] = []
        pairs.reserveCapacity(xa.count * xb.count)
        for a in xa {
            for b in xb {
                pairs.append((a, b))
            }
        }
        func best(_ input: [(Float, Float)]) -> [Vec2]? {
            let sorted = input.sorted {
                let ca = abs($0.0 - $0.1) * 4.0 + abs($0.0 - c0) + abs($0.1 - c1)
                let cb = abs($1.0 - $1.1) * 4.0 + abs($1.0 - c0) + abs($1.1 - c1)
                return ca < cb
            }
            var dedup: [(Float, Float)] = []
            for p in sorted {
                if let last = dedup.last, abs(p.0 - last.0) < 0.5 && abs(p.1 - last.1) < 0.5 {
                    continue
                }
                dedup.append(p)
                if dedup.count >= tries { break }
            }
            for (x0, x1) in dedup {
                let a = portWithin(from, x: x0, s: s0)
                let b = portWithin(to, x: x1, s: -s1)
                if isClear(edge: i, a: a, b: b, ends: (from, to)) {
                    return [a, b]
                }
            }
            return nil
        }
        let sl = slot(i)
        if sl.0 != nil || sl.1 != nil {
            return best(pairs.map { (sl.0 ?? $0.0, sl.1 ?? $0.1) })
        }
        return best(pairs)
    }

    private func labelFits(_ i: Int, p: Vec2, size: Vec2) -> Bool {
        let hw = size.x * 0.5 + RouteConstants.labelGap
        let hh = size.y * 0.5 + RouteConstants.labelGap
        let corners = [
            Vec2(p.x - hw, p.y - hh),
            Vec2(p.x + hw, p.y - hh),
            Vec2(p.x + hw, p.y + hh),
            Vec2(p.x - hw, p.y + hh),
            p,
        ]
        let rect = (p.x - hw, p.y - hh, p.x + hw, p.y + hh)
        var nodesOk = true
        nodeGrid.query(rect) { v in
            if !nodesOk { return }
            let c = centers[v], s = self.size(v)
            let apart = abs(p.x - c.x) > hw + s.x * 0.5 || abs(p.y - c.y) > hh + s.y * 0.5
            if !apart {
                let clearCorners = !corners.contains(where: { RouteMath.inside(outlines[v], $0) })
                let clearOutline = !outlines[v].contains(where: { abs($0.x - p.x) <= hw && abs($0.y - p.y) <= hh })
                if !(clearCorners && clearOutline) {
                    nodesOk = false
                }
            }
        }
        if !nodesOk { return false }
        var bordersOk = true
        clusterGrid.query(rect) { idx in
            let (c, _) = clusterRects[idx]
            if bordersOk && RouteMath.straddles(rect, placed.clusters[c]) {
                bordersOk = false
            }
        }
        if !bordersOk { return false }
        var labelsOk = true
        labelGrid.query(rect) { idx in
            let (j, r) = labelRects[idx]
            if labelsOk && j != i && !(p.x + hw < r.0 || p.x - hw > r.2 || p.y + hh < r.1 || p.y - hh > r.3) {
                labelsOk = false
            }
        }
        return labelsOk
    }
}

enum RouteMath {
    private struct EdgePairKey: Hashable {
        let lo: Int
        let hi: Int
    }

    static func computeTwins(_ ends: [(Int, Int)]) -> [Bool] {
        var counts: [EdgePairKey: Int] = [:]
        counts.reserveCapacity(ends.count)
        for (a, b) in ends {
            counts[EdgePairKey(lo: min(a, b), hi: max(a, b)), default: 0] += 1
        }
        return ends.map { (a, b) in (counts[EdgePairKey(lo: min(a, b), hi: max(a, b))] ?? 0) > 1 }
    }

    /// The controls of the cubic from `a` to `b` that leaves and arrives along the rank axis, and
    /// how many samples flatten it; `nil` when the pair is straight down the rank axis.
    private static func cubicControls(
        _ a: Vec2, _ b: Vec2, _ m0: Float, _ m1: Float
    ) -> (Vec2, Vec2, Int)? {
        let dy = b.y - a.y
        let c1: Vec2, c2: Vec2
        if m0 == 0 && m1 == 0 {
            if abs(b.x - a.x) < 0.25 { return nil }
            c1 = Vec2(a.x, a.y + dy * 0.5)
            c2 = Vec2(b.x, b.y - dy * 0.5)
        } else {
            c1 = Vec2(a.x + m0 * dy / 3, a.y + dy / 3)
            c2 = Vec2(b.x - m1 * dy / 3, b.y - dy / 3)
        }
        let len = CanvasMath.dist(a, c1) + CanvasMath.dist(c1, c2) + CanvasMath.dist(c2, b)
        let steps = Int(min(max(ceilf(len / 3.0), 8.0), 96.0))
        return (c1, c2, steps)
    }

    static func cubicSamplesOk(
        _ a: Vec2, _ b: Vec2, startSlope: Float = 0, endSlope: Float = 0, ok: (Vec2) -> Bool
    ) -> Bool {
        func segOk(_ w0: Vec2, _ w1: Vec2) -> Bool {
            let steps = Int(max(ceilf(CanvasMath.dist(w0, w1) / 3.0), 1.0))
            for k in 0..<steps {
                if !ok(CanvasMath.lerp(w0, w1, Float(k) / Float(steps))) {
                    return false
                }
            }
            return true
        }
        guard let (c1, c2, steps) = cubicControls(a, b, startSlope, endSlope) else {
            return segOk(a, b) && ok(b)
        }
        var prev = a
        for s in 1...steps {
            let cur = CanvasMath.bezier(a, c1, c2, b, Float(s) / Float(steps))
            if !segOk(prev, cur) {
                return false
            }
            prev = cur
        }
        return ok(b)
    }
    static func cubic(_ a: Vec2, _ b: Vec2) -> [Vec2] {
        curve([a, b], slopes: [0, 0])
    }

    /// Monotone cubic Hermite slopes join bends smoothly without overshooting
    /// their x range. The endpoints and turning points remain upright.
    static func anchorSlopes(_ anchors: [Vec2]) -> [Float] {
        var slopes = [Float](repeating: 0, count: anchors.count)
        func segment(_ i: Int) -> (Float, Float) {
            let d = anchors[i + 1] - anchors[i]
            return (d.y, abs(d.x) < 0.25 || abs(d.y) < 1e-4 ? 0 : d.x / d.y)
        }
        for k in anchors.indices.dropFirst().dropLast() {
            let (dy0, d0) = segment(k - 1)
            let (dy1, d1) = segment(k)
            if dy0 * dy1 > 0 && d0 * d1 > 0 {
                let h0 = abs(dy0), h1 = abs(dy1)
                let w1 = 2 * h1 + h0, w2 = h1 + 2 * h0
                slopes[k] = (w1 + w2) / (w1 / d0 + w2 / d1)
            }
        }
        return slopes
    }

    static func curve(_ anchors: [Vec2], slopes: [Float]? = nil) -> [Vec2] {
        guard let first = anchors.first else { return [] }
        var out = [first]
        let slopes = slopes ?? anchorSlopes(anchors)
        for i in anchors.indices.dropLast() {
            let a = anchors[i], b = anchors[i + 1]
            guard let (c1, c2, steps) = cubicControls(a, b, slopes[i], slopes[i + 1]) else {
                out.append(b)
                continue
            }
            for k in 1...steps {
                out.append(CanvasMath.bezier(a, c1, c2, b, Float(k) / Float(steps)))
            }
        }
        return out
    }

    static func along(_ pts: [Vec2], y: Float) -> Float? {
        guard pts.count >= 2 else { return nil }
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            if (a.y - y) * (b.y - y) > 0.0 || abs(a.y - b.y) < 1e-5 { continue }
            return a.x + (b.x - a.x) * (y - a.y) / (b.y - a.y)
        }
        return nil
    }

    static func straddles(_ r: (Float, Float, Float, Float), _ c: (Float, Float, Float, Float)) -> Bool {
        let overlaps = r.0 < c.2 && r.2 > c.0 && r.1 < c.3 && r.3 > c.1
        let within = r.0 >= c.0 && r.2 <= c.2 && r.1 >= c.1 && r.3 <= c.3
        return overlaps && !within
    }

    static func inside(_ poly: [Vec2], _ p: Vec2) -> Bool {
        CanvasMath.containsPolygon(poly, p)
    }

    static func segDist(_ p: Vec2, _ a: Vec2, _ b: Vec2) -> Float {
        let dx = b.x - a.x, dy = b.y - a.y
        let l = dx * dx + dy * dy
        let t: Float = l < 1e-6 ? 0.0 : min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / l, 0.0), 1.0)
        return CanvasMath.dist(p, Vec2(a.x + dx * t, a.y + dy * t))
    }
}
#endif
