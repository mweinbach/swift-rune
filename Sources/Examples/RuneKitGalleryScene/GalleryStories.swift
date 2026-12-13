import Foundation
import OpenCodeTheme
import Rune
import RuneKit

func galleryCaption(_ k: Kit, _ label: String) -> El<GalleryState> {
    text(label).font(TextStyle(size: 12, weight: 440, lineHeight: 24)).color(k.c.textWeak)
}

func galleryBodyText(_ k: Kit, _ s: String) -> El<GalleryState> {
    text(s).font(TextStyle(size: 14, weight: 440, lineHeight: 24)).color(k.c.textBase)
}

func galleryOverlayText(_ k: Kit, _ s: String) -> El<GalleryState> {
    text(s).font(TextStyle(size: 13, weight: 440, lineHeight: 24)).color(k.c.textBase)
}

func galleryFlex(_ gap: Float) -> El<GalleryState> {
    row().gap(gap).itemsCenter().flexWrap(true)
}

private let serveCommand = "opencode serve --port 4096 --hostname 0.0.0.0"
private let longPathText = "~/Projects/rune/crates/rune-kit/src/components/settings/appearance_panel.rs"
private let longFilenameText = "Quarterly report final revised version two of the budget.xlsx"

public func galleryFocusCaretSample() -> String {
    (1...30).map { i in
        String(format: "Line %02d: multi-line entry with caret parked at the end.", i)
    }.joined(separator: "\n")
}

public let galleryNowrapCode: String = """
pub fn render_file_entry(name: &str, max_width: f32, elide_middle: bool) -> El {
    let label = text(name).w(max_width).max_lines(2);
    if elide_middle { label.elide_middle() } else { label }
}
// Long unwrapped line that extends past the viewport width so scroll_xy scrolls sideways under the caret.
fn main() { println!("hello from an unwrapped multiline text_input"); }
"""

func dialogBasic(_ s: GalleryState, _ k: Kit, _ overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    if s.isOpen("dialog") {
        overlays.append(
            k.dialog(
                key: "dialog",
                title: "Dialog",
                description: "Description",
                onDismiss: { $0.open = nil },
                body: galleryBodyText(k, "Dialog body content.")
            )
        )
    }
    return k.button(key: "opener", "Open dialog", variant: .neutral) { st, _ in
        st.toggleOpen("dialog")
    }
}

func dialogFit(_ s: GalleryState, _ k: Kit, _ overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    if s.isOpen("dialog-fit") {
        let actions: El<GalleryState> = row().wFull().p(16).gap(8).justifyEnd()
            .child(k.button(key: "dialog-fit-cancel", "Cancel", variant: .ghost) { st, _ in st.open = nil })
            .child(k.button(key: "dialog-fit-delete", "Delete", variant: .danger) { st, _ in st.open = nil })
        overlays.append(
            k.dialog(
                key: "dialog-fit",
                title: "Delete item?",
                description: "This cannot be undone.",
                maxWidth: 400,
                onDismiss: { $0.open = nil },
                body: actions
            )
        )
    }
    return k.button(key: "opener", "Open confirmation", variant: .neutral) { st, _ in
        st.toggleOpen("dialog-fit")
    }
}

func dialogCloseDisabled(_ s: GalleryState, _ k: Kit, _ overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    let saving = !s.is("dialog-close-enabled")
    let toggleLabel = saving ? "Autoriser la fermeture" : "Bloquer la fermeture"
    let actions: El<GalleryState> = row()
        .wFull()
        .p(16.0)
        .gap(8.0)
        .justifyEnd()
        .child(
            Button<GalleryState>(toggleLabel)
                .variant(.ghost)
                .onPress { $0.flip("dialog-close-enabled") }
                .build(k)
                .key("toggle-close")
        )
        .child(
            Button<GalleryState>("Fermer")
                .disabled(saving)
                .onPress { $0.open = nil }
                .build(k)
                .key("confirm")
        )
    Dialog<GalleryState>("dialog-close-disabled", "Enregistrer les modifications")
        .description(saving ? "Patientez pendant l'enregistrement." : "Enregistrement terminé.")
        .width(400.0)
        .fit()
        .open(s.isOpen("dialog-close-disabled"))
        .closeLabel("Fermer")
        .closeDisabled(saving)
        .onClose { $0.open = nil }
        .child(actions)
        .build(kit: k, layer: &overlays)
    return Button<GalleryState>("Ouvrir le dialogue")
        .onPress { $0.toggleOpen("dialog-close-disabled") }
        .build(k)
        .key("opener")
}

func motionFocusModal(_ s: GalleryState, _ k: Kit, _ overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    if s.isOpen("motion-dialog") {
        let body: El<GalleryState> = col().gap(16)
            .child(
                row().gap(16).itemsCenter()
                    .child(k.spinner(key: "spinner"))
                    .child(k.loader(key: "loader"))
            )
            .child(
                k.button(key: "done", "Done", variant: .primary) { st, _ in
                    st.open = nil
                }
            )
        overlays.append(
            k.dialog(
                key: "motion-dialog",
                title: "Loading",
                onDismiss: { $0.open = nil },
                body: body
            )
        )
    }
    return col().gap(16)
        .child(k.button(key: "opener", "Open dialog", variant: .neutral) { st, _ in st.toggleOpen("motion-dialog") })
        .child(
            Switch<GalleryState>(checked: s.is("switch"))
                .label("Sync")
                .onToggle { $0.flip("switch") }
                .build(k, key: "switch")
        )
        .child(
            Checkbox<GalleryState>(checked: s.is("check"))
                .label("Remember")
                .onToggle { $0.flip("check") }
                .build(k, key: "check")
        )
        .child(
            SegmentedControl<GalleryState>(labels: ["First", "Second"], selected: s.is("second") ? 1 : 0)
                .onPick { state, index, _ in
                    if state.is("second") != (index == 1) { state.flip("second") }
                }
                .build(k, key: "focus-seg").traceByPosition()
        )
}

func motionStaggerList(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let labels = ["Inbox", "Drafts", "Sent", "Archive", "Trash"]
    var listCol: El<GalleryState> = col().key("rows").gap(4)
    if s.is("rows") {
        let stagger = Stagger(gap: 0.05)
        for (index, label) in labels.enumerated() {
            let r: El<GalleryState> = row()
                .key(label)
                .w(240)
                .h(36)
                .px(12)
                .itemsCenter()
                .bg(k.c.surfaceBase)
                .rounded(k.radius.md)
                .transition(Transition.offset(y: 12).combined(with: .opacity))
                .enterDelay(stagger, index: index, count: labels.count)
                .child(text(label).font(k.ty.ui).color(k.c.textBase))
            listCol = listCol.child(r)
        }
    }
    return col().gap(8)
        .child(k.button(key: "opener", "Show rows", variant: .neutral) { st, _ in st.flip("rows") })
        .child(listCol)
}

func popupListComposer(_ s: GalleryState, _ k: Kit, _ overlays: inout [El<GalleryState>]) -> El<GalleryState> {
    let commands: [(String, String, String, SVGIcon, String, Bool)] = [
        ("review", "/review", "Review branch changes", KitIcons.sparkle, "⏎", false),
        ("compact", "/compact", "Summarize the conversation", KitIcons.fileText, "⌘K", false),
        ("search", "/search", "Search workspace files", k.glyph.search, "⌘P", false),
        ("share", "/share", "Create a read-only link", k.glyph.lock, "", true),
    ]
    let query = s.edits[7].text.drop(while: { $0 == "/" }).lowercased()
    var items: [PopupItem<GalleryState>] = []
    for (id, label, detail, glyph, hint, disabled) in commands {
        guard query.isEmpty || label.lowercased().contains(query) || detail.lowercased().contains(query) else { continue }
        var item = PopupItem<GalleryState>(id, label).description(detail)
            .leading(icon(glyph, size: 14).color(k.c.iconMuted)).disabled(disabled)
        if !hint.isEmpty { item = item.trailing(text(hint).font(k.ty.smallMedium).color(k.c.textFaint)) }
        items.append(item)
    }
    let active = max(0, min(Int(s.picked("popup-list", "0")) ?? 0, items.count - 1))
    PopupList<GalleryState>("popup-list", anchor: "composer")
        .open(s.isOpen("popup-list")).width(320).items(items).active(items.isEmpty ? nil : active)
        .onActive { state, index in state.pick["popup-list"] = String(index) }
        .onChoose { state, id, _ in
            state.edits[7] = TextEdit("/\(id) ")
            state.edits[7].focused = true
            state.open = nil
        }
        .build(kit: k, layer: &overlays)
    return TextInput<GalleryState>(key: "composer", \.edits[7])
        .width(320).label("Command").placeholder("Type / for commands or @ to mention…")
        .animateEditLayout()
        .onChange { state, _, _ in
            state.open = "popup-list"
            state.pick["popup-list"] = "0"
        }
        .build(k, state: s).key("composer")
}

func textSelectableHelp(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let copyBtn: El<GalleryState> = k.iconButton(
        key: "copy",
        svg: OpenCodeIcons.copy,
        label: "Copy command",
        size: .sm,
        variant: .ghost
    ) { _, tx in
        tx.copyText(serveCommand)
    }
    .help("Copy command")
    .onHover { st, inside, _ in
        st.hoverCopy = inside
    }

    let copyWithTip: El<GalleryState> = k.tooltip(
        key: "copy-tip",
        text: "Copy command",
        placement: .top,
        isVisible: s.hoverCopy,
        trigger: copyBtn
    )

    let cmdRow: El<GalleryState> = row()
        .key("command-row")
        .wFull()
        .h(36)
        .pl(12)
        .pr(4)
        .gap(8)
        .itemsCenter()
        .bg(k.c.surfaceBase)
        .rounded(k.radius.md)
        .border(1, k.c.borderBase)
        .child(
            text(serveCommand)
                .key("command")
                .font(k.ty.mono)
                .color(k.c.textBase)
                .selectable(true)
                .selectionStyle(SelectionStyle(highlight: k.selection()))
                .grow(1)
                .minW(0)
        )
        .child(copyWithTip)

    return col().w(480).gap(8)
        .child(galleryCaption(k, "Run the server from a terminal"))
        .child(cmdRow)
        .child(
            row().w(280).child(
                k.textInputField(key: "field", \.edits[7], placeholder: "Selected like a field")
            )
        )
}

func textTruncateMiddle(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    func pathRow(_ w: Float, _ cut: (El<GalleryState>) -> El<GalleryState>, _ how: String) -> El<GalleryState> {
        col().w(w)
            .child(cut(text(longPathText).font(k.ty.ui).color(c.textBase)).selectable(true).selectionStyle(SelectionStyle(highlight: k.selection())))
            .child(text("\(how), \(Int(w)) pt").font(k.ty.small).color(c.textWeak))
    }
    return col().gap(12)
        .child(pathRow(360, { $0.truncateMiddle() }, "Middle"))
        .child(pathRow(240, { $0.truncateMiddle() }, "Middle"))
        .child(pathRow(160, { $0.truncateMiddle() }, "Middle"))
        .child(pathRow(240, { $0.ellipsis() }, "End"))
        .child(pathRow(240, { $0.truncateHead() }, "Head"))
}

func textMaxLinesElide(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    func card(_ title: String, _ label: String, w: Float, _ build: (El<GalleryState>) -> El<GalleryState>) -> El<GalleryState> {
        col()
            .w(w)
            .p(10.0)
            .gap(6.0)
            .rounded(k.radius.md)
            .bg(c.surfaceBase)
            .border(1.0, c.borderWeak)
            .child(text(title).font(k.ty.small).color(c.textWeak))
            .child(
                build(text(label).font(k.ty.ui).color(c.textBase))
                    .selectable(true)
                    .selectionStyle(SelectionStyle(highlight: k.selection()))
            )
    }
    return row()
        .gap(12.0)
        .flexWrap(true)
        .child(card("2 lines · elide_middle", longFilenameText, w: 160.0) { $0.maxLines(2).elideMiddle() })
        .child(card("2 lines · elide_head", longPathText, w: 180.0) { $0.wrapAnywhere(true).maxLines(2).elideHead() })
        .child(card("2 lines · default (end)", longFilenameText, w: 160.0) { $0.maxLines(2) })
}

func textNowrapInput(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let border = s.is("nowrap-focused") ? c.borderStrong : c.borderWeak
    return col()
        .gap(6.0)
        .child(galleryCaption(k, "Unwrapped multi-line text_input (.nowrap() inside .scroll_xy())"))
        .child(
            col()
                .key("nowrap-viewport")
                .w(340.0)
                .h(140.0)
                .rounded(k.radius.md)
                .bg(c.surfaceBase)
                .border(1.0, border)
                .scrollXY()
                .child(
                    textInput(
                        key: "nowrap-code",
                        \.nowrapCode,
                        spec: InputSpec(caret: c.textBase, selection: k.selection())
                    )
                    .font(k.ty.mono)
                    .label("Code editor")
                    .nowrap()
                    .p(10.0)
                    .color(c.textBase)
                    .onFocusChange { state, focused, _ in
                        if focused { state.on.insert("nowrap-focused") } else { state.on.remove("nowrap-focused") }
                    }
                    .onSubmit { state, _, _ in
                        state.nowrapCode.insert("\n")
                    }
                )
                .scrollBarStyled(KitScrollBarStyle.fromKit(k))
        )
}

func textAlignYInput(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let c = k.c
    let st = TextStyle(size: 14.0, weight: 400.0, lineHeight: 20.0)
    func field(
        key: String,
        label: String,
        kp: WritableKeyPath<GalleryState, TextEdit>,
        placeholder: String,
        align: Rune.Align
    ) -> El<GalleryState> {
        let focusKey = "focus-\(key)"
        let border = s.is(focusKey) ? c.borderStrong : c.borderWeak
        return col()
            .gap(4.0)
            .child(galleryCaption(k, label))
            .child(
                textInput(
                    key: key,
                    kp,
                    spec: InputSpec(
                        placeholder: placeholder,
                        placeholderColor: c.textFaint,
                        caret: c.textBase,
                        selection: k.selection()
                    )
                )
                .font(st)
                .singleLine(true)
                .label(label)
                .w(340.0)
                .h(48.0)
                .px(12.0)
                .onFocusChange { state, focused, _ in
                    if focused { state.on.insert(focusKey) } else { state.on.remove(focusKey) }
                }
                .alignY(align)
                .rounded(k.radius.md)
                .bg(c.surfaceBase)
                .border(1.0, border)
                .color(c.textBase)
            )
    }
    return col()
        .gap(12.0)
        .child(field(key: "align-y-center", label: "48 pt single_line · align_y(Align::Center) (text + caret)", kp: \GalleryState.alignYEdits[0], placeholder: "Type here…", align: .center))
        .child(field(key: "align-y-placeholder", label: "48 pt single_line · align_y(Align::Center) (placeholder)", kp: \GalleryState.alignYEdits[1], placeholder: "Search notes…", align: .center))
        .child(field(key: "align-y-end", label: "48 pt single_line · align_y(Align::End)", kp: \GalleryState.alignYEdits[2], placeholder: "Bottom-aligned…", align: .end))
        .child(field(key: "align-y-start", label: "48 pt single_line · default (Align::Start)", kp: \GalleryState.alignYEdits[3], placeholder: "Top-aligned…", align: .start))
}

func scrollBarBasic(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    scrollFeed(k, rows: 24, tail: nil)
}

func scrollBarGrow(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    col().gap(8)
        .child(k.button(key: "more", "Change rows", variant: .neutral) { st, _ in st.flip("more") })
        .child(scrollFeed(k, rows: 12, tail: s.is("more") ? 600 : 0))
}

func scrollBarStyled(_: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let style = KitScrollBarStyle.native(thumb: k.c.borderBase, thumbHover: k.c.borderStrong)
        .inside()
        .alwaysVisible()
        .trackInset(8.0)
        .minThumb(40.0)
        .track(k.c.layer02)
        .trackHover(k.c.surfaceHover)
    return scrollFeedWith(k, rows: 24, tail: nil, style: style)
}

func scrollBarXY(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let always = s.is("xy-always")
    var gridCol: El<GalleryState> = col().w(760.0).p(8.0).gap(4.0)
    for r in 0..<24 {
        var rEl: El<GalleryState> = row()
            .key("xy-row-\(r)")
            .wFull()
            .h(30.0)
            .px(10.0)
            .gap(16.0)
            .itemsCenter()
            .rounded(k.radius.sm)
            .bg(r % 2 == 0 ? k.c.layer02 : k.c.layer01)
        for c in 0..<6 {
            rEl = rEl.child(
                text(String(format: "r%02d · col %d · payload_%d_%d", r + 1, c + 1, r, c))
                    .key("cell-\(r)-\(c)")
                    .font(k.ty.mono)
                    .color(c == 0 ? k.c.textBase : k.c.textMuted)
                    .singleLine(true)
            )
        }
        gridCol = gridCol.child(rEl)
    }
    let baseViewport: El<GalleryState> = col()
        .key("xy-feed")
        .wFull()
        .grow(1.0)
        .minH(0.0)
        .scrollXY()
        .child(gridCol)
    let viewport: El<GalleryState>
    if always {
        let style = KitScrollBarStyle.fromKit(k).alwaysVisible()
        viewport = baseViewport.scrollBarsXYStyled(vertical: style, horizontal: style.horizontal())
    } else {
        viewport = baseViewport.scrollBarsXY(k)
    }
    return col()
        .key("xy-story")
        .gap(10.0)
        .child(
            Switch<GalleryState>(checked: always)
                .label("Always visible")
                .onToggle { $0.flip("xy-always") }
                .build(k)
                .key("xy-always-toggle")
        )
        .child(
            col()
                .key("xy-panel")
                .w(420.0)
                .h(260.0)
                .rounded(k.radius.md)
                .bg(k.c.layer01)
                .border(1.0, k.c.borderWeak)
                .clipSoft(k.radius.md)
                .child(viewport)
        )
}

func scrollFeed(_ k: Kit, rows: Int, tail: Float?) -> El<GalleryState> {
    scrollFeedWith(k, rows: rows, tail: tail, style: KitScrollBarStyle.fromKit(k))
}

func scrollFeedWith(_ k: Kit, rows: Int, tail: Float?, style: KitScrollBarStyle) -> El<GalleryState> {
    var feedCol: El<GalleryState> = col()
        .key("feed")
        .wFull()
        .grow(1)
        .minH(0)
        .p(8)
        .gap(4)
        .scroll()

    for i in 0..<rows {
        let itemRow: El<GalleryState> = row()
            .key("item-\(i)")
            .wFull()
            .h(32)
            .px(10)
            .itemsCenter()
            .justifyBetween()
            .rounded(k.radius.sm)
            .child(text(String(format: "Build step %02d", i + 1)).font(k.ty.uiCompact).color(k.c.textBase))
            .child(text("\(12 + i * 7) ms").font(k.ty.small).color(k.c.textMuted))
        feedCol = feedCol.child(itemRow)
    }
    if let tail {
        feedCol = feedCol.child(el().key("tail").wFull().h(tail))
    }

    return col()
        .key("panel")
        .w(360)
        .h(260)
        .rounded(k.radius.md)
        .bg(k.c.layer01)
        .border(1, k.c.borderBase)
        .clipSoft(k.radius.md)
        .child(feedCol.scrollBarStyled(style))
}
