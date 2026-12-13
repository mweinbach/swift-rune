// SPDX-License-Identifier: MIT
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Overlay frame selection and submission")
struct OverlayHostFrameTests {
    @Test func prewarmingDoesNotPublishTheFirstDisplayedFrameOrInputReadiness() {
        LaunchMarks.withTestScope {
            LaunchMarks.overlayPresented(prewarm: true)
            LaunchMarks.loopWaits()
            #expect(LaunchMarks.counting())
            #expect(!LaunchMarks.marks().contains { $0.name == "frame.first.presented" || $0.name == "input.ready" })
            LaunchMarks.overlayPresented(prewarm: false)
            #expect(!LaunchMarks.counting())
            LaunchMarks.loopWaits()
            LaunchMarks.overlayPresented(prewarm: false)
            let marks = LaunchMarks.marks().map(\.name)
            #expect(marks.filter { $0 == "frame.first.presented" || $0 == "input.ready" }
                == ["frame.first.presented", "input.ready"])
        }
    }

    private final class Driver: PoseRenderer {
        let gpuPose = PoseGpuState()
        func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool { false }
        func preparePoseResources(_ input: PoseArmInput) -> UInt64? { nil }
        func releasePoseResources() {}
    }

    @Test func loopOnlyStepsKeepTheSubmittedInstanceStreamAndRejectEveryHostBlocker() {
        let alpha = Tween<Float>.linear(from: 0.2, to: 0.85, duration: 2)
        let spec = AppSpec(size: Vec2(150, 80), state: 0) { _, _ in
            col().sizeFull().child(el().key("badge").size(42, 20).bg(.white).liveOpacity(alpha.binding))
        }
        let runtime = WebAppHost(spec: spec).runtime
        let device = Driver()
        var builds = 0
        func draw(_ tick: Int, _ gate: OverlayLoopGate) -> RenderFrame {
            let now = Double(tick) / 60
            return runtime.overlayHostFrame(device, at: now, gate: gate) {
                builds += 1
                return runtime.renderFrame(at: now)
            }
        }
        let first = draw(0, .init(firstSurfaceFrame: true))
        let next = draw(1, .init())
        #expect(next.instanceStream?.patchBase == first.instanceStream?.generation)
        #expect(next.instanceStream?.patched == [0])
        #expect(next.instances[0].fill.w > first.instances[0].fill.w)
        #expect(builds == 1)
        let blocked: [OverlayLoopGate] = [
            .init(dirty: true), .init(inputWaiting: true), .init(hidden: true),
            .init(prewarm: true), .init(firstSurfaceFrame: true), .init(awaitingFrame: true),
            .init(hasCompositor: true), .init(appWakePending: true), .init(nativeBlocking: true)
        ]
        for (index, gate) in blocked.enumerated() {
            _ = draw(index + 2, gate)
            #expect(builds == index + 2)
        }
        runtime.retainedHostTouch.touchedWheel()
        _ = draw(11, .init())
        #expect(builds == 11)
        let resumed = draw(12, .init())
        #expect(builds == 11)
        #expect(resumed.instanceStream?.patched == [0])
        #expect(runtime.retainedHostSubmission == nil)
    }

    #if (os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL)
    @Test func quietTimerComparesSubmittedPixelsAndNeverReusesAFailedOrHiddenFrame() throws {
        let viewport = Vec2(80, 48)
        let spec = OverlaySpec(name: "timer", size: viewport, makeState: { 0 }) { count, _ in
            el().sizeFull().bg(count == 0 ? .white : .black)
        }
        var polls = 0
        let handle = OverlayHandle(configured: ConfiguredOverlay(spec: spec).poll { state, _, tx in
            polls += 1
            tx.wakeAfter(0.1)
            if polls == 3 {
                state += 1
                tx.instant()
                return true
            }
            return false
        }, inCanvas: true)
        handle.show()
        defer { handle.close() }
        try withTestGLTarget { (renderer, target) throws in
            func draw(_ at: Double, timer: Bool = true, submit: Bool = true) throws -> Bool {
                let batch = try #require(handle.desktopRenderFrame(at: at, viewport: viewport, scale: 1,
                                                                  renderer: renderer, timer: timer))
                #expect(batch.nextWake != nil)
                if submit && !batch.unchanged {
                    _ = try target(80, 48) {
                        try handle.desktopDraw(batch.frame, at: at, renderer: renderer)
                    }
                    handle.desktopSubmitted(batch.frame, scale: 1, renderer: renderer)
                }
                return batch.unchanged
            }
            #expect(try !draw(0, timer: false))
            #expect(try draw(0.2))
            #expect(try !draw(0.4))
            #expect(try draw(0.6))
            #expect(handle.surfaceStats.frameCount == 2)
            #expect(try !draw(0.8, timer: false, submit: false))
            #expect(try !draw(1))
            #expect(try draw(1.2))
            handle.hide()
            handle.show()
            #expect(try !draw(1.4))
            #expect(polls == 8)
            #expect(handle.surfaceStats.frameCount == 4)
        }
    }
    #endif
}
