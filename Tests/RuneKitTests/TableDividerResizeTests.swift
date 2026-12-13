import Rune
@testable import RuneKit
import Testing

@Suite("Table divider resizing")
struct TableDividerResizeTests {
    private struct App { var table = TableState() }
    private var network: [TableCol] {
        [
            TableCol("num", "#").label("Row").width(48),
            TableCol("method", "Method").width(74),
            TableCol("host", "Host").flex(1),
            TableCol("path", "Path").flex(2),
            TableCol("status", "Status").width(64),
            TableCol("kind", "Type").width(96),
            TableCol("size", "Size").width(84),
            TableCol("time", "Time").width(72).max(120)
        ]
    }

    private final class Fixture {
        let rt: Runtime<App>
        var now: Double = 0
        var state: TableState { rt.state.table }

        init(_ columns: [TableCol], width: Float = 1000, custom: Bool = false, paired: Bool = true, padding: Float? = nil) {
            rt = Runtime(state: App(), viewport: Vec2(width, 300), systemDark: true) { s, cx in
                var table = TableView<App>(\.table, len: { _ in 6 }, rowID: { _, i in "r\(i)" })
                    .pairedResize(paired)
                for c in columns { table = table.column(c) }
                let kit = Kit.neutral(dark: true)
                if let padding {
                    var style = TableStyle.fromKit(kit)
                    style.cellPad = padding
                    table = table.style(style)
                }
                let root: El<App> = col().size(width, 300)
                if custom {
                    var cells: El<App> = row().wFull().h(32)
                    for c in table.visibleColumns(s) {
                        cells = cells.child(c.sizeEl(
                            el().key(c.id).role(.gridCell).hFull(),
                            overrideWidth: s.table.columnWidth(c.id)))
                    }
                    return root.child(table.header(s, kit: kit)).child(cells)
                }
                return root.child(table.cell { _, i, c in .text("\(c)-\(i)") }.build(s, cx: cx, kit: kit))
            }
            settle()
        }

        func settle() {
            for _ in 0..<3 {
                rt.frame(at: now)
                now += 1 / 60
            }
        }

        func header(_ id: String) throws -> [Float] {
            try #require(rt.elements().first { $0.role == .columnHeader && $0.key == id && !$0.exiting }?.rect)
        }

        func edge(_ label: String) throws -> Vec2 {
            let r = try #require(rt.elements().first { $0.label == "Resize \(label)" && !$0.exiting }?.rect)
            return Vec2(r[0] + r[2] / 2, r[1] + r[3] / 2)
        }

        func drag(_ label: String, _ dx: Float) throws {
            let p = try edge(label)
            now += 0.6
            rt.pointerMove(to: p, at: now)
            rt.pointerDown(at: p, at: now + 0.01)
            rt.frame(at: now + 0.01)
            for step in 1...4 {
                now += 0.025
                rt.pointerMove(to: Vec2(p.x + dx * Float(step) / 4, p.y), at: now)
                rt.frame(at: now)
            }
            now += 0.02
            rt.pointerUp(at: Vec2(p.x + dx, p.y), at: now)
            settle()
        }

        func doubleClick(_ label: String) throws {
            let p = try edge(label)
            now += 1
            for _ in 0..<2 {
                rt.pointerDown(at: p, at: now)
                rt.pointerUp(at: p, at: now + 0.01)
                now += 0.06
            }
            // Allow the animated return to the declared widths to finish.
            for _ in 0..<60 {
                rt.frame(at: now)
                now += 1 / 60
            }
        }

        func expectWidths(_ columns: [(String, Float)], sourceLocation: SourceLocation = #_sourceLocation) throws {
            var x: Float = 0
            for (id, width) in columns {
                let h = try header(id)
                #expect(abs(h[0] - x) < 0.5, "\(id) header x \(h[0]) vs \(x)", sourceLocation: sourceLocation)
                #expect(abs(h[2] - width) < 0.5, "\(id) header width \(h[2]) vs \(width)", sourceLocation: sourceLocation)
                let cells = rt.elements().filter { !$0.exiting && $0.key == id && $0.role == .gridCell }
                #expect(!cells.isEmpty, "Expected visible body cell for \(id)", sourceLocation: sourceLocation)
                for cell in cells {
                    #expect(abs(cell.rect[0] - h[0]) < 0.5 && abs(cell.rect[2] - h[2]) < 0.5,
                            "\(id) body \(cell.rect) vs header \(h)", sourceLocation: sourceLocation)
                }
                x += width
            }
        }
    }

    @Test func pairClampsOneDeltaEvenAtDegenerateBounds() {
        func check(
            _ left: Float, _ lower: Float, _ upper: Float, _ right: Float, _ lo: Float, _ hi: Float,
            _ dx: Float, _ l: Float, _ r: Float, sourceLocation: SourceLocation = #_sourceLocation
        ) {
            let pair = TableResize.clampPair(left: left, leftMin: lower, leftMax: upper,
                                             right: right, rightMin: lo, rightMax: hi, dx: dx)
            #expect(pair.0 == l && pair.1 == r, sourceLocation: sourceLocation)
        }
        check(200, 48, .infinity, 100, 48, .infinity, -60, 140, 160)
        check(200, 48, .infinity, 100, 48, .infinity, 30, 230, 70)
        check(100, 60, 200, 100, 40, 300, -90, 60, 140)
        check(100, 40, 300, 100, 60, 200, 90, 140, 60)
        check(100, 40, 125, 200, 40, 300, 90, 125, 175)
        check(200, 40, 300, 100, 40, 130, -90, 170, 130)
        check(80, 80, 40, 100, 48, 200, 30, 80, 100)
        check(30, 48, 200, 30, 48, 200, 10, 48, 48)
        for d in [Float.nan, .infinity, -.infinity] {
            check(120, 48, 300, 80, 48, 300, d, 120, 80)
            check(d, 48, 300, 80, 48, 300, 10, 58, 70)
        }
    }

    @Test func resetTouchesOnlyTheSelectedPair() {
        var state = TableState()
        state.widths = ["num": 60, "path": 240, "status": 122, "time": 90]
        state.resetDividerWidths("path", "status")
        #expect(state.widths == ["num": 60, "time": 90])
        state.resetDividerWidths("time", nil)
        #expect(state.widths == ["num": 60])
    }

    @Test func mixedAndFlexibleColumnsPreserveUnrelatedEdges() throws {
        let fixture = Fixture(network)
        let path = try fixture.header("path")
        let host = try fixture.header("host")
        let kind = try fixture.header("kind")
        try fixture.drag("Path", -80)
        #expect(abs(try fixture.header("path")[2] - path[2] + 80) < 0.5)
        #expect(abs(try fixture.header("status")[2] - 144) < 0.5)
        #expect(abs(try fixture.header("host")[2] - host[2]) < 0.5)
        #expect(abs(try fixture.header("kind")[0] - kind[0]) < 0.5)
        try fixture.drag("Path", 120)
        #expect(abs(try fixture.header("status")[2] - 48) < 0.5)
        #expect(abs(try fixture.header("kind")[0] - kind[0]) < 0.5)

        let other = Fixture(network)
        try other.drag("Status", 30)
        #expect(abs(try other.header("status")[2] - 94) < 0.5)
        #expect(abs(try other.header("kind")[2] - 66) < 0.5)
        try other.drag("Host", 50)
        #expect(abs(try other.header("host")[2] - host[2] - 50) < 0.5)
        #expect(abs(try other.header("path")[2] - path[2] + 50) < 0.5)
        #expect(abs(try other.header("status")[2] - 94) < 0.5)
    }

    @Test func pairedDragClampsAtBothColumnsLimits() throws {
        let fixture = Fixture([
            TableCol("lead", "Lead").flex(1),
            TableCol("left", "Left").width(120).min(80).max(150),
            TableCol("right", "Right").width(120).min(70).max(145),
            TableCol("tail", "Tail").width(100)
        ], width: 600)
        try fixture.drag("Left", 200)
        try fixture.expectWidths([("lead", 260), ("left", 150), ("right", 90), ("tail", 100)])
        for _ in 0..<2 {
            try fixture.drag("Left", -200)
            try fixture.expectWidths([("lead", 260), ("left", 95), ("right", 145), ("tail", 100)])
        }
    }

    @Test func doubleClickResetsBothColumnsOnly() throws {
        let fixture = Fixture(network)
        let path = try fixture.header("path")[2]
        fixture.rt.update(at: fixture.now) { s, _ in s.table.setColumnWidth("method", 110) }
        fixture.settle()
        try fixture.drag("Path", -80)
        #expect(fixture.state.columnWidth("path") != nil)
        #expect(fixture.state.columnWidth("status") == 144)
        try fixture.doubleClick("Path")
        #expect(fixture.state.widths == ["method": 110])
        fixture.rt.update(at: fixture.now) { s, tx in
            s.table.resetColumnWidth("method")
            tx.instant()
        }
        fixture.settle()
        #expect(abs(try fixture.header("path")[2] - path) < 0.5)
        #expect(abs(try fixture.header("status")[2] - 64) < 0.5)
    }

    @Test func escapeRestoresBothOverridesOrTheirAbsence() throws {
        for preset: [String: Float] in [[:], ["path": 320, "status": 110]] {
            let fixture = Fixture(network)
            let rt = fixture.rt
            rt.update(at: fixture.now) { s, _ in s.table.widths = preset }
            fixture.settle()
            let start = try fixture.edge("Path")
            let end = Vec2(start.x - 40, start.y)
            rt.pointerDown(at: start, at: 0.4)
            rt.pointerMove(to: end, at: 0.42)
            rt.frame(at: 0.42)
            #expect(fixture.state.columnWidth("path") != preset["path"])
            #expect(fixture.state.columnWidth("status") != preset["status"])
            #expect(ColumnWindowMath.pinnedIndices(state: fixture.state, columns: network) == [3, 4])
            _ = rt.keyDown(KeyEvent(key: .escape), at: 0.44)
            rt.frame(at: 0.44)
            #expect(fixture.state.widths == preset)
            rt.pointerUp(at: end, at: 0.46)
            rt.frame(at: 0.46)
            #expect(fixture.state.widths == preset)
            #expect(ColumnWindowMath.pinnedIndices(state: fixture.state, columns: network).isEmpty)
        }
    }

    @Test func hiddenLockedAndTrailingColumns() throws {
        let fixture = Fixture(network)
        try fixture.drag("Time", 200)
        #expect(fixture.state.columnWidth("time") == 120)
        try fixture.drag("Time", -200)
        #expect(fixture.state.columnWidth("time") == 48)
        try fixture.doubleClick("Time")
        #expect(fixture.state.columnWidth("time") == nil)
        #expect(abs(try fixture.header("time")[2] - 72) < 0.5)
        fixture.rt.update(at: fixture.now) { s, _ in s.table.hideColumn("status") }
        fixture.settle()
        try fixture.drag("Path", -40)
        #expect(fixture.state.columnWidth("status") == nil)
        #expect(fixture.state.columnWidth("kind") == 136)
        let columns = [TableCol("name", "Name").width(200), TableCol("kind", "Kind").width(150)]
        for lock in [true, false] {
            let single = Fixture([columns[0], columns[1].resizable(!lock)], width: 600, paired: lock)
            try single.drag("Name", 180)
            #expect(single.state.columnWidth("name") == 380)
            #expect(single.state.columnWidth("kind") == nil)
        }
    }

    @Test func customAndStandardCellsStayAlignedWithFractionalAndCappedFlex() throws {
        let cases: [(Float, Float, Float, Float, Float, Float)] = [
            // Container width, flex A, flex B, B cap, initial A and B widths.
            (600, 0.5, 1, .infinity, 160, 320),
            (600, 0.3, 0.3, .infinity, 144, 144),
            (600, 0.5, 1, 100, 240, 100),
            (300, 0.5, 1, 100, 80, 100)
        ]
        for (width, a, b, cap, wa, wb) in cases {
            for custom in [false, true] {
                let fixture = Fixture([
                    TableCol("a", "A").flex(a), TableCol("b", "B").flex(b).max(cap),
                    TableCol("c", "C").width(120)
                ], width: width, custom: custom, padding: 0)
                try fixture.expectWidths([("a", wa), ("b", wb), ("c", 120)])
                try fixture.drag("B", -20)
                #expect(fixture.state.columnWidth("a") == nil)
                try fixture.expectWidths([("a", wa), ("b", wb - 20), ("c", 140)])
                try fixture.doubleClick("B")
                #expect(fixture.state.widths.isEmpty)
                try fixture.expectWidths([("a", wa), ("b", wb), ("c", 120)])
            }
        }
    }

    @Test func zeroDeltaOrReturningToStartDoesNotFreezeFlexibleColumns() throws {
        let fixture = Fixture([
            TableCol("left", "Left").flex(1).min(100),
            TableCol("right", "Right").width(120).min(80).max(120)
        ], width: 600)
        try fixture.drag("Left", -60)
        #expect(fixture.state.widths.isEmpty)
        try fixture.expectWidths([("left", 480), ("right", 120)])
        let p = try fixture.edge("Left")
        fixture.rt.pointerDown(at: p, at: 2)
        fixture.rt.pointerMove(to: Vec2(p.x + 30, p.y), at: 2.1)
        fixture.rt.frame(at: 2.1)
        #expect(fixture.state.widths == ["left": 510, "right": 90])
        fixture.rt.pointerMove(to: p, at: 2.2)
        fixture.rt.frame(at: 2.2)
        #expect(fixture.state.widths.isEmpty)
        fixture.rt.pointerUp(at: p, at: 2.3)
        fixture.rt.frame(at: 2.3)
        #expect(fixture.state.widths.isEmpty)
        let equal = Fixture([TableCol("a", "A").min(120), TableCol("b", "B").min(120)], width: 240)
        for dx: Float in [-40, 40] {
            try equal.drag("A", dx)
            #expect(equal.state.widths.isEmpty)
        }
    }
}
