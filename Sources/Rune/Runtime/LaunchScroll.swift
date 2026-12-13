import RuneMotion

/// Scroll motion under a launch. A smooth scroll moves both ends of its path,
/// while a layout jump moves only the destination. Each repaint of one frame
/// starts with the same previous sample (motion/launches.rs, Pass::ride).
internal struct LaunchRide {
    private struct Drawn {
        var at: Double
        var commit: UInt64
        var offset: Vec2
    }

    private struct Pass {
        var now: Double
        var commit: UInt64
        var drawn: Drawn?
        var shift: Vec2
        var drift: Vec2
    }

    private var pass: Pass?
    private var drawn: Drawn?
    private(set) var shift: Vec2
    private var drift = Vec2.zero
    var last: Vec2 { drawn?.offset ?? shift }

    init(_ origin: Vec2) { shift = origin }

    /// Amount of a commit's motion that continues the preceding glide.
    private static func continuing(_ moved: Float, _ expected: Float) -> Float {
        guard moved * expected > 0 else { return 0 }
        return moved < 0 ? max(moved, expected) : min(moved, expected)
    }

    /// Returns the change to the path's starting point. Scroll offsets are
    /// positive toward the trailing edge, opposite to motion on screen.
    @discardableResult
    mutating func advance(at now: Double, offset: Vec2, commit: UInt64) -> Vec2 {
        let base: Pass
        if let pass, pass.now == now, pass.commit == commit {
            base = pass
        } else {
            base = Pass(now: now, commit: commit, drawn: drawn, shift: shift, drift: drift)
            pass = base
        }
        let before = shift
        if let previous = base.drawn {
            let dt = Float(max(0, now - previous.at))
            let move = Vec2(offset.x - previous.offset.x, offset.y - previous.offset.y)
            let ride = previous.commit == commit ? move : Vec2(
                Self.continuing(move.x, base.drift.x * dt),
                Self.continuing(move.y, base.drift.y * dt)
            )
            shift = Vec2(base.shift.x + ride.x, base.shift.y + ride.y)
            drift = dt > 1e-6 ? Vec2(ride.x / dt, ride.y / dt) : base.drift
        }
        drawn = Drawn(at: now, commit: commit, offset: offset)
        return Vec2(before.x - shift.x, before.y - shift.y)
    }

    func correction(travel: Vec2) -> Vec2 {
        Vec2((last.x - shift.x) * (1 - travel.x), (last.y - shift.y) * (1 - travel.y))
    }

    mutating func restart() {
        pass = nil
        shift = last
    }
}

/// The scene path is in unscaled layout coordinates. Element reports also
/// carry the scroll transformed through the ancestor zoom and rotation.
internal struct LaunchScroll {
    var placement: LaunchRide
    private var report: LaunchRide
    var layoutTarget: MotionRect?
    var ancestorOrigins: [NodeId: Vec2] = [:]
    private var folded = Vec2.zero
    private var foldedAt = Vec2.zero

    init(position: Vec2, reported: Vec2) {
        placement = LaunchRide(position)
        report = LaunchRide(reported)
    }

    private func carried(travel: Vec2) -> Vec2 {
        func remaining(_ value: Float, _ start: Float, _ progress: Float) -> Float {
            start > 1e-4 ? value * min(max((1 - progress) / start, 0), 1) : 0
        }
        let fix = report.correction(travel: travel)
        return Vec2(fix.x + remaining(folded.x, foldedAt.x, travel.x),
                    fix.y + remaining(folded.y, foldedAt.y, travel.y))
    }

    mutating func correction(at now: Double, offset: Vec2, travel: Vec2, commit: UInt64) -> Vec2 {
        report.advance(at: now, offset: offset, commit: commit)
        return carried(travel: travel)
    }

    mutating func fold(at travel: Vec2) {
        folded = carried(travel: travel)
        foldedAt = Vec2(1 - travel.x, 1 - travel.y)
        report.restart()
        placement.restart()
    }
}

extension Runtime {
    internal func presentLaunchedRowHeights(in frame: inout FrameOutput) {
        guard !launchScrollById.isEmpty else { return }
        var heights: [NodeId: Float] = [:]
        for id in launchScrollById.keys {
            guard let node = mountedNode(id) else { continue }
            let key = node.el.foldGlideSpec != nil ? "fold:\(node.path)" : "growth:\(node.path)"
            if let entry = growthRows[key] { heights[id] = max(0, entry.track.h) }
        }
        guard !heights.isEmpty else { return }
        var changed = Set(frame.changed.map(\.id))
        for i in frame.nodes.indices {
            let id = frame.nodes[i].id
            guard let height = heights[id] else { continue }
            frame.nodes[i].rect.bottom = frame.nodes[i].rect.top + height
            frame.byId[id] = frame.nodes[i]
            if frame.nodes[i] != lastFrameOutput?.poseIndex[id] { changed.insert(id) }
        }
        frame.changed = frame.nodes.filter { changed.contains($0.id) }
    }

    internal func foldLaunchScroll(_ id: NodeId) {
        guard let travel = scene.store.sample(id, Props.TRAVEL) ?? scene.get(id, Props.TRAVEL) else { return }
        launchScrollById[id]?.fold(at: travel)
    }

    internal func scrollInWindow(_ offset: Vec2, scale: Vec2, turn: Turn?) -> Vec2 {
        let x = offset.x * scale.x
        let y = offset.y * scale.y
        guard let turn else { return Vec2(x, y) }
        return Vec2(turn.a * x + turn.b * y, turn.c * x + turn.d * y)
    }

    internal func launchTakeoffScroll(for node: FlatNode, in nodes: [FlatNode]) -> LaunchScroll {
        var sum = Vec2.zero
        var position = Vec2.zero
        var parent = node.parentIndex
        while let i = parent {
            let ancestor = nodes[i]
            if !ancestor.el.layout.scrollAxes.isEmpty,
               let info = firstReportedElement(where: { $0.path == ancestor.path && !$0.exiting }),
               info.scrolled.count == 2 {
                position.x += ancestor.flow == .rtl ? -info.scrolled[0] : info.scrolled[0]
                position.y += info.scrolled[1]
                let v = scrollInWindow(Vec2(info.scrolled[0], info.scrolled[1]),
                                       scale: presentedScales[ancestor.path] ?? Vec2(1, 1),
                                       turn: hitGeometryByPath[ancestor.path]?.turn)
                sum.x += v.x
                sum.y += v.y
            }
            parent = ancestor.parentIndex
        }
        return LaunchScroll(position: position, reported: sum)
    }

    /// Scroll is already in the scene's destination rectangle. Carry the
    /// continuous component into the start too, exactly once per frame.
    internal func advanceLaunchScrolls(at now: Double) {
        guard !launchScrollById.isEmpty else { return }
        for id in launchScrollById.keys {
            guard let node = mountedNode(id) else { continue }
            var sum = Vec2.zero
            var parent = node.parentIndex
            while let i = parent {
                let ancestor = flatNodes[i]
                sum.x += ancestor.scrollShift.x
                sum.y += ancestor.scrollShift.y
                parent = ancestor.parentIndex
            }
            if let delta = launchScrollById[id]?.placement.advance(at: now, offset: sum, commit: commitCount) {
                scene.translateLaunchStart(id, by: delta)
            }
        }
    }

    /// Kept scroll can repaint the takeoff frame. Change its projected
    /// endpoint by the full delta but move the start only by the glide.
    internal func keptLaunchDelta(_ id: NodeId, by delta: Vec2, at now: Double) -> Vec2 {
        guard var scroll = launchScrollById[id], let travel = scene.get(id, Props.TRAVEL) else { return delta }
        let last = scroll.placement.last
        let offset = Vec2(last.x + delta.x, last.y + delta.y)
        let start = scroll.placement.advance(at: now, offset: offset, commit: commitCount)
        launchScrollById[id] = scroll
        scene.translateLaunchStart(id, by: start)
        return Vec2(delta.x * travel.x - start.x * (1 - travel.x),
                    delta.y * travel.y - start.y * (1 - travel.y))
    }

    internal func makeCarriedScrollCache() -> [Vec2?] {
        guard !scrollOffsets.isEmpty, launchScrollById.isEmpty, !hasActiveExitingNodes else { return [] }
        // If a mounted viewport lost its scroll axes, its retained offset still affects
        // descendants. Offsets for unmounted paths cannot occur in a live ancestor chain.
        for path in scrollOffsets.keys {
            if let i = nodeByPath[path], flatNodes[i].el.layout.scrollAxes.isEmpty { return [] }
        }
        return Array(repeating: nil, count: flatNodes.count)
    }

    internal func carriedScroll(for node: borrowing FlatNode, scale: (String) -> Vec2?, cache: inout [Vec2?],
                                live: Bool = true, turn: (String) -> Turn?) -> Vec2 {
        // Descendants of the same nearest scroll viewport have the same inner-to-outer sum,
        // including the presentation scale and turn of every enclosing viewport.
        if !cache.isEmpty, node.index >= 0, node.index < flatNodes.count,
           flatNodes[node.index].nodeId == node.nodeId {
            guard let viewport = node.enclosingScrollIndex else { return .zero }
            if let value = cache[viewport] { return value }
            let value = uncachedCarriedScroll(for: node, scale: scale, live: live, turn: turn)
            // Raised or reparented content can precede the authored scroll ancestors in
            // presentation order. Their scales and turns become available during this paint.
            var ancestor: Int? = viewport
            while let i = ancestor {
                guard scale(flatNodes[i].path) != nil else { return value }
                ancestor = flatNodes[i].enclosingScrollIndex
            }
            cache[viewport] = value
            return value
        }
        return uncachedCarriedScroll(for: node, scale: scale, live: live, turn: turn)
    }

    private func uncachedCarriedScroll(for node: borrowing FlatNode, scale: (String) -> Vec2?, live: Bool, turn: (String) -> Turn?) -> Vec2 {
        let hasLaunches = !launchScrollById.isEmpty
        guard hasLaunches || !scrollOffsets.isEmpty else { return .zero }
        var sum = Vec2.zero
        var launches: [(id: NodeId, inner: Vec2)] = []
        let startId = node.nodeId
        if hasLaunches, launchScrollById[startId] != nil {
            launches.append((startId, sum))
        }
        var parentIdx = node.parentIndex
        while let idx = parentIdx, flatNodes.indices.contains(idx) {
            let itemId = flatNodes[idx].nodeId
            if itemId != startId, var offset = scrollOffsets[flatNodes[idx].path] {
                offset.y += slice2State.scrollExtraYByPath[flatNodes[idx].path] ?? 0
                let v = scrollInWindow(offset, scale: scale(flatNodes[idx].path) ?? Vec2(1, 1), turn: turn(flatNodes[idx].path))
                sum.x += v.x
                sum.y += v.y
            }
            if hasLaunches, launchScrollById[itemId] != nil {
                launches.append((itemId, sum))
            }
            parentIdx = flatNodes[idx].parentIndex
        }
        var carried = sum
        for (id, inner) in launches {
            guard let travel = scene.store.sample(id, Props.TRAVEL) ?? scene.get(id, Props.TRAVEL),
                  var launch = launchScrollById[id] else { continue }
            let offset = Vec2(sum.x - inner.x, sum.y - inner.y)
            let fix = launch.correction(at: scene.now, offset: offset, travel: travel, commit: commitCount)
            carried.x -= fix.x
            carried.y -= fix.y
            if live { launchScrollById[id] = launch }
        }
        return carried
    }
}
