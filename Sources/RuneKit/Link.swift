import Rune

public enum LinkVariant: Sendable, Hashable { case accent, neutral, muted, danger }
public enum LinkUnderline: Sendable, Hashable { case hover, always, none }

/// A keyboard-activatable link with an optional destination, press handler
/// and decorative slots. The untruncated label is its accessible name.
public struct Link<State> {
    private enum Slot { case icon(SVGIcon), element(El<State>) }
    private let label: String
    private var tone: LinkVariant = .accent
    private var underlineMode: LinkUnderline = .hover
    private var size: ControlSize = .regular
    private var fontOverride: TextStyle?
    private var colorOverride: Color?
    private var before: Slot?
    private var after: Slot?
    private var destination: String?
    private var helpText: String?
    private var truncated = false
    private var visual: ControlVisualState = .rest
    private var acts = Acts<State>()

    public init(_ label: String) { self.label = label }
    private func with(_ f: (inout Self) -> Void) -> Self { var copy = self; f(&copy); return copy }

    public func variant(_ value: LinkVariant) -> Self { with { $0.tone = value } }
    public func underline(_ value: LinkUnderline) -> Self { with { $0.underlineMode = value } }
    public func controlSize(_ value: ControlSize) -> Self { with { $0.size = value } }
    public func font(_ value: TextStyle) -> Self { with { $0.fontOverride = value } }
    public func color(_ value: Color) -> Self { with { $0.colorOverride = value } }
    public func leadingIcon(_ glyph: SVGIcon) -> Self { with { $0.before = .icon(glyph) } }
    public func trailingIcon(_ glyph: SVGIcon) -> Self { with { $0.after = .icon(glyph) } }
    public func leading(_ element: El<State>) -> Self { with { $0.before = .element(element) } }
    public func trailing(_ element: El<State>) -> Self { with { $0.after = .element(element) } }
    public func href(_ url: String) -> Self { with { $0.destination = kitNonblank(url) } }
    public func help(_ value: String) -> Self { with { $0.helpText = kitNonblank(value) } }
    public func truncate(_ enabled: Bool = true) -> Self { with { $0.truncated = enabled } }
    public func state(_ value: ControlVisualState) -> Self { with { $0.visual = value } }
    public func disabled(_ value: Bool = true) -> Self { value ? state(.disabled) : self }
    public func onPress(_ handler: TxHandler) -> Self { with { $0.acts.pressHandler(handler) } }
    public func onPress(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }
    public func onPress(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }

    public func build(_ k: Kit) -> El<State> {
        var mini = k.ty.small
        mini.size = 9
        let (defaultFont, iconSize, gap): (TextStyle, Float, Float) = switch size {
        case .mini: (mini, 10, 3)
        case .small, .sm: (k.ty.small, 12, 4)
        case .regular, .md: (k.ty.ui, 14, 4)
        case .large, .lg: (k.ty.body, 15, 5)
        case .extraLarge: (k.ty.bodyMedium, 16, 6)
        }
        let font = fontOverride ?? defaultFont
        let restInk: Color, restIcon: Color, hoverInk: Color?, hoverIcon: Color?
        if let custom = colorOverride {
            (restInk, restIcon, hoverInk, hoverIcon) = (custom, custom, nil, nil)
        } else {
            let c = k.c
            switch tone {
            case .accent: (restInk, restIcon, hoverInk, hoverIcon) = (k.roleColor(.link), k.roles.link ?? c.iconAccent, nil, nil)
            case .neutral: (restInk, restIcon, hoverInk, hoverIcon) = (c.textBase, c.iconBase, nil, nil)
            case .muted: (restInk, restIcon, hoverInk, hoverIcon) = (c.textMuted, c.iconMuted, c.textBase, c.iconBase)
            case .danger: (restInk, restIcon, hoverInk, hoverIcon) = (c.danger.fg, c.danger.icon, nil, nil)
            }
        }
        let enabled = visual != .disabled
        let live = visual == .rest
        let active = enabled && !live
        let ink = active ? (hoverInk ?? restInk) : restInk
        let iconInk = active ? (hoverIcon ?? restIcon) : restIcon

        var root: El<State> = row().role(.link).label(label).centerY().gap(gap).rounded(k.radius.xs)
        if truncated { root = root.shrink(1).minW(0) }
        if let helpText { root = root.help(helpText).description(helpText) }
        root = k.controlFocusRing(root.focusable(enabled), forced: visual == .focus && enabled)
        if enabled {
            root = k.applyInteractionMotion(root.pressOnReturn().cursor(.pointer))
            if live { root = root.hoverGroup().pressBrightness(0.85) }
            else if visual == .pressed { root = root.brightness(0.85) }
            if let destination { root = root.href(destination) }
        }

        func slot(_ content: Slot, _ key: String) -> El<State> {
            switch content {
            case .icon(let glyph):
                var item: El<State> = icon(glyph, size: iconSize).key(key).color(iconInk).a11yHidden()
                if live, let hoverIcon { item = item.groupColor(hoverIcon) }
                return item
            case .element(let item):
                return row().key(key).centerY().a11yHidden().child(item)
            }
        }
        if let before { root = root.child(slot(before, "leading")) }
        var title: El<State> = text(label).key("label").font(font).color(ink)
        if underlineMode == .always && !label.isEmpty {
            title = title.spans([RichSpan(0..<label.utf8.count).underline(color: ink)])
        }
        if live, let hoverInk { title = title.groupColor(hoverInk) }
        if truncated { title = title.truncate() }
        var wrapper: El<State> = el().key("label-wrap").a11yHidden().child(title)
        if truncated { wrapper = wrapper.shrink(1).minW(0) }
        if underlineMode == .hover && enabled && !label.isEmpty {
            let inset = max(0, (font.resolvedLineHeight - font.size) * 0.5 - 1)
            var line: El<State> = el().key("underline").pin(right: 0, bottom: inset, left: 0)
                .h(1).bg(hoverInk ?? ink).a11yHidden()
            if live { line = line.groupOpacity(0, 1) }
            wrapper = wrapper.child(line)
        }
        root = root.child(wrapper)
        if let after { root = root.child(slot(after, "trailing")) }
        return acts.apply(k.disabledDim(root, !enabled).disabled(!enabled), enabled: enabled)
    }
}
