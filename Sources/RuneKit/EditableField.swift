import Rune

/// Styled input controls share the same editor hooks, accessibility and
/// input rules. Edit actions are independent of the field's visual chrome.
public protocol EditableField {
    associatedtype Model
    var editActions: Headless.EditActs<Model> { get set }
}

public extension EditableField {
    private func editing(_ configure: (inout Headless.EditActs<Model>) -> Void) -> Self {
        var copy = self
        configure(&copy.editActions)
        return copy
    }

    func withEdits(_ actions: Headless.EditActs<Model>) -> Self { editing { $0 = actions } }
    func onEdit(_ access: EditAccessor<Model>) -> Self { editing { $0.edit(access) } }
    func onEdit(_ path: WritableKeyPath<Model, TextEdit>) -> Self { editing { $0.edit(path) } }
    func onEditOpt(_ access: OptionalEditAccessor<Model>) -> Self { editing { $0.editOpt(access) } }
    func onEditOpt(_ path: WritableKeyPath<Model, TextEdit?>) -> Self { editing { $0.editOpt(path) } }
    func onEditLens(_ lens: EditLens) -> Self { editing { $0.editLens(lens) } }
    func onChange(_ f: @escaping (inout Model, inout Tx) -> Void) -> Self { editing { $0.change(f) } }
    func onChangeHandler(_ f: TxHandler) -> Self { editing { $0.changeHandler(f) } }
    func onSubmit(_ f: @escaping (inout Model, inout Tx) -> Void) -> Self { editing { $0.submit(f) } }
    func onSubmitHandler(_ f: TxHandler) -> Self { editing { $0.submitHandler(f) } }
    func onKeyHandler(_ f: KeyHandler) -> Self { editing { $0.keyHandler(f) } }
    func onInputPress(_ f: @escaping (inout Model, InputPress, inout Tx) -> Bool) -> Self { editing { $0.inputPress(f) } }
    func onInputPressHandler(_ f: InputPressHandler) -> Self { editing { $0.inputPressHandler(f) } }
    func onInputPasteHandler(_ f: InputPasteHandler) -> Self { editing { $0.pasteHandler(f) } }
    func onInputCopyHandler(_ f: InputCopyHandler) -> Self { editing { $0.copyHandler(f) } }
    func onInputSelectionHandler(_ f: TxHandler) -> Self { editing { $0.selectionHandler(f) } }
    func onBlurHandler(_ f: TxHandler) -> Self { editing { $0.blurHandler(f) } }
    func onFocusChangeHandler(_ f: BoolHandler) -> Self { editing { $0.focusChangeHandler(f) } }
    func withoutFieldMenu() -> Self { editing { $0.withoutFieldMenu() } }

    func lineLayouts(_ layouts: [LineLayout]) -> Self { editing { $0.visual { $0.lineLayouts(layouts) } } }
    func caretStyle(_ style: CaretStyle) -> Self { editing { $0.visual { $0.caretStyle(style) } } }
    func trailingSpaceOnDoubleClick(_ on: Bool = true) -> Self { editing { $0.visual { $0.trailingSpaceOnDoubleClick(on) } } }
    func maxLen(_ max: Int?) -> Self { editing { $0.visual { $0.maxLen(max) } } }
    func inputBudget(_ budget: InputBudget?) -> Self { editing { $0.visual { $0.inputBudget(budget) } } }
    func autofocus(_ enabled: Bool = true) -> Self { editing { $0.visual { $0.autofocus(enabled) } } }
    func selectAllOnFocus(_ on: Bool = true) -> Self { editing { $0.visual { $0.selectAllOnFocus(on) } } }
}

extension TextInput: EditableField {}
extension TextArea: EditableField {}
extension TextField: EditableField {}
