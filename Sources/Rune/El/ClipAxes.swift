import RuneMotion

/// A single-axis clip leaves the enclosing clip intact on the other axis.
/// The clipped region can therefore have zero height (X) or zero width (Y).
public enum ClipAxes: Sendable, Hashable {
    case both, x, y

    func constrained(_ own: MotionRect, within parent: MotionRect? = nil) -> MotionRect {
        // Keep an unconstrained axis finite for turned bounds and SIMD conversion.
        let limit: Float = 1e15
        switch self {
        case .both: return own
        case .x: return MotionRect(left: own.left, top: parent?.top ?? -limit, right: own.right, bottom: parent?.bottom ?? limit)
        case .y: return MotionRect(left: parent?.left ?? -limit, top: own.top, right: parent?.right ?? limit, bottom: own.bottom)
        }
    }

    func intersect(_ parent: MotionRect?, _ own: MotionRect) -> MotionRect {
        let scoped = constrained(own, within: parent)
        if let parent { return intersectRects(parent, scoped) }
        return scoped
    }

    func edges(_ own: SIMD4<Float>, within parent: SIMD4<Float>) -> SIMD4<Float> {
        switch self {
        case .both: return own
        case .x: return SIMD4(own.x, parent.y, own.z, parent.w)
        case .y: return SIMD4(parent.x, own.y, parent.z, own.w)
        }
    }
}

extension El {
    /// The axes requested by the caller, before viewport constraints.
    public var clipAxes: ClipAxes { _cold?.clipAxes ?? .both }

    /// A viewport and an exiting row collapsing to zero both keep their
    /// rectangular bounds, even with a single-axis fade on their contents.
    var childClipAxes: ClipAxes {
        let axes = clipAxes
        if axes == .both { return .both }
        return layout.scrollAxes.isEmpty && !isCollapsingExit ? axes : .both
    }

    static func fadeDistance(_ distance: Float, linear: Bool = false) -> Float {
        guard distance > 0 else { return 0 }
        let value = min(65504, distance)
        return linear ? -value : value
    }

    private func clipping(_ axes: ClipAxes, left: Float = 0, right: Float = 0, linear: Bool = false) -> Self {
        var copy = self
        copy.applyParityClip { target in
            target.ensureCold().clipAxes = axes
            target.clipFade = SIMD4(Self.fadeDistance(left, linear: linear), 0, Self.fadeDistance(right, linear: linear), 0)
        }
        return copy
    }

    public func clipX() -> Self { clipping(.x) }
    public func clipY() -> Self { clipping(.y) }
    public func clipFadeX(_ width: Float) -> Self { clipping(.x, left: width, right: width) }
    public func clipFadeXEdges(_ left: Float, _ right: Float) -> Self { clipping(.x, left: left, right: right) }
    public func clipFadeXLinear(_ left: Float, _ right: Float) -> Self { clipping(.x, left: left, right: right, linear: true) }
}

extension El {
    public var clipFadeOnlyWhileMoving: Bool { _cold?.clipFadeOnlyWhileMoving ?? false }

    /// At rest, retain the hard clipping boundary and hide its fade ramps.
    /// Only descendant offset and presence motion can reveal the ramps.
    public func clipFadeWhileMoving(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.applyParityClip { $0.ensureCold().clipFadeOnlyWhileMoving = enabled }
        return copy
    }
}

extension Runtime {
    func clipFadeActive(_ owner: NodeId) -> Bool {
        guard let i = nodeIndexById[owner] else { return false }
        guard flatNodes[i].el.clipFadeOnlyWhileMoving else { return true }
        let store = scene.store
        guard store.activeLen > 0 else { return false }
        // Mounted nodes occupy a contiguous pre-order span, including memoized rows.
        for j in (i + 1)..<flatNodes.count {
            guard let parent = flatNodes[j].parentIndex, parent >= i else { break }
            let id = flatNodes[j].nodeId
            if store.isAnimating(id, Props.OFFSET) || store.isAnimating(id, Props.PRESENCE) { return true }
        }
        return false
    }
}
