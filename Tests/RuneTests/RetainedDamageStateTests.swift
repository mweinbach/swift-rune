import Testing
@testable import Rune

@Suite("Retained drawable lifetime")
struct RetainedDamageStateTests {
    private typealias State = RetainedDamageState
    private typealias Policy = RetainedDamagePolicy

    private func spec(_ x: UInt32 = 512, _ y: UInt32 = 256, bpp: UInt32 = 4, blit: Bool = true) -> RetainedDamageSpec {
        RetainedDamageSpec(size: SIMD2(x, y), format: 1, viewFormat: 1, bytesPerPixel: bpp, needsBlit: blit)
    }

    @Test func successfulFramesPrimeAndOnlyMatchingGeometryCanRestore() {
        let a = spec(blit: false), b = spec(), c = spec(513)
        let epoch = ContinuousClock.now
        var state = State.cold
        func step(_ event: State.Event) -> State.Effect { state.step(event, policy: .standard, now: epoch) }
        #expect(step(.arm(a, pixels: 32)) == .primeDirect)
        #expect(step(.arm(a, pixels: 32)) == .primeDirect)
        #expect(state.allocated == nil)
        #expect(step(.missed) == .none && state == .cold)
        #expect(step(.arm(a, pixels: 1)) == .primeDirect)
        #expect(step(.finish(partial: false)) == .none)
        #expect(step(.arm(a, pixels: 1)) == .allocate)
        state.install(a, now: epoch)
        #expect(state.allocated == a)
        #expect(step(.finish(partial: false)) == .none)
        #expect(state == .current(a, sincePartial: 1, lastPartialAt: epoch))
        #expect(step(.arm(a, pixels: 1)) == .reuse)
        #expect(step(.arm(b, pixels: 1)) == .allocate)
        state.install(b)
        #expect(step(.arm(a, pixels: 1)) == .reuse)
        #expect(step(.arm(c, pixels: 1)) == .primeDirect)
        #expect(state.allocated == nil)
        #expect(step(.activeTrim) == .none && state == .priming(c))
        #expect(step(.idleTrim) == .none && state == .cold)
    }

    @Test func largeAppleTargetsRequireEightSmallPresentedFrames() {
        let large = spec(2048, 2048), pixels = UInt64(2048 * 2048) / 5
        var state = State.cold
        let epoch = ContinuousClock.now
        func step(_ event: State.Event) -> State.Effect { state.step(event, policy: .appleTbdr, now: epoch) }
        #expect(large.smallArea(pixels) && !large.smallArea(pixels + 1))
        #expect(!large.smallArea(0))
        for i in 0..<8 {
            #expect(step(.arm(large, pixels: pixels)) == .primeDirect)
            #expect(step(.arm(large, pixels: pixels)) == .primeDirect)
            #expect(step(.finish(partial: false)) == .none)
            #expect(state == .gated(large, streak: i + 1, armed: false))
        }
        #expect(step(.arm(large, pixels: pixels)) == .allocate)
        state.install(large)
        #expect(step(.finish(partial: true)) == .none)
        #expect(step(.arm(large, pixels: pixels + 1)) == .none)
        #expect(state.allocated == large)
        #expect(step(.missed) == .none)
        #expect(state == .behind(large, frames: 1, sincePartial: 1, behindSince: epoch, lastPartialAt: epoch))
        #expect(step(.arm(large, pixels: 1)) == .reuse)
        #expect(step(.finish(partial: true)) == .none)
        #expect(state == .current(large, sincePartial: 0, lastPartialAt: epoch))
        #expect(step(.arm(spec(3000, 3000), pixels: 1)) == .none)
        #expect(state == .cold)
        #expect(step(.arm(large, pixels: 1)) == .primeDirect)
        #expect(step(.finish(partial: false)) == .none)
        #expect(step(.arm(large, pixels: pixels + 1)) == .none)
        #expect(state == .cold)
        #expect(step(.arm(spec(2048, 1024), pixels: pixels + 1)) == .primeDirect)
        #expect(step(.finish(partial: false)) == .none)
        #expect(step(.arm(spec(2048, 1024), pixels: pixels + 1)) == .allocate)
    }

    @Test func staleAndInactiveTargetsExpireOnIndependentClocks() {
        for (apple, side, threshold): (Bool, UInt32, Int) in [(true, 2048, 16), (true, 512, 16), (false, 2048, 16)] {
            let target = spec(side, side)
            var state = State.current(target, sincePartial: 0)
            for _ in 1..<threshold { state.step(.missed, apple: apple) }
            #expect(state.allocated == target)
            state.step(.missed, apple: apple)
            #expect(state == .cold)
            state.install(target)
            for _ in 0..<15 {
                state.step(.begin, apple: apple)
                state.step(.finish(partial: false), apple: apple)
            }
            state.step(.activeTrim, apple: apple)
            #expect(state.allocated == target)
            state.step(.begin, apple: apple)
            state.step(.finish(partial: false), apple: apple)
            var current = state
            state.step(.activeTrim, apple: apple)
            #expect(state == .cold)
            current.step(.begin, apple: apple)
            current.step(.finish(partial: true), apple: apple)
            current.step(.activeTrim, apple: apple)
            #expect(current.framesSincePartial == 0)
            current.step(.idleTrim, apple: apple)
            #expect(current.allocated == nil)
        }
    }

    @Test func standardUsesSameReleaseThresholdAtAllSizes() {
        for (width, expected): (UInt32, Int) in [(1920, 16), (2048, 16), (2049, 16)] {
            let target = spec(width, 1024)
            var state = State.current(target, sincePartial: 0)
            for _ in 1..<expected { state.step(.missed, policy: .standard) }
            #expect(state.allocated == target)
            state.step(.missed, policy: .standard)
            #expect(state == .cold)
        }
    }

    @Test func quietCopiesExpireAtFourSecondsAndPartialDrawsResetTime() {
        let target = spec(), start = ContinuousClock.now
        var state = State.cold
        state.install(target, now: start)
        state.step(.missed, policy: .standard, now: start + .seconds(3))
        state.step(.activeTrim, policy: .standard, now: start + .milliseconds(3999))
        #expect(state.allocated == target)
        state.step(.activeTrim, policy: .standard, now: start + .seconds(4))
        #expect(state == .cold)

        state.install(target, now: start)
        state.step(.finish(partial: true), policy: .standard, now: start + .seconds(6))
        state.step(.begin, policy: .standard, now: start + .seconds(8))
        state.step(.finish(partial: false), policy: .standard, now: start + .seconds(9))
        state.step(.activeTrim, policy: .standard, now: start + .milliseconds(9999))
        #expect(state.allocated == target && state.framesSincePartial == 1)
        state.step(.activeTrim, policy: .standard, now: start + .seconds(10))
        #expect(state == .cold)
    }

    @Test func pixelAndMemoryAccountingSaturateAndHandleTranslucentClears() {
        let maxRect = SIMD4<UInt32>(0, 0, .max, .max)
        #expect(Policy.armedPixels([maxRect, maxRect], size: SIMD2(repeating: .max)) == .max)
        #expect(Policy.armedPixels([SIMD4(9, 9, 30, 4), SIMD4(15, 9, 1, 1)], size: SIMD2(10, 10)) == 1)
        #expect(spec(.max, .max, bpp: 16).logicalBytes == .max)
        #expect(Policy.validateArm(clearColor: .zero, width: 1, height: 1) == nil)
        #expect(Policy.validateArm(clearColor: SIMD4(1, 0, 0, 0), width: 1, height: 1) == "clear")
        #expect(Policy.restoreViaCopy(copyDestination: true, metal: false))
        #expect(!Policy.restoreViaCopy(copyDestination: true, metal: true))
        #expect(!Policy.restoreViaCopy(copyDestination: false, metal: false))
    }

    @Test func scrollUsesTwoFramesButStillHonorsTheMobileCap() {
        let target = spec(2560, 1440), huge = spec(4096, 4096)
        var state = State.cold
        #expect(state.step(.arm(target, pixels: 900_000), policy: .mobileTbdr) == .none)
        #expect(state.step(.armScroll(target), policy: .mobileTbdr) == .primeDirect)
        #expect(state.step(.armScroll(target), policy: .mobileTbdr) == .primeDirect)
        state.step(.finish(partial: false), policy: .mobileTbdr)
        #expect(state.step(.armScroll(target), policy: .mobileTbdr) == .allocate)
        state.install(target)
        #expect(state.step(.armScroll(target), policy: .mobileTbdr) == .reuse)
        #expect(state.step(.armScroll(huge), policy: .mobileTbdr) == .none)
        #expect(state.allocated == nil)
    }

    @Test func sustainedUnfocusRetiresAndSuppressesAllocationUntilRefocus() {
        var state = State.cold
        let target = spec(), start = ContinuousClock.now
        state.install(target, now: start)
        state.step(.finish(partial: true), policy: .standard, now: start)
        state.step(.windowFocus(false), policy: .standard, now: start)
        let before = start + .milliseconds(1999), due = start + .seconds(2)
        #expect(state.step(.arm(target, pixels: 10), policy: .standard, now: before) == .reuse)
        state.step(.windowFocus(false), policy: .standard, now: before)
        #expect(state.allocated == target && !state.sustainedUnfocus(at: before))
        state.step(.activeTrim, policy: .standard, now: due)
        #expect(state.allocated == nil && state.sustainedUnfocus(at: due))
        state.step(.idleTrim, policy: .standard, now: due)
        #expect(state.step(.armScroll(target), policy: .standard, now: due) == .none)
        state.step(.windowFocus(true), policy: .standard, now: due)
        #expect(state.step(.armScroll(target), policy: .standard, now: due) == .primeDirect)
        state.step(.windowFocus(false), policy: .standard, now: due)
        #expect(state.step(.armScroll(target), policy: .standard, now: due) == .none)
    }
}
