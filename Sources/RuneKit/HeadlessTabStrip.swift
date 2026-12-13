import Rune

public extension Headless {
    typealias TabReorderHandler = PairEventHandler<Int, Int, Void>

    struct TabStripItemState: Hashable, Sendable {
        public let index: Int
        public let id: String
        public let label: String
        public let selected: Bool
        public let disabled: Bool
        public let pinned: Bool
        public let closable: Bool
        public let dragging: Bool
        public let dropTarget: Bool
        public let closeTabStop: Bool
    }

    struct TabStripItem<State> {
        fileprivate var id: String
        fileprivate var label: String
        fileprivate var isDisabled = false
        fileprivate var isPinned = false
        fileprivate var isClosable = false
        fileprivate var pitchValue: Float?
        fileprivate var controlsKey: String?
        fileprivate var triggerEl: El<State>?
        fileprivate var closeEl: El<State>?

        public init(_ id: String, _ label: String) {
            self.id = id
            self.label = label
        }

        private func with(_ change: (inout Self) -> Void) -> Self {
            var item = self
            change(&item)
            return item
        }

        public func disabled(_ value: Bool = true) -> Self { with { $0.isDisabled = value } }
        public func pinned(_ value: Bool = true) -> Self { with { $0.isPinned = value } }
        public func closable(_ value: Bool = true) -> Self { with { $0.isClosable = value } }
        public func pitch(_ pitch: Float) -> Self { with { $0.pitchValue = max(1, pitch) } }
        public func controls(_ key: String) -> Self { with { $0.controlsKey = key } }
        public func trigger(_ element: El<State>) -> Self { with { $0.triggerEl = element } }
        public func closeButton(_ element: El<State>) -> Self {
            with {
                $0.isClosable = true
                $0.closeEl = element
            }
        }
    }

    /// A roving, closable tab list with optional drag and keyboard reordering.
    /// The application owns the ordering of the tabs and the selected index.
    struct TabStrip<State> {
        private let key: String
        private var labelText = "Tabs"
        private var orientationValue: Orientation = .horizontal
        private var activationValue: TabActivation = .automatic
        private var selectedIndex: Int?
        private var wrapValue = true
        private var closeStop = false
        private var reorderOnKey = true
        private var pitchValue: Float = 120
        private var cancelCross: Float?
        private var ranges: [Range<Int>] = []
        private var items: [TabStripItem<State>] = []
        private var tablistEl: El<State>?
        private var renderTabFn: ((TabStripItemState) -> El<State>)?
        private var renderCloseFn: ((TabStripItemState) -> El<State>)?
        private var dragLens: Lens<TabDragState>?
        private var draggedIndex: Int?
        private var targetIndex: Int?
        private var select: ((inout State, Int, String, inout Tx) -> Void)?
        private var close: ((inout State, Int, String, inout Tx) -> Void)?
        private var reorder: ((inout State, Int, Int, inout Tx) -> Void)?

        public init(_ key: String) { self.key = key }

        private func with(_ change: (inout Self) -> Void) -> Self {
            var strip = self
            change(&strip)
            return strip
        }

        public func label(_ value: String) -> Self { with { $0.labelText = value } }
        public func orientation(_ value: Orientation) -> Self { with { $0.orientationValue = value } }
        public func activation(_ value: TabActivation) -> Self { with { $0.activationValue = value } }
        public func selected(_ index: Int) -> Self { selectedOpt(index) }
        public func selectedOpt(_ index: Int?) -> Self { with { $0.selectedIndex = index } }
        public func wrap(_ enabled: Bool = true) -> Self { with { $0.wrapValue = enabled } }
        public func closeTabStop(_ enabled: Bool = true) -> Self { with { $0.closeStop = enabled } }
        public func keyboardReorder(_ enabled: Bool = true) -> Self { with { $0.reorderOnKey = enabled } }
        public func tablist(_ element: El<State>) -> Self { with { $0.tablistEl = element } }
        public func tab(_ item: TabStripItem<State>) -> Self { with { $0.items.append(item) } }
        public func tabs(_ items: some Sequence<TabStripItem<State>>) -> Self {
            with { $0.items.append(contentsOf: items) }
        }
        public func defaultPitch(_ pitch: Float) -> Self { with { $0.pitchValue = pitch.isFinite ? max(1, pitch) : 120 } }
        public func cancelOutsideCross(_ maxCross: Float) -> Self {
            with { $0.cancelCross = maxCross.isFinite ? max(0, maxCross) : 0 }
        }
        public func groupRanges(_ ranges: some Sequence<Range<Int>>) -> Self { with { $0.ranges = Array(ranges) } }
        public func renderTab(_ f: @escaping (TabStripItemState) -> El<State>) -> Self { with { $0.renderTabFn = f } }
        public func renderClose(_ f: @escaping (TabStripItemState) -> El<State>) -> Self { with { $0.renderCloseFn = f } }

        public func dragState(_ snapshot: TabDragState, _ path: WritableKeyPath<State, TabDragState>) -> Self {
            dragStateLens(snapshot, Lens(path))
        }

        public func dragStateLens(_ snapshot: TabDragState, _ lens: Lens<TabDragState>) -> Self {
            with {
                $0.dragLens = lens
                $0.draggedIndex = snapshot.draggedIndex
                $0.targetIndex = snapshot.targetIndex
            }
        }

        public func onSelect(_ f: @escaping (inout State, Int, String) -> Void) -> Self {
            onSelectTx { state, i, id, _ in f(&state, i, id) }
        }
        public func onClose(_ f: @escaping (inout State, Int, String) -> Void) -> Self {
            onCloseTx { state, i, id, _ in f(&state, i, id) }
        }
        public func onReorder(_ f: @escaping (inout State, Int, Int) -> Void) -> Self {
            onReorderTx { state, from, to, _ in f(&state, from, to) }
        }
        public func onSelectTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self { with { $0.select = f } }
        public func onCloseTx(_ f: @escaping (inout State, Int, String, inout Tx) -> Void) -> Self { with { $0.close = f } }
        public func onReorderTx(_ f: @escaping (inout State, Int, Int, inout Tx) -> Void) -> Self { with { $0.reorder = f } }
        public func onSelectHandler(_ handler: ItemHandler) -> Self { onSelectTx(handler.call) }
        public func onCloseHandler(_ handler: ItemHandler) -> Self { onCloseTx(handler.call) }
        public func onReorderHandler(_ handler: TabReorderHandler) -> Self { onReorderTx(handler.call) }

        public func build() -> El<State> {
            let count = items.count
            let pinned = items.prefix { $0.isPinned }.count
            let selected = selectTabIndex(count: count, requested: selectedIndex) { items[$0].isDisabled }
            let pitches = items.map { $0.pitchValue ?? pitchValue }
            let orientation = orientationValue
            var list = TabNavigation.list(tablistEl, key: key, orientation: orientation, label: labelText)
            var meta: [TabNavigation] = []
            meta.reserveCapacity(count)
            for (i, item) in items.enumerated() {
                let id = item.id, isPinned = item.isPinned, disabled = item.isDisabled
                let snapshot = TabStripItemState(index: i, id: id, label: item.label,
                    selected: selected == i, disabled: disabled, pinned: isPinned, closable: item.isClosable,
                    dragging: draggedIndex == i, dropTarget: targetIndex == i, closeTabStop: closeStop)
                let raw = renderTabFn?(snapshot) ?? item.triggerEl ?? el()
                let tabKey = raw.keyId ?? "\(key)-tab-\(i)"
                var trigger = raw.key(tabKey).label(item.label)
                if let controls = item.controlsKey { trigger = trigger.controls(controls) }
                if disabled {
                    trigger = trigger.ariaDisabled(true)
                } else {
                    if let select {
                        trigger = trigger.onPress { [dragLens] state, tx in
                            if dragLens?.update(&state, { $0.takeSwallowClick() }) == true { return }
                            select(&state, i, id, &tx)
                        }
                    }
                    if let dragLens, let reorder {
                        let bounds = tabPartitionForGroups(index: i, count: count, pinned: pinned,
                                                           isPinned: isPinned, groupRanges: ranges)
                        trigger = trigger.onDrag { [cancelCross] state, drag, tx in
                            let commit = dragLens.update(&state) {
                                $0.stepDrag(drag, index: i, pinned: isPinned, pitches: pitches,
                                            bounds: bounds, orientation: orientation, cancelCross: cancelCross)
                            }
                            if case .reorder(let from, let to) = commit { reorder(&state, from, to, &tx) }
                        }
                    }
                }
                if item.isClosable, var button = item.closeEl ?? renderCloseFn?(snapshot) {
                    if button.keyId == nil { button = button.key("\(key)-close-\(i)") }
                    if let close, !disabled { button = button.onPress { state, tx in close(&state, i, id, &tx) } }
                    trigger = trigger.child(ariaTabClose(button, tabLabel: item.label, tabStop: closeStop && !disabled))
                }
                meta.append(TabNavigation(id: id, key: tabKey, label: item.label, disabled: disabled, pinned: isPinned))
                list = list.child(ariaTab(trigger, index: i, count: count, selected: selected == i,
                                          focusable: !disabled && selected == i))
            }

            guard select != nil || (reorderOnKey && reorder != nil) else { return list }
            return list.onKey { [meta, select, reorder, reorderOnKey, ranges, wrapValue, activationValue] state, event, tx in
                let focused = tx.focused().flatMap { key in meta.firstIndex { $0.key == key } } ?? selected
                if reorderOnKey, let reorder, event.mods == Mods(alt: true),
                   let i = focused, !meta[i].disabled {
                    let delta: Int?
                    switch (orientation, event.key) {
                    case (.horizontal, .arrowLeft), (.vertical, .arrowUp): delta = -1
                    case (.horizontal, .arrowRight), (.vertical, .arrowDown): delta = 1
                    default: delta = nil
                    }
                    if let delta {
                        let bounds = tabPartitionForGroups(index: i, count: count, pinned: pinned,
                                                           isPinned: meta[i].pinned, groupRanges: ranges)
                        if !bounds.isEmpty {
                            let dst = max(bounds.lowerBound, min(i + delta, bounds.upperBound - 1))
                            if dst != i {
                                reorder(&state, i, dst, &tx)
                                tx.focus(meta[dst].key, ring: true)
                            }
                            return true
                        }
                    }
                }
                return TabNavigation.step(meta, focused: focused, axis: orientation == .horizontal ? .horizontal : .vertical, wrap: wrapValue,
                    activation: activationValue, consumeCrossAxis: false, select: select, state: &state, event: event, tx: &tx)
            }
        }
    }
}
