import Foundation
import Testing
@testable import RuneKit
@testable import Rune
import RuneMotion

@Suite("Sync 2921 Wave 3B Table Columns, Reorder, Virtual Columns, ZoomPan/Canvas & ImageZoom Parity", .serialized)
struct Sync2921KitOverlaysTableZoomTests {

    // MARK: - Helpers

    private struct MissingTestElement: Error { let description: String }

    private final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    private func settle<S>(_ rt: Runtime<S>, start: Double = 0.0, maxFrames: Int = 30, dt: Double = 1.0 / 60.0) {
        var t = start
        for i in 0..<maxFrames {
            t += dt
            _ = rt.frame(at: t)
            if i >= 3 && rt.animSources == 0 { break }
        }
    }

    private func findAll<S>(_ rt: Runtime<S>, _ predicate: (ElementInfo) -> Bool) -> [ElementInfo] {
        rt.elements().filter { !$0.exiting && predicate($0) }
    }

    private func headers<S>(_ rt: Runtime<S>) -> [ElementInfo] {
        findAll(rt) { $0.role == .columnHeader }
    }

    private func header<S>(_ rt: Runtime<S>, _ id: String) throws -> ElementInfo {
        try #require(findAll(rt) { $0.role == .columnHeader && $0.key == id }.first)
    }

    private func findA11y(_ node: AccessibilityNode, role: ElementRole, id: String) -> AccessibilityNode? {
        if node.role == role && node.id == id { return node }
        for child in node.children {
            if let hit = findA11y(child, role: role, id: id) { return hit }
        }
        return nil
    }

    private func findA11y(_ node: AccessibilityNode, id: String) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let hit = findA11y(child, id: id) { return hit }
        }
        return nil
    }

    private func anyA11yKeyPrefix(_ node: AccessibilityNode, prefix: String) -> Bool {
        if node.id.hasPrefix(prefix) { return true }
        return node.children.contains { anyA11yKeyPrefix($0, prefix: prefix) }
    }

    private func approx(_ a: Float, _ b: Float, eps: Float = 1e-3) -> Bool {
        abs(a - b) < eps
    }

    private func approx4(_ a: [Float], _ b: [Float], eps: Float = 1e-2) -> Bool {
        a.count == 4 && b.count == 4 && (0..<4).allSatisfy { abs(a[$0] - b[$0]) < eps }
    }

    // MARK: - TableColumn Getters, Visibility & ColumnOrder Unit Tests (`table.rs`, `table/order.rs`, `table/window.rs`)

    @Test("TableCol getters reflect defaults and builders and hiding preserves resized widths (#1953)")
    func columnGettersAndHiddenVisibility() {
        let def = TableCol("name", "Name")
        #expect(def.id == "name")
        #expect(def.title == "Name")
        #expect(def.fixedWidth == nil)
        #expect(def.flexWeight == 1.0)
        #expect(def.minWidth == 48.0)
        #expect(def.maxWidth == .infinity)
        #expect(def.alignment == .start)
        #expect(!def.isSortable)
        #expect(def.isResizable)

        let fixed = TableCol("size", "Size")
            .width(96.0)
            .min(60.0)
            .max(180.0)
            .align(.end)
            .sortable()
            .resizable(false)
        #expect(fixed.fixedWidth == 96.0)
        #expect(fixed.flexWeight == nil)
        #expect(fixed.minWidth == 60.0)
        #expect(fixed.maxWidth == 180.0)
        #expect(fixed.alignment == .end)
        #expect(fixed.isSortable)
        #expect(!fixed.isResizable)

        let weighted = TableCol("desc", "Description").flex(2.5)
        #expect(weighted.fixedWidth == nil)
        #expect(weighted.flexWeight == 2.5)

        var st = TableState()
        #expect(!st.isColumnHidden("size"))
        st.setColumnWidth("size", 144.0)
        st.hideColumn("size")
        #expect(st.isColumnHidden("size"))
        #expect(st.columnWidth("size") == 144.0)
        st.showColumn("size")
        #expect(!st.isColumnHidden("size"))
        #expect(st.columnWidth("size") == 144.0)
        st.setColumnHidden("size", true)
        #expect(st.isColumnHidden("size"))
        st.setColumnHidden("size", false)
        #expect(!st.isColumnHidden("size"))
        #expect(st.columnWidth("size") == 144.0)
    }

    @Test("Column reorder targetSlot, press slop, lost release, unknown ids and hidden preservation (table/order.rs)")
    func columnOrderUnitTests() {
        let w: [Float] = [100, 100, 100]
        #expect(TableState.targetSlot(widths: w, from: 0, dx: 40) == 0)
        #expect(TableState.targetSlot(widths: w, from: 0, dx: 90) == 0)
        #expect(TableState.targetSlot(widths: w, from: 0, dx: 110) == 1)
        #expect(TableState.targetSlot(widths: w, from: 0, dx: 260) == 2)
        #expect(TableState.targetSlot(widths: w, from: 2, dx: -160) == 1)
        #expect(TableState.targetSlot(widths: w, from: 2, dx: -210) == 0)
        #expect(TableState.targetSlot(widths: w, from: 1, dx: -1000) == 0)

        let cols = ["a", "b", "c", "d"].map { TableCol($0, $0.uppercased()) }
        var st = TableState()
        // Slop check
        let downRes = st.reorderStep(cols, index: 0, event: ColumnDragEvent(phase: .down, at: Vec2(50, 10), dx: 0, cancelled: false))
        #expect(downRes == nil)
        _ = st.reorderStep(cols, index: 0, event: ColumnDragEvent(phase: .move, at: Vec2(53, 10), dx: 3, cancelled: false))
        #expect(st.holdingColumn && st.draggedColumn == nil)
        let upRes = st.reorderStep(cols, index: 0, event: ColumnDragEvent(phase: .up, at: Vec2(53, 10), dx: 3, cancelled: false))
        #expect(upRes == nil)
        #expect(!st.holdingColumn)

        // Lost release detection
        _ = st.reorderStep(cols, index: 0, event: ColumnDragEvent(phase: .down, at: Vec2(50, 10), dx: 0, cancelled: false))
        _ = st.reorderStep(cols, index: 0, event: ColumnDragEvent(phase: .move, at: Vec2(90, 10), dx: 40, cancelled: false))
        #expect(st.draggedColumn?.0 == 0 && st.draggedColumn?.1 == 40)
        let lost1 = st.columnPointer(Vec2(120, 10))
        let lost2 = st.columnPointer(Vec2(150, 10))
        #expect(!lost1, "one unheard move is normal")
        #expect(lost2, "second unheard move detects lost release")
        #expect(!st.holdingColumn && st.draggedColumn == nil)
        #expect(st.columnOrder.isEmpty)

        // Unknown IDs skipped, unlisted appended
        st.setColumnOrder(["c", "zzz", "a", "c"])
        #expect(st.visibleColumns(cols).map(\.id) == ["c", "a", "b", "d"])
        st.resetColumnOrder()
        #expect(st.visibleColumns(cols).map(\.id) == ["a", "b", "c", "d"])

        // Hidden column stays beside neighbours during moveColumn
        st.hideColumn("b")
        st.moveColumn(cols, from: 0, to: 2)
        #expect(st.visibleColumns(cols).map(\.id) == ["c", "d", "a"])
        #expect(st.columnOrder == ["b", "c", "d", "a"])
        st.showColumn("b")
        #expect(st.visibleColumns(cols).map(\.id) == ["b", "c", "d", "a"])
        st.moveColumn(cols, from: 3, to: 9)
        #expect(st.columnOrder == ["b", "c", "d", "a"])
    }

    @Test("ColumnPlan windows 200 columns, preserves exact total width, pins out-of-window columns, and handles edge cases (table/window.rs)")
    func columnWindowUnitTests() throws {
        func fixedCols(_ n: Int, w: Float) -> ([TableCol], [TableColumnWidth]) {
            let cols = (0..<n).map { TableCol("c\($0)", "C\($0)").width(w) }
            let sizes = Array(repeating: TableColumnWidth.fixed(w), count: n)
            return (cols, sizes)
        }
        func planWidth(_ plan: ColumnPlan, _ widths: [Float]) -> Float {
            plan.items.reduce(0) { acc, item in
                switch item {
                case .spacer(_, let w): return acc + w
                case .col(let idx, _, _, _): return acc + widths[idx]
                }
            }
        }

        let (cols, sizes) = fixedCols(200, w: 100)
        let widths = Array(repeating: Float(100), count: 200)
        let plan = ColumnPlan.compute(
            columns: cols, sizes: sizes, scrollWide: true, virtualColumns: true,
            frozenColumns: 2, viewW: 1000, anchorX: 5000, pinned: []
        )
        #expect(plan.windowingActive && plan.frozenActive && plan.gridCoords)
        #expect(plan.totalWidth == 20_000)
        #expect(abs(planWidth(plan, widths) - 20_000) < 0.01)

        let mountedCols: [Int] = plan.items.compactMap {
            if case .col(let idx, _, _, _) = $0 { return idx }
            return nil
        }
        #expect(mountedCols.count <= 25)
        #expect(Array(mountedCols.prefix(2)) == [0, 1])
        #expect(mountedCols.contains(55))
        #expect(!mountedCols.contains(10))
        #expect(!mountedCols.contains(190))

        let band = try #require(plan.band)
        #expect(band.contains(5000))
        #expect(band.contains(5100))
        #expect(band.contains(4900))
        #expect(!band.contains(5400))
        #expect(!band.contains(4600))

        // Pinned out-of-window columns stay at exact offset
        let pinnedPlan = ColumnPlan.compute(
            columns: cols, sizes: sizes, scrollWide: true, virtualColumns: true,
            frozenColumns: 1, viewW: 1000, anchorX: 5000, pinned: [5, 180]
        )
        #expect(abs(planWidth(pinnedPlan, widths) - 20_000) < 0.01)
        var x: Float = 0
        var seen: [Int] = []
        for item in pinnedPlan.items {
            switch item {
            case .spacer(_, let w): x += w
            case .col(let idx, _, _, _):
                #expect(abs(x - Float(idx) * 100) < 0.01)
                seen.append(idx)
                x += widths[idx]
            }
        }
        #expect(seen.contains(0) && seen.contains(5) && seen.contains(55) && seen.contains(180))

        // Fitting, all-frozen, and empty tables do not window
        let (smallCols, smallSizes) = fixedCols(3, w: 100)
        let fits = ColumnPlan.compute(columns: smallCols, sizes: smallSizes, scrollWide: true, virtualColumns: true, frozenColumns: 1, viewW: 800, anchorX: 0, pinned: [])
        #expect(!fits.windowingActive && !fits.frozenActive && fits.items.count == 3)
        let allFrozen = ColumnPlan.compute(columns: smallCols, sizes: smallSizes, scrollWide: true, virtualColumns: true, frozenColumns: 10, viewW: 200, anchorX: 0, pinned: [])
        #expect(!allFrozen.windowingActive && allFrozen.frozenActive && allFrozen.items.count == 3)
        let empty = ColumnPlan.compute(columns: [], sizes: [], scrollWide: true, virtualColumns: true, frozenColumns: 2, viewW: 500, anchorX: 0, pinned: [])
        #expect(!empty.windowingActive && empty.items.isEmpty)
    }

    // MARK: - Table Integration Tests (`table.rs`, `table_columns.rs`, `table_reorder.rs`, `table_virtual_columns.rs`)

    @Test("Column resize drag lands each move on the next frame without easing (r472)")
    func columnResizeDragLandsEachMoveOnNextFrame() throws {
        struct App {
            var rows = (0..<20).map { "f\($0)" }
            var table = TableState()
        }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: App(), viewport: Vec2(500, 300), systemDark: true) { s, cx in
            col().size(500, 300).child(
                TableView<App>(\.table, len: { $0.rows.count }, rowID: { $0.rows[$1] })
                    .column(TableCol("name", "Name").flex(1).min(120).sortable())
                    .column(TableCol("size", "Size").width(100).min(60).max(180).align(.end).sortable())
                    .column(TableCol("kind", "Kind").width(80).resizable(false))
                    .cell { _, i, c in .text("\(c)-\(i)") }
                    .build(s, cx: cx, kit: k)
                    .h(300)
            )
        }
        rt.frame(at: 0)
        rt.frame(at: 1.0 / 60.0)

        let handle = try #require(findAll(rt) { $0.label == "Resize Size" }.first).rect
        let x = handle[0] + handle[2] * 0.5
        let y = handle[1] + handle[3] * 0.5
        rt.pointerDown(at: Vec2(x, y), at: 1.0)
        rt.frame(at: 1.0)
        for (step, t) in [(Float(1), 1.01), (Float(2), 1.02), (Float(3), 1.03)] {
            rt.pointerMove(to: Vec2(x + 10 * step, y), at: t)
            rt.frame(at: t)
            let want = 100 + 10 * step
            #expect(try abs(header(rt, "size").rect[2] - want) < 0.5)
            #expect(try abs(header(rt, "name").rect[2] - (500 - 80 - want)) < 0.5)
        }
        rt.pointerUp(at: Vec2(x + 30, y), at: 1.04)
        rt.frame(at: 1.04)
        #expect(rt.state.table.columnWidth("size") == 130)
    }

    @Test("Table.row hook fires secondary press across full row, preserves handlers/tooltips, and stays virtualized (#1913)")
    func rowHookAndVirtualization() throws {
        struct FileRow { var id: String; var name: String; var size: Int }
        struct RowApp {
            var files: [FileRow]
            var table = TableState(multi: true)
            var selected: [String] = []
            var opened: [String] = []
            var menus: [(String, PointerPress)] = []
        }
        var files = (0..<6).map { FileRow(id: "f\($0)", name: "file \($0) with a name long enough to cut short.rs", size: $0 * 100) }
        files[1].name = "short.rs"
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: RowApp(files: files), viewport: Vec2(500, 300), systemDark: true) { s, cx in
            col().size(500, 300).child(
                TableView<RowApp>(\.table, len: { $0.files.count }, rowID: { $0.files[$1].id })
                    .name("Files")
                    .column(TableCol("name", "Name").width(140).resizable(false))
                    .column(TableCol("size", "Size").width(80).align(.end).resizable(false))
                    .cell { s, i, c in c == "name" ? .text(s.files[i].name) : .text("\(s.files[i].size)").mono() }
                    .onSelect { s, id, _ in s.selected.append(id) }
                    .onOpen { s, id, _ in s.opened.append(id) }
                    .row { s, i, r in
                        let id = s.files[i].id
                        return r.onSecondaryClick { st, press, _ in
                            if !st.table.isSelected(id) { st.table.select(id) }
                            st.menus.append((id, press))
                        }
                    }
                    .build(s, cx: cx, kit: k)
                    .h(300)
            )
        }
        rt.frame(at: 0)
        rt.frame(at: 1.0 / 60.0)

        func rowRect(_ key: String) throws -> [Float] {
            guard let info = findAll(rt, { $0.role == .row && $0.key == key }).first else {
                throw MissingTestElement(description: "missing row \(key)")
            }
            return info.rect
        }
        func rightClick(_ x: Float, _ y: Float, at t: Double) {
            rt.secondaryDown(at: Vec2(x, y), at: t)
            rt.secondaryUp(at: Vec2(x, y), at: t + 0.01)
            rt.frame(at: t + 0.02)
        }

        // Secondary press on text cell, cell padding, and trailing empty row space
        let r0 = try rowRect("f0")
        rightClick(r0[0] + 40, r0[1] + r0[3] * 0.5, at: 0.1)
        #expect(rt.state.menus.count == 1 && rt.state.menus[0].0 == "f0")
        #expect(rt.state.table.selected == ["f0"])

        let r1 = try rowRect("f1")
        rightClick(r1[0] + 4, r1[1] + r1[3] * 0.5, at: 0.2)
        #expect(rt.state.menus.count == 2 && rt.state.menus[1].0 == "f1")

        let r2 = try rowRect("f2")
        #expect(r2[2] >= 490)
        rightClick(r2[0] + 350, r2[1] + r2[3] * 0.5, at: 0.3)
        #expect(rt.state.menus.count == 3 && rt.state.menus[2].0 == "f2")

        // Multi-selection preserved on right-click of already-selected row
        rt.pointerDown(at: Vec2(r0[0] + 40, r0[1] + r0[3] * 0.5), at: 0.4)
        rt.pointerUp(at: Vec2(r0[0] + 40, r0[1] + r0[3] * 0.5), at: 0.41)
        rt.frame(at: 0.42)
        #expect(rt.state.selected.last == "f0")
        _ = rt.keyDown(KeyEvent(key: .arrowDown, mods: Mods(shift: true)), at: 0.45)
        rt.frame(at: 0.46)
        #expect(rt.state.table.selectedCount == 2)
        let r1After = try rowRect("f1")
        rightClick(r1After[0] + 40, r1After[1] + r1After[3] * 0.5, at: 0.5)
        #expect(rt.state.menus.last?.0 == "f1")
        #expect(rt.state.table.selectedCount == 2)

        // Double-click still fires onOpen
        let r3 = try rowRect("f3")
        let p3 = Vec2(r3[0] + 40, r3[1] + r3[3] * 0.5)
        rt.pointerDown(at: p3, at: 0.60); rt.pointerUp(at: p3, at: 0.61)
        rt.pointerDown(at: p3, at: 0.65); rt.pointerUp(at: p3, at: 0.66)
        rt.frame(at: 0.67)
        #expect(rt.state.opened == ["f3"])

        // Truncation tooltip preserved
        let helps = rt.elements().compactMap(\.help)
        #expect(helps.contains("file 0 with a name long enough to cut short.rs"))
        #expect(!helps.contains("short.rs"))

        // Row hook virtualization: empty = 0 calls, 10k rows = bounded mounted count
        struct CountApp { var n: Int; var table = TableState(); let calls = Box(0) }
        func makeCountRT(_ n: Int) -> Runtime<CountApp> {
            let rt = Runtime(state: CountApp(n: n), viewport: Vec2(500, 300), systemDark: true) { s, cx in
                col().size(500, 300).child(
                    TableView<CountApp>(\.table, len: { $0.n }, rowID: { _, i in "r\(i)" })
                        .column(TableCol("name", "Name").flex(1))
                        .cell { _, i, _ in .text("row \(i)") }
                        .row { s, _, r in s.calls.value += 1; return r }
                        .build(s, cx: cx, kit: k)
                        .h(300)
                )
            }
            rt.frame(at: 0)
            return rt
        }
        #expect(makeCountRT(0).state.calls.value == 0)
        let bigCalls = makeCountRT(10_000).state.calls.value
        #expect((5..<80).contains(bigCalls), "row hook ran \(bigCalls) times for 10k rows")
    }

    @Test("Table.stickBottom follows appends and detaches on upward scroll; Table.cursorOutline toggles outline (#1913)")
    func stickBottomAndCursorOutline() throws {
        struct LogApp { var count: Int; var stick: Bool; var table = TableState() }
        let k = Kit.neutral(dark: true)
        func makeLogRT(count: Int, stick: Bool) -> Runtime<LogApp> {
            let rt = Runtime(state: LogApp(count: count, stick: stick), viewport: Vec2(500, 300), systemDark: true) { s, cx in
                col().size(500, 300).child(
                    TableView<LogApp>(\.table, len: { $0.count }, rowID: { _, i in "l\(i)" })
                        .column(TableCol("msg", "Message").flex(1))
                        .cell { _, i, _ in .text("log entry \(i)") }
                        .stickBottom(s.stick)
                        .build(s, cx: cx, kit: k)
                        .h(300)
                )
            }
            settle(rt, start: 0, maxFrames: 10)
            return rt
        }
        func rowVisible(_ rt: Runtime<LogApp>, _ key: String) -> ElementInfo? {
            findAll(rt) { $0.role == .row && $0.key == key && $0.visible[3] > 20 }.first
        }

        let rt = makeLogRT(count: 40, stick: true)
        #expect(rt.scrollAtBottom(forKey: "table-viewport") == true)
        #expect(rowVisible(rt, "l39") != nil)

        rt.update(at: 0.5) { s, _ in s.count = 60 }
        settle(rt, start: 0.5, maxFrames: 10)
        #expect(rt.scrollAtBottom(forKey: "table-viewport") == true)
        #expect(rowVisible(rt, "l59") != nil)

        // Scroll up detaches
        rt.wheel(WheelEvent(dx: 0, dy: 220), at: Vec2(250, 150), now: 1.0)
        settle(rt, start: 1.0, maxFrames: 60)
        #expect(rt.scrollAtBottom(forKey: "table-viewport") == false)
        let anchorCandidates = findAll(rt) { $0.role == .row && $0.visible[3] > 20 && ($0.key?.hasPrefix("l") == true) }
        let anchor = try #require(anchorCandidates.first)
        let anchorKey = try #require(anchor.key)
        let anchorY = anchor.rect[1]

        rt.update(at: 3.0) { s, _ in s.count = 80 }
        settle(rt, start: 3.0, maxFrames: 20)
        #expect(rt.scrollAtBottom(forKey: "table-viewport") == false)
        #expect(rowVisible(rt, "l79") == nil)
        let after = try #require(rowVisible(rt, anchorKey))
        #expect(abs(after.rect[1] - anchorY) < 1.0)

        // Default stickBottom(false) stays at top
        let rtDef = makeLogRT(count: 40, stick: false)
        #expect(rtDef.scrollAtBottom(forKey: "table-viewport") == false)
        #expect(rowVisible(rtDef, "l0") != nil)

        // cursorOutline toggle
        struct OutlineApp { var table: TableState; var outline: Bool? }
        func buildOutlineTree(multi: Bool, outline: Bool?) -> Runtime<OutlineApp> {
            var st = TableState(multi: multi)
            st.select("f1")
            let rt = Runtime(state: OutlineApp(table: st, outline: outline), viewport: Vec2(500, 300), systemDark: true) { s, cx in
                var t = TableView<OutlineApp>(\.table, len: { _ in 6 }, rowID: { _, i in "f\(i)" })
                    .name("Files")
                    .column(TableCol("name", "Name").flex(1))
                    .cell { _, i, _ in .text("row \(i)") }
                if let on = s.outline { t = t.cursorOutline(on) }
                return col().size(500, 300).child(t.build(s, cx: cx, kit: k).h(300))
            }
            rt.frame(at: 0)
            return rt
        }
        func hasOutline(_ rt: Runtime<OutlineApp>, key: String) -> Bool {
            rt.flatNodes.first(where: { $0.key == key })?.el.elOutline != nil
        }

        let rtDefault = buildOutlineTree(multi: true, outline: nil)
        #expect(hasOutline(rtDefault, key: "f1"))
        #expect(!hasOutline(rtDefault, key: "f0"))

        let rtOff = buildOutlineTree(multi: true, outline: false)
        #expect(!hasOutline(rtOff, key: "f1"))
        let f1Info = try #require(findAll(rtOff) { $0.role == .row && $0.key == "f1" }.first)
        #expect(f1Info.itemSelected && f1Info.fill.a > 0)
        _ = rtOff.keyDown(KeyEvent(key: .tab), at: 0.1)
        rtOff.frame(at: 0.11)
        _ = rtOff.keyDown(KeyEvent(key: .arrowDown), at: 0.12)
        rtOff.frame(at: 0.13)
        #expect(rtOff.state.table.cursor == "f2")
        #expect(!hasOutline(rtOff, key: "f2"))
        #expect(findA11y(rtOff.accessibilitySnapshot(), role: .grid, id: "table")?.activeDescendant == "f2")

        let rtSingle = buildOutlineTree(multi: false, outline: true)
        #expect(!hasOutline(rtSingle, key: "f1"))
    }

    @Test("Table.virtualOverscan forwards finite overscan/edge and ignores non-finite values (#2100, #2707)")
    func tableVirtualOverscanForwarding() {
        struct App { var table = TableState() }
        let k = Kit.neutral(dark: true)
        let builtTight = TableView<App>(\.table, len: { _ in 500 }, rowID: { _, i in "r\(i)" })
            .column(TableCol("id", "ID").width(120))
            .cell { _, i, _ in .text("row-\(i)") }
            .stickBottom(true)
            .virtualOverscan(0.5, 0.25)
            .build(App(), kit: k)
        func findRows(_ el: El<App>) -> El<App>? {
            if el.keyId == "table-rows" { return el }
            for ch in el.children {
                if let hit = findRows(ch) { return hit }
            }
            return nil
        }
        let rowsTight = findRows(builtTight)
        #expect(rowsTight?._cold?.virtualOverscan?.overscan == 0.5)
        #expect(rowsTight?._cold?.virtualOverscan?.edge == 0.25)

        let builtZero = TableView<App>(\.table, len: { _ in 500 }, rowID: { _, i in "r\(i)" })
            .column(TableCol("id", "ID").width(120))
            .cell { _, i, _ in .text("row-\(i)") }
            .virtualOverscan(0.0, 0.0)
            .build(App(), kit: k)
        let rowsZero = findRows(builtZero)
        #expect(rowsZero?._cold?.virtualOverscan?.overscan == 0.0)
        #expect(rowsZero?._cold?.virtualOverscan?.edge == 0.0)

        let builtNan = TableView<App>(\.table, len: { _ in 500 }, rowID: { _, i in "r\(i)" })
            .column(TableCol("id", "ID").width(120))
            .cell { _, i, _ in .text("row-\(i)") }
            .virtualOverscan(.nan, 0.25)
            .build(App(), kit: k)
        #expect(findRows(builtNan)?._cold?.virtualOverscan == nil)
    }

    @Test("Table.scrollWide scrolls horizontally with sticky opaque header, fills fitting viewports, skips hidden columns, and wires scrollBarsXY (#1953, #1971)")
    func scrollWideHeaderStickyFittingAndScrollBarsXY() throws {
        struct WideApp {
            var cols: Int
            var rows: Int
            var table: TableState
            var scrollWide: Bool
            var w: Float
            var withBars: Bool
            let views = Box(0)
        }
        let k = Kit.neutral(dark: true)
        func makeRT(cols: Int, rows: Int, scrollWide: Bool, w: Float = 500, withBars: Bool = false) -> Runtime<WideApp> {
            let app = WideApp(cols: cols, rows: rows, table: TableState(key: "grid"), scrollWide: scrollWide, w: w, withBars: withBars)
            let rt = Runtime(state: app, viewport: Vec2(w, 300), systemDark: true) { s, cx in
                s.views.value += 1
                var t = TableView<WideApp>(\.table, len: { $0.rows }, rowID: { _, i in "r\(i)" })
                    .name("Query results")
                    .scrollWide(s.scrollWide)
                if s.withBars { t = t.scrollBar(true) }
                for c in 0..<s.cols {
                    t = t.column(TableCol("c\(c)", "COLUMN_\(c)").flex(1).min(120))
                }
                return col().size(s.w, 300).child(
                    t.cell { _, i, c in .text("r\(i):\(c)") }.build(s, cx: cx, kit: k).h(300)
                )
            }
            for f in 0..<4 { rt.frame(at: Double(f) / 60.0) }
            return rt
        }

        let rt = makeRT(cols: 8, rows: 200, scrollWide: true)
        let shownCount = headers(rt).filter { $0.visible[2] >= 1.0 }.count
        #expect(shownCount == 5 && headers(rt).count == 8)
        #expect(headers(rt).last?.visible[2] == 0)

        let viewsBefore = rt.state.views.value
        rt.wheelXY(250, 150, dx: -600, dy: 0, at: 0.2)
        settle(rt, start: 0.2, maxFrames: 90)
        #expect(rt.state.views.value == viewsBefore, "horizontal scroll must not rebuild view")
        let c7 = try header(rt, "c7")
        #expect(abs(c7.visible[2] - 120) < 0.5)
        let c7Cells = findAll(rt) { $0.role == .gridCell && $0.key == "c7" }
        #expect(!c7Cells.isEmpty)
        for cell in c7Cells {
            #expect(abs(cell.rect[0] - c7.rect[0]) < 0.5 && abs(cell.rect[2] - c7.rect[2]) < 0.5)
        }

        // Vertical scroll keeps header sticky with opaque fill
        let c7XBefore = c7.rect[0]
        rt.wheelXY(250, 150, dx: 0, dy: -600, at: 2.0)
        settle(rt, start: 2.0, maxFrames: 90)
        let hdrRow = try #require(findAll(rt) { $0.role == .row && $0.key == "header" }.first)
        #expect(abs(hdrRow.rect[1]) < 0.5)
        #expect(hdrRow.fill.a >= 0.99)
        let c7After = try header(rt, "c7")
        #expect(abs(c7After.rect[0] - c7XBefore) < 0.5)

        // Default scrollWide(false) does not scroll sideways
        let rtDef = makeRT(cols: 8, rows: 50, scrollWide: false)
        #expect(headers(rtDef).last?.visible[2] == 0)
        rtDef.wheelXY(250, 150, dx: -600, dy: 0, at: 0.2)
        settle(rtDef, start: 0.2, maxFrames: 60)
        #expect(headers(rtDef).last?.visible[2] == 0)

        // Fitting columns fill full viewport width (3 flex cols in 800pt -> 800pt)
        let rtFit = makeRT(cols: 3, rows: 10, scrollWide: true, w: 800)
        let totalW = headers(rtFit).reduce(Float(0)) { $0 + $1.rect[2] }
        #expect(abs(totalW - 800) < 1.0)

        // Opt-in scrollBar(true) + scrollWide(true) wires scrollBarsXY cleanly
        let rtBars = makeRT(cols: 8, rows: 100, scrollWide: true, withBars: true)
        #expect(rtBars.element(byKey: "grid-viewport") != nil)
        #expect(headers(rtBars).count == 8)
    }

    @Test("TableCol.sizeEl, hidden columns, onHeaderSecondaryPress, and onColumnFit parity (table_columns.rs, #1953)")
    func sizeElHiddenHeaderMenuAndColumnFit() throws {
        struct App {
            var table = TableState()
            var hook = true
            var useFit = false
            var headerMenus: [(String, PointerPress)] = []
            var outerMenus = 0
            var fitted: [String] = []
            var sorts: [(String, SortDir)] = []
            let askedSize = Box(0)
        }
        let k = Kit.neutral(dark: true)
        let cols = [
            TableCol("name", "Name").flex(2).min(100).sortable(),
            TableCol("size", "Size").width(100).min(60).max(200).sortable(),
            TableCol("kind", "Kind").width(80).resizable(false),
        ]

        let rt = Runtime(state: App(), viewport: Vec2(500, 300), systemDark: true) { s, cx in
            let pad = TableStyle.fromKit(k).cellPad
            var custom: El<App> = row().key("custom").wFull().h(28)
            for c in s.table.visibleColumns(cols) {
                custom = custom.child(c.sizeEl(row().key("custom-\(c.id)").hFull().px(pad), overrideWidth: s.table.columnWidth(c.id)))
            }
            var t = TableView<App>(\.table, len: { _ in 4 }, rowID: { _, i in "r\(i)" })
                .name("Files")
            for c in cols { t = t.column(c) }
            t = t
                .cell { s, i, colId in
                    if colId == "size" { s.askedSize.value += 1 }
                    return .text("\(colId)-\(i)")
                }
                .onSort { s, colId, dir, _ in s.sorts.append((colId, dir)) }
            if s.hook {
                t = t.onHeaderSecondaryPress { s, colId, press, _ in
                    s.headerMenus.append((colId, press))
                }
            }
            if s.useFit {
                t = t.onColumnFit { s, colId, _ in
                    s.fitted.append(colId)
                    s.table.setColumnWidth(colId, 165)
                }
            }
            return col()
                .size(500, 300)
                .onSecondaryClick { s, _, _ in s.outerMenus += 1 }
                .child(custom)
                .child(t.build(s, cx: cx, kit: k).h(272))
        }
        rt.frame(at: 0)

        // sizeEl matches table headers identically
        for id in ["name", "size", "kind"] {
            let th = try header(rt, id).rect
            let ch = try #require(findAll(rt) { $0.key == "custom-\(id)" }.first).rect
            #expect(abs(th[0] - ch[0]) < 0.5 && abs(th[2] - ch[2]) < 0.5)
        }

        // Secondary press on sortable & non-sortable headers
        let sizeRect = try header(rt, "size").rect
        let (sx, sy) = (sizeRect[0] + 25, sizeRect[1] + sizeRect[3] * 0.5)
        rt.secondaryDown(at: Vec2(sx, sy), at: 0.1)
        rt.secondaryUp(at: Vec2(sx, sy), at: 0.11)
        rt.frame(at: 0.12)
        #expect(rt.state.headerMenus.count == 1 && rt.state.headerMenus[0].0 == "size")
        #expect(rt.state.outerMenus == 0 && rt.state.sorts.isEmpty)

        // Disable hook -> bubbles to outer container
        rt.update(at: 0.2) { s, _ in s.hook = false }
        rt.frame(at: 0.21)
        rt.secondaryDown(at: Vec2(sx, sy), at: 0.22)
        rt.secondaryUp(at: Vec2(sx, sy), at: 0.23)
        rt.frame(at: 0.24)
        #expect(rt.state.outerMenus == 1)

        // Double-clicking resize handle: default resets, onColumnFit overrides
        func doubleClickResize(at t: Double) throws {
            guard let handleInfo = findAll(rt, { $0.label == "Resize Size" }).first else {
                throw MissingTestElement(description: "missing Resize Size handle")
            }
            let handle = handleInfo.rect
            let pt = Vec2(handle[0] + handle[2] * 0.5, handle[1] + handle[3] * 0.5)
            rt.pointerDown(at: pt, at: t); rt.pointerUp(at: pt, at: t + 0.01)
            rt.pointerDown(at: pt, at: t + 0.05); rt.pointerUp(at: pt, at: t + 0.06)
            settle(rt, start: t + 0.07, maxFrames: 60)
        }
        rt.update(at: 0.4) { s, tx in
            tx.instant()
            s.table.setColumnWidth("size", 140)
        }
        rt.frame(at: 0.41)
        #expect(try abs(header(rt, "size").rect[2] - 140) < 0.5)
        try doubleClickResize(at: 0.5)
        #expect(rt.state.table.columnWidth("size") == nil)
        #expect(try abs(header(rt, "size").rect[2] - 100) < 0.5)

        rt.update(at: 2.0) { s, tx in
            tx.instant()
            s.useFit = true
            s.table.setColumnWidth("size", 140)
        }
        rt.frame(at: 2.01)
        try doubleClickResize(at: 2.1)
        #expect(rt.state.fitted == ["size"])
        #expect(rt.state.table.columnWidth("size") == 165)

        // Hidden column omits headers/cells/a11y and restores width when shown
        rt.state.askedSize.value = 0
        rt.update(at: 3.0) { s, _ in s.table.hideColumn("size") }
        rt.frame(at: 3.01)
        #expect(rt.state.askedSize.value == 0)
        #expect(findAll(rt) { $0.role == .columnHeader && $0.key == "size" }.isEmpty)
        #expect(findAll(rt) { $0.role == .gridCell && $0.key == "size" }.isEmpty)
        #expect(findA11y(rt.accessibilitySnapshot(), role: .columnHeader, id: "size") == nil)
        #expect(rt.state.table.columnWidth("size") == 165)

        rt.update(at: 3.1) { s, _ in s.table.showColumn("size") }
        rt.frame(at: 3.11)
        #expect(try abs(header(rt, "size").rect[2] - 165) < 0.5)
    }

    @Test("Header drag reorders columns, standalone header aligns with app rows, and lost release lets go (table_reorder.rs, #2163)")
    func tableReorderStandaloneHeaderAndLostRelease() throws {
        struct ReorderApp {
            var rows = (0..<5).map { "r\($0)" }
            var tables = [TableState(key: "first"), TableState(key: "second")]
            var moves: [(Int, Int)] = []
            var sorts = 0
        }
        let k = Kit.neutral(dark: true)
        func tableBuilder(_ which: Int) -> TableView<ReorderApp> {
            TableView<ReorderApp>(
                get: { $0.tables[which] },
                update: { s, body in body(&s.tables[which]) },
                len: { $0.rows.count },
                rowID: { $0.rows[$1] }
            )
            .column(TableCol("name", "Name").width(200).sortable())
            .column(TableCol("kind", "Kind").width(150))
            .column(TableCol("size", "Size").width(150))
            .cell { s, i, c in .text("\(s.rows[i]):\(c)") }
            .onSort { s, _, _, _ in s.sorts += 1 }
            .onReorder { s, from, to, _ in s.moves.append((from, to)) }
        }
        func drag<S>(_ rt: Runtime<S>, from: Vec2, dx: Float, start: Double) {
            rt.pointerMove(to: from, at: start)
            rt.pointerDown(at: from, at: start + 0.01)
            rt.frame(at: start + 0.02)
            rt.pointerMove(to: Vec2(from.x + dx * 0.5, from.y), at: start + 0.03)
            rt.frame(at: start + 0.04)
            rt.pointerMove(to: Vec2(from.x + dx, from.y), at: start + 0.05)
            rt.frame(at: start + 0.06)
            rt.pointerUp(at: Vec2(from.x + dx, from.y), at: start + 0.07)
            settle(rt, start: start + 0.08, maxFrames: 60)
        }
        func headerOrder<S>(_ rt: Runtime<S>) -> [String] {
            headers(rt).sorted { $0.rect[0] < $1.rect[0] }.compactMap(\.key)
        }

        // 1. Header drag reorder vs edge resize vs click-slop sort
        let rt = Runtime(state: ReorderApp(), viewport: Vec2(600, 300), systemDark: true) { s, cx in
            col().size(600, 300).child(tableBuilder(0).build(s, cx: cx, kit: k).h(300))
        }
        settle(rt, start: 0, maxFrames: 10)
        #expect(headerOrder(rt) == ["name", "kind", "size"])

        let nameH = try header(rt, "name")
        let y = nameH.rect[1] + nameH.rect[3] * 0.5

        // Edge still resizes rather than reordering
        drag(rt, from: Vec2(nameH.rect[2] - 1, y), dx: 180, start: 0.5)
        // An interior divider trades width until Kind reaches its minimum.
        #expect(rt.state.tables[0].columnWidth("name") == 302)
        #expect(rt.state.tables[0].columnWidth("kind") == 48)
        #expect(rt.state.moves.isEmpty && rt.state.tables[0].columnOrder.isEmpty)
        rt.update(at: 1.5) { s, _ in
            s.tables[0].resetColumnWidth("name")
            s.tables[0].resetColumnWidth("kind")
        }
        settle(rt, start: 1.5, maxFrames: 10)

        // Dragging body of "name" past "kind" middle moves it to slot 1 without sorting
        drag(rt, from: Vec2(100, y), dx: 200, start: 2.0)
        #expect(rt.state.moves.count == 1 && rt.state.moves[0] == (0, 1))
        #expect(rt.state.sorts == 0)
        #expect(rt.state.tables[0].columnOrder == ["kind", "name", "size"])
        #expect(headerOrder(rt) == ["kind", "name", "size"])
        let movedName = try header(rt, "name")
        #expect(abs(movedName.rect[0] - 150) < 0.5)
        for cell in findAll(rt, { $0.role == .gridCell && $0.key == "name" }) {
            #expect(abs(cell.rect[0] - movedName.rect[0]) < 0.5)
        }

        // Drag inside slop (2pt) still sorts and moves nothing
        drag(rt, from: Vec2(movedName.rect[0] + 50, y), dx: 2, start: 3.0)
        #expect(rt.state.sorts == 1)
        #expect(rt.state.moves.count == 1)

        // 2. Standalone TableView.header over app-drawn rows with two independent TableStates
        let rtDual = Runtime(state: ReorderApp(), viewport: Vec2(600, 600), systemDark: true) { s, cx in
            let cols = tableBuilder(1).visibleColumns(s)
            var list: El<ReorderApp> = col().key("custom").wFull().child(tableBuilder(1).header(s, kit: k))
            for r in s.rows {
                var line: El<ReorderApp> = row().key(r).wFull().h(24)
                for c in cols {
                    line = line.child(
                        c.sizeEl(row().key(c.id).role(.cell).child(text(r)), overrideWidth: s.tables[1].columnWidth(c.id))
                    )
                }
                list = list.child(line)
            }
            return col().size(600, 600).child(tableBuilder(0).build(s, cx: cx, kit: k).h(300)).child(list)
        }
        settle(rtDual, start: 0, maxFrames: 10)
        let secondSize = try #require(findAll(rtDual) { $0.role == .columnHeader && $0.key == "size" && $0.rect[1] >= 300 }.first)
        for c in findAll(rtDual, { $0.role == .cell && $0.key == "size" }) {
            #expect(abs(c.rect[0] - secondSize.rect[0]) < 0.5 && abs(c.rect[2] - secondSize.rect[2]) < 0.5)
        }
        #expect(rtDual.state.tables[1].laidOutWidth("size") == 150)

        let sy2 = secondSize.rect[1] + secondSize.rect[3] * 0.5
        drag(rtDual, from: Vec2(secondSize.rect[0] + 75, sy2), dx: -400, start: 0.5)
        #expect(rtDual.state.tables[1].columnOrder == ["size", "name", "kind"])
        #expect(rtDual.state.tables[0].columnOrder.isEmpty)
        let movedSecondSize = try #require(findAll(rtDual) { $0.role == .columnHeader && $0.key == "size" && $0.rect[1] >= 300 }.first)
        #expect(abs(movedSecondSize.rect[0]) < 0.5)

        // 3. Lost release when dragged header hides mid-drag
        let rtLost = Runtime(state: ReorderApp(), viewport: Vec2(600, 300), systemDark: true) { s, cx in
            col().size(600, 300).child(tableBuilder(0).build(s, cx: cx, kit: k).h(300))
        }
        settle(rtLost, start: 0, maxFrames: 10)
        let kindH = try header(rtLost, "kind")
        let kx = kindH.rect[0] + 75
        let ky = kindH.rect[1] + kindH.rect[3] * 0.5
        rtLost.pointerMove(to: Vec2(kx, ky), at: 0.5)
        rtLost.pointerDown(at: Vec2(kx, ky), at: 0.51)
        rtLost.frame(at: 0.52)
        rtLost.pointerMove(to: Vec2(kx + 60, ky), at: 0.53)
        rtLost.frame(at: 0.54)
        #expect(rtLost.state.tables[0].draggedColumn?.0 == 1)
        #expect(findAll(rtLost) { $0.role == .columnHeader && $0.raised }.count == 1)

        rtLost.update(at: 0.55) { s, _ in s.tables[0].hideColumn("kind") }
        rtLost.frame(at: 0.56)
        rtLost.pointerUp(at: Vec2(kx + 60, ky), at: 0.57)
        rtLost.frame(at: 0.58)
        rtLost.pointerMove(to: Vec2(100, ky), at: 0.59)
        rtLost.pointerMove(to: Vec2(110, ky), at: 0.60)
        settle(rtLost, start: 0.61, maxFrames: 10)
        #expect(rtLost.state.tables[0].draggedColumn == nil)
        #expect(findAll(rtLost) { $0.role == .columnHeader && $0.raised }.isEmpty)
        #expect(rtLost.state.moves.isEmpty && rtLost.state.tables[0].columnOrder.isEmpty)
    }

    @Test("Wide 10k x 200 virtualColumns + frozenColumns table windows columns, pins frozen cols, emits ARIA grid counts/indices, and preserves focus (table_virtual_columns.rs, #2238, #1798)")
    func virtualColumnsFrozenColumnsA11yAndFocus() throws {
        struct BigApp {
            var table = TableState(key: "big")
            var rows = 10_000
            var cols = 200
            var frozen = 2
            var virtualCols = true
            let views = Box(0)
        }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: BigApp(), viewport: Vec2(800, 360), systemDark: true) { s, cx in
            s.views.value += 1
            var t = TableView<BigApp>(\.table, len: { $0.rows }, rowID: { _, i in "r\(i)" })
                .name("Metrics")
                .zebra(true)
                .scrollWide(true)
                .virtualColumns(s.virtualCols)
                .frozenColumns(s.frozen)
                .virtualOverscan(0.5, 0.25)
            for c in 0..<s.cols {
                t = t.column(TableCol("c\(c)", "Col \(c)").width(100))
            }
            return col().size(800, 360).child(
                t.cell { _, i, colId in .text("r\(i):\(colId)") }.build(s, cx: cx, kit: k).h(360)
            )
        }
        settle(rt, start: 0, maxFrames: 10)

        let hdrs = headers(rt)
        let mountedRows = findAll(rt) { $0.role == .row && $0.key != "header" }.count
        let mountedCells = findAll(rt) { $0.role == .gridCell }.count
        #expect(hdrs.count <= 20, "mounted headers bounded: \(hdrs.count)")
        #expect(mountedCells == mountedRows * hdrs.count)

        // Small within-band horizontal scroll triggers zero view runs (release checkLiveOnly(false)).
        rt.checkLiveOnly(false)
        let viewsBeforeSmall = rt.state.views.value
        rt.wheelXY(400, 180, dx: -40, dy: 0, at: 0.5)
        settle(rt, start: 0.5, maxFrames: 40)
        #expect(rt.state.views.value == viewsBeforeSmall)
        rt.wheelXY(400, 180, dx: -40, dy: 0, at: 1.5)
        settle(rt, start: 1.5, maxFrames: 40)
        #expect(rt.state.views.value == viewsBeforeSmall)

        // Large horizontal scroll brings c83 in, keeps c0 & c1 frozen at x=0 and x=100
        rt.update(at: 3.0) { _, tx in tx.scrollToX("big-viewport", 8000) }
        settle(rt, start: 3.0, maxFrames: 15)
        let hdrsMid = headers(rt)
        #expect(hdrsMid.count <= 24)
        #expect(hdrsMid.contains { $0.key == "c83" })
        #expect(!hdrsMid.contains { $0.key == "c10" })

        let h0 = try header(rt, "c0")
        let h1 = try header(rt, "c1")
        #expect(abs(h0.rect[0]) < 0.5 && abs(h1.rect[0] - 100) < 0.5)
        #expect(h0.fill.a >= 0.99 && h1.fill.a >= 0.99)
        let h83 = try header(rt, "c83")
        #expect(abs(h83.rect[0] - 300) < 0.5)
        for cell in findAll(rt, { $0.role == .gridCell && $0.key == "c83" }) {
            #expect(abs(cell.rect[0] - h83.rect[0]) < 0.5 && abs(cell.rect[2] - h83.rect[2]) < 0.5)
        }

        // Vertical scroll while horizontally scrolled takes zero view runs
        let viewsBeforeV = rt.state.views.value
        rt.wheelXY(400, 180, dx: 0, dy: -1200, at: 4.0)
        settle(rt, start: 4.0, maxFrames: 60)
        #expect(rt.state.views.value == viewsBeforeV)

        // ARIA grid counts and indices (0-based on AccessibilityNode, 1-based in AccessibilityDump JSON; spacers hidden)
        let a11y = rt.accessibilitySnapshot()
        #expect(!anyA11yKeyPrefix(a11y, prefix: "__rune_sp_"))
        let grid = try #require(findA11y(a11y, role: .grid, id: "big"))
        #expect(grid.rowCount == 10_000)
        #expect(grid.columnCount == 200)
        #expect(findA11y(a11y, role: .columnHeader, id: "c0")?.columnIndex == 0)
        #expect(findA11y(a11y, role: .columnHeader, id: "c1")?.columnIndex == 1)
        #expect(findA11y(a11y, role: .columnHeader, id: "c83")?.columnIndex == 83)
        let anyRow = try #require(findAll(rt) { $0.role == .row && $0.key != "header" }.first)
        let rowKey = try #require(anyRow.key)
        let rowNum = try #require(Int(rowKey.dropFirst()))
        let aRow = try #require(findA11y(a11y, role: .row, id: rowKey))
        #expect(aRow.rowIndex == rowNum)
        #expect(findA11y(aRow, role: .gridCell, id: "c83")?.columnIndex == 83)
        let a11yJson = AccessibilityDump.jsonString(from: a11y)
        #expect(a11yJson.contains("\"rowCount\":10000"))
        #expect(a11yJson.contains("\"columnCount\":200"))
        #expect(a11yJson.contains("\"columnIndex\":84"))
        #expect(a11yJson.contains("\"rowIndex\":\(rowNum + 1)"))

        // Defaults off must not emit rowCount/columnCount
        struct PlainApp { var table = TableState(key: "plain") }
        let plainRT = Runtime(state: PlainApp(), viewport: Vec2(800, 360), systemDark: true) { s, cx in
            var t = TableView<PlainApp>(\.table, len: { _ in 4 }, rowID: { _, i in "r\(i)" })
                .scrollWide(true)
            for c in 0..<12 { t = t.column(TableCol("c\(c)", "Col \(c)").width(100)) }
            return col().size(800, 360).child(t.cell { _, i, c in .text("\(i):\(c)") }.build(s, cx: cx, kit: k).h(360))
        }
        settle(plainRT, start: 0, maxFrames: 6)
        #expect(findA11y(plainRT.accessibilitySnapshot(), role: .grid, id: "plain")?.columnCount == nil)

        // Keyboard focus inside an offscreen virtual column stays pinned across horizontal scroll
        struct FocusApp { var table = TableState(key: "foc"); var edit = TextEdit("hi") }
        let focRT = Runtime(state: FocusApp(), viewport: Vec2(800, 360), systemDark: true) { s, cx in
            var t = TableView<FocusApp>(\.table, len: { _ in 4 }, rowID: { _, i in "r\(i)" })
                .scrollWide(true)
                .virtualColumns(true)
                .frozenColumns(1)
            for c in 0..<80 { t = t.column(TableCol("c\(c)", "Col \(c)").width(100)) }
            return col().size(800, 360).child(
                t.cell { _, i, colId in
                    if i == 0 && colId == "c3" {
                        return .el(
                            Rune.textInput(key: "cell-input", \FocusApp.edit)
                                .label("Cell input")
                                .wFull()
                        )
                    }
                    return .text("\(i):\(colId)")
                }.build(s, cx: cx, kit: k).h(360)
            )
        }
        settle(focRT, start: 0, maxFrames: 10)
        focRT.update(at: 0.5) { _, tx in tx.focus("cell-input") }
        settle(focRT, start: 0.5, maxFrames: 6)
        #expect(focRT.presentedFocusKey() == "cell-input")

        focRT.update(at: 1.0) { _, tx in tx.scrollToX("foc-viewport", 5000) }
        settle(focRT, start: 1.0, maxFrames: 10)
        #expect(focRT.presentedFocusKey() == "cell-input", "focused cell stays focused when scrolled horizontally out of view")
        #expect(headers(focRT).contains { $0.key == "c3" }, "focused column c3 stays pinned")
        #expect(!headers(focRT).contains { $0.key == "c4" }, "adjacent unfocused c4 unmounts")
        _ = focRT.keyDown(KeyEvent(key: .text("!")), at: 1.5)
        settle(focRT, start: 1.5, maxFrames: 4)
        #expect(focRT.state.edit.text.contains("!"))

        // Scroll far right again while still focused (typing scrolled the caret back into view), then blur.
        focRT.update(at: 1.8) { _, tx in tx.scrollToX("foc-viewport", 5000) }
        settle(focRT, start: 1.8, maxFrames: 10)
        #expect(headers(focRT).contains { $0.key == "c3" }, "c3 remains pinned while focused")

        focRT.update(at: 2.0) { _, tx in tx.blur() }
        settle(focRT, start: 2.0, maxFrames: 10)
        #expect(!headers(focRT).contains { $0.key == "c3" }, "blurred offscreen c3 unmounts")
    }

    @Test("Kit.applyHoverMotion applies theme hover transitions to sortable table headers and rows (#2574)")
    func tableHoverMotionDefaults() {
        struct App { var table = TableState() }
        var k = Kit.neutral(dark: true)
        k.motion = k.motion.hoverMotion(Anim<Float>.spring(.snappy), Anim<Float>.spring(.smooth))
        let built = TableView<App>(\.table, len: { _ in 2 }, rowID: { _, i in "r\(i)" })
            .column(TableCol("name", "Name").sortable())
            .cell { _, i, _ in .text("row \(i)") }
            .build(App(), kit: k)
        func findHeader(_ el: El<App>) -> El<App>? {
            if el.keyId == "name" && el.role == .columnHeader { return el }
            for ch in el.children {
                if let hit = findHeader(ch) { return hit }
            }
            return nil
        }
        let nameHeader = findHeader(built)
        #expect(nameHeader != nil)
        #expect(nameHeader?.hoverMotionCurves() != nil)
    }

    // MARK: - ZoomPan & Canvas Unit + Integration Tests (`zoom_pan/tests.rs`, `tests/integration/zoom_pan.rs`)

    @Test("ZoomPan unit tests: fit/refit, minScale, resize survival, anchor zoom, pan no-op, gesture machine (#2180)")
    func zoomPanUnitTests() {
        func tree(_ viewport: Vec2, minScale: Float) -> ZoomPanGeom {
            ZoomPanGeom(content: Vec2(784, 600), viewport: viewport, padding: 0, minScale: minScale, maxScale: 8, grows: false)
        }

        // Untouched fits and refits on resize
        let z1 = ZoomPan()
        _ = z1.measure(tree(Vec2(392, 480), minScale: 0.25))
        #expect(z1.fitted && approx(z1.scale, 0.5))
        let r1 = z1.contentRect()
        #expect(approx(r1[0], 0) && approx(r1[2], 392))
        _ = z1.measure(tree(Vec2(784, 900), minScale: 0.25))
        #expect(approx(z1.scale, 1.0))

        // minScale bounds fit and leaves it pannable
        var z2 = ZoomPan()
        _ = z2.measure(tree(Vec2(320, 480), minScale: 0.5))
        #expect(approx(z2.scale, 0.5) && z2.overflows)
        var tx = Tx()
        #expect(z2.panBy(Vec2(1000, 0), tx: &tx))
        #expect(approx(z2.contentRect()[0], 0))
        #expect(!z2.fitted)

        // Touched view survives resize until fit
        var z3 = ZoomPan()
        _ = z3.measure(tree(Vec2(392, 480), minScale: 0.25))
        z3.zoomAt(1.0, at: .zero, tx: &tx)
        #expect(!z3.fitted)
        _ = z3.measure(tree(Vec2(500, 480), minScale: 0.25))
        #expect(approx(z3.scale, 1.0))
        z3.fit(tx: &tx)
        #expect(z3.fitted && approx(z3.scale, 500.0 / 784.0))

        // Zoom keeps point under pointer
        var z4 = ZoomPan()
        _ = z4.measure(tree(Vec2(392, 480), minScale: 0.25))
        let at = Vec2(100, 200)
        let before = z4.toContent(at)
        z4.zoomAt(1.5, at: at, tx: &tx)
        let after = z4.toContent(at)
        #expect(approx(before.x, after.x) && approx(before.y, after.y))
        let back = z4.toViewport(after)
        #expect(approx(back.x, at.x) && approx(back.y, at.y))

        // No-op pan stays fitted
        var z5 = ZoomPan()
        _ = z5.measure(tree(Vec2(1000, 1000), minScale: 0.25))
        #expect(!z5.panBy(Vec2(20, 20), tx: &tx))
        #expect(z5.fitted)

        // Gesture machine: drag past threshold, double-click fits, cancel restores
        var g = ZoomPanGesture.idle
        #expect(zoomPanStep(&g, .down(view: .fit)).isEmpty)
        #expect(zoomPanStep(&g, .moved(travel: Vec2(1, 1))).isEmpty)
        #expect(zoomPanStep(&g, .moved(travel: Vec2(5, 0))) == [.pan(Vec2(5, 0))])
        #expect(zoomPanStep(&g, .moved(travel: Vec2(6, 1))) == [.pan(Vec2(1, 1))])
        #expect(zoomPanStep(&g, .up(clicks: 2)).isEmpty, "a drag isn't a double-click")
        _ = zoomPanStep(&g, .down(view: .fit))
        #expect(zoomPanStep(&g, .up(clicks: 2)) == [.fit])

        let heldView = ZoomPanView.held(scale: 2.0, pan: Vec2(10, 0))
        var g2 = ZoomPanGesture.idle
        _ = zoomPanStep(&g2, .down(view: heldView))
        _ = zoomPanStep(&g2, .moved(travel: Vec2(40, 0)))
        #expect(zoomPanStep(&g2, .cancel) == [.restore(heldView)])
        #expect(g2 == .idle)
    }

    #if !RuneKitCoreOnly || RuneKitZoomPan
    @Test("Canvas live-pan moves held view without rebuilding, passes liveOnly check, and Ctrl+wheel zooms in browser direction (zoom_pan.rs, #2180, #1431, r472)")
    func canvasLivePanAndBrowserWheelZoom() throws {
        struct CanvasApp {
            var zoom = ZoomPan()
            var minScale: Float
            let builds = Box(0)
            let lastScale = Box<Float>(0)
        }
        func makeRT(minScale: Float, useScaled: Bool = false) -> Runtime<CanvasApp> {
            let rt = Runtime(state: CanvasApp(minScale: minScale), viewport: Vec2(400, 300), systemDark: true) { s, _ in
                s.builds.value += 1
                let canvas: Canvas<CanvasApp> = useScaled
                    ? Canvas.scaled(\CanvasApp.zoom, contentSize: Vec2(800, 600)) { sc in
                        s.lastScale.value = sc
                        return el().key("content").bg(.white)
                    }
                    : Canvas(\CanvasApp.zoom, contentSize: Vec2(800, 600), content: el().key("content").bg(.white))
                return el().wFull().hFull().child(
                    canvas.minScale(s.minScale).label("Diagram").build(s.zoom, size: Vec2(400, 300))
                )
            }
            rt.frame(at: 0)
            return rt
        }
        func contentRect(_ rt: Runtime<CanvasApp>) throws -> [Float] {
            guard let info = findAll(rt, { $0.key == "content" }).first else {
                throw MissingTestElement(description: "missing content element")
            }
            return info.rect
        }

        // 1. Dragging a held view moves live offset without rebuilding
        let rt = makeRT(minScale: 0.25, useScaled: true)
        rt.update(at: 0.1) { s, tx in s.zoom.zoomBy(2.0, tx: &tx) }
        rt.frame(at: 0.1)
        #expect(approx(rt.state.zoom.scale, 1.0) && !rt.state.zoom.fitted)
        #expect(approx(rt.state.lastScale.value, 1.0))

        rt.checkLiveOnly(false)
        let start = try contentRect(rt)
        rt.pointerDown(at: Vec2(200, 150), at: 1.0)
        rt.frame(at: 1.0)
        let buildsBeforeMove = rt.state.builds.value
        rt.pointerMove(to: Vec2(210, 150), at: 1.01)
        rt.frame(at: 1.01)
        #expect(rt.state.builds.value > buildsBeforeMove, "first move commits to show grabbing cursor")
        #expect(rt.state.zoom.panning)

        let buildsAfterFirst = rt.state.builds.value
        let skipsBefore = rt.liveOnlyEvents
        rt.pointerMove(to: Vec2(230, 160), at: 1.02)
        rt.frame(at: 1.02)
        rt.pointerMove(to: Vec2(250, 170), at: 1.03)
        rt.frame(at: 1.03)
        #expect(rt.state.builds.value == buildsAfterFirst, "held pan moves live offset without rebuilding view")
        #expect(rt.liveOnlyEvents == skipsBefore + 2)
        let now = try contentRect(rt)
        #expect(approx(now[0], start[0] + 50) && approx(now[1], start[1] + 20))
        #expect(approx(rt.state.zoom.contentRect()[0], now[0]) && approx(rt.state.zoom.contentRect()[1], now[1]))
        let picked = try #require(rt.elementAt(10, 10))
        #expect(picked.key == "content")
        rt.pointerUp(at: Vec2(250, 170), at: 1.04)
        rt.frame(at: 1.04)
        #expect(!rt.state.zoom.panning)

        // 2. Ctrl/Cmd + wheel zooms in on positive dy (away from user) and out on negative dy (#1431)
        let buildsBeforeZoom = rt.state.builds.value
        rt.wheelEvent(WheelEvent(dx: 0, dy: -10, mods: Mods(cmd: true), x: 200, y: 150), now: 1.2)
        rt.frame(at: 1.2)
        #expect(rt.state.builds.value > buildsBeforeZoom)
        #expect(rt.state.zoom.scale < 1.0, "negative dy zooms out")
        let afterOut = rt.state.zoom.scale
        rt.wheelEvent(WheelEvent(dx: 0, dy: 10, mods: Mods(ctrl: true), x: 200, y: 150), now: 1.3)
        rt.frame(at: 1.3)
        #expect(rt.state.zoom.scale > afterOut, "positive dy zooms in")

        // Keyboard +, -, 0 work when canvas is focused
        let beforeKey = rt.state.zoom.scale
        _ = rt.keyDown(KeyEvent(key: .text("+")), at: 1.4)
        rt.frame(at: 1.4)
        #expect(rt.state.zoom.scale > beforeKey)
        _ = rt.keyDown(KeyEvent(key: .text("0")), at: 1.5)
        rt.frame(at: 1.5)
        #expect(rt.state.zoom.fitted)

        // 3. First pan from fit rebuilds the view (changes fitted -> false)
        let rtFit = makeRT(minScale: 1.0)
        rtFit.checkLiveOnly(false)
        #expect(rtFit.state.zoom.fitted)
        let fitBuilds = rtFit.state.builds.value
        let fitSkips = rtFit.liveOnlyEvents
        rtFit.wheelEvent(WheelEvent(dx: 0, dy: -10, x: 200, y: 150), now: 1.0)
        rtFit.frame(at: 1.0)
        #expect(!rtFit.state.zoom.fitted)
        #expect(rtFit.state.builds.value > fitBuilds)
        #expect(rtFit.liveOnlyEvents == fitSkips)

        // 4. Live-only debug check produces zero warnings
        let rtCheck = makeRT(minScale: 0.25)
        rtCheck.update(at: 0.1) { s, tx in s.zoom.zoomBy(2.0, tx: &tx) }
        rtCheck.frame(at: 0.1)
        rtCheck.pointerDown(at: Vec2(200, 150), at: 1.0)
        rtCheck.frame(at: 1.0)
        rtCheck.pointerMove(to: Vec2(210, 150), at: 1.01)
        rtCheck.frame(at: 1.01)
        for (x, t) in [(Float(240), 2.0), (Float(270), 3.0)] {
            rtCheck.frame(at: t)
            rtCheck.pointerMove(to: Vec2(x, 150), at: t + 0.005)
            rtCheck.frame(at: t + 0.01)
        }
        #expect(rtCheck.liveOnlyWarnings.isEmpty, "liveOnlyWarnings: \(rtCheck.liveOnlyWarnings)")
        #expect(try approx(contentRect(rtCheck)[0], rtCheck.state.zoom.contentRect()[0]))
    }
    #endif

    // MARK: - Localized Labels for Preview & Stage (`#2722`)

    @Test("Preview and Stage resolve default control labels through RuneLabels.shared (#2722)")
    func previewAndStageLocalizedLabels() {
        defer { RuneLabels.shared.setLabels(nil) }
        RuneLabels.shared.setLabels { label in
            switch label {
            case .zoomIn: return "Vergrößern"
            case .zoomOut: return "Verkleinern"
            case .zoomToFit: return "Anpassen"
            case .close: return "Schließen"
            default: return nil
            }
        }

        struct Host {
            var zoom = ImageZoom()
            var stage = StageZoom()
        }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: Host(), viewport: Vec2(1000, 700), systemDark: true) { s, _ in
            col().wFull().hFull()
                .child(Preview(\Host.zoom, natural: Vec2(800, 600), image: el().key("p")).build(s.zoom, kit: k, window: Vec2(1000, 700)))
                .child(Stage(\Host.stage, natural: Vec2(800, 600), image: el().key("s")).build(s.stage, kit: k, size: Vec2(400, 300)))
        }
        rt.frame(at: 0)
        let els = rt.elements()
        #expect(els.contains { $0.key == ImageZoomKeys.zoomIn && $0.label == "Vergrößern" })
        #expect(els.contains { $0.key == ImageZoomKeys.preview && $0.label == "Preview" })
        #expect(els.contains { $0.key == ImageZoomKeys.zoomOut && $0.label == "Verkleinern" })
        #expect(els.contains { $0.key == ImageZoomKeys.zoomLevel && $0.help == "Anpassen" })
        #expect(els.contains { $0.key == ImageZoomKeys.close && $0.label == "Schließen" })
        #expect(els.contains { $0.key == "stage-zoom-in" && $0.label == "Vergrößern" })
        #expect(els.contains { $0.key == "stage-zoom-out" && $0.label == "Verkleinern" })
    }

    @Test("TableView.scrollWide with scrollBar measures viewport width through scroll-area for fitting flex & virtual columns")
    func tableScrollWideWithScrollBarMeasuresViewportWidth() throws {
        struct App { var table = TableState() }
        let k = Kit.neutral(dark: true)

        // 1. Fitting flex column expands to the measured 600pt viewport width even with scrollBar(true).
        let rtFit = Runtime(state: App(), viewport: Vec2(600, 240), systemDark: true) { s, cx in
            let tbl = TableView<App>(\.table, len: { _ in 4 }, rowID: { _, i in "r\(i)" })
                .name("Fit")
                .column(TableCol("name", "Name").flex(1).min(80))
                .column(TableCol("size", "Size").width(100))
                .cell { _, i, c in .text("\(c)\(i)") }
                .scrollWide(true)
                .scrollBar(true)
                .build(s, cx: cx, kit: k)
                .wFull()
                .h(240)
            return col().size(600, 240).child(tbl)
        }
        settle(rtFit, start: 0, maxFrames: 6)
        let nameHdr = try #require(findAll(rtFit) { $0.role == .columnHeader && $0.key == "name" }.first)
        let sizeHdr = try #require(findAll(rtFit) { $0.role == .columnHeader && $0.key == "size" }.first)
        // With 600pt measured viewport and 100pt fixed column, flex column expands well past its 80pt minWidth.
        #expect(sizeHdr.rect[2] > 99.0 && sizeHdr.rect[2] < 101.0)
        #expect(nameHdr.rect[2] > 450.0, "flex column should expand to fill measured 600pt viewport, got \(nameHdr.rect[2])")

        // 2. virtualColumns + frozenColumns below 1280pt uses measured 500pt viewport (not 1280pt fallback).
        let cols = (0..<24).map { i in TableCol("c\(i)", "C\(i)").width(100) }
        let rtVirt = Runtime(state: App(), viewport: Vec2(500, 240), systemDark: true) { s, cx in
            var tbl = TableView<App>(\.table, len: { _ in 4 }, rowID: { _, i in "r\(i)" })
                .name("Wide")
            for c in cols { tbl = tbl.column(c) }
            return col().size(500, 240).child(
                tbl
                    .cell { _, i, c in .text("\(c)-\(i)") }
                    .scrollWide(true)
                    .virtualColumns(true)
                    .frozenColumns(1)
                    .scrollBar(true)
                    .build(s, cx: cx, kit: k)
                    .wFull()
                    .h(240)
            )
        }
        settle(rtVirt, start: 0, maxFrames: 6)
        let mountedHeaders = findAll(rtVirt) { $0.role == .columnHeader }
        #expect(mountedHeaders.contains { $0.key == "c0" })
        // With a 500pt viewport (band ~1500pt = ~15 cols max) vs 1280pt fallback (band ~3840pt = all 24 cols),
        // distant column c23 must NOT be mounted.
        #expect(!mountedHeaders.contains { $0.key == "c23" }, "expected virtualColumns to cull c23 at 500pt viewport, mounted=\(mountedHeaders.count)")
    }
}
