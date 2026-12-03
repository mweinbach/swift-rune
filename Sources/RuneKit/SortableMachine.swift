import Foundation
import Rune

// Explicit state machine (`rune::machine::Effects`) driving `SortableList`
// (`rune_kit::sortable::machine`, upstream 4f64f825d):
// `idle -> pressed -> pointerDragging -> idle` for pointer drags with edge auto-scroll, and
// `idle -> keyboardLifted -> idle` (plus direct `Alt+Arrow` / assistive-action steps) with live
// screen-reader announcements.

/// How keyboard reordering behaves on focused items (`rune_kit::sortable::SortableKeyboardMode`).
public enum SortableKeyboardMode: Sendable, Equatable, Hashable {
    /// `Space`/`Enter` enters lift-move-drop mode (`ArrowUp`/`ArrowDown`/`Home`/`End` to move,
    /// `Enter`/`Space` to drop, `Escape` to cancel), `Alt+ArrowUp`/`Alt+ArrowDown` moves
    /// immediately by one slot, and assistive technology exposes `"Move up"` / `"Move down"` custom actions.
    case standard
    /// Leaves bare `Space`/`Enter` untouched for item activation; `Alt+ArrowUp`/`Alt+ArrowDown`
    /// and `"Move up"` / `"Move down"` custom actions reorder items directly.
    case altArrowsOnly
    /// Disables keyboard reordering (pointer drag only).
    case disabled

    /// `#[default]` variant.
    public static let `default`: SortableKeyboardMode = .standard
}

/// A committed reorder within one list/group or across two groups (`rune_kit::sortable::SortableMove`).
///
/// `toIndex` is the post-removal destination index in `toGroup`, matching:
/// `let item = from.remove(at: mv.fromIndex); to.insert(item, at: mv.toIndex)`
/// for both same-group and cross-group moves (including `toIndex == 0` into an empty group and
/// `toIndex == to.count` when appending via a group header).
public struct SortableMove: Sendable, Equatable, Hashable {
    public var itemId: String
    public var fromGroup: String?
    public var fromIndex: Int
    public var toGroup: String?
    public var toIndex: Int

    public init(itemId: String, fromGroup: String?, fromIndex: Int, toGroup: String?, toIndex: Int) {
        self.itemId = itemId
        self.fromGroup = fromGroup
        self.fromIndex = fromIndex
        self.toGroup = toGroup
        self.toIndex = toIndex
    }

    /// Returns `true` when source and destination are identical.
    public var isNoop: Bool {
        fromGroup == toGroup && fromIndex == toIndex
    }
}

/// Where an active pointer drag or keyboard lift will land if dropped now (`rune_kit::sortable::SortableTarget`).
public struct SortableTarget: Sendable, Equatable, Hashable {
    /// Target group id (`nil` in a flat, ungrouped list).
    public var group: String?
    /// Post-removal destination index in `group`.
    public var index: Int
    /// Visual insertion gap in the current (pre-removal) layout of `group` (`0...groupLen`).
    public var gap: Int
    /// `true` when targeting a group header (which appends to that group on drop).
    public var onHeader: Bool

    public init(group: String?, index: Int, gap: Int, onHeader: Bool) {
        self.group = group
        self.index = index
        self.gap = gap
        self.onHeader = onHeader
    }
}

/// Which element a scroll-into-view effect asks to reveal (`rune_kit::sortable::SortableReveal`).
public enum SortableReveal: Sendable, Equatable, Hashable {
    case item(String)
    case group(String)
}

/// Tracks lost pointer releases while an item is held (`pressed` or `pointerDragging`), mirroring
/// `Grip`.
struct SortableReleaseGuard: Sendable, Equatable {
    var heard: Vec2?
    var unheard: Vec2?

    init() {}

    init(at: Vec2) {
        heard = at
        unheard = nil
    }

    mutating func dragHeard(_ at: Vec2) {
        heard = at
        unheard = nil
    }

    /// Returns `true` when a second distinct pointer move went unheard by the drag handler,
    /// proving the release was lost.
    mutating func observe(_ at: Vec2) -> Bool {
        if heard == at {
            return false
        }
        if let prev = unheard, prev != at {
            return true
        }
        unheard = at
        return false
    }
}

/// Active phase of a `SortableState` machine. Each case holds only the data valid in it
/// (`rune_kit::sortable::SortablePhase`).
public enum SortablePhase: Sendable, Equatable {
    case idle
    /// The primary button went down on an item and has not yet travelled past the drag slop.
    case pressed(
        itemId: String,
        itemLabel: String,
        fromGroup: String?,
        fromIndex: Int,
        startPoint: Vec2,
        grabOffset: Vec2
    )
    /// Active pointer drag.
    case pointerDragging(
        itemId: String,
        itemLabel: String,
        fromGroup: String?,
        fromIndex: Int,
        startPoint: Vec2,
        pointer: Vec2,
        grabOffset: Vec2,
        target: SortableTarget?
    )
    /// Active keyboard lift-move-drop session.
    case keyboardLifted(
        itemId: String,
        itemLabel: String,
        fromGroup: String?,
        fromIndex: Int,
        target: SortableTarget
    )

    /// `#[default]` variant.
    public static let `default`: SortablePhase = .idle
}

/// Inputs fed into `SortableState.step(_:layout:)` (`rune_kit::sortable::SortableEvent`).
public enum SortableEvent: Sendable, Equatable {
    case pointerDown(
        itemId: String,
        itemLabel: String,
        group: String?,
        index: Int,
        point: Vec2,
        grabOffset: Vec2
    )
    /// `dtSecs`: seconds elapsed for edge auto-scroll (`0.0` skips auto-scroll, e.g. final pre-drop sync).
    /// `repeat`: `true` when triggered by `Tx.dragRepeatAfter` while the pointer is held still.
    case pointerMove(point: Vec2, dtSecs: Float, repeat: Bool)
    case pointerUp(cancelled: Bool)
    /// Pointer move observed by any item while held, for lost-release recovery.
    case observePointer(point: Vec2)
    /// Enter keyboard lift-move-drop mode for the focused item.
    case keyboardLift(itemId: String, itemLabel: String, group: String?, index: Int)
    /// Move the keyboard-lifted target slot (`ArrowUp`/`ArrowDown`/`Home`/`End`).
    case keyboardStep(KeyboardStep)
    /// Immediately move an item one step (`Alt+ArrowUp`/`Alt+ArrowDown` or assistive action).
    case keyboardDirectMove(itemId: String, itemLabel: String, group: String?, index: Int, step: KeyboardStep)
    /// Commit a keyboard-lifted reorder (`Enter`/`Space`).
    case keyboardCommit
    /// Cancel any active pointer drag or keyboard lift (`Escape`, blur, or programmatic cancel).
    case cancel
}

/// Side effects requested by `SortableState.step(_:layout:)` (`rune_kit::sortable::SortableEffect`).
public enum SortableEffect: Sendable, Equatable {
    /// Apply this move to the app's data model.
    case commit(SortableMove)
    /// Scroll the enclosing viewport instantly to vertical offset `y`.
    case scrollTo(Float)
    /// Schedule the next drag-repeat tick for smooth edge auto-scroll.
    case dragRepeatAfter(Duration)
    /// Reveal an item or group during/after keyboard reordering.
    case scrollIntoView(SortableReveal)
    /// Keep keyboard focus on the moved item (`itemId`).
    case focus(String)
    /// Live ARIA announcement text (`Tx.announce(..., .polite)`).
    case announce(String)
}

/// App-owned sortable list state (`SortableState()`), driven by an explicit state machine
/// (`rune_kit::sortable::SortableState`).
public struct SortableState: Sendable, Equatable {
    /// Points the pointer travels before a press on a sortable item becomes a drag.
    static let slop: Float = 4.0

    public private(set) var phase: SortablePhase
    var guardState: SortableReleaseGuard
    var autoScrollValue: AutoScrollConfig
    var cancelX: Float?
    var lastAnnouncement: String?

    /// Creates an idle `SortableState` with default edge auto-scroll settings.
    public init() {
        phase = .idle
        guardState = SortableReleaseGuard()
        autoScrollValue = AutoScrollConfig()
        cancelX = nil
        lastAnnouncement = nil
    }

    /// Configures edge auto-scroll during pointer drags.
    public func autoScroll(_ config: AutoScrollConfig) -> SortableState {
        var c = self
        c.autoScrollValue = config
        return c
    }

    /// Cancels a pointer drop while the pointer is farther than `maxDx` points horizontally from
    /// where the press began. Negative values clamp to `0.0`.
    public func cancelOutsideX(_ maxDx: Float) -> SortableState {
        var c = self
        c.cancelX = maxDx.isFinite ? max(maxDx, 0.0) : 0.0
        return c
    }

    /// Current auto-scroll configuration.
    public var autoScrollConfig: AutoScrollConfig {
        autoScrollValue
    }

    /// Whether a pointer drag or keyboard lift is currently active.
    public var isActive: Bool {
        switch phase {
        case .pointerDragging, .keyboardLifted: return true
        case .idle, .pressed: return false
        }
    }

    /// Whether a pointer button is currently held (`pressed` or `pointerDragging`).
    public var isHeld: Bool {
        switch phase {
        case .pressed, .pointerDragging: return true
        case .idle, .keyboardLifted: return false
        }
    }

    /// The id of the item currently being dragged or keyboard-lifted, if any.
    public var draggingId: String? {
        switch phase {
        case .pointerDragging(let itemId, _, _, _, _, _, _, _), .keyboardLifted(let itemId, _, _, _, _):
            return itemId
        case .idle, .pressed:
            return nil
        }
    }

    /// The id of the item currently lifted via keyboard mode, if any.
    public var keyboardLiftedId: String? {
        if case .keyboardLifted(let itemId, _, _, _, _) = phase { return itemId }
        return nil
    }

    /// Where the active drag or keyboard lift would land if dropped now.
    public var target: SortableTarget? {
        switch phase {
        case .pointerDragging(_, _, _, _, _, _, _, let target): return target
        case .keyboardLifted(_, _, _, _, let target): return target
        case .idle, .pressed: return nil
        }
    }

    /// Pointer travel `(dx, dy)` from the press point while pointer-dragging.
    public var pointerDelta: Vec2? {
        if case .pointerDragging(_, _, _, _, let startPoint, let pointer, _, _) = phase {
            return Vec2(pointer.x - startPoint.x, pointer.y - startPoint.y)
        }
        return nil
    }

    /// The most recent ARIA announcement text emitted by the state machine.
    public var announcement: String? {
        lastAnnouncement
    }

    /// Cancels any active pointer drag or keyboard lift.
    @discardableResult
    public mutating func cancel() -> Effects<SortableEffect> {
        step(.cancel, layout: SortableLayout())
    }

    /// Advances the state machine by one event against the current measured `layout`, returning
    /// the effects the caller should carry out.
    @discardableResult
    public mutating func step(_ event: SortableEvent, layout: SortableLayout) -> Effects<SortableEffect> {
        switch event {
        case .pointerDown(let itemId, let itemLabel, let group, let index, let point, let grabOffset):
            guardState = SortableReleaseGuard(at: point)
            phase = .pressed(
                itemId: itemId,
                itemLabel: itemLabel,
                fromGroup: group,
                fromIndex: index,
                startPoint: point,
                grabOffset: grabOffset
            )
            return .none

        case .pointerMove(let point, let dtSecs, let isRepeat):
            return stepPointerMove(point, dtSecs: dtSecs, repeat: isRepeat, layout: layout)

        case .pointerUp(let cancelled):
            return stepPointerUp(cancelled: cancelled)

        case .observePointer(let point):
            let lost = isHeld && guardState.observe(point)
            if lost {
                phase = .idle
                guardState = SortableReleaseGuard()
            }
            return .none

        case .keyboardLift(let itemId, let itemLabel, let group, let index):
            let target = SortableTarget(group: group, index: index, gap: index, onHeader: false)
            let msg = sortableFormatLiftAnnouncement(itemLabel, target, layout, fromGroup: group)
            lastAnnouncement = msg
            phase = .keyboardLifted(
                itemId: itemId,
                itemLabel: itemLabel,
                fromGroup: group,
                fromIndex: index,
                target: target
            )
            return .one(.announce(msg))

        case .keyboardStep(let step):
            return stepKeyboardMove(step, layout: layout)

        case .keyboardDirectMove(let itemId, let itemLabel, let group, let index, let step):
            return stepKeyboardDirect(itemId: itemId, itemLabel: itemLabel, group: group, index: index, step: step, layout: layout)

        case .keyboardCommit:
            return stepKeyboardCommit(layout: layout)

        case .cancel:
            return stepCancel()
        }
    }

    private mutating func stepPointerMove(
        _ point: Vec2,
        dtSecs: Float,
        repeat isRepeat: Bool,
        layout: SortableLayout
    ) -> Effects<SortableEffect> {
        if !point.x.isFinite || !point.y.isFinite {
            return .none
        }

        // Promote pressed -> pointerDragging once past slop.
        if case .pressed(let itemId, let itemLabel, let fromGroup, let fromIndex, let startPoint, let grabOffset) = phase {
            guardState.dragHeard(point)
            let dx = point.x - startPoint.x
            let dy = point.y - startPoint.y
            if (dx * dx + dy * dy).squareRoot() < Self.slop {
                return .none
            }
            let outside = cancelX.map { abs(dx) > $0 } ?? false
            let target = outside
                ? nil
                : resolvePointerTarget(layout, fromGroup: fromGroup, fromIndex: fromIndex, pointerY: point.y)
            phase = .pointerDragging(
                itemId: itemId,
                itemLabel: itemLabel,
                fromGroup: fromGroup,
                fromIndex: fromIndex,
                startPoint: startPoint,
                pointer: point,
                grabOffset: grabOffset,
                target: target
            )
        }

        guard case .pointerDragging(let itemId, let itemLabel, let fromGroup, let fromIndex, let startPoint, _, let grabOffset, _) = phase else {
            return .none
        }

        if !isRepeat {
            guardState.dragHeard(point)
        }

        let dx = point.x - startPoint.x
        let outside = cancelX.map { abs(dx) > $0 } ?? false
        let target = outside
            ? nil
            : resolvePointerTarget(layout, fromGroup: fromGroup, fromIndex: fromIndex, pointerY: point.y)
        phase = .pointerDragging(
            itemId: itemId,
            itemLabel: itemLabel,
            fromGroup: fromGroup,
            fromIndex: fromIndex,
            startPoint: startPoint,
            pointer: point,
            grabOffset: grabOffset,
            target: target
        )

        if outside || dtSecs <= 0.0 {
            return .none
        }

        guard let viewportRect = layout.viewportRect else {
            return .none
        }
        if let step = computeAutoScroll(
            autoScrollValue,
            pointerY: point.y,
            viewportRect: viewportRect,
            scrollOffset: layout.scrollOffset,
            maxScroll: layout.maxScroll,
            dtSecs: dtSecs
        ) {
            return .two(.scrollTo(step.nextOffset), .dragRepeatAfter(step.repeatAfter))
        }

        return .none
    }

    private mutating func stepPointerUp(cancelled: Bool) -> Effects<SortableEffect> {
        guardState = SortableReleaseGuard()
        let prev = phase
        phase = .idle
        if case .pointerDragging(let itemId, _, let fromGroup, let fromIndex, _, _, _, let target?) = prev, !cancelled {
            let mv = SortableMove(
                itemId: itemId,
                fromGroup: fromGroup,
                fromIndex: fromIndex,
                toGroup: target.group,
                toIndex: target.index
            )
            return mv.isNoop ? .none : .one(.commit(mv))
        }
        return .none
    }

    private mutating func stepKeyboardMove(_ step: KeyboardStep, layout: SortableLayout) -> Effects<SortableEffect> {
        guard case .keyboardLifted(let itemId, let itemLabel, let fromGroup, let fromIndex, let target) = phase else {
            return .none
        }

        guard let next = stepKeyboardTarget(layout, fromGroup: fromGroup, fromIndex: fromIndex, current: target, step: step) else {
            return .none
        }
        if next == target {
            return .none
        }
        phase = .keyboardLifted(itemId: itemId, itemLabel: itemLabel, fromGroup: fromGroup, fromIndex: fromIndex, target: next)

        let msg = sortableFormatMovePreviewAnnouncement(itemLabel, next, layout, fromGroup: fromGroup)
        lastAnnouncement = msg
        var effects = Effects<SortableEffect>.one(.announce(msg))
        if let reveal = sortableRevealForTarget(next, layout) {
            effects.push(.scrollIntoView(reveal))
        }
        return effects
    }

    private mutating func stepKeyboardDirect(
        itemId: String,
        itemLabel: String,
        group: String?,
        index: Int,
        step: KeyboardStep,
        layout: SortableLayout
    ) -> Effects<SortableEffect> {
        let current = SortableTarget(group: group, index: index, gap: index, onHeader: false)
        guard let next = stepKeyboardTarget(layout, fromGroup: group, fromIndex: index, current: current, step: step) else {
            return .none
        }
        let mv = SortableMove(itemId: itemId, fromGroup: group, fromIndex: index, toGroup: next.group, toIndex: next.index)
        if mv.isNoop {
            return .none
        }
        phase = .idle
        let msg = sortableFormatDirectMoveAnnouncement(itemLabel, next, layout, fromGroup: group)
        lastAnnouncement = msg
        var effects = Effects<SortableEffect>.one(.commit(mv))
        effects.push(.focus(itemId))
        effects.push(.scrollIntoView(.item(itemId)))
        effects.push(.announce(msg))
        return effects
    }

    private mutating func stepKeyboardCommit(layout: SortableLayout) -> Effects<SortableEffect> {
        let prev = phase
        phase = .idle
        guard case .keyboardLifted(let itemId, let itemLabel, let fromGroup, let fromIndex, let target) = prev else {
            return .none
        }

        let mv = SortableMove(
            itemId: itemId,
            fromGroup: fromGroup,
            fromIndex: fromIndex,
            toGroup: target.group,
            toIndex: target.index
        )
        if mv.isNoop {
            let msg = sortableFormatKeptAnnouncement(itemLabel, target, layout, fromGroup: fromGroup)
            lastAnnouncement = msg
            return .one(.announce(msg))
        }

        let msg = sortableFormatDropAnnouncement(itemLabel, target, layout, fromGroup: fromGroup)
        lastAnnouncement = msg
        var effects = Effects<SortableEffect>.one(.commit(mv))
        effects.push(.focus(itemId))
        effects.push(.scrollIntoView(.item(itemId)))
        effects.push(.announce(msg))
        return effects
    }

    private mutating func stepCancel() -> Effects<SortableEffect> {
        guardState = SortableReleaseGuard()
        let prev = phase
        phase = .idle
        switch prev {
        case .keyboardLifted(_, let itemLabel, _, _, _):
            let msg = "Reorder cancelled. \(itemLabel) returned to original position."
            lastAnnouncement = msg
            return .one(.announce(msg))
        case .pressed, .pointerDragging, .idle:
            return .none
        }
    }
}

private func sortableRevealForTarget(_ target: SortableTarget, _ layout: SortableLayout) -> SortableReveal? {
    guard let g = layout.group(target.group) else { return nil }
    if !g.collapsed && !g.items.isEmpty {
        let idx = min(target.gap, g.items.count - 1)
        return .item(g.items[idx].id)
    }
    return g.id.map { .group($0) }
}

private func sortableTargetSetSize(_ target: SortableTarget, _ layout: SortableLayout, fromGroup: String?) -> Int {
    guard let g = layout.group(target.group) else {
        return target.index + 1
    }
    if target.group == fromGroup {
        return max(g.items.count, 1)
    } else {
        return g.items.count + 1
    }
}

private func sortableGroupName(_ target: SortableTarget, _ layout: SortableLayout) -> String? {
    guard let gid = target.group else { return nil }
    if let g = layout.group(gid) {
        return g.label.isEmpty ? gid : g.label
    }
    return gid
}

private func sortableFormatLiftAnnouncement(
    _ label: String,
    _ target: SortableTarget,
    _ layout: SortableLayout,
    fromGroup: String?
) -> String {
    let pos = target.index + 1
    let total = sortableTargetSetSize(target, layout, fromGroup: fromGroup)
    if let g = sortableGroupName(target, layout) {
        return "Picked up \(label) in \(g), position \(pos) of \(total). Use Up and Down arrows to move, Enter or Space to drop, Escape to cancel."
    }
    return "Picked up \(label), position \(pos) of \(total). Use Up and Down arrows to move, Enter or Space to drop, Escape to cancel."
}

private func sortableFormatMovePreviewAnnouncement(
    _ label: String,
    _ target: SortableTarget,
    _ layout: SortableLayout,
    fromGroup: String?
) -> String {
    let pos = target.index + 1
    let total = sortableTargetSetSize(target, layout, fromGroup: fromGroup)
    if let g = sortableGroupName(target, layout) {
        return "\(label), \(g), position \(pos) of \(total)"
    }
    return "\(label), position \(pos) of \(total)"
}

private func sortableFormatDropAnnouncement(
    _ label: String,
    _ target: SortableTarget,
    _ layout: SortableLayout,
    fromGroup: String?
) -> String {
    let pos = target.index + 1
    let total = sortableTargetSetSize(target, layout, fromGroup: fromGroup)
    if let g = sortableGroupName(target, layout) {
        return "Dropped \(label) in \(g), position \(pos) of \(total)"
    }
    return "Dropped \(label) at position \(pos) of \(total)"
}

private func sortableFormatKeptAnnouncement(
    _ label: String,
    _ target: SortableTarget,
    _ layout: SortableLayout,
    fromGroup: String?
) -> String {
    let pos = target.index + 1
    let total = sortableTargetSetSize(target, layout, fromGroup: fromGroup)
    if let g = sortableGroupName(target, layout) {
        return "\(label) kept in \(g), position \(pos) of \(total)"
    }
    return "\(label) kept at position \(pos) of \(total)"
}

private func sortableFormatDirectMoveAnnouncement(
    _ label: String,
    _ target: SortableTarget,
    _ layout: SortableLayout,
    fromGroup: String?
) -> String {
    let pos = target.index + 1
    let total = sortableTargetSetSize(target, layout, fromGroup: fromGroup)
    if let g = sortableGroupName(target, layout) {
        return "Moved \(label) to \(g), position \(pos) of \(total)"
    }
    return "Moved \(label) to position \(pos) of \(total)"
}
