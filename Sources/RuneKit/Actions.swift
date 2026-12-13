import Foundation
import Rune
import RuneMotion

/// Label configuration for `Kit.actionButton` (`rune_kit::actions::Button`).
public enum ButtonLabelSpec<State> {
    case text(String)
    case rolling(key: String, text: String)
    case custom(accessibilityLabel: String, (TextStyle, Color) -> El<State>)

    var accessibleLabel: String {
        switch self {
        case let .text(label), let .rolling(_, label):
            return label
        case let .custom(accessibilityLabel, _):
            return accessibilityLabel
        }
    }
}

/// A command or action item for action bars and command palettes (`rune_kit::actions`).
public struct ActionItem<State>: Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var shortcut: String?
    public var help: String?
    public var rollingKey: String?
    public var variant: ButtonVariant
    public var disabled: Bool
    public var handler: @Sendable (inout State) -> Void

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        shortcut: String? = nil,
        help: String? = nil,
        rollingKey: String? = nil,
        variant: ButtonVariant = .neutral,
        disabled: Bool = false,
        handler: @escaping @Sendable (inout State) -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.shortcut = shortcut
        self.help = help
        self.rollingKey = rollingKey
        self.variant = variant
        self.disabled = disabled
        self.handler = handler
    }
}

/// Dispatches `ActionItem`s by identifier.
public struct ActionDispatcher<State>: Sendable {
    public var items: [ActionItem<State>]

    public init(items: [ActionItem<State>] = []) {
        self.items = items
    }

    public func item(for id: String) -> ActionItem<State>? {
        items.first(where: { $0.id == id })
    }

    public func canDispatch(id: String) -> Bool {
        items.contains(where: { $0.id == id && !$0.disabled })
    }

    @discardableResult
    public func dispatch(id: String, state: inout State) -> Bool {
        guard let item = items.first(where: { $0.id == id && !$0.disabled }) else {
            return false
        }
        item.handler(&state)
        return true
    }

    @discardableResult
    public func dispatchFirstMatch(query: String, state: inout State) -> Bool {
        guard let first = filter(query: query).first(where: { !$0.disabled }) else {
            return false
        }
        first.handler(&state)
        return true
    }

    public func filter(query: String) -> [ActionItem<State>] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter {
            $0.title.lowercased().contains(q) ||
            ($0.subtitle?.lowercased().contains(q) ?? false) ||
            $0.id.lowercased().contains(q)
        }
    }
}

/// Fluent builder matching `rune_kit::actions::Button`.
/// Compatibility sizes for callers using the older 24/28/32 point action rows.
/// New buttons use ControlSize and honor the theme's control metrics.
public enum ButtonSize: Sendable, Hashable {
    case small, normal, large

    var controlSize: ControlSize {
        switch self {
        case .small: .small
        case .normal: .regular
        case .large: .large
        }
    }
}

public struct Button<State> {
    private var key: String
    private var label: ButtonLabelSpec<State>
    private var variant: ButtonVariant = .neutral
    private var skinOverride: ButtonSkinOverride?
    private var size: ControlSize = .regular
    private var legacy: ButtonSize?
    private var leadingIcon: SVGIcon?
    private var trailingIcon: SVGIcon?
    private var leadingSlot: ((Color) -> El<State>)?
    private var trailingSlot: ((Color) -> El<State>)?
    private var helpText: String?
    private var shortcutText: String?
    private var showsShortcutInline: Bool = false
    private var visualState: ControlVisualState = .rest
    private var isExpanded: Bool?
    private var isPressed: Bool?
    private var pressHandler: TxHandler?
    private var ariaDisabledValue = false
    private var activateOnReturn = false

    public init(key: String = "button", _ title: String) {
        self.key = key
        self.label = .text(title)
    }

    public init(key: String = "button", label: ButtonLabelSpec<State>) {
        self.key = key
        self.label = label
    }

    /// Replace the variant's colors and surface effects while keeping its layout and interaction.
    public func skin(_ skin: ButtonSkin) -> Self {
        var c = self
        c.skinOverride = .fixed(skin)
        return c
    }

    /// Customize the resolved variant at build time. A later skin override replaces this one.
    public func skinWith(_ transform: @escaping (ButtonSkin) -> ButtonSkin) -> Self {
        var c = self
        c.skinOverride = .transform(transform)
        return c
    }

    public func variant(_ v: ButtonVariant) -> Self { var c = self; c.variant = v; return c }
    public func size(_ s: ControlSize) -> Self { var c = self; c.size = s; c.legacy = nil; return c }
    public func legacySize(_ size: ButtonSize) -> Self { var c = self; c.legacy = size; return c }
    public func icon(_ icon: SVGIcon) -> Self { leadingIcon(icon) }
    public func controlSize(_ s: ControlSize) -> Self { size(s) }
    public func state(_ s: ControlVisualState) -> Self { var c = self; c.visualState = s; return c }
    public func leadingIcon(_ icon: SVGIcon?) -> Self { var c = self; c.leadingIcon = icon; return c }
    public func trailingIcon(_ icon: SVGIcon?) -> Self { var c = self; c.trailingIcon = icon; return c }
    public func leading(_ element: El<State>) -> Self { leadingWith { _ in element } }
    public func trailing(_ element: El<State>) -> Self { trailingWith { _ in element } }
    /// Supplies the final icon tint after variant, pressed, expanded and disabled state are resolved.
    public func leadingWith(_ build: @escaping (Color) -> El<State>) -> Self {
        var c = self; c.leadingSlot = build; return c
    }
    public func trailingWith(_ build: @escaping (Color) -> El<State>) -> Self {
        var c = self; c.trailingSlot = build; return c
    }
    public func rolling(key rollingKey: String) -> Self {
        var c = self
        c.label = .rolling(key: rollingKey, text: label.accessibleLabel)
        return c
    }
    public func labelWith(_ builder: @escaping (TextStyle, Color) -> El<State>) -> Self {
        var c = self
        c.label = .custom(accessibilityLabel: label.accessibleLabel, builder)
        return c
    }
    public func help(_ text: String) -> Self { var c = self; c.helpText = text; return c }
    public func shortcut(_ text: String) -> Self { var c = self; c.shortcutText = text; return c }
    /// Renders the configured shortcut inline beside a plain text label at 60% label ink alpha (`Button::show_shortcut`).
    public func showShortcut(_ on: Bool = true) -> Self { var c = self; c.showsShortcutInline = on; return c }
    public func disabled(_ on: Bool = true) -> Self { on ? state(.disabled) : self }
    /// Keep the unavailable control in tab order, with press handlers suppressed.
    public func ariaDisabled(_ disabled: Bool = true) -> Self { var c = self; c.ariaDisabledValue = disabled; return c }
    /// Opt into Return activation alongside Space.
    public func pressOnReturn(_ enabled: Bool = true) -> Self { var c = self; c.activateOnReturn = enabled; return c }
    public func expanded(_ on: Bool) -> Self { var c = self; c.isExpanded = on; return c }
    /// A toggle, on or not (ARIA `aria-pressed`, `Button::pressed`): ghost variants hold the
    /// pressed fill while on, and assistive technology reads it as pressed, never as expanded.
    public func pressed(_ on: Bool) -> Self { var c = self; c.isPressed = on; return c }
    public func onPress(_ f: @escaping (inout State) -> Void) -> Self {
        onPress(TxHandler(f))
    }
    public func onPress(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onPress(TxHandler(f)) }
    public func onPress(_ handler: TxHandler) -> Self { var c = self; c.pressHandler = handler; return c }

    public func build(_ k: Kit) -> El<State> {
        let button = k.actionButton(
            skinOverride: skinOverride,
            key: key,
            label: label,
            variant: variant,
            size: size,
            legacySize: legacy,
            leadingIcon: leadingIcon,
            trailingIcon: trailingIcon,
            leadingWith: leadingSlot,
            trailingWith: trailingSlot,
            help: helpText,
            shortcut: shortcutText,
            showShortcut: showsShortcutInline,
            visualState: visualState,
            ariaDisabled: ariaDisabledValue,
            pressOnReturn: activateOnReturn,
            expanded: isExpanded,
            pressed: isPressed,
            onClick: nil
        )
        guard let pressHandler, !ariaDisabledValue, !button.a11yDisabled else { return button }
        return button.onPress(pressHandler)
    }
}

/// Formats a shortcut accelerator string for menu-style display (`rune_kit::actions::format_shortcut`).
internal func formatActionShortcut(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return "" }
    let platform = KeyPlatform.current
    guard let parsed = try? ParsedShortcut.parseOn(trimmed, platform: platform) else {
        return trimmed
    }
    let sep = platform == .mac ? "" : "+"
    return parsed.menuKeycaps(on: platform).joined(separator: sep)
}

/// Formats the shortcut once for use by the tooltip and the accessibility node.
internal func composeActionHelp(
    help: String?,
    label: String,
    shortcut: String?
) -> (tip: String?, shortcut: String) {
    let shortcut = shortcut.map(formatActionShortcut) ?? ""
    if !shortcut.isEmpty {
        if let help, !help.isEmpty { return ("\(help)  \(shortcut)", shortcut) }
        if help == nil && !label.isEmpty { return ("\(label)  \(shortcut)", shortcut) }
        return (shortcut, shortcut)
    }
    return (help.flatMap { $0.isEmpty ? nil : $0 }, shortcut)
}

/// Fluent builder matching `rune_kit::actions::IconButton`.
/// Icon and text buttons share variants in Swift, including the app's custom skins.
public typealias IconButtonVariant = ButtonVariant

enum IconButtonContent<State> {
    case icon(SVGIcon)
    case element(El<State>)
    case tinted((Color) -> El<State>)
}

public struct IconButton<State> {
    private var key: String
    private var glyph: IconButtonContent<State>
    private var explicitWidth: Float?
    private var explicitHeight: Float?
    private var mirrorGlyph = false
    private var variant: ButtonVariant = .neutral
    private var skinOverride: ButtonSkinOverride?
    private var size: ControlSize = .regular
    private var visualState: ControlVisualState = .rest
    private var labelText: String?
    private var helpText: String?
    private var shortcutText: String?
    private var isExpanded: Bool?
    private var isPressed: Bool?
    private var pressHandler: TxHandler?
    private var ariaDisabledValue = false
    private var activateOnReturn = false

    public init(key: String = "icon-button", svg: SVGIcon) {
        self.key = key
        self.glyph = .icon(svg)
    }

    private init(key: String, glyph: IconButtonContent<State>) {
        self.key = key
        self.glyph = glyph
    }

    public static func fromEl(key: String = "icon-button", _ element: El<State>) -> Self {
        Self(key: key, glyph: .element(element))
    }

    public static func fromElWith(key: String = "icon-button", _ build: @escaping (Color) -> El<State>) -> Self {
        Self(key: key, glyph: .tinted(build))
    }

    public func legacySize(_ size: ButtonSize) -> Self { controlSize(size.controlSize) }

    /// Override the outer box without changing the tier's glyph size or radius.
    public func width(_ points: Float) -> Self { var c = self; c.explicitWidth = points; return c }
    public func height(_ points: Float) -> Self { var c = self; c.explicitHeight = points; return c }
    public func sizePx(_ width: Float, _ height: Float) -> Self { self.width(width).height(height) }
    public func side(_ points: Float) -> Self { sizePx(points, points) }
    /// Mirror directional artwork only, keeping the button and focus ring stationary.
    public func mirrorInRtl(_ enabled: Bool = true) -> Self { var c = self; c.mirrorGlyph = enabled; return c }
    public func mirrorInRTL(_ enabled: Bool = true) -> Self { mirrorInRtl(enabled) }

    /// Replace the variant's colors and surface effects while keeping its layout and interaction.
    public func skin(_ skin: ButtonSkin) -> Self {
        var c = self
        c.skinOverride = .fixed(skin)
        return c
    }

    /// Customize the resolved variant at build time. A later skin override replaces this one.
    public func skinWith(_ transform: @escaping (ButtonSkin) -> ButtonSkin) -> Self {
        var c = self
        c.skinOverride = .transform(transform)
        return c
    }

    public func variant(_ v: ButtonVariant) -> Self { var c = self; c.variant = v; return c }
    public func size(_ s: ControlSize) -> Self { var c = self; c.size = s; return c }
    public func controlSize(_ s: ControlSize) -> Self { size(s) }
    public func state(_ s: ControlVisualState) -> Self { var c = self; c.visualState = s; return c }
    public func label(_ text: String) -> Self { var c = self; c.labelText = text; return c }
    public func help(_ text: String) -> Self { var c = self; c.helpText = text; return c }
    public func shortcut(_ text: String) -> Self { var c = self; c.shortcutText = text; return c }
    public func disabled(_ on: Bool = true) -> Self { on ? state(.disabled) : self }
    /// Keep the unavailable control in tab order, with press handlers suppressed.
    public func ariaDisabled(_ disabled: Bool = true) -> Self { var c = self; c.ariaDisabledValue = disabled; return c }
    /// Opt into Return activation alongside Space.
    public func pressOnReturn(_ enabled: Bool = true) -> Self { var c = self; c.activateOnReturn = enabled; return c }
    public func expanded(_ on: Bool) -> Self { var c = self; c.isExpanded = on; return c }
    /// A toggle, on or not (ARIA `aria-pressed`, `IconButton::pressed`).
    public func pressed(_ on: Bool) -> Self { var c = self; c.isPressed = on; return c }
    public func onPress(_ f: @escaping (inout State) -> Void) -> Self {
        onPress(TxHandler(f))
    }
    public func onPress(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onPress(TxHandler(f)) }
    public func onPress(_ handler: TxHandler) -> Self { var c = self; c.pressHandler = handler; return c }

    public func build(_ k: Kit) -> El<State> {
        let a11yLabel = labelText ?? helpText ?? ""
        var node: El<State> = k.iconButtonContent(
            skinOverride: skinOverride,
            key: key,
            glyph: glyph,
            label: a11yLabel,
            size: size,
            width: explicitWidth,
            height: explicitHeight,
            mirror: mirrorGlyph,
            variant: variant,
            visualState: visualState,
            ariaDisabled: ariaDisabledValue,
            pressOnReturn: activateOnReturn,
            expanded: isExpanded,
            pressed: isPressed,
            omitHelp: true,
            onClick: nil
        )
        if let pressHandler, !ariaDisabledValue, !node.a11yDisabled { node = node.onPress(pressHandler) }
        let (tip, shortcutHint) = composeActionHelp(
            help: helpText,
            label: labelText ?? "",
            shortcut: shortcutText
        )
        if let tip {
            node = node.help(tip)
        }
        // An explicit empty description keeps a tooltip used as the name from being read twice.
        node = node.description(labelText != nil ? helpText ?? "" : "")
        if !shortcutHint.isEmpty {
            node = node.shortcutHint(shortcutHint)
        }
        return node
    }
}

extension ButtonVariant {
    var isGhost: Bool { self == .ghost || self == .ghostMuted || self == .ghostFaint || self == .ghostDanger }
}

enum ButtonSkinOverride {
    case fixed(ButtonSkin)
    case transform((ButtonSkin) -> ButtonSkin)

    /// A fixed skin owns its icon ink. A transform inherits variant hover ink only
    /// when it leaves the resolved icon color unchanged.
    static func resolve(
        _ override: Self?, active: Bool, variant: () -> ButtonSkin
    ) -> (skin: ButtonSkin, inheritHoverInk: Bool) {
        switch override {
        case .fixed(var custom):
            if active { custom.fill = custom.pressed }
            return (custom, false)
        case .transform(let apply):
            let base = variant()
            let skin = apply(base)
            return (skin, skin.icon == base.icon)
        case nil: return (variant(), true)
        }
    }
}

/// Resolved surface tokens for a button variant: fill, sheen, shadows, ring, hover/press
/// overlays, ink, icon colour and disabled layer opacity (`rune_kit::ButtonSkin`, `1dcbb2c30`).
/// Construct from a `ButtonVariant` via `ButtonSkin.forVariant` and apply to any custom element
/// via `ButtonSkin.paint`.
public struct ButtonSkin: Sendable, Equatable {
    public var fill: Color
    public var hover: Color
    public var pressed: Color
    public var ink: Color
    public var icon: Color
    /// Elevation shadows, already resolved through `Kit.shadowLayers`.
    public var shadows: [Shadow] = []
    public var sheen: (Color, Color)?
    /// An `inset 0 0 0 w` box-shadow ring, which keeps its fractional width.
    public var ring: (Float, Color)?
    public var disabledOpacity: Float = 0.5

    public init(
        fill: Color,
        hover: Color,
        pressed: Color,
        ink: Color,
        icon: Color,
        shadows: [Shadow] = [],
        sheen: (Color, Color)? = nil,
        ring: (Float, Color)? = nil,
        disabledOpacity: Float = 0.5
    ) {
        self.fill = fill
        self.hover = hover
        self.pressed = pressed
        self.ink = ink
        self.icon = icon
        self.shadows = shadows
        self.sheen = sheen
        self.ring = ring
        self.disabledOpacity = disabledOpacity
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fill == rhs.fill && lhs.hover == rhs.hover && lhs.pressed == rhs.pressed &&
            lhs.ink == rhs.ink && lhs.icon == rhs.icon && lhs.shadows == rhs.shadows &&
            lhs.sheen?.0 == rhs.sheen?.0 && lhs.sheen?.1 == rhs.sheen?.1 &&
            lhs.ring?.0 == rhs.ring?.0 && lhs.ring?.1 == rhs.ring?.1 &&
            lhs.disabledOpacity == rhs.disabledOpacity
    }

    public func fill(_ value: Color) -> Self { var c = self; c.fill = value; return c }
    public func hover(_ value: Color) -> Self { var c = self; c.hover = value; return c }
    public func pressed(_ value: Color) -> Self { var c = self; c.pressed = value; return c }
    public func ink(_ value: Color) -> Self { var c = self; c.ink = value; return c }
    public func icon(_ value: Color) -> Self { var c = self; c.icon = value; return c }
    public func shadows(_ value: [Shadow]) -> Self { var c = self; c.shadows = value; return c }
    public func sheen(_ value: (Color, Color)?) -> Self { var c = self; c.sheen = value; return c }
    public func ring(_ value: (Float, Color)?) -> Self { var c = self; c.ring = value; return c }
    public func disabledOpacity(_ value: Float) -> Self { var c = self; c.disabledOpacity = value; return c }

    /// Resolves the kit's surface tokens for `variant` (`ButtonSkin::for_variant`).
    public static func forVariant(_ k: Kit, _ variant: ButtonVariant) -> ButtonSkin {
        k.buttonSkin(variant)
    }

    /// Shadows painted on the surface: elevation followed by the inset ring, if any.
    internal var paintedShadows: [Shadow] {
        guard let (w, color) = ring else { return shadows }
        return shadows + [Shadow(y: 0, blur: 0, spread: w, color: color, inset: true)]
    }

    /// Paints this button skin onto `e` for `state`. `.rest` leaves live hover/press overlays to
    /// the runtime when `interactive` is true (`ButtonSkin::paint`).
    public func paint<S>(_ k: Kit, _ e: El<S>, _ state: ControlVisualState, interactive: Bool) -> El<S> {
        let ringed = k.controlFocusRing(
            e.focusable(interactive && state != .disabled), forced: state == .focus && interactive
        )
        var out = k.surfaceState(ringed, state, base: fill, hover: hover, pressed: pressed, interactive: interactive)
            .shadows(paintedShadows)
        if let (top, bottom) = sheen {
            out = out.gradient(top, bottom)
        }
        return out
    }
}

extension Kit {
    func buttonSkin(_ variant: ButtonVariant) -> ButtonSkin {
        let ghost = ButtonSkin(fill: .transparent, hover: c.hover, pressed: c.pressed, ink: c.textBase, icon: c.textBase)
        switch variant {
        case .neutral, .danger, .warning:
            let ink = variant == .danger ? c.danger.fg : (variant == .warning ? c.warning.fg : c.textBase)
            return ButtonSkin(fill: c.bgButtonNeutral, hover: c.hover, pressed: c.pressed, ink: ink, icon: ink,
                              shadows: shadowLayers(elevation.buttonNeutral))
        case .ghost: return ghost
        case .ghostDanger:
            return ButtonSkin(fill: .transparent, hover: c.danger.bg, pressed: kitOver(c.pressed, c.danger.bg),
                              ink: c.danger.fg, icon: c.iconMuted)
        case .ghostMuted, .ghostFaint:
            var skin = ghost
            skin.ink = variant == .ghostMuted ? c.textMuted : c.textFaint
            skin.icon = variant == .ghostMuted ? c.iconMuted : c.iconFaint
            return skin
        case .outline, .loading:
            var skin = ghost
            let loading = variant == .loading
            skin.ring = (loading ? 0.5 : 1, c.borderMuted)
            if loading {
                skin.fill = c.layer02
                skin.hover = .transparent
                skin.pressed = .transparent
                skin.disabledOpacity = 1
            }
            return skin
        case .primary, .accent:
            let submit = variant == .accent
            let fill = submit ? c.bgIconButtonContrast : c.bgContrast
            let ink = submit ? c.submitFg : c.textContrast
            let top = submit ? on(c.submitHighlight, backdrop: fill) : lightOn(0.2, backdrop: fill)
            return ButtonSkin(fill: fill, hover: on(submit ? c.submitHover : c.contrastHover, backdrop: fill),
                              pressed: on(c.contrastPressed, backdrop: fill), ink: ink, icon: ink,
                              shadows: shadowLayers(elevation.buttonContrast), sheen: (top, light(0)), disabledOpacity: 0.4)
        }
    }

    func paintButton<State>(_ node: El<State>, skin: ButtonSkin, state: ControlVisualState,
                            variant: ButtonVariant, ariaDisabled: Bool, pressOnReturn: Bool,
                            onClick: ((inout State, inout Tx) -> Void)?) -> El<State> {
        let enabled = state != .disabled && variant != .loading
        let fill = switch state {
        case .hover: kitOver(skin.hover, skin.fill)
        case .pressed: kitOver(skin.pressed, skin.fill)
        default: skin.fill
        }
        var button = controlFocusRing(
            node.bg(fill).shadows(skin.paintedShadows), forced: state == .focus && enabled
        )
        if let (top, bottom) = skin.sheen {
            button = button.gradient(top, bottom)
        }
        if state == .disabled || ariaDisabled { button = button.layerOpacity(skin.disabledOpacity) }
        guard enabled else { return button.disabled() }
        if ariaDisabled { return button.focusable().ariaDisabled() }
        if pressOnReturn { button = button.pressOnReturn() }
        if state == .rest {
            button = interactiveWith(button, hover: skin.hover, pressed: skin.pressed)
        }
        button = button.focusable()
        if let onClick { button = button.onClick(onClick) }
        return button
    }
}

extension Kit {
    /// Action button supporting plain, rolling-text, and custom styled labels (`rune_kit::actions::Button`).
    public func actionButton<State>(
        key: String,
        label labelSpec: ButtonLabelSpec<State>,
        variant: ButtonVariant = .neutral,
        size: ControlSize = .regular,
        legacySize: ButtonSize? = nil,
        leadingIcon: SVGIcon? = nil,
        trailingIcon: SVGIcon? = nil,
        leadingWith: ((Color) -> El<State>)? = nil,
        trailingWith: ((Color) -> El<State>)? = nil,
        help: String? = nil,
        shortcut: String? = nil,
        showShortcut: Bool = false,
        disabled: Bool = false,
        visualState: ControlVisualState = .rest,
        ariaDisabled: Bool = false,
        pressOnReturn: Bool = false,
        expanded: Bool? = nil,
        pressed: Bool? = nil,
        onClick: ((inout State, inout Tx) -> Void)?
    ) -> El<State> {
        actionButton(skinOverride: nil, key: key, label: labelSpec, variant: variant, size: size,
                     legacySize: legacySize, leadingIcon: leadingIcon, trailingIcon: trailingIcon,
                     leadingWith: leadingWith, trailingWith: trailingWith, help: help, shortcut: shortcut,
                     showShortcut: showShortcut, disabled: disabled, visualState: visualState,
                     ariaDisabled: ariaDisabled, pressOnReturn: pressOnReturn, expanded: expanded,
                     pressed: pressed, onClick: onClick)
    }

    fileprivate func actionButton<State>(
        skinOverride: ButtonSkinOverride?,
        key: String,
        label labelSpec: ButtonLabelSpec<State>,
        variant: ButtonVariant = .neutral,
        size: ControlSize = .regular,
        legacySize: ButtonSize? = nil,
        leadingIcon: SVGIcon? = nil,
        trailingIcon: SVGIcon? = nil,
        leadingWith: ((Color) -> El<State>)? = nil,
        trailingWith: ((Color) -> El<State>)? = nil,
        help: String? = nil,
        shortcut: String? = nil,
        showShortcut: Bool = false,
        disabled: Bool = false,
        visualState: ControlVisualState = .rest,
        ariaDisabled: Bool = false,
        pressOnReturn: Bool = false,
        expanded: Bool? = nil,
        pressed: Bool? = nil,
        onClick: ((inout State, inout Tx) -> Void)?
    ) -> El<State> {
        let state: ControlVisualState = disabled ? .disabled : visualState
        let active = (expanded == true || pressed == true) && state != .disabled && !ariaDisabled && variant.isGhost
        let skin = ButtonSkinOverride.resolve(skinOverride, active: active) {
            var skin = buttonSkin(variant)
            if active {
                skin.fill = skin.pressed
                if variant == .ghostMuted {
                    skin.ink = c.textBase
                    skin.icon = c.iconBase
                }
            }
            return skin
        }.skin
        let (boxHeight, padding, corner, glyph): (Float, Float, Float, Float) = {
            if let legacySize {
                let icon = textSize(16)
                switch legacySize {
                case .small: return (textSize(24), 9, radius.sm, icon)
                case .normal: return (textSize(28), 11, radius.md, icon)
                case .large: return (textSize(32), 15, radius.md, icon)
                }
            }
            switch size {
            case .mini, .small, .regular, .large, .extraLarge:
                let m = buttonMetrics(size)
                return (m.height, m.paddingX, m.radius, m.icon)
            case .sm, .md, .lg:
                return (size.height, size.horizontalPadding, radius.md, 14)
            }
        }()
        let small = legacySize == nil && (size == .mini || size == .small || size == .sm)
        var fontStyle = variant == .ghostMuted ? (small ? ty.small : ty.ui) : (small ? ty.smallMedium : ty.uiMedium)
        if size == .mini && legacySize == nil { fontStyle.size = textSize(9) }
        var node: El<State> = row()
            .key(key)
            .role(.button)
            .label(labelSpec.accessibleLabel)
            .h(boxHeight)
            .px(padding)
            .gap(size == .mini && legacySize == nil ? 4 : 6)
            .center()
            .rounded(corner)

        let (tip, shortcutHint) = composeActionHelp(
            help: help,
            label: labelSpec.accessibleLabel,
            shortcut: shortcut
        )
        if let tip {
            node = node.help(tip)
        }
        node = node.description(help ?? "")
        if !shortcutHint.isEmpty {
            node = node.shortcutHint(shortcutHint)
        }
        if let expanded {
            node = node.expanded(expanded)
        }
        if let pressed {
            node = node.checked(pressed)
        }

        let isRolling: Bool = if case .rolling = labelSpec { true } else { false }
        func slot(_ build: (Color) -> El<State>) -> El<State> {
            let child = build(skin.icon).a11yHidden()
            return isRolling ? child.animateLayout(LayoutAnim.widthLeads(RollingText<State>.defaultSpring)) : child
        }
        if let leadingWith { node = node.child(slot(leadingWith)) }
        if let svg = leadingIcon {
            var ic: El<State> = icon(svg, size: glyph).key("icon").color(skin.icon).a11yHidden()
            if isRolling {
                ic = ic.animateLayout(LayoutAnim.widthLeads(RollingText<State>.defaultSpring))
            }
            node = node.child(ic)
        }
        switch labelSpec {
        case let .text(title):
            node = node.child(Rune.text(title).key("label").font(fontStyle).color(skin.ink).noWrap().a11yHidden())
            if showShortcut && !shortcutHint.isEmpty {
                node = node.child(
                    Rune.text(shortcutHint)
                        .key("shortcut")
                        .font(fontStyle)
                        .color(skin.ink.alpha(skin.ink.a * 0.6))
                        .dir(.ltr)
                        .noWrap()
                        .a11yHidden()
                )
            }
        case let .rolling(rollingKey, title):
            node = node
                .animateLayout(LayoutAnim.widthLeads(RollingText<State>.defaultSpring))
                .child(rollingText(key: rollingKey, title, font: fontStyle, color: skin.ink).a11yHidden())
        case let .custom(_, builder):
            node = node.child(builder(fontStyle, skin.ink).a11yHidden())
        }
        if let svg = trailingIcon {
            node = node.child(icon(svg, size: glyph).key("trailing-icon").color(skin.icon).a11yHidden())
        }

        if let trailingWith { node = node.child(slot(trailingWith)) }

        return paintButton(node, skin: skin, state: state, variant: variant,
                           ariaDisabled: ariaDisabled, pressOnReturn: pressOnReturn, onClick: onClick)
    }

    /// Renders a horizontal row of `ActionItem` buttons.
    public func actionBar<State>(
        key: String = "action-bar",
        items: [ActionItem<State>],
        size: ControlSize = .md
    ) -> El<State> {
        var bar: El<State> = row().key(key).role(.group).gap(8).itemsCenter()
        for item in items {
            let fn = item.handler
            let labelSpec: ButtonLabelSpec<State> = item.rollingKey.map { .rolling(key: $0, text: item.title) } ?? .text(item.title)
            bar = bar.child(
                actionButton(
                    key: "\(key)-\(item.id)",
                    label: labelSpec,
                    variant: item.variant,
                    size: size,
                    help: item.help,
                    shortcut: item.shortcut,
                    disabled: item.disabled
                ) { s, _ in
                    fn(&s)
                }
            )
        }
        return bar
    }
}
