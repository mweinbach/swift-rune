import Foundation
import Rune

/// Visual metrics and colours for `Tree` and `TreeRowItem` (`rune_kit::tree::TreeStyle`).
public struct TreeStyle: Sendable, Equatable {
    public var rowHeight: Float
    /// Points each level indents.
    public var indent: Float
    /// Horizontal padding at the row's ends.
    public var padding: Float
    /// Hairlines down each indent level.
    public var guides: Bool
    public var guide: Color
    public var selected: Color
    public var hover: Color
    public var gap: Float
    public var radius: Float
    public var labelFont: TextStyle
    public var labelRest: Color
    public var labelSelected: Color
    public var labelFade: Float?
    public var chevronOnly: Bool
    public var chevron: SVGIcon?
    public var chevronNudge: Float
    public var chevronRest: Color
    public var chevronSelected: Color
    public var guidesHover: Float?

    public init(
        rowHeight: Float = 24.0,
        indent: Float = 14.0,
        padding: Float = 6.0,
        guides: Bool = true,
        guide: Color,
        selected: Color,
        hover: Color,
        gap: Float = 4.0,
        radius: Float,
        labelFont: TextStyle,
        labelRest: Color,
        labelSelected: Color,
        labelFade: Float? = nil,
        chevronOnly: Bool = false,
        chevron: SVGIcon? = nil,
        chevronNudge: Float = 0.0,
        chevronRest: Color,
        chevronSelected: Color,
        guidesHover: Float? = nil
    ) {
        self.rowHeight = rowHeight
        self.indent = indent
        self.padding = padding
        self.guides = guides
        self.guide = guide
        self.selected = selected
        self.hover = hover
        self.gap = gap
        self.radius = radius
        self.labelFont = labelFont
        self.labelRest = labelRest
        self.labelSelected = labelSelected
        self.labelFade = labelFade
        self.chevronOnly = chevronOnly
        self.chevron = chevron
        self.chevronNudge = chevronNudge
        self.chevronRest = chevronRest
        self.chevronSelected = chevronSelected
        self.guidesHover = guidesHover
    }

    public static func fromKit(_ k: Kit) -> TreeStyle {
        TreeStyle(
            rowHeight: 24.0,
            indent: 14.0,
            padding: 6.0,
            guides: true,
            guide: k.c.borderMuted,
            selected: k.alpha(k.c.textAccent, k.dark ? 0.24 : 0.2),
            hover: k.c.hover,
            gap: 4.0,
            radius: k.radius.sm,
            labelFont: k.ty.ui,
            labelRest: k.c.textBase,
            labelSelected: k.c.textBase,
            labelFade: nil,
            chevronOnly: false,
            chevron: nil,
            chevronNudge: 0.0,
            chevronRest: k.c.iconMuted,
            chevronSelected: k.c.iconMuted,
            guidesHover: nil
        )
    }

    public func hover(_ c: Color) -> TreeStyle {
        var copy = self
        copy.hover = c
        return copy
    }

    public func gap(_ gap: Float) -> TreeStyle {
        var copy = self
        copy.gap = gap
        return copy
    }

    public func radius(_ r: Float) -> TreeStyle {
        var copy = self
        copy.radius = r
        return copy
    }

    public func label(_ font: TextStyle, rest: Color, selected: Color) -> TreeStyle {
        var copy = self
        copy.labelFont = font
        copy.labelRest = rest
        copy.labelSelected = selected
        return copy
    }

    public func fadeLongLabels(_ width: Float) -> TreeStyle {
        var copy = self
        copy.labelFade = max(0.0, width)
        return copy
    }

    public func chevronOnlyFolders(_ on: Bool) -> TreeStyle {
        var copy = self
        copy.chevronOnly = on
        return copy
    }

    public func chevron(_ glyph: SVGIcon) -> TreeStyle {
        var copy = self
        copy.chevron = glyph
        return copy
    }

    public func chevronColors(rest: Color, selected: Color) -> TreeStyle {
        var copy = self
        copy.chevronRest = rest
        copy.chevronSelected = selected
        return copy
    }

    public func chevronNudge(_ dy: Float) -> TreeStyle {
        var copy = self
        copy.chevronNudge = dy
        return copy
    }

    public func guidesOnHover(_ opacity: Float) -> TreeStyle {
        var copy = self
        copy.guidesHover = min(1.0, max(0.0, opacity))
        return copy
    }
}

/// Builder for a standard tree row after its indent and chevron (`rune_kit::tree::TreeItem`).
/// Named `TreeRowItem` in Swift because `TreeItem<ID>` is kept for legacy callers.
public struct TreeRowItem<State> {
    public var labelText: String
    /// Element between the chevron and the icon (`TreeItem::leading`, db1c0bc2b).
    public var leadingElement: El<State>?
    public var iconSVG: SVGIcon?
    public var iconColorValue: Color?
    public var labelColorValue: Color?
    public var highlightQuery: String?
    public var changesPair: (UInt32, UInt32)?
    public var dotColor: Color?
    public var badgeText: String?
    public var trailingElements: [El<State>] = []

    public init(_ label: String) {
        self.labelText = label
    }

    /// A file tree's row: the node's name and its folder or file icon (`FileNode.icon(isOpen:)`).
    public static func file<D>(_ node: FileNode<D>, row: TreeRow) -> TreeRowItem<State> {
        TreeRowItem(node.name).icon(node.icon(isOpen: row.expanded == true))
    }

    /// An element placed between the disclosure chevron and the icon (or label when there is no
    /// icon), vertically centred and indented with the row. Presses on it go to the leading
    /// element only and never select, open or toggle the row (`TreeItem::leading`, db1c0bc2b).
    public func leading(_ e: El<State>) -> TreeRowItem<State> {
        var copy = self
        copy.leadingElement = e
        return copy
    }

    func prependLeading(_ e: El<State>, gap: Float) -> TreeRowItem<State> {
        var copy = self
        if let rest = leadingElement {
            copy.leadingElement = row().role(.presentation).gap(gap).itemsCenter().child(e).child(rest)
        } else {
            copy.leadingElement = e
        }
        return copy
    }

    public func icon(_ i: SVGIcon) -> TreeRowItem<State> {
        var copy = self
        copy.iconSVG = i
        return copy
    }

    public func iconColor(_ c: Color) -> TreeRowItem<State> {
        var copy = self
        copy.iconColorValue = c
        return copy
    }

    public func labelColor(_ c: Color) -> TreeRowItem<State> {
        var copy = self
        copy.labelColorValue = c
        return copy
    }

    public func highlight(_ query: String) -> TreeRowItem<State> {
        var copy = self
        copy.highlightQuery = query.isEmpty ? nil : query
        return copy
    }

    public func changes(added: UInt32, removed: UInt32) -> TreeRowItem<State> {
        var copy = self
        copy.changesPair = (added > 0 || removed > 0) ? (added, removed) : nil
        return copy
    }

    public func dot(_ c: Color) -> TreeRowItem<State> {
        var copy = self
        copy.dotColor = c
        return copy
    }

    public func badge(_ b: String) -> TreeRowItem<State> {
        var copy = self
        copy.badgeText = b
        return copy
    }

    public func trailing(_ e: El<State>) -> TreeRowItem<State> {
        var copy = self
        copy.trailingElements.append(e)
        return copy
    }

    /// Builds the row element without interaction handlers (reusable by `SidebarRow` etc.).
    public func build(kit k: Kit, row r: TreeRow, style: TreeStyle) -> El<State> {
        let chevronW: Float = 16
        var element = baseRow(kit: k, row: r, style: style)
        appendGuides(to: &element, row: r, style: style, chevronW: chevronW)
        appendIcons(to: &element, kit: k, row: r, style: style, chevronW: chevronW)
        element.children.append(rowLabel(kit: k, row: r, style: style))
        appendAccessories(to: &element, kit: k)
        element.children.append(contentsOf: trailingElements)
        return element
    }

    private func baseRow(kit k: Kit, row r: TreeRow, style: TreeStyle) -> El<State> {
        var e: El<State> = row()
            .role(.treeItem)
            .label(labelText)
            .itemSelected(r.selected)
            .focusSelected(r.selected)
            .wFull()
            .h(style.rowHeight)
            .shrink(0.0)
            .pl(style.padding + Float(r.depth) * style.indent)
            .pr(style.padding)
            .gap(style.gap)
            .itemsCenter()
            .rounded(style.radius)
            .animate(k.motion.control)

        e.a11yLevel = Int(r.depth) + 1
        if let open = r.expanded {
            e = e.expanded(open)
        }

        var said: [String] = []
        if let (add, del) = changesPair {
            if add > 0 { said.append("\(add) added") }
            if del > 0 { said.append("\(del) removed") }
        }
        if let badgeText {
            said.append(badgeText)
        }
        e = e.description(said.joined(separator: ", "))

        e = r.selected ? e.bg(style.selected) : k.applyHoverMotion(e.hover(style.hover))
        if r.cursor && r.multi {
            e = e.outline(width: 1.0, offset: -1.0, color: k.c.borderFocus)
        }

        return e
    }

    private func appendGuides(to e: inout El<State>, row r: TreeRow, style: TreeStyle, chevronW: Float) {
        if style.guides {
            for level in 0..<r.depth {
                let x = style.padding + Float(level) * style.indent + chevronW * 0.5 - 0.5
                var guide: El<State> = el()
                    .key("guide\(level)")
                    .pin(top: 0.0, bottom: 0.0, left: x)
                    .w(1.0)
                    .bg(style.guide)
                    .a11yHidden()
                if let opacity = style.guidesHover { guide = guide.groupOpacity(0, opacity) }
                e.children.append(guide)
            }
        }
    }

    private func appendIcons(to e: inout El<State>, kit k: Kit, row r: TreeRow, style: TreeStyle, chevronW: Float) {
        let isFolder = r.expanded != nil
        // A file's icon takes the chevron's lane in a chevron-only tree, unless a leading element
        // sits after the chevron and needs every sibling at the same depth to line up.
        let iconInLane = style.chevronOnly && !isFolder && iconSVG != nil && leadingElement == nil
        let chevronBox: El<State> = el().key("chevron").size(chevronW, chevronW).itemsCenter().justifyCenter().a11yHidden()
        if let open = r.expanded {
            let chevronColor = r.selected ? style.chevronSelected : style.chevronRest
            let chevronGlyph: El<State> = Rune.icon(style.chevron ?? k.glyph.chevronDown, size: 16.0)
                .key("glyph")
                .color(chevronColor)
                .iconRotation(open ? 0.0 : -.pi * 0.5)
                .mirrorInRtl()
                .animate(k.motion.control)
                .offset(0.0, style.chevronNudge)
            e.children.append(chevronBox.child(chevronGlyph))
        } else if !iconInLane {
            e.children.append(chevronBox)
        }
        if let leadingElement {
            e.children.append(Self.leadingSlot(leadingElement))
        }

        if let svg = iconSVG, !(style.chevronOnly && isFolder) {
            e.children.append(
                Rune.icon(svg, size: 16.0)
                    .key("icon")
                    .color(iconColorValue ?? k.c.iconMuted)
                    .a11yHidden()
            )
        }
    }

    private func rowLabel(kit k: Kit, row r: TreeRow, style: TreeStyle) -> El<State> {
        let c = k.c
        let labelColor = labelColorValue ?? (r.selected ? style.labelSelected : style.labelRest)
        let labelFont = style.labelFont
        let labelEl: El<State>
        if let query = highlightQuery, let range = Self.findCI(labelText, query) {
            let prefix = String(labelText[..<range.lowerBound])
            let match = String(labelText[range])
            let suffix = String(labelText[range.upperBound...])
            var spans: [TextSpan] = []
            if !prefix.isEmpty {
                spans.append(TextSpan(prefix, color: labelColor))
            }
            spans.append(TextSpan(
                match,
                color: c.textBase,
                background: k.alpha(c.textAccent, 0.22),
                weight: 650.0,
                pad: 1.0
            ))
            if !suffix.isEmpty {
                spans.append(TextSpan(suffix, color: labelColor))
            }
            labelEl = rich(spans)
        } else {
            labelEl = text(labelText)
        }

        var label = labelEl
            .key("label")
            .font(labelFont)
            .color(labelColor)
            .grow(1.0)
            .shrink(1.0)
            .minW(0.0)
        if let width = style.labelFade {
            label = label.truncateFadeWidth(width / max(1, labelFont.size))
        } else {
            label = label.truncate()
        }
        return label.helpWhenTruncated(labelText).a11yHidden()
    }

    private func appendAccessories(to e: inout El<State>, kit k: Kit) {
        let c = k.c
        if let (add, del) = changesPair {
            var counts: El<State> = row().key("changes").gap(4.0).itemsCenter().a11yHidden()
            let f = k.ty.textXsmall.features("'tnum' 1")
            if add > 0 {
                counts = counts.child(text("+\(add)").key("added").font(f).color(c.success.icon))
            }
            if del > 0 {
                counts = counts.child(text("\u{2212}\(del)").key("removed").font(f).color(c.danger.icon))
            }
            e.children.append(counts)
        }

        if let b = badgeText {
            e.children.append(text(b).key("badge").font(k.ty.textXsmallMedium).color(c.textMuted).a11yHidden())
        }
        if let d = dotColor {
            e.children.append(el().key("dot").size(6.0, 6.0).rounded(3.0).bg(d).ml(5.0).mr(5.0).a11yHidden())
        }
    }

    /// Wraps a row's leading element so presses anywhere inside it go to that element only (never
    /// falling through to the row's selection, open or toggle handlers), while keeping the wrapper
    /// transparent in the accessibility tree (`tree/view.rs::leading_slot`).
    static func leadingSlot(_ leading: El<State>) -> El<State> {
        row()
            .key("leading")
            .role(.presentation)
            .itemsCenter()
            .onPressTxAny { tx in tx.liveOnly() }
            .focusable(false)
            .preserveFocusOnPress(true)
            .child(leading)
    }

    internal static func findCI(_ s: String, _ q: String) -> Range<String.Index>? {
        if q.isEmpty {
            return s.startIndex..<s.startIndex
        }
        // ASCII folds byte for byte, so a search never has to lower a whole row: every mounted row
        // runs this on every build (`tree/view.rs::find_ci`, `7906ba6b5`).
        if s.utf8.allSatisfy({ $0 < 0x80 }) && q.utf8.allSatisfy({ $0 < 0x80 }) {
            let sUTF8 = s.utf8
            let qUTF8 = q.utf8
            let qLen = qUTF8.count
            guard sUTF8.count >= qLen else { return nil }
            @inline(__always)
            func foldASCII(_ b: UInt8) -> UInt8 {
                (b >= 65 && b <= 90) ? (b &+ 32) : b
            }
            if let hit = sUTF8.withContiguousStorageIfAvailable({ sBuf -> Int? in
                qUTF8.withContiguousStorageIfAvailable { qBuf -> Int? in
                    let limit = sBuf.count - qLen
                    for start in 0...limit {
                        var ok = true
                        for j in 0..<qLen {
                            if foldASCII(sBuf[start + j]) != foldASCII(qBuf[j]) {
                                ok = false
                                break
                            }
                        }
                        if ok { return start }
                    }
                    return nil
                } ?? nil
            }) {
                guard let startOff = hit else { return nil }
                let lo = sUTF8.index(sUTF8.startIndex, offsetBy: startOff)
                let hi = sUTF8.index(lo, offsetBy: qLen)
                return lo..<hi
            }
            var cur = sUTF8.startIndex
            let remaining = sUTF8.count - qLen
            for _ in 0...remaining {
                var si = cur
                var qi = qUTF8.startIndex
                var ok = true
                while qi < qUTF8.endIndex {
                    if foldASCII(sUTF8[si]) != foldASCII(qUTF8[qi]) {
                        ok = false
                        break
                    }
                    sUTF8.formIndex(after: &si)
                    qUTF8.formIndex(after: &qi)
                }
                if ok { return cur..<si }
                sUTF8.formIndex(after: &cur)
            }
            return nil
        }
        let folded = s.lowercased()
        guard folded.utf8.count == s.utf8.count else { return s.range(of: q, options: .literal) }
        guard let range = folded.range(of: q.lowercased(), options: .literal) else { return nil }
        let bytes = s.utf8
        let start = bytes.index(bytes.startIndex, offsetBy: folded.utf8.distance(from: folded.startIndex, to: range.lowerBound))
        let end = bytes.index(start, offsetBy: folded.utf8.distance(from: range.lowerBound, to: range.upperBound))
        guard let lo = start.samePosition(in: s), let hi = end.samePosition(in: s) else { return nil }
        return lo..<hi
    }
}

private enum TreeScrollBarMode: Sendable {
    case none
    case kit
    case styled(KitScrollBarStyle)
}

/// Per-runtime live layout cache for keyboard context-menu (`ContextMenu` / `Shift+F10`) anchoring
/// on the cursor row without committing frames.
private final class TreeMenuAnchor {
    private static let keptTrees: Int = 64
    private static let keptRows: Int = 256

    let rootRect = Live<MotionRect>(.zero)
    private var rows: [String: Live<MotionRect>] = [:]

    func rect(for id: String) -> Live<MotionRect> {
        if let existing = rows[id] { return existing }
        if rows.count >= Self.keptRows {
            rows.removeAll(keepingCapacity: true)
        }
        let created = Live<MotionRect>(.zero)
        rows[id] = created
        return created
    }

    func rectIfPresent(for id: String) -> MotionRect? {
        rows[id]?.get()
    }

    private struct CacheKey: Hashable {
        let runtime: UInt64
        let tree: String
    }

    private final class Store {
        var entries: [CacheKey: TreeMenuAnchor] = [:]
    }

    static func forTree(_ treeKey: String) -> TreeMenuAnchor {
        guard let runtime = currentRuntimeId() else { return TreeMenuAnchor() }
        let store = runeExecutionLocal(forKey: "rune.kit.treeMenuAnchors", create: Store.init)
        let key = CacheKey(runtime: runtime, tree: treeKey)
        if let existing = store.entries[key] { return existing }
        if store.entries.count >= keptTrees {
            store.entries.removeAll(keepingCapacity: true)
        }
        let created = TreeMenuAnchor()
        store.entries[key] = created
        return created
    }
}

/// A virtualised tree over a `TreeModel` stored in `State` (`rune_kit::tree::Tree`).
public struct Tree<State, T: Sendable> {
    private let get: (State) -> TreeModel<T>
    private let update: (inout State, (inout TreeModel<T>) -> Void) -> Void
    private let label: (T) -> String
    private var rowBuilder: ((T, TreeRow) -> TreeRowItem<State>)?
    private var onSelectHandler: ((inout State, String, inout Tx) -> Void)?
    private var onOpenHandler: ((inout State, String, inout Tx) -> Void)?
    private var onToggleHandler: ((inout State, String, Bool, inout Tx) -> Void)?
    private var onMenuHandler: ((inout State, String, PointerPress, inout Tx) -> Void)?
    private var checkboxGet: ((State, String) -> Bool?)?
    private var checkboxSet: ((inout State, String, Bool, inout Tx) -> Void)?
    private var styleOverride: TreeStyle?
    private var a11yName: String?
    private var rtl: Bool = false
    private var scrollBarMode: TreeScrollBarMode = .none

    public init(
        _ keyPath: WritableKeyPath<State, TreeModel<T>>,
        label: @escaping (T) -> String
    ) {
        self.get = { $0[keyPath: keyPath] }
        self.update = { state, body in body(&state[keyPath: keyPath]) }
        self.label = label
    }

    public init(
        get: @escaping (State) -> TreeModel<T>,
        update: @escaping (inout State, (inout TreeModel<T>) -> Void) -> Void,
        label: @escaping (T) -> String
    ) {
        self.get = get
        self.update = update
        self.label = label
    }

    public func row(_ f: @escaping (T, TreeRow) -> TreeRowItem<State>) -> Tree<State, T> {
        var copy = self
        copy.rowBuilder = f
        return copy
    }

    public func onSelect(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Tree<State, T> {
        var copy = self
        copy.onSelectHandler = f
        return copy
    }

    public func onOpen(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Tree<State, T> {
        var copy = self
        copy.onOpenHandler = f
        return copy
    }

    /// A branch was opened (`open == true`) or closed (`open == false`) by click, keyboard, or an
    /// assistive `Expand` / `Collapse` action, after the model's expanded state has updated
    /// (`Tree::on_toggle`, #1963).
    public func onToggle(_ f: @escaping (inout State, String, Bool, inout Tx) -> Void) -> Tree<State, T> {
        var copy = self
        copy.onToggleHandler = f
        return copy
    }

    /// A row's context menu was asked for: secondary press on it, the Menu key or Shift+F10 on
    /// the cursor row, or an assistive `ShowContextMenu` action on it (`Tree::on_menu`, #2574).
    public func onMenu(_ f: @escaping (inout State, String, PointerPress, inout Tx) -> Void) -> Tree<State, T> {
        var copy = self
        copy.onMenuHandler = f
        return copy
    }

    /// Draws a `Checkbox` as each row's leading element, reports its checked state (`checked`,
    /// `unchecked` or `mixed`) on each `treeitem` in the accessibility tree, and makes Space
    /// toggle the focused row's checkbox while Return keeps opening or toggling the row
    /// (`Tree::checkboxes`, db1c0bc2b).
    ///
    /// `get` returns `true` when checked, `false` when unchecked, and `nil` when indeterminate.
    /// `set` receives the row id and the next value (`false` from `true`, `true` from `false` or
    /// `nil`); propagating a parent's state to its children stays the app's decision.
    public func checkboxes(
        get: @escaping (State, String) -> Bool?,
        set: @escaping (inout State, String, Bool, inout Tx) -> Void
    ) -> Tree<State, T> {
        var copy = self
        copy.checkboxGet = get
        copy.checkboxSet = set
        return copy
    }

    /// Draws a kit scroll bar on the tree's viewport using `KitScrollBarStyle.fromKit` when `on`
    /// is true, following `Rune.systemScrollBars()`. Off by default (`Tree::scroll_bar`, #2574).
    public func scrollBar(_ on: Bool = true) -> Tree<State, T> {
        var copy = self
        copy.scrollBarMode = on ? .kit : .none
        return copy
    }

    /// Draws a scroll bar on the tree's viewport in `style`, following `Rune.systemScrollBars()`
    /// (`Tree::scroll_bar_styled`, #2574).
    public func scrollBarStyled(_ style: KitScrollBarStyle) -> Tree<State, T> {
        var copy = self
        copy.scrollBarMode = .styled(style)
        return copy
    }

    public func style(_ s: TreeStyle) -> Tree<State, T> {
        var copy = self
        copy.styleOverride = s
        return copy
    }

    public func name(_ n: String) -> Tree<State, T> {
        var copy = self
        copy.a11yName = n
        return copy
    }

    public func rightToLeft(_ on: Bool) -> Tree<State, T> {
        var copy = self
        copy.rtl = on
        return copy
    }

    public func build(_ state: State, cx: Cx<State>? = nil, kit k: Kit) -> El<State> {
        let style = styleOverride ?? TreeStyle.fromKit(k)
        let get = self.get
        let model = get(state)
        let count = model.visibleCount
        let treeKey = model.key
        let rh = max(1.0, style.rowHeight)
        let upd = update
        let makeItem = rowBuilder
        let rowLabel = label
        let selectRow = onSelectHandler
        let openRow = onOpenHandler
        let toggleRow = onToggleHandler
        let menuRow = onMenuHandler
        let menuAnchor = menuRow != nil ? TreeMenuAnchor.forTree(treeKey) : nil
        let checkGet = checkboxGet
        let checkSet = checkboxSet

        let rows: El<State> = col()
            .key("\(treeKey)-rows", byteExact: true)
            .wFull()
            .growth()
            .virtualRows(count: count, estimatedRowHeight: rh, byteExactKeys: true, key: { state, index in
                get(state).visibleID(at: index) ?? ""
            }, build: { state, index in
                guard let (data, row) = get(state).row(at: index) else { return el() }
                var item = makeItem?(data, row) ?? TreeRowItem(rowLabel(data))
                let id = row.id
                let isFolder = row.expanded != nil
                var checkState: Bool?? = nil
                if let checkGet, let checkSet {
                    let current = checkGet(state, id)
                    let checkbox = Checkbox<State>(checked: current == true)
                        .indeterminate(current == nil)
                        .onToggleTx { s, tx in
                            let next = checkGet(s, id) != true
                            checkSet(&s, id, next, &tx)
                        }
                        .build(k)
                        .key("checkbox")
                        .focusable(false)
                        .preserveFocusOnPress(true)
                        .a11yHidden()
                    item = item.prependLeading(checkbox, gap: style.gap)
                    checkState = .some(current)
                }
                var element = item.build(kit: k, row: row, style: style)
                    .key(id)
                if let checkState {
                    if let on = checkState {
                        element = element.checked(on)
                    } else {
                        element = element.checkedMixed()
                    }
                }
                element = element
                    .onClickPress { state, press, tx in
                        tx.focus(treeKey)
                        var toggled: Bool? = nil
                        upd(&state) { model in
                            toggled = model.clickRow(id, openable: isFolder, mods: press.mods)
                        }
                        selectRow?(&state, id, &tx)
                        if let toggled {
                            toggleRow?(&state, id, toggled, &tx)
                        }
                    }
                    .focusable(false)
                if !isFolder, let openRow {
                    element = element.onDoubleClick { state, tx in openRow(&state, id, &tx) }
                }
                if let menuRow {
                    element = element.onSecondaryClick { state, press, tx in
                        menuRow(&state, id, press, &tx)
                    }
                    if let menuAnchor {
                        element = element.drawnRectInto(menuAnchor.rect(for: id))
                    }
                }
                return element
            })
            .virtualRowsVersion(model.visibleOrderVersion)

        let baseViewport: El<State> = col()
            .key("\(treeKey)-viewport", byteExact: true)
            .wFull()
            .grow(1.0)
            .minH(0.0)
            .scrollY()
            .onLayoutTx { state, rect, tx in
                upd(&state) { model in
                    if model.viewport == rect[3] && model.rowHeight == rh { tx.liveOnly() }
                    model.viewport = rect[3]
                    model.rowHeight = rh
                }
            }
            .child(rows)

        let viewport: El<State>
        switch scrollBarMode {
        case .none:
            viewport = baseViewport
        case .kit:
            viewport = baseViewport.scrollBarStyled(KitScrollBarStyle.fromKit(k), viewportKey: "\(treeKey)-viewport")
        case .styled(let bar):
            viewport = baseViewport.scrollBarStyled(bar, viewportKey: "\(treeKey)-viewport")
        }

        let isRtl = rtl

        var root: El<State> = col()
            .key(treeKey, byteExact: true)
            .role(.tree)
            .focusable(true)
            .wFull()
            .child(viewport)
            .onKey { s, ev, tx in
                if let checkGet, let checkSet {
                    let isSpace: Bool = switch ev.key {
                    case .space, .text(" "): true
                    default: false
                    }
                    if isSpace, treeAllowsListMods(ev.mods), !ev.mods.cmd {
                        let current = get(s)
                        guard let id = current.cursorID, current.visibleRow(of: id) != nil else { return false }
                        if tx.keyRepeat() { return true }
                        let next = checkGet(s, id) != true
                        checkSet(&s, id, next, &tx)
                        return true
                    }
                }
                if let menuRow, !tx.keyRepeat() {
                    let m = ev.mods
                    let plain = !m.cmd && !m.ctrl && !m.alt && !m.logo
                    let isMenuKey = (plain && !m.shift && ev.key == .contextMenu)
                        || (plain && m.shift && ev.key == .f(10))
                    if isMenuKey {
                        let current = get(s)
                        guard let cursor = current.cursorID,
                              current.visibleRow(of: cursor) != nil,
                              let rowRect = menuAnchor?.rectIfPresent(for: cursor),
                              rowRect.width > 0 || rowRect.height > 0 else {
                            return false
                        }
                        let rootRect = menuAnchor?.rootRect.get() ?? .zero
                        var anchorX = rowRect.left
                        var anchorY = rowRect.bottom
                        if rootRect.width > 0 && rootRect.height > 0 {
                            anchorX = min(max(anchorX, rootRect.left), rootRect.right)
                            anchorY = min(max(anchorY, rootRect.top), rootRect.bottom)
                        }
                        let press = PointerPress(
                            window: Vec2(anchorX, anchorY),
                            local: Vec2(anchorX - rowRect.left, anchorY - rowRect.top),
                            elementSize: Vec2(rowRect.width, rowRect.height),
                            button: .secondary,
                            mods: .none,
                            clicks: 1
                        )
                        menuRow(&s, cursor, press, &tx)
                        return true
                    }
                }
                var before: String?
                var beforeOpen: Bool?
                var after: String?
                var toggled: (String, Bool)?
                var outcome: TreeKey = .ignored
                upd(&s) { m in
                    m.setRightToLeft(isRtl)
                    before = m.cursorID
                    beforeOpen = before.map { m.isExpanded($0) }
                    outcome = m.handleKey(ev, label: rowLabel, tx: &tx)
                    after = m.cursorID
                    if let before {
                        let nowOpen = m.isExpanded(before)
                        if beforeOpen != nowOpen {
                            toggled = (before, nowOpen)
                        }
                    }
                }
                switch outcome {
                case .ignored:
                    return false
                case .handled:
                    if let after, before?.utf8.elementsEqual(after.utf8) != true {
                        selectRow?(&s, after, &tx)
                    }
                    if let (id, open) = toggled {
                        toggleRow?(&s, id, open, &tx)
                    }
                    return true
                case .open(let id):
                    openRow?(&s, id, &tx)
                    return true
                }
            }

        if let a11yName { root = root.label(a11yName) }
        if let cursor = model.cursorID { root = root.activeDescendant(cursor) }
        if style.guidesHover != nil { root = k.applyHoverMotion(root.hoverGroup()) }
        if let menuAnchor { root = root.drawnRectInto(menuAnchor.rootRect) }
        return root
    }
}

/// Whether a list may react to a key with these modifiers (`list_nav::allows_list_mods`).
func treeAllowsListMods(_ m: Mods) -> Bool {
    !(m.alt || (m.ctrl && !m.cmd) || (m.logo && !m.cmd))
}

extension Kit {
    /// Renders a `Tree` view bound to a `TreeModel` in `State`.
    public func tree<State, T: Sendable>(
        _ keyPath: WritableKeyPath<State, TreeModel<T>>,
        state: State,
        cx: Cx<State>? = nil,
        label: @escaping (T) -> String,
        row: ((T, TreeRow) -> TreeRowItem<State>)? = nil,
        onSelect: ((inout State, String, inout Tx) -> Void)? = nil,
        onOpen: ((inout State, String, inout Tx) -> Void)? = nil,
        onToggle: ((inout State, String, Bool, inout Tx) -> Void)? = nil,
        onMenu: ((inout State, String, PointerPress, inout Tx) -> Void)? = nil,
        style: TreeStyle? = nil,
        name: String? = nil,
        rightToLeft: Bool = false,
        scrollBar: Bool = false,
        scrollBarStyle: KitScrollBarStyle? = nil
    ) -> El<State> {
        var builder = Tree(keyPath, label: label)
        if let row { builder = builder.row(row) }
        if let onSelect { builder = builder.onSelect(onSelect) }
        if let onOpen { builder = builder.onOpen(onOpen) }
        if let onToggle { builder = builder.onToggle(onToggle) }
        if let onMenu { builder = builder.onMenu(onMenu) }
        if let style { builder = builder.style(style) }
        if let name { builder = builder.name(name) }
        if rightToLeft { builder = builder.rightToLeft(true) }
        if let scrollBarStyle {
            builder = builder.scrollBarStyled(scrollBarStyle)
        } else if scrollBar {
            builder = builder.scrollBar(true)
        }
        return builder.build(state, cx: cx, kit: self)
    }
}
