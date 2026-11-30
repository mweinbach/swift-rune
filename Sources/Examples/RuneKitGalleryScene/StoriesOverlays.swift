import Foundation
import OpenCodeTheme
import Rune
import RuneKit

// MARK: - Popover, Menu, PopupList, Tooltip, HoverCard, Focus, Toast

private func triggerText(_ k: Kit, _ s: String) -> El<GalleryState> {
    galleryBodyText(k, s)
}

func popoverBasic(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        Popover<GalleryState>("popover-basic")
            .trigger(triggerText(k, "Open popover"))
            .title("Popover")
            .description("Optional description")
            .child(galleryOverlayText(k, "Popover content"))
            .open(s.isOpen("popover-basic"))
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
            .onClick { st, _ in st.toggleOpen("popover-basic") }
    )
}

func popoverControlled(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        Popover<GalleryState>("popover-controlled")
            .trigger(triggerText(k, "Toggle popover"))
            .title("Controlled")
            .description("Open state is controlled")
            .child(galleryOverlayText(k, "Controlled content"))
            .open(s.isOpen("popover-controlled"))
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
            .onClick { st, _ in st.toggleOpen("popover-controlled") }
    )
}

/// A popover card clamped inside a list pane via `El.anchoredIn` beside an adjacent drawer,
/// displaying its resolved `anchorPlacement` as the trigger moves across the pane.
func popoverBounded(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("popover-bounded")
    let atLeft = s.is("bounded-left")
    let resolved = Rune.anchorPlacement("bounded-card")
    let placementLabel: String
    if let (side, align) = resolved {
        placementLabel = "Resolved: \(side) / \(align)"
    } else {
        placementLabel = "Resolved: closed"
    }
    if open {
        let card: El<GalleryState> = PopoverAnchor.raised(
            k,
            col()
                .w(180)
                .p(12)
                .gap(4)
                .child(text("Row details").font(k.ty.uiMedium).color(k.c.textStrong))
                .child(text("Authored: Right / Start").font(k.ty.small).color(k.c.textMuted))
                .child(text(placementLabel).key("bounded-placement").font(k.ty.smallMedium).color(k.c.textBase)),
            radius: k.radius.md
        )
        .key("bounded-card")
        .anchored("bounded-trigger", side: .right, align: .start, gap: 6)
        .anchoredIn("bounded-list-pane")
        layer.append(card)
    }
    let trigger = Button<GalleryState>(key: "bounded-trigger", "Inspect row")
        .variant(.outline)
        .controlSize(.small)
        .expanded(open)
        .onPress { st in st.toggleOpen("popover-bounded") }
        .build(k)
    let triggerRow: El<GalleryState> = atLeft
        ? row().wFull().child(trigger)
        : row().wFull().justifyEnd().child(trigger)
    let listPane: El<GalleryState> = col()
        .key("bounded-list-pane")
        .w(380)
        .h(220)
        .p(12)
        .gap(12)
        .rounded(k.radius.md)
        .bg(k.c.layer01)
        .border(1, k.c.borderWeak)
        .child(
            row().wFull().itemsCenter().justifyBetween()
                .child(text("List pane (boundary)").font(k.ty.uiMedium).color(k.c.textStrong))
                .child(
                    Button<GalleryState>(key: "bounded-move", atLeft ? "Move trigger right" : "Move trigger left")
                        .variant(.ghost)
                        .controlSize(.small)
                        .onPress { st in st.flip("bounded-left") }
                        .build(k)
                )
        )
        .child(triggerRow)
        .child(text(placementLabel).font(k.ty.small).color(k.c.textMuted))
    let drawerPane: El<GalleryState> = col()
        .key("bounded-drawer-pane")
        .w(240)
        .h(220)
        .p(12)
        .gap(6)
        .rounded(k.radius.md)
        .bg(k.c.surfaceBase)
        .border(1, k.c.borderWeak)
        .child(text("Inspector drawer").font(k.ty.uiMedium).color(k.c.textStrong))
        .child(
            text("The anchored card stays inside the list pane and flips left instead of covering this drawer.")
                .font(k.ty.small)
                .color(k.c.textMuted)
                .wrap(.wrap)
        )
    return row().gap(8).child(listPane).child(drawerPane)
}

/// An anchored modal popover over a scrollable list with `El.modalWheelOutside(true)`.
func popoverWheelOutside(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("popover-wheel-outside")
    let wheelOutside = !s.is("wheel-outside-off")
    if open {
        var details: El<GalleryState> = col().gap(4)
        for i in 1...10 {
            details = details.child(
                text(String(format: "Metadata field %d: value-%02d", i, i))
                    .key("meta-\(i)")
                    .font(k.ty.small)
                    .color(k.c.textMuted)
            )
        }
        let body: El<GalleryState> = col()
            .w(220)
            .p(12)
            .gap(8)
            .child(text("Item details").font(k.ty.uiMedium).color(k.c.textStrong))
            .child(
                text(
                    wheelOutside
                        ? "Scroll the file list outside to close this popover and scroll it at once."
                        : "modal_wheel_outside(false): outside wheels are blocked while open."
                )
                .font(k.ty.small)
                .color(k.c.textMuted)
                .wrap(.wrap)
            )
            .child(
                col()
                    .key("wheel-outside-popover-scroll")
                    .wFull()
                    .h(88)
                    .p(6)
                    .rounded(k.radius.sm)
                    .bg(k.c.layer01)
                    .scroll(stickBottom: false)
                    .child(details)
            )
        let surface: El<GalleryState> = PopoverAnchor.raised(k, body, radius: k.radius.md)
            .key("wheel-outside-card")
            .role(.dialog)
            .label("Item details")
            .modal(clickOutside: true) { st in st.open = nil }
            .modalWheelOutside(wheelOutside)
        layer.append(PopoverAnchor.anchored(k, surface, anchor: "wheel-outside-trigger", placement: .rightStart, gap: 8))
    }
    var rows: El<GalleryState> = col().gap(2).p(6)
    for i in 1...24 {
        rows = rows.child(
            row()
                .key("file-row-\(i)")
                .wFull()
                .h(28)
                .px(8)
                .itemsCenter()
                .justifyBetween()
                .rounded(4)
                .bg(i % 2 == 0 ? k.c.layer01 : k.c.surfaceBase)
                .child(text(String(format: "document-%02d.rs", i)).font(k.ty.uiCompact).color(k.c.textBase))
                .child(text("\(i * 4) KB").font(k.ty.small).color(k.c.textFaint))
        )
    }
    let listViewport: El<GalleryState> = col()
        .key("wheel-outside-list")
        .wFull()
        .h(220)
        .scroll(stickBottom: false)
        .child(rows)
        .scrollBarStyled(KitScrollBarStyle.fromKit(k).key("wheel-outside-list-area"), viewportKey: "wheel-outside-list")
    let list: El<GalleryState> = col()
        .w(320)
        .rounded(k.radius.md)
        .bg(k.c.surfaceBase)
        .border(1, k.c.borderWeak)
        .child(listViewport)
    let controls: El<GalleryState> = row()
        .gap(12)
        .itemsCenter()
        .child(
            Button<GalleryState>(key: "wheel-outside-trigger", open ? "Close popover" : "Open popover")
                .variant(.outline)
                .controlSize(.small)
                .expanded(open)
                .onPress { st in st.toggleOpen("popover-wheel-outside") }
                .build(k)
        )
        .child(
            Switch<GalleryState>(checked: wheelOutside)
                .label("modal_wheel_outside")
                .onToggle { st in st.flip("wheel-outside-off") }
                .build(k)
                .key("wheel-outside-toggle")
        )
    return col().gap(10).itemsStart().child(controls).child(list)
}

private func menuButton(_ k: Kit, key: String, _ label: String, openKey: String, open: Bool) -> El<GalleryState> {
    Button<GalleryState>(key: key, label)
        .expanded(open)
        .onPress { st in st.toggleOpen(openKey) }
        .build(k)
}

func menuBasic(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-basic")
    return row().child(
        Menu<GalleryState>("menu-basic")
            .trigger(menuButton(k, key: "menu-basic-btn", "Open menu", openKey: "menu-basic", open: open))
            .item(MenuItem<GalleryState>("New file").onSelect { st in st.open = nil })
            .item(MenuItem<GalleryState>("Open file").onSelect { st in st.open = nil })
            .item(MenuItem<GalleryState>("Save").onSelect { st in st.open = nil })
            .separator()
            .item(MenuItem<GalleryState>("Print").disabled(true))
            .open(open)
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
    )
}

func menuAppearances(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-appearances")
    return row()
        .gap(16)
        .child(
            Menu<GalleryState>("standard")
                .standard()
                .trigger(menuButton(k, key: "std-menu-btn", "Standard", openKey: "menu-appearances", open: open))
                .item(MenuItem<GalleryState>("New file"))
                .item(MenuItem<GalleryState>("Open file"))
                .open(open)
                .build(kit: k, layer: &layer)
        )
        .child(
            Menu<GalleryState>("compact")
                .trigger(menuButton(k, key: "cmp-menu-btn", "Compact", openKey: "menu-appearances", open: open))
                .item(MenuItem<GalleryState>("New file"))
                .item(MenuItem<GalleryState>("Open file"))
                .open(open)
                .build(kit: k, layer: &layer)
        )
}

func menuRich(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-rich")
    let plus = OpenCodeIcons.byName("plus") ?? KitIcons.plus
    let avatar: El<GalleryState> = row()
        .size(16, 16)
        .center()
        .rounded(4)
        .bg(k.c.layer03)
        .child(text("A").font(k.ty.smallMedium).color(k.c.textBase))
    return row().child(
        Menu<GalleryState>("menu-rich")
            .trigger(menuButton(k, key: "menu-rich-btn", "Open rich menu", openKey: "menu-rich", open: open))
            .minWidth(240)
            .item(MenuItem<GalleryState>("Text").lead(avatar).icon(plus).shortcut("⇧ D").badge("Label"))
            .item(MenuItem<GalleryState>("New window").icon(plus).shortcut("⌘ N"))
            .item(MenuItem<GalleryState>("Save as…").icon(plus).shortcut("⌘ S").badge("Beta"))
            .separator()
            .item(MenuItem<GalleryState>("Print").icon(plus).shortcut("⌘ P").disabled(true))
            .open(open)
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
    )
}

func menuCheckbox(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-checkbox")
    return row().child(
        Menu<GalleryState>("menu-checkbox")
            .trigger(menuButton(k, key: "menu-cb-btn", "View", openKey: "menu-checkbox", open: open))
            .minWidth(200)
            .item(MenuItem<GalleryState>("Word wrap").shortcut("⌥ Z").checked(!s.is("wrap")).onSelect { st in st.flip("wrap") })
            .item(MenuItem<GalleryState>("Minimap").checked(s.is("minimap")).onSelect { st in st.flip("minimap") })
            .item(MenuItem<GalleryState>("Ruler").checked(false).disabled(true))
            .open(open)
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
    )
}

func menuRadio(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-radio")
    let theme = s.picked("theme", "system")
    return row().child(
        Menu<GalleryState>("menu-radio")
            .trigger(menuButton(k, key: "menu-radio-btn", "Theme", openKey: "menu-radio", open: open))
            .minWidth(200)
            .groupLabel("Appearance")
            .item(MenuItem<GalleryState>("Light").checked(theme == "light").onSelect { st in st.pick["theme"] = "light" })
            .item(MenuItem<GalleryState>("Dark").checked(theme == "dark").onSelect { st in st.pick["theme"] = "dark" })
            .item(MenuItem<GalleryState>("System").badge("Auto").checked(theme == "system").onSelect { st in st.pick["theme"] = "system" })
            .open(open)
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
    )
}

func menuSubmenu(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-submenu")
    let recent: [MenuBarEntry<GalleryState>] = [
        .item(MenuItem<GalleryState>("project-alpha.tsx")),
        .item(MenuItem<GalleryState>("project-beta.tsx")),
        .item(MenuItem<GalleryState>("project-gamma.tsx")),
        .separator,
        .item(MenuItem<GalleryState>("Clear recent")),
    ]
    return row().child(
        Menu<GalleryState>("menu-submenu")
            .trigger(menuButton(k, key: "menu-sub-btn", "File", openKey: "menu-submenu", open: open))
            .minWidth(200)
            .item(MenuItem<GalleryState>("New file").shortcut("⌘ N"))
            .item(MenuItem<GalleryState>("Open file").shortcut("⌘ O"))
            .item(MenuItem<GalleryState>("Open recent").submenu(recent, open: s.is("recent")).onSelect { st in st.flip("recent") })
            .separator()
            .item(MenuItem<GalleryState>("Save").shortcut("⌘ S"))
            .item(MenuItem<GalleryState>("Save as…").shortcut("⇧⌘ S"))
            .open(open)
            .onClose { st in st.open = nil }
            .build(kit: k, layer: &layer)
    )
}

/// Menu with `Menu.label`, explicit `MenuItem.key`, distinct `MenuItem.a11yLabel`, and a compact
/// `Placement.leftStart` submenu (`submenuMinWidth(0)`) near the trailing edge.
func menuSubmenuOptions(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let open = s.isOpen("menu-submenu-options")
    let http = s.picked("http-version", "HTTP/2")
    let versions: [MenuBarEntry<GalleryState>] = [
        .item(MenuItem<GalleryState>("HTTP/1.1").key("http-1").checked(http == "HTTP/1.1").onSelect { st in st.pick["http-version"] = "HTTP/1.1" }),
        .item(MenuItem<GalleryState>("HTTP/2").key("http-2").checked(http == "HTTP/2").onSelect { st in st.pick["http-version"] = "HTTP/2" }),
        .item(MenuItem<GalleryState>("HTTP/3").key("http-3").checked(http == "HTTP/3").onSelect { st in st.pick["http-version"] = "HTTP/3" }),
    ]
    var menu = Menu<GalleryState>("menu-submenu-options")
        .label("HTTP settings")
        .trigger(menuButton(k, key: "menu-sub-opts-btn", "HTTP settings", openKey: "menu-submenu-options", open: open))
        .placement(.bottomEnd)
        .open(open)
        .onClose { st in st.open = nil }
    if s.is("prepend-row") {
        menu = menu.item(MenuItem<GalleryState>("Inserted above").key("inserted").onSelect { st in st.flip("prepend-row") })
    }
    menu = menu
        .item(
            MenuItem<GalleryState>("…/overlays/menu.rs")
                .key("menu-rs")
                .a11yLabel("crates/rune-kit/src/overlays/menu.rs")
                .onSelect { st in st.open = nil }
        )
        .item(
            MenuItem<GalleryState>("HTTP version")
                .key("http-version")
                .shortcut(http)
                .submenu(versions, open: !s.is("sub-closed"))
                .submenuPlacement(.leftStart)
                .submenuMinWidth(0)
                .onSelect { st in st.flip("sub-closed") }
        )
        .separator()
        .item(MenuItem<GalleryState>("Reload").key("reload").shortcut("⌘ R").onSelect { st in st.open = nil })
    return row()
        .w(520)
        .gap(12)
        .itemsCenter()
        .child(
            Button<GalleryState>(key: "toggle-prepend", s.is("prepend-row") ? "Remove top item" : "Insert item above")
                .variant(.outline)
                .onPress { st in st.flip("prepend-row") }
                .build(k)
        )
        .child(el().grow(1))
        .child(menu.build(kit: k, layer: &layer))
}

/// Standalone `PopupList.buildList` embedded inside a custom panel, with rich `PopupItem.labelWith`
/// match-highlighted labels that keep plain accessible names.
func popupListRichInline(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let entries: [(String, String, String, String, String, String, Bool)] = [
        ("review", "/review", "/rev", "iew", "Review branch changes", "⏎", false),
        ("rename", "/rename", "/re", "name", "Rename current symbol", "F2", false),
        ("revert", "/revert", "/rev", "ert", "Revert staged hunks", "", true),
    ]
    let active = s.pick["rich-inline-active"].flatMap(Int.init) ?? 0
    let chosen = s.picked("rich-inline-chosen", "None")
    let items: [PopupItem<GalleryState>] = entries.map { id, full, hit, rest, desc, hint, disabled in
        let rich: El<GalleryState> = row()
            .itemsCenter()
            .child(text(hit).font(k.ty.uiMedium).color(k.c.textAccent))
            .child(text(rest).font(k.ty.uiCompact).color(k.c.textBase))
        var item = PopupItem<GalleryState>(id, full)
            .labelWith(rich)
            .description(desc)
            .disabled(disabled)
        if !hint.isEmpty {
            item = item.trailing(text(hint).font(k.ty.smallMedium).color(k.c.textFaint))
        }
        return item
    }
    let list = PopupList<GalleryState>("rich-inline", anchor: "")
        .label("Matched commands")
        .maxHeight(160)
        .items(items)
        .active(active)
        .onActive { st, i in st.pick["rich-inline-active"] = "\(i)" }
        .onChoose { st, id, _ in st.pick["rich-inline-chosen"] = "/\(id)" }
        .buildList(kit: k)
    return col().gap(8).itemsStart()
        .child(
            col()
                .key("custom-card")
                .w(340)
                .p(6)
                .rounded(k.radius.md)
                .bg(k.c.surfaceRaised)
                .border(1, k.c.borderWeak)
                .child(list)
        )
        .child(text("Chosen: \(chosen)").font(k.ty.small).color(k.c.textMuted))
}

private func tipFrame(_ e: El<GalleryState>) -> El<GalleryState> {
    row().wFull().p(80).center().child(e)
}

func tooltipSimple(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let t = Tooltip<GalleryState>("tip-simple")
        .trigger(galleryBodyText(k, "Hover me"))
        .open(s.isOpen("tip-simple"))
    return tipFrame(t.text(k, "Tooltip Text").build(kit: k, layer: &layer))
}

func tooltipKeybind(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let t = Tooltip<GalleryState>("tip-keybind")
        .trigger(galleryBodyText(k, "Hover me"))
        .open(s.isOpen("tip-keybind"))
    return tipFrame(
        t.text(k, "Tooltip Text")
            .child(RuneKit.Keybind(["⌘", "⌘"]).build(k))
            .build(kit: k, layer: &layer)
    )
}

func tooltipPath(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let t = Tooltip<GalleryState>("tip-path")
        .trigger(galleryBodyText(k, "Hover me"))
        .open(s.isOpen("tip-path"))
    let font = t.font(k)
    let parts: El<GalleryState> = row().gap(3)
        .child(text("Components").font(font).color(k.c.textBase))
        .child(text("/").font(font).color(k.c.textFaint))
        .child(text("Tooltip").font(font).color(k.c.textBase))
    return tipFrame(t.child(parts).build(kit: k, layer: &layer))
}

func tooltipTitleDescription(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let t = Tooltip<GalleryState>("tip-title-description")
        .trigger(galleryBodyText(k, "Hover me"))
        .open(s.isOpen("tip-title-description"))
    let font = t.font(k)
    return tipFrame(
        t.child(text("Title").font(font).color(k.c.textBase))
            .child(text("·").font(font).color(k.c.textFaint))
            .child(text("Description").font(font).color(k.c.textFaint))
            .build(kit: k, layer: &layer)
    )
}

/// Drawn `El.help` tooltips configured with `HelpLook.side(.top).arrow(5)` and per-element
/// `El.helpSide` overrides.
func tooltipHelpArrow(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    tipFrame(
        row().gap(16).itemsCenter()
            .child(
                Button<GalleryState>(key: "help-default", "Default (Top)")
                    .onPress { st in st.toggleOpen("help-arrow") }
                    .build(k)
                    .help("Opens above by default")
                    .helpKeys(["⌘", "K"])
                    .helpOpen(s.isOpen("help-arrow"))
            )
            .child(
                Button<GalleryState>(key: "help-bottom", "Bottom override")
                    .variant(.outline)
                    .build(k)
                    .help("Overridden below")
                    .helpSide(.bottom)
            )
            .child(
                Button<GalleryState>(key: "help-right", "Right override")
                    .variant(.outline)
                    .build(k)
                    .help("Overridden right")
                    .helpSide(.right)
            )
    )
}

func hoverCardBasic(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    row().child(
        HoverCard<GalleryState>("card")
            .trigger(galleryBodyText(k, "Hover me"))
            .child(
                col().gap(6)
                    .child(text("Preview").font(TextStyle(size: 13, weight: 600, lineHeight: 24)).color(k.c.stdText))
                    .child(text("Short supporting text.").font(TextStyle(size: 12, weight: 440, lineHeight: 24)).color(k.c.textMuted))
            )
            .open(s.isOpen("card"))
            .build(kit: k, layer: &layer)
    )
}

/// HoverCard with `leftStart`, `leftEnd`, and `rightEnd` placements, custom gutter/width,
/// accessible role/label, and `onHoverTx` so moving onto the surface keeps the card open.
func hoverCardPlacements(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    func card(
        _ id: String,
        _ title: String,
        _ placement: Placement,
        _ gutter: Float,
        _ width: Float,
        _ layer: inout [El<GalleryState>]
    ) -> El<GalleryState> {
        let trigFlag = "\(id)-t"
        let surfFlag = "\(id)-s"
        let open = s.isOpen(id) || s.is(trigFlag) || s.is(surfFlag)
        let trigger = Button<GalleryState>(key: "\(id)-btn", title)
            .variant(.outline)
            .build(k)
            .onHover { st, over, _ in
                if over {
                    st.on.insert(trigFlag)
                    st.open = id
                } else {
                    st.on.remove(trigFlag)
                    if !st.is(surfFlag) && st.open == id {
                        st.open = nil
                    }
                }
            }
        return HoverCard<GalleryState>(id)
            .trigger(trigger)
            .placement(placement)
            .gutter(gutter)
            .width(width)
            .role(.dialog)
            .label("\(title) preview")
            .open(open)
            .onHoverTx { st, over, tx in
                if over {
                    st.on.insert(surfFlag)
                    tx.instant()
                } else {
                    st.on.remove(surfFlag)
                    if !st.is(trigFlag) && st.open == id {
                        st.open = nil
                    }
                }
            }
            .child(
                col().gap(6).p(4)
                    .child(text("\(title) (\(placement))").font(k.ty.uiMedium).color(k.c.textStrong))
                    .child(
                        text("Move the pointer onto this surface: on_hover_tx keeps it open.")
                            .font(k.ty.small)
                            .color(k.c.textMuted)
                            .wrap(.wrap)
                    )
            )
            .build(kit: k, layer: &layer)
    }
    return col()
        .wFull()
        .py(48)
        .px(240)
        .gap(16)
        .itemsStart()
        .child(card("hc-left-start", "LeftStart", .leftStart, 8, 210, &layer))
        .child(card("hc-left-end", "LeftEnd", .leftEnd, 8, 210, &layer))
        .child(card("hc-right-end", "RightEnd", .rightEnd, 10, 220, &layer))
}

/// Popover and Select using `onCloseTx` and `onToggleTx` to move focus to the target button in the
/// same commit.
func overlaysTxCallbacks(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let options = ["Apple", "Pear", "Plum"]
    let popover = Popover<GalleryState>("tx-popover")
        .trigger(Button<GalleryState>(key: "tx-popover-btn", "Open popover").onPress { st in st.toggleOpen("tx-popover") }.build(k))
        .title("Popover (on_close_tx)")
        .description("Closing moves focus to the button on the right.")
        .child(galleryOverlayText(k, "Click Close or outside to test on_close_tx."))
        .open(s.isOpen("tx-popover"))
        .onCloseTx { st, tx in
            st.open = nil
            tx.focus("tx-after", ring: true)
        }
        .build(kit: k, layer: &layer)
    let select = Select<GalleryState>("tx-select", options: options)
        .label("Fruit")
        .placeholder("Choose fruit")
        .appearance(.field)
        .width(160)
        .current(s.pick["tx-select"])
        .open(s.isOpen("tx-select"))
        .onToggleTx { st, tx in
            st.toggleOpen("tx-select")
            if st.open == nil {
                tx.focus("tx-after", ring: true)
            }
        }
        .onCloseTx { st, tx in
            st.open = nil
            tx.focus("tx-after", ring: true)
        }
        .onChoose { st, v, tx in
            st.pick["tx-select"] = v
            st.open = nil
            tx.focus("tx-after", ring: true)
        }
        .build(kit: k, layer: &layer)
    let target = Button<GalleryState>(key: "tx-after", "Focus target after close").variant(.outline).build(k)
    return row().gap(16).itemsCenter().child(popover).child(select).child(target)
}

/// Keyboard focus features: `El.pressOnReturn()` on an individual button (ahead of a window
/// `defaultButton()`), and entering a `focusGroup` menu's items directly from its focused container.
func focusKeyboard(_ s: GalleryState, _ k: Kit, _: inout [El<GalleryState>]) -> El<GalleryState> {
    let lastBtn = s.picked("focus-btn", "None")
    let lastItem = s.picked("focus-item", "None")
    let buttons: El<GalleryState> = col()
        .gap(8)
        .itemsStart()
        .child(text("El::press_on_return()").font(k.ty.uiMedium).color(k.c.textBase))
        .child(
            row().gap(8)
                .child(
                    Button<GalleryState>(key: "return-btn", "Apply (Return)")
                        .variant(.contrast)
                        .onPress { st in st.pick["focus-btn"] = "Apply (Return)" }
                        .build(k)
                        .pressOnReturn()
                )
                .child(
                    Button<GalleryState>(key: "ordinary-btn", "Ordinary (Space)")
                        .variant(.outline)
                        .onPress { st in st.pick["focus-btn"] = "Ordinary (Space)" }
                        .build(k)
                )
                .child(
                    Button<GalleryState>(key: "default-btn", "Default")
                        .variant(.ghost)
                        .onPress { st in st.pick["focus-btn"] = "Default" }
                        .build(k)
                        .defaultButton()
                )
        )
        .child(text("Last button: \(lastBtn)").font(k.ty.small).color(k.c.textMuted))

    let items: [(String, String)] = [
        ("alpha", "Alpha"),
        ("alpine", "Alpine"),
        ("bravo", "Bravo"),
        ("charlie", "Charlie"),
    ]
    var menu: El<GalleryState> = col()
        .key("focus-menu")
        .role(.menu)
        .label("Actions")
        .focusGroup()
        .focusable(true)
        .tabIndex(-1)
        .w(220)
        .p(8)
        .gap(2)
        .rounded(k.radius.md)
        .bg(k.c.layer01)
        .outline(width: 1, offset: 0, color: k.c.borderBase)
    for (itemKey, itemLabel) in items {
        menu = menu.child(
            row()
                .key(itemKey)
                .role(.menuItem)
                .label(itemLabel)
                .focusable(true)
                .focusHighlight(k.c.hover)
                .wFull()
                .h(28)
                .px(8)
                .itemsCenter()
                .rounded(4)
                .onClick { st, _ in st.pick["focus-item"] = itemLabel }
                .child(text(itemLabel).font(k.ty.uiCompact).color(k.c.textBase))
        )
    }
    let group: El<GalleryState> = col()
        .gap(8)
        .itemsStart()
        .child(text("focus_group container entry").font(k.ty.uiMedium).color(k.c.textBase))
        .child(
            Button<GalleryState>(key: "focus-menu-btn", "Focus menu container")
                .variant(.outline)
                .onPress { _, tx in tx.focus("focus-menu", ring: true) }
                .build(k)
        )
        .child(menu)
        .child(
            text("Chosen item: \(lastItem) — focus menu, then press Down, End, or type a/c.")
                .font(k.ty.small)
                .color(k.c.textMuted)
        )
    return col().gap(20).itemsStart().child(buttons).child(group)
}

private let galleryDownloadIcon = SVGIcon(
    viewBox: 16.0,
    body: #"<path d="M13.5554 10.4453V13.5564H11.7777H4.22211C3.23989 13.5564 2.44434 13.5564 2.44434 13.5564V10.4453" stroke="currentColor"/><path d="M4.88867 6L7.99978 9.11111L11.1109 6" stroke="currentColor"/><path d="M8 9.11198V2.44531" stroke="currentColor"/>"#
)

func toastAll(_ s: GalleryState, _ k: Kit, _ layer: inout [El<GalleryState>]) -> El<GalleryState> {
    let buttons: El<GalleryState> = col()
        .gap(12)
        .itemsStart()
        .child(Button<GalleryState>(key: "t-dl", "Show download toast").onPress { st in st.open = "toast" }.build(k))
        .child(Button<GalleryState>(key: "t-saved", "Show saved toast").build(k))
        .child(Button<GalleryState>(key: "t-saving", "Show saving toast").build(k))
        .child(Button<GalleryState>(key: "t-unsaved", "Show unsaved changes toast").build(k))
    if s.isOpen("toast") {
        let t = Toast<GalleryState>(key: "download", title: "Download started...")
            .description("23% · 2 min left")
            .icon(galleryDownloadIcon)
            .closable()
            .action("Run in background", primary: true) { st, _ in st.open = nil }
            .action("Cancel", primary: false) { st, _ in st.open = nil }
            .build(using: k)
        layer.append(ToastRegion<GalleryState>().toast(t).build())
    }
    return buttons
}
