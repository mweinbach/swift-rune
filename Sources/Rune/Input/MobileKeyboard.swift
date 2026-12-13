import Foundation

extension Runtime {
    /// Set only when a touch wins a field tap, after interception and scroll
    /// arbitration. Dismissing the IME does not itself move focus.
    func takeFieldTap() -> Bool {
        defer { inputMachines.fieldTap = false }
        return inputMachines.fieldTap
    }

    struct MobileField {
        let path: String
        let index: Int
        let mode: InputMode
        let autofill: Autofill?
        let edit: TextEdit
        let secure: Bool
    }

    func mobileEditableField() -> MobileField? {
        guard let path = focusedPath, let i = currentNodeIndex(path),
              canFocusIndex(i), !isNodeReadOnly(i), !isNodeDisabled(i), !subtreeExiting(i) else { return nil }
        let el = flatNodes[i].el
        guard el.hasEditAccess, let lens = el.handlers.activeEditLens(in: state) else { return nil }
        let edit = lens.get(state)
        return MobileField(path: path, index: i, mode: el._cold?.inputMode ?? .text,
                           autofill: el._cold?.autofill, edit: edit,
                           secure: edit.isSecure || isInSecureTextQuerySubtree(i))
    }

    func mobileAppEditor() -> Int? {
        // A host edit can follow a commit before the next paint. Sample the
        // committed tree, never the cursor rectangle of the previous frame.
        if inputMachines.appImeCursors?.generation != layoutCommitGen {
            let indices = flatNodes.indices.filter { flatNodes[$0].el.isImeCursor }
            inputMachines.appImeCursors = (layoutCommitGen, indices)
        }
        return inputMachines.appImeCursors?.indices.first { i in
            guard flatNodes.indices.contains(i), keyReleaseAllowed(i), !isNodeDisabled(i) else { return false }
            let node = flatNodes[i]
            return !node.isHidden && node.ancestorIndex == node.parentIndex
        }
    }

    func iosKeyboardSample(includeText: Bool = true, fullDocument: Bool = false) -> IOSKeyboardSample? {
        let generation = inputMachines.compositionGeneration
        if let field = mobileEditableField() {
            guard let traits = IOSKeyboardTraits(mode: field.mode, singleLine: !field.edit.multiline,
                                                 secure: field.secure, autofill: field.autofill) else { return nil }
            let target = IOSKeyboardTarget.field(path: field.path, focus: keymapState.focusGeneration,
                                                  composition: generation)
            var sample = IOSKeyboardSample(target: target, traits: traits)
            guard includeText else { return sample }
            if field.secure {
                sample.secureNonempty = !field.edit.text.isEmpty
            } else {
                let edit = field.edit
                sample.preedit = edit.preedit.map { ImePreedit(text: $0.text, cursorUTF8: $0.cursor) }
                // Keep Swift's public whole-document bridge. A live responder
                // advertises the same bounded paragraph window as the other IMEs.
                if fullDocument {
                    sample.surrounding = ImeText(text: edit.text, selectionUTF8: edit.selectedUTF8Range)
                } else if sample.preedit == nil {
                    sample.surrounding = edit.imeTextSnapshot()
                }
            }
            return sample
        }
        guard let index = mobileAppEditor() else { return nil }
        let cursor = flatNodes[index]
        let traits = IOSKeyboardTraits(purpose: cursor.el.imePurposeValue)
        let target = IOSKeyboardTarget.app(path: cursor.path, composition: generation)
        var sample = IOSKeyboardSample(target: target, traits: traits)
        if includeText, !traits.secure,
           inputMachines.appImeOwner == nil || inputMachines.appImeOwner == cursor.path,
           case .composing(let text) = inputMachines.appIme.composition {
            sample.preedit = ImePreedit(text: text)
        }
        return sample
    }

    /// Scope composition and key-release suppression to the platform's
    /// current editor. A field event never falls through to an app editor.
    func mobileIme(_ ime: ImeEvent, appOwner: String? = nil, at now: Double) -> Bool {
        let composing = appOwner == nil ? focusedPreedit() != nil : inputMachines.appIme.isComposing
        let active: Bool
        switch ime {
        case .preedit(let text, _, _), .commit(let text):
            if appOwner == nil && !composing && text.isEmpty { return false }
            active = composing || !text.isEmpty
        case .select: active = composing
        case .enabled, .disabled: active = false
        }
        if active { cancelPendingKeySequence() }
        let handled: Bool
        if let appOwner {
            if onIme != nil { inputMachines.appImeOwner = appOwner }
            handled = dispatchAppIme(ime.shellEvent, at: now)
        } else {
            handled = applyImeToFocusedField(ime, at: now)
        }
        if handled && active { inputMachines.keyReleases.imeTookKey() }
        return handled
    }

    /// Recheck the target after each routed action. Even two edits from a
    /// single autocorrection can be separated by an onChange focus transfer.
    @discardableResult
    func deliverIOSKeyboard(_ delivery: IOSKeyboardSession.Delivery, at now: Double) -> Bool {
        if checksPasteOrdering, deferForPaste(.edit, at: now, composition: delivery.compositionAfterDispatch, { rt, time in
            _ = rt.deliverIOSKeyboard(delivery, at: time)
        }) { return true }
        var changed = false
        for edit in delivery.edits {
            let mark = noteInput(at: now, routed: true)
            defer { endInputDispatch(mark, queuedAction: true) }
            flushPendingCommitIfNeeded(at: now)
            guard let sample = iosKeyboardSample(includeText: false),
                  sample.target == delivery.target, sample.traits.secure == delivery.secure else { break }
            dismissHelp(at: now)
            let handled: Bool
            switch edit {
            case .key(let key):
                handled = keyDown(KeyEvent(key: key), at: now)
            case .ime(let ime):
                if delivery.secure {
                    guard case .commit(let value) = ime, !value.isEmpty else { continue }
                    handled = keyDown(KeyEvent(key: .text(value)), at: now)
                } else {
                    switch delivery.target {
                    case .field: handled = mobileIme(ime, at: now)
                    case .app(let path, _): handled = mobileIme(ime, appOwner: path, at: now)
                    }
                }
            case .finish:
                handled = finishIOSKeyboard(delivery.target, secure: delivery.secure, at: now)
            }
            changed = handled || changed
        }
        return changed
    }

    /// UIKit itself finished composition. Leave the host reset flag and
    /// generation alone so an immediately following selection is still valid.
    private func finishIOSKeyboard(_ target: IOSKeyboardTarget, secure: Bool, at now: Double) -> Bool {
        guard !secure else { return false }
        switch target {
        case .field:
            guard let preedit = focusedPreedit(), !preedit.text.isEmpty else { return false }
            inputMachines.keyReleases.clearImeEat()
            return applyImeToFocusedField(.commit(preedit.text), at: now)
        case .app(let path, _):
            guard inputMachines.appImeOwner == nil || inputMachines.appImeOwner == path else { return false }
            return finishAppImeComposition(at: now)
        }
    }

    @discardableResult
    func closeIOSKeyboard(_ target: IOSKeyboardTarget, at now: Double) -> Bool {
        if checksPasteOrdering, deferForPaste(.edit, at: now, composition: false, { rt, time in
            _ = rt.closeIOSKeyboard(target, at: time)
        }) { return true }
        flushPendingCommitIfNeeded(at: now)
        if let sample = iosKeyboardSample(includeText: false), sample.target == target {
            return finishIOSKeyboard(target, secure: sample.traits.secure, at: now)
        }
        guard case .app(let path, _) = target else { return false }
        return cancelMobileAppComposition(owner: path, at: now)
    }

    /// A marked string belongs to the editor that started it. A replacement
    /// editor must neither inherit it nor receive a commit as the old one closes.
    func cancelMobileAppComposition(owner: String, at now: Double) -> Bool {
        guard inputMachines.appImeOwner == owner, inputMachines.appIme.isComposing else { return false }
        inputMachines.keyReleases.clearImeEat()
        guard onIme != nil else {
            inputMachines.appImeOwner = nil
            inputMachines.appIme.step(.disabled)
            return false
        }
        return dispatchAppIme(.preedit(ImePreedit(text: "")), at: now)
    }
}
