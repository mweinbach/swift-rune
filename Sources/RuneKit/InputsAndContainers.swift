import Foundation
import Rune
import RuneMotion

public enum BadgeTone: Sendable, Hashable {
    case neutral
    case accent
    case success
    case warning
    case danger
    case info
}

public struct TreeItem<ID: Hashable & Sendable & CustomStringConvertible>: Sendable {
    public var id: ID
    public var label: String
    public var isFolder: Bool
    public var children: [TreeItem<ID>]

    public init(id: ID, label: String, isFolder: Bool = false, children: [TreeItem<ID>] = []) {
        self.id = id
        self.label = label
        self.isFolder = isFolder || !children.isEmpty
        self.children = children
    }
}

public struct TableColumn<Row>: Sendable {
    public var title: String
    public var width: Float?
    public var grow: Float
    public var align: TextAlign
    public var cell: @Sendable (Row) -> String

    public init(
        title: String,
        width: Float? = nil,
        grow: Float = 1.0,
        align: TextAlign = .leading,
        cell: @escaping @Sendable (Row) -> String
    ) {
        self.title = title
        self.width = width
        self.grow = grow
        self.align = align
        self.cell = cell
    }
}

// MARK: - Badge & Divider (`rune_kit::badge`)

public enum BadgeVariant: Sendable, Hashable {
    case neutral
    case accent
    case subtle
    case warning
    case danger
    case success
}

/// Compact pill label (`rune_kit::Badge`).
public struct Badge: Sendable {
    public var labelText: String
    public var variantValue: BadgeVariant = .neutral
    public var isStandard: Bool = false
    public var isHighContrast: Bool = false
    public var isMono: Bool = false
    private var leadingIcon: SVGIcon?
    private var fillOverride: Color?
    private var inkOverride: Color?
    private var borderOverride: Color?
    private static let gap: Float = 4

    public init(_ label: String) {
        self.labelText = label
    }

    public func fill(_ color: Color) -> Self { var c = self; c.fillOverride = color; return c }
    public func color(_ color: Color) -> Self { var c = self; c.inkOverride = color; return c }
    /// Transparent ink suppresses even a variant's default border.
    public func borderColor(_ color: Color) -> Self { var c = self; c.borderOverride = color; return c }
    public func colors(fill: Color, fg: Color, border: Color?) -> Self {
        self.fill(fill).color(fg).borderColor(border ?? .transparent)
    }
    public func trailing<State>(_ element: El<State>) -> BadgeWithTrailing<State> {
        BadgeWithTrailing(badge: self, leadingElement: nil, element: element)
    }

    public func variant(_ variant: BadgeVariant) -> Badge {
        var copy = self
        copy.variantValue = variant
        return copy
    }

    public func standard(_ on: Bool = true) -> Badge {
        var copy = self
        copy.isStandard = on
        return copy
    }

    public func highContrast(_ on: Bool = true) -> Badge {
        var copy = self
        copy.isHighContrast = on
        return copy
    }

    public func icon(_ glyph: SVGIcon) -> Self {
        var copy = self
        copy.leadingIcon = glyph
        return copy
    }

    public func leading<State>(_ element: El<State>) -> BadgeWithLeading<State> {
        var copy = self
        copy.leadingIcon = nil
        return BadgeWithLeading(badge: copy, element: element)
    }

    public func mono(_ on: Bool = true) -> Self {
        var copy = self
        copy.isMono = on
        return copy
    }

    private struct Metrics {
        var height: Float
        var padding: Float
        var radius: Float
        var font: TextStyle
        var borderWidth: Float
        var iconSize: Float
    }

    private func metrics(_ k: Kit) -> Metrics {
        let base = isStandard ? k.ty.textSmallMedium : k.ty.smallMedium.lh(k.textSize(11))
        var font = isMono ? k.ty.mono : base
        font.size = base.size
        font.weight = base.weight
        font.lineHeight = base.lineHeight
        let badge = k.badgeMetrics()
        return Metrics(
            height: isStandard ? k.textSize(18) : badge.height,
            padding: isStandard ? 6 : badge.paddingX,
            radius: badge.radius,
            font: font,
            borderWidth: badge.borderWidth,
            iconSize: k.textSize(isStandard ? 14 : 12)
        )
    }

    public func size(_ k: Kit) -> Vec2 { size(k, customLeading: false) }
    public func measureWidth(_ k: Kit) -> Float { size(k).x }

    fileprivate func size(_ k: Kit, customLeading: Bool, customTrailing: Bool = false) -> Vec2 {
        let m = metrics(k)
        let hasLeading = leadingIcon != nil || customLeading
        var width = m.padding * 2 + (leadingIcon == nil ? 0 : m.iconSize)
        let showLabel = !labelText.isEmpty || (!hasLeading && !customTrailing)
        let slots = (hasLeading ? 1 : 0) + (showLabel ? 1 : 0) + (customTrailing ? 1 : 0)
        width += Float(max(0, slots - 1)) * Self.gap
        if showLabel {
            let advance = TextMeasure.measure(labelText, style: m.font).x
            width += advance.isFinite ? max(0, advance) : 0
        }
        return Vec2(width, m.height)
    }

    public func build<State>(_ k: Kit) -> El<State> { build(k, leading: nil) }

    fileprivate func build<State>(_ k: Kit, leading custom: El<State>?, trailing: El<State>? = nil) -> El<State> {
        let c = k.c
        let m = metrics(k)
        let defaultFill: Color, defaultInk: Color, defaultBorder: Color?
        switch variantValue {
        case .neutral where isStandard: (defaultFill, defaultInk, defaultBorder) = (c.surfaceRaisedBase, c.stdText, c.borderWeak)
        case .neutral: (defaultFill, defaultInk, defaultBorder) = (c.layer02, c.textMuted, isHighContrast ? c.borderStrong : c.borderBase)
        case .accent: (defaultFill, defaultInk, defaultBorder) = (c.bgAccent, c.textContrast, nil)
        case .subtle: (defaultFill, defaultInk, defaultBorder) = (c.layer03, c.textMuted, nil)
        case .warning: (defaultFill, defaultInk, defaultBorder) = (c.warning.bg, c.warning.fg, c.warning.border)
        case .danger: (defaultFill, defaultInk, defaultBorder) = (c.danger.bg, c.danger.fg, c.danger.border)
        case .success: (defaultFill, defaultInk, defaultBorder) = (c.success.bg, c.success.fg, c.success.border)
        }

        let fill = fillOverride ?? defaultFill
        let fg = inkOverride ?? defaultInk
        let border = borderOverride ?? defaultBorder
        var badge: El<State> = row()
            .role(.status).label(labelText).liveRegion(.polite)
            .center().gap(Self.gap).h(m.height).px(m.padding)
            .rounded(m.radius).bg(fill)
        if let glyph = leadingIcon {
            badge = badge.child(Rune.icon(glyph, size: m.iconSize).key("icon").color(fg).a11yHidden())
        } else if let custom {
            badge = badge.child(custom.a11yHidden())
        }
        if !labelText.isEmpty || (custom == nil && leadingIcon == nil && trailing == nil) {
            badge = badge.child(text(labelText).key("label").font(m.font).color(fg).noWrap().a11yHidden())
        }
        if let trailing { badge = badge.child(trailing.a11yHidden()) }
        if let border, border.a > 0, m.borderWidth > 0 { badge = badge.border(m.borderWidth, border) }
        return badge
    }
}

/// A badge carrying a state-typed custom leading element. The regular badge
/// stays shareable, and the custom child keeps its original state type.
public struct BadgeWithLeading<State> {
    fileprivate var badge: Badge
    fileprivate var element: El<State>

    public func variant(_ variant: BadgeVariant) -> Self { badge.variant(variant).leading(element) }
    public func standard(_ on: Bool = true) -> Self { badge.standard(on).leading(element) }
    public func highContrast(_ on: Bool = true) -> Self { badge.highContrast(on).leading(element) }
    public func mono(_ on: Bool = true) -> Self { badge.mono(on).leading(element) }
    public func fill(_ color: Color) -> Self { badge.fill(color).leading(element) }
    public func color(_ color: Color) -> Self { badge.color(color).leading(element) }
    public func borderColor(_ color: Color) -> Self { badge.borderColor(color).leading(element) }
    public func colors(fill: Color, fg: Color, border: Color?) -> Self {
        badge.colors(fill: fill, fg: fg, border: border).leading(element)
    }
    public func trailing(_ child: El<State>) -> BadgeWithTrailing<State> {
        BadgeWithTrailing(badge: badge, leadingElement: element, element: child)
    }
    public func icon(_ glyph: SVGIcon) -> Badge { badge.icon(glyph) }
    public func leading(_ child: El<State>) -> Self { badge.leading(child) }
    /// The width includes the label gap. Add the width of the custom child.
    public func size(_ k: Kit) -> Vec2 { badge.size(k, customLeading: true) }
    public func measureWidth(_ k: Kit) -> Float { size(k).x }
    public func build(_ k: Kit) -> El<State> { badge.build(k, leading: element) }
}

/// A state-typed trailing slot, optionally combined with the built-in icon or a leading slot.
public struct BadgeWithTrailing<State> {
    fileprivate var badge: Badge
    fileprivate var leadingElement: El<State>?
    fileprivate var element: El<State>

    public func variant(_ variant: BadgeVariant) -> Self { var c = self; c.badge = badge.variant(variant); return c }
    public func standard(_ on: Bool = true) -> Self { var c = self; c.badge = badge.standard(on); return c }
    public func highContrast(_ on: Bool = true) -> Self { var c = self; c.badge = badge.highContrast(on); return c }
    public func mono(_ on: Bool = true) -> Self { var c = self; c.badge = badge.mono(on); return c }
    public func fill(_ color: Color) -> Self { var c = self; c.badge = badge.fill(color); return c }
    public func color(_ color: Color) -> Self { var c = self; c.badge = badge.color(color); return c }
    public func borderColor(_ color: Color) -> Self { var c = self; c.badge = badge.borderColor(color); return c }
    public func colors(fill: Color, fg: Color, border: Color?) -> Self {
        var c = self; c.badge = badge.colors(fill: fill, fg: fg, border: border); return c
    }
    public func icon(_ glyph: SVGIcon) -> Self { badge.icon(glyph).trailing(element) }
    public func leading(_ child: El<State>) -> Self { badge.leading(child).trailing(element) }
    public func trailing(_ child: El<State>) -> Self { var c = self; c.element = child; return c }
    /// Gaps are included. Add the measured widths of any custom children.
    public func size(_ k: Kit) -> Vec2 {
        badge.size(k, customLeading: leadingElement != nil, customTrailing: true)
    }
    public func measureWidth(_ k: Kit) -> Float { size(k).x }
    public func build(_ k: Kit) -> El<State> { badge.build(k, leading: leadingElement, trailing: element) }
}

/// Hairline horizontal or vertical separator (`rune_kit::Divider`).
public struct Divider: Sendable {
    public enum Orientation: Sendable, Hashable {
        case horizontal
        case vertical
    }

    public var orientation: Orientation

    public init(orientation: Orientation = .horizontal) {
        self.orientation = orientation
    }

    public static func horizontal() -> Divider {
        Divider(orientation: .horizontal)
    }

    public static func vertical() -> Divider {
        Divider(orientation: .vertical)
    }

    public func build<State>(_ k: Kit) -> El<State> {
        let thickness = k.dividerThickness()
        switch orientation {
        case .horizontal:
            return el().role(.separator).wFull().h(thickness).bg(k.c.borderBase)
        case .vertical:
            return el().role(.separator).w(thickness).hFull().bg(k.c.borderBase)
        }
    }
}

// MARK: - Field (`rune_kit::field`)

/// Labelled form field wrapper with optional info icon, prefix, and suffix (`rune_kit::Field`).
public struct Field<State> {
    public static var infoIcon: SVGIcon {
        let d = "M13 13H3V3H13V13ZM6.46777 6.81641V7.81641H7.5791V11.3721H8.5791V6.81641H6.46777ZM7.30078 4.62891V5.62891H8.85645V4.62891H7.30078Z"
        return SVGIcon(
            viewBox: 16,
            paths: [d],
            strokeWidth: nil,
            body: "<path fill-rule=\"evenodd\" d=\"\(d)\" fill=\"currentColor\"/>"
        )
    }

    public var labelText: String?
    public var hasInfo: Bool = false
    public var prefixText: String?
    public var suffixText: String?
    public var errorText: String?
    public var controlEl: El<State>?

    public init() {}

    public func label(_ text: String) -> Field<State> {
        var copy = self
        copy.labelText = text
        return copy
    }

    public func info(_ on: Bool = true) -> Field<State> {
        var copy = self
        copy.hasInfo = on
        return copy
    }

    public func prefix(_ text: String) -> Field<State> {
        var copy = self
        copy.prefixText = text
        return copy
    }

    public func suffix(_ text: String) -> Field<State> {
        var copy = self
        copy.suffixText = text
        return copy
    }

    public func control(_ el: El<State>) -> Field<State> {
        var copy = self
        copy.controlEl = el
        return copy
    }

    public func error(_ text: String) -> Self { errorOpt(text) }

    public func errorOpt(_ text: String?) -> Self {
        var copy = self
        copy.errorText = text.flatMap(kitNonblank)
        return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        let error = errorText.flatMap(kitNonblank)
        let trailing = error == nil ? suffixText : (controlEl == nil ? error : nil)
        var out = Headless.FieldGroup<State>(col().gap(8).wFull().itemsStart())
            .labelOpt(labelText).descriptionOpt(prefixText).descriptionOpt(trailing).build()
        let labelHeight = k.textSize(16), asideHeight = k.textSize(11)
        if let labelText {
            var labelRow: El<State> = row().key("label").wFull().minH(labelHeight).gap(4).centerY()
                .child(text(labelText).key("text").font(k.ty.uiMedium.lh(labelHeight)).color(c.textBase))
            if hasInfo {
                labelRow = labelRow.child(
                    icon(Field<State>.infoIcon, size: labelHeight).key("info").color(c.iconMuted).a11yHidden()
                )
            }
            out = out.child(labelRow.a11yHidden())
        }
        func aside(_ key: String, _ value: String) -> El<State> {
            text(value).key(key).wFull().minH(asideHeight)
                .font(k.ty.small.lh(asideHeight)).color(c.textMuted).wrapText().a11yHidden()
        }
        if let prefixText { out = out.child(aside("prefix", prefixText)) }
        if let controlEl {
            let control = error.map { Headless.FieldGroup.attachError(controlEl, $0) } ?? controlEl
            out = out.child(control)
        }
        if let error {
            let issue: El<State> = text(error).key("error").role("label").wFull().minH(asideHeight)
                .font(k.ty.smallMedium.lh(asideHeight)).color(c.danger.fg).wrapText()
            out = out.child(Headless.TextField.errorLiveRegion(issue))
        } else if let suffixText {
            out = out.child(aside("suffix", suffixText))
        }
        return out
    }
}

// MARK: - Card (`rune_kit::card`)

/// Left-accented card container (`rune_kit::Card`).
public struct Card<State> {
    public var accentColor: Color?
    public var titleText: String?
    public var titleIcon: SVGIcon?
    public var descriptionText: String?
    public var actions: [El<State>] = []
    public var children: [El<State>] = []

    public init() {}

    public func accent(_ color: Color) -> Card<State> {
        var copy = self
        copy.accentColor = color
        return copy
    }

    public func title(_ title: String, icon: SVGIcon? = nil) -> Card<State> {
        var copy = self
        copy.titleText = title
        copy.titleIcon = icon
        return copy
    }

    public func description(_ text: String) -> Card<State> {
        var copy = self
        copy.descriptionText = text
        return copy
    }

    public func action(_ el: El<State>) -> Card<State> {
        var copy = self
        copy.actions.append(el)
        return copy
    }

    public func child(_ el: El<State>) -> Card<State> {
        var copy = self
        copy.children.append(el)
        return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        let accent = accentColor ?? c.iconBase
        var body: El<State> = col()
            .key("body")
            .grow(1)
            .shrink(1)
            .pt(10)
            .pb(10)
            .pl(8)
            .pr(12)
        if titleText != nil {
            body = body.gap(8)
        }

        if let titleText {
            let leading: El<State> = {
                if let titleIcon {
                    return icon(titleIcon, size: k.textSize(14)).color(accent)
                }
                return icon(k.glyph.dash, size: k.textSize(14)).color(c.textFaint)
            }()
            body = body.child(
                row()
                    .key("title")
                    .gap(8)
                    .centerY()
                    .child(row().size(k.textSize(16), k.textSize(16)).center().child(leading).a11yHidden())
                    .child(text(titleText).font(k.ty.bodyMedium).color(c.textBase))
            )
        }
        if let descriptionText {
            body = body.child(
                text(descriptionText)
                    .key("description")
                    .font(k.ty.body)
                    .color(c.textMuted)
                    .wrapText()
                    .wFull()
            )
        }
        if !children.isEmpty {
            body = body.children(children)
        }
        if !actions.isEmpty {
            let indent: Float = titleText == nil ? 0 : 24
            body = body.child(row().key("actions").pl(indent).gap(8).children(actions))
        }

        let rule: El<State> = el()
            .key("rule")
            .w(2)
            .my(8)
            .rounded(2)
            .bg(accent)
            .a11yHidden()

        var root: El<State> = row()
            .role(.group)
            .wFull()
            .itemsStretch()
            .rounded(k.radius.md)
            .child(rule)
            .child(body)
        if let titleText {
            root = root.label(titleText)
        }
        return root
    }
}

// MARK: - Collapsible & Accordion (`rune_kit::collapsible`, `rune_kit::accordion`)

/// Single disclosure section (`rune_kit::Collapsible`).
public struct Collapsible<State> {
    public var titleText: String
    private var accessibleLabel: String?
    public var isOpen: Bool
    public var isGhost: Bool = false
    public var arrowAlwaysVisible: Bool = false
    public var arrowAtEnd: Bool = false
    private var arrowSizeOverride: Float?
    private var controlSizeValue: ControlSize?
    private var titleRenderer: ((TextStyle, Color) -> El<State>)?
    public var arrowIconSize: Float {
        get { arrowSizeOverride ?? 14 }
        set { arrowSizeOverride = kitNonNeg(newValue) }
    }
    public var leadingEls: [El<State>] = []
    public var trailingEls: [El<State>] = []
    public var children: [El<State>] = []
    public var visualState: ControlVisualState = .rest
    public var isDisabled: Bool {
        get { visualState == .disabled }
        set {
            if newValue { visualState = .disabled }
            else if visualState == .disabled { visualState = .rest }
        }
    }
    public var onToggleHandler: ((inout State, inout Tx) -> Void)?

    public init(_ title: String, isOpen: Bool = false) {
        self.titleText = title
        self.isOpen = isOpen
    }

    public func ghost(_ on: Bool = true) -> Collapsible<State> {
        var copy = self
        copy.isGhost = on
        return copy
    }

    public func controlSize(_ size: ControlSize) -> Self {
        var copy = self
        copy.controlSizeValue = size
        return copy
    }

    public func leading(_ el: El<State>) -> Self {
        var copy = self
        copy.leadingEls.append(el)
        return copy
    }

    /// Sets a spoken name for both the trigger and its content region.
    /// Whitespace-only labels restore the visible title as the accessible name.
    public func a11yLabel(_ label: String) -> Self {
        var copy = self
        copy.accessibleLabel = kitNonblank(label)
        return copy
    }

    /// Draw custom title content while retaining the plain title for accessibility.
    public func titleWith(_ render: @escaping (TextStyle, Color) -> El<State>) -> Self {
        var copy = self
        copy.titleRenderer = render
        return copy
    }

    /// Draws the arrow while closed and not hovered too (`Collapsible::arrow_always`).
    public func arrowAlways(_ on: Bool = true) -> Collapsible<State> {
        var copy = self
        copy.arrowAlwaysVisible = on
        return copy
    }

    /// Places the arrow at the end of the trigger row before any trailing content (`Collapsible::arrow_end`).
    public func arrowEnd(_ on: Bool = true) -> Collapsible<State> {
        var copy = self
        copy.arrowAtEnd = on
        return copy
    }

    /// Sets the arrow icon size in points (default `14.0`; box stays at least `24.0`; `Collapsible::arrow_size`).
    public func arrowSize(_ size: Float) -> Collapsible<State> {
        var copy = self
        copy.arrowIconSize = max(0.0, size)
        return copy
    }

    /// Adds trailing content beside the trigger in the header row without toggling on press (`Collapsible::trailing`).
    public func trailing(_ el: El<State>) -> Collapsible<State> {
        var copy = self
        copy.trailingEls.append(el)
        return copy
    }

    public func child(_ el: El<State>) -> Collapsible<State> {
        var copy = self
        copy.children.append(el)
        return copy
    }

    public func children(_ els: [El<State>]) -> Collapsible<State> {
        var copy = self
        copy.children.append(contentsOf: els)
        return copy
    }

    public func state(_ s: ControlVisualState) -> Collapsible<State> {
        var copy = self
        copy.visualState = s
        return copy
    }

    public func disabled(_ d: Bool = true) -> Collapsible<State> {
        d ? state(.disabled) : self
    }

    public func onToggle(_ f: @escaping (inout State) -> Void) -> Collapsible<State> {
        onToggle { s, _ in f(&s) }
    }

    public func onToggle(_ f: @escaping (inout State, inout Tx) -> Void) -> Collapsible<State> {
        var copy = self
        copy.onToggleHandler = f
        return copy
    }

    public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onToggle(f) }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        let (gap, glyphSize, box, font): (Float, Float, Float, TextStyle) = switch controlSizeValue {
        case .mini: (4, 10, 16, k.ty.smallMedium)
        case .small, .sm: (6, 12, 16, k.ty.smallMedium)
        case .regular, .md: (6, 12, 20, k.ty.textSmallMedium)
        case .large, .lg, .extraLarge, nil: (8, 14, 24, k.ty.textSmallMedium)
        }
        let height = controlSizeValue.map { kitNonNeg(k.buttonMetrics($0).height) } ?? k.disclosureHeaderHeight()
        let showArrow = arrowAlwaysVisible || isOpen || visualState == .hover
        let size = arrowSizeOverride ?? k.textSize(glyphSize)
        let arrowBox = max(size, k.textSize(box))
        let arrow: El<State> = row()
            .key("arrow").size(arrowBox, arrowBox).center().opacity(showArrow ? 1 : 0)
            .child(icon(k.glyph.triangleRight, size: size)
                .color(c.iconWeaker)
                .iconRotation(isOpen ? .pi / 2 : 0)
                .mirrorInRtl()
                .tokenMotion(k.motion.disclosure))

        var labelRow: El<State> = row().gap(gap).centerY()
        if !leadingEls.isEmpty {
            labelRow = labelRow.child(row().key("leading").gap(gap).centerY().children(leadingEls))
        }
        let title = titleRenderer?(font, c.stdText) ?? text(titleText).key("title").font(font).color(c.stdText)
        labelRow = labelRow.child(title)
        if arrowAtEnd { labelRow = labelRow.wFull().child(spacer()) }
        labelRow = labelRow.child(arrow)

        let hasTrailing = !trailingEls.isEmpty
        var triggerBase: El<State> = row().h(height).rounded(k.radiusSm()).centerY().child(labelRow.a11yHidden())
        triggerBase = hasTrailing ? triggerBase.grow(1).minW(0) : triggerBase.wFull()
        var disclosure = Headless.Disclosure<State>("", open: isOpen)
            .triggerKey("trigger").contentKey("content").label(accessibleLabel ?? titleText).disabled(isDisabled)
            .trigger(k.focusRing(triggerBase, 2, 2))
            .contentWith { col().wFull().children(children) }
        if let onToggleHandler { disclosure = disclosure.onToggleTx(onToggleHandler) }
        let (trigger, content) = disclosure.buildParts()
        let header: El<State> = if hasTrailing {
            row().key("header").wFull().h(height).gap(gap).centerY()
                .child(trigger)
                .child(row().key("trailing").gap(gap).centerY().children(trailingEls))
        } else {
            trigger
        }
        var root: El<State> = col().role(.group).wFull().rounded(k.radiusMd()).child(header)
        if let content { root = root.child(content) }
        return root
    }
}

/// Fluent item in an `Accordion` (`rune_kit::AccordionItem`).
public struct AccordionSection<State> {
    public var titleText: String
    public var acceptsReturn = false
    public var isExpanded: Bool = false
    public var children: [El<State>] = []
    public var visualState: ControlVisualState = .rest
    public var isDisabled: Bool {
        get { visualState == .disabled }
        set {
            if newValue { visualState = .disabled }
            else if visualState == .disabled { visualState = .rest }
        }
    }
    public var onToggleHandler: ((inout State, inout Tx) -> Void)?

    public init(_ title: String) {
        self.titleText = title
    }

    public func expanded(_ on: Bool = true) -> AccordionSection<State> {
        var copy = self
        copy.isExpanded = on
        return copy
    }

    public func child(_ el: El<State>) -> AccordionSection<State> {
        var copy = self
        copy.children.append(el)
        return copy
    }

    public func children(_ els: [El<State>]) -> AccordionSection<State> {
        var copy = self
        copy.children.append(contentsOf: els)
        return copy
    }

    public func state(_ s: ControlVisualState) -> AccordionSection<State> {
        var copy = self
        copy.visualState = s
        return copy
    }

    public func disabled(_ d: Bool = true) -> AccordionSection<State> {
        var copy = self
        copy.isDisabled = d
        return copy
    }

    /// Let Return toggle this section even when the surrounding Swift
    /// desktop view reserves Return for its default action.
    public func pressOnReturn(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.acceptsReturn = enabled
        return copy
    }

    public func onToggle(_ f: @escaping (inout State) -> Void) -> AccordionSection<State> {
        onToggle { s, _ in f(&s) }
    }

    public func onToggleTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onToggle(f) }

    public func onToggle(_ f: @escaping (inout State, inout Tx) -> Void) -> AccordionSection<State> {
        var copy = self
        copy.onToggleHandler = f
        return copy
    }
}

/// Connected stack of collapsible `AccordionSection`s (`rune_kit::Accordion`).
public struct Accordion<State> {
    public typealias Item = AccordionSection<State>

    public var sections: [AccordionSection<State>] = []
    public var widthValue: Float?

    public init() {}

    public func item(_ section: AccordionSection<State>) -> Accordion<State> {
        var copy = self
        copy.sections.append(section)
        return copy
    }

    public func item(
        _ legacy: AccordionItem<State>,
        expanded: Bool = false,
        disabled: Bool = false,
        onToggle: ((inout State, inout Tx) -> Void)? = nil
    ) -> Accordion<State> {
        var section = AccordionSection<State>(legacy.title)
            .expanded(expanded)
            .disabled(disabled)
            .child(legacy.content())
        if let onToggle {
            section = section.onToggle(onToggle)
        }
        return item(section)
    }

    public func width(_ w: Float?) -> Accordion<State> {
        var copy = self
        copy.widthValue = w
        return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        var root: El<State> = col().role(.group).itemsStretch()
        if let widthValue {
            root = root.w(widthValue)
        } else {
            root = root.wFull()
        }

        let count = sections.count
        for (i, sec) in sections.enumerated() {
            let enabled = !sec.isDisabled
            let top: Float = (i == 0) ? k.radius.lg : 0.0
            let bottom: Float = (i == count - 1 && !sec.isExpanded) ? k.radius.lg : 0.0

            var trigger: El<State> = row()
                .h(k.disclosureHeaderHeight())
                .px(12)
                .py(8)
                .centerY()
                .justifyBetween()
                .corners(top, top, bottom, bottom)
                .bg(sec.visualState == .hover ? c.hover : c.bgBase)
                .border(1.0, c.borderBase)
                .animate(k.motion.control)
                .child(text(sec.titleText).key("title").font(k.ty.textSmall).color(c.textBase).a11yHidden())

            if sec.visualState == .rest {
                trigger = k.applyHoverMotion(trigger.hover(c.hover))
            }
            var disclosure = Headless.Disclosure<State>("", open: sec.isExpanded)
                .triggerKey("trigger").contentKey("content")
                .label(sec.titleText).disabled(!enabled)
                .trigger(k.focusRing(trigger, 2, -2))
                .contentWith {
                    let radius: Float = i == count - 1 ? k.radius.lg : 0
                    return col().corners(0, 0, radius, radius)
                        .bg(c.layer01).border(1, c.borderBase).mt(-1).pt(1)
                        .children(sec.children)
                }
            if let onToggle = sec.onToggleHandler { disclosure = disclosure.onToggleTx(onToggle) }
            let parts = disclosure.buildParts()
            // Sibling sections reuse "content", so the button cannot name
            // a unique target with a global controls relation.
            var itemEl: El<State> = col().key("item\(i)").itemsStretch()
                .child(parts.trigger.controls("").pressOnReturn(enabled && sec.acceptsReturn))
            if i > 0 { itemEl = itemEl.mt(-1) }
            if let content = parts.content {
                itemEl = itemEl.child(col().key("content-clip").clipSoft(0).child(content))
            }
            root = root.child(itemEl)
        }
        return root
    }
}

// MARK: - TextInput, TextArea & TextField (`rune_kit::text_input`)

/// Shared shell painting (`controls/text_input/mod.rs:22-47`): base fill, input elevation,
/// hover overlay, `Kit.forced` high-contrast borders/outline, or `FieldMetrics` focus/invalid ring
/// and disabled dimming.
internal func applyFieldBoxShell<State>(
    _ k: Kit,
    _ element: El<State>,
    state: ControlVisualState,
    invalid: Bool,
    focused: Bool
) -> El<State> {
    let c = k.c
    let m = k.fieldMetrics()
    let hover = state == .hover && !invalid && !focused
    var out = k.hoverSurface(
        element.rounded(m.radius).animate(k.motion.control),
        base: c.bgBase,
        hover: c.hover,
        forcedHover: hover,
        liveHover: state == .rest && !invalid && !focused
    )

    if state == .disabled {
        return k.disabledDim(out.shadows(k.shadowLayers(k.elevation.effectiveInput())), true)
    }
    if let highlight = k.forced {
        out = invalid
            ? out.dashedBorder(2.0, c.textBase, dash: 4.0, gap: 3.0)
            : out.border(1.0, c.textBase)
        if focused || state == .focus {
            return out.outline(width: 2.0, offset: 2.0, color: highlight)
        }
        return out.focusWithinRing(highlight, width: 2.0, offset: 2.0)
    }
    if invalid {
        return out.outline(width: m.focusWidth, offset: m.focusOffset, color: c.danger.fg)
    }
    if focused || state == .focus {
        return out.outline(width: m.focusWidth, offset: m.focusOffset, color: c.borderFocus)
    }
    return out
        .shadows(k.shadowLayers(k.elevation.effectiveInput()))
        .focusWithinRing(c.borderFocus, width: m.focusWidth, offset: m.focusOffset)
}

/// Shared field chrome for `TextInput`, `TextArea`, and `NumberField` (`controls/text_input/mod.rs:52-64`):
/// a plain field draws only a forced-colors focus outline plus disabled dimming, while a boxed
/// field delegates to `applyFieldBoxShell`.
internal func applyFieldShell<State>(
    _ k: Kit,
    _ element: El<State>,
    plain: Bool,
    state: ControlVisualState,
    invalid: Bool,
    focused: Bool
) -> El<State> {
    let disabled = state == .disabled
    if plain {
        var out = element
        if let highlight = k.forced, !disabled {
            if focused || state == .focus {
                out = out.outline(width: 2.0, offset: 2.0, color: highlight)
            } else {
                out = out.focusWithinRing(highlight, width: 2.0, offset: 2.0)
            }
        }
        return k.disabledDim(out, disabled)
    }
    return applyFieldBoxShell(k, element, state: state, invalid: invalid && !disabled, focused: focused && !disabled)
}

private func nearestCaretOffset(
    edit: TextEdit,
    local: Vec2,
    elementSize: Vec2,
    leftInset: Float,
    rightInset: Float,
    fontSize: Float,
    multiline: Bool = false,
    lineHeight: Float = 17.5,
    topPadding: Float = 8.0
) -> Int {
    let end = edit.text.utf8.count
    guard end > 0 else { return 0 }
    if multiline {
        let lines = edit.displayString.split(separator: "\n", omittingEmptySubsequences: false)
        let lineCount = max(1, lines.count)
        let textBottom = min(
            max(topPadding + lineHeight, elementSize.y - topPadding),
            topPadding + Float(lineCount) * lineHeight
        )
        if local.y > textBottom || local.x >= elementSize.x - rightInset {
            return end
        }
        if local.x <= leftInset && local.y <= topPadding + lineHeight {
            return 0
        }
        if local.y <= topPadding {
            let firstLineWidth = Float(lines.first?.count ?? 0) * (fontSize * 0.55)
            let lineEndX = min(max(leftInset, elementSize.x - rightInset), leftInset + firstLineWidth)
            return local.x > (leftInset + lineEndX) * 0.5 ? end : 0
        }
        return (local.y - topPadding) >= (textBottom - local.y) ? end : 0
    }
    if local.x <= leftInset {
        return 0
    }
    let estTextWidth = Float(edit.displayString.count) * (fontSize * 0.55)
    let textEndX = min(max(leftInset, elementSize.x - rightInset), leftInset + estTextWidth)
    if local.x >= textEndX {
        return end
    }
    return local.x > (leftInset + textEndX) * 0.5 ? end : 0
}

private func resolvedInputKey<State>(
    explicit: String?,
    editKeyPath: WritableKeyPath<State, TextEdit>?
) -> String {
    if let explicit { return explicit }
    guard let editKeyPath else { return "input" }
    return "input-\(UInt(bitPattern: editKeyPath.hashValue))"
}

/// Snapshot fields can be rebound to an optional or erased editor by EditActs.
/// A bound path still reads from the model at dispatch time.
private func editorSource<State>(
    key: String, path: WritableKeyPath<State, TextEdit>?, snapshot: TextEdit?
) -> El<State> {
    if let path { return Rune.textInput(key: key, path) }
    let edit = snapshot ?? TextEdit()
    return Rune.textInput(key: key, editAccess(get: { _ in edit }, set: { _, _ in }))
}

/// The shared editor has a relative name in a portable trace. Composed
/// controls can replace it through EditActs. Forward pointer focus and
/// focus chrome to the actual mounted key in either case.
private func mountedEditorKey<State>(_ field: inout El<State>, sourceKey: String) -> String {
    let key = field.keyId ?? sourceKey
    if key.utf8.elementsEqual(sourceKey.utf8) { field = field.traceKey("input") }
    return key
}

internal func kitRichStyle(_ k: Kit) -> RichStyle {
    RichStyle(
        codeFg: nil,
        codeBg: k.c.layer03,
        codeBlockBg: k.c.layer02,
        link: k.c.textAccent,
        quoteBar: k.c.borderStrong,
        marker: k.c.textMuted
    )
}

private struct InputRichModifiers {
    var direction: Direction?
    var authoredSpans: [RichSpan]?
    var richStyleOverride: RichStyle?
    var lineFillsList: [LineFill] = []
    var pillIconLookup: ((String) -> SVGIcon?)?
    var pillImageLookup: ((String) -> Pixels?)?
    var pillInlineImageLookup: ((String) -> InlineImage?)?
    var pillStyleLookup: ((String) -> PillStyle)?
    var pillColorsPair: (Color, Color?)?
    var pillCopyTextLookup: ((String) -> String?)?
    var caretColorValue: Color?
    var caretBlinkEnabled: Bool?
    var selectionColorValue: Color?
    var selectionStyleValue: SelectionStyle?
    var inputModeValue: InputMode?
    var autofillHint: Autofill?
    /// Code-block and display-transform builders forwarded in call order (`rich_forwarders!`).
    var visualEdits: [InputVisualEdit] = []

    func apply<State>(to field: El<State>, kit k: Kit) -> El<State> {
        var f = field.richStyle(richStyleOverride ?? kitRichStyle(k))
        if let direction { f = f.dir(direction) }
        if let authoredSpans { f = f.spans(authoredSpans) }
        if !lineFillsList.isEmpty { f = f.lineFills(lineFillsList) }
        if let pillIconLookup { f = f.pillIcon(pillIconLookup) }
        if let pillImageLookup { f = f.pillImage(pillImageLookup) }
        if let pillInlineImageLookup { f = f.pillInlineImage(pillInlineImageLookup) }
        if let pillStyleLookup { f = f.pillStyle(pillStyleLookup) }
        if let (bg, fg) = pillColorsPair { f = f.pillColors(bg, fg) }
        if let pillCopyTextLookup { f = f.pillCopyText(pillCopyTextLookup) }
        if let caretColorValue { f = f.caretColor(caretColorValue) }
        if let caretBlinkEnabled { f = f.caretBlink(caretBlinkEnabled) }
        if let selectionColorValue { f = f.selectionColor(selectionColorValue) }
        if let selectionStyleValue { f = f.selectionStyle(selectionStyleValue) }
        if let inputModeValue { f = f.inputMode(inputModeValue) }
        if let autofillHint { f = f.autofill(autofillHint) }
        for edit in visualEdits { f = edit.apply(to: f) }
        return f
    }
}

/// One forwarded inner-text builder (`text_input/mod.rs` `rich_forwarders!`, upstream 19d4ccfee,
/// 226090a5e, 17b7cc5ac).
private enum InputVisualEdit {
    case textSubstitutions(TextSubstitutions)
    case smartQuotes(Bool)
    case smartDashes(Bool)
    case textReplacement(Bool)
    case codeBlockStyle(CodeBlockStyle)
    case codeLineNumbers(Bool)
    case codePadding(Float, Float)
    case codeSpacing(Float)
    case codeLineNumberColor(Color)
    case codeGutterDivider(Color)
    case noWrapRanges([Range<Int>])
    case conceal([Range<Int>])
    case replaceRange(Range<Int>, String)
    case replaceRanges([(Range<Int>, String)])
    case textByteOrder(Bool)

    func apply<State>(to e: El<State>) -> El<State> {
        switch self {
        case .textSubstitutions(let options): e.textSubstitutions(options)
        case .smartQuotes(let on): e.smartQuotes(on)
        case .smartDashes(let on): e.smartDashes(on)
        case .textReplacement(let on): e.textReplacement(on)
        case .codeBlockStyle(let s): e.codeBlockStyle(s)
        case .codeLineNumbers(let on): e.codeLineNumbers(on)
        case .codePadding(let x, let y): e.codePadding(x, y)
        case .codeSpacing(let y): e.codeSpacing(y)
        case .codeLineNumberColor(let c): e.codeLineNumberColor(c)
        case .codeGutterDivider(let c): e.codeGutterDivider(c)
        case .noWrapRanges(let ranges): e.noWrapRanges(ranges)
        case .conceal(let ranges): e.conceal(ranges)
        case .replaceRange(let r, let s): e.replaceRange(r, s)
        case .replaceRanges(let list): e.replaceRanges(list)
        case .textByteOrder(let on): e.textByteOrder(on)
        }
    }
}

private struct InputHookModifiers<State> {
    var onSecondaryPressHandler: ((inout State, PointerPress, inout Tx) -> Void)?
    var onInputPasteHandler: ((inout State, ClipboardContent, inout Tx) -> Bool)?
    var onInputCopyHandler: ((inout State, Bool, inout Tx) -> ClipboardContent?)?
    var onInputSelectionHandler: ((inout State, inout Tx) -> Void)?
    var onPillPressHandler: ((inout State, String, PointerPress, inout Tx) -> Bool)?
    var onPillSecondaryHandler: ((inout State, String, PointerPress, inout Tx) -> Bool)?
    var fieldMenuConfig: (
        build: (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: (inout State, String, FieldMenuContext, inout Tx) -> Void
    )?
    var onBlurHandler: ((inout State, inout Tx) -> Void)?
    var onFocusChangeHandler: ((inout State, Bool, inout Tx) -> Void)?

    func apply(to field: El<State>) -> El<State> {
        var f = field
        if let onSecondaryPressHandler { f = f.onSecondaryClick(onSecondaryPressHandler) }
        if let onInputPasteHandler { f = f.onInputPaste(onInputPasteHandler) }
        if let onInputCopyHandler { f = f.onInputCopy(onInputCopyHandler) }
        if let onInputSelectionHandler { f = f.onInputSelection(onInputSelectionHandler) }
        if let onPillPressHandler { f = f.onPillPress(onPillPressHandler) }
        if let onPillSecondaryHandler { f = f.onPillSecondary(onPillSecondaryHandler) }
        if let cfg = fieldMenuConfig { f = f.fieldMenu(cfg.build, onPick: cfg.onPick) }
        if let onBlurHandler { f = f.onFocusLost(onBlurHandler) }
        if let onFocusChangeHandler { f = f.onFocusChange(onFocusChangeHandler) }
        return f
    }
}

public struct TextInput<State> {
    public var key: String?
    /// The model key path for a directly bound editor. Nil for snapshot constructors.
    public var editKeyPath: WritableKeyPath<State, TextEdit>!
    private var snapshot: TextEdit?
    public var placeholderText: String = ""
    public var labelText: String?
    /// The editor's accessible description (`TextInput::description`); `nil` leaves it unset.
    public var descriptionText: String?
    public var isPlain: Bool = false
    public var trailingEl: El<State>?
    public var hasCopyButton: Bool = false
    public var hasClearButton: Bool = false
    public var isLarge: Bool = false
    public var styleOverride: TextStyle?
    public var heightOverride: Float?
    public var widthOverride: Float? = 280.0
    public var leadingIconSVG: SVGIcon?
    private var leadingSizeOverride: Float?
    public var leadingIconSizeValue: Float {
        get { leadingSizeOverride ?? 16 }
        set { leadingSizeOverride = max(1, kitNonNeg(newValue)) }
    }
    public var leadingEl: El<State>?
    public var clearLabel: String?
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var autoCompleteMode: AutoComplete?
    public var activeDescendantKey: String?
    public var visualState: ControlVisualState = .rest
    public var isFocusedOverride: Bool?
    public var isSecure: Bool = false
    public var isRevealed: Bool = false
    public var isSpellcheck: Bool = false
    public var revealsCaretOnFocus: Bool = false
    public var animatesEditLayout: Bool = false
    public var onChangeHandler: ((inout State, String, inout Tx) -> Void)?
    public var onSubmitHandler: ((inout State, String, inout Tx) -> Void)?
    public var onActionHandler: ((inout State, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?
    private var richModifiers = InputRichModifiers()
    private var hookModifiers = InputHookModifiers<State>()
    public var editActions = Headless.EditActs<State>()

    public init(key: String? = nil, _ editKeyPath: WritableKeyPath<State, TextEdit>) {
        self.key = key
        self.editKeyPath = editKeyPath
    }

    /// The current display value. Use onEdit, onEditOpt or onEditLens to mutate the owner.
    public init(key: String? = nil, _ edit: TextEdit) {
        self.key = key
        self.snapshot = edit
    }

    public func placeholder(_ p: String) -> TextInput<State> {
        var copy = self; copy.placeholderText = p; return copy
    }

    public func label(_ l: String) -> TextInput<State> {
        var copy = self; copy.labelText = l; return copy
    }

    /// Help or a validation error for the inner editor, separate from its name
    /// (`TextInput::description`, #1015): read by assistive technology as the editor's description.
    public func description(_ text: String) -> TextInput<State> {
        var copy = self; copy.descriptionText = text; return copy
    }

    public func plain(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isPlain = on; return copy
    }

    public func trailing(_ el: El<State>) -> TextInput<State> {
        var copy = self; copy.trailingEl = el; return copy
    }

    public func copyButton(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.hasCopyButton = on; return copy
    }

    public func clearButton(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.hasClearButton = on; return copy
    }

    public func large(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isLarge = on; return copy
    }

    public func textStyle(_ style: TextStyle) -> TextInput<State> {
        var copy = self; copy.styleOverride = style; return copy
    }

    public func height(_ h: Float) -> TextInput<State> {
        var copy = self; copy.heightOverride = max(1.0, h); return copy
    }

    public func width(_ w: Float?) -> TextInput<State> {
        var copy = self; copy.widthOverride = w; return copy
    }

    public func leadingIcon(_ svg: SVGIcon) -> TextInput<State> {
        var copy = self; copy.leadingIconSVG = svg; copy.leadingEl = nil; return copy
    }

    public func leading(_ element: El<State>) -> Self {
        var copy = self; copy.leadingEl = element; copy.leadingIconSVG = nil; return copy
    }

    public func clearButtonLabel(_ label: String) -> Self {
        var copy = self; copy.clearLabel = kitNonblank(label); return copy
    }

    public func leadingIconSize(_ size: Float) -> TextInput<State> {
        var copy = self; copy.leadingIconSizeValue = max(1.0, size); return copy
    }

    public func invalid(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isInvalid = on; return copy
    }

    /// Make the field read-only (`TextInput::read_only`): keeps focus, navigation, selection, and Copy.
    public func readOnly(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isReadOnly = on; return copy
    }

    /// How typing in this field suggests or completes values (`TextInput::auto_complete`).
    public func autoComplete(_ mode: AutoComplete) -> TextInput<State> {
        var copy = self; copy.autoCompleteMode = mode; return copy
    }

    public func activeDescendant(_ key: String?) -> TextInput<State> {
        var copy = self; copy.activeDescendantKey = key; return copy
    }

    public func state(_ s: ControlVisualState) -> TextInput<State> {
        var copy = self; copy.visualState = s; return copy
    }

    public func disabled(_ d: Bool = true) -> TextInput<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        return copy
    }

    public func focused(_ f: Bool = true) -> TextInput<State> {
        var copy = self; copy.isFocusedOverride = f; return copy
    }

    public func secure(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isSecure = on; return copy
    }

    public func revealed(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isRevealed = on; return copy
    }

    public func spellcheck(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.isSpellcheck = on; return copy
    }

    /// Scroll enclosing scroll viewports to bring the caret into view on focus (`TextInput::reveal_caret_on_focus`).
    public func revealCaretOnFocus(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.revealsCaretOnFocus = on; return copy
    }

    public func animateEditLayout(_ on: Bool = true) -> TextInput<State> {
        var copy = self; copy.animatesEditLayout = on; return copy
    }

    public func onChange(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    public func onSubmit(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.onSubmitHandler = f; return copy
    }

    public func onAction(_ f: @escaping (inout State) -> Void) -> TextInput<State> {
        onAction { s, _ in f(&s) }
    }

    public func onAction(_ f: @escaping (inout State, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.onActionHandler = f; return copy
    }

    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> TextInput<State> {
        var copy = self; copy.onKeyHandler = f; return copy
    }

    public func onSecondaryPress(_ f: @escaping (inout State, PointerPress, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onSecondaryPressHandler = f; return copy
    }

    public func onInputPaste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onInputPasteHandler = f; return copy
    }

    public func onInputCopy(_ f: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onInputCopyHandler = f; return copy
    }

    public func onInputSelection(_ f: @escaping (inout State, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onInputSelectionHandler = f; return copy
    }

    public func onPillPress(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onPillPressHandler = f; return copy
    }

    public func onPillSecondary(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onPillSecondaryHandler = f; return copy
    }

    public func fieldMenu(
        _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
    ) -> TextInput<State> {
        var copy = self; copy.hookModifiers.fieldMenuConfig = (build, onPick); return copy
    }

    public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onBlurHandler = f; return copy
    }

    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> TextInput<State> {
        var copy = self; copy.hookModifiers.onFocusChangeHandler = f; return copy
    }

    public func dir(_ dir: Direction) -> TextInput<State> {
        var copy = self; copy.richModifiers.direction = dir; return copy
    }

    public func spans(_ spans: [RichSpan]) -> TextInput<State> {
        var copy = self; copy.richModifiers.authoredSpans = spans; return copy
    }

    public func decorations(_ spans: [RichSpan]) -> TextInput<State> {
        self.spans(spans)
    }

    public func richStyle(_ style: RichStyle) -> TextInput<State> {
        var copy = self; copy.richModifiers.richStyleOverride = style; return copy
    }

    public func lineFill(_ fill: LineFill) -> TextInput<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(fill); return copy
    }

    public func lineFills(_ fills: [LineFill]) -> TextInput<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(contentsOf: fills); return copy
    }

    public func pillIcon(_ icon: @escaping (String) -> SVGIcon?) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillIconLookup = icon; return copy
    }

    public func pillImage(_ image: @escaping (String) -> Pixels?) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillImageLookup = image; return copy
    }

    public func pillInlineImage(_ image: @escaping (String) -> InlineImage?) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillInlineImageLookup = image; return copy
    }

    public func pillStyle(_ style: @escaping (String) -> PillStyle) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillStyleLookup = style; return copy
    }

    public func pillColors(_ bg: Color, _ fg: Color? = nil) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillColorsPair = (bg, fg); return copy
    }

    public func pillCopyText(_ lookup: @escaping (String) -> String?) -> TextInput<State> {
        var copy = self; copy.richModifiers.pillCopyTextLookup = lookup; return copy
    }

    /// The insertion caret colour, keeping the kit's selection highlight (`El.caretColor`).
    public func caretColor(_ color: Color) -> TextInput<State> {
        var copy = self; copy.richModifiers.caretColorValue = color; return copy
    }

    /// Whether the insertion caret blinks while focused (`El.caretBlink`). On by default.
    public func caretBlink(_ on: Bool) -> TextInput<State> {
        var copy = self; copy.richModifiers.caretBlinkEnabled = on; return copy
    }

    /// The text selection highlight colour, keeping the caret colour (`El.selectionColor`).
    public func selectionColor(_ color: Color) -> TextInput<State> {
        var copy = self; copy.richModifiers.selectionColorValue = color; return copy
    }

    /// Active and inactive selection highlight and glyph ink (`El.selectionStyle`).
    /// Takes precedence over `selectionColor(_:)`.
    public func selectionStyle(_ style: SelectionStyle) -> TextInput<State> {
        var copy = self; copy.richModifiers.selectionStyleValue = style; return copy
    }

    public func textSubstitutions(_ options: TextSubstitutions) -> TextInput<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textSubstitutions(options))
        return copy
    }

    public func smartQuotes(_ on: Bool = true) -> TextInput<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartQuotes(on))
        return copy
    }

    public func smartDashes(_ on: Bool = true) -> TextInput<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartDashes(on))
        return copy
    }

    public func textReplacement(_ on: Bool = true) -> TextInput<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textReplacement(on))
        return copy
    }

    public func inputMode(_ mode: InputMode) -> TextInput<State> {
        var copy = self; copy.richModifiers.inputModeValue = mode; return copy
    }

    public func autofill(_ hint: Autofill) -> TextInput<State> {
        var copy = self; copy.richModifiers.autofillHint = hint; return copy
    }

    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        build(k, state: nil, cx: cx)
    }

    /// Supplying the current state also hides copy when the model itself is secure.
    public func build(_ k: Kit, state: State?, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let red = isInvalid && !disabled && (k.invalidText || isPlain)
        let ink = red ? c.danger.fg : c.textBase
        let hint = red ? c.danger.fg : k.fieldPlaceholderColor()
        let style = styleOverride ?? k.ty.uiCompact
        let m = k.fieldMetrics()
        let base: Float = isLarge ? m.largeHeight : m.height
        let linePx = style.resolvedLineHeight
        let height = heightOverride.map { max($0, linePx) } ?? max(base, linePx + 12.0)

        let sourceKey = resolvedInputKey(explicit: key.map { "\($0)-input" }, editKeyPath: editKeyPath)
        var field: El<State> = editorSource(key: sourceKey, path: editKeyPath, snapshot: snapshot)
            .singleLine()
            .grow(1.0)
            .shrink(1.0)
            .minW(0)
            .font(style)
            .noWrap()
            .color(ink)
            .placeholder(placeholderText, color: hint)
            .caret(ink, selection: k.selection())
            .secure(isSecure)
            .revealed(isRevealed)
            .spellcheck(isSpellcheck)
            .revealCaretOnFocus(revealsCaretOnFocus)
            .invalid(isInvalid)
            .readOnly(isReadOnly)
            .focusRing(0, offset: 0, .transparent)
        field = richModifiers.apply(to: field, kit: k)

        field = Headless.TextField.wrap(field)
            .labelOpt(labelText).placeholderText(placeholderText).descriptionOpt(descriptionText)
            .autoCompleteOpt(autoCompleteMode).activeDescendant(activeDescendantKey)
            .disabled(disabled).build()
        if animatesEditLayout {
            field = field.animateLayout(k.motion.control).animateEditLayout()
        }
        if !disabled {
            if let onChangeHandler { field = field.onChange(onChangeHandler) }
            if let onSubmitHandler { field = field.onSubmit(onSubmitHandler) }
            if let onKeyHandler { field = field.onInputKey(onKeyHandler) }
            field = hookModifiers.apply(to: field)
        }

        field = editActions.apply(field, disabled: disabled)
        let inputKey = mountedEditorKey(&field, sourceKey: sourceKey)
        let editLens = field.handlers.editLens
        let leadingSize = leadingSizeOverride ?? k.textSize(16)
        var valueRow: El<State> = row()
            .key("value")
            .grow(1.0)
            .shrink(1.0)
            .minW(0)
            .gap(6.0)
            .centerY()
            .clipRounded(0.0)
        if let leadingIconSVG {
            valueRow = valueRow.child(
                el()
                    .key("leading")
                    .pl(m.paddingX)
                    .center()
                    .child(icon(leadingIconSVG, size: leadingSize).color(c.iconMuted))
                    .a11yHidden()
            )
        } else if let leadingEl {
            valueRow = valueRow.child(
                row().key("leading").pl(m.paddingX).alignSelf(.center).centerY().child(leadingEl)
            )
        } else {
            valueRow = valueRow.child(el().w(max(0.0, m.paddingX - 6.0)))
        }
        valueRow = valueRow.child(field)

        var e: El<State> = row()
            .role(.textInput)
            .h(height)
            .pr(m.paddingX)
            .gap(8.0)
            .child(valueRow)

        if let key {
            e = e.key(key)
        }
        if let widthOverride {
            e = e.w(widthOverride)
        } else {
            e = e.wFull()
        }

        if let trailingEl {
            e = e.child(row().key("trailing").alignSelf(.center).centerY().child(trailingEl))
        }

        let secureModel = hasCopyButton && (snapshot?.isSecure == true || state.map { editLens?.get($0).isSecure == true } == true)
        if (hasCopyButton && !isSecure && !secureModel) || hasClearButton {
            let (glyph, baseSide, rad): (SVGIcon, Float, Float) = hasClearButton
                ? (k.glyph.clear, 28.0, k.radius.md)
                : (k.glyph.copy, 20.0, k.radius.sm)
            let help = hasClearButton ? clearLabel.flatMap(kitNonblank) : nil
            let actionLabel = help ?? RuneLabels.shared.label(for: hasClearButton ? .clear : .copy)
            let glyphSize = k.textSize(16)
            let side = baseSide + glyphSize - 16
            var btn: El<State> = row()
                .key(key.map { "\($0)-action" } ?? "action").traceKey("action")
                .role(.button)
                .label(actionLabel)
                .size(side, side)
                .alignSelf(.center)
                .center()
                .rounded(rad)
                // Inside, clear of the field's edge it sits on (`text-input.css`, opencode#64909).
                .focusRing(2.0, offset: -2.0, c.borderFocus)
                .child(icon(glyph, size: glyphSize).color(c.iconMuted))
            if let help { btn = btn.help(help) }
            if hasClearButton {
                btn = btn.mr(-m.paddingX)
            }
            if disabled {
                btn = btn.disabled(true)
            } else {
                btn = k.interactive(btn.hit(true))
                    .onClick { [onActionHandler, hasClearButton] s, tx in
                        guard hasClearButton || editLens?.get(s).isSecure != true else { return }
                        onActionHandler?(&s, &tx)
                    }
                    .focusable(false)
            }
            e = e.child(btn)
        }

        if !disabled, let editLens {
            let reader = editActions.reader
            let leftInset: Float = leadingIconSVG != nil ? (m.paddingX + leadingSize + 6.0) : m.paddingX
            let rightInset = m.paddingX
            let fontSize = style.size
            e = e.onPointerDown { s, press, tx in
                if let reader, reader(s) == nil { return }
                var edit = editLens.get(s)
                let offset = nearestCaretOffset(
                    edit: edit,
                    local: press.local,
                    elementSize: press.elementSize,
                    leftInset: leftInset,
                    rightInset: rightInset,
                    fontSize: fontSize
                )
                edit.setCursor(utf8Offset: offset, extendSelection: false)
                editLens.set(&s, edit)
                tx.focus(inputKey)
            }
        }

        let focused = (isFocusedOverride ?? cx?.isFocused(inputKey) ?? false) && !disabled
        return applyFieldShell(k, e, plain: isPlain, state: visualState, invalid: isInvalid && !disabled, focused: focused)
    }
}

private enum AreaScrollBarMode: Sendable {
    case none
    case kit
    case styled(KitScrollBarStyle)
}

/// Multi-line text area (`rune_kit::TextArea`): 80pt minimum, 17.5pt line height, 8pt padding
/// (or `Kit.metrics.textArea` / `Kit.metrics.textAreaMinHeight`), optional `autoGrow`, `maxHeight`,
/// `plain`, `trailing`, and `scrollBar`.
/// Multiline layout submits on Return by default. For document editing, call
/// `returnInsertsNewline()` to keep Return in the field.
public struct TextArea<State> {
    public var key: String?
    /// The model key path for a directly bound editor. Nil for snapshot constructors.
    public var editKeyPath: WritableKeyPath<State, TextEdit>!
    private var snapshot: TextEdit?
    public var placeholderText: String = ""
    public var labelText: String?
    public var descriptionText: String?
    public var widthOverride: Float? = 280.0
    public var rowCount: Int = 3
    public var growBounds: (min: Int, max: Int)?
    public var maxHeightValue: Float?
    public var isPlain: Bool = false
    public var trailingEl: El<State>?
    private var scrollBarMode: AreaScrollBarMode = .none
    public var isInvalid: Bool = false
    public var isReadOnly: Bool = false
    public var visualState: ControlVisualState = .rest
    public var isFocusedOverride: Bool?
    public var isSecure: Bool = false
    public var isRevealed: Bool = false
    public var isSpellcheck: Bool = false
    public var usesLineHomeEnd: Bool = false
    public var revealsCaretOnFocus: Bool = false
    public var wrapsAnywhere: Bool = false
    public var animatesEditLayout: Bool = false
    public var onChangeHandler: ((inout State, String, inout Tx) -> Void)?
    public var onSubmitHandler: ((inout State, String, inout Tx) -> Void)?
    public var onKeyHandler: ((inout State, KeyEvent, inout Tx) -> Bool)?
    private var richModifiers = InputRichModifiers()
    private var hookModifiers = InputHookModifiers<State>()
    public var editActions = Headless.EditActs<State>()

    public init(key: String? = nil, _ editKeyPath: WritableKeyPath<State, TextEdit>) {
        self.key = key
        self.editKeyPath = editKeyPath
    }

    /// The current display value. Use onEdit, onEditOpt or onEditLens to mutate the owner.
    public init(key: String? = nil, _ edit: TextEdit) {
        self.key = key
        self.snapshot = edit
    }

    public func placeholder(_ p: String) -> TextArea<State> {
        var copy = self; copy.placeholderText = p; return copy
    }

    public func label(_ l: String) -> TextArea<State> {
        var copy = self; copy.labelText = l; return copy
    }

    /// Help or a validation error for the inner editor, separate from its name (`TextArea::description`).
    public func description(_ text: String) -> TextArea<State> {
        var copy = self; copy.descriptionText = text; return copy
    }

    public func width(_ w: Float?) -> TextArea<State> {
        var copy = self; copy.widthOverride = w; return copy
    }

    public func rows(_ r: Int) -> TextArea<State> {
        var copy = self; copy.rowCount = max(1, r); return copy
    }

    public func autoGrow(_ minRows: Int, _ maxRows: Int) -> TextArea<State> {
        let minR = max(1, minRows)
        var copy = self
        copy.growBounds = (minR, max(minR, maxRows))
        return copy
    }

    public func maxHeight(_ h: Float) -> TextArea<State> {
        var copy = self; copy.maxHeightValue = h; return copy
    }

    /// Borderless multi-line field (`TextArea::plain`).
    public func plain(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isPlain = on; return copy
    }

    /// Trailing accessory element anchored at bottom-end beside the viewport (`TextArea::trailing`).
    public func trailing(_ el: El<State>) -> TextArea<State> {
        var copy = self; copy.trailingEl = el; return copy
    }

    /// Draws a kit scroll bar on the internal scroll viewport (`TextArea::scroll_bar`).
    public func scrollBar(_ on: Bool = true) -> TextArea<State> {
        var copy = self
        copy.scrollBarMode = on ? .kit : .none
        return copy
    }

    /// Draws a styled scroll bar on the internal scroll viewport (`TextArea::scroll_bar_styled`).
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> TextArea<State> {
        var copy = self
        copy.scrollBarMode = .styled(style)
        return copy
    }

    public func animateEditLayout(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.animatesEditLayout = on; return copy
    }

    public func wrapAnywhere(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.wrapsAnywhere = on; return copy
    }

    public func invalid(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isInvalid = on; return copy
    }

    public func readOnly(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isReadOnly = on; return copy
    }

    public func state(_ s: ControlVisualState) -> TextArea<State> {
        var copy = self; copy.visualState = s; return copy
    }

    public func disabled(_ d: Bool = true) -> TextArea<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        return copy
    }

    public func focused(_ f: Bool = true) -> TextArea<State> {
        var copy = self; copy.isFocusedOverride = f; return copy
    }

    public func secure(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isSecure = on; return copy
    }

    public func revealed(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isRevealed = on; return copy
    }

    public func spellcheck(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.isSpellcheck = on; return copy
    }

    /// Use visual line start/end for plain `Home`/`End` on macOS (`TextArea::line_home_end`).
    private var keyPreview: ((inout State, KeyEvent, inout Tx) -> Bool)?
    public var sticksToBottom = false

    public func stickBottom(_ on: Bool = true) -> Self {
        var copy = self; copy.sticksToBottom = on; return copy
    }

    public func returnInsertsNewline(_ on: Bool = true) -> Self {
        var copy = self; copy.editActions.visual { $0.returnInsertsNewline(on) }; return copy
    }

    /// Capture on the outer field, before the editor or a trailing child handles the key.
    public func onKeyPreview(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> Self {
        var copy = self; copy.keyPreview = f; return copy
    }

    public func lineHomeEnd(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.usesLineHomeEnd = on; return copy
    }

    /// Scroll enclosing viewports to reveal caret on focus (`TextArea::reveal_caret_on_focus`).
    public func revealCaretOnFocus(_ on: Bool = true) -> TextArea<State> {
        var copy = self; copy.revealsCaretOnFocus = on; return copy
    }

    public func onChange(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    public func onSubmit(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.onSubmitHandler = f; return copy
    }

    public func onKey(_ f: @escaping (inout State, KeyEvent, inout Tx) -> Bool) -> TextArea<State> {
        var copy = self; copy.onKeyHandler = f; return copy
    }

    public func onSecondaryPress(_ f: @escaping (inout State, PointerPress, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onSecondaryPressHandler = f; return copy
    }

    public func onInputPaste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onInputPasteHandler = f; return copy
    }

    public func onInputCopy(_ f: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onInputCopyHandler = f; return copy
    }

    public func onInputSelection(_ f: @escaping (inout State, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onInputSelectionHandler = f; return copy
    }

    public func onPillPress(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onPillPressHandler = f; return copy
    }

    public func onPillSecondary(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onPillSecondaryHandler = f; return copy
    }

    public func fieldMenu(
        _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
    ) -> TextArea<State> {
        var copy = self; copy.hookModifiers.fieldMenuConfig = (build, onPick); return copy
    }

    public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onBlurHandler = f; return copy
    }

    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> TextArea<State> {
        var copy = self; copy.hookModifiers.onFocusChangeHandler = f; return copy
    }

    public func dir(_ dir: Direction) -> TextArea<State> {
        var copy = self; copy.richModifiers.direction = dir; return copy
    }

    public func spans(_ spans: [RichSpan]) -> TextArea<State> {
        var copy = self; copy.richModifiers.authoredSpans = spans; return copy
    }

    public func decorations(_ spans: [RichSpan]) -> TextArea<State> {
        self.spans(spans)
    }

    public func richStyle(_ style: RichStyle) -> TextArea<State> {
        var copy = self; copy.richModifiers.richStyleOverride = style; return copy
    }

    public func lineFill(_ fill: LineFill) -> TextArea<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(fill); return copy
    }

    public func lineFills(_ fills: [LineFill]) -> TextArea<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(contentsOf: fills); return copy
    }

    public func pillIcon(_ icon: @escaping (String) -> SVGIcon?) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillIconLookup = icon; return copy
    }

    public func pillImage(_ image: @escaping (String) -> Pixels?) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillImageLookup = image; return copy
    }

    public func pillInlineImage(_ image: @escaping (String) -> InlineImage?) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillInlineImageLookup = image; return copy
    }

    public func pillStyle(_ style: @escaping (String) -> PillStyle) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillStyleLookup = style; return copy
    }

    public func pillColors(_ bg: Color, _ fg: Color? = nil) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillColorsPair = (bg, fg); return copy
    }

    public func pillCopyText(_ lookup: @escaping (String) -> String?) -> TextArea<State> {
        var copy = self; copy.richModifiers.pillCopyTextLookup = lookup; return copy
    }

    /// The insertion caret colour, keeping the kit's selection highlight (`El.caretColor`).
    public func caretColor(_ color: Color) -> TextArea<State> {
        var copy = self; copy.richModifiers.caretColorValue = color; return copy
    }

    /// Whether the insertion caret blinks while focused (`El.caretBlink`). On by default.
    public func caretBlink(_ on: Bool) -> TextArea<State> {
        var copy = self; copy.richModifiers.caretBlinkEnabled = on; return copy
    }

    /// The text selection highlight colour, keeping the caret colour (`El.selectionColor`).
    public func selectionColor(_ color: Color) -> TextArea<State> {
        var copy = self; copy.richModifiers.selectionColorValue = color; return copy
    }

    /// Active and inactive selection highlight and glyph ink (`El.selectionStyle`).
    /// Takes precedence over `selectionColor(_:)`.
    public func selectionStyle(_ style: SelectionStyle) -> TextArea<State> {
        var copy = self; copy.richModifiers.selectionStyleValue = style; return copy
    }

    public func textSubstitutions(_ options: TextSubstitutions) -> TextArea<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textSubstitutions(options))
        return copy
    }

    public func smartQuotes(_ on: Bool = true) -> TextArea<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartQuotes(on))
        return copy
    }

    public func smartDashes(_ on: Bool = true) -> TextArea<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartDashes(on))
        return copy
    }

    public func textReplacement(_ on: Bool = true) -> TextArea<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textReplacement(on))
        return copy
    }

    public func inputMode(_ mode: InputMode) -> TextArea<State> {
        var copy = self; copy.richModifiers.inputModeValue = mode; return copy
    }

    public func autofill(_ hint: Autofill) -> TextArea<State> {
        var copy = self; copy.richModifiers.autofillHint = hint; return copy
    }

    public func build(_ k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let metrics = k.textAreaMetrics()
        let style = metrics.style
        let padding = metrics.padding
        let minHeight = k.textAreaMinHeight()
        let line = style.resolvedLineHeight
        let red = isInvalid && !disabled && (k.invalidText || isPlain)
        let ink = red ? c.danger.fg : c.textBase
        let hint = red ? c.danger.fg : k.fieldPlaceholderColor()

        let sourceKey = resolvedInputKey(explicit: key.map { "\($0)-input" }, editKeyPath: editKeyPath)
        var field: El<State> = editorSource(key: sourceKey, path: editKeyPath, snapshot: snapshot)
            .wFull()
            .font(style)
            .wrapText()
            .color(ink)
            .placeholder(placeholderText, color: hint)
            .caret(ink, selection: k.selection())
            .secure(isSecure)
            .revealed(isRevealed)
            .spellcheck(isSpellcheck)
            .lineHomeEnd(usesLineHomeEnd)
            .revealCaretOnFocus(revealsCaretOnFocus)
            .invalid(isInvalid)
            .readOnly(isReadOnly)
            .focusRing(0, offset: 0, .transparent)
        field = richModifiers.apply(to: field, kit: k)

        if wrapsAnywhere {
            field = field.wrapAnywhere()
        }

        field = Headless.TextField.wrap(field)
            .labelOpt(labelText).placeholderText(placeholderText).descriptionOpt(descriptionText)
            .disabled(disabled).build()
        if animatesEditLayout {
            field = field.animateLayout(k.motion.control).animateEditLayout()
        }
        if !disabled {
            if let onChangeHandler { field = field.onChange(onChangeHandler) }
            if let onSubmitHandler { field = field.onSubmit(onSubmitHandler) }
            if let onKeyHandler { field = field.onInputKey(onKeyHandler) }
            field = hookModifiers.apply(to: field)
        }

        field = editActions.apply(field, disabled: disabled)
        let inputKey = mountedEditorKey(&field, sourceKey: sourceKey)
        func attachBar(_ viewport: El<State>) -> El<State> {
            switch scrollBarMode {
            case .none: return viewport
            case .kit: return viewport.scrollBar(k)
            case .styled(let style): return viewport.scrollBarStyled(style)
            }
        }

        let content: El<State>
        let minH: Float?
        if let (minRows, maxRows) = growBounds {
            let maxBound: Float = maxHeightValue.map { max(line, min($0, Float(maxRows) * line)) } ?? (Float(maxRows) * line)
            let viewport: El<State> = col()
                .key(key.map { "\($0)-scroll" } ?? "scroll").traceKey("scroll")
                .wFull()
                .shrink(1.0)
                .minH(Float(minRows) * line)
                .maxH(maxBound)
                .scrollY(stickBottom: sticksToBottom)
                .animateLayout(k.motion.control)
                .child(field.animateLayout(k.motion.control).animateEditLayout())
            content = attachBar(viewport)
            minH = nil
        } else if let h = maxHeightValue {
            let maxInner = max(line, h - 2.0 * padding)
            let minInner = min(maxInner, max(Float(rowCount) * line, minHeight - 2.0 * padding))
            let viewport: El<State> = col()
                .key(key.map { "\($0)-scroll" } ?? "scroll").traceKey("scroll")
                .wFull()
                .shrink(1.0)
                .minH(minInner)
                .maxH(maxInner)
                .scrollY(stickBottom: sticksToBottom)
                .child(field.animateLayout(k.motion.control))
            content = attachBar(viewport)
            minH = minInner + 2.0 * padding
        } else {
            content = field
            minH = max(minHeight, Float(rowCount) * line + 2.0 * padding)
        }

        var e: El<State>
        if let trailingEl {
            e = row()
                .role(.textInput)
                .p(padding)
                .gap(8.0)
                .child(content.grow(1.0).shrink(1.0).minW(0))
                .child(row().key("trailing").alignSelf(.end).child(trailingEl))
        } else {
            e = col().role(.textInput).p(padding).child(content)
        }
        if let key {
            e = e.key(key)
        }
        if growBounds != nil {
            e = e.animateLayout(k.motion.control)
        }
        if let minH {
            e = e.minH(minH)
        }
        if let widthOverride {
            e = e.w(widthOverride)
        } else {
            e = e.wFull()
        }

        if !disabled, let editLens = field.handlers.editLens {
            let fontSize = style.size
            e = e.onPointerDown { s, press, tx in
                var edit = editLens.get(s)
                let offset = nearestCaretOffset(
                    edit: edit,
                    local: press.local,
                    elementSize: press.elementSize,
                    leftInset: padding,
                    rightInset: padding,
                    fontSize: fontSize,
                    multiline: true,
                    lineHeight: line,
                    topPadding: padding
                )
                edit.setCursor(utf8Offset: offset, extendSelection: false)
                editLens.set(&s, edit)
                tx.focus(inputKey)
            }
        }

        let focused = (isFocusedOverride ?? cx?.isFocused(inputKey) ?? false) && !disabled
        e = applyFieldShell(k, e, plain: isPlain, state: visualState, invalid: isInvalid && !disabled, focused: focused)
        if !disabled, let keyPreview { e = e.onKeyPreview(keyPreview) }
        return e
    }
}

/// Labelled text field (`rune_kit::TextField`): label above a bordered 32pt input with optional copy/error.
public struct TextField<State> {
    public var key: String?
    public var labelText: String
    public var descriptionText: String?
    /// The model key path for a directly bound editor. Nil for snapshot constructors.
    public var editKeyPath: WritableKeyPath<State, TextEdit>!
    private var snapshot: TextEdit?
    public var placeholderText: String = ""
    public var hidesLabel: Bool = false
    public var isGhost: Bool = false
    public var isMultiline: Bool = false
    public var isCopyable: Bool = false
    public var trailingEl: El<State>?
    public var errorText: String?
    public var visualState: ControlVisualState = .rest
    public var onChangeHandler: ((inout State, String, inout Tx) -> Void)?
    public var onSubmitHandler: ((inout State, String, inout Tx) -> Void)?
    public var onActionHandler: ((inout State, inout Tx) -> Void)?
    private var richModifiers = InputRichModifiers()
    private var hookModifiers = InputHookModifiers<State>()
    public var editActions = Headless.EditActs<State>()

    public init(key: String? = nil, _ label: String, _ editKeyPath: WritableKeyPath<State, TextEdit>) {
        self.key = key
        self.labelText = label
        self.editKeyPath = editKeyPath
    }

    /// The current display value. Use onEdit, onEditOpt or onEditLens to mutate the owner.
    public init(key: String? = nil, _ label: String, _ edit: TextEdit) {
        self.key = key
        self.labelText = label
        self.snapshot = edit
    }

    public func placeholder(_ p: String) -> TextField<State> {
        var copy = self; copy.placeholderText = p; return copy
    }

    public func hideLabel(_ on: Bool = true) -> TextField<State> {
        var copy = self; copy.hidesLabel = on; return copy
    }

    public func ghost(_ on: Bool = true) -> TextField<State> {
        var copy = self; copy.isGhost = on; return copy
    }

    public func multiline(_ on: Bool = true) -> TextField<State> {
        var copy = self; copy.isMultiline = on; return copy
    }

    public func copyable(_ on: Bool = true) -> TextField<State> {
        var copy = self; copy.isCopyable = on; return copy
    }

    public func trailing(_ el: El<State>) -> TextField<State> {
        var copy = self; copy.trailingEl = el; return copy
    }

    /// Help text for the inner editor, separate from its label and `error` (`TextField::description`).
    public func description(_ text: String) -> TextField<State> {
        var copy = self; copy.descriptionText = text; return copy
    }

    public func error(_ msg: String) -> TextField<State> {
        var copy = self; copy.errorText = msg; return copy
    }

    public func disabled(_ d: Bool = true) -> TextField<State> {
        var copy = self
        if d { copy.visualState = .disabled }
        return copy
    }

    public func onChange(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.onChangeHandler = f; return copy
    }

    public func onSubmit(_ f: @escaping (inout State, String, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.onSubmitHandler = f; return copy
    }

    public func onAction(_ f: @escaping (inout State) -> Void) -> TextField<State> {
        onAction { s, _ in f(&s) }
    }

    public func onAction(_ f: @escaping (inout State, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.onActionHandler = f; return copy
    }

    public func onSecondaryPress(_ f: @escaping (inout State, PointerPress, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.hookModifiers.onSecondaryPressHandler = f; return copy
    }

    public func onInputPaste(_ f: @escaping (inout State, ClipboardContent, inout Tx) -> Bool) -> TextField<State> {
        var copy = self; copy.hookModifiers.onInputPasteHandler = f; return copy
    }

    public func onInputCopy(_ f: @escaping (inout State, Bool, inout Tx) -> ClipboardContent?) -> TextField<State> {
        var copy = self; copy.hookModifiers.onInputCopyHandler = f; return copy
    }

    public func onInputSelection(_ f: @escaping (inout State, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.hookModifiers.onInputSelectionHandler = f; return copy
    }

    public func onPillPress(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextField<State> {
        var copy = self; copy.hookModifiers.onPillPressHandler = f; return copy
    }

    public func onPillSecondary(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Bool) -> TextField<State> {
        var copy = self; copy.hookModifiers.onPillSecondaryHandler = f; return copy
    }

    public func fieldMenu(
        _ build: @escaping (inout State, FieldMenuContext, PopupMenu) -> PopupMenu,
        onPick: @escaping (inout State, String, FieldMenuContext, inout Tx) -> Void
    ) -> TextField<State> {
        var copy = self; copy.hookModifiers.fieldMenuConfig = (build, onPick); return copy
    }

    public func onBlur(_ f: @escaping (inout State, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.hookModifiers.onBlurHandler = f; return copy
    }

    public func onFocusChange(_ f: @escaping (inout State, Bool, inout Tx) -> Void) -> TextField<State> {
        var copy = self; copy.hookModifiers.onFocusChangeHandler = f; return copy
    }

    public func dir(_ dir: Direction) -> TextField<State> {
        var copy = self; copy.richModifiers.direction = dir; return copy
    }

    public func spans(_ spans: [RichSpan]) -> TextField<State> {
        var copy = self; copy.richModifiers.authoredSpans = spans; return copy
    }

    public func decorations(_ spans: [RichSpan]) -> TextField<State> {
        self.spans(spans)
    }

    public func richStyle(_ style: RichStyle) -> TextField<State> {
        var copy = self; copy.richModifiers.richStyleOverride = style; return copy
    }

    public func lineFill(_ fill: LineFill) -> TextField<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(fill); return copy
    }

    public func lineFills(_ fills: [LineFill]) -> TextField<State> {
        var copy = self; copy.richModifiers.lineFillsList.append(contentsOf: fills); return copy
    }

    public func pillIcon(_ icon: @escaping (String) -> SVGIcon?) -> TextField<State> {
        var copy = self; copy.richModifiers.pillIconLookup = icon; return copy
    }

    public func pillImage(_ image: @escaping (String) -> Pixels?) -> TextField<State> {
        var copy = self; copy.richModifiers.pillImageLookup = image; return copy
    }

    public func pillInlineImage(_ image: @escaping (String) -> InlineImage?) -> TextField<State> {
        var copy = self; copy.richModifiers.pillInlineImageLookup = image; return copy
    }

    public func pillStyle(_ style: @escaping (String) -> PillStyle) -> TextField<State> {
        var copy = self; copy.richModifiers.pillStyleLookup = style; return copy
    }

    public func pillColors(_ bg: Color, _ fg: Color? = nil) -> TextField<State> {
        var copy = self; copy.richModifiers.pillColorsPair = (bg, fg); return copy
    }

    public func pillCopyText(_ lookup: @escaping (String) -> String?) -> TextField<State> {
        var copy = self; copy.richModifiers.pillCopyTextLookup = lookup; return copy
    }

    /// The insertion caret colour, keeping the kit's selection highlight (`El.caretColor`).
    public func caretColor(_ color: Color) -> TextField<State> {
        var copy = self; copy.richModifiers.caretColorValue = color; return copy
    }

    /// Whether the insertion caret blinks while focused (`El.caretBlink`). On by default.
    public func caretBlink(_ on: Bool) -> TextField<State> {
        var copy = self; copy.richModifiers.caretBlinkEnabled = on; return copy
    }

    /// The text selection highlight colour, keeping the caret colour (`El.selectionColor`).
    public func selectionColor(_ color: Color) -> TextField<State> {
        var copy = self; copy.richModifiers.selectionColorValue = color; return copy
    }

    /// Active and inactive selection highlight and glyph ink (`El.selectionStyle`).
    /// Takes precedence over `selectionColor(_:)`.
    public func selectionStyle(_ style: SelectionStyle) -> TextField<State> {
        var copy = self; copy.richModifiers.selectionStyleValue = style; return copy
    }

    public func textSubstitutions(_ options: TextSubstitutions) -> TextField<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textSubstitutions(options))
        return copy
    }

    public func smartQuotes(_ on: Bool = true) -> TextField<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartQuotes(on))
        return copy
    }

    public func smartDashes(_ on: Bool = true) -> TextField<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.smartDashes(on))
        return copy
    }

    public func textReplacement(_ on: Bool = true) -> TextField<State> {
        var copy = self
        copy.richModifiers.visualEdits.append(.textReplacement(on))
        return copy
    }

    public func inputMode(_ mode: InputMode) -> TextField<State> {
        var copy = self; copy.richModifiers.inputModeValue = mode; return copy
    }

    public func autofill(_ hint: Autofill) -> TextField<State> {
        var copy = self; copy.richModifiers.autofillHint = hint; return copy
    }

    public func build(_ k: Kit) -> El<State> {
        let c = k.c
        let disabled = visualState == .disabled
        let body = k.text(TextStyle(size: 14, weight: 400).lh(21))
        let sourceKey = resolvedInputKey(explicit: key.map { "\($0)-input" }, editKeyPath: editKeyPath)

        var field: El<State> = editorSource(key: sourceKey, path: editKeyPath, snapshot: snapshot)
            .grow(1.0)
            .shrink(1.0)
            .font(body)
            .color(c.textStrong)
            .placeholder(placeholderText, color: c.textWeak)
            .caret(c.textStrong, selection: k.selection())
            .invalid(errorText != nil)
            .focusRing(0, offset: 0, .transparent)
        field = richModifiers.apply(to: field, kit: k)

        field = Headless.TextField.wrap(field).multiline(isMultiline)
            .label(labelText).placeholderText(placeholderText)
            .descriptionOpt(descriptionText).errorOpt(errorText).disabled(disabled).build()
        if isMultiline { field = field.wrapText() }
        if !disabled {
            if let onChangeHandler { field = field.onChange(onChangeHandler) }
            if let onSubmitHandler { field = field.onSubmit(onSubmitHandler) }
            field = hookModifiers.apply(to: field)
        }

        field = editActions.apply(field, disabled: disabled)
        let inputKey = mountedEditorKey(&field, sourceKey: sourceKey)
        var wrapper: El<State> = row()
            .key(key.map { "\($0)-wrapper" } ?? "wrapper").traceKey("wrapper")
            .wFull()
            .minH(k.textSize(32))
            .px(12.0)
            .py(isMultiline ? 6.0 : 0.0)
            .centerY()
            .child(field)

        if !isGhost {
            let (fill, border): (Color, Color) = errorText != nil
                ? (c.danger.bg, c.danger.border)
                : (.transparent, c.borderWeak)
            wrapper = wrapper.rounded(k.radius.md).bg(fill).border(1.0, border)
        }
        if let trailingEl {
            wrapper = wrapper.child(row().key("trailing").alignSelf(.center).centerY().child(trailingEl))
        }
        if isCopyable {
            let glyphSize = k.textSize(16)
            var copyBtn: El<State> = row()
                .key(key.map { "\($0)-copy" } ?? "copy").traceKey("copy")
                .role(.button)
                .label(RuneLabels.shared.label(for: .copy))
                .size(8 + glyphSize, 8 + glyphSize)
                .center()
                .rounded(k.radius.md)
                .child(icon(k.glyph.copy, size: glyphSize).color(c.stdIcon))
            if disabled {
                copyBtn = copyBtn.disabled(true)
            } else {
                copyBtn = k.interactive(copyBtn.hit(true))
                    .onClick { [onActionHandler] s, tx in
                        onActionHandler?(&s, &tx)
                    }
                    .focusable(false)
            }
            wrapper = wrapper.pr(4.0).child(copyBtn)
        }

        if !disabled, let editLens = field.handlers.editLens {
            let isMulti = isMultiline
            wrapper = wrapper.onPointerDown { s, press, tx in
                var edit = editLens.get(s)
                let offset = nearestCaretOffset(
                    edit: edit,
                    local: press.local,
                    elementSize: press.elementSize,
                    leftInset: 12.0,
                    rightInset: 12.0,
                    fontSize: body.size,
                    multiline: isMulti,
                    lineHeight: body.resolvedLineHeight,
                    topPadding: isMulti ? 6.0 : 0.0
                )
                edit.setCursor(utf8Offset: offset, extendSelection: false)
                editLens.set(&s, edit)
                tx.focus(inputKey)
            }
        }

        var root: El<State> = col().role(.textInput).gap(8.0).wFull()
        if let key { root = root.key(key) }
        if !hidesLabel {
            root = root.child(
                text(labelText)
                    .key("label")
                    .font(k.ty.textXsmallMedium)
                    .color(c.textWeak)
                    .a11yHidden()
            )
        }
        root = root.child(wrapper)
        if let errorText {
            root = root.child(
                text(errorText)
                    .key("error")
                    .font(k.ty.textXsmallMedium)
                    .color(c.danger.fg)
                    .wrapText()
                    .wFull()
                    .liveRegion(.assertive)
            )
        }
        return k.disabledDim(root, disabled)
    }
}

extension Kit {
    // MARK: - Text Inputs & Fields

    public func textInputField<State>(
        key: String,
        _ editKeyPath: WritableKeyPath<State, TextEdit>,
        placeholder placeholderText: String = "",
        leadingIcon: SVGIcon? = nil,
        invalid: Bool = false,
        onChange: ((inout State, String, inout Tx) -> Void)? = nil,
        onSubmit: ((inout State, String, inout Tx) -> Void)? = nil
    ) -> El<State> {
        let borderCol = invalid ? c.danger.border : c.borderBase
        let ringCol = invalid ? c.danger.fg : c.borderFocus

        var inputEl = Rune.textInput(key: key, editKeyPath)
            .singleLine()
            .grow(1)
            .py(6)
            .px(leadingIcon == nil ? 10 : 4)
            .font(ty.ui)
            .color(c.textBase)
            .placeholder(placeholderText, color: fieldPlaceholderColor())
            .caret(c.bgAccent, selection: c.bgAccent.alpha(0.28))
            .focusRing(ringCol, offset: 1.0)

        if let onChange { inputEl = inputEl.onChange(onChange) }
        if let onSubmit { inputEl = inputEl.onSubmit(onSubmit) }

        var wrapper: El<State> = row()
            .key("\(key)-wrap")
            .wFull()
            .minH(34)
            .itemsCenter()
            .rounded(radius.md)
            .bg(c.surfaceWeak)
            .border(1.0, borderCol)

        if let svg = leadingIcon {
            wrapper = wrapper.child(
                row().pl(10).pr(4).center().child(icon(svg, size: 14).color(c.iconMuted))
            )
        }
        return wrapper.child(inputEl)
    }

    public func textArea<State>(
        key: String,
        _ editKeyPath: WritableKeyPath<State, TextEdit>,
        placeholder placeholderText: String = "",
        minHeight: Float = 84,
        invalid: Bool = false,
        onChange: ((inout State, String, inout Tx) -> Void)? = nil
    ) -> El<State> {
        let borderCol = invalid ? c.danger.border : c.borderBase
        var inputEl = Rune.textInput(key: key, editKeyPath)
            .wFull()
            .minH(minHeight)
            .p(10)
            .rounded(radius.md)
            .bg(c.surfaceWeak)
            .border(1.0, borderCol)
            .font(ty.body)
            .color(c.textBase)
            .placeholder(placeholderText, color: fieldPlaceholderColor())
            .caret(c.bgAccent, selection: c.bgAccent.alpha(0.28))
            .focusRing(invalid ? c.danger.fg : c.borderFocus, offset: 1.0)

        if let onChange { inputEl = inputEl.onChange(onChange) }
        return inputEl
    }

    public func field<State>(
        label labelText: String,
        description: String? = nil,
        error: String? = nil,
        control: El<State>
    ) -> El<State> {
        var out: El<State> = col().wFull().gap(6)
        out = out.child(Rune.text(labelText).font(ty.uiMedium).color(c.textBase))
        out = out.child(control)
        if let error, !error.isEmpty {
            out = out.child(Rune.text(error).font(ty.small).color(c.danger.fg))
        } else if let description, !description.isEmpty {
            out = out.child(Rune.text(description).font(ty.small).color(c.textMuted))
        }
        return out
    }

    // MARK: - Badges, Dividers, Cards & Progress

    public func badge<State>(_ labelText: String, tone: BadgeTone = .neutral) -> El<State> {
        let (bgCol, fgCol, borderCol): (Color, Color, Color) = {
            switch tone {
            case .neutral: return (c.layer02, c.textMuted, c.borderMuted)
            case .accent: return (c.bgAccent.alpha(0.16), c.textAccent, c.bgAccent.alpha(0.35))
            case .success: return (c.success.bg, c.success.fg, c.success.border)
            case .warning: return (c.warning.bg, c.warning.fg, c.warning.border)
            case .danger: return (c.danger.bg, c.danger.fg, c.danger.border)
            case .info: return (c.info.bg, c.info.fg, c.info.border)
            }
        }()
        return row()
            .h(20)
            .px(8)
            .center()
            .pill()
            .bg(bgCol)
            .border(1.0, borderCol)
            .child(Rune.text(labelText).font(ty.smallMedium).color(fgCol).noWrap())
    }

    public func badge<State>(
        _ labelText: String,
        variant: BadgeVariant,
        standard: Bool = false,
        highContrast: Bool = false
    ) -> El<State> {
        Badge(labelText).variant(variant).standard(standard).highContrast(highContrast).build(self)
    }

    public func divider<State>() -> El<State> {
        rule(dividerThickness(), c.borderMuted)
    }

    public func dividerVertical<State>() -> El<State> {
        Divider.vertical().build(self)
    }

    public func card<State>(
        key: String? = nil,
        padding: Float = 16,
        _ content: El<State>
    ) -> El<State> {
        var box: El<State> = col()
            .p(padding)
            .rounded(radius.xl)
            .bg(c.surfaceRaised)
            .shadows(shadowLayers(elevation.raised))
            .child(content)
        if let key { box = box.key(key) }
        return box
    }

    public func progress<State>(
        key: String,
        fraction: Float,
        height: Float = 6
    ) -> El<State> {
        let clamped = fraction.clamped(to: 0...1)
        return row()
            .key(key)
            .role(.progress)
            .selected(String(format: "%.0f%%", clamped * 100))
            .wFull()
            .h(height)
            .pill()
            .bg(c.layer02)
            .clip(true)
            .child(
                el()
                    .key("\(key)-bar")
                    .wFrac(clamped)
                    .hFull()
                    .pill()
                    .bg(c.bgAccent)
                    .animateLayout(motion.disclosure)
            )
    }

    public func progressCircle<State>(
        key: String,
        fraction: Float,
        diameter: Float = 24,
        strokeWidth: Float = 2.5
    ) -> El<State> {
        let clamped = fraction.clamped(to: 0...1)
        let r = (diameter - strokeWidth) * 0.5
        let cPt = diameter * 0.5
        var circlePath = VectorPath()
        circlePath.arc(center: Vec2(cPt, cPt), radius: r, startAngle: -.pi * 0.5, endAngle: 1.5 * .pi)
        return el()
            .key(key)
            .role(.progress)
            .square(diameter)
            .shape(.stroke(circlePath, color: c.layer03, width: strokeWidth))
            .shape(.stroke(circlePath, color: c.bgAccent, width: strokeWidth).drawn(clamped))
    }

    // MARK: - Collapsible & Accordion

    public func collapsible<State>(
        key: String,
        title: String,
        isOpen: Bool,
        onToggle: @escaping (inout State, Bool) -> Void,
        content: () -> El<State>
    ) -> El<State> {
        let header: El<State> = row()
            .key("\(key)-header")
            .role(.button)
            .expanded(isOpen)
            .wFull()
            .py(8)
            .px(10)
            .itemsCenter()
            .justifyBetween()
            .rounded(radius.md)
            .hover(c.hover)
            .focusRing(c.borderFocus)
            .onClick { s, _ in onToggle(&s, !isOpen) }
            .child(Rune.text(title).font(ty.uiMedium).color(c.textBase))
            .child(
                icon(KitIcons.chevronRight, size: 14)
                    .key("\(key)-chevron")
                    .color(c.iconMuted)
                    .rotate(isOpen ? (.pi * 0.5) : 0)
                    .animate(motion.control)
            )

        var wrap: El<State> = col()
            .key(key)
            .wFull()
            .animateLayout(LayoutAnim.widthLeads(motion.disclosure))
            .child(header)

        if isOpen {
            wrap = wrap.child(
                col()
                    .key("\(key)-body")
                    .wFull()
                    .px(10)
                    .pb(8)
                    .transition(Transition.reveal(edge: .top).spring(motion.disclosure))
                    .child(content())
            )
        }
        return wrap
    }

    // MARK: - Select, Popover, Menu, Dialog & Toast

    public func select<State, ID: Hashable & CustomStringConvertible>(
        key: String,
        options: [(id: ID, label: String)],
        selected: ID,
        isOpen: Bool,
        onToggleOpen: @escaping (inout State, Bool) -> Void,
        onSelect: @escaping (inout State, ID) -> Void
    ) -> El<State> {
        let currentLabel = options.first(where: { $0.id == selected })?.label ?? ""

        let trigger: El<State> = row()
            .key("\(key)-trigger")
            .role(.button)
            .expanded(isOpen)
            .wFull()
            .h(32)
            .px(10)
            .itemsCenter()
            .justifyBetween()
            .rounded(radius.md)
            .bg(c.bgButtonNeutral)
            .border(1.0, isOpen ? c.borderFocus : c.borderBase)
            .hover(c.hover)
            .focusRing(c.borderFocus)
            .onClick { s, _ in onToggleOpen(&s, !isOpen) }
            .child(Rune.text(currentLabel).font(ty.ui).color(c.textBase).ellipsis())
            .child(icon(KitIcons.chevronDown, size: 14).color(c.iconMuted))

        var root: El<State> = col().key(key).wFull().child(trigger)

        if isOpen {
            var menuList: El<State> = col()
                .key("\(key)-menu")
                .role(.menu)
                .pin(top: 36, right: 0, left: 0)
                .p(4)
                .gap(2)
                .rounded(radius.lg)
                .bg(c.surfaceRaised)
                .shadows(shadowLayers(elevation.floating))
                .z(50)
                .focusGroup(true)
                .transition(Transition.scale(0.96).kitRules().spring(motion.overlay))

            for opt in options {
                let isSel = (opt.id == selected)
                let item: El<State> = row()
                    .key("\(key)-opt-\(opt.id)")
                    .role(.menuItem)
                    .itemSelected(isSel)
                    .wFull()
                    .h(28)
                    .px(8)
                    .itemsCenter()
                    .justifyBetween()
                    .rounded(radius.sm)
                    .bg(isSel ? c.hover : .transparent)
                    .hover(c.hover)
                    .focusRing(c.borderFocus)
                    .onClick { s, _ in
                        onSelect(&s, opt.id)
                        onToggleOpen(&s, false)
                    }
                    .child(Rune.text(opt.label).font(isSel ? ty.uiMedium : ty.ui).color(c.textBase))
                    .child(isSel ? icon(KitIcons.check, size: 13).color(c.textAccent) : nil)

                menuList = menuList.child(item)
            }
            root = root.child(menuList)
        }
        return root
    }

    /// Modal dialog overlay trapping keyboard focus & pointer events (`Kit::dialog`).
    public func dialog<State>(
        key: String,
        title: String,
        description: String? = nil,
        maxWidth: Float = 420,
        onDismiss: @escaping (inout State) -> Void,
        body: El<State>,
        footer: El<State>? = nil
    ) -> El<State> {
        var sheet: El<State> = col()
            .key("\(key)-sheet")
            .role(.dialog)
            .label(title)
            .modal(true)
            .focusable(true)
            .autofocus(true)
            .wFull()
            .maxW(maxWidth)
            .p(20)
            .gap(14)
            .rounded(radius.xl)
            .bg(c.surfaceRaised)
            .shadows(shadowLayers(elevation.overlay))
            .transition(Transition.scale(0.95).kitRules().spring(motion.overlay))
            .onKey { s, ev, _ in
                if ev.key == .escape {
                    onDismiss(&s)
                    return true
                }
                return false
            }

        let header: El<State> = row()
            .wFull()
            .itemsCenter()
            .justifyBetween()
            .child(Rune.text(title).font(ty.bodyMedium).size(16).semibold().color(c.textBase))
            .child(
                iconButton(key: "\(key)-close", svg: KitIcons.close, label: "Close", size: .sm) { s, _ in
                    onDismiss(&s)
                }
            )
        sheet = sheet.child(header)

        if let description {
            sheet = sheet.child(Rune.text(description).font(ty.ui).color(c.textMuted))
        }
        sheet = sheet.child(body)
        if let footer {
            sheet = sheet.child(footer)
        }

        return row()
            .key(key)
            .pin(top: 0, right: 0, bottom: 0, left: 0)
            .p(24)
            .center()
            .bg(c.scrim)
            .z(100)
            .transition(Transition.opacity.spring(motion.overlay))
            .child(sheet)
    }

    public func toast<State>(
        key: String,
        message: String,
        tone: BadgeTone = .neutral,
        onDismiss: ((inout State) -> Void)? = nil
    ) -> El<State> {
        let (bgCol, fgCol, borderCol, leadingSvg): (Color, Color, Color, SVGIcon?) = {
            switch tone {
            case .neutral: return (c.surfaceRaised, c.textBase, c.borderBase, nil)
            case .accent: return (c.surfaceRaised, c.textBase, c.bgAccent.alpha(0.45), KitIcons.info)
            case .success: return (c.success.bg, c.success.fg, c.success.border, KitIcons.check)
            case .warning: return (c.warning.bg, c.warning.fg, c.warning.border, KitIcons.info)
            case .danger: return (c.danger.bg, c.danger.fg, c.danger.border, KitIcons.circleX)
            case .info: return (c.info.bg, c.info.fg, c.info.border, KitIcons.info)
            }
        }()

        var bar: El<State> = row()
            .key(key)
            .px(14)
            .py(10)
            .gap(10)
            .itemsCenter()
            .rounded(radius.lg)
            .bg(bgCol)
            .border(1.0, borderCol)
            .shadows(shadowLayers(elevation.floating))
            .transition(Transition.push(from: .bottom).spring(motion.overlay))

        if let leadingSvg {
            let iconColor = (tone == .accent) ? c.textAccent : fgCol
            bar = bar.child(icon(leadingSvg, size: 15).color(iconColor))
        }
        bar = bar.child(Rune.text(message).font(ty.uiMedium).color(fgCol))

        if let onDismiss {
            bar = bar.child(
                iconButton(key: "\(key)-dismiss", svg: KitIcons.close, label: "Dismiss", size: .sm) { s, _ in
                    onDismiss(&s)
                }
            )
        }
        return bar
    }

    // MARK: - App Shell (`sidebar`, `toolbar`, `splitView`), `tree` & `table`

    public func splitView<State>(
        sidebarWidth: Float = 220,
        sidebar: El<State>,
        detail: El<State>
    ) -> El<State> {
        row()
            .sizeFull()
            .bg(c.page)
            .child(
                col()
                    .w(sidebarWidth)
                    .hFull()
                    .shrink(0)
                    .bg(c.layer01)
                    .borderSides(right: 1.0, color: c.borderMuted)
                    .child(sidebar)
            )
            .child(
                col()
                    .grow(1)
                    .minW(0)
                    .hFull()
                    .bg(c.page)
                    .child(detail)
            )
    }

    public func toolbar<State>(title: String, trailing: El<State>? = nil) -> El<State> {
        row()
            .wFull()
            .h(46)
            .px(16)
            .itemsCenter()
            .justifyBetween()
            .bg(c.page)
            .borderSides(bottom: 1.0, color: c.borderMuted)
            .child(Rune.text(title).font(ty.uiMedium).semibold().color(c.textBase))
            .child(trailing)
    }

    public func tree<State, ID: Hashable & Sendable & CustomStringConvertible>(
        key: String,
        roots: [TreeItem<ID>],
        expanded: Set<ID>,
        selected: ID?,
        onToggleExpand: @escaping (inout State, ID) -> Void,
        onSelect: @escaping (inout State, ID) -> Void
    ) -> El<State> {
        var list: El<State> = col().key(key, byteExact: true).wFull().gap(2).focusGroup(true)

        func emit(_ item: TreeItem<ID>, depth: Int) {
            let isExp: Bool
            let isSel: Bool
            if ID.self == String.self {
                // Set<String> retains a single spelling of canonically equivalent IDs.
                let bytes = item.id.description.utf8
                isExp = expanded.firstIndex(of: item.id).map { expanded[$0].description.utf8.elementsEqual(bytes) } ?? false
                isSel = selected.map { $0.description.utf8.elementsEqual(bytes) } ?? false
            } else {
                isExp = expanded.contains(item.id)
                isSel = selected == item.id
            }
            let indent = Float(depth) * 14.0 + 8.0

            var rowEl: El<State> = row()
                .key("\(key)-\(item.id)", byteExact: ID.self == String.self)
                .role(.listItem)
                .itemSelected(isSel)
                .expanded(item.isFolder ? isExp : nil)
                .wFull()
                .h(28)
                .pl(indent)
                .pr(8)
                .gap(6)
                .itemsCenter()
                .rounded(radius.sm)
                .bg(isSel ? c.bgAccent.alpha(0.16) : .transparent)
                .hover(c.hover)
                .focusRing(c.borderFocus)
                .onClick { s, _ in
                    onSelect(&s, item.id)
                    if item.isFolder {
                        onToggleExpand(&s, item.id)
                    }
                }

            if item.isFolder {
                rowEl = rowEl
                    .child(
                        icon(KitIcons.chevronRight, size: 12)
                            .color(c.iconMuted)
                            .rotate(isExp ? .pi * 0.5 : 0)
                            .animate(motion.control)
                    )
                    .child(icon(KitIcons.folder, size: 14).color(isSel ? c.textAccent : c.iconMuted))
            } else {
                rowEl = rowEl
                    .child(el().w(12).h(12))
                    .child(icon(KitIcons.file, size: 14).color(isSel ? c.textAccent : c.iconFaint))
            }

            rowEl = rowEl.child(
                Rune.text(item.label)
                    .font(isSel ? ty.uiMedium : ty.ui)
                    .color(isSel ? c.textAccent : c.textBase)
                    .ellipsis()
            )
            list = list.child(rowEl)

            if item.isFolder && isExp {
                for child in item.children {
                    emit(child, depth: depth + 1)
                }
            }
        }

        for root in roots {
            emit(root, depth: 0)
        }
        return list
    }

    public func table<State, Row>(
        key: String,
        columns: [TableColumn<Row>],
        rows: [Row]
    ) -> El<State> {
        var headerRow: El<State> = row()
            .wFull()
            .h(32)
            .px(12)
            .itemsCenter()
            .bg(c.layer01)
            .borderSides(bottom: 1.0, color: c.borderBase)

        for colSpec in columns {
            var hCell: El<State> = row().px(6).itemsCenter()
            if let w = colSpec.width {
                hCell = hCell.w(w).shrink(0)
            } else {
                hCell = hCell.grow(colSpec.grow).minW(0)
            }
            hCell = hCell.child(
                Rune.text(colSpec.title)
                    .font(ty.smallMedium)
                    .color(c.textMuted)
                    .textAlign(colSpec.align)
                    .ellipsis()
            )
            headerRow = headerRow.child(hCell)
        }

        var bodyCol: El<State> = col().wFull()
        for (rIdx, rowData) in rows.enumerated() {
            var rEl: El<State> = row()
                .key("\(key)-row-\(rIdx)")
                .wFull()
                .minH(34)
                .px(12)
                .py(6)
                .itemsCenter()
                .hover(c.hover)

            if rIdx + 1 < rows.count {
                rEl = rEl.borderSides(bottom: 1.0, color: c.borderMuted)
            }

            for colSpec in columns {
                var cEl: El<State> = row().px(6).itemsCenter()
                if let w = colSpec.width {
                    cEl = cEl.w(w).shrink(0)
                } else {
                    cEl = cEl.grow(colSpec.grow).minW(0)
                }
                cEl = cEl.child(
                    Rune.text(colSpec.cell(rowData))
                        .font(ty.ui)
                        .color(c.textBase)
                        .textAlign(colSpec.align)
                        .ellipsis()
                )
                rEl = rEl.child(cEl)
            }
            bodyCol = bodyCol.child(rEl)
        }

        return col()
            .key(key)
            .wFull()
            .rounded(radius.lg)
            .bg(c.surfaceRaised)
            .border(1.0, c.borderBase)
            .clip(true)
            .child(headerRow)
            .child(bodyCol)
    }
}

// MARK: - Inner-text forwarders (`text_input/mod.rs` `rich_forwarders!`, 19d4ccfee/226090a5e/17b7cc5ac)

extension TextInput {
    /// Code-block style for the inner text (`El.codeBlockStyle`, 19d4ccfee).
    public func codeBlockStyle(_ style: CodeBlockStyle) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeBlockStyle(style)); return copy
    }

    /// Line numbers in code blocks (`El.codeLineNumbers`, 19d4ccfee).
    public func codeLineNumbers(_ on: Bool) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumbers(on)); return copy
    }

    /// Code-block padding (`El.codePadding`, 19d4ccfee).
    public func codePadding(_ padX: Float, _ padY: Float) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codePadding(padX, padY)); return copy
    }

    /// Space above and below code blocks (`El.codeSpacing`, 19d4ccfee).
    public func codeSpacing(_ marginY: Float) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeSpacing(marginY)); return copy
    }

    /// Code-block line-number colour (`El.codeLineNumberColor`, 19d4ccfee).
    public func codeLineNumberColor(_ color: Color) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumberColor(color)); return copy
    }

    /// Code-block gutter divider colour (`El.codeGutterDivider`, 19d4ccfee).
    public func codeGutterDivider(_ color: Color) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeGutterDivider(color)); return copy
    }

    /// Keeps each authored UTF-8 range on one line when wrapping editable text.
    public func noWrapRanges(_ ranges: [Range<Int>]) -> Self {
        var copy = self; copy.richModifiers.visualEdits.append(.noWrapRanges(ranges)); return copy
    }

    public func noWrapRange(_ range: Range<Int>) -> Self { noWrapRanges([range]) }

    /// Hides these UTF-8 byte ranges from display while keeping them in the model (`El.conceal`, 226090a5e).
    public func conceal(_ ranges: [Range<Int>]) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.conceal(ranges)); return copy
    }

    /// Displays `replacement` in place of `range` without editing the model (`El.replaceRange`, 17b7cc5ac).
    public func replaceRange(_ range: Range<Int>, _ replacement: String) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRange(range, replacement)); return copy
    }

    /// Displays each replacement in place of its range (`El.replaceRanges`, 17b7cc5ac).
    public func replaceRanges(_ replacements: [(Range<Int>, String)]) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRanges(replacements)); return copy
    }

    /// Draws runs in byte order, left to right (`El.textByteOrder`, 17b7cc5ac).
    public func textByteOrder(_ enabled: Bool) -> TextInput<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.textByteOrder(enabled)); return copy
    }
}

extension TextArea {
    /// Code-block style for the inner text (`El.codeBlockStyle`, 19d4ccfee).
    public func codeBlockStyle(_ style: CodeBlockStyle) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeBlockStyle(style)); return copy
    }

    /// Line numbers in code blocks (`El.codeLineNumbers`, 19d4ccfee).
    public func codeLineNumbers(_ on: Bool) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumbers(on)); return copy
    }

    /// Code-block padding (`El.codePadding`, 19d4ccfee).
    public func codePadding(_ padX: Float, _ padY: Float) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codePadding(padX, padY)); return copy
    }

    /// Space above and below code blocks (`El.codeSpacing`, 19d4ccfee).
    public func codeSpacing(_ marginY: Float) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeSpacing(marginY)); return copy
    }

    /// Code-block line-number colour (`El.codeLineNumberColor`, 19d4ccfee).
    public func codeLineNumberColor(_ color: Color) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumberColor(color)); return copy
    }

    /// Code-block gutter divider colour (`El.codeGutterDivider`, 19d4ccfee).
    public func codeGutterDivider(_ color: Color) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeGutterDivider(color)); return copy
    }

    /// Keeps each authored UTF-8 range on one line when wrapping editable text.
    public func noWrapRanges(_ ranges: [Range<Int>]) -> Self {
        var copy = self; copy.richModifiers.visualEdits.append(.noWrapRanges(ranges)); return copy
    }

    public func noWrapRange(_ range: Range<Int>) -> Self { noWrapRanges([range]) }

    /// Hides these UTF-8 byte ranges from display while keeping them in the model (`El.conceal`, 226090a5e).
    public func conceal(_ ranges: [Range<Int>]) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.conceal(ranges)); return copy
    }

    /// Displays `replacement` in place of `range` without editing the model (`El.replaceRange`, 17b7cc5ac).
    public func replaceRange(_ range: Range<Int>, _ replacement: String) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRange(range, replacement)); return copy
    }

    /// Displays each replacement in place of its range (`El.replaceRanges`, 17b7cc5ac).
    public func replaceRanges(_ replacements: [(Range<Int>, String)]) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRanges(replacements)); return copy
    }

    /// Draws runs in byte order, left to right (`El.textByteOrder`, 17b7cc5ac).
    public func textByteOrder(_ enabled: Bool) -> TextArea<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.textByteOrder(enabled)); return copy
    }
}

extension TextField {
    /// Code-block style for the inner text (`El.codeBlockStyle`, 19d4ccfee).
    public func codeBlockStyle(_ style: CodeBlockStyle) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeBlockStyle(style)); return copy
    }

    /// Line numbers in code blocks (`El.codeLineNumbers`, 19d4ccfee).
    public func codeLineNumbers(_ on: Bool) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumbers(on)); return copy
    }

    /// Code-block padding (`El.codePadding`, 19d4ccfee).
    public func codePadding(_ padX: Float, _ padY: Float) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codePadding(padX, padY)); return copy
    }

    /// Space above and below code blocks (`El.codeSpacing`, 19d4ccfee).
    public func codeSpacing(_ marginY: Float) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeSpacing(marginY)); return copy
    }

    /// Code-block line-number colour (`El.codeLineNumberColor`, 19d4ccfee).
    public func codeLineNumberColor(_ color: Color) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeLineNumberColor(color)); return copy
    }

    /// Code-block gutter divider colour (`El.codeGutterDivider`, 19d4ccfee).
    public func codeGutterDivider(_ color: Color) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.codeGutterDivider(color)); return copy
    }

    /// Keeps each authored UTF-8 range on one line when wrapping editable text.
    public func noWrapRanges(_ ranges: [Range<Int>]) -> Self {
        var copy = self; copy.richModifiers.visualEdits.append(.noWrapRanges(ranges)); return copy
    }

    public func noWrapRange(_ range: Range<Int>) -> Self { noWrapRanges([range]) }

    /// Hides these UTF-8 byte ranges from display while keeping them in the model (`El.conceal`, 226090a5e).
    public func conceal(_ ranges: [Range<Int>]) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.conceal(ranges)); return copy
    }

    /// Displays `replacement` in place of `range` without editing the model (`El.replaceRange`, 17b7cc5ac).
    public func replaceRange(_ range: Range<Int>, _ replacement: String) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRange(range, replacement)); return copy
    }

    /// Displays each replacement in place of its range (`El.replaceRanges`, 17b7cc5ac).
    public func replaceRanges(_ replacements: [(Range<Int>, String)]) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.replaceRanges(replacements)); return copy
    }

    /// Draws runs in byte order, left to right (`El.textByteOrder`, 17b7cc5ac).
    public func textByteOrder(_ enabled: Bool) -> TextField<State> {
        var copy = self; copy.richModifiers.visualEdits.append(.textByteOrder(enabled)); return copy
    }
}
