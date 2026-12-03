import Foundation
import Rune

// Port of `crates/rune-kit/src/headless/tabs.rs` (upstream `1dcbb2c30`): composable headless
// `Tabs` with WAI-ARIA `tablist` / `tab` / `tabpanel` roles, horizontal or vertical roving focus,
// automatic or manual activation, disabled-tab skipping, and custom caller-supplied visuals.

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
        private var selectedIndex: Int = 0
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
        public func selected(_ index: Int) -> Self { with { $0.selectedIndex = index } }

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
        public func buildParts() -> (tablist: El<State>, panel: El<State>?) {
            let tabs = tabsValue
            let count = tabs.count
            let selected: Int? = (selectedIndex >= 0 && selectedIndex < count && !tabs[selectedIndex].disabledValue)
                ? selectedIndex
                : tabs.firstIndex { !$0.disabledValue }

            var list: El<State> = tablistEl ?? (orientationValue == .horizontal ? row() : col())
            list = list
                .key("\(key)-tablist")
                .role(.tabList)
                .orientation(orientationValue)
                .focusGroup()
            if let labelText { list = list.label(labelText) }

            let meta: [(id: String, label: String, disabled: Bool)] = tabs.map { ($0.id, $0.label, $0.disabledValue) }

            if let onSelect = onSelectFn {
                let keyPrefix = key
                let axis: RovingAxis = orientationValue == .horizontal ? .horizontal : .vertical
                let wrap = wrapValue
                let activation = activationValue
                list = list.onKey { s, ev, tx in
                    let prefix = "\(keyPrefix)-tab-"
                    let focusedIdx = tx.focused().flatMap { k -> Int? in
                        guard k.hasPrefix(prefix) else { return nil }
                        return Int(k.dropFirst(prefix.count))
                    } ?? selected
                    var roving = RovingFocus()
                        .axis(axis)
                        .wrap(wrap)
                        .spaceActivates(true)
                        .typeAheadEnabled(false)
                        .active(focusedIdx)
                    switch roving.handleKey(
                        ev,
                        dir: tx.keyDirection(),
                        now: tx.clock,
                        len: meta.count,
                        labelAt: { meta[$0].label },
                        isDisabled: { meta[$0].disabled }
                    ) {
                    case .moved(let idx):
                        tx.focus("\(keyPrefix)-tab-\(idx)", focusVisible: true)
                        if activation == .automatic {
                            onSelect(&s, idx, meta[idx].id, &tx)
                        }
                        return true
                    case .activate(let idx):
                        onSelect(&s, idx, meta[idx].id, &tx)
                        return true
                    case .escape, .ignored:
                        return false
                    }
                }
            }

            var activePanel: El<State>? = nil
            for (i, tab) in tabs.enumerated() {
                let isSelected = selected == i
                let tabKey = "\(key)-tab-\(i)"
                let panelKey = "\(key)-panel-\(i)"
                let visual: El<State> = renderTabFn.map {
                    $0(TabState(index: i, id: tab.id, label: tab.label, selected: isSelected, disabled: tab.disabledValue))
                } ?? tab.triggerEl ?? el()

                var trigger = visual
                    .key(tabKey)
                    .role(.tab)
                    .label(tab.label)
                    .checked(isSelected)
                    .focusSelected(isSelected)
                    .positionInSet(i + 1, size: count)
                    .controls(panelKey)
                    .focusable(!tab.disabledValue)
                    .disabled(tab.disabledValue)
                if !tab.disabledValue {
                    trigger = trigger.pressOnReturn()
                    if let onSelect = onSelectFn {
                        let id = tab.id
                        let press: (inout State, inout Tx) -> Void = { s, tx in onSelect(&s, i, id, &tx) }
                        trigger = trigger.onClick(press)
                    }
                }
                list = list.child(trigger)

                if isSelected {
                    activePanel = (tab.panelEl ?? el())
                        .key(panelKey)
                        .role(Headless.elementRole("tabpanel"))
                        .labelledBy(tabKey)
                        .label(tab.label)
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
