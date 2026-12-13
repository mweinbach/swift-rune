import Rune

/// A mounted set of color controls shares the most recent value even when
/// multiple events arrive before the next view update.
public final class ColorChannel<Value> {
    public var value: Value

    public init(_ value: Value) { self.value = value }
    public func get() -> Value { value }
    public func set(_ value: Value) { self.value = value }
}

private struct ColorHandlers<Value> {
    var event: PairEventHandler<Value, ColorOutcome, Void>?
    var change: Headless.Notify<Value>?
    var commit: Headless.Notify<Value>?
    var cancel: Headless.Notify<Value>?

    var active: Bool { event != nil || change != nil || commit != nil || cancel != nil }

    func emit(_ state: inout StateAccess, _ next: Value, _ outcome: ColorOutcome, _ tx: inout Tx) {
        event?.call(&state, next, outcome, &tx)
        change?.call(&state, next, &tx)
        switch outcome {
        case .live: break
        case .commit: commit?.call(&state, next, &tx)
        case .cancel: cancel?.call(&state, next, &tx)
        }
    }
}

public extension Headless {
    typealias Hsv = RuneKit.Hsv
    typealias Hsva = RuneKit.Hsva
    typealias ColorFormat = RuneKit.ColorFormat
    typealias ColorPickerLabel = RuneKit.ColorPickerLabel
    typealias ColorOutcome = RuneKit.ColorOutcome
    typealias HexDraft = RuneKit.HexDraft
    typealias HexEvent = RuneKit.HexEvent
    typealias HexEffect = RuneKit.HexEffect

    /// Decorates caller-supplied color surfaces with shared keyboard, pointer
    /// and accessibility behavior. A drag emits change previews until it
    /// commits or restores its starting value.
    struct ColorPicker<State> {
        public let hsv: Hsv
        public private(set) var currentAlpha: Float = 1
        public private(set) var liveHsv: ColorChannel<Hsv>
        public private(set) var liveAlpha = ColorChannel<Float>(1)
        private var isDisabled = false
        private var names: ColorLabelsFn?
        private var colors = ColorHandlers<Hsv>()
        private var opacity = ColorHandlers<Float>()

        public init(_ hsv: Hsv) {
            self.hsv = Hsv(rawH: hsv.h, s: hsv.s, v: hsv.v)
            self.liveHsv = ColorChannel(self.hsv)
        }

        public static func withAlpha(_ color: Hsva) -> Self { Self(color.hsv()).alpha(color.a) }

        private func with(_ modify: (inout Self) -> Void) -> Self {
            var copy = self
            modify(&copy)
            return copy
        }

        public func alpha(_ alpha: Float) -> Self {
            with { picker in
                picker.currentAlpha = clampUnit(alpha)
                picker.liveAlpha.set(picker.currentAlpha)
            }
        }
        public func withLiveHsv(_ live: ColorChannel<Hsv>) -> Self { with { $0.liveHsv = live } }
        public func withLiveAlpha(_ live: ColorChannel<Float>) -> Self { with { $0.liveAlpha = live } }
        public func disabled(_ disabled: Bool = true) -> Self { with { $0.isDisabled = disabled } }
        public func labels(_ labels: @escaping ColorLabelsFn) -> Self { labelsRc(labels) }
        public func labelsRc(_ labels: ColorLabelsFn?) -> Self { with { $0.names = labels } }
        public func labelText(_ label: ColorPickerLabel) -> String { resolveLabel(names, label) }

        public func onChangeHandler(_ handler: Notify<Hsv>) -> Self { with { $0.colors.change = handler } }
        public func onCommitHandler(_ handler: Notify<Hsv>) -> Self { with { $0.colors.commit = handler } }
        public func onCancelHandler(_ handler: Notify<Hsv>) -> Self { with { $0.colors.cancel = handler } }
        public func onChange(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> Self { onChangeHandler(.init(f)) }
        public func onCommit(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> Self { onCommitHandler(.init(f)) }
        public func onCancel(_ f: @escaping (inout State, Hsv, inout Tx) -> Void) -> Self { onCancelHandler(.init(f)) }
        public func onHsvEvent(_ f: @escaping (inout StateAccess, Hsv, ColorOutcome, inout Tx) -> Void) -> Self {
            with { $0.colors.event = .fromErased(f) }
        }

        public func onAlphaChangeHandler(_ handler: Notify<Float>) -> Self { with { $0.opacity.change = handler } }
        public func onAlphaCommitHandler(_ handler: Notify<Float>) -> Self { with { $0.opacity.commit = handler } }
        public func onAlphaCancelHandler(_ handler: Notify<Float>) -> Self { with { $0.opacity.cancel = handler } }
        public func onAlphaChange(_ f: @escaping (inout State, Float, inout Tx) -> Void) -> Self { onAlphaChangeHandler(.init(f)) }
        public func onAlphaCommit(_ f: @escaping (inout State, Float, inout Tx) -> Void) -> Self { onAlphaCommitHandler(.init(f)) }
        public func onAlphaCancel(_ f: @escaping (inout State, Float, inout Tx) -> Void) -> Self { onAlphaCancelHandler(.init(f)) }
        public func onAlphaEvent(_ f: @escaping (inout StateAccess, Float, ColorOutcome, inout Tx) -> Void) -> Self {
            with { $0.opacity.event = .fromErased(f) }
        }

        public func wireGroup(_ root: El<State>, label: String? = nil) -> El<State> {
            let group = root.role(.group).disabled(isDisabled)
            return label.map { group.label($0) } ?? group
        }

        private func slider<Value>(
            _ content: El<State>, name: ColorPickerLabel, text: ColorPickerLabel, value: Double, max: Double,
            handlers: ColorHandlers<Value>, live: ColorChannel<Value>,
            move: @escaping (inout Drag, Value) -> (Value, ColorOutcome),
            key: ((KeyEvent, Value) -> Value?)? = nil,
            step: @escaping (Value, Int) -> Value, limit: @escaping (Value, Bool) -> Value,
            set: @escaping (Value, Double) -> Value
        ) -> El<State> {
            var node = content.role(.slider).label(labelText(name))
                .rangeValue(value, min: 0, max: max).rangeStep(Double(1))
                .a11yValue(labelText(text)).focusable(!isDisabled).disabled(isDisabled)
            guard !isDisabled, handlers.active else { return node }
            func emit(_ state: inout StateAccess, _ next: Value, _ outcome: ColorOutcome, _ tx: inout Tx) {
                live.set(next)
                handlers.emit(&state, next, outcome, &tx)
            }
            node = node.onDragHandler(.fromErased { state, drag, tx in
                if drag.phase == .move { tx.instant() }
                let (next, outcome) = move(&drag, live.get())
                emit(&state, next, outcome, &tx)
            })
            if let key {
                node = node.onKeyHandler(.fromErased { state, event, tx in
                    guard let next = key(event, live.get()) else { return false }
                    emit(&state, next, .commit, &tx)
                    return true
                })
            }
            return node
                .onStepHandler(.fromErased { state, delta, tx in
                    emit(&state, step(live.get(), delta), .commit, &tx)
                })
                .onStepLimitHandler(.fromErased { state, maximum, tx in
                    emit(&state, limit(live.get(), maximum), .commit, &tx)
                })
                .onSetValueHandler(.fromErased { state, target, tx in
                    emit(&state, set(live.get(), target), .commit, &tx)
                })
        }

        public func wirePlane(_ content: El<State>) -> El<State> {
            let saturation = percentU8(hsv.s)
            return slider(content, name: .square, text: .squareValue(saturation: saturation, brightness: percentU8(hsv.v)),
                value: Double(saturation), max: 100, handlers: colors, live: liveHsv,
                move: stepPlaneDrag, key: stepPlaneKey, step: stepPlaneSaturation,
                limit: planeSaturationLimit, set: planeSaturationPercent)
        }

        public func wireHue(_ content: El<State>) -> El<State> {
            let degrees = hueDegrees(hsv.h)
            return slider(content, name: .hue, text: .hueValue(degrees: degrees),
                value: Double(degrees), max: 360, handlers: colors, live: liveHsv,
                move: stepHueDrag, step: stepHue, limit: hueLimit, set: hueSet)
        }

        public func wireAlpha(_ content: El<State>) -> El<State> {
            let alpha = percentU8(currentAlpha)
            return slider(content, name: .alpha, text: .alphaValue(alpha: alpha),
                value: Double(alpha), max: 100, handlers: opacity, live: liveAlpha,
                move: stepAlphaDrag, key: { $0.mods.shift ? stepAlphaKey($0, $1) : nil },
                step: stepAlpha, limit: { _, max in alphaLimit(max) }, set: { _, percent in alphaPercent(percent) })
        }

        public func wireSwatchGroup(_ group: El<State>) -> El<State> {
            group.role(.radiogroup).label(labelText(.swatches)).focusGroup()
        }

        public func wireSwatch(_ content: El<State>, _ swatch: Hsv, index: Int, count: Int) -> El<State> {
            let name = swatch.hex()
            let chosen = name == hsv.hex()
            let node = content.role(.radio).label(name).positionInSet(index + 1, size: count)
                .focusable(!isDisabled).focusSelected(chosen).checked(chosen).disabled(isDisabled)
            guard !isDisabled, colors.active else { return node }
            let target = swatch.keepHue(from: hsv)
            return node.onPress(.fromErased { [colors, liveHsv] state, tx in
                liveHsv.set(target)
                colors.emit(&state, target, .commit, &tx)
            })
        }
    }
}
