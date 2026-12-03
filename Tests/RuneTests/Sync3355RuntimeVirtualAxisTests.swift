import Testing
@testable import Rune
import RuneMotion

/// Upstream 1f9bfe157 `crates/rune/src/el/virtual_list/axis_tests.rs`: horizontal `virtual_cols`,
/// horizontal `.virtualize` inside `scroll_x`, 2D `virtual_grid` / `virtual_grid_cols`, and wide
/// unwrapped rows in vertical `virtual_rows` + `scroll_xy` (#1384).
@Suite("Sync3355 runtime virtual axis (virtual_cols / virtual_grid)")
struct Sync3355RuntimeVirtualAxisTests {
    private final class Counter: @unchecked Sendable { var views = 0 }

    private static func scrollX<S>(_ rt: Runtime<S>, _ key: String) -> (offset: Float, max: Float) {
        guard let node = rt.flatNodes.first(where: { $0.key == key }) else {
            Issue.record("scroll node \(key) missing")
            return (0, 0)
        }
        return (rt.scrollOffsets[node.path]?.x ?? 0, rt.scrollMaxExtents[node.path]?.x ?? 0)
    }

    private static func scrollY<S>(_ rt: Runtime<S>, _ key: String) -> Float {
        guard let node = rt.flatNodes.first(where: { $0.key == key }) else { return 0 }
        return rt.scrollOffsets[node.path]?.y ?? 0
    }

    /// `settle`: one frame at 0, then up to 32 frames at 60 Hz.
    private static func settle<S>(_ rt: Runtime<S>, _ t: inout Double) {
        _ = rt.frame(at: t)
        for _ in 0..<32 {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
    }

    private static func frames<S>(_ rt: Runtime<S>, _ n: Int, _ t: inout Double) {
        for _ in 0..<n {
            t += 1.0 / 60.0
            _ = rt.frame(at: t)
        }
    }

    private static func index(_ key: String?) -> Int? {
        guard let key, key.count > 1 else { return nil }
        return Int(key.dropFirst())
    }

    /// Exact issue #1384 repro: `.virtualize(..)` on a horizontal `row()` inside `scrollX()` mounts
    /// only the visible horizontal slice and lays items out along X with zero diagonal stacking.
    @Test("virtualize_in_scroll_x_lays_out_horizontally_without_diagonal_stacking")
    func virtualizeInScrollXLaysOutHorizontally() {
        let tiles = 20_000
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 600), pixelScale: 1) { _, _ in
            row().key("scroll").size(800, 600).scrollX().child(
                row().key("cols").hFull().growth(.default).virtualize(96)
                    .children((0..<tiles).map { i in el().key("t\(i)").size(96, 96) })
            )
        }
        var t = 0.0
        Self.settle(rt, &t)

        let mounted = rt.elements().filter { $0.key?.hasPrefix("t") == true }
            .sorted { (Self.index($0.key) ?? 0) < (Self.index($1.key) ?? 0) }
        #expect(mounted.count < 100, "must mount far fewer than \(tiles) tiles, mounted \(mounted.count)")
        #expect(mounted.count >= 9, "must cover the 800pt viewport, mounted \(mounted.count)")
        for e in mounted {
            let i = Self.index(e.key) ?? -1
            #expect(abs(e.rect[0] - Float(i) * 96) < 0.05, "t\(i) x=\(e.rect[0]), expected \(Float(i) * 96)")
            #expect(abs(e.rect[1]) < 0.05, "t\(i) stacked diagonally at y=\(e.rect[1])")
        }
        let (_, maxX) = Self.scrollX(rt, "scroll")
        let expected = Float(tiles) * 96 - 800
        #expect(abs(maxX - expected) < 1, "horizontal scroll max=\(maxX), expected \(expected)")
    }

    /// `El.virtualCols` windows horizontally along X with gaps, works without `.growth(..)`, remounts
    /// with zero `view` runs while scrolling sideways, and reveals unmounted columns.
    @Test("virtual_cols_remounts_horizontally_and_reveals_unmounted_items")
    func virtualColsRemountsHorizontallyAndReveals() {
        let cols = 5_000
        let w: Float = 100
        let gap: Float = 8
        let counter = Counter()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 120), pixelScale: 1) { _, _ in
            counter.views += 1
            return row().key("strip").size(800, 120).scrollX().child(
                row().key("cols").hFull().gap(gap).virtualOverscan(1.0, 0.5)
                    .virtualCols(cols, w, key: { _, i in "c\(i)" }) { _, i in
                        el().size(w, 80).child(text("Col \(i)"))
                    }
            )
        }
        var t = 0.0
        Self.settle(rt, &t)

        let initial = rt.elements().filter { ($0.key?.hasPrefix("c") == true) && $0.key != "cols" }
        #expect(!initial.isEmpty)
        #expect(initial.count < 40, "mounted \(initial.count) of \(cols) cols")
        for e in initial {
            let i = Self.index(e.key) ?? -1
            let wantX = Float(i) * (w + gap)
            #expect(abs(e.rect[0] - wantX) < 0.05, "c\(i) x=\(e.rect[0]), expected \(wantX)")
            #expect(abs(e.rect[1]) < 0.05, "c\(i) y=\(e.rect[1]), expected 0")
        }

        // Scroll sideways far past the initial window: a remount, zero view runs.
        let views0 = counter.views
        for _ in 0..<25 {
            t += 1.0 / 60.0
            rt.wheel(WheelEvent(dx: -240, dy: 0), at: Vec2(400, 60), now: t)
            _ = rt.frame(at: t)
        }
        Self.frames(rt, 30, &t)
        let (ox, _) = Self.scrollX(rt, "strip")
        #expect(ox > 3000, "expected horizontal scroll > 3000, got \(ox)")
        #expect(counter.views == views0, "horizontal virtualCols scroll must run 0 views")
        #expect((rt.virtualLists.values.first?.lastMountedRange.lowerBound ?? 0) > 0, "the window must move (remount)")

        #expect(rt.element(byKey: "c0") == nil, "c0 should be unmounted far to the left")
        let midIdx = Int((ox / (w + gap)).rounded(.down)) + 2
        let mid = rt.elements().first { $0.key == "c\(midIdx)" }
        #expect(mid != nil, "mid col c\(midIdx) mounted")
        if let mid {
            let wantDrawn = Float(midIdx) * (w + gap) - ox
            #expect(abs(mid.rect[0] - wantDrawn) < 1, "c\(midIdx) drawn x=\(mid.rect[0]), expected \(wantDrawn)")
            #expect(abs(mid.rect[1]) < 0.05, "c\(midIdx) y=\(mid.rect[1]), expected 0")
        }

        // Tx.scrollIntoView reaches an unmounted far column.
        rt.update(at: t) { _, tx in tx.scrollIntoView("c2000") }
        Self.frames(rt, 10, &t)
        let c2000 = rt.elements().first { $0.key == "c2000" }
        #expect(c2000 != nil, "c2000 mounted via reveal")
        if let c2000 {
            #expect(c2000.visible[2] > 0 && c2000.visible[3] > 0, "c2000 must be visible after scrollIntoView: \(c2000.visible)")
        }
    }

    /// `El.virtualGrid` mounts only the visible rows of a 20,000-tile wrapped grid at exact grid
    /// coordinates, remounts on scroll with zero `view` runs, reflows its column count on resize
    /// without re-keying tiles, and reveals a far tile.
    @Test("virtual_grid_mounts_visible_rows_remounts_and_reflows_on_resize")
    func virtualGridMountsRemountsAndReflows() {
        let tiles = 20_000
        let cell: Float = 96
        let gap: Float = 8
        let counter = Counter()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 600), pixelScale: 1) { _, _ in
            counter.views += 1
            return col().key("scroll").wFull().hFull().scroll(stickBottom: false).child(
                col().key("grid").wFull().gap(gap).virtualOverscan(1.0, 0.5)
                    .virtualGrid(count: tiles, cellSize: (cell, cell), key: { _, i in "t\(i)" }) { _, i in
                        el().size(cell, cell).child(text("\(i)"))
                    }
            )
        }
        var t = 0.0
        Self.settle(rt, &t)

        // 800pt wide with 96pt cells and 8pt gap -> floor((800 + 8) / (96 + 8)) = 7 columns.
        let mounted = rt.elements().filter { $0.key?.hasPrefix("t") == true }
        #expect(mounted.count < 200, "must mount only visible + overscan rows, got \(mounted.count) of \(tiles)")
        #expect(mounted.count >= 42, "must cover the 600pt viewport (~6 rows * 7 cols), got \(mounted.count)")
        for e in mounted {
            let i = Self.index(e.key) ?? -1
            let (c, r) = (i % 7, i / 7)
            #expect(abs(e.rect[0] - Float(c) * (cell + gap)) < 0.05, "t\(i) x=\(e.rect[0]), expected \(Float(c) * (cell + gap))")
            #expect(abs(e.rect[1] - Float(r) * (cell + gap)) < 0.05, "t\(i) y=\(e.rect[1]), expected \(Float(r) * (cell + gap))")
        }

        // Scroll down far past the initial window: a remount, zero view runs.
        let views0 = counter.views
        for _ in 0..<25 {
            t += 1.0 / 60.0
            rt.wheel(WheelEvent(dx: 0, dy: -240), at: Vec2(400, 300), now: t)
            _ = rt.frame(at: t)
        }
        Self.frames(rt, 30, &t)
        #expect(counter.views == views0, "scrolling virtualGrid must run 0 views")
        #expect(rt.element(byKey: "t0") == nil, "t0 must be unmounted after scrolling down")

        // Resize to 420pt wide -> floor((420 + 8) / 104) = 4 columns; tiles reflow without re-keying.
        rt.setViewport(Vec2(420, 600), pixelScale: 1)
        Self.frames(rt, 16, &t)
        let scrollY = Self.scrollY(rt, "scroll")
        let reflowed = rt.elements().filter { $0.key?.hasPrefix("t") == true }
        #expect(!reflowed.isEmpty && reflowed.count < 150, "reflowed \(reflowed.count)")
        for e in reflowed {
            let i = Self.index(e.key) ?? -1
            let (c, r) = (i % 4, i / 4)
            let wantX = Float(c) * (cell + gap)
            let wantY = Float(r) * (cell + gap) - scrollY
            #expect(abs(e.rect[0] - wantX) < 0.5, "reflowed t\(i) x=\(e.rect[0]), expected \(wantX)")
            #expect(abs(e.rect[1] - wantY) < 0.5, "reflowed t\(i) y=\(e.rect[1]), expected \(wantY)")
        }

        // Tx.scrollIntoView mounts and reveals a far-offscreen grid tile.
        rt.update(at: t) { _, tx in tx.scrollIntoView("t10000") }
        Self.frames(rt, 10, &t)
        let t10k = rt.elements().first { $0.key == "t10000" }
        #expect(t10k != nil, "t10000 mounted")
        if let t10k {
            #expect(t10k.visible[2] > 0 && t10k.visible[3] > 0, "t10000 must be visible: \(t10k.visible)")
        }
    }

    /// `El.virtualGridCols` locks a fixed column count regardless of container width.
    @Test("virtual_grid_cols_locks_column_count")
    func virtualGridColsLocksColumnCount() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 400), pixelScale: 1) { _, _ in
            col().key("scroll").size(800, 400).scroll(stickBottom: false).child(
                col().key("grid").wFull().gaps(10, 6)
                    .virtualGrid(count: 500, cellSize: (80, 50), key: { _, i in "g\(i)" }) { _, _ in el().size(80, 50) }
                    .virtualGridCols(3)
            )
        }
        var t = 0.0
        Self.settle(rt, &t)
        for i in 0..<12 {
            let e = rt.elements().first { $0.key == "g\(i)" }
            #expect(e != nil, "g\(i) mounted")
            guard let e else { continue }
            let (c, r) = (i % 3, i / 3)
            #expect(abs(e.rect[0] - Float(c) * 86) < 0.05, "g\(i) x=\(e.rect[0])")
            #expect(abs(e.rect[1] - Float(r) * 60) < 0.05, "g\(i) y=\(e.rect[1])")
        }
    }

    /// Wide unwrapped rows inside vertical `virtualRows` + `scrollXY()` are not cut at the viewport
    /// width (`.wFull()`, `.grow(1)`, multi-child `scrollXY`, wrapper columns): the list takes the
    /// widest mounted row's natural width and scrolls sideways.
    @Test("wide_virtual_rows_in_scroll_xy_are_not_clipped_horizontally", arguments: [0, 1, 2, 3])
    func wideVirtualRowsInScrollXYAreNotClipped(mode: Int) {
        let longLine = String(repeating: "x", count: 2_000)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 600), pixelScale: 1) { _, _ in
            func makeRows() -> El<Int> {
                let base: El<Int> = mode == 1
                    ? col().key("rows").grow(1).growth(.default)
                    : col().key("rows").wFull().growth(.default)
                return base.virtualRows(200, 24, key: { _, i in "r\(i)" }) { _, i in
                    if i == 0 {
                        return row().wFull().h(24).child(text(longLine).key("wide_txt"))
                    }
                    return row().wFull().h(24).child(text("short \(i)"))
                }
            }
            switch mode {
            case 0, 1:
                return col().key("vp").size(800, 600).scrollXY().child(makeRows())
            case 2:
                return col().key("vp").size(800, 600).scrollXY()
                    .children([el().key("hdr").wFull().h(30), makeRows()])
            default:
                return col().key("vp").size(800, 600).scrollXY()
                    .child(col().key("wrap").wFull().child(makeRows()))
            }
        }
        var t = 0.0
        Self.settle(rt, &t)

        guard let wide = rt.elements().first(where: { $0.key == "wide_txt" }),
              let r0 = rt.elements().first(where: { $0.key == "r0" }) else {
            Issue.record("mode \(mode): wide text / r0 not mounted")
            return
        }
        #expect(wide.rect[2] > 4_000, "mode \(mode): 2000-char unwrapped text width \(wide.rect[2]) was cut")
        #expect(r0.rect[2] >= wide.rect[2] - 1, "mode \(mode): row width \(r0.rect[2]) cut shorter than text width \(wide.rect[2])")
        let (_, maxX) = Self.scrollX(rt, "vp")
        #expect(maxX >= wide.rect[2] - 801, "mode \(mode): scrollXY max_x \(maxX) did not reach wide row \(wide.rect[2])")

        // Sideways scrolling actually moves the viewport to the far right edge of r0.
        rt.update(at: t) { _, tx in tx.scrollToInstant("vp", x: 99_999, y: 0) }
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        let (ox, _) = Self.scrollX(rt, "vp")
        #expect(ox > 4_000 && abs(ox - maxX) < 1, "mode \(mode): sideways offset \(ox) failed to scroll to max_x \(maxX)")
    }

    // MARK: - Pure helpers (`axis.rs`)

    @Test("VirtualGridSpec.colsForWidth derives columns from width and honours a fixed count")
    func gridSpecColumns() {
        let spec = VirtualGridSpec(cellW: 96, cellH: 96, cols: nil)
        #expect(spec.isActive)
        #expect(spec.colsForWidth(800, padLeft: 0, padRight: 0, colGap: 8) == 7)
        #expect(spec.colsForWidth(420, padLeft: 0, padRight: 0, colGap: 8) == 4)
        #expect(spec.colsForWidth(50, padLeft: 0, padRight: 0, colGap: 8) == 1)
        #expect(spec.colsForWidth(.infinity, padLeft: 0, padRight: 0, colGap: 8) == 1)
        #expect(VirtualGridSpec(cellW: 96, cellH: 96, cols: 0).colsForWidth(800, padLeft: 0, padRight: 0, colGap: 8) == 1)
        #expect(VirtualGridSpec(cellW: 0, cellH: 0, cols: 3).isActive == false)
    }

    @Test("resolve_horizontal: explicit axis wins, grids are vertical, rows in scrollX auto-detect")
    func resolveHorizontal() {
        let plainRow: El<Int> = row().virtualize(10)
        #expect(virtualResolveHorizontal(plainRow, scrollAxes: .horizontal))
        #expect(virtualResolveHorizontal(plainRow, scrollAxes: .both))
        #expect(!virtualResolveHorizontal(plainRow, scrollAxes: .vertical))
        #expect(!virtualResolveHorizontal(plainRow, scrollAxes: nil))
        let column: El<Int> = col().virtualize(10)
        #expect(!virtualResolveHorizontal(column, scrollAxes: .horizontal))
        let cols: El<Int> = col().virtualCols(10, 10, key: { _, i in "\(i)" }) { _, _ in el() }
        #expect(cols.layout.direction == .row, "virtualCols turns a column into a row")
        #expect(virtualResolveHorizontal(cols, scrollAxes: .vertical))
        let rows: El<Int> = row().virtualRows(10, 10, key: { _, i in "\(i)" }) { _, _ in el() }
        #expect(!virtualResolveHorizontal(rows, scrollAxes: .horizontal))
        let grid: El<Int> = row().virtualGrid(count: 10, cellSize: (10, 10), key: { _, i in "\(i)" }) { _, _ in el() }
        #expect(!virtualResolveHorizontal(grid, scrollAxes: .horizontal))
        #expect(grid.virtualGridSpec?.isActive == true)
        let locked = grid.virtualGridCols(0)
        #expect(locked.virtualGridSpec?.cols == 1)
        let early: El<Int> = col().virtualGridCols(4)
            .virtualGrid(count: 10, cellSize: (10, 10), key: { _, i in "\(i)" }) { _, _ in el() }
        #expect(early.virtualGridSpec?.cols == 4, "virtualGridCols may come before virtualGrid")
    }

    @Test("width_bound / gap_x / grid_gaps mirror height_bound / gap_y")
    func widthBoundAndGaps() {
        let fixed: El<Int> = el().w(300).maxW(200)
        #expect(virtualWidthBound(fixed.layout, available: 800) == 200)
        let auto: El<Int> = el().minW(900)
        #expect(virtualWidthBound(auto.layout, available: 800) == 900)
        let r: El<Int> = row().gap(8)
        #expect(virtualGapX(r.layout) == 8)
        let c: El<Int> = col().gap(8)
        #expect(virtualGapX(c.layout) == 0)
        let g: El<Int> = col().gaps(10, 6)
        let gaps = virtualGridGaps(g.layout)
        #expect(gaps.col == 6 && gaps.row == 10)
    }
}
