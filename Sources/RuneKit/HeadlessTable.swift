import Rune

public extension Headless {
    typealias TableStateRef = (StateRef) -> TableState
    typealias TableRowIDFn = (StateRef, Int) -> String
    typealias TableSortHandler = PairEventHandler<String, SortDir?, Void>
    typealias TableCellSelectHandler = EventHandler<CellCoord, Void>
    typealias TableHeaderRender<State> = (TableHeaderRenderState) -> El<State>
    typealias TableRowRender<State> = (StateRef, TableRowRenderState) -> El<State>
    typealias TableRowNestingFn = (StateRef, Int) -> TableRowNesting?

    struct TableHeaderRenderState: Sendable {
        public let column: TableColumnSpec
        public let visibleIndex: Int
        public let colIndex: Int
        public let sort: SortDir?
        public let width: Float?
    }

    struct TableRowRenderState: Sendable {
        public let index: Int
        public let rowIndex: Int
        public let id: String
        public let selected: Bool
        public let focused: Bool
        public let nesting: TableRowNesting?

        public init(index: Int, rowIndex: Int, id: String, selected: Bool, focused: Bool, nesting: TableRowNesting?) {
            self.index = index
            self.rowIndex = rowIndex
            self.id = id
            self.selected = selected
            self.focused = focused
            self.nesting = nesting
        }
    }

    /// An unstyled table, grid or tree grid. Render callbacks supply the header
    /// cells and row contents. The wrapper owns metadata, resizing and focus.
    struct Table<State> {
        private let key: String
        private var name: String?
        private var role: TableRole = .grid
        private var columns = [TableColumnSpec]()
        private var count: Int = 0
        private var estimate: Float = 28
        internal private(set) var growthSpec: GrowthSpec = .default
        private var page: Int = 10
        private var multi = false
        private var cycle = false
        private var headers = true
        private var version: UInt64 = 0
        private var container: El<State>?
        private var header: El<State>?
        private var get: TableStateRef?
        private var lens: Lens<TableState>?
        private var rowID: TableRowIDFn?
        private var nesting: TableRowNestingFn?
        private var renderHeader: TableHeaderRender<State>?
        private var renderRow: TableRowRender<State>?
        private var sort: TableSortHandler?
        private var select: StrHandler?
        private var selectCell: TableCellSelectHandler?

        public init(_ key: String) { self.key = key }
        public init(key: String) { self.init(key) }
        private func with(_ change: (inout Self) -> Void) -> Self {
            var copy = self
            change(&copy)
            return copy
        }
        public func label(_ value: String) -> Self { with { $0.name = value } }
        public func role(_ role: TableRole) -> Self { with { $0.role = role } }
        public func column(_ column: TableColumnSpec) -> Self { with { $0.columns.append(column) } }
        public func columns<Specs: Sequence>(_ columns: Specs) -> Self where Specs.Element == TableColumnSpec {
            with { $0.columns.append(contentsOf: columns) }
        }
        public func rowCount(_ count: Int) -> Self { with { $0.count = max(0, count) } }
        public func estimatedRowHeight(_ value: Float) -> Self {
            with { $0.estimate = value.isFinite ? max(1, value) : 28 }
        }
        public func growth(_ spec: GrowthSpec) -> Self { with { $0.growthSpec = spec } }
        public func pageRows(_ value: Int) -> Self { with { $0.page = max(1, value) } }
        public func multiSelect(_ enabled: Bool = true) -> Self { with { $0.multi = enabled } }
        public func cycleSort(_ enabled: Bool = true) -> Self { with { $0.cycle = enabled } }
        public func showHeader(_ enabled: Bool) -> Self { with { $0.headers = enabled } }
        public func version(_ version: UInt64) -> Self { with { $0.version = version } }
        public func container(_ base: El<State>) -> Self { with { $0.container = base } }
        public func headerRow(_ header: El<State>) -> Self { with { $0.header = header } }
        public func state(_ path: WritableKeyPath<State, TableState>) -> Self {
            stateLens(get: { $0.downcast(State.self)[keyPath: path] }, lens: Lens(path))
        }
        public func state(get: @escaping (State) -> TableState, set: @escaping (inout State, TableState) -> Void) -> Self {
            stateLens(get: { get($0.downcast(State.self)) }, lens: Lens(get: get, set: set))
        }
        public func stateLens(get: @escaping TableStateRef, lens: Lens<TableState>) -> Self {
            with { $0.get = get; $0.lens = lens }
        }
        public func rowID(_ id: @escaping (State, Int) -> String) -> Self {
            rowIDErased { id($0.downcast(State.self), $1) }
        }
        public func rowIDErased(_ id: @escaping TableRowIDFn) -> Self { with { $0.rowID = id } }
        public func rowNesting(_ nesting: @escaping (State, Int) -> TableRowNesting?) -> Self {
            rowNestingErased { nesting($0.downcast(State.self), $1) }
        }
        public func rowNestingErased(_ nesting: @escaping TableRowNestingFn) -> Self { with { $0.nesting = nesting } }
        public func renderHeader(_ render: @escaping TableHeaderRender<State>) -> Self { with { $0.renderHeader = render } }
        public func renderRow(_ render: @escaping (State, TableRowRenderState) -> El<State>) -> Self {
            renderRowErased { render($0.downcast(State.self), $1) }
        }
        public func renderRowErased(_ render: @escaping TableRowRender<State>) -> Self { with { $0.renderRow = render } }
        public func onSort(_ f: @escaping (inout State, String, SortDir?, inout Tx) -> Void) -> Self {
            onSortHandler(TableSortHandler(f))
        }
        public func onSortHandler(_ sort: TableSortHandler) -> Self { with { $0.sort = sort } }
        public func onRowSelect(_ f: @escaping (inout State, String, inout Tx) -> Void) -> Self {
            onRowSelectHandler(StrHandler(f))
        }
        public func onRowSelectHandler(_ select: StrHandler) -> Self { with { $0.select = select } }

        public func onCellSelect(_ f: @escaping (inout State, CellCoord, inout Tx) -> Void) -> Self {
            onCellSelectHandler(TableCellSelectHandler(f))
        }

        public func onCellSelectHandler(_ f: TableCellSelectHandler) -> Self { with { $0.selectCell = f } }

        public func build(_ snapshot: TableState) -> El<State> {
            let indices = snapshot.visibleColumnIndices(columns.map(\.id))
            let total = headers && count < Int.max ? count + 1 : count
            var root = container ?? col()
            if root.keyId == nil, !key.isEmpty { root = root.key(key, byteExact: true) }
            root = ariaTable(root, role: role, label: name, rowCount: total, colCount: indices.count)
            let focusKey = root.keyId.flatMap { $0.isEmpty ? nil : $0 } ?? key
            let viewportKey = "\(key)-viewport"
            if role != .table {
                root = root.focusable(true)
                if let active = snapshot.activeCell {
                    root = root.activeDescendant(tableCellKey(key, active))
                }
                if multi { root = root.multiselectable() }
                if let lens {
                    let count = self.count, page = self.page, cols = indices.count
                    let rowID = self.rowID, key = self.key
                    let scope = focusKey.isEmpty ? viewportKey : focusKey
                    root = root.onKeyHandler(.fromErased { state, event, tx in
                        let coord = lens.call(&state) { model in
                            model.handleCellKey(event, direction: tx.keyDirection(),
                                                rows: count, cols: cols, pageRows: page)
                        }
                        guard let coord else { return false }
                        let id = rowID?(state.asStateRef(), coord.row) ?? String(coord.row)
                        tx.scrollIntoViewIn(scope, tableRowKey(key, id))
                        tx.scrollIntoViewIn(scope, tableCellKey(key, coord))
                        return true
                    })
                }
            }
            if headers {
                var line = header ?? row()
                if line.keyId == nil { line = line.key("\(key)-header", byteExact: true) }
                let cells = indices.enumerated().map { offset, index in
                    makeHeader(columns[index], visibleIndex: offset, state: snapshot)
                }
                root = root.child(ariaRow(line, rowIndex: 1).children(cells))
            }
            let bindings = TableCellBindings(key: key, focus: focusKey, role: role, lens: lens, select: selectCell)
            let rows = Rows(key: key, offset: headers ? 2 : 1, count: count, multi: multi,
                            rowID: rowID, get: get, lens: lens, nesting: nesting, render: renderRow,
                            select: select, bindings: bindings, columnCount: indices.count)
            let body: El<State> = col().key("\(key)-rows", byteExact: true).wFull().growth(growthSpec)
                .virtualRows(count: count, estimatedRowHeight: estimate, byteExactKeys: true,
                             key: { state, index in rows.keyForID(rows.id(StateRef(state), index)) },
                             build: { state, index in rows.make(StateRef(state), index: index) })
                .virtualRowsVersion(version)
            let viewport: El<State> = col().key(viewportKey, byteExact: true).wFull().grow(1)
                .scrollY().child(body)
            return root.child(viewport)
        }

        private func makeHeader(_ spec: TableColumnSpec, visibleIndex: Int, state: TableState) -> El<State> {
            let id = spec.id
            let info = TableHeaderRenderState(column: spec, visibleIndex: visibleIndex, colIndex: visibleIndex + 1,
                                              sort: state.sortFor(id), width: state.effectiveColumnWidth(spec))
            var cell = renderHeader?(info) ?? row()
            if cell.keyId == nil { cell = cell.key("\(key)-col-\(id)", byteExact: true) }
            if spec.sortable && (lens != nil || sort != nil) {
                let lens = self.lens, cycle = self.cycle, sort = self.sort
                cell = cell.onPress(TxHandler.fromErased { state, tx in
                    let next: SortDir?
                    if let lens {
                        next = lens.call(&state) { cycle ? $0.cycleSort(id) : $0.toggleSort(id) }
                    } else {
                        next = .ascending
                    }
                    sort?.call(&state, id, next, &tx)
                })
            }
            if spec.resizable, let lens {
                let handle: El<State> = el().key("\(key)-resize-\(id)", byteExact: true)
                    .onDragHandler(.fromErased { state, drag, _ in
                        _ = lens.call(&state) { $0.stepResize(spec, drag: drag) }
                    })
                cell = cell.child(ariaResizeHandle(handle, columnLabel: spec.label))
            }
            return ariaColumnHeader(cell, label: spec.label, sort: info.sort, colIndex: info.colIndex)
        }

        private struct Rows {
            let key: String
            let offset: Int
            let count: Int
            let multi: Bool
            let rowID: TableRowIDFn?
            let get: TableStateRef?
            let lens: Lens<TableState>?
            let nesting: TableRowNestingFn?
            let render: TableRowRender<State>?
            let select: StrHandler?
            let bindings: TableCellBindings
            let columnCount: Int

            func id(_ state: StateRef, _ index: Int) -> String { rowID?(state, index) ?? String(index) }
            func keyForID(_ id: String) -> String { tableRowKey(key, id) }
            func make(_ state: StateRef, index: Int) -> El<State> {
                let id = id(state, index)
                let model = get?(state)
                let info = TableRowRenderState(index: index, rowIndex: min(Int.max - offset, index) + offset, id: id,
                                               selected: model?.isRowSelected(id) ?? false,
                                               focused: model?.focusedRow == index, nesting: nesting?(state, index))
                var item: El<State>
                if let render {
                    item = TableCellBindings.withRow(bindings, cells: model?.cells ?? .init()) {
                        render(state, info)
                    }
                } else {
                    item = row()
                }
                if item.keyId == nil { item = item.key(keyForID(id), byteExact: true) }
                if lens != nil || select != nil {
                    let focusKey = bindings.focus, select = self.select, lens = self.lens
                    let interactive = bindings.role != .table, columns = columnCount
                    let count = self.count, multi = self.multi
                    item = item.onPress(TxHandler.fromErased { state, tx in
                        if let lens {
                            lens.call(&state) { model in
                                if multi && tx.mods.cmd {
                                    model.clickRow(rowCount: count, index: index, multi: true, mods: tx.mods,
                                                   idAt: { _ in id })
                                } else {
                                    model.selectRow(id)
                                    model.setFocusedRow(index)
                                }
                                if interactive, columns > 0 {
                                    let col = max(0, min(columns - 1, model.activeCell?.col ?? 0))
                                    model.pressCell(CellCoord(row: index, col: col), mods: tx.mods)
                                    model.endCellDrag()
                                }
                            }
                        }
                        tx.focus(focusKey, ring: false)
                        select?.call(&state, id, &tx)
                    }).focusable(false)
                }
                return ariaRow(item, selected: info.selected, rowIndex: info.rowIndex, nesting: info.nesting)
            }
        }
    }
}
