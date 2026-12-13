import RuneMotion

private struct SnapCandidate {
    let id: NodeId
    let spec: ScrollSnapSpec
    let x: ScrollSnapInterval
    let y: ScrollSnapInterval

    func area(_ horizontal: Bool) -> ScrollSnapInterval { horizontal ? x : y }
}

internal enum PendingScrollSnap: Equatable {
    case idle, nearest, phased, held, from(Double)
}

internal final class ScrollSnapLane {
    var target: ScrollSnapHit?
    var pending = PendingScrollSnap.idle
    var wasCoasting = false
    var gliding = false
}

/// Candidate geometry lives only for snap-enabled viewports. Rects are stored
/// in document space, so wheel and fling retargets need no tree traversal.
internal final class ScrollSnapViewport {
    static let settleTolerance = 0.75
    let id: NodeId
    let path: String
    let x = ScrollSnapLane()
    let y = ScrollSnapLane()
    private var xPort = ScrollSnapInterval(0, 0)
    private var yPort = ScrollSnapInterval(0, 0)
    private var candidates: [SnapCandidate] = []
    private var type = ScrollSnapType.none
    private var axes = ScrollAxes()
    private var lastHorizontal = false
    var index = 0
    var initialized = false
    var layoutChanged = true
    var reported: String??
    var lastPosition: SIMD2<Double>?

    init(id: NodeId, path: String) {
        self.id = id
        self.path = path
    }

    func lane(_ horizontal: Bool) -> ScrollSnapLane { horizontal ? x : y }
    func hasAxis(_ horizontal: Bool) -> Bool { axes.contains(horizontal ? .horizontal : .vertical) }
    func active(_ horizontal: Bool) -> Bool { hasAxis(horizontal) && type.snaps(horizontal) }
    var mandatory: Bool { type.isMandatory }
    private func port(_ horizontal: Bool) -> ScrollSnapInterval { horizontal ? xPort : yPort }

    func prepare<State>(_ runtime: Runtime<State>, at i: Int) {
        let view = runtime.flatNodes[i]
        let spec = view.el.scrollSnapSpec ?? ScrollSnapSpec()
        index = i
        layoutChanged = true
        lastPosition = nil
        type = spec.type
        axes = view.el.layout.scrollAxes
        candidates.removeAll(keepingCapacity: true)
        for h in [true, false] where !active(h) {
            lane(h).target = nil
            lane(h).pending = .idle
            lane(h).gliding = false
        }
        guard type.isActive else { return }
        let viewport = view.unscrolledRect
        let rtl = view.flow == .rtl
        let padding = spec.effectivePadding(view.el.scrollMarginPts)
        let origin = runtime.wideScrollLayouts[path]?.origin ?? 0
        xPort = .port(viewport, padding: padding, rtl: rtl, horizontal: true)
        yPort = .port(viewport, padding: padding, rtl: rtl, horizontal: false)
        for j in (i + 1)..<runtime.flatNodes.count {
            let item = runtime.flatNodes[j]
            guard let parent = item.parentIndex, parent >= i else { break }
            guard item.enclosingScrollIndex == i, let itemSpec = item.el.scrollSnapSpec,
                  itemSpec.alignX != .none || itemSpec.alignY != .none,
                  !runtime.subtreeExiting(j) else { continue }
            let rect = item.unscrolledRect
            let m = itemSpec.margin
            candidates.append(SnapCandidate(
                id: item.nodeId, spec: itemSpec,
                x: .area(rect, in: viewport, margin: m, rtl: rtl, horizontal: true, origin: 0),
                y: .area(rect, in: viewport, margin: m, rtl: rtl, horizontal: false, origin: origin)
            ))
        }
    }

    func resolve(
        _ h: Bool, intended: Double, position: SIMD2<Double>, maximum: SIMD2<Double>,
        start: Double? = nil, direction: Double = 0, preferPrevious: Bool = true
    ) -> ScrollSnapHit? {
        guard active(h) else { return nil }
        let limit = maximum[h ? 0 : 1]
        let crossMax = maximum[h ? 1 : 0]
        let cross = min(max(0, position[h ? 1 : 0]), crossMax)
        let area = port(h)
        let other = port(!h)
        var resolver = ScrollSnapResolver(
            intended: intended, maximum: limit, start: start, direction: direction,
            port: area, type: type, preferred: preferPrevious ? lane(h).target?.id : nil
        )
        for item in candidates {
            let align = item.spec.align(h)
            guard align != .none else { continue }
            let crossDistance: Double
            if hasAxis(!h) {
                let laneArea = item.area(!h)
                guard other.overlaps(laneArea, at: cross) else { continue }
                if active(!h), let alignment = other.target(
                    laneArea, align: item.spec.align(!h), maximum: crossMax, intended: cross, mandatory: mandatory
                ) {
                    crossDistance = abs(alignment.offset - cross)
                } else {
                    crossDistance = abs(laneArea.midpoint - cross - other.midpoint)
                }
            } else {
                crossDistance = 0
            }
            guard let target = area.target(
                item.area(h), align: align, maximum: limit, intended: resolver.intended, mandatory: mandatory
            ) else { continue }
            let hit = ScrollSnapHit(id: item.id, offset: target.offset)
            resolver.visit(hit, covering: target.covering, stop: item.spec.stop, cross: crossDistance)
        }
        return resolver.result
    }

    func previous(
        _ h: Bool, intended: Double, position: SIMD2<Double>, maximum: SIMD2<Double>, checkCross: Bool
    ) -> ScrollSnapHit? {
        guard let target = lane(h).target, let item = candidates.first(where: { $0.id == target.id }) else { return nil }
        if checkCross && hasAxis(!h) {
            let cross = min(max(0, position[h ? 1 : 0]), maximum[h ? 1 : 0])
            guard port(!h).overlaps(item.area(!h), at: cross) else { return nil }
        }
        guard let choice = port(h).target(
            item.area(h), align: item.spec.align(h), maximum: maximum[h ? 0 : 1], intended: intended, mandatory: true
        ) else { return nil }
        return ScrollSnapHit(id: item.id, offset: choice.offset)
    }

    func record(_ h: Bool, hit: ScrollSnapHit?) {
        let axis = lane(h)
        axis.target = hit
        axis.pending = .idle
        axis.gliding = false
        if hit != nil { lastHorizontal = h }
        lastPosition = nil
    }

    /// For a two-axis viewport prefer a cell aligned on both axes, even
    /// when each independent lookup chose a different row or column.
    func settledID(position: SIMD2<Double>, maximum: SIMD2<Double>) -> NodeId? {
        let epsilon = Self.settleTolerance
        if active(true) && active(false) {
            var joint: (id: NodeId, distance: Double)?
            for item in candidates {
                guard xPort.overlaps(item.x, at: position.x), yPort.overlaps(item.y, at: position.y),
                      let tx = xPort.target(item.x, align: item.spec.alignX, maximum: maximum.x,
                                            intended: position.x, mandatory: true),
                      let ty = yPort.target(item.y, align: item.spec.alignY, maximum: maximum.y,
                                            intended: position.y, mandatory: true) else { continue }
                let dx = abs(tx.offset - position.x)
                let dy = abs(ty.offset - position.y)
                if dx <= epsilon && dy <= epsilon &&
                    dx + dy + ScrollSnapInterval.tolerance < (joint?.distance ?? .infinity) {
                    joint = (item.id, dx + dy)
                }
            }
            if let joint { return joint.id }
        }
        for h in [lastHorizontal, !lastHorizontal] where active(h) {
            let offset = position[h ? 0 : 1]
            if let cached = previous(h, intended: offset, position: position, maximum: maximum, checkCross: true),
               abs(cached.offset - offset) <= epsilon { return cached.id }
            if let hit = resolve(h, intended: offset, position: position, maximum: maximum),
               abs(hit.offset - offset) <= epsilon { return hit.id }
        }
        return nil
    }
}

extension Runtime {
    internal func prepareScrollSnaps() {
        var next: [String: ScrollSnapViewport] = [:]
        for i in layoutObservers.scrollReports {
            let view = flatNodes[i]
            guard view.el.scrollSnapSpec?.type.isActive == true || view.el.scrollSnapReport != nil else { continue }
            let state = scrollSnaps[view.path].flatMap { $0.id == view.nodeId ? $0 : nil }
                ?? ScrollSnapViewport(id: view.nodeId, path: view.path)
            state.prepare(self, at: i)
            next[view.path] = state
        }
        scrollSnaps = next
    }
}
