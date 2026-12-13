import Foundation
import Testing
@testable import Rune

@Suite("Retained presenter host lifecycle")
struct RetainedHostRuntimeTests {
    @Test func noPresenterOrFeedbackCostInAnOrdinaryWindow() {
        let runtime = Runtime(state: 0, viewport: Vec2(320, 240), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(el().key("btn").absolute(x: 20, y: 20).size(100, 40).bg(.black)
                    .onPress { clicks, _ in clicks += 1 })
        }
        _ = runtime.renderFrame(at: 0)
        #expect(!runtime.presentHasActiveExecutor())
        #expect(!runtime.presentIsThreaded())
        #expect(runtime.presentWorkerWakeups() == 0)
        #expect(runtime.presentLatestFrame() == nil)
        #expect(!runtime.wantsPresentFeedback)
        #expect(!runtime.hasPendingPresentConfirmations)
        #expect(runtime.retainedPresentWakeDeadline == nil)
        #expect(runtime.presentationHost(nil) == nil)
        runtime.pointerDown(at: Vec2(50, 40), at: 0)
        runtime.pointerUp(at: Vec2(50, 40), at: 0)
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.state == 1)
        #expect(!runtime.presentHasActiveExecutor())
    }

    @Test func retainedTranslationSnapsToPixelsAndAppliesGroupOpacityOnce() throws {
        let runtime = Runtime(state: (), viewport: Vec2(600, 400), pixelScale: 2) { _, _ in
            let spec = RetainedLayerSpec(id: 7).withTranslation(Vec2(100.2, 24.3)).withOpacity(0.5)
            return el().sizeFull().bg(.white)
                .child(el().key("card").absolute(x: 40, y: 50).size(120, 80).bg(.black)
                    .child(el().key("inner").absolute(x: 10, y: 10).size(40, 40).bg(.white))
                    .retainedLayer(spec))
        }
        let output = runtime.renderFrame(at: 0)
        let frame = try #require(runtime.presentLatestFrame())
        let layer = try #require(frame.layer(7))
        #expect(layer.compositing == .isolatedGroup(groupOpacity: 0.5))
        let index = try #require(output.instances.firstIndex { $0.params.y == KIND_LAYER })
        let end = try #require(output.instances.firstIndex { $0.params.y == KIND_LAYER_END })
        try #require(end > index + 2)
        let begin = output.instances[index]
        let card = output.instances[index + 1]
        let inner = output.instances[index + 2]
        #expect(begin.fill.w == 0.5)
        #expect(card.fill.w == 1)
        #expect(inner.fill.w == 1)
        #expect(card.rect.x == 280)
        #expect(card.rect.y == 149)
        #expect(inner.rect.x == 300)
        #expect(inner.rect.y == 169)
        runtime.presentShutdown()
        #expect(runtime.retainedFrame == nil)
        #expect(!runtime.presentHasActiveExecutor())
    }

    private func springRuntime() -> Runtime<Bool> {
        Runtime(state: false, viewport: Vec2(400, 200), pixelScale: 1) { moved, _ in
            let target = moved ? Vec2(200, 0) : .zero
            let spec = RetainedLayerSpec(id: 9).withTranslationSpring(target, spring: Spring(duration: 0.25))
            return el().sizeFull().bg(.white)
                .child(el().key("chip").absolute(x: 10, y: 20).size(80, 40).bg(.black)
                    .child(text("Glide").color(.white)).retainedLayer(spec))
        }
    }

    @Test func springRecomposesWithoutViewCommitsAndDrawableOutcomeMatchesFrame() throws {
        let runtime = springRuntime()
        _ = runtime.renderFrame(at: 0)
        let id = try #require(runtime.presentLatestFrame()?.frameId)
        let epoch = try #require(runtime.presentBridge?.epoch)
        #expect(runtime.presentFrameStatus(id) == .submitted)
        let host = try #require(runtime.presentationHost(nil))
        host.submitted(.drawable(100), frameSeq: 1, presentsAt: epoch)
        #expect(host.hasPending)
        #expect(host.waitingDrawables == [100])
        host.completeDrawable(100, outcome: .presented(nil))
        #expect(runtime.presentFrameStatus(id) == .submitted)
        host.submitted(.drawable(101), frameSeq: 2, presentsAt: epoch)
        host.completeDrawable(101, outcome: .presented(epoch))
        #expect(runtime.presentFrameStatus(id) == .confirmed)
        #expect(!host.hasPending)
        runtime.update(at: 0) { moved, _ in moved = true }
        let start = runtime.renderFrame(at: 0)
        #expect(runtime.isAnimating)
        let commits = runtime.presentViewCommits()
        let initialX = try #require(start.instances.first { $0.rect.z == 80 }?.rect.x)
        let middle = runtime.renderFrame(at: 0.05)
        #expect(runtime.presentViewCommits() == commits)
        let midX = try #require(middle.instances.first { $0.rect.z == 80 }?.rect.x)
        #expect(midX > initialX + 5 && midX < 210)
        let mid = try #require(runtime.presentLatestFrame()?.frameId)
        host.submitted(.waylandPresentation(102), frameSeq: 3)
        #expect(runtime.hasPendingPresentConfirmations)
        host.completeWaylandPresentation(102, outcome: .discarded)
        #expect(runtime.presentFrameStatus(mid) == .discarded)
        #expect(!runtime.hasPendingPresentConfirmations)
        var output = middle
        for i in 2...81 {
            output = runtime.renderFrame(at: Double(i) * 0.05)
            if !runtime.isAnimating { break }
        }
        #expect(!runtime.isAnimating)
        #expect(runtime.presentViewCommits() == commits)
        let endX = try #require(output.instances.first { $0.rect.z == 80 }?.rect.x)
        #expect(abs(endX - 210) < 1e-3)
    }

    @Test func clockLossAndCloseClearPendingDrawableWatches() throws {
        let runtime = springRuntime()
        _ = runtime.renderFrame(at: 0)
        let host = try #require(runtime.presentationHost(nil))
        host.submitted(.drawable(3), frameSeq: nil)
        host.submitted(.drawable(5), frameSeq: nil)
        #expect(host.waitingDrawables == [3, 5])
        host.resolveWithoutClock()
        #expect(!host.hasPending)
        #expect(host.waitingDrawables.isEmpty)
        host.submitted(.waylandPresentation(8), frameSeq: nil)
        #expect(host.waitingDrawables == [8])
        runtime.discardPresentations()
        #expect(!host.hasPending)
        #expect(host.waitingDrawables.isEmpty)
    }
}
