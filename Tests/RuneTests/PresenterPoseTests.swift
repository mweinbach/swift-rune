import Testing
import RuneMotion
@testable import Rune

@Suite("Retained pose planning and scrollbar updates")
struct PresenterPoseTests {
    private let bounds = PresentRect(0, 0, 240, 160)
    private let viewport = PresentRect(0, 0, 320, 240)
    private let interval = PopulatedRange.vertical(0, 480)

    private func armed() -> ArmedPoseLayer {
        let coverage = PaintedCoverage.proven(paintedInterval: interval, paintedBounds: PresentRect(0, 0, 240, 480))
        return ArmedPoseLayer(layerId: 1, layerGeneration: 1, rootNode: NodeId(42), contentKey: 7,
                              sceneGen: 1, surfaceGen: 1, deviceGen: 1, viewport: viewport, dpiScale: 2,
                              baseBounds: bounds, prefixEnd: 2, retainedLen: 12, totalInstances: 16,
                              baseScrollOffset: .zero, paintedCoverage: coverage,
                              atlasEpoch: 10, bindingEpoch: 20, lastFrameId: 1)
    }

    private func input(id: FrameId = 10, y: Float = 120, scale: Float = 2) -> PoseFrameInput {
        let offset = Vec2(0, y)
        let sample = LayerSample(id: 1, contentId: 7, localBounds: bounds, clipRect: viewport,
                                 screenBounds: bounds, visibleBounds: bounds, populatedScroll: .vertical(0, 800),
                                 scrollOffset: offset, snappedScrollOffset: offset, generation: 1)
        return PoseFrameInput(frameId: id, sceneGen: 1, surfaceGen: 1, deviceGen: 1, viewport: viewport,
                              dpiScale: scale, targetSizePx: SIMD2(UInt32(320 * scale), UInt32(240 * scale)),
                              atlasEpoch: 10, bindingEpoch: 20, sample: sample)
    }

    @Test func admissionAndCoverageReconciliation() throws {
        var state = PoseFastPathState.full, telemetry = PoseTelemetry()
        func step(_ event: PoseFastPathEvent) -> PoseFastPathEffect {
            stepPoseFastPath(&state, event: event, telemetry: &telemetry)
        }
        #expect(step(.arm(armed())) == .none)
        for (i, y) in [Float(40), 120, 320].enumerated() {
            let id = FrameId(10 + UInt64(i))
            let event = step(.beginPose(input(id: id, y: y)))
            let plan = try #require(state.pendingPlan)
            #expect(event == .drawPose(plan))
            #expect(plan.encodedFrameId == id)
            #expect(plan.prefixEnd == 2 && plan.retainedStart == 2)
            #expect(plan.retainedEnd == 14 && plan.totalInstances == 16)
            #expect(plan.projection == [0, y * 2, 0, 0])
            #expect(plan.projection.x.bitPattern == 0)
            #expect(plan.scissorPx == [0, 0, 480, 320])
            #expect(state.armed == nil)
            #expect(step(.submitSucceeded(encodedFrameId: id)) == .none)
            #expect(state.armed?.lastFrameId == id)
            #expect(state.armed?.lastScrollOffset == Vec2(0, y))
        }
        #expect(telemetry.poseOnlyFrames == 3)
        #expect(telemetry.poseOnly16bWrites == 3)
        #expect(telemetry.poseOnlyBytesWritten == 3 * POSE_PROJECTION_UNIFORM_BYTES)
        #expect(telemetry.rejectedTotal == 0)
        #expect(step(.beginPose(input(y: 340))) == .requestFullCommit(
            authoritativeOffset: Vec2(0, 340), residualDelta: .zero, reason: .outsidePaintedCoverage
        ))
        #expect(state == .reconcile(authoritativeOffset: Vec2(0, 340), residualDelta: .zero,
                                    reason: .outsidePaintedCoverage))
        #expect(telemetry.admissionRate == 0.75)
    }

    @Test func overlappingAndMismatchedSubmissionsRetireActualFrame() {
        let retire = PoseFastPathEffect.retireEncodedPose(encodedFrameId: 10, releaseGpu: true)
        let cases: [PoseFastPathEvent] = [
            .submitSucceeded(encodedFrameId: 99), .submitFailed(encodedFrameId: 99, reason: .submitFailed),
            .beginPose(input(id: 11)), .invalidate(reason: .surfaceOrDeviceLost, authoritativeOffset: nil,
                                                residualDelta: .zero)
        ]
        for event in cases {
            var state = PoseFastPathState.armed(armed()), telemetry = PoseTelemetry()
            stepPoseFastPath(&state, event: .beginPose(input()), telemetry: &telemetry)
            let effect = stepPoseFastPath(&state, event: event, telemetry: &telemetry)
            #expect(effect == retire)
            #expect(state == .full)
            #expect(telemetry.poseOnlyFrames == 0 && telemetry.rejectedTotal == 1)
        }
    }

    @Test func invalidationsRespectPaintEpochsSubtreeAndViewport() {
        func rejected(_ layer: ArmedPoseLayer, _ input: PoseFrameInput, _ expected: PoseRejectReason) {
            var state = PoseFastPathState.full, telemetry = PoseTelemetry()
            stepPoseFastPath(&state, event: .arm(layer), telemetry: &telemetry)
            if state.armed != nil {
                stepPoseFastPath(&state, event: .beginPose(input), telemetry: &telemetry)
            }
            #expect(telemetry.rejectionCount(expected) == 1)
            #expect(state.pendingPlan == nil)
        }
        let base = input()
        var layer = armed()
        layer.retainedLen = UInt32(POSE_MAX_RETAINED_INSTANCES) + 1
        rejected(layer, base, .resourceBudgetExceeded)
        layer = armed()
        layer.paintedCoverage.enclosingLayerDepth = 1
        rejected(layer, base, .enclosingLayer)
        layer = armed()
        layer.paintedCoverage.hasInnerLayersOrEffects = true
        rejected(layer, base, .innerLayersOrEffects)
        layer = armed()
        layer.paintedCoverage.hasPoseBlockingDescendants = true
        rejected(layer, base, .unsupportedSubtree)
        var bad = input()
        bad.atlasEpoch += 1
        rejected(armed(), bad, .atlasOrBindingChanged)
        bad = base
        bad.deviceGen = 2
        rejected(armed(), bad, .generationMismatch)
        bad = base
        bad.sample.contentId = nil
        rejected(armed(), bad, .generationMismatch)
        bad = base
        bad.viewport.w -= 1
        rejected(armed(), bad, .viewportOrDpiChanged)
        bad = base
        bad.sample.snappedTranslation = Vec2(1, 0)
        layer = armed()
        layer.paintedCoverage.fixedViewportBox = true
        rejected(layer, bad, .nonDirectCompositing)
        let projection = computePoseProjectionFromBase(bad.sample, baseScrollOffset: Vec2(0, 100), dpiScale: 2)
        #expect(projection == [-2, 40, 0, 0])
    }

    @Test func conservativeClipProofAndIntegerScissors() throws {
        let outer: SIMD4<Float> = [0, 0, 100, 100]
        var good = [RenderInstance(clip: outer), RenderInstance.endLayer()]
        #expect(normalizeOuterClipChecked(&good, outerClipPx: outer, outerClipWasOpen: false) == .provenFixedRect)
        #expect(good[0].clip == NO_CLIP)
        #expect(sliceHasLayersOrEffects(good))
        #expect(!sliceHasLayersOrEffects(good.prefix(1)))
        let ambiguous = [RenderInstance(clip: [0, 20, 40, 60]), RenderInstance(clip: outer, fade: [0, 0, 0, 1])]
        for item in ambiguous {
            var stream = [RenderInstance(clip: outer), item]
            let copy = stream
            #expect(normalizeOuterClipChecked(&stream, outerClipPx: outer, outerClipWasOpen: false)
                    == .ambiguousOuterClip)
            #expect(stream == copy)
        }
        let scissor = try outerClipToIntegerScissor([-5, 2.001, 40, 300], targetSize: [120, 120])
        #expect(scissor == [0, 2, 40, 118])
        #expect(throws: PoseRejectReason.fractionalOuterClip) {
            try outerClipToIntegerScissor([0.25, 0, 100, 100], targetSize: [120, 120])
        }
        #expect(throws: PoseRejectReason.emptyOrClippedOut) {
            try outerClipToIntegerScissor([0, 0, .nan, 100], targetSize: [120, 120])
        }
    }

    @Test func unpaintedIntervalsTrimBothSidesAndRejectHoles() {
        let populated = PopulatedRange.vertical(0, 1000)
        let spec = RetainedLayerSpec(id: 1).withScroll(.vertical(populated, initialY: 200))
        let start = OpenRetainedCapture(nodeIndex: 1, rootNode: NodeId(42), spec: spec,
                                        baseBounds: PresentRect(20, 40, 200, 160), baseClip: viewport,
                                        dpiScale: 2, bakedScrollOffset: Vec2(0, 200), provenInterval: populated,
                                        scrollAxesMask: POSE_AXIS_Y)
        var capture = start
        capture.noteUnpaintedLocal([10, 0, 190, 90])
        capture.noteUnpaintedLocal([10, 640, 190, 1000])
        #expect(capture.culledAny)
        #expect(capture.provenInterval == .vertical(90, 640))
        for hole: SIMD4<Float> in [[0, 150, 200, 500], [0, 240, 200, 280]] {
            var partial = start
            partial.noteUnpaintedLocal(hole)
            #expect(partial.provenInterval.minY == partial.provenInterval.maxY)
        }
        var outside = start
        outside.noteUnpaintedPx([540, 480, 680, 680])
        #expect(!outside.culledAny)
        #expect(outside.provenInterval == populated)
        let short = PaintedCoverage.proven(paintedInterval: .vertical(0, 50), paintedBounds: bounds,
                                           culledAny: true)
        #expect(!short.coversScrollOffset(.zero, viewport: bounds.size))
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func nativeThumbUpdatesAndSeparateTelemetry(scale: Float) throws {
        let template = RenderInstance(rect: SIMD4<Float>(214, 6, 4, 44) * scale)
        let spec = VerticalNativeChromeSpec(viewportSize: [220, 160], maxScroll: [0, 320],
                                            stripWidth: 8, thumbWidth: 4, widestWidth: 4, edgeGap: 2,
                                            inset: 4, minThumb: 32, clearBorder: 2, devicePixels: scale)
        let chrome = ArmedScrollChrome(spec: spec, hitClipPt: NO_CLIP, dpiScale: scale, overlay: true,
                                      trackNode: NodeId(100), slotNode: NodeId(101), thumbNode: NodeId(102),
                                      pressNode: NodeId(103), baseThumbSlot: 2, thumbTemplate: template)
        var layer = armed(), state = PoseFastPathState.full, telemetry = PoseTelemetry()
        layer.dpiScale = scale
        layer.scrollChrome = chrome
        stepPoseFastPath(&state, event: .arm(layer), telemetry: &telemetry)
        let eval = try #require(chrome.evaluate(160))
        #expect(ArmedScrollChrome.pressPresentRect(eval) == PresentRect(212, 4, 8, 152))
        #expect(chrome.evaluate(321) == nil)
        for id: FrameId in [2, 3] {
            stepPoseFastPath(&state, event: .beginPose(input(id: id, y: 160, scale: scale)), telemetry: &telemetry)
            let plan = try #require(state.pendingPlan)
            #expect(plan.chromeCount == 1)
            let quad = try #require(plan.chromeQuads().first)
            #expect(quad.slot == 14)
            #expect(quad.instance.rect.y > template.rect.y)
            #expect(quad.instance == eval.thumbInstance)
            let submit = PoseSubmit.withChromeQuads(wroteProjection: true, chromeQuadsWritten: id == 2 ? 1 : 0)
            stepPoseFastPath(&state, event: .submitSucceededWithStats(encodedFrameId: id, submit: submit),
                             telemetry: &telemetry)
        }
        #expect(telemetry.poseOnly16bWrites == 2)
        #expect(telemetry.poseChromeFrames == 2)
        #expect(telemetry.poseChromeQuadWrites == 1)
        #expect(telemetry.poseChromeBytesWritten == 128)
        #expect(telemetry.totalPosePayloadBytes == 160)
        layer.scrollChrome?.baseThumbSlot = 99
        let effect = stepPoseFastPath(&state, event: .arm(layer), telemetry: &telemetry)
        #expect(effect == .releaseGpuBindings)
        #expect(telemetry.rejectionCount(.unsupportedSubtree) == 1)
    }

    @Test func virtualCertificateBoundsPaintRemountAndVisibleRows() {
        var cert = VirtualWindowCertificate(
            ownerNode: NodeId(42), listNode: NodeId(11), commitGen: 3, nodesGen: 5, keysGen: 1,
            layoutGen: 2, extentsGen: 2, totalRows: 400, mountedStart: 90, mountedEnd: 115,
            contentOrigin: Vec2(20, 40), viewport: viewport, dpiScale: 2,
            listViewportPt: 150, scrollMaxYPt: 11_850, maxListOffsetPt: 11_850, edgePt: 262.5,
            mountedStartEndPt: 2_700, mountedEndStartPt: 3_450, paintedInterval: .vertical(2_700, 3_450)
        )
        func admits(_ y: Double, x: Double = 0) -> Bool {
            cert.admitsScrollOffset(scrollX: x, scrollY: y, viewportSize: Vec2(200, 150))
        }
        #expect(cert.validateStatic(rootNode: NodeId(42), viewport: viewport, dpiScale: 2))
        #expect(!cert.validateStatic(rootNode: NodeId(99), viewport: viewport, dpiScale: 2))
        for offset in [3_000.0, 2_962.5, 3_037.5] { #expect(admits(offset)) }
        for offset in [2_962.0, 3_038, -2, .nan, POSE_VIRTUAL_REBASE_LIMIT_PT] { #expect(!admits(offset)) }
        #expect(!admits(3000, x: 4))
        cert.paintedInterval = .vertical(2700, 3165)
        #expect(admits(3014))
        #expect(!admits(3020))
        cert.mountedStart = 0
        cert.mountedEnd = 10
        cert.listTopPt = 50
        cert.mountedStartEndPt = 0
        cert.mountedEndStartPt = 800
        cert.paintedInterval = .vertical(0, 850)
        cert.hasVisibleRowsObserver = true
        cert.observedVisibleEnd = 3
        cert.visibleOffsetMinPt = -.infinity
        cert.visibleOffsetMaxExclPt = 80 - 1e-7
        cert.visibleBottomMinExclPt = 160 + 1e-7
        cert.visibleBottomMaxInclPt = 240 - 1e-7
        #expect(admits(65))
        #expect(admits(129.5))
        #expect(!admits(59))
        #expect(!admits(130.5))
    }
}

extension PresenterPoseTests {
    @Test func captureBoundsUseLogicalOffsetsWhileVisualCoverageChecksBothSamples() throws {
        var cert = VirtualWindowCertificate(
            ownerNode: NodeId(42), listNode: NodeId(11), totalRows: 400, mountedStart: 90, mountedEnd: 115,
            viewport: viewport, dpiScale: 2, listViewportPt: 150, scrollMaxYPt: 11_850, maxListOffsetPt: 11_850,
            edgePt: 262.5, mountedStartEndPt: 2_700, mountedEndStartPt: 3_450,
            paintedInterval: .vertical(2_700, 3_450), offsetMinPt: 2990, offsetMaxPt: 3010, offsetMaxInclusive: false
        )
        let size = Vec2(200, 150)
        for value in [2990.0, 3009.6, 3009.999] {
            #expect(cert.admitsScrollOffset(scrollX: 0, scrollY: value, viewportSize: size))
        }
        for value in [2989.999, 3010] {
            #expect(!cert.admitsScrollOffset(scrollX: 0, scrollY: value, viewportSize: size))
        }
        #expect(cert.admitsVisualScrollOffset(scrollX: 0, scrollY: 3010, viewportSize: size))
        #expect(cert.admits(raw: Vec2(0, 3009.6), snapped: Vec2(0, 3010), viewport: size))
        #expect(!cert.admits(raw: Vec2(0, 3009.6), snapped: Vec2(0, 3040), viewport: size))
        cert.offsetMinPt = 3010
        #expect(!cert.validateStatic(rootNode: NodeId(42), viewport: viewport, dpiScale: 2))
        cert.offsetMaxInclusive = true
        #expect(cert.validateStatic(rootNode: NodeId(42), viewport: viewport, dpiScale: 2))
        cert.offsetMinPt = .nan
        #expect(!cert.validateStatic(rootNode: NodeId(42), viewport: viewport, dpiScale: 2))

        let bounds = ScrollThresholdBounds(scrollMaxYPt: 500, maxPt: 80, maxInclusive: false)
        #expect(bounds.isConstrained)
        #expect(bounds.admits(79.7))
        #expect(!bounds.admits(80))
        #expect(!bounds.admits(.nan))
        #expect(!ScrollThresholdBounds.unconstrained.admits(.infinity))
        #expect(!ScrollThresholdBounds(scrollMaxYPt: -1).admits(0))
        #expect(ScrollThresholdBounds(scrollMaxYPt: 500, minPt: 500).admits(501))
        var layer = armed()
        layer.paintedCoverage = layer.paintedCoverage.withThresholdBounds(bounds)
        var raw = input(y: 79.9)
        raw.sample.snappedScrollOffset.y = 80
        var state = PoseFastPathState.armed(layer), telemetry = PoseTelemetry()
        _ = stepPoseFastPath(&state, event: .beginPose(raw), telemetry: &telemetry)
        let plan = try #require(state.pendingPlan)
        #expect(plan.projection.y == 160)
        _ = stepPoseFastPath(&state, event: .submitSucceeded(encodedFrameId: raw.frameId), telemetry: &telemetry)
        let rejected = stepPoseFastPath(&state, event: .beginPose(input(id: 11, y: 80)), telemetry: &telemetry)
        #expect(rejected == .requestFullCommit(authoritativeOffset: Vec2(0, 80), residualDelta: .zero,
                                                reason: .outsidePaintedCoverage))
    }

    @Test func straddlingRoundedInnerLayerAndOffsetFadeUseOneOuterScope() throws {
        let card: SIMD4<Float> = [10, -8, 190, 28]
        var marker = RenderInstance.beginLayer(bounds: [10, -8, 180, 36], clip: card, spec: LayerSpec(opacity: 0.5))
        marker.fade.w = packClipRadii(clip: card, radii: SIMD4(repeating: 8))
        let fill = RenderInstance(rect: [10, -8, 180, 36], clip: NO_CLIP)
        let labelClip: SIMD4<Float> = [16, 1, 160, 20]
        let fade = packFade(width: [0, 24, 0, 0], origin: [16, 0, 160, 20], clip: labelClip)
        let label = RenderInstance(rect: [16, -4, 80, 16], clip: labelClip, fade: fade)
        let vp = PresentRect(0, 0, 200, 150)
        let content = RetainedLayerContent(key: 1, layerId: 1, rootNode: NodeId(8), baseBounds: vp, baseClip: vp,
            instances: [label, marker, fill, .endLayer()], marks: [3, 4, 5, 6],
            paintedCoverage: .proven(paintedInterval: .vertical(0, 450), paintedBounds: vp))
        for mode in [CompositingMode.direct, .isolatedGroup(groupOpacity: 0.5)] {
            let sample = LayerSample(id: 1, contentId: 1, localBounds: vp, clipRect: vp, screenBounds: vp,
                                     visibleBounds: vp, populatedScroll: .vertical(0, 450), compositing: mode)
            var out: [RenderInstance] = [], marks: [UInt32]? = []
            let inserted = appendSampledLayerInstances(sample, content: content, viewport: vp, dpiScale: 1,
                                                        out: &out, outMarks: &marks)
            try #require(inserted == 6)
            if mode == .direct {
                #expect(marks == [3, 4, 4, 5, 6, 4])
                #expect(out[0].fade == fade)
                #expect(out[1].clip == [0, 0, 200, 150])
            } else {
                #expect(marks == [3, 3, 4, 5, 6, 3])
                #expect(out[0].clip == [0, 0, 200, 150])
                #expect(out[1].fade == fade)
            }
            #expect(out[2].clip == card)
            #expect(out[2].fade.w == marker.fade.w)
            #expect(out[3].clip == NO_CLIP)
            #expect(out[4].primitiveKind == .layerEnd)
            #expect(out[5].primitiveKind == .layerEnd)
        }
        var clipped = label
        #expect(clipFadedInstanceToOuterRect(&clipped, outerClipPx: [0, 5, 200, 150]) != nil)
        #expect(clipped == label)
        #expect(clipFadedInstanceToOuterRect(&clipped, outerClipPx: [0, 24, 200, 150]) == nil)
        #expect(clipped.fade == .zero)
    }
}

extension PresenterPoseTests {
    @Test func onlyContiguousStraddlingRunsGetOuterScopes() throws {
        let viewport = PresentRect(0, 0, 200, 150)
        let rounded: SIMD4<Float> = [0, -24, 200, 120]
        func rect(_ y: Float) -> RenderInstance {
            var value = RenderInstance(rect: [20, y, 12, 16], clip: rounded)
            value.fade.w = packClipRadii(clip: rounded, radii: SIMD4(repeating: 6))
            return value
        }
        let content = RetainedLayerContent(key: 1, layerId: 1, rootNode: NodeId(8),
            baseBounds: viewport, baseClip: viewport,
            instances: [rect(24), rect(-7), rect(-5), rect(60), rect(-7), rect(-22)],
            marks: [1, 2, 3, 4, 5, 6],
            paintedCoverage: .proven(paintedInterval: .vertical(0, 450), paintedBounds: viewport))
        let sample = LayerSample(id: 1, contentId: 1, localBounds: viewport, clipRect: viewport,
            screenBounds: viewport, visibleBounds: viewport, populatedScroll: .vertical(0, 450), compositing: .direct)
        var output: [RenderInstance] = [], marks: [UInt32]? = []
        let n = appendSampledLayerInstances(sample, content: content, viewport: viewport, dpiScale: 1,
                                            out: &output, outMarks: &marks)
        try #require(n == 10)
        #expect(marks == [1, 2, 2, 3, 2, 4, 5, 5, 5, 6])
        #expect(output[0].fade == content.instances[0].fade)
        #expect(output[1].primitiveKind == .layer)
        #expect(output[4].primitiveKind == .layerEnd)
        #expect(output[5].fade == content.instances[3].fade)
        #expect(output[6].primitiveKind == .layer)
        #expect(output[8].primitiveKind == .layerEnd)
        #expect(output[9].fade == .zero)
        #expect(output[9].clip == .zero)
    }
}
