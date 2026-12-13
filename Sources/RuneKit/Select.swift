import Rune

/// Borderless inline trigger or full field with background and outline.
public enum SelectAppearance: String, Sendable, Hashable {
    case inline
    case field
}

private struct SelectTriggerMetrics {
    let height: Float
    let left: Float
    let right: Float
    let vertical: Float
    let gap: Float
    let radius: Float
    let font: TextStyle
    let icon: Float
    let chevron: Float
    let chevronBox: Float

    init(_ k: Kit, _ appearance: SelectAppearance, _ size: ControlSize?) {
        let sizeClass = size ?? (appearance == .inline ? .regular : .large)
        let sm = k.selectMetrics()
        height = size.map { kitNonNeg(k.buttonMetrics($0).height) }
            ?? k.textSize(appearance == .inline ? 24 : 28)
        switch sizeClass {
        case .mini:
            icon = k.textSize(10)
            chevron = min(sm.chevron, k.textSize(12))
            chevronBox = min(sm.chevronBox, k.textSize(14))
        case .small, .sm:
            icon = k.textSize(12)
            chevron = min(sm.chevron, k.textSize(14))
            chevronBox = min(sm.chevronBox, k.textSize(16))
        case .regular, .md, .large, .lg, .extraLarge:
            icon = k.textSize(sizeClass == .extraLarge ? 16 : 14)
            chevron = sm.chevron
            chevronBox = sm.chevronBox
        }
        let settings: (Float, Float, Float, Float, Float, TextStyle)
        switch (appearance, sizeClass) {
        case (_, .mini):
            var tiny = appearance == .inline ? k.ty.smallMedium : k.ty.small
            tiny.size = k.textSize(9)
            tiny.lineHeight = k.textSize(12)
            settings = appearance == .inline ? (4, 2, 0, 2, k.radius.sm, tiny) : (5, 3, 0, 4, k.radius.sm, tiny)
        case (.inline, .small), (.inline, .sm): settings = (6, 3, 2, 3, k.radius.sm, k.ty.smallMedium)
        case (.inline, .regular), (.inline, .md):
            settings = (8, 4, 4, 4, k.radius.sm, k.ty.uiMedium.lh(k.textSize(16)))
        case (.inline, .large), (.inline, .lg): settings = (10, 6, 4, 6, k.radius.md, k.ty.uiMedium)
        case (.inline, .extraLarge): settings = (12, 8, 6, 6, k.radius.lg, k.ty.bodyMedium)
        case (.field, .small), (.field, .sm): settings = (6, 4, 0, 6, k.radius.sm, k.ty.small)
        case (.field, .regular), (.field, .md): settings = (8, 5, 0, 6, k.radius.md, k.ty.uiCompact)
        case (.field, .large), (.field, .lg): settings = (8, 6, 0, 8, k.radius.md, k.ty.uiCompact)
        case (.field, .extraLarge): settings = (12, 8, 0, 10, k.radius.lg, k.ty.body)
        }
        (left, right, vertical, gap, radius, font) = settings
    }
}

/// A styled, scrollable listbox. String-based options use their indices as
/// element keys. Use options with stable IDs to retain identity across edits.
public struct Select<State> {
    /// Six full rows plus part of the next row indicate scrollable overflow.
    public static func listboxMaxHeight(rowHeight: Float) -> Float {
        4 + 6 * (rowHeight + 2) + max(0, rowHeight - 6)
    }
    public static var listboxMaxHeight: Float { listboxMaxHeight(rowHeight: 28) }

    private var select: Headless.Select<State>
    private var width: Float = 280
    private var fill = false
    private var menu = MenuWidth()
    private var glyph: SVGIcon?
    private var leading: El<State>?
    private var trailing: El<State>?
    private var optionLeading: ((SelectOptionState) -> El<State>?)?
    private var invalid = false
    private var state = ControlVisualState.rest
    private var appearance = SelectAppearance.inline
    private var size: ControlSize?
    private var blur: Float?
    private var surfaceFill: Color?
    private var optionMaxHeight: Float?
    private var triggerHelp: String?

    private init(_ key: String, items: [SelectOption], keyed: Bool) {
        select = Headless.Select(key).options(items).placement(.bottomEnd).gap(2)
            .keyOptionsByIndex(!keyed).matchCurrentByID(keyed).emitActiveDescendant(false)
    }

    public init(_ key: String, options: [String]) {
        self.init(key, items: options.map { SelectOption($0, $0) }, keyed: false)
    }

    public static func grouped(_ key: String, options: [(String, String)]) -> Self {
        Self(key, items: options.map { SelectOption($0.1, $0.1).group($0.0) }, keyed: false)
    }

    public static func options(_ key: String, _ items: some Sequence<SelectOption>) -> Self {
        Self(key, items: Array(items), keyed: true)
    }

    private func with(_ update: (inout Self) -> Void) -> Self {
        var copy = self
        update(&copy)
        return copy
    }
    private func configure(_ update: (Headless.Select<State>) -> Headless.Select<State>) -> Self {
        with { $0.select = update($0.select) }
    }

    public func details(_ details: [String?]) -> Self { configure { $0.details(details) } }
    public func current(_ id: String?) -> Self { configure { $0.current(id) } }
    public func currentLabel(_ label: String?) -> Self { configure { $0.currentLabel(label) } }
    public func placeholder(_ placeholder: String) -> Self { configure { $0.placeholder(placeholder) } }
    public func label(_ label: String) -> Self { configure { $0.label(label) } }
    public func highlighted(_ id: String?) -> Self { configure { $0.highlighted(id) } }
    public func stepClosed(_ flag: Bool = true) -> Self { configure { $0.stepClosed(flag) } }
    public func placement(_ placement: Placement) -> Self { configure { $0.placement(placement) } }
    public func boundary(_ key: String) -> Self { configure { $0.boundary(key) } }
    public func gap(_ points: Float) -> Self { configure { $0.gap(points) } }

    /// Limit the listbox height in points. Invalid limits restore the theme's row-based cap.
    public func maxHeight(_ points: Float) -> Self {
        with { $0.optionMaxHeight = points.isFinite && points > 0 ? points : nil }
    }

    /// Add help to the trigger, leaving the listbox and options undescribed.
    public func help(_ text: String) -> Self { with { $0.triggerHelp = kitNonblank(text) } }
    public func open(_ open: Bool = true) -> Self { configure { $0.open(open) } }
    public func openState(_ state: SelectState, _ keyPath: WritableKeyPath<State, SelectState>) -> Self {
        configure { $0.openState(state, keyPath) }
    }
    public func openStateLens(_ state: SelectState, _ lens: Headless.Lens<SelectState>) -> Self {
        configure { $0.openStateLens(state, lens) }
    }
    public func modalWheelOutside(_ enabled: Bool) -> Self { configure { $0.modalWheelOutside(enabled) } }
    public func onToggle(_ action: @escaping (inout State) -> Void) -> Self { configure { $0.onToggle(action) } }
    public func onToggleTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        configure { $0.onToggleTx(action) }
    }
    public func onClose(_ action: @escaping (inout State) -> Void) -> Self { configure { $0.onClose(action) } }
    public func onCloseTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
        configure { $0.onCloseTx(action) }
    }
    public func onChoose(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        configure { $0.onChoose(action) }
    }

    public func width(_ width: Float) -> Self { with { $0.width = width } }
    public func fill(_ flag: Bool = true) -> Self { with { $0.fill = flag } }
    public func menuWidth(_ width: Float) -> Self { with { $0.menu.setFixed(width) } }
    public func menuMinWidth(_ width: Float) -> Self { with { $0.menu.setMinimum(width) } }
    public func matchTriggerWidth(_ enabled: Bool = true) -> Self { with { $0.menu.matchTrigger = enabled } }
    public func icon(_ glyph: SVGIcon) -> Self { with { $0.glyph = glyph } }
    public func leading(_ node: El<State>) -> Self { with { $0.leading = node } }
    public func trailing(_ node: El<State>) -> Self { with { $0.trailing = node } }

    /// Render a decorative icon or swatch per visible option. Returning nil
    /// keeps the plain row geometry, with no reserved slot or extra gap.
    public func optionLeading(_ render: @escaping (SelectOptionState) -> El<State>?) -> Self {
        with { $0.optionLeading = render }
    }
    public func invalid(_ flag: Bool = true) -> Self { with { $0.invalid = flag } }
    public func state(_ state: ControlVisualState) -> Self { with { $0.state = state } }
    public func disabled(_ flag: Bool = true) -> Self { flag ? state(.disabled) : self }
    public func controlSize(_ size: ControlSize) -> Self { with { $0.size = size } }
    public func appearance(_ appearance: SelectAppearance) -> Self { with { $0.appearance = appearance } }
    public func backdropBlur(_ sigma: Float) -> Self { with { $0.blur = overlayNonNeg(sigma) } }
    public func surfaceFill(_ color: Color) -> Self { with { $0.surfaceFill = color } }

    /// Just the visual trigger and its behavior. Useful as a custom trigger
    /// for a different popup that supplies its own accessibility relationships.
    public func trigger(kit k: Kit) -> El<State> {
        select.disabled(state == .disabled).hasPopup(false).trigger(field(k)).buildTrigger()
    }

    public func buildTrigger(_ k: Kit) -> El<State> {
        select.disabled(state == .disabled).trigger(field(k)).buildTrigger()
    }

    public func buildTrigger(kit k: Kit) -> El<State> { buildTrigger(k) }
    public func buildOverlay(_ k: Kit, _ layer: inout [El<State>]) { buildOverlay(kit: k, layer: &layer) }

    public func buildOverlay(kit k: Kit, layer: inout [El<State>]) {
        guard select.isOpen, state != .disabled else { return }
        let key = select.key
        let rowMetrics = k.popupRowMetrics()
        let list: El<State> = col().maxH(optionMaxHeight ?? Self.listboxMaxHeight(rowHeight: rowMetrics.height)).minH(0).shrink(1)
        let box = menu.listbox(list, anchor: triggerKey(key)).rounded(k.radiusMd())
        let surface = k.elevate(k.applyPopupSurface(
            box, baseFill: k.c.layer01, overrideSigma: blur, overrideFill: surfaceFill
        ), k.elevation.floating)
        let fade = Transition.asymmetric(insertion: .identity, removal: .opacity)
            .springs(SpringPair(enter: MotionTokens.INSTANT, exit: Spring(duration: 0.25, bounce: 0)))
        let first = layer.count
        select.surface(surface).rowsContainer(col().key("rows").p(4).itemsStretch())
            .renderGroup { index, group in
                row().key("group\(index)").h(rowMetrics.height).px(12).itemsCenter()
                    .child(text(group).font(k.ty.smallMedium).color(k.c.textFaint))
            }
            .renderOption { [optionLeading] option in
                let mark: El<State> = Rune.icon(k.glyph.checkSmall, size: k.textSize(14))
                    .color(k.c.iconBase).opacity(option.selected ? 1 : 0)
                let side = k.textSize(16)
                var item: El<State> = row().h(rowMetrics.height).pl(12).pr(6).gap(8)
                    .itemsCenter().rounded(rowMetrics.radius).itemSelected(option.selected)
                    .mt(option.index > 0 && !option.afterGroupHeader ? 2 : 0)
                if let leading = optionLeading?(option) {
                    item = item.child(row().key("leading").itemsCenter().a11yHidden().child(leading))
                }
                item = item.child(text(option.label).key("label").font(k.ty.uiCompact)
                        .color(k.c.textBase).shrink(1).truncate().a11yHidden())
                    .child(spacer().a11yHidden())
                    .child(el().key("indicator").size(side, side).center().a11yHidden().child(mark))
                if option.selected && !option.highlighted, let fill = rowMetrics.selectedFill {
                    item = item.bg(fill)
                }
                if option.disabled { return item.layerOpacity(0.5) }
                item = option.highlighted ? item.bg(k.c.hover) : item.focusHighlight(k.c.hover)
                return item
            }
            .wrapAnchored { panel in
                panel.transition(fade).instantChanges().motionIntent(.cut).tokenMotion(k.motion.overlay)
            }
            .buildOverlayWith(&layer) { PopoverAnchor.fitScrollBar(k, key: key, $0) }
        // Preserve the established RuneKit overlay ordering when a select
        // lives inside a dialog and its portal is built first.
        for index in first..<layer.count { layer[index] = layer[index].z(index == layer.count - 1 ? 61 : 60) }
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) -> El<State> {
        let node = buildTrigger(k)
        buildOverlay(kit: k, layer: &layer)
        return node
    }

    private func field(_ k: Kit) -> El<State> {
        let c = k.c
        let disabled = state == .disabled
        let open = select.isOpen
        let red = invalid && !disabled && k.invalidText
        let current = select.resolveCurrentLabel()
        let label = current ?? select.placeholderText
        let ink = red ? c.danger.fg : (current == nil ? k.fieldPlaceholderColor() : c.textBase)
        let iconInk = red ? c.danger.fg : (current == nil ? c.iconMuted : c.iconBase)
        let metrics = SelectTriggerMetrics(k, appearance, size)
        let chevron: El<State> = Rune.icon(open ? k.glyph.chevronUp : k.glyph.chevronDown, size: metrics.chevron)
            .key("chevron").color(c.iconMuted).a11yHidden()
        var trigger: El<State> = row().itemsCenter()
            .h(metrics.height).pl(metrics.left).pr(metrics.right)
            .gap(metrics.gap).rounded(metrics.radius)
        if let leading { trigger = trigger.child(row().key("leading").itemsCenter().a11yHidden().child(leading)) }
        if let glyph { trigger = trigger.child(Rune.icon(glyph, size: metrics.icon).key("icon").color(iconInk).a11yHidden()) }
        let value: El<State> = text(label).font(metrics.font).color(ink).truncate().a11yHidden()
        if appearance == .inline {
            trigger = trigger.py(metrics.vertical).child(value.key("value"))
        } else {
            trigger = trigger.child(row().key("value").grow(1).shrink(1).a11yHidden().child(value))
        }
        if let trailing { trigger = trigger.child(row().key("trailing").itemsCenter().a11yHidden().child(trailing)) }
        switch appearance {
        case .inline:
            trigger = open ? trigger.noFocusRing() : k.focusRingState(trigger, 2, 2, state == .focus)
            trigger = k.overlayState(trigger.child(chevron), state, forcedHover: state == .hover || open, live: !disabled)
        case .field:
            trigger = fill ? trigger.wFull().shrink(1) : trigger.w(width)
            let bg = (open || state == .hover) ? kitOver(c.hover, c.bgBase) : c.bgBase
            trigger = trigger.bg(bg).child(el().size(metrics.chevronBox, metrics.chevronBox)
                .center().a11yHidden().child(chevron))
            if invalid && !disabled {
                trigger = trigger.outline(width: 1, offset: -1, color: c.danger.fg).noFocusRing()
            } else if state == .focus && !open {
                trigger = trigger.outline(width: 1, offset: -1, color: c.borderFocus).noFocusRing()
            } else {
                trigger = k.elevate(trigger, k.elevation.effectiveInput())
                trigger = open ? trigger.noFocusRing()
                    : trigger.focusWithinRing(c.borderFocus, width: 1, offset: -1).focusWithinFlat()
                if state == .rest && !open { trigger = k.applyHoverMotion(trigger.hover(c.hover)) }
            }
        }
        trigger = k.disabledDim(trigger, disabled)
        if let triggerHelp { trigger = trigger.help(triggerHelp) }
        return trigger
    }
}
