import Foundation
import Rune
import RuneKit
import Testing

@Suite("Headless table cell selection and reveal")
struct HeadlessTableCellTests {
    private struct App {
        var table = Headless.TableState()
        var selected: [CellCoord] = []
        var ownPress = 0
    }

    private func coord(_ row: Int, _ col: Int) -> CellCoord { CellCoord(row: row, col: col) }
    private func cell(_ row: Int, _ col: Int) -> String { tableCellKey("grid", coord(row, col)) }

    private func node(_ rt: Runtime<App>, _ key: String) throws -> [String: Any] {
        let report = try JSONSerialization.jsonObject(with: Data(rt.accessibilityJSON(pretty: false).utf8))
        func find(_ node: [String: Any]) -> [String: Any]? {
            if node["key"] as? String == key { return node }
            for child in (node["children"] as? [[String: Any]]) ?? [] {
                if let hit = find(child) { return hit }
            }
            return nil
        }
        let tree = try #require(report as? [String: Any])
        return try #require(find(tree), "missing accessibility node \(key)")
    }

    private func visible(_ rt: Runtime<App>, _ row: String, in viewport: String) throws {
        let vp = try #require(rt.element(byKey: viewport)?.rect)
        let rect = try #require(rt.element(byKey: row)?.rect)
        #expect(rect[1] >= vp[1] - 1 && rect[1] + rect[3] <= vp[1] + vp[3] + 1)
    }

    private func grid(
        state: App = App(), count: Int = 5, focusKey: String = "grid", erased: Bool = false
    ) -> Runtime<App> {
        let rt = Runtime(state: state, viewport: Vec2(340, 240)) { app, _ in
            var table = Headless.Table<App>("grid").label("Spreadsheet")
                .container(col().key(focusKey).size(320, 144)).state(\.table)
                .columns(["a", "b", "c"].map { TableColumnSpec($0, label: $0.uppercased()) })
                .rowCount(count).estimatedRowHeight(24).pageRows(10)
                .rowID { _, i in "r\(i)" }
                .renderHeader { header in row().size(100, 24).child(text(header.column.label)) }
                .renderRow { app, r in
                    #expect(r.cells == app.table.cells)
                    #expect(r.activeCol == app.table.cells.activeCol(forRow: r.index))
                    var line: El<App> = row().size(300, 24)
                    for col in 0...2 {
                        let point = CellCoord(row: r.index, col: col)
                        #expect(r.cellKey(col) == tableCellKey("grid", point))
                        #expect(r.isCellActive(col) == app.table.isCellActive(point))
                        #expect(r.isCellSelected(col) == app.table.isCellSelected(point))
                        #expect((r.selectedColRange?.contains(col) == true) == app.table.isCellSelected(point))
                        let base: El<App> = row().key("original-\(r.id)-\(col)").size(100, 24)
                            .child(text("\(r.id)-\(col)")).onPress { s, _ in s.ownPress += 1 }
                        line = line.child(r.cell(base, col))
                    }
                    return line
                }
            if erased {
                table = table.onCellSelectHandler(.fromErased { state, coord, _ in
                    state.downcast(App.self) { $0.selected.append(coord) }
                })
            } else {
                table = table.onCellSelect { s, coord, _ in s.selected.append(coord) }
            }
            let plain = Headless.Table<App>("static").role(.table)
                .container(col().size(240, 72)).rowCount(1).showHeader(false)
                .column(.init("a", label: "A")).renderRow { _, r in
                    row().size(200, 24).child(r.cellWithSpan(
                        row().key("authored-cell").size(100, 24).child(text("Static")), 0, 2))
                }.build(app.table)
            return col().size(340, 240).child(table.build(app.table)).child(plain)
        }
        rt.frame(at: 0)
        return rt
    }

    @Test func pressExtendAndRowQueries() {
        var selection = CellSelection()
        selection.extend(to: coord(1, 3))
        #expect(selection.anchor == coord(1, 3))
        selection.press(coord(3, 1), mods: .init(shift: true))
        #expect(selection.isActive(coord(3, 1)))
        #expect(selection.activeCol(forRow: 3) == 1)
        #expect(selection.activeCol(forRow: 2) == nil)
        #expect(selection.selectedCols(forRow: 2)?.0 == 1)
        #expect(selection.selectedCols(forRow: 2)?.1 == 3)
        #expect(selection.selectedCols(forRow: 0) == nil)
        #expect(selection.contains(coord(2, 2)))
        #expect(!selection.contains(coord(1, 0)))
        #expect(!selection.contains(coord(4, 1)))
        selection.press(coord(0, 2), mods: .none)
        #expect(selection.active == coord(0, 2))
        #expect(selection.anchor == coord(0, 2))
    }

    @Test func nativeHomeEndModifiersAndUnrelatedKeys() {
        var cells = CellSelection()
        func key(_ key: Key, _ mods: Mods) -> CellCoord? {
            cells.handleKey(.init(key: key, mods: mods), rows: 20, cols: 5, pageRows: 4)
        }
        for mods in [Mods(ctrl: true, cmd: true), .init(cmd: true, logo: true), .init(ctrl: true), .init(logo: true)] {
            #expect(key(.end, mods) == coord(19, 4))
            #expect(key(.home, mods) == coord(0, 0))
            #expect(key(.arrowRight, mods) == nil)
            #expect(key(.pageDown, mods) == nil)
        }
        #expect(key(.end, .init(alt: true)) == nil)
        #expect(key(.end, .init(shift: true, cmd: true, logo: true)) == coord(19, 4))
        #expect(cells.anchor == coord(0, 0))
    }

    @Test func standaloneRenderStateRetainsInitializerAndHasNoBindings() {
        let row = Headless.TableRowRenderState(index: 2, rowIndex: 4, id: "r2",
                                                selected: true, focused: false, nesting: nil)
        #expect(row.cells == CellSelection())
        #expect(row.activeCol == nil && row.selectedCols == nil && row.selectedColRange == nil)
        #expect(!row.isCellActive(0) && !row.isCellSelected(0))
        #expect(row.index == 2 && row.rowIndex == 4 && row.selected && !row.focused)
    }

    @Test func virtualNavigationRevealsActiveCellAndRow() throws {
        let rt = grid(count: 200)
        #expect(rt.element(byKey: "grid-row-r0") != nil)
        #expect(rt.element(byKey: "grid-row-r199") == nil)
        #expect(rt.scrollOffsetF64(forKey: "grid-viewport")?.y == 0)
        rt.update(at: 0.01) { _, tx in tx.focus("grid", ring: true) }
        rt.frame(at: 0.01)
        var now: Double = 0.02
        func key(_ key: Key, mods: Mods = .none) {
            _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: now)
            rt.frame(at: now)
            now += 1 / 60
        }
        for _ in 0..<15 { key(.arrowDown) }
        #expect(rt.state.table.activeCell == coord(15, 0))
        #expect((rt.scrollOffsetF64(forKey: "grid-viewport")?.y ?? 0) > 0)
        try visible(rt, "grid-row-r15", in: "grid-viewport")
        for _ in 0..<3 { key(.pageDown) }
        rt.frame(at: now)
        #expect(rt.state.table.activeCell == coord(45, 0))
        try visible(rt, "grid-row-r45", in: "grid-viewport")
        key(.end, mods: .init(cmd: true, logo: true))
        rt.frame(at: now)
        #expect(rt.state.table.activeCell == coord(199, 2))
        try visible(rt, "grid-row-r199", in: "grid-viewport")
        #expect(try node(rt, "grid")["activeDescendant"] as? String == cell(199, 2))
        key(.home, mods: .init(ctrl: true, cmd: true))
        rt.frame(at: now)
        #expect(rt.state.table.activeCell == coord(0, 0))
        try visible(rt, "grid-row-r0", in: "grid-viewport")
    }

    @Test func nonVirtualTableUsesScopedReveal() throws {
        let rt = Runtime(state: App(), viewport: Vec2(260, 120)) { _, _ in
            var body: El<App> = col().wFull()
            for i in 0..<30 {
                body = body.child(row().key("r-\(i)").size(240, 24).child(text("Row \(i)")))
            }
            return ariaTable(col().key("plain-grid").size(240, 96).focusable(true),
                             label: "Plain", rowCount: 30, colCount: 2)
                .onKey { s, ev, tx in
                    s.table.handleCellKeyAndReveal(ev, direction: tx.keyDirection(), rows: 30, cols: 2, pageRows: 8,
                                                   scope: "plain-grid", rowKey: { "r-\($0)" }, tx: &tx) != nil
                }
                .child(col().key("plain-vp").wFull().grow(1).scrollY().child(body))
        }
        rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("plain-grid", ring: true) }
        rt.frame(at: 0.01)
        for t in [0.1, 0.2] {
            _ = rt.keyDown(KeyEvent(key: .pageDown), at: t)
            rt.frame(at: t)
        }
        #expect(rt.state.table.activeCell == coord(16, 0))
        #expect((rt.scrollOffsetF64(forKey: "plain-vp")?.y ?? 0) > 0)
        try visible(rt, "r-16", in: "plain-vp")
    }

    @Test func cellsHaveStableActiveDescendantsAndExplicitSelection() throws {
        var initial = App()
        initial.table.pressCell(coord(1, 1))
        initial.table.dragOverCell(coord(2, 2))
        initial.table.endCellDrag()
        let rt = grid(state: initial, focusKey: "author-grid")
        #expect(try node(rt, "author-grid")["activeDescendant"] as? String == cell(2, 2))
        for r in 0..<4 {
            for c in 0..<3 {
                let report = try node(rt, cell(r, c))
                let states = try #require(report["states"] as? [String])
                let selected = (1...2).contains(r) && (1...2).contains(c)
                #expect(states.contains(selected ? "selected" : "unselected"))
                #expect(report["columnIndex"] as? Int == c + 1)
                #expect(rt.element(byKey: cell(r, c))?.role == .gridCell)
            }
        }
        #expect(rt.element(byKey: "original-r2-2") == nil)
        #expect(rt.element(byKey: "authored-cell")?.role == .cell)
        let plain = try node(rt, "authored-cell")
        #expect(plain["columnSpan"] as? Int == 2)
        let states = plain["states"] as? [String] ?? []
        #expect(!states.contains("selected") && !states.contains("unselected"))
    }

    @Test(arguments: [false, true])
    func clickShiftAndDragSelectRectangles(_ erased: Bool) throws {
        let rt = grid(focusKey: "custom-focus", erased: erased)
        func point(_ r: Int, _ c: Int) throws -> Vec2 {
            let a = try #require(rt.element(byKey: cell(r, c))?.rect)
            return Vec2(a[0] + a[2] / 2, a[1] + a[3] / 2)
        }
        func click(_ p: Vec2, _ mods: Mods, _ t: Double) {
            rt.pointerMove(to: p, at: t)
            rt.pointerDown(at: p, mods: mods, at: t + 0.01)
            rt.pointerUp(at: p, at: t + 0.02)
            rt.frame(at: t + 0.03)
        }
        try click(point(1, 0), .none, 0.1)
        #expect(rt.state.table.activeCell == coord(1, 0))
        #expect(rt.state.table.cells.anchor == coord(1, 0))
        #expect(rt.state.table.focusedRow == 1)
        #expect(rt.state.selected == [coord(1, 0)])
        #expect(rt.state.ownPress == 1)
        #expect(rt.focusedKey == "custom-focus")
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 0.2)
        rt.frame(at: 0.2)
        #expect(rt.state.table.activeCell == coord(1, 1))
        try click(point(3, 2), .init(shift: true), 0.3)
        #expect(rt.state.table.cells.anchor == coord(1, 1))
        #expect(rt.state.table.activeCell == coord(3, 2))
        #expect(rt.state.table.isCellSelected(coord(2, 1)))
        #expect(!rt.state.table.isCellSelected(coord(2, 0)))
        #expect(try node(rt, "custom-focus")["activeDescendant"] as? String == cell(3, 2))
        let from = try point(0, 2)
        let to = try point(2, 0)
        rt.pointerMove(to: from, at: 0.4)
        rt.pointerDown(at: from, at: 0.41)
        rt.frame(at: 0.41)
        #expect(rt.state.table.activeCell == coord(0, 2))
        #expect(rt.state.table.isCellDragging)
        rt.pointerMove(to: to, at: 0.42)
        rt.frame(at: 0.42)
        #expect(rt.state.table.cells.anchor == coord(0, 2))
        #expect(rt.state.table.activeCell == coord(2, 0))
        #expect(rt.state.table.cells.range?.0 == coord(0, 0))
        #expect(rt.state.table.cells.range?.1 == coord(2, 2))
        rt.pointerUp(at: to, at: 0.43)
        rt.frame(at: 0.43)
        #expect(!rt.state.table.isCellDragging)
        rt.pointerMove(to: try point(4, 1), at: 0.45)
        rt.frame(at: 0.45)
        #expect(rt.state.table.activeCell == coord(2, 0))
        #expect(rt.state.selected.last == coord(2, 0))
    }
}
