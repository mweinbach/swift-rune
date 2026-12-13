import Testing
@testable import Rune

@MainActor
@Suite("Virtual selection changes reveal unmounted rows")
struct VirtualSelectedRowTests {
    private struct App {
        var selected: Int?
        var second: Int?
        var armed = false
    }

    private final class Driver {
        let rt: Runtime<App>
        var now: Double = 0

        init(selected: Int? = nil, eager: Bool = false, columns: Int = 1) {
            rt = Runtime(state: App(selected: selected), viewport: Vec2(200 * Float(columns), 120)) { app, _ in
                var root: El<App> = row().sizeFull()
                for column in 0..<columns {
                    let active = column == 0 ? app.selected : app.second
                    let selected = active.map { "r\($0)" }
                    var list: El<App> = col().key("rows").wFull().instantChanges()
                        .virtualOverscan(0).revealSelected()
                    if eager {
                        list = list.virtualize(20)
                        for i in 0..<100 {
                            list = list.child(el().key("r\(i)").wFull().h(20).focusSelected(active == i))
                        }
                    } else {
                        list = list.virtualSelectedRow(selected)
                            .virtualRows(count: 100, estimatedRowHeight: 20, key: { _, i in "r\(i)" }) { _, i in
                                el().wFull().h(20).onHoverChange { state, inside, _ in
                                    if state.armed && i == 0 && inside { state.selected = 80 }
                                }
                            }
                            .virtualRowHeights { _, _ in 20 }
                    }
                    let viewport: El<App> = col().key("scroll-\(column)").size(200, 120)
                        .scrollY().child(list)
                    root = root.child(viewport)
                }
                return root
            }
            frame()
        }

        func frame() {
            now += 1 / 60
            rt.frame(at: now)
        }

        func update(_ action: (inout App, inout Tx) -> Void) {
            rt.update(at: now) { app, tx in action(&app, &tx) }
            frame()
            rt.settleAll()
            frame()
        }

        func visible(_ row: Int, in column: Int = 0) -> Bool {
            rt.elements().contains {
                $0.key == "r\(row)" && !$0.exiting && $0.visible[3] >= 19.99
                    && abs($0.rect[0] - Float(column * 200)) < 0.01
            }
        }
    }

    @Test func explicitNilResetsTheSelectionAndManualScrollStaysPut() {
        let d = Driver(selected: 80)
        #expect(d.visible(80))
        d.update { _, tx in tx.scrollTo("scroll-0", offset: .zero, animated: false) }
        #expect(d.visible(0) == true)
        d.update { app, _ in app.armed = false }
        #expect(d.visible(0) == true)
        d.update { app, _ in app.selected = nil }
        d.update { app, _ in app.selected = 80 }
        #expect(d.visible(80))
        d.update { app, _ in app.selected = 0 }
        #expect(d.visible(0) == true)
    }

    @Test func eagerRowsRevealByFocusSelected() {
        let d = Driver(eager: true)
        #expect(d.visible(0) == true)
        d.update { app, _ in app.selected = 91 }
        #expect(d.visible(91))
    }

    @Test func identicalKeysInOtherListsDoNotMove() {
        let d = Driver(columns: 2)
        d.update { app, _ in app.second = 90 }
        #expect(d.visible(0, in: 0))
        #expect(d.visible(90, in: 1))
        d.update { app, _ in app.selected = 45 }
        #expect(d.visible(45, in: 0))
        #expect(d.visible(90, in: 1))
    }

    @Test func hoverCommitDoesNotSeekButKeyboardChangeDoes() {
        let d = Driver(selected: 0)
        d.update { app, _ in app.armed = true }
        d.rt.pointerMove(to: Vec2(12, 10), at: d.now)
        d.frame()
        #expect(d.rt.state.selected == 80)
        #expect(d.visible(0) == true)
        #expect(d.visible(80) == false)
        d.update { app, _ in app.selected = 90 }
        #expect(d.visible(90))
    }
}

extension VirtualSelectedRowTests {
    @Test func fittedVirtualMenuRemountsWhileScrollingButRebuildsOnResize() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 200)) { _, _ in
            let list: El<Void> = col().key("rows").wFull().virtualOverscan(0)
                .virtualRows(500, 20, key: { _, i in "row\(i)" }) { _, _ in
                    el().wFull().h(20)
                }
                .virtualRowHeights { _, _ in 20 }
            return col().sizeFull()
                .child(el().key("target").absolute(x: 8, y: 8).size(40, 24))
                .child(col().key("menu").size(160, 120).scrollY()
                    .anchoredFit("target", side: .bottom, align: .start, gap: 4)
                    .child(list))
        }
        rt.frame(at: 0)
        rt.settleAll()
        rt.frame(at: 1)
        let bounds = try #require(rt.element(byKey: "menu")?.rect)
        let before = rt.stats
        rt.wheel(WheelEvent(dx: 0, dy: -400), at: Vec2(bounds[0] + 40, bounds[1] + 40), now: 1)
        rt.frame(at: 1.01)
        #expect(rt.stats.remounts > before.remounts)
        #expect(rt.stats.rebuilds == before.rebuilds)
        #expect(rt.element(byKey: "menu")?.rect == bounds)
        #expect(rt.element(byKey: "row20")?.visible[3] == 20)
        rt.setViewport(Vec2(130, 160), pixelScale: 1)
        #expect(rt.nextCommitKind() == .rebuild)
        rt.frame(at: 1.02)
        #expect(rt.stats.rebuilds > before.rebuilds)
        let resized = try #require(rt.element(byKey: "menu")?.rect)
        #expect(resized[2] < bounds[2])
    }
}
