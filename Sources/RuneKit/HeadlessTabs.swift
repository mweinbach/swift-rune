import Foundation
import Rune

/// The keyboard route uses authored keys, which callers may supply even
/// when no matching panel is part of this view.
struct TabNavigation {
    let id: String
    let key: String
    let label: String
    let disabled: Bool
    let pinned: Bool

    static func list<State>(
        _ tablist: El<State>?, key: String, orientation: Orientation, label: String?
    ) -> El<State> {
        var list = tablist ?? (orientation == .horizontal ? row() : col())
        if list.keyId == nil && !key.isEmpty { list = list.key("\(key)-tablist") }
        list = list.role(.tabList).orientation(orientation).focusGroup()
        if let label { list = list.label(label) }
        return list
    }

    static func step<State>(
        _ items: [Self], focused: Int?, axis: RovingAxis, wrap: Bool,
        activation: Headless.TabActivation, consumeCrossAxis: Bool,
        select: ((inout State, Int, String, inout Tx) -> Void)?,
        state: inout State, event: KeyEvent, tx: inout Tx
    ) -> Bool {
        var roving = RovingFocus().axis(axis).wrap(wrap).spaceActivates(true)
            .typeAheadEnabled(false).active(focused)
        let result = roving.handleKey(event, dir: tx.keyDirection(), now: tx.clock, len: items.count,
            labelAt: { items[$0].label }, isDisabled: { items[$0].disabled })
        switch result {
        case .moved(let index):
            tx.focus(items[index].key, ring: true)
            if activation == .automatic { select?(&state, index, items[index].id, &tx) }
            return true
        case .activate(let index):
            guard let select else { return false }
            select(&state, index, items[index].id, &tx)
            return true
        case .escape, .ignored:
            guard consumeCrossAxis, event.mods == .none else { return false }
            if axis == .both { return false }
            if axis == .horizontal { return event.key == .arrowUp || event.key == .arrowDown }
            return event.key == .arrowLeft || event.key == .arrowRight
        }
    }
}

extension Headless {
    /// How arrow keys inside a `Tabs` tablist change selection (WAI-ARIA Tabs Pattern,
    /// `headless::TabActivation`).
    public enum TabActivation: Sendable, Hashable {
        /// Moving focus with arrow / Home / End keys selects the newly focused tab immediately.
        case automatic
        /// Arrow / Home / End keys move focus only; `Enter` or `Space` selects the focused tab.
        case manual

        /// The default activation (`.automatic`).
        public init() {
            self = .automatic
        }
    }

    /// State passed to `Tabs.renderTab` for each tab trigger (`headless::TabState`).
    public struct TabState: Sendable, Hashable {
        /// Zero-based index of the tab.
        public var index: Int
        /// Stable identifier of the tab.
        public var id: String
        /// Accessible label of the tab.
        public var label: String
        /// Whether this tab is currently selected.
        public var selected: Bool
        /// Whether this tab is disabled.
        public var disabled: Bool

        public init(index: Int, id: String, label: String, selected: Bool, disabled: Bool) {
            self.index = index
            self.id = id
            self.label = label
            self.selected = selected
            self.disabled = disabled
        }
    }

    /// One tab trigger and its associated panel inside `Tabs` (`headless::TabItem`).
    public struct TabItem<State> {
        fileprivate var id: String
        fileprivate var label: String
        fileprivate var disabledValue: Bool = false
        fileprivate var controlsKey: String?
        fileprivate var triggerEl: El<State>?
        fileprivate var panelEl: El<State>?

        /// Creates a tab item with stable `id` and accessible `label`.
        public init(_ id: String, _ label: String) {
            self.id = id
            self.label = label
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Disables the tab trigger so it cannot be focused or selected.
        public func disabled(_ disabled: Bool) -> Self { with { $0.disabledValue = disabled } }

        /// Accessible relationship to a panel managed by the caller.
        public func controls(_ key: String) -> Self { with { $0.controlsKey = key } }

        /// Custom visual `El` for this tab trigger (used when `Tabs.renderTab` is not set).
        public func trigger(_ trigger: El<State>) -> Self { with { $0.triggerEl = trigger } }

        /// Custom `El` rendered inside the active `tabpanel` when this tab is selected.
        public func panel(_ panel: El<State>) -> Self { with { $0.panelEl = panel } }
    }

    /// Composable headless tabs builder (`role="tablist"`, `role="tab"`, `role="tabpanel"`) with
    /// zero default visual chrome (`headless::Tabs`).
    public struct Tabs<State> {
        private var key: String
        private var labelText: String?
        private var orientationValue: Orientation = .horizontal
        private var activationValue: TabActivation = .automatic
        private var selectedIndex: Int? = 0
        private var exactSelection = false
        private var wrapValue: Bool = true
        private var tabsValue: [TabItem<State>] = []
        private var tablistEl: El<State>?
        private var renderTabFn: ((TabState) -> El<State>)?
        private var onSelectFn: ((inout State, Int, String, inout Tx) -> Void)?

        /// Creates a horizontal headless tabs group keyed `key` with `.automatic` activation.
        public init(_ key: String) {
            self.key = key
        }

        private func with(_ f: (inout Self) -> Void) -> Self {
            var copy = self
            f(&copy)
            return copy
        }

        /// Accessible name for the `tablist`.
        public func label(_ label: String) -> Self { with { $0.labelText = kitNonblank(label) } }

        /// Layout and arrow-key orientation (default `.horizontal`).
        public func orientation(_ orientation: Orientation) -> Self { with { $0.orientationValue = orientation } }

        /// Sets `.automatic` (default) or `.manual` activation.
        public func activation(_ activation: TabActivation) -> Self { with { $0.activationValue = activation } }

        /// Zero-based index of the currently selected tab.
        public func selected(_ index: Int) -> Self {
            with { $0.selectedIndex = index; $0.exactSelection = false }
        }

        /// Preserve an exact selection, including a disabled tab or no selection.
        public func selectedOpt(_ index: Int?) -> Self {
            with { $0.selectedIndex = index; $0.exactSelection = true }
        }

        /// Whether arrow navigation wraps around the ends (default `true`).
        public func wrap(_ wrap: Bool) -> Self { with { $0.wrapValue = wrap } }

        /// Appends one `TabItem`.
        public func tab(_ tab: TabItem<State>) -> Self { with { $0.tabsValue.append(tab) } }

        /// Appends multiple `TabItem`s.
        public func tabs(_ tabs: [TabItem<State>]) -> Self { with { $0.tabsValue.append(contentsOf: tabs) } }

        /// Supplies a custom container `El` for the `tablist` (defaults to unstyled `row()` for
        /// horizontal or `col()` for vertical).
        public func tablist(_ tablist: El<State>) -> Self { with { $0.tablistEl = tablist } }

        /// Render-prop slot invoked for every tab trigger with its `TabState`.
        public func renderTab(_ render: @escaping (TabState) -> El<State>) -> Self { with { $0.renderTabFn = render } }

        /// Called when the user selects an enabled tab (by click, arrow in `.automatic` mode, or
        /// `Enter`/`Space` in `.manual` mode).
        public func onSelect(_ f: @escaping (inout State, Int, String) -> Void) -> Self {
            onSelectTx { s, i, id, _ in f(&s, i, id) }
        }

        /// `onSelect` with `Tx`.
        public func onSelectTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self {
            with { $0.onSelectFn = f }
        }

        /// Builds the `tablist` and active `tabpanel` separately so callers can arrange them in
        /// any layout.
        public func buildParts() -> (tablist: El<State>, panel: El<State>?) { buildInner(emitPanels: true) }

        /// Build only the tab list. Panel relationships are emitted only for
        /// triggers with an explicitly supplied controls key.
        public func buildTablist() -> El<State> { buildInner(emitPanels: false).tablist }

        public func onSelectHandler(_ handler: ItemHandler) -> Self { onSelectTx(handler.call) }

        private func buildInner(emitPanels: Bool) -> (tablist: El<State>, panel: El<State>?) {
            let count = tabsValue.count
            let selected = exactSelection
                ? selectedIndex.flatMap { tabsValue.indices.contains($0) ? $0 : nil }
                : selectTabIndex(count: count, requested: selectedIndex) { tabsValue[$0].disabledValue }
            var list = TabNavigation.list(tablistEl, key: key, orientation: orientationValue, label: labelText)
            var meta: [TabNavigation] = []
            var activePanel: El<State>?
            for (i, tab) in tabsValue.enumerated() {
                let isSelected = selected == i
                let visual: El<State> = renderTabFn.map {
                    $0(TabState(index: i, id: tab.id, label: tab.label, selected: isSelected, disabled: tab.disabledValue))
                } ?? tab.triggerEl ?? el()
                let tabKey = visual.keyId ?? "\(key)-tab-\(i)"
                let panelKey = emitPanels ? "\(key)-panel-\(i)" : nil
                var trigger = ariaTab(visual.key(tabKey), index: i, count: count, selected: isSelected,
                    focusable: !tab.disabledValue).checked(isSelected).disabled(tab.disabledValue)
                if !tab.label.isEmpty { trigger = trigger.label(tab.label) }
                if let controls = tab.controlsKey.map(kitNonblank) ?? panelKey { trigger = trigger.controls(controls) }
                if !tab.disabledValue {
                    trigger = trigger.pressOnReturn()
                    if let onSelect = onSelectFn {
                        let id = tab.id
                        trigger = trigger.chainOnPress { s, tx in onSelect(&s, i, id, &tx) }
                    }
                }
                if onSelectFn != nil {
                    meta.append(TabNavigation(id: tab.id, key: tabKey, label: tab.label, disabled: tab.disabledValue, pinned: false))
                }
                list = list.child(trigger)
                if isSelected, let panelKey {
                    var panel = (tab.panelEl ?? el()).key(panelKey)
                        .role(.tabPanel).labelledBy(tabKey)
                    if !tab.label.isEmpty { panel = panel.label(tab.label) }
                    activePanel = panel
                }
            }
            if let onSelect = onSelectFn {
                let orientation = orientationValue
                let wrap = wrapValue
                let activation = activationValue
                list = list.onKey { [meta] state, event, tx in
                    let focused = tx.focused().flatMap { key in meta.firstIndex { $0.key == key } } ?? selected
                    return TabNavigation.step(meta, focused: focused, axis: orientation == .horizontal ? .horizontal : .vertical, wrap: wrap,
                        activation: activation, consumeCrossAxis: true, select: onSelect,
                        state: &state, event: event, tx: &tx)
                }
            }
            return (list, activePanel)
        }

        /// Builds an unstyled container stacking the `tablist` and active `tabpanel` (`col()` for
        /// horizontal tabs, `row()` for vertical tabs).
        public func build() -> El<State> {
            let (list, panel) = buildParts()
            var root: El<State> = (orientationValue == .horizontal ? col() : row()).key(key).child(list)
            if let panel { root = root.child(panel) }
            return root
        }
    }
}
