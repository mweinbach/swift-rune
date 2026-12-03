// `El.modalScope` — host-container modal isolation (`crates/rune/src/el/focus.rs::El::modal_scope`,
// upstream e8ce021c5 #3176). Runtime resolution and isolation live in `Runtime/ModalScope.swift`.

/// `El.runtimeExtras` keys for modal scoping (`ModalSpec::scope`).
internal enum ModalScopeExtras {
    static let host = "modalScopeHost"
}

extension El {
    /// Scope this modal's isolation to the container keyed `host` (nearest enclosing ancestor of
    /// the modal or its anchor first, then any live match). Only content inside `host` outside
    /// this modal becomes inert (pointer, hover, keyboard, `keyLayer`, and accessibility);
    /// controls outside `host` stay live, while Tab traps inside the modal once focus is in it.
    /// An enclosing whole-window modal still takes precedence. Empty or unresolved `host` falls
    /// back to whole-window isolation. Ignored on non-modals (`El::modal_scope`).
    public func modalScope(_ host: String) -> Self {
        guard isModal else { return self }
        var copy = self
        if host.isEmpty {
            if copy.runtimeExtra(ModalScopeExtras.host) != nil {
                copy.ensureCold().runtimeExtras[ModalScopeExtras.host] = nil
            }
        } else {
            copy.ensureCold().runtimeExtras[ModalScopeExtras.host] = host
        }
        return copy
    }

    /// The `El.modalScope` host selector of this modal, if any (`ModalSpec::scope`).
    internal var modalScopeHost: String? {
        guard isModal, let key = runtimeExtra(ModalScopeExtras.host) as? String, !key.isEmpty else { return nil }
        return key
    }
}
