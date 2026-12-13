#if !RuneKitCoreOnly || RuneKitNumberPad
import Rune
import RuneI18n

public enum PadAppearance: Sendable, Hashable {
    case plain, tinted, minimal
}

public enum PadActionPlacement: Sendable, Hashable {
    case auto, bottomLeft, bottomRight, bottomRow
}

public struct NumberPadHaptics: Sendable, Equatable {
    public var key: Haptic?
    public var clear: Haptic?
    public var complete: Haptic?

    public init(key: Haptic? = .impact(.light), clear: Haptic? = .impact(.medium), complete: Haptic? = .success) {
        self.key = key
        self.clear = clear
        self.complete = complete
    }

    public static let none = NumberPadHaptics(key: nil, clear: nil, complete: nil)
}

/// An on-screen numeric keyboard. Bind a string or civil input buffer directly,
/// or route presses to the currently focused input with `focusRouted()`.
public struct NumberPad<State> {
    struct Action {
        var icon: SVGIcon?
        var label: String
        var variant: ButtonVariant?
        var placement: PadActionPlacement = .auto
    }

    var prefix = "number-pad"
    var padLabel: String?
    var padAppearance: PadAppearance = .plain
    var controlSize: ControlSize = .large
    var height: Float?
    var spacing: Float = 8
    var cornerRadius: Float?
    var showLetters = false
    var showClear = false
    var showBackspace = true
    var actionSpec: Action?
    var keysFocusable = false
    var scaleOnPress: Float = 0.97
    var hold = NumberPadHoldConfig()
    var holdLens: Headless.Lens<NumberPadState>?
    var visualState: ControlVisualState = .rest
    var disabledMask = Array(repeating: false, count: 10)
    var isDisabled: ((PadKey) -> Bool)?
    var states: [PadKey: ControlVisualState] = [:]
    var labels: [PadKey: String] = [:]
    var input = NumberPadInput<State>()

    public init() {}

    public static func focusRouted() -> Self { Self().routeToFocus() }

    public static func bind(_ value: String, _ path: WritableKeyPath<State, String>) -> Self {
        bind(value, lens: .init(path))
    }

    public static func bind(_ value: String, lens: Headless.Lens<String>) -> Self {
        Self().with { $0.input.binding = .string(lens) }
    }

    public static func bindDate(_ buffer: DatePadBuffer, _ path: WritableKeyPath<State, DatePadBuffer>) -> Self {
        bindDate(buffer, lens: .init(path))
    }

    public static func bindDate(_ buffer: DatePadBuffer, lens: Headless.Lens<DatePadBuffer>) -> Self {
        Self().disabledDigits(buffer.disabledDigits).with { $0.input.binding = .date(lens) }
    }

    public static func bindTime(_ buffer: TimePadBuffer, _ path: WritableKeyPath<State, TimePadBuffer>) -> Self {
        bindTime(buffer, lens: .init(path))
    }

    public static func bindTime(_ buffer: TimePadBuffer, lens: Headless.Lens<TimePadBuffer>) -> Self {
        Self().disabledDigits(buffer.disabledDigits).with { $0.input.binding = .time(lens) }
    }

    public static func bindDateTime(
        _ buffer: DateTimePadBuffer, _ path: WritableKeyPath<State, DateTimePadBuffer>
    ) -> Self {
        bindDateTime(buffer, lens: .init(path))
    }

    public static func bindDateTime(_ buffer: DateTimePadBuffer, lens: Headless.Lens<DateTimePadBuffer>) -> Self {
        Self().disabledDigits(buffer.disabledDigits).with { $0.input.binding = .dateTime(lens) }
    }

    public static func forDateField(_ state: DateFieldState, min: DateValue? = nil, max: DateValue? = nil) -> Self {
        focusRouted().disabledDigits(dateDisabledDigits(state, min: min, max: max))
    }

    public static func forTimeField(
        _ state: TimeFieldState, cycle: HourCycle = .h24, min: TimeValue? = nil, max: TimeValue? = nil
    ) -> Self {
        focusRouted().disabledDigits(timeDisabledDigits(state, cycle: cycle, min: min, max: max))
    }

    public static func forDateTimeField(
        _ state: DateTimeFieldState, cycle: HourCycle = .h24, min: DateTimeValue? = nil, max: DateTimeValue? = nil
    ) -> Self {
        focusRouted().disabledDigits(dateTimeDisabledDigits(state, cycle: cycle, min: min, max: max))
    }

    private func with(_ apply: (inout Self) -> Void) -> Self {
        var copy = self
        apply(&copy)
        return copy
    }

    public func key(_ key: String) -> Self { with { if let key = kitNonblank(key) { $0.prefix = key } } }
    public func label(_ label: String) -> Self { with { $0.padLabel = kitNonblank(label) } }
    public func backspaceLabel(_ label: String) -> Self { with { $0.labels[.backspace] = kitNonblank(label) } }
    public func clearLabel(_ label: String) -> Self { with { $0.labels[.clear] = kitNonblank(label) } }
    public func decimalLabel(_ label: String) -> Self { with { $0.labels[.decimal] = kitNonblank(label) } }
    public func signLabel(_ label: String) -> Self { with { $0.labels[.sign] = kitNonblank(label) } }

    public func appearance(_ appearance: PadAppearance) -> Self { with { $0.padAppearance = appearance } }
    public func size(_ size: ControlSize) -> Self { with { $0.controlSize = size } }
    public func keyHeight(_ height: Float) -> Self { with { $0.height = height.isFinite && height > 0 ? height : nil } }
    public func gap(_ gap: Float) -> Self { with { if gap.isFinite && gap >= 0 { $0.spacing = gap } } }
    public func radius(_ radius: Float) -> Self {
        with { $0.cornerRadius = radius.isFinite && radius >= 0 ? radius : nil }
    }

    public func letters(_ show: Bool = true) -> Self { with { $0.showLetters = show } }
    public func decimal(_ show: Bool = true) -> Self { with { $0.input.config.allowDecimal = show } }
    public func decimalSeparator(_ separator: String) -> Self {
        with { if let value = kitNonblank(separator) { $0.input.config.decimalSeparator = value } }
    }
    public func leadingZeroOnDecimal(_ on: Bool = true) -> Self { with { $0.input.config.leadingZeroOnDecimal = on } }
    public func negative(_ show: Bool = true) -> Self { with { $0.input.config.allowNegative = show } }
    public func clearKey(_ show: Bool = true) -> Self { with { $0.showClear = show } }
    public func backspace(_ show: Bool = true) -> Self { with { $0.showBackspace = show } }
    public func routeToFocus(_ on: Bool = true) -> Self { with { $0.input.routeToFocus = on } }
    public func focusableKeys(_ on: Bool = true) -> Self { with { $0.keysFocusable = on } }
    public func pressScale(_ scale: Float) -> Self { with { $0.scaleOnPress = scale } }

    public func action(_ icon: SVGIcon? = nil, label: String) -> Self {
        with {
            if $0.actionSpec == nil { $0.actionSpec = Action(icon: icon, label: "") }
            $0.actionSpec?.icon = icon
            $0.actionSpec?.label = kitNonblank(label) ?? PadKey.action.defaultLabel
        }
    }

    public func actionVariant(_ variant: ButtonVariant) -> Self { with { $0.actionSpec?.variant = variant } }
    public func actionPlacement(_ placement: PadActionPlacement) -> Self { with { $0.actionSpec?.placement = placement } }
    public func maxLen(_ limit: Int) -> Self { with { $0.input.config.maxLen = max(limit, 0) } }
    public func haptics(_ enabled: Bool) -> Self { hapticsConfig(enabled ? .init() : .none) }
    public func hapticsConfig(_ config: NumberPadHaptics) -> Self { with { $0.input.haptics = config } }

    public func backspaceHold(_ mode: BackspaceHold) -> Self { with { $0.hold.mode = mode } }
    public func holdConfig(_ config: NumberPadHoldConfig) -> Self { with { $0.hold = config } }

    /// Poll this state on a wake using `NumberPadState.pollTx(_:)` and apply
    /// each emitted key to the same draft used by the keypad.
    public func holdState(_ state: NumberPadState, _ path: WritableKeyPath<State, NumberPadState>) -> Self {
        holdState(state, lens: .init(path))
    }

    public func holdState(_ state: NumberPadState, lens: Headless.Lens<NumberPadState>) -> Self {
        with { $0.holdLens = lens }
    }

    public func state(_ state: ControlVisualState) -> Self { with { $0.visualState = state } }
    public func disabled(_ disabled: Bool = true) -> Self {
        with {
            if disabled { $0.visualState = .disabled }
            else if $0.visualState == .disabled { $0.visualState = .rest }
        }
    }

    public func keyState(_ key: PadKey, _ state: ControlVisualState) -> Self { with { $0.states[key] = state } }
    public func disabledDigits(_ mask: [Bool]) -> Self {
        with { pad in
            for (i, disabled) in mask.prefix(10).enumerated() where disabled { pad.disabledMask[i] = true }
        }
    }
    public func disabledKeys(_ predicate: @escaping (PadKey) -> Bool) -> Self { with { $0.isDisabled = predicate } }

    public func onKeyAny(_ f: @escaping (PadKey, inout Tx) -> Void) -> Self { onKey { _, key, tx in f(key, &tx) } }
    public func onKey(_ f: @escaping (inout State, PadKey, inout Tx) -> Void) -> Self { with { $0.input.onKey = f } }
    public func onSubmit(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.input.onSubmit = f } }
    public func onChange(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        with { $0.input.onChange = f }
    }
    public func onComplete(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        with { $0.input.onComplete = f }
    }
    public func onDateChange(_ f: @escaping (inout State, DateValue?, inout Tx) -> Void) -> Self {
        with { $0.input.onDateChange = f }
    }
    public func onDateComplete(_ f: @escaping (inout State, DateValue, inout Tx) -> Void) -> Self {
        with { $0.input.onDateComplete = f }
    }
    public func onTimeChange(_ f: @escaping (inout State, TimeValue?, inout Tx) -> Void) -> Self {
        with { $0.input.onTimeChange = f }
    }
    public func onTimeComplete(_ f: @escaping (inout State, TimeValue, inout Tx) -> Void) -> Self {
        with { $0.input.onTimeComplete = f }
    }
    public func onDateTimeChange(_ f: @escaping (inout State, DateTimeValue?, inout Tx) -> Void) -> Self {
        with { $0.input.onDateTimeChange = f }
    }
    public func onDateTimeComplete(_ f: @escaping (inout State, DateTimeValue, inout Tx) -> Void) -> Self {
        with { $0.input.onDateTimeComplete = f }
    }
}
#endif
