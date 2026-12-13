import Testing
@testable import Rune
@testable import RuneKit

@MainActor
struct SidebarBodyTests {
    private let k = Kit.neutral(dark: true)
    private struct Files { var tree: TreeModel<String> }

    private func info<T>(_ rt: Runtime<T>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)")
    }

    @Test func boundedTreeOwnsTheOnlyViewport() throws {
        var model = TreeModel<String>(key: "files")
        for i in 0..<300 { model.insert(parent: nil, id: "row-\(i)", data: "File \(i)") }
        let kit = k
        let rt = Runtime(state: Files(tree: model), viewport: Vec2(280, 420)) { state, _ in
            let tree = Tree<Files, String>(\.tree, label: { $0 }).name("Files")
            return Sidebar<Files>().label("Ignored")
                .inset(14).headerGap(6).headerPadding(top: 4, bottom: 10)
                .header(el().key("h1").wFull().h(24))
                .header(el().key("h2").wFull().h(20))
                .footer(el().key("f1").wFull().h(22))
                .body(tree.build(state, kit: kit))
                .build(kit)
        }
        for n in 0..<6 {
            _ = rt.frame(at: Double(n) / 60)
            let body = try info(rt, "sidebar-body")
            #expect(try info(rt, "sidebar-header").rect == [0, 0, 280, 64])
            #expect(try info(rt, "h1").rect == [14, 4, 252, 24])
            #expect(try info(rt, "h2").rect == [14, 34, 252, 20])
            #expect(body.rect == [0, 64, 280, 318])
            #expect(!body.focusable && body.scrollAxes == [false, false])
            #expect(try info(rt, "files").label == "Files")
            #expect(try info(rt, "files").rect == body.rect)
            #expect(try info(rt, "files-viewport").rect == body.rect)
            #expect(try info(rt, "files-viewport").scrollAxes == [false, true])
            #expect(try info(rt, "f1").rect == [14, 390, 252, 22])
            #expect(!rt.elements().contains { $0.key == "sidebar-scroll" || $0.key == "sidebar-list" || $0.key == "row-299" })
        }
        rt.wheel(WheelEvent(dy: -500), at: Vec2(100, 120), now: 0.2)
        _ = rt.frame(at: 0.21)
        #expect(try info(rt, "files-viewport").scrolled[1] > 0)
    }

    @Test func customTreeInASplitPane() throws {
        struct Workspace {
            var pane = PaneState(width: 240)
            var tree = TreeModel<String>(key: "workspace-files")
        }
        var app = Workspace()
        for i in 0..<80 { app.tree.insert(parent: nil, id: "item-\(i)", data: "File \(i)") }
        let kit = k
        let rt = Runtime(state: app, viewport: Vec2(800, 500), pixelScale: 1) { state, _ in
            let tree = Tree<Workspace, String>(\.tree, label: { $0 }).name("Files")
            let side = Sidebar<Workspace>().header(el().wFull().h(28))
                .body(tree.build(state, kit: kit)).footer(el().wFull().h(24)).build(kit)
            return SplitView<Workspace> { _ in col().key("main") }
                .sidebar(\.pane, current: state.pane) { _ in side }
                .build(state, kit: kit)
        }
        for i in 0..<3 { _ = rt.frame(at: Double(i) / 60) }
        let body = try info(rt, "sidebar-body")
        #expect(body.rect[3] > 300 && body.rect[3] < 500)
        #expect(try info(rt, "workspace-files").rect == body.rect)
        #expect(try info(rt, "workspace-files-viewport").rect == body.rect)
        let mounted = rt.elements().filter { !$0.exiting && $0.role == .treeItem }
        #expect(!mounted.isEmpty && mounted.count < 80)
        #expect(!rt.elements().contains { $0.key == "sidebar-scroll" || $0.key == "sidebar-list" })
    }

    @Test func unboundedPaneUsesSharedDragAndCancel() {
        var pane = PaneState(width: 240).range(160, .infinity)
        pane.pressGrip(at: Vec2(240, 100))
        let widened = pane.dragGrip(at: Vec2(1240, 100), travel: 1000)
        #expect(widened)
        #expect(pane.width == 1240)
        let clamped = pane.dragGrip(at: Vec2(100, 100), travel: -140)
        #expect(clamped)
        #expect(pane.width == 160 && pane.isOpen)
        pane.releaseGrip(cancelled: true)
        #expect(pane.width == 240 && pane.isOpen && !pane.isResizing)
        pane.pressGrip(at: Vec2(240, 100))
        let collapsed = pane.dragGrip(at: Vec2(440, 100), travel: 200, direction: .reversed)
        #expect(collapsed)
        #expect(!pane.isOpen)
        pane.cancelResize()
        #expect(pane.width == 240 && pane.isOpen)
    }

    @Test func customColumnOwnsItsInsets() throws {
        let kit = k
        let rt = Runtime(state: 0, viewport: Vec2(260, 300)) { _, _ in
            Sidebar<Int>().inset(42)
                .body(col().key("stack").px(12)
                    .child(el().key("toolbar").wFull().h(32))
                    .child(el().key("rest").wFull().grow(1)))
                .build(kit)
        }
        _ = rt.frame(at: 0)
        #expect(try info(rt, "stack").rect == [0, 0, 260, 300])
        #expect(try info(rt, "toolbar").rect == [12, 0, 236, 32])
        #expect(try info(rt, "rest").rect == [12, 32, 236, 268])
    }

    @Test func lastBodyChoiceReplacesEarlierModes() throws {
        let kit = k
        for mode in 0..<5 {
            let rt = Runtime(state: mode, viewport: Vec2(200, 120)) { mode, _ in
                let custom: El<Int> = el().key("own")
                let item: El<Int> = el().key("item").h(24)
                let section = SidebarSection<Int>("Recent").key("recent").row(item)
                let side = Sidebar<Int>().label("Files")
                switch mode {
                case 0: return side.section(section).body(custom).build(kit)
                case 1: return side.body(custom).section(section).build(kit)
                case 2: return side.body(custom).child(item).build(kit)
                case 3: return side.body(custom)
                    .virtualRows(count: 100, key: { _, n in "v-\(n)" }) { _, n in el().key("v-\(n)").h(28) }
                    .build(kit)
                default: return side.virtualRows(count: 4, key: { _, n in "v-\(n)" }) { _, _ in item }
                    .body(custom).build(kit)
                }
            }
            _ = rt.frame(at: 0)
            let keys = Set(rt.elements().compactMap(\.key))
            let own = mode == 0 || mode == 4
            #expect(keys.contains("sidebar-body") == own && keys.contains("own") == own)
            #expect(keys.contains("sidebar-list") != own && keys.contains("sidebar-scroll") != own)
            #expect(keys.contains("item") == (mode == 1 || mode == 2))
            #expect(keys.contains("v-0") == (mode == 3))
            #expect(!keys.contains("v-99"))
        }
    }

    @Test func headersPinAndHandOffTheirFade() throws {
        let kit = k
        let green = Color.hex("#00ff00")!
        let rt = Runtime(state: 0, viewport: Vec2(240, 320), pixelScale: 1) { _, _ in
            let first = (0..<24).map { n in
                SidebarRow<Int>("First \(n)").key("first-\(n)").trailing(el().size(12, 12).bg(green)).build(kit)
            }
            let second = (0..<24).map { n in
                SidebarRow<Int>("Second \(n)").key("second-\(n)").build(kit)
            }
            return Sidebar<Int>().label("Sections")
                .header(el().key("top-chrome").wFull().h(24))
                .section(SidebarSection("First").key("s1").rows(first))
                .section(SidebarSection("Second").key("s2").rows(second))
                .build(kit)
        }
        _ = rt.frame(at: 0)
        let top = try info(rt, "sidebar-scroll").rect[1]
        let first = try info(rt, "s1-header")
        let next = try info(rt, "s2-header").rect[1] - top
        #expect(first.stuck == 0 && first.rect[1] == top)
        #expect(try info(rt, "first-0").rect[1] == top + 30)
        rt.update(at: 0.1) { _, tx in tx.scrollToInstant("sidebar-scroll", x: 0, y: 300) }
        let rendered = rt.renderFrame(at: 0.1)
        let pinned = try info(rt, "s1-header")
        #expect(pinned.stuck > 0 && pinned.rect[1] == top)
        let markers = rendered.instances.filter { $0.fill.x == 0 && $0.fill.y > 0.9 && $0.fill.z == 0 }
        #expect(!markers.isEmpty)
        for mark in markers {
            #expect(mark.clip.y >= top + pinned.rect[3] - 0.5)
            #expect(unpackFade(mark.fade).width.y > 0)
        }
        rt.update(at: 0.2) { _, tx in tx.scrollToInstant("sidebar-scroll", x: 0, y: next - 14) }
        _ = rt.frame(at: 0.2)
        let incoming = try info(rt, "s2-header")
        let pushed = try info(rt, "s1-header")
        #expect(incoming.stuck == 0 && incoming.rect[1] == top + 14)
        #expect(pushed.rect[1] + pushed.rect[3] == incoming.rect[1])
        rt.update(at: 0.3) { _, tx in tx.scrollToInstant("sidebar-scroll", x: 0, y: next + 300) }
        _ = rt.frame(at: 0.3)
        let current = try info(rt, "s2-header")
        #expect(current.stuck > 0 && current.rect[1] == top)
        #expect(try info(rt, "s1-header").rect[1] + 28 <= top)
    }

    @Test func emptyCollapsedUnnamedAndPlainLists() throws {
        let kit = k
        let red = Color.hex("#ff0000")!
        let rt = Runtime(state: 0, viewport: Vec2(240, 220), pixelScale: 1) { state, _ in
            let rows = (0..<25).map { i in
                SidebarRow<Int>("Row \(i)").key("r-\(i)").trailing(el().size(10, 10).bg(red)).build(kit)
            }
            var sidebar = Sidebar<Int>()
            if state == 0 {
                sidebar = sidebar.section(SidebarSection("Empty").key("empty"))
                    .section(SidebarSection("Collapsed").key("collapsed").collapsed().row(el().key("hidden")))
                    .section(SidebarSection("").key("unnamed").rows(rows))
            } else {
                for item in rows { sidebar = sidebar.child(item) }
            }
            return sidebar.build(kit)
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.1) { _, tx in tx.scrollToInstant("sidebar-scroll", x: 0, y: 120) }
        _ = rt.frame(at: 0.1)
        #expect(try info(rt, "empty-header").stuck == 0)
        #expect(try info(rt, "collapsed-header").stuck == 0)
        #expect(try info(rt, "unnamed-header").stuck > 0)
        #expect(!rt.elements().contains { $0.key == "hidden" })
        for (n, y): (Double, Float) in [(0.2, 0), (0.3, 150)] {
            rt.update(at: n) { state, tx in state = 1; tx.scrollToInstant("sidebar-scroll", x: 0, y: y) }
            let frame = rt.renderFrame(at: n)
            let marker = try #require(frame.instances.first { $0.fill.x > 0.9 && $0.fill.y == 0 && $0.fill.z == 0 })
            let fade = unpackFade(marker.fade).width
            #expect(fade.y == (y == 0 ? 0 : 28))
            #expect(fade.w == 16)
        }
    }

    @Test func rowMetadataScaleAndHoverClose() throws {
        let kit = k.withTextScale(1.5)
        let rt = Runtime(state: 0, viewport: Vec2(420, 110)) { _, _ in
            col().wFull()
                .child(SidebarRow<Int>("Current").key("row").depth(1)
                    .subtitle("Draft").detail("5m").badge("A").status(.unread)
                    .icon(kit.glyph.copy).selected().onSelect { state, _ in state += 1 }
                    .onClose { state, _ in state += 10 }.build(kit))
        }
        _ = rt.frame(at: 0)
        let row = try info(rt, "row")
        #expect(row.rect[3] == 60)
        #expect(row.label == "Current, Draft")
        #expect(row.a11yDescription == "5m, A, " + RuneLabels.shared.label(for: .unread))
        #expect(try info(rt, "row-badge").rect[3] == 24)
        #expect(try info(rt, "row-icon").rect[2] == 24)
        #expect(try info(rt, "row-status-mark").opacity == 1)
        #expect(try info(rt, "row-close").opacity == 0)
        rt.pointerMove(to: Vec2(50, 30), at: 0.1)
        _ = rt.frame(at: 0.11)
        _ = rt.frame(at: 0.6)
        let close = try info(rt, "row-close")
        #expect(close.opacity == 1)
        #expect(try info(rt, "row-status-mark").opacity == 0)
        let point = Vec2(close.rect[0] + close.rect[2] * 0.5, close.rect[1] + close.rect[3] * 0.5)
        rt.pointerDown(at: point, at: 0.65)
        rt.pointerUp(at: point, at: 0.66)
        #expect(rt.state == 10)
    }
}
