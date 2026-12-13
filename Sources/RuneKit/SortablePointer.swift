#if !RuneKitCoreOnly || RuneKitSortable
import Foundation
import Rune

enum SortablePointerCommit {
    case none
    case move(SortableMultiMove)
    case dropOnto(SortableDropOnto)
}

struct SortableDropCandidate: Sendable, Equatable {
    let id: String
    let group: String?
}

struct SortableDragTracking: Sendable, Equatable {
    var startScroll: Float = 0
    var currentScroll: Float = 0
    var rect: SIMD4<Float>?
    var clock: Double?
    var ids: [String] = []
    var targetNoop = false
    var dropOnto: SortableDropCandidate?
}

extension SortableState {
    /// The pressed ID leads the interaction while the full selection moves in document order.
    public var draggingIds: [String] {
        guard let id = draggingId else { return [] }
        return drag.ids.isEmpty ? [id] : drag.ids
    }

    public var dropOntoTarget: String? {
        guard case .pointerDragging = phase else { return nil }
        return drag.dropOnto?.id
    }

    public var draggedRect: SIMD4<Float>? {
        guard case .pointerDragging = phase else { return nil }
        return drag.rect
    }

    /// Position relative to the source, compensating for auto-scroll during the lift.
    public var liftOffset: Float? {
        guard let delta = pointerDelta else { return nil }
        let offset = delta.y + (drag.currentScroll - drag.startScroll)
        return offset.isFinite ? offset : 0
    }

    /// Window-space origin of the drag preview. Its grab point stays beneath the pointer.
    public var ghostPosition: Vec2? {
        guard case .pointerDragging(_, _, _, _, _, let pointer, let grab, _) = phase else { return nil }
        let x = pointer.x - grab.x
        let y = pointer.y - grab.y
        return Vec2(x.isFinite ? x : 0, y.isFinite ? y : 0)
    }

    /// Vertical translation of a lifted row or one making room at the destination.
    public func itemShift(group: String?, index: Int, gap: Float) -> Float {
        guard case .pointerDragging(_, _, let fromGroup, let fromIndex, _, _, _, let target) = phase else { return 0 }
        if group == fromGroup && index == fromIndex { return liftOffset ?? 0 }
        guard drag.ids.count <= 1, let target, let height = drag.rect?.w,
              height.isFinite, height > 0 else { return 0 }
        let pitch = height + (gap.isFinite ? max(0, gap) : 0)
        if target.group == fromGroup {
            guard !target.onHeader, group == fromGroup else { return 0 }
            if fromIndex < index && index <= target.index { return -pitch }
            if target.index <= index && index < fromIndex { return pitch }
        } else if group == fromGroup && index > fromIndex {
            return -pitch
        } else if !target.onHeader && group == target.group && index >= target.index {
            return pitch
        }
        return 0
    }

    var isTargetNoop: Bool { target == nil || drag.targetNoop }

    func isDropOntoTarget(_ group: String?, _ id: String) -> Bool {
        dropOntoTarget == id && drag.dropOnto?.group == group
    }

    var ghostLockedX: Float? {
        guard case let .pointerDragging(_, _, _, _, start, _, grab, _) = phase else { return nil }
        let x = drag.rect.flatMap(sortableXBounds)?.x ?? start.x - grab.x
        return x.isFinite ? x : 0
    }

    func isOutsideCancelX(_ x: Float, bounds: @autoclosure () -> Vec2? = nil) -> Bool {
        guard let cancelXPolicy else { return false }
        let start: Vec2
        switch phase {
        case .pressed(_, _, _, _, let origin, _), .pointerDragging(_, _, _, _, let origin, _, _, _):
            start = origin
        default: return false
        }
        switch cancelXPolicy {
        case .startDelta(let delta):
            return abs(x - start.x) > delta
        case .containerBounds(let margin):
            guard let span = bounds() ?? drag.rect.flatMap(sortableXBounds) else { return false }
            guard span.x.isFinite, span.y.isFinite, span.y > span.x else { return true }
            return x < span.x - margin || x > span.y + margin
        }
    }

    @discardableResult
    mutating func stepAutoScrollClock(_ now: Double, inEdgeZone: Bool) -> Float {
        guard inEdgeZone, now.isFinite else {
            drag.clock = nil
            return 0
        }
        guard let last = drag.clock else {
            drag.clock = now
            return 0
        }
        guard now > last else { return 0 }
        drag.clock = now
        return min(Float(now - last), max(AutoScrollConfig.maxAutoScrollDT, autoScrollValue.interval.sortableSecondsF32))
    }

    mutating func observePointer(_ point: Vec2) {
        if isHeld && guardState.observe(point) {
            phase = .idle
            guardState = SortableReleaseGuard()
            drag = SortableDragTracking()
        }
    }

    mutating func beginPointerDown(
        itemId: String, itemLabel: String, group: String?, index: Int,
        point: Vec2, grabOffset: Vec2, rect: SIMD4<Float>?, scrollOffset: Float
    ) {
        guardState = SortableReleaseGuard(at: point)
        drag = SortableDragTracking(startScroll: scrollOffset, currentScroll: scrollOffset,
                                    rect: rect, ids: [itemId], targetNoop: true)
        phase = .pressed(itemId: itemId, itemLabel: itemLabel, fromGroup: group, fromIndex: index,
                         startPoint: point, grabOffset: grabOffset)
    }

    mutating func setPressedDragIds(_ ids: [String]) {
        if case .pressed(let id, _, _, _, _, _) = phase, ids.count > 1, ids.contains(id) {
            drag.ids = ids
        }
    }

    @discardableResult
    mutating func refreshPointerTarget(
        _ point: Vec2, source: some SortableDragSource,
        isRepeat: Bool = false, allowOnto: Bool = true
    ) -> Bool {
        guard point.x.isFinite, point.y.isFinite,
              case let .pointerDragging(id, label, group, index, origin, _, grab, _) = phase
        else { return false }
        if !isRepeat { guardState.dragHeard(point) }
        drag.currentScroll = source.scrollOffset
        if (drag.rect?.w ?? 0) <= 0 {
            drag.rect = source.draggedRect(group: group, index: index, id: id)
        }
        let cancelled = isOutsideCancelX(point.x, bounds: source.horizontalBounds)
        let target: SortableTarget?
        drag.dropOnto = nil
        drag.targetNoop = true
        if cancelled {
            target = nil
            drag.clock = nil
        } else {
            switch source.resolveTarget(group: group, index: index, primary: id, ids: drag.ids,
                                        pointerY: point.y, allowOnto: allowOnto) {
            case .gap(let gap, let noop):
                target = gap
                drag.targetNoop = noop
            case .onto(let targetId, let targetGroup):
                target = nil
                drag.dropOnto = SortableDropCandidate(id: targetId, group: targetGroup)
            }
        }
        phase = .pointerDragging(itemId: id, itemLabel: label, fromGroup: group, fromIndex: index,
                                 startPoint: origin, pointer: point, grabOffset: grab, target: target)
        return !cancelled
    }

    mutating func stepPointerMove(
        _ point: Vec2, dtSecs: Float, isRepeat: Bool, source: some SortableDragSource
    ) -> Effects<SortableEffect> {
        guard point.x.isFinite, point.y.isFinite else { return .none }
        if case let .pressed(id, label, group, index, origin, grab) = phase {
            guardState.dragHeard(point)
            guard hypot(point.x - origin.x, point.y - origin.y) >= Self.slop else { return .none }
            phase = .pointerDragging(itemId: id, itemLabel: label, fromGroup: group, fromIndex: index,
                                     startPoint: origin, pointer: point, grabOffset: grab, target: nil)
        }
        guard refreshPointerTarget(point, source: source, isRepeat: isRepeat),
              let viewport = source.viewportRect else { return .none }
        if !dtSecs.isFinite || dtSecs <= 0 {
            guard autoScrollValue.canScroll(point.y, viewportRect: viewport, scrollOffset: source.scrollOffset,
                                            maxScroll: source.maxScroll) else { return .none }
            return .one(.dragRepeatAfter(autoScrollValue.interval))
        }
        guard let step = autoScrollValue.stepVertical(
            point.y, viewportRect: viewport, scrollOffset: source.scrollOffset,
            maxScroll: source.maxScroll, dtSecs: dtSecs
        ) else { return .none }
        drag.currentScroll = step.nextOffset
        return .two(.scrollTo(step.nextOffset), .dragRepeatAfter(step.repeatAfter))
    }

    mutating func finishPointerUp(
        cancelled: Bool, source: some SortableDragSource
    ) -> (effects: Effects<SortableEffect>, commit: SortablePointerCommit) {
        defer {
            guardState = SortableReleaseGuard()
            drag = SortableDragTracking()
            phase = .idle
        }
        guard !cancelled,
              case let .pointerDragging(id, _, fromGroup, fromIndex, _, _, _, target) = phase
        else { return (.none, .none) }
        if let destination = drag.dropOnto {
            return (.none, .dropOnto(.init(itemIds: draggingIds, targetId: destination.id,
                                           targetGroup: destination.group)))
        }
        guard let target else { return (.none, .none) }
        if drag.ids.count > 1 {
            let destination = source.multiDestination(target, ids: drag.ids)
            guard !destination.noop else { return (.none, .none) }
            return (.none, .move(.init(itemIds: drag.ids, toGroup: target.group, toIndex: destination.index)))
        }
        let move = SortableMove(itemId: id, fromGroup: fromGroup, fromIndex: fromIndex,
                                toGroup: target.group, toIndex: target.index)
        guard !move.isNoop else { return (.none, .none) }
        return (.one(.commit(move)), .move(.init(itemIds: [id], toGroup: target.group, toIndex: target.index)))
    }
}
#endif
