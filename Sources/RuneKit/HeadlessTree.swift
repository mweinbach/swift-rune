import Foundation
import Rune

public func treeItemKey(_ treeKey: String, _ id: String) -> String {
    "\(treeKey)-item-\(id)"
}

public extension Headless {
    typealias TreeState = RuneKit.TreeState
    typealias TreeRow = RuneKit.TreeRow
    typealias TreeKey = RuneKit.TreeKey
    typealias TreeNodeState = RuneKit.TreeNodeState
    typealias TreeNavAction = RuneKit.TreeNavAction
    typealias TreeItemAria = RuneKit.TreeItemAria
    typealias VisibleTreeRow = RuneKit.VisibleTreeRow
    typealias TreeDropTarget = RuneKit.TreeDropTarget
    typealias TreeDropPosition = RuneKit.TreeDropPosition
    typealias TreeStateRef = (StateRef) -> TreeState
    typealias TreeToggleHandler = PairEventHandler<String, Bool, Void>
    typealias TreeRowRender<State> = (StateRef, TreeRowRenderState) -> El<State>

    struct TreeRowRenderState: Equatable, Sendable {
        public let visibleIndex: Int
        public let nodeIndex: Int
        public let row: TreeRow
        public let posInSet: Int
        public let setSize: Int
        public let itemKey: String
    }

    /// Behavior and accessibility for an unstyled tree. A live state lens
    /// allows each virtual row to read the latest model at mount time.
    struct Tree<State> {
        private let key: String
        private var name: String?
        private var rowHeight: Float = 24
        internal private(set) var growthSpec = GrowthSpec.default
        private var toggleOnClick = true
        private var virtualized = true
        private var version: UInt64 = 0
        private var container: El<State>?
        private var get: TreeStateRef?
        private var lens: Lens<TreeState>?
        private var nodeLabel: ((Int, String) -> String)?
        private var render: TreeRowRender<State>?
        private var select: StrHandler?
        private var activate: StrHandler?
        private var toggle: TreeToggleHandler?

        public init(_ key: String) { self.key = key }
        public init(key: String) { self.init(key) }

        private func with(_ change: (inout Self) -> Void) -> Self {
            var copy = self
            change(&copy)
            return copy
        }
        public func label(_ name: String) -> Self { with { $0.name = name } }
        public func estimatedRowHeight(_ height: Float) -> Self {
            with { $0.rowHeight = height.isFinite ? max(1, height) : 24 }
        }
        public func growth(_ spec: GrowthSpec) -> Self { with { $0.growthSpec = spec } }
        public func toggleOnClick(_ enabled: Bool) -> Self { with { $0.toggleOnClick = enabled } }
        public func virtualized(_ enabled: Bool) -> Self { with { $0.virtualized = enabled } }
        public func version(_ revision: UInt64) -> Self { with { $0.version = revision } }
        public func container(_ element: El<State>) -> Self { with { $0.container = element } }
        public func state(_ path: WritableKeyPath<State, TreeState>) -> Self {
            stateLens(get: { $0.downcast(State.self)[keyPath: path] }, lens: Lens(path))
        }
        public func state(get: @escaping (State) -> TreeState, set: @escaping (inout State, TreeState) -> Void) -> Self {
            stateLens(get: { get($0.downcast(State.self)) }, lens: Lens(get: get, set: set))
        }
        public func stateLens(get: @escaping TreeStateRef, lens: Lens<TreeState>) -> Self {
            with { $0.get = get; $0.lens = lens }
        }
        public func nodeLabel(_ label: @escaping (Int, String) -> String) -> Self { with { $0.nodeLabel = label } }
        public func renderRow(_ row: @escaping (State, TreeRowRenderState) -> El<State>) -> Self {
            renderRowErased { row($0.downcast(State.self), $1) }
        }
        public func renderRowErased(_ row: @escaping TreeRowRender<State>) -> Self { with { $0.render = row } }
        public func onSelect(_ callback: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onSelectHandler(StrHandler(callback))
        }
        public func onSelectHandler(_ handler: StrHandler) -> Self { with { $0.select = handler } }
        public func onActivate(_ callback: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onActivateHandler(StrHandler(callback))
        }
        public func onActivateHandler(_ handler: StrHandler) -> Self { with { $0.activate = handler } }
        public func onToggle(_ callback: @escaping (inout State, String, Bool, inout Tx) -> Void) -> Self {
            onToggleHandler(TreeToggleHandler(callback))
        }
        public func onToggleHandler(_ handler: TreeToggleHandler) -> Self { with { $0.toggle = handler } }

        private struct RowVersion: Hashable {
            let order: UUID
            let content: UInt64
        }

        public func build(_ snapshot: TreeState) -> El<State> {
            let labels: [String] = (0..<snapshot.count).map { index in
                let id = snapshot.id(of: index) ?? ""
                return nodeLabel?(index, id) ?? id
            }
            let key = self.key
            var root = container ?? col()
            if root.keyId == nil, !key.isEmpty { root = root.key(key, byteExact: true) }
            root = ariaTree(root, label: name, multiselectable: snapshot.isMulti,
                            activeDescendant: snapshot.cursorID.map { treeItemKey(key, $0) })
            if let lens {
                let activate = self.activate, select = self.select, toggle = self.toggle
                root = root.onKeyHandler(.fromErased { state, event, tx in
                    let (before, opened, result, after, open) = lens.call(&state) { tree in
                        let prior = tree.cursorID
                        let expanded = prior.map(tree.isExpanded)
                        let action = tree.handleKey(
                            event,
                            label: { labels.indices.contains($0) ? labels[$0] : "" },
                            tx: &tx, revealScope: key, revealKey: { treeItemKey(key, $0) }
                        )
                        return (prior, expanded, action, tree.cursorID, prior.map(tree.isExpanded))
                    }
                    switch result {
                    case .ignored: return false
                    case .open(let id):
                        activate?.call(&state, id, &tx)
                    case .handled:
                        if let before, let open, open != opened {
                            toggle?.call(&state, before, open, &tx)
                        }
                        if let after, before.map({ $0.utf8.elementsEqual(after.utf8) }) != true {
                            select?.call(&state, after, &tx)
                        }
                    }
                    return true
                })
            }

            let rows = Rows(key: key, labels: labels, lens: lens, toggleOnClick: toggleOnClick,
                            render: render, select: select, toggle: toggle)
            if virtualized, let get {
                let body: El<State> = col().key("\(key)-rows", byteExact: true).wFull().growth(growthSpec)
                    .virtualRows(count: snapshot.visibleCount, estimatedRowHeight: rowHeight, byteExactKeys: true, key: { state, row in
                        get(StateRef(state)).visibleID(at: row).map { treeItemKey(key, $0) } ?? ""
                    }, build: { state, i in
                        let ref = StateRef(state)
                        return rows.make(get(ref), visible: i, state: ref) ?? el()
                    })
                    .virtualRowsVersion(RowVersion(order: snapshot.visibleOrderVersion, content: version))
                return root.scrollY().child(body)
            }
            // A snapshot has no application state from which to call the
            // custom renderer. Still expose labels, positions and row actions.
            return root.children((0..<snapshot.visibleCount).compactMap { rows.make(snapshot, visible: $0) })
        }

        private struct Rows {
            let key: String
            let labels: [String]
            let lens: Lens<TreeState>?
            let toggleOnClick: Bool
            let render: TreeRowRender<State>?
            let select: StrHandler?
            let toggle: TreeToggleHandler?

            func make(_ tree: TreeState, visible: Int, state: StateRef? = nil) -> El<State>? {
                guard let (_, row) = tree.row(at: visible), let nodeIndex = tree.index(of: row.id) else { return nil }
                let (position, count) = tree.siblingPosition(at: visible) ?? (1, 1)
                let id = row.id
                let itemKey = treeItemKey(key, id)
                let label = labels.indices.contains(nodeIndex) ? labels[nodeIndex] : id
                let aria = TreeItemAria(row: row).label(label).position(position, size: count)
                var item: El<State> = el()
                if let render, let state {
                    item = render(state, TreeRowRenderState(visibleIndex: visible, nodeIndex: nodeIndex,
                        row: row, posInSet: position, setSize: count, itemKey: itemKey))
                }
                if item.keyId == nil { item = item.key(itemKey, byteExact: true) }
                if let lens {
                    let openable = toggleOnClick && row.expanded != nil
                    let key = self.key, toggle = self.toggle, select = self.select
                    item = item.onPress(TxHandler.fromErased { state, tx in
                        let changed = lens.call(&state) { $0.clickRow(id, openable: openable, mods: tx.mods) }
                        tx.focus(key, ring: false)
                        if let changed { toggle?.call(&state, id, changed, &tx) }
                        select?.call(&state, id, &tx)
                    })
                }
                // The tree owns the keyboard focus and announces the active
                // descendant. Adding one tab stop per mounted row breaks
                // navigation as rows are recycled.
                return aria.apply(item).focusable(false)
            }
        }
    }
}
