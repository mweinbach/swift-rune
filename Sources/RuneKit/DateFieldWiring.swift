import Foundation
import Rune

// Event wiring and keyboard handling for `DateField`
// (`crates/rune-kit/src/controls/date_picker/wiring.rs`, upstream 0f417b4a3).

internal struct DateWiring<State> {
    let lens: WritableKeyPath<State, DateFieldState>
    let onChange: ((inout State, DateValue?, inout Tx) -> Void)?
    let onCommit: ((inout State, DateValue?, inout Tx) -> Void)?
    let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    let spec: DateSpec
    let prefix: String
    let calendarKey: String
    let today: DateValue?
    let showPicker: Bool
    let readOnly: Bool

    static func notify(
        _ s: inout State,
        _ tx: inout Tx,
        _ changed: DateValue??,
        _ committed: DateValue?,
        _ onChange: ((inout State, DateValue?, inout Tx) -> Void)?,
        _ onCommit: ((inout State, DateValue?, inout Tx) -> Void)?
    ) {
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        if let cb = onCommit {
            cb(&s, committed, &tx)
        }
    }

    func bindPickerToggle(_ btn: El<State>) -> El<State> {
        let lens = self.lens
        let calKey = self.calendarKey
        let btnKey = segKey(prefix, "picker")
        let today = self.today
        let minDate = spec.constraints.min
        let maxDate = spec.constraints.max
        return btn.onClick { s, tx in
            if s[keyPath: lens].isPickerOpen {
                s[keyPath: lens].closePicker()
                tx.focus(btnKey, focusVisible: true)
            } else {
                let value = s[keyPath: lens].value
                let anchor = s[keyPath: lens].popover.open(value, today: today, min: minDate, max: maxDate)
                tx.focus(dayKey(calKey, anchor), focusVisible: true)
            }
        }
    }

    func bindContainer(_ e: El<State>, onFocusChange: ((inout State, Bool, inout Tx) -> Void)?) -> El<State> {
        let firstSeg = dateSegments(spec.order)[0]
        let firstKey = segKey(prefix, firstSeg.keySuffix)
        let lens = self.lens
        let prefix = self.prefix
        let onChange = self.onChange
        let onCommit = self.onCommit
        let spec = self.spec
        let readOnly = self.readOnly
        return e.hit()
            .onClick { s, tx in
                let target = s[keyPath: lens].phase.activeSegment.map { segKey(prefix, $0.keySuffix) } ?? firstKey
                tx.focus(target, focusVisible: false)
            }
            .role(.group)
            .onFocusWithinChange { s, within, tx in
                if !within {
                    let effects = stepEdit(&s[keyPath: lens].phase, .fieldBlurred)
                    if !readOnly && !effects.isEmpty {
                        let (changed, committed) = s[keyPath: lens].commit(spec)
                        DateWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                    }
                }
                onFocusChange?(&s, within, &tx)
            }
    }

    func bindSegment(_ e: El<State>, _ seg: DateSegment) -> El<State> {
        let w = self
        let lens = self.lens
        let spec = self.spec
        let onChange = self.onChange
        let onCommit = self.onCommit

        var out = e.onFocusChange { s, focused, _ in
            stepEdit(&s[keyPath: lens].phase, focused ? .segmentFocused(seg) : .segmentBlurred(seg))
        }
        out = out.onKey { s, ev, tx in
            if let hook = w.onKey, hook(&s, ev, &tx) {
                return true
            }
            return handleDateKey(w, &s, ev, &tx, seg)
        }

        if !readOnly {
            out = out.onStep { s, delta, tx in
                let (changed, committed) = s[keyPath: lens].applyStepAndClamp(seg, Int32(clamping: delta), spec)
                DateWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            out = out.onStepLimit { s, toMax, tx in
                let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: toMax, spec)
                DateWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            out = out.onSetValue { s, target, tx in
                if let (changed, committed) = s[keyPath: lens].applyA11ySet(seg, target, spec) {
                    DateWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                }
            }
        }
        return out
    }
}

private func handleDateKey<State>(
    _ w: DateWiring<State>,
    _ s: inout State,
    _ ev: KeyEvent,
    _ tx: inout Tx,
    _ seg: DateSegment
) -> Bool {
    let lens = w.lens
    let spec = w.spec
    if ev.mods.alt && !ev.mods.cmd && !ev.mods.ctrl && !ev.mods.logo && ev.key == .arrowDown {
        if w.showPicker && !w.readOnly {
            let value = s[keyPath: lens].value
            let anchor = s[keyPath: lens].popover.open(value, today: w.today, min: spec.constraints.min, max: spec.constraints.max)
            tx.focus(dayKey(w.calendarKey, anchor), focusVisible: true)
            return true
        }
        return false
    }
    if timeFieldHasCommandMods(ev.mods) {
        return false
    }
    let segs = dateSegments(spec.order)
    let rtl = tx.keyDirection() == .rtl
    switch ev.key {
    case .arrowLeft:
        if let next = segmentNeighbor(segs, seg, rtl ? 1 : -1) {
            tx.focus(segKey(w.prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowRight:
        if let next = segmentNeighbor(segs, seg, rtl ? -1 : 1) {
            tx.focus(segKey(w.prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowUp, .arrowDown, .pageUp, .pageDown:
        if w.readOnly {
            return true
        }
        let delta: Int32
        switch ev.key {
        case .arrowUp: delta = 1
        case .arrowDown: delta = -1
        case .pageUp: delta = 10
        case .pageDown: delta = -10
        default: delta = 0
        }
        let (changed, committed) = s[keyPath: lens].applyStepAndClamp(seg, delta, spec)
        DateWiring.notify(&s, &tx, changed, committed, w.onChange, w.onCommit)
        return true
    case .home, .end:
        if w.readOnly {
            return true
        }
        let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: ev.key == .end, spec)
        DateWiring.notify(&s, &tx, changed, committed, w.onChange, w.onCommit)
        return true
    case .backspace, .delete:
        if w.readOnly {
            return true
        }
        stepEdit(&s[keyPath: lens].phase, .settled(seg))
        s[keyPath: lens].clearSegment(seg, allowEmpty: spec.allowEmpty)
        let changed = s[keyPath: lens].syncAfterEdit(spec)
        if let v = changed, let cb = w.onChange {
            cb(&s, v, &tx)
        }
        return true
    case .enter:
        if w.readOnly {
            return false
        }
        let (changed, committed) = s[keyPath: lens].commit(spec)
        DateWiring.notify(&s, &tx, changed, committed, w.onChange, w.onCommit)
        return true
    case .text(let txt):
        if txt == "-" || txt == "/" || txt == "." {
            if let next = segmentNeighbor(segs, seg, 1) {
                tx.focus(segKey(w.prefix, next.keySuffix), focusVisible: true)
            }
            return true
        }
        if w.readOnly {
            return false
        }
        guard txt.utf8.count == 1, let ch = txt.first, ch.isASCII, let digit = ch.wholeNumberValue else {
            return false
        }
        let (maxDigits, lo, hi): (UInt8, UInt32, UInt32)
        switch seg {
        case .year: (maxDigits, lo, hi) = (4, UInt32(dateValueMinYear), UInt32(dateValueMaxYear))
        case .month: (maxDigits, lo, hi) = (2, 1, 12)
        case .day: (maxDigits, lo, hi) = (2, 1, UInt32(s[keyPath: lens].maxDayForCurrent()))
        }
        let effects = stepEdit(
            &s[keyPath: lens].phase,
            .digit(segment: seg, digit: UInt32(digit), maxDigits: maxDigits, min: lo, max: hi, zeroToMax: false)
        )
        for eff in effects {
            if case .applyDigit(let segment, let value, let advance) = eff {
                s[keyPath: lens].applySegmentNumber(segment, value)
                let changed = s[keyPath: lens].syncAfterEdit(spec)
                if let v = changed, let cb = w.onChange {
                    cb(&s, v, &tx)
                }
                if advance, let next = segmentNeighbor(segs, segment, 1) {
                    tx.focus(segKey(w.prefix, next.keySuffix), focusVisible: true)
                }
            }
        }
        return true
    default:
        return false
    }
}
