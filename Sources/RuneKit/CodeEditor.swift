#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Rune

// A multi-line code editor component built on `TextEdit` with a line-number gutter, active-line
// highlight, cached syntax highlighting, bracket matching, horizontal scroll (or opt-in soft
// wrap), tab/shift-tab indent and outdent, and auto-indent on Enter
// (`crates/rune-kit-core/src/code_editor/{mod,view}.rs`).
//
// ```swift
// CodeEditor<App>(s.code)
//     .language("rust")
//     .onEdit(\.code)
//     .build(k)
// ```
//
// `CodeEditor<State>` stores handlers typed to the app state.

extension CodeEditorLayout {
    /// Vertical padding inside the editor viewport (shared by gutter and code pane).
    static let padY: Float = 8.0
    /// Horizontal padding inside the code pane.
    static let padX: Float = 10.0
    /// Key of the inner `textInput` (`editor_input`'s `.key("input")`).
    static let inputKey = "input"
}

internal enum CodeEditorLayout {}

/// Scroll bars attached to the editor's internal viewport(s) (`mod.rs::EditorScrollBar`).
internal enum CodeEditorScrollBar {
    case none
    case kit
    case styled(KitScrollBarStyle)
}

/// A multi-line code editor built on `TextEdit` and Rune's monospace text input
/// (`rune_kit::CodeEditor`).
///
/// Defaults:
/// - Line-number gutter on (`lineNumbers`), aligned row-for-row with logical and soft-wrapped lines.
/// - Active-line highlight on (`highlightActiveLine`).
/// - Matching-bracket highlight on (`highlightMatchingBrackets`); bracket/quote auto-closing is
///   opt-in (`autoClosePairs`).
/// - Unwrapped lines with horizontal scrolling (`wrap` defaults to `false`).
/// - 4-space indentation with `Tab`/`Shift+Tab` indent/outdent and auto-indent on `Enter`.
/// - Line-based `Home`/`End` on (`lineHomeEnd`) and spellcheck off.
public struct CodeEditor<State> {
    internal var surface: CodeSurface<State>
    internal var edit: TextEdit
    internal var doubleClickSpace = false
    internal var fieldMenuDisabled = false
    internal var caretStyleValue: CaretStyle?
    internal var inputPressHandler: ((inout State, InputPress, inout Tx) -> Bool)?
    internal var placeholderText: String = ""
    internal var highlightsActiveLine: Bool = true
    internal var highlightsMatchingBrackets: Bool = true
    internal var indentStyle: IndentStyle = .default
    internal var indentsWithTab: Bool = true
    internal var autoIndents: Bool = true
    internal var autoClosesPairs: Bool = false
    internal var usesLineHomeEnd: Bool = true
    internal var revealsCaretOnFocus: Bool = false
    internal var isSpellcheck: Bool = false
    internal var isInvalid: Bool = false
    internal var isReadOnly: Bool = false
    internal var visualState: ControlVisualState = .rest
    internal var caretColorValue: Color?
    internal var caretBlinkValue: Bool?
    internal var lens: (get: (State) -> TextEdit?, set: (inout State, TextEdit) -> Void)?
    internal var onSubmitHandler: ((inout State, inout Tx) -> Void)?
    internal var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?
    internal var onChangeHandler: ((inout State, inout Tx) -> Void)?
    internal var onSelectionHandler: ((inout State, inout Tx) -> Void)?
    internal var onPasteHandler: ((inout State, ClipboardContent, inout Tx) -> Bool)?
    internal var onCopyHandler: ((inout State, Bool, inout Tx) -> ClipboardContent?)?
    internal var onSecondaryHandler: ((inout State, PointerPress, inout Tx) -> Void)?
    internal var fieldMenuConfig: (
        build: (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: (inout State, String, FieldMenuContext, inout Tx) -> Void
    )?
    internal var onBlurHandler: ((inout State, inout Tx) -> Void)?
    internal var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?

    /// Creates a code editor showing `edit`. Pair with `onEdit` so keyboard and pointer input
    /// update your model. The call site identifies the editor's cached soft-wrap width
    /// (Rust `#[track_caller]`).
    public init(_ edit: TextEdit, file: String = #fileID, line: UInt = #line, column: UInt = #column) {
        self.edit = edit
        self.surface = .init(site: "\(file):\(line):\(column)", rows: 8)
    }

    /// Sets the language name or alias for syntax highlighting (e.g. `"rust"`, `"sql"`, `"ts"`).
    /// Uses the built-in `RuneHighlights` lexers, or forwards the language name to a custom
    /// `highlighter`.
    public func language(_ lang: String) -> Self {
        var copy = self
        copy.surface.languageName = lang.trimmingCharacters(in: .whitespaces).isEmpty ? nil : lang
        return copy
    }

    /// Sets an optional language name for syntax highlighting (`nil` disables language lexing).
    public func languageOpt(_ lang: String?) -> Self {
        var copy = self
        copy.surface.languageName = lang.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        return copy
    }

    /// Uses `highlighter` (cached per highlighter, language, theme, and buffer text) instead of
    /// the built-in lexers.
    public func highlighter(_ highlighter: SyntaxHighlighter) -> Self {
        var copy = self
        copy.surface.highlightSource = .syntax(highlighter)
        return copy
    }

    /// Shorthand for `highlighter` with a custom `(String?, String) -> [SyntaxHighlight]` callback.
    public func highlightWith(
        file: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
        _ f: @escaping @Sendable (String?, String) -> [SyntaxHighlight]
    ) -> Self {
        highlighter(SyntaxHighlighter(file: file, line: line, column: column, f))
    }

    /// Supplies a custom span highlighter returning `RichSpan` ranges directly for the buffer.
    /// Caches output per buffer revision so caret moves and scrolling skip re-highlighting.
    public func highlightSpans(
        file: String = #fileID, line: UInt = #line, column: UInt = #column,
        _ f: @escaping HighlightSpanFn
    ) -> Self {
        var copy = self
        copy.surface.highlightSource = .customSpans(f, site: "\(file):\(line):\(column)")
        return copy
    }

    /// Disambiguates cached highlight output when a custom highlighter closure captures external
    /// state (such as a theme toggle or search query).
    public func highlightKey<K: Hashable>(_ key: K) -> Self {
        var copy = self
        copy.surface.highlightKeys.append("\(String(reflecting: K.self)):\(key.hashValue)")
        return copy
    }

    /// Overrides the `SyntaxTheme` used to colour syntax tokens (defaults to `SyntaxTheme.fromKit`).
    public func syntaxTheme(_ theme: SyntaxTheme) -> Self {
        var copy = self; copy.surface.syntaxThemeValue = theme; return copy
    }

    /// Overrides the monospace text style (defaults to `k.ty.mono`).
    public func style(_ style: TextStyle) -> Self {
        var copy = self; copy.surface.styleValue = style; return copy
    }

    /// Shows or hides the line-number gutter (`true` by default).
    public func lineNumbers(_ on: Bool) -> Self {
        var copy = self; copy.surface.showsLineNumbers = on; return copy
    }

    /// Highlights the active caret line across both the gutter and code pane (`true` by default).
    public func highlightActiveLine(_ on: Bool) -> Self {
        var copy = self; copy.highlightsActiveLine = on; return copy
    }

    /// Highlights matching `()`, `[]`, and `{}` pairs when the caret sits beside a bracket
    /// (`true` by default). Uses paint-only `TextHighlight`s so highlighting never reshapes text.
    public func highlightMatchingBrackets(_ on: Bool) -> Self {
        var copy = self; copy.highlightsMatchingBrackets = on; return copy
    }

    /// Wraps long lines to the editor width when `true`; keeps lines unwrapped with horizontal
    /// scrolling when `false` (the default).
    public func wrap(_ on: Bool) -> Self {
        var copy = self
        copy.surface.wraps = on
        if !on { copy.surface.wrapAnywhere = false }
        return copy
    }

    public func wrapAnywhere(_ on: Bool = true) -> Self {
        var copy = self
        copy.surface.wrapAnywhere = on
        if on { copy.surface.wraps = true }
        return copy
    }

    /// Let an outer scroll view own both axes, including unwrapped overflow.
    public func internalScroll(_ on: Bool) -> Self {
        var c = self
        c.surface.internalScroll = on
        return c
    }
    /// Set the text column's available width after padding and the gutter. This makes
    /// wrapped row counts available on the first frame, before observing layout.
    public func wrapWidth(_ width: Float?) -> Self {
        var c = self
        c.surface.explicitWrapWidth = width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return c
    }
    public func padding(_ x: Float, _ y: Float) -> Self {
        var c = self
        c.surface.padX = x.isFinite ? max(0, x) : 0
        c.surface.padY = y.isFinite ? max(0, y) : 0
        return c
    }
    public func padY(_ y: Float) -> Self { padding(surface.padX, y) }
    public func textHighlight(_ highlight: TextHighlight) -> Self {
        var c = self; c.surface.textHighlights.append(highlight); return c
    }
    public func textHighlights(_ highlights: some Sequence<TextHighlight>) -> Self {
        var c = self; c.surface.textHighlights.append(contentsOf: highlights); return c
    }

    public func firstLine(_ line: Int) -> Self { var c = self; c.surface.firstLine = max(1, line); return c }
    public func gutterDigits(_ digits: Int) -> Self { var c = self; c.surface.gutterDigits = max(1, digits); return c }
    public func gutterWidth(_ width: Float) -> Self {
        var c = self; c.surface.gutterWidth = width.isFinite && width > 0 ? width : nil; return c
    }
    public func folds(_ ranges: [FoldRange]) -> Self { var c = self; c.surface.folds = ranges; return c }
    public func fold(_ range: FoldRange) -> Self { var c = self; c.surface.folds.append(range); return c }
    /// Supply localized fold actions. Nil and blank values use the process label provider.
    public func foldLabels(_ labels: @escaping (FoldLabel) -> String?) -> Self {
        var c = self; c.surface.foldLabelProvider = labels; return c
    }
    public func onFoldToggle(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var c = self; c.surface.toggleFold = f; return c
    }
    public func layoutHandle(_ handle: CodeLayoutHandle) -> Self { var c = self; c.surface.handle = handle; return c }
    public func trailingSpaceOnDoubleClick(_ on: Bool = true) -> Self { var c = self; c.doubleClickSpace = on; return c }
    public func caretStyle(_ style: CaretStyle) -> Self { var c = self; c.caretStyleValue = style; return c }
    public func withoutFieldMenu() -> Self { var c = self; c.fieldMenuDisabled = true; return c }
    public func onInputPress(_ f: @escaping (inout State, InputPress, inout Tx) -> Bool) -> Self {
        var c = self; c.inputPressHandler = f; return c
    }
    public func onEditOpt(_ path: WritableKeyPath<State, TextEdit?>) -> Self {
        onEditOpt(get: { $0[keyPath: path] }, set: { $0[keyPath: path] = $1 })
    }
    public func onEditOpt(
        get: @escaping (State) -> TextEdit?, set: @escaping (inout State, TextEdit) -> Void
    ) -> Self {
        var c = self; c.lens = (get, set); return c
    }

    /// Sets the indentation unit used by `Tab`, `Shift+Tab`, and auto-indent
    /// (defaults to `IndentStyle.spaces(4)`).
    public func indent(_ style: IndentStyle) -> Self {
        var copy = self; copy.indentStyle = style; return copy
    }

    /// Convenience setter for space indentation of `spaces` columns (minimum 1).
    public func tabWidth(_ spaces: Int) -> Self {
        var copy = self; copy.indentStyle = .spaces(max(spaces, 1)); return copy
    }

    /// Convenience setter switching between literal `\t` tabs (`true`) and spaces (`false`).
    public func useTabs(_ tabs: Bool) -> Self {
        var copy = self
        copy.indentStyle = tabs ? .tabs : .spaces(indentStyle.width)
        return copy
    }

    /// Whether `Tab` / `Shift+Tab` indent and outdent instead of moving focus (`true` by default).
    public func indentWithTab(_ on: Bool) -> Self {
        var copy = self; copy.indentsWithTab = on; return copy
    }

    /// Preserves leading whitespace and indents new blocks on `Enter` (`true` by default).
    public func autoIndent(_ on: Bool) -> Self {
        var copy = self; copy.autoIndents = on; return copy
    }

    /// Opt-in auto-closing for `()`, `[]`, `{}`, `""`, `''`, and backticks, plus selection
    /// wrapping, closer overtype, and paired backspace deletion (`false` by default).
    public func autoClosePairs(_ on: Bool) -> Self {
        var copy = self; copy.autoClosesPairs = on; return copy
    }

    /// Placeholder text shown when the editor is empty.
    public func placeholder(_ p: String) -> Self {
        var copy = self; copy.placeholderText = p; return copy
    }

    /// Accessible name for the inner editor (accessibility-only; wrap in `Field` for a visible label).
    public func label(_ l: String) -> Self {
        var copy = self; copy.surface.labelText = l; return copy
    }

    /// Accessible help or validation description for the inner editor (accessibility-only).
    public func description(_ d: String) -> Self {
        var copy = self; copy.surface.descriptionText = d; return copy
    }

    /// Explicit width in points, or `nil` (default) to fill the parent width.
    public func width(_ w: Float?) -> Self {
        var copy = self; copy.surface.widthValue = w; return copy
    }

    /// Minimum visible line count when no fixed `height` is set (default `8`).
    public func rows(_ r: Int) -> Self {
        var copy = self; copy.surface.rowCount = max(r, 1); return copy
    }

    /// Fixed editor height in points with internal vertical scrolling.
    public func height(_ h: Float) -> Self {
        var copy = self; copy.surface.heightValue = h; return copy
    }

    /// Maximum editor height in points before internal vertical scrolling begins.
    public func maxHeight(_ h: Float) -> Self {
        var copy = self; copy.surface.maxHeightValue = h; return copy
    }

    /// Borderless mode for embedding inside a custom surface (no fill, shadow, or focus ring).
    public func plain(_ on: Bool = true) -> Self {
        var copy = self; copy.surface.isPlain = on; return copy
    }

    /// Attaches kit scroll bars to the internal scroll viewport(s) (`false` by default).
    public func scrollBar(_ on: Bool) -> Self {
        var copy = self; copy.surface.scrollBarMode = on ? .kit : .none; return copy
    }

    /// Attaches styled scroll bars to the internal scroll viewport(s).
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> Self {
        var copy = self; copy.surface.scrollBarMode = .styled(style); return copy
    }

    /// Uses visual line start/end for plain `Home`/`End` on macOS (`true` by default).
    public func lineHomeEnd(_ on: Bool) -> Self {
        var copy = self; copy.usesLineHomeEnd = on; return copy
    }

    /// Brings the caret into view when the editor gains focus (`false` by default).
    public func revealCaretOnFocus(_ on: Bool) -> Self {
        var copy = self; copy.revealsCaretOnFocus = on; return copy
    }

    /// Enables or disables spellchecking (`false` by default for code).
    public func spellcheck(_ on: Bool) -> Self {
        var copy = self; copy.isSpellcheck = on; return copy
    }

    /// Marks the editor as invalid (danger outline / ink).
    public func invalid(_ invalid: Bool) -> Self {
        var copy = self; copy.isInvalid = invalid; return copy
    }

    /// Makes the code read-only: keeps focus, selection, and Copy while ignoring all editing keys
    /// and letting `Tab` move focus normally.
    public func readOnly(_ readOnly: Bool) -> Self {
        var copy = self; copy.isReadOnly = readOnly; return copy
    }

    /// Visual state override (`state_setters!`).
    public func state(_ s: ControlVisualState) -> Self {
        var copy = self; copy.visualState = s; return copy
    }

    /// Disables the editor when `d` is `true` (`state_setters!`).
    public func disabled(_ d: Bool) -> Self {
        var copy = self
        if d { copy.visualState = .disabled }
        return copy
    }

    /// Additional spans merged on top of syntax highlighting spans.
    public func spans(_ spans: [RichSpan]) -> Self {
        var copy = self; copy.surface.extraSpans.append(contentsOf: spans); return copy
    }

    /// Adds a full-width `LineFill` under the specified byte range.
    public func lineFill(_ fill: LineFill) -> Self {
        var copy = self; copy.surface.lineFillsList.append(fill); return copy
    }

    /// Adds multiple full-width `LineFill`s.
    public func lineFills<S: Sequence>(_ fills: S) -> Self where S.Element == LineFill {
        var copy = self; copy.surface.lineFillsList.append(contentsOf: fills); return copy
    }

    /// Overrides the insertion caret colour.
    public func caretColor(_ color: Color) -> Self {
        var copy = self; copy.caretColorValue = color; return copy
    }

    /// Controls caret blinking while focused.
    public func caretBlink(_ on: Bool) -> Self {
        var copy = self; copy.caretBlinkValue = on; return copy
    }

    /// Overrides the selection highlight colour.
    public func selectionColor(_ color: Color) -> Self {
        var copy = self; copy.surface.selectionColorValue = color; return copy
    }

    /// Overrides active/inactive selection styling.
    public func selectionStyle(_ style: SelectionStyle) -> Self {
        var copy = self; copy.surface.selectionStyleValue = style; return copy
    }

    /// Connects the editor to the app-owned `TextEdit`.
    public func onEdit(_ keyPath: WritableKeyPath<State, TextEdit>) -> Self {
        onEdit(get: { $0[keyPath: keyPath] }, set: { $0[keyPath: keyPath] = $1 })
    }

    /// Connects the editor to the app-owned `TextEdit` through a `(get, set)` accessor pair.
    public func onEdit(
        get: @escaping (State) -> TextEdit,
        set: @escaping (inout State, TextEdit) -> Void
    ) -> Self {
        onEditOpt(get: get, set: set)
    }

    /// Called once per `Cmd/Ctrl+Enter` press on an editable field after the user key handler declines it.
    public func onSubmit(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self; copy.onSubmitHandler = f; return copy
    }

    /// Intercepts keys on the focused editor before built-in code-editing shortcuts (`Tab`,
    /// `Enter`, auto-close pairs). Return `true` to consume the key.
    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self; copy.onKeyHandler = f; return copy
    }

    /// Called after the buffer text changes (from both default editing and built-in code shortcuts).
    public func onChange(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    /// Called after caret or selection changes.
    public func onInputSelection(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self; copy.onSelectionHandler = f; return copy
    }

    /// Intercepts paste into the focused editor.
    public func onInputPaste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> Self {
        var copy = self; copy.onPasteHandler = f; return copy
    }

    /// Intercepts Copy and Cut on the focused editor.
    public func onInputCopy(_ f: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) -> Self {
        var copy = self; copy.onCopyHandler = f; return copy
    }

    /// Secondary press (right-click, context menu) on the inner editor.
    public func onSecondaryPress(_ f: @escaping (inout State, PointerPress, inout Tx) -> Void) -> Self {
        var copy = self; copy.onSecondaryHandler = f; return copy
    }

    /// Extends or customizes the inner editor's built-in context menu.
    public func fieldMenu(
        _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
    ) -> Self {
        var copy = self; copy.fieldMenuConfig = (build, onPick); return copy
    }

    /// Called when the focused inner editor loses focus.
    public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self; copy.onBlurHandler = f; return copy
    }

    /// Called with `true`/`false` when focus enters or leaves the editor inside the window.
    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self; copy.onFocusChangeHandler = f; return copy
    }
}
#endif
