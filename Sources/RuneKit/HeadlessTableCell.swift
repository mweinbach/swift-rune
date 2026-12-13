import Foundation
import Rune

/// Persistent identity for a table row, independent of its display index.
public func tableRowKey(_ tableKey: String, _ rowID: String) -> String {
    "\(tableKey)-row-\(rowID)"
}

/// A grid cell's author ID, shared by active-descendant reporting and scrolling.
public func tableCellKey(_ tableKey: String, _ coord: CellCoord) -> String {
    "\(tableKey)-cell-\(coord.row)-\(coord.col)"
}

/// A row renderer is synchronous. Scope the model and event bindings to that
/// call so TableRowRenderState stays a Sendable value with no captured lens.
/// Restoring the previous binding also permits grids nested in another row.
struct TableCellBindings {
    let key: String
    let focus: String
    let role: TableRole
    let lens: Headless.Lens<Headless.TableState>?
    let select: Headless.TableCellSelectHandler?

    fileprivate final class Context {
        let bindings: TableCellBindings
        let cells: CellSelection

        init(_ bindings: TableCellBindings, _ cells: CellSelection) {
            self.bindings = bindings
            self.cells = cells
        }
    }

    #if os(WASI)
    // WASI preview 1 runs each reactor on a single thread.
    nonisolated(unsafe) fileprivate static var current: Context?
    #else
    private static let slot = "rune.kit.table.cell-bindings"
    fileprivate static var current: Context? {
        get { Thread.current.threadDictionary[slot] as? Context }
        set {
            if let newValue { Thread.current.threadDictionary[slot] = newValue }
            else { Thread.current.threadDictionary.removeObject(forKey: slot) }
        }
    }
    #endif

    static func withRow<State>(
        _ bindings: TableCellBindings, cells: CellSelection, _ render: () -> El<State>
    ) -> El<State> {
        let previous = current
        current = Context(bindings, cells)
        defer { current = previous }
        return render()
    }
}

public extension Headless.TableRowRenderState {
    /// Current grid selection while this row's render callback is running.
    var cells: CellSelection { TableCellBindings.current?.cells ?? .init() }
    var activeCol: Int? { cells.activeCol(forRow: index) }
    var selectedCols: (Int, Int)? { cells.selectedCols(forRow: index) }
    var selectedColRange: ClosedRange<Int>? { selectedCols.map { $0.0...$0.1 } }
    func isCellActive(_ col: Int) -> Bool { activeCol == col }
    func isCellSelected(_ col: Int) -> Bool { selectedColRange?.contains(col) == true }
    func cellKey(_ col: Int) -> String {
        tableCellKey(TableCellBindings.current?.bindings.key ?? "", CellCoord(row: index, col: col))
    }

    /// Wrap a caller-rendered cell with its column metadata and grid interactions.
    func cell<State>(_ base: El<State>, _ col: Int) -> El<State> {
        cellWithSpan(base, col, nil)
    }

    func cellWithSpan<State>(_ base: El<State>, _ col: Int, _ colSpan: Int?) -> El<State> {
        let coord = CellCoord(row: index, col: col)
        let context = TableCellBindings.current
        let bind = context?.bindings
        let interactive = bind?.role != .table
        var cell = base
        if let bind, interactive || cell.keyId == nil {
            cell = cell.key(tableCellKey(bind.key, coord), byteExact: true)
        }
        cell = ariaCellSelected(
            cell, interactiveGrid: interactive, colIndex: col < Int.max ? col + 1 : col,
            colSpan: colSpan, selected: context?.cells.contains(coord) ?? false
        )
        guard let bind, interactive, bind.lens != nil || bind.select != nil else { return cell }
        cell = cell.pressOnDown().focusable(false).chainOnPress(TxHandler.fromErased { state, tx in
            if let lens = bind.lens {
                lens.call(&state) { model in _ = model.pressCell(coord, mods: tx.mods) }
            }
            tx.focus(bind.focus, ring: false)
            bind.select?.call(&state, coord, &tx)
        })
        guard let lens = bind.lens else { return cell }
        return cell
            .chainOnPressingChangeHandler(.fromErased { state, pressing, tx in
                if !pressing { lens.call(&state) { $0.endCellDrag() } }
                tx.liveOnly()
            })
            .chainOnPointerMoveLocalHandler(.fromErased { state, event, tx in
                guard event.pressing, !event.touch, lens.call(&state, { $0.dragOverCell(coord) }) else {
                    tx.liveOnly()
                    return
                }
                bind.select?.call(&state, coord, &tx)
            })
    }
}
