import Testing
@testable import Rune

@Suite("Live layout and scroll notifications", .serialized)
struct LiveLayoutObserverTests {
    private final class App {
        var insert = false
        var views = 0
        let pane = Live<Float>(120)
        let indicator = Live<Float>(20)
        let header = Live<Float>(60)
        let height = Live<Float>(80)
    }

    private typealias View = El<App>

    @Test func layoutReadSchedulesTheFollowupView() {
        let rt = Runtime(state: App(), viewport: Vec2(420, 100), pixelScale: 1) { s, cx in
            s.views += 1
            let width = Int((cx.layoutSize("pane")?[0] ?? 0).rounded())
            return row().sizeFull().child(el().key("pane").w(120).hFull().liveWidth(s.pane))
                .child(text("w=\(width)").key("readout"))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        #expect(rt.element(byKey: "readout")?.text == "w=120")
        rt.state.pane.set(245)
        _ = rt.frame(at: 0.02)
        #expect(rt.isAnimating || rt.needsCommit || rt.element(byKey: "readout")?.text == "w=245")
        _ = rt.frame(at: 0.03)
        #expect(rt.element(byKey: "readout")?.text == "w=245")
        #expect(rt.element(byKey: "pane")?.rect[2] == 245)
    }

    @Test func dimensionsPublishedByScrollLandInTheSameFrameAndClamp() throws {
        let rt = Runtime(state: App(), viewport: Vec2(320, 132), pixelScale: 1) { s, _ in
            s.views += 1
            var content: View = col().wFull().shrink(0)
                .child(el().key("header").wFull().h(60).liveHeight(s.header).shrink(0))
            for i in 0..<10 {
                content = content.child(el().key("row-\(i)").wFull().h(30).shrink(0))
            }
            let scroller: View = col().key("scroll").size(320, 120).scroll(stickBottom: false)
                .onScrollOffset { position in
                    s.header.set(position.offset.y > 40 ? 0 : 60)
                    // After the explicit reorder the app takes over this
                    // indicator. Swift also notifies newly installed handlers.
                    if !s.insert { s.indicator.set(20 + position.offset.y) }
                }.child(content)
            var bar: View = row().wFull().h(12)
            if s.insert { bar = bar.child(el().key("extra").size(40, 12)) }
            return col().sizeFull()
                .child(bar.child(el().key("indicator").size(20, 12).liveWidth(s.indicator)))
                .child(scroller)
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.scrollMaxF64(forKey: "scroll"))
        #expect(abs(first.y - 240) < 0.01)
        rt.update(at: 0.01) { _, tx in tx.scrollToY("scroll", 240) }
        _ = rt.frame(at: 0.02)
        #expect(rt.element(byKey: "header")?.rect[3] == 0)
        #expect(rt.element(byKey: "indicator")?.rect[2] == 260)
        #expect(rt.isAnimating || rt.needsCommit)
        _ = rt.frame(at: 0.04)
        let after = try #require(rt.scrollMaxF64(forKey: "scroll"))
        #expect(abs(after.y - 180) < 0.01)
        #expect(abs(rt.scrollOffset(forKey: "scroll").y - 180) < 0.01)
        _ = rt.frame(at: 0.06)
        #expect(rt.element(byKey: "indicator")?.rect[2] == 200)
        #expect(!rt.isAnimating)
        rt.state.indicator.set(185)
        rt.rest()
        rt.update(at: 0.07) { app, tx in app.insert = true; tx.instant() }
        _ = rt.frame(at: 0.08)
        #expect(rt.element(byKey: "extra")?.rect[2] == 40)
        #expect(rt.element(byKey: "indicator")?.rect[2] == 185)
    }

    @Test func jumpingBeyondOverscanLandsTheNewWindowBeforePainting() throws {
        let app = App()
        app.height.set(220)
        let rt = Runtime(state: app, viewport: Vec2(560, 820), pixelScale: 1) { s, _ in
            s.views += 1
            let list: View = col().key("vlist").wFull().gap(4).growth(.default)
                .virtualRows(120, 36, key: { _, i in "vr_\(i)" }) { _, i in
                    col().wFull().p(4).bg(.black)
                        .child(text("Timeline item \(i), detailed text that wraps cleanly as the divider narrows.")
                            .wrap(.wrap).wFull().font(TextStyle(size: 13)).color(.white))
                }
            return row().sizeFull()
                .child(el().key("side").w(120).hFull().liveWidth(s.pane))
                .child(col().key("vp").grow(1).minW(0).h(220).liveHeight(s.height)
                    .scroll(stickBottom: false).child(list))
        }
        var clock = 0.0
        func settle() {
            for _ in 0..<180 {
                clock += 1.0 / 60
                _ = rt.frame(at: clock)
                if !rt.isAnimating && !rt.needsCommit { return }
            }
            Issue.record("virtual viewport failed to settle")
        }
        settle()
        rt.update(at: clock) { _, tx in tx.scrollToY("vp", 600) }
        settle()
        let builds = app.views
        for w: Float in [160, 210, 260, 300, 220, 140] {
            app.pane.set(w)
            clock += 1.0 / 165
            _ = rt.frame(at: clock)
            #expect(rt.element(byKey: "side")?.rect[2] == w)
        }
        let commits = rt.commitCount
        let oldWindow = try #require(rt.virtualLists.values.first).lastMountedRange
        app.height.set(760)
        clock += 1.0 / 165
        _ = rt.frame(at: clock)
        #expect(rt.commitCount > commits)
        #expect(app.views == builds)
        #expect(rt.element(byKey: "vp")?.rect[3] == 760)
        let newWindow = try #require(rt.virtualLists.values.first).lastMountedRange
        #expect(newWindow.upperBound > oldWindow.upperBound)
        let offset = try #require(rt.scrollOffsetF64(forKey: "vp"))
        #expect(offset.y > 0)
        #expect(offset.y < (rt.scrollMaxF64(forKey: "vp")?.y ?? 0))
    }

    @Test func smoothedVirtualViewportRemountsWithoutAnUncoveredFrame() throws {
        let rt = Runtime(state: App(), viewport: Vec2(300, 800), pixelScale: 1) { s, _ in
            s.views += 1
            let list: View = col().key("list").wFull().growth(.default)
                .virtualRows(120, 24, key: { _, i in "v-\(i)" }) { _, i in
                    row().wFull().h(24).child(text("R\(i)"))
                }
            return col().sizeFull()
                .child(col().key("pane").wFull().h(80).liveHeight(s.height.smooth(.smooth(duration: 0.08)))
                    .scroll(stickBottom: false).child(list))
        }
        rt.setSystemReducedMotion(false)
        _ = rt.frame(at: 0)
        var clock = 0.0
        for _ in 1...60 where rt.isAnimating {
            clock += 1.0 / 60
            _ = rt.frame(at: clock)
        }
        let start = rt.state.views
        rt.state.height.set(760)
        var previousHeight: Float = 80
        for i in 1...30 {
            clock += 1.0 / 60
            _ = rt.frame(at: clock)
            let height = try #require(rt.element(byKey: "pane")?.rect[3])
            let window = try #require(rt.virtualLists.values.first)
            let coverage = Float(window.lastMountedRange.upperBound) * 24
            #expect(coverage + 0.01 >= height, "step \(i), covered \(coverage) of \(height)")
            #expect(height >= previousHeight - 0.1)
            previousHeight = height
        }
        #expect(rt.element(byKey: "v-25") != nil)
        #expect(abs(previousHeight - 760) < 0.1, "height at rest \(previousHeight)")
        #expect(rt.state.views == start)
    }
}
