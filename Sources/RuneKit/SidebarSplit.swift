import Foundation
import Rune
import RuneMotion

// MARK: - WindowTitlebar, Toolbar, Sidebar, SplitView & Page (`rune_kit::shell`)

/// Compact desktop window titlebar (`rune_kit::shell::WindowTitlebar`).
public struct WindowTitlebar<State> {
    public static var defaultHeight: Float { 44.0 }

    private var keyId: String
    private var titleText: String?
    private var subtitleText: String?
    private var leadingItems: [El<State>] = []
    private var centerEl: El<State>?
    private var tabsEl: El<State>?
    private var trailingItems: [El<State>] = []
    private var insets: ChromeInsets
    private var heightOverride: Float?
    private var topPaddingValue: Float = 0.0
    private var leadingPaddingValue: Float = 14.0
    private var trailingPaddingValue: Float = 12.0
    private var gapValue: Float = 6.0
    private var hasBottomBorder: Bool = true
    private var fillColor: Color?
    private var directionValue: TextBaseDirection = .ltr

    public init(key: String = "window-titlebar", title: String? = nil) {
        self.keyId = key
        self.titleText = title
        self.insets = ChromeInsets()
    }

    public static func fromInsets(_ insets: ChromeInsets, key: String = "window-titlebar", title: String? = nil, fallback: Float = defaultHeight) -> WindowTitlebar<State> {
        var bar = WindowTitlebar(key: key, title: title)
        bar.insets = insets
        bar.heightOverride = max(insets.height > 0 ? insets.height : fallback, insets.top)
        return bar
    }

    public func key(_ value: String) -> Self { var c = self; c.keyId = value; return c }
    public func fill(_ color: Color) -> Self { bg(color) }
    public func title(_ value: String?) -> Self {
        var copy = self
        copy.titleText = value
        copy.centerEl = nil
        copy.tabsEl = nil
        return copy
    }
    public func subtitle(_ value: String?) -> Self { var c = self; c.subtitleText = value; return c }
    public func leading(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.leadingItems.append(element) }
        else { copy.leadingItems.removeAll() }
        return copy
    }
    public func center(_ element: El<State>?) -> Self {
        var copy = self
        copy.centerEl = element
        copy.titleText = nil
        copy.tabsEl = nil
        return copy
    }
    public func tabs(_ element: El<State>?) -> Self {
        var copy = self
        copy.tabsEl = element
        copy.centerEl = nil
        copy.titleText = nil
        return copy
    }
    public func trailing(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.trailingItems.append(element) }
        else { copy.trailingItems.removeAll() }
        return copy
    }
    public func insets(_ chrome: ChromeInsets) -> Self { var c = self; c.insets = chrome; return c }
    public func height(_ h: Float) -> Self { var c = self; c.heightOverride = max(1, h); return c }
    public func topPadding(_ points: Float) -> Self { var c = self; c.topPaddingValue = max(0, points); return c }
    public func leadingPadding(_ points: Float) -> Self { var c = self; c.leadingPaddingValue = max(0, points); return c }
    public func trailingPadding(_ points: Float) -> Self { var c = self; c.trailingPaddingValue = max(0, points); return c }
    public func gap(_ points: Float) -> Self { var c = self; c.gapValue = max(0, points); return c }
    public func borderBottom(_ show: Bool) -> Self { var c = self; c.hasBottomBorder = show; return c }
    public func bg(_ color: Color) -> Self { var c = self; c.fillColor = color; return c }

    /// The direction the titlebar band sits in (`rune_kit::shell::WindowTitlebar::direction`).
    /// Under `.rtl`, tabs and controls run right-to-left while keeping leading/trailing chrome insets on their physical sides.
    public func direction(_ dir: TextBaseDirection) -> Self { var c = self; c.directionValue = dir; return c }

    public var effectiveHeight: Float {
        max(heightOverride ?? Self.defaultHeight, insets.top)
    }

    public func build(_ k: Kit) -> El<State> {
        let (leftInset, rightInset): (Float, Float) = directionValue == .rtl
            ? (insets.trailing, insets.leading)
            : (insets.leading, insets.trailing)
        var bar: El<State> = row()
            .key(keyId)
            .role(.toolbar)
            .wFull()
            .h(effectiveHeight)
            .pt(topPaddingValue)
            .gap(gapValue)
            .itemsCenter()
            .bg(fillColor ?? k.c.bgDeep)
            .windowDrag()
        if hasBottomBorder { bar = bar.borderSides(bottom: 1, color: k.c.borderMuted) }

        var center = centerEl
        if let titleText, !titleText.isEmpty {
            bar = bar.label(titleText)
            let title: El<State> = text(titleText).key("\(keyId)-title")
                .font(k.ty.uiMedium).color(k.c.textBase).ellipsis().a11yHidden()
            if let subtitleText, !subtitleText.isEmpty {
                center = row().gap(8).itemsCenter().minW(0)
                    .child(title.shrink().minW(0))
                    .child(text(subtitleText).font(k.ty.small).color(k.c.textFaint).ellipsis().shrink())
            } else {
                center = title
            }
        }
        if let center {
            let leading: El<State> = row().key("\(keyId)-leading").grow(1).shrink(0).hFull().itemsCenter()
                .child(row().hFull().pl(leftInset + leadingPaddingValue).gap(gapValue).itemsCenter().children(leadingItems))
            let middle: El<State> = row().key("\(keyId)-center").shrink().minW(0).hFull().center()
                .child(center.shrink())
            let trailing: El<State> = row().key("\(keyId)-trailing").grow(1).shrink(0).hFull().justifyEnd().itemsCenter()
                .child(row().hFull().pr(rightInset + trailingPaddingValue).gap(gapValue).itemsCenter().children(trailingItems))
            return bar.child(leading).child(middle).child(trailing)
        }

        let slot: El<State> = row().key("\(keyId)-tabs").grow(1).shrink().minW(0).hFull().itemsCenter().child(tabsEl)
        return bar.pl(leftInset + leadingPaddingValue).pr(rightInset + trailingPaddingValue)
            .children(leadingItems).child(slot).children(trailingItems)
    }
}

/// Height of a toolbar including the control size adjustment for text scale.
public func toolbarHeight(_ kit: Kit) -> Float { 48 + kit.textSize(28) - 28 }

/// Top workspace toolbar (`rune_kit::shell::Toolbar`, `TOOLBAR_HEIGHT = 48.0`).
public struct Toolbar<State> {
    public static var height: Float { 48.0 }
    public static func height(for kit: Kit) -> Float { toolbarHeight(kit) }

    private var keyId: String
    private var titleText: String?
    private var labelText: String?
    private var subtitleText: String?
    private var leadingItems: [El<State>] = []
    private var centerEl: El<State>?
    private var trailingItems: [El<State>] = []
    fileprivate var leadingInset: Float = 0
    fileprivate var trailingInset: Float = 0
    private var hasBottomBorder: Bool = true
    private var fillColor: Color?
    private var directionValue: TextBaseDirection = .ltr
    private var systemMaterialSpec: (SystemMaterial, MaterialBlendingMode)?

    public init(key: String = "toolbar", title: String? = nil) {
        self.keyId = key
        self.titleText = title
    }

    public func title(_ value: String?) -> Self {
        var copy = self
        copy.titleText = value
        copy.centerEl = nil
        return copy
    }
    /// Explicit accessible name for a custom center or a group of actions.
    /// A blank label falls back to the visible title.
    public func label(_ label: String) -> Self { var c = self; c.labelText = kitNonblank(label); return c }
    public func subtitle(_ value: String?) -> Self { var c = self; c.subtitleText = value; return c }
    public func leading(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.leadingItems.append(element) }
        else { copy.leadingItems.removeAll() }
        return copy
    }
    public func center(_ element: El<State>?) -> Self {
        var copy = self
        copy.centerEl = element
        copy.titleText = nil
        return copy
    }
    public func trailing(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.trailingItems.append(element) }
        else { copy.trailingItems.removeAll() }
        return copy
    }
    public func inset(leading: Float = 0, trailing: Float = 0) -> Self {
        var c = self
        c.leadingInset = max(0, leading)
        c.trailingInset = max(0, trailing)
        return c
    }
    public func borderBottom(_ show: Bool) -> Self { var c = self; c.hasBottomBorder = show; return c }
    public func bg(_ color: Color) -> Self { var c = self; c.fillColor = color; return c }
    public func material(_ material: SystemMaterial, blending: MaterialBlendingMode = .behindWindow) -> Self {
        var c = self
        c.systemMaterialSpec = (material, blending)
        return c
    }

    public func build(_ k: Kit) -> El<State> {
        let gap: Float = 8
        var center = centerEl
        var bar: El<State> = row()
            .key(keyId)
            .role(.toolbar)
            .wFull().h(toolbarHeight(k))
            .itemsCenter()
            .bg(fillColor ?? (systemMaterialSpec != nil ? k.c.bgBase : k.c.page))
            .windowDrag()
        if let systemMaterialSpec {
            bar = bar.systemMaterial(systemMaterialSpec.0, blending: systemMaterialSpec.1)
        }
        if hasBottomBorder { bar = bar.borderSides(bottom: 1, color: k.c.borderMuted) }
        if let name = labelText ?? titleText { bar = bar.label(name) }
        if let titleText, !titleText.isEmpty {
            let title: El<State> = text(titleText).key("\(keyId)-title")
                .font(k.ty.uiMedium).color(k.c.textBase).ellipsis().a11yHidden()
            if let subtitleText, !subtitleText.isEmpty {
                center = col().gap(1).minW(0).shrink()
                    .child(title)
                    .child(text(subtitleText).font(k.ty.small).color(k.c.textFaint).ellipsis().a11yHidden())
            } else {
                center = title
            }
        }
        if let center {
            // Equal flexible wings center the middle until the larger side runs out
            // of room. Then the middle shifts, shrinks, and clips horizontally.
            let leading: El<State> = row().grow(1).shrink(0).hFull().itemsCenter()
                .child(row().key("\(keyId)-leading").hFull().pl(12 + leadingInset)
                    .gap(4).itemsCenter().children(leadingItems))
            let middle: El<State> = row().key("\(keyId)-center").shrink().minW(0).hFull().center().clipX()
                .child(el().w(gap).shrink().minW(0).a11yHidden())
                .child(center.shrink(16_384))
                .child(el().w(gap).shrink().minW(0).a11yHidden())
            let trailing: El<State> = row().grow(1).shrink(0).hFull().justifyEnd().itemsCenter()
                .child(row().key("\(keyId)-trailing").hFull().pr(12 + trailingInset)
                    .gap(4).itemsCenter().children(trailingItems))
            return bar.child(leading).child(middle).child(trailing)
        }

        bar = bar.pl(12 + leadingInset).pr(12 + trailingInset).gap(gap)
        // Let the leading title shrink down to a legible minimum before
        // compressing the actions. Keep the rightmost actions reachable.
        let minimum = leadingItems.isEmpty ? 0 : k.textSize(96)
        // Keep the unkeyed wings at the same positions in both layouts so
        // mounting and removing a center preserves focus on the side controls.
        let leading: El<State> = row().itemsCenter().shrink(16_384).minW(minimum)
            .child(row().key("\(keyId)-leading").gap(4).itemsCenter().shrink().minW(0)
                .children(leadingItems))
        let actions: El<State> = row().key("\(keyId)-trailing").gap(4).itemsCenter()
        let trailing: El<State>
        if trailingItems.isEmpty {
            trailing = row().itemsCenter().child(actions)
        } else {
            let fade = max(k.textSize(16), 2 * gap)
            let ring: Float = 4
            trailing = row().alignSelf(.stretch).shrink().minW(0).ml(-2 * gap).mr(-ring)
                .child(actions.justifyEnd().alignSelf(.stretch).shrink().minW(0)
                    .pl(fade).pr(ring).clipFadeLinear(left: fade).children(trailingItems))
        }
        return bar.child(leading)
            .child(row().key("\(keyId)-spacer").grow(1).a11yHidden())
            .child(trailing)
    }
}

/// Metrics shared by `Sidebar`, `SidebarSection`, and `SidebarRow` (`rune_kit::shell::sidebar`).
public enum SidebarConstants {
    public static let rowHeight: Float = 28.0
    public static let twoLineRowHeight: Float = 40.0
    public static let indent: Float = 16.0
    public static let inset: Float = 8.0
}

/// Status badge/dot/spinner drawn on a `SidebarRow` (`rune_kit::shell::RowStatus`).
public enum RowStatus<State> {
    case none
    case badge(String, tone: BadgeTone = .neutral)
    case count(Int)
    case dot(Color)
    case spinner(label: String? = nil)
    case busy
    case attention
    case unread
    case custom(El<State>)

    public static func other(_ element: El<State>) -> Self { .custom(element) }
}

/// Sidebar header row (`rune_kit::shell::SidebarHeader`).
public struct SidebarHeader<State> {
    private var keyId: String
    private var titleText: String
    private var subtitleText: String?
    private var countValue: Int?
    private var collapsedState: Bool?
    private var leadingEl: El<State>?
    private var trailingEl: El<State>?
    private var onClickFn: ((inout State, inout Tx) -> Void)?
    private var onToggleFn: ((inout State, inout Tx) -> Void)?

    public init(_ title: String) { self.init(key: "section-header", title: title) }

    public init(key: String = "sidebar-header", title: String) {
        self.keyId = key
        self.titleText = title
    }

    public func subtitle(_ value: String?) -> Self { var c = self; c.subtitleText = value; return c }
    public func collapsed(_ value: Bool) -> Self { var c = self; c.collapsedState = value; return c }
    public func count(_ n: Int) -> Self { var c = self; c.countValue = max(0, n); return c }
    public func leading(_ element: El<State>?) -> Self { var c = self; c.leadingEl = element; return c }
    public func trailing(_ element: El<State>?) -> Self { var c = self; c.trailingEl = element; return c }
    public func action(_ element: El<State>?) -> Self { trailing(element) }
    public func onClick(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onClickFn = f
        return c
    }
    public func onToggle(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onToggleFn = f
        if c.collapsedState == nil { c.collapsedState = false }
        return c
    }

    public func build(_ k: Kit) -> El<State> {
        var titleRow: El<State> = row().gap(4).itemsCenter().minW(0)
            .child(text(titleText).font(k.ty.uiMedium).color(k.c.textBase).ellipsis())
        if let countValue {
            titleRow = titleRow.child(
                text("\(countValue)")
                    .key("\(keyId)-count")
                    .font(k.ty.smallMedium)
                    .color(k.c.textFaint)
                    .noWrap()
            )
        }
        if let collapsedState {
            let glyph = collapsedState ? k.glyph.triangleRight : k.glyph.triangleDown
            titleRow = titleRow.child(
                Rune.icon(glyph, size: 12)
                    .key("\(keyId)-disclosure")
                    .color(k.c.iconFaint)
            )
        }
        var titleCol: El<State> = col().grow(1).minW(0).gap(1)
            .child(titleRow)
        if let subtitleText, !subtitleText.isEmpty {
            titleCol = titleCol.child(text(subtitleText).font(k.ty.small).color(k.c.textFaint).ellipsis())
        }
        var header: El<State> = row()
            .key(keyId)
            .label(titleText)
            .wFull()
            .minH(k.textSize(subtitleText == nil && leadingEl == nil ? SidebarConstants.rowHeight : 36))
            .px(SidebarConstants.inset)
            .pt(4)
            .pb(subtitleText == nil && leadingEl == nil ? 0 : 6)
            .gap(8)
            .itemsCenter()
            .rounded(k.radius.sm)
        if let countValue {
            header = header.description("\(countValue) items")
        }
        if let leadingEl { header = header.child(leadingEl) }
        header = header.child(titleCol)
        if let trailingEl { header = header.child(trailingEl) }
        if let onToggleFn {
            header = k.interactive(header)
                .role(.button)
                .expanded(!(collapsedState ?? false))
                .focusable(false)
                .hoverMotion(.none, .none)
                .onClick(onToggleFn)
        } else if let onClickFn {
            header = k.interactive(header).focusRing(k.c.borderFocus).onClick(onClickFn)
        } else {
            header = header.role(.heading)
        }
        return header
    }
}

/// Collapsible section inside a `Sidebar` (`rune_kit::shell::SidebarSection`).
public struct SidebarSection<State> {
    private var keyId: String
    private var titleText: String?
    private var countValue: Int?
    private var collapsible: Bool = false
    private var collapsed: Bool = false
    private var onToggleFn: ((inout State, inout Tx) -> Void)?
    private var trailingEl: El<State>?
    private var items: [El<State>] = []

    public init(_ title: String) { self.init(key: title, title: title) }

    public init(key: String = "sidebar-section", title: String? = nil) {
        self.keyId = key
        self.titleText = title
    }

    public func key(_ key: String) -> Self { var c = self; c.keyId = key; return c }
    public func row(_ child: El<State>) -> Self { self.child(child) }
    public func rows(_ rows: [El<State>]) -> Self { children(rows) }
    public func collapsed(_ collapsed: Bool = true) -> Self { collapsible(true, collapsed: collapsed) }

    public func collapsible(_ enabled: Bool = true, collapsed: Bool = false) -> Self {
        var c = self
        c.collapsible = enabled
        c.collapsed = collapsed
        return c
    }

    public func count(_ n: Int) -> Self {
        var c = self
        c.countValue = max(0, n)
        return c
    }

    public func onToggle(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
        var c = self
        c.onToggleFn = f
        c.collapsible = true
        return c
    }

    public func trailing(_ element: El<State>?) -> Self { var c = self; c.trailingEl = element; return c }
    public func action(_ element: El<State>?) -> Self { trailing(element) }
    public func child(_ rowEl: El<State>) -> Self { var c = self; c.items.append(rowEl); return c }
    public func children(_ rows: [El<State>]) -> Self { var c = self; c.items.append(contentsOf: rows); return c }

    public func build(_ k: Kit) -> El<State> {
        var section: El<State> = col().key(keyId).role(.group).wFull().gap(2)
        if let titleText {
            section = section.label(titleText)
            var header: El<State> = Rune.row()
                .key("\(keyId)-header")
                .role((collapsible && onToggleFn != nil) ? .button : .heading)
                .label(titleText)
                .wFull()
                .h(k.textSize(SidebarConstants.rowHeight))
                .pt(4)
                .px(SidebarConstants.inset)
                .gap(6)
                .itemsCenter()
                .justifyBetween()
            if let countValue {
                header = header.description("\(countValue) items")
            }
            var labelRow: El<State> = Rune.row().gap(4).itemsCenter().grow(1).minW(0)
            if collapsible {
                let glyph = collapsed ? k.glyph.triangleRight : k.glyph.triangleDown
                labelRow = labelRow.child(Rune.icon(glyph, size: 12).color(k.c.iconFaint).a11yHidden())
            }
            labelRow = labelRow.child(
                text(titleText).font(k.ty.smallMedium).color(k.c.textFaint).ellipsis().a11yHidden()
            )
            if let countValue {
                labelRow = labelRow.child(
                    text("\(countValue)").key("\(keyId)-count").font(k.ty.smallMedium).color(k.c.textFaint).noWrap().a11yHidden()
                )
            }
            header = header.child(labelRow)
            if let trailingEl {
                header = header.child(trailingEl)
            }
            if collapsible, let onToggleFn {
                header = k.interactive(header)
                    .rounded(k.radius.sm)
                    .expanded(!collapsed)
                    .focusRing(k.c.borderFocus)
                    .onClick(onToggleFn)
            }
            section = section.child(header.stickyTop())
        }
        if !collapsed && !items.isEmpty {
            section = section.child(col().key("\(keyId)-rows").wFull().gap(2).children(items))
        }
        return section
    }
}

/// Interactive sidebar item row with selection, indentation, status, close, rename & drag reorder
/// (`rune_kit::shell::SidebarRow`).
public struct SidebarRow<State> {
    private var keyId: String
    private var titleText: String
    private var subtitleText: String?
    private var detailText: String?
    private var badgeText: String?
    private var trailingElement: El<State>?
    private var reorderPosition: (index: Int, count: Int)?
    private var leadingEl: El<State>?
    private var leadingIsAvatar: Bool = false
    private var iconSpec: (svg: SVGIcon, color: Color?)?
    private var heightOverride: Float?
    private var titleStyleOverride: TextStyle?
    private var subtitleStyleOverride: TextStyle?
    private var subtitleColorOverride: Color?
    private var indentLevel: Int = 0
    private var selected: Bool = false
    private var active: Bool = false
    private var isDisabled: Bool = false
    private var selectOnlyFlag: Bool = false
    private var rowStatus: RowStatus<State> = .none
    private var essentialBusyMotion = false
    private var trailingActions: [El<State>] = []
    private var onClickFn: ((inout State, inout Tx) -> Void)?
    private var onDoubleClickFn: ((inout State, inout Tx) -> Void)?
    private var onCloseFn: ((inout State, inout Tx) -> Void)?
    private var renameConfig: RenameConfig?
    private var dragReorderHandlers: DragHandlers?

    private struct RenameConfig {
        var access: EditAccessor<State>
        var inputKey: String
        var onCommit: (inout State, String, inout Tx) -> Void
        var onCancel: ((inout State, inout Tx) -> Void)?
    }

    private struct DragHandlers {
        var offsetY: Float
        var isDragging: Bool
        var isHeld: Bool
        var onPointerMove: (inout State, PointerPress, inout Tx) -> Void
        var onDrag: (inout State, Drag, Float, inout Tx) -> Void
    }

    public init(_ title: String) { self.init(key: title, title: title) }

    public init(key: String, title: String) {
        self.keyId = key
        self.titleText = title
    }

    public func key(_ key: String) -> Self { var copy = self; copy.keyId = key; return copy }
    public func detail(_ value: String?) -> Self { var copy = self; copy.detailText = value; return copy }
    public func badge(_ value: String?) -> Self { var copy = self; copy.badgeText = value; return copy }
    public func trailing(_ element: El<State>?) -> Self { var copy = self; copy.trailingElement = element; return copy }
    public func depth(_ value: Int) -> Self { indent(value) }
    public func onSelect(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { onClick(f) }
    public func subtitle(_ value: String?) -> Self { var c = self; c.subtitleText = value; return c }
    public func avatar(_ element: El<State>?) -> Self { var c = self; c.leadingEl = element; c.leadingIsAvatar = element != nil; return c }
    public func height(_ points: Float) -> Self { var c = self; c.heightOverride = max(1.0, points); return c }
    public func titleStyle(_ style: TextStyle) -> Self { var c = self; c.titleStyleOverride = style; return c }
    public func subtitleStyle(_ style: TextStyle) -> Self { var c = self; c.subtitleStyleOverride = style; return c }
    public func subtitleColor(_ color: Color) -> Self { var c = self; c.subtitleColorOverride = color; return c }
    public func icon(_ svg: SVGIcon, color: Color? = nil) -> Self {
        var c = self
        c.iconSpec = (svg, color)
        return c
    }
    public func leading(_ element: El<State>?) -> Self { var c = self; c.leadingEl = element; return c }
    public func indent(_ depth: Int) -> Self { var c = self; c.indentLevel = max(0, depth); return c }
    public func selected(_ on: Bool = true) -> Self { var c = self; c.selected = on; return c }
    public func active(_ on: Bool = true) -> Self { var c = self; c.active = on; return c }
    public func disabled(_ on: Bool = true) -> Self { var c = self; c.isDisabled = on; return c }
    public func selectOnly(_ on: Bool = true) -> Self { var c = self; c.selectOnlyFlag = on; return c }
    /// Keep the built-in busy indicator moving under Reduce Motion.
    public func busyEssential(_ on: Bool = true) -> Self { var c = self; c.essentialBusyMotion = on; return c }
    public func status(_ value: RowStatus<State>) -> Self { var c = self; c.rowStatus = value; return c }
    public func action(_ element: El<State>) -> Self { var c = self; c.trailingActions.append(element); return c }
    public func onClick(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { var c = self; c.onClickFn = f; return c }
    public func onDoubleClick(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { var c = self; c.onDoubleClickFn = f; return c }
    public func onClose(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { var c = self; c.onCloseFn = f; return c }

    public func renaming(
        _ editKeyPath: WritableKeyPath<State, TextEdit>,
        inputKey: String? = nil,
        onCommit: @escaping (inout State, String, inout Tx) -> Void,
        onCancel: ((inout State, inout Tx) -> Void)? = nil
    ) -> Self {
        renaming(
            editAccess(get: { $0[keyPath: editKeyPath] }, set: { $0[keyPath: editKeyPath] = $1 }),
            inputKey: inputKey,
            onCommit: onCommit,
            onCancel: onCancel
        )
    }

    /// Inline rename bound via a closure-backed `EditAccessor<State>` (`SidebarRow::renaming`, `#2371`).
    public func renaming(
        _ access: EditAccessor<State>,
        inputKey: String? = nil,
        onCommit: @escaping (inout State, String, inout Tx) -> Void,
        onCancel: ((inout State, inout Tx) -> Void)? = nil
    ) -> Self {
        var c = self
        c.renameConfig = RenameConfig(
            access: access,
            inputKey: inputKey ?? "\(keyId)-rename",
            onCommit: onCommit,
            onCancel: onCancel
        )
        return c
    }

    /// Inline rename bound via explicit `get` / `set` closures (`SidebarRow::renaming`, `#2371`).
    public func renaming(
        get: @escaping (State) -> TextEdit,
        set: @escaping (inout State, TextEdit) -> Void,
        inputKey: String? = nil,
        onCommit: @escaping (inout State, String, inout Tx) -> Void,
        onCancel: ((inout State, inout Tx) -> Void)? = nil
    ) -> Self {
        renaming(editAccess(get: get, set: set), inputKey: inputKey, onCommit: onCommit, onCancel: onCancel)
    }

    public func reorder<ID: Hashable & Sendable>(
        _ keyPath: WritableKeyPath<State, Reorder<ID>>,
        id: ID,
        index: Int,
        count: Int,
        onSwap: @escaping (inout State, Int, Int) -> Void
    ) -> Self {
        reorderTx(keyPath, id: id, index: index, count: count) { state, from, to, _ in
            onSwap(&state, from, to)
        }
    }

    /// Drag-to-reorder with transaction access on drop (`SidebarRow::reorder_tx`, `#1901`).
    public func reorderTx<ID: Hashable & Sendable>(
        _ keyPath: WritableKeyPath<State, Reorder<ID>>,
        id: ID,
        index: Int,
        count: Int,
        onDrop: @escaping (inout State, Int, Int, inout Tx) -> Void
    ) -> Self {
        reorderTx(
            state: nil as Reorder<ID>?,
            id: id,
            index: index,
            count: count,
            update: { state, body in body(&state[keyPath: keyPath]) },
            onDrop: onDrop
        )
    }

    /// Drag-to-reorder with current `Reorder` snapshot and transaction access (`SidebarRow::reorder_tx`, `#1901`).
    public func reorderTx<ID: Hashable & Sendable>(
        _ keyPath: WritableKeyPath<State, Reorder<ID>>,
        state: Reorder<ID>,
        id: ID,
        index: Int,
        count: Int,
        onDrop: @escaping (inout State, Int, Int, inout Tx) -> Void
    ) -> Self {
        reorderTx(
            state: state,
            id: id,
            index: index,
            count: count,
            update: { s, body in body(&s[keyPath: keyPath]) },
            onDrop: onDrop
        )
    }

    /// Closure-backed drag-to-reorder (`SidebarRow::reorder`, `#1901`, `#2376`).
    public func reorder<ID: Hashable & Sendable>(
        state: Reorder<ID>,
        id: ID,
        index: Int,
        count: Int,
        update: @escaping (inout State, (inout Reorder<ID>) -> Void) -> Void,
        onSwap: @escaping (inout State, Int, Int) -> Void
    ) -> Self {
        reorderTx(state: state, id: id, index: index, count: count, update: update) { s, from, to, _ in
            onSwap(&s, from, to)
        }
    }

    /// Closure-backed drag-to-reorder with `Tx` drop callback (`SidebarRow::reorder_tx`, `#1901`, `#2376`).
    public func reorderTx<ID: Hashable & Sendable>(
        state: Reorder<ID>,
        id: ID,
        index: Int,
        count: Int,
        update: @escaping (inout State, (inout Reorder<ID>) -> Void) -> Void,
        onDrop: @escaping (inout State, Int, Int, inout Tx) -> Void
    ) -> Self {
        reorderTx(state: Optional(state), id: id, index: index, count: count, update: update, onDrop: onDrop)
    }

    private func reorderTx<ID: Hashable & Sendable>(
        state: Reorder<ID>?,
        id: ID,
        index: Int,
        count: Int,
        update: @escaping (inout State, (inout Reorder<ID>) -> Void) -> Void,
        onDrop: @escaping (inout State, Int, Int, inout Tx) -> Void
    ) -> Self {
        var c = self
        c.reorderPosition = (index, count)
        let initialOffset = state?.shift(forIndex: index) ?? 0
        let initialDragging = state.map { $0.isDragging && $0.activeId == id } ?? false
        let initialHeld = state?.isHeld ?? false
        c.dragReorderHandlers = DragHandlers(
            offsetY: initialOffset,
            isDragging: initialDragging,
            isHeld: initialHeld,
            onPointerMove: { s, press, tx in
                var dropped = false
                update(&s) { r in
                    dropped = r.pointerMoved(to: press.window)
                }
                if dropped {
                    tx.animated()
                } else {
                    tx.liveOnly()
                }
            },
            onDrag: { s, drag, rowHeight, tx in
                let h = drag.size.y > 0 ? drag.size.y : rowHeight
                switch drag.phase {
                case .down:
                    update(&s) { r in
                        r.press(id: id, index: index, at: drag.window)
                    }
                case .move:
                    tx.animated()
                    update(&s) { r in
                        r.drag(id: id, index: index, count: count, at: drag.window, dx: drag.delta.x, dy: drag.delta.y, rowHeight: h)
                    }
                case .up:
                    var move: (from: Int, to: Int)?
                    update(&s) { r in
                        if !drag.isCancelled && r.dragging() != nil {
                            r.drag(id: id, index: index, count: count, at: drag.window, dx: drag.delta.x, dy: drag.delta.y, rowHeight: h)
                        }
                        move = r.end(cancelled: drag.isCancelled)
                    }
                    if let move {
                        onDrop(&s, move.from, move.to, &tx)
                    }
                }
            }
        )
        return c
    }

    public func reorderState(_ state: Reorder<some Hashable & Sendable>, id: some Hashable & Sendable, index: Int? = nil) -> Self {
        var c = self
        let isDragged = state.isDragging && (state.activeId.map { AnyHashable($0) } == AnyHashable(id))
        let typedOffset: Float = if let index {
            state.shift(forIndex: index)
        } else if state.activeId.map({ AnyHashable($0) }) == AnyHashable(id) {
            state.offsetY
        } else {
            0
        }
        if var handlers = c.dragReorderHandlers {
            handlers.offsetY = typedOffset
            handlers.isDragging = isDragged
            handlers.isHeld = state.isHeld
            c.dragReorderHandlers = handlers
        } else if isDragged || typedOffset != 0 {
            c.dragReorderHandlers = DragHandlers(
                offsetY: typedOffset,
                isDragging: isDragged,
                isHeld: state.isHeld,
                onPointerMove: { _, _, tx in tx.liveOnly() },
                onDrag: { _, _, _, _ in }
            )
        }
        return c
    }

    public func build(_ k: Kit) -> El<State> {
        let height = heightOverride ?? k.textSize(subtitleText == nil ? SidebarConstants.rowHeight : SidebarConstants.twoLineRowHeight)
        var content = rowContainer(k, height: height)
        if let position = reorderPosition {
            content = content.positionInSet(position.index + 1, size: position.count)
        }
        content = content.child(textBlock(k))
        addStatusAndActions(to: &content, kit: k)
        if !isDisabled {
            applyInteractions(to: &content, kit: k, height: height)
        }
        return content
    }

    private func rowContainer(_ k: Kit, height: Float) -> El<State> {
        let padLeft = SidebarConstants.inset + Float(indentLevel) * SidebarConstants.indent
        let bg: Color = (selected || active) ? k.c.surfaceRaised : .transparent

        let descParts: [String] = {
            var parts = [detailText, badgeText].compactMap { $0 }
            switch rowStatus {
            case .none:
                break
            case .badge(let label, _):
                if !label.isEmpty { parts.append(label) }
            case .count(let n):
                parts.append("\(n)")
            case .dot:
                break
            case .spinner(let label):
                parts.append(label ?? RuneLabels.shared.label(for: .working))
            case .busy:
                parts.append(RuneLabels.shared.label(for: .working))
            case .attention:
                parts.append(RuneLabels.shared.label(for: .needsAttention))
            case .unread:
                parts.append(RuneLabels.shared.label(for: .unread))
            case .custom:
                break
            }
            return parts
        }()
        let rowLabel = if let subtitleText, !subtitleText.isEmpty {
            "\(titleText), \(subtitleText)"
        } else {
            titleText
        }

        var content: El<State> = row()
            .key(keyId)
            .role(.listItem)
            // A row may move between a section and the flat list and should
            // be readable immediately at its new position.
            .instantEntrances()
            .label(rowLabel)
            .itemSelected(selected)
            .focusable(renameConfig == nil && !selectOnlyFlag && !isDisabled)
            .focusSelected(selected && renameConfig == nil)
            .hoverGroup()
            .hoverMotion(.none, .none)
            .disabled(isDisabled)
            .wFull()
            .h(height)
            .pl(padLeft)
            .pr(SidebarConstants.inset)
            .gap(6)
            .itemsCenter()
            .rounded(k.radius.sm)
            .bg(bg)
        if !descParts.isEmpty {
            content = content.description(descParts.joined(separator: ", "))
        }

        let side = k.textSize(16)
        if let leadingEl {
            if leadingIsAvatar {
                content = content.child(el().key("\(keyId)-avatar").size(side, side).center().a11yHidden().child(leadingEl))
            } else {
                content = content.child(leadingEl)
            }
        } else if let iconSpec {
            let ink = iconSpec.color ?? (selected ? k.c.iconBase : k.c.iconMuted)
            content = content.child(Rune.icon(iconSpec.svg, size: side).key("\(keyId)-icon").color(ink).a11yHidden())
        }
        return content
    }

    private func textBlock(_ k: Kit) -> El<State> {
        let fg: Color = isDisabled ? k.c.textFaint : ((selected || active) ? k.c.textBase : k.c.textMuted)
        let subColor = subtitleColorOverride ?? k.c.textFaint

        let resolvedTitleStyle = titleStyleOverride ?? ((subtitleText != nil || selected) ? k.ty.uiMedium : k.ty.ui)
        let resolvedSubtitleStyle = subtitleStyleOverride ?? k.caption()
        let titleEl: El<State>
        if let renameConfig {
            var input: El<State> = Rune.textInput(key: renameConfig.inputKey, renameConfig.access)
                .singleLine()
                // Named after the row it edits, so a reader says the row's label (r436).
                .label(titleText)
                .noWrap()
                .wFull()
                .focusSelected(true)
                .focusReturn(keyId)
                .font(resolvedTitleStyle)
                .color(k.c.textBase)
                .bg(k.c.bgBase)
                .rounded(k.radius.xs)
                .autofocus()
                .onSubmit { state, text, tx in
                    renameConfig.onCommit(&state, text, &tx)
                }
            if let onCancel = renameConfig.onCancel {
                input = input.onInputKey { state, event, tx in
                    if event.key == .escape {
                        onCancel(&state, &tx)
                        return true
                    }
                    return false
                }
            }
            titleEl = input
        } else {
            titleEl = text(titleText).key("\(keyId)-label").font(resolvedTitleStyle).color(fg).ellipsis().a11yHidden()
        }
        var textBlock: El<State> = col().grow(1).minW(0).gap(1).child(titleEl)
        if let subtitleText, !subtitleText.isEmpty {
            textBlock = textBlock.child(text(subtitleText).key("\(keyId)-subtitle").font(resolvedSubtitleStyle).color(subColor).ellipsis().a11yHidden())
        }
        return textBlock
    }

    private func addStatusAndActions(to content: inout El<State>, kit k: Kit) {
        if let detailText {
            content = content.child(text(detailText).key("\(keyId)-detail").font(k.ty.small).color(k.c.textFaint).a11yHidden())
        }
        if let badgeText {
            let badge: El<State> = row().key("\(keyId)-badge").h(k.textSize(16)).px(5).center()
                .rounded(k.textSize(8)).bg(k.c.layer03).a11yHidden()
                .child(text(badgeText).font(k.ty.smallMedium).color(k.c.textMuted))
            content = content.child(badge)
        }
        if let trailingElement { content = content.child(trailingElement) }

        var mark: El<State>?
        var inline = false
        switch rowStatus {
        case .none: break
        case .busy:
            mark = Spinner<State>().size(k.textSize(12)).color(k.c.iconMuted)
                .essential(essentialBusyMotion).build(k, key: "\(keyId)-spin")
        case .attention:
            mark = el().size(7, 7).rounded(3.5).bg(k.c.warning.icon)
        case .unread:
            mark = el().size(7, 7).rounded(3.5).bg(k.c.textAccent)
        case .custom(let custom):
            mark = custom
        // Swift's wider inline statuses keep their intrinsic width and
        // leave a separate, always reachable close target.
        case .badge(let label, let tone):
            inline = true
            content = content.child(k.badge(label, tone: tone).a11yHidden())
        case .count(let n):
            inline = true
            content = content.child(text("\(n)").font(k.ty.small).color(k.c.textFaint).noWrap().a11yHidden())
        case .dot(let color):
            inline = true
            content = content.child(el().size(7, 7).rounded(3.5).bg(color).a11yHidden())
        case .spinner:
            inline = true
            content = content.child(Spinner<State>().size(k.textSize(12)).color(k.c.iconMuted)
                .essential(essentialBusyMotion).build(k, key: "\(keyId)-spin").a11yHidden())
        }

        for action in trailingActions { content = content.child(action) }
        let close = isDisabled ? nil : onCloseFn
        guard mark != nil || close != nil else { return }
        let side = k.iconSlot(.small, 20)
        var slot: El<State> = row().key("\(keyId)-status").size(side, side).center()
        if let mark {
            let visible: El<State> = row().key("\(keyId)-status-mark").size(side, side).center().child(mark).a11yHidden()
            slot = slot.child(close == nil ? visible : visible.groupOpacity(1, 0))
        }
        if let close {
            let button: El<State> = k.iconButton(key: "\(keyId)-close", svg: k.glyph.close,
                label: RuneLabels.shared.label(for: .close), size: .sm, variant: .ghost, onClick: close)
            if inline {
                content = content.child(button)
                return
            }
            slot = slot.child(button.absolute(x: 0, y: 0).groupOpacity(0, 1).focusable(false))
        }
        content = content.child(slot)
    }

    private func applyInteractions(to content: inout El<State>, kit k: Kit, height: Float) {
        if !selected && !active {
            content = content.hover(k.c.surfaceHover)
        }
        if renameConfig == nil, let onClickFn {
            if selectOnlyFlag {
                content = content.onClick(onClickFn).focusable(false).preserveFocusOnPress(true).focusSelected(selected)
            } else {
                content = content.focusable().focusRing(k.c.borderFocus).onClick(onClickFn)
            }
        } else if selectOnlyFlag {
            content = content.focusable(false).preserveFocusOnPress(true).focusSelected(selected && renameConfig == nil)
        } else if renameConfig != nil {
            content = content.focusable(false).focusSelected(false)
        }
        if renameConfig == nil, let onDoubleClickFn, !selectOnlyFlag {
            content = content.onDoubleClick(onDoubleClickFn)
        }
        if let drag = dragReorderHandlers, !selectOnlyFlag {
            if drag.isHeld {
                content = content.onPointerMoveLocal(drag.onPointerMove)
            }
            content = content
                .onDrag { st, ev, tx in
                    drag.onDrag(&st, ev, height, &tx)
                }
            if drag.offsetY != 0 {
                content = content.offset(0, drag.offsetY)
            }
            if drag.isDragging {
                content = content.z(20).instantChanges().shadows(k.shadowLayers(k.elevation.raised))
            } else {
                content = content.motion(k.motion.control)
            }
        } else {
            content = content.motion(k.motion.control)
        }
    }
}

/// Top-level vertical sidebar container (`rune_kit::shell::Sidebar`).
public struct Sidebar<State> {
    private struct VirtualSpec {
        var count: Int
        var estimatedRowHeight: Float?
        var key: (State, Int) -> String
        var build: (State, Int) -> El<State>
    }
    private enum Body {
        case items([(Kit) -> El<State>], prebuilt: Bool)
        case virtual(VirtualSpec)
        case custom(El<State>)
    }

    private var keyId: String
    private var labelText: String = "Sidebar"
    private var headers: [El<State>] = []
    private var footers: [El<State>] = []
    private var middle: Body = .items([], prebuilt: false)
    private var scrollable: Bool = true
    private var pad: Float = SidebarConstants.inset
    private var headerGapValue: Float = 2
    private var headerPadTop: Float = 0
    private var headerPadBottom: Float = SidebarConstants.inset
    private var rowGapValue: Float?
    private var rowHeightValue: Float?
    private var fillColor: Color?

    public init(key: String = "sidebar") { self.keyId = key }

    public func label(_ value: String) -> Self { var c = self; c.labelText = value; return c }
    public func header(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.headers.append(element) } else { copy.headers.removeAll() }
        return copy
    }

    public func footer(_ element: El<State>?) -> Self {
        var copy = self
        if let element { copy.footers.append(element) } else { copy.footers.removeAll() }
        return copy
    }

    /// Supplies a self-contained body such as a tree. The body receives the
    /// entire area between the header and footer and owns its own scrolling.
    public func body(_ element: El<State>) -> Self {
        var copy = self
        copy.middle = .custom(element)
        return copy
    }

    public func section(_ section: SidebarSection<State>) -> Self {
        // The section establishes a sticky clipping context. Replacing that
        // structure with plain rows must discard the old clip and its header
        // together. Individual rows and custom sections keep their own motion.
        item { section.build($0).transition(.none) }
    }
    public func section(_ element: El<State>) -> Self { item(prebuilt: true) { _ in element } }
    public func sections(_ elements: [El<State>]) -> Self { elements.reduce(self) { $0.section($1) } }
    public func child(_ element: El<State>) -> Self { item { _ in element } }

    private func item(prebuilt: Bool = false, _ make: @escaping (Kit) -> El<State>) -> Self {
        var copy = self
        if case .items(var previous, let wasPrebuilt) = middle {
            previous.append(make)
            copy.middle = .items(previous, prebuilt: prebuilt || wasPrebuilt)
        } else {
            copy.middle = .items([make], prebuilt: prebuilt)
        }
        return copy
    }

    public func scrollable(_ enabled: Bool) -> Self { var c = self; c.scrollable = enabled; return c }
    public func padding(_ value: Float) -> Self { var c = self; c.pad = max(0, value); return c }
    public func inset(_ points: Float) -> Self { padding(points) }
    public func headerGap(_ points: Float) -> Self { var c = self; c.headerGapValue = max(0, points); return c }
    public func headerPadding(top: Float, bottom: Float) -> Self {
        var c = self
        c.headerPadTop = max(0, top)
        c.headerPadBottom = max(0, bottom)
        return c
    }
    public func rowGap(_ points: Float) -> Self { var c = self; c.rowGapValue = max(0, points); return c }
    public func rowHeight(_ points: Float) -> Self { var c = self; c.rowHeightValue = max(1, points); return c }
    public func bg(_ color: Color) -> Self { var c = self; c.fillColor = color; return c }

    public func virtualRows(
        count: Int,
        estimatedRowHeight: Float? = nil,
        key: @escaping (State, Int) -> String,
        build: @escaping (State, Int) -> El<State>
    ) -> Self {
        var copy = self
        copy.middle = .virtual(VirtualSpec(count: max(0, count), estimatedRowHeight: estimatedRowHeight, key: key, build: build))
        return copy
    }

    public func build(_ k: Kit) -> El<State> {
        var root: El<State> = col().key(keyId).sizeFull().minH(0).bg(fillColor ?? k.c.layer01)
        if !headers.isEmpty {
            root = root.child(col().key("\(keyId)-header").wFull().px(pad)
                .pt(headerPadTop).pb(headerPadBottom).gap(headerGapValue).children(headers))
        }
        let rowHeight = rowHeightValue ?? k.textSize(SidebarConstants.rowHeight)
        let body: El<State>
        switch middle {
        case .custom(let custom):
            body = col().key("\(keyId)-body").wFull().grow(1).minH(0)
                .child(custom.wFull().grow(1).minH(0))
        case .items(let make, let prebuilt):
            // Swift's prebuilt-section overload keeps the original list key
            // and spacing for accessibility and automation clients.
            let listKey = prebuilt ? "\(keyId)-body" : "\(keyId)-list"
            let list = scrollList(listKey).pb(SidebarConstants.inset)
                .gap(rowGapValue ?? (prebuilt ? 10 : 0)).children(make.map { $0(k) })
            body = viewport(list, rowHeight: rowHeight)
        case .virtual(let spec):
            let list = scrollList("\(keyId)-list").growth(.default)
                .virtualRows(count: spec.count, estimatedRowHeight: spec.estimatedRowHeight ?? rowHeight,
                             key: spec.key, build: spec.build)
            body = viewport(list, rowHeight: rowHeight)
        }
        root = root.child(body)
        if !footers.isEmpty {
            root = root.child(col().key("\(keyId)-footer").wFull().px(pad)
                .py(SidebarConstants.inset).gap(headerGapValue).children(footers))
        }
        return root
    }

    private func scrollList(_ key: String) -> El<State> {
        col().key(key).role(.list).label(labelText).focusGroup().focusFollows().wFull().px(pad)
    }

    private func viewport(_ list: El<State>, rowHeight: Float) -> El<State> {
        guard scrollable else { return list.grow(1).minH(0) }
        let fade = ScrollFade.strength(rowHeight).belowSticky().withEnd(.strength(16))
        return col().key("\(keyId)-scroll").wFull().grow(1).minH(0).scroll(stickBottom: false)
            .scrollFade(fade).child(list)
    }
}

/// Built-in sidebar/inspector toggle icon button (`rune_kit::shell::SidebarToggle`).
public struct SidebarToggle<State> {
    #if os(macOS)
    public static var defaultShortcut: String { "⇧⌘B" }
    #else
    public static var defaultShortcut: String { "Ctrl+Shift+B" }
    #endif

    private var keyId: String
    private var inspector: Bool
    private var openState: Bool?
    public private(set) var controlSize: ControlSize = .regular
    public private(set) var pastLightsOffset: Float = 8.0
    public private(set) var edgeOffset: Float = 12.0
    public private(set) var trailingGap: Float = 8.0
    public private(set) var isInHeader: Bool = false
    public private(set) var hasUnread: Bool = false
    public private(set) var shortcutHint: String? = SidebarToggle<State>.defaultShortcut
    public private(set) var showLabelOverride: String? = nil
    public private(set) var hideLabelOverride: String? = nil
    private var onToggleFn: (inout State, inout Tx) -> Void

    public init(
        key: String = "sidebar-toggle",
        inspector: Bool = false,
        keyPath: WritableKeyPath<State, PaneState>
    ) {
        self.keyId = key
        self.inspector = inspector
        self.onToggleFn = { state, _ in state[keyPath: keyPath].toggle() }
    }

    public init(
        key: String = "sidebar-toggle",
        inspector: Bool = false,
        onToggle: @escaping (inout State, inout Tx) -> Void
    ) {
        self.keyId = key
        self.inspector = inspector
        self.onToggleFn = onToggle
    }

    public init(key: String = "sidebar-toggle", inspector: Bool = false) {
        self.keyId = key
        self.inspector = inspector
        self.onToggleFn = { _, _ in }
    }

    public func open(_ isOpen: Bool?) -> Self { var c = self; c.openState = isOpen; return c }
    public func size(_ s: ControlSize) -> Self { var c = self; c.controlSize = s; return c }
    public func pastLights(_ points: Float) -> Self { var c = self; c.pastLightsOffset = max(0, points); return c }
    public func edge(_ points: Float) -> Self { var c = self; c.edgeOffset = max(0, points); return c }
    public func gap(_ points: Float) -> Self { var c = self; c.trailingGap = max(0, points); return c }
    public func inHeader(_ on: Bool = true) -> Self { var c = self; c.isInHeader = on; return c }
    public func unread(_ on: Bool = true) -> Self { var c = self; c.hasUnread = on; return c }
    public func shortcut(_ hint: String?) -> Self {
        var c = self
        if let hint, !hint.isEmpty {
            c.shortcutHint = hint
        } else {
            c.shortcutHint = nil
        }
        return c
    }

    /// Accessible name and tooltip text for the toggle button when closed (`show`) and open (`hide`),
    /// replacing `"Show sidebar"` and `"Hide sidebar"`. Empty or blank strings keep the default
    /// for that state (`SidebarToggle::labels`, `#1898`).
    public func labels(_ show: String, _ hide: String) -> Self {
        var c = self
        let trimmedShow = show.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHide = hide.trimmingCharacters(in: .whitespacesAndNewlines)
        c.showLabelOverride = trimmedShow.isEmpty ? nil : show
        c.hideLabelOverride = trimmedHide.isEmpty ? nil : hide
        return c
    }

    public var sideLength: Float {
        controlSize.height
    }

    public func sideLength(for kit: Kit) -> Float {
        kit.iconButtonMetrics(controlSize).size
    }

    public func build(_ k: Kit) -> El<State> {
        build(k, instant: false)
    }

    fileprivate func build(_ k: Kit, instant: Bool) -> El<State> {
        let lbl: String = if let openState {
            if inspector {
                openState ? (hideLabelOverride ?? "Hide inspector") : (showLabelOverride ?? "Show inspector")
            } else {
                openState ? (hideLabelOverride ?? "Hide sidebar") : (showLabelOverride ?? "Show sidebar")
            }
        } else {
            inspector ? "Toggle Inspector" : "Toggle Sidebar"
        }
        var btn = k.iconButton(
            key: keyId,
            svg: inspector ? KitIcons.inspector : KitIcons.sidebar,
            label: lbl,
            size: controlSize,
            variant: .ghost,
            onClick: onToggleFn
        )
        .help(lbl)
        if let shortcutHint, !shortcutHint.isEmpty {
            btn = btn.helpKeys([shortcutHint])
        }
        if let openState {
            btn = btn.expanded(openState)
        }
        if hasUnread {
            let dotAlpha: Float = (openState == true) ? 0.0 : 1.0
            let dot: El<State> = el()
                .key("\(keyId)-unread")
                .w(7)
                .h(7)
                .rounded(3.5)
                .bg(k.c.textAccent)
                .pin(top: -2, right: -2)
                .opacity(dotAlpha)
                .opacityMotion(instant ? Anim<Float>.instant
                    : .tween(duration: SplitView<State>.dotFade, easing: .easeInOut))
            btn = btn.child(dot)
        }
        return btn
    }
}

/// Two- or three-pane split workspace shell with resizable sidebar/inspector, toolbar,
/// titlebar chrome inset awareness, collapse/restore motion, and hover-peek
/// (`rune_kit::shell::SplitView`).
public struct SplitView<State> {
    public static var gripWidth: Float { 6.0 }
    public static var dotFade: Float { 0.15 }
    public static var gripStep: Float { 8.0 }
    public static var gripCoarseStep: Float { gripStep * 4.0 }
    public static var defaultFrameInset: Float { 8.0 }

    private static var defaultSidebarGripLabel: String { "Resize sidebar" }
    private static var defaultInspectorGripLabel: String { "Resize inspector" }

    private struct PaneConfig {
        var update: (inout State, (inout PaneState) -> Void) -> Void
        var state: PaneState
        var builder: (State) -> El<State>
    }

    private var keyId: String
    private var sidebarCfg: PaneConfig?
    private var inspectorCfg: PaneConfig?
    private var contentBuilder: (State) -> El<State>
    private var toolbarEl: El<State>?
    private var toolbarBuilder: Toolbar<State>?
    private var titlebarInsetValue: ChromeInsets = ChromeInsets()
    private var showSidebarToggle: Bool = true
    private var sidebarToggleSpec: SidebarToggle<State> = SidebarToggle<State>()
    private var frameInsetOverride: Float? = nil
    private var flatMainValue: Bool = false
    private var toolbarInPanelValue: Bool = false
    private var sidebarPaddingValue: Float = 0
    private var paneMotionValue: PaneMotion = .slide
    private var sidebarPeekValue: SidebarPeek = .off
    private var reducedMotionValue: Bool = false
    private var gripTabStopValue: Bool = false
    private var gripFineStep: Float = SplitView<State>.gripStep
    private var gripCoarseStepValue: Float = SplitView<State>.gripCoarseStep
    private var sidebarGripLabelOverride: String? = nil
    private var inspectorGripLabelOverride: String? = nil

    public init(
        key: String = "split-view",
        content: @escaping (State) -> El<State>
    ) {
        self.keyId = key
        self.contentBuilder = content
    }

    public func sidebar(
        _ keyPath: WritableKeyPath<State, PaneState>,
        current state: PaneState,
        build: @escaping (State) -> El<State>
    ) -> Self {
        sidebar(current: state, update: { s, body in body(&s[keyPath: keyPath]) }, build: build)
    }

    /// Closure-backed leading sidebar pane (`SplitView::sidebar`, `#2376`).
    public func sidebar(
        current state: PaneState,
        update: @escaping (inout State, (inout PaneState) -> Void) -> Void,
        build: @escaping (State) -> El<State>
    ) -> Self {
        var c = self
        c.sidebarCfg = PaneConfig(update: update, state: state, builder: build)
        return c
    }

    /// Closure-backed leading sidebar pane with pre-built content (`SplitView::sidebar`, `#2376`).
    public func sidebar(
        current state: PaneState,
        update: @escaping (inout State, (inout PaneState) -> Void) -> Void,
        content: El<State>
    ) -> Self {
        sidebar(current: state, update: update, build: { _ in content })
    }

    public func inspector(
        _ keyPath: WritableKeyPath<State, PaneState>,
        current state: PaneState,
        build: @escaping (State) -> El<State>
    ) -> Self {
        inspector(current: state, update: { s, body in body(&s[keyPath: keyPath]) }, build: build)
    }

    /// Closure-backed trailing inspector pane (`SplitView::inspector`, `#2376`).
    public func inspector(
        current state: PaneState,
        update: @escaping (inout State, (inout PaneState) -> Void) -> Void,
        build: @escaping (State) -> El<State>
    ) -> Self {
        var c = self
        c.inspectorCfg = PaneConfig(update: update, state: state, builder: build)
        return c
    }

    /// Closure-backed trailing inspector pane with pre-built content (`SplitView::inspector`, `#2376`).
    public func inspector(
        current state: PaneState,
        update: @escaping (inout State, (inout PaneState) -> Void) -> Void,
        content: El<State>
    ) -> Self {
        inspector(current: state, update: update, build: { _ in content })
    }

    public func toolbar(_ element: El<State>?) -> Self { var c = self; c.toolbarEl = element; c.toolbarBuilder = nil; return c }
    public func toolbar(_ builder: Toolbar<State>) -> Self { var c = self; c.toolbarBuilder = builder; c.toolbarEl = nil; return c }
    public func titlebarInset(_ insets: ChromeInsets) -> Self { var c = self; c.titlebarInsetValue = insets; return c }
    public func hideSidebarToggle(_ hidden: Bool = true) -> Self { var c = self; c.showSidebarToggle = !hidden; return c }
    public func sidebarToggle(_ shown: Bool) -> Self { var c = self; c.showSidebarToggle = shown; return c }
    public func sidebarToggle(_ toggle: SidebarToggle<State>) -> Self {
        var c = self
        c.showSidebarToggle = true
        c.sidebarToggleSpec = toggle
        return c
    }
    public func frameInset(_ inset: Float) -> Self { var c = self; c.frameInsetOverride = max(0, inset); return c }

    /// Draws the main pane flat instead of as a rounded, bordered card: omits its corner radius
    /// and rounded clip, defaults `frameInset` to `0.0` unless set explicitly, and draws 1-point
    /// hairlines only on edges meeting an open pane or an outer toolbar band (`SplitView::flat_main`, `#1898`).
    public func flatMain(_ on: Bool = true) -> Self {
        var c = self
        c.flatMainValue = on
        return c
    }

    public func toolbarInPanel(_ inside: Bool = true) -> Self { var c = self; c.toolbarInPanelValue = inside; return c }
    public func sidebarPadding(_ pad: Float) -> Self { var c = self; c.sidebarPaddingValue = max(0, pad); return c }
    public func paneMotion(_ motion: PaneMotion) -> Self { var c = self; c.paneMotionValue = motion; return c }
    public func sidebarPeek(_ peek: SidebarPeek) -> Self { var c = self; c.sidebarPeekValue = peek; return c }
    public func reducedMotion(_ reduced: Bool) -> Self { var c = self; c.reducedMotionValue = reduced; return c }

    /// Makes the sidebar and inspector resize grips keyboard Tab stops with a visible focus ring
    /// and Left/Right/Shift+Left/Right/Home/End/Enter/Space resizing (`SplitView::grip_tab_stop`, `#2752`).
    public func gripTabStop(_ on: Bool = true) -> Self {
        var c = self
        c.gripTabStopValue = on
        return c
    }

    /// Points a focused grip resizes a pane by on plain (`fine`) and Shift-modified (`coarse`)
    /// Left/Right arrows, and the step reported for assistive technology (`fine`). Non-finite or
    /// non-positive `fine` falls back to `8.0`; non-finite or non-positive `coarse` falls back
    /// to `fine` (`SplitView::grip_step`, `#2752`).
    public func gripStep(_ fine: Float, _ coarse: Float) -> Self {
        var c = self
        let resolvedFine = (fine.isFinite && fine > 0) ? fine : Self.gripStep
        let resolvedCoarse = (coarse.isFinite && coarse > 0) ? coarse : resolvedFine
        c.gripFineStep = resolvedFine
        c.gripCoarseStepValue = resolvedCoarse
        return c
    }

    /// Accessible names for the sidebar and inspector resize grips, replacing
    /// `"Resize sidebar"` and `"Resize inspector"`. Blank strings keep defaults (`SplitView::grip_labels`, `#2752`).
    public func gripLabels(_ sidebar: String, _ inspector: String) -> Self {
        var c = self
        let trimmedSidebar = sidebar.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedInspector = inspector.trimmingCharacters(in: .whitespacesAndNewlines)
        c.sidebarGripLabelOverride = trimmedSidebar.isEmpty ? nil : sidebar
        c.inspectorGripLabelOverride = trimmedInspector.isEmpty ? nil : inspector
        return c
    }

    private var effectiveFrameInset: Float {
        frameInsetOverride ?? (flatMainValue ? 0.0 : Self.defaultFrameInset)
    }

    public func build(_ state: State, kit k: Kit) -> El<State> {
        let sharedWidth = sidebarCfg?.state.width ?? inspectorCfg?.state.width ?? 0
        let sharedSpring = paneSpring(for: sharedWidth, kit: k)
        let frame = effectiveFrameInset
        let toggleSide = sidebarToggleSpec.sideLength(for: k)
        let sidebarToggleEl = buildSidebarToggle(kit: k)
        let mainCol = buildMainColumn(
            state,
            kit: k,
            frame: frame,
            toggleSide: toggleSide,
            sidebarToggleEl: sidebarToggleEl,
            sharedSpring: sharedSpring
        )
        var rootRow: El<State> = row().key(keyId).sizeFull().bg(k.c.layer01).animate(sharedSpring ?? .none)
        if let sidebarCfg {
            appendSidebarChildren(
                to: &rootRow,
                state: state,
                kit: k,
                frame: frame,
                toggleSide: toggleSide,
                cfg: sidebarCfg,
                toggleEl: sidebarToggleEl,
                sharedSpring: sharedSpring
            )
        }
        rootRow = rootRow.child(mainCol)
        if let inspectorCfg {
            appendInspectorChildren(to: &rootRow, state: state, kit: k, cfg: inspectorCfg, sharedSpring: sharedSpring)
        }
        // When open with `!isInHeader`, mount the sidebar toggle overlay at the end of rootRow so it
        // remains accessible in both states without displacing initial Tab focus into sidebar/main.
        if let sidebarCfg, !sidebarCfg.state.isCollapsed, showSidebarToggle, !sidebarToggleSpec.isInHeader, let toggleBtn = sidebarToggleEl {
            let leadPad = max(
                0,
                titlebarInsetValue.leading > 0
                    ? titlebarInsetValue.leading + sidebarToggleSpec.pastLightsOffset
                    : sidebarToggleSpec.edgeOffset
            )
            let toggleY = max(8, titlebarInsetValue.top + (toolbarHeight(k) - toggleSide) * 0.5)
            rootRow = rootRow.child(
                el()
                    .key("\(keyId)-toggle-open")
                    .pin(top: toggleY, left: max(8, leadPad))
                    .z(30)
                    .child(toggleBtn)
            )
        }
        let sbResizing = sidebarCfg?.state.isResizing == true
        let insResizing = inspectorCfg?.state.isResizing == true
        let sbPeeking = sidebarCfg?.state.isPeeking == true
        if sbResizing || insResizing || sbPeeking {
            let sbUpdate = sidebarCfg?.update
            let insUpdate = inspectorCfg?.update
            rootRow = rootRow.onWindowFocus { s, focused, tx in
                if focused {
                    tx.liveOnly()
                    return
                }
                var changed = false
                if let sbUpdate {
                    sbUpdate(&s) { p in
                        if p.blurClear() { changed = true }
                    }
                }
                if let insUpdate {
                    insUpdate(&s) { p in
                        if p.blurClear() { changed = true }
                    }
                }
                if !changed {
                    tx.liveOnly()
                }
            }
            // Only observe uncaptured pointer moves while a resize grip is held (`#2357`):
            // a peeking sidebar must not commit on every pointer move.
            if sbResizing || insResizing {
                rootRow = rootRow.onPointerMoveLocal { s, press, tx in
                    var changed = false
                    if sbResizing, let sbUpdate {
                        sbUpdate(&s) { p in
                            if p.pointerGrip(movedTo: press.window) { changed = true }
                        }
                    }
                    if insResizing, let insUpdate {
                        insUpdate(&s) { p in
                            if p.pointerGrip(movedTo: press.window) { changed = true }
                        }
                    }
                    if !changed {
                        tx.liveOnly()
                    }
                }
            }
        }
        return rootRow
    }

    @inline(never)
    private func paneSpring(for width: Float, kit k: Kit) -> Spring? {
        if reducedMotionValue || paneMotionValue == .instant {
            return nil
        }
        let resolved = paneMotionValue.spring(forWidth: width, kit: k)
        if resolved == Spring.none || resolved.duration <= 0 {
            return nil
        }
        return resolved
    }

    @inline(never)
    private func buildGrip(key gripKey: String, cfg: PaneConfig, positiveGrows: Bool, kit k: Kit) -> El<State> {
        let update = cfg.update
        let isActive = cfg.state.isResizing
        let direction: (Bool) -> Headless.DragDirection = { rtl in
            .fromReversed(!positiveGrows != rtl)
        }
        let fine = gripFineStep
        let coarse = gripCoarseStepValue
        let gripLabel = positiveGrows
            ? (sidebarGripLabelOverride ?? Self.defaultSidebarGripLabel)
            : (inspectorGripLabelOverride ?? Self.defaultInspectorGripLabel)

        var handle: El<State> = col()
            .key(gripKey)
            .role(.splitter)
            .label(gripLabel)
            .rangeValue(cfg.state.width, min: cfg.state.minWidth, max: cfg.state.maxWidth)
            .rangeStep(fine)
            .w(Self.gripWidth)
            .hFull()
            .center()
            .gap(Self.gripStep - 2)
            .cursor(.resizeColumn)
            .bg(.transparent)
            .borderSides(
                right: positiveGrows ? 0 : 1.0,
                left: positiveGrows ? 1.0 : 0,
                color: k.c.borderMuted
            )
            .onDrag { s, drag, tx in
                switch drag.phase {
                case .down:
                    update(&s) { p in p.pressGrip(at: drag.window) }
                case .move:
                    var changed = false
                    update(&s) { p in
                        changed = p.dragGrip(at: drag.window, travel: drag.delta.x, direction: direction(drag.direction == .rtl))
                    }
                    if changed {
                        tx.instant()
                    } else {
                        tx.liveOnly()
                    }
                case .up:
                    update(&s) { p in
                        p.releaseGrip(cancelled: drag.isCancelled)
                    }
                }
            }
            .onDoubleClick { s, _ in
                update(&s) { p in p.resetWidth() }
            }
            .onStep { s, steps, _ in
                update(&s) { p in p.setWidth(p.width + Float(steps) * fine) }
            }
            .onSetValue { s, value, _ in
                update(&s) { p in p.setWidth(Float(value)) }
            }

        if gripTabStopValue {
            handle = handle
                .focusable(true)
                .focusRing(2.0, offset: -2.0, k.c.borderFocus)
                .onKey { s, ev, tx in
                    var before: Float = 0
                    var after: Float = 0
                    var handled = true
                    let isRepeat = tx.keyRepeat()
                    let keyDirection = direction(tx.keyDirection() == .rtl)
                    update(&s) { p in
                        before = p.width
                        let config = Headless.SplitKeyConfig.horizontal(keyDirection, fine: fine, coarse: coarse,
                            min: p.minWidth, max: p.maxWidth).home(p.defaultWidth).end(p.maxWidth)
                        switch stepKey(before, ev, config) {
                        case .set(let width, _):
                            p.setWidth(width)
                        case .unhandled:
                            if ev.mods.cmd || ev.mods.ctrl || ev.mods.alt || ev.mods.logo || ev.mods.shift {
                                handled = false
                                return
                            }
                            switch ev.key {
                            case .enter, .space, .text(" "):
                                if !isRepeat { p.resetWidth() }
                            default:
                                handled = false
                            }
                        }
                        after = p.width
                    }
                    guard handled else { return false }
                    if after == before {
                        tx.liveOnly()
                    }
                    return true
                }
        } else {
            handle = handle.focusable(false)
        }

        let dotAlpha: Float = isActive ? 0.55 : Self.dotFade
        for _ in 0..<3 {
            handle = handle.child(el().w(2).h(2).rounded(1).bg(k.c.textMuted.alpha(dotAlpha)).a11yHidden())
        }
        return handle
    }

    @inline(never)
    private func buildSidebarToggle(kit k: Kit) -> El<State>? {
        guard let cfg = sidebarCfg, showSidebarToggle else { return nil }
        let update = cfg.update
        var toggleSpec = SidebarToggle<State>(
            key: "\(keyId)-sidebar-toggle",
            onToggle: { s, _ in update(&s) { $0.toggle() } }
        )
        .open(!cfg.state.isCollapsed)
        .size(sidebarToggleSpec.controlSize)
        .pastLights(sidebarToggleSpec.pastLightsOffset)
        .edge(sidebarToggleSpec.edgeOffset)
        .gap(sidebarToggleSpec.trailingGap)
        .inHeader(sidebarToggleSpec.isInHeader)
        .unread(sidebarToggleSpec.hasUnread)
        .shortcut(sidebarToggleSpec.shortcutHint)
        if sidebarToggleSpec.showLabelOverride != nil || sidebarToggleSpec.hideLabelOverride != nil {
            toggleSpec = toggleSpec.labels(
                sidebarToggleSpec.showLabelOverride ?? "",
                sidebarToggleSpec.hideLabelOverride ?? ""
            )
        }
        var toggleBtn = toggleSpec.build(k, instant: reducedMotionValue || paneMotionValue == .instant)
        let isPeeking = cfg.state.isPeeking
        if sidebarPeekValue.isEnabled && cfg.state.isCollapsed {
            if isPeeking {
                toggleBtn = toggleBtn
                    .hoverDelays(0, sidebarPeekValue.holdGraceSeconds)
                    .onHover { s, hovering, tx in
                        var ended = false
                        update(&s) { p in
                            ended = p.peekHover(zone: PaneState.peekToggle, inside: hovering)
                        }
                        if !ended {
                            tx.liveOnly()
                        }
                    }
            } else {
                toggleBtn = toggleBtn
                    .hoverDelays(sidebarPeekValue.toggleDelaySeconds, 0)
                    .onHover { s, hovering, tx in
                        if hovering {
                            update(&s) { p in p.peekFrom(PaneState.peekToggle) }
                        } else {
                            tx.liveOnly()
                        }
                    }
            }
        }
        if isPeeking || cfg.state.fromPeek || cfg.state.peekPhase == .left {
            toggleBtn = toggleBtn.raise()
        }
        return toggleBtn
    }

    @inline(never)
    private func buildMainColumn(
        _ state: State,
        kit k: Kit,
        frame: Float,
        toggleSide: Float,
        sidebarToggleEl: El<State>?,
        sharedSpring: Spring?
    ) -> El<State> {
        var mainCol: El<State> = col().key("\(keyId)-main").role(.main).grow(1).minW(0).hFull()
        if let sharedSpring {
            mainCol = mainCol.animateLayout(sharedSpring)
        }
        let sidebarOpen = sidebarCfg?.state.isOpen == true
        let inspectorOpen = inspectorCfg?.state.isOpen == true
        let hasToolbar = toolbarEl != nil || toolbarBuilder != nil
        let leadPad = max(
            0,
            (titlebarInsetValue.leading > 0 ? titlebarInsetValue.leading + sidebarToggleSpec.pastLightsOffset : sidebarToggleSpec.edgeOffset)
                - (toolbarInPanelValue ? frame : 0)
        )
        var effectiveToolbar: El<State>? = toolbarEl
        if effectiveToolbar == nil, var builder = toolbarBuilder {
            let needsLeadingClearance = (sidebarCfg?.state.isCollapsed ?? true) && sidebarToggleEl == nil
            if needsLeadingClearance && builder.leadingInset == 0 {
                builder = builder.inset(leading: max(0, leadPad - 12), trailing: builder.trailingInset)
            }
            effectiveToolbar = builder.build(k)
        }
        var floatingToggle: El<State>? = nil
        if let sidebarCfg, let toggleBtn = sidebarToggleEl, sidebarCfg.state.isCollapsed {
            if let bar = effectiveToolbar {
                effectiveToolbar = row().key("\(keyId)-toolbar-wrap").wFull().itemsCenter()
                    .child(row().pl(max(8, leadPad)).pr(sidebarToggleSpec.trailingGap).child(toggleBtn))
                    .child(row().grow(1).minW(0).child(bar))
            } else if toolbarInPanelValue {
                effectiveToolbar = row()
                    .key("\(keyId)-toggle-bar")
                    .wFull()
                    .h(toolbarHeight(k))
                    .pl(max(12, leadPad))
                    .pr(12)
                    .itemsCenter()
                    .child(toggleBtn)
                    .borderSides(bottom: 1.0, color: k.c.borderMuted)
            } else {
                floatingToggle = el()
                    .key("\(keyId)-toggle-float")
                    .pin(
                        top: max(8, titlebarInsetValue.top + (toolbarHeight(k) - toggleSide) * 0.5),
                        left: max(8, leadPad)
                    )
                    .z(30)
                    .child(toggleBtn)
            }
            if reducedMotionValue || paneMotionValue == .instant {
                // Moving the toggle out of the header creates a new wrapper.
                // Keep its entrance in lockstep with the collapsed pane.
                effectiveToolbar = effectiveToolbar?.instantEntrances()
                floatingToggle = floatingToggle?.instantEntrances()
            }
        }
        if let sharedSpring, let bar = effectiveToolbar {
            effectiveToolbar = bar.animateLayout(sharedSpring)
        }
        if let effectiveToolbar, !toolbarInPanelValue {
            mainCol = mainCol.child(effectiveToolbar)
        }
        let bodyEl: El<State> = el().key("\(keyId)-content").grow(1).minH(0).wFull().child(contentBuilder(state))

        var panel: El<State> = col()
            .key("\(keyId)-panel")
            .sizeFull()
            .bg(k.c.bgBase)
        if flatMainValue {
            let topBorder: Float = (!toolbarInPanelValue && hasToolbar) ? 1.0 : 0.0
            let rightBorder: Float = inspectorOpen ? 1.0 : 0.0
            let leftBorder: Float = sidebarOpen ? 1.0 : 0.0
            if topBorder > 0 || rightBorder > 0 || leftBorder > 0 {
                panel = panel.borderSides(top: topBorder, right: rightBorder, bottom: 0, left: leftBorder, color: k.c.borderMuted)
            }
        } else {
            panel = panel
                .rounded(k.radius.lg)
                .border(1.0, k.c.borderMuted)
                .clipRounded(k.radius.lg)
        }
        if let effectiveToolbar, toolbarInPanelValue {
            panel = panel.child(effectiveToolbar)
        }
        panel = panel.child(bodyEl)
        if let sharedSpring {
            panel = panel.animateLayout(sharedSpring)
        }

        if toolbarInPanelValue && frame > 0 {
            mainCol = mainCol.child(el().key("\(keyId)-titlebar-strip").wFull().h(frame).windowDrag())
        }
        let leftInset: Float = sidebarOpen ? 0 : frame
        let rightInset: Float = inspectorOpen ? 0 : frame
        var panelWrap: El<State> = el()
            .key("\(keyId)-panel-wrap")
            .grow(1)
            .minH(0)
            .wFull()
            .pl(leftInset)
            .pr(rightInset)
            .pb(frame)
            .child(panel)
        if let sharedSpring {
            panelWrap = panelWrap.animateLayout(sharedSpring)
        }
        mainCol = mainCol.child(panelWrap)

        if let floatingToggle {
            mainCol = mainCol.child(floatingToggle)
        }
        return mainCol
    }

    @inline(never)
    private func appendSidebarChildren(
        to rootRow: inout El<State>,
        state: State,
        kit k: Kit,
        frame: Float,
        toggleSide: Float,
        cfg sidebarCfg: PaneConfig,
        toggleEl sidebarToggleEl: El<State>?,
        sharedSpring sbSpring: Spring?
    ) {
        let pane = sidebarCfg.state
        let sbW = pane.shownWidth
        let sbFade = paneMotionValue.fade(
            spring: sbSpring ?? MotionTokens.SETTLE,
            open: pane.isOpen,
            reducedMotion: reducedMotionValue
        )
        var sbContent: El<State> = col()
            .key("\(keyId)-pane-content")
            .pin(top: 0, right: 0, bottom: 0)
            .w(pane.width)
            .hFull()
            .p(sidebarPaddingValue)
            .pt(max(sidebarPaddingValue, titlebarInsetValue.top))
            .opacity(pane.isOpen ? 1.0 : 0.0)
            .inert(!pane.isOpen)
        if !pane.isPeeking {
            sbContent = sbContent.child(sidebarCfg.builder(state))
        }
        if let sbSpring, !pane.fromPeek {
            sbContent = sbContent
                .animateLayout(sbSpring)
                .animateOpacity(sbFade)
        } else if reducedMotionValue && paneMotionValue.reducedFadeSeconds > 0 {
            sbContent = sbContent.animateOpacity(sbFade)
        }
        var sbPane: El<State> = col()
            .key("\(keyId)-sidebar-pane")
            .role(.region)
            .label("Sidebar")
            .w(sbW)
            .hFull()
            .clip(true)
            // The held splitter keeps capture until the drag ends, even at zero width.
            .inert(!pane.isOpen && !pane.isResizing)
            .child(sbContent)
        if !pane.isOpen {
            sbPane = sbPane.a11yHidden()
        } else {
            sbPane = sbPane.child(
                el()
                    .key("\(keyId)-pane-open")
                    .size(0, 0)
                    .a11yHidden()
                    .focusReturn("\(keyId)-sidebar-toggle")
            )
        }
        if sidebarPeekValue.isEnabled && !pane.isPeeking {
            sbPane = sbPane.child(
                el()
                    .key("\(keyId)-pane-surface")
                    .absolute(x: 0, y: 0)
                    .w(pane.width)
                    .hFull()
                    .bg(k.c.layer01)
                    .opacity(0)
                    .a11yHidden()
                    .inert(true)
            )
        }
        if let sbSpring, !pane.fromPeek {
            sbPane = sbPane.animateLayout(sbSpring)
        }
        if !pane.isCollapsed, showSidebarToggle, sidebarToggleSpec.isInHeader, let toggleBtn = sidebarToggleEl {
            sbPane = sbPane.child(
                row()
                    .key("\(keyId)-sidebar-toggle-slot")
                    .pin(top: max(8, titlebarInsetValue.top + (toolbarHeight(k) - toggleSide) * 0.5), right: max(8, sidebarPaddingValue))
                    .child(toggleBtn)
            )
        }
        if pane.isOpen || pane.isResizing {
            let grip = buildGrip(key: "\(keyId)-sidebar-grip", cfg: sidebarCfg, positiveGrows: true, kit: k)
                .pin(top: 0, right: 0, bottom: 0)
                .z(30)
            sbPane = sbPane.child(grip)
        }
        rootRow = rootRow.child(sbPane)
        if sbW <= 0 && sidebarPeekValue.isEnabled {
            appendSidebarPeek(to: &rootRow, state: state, kit: k, frame: frame, cfg: sidebarCfg, sbSpring: sbSpring)
        }
    }

    @inline(never)
    private func appendSidebarPeek(
        to rootRow: inout El<State>,
        state: State,
        kit k: Kit,
        frame: Float,
        cfg sidebarCfg: PaneConfig,
        sbSpring: Spring?
    ) {
        let pane = sidebarCfg.state
        let update = sidebarCfg.update
        let edgeTop = sidebarPeekValue.belowY ?? max(titlebarInsetValue.top, frame + toolbarHeight(k))
        if !pane.isPeeking {
            guard !pane.isResizing else { return }
            let edgeTrigger: El<State> = el()
                .key("\(keyId)-peek-edge")
                .transition(.none)
                .a11yHidden()
                .pin(top: edgeTop, bottom: 0, left: 0)
                .w(frame + sidebarPeekValue.edgeWidth)
                .z(34)
                .hoverDelays(sidebarPeekValue.edgeDelaySeconds, 0)
                .onHover { s, hovering, tx in
                    if hovering {
                        update(&s) { p in p.peekFrom(0) }
                    } else {
                        tx.liveOnly()
                    }
                }
            rootRow = rootRow.child(edgeTrigger)
            return
        }
        let holdZone: El<State> = el()
            .key("\(keyId)-peek-hold")
            .transition(.none)
            .a11yHidden()
            .pin(top: 0, bottom: 0, left: 0)
            .w(pane.width + sidebarPeekValue.holdMargin)
            .z(34)
            .hoverDelays(0, sidebarPeekValue.holdGraceSeconds)
            .onHover { s, hovering, tx in
                var ended = false
                update(&s) { p in
                    ended = p.peekHover(zone: PaneState.peekHold, inside: hovering)
                }
                if !ended {
                    tx.liveOnly()
                }
            }
        rootRow = rootRow.child(holdZone)

        let effectivePeekSpring = sidebarPeekValue.springOverride ?? k.motion.control
        let reducedFade = sidebarPeekValue.reducedFade(for: effectivePeekSpring)

        var peekSurface: El<State> = el()
            .key("\(keyId)-pane-surface")
            .pin(top: 0, right: 0, bottom: 0, left: 0)
            .bg(k.c.layer01)
            .a11yHidden()
        var peekDrawer: El<State> = col()
            .key("\(keyId)-sidebar-peek")
            .role(.region)
            .label("Sidebar")
            .pin(top: max(8, titlebarInsetValue.top + 8), bottom: 8, left: 8)
            .w(pane.width)
            .rounded(k.radius.lg)
            .bg(k.c.layer01)
            .border(1.0, k.c.borderBase)
            .shadows(k.shadowLayers(k.elevation.overlay))
            .z(35)
            .clip(true)
            .hoverDelays(0, sidebarPeekValue.holdGraceSeconds)
            .onHover { s, hovering, tx in
                var ended = false
                update(&s) { p in
                    ended = p.peekHover(zone: PaneState.peekPane, inside: hovering)
                }
                if !ended {
                    tx.liveOnly()
                }
            }
            .onKey { s, ev, _ in
                if ev.key == .escape {
                    update(&s) { p in p.endPeek() }
                    return true
                }
                return false
            }

        if reducedMotionValue {
            if reducedFade > 0 {
                let fadeAnim = Anim<Float>.tween(duration: reducedFade, easing: .easeInOut)
                peekSurface = peekSurface.animateOpacity(fadeAnim)
                peekDrawer = peekDrawer.transition(.opacity).animateOpacity(fadeAnim)
            } else {
                peekSurface = peekSurface.opacityMotion(Anim<Float>.instant)
                peekDrawer = peekDrawer.opacityMotion(Anim<Float>.instant)
            }
        } else if let peekSpring = sidebarPeekValue.springOverride ?? sbSpring,
                  peekSpring != Spring.none && peekSpring.duration > 0 {
            peekDrawer = peekDrawer.animateLayout(peekSpring)
        }

        if reducedMotionValue ? reducedFade <= 0 : effectivePeekSpring == .none {
            // The empty edge and hold zones and the drawer change together.
            // A springless peek has neither an entrance nor a lingering exit.
            peekDrawer = peekDrawer.transition(.none).instantEntrances()
        }
        peekDrawer = peekDrawer
            .child(peekSurface)
            .child(sidebarCfg.builder(state))
        rootRow = rootRow.child(peekDrawer)
    }

    @inline(never)
    private func appendInspectorChildren(
        to rootRow: inout El<State>,
        state: State,
        kit k: Kit,
        cfg inspectorCfg: PaneConfig,
        sharedSpring insSpring: Spring?
    ) {
        let pane = inspectorCfg.state
        let insW = pane.shownWidth
        let insFade = paneMotionValue.fade(
            spring: insSpring ?? MotionTokens.SETTLE,
            open: pane.isOpen,
            reducedMotion: reducedMotionValue
        )
        var insContent: El<State> = col()
            .key("\(keyId)-inspector-pane-content")
            .pin(top: 0, bottom: 0, left: 0)
            .w(pane.width)
            .hFull()
            .p(sidebarPaddingValue)
            .opacity(pane.isOpen ? 1.0 : 0.0)
            .inert(!pane.isOpen)
            .child(inspectorCfg.builder(state))
        if let insSpring {
            insContent = insContent
                .animateLayout(insSpring)
                .animateOpacity(insFade)
        } else if reducedMotionValue && paneMotionValue.reducedFadeSeconds > 0 {
            insContent = insContent.animateOpacity(insFade)
        }
        var insPane: El<State> = col()
            .key("\(keyId)-inspector-pane")
            .role(.region)
            .label("Inspector")
            .w(insW)
            .hFull()
            .clip(true)
            // The held splitter keeps capture until the drag ends, even at zero width.
            .inert(!pane.isOpen && !pane.isResizing)
            .child(insContent)
        if !pane.isOpen {
            insPane = insPane.a11yHidden()
        }
        if let insSpring {
            insPane = insPane.animateLayout(insSpring)
        }
        if pane.isOpen || pane.isResizing {
            let grip = buildGrip(key: "\(keyId)-inspector-grip", cfg: inspectorCfg, positiveGrows: false, kit: k)
                .pin(top: 0, bottom: 0, left: 0)
                .z(30)
            insPane = insPane.child(grip)
        }
        rootRow = rootRow.child(insPane)
    }
}
