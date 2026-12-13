/// A reusable reference to a state-owned text editor. Key paths and explicit
/// accessors retain the original state type. A missing optional editor rejects
/// writes, including after a callback closes an editing session.
public final class EditLens {
    public typealias Read = (inout StateAccess) -> TextEdit?
    public typealias Write = (inout StateAccess, TextEdit) -> Void
    private let read: Read
    private let write: Write

    private init(read: @escaping Read, write: @escaping Write) {
        self.read = read
        self.write = write
    }

    public convenience init<S>(_ access: EditAccessor<S>) {
        self.init(
            read: { $0.downcast(S.self) { access.get($0) } },
            write: { state, edit in state.downcast(S.self) { access.set(&$0, edit) } }
        )
    }

    public convenience init<S>(_ access: OptionalEditAccessor<S>) {
        self.init(
            read: { $0.downcast(S.self) { access.get($0) } },
            write: { state, edit in state.downcast(S.self) { model in
                if access.get(model) != nil { access.set(&model, edit) }
            } }
        )
    }

    public convenience init<S>(_ path: WritableKeyPath<S, TextEdit>) {
        self.init(editAccess(get: { (state: S) in state[keyPath: path] }, set: { $0[keyPath: path] = $1 }))
    }

    public convenience init<S>(_ path: WritableKeyPath<S, TextEdit?>) {
        self.init(editAccessOpt(get: { (state: S) in state[keyPath: path] }, set: { $0[keyPath: path] = $1 }))
    }

    public static func new<S>(_ path: WritableKeyPath<S, TextEdit>) -> EditLens { EditLens(path) }
    public static func new<S>(_ access: EditAccessor<S>) -> EditLens { EditLens(access) }
    public static func newOpt<S>(_ path: WritableKeyPath<S, TextEdit?>) -> EditLens { EditLens(path) }
    public static func newOpt<S>(_ access: OptionalEditAccessor<S>) -> EditLens { EditLens(access) }

    public static func fromErased(
        get: @escaping (inout StateAccess) -> TextEdit, set: @escaping Write
    ) -> EditLens { EditLens(read: { get(&$0) }, write: set) }

    public static func fromErasedOpt(get: @escaping Read, set: @escaping Write) -> EditLens {
        EditLens(read: get) { state, edit in
            if get(&state) != nil { set(&state, edit) }
        }
    }

    public func tryCall(_ state: inout StateAccess) -> TextEdit? { read(&state) }
    public func call(_ state: inout StateAccess) -> TextEdit {
        guard let edit = read(&state) else { preconditionFailure("Absent editor. Use EditLens.tryCall for a fallible lens.") }
        return edit
    }

    /// Mutate an editor in place when present, writing back on scope exit.
    @discardableResult
    public func tryCall<Result>(
        _ state: inout StateAccess, _ body: (inout TextEdit) throws -> Result
    ) rethrows -> Result? {
        guard var edit = read(&state) else { return nil }
        defer { write(&state, edit) }
        return try body(&edit)
    }

    @discardableResult
    public func call<Result>(
        _ state: inout StateAccess, _ body: (inout TextEdit) throws -> Result
    ) rethrows -> Result {
        var edit = call(&state)
        defer { write(&state, edit) }
        return try body(&edit)
    }

    public func accessor<S>() -> OptionalEditAccessor<S> {
        editAccessOpt(get: { state in
            var snapshot = state
            return StateAccess.one(&snapshot, self.read)
        }, set: { state, edit in
            StateAccess.one(&state) { self.write(&$0, edit) }
        })
    }

    public func ptrEq(_ other: EditLens) -> Bool { self === other }
}
