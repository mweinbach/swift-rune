import Testing
import RuneMotion
@testable import Rune

@Suite("Presentation-time hit queries")
struct PresenterHitTests {
    private typealias F = PresenterFixture
    private let point = Vec2(20, 20)

    @Test func painterOrderClipAndTransparentTargets() throws {
        let p = F.inline()
        let front = F.card(2).withTranslation(Vec2(10, 10))
        let initial = try #require(p.applySnapshot(F.snapshot([F.card(), front]), nowS: 0))
        #expect(initial.hitOrder.map(\.target) == [102, 101])
        func hit(_ time: Double) -> TargetId? {
            if case let .hit(result) = p.hitTest(.press(point, eventTimeS: time)) { return result.target }
            return nil
        }
        #expect(hit(0) == 102)
        try p.applyPatch(F.patch(1).withStructural(.reorder(id: 1, newIndex: 1)), nowS: 0.1)
        #expect(hit(0.1) == 101)
        try p.applyPatch(F.patch(2, .setClip(id: 1, clipRect: PresentRect(0, 0, 10, 40))), nowS: 0.2)
        #expect(hit(0.2) == 102)
        try p.applyPatch(F.patch(3, .setOpacity(id: 2, target: 0)), nowS: 0.3)
        #expect(hit(0.3) == nil)
        let region = try #require(front.hitRegions.first).withHitTestInvisible(true)
        try p.applyPatch(F.patch(4).withStructural(.replaceHitRegions(id: 2, generation: 1, hitRegions: [region])), nowS: 0.4)
        #expect(hit(0.4) == 102)
        try p.applyPatch(F.patch(5).withStructural(.replaceHitRegions(
            id: 2, generation: 1, hitRegions: [region.withPointerEvents(false)]
        )), nowS: 0.5)
        #expect(hit(0.5) == nil)
    }

    @Test func confirmedPredictionLagAndLateTargets() throws {
        let p = F.inline(F.config.withMaxConfirmLagS(0.05))
        let a = try #require(p.applySnapshot(F.snapshot([F.card()]), nowS: 0))
        p.setNextTargetPresentS(0.03)
        let b = try #require(try p.applyPatch(F.patch(1), nowS: 0.01))
        let c = try #require(try p.applyPatch(F.patch(2), nowS: 0.02))
        func selected(_ time: Double) -> FrameId? {
            if case let .hit(hit) = p.hitTest(.hover(point, eventTimeS: time)) { return hit.frameId }
            return nil
        }
        #expect(selected(0.04) == c.frameId)
        let strict = HitQuery.press(point, eventTimeS: 0.04).confirmedOnly()
        #expect(p.hitTest(strict) == .rejected(.unconfirmedFrameOnly))
        #expect(p.confirmPresented(a.frameId, actualPresentS: 0.005))
        #expect(selected(0.04) == a.frameId)
        #expect(selected(0.1) == c.frameId)
        #expect(p.markDiscarded(c.frameId))
        #expect(selected(0.1) == b.frameId)
        #expect(p.hitTest(strict.withFrameHint(c.frameId)) == .rejected(.frameDiscarded(frameId: c.frameId)))
        #expect(!p.confirmPresented(c.frameId, actualPresentS: 0.04))
        #expect(!p.markDiscarded(a.frameId))
        #expect(p.frame(a.frameId)?.status == .submitted)
        #expect(p.frameStatus(a.frameId) == .confirmed)
        #expect(p.frameTiming(a.frameId)?.kind == .confirmed)
        #expect(p.frameTiming(a.frameId)?.displayTimeS == 0.005)
        #expect(p.stats.confirmedFrames == 1 && p.stats.discardedFrames == 1)
    }

    @Test func capturedMovementExtrapolatesOnlyWithinPopulatedBounds() throws {
        let p = F.inline(F.config.withMaxExtrapolationS(0.016))
        let card = F.card().withScroll(.vertical(.vertical(0, 83), initialY: 0))
        p.applySnapshot(F.snapshot([card]), nowS: 0)
        let frame = try #require(try p.applyPatch(F.patch(1, .scrollImpulse(id: 1, velocity: Vec2(0, 2000))), nowS: 1))
        let capture = CapturedGesture(target: 101, targetGeneration: 1, layer: 1, layerGeneration: 1)
        let pressed = HitQuery.press(point, eventTimeS: 1.2)
        let released = HitQuery.release(point, eventTimeS: 1.2)
        for query in [pressed, released] {
            guard case let .hit(result) = p.hitTest(query) else { Issue.record("Expected a hit"); return }
            #expect(result.localPoint == point)
            #expect(result.trust == .predicted)
        }
        let query = HitQuery.capturedMove(point, eventTimeS: 1.2, capture: capture)
        guard case let .hit(hit) = p.hitTest(query) else { Issue.record("Missing captured move"); return }
        #expect(hit.localPoint == Vec2(20, 23))
        #expect(hit.trust == .extrapolated(clampedDtS: 0.016, wasClamped: true, baseConfirmed: false))
        #expect(p.confirmPresented(frame.frameId, actualPresentS: 1))
        let offscreen = HitQuery.capturedMove(Vec2(500, 500), eventTimeS: 1.2, capture: capture)
        guard case let .hit(moved) = p.hitTest(offscreen) else { Issue.record("Capture lost outside clip"); return }
        #expect(moved.localPoint == Vec2(500, 503))
        #expect(moved.trust == .extrapolated(clampedDtS: 0.016, wasClamped: true, baseConfirmed: true))
    }

    @Test func recycledStaleAndEvictedTargets() throws {
        let p = F.inline(F.config.withHistoryCapacity(2))
        let first = try #require(p.applySnapshot(F.snapshot([F.card()]), nowS: 1))
        let hinted = HitQuery.press(point, eventTimeS: 3).withFrameHint(first.frameId)
        let early = HitQuery.press(point, eventTimeS: 0).withFrameHint(first.frameId)
        #expect(p.hitTest(early) == .rejected(.futureFrameHint(frameId: first.frameId, eventTimeS: 0, frameTimeS: 1)))
        #expect(p.hitTest(hinted.withExpectedSurface(3)) == .rejected(.staleSurfaceGeneration(expected: 3, actual: 1)))
        #expect(p.hitTest(hinted.withExpectedDevice(9)) == .rejected(.staleDeviceGeneration(expected: 9, actual: 1)))
        let invalid = HitQuery.press(Vec2(.nan, 5), eventTimeS: 2)
        #expect(p.hitTest(invalid) == .rejected(.invalidInput))
        p.applySnapshot(F.snapshot([F.card(generation: 2)], next: 2), nowS: 2)
        #expect(p.hitTest(hinted) == .rejected(.staleLayerGeneration(layer: 1, expected: 1, current: 2)))
        let expected = hinted.withExpectedTarget(101, generation: 1)
        #expect(p.hitTest(expected) == .rejected(.staleTargetGeneration(target: 101, expected: 1, current: 2)))
        guard case let .hit(old) = p.hitTest(expected.withStaleness(.allowHistorical)) else {
            Issue.record("Historical queries should retain the original generation")
            return
        }
        #expect(old.targetGeneration == 1)
        try p.applyPatch(F.patch(2).withStructural(.remove(id: 1)), nowS: 3)
        #expect(p.hitTest(hinted) == .rejected(.frameNotFound(frameId: first.frameId)))
        #expect(p.hitTest(expected) == .rejected(.targetRemoved(target: 101, expected: 1)))
        let evicted = HitQuery.press(point, eventTimeS: 1.5)
        #expect(p.hitTest(evicted) == .rejected(.historyEvicted(eventTimeS: 1.5, oldestTimeS: 2)))
    }
}
