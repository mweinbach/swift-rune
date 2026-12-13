import Foundation

/// Tracks an app-managed IME composition when `App.onIme` handles preedit for a custom
/// `El.imeCursor()` surface (`crates/rune/src/runtime/input/app_ime.rs`).
public struct AppImeState: Sendable {
    public enum Composition: Equatable, Sendable {
        case idle
        case composing(String)
    }

    public private(set) var composition: Composition = .idle

    public init() {}

    public var isComposing: Bool {
        if case .composing = composition { return true }
        return false
    }

    public mutating func step(_ ime: Ime) {
        switch ime {
        case .preedit(let pre):
            composition = pre.text.isEmpty ? .idle : .composing(pre.text)
        case .commit, .disabled:
            composition = .idle
        case .enabled, .select, .cancel, .deleteSurrounding:
            break
        }
    }

    public mutating func takeComposingText() -> String? {
        guard case .composing(let text) = composition else { return nil }
        composition = .idle
        return text
    }
}

extension Runtime {
    /// Steps `AppImeState` and invokes `onIme` when the app handles IME (no focused `textInput`,
    /// an active app composition still ending, or lifecycle `.enabled`/`.disabled`).
    internal func dispatchAppIme(_ ime: Ime, at now: Double, why: UInt16 = CommitWhy.input) -> Bool {
        let wasComposing = inputMachines.appIme.isComposing
        var cleared = false
        if case .disabled = ime, !wasComposing, isAnyImeComposing {
            cleared = applyImeToFocusedField(.preedit("", cursorUTF8: nil, clauses: []), at: now)
        }
        guard let hook = routedAppIme else { return cleared }
        inputMachines.appIme.step(ime)
        if !inputMachines.appIme.isComposing { inputMachines.appImeOwner = nil }
        var tx = makeTx(at: now)
        if case .disabled = ime, wasComposing {
            inputMachines.keyReleases.clearImeEat()
            cleared = invokeInputHandler(&tx, onFailure: true) { state, tx in
                hook(&state, .preedit(ImePreedit(text: "")), &tx)
            }
        }
        let handled = Tx.took(invokeInputHandler(&tx, onFailure: true) { state, tx in hook(&state, ime, &tx) } || cleared, &tx)
        applyTx(tx, at: now, markDirtyIfNotLiveOnly: handled, why: why)
        return handled
    }

    /// Commits any open `AppImeState` composition via `onIme(.commit(...))`.
    internal func finishAppImeComposition(at now: Double, why: UInt16 = CommitWhy.input) -> Bool {
        guard let text = inputMachines.appIme.takeComposingText() else { return false }
        inputMachines.appImeOwner = nil
        inputMachines.keyReleases.clearImeEat()
        return dispatchAppIme(.commit(text), at: now, why: why)
    }

    /// Dispatches a shell/test `Ime` event through the focused text field or app `onIme` (`Runtime::ime`).
    @discardableResult
    public func ime(_ event: Ime, at now: Double? = nil) -> Bool {
        let t = now ?? currentTime
        if checksPasteOrdering, deferForPaste(.edit, at: t, composition: event.compositionAfterDispatch, { rt, time in
            _ = rt.ime(event, at: time)
        }) { return true }
        let inputMark = noteInput(at: t, routed: true)
        defer { endInputDispatch(inputMark, queuedAction: true) }
        flushPendingCommitIfNeeded(at: t)
        let activeIme: Bool = {
            if isAnyImeComposing { return true }
            switch event {
            case .preedit(let pre): return !pre.text.isEmpty
            case .commit(let s): return !s.isEmpty
            case .enabled, .disabled, .select, .cancel, .deleteSurrounding: return false
            }
        }()
        if activeIme { cancelPendingKeySequence() }
        let appOnly: Bool = {
            if inputMachines.appIme.isComposing { return true }
            switch event {
            case .enabled, .disabled: return true
            default: return !hasFocusedTextInput
            }
        }()
        if appOnly {
            let ran = dispatchAppIme(event, at: t)
            if ran && activeIme { inputMachines.keyReleases.imeTookKey() }
            return ran
        }
        let ran: Bool
        switch event {
        case .preedit(let pre):
            ran = applyImeToFocusedField(.preedit(pre.text, cursorUTF8: pre.cursorUTF8, clauses: pre.clauses), at: t)
        case .commit(let s):
            ran = applyImeToFocusedField(.commit(s), at: t)
        case .select(let range):
            ran = applyImeToFocusedField(.select(range), at: t)
        case .cancel:
            ran = applyImeToFocusedField(.preedit("", cursorUTF8: nil, clauses: []), at: t)
        case .deleteSurrounding:
            ran = false
        case .enabled, .disabled:
            ran = false
        }
        if ran && activeIme { inputMachines.keyReleases.imeTookKey() }
        return ran
    }
}
