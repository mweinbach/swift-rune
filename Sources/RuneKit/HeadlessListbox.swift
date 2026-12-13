import Foundation
import Rune

extension Headless {
    public typealias StrHandler = EventHandler<String, Void>
    public typealias ItemHandler = PairEventHandler<Int, String, Void>

    /// State passed to a `Listbox.renderItem` or `Menu.renderItem` render callback
    /// (`headless::ListboxItemState`).
    public struct ListboxItemState: Sendable, Hashable {
        /// Zero-based position of the item.
        public var index: Int
        /// Stable identifier of the item.
        public var id: String
        /// Accessible label of the item.
        public var label: String
        /// Whether this item is the currently active / focused roving stop.
        public var active: Bool
        /// Whether this item is selected.
        public var selected: Bool
        /// Whether this item is disabled.
        public var disabled: Bool

        public init(index: Int, id: String, label: String, active: Bool, selected: Bool, disabled: Bool) {
            self.index = index
            self.id = id
            self.label = label
            self.active = active
            self.selected = selected
            self.disabled = disabled
        }
    }

    /// One option or menu item inside a headless `Listbox` or `Menu` (`headless::ListboxItem`).
    public struct ListboxItem<State> {
        fileprivate var idValue: String
        fileprivate var labelValue: String
        fileprivate var descriptionText: String?
        fileprivate var check: (role: ElementRole, value: Bool)?
        private var popup: HasPopup?
        private var expanded: Bool?
        private var shortcut: String?
        private var help: String?
        private var controls: String?
        fileprivate var selectedValue: Bool = false
        fileprivate var disabledValue: Bool = false
        fileprivate var visualEl: El<State>?

        /// Creates an item with a stable `id` and accessible `label`.
        public init(_ id: String, _ label: String) {
            self.idValue = id
            self.labelValue = label
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Optional accessible description (`aria-description`).
        public func description(_ desc: String) -> Self { with { $0.descriptionText = kitNonblank(desc) } }

        /// Marks the item selected (`aria-selected` on `option`, `aria-checked` on checkable menus).
        public func selected(_ selected: Bool) -> Self { with { $0.selectedValue = selected } }

        /// Disables the item: skips it during keyboard navigation and suppresses activation.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Supplies a custom visual `El` for this individual item (used when `Listbox.renderItem`
        /// is not set).
        public func visual(_ visual: El<State>) -> Self { with { $0.visualEl = visual } }

        /// Returns this item's stable identifier.
        public var id: String { idValue }

        /// Returns this item's accessible label.
        public var label: String { labelValue }

        public func checked(_ checked: Bool) -> Self { with { $0.check = (.menuItemCheckbox, checked) } }
        public func radio(_ checked: Bool) -> Self { with { $0.check = (.menuItemRadio, checked) } }
        public func expanded(_ expanded: Bool) -> Self { with { $0.expanded = expanded } }
        public func hasPopup(_ popup: HasPopup) -> Self { with { $0.popup = popup } }
        public func shortcut(_ shortcut: String) -> Self { with { $0.shortcut = kitNonblank(shortcut) } }
        public func help(_ help: String) -> Self { with { $0.help = kitNonblank(help) } }
        public func controls(_ key: String) -> Self { with { $0.controls = kitNonblank(key) } }

        fileprivate func wire(
            _ visual: El<State>, role: String, key: String? = nil, index: Int? = nil, count: Int = 0,
            focusable: Bool = true, active: Bool, emitSelection: Bool = false, preserveBlank: Bool = false
        ) -> El<State> {
            var node = check.map { visual.role($0.role) } ?? visual.role(role)
            if let key { node = node.key(key) }
            if !preserveBlank || kitNonblank(label) != nil { node = node.label(label) }
            if let index { node = node.positionInSet(index + 1, size: count) }
            if focusable { node = node.focusable(!disabledValue) }
            node = node.disabled(disabledValue).focusSelected(active)
            if let check { node = node.checked(check.value) }
            else if emitSelection && (role == "option" || selectedValue) { node = node.checked(selectedValue) }
            if let shortcut { node = node.shortcutHint(shortcut) }
            if let help { node = node.help(help) }
            if let descriptionText { node = node.description(descriptionText) }
            if let expanded { node = node.expanded(expanded) }
            if let popup { node = node.hasPopup(popup) }
            if let controls { node = node.controls(controls) }
            return node
        }

        public func buildVirtualOption(_ index: Int, count: Int, active: Bool) -> El<State> {
            wire(visualEl ?? el(), role: "option", index: index, count: count, focusable: false, active: active)
        }

        /// Exposes the option’s selected state independently of keyboard focus.
        public func buildVirtualOptionSelected(_ index: Int, count: Int, active: Bool) -> El<State> {
            wire(visualEl ?? el(), role: "option", index: index, count: count, focusable: false,
                 active: active, emitSelection: true)
        }

        public func buildMenuItem(_ key: String, active: Bool) -> El<State> {
            wire(visualEl ?? el(), role: "menuitem", key: key, active: active)
        }

        public func buildMenuItemUnkeyed(active: Bool) -> El<State> {
            wire(visualEl ?? el(), role: "menuitem", active: active, preserveBlank: true)
        }
    }

    /// Alias for `ListboxItem` when authoring a headless `Menu` (`headless::MenuItem`).
    public typealias MenuItem<State> = ListboxItem<State>

    /// Composable headless listbox (`role="listbox"` / `role="option"`) or menu (`role="menu"` /
    /// `role="menuitem"`) builder with zero prescribed visual chrome (`headless::Listbox`).
    public struct Listbox<State> {
        internal var key: String
        private var containerRole: String = "listbox"
        private var itemRole: String = "option"
        private var labelText: String?
        private var orientationValue: Orientation = .vertical
        private var multiselectableValue: Bool = false
        private var wrapValue: Bool = true
        private var spaceActivatesValue: Bool = true
        private var activeIndex: Int?
        private var activeID: String?
        private var indexedKeys = false
        private var groupsFocus = true
        private var emitsOrientation = true
        private var activeIDHandler: StrHandler?
        private var itemsValue: [ListboxItem<State>] = []
        private var containerEl: El<State>?
        private var renderItemFn: ((ListboxItemState) -> El<State>)?
        private var onActiveFn: ((inout State, Int, inout Tx) -> Void)?
        private var onChooseFn: ((inout State, Int, String, inout Tx) -> Void)?
        private var onEscapeFn: ((inout State, inout Tx) -> Void)?

        /// Creates a vertical headless listbox keyed `key`.
        public init(_ key: String) {
            self.key = key
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Switches ARIA roles from `listbox`/`option` to `menu`/`menuitem`.
        public func asMenu() -> Self {
            with {
                $0.containerRole = "menu"
                $0.itemRole = "menuitem"
            }
        }

        /// Accessible name for the listbox or menu.
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Layout and navigation orientation (default `.vertical`).
        public func orientation(_ orientation: Orientation) -> Self { with { $0.orientationValue = orientation } }

        /// Whether multiple options may be selected (`aria-multiselectable`).
        public func multiselectable(_ multi: Bool) -> Self { with { $0.multiselectableValue = multi } }

        /// Whether arrow navigation wraps around the ends (default `true`).
        public func wrap(_ wrap: Bool) -> Self { with { $0.wrapValue = wrap } }

        /// Whether `Space` activates the active item in addition to `Enter` (default `true`).
        public func spaceActivates(_ enabled: Bool) -> Self { with { $0.spaceActivatesValue = enabled } }

        /// Sets the currently active (highlighted / focused) item index.
        public func active(_ index: Int?) -> Self { with { $0.activeIndex = index; $0.activeID = nil } }
        public func activeID(_ id: String?) -> Self { with { $0.activeIndex = nil; $0.activeID = id } }

        /// Keep the earlier Swift numeric paths when an integration relies on them.
        /// The default uses stable item IDs so focus survives insertion and reorder.
        public func keyItemsByIndex(_ enabled: Bool = true) -> Self { with { $0.indexedKeys = enabled } }
        public func focusGroup(_ enabled: Bool = true) -> Self { with { $0.groupsFocus = enabled } }
        public func emitOrientation(_ enabled: Bool) -> Self { with { $0.emitsOrientation = enabled } }
        public func asMenubar() -> Self {
            asMenu().with { $0.containerRole = "menubar"; $0.orientationValue = .horizontal }
        }

        public static func clampActive(
            _ index: Int?, count: Int, isDisabled: (Int) -> Bool
        ) -> Int? {
            guard let index, index >= 0, index < count, !isDisabled(index) else { return nil }
            return index
        }

        public func onActiveHandler(_ handler: Notify<Int>) -> Self { onActiveTx(handler.call) }
        public func onActiveID(_ action: @escaping (inout State, String) -> Void) -> Self {
            onActiveIDTx { s, id, _ in action(&s, id) }
        }
        public func onActiveIDTx(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onActiveIDHandler(StrHandler(action))
        }
        public func onActiveIDHandler(_ handler: StrHandler) -> Self { with { $0.activeIDHandler = handler } }
        public func onChooseHandler(_ handler: ItemHandler) -> Self { onChooseTx(handler.call) }
        public func onEscapeHandler(_ handler: TxHandler) -> Self { onEscape(handler.call) }

        /// Appends one `ListboxItem`.
        public func item(_ item: ListboxItem<State>) -> Self { with { $0.itemsValue.append(item) } }

        /// Appends multiple `ListboxItem`s.
        public func items(_ items: [ListboxItem<State>]) -> Self { with { $0.itemsValue.append(contentsOf: items) } }

        /// Supplies a custom container `El` (defaults to an unstyled `col()` for vertical or
        /// `row()` for horizontal).
        public func container(_ container: El<State>) -> Self { with { $0.containerEl = container } }

        /// Render-prop slot invoked for every item with its `ListboxItemState`.
        public func renderItem(_ render: @escaping (ListboxItemState) -> El<State>) -> Self {
            with { $0.renderItemFn = render }
        }

        /// Called when keyboard roving navigation moves the active index.
        public func onActive(_ f: @escaping (inout State, Int) -> Void) -> Self {
            onActiveTx { s, i, _ in f(&s, i) }
        }

        /// `onActive` with `Tx`.
        public func onActiveTx(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
            with { $0.onActiveFn = f }
        }

        /// Called when an enabled item is chosen via click, `Enter`, or `Space`.
        public func onChoose(_ f: @escaping (inout State, Int, String) -> Void) -> Self {
            onChooseTx { s, i, id, _ in f(&s, i, id) }
        }

        /// `onChoose` with `Tx`.
        public func onChooseTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self {
            with { $0.onChooseFn = f }
        }

        /// Called when `Escape` is pressed while focus is inside the listbox.
        public func onEscape(_ f: @escaping (inout State, inout Tx) -> Void) -> Self {
            with { $0.onEscapeFn = f }
        }

        /// Builds the headless listbox or menu element.
        public func build() -> El<State> {
            let items = itemsValue
            let count = items.count
            let requested = activeIndex ?? activeID.flatMap { id in items.firstIndex { $0.id == id } }
            let controlledActive = Self.clampActive(requested, count: count) { items[$0].disabledValue }
            let activeIdx = controlledActive
                ?? items.firstIndex { ($0.selectedValue || $0.check?.value == true) && !$0.disabledValue }
                ?? items.firstIndex { !$0.disabledValue }
            let navMeta = items.enumerated().map { index, item in
                (id: item.id, label: item.label, disabled: item.disabledValue,
                 key: "\(key)-item-\(indexedKeys ? String(index) : item.id)")
            }
            var root: El<State> = containerEl ?? (orientationValue == .horizontal ? row() : col())
            root = root.key(key).role(containerRole)
            if emitsOrientation { root = root.orientation(orientationValue) }
            if groupsFocus { root = root.focusGroup() }
            if multiselectableValue { root = root.multiselectable(true) }
            if let labelText { root = root.label(labelText) }
            if let idx = activeIdx { root = root.activeDescendant(navMeta[idx].key) }

            if onActiveFn != nil || activeIDHandler != nil || onChooseFn != nil || onEscapeFn != nil
                || (!items.isEmpty && !key.isEmpty) {
                let axis: RovingAxis = orientationValue == .horizontal ? .horizontal : .vertical
                let wrap = wrapValue
                let spaceActivates = spaceActivatesValue
                let onActive = onActiveFn
                let onActiveID = activeIDHandler
                let onChoose = onChooseFn
                let onEscape = onEscapeFn
                root = root.onKey { s, ev, tx in
                    let current = controlledActive ?? tx.focused().flatMap { focused in
                        navMeta.firstIndex { $0.key == focused }
                    }
                    var roving = RovingFocus()
                        .axis(axis)
                        .wrap(wrap)
                        .spaceActivates(spaceActivates)
                        .active(current)
                    switch roving.handleKey(
                        ev,
                        dir: tx.keyDirection(),
                        now: tx.clock,
                        len: navMeta.count,
                        labelAt: { navMeta[$0].label },
                        isDisabled: { navMeta[$0].disabled }
                    ) {
                    case .moved(let idx):
                        let itemKey = navMeta[idx].key
                        tx.focus(itemKey, focusVisible: true)
                        tx.scrollIntoView(itemKey)
                        onActive?(&s, idx, &tx)
                        onActiveID?.call(&s, navMeta[idx].id, &tx)
                        return true
                    case .activate(let idx):
                        guard let onChoose else { return false }
                        onChoose(&s, idx, navMeta[idx].id, &tx)
                        return true
                    case .escape:
                        guard let onEscape else { return false }
                        onEscape(&s, &tx)
                        return true
                    case .ignored:
                        return false
                    }
                }
            }

            for (i, item) in items.enumerated() {
                let isActive = activeIdx == i
                let visual: El<State> = renderItemFn.map {
                    $0(ListboxItemState(
                        index: i,
                        id: item.idValue,
                        label: item.labelValue,
                        active: isActive,
                        selected: item.selectedValue,
                        disabled: item.disabledValue
                    ))
                } ?? item.visualEl ?? el()

                var rowEl = item.wire(visual, role: itemRole, key: navMeta[i].key,
                                      index: i, count: count, active: isActive, emitSelection: true)
                if !item.disabledValue, let onChoose = onChooseFn {
                    let id = item.idValue
                    let press: (inout State, inout Tx) -> Void = { s, tx in onChoose(&s, i, id, &tx) }
                    rowEl = rowEl.chainOnPress(press)
                }
                root = root.child(rowEl)
            }
            return root
        }
    }

    /// Composable headless menu (`role="menu"` / `role="menuitem"`) that can be rendered inline
    /// via `Menu.build` or mounted as an anchored dropdown overlay via `Menu.buildAnchored`
    /// (`headless::Menu`).
    public struct Menu<State> {
        private var key: String
        private var listbox: Listbox<State>
        private var triggerEl: El<State>?
        private var openValue: Bool = false
        private var floatingValue = FloatingPlacement(.bottomStart)
        private var close: ((Popover<State>) -> Popover<State>)?

        /// Creates a headless menu keyed `key`.
        public init(_ key: String) {
            self.key = key
            self.listbox = Listbox("\(key)-menu").asMenu()
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Accessible name for the menu.
        public func label(_ label: String) -> Self { with { $0.listbox = $0.listbox.label(label) } }

        /// Whether arrow navigation wraps around the ends (default `true`).
        public func wrap(_ wrap: Bool) -> Self { with { $0.listbox = $0.listbox.wrap(wrap) } }

        /// Sets the active menu item index.
        public func active(_ index: Int?) -> Self { with { $0.listbox = $0.listbox.active(index) } }
        public func activeID(_ id: String?) -> Self { with { $0.listbox = $0.listbox.activeID(id) } }
        public func emitOrientation(_ enabled: Bool) -> Self { with { $0.listbox = $0.listbox.emitOrientation(enabled) } }
        public func keyItemsByIndex(_ enabled: Bool = true) -> Self {
            with { $0.listbox = $0.listbox.keyItemsByIndex(enabled) }
        }

        public func onActiveTx(_ f: @escaping (inout State, Int, inout Tx) -> Void) -> Self {
            with { $0.listbox = $0.listbox.onActiveTx(f) }
        }
        public func onActiveHandler(_ handler: Notify<Int>) -> Self {
            with { $0.listbox = $0.listbox.onActiveHandler(handler) }
        }
        public func onActiveID(_ f: @escaping (inout State, String) -> Void) -> Self {
            with { $0.listbox = $0.listbox.onActiveID(f) }
        }
        public func onActiveIDTx(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            with { $0.listbox = $0.listbox.onActiveIDTx(f) }
        }
        public func onActiveIDHandler(_ handler: StrHandler) -> Self {
            with { $0.listbox = $0.listbox.onActiveIDHandler(handler) }
        }
        public func onChooseHandler(_ handler: ItemHandler) -> Self {
            with { $0.listbox = $0.listbox.onChooseHandler(handler) }
        }
        public func onEscapeHandler(_ handler: TxHandler) -> Self {
            with { $0.listbox = $0.listbox.onEscapeHandler(handler) }
        }
        public func onCloseHandler(_ handler: TxHandler) -> Self {
            with { $0.close = { $0.onCloseHandler(handler) } }
        }
        public func wireTrigger(_ trigger: El<State>) -> El<State> {
            trigger.expanded(openValue).hasPopup(.menu).controls(listbox.key)
        }

        /// Appends one `MenuItem`.
        public func item(_ item: MenuItem<State>) -> Self { with { $0.listbox = $0.listbox.item(item) } }

        /// Appends multiple `MenuItem`s.
        public func items(_ items: [MenuItem<State>]) -> Self { with { $0.listbox = $0.listbox.items(items) } }

        /// Custom visual container `El` for the menu list.
        public func container(_ container: El<State>) -> Self { with { $0.listbox = $0.listbox.container(container) } }

        /// Render-prop slot invoked for every menu item.
        public func renderItem(_ render: @escaping (ListboxItemState) -> El<State>) -> Self {
            with { $0.listbox = $0.listbox.renderItem(render) }
        }

        /// Custom trigger `El` for `buildAnchored`.
        public func trigger(_ trigger: El<State>) -> Self { with { $0.triggerEl = trigger } }

        /// Controls open state for `buildAnchored`.
        public func open(_ open: Bool) -> Self { with { $0.openValue = open } }

        /// Placement for `buildAnchored`.
        public func placement(_ placement: Placement) -> Self {
            with { $0.floatingValue = $0.floatingValue.preferring(placement) }
        }

        /// Keep the floating surface in the named pane. An empty or missing key uses the window.
        public func boundary(_ key: String) -> Self { with { $0.floatingValue = $0.floatingValue.boundary(key) } }

        /// Full `FloatingPlacement` configuration for `buildAnchored`.
        public func floating(_ floating: FloatingPlacement) -> Self { with { $0.floatingValue = floating } }

        /// Called when keyboard roving moves the active menu item.
        public func onActive(_ f: @escaping (inout State, Int) -> Void) -> Self { with { $0.listbox = $0.listbox.onActive(f) } }

        /// Called when an enabled menu item is chosen.
        public func onChoose(_ f: @escaping (inout State, Int, String) -> Void) -> Self { with { $0.listbox = $0.listbox.onChoose(f) } }

        /// `onChoose` with `Tx`.
        public func onChooseTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self {
            with { $0.listbox = $0.listbox.onChooseTx(f) }
        }

        /// Called when the anchored menu is dismissed via Escape or outside press.
        public func onClose(_ f: @escaping (inout State) -> Void) -> Self { with { $0.close = { p in p.onClose(f) } } }

        /// `onClose` with `Tx`.
        public func onCloseTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.close = { p in p.onCloseTx(f) } } }

        /// Builds a standalone inline headless menu without a popover wrapper.
        public func build() -> El<State> {
            listbox.build()
        }

        /// Builds the trigger in place and mounts the menu as an anchored modal overlay in `layer`
        /// while `open` is true.
        public func buildAnchored(layer: inout [El<State>]) -> El<State> {
            var list = listbox
            list.key = "\(key)-content"
            var pop = Popover<State>(key)
                .open(openValue)
                .floating(floatingValue)
                .role("menu")
                .hasPopup(.menu)
                .modal(true)
            if let triggerEl { pop = pop.trigger(triggerEl) }
            if let close { pop = close(pop) }
            if openValue { pop = pop.content(list.build()) }
            return pop.build(layer: &layer)
        }
    }
}
