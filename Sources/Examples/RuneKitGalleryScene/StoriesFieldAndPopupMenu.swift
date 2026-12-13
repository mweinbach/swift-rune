import Foundation
import Rune
import RuneKit

/// Small-window submenu clamping (`rune-menu--submenu-small-window`), in-window text-field menu
/// fallback (`rune-menu--field-menu-fallback`), and general in-window pop-up menu fallback
/// (`rune-menu--popup-menu-fallback`) (`examples/kit-gallery/src/stories/{field_menu,popup_menu}.rs`).

private func mapFieldMenuEntries(
    _ entries: [PopupMenuEntry],
    live: Bool,
    openSub: String?
) -> [MenuBarEntry<GalleryState>] {
    entries.map { entry in
        switch entry {
        case .separator:
            return .separator
        case .item(let item):
            let id = item.id
            var rowItem = MenuItem<GalleryState>(item.title)
                .key("fm-\(id)")
                .disabled(!item.enabled)
            if item.checked {
                rowItem = rowItem.checked(true)
            }
            if let shortcut = item.keyEquivalent {
                rowItem = rowItem.shortcut(shortcut)
            }
            rowItem = rowItem.onSelectTx { state, tx in
                state.fieldMenu = nil
                state.on.remove("fm-preview")
                state.pick.removeValue(forKey: "fm-sub")
                state.fieldMenuLast = id
                if live {
                    tx.resolveFieldMenu(id)
                }
            }
            return .item(rowItem)
        case .submenu(let title, let menu, let enabled):
            let isOpen = openSub == title
            let subEntries = mapFieldMenuEntries(menu.entries, live: live, openSub: nil)
            let item = MenuItem<GalleryState>(title)
                .disabled(!enabled)
                .submenu(subEntries, open: isOpen)
                .onSelect { state in
                    if state.pick["fm-sub"] == title {
                        state.pick.removeValue(forKey: "fm-sub")
                    } else {
                        state.pick["fm-sub"] = title
                    }
                }
            return .item(item)
        }
    }
}

public func mountLiveFieldMenu(_ s: GalleryState, _ k: Kit, layer: inout [El<GalleryState>]) {
    guard let req = s.fieldMenu else { return }
    let openSub = s.pick["fm-sub"]
    var menu = Menu<GalleryState>("field-menu-fallback")
        .label("Text field menu")
        .at(req.point.window.x, req.point.window.y)
        .open(true)
        .onClose { state in
            state.fieldMenu = nil
            state.pick.removeValue(forKey: "fm-sub")
        }
    for entry in mapFieldMenuEntries(req.menu.entries, live: true, openSub: openSub) {
        switch entry {
        case .item(let i): menu = menu.item(i)
        case .separator: menu = menu.separator()
        case .label(let l): menu = menu.groupLabel(l)
        case .custom(let row): menu = menu.custom(row)
        }
    }
    _ = menu.build(kit: k, layer: &layer)
}

public func menuSubmenuSmallWindow(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let short = s.is("submenu-short")
    let count = short ? 8 : 20
    let sub: [MenuBarEntry<GalleryState>] = (0..<count).map { i in
        let name = "App \(i) — Editor"
        return .item(
            MenuItem<GalleryState>(name).onSelect { state in
                state.pick["small-sub-pick"] = name
            }
        )
    }
    let point: PointerPress? = s.menuAt ?? (
        s.story == "rune-menu--submenu-small-window"
            ? PointerPress(window: Vec2(130.0, 60.0), local: Vec2(130.0, 60.0), elementSize: Vec2(360.0, 220.0))
            : nil
    )
    let trigger = contextMenu("small-ctx", trigger: el().size(360.0, 220.0), at: point)
        .label("File actions")
        .item(MenuItem<GalleryState>("Open"))
        .item(MenuItem<GalleryState>("Open With").submenu(sub, open: true))
        .item(MenuItem<GalleryState>("Copy"))
        .build(kit: k, layer: &layer)
    let picked = s.picked("small-sub-pick", "None")
    return col()
        .gap(10.0)
        .child(
            row()
                .gap(8.0)
                .itemsCenter()
                .child(
                    Button<GalleryState>(short ? "Show 20 rows" : "Show 8 rows")
                        .variant(.outline)
                        .onPress { $0.flip("submenu-short") }
                        .build(k)
                )
                .child(text("Picked: \(picked)").font(k.ty.small).color(k.c.textMuted))
        )
        .child(trigger)
}

public func menuFieldMenuFallback(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let native = popupMenuSupported()
    let last = s.fieldMenuLast ?? "None"
    let status = "popup_menu_supported() = \(native) · last action: \(last)"
    let field = TextInput<GalleryState>(key: "fallback-field", \.fieldMenuEdit)
        .label("Editable text field")
        .placeholder("Right-click or press Shift+F10")
        .build(k)
    let previewOpen = s.is("fm-preview") && s.fieldMenu == nil
    let previewBtn = Button<GalleryState>(previewOpen ? "Hide fallback preview" : "Preview fallback menu")
        .variant(.outline)
        .onPress { $0.flip("fm-preview") }
        .build(k)
    let preview: El<GalleryState>
    if previewOpen {
        let sample = PopupMenu(entries: [
            .item(PopupMenuItem(id: "cut", title: "Cut")),
            .item(PopupMenuItem(id: "copy", title: "Copy")),
            .item(PopupMenuItem(id: "paste", title: "Paste")),
            .item(PopupMenuItem(id: "select-all", title: "Select All")),
            .separator,
            .item(PopupMenuItem(id: "spellcheck", title: "Spellcheck", checked: true)),
        ])
        var menu = Menu<GalleryState>("fm-preview-menu")
            .label("Field menu preview")
            .trigger(previewBtn)
            .open(true)
            .onClose { state in state.on.remove("fm-preview") }
        for entry in mapFieldMenuEntries(sample.entries, live: false, openSub: nil) {
            switch entry {
            case .item(let i): menu = menu.item(i)
            case .separator: menu = menu.separator()
            case .label(let l): menu = menu.groupLabel(l)
            case .custom(let row): menu = menu.custom(row)
            }
        }
        preview = menu.build(kit: k, layer: &layer)
    } else {
        preview = previewBtn
    }
    return col()
        .w(360.0)
        .gap(12.0)
        .child(field)
        .child(row().gap(8.0).itemsCenter().child(preview))
        .child(text(status).font(k.ty.small).color(k.c.textMuted))
}

// MARK: - Popup Menu Fallback (`stories/popup_menu.rs`)

private let popupThemes: [(String, String)] = [
    ("system", "System"),
    ("light", "Light"),
    ("dark", "Dark"),
]

private func samplePopupContextMenu() -> PopupMenu {
    PopupMenu(entries: [
        .item(PopupMenuItem(id: "copy", title: "Copy", keyEquivalent: "mod+c")),
        .item(PopupMenuItem(id: "paste", title: "Paste", enabled: false)),
        .item(PopupMenuItem(id: "wrap", title: "Word Wrap", checked: true)),
        .separator,
        .submenu(
            title: "Share",
            menu: PopupMenu(entries: [
                .item(PopupMenuItem(id: "mail", title: "Mail")),
                .item(PopupMenuItem(id: "messages", title: "Messages")),
            ]),
            enabled: true
        ),
    ])
}

public func mountLivePopupMenu(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) {
    guard let req = s.popupMenu else { return }
    _ = Menu<GalleryState>.fromPopupMenu("popup-menu-fallback", request: req) { state, picked, tx in
        state.popupMenu = nil
        state.popupMenuLast = picked ?? "(dismissed)"
        tx.resolvePopupMenu(picked)
    }
    .build(kit: k, layer: &layer)
}

public func menuPopupMenuFallback(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let native = popupMenuSupported()
    let last = s.popupMenuLast ?? "None"
    let theme = s.popupMenuTheme
    let picker = Button<GalleryState>(key: "pm-picker-btn", "Theme: \(theme)")
        .variant(.outline)
        .onPress { state, tx in
            let menu = PopupMenu.picker(popupThemes, selected: state.popupMenuTheme)
            tx.popupMenu(menu, at: "pm-picker-btn") { (st: inout GalleryState, picked, _) in
                if let id = picked { st.popupMenuTheme = id }
            }
        }
        .build(k)
    let ctxArea: El<GalleryState> = el()
        .key("pm-ctx-area")
        .w(360.0)
        .h(72.0)
        .p(12.0)
        .rounded(6.0)
        .bg(k.c.layer01)
        .border(1.0, k.c.borderBase)
        .onSecondaryClick { _, press, tx in
            tx.popupMenu(samplePopupContextMenu(), at: press) { (st: inout GalleryState, picked, _) in
                st.popupMenuLast = picked ?? "(dismissed)"
            }
        }
        .child(text("Right-click here for an app context menu (with Share submenu)").font(k.ty.small).color(k.c.textBase))
    let selectable: El<GalleryState> = text("Select part of this line and right-click for Rune's Copy menu.")
        .key("pm-selectable")
        .font(k.ty.small)
        .color(k.c.textBase)
        .selectable(true)
    let linkLine: El<GalleryState> = text("Right-click the Rune docs link to test link menus.")
        .key("pm-link")
        .font(k.ty.small)
        .color(k.c.textBase)
        .selectable(true)
        .link(TextLink(16..<25, id: "https://example.com/rune"))
        .onLink { state, id, _ in
            state.popupMenuLast = "link:\(id)"
        }
    let status = "popup_menu_supported() = \(native) · theme: \(theme) · last: \(last)"
    return col()
        .w(400.0)
        .gap(12.0)
        .child(row().gap(8.0).itemsCenter().child(picker))
        .child(ctxArea)
        .child(selectable)
        .child(linkLine)
        .child(text(status).font(k.ty.small).color(k.c.textMuted))
}
