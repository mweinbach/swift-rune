import Rune
import RuneKit
import Testing

/// End-to-end checks with a caller-owned flattened outline. Disclosure, row
/// selection, opening and horizontal scrolling are separate actions.
@MainActor
struct TableTreeNavigationTests {
    private struct Row {
        let id: String
        let nesting: TableRowNesting
    }
    private struct App {
        var table = TableState(key: "resources")
        var rows: [Row] = []
        var open: Set<String> = []
        var toggles: [String] = []
        var selections: [String] = []
        var activations: [String] = []
        var treeColumn = "name"
        var nested = true
        var respondsToDisclosure = true
        var rtl = false
        var wide = false
        var virtualColumns = false
        var groups = 0

        mutating func refresh() {
            rows = []
            func branch(_ id: String, _ depth: UInt32, span: Bool = false) -> Row {
                Row(id: id, nesting: .branch(depth, expanded: open.contains(id)).spanColumns(span))
            }
            if groups > 0 {
                for index in 0..<groups {
                    let id = "g\(index)"
                    rows.append(branch(id, 0))
                    if open.contains(id) {
                        for i in 0..<9 { rows.append(Row(id: "\(id)-c\(i)", nesting: .leaf(1))) }
                    }
                }
                return
            }
            rows.append(branch("g0", 0))
            if open.contains("g0") {
                rows.append(branch("sub", 1))
                if open.contains("sub") { rows.append(Row(id: "vm", nesting: .leaf(2))) }
                rows.append(Row(id: "child", nesting: .leaf(1)))
            }
            rows.append(branch("empty", 0))
            rows.append(Row(id: "solo", nesting: .leaf(0)))
            rows.append(branch("banner", 0, span: true))
            if open.contains("banner") { rows.append(Row(id: "last", nesting: .leaf(1))) }
        }
    }

    @MainActor
    private final class Driver {
        let rt: Runtime<App>
        var time = 0.0

        init(_ app: App) {
            var model = app
            model.refresh()
            let width: Float = model.wide ? 320 : 540
            rt = Runtime(state: model, viewport: Vec2(width, 380)) { state, cx in
                var table = TableView<App>(\.table, len: { $0.rows.count }, rowID: { $0.rows[$1].id })
                    .scrollWide(state.wide)
                    .virtualColumns(state.virtualColumns)
                    .frozenColumns(state.virtualColumns ? 1 : 0)
                    .onSelect { state, id, _ in state.selections.append(id) }
                    .onOpen { state, id, _ in state.activations.append(id) }
                    .cell { state, i, column in
                        let value = column == "name" ? state.rows[i].id : column == "cpu" ? "18 vCPU" : "72 GB"
                        return .text(value)
                    }
                var columns = ["name", "cpu", "ram"]
                if state.wide { columns += ["a", "b", "c", "d"] }
                for column in columns {
                    table = table.column(TableCol(column, column).width(state.wide ? 120 : 180))
                }
                if state.nested {
                    table = table.rowNesting { $0.rows[$1].nesting }.treeColumn(state.treeColumn).treeIndent(20)
                    if state.respondsToDisclosure {
                        table = table.onToggle { state, id, open, _ in
                            state.toggles.append((open ? "+" : "-") + id)
                            if open { state.open.insert(id) } else { state.open.remove(id) }
                            state.refresh()
                        }
                    }
                }
                let view = table.build(state, cx: cx, kit: .neutral(dark: true), width: width).h(380)
                return col().dir(state.rtl ? .rtl : .ltr).sizeFull().child(view)
            }
            rt.setFullKeyboardAccess(true)
            tick()
        }

        func tick(_ count: Int = 3) {
            for _ in 0..<count {
                time += 1 / 60
                _ = rt.frame(at: time)
            }
        }
        func find(_ suffix: String) -> ElementInfo? {
            rt.elements().first { !$0.exiting && $0.path.hasSuffix("/@" + suffix) }
        }
        func rect(_ suffix: String) throws -> SIMD4<Float> {
            SIMD4(try #require(find(suffix), "missing \(suffix)").rect)
        }
        func node(_ id: String, in parent: AccessibilityNode? = nil) -> AccessibilityNode? {
            let node = parent ?? rt.accessibilitySnapshot()
            if node.id == id { return node }
            for child in node.children {
                if let result = self.node(id, in: child) { return result }
            }
            return nil
        }
        func click(_ suffix: String, delay: Double = 1) throws {
            let r = try rect(suffix)
            let point = Vec2(r.x + r.z / 2, r.y + r.w / 2)
            time += delay
            rt.pointerMove(to: point, at: time)
            rt.pointerDown(at: point, at: time + 0.001)
            rt.pointerUp(at: point, at: time + 0.002)
            tick()
        }
        func key(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: time)
            tick()
        }
        func focus(_ id: String? = nil) {
            rt.update { state, tx in
                if let id { state.table.select(id) }
                tx.focus("resources")
            }
            tick()
        }
    }

    @Test func nestingIsOptInAndMetadataMatchesVisibleDepth() throws {
        let flat = Driver(App(nested: false))
        #expect(flat.node("resources")?.role == .grid)
        #expect(flat.find("g0/@name/@chevron") == nil)
        #expect(flat.node("g0")?.level == nil)
        let d = Driver(App(open: ["g0", "sub"]))
        #expect(d.node("resources")?.role == .treeGrid)
        let header = try #require(d.node("header"))
        #expect(header.level == nil && header.isExpanded == nil)
        let levels: [(String, Int, Bool?)] = [
            ("g0", 1, true), ("sub", 2, true), ("vm", 3, nil),
            ("child", 2, nil), ("empty", 1, false), ("solo", 1, nil),
        ]
        for (key, level, expanded) in levels {
            let row = try #require(d.node(key))
            // AccessibilityNode stores zero-based levels. The JSON dump adds one.
            #expect(row.level == level - 1)
            #expect(row.isExpanded == expanded)
            #expect(d.node("chevron", in: row) == nil)
        }
    }

    @Test func chevronDoubleClickNeverOpensOrSelectsTheBranch() throws {
        let d = Driver(App())
        d.focus()
        let arrow = "g0/@name/@chevron"
        try d.click(arrow)
        #expect(d.rt.focusedKey == "resources")
        #expect(d.rt.state.toggles == ["+g0"])
        try d.click(arrow)
        try d.click(arrow, delay: 0.04)
        #expect(d.rt.state.toggles == ["+g0", "-g0", "+g0"])
        #expect(d.rt.state.selections.isEmpty && d.rt.state.activations.isEmpty)
        #expect(d.rt.state.table.cursor == nil)
        try d.click("g0/@cpu")
        #expect(d.rt.state.selections == ["g0"])
        #expect(d.rt.state.table.cursor == "g0")
        try d.click("g0/@cpu")
        try d.click("g0/@cpu", delay: 0.04)
        #expect(d.rt.state.activations == ["g0"])
        d.key(.enter)
        #expect(d.rt.state.activations == ["g0", "g0"])
        try d.click("solo/@name/@chevron")
        #expect(d.rt.state.table.cursor == "solo")
        #expect(d.rt.state.toggles.count == 3)
        let readOnly = Driver(App(respondsToDisclosure: false))
        try readOnly.click(arrow)
        #expect(readOnly.rt.state.selections.isEmpty && readOnly.rt.state.table.cursor == nil)
    }

    @Test(arguments: [false, true])
    func treeKeysAndIndentMirrorInRTL(_ rtl: Bool) throws {
        let d = Driver(App(rtl: rtl))
        let forward: Key = rtl ? .arrowLeft : .arrowRight
        let back: Key = rtl ? .arrowRight : .arrowLeft
        d.focus("g0")
        d.key(forward)
        #expect(d.rt.state.toggles == ["+g0"] && d.rt.state.table.cursor == "g0")
        d.key(forward)
        #expect(d.rt.state.table.cursor == "sub" && d.rt.state.selections.last == "sub")
        d.key(forward)
        d.key(forward)
        #expect(d.rt.state.table.cursor == "vm" && d.rt.state.toggles.last == "+sub")
        let rootX = try d.rect("g0/@name/@chevron").x
        let step: Float = rtl ? -20 : 20
        #expect(abs(try d.rect("solo/@name/@chevron").x - rootX) < 0.5)
        #expect(abs(try d.rect("sub/@name/@chevron").x - rootX - step) < 0.5)
        #expect(abs(try d.rect("vm/@name/@chevron").x - rootX - 2 * step) < 0.5)
        d.key(back)
        #expect(d.rt.state.table.cursor == "sub")
        d.key(back)
        d.key(back)
        #expect(d.rt.state.table.cursor == "g0")
        d.key(back)
        #expect(d.rt.state.toggles == ["+g0", "+sub", "-sub", "-g0"])
    }

    @Test func wideGridUsesArrowsForDisclosureBeforeScrolling() throws {
        let d = Driver(App(wide: true))
        d.focus("g0")
        let x = try d.rect("header/@cpu").x
        for _ in 0..<4 { d.key(.arrowRight) }
        #expect(d.rt.state.table.cursor == "vm")
        #expect(abs(try d.rect("header/@cpu").x - x) < 0.5)
        d.key(.arrowRight)
        d.key(.arrowRight)
        #expect(try d.rect("header/@cpu").x < x - 40)
        for _ in 0..<4 { d.key(.arrowLeft) }
        #expect(d.rt.state.table.cursor == "g0")
        d.key(.arrowLeft)
        d.key(.arrowLeft)
        #expect(abs(try d.rect("header/@cpu").x - x) < 1)
        d.focus("empty")
        d.key(.arrowRight)
        d.key(.arrowRight)
        #expect(try d.rect("header/@cpu").x < x - 20)
    }

    @Test func totalsStayAlignedAndSpanTracksVisibleColumnCount() throws {
        let d = Driver(App(open: ["g0", "banner"]))
        for column in ["cpu", "ram"] {
            let total = try d.rect("g0/@" + column)
            let child = try d.rect("child/@" + column)
            #expect(abs(total.x - child.x) < 0.5 && abs(total.z - child.z) < 0.5)
        }
        let banner = try #require(d.node("banner"))
        #expect(banner.level == 0 && banner.isExpanded == true)
        #expect(d.node("name", in: banner)?.columnSpan == 3)
        #expect(d.find("banner/@cpu") == nil)
        let width = try d.rect("banner").z
        #expect(abs(try d.rect("banner/@name").z - width) < 0.5)
        try d.click("banner/@name/@chevron")
        #expect(d.rt.state.toggles == ["-banner"] && d.rt.state.selections.isEmpty)
        d.rt.update { state, _ in state.table.hideColumn("ram") }
        d.tick()
        let after = try #require(d.node("banner"))
        #expect(d.node("name", in: after)?.columnSpan == 2)
        let wide = Driver(App(wide: true, virtualColumns: true))
        let header = try #require(wide.node("banner"))
        let cell = try #require(wide.node("name", in: header))
        #expect(cell.columnIndex == 0)
        #expect(cell.columnSpan == 7)
    }

    @Test func configuredColumnFollowsReordersAndFallsBackWhenHidden() {
        let d = Driver(App(treeColumn: "cpu"))
        #expect(d.find("g0/@name/@chevron") == nil && d.find("g0/@cpu/@chevron") != nil)
        d.rt.update { state, _ in state.table.setColumnOrder(["ram", "name", "cpu"]) }
        d.tick()
        #expect(d.find("g0/@ram/@chevron") == nil && d.find("g0/@cpu/@chevron") != nil)
        d.rt.update { state, _ in state.table.hideColumn("cpu") }
        d.tick()
        #expect(d.find("g0/@ram/@chevron") != nil)
    }

    @Test func endAndParentNavigationInVirtualTree() {
        let d = Driver(App(open: Set((0..<200).map { "g\($0)" }), groups: 200))
        #expect(d.rt.state.rows.count == 2_000)
        let mounted = d.rt.elements().filter { $0.role == .row && $0.key != "header" }
        #expect(!mounted.isEmpty && mounted.count < 100)
        d.focus()
        d.key(.end)
        #expect(d.rt.state.table.cursor == "g199-c8")
        d.key(.arrowLeft)
        #expect(d.rt.state.table.cursor == "g199")
        d.key(.arrowLeft)
        #expect(d.rt.state.toggles == ["-g199"])
        #expect(d.rt.state.rows.count == 1_991)
    }
}
