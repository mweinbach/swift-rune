import Foundation
import Rune

// MARK: - Legacy PopupListItem / PopupListState / Kit.popupList (kept for compatibility)

/// One row item in a `PopupList` (`rune_kit::popup_list::PopupItem`).
public struct PopupListItem: Sendable, Equatable, Hashable {
    public var id: String
    public var label: String
    public var description: String?
    public var shortcut: String?
    public var disabled: Bool

    public init(
        id: String,
        label: String,
        description: String? = nil,
        shortcut: String? = nil,
        disabled: Bool = false
    ) {
        self.id = id
        self.label = label
        self.description = (description?.isEmpty == true) ? nil : description
        self.shortcut = (shortcut?.isEmpty == true) ? nil : shortcut
        self.disabled = disabled
    }
}

/// Keyboard-navigable filterable popup list state (`rune_kit::popup_list`).
public struct PopupListState: Sendable, Equatable {
    public var query: String = ""
    public var activeIndex: Int? = 0
    public var open: Bool = false

    public init(open: Bool = false, query: String = "", activeIndex: Int? = 0) {
        self.open = open
        self.query = query
        self.activeIndex = activeIndex
    }

    public func filtered(_ items: [PopupListItem]) -> [PopupListItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.label.lowercased().contains(q) ||
            (item.description?.lowercased().contains(q) ?? false) ||
            item.id.lowercased().contains(q)
        }
    }

    public mutating func moveNext(in items: [PopupListItem]) {
        let list = filtered(items)
        guard !list.isEmpty else { activeIndex = nil; return }
        let start = activeIndex ?? -1
        for step in 1...list.count {
            let idx = (start + step + list.count) % list.count
            if !list[idx].disabled {
                activeIndex = idx
                return
            }
        }
    }

    public mutating func movePrevious(in items: [PopupListItem]) {
        let list = filtered(items)
        guard !list.isEmpty else { activeIndex = nil; return }
        let start = activeIndex ?? 0
        for step in 1...list.count {
            let idx = (start - step + list.count) % list.count
            if !list[idx].disabled {
                activeIndex = idx
                return
            }
        }
    }

    public func activeItem(in items: [PopupListItem]) -> PopupListItem? {
        let list = filtered(items)
        guard let idx = activeIndex, idx >= 0, idx < list.count, !list[idx].disabled else {
            return list.first(where: { !$0.disabled })
        }
        return list[idx]
    }
}

extension Kit {
    /// Keyboard-navigable filterable popup listbox (`Kit::popup_list`).
    public func popupList<State>(
        key: String = "popup-list",
        items: [PopupListItem],
        activeIndex: Int? = nil,
        emptyText: String = "No results",
        width: Float = 260,
        maxHeight: Float = 240,
        onSelect: @escaping (inout State, PopupListItem) -> Void
    ) -> El<State> {
        var listCol: El<State> = col()
            .key("\(key)-items")
            .wFull()
            .p(4)
            .gap(2)

        if items.isEmpty {
            listCol = listCol.child(
                row()
                    .wFull()
                    .px(10)
                    .py(8)
                    .child(Rune.text(emptyText).font(ty.textSmall).color(c.textMuted))
            )
        } else {
            for (idx, item) in items.enumerated() {
                let isActive = activeIndex == idx
                var rowEl: El<State> = row()
                    .key("\(key)-item-\(item.id)")
                    .wFull()
                    .px(8)
                    .py(6)
                    .gap(8)
                    .itemsCenter()
                    .justifyBetween()
                    .rounded(radius.sm)
                    .bg(isActive ? c.surfaceHover : .transparent)
                    .opacity(item.disabled ? 0.45 : 1.0)

                var leftCol: El<State> = col().grow(1).minW(0).gap(1)
                    .child(Rune.text(item.label).font(ty.uiCompact).color(isActive ? c.textStrong : c.textBase))
                if let desc = item.description {
                    leftCol = leftCol.child(Rune.text(desc).font(ty.small).color(c.textMuted))
                }
                rowEl = rowEl.child(leftCol)

                if let shortcut = item.shortcut {
                    rowEl = rowEl.child(Rune.text(shortcut).font(ty.small).color(c.textFaint))
                }

                if !item.disabled {
                    rowEl = rowEl.onClick { s in
                        onSelect(&s, item)
                    }
                }
                listCol = listCol.child(rowEl)
            }
        }

        return col()
            .key(key)
            .w(width)
            .maxH(maxHeight)
            .rounded(radius.md)
            .bg(c.surfaceRaised)
            .border(1.0, c.borderBase)
            .clip(true)
            .child(listCol)
    }
}

// MARK: - Parity PopupItem & PopupList (`rune_kit::popup_list`)

/// One row in a `PopupList` (`rune_kit::popup_list::PopupItem`).
public struct PopupItem<State> {
    public let id: String
    public let label: String
    public var labelEl: El<State>?
    public var descriptionText: String?
    public var leadingEl: El<State>?
    public var trailingEl: El<State>?
    public var isDisabled: Bool = false
    public var isSelected: Bool = false

    public init(_ id: String, _ label: String) {
        self.id = id
        self.label = label
    }

    public init(_ item: ComboboxItem) {
        self.id = item.id
        self.label = item.label
        self.descriptionText = item.detail.isEmpty ? nil : item.detail
        self.isDisabled = item.disabled
    }

    public init(_ item: PopupListItem) {
        self.id = item.id
        self.label = item.label
        self.descriptionText = item.description
        self.isDisabled = item.disabled
    }

    /// Custom element drawn in place of the plain label text (such as highlighted match spans).
    /// The plain `label` passed to `init` remains the option's accessible name, and the custom
    /// element is hidden from the accessibility tree so it is not read twice (`PopupItem::label_with`, `#1964`).
    public func labelWith(_ el: El<State>) -> PopupItem<State> {
        var copy = self
        copy.labelEl = el
        return copy
    }

    public func description(_ text: String) -> PopupItem<State> {
        var copy = self
        copy.descriptionText = text.isEmpty ? nil : text
        return copy
    }

    public func leading(_ el: El<State>) -> PopupItem<State> {
        var copy = self
        copy.leadingEl = el
        return copy
    }

    public func trailing(_ el: El<State>) -> PopupItem<State> {
        var copy = self
        copy.trailingEl = el
        return copy
    }

    public func selected(_ on: Bool = true) -> PopupItem<State> {
        var copy = self
        copy.isSelected = on
        return copy
    }

    public func disabled(_ on: Bool = true) -> PopupItem<State> {
        var copy = self
        copy.isDisabled = on
        return copy
    }
}

/// Lazy row provider so `PopupList` and `Combobox` only materialize `PopupItem` elements for
/// rows inside the mounted window (`popup_list.rs::PopupRows`, `r472`).
internal struct LazyPopupRows<State> {
    let count: Int
    let idAt: (Int) -> String
    let disabledAt: (Int) -> Bool
    let itemAt: (Int) -> PopupItem<State>
    var indexKeyed = false
}

/// Only an actual pointer move admits a row-enter callback. Scrolling and
/// filtering can change the item under a stationary pointer on their own.
private final class PopupListHover {
    private var moved = false
    private var last: Vec2?

    func record(_ point: PointerEvent) {
        let position = Vec2(point.windowX, point.windowY)
        if position != last { moved = true }
        last = position
    }

    func scrolled() { moved = false }
    func clear() { moved = false; last = nil }

    func take() -> Bool {
        defer { moved = false }
        return moved
    }
}

/// Anchored, virtualised popup listbox driven by an outside field or `Combobox`
/// (`rune_kit::popup_list::PopupList`).
public struct PopupList<State> {
    public static var rowHeight: Float { 28.0 }

    private let key: String
    private var anchorKey: String
    private var isOpen: Bool = true
    private var placementValue: Placement = .topStart
    private var gutterValue: Float = 4.0
    private var widthValue: Float = 260.0
    private var maxHeightValue: Float = 240.0
    private var paddingValue: Float = 4.0
    private var rowRadiusOverride: Float? = nil
    private var itemList: [PopupItem<State>] = []
    private var lazyRowsSource: LazyPopupRows<State>? = nil
    private var shouldAnimateFiltering: Bool = false
    private var activeIdx: Int?
    private var trackedScrollYValue: Float = 0.0
    private var preferTrackedScroll: Bool = false
    private var emptyText: String = "No results"
    private var a11yLabel: String?
    private var backdropBlurSigma: Float?
    private var surfaceFillColor: Color?
    private var modalWheelOutsideEnabled: Bool = false
    private var allowsMultiple = false
    private var onActiveHandler: ((inout State, Int, inout Tx) -> Void)?
    private var onHoverHandler: ((inout State, Int?, inout Tx) -> Void)?
    private var onOutsideHandler: ((inout State, PointerButton, PointerEvent, inout Tx) -> Void)?
    private var boundaryKey: String?
    private var nonBlocking = false
    private var onChooseHandler: ((inout State, String, inout Tx) -> Void)?
    private var onCloseHandler: ((inout State) -> Void)?

    public init(_ key: String, anchor: String) {
        self.key = key
        self.anchorKey = anchor
    }

    public func anchor(_ anchor: String) -> PopupList<State> {
        var copy = self
        copy.anchorKey = anchor
        return copy
    }

    public func anchored(_ anchor: String, side: Side, align: Align, gap: Float) -> PopupList<State> {
        var copy = self
        copy.anchorKey = anchor
        copy.placementValue = Placement.from(side: side, align: align)
        copy.gutterValue = gap
        return copy
    }

    public func placement(_ p: Placement) -> PopupList<State> {
        var copy = self
        copy.placementValue = p
        return copy
    }

    public func side(_ s: Side) -> PopupList<State> {
        var copy = self
        let (_, a) = copy.placementValue.split()
        copy.placementValue = Placement.from(side: s, align: a)
        return copy
    }

    public func align(_ a: Align) -> PopupList<State> {
        var copy = self
        let (s, _) = copy.placementValue.split()
        copy.placementValue = Placement.from(side: s, align: a)
        return copy
    }

    public func offset(_ gap: Float) -> PopupList<State> {
        gutter(gap)
    }

    public func gutter(_ gap: Float) -> PopupList<State> {
        var copy = self
        copy.gutterValue = gap
        return copy
    }

    public func open(_ on: Bool) -> PopupList<State> {
        var copy = self
        copy.isOpen = on
        return copy
    }

    public func width(_ w: Float) -> PopupList<State> {
        var copy = self
        copy.widthValue = w
        return copy
    }

    public func maxHeight(_ h: Float) -> PopupList<State> {
        var copy = self
        copy.maxHeightValue = h
        return copy
    }

    public func padding(_ p: Float) -> PopupList<State> {
        var copy = self
        copy.paddingValue = p
        return copy
    }

    /// Corner radius of each row's highlight, in points (overrides `Kit.metrics.popupRow`).
    public func rowRadius(_ r: Float) -> PopupList<State> {
        var copy = self
        copy.rowRadiusOverride = overlayNonNeg(r)
        return copy
    }

    /// Blurs what the window draws behind the anchored popup surface (`PopupList::backdrop_blur`).
    public func backdropBlur(_ sigma: Float) -> PopupList<State> {
        var copy = self
        copy.backdropBlurSigma = overlayNonNeg(sigma)
        return copy
    }

    /// Replaces the anchored popup's surface fill color (`PopupList::surface_fill`).
    public func surfaceFill(_ fill: Color) -> PopupList<State> {
        var copy = self
        copy.surfaceFillColor = fill
        return copy
    }

    public func boundary(_ key: String) -> Self {
        var copy = self
        copy.boundaryKey = key.isEmpty ? nil : key
        return copy
    }

    public func nonBlockingDismiss(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.nonBlocking = enabled
        return copy
    }

    public func onOutsidePress(
        _ action: @escaping (inout State, PointerButton, PointerEvent, inout Tx) -> Void
    ) -> Self {
        var copy = self
        copy.onOutsideHandler = action
        return copy
    }

    /// Numeric row identities avoid building offscreen items to ask for their IDs.
    /// A choice always delivers the ID supplied by the materialized item.
    public func fromCount(_ count: Int, _ row: @escaping (Int) -> PopupItem<State>) -> Self {
        lazyRows(LazyPopupRows(
            count: max(0, count), idAt: { String($0) }, disabledAt: { row($0).isDisabled },
            itemAt: row, indexKeyed: true
        ))
    }

    public func fromCountKeyed(
        _ count: Int, id: @escaping (Int) -> String, _ row: @escaping (Int) -> PopupItem<State>
    ) -> Self {
        lazyRows(LazyPopupRows(
            count: max(0, count), idAt: id, disabledAt: { row($0).isDisabled }, itemAt: row
        ))
    }

    public func items(_ items: [PopupItem<State>]) -> PopupList<State> {
        var copy = self
        copy.itemList = items
        copy.lazyRowsSource = nil
        return copy
    }

    @_disfavoredOverload
    public func items(_ options: [ComboboxItem]) -> Self {
        items(options.map(PopupItem<State>.init))
    }

    @_disfavoredOverload
    public func item(_ option: ComboboxItem) -> Self {
        item(PopupItem(option))
    }

    public func item(_ item: PopupItem<State>) -> PopupList<State> {
        var copy = self
        copy.itemList.append(item)
        copy.lazyRowsSource = nil
        return copy
    }

    /// Supplies rows lazily so only visible/overscan rows construct `PopupItem` trees (`r472`).
    internal func lazyRows(_ rows: LazyPopupRows<State>) -> PopupList<State> {
        var copy = self
        copy.lazyRowsSource = rows
        copy.itemList = []
        return copy
    }

    public func animateFiltering(_ on: Bool) -> PopupList<State> {
        var copy = self
        copy.shouldAnimateFiltering = on
        return copy
    }

    /// Active-descendant navigation stays independent from per-option selection.
    public func multiselectable(_ enabled: Bool = true) -> Self {
        var copy = self
        copy.allowsMultiple = enabled
        return copy
    }

    public func active(_ i: Int?) -> PopupList<State> {
        var copy = self
        copy.activeIdx = i
        return copy
    }

    public func scrollOffset(_ y: Float) -> PopupList<State> {
        var copy = self
        copy.trackedScrollYValue = max(0, y)
        return copy
    }

    public func preferTrackedScroll(_ on: Bool = true) -> PopupList<State> {
        var copy = self
        copy.preferTrackedScroll = on
        return copy
    }

    public func emptyMessage(_ text: String) -> PopupList<State> {
        var copy = self
        copy.emptyText = text
        return copy
    }

    public func label(_ l: String) -> PopupList<State> {
        var copy = self
        copy.a11yLabel = l
        return copy
    }

    public func onActive(_ f: @escaping (inout State, Int) -> Void) -> PopupList<State> {
        onActiveTx { state, index, _ in f(&state, index) }
    }

    public func onActiveTx(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onActiveHandler = f
        return copy
    }

    public func onHoverChange(_ f: @escaping (inout State, Int?) -> Void) -> Self {
        onHoverChangeTx { state, index, _ in f(&state, index) }
    }

    public func onHoverChangeTx(_ f: @escaping (inout State, Int?, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onHoverHandler = f
        return copy
    }

    public func onChoose(_ f: @escaping (inout State, String, inout Tx) -> Void) -> PopupList<State> {
        var copy = self
        copy.onChooseHandler = f
        return copy
    }

    public func onClose(_ f: @escaping (inout State) -> Void) -> PopupList<State> {
        var copy = self
        copy.onCloseHandler = f
        return copy
    }

    /// Dismisses the popup list on a non-momentum wheel event outside its surface and forwards
    /// that wheel to what lies beneath without stealing keyboard focus (`PopupList::modal_wheel_outside`, `#2921`).
    public func modalWheelOutside(_ enabled: Bool) -> PopupList<State> {
        var copy = self
        copy.modalWheelOutsideEnabled = enabled
        return copy
    }

    public func buildList(kit k: Kit, cx: Cx<State>? = nil) -> El<State> {
        let rowM = k.popupRowMetrics()
        let rh = rowM.height
        let rowRadius = rowRadiusOverride ?? rowM.radius

        let count: Int
        let idAt: (Int) -> String
        let disabledAt: (Int) -> Bool
        let itemAt: (Int) -> PopupItem<State>
        if let lazy = lazyRowsSource {
            count = lazy.count
            idAt = lazy.idAt
            disabledAt = lazy.disabledAt
            itemAt = lazy.itemAt
        } else {
            let list = itemList
            count = list.count
            idAt = { list[$0].id }
            disabledAt = { list[$0].isDisabled }
            itemAt = { list[$0] }
        }

        let validActive: Int? = activeIdx.flatMap { i in
            (i >= 0 && i < count && !disabledAt(i)) ? i : nil
        }

        let viewportKey = "\(key)-viewport"
        let naturalVpH = min(Float(count) * rh, maxHeightValue)
        // If the whole list fits in the initial buffer, mount it together.
        // This also makes the last option addressable on the opening frame.
        let overscan: Float = 265
        let bufferedHeight = min(naturalVpH, overscan)
        let fitsWindow = Float(count) * rh <= bufferedHeight + min(2 * bufferedHeight, overscan)
        // The runtime tracks wheel, scrollbar and keyboard movement together.
        // Only a caller explicitly supplying its own offset owns that window.
        let virtual = !fitsWindow && !preferTrackedScroll && trackedScrollYValue == 0
        let gate = PopupListHover()
        let (activity, hover, choose) = (onActiveHandler, onHoverHandler, onChooseHandler)
        let multiple = allowsMultiple
        let rowPrefix = "\(key)-option-"
        let rowKey: (Int) -> String = { rowPrefix + idAt($0) }
        var rows: El<State> = col().key("\(key)-rows").traceKey("rows").wFull().shrink(0.0)
        if shouldAnimateFiltering {
            rows = rows.kitFilterKeys((0..<count).map(idAt))
            // The viewport springs to its new height while matches crossfade in their new row slots.
            rows = rows.animateLayout(.instant)
        }
        let weakColor = k.c.textWeak.a > 0 ? k.c.textWeak : k.c.textMuted
        func makeItemRow(_ i: Int) -> El<State> {
            let option = itemAt(i)
            let optID = option.id
            let isActive = validActive == i
            var itemRow: El<State> = row()
                .key(rowKey(i))
                .role(.option)
                .label(option.label)
                .itemSelected(isActive)
                .focusSelected(isActive)
                .revealSelected(!virtual && isActive)
                .positionInSet(i + 1, size: count)
                .disabled(option.isDisabled)
                .wFull()
                .h(rh)
                .shrink(0.0)
                .px(8.0)
                .gap(8.0)
                .itemsCenter()
                .rounded(rowRadius)
                .transition(Transition.opacity)
                .bg(isActive ? k.c.hover : .transparent)
            if multiple { itemRow = itemRow.checked(option.isSelected) }
            if shouldAnimateFiltering {
                itemRow = itemRow.animate(k.motion.overlay).animateLayout(.instant)
            }

            if let desc = option.descriptionText {
                itemRow = itemRow.description(desc)
            }
            if let lead = option.leadingEl {
                itemRow = itemRow.child(lead.a11yHidden())
            }
            if let desc = option.descriptionText {
                let lblEl: El<State> = if let custom = option.labelEl {
                    custom.shrink(1.0).a11yHidden()
                } else {
                    text(option.label).font(k.ty.uiCompact).color(k.c.textBase).shrink(1.0).ellipsis().a11yHidden()
                }
                itemRow = itemRow
                    .child(lblEl)
                    .child(text(desc).key("description").font(k.ty.uiCompact).color(weakColor).grow(1.0).shrink(1.0).ellipsis().a11yHidden())
            } else {
                let lblEl: El<State> = if let custom = option.labelEl {
                    custom.grow(1.0).shrink(1.0).a11yHidden()
                } else {
                    text(option.label).font(k.ty.uiCompact).color(k.c.textBase).grow(1.0).shrink(1.0).ellipsis().a11yHidden()
                }
                itemRow = itemRow.child(lblEl)
            }
            if let trail = option.trailingEl {
                itemRow = itemRow.child(trail.a11yHidden())
            }

            let disabled = option.isDisabled
            if disabled {
                itemRow = k.disabledDim(itemRow, true)
            } else if !isActive {
                itemRow = k.applyHoverMotion(itemRow.hover(k.c.hover))
            }
            if hover != nil || (!disabled && activity != nil) {
                itemRow = itemRow.onHover { state, inside, tx in
                    guard inside && gate.take() else { tx.liveOnly(); return }
                    if !disabled { activity?(&state, i, &tx) }
                    hover?(&state, disabled ? nil : i, &tx)
                }
            }
            itemRow = itemRow.focusable(false).preserveFocusOnPress()
                .onPress { state, tx in
                    if !disabled, let choose { choose(&state, optID, &tx) }
                    else { tx.liveOnly() }
                }
            if shouldAnimateFiltering {
                itemRow = itemRow.arrivesWhole()
            }
            return itemRow
        }

        if fitsWindow {
            for i in 0..<count { rows = rows.child(makeItemRow(i)) }
        } else if virtual {
            // The runtime mounts only the visual window. Providing the selected
            // key allows a distant active item to be revealed before it is built.
            rows = rows.virtualRows(count: count, estimatedRowHeight: rh,
                    key: { _, i in rowKey(i) }, build: { _, i in makeItemRow(i) })
                .virtualRowHeights { _, _ in rh }
                .virtualOverscan(min(2, overscan / max(rh, naturalVpH)), 0.5)
                .revealSelected()
                .virtualSelectedRow(validActive.map(rowKey))
            if lazyRowsSource?.indexKeyed == true { rows = rows.virtualRowsVersion(count) }
        } else {
            // Preserve Swift's explicit scroll-offset API for callers driving
            // their own viewport, including animated filter transitions.
            let measuredVpH = cx?.layoutSize(viewportKey)?[1]
            let renderVpH = (measuredVpH ?? 0) > 0 ? min(measuredVpH!, naturalVpH) : naturalVpH
            let cxScrollY = cx?.scrollOffset(of: viewportKey).y ?? 0.0
            let scrollY = preferTrackedScroll ? trackedScrollYValue : max(trackedScrollYValue, cxScrollY)
            let start = count == 0 ? 0 : max(0, Int(((scrollY - overscan) / rh).rounded(.down)))
            let end = count == 0 ? 0 : min(count, Int(((scrollY + max(renderVpH, rh) + overscan) / rh).rounded(.up)))
            let safeStart = min(start, end)
            let beforeH = Float(safeStart) * rh
            let afterH = Float(max(0, count - end)) * rh

            let extraActiveBefore = validActive.flatMap { $0 < safeStart ? $0 : nil }
            let extraActiveAfter = validActive.flatMap { $0 >= end ? $0 : nil }

            if let activeIdx = extraActiveBefore {
                let headH = Float(activeIdx) * rh
                if headH > 0 {
                    rows = rows.child(el().key("\(key)-before-head").wFull().h(headH).shrink(0.0).kitVirtualSpacer())
                }
                rows = rows.child(makeItemRow(activeIdx))
                let midH = Float(max(0, safeStart - activeIdx - 1)) * rh
                if midH > 0 {
                    rows = rows.child(el().key("\(key)-before-tail").wFull().h(midH).shrink(0.0).kitVirtualSpacer())
                }
            } else if beforeH > 0 {
                rows = rows.child(el().key("\(key)-before").wFull().h(beforeH).shrink(0.0).kitVirtualSpacer())
            }

            for i in safeStart..<end {
                rows = rows.child(makeItemRow(i))
            }

            if let activeIdx = extraActiveAfter {
                let midH = Float(max(0, activeIdx - end)) * rh
                if midH > 0 {
                    rows = rows.child(el().key("\(key)-after-head").wFull().h(midH).shrink(0.0).kitVirtualSpacer())
                }
                rows = rows.child(makeItemRow(activeIdx))
                let tailH = Float(max(0, count - activeIdx - 1)) * rh
                if tailH > 0 {
                    rows = rows.child(el().key("\(key)-after-tail").wFull().h(tailH).shrink(0.0).kitVirtualSpacer())
                }
            } else if afterH > 0 {
                rows = rows.child(el().key("\(key)-after").wFull().h(afterH).shrink(0.0).kitVirtualSpacer())
            }
        }

        let isEmpty = count == 0
        var viewport: El<State> = col()
            .key(viewportKey).traceKey("viewport")
            .role(.listbox)
            .wFull()
            .shrink(1.0)
            .clipSoft(0.0)
            .scrollY()
            .scrollEdgeFade(16.0)
            .scrollMargin(16.0)
            .child(rows)
        if multiple { viewport = viewport.multiselectable(true) }
        viewport = viewport.h(naturalVpH).minH(isEmpty ? 0.0 : rh)
        if shouldAnimateFiltering {
            viewport = viewport.animateLayout(MotionTokens.REFLOW)
        }
        if let a11yLabel {
            viewport = viewport.label(a11yLabel)
        }

        if activity != nil || hover != nil {
            viewport = viewport.onPointerMoveAny { (pointer: PointerEvent, tx: inout Tx) in
                gate.record(pointer)
                tx.liveOnly()
            }.chainScrollOffset { _ in gate.scrolled() }
            .onHoverChange { state, inside, tx in
                guard !inside else { tx.liveOnly(); return }
                gate.clear()
                if let hover { hover(&state, nil, &tx) } else { tx.liveOnly() }
            }
        }

        var emptyEl: El<State> = row()
            .key("empty")
            .h(isEmpty ? rh : 0.0)
            .px(8.0)
            .itemsCenter()
            .clip(true)
            .opacity(isEmpty ? 1.0 : 0.0)
            .child(text(emptyText).font(k.ty.uiCompact).color(weakColor))
        if shouldAnimateFiltering {
            emptyEl = emptyEl.tokenMotion(k.motion.overlay)
        }

        var scrollWrapped = viewport
            .popupScrollBar(k, area: PopoverAnchor.scrollAreaKey(key))
            .wFull()
            .shrink(1.0)
            .minH(0.0)
        if shouldAnimateFiltering {
            scrollWrapped = scrollWrapped.animateLayout(MotionTokens.REFLOW)
        }

        var listCol: El<State> = col()
            .key("list")
            .wFull()
            .shrink(1.0)
            .minH(0.0)
            .preserveFocusOnPress(true)
            .onPointerDown { _, _, _ in }
            .child(scrollWrapped)
            .child(emptyEl)

        if !shouldAnimateFiltering {
            listCol = listCol.instantChanges()
        }
        return listCol
    }

    public func build(kit k: Kit, layer: inout [El<State>], cx: Cx<State>? = nil) {
        guard isOpen else { return }
        if !nonBlocking, let close = onCloseHandler {
            var scrimEl = PopoverAnchor.scrim(key: "\(key)-scrim", onClose: close)
            if modalWheelOutsideEnabled {
                scrimEl = scrimEl
                    .wheelDismissBelow(true)
                    .onWheel { s, ev, _ in
                        guard !ev.momentum && (ev.dx != 0 || ev.dy != 0) else { return true }
                        close(&s)
                        return false
                    }
            }
            layer.append(scrimEl.z(60))
        }
        let list = buildList(kit: k, cx: cx)
        var content: El<State> = col()
            .key("\(key)-content")
            .w(widthValue)
            .p(paddingValue)
            .preserveFocusOnPress(true)
            .focusable(false)
            .onPress(TxHandler.any { $0.liveOnly() })
        if nonBlocking && (onOutsideHandler != nil || onCloseHandler != nil) {
            let (outside, close) = (onOutsideHandler, onCloseHandler)
            let observer: El<State> = el().key("dismiss-observer")
                .pin(top: 0, right: 0, bottom: 0, left: 0)
                .a11yHidden()
                .onAnyPress { state, button, p, tx in
                    guard p.x < 0 || p.y < 0 || p.x > p.w || p.y > p.h else { tx.liveOnly(); return }
                    outside?(&state, button, p, &tx)
                    close?(&state)
                }
            content = content.child(observer)
        }
        content = content.child(list)
        if !shouldAnimateFiltering {
            content = content.animate(k.motion.overlay).instantChanges()
        }
        let surface = PopoverAnchor.raisedWith(
            k,
            content,
            radius: k.radius.md,
            backdropBlur: backdropBlurSigma,
            surfaceFill: surfaceFillColor
        )
        var anchoredOverlay = PopoverAnchor.anchored(
            k,
            surface,
            anchor: anchorKey,
            placement: placementValue,
            gap: gutterValue,
            window: cx?.viewport,
            instant: !shouldAnimateFiltering,
            animateLayout: shouldAnimateFiltering
        ).z(61)
        if let boundaryKey { anchoredOverlay = anchoredOverlay.anchoredIn(boundaryKey) }
        if shouldAnimateFiltering {
            anchoredOverlay = anchoredOverlay.animateLayout(MotionTokens.REFLOW)
        }
        layer.append(anchoredOverlay)
    }
}
