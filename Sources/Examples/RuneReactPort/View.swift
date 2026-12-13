// examples/react-port/src/lib.rs
import Foundation
import Rune

private typealias Node = El<InboxState>
private typealias Font = Tok.Typography

private func reloadIcon(_ ink: Color) -> Node {
    let shape = Shape().viewBox(16, 16)
        .strokeSvg("M13 8a5 5 0 1 1-1.46-3.54M13 3v2.5h-2.5", width: 1.5, cap: .round, color: ink)
    return canvas(shape).size(16, 16)
}

private struct RowInputs: Equatable {
    let id: UInt64
    let title, sender: String
    let unread, selected, dark: Bool
}

private func inboxRow(_ item: InboxItem, selected: Bool, dark: Bool) -> Node {
    let id = item.id
    let inputs = RowInputs(id: id, title: item.title, sender: item.sender,
                           unread: item.unread, selected: selected, dark: dark)
    return memo("item-\(id)", deps: inputs) {
        let t = Tok.theme(dark: dark), accent = Tok.accent(0, dark: dark)
        let dot: Node = el().size(7, 7)
        let labels: Node = col().grow().shrink(1).gap(2)
            .child(text(item.title).font(item.unread ? Font.title : Font.body).color(t.text).truncate())
            .child(text(item.sender).font(Font.label).color(t.textSecondary).truncate())
        return row().traceKey("row-\(id)").role(.option).focusable().focusSelected(selected)
            .focusFill(accent.alpha(0.12)).cursor(.pointer).wFull().px(10).py(9).gap(8).centerY()
            .rounded(Tok.Radius.sm).bg(selected ? accent.alpha(0.18) : .transparent)
            .border(1, selected ? accent.alpha(0.55) : .transparent).hoverFill(t.hover).pressFill(t.press)
            .onPress { state, tx in state.select(id, &tx) }
            .child(item.unread ? dot.rounded(3.5).bg(accent) : dot)
            .child(labels)
    }
}

private func action(_ key: String, _ label: String, _ primary: Bool, _ t: ThemeTokens, _ dark: Bool) -> Node {
    let accent = Tok.accent(0, dark: dark)
    return el().key(key).role(.button).label(label).focusable().focusOnPress().pressOnReturn()
        .cursor(.pointer).h(32).px(12).center().rounded(Tok.Radius.sm)
        .bg(primary ? accent : t.controlOff)
        .hoverFill(primary ? accent.brightness(1.08) : t.hover)
        .pressFill(primary ? accent.brightness(0.92) : t.press)
        .child(text(label).font(Font.label).color(primary ? .white : t.text))
}

private func sidebar(_ s: InboxState, _ t: ThemeTokens, _ dark: Bool) -> Node {
    let accent = Tok.accent(0, dark: dark)
    let visible = s.visibleItems
    let selected = s.selectedItem?.id
    let reload: Node = el().key("reload").role(.button).label("Reload inbox").help("Reload inbox")
        .focusable().pressOnReturn().cursor(.pointer).size(32, 32).center().rounded(Tok.Radius.sm)
        .bg(t.controlOff).hoverFill(t.hover).pressFill(t.press)
        .onPress { state, tx in tx.instant(); state.beginLoad() }
        .child(reloadIcon(t.text))
    let add = action("new-item", "New item", true, t, dark).onPress { $0.openModal() }
    let header: Node = row().wFull().centerY().justifyBetween().gap(8)
        .child(text("Inbox").role(.heading).level(1).font(Font.title).color(t.text))
        .child(row().gap(6).child(reload).child(add))
    let field = textInput(key: "filter", \InboxState.filter).font(Font.body).caretStyle(.default)
        .label("Filter items").placeholder("Filter items...", color: t.textSecondary)
        .color(t.text).grow().shrink(1).h(34).px(10).rounded(Tok.Radius.sm)
        .bg(t.card).border(1, t.cardBorder).focusBorder(accent)
    var filter: Node = row().wFull().gap(6).centerY().child(field)
    if !s.filter.text.isEmpty {
        filter = filter.child(action("clear-filter", "Clear", false, t, dark).onPress { $0.filter.replaceText("") })
    }
    let body: Node
    switch s.load {
    case .loading:
        body = col().key("loading").role(.status).wFull().grow().center()
            .child(text("Loading inbox...").font(Font.body).color(t.textSecondary))
    case .error(let message):
        body = col().key("load-error").role(.alert).wFull().grow().center().gap(12).p(12)
            .child(text(message).font(Font.body).color(t.text).wrap(.wrap))
            .child(action("retry-load", "Retry", true, t, dark).onPress { $0.beginLoad() })
    case .ready where visible.isEmpty:
        body = col().key("empty").wFull().grow().center()
            .child(text("No matching items.").font(Font.body).color(t.textSecondary))
    case .ready:
        var list: Node = col().key("inbox-list").role(.listbox).label("Inbox items")
            .focusGroup().focusFollows().wFull().gap(4).onKey { state, event, tx in
                guard (event.key == .delete || event.key == .backspace) && !event.mods.cmd else { return false }
                state.deleteSelected(&tx)
                return true
            }
        for item in visible { list = list.child(inboxRow(item, selected: selected == item.id, dark: dark)) }
        body = col().key("list-viewport").wFull().grow().minH(0).scroll(stickBottom: false).child(list)
    }
    return col().key("sidebar").role(.region).label("Inbox list").w(320).hFull().minH(0).p(16).gap(12)
        .bg(t.bg).child(header).child(filter).child(body)
}

private func detailPane(_ s: InboxState, _ t: ThemeTokens, _ dark: Bool) -> Node {
    let content: Node
    if let item = s.selectedItem {
        let id = item.id
        let toggle = action("toggle-unread", item.unread ? "Mark read" : "Mark unread", false, t, dark)
            .onPress { $0.toggleUnread(id) }
        let remove = action("delete-item", "Delete", false, t, dark)
            .onPress { state, tx in state.deleteSelected(&tx) }
        let title: Node = text(item.title).key("detail-title").role(.heading).level(2)
            .font(Font.title).color(t.text).shrink(1).wrap(.wrap)
        content = col().key("detail-card").wFull().maxW(540).gap(12).p(20).rounded(Tok.Radius.lg)
            .bg(t.card).border(1, t.cardBorder)
            .child(row().wFull().centerY().justifyBetween().gap(12)
                .child(title).child(row().gap(6).child(toggle).child(remove)))
            .child(text("From \(item.sender)").font(Font.label).color(t.textSecondary))
            .child(hairline(t.separator).wFull())
            .child(text(item.body).font(Font.body).color(t.text).wFull().wrap(.wrap))
    } else {
        content = col().key("detail-empty").sizeFull().center()
            .child(text("Select an item to read it.").font(Font.body).color(t.textSecondary))
    }
    return col().key("detail").role(.main).label("Item details").grow().shrink(1)
        .hFull().minH(0).p(24).bg(t.bg).child(content)
}

private func newItemModal(_ s: InboxState, _ t: ThemeTokens, _ dark: Bool) -> Node {
    let accent = Tok.accent(0, dark: dark), danger = Color(r: 0.9, g: 0.28, b: 0.26, a: 1)
    let invalid = s.formError != nil
    var title = textInput(key: "draft-title", \InboxState.draftTitle).font(Font.body).caretStyle(.default)
        .label("Title").placeholder("Item title", color: t.textSecondary).color(t.text)
        .required().invalid(invalid).autofocus().wFull().h(36).px(10).rounded(Tok.Radius.sm)
        .bg(t.bg).border(1, invalid ? danger : t.cardBorder).focusBorder(invalid ? danger : accent)
        .onInputChange { state, _ in
            if state.formError != nil && !state.draftTitle.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                state.formError = nil
            }
        }
        .onSubmit { state, _, tx in state.submitModal(&tx) }
    if invalid { title = title.describedBy("draft-title-error") }
    let body = textInput(key: "draft-body", \InboxState.draftBody).font(Font.body).caretStyle(.default)
        .label("Notes").placeholder("Notes (optional)", color: t.textSecondary).color(t.text)
        .wFull().h(36).px(10).rounded(Tok.Radius.sm).bg(t.bg)
        .border(1, t.cardBorder).focusBorder(accent)
        .onSubmit { state, _, tx in state.submitModal(&tx) }
    var dialog: Node = col().key("new-item-dialog").role(.dialog).labelledBy("modal-title")
        .w(420).p(20).gap(12).rounded(Tok.Radius.lg).bg(t.card).border(1, t.cardBorder)
        .shadow(y: 12, blur: 28, color: t.shadow)
        .modalTx(clickOutside: true) { state, tx in state.closeModal(&tx) }
        .onEscape { state, tx in state.closeModal(&tx) }.focusReturn("new-item")
        .child(text("New item").key("modal-title").role(.heading).level(2).font(Font.title).color(t.text))
        .child(title)
    if let error = s.formError {
        dialog = dialog.child(text(error).key("draft-title-error").role(.alert).font(Font.label).color(danger))
    }
    let cancel = action("modal-cancel", "Cancel", false, t, dark).onPress { state, tx in state.closeModal(&tx) }
    let create = action("modal-submit", "Create", true, t, dark).defaultButton()
        .onPress { state, tx in state.submitModal(&tx) }
    dialog = dialog.child(body).child(row().wFull().gap(8).justifyEnd().child(spacer()).child(cancel).child(create))
    return el().key("modal-backdrop").pin(top: 0, right: 0, bottom: 0, left: 0)
        .center().bg(Color(r: 0, g: 0, b: 0, a: 0.48)).child(dialog)
}

public func inboxView(_ state: InboxState, _ cx: inout Cx<InboxState>) -> El<InboxState> {
    let dark = cx.systemDark, t = Tok.theme(dark: dark)
    let shell: Node = row().key("shell").sizeFull().minH(0)
        .child(sidebar(state, t, dark))
        .child(el().w(1).hFull().bg(t.separator))
        .child(detailPane(state, t, dark))
    var root: Node = el().key("root").sizeFull().bg(t.bg).child(shell)
    if state.modalOpen { root = root.child(newItemModal(state, t, dark)) }
    return root
}
