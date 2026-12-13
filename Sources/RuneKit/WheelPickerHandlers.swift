#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune

func wheelColumnFocus(_ keys: [String], _ column: Int) -> (Int, inout Tx) -> Bool {
    let previous = column > 0 ? keys[column - 1] : nil
    let next = column + 1 < keys.count ? keys[column + 1] : nil
    return { direction, tx in
        guard let key = direction < 0 ? previous : direction > 0 ? next : nil else { return false }
        tx.focus(key, ring: true)
        return true
    }
}

/// A single snapshot of the options and callbacks is shared by all visible
/// rows. Each event reads the latest wheel position through the model lens.
final class WheelPickerHandlers<State, Value: Equatable> {
    private let items: [WheelOption<Value>]
    private let lens: Headless.Lens<WheelPickerState>?
    private let change: ((inout State, Value, inout Tx) -> Void)?
    private let liveChange: ((inout State, Value) -> Void)?
    private let horizontalKey: ((Int, inout Tx) -> Bool)?
    private let key: String?
    private let style: WheelStyle
    let looping: Bool
    private let animate: Bool
    private let controlled: Int?
    let selected: Int?
    let offset: Double

    init(_ picker: WheelPicker<State, Value>) {
        items = picker.items
        lens = picker.lens
        change = picker.change
        liveChange = picker.liveChange
        horizontalKey = picker.horizontalKey
        key = picker.prefix
        style = picker.wheelStyle
        looping = picker.loops && items.count > 1
        animate = style.momentumPoll && !style.reducedMotion
        controlled = picker.current.flatMap { value in picker.items.firstIndex { $0.value == value } }
        (selected, offset) = picker.resolveSelection(controlled)
    }

    private var count: Int { items.count }
    private func disabled(_ i: Int) -> Bool { !items.indices.contains(i) || items[i].disabled }

    private func outOfSync(_ state: WheelPickerState) -> Bool {
        guard let controlled, state.phase == .idle, state.selectedIndex != controlled else { return false }
        return abs(state.offset - state.offset.rounded()) <= 1e-4
    }

    private func current(_ app: State) -> Int? {
        guard let state = lens?.value(app) else { return selected }
        if outOfSync(state) { return controlled }
        if let index = state.selectedIndex, items.indices.contains(index) { return index }
        return selected
    }

    private func commit(_ index: Int, previous: Int?, _ app: inout State, _ tx: inout Tx) {
        guard !disabled(index) else { return }
        let changed = previous != index
        lens?.update(&app) { state in
            state.syncContext(len: count, looping: looping, haptics: style.haptics)
            if animate && changed {
                state.startGlide(index, len: count, looping: looping, now: tx.clock)
                WheelPickerState.scheduleWake(tx.clock, &tx)
            } else {
                state.snapToIndex(index)
            }
        }
        guard changed else { return }
        if style.haptics { tx.haptic(.selection) }
        change?(&app, items[index].value, &tx)
    }

    func press(_ index: Int, _ app: inout State, _ tx: inout Tx) {
        if let key { tx.focus(key, ring: false) }
        commit(index, previous: selected, &app, &tx)
    }

    private func drag(_ app: inout State, _ drag: Drag, _ tx: inout Tx) {
        switch drag.phase {
        case .down:
            if let key { tx.focus(key, ring: false) }
            lens?.update(&app) { state in
                let stale = outOfSync(state)
                let start = !state.isInitialized || stale ? offset : state.offset
                let initial = state.selectedIndex.flatMap { items.indices.contains($0) ? $0 : nil } ?? selected
                state.syncContext(len: count, looping: looping, haptics: style.haptics)
                state.beginDrag(currentOffset: start, currentSelected: stale ? controlled : initial)
            }
        case .move:
            let outcome = lens?.update(&app) { state in
                state.updateDrag(dyPx: drag.delta.y, itemHeight: style.itemHeight,
                                 len: count, looping: looping, isDisabled: disabled)
            }
            guard let outcome, outcome.crossed, let index = outcome.nearest else { return }
            if style.haptics { tx.haptic(.selection) }
            liveChange?(&app, items[index].value)
        case .up:
            if drag.isCancelled {
                lens?.update(&app) { $0.cancelDrag() }
                return
            }
            let start: Int?, landing: Int?, crossed: Bool, settling: Bool
            if let lens {
                (start, landing, crossed, settling) = lens.update(&app) { state in
                    let outcome = state.finishDrag(
                        velocityYPx: drag.velocity.y, itemHeight: style.itemHeight,
                        len: count, looping: looping, animatePoll: animate,
                        now: drag.time, isDisabled: disabled
                    )
                    return (state.dragStartSelected, outcome.landing, outcome.crossed, state.isSettling)
                }
            } else {
                let height = Double(style.itemHeight)
                let projected = projectLandingOffset(
                    offset - Double(drag.delta.y) / height,
                    velocityRowsPerSec: -Double(drag.velocity.y) / height
                )
                start = selected
                landing = snapNearestIndex(projected, len: count, looping: looping, isDisabled: disabled)
                crossed = landing != start
                settling = false
            }
            if crossed && style.haptics { tx.haptic(.selection) }
            if settling {
                WheelPickerState.scheduleWake(drag.time, &tx)
            } else if let landing, landing != start {
                change?(&app, items[landing].value, &tx)
            }
        }
    }

    private func wheel(_ app: inout State, _ event: WheelEvent, _ tx: inout Tx) -> Bool {
        let now = event.time ?? tx.clock
        let index = current(app)
        func apply(_ state: inout WheelPickerState) -> WheelStepOutcome {
            state.syncContext(len: count, looping: looping, haptics: style.haptics)
            return state.applyWheel(
                event, itemHeight: style.itemHeight, len: count, looping: looping,
                animatePoll: lens != nil && animate, now: now, currentSelected: index, isDisabled: disabled
            )
        }
        let outcome: WheelStepOutcome
        if let lens { outcome = lens.update(&app, apply) }
        else {
            var temporary = WheelPickerState.at(index ?? 0)
            outcome = apply(&temporary)
        }
        guard outcome.consumed else { return false }
        if outcome.haptic && style.haptics { tx.haptic(.selection) }
        if outcome.needsWake { WheelPickerState.scheduleWake(now, &tx) }
        if let index = outcome.committed {
            change?(&app, items[index].value, &tx)
        } else if outcome.haptic, let index = outcome.live {
            liveChange?(&app, items[index].value)
        }
        return true
    }

    private func keyboard(_ app: inout State, _ event: KeyEvent, _ tx: inout Tx) -> Bool {
        let mods = event.mods
        guard !mods.cmd, !mods.ctrl, !mods.alt, !mods.logo else { return false }
        let index = current(app)
        func step(_ delta: Int) -> Int? {
            stepEnabledIndex(index, delta: delta, len: count, looping: looping, isDisabled: disabled)
        }
        let target: Int?
        switch event.key {
        case .arrowUp: target = step(-1)
        case .arrowDown: target = step(1)
        case .pageUp: target = step(-style.visibleCount)
        case .pageDown: target = step(style.visibleCount)
        case .home: target = edgeEnabledIndex(last: false, len: count, isDisabled: disabled)
        case .end: target = edgeEnabledIndex(last: true, len: count, isDisabled: disabled)
        case .arrowLeft: return horizontalKey?(-1, &tx) ?? false
        case .arrowRight: return horizontalKey?(1, &tx) ?? false
        case .text(let fragment):
            func search(_ state: inout WheelPickerState) -> Int? {
                state.applyTypeahead(fragment, now: tx.clock,
                                     labels: items.map(\.label), disabled: items.map(\.disabled))
            }
            if let lens { target = lens.update(&app, search) }
            else {
                var temporary = WheelPickerState.at(index ?? 0)
                target = search(&temporary)
            }
            if target == nil { return false }
        default: return false
        }
        if let target { commit(target, previous: index, &app, &tx) }
        return true
    }

    func attach(to root: El<State>) -> El<State> {
        let root = root.onDrag(drag).onWheel(wheel).onKey(keyboard)
        guard style.role == .spinButton else { return root }
        return root.onStep { [self] app, delta, tx in
            let index = current(app)
            if let target = stepEnabledIndex(index, delta: delta, len: count, looping: looping, isDisabled: disabled) {
                commit(target, previous: index, &app, &tx)
            }
        }.onSetValue { [self] app, value, tx in
            let index = current(app)
            if let target = snapNearestIndex(value, len: count, looping: looping, isDisabled: disabled) {
                commit(target, previous: index, &app, &tx)
            }
        }
    }
}
#endif
