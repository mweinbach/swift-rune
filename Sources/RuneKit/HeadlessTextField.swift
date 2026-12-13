import Rune

public extension Headless {
    /// Field descriptions are read as one sentence by assistive technology.
    static func joinDescription(_ description: String?, _ error: String?) -> String? {
        guard let description, !description.isEmpty else { return error?.isEmpty == false ? error : nil }
        guard let error, !error.isEmpty else { return description }
        let separator = description.last.map { ".!?".contains($0) } == true ? " " : ". "
        return description + separator + error
    }

    static func nameField<State>(
        _ element: El<State>, label: String?, placeholder: String,
        description: String?, disabled: Bool
    ) -> El<State> {
        var field = element
        if let label, !label.isEmpty { field = field.label(label) }
        else if !placeholder.isEmpty { field = field.label(placeholder) }
        return field.description(description ?? "").disabled(disabled)
    }

    /// Visual adjustments always apply. A disabled editor skips the entire
    /// behavior queue, including key handling and state rebinding.
    struct EditActs<State> {
        private var handlers: [(El<State>) -> El<State>] = []
        private var visuals: [(El<State>) -> El<State>] = []
        /// Read the current owner during gestures and IME dispatch, where the
        /// snapshot supplied to the view may already be stale.
        private(set) var reader: ((State) -> TextEdit?)?
        public init() {}
        public var isEmpty: Bool { handlers.isEmpty && visuals.isEmpty }

        public mutating func handler(_ f: @escaping (El<State>) -> El<State>) { handlers.append(f) }
        public mutating func visual(_ f: @escaping (El<State>) -> El<State>) { visuals.append(f) }
        public mutating func edit(_ access: EditAccessor<State>) {
            reader = access.get
            handler { $0.onEdit(access) }
        }
        public mutating func edit(_ path: WritableKeyPath<State, TextEdit>) {
            edit(editAccess(get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 }))
        }
        public mutating func editOpt(_ access: OptionalEditAccessor<State>) {
            reader = access.get
            handler { $0.onEditOpt(access) }
        }
        public mutating func editOpt(_ path: WritableKeyPath<State, TextEdit?>) {
            editOpt(editAccessOpt(get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 }))
        }
        public mutating func editLens(_ lens: EditLens) {
            let access: OptionalEditAccessor<State> = lens.accessor()
            reader = access.get
            handler { $0.onEditHandler(lens) }
        }
        public mutating func submit(_ f: @escaping (inout State, inout Tx) -> Void) {
            handler { $0.onSubmit { state, _, tx in f(&state, &tx) } }
        }
        public mutating func submitHandler(_ f: TxHandler) { handler { $0.onSubmitHandler(f) } }
        public mutating func key(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) { handler { $0.onInputKey(f) } }
        public mutating func keyHandler(_ f: KeyHandler) { handler { $0.onInputKeyHandler(f) } }
        public mutating func change(_ f: @escaping (inout State, inout Tx) -> Void) {
            handler { $0.onChange { state, _, tx in f(&state, &tx) } }
        }
        public mutating func changeHandler(_ f: TxHandler) { handler { $0.onInputChangeHandler(f) } }
        public mutating func selection(_ f: @escaping (inout State, inout Tx) -> Void) { handler { $0.onInputSelection(f) } }
        public mutating func selectionHandler(_ f: TxHandler) { handler { $0.onInputSelectionHandler(f) } }
        public mutating func paste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) { handler { $0.onInputPaste(f) } }
        public mutating func pasteHandler(_ f: InputPasteHandler) { handler { $0.onInputPasteHandler(f) } }
        public mutating func copy(_ f: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) { handler { $0.onInputCopy(f) } }
        public mutating func copyHandler(_ f: InputCopyHandler) { handler { $0.onInputCopyHandler(f) } }
        public mutating func inputPress(_ f: @escaping (inout State, InputPress, inout Tx) -> Bool) { handler { $0.onInputPress(f) } }
        public mutating func inputPressHandler(_ f: InputPressHandler) { handler { $0.onInputPressHandler(f) } }
        public mutating func pillPress(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) { handler { $0.onPillPress(f) } }
        public mutating func pillPressHandler(_ f: PillPressHandler) { handler { $0.onPillPressHandler(f) } }
        public mutating func pillSecondary(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) { handler { $0.onPillSecondary(f) } }
        public mutating func pillSecondaryHandler(_ f: PillPressHandler) { handler { $0.onPillSecondaryHandler(f) } }
        public mutating func fieldMenu(
            _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
            onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
        ) { handler { $0.fieldMenu(build, onPick: onPick) } }
        public mutating func fieldMenuHandler(_ build: FieldMenuBuildHandler, onPick: FieldMenuPickHandler) {
            handler { $0.fieldMenuHandler(build, onPick: onPick) }
        }
        public mutating func withoutFieldMenu() { handler { $0.withoutFieldMenu() } }
        public mutating func blur(_ f: @escaping (inout State, inout Tx) -> Void) { handler { $0.onFocusLost(f) } }
        public mutating func blurHandler(_ f: TxHandler) { handler { $0.onFocusLostHandler(f) } }
        public mutating func focusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) { handler { $0.onFocusChange(f) } }
        public mutating func focusChangeHandler(_ f: BoolHandler) { handler { $0.onFocusChangeHandler(f) } }
        public mutating func secondaryPress(_ f: @escaping (inout State, PointerPress, inout Tx) -> Void) { handler { $0.onSecondaryClick(f) } }
        public mutating func secondaryPressHandler(_ f: PointerHandler) { handler { $0.onSecondaryPressLocalHandler(f) } }
        public mutating func animateEditLayout() { handler { $0.animateEditLayout() } }

        public func apply(_ element: El<State>, disabled: Bool) -> El<State> {
            var field = element
            for visual in visuals { field = visual(field) }
            if !disabled { for handler in handlers { field = handler(field) } }
            return field
        }
    }

    /// Accessibility semantics for a label and descriptive text belonging to a control.
    struct FieldGroup<State> {
        private var root: El<State>
        private var labelText: String?
        private var descriptions: [String] = []
        public init(_ container: El<State>) { root = container }
        public func label(_ text: String) -> Self { labelOpt(text) }
        public func labelOpt(_ text: String?) -> Self { var c = self; c.labelText = text; return c }
        public func description(_ text: String) -> Self { descriptionOpt(text) }
        public func descriptionOpt(_ text: String?) -> Self {
            guard let text else { return self }
            var c = self
            c.descriptions.append(text)
            return c
        }
        public static func attachError(_ control: El<State>, _ error: String) -> El<State> {
            control.appendControlDescription(error)
        }
        public func build() -> El<State> {
            var field = root.role("group").description(descriptions.joined(separator: ". "))
            if let labelText { field = field.label(labelText) }
            return field
        }
    }

    /// Unstyled input, area or application-supplied editor with field semantics.
    struct TextField<State> {
        private var element: El<State>
        private var fieldKey: String?
        private var isSingleLine = false
        private var returnNewline: Bool?
        private var labelText: String?
        private var placeholderValue = ""
        private var descriptionText: String?
        private var errorText: String?
        private var isInvalid: Bool?
        private var isReadOnly: Bool?
        private var isDisabled = false
        private var isSecure = false
        private var complete: AutoComplete?
        private var active: String?
        private var edits = EditActs<State>()

        private init(_ element: El<State>) { self.element = element }
        private func with(_ update: (inout Self) -> Void) -> Self {
            var c = self; update(&c); return c
        }

        public static func wrap(_ input: El<State>) -> Self { Self(input) }
        public static func input(_ access: EditAccessor<State>, style: TextStyle) -> Self {
            area(access, style: style).singleLine()
        }
        public static func area(_ access: EditAccessor<State>, style: TextStyle) -> Self {
            wrap(textInput(key: "input", access).font(style))
        }
        public static func input(_ path: WritableKeyPath<State, TextEdit>, style: TextStyle) -> Self {
            area(path, style: style).singleLine()
        }
        public static func area(_ path: WritableKeyPath<State, TextEdit>, style: TextStyle) -> Self {
            wrap(textInput(key: "input", path).font(style))
        }
        /// A snapshot can be rebound using onEdit or onEditLens.
        public static func input(_ edit: TextEdit, style: TextStyle) -> Self { area(edit, style: style).singleLine() }
        public static func area(_ edit: TextEdit, style: TextStyle) -> Self {
            area(editAccess(get: { _ in edit }, set: { _, _ in }), style: style)
        }

        public func singleLine() -> Self { multiline(false) }
        /// Enables multiline layout. Enable returnInsertsNewline separately for Return-key insertion.
        public func multiline(_ on: Bool = true) -> Self { with { $0.isSingleLine = !on } }
        public func placeholderText(_ value: String) -> Self { with { $0.placeholderValue = value } }
        public func placeholder(_ value: String, color: Color) -> Self {
            with { $0.placeholderValue = value; $0.element = $0.element.placeholder(value, color: color) }
        }
        public func key(_ value: String) -> Self { with { $0.fieldKey = value } }
        public func returnInsertsNewline(_ on: Bool = true) -> Self { with { $0.returnNewline = on } }
        public func label(_ value: String) -> Self { labelOpt(value) }
        public func labelOpt(_ value: String?) -> Self { with { $0.labelText = value } }
        public func description(_ value: String) -> Self { descriptionOpt(value) }
        public func descriptionOpt(_ value: String?) -> Self { with { $0.descriptionText = value } }
        public func error(_ value: String) -> Self { errorOpt(value) }
        public func errorOpt(_ value: String?) -> Self { with { $0.errorText = value } }
        public func invalid(_ on: Bool = true) -> Self { with { $0.isInvalid = on } }
        public func readOnly(_ on: Bool = true) -> Self { with { $0.isReadOnly = on } }
        public func disabled(_ on: Bool = true) -> Self { with { $0.isDisabled = on } }
        public func secure(_ on: Bool = true) -> Self { with { $0.isSecure = on } }
        public func autoComplete(_ mode: AutoComplete) -> Self { autoCompleteOpt(mode) }
        public func autoCompleteOpt(_ mode: AutoComplete?) -> Self { with { $0.complete = mode } }
        public func activeDescendant(_ key: String?) -> Self { with { $0.active = key } }
        public func withEdits(_ edits: EditActs<State>) -> Self { with { $0.edits = edits } }
        public func onEdit(_ access: EditAccessor<State>) -> Self { with { $0.edits.edit(access) } }
        public func onEdit(_ path: WritableKeyPath<State, TextEdit>) -> Self { with { $0.edits.edit(path) } }
        public func onEditOpt(_ access: OptionalEditAccessor<State>) -> Self { with { $0.edits.editOpt(access) } }
        public func onEditOpt(_ path: WritableKeyPath<State, TextEdit?>) -> Self { with { $0.edits.editOpt(path) } }
        public func onEditLens(_ lens: EditLens) -> Self { with { $0.edits.editLens(lens) } }
        public func onChange(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.edits.change(f) } }
        public func onChangeHandler(_ f: TxHandler) -> Self { with { $0.edits.changeHandler(f) } }
        public func onSubmit(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.edits.submit(f) } }
        public func onSubmitHandler(_ f: TxHandler) -> Self { with { $0.edits.submitHandler(f) } }
        public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self { with { $0.edits.key(f) } }
        public func onKeyHandler(_ f: KeyHandler) -> Self { with { $0.edits.keyHandler(f) } }
        public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.edits.blur(f) } }
        public func onBlurHandler(_ f: TxHandler) -> Self { with { $0.edits.blurHandler(f) } }
        public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self { with { $0.edits.focusChange(f) } }
        public func onFocusChangeHandler(_ f: BoolHandler) -> Self { with { $0.edits.focusChangeHandler(f) } }
        public func onSelection(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.edits.selection(f) } }
        public func onSelectionHandler(_ f: TxHandler) -> Self { with { $0.edits.selectionHandler(f) } }
        public func onPasteHandler(_ f: InputPasteHandler) -> Self { with { $0.edits.pasteHandler(f) } }
        public func onCopyHandler(_ f: InputCopyHandler) -> Self { with { $0.edits.copyHandler(f) } }
        public static func textboxContainer(_ element: El<State>) -> El<State> { element.role(.textInput) }
        public static func errorLiveRegion(_ element: El<State>) -> El<State> { element.liveRegion(.assertive) }

        public func build() -> El<State> {
            var field = element
            if let fieldKey { field = field.key(fieldKey) }
            if isSingleLine { field = field.singleLine() }
            if let returnNewline { field = field.returnInsertsNewline(returnNewline) }
            field = Headless.nameField(
                field, label: labelText, placeholder: placeholderValue,
                description: Headless.joinDescription(descriptionText, errorText), disabled: isDisabled
            )
            if let isInvalid { field = field.invalid(isInvalid) }
            if let isReadOnly { field = field.readOnly(isReadOnly) }
            if isSecure { field = field.secure() }
            if let complete { field = field.autoComplete(complete) }
            if let active { field = field.activeDescendant(active) }
            if isDisabled { field = field.withoutEditAccess() }
            return edits.apply(field, disabled: isDisabled)
        }
    }
}
