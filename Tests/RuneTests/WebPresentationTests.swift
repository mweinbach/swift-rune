import Testing
@testable import Rune

@Suite("Retained canvas frame decisions")
struct WebPresentationTests {
    @Test func fullActivityIsLatchedOverWheelUntilConsumed() {
        var touch = WebFrameTouch.untouched
        #expect(touch.isUntouched)
        touch.markWheel()
        #expect(touch == .wheelOnly)
        let clean = touch.markFullIf(false)
        #expect(!clean)
        #expect(touch.take() == .wheelOnly)
        touch.markWheel()
        let dirty = touch.markFullIf(true)
        #expect(dirty)
        touch.markWheel()
        #expect(touch.take() == .full)
        #expect(touch.isUntouched)
    }

    @Test func onlyCleanGPUDrawsCanUsePose() {
        let ready = WebPoseGate(draw: .gpu, touch: .wheelOnly, hasActiveRetained: true, runtimeAllowsPose: true)
        #expect(WebMath.decideWebFramePath(ready) == .poseOnly)
        var idle = ready
        idle.touch = .untouched
        #expect(WebMath.decideWebFramePath(idle) == .poseOnly)
        func rejects(_ change: (inout WebPoseGate) -> Void) {
            var gate = ready
            change(&gate)
            #expect(WebMath.decideWebFramePath(gate) == .full)
        }
        for mode in [WebDrawMode.cpu(.cpuOnly), .handingOver, .contextLost, .terminalFailed, .moving] {
            rejects { $0.draw = mode }
        }
        rejects { $0.touch = .full }
        rejects { $0.hasActiveRetained = false }
        rejects { $0.runtimeAllowsPose = false }
        rejects { $0.checkingGPU = true }
        rejects { $0.compositorAnimating = true }
        rejects { $0.compositorDrawsOwn = true }
        rejects { $0.srgbMatches = false }
        rejects { $0.inCanvasDirty = true }
    }

    @Test func armingRequiresCompleteSupportedDraws() {
        let ready = WebPoseArmGate(hasActiveRetained: true, surfaceSize: [800, 600])
        #expect(WebMath.canAttemptWebPoseArm(ready))
        func rejects(_ change: (inout WebPoseArmGate) -> Void) {
            var gate = ready
            change(&gate)
            #expect(!WebMath.canAttemptWebPoseArm(gate))
        }
        rejects { $0.isLoopFrame = true }
        rejects { $0.hasActiveRetained = false }
        rejects { $0.hasDirtyImages = true }
        rejects { $0.compositorDrawsOwn = true }
        rejects { $0.checkingGPU = true }
        rejects { $0.surfaceSize.x = 0 }
        rejects { $0.surfaceSize.y = 0 }
        rejects { $0.hasSurfaces = true }
        rejects { $0.hasElementShaders = true }
        rejects { $0.hasLayerMasks = true }
        rejects { $0.hasMaterials = true }
        rejects { $0.hasPendingCaptures = true }
    }

    @Test func quietTimerCacheCannotReusePosedOrBusyFrames() {
        for mask in 0 ..< 64 {
            let result = WebMath.shouldRecordPresentedWithPose(
                drawn: mask & 1 == 0, moving: mask & 2 != 0, stale: mask & 4 != 0,
                hasWindowFrame: mask & 8 != 0, poseOnly: mask & 16 != 0, hasBusyRetained: mask & 32 != 0)
            #expect(result == (mask == 0))
        }
    }
}
