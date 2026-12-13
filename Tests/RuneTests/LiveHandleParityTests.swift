import Testing
import RuneMotion
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Concurrent Live publication and subscriptions")
struct LiveHandleParityTests {
    #if canImport(Dispatch) && !os(WASI)
    @Test func aColorIsOneSnapshotAcrossConcurrentWriters() {
        let color = Live(Color.white)
        DispatchQueue.concurrentPerform(iterations: 5) { worker in
            if worker == 4 {
                for _ in 0..<80_000 {
                    let c = color.get()
                    guard c.r == c.g, c.g == c.b, c.b == c.a else {
                        Issue.record("Torn Live<Color> snapshot \(c)")
                        return
                    }
                }
            } else {
                for i in 0..<20_000 {
                    let value = Float(i * 4 + worker)
                    color.set(Color(r: value, g: value, b: value, a: value))
                }
            }
        }
    }
    #endif

    @Test func subscriptionCoalescesAcrossVisibilityAndExpiresWithWindow() {
        let live = Live<Float>(0)
        let callbacks = Live<Float>(0)
        var wake: LiveWake? = LiveWake { callbacks.set(callbacks.get() + 1) }
        let subscription = live.subscribe(wake!)
        #expect(subscription === live.subscribe(wake!))
        #expect(!live.set(0))
        for value in 1...99 { live.set(Float(value)) }
        #expect(callbacks.get() == 1)
        #expect(wake!.takeVisible())
        wake!.visible(false)
        live.set(100)
        #expect(callbacks.get() == 1)
        wake!.visible(true)
        #expect(callbacks.get() == 2)
        #expect(wake!.takeVisible())
        subscription.isActive = false
        live.set(101)
        #expect(!wake!.takeVisible())
        subscription.isActive = true
        wake = nil
        #expect(subscription.wake == nil)
        live.set(102)
        #expect(callbacks.get() == 2)
    }

    @Test func nonfinitePublicationRejectsWholeNaNLanesAndBoundsInfinity() {
        let scalar = Live<Float>(0.5)
        #expect(!scalar.set(.nan))
        #expect(scalar.get() == 0.5)
        #expect(scalar.set(.infinity))
        #expect(scalar.get() == .greatestFiniteMagnitude)
        #expect(scalar.set(-.infinity))
        #expect(scalar.get() == -.greatestFiniteMagnitude)
        #expect(scalar.set(0))
        #expect(!scalar.set(-0.0))
        #expect(scalar.get().bitPattern == 0)
        #expect(Live<Float>(.nan).get() == 0)
        let pair = Live(Vec2(1, 2))
        #expect(!pair.set(Vec2(.nan, 3)))
        #expect(pair.get() == Vec2(1, 2))
        let rect = Live(MotionRect(left: 0, top: 0, right: 0, bottom: 0))
        #expect(rect.set(MotionRect(left: 0, top: 0, right: .infinity, bottom: 1)))
        #expect(rect.get().right == .greatestFiniteMagnitude)
        let color = Live(Color.white)
        #expect(!color.set(Color(r: .nan, g: 0, b: 0, a: 1)))
        #expect(color.get() == .white)
    }
}
