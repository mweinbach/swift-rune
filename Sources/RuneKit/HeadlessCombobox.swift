import Rune

public extension Headless {
    typealias ComboboxOption = RuneKit.ComboboxItem
    typealias ComboboxOptionState = RuneKit.ComboboxOptionState
    typealias ComboboxPhase = RuneKit.ComboboxPhase
    typealias ComboboxState = RuneKit.ComboboxState
    typealias ComboboxEvent = RuneKit.ComboboxEvent
    typealias ComboboxEffect = RuneKit.ComboboxEffect
    typealias ComboboxFilter = RuneKit.ComboboxFilter
    typealias ComboboxKeyOutcome = RuneKit.ComboboxKeyOutcome
    typealias ComboboxSearchKeyConfig = RuneKit.ComboboxSearchKeyConfig
    typealias ComboboxSearchKeyOutcome = RuneKit.ComboboxSearchKeyOutcome
    typealias ComboboxFilterFn = RuneKit.ComboboxFilterFn

    /// Field and action storage are erased. The owner parameter only carries
    /// the Swift type of the elements used in the visual slots.
    typealias ErasedCombobox<State> = Combobox<State>

    /// An editable search popup with independent selection, input focus and
    /// active-descendant highlight. Choice callbacks observe a closed popup.
    struct Combobox<State> {
        private let key: String
        private let snapshot: ComboboxState
        private let options: [ComboboxOption]
        private let lens: Lens<ComboboxState>
        private var filter = ComboboxFilter.builtIn
        private var current: String?
        private var currentLabel: String?
        private var label: String?
        private var placeholder = ""
        private var searchLabel: String?
        private var page = 6
        private var floating = FloatingPlacement(.bottomStart)
        private var disabled = false
        private var wheelOutside = false
        private var popup: HasPopup? = .listbox
        private var controls = true
        private var wireTriggerRole = true
        private var trigger: El<State>?
        private var searchInput: El<State>?
        private var surface: El<State>?
        private var list: El<State>?
        private var render: ((ComboboxOptionState) -> El<State>)?
        private var empty: El<State>?
        private var footer: El<State>?
        private var choose: StrHandler?
        private var remove: StrHandler?
        private var selection = ComboboxSelection()
        private var change: StrHandler?

        public init(
            _ key: String, state: ComboboxState, options: [ComboboxOption],
            access: WritableKeyPath<State, ComboboxState>
        ) {
            self.init(key, state: state, options: options, lens: Lens(access))
        }

        public init(
            _ key: String, state: ComboboxState, options: [ComboboxOption], lens: Lens<ComboboxState>
        ) {
            self.key = key
            snapshot = state
            self.options = options
            self.lens = lens
        }

        private func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func intoErased() -> ErasedCombobox<State> { self }
        public func label(_ label: String) -> Self { with { $0.label = label } }
        public func placeholder(_ placeholder: String) -> Self { with { $0.placeholder = placeholder } }
        public func searchLabel(_ label: String) -> Self { with { $0.searchLabel = label } }
        public func multiple(_ enabled: Bool = true) -> Self { with { $0.selection.multiple = enabled } }
        public func closeOnChoose(_ close: Bool) -> Self { with { $0.selection.closeOnChoose = close } }
        public func selected(_ ids: some Sequence<String>) -> Self { with { $0.selection.setIDs(ids) } }
        public func selectedLabels(_ labels: some Sequence<String>) -> Self {
            with { $0.selection.labels = Array(labels) }
        }
        public func current(_ id: String?) -> Self { with { $0.current = id } }
        public func currentLabel(_ label: String?) -> Self { with { $0.currentLabel = label } }
        public func disabled(_ flag: Bool = true) -> Self { with { $0.disabled = flag } }
        public func externalFilter(_ enabled: Bool = true) -> Self { filterMode(enabled ? .external : .builtIn) }
        public func filter(_ include: @escaping (ComboboxOption, String) -> Bool) -> Self {
            filterMode(.predicate(include))
        }
        public func filterWith(_ rank: @escaping ComboboxFilterFn) -> Self { filterMode(.custom(rank)) }
        public func filterMode(_ filter: ComboboxFilter) -> Self { with { $0.filter = filter } }
        public func pageSize(_ rows: Int) -> Self { with { $0.page = max(1, rows) } }
        public func placement(_ placement: Placement) -> Self {
            with { $0.floating = $0.floating.preferring(placement) }
        }

        /// Keep the floating surface in the named pane. An empty or missing key uses the window.
        public func boundary(_ key: String) -> Self { with { $0.floating = $0.floating.boundary(key) } }
        public func gap(_ points: Float) -> Self { with { $0.floating = $0.floating.gap(points) } }
        public func floating(_ floating: FloatingPlacement) -> Self { with { $0.floating = floating } }
        public func modalWheelOutside(_ flag: Bool) -> Self { with { $0.wheelOutside = flag } }
        public func hasPopup(_ popup: HasPopup?) -> Self { with { $0.popup = popup } }
        public func controls(_ enabled: Bool) -> Self { with { $0.controls = enabled } }
        public func wireTriggerRole(_ enabled: Bool) -> Self { with { $0.wireTriggerRole = enabled } }
        public func trigger(_ node: El<State>) -> Self { with { $0.trigger = node } }
        public func searchInput(_ node: El<State>) -> Self { with { $0.searchInput = node } }
        public func surface(_ node: El<State>) -> Self { with { $0.surface = node } }
        public func listContainer(_ node: El<State>) -> Self { with { $0.list = node } }
        public func renderOption(_ draw: @escaping (ComboboxOptionState) -> El<State>) -> Self {
            with { $0.render = draw }
        }
        public func emptyContent(_ node: El<State>) -> Self { with { $0.empty = node } }
        public func footer(_ node: El<State>) -> Self { with { $0.footer = node } }
        public func onChoose(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onChooseHandler(StrHandler(action))
        }
        public func onChooseHandler(_ action: StrHandler) -> Self { with { $0.choose = action } }
        public func onRemove(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onRemoveHandler(StrHandler(action))
        }
        public func onRemoveHandler(_ action: StrHandler) -> Self { with { $0.remove = action } }
        public func onSearchChange(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onSearchChangeHandler(StrHandler(action))
        }
        public func onSearchChangeHandler(_ action: StrHandler) -> Self { with { $0.change = action } }

        private var name: String { label ?? placeholder }
        private var isOpen: Bool { snapshot.isOpen && !disabled }

        private func makeDefaultTrigger(value: String?) -> El<State> {
            var node: El<State> = row().key("\(key)-value-trigger")
            guard selection.multiple else { return node.child(text(value ?? placeholder).a11yHidden()) }
            node = node.flexWrap()
            guard !selection.ids.isEmpty else { return node.child(text(placeholder).a11yHidden()) }
            let callback = remove ?? choose
            for (id, label) in resolveComboboxSelectedLabels(
                options, selected: selection.ids, explicitLabels: selection.labels
            ) {
                var button: El<State> = row().key(comboboxChipRemoveKey(key, id)).role(.button)
                    .label("Remove \(label)").disabled(disabled).focusable(!disabled)
                    .child(text("×").a11yHidden())
                if !disabled {
                    button = button.onPress(TxHandler.fromErased { state, tx in callback?.call(&state, id, &tx) })
                }
                node = node.child(row().key(comboboxChipKey(key, id)).child(text(label).a11yHidden()).child(button))
            }
            return node
        }

        private func makeTrigger() -> El<State> {
            let value = selection.multiple
                ? resolveComboboxMultiTriggerValue(
                    options, selected: selection.ids, explicitLabels: selection.labels, explicit: currentLabel
                )
                : resolveComboboxTriggerLabel(options, current: current, explicit: currentLabel)
            var node = trigger ?? makeDefaultTrigger(value: value)
            if wireTriggerRole {
                node = node.role(.combobox).label(name).disabled(disabled).focusable(!disabled)
                if let value { node = node.a11yValue(value) }
            }
            node = node.expanded(isOpen)
            if let popup { node = node.hasPopup(popup) }
            if isOpen && controls { node = node.controls(contentKey(key)) }
            if !disabled {
                let current = selection.multiple ? selection.ids.first : current
                let (lens, key, change) = (lens, key, change)
                node = node.onPress(TxHandler.fromErased { state, tx in
                    let cleared = lens.call(&state) { toggleCombobox(&$0, current: current, key: key, tx: &tx) }
                    if cleared { change?.call(&state, "", &tx) }
                })
            }
            return node
        }

        private func field(listKey: String, active: Int?) -> El<State> {
            let (lens, options, filter, key, page) = (lens, options, filter, key, page)
            let (change, choose, remove, config) = (change, choose, remove ?? choose, selection.config)
            let access: EditAccessor<State> = editAccess(
                get: { lens.value($0).search },
                set: { state, edit in lens.update(&state) { $0.search = edit } }
            )
            var field = searchInput ?? Rune.textInput(key: "search", access)
                .singleLine().font(TextStyle(size: 14, weight: 400)).wFull().minH(18)
            field = field.onEdit(access).label(comboboxSearchLabel(name, custom: searchLabel))
                .autoComplete(.list).controls(listKey).autofocus(true)
            if let active { field = field.activeDescendant(comboboxOptionKey(key, options[active].id)) }
            return field.onInputChangeHandler(.fromErased { state, tx in
                let query = lens.call(&state) { combo -> String in
                    onComboboxSearchChange(&combo, options: options, filter: filter, key: key, tx: &tx)
                    return combo.search.text
                }
                change?.call(&state, query, &tx)
            }).onInputKeyHandler(.fromErased { state, event, tx in
                let outcome = lens.call(&state) { combo in
                    handleComboboxSearchKeyWith(
                        &combo, options: options, filter: filter, key: key, page: page, event: event, tx: &tx,
                        config: config
                    )
                }
                switch outcome {
                case .ignored: return false
                case .handled: return true
                case .removeLast(let id):
                    remove?.call(&state, id, &tx)
                    return true
                case .choose(let id):
                    choose?.call(&state, id, &tx)
                    return true
                }
            })
        }

        private func optionRow(_ index: Int, choices: [Int], active: Int?) -> El<State> {
            let original = choices[index]
            let option = options[original]
            let selected = selection.multiple ? selection.ids.contains(option.id) : current == option.id
            let visual = render?(ComboboxOptionState(
                index: index, optionIndex: original, option: option, active: active == original, selected: selected
            )) ?? row().child(text(option.label).a11yHidden())
            let item = ListboxItem<State>(option.id, option.label).description(option.detail)
                .disabled(option.disabled).selected(selected).visual(visual)
            let virtual = selection.multiple
                ? item.buildVirtualOptionSelected(index, count: choices.count, active: active == original)
                : item.buildVirtualOption(index, count: choices.count, active: active == original)
            let close = selection.config.closeOnChoose
            let node = virtual.key(comboboxOptionKey(key, option.id))
                .focusable(false).preserveFocusOnPress()
            guard !option.disabled else { return node }
            let (lens, options, choose, id) = (lens, options, choose, option.id)
            return node.onHover { state, inside, _ in
                guard inside else { return }
                lens.update(&state) {
                    onComboboxOptionHover(&$0, options: options, choices: choices, visibleIndex: index)
                }
            }.onPress(TxHandler.fromErased { state, tx in
                if close { lens.call(&state) { $0.close() } }
                choose?.call(&state, id, &tx)
            })
        }

        private func makePopover(trigger: El<State>?) -> Popover<State> {
            let choices = filter.apply(options, query: snapshot.search.text)
            let active = snapshot.activeIndex(in: options, filtered: choices)
            let listKey = "\(key)-listbox"
            var container = (list ?? col()).key(listKey).role(.listbox).preserveFocusOnPress()
            if selection.multiple { container = container.multiselectable(true) }
            if let name = kitNonblank(name) { container = container.label(name) }
            if choices.isEmpty, let empty { container = container.child(empty) }
            for index in choices.indices { container = container.child(optionRow(index, choices: choices, active: active)) }
            var panel = (surface ?? col()).child(dialogFocusShield())
                .child(field(listKey: listKey, active: active)).child(container)
            if let footer { panel = panel.child(footer) }
            let lens = lens
            var result = Popover<State>(key).open(true).floating(floating).role("dialog")
                .hasPopup(popup).controls(controls).modal(false).modalWheelOutside(wheelOutside)
                .focusReturn(true).onCloseHandler(.fromErased { state, _ in lens.call(&state) { $0.close() } })
                .content(panel)
            if let name = kitNonblank(name) { result = result.label(name) }
            if let trigger { result = result.trigger(trigger) }
            return result
        }

        public func buildTrigger() -> El<State> { anchorTrigger(triggerKey(key), makeTrigger()) }
        public func buildOverlay(_ layer: inout [El<State>]) {
            if isOpen { _ = makePopover(trigger: nil).build(layer: &layer) }
        }
        public func buildOverlay(layer: inout [El<State>]) { buildOverlay(&layer) }
        public func build(_ layer: inout [El<State>]) -> El<State> {
            if isOpen { return makePopover(trigger: makeTrigger()).build(layer: &layer) }
            return buildTrigger()
        }
        public func build(layer: inout [El<State>]) -> El<State> { build(&layer) }
    }
}
