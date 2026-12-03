import Foundation
import Testing
@testable import Rune

/// `runtime/cx/window_size_tests.rs` (`61151c174`): `Cx.windowSize` reports the size the commit
/// lays out into on the first pass, rebuilds views and memos that read it when the window
/// resizes, and leaves views that don't on the fast resize relayout.
@Suite("Sync3355RuntimeToolingWindowSizeTests", .serialized)
struct Sync3355RuntimeToolingWindowSizeTests {
    private final class Counts: @unchecked Sendable {
        var seen: (Float, Float) = (0, 0)
        var views = 0
        var responsiveBuilds = 0
        var staticBuilds = 0
    }

    private func hasLiveKey<S>(_ rt: Runtime<S>, _ key: String) -> Bool {
        rt.elements().contains { !$0.exiting && $0.key == key }
    }

    @Test("first frame reports the exact initial size and a resize rebuilds immediately")
    func firstFrameReportsExactInitialSizeAndResizeRebuildsImmediately() {
        let c = Counts()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 870), pixelScale: 1.0) { _, cx in
            c.views += 1
            let size = cx.windowSize()
            c.seen = size
            var r: El<Int> = row().key("root").wFull().hFull()
                .child(el().key("left-pane").w(200).hFull())
                .child(el().key("stage").grow(1).hFull())
            if size.0 < 600 {
                r = r.child(text("collapsed").key("collapsed-note"))
            } else {
                r = r.child(el().key("right-pane").w(200).hFull())
            }
            return r
        }
        _ = rt.frame(at: 0.0)
        #expect(c.views == 1, "initial frame builds once")
        #expect(c.seen == (800, 870))
        #expect(hasLiveKey(rt, "right-pane"))
        #expect(!hasLiveKey(rt, "collapsed-note"))

        // The very first post-resize frame renders the narrow layout: no stale-width frame.
        rt.setViewport(Vec2(400, 870), pixelScale: 1.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.views == 2, "resize rebuilds a view that read Cx.windowSize")
        #expect(c.seen == (400, 870))
        #expect(!hasLiveKey(rt, "right-pane"))
        #expect(hasLiveKey(rt, "collapsed-note"))

        rt.setViewport(Vec2(800, 870), pixelScale: 1.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(c.views == 3)
        #expect(c.seen == (800, 870))
        #expect(hasLiveKey(rt, "right-pane"))
        #expect(!hasLiveKey(rt, "collapsed-note"))
    }

    @Test("a viewport the host reports before the first frame is what pass one sees")
    func firstFrameNarrowAfterPreFrameViewportRendersNarrowOnPassOne() {
        let c = Counts()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(1200, 870), pixelScale: 1.0) { _, cx in
            c.views += 1
            let size = cx.windowSize()
            c.seen = size
            return col().wFull().hFull().child(el().key(size.0 < 600 ? "narrow" : "wide").w(10).h(10))
        }
        rt.setViewport(Vec2(480, 870), pixelScale: 2.0)
        _ = rt.frame(at: 0.0)
        #expect(c.views == 1)
        #expect(c.seen == (480, 870))
        #expect(hasLiveKey(rt, "narrow"))
        #expect(!hasLiveKey(rt, "wide"))
    }

    @Test("zoom scales the window size in the same commit and on resize")
    func zoomScalesWindowSizeInSameCommitAndOnResize() {
        let c = Counts()
        let rt = Runtime<Float>(state: 2.0, viewport: Vec2(800, 870), pixelScale: 1.0) { zoom, cx in
            cx.zoom(zoom)
            let size = cx.windowSize()
            c.seen = size
            return el().key(size.0 < 450 ? "narrow" : "wide").w(10).h(10)
        }
        _ = rt.frame(at: 0.0)
        #expect(c.seen == (400, 435))
        #expect(hasLiveKey(rt, "narrow"), "zoomed view width 400 lands in the initial commit")

        rt.setViewport(Vec2(1000, 870), pixelScale: 1.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.seen == (500, 435))
        #expect(hasLiveKey(rt, "wide"), "resize updates the zoomed windowSize on the first frame")
    }

    @Test("a memo reading windowSize invalidates on resize while an unrelated memo is reused")
    func memoReadingWindowSizeInvalidatesOnResizeWhileUnrelatedMemoReuses() {
        let c = Counts()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 870), pixelScale: 1.0) { tick, cx in
            _ = tick
            // The outer view does not read cx.windowSize(); only the responsive memo does, which
            // tests both memo invalidation and replayed-read propagation.
            let responsive: El<Int> = memo("responsive", deps: 0) {
                c.responsiveBuilds += 1
                let (w, _) = cx.windowSize()
                let mode = w < 600 ? "narrow" : "wide"
                return col().child(text(mode).key(mode))
            }
            let constant: El<Int> = memo("static", deps: 0) {
                c.staticBuilds += 1
                return text("constant")
            }
            return col().wFull().hFull().child(responsive).child(constant)
        }
        _ = rt.frame(at: 0.0)
        #expect(c.responsiveBuilds == 1)
        #expect(c.staticBuilds == 1)
        #expect(hasLiveKey(rt, "wide"))

        // An unrelated commit at the same size reuses both memos and replays the windowSize read.
        rt.update { s, _ in s += 1 }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.responsiveBuilds == 1)
        #expect(c.staticBuilds == 1)
        #expect(rt.windowSizeRead, "the reused memo's windowSize read counts as made again")

        // Resizing rebuilds the view and the responsive memo at once, keeping the static memo.
        rt.setViewport(Vec2(400, 870), pixelScale: 1.0)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(c.responsiveBuilds == 2, "memo reading Cx.windowSize rebuilds on resize")
        #expect(c.staticBuilds == 1, "unrelated memo stays cached across resize")
        #expect(hasLiveKey(rt, "narrow"))
        #expect(!hasLiveKey(rt, "wide"))
    }

    @Test("views that stop reading windowSize return to the fast resize relayout")
    func viewsNotReadingWindowSizeKeepFastRelayoutWhenReadStops() {
        let c = Counts()
        let rt = Runtime<Bool>(state: true, viewport: Vec2(800, 870), pixelScale: 1.0) { responsive, cx in
            c.views += 1
            let label = responsive && cx.windowSize().0 < 600 ? "narrow" : "wide"
            return col().wFull().hFull().child(text(label).key("mode"))
        }
        _ = rt.frame(at: 0.0)
        #expect(c.views == 1)

        rt.setViewport(Vec2(500, 870), pixelScale: 1.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.views == 2)

        // Stop reading Cx.windowSize: later resizes relayout without running the view.
        rt.update { s, _ in s = false }
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(c.views == 3)

        rt.setViewport(Vec2(900, 870), pixelScale: 1.0)
        _ = rt.frame(at: 3.0 / 60.0)
        #expect(c.views == 3, "no view rebuild on resize once Cx.windowSize is no longer read")
        #expect(!rt.windowSizeRead)
    }

    @Test("retype and absorb propagate the windowSize read, and stepViewport rebuilds")
    func retypeAndAbsorbPropagateWindowSizeReadAndStepViewportRebuilds() {
        let c = Counts()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 870), pixelScale: 1.0) { _, cx in
            c.views += 1
            let sub: Cx<Void> = cx.retype()
            let size = sub.windowSize()
            c.seen = size
            cx.absorb(sub)
            return el().key(size.0 < 600 ? "narrow" : "wide").w(10).h(10)
        }
        _ = rt.frame(at: 0.0)
        #expect(c.views == 1)
        #expect(hasLiveKey(rt, "wide"))

        rt.stepViewport(Vec2(450, 870), pixelScale: 1.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.views == 2, "retyped read + stepViewport still triggers a rebuild")
        #expect(c.seen == (450, 870))
        #expect(hasLiveKey(rt, "narrow"))
    }

    @Test("page mode reports the layout viewport height, not the overscan band")
    func webDocumentPageModeReportsLayoutViewportHeightNotOverscanBand() {
        let c = Counts()
        let rt = Runtime<Int>(state: 0, viewport: Vec2(800, 600), pixelScale: 1.0) { _, cx in
            c.views += 1
            c.seen = cx.windowSize()
            return col().wFull().child(el().key("doc").wFull().h(2000))
        }
        rt.pageMode()
        rt.setPageBand(1800, view: 600)
        rt.setViewport(Vec2(800, 1800), pixelScale: 1.0)
        _ = rt.frame(at: 0.0)
        #expect(c.seen == (800, 600), "reports the layout viewport height, not the overscan band")
        let afterInit = c.views

        // Changing only the overscan band keeps the layout viewport height and does not rebuild.
        rt.setPageBand(1600, view: 600)
        rt.setViewport(Vec2(800, 1600), pixelScale: 1.0)
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(c.views == afterInit, "band-only change does not rebuild")

        // Changing the layout viewport height rebuilds at the new height.
        rt.setPageBand(1600, view: 500)
        _ = rt.frame(at: 2.0 / 60.0)
        #expect(c.views == afterInit + 1)
        #expect(c.seen == (800, 500))
    }

    @Test("memo window-size reads compare by value and match unknown geometry")
    func memoReadWindowSizeMatching() {
        let read = MemoRead.windowSize(width: 800, height: 600)
        #expect(read == .windowSize(width: 800, height: 600))
        #expect(read != .windowSize(width: 400, height: 600))
        #expect(read.matches(MemoGeometry().withWindowSize(Vec2(800, 600))))
        #expect(!read.matches(MemoGeometry().withWindowSize(Vec2(400, 600))))
        #expect(read.matches(MemoGeometry()), "geometry outside a runtime knows no window")
    }
}
