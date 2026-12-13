import Rune

/// The separators between a field's time segments.
public enum TimeSeparator: Sendable, Hashable {
    case colon, space
}

/// The original field state and validated, formatted value for one slot.
/// The rendered element receives the semantic attributes and event handlers
/// after the visual slot is built.
public struct SegmentState<Segment: Hashable & Sendable>: Sendable, Equatable {
    public let segment: Segment
    public let key: String
    public let label: String
    public let display: String
    public let placeholder: Bool
    public let active: Bool
    public let invalid: Bool
    public let readOnly: Bool
    public let disabled: Bool
    public let range: SegmentRange?
    public let a11yValue: String
}

public struct PickerButtonState: Sendable, Equatable {
    public let key: String
    public let open: Bool
    public let disabled: Bool
    public let controls: String?
}

protocol FieldSegment: Hashable, Sendable {
    var keySuffix: String { get }
    var label: String { get }
    func label(with labels: DateLabels) -> String
    var supportsSetValue: Bool { get }
    func advances(on text: String) -> Bool
}

extension TimeSegment: FieldSegment {
    func label(with labels: DateLabels) -> String { labels.timeSegmentLabel(self) }
    var supportsSetValue: Bool { self != .period }
    func advances(on text: String) -> Bool { text == ":" }
}

extension DateSegment: FieldSegment {
    func label(with labels: DateLabels) -> String { labels.dateSegmentLabel(self) }
    var supportsSetValue: Bool { true }
    func advances(on text: String) -> Bool { text == "-" || text == "/" || text == "." }
}

extension DateTimeSegment: FieldSegment {
    func label(with labels: DateLabels) -> String { labels.dateTimeSegmentLabel(self) }
    var supportsSetValue: Bool { self != .time(.period) }
    func advances(on text: String) -> Bool {
        switch self {
        case .date: text == "-" || text == "/" || text == " "
        case .time: text == ":"
        }
    }
}

typealias SegmentDigitBounds = (digits: UInt8, min: UInt32, max: UInt32, zeroToMax: Bool)
typealias FieldCommit<Value> = (changed: Value??, committed: Value?)

/// Numeric editing and validation vary by field. Event routing, stepping,
/// focus transitions and change-versus-commit notifications are shared.
protocol SegmentEditor {
    associatedtype Segment: FieldSegment
    associatedtype Value
    associatedtype Spec
    var phase: SegmentEditPhase<Segment> { get set }
    static func segments(_ spec: Spec) -> [Segment]
    func digitBounds(_ segment: Segment, _ spec: Spec) -> SegmentDigitBounds?
    mutating func applyDigit(_ value: UInt32, to segment: Segment, _ spec: Spec)
    mutating func clear(_ segment: Segment, _ spec: Spec)
    mutating func period(_ text: String, _ spec: Spec) -> Bool
    mutating func syncAfterEdit(_ spec: Spec) -> Value??
    mutating func commit(_ spec: Spec) -> FieldCommit<Value>
    mutating func applyStepAndClamp(_ segment: Segment, _ delta: Int32, _ spec: Spec) -> FieldCommit<Value>
    mutating func applyLimitAndClamp(_ segment: Segment, toMax: Bool, _ spec: Spec) -> FieldCommit<Value>
    mutating func applyA11ySet(_ segment: Segment, _ target: Double, _ spec: Spec) -> FieldCommit<Value>?
}

extension SegmentEditor {
    mutating func typeDigit(_ digit: UInt32, in segment: Segment, _ spec: Spec) -> (Value??, Bool)? {
        guard let bounds = digitBounds(segment, spec) else { return nil }
        let event = SegmentEditEvent.digit(segment: segment, digit: digit, maxDigits: bounds.digits,
                                           min: bounds.min, max: bounds.max, zeroToMax: bounds.zeroToMax)
        for effect in stepSegmentPhase(&phase, event) {
            if case let .applyDigit(target, value, advance) = effect {
                applyDigit(value, to: target, spec)
                return (syncAfterEdit(spec), advance)
            }
        }
        return (nil, false)
    }
}

struct SegmentFieldWiring<State, Model: SegmentEditor> {
    typealias Segment = Model.Segment
    typealias Value = Model.Value
    let lens: Headless.Lens<Model>
    let onChange: ((inout State, Value?, inout Tx) -> Void)?
    let onCommit: ((inout State, Value?, inout Tx) -> Void)?
    let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?
    let spec: Model.Spec
    let prefix: String
    let readOnly: Bool
    var altDown: ((inout State, inout Tx) -> Void)?

    private func notify(_ state: inout State, _ tx: inout Tx, _ result: FieldCommit<Value>) {
        if let changed = result.changed { onChange?(&state, changed, &tx) }
        onCommit?(&state, result.committed, &tx)
    }

    func bindContainer(_ element: El<State>, onFocusChange: ((inout State, Bool, inout Tx) -> Void)?) -> El<State> {
        let first = Model.segments(spec)[0]
        return element.hit().onPress { state, tx in
            let target = lens.value(state).phase.activeSegment ?? first
            tx.focus(segKey(prefix, target.keySuffix), focusVisible: false)
        }.role(.group).onFocusWithinChange { state, within, tx in
            if !within {
                let committed: FieldCommit<Value>? = lens.update(&state) { field in
                    let effects = stepSegmentPhase(&field.phase, .fieldBlurred)
                    return !readOnly && !effects.isEmpty ? field.commit(spec) : nil
                }
                if let committed { notify(&state, &tx, committed) }
            }
            onFocusChange?(&state, within, &tx)
        }
    }

    func bindSegment(_ element: El<State>, _ segment: Segment) -> El<State> {
        var result = element.onFocusChange { state, focused, _ in
            lens.update(&state) { field in
                let event = focused ? SegmentEditEvent.segmentFocused(segment) : .segmentBlurred(segment)
                stepSegmentPhase(&field.phase, event)
            }
        }.onKey { state, event, tx in
            if onKey?(&state, event, &tx) == true { return true }
            return handle(&state, event, &tx, segment)
        }
        guard !readOnly else { return result }
        result = result.onStep { state, delta, tx in
            let effect = lens.update(&state) { $0.applyStepAndClamp(segment, Int32(clamping: delta), spec) }
            notify(&state, &tx, effect)
        }.onStepLimit { state, toMax, tx in
            let effect = lens.update(&state) { $0.applyLimitAndClamp(segment, toMax: toMax, spec) }
            notify(&state, &tx, effect)
        }
        if segment.supportsSetValue {
            result = result.onSetValue { state, target, tx in
                if let effect = lens.update(&state, { $0.applyA11ySet(segment, target, spec) }) {
                    notify(&state, &tx, effect)
                }
            }
        }
        return result
    }

    private func handle(_ state: inout State, _ event: KeyEvent, _ tx: inout Tx, _ segment: Segment) -> Bool {
        let mods = event.mods
        if mods.alt && !mods.cmd && !mods.ctrl && !mods.logo && event.key == .arrowDown {
            guard !readOnly, let altDown else { return false }
            altDown(&state, &tx)
            return true
        }
        guard !timeFieldHasCommandMods(mods) else { return false }
        func move(_ delta: Int) {
            if let next = segmentNeighbor(Model.segments(spec), segment, delta) {
                tx.focus(segKey(prefix, next.keySuffix), focusVisible: true)
            }
        }
        switch event.key {
        case .arrowLeft, .arrowRight:
            move((event.key == .arrowRight) != (tx.keyDirection() == .rtl) ? 1 : -1)
        case .arrowUp, .arrowDown, .pageUp, .pageDown:
            if readOnly { return true }
            let delta: Int32
            switch event.key {
            case .arrowUp: delta = 1
            case .arrowDown: delta = -1
            case .pageUp: delta = 10
            default: delta = -10
            }
            let effect = lens.update(&state) { $0.applyStepAndClamp(segment, delta, spec) }
            notify(&state, &tx, effect)
        case .home, .end:
            if readOnly { return true }
            let effect = lens.update(&state) { $0.applyLimitAndClamp(segment, toMax: event.key == .end, spec) }
            notify(&state, &tx, effect)
        case .backspace, .delete:
            if readOnly { return true }
            let result = lens.update(&state) { field in
                stepSegmentPhase(&field.phase, .settled(segment))
                field.clear(segment, spec)
                return field.syncAfterEdit(spec)
            }
            if let result { onChange?(&state, result, &tx) }
        case .enter:
            guard !readOnly else { return false }
            let result = lens.update(&state) { $0.commit(spec) }
            notify(&state, &tx, result)
        case .text, .space:
            // Swift delivers a hardware space separately from a text event.
            let text = timeFieldKeyText(event.key) ?? ""
            if segment.advances(on: text) { move(1); return true }
            guard !readOnly else { return false }
            if !segment.supportsSetValue {
                let result: (Bool, Value??) = lens.update(&state) { field in
                    guard field.period(text, spec) else { return (false, nil) }
                    stepSegmentPhase(&field.phase, .settled(segment))
                    return (true, field.syncAfterEdit(spec))
                }
                if let changed = result.1 { onChange?(&state, changed, &tx) }
                return result.0
            }
            guard text.utf8.count == 1, let byte = text.utf8.first, (48...57).contains(byte) else { return false }
            guard let (changed, advance) = lens.update(&state, {
                $0.typeDigit(UInt32(byte - 48), in: segment, spec)
            }) else { return false }
            if let changed { onChange?(&state, changed, &tx) }
            if advance { move(1) }
        default: return false
        }
        return true
    }
}

public extension Headless {
    typealias DateField<State> = RuneKit.DateField<State>
    typealias TimeField<State> = RuneKit.TimeField<State>
    typealias DateTimeField<State> = RuneKit.DateTimeField<State>
}
