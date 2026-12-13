import Rune

private struct ListRowMetrics {
    let minHeight: Float
    let px: Float
    let py: Float
    let gap: Float
    let textGap: Float
    let trailingGap: Float
    let chevron: Float
    let radius: Float
    let title: TextStyle
    let description: TextStyle

    init(_ k: Kit, _ size: ControlSize) {
        let box: (height: Float, x: Float, y: Float, gap: Float, text: Float, trail: Float, icon: Float)
        switch size {
        case .mini:
            box = (24, 6, 3, 6, 1, 4, 12)
            radius = k.radiusSm()
            title = k.ty.smallMedium
            description = k.ty.small
        case .small, .sm:
            box = (28, 8, 4, 8, 1, 6, 12)
            radius = k.radiusSm()
            title = k.ty.smallMedium.lh(k.textSize(16))
            description = k.caption()
        case .regular, .md:
            box = (36, 10, 6, 10, 2, 8, 14)
            radius = k.radiusMd()
            title = k.ty.uiMedium
            description = k.caption()
        case .large, .lg:
            box = (44, 12, 8, 12, 2, 8, 16)
            radius = k.radiusMd()
            title = k.ty.bodyMedium
            description = k.ty.textXsmall
        case .extraLarge:
            box = (52, 14, 10, 12, 3, 10, 16)
            radius = k.radiusMd()
            title = k.ty.bodyMedium
            description = k.ty.ui
        }
        minHeight = k.textSize(box.height)
        px = box.x
        py = box.y
        gap = box.gap
        textGap = box.text
        trailingGap = box.trail
        chevron = k.textSize(box.icon)
    }
}

/// A settings or navigation row. Decorative accessories participate in the trigger's
/// hit area. Interactive trailing controls get a separate sibling and focus target.
public struct ListRow<State> {
    private var keyValue: String?
    private var title: String
    private var renderTitle: ((TextStyle, Color) -> El<State>)?
    private var subtitle: String?
    private var leadingItems: [El<State>] = []
    private var accessories: [El<State>] = []
    private var hasChevron = false
    private var trailingItems: [El<State>] = []
    private var size: ControlSize = .regular
    private var isSelected = false
    private var visualState: ControlVisualState = .rest
    private var actions = Acts<State>()

    public init(_ title: String) { self.title = title }
    public func key(_ key: String) -> Self { var c = self; c.keyValue = kitNonblank(key); return c }
    public func description(_ text: String) -> Self { var c = self; c.subtitle = kitNonblank(text); return c }
    public func titleWith(_ render: @escaping (TextStyle, Color) -> El<State>) -> Self {
        var c = self; c.renderTitle = render; return c
    }
    public func leading(_ element: El<State>) -> Self { var c = self; c.leadingItems.append(element); return c }
    public func trailingAccessory(_ element: El<State>) -> Self { var c = self; c.accessories.append(element); return c }
    public func chevron(_ on: Bool = true) -> Self { var c = self; c.hasChevron = on; return c }
    public func trailing(_ element: El<State>) -> Self { var c = self; c.trailingItems.append(element); return c }
    public func controlSize(_ value: ControlSize) -> Self { var c = self; c.size = value; return c }
    public func selected(_ on: Bool = true) -> Self { var c = self; c.isSelected = on; return c }
    public func state(_ state: ControlVisualState) -> Self { var c = self; c.visualState = state; return c }
    public func disabled(_ on: Bool = true) -> Self {
        state(on ? .disabled : visualState == .disabled ? .rest : visualState)
    }
    public func onPress(_ f: @escaping (inout State) -> Void) -> Self {
        var c = self; c.actions.press(f); return c
    }
    public func onPress(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self; c.actions.pressTx(f); return c
    }
    public func onPress(_ handler: TxHandler) -> Self {
        var c = self; c.actions.pressHandler(handler); return c
    }
    public func onPressTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onPress(f) }

    public func build(_ k: Kit) -> El<State> {
        let m = ListRowMetrics(k, size)
        let interactive = !actions.isEmpty
        let enabled = visualState != .disabled
        let split = interactive && !trailingItems.isEmpty
        let label = kitNonblank(title)
        let titleEl = renderTitle?(m.title, k.c.textBase)
            ?? text(title).key("title").font(m.title).color(k.c.textBase).ellipsis().wFull()
        var content: El<State> = col().key("content").grow(1).shrink(1).minW(0)
            .gap(m.textGap).a11yHidden().child(titleEl)
        if let subtitle {
            content = content.child(text(subtitle).key("description").font(m.description)
                .color(k.c.textMuted).wrap(.wrap).wFull())
        }

        var main: El<State> = row().minH(m.minHeight).px(m.px).py(m.py).gap(m.gap).centerY()
            .rounded(m.radius).disabled(!enabled)
        if split {
            main = main.key("trigger").role(.button).grow(1).shrink(1).minW(0)
        } else {
            main = main.wFull().role(.listItem).focusSelected(isSelected).itemSelected(isSelected)
        }
        if let label { main = main.label(label) }
        if let subtitle { main = main.description(subtitle) }
        if interactive {
            main = main.focusable(enabled)
            if enabled { main = main.pressOnReturn() }
            main = k.focusRingState(main, 2, -2, visualState == .focus && enabled)
        }
        if isSelected && !split {
            main = k.surfaceState(main, visualState, base: k.c.pressed, hover: k.c.hover, pressed: k.c.pressed,
                                  interactive: interactive && enabled)
        } else {
            main = k.overlayState(main, visualState, forcedHover: visualState == .hover, live: interactive && enabled)
        }
        if !leadingItems.isEmpty {
            main = main.child(row().key("leading").gap(m.gap).centerY().a11yHidden().children(leadingItems))
        }
        main = main.child(content)
        var adornments = accessories
        if hasChevron {
            adornments.append(icon(k.glyph.caretRight, size: m.chevron).key("chevron")
                .color(k.c.iconMuted).mirrorInRtl())
        }
        if !adornments.isEmpty {
            main = main.child(row().key("trailing-accessory").gap(m.trailingGap)
                .centerY().a11yHidden().children(adornments))
        }
        let trailing: El<State> = row().key("trailing").gap(m.trailingGap).centerY().children(trailingItems)
        if !split && !trailingItems.isEmpty { main = main.child(trailing) }
        main = actions.apply(k.disabledDim(main, !enabled), enabled: enabled)
        var root = main
        if split {
            root = row().role(.listItem).wFull().minH(m.minHeight).itemsStretch().rounded(m.radius)
                .focusSelected(isSelected).itemSelected(isSelected).child(main).child(trailing.px(m.px).py(m.py))
            if isSelected {
                if let label { root = root.label(label) }
                root = root.bg(enabled ? k.c.pressed : k.c.pressed.scaleAlpha(0.5))
            }
        }
        if let keyValue { root = root.key(keyValue) }
        return root
    }
}
