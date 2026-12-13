import Rune

private enum NumberFieldAction {
    case edit, commit(force: Bool), step(Int), set(Double)
}

/// Immutable bindings for a spin button. Bind individual elements when the
/// control needs custom geometry, or use the default headless composition.
public final class NumberFieldWiring<State> {
    public let spec: NumberFieldSpec
    public let displayEdit: TextEdit
    public let isDisabled: Bool
    public let isReadOnly: Bool
    public let isInvalid: Bool
    public let decrementDisabled: Bool
    public let incrementDisabled: Bool
    public let scrubActive: Bool
    public let scrubRate: Float
    public let inputKey: String
    public var hasCodec: Bool { codec != nil }
    public var isBound: Bool { lens != nil }

    private let codec: (any NumberFieldCodec)?
    private let controlled: ControlledNumber?
    private let selectAllOnFocus: Bool?
    private let value: Double?
    private let bounds: (Double, Double)?
    private let step: Double?
    private let label: String?
    private let description: String?
    private let lens: NumberFieldLens?
    private let onChange: ((inout State, Double?, inout Tx) -> Void)?
    private let onChangeText: ((inout State, String?, inout Tx) -> Void)?
    private let onCommit: ((inout State, Double?, inout Tx) -> Void)?
    private let onCommitText: ((inout State, String?, inout Tx) -> Void)?
    private let onScrub: ((inout State, Double, ScrubPhase, inout Tx) -> Void)?
    private let onScrubText: ((inout State, String?, ScrubPhase, inout Tx) -> Void)?
    private let onFocusChange: ((inout State, Bool, inout Tx) -> Void)?
    private let onKey: ((inout State, KeyEvent, inout Tx) -> Bool)?

    internal init(_ field: NumberField<State>) {
        spec = field.spec()
        codec = field.codecValue
        controlled = field.controlled
        selectAllOnFocus = field.selectAllOnFocusValue
        var model = field.snapshot
        controlled?.synchronize(&model, spec: spec, codec: codec)
        displayEdit = model.edit
        lens = field.lensOverride ?? field.stateKeyPath.map(NumberFieldLens.init)
        inputKey = field.slots[.input]?.keyId ?? field.key.map { "\($0)-input" } ?? "input"
        label = [field.labelText, field.placeholderText].compactMap { $0 }.first { !$0.isEmpty }
        description = field.descriptionText
        isDisabled = field.visualState == .disabled
        isReadOnly = field.isReadOnly
        isInvalid = !isDisabled && (field.isInvalid || model.isInvalid)
        if let codec {
            let effective = effectiveCodecText(codec, model)
            value = projectedNumber(codec, model.committedText)
            if let range = codec.numericRange, range.lowerBound.isFinite, range.upperBound.isFinite {
                bounds = (numberNormalizeZero(range.lowerBound), numberNormalizeZero(range.upperBound))
            } else {
                bounds = nil
            }
            step = codec.numericStep.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            decrementDisabled = isDisabled || isReadOnly || codec.atMin(effective)
            incrementDisabled = isDisabled || isReadOnly || codec.atMax(effective)
        } else {
            value = model.value
            bounds = spec.finiteBounds
            step = spec.step
            decrementDisabled = isDisabled || isReadOnly || spec.atMin(model)
            incrementDisabled = isDisabled || isReadOnly || spec.atMax(model)
        }
        scrubActive = field.scrubEnabled && !isDisabled && !isReadOnly && lens != nil
        scrubRate = normalizeNumberScrubRate(field.scrubRateValue)
        onChange = field.onChangeHandler
        onChangeText = field.onChangeTextCallback
        onCommit = field.onCommitHandler
        onCommitText = field.onCommitTextCallback
        onScrub = field.onScrubHandler
        onScrubText = field.onScrubTextCallback
        onFocusChange = field.onFocusChangeHandler
        onKey = field.onKeyHandler
    }

    internal func defaultInput() -> El<State> {
        let snapshot = displayEdit
        let access = editAccess(get: { (_: State) in snapshot }, set: { _, _ in })
        return textInput(key: inputKey, access).font(TextStyle(size: 14, weight: 400)).singleLine()
    }

    public func bindInput(_ input: El<State>) -> El<State> {
        var element = input.role(.spinbutton).disabled(isDisabled).invalid(isInvalid).readOnly(isReadOnly)
        if let label { element = element.label(label) }
        if let description { element = element.description(description) }
        if let selectAllOnFocus { element = element.selectAllOnFocus(selectAllOnFocus) }
        if let value, let (lo, hi) = bounds {
            element = element.rangeValue(value, min: lo, max: hi)
            if let step { element = element.rangeStep(step) }
        }
        guard !isDisabled else { return element.withoutEditAccess() }
        guard let lens else {
            if let onFocusChange { element = element.onFocusChange(onFocusChange) }
            if let onKey { element = element.onInputKey(onKey) }
            return element
        }

        element = element.onEdit(get: { [self] state in
            var field = lens.value(state)
            controlled?.synchronize(&field, spec: spec, codec: codec)
            return field.edit
        }, set: { [self] state, edit in
            lens.update(&state) {
                controlled?.synchronize(&$0, spec: spec, codec: codec)
                $0.edit = edit
            }
        }).onFocusChange { [self] state, focused, tx in
            lens.update(&state) {
                if focused { controlled?.synchronize(&$0, spec: spec, codec: codec) }
                $0.isFocused = focused
            }
            onFocusChange?(&state, focused, &tx)
        }.onInputKey { [self] state, event, tx in
            if onKey?(&state, event, &tx) == true { return true }
            guard !isReadOnly, event.mods == .none else { return false }
            let amount: Int
            switch event.key {
            case .arrowUp: amount = 1
            case .arrowDown: amount = -1
            case .pageUp: amount = 10
            case .pageDown: amount = -10
            case .escape where codec != nil:
                lens.update(&state) { _ = cancelCodecDraft(&$0) }
                return false
            default: return false
            }
            dispatch(.step(amount), lens, &state, &tx)
            return true
        }
        guard !isReadOnly else { return element }
        return element
            .onChange { [self] state, _, tx in dispatch(.edit, lens, &state, &tx) }
            .onSubmit { [self] state, _, tx in dispatch(.commit(force: true), lens, &state, &tx) }
            .onFocusLost { [self] state, tx in dispatch(.commit(force: false), lens, &state, &tx) }
            .onStep { [self] state, delta, tx in dispatch(.step(delta), lens, &state, &tx) }
            .onSetValue { [self] state, value, tx in dispatch(.set(value), lens, &state, &tx) }
    }

    public func bindDecrement(_ button: El<State>) -> El<State> {
        bindStepper(button, label: "Decrement", delta: -1, disabled: decrementDisabled)
    }

    public func bindIncrement(_ button: El<State>) -> El<State> {
        bindStepper(button, label: "Increment", delta: 1, disabled: incrementDisabled)
    }

    public func bindStepper(_ button: El<State>, label: String, delta: Int, disabled: Bool) -> El<State> {
        let off = disabled || isReadOnly || isDisabled
        let element = button.role(.button).label(label).focusable(false).preserveFocusOnPress(true).disabled(off)
        guard !off, let lens else { return element }
        return element.onPress { [self] state, tx in dispatch(.step(delta), lens, &state, &tx) }
    }

    private func dispatch(
        _ action: NumberFieldAction, _ lens: NumberFieldLens, _ state: inout State, _ tx: inout Tx
    ) {
        // Read a controlled baseline for editing and stepping. On blur the
        // focus flag may already be clear, so commit the actual draft verbatim.
        let result = lens.update(&state) { field -> (Bool, Bool, Double?, String?) in
            switch action {
            case .commit: break
            default: controlled?.synchronize(&field, spec: spec, codec: codec)
            }
            let events = reduce(action, &field)
            return (events.change, events.commit, field.value, field.committedText)
        }
        // Release the inout borrow before firing either callback. Both see the
        // same accepted value even if the first callback replaces the model.
        if result.0 { emitChange(&state, result.2, result.3, &tx) }
        if result.1 { emitCommit(&state, result.2, result.3, &tx) }
    }

    private func reduce(
        _ action: NumberFieldAction, _ field: inout NumberFieldState
    ) -> (change: Bool, commit: Bool) {
        if let codec {
            let outcome: CodecCommitOutcome
            switch action {
            case .edit: return (applyCodecInputChange(codec, &field) != nil, false)
            case .commit(let force): outcome = commitCodec(codec, &field, force: force)
            case .step(let delta): outcome = stepCodecBy(codec, &field, delta: delta)
            case .set(let target):
                guard let result = setCodecNumeric(codec, &field, target: target) else { return (false, false) }
                outcome = result
            }
            return (outcome.changedText != nil, outcome.committedText != nil)
        }
        switch action {
        case .edit: return (spec.applyInputChange(&field) != nil, false)
        case .commit(let force):
            let result = spec.commit(&field, force: force)
            return (result.changed != nil, result.committed != nil)
        case .step(let delta):
            return (spec.stepBy(&field, delta: delta).changed != nil, true)
        case .set(let target):
            guard let result = spec.setNumeric(&field, target: target) else { return (false, false) }
            return (result.changed != nil, true)
        }
    }

    private func emitChange(_ state: inout State, _ value: Double?, _ text: String?, _ tx: inout Tx) {
        onChange?(&state, value, &tx)
        onChangeText?(&state, text, &tx)
    }

    private func emitCommit(_ state: inout State, _ value: Double?, _ text: String?, _ tx: inout Tx) {
        onCommit?(&state, value, &tx)
        onCommitText?(&state, text, &tx)
    }
}

public extension NumberFieldWiring {
    func bindScrub(_ element: El<State>) -> El<State> {
        guard scrubActive, let lens else { return element }
        return element
            .focusable(false)
            .preserveFocusOnPress(true)
            .cursor(.resizeEw)
            .touchDragAxis(true)
            .onDrag { [self] state, drag, tx in
                let event: NumberScrubEvent = switch drag.phase {
                case .down: .down(point: drag.window)
                case .move: .move(point: drag.window, shift: drag.mods.shift, alt: drag.mods.alt)
                case .up: .up(point: drag.window, cancelled: drag.cancelled(), escaped: drag.escaped())
                }
                scrub(event, lens, &state, &tx)
            }
    }

    /// Keep the grip alive for a captured pointer while detecting a lost
    /// release when the pointer leaves its expected trajectory.
    func bindScrubObserver(_ element: El<State>) -> El<State> {
        guard scrubActive, let lens else { return element }
        return element.onPointerMoveLocal { [self] (state: inout State, p: PointerEvent, tx: inout Tx) in
            guard lens.value(state).isScrubbing else { tx.liveOnly(); return }
            scrub(.pointerMoved(point: Vec2(p.windowX, p.windowY)), lens, &state, &tx)
        }
    }

    private func scrub(
        _ event: NumberScrubEvent, _ lens: NumberFieldLens, _ state: inout State, _ tx: inout Tx
    ) {
        if let codec {
            let effects = lens.update(&state) { field in
                if case .down = event { controlled?.synchronize(&field, spec: spec, codec: codec) }
                let context = CodecScrubContext(
                    codec: codec, rate: scrubRate, committedText: field.committedText,
                    currentValue: field.value, currentText: field.edit.text
                )
                return field.codecScrub.step(event, context)
            }
            guard !effects.isEmpty else { tx.liveOnly(); return }
            for effect in effects {
                switch effect {
                case let .began(text):
                    emitScrub(&state, projectedNumber(codec, text), text, .began, &tx)
                case let .changed(text):
                    let value = lens.update(&state) { applyCodecScrub(codec, &$0, text: text) }
                    emitScrub(&state, value, text, .changed, &tx)
                case let .ended(text):
                    if hasScrub {
                        emitScrub(&state, projectedNumber(codec, text), text, .ended, &tx)
                    } else {
                        let model = lens.value(state)
                        emitCommit(&state, model.value, model.committedText, &tx)
                    }
                case let .cancelled(text, value, changed):
                    lens.update(&state) { restoreCodecScrub(&$0, committedText: text, approxValue: value) }
                    if hasScrub { emitScrub(&state, value, text, .cancelled, &tx) }
                    else if changed { emitChange(&state, value, text, &tx) }
                case .focusInput: focusEnd(lens, &state, &tx)
                }
            }
            return
        }
        let effects = lens.update(&state) { field in
            if case .down = event { controlled?.synchronize(&field, spec: spec, codec: nil) }
            let context = NumberScrubContext(
                spec: spec, rate: scrubRate, currentValue: field.value, currentText: field.edit.text
            )
            return stepNumberScrub(&field.scrub, event, context)
        }
        guard !effects.isEmpty else { tx.liveOnly(); return }
        for effect in effects {
            switch effect {
            case let .began(start):
                if hasScrub { emitScrub(&state, start, spec.format(start), .began, &tx) }
            case let .changed(value):
                let text = lens.update(&state) { field in
                    spec.applyScrub(&field, value)
                    return field.committedText
                }
                emitScrub(&state, value, text, .changed, &tx)
            case let .ended(value):
                let model = lens.value(state)
                if hasScrub { emitScrub(&state, value, model.committedText ?? spec.format(value), .ended, &tx) }
                else { emitCommit(&state, model.value, model.committedText, &tx) }
            case let .cancelled(start, value, original, changed):
                let text = lens.update(&state) { field in
                    spec.restoreScrub(&field, value: value, text: original)
                    return field.committedText
                }
                if hasScrub { emitScrub(&state, start, text, .cancelled, &tx) }
                else if changed { emitChange(&state, value, text, &tx) }
            case .focusInput: focusEnd(lens, &state, &tx)
            }
        }
    }

    private var hasScrub: Bool { onScrub != nil || onScrubText != nil }

    private func emitScrub(
        _ state: inout State, _ value: Double?, _ text: String?, _ phase: ScrubPhase, _ tx: inout Tx
    ) {
        if hasScrub {
            if let value { onScrub?(&state, value, phase, &tx) }
            onScrubText?(&state, text, phase, &tx)
        } else if phase == .changed {
            emitChange(&state, value, text, &tx)
        }
    }

    private func focusEnd(_ lens: NumberFieldLens, _ state: inout State, _ tx: inout Tx) {
        lens.update(&state) { field in
            guard !field.isFocused else { return }
            field.edit.setCaret(field.edit.text.utf8.count)
            tx.focus(inputKey)
        }
    }
}
