import Rune
@testable import RuneKit
import Testing

@MainActor
@Suite("Fading horizontal overflow buttons")
struct ScrollOverflowTests {
    private final class Mount {
        let rt: Runtime<[Int]>
        var time = 0.0
        private let views: Counter
        var count: Int { views.count }
        var offset: Float { rt.scrollOffset(forKey: "strip").x }

        private final class Counter { var count = 0 }

        init(_ count: Int = 10, reduced: Bool = false, kit: Kit = .neutral(dark: true)) {
            let views = Counter()
            self.views = views
            rt = Runtime(state: [], viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
                views.count += 1
                let cells: [El<[Int]>] = (0..<count).map { i in
                    el().key("item\(i)").size(100, 28).onPress { $0.append(i) }
                }
                let viewport = row().scrollX().child(row().key("list").children(cells))
                return col().size(300, 100).child(ScrollOverflow("strip", viewport).build(kit).size(300, 28))
            }
            rt.setSystemReducedMotion(reduced)
            settle()
        }

        func step() -> Double { time += 1 / 60.0; return time }
        func settle() { for _ in 0..<90 { _ = rt.frame(at: step()) } }
        func opacity(_ key: String) -> Float { rt.presented("overflow-\(key)")?.opacity ?? -1 }
        func press(_ key: String) throws {
            let rect = try #require(rt.presented("overflow-\(key)")?.rect)
            let center = Vec2(rect[0] + rect[2] * 0.5, rect[1] + rect[3] * 0.5)
            let now = step()
            rt.pointerDown(at: center, at: now)
            rt.pointerUp(at: center, at: now)
            _ = rt.frame(at: step())
        }
    }

    @Test func hiddenEdgesAllowClickThrough() throws {
        let app = Mount(2)
        #expect(app.opacity("start") == 0)
        #expect(app.opacity("end") == 0)
        try app.press("start")
        #expect(app.rt.state == [0])
        #expect(app.offset == 0)
    }

    @Test func edgeVisibilityAndPageLimits() throws {
        let app = Mount()
        #expect(app.opacity("start") == 0)
        #expect(app.opacity("end") > 0.99)
        #expect(app.rt.element(byKey: "overflow-start")?.focusable == false)
        #expect(app.rt.element(byKey: "overflow-end")?.focusable == false)
        let tree = app.rt.accessibilityJSON(pretty: false)
        #expect(!tree.contains("overflow-start"))
        #expect(!tree.contains("overflow-end"))
        app.rt.checkLiveOnly(false)
        let before = app.count
        try app.press("end")
        #expect(app.offset < 244)
        app.settle()
        #expect(abs(app.offset - 244) < 0.5)
        #expect(app.opacity("start") > 0.99)
        #expect(app.opacity("end") > 0.99)
        try app.press("start")
        app.settle()
        #expect(app.offset == 0)
        for _ in 0..<3 {
            try app.press("end")
            app.settle()
        }
        #expect(app.offset == 700)
        #expect(app.opacity("start") > 0.99)
        #expect(app.opacity("end") == 0)
        #expect(app.rt.state.isEmpty)
        #expect(app.count == before)
        #expect(app.rt.liveOnlyWarnings.isEmpty)
    }

    @Test func rapidPagingAccumulatesAndForgetsSettledAim() throws {
        let app = Mount()
        try app.press("end")
        try app.press("end")
        app.settle()
        #expect(abs(app.offset - 488) < 0.5)
        app.rt.update(at: app.step()) { _, tx in tx.scrollToInstant("strip", x: 0, y: 0) }
        app.settle()
        #expect(app.offset == 0)
        try app.press("end")
        app.settle()
        #expect(abs(app.offset - 244) < 0.5)
        let reduced = Mount(reduced: true)
        try reduced.press("end")
        #expect(abs(reduced.offset - 244) < 0.5)
    }

    @Test func highContrastAndScaledButtons() throws {
        let kit = Kit.neutral(dark: true)
        let base = OverflowLook(kit, fill: nil)
        #expect(!base.solid)
        #expect(base.ink == kit.c.iconBase)
        let hc = kit.increasedContrast().withTextScale(1.5)
        let solid = OverflowLook(hc, fill: nil)
        #expect(solid.solid)
        #expect(solid.ink == hc.c.textStrong)
        #expect(solid.border == hc.c.borderStrong)
        let app = Mount(kit: hc)
        let rect = try #require(app.rt.presented("overflow-end")?.rect)
        #expect(rect[2] == 42)
        try app.press("end")
        app.settle()
        #expect(abs(app.offset - 216) < 0.5)
    }

    @Test func tabScrollHandlesOutliveStaleEntriesButCacheIsBounded() {
        final class Handle {}
        func view(_ key: String) -> Handle {
            OverflowViews.kept(key, limit: TabAutoScroll.kept, make: Handle.init)
        }
        let live = view("live")
        final class Probe { weak var entry: Handle? }
        let stale = Probe()
        stale.entry = view("past")
        #expect(stale.entry != nil)
        for index in 0..<TabAutoScroll.kept { _ = view("stale-\(index)") }
        #expect(stale.entry == nil)
        #expect(view("live") === live)
        // Fill a fresh map with active handles. No entry can be pruned.
        final class Held {}
        func retained(_ key: String) -> Held {
            OverflowViews.kept(key, limit: TabAutoScroll.kept, make: Held.init)
        }
        let held = (0..<TabAutoScroll.kept).map { retained("held-\($0)") }
        let overflow = retained("overflow")
        #expect(retained("overflow") === overflow)
        #expect(retained("held-0") !== held[0])
    }
}
