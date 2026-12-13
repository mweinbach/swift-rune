import Testing
@testable import Rune

@Suite("Host routing for retained layers and loop-only frames")
struct RetainedFrameGateTests {
    @Test func wheelTouchDisqualifiesLoopAndUnrelatedInputDominatesBothOrders() {
        var frame = LoopFrame()
        #expect(frame.isUntouched)
        frame.touchedWheel()
        #expect(!frame.isUntouched)
        let loops = frame.onlyLoops()
        #expect(!loops)
        #expect(frame.isUntouched)
        frame.touchedWheel()
        frame.touched()
        let afterWheel = frame.takeTouch()
        #expect(afterWheel == .other)
        frame.touched()
        frame.touchedWheel()
        let afterTouch = frame.takeTouch()
        #expect(afterTouch == .other)
        frame.touchedWheel()
        frame.touchedWheel()
        let wheelOnly = frame.takeTouch()
        let untouched = frame.takeTouch()
        #expect(wheelOnly == .wheelOnly)
        #expect(untouched == .untouched)
    }

    @Test func retainedDecisionChecksAllHostAndRuntimeBlockers() {
        // Every combination of the eight ordinary host blockers. A clean
        // wheel over an armed layer is the only dirty fast path.
        var failures = 0
        for bits in 0..<256 {
            for touch in [TouchKind.untouched, .wheelOnly, .other] {
                let gate = LoopGate(untouched: touch == .untouched, appWakePending: bits & 1 != 0,
                                    hidden: bits & 2 != 0, liveResize: bits & 4 != 0, tracing: bits & 8 != 0,
                                    windowFramePending: bits & 16 != 0, frameMoving: bits & 32 != 0,
                                    compositorAnimating: bits & 64 != 0, nativeBlocking: bits & 128 != 0)
                for controls in 0..<32 {
                    let pose = PoseGate(touch: touch, hasActiveRetained: controls & 1 != 0,
                                        hasBusyRetained: controls & 2 != 0, runtimeAllowsPose: controls & 4 != 0,
                                        compositorDrawsOwn: controls & 8 != 0, srgbMatches: controls & 16 != 0)
                    let expected: FrameDecision
                    if bits == 0 && touch != .other && (controls == 21 || controls == 23) {
                        expected = .poseOnly
                    } else if bits == 0 && touch == .untouched && controls & 2 == 0 {
                        expected = .loopOnly
                    } else {
                        expected = .full
                    }
                    if decideFramePath(gate, pose) != expected { failures += 1 }
                }
            }
        }
        #expect(failures == 0)
    }
}
