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
internal let numberDefaultScrubRate: Float = 4.0

/// Click-versus-drag dead zone in window points.
internal let numberScrubDeadZone: Float = 3.0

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
internal struct NumberScrubToken: Sendable, Equatable {}

/// Explicit state of a `NumberField`'s scrub gesture (`scrub::ScrubState`).
internal enum NumberScrubState: Sendable, Equatable {
    case idle
    case pending(press: Vec2, grip: Grip<NumberScrubToken>)
    case active(NumberScrubActive)

    var isIdle: Bool { if case .idle = self { return true }; return false }
}

internal struct NumberScrubActive: Sendable, Equatable {
    var lastX: Float
    var startNumeric: Double
    var restoreValue: Double?
    var restoreText: String
    var raw: Double
    var current: Double
    var precision: UInt8
    var grip: Grip<NumberScrubToken>
}

/// Numeric constraints and live field snapshot passed into `stepNumberScrub`.
internal struct NumberScrubContext {
    var spec: NumberFieldSpec
    var rate: Float
    var currentValue: Double?
    var currentText: String
}

/// Input events fed into `stepNumberScrub`.
internal enum NumberScrubEvent: Sendable, Equatable {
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
internal enum NumberScrubEffect: Sendable, Equatable {
    case began(Double)
    case changed(Double)
    case ended(Double)
    case cancelled(startNumeric: Double, restoreValue: Double?, restoreText: String, changed: Bool)
    /// Press released within the dead zone without scrubbing: focus the inner editor.
    case focusInput
}

internal func normalizeNumberScrubRate(_ rate: Float) -> Float {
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
internal func stepNumberScrub(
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
///
/// TODO(s1-runtime): replace with `drag.escaped()` once `Drag.isEscaped` lands in Rune; until
/// then this reads the stored property reflectively so kit keeps building on either side.
internal func numberDragEscaped(_ drag: Drag) -> Bool {
    for child in Mirror(reflecting: drag).children where child.label == "isEscaped" {
        return (child.value as? Bool) ?? false
    }
    return false
}

extension NumberFieldSpec {
    func effectiveNumberRaw(_ text: String, _ value: Double?) -> Double? {
        numberParseCommit(text) ?? value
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
        stepNumberDraft(&state.draft, .settled)
    }

    /// Restores the pre-scrub value and text after an Escape cancellation (`Spec::restore_scrub`).
    func restoreScrub(_ state: inout NumberFieldState, value: Double?, text: String) {
        if state.edit.text != text {
            state.edit.replaceText(text)
        }
        state.value = value.flatMap { $0.isFinite ? numberNormalizeZero($0) : nil }
        stepNumberDraft(&state.draft, .settled)
    }
}

/// Applies scrub effects to the bound state and fires callbacks (`wiring::apply_scrub_effects`).
internal func applyNumberScrubEffects<State>(
    _ s: inout State,
    _ tx: inout Tx,
    kp: WritableKeyPath<State, NumberFieldState>,
    spec: NumberFieldSpec,
    inputKey: String,
    onChange: ((inout State, Double?, inout Tx) -> Void)?,
    onCommit: ((inout State, Double?, inout Tx) -> Void)?,
    onScrub: ((inout State, Double, ScrubPhase, inout Tx) -> Void)?,
    _ effects: [NumberScrubEffect]
) {
    if effects.isEmpty {
        tx.liveOnly()
        return
    }
    for effect in effects {
        switch effect {
        case .began(let start):
            onScrub?(&s, start, .began, &tx)
        case .changed(let value):
            spec.applyScrub(&s[keyPath: kp], value)
            if let onScrub {
                onScrub(&s, value, .changed, &tx)
            } else {
                onChange?(&s, value, &tx)
            }
        case .ended(let value):
            if let onScrub {
                onScrub(&s, value, .ended, &tx)
            } else if let onCommit {
                let committed = s[keyPath: kp].value
                onCommit(&s, committed, &tx)
            }
        case .cancelled(let start, let restoreValue, let restoreText, let changed):
            spec.restoreScrub(&s[keyPath: kp], value: restoreValue, text: restoreText)
            if let onScrub {
                onScrub(&s, start, .cancelled, &tx)
            } else if changed {
                onChange?(&s, restoreValue, &tx)
            }
        case .focusInput:
            if !s[keyPath: kp].isFocused {
                let end = s[keyPath: kp].edit.text.utf8.count
                s[keyPath: kp].edit.setCaret(end)
                tx.focus(inputKey)
            }
        }
    }
}
