import Foundation

extension Scene {
    /// Holds children whose x trails the parent's width (right-aligned icons/controls) against
    /// the parent's trailing edge while its width animates.
    public mutating func setRideTrailing(_ id: NodeId, _ on: Bool) {
        guard let i = slot(id) else { return }
        if nodes[i].rideTrailing != on {
            nodes[i].rideTrailing = on
            markDirty(i)
        }
    }

    /// When a parent's width changes by `dw`, shifts any `rideTrailing` child's `frame` track
    /// horizontally by `dw` so the child doesn't start a separate horizontal slide.
    internal mutating func rebaseTrailing(_ parentIdx: Int, dw: Float) {
        if dw == 0 { return }
        var c = nodes[parentIdx].firstChild
        while c != Self.noneIdx {
            let ci = Int(c)
            if nodes[ci].rideTrailing {
                nodes[ci].frame = nodes[ci].frame.translated(Vec2(dw, 0))
                if var path = screenPath(ci) {
                    path.endLocal = path.endLocal.translated(Vec2(dw, 0))
                    setScreenPath(ci, path)
                }
                if let tid = hotTracks[nodes[ci].hotSlot][Int(Props.FRAME.id.rawValue)] {
                    store.translateTrack(tid, delta: MotionLanes(dw, 0, dw, 0), count: 4)
                }
                markDirty(ci)
            }
            c = nodes[ci].nextSibling
        }
    }

    /// While its parent's height animates, `id` keeps its place against the parent's anchored
    /// vertical edge (`factor`: `0.0` = top, `0.5` = centre, `1.0` = bottom). Its frame is still
    /// given in parent space; when the parent's height changes, a child that kept its distance
    /// from that edge doesn't move at all, and one that moved relative to it travels only that
    /// difference, on its own curve. Exiting children hold their distance too.
    public mutating func setRideVertical(_ id: NodeId, _ factor: Float) {
        let clamped: Float = factor.isFinite ? factor.clamped(to: 0.0...1.0) : 0.0
        guard let i = slot(id) else { return }
        if nodeRideVertical(i) != clamped {
            setNodeRideVertical(i, clamped)
            markDirty(i)
        }
    }

    /// Vertical edge ride factor set on `id` (`0.0` when unset or absent).
    public func rideVertical(_ id: NodeId) -> Float {
        slot(id).map { nodeRideVertical($0) } ?? 0.0
    }

    /// Shifts a root node's stored frame and any active frame track vertically by `dy` (without
    /// rebasing children) and shifts any in-flight screen paths' root-space starts by the same
    /// `dy`, so a sudden change in the renderer's root viewport offset leaves drawn positions and
    /// velocities continuous.
    public mutating func translateRootY(_ id: NodeId, _ dy: Float) {
        guard dy != 0.0 && dy.isFinite else { return }
        if let i = slot(id) {
            nodes[i].frame = nodes[i].frame.translated(Vec2(0, dy))
            if var path = screenPath(i) {
                path.endLocal = path.endLocal.translated(Vec2(0, dy))
                setScreenPath(i, path)
            }
            if let tid = hotTracks[nodes[i].hotSlot][Int(Props.FRAME.id.rawValue)] {
                store.translateTrack(tid, delta: MotionLanes(0, dy, 0, dy), count: 4)
            }
            markDirty(i)
        }
        for k in 0..<travelling.count {
            let si = Int(travelling[k])
            if var path = screenPath(si) {
                path.start = path.start.translated(Vec2(0, dy))
                setScreenPath(si, path)
                markDirty(si)
            }
        }
    }

    /// Node `parentIdx`'s height target changed by `dh`. Its children that ride a vertical edge
    /// are drawn `(drawn height - target height) * rideVertical` below the top origin, so the
    /// change would move them; their local y (target, value and anything scheduled) moves by
    /// `dh * rideVertical` to cancel it.
    internal mutating func rebaseVertical(_ parentIdx: Int, dh: Float) {
        if dh == 0 { return }
        var c = nodes[parentIdx].firstChild
        while c != Self.noneIdx {
            let ci = Int(c)
            let factor = nodeRideVertical(ci)
            if factor != 0.0 {
                let dy = dh * factor
                nodes[ci].frame = nodes[ci].frame.translated(Vec2(0, dy))
                if var path = screenPath(ci) {
                    path.endLocal = path.endLocal.translated(Vec2(0, dy))
                    setScreenPath(ci, path)
                }
                if let tid = hotTracks[nodes[ci].hotSlot][Int(Props.FRAME.id.rawValue)] {
                    store.translateTrack(tid, delta: MotionLanes(0, dy, 0, dy), count: 4)
                }
                markDirty(ci)
            }
            c = nodes[ci].nextSibling
        }
    }

    /// Additional X offset (and its time derivative) added to a trailing-riding node from its parent's width delta.
    internal func trailDual(_ i: Int) -> (x: Float, v: Float) {
        guard nodes[i].rideTrailing else { return (0, 0) }
        let p = nodes[i].parent
        guard p != Self.noneIdx else { return (0, 0) }
        let pi = Int(p)
        let w = worldDual(pi)
        let dw = w.2.sub(w.0).sub(.c(nodes[pi].frame.width))
        return (dw.x, dw.v)
    }

    /// How far below its parent's top origin node `i` rides now, with its velocity: the parent's
    /// drawn height less its target height, scaled by `rideVertical`.
    internal func trailYDual(_ i: Int) -> SceneDual {
        let n = nodes[i]
        guard nodeRideVertical(i) != 0.0, n.parent != Self.noneIdx else { return .c(0) }
        let pi = Int(n.parent)
        let w = worldDual(pi)
        return w.3.sub(w.1).sub(.c(nodes[pi].frame.height)).mul(.c(nodeRideVertical(i)))
    }
}
