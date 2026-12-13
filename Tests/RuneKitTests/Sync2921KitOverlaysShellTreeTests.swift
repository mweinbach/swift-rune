import Foundation
import Testing
@testable import Rune
@testable import RuneKit
import RuneMotion

@Suite("Sync 2921 Wave 3B: Shell, SidebarSplit, SplitPage, TabStrip, Tree & FileTree Parity", .serialized)
struct Sync2921KitOverlaysShellTreeTests {

    // MARK: - Helpers

    private func findEl<S>(_ root: El<S>, key: String) -> El<S>? {
        if root.keyId == key { return root }
        for child in root.children {
            if let hit = findEl(child, key: key) { return hit }
        }
        return nil
    }

    private func findActiveInfo<S>(_ rt: Runtime<S>, key: String) -> ElementInfo? {
        rt.elements().first { $0.key == key && !$0.exiting }
    }

    private func centerOf(_ rect: [Float]) -> Vec2 {
        Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
    }

    private func settle<S>(_ rt: Runtime<S>, from startTime: Double, steps: Int = 90, dt: Double = 1.0 / 60.0) -> Double {
        var t = startTime
        for _ in 0..<steps {
            t += dt
            rt.frame(at: t)
        }
        return t
    }

    private func findA11yNode(_ node: [String: Any], key: String) -> [String: Any]? {
        if (node["key"] as? String) == key { return node }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                if let hit = findA11yNode(child, key: key) { return hit }
            }
        }
        return nil
    }

    private func collectA11yNodes(_ node: [String: Any], matching: ([String: Any]) -> Bool) -> [[String: Any]] {
        var out: [[String: Any]] = []
        if matching(node) { out.append(node) }
        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                out.append(contentsOf: collectA11yNodes(child, matching: matching))
            }
        }
        return out
    }

    private func a11yRoot<S>(_ rt: Runtime<S>) throws -> [String: Any] {
        let json = rt.accessibilityJSON(pretty: false)
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8))
        return try #require(obj as? [String: Any])
    }

    // MARK: - 1. SplitView.flatMain, Page.flatMain & RTL Hairlines (#1898)

    @Test("SplitView default rounded card vs flatMain edge-only hairlines, explicit frameInset, and RTL mirroring (#1898)")
    func splitViewFlatMainAndRtlHairlines() throws {
        struct S {
            var sidebar = PaneState(width: 240).range(180, 420)
            var inspector = PaneState(width: 220).range(180, 400)
            var withToolbar = true
            var inPanel = false
            var flat = false
            var frameInset: Float? = nil
            var insetFirst = false
            var rtl = false
            var overflowProbe = false
        }

        let kit = Kit.neutral(dark: true)

        func buildSplit(_ s: S) -> El<S> {
            var main: El<S> = col().key("body").wFull().hFull()
            if s.overflowProbe {
                main = main.child(el().key("probe").absolute(x: -10, y: -10).size(20, 20))
            }
            var split = SplitView<S>(key: "sv") { _ in main }
                .sidebar(
                    current: s.sidebar,
                    update: { st, mutate in mutate(&st.sidebar) },
                    build: { _ in col().key("side-body") }
                )
                .inspector(
                    current: s.inspector,
                    update: { st, mutate in mutate(&st.inspector) },
                    build: { _ in col().key("insp-body") }
                )
                .reducedMotion(true)
            if s.withToolbar {
                split = split.toolbar(Toolbar<S>(key: "tb").title("Workspace"))
            }
            if s.inPanel {
                split = split.toolbarInPanel()
            }
            if s.insetFirst {
                if let inset = s.frameInset { split = split.frameInset(inset) }
                split = split.flatMain(s.flat)
            } else {
                split = split.flatMain(s.flat)
                if let inset = s.frameInset { split = split.frameInset(inset) }
            }
            let root = split.build(s, kit: kit)
            return s.rtl ? root.dir(.rtl) : root
        }

        // Default rounded card: 8pt inset, radius.lg, 4-sided border, clips overflow probe.
        var defaultState = S(overflowProbe: true)
        defaultState.sidebar = PaneState(width: 240).range(180, 420).collapsed()
        defaultState.inspector = PaneState(width: 220).range(180, 400).collapsed()
        let defaultEl = buildSplit(defaultState)
        let defaultPanel = try #require(findEl(defaultEl, key: "sv-panel"))
        #expect(defaultPanel.corners == .all(kit.radius.lg))
        #expect(defaultPanel.borderWidth == 1.0)
        #expect(defaultPanel.borderSides == nil)
        let defaultWrap = try #require(findEl(defaultEl, key: "sv-panel-wrap"))
        #expect(defaultWrap.layout.padding.left == 8.0)
        #expect(defaultWrap.layout.padding.right == 8.0)
        #expect(defaultWrap.layout.padding.bottom == 8.0)

        let defaultRt = Runtime(state: defaultState, viewport: Vec2(1000, 600), systemDark: true) { s, _ in buildSplit(s) }
        defaultRt.setSystemReducedMotion(true)
        defaultRt.frame(at: 0.0)
        let defPane = try #require(findActiveInfo(defaultRt, key: "sv-panel"))
        #expect(defPane.rect == [8, 48, 984, 544])

        // flatMain(true): radius 0, frameInset defaults to 0, edge-only borders react to open panes + toolbar.
        let rt = Runtime(state: S(flat: true, overflowProbe: true), viewport: Vec2(1000, 600), systemDark: true) { s, _ in
            buildSplit(s)
        }
        rt.setSystemReducedMotion(true)
        rt.frame(at: 0.0)
        let flatPane = try #require(findActiveInfo(rt, key: "sv-panel"))
        #expect(flatPane.rect == [240, 48, 540, 552])
        let flatPanelBoth = try #require(findEl(buildSplit(rt.state), key: "sv-panel"))
        #expect(flatPanelBoth.corners == .all(0.0))
        #expect(flatPanelBoth.borderSides == Sides(top: 1, right: 1, bottom: 0, left: 1))
        let probe = try #require(findActiveInfo(rt, key: "probe"))
        #expect(probe.visible[0] < flatPane.rect[0] - 5.0)

        // Collapse sidebar -> drops left hairline.
        rt.update(at: 0.02) { s, _ in s.sidebar.setOpen(false) }
        rt.frame(at: 0.02)
        #expect(try #require(findActiveInfo(rt, key: "sv-panel")).rect == [0, 48, 780, 552])
        #expect(try #require(findEl(buildSplit(rt.state), key: "sv-panel")).borderSides == Sides(top: 1, right: 1, bottom: 0, left: 0))

        // Collapse inspector too -> top hairline only.
        rt.update(at: 0.04) { s, _ in s.inspector.setOpen(false) }
        rt.frame(at: 0.04)
        #expect(try #require(findActiveInfo(rt, key: "sv-panel")).rect == [0, 48, 1000, 552])
        #expect(try #require(findEl(buildSplit(rt.state), key: "sv-panel")).borderSides == Sides(top: 1, right: 0, bottom: 0, left: 0))

        // Remove toolbar too -> zero borders.
        rt.update(at: 0.06) { s, _ in s.withToolbar = false }
        rt.frame(at: 0.06)
        let noBorderPanel = try #require(findEl(buildSplit(rt.state), key: "sv-panel"))
        #expect(noBorderPanel.borderWidth == 0.0)
        #expect(noBorderPanel.borderSides == nil)

        // toolbarInPanel with both panes open -> flush top/bottom, left + right hairlines only.
        rt.update(at: 0.08) { s, _ in
            s.withToolbar = true
            s.inPanel = true
            s.sidebar.setOpen(true)
            s.inspector.setOpen(true)
        }
        rt.frame(at: 0.08)
        #expect(try #require(findActiveInfo(rt, key: "sv-panel")).rect == [240, 0, 540, 600])
        #expect(try #require(findEl(buildSplit(rt.state), key: "sv-panel")).borderSides == Sides(top: 0, right: 1, bottom: 0, left: 1))

        // Explicit frameInset wins over flatMain in either builder order.
        for insetFirst in [false, true] {
            var s = S(flat: true, frameInset: 6.0, insetFirst: insetFirst)
            s.sidebar = PaneState(width: 240).range(180, 420).collapsed()
            s.inspector = PaneState(width: 220).range(180, 400).collapsed()
            let insetRt = Runtime(state: s, viewport: Vec2(1000, 600), systemDark: true) { st, _ in buildSplit(st) }
            insetRt.setSystemReducedMotion(true)
            insetRt.frame(at: 0.0)
            let p = try #require(findActiveInfo(insetRt, key: "sv-panel"))
            #expect(p.rect == [6, 48, 988, 546])
            #expect(try #require(findEl(buildSplit(s), key: "sv-panel")).corners == .all(0.0))
        }

        // RTL places sidebar on the right and mirrors sidebar hairline onto main-pane's right edge.
        var rtlState = S(inPanel: true, flat: true, rtl: true)
        rtlState.inspector = PaneState(width: 220).range(180, 400).collapsed()
        let rtlRt = Runtime(state: rtlState, viewport: Vec2(1000, 600), systemDark: true) { st, _ in buildSplit(st) }
        rtlRt.setSystemReducedMotion(true)
        rtlRt.frame(at: 0.0)
        let rtlSidebar = try #require(findActiveInfo(rtlRt, key: "sv-sidebar-pane"))
        let rtlMain = try #require(findActiveInfo(rtlRt, key: "sv-panel"))
        #expect(rtlSidebar.rect[0] > rtlMain.rect[0])
        let rtlPanelEl = try #require(findEl(buildSplit(rtlState), key: "sv-panel"))
        #expect(rtlPanelEl.borderSides == Sides(top: 0, right: 0, bottom: 0, left: 1))
    }

    @Test("Page.flatMain forwards flat styling, toolbarInPanel, and explicit frameInset (#1898)")
    func pageFlatMainParity() throws {
        struct P {
            var flat = true
            var inPanel = false
            var frameInset: Float? = nil
        }
        let kit = Kit.neutral(dark: true)

        func buildPage(_ s: P) -> El<P> {
            var page = Page<P>(key: "pg", content: col().key("body").wFull().hFull())
                .title("Settings")
                .flatMain(s.flat)
            if let inset = s.frameInset { page = page.frameInset(inset) }
            if s.inPanel { page = page.toolbarInPanel() }
            return page.build(kit)
        }

        let rt = Runtime(state: P(), viewport: Vec2(960, 600), systemDark: true) { s, _ in buildPage(s) }
        rt.setSystemReducedMotion(true)
        rt.frame(at: 0.0)
        #expect(try #require(findActiveInfo(rt, key: "pg-main-pane")).rect == [0, 48, 960, 552])
        let flatPanel = try #require(findEl(buildPage(rt.state), key: "pg-main-pane"))
        #expect(flatPanel.corners == .all(0.0))
        #expect(flatPanel.borderSides == Sides(top: 1, right: 0, bottom: 0, left: 0))

        rt.update(at: 0.02) { s, _ in s.inPanel = true }
        rt.frame(at: 0.02)
        #expect(try #require(findActiveInfo(rt, key: "pg-main-pane")).rect == [0, 0, 960, 600])
        #expect(try #require(findEl(buildPage(rt.state), key: "pg-main-pane")).borderWidth == 0.0)

        rt.update(at: 0.04) { s, _ in
            s.inPanel = false
            s.frameInset = 4.0
        }
        rt.frame(at: 0.04)
        #expect(try #require(findActiveInfo(rt, key: "pg-main-pane")).rect == [4, 48, 952, 548])

        rt.update(at: 0.06) { s, _ in
            s.flat = false
            s.frameInset = nil
        }
        rt.frame(at: 0.06)
        #expect(try #require(findActiveInfo(rt, key: "pg-main-pane")).rect == [8, 48, 944, 544])
        #expect(try #require(findEl(buildPage(rt.state), key: "pg-main-pane")).corners == .all(kit.radius.lg))
    }

    // MARK: - 2. SidebarToggle.labels & Localized Status Words (#1898, #2722)

    @Test("SidebarToggle.labels localize accessible name & help tooltip with blank fallbacks and localized RowStatus (#1898, #2722)")
    func sidebarToggleLabelsAndLocalizedRowStatus() throws {
        struct S {
            var sidebar = PaneState(width: 240).range(180, 420)
            var toggle = SidebarToggle<S>(key: "sv-sidebar-toggle")
        }
        let kit = Kit.neutral(dark: true)
        let sc = SidebarToggle<S>.defaultShortcut
        #if os(macOS)
        #expect(sc == "⇧⌘B")
        #else
        #expect(sc == "Ctrl+Shift+B")
        #endif

        func makeRt(_ toggle: SidebarToggle<S>) -> Runtime<S> {
            let rt = Runtime(state: S(toggle: toggle), viewport: Vec2(900, 500), systemDark: true) { s, _ in
                SplitView<S>(key: "sv") { _ in col().key("body").wFull().hFull() }
                    .sidebar(\.sidebar, current: s.sidebar) { _ in col().key("side") }
                    .sidebarToggle(s.toggle)
                    .toolbar(Toolbar<S>(key: "tb").title("Project"))
                    .flatMain(true)
                    .reducedMotion(true)
                    .build(s, kit: kit)
            }
            rt.setSystemReducedMotion(true)
            rt.frame(at: 0.0)
            return rt
        }

        // Default English labels.
        let defRt = makeRt(SidebarToggle<S>())
        let openToggle = try #require(findActiveInfo(defRt, key: "sv-sidebar-toggle"))
        #expect(openToggle.label == "Hide sidebar")
        #expect(openToggle.help == "Hide sidebar \(sc)")
        #expect(openToggle.expanded == true)
        defRt.update(at: 0.02) { s, _ in s.sidebar.setOpen(false) }
        defRt.frame(at: 0.02)
        let closedToggle = try #require(findActiveInfo(defRt, key: "sv-sidebar-toggle"))
        #expect(closedToggle.label == "Show sidebar")
        #expect(closedToggle.help == "Show sidebar \(sc)")
        #expect(closedToggle.expanded == false)

        // Localized CJK labels + a11y JSON + click toggle.
        let cjkRt = makeRt(SidebarToggle<S>().labels("显示侧边栏", "隐藏侧边栏"))
        let cjkOpen = try #require(findActiveInfo(cjkRt, key: "sv-sidebar-toggle"))
        #expect(cjkOpen.label == "隐藏侧边栏")
        #expect(cjkOpen.help == "隐藏侧边栏 \(sc)")
        let cjkA11yOpen = try #require(findA11yNode(try a11yRoot(cjkRt), key: "sv-sidebar-toggle"))
        #expect(cjkA11yOpen["name"] as? String == "隐藏侧边栏")

        let cjkCenter = centerOf(cjkOpen.rect)
        cjkRt.pointerMove(to: cjkCenter, at: 0.02)
        cjkRt.frame(at: 0.04)
        cjkRt.frame(at: 0.8)
        #expect(cjkRt.helpTooltip()?.text == "隐藏侧边栏 \(sc)")
        cjkRt.pointerDown(at: cjkCenter, at: 0.82)
        cjkRt.pointerUp(at: cjkCenter, at: 0.84)
        cjkRt.frame(at: 0.86)
        #expect(!cjkRt.state.sidebar.isOpen)
        let cjkClosed = try #require(findActiveInfo(cjkRt, key: "sv-sidebar-toggle"))
        #expect(cjkClosed.label == "显示侧边栏")
        #expect(cjkClosed.help == "显示侧边栏 \(sc)")

        // RTL Arabic with empty shortcut omits shortcut separator.
        let rtlRt = makeRt(SidebarToggle<S>().labels("إظهار الشريط الجانبي", "إخفاء الشريط الجانبي").shortcut(""))
        #expect(try #require(findActiveInfo(rtlRt, key: "sv-sidebar-toggle")).label == "إخفاء الشريط الجانبي")
        #expect(try #require(findActiveInfo(rtlRt, key: "sv-sidebar-toggle")).help == "إخفاء الشريط الجانبي")
        rtlRt.update(at: 0.02) { s, _ in s.sidebar.setOpen(false) }
        rtlRt.frame(at: 0.02)
        #expect(try #require(findActiveInfo(rtlRt, key: "sv-sidebar-toggle")).label == "إظهار الشريط الجانبي")
        #expect(try #require(findActiveInfo(rtlRt, key: "sv-sidebar-toggle")).help == "إظهار الشريط الجانبي")

        // Blank/whitespace fallback per state.
        let partialRt = makeRt(SidebarToggle<S>().labels("", "隐藏侧边栏").shortcut(""))
        #expect(try #require(findActiveInfo(partialRt, key: "sv-sidebar-toggle")).label == "隐藏侧边栏")
        partialRt.update(at: 0.02) { s, _ in s.sidebar.setOpen(false) }
        partialRt.frame(at: 0.02)
        #expect(try #require(findActiveInfo(partialRt, key: "sv-sidebar-toggle")).label == "Show sidebar")

        let blankRt = makeRt(SidebarToggle<S>().labels("   ", "   ").shortcut(""))
        #expect(try #require(findActiveInfo(blankRt, key: "sv-sidebar-toggle")).label == "Hide sidebar")
        blankRt.update(at: 0.02) { s, _ in s.sidebar.setOpen(false) }
        blankRt.frame(at: 0.02)
        #expect(try #require(findActiveInfo(blankRt, key: "sv-sidebar-toggle")).label == "Show sidebar")

        // Localized RowStatus & SidebarRow close button via RuneLabels.shared (#2722).
        RuneLabels.shared.setLabels { label in
            switch label {
            case .working: return "Arbeitet"
            case .needsAttention: return "Achtung"
            case .unread: return "Ungelesen"
            case .close: return "Schliessen"
            default: return nil
            }
        }
        defer { RuneLabels.shared.setLabels(nil) }

        let busyRow = SidebarRow<S>(key: "rb", title: "Build").status(.busy).onClose { _, _ in }.build(kit)
        let attnRow = SidebarRow<S>(key: "ra", title: "Alerts").status(.attention).build(kit)
        let unreadRow = SidebarRow<S>(key: "ru", title: "Inbox").status(.unread).build(kit)
        #expect(busyRow.a11yDescription == "Arbeitet")
        #expect(attnRow.a11yDescription == "Achtung")
        #expect(unreadRow.a11yDescription == "Ungelesen")
        #expect(try #require(findEl(busyRow, key: "rb-close")).a11yLabel == "Schliessen")
    }

    // MARK: - 3. Reorder HalfRow, cancelOutsideX, Edge Cases & SidebarRow.reorderTx (#1901, #2371)

    @Test("Reorder supports HalfRow landing, cancelOutsideX, offset/pitch/shift, and safe degenerate inputs (#1901)")
    func reorderHalfRowAndEdgeCases() {
        var nearest = Reorder<Int>().gap(2.0)
        nearest.press(id: 0, index: 0, at: Vec2(10, 100))
        nearest.follow(id: 0, index: 0, count: 3, dx: 0, dy: 39, rowHeight: 24)
        #expect(nearest.target() == 2)
        #expect(nearest.offset() == 39)
        #expect(nearest.pitch() == 26)
        #expect(nearest.shift(0) == 39)
        #expect(nearest.shift(1) == -26)
        #expect(nearest.shift(2) == -26)
        let nearDrop = nearest.end(cancelled: false)
        #expect(nearDrop?.from == 0 && nearDrop?.to == 2)

        var half = Reorder<Int>().gap(2.0).landing(.halfRow).cancelOutsideX(80.0)
        half.press(id: 0, index: 0, at: Vec2(10, 100))
        half.follow(id: 0, index: 0, count: 3, dx: 0, dy: 39, rowHeight: 24)
        #expect(half.dragging() == 0)
        #expect(half.target() == 1)
        #expect((half.shift(0), half.shift(1), half.shift(2)) == (39, -26, 0))

        // Dragging outside X clears target & neighbor shifts while preserving drag offset & pitch.
        half.follow(id: 0, index: 0, count: 3, dx: 100, dy: 39, rowHeight: 24)
        #expect(half.dragging() == 0)
        #expect(half.target() == nil)
        #expect(half.offset() == 39)
        #expect(half.pitch() == 26)
        #expect((half.shift(0), half.shift(1), half.shift(2)) == (39, 0, 0))
        #expect(half.end(cancelled: false) == nil)

        // Edge cases: count == 0, rowHeight == 0, non-finite dy, huge dy, negative cancelOutsideX.
        var edge = Reorder<Int>().gap(0.0).landing(.halfRow).cancelOutsideX(-5.0)
        edge.press(id: 0, index: 0, at: Vec2(0, 0))
        edge.follow(id: 0, index: 0, count: 0, dx: 0, dy: 50, rowHeight: 0)
        #expect(edge.target() == nil)
        #expect(edge.pitch() == 1.0)
        edge.follow(id: 0, index: 0, count: 3, dx: 0, dy: Float.nan, rowHeight: 24)
        #expect(edge.target() == nil)
        edge.follow(id: 0, index: 0, count: 3, dx: 0, dy: 1e30, rowHeight: 24)
        #expect(edge.target() == 2)
        edge.follow(id: 0, index: 0, count: 3, dx: 1.0, dy: 26, rowHeight: 24)
        #expect(edge.target() == nil)
        #expect(edge.end(cancelled: false) == nil)
    }

    @Test("SidebarRow.reorderTx and closure renaming work across runtime drags, cancelOutsideX, inert, and reduced motion (#1901, #2371)")
    func sidebarRowReorderTxAndClosureRenamingRuntime() throws {
        struct S {
            var reorder = Reorder<Int>().gap(2.0).landing(.halfRow).cancelOutsideX(80.0)
            var ids = [0, 1, 2]
            var dropped: [(Int, Int)] = []
            var txDrops = 0
            var inert = false
            var edit = TextEdit("Row 0")
            var renaming = false
        }

        let kit = Kit.neutral(dark: true)

        func makeRt(_ initial: S) -> Runtime<S> {
            let rt = Runtime(state: initial, viewport: Vec2(400, 200), systemDark: true) { s, _ in
                let count = s.ids.count
                let list: El<S> = col().size(240, 200).gap(2.0).children(
                    s.ids.enumerated().map { i, id in
                        var row = SidebarRow<S>(key: "r\(id)", title: "Row \(id)")
                            .height(24.0)
                            .reorderTx(
                                state: s.reorder,
                                id: id,
                                index: i,
                                count: count,
                                update: { st, mutate in mutate(&st.reorder) },
                                onDrop: { st, from, to, tx in
                                    let moved = st.ids.remove(at: from)
                                    st.ids.insert(moved, at: to)
                                    st.dropped.append((from, to))
                                    st.txDrops += 1
                                    tx.instant()
                                    tx.announce("Moved to position \(to + 1)", .polite)
                                }
                            )
                        if s.renaming && i == 0 {
                            row = row.renaming(
                                get: { $0.edit },
                                set: { $0.edit = $1 },
                                onCommit: { st, _, _ in st.renaming = false }
                            )
                        }
                        return row.build(kit)
                    }
                )
                return s.inert ? list.inert(true) : list
            }
            rt.frame(at: 0.0)
            rt.frame(at: 1.0 / 60.0)
            return rt
        }

        // 1. HalfRow + cancelOutsideX(80): move down 39pt -> target 1; move sideways 100pt -> cancels on release.
        let rt = makeRt(S())
        let r0 = try #require(findActiveInfo(rt, key: "r0"))
        let c0 = centerOf(r0.rect)
        rt.pointerMove(to: c0, at: 0.03)
        rt.pointerDown(at: c0, at: 0.04)
        rt.pointerMove(to: Vec2(c0.x, c0.y + 39), at: 0.06)
        rt.frame(at: 0.07)
        #expect(rt.state.reorder.dragging() == 0)
        #expect(rt.state.reorder.target() == 1)
        #expect((rt.state.reorder.shift(0), rt.state.reorder.shift(1), rt.state.reorder.shift(2)) == (39, -26, 0))

        rt.pointerMove(to: Vec2(c0.x + 100, c0.y + 39), at: 0.08)
        rt.frame(at: 0.09)
        #expect(rt.state.reorder.target() == nil)
        #expect((rt.state.reorder.shift(0), rt.state.reorder.shift(1), rt.state.reorder.shift(2)) == (39, 0, 0))
        rt.pointerUp(at: Vec2(c0.x + 100, c0.y + 39), at: 0.10)
        rt.frame(at: 0.12)
        #expect(rt.state.dropped.isEmpty)
        #expect(rt.state.ids == [0, 1, 2])
        #expect(rt.state.reorder.dragging() == nil)

        // 2. Dragging outside then returning inside before release commits (0, 1) via reorderTx.
        let t = settle(rt, from: 0.14, steps: 40)
        let c0b = centerOf(try #require(findActiveInfo(rt, key: "r0")).rect)
        rt.pointerMove(to: c0b, at: t + 0.01)
        rt.pointerDown(at: c0b, at: t + 0.02)
        rt.pointerMove(to: Vec2(c0b.x + 100, c0b.y + 39), at: t + 0.04)
        rt.frame(at: t + 0.05)
        #expect(rt.state.reorder.target() == nil)
        rt.pointerMove(to: Vec2(c0b.x + 20, c0b.y + 39), at: t + 0.06)
        rt.frame(at: t + 0.07)
        #expect(rt.state.reorder.target() == 1)
        rt.pointerUp(at: Vec2(c0b.x + 20, c0b.y + 39), at: t + 0.08)
        rt.frame(at: t + 0.10)
        #expect(rt.state.dropped.count == 1 && rt.state.dropped[0] == (0, 1))
        #expect(rt.state.txDrops == 1)
        #expect(rt.state.ids == [1, 0, 2])

        // 3. Inert ignores drags; Escape and window blur mid-drag cancel without dropping; reduced motion commits.
        let inertRt = makeRt(S(inert: true))
        let ic0 = centerOf(try #require(findActiveInfo(inertRt, key: "r0")).rect)
        inertRt.pointerDown(at: ic0, at: 0.04)
        inertRt.pointerMove(to: Vec2(ic0.x, ic0.y + 39), at: 0.06)
        inertRt.frame(at: 0.07)
        #expect(inertRt.state.reorder.dragging() == nil)
        inertRt.pointerUp(at: Vec2(ic0.x, ic0.y + 39), at: 0.08)
        inertRt.frame(at: 0.10)
        #expect(inertRt.state.dropped.isEmpty)

        inertRt.update(at: 0.12) { s, _ in s.inert = false }
        inertRt.frame(at: 0.12)
        let ic1 = centerOf(try #require(findActiveInfo(inertRt, key: "r0")).rect)
        inertRt.pointerDown(at: ic1, at: 0.14)
        inertRt.pointerMove(to: Vec2(ic1.x, ic1.y + 39), at: 0.16)
        inertRt.frame(at: 0.18)
        #expect(inertRt.state.reorder.dragging() == 0)
        _ = inertRt.keyDown(KeyEvent(key: .escape, mods: .none), at: 0.20)
        inertRt.frame(at: 0.20)
        #expect(inertRt.state.reorder.dragging() == nil)
        inertRt.pointerUp(at: Vec2(ic1.x, ic1.y + 39), at: 0.22)
        inertRt.frame(at: 0.24)
        #expect(inertRt.state.dropped.isEmpty)

        // Reduced motion still commits cleanly via reorderTx.
        let rmRt = makeRt(S())
        rmRt.setSystemReducedMotion(true)
        let rmc = centerOf(try #require(findActiveInfo(rmRt, key: "r0")).rect)
        rmRt.pointerDown(at: rmc, at: 0.04)
        rmRt.pointerMove(to: Vec2(rmc.x, rmc.y + 39), at: 0.06)
        rmRt.frame(at: 0.07)
        rmRt.pointerUp(at: Vec2(rmc.x, rmc.y + 39), at: 0.08)
        rmRt.frame(at: 0.10)
        #expect(rmRt.state.dropped.count == 1 && rmRt.state.dropped[0] == (0, 1))
        #expect(rmRt.state.ids == [1, 0, 2])

        // 4. Closure renaming mounts inline input and edits state via get/set.
        let renameRt = makeRt(S(renaming: true))
        let inputEl = try #require(findActiveInfo(renameRt, key: "r0-rename"))
        #expect(inputEl.role == .textInput)
    }

    // MARK: - 4. SidebarPeek Reduced Motion, 3-Zone Peek Hover & Zero-Commit Resize (#2046, #2357, #2369)

    @Test("SidebarPeek with Spring.none adds no fade under reduced motion while explicit override still fades (#2046)")
    func sidebarPeekReducedMotionSpringNone() throws {
        #expect(SidebarPeek().reducedFade(for: .none) == 0.0)
        #expect(SidebarPeek().reducedFade(for: MotionTokens.SETTLE) == SidebarPeek.defaultReducedFade)
        #expect(SidebarPeek().reducedMotionFade(0.0).reducedFade(for: MotionTokens.SETTLE) == 0.0)
        #expect(SidebarPeek().spring(.none).reducedMotionFade(0.15).reducedFade(for: .none) == 0.15)

        struct PeekDoc {
            var sidebar = PaneState(width: 240).range(180, 420).collapsed()
            var peek: SidebarPeek
            var reduced: Bool
        }
        let kit = Kit.neutral(dark: true)

        func runCycle(peek: SidebarPeek, reduced: Bool) throws -> (openFrames: Int, closeFrames: Int, alpha: Float) {
            let rt = Runtime(
                state: PeekDoc(peek: peek, reduced: reduced),
                viewport: Vec2(900, 600),
                systemDark: true
            ) { s, _ in
                SplitView<PeekDoc>(key: "sv") { _ in col().key("body").wFull().hFull() }
                    .sidebar(\.sidebar, current: s.sidebar) { _ in col().key("side-body").wFull().hFull() }
                    .sidebarPeek(s.peek)
                    .reducedMotion(s.reduced)
                    .build(s, kit: kit)
            }
            rt.setSystemReducedMotion(reduced)
            rt.frame(at: 0.0)
            var t = 0.0
            for _ in 0..<30 {
                t += 1.0 / 60.0
                rt.frame(at: t)
                if !rt.isAnimating { break }
            }
            rt.update(at: t) { s, _ in s.sidebar.peek() }
            var openFrames = 0
            var firstAlpha: Float = 0.0
            for i in 0..<60 {
                t += 1.0 / 60.0
                rt.frame(at: t)
                if i == 0 {
                    firstAlpha = try #require(findActiveInfo(rt, key: "sv-sidebar-peek")).opacity
                }
                if !rt.isAnimating { break }
                openFrames += 1
            }
            rt.update(at: t) { s, _ in s.sidebar.endPeek() }
            var closeFrames = 0
            for _ in 0..<60 {
                t += 1.0 / 60.0
                rt.frame(at: t)
                if !rt.isAnimating { break }
                closeFrames += 1
            }
            return (openFrames, closeFrames, firstAlpha)
        }

        let instantPeek = SidebarPeek().spring(.none)
        let normal = try runCycle(peek: instantPeek, reduced: false)
        let reducedNone = try runCycle(peek: instantPeek, reduced: true)
        #expect(normal.openFrames == 0 && normal.closeFrames == 0)
        #expect(reducedNone.openFrames == 0 && reducedNone.closeFrames == 0)
        #expect(reducedNone.alpha == 1.0)

        let zeroFade = try runCycle(peek: SidebarPeek().reducedMotionFade(0.0), reduced: true)
        #expect(zeroFade.openFrames == 0 && zeroFade.closeFrames == 0)
        #expect(zeroFade.alpha == 1.0)

        let explicitOverride = try runCycle(peek: SidebarPeek().spring(.none).reducedMotionFade(0.15), reduced: true)
        #expect(explicitOverride.openFrames > 0)
        #expect(explicitOverride.alpha < 1.0)
    }

    @Test("SplitView peeking pointer moves commit zero times and no-change resize drags commit zero times (#2357, #2369)")
    func splitViewZeroCommitPeekAndResizeHotPaths() throws {
        struct S {
            var sidebar: PaneState
        }
        let kit = Kit.neutral(dark: true)

        func makeRt(sidebar: PaneState) -> Runtime<S> {
            let rt = Runtime(state: S(sidebar: sidebar), viewport: Vec2(1000, 600), systemDark: true) { s, _ in
                SplitView<S>(key: "sv") { _ in col().key("body").wFull().hFull() }
                    .sidebar(\.sidebar, current: s.sidebar) { _ in
                        col().key("side-list").wFull().hFull().children((0..<4).map { i in
                            SidebarRow<S>(key: "row\(i)", title: "Row \(i)").build(kit)
                        })
                    }
                    .sidebarToggle(SidebarToggle<S>().inHeader(true))
                    .sidebarPeek(SidebarPeek())
                    .toolbar(Toolbar<S>(key: "tb").title("App"))
                    .reducedMotion(true)
                    .build(s, kit: kit)
            }
            rt.setSystemReducedMotion(true)
            rt.frame(at: 0.0)
            return rt
        }

        // 1. Peeking: resting on row keeps it open; pointer sweeps inside peek commit 0 times;
        // gaining focus while peeking commits 0 times; losing focus ends peek.
        let peekRt = makeRt(sidebar: PaneState(width: 240).range(180, 420).collapsed())
        peekRt.checkLiveOnly(false)
        var t = settle(peekRt, from: 0.0, steps: 10)
        peekRt.update(at: t) { s, _ in s.sidebar.peek() }
        t = settle(peekRt, from: t, steps: 10)
        #expect(peekRt.state.sidebar.isPeeking)
        #expect(!peekRt.state.sidebar.isResizing)

        let row2 = centerOf(try #require(findActiveInfo(peekRt, key: "row2")).rect)
        peekRt.pointerMove(to: row2, at: t + 0.01)
        peekRt.frame(at: t + 0.35)
        #expect(peekRt.state.sidebar.isPeeking)
        t += 0.36

        let commitsBeforeSweep = peekRt.viewCommitCount
        for i in 0..<10 {
            t += 1.0 / 60.0
            peekRt.pointerMove(to: Vec2(80 + Float(i) * 8, 120 + Float(i) * 16), at: t)
            peekRt.frame(at: t)
        }
        #expect(peekRt.state.sidebar.isPeeking)
        #expect(peekRt.viewCommitCount - commitsBeforeSweep == 0)

        let commitsBeforeFocus = peekRt.viewCommitCount
        t += 0.02
        peekRt.windowFocus(true, at: t)
        peekRt.frame(at: t + 0.01)
        #expect(peekRt.state.sidebar.isPeeking)
        #expect(peekRt.viewCommitCount - commitsBeforeFocus == 0)

        t += 0.04
        peekRt.windowFocus(false, at: t)
        peekRt.frame(at: t + 0.01)
        #expect(!peekRt.state.sidebar.isPeeking)

        // 2. No-change resize drag moves (clamped at min, vertical-only, sub-0.5pt) commit 0 times.
        let minW: Float = 180.0
        let maxW: Float = 420.0
        let resizeRt = makeRt(sidebar: PaneState(width: minW).range(minW, maxW))
        resizeRt.checkLiveOnly(false)
        var rtTime = settle(resizeRt, from: 0.0, steps: 10)
        let grip = centerOf(try #require(findActiveInfo(resizeRt, key: "sv-sidebar-grip")).rect)
        rtTime += 0.02
        resizeRt.pointerMove(to: grip, at: rtTime)
        resizeRt.frame(at: rtTime)
        rtTime += 0.02
        resizeRt.pointerDown(at: grip, at: rtTime)
        resizeRt.frame(at: rtTime)
        #expect(resizeRt.state.sidebar.isResizing)

        // Clamped past min (still above collapse threshold min * 0.5).
        let beforeMin = resizeRt.viewCommitCount
        for dx: Float in [-5, -12, -20, -35, -50] {
            rtTime += 1.0 / 60.0
            resizeRt.pointerMove(to: Vec2(grip.x + dx, grip.y), at: rtTime)
            resizeRt.frame(at: rtTime)
        }
        #expect(resizeRt.viewCommitCount - beforeMin == 0)

        // Vertical-only travel.
        let beforeVert = resizeRt.viewCommitCount
        for i in 1...5 {
            rtTime += 1.0 / 60.0
            resizeRt.pointerMove(to: Vec2(grip.x, grip.y + Float(i) * 12), at: rtTime)
            resizeRt.frame(at: rtTime)
        }
        #expect(resizeRt.viewCommitCount - beforeVert == 0)

        // Sub-0.5pt horizontal travel.
        let beforeSub = resizeRt.viewCommitCount
        for dx: Float in [0.1, 0.2, 0.3, 0.4, -0.2, -0.4] {
            rtTime += 1.0 / 60.0
            resizeRt.pointerMove(to: Vec2(grip.x + dx, grip.y), at: rtTime)
            resizeRt.frame(at: rtTime)
        }
        #expect(resizeRt.viewCommitCount - beforeSub == 0)

        // Crossing 0.5pt rounding boundary commits once and updates width.
        let beforeStep = resizeRt.viewCommitCount
        rtTime += 1.0 / 60.0
        resizeRt.pointerMove(to: Vec2(grip.x + 0.6, grip.y), at: rtTime)
        resizeRt.frame(at: rtTime)
        #expect(resizeRt.viewCommitCount - beforeStep == 1)
        #expect(resizeRt.state.sidebar.width == minW + 1.0)

        // Crossing collapse threshold commits once; further moves past collapse commit 0.
        let beforeCollapse = resizeRt.viewCommitCount
        rtTime += 1.0 / 60.0
        resizeRt.pointerMove(to: Vec2(grip.x - minW * 0.6, grip.y), at: rtTime)
        resizeRt.frame(at: rtTime)
        #expect(resizeRt.viewCommitCount - beforeCollapse == 1)
        #expect(!resizeRt.state.sidebar.isOpen)

        let beforePastCollapse = resizeRt.viewCommitCount
        for dx: Float in [-10, -20, -30] {
            rtTime += 1.0 / 60.0
            resizeRt.pointerMove(to: Vec2(grip.x - minW * 0.6 + dx, grip.y), at: rtTime)
            resizeRt.frame(at: rtTime)
        }
        #expect(resizeRt.viewCommitCount - beforePastCollapse == 0)

        // Reopening to max commits once; moving past max commits 0.
        let beforeMax = resizeRt.viewCommitCount
        rtTime += 1.0 / 60.0
        resizeRt.pointerMove(to: Vec2(grip.x + (maxW - minW), grip.y), at: rtTime)
        resizeRt.frame(at: rtTime)
        #expect(resizeRt.viewCommitCount - beforeMax == 1)
        #expect(resizeRt.state.sidebar.isOpen && resizeRt.state.sidebar.width == maxW)

        let beforePastMax = resizeRt.viewCommitCount
        for dx: Float in [10, 25, 40, 60] {
            rtTime += 1.0 / 60.0
            resizeRt.pointerMove(to: Vec2(grip.x + (maxW - minW) + dx, grip.y), at: rtTime)
            resizeRt.frame(at: rtTime)
        }
        #expect(resizeRt.viewCommitCount - beforePastMax == 0)

        // Release ends resizing.
        let beforeUp = resizeRt.viewCommitCount
        rtTime += 1.0 / 60.0
        resizeRt.pointerUp(at: Vec2(grip.x + (maxW - minW) + 60, grip.y), at: rtTime)
        resizeRt.frame(at: rtTime)
        #expect(resizeRt.viewCommitCount - beforeUp == 1)
        #expect(!resizeRt.state.sidebar.isResizing)
        #expect(resizeRt.state.sidebar.isOpen && resizeRt.state.sidebar.width == maxW)
    }

    // MARK: - 5. Focusable Split Grip & Assistive SetValue (#1786, #2752)

    @Test("SplitView gripTabStop, gripStep, gripLabels, keyboard resize, RTL flip, and assistive SetValue (#1786, #2752)")
    func splitGripKeyboardResizeAndAssistiveActions() throws {
        struct G {
            var sidebar = PaneState(width: 240).range(180, 420)
            var inspector = PaneState(width: 220).range(180, 400)
            var tabStop = false
            var step: (Float, Float)? = nil
            var labels: (String, String)? = nil
            var rtl = false
            var optsFirst = false
            var defaultClicks = 0
            var shortcutHits = 0
        }
        let kit = Kit.neutral(dark: true)

        func makeRt(_ initial: G) -> Runtime<G> {
            let rt = Runtime(state: initial, viewport: Vec2(1000, 600), systemDark: true) { s, _ in
                let main: El<G> = col().key("body").wFull().hFull().child(
                    el().key("default-btn")
                        .size(80, 28)
                        .role(.button)
                        .label("Apply")
                        .focusable(true)
                        .defaultButton(true)
                        .onClick { st, _ in st.defaultClicks += 1 }
                )
                func applyOpts(_ split: SplitView<G>) -> SplitView<G> {
                    var out = split.gripTabStop(s.tabStop)
                    if let (fine, coarse) = s.step { out = out.gripStep(fine, coarse) }
                    if let (sb, insp) = s.labels { out = out.gripLabels(sb, insp) }
                    return out
                }
                var split = SplitView<G>(key: "sv") { _ in main }.reducedMotion(true)
                if s.optsFirst { split = applyOpts(split) }
                split = split
                    .sidebar(\.sidebar, current: s.sidebar) { _ in col().key("side-body") }
                    .inspector(\.inspector, current: s.inspector) { _ in col().key("insp-body") }
                if !s.optsFirst { split = applyOpts(split) }
                let root = split.build(s, kit: kit).onKey { st, ev, _ in
                    if isSidebarToggle(ev.key, mods: ev.mods) {
                        st.shortcutHits += 1
                        return true
                    }
                    return false
                }
                return s.rtl ? root.dir(.rtl) : root
            }
            rt.setSystemReducedMotion(true)
            rt.frame(at: 0.0)
            return rt
        }

        var clock = 0.0
        func send(_ rt: Runtime<G>, _ key: Key, shift: Bool = false) {
            clock += 1.0 / 60.0
            _ = rt.keyDown(KeyEvent(key: key, mods: shift ? Mods(shift: true) : .none), at: clock)
            rt.frame(at: clock)
        }
        func focusedKey(_ rt: Runtime<G>) -> String? {
            rt.elements().first { $0.focused }?.key
        }

        // 1. Default gripTabStop(false): Tab skips grips, default labels remain intact.
        let defRt = makeRt(G())
        defRt.setTabVisitsControls(true)
        var visited: [String] = []
        for _ in 0..<8 {
            send(defRt, .tab)
            if let k = focusedKey(defRt) {
                if visited.first == k { break }
                visited.append(k)
            }
        }
        #expect(!visited.contains("sv-sidebar-grip") && !visited.contains("sv-inspector-grip"))
        #expect(try #require(findActiveInfo(defRt, key: "sv-sidebar-grip")).label == "Resize sidebar")
        #expect(try #require(findActiveInfo(defRt, key: "sv-inspector-grip")).label == "Resize inspector")

        // 2. Opt-in gripTabStop(true) + gripStep(16, 64) + gripLabels in both builder orders.
        for optsFirst in [false, true] {
            let rt = makeRt(G(tabStop: true, step: (16, 64), labels: ("调整侧边栏", "调整检查器"), optsFirst: optsFirst))
            rt.setTabVisitsControls(false)
            var stops: [String] = []
            for _ in 0..<8 {
                send(rt, .tab)
                if let k = focusedKey(rt) {
                    if stops.first == k { break }
                    stops.append(k)
                }
            }
            #expect(stops.contains("sv-sidebar-grip"))
            #expect(stops.contains("sv-inspector-grip"))
            #expect(try #require(findActiveInfo(rt, key: "sv-sidebar-grip")).label == "调整侧边栏")
            #expect(try #require(findActiveInfo(rt, key: "sv-inspector-grip")).label == "调整检查器")

            while focusedKey(rt) != "sv-sidebar-grip" { send(rt, .tab) }
            send(rt, .arrowRight)
            #expect(rt.state.sidebar.width == 256)
            send(rt, .arrowRight, shift: true)
            #expect(rt.state.sidebar.width == 320)
            send(rt, .arrowLeft)
            #expect(rt.state.sidebar.width == 304)
            send(rt, .arrowLeft, shift: true)
            #expect(rt.state.sidebar.width == 240)
            send(rt, .end)
            #expect(rt.state.sidebar.width == 420)
            send(rt, .home)
            #expect(rt.state.sidebar.width == 240)

            // Enter / Space reset without firing defaultButton; repeat Enter stays consumed.
            send(rt, .arrowRight, shift: true)
            #expect(rt.state.sidebar.width == 304)
            send(rt, .enter)
            #expect(rt.state.sidebar.width == 240)
            #expect(rt.state.defaultClicks == 0)
            clock += 1.0 / 60.0
            _ = rt.repeatKey(KeyEvent(key: .enter, mods: .none), at: clock)
            rt.frame(at: clock)
            #expect(rt.state.defaultClicks == 0)

            send(rt, .arrowLeft)
            #expect(rt.state.sidebar.width == 224)
            send(rt, .text(" "))
            #expect(rt.state.sidebar.width == 240)

            // Modified shortcut passes through while grip is focused.
            clock += 1.0 / 60.0
            _ = rt.keyDown(KeyEvent(key: .command("b"), mods: Mods(shift: true, cmd: true)), at: clock)
            rt.frame(at: clock)
            #expect(rt.state.shortcutHits == 1)

            // Inspector grip: Left widens, Right narrows.
            while focusedKey(rt) != "sv-inspector-grip" { send(rt, .tab) }
            send(rt, .arrowLeft)
            #expect(rt.state.inspector.width == 236)
            send(rt, .arrowLeft, shift: true)
            #expect(rt.state.inspector.width == 300)
            send(rt, .arrowRight)
            #expect(rt.state.inspector.width == 284)
            send(rt, .arrowRight, shift: true)
            #expect(rt.state.inspector.width == 220)
            send(rt, .end)
            #expect(rt.state.inspector.width == 400)
            send(rt, .home)
            #expect(rt.state.inspector.width == 220)

            // Assistive Increment uses configured fine step (16pt).
            clock += 1.0 / 60.0
            #expect(rt.accessibilityAction("sv-sidebar-grip", .increment, at: clock))
            rt.frame(at: clock)
            #expect(rt.state.sidebar.width == 256)
        }

        // 3. RTL flips visual arrow direction for both grips.
        let rtlRt = makeRt(G(tabStop: true, step: (16, 64), rtl: true))
        while focusedKey(rtlRt) != "sv-sidebar-grip" { send(rtlRt, .tab) }
        send(rtlRt, .arrowLeft)
        #expect(rtlRt.state.sidebar.width == 256)
        send(rtlRt, .arrowRight, shift: true)
        #expect(rtlRt.state.sidebar.width == 192)
        while focusedKey(rtlRt) != "sv-inspector-grip" { send(rtlRt, .tab) }
        send(rtlRt, .arrowRight)
        #expect(rtlRt.state.inspector.width == 236)
        send(rtlRt, .arrowLeft, shift: true)
        #expect(rtlRt.state.inspector.width == 180)

        // 4. Blank gripLabels and NaN/negative gripStep fall back safely.
        let fallbackRt = makeRt(G(tabStop: true, step: (.nan, -10), labels: ("   ", "")))
        #expect(try #require(findActiveInfo(fallbackRt, key: "sv-sidebar-grip")).label == "Resize sidebar")
        #expect(try #require(findActiveInfo(fallbackRt, key: "sv-inspector-grip")).label == "Resize inspector")
        while focusedKey(fallbackRt) != "sv-sidebar-grip" { send(fallbackRt, .tab) }
        send(fallbackRt, .arrowRight)
        #expect(fallbackRt.state.sidebar.width == 248)
        send(fallbackRt, .arrowRight, shift: true)
        #expect(fallbackRt.state.sidebar.width == 256)

        // 5. Off-grid assistive SetValue lands on exact requested width (243 -> 300).
        let offGridRt = makeRt(G(sidebar: PaneState(width: 243).range(180, 420)))
        #expect(offGridRt.accessibilityAction("sv-sidebar-grip", .setValue, value: .number(300.0), at: 0.05))
        offGridRt.frame(at: 0.06)
        #expect(offGridRt.state.sidebar.width == 300.0)
    }

    // MARK: - 6. TabStrip Inverted/NaN Overflow, TabBreak, Fade/RTL/Pill/Words, windowDrag & pastSlop

    @Test("TabOverflow.tabWidth handles inverted and NaN bounds without panicking (#1632)")
    func tabOverflowInvertedAndNaNBounds() {
        let normal = TabOverflow.horizontalDefault
        #expect(normal.tabWidth(available: 1000, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 224)
        #expect(normal.tabWidth(available: 206, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 100)
        #expect(normal.tabWidth(available: 20, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 28)
        #expect(normal.tabWidth(available: 400, unpinnedCount: 0, pinnedCount: 1, gap: 6) == 224)

        let inverted = TabOverflow.shrinkThenScroll(minWidth: 200, maxWidth: 100, pinnedWidth: 36, fadeWidth: 24)
        #expect(inverted.tabWidth(available: 500, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 200)
        #expect(inverted.tabWidth(available: 100, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 200)
        #expect(inverted.tabWidth(available: 500, unpinnedCount: 0, pinnedCount: 0, gap: 6) == 200)

        let nanMin = TabOverflow.shrinkThenScroll(minWidth: .nan, maxWidth: 224, pinnedWidth: 36, fadeWidth: 24)
        #expect(nanMin.tabWidth(available: 206, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 100)
        #expect(nanMin.tabWidth(available: 1000, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 224)
        #expect(nanMin.tabWidth(available: 400, unpinnedCount: 0, pinnedCount: 0, gap: 6) == 224)

        let nanMax = TabOverflow.shrinkThenScroll(minWidth: 28, maxWidth: .nan, pinnedWidth: 36, fadeWidth: 24)
        #expect(nanMax.tabWidth(available: 500, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 28)
        #expect(nanMax.tabWidth(available: 400, unpinnedCount: 0, pinnedCount: 0, gap: 6) == 28)

        let bothNan = TabOverflow.shrinkThenScroll(minWidth: .nan, maxWidth: .nan, pinnedWidth: 36, fadeWidth: 24)
        #expect(bothNan.tabWidth(available: 206, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 100)
        #expect(normal.tabWidth(available: .nan, unpinnedCount: 2, pinnedCount: 0, gap: 6) == 28)

        // Building and laying out a strip with degenerate overflow bounds never traps.
        struct S { var policy: TabOverflow; var width: Float? }
        let kit = Kit.neutral(dark: true)
        for policy in [inverted, nanMin, nanMax, bothNan] {
            for width in [Float?(400.0), nil] {
                let rt = Runtime(state: S(policy: policy, width: width), viewport: Vec2(400, 80), systemDark: true) { s, _ in
                    var strip = TabStrip<S>(key: "strip", orientation: .horizontal)
                        .tabs([StripTabItem(id: "a", title: "Alpha"), StripTabItem(id: "b", title: "Beta")])
                        .overflow(s.policy)
                    if let w = s.width { strip = strip.availableWidth(w) }
                    return col().size(400, 80).child(strip.build(s, kit: kit))
                }
                rt.frame(at: 0.0)
                #expect(findActiveInfo(rt, key: "strip-tab-a") != nil)
            }
        }
    }

    @Test("TabBreak spaces tabs, suppresses adjacent separators, stops drag reorders, crosses arrows, and shifts on tear-out (#2291)")
    func tabBreakSpacingDragArrowsAndTearOut() throws {
        struct S {
            var orientation: TabOrientation
            var drag = TabDragState()
            var moves: [(Int, Int)] = []
            var selected: [String] = []
        }
        let kit = Kit.neutral(dark: true)

        func makeRt(_ orientation: TabOrientation) -> Runtime<S> {
            let rt = Runtime(state: S(orientation: orientation), viewport: Vec2(600, 400), systemDark: true) { s, _ in
                let vertical = s.orientation == .vertical
                let mark: (String) -> El<S> = { key in
                    vertical ? el().key(key).wFull().h(20) : el().key(key).size(1, 16)
                }
                let length: Float = vertical ? 20 : 1
                let tabs = (0..<4).map { i in StripTabItem<S>(id: "tab\(i)", title: "Tab \(i)") }
                let strip = TabStrip<S>(key: "strip", orientation: s.orientation)
                    .tabs(tabs)
                    .gap(vertical ? 3.0 : 6.0)
                    .availableWidth(600)
                    .breaks([
                        TabBreak(key: "head", before: 0, element: mark("head"), length: length),
                        TabBreak(key: "mid", before: 2, element: mark("mid"), length: length),
                    ])
                    .dragState(current: s.drag, update: { st, mutate in mutate(&st.drag) })
                    .onSelect { st, id, _ in st.selected.append(id) }
                    .onReorder { st, r, _ in st.moves.append((r.from, r.to)) }
                    .build(s, kit: kit)
                return col().size(600, 400).child(strip)
            }
            _ = settle(rt, from: 0.0, steps: 20)
            return rt
        }

        // 1. Horizontal break spacing and no separator before tab2 (right after "mid").
        let hRt = makeRt(.horizontal)
        let head = try #require(findActiveInfo(hRt, key: "head")).rect
        let mid = try #require(findActiveInfo(hRt, key: "mid")).rect
        let hTabs = try (0..<4).map { i in try #require(findActiveInfo(hRt, key: "strip-tab-tab\(i)")).rect }
        #expect(abs(hTabs[0][0] - (head[0] + 1 + 6)) < 0.5)
        #expect(abs(hTabs[2][0] - (mid[0] + 1 + 6)) < 0.5)
        #expect(findActiveInfo(hRt, key: "strip-sep-1") == nil)
        #expect(findActiveInfo(hRt, key: "strip-sep-0") != nil)

        // 2. Vertical break spacing.
        let vRt = makeRt(.vertical)
        let vHead = try #require(findActiveInfo(vRt, key: "head")).rect
        let vMid = try #require(findActiveInfo(vRt, key: "mid")).rect
        let vRows = try (0..<4).map { i in try #require(findActiveInfo(vRt, key: "strip-tab-tab\(i)")).rect }
        #expect(abs(vRows[0][1] - (vHead[1] + 20 + 3)) < 0.5)
        #expect(abs(vMid[1] - (vRows[1][1] + vRows[1][3] + 3)) < 0.5)
        #expect(abs(vRows[2][1] - (vMid[1] + 20 + 3)) < 0.5)

        // 3. Drag stops at breaks in both orientations.
        for orientation in [TabOrientation.horizontal, .vertical] {
            let rt = makeRt(orientation)
            let vertical = orientation == .vertical
            var t = 1.0
            func dragTab(_ index: Int, way: Float) throws {
                let r = try #require(findActiveInfo(rt, key: "strip-tab-tab\(index)")).rect
                let start = centerOf(r)
                t += 0.02
                rt.pointerMove(to: start, at: t)
                rt.pointerDown(at: start, at: t + 0.01)
                var to = start
                for step: Float in [10, 100, 300] {
                    t += 0.02
                    to = vertical ? Vec2(start.x, start.y + way * step) : Vec2(start.x + way * step, start.y)
                    rt.pointerMove(to: to, at: t)
                    rt.frame(at: t)
                }
                t += 0.02
                rt.pointerUp(at: to, at: t)
                t = settle(rt, from: t, steps: 20)
            }
            try dragTab(0, way: 1.0)
            #expect(rt.state.moves.count == 1 && rt.state.moves[0] == (0, 1))
            try dragTab(2, way: -1.0)
            #expect(rt.state.moves.count == 1)
            try dragTab(3, way: -1.0)
            #expect(rt.state.moves.count == 2 && rt.state.moves[1] == (3, 2))
        }

        // 4. Arrow keys cross breaks and move focus + selection in both orientations.
        for orientation in [TabOrientation.horizontal, .vertical] {
            let rt = makeRt(orientation)
            let vertical = orientation == .vertical
            let r1 = try #require(findActiveInfo(rt, key: "strip-tab-tab1")).rect
            let c1 = centerOf(r1)
            rt.pointerMove(to: c1, at: 1.0)
            rt.pointerDown(at: c1, at: 1.01)
            rt.pointerUp(at: c1, at: 1.02)
            rt.frame(at: 1.04)
            #expect(rt.state.selected == ["tab1"])
            rt.state.selected.removeAll()

            _ = rt.keyDown(KeyEvent(key: vertical ? .arrowDown : .arrowRight, mods: .none), at: 1.06)
            rt.frame(at: 1.08)
            #expect(rt.state.selected == ["tab2"])

            _ = rt.keyDown(KeyEvent(key: vertical ? .arrowUp : .arrowLeft, mods: .none), at: 1.10)
            rt.frame(at: 1.12)
            #expect(rt.state.selected == ["tab2", "tab1"])
        }

        // 5. TabDragState.breakShift shifts breaks after a torn-out tab and never on reorder.
        var drag = TabDragState()
        drag.press(id: "t0", index: 0, at: Vec2(50, 20))
        _ = drag.follow(to: Vec2(160, 20), orientation: .horizontal, tabSize: 100, count: 4)
        #expect(drag.breakShift(before: 2, vertical: false, itemExtent: 100) == .zero)
        let tear = TearOutSpec(threshold: 30)
        _ = drag.follow(to: Vec2(160, 90), orientation: .horizontal, tabSize: 100, count: 4, tearOut: tear)
        #expect(drag.isTornOut)
        #expect(drag.breakShift(before: 0, vertical: false, itemExtent: 100) == .zero)
        #expect(drag.breakShift(before: 2, vertical: false, itemExtent: 100) == Vec2(-100, 0))
        #expect(drag.breakShift(before: 2, vertical: true, itemExtent: 31) == Vec2(0, -100))
    }

    @Test("TabStrip unconditional 16pt linear fade, Direction.auto, vertical t-{id}-pill, and localized TabWords (#1324, #1430, #2722)")
    func tabStripFadeRtlPillAndLocalizedWords() throws {
        struct S {}
        let kit = Kit.neutral(dark: false)

        // The strip owns the fade direction. Title text uses its own bidi isolate.
        let horiz = TabStrip<S>(
            key: "ts",
            tabs: [
                StripTabItem(id: "sel", title: "Selected tab"),
                StripTabItem(id: "rest", title: "مرحبا"),
            ],
            selected: "sel"
        )
        .onClose { _, _, _ in }
        .build(S(), kit: kit)

        let selTab = try #require(findEl(horiz, key: "ts-tab-sel"))
        #expect(selTab.isHoverGroup)
        let selWrap = try #require(findEl(horiz, key: "ts-title-wrap-sel"))
        #expect(selWrap.explicitDir == nil)
        #expect(selWrap.clipAxes == .x)
        #expect(selWrap.clipFade == SIMD4<Float>(0, 0, -StripTabItem<S>.titleFade, 0))
        let selLabel = try #require(findEl(horiz, key: "ts-title-sel"))
        #expect(selLabel.truncateFadeEm == 0.0)
        #expect(selLabel.isolatesSpec.count == 1)
        #expect(selLabel.isolatesSpec.first?.range == 0..<"Selected tab".utf8.count)
        #expect(selLabel.isolatesSpec.first?.dir == .auto)

        let restLabel = try #require(findEl(horiz, key: "ts-title-rest"))
        #expect(restLabel.explicitDir == nil)
        #expect(restLabel.isolatesSpec.count == 1)
        #expect(restLabel.isolatesSpec.first?.range == 0..<"مرحبا".utf8.count)
        #expect(restLabel.isolatesSpec.first?.dir == .auto)
        #expect(restLabel.truncateFadeEm > 0.0)
        let hoveredOverlay = try #require(findEl(horiz, key: "ts-title-hovered-rest"))
        #expect(hoveredOverlay.explicitDir == nil)
        #expect(hoveredOverlay.clipAxes == .x)
        let hoveredLabel = try #require(findEl(horiz, key: "ts-title-hovered-label-rest"))
        #expect(hoveredLabel.isolatesSpec.first?.range == 0..<"مرحبا".utf8.count)
        #expect(hoveredLabel.isolatesSpec.first?.dir == .auto)
        #expect(hoveredOverlay.clipFade == SIMD4<Float>(0, 0, -StripTabItem<S>.titleFade, 0))

        // Vertical tab emits t-{id}-pill matching the vertical row height.
        let vert = TabStrip<S>(key: "vt", orientation: .vertical)
            .tabs([
                StripTabItem(id: "one", title: "One"),
                StripTabItem(id: "two", title: "Two").subtitle("sub"),
            ])
            .build(S(), kit: kit)
        let pillOne = try #require(findEl(vert, key: "t-one-pill"))
        let pillTwo = try #require(findEl(vert, key: "t-two-pill"))
        #expect(pillOne.isA11yHidden && pillOne.layout.height == .points(TabDensity.compact.height))
        #expect(pillTwo.isA11yHidden && pillTwo.layout.height == .points(TabStripBand.twoLineHeight))

        // Localized default TabWords pull from RuneLabels.shared while custom overrides win (#2722).
        RuneLabels.shared.setLabels { label in
            switch label {
            case .closeTab: return "Tab schliessen"
            case .working: return "Laeuft"
            case .needsAttention: return "Hinweis"
            case .unread: return "Neu"
            case .failed: return "Fehler"
            default: return nil
            }
        }
        defer { RuneLabels.shared.setLabels(nil) }

        let locStrip = TabStrip<S>(
            key: "loc",
            tabs: [
                StripTabItem(id: "a", title: "A").status(.spinner),
                StripTabItem(id: "b", title: "B").status(.dirty),
                StripTabItem(id: "c", title: "C").status(.dot(kit.c.textAccent)),
                StripTabItem(id: "d", title: "D").status(.badge("ERR", tone: .danger)),
            ],
            selected: "a"
        )
        .onClose { _, _, _ in }
        .build(S(), kit: kit)

        #expect(try #require(findEl(locStrip, key: "loc-close-a")).a11yLabel == "Tab schliessen")
        #expect(try #require(findEl(locStrip, key: "loc-tab-a")).a11yDescription == "Laeuft")
        #expect(try #require(findEl(locStrip, key: "loc-tab-b")).a11yDescription == "Hinweis")
        #expect(try #require(findEl(locStrip, key: "loc-tab-c")).a11yDescription == "Neu")
        #expect(try #require(findEl(locStrip, key: "loc-tab-d")).a11yDescription == "Fehler")
    }

    @Test("StripTabItem.windowDrag attaches windowDrag, omits select/doubleClick/drag, keeps close/middle/hover/menu/focus, and suppresses during editor (#2752)")
    func tabItemWindowDragParity() throws {
        struct S {
            var dragOnly = true
            var editing = false
            var edit = TextEdit("Tab 0")
            var drag = TabDragState()
            var selected: [String] = []
            var closed: [String] = []
            var doubled: [String] = []
            var hovered: [(String, Bool)] = []
            var menus: [String] = []
        }
        let kit = Kit.neutral(dark: true)

        func buildStrip(_ s: S) -> El<S> {
            var t0 = StripTabItem<S>(id: "tab0", title: "Tab 0")
                .windowDrag(true)
                .decorate { tab, _ in
                    tab.onSecondaryClick { st, _, _ in st.menus.append("tab0") }
                }
            if s.editing {
                t0 = t0.editor(Rune.textInput(key: "tab0-edit", \.edit))
            }
            var items = [t0]
            if !s.dragOnly {
                items.append(
                    StripTabItem<S>(id: "tab1", title: "Tab 1")
                        .decorate { tab, _ in
                            tab.onSecondaryClick { st, _, _ in st.menus.append("tab1") }
                        }
                )
            }
            let strip = TabStrip<S>(key: "strip", orientation: .horizontal)
                .tabs(items)
                .active("tab0")
                .availableWidth(600)
                .dragState(\.drag, current: s.drag)
                .onSelect { st, id, _ in st.selected.append(id) }
                .onClose { st, id, _ in st.closed.append(id) }
                .onDoubleClick { st, id, _ in st.doubled.append(id) }
                .onHover { st, id, inside, _ in st.hovered.append((id, inside)) }
                .build(s, kit: kit)
            return col().size(600, 200).child(strip)
        }

        // Structural verification: windowDrag flag is set on tab0, omitted during editing and on normal tab1.
        let elNormal = buildStrip(S(dragOnly: false))
        let tab0El = try #require(findEl(elNormal, key: "strip-tab-tab0"))
        let tab1El = try #require(findEl(elNormal, key: "strip-tab-tab1"))
        #expect(tab0El.isWindowDrag)
        #expect(tab0El.handlers.onClick == nil && tab0El.handlers.onDoubleClick == nil && tab0El.handlers.onDrag == nil)
        #expect(tab0El.handlers.onMiddlePress != nil && tab0El.handlers.onHover != nil && tab0El.handlers.onSecondaryClick != nil)
        #expect(!tab1El.isWindowDrag)
        #expect(tab1El.handlers.onClick != nil && tab1El.handlers.onDoubleClick != nil && tab1El.handlers.onDrag != nil)

        let elEditing = buildStrip(S(editing: true))
        let tab0EditEl = try #require(findEl(elEditing, key: "strip-tab-tab0"))
        #expect(!tab0EditEl.isWindowDrag)

        // Runtime interaction verification.
        let rt = Runtime(state: S(), viewport: Vec2(600, 200), systemDark: true) { s, _ in buildStrip(s) }
        rt.frame(at: 0.0)
        rt.frame(at: 1.0 / 60.0)

        let r0 = try #require(findActiveInfo(rt, key: "strip-tab-tab0")).rect
        let p0 = Vec2(r0[0] + 24, r0[1] + r0[3] * 0.5)

        // 1. Hover enter works cleanly.
        rt.pointerMove(to: p0, at: 0.04)
        rt.frame(at: 0.05)
        #expect(rt.state.hovered.last?.0 == "tab0" && rt.state.hovered.last?.1 == true)

        // 2. Primary press + drag does NOT select or start tab drag; double-click does NOT fire onDoubleClick.
        rt.pointerDown(at: p0, at: 0.06)
        rt.pointerMove(to: Vec2(p0.x + 12, p0.y), at: 0.08)
        rt.pointerUp(at: Vec2(p0.x + 12, p0.y), at: 0.10)
        rt.frame(at: 0.12)
        #expect(rt.state.selected.isEmpty)
        #expect(rt.state.drag.draggingIndex == nil)

        rt.pointerDown(at: p0, at: 0.20)
        rt.pointerUp(at: p0, at: 0.21)
        rt.pointerDown(at: p0, at: 0.25)
        rt.pointerUp(at: p0, at: 0.26)
        rt.frame(at: 0.28)
        #expect(rt.state.doubled.isEmpty)

        // 3. Secondary click fires decorate context menu.
        rt.secondaryDown(at: p0, at: 0.30)
        rt.secondaryUp(at: p0, at: 0.32)
        rt.frame(at: 0.34)
        #expect(rt.state.menus == ["tab0"])

        // 4. Middle-click closes tab.
        rt.pointerDown(at: p0, button: .middle, at: 0.36)
        rt.pointerUp(at: p0, button: .middle, at: 0.38)
        rt.frame(at: 0.40)
        #expect(rt.state.closed == ["tab0"])
        rt.state.closed.removeAll()

        // 5. Close button inside tab closes tab without triggering titlebar drag.
        let closeRect = try #require(findActiveInfo(rt, key: "strip-close-tab0")).rect
        let cClose = centerOf(closeRect)
        rt.pointerMove(to: cClose, at: 0.42)
        rt.frame(at: 0.44)
        rt.pointerDown(at: cClose, at: 0.46)
        #expect(rt.takeTitlebarAction() == nil)
        rt.pointerUp(at: cClose, at: 0.48)
        rt.frame(at: 0.50)
        #expect(rt.state.closed == ["tab0"])

        // 6. Leaving fires hover(false); keyboard Tab focuses tab0 with role .tab.
        rt.pointerMove(to: Vec2(590, 190), at: 0.52)
        rt.frame(at: 0.54)
        #expect(rt.state.hovered.last?.0 == "tab0" && rt.state.hovered.last?.1 == false)
        _ = rt.keyDown(KeyEvent(key: .tab, mods: .none), at: 0.56)
        rt.frame(at: 0.58)
        let focused = try #require(rt.elements().first { $0.focused })
        #expect(focused.key == "strip-tab-tab0" && focused.role == .tab)

        // 7. Sibling tab with default windowDrag(false) keeps select + double-click.
        rt.update(at: 0.60) { s, _ in s.dragOnly = false }
        rt.frame(at: 0.60)
        _ = settle(rt, from: 0.60, steps: 10)
        let r1 = try #require(findActiveInfo(rt, key: "strip-tab-tab1")).rect
        let p1 = Vec2(r1[0] + 24, r1[1] + r1[3] * 0.5)
        rt.pointerMove(to: p1, at: 1.0)
        rt.pointerDown(at: p1, at: 1.01)
        #expect(rt.takeTitlebarAction() == nil)
        rt.pointerUp(at: p1, at: 1.02)
        rt.frame(at: 1.04)
        #expect(rt.state.selected == ["tab1"])

        rt.pointerDown(at: p1, at: 1.08)
        rt.pointerUp(at: p1, at: 1.09)
        rt.frame(at: 1.11)
        #expect(rt.state.doubled == ["tab1"])
    }

    @Test("TabStrip drag released over its tab after slop does not swallow next keyboard Space press (#1538) and exposes tablist a11y (#1583)")
    func tabStripPastSlopNoStaleSwallowAndA11y() throws {
        struct S {
            var drag = TabDragState()
            var selected: [String] = []
        }
        let kit = Kit.neutral(dark: true)

        let rt = Runtime(state: S(), viewport: Vec2(600, 200), systemDark: true) { s, _ in
            let tabs = (0..<2).map { i in StripTabItem<S>(id: "tab\(i)", title: "Tab \(i)") }
            let strip = TabStrip<S>(key: "strip", orientation: .horizontal)
                .tabs(tabs)
                .active("tab0")
                .closeTabStop(true)
                .availableWidth(600)
                .dragState(\.drag, current: s.drag)
                .onSelect { st, id, _ in st.selected.append(id) }
                .onClose { _, _, _ in }
                .build(s, kit: kit)
            return col().size(600, 200).child(strip)
        }
        rt.frame(at: 0.0)
        rt.frame(at: 1.0 / 60.0)

        let r = try #require(findActiveInfo(rt, key: "strip-tab-tab0")).rect
        let c = centerOf(r)
        rt.pointerMove(to: c, at: 0.04)
        rt.pointerDown(at: c, at: 0.05)
        rt.pointerMove(to: Vec2(c.x + 20, c.y), at: 0.07)
        rt.pointerMove(to: c, at: 0.09)
        rt.pointerUp(at: c, at: 0.11)
        rt.frame(at: 0.13)
        rt.state.selected.removeAll()

        // Pressing Space on focused tab0 must select it (not swallowed by a stale drag flag).
        _ = rt.keyDown(KeyEvent(key: .text(" "), mods: .none), at: 0.15)
        rt.frame(at: 0.17)
        #expect(rt.state.selected == ["tab0"])

        // Accessibility tree exposes tablist, tabs, and close buttons.
        let root = try a11yRoot(rt)
        let tablist = try #require(findA11yNode(root, key: "strip-list"))
        #expect(tablist["role"] as? String == "tablist")
        let tabs = collectA11yNodes(tablist) { ($0["role"] as? String) == "tab" }
        #expect(tabs.count == 2)
        let closes = collectA11yNodes(tablist) { ($0["name"] as? String) == "Close tab" }
        #expect(closes.count == 2)
    }

    // MARK: - 7. TreeModel Branches, FileTree, Tree.onToggle, Tree.onMenu & Tree.scrollBar (#1963, #2574, #1915)

    @Test("TreeModel insertBranch, setBranch, isBranch, expandAll, filter, and FileTree branch semantics (#1963)")
    func treeModelBranchSemantics() throws {
        var m = TreeModel<FileNode<Int>>()
        func dir(_ id: String) -> FileNode<Int> { FileNode(name: id, path: id, isDirectory: true, data: nil) }
        func file(_ name: String, _ path: String) -> FileNode<Int> { FileNode(name: name, path: path, isDirectory: false, data: 1) }

        let r1 = m.insertBranch(parent: nil, id: "unloaded", data: dir("unloaded"))
        let r2 = m.insertBranch(parent: nil, id: "unloaded", data: dir("unloaded"))
        let r3 = m.insertBranch(parent: "missing", id: "missing/sub", data: dir("sub"))
        let r4 = m.insertBranch(parent: nil, id: "empty", data: dir("empty"))
        let r5 = m.insert(parent: nil, id: "promoted", data: dir("promoted"))
        let r6 = m.insert(parent: nil, id: "loaded", data: dir("loaded"))
        let r7 = m.insert(parent: "loaded", id: "loaded/file.txt", data: file("file.txt", "loaded/file.txt"))
        let r8 = m.insert(parent: nil, id: "leaf", data: file("leaf", "leaf"))
        #expect(r1 && !r2 && !r3 && r4 && r5 && r6 && r7 && r8)

        #expect(m.isBranch("unloaded") && !m.hasChildren("unloaded"))
        #expect(m.isBranch("empty") && !m.hasChildren("empty"))
        #expect(!m.isBranch("promoted"))
        #expect(m.isBranch("loaded") && m.hasChildren("loaded"))
        #expect(!m.isBranch("leaf") && !m.isBranch("nope"))

        // Promote/demote via setBranch; children keep node a branch even if setBranch(false).
        m.setBranch("promoted", true)
        #expect(m.isBranch("promoted"))
        #expect(m.row(at: try #require(m.visibleRow(of: "promoted")))?.row.expanded == false)
        m.setBranch("promoted", false)
        #expect(!m.isBranch("promoted"))
        #expect(m.row(at: try #require(m.visibleRow(of: "promoted")))?.row.expanded == nil)
        m.setBranch("loaded", false)
        #expect(m.isBranch("loaded"))
        m.setBranch("nope", true)

        for id in ["unloaded", "empty", "loaded"] {
            #expect(m.row(at: try #require(m.visibleRow(of: id)))?.row.expanded == false)
            m.setExpanded(id, true)
            #expect(m.isExpanded(id))
            #expect(m.row(at: try #require(m.visibleRow(of: id)))?.row.expanded == true)
        }
        #expect(m.row(at: try #require(m.visibleRow(of: "leaf")))?.row.expanded == nil)

        m.collapseAll()
        #expect(!m.isExpanded("unloaded") && !m.isExpanded("empty") && !m.isExpanded("loaded"))
        m.expandAll()
        #expect(m.isExpanded("unloaded") && m.isExpanded("empty") && m.isExpanded("loaded"))
        #expect(!m.isExpanded("leaf"))

        // Under filter, empty branch has expanded == nil; clearFilter restores expanded == true.
        m.filter { $0.name == "empty" }
        #expect(m.visibleCount == 1)
        #expect(m.row(at: 0)?.row.expanded == nil)
        m.clearFilter()
        #expect(m.row(at: try #require(m.visibleRow(of: "empty")))?.row.expanded == true)

        // FileTree marks directories as branches.
        let ft = FileTree().build([("src/lib.rs", 1), ("README.md", 2)])
        #expect(ft.isBranch("src"))
        #expect(!ft.isBranch("README.md"))
    }

    @Test("Tree empty & unloaded branches support lazy onToggle, keyboard navigation, RTL, multi-select, and inert (#1963)")
    func treeEmptyBranchesAndOnToggleRuntime() throws {
        struct LazyApp {
            var files: TreeModel<FileNode<Int>>
            var toggles: [(String, Bool)] = []
            var selected: [String] = []
            var opened: [String] = []
            var rtl = false
            var inert = false
            var lazyLoad = true
        }
        let kit = Kit.neutral(dark: true)

        func dir(_ name: String, _ path: String) -> FileNode<Int> { FileNode(name: name, path: path, isDirectory: true) }
        func file(_ name: String, _ path: String) -> FileNode<Int> { FileNode(name: name, path: path, isDirectory: false, data: 1) }

        func makeModel(multi: Bool) -> TreeModel<FileNode<Int>> {
            var m = TreeModel<FileNode<Int>>(key: "lazy", multiSelect: multi)
            m.insertBranch(parent: nil, id: "unloaded", data: dir("unloaded", "unloaded"))
            m.insertBranch(parent: nil, id: "empty", data: dir("empty", "empty"))
            m.insertBranch(parent: nil, id: "parent", data: dir("parent", "parent"))
            m.insertBranch(parent: "parent", id: "parent/sub", data: dir("sub", "parent/sub"))
            m.insert(parent: nil, id: "readme", data: file("README.md", "readme"))
            return m
        }

        func makeRt(multi: Bool = false, rtl: Bool = false, inert: Bool = false, lazyLoad: Bool = true) -> Runtime<LazyApp> {
            let app = LazyApp(files: makeModel(multi: multi), rtl: rtl, inert: inert, lazyLoad: lazyLoad)
            let rt = Runtime(state: app, viewport: Vec2(300, 240), systemDark: true) { s, _ in
                let tree = Tree<LazyApp, FileNode<Int>>(\.files, label: { $0.name })
                    .name("Files")
                    .rightToLeft(s.rtl)
                    .row { n, r in TreeRowItem.file(n, row: r) }
                    .onSelect { st, id, _ in st.selected.append(id) }
                    .onOpen { st, id, _ in st.opened.append(id) }
                    .onToggle { st, id, open, _ in
                        st.toggles.append((id, open))
                        if st.lazyLoad && open && id == "unloaded" && !st.files.hasChildren("unloaded") {
                            st.files.insert(parent: "unloaded", id: "unloaded/child.rs", data: file("child.rs", "unloaded/child.rs"))
                        }
                    }
                    .build(s, kit: kit)
                    .h(240)
                return col().size(300, 240).child(s.inert ? tree.inert(true) : tree)
            }
            rt.frame(at: 0.0)
            return rt
        }

        let rt = makeRt()
        var t = 0.01
        func press(_ key: Key) {
            t += 0.01
            _ = rt.keyDown(KeyEvent(key: key, mods: .none), at: t)
            rt.frame(at: t)
        }
        press(.tab)
        press(.arrowDown)
        #expect(rt.state.files.cursorID == "unloaded" && rt.state.toggles.isEmpty)

        press(.arrowRight)
        #expect(rt.state.files.isExpanded("unloaded"))
        #expect(rt.state.files.cursorID == "unloaded")
        #expect(rt.state.toggles.count == 1 && rt.state.toggles[0] == ("unloaded", true))
        #expect(rt.state.files.contains("unloaded/child.rs"))

        press(.arrowRight)
        #expect(rt.state.files.cursorID == "unloaded/child.rs")
        #expect(rt.state.toggles.count == 1)

        press(.arrowDown)
        #expect(rt.state.files.cursorID == "empty")

        press(.arrowRight)
        #expect(rt.state.files.isExpanded("empty"))
        #expect(rt.state.toggles.last.map { $0 == ("empty", true) } == true)

        let beforeToggles = rt.state.toggles.count
        press(.arrowRight)
        #expect(rt.state.files.cursorID == "empty")
        #expect(rt.state.toggles.count == beforeToggles)

        press(.arrowLeft)
        #expect(!rt.state.files.isExpanded("empty"))
        #expect(rt.state.toggles.last.map { $0 == ("empty", false) } == true)

        press(.enter)
        #expect(rt.state.files.isExpanded("empty") && rt.state.opened.isEmpty)
        press(.text(" "))
        #expect(!rt.state.files.isExpanded("empty") && rt.state.opened.isEmpty)

        // Nested empty branch: Left closes, second Left climbs to parent.
        t += 0.01
        rt.update(at: t) { s, _ in
            s.files.setExpanded("parent", true)
            s.files.select("parent/sub")
        }
        rt.frame(at: t)
        press(.arrowRight)
        #expect(rt.state.files.isExpanded("parent/sub"))
        press(.arrowRight)
        #expect(rt.state.files.cursorID == "parent/sub")
        press(.arrowLeft)
        #expect(!rt.state.files.isExpanded("parent/sub"))
        press(.arrowLeft)
        #expect(rt.state.files.cursorID == "parent")

        // Plain click toggles; double-click does not call onOpen.
        rt.state.toggles.removeAll()
        let emptyRect = try #require(findActiveInfo(rt, key: "empty")).rect
        let emptyPt = Vec2(emptyRect[0] + 20, emptyRect[1] + emptyRect[3] * 0.5)
        t += 0.02
        rt.pointerDown(at: emptyPt, at: t); rt.pointerUp(at: emptyPt, at: t + 0.005); rt.frame(at: t + 0.01)
        #expect(rt.state.files.isExpanded("empty"))
        #expect(rt.state.toggles.count == 1 && rt.state.toggles[0] == ("empty", true))
        t += 0.04
        rt.pointerDown(at: emptyPt, at: t); rt.pointerUp(at: emptyPt, at: t + 0.005); rt.frame(at: t + 0.01)
        #expect(!rt.state.files.isExpanded("empty") && rt.state.opened.isEmpty)
        #expect(rt.state.toggles.count == 2 && rt.state.toggles[1] == ("empty", false))

        // Leaf calls onOpen on Enter; demoting empty branch restores leaf Enter -> onOpen.
        rt.state.toggles.removeAll()
        t += 0.05
        rt.update(at: t) { s, _ in s.files.select("readme") }
        rt.frame(at: t)
        press(.enter)
        #expect(rt.state.opened == ["readme"] && rt.state.toggles.isEmpty)

        t += 0.05
        rt.update(at: t) { s, _ in
            s.files.setBranch("empty", false)
            s.files.select("empty")
        }
        rt.frame(at: t)
        press(.enter)
        #expect(rt.state.opened == ["readme", "empty"] && rt.state.toggles.isEmpty)

        // 2. RTL: Left opens, Left again stays put, Right closes.
        let rtlRt = makeRt(rtl: true, lazyLoad: false)
        _ = rtlRt.keyDown(KeyEvent(key: .tab, mods: .none), at: 0.01); rtlRt.frame(at: 0.01)
        _ = rtlRt.keyDown(KeyEvent(key: .arrowDown, mods: .none), at: 0.02); rtlRt.frame(at: 0.02)
        _ = rtlRt.keyDown(KeyEvent(key: .arrowLeft, mods: .none), at: 0.03); rtlRt.frame(at: 0.03)
        #expect(rtlRt.state.files.isExpanded("unloaded"))
        _ = rtlRt.keyDown(KeyEvent(key: .arrowLeft, mods: .none), at: 0.04); rtlRt.frame(at: 0.04)
        #expect(rtlRt.state.files.cursorID == "unloaded")
        _ = rtlRt.keyDown(KeyEvent(key: .arrowRight, mods: .none), at: 0.05); rtlRt.frame(at: 0.05)
        #expect(!rtlRt.state.files.isExpanded("unloaded"))

        // 3. Multi-select Shift-click & Cmd-click do not toggle.
        let multiRt = makeRt(multi: true, lazyLoad: false)
        multiRt.update(at: 0.01) { s, _ in s.files.select("unloaded") }
        multiRt.frame(at: 0.01)
        let re = try #require(findActiveInfo(multiRt, key: "empty")).rect
        let pe = Vec2(re[0] + 20, re[1] + re[3] * 0.5)
        multiRt.pointerDown(at: pe, mods: Mods(shift: true), at: 0.02)
        multiRt.pointerUp(at: pe, mods: Mods(shift: true), at: 0.03)
        multiRt.frame(at: 0.04)
        #expect(!multiRt.state.files.isExpanded("empty") && multiRt.state.toggles.isEmpty)
        multiRt.pointerDown(at: pe, mods: Mods(cmd: true), at: 0.05)
        multiRt.pointerUp(at: pe, mods: Mods(cmd: true), at: 0.06)
        multiRt.frame(at: 0.07)
        #expect(!multiRt.state.files.isExpanded("empty") && multiRt.state.toggles.isEmpty)

        // 4. Inert tree ignores clicks & keys.
        let inertRt = makeRt(inert: true, lazyLoad: false)
        inertRt.update(at: 0.01) { s, _ in s.files.select("empty") }
        inertRt.frame(at: 0.01)
        let ire = try #require(findActiveInfo(inertRt, key: "empty")).rect
        let ipe = Vec2(ire[0] + 20, ire[1] + ire[3] * 0.5)
        inertRt.pointerDown(at: ipe, at: 0.02); inertRt.pointerUp(at: ipe, at: 0.03)
        _ = inertRt.keyDown(KeyEvent(key: .arrowRight, mods: .none), at: 0.04)
        _ = inertRt.keyDown(KeyEvent(key: .enter, mods: .none), at: 0.05)
        inertRt.frame(at: 0.06)
        #expect(!inertRt.state.files.isExpanded("empty") && inertRt.state.toggles.isEmpty)
    }

    @Test("Tree.onMenu handles secondary click, empty space, Shift+F10, ContextMenu key, no-cursor, empty, and inert (#2574)")
    func treeOnMenuParity() throws {
        struct MenuApp {
            var files: TreeModel<String>
            var menus: [(String, PointerPress)] = []
            var selected: [String] = []
            var inert = false
        }
        let kit = Kit.neutral(dark: true)

        func makeModel() -> TreeModel<String> {
            var m = TreeModel<String>(key: "files")
            m.insert(parent: nil, id: "a", data: "alpha")
            m.insert(parent: "a", id: "a/1", data: "one")
            m.insert(parent: nil, id: "b", data: "beta")
            m.insert(parent: nil, id: "c", data: "gamma")
            return m
        }

        func makeRt(_ app: MenuApp) -> Runtime<MenuApp> {
            let rt = Runtime(state: app, viewport: Vec2(300, 240), systemDark: true) { s, _ in
                let tree = Tree<MenuApp, String>(\.files, label: { $0 })
                    .name("Files")
                    .onSelect { st, id, _ in st.selected.append(id) }
                    .onMenu { st, id, press, _ in st.menus.append((id, press)) }
                    .build(s, kit: kit)
                    .h(240)
                return col().size(300, 240).child(s.inert ? tree.inert(true) : tree)
            }
            rt.frame(at: 0.0)
            return rt
        }

        let rt = makeRt(MenuApp(files: makeModel()))
        let rb = try #require(findActiveInfo(rt, key: "b")).rect
        let pb = Vec2(rb[0] + 20, rb[1] + rb[3] * 0.5)
        rt.secondaryDown(at: pb, at: 0.02)
        rt.secondaryUp(at: pb, at: 0.03)
        rt.frame(at: 0.04)
        #expect(rt.state.menus.count == 1)
        #expect(rt.state.menus[0].0 == "b")
        #expect(rt.state.menus[0].1.window == pb)
        #expect(rt.state.selected.isEmpty)

        // Secondary click on folder row.
        let ra = try #require(findActiveInfo(rt, key: "a")).rect
        let pa = Vec2(ra[0] + 20, ra[1] + ra[3] * 0.5)
        rt.secondaryDown(at: pa, at: 0.05)
        rt.secondaryUp(at: pa, at: 0.06)
        rt.frame(at: 0.07)
        #expect(rt.state.menus.last?.0 == "a")

        // Click row "c" to focus & set cursor, then secondary click empty space below -> no menu.
        rt.state.menus.removeAll()
        let rc = try #require(findActiveInfo(rt, key: "c")).rect
        let pc = Vec2(rc[0] + 20, rc[1] + rc[3] * 0.5)
        rt.pointerDown(at: pc, at: 0.08); rt.pointerUp(at: pc, at: 0.09); rt.frame(at: 0.10)
        #expect(rt.state.files.cursorID == "c")
        rt.secondaryDown(at: Vec2(50, 200), at: 0.11)
        rt.secondaryUp(at: Vec2(50, 200), at: 0.12)
        rt.frame(at: 0.13)
        #expect(rt.state.menus.isEmpty)

        // Shift+F10 and Key.contextMenu while focused open cursor row's menu at its bottom-left.
        _ = rt.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.14)
        rt.frame(at: 0.15)
        _ = rt.keyDown(KeyEvent(key: .contextMenu, mods: .none), at: 0.16)
        rt.frame(at: 0.17)
        #expect(rt.state.menus.count == 2)
        for (id, press) in rt.state.menus {
            #expect(id == "c")
            #expect(abs(press.window.x - rc[0]) < 0.5 && abs(press.window.y - (rc[1] + rc[3])) < 0.5)
        }

        // No cursor selected -> ContextMenu & Shift+F10 do nothing.
        let noCursorRt = makeRt(MenuApp(files: makeModel()))
        _ = noCursorRt.keyDown(KeyEvent(key: .tab, mods: .none), at: 0.01); noCursorRt.frame(at: 0.01)
        _ = noCursorRt.keyDown(KeyEvent(key: .contextMenu, mods: .none), at: 0.02)
        _ = noCursorRt.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.03)
        noCursorRt.frame(at: 0.04)
        #expect(noCursorRt.state.menus.isEmpty)

        // Empty tree -> no-op.
        let emptyRt = makeRt(MenuApp(files: TreeModel<String>(key: "files")))
        _ = emptyRt.keyDown(KeyEvent(key: .tab, mods: .none), at: 0.01)
        _ = emptyRt.keyDown(KeyEvent(key: .contextMenu, mods: .none), at: 0.02)
        emptyRt.frame(at: 0.03)
        #expect(emptyRt.state.menus.isEmpty)

        // Inert tree -> ignores secondary click & keyboard menu keys.
        var inertModel = makeModel()
        inertModel.select("b")
        let inertRt = makeRt(MenuApp(files: inertModel, inert: true))
        let irb = try #require(findActiveInfo(inertRt, key: "b")).rect
        inertRt.secondaryDown(at: Vec2(irb[0] + 10, irb[1] + 10), at: 0.02)
        inertRt.secondaryUp(at: Vec2(irb[0] + 10, irb[1] + 10), at: 0.03)
        _ = inertRt.keyDown(KeyEvent(key: .contextMenu, mods: .none), at: 0.04)
        _ = inertRt.keyDown(KeyEvent(key: .f(10), mods: Mods(shift: true)), at: 0.05)
        inertRt.frame(at: 0.06)
        #expect(inertRt.state.menus.isEmpty)
    }

    private func tallTreeModel(_ key: String, _ count: Int) -> TreeModel<String> {
        var m = TreeModel<String>(key: key)
        for i in 0..<count {
            m.insert(parent: nil, id: "row\(i)", data: "Row \(i)")
        }
        return m
    }

    @Test("Tree has no scroll bar by default and scrollBar(false) disables it after scrollBarStyled (#2574)")
    func treeScrollBarDefaultAndDisabled() {
        struct ScrollApp {
            var files: TreeModel<String>
            var styledThenOff: Bool
        }
        let kit = Kit.neutral(dark: true)
        for styledThenOff in [false, true] {
            let rt = Runtime(
                state: ScrollApp(files: tallTreeModel("files", 40), styledThenOff: styledThenOff),
                viewport: Vec2(240, 120),
                systemDark: true
            ) { s, _ in
                var t = Tree<ScrollApp, String>(\.files, label: { $0 }).name("Files")
                if s.styledThenOff {
                    t = t.scrollBarStyled(KitScrollBarStyle.fromKit(kit).width(8)).scrollBar(false)
                }
                return col().size(240, 120).child(t.build(s, kit: kit).h(120))
            }
            rt.setSystemScrollBars(.always)
            rt.frame(at: 0.0)
            rt.frame(at: 1.0 / 60.0)
            #expect(findActiveInfo(rt, key: "scroll-bar") == nil)
            #expect(findActiveInfo(rt, key: "thumb") == nil)
        }
    }

    @Test("Tree.scrollBar renders, drags, wheels, pages, and reveals with zero view commits (#2574)")
    func treeScrollBarDragWheelPageDownAndReveal() throws {
        struct ScrollApp { var files: TreeModel<String> }
        final class Counter: @unchecked Sendable { var count = 0 }
        let viewRuns = Counter()
        let kit = Kit.neutral(dark: true)

        let rt = Runtime(state: ScrollApp(files: tallTreeModel("files", 50)), viewport: Vec2(240, 120), systemDark: true) { s, _ in
            viewRuns.count += 1
            return col().size(240, 120).child(
                Tree<ScrollApp, String>(\.files, label: { $0 })
                    .name("Files")
                    .scrollBar(true)
                    .build(s, kit: kit)
                    .h(120)
            )
        }
        rt.setSystemScrollBars(.always)
        rt.checkLiveOnly(false)
        rt.frame(at: 0.0)
        rt.frame(at: 1.0 / 60.0)

        let thumb = try #require(findActiveInfo(rt, key: "thumb"))
        let bar = try #require(findActiveInfo(rt, key: "scroll-bar"))
        #expect(thumb.rect[3] >= 20 && bar.opacity > 0.5)
        #expect(bar.rect[0] > 200)

        // Step past y = 0 (an exact multiple of rowHeight = 24), then scroll within the same row span.
        let runsBeforeWheel = viewRuns.count
        rt.wheel(WheelEvent(dx: 0, dy: -2), at: Vec2(bar.rect[0] + bar.rect[2] * 0.5, 60), now: 2.0 / 60.0)
        rt.frame(at: 2.0 / 60.0)
        // The first wheel can coincide with deferred mounting of offscreen rows.
        // Count these frames against the view budget, then measure a sub-row wheel
        // when all of this window's overscan has been mounted.
        var frame = 2.0
        while rt.lastVirtualFillWanted && frame < 22 {
            frame += 1
            rt.frame(at: frame / 60)
        }
        try #require(!rt.lastVirtualFillWanted)
        func after(_ frames: Double) -> Double { (frame + frames) / 60 }
        let genSmall = rt.viewCommitCount
        rt.wheel(WheelEvent(dx: 0, dy: -2), at: Vec2(bar.rect[0] + bar.rect[2] * 0.5, 60), now: after(1))
        rt.frame(at: after(1))
        #expect(viewRuns.count == runsBeforeWheel)
        #expect(rt.viewCommitCount == genSmall)

        let thumbAfterWheel = try #require(findActiveInfo(rt, key: "thumb"))
        let tx = thumbAfterWheel.rect[0] + thumbAfterWheel.rect[2] * 0.5
        let ty = thumbAfterWheel.rect[1] + thumbAfterWheel.rect[3] * 0.5
        rt.pointerMove(to: Vec2(tx, ty), at: after(2))
        rt.pointerDown(at: Vec2(tx, ty), at: after(2))
        rt.frame(at: after(2))
        let runsBeforeDrag = viewRuns.count
        rt.pointerMove(to: Vec2(tx, ty + 30), at: after(3))
        rt.frame(at: after(3))
        rt.pointerMove(to: Vec2(tx, ty + 60), at: after(4))
        rt.frame(at: after(4))
        rt.pointerUp(at: Vec2(tx, ty + 60), at: after(5))
        rt.frame(at: after(5))
        #expect(viewRuns.count == runsBeforeDrag)
        let movedThumb = try #require(findActiveInfo(rt, key: "thumb")).rect
        #expect(movedThumb[1] > thumb.rect[1] + 20)

        // Wheel over bar scrolls back up with 0 view runs.
        rt.wheel(WheelEvent(dx: 0, dy: 200), at: Vec2(bar.rect[0] + bar.rect[2] * 0.5, 60), now: after(6))
        rt.frame(at: after(6))
        #expect(viewRuns.count == runsBeforeDrag)
        #expect(try #require(findActiveInfo(rt, key: "thumb")).rect[1] < movedThumb[1])

        // PageDown steps by viewport height (120 / 24 - 1 = 4 rows).
        _ = rt.keyDown(KeyEvent(key: .home, mods: .none), at: after(7))
        rt.frame(at: after(7))
        #expect(rt.state.files.cursorID == "row0")
        _ = rt.keyDown(KeyEvent(key: .pageDown, mods: .none), at: after(8))
        rt.frame(at: after(8))
        #expect(rt.state.files.cursorID == "row4")

        // reveal() scrolls row45 into view through wrapped viewport.
        rt.update(at: after(9)) { s, tx in
            let ok = s.files.reveal("row45", tx: &tx)
            #expect(ok)
        }
        _ = settle(rt, from: after(9), steps: 25)
        let revealed = try #require(findActiveInfo(rt, key: "row45"))
        #expect(revealed.visible[3] > 20)
    }

    @Test("Tree.scrollBarStyled custom width, short/empty hiding, and RTL left edge (#2574)")
    func treeScrollBarStyledShortEmptyAndRtlEdges() throws {
        struct ScrollApp { var files: TreeModel<String>; var width: Float?; var rtl: Bool }
        let kit = Kit.neutral(dark: true)

        func makeRt(_ app: ScrollApp) -> Runtime<ScrollApp> {
            let rt = Runtime(state: app, viewport: Vec2(240, 120), systemDark: true) { s, _ in
                var t = Tree<ScrollApp, String>(\.files, label: { $0 }).name("Files").rightToLeft(s.rtl)
                if let w = s.width {
                    t = t.scrollBarStyled(KitScrollBarStyle.fromKit(kit).width(w))
                } else {
                    t = t.scrollBar(true)
                }
                let root: El<ScrollApp> = col().size(240, 120).child(t.build(s, kit: kit).h(120))
                return s.rtl ? root.dir(.rtl) : root
            }
            rt.setSystemScrollBars(.always)
            rt.frame(at: 0.0)
            rt.frame(at: 1.0 / 60.0)
            return rt
        }

        let customRt = makeRt(ScrollApp(files: tallTreeModel("files", 40), width: 9, rtl: false))
        let customThumb = try #require(findActiveInfo(customRt, key: "thumb"))
        #expect(abs(customThumb.rect[2] - 9) < 0.5)

        for count in [0, 3] {
            let shortRt = makeRt(ScrollApp(files: tallTreeModel("files", count), width: nil, rtl: false))
            let b = try #require(findActiveInfo(shortRt, key: "scroll-bar"))
            let th = try #require(findActiveInfo(shortRt, key: "thumb"))
            #expect(b.opacity == 0.0 || th.rect[3] == 0.0)
        }

        let rtlRt = makeRt(ScrollApp(files: tallTreeModel("files", 40), width: nil, rtl: true))
        let rtlBar = try #require(findActiveInfo(rtlRt, key: "scroll-bar"))
        #expect(rtlBar.rect[0] < 10.0)
    }

    @Test("Two sibling Trees with scroll bars scroll independently and Kit.applyHoverMotion applies to rows & guides (#2574, #1915)")
    func twoTreesWithScrollBarsScrollIndependentlyAndHoverMotion() throws {
        struct Pair { var left: TreeModel<String>; var right: TreeModel<String> }
        let kit = Kit.neutral(dark: true)

        let pairRt = Runtime(
            state: Pair(left: tallTreeModel("left", 40), right: tallTreeModel("right", 40)),
            viewport: Vec2(400, 120),
            systemDark: true
        ) { s, _ in
            row().size(400, 120)
                .child(Tree<Pair, String>(\.left, label: { $0 }).scrollBar(true).build(s, kit: kit).w(200).h(120))
                .child(Tree<Pair, String>(\.right, label: { $0 }).scrollBar(true).build(s, kit: kit).w(200).h(120))
        }
        pairRt.setSystemScrollBars(.always)
        pairRt.frame(at: 0.0)
        pairRt.frame(at: 1.0 / 60.0)
        let beforeThumbs = pairRt.elements().filter { $0.key == "thumb" && !$0.exiting }.map(\.rect)
        #expect(beforeThumbs.count == 2)
        let lx = beforeThumbs[0][0] + beforeThumbs[0][2] * 0.5
        let ly = beforeThumbs[0][1] + beforeThumbs[0][3] * 0.5
        pairRt.pointerMove(to: Vec2(lx, ly), at: 0.04)
        pairRt.pointerDown(at: Vec2(lx, ly), at: 0.04)
        pairRt.pointerMove(to: Vec2(lx, ly + 60), at: 0.06)
        pairRt.frame(at: 0.06)
        pairRt.pointerUp(at: Vec2(lx, ly + 60), at: 0.08)
        pairRt.frame(at: 0.08)
        let afterThumbs = pairRt.elements().filter { $0.key == "thumb" && !$0.exiting }.map(\.rect)
        #expect(afterThumbs[0][1] > beforeThumbs[0][1] + 20)
        #expect(abs(afterThumbs[1][1] - beforeThumbs[1][1]) < 0.5)

        // Kit.applyHoverMotion applies hover motion to tree rows and hover guides (#1915).
        var hoverKit = Kit.neutral(dark: true)
        let enterAnim = Anim<Float>.tween(duration: 0.08, easing: .easeOut)
        let exitAnim = Anim<Float>.tween(duration: 0.12, easing: .easeOut)
        hoverKit.motion.hover = (enter: enterAnim, exit: exitAnim)
        let rowEl: El<Pair> = TreeRowItem<Pair>("Item").build(
            kit: hoverKit,
            row: TreeRow(id: "i", depth: 0, expanded: nil, selected: false),
            style: TreeStyle.fromKit(hoverKit).guidesOnHover(0.6)
        )
        #expect(rowEl._cold?.hoverMotion?.0 == enterAnim)
        #expect(rowEl._cold?.hoverMotion?.1 == exitAnim)
        let treeEl = Tree<Pair, String>(\.left, label: { $0 })
            .style(TreeStyle.fromKit(hoverKit).guidesOnHover(0.6))
            .build(Pair(left: tallTreeModel("left", 2), right: tallTreeModel("right", 2)), kit: hoverKit)
        #expect(treeEl.isHoverGroup)
        #expect(treeEl._cold?.hoverMotion?.0 == enterAnim)
    }
}
