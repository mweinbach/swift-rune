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

struct SortableItemBindCtx<S> {
    var listKey: String
    var groupId: String?
    var index: Int
    var itemId: String
    var itemLabel: String
    var held: Bool
    var isKbdLifted: Bool
    var keyboardMode: SortableKeyboardMode
    var access: SortableStateAccess<S>
    var onMove: SortableMoveHandler<S>?
    var measure: SortableMeasure
    var scrollKey: String?
    var staticLayout: SortableLayout
}

/// Attaches pointer-drag, lost-release guard, keyboard lift/move/drop, direct `Alt+Arrow`,
/// blur-cancel, and assistive custom-action handlers to one item slot (`handlers::wire_item_handlers`).
func sortableWireItemHandlers<S>(_ slotIn: El<S>, _ ctx: SortableItemBindCtx<S>) -> El<S> {
    var slot = slotIn
    let listKey = ctx.listKey
    let acc = ctx.access
    let onMove = ctx.onMove
    let meas = ctx.measure
    let sk = ctx.scrollKey
    let gid = ctx.groupId
    let iid = ctx.itemId
    let ilabel = ctx.itemLabel
    let index = ctx.index

    // Lost-release pointer guard while held.
    if ctx.held {
        slot = slot.onPointerMoveLocal { (s: inout S, p: PointerPress, tx: inout Tx) in
            let layout = meas.snapshot()
            let (before, after) = sortableWithState(&s, acc) { st -> (Bool, Bool) in
                let before = st.isHeld
                st.step(.observePointer(point: p.window), layout: layout)
                return (before, st.isHeld)
            }
            if before && !after {
                tx.animated()
            } else {
                tx.liveOnly()
            }
        }
    }

    // Pointer drag handler (mixed-height midpoints + edge auto-scroll).
    slot = slot.onDrag { (s: inout S, d: Drag, tx: inout Tx) in
        let layout = meas.snapshot()
        let isRepeat = tx.dragRepeat()
        let (effects, visualChanged) = sortableWithState(&s, acc) { st -> (Effects<SortableEffect>, Bool) in
            switch d.phase {
            case .down:
                let wasHeld = st.isHeld
                let fx = st.step(
                    .pointerDown(
                        itemId: iid,
                        itemLabel: ilabel,
                        group: gid,
                        index: index,
                        point: d.window,
                        grabOffset: d.startLocal
                    ),
                    layout: layout
                )
                return (fx, !wasHeld)
            case .move:
                let prevActive = st.isActive
                let prevTarget = st.target
                let dtSecs: Float = isRepeat ? st.autoScrollConfig.interval.sortableSecondsF32 : 1.0 / 60.0
                let fx = st.step(.pointerMove(point: d.window, dtSecs: dtSecs, repeat: isRepeat), layout: layout)
                let changed = prevActive != st.isActive || prevTarget != st.target
                return (fx, changed)
            case .up:
                if !d.cancelled() && st.isActive {
                    st.step(.pointerMove(point: d.window, dtSecs: 0.0, repeat: false), layout: layout)
                }
                let fx = st.step(.pointerUp(cancelled: d.cancelled()), layout: layout)
                return (fx, true)
            }
        }
        if !visualChanged {
            tx.liveOnly()
        }
        sortableApplyEffects(&s, effects, onMove: onMove, measure: meas, listKey: listKey, scrollKey: sk, tx: &tx)
    }

    if ctx.keyboardMode == .disabled {
        return slot
    }

    slot = slot.focusable(true)

    // Keyboard handler (Space/Enter lift-move-drop + Alt+Arrow direct moves).
    let mode = ctx.keyboardMode
    slot = slot.onKey { (s: inout S, ev: KeyEvent, tx: inout Tx) -> Bool in
        let layout = meas.snapshot()
        let keyRepeat = tx.keyRepeat()
        let lifted = sortableWithState(&s, acc) { st in st.keyboardLiftedId }
        let liftedHere = lifted == iid
        let isSpace = ev.key == .text(" ") || ev.key == .space
        let isEnter = ev.key == .enter
        let plain = !ev.mods.alt && !ev.mods.cmd && !ev.mods.ctrl && !ev.mods.shift
        let altOnly = ev.mods.alt && !ev.mods.cmd && !ev.mods.ctrl

        let event: SortableEvent?
        if liftedHere {
            switch ev.key {
            case .arrowUp where !ev.mods.cmd && !ev.mods.ctrl:
                event = .keyboardStep(.up)
            case .arrowDown where !ev.mods.cmd && !ev.mods.ctrl:
                event = .keyboardStep(.down)
            case .home:
                event = .keyboardStep(.start)
            case .end:
                event = .keyboardStep(.end)
            case .escape:
                event = .cancel
            default:
                event = (isEnter || isSpace) && !keyRepeat ? .keyboardCommit : nil
            }
        } else if altOnly && ev.key == .arrowUp {
            event = .keyboardDirectMove(itemId: iid, itemLabel: ilabel, group: gid, index: index, step: .up)
        } else if altOnly && ev.key == .arrowDown {
            event = .keyboardDirectMove(itemId: iid, itemLabel: ilabel, group: gid, index: index, step: .down)
        } else if mode == .standard && plain && (isSpace || isEnter) && !keyRepeat {
            event = .keyboardLift(itemId: iid, itemLabel: ilabel, group: gid, index: index)
        } else {
            event = nil
        }

        guard let event else { return false }
        let effects = sortableWithState(&s, acc) { st in st.step(event, layout: layout) }
        sortableApplyEffects(&s, effects, onMove: onMove, measure: meas, listKey: listKey, scrollKey: sk, tx: &tx)
        return true
    }

    // Cancel keyboard lift cleanly if focus leaves the lifted item.
    if ctx.isKbdLifted {
        slot = slot.onFocusChange { (s: inout S, focused: Bool, tx: inout Tx) in
            let lifted = sortableWithState(&s, acc) { st in st.keyboardLiftedId }
            if !focused && lifted == iid {
                let layout = meas.snapshot()
                let effects = sortableWithState(&s, acc) { st in st.step(.cancel, layout: layout) }
                sortableApplyEffects(&s, effects, onMove: onMove, measure: meas, listKey: listKey, scrollKey: sk, tx: &tx)
            }
        }
    }

    // Assistive custom actions ("Move up" / "Move down") for screen-reader rotors.
    for (step, name, label) in [(KeyboardStep.up, "move-up", "Move up"), (KeyboardStep.down, "move-down", "Move down")]
    where sortableCanStepFrom(ctx.staticLayout, fromGroup: gid, fromIndex: index, step: step) {
        slot = slot.a11yAction(name, label: label) { (s: inout S, tx: inout Tx) in
            let layout = meas.snapshot()
            let effects = sortableWithState(&s, acc) { st in
                st.step(
                    .keyboardDirectMove(itemId: iid, itemLabel: ilabel, group: gid, index: index, step: step),
                    layout: layout
                )
            }
            sortableApplyEffects(&s, effects, onMove: onMove, measure: meas, listKey: listKey, scrollKey: sk, tx: &tx)
        }
    }

    return slot
}

private func sortableApplyEffects<S>(
    _ s: inout S,
    _ effects: Effects<SortableEffect>,
    onMove: SortableMoveHandler<S>?,
    measure: SortableMeasure,
    listKey: String,
    scrollKey: String?,
    tx: inout Tx
) {
    for effect in effects {
        switch effect {
        case .commit(let mv):
            onMove?(&s, mv, &tx)
        case .scrollTo(let y):
            if let sk = scrollKey {
                measure.setScrollY(y)
                tx.scrollToInstant(sk, x: 0.0, y: y)
            }
        case .dragRepeatAfter(let delay):
            tx.dragRepeatAfter(delay)
        case .scrollIntoView(let reveal):
            let targetKey: String
            switch reveal {
            case .item(let id): targetKey = itemKey(listKey, id)
            case .group(let gid): targetKey = groupKey(listKey, gid)
            }
            tx.scrollIntoView(targetKey)
        case .focus(let id):
            tx.focus(itemKey(listKey, id), ring: true)
        case .announce(let text):
            tx.announce(text, .polite)
        }
    }
}
