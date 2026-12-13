import Testing
@testable import Rune

@Suite("Windows overlay pointer sampling")
struct WindowsOverlayPointerTests {
    private func watch() -> Win32PointerHook.Samples {
        let observer = PointerObserver()
        observer.configure(canvas: PointerIntRect(0, 0, 100, 100), displays: [], follow: false)
        return Win32PointerHook.Samples(observer: observer)
    }

    @Test func staleReadsDoNotOverwriteTheClickThroughTransition() {
        let samples = watch()
        let obs = samples.observer
        let inside: (Int32, Int32) = (50, 50)
        let outside: (Int32, Int32) = (-80, 50)
        for (latest, stale) in [(inside, outside), (outside, inside)] {
            samples.record(latest, cursorBefore: stale, at: 1)
            #expect(obs.take()?.0 == latest.0)
            if let point = samples.resolve(at: 1.001, read: { stale }) { obs.observe(point) }
            #expect(obs.take() == nil)
            #expect(obs.presence.isOnCanvas == (latest.0 == 50))
        }
    }

    @Test func cursorCatchUpAndExplicitWarpsReturnAuthorityToTheSystem() {
        let samples = watch()
        samples.record((25, 25), cursorBefore: (10, 10), at: 1)
        #expect(samples.resolve(at: 1.01) { (25, 25) }?.0 == 25)
        #expect(samples.resolve(at: 1.02) { (10, 10) }?.0 == 10)
        samples.record((25, 25), cursorBefore: (10, 10), at: 2)
        #expect(samples.resolve(at: 2.01) { (90, 90) }?.0 == 90)
        #expect(samples.resolve(at: 2.02) { (10, 10) }?.0 == 10)
        samples.record((25, 25), cursorBefore: (25, 25), at: 3)
        #expect(samples.resolve(at: 3.001) { (80, 0) }?.0 == 80)
    }

    @Test func burstsOverrideTwoStalePointsUntilTheQuarterSecondBoundary() {
        let samples = watch()
        samples.record((20, 20), cursorBefore: (10, 10), at: 0.999)
        samples.record((55, 50), cursorBefore: (10, 10), at: 1)
        #expect(samples.resolve(at: 1.001) { (20, 20) }?.0 == 55)
        #expect(samples.resolve(at: 1.002) { (10, 10) }?.0 == 55)
        #expect(samples.resolve(at: 1.249) { nil }?.0 == 55)
        #expect(samples.resolve(at: 1.250) { (10, 10) }?.0 == 10)
        #expect(samples.resolve(at: 1.251) { nil } == nil)
    }

    @Test func movementDuringTheCursorReadPreservesTheNewSample() {
        let samples = watch()
        samples.record((20, 20), cursorBefore: (10, 10), at: 1)
        let resolved = samples.resolve(at: 1.001) {
            samples.record((50, 50), cursorBefore: (20, 20), at: 1.002)
            return (20, 20)
        }
        #expect(resolved?.0 == 50)
        #expect(samples.resolve(at: 1.003) { (20, 20) }?.0 == 50)
    }

    @Test func movingTheCanvasAndReopeningAtTheSamePixelBothRecheckTheHit() {
        let samples = watch()
        let obs = samples.observer
        samples.record((50, 50), cursorBefore: (10, 10), at: 1)
        #expect(obs.take()?.0 == 50)
        obs.configure(canvas: PointerIntRect(20, 20, 120, 120), displays: [], follow: false)
        if let point = samples.resolve(at: 1.001, read: { (10, 10) }) { obs.observe(point) }
        #expect(obs.take()?.0 == 50)
        samples.record((60, 50), cursorBefore: (50, 50), at: 1.005)
        samples.reset()
        #expect(obs.take() == nil)
        #expect(obs.presence == .outside)
        if let point = samples.resolve(at: 1.01, read: { (50, 50) }) { obs.observe(point) }
        #expect(obs.take()?.0 == 50)
    }
}
