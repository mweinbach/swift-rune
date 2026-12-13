// crates/rune/src/el/handlers/keymap.rs


/// Reusable state-erased action handler. Returning false allows the next
/// element in the focus chain to handle the same action.
public final class ActionHandler {
    private let body: (inout StateAccess, inout Tx) -> Bool

    private init(erased: @escaping (inout StateAccess, inout Tx) -> Bool) { body = erased }

    public convenience init<S>(_ callback: @escaping (inout S, inout Tx) -> Bool) {
        self.init(erased: { state, tx in state.downcast(S.self) { callback(&$0, &tx) } })
    }

    public convenience init(_ handler: TxHandler) {
        self.init(erased: { state, tx in
            handler.call(&state, &tx)
            return true
        })
    }

    public static func tryNew<S>(_ callback: @escaping (inout S, inout Tx) -> Bool) -> ActionHandler {
        ActionHandler(erased: { state, tx in state.cast(S.self) { callback(&$0, &tx) } ?? false })
    }

    public static func any(_ callback: @escaping (inout Tx) -> Bool) -> ActionHandler {
        ActionHandler(erased: { _, tx in callback(&tx) })
    }

    public static func fromErased(_ callback: @escaping (inout StateAccess, inout Tx) -> Bool) -> ActionHandler {
        ActionHandler(erased: callback)
    }

    public func ptrEq(_ other: ActionHandler) -> Bool { self === other }
    public func call(_ state: inout StateAccess, _ tx: inout Tx) -> Bool { body(&state, &tx) }

    public func call<S>(_ state: inout S, _ tx: inout Tx) -> Bool {
        StateAccess.one(&state) { body(&$0, &tx) }
    }
}

struct ElementKeymap {
    var context = KeyContext()
    private(set) var actions: [(id: String, handler: ActionHandler)] = []

    mutating func set(_ id: String, _ handler: ActionHandler) {
        if let index = actions.firstIndex(where: { $0.id == id }) { actions[index].handler = handler }
        else { actions.append((id, handler)) }
    }

    func handler(for id: String) -> ActionHandler? { actions.first { $0.id == id }?.handler }
}

extension El {
    public func keyContext(_ tag: String) -> Self { withKeyContext(KeyContext().withTag(tag)) }

    public func keyContextKV(_ key: String, _ value: String) -> Self {
        withKeyContext(KeyContext().withKV(key, value))
    }

    public func unsetKeyContext(_ tag: String) -> Self { withKeyContext(KeyContext().withUnsetTag(tag)) }

    public func withKeyContext(_ context: KeyContext) -> Self {
        guard !context.isEmpty else { return self }
        var copy = self
        var spec = copy.handlers.keymap ?? ElementKeymap()
        spec.context.merge(from: context)
        copy.handlers.keymap = spec
        return copy
    }

    public func onAction<A: Action>(_ action: A.Type, _ callback: @escaping (inout State, inout Tx) -> Bool) -> Self {
        onActionID(A.id, callback)
    }

    public func onActionID(_ id: String, _ callback: @escaping (inout State, inout Tx) -> Bool) -> Self {
        onActionHandler(id, ActionHandler(callback))
    }

    public func onActionAny(_ id: String, _ callback: @escaping (inout Tx) -> Bool) -> Self {
        onActionHandler(id, ActionHandler.any(callback))
    }

    public func onActionHandler(_ id: String, _ handler: ActionHandler) -> Self {
        guard !id.isEmpty else { return self }
        var copy = self
        var spec = copy.handlers.keymap ?? ElementKeymap()
        spec.set(id, handler)
        copy.handlers.keymap = spec
        return copy
    }

    public func onTypedActionHandler<A: Action>(_ action: A.Type, _ handler: ActionHandler) -> Self {
        onActionHandler(A.id, handler)
    }
}
