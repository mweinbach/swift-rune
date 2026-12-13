import Foundation
import Rune

// Port of `crates/rune-headless/src/dismiss.rs` (upstream `1dcbb2c30`): outside-press scrim
// and Escape dismissal helpers for custom overlays and popovers.

/// Composable overlay dismissal pairing an optional outside-press scrim with a surface wrapper
/// (either a modal focus trap with Escape dismissal or a non-modal Escape listener)
/// (`headless::Dismiss`).
public struct Dismiss<State> {
    private var scrim: El<State>?
    private var wrap: (El<State>) -> El<State>
    private var wheelOutside: Bool = false
    private var isModal: Bool = false

    private init(scrim: El<State>?, modal: Bool = false, wrap: @escaping (El<State>) -> El<State>) {
        self.isModal = modal
        self.scrim = scrim
        self.wrap = wrap
    }

    /// Creates a modal dismissal: mounts an outside-press scrim and traps focus inside the surface
    /// with `El.modalTx` (dismissing on Escape and outside presses).
    public static func modal(_ scrimKey: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss {
        let (s, wrap) = PopoverAnchor.dismissal(key: scrimKey, close: onDismiss)
        return Dismiss(scrim: s, modal: true, wrap: wrap)
    }

    /// `modal` whose callback also receives `Tx`.
    public static func modalTx(_ scrimKey: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss {
        let (s, wrap) = PopoverAnchor.dismissalTx(key: scrimKey, close: onDismiss)
        return Dismiss(scrim: s, modal: true, wrap: wrap)
    }

    /// Creates a non-modal dismissal: mounts an outside-press scrim and attaches `El.onEscape`
    /// without trapping Tab focus.
    public static func nonModal(_ scrimKey: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss {
        nonModalTx(scrimKey) { s, _ in onDismiss(&s) }
    }

    /// `nonModal` whose callback also receives `Tx`.
    public static func nonModalTx(_ scrimKey: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss {
        Dismiss(
            scrim: PopoverAnchor.scrimTx(key: scrimKey, onClose: onDismiss),
            wrap: { e in e.onEscape(onDismiss) }
        )
    }

    /// Creates an Escape-only dismissal without mounting an outside-press scrim.
    public static func escapeOnlyTx(_ onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss {
        Dismiss(scrim: nil, wrap: { e in e.onEscape(onDismiss) })
    }

    /// Dismisses a modal surface on a non-momentum wheel outside it and forwards that wheel to
    /// what lies beneath (`El.modalWheelOutside`).
    public func modalWheelOutside(_ enabled: Bool) -> Dismiss {
        var copy = self
        copy.wheelOutside = enabled
        return copy
    }

    /// Pushes the optional scrim into `layer` and returns `surface` wrapped with modal or Escape
    /// dismissal.
    public static func modalHandler(_ key: String, _ handler: TxHandler) -> Dismiss {
        modalTx(key, onDismiss: handler.call)
    }

    public static func nonModalHandler(_ key: String, _ handler: TxHandler) -> Dismiss {
        nonModalTx(key, onDismiss: handler.call)
    }

    /// Outside clicks dismiss the surface. Escape remains available to the content.
    public static func outsideOnly(_ key: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss {
        outsideOnlyTx(key) { state, _ in onDismiss(&state) }
    }

    public static func outsideOnlyTx(_ key: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss {
        Dismiss(scrim: PopoverAnchor.scrimTx(key: key, onClose: onDismiss), wrap: { $0 })
    }

    public static func outsideOnlyHandler(_ key: String, _ handler: TxHandler) -> Dismiss {
        outsideOnlyTx(key, onDismiss: handler.call)
    }

    public static func escapeOnlyHandler(_ handler: TxHandler) -> Dismiss {
        escapeOnlyTx(handler.call)
    }

    public func mount(_ surface: El<State>, layer: inout [El<State>]) -> El<State> {
        mount(surface, anchor: nil, layer: &layer)
    }

    public func mountAnchored(_ surface: El<State>, anchorKey: String, layer: inout [El<State>]) -> El<State> {
        mount(surface, anchor: anchorKey, layer: &layer)
    }

    private func mount(_ surface: El<State>, anchor: String?, layer: inout [El<State>]) -> El<State> {
        if var scrim {
            if !isModal {
                if let anchor { scrim = scrim.anchoredBackdrop(anchor) }
                if wheelOutside { scrim = scrim.wheelDismissBelow() }
            }
            layer.append(scrim)
        }
        let out = wrap(surface)
        return isModal && wheelOutside ? out.modalWheelOutside(true) : out
    }
}

extension Headless {
    public static func outsideDismissHandler<State>(_ key: String, _ handler: TxHandler) -> El<State> {
        outsideDismissTx(key, onDismiss: handler.call)
    }

    public static func escapeDismissHandler<State>(_ surface: El<State>, _ handler: TxHandler) -> El<State> {
        surface.onEscapeHandler(handler)
    }

    public static func modalDismissHandler<State>(_ key: String, _ handler: TxHandler) -> Dismiss<State> {
        .modalHandler(key, handler)
    }

    public static func outsideDismiss<State>(_ key: String, onDismiss: @escaping (inout State) -> Void) -> El<State> {
        PopoverAnchor.scrim(key: key, onClose: onDismiss)
    }

    /// `outsideDismiss` whose callback also receives `Tx` for focus, scroll, or announcements.
    public static func outsideDismissTx<State>(_ key: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> El<State> {
        PopoverAnchor.scrimTx(key: key, onClose: onDismiss)
    }

    /// Wires `Escape` dismissal onto a non-modal surface using `El.onEscape`.
    public static func escapeDismiss<State>(_ surface: El<State>, onDismiss: @escaping (inout State) -> Void) -> El<State> {
        surface.onEscape { s, _ in onDismiss(&s) }
    }

    /// `escapeDismiss` whose callback also receives `Tx`.
    public static func escapeDismissTx<State>(_ surface: El<State>, onDismiss: @escaping (inout State, inout Tx) -> Void) -> El<State> {
        surface.onEscape(onDismiss)
    }

    /// Convenience constructor for `Dismiss.modal`.
    public static func modalDismiss<State>(_ scrimKey: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss<State> {
        .modal(scrimKey, onDismiss: onDismiss)
    }

    /// Convenience constructor for `Dismiss.modalTx`.
    public static func modalDismissTx<State>(_ scrimKey: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss<State> {
        .modalTx(scrimKey, onDismiss: onDismiss)
    }
}
