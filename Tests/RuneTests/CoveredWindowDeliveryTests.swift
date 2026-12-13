import Testing
@testable import Rune
import RuneMotion

@Suite("Covered delivery preserves app and reader state")
@MainActor
struct CoveredWindowDeliveryTests {
    @Test func visibilityTransitionsWakeAnInstalledPollExactlyOnce() {
        let runtime = Runtime(state: [Bool](), viewport: Vec2(100, 50)) { _, _ in el() }
        runtime.poll = { seen, _, tx in
            seen.append(tx.windowVisible())
            return false
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.state == [true])
        var sight = WindowSight.seen

        func step(minimized: Bool) -> [Bool] {
            runtime.state.removeAll()
            runtime.setLiveVisible(!sight.isCovered && !minimized, at: 0)
            if let due = runtime.wakeDeadline(), due <= 0 {
                _ = runtime.coveredWake(at: 0)
            }
            return runtime.state
        }
        sight = sight.step(.system, on: true)
        #expect(step(minimized: false) == [false])
        #expect(step(minimized: true).isEmpty)
        sight = sight.step(.system, on: false)
        #expect(step(minimized: true).isEmpty)
        #expect(step(minimized: false) == [true])
        #expect(runtime.wakeDeadline() == nil)
    }

    @Test func revealKeepsTheReaderOffsetOrLandsAnAlreadyPinnedViewport() {
        let runtime = Runtime(state: 60, viewport: Vec2(200, 200), pixelScale: 1) { rows, _ in
            var stack: El<Int> = col().key("stack").wFull().growth().virtualize(40)
            for row in 0..<rows {
                stack = stack.child(el().key("r\(row)").wFull().h(40))
            }
            return col().key("scroll").size(200, 200).scroll(ScrollSpec(stickBottom: true)).child(stack)
        }
        var time = 0.0
        func advance() {
            time += 1.0 / 120
            _ = runtime.frame(at: time)
        }
        _ = runtime.frame(at: 0)
        advance()
        #expect(runtime.scrollAtBottom(forKey: "scroll") == true)
        for _ in 0..<5 {
            runtime.wheel(WheelEvent(dx: 0, dy: 240), at: Vec2(100, 100), now: time)
            advance()
        }
        for _ in 0..<60 { advance() }
        #expect(runtime.scrollAtBottom(forKey: "scroll") == false)
        let before = runtime.scrollOffset64(forKey: "scroll").y
        #expect(before > 0 && before < 2_000)

        var driver = CoveredWindowDriver()
        func appendWhileCovered(_ count: Int) {
            _ = driver.setOccluded(true, runtime: runtime, at: time)
            runtime.update(at: time) { rows, _ in rows += count }
            _ = driver.step(runtime, at: time)
            _ = driver.setOccluded(false, runtime: runtime, at: time)
        }
        appendWhileCovered(5)
        runtime.dispatchFocus(true, at: time)
        advance()
        #expect(runtime.scrollAtBottom(forKey: "scroll") == false)
        let after = runtime.scrollOffset64(forKey: "scroll").y
        #expect(abs(after - before) < 0.5)

        runtime.update(at: time) { _, tx in tx.scrollToBottomInstant("scroll") }
        advance()
        #expect(runtime.scrollAtBottom(forKey: "scroll") == true)
        appendWhileCovered(10)
        advance()
        #expect(runtime.scrollAtBottom(forKey: "scroll") == true)
        #expect(!runtime.isAnimating)
    }
}
