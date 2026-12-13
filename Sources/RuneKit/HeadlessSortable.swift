import Foundation
import Rune

public let sortableDragSlop: Float = 4

public extension Headless {
    enum SortablePhase: Sendable, Equatable {
        case idle
        case pressed(itemIds: [String], group: String?, index: Int, origin: Vec2)
        case pointerDragging(
            itemIds: [String], originGroup: String?, originIndex: Int,
            pointer: Vec2, origin: Vec2, target: SortableTarget, outOfBounds: Bool
        )
        case keyboardLifted(
            itemId: String, label: String, group: String?, originIndex: Int,
            currentIndex: Int, len: Int
        )
    }

    enum SortableEvent: Sendable, Equatable {
        case pointerDown(
            itemIds: [String], group: String? = nil, index: Int,
            pointer: Vec2, scrollOffset: Float = 0
        )
        case pointerMove(pointer: Vec2, items: [SortableItemBounds], scrollOffset: Float = 0)
        case pointerUp(cancelled: Bool = false)
        case autoScrollTick(
            now: Double, viewportStart: Float, viewportExtent: Float,
            maxScroll: Float, items: [SortableItemBounds]
        )
        case cancel
    }

    enum SortableEffect: Sendable, Equatable {
        case commitMove(SortableMultiMove)
        case commitDropOnto(SortableDropOnto)
        case restoreOrder(itemIds: [String], originGroup: String?, originIndex: Int)
        case announce(String)
        case focusItem(String)
        case scrollTo(Float)
    }

    /// Unstyled reordering. The caller supplies bounds in the same coordinate
    /// space as the pointer and applies effects to its own collection.
    struct SortableState: Sendable, Equatable {
        public private(set) var phase = SortablePhase.idle
        public private(set) var autoScrollConfig = AutoScrollConfig()
        public private(set) var lastAnnouncement: String?
        private var axis = SortableAxis.vertical
        private var keyboardMode = SortableKeyboardMode.standard
        private var fraction: Float = 0
        private var cancelCross: Float?
        private var scrollOffset: Float = 0
        private var lastScrollClock: Double?
        private var swallowClick = false

        public init() {}

        private func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func axis(_ axis: SortableAxis) -> Self { with { $0.axis = axis } }
        public func keyboardMode(_ mode: SortableKeyboardMode) -> Self { with { $0.keyboardMode = mode } }
        public func autoScroll(_ config: AutoScrollConfig) -> Self { with { $0.autoScrollConfig = config } }
        public func dropOntoFraction(_ fraction: Float) -> Self {
            with { $0.fraction = sortableDropFraction(fraction) }
        }

        public func cancelOutsideCross(_ maxDelta: Float) -> Self {
            with { $0.cancelCross = maxDelta.isFinite ? max(0, maxDelta) : 0 }
        }

        public var isDragging: Bool {
            if case .pointerDragging = phase { return true }
            return false
        }

        public var isKeyboardLifted: Bool {
            if case .keyboardLifted = phase { return true }
            return false
        }

        public var draggedIds: [String] {
            switch phase {
            case .pointerDragging(let ids, _, _, _, _, _, _): return ids
            case .keyboardLifted(let id, _, _, _, _, _): return [id]
            case .idle, .pressed: return []
            }
        }

        public var target: SortableTarget? {
            switch phase {
            case .pointerDragging(_, _, _, _, _, let target, false): return target
            case .keyboardLifted(_, _, let group, _, let index, _):
                return .init(group: group, index: index)
            default: return nil
            }
        }

        /// A release that ended a drag must not also activate the row.
        public mutating func takeSwallowClick() -> Bool {
            defer { swallowClick = false }
            return swallowClick
        }

        private mutating func announcement(_ message: String) -> SortableEffect {
            lastAnnouncement = message
            return .announce(message)
        }

        @discardableResult
        public mutating func cancel() -> Effects<SortableEffect> {
            lastScrollClock = nil
            defer { phase = .idle }
            switch phase {
            case .idle, .pressed: return .none
            case .pointerDragging(let ids, let group, let index, _, _, _, _):
                swallowClick = true
                return .one(.restoreOrder(itemIds: ids, originGroup: group, originIndex: index))
            case .keyboardLifted(let id, let label, let group, let from, _, let length):
                var effects: Effects<SortableEffect> = .two(
                    .restoreOrder(itemIds: [id], originGroup: group, originIndex: from),
                    .focusItem(id)
                )
                effects.push(announcement("Reorder cancelled. \(label) restored to position \(from + 1) of \(length)."))
                return effects
            }
        }

        @discardableResult
        public mutating func step(_ event: SortableEvent) -> Effects<SortableEffect> {
            switch event {
            case .cancel: return cancel()
            case .pointerDown(let ids, let group, let index, let point, let offset):
                swallowClick = false
                lastScrollClock = nil
                scrollOffset = offset
                phase = ids.isEmpty ? .idle : .pressed(itemIds: ids, group: group, index: index, origin: point)
            case .pointerMove(let point, let items, let offset):
                scrollOffset = offset
                movePointer(point, items)
            case .pointerUp(let cancelled):
                lastScrollClock = nil
                if cancelled { return cancel() }
                if isKeyboardLifted { return .none }
                defer { phase = .idle }
                guard case let .pointerDragging(ids, group, index, _, _, target, outside) = phase
                else { return .none }
                swallowClick = true
                if outside {
                    return .one(.restoreOrder(itemIds: ids, originGroup: group, originIndex: index))
                }
                if let id = target.dropOnto {
                    return .one(.commitDropOnto(.init(itemIds: ids, targetId: id, targetGroup: target.group)))
                }
                if ids.count == 1, group == target.group, index == target.index { return .none }
                return .one(.commitMove(.init(itemIds: ids, toGroup: target.group, toIndex: target.index)))
            case .autoScrollTick(let now, let start, let extent, let maximum, let items):
                guard case .pointerDragging(_, _, _, let point, _, _, false) = phase else {
                    lastScrollClock = nil
                    return .none
                }
                let previous = lastScrollClock
                lastScrollClock = now
                guard let previous, let step = computeAutoScrollAxis(
                    axis.along(point), viewportStart: start, viewportExtent: extent,
                    scrollOffset: scrollOffset, maxScroll: maximum, dt: Float(now - previous),
                    config: autoScrollConfig
                ) else { return .none }
                scrollOffset = step.nextOffset
                movePointer(point, items)
                return .one(.scrollTo(step.nextOffset))
            }
            return .none
        }

        private mutating func movePointer(_ point: Vec2, _ items: [SortableItemBounds]) {
            let ids: [String]
            let group: String?
            let index: Int
            let origin: Vec2
            var target: SortableTarget
            let beginning: Bool
            switch phase {
            case .idle, .keyboardLifted: return
            case .pressed(let pressed, let source, let from, let start):
                guard hypot(point.x - start.x, point.y - start.y) >= sortableDragSlop else { return }
                (ids, group, index, origin) = (pressed, source, from, start)
                target = .init(group: source, index: from)
                beginning = true
            case .pointerDragging(let moving, let source, let from, _, let start, let last, _):
                (ids, group, index, origin, target) = (moving, source, from, start, last)
                beginning = false
            }
            let outside = cancelCross.map { abs(axis.cross(point) - axis.cross(origin)) > $0 } ?? false
            if beginning || !outside {
                target = resolveSortableTarget(items, draggedIds: ids, pointer: point,
                                               axis: axis, dropOntoFraction: fraction) ?? target
            }
            phase = .pointerDragging(itemIds: ids, originGroup: group, originIndex: index,
                                     pointer: point, origin: origin, target: target, outOfBounds: outside)
        }

        public mutating func handleKey(
            _ event: KeyEvent, itemId: String, label: String,
            group: String? = nil, index: Int, len: Int
        ) -> (handled: Bool, effects: Effects<SortableEffect>) {
            guard keyboardMode != .disabled, index >= 0 && index < len else { return (false, .none) }
            let plain = event.mods == .none
            let previous = event.key == (axis == .vertical ? Key.arrowUp : .arrowLeft)
            let next = event.key == (axis == .vertical ? Key.arrowDown : .arrowRight)
            let activate = event.key == .enter || event.key == .text(" ") || event.key == .space

            if case let .keyboardLifted(id, name, source, from, current, count) = phase {
                if event.key == .escape { return (true, cancel()) }
                guard plain else { return (false, .none) }
                if activate {
                    phase = .idle
                    var effects: Effects<SortableEffect> = .none
                    if current != from {
                        effects.push(.commitMove(.init(itemIds: [id], toGroup: source, toIndex: current)))
                    }
                    effects.push(.focusItem(id))
                    effects.push(announcement("Dropped \(name) at position \(current + 1) of \(count)."))
                    return (true, effects)
                }
                let destination: Int
                switch event.key {
                case _ where previous: destination = max(0, current - 1)
                case _ where next: destination = min(count - 1, current + 1)
                case .home: destination = 0
                case .end: destination = count - 1
                default: return (false, .none)
                }
                guard destination != current else { return (true, .none) }
                phase = .keyboardLifted(itemId: id, label: name, group: source, originIndex: from,
                                        currentIndex: destination, len: count)
                return (true, .one(announcement("Moved \(name) to position \(destination + 1) of \(count).")))
            }

            if event.mods == Mods(alt: true), previous || next {
                let destination = previous ? max(0, index - 1) : min(len - 1, index + 1)
                guard destination != index else { return (true, .none) }
                var effects: Effects<SortableEffect> = .two(
                    .commitMove(.init(itemIds: [itemId], toGroup: group, toIndex: destination)),
                    .focusItem(itemId)
                )
                effects.push(announcement("Moved \(label) to position \(destination + 1) of \(len)."))
                return (true, effects)
            }
            if keyboardMode == .standard, plain, activate {
                phase = .keyboardLifted(itemId: itemId, label: label, group: group,
                                        originIndex: index, currentIndex: index, len: len)
                let message = "Picked up \(label), position \(index + 1) of \(len). "
                    + "Use arrow keys to move, Space or Enter to drop, Escape to cancel."
                return (true, .one(announcement(message)))
            }
            return (false, .none)
        }
    }
}

public func announceSortable(_ tx: inout Tx, _ message: String) {
    tx.announce(message, .polite)
}

public func ariaSortableList<State>(
    _ el: El<State>, label: String? = nil, orientation: Orientation? = nil
) -> El<State> {
    var list = el.role(.list)
    if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        list = list.label(label)
    }
    if let orientation { list = list.orientation(orientation) }
    return list
}

public func ariaSortableItem<State>(
    _ el: El<State>, label: String, index: Int, count: Int, grabbed: Bool
) -> El<State> {
    let item = el.role(.listItem).label(label).focusable()
        .positionInSet(index + 1, size: count).focusSelected(grabbed)
    return grabbed ? item.roleDescriptionStatic("reorderable item, grabbed") : item
}
