import Foundation
import Rune
import RuneMotion

// MARK: - Draft State Machine (`controls/number_field/draft.rs`)

public enum NumberDraftState: Sendable, Equatable {
    /// Text matches the accepted value: blur has nothing to commit.
    case synced
    /// Text was edited since value last settled and reads as acceptable so far.
    case editing
    /// Text was edited into something unparseable, past configured decimals, or out of bounds.
    case invalid

    public var isInvalid: Bool { self == .invalid }

    @discardableResult
    public mutating func step(_ event: NumberDraftEvent) -> Effects<NumberDraftEffect> {
        stepNumberDraft(&self, event).map(Effects.one) ?? .none
    }
}

public enum NumberDraftEvent: Sendable, Equatable {
    case edited(invalid: Bool)
    case commitAsked(force: Bool)
    case settled
}

public enum NumberDraftEffect: Sendable, Equatable {
    case commit
}

@discardableResult
public func stepNumberDraft(_ state: inout NumberDraftState, _ event: NumberDraftEvent) -> NumberDraftEffect? {
    switch event {
    case .edited(let invalid):
        state = invalid ? .invalid : .editing
        return nil
    case .commitAsked(let force):
        if force || state != .synced {
            return .commit
        }
        return nil
    case .settled:
        state = .synced
        return nil
    }
}

// MARK: - Numeric Spec (`controls/number_field/spec.rs`)

private let numberMaxDecimals: UInt8 = 12

public enum NumberDraftKind: Sendable, Equatable {
    case empty
    case intermediate
    case number(Double)
    case invalid
}

public struct NumberCommitOutcome: Sendable, Equatable {
    /// Outer optional is non-nil when the accepted typed value changed.
    public let changed: Double??
    /// Outer optional is non-nil when commit callbacks should fire.
    public let committed: Double??
}

public func numberNormalizeZero(_ v: Double) -> Double {
    v == 0.0 ? 0.0 : v
}

public func numberRoundToDecimals(_ v: Double, _ decimals: UInt8) -> Double {
    let d = min(decimals, numberMaxDecimals)
    let factor = pow(10.0, Double(d))
    let scaled = v * factor
    guard scaled.isFinite else { return numberNormalizeZero(v) }
    return numberNormalizeZero(scaled.rounded() / factor)
}

private func formatGeneralDouble(_ v: Double) -> String {
    let clean = numberNormalizeZero(v)
    if clean.isFinite && clean.truncatingRemainder(dividingBy: 1.0) == 0.0 && abs(clean) < 1e15 {
        return String(Int64(clean))
    }
    let raw = String(clean)
    if raw.hasSuffix(".0") && !raw.contains("e") && !raw.contains("E") {
        return String(raw.dropLast(2))
    }
    return raw
}

public func numberFormat(_ v: Double, decimals: UInt8?, fixed: Bool) -> String {
    let clean = numberNormalizeZero(v)
    guard let dRaw = decimals else {
        return formatGeneralDouble(clean)
    }
    let d = min(dRaw, numberMaxDecimals)
    let rounded = numberRoundToDecimals(clean, d)
    var s = String(format: "%.*f", Int(d), rounded)
    if !fixed && d > 0 && s.contains(".") {
        while s.last == "0" { s.removeLast() }
        if s.last == "." { s.removeLast() }
    }
    return s
}

public func numberParseCommit(_ raw: String) -> Double? {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return nil }
    let body: Substring
    if s.hasPrefix("+") || s.hasPrefix("-") {
        body = s.dropFirst()
    } else {
        body = s[...]
    }
    var digits = 0
    var dots = 0
    for b in body.utf8 {
        if b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9") {
            digits += 1
        } else if b == UInt8(ascii: ".") {
            dots += 1
        } else {
            return nil
        }
    }
    guard digits > 0, dots <= 1, let parsed = Double(s), parsed.isFinite else {
        return nil
    }
    return numberNormalizeZero(parsed)
}

public func numberParseDraft(_ raw: String, decimals: UInt8?) -> NumberDraftKind {
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty {
        return .empty
    }
    if s == "-" || s == "+" {
        return .intermediate
    }
    if s == "." || s == "-." || s == "+." {
        return decimals == 0 ? .invalid : .intermediate
    }
    guard let parsed = numberParseCommit(s) else {
        return .invalid
    }
    if s.hasSuffix(".") {
        return decimals == 0 ? .invalid : .intermediate
    }
    return .number(parsed)
}

private func numberFitsDecimals(_ raw: String, decimals: UInt8?) -> Bool {
    guard let d = decimals else { return true }
    let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if d == 0 {
        return !s.contains(".")
    }
    guard let dotIdx = s.firstIndex(of: ".") else { return true }
    let frac = s[s.index(after: dotIdx)...]
    return frac.count <= Int(d)
}

private func numberDecimalPlaces(_ x: Double) -> UInt8 {
    guard x.isFinite else { return 0 }
    let s = formatGeneralDouble(abs(x))
    if let eIdx = s.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        let mant = s[..<eIdx]
        let expStr = s[s.index(after: eIdx)...]
        let exp = Int(expStr) ?? 0
        let frac: Int
        if let dotIdx = mant.firstIndex(of: ".") {
            frac = mant[mant.index(after: dotIdx)...].count
        } else {
            frac = 0
        }
        return UInt8((frac - exp).clamped(to: 0...Int(numberMaxDecimals)))
    }
    guard let dotIdx = s.firstIndex(of: ".") else { return 0 }
    return UInt8(min(s[s.index(after: dotIdx)...].count, Int(numberMaxDecimals)))
}

private func numberStepPrecision(step: Double, base: Double) -> UInt8 {
    min(max(numberDecimalPlaces(step), numberDecimalPlaces(base)), numberMaxDecimals)
}

internal func numberDecimalPlacesInternal(_ x: Double) -> UInt8 { numberDecimalPlaces(x) }

internal func numberStepPrecisionInternal(step: Double, base: Double) -> UInt8 {
    numberStepPrecision(step: step, base: base)
}

public struct NumberFieldSpec: Sendable, Equatable {
    public let min: Double?
    public let max: Double?
    public let step: Double
    public let pageStep: Double
    public let decimals: UInt8?
    public let fixedDecimals: Bool
    public let allowEmpty: Bool
    internal var separators = NumberSeparators()
    public var decimalSeparator: Character { separators.primary }
    public var alternateDecimalSeparator: Character? { separators.alternate }

    public func decimalSeparator(_ char: Character) -> Self {
        var copy = self
        copy.separators.primary = NumberSeparators.sanitized(char)
        return copy
    }
    public func alternateDecimalSeparator(_ char: Character) -> Self {
        var copy = self
        copy.separators.setAlternate(char)
        return copy
    }

    public static func normalized(
        min rawMin: Double?,
        max rawMax: Double?,
        step rawStep: Double,
        pageStep rawPageStep: Double?,
        decimals rawDecimals: UInt8?,
        fixedDecimals: Bool,
        allowEmpty: Bool
    ) -> NumberFieldSpec {
        let fMin = rawMin.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        let fMax = rawMax.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        let (lo, hi): (Double?, Double?)
        if let a = fMin, let b = fMax, a > b {
            (lo, hi) = (a, a)
        } else {
            (lo, hi) = (fMin, fMax)
        }
        let step = (rawStep.isFinite && rawStep > 0.0) ? rawStep : 1.0
        let pageStep: Double
        if let p = rawPageStep, p.isFinite, p > 0.0 {
            pageStep = p
        } else {
            let scaled = step * 10.0
            pageStep = scaled.isFinite ? scaled : step
        }
        let decimals = rawDecimals.map { Swift.min($0, numberMaxDecimals) }
        return NumberFieldSpec(
            min: lo,
            max: hi,
            step: step,
            pageStep: pageStep,
            decimals: decimals,
            fixedDecimals: fixedDecimals,
            allowEmpty: allowEmpty
        )
    }

    public var finiteBounds: (Double, Double)? {
        guard let lo = min, let hi = max, lo.isFinite, hi.isFinite, lo <= hi else { return nil }
        return (lo, hi)
    }

    public func clamp(_ v: Double) -> Double {
        var out = v
        if let lo = min { out = Swift.max(out, lo) }
        if let hi = max { out = Swift.min(out, hi) }
        return numberNormalizeZero(out)
    }

    public func inBounds(_ v: Double) -> Bool {
        let okMin = min.map { v >= $0 } ?? true
        let okMax = max.map { v <= $0 } ?? true
        return okMin && okMax
    }

    public func format(_ v: Double) -> String {
        separators.display(numberFormat(v, decimals: decimals, fixed: fixedDecimals))
    }

    public func effectiveNumber(_ state: NumberFieldState) -> Double? {
        effectiveNumberRaw(state.edit.text, state.value)
    }

    public func atMin(_ state: NumberFieldState) -> Bool {
        guard let lo = min, let cur = effectiveNumber(state) else { return false }
        return cur <= lo + 1e-12
    }

    public func atMax(_ state: NumberFieldState) -> Bool {
        guard let hi = max, let cur = effectiveNumber(state) else { return false }
        return cur >= hi - 1e-12
    }

    public func finalize(_ v: Double) -> Double {
        let rounded = decimals.map { numberRoundToDecimals(v, $0) } ?? v
        return clamp(numberNormalizeZero(rounded))
    }

    public func applyInputChange(_ state: inout NumberFieldState) -> Double?? {
        let invalid: Bool
        let changed: Double??
        let ascii = separators.ascii(state.edit.text)
        switch numberParseDraft(ascii, decimals: decimals) {
        case .empty where allowEmpty:
            state.committedText = nil
            invalid = false
            if state.value != nil {
                state.value = nil
                changed = .some(nil)
            } else {
                changed = nil
            }
        case .empty:
            invalid = true
            changed = nil
        case .intermediate:
            invalid = false
            changed = nil
        case .number(let raw):
            let v = numberNormalizeZero(raw)
            let trimmed = state.edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exact = preserved(state.value, trimmed) {
                state.value = exact
                state.committedText = trimmed
                invalid = false
                changed = nil
            } else if inBounds(v) && numberFitsDecimals(ascii, decimals: decimals) {
                let didChange = state.value != v
                state.value = v
                state.committedText = format(v)
                invalid = false
                changed = didChange ? .some(v) : nil
            } else {
                invalid = true
                changed = nil
            }
        case .invalid:
            invalid = true
            changed = nil
        }
        stepNumberDraft(&state.draft, .edited(invalid: invalid))
        return changed
    }

    // Recommitting an unchanged, rounded display must retain the exact model value.
    private func preserved(_ value: Double?, _ trimmed: String) -> Double? {
        guard let value, value.isFinite, inBounds(value), format(value) == trimmed else { return nil }
        return numberNormalizeZero(value)
    }

    private func revert(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return inBounds(value) ? numberNormalizeZero(value) : finalize(value)
    }

    public func commit(_ state: inout NumberFieldState, force: Bool) -> NumberCommitOutcome {
        guard stepNumberDraft(&state.draft, .commitAsked(force: force)) == .commit else {
            return NumberCommitOutcome(changed: nil, committed: nil)
        }
        let trimmed = state.edit.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let next: Double?
        if trimmed.isEmpty {
            next = allowEmpty ? nil : revert(state.value)
        } else if let exact = preserved(state.value, trimmed) {
            next = exact
        } else if let parsed = numberParseCommit(separators.ascii(trimmed)) {
            next = finalize(parsed)
        } else {
            next = revert(state.value)
        }

        let formatted = next.map { format($0) } ?? ""
        if state.edit.text != formatted {
            state.edit.replaceText(formatted)
        }
        let changed: Double?? = (state.value != next) ? .some(next) : nil
        state.value = next
        state.committedText = next.map { _ in formatted }
        stepNumberDraft(&state.draft, .settled)
        return NumberCommitOutcome(changed: changed, committed: .some(next))
    }

    public func stepBy(_ state: inout NumberFieldState, delta: Int) -> (changed: Double??, committed: Double?) {
        let offset: Double
        switch delta {
        case 10: offset = pageStep
        case -10: offset = -pageStep
        default: offset = Double(delta) * step
        }
        let base = effectiveNumber(state) ?? 0.0
        let raw = base + offset
        let next: Double
        if raw.isFinite {
            let prec = decimals ?? numberStepPrecision(step: abs(offset), base: base)
            next = clamp(numberRoundToDecimals(raw, prec))
        } else {
            next = clamp(base)
        }
        let formatted = format(next)
        if state.edit.text != formatted {
            state.edit.replaceText(formatted)
        }
        let changed: Double?? = (state.value != next) ? .some(next) : nil
        state.value = next
        state.committedText = formatted
        stepNumberDraft(&state.draft, .settled)
        return (changed, next)
    }

    public func setNumeric(_ state: inout NumberFieldState, target: Double) -> (changed: Double??, committed: Double?)? {
        guard target.isFinite else { return nil }
        let next = finalize(target)
        let formatted = format(next)
        if state.edit.text != formatted {
            state.edit.replaceText(formatted)
        }
        let changed: Double?? = (state.value != next) ? .some(next) : nil
        state.value = next
        state.committedText = formatted
        stepNumberDraft(&state.draft, .settled)
        return (changed, next)
    }
}

// MARK: - NumberFieldState (`rune_kit::NumberFieldState`)

/// State for an editable `NumberField`: owns the `TextEdit` buffer alongside the last
/// accepted numeric value (`Double?`, where `nil` is an empty optional field distinct from `0.0`).
public struct NumberFieldState: Sendable, Equatable {
    public var edit: TextEdit
    public internal(set) var value: Double?
    /// Exact accepted text. A codec may preserve values wider than Double or
    /// completely omit its approximate numeric projection.
    public internal(set) var committedText: String?
    /// Whether the inner editor currently has keyboard focus.
    public internal(set) var isFocused: Bool
    internal var draft: NumberDraftState
    /// Pointer scrub gesture state (`NumberFieldState::scrub`, fdb9e7c4f).
    internal var scrub: NumberScrubState = .idle
    internal var codecScrub: CodecScrubState = .idle

    /// Creates state initialized to `value`. Non-finite values become `nil`; `-0.0` normalizes to `0.0`.
    public init(_ value: Double? = nil) {
        let clean = value.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        let text = clean.map { numberFormat($0, decimals: nil, fixed: false) } ?? ""
        self.edit = TextEdit(text)
        self.value = clean
        self.committedText = clean.map { _ in text }
        self.isFocused = false
        self.draft = .synced
    }

    /// Creates an empty state (`value == nil`, distinct from `0.0`).
    public static func empty() -> NumberFieldState {
        NumberFieldState(nil)
    }

    /// Convenience accessor for integer fields: rounds `value` to `Int64`.
    public var asInt64: Int64? {
        guard let v = value, v.isFinite else { return nil }
        let r = v.rounded()
        if r >= Double(Int64.max) { return Int64.max }
        if r <= Double(Int64.min) { return Int64.min }
        return Int64(r)
    }

    /// Live text inside the editor, including editable intermediate text like `"-"` or `"1."`.
    public var text: String { edit.text }

    /// Whether the accepted value is empty (`nil`), distinct from `0.0`.
    public var isEmpty: Bool { committedText == nil && value == nil }
    public var isScrubbing: Bool { !scrub.isIdle || !codecScrub.isIdle }

    /// Whether the current draft text is unparseable, exceeds configured decimal places,
    /// or lies outside configured bounds before commit.
    public var isInvalid: Bool { draft.isInvalid }

    /// Programmatically sets the value and updates the editor text to match, clearing draft errors.
    public mutating func setValue(_ newValue: Double?) {
        let clean = newValue.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        let formatted = clean.map { numberFormat($0, decimals: nil, fixed: false) } ?? ""
        setValueFormatted(clean, text: formatted)
    }

    /// Programmatically sets the value alongside explicit formatted display text.
    public mutating func setValueFormatted(_ newValue: Double?, text: String) {
        self.value = newValue.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        committedText = value != nil || !text.isEmpty ? text : nil
        if !numberTextMatches(edit.text, text) {
            edit.replaceText(text)
        }
        stepNumberDraft(&draft, .settled)
    }
}

// MARK: - NumberField (`rune_kit::NumberField`)

/// Editable numeric input (`role="spinbutton"`) styled with `Kit.fieldMetrics()`
/// (`controls/number_field/mod.rs`).
public struct NumberField<State> {
    public var key: String?
    public var snapshot: NumberFieldState
    public var stateKeyPath: WritableKeyPath<State, NumberFieldState>?
    internal var lensOverride: NumberFieldLens?
    internal var controlled: ControlledNumber?
    internal var codecValue: (any NumberFieldCodec)?
    internal var separatorValues = NumberSeparators()
    internal var selectAllOnFocusValue: Bool?
    internal var caretStyleValue: CaretStyle?
    internal var autofocusValue = false
    internal var slots: [NumberFieldPart: El<State>] = [:]
    internal var onChangeTextCallback: ((inout State, String?, inout Tx) -> Void)?
    internal var onCommitTextCallback: ((inout State, String?, inout Tx) -> Void)?
    internal var onScrubTextCallback: ((inout State, String?, ScrubPhase, inout Tx) -> Void)?
    public var minValue: Double?
    public var maxValue: Double?
    public var stepValue: Double = 1.0
    public var pageStepValue: Double?
    public var decimalsValue: UInt8?
    public var usesFixedDecimals: Bool = false
    public var allowsEmpty: Bool = true
    public var labelText: String?
    public var descriptionText: String?
    public var placeholderText: String = ""
    public var prefixText: String?
    public var suffixText: String?
    public var showsStepper: Bool = false
    public var scrubEnabled: Bool = false
    public var scrubsWholeField: Bool = false
    public var scrubRateValue: Float = numberDefaultScrubRate
    public var isLarge: Bool = false
    public var styleOverride: TextStyle?
    public var heightOverride: Float?
    public var widthOverride: Float? = 160.0
    public var isPlain: Bool = false
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var caretColorValue: Color?
    public var caretBlinkEnabled: Bool?
    public var selectionColorValue: Color?
    public var selectionStyleValue: SelectionStyle?
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, Double?, inout Tx) -> Void)?
    public var onCommitHandler: ((inout State, Double?, inout Tx) -> Void)?
    public var onScrubHandler: ((inout State, Double, ScrubPhase, inout Tx) -> Void)?
    public var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?

    /// Creates a number field displaying `state`, optionally bound to `stateKeyPath`.
    public init(
        key: String? = nil,
        _ state: NumberFieldState,
        _ stateKeyPath: WritableKeyPath<State, NumberFieldState>? = nil
    ) {
        self.key = key
        self.snapshot = state
        self.stateKeyPath = stateKeyPath
    }

    /// Creates a number field bound to `stateKeyPath`, snapshotting its current value from `appState`.
    public init(
        key: String? = nil,
        _ stateKeyPath: WritableKeyPath<State, NumberFieldState>,
        in appState: State
    ) {
        self.key = key
        self.snapshot = appState[keyPath: stateKeyPath]
        self.stateKeyPath = stateKeyPath
    }

    public func min(_ min: Double) -> NumberField<State> {
        var copy = self; copy.minValue = min; return copy
    }

    public func max(_ max: Double) -> NumberField<State> {
        var copy = self; copy.maxValue = max; return copy
    }

    public func range(_ range: ClosedRange<Double>) -> NumberField<State> {
        var copy = self
        copy.minValue = range.lowerBound
        copy.maxValue = range.upperBound
        return copy
    }

    public func step(_ step: Double) -> NumberField<State> {
        var copy = self; copy.stepValue = step; return copy
    }

    public func pageStep(_ step: Double) -> NumberField<State> {
        var copy = self; copy.pageStepValue = step; return copy
    }

    public func decimals(_ decimals: UInt8) -> NumberField<State> {
        var copy = self; copy.decimalsValue = decimals; return copy
    }

    public func integer() -> NumberField<State> {
        decimals(0)
    }

    public func fixedDecimals(_ fixed: Bool = true) -> NumberField<State> {
        var copy = self; copy.usesFixedDecimals = fixed; return copy
    }

    public func allowEmpty(_ allow: Bool) -> NumberField<State> {
        var copy = self; copy.allowsEmpty = allow; return copy
    }

    public func placeholder(_ placeholder: String) -> NumberField<State> {
        var copy = self; copy.placeholderText = placeholder; return copy
    }

    public func prefix(_ prefix: String) -> NumberField<State> {
        var copy = self; copy.prefixText = prefix; return copy
    }

    public func suffix(_ suffix: String) -> NumberField<State> {
        var copy = self; copy.suffixText = suffix; return copy
    }

    public func stepper(_ show: Bool = true) -> NumberField<State> {
        var copy = self; copy.showsStepper = show; return copy
    }

    /// Enables sideways pointer scrubbing (`NumberField::scrub`, fdb9e7c4f). With a `prefix`, the
    /// prefix is the drag handle; without one (or with `scrubWholeField(true)`) the whole
    /// unfocused field scrubs, and a click without movement focuses it for typing. Shift drags
    /// 10x faster and Alt 0.1x; Escape cancels and restores the starting value.
    public func scrub(_ enabled: Bool = true) -> NumberField<State> {
        var copy = self; copy.scrubEnabled = enabled; return copy
    }

    /// Scrubs from anywhere on the unfocused field even when a prefix is set
    /// (`NumberField::scrub_whole_field`).
    public func scrubWholeField(_ whole: Bool = true) -> NumberField<State> {
        var copy = self; copy.scrubsWholeField = whole; return copy
    }

    /// Horizontal pointer travel in points for one `step` while scrubbing (default 4;
    /// non-finite or non-positive values fall back to the default) (`NumberField::scrub_rate`).
    public func scrubRate(_ pointsPerStep: Float) -> NumberField<State> {
        var copy = self; copy.scrubRateValue = pointsPerStep; return copy
    }

    /// Reports each scrub phase with the scrubbed value (`NumberField::on_scrub`). When unset,
    /// scrubbing falls back to `onChange` during the drag and `onCommit` once on release.
    public func onScrub(_ f: @escaping (inout State, Double, ScrubPhase, inout Tx) -> Void) -> NumberField<State> {
        var copy = self; copy.onScrubHandler = f; return copy
    }

    public func label(_ label: String) -> NumberField<State> {
        var copy = self; copy.labelText = label; return copy
    }

    public func description(_ description: String) -> NumberField<State> {
        var copy = self; copy.descriptionText = description; return copy
    }

    public func large(_ on: Bool = true) -> NumberField<State> {
        var copy = self; copy.isLarge = on; return copy
    }

    public func textStyle(_ style: TextStyle) -> NumberField<State> {
        var copy = self; copy.styleOverride = style; return copy
    }

    public func height(_ points: Float) -> NumberField<State> {
        var copy = self; copy.heightOverride = Swift.max(1.0, points); return copy
    }

    public func width(_ width: Float?) -> NumberField<State> {
        var copy = self; copy.widthOverride = width; return copy
    }

    public func plain(_ on: Bool = true) -> NumberField<State> {
        var copy = self; copy.isPlain = on; return copy
    }

    public func invalid(_ invalid: Bool = true) -> NumberField<State> {
        var copy = self; copy.isInvalid = invalid; return copy
    }

    public func readOnly(_ readOnly: Bool = true) -> NumberField<State> {
        var copy = self; copy.isReadOnly = readOnly; return copy
    }

    /// Overrides the insertion caret colour, keeping the kit's selection highlight (`El.caretColor`).
    public func caretColor(_ color: Color) -> NumberField<State> {
        var copy = self; copy.caretColorValue = color; return copy
    }

    /// Whether the insertion caret blinks while focused (`El.caretBlink`). On by default.
    public func caretBlink(_ on: Bool) -> NumberField<State> {
        var copy = self; copy.caretBlinkEnabled = on; return copy
    }

    /// Overrides the text selection highlight colour, keeping the caret colour (`El.selectionColor`).
    public func selectionColor(_ color: Color) -> NumberField<State> {
        var copy = self; copy.selectionColorValue = color; return copy
    }

    /// Active and inactive selection highlight and glyph ink (`El.selectionStyle`).
    /// Takes precedence over `selectionColor(_:)`.
    public func selectionStyle(_ style: SelectionStyle) -> NumberField<State> {
        var copy = self; copy.selectionStyleValue = style; return copy
    }

    public func state(_ s: ControlVisualState) -> NumberField<State> {
        var copy = self; copy.visualState = s; return copy
    }

    public func disabled(_ d: Bool = true) -> NumberField<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        else if copy.visualState == .disabled { copy.visualState = .rest }
        return copy
    }

    /// Binds this field to its `NumberFieldState` in `State`.
    public func onEdit(_ stateKeyPath: WritableKeyPath<State, NumberFieldState>) -> NumberField<State> {
        var copy = self
        copy.stateKeyPath = stateKeyPath
        copy.lensOverride = nil
        return copy
    }

    public func onChange(_ f: @escaping (inout State, Double?) -> Void) -> NumberField<State> {
        onChangeTx { s, v, _ in f(&s, v) }
    }

    public func onChangeTx(_ f: @escaping (inout State, Double?, inout Tx) -> Void) -> NumberField<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    public func onCommit(_ f: @escaping (inout State, Double?) -> Void) -> NumberField<State> {
        onCommitTx { s, v, _ in f(&s, v) }
    }

    public func onCommitTx(_ f: @escaping (inout State, Double?, inout Tx) -> Void) -> NumberField<State> {
        var copy = self; copy.onCommitHandler = f; return copy
    }

    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> NumberField<State> {
        var copy = self; copy.onFocusChangeHandler = f; return copy
    }

    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> NumberField<State> {
        var copy = self; copy.onKeyHandler = f; return copy
    }

    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let wire = wiring()
        let disabled = wire.isDisabled
        let showInvalid = wire.isInvalid
        let red = showInvalid && (k.invalidText || isPlain)
        let ink = red ? c.danger.fg : c.textBase
        let hint = red ? c.danger.fg : k.fieldPlaceholderColor()
        let style = styleOverride ?? k.ty.uiCompact
        let m = k.fieldMetrics()
        let base: Float = isLarge ? m.largeHeight : m.height
        let linePx = style.resolvedLineHeight
        let height = heightOverride.map { Swift.max($0, linePx) } ?? Swift.max(base, linePx + 12.0)

        let inputKey = wire.inputKey
        var field: El<State>
        if wire.isBound {
            field = wire.defaultInput()
        } else {
            // Keep the static preview path for unbound Swift stories.
            let value = wire.displayEdit.text
            field = text(value.isEmpty ? placeholderText : value)
                .key(inputKey)
                .focusable(!disabled)
        }

        field = field
            .singleLine()
            .role(.spinbutton)
            .grow(1.0)
            .shrink(1.0)
            .minW(0.0)
            .font(style)
            .noWrap()
            .color(wire.displayEdit.text.isEmpty && !wire.isBound ? hint : ink)
            .richStyle(kitRichStyle(k))
            .placeholder(placeholderText, color: hint)
            .caret(ink, selection: k.selection())
            .invalid(showInvalid)
            .readOnly(isReadOnly)
            .focusRing(0, offset: 0, .transparent)
        if let caretColorValue {
            field = field.caretColor(caretColorValue)
        }
        if let caretBlinkEnabled {
            field = field.caretBlink(caretBlinkEnabled)
        }
        if let selectionColorValue {
            field = field.selectionColor(selectionColorValue)
        }
        if let selectionStyleValue {
            field = field.selectionStyle(selectionStyleValue)
        }

        if let caretStyleValue { field = field.caretStyle(caretStyleValue) }
        if autofocusValue { field = field.autofocus() }
        field = wire.bindInput(field.description(""))

        let hasPrefix = !(prefixText ?? "").isEmpty
        let scrubActive = wire.scrubActive
        let wholeFieldScrub = scrubActive && (scrubsWholeField || !hasPrefix)
        let prefixScrub = scrubActive && hasPrefix
        let fieldFocused = snapshot.isFocused || (cx?.isFocused(inputKey) ?? false)
        var valueRow: El<State> = row()
            .key("value")
            .grow(1.0)
            .shrink(1.0)
            .minW(0.0)
            .gap(6.0)
            .centerY()
            .clipRounded(0.0)
        if let prefixText, !prefixText.isEmpty {
            var prefixEl: El<State> = el()
                .key("prefix")
                .pl(m.paddingX)
                .center()
                .child(text(prefixText).font(style).color(c.textMuted))
                .a11yHidden()
            if prefixScrub {
                prefixEl = wire.bindScrub(prefixEl.hFull())
            }
            valueRow = valueRow.child(prefixEl)
        } else {
            valueRow = valueRow.child(el().w(Swift.max(0.0, m.paddingX - 6.0)))
        }
        valueRow = valueRow.child(field)
        if wholeFieldScrub && !fieldFocused {
            valueRow = valueRow.child(wire.bindScrub(
                el()
                    .key("scrub")
                    // This transparent hit target cedes its entire area to the
                    // editor when focused. It has no visual exit to animate.
                    .transition(.none)
                    .pin(top: 0, right: 0, bottom: 0, left: 0)
                    .a11yHidden()
            ))
        }

        let pr: Float = showsStepper ? 4.0 : m.paddingX
        var boxEl: El<State> = row()
            .role(.textInput)
            .h(height)
            .pr(pr)
            .gap(6.0)
            .child(valueRow)
        if let key {
            boxEl = boxEl.key(key)
        }
        if let widthOverride {
            boxEl = boxEl.w(widthOverride)
        } else {
            boxEl = boxEl.wFull()
        }

        if let suffixText, !suffixText.isEmpty {
            if wholeFieldScrub && !fieldFocused {
                boxEl = boxEl.child(wire.bindScrub(
                    el()
                        .key("suffix")
                        .hFull()
                        .center()
                        .child(text(suffixText).font(style).color(c.textMuted))
                        .a11yHidden()
                ))
            } else {
                boxEl = boxEl.child(
                    text(suffixText)
                        .key("suffix")
                        .font(style)
                        .color(c.textMuted)
                        .alignSelf(.center)
                        .a11yHidden()
                )
            }
        }

        if showsStepper {
            let btnSide = (height - 8.0).clamped(to: 18.0...24.0)
            let iconSide = (btnSide - 6.0).clamped(to: 12.0...16.0)
            let decDisabled = wire.decrementDisabled
            let incDisabled = wire.incrementDisabled

            func stepButton(
                btnKey: String,
                label: String,
                glyph: SVGIcon,
                isDisabled: Bool,
                delta: Int
            ) -> El<State> {
                let iconColor = isDisabled ? c.iconFaint : c.iconMuted
                var b: El<State> = row()
                    .key(btnKey)
                    .role(.button)
                    .label(label)
                    .size(btnSide, btnSide)
                    .center()
                    .rounded(k.radius.sm)
                    .child(icon(glyph, size: iconSide).color(iconColor))
                    .disabled(isDisabled)
                if !isDisabled { b = k.interactive(b.hit(true)) }
                return wire.bindStepper(b, label: label, delta: delta, disabled: isDisabled)
            }

            let dec = stepButton(
                btnKey: "decrement",
                label: "Decrement",
                glyph: KitIcons.minus,
                isDisabled: decDisabled,
                delta: -1
            )
            let inc = stepButton(
                btnKey: "increment",
                label: "Increment",
                glyph: KitIcons.plus,
                isDisabled: incDisabled,
                delta: 1
            )
            boxEl = boxEl.child(row().key("stepper").gap(2.0).alignSelf(.center).centerY().child(dec).child(inc))
        }

        if !disabled, wire.isBound, !scrubActive {
            boxEl = boxEl.onPointerDown { _, _, tx in tx.focus(inputKey) }
        }
        boxEl = wire.bindScrubObserver(boxEl)

        let focused = fieldFocused && !disabled
        return applyFieldShell(k, boxEl, plain: isPlain, state: visualState, invalid: showInvalid, focused: focused)
    }
}
