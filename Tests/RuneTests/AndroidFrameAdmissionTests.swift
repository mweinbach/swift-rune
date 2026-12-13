import Testing
@testable import Rune

@MainActor
@Suite("Android pre-acquisition frame checks", .serialized)
struct AndroidFrameAdmissionTests {
    nonisolated private static func list(highlighted: Bool) -> El<Bool> {
        col().key("list").size(360, 640).bg(highlighted ? .white : .black)
            .scroll(ScrollSpec(stickBottom: false))
            .children((0..<30).map { index in
                el().key("item-\(index)").wFull().h(48)
                    .bg(index.isMultiple(of: 2) ? .white : .black)
            })
    }

    @Test func gestureBeginsAfterCrossingTouchSlopOnTheTopPage() {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        pages.setHostVisible(true)
        pages.setHostFocused(true)
        pages.openPage(.fromApp("root", App(title: "Scroll", size: Vec2(360, 640), state: false) { hot, _ in
            Self.list(highlighted: hot)
        }))
        pages.setViewport(Vec2(360, 640), scale: 2)
        pages.setTouchControls(true)
        pages.stepTopFrame(dt: 0)
        #expect(!pages.topTouchGestureActive)
        pages.touch(id: 1, phase: .started, x: 180, y: 320, timeSeconds: 1)
        #expect(!pages.topTouchGestureActive)
        pages.touch(id: 1, phase: .moved, x: 180, y: 317, timeSeconds: 1.008)
        #expect(!pages.topTouchGestureActive)
        pages.touch(id: 1, phase: .moved, x: 180, y: 296, timeSeconds: 1.016)
        #expect(pages.topTouchGestureActive)
        pages.touch(id: 1, phase: .ended, x: 180, y: 296, timeSeconds: 1.024)
        #expect(!pages.topTouchGestureActive)
    }

    @Test func unchangedDownAndSubSlopMovesDoNotDrawOrReportWork() {
        let runtime = Runtime(state: false, viewport: Vec2(360, 640), pixelScale: 2) { hot, _ in
            Self.list(highlighted: hot)
        }
        runtime.setSystemReducedMotion(true)
        runtime.setTouchControls(true)
        runtime.setSrgbBlend(true)
        let admission = AndroidFrameAdmission()
        var tracker = AndroidPerfHintTracker()
        _ = tracker.start(now: 0, ui: 101)
        var presented = 0
        var reports = 0
        func step(_ now: Double) {
            let frame = runtime.renderFrame(at: now)
            let skipped = admission.unchanged(frame: frame, runtime: runtime, surface: .init(),
                                              surfacePresented: presented > 0, hasCompositor: false,
                                              gpuLost: false, stepAnimating: runtime.isAnimating,
                                              asyncPipelinesPending: false, shaderStatusesChanged: false)
            if !skipped {
                presented += 1
                admission.swapped()
            }
            reports += tracker.complete(now: now, drew: !skipped, ui: 101, drawWall: 1_200_000).count
        }
        step(0)
        #expect(presented == 1 && reports == 1)
        #expect(tracker.start(now: 2, ui: 101) == [.increaseWorkload(cpu: true, gpu: true)])
        runtime.touch(id: 1, phase: .started, at: Vec2(180, 320), time: 2)
        #expect(!runtime.touchGestureActive)
        step(2.004)
        #expect(admission.skipped)
        runtime.touch(id: 1, phase: .moved, at: Vec2(180, 317), time: 2.016)
        #expect(!runtime.touchGestureActive)
        step(2.016)
        #expect(admission.skipped && presented == 1 && reports == 1)
        runtime.touch(id: 1, phase: .moved, at: Vec2(180, 290), time: 2.032)
        #expect(runtime.touchGestureActive)
        #expect(tracker.gestureStart(now: 2.032, ui: 101) == [.increaseWorkload(cpu: true, gpu: true)])
        step(2.034)
        #expect(!admission.skipped && presented == 2 && reports == 2)
        runtime.update { value, _ in value = true }
        step(2.048)
        #expect(!admission.skipped && presented == 3 && reports == 3)
    }

    @Test func onlyHealthyStableReceiptsCanSkip() {
        let runtime = Runtime(state: false, viewport: Vec2(120, 80), pixelScale: 2) { value, _ in
            el().sizeFull().bg(value ? .black : .white)
        }
        runtime.setSystemReducedMotion(true)
        let frame = runtime.renderFrame(at: 0)
        func check(_ gate: AndroidFrameAdmission, presented: Bool = true, compositor: Bool = false,
                   lost: Bool = false, animating: Bool = false, pending: Bool = false,
                   changed: Bool = false, swap: UInt64 = 42, input: RenderFrame? = nil) -> Bool {
            gate.unchanged(frame: input ?? frame, runtime: runtime, surface: .init(swap: swap),
                           surfacePresented: presented, hasCompositor: compositor, gpuLost: lost,
                           stepAnimating: animating, asyncPipelinesPending: pending, shaderStatusesChanged: changed)
        }
        func primed() -> AndroidFrameAdmission {
            let gate = AndroidFrameAdmission()
            #expect(!check(gate, presented: false))
            gate.swapped()
            #expect(check(gate))
            return gate
        }
        let failedSwap = AndroidFrameAdmission()
        #expect(!check(failedSwap, presented: false))
        #expect(!check(failedSwap))
        #expect(!check(primed(), presented: false))
        #expect(!check(primed(), compositor: true))
        #expect(!check(primed(), lost: true))
        #expect(!check(primed(), animating: true))
        #expect(!check(primed(), pending: true))
        #expect(!check(primed(), changed: true))
        #expect(!check(primed(), swap: 43))
        var changedBlend = frame
        changedBlend.srgbBlend.toggle()
        #expect(!check(primed(), input: changedBlend))
        let gate = primed()
        gate.reset()
        #expect(!check(gate))
        let capture = primed()
        runtime.update { _, tx in tx.captureFrame { (_: inout Bool, _, _) in } }
        #expect(!check(capture))
        _ = runtime.takeFrameCaptures()
        let fresh = runtime.renderFrame(at: 0.02)
        #expect(!check(capture, input: fresh))
        capture.swapped()
        #expect(check(capture, input: fresh))
        runtime.update { value, _ in value.toggle() }
        #expect(!check(capture, input: fresh))
        let changed = runtime.renderFrame(at: 0.03)
        #expect(!check(capture, input: changed))
    }
}
