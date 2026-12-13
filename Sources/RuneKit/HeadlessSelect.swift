import Rune

public enum SelectPhase: Sendable, Hashable { case closed, open }
public enum SelectEvent: Sendable, Hashable { case open, close, toggle }

/// A select owns only its disclosure state. The selected value stays with
/// the application so an observer can validate or transform each choice.
public struct SelectState: Sendable, Hashable {
    public private(set) var phase: SelectPhase
    public var isOpen: Bool { phase == .open }

    public init(open: Bool = false) { phase = open ? .open : .closed }
    public static func withOpen(_ open: Bool) -> Self { Self(open: open) }

    public mutating func open() { step(.open) }
    public mutating func close() { step(.close) }
    public mutating func toggle() { step(.toggle) }
    public mutating func step(_ event: SelectEvent) {
        switch event {
        case .open: phase = .open
        case .close: phase = .closed
        case .toggle: phase = isOpen ? .closed : .open
        }
    }
}

/// Stable option identity is independent of its localized display label.
public struct SelectOption: Sendable, Hashable {
    public let id: String
    public let label: String
    public private(set) var groupLabel: String?
    public private(set) var detailText: String?
    public private(set) var isDisabled = false

    public init(_ id: String, _ label: String) { self.id = id; self.label = label }
    public init(id: String, label: String) { self.init(id, label) }
    public func group(_ group: String) -> Self { var item = self; item.groupLabel = kitNonblank(group); return item }
    public func detail(_ detail: String) -> Self { var item = self; item.detailText = kitNonblank(detail); return item }
    public func disabled(_ flag: Bool = true) -> Self { var item = self; item.isDisabled = flag; return item }
}

public struct SelectOptionState: Sendable, Hashable {
    public let index: Int
    public let id: String
    public let label: String
    public let group: String?
    public let detail: String?
    public let selected: Bool
    public let highlighted: Bool
    public let disabled: Bool
    public let afterGroupHeader: Bool
}

public func selectOptionKey(_ key: String, _ id: String) -> String { "\(key)-option-\(id)" }

/// Steps without wrapping. With no current value, start at the corresponding
/// end of the list. Disabled entries never become the result.
public func stepSelectOption(
    _ options: [(String, Bool)], current: String?, down: Bool
) -> String? {
    let index = current.flatMap { id in options.firstIndex { $0.0 == id } }
    var next = index ?? (down ? -1 : options.count)
    while true {
        next += down ? 1 : -1
        guard options.indices.contains(next) else { return nil }
        if !options[next].1 { return options[next].0 }
    }
}

public extension Headless {
    typealias SelectOption = RuneKit.SelectOption
    typealias SelectOptionState = RuneKit.SelectOptionState
    typealias SelectPhase = RuneKit.SelectPhase
    typealias SelectEvent = RuneKit.SelectEvent
    typealias SelectState = RuneKit.SelectState

    /// A custom select. The trigger and listbox may be built together or
    /// separately so the portal can live outside an ancestor clip or memo.
    struct Select<State> {
        public let key: String
        public private(set) var isOpen = false
        public private(set) var isDisabled = false
        public private(set) var placeholderText = ""
        public var accessibleName: String { label ?? placeholderText }

        private var options: [SelectOption] = []
        private var details: [String?] = []
        private var current: String?
        private var currentLabel: String?
        private var matchCurrentByID = true
        private var highlighted: String?
        private var label: String?
        private var lens: Lens<SelectState>?
        private var stepClosed = false
        private var hasPopup = true
        private var indexKeys = false
        private var emitActive = true
        private var floating = FloatingPlacement(.bottomStart)
        private var wheelOutside = false
        private var trigger: El<State>?
        private var surface: El<State>?
        private var rows: El<State>?
        private var wrapRows: ((El<State>) -> El<State>)?
        private var wrapAnchored: ((El<State>) -> El<State>)?
        private var renderOption: ((SelectOptionState) -> El<State>)?
        private var renderGroup: ((Int, String) -> El<State>)?
        private var toggle: TxHandler?
        private var close: TxHandler?
        private var dismiss: Dismiss<State>?
        private var choose: StrHandler?

        public init(_ key: String) { self.key = key }

        private func with(_ update: (inout Self) -> Void) -> Self {
            var copy = self
            update(&copy)
            return copy
        }

        public func option(_ option: SelectOption) -> Self { with { $0.options.append(option) } }
        public func options(_ items: some Sequence<SelectOption>) -> Self { with { $0.options.append(contentsOf: items) } }
        public func details(_ values: [String?]) -> Self { with { $0.details = values } }
        public func current(_ id: String?) -> Self { with { $0.current = id } }
        public func currentLabel(_ label: String?) -> Self { with { $0.currentLabel = label } }
        public func matchCurrentByID(_ enabled: Bool) -> Self { with { $0.matchCurrentByID = enabled } }
        public func highlighted(_ id: String?) -> Self { with { $0.highlighted = id } }
        public func label(_ label: String) -> Self { with { $0.label = label } }
        public func placeholder(_ text: String) -> Self { with { $0.placeholderText = text } }
        public func open(_ open: Bool = true) -> Self { with { $0.isOpen = open; $0.lens = nil } }
        public func openState(_ state: SelectState, _ key: WritableKeyPath<State, SelectState>) -> Self {
            openStateLens(state, Lens(key))
        }
        public func openStateLens(_ state: SelectState, _ lens: Lens<SelectState>) -> Self {
            with { $0.isOpen = state.isOpen; $0.lens = lens }
        }
        public func disabled(_ flag: Bool = true) -> Self { with { $0.isDisabled = flag } }
        public func stepClosed(_ enabled: Bool = true) -> Self { with { $0.stepClosed = enabled } }
        public func hasPopup(_ flag: Bool) -> Self { with { $0.hasPopup = flag } }
        public func keyOptionsByIndex(_ enabled: Bool = true) -> Self { with { $0.indexKeys = enabled } }
        public func emitActiveDescendant(_ enabled: Bool) -> Self { with { $0.emitActive = enabled } }
        public func modalWheelOutside(_ flag: Bool) -> Self { with { $0.wheelOutside = flag } }
        public func placement(_ placement: Placement) -> Self {
            with { $0.floating = $0.floating.preferring(placement) }
        }

        /// Keep the floating surface in the named pane. An empty or missing key uses the window.
        public func boundary(_ key: String) -> Self { with { $0.floating = $0.floating.boundary(key) } }
        public func gap(_ points: Float) -> Self { with { $0.floating = $0.floating.gap(points) } }
        public func floating(_ value: FloatingPlacement) -> Self { with { $0.floating = value } }
        public func trigger(_ node: El<State>) -> Self { with { $0.trigger = node } }
        public func surface(_ node: El<State>) -> Self { with { $0.surface = node } }
        public func rowsContainer(_ node: El<State>) -> Self { with { $0.rows = node } }
        public func wrapRows(_ wrap: @escaping (El<State>) -> El<State>) -> Self { with { $0.wrapRows = wrap } }
        public func wrapAnchored(_ wrap: @escaping (El<State>) -> El<State>) -> Self { with { $0.wrapAnchored = wrap } }
        public func renderOption(_ render: @escaping (SelectOptionState) -> El<State>) -> Self {
            with { $0.renderOption = render }
        }
        public func renderGroup(_ render: @escaping (Int, String) -> El<State>) -> Self {
            with { $0.renderGroup = render }
        }
        public func onToggle(_ action: @escaping (inout State) -> Void) -> Self { onToggleHandler(TxHandler(action)) }
        public func onToggleTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
            onToggleHandler(TxHandler(action))
        }
        public func onToggleHandler(_ handler: TxHandler) -> Self { with { $0.toggle = handler } }
        public func dismiss(_ dismiss: Dismiss<State>) -> Self { with { $0.dismiss = dismiss; $0.close = nil } }
        public func onClose(_ action: @escaping (inout State) -> Void) -> Self { onCloseHandler(TxHandler(action)) }
        public func onCloseTx(_ action: @escaping (inout State, inout Tx) -> Void) -> Self {
            onCloseHandler(TxHandler(action))
        }
        public func onCloseHandler(_ handler: TxHandler) -> Self { with { $0.close = handler; $0.dismiss = nil } }
        public func onChoose(_ action: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onChooseHandler(StrHandler(action))
        }
        public func onChooseHandler(_ handler: StrHandler) -> Self { with { $0.choose = handler } }

        public func resolveCurrentLabel() -> String? {
            if let currentLabel { return currentLabel }
            guard let current else { return nil }
            return matchCurrentByID ? options.first { $0.id == current }?.label : current
        }

        private func optionKey(_ index: Int) -> String {
            indexKeys ? "option\(index)" : selectOptionKey(key, options[index].id)
        }

        private func activeKey() -> String? {
            func enabled(_ id: String?) -> Int? {
                id.flatMap { id in options.firstIndex { $0.id == id && !$0.isDisabled } }
            }
            let active = enabled(highlighted) ?? enabled(current) ?? options.firstIndex { !$0.isDisabled }
            return active.map(optionKey)
        }

        private func composed(_ event: SelectEvent, handler: TxHandler?) -> TxHandler? {
            guard let lens else { return handler }
            return TxHandler.fromErased { state, tx in
                lens.call(&state) { $0.step(event) }
                handler?.call(&state, &tx)
            }
        }

        public func buildTrigger() -> El<State> {
            var node = (trigger ?? row()).key(triggerKey(key)).role(.combobox)
                .label(accessibleName).expanded(isOpen).disabled(isDisabled).focusable(!isDisabled)
            if let value = resolveCurrentLabel() { node = node.a11yValue(value) }
            if hasPopup { node = node.hasPopup(.listbox).controls(contentKey(key)) }
            guard !isDisabled else { return node }
            if let press = composed(.toggle, handler: toggle) { node = node.onPress(press) }
            if stepClosed && !isOpen, let choose {
                let items = options.map { ($0.id, $0.isDisabled) }
                let current = current
                node = node.onKey { state, event, tx in
                    guard event.mods == .none, event.key == .arrowDown || event.key == .arrowUp else { return false }
                    if let next = stepSelectOption(items, current: current, down: event.key == .arrowDown), next != current {
                        choose.call(&state, next, &tx)
                    }
                    return true
                }
            }
            return node
        }

        private func buildRows() -> El<State> {
            var container = rows ?? col().key("rows")
            var group: String?
            for (index, option) in options.enumerated() {
                var afterHeader = false
                if option.groupLabel != group {
                    group = option.groupLabel
                    if let group {
                        let header = renderGroup?(index, group) ?? row().key("group\(index)").child(text(group))
                        container = container.child(header)
                        afterHeader = true
                    }
                }
                let selected = current == option.id
                let detail = (index < details.count ? details[index] : nil) ?? option.detailText
                let visual = renderOption?(SelectOptionState(
                    index: index, id: option.id, label: option.label, group: group, detail: detail,
                    selected: selected, highlighted: !option.isDisabled && highlighted == option.id,
                    disabled: option.isDisabled, afterGroupHeader: afterHeader
                )) ?? row().child(text(option.label).a11yHidden())
                var item = ListboxItem<State>(option.id, option.label).disabled(option.isDisabled).visual(visual)
                if let detail { item = item.description(detail) }
                var node = item.buildVirtualOption(index, count: options.count, active: selected)
                    .key(optionKey(index)).focusable(!option.isDisabled)
                if !option.isDisabled, lens != nil || choose != nil {
                    let id = option.id
                    let lens = lens
                    let choose = choose
                    node = node.chainOnPress(TxHandler.fromErased { state, tx in
                        lens?.call(&state) { $0.close() }
                        choose?.call(&state, id, &tx)
                    })
                }
                container = container.child(node)
            }
            return wrapRows?(container) ?? container
        }

        public func buildOverlay(_ layer: inout [El<State>]) { buildOverlayWith(&layer) { $0 } }
        public func buildOverlay(layer: inout [El<State>]) { buildOverlay(&layer) }
        public func buildOverlayWith(
            _ layer: inout [El<State>], _ wrap: (El<State>) -> El<State>
        ) {
            guard isOpen, !isDisabled else { return }
            var panel = (surface ?? col()).label(accessibleName).focusGroup()
            if emitActive, let active = activeKey() { panel = panel.activeDescendant(active) }
            panel = panel.child(wrap(buildRows()))
            var popover = Popover<State>(key).open(true).floating(floating).role("listbox")
                .focusReturn(true).modal(true).modalWheelOutside(wheelOutside).content(panel)
            if let dismiss { popover = popover.dismiss(dismiss) }
            else if let close = composed(.close, handler: close) { popover = popover.onCloseHandler(close) }
            _ = popover.build(layer: &layer)
            if let wrapAnchored, let mounted = layer.popLast() { layer.append(wrapAnchored(mounted)) }
        }

        public func build(_ layer: inout [El<State>]) -> El<State> { buildWith(&layer) { $0 } }
        public func build(layer: inout [El<State>]) -> El<State> { build(&layer) }
        public func buildWith(
            _ layer: inout [El<State>], _ wrap: (El<State>) -> El<State>
        ) -> El<State> {
            let node = buildTrigger()
            buildOverlayWith(&layer, wrap)
            return node
        }
    }
}
