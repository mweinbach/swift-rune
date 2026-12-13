#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune

/// One input path for pointer, touch, accessibility and hardware key events.
/// Finish each lens mutation before invoking any application callback so that
/// callbacks can freely read or edit the same value.
struct NumberPadInput<State> {
    typealias Callback<Value> = (inout State, Value, inout Tx) -> Void

    enum Binding {
        case string(Headless.Lens<String>)
        case date(Headless.Lens<DatePadBuffer>)
        case time(Headless.Lens<TimePadBuffer>)
        case dateTime(Headless.Lens<DateTimePadBuffer>)
    }

    var binding: Binding?
    var config = NumericEntryConfig()
    var routeToFocus = false
    var haptics = NumberPadHaptics()
    var onKey: Callback<PadKey>?
    var onSubmit: ((inout State, inout Tx) -> Void)?
    var onChange: Callback<String>?
    var onComplete: Callback<String>?
    var onDateChange: Callback<DateValue?>?
    var onDateComplete: Callback<DateValue>?
    var onTimeChange: Callback<TimeValue?>?
    var onTimeComplete: Callback<TimeValue>?
    var onDateTimeChange: Callback<DateTimeValue?>?
    var onDateTimeComplete: Callback<DateTimeValue>?

    private func apply<Buffer: PadEntryBuffer>(
        _ lens: Headless.Lens<Buffer>, _ key: PadKey, _ state: inout State, _ tx: inout Tx,
        change: Callback<Buffer.Value?>?, complete: Callback<Buffer.Value>?
    ) -> StringEditOutcome {
        let outcome = lens.update(&state) { $0.apply(key) }
        switch outcome {
        case .changed(let value):
            change?(&state, value, &tx)
            return .changed
        case .completed(let value):
            change?(&state, value, &tx)
            complete?(&state, value, &tx)
            return .completed
        case .cleared:
            change?(&state, nil, &tx)
            return .cleared
        case .rejected: return .rejected
        case .submitted: return .submitted
        case .noop: return .noop
        }
    }

    func dispatch(_ state: inout State, _ key: PadKey, _ tx: inout Tx) {
        let result: StringEditOutcome
        switch binding {
        case .string(let lens):
            let (outcome, snapshot) = lens.update(&state) { value in
                let outcome = applyPadKeyToString(&value, key, config)
                return (outcome, value)
            }
            result = outcome
            switch result {
            case .changed, .completed, .cleared:
                onChange?(&state, snapshot, &tx)
                if result == .completed { onComplete?(&state, snapshot, &tx) }
            default: break
            }
        case .date(let lens):
            result = apply(lens, key, &state, &tx, change: onDateChange, complete: onDateComplete)
        case .time(let lens):
            result = apply(lens, key, &state, &tx, change: onTimeChange, complete: onTimeComplete)
        case .dateTime(let lens):
            result = apply(lens, key, &state, &tx, change: onDateTimeChange, complete: onDateTimeComplete)
        case .none:
            if !routeToFocus && onKey == nil && onSubmit == nil && haptics == .none {
                tx.liveOnly()
                return
            }
            result = .noop
        }

        if routeToFocus, let event = padKeyToKeyEvent(key, decimalSeparator: config.effectiveSeparator) {
            tx.sendKey(event)
        }
        if result != .rejected {
            var cue = haptics.key
            if result == .completed { cue = haptics.complete ?? cue }
            else if result == .cleared || key == .clear { cue = haptics.clear ?? cue }
            if let cue { tx.haptic(cue) }
        }
        onKey?(&state, key, &tx)
        if key == .action { onSubmit?(&state, &tx) }
    }
}
#endif
