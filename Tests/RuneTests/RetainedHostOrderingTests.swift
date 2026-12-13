import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Retained layer fallback and presenter reuse")
struct RetainedHostOrderingTests {
    @Test func videoBeforeARetainedSpanSharesItsSlotWithoutCrossingIt() {
        let shifts = CompositeShifts(entries: [.init(zSlot: 2, surfaceSlot: 1, inserted: 3)])
        #expect(shifts.surfaceOffsetFor(0, baseBefore: 2) == 2)
        #expect(shifts.surfaceOffsetFor(1, baseBefore: 2) == 5)
        #expect(shifts.surfaceOffsetFor(0, baseBefore: 3) == 6)
        #expect(shifts.offsetFor(2) == 5)
    }

    private struct Layout {
        var height: Float = 200
        var x: Float = 10
        var target: Float = 0
    }

    @Test func relayoutPreservesAnActiveSpringAndThePresentedScroll() throws {
        let rt = Runtime(state: Layout(), viewport: Vec2(600, 400), pixelScale: 1) { state, _ in
            let spec = RetainedLayerSpec(id: 20)
                .withTranslationSpring(Vec2(state.target, 0), spring: Spring(duration: 0.4))
                .withScroll(.vertical(.vertical(0, 1200), initialY: 0))
            return el().sizeFull().bg(.white)
                .child(el().key("pane").absolute(x: state.x, y: 0).size(200, state.height)
                    .bg(.black).retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        _ = try #require(rt.presentSendProperty(.scrollDelta(id: 20, delta: Vec2(0, 420))))
        rt.update(at: 0) { state, _ in state.target = 200 }
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 0.05)
        let before = try #require(rt.presentLatestFrame()?.layer(20))
        #expect(abs(before.scrollOffset.y - 420) < 0.01)
        #expect(before.hasActiveMotion)
        #expect(before.translation.x > 1 && before.translation.x < 199)
        rt.update(at: 0.05) { state, tx in
            state.x = 30
            state.height = 260
            tx.instant()
        }
        _ = rt.renderFrame(at: 0.066)
        let after = try #require(rt.presentLatestFrame()?.layer(20))
        #expect(abs(after.scrollOffset.y - 420) < 0.01)
        #expect(after.hasActiveMotion)
        #expect(after.translation.x >= before.translation.x && after.translation.x < 199)
    }

    private struct RowState {
        var fallback = false
        var opacity: Float = 0.6
        var clicks = 0
    }

    @Test func fallbackKeepsScrolledInputAndHidesTransparentContent() throws {
        let rt = Runtime(state: RowState(), viewport: Vec2(400, 200), pixelScale: 1) { state, _ in
            let spec = RetainedLayerSpec(id: 30).withTranslation(Vec2(40, 0)).withOpacity(state.opacity)
                .withScroll(.vertical(.vertical(0, 800), initialY: 0))
                .withTraits(state.fallback ? .composingIme : [])
            let row: El<RowState> = el().key("deep").absolute(x: 0, y: 300).size(160, 40)
                .bg(.black).onPress { state, _ in state.clicks += 1 }
            return el().sizeFull().bg(.white)
                .child(el().key("pane").absolute(x: 10, y: 20).size(160, 120)
                    .child(row).retainedLayer(spec))
        }
        _ = rt.renderFrame(at: 0)
        _ = try #require(rt.presentSendProperty(.scrollDelta(id: 30, delta: Vec2(0, 280))))
        rt.update(at: 0) { state, _ in state.fallback = true }
        let fallback = rt.renderFrame(at: 0.01)
        #expect(rt.presentLayerContent(30) == nil)
        #expect(fallback.instances.contains { $0.params.y == KIND_LAYER && abs($0.fill.w - 0.6) < 0.001 })
        #expect(fallback.instances.contains { $0.rect == SIMD4(50, 40, 160, 40) })
        let point = Vec2(100, 60)
        rt.pointerDown(at: point, at: 0.01)
        rt.pointerUp(at: point, at: 0.01)
        #expect(rt.state.clicks == 1)
        rt.update(at: 0.02) { state, tx in state.opacity = 0; tx.instant() }
        let hidden = rt.renderFrame(at: 0.02)
        #expect(!hidden.instances.contains { $0.rect.z == 160 && $0.rect.w == 40 })
        rt.pointerDown(at: point, at: 0.02)
        rt.pointerUp(at: point, at: 0.02)
        #expect(rt.state.clicks == 1)
    }

    @Test func impulseAtTheStartingEdgeImmediatelyReportsItsClamp() throws {
        let viewport = PresentRect(0, 0, 200, 100)
        let presenter = InlinePresenter(config: PresenterConfig(), viewport: viewport, dpiScale: 1)
        let layer = RetainedLayerDesc(id: 1, generation: 1, localBounds: viewport, clipRect: viewport)
            .withScroll(.vertical(.vertical(0, 300), initialY: 0))
        presenter.applySnapshot(SceneSnapshot(sceneGen: 1, surfaceGen: 1, deviceGen: 1, nextSeq: 1,
                                               viewport: viewport, dpiScale: 1, layers: [layer]), nowS: 0)
        _ = presenter.drainFeedback()
        let impulse = PropertyUpdate.scrollImpulse(id: 1, velocity: Vec2(0, -500))
        try presenter.applyPatch(ScenePatch(seq: 1, sceneGen: 2, surfaceGen: 1, deviceGen: 1,
                                           ops: [.property(impulse)]), nowS: 0.01)
        let reports = presenter.drainFeedback().compactMap { feedback -> ScrollReport? in
            if case .scrollUpdated(let item) = feedback { return item }
            return nil
        }
        let report = try #require(reports.first)
        #expect(report.clampedEdges.contains(.top))
        #expect(report.presentedOffset == .zero)
    }

    #if !os(WASI) && canImport(Dispatch)
    @Test func disconnectedThreadReturnsToInlineWithoutLosingTheCard() throws {
        let rt = Runtime(state: Float(20), viewport: Vec2(300, 200), pixelScale: 1) { x, _ in
            let spec = RetainedLayerSpec(id: 95, translation: Vec2(x, 0), preferThreaded: true)
            return el().sizeFull().bg(.white)
                .child(el().key("card").absolute(x: 10, y: 10).size(60, 40).bg(.black).retainedLayer(spec))
        }
        defer { rt.presentShutdown() }
        _ = rt.renderFrame(at: 0)
        let bridge = try #require(rt.presentBridge)
        #expect(bridge.isThreaded)
        bridge.executor.shutdown()
        rt.update(at: 0.01) { x, tx in x = 90; tx.instant() }
        let output = rt.renderFrame(at: 0.01)
        #expect(!bridge.isThreaded)
        #expect(output.instances.contains { $0.rect == SIMD4(100, 10, 60, 40) })
    }

    @Test func swappingTheHostWakerKeepsTheMountedThreadAndItsFrame() throws {
        let rt = Runtime(state: false, viewport: Vec2(320, 200), pixelScale: 1) { moved, _ in
            let spec = RetainedLayerSpec(id: 80, preferThreaded: true)
                .withTranslationSpring(Vec2(moved ? 120 : 0, 0), spring: Spring(duration: 0.2))
            return el().sizeFull().bg(.white)
                .child(el().key("tw").absolute(x: 10, y: 10).size(60, 40).bg(.black)
                    .retainedLayer(spec))
        }
        defer { rt.presentShutdown() }
        _ = rt.renderFrame(at: 0)
        let bridge = try #require(rt.presentBridge)
        #expect(bridge.isThreaded)
        #expect(bridge.threadedSpawnCount == 1)
        let current = try #require(bridge.latestFrame?.frameId)
        let old = bridge.executor
        bridge.attachHostWaker(Waker())
        #expect(bridge.threadedSpawnCount == 1)
        #expect(bridge.latestFrame?.frameId == current)
        #expect(ObjectIdentifier(old as AnyObject) == ObjectIdentifier(bridge.executor as AnyObject))
        rt.update(at: 0.01) { moved, _ in moved = true }
        _ = rt.renderFrame(at: 0.01)
        _ = rt.renderFrame(at: 0.06)
        #expect(bridge.threadedSpawnCount == 1)
        #expect(bridge.latestFrame?.layer(80) != nil)
    }
    #endif
}
