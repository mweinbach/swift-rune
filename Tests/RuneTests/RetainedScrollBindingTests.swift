// crates/rune/src/runtime/commit/retained/scroll_splice_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Path-bound scrollbar and coordinated retained scroll requests")
struct RetainedScrollBindingTests {
    private final class Driver: ScrollChromeDriver {
        let track = Live(MotionRect.zero)
        let slot = Live(MotionRect.zero)
        let thumb = Live(MotionRect.zero)
        let hitWidth = Live<Float>(8)
        private var last: ScrollPos?

        func onNormalScroll(_ at: ScrollPos, scrolled: Bool, instant: Bool, now: Double) {
            last = at
            let length = max(0, at.drawn.y - 8)
            let visible = at.max.y > 0.5 && length >= 32
            let raw = min(length, max(32, length * at.drawn.y / max(1, at.drawn.y + at.max.y)))
            let top = at.max.y > 0 ? (length - raw) * min(1, max(0, at.offset.y / at.max.y)) : 0
            let height = visible ? max(0, raw - 4) : 0
            track.snap(.fromXYWH(at.drawn.x - 10, 4, 10, visible ? length : 0))
            slot.snap(.fromXYWH(2, top + 2, 6, height))
            thumb.snap(.fromXYWH(0, 0, 6, height))
        }

        func snapshotVerticalNative(now: Double) -> VerticalNativeBarSnapshot? {
            guard let at = last else { return nil }
            let spec = VerticalNativeChromeSpec(viewportSize: .init(at.drawn.x, at.drawn.y),
                maxScroll: .init(at.max.x, at.max.y), stripWidth: 10,
                thumbWidth: 6, widestWidth: 6, edgeGap: 2, inset: 4, minThumb: 32, clearBorder: 2)
            return .init(spec: spec, visible: at.max.y > 0.5 && at.drawn.y >= 40, overlay: false)
        }

        func commitPoseScroll(_ at: ScrollPos, slotLocalRect: SIMD4<Float>, thumbLocalRect: SIMD4<Float>,
                              overlay: Bool, now: Double) {
            last = at
            slot.storeQuiet(.fromXYWH(slotLocalRect.x, slotLocalRect.y, slotLocalRect.z, slotLocalRect.w))
            thumb.storeQuiet(.fromXYWH(thumbLocalRect.x, thumbLocalRect.y, thumbLocalRect.z, thumbLocalRect.w))
        }
    }

    private final class Model {
        let pane = RetainedRegion()
        let other = RetainedRegion()
        let bar = Driver()
        var count = 12
        var prepended = 0
        var views = 0
        var bindings: [String] = []
    }
    private typealias App = Runtime<Model>

    private func makeBar() -> App {
        let rt = App(state: Model(), viewport: Vec2(360, 240)) { model, _ in
            model.views += 1
            let pane: El<Model> = model.pane.view("pane") { (s: Model, _: inout Cx<Model>) in
                let driver = s.bar
                var viewport: El<Model> = col().key("vp").sizeFull().scrollY(stickBottom: false)
                for i in 0..<s.count {
                    viewport.pushChild(text("Item \(i)").key("r-\(i)").wFull().h(30).shrink(0))
                }
                viewport = viewport.bindPath { _, bind in bind.nativeScrollChrome(driver) }
                let hit: El<Model> = el().key("hit").absolute(x: 0, y: 0).size(8, 20)
                    .liveWidth(driver.hitWidth.smooth(Spring(duration: 0.25, bounce: 0)))
                return col().key("area").sizeFull().child(viewport).child(hit)
                    .bindPath { path, bind in
                        s.bindings.append(path)
                        let thumb: El<Model> = el().key("thumb").absolute(x: 0, y: 0).liveRect(driver.thumb).bg(.white)
                        let slot: El<Model> = el().key("slot").absolute(x: 0, y: 0).liveRect(driver.slot).child(thumb)
                        bind.child(el().key("track").absolute(x: 0, y: 0).liveRect(driver.track)
                            .wheelScrolls(path + "/@vp").child(slot))
                    }
            }.size(300, 200).shrink(0)
            return col().sizeFull().child(pane)
        }
        rt.setWheelGlide(false)
        return rt
    }

    private func frames(_ rt: App, _ full: App, _ count: Int) throws {
        for _ in 0..<count {
            let time = rt.currentTime + 1 / 60
            let a = rt.renderFrame(at: time), b = full.renderFrame(at: time)
            try #require(a.instances == b.instances && a.marks == b.marks)
            try #require(rt.lastElements.map(\.rect) == full.lastElements.map(\.rect))
            try #require(rt.paintKeepMismatches == 0 && full.paintKeepMismatches == 0)
        }
    }

    @Test func rebindsTheInteriorBarOnceAndPreservesItsLiveWidthAndWheelTarget() throws {
        let rt = makeBar(), full = makeBar()
        try frames(rt, full, 3)
        let first = rt.state.bar.thumb.get().height
        try #require(first > 32)
        for app in [rt, full] { app.state.bar.hitWidth.set(24) }
        try frames(rt, full, 2)
        let views = rt.state.views
        let bindings = rt.state.bindings
        rt.updateRetained { s, tx in s.count = 36; s.pane.invalidate(); tx.instant() }
        full.update { s, tx in s.count = 36; tx.instant() }
        try frames(rt, full, 1)
        #expect(rt.retainedStats().splices == 1)
        #expect(rt.retainedStats().fallbacks == 0)
        #expect(rt.state.views == views)
        #expect(rt.state.bindings.count == bindings.count + 1)
        #expect(rt.state.bindings.last == bindings.last)
        #expect(rt.state.bar.thumb.get().height < first)
        #expect(rt.state.bar.thumb.get() == full.state.bar.thumb.get())
        try #require(rt.lastElements.filter { $0.key == "track" }.count == 1)
        let width = try #require(rt.element(byKey: "hit")?.rect[2])
        #expect(width > 8 && width < 24)
        for app in [rt, full] {
            app.wheel(WheelEvent(dy: -180), at: Vec2(295, 100), now: app.currentTime)
        }
        try frames(rt, full, 6)
        #expect(rt.scrollOffset(forKey: "vp").y > 50)
        #expect(rt.state.bar.slot.get() == full.state.bar.slot.get())
    }

    @Test func pathBindingCannotIntroduceAnUnplannedVirtualWindow() {
        let rt = App(state: Model(), viewport: Vec2(320, 200)) { model, _ in
            model.views += 1
            return model.pane.view("pane") { (s: Model, _: inout Cx<Model>) in
                col().sizeFull().scrollY(stickBottom: false).bindPath { _, bind in
                    if s.count > 12 {
                        let rows: El<Model> = col().key("late").wFull().growth()
                            .virtualRows(s.count, 20, key: { _, i in "r-\(i)" }) { _, _ in el().wFull().h(20) }
                        bind.child(rows)
                    }
                }
            }.size(320, 200)
        }
        _ = rt.frame(at: 0)
        rt.updateRetained { s, tx in s.count = 100; tx.instant(); s.pane.invalidate() }
        _ = rt.frame(at: 0.1)
        #expect(rt.retainedStats().splices == 0)
        #expect(rt.retainedStats().lastFallback == .unsupportedSubtree)
        #expect(rt.state.views == 2)
        #expect(rt.activeVirtualPaths.count == 1)
    }

    private func makeBoth() -> App {
        let rt = App(state: Model(), viewport: Vec2(500, 220)) { model, _ in
            model.views += 1
            let anchored: El<Model> = model.pane.view("anchored") { (s: Model, _: inout Cx<Model>) in
                var vp: El<Model> = col().key("a").sizeFull().scrollY(stickBottom: false).scrollAnchor()
                for i in 0..<s.prepended {
                    vp.pushChild(el().key("pre-\(i)").wFull().h(30).shrink(0).bg(.black))
                }
                for i in 0..<24 {
                    let height: Float = i == 2 && s.prepended > 0 ? 90 : 30
                    vp.pushChild(el().key("a-\(i)").wFull().h(height).shrink(0).bg(.black))
                }
                return vp
            }.size(240, 200).shrink(0)
            let growing: El<Model> = model.other.view("growing") { (s: Model, _: inout Cx<Model>) in
                var stack: El<Model> = col().key("stack").wFull().growth()
                for i in 0..<s.count {
                    stack.pushChild(el().key("g-\(i)").wFull().h(34).bg(.black).child(text("Message \(i)")))
                }
                return col().key("g").sizeFull().scrollY(stickBottom: true).child(stack)
            }.size(240, 200).shrink(0)
            return row().sizeFull().gap(10).child(anchored).child(growing)
        }
        rt.setPaintKeepStrict(true)
        return rt
    }

    @Test func coordinatingAnchorsGrowthKeepsAndRevealsDoesNotRerunTheOuterView() throws {
        let rt = makeBoth(), full = makeBoth()
        try frames(rt, full, 2)
        for app in [rt, full] {
            app.update { _, tx in tx.scrollToInstant("a", x: 0, y: 240) }
        }
        try frames(rt, full, 3)
        let views = rt.state.views
        let y = try #require(rt.element(byKey: "a-8")?.rect[1])
        rt.updateRetained { s, _ in s.prepended = 4; s.count = 15; s.pane.invalidate(); s.other.invalidate() }
        full.update { s, _ in s.prepended = 4; s.count = 15 }
        try frames(rt, full, 20)
        #expect(rt.retainedStats().splices == 1 && rt.retainedStats().regionsRebuilt == 2)
        #expect(abs(try #require(rt.element(byKey: "a-8")?.rect[1]) - y) < 0.5)
        #expect(rt.scrollPinned(forKey: "g") == true)
        #expect(abs(rt.scrollMax64(forKey: "g").y - Double(rt.scrollOffset(forKey: "g").y)) < 0.5)
        let kept = try #require(rt.element(byKey: "a-10")?.rect[1])
        rt.updateRetained { s, tx in s.prepended = 6; tx.keepOnScreen("a-10"); s.pane.invalidate() }
        full.update { s, tx in s.prepended = 6; tx.keepOnScreen("a-10") }
        try frames(rt, full, 8)
        #expect(rt.retainedStats().splices == 2)
        #expect(abs(try #require(rt.element(byKey: "a-10")?.rect[1]) - kept) < 0.5)
        rt.updateRetained { s, tx in tx.scrollIntoView("a-23"); s.pane.invalidate() }
        full.update { _, tx in tx.scrollIntoView("a-23") }
        try frames(rt, full, 45)
        let revealed = try #require(rt.element(byKey: "a-23")?.rect)
        #expect(revealed[1] >= -0.5 && revealed[1] + revealed[3] <= 200.5)
        #expect(rt.retainedStats().splices == 3 && rt.retainedStats().fallbacks == 0)
        #expect(rt.state.views == views)
    }
}
