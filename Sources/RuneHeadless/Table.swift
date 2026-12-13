import RuneKit

public typealias Table<State> = Headless.Table<State>
public typealias TableState = Headless.TableState
public typealias TableStateRef = Headless.TableStateRef
public typealias TableRowIDFn = Headless.TableRowIDFn
public typealias TableSortHandler = Headless.TableSortHandler
public typealias TableCellSelectHandler = Headless.TableCellSelectHandler
public typealias TableHeaderRender<State> = Headless.TableHeaderRender<State>
public typealias TableRowRender<State> = Headless.TableRowRender<State>
public typealias TableRowNestingFn = Headless.TableRowNestingFn
public typealias TableHeaderRenderState = Headless.TableHeaderRenderState
public typealias TableRowRenderState = Headless.TableRowRenderState
public typealias SortDir = Headless.SortDir
public typealias CellCoord = Headless.CellCoord
public typealias CellSelection = Headless.CellSelection
public typealias ColumnResizeDrag = Headless.ColumnResizeDrag
public typealias ColumnResizeUpdate = Headless.ColumnResizeUpdate
public typealias TableColumnSpec = Headless.TableColumnSpec
public typealias TableRowNesting = Headless.TableRowNesting
public typealias TreeGridKeyAction = Headless.TreeGridKeyAction
public typealias TableRole = Headless.TableRole

@_exported import let RuneKit.COLUMN_DRAG_SLOP
@_exported import func RuneKit.nextSort
@_exported import func RuneKit.cycleSortOptional
@_exported import func RuneKit.applyRowClick
@_exported import func RuneKit.clampColumnWidth
@_exported import func RuneKit.targetColumnSlot
@_exported import func RuneKit.orderedColumnIndices
@_exported import func RuneKit.reorderVisibleColumns
@_exported import func RuneKit.stepColumnResize
@_exported import func RuneKit.firstChildRow
@_exported import func RuneKit.parentRowOf
@_exported import func RuneKit.decideTreeGridKey
@_exported import func RuneKit.ariaTable
@_exported import func RuneKit.ariaRow
@_exported import func RuneKit.ariaColumnHeader
@_exported import func RuneKit.ariaCell
@_exported import func RuneKit.ariaCellSelected
@_exported import func RuneKit.tableRowKey
@_exported import func RuneKit.tableCellKey
@_exported import func RuneKit.ariaResizeHandle
