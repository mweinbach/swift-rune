import Testing
@testable import Rune

@Suite("Visual subscribers")
struct LiveSubscriberTests {
    @Test func onlyAttachedWindowsWithAnActiveBindingCount() {
        let live = Live<Float>(0)
        #expect(!live.hasActiveSubscribers())
        var first: LiveWake? = LiveWake {}
        var second: LiveWake? = LiveWake {}
        let a = live.subscribe(first!)
        #expect(live.hasActiveSubscribers())
        first?.visible(false)
        #expect(live.hasActiveSubscribers())
        a.isActive = false
        #expect(!live.hasActiveSubscribers())

        let b = live.subscribe(second!)
        #expect(live.hasActiveSubscribers())
        second = nil
        #expect(b.isActive)
        #expect(!live.hasActiveSubscribers())
        let again = live.subscribe(first!)
        #expect(again === a)
        #expect(live.hasActiveSubscribers())
        first = nil
        #expect(!live.hasActiveSubscribers())
    }

    @Test func aLinearTweenCountsEvenWithoutAWindow() {
        let tween = Tween<Float>.linear(from: 0, to: 1, duration: 1)
        #expect(tween.live.hasActiveSubscribers())
        #expect(!Live<Float>(1).hasActiveSubscribers())
    }
}
