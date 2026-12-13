/// Controls automatic scrolling at a viewport edge during an in-app drag.
/// Payload drags use the default settings. Ordinary pointer drags require
/// an explicit opt-in so a control can keep its existing drag interaction.
public struct DragAutoScroll: Equatable, Sendable {
    public static let defaultEdgeZone: Float = 48
    public static let defaultMaxSpeed: Float = 900
    public static let defaultMaxZoneFraction: Float = 1.0 / 3.0
    public static let disabled = Self(edgeZone: 0, maxSpeed: 0).maxZoneFraction(0)

    public private(set) var edgeZonePoints: Float
    public private(set) var maxSpeedPoints: Float
    public private(set) var minSpeedPoints: Float = 0
    public private(set) var maxZoneFractionValue: Float = Self.defaultMaxZoneFraction
    public private(set) var allowsPointerDrag = false
    public var isEnabled: Bool { edgeZonePoints > 0 && maxSpeedPoints > 0 && maxZoneFractionValue > 0 }

    public init(edgeZone: Float = Self.defaultEdgeZone, maxSpeed: Float = Self.defaultMaxSpeed) {
        edgeZonePoints = Self.clean(edgeZone)
        maxSpeedPoints = Self.clean(maxSpeed)
    }

    private static func clean(_ value: Float) -> Float { value.isFinite ? max(0, value) : 0 }

    public func edgeZone(_ points: Float) -> Self {
        var copy = self
        copy.edgeZonePoints = Self.clean(points)
        return copy
    }

    public func maxSpeed(_ pointsPerSecond: Float) -> Self {
        var copy = self
        copy.maxSpeedPoints = Self.clean(pointsPerSecond)
        copy.minSpeedPoints = min(copy.minSpeedPoints, copy.maxSpeedPoints)
        return copy
    }

    public func minSpeed(_ pointsPerSecond: Float) -> Self {
        var copy = self
        copy.minSpeedPoints = min(Self.clean(pointsPerSecond), copy.maxSpeedPoints)
        return copy
    }

    public func maxZoneFraction(_ fraction: Float) -> Self {
        var copy = self
        copy.maxZoneFractionValue = min(0.5, Self.clean(fraction))
        return copy
    }

    public func onPointerDrag(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.allowsPointerDrag = enabled
        return copy
    }

    /// Signed points per second, increasing quadratically from the inside
    /// boundary of each edge zone to the outside of the visible viewport.
    public func speed(_ pointer: Float, edgeStart: Float, edgeEnd: Float) -> Float {
        guard isEnabled, pointer.isFinite, edgeStart.isFinite, edgeEnd.isFinite else { return 0 }
        let zone = min(edgeZonePoints, (edgeEnd - edgeStart) * maxZoneFractionValue)
        guard zone > 0 else { return 0 }
        let fromStart = edgeStart + zone - pointer
        let fromEnd = pointer - (edgeEnd - zone)
        guard fromStart > 0 || fromEnd > 0 else { return 0 }
        let amount = min(1, max(fromStart, fromEnd) / zone)
        let speed = minSpeedPoints + (maxSpeedPoints - minSpeedPoints) * amount * amount
        return fromStart > 0 ? -speed : speed
    }
}

extension El {
    internal var dragAutoScroll: DragAutoScroll? { runtimeExtra("scroll.dragAutoScroll") as? DragAutoScroll }

    public mutating func setScrollDragAutoScroll(_ config: DragAutoScroll) {
        runtimeExtras["scroll.dragAutoScroll"] = config
    }

    public func scrollDragAutoScroll(_ config: DragAutoScroll) -> Self {
        var copy = self
        copy.setScrollDragAutoScroll(config)
        return copy
    }
}
