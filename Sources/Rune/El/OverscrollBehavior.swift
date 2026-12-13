/// Behavior of a scroll viewport when input reaches the end of an axis.
public enum OverscrollBehavior: UInt8, Sendable, Hashable {
    /// Pass further wheel input to the parent. Keep the host's elastic edges.
    case auto
    /// Keep wheel input here and allow local elastic edges.
    case contain
    /// Keep wheel input here and clamp movement to this viewport's extent.
    case none

    public var stopsChaining: Bool { self != .auto }
    public var allowsRubberBand: Bool { self != .none }
}

extension El {
    var overscrollX: OverscrollBehavior { _cold?.overscrollX ?? .auto }
    var overscrollY: OverscrollBehavior { _cold?.overscrollY ?? .auto }

    /// Configure both axes of a scroll viewport.
    public consuming func overscrollBehavior(_ behavior: OverscrollBehavior) -> Self {
        setOverscrollBehavior(behavior)
        return self
    }
    public mutating func setOverscrollBehavior(_ behavior: OverscrollBehavior) {
        guard overscrollX != behavior || overscrollY != behavior else { return }
        let data = ensureCold()
        data.overscrollX = behavior
        data.overscrollY = behavior
    }

    /// Also governs vertical mouse wheel notches mapped to this horizontal strip.
    public consuming func overscrollBehaviorX(_ behavior: OverscrollBehavior) -> Self {
        setOverscrollBehaviorX(behavior)
        return self
    }
    public mutating func setOverscrollBehaviorX(_ behavior: OverscrollBehavior) {
        if overscrollX != behavior { ensureCold().overscrollX = behavior }
    }

    public consuming func overscrollBehaviorY(_ behavior: OverscrollBehavior) -> Self {
        setOverscrollBehaviorY(behavior)
        return self
    }
    public mutating func setOverscrollBehaviorY(_ behavior: OverscrollBehavior) {
        if overscrollY != behavior { ensureCold().overscrollY = behavior }
    }
}

extension Runtime {
    func allowsRubberBand(path: String, horizontal: Bool) -> Bool {
        guard let i = nodeByPath[path] else { return true }
        let el = flatNodes[i].el
        return (horizontal ? el.overscrollX : el.overscrollY).allowsRubberBand
    }
}
