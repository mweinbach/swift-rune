import Testing
@testable import Rune

private func offlineSample(frames: Int = 200, dropped: UInt64 = 0) -> Runecap {
    var cap = Runecap()
    cap.identity.viewportPt = SIMD2(800, 600)
    cap.coverage.droppedOldestFrames = dropped
    cap.coverage.observedFrames = UInt64(frames) + dropped
    cap.timelineElements = [
        .init(id: 1, staticName: "Card", initialQ: .init(0, 0, 8_000, 12_000, 1_000)),
        .init(id: 3, staticName: "Title", initialQ: .init(2_000, 2_000, 2_000, 2_000, 1_000)),
        .init(id: 2, initialQ: .init(2_000, 2_000, 2_000, 2_000, 1_000)),
        .init(id: 9, staticName: "Hairline", initialQ: .init(2_500, 2_000, 0, 2_000, 1_000)),
        .init(id: UInt32.max, staticName: "Track", initialQ: nil)
    ]
    cap.semantic.nodes = [.init(id: 1, role: "button", staticName: "Card", rectQ: SIMD4(0, 0, 8_000, 12_000))]
    for index in 0..<frames {
        let q = Runecap.Quantized(Int32(index * 100), 10_000, 3_000, 4_000, 750)
        let delta = Runecap.TimelineDelta(id: .max, mask: 31, values: q, jump: index == 67 || index == 130)
        var frame = Runecap.TimelineFrame(relMS: -Double(frames - 1 - index) * 10, deltas: [delta])
        if index == 70 { frame.deltas.append(.init(id: .max, mask: 0)) }
        cap.timelineFrames.append(frame)
        cap.frameIntervals.append(.init(frameIndex: UInt64(index) + dropped, dtMS: index == 122 ? 51 : 10))
    }
    return cap
}

@Suite struct CaptureViewerTests {
    @Test func checkpointsMatchLinearReplayAndTrailsSpanDisappearance() throws {
        let cap = offlineSample()
        let analysis = try CaptureAnalysis(bytes: cap.encoded())
        #expect(analysis.checkpointCount == 4 && analysis.checkpointStride == 64)
        #expect(analysis.checkpointBytes <= CaptureAnalysis.maxCheckpointBytes)
        #expect(analysis.initialFocus.landingFrame == 67)
        #expect(analysis.suspiciousFrames.map(\.observedFrame) == [67, 122, 130])
        #expect(analysis.frameHasJump(130) && !analysis.frameHasJump(122))
        var state: Runecap.Quantized?
        for (index, frame) in cap.timelineFrames.enumerated() {
            for delta in frame.deltas { state = delta.applying(to: state) }
            #expect(analysis.frameElements(index).last(where: { $0.id == .max })?.shot == state)
        }
        #expect(analysis.frameDeltas(0).first?.kind == .appeared)
        #expect(analysis.frameDeltas(70).first?.kind == .disappeared)
        #expect(analysis.frameDeltas(71).first?.kind == .appeared)
        let movement = try #require(analysis.frameDeltas(130).first)
        #expect(movement.kind == .moved && movement.dx == 1 && movement.dOpacity == 0)
        let trail = analysis.elementTrail(id: .max, centerFrame: 70, halfWindow: 6)
        #expect(trail.count == 12)
        #expect(trail.first?.localFrame == 64 && trail.last?.localFrame == 76)
        #expect(trail.filter(\.jump).map(\.localFrame) == [67])
        #expect(analysis.frameDeltas(-1).isEmpty && analysis.frameDeltas(201).isEmpty)
        #expect(analysis.frameElements(Int.max) == analysis.frameElements(199))
    }

    @Test func checkpointsRespectAggregateByteLimit() {
        var cap = offlineSample(frames: 1_280)
        for id in 10..<10_000 {
            cap.timelineElements.append(.init(id: UInt32(id), initialQ: .init(0, 0, 100, 100, 500)))
        }
        let analysis = CaptureAnalysis(cap)
        #expect(analysis.checkpointStride > 64 && analysis.checkpointBytes <= CaptureAnalysis.maxCheckpointBytes)
        #expect(analysis.frameElements(1_278).last?.shot.rect.x == 127_800)
    }

    @Test func earlierTelemetryLandsAtOldestGeometryWithGap() throws {
        var cap = offlineSample(dropped: 150)
        cap.frameIntervals.insert(.init(frameIndex: 12, dtMS: 97), at: 0)
        cap.frameIntervals.insert(.init(frameIndex: 8, dtMS: 1_221), at: 0)
        let analysis = CaptureAnalysis(cap)
        #expect(analysis.summary.idleGapCount == 1)
        #expect(analysis.initialFocus.geometryGap)
        #expect(analysis.initialFocus.target?.observedFrame == 12)
        #expect(analysis.initialFocus.landingFrame == 0)
        #expect(analysis.frameIntervalMS(0) == 10)
        #expect(analysis.nextSuspiciousRetained(from: 0, direction: -1) == 130)
        var viewer = CaptureViewer(runecap: cap)
        viewer.dispatch(.jumpNextSuspicious(1))
        #expect(viewer.loaded?.frame == 67 && viewer.loaded?.selectedElement == UInt32.max)
        viewer.dispatch(.jumpFirstSuspicious)
        #expect(viewer.loaded?.frame == 0)
    }

    @Test func hitTestingCyclesSmallestFirstAndClearsStaleOverlap() throws {
        var viewer = CaptureViewer(runecap: offlineSample())
        let size = SIMD2<Float>(440, 360)
        let tx = CaptureAnalysis.StageTransform.fit(viewport: SIMD2(800, 600), stage: size, pad: 20)
        let point = tx.pointToStage(SIMD2(26, 25))
        #expect(tx.viewportStageRect == SIMD4(20, 30, 400, 300))
        #expect(tx.stageToViewport(point) == SIMD2(26, 25))
        #expect(tx.stageToViewport(SIMD2(.nan, 100)) == nil)
        #expect(tx.stageToViewport(.zero) == nil)
        let loaded = try #require(viewer.loaded)
        #expect(loaded.analysis.hitTestStage(localFrame: 67, point: point, transform: tx) == [9, 2, 3, 1])
        let click = CaptureViewer.Event.stageClick(point: point, stageSize: size)
        viewer.dispatch(click)
        #expect(viewer.loaded?.selectedElement == 9)
        viewer.dispatch(click)
        #expect(viewer.loaded?.selectedElement == 2)
        viewer.dispatch(.cycleOverlap)
        #expect(viewer.loaded?.selectedElement == 3)
        viewer.dispatch(.selectElement(1))
        viewer.dispatch(.cycleOverlap)
        #expect(viewer.loaded?.selectedElement == 9)
        viewer.dispatch(.stepFrame(1))
        #expect(viewer.loaded?.overlapCandidates == [] && viewer.loaded?.overlapIndex == 0)
        viewer.dispatch(.stageClick(point: .zero, stageSize: size))
        #expect(viewer.loaded?.selectedElement == nil)
    }

    @Test func timersAreFencedAndPlayRestartsAtNewCadence() throws {
        var viewer = CaptureViewer(runecap: offlineSample())
        viewer.dispatch(.seekFrame(Int.max))
        #expect(viewer.loaded?.frame == 199)
        let effects = viewer.dispatch(.togglePlay(now: 1))
        guard case let .playing(first, due, cadence) = viewer.loaded?.playback else {
            Issue.record("Playback failed to start")
            return
        }
        #expect(cadence == .hz240)
        #expect(effects.array == [.redraw, .wakeAt(1 + 1 / 240)])
        #expect(viewer.dispatch(.timerDue(first, now: due - 0.001)).isEmpty)
        viewer.dispatch(.timerDue(first, now: due))
        #expect(viewer.loaded?.frame == 0)
        viewer.dispatch(.setCadence(.captured, now: 2))
        guard case let .playing(second, next, _) = viewer.loaded?.playback else {
            Issue.record("Playback failed to restart")
            return
        }
        #expect(first != second && next == 2.01)
        #expect(viewer.dispatch(.timerDue(first, now: 3)).isEmpty)
        let late = viewer.dispatch(.timerDue(second, now: 4))
        #expect(late.array == [.redraw, .wakeAt(4 + 1 / 480)])
        #expect(viewer.loaded?.frame == 1)
        viewer.dispatch(.stepFrame(Int.min))
        #expect(viewer.loaded?.frame == 0 && viewer.loaded?.playback == .paused)
        #expect(viewer.dispatch(.timerDue(second, now: 6)).isEmpty)
        #expect(CaptureViewer.PlaybackCadence.slowMo4x.stepSeconds(observedIntervalMS: 600) == 1)
        #expect(CaptureViewer.PlaybackCadence.captured.stepSeconds(observedIntervalMS: 0.1) == 0.001)
    }

    @Test func malformedAndZeroFrameCapturesCanBeReplaced() throws {
        var viewer = CaptureViewer(bytes: [12], sourceLabel: "incomplete")
        guard case .error(let label, _) = viewer.state else {
            Issue.record("Expected an error state")
            return
        }
        #expect(label == "incomplete")
        #expect(viewer.dispatch(.togglePlay(now: 0)).isEmpty)
        let cap = offlineSample(frames: 0)
        viewer.dispatch(.loadBytes(try cap.encoded(), sourceLabel: "paused"))
        let loaded = try #require(viewer.loaded)
        #expect(loaded.tab == .semantics)
        #expect(loaded.currentRetainedFrame == nil && loaded.cachedDeltas.isEmpty)
        #expect(loaded.cachedElements.map(\.id) == [1])
        #expect(viewer.dispatch(.togglePlay(now: 1)).isEmpty)
        viewer.dispatch(.loadRunecap(offlineSample(frames: 4)))
        #expect(viewer.loaded?.frame == 3 && viewer.loaded?.tab == .deltas)
    }
}
