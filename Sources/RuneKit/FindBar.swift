import Rune

public enum FindBarAppearance: Sendable, Hashable {
    case floating, inline
}

/// A bar often rebuilds between a press and release. Preserve the key-down
/// decision for this window, including a deliberate refusal to consume Enter.
private final class FindBarReleaseGate {
    var enter: Bool?
    var escape = false

    func take(_ event: KeyEvent) -> Bool? {
        if event.isFindStep {
            defer { enter = nil }
            return enter
        }
        if event.isFindEscape && escape {
            escape = false
            return true
        }
        return nil
    }
}

private extension KeyEvent {
    var isFindStep: Bool { key == .enter && !mods.cmd && !mods.ctrl && !mods.alt && !mods.logo }
    var isFindEscape: Bool { key == .escape && mods == .none }
}

internal func findBarStatus(
    _ query: String, matches: (active: Int?, total: Int)?, custom: String?
) -> (text: String, missing: Bool)? {
    if let custom { return custom.isEmpty ? nil : (custom, false) }
    guard let matches, !query.isEmpty else { return nil }
    guard matches.total > 0 else { return (RuneLabels.shared.label(for: .noMatches), true) }
    let current = matches.active.map { min(max(0, $0), matches.total - 1) + 1 } ?? 0
    return (RuneLabels.shared.label(for: .matchCount(current, matches.total)), false)
}

/// A nonmodal search landmark. The caller owns matching, search options and
/// dismissal. Enter advances, Shift-Enter goes back and Escape dismisses.
public struct FindBar<State>: EditableField {
    public var editActions = Headless.EditActs<State>()

    private let edit: TextEdit
    private var look = FindBarAppearance.floating
    private var widthOverride: Float??
    private var size = ControlSize.regular
    private var visual = ControlVisualState.rest
    private var results: (active: Int?, total: Int)?
    private var status: String?
    private var showIcon = true
    private var fieldKey = "query"
    private var direction: Direction?
    private var controls: [El<State>] = []
    private var barLabel: String?
    private var hint: String?
    private var fieldLabel: String?
    private var previous: String?
    private var next: String?
    private var close: String?
    private var previousKey: String?
    private var nextKey: String?
    private var closeKey: String?
    private var enter: ((inout State, Bool, inout Tx) -> Bool)?
    private var step: ((inout State, Bool, inout Tx) -> Void)?
    private var dismiss: TxHandler?
    private var keyDown: ((inout State, KeyEvent, inout Tx) -> Bool)?
    private var keyUp: ((inout State, KeyEvent, inout Tx) -> Bool)?

    public init(_ edit: TextEdit) { self.edit = edit }
    public init(_ state: State, _ path: WritableKeyPath<State, TextEdit>) {
        self.init(state[keyPath: path])
        editActions.edit(path)
    }

    private func with(_ f: (inout Self) -> Void) -> Self { var c = self; f(&c); return c }
    public func appearance(_ value: FindBarAppearance) -> Self { with { $0.look = value } }
    /// Pass nil to fill the available width in either appearance.
    public func width(_ value: Float?) -> Self { with { $0.widthOverride = .some(value) } }
    public func controlSize(_ value: ControlSize) -> Self { with { $0.size = value } }
    public func state(_ value: ControlVisualState) -> Self { with { $0.visual = value } }
    public func disabled(_ on: Bool = true) -> Self { on ? state(.disabled) : self }
    public func matches(active: Int?, total: Int) -> Self { with { $0.results = (active, max(0, total)) } }
    public func statusText(_ value: String) -> Self { with { $0.status = value } }
    public func label(_ value: String) -> Self { with { $0.barLabel = kitNonblank(value) } }
    public func placeholder(_ value: String) -> Self { with { $0.hint = value } }
    public func inputLabel(_ value: String) -> Self { with { $0.fieldLabel = kitNonblank(value) } }
    public func previousLabel(_ value: String) -> Self { with { $0.previous = kitNonblank(value) } }
    public func nextLabel(_ value: String) -> Self { with { $0.next = kitNonblank(value) } }
    public func closeLabel(_ value: String) -> Self { with { $0.close = kitNonblank(value) } }
    public func previousShortcut(_ value: String) -> Self { with { $0.previousKey = value } }
    public func nextShortcut(_ value: String) -> Self { with { $0.nextKey = value } }
    public func closeShortcut(_ value: String) -> Self { with { $0.closeKey = value } }
    public func showSearchIcon(_ on: Bool = true) -> Self { with { $0.showIcon = on } }
    public func inputKey(_ value: String) -> Self { with { $0.fieldKey = value.isEmpty ? "query" : value } }
    public func dir(_ value: Direction) -> Self { with { $0.direction = value } }
    public func option(_ control: El<State>) -> Self { with { $0.controls.append(control) } }
    public func options(_ values: some Sequence<El<State>>) -> Self { with { $0.controls.append(contentsOf: values) } }
    public func onEnter(_ f: @escaping (inout State, Bool, inout Tx) -> Bool) -> Self { with { $0.enter = f } }
    public func onStep(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.step = f } }
    public func onClose(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.dismiss = TxHandler(f) } }
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.keyDown = f } }
    public func onKeyUp(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.keyUp = f } }
    public func onInputPaste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> Self {
        with { $0.editActions.paste(f) }
    }
    public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.editActions.blur(f) } }
    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        with { $0.editActions.focusChange(f) }
    }

    public func build(_ k: Kit) -> El<State> {
        let disabled = visual == .disabled
        let stepDisabled = disabled || results?.total == 0
        let buttonSide = k.iconButtonMetrics(size).size
        let inputHeight = max(buttonSide, k.ty.uiCompact.resolvedLineHeight + 8)
        let fallback = RuneLabels.shared.label(for: .search(nil))
        let placeholder = hint ?? fallback
        let label = fieldLabel ?? barLabel ?? kitNonblank(placeholder) ?? fallback
        var field = TextInput<State>(edit).plain().inputMode(.search).width(nil).height(inputHeight)
            .placeholder(placeholder).label(label).state(visual).withEdits(editActions)
        if showIcon { field = field.leadingIcon(k.glyph.search).leadingIconSize(k.textSize(14)) }
        if let direction { field = field.dir(direction) }

        let (enter, step, dismiss) = (self.enter, self.step, self.dismiss)
        let (keyDown, keyUp) = (self.keyDown, self.keyUp)
        let hasEnter = enter != nil || step != nil
        let hasClose = dismiss != nil
        let needsKeys = keyDown != nil || keyUp != nil || hasEnter || hasClose
        let gate = !disabled && needsKeys ? runtimeSlot { FindBarReleaseGate() }.value : nil
        if let gate, keyDown != nil || hasEnter || hasClose {
            let snapshotComposing = edit.preedit != nil
            let read = editActions.reader
            field = field.onKey { state, event, tx in
                if keyDown?(&state, event, &tx) == true {
                    if event.isFindStep { gate.enter = true }
                    if event.isFindEscape { gate.escape = true }
                    return true
                }
                if let read {
                    guard let current = read(state), current.preedit == nil else { return false }
                } else if snapshotComposing { return false }
                if event.isFindStep {
                    let forward = !event.mods.shift
                    if let enter {
                        let consumed = enter(&state, forward, &tx)
                        gate.enter = consumed
                        return consumed
                    }
                    if let step {
                        step(&state, forward, &tx)
                        gate.enter = true
                        return true
                    }
                }
                if event.isFindEscape, let dismiss {
                    if !tx.keyRepeat() { dismiss.call(&state, &tx) }
                    gate.escape = true
                    return true
                }
                return false
            }
        }

        let c = k.c
        let edge = k.forced == nil ? c.borderBase : c.textBase
        var bar: El<State> = row().role(.search).label(barLabel ?? fallback).gap(4).centerY()
        switch look {
        case .floating:
            bar = bar.p(4).rounded(k.radius.md).bg(c.surfaceRaised)
            bar = k.forced != nil ? bar.border(1, edge) : k.elevate(bar.border(0.5, edge), k.elevation.floating)
        case .inline:
            bar = bar.px(8).py(4).bg(c.layer01).borderSides(bottom: 1, color: edge)
        }
        let width = widthOverride ?? (look == .floating ? 340 : nil)
        bar = width.map { bar.w(max(1, kitNonNeg($0))) } ?? bar.wFull()
        bar = bar.child(field.build(k).key(fieldKey).grow(1).shrink(1).minW(0))
        if !controls.isEmpty {
            var options: El<State> = row().key("options").gap(2).centerY()
            for control in controls { options = options.child(control) }
            bar = bar.child(disabled ? options.disabled() : options)
        }
        if let status = findBarStatus(edit.text, matches: results, custom: status) {
            let color = k.forced != nil ? c.textBase : (status.missing ? c.danger.fg : c.textMuted)
            let value: El<State> = text(status.text).key("label").font(k.ty.small.features("'tnum' 1"))
                .color(color).a11yHidden()
            let node = row().key("status").role(.status).label(status.text).liveRegion(.polite)
                .px(4).centerY().child(value)
            bar = bar.child(k.disabledDim(node, disabled))
        }
        func button(_ key: String, _ glyph: SVGIcon, _ label: String?, _ fallback: RuneLabel,
                    shortcut: String?, disabled: Bool) -> IconButton<State> {
            var b = IconButton<State>(key: key, svg: glyph).variant(.ghostMuted).controlSize(size)
                .label(label ?? RuneLabels.shared.label(for: fallback)).disabled(disabled)
            if let shortcut { b = b.shortcut(shortcut) }
            return b
        }
        var prev = button("prev", k.glyph.chevronUp, previous, .previousMatch, shortcut: previousKey, disabled: stepDisabled)
        var next = button("next", k.glyph.chevronDown, next, .nextMatch, shortcut: nextKey, disabled: stepDisabled)
        var close = button("close", k.glyph.close, close, .close, shortcut: closeKey, disabled: disabled)
        if !stepDisabled, let step {
            prev = prev.onPress { state, tx in step(&state, false, &tx) }
            next = next.onPress { state, tx in step(&state, true, &tx) }
        }
        if !disabled, let dismiss { close = close.onPress(dismiss) }
        bar = bar.child(el().key("divider").size(1, (buttonSide - 8).clamped(to: 10...20))
            .mx(2).bg(edge).a11yHidden())
            .child(prev.build(k).keepsTextSelection().pressOnReturn())
            .child(next.build(k).keepsTextSelection().pressOnReturn())
            .child(close.build(k).pressOnReturn())
        if let gate, let dismiss {
            bar = bar.onKey { state, event, tx in
                guard event.isFindEscape else { return false }
                if !tx.keyRepeat() { dismiss.call(&state, &tx) }
                gate.escape = true
                return true
            }
        }
        if let gate, keyUp != nil || hasEnter || hasClose {
            bar = bar.onKeyUp { state, event, tx in
                let pending = gate.take(event)
                if keyUp?(&state, event, &tx) == true { return true }
                if let pending { return pending }
                return tx.focused() != nil && ((hasEnter && event.isFindStep) || (hasClose && event.isFindEscape))
            }
        }
        return bar
    }
}
