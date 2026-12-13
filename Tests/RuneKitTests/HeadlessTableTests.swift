import Foundation
import Testing
import Rune
@testable import RuneKit

@Suite("Unstyled tables, grids and tree grids")
struct HeadlessTableTests {
    @Test func cycleVisibilityAndReorderingKeepUndeclaredColumnsOut() {
        var table = Headless.TableState()
        #expect(table.sort == nil)
        #expect(table.toggleSort("name") == .ascending)
        #expect(table.sortFor("name") == .ascending && table.sortFor("size") == nil)
        #expect(table.toggleSort("name") == .descending)
        #expect(table.cycleSort("name") == nil)
        #expect(table.cycleSort("size") == .ascending)
        #expect(table.cycleSort("size") == .descending)
        #expect(table.toggleSort("name") == .ascending)

        let ids = ["name", "kind", "size", "owner"]
        table.hideColumn("kind")
        table.hideColumn("owner")
        #expect(table.hiddenColumns == ["kind", "owner"])
        #expect(table.visibleColumnIndices(ids) == [0, 2])
        #expect(table.reorderVisible(declaredIDs: ids, from: 0, to: 1) == true)
        #expect(table.columnOrder == ["kind", "size", "name", "owner"])
        #expect(table.visibleColumnIndices(ids) == [2, 0])
        #expect(table.toggleColumnVisibility("owner") == true)
        table.showColumn("kind")
        #expect(table.visibleColumnIndices(ids) == [1, 2, 0, 3])
        table.setColumnOrder(["other", "size", "size", "kind"])
        #expect(table.visibleColumnIndices(ids) == [2, 1, 0, 3])
        #expect(table.reorderVisible(declaredIDs: ids, from: 1, to: 1) == false)
        #expect(table.reorderVisible(declaredIDs: ids, from: 1, to: 9) == false)
        table.resetColumnOrder()
        #expect(table.visibleColumnIndices(ids) == [0, 1, 2, 3])
    }

    @Test func widthBoundsAndGripRollback() throws {
        let spec = TableColumnSpec("name", label: "Name").resizable().widthBounds(60, 400).defaultWidth(140)
        let invalid = spec.widthBounds(.nan, .infinity).defaultWidth(.nan)
        #expect(invalid.defaultWidth == nil && invalid.minWidth == 40 && invalid.maxWidth == 1_000)
        let bytes = try JSONEncoder().encode(invalid)
        let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(object["default_width"] is NSNull)
        #expect(try JSONDecoder().decode(TableColumnSpec.self, from: bytes) == invalid)
        #expect(clampColumnWidth(.nan, min: 42, max: 48) == 42)
        #expect(clampColumnWidth(55, min: 42, max: 40) == 42)
        #expect(targetColumnSlot(widths: [40, 80, 120], from: 0, dx: 60) == 0)
        #expect(targetColumnSlot(widths: [40, 80, 120], from: 0, dx: 61) == 1)
        #expect(targetColumnSlot(widths: [40, 80, 120], from: 2, dx: -160) == 0)
        #expect(targetColumnSlot(widths: [], from: 2, dx: -160) == 2)

        func event(_ phase: DragPhase, dx: Float, cancel: Bool = false) -> Drag {
            Drag(window: Vec2(dx + 100, 8), local: Vec2(dx, 8), delta: Vec2(dx, 0), startLocal: .zero,
                 size: Vec2(4, 20), phase: phase, isCancelled: cancel)
        }
        var state = Headless.TableState()
        #expect(state.effectiveColumnWidth(spec) == 140)
        #expect(state.stepResize(spec, laidOut: 120, drag: event(.down, dx: 0)) == nil)
        #expect(state.activeResizeColumn == "name")
        #expect(state.stepResize(spec, drag: event(.move, dx: 0)) == .set(120))
        #expect(state.stepResize(spec, drag: event(.move, dx: 7)) == .set(127))
        #expect(state.columnWidth("name") == 127)
        #expect(state.stepResize(spec, drag: event(.up, dx: 7, cancel: true)) == .reset)
        #expect(state.columnWidth("name") == nil && state.activeResizeColumn == nil)
        #expect(state.setColumnWidth("name", width: 600, min: 60, max: 400) == 400)
        state.stepResize(spec, drag: event(.down, dx: 0))
        #expect(state.stepResize(spec, drag: event(.move, dx: -300)) == .set(100))
        #expect(state.stepResize(spec, drag: event(.up, dx: -300, cancel: true)) == .set(400))
        state.stepResize(spec, drag: event(.down, dx: 0))
        #expect(state.stepResize(spec, drag: event(.up, dx: -360)) == .set(60))
    }

    @Test func rowsUseStableIDsForShiftAndCommandSelection() {
        var state = Headless.TableState()
        let ids = ["a", "b", "é", "e\u{301}", "z"]
        func click(_ index: Int, _ mods: Mods = .none) -> Int? {
            state.clickRow(rowCount: ids.count, index: index, multi: true, mods: mods, idAt: { ids[$0] })?.anchor
        }
        #expect(click(-1) == nil && click(ids.count) == nil)
        #expect(click(1) == 1)
        #expect(click(4, .init(shift: true)) == 1)
        #expect(state.selectedRowCount == 4)
        #expect(state.rowCursor == "z" && state.focusedRow == 4)
        #expect(click(2, .init(cmd: true)) == 2)
        #expect(!state.isRowSelected(ids[2]) && state.isRowSelected(ids[3]))
        state.hideColumn(ids[2])
        state.setSort((ids[2], .ascending))
        #expect(!state.isColumnHidden(ids[3]) && state.sortFor(ids[3]) == nil)
        #expect(click(0, .init(shift: true)) == 2)
        #expect(state.selectedRows == ["a", "b", "é"])
        state.clearRowSelection()
        #expect(state.selectedRowCount == 0 && state.rowCursor == nil)
    }

    @Test func rectangularNavigationAndMirroring() {
        var model = Headless.TableState()
        func key(_ value: Key, mods: Mods = .none, direction: Direction = .auto) -> CellCoord? {
            model.handleCellKey(KeyEvent(key: value, mods: mods), direction: direction, rows: 10, cols: 3, pageRows: 4)
        }
        #expect(key(.arrowRight) == CellCoord(row: 0, col: 1))
        #expect(key(.arrowLeft, direction: .rtl) == CellCoord(row: 0, col: 2))
        #expect(key(.pageDown, mods: .init(shift: true)) == CellCoord(row: 4, col: 2))
        #expect(key(.home, mods: .init(shift: true)) == CellCoord(row: 4, col: 0))
        #expect(model.cells.range?.0 == CellCoord(row: 0, col: 0))
        #expect(model.cells.range?.1 == CellCoord(row: 4, col: 2))
        #expect(model.focusedRow == 4)
        #expect(key(.end, mods: .init(cmd: true)) == CellCoord(row: 9, col: 2))
        #expect(key(.pageUp, mods: .init(alt: true)) == nil)
        #expect(key(.arrowDown, mods: .init(logo: true)) == nil)
        #expect(key(.pageUp) == CellCoord(row: 5, col: 2))
        model.cells.select(CellCoord(row: 999, col: 999))
        #expect(key(.pageDown) == CellCoord(row: 9, col: 2))
        model.cells.clear()
        #expect(model.cells.range == nil)
    }

    @Test func disclosureHonorsDepthOverridesAndRepeat() {
        let outline: [TableRowNesting] = [
            .branch(0, expanded: true), .leaf(1), .branch(1, expanded: false), .leaf(2).parent(0)
        ]
        func action(_ key: Key, at row: Int, rtl: Bool = false, repeating: Bool = false) -> TreeGridKeyAction {
            decideTreeGridKey(KeyEvent(key: key), direction: rtl ? .rtl : .ltr, keyRepeat: repeating,
                              cursorRow: row, len: outline.count, nestingAt: { outline[$0] })
        }
        #expect(action(.arrowRight, at: 0) == .move(target: 1))
        #expect(action(.arrowRight, at: 1) == .ignored)
        #expect(action(.arrowLeft, at: 1) == .move(target: 0))
        #expect(action(.arrowLeft, at: 3) == .move(target: 0))
        #expect(action(.arrowLeft, at: 2, rtl: true) == .toggle(row: 2, open: true))
        #expect(action(.arrowLeft, at: 2, rtl: true, repeating: true) == .consume)
        #expect(action(.arrowLeft, at: 0) == .toggle(row: 0, open: false))
        #expect(action(.arrowLeft, at: 0, repeating: true) == .consume)
        #expect(firstChildRow(parent: 2, parentDepth: 1, len: 4, nestingAt: { outline[$0] }) == nil)
    }

    struct App {
        var table = Headless.TableState()
        var count = 300
        var sorts: [SortDir?] = []
        var selected: [String] = []
    }

    private func runtime(erased: Bool, plain: Bool = false) -> Runtime<App> {
        var initial = App()
        initial.table.hideColumn("owner")
        initial.table.setColumnOrder(["qty", "owner", "name"])
        initial.table.setColumnWidth("qty", width: 100, min: 40, max: 200)
        let rt = Runtime(state: initial, viewport: Vec2(340, 180)) { state, _ in
            var table = Headless.Table<App>("items").label("Inventory")
                .role(plain ? .table : .treeGrid).container(col().size(320, 160))
                .headerRow(row().h(24)).column(.init("name", label: "Name").sortable().resizable())
                .columns([TableColumnSpec("qty", label: "Qty").sortable(), .init("owner", label: "Owner")])
                .estimatedRowHeight(24).pageRows(8).multiSelect().cycleSort().version(7)
                .rowCount(state.count).showHeader(!plain)
                .renderHeader { info in
                    #expect(info.colIndex == info.visibleIndex + 1)
                    if info.column.id == "qty" { #expect(info.width == 100 && info.visibleIndex == 0) }
                    return row().size(info.width ?? 120, 24).child(text(info.column.label))
                }
            if erased {
                table = table.stateLens(get: { $0.downcast(App.self).table }, lens: Headless.Lens(\App.table))
                    .rowIDErased { _, i in "entry\(i)" }
                    .rowNestingErased { _, i in i == 0 ? .branch(0, expanded: true) : .leaf(1) }
                    .renderRowErased { _, info in
                        row().size(240, 24).child(ariaCell(text(info.id), interactiveGrid: true, colIndex: 1))
                    }
                    .onSortHandler(.fromErased { state, id, dir, _ in
                        #expect(id == "name")
                        state.downcast(App.self) { $0.sorts.append(dir) }
                    })
                    .onRowSelectHandler(.fromErased { state, id, _ in state.downcast(App.self) { $0.selected.append(id) } })
            } else {
                table = table.state(\.table).rowID { _, i in "entry\(i)" }
                    .rowNesting { _, i in i == 0 ? .branch(0, expanded: true) : .leaf(1) }
                    .renderRow { app, info in
                        #expect(info.rowIndex == info.index + (plain ? 1 : 2))
                        #expect(info.focused == (app.table.focusedRow == info.index))
                        return row().size(240, 24).child(ariaCell(text(info.id), interactiveGrid: !plain, colIndex: 1))
                    }
                    .onSort { app, _, dir, _ in app.sorts.append(dir) }
                    .onRowSelect { app, id, _ in app.selected.append(id) }
            }
            return table.build(state.table)
        }
        rt.setFullKeyboardAccess(true)
        rt.frame(at: 0)
        return rt
    }

    @Test(arguments: [false, true])
    func lazyHeaderSortAndRowPress(_ erased: Bool) throws {
        let rt = runtime(erased: erased)
        #expect(rt.element(byKey: "items")?.role == .treeGrid)
        #expect(rt.element(byKey: "items-row-entry0")?.role == .row)
        #expect(rt.element(byKey: "items-row-entry299") == nil)
        #expect(rt.element(byKey: "items-col-name")?.role == .columnHeader)
        #expect(rt.element(byKey: "items-col-owner") == nil)
        let dump = rt.accessibilityJSON(pretty: false)
        #expect(dump.contains("Inventory"))
        #expect(dump.contains(#""level":2"#))
        #expect(dump.contains(#""states":["expanded"]"#))
        #expect(dump.contains(#""rowCount":301"#))
        #expect(dump.contains(#""columnCount":2"#))
        try rt.tryClick("items-col-name")
        rt.frame(at: 0.1)
        #expect(rt.state.sorts == [.ascending])
        #expect(rt.state.table.sortFor("name") == .ascending)
        #expect(rt.accessibilityJSON(pretty: false).contains(#""sort":"ascending""#))
        try rt.tryClick("items-col-name")
        rt.frame(at: 0.2)
        try rt.tryClick("items-col-name")
        rt.frame(at: 0.3)
        #expect(rt.state.sorts == [.ascending, .descending, nil])
        try rt.tryClick("items-row-entry1")
        rt.frame(at: 0.4)
        #expect(rt.state.selected == ["entry1"])
        #expect(rt.state.table.selectedRows == ["entry1"])
        #expect(rt.state.table.focusedRow == 1)
        #expect(rt.focusedKey == "items")
        // A row press also moves the active grid cell. Keyboard navigation
        // continues from that row, including when the renderer uses plain cells.
        #expect(rt.state.table.activeCell == CellCoord(row: 1, col: 0))
        #expect(!rt.state.table.isCellDragging)
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.45)
        #expect(rt.state.table.activeCell == CellCoord(row: 1, col: 1))
        _ = rt.keyDown(KeyEvent(key: .pageDown), at: 0.5)
        #expect(rt.state.table.activeCell == CellCoord(row: 9, col: 1))

        let fresh = runtime(erased: erased)
        fresh.update(at: 0.01) { _, tx in tx.focus("items", ring: true) }
        fresh.frame(at: 0.01)
        _ = fresh.keyDown(KeyEvent(key: .arrowRight), at: 0.02)
        _ = fresh.keyDown(KeyEvent(key: .pageDown), at: 0.03)
        #expect(fresh.state.table.activeCell == CellCoord(row: 8, col: 1))
    }

    @Test func plainTableAndOverriddenGrowth() {
        let spec = GrowthSpec(spring: .init(duration: 0.18, bounce: 0), edge: .fastFeather)
        #expect(Headless.Table<App>("items").growthSpec == .default)
        #expect(Headless.Table<App>("items").growth(spec).growthSpec == spec)
        let rt = runtime(erased: false, plain: true)
        #expect(rt.element(byKey: "items")?.role == .table)
        #expect(rt.element(byKey: "items-header") == nil)
        #expect(rt.element(byKey: "items-row-entry0") != nil)
    }
}
