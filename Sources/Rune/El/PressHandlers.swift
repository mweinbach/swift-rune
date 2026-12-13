/// A reusable, state-erased transaction handler. Passing a prebuilt handle to
/// onPress or setOnPress stores the same instance in the element.
public final class TxHandler {
    private let typed: Any?
    private let erased: (inout StateAccess, inout Tx) -> Void

    private init(typed: Any?, erased: @escaping (inout StateAccess, inout Tx) -> Void) {
        self.typed = typed
        self.erased = erased
    }

    /// Requires an app or secondary state of type S when invoked.
    public convenience init<S>(_ body: @escaping (inout S, inout Tx) -> Void) {
        self.init(typed: body) { access, tx in
            access.downcast(S.self) { body(&$0, &tx) }
        }
    }

    public convenience init<S>(_ body: @escaping (inout S) -> Void) {
        self.init { (state: inout S, _: inout Tx) in body(&state) }
    }

    public static func new<S>(_ body: @escaping (inout S, inout Tx) -> Void) -> TxHandler {
        TxHandler(body)
    }

    /// Silently skips a handler whose state type is absent from both slots.
    public static func tryNew<S>(_ body: @escaping (inout S, inout Tx) -> Void) -> TxHandler {
        TxHandler(typed: body) { access, tx in
            access.cast(S.self) { body(&$0, &tx) }
        }
    }

    /// A callback that does not need access to app state.
    public static func any(_ body: @escaping (inout Tx) -> Void) -> TxHandler {
        TxHandler(typed: body) { _, tx in body(&tx) }
    }

    public static func fromErased(_ body: @escaping (inout StateAccess, inout Tx) -> Void) -> TxHandler {
        TxHandler(typed: nil, erased: body)
    }

    public func call(_ access: inout StateAccess, _ tx: inout Tx) {
        erased(&access, &tx)
    }

    public func call<S>(_ state: inout S, _ tx: inout Tx) {
        if let body = typed as? (inout S, inout Tx) -> Void {
            body(&state, &tx)
        } else if let body = typed as? (inout Tx) -> Void {
            body(&tx)
        } else {
            StateAccess.one(&state) { erased(&$0, &tx) }
        }
    }

    public func ptrEq(_ other: TxHandler) -> Bool { self === other }

    internal func action<S>() -> (inout S, inout Tx) -> Void {
        if let body = typed as? (inout S, inout Tx) -> Void { return body }
        return call
    }

    fileprivate func followed(by next: TxHandler) -> TxHandler {
        .fromErased { access, tx in
            self.call(&access, &tx)
            let flags = tx.takeChainFlags()
            next.call(&access, &tx)
            tx.mergeChainFlags(flags)
        }
    }
}

public extension El {
    /// Run once on pointer entry. Use the Boolean overload to observe exits.
    func onHover(_ handler: @escaping (inout State) -> Void,
                 file: StaticString = #fileID, line: UInt = #line, column: UInt = #column) -> Self {
        var copy = onHover({ state, inside, tx in
            if inside { handler(&state) }
            else { tx.liveOnly() }
        }, file: file, line: line, column: column)
        copy.ensureCold().hoverTargetOnly = true
        return copy
    }

    /// Replaces this element's primary press. Explicit roles and focus choices survive.
    consuming func onPress(_ handler: TxHandler) -> Self {
        var copy = self
        copy.setOnPress(handler)
        return copy
    }

    consuming func onPress(_ handler: @escaping (inout State) -> Void) -> Self {
        onPress(TxHandler(handler))
    }

    consuming func onPress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onPress(TxHandler(handler))
    }

    /// On a second press within the system's click interval and distance.
    func onDoublePress(_ handler: TxHandler) -> Self { onDoubleClick(handler.action()) }

    func onDoublePress(_ handler: @escaping (inout State) -> Void) -> Self {
        onDoublePress(TxHandler(handler))
    }

    func onDoublePress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onDoublePress(TxHandler(handler))
    }

    /// On secondary release, including keyboard context-menu requests. The
    /// supplied press contains both the window anchor and local coordinates.
    func onSecondaryPress(_ handler: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        onSecondaryClick(handler)
    }

    mutating func setOnPress(_ handler: TxHandler) {
        installPrimaryPress(handler, promote: true)
    }

    mutating func setOnPress(_ handler: @escaping (inout State) -> Void) {
        setOnPress(TxHandler(handler))
    }

    mutating func setOnPress(_ handler: @escaping (inout State, inout Tx) -> Void) {
        setOnPress(TxHandler(handler))
    }

    /// Runs in registration order. Both callbacks must agree to a local or
    /// live-only update. An existing background press remains a background press.
    consuming func chainOnPress(_ handler: TxHandler) -> Self {
        var copy = self
        let previous = copy.handlers.onPress
        copy.installPrimaryPress(previous?.followed(by: handler) ?? handler, promote: previous == nil)
        return copy
    }

    consuming func chainOnPress(_ handler: @escaping (inout State) -> Void) -> Self {
        chainOnPress(TxHandler(handler))
    }

    consuming func chainOnPress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        chainOnPress(TxHandler(handler))
    }

    /// Makes a surface pressable without giving it a button role or a Tab stop.
    func onBackgroundPress(_ handler: TxHandler) -> Self {
        var copy = self
        copy.handlers.onPress = handler
        copy.focusable = false
        copy.focusOptOut = true
        return copy
    }

    func onBackgroundPress(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        onBackgroundPress(TxHandler(handler))
    }
}

public extension Tx {
    /// Affects only this window. The app state is still shared with other windows,
    /// but the change does not invalidate their views or wake their event loops.
    mutating func localOnly() { localOnlyRequested = true }

    var staysLocal: Bool { localOnlyRequested || liveOnlyRequested }

    internal mutating func takeChainFlags() -> (live: Bool, local: Bool) {
        let flags = (liveOnlyRequested, staysLocal)
        localOnlyRequested = false
        liveOnlyRequested = false
        return flags
    }

    internal mutating func mergeChainFlags(_ previous: (live: Bool, local: Bool)) {
        let local = staysLocal && previous.local
        liveOnlyRequested = liveOnlyRequested && previous.live
        localOnlyRequested = local && !liveOnlyRequested
    }
}
