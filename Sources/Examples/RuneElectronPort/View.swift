import Rune

private typealias Node = El<Workspace>
private typealias Font = Tok.Typography
private typealias Space = Tok.Space

private func button(_ key: String, _ label: String, _ t: ThemeTokens, fill: Color? = nil,
                    _ handler: @escaping (inout Workspace, inout Tx) -> Void) -> Node {
    row().key(key).role(.button).label(label).focusable().h(28).px(Space.md).center()
        .rounded(Tok.Radius.sm).bg(fill ?? t.controlOff).hoverFill(t.hover).pressFill(t.press)
        .onPress(handler)
        .child(text(label).font(Font.label).color(fill == nil ? t.text : .white).a11yHidden())
}

private func toolbar(_ s: Workspace, _ slot: WindowSlot, _ t: ThemeTokens, _ accent: Color) -> Node {
    let unsaved = s.unsavedCount
    let badgeText = unsaved == 0 ? "Badge: 0" : "Badge: \(unsaved) unsaved"
    let badge: Node = row().key("taskbar-badge").role(.status).label("Taskbar badge: \(unsaved) unsaved")
        .h(24).px(Space.sm).center().rounded(Tok.Radius.sm)
        .bg(unsaved > 0 ? accent.alpha(0.22) : t.controlTrack)
        .child(text(badgeText).font(Font.label).color(unsaved > 0 ? accent : t.textSecondary).a11yHidden())
    let quiet: Node = row().key("quiet-badge").h(24).px(Space.sm).center()
        .rounded(Tok.Radius.sm).bg(t.controlTrack)
        .child(text(s.quietMode ? "Quiet" : "Alerts on").font(Font.label).color(t.textSecondary))
    let other = slot == .main ? "Secondary Window" : "Main Window"
    let controls: Node = row().key("toolbar").wFull().h(46).px(Space.md).gap(Space.sm).centerY().bg(t.card)
        .child(text(slot.label).key("window-label").font(Font.title).color(t.text))
        .child(badge).child(quiet).child(spacer())
    return controls
        .child(button("btn-new", "New", t) { state, tx in state.newDoc(slot, &tx) })
        .child(button("btn-open", "Open", t) { _, tx in openFilesDialog(&tx) })
        .child(button("btn-save", "Save", t, fill: s.activeDoc(slot).dirty ? accent : nil) { state, tx in
            state.saveActive(slot, &tx)
        })
        .child(button("btn-save-as", "Save As", t) { state, tx in saveFileDialog(state, &tx) })
        .child(button("btn-notify", "Notify", t) { state, _ in triggerBackgroundNotification(&state, slot) })
        .child(button("btn-other-window", other, t) { state, tx in state.focusSlot(slot.other, &tx) })
        .child(button("btn-close", "Close", t, requestCloseFromUI))
}

private func sidebar(_ s: Workspace, _ slot: WindowSlot, _ t: ThemeTokens, _ accent: Color) -> Node {
    var rows: Node = col().key("doc-rows").wFull().gap(Space.xs)
    let canDelete = s.docs.count > 1
    for (index, item) in s.docs.enumerated() {
        let selected = index == s.activeIndex(slot)
        let location: String = switch (index == s.mainDoc, index == s.secondaryDoc) {
        case (true, true): "Main + Secondary"
        case (true, false): "Main"
        case (false, true): "Secondary"
        default: ""
        }
        let title = item.title + (item.dirty ? " •" : "")
        var entry: Node = col().key("doc-row-\(index)").role(.listItem).label(title).focusable()
            .wFull().px(Space.sm).py(Space.sm).gap(2).rounded(Tok.Radius.sm)
            .bg(selected ? accent.alpha(0.85) : .transparent)
            .hoverFill(selected ? .transparent : t.hover)
            .onPress { state, tx in state.selectDoc(slot, index, &tx) }
            .onSecondaryPressLocal { _, press, tx in
                openRowContextMenu(index, slot: slot, press: press, doc: item, canDelete: canDelete, tx: &tx)
            }
            .child(text(title).font(Font.body).color(selected ? .white : t.text))
        if !location.isEmpty {
            entry = entry.child(text(location).font(Font.label).color(selected ? Color.white.alpha(0.8) : t.textSecondary))
        }
        rows = rows.child(entry)
    }
    return col().key("doc-list").w(210).hFull().p(Space.sm).gap(Space.sm).bg(t.card)
        .child(text("DOCUMENTS").font(Font.section).color(t.textSecondary).px(Space.sm))
        .child(col().wFull().grow().scroll().child(rows))
        .child(text("Right-click a row for context menu").font(Font.label).color(t.textSecondary).px(Space.sm))
}

private func editorPane(_ s: Workspace, _ slot: WindowSlot, _ t: ThemeTokens, _ accent: Color) -> Node {
    let index = s.activeIndex(slot)
    let doc = s.docs[index]
    let link = "\(electronScheme)://open/\(doc.id)"
    let chip: Node = row().key("deep-link-chip").role(.button).label("Copy \(link)").focusable()
        .h(24).px(Space.sm).center().rounded(Tok.Radius.sm).bg(t.controlTrack).hoverFill(t.hover)
        .onPress { state, tx in
            tx.copyText(link)
            state.status = "Copied \(link)"
        }
        .child(text(link).font(Font.monoCaption).color(t.textSecondary).a11yHidden())
    let toggle = button("toggle-dirty", doc.dirty ? "Unsaved (Mark Saved)" : "Mark Unsaved", t,
                        fill: doc.dirty ? accent : nil) { state, tx in state.toggleDirty(index, slot, &tx) }
    let access: EditAccessor<Workspace> = editAccess(
        get: { $0.activeDoc(slot).body },
        set: { state, edit in
            let i = state.activeIndex(slot)
            state.docs[i].body = edit
        }
    )
    let editor = textInput(key: "doc-editor", access).font(Font.body).caretStyle(.default).lineHeight(20)
        .label("Document body").placeholder("Type here to mark the document edited…", color: t.textSecondary)
        .color(t.text).wFull().grow().p(Space.md).rounded(Tok.Radius.md).bg(t.card).border(1, t.cardBorder)
        .onInputChange { state, tx in state.markCurrentEdited(slot, &tx) }
    let title: Node = text(doc.title).key("doc-title").font(Font.title).lineHeight(22).color(t.text)
    return col().key("editor-pane").grow().hFull().p(Space.md).gap(Space.sm).bg(t.bg)
        .child(row().wFull().gap(Space.sm).centerY().child(title).child(chip).child(spacer()).child(toggle))
        .child(editor)
}

private func footer(_ s: Workspace, _ slot: WindowSlot, _ t: ThemeTokens) -> Node {
    let note: String
    if let path = s.activeDoc(slot).path {
        note = "File: \(path.path)"
    } else if let link = s.lastDeepLink {
        note = "Last link: \(link)"
    } else if let p = s.placements[slot] {
        note = "Saved placement: \(p.contentSize.0)×\(p.contentSize.1) @ (\(p.position.0), \(p.position.1))"
    } else {
        note = "Placement: default (move or resize to persist)"
    }
    return row().key("status-bar").wFull().h(30).px(Space.md).gap(Space.md).centerY().bg(t.card)
        .child(text(s.status).key("status-text").font(Font.label).color(t.textSecondary))
        .child(spacer())
        .child(text(note).font(Font.label).color(t.textSecondary))
}

private func prompt(_ s: Workspace, _ slot: WindowSlot, _ t: ThemeTokens, _ accent: Color) -> Node {
    let quitting = s.prompt == .quit
    let body = quitting ? "\(s.unsavedCount) unsaved document(s). Save before quitting?"
        : "\"\(s.activeDoc(slot).title)\" has unsaved changes. Save before closing?"
    let cancel = button("prompt-cancel", "Cancel", t) { state, _ in state.prompt = .none }
    let discard = button("prompt-discard", quitting ? "Discard & Quit" : "Discard & Close", t) { state, tx in
        if quitting {
            state.saveAll(&tx, discard: true)
            tx.quit()
        } else {
            let index = state.activeIndex(slot)
            state.docs[index].dirty = false
            state.prompt = .none
            state.syncWindowChrome(slot, &tx)
            tx.closeWindow()
        }
    }
    let save = button("prompt-save", quitting ? "Save & Quit" : "Save & Close", t, fill: accent) { state, tx in
        if quitting {
            state.saveAll(&tx)
            tx.quit()
        } else {
            state.saveActive(slot, &tx)
            state.prompt = .none
            tx.closeWindow()
        }
    }
    let dialog: Node = col().key("unsaved-dialog").role(.dialog).label("Unsaved changes")
        .modal(clickOutside: true) { $0.prompt = .none }
        .w(380).p(Space.md).gap(Space.md).rounded(Tok.Radius.lg).bg(t.card).border(1, t.cardBorder)
        .child(text("Unsaved changes").font(Font.title).color(t.text))
        .child(text(body).font(Font.body).color(t.textSecondary))
        .child(row().gap(Space.sm).child(spacer()).child(cancel).child(discard).child(save))
    return el().key("unsaved-scrim").pin(top: 0, right: 0, bottom: 0, left: 0)
        .bg(Color.black.alpha(0.45)).center().child(dialog)
}

func electronView(_ s: Workspace, _ cx: inout Cx<Workspace>) -> El<Workspace> {
    let dark = cx.systemDark
    let t = Tok.theme(dark: dark), accent = Tok.accent(0, dark: dark)
    let slot = WindowSlot(cx.windowKey)
    let horizontal: Node = el().wFull().h(1).bg(t.separator).a11yHidden()
    let split: Node = row().wFull().grow()
        .child(sidebar(s, slot, t, accent))
        .child(el().w(1).hFull().bg(t.separator).a11yHidden())
        .child(editorPane(s, slot, t, accent))
    var root: Node = col().key("workspace").sizeFull().bg(t.bg)
        .child(toolbar(s, slot, t, accent)).child(horizontal).child(split)
        .child(horizontal).child(footer(s, slot, t))
    if s.prompt == .close(slot) || (s.prompt == .quit && slot == .main) {
        root = root.child(prompt(s, slot, t, accent))
    }
    return root
}
