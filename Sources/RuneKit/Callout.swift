import Rune

public enum CalloutAppearance: Sendable, Hashable { case card, banner }
public enum CalloutVariant: Sendable, Hashable { case info, warning, danger, success, neutral }

/// An inline notice with optional body, wrapped actions, custom adornments and dismissal.
public struct Callout<State> {
    private enum Leading { case standard, icon(SVGIcon), custom(El<State>), hidden }
    private var appearanceValue: CalloutAppearance = .card
    private var tone: CalloutVariant = .info
    private var lead: Leading = .standard
    private var titleValue: String?
    private var details: String?
    private var content: [El<State>] = []
    private var actions: [El<State>] = []
    private var accessory: El<State>?
    private var close: Acts<State>?
    private var roleValue = "note"
    private var accessibleLabel: String?

    public init() {}
    public static func info() -> Self { Self() }
    public static func warning() -> Self { Self().variant(.warning) }
    public static func danger() -> Self { Self().variant(.danger) }
    public static func success() -> Self { Self().variant(.success) }
    public static func neutral() -> Self { Self().variant(.neutral) }
    public func appearance(_ appearance: CalloutAppearance) -> Self {
        var c = self; c.appearanceValue = appearance; return c
    }
    public func banner() -> Self { appearance(.banner) }
    public func variant(_ value: CalloutVariant) -> Self { var c = self; c.tone = value; return c }
    public func title(_ title: String) -> Self { var c = self; c.titleValue = kitNonblank(title); return c }
    public func description(_ text: String) -> Self { var c = self; c.details = kitNonblank(text); return c }
    public func icon(_ glyph: SVGIcon) -> Self { var c = self; c.lead = .icon(glyph); return c }
    public func hideIcon() -> Self { var c = self; c.lead = .hidden; return c }
    public func leading(_ el: El<State>) -> Self { var c = self; c.lead = .custom(el); return c }
    public func trailing(_ el: El<State>) -> Self { var c = self; c.accessory = el; return c }
    public func child(_ el: El<State>) -> Self { var c = self; c.content.append(el); return c }
    public func children(_ list: some Sequence<El<State>>) -> Self {
        var c = self; c.content.append(contentsOf: list); return c
    }
    public func action(_ action: El<State>) -> Self { var c = self; c.actions.append(action); return c }
    public func onClose(_ f: @escaping (inout State) -> Void) -> Self {
        onCloseTx { state, _ in f(&state) }
    }
    public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        var close = Acts<State>()
        close.pressTx(f)
        c.close = close
        return c
    }
    public func closable() -> Self {
        var c = self
        if c.close == nil { c.close = .init() }
        return c
    }
    public func role(_ role: String) -> Self { var c = self; c.roleValue = role; return c }
    public func role(_ role: ElementRole) -> Self { self.role(role.rawValue) }
    public func label(_ label: String) -> Self { var c = self; c.accessibleLabel = kitNonblank(label); return c }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c, metrics = k.calloutMetrics()
        let colors: StateColors
        let glyph: SVGIcon?
        switch tone {
        case .info: colors = c.info; glyph = KitIcons.calloutInfo
        case .warning: colors = c.warning; glyph = KitIcons.warning
        case .danger: colors = c.danger; glyph = k.glyph.circleX
        case .success: colors = c.success; glyph = KitIcons.circleCheck
        case .neutral:
            colors = .init(bg: metrics.neutralFill ?? c.layer02, fg: c.textBase,
                           border: metrics.neutralBorder ?? c.borderBase, icon: c.iconMuted)
            glyph = nil
        }
        let iconSize = k.textSize(16), slot = k.textSize(20)
        func symbol(_ glyph: SVGIcon) -> El<State> {
            el().key("icon").size(iconSize, slot).center()
                .child(Rune.icon(glyph, size: iconSize).color(colors.icon)).a11yHidden()
        }
        var root: El<State> = row().role(roleValue).wFull().itemsStart()
            .px(metrics.paddingX).py(metrics.paddingY).gap(metrics.gap)
            .rounded(appearanceValue == .banner ? 0 : metrics.radius).bg(colors.bg)
        if metrics.borderWidth > 0 {
            switch appearanceValue {
            case .card: root = root.border(metrics.borderWidth, colors.border).borderLayout()
            case .banner: root = root.borderSides(bottom: metrics.borderWidth, color: colors.border).borderLayout()
            }
        }
        if let label = accessibleLabel ?? titleValue { root = root.label(label) }
        switch lead {
        case .standard:
            if let glyph { root = root.child(symbol(glyph)) }
        case .icon(let glyph): root = root.child(symbol(glyph))
        case .custom(let element): root = root.child(el().key("leading").minH(slot).center().child(element))
        case .hidden: break
        }
        var body: El<State> = col().key("body").grow(1).shrink(1).minW(0).gap(4)
        if let titleValue {
            body = body.child(text(titleValue).key("title").font(k.ty.uiMedium).color(colors.fg).wrap(.wrap).wFull())
        }
        if let details {
            body = body.child(text(details).key("description").font(k.ty.ui).color(c.textBase).wrap(.wrap).wFull())
        }
        body = body.children(content)
        if !actions.isEmpty {
            body = body.child(row().key("actions").pt(4).gap(8).flexWrap().children(actions))
        }
        root = root.child(body)
        if let accessory { root = root.child(row().key("trailing").centerY().child(accessory)) }
        if let close {
            let button: El<State> = row().key("close").role(.button).label(RuneLabels.shared.label(for: .close))
                .size(slot, slot).center().rounded(k.radius.sm).focusable(true)
                .child(Rune.icon(k.glyph.close, size: iconSize).color(c.iconMuted).a11yHidden())
            root = root.child(close.apply(k.interactive(k.focusRing(button, 2, 0)), enabled: true))
        }
        return root
    }
}
