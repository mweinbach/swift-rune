#if !RuneKitCoreOnly || RuneKitWheelPicker
import Rune
import RuneI18n

public func normalizeMinuteStep(_ step: UInt8) -> UInt8 { min(59, max(1, step)) }

public func minuteOptions(_ step: UInt8) -> [WheelOption<UInt8>] {
    stride(from: UInt8(0), to: 60, by: Int(normalizeMinuteStep(step))).map {
        WheelOption($0, twoDigitWheelLabel($0))
    }
}

/// Choose the lower option at a tie. The last choice is always a whole step
/// below 60, including when the requested step does not divide the hour.
public func snapMinuteStep(_ minute: UInt8, step: UInt8) -> (index: Int, value: UInt8) {
    let step = normalizeMinuteStep(step)
    let clamped = min(59, minute)
    let index = min(59 / step, (clamped + (step - 1) / 2) / step)
    return (Int(index), index * step)
}

private func timeWheelBounds(_ min: TimeValue?, _ max: TimeValue?) -> ClosedRange<TimeValue> {
    let lo = min ?? .midnight
    let hi = max ?? TimeValue(23, 59, 59)!
    return lo <= hi ? lo...hi : hi...lo
}

private extension ClosedRange where Bound == TimeValue {
    func clampTime(_ time: TimeValue) -> TimeValue { Swift.min(upperBound, Swift.max(lowerBound, time)) }

    func excludes(_ hour: UInt8, minute: UInt8? = nil) -> Bool {
        guard let start = TimeValue(hour, minute ?? 0, 0), let end = TimeValue(hour, minute ?? 59, 59) else {
            return true
        }
        return end < lowerBound || start > upperBound
    }
}

/// A linked clock picker. Minute stepping preserves seconds, with optional
/// carry into the hour and day at either end of the minute column.
public struct TimeWheelState: Sendable, Equatable {
    public private(set) var value: TimeValue
    public var hour: WheelPickerState
    public var minute: WheelPickerState
    public var period: WheelPickerState

    public init(_ time: TimeValue = .midnight) {
        value = time
        hour = .at(Int(time.hour))
        minute = .at(Int(time.minute))
        period = .at(time.isPm ? 1 : 0)
    }

    private func hourIndex(_ cycle: HourCycle) -> Int {
        cycle == .h12 ? Int(value.hour12.0) - 1 : Int(value.hour)
    }

    @discardableResult
    public mutating func setValue(
        _ time: TimeValue, cycle: HourCycle = .h24, minuteStep: UInt8 = 1, animated: Bool = false
    ) -> TimeValue {
        let step = normalizeMinuteStep(minuteStep)
        value = time
        let index = snapMinuteStep(time.minute, step: step).index
        hour.scrollToIndex(hourIndex(cycle), len: cycle == .h12 ? 12 : 24, looping: true, animated: animated)
        minute.scrollToIndex(index, len: Int(59 / step) + 1, looping: true, animated: animated)
        period.scrollToIndex(time.isPm ? 1 : 0, len: 2, looping: false, animated: animated)
        return value
    }

    @discardableResult
    public mutating func setHour24(_ hour: UInt8) -> TimeValue {
        let h = min(hour, 23)
        value = value.withHour(h) ?? value
        self.hour.snapToIndex(Int(h))
        period.snapToIndex(value.isPm ? 1 : 0)
        return value
    }

    @discardableResult
    public mutating func setHour12(_ hour: UInt8) -> TimeValue {
        let h = min(12, max(1, hour))
        value = value.withHour12(h, pm: value.isPm) ?? value
        self.hour.snapToIndex(Int(h) - 1)
        return value
    }

    @discardableResult
    public mutating func setMinuteWithRollover(
        _ newMinute: UInt8, minuteStep: UInt8, rolloverHour: Bool, cycle: HourCycle
    ) -> TimeValue {
        let step = normalizeMinuteStep(minuteStep)
        let previous = snapMinuteStep(value.minute, step: step).value
        let (index, next) = snapMinuteStep(newMinute, step: step)
        let last = (59 / step) * step
        var h = value.hour
        if rolloverHour {
            if previous == last && next == 0 { h = (h + 1) % 24 }
            else if previous == 0 && next == last { h = (h + 23) % 24 }
        }
        value = TimeValue(h, next, value.second) ?? value
        minute.snapToIndex(index)
        hour.snapToIndex(hourIndex(cycle))
        period.snapToIndex(value.isPm ? 1 : 0)
        return value
    }

    @discardableResult
    public mutating func stepMinuteWithRollover(
        _ deltaSteps: Int32, minuteStep: UInt8, rolloverHour: Bool, cycle: HourCycle
    ) -> TimeValue {
        let step = normalizeMinuteStep(minuteStep)
        let count = Int64(59 / step) + 1
        let current = snapMinuteStep(value.minute, step: step).index
        let total = Int64(current) + Int64(deltaSteps)
        let index = ((total % count) + count) % count
        let carry = rolloverHour ? (total - index) / count : 0
        let h = UInt8(((Int64(value.hour) + carry) % 24 + 24) % 24)
        let next = TimeValue(h, UInt8(index) * step, value.second) ?? value
        return setValue(next, cycle: cycle, minuteStep: step)
    }

    @discardableResult
    public mutating func setPm(_ pm: Bool) -> TimeValue {
        value = value.withPm(pm)
        period.snapToIndex(pm ? 1 : 0)
        return value
    }

    @discardableResult
    public mutating func poll(
        _ now: Double, cycle: HourCycle = .h24, minuteStep: UInt8 = 1,
        min: TimeValue? = nil, max: TimeValue? = nil, tx: inout Tx
    ) -> TimeValue? {
        let previous = value
        let step = normalizeMinuteStep(minuteStep)
        if let index = hour.poll(now, &tx) {
            switch cycle {
            case .h24: value = value.withHour(UInt8(index % 24)) ?? value
            case .h12: value = value.withHour12(UInt8(index % 12) + 1, pm: value.isPm) ?? value
            }
        }
        if let index = minute.poll(now, &tx) {
            let count = Int(59 / step) + 1
            value = value.withMinute(UInt8(index % count) * step) ?? value
        }
        if cycle == .h12, let index = period.poll(now, &tx) {
            value = value.withPm(index != 0)
        }
        value = timeWheelBounds(min, max).clampTime(value)
        return value != previous ? value : nil
    }
}

public struct TimeWheel<State>: WheelControl {
    public var wheelStyle = WheelStyle()
    private let model: TimeWheelState
    private var lens: Headless.Lens<TimeWheelState>?
    private var change: ((inout State, TimeValue, inout Tx) -> Void)?
    private var key = "time-wheel"
    private var cycle: HourCycle?
    private var step: UInt8 = 1
    private var rollover = false
    private var am = "AM"
    private var pm = "PM"
    private var lower: TimeValue?
    private var upper: TimeValue?
    private var loopHours = true
    private var loopMinutes = true
    private var showSeparator = true
    private var gap: Float = 6
    private var label = "Time"
    private var hourLabel = "Hour"
    private var minuteLabel = "Minute"
    private var periodLabel = "Period"

    public init(_ model: TimeWheelState, _ path: WritableKeyPath<State, TimeWheelState>? = nil) {
        self.model = model
        lens = path.map(Headless.Lens.init)
    }

    private func with(_ modify: (inout Self) -> Void) -> Self {
        var copy = self
        modify(&copy)
        return copy
    }

    public func key(_ key: String) -> Self { with { $0.key = kitNonblank(key) ?? $0.key } }
    public func label(_ name: String) -> Self { with { $0.label = kitNonblank(name) ?? $0.label } }
    public func hourLabel(_ name: String) -> Self { with { $0.hourLabel = kitNonblank(name) ?? $0.hourLabel } }
    public func minuteLabel(_ name: String) -> Self { with { $0.minuteLabel = kitNonblank(name) ?? $0.minuteLabel } }
    public func periodLabel(_ name: String) -> Self { with { $0.periodLabel = kitNonblank(name) ?? $0.periodLabel } }
    public func hourCycle(_ cycle: HourCycle) -> Self { with { $0.cycle = cycle } }
    public func hour12(_ enabled: Bool = true) -> Self { hourCycle(enabled ? .h12 : .h24) }
    public func minuteStep(_ step: UInt8) -> Self { with { $0.step = normalizeMinuteStep(step) } }
    public func minuteRollover(_ enabled: Bool = true) -> Self { with { $0.rollover = enabled } }
    public func periodLabels(_ am: String, _ pm: String) -> Self {
        with {
            $0.am = kitNonblank(am) ?? $0.am
            $0.pm = kitNonblank(pm) ?? $0.pm
        }
    }
    public func loopHours(_ enabled: Bool) -> Self { with { $0.loopHours = enabled } }
    public func loopMinutes(_ enabled: Bool) -> Self { with { $0.loopMinutes = enabled } }
    public func showSeparator(_ show: Bool) -> Self { with { $0.showSeparator = show } }
    public func min(_ time: TimeValue) -> Self { with { $0.lower = time } }
    public func max(_ time: TimeValue) -> Self { with { $0.upper = time } }
    public func range(_ range: ClosedRange<TimeValue>) -> Self { min(range.lowerBound).max(range.upperBound) }
    public func gap(_ gap: Float) -> Self { with { if gap.isFinite { $0.gap = Swift.max(0, gap) } } }
    public func onEdit(_ path: WritableKeyPath<State, TimeWheelState>) -> Self { with { $0.lens = .init(path) } }
    public func onEdit(lens: Headless.Lens<TimeWheelState>) -> Self { with { $0.lens = lens } }
    public func onChange(_ action: @escaping (inout State, TimeValue) -> Void) -> Self {
        onChangeTx { app, value, _ in action(&app, value) }
    }
    public func onChangeTx(_ action: @escaping (inout State, TimeValue, inout Tx) -> Void) -> Self {
        with { $0.change = action }
    }

    public func build(_ k: Kit) -> El<State> {
        let bounds = timeWheelBounds(lower, upper)
        let current = bounds.clampTime(model.value)
        let cycle = self.cycle ?? k.hourCycle()
        let twelve = cycle == .h12
        let (h12, isPm) = current.hour12
        let segments = twelve ? ["hour", "minute", "period"] : ["hour", "minute"]
        let columns = WheelColumns(model: model, lens: lens, change: change, style: wheelStyle,
                                   keys: segments.map { "\(key)-\($0)" })
        let hourRange: ClosedRange<UInt8> = twelve ? 1...12 : 0...23
        let hours = hourRange.map { h in
            let h24 = twelve ? TimeValue.midnight.withHour12(h, pm: isPm)?.hour ?? 0 : h
            return WheelOption(h, twoDigitWheelLabel(h)).disabled(bounds.excludes(h24))
        }
        let minutes = minuteOptions(step).map { option in
            option.disabled(bounds.excludes(current.hour, minute: option.value))
        }
        let step = self.step, rollover = self.rollover
        func clamp(_ state: inout TimeWheelState, to raw: TimeValue) -> TimeValue {
            let bounded = bounds.clampTime(raw)
            if raw == bounded { return bounded }
            return state.setValue(bounded, cycle: cycle, minuteStep: step)
        }
        let hour = columns.column(
            k, 0, \.hour, hours, twelve ? h12 : current.hour, label: hourLabel, looping: loopHours,
            edit: { state, hour in
                let raw = twelve ? state.setHour12(hour) : state.setHour24(hour)
                return clamp(&state, to: raw)
            }, fallback: { hour in
                let raw = twelve ? current.withHour12(hour, pm: isPm) : current.withHour(hour)
                return bounds.clampTime(raw ?? current)
            }
        )
        let minute = columns.column(
            k, 1, \.minute, minutes, snapMinuteStep(current.minute, step: step).value,
            label: minuteLabel, looping: loopMinutes,
            edit: { state, minute in
                let raw = state.setMinuteWithRollover(minute, minuteStep: step, rolloverHour: rollover, cycle: cycle)
                return clamp(&state, to: raw)
            }, fallback: { bounds.clampTime(current.withMinute($0) ?? current) }
        )
        var group = row().key(key).role(.group).label(label).gap(gap).itemsCenter().child(hour)
        if showSeparator {
            let ink = wheelStyle.visualState == .disabled ? k.c.textFaint : k.c.textMuted
            let font = k.ty.bodyMedium
            let tabular = font.features.isEmpty ? font.features("'tnum' 1") : font
            group = group.child(text(":").font(tabular).color(ink).unselectable().a11yHidden())
        }
        group = group.child(minute)
        if twelve {
            let options = [
                WheelOption(false, am).disabled(bounds.lowerBound >= .noon),
                WheelOption(true, pm).disabled(bounds.upperBound < .noon),
            ]
            let period = columns.column(
                k, 2, \.period, options, isPm, label: periodLabel, looping: false, tabular: false,
                edit: { state, pm in
                    let raw = state.setPm(pm)
                    return clamp(&state, to: raw)
                }, fallback: { bounds.clampTime(current.withPm($0)) }
            )
            group = group.child(period)
        }
        return group
    }
}
#endif
