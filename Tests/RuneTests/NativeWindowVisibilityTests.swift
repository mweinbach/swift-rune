import Testing
@testable import Rune

@Suite("First drawable visibility and hidden surface transitions")
struct NativeWindowVisibilityTests {
    @Test func aReorderedPanelPresumesTwoFramesUntilAppKitAnswers() {
        var prime = WindowPrime.steady
        #expect(!prime.presumes)
        prime.arm()
        #expect(prime.presumes)
        prime.spend()
        #expect(prime.presumes)
        prime.spend()
        #expect(prime == .steady)
        prime.arm()
        prime.stop()
        #expect(!prime.presumes)
    }

    @Test func nativeOcclusionDoesNotAskForADrawableAfterTheLaunchAllowance() {
        let meter = SurfaceMeter(name: "occlusion")
        var prime = WindowPrime.launching()
        var reads = 0
        func acquire(reported: Bool) -> Result<Int, WindowMissed> {
            let result: Result<Int, WindowMissed> = acquireSurfaceCheckedWith(
                gpuLost: false, width: 64, height: 64, configured: true, reconfigures: 1,
                meter: meter, occluded: prime.occluded(reported: reported),
                getTexture: { reads += 1; return .success(reads) },
                reconfigure: { Issue.record("Occlusion must not reconfigure the surface"); return .success(()) })
            if case .success = result { prime.spend() }
            return result
        }

        #expect(acquire(reported: true) == .success(1))
        #expect(acquire(reported: true) == .success(2))
        #expect(acquire(reported: true) == .failure(.occluded))
        #expect(reads == 2)
        #expect(acquire(reported: false) == .success(3))
        prime.arm()
        #expect(acquire(reported: false) == .success(4))
        #expect(!prime.presumes)
        #expect(acquire(reported: true) == .failure(.occluded))
        #expect(reads == 4)
    }

    @Test func hiddenDrawablesShrinkOnceAndRestoreOnlyUntilConfiguration() {
        var state = HiddenDrawableState.full
        #expect(state.step(.hide) == [.shrink])
        #expect(state.step(.hide) == [])
        #expect(state.step(.wake) == [.restore])
        #expect(state.step(.wake) == [])
        #expect(state.step(.hide) == [.shrink])
        #expect(state.step(.configured) == [])
        #expect(state.step(.wake) == [])
        #expect(state == .full)
        for a in [true, false] {
            for b in [true, false] {
                #expect(HiddenDrawableState.shouldShrinkWindow(launcher: a, releaseGpu: b) == (!a && !b))
                #expect(HiddenDrawableState.shouldShrinkOverlay(drawing: a, releaseNow: b) == (!a && !b))
            }
        }
    }
}
