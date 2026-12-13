import Rune

/// The styled control and custom slots share the same numeric reducers and
/// bindings. The zero-argument build method composes only the requested slots.
public extension Headless {
    typealias NumberField<State> = RuneKit.NumberField<State>
}

public typealias NumberFieldValueHandler = EventHandler<Double?, Void>
public typealias NumberFieldTextHandler = EventHandler<String?, Void>
public typealias NumberFieldScrubHandler = PairEventHandler<Double, ScrubPhase, Void>
public typealias NumberFieldScrubTextHandler = PairEventHandler<String?, ScrubPhase, Void>

/// A reusable binding to an entire number editor, including its accepted value,
/// exact text, draft and any active scrub.
public final class NumberFieldLens {
    public typealias Read = (inout StateAccess) -> NumberFieldState
    public typealias Write = (inout StateAccess, NumberFieldState) -> Void
    private let read: Read
    private let write: Write

    private init(read: @escaping Read, write: @escaping Write) {
        self.read = read
        self.write = write
    }

    public convenience init<S>(
        get: @escaping (S) -> NumberFieldState, set: @escaping (inout S, NumberFieldState) -> Void
    ) {
        self.init(read: { $0.downcast(S.self) { get($0) } }, write: { state, field in
            state.downcast(S.self) { set(&$0, field) }
        })
    }

    public convenience init<S>(_ key: WritableKeyPath<S, NumberFieldState>) {
        self.init(get: { (s: S) in s[keyPath: key] }, set: { $0[keyPath: key] = $1 })
    }

    public static func new<S>(_ key: WritableKeyPath<S, NumberFieldState>) -> NumberFieldLens {
        NumberFieldLens(key)
    }

    public static func fromErased(get: @escaping Read, set: @escaping Write) -> NumberFieldLens {
        NumberFieldLens(read: get, write: set)
    }

    public func ptrEq(_ other: NumberFieldLens) -> Bool { self === other }
    public func call(_ access: inout StateAccess) -> NumberFieldState { read(&access) }

    @discardableResult
    public func call<Result>(
        _ access: inout StateAccess, _ body: (inout NumberFieldState) throws -> Result
    ) rethrows -> Result {
        var field = read(&access)
        defer { write(&access, field) }
        return try body(&field)
    }

    public func toEditLens() -> EditLens {
        .fromErased(get: { self.read(&$0).edit }, set: { state, edit in
            self.call(&state) { $0.edit = edit }
        })
    }

    internal func value<S>(_ state: S) -> NumberFieldState {
        var copy = state
        return StateAccess.one(&copy, read)
    }

    @discardableResult
    internal func update<S, Result>(_ state: inout S, _ body: (inout NumberFieldState) -> Result) -> Result {
        StateAccess.one(&state) { call(&$0, body) }
    }
}

internal enum NumberFieldPart: Hashable {
    case input, scrubTarget, decrementButton, incrementButton, container
}

internal enum ControlledNumber {
    case value(Double?)
    case text(String?)

    /// Controlled values are authoritative only while the editor is idle.
    /// Matching values preserve selection, history and editor storage.
    func synchronize(_ field: inout NumberFieldState, spec: NumberFieldSpec, codec: (any NumberFieldCodec)?) {
        guard !field.isFocused, !field.isScrubbing else { return }
        let text: String?
        let value: Double?
        switch self {
        case let .value(raw):
            let finite = raw.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
            if let codec {
                text = finite.map { codec.fromDouble($0) ?? spec.format($0) }.flatMap { $0.isEmpty ? nil : $0 }
                value = projectedNumber(codec, text)
            } else {
                text = finite.map(spec.format)
                value = finite
            }
        case let .text(raw):
            text = raw.flatMap { $0.isEmpty ? nil : $0 }
            if let codec { value = projectedNumber(codec, text) }
            else { value = text.flatMap { spec.effectiveNumberRaw($0, nil) } }
        }
        guard field.value != value || field.draft != .synced ||
              !numberTextMatches(field.committedText, text) ||
              !numberTextMatches(field.edit.text, text ?? "") else { return }
        if case .value = self, codec == nil {
            field.setValueFormatted(value, text: text ?? "")
        } else {
            field.setCommittedText(text, approxValue: value)
        }
    }
}

public extension NumberField {
    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }

    static func new(_ state: NumberFieldState) -> Self { Self(state) }
    func state() -> NumberFieldState { snapshot }
    func codec(_ codec: any NumberFieldCodec) -> Self { with { $0.codecValue = codec } }
    func codecShared(_ codec: any NumberFieldCodec) -> Self { self.codec(codec) }
    func decimalSeparator(_ separator: Character) -> Self {
        with { $0.separatorValues.primary = NumberSeparators.sanitized(separator) }
    }
    func alternateDecimalSeparator(_ separator: Character) -> Self {
        with { $0.separatorValues.setAlternate(separator) }
    }
    func controlledValue(_ value: Double?) -> Self { with { $0.controlled = .value(value) } }
    func controlledText(_ value: String?) -> Self { with { $0.controlled = .text(value) } }
    func selectAllOnFocus(_ on: Bool = true) -> Self { with { $0.selectAllOnFocusValue = on } }
    func caretStyle(_ style: CaretStyle) -> Self { with { $0.caretStyleValue = style } }
    func autofocus(_ on: Bool = true) -> Self { with { $0.autofocusValue = on } }

    func input(_ element: El<State>) -> Self { with { $0.slots[.input] = element } }
    func scrubTarget(_ element: El<State>) -> Self { with { $0.slots[.scrubTarget] = element } }
    func decrementButton(_ element: El<State>) -> Self { with { $0.slots[.decrementButton] = element } }
    func incrementButton(_ element: El<State>) -> Self { with { $0.slots[.incrementButton] = element } }
    func container(_ element: El<State>) -> Self { with { $0.slots[.container] = element } }

    func onEditLens(_ lens: NumberFieldLens) -> Self {
        with { $0.lensOverride = lens; $0.stateKeyPath = nil }
    }
    func onChangeHandler(_ handler: NumberFieldValueHandler) -> Self { onChangeTx(handler.call) }
    func onCommitHandler(_ handler: NumberFieldValueHandler) -> Self { onCommitTx(handler.call) }
    func onScrubHandler(_ handler: NumberFieldScrubHandler) -> Self {
        onScrub { handler.call(&$0, $1, $2, &$3) }
    }
    func onKeyHandler(_ handler: KeyHandler) -> Self { onKey(handler.call) }
    func onFocusChangeHandler(_ handler: BoolHandler) -> Self { onFocusChange(handler.call) }

    func onChangeText(_ f: @escaping (inout State, String?) -> Void) -> Self {
        onChangeTextTx { s, value, _ in f(&s, value) }
    }
    func onChangeTextTx(_ f: @escaping (inout State, String?, inout Tx) -> Void) -> Self {
        with { $0.onChangeTextCallback = f }
    }
    func onChangeTextHandler(_ handler: NumberFieldTextHandler) -> Self { onChangeTextTx(handler.call) }
    func onCommitText(_ f: @escaping (inout State, String?) -> Void) -> Self {
        onCommitTextTx { s, value, _ in f(&s, value) }
    }
    func onCommitTextTx(_ f: @escaping (inout State, String?, inout Tx) -> Void) -> Self {
        with { $0.onCommitTextCallback = f }
    }
    func onCommitTextHandler(_ handler: NumberFieldTextHandler) -> Self { onCommitTextTx(handler.call) }
    func onScrubText(_ f: @escaping (inout State, String?, ScrubPhase, inout Tx) -> Void) -> Self {
        with { $0.onScrubTextCallback = f }
    }
    func onScrubTextHandler(_ handler: NumberFieldScrubTextHandler) -> Self {
        onScrubText { handler.call(&$0, $1, $2, &$3) }
    }

    func spec() -> NumberFieldSpec {
        var spec = NumberFieldSpec.normalized(
            min: minValue, max: maxValue, step: stepValue, pageStep: pageStepValue,
            decimals: decimalsValue, fixedDecimals: usesFixedDecimals, allowEmpty: allowsEmpty
        )
        spec.separators = separatorValues
        return spec
    }

    func wiring() -> NumberFieldWiring<State> { NumberFieldWiring(self) }

    func build() -> El<State> {
        let wire = wiring()
        let input = wire.bindInput(slots[.input] ?? wire.defaultInput())
        guard slots.keys.contains(where: { $0 != .input }) else {
            return wire.bindScrubObserver(input)
        }
        var root = slots[.container] ?? row()
        if let target = slots[.scrubTarget] { root = root.child(wire.bindScrub(target)) }
        root = root.child(input)
        if let button = slots[.decrementButton] { root = root.child(wire.bindDecrement(button)) }
        if let button = slots[.incrementButton] { root = root.child(wire.bindIncrement(button)) }
        return wire.bindScrubObserver(root)
    }
}
