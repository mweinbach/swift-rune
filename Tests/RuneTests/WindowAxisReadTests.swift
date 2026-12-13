// crates/rune/src/runtime/cx/window_size_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Window dimension dependencies")
struct WindowAxisReadTests {
    private final class Counts {
        var views = 0
        var builds = 0
        var values: [Float] = []
    }

    @Test(arguments: [true, false])
    func retypedMemoReplaysOnlyTheAxisItUsed(width: Bool) {
        let count = Counts()
        let rt = Runtime(state: 0, viewport: Vec2(800, 700)) { _, cx in
            count.views += 1
            let child: Cx<Bool> = cx.retype()
            let leaf: El<Int> = memo("breakpoint", deps: 0) {
                count.builds += 1
                let dimension = width ? child.windowWidth() : child.windowHeight()
                count.values.append(dimension)
                return el().key(dimension < 500 ? "compact" : "full").size(20, 20)
            }
            cx.absorb(child)
            return col().sizeFull().child(leaf)
        }
        _ = rt.frame(at: 0)
        rt.update { state, _ in state += 1 }
        _ = rt.frame(at: 0.1)
        #expect(count.views == 2 && count.builds == 1)
        #expect(rt.windowReadAxes == (width ? .width : .height))
        rt.stepViewport(width ? Vec2(800, 400) : Vec2(400, 700))
        _ = rt.frame(at: 0.2)
        #expect(count.views == 2 && count.builds == 1)
        rt.setViewport(Vec2(400, 400))
        _ = rt.frame(at: 0.3)
        #expect(count.views == 3 && count.builds == 2)
        #expect(count.values == [width ? 800 : 700, 400])
        #expect(rt.element(byKey: "compact") != nil)
    }

    @Test(arguments: [true, false])
    func combinedReadsRebuildOnEitherAxis(pair: Bool) {
        let count = Counts()
        let rt = Runtime(state: (), viewport: Vec2(800, 700)) { _, cx in
            count.views += 1
            let (w, h) = pair ? cx.windowSize() : (cx.windowWidth(), cx.windowHeight())
            return el().size(w, h)
        }
        _ = rt.frame(at: 0)
        rt.stepViewport(Vec2(800, 400))
        _ = rt.frame(at: 0.1)
        rt.setViewport(Vec2(300, 400))
        _ = rt.frame(at: 0.2)
        #expect(rt.windowReadAxes == .both)
        #expect(count.views == 3)
    }

    private struct Model {
        let panel = RetainedRegion()
        let count = Counts()
        var readHeight = false
    }

    @Test func retainedSpliceAddsAndDropsHeightRead() {
        let rt = Runtime(state: Model(), viewport: Vec2(800, 700)) { model, cx in
            model.count.views += 1
            let width = cx.windowWidth()
            let panel: El<Model> = model.panel.view("panel") { state, cx in
                state.count.builds += 1
                if state.readHeight { state.count.values.append(cx.windowHeight()) }
                return el().key("body").sizeFull().bg(.white)
            }.size(200, 40)
            return col().sizeFull().child(el().w(width).h(24)).child(panel)
        }
        _ = rt.frame(at: 0)
        let count = rt.state.count
        rt.setViewport(Vec2(800, 500))
        _ = rt.frame(at: 0.1)
        #expect(count.views == 1 && count.builds == 1)
        rt.updateRetained { state, tx in
            state.readHeight = true
            tx.instant()
            state.panel.invalidate()
        }
        _ = rt.frame(at: 0.2)
        #expect(rt.windowReadAxes == .both)
        #expect(rt.retainedStats().splices == 1)
        rt.setViewport(Vec2(800, 420))
        _ = rt.frame(at: 0.3)
        #expect(count.views == 2 && count.values == [500, 420])
        rt.updateRetained { state, tx in
            state.readHeight = false
            tx.instant()
            state.panel.invalidate()
        }
        _ = rt.frame(at: 0.4)
        #expect(rt.windowReadAxes == .width)
        #expect(rt.retainedStats().splices == 2)
        rt.setViewport(Vec2(800, 380))
        _ = rt.frame(at: 0.5)
        #expect(count.views == 2 && count.builds == 4)
    }

    @Test func fittedOverlaySkipsUnreadHeightButRebuildsOnWidth() {
        let count = Counts()
        let rt = Runtime(state: (), viewport: Vec2(400, 200)) { _, cx in
            count.views += 1
            return col().child(el().key(cx.windowWidth() < 350 ? "narrow" : "wide").size(120, 48))
        }
        rt.nativeOverlay = true
        rt.setOverlaySizing(.init(mode: .fit), workArea: Vec2(1920, 1080))
        _ = rt.frame(at: 0)
        let before = rt.commitCount
        rt.setViewport(Vec2(400, 260))
        _ = rt.frame(at: 0.1)
        #expect(rt.commitCount == before)
        rt.setViewport(Vec2(300, 260))
        _ = rt.frame(at: 0.2)
        #expect(count.views == 2)
        #expect(rt.element(byKey: "narrow") != nil)
    }

    @Test func pageBandHeightChangeLeavesWidthReaderAlone() {
        let count = Counts()
        let rt = Runtime(state: (), viewport: Vec2(800, 600)) { _, cx in
            count.views += 1
            return col().w(cx.windowWidth()).child(el().wFull().h(2000))
        }
        rt.pageMode()
        rt.setPageBand(1800, view: 600)
        rt.setViewport(Vec2(800, 1800))
        _ = rt.frame(at: 0)
        rt.setPageBand(1600, view: 500)
        rt.setViewport(Vec2(800, 1600))
        _ = rt.frame(at: 0.1)
        #expect(count.views == 1)
    }
}
