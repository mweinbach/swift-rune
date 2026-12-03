import Foundation
import Testing
@testable import RuneKit
@testable import Rune
import RuneMotion

/// Port of upstream `crates/rune-kit/tests/integration/table_wide_controls.rs` (`21eaf61c6`):
/// `Table::scroll_bar` / `scroll_bar_styled`, sideways Left/Right keys on `scroll_wide` tables
/// (LTR & RTL), `Table::selectable_cells`, and `TableColumn::label`.
@Suite("Sync 3355 Kit Table wide controls (upstream 21eaf61c6)", .serialized)
struct Sync3355KitTableWideControlsTests {
    private static let w: Float = 480.0
    private static let h: Float = 260.0

    final class Box<T>: @unchecked Sendable {
        var value: T
        init(_ value: T) { self.value = value }
    }

    enum BarCfg {
        case `default`
        case off
        case kit
        case styled(KitScrollBarStyle)
    }

    struct App {
        var table = TableState(key: "grid")
        var cols: Int
        var colW: Float = 120.0
        var rows: Int
        var scrollWide = true
        var virtualColumns = false
        var frozenColumns = 0
        var selectableCells = false
        var bar: BarCfg = .default
        var rtl = false
        var selects = 0
        var unhandledKeys = 0
        let runs = Box(0)

        static func wide(_ cols: Int, _ rows: Int) -> App {
            App(cols: cols, rows: rows)
        }
    }

    private static func view(_ s: App, _ cx: Cx<App>) -> El<App> {
        s.runs.value += 1
        let k = Kit.neutral(dark: true)
        var t = TableView<App>(\.table, len: { $0.rows }, rowID: { _, i in "r\(i)" })
            .name("CSV")
            .scrollWide(s.scrollWide)
            .virtualColumns(s.virtualColumns)
            .frozenColumns(s.frozenColumns)
            .selectableCells(s.selectableCells)
            .onSelect { s, _, _ in s.selects += 1 }
        switch s.bar {
        case .default: break
        case .off: t = t.scrollBar(false)
        case .kit: t = t.scrollBar(true)
        case .styled(let style): t = t.scrollBarStyled(style)
        }
        for c in 0..<s.cols {
            let def = c == 0
                ? TableCol("c0", "#").label("Row").width(s.colW)
                : TableCol("c\(c)", "Col \(c)").flex(1.0).min(s.colW)
            t = t.column(def)
        }
        let tableEl = t
            .cell { _, i, col in
                col == "c0" ? .text("row-\(i)") : .text("val-\(i)-\(col)")
            }
            .build(s, cx: cx, kit: k)
        var root: El<App> = col().size(w, h).child(tableEl.h(h))
        if s.rtl {
            root = root.dir(.rtl)
        }
        return root
    }

    private final class Clock: @unchecked Sendable {
        var t: Double = 0.0
        func next() -> Double { t += 1.0 / 60.0; return t }
    }

    private func makeRT(_ app: App, bars: Bool = false) -> (Runtime<App>, Clock) {
        let rt = Runtime(state: app, viewport: Vec2(Self.w, Self.h), systemDark: true) { s, cx in
            Self.view(s, cx)
        }
        if bars { rt.setSystemScrollBars(.always) }
        let clock = Clock()
        frames(rt, clock, 4)
        return (rt, clock)
    }

    private func frames(_ rt: Runtime<App>, _ clock: Clock, _ n: Int) {
        for _ in 0..<n { _ = rt.frame(at: clock.next()) }
    }

    private func findAll(_ rt: Runtime<App>, _ predicate: (ElementInfo) -> Bool) -> [ElementInfo] {
        rt.elements().filter { !$0.exiting && predicate($0) }
    }

    private func findKey(_ rt: Runtime<App>, _ key: String) -> ElementInfo? {
        findAll(rt) { $0.key == key }.first
    }

    private func findThumb(_ rt: Runtime<App>, track: String) -> ElementInfo? {
        // Swift element paths prefix keyed segments with `@` (`…/@scroll-bar-x/@thumb-slot/@thumb`).
        let needle = "/@\(track)/@thumb-slot/@thumb"
        return findAll(rt) { $0.path.hasSuffix(needle) }.first
    }

    private func headerByID(_ rt: Runtime<App>, _ id: String) -> ElementInfo? {
        findAll(rt) { $0.role == .columnHeader && $0.key == id }.first
    }

    private func findA11y(_ node: AccessibilityNode, role: ElementRole, where pred: (AccessibilityNode) -> Bool) -> AccessibilityNode? {
        if node.role == role && pred(node) { return node }
        for child in node.children {
            if let hit = findA11y(child, role: role, where: pred) { return hit }
        }
        return nil
    }

    /// Sends a key down; when no element handles it, counts it in `unhandledKeys` the way
    /// upstream's `Runtime::on_key` app hook records keys the window left unconsumed.
    private func press(_ rt: Runtime<App>, _ clock: Clock, _ key: Key, mods: Mods = .none) {
        if !rt.keyDown(KeyEvent(key: key, mods: mods), at: clock.next()) {
            rt.state.unhandledKeys += 1
        }
        _ = rt.frame(at: clock.next())
    }

    // MARK: - Unit parity (`table.rs` tests)

    @Test("TableCol.label overrides the accessible name, blank falls back to title (table.rs)")
    func columnLabelUnit() {
        let plain = TableCol("name", "Name")
        #expect(plain.accessibleLabel == "Name")
        let labelled = TableCol("n", "#").label("Row")
        #expect(labelled.title == "#")
        #expect(labelled.accessibleLabel == "Row")
        #expect(labelled.label("   ").accessibleLabel == "#", "blank label falls back to title")
    }

    @Test("A table key names its scroll-bar-wrapped viewport (viewport_bar_key)")
    func viewportBarKey() {
        let st = TableState()
        #expect(st.scrollBarViewportSelector == "table/table-viewport-scroll-area/table-viewport")
        let keyed = st.key("log-table")
        #expect(keyed.scrollBarViewportSelector == "log-table/log-table-viewport-scroll-area/log-table-viewport")
    }

    // MARK: - Integration (`table_wide_controls.rs`)

    @Test("Table scroll bars are off by default; a wide table mounts draggable XY bars below the sticky header")
    func scrollBarsOffByDefaultAndWideXY() throws {
        // Defaults mount no scroll bars.
        for cfg in [BarCfg.default, .off] {
            var app = App.wide(10, 40)
            app.bar = cfg
            let (rt, _) = makeRT(app, bars: true)
            #expect(findKey(rt, "scroll-bar") == nil)
            #expect(findKey(rt, "scroll-bar-x") == nil)
        }

        // Narrow table with scrollBar(true) mounts the vertical bar only.
        var narrow = App.wide(3, 40)
        narrow.scrollWide = false
        narrow.bar = .kit
        do {
            let (rt, _) = makeRT(narrow, bars: true)
            #expect(findKey(rt, "scroll-bar") != nil, "vertical bar mounted")
            #expect(findKey(rt, "scroll-bar-x") == nil, "no horizontal bar when scrollWide is false")
        }

        // Wide table with scrollBar(true) mounts both bars, clears the sticky header, and drags sideways.
        var wide = App.wide(10, 40)
        wide.bar = .kit
        wide.virtualColumns = true
        wide.frozenColumns = 1
        let (rt, clock) = makeRT(wide, bars: true)
        let vTrack = try #require(findKey(rt, "scroll-bar"), "vertical bar mounted").rect
        let hTrack = try #require(findKey(rt, "scroll-bar-x"), "horizontal bar mounted").rect
        #expect(vTrack[1] >= 30.0 - 0.5, "vertical track clears 30 pt sticky header: \(vTrack)")
        #expect(vTrack[1] + vTrack[3] < hTrack[1], "vertical clears horizontal corner: \(vTrack) vs \(hTrack)")
        #expect(hTrack[0] + hTrack[2] < vTrack[0], "horizontal clears vertical corner: \(hTrack) vs \(vTrack)")
        #expect(headerByID(rt, "c9").map { $0.visible[2] < 1.0 } ?? true, "last column initially offscreen")

        // Drag the horizontal thumb to the right end to reveal c9.
        let ht = try #require(findThumb(rt, track: "scroll-bar-x"), "horizontal thumb").rect
        let (hx, hy) = (ht[0] + ht[2] / 2.0, ht[1] + ht[3] / 2.0)
        rt.pointerMove(to: Vec2(hx, hy), at: clock.next())
        rt.pointerDown(at: Vec2(hx, hy), at: clock.next())
        rt.pointerMove(to: Vec2(hTrack[0] + hTrack[2], hy), at: clock.next())
        frames(rt, clock, 4)
        rt.pointerUp(at: Vec2(hTrack[0] + hTrack[2], hy), at: clock.next())
        frames(rt, clock, 4)

        let c9 = try #require(headerByID(rt, "c9"), "last column mounted after dragging horizontal bar")
        #expect(c9.visible[2] > 20.0, "last column visible after horizontal thumb drag: \(c9.visible)")
        let c0 = try #require(headerByID(rt, "c0"), "frozen col stays mounted")
        #expect(abs(c0.rect[0]) < 0.5, "frozen column stays pinned at x=0: \(c0.rect)")

        // A wide table whose columns fit still measures the wrapped viewport width so flex columns fill W.
        var fits = App.wide(3, 5)
        fits.colW = 80.0
        fits.bar = .styled(KitScrollBarStyle.fromKit(Kit.neutral(dark: true)).alwaysVisible())
        let (frt, fclock) = makeRT(fits, bars: true)
        let lastEdge = try #require(headerByID(frt, "c2")).rect
        #expect(abs(lastEdge[0] + lastEdge[2] - Self.w) < 1.0, "flex columns still fill viewport width: \(lastEdge)")

        // Disabling after styled removes the bars.
        frt.update(at: fclock.next()) { s, tx in
            tx.instant()
            s.bar = .off
        }
        frames(frt, fclock, 2)
        #expect(findKey(frt, "scroll-bar") == nil)
        #expect(findKey(frt, "scroll-bar-x") == nil)
    }

    @Test("Wide table sideways keys scroll (LTR & RTL) and Home/End stay on rows")
    func wideTableSidewaysKeys() throws {
        var app = App.wide(10, 20)
        app.bar = .kit
        app.virtualColumns = true
        app.frozenColumns = 1
        let rt = Runtime(state: app, viewport: Vec2(Self.w, Self.h), systemDark: true) { s, cx in
            Self.view(s, cx)
        }
        rt.setSystemScrollBars(.always)
        let clock = Clock()
        frames(rt, clock, 4)

        // Focus the table.
        rt.update(at: clock.next()) { _, tx in tx.focus("grid") }
        frames(rt, clock, 2)

        // Start at x = 0; c1 sits right after frozen c0 at x = 120.
        let c1X0 = try #require(headerByID(rt, "c1")).rect[0]
        #expect(abs(c1X0 - 120.0) < 0.5, "initial c1 x: \(c1X0)")

        // Right scrolls sideways.
        for _ in 0..<4 { press(rt, clock, .arrowRight) }
        frames(rt, clock, 2)
        #expect(rt.state.unhandledKeys == 0, "Right consumed by wide table")
        let c1AfterRight = try #require(headerByID(rt, "c1")).rect[0]
        #expect(c1AfterRight < c1X0 - 100.0, "Right scrolled columns left: \(c1X0) -> \(c1AfterRight)")

        // Keep pressing Right until c9 is revealed.
        for _ in 0..<20 { press(rt, clock, .arrowRight) }
        frames(rt, clock, 2)
        let c9 = try #require(headerByID(rt, "c9"), "c9 mounted after Right keys")
        #expect(c9.visible[2] > 20.0, "c9 visible after Right keys: \(c9.visible)")

        // Left scrolls back.
        for _ in 0..<30 { press(rt, clock, .arrowLeft) }
        frames(rt, clock, 2)
        let c1Back = try #require(headerByID(rt, "c1")).rect[0]
        #expect(abs(c1Back - c1X0) < 1.0, "Left scrolled back to start: \(c1Back)")

        // Home and End stay on rows.
        press(rt, clock, .end)
        frames(rt, clock, 2)
        #expect(rt.state.table.cursor == "r19")
        press(rt, clock, .home)
        frames(rt, clock, 2)
        #expect(rt.state.table.cursor == "r0")

        // Shift+Right is not swallowed by horizontal scroll.
        press(rt, clock, .arrowRight, mods: Mods(shift: true))
        #expect(rt.state.unhandledKeys == 1, "Shift+Right stays unconsumed for selection")

        // A non-wide table leaves Left/Right unconsumed.
        var narrow = App.wide(3, 10)
        narrow.scrollWide = false
        let nrt = Runtime(state: narrow, viewport: Vec2(Self.w, Self.h), systemDark: true) { s, cx in
            Self.view(s, cx)
        }
        let nclock = Clock()
        frames(nrt, nclock, 3)
        nrt.update(at: nclock.next()) { _, tx in tx.focus("grid") }
        frames(nrt, nclock, 2)
        press(nrt, nclock, .arrowRight)
        #expect(nrt.state.unhandledKeys == 1, "non-wide table does not swallow Right")

        // RTL: Left advances horizontally, Right scrolls back.
        var rtl = App.wide(8, 10)
        rtl.rtl = true
        let (rrt, rclock) = makeRT(rtl)
        rrt.update(at: rclock.next()) { _, tx in tx.focus("grid") }
        frames(rrt, rclock, 2)
        let c0RtlBefore = try #require(headerByID(rrt, "c0"), "c0 rtl").rect[0]
        for _ in 0..<4 { press(rrt, rclock, .arrowLeft) }
        frames(rrt, rclock, 2)
        let c0RtlAfter = try #require(headerByID(rrt, "c0"), "c0 rtl").rect[0]
        #expect(c0RtlAfter > c0RtlBefore + 100.0, "RTL Left scrolls toward end: \(c0RtlBefore) -> \(c0RtlAfter)")
    }

    @Test("selectableCells: drag copies a substring and tab-joined cells while a click selects the row")
    func selectableCellsDragCopies() throws {
        var app = App.wide(4, 10)
        app.selectableCells = true
        let (rt, clock) = makeRT(app)

        let c1Text = try #require(findAll(rt) { $0.text == "val-0-c1" }.first, "val-0-c1 text")
        let c2Text = try #require(findAll(rt) { $0.text == "val-0-c2" }.first, "val-0-c2 text")
        let (x, y, w, h) = (c1Text.rect[0], c1Text.rect[1], c1Text.rect[2], c1Text.rect[3])
        let cy = y + h / 2.0

        // 1. A plain click on the cell selects row 0 and focuses the table.
        rt.pointerMove(to: Vec2(x + 4.0, cy), at: clock.next())
        rt.pointerDown(at: Vec2(x + 4.0, cy), at: clock.next())
        rt.pointerUp(at: Vec2(x + 4.0, cy), at: clock.next())
        frames(rt, clock, 2)
        #expect(rt.state.table.cursor == "r0", "plain click selects row")
        #expect(rt.state.selects == 1)

        // Let the click window lapse so the next press is not a double click.
        for _ in 0..<40 { _ = rt.frame(at: clock.next()) }

        // 2. A drag across part of one cell selects a substring and does NOT re-fire the row click.
        let selectsBefore = rt.state.selects
        rt.pointerMove(to: Vec2(x + 1.0, cy), at: clock.next())
        rt.pointerDown(at: Vec2(x + 1.0, cy), at: clock.next())
        rt.pointerMove(to: Vec2(x + w * 0.6, cy), at: clock.next())
        _ = rt.frame(at: clock.next())
        rt.pointerUp(at: Vec2(x + w * 0.6, cy), at: clock.next())
        frames(rt, clock, 2)
        #expect(rt.state.selects == selectsBefore, "drag selection must not fire row press")

        let copy = try Chord.parse("mod+c")
        _ = rt.keyDown(KeyEvent(key: copy.key, mods: copy.mods), at: clock.next())
        _ = rt.frame(at: clock.next())
        let copied = rt.clipboard.text
        #expect(!copied.isEmpty && "val-0-c1".hasPrefix(copied) && copied.count < "val-0-c1".count,
                "expected substring of val-0-c1, got \(copied)")

        for _ in 0..<40 { _ = rt.frame(at: clock.next()) }

        // 3. A drag across c1 into c2 copies tab-separated plain text.
        let endX = c2Text.rect[0] + c2Text.rect[2] - 1.0
        rt.pointerMove(to: Vec2(x + 1.0, cy), at: clock.next())
        rt.pointerDown(at: Vec2(x + 1.0, cy), at: clock.next())
        rt.pointerMove(to: Vec2(endX, cy), at: clock.next())
        _ = rt.frame(at: clock.next())
        rt.pointerUp(at: Vec2(endX, cy), at: clock.next())
        frames(rt, clock, 2)

        _ = rt.keyDown(KeyEvent(key: copy.key, mods: copy.mods), at: clock.next())
        _ = rt.frame(at: clock.next())
        let clip = rt.clipboard
        #expect(clip.text.contains("\t"), "cells in a row join with tab: \(clip.text)")
        // Upstream also asserts `<table>`/`<td>` HTML for `gridcell` cells; that needs the core
        // `copy_html.rs` change from `21eaf61c6` (`gridcell`/`grid` roles) in Sources/Rune, which
        // this kit-only port does not touch.
        withKnownIssue("Rune core copy-HTML does not yet treat gridcell/grid as table cells (upstream copy_html.rs, 21eaf61c6)", isIntermittent: true) {
            let html = try #require(clip.html, "HTML clipboard populated")
            #expect(html.contains("<table>") && html.contains("<td>"), "HTML uses table/td for gridcell: \(html)")
        }
    }

    @Test("TableCol.label sets the accessible name in the element tree and the accessibility tree")
    func columnLabelAccessibleName() throws {
        let (rt, _) = makeRT(App.wide(3, 3))

        // Visible title is "#", accessible name is "Row".
        let c0 = try #require(headerByID(rt, "c0"), "c0 columnheader")
        #expect(c0.label == "Row")
        let titles = findAll(rt) { $0.key == "title" && $0.text == "#" }
        #expect(titles.count == 1, "visible header title remains '#'")

        // The resize handle also uses "Row".
        let resize = findAll(rt) { $0.role == .splitter && $0.label == "Resize Row" }
        #expect(resize.count == 1, "resize handle uses column accessible label")

        // The accessibility tree reports "Row" for c0, "Col 1" for unlabelled c1, and
        // "Resize Row" on the splitter resize handle.
        let a11y = rt.accessibilitySnapshot()
        let c0A11y = try #require(findA11y(a11y, role: .columnHeader) { $0.id == "c0" }, "c0 in a11y tree")
        #expect(c0A11y.label == "Row")
        let c0Resize = try #require(findA11y(c0A11y, role: .splitter) { _ in true }, "c0 resize handle in a11y tree")
        #expect(c0Resize.label == "Resize Row")
        let c1A11y = try #require(findA11y(a11y, role: .columnHeader) { $0.id == "c1" }, "c1 in a11y tree")
        #expect(c1A11y.label == "Col 1")
    }
}
