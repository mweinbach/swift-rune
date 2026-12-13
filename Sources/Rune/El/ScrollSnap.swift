/// The logical axes on which a viewport snaps. Horizontal offsets follow
/// reading order, including in a right-to-left viewport.
public enum ScrollSnapAxis: Hashable, Sendable {
    case x, y, both

    public var x: Bool { self != .y }
    public var y: Bool { self != .x }
    public func has(_ horizontal: Bool) -> Bool { horizontal ? x : y }
}

/// Mandatory snapping always chooses an eligible item. Proximity snapping
/// leaves the viewport free when the nearest alignment is too far away.
public enum ScrollSnapType: Hashable, Sendable {
    case none
    case mandatory(ScrollSnapAxis)
    case proximity(ScrollSnapAxis)

    public static let xMandatory = Self.mandatory(.x)
    public static let yMandatory = Self.mandatory(.y)
    public static let bothMandatory = Self.mandatory(.both)
    public static let xProximity = Self.proximity(.x)
    public static let yProximity = Self.proximity(.y)
    public static let bothProximity = Self.proximity(.both)

    public var isActive: Bool { self != .none }
    public var isMandatory: Bool { if case .mandatory = self { return true }; return false }
    public var isProximity: Bool { if case .proximity = self { return true }; return false }
    public var axis: ScrollSnapAxis? {
        switch self {
        case .none: nil
        case .mandatory(let axis), .proximity(let axis): axis
        }
    }
    public var snapsX: Bool { snaps(true) }
    public var snapsY: Bool { snaps(false) }
    public func snaps(_ horizontal: Bool) -> Bool { axis?.has(horizontal) ?? false }
}

public enum ScrollSnapAlign: Hashable, Sendable { case none, start, center, end }
public enum ScrollSnapStop: Hashable, Sendable { case normal, always }

internal struct ScrollSnapSpec: Equatable {
    var type: ScrollSnapType = .none
    var padding: SIMD4<Float>?
    var alignX: ScrollSnapAlign = .none
    var alignY: ScrollSnapAlign = .none
    var stop: ScrollSnapStop = .normal
    var margin: SIMD4<Float> = .zero

    func align(_ horizontal: Bool) -> ScrollSnapAlign { horizontal ? alignX : alignY }
    func effectivePadding(_ fallback: Float) -> SIMD4<Float> {
        padding ?? SIMD4(repeating: max(0, fallback))
    }
}

extension El {
    internal var scrollSnapSpec: ScrollSnapSpec? {
        runtimeExtra("scroll.snap") as? ScrollSnapSpec
    }

    internal var scrollSnapReport: ((inout State, String?) -> Bool)? {
        runtimeExtra("scroll.snapReport") as? (inout State, String?) -> Bool
    }

    private mutating func editScrollSnap(_ edit: (inout ScrollSnapSpec) -> Void) {
        var spec = scrollSnapSpec ?? ScrollSnapSpec()
        edit(&spec)
        if spec != ScrollSnapSpec() {
            runtimeExtras["scroll.snap"] = spec
        } else if scrollSnapSpec != nil {
            runtimeExtras.removeValue(forKey: "scroll.snap")
        }
    }

    public mutating func setScrollSnapType(_ type: ScrollSnapType) { editScrollSnap { $0.type = type } }
    public func scrollSnapType(_ type: ScrollSnapType) -> Self {
        var e = self
        e.setScrollSnapType(type)
        return e
    }

    public mutating func setScrollSnapAlign(_ align: ScrollSnapAlign) { setScrollSnapAlignXY(align, align) }
    public func scrollSnapAlign(_ align: ScrollSnapAlign) -> Self {
        scrollSnapAlignXY(align, align)
    }

    public mutating func setScrollSnapAlignXY(_ x: ScrollSnapAlign, _ y: ScrollSnapAlign) {
        editScrollSnap { spec in
            spec.alignX = x
            spec.alignY = y
        }
    }
    public func scrollSnapAlignXY(_ x: ScrollSnapAlign, _ y: ScrollSnapAlign) -> Self {
        var e = self
        e.setScrollSnapAlignXY(x, y)
        return e
    }

    public mutating func setScrollSnapStop(_ stop: ScrollSnapStop) { editScrollSnap { $0.stop = stop } }
    public func scrollSnapStop(_ stop: ScrollSnapStop) -> Self {
        var e = self
        e.setScrollSnapStop(stop)
        return e
    }

    /// An explicit zero overrides a viewport's legacy scroll margin.
    public mutating func setScrollPadding(_ points: Float) { setScrollPaddingSides(SIMD4(repeating: points)) }
    public func scrollPadding(_ points: Float) -> Self { scrollPaddingSides(SIMD4(repeating: points)) }

    /// Physical sides in top, right, bottom, left order.
    public mutating func setScrollPaddingSides(_ sides: SIMD4<Float>) {
        var clean = sides
        for i in 0..<4 where !clean[i].isFinite || clean[i] <= 0 { clean[i] = 0 }
        editScrollSnap { $0.padding = clean }
    }
    public func scrollPaddingSides(_ sides: SIMD4<Float>) -> Self {
        var e = self
        e.setScrollPaddingSides(sides)
        return e
    }

    public mutating func setScrollSnapMargin(_ points: Float) { setScrollSnapMarginSides(SIMD4(repeating: points)) }
    public func scrollSnapMargin(_ points: Float) -> Self { scrollSnapMarginSides(SIMD4(repeating: points)) }

    /// Signed physical margins in top, right, bottom, left order. Negative
    /// margins shrink the item area used to resolve an alignment.
    public mutating func setScrollSnapMarginSides(_ sides: SIMD4<Float>) {
        var clean = sides
        for i in 0..<4 where !clean[i].isFinite || clean[i] == 0 { clean[i] = 0 }
        editScrollSnap { $0.margin = clean }
    }
    public func scrollSnapMarginSides(_ sides: SIMD4<Float>) -> Self {
        var e = self
        e.setScrollSnapMarginSides(sides)
        return e
    }

    /// Report the key once at rest and when the resting key changes. The
    /// value is nil at an unsnapped position or on an unkeyed item.
    public func onScrollSnap(_ handler: @escaping (inout State, String?) -> Void) -> Self {
        onScrollSnapIf { state, key in
            handler(&state, key)
            return true
        }
    }

    public func onScrollSnapIf(_ report: @escaping (inout State, String?) -> Bool) -> Self {
        var e = self
        e.runtimeExtras["scroll.snapReport"] = report
        return e
    }

    public func onScrollSnapHandler(_ handler: ScrollSnapHandler) -> Self {
        onScrollSnapIf(handler.call)
    }
}
