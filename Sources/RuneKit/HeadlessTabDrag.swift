import Foundation
import Rune

public let TAB_DRAG_SLOP: Float = 4

public extension Headless {
    enum TabDragPhase: Equatable, Sendable {
        case idle
        case pressed(index: Int, pinned: Bool, pitch: Float)
        case dragging(from: Int, to: Int, delta: Float, overLane: Bool, pinned: Bool)
    }

    enum TabDragCommit: Equatable, Sendable {
        case none
        case reorder(from: Int, to: Int)
        case cancelled(from: Int)
    }

    /// Keeps the pressed lane's original geometry throughout the gesture,
    /// even as the view reorders placeholders and moves neighboring tabs.
    struct TabDragState: Equatable, Sendable {
        private struct Lane: Equatable, Sendable {
            let pitches: [Float]
            let lo: Int
            let hi: Int
        }

        private var lane: Lane?
        public private(set) var phase: TabDragPhase = .idle
        public private(set) var hovered: String?
        public private(set) var shouldSwallowClick = false
        public var widthLock: Float?

        public init() {}

        public var isDragging: Bool { draggedIndex != nil }

        public var draggedIndex: Int? {
            if case .dragging(let from, _, _, _, _) = phase { return from }
            return nil
        }

        public var targetIndex: Int? {
            if case .dragging(_, let to, _, true, _) = phase { return to }
            return nil
        }

        public mutating func setHovered(_ id: String?) { hovered = id }

        public mutating func takeSwallowClick() -> Bool {
            defer { shouldSwallowClick = false }
            return shouldSwallowClick
        }

        public mutating func beginPress(index: Int, pinned: Bool, pitches: [Float], lo: Int, hi: Int) {
            shouldSwallowClick = false
            guard pitches.indices.contains(index), index >= lo, index < hi else {
                phase = .idle
                lane = nil
                return
            }
            phase = .pressed(index: index, pinned: pinned, pitch: max(1, pitches[index]))
            lane = Lane(pitches: pitches, lo: max(0, lo), hi: min(hi, pitches.count))
        }

        public mutating func updateDrag(along: Float, cross: Float, cancelCross: Float? = nil) {
            guard along.isFinite, cross.isFinite, let lane else { return }
            let index: Int, pinned: Bool, pitch: Float
            switch phase {
            case .idle: return
            case .pressed(let i, let pin, let p):
                guard hypot(along, cross) >= TAB_DRAG_SLOP else { return }
                (index, pinned, pitch) = (i, pin, p)
            case .dragging(let from, _, _, _, let pin):
                (index, pinned, pitch) = (from, pin, max(1, lane.pitches[from]))
            }
            let bounds = laneDeltaBounds(lane.pitches, index: index, lo: lane.lo, hi: lane.hi)
            let inCross = cancelCross.map { !$0.isFinite || abs(cross) <= max(0, $0) } ?? true
            // Crossing the neighboring divider clamps the reorder target at
            // the first unpinned tab. Allow the leading slot's width before
            // treating a drag across that pin as a tear-out.
            let lead = !pinned && lane.lo > 0 ? max(0, lane.pitches[lane.lo - 1]) : 0
            let over = inCross && isOverLane(along: along, minDelta: bounds.min - lead,
                                              maxDelta: bounds.max, margin: pitch)
            let slot = resolveReorderSlot(lane.pitches, index: index, lo: lane.lo, hi: lane.hi, along: along)
            phase = .dragging(from: index, to: slot.to, delta: slot.delta, overLane: over, pinned: pinned)
        }

        public mutating func finishDrag(cancelled: Bool) -> TabDragCommit {
            lane = nil
            defer { phase = .idle }
            guard case .dragging(let from, let to, _, let overLane, _) = phase else { return .none }
            shouldSwallowClick = true
            if cancelled || !overLane { return .cancelled(from: from) }
            return from == to ? .none : .reorder(from: from, to: to)
        }

        @discardableResult
        public mutating func cancel() -> Bool {
            if case .cancelled = finishDrag(cancelled: true) { return true }
            return false
        }

        public mutating func stepDrag(
            _ drag: Drag, index: Int, pinned: Bool, pitches: [Float], bounds: Range<Int>,
            orientation: Orientation, cancelCross: Float? = nil
        ) -> TabDragCommit {
            let (along, cross) = orientation == .horizontal
                ? (drag.delta.x, drag.delta.y) : (drag.delta.y, drag.delta.x)
            switch drag.phase {
            case .down:
                beginPress(index: index, pinned: pinned, pitches: pitches, lo: bounds.lowerBound, hi: bounds.upperBound)
                return .none
            case .move:
                updateDrag(along: along, cross: cross, cancelCross: cancelCross)
                return .none
            case .up:
                updateDrag(along: along, cross: cross, cancelCross: cancelCross)
                return finishDrag(cancelled: drag.isCancelled)
            }
        }
    }
}

public func tabPartitionForGroups(
    index: Int, count: Int, pinned: Int, isPinned: Bool, groupRanges: [Range<Int>]
) -> Range<Int> {
    guard count > 0 else { return 0..<0 }
    var normalized = groupRanges
    normalizeGroupRanges(&normalized, pinned: pinned, count: count)
    var barriers = [Bool](repeating: false, count: count + 1)
    for range in normalized {
        barriers[range.lowerBound] = true
        barriers[range.upperBound] = true
    }
    return partitionBounds(index: index, count: count, pinned: pinned, isPinned: isPinned, barriers: barriers)
}

public func tabStripDragAutoScroll(
    pointerAlong: Float, viewportStart: Float, viewportExtent: Float, scrollOffset: Float,
    maxScroll: Float, dt: Float, config: AutoScrollConfig = AutoScrollConfig()
) -> AutoScrollStep? {
    computeAutoScrollAxis(pointerAlong, viewportStart: viewportStart, viewportExtent: viewportExtent,
                          scrollOffset: scrollOffset, maxScroll: maxScroll, dt: dt, config: config)
}
