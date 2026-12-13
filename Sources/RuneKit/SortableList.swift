#if !RuneKitCoreOnly || RuneKitSortable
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
    var handleContent: ((SortableHandle<State>) -> El<State>)?
    var ghostContent: (() -> El<State>)?
    var descriptionText: String?
    var isSelected = false
    var isDraggable = true
    var dropOnto: Bool?
    var treeLevel: Int?
    var isExpanded: Bool?
    var position: (Int, Int)?
    var press: TxHandler?
    var doublePress: TxHandler?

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
    var descriptionText: String?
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
    private var virtualSpec: SortableVirtualSpec<State>?
    private var virtualOptions = SortableVirtualOptions<State>()
    private var gapValue: Float
    private var groupGapValue: Float
    private var scrollSpec: ScrollSpec?
    private var externalScrollKey: String?
    private var keyboardModeValue: SortableKeyboardMode
    private var snapshot: SortableState
    private var access: SortableStateAccess<State>?
    private var onMoveFn: SortableMoveHandler<State>?
    private var treeMode = false
    private var presentation = SortableDragPresentation.lift
    private var lockGhostX: Bool?
    private var clampGhost: Bool?
    private var inlinePreview = true
    private var allowOnto = false
    private var motionSpring: Spring?
    private var disableScrollAnchor = false
    private var automaticScroll = true
    private var onLayout: LayoutHandler?
    private var onViewportLayout: LayoutHandler?
    private var decorate: ((El<State>) -> El<State>)?
    private var onMoveMultiFn: ((inout State, SortableMultiMove, inout Tx) -> Void)?
    private var onDropOntoFn: ((inout State, SortableDropOnto, inout Tx) -> Void)?
    private var canDropOntoFn: ((State, [String], String) -> Bool)?
    private var onDragStartFn: ((inout State, inout Tx) -> Void)?
    private var labelProvider: SortableLabels?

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
        c.virtualSpec = nil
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
        c.virtualSpec = nil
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
        c.virtualSpec = nil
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
        c.virtualSpec = nil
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
        c.automaticScroll = false
        c.scrollSpec = on ? ScrollSpec() : nil
        return c
    }

    /// Wraps the list in a built-in vertical scroll viewport with custom `ScrollSpec`, wired for
    /// edge auto-scroll.
    public func scroll(_ spec: ScrollSpec) -> Self {
        var c = self
        c.automaticScroll = false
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

    private func with(_ change: (inout Self) -> Void) -> Self {
        var copy = self
        change(&copy)
        return copy
    }

    /// Build rows lazily in a vertical viewport. IDs must be unique and
    /// remain stable across moves. The row builder is only called on demand.
    public func virtualRows(
        count: Int, estimatedRowHeight: Float,
        id: @escaping (State, Int) -> String, build: @escaping (State, Int) -> SortableItem<State>
    ) -> Self {
        with {
            $0.content = .flat([])
            let estimate = estimatedRowHeight.isFinite ? max(1, estimatedRowHeight) : 32
            $0.virtualSpec = .init(count: max(0, count), estimate: estimate, id: id, build: build)
        }
    }

    public func virtualRows(
        _ count: Int, _ estimatedRowHeight: Float,
        id: @escaping (State, Int) -> String, build: @escaping (State, Int) -> SortableItem<State>
    ) -> Self {
        virtualRows(count: count, estimatedRowHeight: estimatedRowHeight, id: id, build: build)
    }

    public func virtualRowHeights(_ height: @escaping (State, Int) -> Float?) -> Self {
        with { $0.virtualOptions.height = height }
    }

    public func virtualOverscan(_ overscan: Float, _ edge: Float = 0) -> Self {
        guard overscan.isFinite && edge.isFinite else { return self }
        return with { $0.virtualOptions.overscan = (overscan, edge) }
    }

    public func virtualRowsVersion<H: Hashable>(_ version: H) -> Self {
        with { $0.virtualOptions.version = AnyHashable(version) }
    }

    /// Include selected rows even when they are offscreen and lack a mounted item.
    public func virtualSelected(_ selected: @escaping (State, Int) -> Bool) -> Self {
        with { $0.virtualOptions.selected = selected }
    }

    /// Offscreen counterpart of the row's draggable flag.
    public func virtualDraggable(_ draggable: @escaping (State, Int) -> Bool) -> Self {
        with { $0.virtualOptions.draggable = draggable }
    }

    public func revealSelected(_ enabled: Bool = true) -> Self {
        with { $0.virtualOptions.reveal = enabled }
    }

    /// Pass the model item ID here, without the list key prefix. Explicit nil
    /// clears the reveal target instead of scanning for a selected row.
    public func virtualSelectedRow(_ itemId: String?) -> Self {
        with { $0.virtualOptions.selectedRow = .some(itemId) }
    }

    public func onVisibleRows(_ handler: @escaping (inout State, Range<Int>) -> Bool) -> Self {
        with { $0.virtualOptions.visible = handler }
    }

    public func decorateVirtualBody(_ decorator: @escaping (El<State>) -> El<State>) -> Self {
        with { $0.virtualOptions.decorate = decorator }
    }

    /// Use tree and treeitem semantics while keeping drag positions in the flat displayed order.
    public func tree(_ enabled: Bool = true) -> Self { with { $0.treeMode = enabled } }
    public func noScrollAnchor() -> Self { with { $0.disableScrollAnchor = true } }
    public func dragPresentation(_ style: SortableDragPresentation) -> Self { with { $0.presentation = style } }
    public func allowDropOnto(_ allow: Bool = true) -> Self { with { $0.allowOnto = allow } }
    public func motion(_ spring: Spring) -> Self { with { $0.motionSpring = spring } }
    public func labels(_ names: @escaping (SortableLabel) -> String?) -> Self { with { $0.labelProvider = names } }

    public func onLayoutTx(_ handler: @escaping (inout State, [Float], inout Tx) -> Void) -> Self {
        with { $0.onLayout = LayoutHandler(handler) }
    }

    public func onViewportLayoutTx(_ handler: @escaping (inout State, [Float], inout Tx) -> Void) -> Self {
        with { $0.onViewportLayout = LayoutHandler(handler) }
    }

    public func decorateScrollViewport(_ decorator: @escaping (El<State>) -> El<State>) -> Self {
        with { $0.decorate = decorator }
    }

    /// When installed, this callback receives both single- and multiple-row moves.
    public func onMoveMulti(_ handler: @escaping (inout State, SortableMultiMove) -> Void) -> Self {
        onMoveMultiTx { state, move, _ in handler(&state, move) }
    }

    public func onMoveMultiTx(_ handler: @escaping (inout State, SortableMultiMove, inout Tx) -> Void) -> Self {
        with { $0.onMoveMultiFn = handler }
    }

    public func onDropOnto(_ handler: @escaping (inout State, SortableDropOnto) -> Void) -> Self {
        onDropOntoTx { state, target, _ in handler(&state, target) }
    }

    public func onDropOntoTx(_ handler: @escaping (inout State, SortableDropOnto, inout Tx) -> Void) -> Self {
        with { $0.onDropOntoFn = handler }
    }

    /// Re-evaluated at release, even when the pointer has stayed still.
    public func canDropOnto(_ predicate: @escaping (State, [String], String) -> Bool) -> Self {
        with { $0.canDropOntoFn = predicate }
    }

    public func onDragStart(_ handler: @escaping (inout State) -> Void) -> Self {
        onDragStartTx { state, _ in handler(&state) }
    }

    public func onDragStartTx(_ handler: @escaping (inout State, inout Tx) -> Void) -> Self {
        with { $0.onDragStartFn = handler }
    }

    private struct BuildContext {
        let style: SortableItemStyle
        let handlers: SortableDragHandlers<State>?
        let layout: SortableLayout
        let selected: [String]?
    }

    private func selectedIds() -> [String]? {
        var ids: [String] = []
        var seen: Set<String> = []
        func collect(_ items: [SortableItem<State>]) {
            for item in items where item.isSelected && item.isDraggable && seen.insert(item.id).inserted {
                ids.append(item.id)
            }
        }
        switch content {
        case .flat(let items): collect(items)
        case .grouped(let groups):
            for group in groups { collect(group.itemsList) }
        }
        return ids.count > 1 ? ids : nil
    }

    /// Keep the preview aligned with the source item's leading x position.
    public func ghostLockX(_ enabled: Bool = true) -> Self { with { $0.lockGhostX = enabled } }

    /// Keep the entire ghost inside the scroll viewport, or list if unscrolled.
    public func ghostClampToViewport(_ enabled: Bool = true) -> Self { with { $0.clampGhost = enabled } }

    /// Disable inline previews to build one later in an overlay using buildGhost.
    public func inlineGhost(_ enabled: Bool = true) -> Self { with { $0.inlinePreview = enabled } }

    /// Build the list, its optional scroll host and its live drag preview.
    public func build(_ k: Kit) -> El<State> {
        buildInner(k, inline: inlinePreview, cacheDetached: !inlinePreview).list
    }

    /// Return the optional overlay separately so it can escape ancestor clips.
    public func buildWithGhost(_ k: Kit) -> (list: El<State>, ghost: El<State>?) {
        buildInner(k, inline: false, cacheDetached: false)
    }

    public func buildLayered(_ k: Kit, layer: inout [El<State>]) -> El<State> {
        let result = buildWithGhost(k)
        if let ghost = result.ghost { layer.append(ghost) }
        return result.list
    }

    /// Resolve an active drag preview independently of the list. Use
    /// watchGhostHost on a non-window-sized overlay to supply its origin.
    public func buildGhost(_ k: Kit) -> El<State>? {
        let style = SortableItemStyle(listKey: key, gap: gapValue, presentation: presentation,
                                      listSpring: motionSpring ?? k.motion.control, snapshot: snapshot, kit: k)
        guard let id = style.pointerId else { return nil }
        let measure = SortableMeasure.forList(key)
        measure.configureHost(inline: false, localScroll: false, externalScroll: false)
        measure.configureGhost(lockX: lockGhostX, clamp: clampGhost, preserveDefaults: true)
        var resolved: SortablePendingGhost<State>?
        if case .ghost(let alpha, _) = presentation {
            let item: SortableItem<State>?
            switch content {
            case .flat(let items): item = items.first { $0.id == id }
            case .grouped(let groups):
                item = groups.lazy.flatMap { $0.itemsList }.first { $0.id == id }
            }
            if let item {
                resolved = .init(id: id, payload: item.ghostPayload(item.resolved(.init())), opacity: alpha)
            }
        }
        if resolved == nil { resolved = measure.pending(id) }
        if resolved == nil, case .ghost(let alpha, _) = presentation,
           let preview = SortableVirtualMeasure<State>.current(key).preview, preview.id == id {
            resolved = .init(id: id, payload: preview.payload, opacity: alpha)
        }
        guard let resolved else { return nil }
        return style.ghost(resolved.payload.content, opacity: resolved.opacity, measure: measure,
                           isCustom: resolved.payload.isCustom)
    }

    private func buildInner(
        _ k: Kit, inline: Bool, cacheDetached: Bool
    ) -> (list: El<State>, ghost: El<State>?) {
        let measure = SortableMeasure.forList(key)
        let automatic = automaticScroll && virtualSpec != nil && externalScrollKey == nil
        let scroll = scrollSpec ?? (automatic ? ScrollSpec() : nil)
        let scrollKey = scroll != nil ? RuneKit.scrollViewportKey(key) : externalScrollKey
        measure.configureHost(inline: inline, localScroll: scroll != nil, externalScroll: externalScrollKey != nil)
        measure.configureGhost(lockX: lockGhostX, clamp: clampGhost)
        let spring = motionSpring ?? k.motion.control
        let style = SortableItemStyle(listKey: key, gap: gapValue, presentation: presentation,
                                      listSpring: spring, snapshot: snapshot, kit: k)
        let handlers = access.map { access in
            SortableDragHandlers(
                listKey: key, access: access, measure: measure, scrollKey: scrollKey,
                presentation: presentation, keyboardMode: keyboardModeValue,
                onMove: onMoveFn, onMoveMulti: onMoveMultiFn, onDropOnto: onDropOntoFn,
                canDropOnto: canDropOntoFn, onDragStart: onDragStartFn, labels: labelProvider
            )
        }
        var list: El<State> = col().key(key).role(treeMode ? .tree : .list)
            .wFull().gap(groupGapValue).motion(spring)
        if let labelText { list = list.label(labelText) }
        let dragging = style.pointerId != nil && handlers != nil
        measure.setPointerDragging(dragging)
        if let virtualSpec {
            let built = virtualSpec.buildList(
                list, style: style, measure: measure, core: handlers, options: virtualOptions,
                tree: treeMode, defaultOnto: allowOnto || canDropOntoFn != nil,
                disableScrollAnchor: disableScrollAnchor, onLayout: onLayout
            )
            measure.setPending(cacheDetached ? built.pending : nil)
            return wrap(built.list, scroll: scroll, ghost: built.ghost, inline: inline, measure: measure)
        }
        if let onLayout { list = list.chainOnLayoutHandler(onLayout) }
        let context = BuildContext(style: style, handlers: handlers,
                                   layout: Self.buildStaticLayout(content), selected: selectedIds())
        var measuredGroups: [SortableMeasuredGroup] = []
        var ghostContent: SortableGhostPayload<State>?
        switch content {
        case .flat(let items):
            let bodyRect = Live<SIMD4<Float>>(.zero)
            let (body, rows) = buildItemsColumn(groupId: nil, items: items, bodyRect: bodyRect,
                                                 context: context, ghostContent: &ghostContent)
            measuredGroups.append(.init(id: nil, label: "", collapsed: false, headerRect: nil,
                                        bodyRect: bodyRect, items: rows))
            list = list.child(body)
        case .grouped(let groups):
            for group in groups {
                let (body, geometry) = buildGroup(group, context: context, ghostContent: &ghostContent)
                measuredGroups.append(geometry)
                list = list.child(body)
            }
        }
        measure.syncGroups(measuredGroups)
        var ghost: El<State>?
        var pending: SortablePendingGhost<State>?
        if case .ghost(let opacity, _) = presentation, let ghostContent, let id = style.pointerId {
            ghost = style.ghost(ghostContent.content, opacity: opacity, measure: measure,
                                isCustom: ghostContent.isCustom)
            if cacheDetached { pending = .init(id: id, payload: ghostContent, opacity: opacity) }
        }
        measure.setPending(pending)
        if dragging, let handlers {
            list = list.chainOnDrawnLayoutTx { model, rect, tx in
                measure.refreshClampedGhost()
                guard measure.takeScrollResync(rect) else { tx.liveOnly(); return }
                handlers.resyncOnScroll(&model, tx: &tx, source: measure.dragSnapshot())
            }
        }
        return wrap(list, scroll: scroll, ghost: ghost, inline: inline, measure: measure)
    }

    private func wrap(
        _ list: El<State>, scroll: ScrollSpec?, ghost: El<State>?, inline: Bool, measure: SortableMeasure
    ) -> (list: El<State>, ghost: El<State>?) {
        let list = list.drawnRectInto(measure.listRect)
        var host: El<State>
        if let scroll {
            var viewport: El<State> = col().key(RuneKit.scrollViewportKey(key))
                .wFull().hFull().minH(0).scroll(scroll).child(list)
            if disableScrollAnchor { viewport = viewport.noScrollAnchor() }
            if let onViewportLayout { viewport = viewport.chainOnLayoutHandler(onViewportLayout) }
            if let decorate { viewport = decorate(viewport) }
            host = el().key("\(key)-host").wFull().hFull().minH(0)
                .child(sortableWatchScrollInner(viewport, measure))
        } else {
            host = list
        }
        if inline {
            if scroll != nil { host = host.drawnRectInto(measure.hostRect) }
            if let ghost { host = host.child(ghost) }
        }
        return (host, inline ? nil : ghost)
    }

    private func buildGroup(
        _ group: SortableGroup<State>,
        context: BuildContext,
        ghostContent: inout SortableGhostPayload<State>?
    ) -> (El<State>, SortableMeasuredGroup) {
        let k = context.style.kit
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
                .child(text(SortableLabel.dropItemsHere.resolve(labelProvider)).font(k.ty.small).color(k.c.textMuted))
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
                context: context,
                ghostContent: &ghostContent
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
        if let description = group.descriptionText { groupCol = groupCol.description(description) }
        if let itemsEl {
            groupCol = groupCol.child(itemsEl)
        }
        return (groupCol, mg)
    }

    private func buildItemsColumn(
        groupId: String?,
        items: [SortableItem<State>],
        bodyRect: Live<SIMD4<Float>>,
        context: BuildContext,
        ghostContent: inout SortableGhostPayload<State>?
    ) -> (El<State>, [SortableMeasuredItem]) {
        let style = context.style
        let count = items.count
        var measuredItems: [SortableMeasuredItem] = []
        measuredItems.reserveCapacity(count)
        var children: [El<State>] = []
        children.reserveCapacity(count)
        let defaultOnto = allowOnto || canDropOntoFn != nil
        let keyboard = context.handlers != nil && keyboardModeValue != .disabled
        for (index, item) in items.enumerated() {
            let rect = Live<SIMD4<Float>>(.zero)
            let accepts = item.dropOnto ?? defaultOnto
            measuredItems.append(.init(id: item.id, label: item.label, rect: rect, allowDropOnto: accepts))
            let handle: SortableHandle<State>
            if item.hasHandle, let handlers = context.handlers {
                let id = item.id, label = item.label, draggable = item.isDraggable
                let selected = item.isSelected ? context.selected : nil
                let layout = context.layout
                handle = SortableHandle { base in
                    let (target, key) = style.handleTarget(base, id: id, label: label,
                                                            focusRing: keyboard && draggable)
                    return sortableWireItemHandlers(
                        target, context: handlers, group: groupId, index: index, id: id, label: label,
                        selected: selected, draggable: draggable, held: false,
                        keyboardLifted: style.snapshot.keyboardLiftedId == id, layout: layout, focusKey: key
                    )
                }
            } else { handle = SortableHandle() }
            var item = item
            item.content = item.resolved(handle)
            if style.pointerId == item.id, case .ghost = presentation {
                ghostContent = item.ghostPayload(item.content)
            }
            let inner = style.inner(item, group: groupId, index: index, acceptsDrop: accepts, hideInlineLift: false)
            var slot = item.slot(el().key(itemKey(key, item.id)), tree: treeMode, index: index,
                                 count: count, keyboardFocusable: keyboard && !item.hasHandle, kit: style.kit)
                .wFull().drawnRectInto(rect).child(inner)
            slot = style.withIndicator(slot, group: groupId, index: index, count: count)
            if item.hasHandle, let handlers = context.handlers, snapshot.isHeld {
                slot = slot.onPointerMoveLocal { (model: inout State, p: PointerPress, tx: inout Tx) in
                    _ = handlers.guardRelease(&model, p, &tx)
                }
            } else if !item.hasHandle, let handlers = context.handlers {
                slot = sortableWireItemHandlers(
                    slot, context: handlers, group: groupId, index: index, id: item.id, label: item.label,
                    selected: item.isSelected ? context.selected : nil, draggable: item.isDraggable,
                    held: snapshot.isHeld, keyboardLifted: snapshot.keyboardLiftedId == item.id,
                    layout: context.layout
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
#endif
