import Foundation
import Rune

// Event wiring and keyboard handling for `DateTimeField`
// (`crates/rune-kit/src/controls/time_field/wiring.rs`, upstream 0f417b4a3; logic from 0e48b55fc).

internal struct DateTimeWiring<State> {
    let lens: WritableKeyPath<State, DateTimeFieldState>
    let onChange: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    let onCommit: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    let spec: DateTimeSpec
    let prefix: String
    let readOnly: Bool

    static func notify(
        _ s: inout State,
        _ tx: inout Tx,
        _ changed: DateTimeValue??,
        _ committed: DateTimeValue?,
        _ onChange: ((inout State, DateTimeValue?, inout Tx) -> Void)?,
        _ onCommit: ((inout State, DateTimeValue?, inout Tx) -> Void)?
    ) {
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        if let cb = onCommit {
            cb(&s, committed, &tx)
        }
    }

    func bindContainer(_ e: El<State>, onFocusChange: ((inout State, Bool, inout Tx) -> Void)?) -> El<State> {
        let firstSeg = DateTimeSegment.date(dateSegments(spec.order)[0])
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
                        DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                    }
                }
                onFocusChange?(&s, within, &tx)
            }
    }

    func bindSegment(_ e: El<State>, _ seg: DateTimeSegment) -> El<State> {
        let lens = self.lens
        let onChange = self.onChange
        let onCommit = self.onCommit
        let onKey = self.onKey
        let spec = self.spec
        let prefix = self.prefix
        let readOnly = self.readOnly

        var out = e.onFocusChange { s, focused, _ in
            stepEdit(&s[keyPath: lens].phase, focused ? .segmentFocused(seg) : .segmentBlurred(seg))
        }
        out = out.onKey { s, ev, tx in
            if let hook = onKey, hook(&s, ev, &tx) {
                return true
            }
            return handleDateTimeKey(&s, ev, &tx, seg, lens, onChange, onCommit, spec, prefix, readOnly)
        }

        if !readOnly {
            out = out.onStep { s, delta, tx in
                let (changed, committed) = s[keyPath: lens].applyStepAndClamp(seg, Int32(clamping: delta), spec)
                DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            out = out.onStepLimit { s, toMax, tx in
                let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: toMax, spec)
                DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
            }
            if seg != .time(.period) {
                out = out.onSetValue { s, target, tx in
                    if let (changed, committed) = s[keyPath: lens].applyA11ySet(seg, target, spec) {
                        DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
                    }
                }
            }
        }
        return out
    }
}

private func handleDateTimeKey<State>(
    _ s: inout State,
    _ ev: KeyEvent,
    _ tx: inout Tx,
    _ seg: DateTimeSegment,
    _ lens: WritableKeyPath<State, DateTimeFieldState>,
    _ onChange: ((inout State, DateTimeValue?, inout Tx) -> Void)?,
    _ onCommit: ((inout State, DateTimeValue?, inout Tx) -> Void)?,
    _ spec: DateTimeSpec,
    _ prefix: String,
    _ readOnly: Bool
) -> Bool {
    if timeFieldHasCommandMods(ev.mods) {
        return false
    }
    let segs = dateTimeSegments(spec.order, spec.time.cycle, showSeconds: spec.time.showSeconds)
    let rtl = tx.keyDirection() == .rtl
    switch ev.key {
    case .arrowLeft:
        if let next = segmentNeighbor(segs, seg, rtl ? 1 : -1) {
            tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowRight:
        if let next = segmentNeighbor(segs, seg, rtl ? -1 : 1) {
            tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
        }
        return true
    case .arrowUp, .arrowDown, .pageUp, .pageDown:
        if readOnly {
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
        DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
        return true
    case .home, .end:
        if readOnly {
            return true
        }
        let (changed, committed) = s[keyPath: lens].applyLimitAndClamp(seg, toMax: ev.key == .end, spec)
        DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
        return true
    case .backspace, .delete:
        if readOnly {
            return true
        }
        stepEdit(&s[keyPath: lens].phase, .settled(seg))
        s[keyPath: lens].clearSegment(seg, spec)
        let changed = s[keyPath: lens].syncAfterEdit(spec)
        if let v = changed, let cb = onChange {
            cb(&s, v, &tx)
        }
        return true
    case .enter:
        if readOnly {
            return false
        }
        let (changed, committed) = s[keyPath: lens].commit(spec)
        DateTimeWiring.notify(&s, &tx, changed, committed, onChange, onCommit)
        return true
    case .text, .space:
        let txt = timeFieldKeyText(ev.key) ?? ""
        let isSep: Bool
        switch seg {
        case .date: isSep = txt == "-" || txt == "/" || txt == " "
        case .time: isSep = txt == ":"
        }
        if isSep {
            if let next = segmentNeighbor(segs, seg, 1) {
                tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
            }
            return true
        }
        if readOnly {
            return false
        }
        if seg == .time(.period) {
            let nextPm: Bool?
            switch txt.first {
            case "a", "A": nextPm = false
            case "p", "P": nextPm = true
            case " ": nextPm = !(s[keyPath: lens].timeField.pmRaw ?? false)
            default: nextPm = nil
            }
            guard let isPm = nextPm else { return false }
            stepEdit(&s[keyPath: lens].phase, .settled(seg))
            s[keyPath: lens].timeField.setPeriod(isPm)
            if spec.isBounded, let dt = s[keyPath: lens].assembled(spec) {
                s[keyPath: lens].syncSlots(from: spec.clamp(dt))
            }
            let changed = s[keyPath: lens].syncAfterEdit(spec)
            if let v = changed, let cb = onChange {
                cb(&s, v, &tx)
            }
            return true
        }
        guard txt.utf8.count == 1, let ch = txt.first, ch.isASCII, let digit = ch.wholeNumberValue else {
            return false
        }
        let (maxDigits, lo, hi, zeroToMax): (UInt8, UInt32, UInt32, Bool)
        switch seg {
        case .date(.year): (maxDigits, lo, hi, zeroToMax) = (4, UInt32(dateValueMinYear), UInt32(dateValueMaxYear), false)
        case .date(.month): (maxDigits, lo, hi, zeroToMax) = (2, 1, 12, false)
        case .date(.day): (maxDigits, lo, hi, zeroToMax) = (2, 1, UInt32(s[keyPath: lens].maxDayForCurrent()), false)
        case .time(.hour):
            switch spec.time.cycle {
            case .h24: (maxDigits, lo, hi, zeroToMax) = (2, 0, 23, false)
            case .h12: (maxDigits, lo, hi, zeroToMax) = (2, 1, 12, true)
            }
        case .time(.minute), .time(.second): (maxDigits, lo, hi, zeroToMax) = (2, 0, 59, false)
        case .time(.period): return false
        }
        let effects = stepEdit(
            &s[keyPath: lens].phase,
            .digit(segment: seg, digit: UInt32(digit), maxDigits: maxDigits, min: lo, max: hi, zeroToMax: zeroToMax)
        )
        for eff in effects {
            if case .applyDigit(let segment, let value, let advance) = eff {
                s[keyPath: lens].applySegmentNumber(segment, value, spec)
                let changed = s[keyPath: lens].syncAfterEdit(spec)
                if let v = changed, let cb = onChange {
                    cb(&s, v, &tx)
                }
                if advance, let next = segmentNeighbor(segs, segment, 1) {
                    tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
                }
            }
        }
        return true
    default:
        return false
    }
}
