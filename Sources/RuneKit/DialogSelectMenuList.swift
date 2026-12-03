import Foundation
import Rune

// MARK: - Select (`rune_kit::select`)

/// Trigger style for `Select` (`rune_kit::select::SelectAppearance`).
public enum SelectAppearance: String, Sendable, Hashable {
    /// Borderless inline trigger, 24pt tall.
    case inline
    /// Field trigger (default 280pt wide, 28pt tall).
    case field
}

/// Option picker button and scrollable modal listbox (`rune_kit::select::Select`).
public struct Select<State> {
    /// The listbox's tallest: 4pt padding, six rows (2pt apart), and most of the seventh
    /// (206pt at the default 28pt row height).
    public static func listboxMaxHeight(rowHeight: Float) -> Float {
        4.0 + 6.0 * (rowHeight + 2.0) + max(0.0, rowHeight - 6.0)
    }

    public static var listboxMaxHeight: Float {
        listboxMaxHeight(rowHeight: 28.0)
    }

    private let key: String
    private var options: [(group: String?, label: String)]
    private var optionDetails: [String?] = []
    private var widthValue: Float = 280.0
    private var fillTrigger: Bool = false
    private var menuWidthValue: Float? = nil
    private var currentValue: String?
    private var placeholderText: String = ""
    private var a11yName: String?
    private var isOpen: Bool = false
    private var stepClosedEnabled: Bool = false
    private var isInvalid: Bool = false
    private var controlState: ControlVisualState = .rest
    private var appearanceStyle: SelectAppearance = .inline
    private var highlightedOption: String?
    private var placementValue: Placement = .bottomEnd
    private var backdropBlurSigma: Float?
    private var surfaceFillColor: Color?
    private var modalWheelOutsideEnabled: Bool = false
    private var chooseHandler: ((inout State, String, inout Tx) -> Void)?
    private var toggleHandler: ((inout State, inout Tx) -> Void)?
    private var closeHandler: ((inout State, inout Tx) -> Void)?

    public init(_ key: String, options: [String]) {
        self.key = key
        self.options = options.map { (nil, $0) }
    }

    public static func grouped(_ key: String, options: [(String, String)]) -> Select<State> {
        var s = Select<State>(key, options: [])
        s.options = options.map { ($0.0, $0.1) }
        return s
    }

    public func details(_ d: [String?]) -> Select<State> {
        var copy = self
        copy.optionDetails = d
        return copy
    }

    public func width(_ w: Float) -> Select<State> {
        var copy = self
        copy.widthValue = w
        return copy
    }

    /// The `SelectAppearance.field` trigger fills its parent's width instead of using `width`,
    /// shrinking inside a horizontal row beside a label (`Select::fill`, `#2290`).
    public func fill(_ on: Bool = true) -> Select<State> {
        var copy = self
        copy.fillTrigger = on
        return copy
    }

    /// The open listbox's width in points for any `SelectAppearance` (`Select::menu_width`, `#2290`).
    public func menuWidth(_ w: Float) -> Select<State> {
        var copy = self
        copy.menuWidthValue = w.isFinite ? max(0.0, w) : nil
        return copy
    }

    public func current(_ c: String?) -> Select<State> {
        var copy = self
        copy.currentValue = c
        return copy
    }

    public func placeholder(_ p: String) -> Select<State> {
        var copy = self
        copy.placeholderText = p
        return copy
    }

    public func label(_ l: String) -> Select<State> {
        var copy = self
        copy.a11yName = l
        return copy
    }

    public func open(_ o: Bool) -> Select<State> {
        var copy = self
        copy.isOpen = o
        return copy
    }

    /// Step through options with Up and Down while closed, calling `onChoose` without opening the
    /// popup (`Select::step_closed`, `#1937`).
    public func stepClosed(_ enabled: Bool = true) -> Select<State> {
        var copy = self
        copy.stepClosedEnabled = enabled
        return copy
    }

    public func invalid(_ i: Bool = true) -> Select<State> {
        var copy = self
        copy.isInvalid = i
        return copy
    }

    public func appearance(_ a: SelectAppearance) -> Select<State> {
        var copy = self
        copy.appearanceStyle = a
        return copy
    }

    public func highlighted(_ h: String?) -> Select<State> {
        var copy = self
        copy.highlightedOption = h
        return copy
    }

    public func placement(_ p: Placement) -> Select<State> {
        var copy = self
        copy.placementValue = p
        return copy
    }

    /// Blurs what the window draws behind the open listbox surface (`Select::backdrop_blur`).
    public func backdropBlur(_ sigma: Float) -> Select<State> {
        var copy = self
        copy.backdropBlurSigma = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the open listbox's surface fill color (`Select::surface_fill`).
    public func surfaceFill(_ fill: Color) -> Select<State> {
        var copy = self
        copy.surfaceFillColor = fill
        return copy
    }

    public func state(_ s: ControlVisualState) -> Select<State> {
        var copy = self
        copy.controlState = s
        return copy
    }

    public func disabled(_ d: Bool = true) -> Select<State> {
        var copy = self
        if d { copy.controlState = .disabled }
        return copy
    }

    public func onToggle(_ f: @escaping (inout State) -> Void) -> Select<State> {
        var copy = self
        copy.toggleHandler = { s, _ in f(&s) }
        return copy
    }

    public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Select<State> {
        var copy = self
        copy.toggleHandler = f
        return copy
    }

    public func onClose(_ f: @escaping (inout State) -> Void) -> Select<State> {
        var copy = self
        copy.closeHandler = { s, _ in f(&s) }
        return copy
    }

    /// `onClose` whose callback receives `Tx` (`Select::on_close_tx`, `#1906`).
    public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Select<State> {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    /// Dismisses the open listbox on a non-momentum wheel event outside its surface and forwards
    /// that wheel to what lies beneath (`Select::modal_wheel_outside`, `#2921`).
    public func modalWheelOutside(_ enabled: Bool) -> Select<State> {
        var copy = self
        copy.modalWheelOutsideEnabled = enabled
        return copy
    }

    public func onChoose(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Select<State> {
        var copy = self
        copy.chooseHandler = f
        return copy
    }

    /// Builds only the trigger button (for custom menus or `Combobox`).
    public func trigger(kit k: Kit) -> El<State> {
        buildTrigger(kit: k)
    }

    private static func stepOption(_ options: [String], current: String?, down: Bool) -> String? {
        guard !options.isEmpty else { return nil }
        let nextIndex: Int
        if let current, let i = options.firstIndex(of: current) {
            nextIndex = down ? min(i + 1, options.count - 1) : max(0, i - 1)
        } else {
            nextIndex = down ? 0 : options.count - 1
        }
        return options[nextIndex]
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let contentKey = "\(key)-content"
        let triggerEl = buildTrigger(kit: k)
            .hasPopup(.listbox)
            .controls(contentKey)
        let disabled = controlState == .disabled
        guard !disabled && isOpen else {
            return triggerEl
        }

        let c = k.c
        let rowM = k.popupRowMetrics()
        let anchorKey = "\(key)-trigger"
        let closeCb = closeHandler
        let chooseCb = chooseHandler
        let opts = options

        var list: El<State> = col().key("rows").p(4.0).itemsStretch()
        var currentGroup: String? = nil
        var afterItem = false

        for (i, entry) in options.enumerated() {
            if entry.group != currentGroup {
                currentGroup = entry.group
                if let g = currentGroup {
                    list = list.child(
                        row()
                            .key("group\(i)")
                            .h(rowM.height)
                            .px(12.0)
                            .itemsCenter()
                            .child(text(g).font(k.ty.smallMedium).color(c.textFaint))
                    )
                    afterItem = false
                }
            }

            let isSel = currentValue == entry.label
            let isHL = highlightedOption == entry.label
            let optKey = "option\(i)"

            var item: El<State> = row()
                .key(optKey)
                .role(.option)
                .focusable(true)
                .focusSelected(isSel)
                .itemSelected(isSel)
                .positionInSet(i + 1, size: opts.count)
                .autofocus(isSel || (currentValue == nil && i == 0))
                .label(entry.label)
                .h(rowM.height)
                .pl(12.0)
                .pr(6.0)
                .gap(8.0)
                .itemsCenter()
                .rounded(rowM.radius)
                .mt(afterItem ? 2.0 : 0.0)
                .child(text(entry.label).key("label").font(k.ty.uiCompact).color(c.textBase).grow(1.0).shrink(1.0).truncate().a11yHidden())
                .child(
                    el()
                        .key("indicator")
                        .size(16.0, 16.0)
                        .center()
                        .a11yHidden()
                        .child(icon(k.glyph.checkSmall, size: 14.0).color(c.iconBase).opacity(isSel ? 1.0 : 0.0))
                )

            if isHL {
                item = item.bg(c.hover)
            } else {
                item = item.focusHighlight(c.hover)
            }

            if i < optionDetails.count, let desc = optionDetails[i] {
                item = item.description(desc)
            }

            let optVal = entry.label
            item = item
                .onClick { s, tx in
                    chooseCb?(&s, optVal, &tx)
                    tx.focus(anchorKey)
                }
                .onKey { s, ev, tx in
                    switch ev.key {
                    case .enter, .space, .text(" "):
                        chooseCb?(&s, optVal, &tx)
                        tx.focus(anchorKey)
                        return true
                    case .arrowDown:
                        if opts.count > 0 {
                            tx.focus("option\((i + 1) % opts.count)")
                        }
                        return true
                    case .arrowUp:
                        if opts.count > 0 {
                            tx.focus("option\((i - 1 + opts.count) % opts.count)")
                        }
                        return true
                    case .escape:
                        closeCb?(&s, &tx)
                        tx.focus(anchorKey)
                        return true
                    case .tab where !ev.mods.cmd && !ev.mods.ctrl && !ev.mods.alt && !ev.mods.logo:
                        return closeCb != nil
                    case .text(let ch) where !ev.mods.cmd && !ev.mods.ctrl && !ev.mods.alt && !ev.mods.logo:
                        let needle = ch.lowercased()
                        if let matchIdx = (1...opts.count).map({ (i + $0) % opts.count }).first(where: {
                            opts[$0].label.lowercased().hasPrefix(needle)
                        }) {
                            tx.focus("option\(matchIdx)")
                            return true
                        }
                        return false
                    default:
                        return false
                    }
                }

            list = list.child(item)
            afterItem = true
        }

        let boxName = a11yName ?? placeholderText
        var listbox: El<State> = col()
            .key(contentKey)
            .role(.listbox)
            .label(boxName)
            .focusGroup(true)
            .focusReturn(anchorKey)
            .maxH(Self.listboxMaxHeight(rowHeight: rowM.height))
            .minH(0.0)
            .shrink(1.0)
        if let fixedW = menuWidthValue {
            listbox = listbox.w(fixedW)
        } else {
            listbox = listbox.minW(160.0).maxW(368.0)
        }

        var surface: El<State> = k.applyPopupSurface(
            listbox.rounded(k.radiusMd()),
            baseFill: c.layer01,
            overrideSigma: backdropBlurSigma,
            overrideFill: surfaceFillColor
        )
        surface = k.elevate(
            surface.child(PopoverAnchor.fitScrollBar(k, key: key, list)),
            k.elevation.floating
        )
        .onPointerDown { _, _, _ in }

        let dismissPair: (scrim: El<State>, modal: (El<State>) -> El<State>)?
        if let closeCb {
            dismissPair = PopoverAnchor.dismissalTx(key: "\(key)-scrim") { s, tx in
                closeCb(&s, &tx)
                tx.focus(anchorKey)
            }
            surface = surface.onKey { s, ev, tx in
                if ev.key == .escape {
                    closeCb(&s, &tx)
                    tx.focus(anchorKey)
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
            anchor: anchorKey,
            placement: placementValue,
            gutter: 2.0,
            wheelOutside: modalWheelOutsideEnabled,
            window: cx?.viewport,
            z: 60
        )
        return triggerEl
    }

    private func buildTrigger(kit k: Kit) -> El<State> {
        let c = k.c
        let disabled = controlState == .disabled
        let anchorKey = "\(key)-trigger"
        let red = isInvalid && !disabled && k.invalidText
        let labelText = currentValue ?? placeholderText
        let ink: Color = if red {
            c.danger.fg
        } else if currentValue != nil {
            c.textBase
        } else {
            c.textFaint
        }
        let sm = k.selectMetrics()
        let chevron = isOpen ? k.glyph.chevronUp : k.glyph.chevronDown
        let name = a11yName ?? placeholderText

        var trigger: El<State> = row()
            .key(anchorKey)
            .role(.combobox)
            .label(name)
            .expanded(isOpen)
            .disabled(disabled)
            .inert(disabled)
            .itemsCenter()
            .focusable(!disabled)

        if let currentValue {
            trigger = trigger.a11yValue(currentValue)
        }

        switch appearanceStyle {
        case .inline:
            let font = k.ty.uiMedium.lh(16.0)
            let isHover = controlState == .hover || isOpen
            // select.css: the inline trigger takes the default ring, 2 out, while closed
            // (opencode#64909).
            trigger = isOpen
                ? trigger.noFocusRing()
                : k.focusRingState(trigger, 2.0, 2.0, controlState == .focus)
            trigger = trigger
                .h(24.0)
                .pl(8.0)
                .pr(4.0)
                .py(4.0)
                .gap(4.0)
                .rounded(k.radius.sm)
                .child(text(labelText).key("value").font(font).color(ink).truncate().a11yHidden())
                .child(icon(chevron, size: sm.chevron).key("chevron").color(c.iconMuted).a11yHidden())
            trigger = k.overlayState(trigger, controlState, forcedHover: isHover, live: !disabled)

        case .field:
            let bgColor = (isOpen || controlState == .hover) ? Tok.forBlend(c.hover, over: c.bgBase) : c.bgBase
            trigger = fillTrigger ? trigger.wFull().shrink(1.0) : trigger.w(widthValue)
            trigger = trigger
                .h(28.0)
                .pr(6.0)
                .gap(8.0)
                .rounded(k.radius.md)
                .bg(bgColor)
                .child(
                    row()
                        .key("value")
                        .grow(1.0)
                        .shrink(1.0)
                        .pl(8.0)
                        .a11yHidden()
                        .child(text(labelText).font(k.ty.uiCompact).color(ink).truncate().a11yHidden())
                )
                .child(
                    el()
                        .size(sm.chevronBox, sm.chevronBox)
                        .center()
                        .a11yHidden()
                        .child(icon(chevron, size: sm.chevron).key("chevron").color(c.iconMuted))
                )

            if isInvalid && !disabled {
                trigger = trigger.outline(width: 1.0, offset: -1.0, color: c.danger.fg).noFocusRing()
            } else if controlState == .focus && !isOpen {
                trigger = trigger.outline(width: 1.0, offset: -1.0, color: c.borderFocus).noFocusRing()
            } else {
                let elev = k.elevation.input.isEmpty ? k.elevation.buttonNeutral : k.elevation.input
                trigger = k.elevate(trigger, elev)
                if isOpen {
                    trigger = trigger.noFocusRing()
                } else {
                    trigger = trigger.focusWithinRing(c.borderFocus, width: 1.0, offset: -1.0).focusWithinFlat()
                }
                if controlState == .rest && !isOpen && !disabled {
                    trigger = k.applyHoverMotion(trigger.hover(c.hover))
                }
            }
        }

        if disabled {
            return k.disabledDim(trigger, true)
        }

        let toggleCb = toggleHandler
        let chooseCb = chooseHandler
        let stepClosed = stepClosedEnabled && !isOpen
        let optionLabels = options.map(\.label)
        let current = currentValue
        let selectedIndex = currentValue.flatMap { cur in options.firstIndex { $0.label == cur } } ?? 0

        if let toggleCb {
            trigger = trigger.onClick { s, tx in
                toggleCb(&s, &tx)
            }
        }

        if toggleCb != nil || (stepClosed && chooseCb != nil) {
            trigger = trigger.onKey { s, ev, tx in
                if stepClosed && ev.mods == .none && (ev.key == .arrowDown || ev.key == .arrowUp) {
                    guard let chooseCb else { return false }
                    if let next = Self.stepOption(optionLabels, current: current, down: ev.key == .arrowDown),
                       next != current {
                        chooseCb(&s, next, &tx)
                    }
                    return true
                }
                guard let toggleCb else { return false }
                switch ev.key {
                case .arrowDown, .arrowUp, .space, .enter, .text(" "):
                    toggleCb(&s, &tx)
                    tx.focus("option\(selectedIndex)")
                    return true
                default:
                    return false
                }
            }
        }
        return trigger
    }
}

// MARK: - Dialog (`rune_kit::dialog`)

/// Modal dialog surface trapping focus and supporting click-outside/Escape dismissal
/// (`rune_kit::dialog::Dialog`).
public struct Dialog<State> {
    private let key: String
    private let titleText: String
    private var descriptionText: String?
    private var body: [El<State>] = []
    private var isOpen: Bool = false
    private var outsideDismiss: Bool = true
    private var widthValue: Float = 480.0
    private var fitContent: Bool = false
    private var closeLabelText: String? = nil
    private var isCloseDisabled: Bool = false
    private var showsCloseButton: Bool = true
    private var closeHandler: ((inout State, inout Tx) -> Void)?

    public init(_ key: String, _ title: String) {
        self.key = key
        self.titleText = title
    }

    public func open(_ o: Bool) -> Dialog<State> {
        var copy = self
        copy.isOpen = o
        return copy
    }

    public func description(_ d: String) -> Dialog<State> {
        var copy = self
        copy.descriptionText = d
        return copy
    }

    public func child(_ b: El<State>) -> Dialog<State> {
        var copy = self
        copy.body.append(b)
        return copy
    }

    public func width(_ w: Float) -> Dialog<State> {
        var copy = self
        copy.widthValue = w
        return copy
    }

    public func fit() -> Dialog<State> {
        var copy = self
        copy.fitContent = true
        return copy
    }

    public func clickOutside(_ on: Bool) -> Dialog<State> {
        var copy = self
        copy.outsideDismiss = on
        return copy
    }

    /// Accessible name for the header's close button (`aria-label`). Blank values fall back to the
    /// localized `"Close"` label (`Dialog::close_label`, `#1885`).
    public func closeLabel(_ label: String) -> Dialog<State> {
        var copy = self
        copy.closeLabelText = label
        return copy
    }

    /// Disables dismissal while an action is in flight (`Dialog::close_disabled`, `#1885`).
    public func closeDisabled(_ disabled: Bool = true) -> Dialog<State> {
        var copy = self
        copy.isCloseDisabled = disabled
        return copy
    }

    /// Shows the header's close button (the default). `false` leaves it out while Escape and
    /// outside clicks still request dismissal through `onClose` (`Dialog::close_button`, `#2977`).
    public func closeButton(_ shown: Bool) -> Dialog<State> {
        var copy = self
        copy.showsCloseButton = shown
        return copy
    }

    public func onClose(_ f: @escaping (inout State) -> Void) -> Dialog<State> {
        var copy = self
        copy.closeHandler = { s, _ in f(&s) }
        return copy
    }

    public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Dialog<State> {
        var copy = self
        copy.closeHandler = f
        return copy
    }

    public func build(kit k: Kit, layer: inout [El<State>]) {
        // An open Dialog without `onClose` still opens as a modal closed only by its own controls (`#1771`).
        guard isOpen else { return }

        let dm = k.dialogMetrics()
        let titleFont: TextStyle = dm.title ?? {
            if descriptionText != nil {
                var style = k.ty.uiMedium.lh(20.0)
                style.size = 15.0
                style.letterSpacing = -0.13
                return style
            }
            return k.ty.uiMedium.lh(16.0)
        }()

        // The title wraps, as the description does: a long one (a translation, a file's name) takes
        // a second line instead of running under the close button beside it (`f5c30c557`).
        var titleCol: El<State> = col()
            .grow(1.0)
            .shrink(1.0)
            .gap(4.0)
            .child(text(titleText).font(titleFont).color(k.c.textBase).wrapText().wFull().a11yHidden())

        if let desc = descriptionText {
            titleCol = titleCol.child(
                text(desc).font(k.ty.ui.lh(20.0)).color(k.c.textMuted).wrapText().wFull().a11yHidden()
            )
        }

        var header: El<State> = row()
            .key("header")
            .wFull()
            .p(dm.padding)
            .itemsStart()
            .child(titleCol)

        if showsCloseButton, let closeHandler {
            let resolvedCloseLabel = closeLabelText.flatMap(kitNonblank)
                ?? RuneLabels.shared.label(for: .close)
            var closeBtn: El<State> = IconButton<State>(key: "close", svg: k.glyph.close)
                .variant(.ghost)
                .controlSize(.regular)
                .label(resolvedCloseLabel)
                .disabled(isCloseDisabled)
                .build(k)
                .key("close")
            if !isCloseDisabled {
                closeBtn = closeBtn
                    .autofocus(true)
                    .onClick { s, tx in closeHandler(&s, &tx) }
            }
            closeBtn = closeBtn
                .size(20.0, 20.0)
                .mt(-2.0)
                .mr(-2.0)
            header = header.child(closeBtn)
        }

        var bodyCol: El<State> = col().key("body").wFull().shrink(1.0).minH(0.0)
        for b in body {
            bodyCol = bodyCol.child(b)
        }

        var panel: El<State> = fitContent ? col() : col().h(368.0)
        bodyCol = fitContent ? bodyCol : bodyCol.grow(1.0)

        panel = k.elevate(
            panel
                .key("\(key)-dialog")
                .role(.dialog)
                .label(titleText)
                .wFull()
                .maxW(widthValue)
                .shrink(1.0)
                .minH(0.0)
                .rounded(dm.radius)
                .bg(k.c.layer01)
                .tokenMotion(k.motion.overlay)
                .child(header)
                .child(bodyCol)
                .onPointerDown { _, _, _ in },
            k.elevation.overlay
        )

        if let desc = descriptionText {
            panel = panel.description(desc)
        }

        if let closeHandler, !isCloseDisabled {
            panel = panel
                .modalTx(clickOutside: outsideDismiss, dismiss: closeHandler)
                .onKey { s, ev, tx in
                    if ev.key == .escape {
                        closeHandler(&s, &tx)
                        return true
                    }
                    return false
                }
        } else {
            panel = panel
                .modal(true)
                .modalClickOutside(false)
                .modalTrap(true)
        }

        let scrim: El<State> = el()
            .key("\(key)-scrim")
            .absolute(x: 0.0, y: 0.0)
            .wFull()
            .hFull()
            .bg(k.c.scrim)
            .tokenMotion(k.motion.overlay)
            .a11yHidden()
            .z(45)

        let dialogLayer: El<State> = col()
            .key("\(key)-layer")
            .absolute(x: 0.0, y: 0.0)
            .wFull()
            .hFull()
            .p(16.0)
            .center()
            .child(panel)
            .z(46)

        layer.append(scrim)
        layer.append(dialogLayer)
    }
}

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
}

/// Per-menu visual overrides that propagate into open submenus (`menu/mod.rs::Look`).
internal struct MenuLook: Sendable, Equatable {
    var padding: Float? = nil
    var separatorSpacing: (above: Float, below: Float)? = nil
    var border: Float? = nil
    var backdropBlur: Float? = nil
    var surfaceFill: Color? = nil

    static func == (lhs: MenuLook, rhs: MenuLook) -> Bool {
        lhs.padding == rhs.padding &&
        lhs.separatorSpacing?.above == rhs.separatorSpacing?.above &&
        lhs.separatorSpacing?.below == rhs.separatorSpacing?.below &&
        lhs.border == rhs.border &&
        lhs.backdropBlur == rhs.backdropBlur &&
        lhs.surfaceFill == rhs.surfaceFill
    }
}

/// Propagated style bundle for `Menu` and its nested submenus.
internal struct MenuStyleConfig: Sendable {
    var standard: Bool
    var look: MenuLook
    /// Trailing 16 pt accessory columns every row in this menu reserves (`MenuStyle::trailing_slots`, `2be4ff582`).
    var trailingSlots: UInt8 = 0
}

/// Width and height of each trailing accessory column (check indicator or submenu chevron)
/// (`menu/item.rs::TRAILING_SLOT`, `2be4ff582`).
internal let menuTrailingSlot: Float = 16.0

/// Hover-delay coordinator shared across rows of one menu when any row has a controlled submenu.
internal struct MenuRowHover<State> {
    let index: Int
    let openClosers: [(index: Int, close: (inout State) -> Void)]
}

private let menuSubmenuHoverDelay: Float = 0.2

private func menuSubmenuArrows(_ tx: Tx) -> (open: Key, close: Key) {
    tx.keyDirection() == .rtl ? (.arrowLeft, .arrowRight) : (.arrowRight, .arrowLeft)
}

private func collectOpenSubmenuClosers<State>(
    _ entries: [MenuBarEntry<State>],
    out: inout [(inout State) -> Void]
) {
    for entry in entries {
        if case .item(let item) = entry,
           let (subEntries, isOpen) = item.submenuData, isOpen {
            if let toggle = item.submenuToggleHandler {
                out.append { s in toggle(&s, false) }
            }
            collectOpenSubmenuClosers(subEntries, out: &out)
        }
    }
}

/// One row item in `Menu` (`rune_kit::overlays::menu::item::MenuItem`).
public struct MenuItem<State> {
    private var explicitKey: String?
    private let labelText: String
    private var a11yLabelText: String?
    private var iconSVG: SVGIcon?
    private var leadEl: El<State>?
    private var shortcutText: String?
    private var badgeText: String?
    private var descriptionText: String?
    private var isDanger: Bool = false
    private var checkedState: Bool?
    internal var submenuData: (entries: [MenuBarEntry<State>], open: Bool)?
    private var submenuPlacementValue: Placement = .rightStart
    private var submenuMinWidthValue: Float = 160.0
    internal var submenuToggleHandler: ((inout State, Bool) -> Void)?
    private var itemState: ControlVisualState = .rest
    private var selectHandlers: [(inout State, inout Tx) -> Void] = []

    public init(_ label: String) {
        self.labelText = label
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
    internal var trailingSlots: UInt8 {
        (checkedState != nil ? 1 : 0) + (submenuData != nil ? 1 : 0)
    }

    fileprivate func build(
        kit k: Kit,
        style: MenuStyleConfig,
        fallbackKey: String,
        rowHover: MenuRowHover<State>?,
        treeClosers: [(inout State) -> Void],
        layer: inout [El<State>],
        cx: Cx<State>?
    ) -> El<State> {
        let standard = style.standard
        let look = style.look
        let trailingSlots = style.trailingSlots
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
            content = content.child(Rune.icon(svg, size: 14.0).key("icon").color(iconColor).a11yHidden())
        }

        let labelEl: El<State> = text(labelText).key("label").font(font).color(ink).truncate().a11yHidden()
        if let d = descriptionText {
            let dFont = standard ? k.ty.textXsmall : k.ty.small
            let dColor = standard ? weak : c.textFaint
            content = content.child(
                col()
                    .key("text")
                    .shrink(1.0)
                    .minW(0.0)
                    .gap(2.0)
                    .child(labelEl)
                    .child(text(d).key("description").font(dFont).color(dColor).truncate().a11yHidden())
            )
        } else {
            content = content.child(labelEl)
        }

        var e: El<State> = row()
            .key(key)
            .role(checkedState != nil ? .menuItemCheckbox : .menuItem)
            .label(a11yName)
            .rounded(standard ? k.radius.sm : rowM.radius)
            .gap(8.0)
            .itemsCenter()

        if let on = checkedState {
            e = e.checked(on).itemSelected(on)
        }
        if let d = descriptionText, let b = badgeText {
            e = e.description("\(d), \(b)")
        } else if let d = descriptionText ?? badgeText {
            e = e.description(d)
        }
        if let s = shortcutText {
            e = e.shortcutHint(s)
        }
        if let sub = submenuData {
            e = e.expanded(sub.open)
        }

        switch (standard, descriptionText != nil) {
        case (true, _):
            e = e.px(8.0).py(4.0)
        case (false, false):
            e = e.h(rowM.height).pl(12.0).pr(6.0)
        case (false, true):
            e = e.minH(rowM.height).py(6.0).pl(12.0).pr(6.0)
        }

        if highlighted {
            e = e.bg(hoverColor)
        } else if !disabled {
            e = e.focusHighlight(hoverColor)
        }

        let hasChecked = checkedState != nil
        let hasSub = submenuData != nil
        e = e.child(content)

        if shortcutText != nil || badgeText != nil || hasChecked || hasSub || trailingSlots > 0 {
            e = e.child(spacer().a11yHidden())
        }

        if let s = shortcutText {
            let st = k.ty.smallMedium.lh(11.0)
            e = e.child(text(s).key("shortcut").font(st).color(c.textFaint).dir(.ltr).a11yHidden())
        }
        if let b = badgeText {
            e = e.child(
                row()
                    .key("badge")
                    .h(16.0)
                    .px(4.0)
                    .center()
                    .rounded(2.0)
                    .bg(c.layer02)
                    .border(0.5, c.borderBase)
                    .a11yHidden()
                    .child(text(b).font(k.ty.smallMedium.lh(11.0)).color(c.textMuted))
            )
        }
        if let on = checkedState {
            let mark: El<State> = Rune.icon(k.glyph.checkSmall, size: 14.0)
                .color(standard ? stdIcon : c.iconBase)
                .opacity(on ? 1.0 : 0.0)
            e = e.child(el().key("indicator").size(menuTrailingSlot, menuTrailingSlot).center().a11yHidden().child(mark))
        } else if trailingSlots >= 2 {
            e = e.child(el().key("indicator-slot").size(menuTrailingSlot, menuTrailingSlot).a11yHidden())
        }

        let activeSubToggle: ((inout State, Bool) -> Void)? =
            (submenuData != nil && !disabled) ? submenuToggleHandler : nil

        if let rowHover {
            let ownOpen: ((inout State, Bool) -> Void)? = subOpen ? nil : activeSubToggle
            let myIndex = rowHover.index
            let siblingClosers = rowHover.openClosers
            e = e
                .hoverDelays(enter: menuSubmenuHoverDelay, leave: 0.0)
                .onHoverChange { s, inside, _ in
                    guard inside else { return }
                    for (idx, close) in siblingClosers where idx != myIndex {
                        close(&s)
                    }
                    ownOpen?(&s, true)
                }
        }

        if let (entries, isSubOpen) = submenuData {
            let chevron: El<State> = Rune.icon(k.glyph.caretRight, size: menuTrailingSlot)
                .key("chevron")
                .a11yHidden()
                .mirrorInRtl(true)
                .color(standard ? stdIcon : c.textFaint)
            e = e.child(el().size(menuTrailingSlot, menuTrailingSlot).center().child(chevron).a11yHidden())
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
                for subEntry in entries {
                    switch subEntry {
                    case .item(let subItem): subMenu = subMenu.item(subItem)
                    case .separator: subMenu = subMenu.separator()
                    case .label(let l): subMenu = subMenu.groupLabel(l)
                    }
                }
                var deeper: [El<State>] = []
                var surface = subMenu.buildSurface(kit: k, treeClosers: treeClosers, layer: &deeper, cx: cx)
                if let toggle = activeSubToggle {
                    let rowKey = key
                    surface = surface.onKey { s, ev, tx in
                        let closeArrow = menuSubmenuArrows(tx).close
                        guard ev.mods == .none && (ev.key == closeArrow || ev.key == .escape) else {
                            return false
                        }
                        toggle(&s, false)
                        tx.focus(rowKey, focusVisible: true)
                        return true
                    }
                }
                layer.append(
                    PopoverAnchor.anchored(
                        k,
                        surface,
                        anchor: key,
                        placement: submenuPlacementValue,
                        gap: 0.0,
                        window: cx?.viewport
                    ).z(62)
                )
                layer.append(contentsOf: deeper)
            }
        } else if trailingSlots >= 2 {
            e = e.child(el().key("chevron-slot").size(menuTrailingSlot, menuTrailingSlot).a11yHidden())
        } else if trailingSlots == 1 && !hasChecked {
            e = e.child(el().key("trailing-slot").size(menuTrailingSlot, menuTrailingSlot).a11yHidden())
        }

        e = k.disabledDim(e, disabled && !standard)
        e = e
            .focusable(!disabled)
            .focusSelected(checkedState == true)
            .disabled(disabled)

        if !disabled {
            let effectiveClosers: [(inout State) -> Void] = checkedState != nil ? [] : treeClosers
            let handlers = selectHandlers
            if !handlers.isEmpty {
                e = e.onClick { s, tx in
                    for close in effectiveClosers { close(&s) }
                    for h in handlers { h(&s, &tx) }
                }
            }
            let subMenuKey = "\(key)-sub-menu"
            if activeSubToggle != nil || !handlers.isEmpty {
                e = e.onKey { s, ev, tx in
                    if let toggle = activeSubToggle, ev.mods == .none {
                        let openArrow = menuSubmenuArrows(tx).open
                        if ev.key == openArrow || ev.key == .enter || ev.key == .space || ev.key == .text(" ") {
                            if !subOpen {
                                toggle(&s, true)
                            }
                            tx.focusWhenShown(subMenuKey, ring: true)
                            return true
                        }
                    }
                    if !handlers.isEmpty && (ev.key == .enter || ev.key == .space || ev.key == .text(" ")) {
                        for close in effectiveClosers { close(&s) }
                        for h in handlers { h(&s, &tx) }
                        return true
                    }
                    return false
                }
            }
        }
        return e
    }
}

/// Dropdown / context menu (`rune_kit::overlays::menu::Menu`).
public struct Menu<State> {
    private let key: String
    private var a11yLabelText: String?
    private var triggerEl: El<State>?
    private var entries: [MenuBarEntry<State>] = []
    private var isOpen: Bool = false
    private var isStandard: Bool = false
    private var placementValue: Placement = .bottomStart
    private var gutterValue: Float = 6.0
    private var minWidthValue: Float = 160.0
    private var atPoint: (Float, Float)?
    private var anchorRectValue: [Float]?
    private var focusReturnOverride: String?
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
        copy.minWidthValue = 128.0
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
        copy.minWidthValue = w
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

    internal func withFocusReturn(_ key: String) -> Menu<State> {
        var copy = self
        copy.focusReturnOverride = key
        return copy
    }

    fileprivate func buildSurface(
        kit k: Kit,
        treeClosers: [(inout State) -> Void],
        layer: inout [El<State>],
        cx: Cx<State>?
    ) -> El<State> {
        let c = k.c
        let mm = k.menuMetrics()
        let rowM = k.popupRowMetrics()
        let weakBorder = c.borderWeak.a > 0 ? c.borderWeak : c.borderMuted
        let weakText = c.textWeak.a > 0 ? c.textWeak : c.textMuted
        let stdBorder = c.stdBorder.a > 0 ? c.stdBorder : c.borderBase

        var frame: El<State> = col()
            .key("\(key)-menu")
            .role(.menu)
            .focusGroup(true)
            .minW(minWidthValue)
            .itemsStretch()
        if let a11yLabelText {
            frame = frame.label(a11yLabelText)
        }

        let borderW = look.border ?? (isStandard ? mm.standardInnerBorder : 0.0)
        let baseFill = isStandard ? c.surfaceRaised : c.layer01
        frame = k.applyPopupSurface(
            frame.rounded(k.radiusMd()),
            baseFill: baseFill,
            overrideSigma: look.backdropBlur,
            overrideFill: look.surfaceFill
        )
        if borderW > 0.0 {
            frame = frame.border(borderW, k.alpha(stdBorder, 0.5))
        }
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
        var openClosers: [(index: Int, close: (inout State) -> Void)] = []
        for (i, entry) in entries.enumerated() {
            if case .item(let item) = entry,
               let (_, isSubOpen) = item.submenuData,
               let toggle = item.submenuToggleHandler {
                hasControlledSubmenu = true
                if isSubOpen {
                    openClosers.append((i, { s in toggle(&s, false) }))
                }
            }
        }

        // Reserve a trailing 16 pt accessory column on every row whenever any item in this
        // menu has a check indicator or submenu chevron, so shortcuts end on one vertical edge
        // across plain, checkable and submenu rows (two columns if any single item has both).
        let trailingSlots: UInt8 = entries.compactMap { entry -> UInt8? in
            if case .item(let item) = entry { return item.trailingSlots }
            return nil
        }.max() ?? 0
        let styleConfig = MenuStyleConfig(standard: isStandard, look: look, trailingSlots: trailingSlots)
        var list: El<State> = col().key("rows").itemsStretch().p(pad)
        for (i, entry) in entries.enumerated() {
            switch entry {
            case .item(let item):
                let rowHover: MenuRowHover<State>? = hasControlledSubmenu
                    ? MenuRowHover(index: i, openClosers: openClosers)
                    : nil
                list = list.child(
                    item.build(
                        kit: k,
                        style: styleConfig,
                        fallbackKey: "\(key)-item\(i)",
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
        return frame.child(PopoverAnchor.fitScrollBar(k, key: key, list))
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let anchorKey = "\(key)-trigger"
        let defaultReturn = triggerEl?.keyId ?? anchorKey
        let returnTo = focusReturnOverride ?? defaultReturn
        let isPointer = isContext || atPoint != nil
        let menuKey = "\(key)-menu"

        var triggerWrap: El<State> = row().key(anchorKey)
        if let t = triggerEl {
            triggerWrap = triggerWrap.child(
                isPointer ? t : t.expanded(isOpen).hasPopup(.menu).controls(menuKey)
            )
        }
        guard isOpen else {
            return triggerWrap
        }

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

        var treeClosers: [(inout State) -> Void] = []
        collectOpenSubmenuClosers(entries, out: &treeClosers)

        var subs: [El<State>] = []
        var surface = buildSurface(kit: k, treeClosers: treeClosers, layer: &subs, cx: cx)
            .focusReturn(returnTo)
            .onPointerDown { _, _, _ in }

        let dismissPair: (scrim: El<State>, modal: (El<State>) -> El<State>)?
        if let closeHandler {
            let closers = treeClosers
            let wrappedClose: (inout State, inout Tx) -> Void = { s, tx in
                for close in closers { close(&s) }
                closeHandler(&s, &tx)
                tx.focus(returnTo)
            }
            dismissPair = PopoverAnchor.dismissalTx(key: "\(key)-scrim", close: wrappedClose)
            surface = surface.onKey { s, ev, tx in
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
        layer.append(contentsOf: subs)
        return triggerWrap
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
        let itemFont = TextStyle(size: 14.0, weight: 500.0).lh(21.0)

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
                .font(TextStyle(size: 14.0, weight: 400.0).lh(20.0))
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
                        .child(icon(k.glyph.search, size: 16.0).color(stdIcon))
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
                    .child(text(emptyText).font(TextStyle(size: 14.0, weight: 400.0).lh(21.0)).color(weak))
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
                r = r.child(icon(k.glyph.checkSmall, size: 16.0).color(stdIcon).a11yHidden())
            }
            if isAct {
                r = r.bg(raisedHover)
                if let ai = activeIconSVG {
                    r = r.child(icon(ai, size: 16.0).color(stdIcon).a11yHidden())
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
                    .onClick { s, tx in handler(&s, &tx) }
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
