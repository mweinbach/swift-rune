import Foundation
import RuneMotion
import Testing
@testable import Rune

#if !os(WASI) && canImport(Dispatch)
import Dispatch
#endif

@Suite("Retained host paint, compositing, timing and buffer ownership")
struct PresenterBridgeTests {
    private typealias F = PresenterFixture
    private var bridge: PresentBridge {
        PresentBridge(viewport: F.viewport, dpiScale: 1, virtualClock: true, epoch: 100)
    }

    private func content(_ id: RetainedLayerId = 1, zSlot: Int = 0) -> RetainedLayerContent {
        let rect = PresentRect(0, 0, 80, 600)
        let target = RetainedTargetBinding(target: TargetId(100 + id.rawValue), generation: 1,
                                           nodeId: NodeId(10), localRect: F.cardBounds)
        return RetainedLayerContent(
            key: LayerContentKey(id.rawValue), layerId: id, rootNode: NodeId(10),
            baseBounds: F.cardBounds, baseClip: F.viewport,
            instances: [RenderInstance(rect: [0, 0, 80, 600])], marks: [UInt32(id.rawValue)], zSlot: zSlot,
            targets: [target], overlayLocalRects: [F.cardBounds], glyphPagesMask: 1 << id.rawValue,
            paintedCoverage: .proven(paintedInterval: .vertical(0, 600), paintedBounds: rect)
        )
    }

    private func commit(_ b: PresentBridge, _ spec: RetainedLayerSpec, _ content: RetainedLayerContent, _ t: Double,
                        scale: Float = 1) throws -> PresentedFrame {
        b.frameCaptures.append(.eligible(spec: spec, content: content))
        return try #require(b.commitCaptures(viewport: F.viewport, dpiScale: scale, nowS: t))
    }

    @Test func retryClearsOnlyPerPassCaptureState() throws {
        let b = bridge
        let c = content()
        _ = try commit(b, RetainedLayerSpec(id: 1), c, 0)
        b.frameCaptures.append(.eligible(spec: RetainedLayerSpec(id: 2), content: content(2)))
        b.chromePaintSpans.append((NodeId(10), 0, 8, false))
        b.drainedZSlots.append(5)
        b.chromePoseDirty = true
        b.lastAppliedChrome = (NodeId(10), Float(8).bitPattern)
        b.resetRetryPass()
        #expect(b.frameCaptures.isEmpty)
        #expect(b.chromePaintSpans.isEmpty)
        #expect(b.drainedZSlots.isEmpty)
        #expect(!b.chromePoseDirty)
        #expect(b.lastAppliedChrome == nil)
        #expect(b.prevContent(1)?.key == c.key)
        #expect(b.takeBuiltThisFrame())
    }

    @Test func captureDiffPreservesIdentityAndRecoversLostSurface() throws {
        let b = bridge
        let c = content()
        var spec = RetainedLayerSpec(id: 1)
        let first = try commit(b, spec, c, 0)
        #expect(b.prevContent(1)?.key == c.key)
        #expect(b.pinnedGlyphPages == 2)
        #expect(b.takeBuiltThisFrame())
        #expect(!b.takeBuiltThisFrame())
        let same = try commit(b, spec, c, 0.01)
        #expect(same.frameId == first.frameId)
        #expect(same.sceneGen == first.sceneGen)
        spec.translation = Vec2(20, 10)
        spec.resourceFences = [33, 55]
        let moved = try commit(b, spec, c, 0.02)
        #expect(moved.layer(1)?.generation == first.layer(1)?.generation)
        #expect(moved.resourceFences == [33, 55])
        #expect(moved.layer(1)?.snappedTranslation == Vec2(20, 10))
        var changed = c
        changed.targets[0].localRect = PresentRect(0, 0, 50, 50)
        changed.key = 99
        spec.opacity = 0.75
        let next = try commit(b, spec, changed, 0.03)
        #expect(next.layer(1)?.generation == 2)
        #expect(next.layer(1)?.contentId == 99)
        #expect(next.layer(1)?.compositing == .isolatedGroup(groupOpacity: 0.75))
        b.syncSurfaceSwapGen(1)
        b.noteHostFrameEncodedForId(next.frameId, frameSeq: nil, drawableSeq: 55, presentsAt: 100.05)
        b.syncSurfaceSwapGen(2)
        #expect(!b.hasPendingConfirmations)
        let rebuilt = try commit(b, spec, changed, 0.04, scale: 2)
        #expect(rebuilt.surfaceGen == 2)
        #expect(rebuilt.dpiScale == 2)
        #expect(rebuilt.layer(1)?.generation == 2)
        #expect(rebuilt.resourceFences == [33, 55])
    }

    @Test func rejectionRetiresTargetsAndDuplicateDoesNotEvictFirst() throws {
        let b = bridge
        let c = content()
        let spec = RetainedLayerSpec(id: 1)
        func reject(_ duplicate: Bool) -> CapturedLayer {
            .fallback(id: 1, traits: .backdropBlur, reason: .backdropBlur,
                      pose: FallbackPose(scrollDelta: Vec2(0, 50)), duplicateId: duplicate)
        }
        b.frameCaptures = [.eligible(spec: spec, content: c), reject(true)]
        let f = try #require(b.commitCaptures(viewport: F.viewport, dpiScale: 1, nowS: 0))
        #expect(f.layer(1) != nil)
        let report = PresenterFeedback.layerFallback(FallbackRejection(layer: 1, reason: .backdropBlur))
        #expect(b.drainFeedback().contains(report))
        #expect(b.targetGenerationFor(101) == 1)
        b.frameCaptures = [reject(false)]
        let rejected = try #require(b.commitCaptures(viewport: F.viewport, dpiScale: 1, nowS: 0.1))
        #expect(rejected.layers.isEmpty)
        #expect(b.prevContent(1) != nil)
        #expect(b.pinnedGlyphPages == 0)
        #expect(b.fallbackPoseFor(spec).scrollDelta.y == 50)
        #expect(b.drainFeedback().contains(report))
        #expect(b.targetGenerationFor(101) == 2)
        b.commitCaptures(viewport: F.viewport, dpiScale: 1, nowS: 0.2)
        #expect(b.prevContent(1) == nil)
        b.rest(idleRest: false)
        #expect(b.genTableLens == (0, 0))
        #expect(b.targetGenerationFor(101) > 2)
    }

    @Test func retargetDoesNotRepeatImpulse() throws {
        let b = bridge
        var spec = RetainedLayerSpec(id: 1, scroll: .vertical(.vertical(0, 600), initialY: 10),
                                     scrollImpulse: (42, Vec2(0, 100)))
        let first = try commit(b, spec, content(), 0)
        let velocity = try #require(first.layer(1)?.scrollVelocity.y)
        #expect(velocity > 0)
        let next = try commit(b, spec, content(), 0.1)
        let slowed = try #require(next.layer(1)?.scrollVelocity.y)
        #expect(slowed < velocity)
        #expect(next.sceneGen == first.sceneGen)
        spec.scrollImpulse = (43, Vec2(0, 500))
        let faster = try commit(b, spec, content(), 0.1)
        #expect((faster.layer(1)?.scrollVelocity.y ?? 0) > velocity)
    }

    @Test func encodedPoseSettlesExactFrameAcrossNewerPublication() throws {
        let b = bridge
        let spec = RetainedLayerSpec(id: 1, scroll: .vertical(.vertical(0, 600), initialY: 0))
        let first = try commit(b, spec, content(), 0)
        var stream: [RenderInstance] = [], marks: [UInt32] = [], hits: [SIMD4<Float>] = []
        b.saveBaseAndComposite(first, instances: &stream, marks: &marks, overlayHits: &hits, trackMarks: false)
        #expect(!b.alreadyAttemptedArmForCurrentRev)
        b.markArmAttemptedForCurrentRev()
        #expect(b.alreadyAttemptedArmForCurrentRev)
        let (armed, _) = try b.planArmSingleLayer(first, targetSizePx: [640, 480], atlasEpoch: 1, bindingEpoch: 1)
        b.commitArmedPose(armed)
        let second = try #require(b.sendProperty(.scrollDelta(id: 1, delta: Vec2(0, 40)), nowS: 0.016))
        let plan = try b.tryBeginPoseFrame(nowS: 0.016, viewport: F.viewport, dpiScale: 1, targetSizePx: [640, 480],
                                          atlasEpoch: 1, bindingEpoch: 1, overlayHits: &hits)
        #expect(plan.encodedFrameId == second.frameId)
        #expect(b.takePoseBurstHoverRefresh())
        #expect(!b.takePoseBurstHoverRefresh())
        let third = try #require(b.sendProperty(.scrollDelta(id: 1, delta: Vec2(0, 20)), nowS: 0.032))
        #expect(third.frameId != second.frameId)
        b.notePoseSubmitSucceeded(plan.encodedFrameId)
        for seq in 100...102 {
            b.noteHostFrameEncodedForId(plan.encodedFrameId, frameSeq: UInt64(seq), drawableSeq: UInt64(seq),
                                        presentsAt: 100.05)
        }
        var waiting: [UInt64] = [101]
        b.extendWaitingDrawables(&waiting)
        #expect(waiting == [101, 100, 102])
        #expect(!b.applyDrawableOutcome(100, outcome: .discarded))
        #expect(b.applyDrawableOutcome(101, outcome: .presented(100.04)))
        #expect(!b.applyDrawableOutcome(102, outcome: .discarded))
        #expect(b.frameStatus(second.frameId) == .confirmed)
        #expect(b.frameStatus(third.frameId) == .submitted)
        #expect(!b.hasPendingConfirmations)
    }

    @Test func retainedOffsetTracksVirtualRowsAndExpiresRearmAfterCoverageExit() throws {
        let b = bridge
        var c = content()
        c.baseBounds = PresentRect(20, 40, 200, 150)
        c.baseScrollOffset = Vec2(0, 3000)
        let interval = PopulatedRange.vertical(2700, 3450)
        c.paintedCoverage = .proven(paintedInterval: interval, paintedBounds: PresentRect(0, 2700, 200, 750),
                                    culledAny: true)
        c.virtualWindow = VirtualWindowCertificate(
            ownerNode: c.rootNode, listNode: NodeId(11), totalRows: 400, mountedStart: 90, mountedEnd: 115,
            contentOrigin: Vec2(20, 40), viewport: F.viewport, listViewportPt: 150,
            scrollMaxYPt: 11_850, maxListOffsetPt: 11_850, edgePt: 262.5,
            mountedStartEndPt: 2700, mountedEndStartPt: 3450, paintedInterval: interval
        )
        let spec = RetainedLayerSpec(id: 1, scroll: .vertical(.vertical(0, 12_000), initialY: 3000))
        let first = try commit(b, spec, c, 0)
        var stream: [RenderInstance] = [], marks: [UInt32] = [], hits: [SIMD4<Float>] = []
        func composite() {
            stream = []
            hits = []
            b.saveBaseAndComposite(first, instances: &stream, marks: &marks, overlayHits: &hits, trackMarks: false)
        }
        composite()
        let (armed, _) = try b.planArmSingleLayer(first, targetSizePx: [640, 480], atlasEpoch: 1, bindingEpoch: 1)
        b.commitArmedPose(armed)
        b.sendProperty(.scrollDelta(id: 1, delta: Vec2(0, 25)), nowS: 0.01)
        let plan = try b.tryBeginPoseFrame(nowS: 0.01, viewport: F.viewport, dpiScale: 1, targetSizePx: [640, 480],
                                          atlasEpoch: 1, bindingEpoch: 1, overlayHits: &hits)
        #expect(plan.projection.y == 25)
        b.notePoseSubmitSucceeded(plan.encodedFrameId)
        b.sendProperty(.scrollDelta(id: 1, delta: Vec2(0, 20)), nowS: 0.02)
        #expect(throws: PoseRejectReason.outsidePaintedCoverage) {
            try b.tryBeginPoseFrame(nowS: 0.02, viewport: F.viewport, dpiScale: 1, targetSizePx: [640, 480],
                                    atlasEpoch: 1, bindingEpoch: 1, overlayHits: &hits)
        }
        #expect(b.wantsLazyPoseArm)
        for _ in 0..<POSE_MAX_REARM_COMMITS {
            composite()
            #expect(b.wantsLazyPoseArm)
        }
        composite()
        #expect(!b.wantsLazyPoseArm)
    }

    @Test func capturePoolLimitsBestFitAndCopyOnWrite() throws {
        let b = bridge
        let spec = RetainedLayerSpec(id: 1)
        var large = content()
        large.instances = Array(repeating: large.instances[0], count: 1_000)
        _ = try commit(b, spec, large, 0)
        _ = try commit(b, spec, large, 0.01)
        #expect(b.pooledInstanceArcCount == 1)
        #expect(b.takePooledInstanceArc(0).capacity == 0)
        #expect(b.takePooledInstanceArc(2).capacity <= 64)
        #expect(b.pooledInstanceArcCount == 1)
        var recycled = b.takePooledInstanceArc(900)
        #expect(recycled.capacity >= 1_000)
        #expect(recycled.isEmpty)
        recycled.append(RenderInstance())
        #expect(large.instances[0].rect.w == 600)
        for _ in 0..<24 { b.capturePool.recycle(large) }
        #expect(b.capturePool.pooledBytes <= 512 << 10)
        #expect(b.pooledInstanceArcCount <= 2)
        #expect(!b.rest(idleRest: true))
        #expect(b.pooledInstanceArcCount == 0)
        #expect(b.prevContent(1)?.instances.count == 1_000)
        b.commitCaptures(viewport: F.viewport, dpiScale: 1, nowS: 0.02)
        #expect(b.rest(idleRest: true))
    }

    @Test func activeTrimDoesNotCancelAnArmRequest() {
        let runtime = Runtime<Void>(state: (), viewport: Vec2(120, 80), pixelScale: 1) { _, _ in el() }
        let bridge = runtime.ensurePresentBridge()
        bridge.requestLazyPoseArm()
        #expect(bridge.wantsLazyPoseArm)
        runtime.trimUnused()
        #expect(bridge.wantsLazyPoseArm)
    }

    @Test func captureBuffersRespectEntryAndByteBudgets() {
        let pool = CaptureBufferPool()
        let rect = PresentRect(0, 0, 80, 600)
        func sample(_ count: Int) -> RetainedLayerContent {
            RetainedLayerContent(key: LayerContentKey(1), layerId: 1, rootNode: NodeId(10),
                baseBounds: rect, baseClip: rect,
                instances: Array(repeating: RenderInstance(), count: count),
                paintedCoverage: .proven(paintedInterval: .vertical(0, 600), paintedBounds: rect))
        }
        for _ in 0..<8 { pool.recycle(sample(32)) }
        #expect(pool.instanceCount == 2)
        #expect(pool.takeInstances(20).capacity >= 32)
        pool.clear()
        let overLimit = (512 << 10) / MemoryLayout<RenderInstance>.stride + 1
        pool.recycle(sample(overLimit))
        #expect(pool.instanceCount == 0)
        #expect(pool.pooledBytes <= 512 << 10)
    }

    @Test func splicesSeparateNeighboringLayersAndPreserveMarksAndSideTables() throws {
        let b = bridge
        b.frameCaptures = [.eligible(spec: RetainedLayerSpec(id: 1), content: content(zSlot: 1)),
                           .eligible(spec: RetainedLayerSpec(id: 2), content: content(2, zSlot: 1))]
        let first = try #require(b.commitCaptures(viewport: F.viewport, dpiScale: 1, nowS: 0))
        var stream = [RenderInstance(), RenderInstance()], marks: [UInt32] = [10, 20], hits: [SIMD4<Float>] = []
        b.saveBaseAndComposite(first, instances: &stream, marks: &marks, overlayHits: &hits, trackMarks: true,
                               surfaceOffsets: [0, 2], shaderOffsets: [1], maskOffsets: [2])
        #expect(marks == [10, 1, 2, 20])
        #expect(b.compositedOffsetForCapture(1, retainedSlot: 1) == 2)
        #expect(b.shifts.baseIndexFor(1) == nil)
        #expect(b.shifts.baseIndexFor(3) == 1)
        b.insertBaseInstancesAtCapture(baseAt: 1, retainedSlot: 1, newSlice: [RenderInstance()], mark: 30)
        #expect(b.shifts.entries.count == 2)
        #expect(b.baseSurfaceOffsets == [0, 3])
        #expect(b.baseShaderOffsets == [2])
        #expect(b.baseMaskOffsets == [3])
        #expect(b.recompositeFromBase(first, instances: &stream, marks: &marks, overlayHits: &hits, trackMarks: true))
        #expect(marks == [10, 1, 30, 2, 20])
        stream[2].rect = [12, 14, 1, 1]
        #expect(b.syncBaseInstancesFromComposited(stream, patched: [2]))
        #expect(b.baseInstances[1].rect.x == 12)
        let chrome = VerticalNativeChromeSpec(viewportSize: [220, 160], maxScroll: [0, 320],
            stripWidth: 8, thumbWidth: 4, widestWidth: 4, edgeGap: 2, inset: 4, minThumb: 32,
            clearBorder: 2, devicePixels: 1)
        b.contents[0].scrollChrome = ArmedScrollChrome(spec: chrome, hitClipPt: NO_CLIP, baseThumbSlot: 2)
        b.contents[1].scrollChrome = ArmedScrollChrome(spec: chrome, hitClipPt: NO_CLIP, baseThumbSlot: 0)
        b.pendingPoseWheel = true
        b.poseBurstNeedsHoverRefresh = true
        b.spliceBaseInstances(baseStart: 1, baseEnd: 2, newSlice: [RenderInstance()], mark: 0)
        #expect(b.pendingPoseWheel && b.poseBurstNeedsHoverRefresh)
        #expect(b.contents[0].scrollChrome?.baseThumbSlot == 2)
        b.spliceBaseInstances(baseStart: 1, baseEnd: 2, newSlice: [], mark: 0)
        #expect(!b.pendingPoseWheel && !b.poseBurstNeedsHoverRefresh)
        #expect(b.contents[0].scrollChrome?.baseThumbSlot == 1)
        #expect(b.contents[1].scrollChrome?.baseThumbSlot == 0)
        #expect(b.baseShaderOffsets == [1])
        #expect(!b.syncBaseInstancesFromComposited(stream, patched: [1]))
        #expect(!b.recompositeFromBase(first, instances: &stream, marks: &marks, overlayHits: &hits, trackMarks: true))
    }

    #if !os(WASI) && canImport(Dispatch)
    @Test func threadedDisconnectRecoversInlineAndDisplayClockPublishesMotion() throws {
        let b = bridge
        var spec = RetainedLayerSpec(id: 1, preferThreaded: true)
        _ = try commit(b, spec, content(), 0)
        #expect(b.isThreaded)
        b.executor.shutdown()
        spec.translation = Vec2(40, 0)
        let recovered = try commit(b, spec, content(), 0.1)
        #expect(!b.isThreaded)
        #expect(recovered.layer(1)?.translation == Vec2(40, 0))
        let received = DispatchSemaphore(value: 0)
        let p = ThreadedPresenter(config: F.config, viewport: F.viewport, dpiScale: 1,
                                  pacing: .displayClock(epoch: ProcessInfo.processInfo.systemUptime)) { frame in
            if (frame.layer(1)?.translation.x ?? 0) > 0 { received.signal() }
        }
        defer { p.shutdown() }
        try p.submitSnapshot(F.snapshot([F.card()]), nowS: 0)
        try p.submitPatch(F.patch(1, .setTranslation(id: 1, target: Vec2(50, 0), spring: F.spring)), nowS: 0)
        #expect(received.wait(timeout: .now() + 5) == .success)
        #expect(p.workerWakeups > 0)
    }
    #endif
}
