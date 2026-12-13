/// Placement rule for an overlay anchored at the cursor. The default keeps
/// the complete panel visible. Non-pointer placements ignore this setting.
public enum PointerEdgePolicy: UInt8, Sendable, Equatable, Hashable, Codable {
    /// Slide the panel inward when it would extend outside the usable area.
    case clamp
    /// Reflect each overflowing axis independently. Slide inward if neither side fits.
    case flip
    /// Keep the offset at a display edge, even when the panel straddles two displays.
    case allowOverflow

    public static let `default`: Self = .clamp

    /// Layer-shell outputs can receive a cursor sample before the compositor
    /// reports an extent. In that interval only the leading edge is known.
    internal func position(_ point: Float, by offset: Float, length: Float, extent: Float?) -> Float {
        let primary = point + offset
        if self == .allowOverflow {
            return (extent.map { min(max(point, 0), $0) } ?? point) + offset
        }
        if self == .flip {
            func fits(_ value: Float) -> Bool {
                value >= 0 && (extent.map { value + length <= $0 } ?? true)
            }
            if fits(primary) { return primary }
            let reflected = point - offset - length
            if fits(reflected) { return reflected }
        }
        return min(max(primary, 0), extent.map { max($0 - length, 0) } ?? .infinity)
    }
}

extension OverlaySpec {
    public func pointerEdge(_ policy: PointerEdgePolicy) -> Self {
        var copy = self
        copy.pointerEdgePolicy = policy
        return copy
    }
}

extension ConfiguredOverlay {
    public func pointerEdge(_ policy: PointerEdgePolicy) -> Self {
        var copy = self
        copy.spec.pointerEdgePolicy = policy
        return copy
    }
}

extension OverlayGeometry {
    /// Resolve an under-pointer panel using the same desktop sample as its
    /// offset. Prefer the saved output over the panel's current monitor while
    /// pinned, even if an overflowing panel has moved most of its pixels onto
    /// a neighboring monitor. Native IDs survive display reordering.
    static func resolveLiveDisplayIndex(
        _ displays: [DisplayInfo], bounds: [PointerIntRect], anchor: DisplayInfo?,
        followPointer: Bool, pointerAnchored: Bool, windowCenter: (Int32, Int32),
        sampled: (Int32, Int32)?
    ) -> Int? {
        func containing(_ p: (Int32, Int32)) -> Int? {
            bounds.indices.first { displays.indices.contains($0) && bounds[$0].contains(p) }
        }
        if !followPointer, pointerAnchored, let anchor {
            if let id = anchor.id, let monitor = displays.firstIndex(where: { $0.matches(id) }) {
                return monitor
            }
            if anchor.id == nil, let index = displays.firstIndex(of: anchor) { return index }
            if let monitor = containing(windowCenter) { return monitor }
        }
        return sampled.flatMap(containing) ?? displays.firstIndex(where: \.primary) ?? displays.indices.first
    }

    /// A panel straddling a screen boundary can change the OS-reported
    /// monitor. Keep its anchor until the pinned display is disconnected.
    static func resolveFollowScreenID<ID: Equatable>(
        _ available: [ID], pinned: ID?, panel: ID?
    ) -> ID? {
        if let pinned, available.contains(pinned) { return pinned }
        if let panel, available.contains(panel) { return panel }
        return available.first
    }
}
