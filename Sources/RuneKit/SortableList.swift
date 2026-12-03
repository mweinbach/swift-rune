import Foundation
import Rune

// General-purpose sortable list beyond `SidebarRow.reorder` (`rune_kit::sortable`, upstream 4f64f825d).
//
// Supports arbitrary keyed `El` rows of mixed heights, pointer drag with edge auto-scroll,
// accessible keyboard reordering (lift-move-drop with `Space`/`Enter`, `ArrowUp`/`ArrowDown`,
// `Escape`, direct `Alt+Arrow` moves, assistive custom actions, and live ARIA announcements), and
// moves across groups (including into empty groups and onto group headers).
//
// All interaction phases are driven by an explicit state machine (`SortableState`).

/// Stable element key for an item slot inside a `SortableList` keyed `listKey` (`sortable::item_key`).
public func itemKey(_ listKey: String, _ itemId: String) -> String {
    "\(listKey)-item-\(itemId)"
}

/// Stable element key for a group container inside a `SortableList` keyed `listKey` (`sortable::group_key`).
public func groupKey(_ listKey: String, _ groupId: String) -> String {
    "\(listKey)-group-\(groupId)"
}

/// Stable element key for a group header inside a `SortableList` keyed `listKey` (`sortable::group_header_key`).
public func groupHeaderKey(_ listKey: String, _ groupId: String) -> String {
    "\(listKey)-header-\(groupId)"
}

/// Stable element key for the built-in scroll viewport of a `SortableList` keyed `listKey`
/// (`sortable::scroll_viewport_key`).
public func scrollViewportKey(_ listKey: String) -> String {
    "\(listKey)-scroll"
}

/// One sortable item wrapping any arbitrary `El` (of any height) (`rune_kit::sortable::SortableItem`).
public struct SortableItem<State> {
    var id: String
    var label: String
    var content: El<State>

    /// Creates a sortable item with a stable `id`, accessible `label` (used for screen-reader
    /// announcements and `El.label`), and arbitrary `content` element.
    public init(_ id: String, _ label: String, _ content: El<State>) {
        self.id = id
        self.label = label
        self.content = content
    }
}

/// A named group inside a `SortableList`, supporting cross-group moves, header drops,
/// collapsed groups, and empty-group drop zones (`rune_kit::sortable::SortableGroup`).
public struct SortableGroup<State> {
    var id: String
    var label: String
    var headerEl: El<State>?
    var isCollapsed: Bool
    var emptyPlaceholderEl: El<State>?
    var itemsList: [SortableItem<State>]

    /// Creates a new group with a stable `id` and display/accessible `label`.
    public init(_ id: String, _ label: String) {
        self.id = id
        self.label = label
        headerEl = nil
        isCollapsed = false
        emptyPlaceholderEl = nil
        itemsList = []
    }

    /// Replaces the default themed group header with a custom element. Dragging an item from
    /// another group onto the header appends it to this group.
    public func header(_ header: El<State>) -> Self {
        var c = self
        c.headerEl = header
        return c
    }

    /// Collapses or expands this group. Collapsed groups hide their items while keeping their
    /// header as a drop target (appending dropped items to the group).
    public func collapsed(_ collapsed: Bool) -> Self {
        var c = self
        c.isCollapsed = collapsed
        return c
    }

    /// Custom placeholder shown when the group has no items.
    public func emptyPlaceholder(_ placeholder: El<State>) -> Self {
        var c = self
        c.emptyPlaceholderEl = placeholder
        return c
    }

    /// Appends one item to the group.
    public func item(_ item: SortableItem<State>) -> Self {
        var c = self
        c.itemsList.append(item)
        return c
    }

    /// Appends a sequence of items to the group.
    public func items<Items: Sequence>(_ items: Items) -> Self where Items.Element == SortableItem<State> {
        var c = self
        c.itemsList.append(contentsOf: items)
        return c
    }
}

/// A general-purpose sortable list supporting mixed item heights, pointer drag with edge
/// auto-scroll, accessible keyboard reordering with live ARIA announcements, and cross-group
/// moves (including into empty groups and onto group headers) (`rune_kit::sortable::SortableList`).
public struct SortableList<State> {
    private enum ListContent {
        case flat([SortableItem<State>])
        case grouped([SortableGroup<State>])
    }

    private var key: String
    private var labelText: String?
    private var content: ListContent
    private var gapValue: Float
    private var groupGapValue: Float
    private var scrollSpec: ScrollSpec?
    private var externalScrollKey: String?
    private var keyboardModeValue: SortableKeyboardMode
    private var snapshot: SortableState
    private var access: SortableStateAccess<State>?
    private var onMoveFn: SortableMoveHandler<State>?

    /// Creates a sortable list keyed `key`.
    public init(_ key: String) {
        self.key = key
        labelText = nil
        content = .flat([])
        gapValue = 4.0
        groupGapValue = 12.0
        scrollSpec = nil
        externalScrollKey = nil
        keyboardModeValue = .standard
        snapshot = SortableState()
        access = nil
        onMoveFn = nil
    }

    /// Accessible label for the list container.
    public func label(_ label: String) -> Self {
        var c = self
        c.labelText = label
        return c
    }

    /// Populates a flat (ungrouped) sortable list.
    public func items<Items: Sequence>(_ items: Items) -> Self where Items.Element == SortableItem<State> {
        var c = self
        switch c.content {
        case .flat(var v):
            v.append(contentsOf: items)
            c.content = .flat(v)
        case .grouped:
            c.content = .flat(Array(items))
        }
        return c
    }

    /// Appends one item to a flat (ungrouped) sortable list.
    public func item(_ item: SortableItem<State>) -> Self {
        var c = self
        switch c.content {
        case .flat(var v):
            v.append(item)
            c.content = .flat(v)
        case .grouped:
            c.content = .flat([item])
        }
        return c
    }

    /// Populates a grouped sortable list.
    public func groups<Groups: Sequence>(_ groups: Groups) -> Self where Groups.Element == SortableGroup<State> {
        var c = self
        switch c.content {
        case .grouped(var v):
            v.append(contentsOf: groups)
            c.content = .grouped(v)
        case .flat:
            c.content = .grouped(Array(groups))
        }
        return c
    }

    /// Appends one group to a grouped sortable list.
    public func group(_ group: SortableGroup<State>) -> Self {
        var c = self
        switch c.content {
        case .grouped(var v):
            v.append(group)
            c.content = .grouped(v)
        case .flat:
            c.content = .grouped([group])
        }
        return c
    }

    /// Vertical gap between items in points (default `4.0`).
    public func gap(_ points: Float) -> Self {
        var c = self
        c.gapValue = max(points, 0.0)
        return c
    }

    /// Vertical gap between groups in points (default `12.0`).
    public func groupGap(_ points: Float) -> Self {
        var c = self
        c.groupGapValue = max(points, 0.0)
        return c
    }

    /// Wraps the list in a built-in vertical scroll viewport wired for edge auto-scroll.
    public func scrollable(_ on: Bool) -> Self {
        var c = self
        c.scrollSpec = on ? ScrollSpec() : nil
        return c
    }

    /// Wraps the list in a built-in vertical scroll viewport with custom `ScrollSpec`, wired for
    /// edge auto-scroll.
    public func scroll(_ spec: ScrollSpec) -> Self {
        var c = self
        c.scrollSpec = spec
        return c
    }

    /// Targets an enclosing app-owned scroll viewport keyed `viewportKey` for edge auto-scroll.
    /// Wrap that scroll viewport with `watchScrollViewport(_:listKey:)`.
    public func scrollViewportKey(_ viewportKey: String) -> Self {
        var c = self
        c.externalScrollKey = viewportKey
        return c
    }

    /// Configures keyboard reorder mode (default `SortableKeyboardMode.standard`).
    public func keyboardMode(_ mode: SortableKeyboardMode) -> Self {
        var c = self
        c.keyboardModeValue = mode
        return c
    }

    /// Binds the app's `SortableState` at `keyPath`, passing the current value for rendering.
    public func state(_ state: SortableState, _ keyPath: WritableKeyPath<State, SortableState>) -> Self {
        self.state(state) { s, mutate in mutate(&s[keyPath: keyPath]) }
    }

    /// Closure-based `state` overload routing into nested/indexed sortable state.
    public func state(
        _ state: SortableState,
        update: @escaping (inout State, (inout SortableState) -> Void) -> Void
    ) -> Self {
        var c = self
        c.snapshot = state
        c.access = update
        return c
    }

    /// Called when a pointer drop or keyboard reorder commits a non-no-op move.
    public func onMove(_ f: @escaping (inout State, SortableMove) -> Void) -> Self {
        var c = self
        c.onMoveFn = { s, mv, _ in f(&s, mv) }
        return c
    }

    /// Like `onMove(_:)`, passing `Tx` so the caller can control motion or side effects.
    public func onMoveTx(_ f: @escaping (inout State, SortableMove, inout Tx) -> Void) -> Self {
        var c = self
        c.onMoveFn = f
        return c
    }

    /// Builds the sortable list element.
    public func build(_ k: Kit) -> El<State> {
        let measure = SortableMeasure.forList(key)
        let activeScrollKey: String? = scrollSpec != nil ? RuneKit.scrollViewportKey(key) : externalScrollKey

        var measuredGroups: [SortableMeasuredGroup] = []
        let staticLayout = Self.buildStaticLayout(content)
        var bodyChildren: [El<State>] = []

        switch content {
        case .flat(let items):
            let bodyRect = Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0))
            let (groupEl, measuredItems) = buildItemsColumn(
                groupId: nil,
                items: items,
                bodyRect: bodyRect,
                measure: measure,
                scrollKey: activeScrollKey,
                staticLayout: staticLayout,
                k: k
            )
            measuredGroups.append(
                SortableMeasuredGroup(
                    id: nil,
                    label: "",
                    collapsed: false,
                    headerRect: nil,
                    bodyRect: bodyRect,
                    items: measuredItems
                )
            )
            bodyChildren.append(groupEl)
        case .grouped(let groups):
            for group in groups {
                let (groupEl, mg) = buildGroup(
                    group,
                    measure: measure,
                    activeScrollKey: activeScrollKey,
                    staticLayout: staticLayout,
                    k: k
                )
                measuredGroups.append(mg)
                bodyChildren.append(groupEl)
            }
        }

        measure.syncGroups(measuredGroups)

        var list: El<State> = col()
            .key(key)
            .role(.list)
            .wFull()
            .gap(groupGapValue)
            .children(bodyChildren)
        if let labelText {
            list = list.label(labelText)
        }

        if let spec = scrollSpec {
            let sk = RuneKit.scrollViewportKey(key)
            let viewport: El<State> = col().key(sk).wFull().hFull().scroll(spec).child(list)
            return sortableWatchScrollInner(viewport, measure)
        }
        return list
    }

    private func buildGroup(
        _ group: SortableGroup<State>,
        measure: SortableMeasure,
        activeScrollKey: String?,
        staticLayout: SortableLayout,
        k: Kit
    ) -> (El<State>, SortableMeasuredGroup) {
        let gid = group.id
        let glabel = group.label
        let collapsed = group.isCollapsed
        let headerRect = Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0))
        let bodyRect = Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0))

        let targetOnHeader = snapshot.target.map { $0.onHeader && $0.group == gid } ?? false

        let headerContent: El<State> = group.headerEl ?? el()
            .wFull()
            .px(8.0)
            .py(4.0)
            .child(text(glabel).font(k.ty.smallMedium).color(k.c.textMuted))
        var headerEl: El<State> = el()
            .key(groupHeaderKey(key, gid))
            .wFull()
            .rounded(k.radius.sm)
            .drawnRectInto(headerRect)
            .child(headerContent)
        if targetOnHeader {
            headerEl = headerEl.bg(k.c.bgAccent.alpha(0.14)).border(1.5, k.c.borderFocus)
        }

        let itemsEl: El<State>?
        let measuredItems: [SortableMeasuredItem]
        if collapsed {
            itemsEl = nil
            measuredItems = group.itemsList.map {
                SortableMeasuredItem(id: $0.id, label: $0.label, rect: Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0)))
            }
        } else if group.itemsList.isEmpty {
            let targeted = snapshot.target.map { !$0.onHeader && $0.group == gid } ?? false
            let placeholder: El<State> = group.emptyPlaceholderEl ?? el()
                .wFull()
                .minH(36.0)
                .px(10.0)
                .py(8.0)
                .rounded(k.radius.sm)
                .border(1.0, k.c.borderMuted)
                .child(text("Drop items here").font(k.ty.small).color(k.c.textMuted))
            var emptyWrap: El<State> = el()
                .key("\(key)-empty-\(gid)")
                .wFull()
                .rounded(k.radius.sm)
                .drawnRectInto(bodyRect)
                .child(placeholder)
            if targeted {
                emptyWrap = emptyWrap.bg(k.c.bgAccent.alpha(0.12)).border(1.5, k.c.borderFocus)
            }
            itemsEl = emptyWrap
            measuredItems = []
        } else {
            let (itemsCol, mItems) = buildItemsColumn(
                groupId: gid,
                items: group.itemsList,
                bodyRect: bodyRect,
                measure: measure,
                scrollKey: activeScrollKey,
                staticLayout: staticLayout,
                k: k
            )
            itemsEl = itemsCol
            measuredItems = mItems
        }

        let mg = SortableMeasuredGroup(
            id: gid,
            label: glabel,
            collapsed: collapsed,
            headerRect: headerRect,
            bodyRect: bodyRect,
            items: measuredItems
        )

        var groupCol: El<State> = col()
            .key(groupKey(key, gid))
            .role(.group)
            .label(glabel)
            .wFull()
            .gap(gapValue)
            .child(headerEl)
        if let itemsEl {
            groupCol = groupCol.child(itemsEl)
        }
        return (groupCol, mg)
    }

    private func buildItemsColumn(
        groupId: String?,
        items: [SortableItem<State>],
        bodyRect: Live<SIMD4<Float>>,
        measure: SortableMeasure,
        scrollKey: String?,
        staticLayout: SortableLayout,
        k: Kit
    ) -> (El<State>, [SortableMeasuredItem]) {
        let count = items.count
        var measuredItems: [SortableMeasuredItem] = []
        measuredItems.reserveCapacity(count)
        var children: [El<State>] = []
        children.reserveCapacity(count)

        let activeTarget = snapshot.target.flatMap { t in
            (!t.onHeader && t.group == groupId && !isTargetNoop(t)) ? t : nil
        }
        let held = snapshot.isHeld
        let liftedKbdId = snapshot.keyboardLiftedId
        let pointerDragId: String?
        if case .pointerDragging(let itemId, _, _, _, _, _, _, _) = snapshot.phase {
            pointerDragId = itemId
        } else {
            pointerDragId = nil
        }

        for (index, item) in items.enumerated() {
            let rect = Live<SIMD4<Float>>(SIMD4<Float>(repeating: 0))
            measuredItems.append(SortableMeasuredItem(id: item.id, label: item.label, rect: rect))

            let isPointerDragged = pointerDragId == item.id
            let isKbdLifted = liftedKbdId == item.id

            var inner: El<State> = el().wFull().rounded(k.radius.sm).child(item.content)
            if isPointerDragged {
                inner = inner.opacity(0.45)
            } else if isKbdLifted {
                inner = inner.bg(k.c.bgAccent.alpha(0.10)).border(1.5, k.c.borderFocus)
            }

            var slot: El<State> = el()
                .key(itemKey(key, item.id))
                .role(.listItem)
                .label(item.label)
                .positionInSet(index + 1, size: count)
                .wFull()
                .drawnRectInto(rect)
                .child(inner)

            // Overlay drop indicator with zero layout shift so measured midpoints never oscillate.
            if let t = activeTarget {
                let halfGap = gapValue * 0.5
                if t.gap == index {
                    let bar = Self.dropIndicatorBar(k).pin(top: -1.0 - halfGap, right: 0.0, left: 0.0)
                    slot = slot.child(bar)
                } else if t.gap == count && index + 1 == count {
                    let bar = Self.dropIndicatorBar(k).pin(right: 0.0, bottom: -1.0 - halfGap, left: 0.0)
                    slot = slot.child(bar)
                }
            }

            if let access {
                slot = sortableWireItemHandlers(
                    slot,
                    SortableItemBindCtx(
                        listKey: key,
                        groupId: groupId,
                        index: index,
                        itemId: item.id,
                        itemLabel: item.label,
                        held: held,
                        isKbdLifted: isKbdLifted,
                        keyboardMode: keyboardModeValue,
                        access: access,
                        onMove: onMoveFn,
                        measure: measure,
                        scrollKey: scrollKey,
                        staticLayout: staticLayout
                    )
                )
            }

            children.append(slot)
        }

        let bodyKey = groupId.map { "\(key)-body-\($0)" } ?? "\(key)-body"
        let body: El<State> = col()
            .key(bodyKey)
            .wFull()
            .gap(gapValue)
            .drawnRectInto(bodyRect)
            .children(children)
        return (body, measuredItems)
    }

    private func isTargetNoop(_ target: SortableTarget) -> Bool {
        switch snapshot.phase {
        case .pointerDragging(_, _, let fromGroup, let fromIndex, _, _, _, _),
             .keyboardLifted(_, _, let fromGroup, let fromIndex, _):
            return target.group == fromGroup && target.index == fromIndex
        case .idle, .pressed:
            return true
        }
    }

    private static func dropIndicatorBar(_ k: Kit) -> El<State> {
        el().h(2.0).rounded(1.0).bg(k.c.borderFocus)
    }

    private static func buildStaticLayout(_ content: ListContent) -> SortableLayout {
        let groups: [SortableGroupLayout]
        switch content {
        case .flat(let items):
            groups = [
                SortableGroupLayout(
                    id: nil,
                    label: "",
                    headerRect: nil,
                    bodyRect: nil,
                    collapsed: false,
                    items: items.map { SortableItemLayout(id: $0.id, label: $0.label, rect: SIMD4<Float>(repeating: 0)) }
                )
            ]
        case .grouped(let gs):
            groups = gs.map { g in
                SortableGroupLayout(
                    id: g.id,
                    label: g.label,
                    headerRect: nil,
                    bodyRect: nil,
                    collapsed: g.isCollapsed,
                    items: g.itemsList.map { SortableItemLayout(id: $0.id, label: $0.label, rect: SIMD4<Float>(repeating: 0)) }
                )
            }
        }
        return SortableLayout(groups: groups, viewportRect: nil, scrollOffset: 0.0, maxScroll: 0.0)
    }
}
