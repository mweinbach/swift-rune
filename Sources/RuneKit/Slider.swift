import Foundation
import Rune
import RuneMotion

// MARK: - Drag Scratch Store (WASI-safe execution-local)

private struct SliderDragKey: Hashable {
    let runtimeId: UInt64
    let path: String
}

private final class SliderDragStore {
    var preDragValues: [SliderDragKey: Float] = [:]
}

private func sliderDragStore() -> SliderDragStore {
    runeExecutionLocal(forKey: "RuneKit.SliderDragStore") { SliderDragStore() }
}

internal final class SliderBox<T> {
    var value: T
    init(_ value: T) {
        self.value = value
    }
}

// MARK: - Normalized Binding Math (`controls/slider.rs`)

internal struct SliderBinding: Sendable {
    let value: Float
    let min: Float
    let max: Float
    let explicitStep: Double?
    let kbdStep: Double
    let knob: Float

    init(value: Float, range: ClosedRange<Float>, step: Float, knob: Float) {
        let rawMin = range.lowerBound
        let rawMax = range.upperBound
        let (lo, hi): (Float, Float)
        if !rawMin.isFinite || !rawMax.isFinite {
            (lo, hi) = (0.0, 1.0)
        } else if rawMin <= rawMax {
            (lo, hi) = (rawMin, rawMax)
        } else {
            (lo, hi) = (rawMin, rawMin)
        }
        let span = Double(hi) - Double(lo)
        let current = value.isNaN ? lo : value.clamped(to: lo...hi)
        let explicit = (step > 0.0 && step.isFinite) ? Double(step) : nil
        let kbd = explicit ?? (span > 0.0 ? span / 20.0 : 0.0)
        self.value = current
        self.min = lo
        self.max = hi
        self.explicitStep = explicit
        self.kbdStep = kbd
        self.knob = knob
    }

    var min64: Double { Double(min) }
    var max64: Double { Double(max) }
    var span64: Double { max64 - min64 }

    func frac(_ v: Float) -> Float {
        let span = span64
        if span > 0.0 && span.isFinite && !v.isNaN {
            let f = ((Double(v) - min64) / span).clamped(to: 0.0...1.0)
            return Float(f)
        }
        return 0.0
    }

    func snap(_ target: Double) -> Float {
        let clamped = target.clamped(to: min64...max64)
        let snapped: Double
        if let step = explicitStep, step > 0.0 {
            let n = ((clamped - min64) / step).rounded()
            snapped = (min64 + n * step).clamped(to: min64...max64)
        } else {
            snapped = clamped
        }
        return Float(snapped).clamped(to: min...max)
    }

    func valueFromFrac(_ frac: Float) -> Float {
        let f = Double(frac.clamped(to: 0.0...1.0))
        return snap(min64 + f * span64)
    }

    func stepBy(_ current: Float, delta: Int) -> Float {
        if span64 <= 0.0 || kbdStep <= 0.0 {
            return min
        }
        return snap(Double(current) + Double(delta) * kbdStep)
    }

    func valueFromA11y(_ current: Float, target: Double) -> Float {
        guard target.isFinite else { return current }
        return snap(target)
    }
}

internal func handleSliderDrag(
    binding b: SliderBinding,
    live: SliderBox<Float>,
    pathBox: SliderBox<String>,
    drag d: Drag,
    tx: inout Tx,
    emit: (Float, Bool, inout Tx) -> Void
) {
    let rtl = d.direction == .rtl
    func logical(_ x: Float) -> Float { rtl ? (d.size.x - x) : x }
    let w = max(d.size.x, b.knob)
    let travel = max(0.0, w - b.knob)
    func toValue(_ lx: Float) -> Float {
        let frac: Float = travel > 0.0 ? ((lx - b.knob * 0.5) / travel).clamped(to: 0.0...1.0) : 0.0
        return b.valueFromFrac(frac)
    }
    func grabOffset(_ preValue: Float) -> Float {
        let knobCenter = b.knob * 0.5 + b.frac(preValue) * travel
        let startLx = logical(d.startLocal.x)
        if abs(startLx - knobCenter) <= b.knob * 0.5 + 2.0 {
            return startLx - knobCenter
        }
        return 0.0
    }

    let dragKey = SliderDragKey(runtimeId: currentRuntimeId() ?? 0, path: pathBox.value)
    let store = sliderDragStore()

    switch d.phase {
    case .down:
        let pre = live.value
        store.preDragValues[dragKey] = pre
        let knobCenter = b.knob * 0.5 + b.frac(pre) * travel
        let lx = logical(d.local.x)
        if abs(lx - knobCenter) > b.knob * 0.5 + 2.0 {
            let next = toValue(lx)
            live.value = next
            emit(next, false, &tx)
        }
    case .move:
        let pre = store.preDragValues[dragKey] ?? live.value
        let grab = grabOffset(pre)
        let next = toValue(logical(d.local.x) - grab)
        live.value = next
        tx.instant()
        emit(next, false, &tx)
    case .up:
        let pre = store.preDragValues.removeValue(forKey: dragKey) ?? live.value
        if d.isCancelled {
            live.value = pre
            emit(pre, true, &tx)
        } else {
            let grab = grabOffset(pre)
            let next = toValue(logical(d.local.x) - grab)
            live.value = next
            emit(next, true, &tx)
        }
    }
}

// MARK: - Slider (`rune_kit::Slider`)

/// Accessible range slider control (`role="slider"`) with pointer drag, track jump,
/// grab offset, Escape/cancel restore, keyboard stepping, and assistive technology actions
/// (`controls/slider.rs`).
public struct Slider<State> {
    public var key: String
    public var value: Float
    public var rangeValue: ClosedRange<Float> = 0.0...1.0
    public var stepValue: Float = 0.0
    public var labelText: String?
    public var hidesLabel: Bool = false
    public var valueTextString: String?
    public var sizeValue: ControlSize = .regular
    public var widthValue: Float = 180.0
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, Float, Bool, inout Tx) -> Void)?

    public init(_ key: String, value: Float) {
        self.key = key
        self.value = value
    }

    public init(key: String, value: Float) {
        self.key = key
        self.value = value
    }

    /// Sets the inclusive minimum and maximum values (default `0.0...1.0`).
    public func range(_ range: ClosedRange<Float>) -> Slider<State> {
        var copy = self; copy.rangeValue = range; return copy
    }

    /// Sets the step increment. Values `<= 0` drag continuously and step by 1/20th of the range on keyboard/a11y.
    public func step(_ step: Float) -> Slider<State> {
        var copy = self; copy.stepValue = step; return copy
    }

    /// Sets the slider's visible and accessible label.
    public func label(_ label: String) -> Slider<State> {
        var copy = self; copy.labelText = label; return copy
    }

    /// Keeps `label` for assistive technology without drawing visible label text.
    public func hideLabel(_ on: Bool = true) -> Slider<State> {
        var copy = self; copy.hidesLabel = on; return copy
    }

    /// Sets the human-readable value text exposed to assistive technology (`aria-valuetext`).
    public func valueText(_ text: String) -> Slider<State> {
        var copy = self; copy.valueTextString = text; return copy
    }

    /// Sets the slider's track and knob scale (default `.regular`).
    public func controlSize(_ size: ControlSize) -> Slider<State> {
        var copy = self; copy.sizeValue = size; return copy
    }

    /// Sets the slider track width in points (default `180.0`).
    public func width(_ width: Float) -> Slider<State> {
        var copy = self; copy.widthValue = width; return copy
    }

    /// Forces a visual state for galleries and stories (`.rest` uses live interaction).
    public func state(_ s: ControlVisualState) -> Slider<State> {
        var copy = self; copy.visualState = s; return copy
    }

    /// Disables the slider, dimming it and stripping all pointer, keyboard, and assistive handlers.
    public func disabled(_ d: Bool = true) -> Slider<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        return copy
    }

    /// Called when the slider's value changes: `done` is `false` during live pointer drags
    /// and `true` on release, cancelled-drag restore, keyboard steps, and assistive actions.
    public func onChange(_ f: @escaping (inout State, Float, Bool) -> Void) -> Slider<State> {
        onChangeTx { s, value, done, _ in f(&s, value, done) }
    }

    /// `onChange` with access to the commit transaction `Tx`.
    public func onChangeTx(_ f: @escaping (inout State, Float, Bool, inout Tx) -> Void) -> Slider<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    /// Builds the slider element using semantic tokens from `k`.
    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let (hitH, knobD, barH): (Float, Float, Float) = {
            switch sizeValue {
            case .mini: return (16.0, 12.0, 3.0)
            case .small, .sm: return (20.0, 14.0, 4.0)
            case .regular, .md: return (24.0, 18.0, 4.0)
            case .large, .lg: return (28.0, 20.0, 5.0)
            case .extraLarge: return (36.0, 24.0, 6.0)
            }
        }()
        let w = widthValue.isFinite ? max(widthValue, knobD) : 180.0
        let travel = max(0.0, w - knobD)
        let b = SliderBinding(value: value, range: rangeValue, step: stepValue, knob: knobD)
        let frac = b.frac(b.value)
        let fillW = min(knobD * 0.5 + frac * travel, w)

        let track: El<State> = el()
            .key("track")
            .size(w, barH)
            .absolute(x: 0.0, y: (hitH - barH) * 0.5)
            .rounded(barH * 0.5)
            .bg(c.layer03)
            .a11yHidden()
        let fill: El<State> = el()
            .key("fill")
            .size(fillW, barH)
            .absolute(x: 0.0, y: (hitH - barH) * 0.5)
            .rounded(barH * 0.5)
            .bg(c.bgAccent)
            .a11yHidden()
        var knob: El<State> = el()
            .key("knob")
            .size(knobD, knobD)
            .absolute(x: frac * travel, y: (hitH - knobD) * 0.5)
            .rounded(knobD * 0.5)
            .border(1.0, c.borderBase)
        // Use hoverSurface rather than pressBg on knob so primaryPressHitPredicate walks up to
        // `control` (which owns `onDrag`), keeping clicks directly on the knob draggable, while
        // compositing hover/pressed overlays over `c.knob` to match `k.surfaceState`.
        let knobBase: Color = visualState == .pressed ? kitOver(c.pressed, c.knob) : c.knob
        knob = k.hoverSurface(
            knob,
            base: knobBase,
            hover: c.hover,
            forcedHover: visualState == .hover,
            liveHover: !disabled && visualState == .rest
        )
        knob = k.elevate(knob, k.elevation.knob)
        knob = k.focusRingState(knob, 2.0, 2.0, visualState == .focus).a11yHidden()

        var control: El<State> = el()
            .key(key)
            .role(.slider)
            .rangeValue(Double(b.value), min: b.min64, max: b.max64)
            .size(w, hitH)
            .animate(k.motion.control)
            .child(track)
            .child(fill)
            .child(knob)

        if b.kbdStep > 0.0 {
            control = control.rangeStep(b.kbdStep)
        }
        if let labelText {
            control = control.label(labelText)
        }
        if let valueTextString {
            control = control.a11yValue(valueTextString)
        }
        control = k.disabledDim(control, disabled)

        if disabled {
            control = control.focusable(false).disabled(true)
        } else {
            control = control.focusable(true).disabled(false)
            if let handler = onChangeHandler {
                let live = SliderBox<Float>(b.value)
                let pathBox = SliderBox<String>(key)
                control = control
                    .bindPath { path, _ in
                        pathBox.value = path
                    }
                    .onDrag { s, drag, tx in
                        handleSliderDrag(binding: b, live: live, pathBox: pathBox, drag: drag, tx: &tx) { v, done, tx in
                            handler(&s, v, done, &tx)
                        }
                    }
                    .onStep { s, delta, tx in
                        let next = b.stepBy(live.value, delta: delta)
                        live.value = next
                        handler(&s, next, true, &tx)
                    }
                    .onStepLimit { s, toMax, tx in
                        let next = toMax ? b.max : b.min
                        live.value = next
                        handler(&s, next, true, &tx)
                    }
                    .onSetValue { s, target, tx in
                        let next = b.valueFromA11y(live.value, target: target)
                        live.value = next
                        handler(&s, next, true, &tx)
                    }
            }
        }

        if let labelText, !hidesLabel {
            var labelStyle = k.ty.small
            labelStyle.lineHeight = 16.0
            return col()
                .key("\(key)-field")
                .gap(4.0)
                .itemsStart()
                .child(
                    text(labelText)
                        .key("label")
                        .font(labelStyle)
                        .color(disabled ? c.textMuted : c.textBase)
                        .a11yHidden()
                )
                .child(control)
        }
        return control
    }
}
