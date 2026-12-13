import Foundation
import Rune

// MARK: - Menu & ContextMenu (`rune_kit::overlays::menu`)

/// Context menu helper anchored at a secondary-press point (`rune_kit::menu::context_menu`).
public func contextMenu<State>(
    _ key: String,
    trigger: El<State>,
    at point: PointerPress?
) -> Menu<State> {
    var m = Menu<State>(key).trigger(trigger).context(true).open(point != nil)
    if let p = point {
        m = m.at(p.window.x, p.window.y)
    }
    return m
}

/// Entry inside an upstream-aligned `Menu`.
public enum MenuBarEntry<State> {
    case item(MenuItem<State>)
    case separator
    case label(String)
    case custom(El<State>)
}



/// Per-menu visual overrides that propagate into open submenus (`menu/mod.rs::Look`).
internal struct MenuLook: Sendable, Equatable {
    var padding: Float? = nil
    var separatorSpacing: (above: Float, below: Float)? = nil
    var border: Float? = nil
    var borderColor: Color? = nil
    var backdropBlur: Float? = nil
    var surfaceFill: Color? = nil
    var checkPlacement: MenuCheckPlacement?
    var checkColor: Color?
    var selectedFill: Color?

    static func == (lhs: MenuLook, rhs: MenuLook) -> Bool {
        lhs.padding == rhs.padding &&
        lhs.separatorSpacing?.above == rhs.separatorSpacing?.above &&
        lhs.separatorSpacing?.below == rhs.separatorSpacing?.below &&
        lhs.border == rhs.border &&
        lhs.backdropBlur == rhs.backdropBlur &&
        lhs.surfaceFill == rhs.surfaceFill &&
        lhs.borderColor == rhs.borderColor &&
        lhs.checkPlacement == rhs.checkPlacement &&
        lhs.checkColor == rhs.checkColor &&
        lhs.selectedFill == rhs.selectedFill
    }
}

/// Propagated style bundle for `Menu` and its nested submenus.
internal struct MenuStyleConfig: Sendable {
    var standard: Bool
    var look: MenuLook
    /// Trailing 16 pt accessory columns every row in this menu reserves (`MenuStyle::trailing_slots`, `2be4ff582`).
    var leadingCheck = false
    var trailingSlots: UInt8 = 0
    var showCues = false
}

/// Width and height of each trailing accessory column (check indicator or submenu chevron)
/// (`menu/item.rs::TRAILING_SLOT`, `2be4ff582`).
internal let menuTrailingSlot: Float = 16.0

/// Hover-delay coordinator shared across rows of one menu when any row has a controlled submenu.
internal struct MenuRowHover<State> {
    let index: Int
    let openClosers: [(index: Int, key: String, close: (inout State, inout Tx) -> Void)]
    let menuKey: String
    let aim: MenuAimStore
}

private let menuSubmenuHoverDelay: Float = 0.2
private let menuSubmenuSwitchDelay: Float = 0.1

private func menuSubmenuArrows(_ tx: Tx) -> (open: Key, close: Key) {
    tx.keyDirection() == .rtl ? (.arrowLeft, .arrowRight) : (.arrowRight, .arrowLeft)
}

internal func collectOpenSubmenuClosers<State>(
    _ entries: [MenuBarEntry<State>],
    out: inout [(inout State, inout Tx) -> Void]
) {
    for entry in entries {
        if case .item(let item) = entry,
           let (subEntries, isOpen) = item.submenuData, isOpen {
            if let toggle = item.submenuToggleHandler {
                out.append { s, tx in toggle(&s, false, &tx) }
            }
            collectOpenSubmenuClosers(subEntries, out: &out)
        }
    }
}

/// One row item in `Menu` (`rune_kit::overlays::menu::item::MenuItem`).
public struct MenuItem<State> {
    private var explicitKey: String?
    private var helpText: String?
    private var accessKeyChar: Character?
    private let labelText: String
    private var a11yLabelText: String?
    private var iconSVG: SVGIcon?
    private var leadEl: El<State>?
    private var shortcutText: String?
    private var badgeText: String?
    private var descriptionText: String?
    private var isDanger: Bool = false
    fileprivate var checkedState: Bool?
    private var selectedState = false
    private var wraps = false
    private var submenuGap: Float = 0
    private var hoverHandlers: [(inout State, Bool, inout Tx) -> Void] = []
    internal var submenuData: (entries: [MenuBarEntry<State>], open: Bool)?
    private var submenuPlacementValue: Placement = .rightStart
    private var submenuMinWidthValue: Float = 160.0
    internal var submenuToggleHandler: ((inout State, Bool, inout Tx) -> Void)?
    private var itemState: ControlVisualState = .rest
    private var selectHandlers: [(inout State, inout Tx) -> Void] = []

    public init(_ label: String) {
        self.labelText = label
    }

    /// Show a persistent selection highlight without affecting check state.
    public func selected(_ selected: Bool = true) -> Self {
        var copy = self
        copy.selectedState = selected
        return copy
    }

    /// Allow both the label and its description to use multiple lines.
    public func wrap(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.wraps = enabled
        return copy
    }

    /// Positive offsets separate the submenu and row, negative ones overlap them.
    public func submenuGutter(_ gap: Float) -> Self {
        var copy = self
        copy.submenuGap = gap.isFinite ? gap : 0
        return copy
    }

    /// Ordered pointer enter and leave callbacks independent of submenu dwell.
    public func onHover(_ handler: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.hoverHandlers.append(handler)
        return copy
    }

    /// Explicit element key instead of positional `{menuKey}-item{i}` (`MenuItem::key`, `#1964`).
    public func key(_ k: String) -> MenuItem<State> {
        var copy = self
        copy.explicitKey = kitNonblank(k)
        return copy
    }

    /// Accessible name distinct from the drawn text (`MenuItem::a11y_label`, `#1964`).
    public func a11yLabel(_ l: String) -> MenuItem<State> {
        var copy = self
        copy.a11yLabelText = kitNonblank(l)
        return copy
    }

    /// Text exposed as a help hint alongside the row name.
    public func help(_ text: String) -> Self {
        var copy = self
        copy.helpText = kitNonblank(text)
        return copy
    }

    /// One Unicode scalar. An ampersand in the label is always literal.
    public func accessKey(_ key: Character) -> Self {
        var copy = self
        copy.accessKeyChar = NativeMenuValidator.accessKey(key)
        return copy
    }

    public func icon(_ svg: SVGIcon) -> MenuItem<State> {
        var copy = self
        copy.iconSVG = svg
        return copy
    }

    public func lead(_ el: El<State>) -> MenuItem<State> {
        var copy = self
        copy.leadEl = el
        return copy
    }

    public func shortcut(_ s: String) -> MenuItem<State> {
        var copy = self
        copy.shortcutText = s
        return copy
    }

    public func badge(_ b: String) -> MenuItem<State> {
        var copy = self
        copy.badgeText = b
        return copy
    }

    public func description(_ d: String) -> MenuItem<State> {
        var copy = self
        copy.descriptionText = d
        return copy
    }

    public func danger(_ on: Bool = true) -> MenuItem<State> {
        var copy = self
        copy.isDanger = on
        return copy
    }

    public func checked(_ on: Bool) -> MenuItem<State> {
        var copy = self
        copy.checkedState = on
        return copy
    }

    public func submenu(_ entries: [MenuBarEntry<State>], open: Bool) -> MenuItem<State> {
        var copy = self
        copy.submenuData = (entries, open)
        return copy
    }

    /// Where an open submenu anchors relative to this item row (default `.rightStart`, `#1964`).
    public func submenuPlacement(_ placement: Placement) -> MenuItem<State> {
        var copy = self
        copy.submenuPlacementValue = placement
        return copy
    }

    /// Minimum width of an open submenu in points (default `160.0`, `#1964`).
    public func submenuMinWidth(_ width: Float) -> MenuItem<State> {
        var copy = self
        copy.submenuMinWidthValue = width
        return copy
    }

    /// Lets the menu open and close this item's submenu on Right/Enter/Space, Left/Escape, and
    /// delayed hover (`MenuItem::on_submenu`, `#2204`).
    public func onSubmenu(_ f: @escaping (inout State, Bool) -> Void) -> MenuItem<State> {
        onSubmenuTx { state, open, _ in f(&state, open) }
    }

    /// A controlled submenu can override focus, update other controls or request
    /// a new frame in the same transaction that opens or dismisses it.
    public func onSubmenuTx(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> Self {
        var copy = self
        copy.submenuToggleHandler = f
        return copy
    }

    public func state(_ s: ControlVisualState) -> MenuItem<State> {
        var copy = self
        copy.itemState = s
        return copy
    }

    public func disabled(_ on: Bool = true) -> MenuItem<State> {
        var copy = self
        if on { copy.itemState = .disabled }
        return copy
    }

    public func onSelect(_ f: @escaping (inout State) -> Void) -> MenuItem<State> {
        onSelectTx { s, _ in f(&s) }
    }

    public func onSelectTx(_ f: @escaping (inout State, inout Tx) -> Void) -> MenuItem<State> {
        var copy = self
        copy.selectHandlers.append(f)
        return copy
    }

    /// Number of 16 pt trailing accessory columns this item occupies (check indicator and/or
    /// submenu chevron) (`MenuItem::trailing_slots`, `2be4ff582`).
    internal func trailingSlots(leadingCheck: Bool) -> UInt8 {
        (!leadingCheck && checkedState != nil ? 1 : 0) + (submenuData != nil ? 1 : 0)
    }

    internal var isEnabled: Bool { itemState != .disabled }

    internal func resolvedKey(_ menuKey: String, index: Int) -> String {
        explicitKey ?? "\(menuKey)-item\(index)"
    }

    private func selection(
        treeClosers: [(inout State, inout Tx) -> Void]
    ) -> ((inout State, inout Tx) -> Void)? {
        guard !selectHandlers.isEmpty else { return nil }
        let keepCues = checkedState != nil
        let closers = keepCues ? [] : treeClosers
        let calls = selectHandlers
        return { state, tx in
            for close in closers { close(&state, &tx) }
            if !keepCues { tx.setKeyboardCues(false) }
            for call in calls { call(&state, &tx) }
        }
    }

    fileprivate func mnemonic(
        _ rowKey: String, treeClosers: [(inout State, inout Tx) -> Void]
    ) -> MenuMnemonicTarget<State>? {
        guard isEnabled, let key = accessKeyChar else { return nil }
        if let (_, open) = submenuData, let toggle = submenuToggleHandler {
            return MenuMnemonicTarget(key: key, rowKey: rowKey) { state, tx in
                tx.focusWhenShown("\(rowKey)-sub-menu", ring: true)
                if !open { toggle(&state, true, &tx) }
            }
        }
        return MenuMnemonicTarget(
            key: key, rowKey: rowKey, activate: selection(treeClosers: treeClosers)
        )
    }

    fileprivate func build(
        kit k: Kit,
        style: MenuStyleConfig,
        fallbackKey: String,
        rowHover: MenuRowHover<State>?,
        treeClosers: [(inout State, inout Tx) -> Void],
        layer: inout [El<State>],
        cx: Cx<State>?
    ) -> El<State> {
        let standard = style.standard
        let look = style.look
        let trailingSlots = style.trailingSlots
        let slot = k.textSize(menuTrailingSlot)
        let key = explicitKey ?? fallbackKey
        let a11yName = a11yLabelText ?? labelText
        let c = k.c
        let rowM = k.popupRowMetrics()
        let strong = c.textStrong.a > 0 ? c.textStrong : c.textBase
        let weak = c.textWeak.a > 0 ? c.textWeak : c.textMuted
        let stdIcon = c.stdIcon.a > 0 ? c.stdIcon : c.iconMuted
        let raisedHover = c.surfaceRaisedHover.a > 0 ? c.surfaceRaisedHover : c.hover

        let disabled = itemState == .disabled
        let subOpen = submenuData?.open == true
        let highlighted = itemState == .hover || subOpen
        let hoverColor = standard ? raisedHover : c.hover
        let font = standard ? k.ty.textSmallMedium : k.ty.uiCompact
        let baseInk = standard ? (disabled ? weak : strong) : c.textBase
        let danger = isDanger && !disabled
        let ink = danger ? c.danger.fg : baseInk

        // Content sizes to its intrinsic width (no `.grow(1.0)`) while shrinking in narrow windows (`#2722`).
        var content: El<State> = row().key("content").shrink(1.0).minW(0.0).gap(8.0).itemsCenter().a11yHidden()
        if let leadEl {
            content = content.child(leadEl)
        }
        if let svg = iconSVG {
            let iconColor = danger ? c.danger.fg : (standard ? stdIcon : c.iconBase)
            content = content.child(Rune.icon(svg, size: k.textSize(14)).key("icon").color(iconColor).a11yHidden())
        }

        var labelEl: El<State> = MenuAccessKey.label(
            labelText, key: accessKeyChar, show: style.showCues, font: font, ink: ink, truncate: !wraps
        ).a11yHidden()
        if wraps { labelEl = labelEl.wrapText().shrink(1).minW(0) }
        if let d = descriptionText {
            let dFont = standard ? k.ty.textXsmall : k.ty.small
            let dColor = standard ? weak : c.textFaint
            let details: El<State> = text(d).key("description").font(dFont).color(dColor).a11yHidden()
            content = content.child(
                col()
                    .key("text")
                    .shrink(1.0)
                    .minW(0.0)
                    .gap(2.0)
                    .child(labelEl)
                    .child(wraps ? details.wrapText().shrink(1).minW(0) : details.truncate())
            )
        } else {
            content = content.child(labelEl)
        }

        let base: El<State> = row()
            .rounded(standard ? k.radius.sm : rowM.radius)
            .gap(8.0)
            .itemsCenter()

        var item = Headless.MenuItem<State>(key, a11yName).disabled(disabled).visual(base)
        if let on = checkedState { item = item.checked(on) }
        if let d = descriptionText, let b = badgeText {
            item = item.description("\(d), \(b)")
        } else if let d = descriptionText ?? badgeText {
            item = item.description(d)
        }
        if let helpText { item = item.help(helpText) }
        if let shortcutText { item = item.shortcut(shortcutText) }
        if let sub = submenuData { item = item.expanded(sub.open) }
        var e = item.buildMenuItem(key, active: checkedState == true)
        if let on = checkedState { e = e.itemSelected(on) }

        switch (standard, descriptionText != nil || wraps) {
        case (true, _):
            e = e.px(8.0).py(4.0)
        case (false, false):
            e = e.h(rowM.height).pl(12.0).pr(6.0)
        case (false, true):
            e = e.minH(rowM.height).py(6.0).pl(12.0).pr(6.0)
        }

        let metrics = k.menuMetrics()
        let selectedFill = look.selectedFill ?? metrics.selectedFill ?? c.pressed
        if highlighted {
            e = e.bg(selectedState ? kitOver(hoverColor, selectedFill) : hoverColor).motion(.none)
        } else {
            if selectedState { e = e.bg(selectedFill) }
            if !disabled { e = e.focusHighlight(hoverColor) }
        }

        let hasChecked = !style.leadingCheck && checkedState != nil
        let hasSub = submenuData != nil
        func indicator() -> El<State> {
            guard let checked = checkedState else {
                return el().key("indicator-slot").size(slot, slot).a11yHidden()
            }
            let mark: El<State> = Rune.icon(k.glyph.checkSmall, size: k.textSize(14))
                .color(look.checkColor ?? metrics.checkColor ?? (standard ? stdIcon : c.iconBase))
                .opacity(checked ? 1 : 0)
            return el().key("indicator").size(slot, slot).center().a11yHidden().child(mark)
        }
        if style.leadingCheck { e = e.child(indicator()) }
        e = e.child(content)

        if shortcutText != nil || badgeText != nil || hasChecked || hasSub || trailingSlots > 0 {
            e = e.child(spacer().a11yHidden())
        }

        if let s = shortcutText {
            let st = k.ty.smallMedium.lh(k.textSize(11))
            e = e.child(text(s).key("shortcut").font(st).color(c.textFaint).dir(.ltr).a11yHidden())
        }
        if let b = badgeText {
            e = e.child(
                row()
                    .key("badge")
                    .h(k.textSize(16))
                    .px(4.0)
                    .center()
                    .rounded(2.0)
                    .bg(c.layer02)
                    .border(0.5, c.borderBase)
                    .a11yHidden()
                    .child(text(b).font(k.ty.smallMedium.lh(k.textSize(11))).color(c.textMuted))
            )
        }
        if !style.leadingCheck && (hasChecked || trailingSlots >= 2) {
            e = e.child(indicator())
        }

        let activeSubToggle: ((inout State, Bool, inout Tx) -> Void)? =
            (submenuData != nil && !disabled) ? submenuToggleHandler : nil

        let closeSiblings: (inout State, inout Tx) -> Bool = { state, tx in
            guard let rowHover else { return false }
            var changed = false
            for (index, _, close) in rowHover.openClosers where index != rowHover.index {
                close(&state, &tx)
                changed = true
            }
            return changed
        }
        let subMenuKey = "\(key)-sub-menu"
        if let toggle = activeSubToggle {
            e = e.chainOnKey { state, event, tx in
                guard event.mods == .none else { return false }
                // Pointer hover can leave focus on a parent row while its
                // child surface opens. Escape still closes the child first.
                if subOpen && event.key == .escape {
                    if !tx.keyRepeat() {
                        tx.focus(key, ring: true)
                        toggle(&state, false, &tx)
                    }
                    return true
                }
                let openArrow = menuSubmenuArrows(tx).open
                guard event.key == openArrow || event.key == .enter
                        || event.key == .space || event.key == .text(" ") else { return false }
                _ = closeSiblings(&state, &tx)
                tx.focusWhenShown(subMenuKey, ring: true)
                if !subOpen { toggle(&state, true, &tx) }
                return true
            }
        }
        if let rowHover {
            let ownOpen = subOpen ? nil : activeSubToggle
            let siblings = rowHover.openClosers.filter { $0.index != rowHover.index }
            e = e
                .hoverDelays(enter: siblings.isEmpty ? menuSubmenuHoverDelay : menuSubmenuSwitchDelay, leave: 0)
                .onHoverChange { state, inside, tx in
                    guard inside else { tx.liveOnly(); return }
                    let now = tx.clock
                    if let delay = siblings.compactMap({
                        rowHover.aim.remaining(rowHover.menuKey, for: $0.key, at: now)
                    }).max() {
                        tx.deferHoverEnter(delay)
                        tx.liveOnly()
                        return
                    }
                    let changed = closeSiblings(&state, &tx)
                    if let ownOpen { ownOpen(&state, true, &tx) }
                    else if !changed { tx.liveOnly() }
                }
        }

        if let (entries, isSubOpen) = submenuData {
            let chevron: El<State> = Rune.icon(k.glyph.caretRight, size: slot)
                .key("chevron")
                .a11yHidden()
                .mirrorInRtl(true)
                .color(standard ? stdIcon : c.textFaint)
            e = e.child(el().size(slot, slot).center().child(chevron).a11yHidden())
            if isSubOpen {
                let minW = overlayNonNeg(submenuMinWidthValue)
                let subLabel = a11yName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : a11yName
                var subMenu = Menu<State>("\(key)-sub")
                    .minWidth(minW)
                if let subLabel {
                    subMenu = subMenu.label(subLabel)
                }
                if standard {
                    subMenu = subMenu.standard().minWidth(minW)
                }
                subMenu.look = look
                subMenu = subMenu.showAccessKeys(style.showCues)
                for subEntry in entries {
                    switch subEntry {
                    case .item(let subItem): subMenu = subMenu.item(subItem)
                    case .separator: subMenu = subMenu.separator()
                    case .label(let l): subMenu = subMenu.groupLabel(l)
                    case .custom(let row): subMenu = subMenu.custom(row)
                    }
                }
                var deeper: [El<State>] = []
                var surface = subMenu.buildSurface(
                    kit: k, treeClosers: treeClosers, layer: &deeper, cx: cx,
                    parentMenuKey: rowHover?.menuKey, parentAim: rowHover?.aim
                )
                if let toggle = activeSubToggle {
                    let rowKey = key
                    surface = surface.chainOnKey { s, ev, tx in
                        let closeArrow = menuSubmenuArrows(tx).close
                        guard ev.mods == .none && (ev.key == closeArrow || ev.key == .escape) else {
                            return false
                        }
                        tx.focus(rowKey, focusVisible: true)
                        toggle(&s, false, &tx)
                        return true
                    }
                }
                layer.append(
                    PopoverAnchor.anchored(
                        k,
                        surface,
                        anchor: key,
                        placement: submenuPlacementValue,
                        gap: submenuGap,
                        window: cx?.viewport
                    ).z(62)
                )
                layer.append(contentsOf: deeper)
            }
        } else if trailingSlots >= 2 {
            e = e.child(el().key("chevron-slot").size(slot, slot).a11yHidden())
        } else if trailingSlots == 1 && !hasChecked {
            e = e.child(el().key("trailing-slot").size(slot, slot).a11yHidden())
        }

        e = k.disabledDim(e, disabled && !standard)
        let hasHover = !disabled && !hoverHandlers.isEmpty
        if hasHover { e = e.hit() }
        if !disabled, let choose = selection(treeClosers: treeClosers) {
            e = e.onPress(choose).chainOnKey { state, event, tx in
                guard event.mods == .none,
                      event.key == .enter || event.key == .space || event.key == .text(" ") else { return false }
                if !tx.keyRepeat() { choose(&state, &tx) }
                return true
            }
        } else if let toggle = activeSubToggle {
            e = e.onPress { state, tx in
                if tx.pressPoint() != nil {
                    let changed = closeSiblings(&state, &tx)
                    if !subOpen { toggle(&state, true, &tx) }
                    else if !changed { tx.liveOnly() }
                } else if subOpen {
                    tx.focus(key, focusVisible: true)
                    toggle(&state, false, &tx)
                } else {
                    _ = closeSiblings(&state, &tx)
                    tx.focusWhenShown(subMenuKey, ring: true)
                    toggle(&state, true, &tx)
                }
            }
        }
        if hasHover {
            // A child menu needs delayed hover to tolerate diagonal travel.
            // An outer row still delivers the caller's own events immediately.
            if rowHover != nil { e = col().key(key + "-hover").itemsStretch().child(e) }
            let handlers = hoverHandlers
            e = e.onHoverChange { state, inside, tx in
                for callback in handlers { callback(&state, inside, &tx) }
            }
        }
        return e
    }
}

/// Dropdown / context menu (`rune_kit::overlays::menu::Menu`).
public struct Menu<State> {
    internal let key: String
    internal var a11yLabelText: String?
    internal var triggerEl: El<State>?
    internal var entries: [MenuBarEntry<State>] = []
    private var isOpen: Bool = false
    private var isStandard: Bool = false
    internal var placementValue: Placement = .bottomStart
    internal var gutterValue: Float = 6.0
    private var minWidthValue: Float?
    private var maxWidthValue: Float?
    private var boundaryKey: String?
    internal var showAccessKeysOverride: Bool?
    private var atPoint: (Float, Float)?
    private var anchorRectValue: [Float]?
    internal private(set) var focusReturnOverride: String?
    private var isContext: Bool = false
    private var modalWheelOutsideEnabled: Bool = false
    private var secondaryRepostOverride: Bool?
    internal var look: MenuLook = MenuLook()
    private var sepKeys: [(index: Int, key: String)] = []
    private var closeHandler: ((inout State, inout Tx) -> Void)?

    public init(_ key: String) {
        self.key = key
    }

    /// Accessible name for the open menu (`role="menu"`, `Menu::label`, `#1964`).
    public func label(_ l: String) -> Menu<State> {
        var copy = self
        copy.a11yLabelText = kitNonblank(l)
        return copy
    }

    public func trigger(_ t: El<State>) -> Menu<State> {
        var copy = self
        copy.triggerEl = t
        return copy
    }

    public func item(_ i: MenuItem<State>) -> Menu<State> {
        var copy = self
        copy.entries.append(.item(i))
        return copy
    }

    /// Appends an arbitrary row without imposing menu item styling.
    public func custom(_ row: El<State>) -> Self {
        var copy = self
        copy.entries.append(.custom(row))
        return copy
    }

    public func separator() -> Menu<State> {
        var copy = self
        copy.entries.append(.separator)
        return copy
    }

    /// A separator with its own stable key (`Menu::separator_keyed`, `#2372`).
    public func separatorKeyed(_ key: String) -> Menu<State> {
        var copy = self
        if !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.sepKeys.append((copy.entries.count, key))
        }
        copy.entries.append(.separator)
        return copy
    }

    /// Padding around the rows in points, propagating to open submenus (`Menu::padding`, `#2372`).
    public func padding(_ p: Float) -> Menu<State> {
        var copy = self
        copy.look.padding = overlayNonNeg(p)
        return copy
    }

    /// Space above and below each separator in points (`Menu::separator_spacing`, `#2372`).
    public func separatorSpacing(above: Float, below: Float) -> Menu<State> {
        var copy = self
        copy.look.separatorSpacing = (overlayNonNeg(above), overlayNonNeg(below))
        return copy
    }

    /// Overrides the surface border for this menu and all of its submenus.
    public func borderColor(_ color: Color) -> Self {
        var copy = self
        copy.look.borderColor = color
        return copy
    }

    /// Width of a menu's inner border in points (`Menu::inner_border`, `#2372`).
    public func innerBorder(_ width: Float) -> Menu<State> {
        var copy = self
        copy.look.border = overlayNonNeg(width)
        return copy
    }

    /// Blurs what the window draws behind the menu surface (`Menu::backdrop_blur`, `#2621`).
    public func backdropBlur(_ sigma: Float) -> Menu<State> {
        var copy = self
        copy.look.backdropBlur = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the menu surface's background fill color (`Menu::surface_fill`, `#2621`).
    public func surfaceFill(_ fill: Color) -> Menu<State> {
        var copy = self
        copy.look.surfaceFill = fill
        return copy
    }

    public func checkPlacement(_ placement: MenuCheckPlacement) -> Self {
        var copy = self
        copy.look.checkPlacement = placement
        return copy
    }

    public func checkColor(_ tint: Color) -> Self {
        var copy = self
        copy.look.checkColor = tint
        return copy
    }

    public func selectedFill(_ fill: Color) -> Self {
        var copy = self
        copy.look.selectedFill = fill
        return copy
    }

    public func groupLabel(_ l: String) -> Menu<State> {
        var copy = self
        copy.entries.append(.label(l))
        return copy
    }

    public func open(_ o: Bool) -> Menu<State> {
        var copy = self
        copy.isOpen = o
        return copy
    }

    public func standard() -> Menu<State> {
        var copy = self
        copy.isStandard = true
        return copy
    }

    public func placement(_ p: Placement) -> Menu<State> {
        var copy = self
        copy.placementValue = p
        return copy
    }

    public func gutter(_ g: Float) -> Menu<State> {
        var copy = self
        copy.gutterValue = g
        return copy
    }

    public func minWidth(_ w: Float) -> Menu<State> {
        var copy = self
        copy.minWidthValue = overlayNonNeg(w)
        return copy
    }

    public func maxWidth(_ value: Float) -> Self {
        var copy = self
        copy.maxWidthValue = overlayNonNeg(value)
        return copy
    }

    public func boundary(_ key: String) -> Self {
        var copy = self
        copy.boundaryKey = key.isEmpty ? nil : key
        return copy
    }

    public func showAccessKeys(_ show: Bool = true) -> Self {
        var copy = self
        copy.showAccessKeysOverride = show
        return copy
    }

    public func at(_ x: Float, _ y: Float) -> Menu<State> {
        var copy = self
        copy.atPoint = (x, y)
        return copy
    }

    public func context(_ on: Bool) -> Menu<State> {
        var copy = self
        copy.isContext = on
        return copy
    }

    public func onClose(_ f: @escaping (inout State) -> Void) -> Menu<State> {
        onCloseTx { s, _ in f(&s) }
    }

    /// Close handler receiving `Tx` (`Menu::on_close_tx`, `#2347`).
    public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Menu<State> {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    /// Override whether a secondary press outside this open menu reposts to what lies beneath
    /// once the menu closes (`Menu::modal_secondary_repost`, `#2915`).
    public func modalSecondaryRepost(_ repost: Bool) -> Menu<State> {
        var copy = self
        copy.secondaryRepostOverride = repost
        return copy
    }

    /// Dismisses the menu on a non-momentum wheel event outside its surface (and open submenus)
    /// and forwards that wheel beneath (`Menu::modal_wheel_outside`, `#2921`).
    public func modalWheelOutside(_ enabled: Bool) -> Menu<State> {
        var copy = self
        copy.modalWheelOutsideEnabled = enabled
        return copy
    }

    internal func withAnchorRect(_ rect: [Float]) -> Menu<State> {
        var copy = self
        copy.anchorRectValue = rect
        return copy
    }

    /// Restore focus to this element when the menu or a submenu closes.
    /// A blank key restores the default trigger target.
    public func focusReturn(_ key: String) -> Menu<State> {
        var copy = self
        copy.focusReturnOverride = kitNonblank(key)
        return copy
    }

    internal func buildSurface(
        kit k: Kit,
        treeClosers: [(inout State, inout Tx) -> Void],
        layer: inout [El<State>],
        cx: Cx<State>?,
        parentMenuKey: String? = nil,
        parentAim: MenuAimStore? = nil
    ) -> El<State> {
        let c = k.c
        let mm = k.menuMetrics()
        let rowM = k.popupRowMetrics()
        let weakBorder = c.borderWeak.a > 0 ? c.borderWeak : c.borderMuted
        let weakText = c.textWeak.a > 0 ? c.textWeak : c.textMuted
        let stdBorder = c.stdBorder.a > 0 ? c.stdBorder : c.borderBase

        let defaultMin: Float = isStandard ? 128 : 160
        let minimum = minWidthValue ?? min(defaultMin, maxWidthValue ?? defaultMin)
        var base: El<State> = col().minW(minimum).itemsStretch()
        if let maximum = maxWidthValue { base = base.maxW(max(minimum, maximum)) }
        var headless = Headless.Menu<State>(key).container(base).emitOrientation(false)
        if let a11yLabelText { headless = headless.label(a11yLabelText) }
        var frame = headless.build()

        let borderW = look.border ?? (isStandard ? mm.standardInnerBorder : mm.borderWidth)
        let baseFill = mm.fill ?? (isStandard ? c.surfaceRaised : c.layer01)
        frame = k.applyPopupSurface(
            frame.rounded(k.radiusMd()),
            baseFill: baseFill,
            overrideSigma: look.backdropBlur,
            overrideFill: look.surfaceFill
        )
        let borderColor = look.borderColor ?? mm.borderColor ?? k.alpha(stdBorder, 0.5)
        if borderW > 0 && borderColor.a > 0 { frame = frame.border(borderW, borderColor) }
        let elev = isStandard
            ? (k.elevation.md.isEmpty ? k.elevation.floating : k.elevation.md)
            : k.elevation.floating
        frame = k.elevate(frame, elev)

        let pad = look.padding ?? (isStandard ? mm.standardPadding : mm.padding)
        let sepAbove: Float
        let sepBelow: Float
        if let sp = look.separatorSpacing {
            sepAbove = sp.above
            sepBelow = sp.below
        } else if look.padding != nil {
            sepAbove = pad
            sepBelow = pad
        } else if isStandard {
            sepAbove = mm.standardSeparatorAbove
            sepBelow = mm.standardSeparatorBelow
        } else {
            sepAbove = mm.separatorAbove
            sepBelow = mm.separatorBelow
        }

        // Collect controlled submenus in this menu for row hover open/close coordination.
        var hasControlledSubmenu = false
        var openClosers: [(index: Int, key: String, close: (inout State, inout Tx) -> Void)] = []
        for (i, entry) in entries.enumerated() {
            if case .item(let item) = entry,
               let (_, isSubOpen) = item.submenuData,
               let toggle = item.submenuToggleHandler {
                hasControlledSubmenu = true
                if isSubOpen {
                    let child = item.resolvedKey(key, index: i) + "-sub"
                    openClosers.append((i, child, { s, tx in toggle(&s, false, &tx) }))
                }
            }
        }

        let aim = parentAim ?? (hasControlledSubmenu ? MenuAimStore.current() : nil)
        if hasControlledSubmenu { aim?.sync(key, child: openClosers.first?.key) }

        // Reserve a trailing 16 pt accessory column on every row whenever any item in this
        // menu has a check indicator or submenu chevron, so shortcuts end on one vertical edge
        // across plain, checkable and submenu rows (two columns if any single item has both).
        let leadingCheck = (look.checkPlacement ?? mm.checkPlacement) == .leading && entries.contains {
            if case let .item(item) = $0 { return item.checkedState != nil }
            return false
        }
        let trailingSlots: UInt8 = entries.compactMap { entry -> UInt8? in
            if case .item(let item) = entry { return item.trailingSlots(leadingCheck: leadingCheck) }
            return nil
        }.max() ?? 0
        let styleConfig = MenuStyleConfig(
            standard: isStandard, look: look, leadingCheck: leadingCheck, trailingSlots: trailingSlots,
            showCues: showAccessKeysOverride ?? keyboardCuesVisible()
        )
        var targets: [MenuMnemonicTarget<State>] = []
        var list: El<State> = col().key("rows").itemsStretch().p(pad)
        for (i, entry) in entries.enumerated() {
            switch entry {
            case .custom(let row):
                list = list.child(row)
            case .item(let item):
                let rowKey = item.resolvedKey(key, index: i)
                if let target = item.mnemonic(rowKey, treeClosers: treeClosers) { targets.append(target) }
                let rowHover: MenuRowHover<State>? = hasControlledSubmenu ? aim.map {
                    MenuRowHover(index: i, openClosers: openClosers, menuKey: key, aim: $0)
                } : nil
                list = list.child(
                    item.build(
                        kit: k,
                        style: styleConfig,
                        fallbackKey: rowKey,
                        rowHover: rowHover,
                        treeClosers: treeClosers,
                        layer: &layer,
                        cx: cx
                    )
                )
            case .separator:
                let sepCol = isStandard ? weakBorder : c.borderMuted
                let sepKey = sepKeys.first(where: { $0.index == i })?.key ?? "sep\(i)"
                list = list.child(
                    el()
                        .key(sepKey)
                        .h(1.0)
                        .mt(sepAbove)
                        .mb(sepBelow)
                        .ml(-pad)
                        .mr(-pad)
                        .bg(sepCol)
                        .a11yHidden()
                )
            case .label(let l):
                let e: El<State> = row().key("label\(i)").itemsCenter()
                if isStandard {
                    let lbl: El<State> = text(l).font(k.ty.textXsmallMedium).color(weakText)
                    list = list.child(e.px(8.0).py(4.0).child(lbl))
                } else {
                    let lbl: El<State> = text(l).font(k.ty.smallMedium).color(c.textFaint)
                    list = list.child(e.h(rowM.height).px(12.0).child(lbl))
                }
            }
        }
        var surface = frame.child(PopoverAnchor.fitScrollBar(k, key: key, list))
        if let aim {
            let menuKey = key
            surface = surface.onLayoutAny { rect, tx in
                aim.layout(menuKey, rect)
                tx.liveOnly()
            }.onPointerMoveAny { (point: PointerEvent, tx: inout Tx) in
                aim.move(menuKey, parent: parentMenuKey, point: Vec2(point.windowX, point.windowY), at: tx.clock)
                tx.liveOnly()
            }
        }
        return MenuMnemonicTarget.wire(surface, targets: targets)
    }

    /// Can be cached separately from the open overlay.
    public func buildTrigger(kit _: Kit) -> El<State> {
        var trigger: El<State> = row().key("\(key)-trigger")
        if let t = triggerEl {
            let pointer = isContext || atPoint != nil
            let menu = Headless.Menu<State>(key).open(isOpen)
            trigger = trigger.child(pointer ? t : menu.wireTrigger(t))
        }
        return trigger
    }

    public func buildOverlay(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) {
        guard isOpen else { return }
        let anchorKey = "\(key)-trigger"
        let returnTo = focusReturnOverride ?? triggerEl?.keyId ?? anchorKey

        let effectivePlacement: Placement
        let effectiveGutter: Float
        let effectiveAnchor: String
        if let rect = anchorRectValue, rect.count >= 4 {
            let rectKey = "\(key)-anchor"
            layer.append(
                el()
                    .key(rectKey)
                    .absolute(x: rect[0], y: rect[1])
                    .size(rect[2], rect[3])
                    .unmirrored()
                    .a11yHidden()
                    .z(59)
            )
            effectivePlacement = placementValue
            effectiveGutter = gutterValue
            effectiveAnchor = rectKey
        } else if let pt = atPoint {
            let pointKey = "\(key)-point"
            layer.append(
                el()
                    .key(pointKey)
                    .absolute(x: pt.0, y: pt.1)
                    .size(0.0, 0.0)
                    .unmirrored()
                    .a11yHidden()
                    .z(59)
            )
            effectivePlacement = .bottomStart
            effectiveGutter = 0.0
            effectiveAnchor = pointKey
        } else {
            effectivePlacement = placementValue
            effectiveGutter = gutterValue
            effectiveAnchor = anchorKey
        }

        var treeClosers: [(inout State, inout Tx) -> Void] = []
        collectOpenSubmenuClosers(entries, out: &treeClosers)

        var subs: [El<State>] = []
        var surface = buildSurface(kit: k, treeClosers: treeClosers, layer: &subs, cx: cx)
            .focusReturn(returnTo)
            .onPointerDown { _, _, _ in }

        let dismissPair: (scrim: El<State>, modal: (El<State>) -> El<State>)?
        if let closeHandler {
            let closers = treeClosers
            let wrappedClose: (inout State, inout Tx) -> Void = { s, tx in
                for close in closers { close(&s, &tx) }
                closeHandler(&s, &tx)
                tx.focus(returnTo)
            }
            dismissPair = PopoverAnchor.dismissalTx(key: "\(key)-scrim", close: wrappedClose)
            surface = surface.chainOnKey { s, ev, tx in
                if ev.key == .escape {
                    wrappedClose(&s, &tx)
                    return true
                }
                return false
            }
        } else {
            dismissPair = nil
        }

        PopoverAnchor.pushAnchoredModal(
            k,
            layer: &layer,
            dismiss: dismissPair,
            surface: surface,
            anchor: effectiveAnchor,
            placement: effectivePlacement,
            gutter: effectiveGutter,
            wheelOutside: modalWheelOutsideEnabled,
            secondaryRepost: secondaryRepostOverride,
            window: cx?.viewport,
            z: 60
        )
        if let boundaryKey, let anchored = layer.popLast() {
            layer.append(anchored.anchoredIn(boundaryKey))
        }
        layer.append(contentsOf: subs.map { $0.focusReturn(returnTo) })
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let trigger = buildTrigger(kit: k)
        buildOverlay(kit: k, layer: &layer, cx: cx)
        return trigger
    }
}

// MARK: - List (`rune_kit::containers::list`)

/// One item row inside `List` (`rune_kit::list::ListItem`).
public struct ListItem<State> {
    public let label: String
    public var groupName: String?
    public var isSelected: Bool = false
    public var selectHandler: ((inout State, inout Tx) -> Void)?

    public init(_ label: String) {
        self.label = label
    }

    public func group(_ g: String) -> ListItem<State> {
        var copy = self
        copy.groupName = g
        return copy
    }

    public func selected(_ on: Bool = true) -> ListItem<State> {
        var copy = self
        copy.isSelected = on
        return copy
    }

    public func onSelect(_ f: @escaping (inout State, inout Tx) -> Void) -> ListItem<State> {
        var copy = self
        copy.selectHandler = f
        return copy
    }
}

/// Optional search header + grouped listbox rows with active icon and dividers
/// (`rune_kit::list::List`).
public struct List<State> {
    private enum SearchBinding {
        case keyPath(WritableKeyPath<State, TextEdit>, placeholder: String)
        case closure(
            placeholder: String,
            get: ((State) -> TextEdit)?,
            set: ((inout State, TextEdit) -> Void)?,
            snapshot: TextEdit
        )
    }

    private var itemList: [ListItem<State>] = []
    private var searchBinding: SearchBinding?
    private var activeIdx: Int? = 0
    private var hasDivider: Bool = false
    private var activeIconSVG: SVGIcon?
    private var emptyText: String = "No results"
    private var addRowEl: El<State>?

    public init() {}

    public func item(_ i: ListItem<State>) -> List<State> {
        var copy = self
        copy.itemList.append(i)
        return copy
    }

    public func search(_ keyPath: WritableKeyPath<State, TextEdit>, placeholder: String) -> List<State> {
        var copy = self
        copy.searchBinding = .keyPath(keyPath, placeholder: placeholder)
        return copy
    }

    /// Snapshot search field paired with `onSearchEdit(get:set:)` (`List::search`, `#2371`).
    public func search(_ edit: TextEdit, placeholder: String) -> List<State> {
        var copy = self
        if case .closure(_, let g, let s, _) = copy.searchBinding {
            copy.searchBinding = .closure(placeholder: placeholder, get: g, set: s, snapshot: edit)
        } else {
            copy.searchBinding = .closure(placeholder: placeholder, get: nil, set: nil, snapshot: edit)
        }
        return copy
    }

    /// Binds the search field's `TextEdit` via capturing closures (`List::on_search_edit`, `#2371`).
    public func onSearchEdit(
        get: @escaping (State) -> TextEdit,
        set: @escaping (inout State, TextEdit) -> Void
    ) -> List<State> {
        var copy = self
        switch copy.searchBinding {
        case .closure(let placeholder, _, _, let snapshot):
            copy.searchBinding = .closure(placeholder: placeholder, get: get, set: set, snapshot: snapshot)
        default:
            copy.searchBinding = .closure(placeholder: "", get: get, set: set, snapshot: TextEdit())
        }
        return copy
    }

    /// Binds the search field's `TextEdit` via a `Rune.EditAccessor` (`List::on_search_edit`, `#2371`).
    public func onSearchEdit(_ accessor: EditAccessor<State>) -> List<State> {
        onSearchEdit(get: accessor.get, set: accessor.set)
    }

    public func active(_ i: Int?) -> List<State> {
        var copy = self
        copy.activeIdx = i
        return copy
    }

    public func divider(_ on: Bool = true) -> List<State> {
        var copy = self
        copy.hasDivider = on
        return copy
    }

    public func activeIcon(_ svg: SVGIcon) -> List<State> {
        var copy = self
        copy.activeIconSVG = svg
        return copy
    }

    public func emptyMessage(_ m: String) -> List<State> {
        var copy = self
        copy.emptyText = m
        return copy
    }

    public func addRow(_ e: El<State>) -> List<State> {
        var copy = self
        copy.addRowEl = e
        return copy
    }

    public func build(kit k: Kit) -> El<State> {
        let c = k.c
        let strong = c.textStrong.a > 0 ? c.textStrong : c.textBase
        let weak = c.textWeak.a > 0 ? c.textWeak : c.textMuted
        let raisedHover = c.surfaceRaisedHover.a > 0 ? c.surfaceRaisedHover : c.hover
        let stdIcon = c.stdIconStrong.a > 0 ? c.stdIconStrong : (c.stdIcon.a > 0 ? c.stdIcon : c.iconBase)
        let weakBorder = c.borderWeak.a > 0 ? c.borderWeak : c.borderMuted
        let itemFont = k.text(TextStyle(size: 14, weight: 500).lh(21))

        var root: El<State> = col().wFull().gap(12.0)

        if let searchBinding {
            let placeholder: String
            var inputEl: El<State>
            switch searchBinding {
            case .keyPath(let kp, let ph):
                placeholder = ph
                inputEl = Rune.textInput(key: "input", kp)
            case .closure(let ph, let getter, let setter, let snapshot):
                placeholder = ph
                if let getter, let setter {
                    inputEl = Rune.textInput(key: "input", editAccess(get: getter, set: setter))
                } else {
                    inputEl = Rune.textInput(key: "input", editAccess(get: { _ in snapshot }, set: { _, _ in }))
                }
            }
            inputEl = inputEl
                .singleLine()
                .label(placeholder)
                .font(k.text(TextStyle(size: 14, weight: 400).lh(20)))
                .color(strong)
                .placeholder(placeholder, color: weak)
                .grow(1.0)
                .shrink(1.0)

            root = root.child(
                row().key("search-wrapper").wFull().mb(4.0).gap(8.0).itemsCenter().child(
                    row()
                        .key("search")
                        .grow(1.0)
                        .p(8.0)
                        .gap(8.0)
                        .itemsCenter()
                        .rounded(k.radius.md)
                        .bg(c.surfaceBase)
                        .child(icon(k.glyph.search, size: k.textSize(16)).color(stdIcon))
                        .child(inputEl)
                )
            )
        }

        let isListbox = itemList.contains { $0.selectHandler != nil }
        var scrollCol: El<State> = col()
            .key("scroll")
            .role(isListbox ? .listbox : .list)
            .wFull()
            .gap(12.0)
        if isListbox {
            scrollCol = scrollCol.focusGroup(true)
        }

        if itemList.isEmpty && addRowEl == nil {
            scrollCol = scrollCol.child(
                col()
                    .key("empty")
                    .wFull()
                    .px(48.0)
                    .py(32.0)
                    .center()
                    .child(text(emptyText).font(k.text(TextStyle(size: 14, weight: 400).lh(21))).color(weak))
            )
        }

        let pressableIndices = itemList.enumerated().compactMap { $0.element.selectHandler != nil ? $0.offset : nil }

        var groups: [El<State>] = []
        var currentGroup: (name: String?, el: El<State>)? = nil
        let n = itemList.count
        var places: [(Int, Int)] = Array(repeating: (1, max(1, n)), count: n)
        do {
            var runStart = 0
            while runStart < n {
                var runEnd = runStart + 1
                while runEnd < n && itemList[runEnd].groupName == itemList[runStart].groupName {
                    runEnd += 1
                }
                let runCount = runEnd - runStart
                for j in 0..<runCount {
                    places[runStart + j] = (j + 1, runCount)
                }
                runStart = runEnd
            }
        }

        for (i, item) in itemList.enumerated() {
            if currentGroup == nil || currentGroup?.name != item.groupName {
                if let existing = currentGroup {
                    groups.append(existing.el)
                }
                var gCol: El<State> = col().key("group\(i)").wFull()
                if let gName = item.groupName {
                    gCol = gCol
                        .role(.group)
                        .label(gName)
                        .child(
                            row()
                                .key("header")
                                .wFull()
                                .pt(8.0)
                                .pb(8.0)
                                .pl(8.0)
                                .pr(12.0)
                                .bg(c.surfaceRaised)
                                .a11yHidden()
                                .child(text(gName).font(itemFont).color(weak))
                        )
                }
                currentGroup = (item.groupName, gCol)
            }

            let isAct = activeIdx == i
            let pressable = item.selectHandler != nil

            var r: El<State> = row()
                .key("item\(i)")
                .role(pressable ? .option : .listItem)
                .label(item.label)
                .positionInSet(places[i].0, size: places[i].1)
                .wFull()
                .px(8.0)
                .py(6.0)
                .itemsCenter()
                .rounded(k.radius.md)
                .gap(4.0)
                .child(text(item.label).font(itemFont).color(strong).shrink(1.0).truncate().a11yHidden())

            if item.isSelected {
                r = r.child(icon(k.glyph.checkSmall, size: k.textSize(16)).color(stdIcon).a11yHidden())
            }
            if isAct {
                r = r.bg(raisedHover)
                if let ai = activeIconSVG {
                    r = r.child(icon(ai, size: k.textSize(16)).color(stdIcon).a11yHidden())
                }
            } else if pressable {
                r = r.focusHighlight(raisedHover)
            } else {
                r = k.applyHoverMotion(r.hover(raisedHover))
            }

            if pressable {
                r = r.focusable(true).focusSelected(item.isSelected).itemSelected(item.isSelected)
            }
            if hasDivider && i + 1 < n {
                r = r.child(el().key("divider").h(1.0).pin(right: 16.0, bottom: 0.0, left: 16.0).bg(weakBorder).a11yHidden())
            }
            if let handler = item.selectHandler {
                let pIdx = pressableIndices.firstIndex(of: i)
                r = r
                    .onPress(handler)
                    .onKey { s, ev, tx in
                        switch ev.key {
                        case .enter, .space, .text(" "):
                            handler(&s, &tx)
                            return true
                        case .arrowDown:
                            if let pIdx, !pressableIndices.isEmpty {
                                let next = pressableIndices[(pIdx + 1) % pressableIndices.count]
                                tx.focus("item\(next)")
                            }
                            return true
                        case .arrowUp:
                            if let pIdx, !pressableIndices.isEmpty {
                                let prev = pressableIndices[(pIdx - 1 + pressableIndices.count) % pressableIndices.count]
                                tx.focus("item\(prev)")
                            }
                            return true
                        case .home:
                            if let first = pressableIndices.first {
                                tx.focus("item\(first)")
                            }
                            return true
                        case .end:
                            if let last = pressableIndices.last {
                                tx.focus("item\(last)")
                            }
                            return true
                        default:
                            return false
                        }
                    }
            }

            if var group = currentGroup {
                group.el = group.el.child(r)
                currentGroup = group
            }
        }

        if let remaining = currentGroup {
            groups.append(remaining.el)
        }
        if let addRowEl {
            groups.append(col().key("add").wFull().child(addRowEl))
        }

        for (idx, g) in groups.enumerated() {
            scrollCol = scrollCol.child(idx + 1 == groups.count ? g.pb(12.0) : g)
        }
        return root.child(scrollCol)
    }
}
