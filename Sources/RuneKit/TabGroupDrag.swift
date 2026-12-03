import Rune

// MARK: - Tab-group drag gestures (`rune_kit::shell::tab_strip::drag`, upstream e56a8096b)
//
// Upstream folds single-tab and group drags into one `Gesture` state machine
// (`Idle → Pressed → Dragging(Reorder | TearOut) → Dropping → Idle`). This port keeps the
// existing single-tab `TabDragPhase` untouched (source-compatible) and runs the group half of
// the machine beside it in `TabDragState.group`: while a group gesture is live the single-tab
// `phase` stays `.idle`, exactly as upstream's `TabDragState::phase()` reports `Idle` then.

/// Where a tab-group drag gesture stands (`TabGroupDragPhase`, `TabDragState::group_phase`).
public enum TabGroupDragPhase: Sendable, Equatable {
    case idle
    /// The primary button went down on group `id`'s header and hasn't travelled past the slop yet.
    case pressed(id: String)
    case dragging(TabGroupDragMode)
    /// A group reorder drop, while `onGroupReorder` moves the group. Back to `.idle` right after.
    case dropping(id: String, from: Range<Int>, to: Int)
}

/// Active mode of a tab-group drag gesture (`TabGroupDragMode`).
public enum TabGroupDragMode: Sendable, Equatable {
    /// Along the strip: the group (header + member tabs) follows the pointer and passed units
    /// (ungrouped tabs and other groups) step aside without splitting any group. `delta` is the
    /// clamped pointer travel along the strip, in points.
    case reorder(id: String, from: Range<Int>, to: Int, delta: Float)
    /// Pulled off the strip: the group follows the pointer freely and neighbours close the gap.
    /// `offset` is the unclamped pointer travel `[dx, dy]` in points.
    case tearOut(id: String, from: Range<Int>, offset: Vec2)
}

/// Where a group-header press landed (`drag::Grab` for a `PressTarget::Group`).
struct TabGroupGrab: Sendable, Equatable {
    var at: Vec2
    var scrolled: Float
    var pitch: Float
}

/// The live part of a group drag (`drag::GroupDragActive`).
enum TabGroupDragActive: Sendable, Equatable {
    case reorder(
        id: String,
        fromUnit: Int,
        toUnit: Int,
        from: Range<Int>,
        to: Int,
        fromGroup: Int,
        toGroup: Int,
        tabIds: [String],
        dragSpan: Float,
        delta: Float
    )
    case tearOut(
        id: String,
        fromUnit: Int,
        from: Range<Int>,
        tabIds: [String],
        dragSpan: Float,
        offset: Vec2
    )

    var id: String {
        switch self {
        case .reorder(let id, _, _, _, _, _, _, _, _, _), .tearOut(let id, _, _, _, _, _): return id
        }
    }

    var fromUnit: Int {
        switch self {
        case .reorder(_, let u, _, _, _, _, _, _, _, _), .tearOut(_, let u, _, _, _, _): return u
        }
    }

    var from: Range<Int> {
        switch self {
        case .reorder(_, _, _, let r, _, _, _, _, _, _), .tearOut(_, _, let r, _, _, _): return r
        }
    }

    var isTearOut: Bool {
        if case .tearOut = self { return true }
        return false
    }
}

/// The group half of the strip's gesture machine (`drag::Gesture` restricted to group targets).
enum TabGroupGesture: Sendable, Equatable {
    case idle
    case pressed(id: String, grab: TabGroupGrab)
    case dragging(TabGroupDragActive, grab: TabGroupGrab)
    case dropping(id: String, from: Range<Int>, to: Int)
}

/// What a group-header release did (`drag::Release::{Click, GroupReorder, GroupTearOut, None}`).
enum TabGroupRelease: Sendable, Equatable {
    case none
    /// A press that never became a drag.
    case click
    case groupReorder(TabGroupReorder)
    case groupTearOut(id: String, range: Range<Int>, tabIds: [String], offset: Vec2)
}

extension TabDragState {
    /// Where a tab-group gesture stands (`TabDragState::group_phase`).
    public var groupPhase: TabGroupDragPhase {
        switch group {
        case .idle: return .idle
        case .pressed(let id, _): return .pressed(id: id)
        case .dragging(let active, _):
            switch active {
            case .reorder(let id, _, _, let from, let to, _, _, _, _, let delta):
                return .dragging(.reorder(id: id, from: from, to: to, delta: delta))
            case .tearOut(let id, _, let from, _, _, let offset):
                return .dragging(.tearOut(id: id, from: from, offset: offset))
            }
        case .dropping(let id, let from, let to): return .dropping(id: id, from: from, to: to)
        }
    }

    /// The group lifted by a group drag (reordering or torn out), by its id
    /// (`TabDragState::dragging_group`).
    public var draggingGroup: String? {
        if case .dragging(let active, _) = group { return active.id }
        return nil
    }

    /// The id of the group currently torn out of the strip, if any (`TabDragState::torn_out_group`).
    public var tornOutGroup: String? {
        if case .dragging(let active, _) = group, active.isTearOut { return active.id }
        return nil
    }

    /// Whether a group is being dragged (reordering or torn out).
    var isGroupDragging: Bool {
        if case .dragging = group { return true }
        return false
    }

    /// Whether a group is being dragged along the strip (`reordering`, group half).
    var isGroupReordering: Bool {
        if case .dragging(.reorder, _) = group { return true }
        return false
    }

    /// Whether a group header is pressed or its group reorders: neighbours step aside on the
    /// strip's reorder spring (`reordering_or_pressed`, group half).
    var groupReorderingOrPressed: Bool {
        switch group {
        case .pressed: return true
        case .dragging(.reorder, _): return true
        default: return false
        }
    }

    /// The unit index of the group currently being dragged, if any (`dragging_group_unit`).
    var draggingGroupUnit: Int? {
        if case .dragging(let active, _) = group { return active.fromUnit }
        return nil
    }

    /// The tab range of the group currently being dragged, if any (`dragging_group_range`).
    var draggingGroupRange: Range<Int>? {
        if case .dragging(let active, _) = group { return active.from }
        return nil
    }

    /// The pointer travel of a torn-out group, if any (`torn_group_offset`).
    var tornGroupOffset: Vec2? {
        if case .dragging(.tearOut(_, _, _, _, _, let offset), _) = group { return offset }
        return nil
    }

    /// The press landed at `grab` in a group header, with the strip scrolled `scrolled` along
    /// itself (`TabDragState::press_group`).
    mutating func pressGroup(_ lane: TabGroupLane, grab: Vec2, scrolled: Float) {
        swallowNextClick = false
        pastSlop = false
        handedOff = false
        liftedRect = nil
        grabPoint = grab
        group = .pressed(id: lane.id, grab: TabGroupGrab(at: grab, scrolled: scrolled, pitch: lane.dragSpan))
    }

    /// How much further the strip has scrolled since the group press, at `scrolled` now.
    func groupScrolledSince(_ scrolled: Float) -> Float {
        switch group {
        case .pressed(_, let grab), .dragging(_, let grab): return scrolled - grab.scrolled
        default: return 0
        }
    }

    /// The pointer moved `along` and `across` the strip since a group-header press (points),
    /// `offset` in both axes. Returns whether the phase changed or the lifted group moved
    /// (`TabDragState::follow_group`).
    @discardableResult
    mutating func followGroup(_ lane: TabGroupLane, along: Float, across: Float, offset: Vec2) -> Bool {
        let torn = tornOutGroup != nil
        let grab: TabGroupGrab
        switch group {
        case .pressed(_, let g), .dragging(_, let g): grab = g
        default: return false
        }
        let over = lane.over(along)
        let detach: Bool
        if let t = lane.tear {
            detach = torn ? (abs(across) > t.reattachDistance || !over) : (abs(across) >= t.detachDistance)
        } else {
            detach = false
        }
        if detach {
            // A group already torn out keeps its lifted rect and hand-off; a fresh tear starts clean.
            if !torn {
                handedOff = false
                liftedRect = nil
            }
            group = .dragging(
                .tearOut(id: lane.id, fromUnit: lane.unitIndex, from: lane.range, tabIds: lane.tabIds, dragSpan: lane.dragSpan, offset: offset),
                grab: grab
            )
            return true
        }
        let reordering = torn || isGroupReordering
        if !reordering && (along * along + across * across).squareRoot() < Self.slop {
            return false
        }
        // A reorder keeps neither a lifted rect nor a hand-off.
        handedOff = false
        liftedRect = nil
        let (toUnit, delta, to, toGroup) = lane.resolve(along)
        group = .dragging(
            .reorder(
                id: lane.id,
                fromUnit: lane.unitIndex,
                toUnit: toUnit,
                from: lane.range,
                to: to,
                fromGroup: lane.groupIndex,
                toGroup: toGroup,
                tabIds: lane.tabIds,
                dragSpan: lane.dragSpan,
                delta: delta
            ),
            grab: grab
        )
        return true
    }

    /// The group header's button came up, `cancelled` by Escape or a lost window, `onTarget`
    /// with the pointer still over the header (`TabDragState::release` for group targets; a
    /// group click is never swallowed).
    mutating func releaseGroup(cancelled: Bool, onTarget: Bool) -> TabGroupRelease {
        let crossed = pastSlop
        defer {
            handedOff = false
            liftedRect = nil
            grabPoint = .zero
            pastSlop = false
        }
        switch group {
        case .pressed:
            group = .idle
            swallowNextClick = false
            return .click
        case .dragging(let active, _):
            switch active {
            case .reorder(let id, let fromUnit, let toUnit, let from, let to, let fromGroup, let toGroup, let tabIds, _, _)
                where !cancelled && fromUnit != toUnit:
                group = .dropping(id: id, from: from, to: to)
                swallowNextClick = onTarget && !crossed
                return .groupReorder(TabGroupReorder(id: id, from: from, to: to, fromGroup: fromGroup, toGroup: toGroup, tabIds: tabIds))
            case .tearOut(let id, _, let from, let tabIds, _, let offset) where !cancelled:
                group = .idle
                swallowNextClick = onTarget && !crossed
                return .groupTearOut(id: id, range: from, tabIds: tabIds, offset: offset)
            default:
                group = .idle
                swallowNextClick = !cancelled && onTarget && !crossed
                return .none
            }
        case .idle, .dropping:
            return .none
        }
    }

    /// The strip's `onGroupReorder` moved the dropped group: the gesture is over (`dropped`).
    mutating func groupDropped() {
        if case .dropping = group { group = .idle }
    }

    /// How far unpinned unit `unitIndex` sits from its place during a group drag, `[x, y]`
    /// (`TabDragState::unit_shift`).
    func unitShift(_ unitIndex: Int, vertical: Bool) -> Vec2 {
        func axis(_ along: Float) -> Vec2 { vertical ? Vec2(0, along) : Vec2(along, 0) }
        guard case .dragging(let active, _) = group else { return .zero }
        switch active {
        case .reorder(_, let fromUnit, let toUnit, _, _, _, _, _, let dragSpan, let delta):
            if unitIndex == fromUnit { return axis(delta) }
            if fromUnit < unitIndex && unitIndex <= toUnit { return axis(-dragSpan) }
            if toUnit <= unitIndex && unitIndex < fromUnit { return axis(dragSpan) }
            return .zero
        case .tearOut(_, let fromUnit, _, _, let dragSpan, let offset):
            if unitIndex == fromUnit { return offset }
            if unitIndex > fromUnit { return axis(-dragSpan) }
            return .zero
        }
    }

    /// How far a group header at `groupUnit` (starting at `groupStart`) sits from its place
    /// (`TabDragState::header_shift`): with its own or a passed group during a group drag, and
    /// with the tabs after a torn-out tab otherwise.
    func headerShift(groupUnit: Int, groupStart: Int, vertical: Bool, itemExtent: Float? = nil) -> Vec2 {
        if isGroupDragging { return unitShift(groupUnit, vertical: vertical) }
        return breakShift(before: groupStart, vertical: vertical, itemExtent: itemExtent)
    }

    /// `break_shift`'s group tear-out arm: a break at or past a torn-out group's end follows the
    /// units after it, which close the gap it left.
    func groupBreakShift(before: Int, vertical: Bool) -> Vec2? {
        guard case .dragging(.tearOut(_, _, let from, _, let dragSpan, _), _) = group else { return nil }
        guard before >= from.upperBound && (before > from.lowerBound || !from.isEmpty) else { return .zero }
        return vertical ? Vec2(0, -dragSpan) : Vec2(-dragSpan, 0)
    }
}
