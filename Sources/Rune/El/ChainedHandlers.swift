/// Add behavior to an existing element without changing its identity or
/// wrapping it in another node. Notification handlers run in registration
/// order. Preview keys run outside in. Bubbling keys run inside out.
public extension El {
    func onPressTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        onPress(action)
    }

    func chainOnPressTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        chainOnPress(action)
    }

    func chainOnEscape(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        chainOnEscapeHandler(TxHandler(action))
    }

    func chainOnFocusChange(_ action: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        chainOnFocusChangeHandler(BoolHandler(action))
    }

    func chainOnFocusWithinChange(_ action: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        chainOnFocusWithinChangeHandler(BoolHandler(action))
    }

    func chainOnKey(_ action: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        chainOnKeyHandler(KeyHandler(action))
    }

    func chainOnKeyPreview(_ action: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        chainOnKeyPreviewHandler(KeyHandler(action))
    }

    func chainOnKeyUp(_ action: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        chainOnKeyUpHandler(KeyHandler(action))
    }

    func chainOnInputKey(_ action: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        chainOnInputKeyHandler(KeyHandler(action))
    }

    func chainOnLayoutTx(_ action: @escaping (inout State, [Float], inout Tx) -> Void) -> Self {
        chainOnLayoutHandler(LayoutHandler(action))
    }

    func chainOnDrawnLayoutTx(_ action: @escaping (inout State, [Float], inout Tx) -> Void) -> Self {
        chainOnDrawnLayoutHandler(LayoutHandler(action))
    }

    func onSubmit(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        onSubmitHandler(TxHandler(action))
    }

    func chainOnSubmit(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        chainOnSubmitHandler(TxHandler(action))
    }

    /// String-bearing counterpart for Swift's onSubmit callback.
    func chainOnSubmit(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        guard hasEditLens else { return self }
        guard let previous = handlers.onTextSubmit else { return onSubmit(action) }
        return onSubmit { state, value, tx in
            previous(&state, value, &tx)
            let flags = tx.takeChainFlags()
            action(&state, value, &tx)
            tx.mergeChainFlags(flags)
        }
    }
}
