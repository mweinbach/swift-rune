import Rune
import RuneKit

public typealias Dialog<State> = Headless.Dialog<State>
public typealias AlertDialog<State> = Headless.AlertDialog<State>
public typealias Modal<State> = RuneKit.Modal<State>
public typealias Placement = RuneKit.Placement

@_exported import func RuneKit.dialogKey
@_exported import func RuneKit.dialogLayerKey
@_exported import func RuneKit.dialogFocusShield
@_exported import func RuneKit.triggerKey
@_exported import func RuneKit.contentKey
@_exported import func RuneKit.scrimKey
@_exported import func RuneKit.anchorTrigger
@_exported import func RuneKit.scrim
@_exported import func RuneKit.scrimTx
@_exported import func RuneKit.scrimHandler
@_exported import func RuneKit.dismissal
@_exported import func RuneKit.dismissalTx
@_exported import func RuneKit.dismissalHandler

/// Build an unstyled scrim that closes the overlay on an outside press.
public func outsideDismiss<State>(_ key: String, onDismiss: @escaping (inout State) -> Void) -> El<State> {
    Headless.outsideDismiss(key, onDismiss: onDismiss)
}

public func outsideDismissTx<State>(_ key: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> El<State> {
    Headless.outsideDismissTx(key, onDismiss: onDismiss)
}

public func outsideDismissHandler<State>(_ key: String, _ handler: TxHandler) -> El<State> {
    Headless.outsideDismissHandler(key, handler)
}

/// Attach an Escape listener and leave Tab traversal unrestricted.
public func escapeDismiss<State>(_ surface: El<State>, onDismiss: @escaping (inout State) -> Void) -> El<State> {
    Headless.escapeDismiss(surface, onDismiss: onDismiss)
}

public func escapeDismissTx<State>(_ surface: El<State>, onDismiss: @escaping (inout State, inout Tx) -> Void) -> El<State> {
    Headless.escapeDismissTx(surface, onDismiss: onDismiss)
}

public func escapeDismissHandler<State>(_ surface: El<State>, _ handler: TxHandler) -> El<State> {
    Headless.escapeDismissHandler(surface, handler)
}

/// Pair an outside-press scrim with a modal wrapper that handles Escape.
public func modalDismiss<State>(_ key: String, onDismiss: @escaping (inout State) -> Void) -> Dismiss<State> {
    Headless.modalDismiss(key, onDismiss: onDismiss)
}

public func modalDismissTx<State>(_ key: String, onDismiss: @escaping (inout State, inout Tx) -> Void) -> Dismiss<State> {
    Headless.modalDismissTx(key, onDismiss: onDismiss)
}

public func modalDismissHandler<State>(_ key: String, _ handler: TxHandler) -> Dismiss<State> {
    Headless.modalDismissHandler(key, handler)
}
