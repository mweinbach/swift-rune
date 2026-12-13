import Foundation
import Testing
@testable import Rune

@Suite("Gated frame stages, latency and fast paths")
struct FrameObservationTests {
    private func runtime() -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(8, 6), pixelScale: 1) { _, _ in el().sizeFull().bg(.white) }
    }

    @Test func frameGateLatchesAtRedrawAndDoesNotSplitStagePairs() throws {
        let gate = FrameGate(true)
        gate.setEnabled(true)
        #expect(gate.state().epoch == 0)
        var stages: [FrameStageEvent] = []
        var sequences: [UInt64] = []
        let host = HostObservability(WindowObservability(onFrameObservation: { event in
            switch event {
            case .stage(let stage):
                stages.append(stage)
                if stage.stage == .runtime { gate.setEnabled(false) }
            case .encoded(let frame): sequences.append(frame.seq)
            default: break
            }
        }, onFrameObservationGate: gate), windowKey: "main")
        let reports = FrameReports<Int>(observation: host.observationSlot)
        for expected in UInt64(0)...2 {
            let scope = host.enterFrame(reports)
            if expected == 0 {
                FrameStageEmitter.withStage(.runtime) {}
                #expect(!gate.enabled && reports.wanted)
            } else if expected == 1 {
                #expect(!FrameStageEmitter.isActive && reports.stamp() == nil)
                gate.setEnabled(true)
                FrameStageEmitter.withStage(.runtime) {}
                #expect(reports.stamp() == nil)
            }
            scope.end()
            let number = reports.drawn(at: reports.stamp(), started: 0, updateMs: 0)
            reports.endAttempt(scope.savedAttempt)
            #expect(number == expected)
        }
        #expect(!FrameStageEmitter.isActive)
        #expect(sequences == [0, 2])
        #expect(stages.map(\.stage) == [.redraw, .runtime, .runtime, .redraw, .redraw, .redraw])
        #expect(stages.map(\.boundary) == [.begin, .begin, .end, .end, .begin, .end])
        #expect(stages.map(\.seq) == [0, 0, 0, 0, 2, 2])
        #expect(stages.allSatisfy { $0.window == "main" })
        #expect(gate.state().epoch == 2)
    }

    @Test func nestedDisabledWindowMasksOuterScopeOnceAndRestoresAfterThrow() {
        enum Stop: Error { case done }
        var observations: [FrameObservation] = []
        let outer = HostObservability(WindowObservability(onFrameObservation: { event in
            observations.append(event)
            // Reentrant events in a sink cannot double count this window.
            FrameStageEmitter.emit(.upload, .begin)
        }, onFrameObservationGate: FrameGate(true)), windowKey: "outer")
        let disabled = HostObservability(WindowObservability(
            onFrameStage: { _ in Issue.record("Disabled stage callback") }, onFrameStageGate: FrameGate(false)
        ))
        let reports = FrameReports<Int>(observation: outer.observationSlot)
        let frame = outer.enterFrame(reports)
        for _ in 0..<2 {
            #expect(throws: Stop.self) {
                try disabled.withScopedStages(seq: 5) {
                    #expect(!FrameStageEmitter.isActive)
                    FrameStageEmitter.withStage(.upload) {}
                    throw Stop.done
                }
            }
            #expect(FrameStageEmitter.isActive)
        }
        let masked = FrameStageEmitter.maskOuterScope()
        #expect(!FrameStageEmitter.isActive)
        masked.end()
        FrameStageEmitter.withStage(.encode) {}
        frame.end()
        reports.skipped(.timeout)
        reports.endAttempt(frame.savedAttempt)
        #expect(!FrameStageEmitter.isActive)
        #expect(observations.filter { $0 == .interrupted }.count == 1)
        #expect(observations.compactMap { event -> FrameStage? in
            if case .stage(let stage) = event { return stage.stage }
            return nil
        } == [.redraw, .encode, .encode, .redraw])
        guard case .encoded(let last) = observations.last else { Issue.record("Missing skip"); return }
        #expect(last.seq == 0 && last.skipped == .timeout)
    }

    @Test func sameWindowDisplayLinkLendsHooksAndTimestampsToNestedRedraw() {
        var legacy: [FrameStageEvent] = []
        var observed: [FrameStageEvent] = []
        var order: [String] = []
        let rt = runtime()
        let host = HostObservability(WindowObservability(
            onFrameStage: { legacy.append($0) },
            onFrameObservation: { event in
                switch event {
                case .interrupted: Issue.record("Nested draw under an unnumbered parent")
                case .stage(let stage):
                    observed.append(stage)
                    if stage.stage == .redraw && stage.boundary == .end { order.append("end") }
                case .fastPaths(let paths):
                    #expect(paths.seq == 0 && paths.gateEpoch == 0 && paths.remount.producerID == rt.runtimeId)
                    order.append("paths")
                case .encoded(let frame):
                    #expect(frame.seq == 0 && frame.window == "one")
                    order.append("encoded")
                case .gpuTime, .gpuMeta:
                    Issue.record("No GPU report was submitted by this synthetic scope")
                }
            }, onFrameObservationGate: FrameGate(true)
        ), windowKey: "one")
        let reports = FrameReports<Int>(onFrameEncoded: { _ in order.append("legacy") },
                                        windowKey: "one", observation: host.observationSlot)
        host.withScopedStages(seq: nil) {
            FrameStageEmitter.withStage(.displayLink) {
                let scope = host.enterFrame(reports)
                FrameStageEmitter.withStage(.encode) {}
                scope.end()
                reports.captureFastPaths(runtime: rt)
                reports.drawn(at: 4, started: 3, updateMs: 10)
                reports.endAttempt(scope.savedAttempt)
            }
        }
        #expect(legacy == observed)
        #expect(observed.map(\.seq) == [nil, 0, 0, 0, 0, nil])
        #expect(order == ["end", "paths", "legacy", "encoded"])
    }

    @Test func inputLatencyUsesTheLastDispatchInEachWindowAndRetiresAtLatch() {
        var frames: [FrameEncoded] = []
        var other: [FrameEncoded] = []
        let first = FrameReports<Int>(onFrameEncoded: { frames.append($0) })
        let second = FrameReports<Int>(onFrameEncoded: { other.append($0) })
        first.noteInputDispatch(at: 1)
        second.latchInput()
        second.drawn(at: 1.012, started: 1, updateMs: 2)
        #expect(other[0].inputToFrame == nil)
        first.latchInput()
        first.drawn(at: 1.650, started: 1.640, updateMs: 5)
        first.noteInputDispatch(at: 2)
        first.noteInputDispatch(at: 2.004)
        first.latchInput()
        first.noteInputDispatch(at: 2.010)
        first.drawn(at: 2.012, started: 2.005, updateMs: 2)
        first.latchInput()
        first.drawn(at: 2.025, started: 2.020, updateMs: 2)
        first.latchInput()
        first.noteInputDispatch(at: 2.030)
        first.drawn(at: 2.040, started: 2.035, updateMs: 2)
        first.latchInput()
        first.drawn(at: 2.050, started: 2.045, updateMs: 2)
        first.noteInputDispatch(at: 2.060)
        first.latchInput()
        first.noteInputDispatch(at: 2.060)
        first.unchanged()
        first.latchInput()
        let counts = FrameCacheCounts(memoHits: 3, memoMisses: 7, paintHits: 2, paintMisses: 4)
        first.setCacheCounts(counts)
        first.drawnWithPresent(at: 2.069, presentReturned: 2.070, started: 2.065, updateMs: 1, urgentAdmitted: true)
        #expect(frames.map(\.inputToFrame) == [.milliseconds(650), .milliseconds(8), .milliseconds(15), nil,
                                               .milliseconds(20), nil, .milliseconds(9)])
        #expect(frames[6].cacheCounts == counts && frames[6].urgentAdmitted && frames[6].presentReturned == 2.070)
        first.noteInputDispatch(at: 3)
        first.latchInput()
        first.noteInputDispatch(at: 3.1)
        first.setCacheCounts(counts)
        first.skipped(.covered)
        first.drawn(at: 3.2, started: 3.1, updateMs: 2)
        #expect(frames[7].cacheCounts == nil && frames[8].cacheCounts == nil && frames[8].inputToFrame == nil)
    }

    @Test func pausedObservationPreservesLegacyReportsAndClearsStaleInput() {
        let gate = FrameGate(true)
        var ordered: [FrameEncoded] = []
        let slot = ObservationSlot(gate: gate) {
            if case .encoded(let frame) = $0 { ordered.append(frame) }
        }
        let gated = FrameReports<Int>(observation: slot)
        gated.noteInputDispatch(at: 1)
        gate.setEnabled(false)
        gate.setEnabled(true)
        let saved = gated.beginAttempt(gate.state())
        gated.latchInput()
        gated.drawn(at: 6, started: 6, updateMs: 0)
        gated.endAttempt(saved)
        #expect(ordered[0].inputToFrame == nil)
        gate.setEnabled(false)
        gated.skipped(.covered)
        #expect(gated.nextSeq == 2 && ordered.count == 1)
        var legacy: [FrameEncoded] = []
        let combined = FrameReports<Int>(onFrameEncoded: { legacy.append($0) }, observation: slot)
        for reason in [SurfaceMissed.occluded, .timeout, .outdated, .unconfigured] {
            combined.skipped(FrameSkip(reason))
        }
        combined.unchanged()
        combined.drawn(at: 8, started: 7.9, updateMs: 2)
        #expect(legacy.map(\.skipped) == [.covered, .timeout, .surface, .surface, nil, nil])
        #expect(ordered.count == 1)
        gate.setEnabled(true)
        gated.skipped(.timeout)
        #expect(ordered[1].seq == 2 && ordered[1].skipped == .timeout)
    }

    @Test func remountAndUploadCountersRequireStableProducersAndSaturate() throws {
        let rt = runtime()
        let other = runtime()
        let baseline = rt.fastPathRemountSnapshot()
        rt.virtualRemountDiagnostics.bounded = 8
        rt.virtualRemountDiagnostics.blockers = RemountBlockerCounts(
            multiOrItems: 1, sizingOrEpoch: 2, scrollport: 3, boundaryStyle: 4,
            interiorHazard: 5, crossBoundary: 6, postCheck: 7
        )
        let current = rt.fastPathRemountSnapshot()
        #expect(current.blockedTotal == 28 && current.classifiedTotal == 36)
        #expect(rt.stats.boundedRemounts == 8 && rt.stats.remountBlockedPostCheck == 7)
        let delta = try #require(current.checkedDelta(since: baseline))
        #expect(delta.bounded == 8 && delta.blockers == current.blockers)
        #expect(current.checkedDelta(since: other.fastPathRemountSnapshot()) == nil)
        #expect(baseline.checkedDelta(since: current) == nil)
        #expect(RemountBlockerCounts(multiOrItems: .max, postCheck: 1).total == .max)
        let old = UploadFastPathSnapshot(writeCalls: 6, prefixHits: 2, prefixFallbacks: 1)
            .withProducer(deviceEpoch: 3, statsEpoch: 9)
        var next = old
        next.writeCalls = 10
        next.uploadedBytes = 1024
        next.patchedCalls = 1
        next.rejectReasons.guardMismatch = 2
        let updates = try #require(next.checkedDelta(since: old))
        #expect(updates.producerKey == (0, 0))
        #expect(updates.noCandidateCalls == 3 && updates.uploadedBytes == 1024)
        #expect(updates.rejectReasons.guardMismatch == 2)
        #expect(next.checkedDelta(since: old.withProducer(deviceEpoch: 4, statsEpoch: 9)) == nil)
        // The derived no-candidate total decreased despite every raw counter increasing.
        next.prefixHits = 6
        #expect(!next.isMonotonic(from: old))
        #expect(UploadRejectCounts(noShadowBaseline: .max, guardMismatch: 1).total == .max)
    }

    @Test func headlessStepperAndRunnerDeliverBalancedReportsWithRealCacheCounts() throws {
        let gate = FrameGate(true)
        var frames: [FrameEncoded] = []
        var paths: [FrameFastPaths] = []
        var boundaries: [FrameStageEvent] = []
        let app = App<Int>(size: Vec2(12, 8), state: 0) { _, _ in
            el().sizeFull().child(memo("fixed", deps: true) { el().size(4, 4).bg(.white) })
        }.gpuBackend(.software)
            .onFrameObservationWhen(gate) { observation in
                switch observation {
                case .encoded(let frame): frames.append(frame)
                case .stage(let stage): boundaries.append(stage)
                case .fastPaths(let stats): paths.append(stats)
                case .interrupted: Issue.record("Unexpected nested host")
                case .gpuTime, .gpuMeta: Issue.record("A CPU-only stepper has no hardware telemetry")
                }
            }
        let stepper = try app.headlessStepper()
        _ = try stepper.stepFrame()
        gate.setEnabled(false)
        _ = try stepper.stepFrame()
        gate.setEnabled(true)
        stepper.update { state, _ in state += 1 }
        _ = try stepper.stepFrame()
        #expect(frames.map(\.seq) == [0, 2])
        #expect(paths.map(\.seq) == [0, 2] && paths.map(\.gateEpoch) == [0, 2])
        #expect(frames[0].cacheCounts?.memoMisses == 1)
        #expect(frames[1].cacheCounts?.memoHits == 1)
        var args = ToolingArgs()
        args.forceCPU = true
        _ = try HeadlessRunner.run(app, args: args)
        #expect(frames.map(\.seq) == [0, 2, 0] && paths.count == 3)
        #expect(boundaries.filter { $0.stage == .redraw }.map(\.boundary) == [.begin, .end, .begin, .end, .begin, .end])
        var stack: [FrameStage] = []
        for event in boundaries {
            if event.boundary == .begin { stack.append(event.stage) }
            else { #expect(stack.popLast() == event.stage) }
        }
        #expect(stack.isEmpty)
    }
}
