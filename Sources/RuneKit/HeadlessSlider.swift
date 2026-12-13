import Rune
import RuneMotion

internal final class SliderBox<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}

/// Mounted callbacks may be replaced while a drag is in progress. Retain the
/// starting value per window and full mounted path until release or cancellation.
internal final class SliderDragStore {
    var starts: [String: Float] = [:]
}

private enum SliderEvent {
    case change(Float, done: Bool)
    case cancel
}

private struct SliderDrag {
    let knob: Float
    let travel: Float
    let start: Float
    let current: Float

    init(_ drag: Drag, spec: SliderSpec) {
        let rtl = drag.direction == .rtl
        knob = spec.knob
        travel = max(drag.size.x, knob) - knob
        start = rtl ? drag.size.x - drag.startLocal.x : drag.startLocal.x
        current = rtl ? drag.size.x - drag.local.x : drag.local.x
    }

    init(_ drag: Drag, spec: RangeSliderSpec, handle: RangeHandle, rail: MotionRect) {
        let rtl = drag.direction == .rtl
        knob = spec.knob
        if rail.width > 0 && rail.width.isFinite {
            // The two hit areas resize on every change. Use the rail's current
            // drawn bounds and the window-space contact, independent of the split.
            let scale = drag.size.y > 0 && rail.height > 0 && rail.height.isFinite ? rail.height / drag.size.y : 1
            let width = max(rail.width / scale, knob)
            let x = (drag.window.x - rail.left) / scale
            let initial = (drag.window.x - drag.delta.x - rail.left) / scale
            start = rtl ? width - initial : initial
            current = rtl ? width - x : x
            travel = width - knob
        } else {
            let width = max(spec.fallbackWidth, drag.size.x, knob)
            start = switch (handle, rtl) {
            case (.low, false): drag.startLocal.x
            case (.high, false): width - drag.size.x + drag.startLocal.x
            case (.low, true): drag.size.x - drag.startLocal.x
            case (.high, true): width - drag.startLocal.x
            }
            current = start + (rtl ? -drag.delta.x : drag.delta.x)
            travel = width - knob
        }
    }

    func step(
        _ drag: Drag, live: SliderBox<Float>, path: String, store: SliderDragStore,
        fallback: Float, mixed: Bool = false, knobless: Bool = false, handlesCancel: Bool,
        fraction: (Float) -> Float, value: (Float) -> Float,
        tx: inout Tx, emit: (SliderEvent, inout Tx) -> Void
    ) {
        func grab(_ initial: Float) -> Float? {
            guard !knobless && !initial.isNaN else { return nil }
            let offset = start - (knob * 0.5 + fraction(initial) * travel)
            return abs(offset) <= knob * 0.5 + knobGrabSlop ? offset : nil
        }
        func send(_ offset: Float, done: Bool) {
            let frac = travel > 0 ? ((current - offset - knob * 0.5) / travel).clamped(to: 0...1) : 0
            let next = value(frac)
            live.value = next
            emit(.change(next, done: done), &tx)
        }
        switch drag.phase {
        case .down:
            let initial = mixed ? Float.nan : live.value
            store.starts[path] = initial
            if grab(initial) == nil { send(0, done: false) }
        case .move:
            let initial = store.starts[path] ?? live.value
            tx.instant()
            send(grab(initial) ?? 0, done: false)
        case .up:
            let initial = store.starts.removeValue(forKey: path) ?? live.value
            if drag.isCancelled {
                live.value = initial.isNaN ? fallback : initial
                if handlesCancel { emit(.cancel, &tx) }
                else if !initial.isNaN { emit(.change(initial, done: true), &tx) }
            } else {
                send(grab(initial) ?? 0, done: true)
            }
        }
    }
}

/// Returns true when the caller should invoke its explicit cancellation hook.
@discardableResult
internal func handleSliderDrag(
    binding b: SliderBinding, live: SliderBox<Float>, pathBox: SliderBox<String>,
    store: SliderDragStore = runtimeSlot { SliderDragStore() }.value, handlesCancel: Bool = false,
    drag: Drag, tx: inout Tx, emit: (Float, Bool, inout Tx) -> Void
) -> Bool {
    var cancelled = false
    SliderDrag(drag, spec: b).step(
        drag, live: live, path: pathBox.value, store: store,
        fallback: b.value, mixed: b.mixed, knobless: b.knobless, handlesCancel: handlesCancel,
        fraction: b.frac, value: b.valueFromFrac, tx: &tx
    ) { event, tx in
        switch event {
        case .change(let value, let done): emit(value, done, &tx)
        case .cancel: cancelled = true
        }
    }
    return cancelled
}

private func sliderSemantics<State>(
    _ control: El<State>, value: Double, min: Double, max: Double, step: Double,
    label: String?, text: String?, disabled: Bool
) -> El<State> {
    var node = control.role(.slider).rangeValue(value, min: min, max: max)
    if step > 0 { node = node.rangeStep(step) }
    if let label { node = node.label(label) }
    if let text { node = node.a11yValue(text) }
    return node.focusable(!disabled).disabled(disabled)
}

public extension Headless {
    typealias SliderSpec = RuneKit.SliderSpec
    typealias RangeSliderSpec = RuneKit.RangeSliderSpec
    typealias RangeHandle = RuneKit.RangeHandle
    typealias SliderChangeHandler = RuneKit.SliderChangeHandler
    typealias RangeSliderChangeHandler = RuneKit.RangeSliderChangeHandler

    struct Slider<State> {
        public let key: String
        private let value: Float
        private var limits: ClosedRange<Float> = 0...1
        private var increment: Float = 0
        private var keyIncrement: Float = 0
        private var knob: Float = 0
        public private(set) var isKnobless = false
        public private(set) var isMixed = false
        private var labelText: String?
        private var valueLabel: String?
        private var inactive = false
        private var element: El<State>?
        private var change: ((inout State, Float, Bool, inout Tx) -> Void)?
        private var cancel: TxHandler?

        public init(_ key: String, value: Float) { self.key = key; self.value = value }
        public init(key: String, value: Float) { self.init(key, value: value) }
        private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }

        public func range(_ range: ClosedRange<Float>) -> Self { with { $0.limits = range } }
        public func step(_ value: Float) -> Self { with { $0.increment = value } }
        public func keyboardStep(_ value: Float) -> Self { with { $0.keyIncrement = value } }
        public func knobSize(_ diameter: Float) -> Self { with { $0.knob = diameter } }
        public func knobless(_ on: Bool = true) -> Self { with { $0.isKnobless = on } }
        public func mixed(_ on: Bool = true) -> Self { with { $0.isMixed = on } }
        public func label(_ label: String) -> Self { with { $0.labelText = label } }
        public func valueText(_ text: String) -> Self { with { $0.valueLabel = text } }
        public func disabled(_ disabled: Bool = true) -> Self { with { $0.inactive = disabled } }
        public func content(_ content: El<State>) -> Self { with { $0.element = content } }
        public func onCancel(_ f: @escaping (inout State) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
        public func onCancelTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
        public func onCancelHandler(_ handler: TxHandler) -> Self { with { $0.cancel = handler } }
        public func onChange(_ f: @escaping (inout State, Float, Bool) -> Void) -> Self {
            onChangeTx { state, value, done, _ in f(&state, value, done) }
        }
        public func onChangeTx(_ f: @escaping (inout State, Float, Bool, inout Tx) -> Void) -> Self { with { $0.change = f } }
        public func onChangeHandler(_ f: SliderChangeHandler) -> Self { onChangeTx(f.call) }

        public func spec() -> SliderSpec {
            SliderSpec(value: value, range: limits, step: increment, keyboardStep: keyIncrement,
                       knob: knob, knobless: isKnobless, mixed: isMixed)
        }

        public func build() -> El<State> {
            let b = spec()
            var node = element ?? el()
            if !key.isEmpty || node.keyId == nil { node = node.key(key) }
            node = sliderSemantics(node, value: b.a11yValue, min: b.min64, max: b.max64,
                                   step: b.kbdStep, label: labelText, text: valueLabel, disabled: inactive)
            guard !inactive && (change != nil || cancel != nil) else { return node }
            let live = SliderBox(b.value)
            let path = SliderBox(node.keyId ?? key)
            let store = runtimeSlot { SliderDragStore() }.value
            let (change, cancel) = (self.change, self.cancel)
            node = node.bindPath { key, _ in path.value = key }.onDrag { state, drag, tx in
                let cancelled = handleSliderDrag(
                    binding: b, live: live, pathBox: path, store: store, handlesCancel: cancel != nil,
                    drag: drag, tx: &tx
                ) { value, done, tx in
                    change?(&state, value, done, &tx)
                }
                if cancelled { cancel?.call(&state, &tx) }
            }
            guard let change else { return node }
            func commit(_ state: inout State, _ value: Float, _ tx: inout Tx) {
                live.value = value
                change(&state, value, true, &tx)
            }
            return node
                .onStep { state, delta, tx in commit(&state, b.stepBy(live.value, delta: delta), &tx) }
                .onStepLimit { state, max, tx in commit(&state, b.limit(max), &tx) }
                .onSetValue { state, target, tx in commit(&state, b.valueFromA11y(live.value, target: target), &tx) }
        }
    }

    struct RangeSlider<State> {
        public let key: String
        private let low: Float
        private let high: Float
        private var limits: ClosedRange<Float> = 0...1
        private var increment: Float = 0
        private var gap: Float = 0
        private var knob: Float = 0
        private var width: Float = 0
        private var inactive = false
        private var labelText: String?
        private var lowName = "Minimum"
        private var highName = "Maximum"
        private var lowText: String?
        private var highText: String?
        private var root: El<State>?
        private var lowEl: El<State>?
        private var highEl: El<State>?
        private var change: ((inout State, RangeHandle, Float, Bool, inout Tx) -> Void)?
        private var cancel: TxHandler?

        public init(_ key: String, low: Float, high: Float) { self.key = key; self.low = low; self.high = high }
        public init(key: String, low: Float, high: Float) { self.init(key, low: low, high: high) }
        private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }

        public func range(_ range: ClosedRange<Float>) -> Self { with { $0.limits = range } }
        public func step(_ value: Float) -> Self { with { $0.increment = value } }
        public func minGap(_ value: Float) -> Self { with { $0.gap = value } }
        public func knobSize(_ diameter: Float) -> Self { with { $0.knob = diameter } }
        public func fallbackWidth(_ width: Float) -> Self { with { $0.width = width } }
        public func label(_ label: String) -> Self { with { $0.labelText = label } }
        public func lowLabel(_ label: String) -> Self { with { $0.lowName = label } }
        public func highLabel(_ label: String) -> Self { with { $0.highName = label } }
        public func lowValueText(_ text: String) -> Self { with { $0.lowText = text } }
        public func highValueText(_ text: String) -> Self { with { $0.highText = text } }
        public func disabled(_ on: Bool = true) -> Self { with { $0.inactive = on } }
        public func container(_ node: El<State>) -> Self { with { $0.root = node } }
        public func lowHandle(_ node: El<State>) -> Self { with { $0.lowEl = node } }
        public func highHandle(_ node: El<State>) -> Self { with { $0.highEl = node } }
        public func onCancel(_ f: @escaping (inout State) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
        public func onCancelTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
        public func onCancelHandler(_ handler: TxHandler) -> Self { with { $0.cancel = handler } }
        public func onChange(_ f: @escaping (inout State, RangeHandle, Float, Bool) -> Void) -> Self {
            onChangeTx { state, handle, value, done, _ in f(&state, handle, value, done) }
        }
        public func onChangeTx(_ f: @escaping (inout State, RangeHandle, Float, Bool, inout Tx) -> Void) -> Self {
            with { $0.change = f }
        }
        public func onChangeHandler(_ f: RangeSliderChangeHandler) -> Self { onChangeTx(f.call) }

        public func spec() -> RangeSliderSpec {
            RangeSliderSpec(low: low, high: high, range: limits, step: increment, minGap: gap, knob: knob, fallbackWidth: width)
        }

        public func buildParts() -> (group: El<State>, low: El<State>, high: El<State>) {
            let b = spec()
            let liveLow = SliderBox(b.low), liveHigh = SliderBox(b.high)
            let (change, cancel) = (self.change, self.cancel)
            let wired = !inactive && (change != nil || cancel != nil)
            let rect = wired ? Live<MotionRect>(.zero) : nil
            func handle(_ kind: RangeHandle, _ supplied: El<State>?, label: String, text: String?) -> El<State> {
                let suffix = kind == .low ? "low" : "high"
                var node = supplied ?? el()
                if node.keyId == nil { node = node.key("\(key)-\(suffix)") }
                let (min, max) = b.bounds(kind, low: b.low, high: b.high)
                let initial = kind.pick(b.low, b.high)
                node = sliderSemantics(node, value: Double(initial), min: min, max: max,
                                       step: b.kbdStep, label: label, text: text, disabled: inactive)
                guard let rect else { return node }
                let live = kind == .low ? liveLow : liveHigh
                let path = SliderBox(node.keyId ?? suffix)
                let store = runtimeSlot { SliderDragStore() }.value
                node = node.bindPath { key, _ in path.value = key }.onDrag { state, drag, tx in
                    let bounds = b.bounds(kind, low: liveLow.value, high: liveHigh.value)
                    SliderDrag(drag, spec: b, handle: kind, rail: rect.get()).step(
                        drag, live: live, path: path.value, store: store,
                        fallback: initial, handlesCancel: cancel != nil, fraction: b.frac,
                        value: { b.valueFromFrac($0, boundMin: bounds.min, boundMax: bounds.max) }, tx: &tx
                    ) { event, tx in
                        switch event {
                        case .change(let value, let done): change?(&state, kind, value, done, &tx)
                        case .cancel: cancel?.call(&state, &tx)
                        }
                    }
                }
                guard let change else { return node }
                func commit(_ state: inout State, _ value: Float, _ tx: inout Tx) {
                    live.value = value
                    change(&state, kind, value, true, &tx)
                }
                return node
                    .onStep { state, delta, tx in
                        commit(&state, b.stepBy(kind, low: liveLow.value, high: liveHigh.value, delta: delta), &tx)
                    }
                    .onStepLimit { state, max, tx in
                        commit(&state, b.limitFor(kind, low: liveLow.value, high: liveHigh.value, toMax: max), &tx)
                    }
                    .onSetValue { state, target, tx in
                        commit(&state, b.valueFromA11y(kind, low: liveLow.value, high: liveHigh.value, target: target), &tx)
                    }
            }
            var group = (root ?? el()).role("group").disabled(inactive)
            if !key.isEmpty || group.keyId == nil { group = group.key(key) }
            if let rect { group = group.drawnRectInto(rect) }
            if let labelText { group = group.label(labelText) }
            return (group, handle(.low, lowEl, label: lowName, text: lowText),
                    handle(.high, highEl, label: highName, text: highText))
        }

        public func build() -> El<State> {
            let (group, low, high) = buildParts()
            return group.child(low).child(high)
        }
    }
}
