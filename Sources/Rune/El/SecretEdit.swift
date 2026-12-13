/// Resolve a secure editor at event time. The lens keeps its owner's
/// allocated bytes private and hands the runtime only a secure edit value.
public func secretEditAccess<State>(_ input: @escaping (State) -> SecretInput) -> EditAccessor<State> {
    editAccess(get: { input($0).secureEdit() }, set: { state, value in input(state).store(value) })
}

public func secretEditAccessOpt<State>(_ input: @escaping (State) -> SecretInput?) -> OptionalEditAccessor<State> {
    editAccessOpt(get: { input($0)?.secureEdit() }, set: { state, value in input(state)?.store(value) })
}

public func secretInput<State>(
    key: String, _ input: KeyPath<State, SecretInput>, spec: InputSpec? = nil
) -> El<State> {
    textInput(key: key, secretEditAccess { $0[keyPath: input] }, spec: spec).secure()
}

public func secretInput<State>(
    key: String, _ input: KeyPath<State, SecretInput?>, spec: InputSpec? = nil
) -> El<State> {
    textInput(key: key, secretEditAccessOpt { $0[keyPath: input] }, spec: spec).secure()
}

public func secretInput<State>(
    key: String, _ input: @escaping (State) -> SecretInput, spec: InputSpec? = nil
) -> El<State> {
    textInput(key: key, secretEditAccess(input), spec: spec).secure()
}

public extension El {
    func onSecretEdit(_ input: @escaping (State) -> SecretInput) -> Self {
        onEdit(secretEditAccess(input)).secure()
    }

    func onSecretEditOpt(_ input: @escaping (State) -> SecretInput?) -> Self {
        onEditOpt(secretEditAccessOpt(input)).secure()
    }
}
