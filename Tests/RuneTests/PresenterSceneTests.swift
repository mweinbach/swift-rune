import Testing
import RuneMotion
@testable import Rune

enum PresenterFixture {
    static let viewport = PresentRect(0, 0, 640, 480)
    static let cardBounds = PresentRect(0, 0, 80, 80)
    static let spring = Spring(duration: 0.5, bounce: 0.15)
    static let config = PresenterConfig().withPresentLeadS(0).withRefreshHz(120)

    static func card(_ id: RetainedLayerId = 1, generation: TargetGeneration = 1,
                     at position: Vec2 = .zero) -> RetainedLayerDesc {
        let target = TargetId(id.rawValue + 100)
        let hit = HitRegion(target: target, generation: generation, localRect: cardBounds)
        return RetainedLayerDesc(id: id, generation: generation, localBounds: cardBounds, clipRect: viewport)
            .withTranslation(position).withHitRegion(hit)
    }

    static func snapshot(_ layers: [RetainedLayerDesc], next: UInt64 = 1, surface: SurfaceGeneration = 1,
                         device: DeviceGeneration = 1, scale: Float = 1) -> SceneSnapshot {
        SceneSnapshot(sceneGen: SceneGeneration(next), surfaceGen: surface, deviceGen: device,
                      nextSeq: next, viewport: viewport, dpiScale: scale, layers: layers)
    }

    static func patch(_ seq: UInt64, _ updates: PropertyUpdate...) -> ScenePatch {
        ScenePatch(seq: seq, sceneGen: SceneGeneration(seq + 1), surfaceGen: 1, deviceGen: 1,
                   ops: updates.map(PatchOp.property))
    }

    static func inline(_ config: PresenterConfig = config) -> InlinePresenter {
        InlinePresenter(config: config, viewport: viewport, dpiScale: 1)
    }

    static func reports(_ presenter: InlinePresenter) -> [ScrollReport] {
        presenter.drainFeedback().compactMap {
            if case let .scrollUpdated(report) = $0 { return report }
            return nil
        }
    }
}

@Suite("Committed presenter scene, damage and recovery")
struct PresenterSceneTests {
    private typealias F = PresenterFixture

    @Test func isolatedAlphaAppliesOnceAndKeepsHDR() throws {
        let c = compositeIsolatedPremul(backdrop: [0, 0, 1, 1], childrenPremul: [[1, 0, 0, 1], [0, 4, 0, 1]],
                                        groupOpacity: 0.5)
        #expect(c == [0, 2, 0.5, 1])
        let p = F.inline()
        let frame = try #require(p.applySnapshot(F.snapshot([F.card().withOpacity(0.5)]), nowS: 0))
        let layer = try #require(frame.layer(1))
        #expect(layer.childOpacityScale == 1)
        #expect(layer.requiresIsolationTarget)
        #expect(layer.compositing == .isolatedGroup(groupOpacity: 0.5))
        #expect(frame.damage == [DamageRect(rect: F.viewport, reason: .fullReset)])
    }

    @Test func retargetPreservesVelocityAndClearsOldBounds() throws {
        let p = F.inline()
        p.applySnapshot(F.snapshot([F.card()]), nowS: 0)
        try p.applyPatch(F.patch(1, .setTranslation(id: 1, target: Vec2(360, 0), spring: F.spring)), nowS: 0)
        let before = try #require(p.sampleAt(0.08))
        let old = try #require(before.layer(1))
        #expect(old.translation.x > 0 && old.translationVelocity.x > 0)
        #expect(before.damage.contains(DamageRect(rect: F.cardBounds, reason: .layerMoved)))
        let updated = try p.applyPatch(F.patch(2, .setTranslation(id: 1, target: Vec2(20, 0), spring: F.spring)), nowS: 0.08)
        let after = try #require(updated?.layer(1))
        #expect(abs(old.translation.x - after.translation.x) < 0.001)
        #expect(abs(old.translationVelocity.x - after.translationVelocity.x) < 0.01)
        p.advanceTo(5)
        #expect(p.latestFrame?.layer(1)?.translation == Vec2(20, 0))
        #expect(p.isIdle)
        let wakeups = p.stats.wakeups
        #expect(p.advanceTo(500).isEmpty)
        #expect(p.stats.wakeups == wakeups)
    }

    @Test func scrollReportsReconcileOnlyUnacknowledgedMovement() throws {
        let p = F.inline()
        let card = F.card().withScroll(.vertical(.vertical(0, 400), initialY: 0))
        p.applySnapshot(F.snapshot([card]), nowS: 0)
        _ = F.reports(p)
        try p.applyPatch(F.patch(1, .scrollDelta(id: 1, delta: Vec2(0, 100))), nowS: 0.01)
        let first = try #require(F.reports(p).last)
        #expect(first.cumulativePresenterDelta == [0, 100])
        try p.applyPatch(F.patch(2, .scrollDelta(id: 1, delta: Vec2(0, 25))), nowS: 0.02)
        let correction = ScrollCommitCorrection.reconcileFrom(first, committedOffset: Vec2(0, 90))
        try p.applyPatch(F.patch(3, .scrollCommit(id: 1, correction: correction)), nowS: 0.03)
        #expect(p.latestFrame?.layer(1)?.scrollOffset.y == 115)
        try p.applyPatch(F.patch(4, .scrollCommit(id: 1, correction: correction)), nowS: 0.04)
        #expect(p.latestFrame?.layer(1)?.scrollOffset.y == 115)
        try p.applyPatch(F.patch(5, .scrollDelta(id: 1, delta: Vec2(0, 900))), nowS: 0.05)
        let final = try #require(F.reports(p).last)
        #expect(final.presentedOffset.y == 320)
        #expect(final.clampedEdges.contains(.bottom))
        #expect(p.stats.scrollClamps == 1)
        let jump = ScrollCommitCorrection.authoritativeJump(Vec2(0, 7), ackedSeq: 10)
        try p.applyPatch(F.patch(6, .scrollCommit(id: 1, correction: jump)), nowS: 0.06)
        let jumped = try #require(F.reports(p).last)
        #expect(jumped.scrollEpoch != first.scrollEpoch && jumped.cumulativePresenterDelta == .zero)
        try p.applyPatch(F.patch(7, .scrollCommit(id: 1, correction: correction)), nowS: 0.07)
        #expect(p.latestFrame?.layer(1)?.scrollOffset.y == 7)
    }

    @Test func samplingDuringMomentumEmitsReportsAndPreservesLiveEpochOnRecovery() throws {
        let p = F.inline()
        let config = ScrollConfig.vertical(.vertical(0, 1000), initialY: 0)
        let card = F.card().withScroll(config)
        p.applySnapshot(F.snapshot([card]), nowS: 0)
        let initial = try #require(F.reports(p).last)
        try p.applyPatch(F.patch(1, .scrollImpulse(id: 1, velocity: Vec2(0, 1200))), nowS: 0)
        try p.applyPatch(F.patch(2, .scrollImpulse(id: 1, velocity: Vec2(0, 1000))), nowS: 0.02)
        let kicked = try #require(F.reports(p).last)
        #expect(kicked.presentedOffset.y > 0)
        #expect(kicked.velocity == Vec2(0, 1000))
        let correction = ScrollCommitCorrection.reconcileFrom(kicked, committedOffset: kicked.presentedOffset)
        try p.applyPatch(F.patch(3, .scrollCommit(id: 1, correction: correction)), nowS: 0.04)
        let sample = try #require(F.reports(p).last)
        #expect(sample.presentedOffset.y > kicked.presentedOffset.y && sample.velocity.y > 0)
        p.notifyChannelOverflow()
        let carried = try #require(p.applySnapshot(F.snapshot([card], next: 4), nowS: 0.05)?.layer(1))
        #expect(carried.scrollVelocity.y > 0)
        #expect(carried.scrollOffset.y > sample.presentedOffset.y)
        #expect(F.reports(p).last?.scrollEpoch == initial.scrollEpoch)
        try p.applyPatch(F.patch(4, .stopScrollMomentum(id: 1)), nowS: 0.07)
        #expect(F.reports(p).last?.velocity == .zero)
        try p.applyPatch(F.patch(5, .setPopulatedRange(id: 1, populated: .vertical(0, 83))), nowS: 0.08)
        #expect(F.reports(p).last?.clampedEdges == .bottom)
        #expect(p.latestFrame?.layer(1)?.scrollOffset.y == 3)
        let reset = card.withScroll(config.withResetOnSnapshot(true))
        p.applySnapshot(F.snapshot([reset], next: 6), nowS: 0.09)
        let fresh = try #require(F.reports(p).last)
        #expect(fresh.scrollEpoch != initial.scrollEpoch)
        #expect(fresh.presentedOffset == .zero)
    }

    @Test func pinnedMotionFallbackAndInPlaceContentDamage() throws {
        let p = F.inline()
        let good = F.card().withContentId(22).withPinnedForComposition(true)
        let blocked = F.card(2).withTraits([.backdropBlur, .composingIme])
        p.applySnapshot(F.snapshot([good, blocked]), nowS: 0)
        #expect(p.latestFrame?.layers.count == 1)
        #expect(p.drainFeedback() == [.layerFallback(FallbackRejection(layer: 2, reason: .backdropBlur))])
        try p.applyPatch(F.patch(1, .setTranslation(id: 1, target: Vec2(44, 0))), nowS: 0.1)
        #expect(p.latestFrame?.layer(1)?.translation == .zero)
        try p.applyPatch(F.patch(2, .setPinnedForComposition(id: 1, pinned: false)), nowS: 0.2)
        #expect(p.latestFrame?.layer(1)?.translation == Vec2(44, 0))
        let dirty = F.patch(3).withStructural(.markContentDirty(id: 1, contentId: 22))
        try p.applyPatch(dirty, nowS: 0.3)
        #expect(p.latestFrame?.damage.map(\.reason) == [.layerContentChanged])
        let stale = F.patch(4).withStructural(.insert(layer: good.withTraits(.externalSurface)))
        try p.applyPatch(stale, nowS: 0.4)
        #expect(p.latestFrame?.layers.isEmpty == true)
        #expect(p.latestFrame?.damage.map(\.reason) == [.layerRemoved])
        #expect(p.stats.fallbackLayers == 2)
    }

    @Test func patchBatchTracksBarriersOrderingNaNAndIsolation() throws {
        var batch = PatchBatch()
        batch.pushProperty(.setTranslation(id: 1, target: Vec2(1, 2)))
        batch.pushProperty(.setTranslation(id: 1, target: Vec2(3, 4), spring: F.spring))
        batch.pushProperty(.setTranslation(id: 1, target: Vec2(5, 6), spring: F.spring))
        batch.pushProperty(.setOpacity(id: 1, target: 0, forceIsolated: true))
        batch.pushProperty(.setOpacity(id: 1, target: 1, spring: F.spring))
        batch.pushProperty(.setOpacity(id: 1, target: 0.5, spring: F.spring))
        batch.pushProperty(.scrollDelta(id: 1, delta: Vec2(.nan, 10)))
        batch.pushProperty(.scrollDelta(id: 1, delta: Vec2(4, .nan)))
        batch.pushProperty(.scrollImpulse(id: 1, velocity: Vec2(0, 2)))
        batch.pushProperty(.scrollDelta(id: 1, delta: Vec2(0, 3)))
        batch.pushProperty(.setOpacity(id: 2, target: 0.5))
        batch.pushStructural(.remove(id: 2))
        let patch = batch.finish(seq: 1, sceneGen: 2, surfaceGen: 1, deviceGen: 1)
        #expect(patch.coalescedCount == 4)
        #expect(patch.ops.count == 8)
        #expect(patch.ops[4] == .property(.scrollDelta(id: 1, delta: Vec2(4, 10))))
        #expect(patch.ops.last == .structural(.remove(id: 2)))
        let p = F.inline()
        p.applySnapshot(F.snapshot([F.card()]), nowS: 0)
        try p.applyPatch(patch, nowS: 0)
        #expect(p.latestFrame?.layer(1)?.translation == Vec2(1, 2))
        #expect(p.latestFrame?.layer(1)?.opacity == 0)
        #expect(p.snapshotAt(nextSeq: 2, nowS: 0).layers.first?.forceIsolated == true)
        #expect(p.stats.coalescedPropertyUpdates == 4)
    }

    @Test func patchCoalescingRejectsGapsAndCrossGenerationChanges() {
        var existing = F.patch(1, .setOpacity(id: 1, target: 0, forceIsolated: true))
        let next = F.patch(2, .setOpacity(id: 1, target: 1))
        #expect(existing.tryCoalescePropertyOnly(next) == 1)
        #expect(existing.ops == [.property(.setOpacity(id: 1, target: 1, forceIsolated: true))])
        #expect(existing.endSeq == 2)
        let baseline = existing
        #expect(existing.tryCoalescePropertyOnly(F.patch(4)) == nil)
        #expect(existing.tryCoalescePropertyOnly(F.patch(3).withStructural(.remove(id: 1))) == nil)
        var wrong = F.patch(3)
        wrong.deviceGen = 2
        #expect(existing.tryCoalescePropertyOnly(wrong) == nil)
        #expect(existing == baseline)
    }

    @Test func snapshotGapStaleAttemptAndInvalidationFencing() throws {
        let p = F.inline()
        #expect(throws: PatchApplyError.needsSnapshot(.uninitialized)) { try p.applyPatch(F.patch(1), nowS: 0) }
        #expect(p.state.needsSnapshot)
        p.applySnapshot(F.snapshot([F.card()]), nowS: 0)
        try p.applyPatch(F.patch(1, .setTranslation(id: 1, target: Vec2(80, 0), spring: F.spring)), nowS: 0)
        let old = try #require(p.state.nextWake)
        try p.applyPatch(F.patch(2, .setTranslation(id: 1, target: Vec2(100, 0), spring: F.spring)), nowS: 0.01)
        #expect(p.tick(old.attempt, nowS: 0.05) == nil)
        #expect(throws: PatchApplyError.needsSnapshot(.sequenceGap(expected: 3, got: 4))) {
            try p.applyPatch(F.patch(4), nowS: 0.02)
        }
        #expect(p.nextWakeTime == nil)
        p.notifySurfaceChanged(2)
        #expect(p.latestFrame == nil)
        #expect(p.applySnapshot(F.snapshot([F.card()]), nowS: 0.03) == nil)
        p.applySnapshot(F.snapshot([F.card()], next: 3, surface: 2), nowS: 0.04)
        #expect(throws: PatchApplyError.staleSurface(expected: 2, got: 1)) {
            try p.applyPatch(F.patch(3), nowS: 0.05)
        }
        #expect(p.isIdle)
        p.notifyDeviceLost(3)
        #expect(p.historyLen == 0)
        #expect(p.applySnapshot(F.snapshot([], surface: 2, device: 2), nowS: 0.06) == nil)
        p.shutdown()
        #expect(throws: PatchApplyError.stopped) { try p.applyPatch(F.patch(3), nowS: 1) }
        #expect(p.state.isStopped)
    }
}
