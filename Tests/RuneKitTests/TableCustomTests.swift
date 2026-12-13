import Testing
import Rune
@testable import RuneKit

@Suite("Table headers, natural row heights and tree-grid navigation")
struct TableCustomTests {
    private final class Calls {
        var headers = Set<String>()
        var heights = 0
        var cells: [String] = []
    }
    private struct App {
        var table = TableState(key: "files")
        var calls = Calls()
        var selected = [String]()
        var toggled = [Bool]()
        var presses = 0
        var tick = 0
        var auto = false
        var open = true
        var overrides: [Float?] = []
        var heights: [Float] = []
        var version: Int?
    }

    private func frames(_ rt: Runtime<App>, count: Int = 3, at start: Double = 0) {
        for i in 0..<count { rt.frame(at: start + Double(i) / 60) }
    }

    private func match(_ rt: Runtime<App>, _ path: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix(path) }, "Missing \(path)")
    }

    private func click(_ rt: Runtime<App>, _ element: ElementInfo, at time: Double) {
        let r = element.visible
        let x = r[0] + r[2] / 2, y = r[1] + r[3] / 2
        rt.pointerMove(to: Vec2(x, y), at: time)
        rt.pointerDown(at: Vec2(x, y), at: time + 0.001)
        rt.pointerUp(at: Vec2(x, y), at: time + 0.002)
        frames(rt, at: time + 0.01)
    }

    @Test func rowHeightResolution() {
        #expect(TableRowHeight.resolve(nil, auto: false, fallback: 28) == .fixed(28))
        #expect(TableRowHeight.resolve(nil, auto: true, fallback: 28) == .auto(min: 28))
        #expect(TableRowHeight.resolve(.some(nil), auto: false, fallback: 28) == .auto(min: 28))
        #expect(TableRowHeight.resolve(.some(.nan), auto: false, fallback: 28) == .auto(min: 28))
        #expect(TableRowHeight.resolve(.some(-50), auto: true, fallback: 28) == .auto(min: 0))
        #expect(TableRowHeight.resolve(.some(40), auto: true, fallback: 28) == .auto(min: 40))
        #expect(TableRowHeight.resolve(.some(40), auto: false, fallback: 28) == .fixed(40))
        let style = TableStyle.fromKit(Kit.neutral(dark: false).withTextScale(1.5))
        #expect(style.rowHeight == 42 && style.headerHeight == 45)
    }

    private func heightsRuntime(_ app: App) -> Runtime<App> {
        Runtime(state: app, viewport: Vec2(360, 240)) { state, cx in
            var table = TableView<App>(\.table, len: { $0.heights.count }, rowID: { _, i in "r\(i)" })
                .column(TableCol("id", "ID").width(80))
                .column(TableCol("body", "Body").flex(1))
                .virtualOverscan(0.5, 0.25).autoRowHeight(state.auto)
                .cell { state, i, column in
                    if column == "id" { return .text("r\(i)") }
                    return .el(el().key("box-\(i)").size(120, state.heights[i]))
                }
            if !state.overrides.isEmpty {
                table = table.virtualRowHeights { state, i in
                    state.calls.heights += 1
                    return state.overrides[i]
                }
            }
            if let version = state.version { table = table.virtualRowHeightsVersion(version) }
            return table.build(state, cx: cx, kit: .neutral(dark: true)).h(240)
        }
    }

    @Test func fixedAutoAndFallbackRows() throws {
        var initial = App()
        initial.heights = [12, 12, 76, 12]
        let plain = heightsRuntime(initial)
        frames(plain)
        let fixed = try #require(plain.element(byKey: "r2"))
        #expect(abs(fixed.rect[3] - 28) < 0.5)
        initial.overrides = [52, nil, nil, 20]
        let rt = heightsRuntime(initial)
        frames(rt)
        func check(_ heights: [Float]) throws {
            for (i, height) in heights.enumerated() {
                let r = try #require(rt.element(byKey: "r\(i)"))
                #expect(abs(r.rect[3] - height) < 0.5, "r\(i) got \(r.rect[3]), expected \(height)")
            }
        }
        try check([52, 28, 76, 20])
        rt.update { state, tx in
            state.heights[0] = 74
            state.heights[3] = 10
            state.auto = true
            tx.instant()
        }
        frames(rt, at: 1)
        try check([74, 28, 76, 20])
    }

    @Test func versionedHeightsSkipOffscreenScansAndReachTheNewExtent() throws {
        var initial = App()
        initial.heights = Array(repeating: 10, count: 200)
        initial.overrides = (0..<200).map { $0.isMultiple(of: 2) ? 30 : 50 }
        initial.version = 1
        let rt = heightsRuntime(initial)
        frames(rt)
        #expect(rt.state.calls.heights >= 200)
        rt.state.calls.heights = 0
        rt.update { state, _ in state.tick += 1 }
        frames(rt, count: 1, at: 0.5)
        #expect(rt.state.calls.heights < 40)
        rt.state.calls.heights = 0
        rt.update { state, tx in
            state.overrides = Array(repeating: 40, count: 200)
            state.version = 2
            tx.instant()
        }
        frames(rt, at: 1)
        #expect(rt.state.calls.heights >= 200)
        let rows = try #require(rt.element(byKey: "files-rows"))
        let first = try #require(rt.element(byKey: "r0"))
        #expect(abs(rows.rect[3] - 8_000) < 1)
        #expect(abs(first.rect[3] - 40) < 0.5)
        #expect(abs(rt.scrollMax64(forKey: "files-viewport").y - 7_790) < 1)
    }

    @Test(arguments: [false, true])
    func headerOverridePreservesChildInputAndOuterSort(_ standalone: Bool) throws {
        let rt = Runtime(state: App(), viewport: Vec2(440, 200)) { app, cx in
            let kit = Kit.neutral(dark: true)
            let view = TableView<App>(\.table, len: { _ in 1 }, rowID: { _, _ in "row0" })
                .column(TableCol("type", "Type").width(150).sortable())
                .column(TableCol("size", "Size").width(120).sortable())
                .column(TableCol("owner", "Owner").width(130))
                .headerCell { state, colID, _ in
                    state.calls.headers.insert(colID)
                    return colID == "size" ? text("Size in bytes").key("units") : nil
                }
                .headerEl("type", el().key("filter").size(40, 20).role(.button).label("Filter")
                    .onPress { app in app.presses += 1 })
                .cell { _, _, _ in .text("Value") }
            let element = standalone ? view.header(app, kit: kit) : view.build(app, cx: cx, kit: kit).h(200)
            return col().size(440, 200).child(element)
        }
        frames(rt)
        #expect(rt.state.calls.headers == ["size", "owner"])
        #expect(rt.element(byKey: "units") != nil && rt.element(byKey: "filter")?.role == .button)
        #expect(rt.accessibilityJSON(pretty: false).contains("Filter"))
        try rt.tryClick("filter")
        frames(rt, at: 0.3)
        #expect(rt.state.presses == 1 && rt.state.table.sort == nil)
        let size = try match(rt, "/@header/@size")
        #expect(size.role == .columnHeader)
        click(rt, size, at: 0.5)
        #expect(rt.state.table.sortColumn == "size" && rt.state.table.sortDir == .ascending)
        let glyph = try match(rt, "/@header/@size/@inner/@sort")
        #expect(glyph.rect[2] > 0)
        let fallback = try match(rt, "/@header/@owner/@inner/@title")
        #expect(fallback.rect[2] > 0)
    }

    @Test func virtualHeadersOnlyBuildShownColumns() {
        var initial = App()
        initial.table.hideColumn("c0")
        let rt = Runtime(state: initial, viewport: Vec2(320, 200)) { state, cx in
            var view = TableView<App>(\.table, len: { _ in 2 }, rowID: { _, i in "row-\(i)" })
                .scrollWide(true).virtualColumns(true).frozenColumns(1)
            for i in 0..<30 { view = view.column(TableCol("c\(i)", "Field \(i)").width(120)) }
            return view.headerCell { app, id, _ in
                app.calls.headers.insert(id)
                return nil
            }.build(state, cx: cx, kit: .neutral(dark: false), width: 320).h(200)
        }
        frames(rt)
        let called = rt.state.calls.headers
        #expect(called.contains("c1") && called.count < 15)
        #expect(!called.contains("c0") && !called.contains("c29"))
    }

    @Test func sidewaysArrowScrollsWithoutRebuildingTheTable() throws {
        let rt = Runtime(state: App(), viewport: Vec2(320, 200)) { app, cx in
            app.calls.heights += 1
            var table = TableView<App>(\.table, len: { _ in 100 }, rowID: { _, i in "row\(i)" })
                .scrollWide(true)
            for i in 0..<12 { table = table.column(TableCol("c\(i)", "C\(i)").width(100)) }
            return table.build(app, cx: cx, kit: .neutral(dark: true), width: 320).h(200)
        }
        // A periodic debug-only validation build would count as a second view.
        rt.checkLiveOnly(false)
        rt.setFullKeyboardAccess(true)
        frames(rt, count: 10)
        rt.update { _, tx in tx.focus("files") }
        frames(rt, count: 3, at: 0.3)
        let builds = rt.state.calls.heights
        let initial = try match(rt, "/@header/@c2")
        _ = rt.keyDown(KeyEvent(key: .arrowRight), at: 1)
        frames(rt, count: 2, at: 1)
        let moved = try match(rt, "/@header/@c2")
        #expect(abs(moved.rect[0] - initial.rect[0] + 40) < 0.5)
        #expect(rt.state.calls.heights == builds)
    }

    @Test func naturalRowsReflowAndFrozenCellsStretch() throws {
        let rt = Runtime(state: App(), viewport: Vec2(400, 260)) { app, cx in
            TableView<App>(\.table, len: { _ in 2 }, rowID: { _, i in "row\(i)" })
                .scrollWide(true).frozenColumns(1).autoRowHeight()
                .column(TableCol("id", "ID").width(60))
                .column(TableCol("note", "Note").width(120).min(60).max(500))
                .cell { _, i, column in
                    if column == "id" { return .text("#\(i)") }
                    let content = i == 0 ? String(repeating: "six words ", count: 5) : "short"
                    return .el(text(content).wrap(.wrap).shrink(1).minW(0))
                }
                .build(app, cx: cx, kit: .neutral(dark: true)).h(260)
        }
        frames(rt)
        let tall = try match(rt, "/@row0")
        let frozen = try match(rt, "/@row0/@id")
        #expect(tall.rect[3] > 40)
        #expect(abs(tall.rect[3] - frozen.rect[3]) < 0.5)
        rt.update { app, tx in app.table.setColumnWidth("note", 330); tx.instant() }
        frames(rt, at: 1)
        let compact = try match(rt, "/@row0")
        let reflowed = try match(rt, "/@row0/@id")
        #expect(compact.rect[3] + 4 < tall.rect[3])
        #expect(abs(compact.rect[3] - reflowed.rect[3]) < 0.5)
    }

    @Test func treeGridSpansAndDirectionalDisclosure() throws {
        let rt = Runtime(state: App(), viewport: Vec2(400, 200)) { app, cx in
            TableView<App>(\.table, len: { $0.open ? 3 : 2 },
                           rowID: { state, i in i == 0 ? "folder" : state.open && i == 1 ? "leaf" : "end" })
                .column(TableCol("size", "Size").width(80))
                .column(TableCol("name", "Name").flex(1))
                .rowNesting { app, i in
                    if i == 0 { return .branch(0, expanded: app.open).spanColumns() }
                    if app.open && i == 1 { return .leaf(1).parent(0) }
                    return .leaf(0)
                }
                .treeColumn("name").treeIndent(19)
                .onToggle { state, id, next, _ in
                    #expect(id == "folder")
                    state.open = next
                    state.toggled.append(next)
                }
                .onSelect { state, id, _ in state.selected.append(id) }
                .cell { state, i, col in
                    state.calls.cells.append("\(i)/\(col)")
                    return .text(col)
                }
                .build(app, cx: cx, kit: .neutral(dark: true)).h(200)
        }
        rt.setFullKeyboardAccess(true)
        frames(rt)
        #expect(rt.element(byKey: "files")?.role == .treeGrid)
        #expect(rt.state.calls.cells.contains("0/name") && !rt.state.calls.cells.contains("0/size"))
        let folder = try match(rt, "/@folder/@name")
        #expect(abs(folder.rect[2] - 400) < 1)
        let indent = try match(rt, "/@leaf/@name/@indent")
        #expect(abs(indent.rect[2] - 19) < 0.1)
        let dump = rt.accessibilityJSON(pretty: false)
        #expect(dump.contains(#""level":2"#))
        #expect(dump.contains(#""columnSpan":2"#))
        func move(_ key: Key, _ at: Double) {
            _ = rt.keyDown(KeyEvent(key: key), at: at)
            frames(rt, at: at)
        }
        move(.tab, 0.1)
        move(.home, 0.2)
        move(.arrowRight, 0.3)
        #expect(rt.state.selected == ["folder", "leaf"])
        move(.arrowLeft, 0.4)
        #expect(rt.state.table.cursor == "folder")
        move(.arrowLeft, 0.5)
        #expect(rt.state.toggled == [false])
        #expect(rt.element(byKey: "leaf") == nil)
        let chevron = try match(rt, "/@folder/@name/@chevron")
        click(rt, chevron, at: 0.7)
        #expect(rt.state.toggled == [false, true])
        #expect(rt.state.selected == ["folder", "leaf", "folder"])
        #expect(rt.focusedKey == "files")
    }
}
