import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/dismiss.rs` (upstream `1dcbb2c30`): outside-press scrim
// and Escape dismissal helpers for custom overlays and popovers.

/// Composable overlay dismissal pairing an optional outside-press scrim with a surface wrapper
/// (either a modal focus trap with Escape dismissal or a non-modal Escape listener)
/// (`headless::Dismiss`).
public struct Dismiss<State> {
    private var scrim: El<State>?
    private var wrap: (El<State>) -> El<State>
    private var wheelOutside: Bool = false

    private init(scrim: El<State>?, wrap: @escaping (El<State>) -> El<State>) {
        self.scrim = scrim
        self.wrap = wrap
    }

    /// Creates a modal dismissal: mounts an outside-press scrim and traps focus inside the surface
    /// with `El.modalTx` (dismissing on Escape and outside presses).
    public static func modal(_ scrimKey: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss {
        let (s, wrap) = PopoverAnchor.dismissal(key: scrimKey, close: onDismiss)
        return Dismiss(scrim: s, wrap: wrap)
    }

    /// `modal` whose callback also receives `Tx`.
    public static func modalTx(_ scrimKey: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss {
        let (s, wrap) = PopoverAnchor.dismissalTx(key: scrimKey, close: onDismiss)
        return Dismiss(scrim: s, wrap: wrap)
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
    public func mount(_ surface: El<State>, layer: inout [El<State>]) -> El<State> {
        if let scrim {
            layer.append(scrim)
        }
        var out = wrap(surface)
        if wheelOutside {
            out = out.modalWheelOutside(true)
        }
        return out
    }
}

extension Headless {
    /// A full-window transparent press target mounted under an open overlay so primary or
    /// secondary presses outside dismiss it (`headless::outside_dismiss`).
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
