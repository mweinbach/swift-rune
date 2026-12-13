import Testing
import RuneHeadless

@Suite("Standalone table and grid metadata import")
struct HeadlessTableImportTests {
    struct App { var data = TableState() }
    @Test func stateAndBuilder() {
        var data = TableState()
        let spec = TableColumnSpec("name", label: "Name").sortable().resizable()
        let table = Table<App>("db").column(spec).role(.treeGrid)
            .rowCount(4).state(\.data).label("Items").multiSelect()
        #expect(data.toggleSort("name") == SortDir.ascending)
        #expect(nextSort(current: data.sort, column: "name") == .descending)
        #expect(orderedColumnIndices(declaredIDs: ["name", "size"], order: ["size"]) == [1, 0])
        #expect(COLUMN_DRAG_SLOP == 4)
        #expect(clampColumnWidth(999, min: 20, max: 240) == 240)
        #expect(TableRowNesting.branch(1, expanded: true).spanColumns().isSpanned)
        data.cells.select(CellCoord(row: 2, col: 0))
        #expect(data.cells.range?.0.row == 2)
        _ = table.build(data)
    }
}
