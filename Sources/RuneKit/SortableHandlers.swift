#if !RuneKitCoreOnly || RuneKitSortable
import Foundation
import Rune

// Pointer-drag, keyboard, focus, and assistive custom-action wiring for `SortableList`
// (`rune_kit::sortable::handlers`, upstream 4f64f825d).

/// Routes a handler's `inout State` to the app's `SortableState` (`handlers::StateAccess`).
typealias SortableStateAccess<S> = (inout S, (inout SortableState) -> Void) -> Void
/// Applies a committed move to the app's model (`handlers::MoveHandler`).
typealias SortableMoveHandler<S> = (inout S, SortableMove, inout Tx) -> Void

/// Runs `body` against the `SortableState` reached through `access`, returning its result.
func sortableWithState<S, R>(
    _ s: inout S,
    _ access: SortableStateAccess<S>,
    _ body: (inout SortableState) -> R
) -> R {
    var result: R?
    withoutActuallyEscaping(body) { escapable in
        access(&s) { st in result = escapable(&st) }
    }
    guard let result else {
        preconditionFailure("SortableList state access must invoke its mutation closure")
    }
    return result
}

struct SortableDragTurn {
    var effects: Effects<SortableEffect> = .none
    var commit: SortablePointerCommit = .none
    var started = false
    var changed = true
    var animate = false
}

/// Shared by ordinary measured items and virtual rows. Callbacks run after
/// state access ends, so an application can update its collection in a move.
struct SortableDragHandlers<S> {
    let listKey: String
    let access: SortableStateAccess<S>
    let measure: SortableMeasure
    let scrollKey: String?
    let presentation: SortableDragPresentation
    let keyboardMode: SortableKeyboardMode
    let onMove: SortableMoveHandler<S>?
    let onMoveMulti: ((inout S, SortableMultiMove, inout Tx) -> Void)?
    let onDropOnto: ((inout S, SortableDropOnto, inout Tx) -> Void)?
    let canDropOnto: ((S, [String], String) -> Bool)?
    let onDragStart: ((inout S, inout Tx) -> Void)?
    let labels: SortableLabels?

    func emitMove(_ model: inout S, _ move: SortableMove, _ tx: inout Tx) {
        if let onMoveMulti {
            onMoveMulti(&model, .init(itemIds: [move.itemId], toGroup: move.toGroup, toIndex: move.toIndex), &tx)
        } else {
            onMove?(&model, move, &tx)
        }
    }

    private func validateCandidate(_ model: inout S, point: Vec2, source: some SortableDragSource) {
        guard let canDropOnto else { return }
        let (candidate, ids) = sortableWithState(&model, access) { state in
            (state.dropOntoTarget, state.draggingIds)
        }
        if let candidate, !canDropOnto(model, ids, candidate) {
            sortableWithState(&model, access) { state in
                _ = state.refreshPointerTarget(point, source: source, isRepeat: true, allowOnto: false)
            }
        }
    }

    func stepMove(
        _ model: inout S, point: Vec2, tx: inout Tx, source: some SortableDragSource
    ) -> SortableDragTurn {
        let horizontal = measure.scrollXBounds()
        let before = sortableWithState(&model, access) { state in state }
        let config = before.autoScrollConfig
        let outside = before.isOutsideCancelX(point.x, bounds: source.horizontalBounds)
        let verticalEdge = source.viewportRect.map {
            config.canScroll(point.y, viewportRect: $0, scrollOffset: source.scrollOffset, maxScroll: source.maxScroll)
        } ?? false
        let horizontalEdge = source.viewportRect.map {
            config.canScrollAxis(point.x, viewportStart: $0.x, viewportExtent: $0.z,
                                 scrollOffset: horizontal.offset, maxScroll: horizontal.maximum)
        } ?? false
        let edge = !outside && (verticalEdge || horizontalEdge)
        let effects = sortableWithState(&model, access) { state in
            let dt = state.stepAutoScrollClock(tx.clock, inEdgeZone: before.isActive && edge)
            let result = state.stepPointerMove(point, dtSecs: dt, isRepeat: tx.dragRepeat(), source: source)
            if !before.isActive && state.isActive && edge {
                state.stepAutoScrollClock(tx.clock, inEdgeZone: true)
            }
            if state.isActive, !outside, horizontalEdge, let scrollKey, let rect = source.viewportRect {
                if dt == 0 {
                    tx.dragRepeatAfter(config.interval)
                } else if let step = config.stepAxis(point.x, viewportStart: rect.x, viewportExtent: rect.z,
                                                     scrollOffset: horizontal.offset, maxScroll: horizontal.maximum,
                                                     dtSecs: dt) {
                    measure.setScrollX(step.nextOffset)
                    tx.scrollToX(scrollKey, step.nextOffset)
                    tx.dragRepeatAfter(step.repeatAfter)
                }
            }
            return result
        }
        validateCandidate(&model, point: point, source: source)
        let after = sortableWithState(&model, access) { state in state }
        let started: Bool
        if case .pressed = before.phase, case .pointerDragging = after.phase {
            started = true
        } else {
            started = false
        }
        let lift = presentation == .lift
        let changed = lift ? before.isActive || after.isActive
            : before.isActive != after.isActive || before.target != after.target
                || before.dropOntoTarget != after.dropOntoTarget
        return SortableDragTurn(effects: effects, started: started, changed: changed, animate: lift && after.isActive)
    }

    /// Re-evaluate the current target after an independently driven scroll,
    /// without counting it as another pointer sample or advancing auto-scroll.
    func resyncOnScroll(
        _ model: inout S, tx: inout Tx, source: some SortableDragSource, virtual: Bool = false
    ) {
        let before = sortableWithState(&model, access) { $0 }
        guard case .pointerDragging(_, _, _, _, _, let point, _, _) = before.phase else {
            measure.setPointerDragging(false)
            tx.liveOnly()
            return
        }
        sortableWithState(&model, access) { state in
            _ = state.refreshPointerTarget(point, source: source, isRepeat: true)
        }
        validateCandidate(&model, point: point, source: source)
        let after = sortableWithState(&model, access) { $0 }
        let lift = presentation == .lift
        let changed = before.target != after.target || before.isTargetNoop != after.isTargetNoop
            || before.dropOntoTarget != after.dropOntoTarget || before.draggedRect != after.draggedRect
            || (lift && abs(before.drag.currentScroll - after.drag.currentScroll) > 0.001)
        if presentation != .indicator && (!lift || virtual) {
            measure.updateGhostOffset(after.ghostPosition, lockedX: after.ghostLockedX)
        }
        if !changed { tx.liveOnly() }
        else if lift { tx.animated() }
    }

    func refreshBeforeUp(
        _ model: inout S, cancelled: Bool, point: Vec2, source: some SortableDragSource
    ) {
        guard !cancelled else { return }
        let active = sortableWithState(&model, access) { state in
            guard state.isActive else { return false }
            state.refreshPointerTarget(point, source: source)
            return true
        }
        if active { validateCandidate(&model, point: point, source: source) }
    }

    func apply(
        _ model: inout S, _ effects: Effects<SortableEffect>, _ tx: inout Tx, whenShown: Bool = false,
        focus: (id: String, key: String)? = nil
    ) {
        for effect in effects {
            switch effect {
            case .commit(let move):
                emitMove(&model, move, &tx)
            case .scrollTo(let y):
                if let scrollKey {
                    measure.setScrollY(y)
                    tx.scrollToY(scrollKey, y)
                }
            case .dragRepeatAfter(let delay):
                tx.dragRepeatAfter(delay)
            case .scrollIntoView(let reveal):
                switch reveal {
                case .item(let id): tx.scrollIntoView(itemKey(listKey, id))
                case .group(let id): tx.scrollIntoView(groupKey(listKey, id))
                }
            case .focus(let id):
                let key = itemKey(listKey, id)
                if let focus, focus.id == id {
                    if whenShown { tx.focusWhenShownIn(key, focus.key, ring: true) }
                    else { tx.focusIn(key, focus.key, ring: true) }
                } else if whenShown { tx.focusWhenShown(key, ring: true) }
                else { tx.focus(key, ring: true) }
            case .announce(let text): tx.announce(text, .polite)
            }
        }
    }

    func finish(_ model: inout S, _ turn: SortableDragTurn, _ tx: inout Tx, virtual: Bool = false) {
        if turn.animate { tx.animated() }
        else if !turn.changed { tx.liveOnly() }
        if turn.started { onDragStart?(&model, &tx) }
        switch turn.commit {
        case .dropOnto(let target): onDropOnto?(&model, target, &tx)
        case .move(let move):
            if let onMoveMulti { onMoveMulti(&model, move, &tx) }
            else { apply(&model, turn.effects, &tx, whenShown: virtual) }
        case .none: apply(&model, turn.effects, &tx, whenShown: virtual)
        }
        let update: Bool
        switch presentation {
        case .ghost: update = true
        case .lift: update = virtual
        case .indicator: update = false
        }
        let after = sortableWithState(&model, access) { $0 }
        measure.setPointerDragging(after.ghostPosition != nil)
        if update { measure.updateGhostOffset(after.ghostPosition, lockedX: after.ghostLockedX) }
    }

    func guardRelease(_ model: inout S, _ pointer: PointerPress, _ tx: inout Tx) -> Bool {
        let lost = sortableWithState(&model, access) { state in
            let held = state.isHeld
            state.observePointer(pointer.window)
            return held && !state.isHeld
        }
        if lost {
            measure.setPointerDragging(false)
            tx.animated()
        }
        else { tx.liveOnly() }
        return lost
    }
}

enum SortableLiftedKey {
    case step(KeyboardStep)
    case pageUp, pageDown, commit, cancel

    init?(_ event: KeyEvent, repeated: Bool) {
        let plain = !event.mods.cmd && !event.mods.ctrl
        switch event.key {
        case .arrowUp where plain: self = .step(.up)
        case .arrowDown where plain: self = .step(.down)
        case .pageUp where plain: self = .pageUp
        case .pageDown where plain: self = .pageDown
        case .home: self = .step(.start)
        case .end: self = .step(.end)
        case .escape: self = .cancel
        default:
            guard !repeated, event.key == .enter || event.key == .space || event.key == .text(" ") else { return nil }
            self = .commit
        }
    }
}

func sortableAltArrow(_ event: KeyEvent) -> KeyboardStep? {
    guard event.mods.alt, !event.mods.cmd, !event.mods.ctrl else { return nil }
    switch event.key {
    case .arrowUp: return .up
    case .arrowDown: return .down
    default: return nil
    }
}

func sortableLiftTrigger(_ event: KeyEvent, mode: SortableKeyboardMode, repeated: Bool) -> Bool {
    mode == .standard && !repeated && !event.mods.alt && !event.mods.cmd &&
        !event.mods.ctrl && !event.mods.shift &&
        (event.key == .enter || event.key == .text(" ") || event.key == .space)
}

func sortableGrabOffset(_ drag: Drag, rect: SIMD4<Float>?, fromHandle: Bool) -> Vec2 {
    guard fromHandle, let rect, sortableUsableRect(rect) else { return drag.startLocal }
    return Vec2(drag.window.x - rect.x, drag.window.y - rect.y)
}

func sortableWireItemHandlers<S>(
    _ base: El<S>, context: SortableDragHandlers<S>, group: String?, index: Int,
    id: String, label: String, selected: [String]?, draggable: Bool,
    held: Bool, keyboardLifted: Bool, layout: SortableLayout, focusKey: String? = nil
) -> El<S> {
    var slot = base
    if held {
        slot = slot.onPointerMoveLocal { (model: inout S, point: PointerPress, tx: inout Tx) in
            _ = context.guardRelease(&model, point, &tx)
        }
    }
    if context.keyboardMode != .disabled {
        if draggable || focusKey == nil { slot = slot.focusable() }
        if keyboardLifted {
            slot = slot.chainOnFocusChange { model, focused, tx in
                guard !focused else { return }
                let effects = sortableWithState(&model, context.access) { state -> Effects<SortableEffect> in
                    guard state.keyboardLiftedId == id else { return .none }
                    return state.step(.cancel, layout: context.measure.snapshot(), labels: context.labels)
                }
                context.apply(&model, effects, &tx)
            }
        }
    }
    guard draggable else { return slot }
    slot = slot.claimsDragAxis(false).dragThreshold(sortableDragSlop)
        .onDrag { (model: inout S, drag: Drag, tx: inout Tx) in
            let source = context.measure.dragSnapshot()
            let turn: SortableDragTurn
            switch drag.phase {
            case .down:
                context.measure.setPointerDragging(false)
                let rect = source.draggedRect(group: group, index: index, id: id)
                let grab = sortableGrabOffset(drag, rect: rect, fromHandle: focusKey != nil)
                turn = sortableWithState(&model, context.access) { state in
                    let held = state.isHeld
                    state.beginPointerDown(itemId: id, itemLabel: label, group: group, index: index,
                                           point: drag.window, grabOffset: grab,
                                           rect: rect, scrollOffset: source.scrollOffset)
                    if let selected { state.setPressedDragIds(selected) }
                    return SortableDragTurn(changed: !held)
                }
            case .move:
                turn = context.stepMove(&model, point: drag.window, tx: &tx, source: source)
            case .up:
                context.refreshBeforeUp(&model, cancelled: drag.cancelled(), point: drag.window, source: source)
                let result = sortableWithState(&model, context.access) {
                    $0.finishPointerUp(cancelled: drag.cancelled(), source: source)
                }
                turn = SortableDragTurn(effects: result.effects, commit: result.commit)
            }
            context.finish(&model, turn, &tx)
        }
    guard context.keyboardMode != .disabled else { return slot }

    func direct(_ step: KeyboardStep) -> SortableEvent {
        .keyboardDirectMove(itemId: id, itemLabel: label, group: group, index: index, step: step)
    }
    slot = slot.onKey { model, key, tx in
        let event: SortableEvent
        if sortableWithState(&model, context.access, { $0.keyboardLiftedId == id }) {
            switch SortableLiftedKey(key, repeated: tx.keyRepeat()) {
            case .step(let step): event = .keyboardStep(step)
            case .commit: event = .keyboardCommit
            case .cancel: event = .cancel
            case .pageUp, .pageDown, nil: return false
            }
        } else if let step = sortableAltArrow(key) {
            event = direct(step)
        } else if sortableLiftTrigger(key, mode: context.keyboardMode, repeated: tx.keyRepeat()) {
            event = .keyboardLift(itemId: id, itemLabel: label, group: group, index: index)
        } else {
            return false
        }
        let effects = sortableWithState(&model, context.access) {
            $0.step(event, layout: context.measure.snapshot(), labels: context.labels)
        }
        context.apply(&model, effects, &tx, focus: focusKey.map { (id, $0) })
        return true
    }
    for (step, name, kind) in [(KeyboardStep.up, "move-up", SortableLabel.moveUp), (.down, "move-down", .moveDown)]
    where sortableCanStepFrom(layout, fromGroup: group, fromIndex: index, step: step) {
        slot = slot.a11yAction(name, label: kind.resolve(context.labels)) { model, tx in
            let effects = sortableWithState(&model, context.access) {
                $0.step(direct(step), layout: context.measure.snapshot(), labels: context.labels)
            }
            context.apply(&model, effects, &tx, focus: focusKey.map { (id, $0) })
        }
    }
    return slot
}
#endif
