import Rune

extension Headless {
    /// The interaction model and accessibility roles for a segmented control.
    public enum SegmentedMode: Sendable, Hashable {
        case radio, tabs, toggle
        public init() { self = .radio }
    }

    /// Metadata for a custom radio or segment visual. The flags include group overrides.
    public struct ChoiceItemState: Sendable, Hashable {
        public var index: Int
        public var id: String
        public var label: String
        public var description: String?
        public var selected: Bool
        public var disabled: Bool

        public var checked: Bool {
            get { selected }
            set { selected = newValue }
        }

        public init(index: Int, id: String, label: String, description: String? = nil, selected: Bool, disabled: Bool) {
            self.index = index
            self.id = id
            self.label = label
            self.description = description
            self.selected = selected
            self.disabled = disabled
        }

        public init(index: Int, id: String, label: String, description: String? = nil, checked: Bool, disabled: Bool) {
            self.init(index: index, id: id, label: label, description: description, selected: checked, disabled: disabled)
        }
    }

    public enum RadioKind {}
    public enum SegmentKind {}
    public typealias RadioItemState = ChoiceItemState
    public typealias SegmentedItemState = ChoiceItemState
    public typealias RadioItem<State> = ChoiceItem<State, RadioKind>
    public typealias SegmentedItem<State> = ChoiceItem<State, SegmentKind>
    public typealias RadioGroup<State> = ChoiceGroup<State, RadioKind>
    public typealias Segmented<State> = ChoiceGroup<State, SegmentKind>

    /// Shared choice metadata. Use RadioItem or SegmentedItem to match the host group.
    public struct ChoiceItem<State, Kind> {
        public let id: String
        public let label: String
        public private(set) var isDisabled = false
        fileprivate var selectedFlag = false
        fileprivate var returnActivates = true
        fileprivate var descriptionText: String?
        fileprivate var controlKey: String?
        fileprivate var shortcutText: String?
        fileprivate var customVisual: El<State>?
        fileprivate var acts = Acts<State>()

        public init(_ id: String, _ label: String) {
            self.id = id
            self.label = label
        }

        fileprivate func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func description(_ value: String) -> Self { with { $0.descriptionText = value } }
        public func controls(_ key: String) -> Self { with { $0.controlKey = key } }
        public func shortcut(_ text: String) -> Self { with { $0.shortcutText = kitNonblank(text) } }
        public func disabled(_ value: Bool = true) -> Self { with { $0.isDisabled = value } }
        public func pressOnReturn(_ value: Bool = true) -> Self { with { $0.returnActivates = value } }
        public func visual(_ value: El<State>) -> Self { with { $0.customVisual = value } }
        public func onSelect(_ f: @escaping (inout State) -> Void) -> Self { with { $0.acts.press(f) } }
        public func onSelectTx(_ f: @escaping (inout State, inout Tx) -> Void) -> Self { with { $0.acts.pressTx(f) } }
        public func onSelectTxAny(_ f: @escaping (inout Tx) -> Void) -> Self { with { $0.acts.pressTxAny(f) } }
        public func onSelectHandler(_ handler: TxHandler) -> Self { with { $0.acts.pressHandler(handler) } }
        public func withActs(_ acts: Acts<State>) -> Self { with { $0.acts = acts } }

        fileprivate func decorate(_ visual: El<State>, disabled: Bool, tab: Bool = false) -> El<State> {
            var node = visual
            if !tab, let label = kitNonblank(label) { node = node.label(label) }
            if let descriptionText { node = node.description(descriptionText) }
            if let shortcutText {
                let hint = formatActionShortcut(shortcutText)
                if !hint.isEmpty { node = node.shortcutHint(hint) }
            }
            if !tab, let controlKey, let key = kitNonblank(controlKey) { node = node.controls(key) }
            return acts.apply(node, enabled: !disabled)
        }

        fileprivate func wireRadio(
            _ visual: El<State>, checked: Bool, disabled: Bool, allowReturn: Bool
        ) -> El<State> {
            var node = visual.role(.radio).checked(checked).focusSelected(checked)
                .focusable(!disabled).disabled(disabled)
            if !disabled && allowReturn && returnActivates { node = node.pressOnReturn() }
            return decorate(node, disabled: disabled)
        }
    }

    /// Composes controlled radio, tab or toggle visuals and handles their keyboard navigation.
    public struct ChoiceGroup<State, Kind> {
        private enum Selection {
            case flags, index(Int?), id(String?)
        }

        private let key: String
        private var name: String?
        private var descriptionText: String?
        private var direction: Orientation?
        private var navigationAxis: RovingAxis?
        private var selection = Selection.flags
        private var wraps = true
        private var isDisabled = false
        private var returnActivates = true
        private var choices: [ChoiceItem<State, Kind>] = []
        private var outer: El<State>?
        fileprivate var inner: El<State>?
        fileprivate var mode = SegmentedMode.radio
        fileprivate var tabActivation = TabActivation.automatic
        private var renderer: ((ChoiceItemState) -> El<State>)?
        private var select: ((inout State, Int, String, inout Tx) -> Void)?

        public init(_ key: String) {
            self.key = key
        }

        fileprivate func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func label(_ value: String) -> Self { with { $0.name = kitNonblank(value) } }
        public func description(_ value: String) -> Self { with { $0.descriptionText = value } }
        public func orientation(_ value: Orientation) -> Self { with { $0.direction = value } }
        public func axis(_ value: RovingAxis) -> Self { with { $0.navigationAxis = value } }
        public func wrap(_ value: Bool) -> Self { with { $0.wraps = value } }
        public func disabled(_ value: Bool = true) -> Self { with { $0.isDisabled = value } }
        public func pressOnReturn(_ value: Bool = true) -> Self { with { $0.returnActivates = value } }
        public func selected(_ index: Int) -> Self { selectedOpt(index) }
        /// A nil or out-of-range index clears selection, overriding item flags.
        public func selectedOpt(_ index: Int?) -> Self { with { $0.selection = .index(index) } }
        public func selectedID(_ id: String?) -> Self { with { $0.selection = .id(id) } }
        public func selectedId(_ id: String?) -> Self { selectedID(id) }
        public func item(_ item: ChoiceItem<State, Kind>) -> Self { with { $0.choices.append(item) } }
        public func items(_ items: some Sequence<ChoiceItem<State, Kind>>) -> Self { with { $0.choices.append(contentsOf: items) } }
        public func container(_ visual: El<State>) -> Self { with { $0.outer = visual } }
        public func renderItem(_ render: @escaping (ChoiceItemState) -> El<State>) -> Self { with { $0.renderer = render } }
        public func onSelect(_ f: @escaping (inout State, Int, String) -> Void) -> Self {
            onSelectTx { state, index, id, _ in f(&state, index, id) }
        }
        public func onSelectTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self { with { $0.select = f } }
        public func onSelectHandler(_ handler: ItemHandler) -> Self { onSelectTx(handler.call) }

        private func selectedIndex() -> Int? {
            switch selection {
            case .flags: return choices.firstIndex(where: \.selectedFlag)
            case .index(let index): return index.flatMap { choices.indices.contains($0) ? $0 : nil }
            case .id(let id):
                guard let id else { return nil }
                return choices.firstIndex { $0.id.utf8.elementsEqual(id.utf8) }
            }
        }

        private func container(defaultHorizontal: Bool) -> El<State> {
            let horizontal = direction.map { $0 == .horizontal } ?? defaultHorizontal
            var root = outer ?? (horizontal ? row() : col())
            if root.keyId == nil && !key.isEmpty { root = root.key(key) }
            if let descriptionText { root = root.description(descriptionText) }
            return root
        }

        private func resolve(
            index: Int, selected: Int?, assignKey: Bool, tab: Bool = false
        ) -> (El<State>, ChoiceItemState) {
            let choice = choices[index]
            let active: Bool
            if case .flags = selection, !tab { active = choice.selectedFlag }
            else { active = selected == index }
            let status = ChoiceItemState(index: index, id: choice.id, label: choice.label,
                description: choice.descriptionText, selected: active, disabled: isDisabled || choice.isDisabled)
            var visual = renderer?(status) ?? choice.customVisual ?? el()
            if visual.keyId == nil && (!key.isEmpty || assignKey) {
                visual = visual.key(key.isEmpty ? "item-\(index)" : "\(key)-item-\(index)")
            }
            return (visual, status)
        }

        fileprivate func roving(segmented: Bool) -> El<State> {
            let toggle = mode == .toggle
            let selected = selectedIndex()
            var root = container(defaultHorizontal: segmented)
                .role(toggle ? .group : .radiogroup).focusGroup().disabled(isDisabled)
            if let direction { root = root.orientation(direction) }
            if let name { root = root.label(name) }
            let handlesKeys = !isDisabled && (select != nil || (toggle && !choices.isEmpty && !key.isEmpty))
            let resolved = choices.indices.map { resolve(index: $0, selected: selected, assignKey: handlesKeys) }
            let active: Int?
            if toggle {
                active = resolved.firstIndex { $0.1.selected && !$0.1.disabled }
                    ?? resolved.firstIndex { !$0.1.disabled }
            } else {
                active = selected
            }
            if handlesKeys {
                let axis = navigationAxis ?? (segmented ? (direction == .vertical ? .vertical : .horizontal) : .both)
                let meta = resolved.map { visual, entry in
                    TabNavigation(id: entry.id, key: visual.keyId ?? "", label: entry.label, disabled: entry.disabled, pinned: false)
                }
                root = root.onKey { [wraps, returnActivates, select] state, event, tx in
                    if (event.key == .enter && !returnActivates) || event.key == .pageUp || event.key == .pageDown {
                        return false
                    }
                    let focused = tx.focused().flatMap { key in meta.firstIndex { $0.key.utf8.elementsEqual(key.utf8) } }
                    return TabNavigation.step(meta, focused: focused ?? active, axis: axis, wrap: wraps,
                        activation: toggle ? .manual : .automatic, consumeCrossAxis: true, select: select,
                        state: &state, event: event, tx: &tx)
                }
            }
            let nodes = resolved.map { visual, entry -> El<State> in
                let index = entry.index, id = entry.id
                let choice = choices[index]
                var node: El<State>
                if toggle {
                    node = Toggle(entry.selected, visual).disabled(entry.disabled)
                        .pressOnReturn(returnActivates && choice.returnActivates).build()
                        .focusSelected(active == index)
                    node = choice.decorate(node, disabled: entry.disabled)
                } else {
                    node = choice.wireRadio(visual, checked: entry.selected, disabled: entry.disabled, allowReturn: returnActivates)
                }
                node = node.positionInSet(index + 1, size: resolved.count)
                if !entry.disabled, let select {
                    node = node.chainOnPress { state, tx in select(&state, index, id, &tx) }
                }
                return node
            }
            if let inner { return root.child(inner.children(nodes)) }
            return root.children(nodes)
        }

        fileprivate func buildTabs() -> El<State> {
            let selected = selectedIndex()
            let items = choices.indices.map { index in
                let (visual, status) = resolve(index: index, selected: selected, assignKey: false, tab: true)
                let choice = choices[index]
                let trigger = choice.decorate(visual, disabled: status.disabled, tab: true)
                    .itemSelected(status.selected)
                var tab = TabItem(status.id, kitNonblank(status.label) ?? "").disabled(status.disabled).trigger(trigger)
                if let key = choice.controlKey { tab = tab.controls(key) }
                return tab
            }
            var tabs = Tabs<State>(key).orientation(direction ?? .horizontal).activation(tabActivation)
                .selectedOpt(selected).wrap(wraps).tablist(container(defaultHorizontal: true)).tabs(items)
            if let name { tabs = tabs.label(name) }
            if !isDisabled, let select { tabs = tabs.onSelectTx(select) }
            let list = tabs.buildTablist()
            return isDisabled ? list.disabled(true) : list
        }
    }
}

public extension Headless.ChoiceItem where Kind == Headless.RadioKind {
    var isChecked: Bool { selectedFlag }
    func checked(_ value: Bool) -> Self { with { $0.selectedFlag = value } }
    func build() -> El<State> {
        wireRadio(customVisual ?? el(), checked: selectedFlag, disabled: isDisabled, allowReturn: true)
    }
}

public extension Headless.ChoiceItem where Kind == Headless.SegmentKind {
    var isSelected: Bool { selectedFlag }
    func selected(_ value: Bool) -> Self { with { $0.selectedFlag = value } }
}

public extension Headless.ChoiceGroup where Kind == Headless.RadioKind {
    func itemsContainer(_ node: El<State>) -> Self { with { $0.inner = node } }
    func build() -> El<State> { roving(segmented: false) }
}

public extension Headless.ChoiceGroup where Kind == Headless.SegmentKind {
    static func nextSelected(current: Int?, index: Int, allowEmpty: Bool) -> Int? {
        allowEmpty && current == index ? nil : index
    }

    func mode(_ mode: Headless.SegmentedMode) -> Self { with { $0.mode = mode } }
    func asTabs() -> Self { mode(.tabs) }
    func asToggle() -> Self { mode(.toggle) }
    func activation(_ value: Headless.TabActivation) -> Self { with { $0.tabActivation = value } }
    func build() -> El<State> { mode == .tabs ? buildTabs() : roving(segmented: true) }
}
