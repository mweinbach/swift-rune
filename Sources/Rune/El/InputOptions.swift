/// A primary press before the input changes focus, selection or drag state.
/// Byte offsets are in the editor's original UTF-8 string. Secure inputs hide both.
public struct InputPress: Sendable, Equatable {
    public let point: PointerPress
    public let pointer: PointerEvent
    public let offset: Int?
    public let glyphOffset: Int?
    public var mods: Mods { point.mods }
    public var clicks: Int { point.clicks }
    public var touch: Bool { pointer.touch }
}

/// An editor may disappear while dispatching a callback, e.g. when closing a tab.
public struct OptionalEditAccessor<State> {
    public let get: (State) -> TextEdit?
    public let set: (inout State, TextEdit) -> Void

    public init(get: @escaping (State) -> TextEdit?, set: @escaping (inout State, TextEdit) -> Void) {
        self.get = get
        self.set = set
    }

    internal var required: EditAccessor<State> {
        EditAccessor(get: { get($0) ?? TextEdit() }, set: { state, value in
            if get(state) != nil { set(&state, value) }
        })
    }
}

public func editAccessOpt<State>(
    get: @escaping (State) -> TextEdit?,
    set: @escaping (inout State, TextEdit) -> Void
) -> OptionalEditAccessor<State> {
    OptionalEditAccessor(get: get, set: set)
}

public func textInput<State>(
    key: String,
    _ access: OptionalEditAccessor<State>,
    spec: InputSpec? = nil
) -> El<State> {
    var node = textInput(key: key, access.required, spec: spec)
    node.handlers.editIsAvailable = { access.get($0) != nil }
    return node
}

public func textInput<State>(
    key: String,
    _ keyPath: WritableKeyPath<State, TextEdit?>,
    spec: InputSpec? = nil
) -> El<State> {
    textInput(key: key, editAccessOpt(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 }), spec: spec)
}

public extension El {
    /// Override the budget only while this field receives input.
    func inputBudget(_ budget: InputBudget?) -> Self {
        var copy = self
        copy.ensureCold().fieldInputBudget = budget
        copy.handlers.fieldInputBudget = budget
        return copy
    }

    /// Let unmodified Return insert a newline in multiline inputs. The platform
    /// submit chord remains available and single-line fields keep submitting.
    func returnInsertsNewline(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().fieldReturnInsertsNewline = enabled
        copy.handlers.fieldReturnInsertsNewline = enabled
        return copy
    }

    /// Set whether a double click also takes trailing spaces. Descendants
    /// inherit the nearest explicit choice.
    func trailingSpaceOnDoubleClick(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.ensureCold().trailingSpaceOnDoubleClick = enabled
        return copy
    }

    func onEditOpt(
        get: @escaping (State) -> TextEdit?,
        set: @escaping (inout State, TextEdit) -> Void
    ) -> Self {
        onEditOpt(editAccessOpt(get: get, set: set))
    }

    func onEditOpt(_ access: OptionalEditAccessor<State>) -> Self {
        var copy = onEdit(access.required)
        copy.handlers.editIsAvailable = { access.get($0) != nil }
        return copy
    }

    /// Keep native focus and caret placement on secondary presses while
    /// suppressing both the default field popup and app menu interceptors.
    func withoutFieldMenu() -> Self {
        var copy = self
        copy.ensureCold().fieldMenuDisabled = true
        return copy
    }

    var fieldMenuDisabled: Bool { _cold?.fieldMenuDisabled ?? false }

    /// Claim an input press before any focus, caret or selection updates.
    func onInputPress(_ handler: @escaping (inout State, InputPress, inout Tx) -> Bool) -> Self {
        var copy = self
        copy.handlers.onInputPress = handler
        return copy
    }

    /// Apply Rune's centered insertion bar, including its built-in 10% trim
    /// at both ends. Omitting this modifier keeps Swift's full-height bar.
    func caretStyle(_ style: CaretStyle) -> Self {
        var copy = self
        copy.ensureCold().caretStyle = style.sanitized()
        return copy
    }

    var caretStyleValue: CaretStyle { _cold?.caretStyle ?? .default }

    func lineLayouts(_ layouts: [LineLayout]) -> Self {
        var copy = self
        copy.setLineLayouts(layouts)
        return copy
    }

    @discardableResult
    mutating func setLineLayouts(_ layouts: [LineLayout]) -> Self {
        textStyle.lineLayouts = isSecure ? [] : layouts
        return self
    }

    var lineLayoutValues: [LineLayout] { textStyle.lineLayouts }
}
