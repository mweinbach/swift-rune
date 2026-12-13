import Foundation
import Rune

// MARK: - NumberField pointer scrubbing (`controls/number_field/scrub.rs`, upstream fdb9e7c4f)
//
// Pressing a scrub target enters `.pending` so clicks within `numberScrubDeadZone` focus the
// inner editor instead of scrubbing. Once horizontal travel exceeds the dead zone the machine
// enters `.active`, integrates incremental pointer deltas so mid-drag Shift (10x) and Alt (0.1x)
// modifier changes never jump, and tracks the drag with `Grip` so lost releases end cleanly with
// `ScrubPhase.ended`.

/// Default horizontal pointer travel in window points required for one `step` while scrubbing.
public let numberDefaultScrubRate: Float = 4.0

/// Click-versus-drag dead zone in window points.
public let numberScrubDeadZone: Float = 3.0

/// Lifecycle phase reported by `NumberField.onScrub` (`rune_kit::ScrubPhase`).
public enum ScrubPhase: Sendable, Equatable, Hashable {
    /// Scrubbing started after horizontal travel crossed the click dead zone.
    case began
    /// The scrubbed value changed during an active drag.
    case changed
    /// Scrubbing finished cleanly on pointer release or a lost release.
    case ended
    /// Scrubbing was cancelled with Escape and the starting value was restored.
    case cancelled
}

/// Unit payload for the scrub `Grip` (Swift's `()` is not `Equatable`).
public struct NumberScrubToken: Sendable, Equatable { public init() {} }

/// Explicit state of a `NumberField`'s scrub gesture (`scrub::ScrubState`).
public enum NumberScrubState: Sendable, Equatable {
    case idle
    case pending(press: Vec2, grip: Grip<NumberScrubToken>)
    case active(NumberScrubActive)

    public mutating func step(_ event: NumberScrubEvent, _ context: NumberScrubContext) -> Effects<NumberScrubEffect> {
        var effects = Effects<NumberScrubEffect>.none
        for effect in stepNumberScrub(&self, event, context) { effects.push(effect) }
        return effects
    }

    public var isIdle: Bool { if case .idle = self { return true }; return false }
}

public struct NumberScrubActive: Sendable, Equatable {
    public var lastX: Float
    public var startNumeric: Double
    public var restoreValue: Double?
    public var restoreText: String
    public var raw: Double
    public var current: Double
    public var precision: UInt8
    public var grip: Grip<NumberScrubToken>
}

/// Numeric constraints and live field snapshot passed into `stepNumberScrub`.
public struct NumberScrubContext {
    public var spec: NumberFieldSpec
    public var rate: Float
    public var currentValue: Double?
    public var currentText: String

    public init(spec: NumberFieldSpec, rate: Float, currentValue: Double?, currentText: String) {
        self.spec = spec
        self.rate = rate
        self.currentValue = currentValue
        self.currentText = currentText
    }
}

/// Input events fed into `stepNumberScrub`.
public enum NumberScrubEvent: Sendable, Equatable {
    /// Primary press went down on a scrub target at `point` (window points).
    case down(point: Vec2)
    /// Drag moved to `point` with the current Shift / Alt modifier state.
    case move(point: Vec2, shift: Bool, alt: Bool)
    /// Drag released or cancelled at `point`.
    case up(point: Vec2, cancelled: Bool, escaped: Bool)
    /// Passive pointer motion observed over the field (`Grip` lost-release check).
    case pointerMoved(point: Vec2)
}

/// Side effects returned by `stepNumberScrub` for the caller to apply.
public enum NumberScrubEffect: Sendable, Equatable {
    case began(Double)
    case changed(Double)
    case ended(Double)
    case cancelled(startNumeric: Double, restoreValue: Double?, restoreText: String, changed: Bool)
    /// Press released within the dead zone without scrubbing: focus the inner editor.
    case focusInput
}

public func normalizeNumberScrubRate(_ rate: Float) -> Float {
    rate.isFinite && rate > 0 ? rate : numberDefaultScrubRate
}

private func numberScrubModifierScale(shift: Bool, alt: Bool) -> Double {
    switch (shift, alt) {
    case (true, false): 10.0
    case (false, true): 0.1
    default: 1.0
    }
}

/// Advances `state` on `event` and returns the ordered effects to perform (`scrub::step`).
public func stepNumberScrub(
    _ state: inout NumberScrubState,
    _ event: NumberScrubEvent,
    _ ctx: NumberScrubContext
) -> [NumberScrubEffect] {
    let rate = normalizeNumberScrubRate(ctx.rate)
    let spec = ctx.spec
    switch event {
    case .down(let point):
        var effects: [NumberScrubEffect] = []
        if case .active(let a) = state {
            effects.append(.ended(a.current))
        }
        var grip = Grip<NumberScrubToken>.idle
        grip.press(NumberScrubToken(), at: point)
        state = .pending(press: point, grip: grip)
        return effects

    case .move(let point, let shift, let alt):
        switch state {
        case .idle:
            return []
        case .pending(let press, var grip):
            _ = grip.moved(to: point)
            state = .pending(press: press, grip: grip)
            let dx = point.x - press.x
            if !dx.isFinite || abs(dx) <= numberScrubDeadZone {
                return []
            }
            let startNumeric = spec.effectiveNumberRaw(ctx.currentText, ctx.currentValue) ?? spec.clamp(0.0)
            let scale = numberScrubModifierScale(shift: shift, alt: alt)
            let effStep = spec.step * scale
            let precision = spec.decimals
                ?? max(numberStepPrecisionInternal(step: spec.step, base: startNumeric), numberDecimalPlacesInternal(effStep))
            let deltaSteps = Double(dx) / Double(rate)
            let candidate = startNumeric + deltaSteps * effStep
            let raw = candidate.isFinite ? spec.clamp(candidate) : spec.clamp(startNumeric)
            let next = spec.clamp(numberRoundToDecimals(raw, precision))
            state = .active(NumberScrubActive(
                lastX: point.x,
                startNumeric: startNumeric,
                restoreValue: ctx.currentValue,
                restoreText: ctx.currentText,
                raw: raw,
                current: next,
                precision: precision,
                grip: grip
            ))
            return next != startNumeric ? [.began(startNumeric), .changed(next)] : [.began(startNumeric)]
        case .active(var a):
            _ = a.grip.moved(to: point)
            let dx = point.x - a.lastX
            a.lastX = point.x
            defer { state = .active(a) }
            if dx == 0 || !dx.isFinite {
                return []
            }
            let scale = numberScrubModifierScale(shift: shift, alt: alt)
            let effStep = spec.step * scale
            a.precision = spec.decimals ?? max(a.precision, numberDecimalPlacesInternal(effStep))
            let deltaSteps = Double(dx) / Double(rate)
            let candidate = a.raw + deltaSteps * effStep
            if candidate.isFinite {
                a.raw = spec.clamp(candidate)
            }
            let next = spec.clamp(numberRoundToDecimals(a.raw, a.precision))
            if next != a.current {
                a.current = next
                return [.changed(next)]
            }
            return []
        }

    case .up(let point, let cancelled, let escaped):
        let old = state
        state = .idle
        switch old {
        case .idle:
            return []
        case .pending(let press, _):
            let dist = hypot(point.x - press.x, point.y - press.y)
            if !cancelled && dist <= numberScrubDeadZone {
                return [.focusInput]
            }
            return []
        case .active(let a):
            if escaped {
                let changed = a.restoreValue != a.current
                return [.cancelled(
                    startNumeric: a.startNumeric,
                    restoreValue: a.restoreValue,
                    restoreText: a.restoreText,
                    changed: changed
                )]
            }
            return [.ended(a.current)]
        }

    case .pointerMoved(let point):
        switch state {
        case .idle:
            return []
        case .pending(let press, var grip):
            if grip.pointerMoved(to: point) != nil {
                state = .idle
            } else {
                state = .pending(press: press, grip: grip)
            }
            return []
        case .active(var a):
            if a.grip.pointerMoved(to: point) != nil {
                state = .idle
                return [.ended(a.current)]
            }
            state = .active(a)
            return []
        }
    }
}

/// Whether a drag ended because Escape cancelled it (`Drag::escaped`, upstream eab1bc147).
internal func numberDragEscaped(_ drag: Drag) -> Bool {
    drag.escaped()
}

public extension NumberFieldSpec {
    func effectiveNumberRaw(_ text: String, _ value: Double?) -> Double? {
        numberParseCommit(separators.ascii(text)) ?? value
    }

    /// Applies a scrubbed numeric value to `state`, updating the formatted display text and
    /// settling any draft error (`Spec::apply_scrub`).
    func applyScrub(_ state: inout NumberFieldState, _ value: Double) {
        let v = numberNormalizeZero(value)
        let formatted = format(v)
        if state.edit.text != formatted {
            state.edit.replaceText(formatted)
        }
        state.value = v
        state.committedText = formatted
        stepNumberDraft(&state.draft, .settled)
    }

    /// Restores the pre-scrub value and text after an Escape cancellation (`Spec::restore_scrub`).
    func restoreScrub(_ state: inout NumberFieldState, value: Double?, text: String) {
        if state.edit.text != text {
            state.edit.replaceText(text)
        }
        state.value = value.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        state.committedText = state.value.map { text.isEmpty ? format($0) : text }
        stepNumberDraft(&state.draft, .settled)
    }
}
