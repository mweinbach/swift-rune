import Rune
import RuneMotion

private struct SliderChrome {
    let height: Float
    let bar: Float
    let knob: Float
    let width: Float
    let fills: Bool
    let state: ControlVisualState

    init(size: ControlSize, width: Float, fills: Bool, state: ControlVisualState, knobless: Bool = false) {
        let metrics: (Float, Float, Float) = switch size {
        case .mini: (16, 12, 3)
        case .small, .sm: (20, 14, 4)
        case .regular, .md: (24, 18, 4)
        case .large, .lg: (28, 20, 5)
        case .extraLarge: (36, 24, 6)
        }
        height = metrics.0
        knob = knobless ? 0 : metrics.1
        bar = metrics.2
        self.width = width.isFinite ? max(width, knob) : 180
        self.fills = fills
        self.state = state
    }

    var disabled: Bool { state == .disabled }

    func track<State>(_ k: Kit, columns: Int) -> El<State> {
        el().key("track").gridPlace(col: 0, cols: columns, row: 0)
            .h(bar).mt((height - bar) / 2).rounded(bar / 2).bg(k.c.layer03).a11yHidden()
    }

    func fill<State>(_ k: Kit, column: Int, columns: Int) -> El<State> {
        el().key("fill").gridPlace(col: column, cols: columns, row: 0)
            .h(bar).mt((height - bar) / 2).rounded(bar / 2).bg(k.c.bgAccent).a11yHidden()
    }

    func knobVisual<State>(_ k: Kit, key: String) -> El<State> {
        let c = k.c
        var thumb: El<State> = el().key(key).size(knob, knob).mt((height - knob) / 2)
            .rounded(knob / 2).border(1, c.borderBase)
        // Only the rail or handle should capture a drag. A pressed background
        // on its child would make the thumb a second, independent hit target.
        let base = state == .pressed ? kitOver(c.pressed, c.knob) : c.knob
        thumb = k.hoverSurface(thumb, base: base, hover: c.hover, forcedHover: state == .hover,
                               liveHover: !disabled && state == .rest)
        thumb = k.elevate(thumb, k.elevation.knob)
        return k.focusRingState(thumb, 2, 2, state == .focus).a11yHidden()
    }

    func sizeAndDim<State>(_ control: El<State>, _ k: Kit) -> El<State> {
        let sized = fills ? control.wFull().shrink(1) : control.w(width)
        return k.disabledDim(sized, disabled)
    }

    func wrap<State>(_ control: El<State>, label: String?, key: String, _ k: Kit) -> El<State> {
        guard let label else { return control }
        let title: El<State> = text(label).key("label").font(k.ty.small.lh(k.textSize(16)))
            .color(disabled ? k.c.textMuted : k.c.textBase).a11yHidden()
        let field = col().key("\(key)-field").gap(4).itemsStart().child(title).child(control)
        return fills ? field.wFull().minW(knob).shrink(1) : field
    }
}

/// An adjustable value with independent pointer and keyboard steps.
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

    public var keyboardStepValue: Float = 0
    public var isKnobless: Bool = false
    public var isMixed: Bool = false
    public var fillsWidth: Bool = false
    private var cancelHandler: TxHandler?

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

    public func keyboardStep(_ step: Float) -> Self { var c = self; c.keyboardStepValue = step; return c }
    public func knobless(_ enabled: Bool = true) -> Self { var c = self; c.isKnobless = enabled; return c }
    public func mixed(_ enabled: Bool = true) -> Self { var c = self; c.isMixed = enabled; return c }
    public func fill(_ enabled: Bool = true) -> Self { var c = self; c.fillsWidth = enabled; return c }
    public func onCancel(_ f: @escaping (inout State) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
    public func onCancelTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onCancelHandler(TxHandler(f)) }
    public func onCancelHandler(_ handler: TxHandler) -> Self { var c = self; c.cancelHandler = handler; return c }
    public func onChangeHandler(_ handler: SliderChangeHandler) -> Self { onChangeTx(handler.call) }

    /// Builds the slider with the selected theme.
    public func build(_ k: Kit) -> El<State> {
        let chrome = SliderChrome(size: sizeValue, width: widthValue, fills: fillsWidth, state: visualState, knobless: isKnobless)
        var inner = Headless.Slider<State>(key, value: value).range(rangeValue).step(stepValue)
            .keyboardStep(keyboardStepValue).knobSize(chrome.knob)
            .knobless(isKnobless).mixed(isMixed).disabled(chrome.disabled)
        if let labelText { inner = inner.label(labelText) }
        if let valueTextString { inner = inner.valueText(valueTextString) }
        if let onChangeHandler { inner = inner.onChangeTx(onChangeHandler) }
        if let cancelHandler { inner = inner.onCancelHandler(cancelHandler) }

        let spec = inner.spec()
        let fraction = spec.frac(spec.value)
        let before = GridTrack.new(0, fraction * 2)
        let after = GridTrack.new(0, max(0, 1 - fraction) * 2)
        let tracks: [GridTrack] = isKnobless ? [before, after] : [before, .fixed(chrome.knob), after]
        var track: El<State> = chrome.track(k, columns: tracks.count)
        if isMixed || isKnobless { track = k.focusRingState(track, 2, 2, visualState == .focus) }
        var visual = el().minW(chrome.knob).h(chrome.height).animate(k.motion.control)
            .gridColumns(tracks).child(track)
        if !isMixed {
            var fill: El<State> = chrome.fill(k, column: 0, columns: isKnobless ? 1 : 2)
            if !isKnobless { fill = fill.mr(chrome.knob / 2) }
            visual = visual.child(fill)
            if !isKnobless {
                visual = visual.child(chrome.knobVisual(k, key: "knob").gridPlace(col: 1, row: 0))
            }
        }
        let control = inner.content(chrome.sizeAndDim(visual, k)).build()
        return chrome.wrap(control, label: hidesLabel ? nil : labelText, key: key, k)
    }
}

/// Two independent slider handles occupying one rail. Their hit regions split
/// at the midpoint, even when both values coincide.
public struct RangeSlider<State> {
    private var inner: Headless.RangeSlider<State>
    private var size: ControlSize = .regular
    private var widthValue: Float = 180
    private var fillsWidth = false
    private var labelText: String?
    private var hidesLabel = false
    private var visualState: ControlVisualState = .rest

    public init(_ key: String, low: Float, high: Float) {
        inner = .init(key, low: low, high: high)
    }
    public init(key: String, low: Float, high: Float) { self.init(key, low: low, high: high) }
    private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }
    public func range(_ range: ClosedRange<Float>) -> Self { with { $0.inner = inner.range(range) } }
    public func step(_ value: Float) -> Self { with { $0.inner = inner.step(value) } }
    public func minGap(_ gap: Float) -> Self { with { $0.inner = inner.minGap(gap) } }
    public func controlSize(_ size: ControlSize) -> Self { with { $0.size = size } }
    public func width(_ width: Float) -> Self { with { $0.widthValue = width } }
    public func fill(_ on: Bool = true) -> Self { with { $0.fillsWidth = on } }
    public func label(_ label: String) -> Self { with { $0.labelText = label; $0.inner = inner.label(label) } }
    public func hideLabel(_ on: Bool = true) -> Self { with { $0.hidesLabel = on } }
    public func lowLabel(_ label: String) -> Self { with { $0.inner = inner.lowLabel(label) } }
    public func highLabel(_ label: String) -> Self { with { $0.inner = inner.highLabel(label) } }
    public func lowValueText(_ text: String) -> Self { with { $0.inner = inner.lowValueText(text) } }
    public func highValueText(_ text: String) -> Self { with { $0.inner = inner.highValueText(text) } }
    public func state(_ state: ControlVisualState) -> Self { with { $0.visualState = state } }
    public func disabled(_ on: Bool = true) -> Self { on ? state(.disabled) : self }
    public func onCancel(_ f: @escaping (inout State) -> Void) -> Self { with { $0.inner = inner.onCancel(f) } }
    public func onCancelTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.inner = inner.onCancelTx(f) } }
    public func onCancelHandler(_ f: TxHandler) -> Self { with { $0.inner = inner.onCancelHandler(f) } }
    public func onChange(_ f: @escaping (inout State, RangeHandle, Float, Bool) -> Void) -> Self {
        with { $0.inner = inner.onChange(f) }
    }
    public func onChangeTx(_ f: @escaping (inout State, RangeHandle, Float, Bool, inout Tx) -> Void) -> Self {
        with { $0.inner = inner.onChangeTx(f) }
    }
    public func onChangeHandler(_ f: RangeSliderChangeHandler) -> Self { with { $0.inner = inner.onChangeHandler(f) } }

    public func build(_ k: Kit) -> El<State> {
        let chrome = SliderChrome(size: size, width: widthValue, fills: fillsWidth, state: visualState)
        let h = inner.knobSize(chrome.knob).fallbackWidth(chrome.width).disabled(chrome.disabled)
        let spec = h.spec()
        let lo = spec.frac(spec.low), hi = spec.frac(spec.high)
        let mid = (lo + hi) / 2
        let half = chrome.knob / 2
        let fill: El<State> = el().key("fill-track").gridPlace(col: 1, cols: 2, row: 0).h(chrome.height)
            .gridColumns([.new(0, lo * 2), .new(0, max(0, hi - lo) * 2), .new(0, max(0, 1 - hi) * 2)])
            .a11yHidden().child(chrome.fill(k, column: 1, columns: 1))
        func handle(_ kind: RangeHandle) -> El<State> {
            let high = kind == .high
            let name = high ? "high" : "low"
            let share = high ? max(0, 1 - mid) : mid
            let before = share > 0 ? (high ? max(0, hi - mid) : lo) / share : (high ? 1 : 0)
            let after = share > 0 ? max(0, high ? (1 - hi) : (mid - lo)) / share : (high ? 0 : 1)
            var anchor: El<State> = row().key("\(name)-anchor").gridPlace(col: 1, row: 0)
                .h(chrome.height).a11yHidden().child(chrome.knobVisual(k, key: "\(name)-knob"))
            if high { anchor = anchor.justifyEnd() }
            return el().gridPlace(col: high ? 2 : 0, cols: 2, row: 0)
                .gridColumns([.new(0, before * 2), .fixed(half), .new(0, after * 2)])
                .h(chrome.height).child(anchor)
        }
        let rail: El<State> = el().gridColumns([
            .fixed(half), .new(0, mid * 2), .new(0, max(0, 1 - mid) * 2), .fixed(half),
        ]).minW(chrome.knob).h(chrome.height).animate(k.motion.control)
            .child(chrome.track(k, columns: 4)).child(fill)
        let control = h.container(chrome.sizeAndDim(rail, k)).lowHandle(handle(.low)).highHandle(handle(.high)).build()
        return chrome.wrap(control, label: hidesLabel ? nil : labelText, key: h.key, k)
    }
}
