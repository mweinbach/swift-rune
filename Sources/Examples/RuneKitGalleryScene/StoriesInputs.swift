import Foundation
import Rune
import RuneKit

// MARK: - TextInput, TextArea, Field, Select, Combobox

private func inputCol(_ gap: Float, _ width: Float) -> El<GalleryState> {
    col().gap(gap).w(width).itemsStretch()
}

private func galleryScrollBar(_ k: Kit) -> KitScrollBarStyle {
    KitScrollBarStyle.fromKit(k)
}

func textInputPlayground(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        TextInput<GalleryState>(key: "ti-play", \.edits[0])
            .placeholder("Placeholder")
            .build(k)
    )
}

func textInputCopy(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        TextInput<GalleryState>(key: "ti-copy", \.dummyEdit)
            .placeholder("api.example.com/v1")
            .copyButton()
            .build(k)
    )
}

func textInputControlled(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let val = s.edits[1].text.isEmpty && !s.is("typed") ? "Controlled value" : s.edits[1].text
    return col().gap(12)
        .child(
            TextInput<GalleryState>(key: "ti-ctrl", \.edits[1])
                .placeholder("Type here…")
                .onChange { st, _, _ in st.on.insert("typed") }
                .build(k)
        )
        .child(text("Value: \(val)").font(TextStyle(size: 12, weight: 440, lineHeight: 24)).color(k.c.stdText))
}

func textInputAppearances(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(20, 280)
        .child(TextInput<GalleryState>(key: "ti-base", \.dummyEdit).placeholder("Base (28px)").build(k))
        .child(TextInput<GalleryState>(key: "ti-large", \.dummyEdit).placeholder("Large (32px)").large().build(k))
        .child(TextInput<GalleryState>(key: "ti-large-copy", \.dummyEdit).placeholder("Large with copy").large().copyButton().build(k))
}

func textInputWithField(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(24, 280)
        .child(
            Field<GalleryState>()
                .label("Label")
                .info()
                .prefix("Prefix")
                .control(TextInput<GalleryState>(key: "ti-f1", \.dummyEdit).placeholder("Text").copyButton().build(k))
                .suffix("Suffix")
                .build(k)
                .key("field-1")
        )
        .child(
            Field<GalleryState>()
                .label("Label")
                .prefix("Prefix")
                .control(TextInput<GalleryState>(key: "ti-f2", \.dummyEdit).placeholder("Text").copyButton().invalid(true).build(k))
                .suffix("Suffix")
                .build(k)
                .key("field-2")
        )
}

/// Read-only `TextInput` and `TextArea` (`readOnly(true)`): focusable with visible caret,
/// keyboard navigation (arrows, Shift+arrows, Home/End, word steps), pointer selection, and Copy,
/// while refusing edits, Cut, Paste, Undo/Redo, and IME.
func textInputReadOnly(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let status = s.pick["ro-status"]
        ?? "Arrows, Shift+arrows, Home/End, Cmd/Ctrl+A and Cmd/Ctrl+C work; typing, Cut and Paste are blocked."
    func report(_ name: String, _ idx: Int) -> (inout GalleryState, inout Tx) -> Void {
        { st, _ in
            let e = st.readOnlyEdits[idx]
            let r = e.selectedUTF8Range
            let msg: String
            if r.isEmpty {
                msg = "\(name): caret at byte \(r.lowerBound)"
            } else {
                msg = "\(name): selected \(r.lowerBound)..\(r.upperBound) (\(String(reflecting: e.selectedText)))"
            }
            st.pick["ro-status"] = msg
        }
    }
    return inputCol(16, 360)
        .child(
            Field<GalleryState>()
                .label("Read-only TextInput")
                .control(
                    TextInput<GalleryState>(key: "ro-input", \.readOnlyEdits[0])
                        .label("Endpoint URL")
                        .readOnly(true)
                        .copyButton()
                        .width(nil)
                        .onInputSelection(report("TextInput", 0))
                        .onAction { st, tx in
                            tx.copyText(st.readOnlyEdits[0].text)
                            st.pick["ro-status"] = "Copied full endpoint URL"
                        }
                        .build(k)
                )
                .build(k)
                .key("ro-field-0")
        )
        .child(
            Field<GalleryState>()
                .label("Read-only TextArea")
                .control(
                    TextArea<GalleryState>(key: "ro-area", \.readOnlyEdits[1])
                        .label("Source preview")
                        .readOnly(true)
                        .rows(4)
                        .width(nil)
                        .onInputSelection(report("TextArea", 1))
                        .build(k)
                )
                .build(k)
                .key("ro-field-1")
        )
        .child(text(status).key("ro-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))
}

func textInputStates(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(20, 280)
        .child(TextInput<GalleryState>(key: "tis-def", \.dummyEdit).placeholder("Default").build(k))
        .child(TextInput<GalleryState>(key: "tis-val", \.dummyEdit).placeholder("With value").build(k))
        .child(TextInput<GalleryState>(key: "tis-copy", \.dummyEdit).placeholder("With copy").copyButton().build(k))
        .child(TextInput<GalleryState>(key: "tis-inv", \.dummyEdit).placeholder("Invalid").invalid(true).copyButton().build(k))
        .child(TextInput<GalleryState>(key: "tis-dis", \.dummyEdit).placeholder("Disabled").disabled(true).build(k))
        .child(TextInput<GalleryState>(key: "tis-dis2", \.dummyEdit).placeholder("Disabled with value").disabled(true).copyButton().build(k))
}

func textareaPlayground(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(TextArea<GalleryState>(key: "ta-play", \.edits[2]).placeholder("Placeholder").build(k))
}

func textareaControlled(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(12, 280)
        .child(TextArea<GalleryState>(key: "ta-ctrl", \.dummyEdit).placeholder("Type here…").build(k))
        .child(text("Value: Controlled value").font(TextStyle(size: 12, weight: 440, lineHeight: 24)).color(k.c.stdText))
}

func textareaWithField(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(24, 280)
        .child(
            Field<GalleryState>()
                .label("Label")
                .info()
                .prefix("Prefix")
                .control(TextArea<GalleryState>(key: "taf1", \.dummyEdit).placeholder("Text").build(k))
                .suffix("Suffix")
                .build(k)
                .key("ta-field-1")
        )
        .child(
            Field<GalleryState>()
                .label("Label")
                .prefix("Prefix")
                .control(TextArea<GalleryState>(key: "taf2", \.dummyEdit).placeholder("Text").invalid(true).build(k))
                .suffix("Suffix")
                .build(k)
                .key("ta-field-2")
        )
}

func textareaStates(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(20, 280)
        .child(TextArea<GalleryState>(key: "tas-def", \.dummyEdit).placeholder("Default").build(k))
        .child(TextArea<GalleryState>(key: "tas-val", \.dummyEdit).placeholder("With value").build(k))
        .child(TextArea<GalleryState>(key: "tas-inv", \.dummyEdit).placeholder("Invalid").invalid(true).build(k))
        .child(TextArea<GalleryState>(key: "tas-dis", \.dummyEdit).placeholder("Disabled").disabled(true).build(k))
        .child(TextArea<GalleryState>(key: "tas-dis2", \.dummyEdit).placeholder("Disabled with value").disabled(true).build(k))
}

/// `TextArea.plain()`, `TextArea.trailing(El)`, and `TextArea.scrollBar(Bool)` /
/// `TextArea.scrollBarStyled(KitScrollBarStyle)`: a borderless chat composer inside a custom
/// container, a commit box with a trailing button beside an auto-growing viewport, and a capped
/// field with a styled scroll bar.
func textareaComposer(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let status = s.pick["composer-status"]
        ?? "Try typing, scrolling the viewports, or tabbing to Send / Commit."
    let styledBar = galleryScrollBar(k)
        .alwaysVisible()
        .thumb(k.c.textAccent)
        .thumbHover(k.c.borderFocus)
        .track(k.c.layer02)
    return inputCol(16, 340)
        .child(
            col()
                .key("plain-composer")
                .role(.textInput)
                .wFull()
                .bg(k.c.layer01)
                .border(1, k.c.borderBase)
                .rounded(k.radius.lg)
                .child(
                    TextArea<GalleryState>(key: "composer-plain", \.edits[8])
                        .label("Message")
                        .placeholder("Ask anything…")
                        .plain()
                        .width(nil)
                        .autoGrow(1, 4)
                        .scrollBar(true)
                        .build(k)
                )
                .child(
                    row()
                        .wFull()
                        .px(8)
                        .pb(8)
                        .gap(8)
                        .itemsCenter()
                        .child(k.badge("Plain composer"))
                        .child(el().grow(1))
                        .child(
                            Button<GalleryState>(key: "composer-send", "Send")
                                .controlSize(.small)
                                .variant(.contrast)
                                .onPress { st in
                                    let len = st.edits[8].text.utf8.count
                                    st.pick["composer-status"] = "Sent plain draft (\(len) bytes)"
                                }
                                .build(k)
                        )
                )
        )
        .child(
            Field<GalleryState>()
                .label("Trailing action")
                .control(
                    TextArea<GalleryState>(key: "composer-trailing", \.edits[9])
                        .label("Commit message")
                        .placeholder("Commit message…")
                        .width(nil)
                        .autoGrow(1, 3)
                        .scrollBar(true)
                        .trailing(
                            Button<GalleryState>(key: "composer-commit", "Commit")
                                .controlSize(.small)
                                .variant(.submit)
                                .onPress { st in
                                    let len = st.edits[9].text.utf8.count
                                    st.pick["composer-status"] = "Committed (\(len) bytes)"
                                }
                                .build(k)
                        )
                        .build(k)
                )
                .build(k)
                .key("composer-field-1")
        )
        .child(
            Field<GalleryState>()
                .label("Styled scroll bar")
                .control(
                    TextArea<GalleryState>(key: "composer-styled", \.edits[10])
                        .label("Release notes")
                        .width(nil)
                        .maxHeight(88)
                        .scrollBarStyled(styledBar)
                        .build(k)
                )
                .build(k)
                .key("composer-field-2")
        )
        .child(text(status).key("composer-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))
}

/// `TextArea.lineHomeEnd(Bool)` and `Shift+Insert` paste.
func textareaCodeKeys(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let lineHomeEnd = !s.is("code-keys-native")
    let edit = s.edits[11]
    let mode = lineHomeEnd ? "line_home_end(true)" : "line_home_end(false) (native macOS)"
    let status = "Mode: \(mode) · Caret: \(edit.anchor)..\(edit.cursor) · Shift+Insert pastes on Linux/Windows."
    return inputCol(12, 340)
        .child(
            Checkbox<GalleryState>(checked: lineHomeEnd)
                .label("Line-based Home / End on macOS")
                .onToggle { st in st.flip("code-keys-native") }
                .build(k)
                .key("code-keys-toggle")
        )
        .child(
            Field<GalleryState>()
                .label("Code editor")
                .control(
                    TextArea<GalleryState>(key: "code-keys-area", \.edits[11])
                        .label("Code editor")
                        .description("Home and End jump to visual line edges when enabled; Cmd+Home/End jump to document ends")
                        .width(nil)
                        .rows(4)
                        .lineHomeEnd(lineHomeEnd)
                        .build(k)
                )
                .build(k)
                .key("code-keys-field")
        )
        .child(text(status).key("code-keys-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))
}

/// `TextArea.revealCaretOnFocus(Bool)`: tall scrolled multi-line editor whose offscreen caret
/// scrolls into view when focused via Tab or `Tx.focus`.
func textareaFocusCaret(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let reveal = !s.is("focus-caret-off")
    let edit = s.focusCaretEdit
    let mode = reveal ? "reveal_caret_on_focus(true)" : "reveal_caret_on_focus(false) (default)"
    let status = "Mode: \(mode) · Caret byte: \(edit.cursor) · Press Tab from the buttons or click Focus editor."
    return inputCol(12, 360)
        .child(
            Checkbox<GalleryState>(checked: reveal)
                .label("Reveal caret on focus")
                .onToggle { st in st.flip("focus-caret-off") }
                .build(k)
                .key("focus-caret-toggle")
        )
        .child(
            row().gap(8)
                .child(
                    Button<GalleryState>(key: "focus-caret-reset", "Scroll to top")
                        .onPress { _, tx in
                            tx.blur()
                            tx.scrollToY("focus-caret-area/scroll", 0)
                        }
                        .build(k)
                )
                .child(
                    Button<GalleryState>(key: "focus-caret-btn", "Focus editor")
                        .onPress { _, tx in
                            tx.focus("focus-caret-area", ring: true)
                        }
                        .build(k)
                )
        )
        .child(
            Field<GalleryState>()
                .label("Release log")
                .control(
                    TextArea<GalleryState>(key: "focus-caret-area", \.focusCaretEdit)
                        .label("Release log")
                        .description("Caret starts at line 30; Tab or Focus editor reveals it when enabled")
                        .width(nil)
                        .maxHeight(140)
                        .scrollBar(true)
                        .revealCaretOnFocus(reveal)
                        .build(k)
                )
                .build(k)
                .key("focus-caret-field")
        )
        .child(text(status).key("focus-caret-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))
}

func fieldTextInput(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(0, 280).child(
        Field<GalleryState>()
            .label("Label")
            .info()
            .prefix("Prefix")
            .control(TextInput<GalleryState>(key: "fti", \.dummyEdit).placeholder("Text").copyButton().build(k))
            .suffix("Suffix")
            .build(k)
    )
}

func fieldDirectChild(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(0, 280).child(
        Field<GalleryState>()
            .label("Label")
            .prefix("Prefix")
            .control(TextInput<GalleryState>(key: "fdc", \.dummyEdit).placeholder("Text").build(k))
            .suffix("Suffix")
            .build(k)
    )
}

func fieldTextarea(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(0, 280).child(
        Field<GalleryState>()
            .label("Label")
            .prefix("Prefix")
            .control(TextArea<GalleryState>(key: "fta", \.dummyEdit).placeholder("Text").build(k))
            .suffix("Suffix")
            .build(k)
    )
}

func fieldInvalid(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(0, 280).child(
        Field<GalleryState>()
            .label("Label")
            .prefix("Prefix")
            .control(TextInput<GalleryState>(key: "finv", \.dummyEdit).placeholder("Text").copyButton().invalid(true).build(k))
            .suffix("Suffix")
            .build(k)
    )
}

/// TextInput, TextArea and TextField forwarding `onSecondaryPress`, `onInputPaste`,
/// `description` and `onSubmit` to their inner editors.
func textInputHooks(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let intercept = !s.is("hooks-pass-paste")
    let status = s.pick["hooks-status"]
        ?? "Right-click any field, paste text or files, or press Return in TextField."
    let (target, targetIdx): (String, Int) = {
        switch s.pick["hooks-menu-field"] {
        case "TextArea": return ("TextArea", 5)
        case "TextField": return ("TextField", 6)
        default: return ("TextInput", 4)
        }
    }()
    func openMenu(_ name: String) -> (inout GalleryState, PointerPress, inout Tx) -> Void {
        { st, p, _ in
            st.menuAt = p
            st.pick["hooks-menu-field"] = name
            st.pick["hooks-status"] = String(format: "Context menu on %@ at (%.0f, %.0f)", name, p.window.x, p.window.y)
        }
    }
    func onPaste(_ idx: Int, _ name: String) -> (inout GalleryState, ClipboardContent, inout Tx) -> Bool {
        { st, content, _ in
            let files = content.files.count
            if files > 0 {
                st.edits[idx].insert("[\(files) file(s)]")
                st.pick["hooks-status"] = "\(name) intercepted \(files) file(s)"
                return true
            }
            if !st.is("hooks-pass-paste") {
                let trimmed = content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                st.edits[idx].insert("[pasted: \(trimmed)]")
                st.pick["hooks-status"] = "\(name) intercepted paste (\(trimmed.count) chars)"
                return true
            }
            st.pick["hooks-status"] = "\(name) passed paste through"
            return false
        }
    }
    let body = inputCol(16, 320)
        .child(
            Checkbox<GalleryState>(checked: intercept)
                .label("Intercept paste in on_input_paste")
                .onToggle { st in st.flip("hooks-pass-paste") }
                .build(k)
                .key("hooks-intercept")
        )
        .child(
            Field<GalleryState>()
                .label("TextInput")
                .control(
                    TextInput<GalleryState>(key: "hooks-input", \.edits[4])
                        .label("TextInput")
                        .description("Right-click for menu or paste to intercept")
                        .placeholder("Right-click or paste…")
                        .width(nil)
                        .onSecondaryPress(openMenu("TextInput"))
                        .onInputPaste(onPaste(4, "TextInput"))
                        .build(k)
                )
                .build(k)
                .key("hooks-field-0")
        )
        .child(
            Field<GalleryState>()
                .label("TextArea")
                .control(
                    TextArea<GalleryState>(key: "hooks-area", \.edits[5])
                        .label("TextArea")
                        .description("Multi-line editor with custom menu and paste hook")
                        .placeholder("Right-click anywhere in box or paste…")
                        .width(nil)
                        .onSecondaryPress(openMenu("TextArea"))
                        .onInputPaste(onPaste(5, "TextArea"))
                        .build(k)
                )
                .build(k)
                .key("hooks-field-1")
        )
        .child(
            TextField<GalleryState>(key: "hooks-field", "TextField", \.edits[6])
                .placeholder("Type and press Return…")
                .description("Supports description, on_submit, paste and menu")
                .onSubmit { st, _, _ in
                    let v = st.edits[6].text
                    st.pick["hooks-status"] = "TextField submitted: \(String(reflecting: v))"
                }
                .onSecondaryPress(openMenu("TextField"))
                .onInputPaste(onPaste(6, "TextField"))
                .build(k)
        )
        .child(text(status).key("hooks-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))

    return contextMenu("text-hooks-menu", trigger: body, at: s.menuAt)
        .onClose { st in st.menuAt = nil }
        .item(MenuItem<GalleryState>("Insert sample in \(target)").onSelect { st in
            st.edits[targetIdx].insert("sample")
            st.menuAt = nil
            st.pick["hooks-status"] = "Inserted sample in \(target)"
        })
        .item(MenuItem<GalleryState>("Clear \(target)").onSelect { st in
            st.edits[targetIdx] = TextEdit("")
            st.menuAt = nil
            st.pick["hooks-status"] = "Cleared \(target)"
        })
        .build(kit: k, layer: &layer)
}

// MARK: - Select

private let galleryFruits: [String] = ["Apple", "Banana", "Cherry", "Date", "Elderberry"]

private func fruitSelect(_ s: GalleryState, _ key: String) -> Select<GalleryState> {
    Select<GalleryState>(key, options: galleryFruits)
        .label("Fruit")
        .placeholder("Pick a fruit")
        .current(s.pick[key])
        .open(s.isOpen(key))
        .onToggle { st in st.toggleOpen(key) }
        .onClose { st in st.open = nil }
        .onChoose { st, v, _ in
            st.pick[key] = v
            st.open = nil
        }
}

func selectPlayground(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(fruitSelect(s, "select-playground").build(kit: k, layer: &layer))
}

func selectGrouped(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let cities: [(String, String)] = [
        ("North", "Boston"),
        ("South", "Miami"),
        ("South", "Atlanta"),
        ("West", "Seattle"),
        ("West", "Denver"),
    ]
    return row().child(
        Select<GalleryState>.grouped("select-grouped", options: cities)
            .label("City")
            .placeholder("Pick a fruit")
            .current(s.pick["select-grouped"])
            .open(s.isOpen("select-grouped"))
            .onToggle { st in st.toggleOpen("select-grouped") }
            .onClose { st in st.open = nil }
            .onChoose { st, v, _ in
                st.pick["select-grouped"] = v
                st.open = nil
            }
            .build(kit: k, layer: &layer)
    )
}

func selectInvalid(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(fruitSelect(s, "select-invalid").invalid(true).build(kit: k, layer: &layer))
}

func selectDisabled(_: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        Select<GalleryState>("select-disabled", options: galleryFruits)
            .current("Cherry")
            .disabled(true)
            .build(kit: k, layer: &layer)
    )
}

func selectStates(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    func pick(_ key: String, _ st: ControlVisualState) -> Select<GalleryState> {
        Select<GalleryState>(key, options: galleryFruits)
            .label("Fruit")
            .placeholder("Pick a fruit")
            .current("Banana")
            .state(st)
    }
    func line(_ name: String, _ e: El<GalleryState>) -> El<GalleryState> {
        row().gap(16).itemsCenter()
            .child(text(name).font(k.ty.small).color(k.c.textFaint).w(72))
            .child(e)
    }
    func field(_ key: String, _ st: ControlVisualState) -> Select<GalleryState> {
        pick(key, st).appearance(.field)
    }
    return col().gap(10)
        .child(line("Inline", pick("i1", .rest).trigger(kit: k)).key("s-i1"))
        .child(line("Hover", pick("i2", .hover).trigger(kit: k)).key("s-i2"))
        .child(line("Open", pick("i3", .rest).open(true).trigger(kit: k)).key("s-i3"))
        .child(line("Disabled", pick("i4", .rest).disabled(true).trigger(kit: k)).key("s-i4"))
        .child(line("Field", field("f1", .rest).trigger(kit: k)).key("s-f1"))
        .child(line("Hover", field("f2", .hover).trigger(kit: k)).key("s-f2"))
        .child(line("Focus", field("f3", .focus).trigger(kit: k)).key("s-f3"))
        .child(line("Invalid", field("f4", .rest).invalid(true).trigger(kit: k)).key("s-f4"))
        .child(line("Disabled", field("f5", .rest).disabled(true).trigger(kit: k)).key("s-f5"))
        .child(line("Open", fruitSelect(s, "select-states").appearance(.field).build(kit: k, layer: &layer)).key("s-open"))
}

func selectWithField(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    inputCol(0, 280).child(
        Field<GalleryState>()
            .label("Fruit")
            .info()
            .prefix("Optional helper")
            .control(
                fruitSelect(s, "select-with-field")
                    .appearance(.field)
                    .fill()
                    .menuWidth(280)
                    .build(kit: k, layer: &layer)
            )
            .suffix("After selection")
            .build(k)
    )
}

/// Closed `Select` opted into `stepClosed(true)`: Up and Down step through options without
/// opening the popup, while Alt+Down, Space and clicking still open it.
func selectStepClosed(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let themes = ["System", "Light", "Dark"]
    let current = s.picked("step-closed", "Light")
    let select = Select<GalleryState>("step-closed", options: themes)
        .label("Theme")
        .placeholder("Choose theme")
        .appearance(.field)
        .width(200)
        .current(current)
        .open(s.isOpen("step-closed"))
        .stepClosed(true)
        .onToggle { st in st.toggleOpen("step-closed") }
        .onClose { st in st.open = nil }
        .onChoose { st, v, _ in
            st.pick["step-closed"] = v
            st.open = nil
        }
        .build(kit: k, layer: &layer)
    return col().gap(10).itemsStart()
        .child(select)
        .child(
            text("Selected: \(current) — Up/Down steps while closed; Alt+Down or Space opens.")
                .font(k.ty.small)
                .color(k.c.textMuted)
        )
}

// MARK: - Combobox (searchable, animated-filter, localized, key-preview)

public let galleryComboModels: [(id: String, label: String)] = (0..<200).map { i in
    (String(format: "model-%d", i), String(format: "Model %03d", i))
}

private let galleryComboItems: [ComboboxItem] = galleryComboModels.map {
    ComboboxItem(id: $0.id, label: $0.label)
}

public func filteredGalleryModels(query: String) -> [(id: String, label: String)] {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.isEmpty { return galleryComboModels }
    return galleryComboModels.filter { $0.label.lowercased().contains(q) || $0.id.lowercased().contains(q) }
}

private func modelsCombobox(
    _ s: GalleryState,
    key: String,
    state keyPath: WritableKeyPath<GalleryState, ComboboxState>,
    animate: Bool
) -> Combobox<GalleryState> {
    Combobox<GalleryState>(key, state: keyPath, options: galleryComboItems)
        .label("Model")
        .placeholder("Choose model")
        .current(s.pick[key])
        .animateFiltering(animate)
        .onChoose { st, id, _ in st.pick[key] = id }
}

func comboboxSearchable(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    modelsCombobox(s, key: "model", state: \.combo, animate: false).build(s, kit: k, layer: &layer)
}

func comboboxAnimatedFilter(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    modelsCombobox(s, key: "model-animated", state: \.comboAnimated, animate: true).build(s, kit: k, layer: &layer)
}

func comboboxLocalized(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let options = [
        ComboboxItem(id: "rapide", label: "Rapide"),
        ComboboxItem(id: "precis", label: "Précis"),
        ComboboxItem(id: "equilibre", label: "Équilibré"),
    ]
    return Combobox<GalleryState>("modele", state: \.comboLocalized, options: options)
        .label("Modèle")
        .placeholder("Choisir un modèle")
        .searchPlaceholder("Rechercher des modèles…")
        .searchLabel("Rechercher des modèles")
        .emptyMessage("Aucun modèle")
        .current(s.pick["modele"])
        .onChoose { st, id, _ in st.pick["modele"] = id }
        .build(s, kit: k, layer: &layer)
}

/// Ancestor `El.onKeyPreview` closing a tooltip anchored on a combobox text input on the first
/// Escape before the focused input's own `onKey` closes the open option list on the second Escape.
func comboboxKeyPreview(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let options = ["Claude Sonnet", "GPT-5", "Gemini Pro", "Llama 4"]
    let tipOpen = s.is("kp-tip")
    let listOpen = s.is("kp-list")
    let query = s.keyPreviewEdit.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let matches = options.filter { query.isEmpty || $0.lowercased().contains(query) }
    let lastEvent = s.picked("kp-log", "Focus input and press Escape twice")

    let field = TextInput<GalleryState>(key: "kp-input", \.keyPreviewEdit)
        .width(280)
        .placeholder("Filter models (press Escape)…")
        .onChange { st, _, _ in
            st.on.insert("kp-list")
        }
        .onKey { st, ev, tx in
            if ev.key == .escape && !tx.isKeyRepeat && st.is("kp-list") {
                st.on.remove("kp-list")
                st.pick["kp-log"] = "2nd Escape: focused input closed option list"
                return true
            }
            return false
        }
        .build(k)

    let anchored = Tooltip<GalleryState>("kp-tip")
        .trigger(field)
        .placement(.top)
        .open(tipOpen)
        .text(k, "1st Escape closes this tooltip before the list")
        .build(kit: k, layer: &layer)

    var wrap: El<GalleryState> = col()
        .key("kp-wrap")
        .w(320)
        .gap(8)
        .p(12)
        .rounded(k.radius.md)
        .bg(k.c.layer01)
        .border(1, k.c.borderWeak)
        .onKeyPreview { st, ev, tx in
            if ev.key == .escape && !tx.isKeyRepeat && st.is("kp-tip") {
                st.on.remove("kp-tip")
                st.pick["kp-log"] = "1st Escape: ancestor on_key_preview closed tooltip"
                return true
            }
            return false
        }
        .child(
            row().wFull().itemsCenter().justifyBetween()
                .child(text("El::on_key_preview").font(k.ty.uiMedium).color(k.c.textStrong))
                .child(
                    Button<GalleryState>(key: "kp-reset", "Reset")
                        .variant(.ghost)
                        .controlSize(.small)
                        .onPress { st, tx in
                            st.on.insert("kp-tip")
                            st.on.insert("kp-list")
                            st.pick.removeValue(forKey: "kp-log")
                            tx.focus("kp-input", ring: true)
                        }
                        .build(k)
                )
        )
        .child(anchored)

    if listOpen {
        var list: El<GalleryState> = col()
            .key("kp-list-box")
            .w(280)
            .p(4)
            .gap(2)
            .rounded(k.radius.md)
            .bg(k.c.surfaceRaised)
            .border(1, k.c.borderBase)
        if matches.isEmpty {
            list = list.child(text("No matching models").font(k.ty.small).color(k.c.textMuted).p(6))
        } else {
            for opt in matches {
                list = list.child(
                    row()
                        .key("kp-opt-\(opt)")
                        .wFull()
                        .h(28)
                        .px(8)
                        .itemsCenter()
                        .rounded(k.radius.sm)
                        .hover(k.c.hover)
                        .onClick { st, tx in
                            st.keyPreviewEdit = TextEdit(opt)
                            tx.focus("kp-input", ring: false)
                            st.on.remove("kp-list")
                        }
                        .child(text(opt).font(k.ty.uiCompact).color(k.c.textBase))
                )
            }
        }
        wrap = wrap.child(list)
    }

    wrap = wrap
        .child(
            text("Tooltip: \(tipOpen ? "Open" : "Closed") · List: \(listOpen ? "Open" : "Closed")")
                .font(k.ty.smallMedium)
                .color(k.c.textBase)
        )
        .child(text(lastEvent).font(k.ty.small).color(k.c.textMuted).wrap(.wrap))

    return col().p(48).itemsStart().child(wrap)
}

// MARK: - NumberField scrubbing (upstream fdb9e7c4f)

/// Rust `{phase:?}` spelling of a `ScrubPhase`.
private func scrubPhaseDebug(_ phase: ScrubPhase) -> String {
    switch phase {
    case .began: return "Began"
    case .changed: return "Changed"
    case .ended: return "Ended"
    case .cancelled: return "Cancelled"
    }
}

/// Scrubbable X / Y / Z `NumberField` row: drag any axis prefix sideways (Shift = 10×, Alt = 0.1×,
/// Escape cancels) or click without moving to type.
func numberFieldScrub(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let status = s.pick["nf-scrub-status"]
        ?? "Drag X, Y, or Z sideways (Shift 10×, Alt 0.1×, Escape cancels); click to focus and type."
    func axis(_ idx: Int, _ name: String, _ key: String) -> El<GalleryState> {
        NumberField<GalleryState>(key: key, s.scrubXyz[idx], \.scrubXyz[idx])
            .label(name)
            .prefix(name)
            .range(-100.0...100.0)
            .step(0.1)
            .decimals(2)
            .width(112.0)
            .scrub(true)
            .onScrub { st, v, phase, _ in
                st.pick["nf-scrub-status"] = "\(name): \(String(format: "%.2f", v)) (\(scrubPhaseDebug(phase)))"
            }
            .build(k)
    }
    return col()
        .gap(10.0)
        .itemsStart()
        .child(
            row()
                .gap(8.0)
                .centerY()
                .child(axis(0, "X", "scrub-x"))
                .child(axis(1, "Y", "scrub-y"))
                .child(axis(2, "Z", "scrub-z"))
        )
        .child(text(status).key("nf-scrub-status").font(k.ty.small).color(k.c.textMuted).wrap(.wrap))
}
