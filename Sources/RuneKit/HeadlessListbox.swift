import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/listbox.rs` (upstream `1dcbb2c30`): composable headless
// `Listbox` and `Menu` primitives with full ARIA roles, disabled-aware roving keyboard navigation,
// type-ahead, and render-prop / slot-based custom visuals.

extension Headless {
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
        public func active(_ index: Int?) -> Self { with { $0.activeIndex = index } }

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
            let activeIdx: Int? = activeIndex.flatMap { $0 >= 0 && $0 < count && !items[$0].disabledValue ? $0 : nil }
                ?? items.firstIndex { $0.selectedValue && !$0.disabledValue }
                ?? items.firstIndex { !$0.disabledValue }

            var root: El<State> = containerEl ?? (orientationValue == .horizontal ? row() : col())
            root = root
                .key(key)
                .role(Headless.elementRole(containerRole))
                .orientation(orientationValue)
                .focusGroup()
            if multiselectableValue { root = root.multiselectable(true) }
            if let labelText { root = root.label(labelText) }
            if let idx = activeIdx { root = root.activeDescendant("\(key)-item-\(idx)") }

            let navMeta: [(id: String, label: String, disabled: Bool)] = items.map {
                ($0.idValue, $0.labelValue, $0.disabledValue)
            }

            // Upstream binds the key handler once any state-typed callback is registered.
            if onActiveFn != nil || onChooseFn != nil || onEscapeFn != nil {
                let keyPrefix = key
                let axis: RovingAxis = orientationValue == .horizontal ? .horizontal : .vertical
                let wrap = wrapValue
                let spaceActivates = spaceActivatesValue
                let controlledActive = activeIndex
                let onActive = onActiveFn
                let onChoose = onChooseFn
                let onEscape = onEscapeFn
                root = root.onKey { s, ev, tx in
                    let prefix = "\(keyPrefix)-item-"
                    let current = controlledActive ?? tx.focused().flatMap { k -> Int? in
                        guard k.hasPrefix(prefix) else { return nil }
                        return Int(k.dropFirst(prefix.count))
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
                        let itemKey = "\(keyPrefix)-item-\(idx)"
                        tx.focus(itemKey, focusVisible: true)
                        tx.scrollIntoView(itemKey)
                        onActive?(&s, idx, &tx)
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

            let isOption = itemRole == "option"
            let itemElementRole = Headless.elementRole(itemRole)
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

                var rowEl = visual
                    .key("\(key)-item-\(i)")
                    .role(itemElementRole)
                    .label(item.labelValue)
                    .positionInSet(i + 1, size: count)
                    .focusable(!item.disabledValue)
                    .disabled(item.disabledValue)
                    .focusSelected(isActive)
                if isOption || item.selectedValue {
                    rowEl = rowEl.checked(item.selectedValue)
                }
                if let desc = item.descriptionText {
                    rowEl = rowEl.description(desc)
                }
                if !item.disabledValue, let onChoose = onChooseFn {
                    let id = item.idValue
                    let press: (inout State, inout Tx) -> Void = { s, tx in onChoose(&s, i, id, &tx) }
                    rowEl = rowEl.onClick(press)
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
            with { $0.floatingValue = FloatingPlacement(placement).gap($0.floatingValue.gapPoints()) }
        }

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
