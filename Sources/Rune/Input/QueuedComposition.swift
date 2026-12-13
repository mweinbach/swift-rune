extension ImeEvent {
    var compositionAfterDispatch: Bool? {
        switch self {
        case .preedit(let text, _, _): !text.isEmpty
        case .commit, .disabled: false
        case .enabled, .select: nil
        }
    }
}

extension Ime {
    var compositionAfterDispatch: Bool? {
        switch self {
        case .preedit(let mark): !mark.text.isEmpty
        case .commit, .disabled, .cancel: false
        case .enabled, .select, .deleteSurrounding: nil
        }
    }
}

extension IOSKeyboardSession.Delivery {
    var compositionAfterDispatch: Bool? {
        for edit in edits.reversed() {
            switch edit {
            case .ime(let event):
                if let flag = event.compositionAfterDispatch { return flag }
            case .finish: return false
            case .key: break
            }
        }
        return nil
    }
}

extension Runtime {
    /// Whether marked text is visible after pending keyboard edits.
    func hasVisibleOrQueuedImeComposition() -> Bool {
        clipboardRouting.pastes.queuedComposition ?? isAnyImeComposing
    }

    /// An empty platform start marker holds a dead-key session open even
    /// before marked text arrives. A queued commit or close ends that session.
    func hasActiveOrQueuedImeComposition() -> Bool {
        clipboardRouting.pastes.queuedComposition ?? (isAnyImeComposing || inputMachines.hostIme.emptyPreedit)
    }
}
