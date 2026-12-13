import Testing
@testable import Rune

@Suite("Android accessibility hold delays")
struct AndroidLongPressTimeoutTests {
    @Test func stackReplaysSystemTimeoutToExistingAndNewPages() throws {
        let stack = AndroidPageStack()
        let app = App(title: "hold", size: Vec2(100, 80), state: 0) { _, _ in el().sizeFull() }
        stack.setTouchLongPress(1.5)
        stack.setInitial([AppWindowSpec.fromApp("first", app).boxed()])
        _ = stack.stepTopFrame()
        let first = try #require((stack.topPage as? AndroidTypedPage<Int>)?.underlyingRuntime)
        #expect(first.touchLongPress() == 1.5)
        stack.setTouchLongPress(0.4)
        #expect(first.touchLongPress() == 0.4)
        _ = stack.openPage(AppWindowSpec.fromApp("next", app))
        _ = stack.stepTopFrame()
        let second = try #require((stack.topPage as? AndroidTypedPage<Int>)?.underlyingRuntime)
        #expect(second.touchLongPress() == 0.4)
        stack.setTouchLongPress(nil)
        #expect(second.touchLongPress() == AndroidTouch.defaultLongPressSeconds)
        _ = stack.handleBack()
        _ = stack.stepTopFrame()
        #expect(stack.topKey == "first")
        #expect(first.touchLongPress() == AndroidTouch.defaultLongPressSeconds)
    }

    @Test func explicitHoldDelayUsesTheRealClockWhenSystemDelayDiffers() {
        let runtime = Runtime(state: 0, viewport: Vec2(100, 80)) { _, _ in
            el().sizeFull().longPressDelay(0.25).onLongPress { state, _, _ in state += 1 }
        }
        _ = runtime.frame(at: 1)
        AndroidTouch.dispatch(to: runtime, id: 1, phase: .started, x: 10, y: 20,
                              timeSeconds: 42, longPressSeconds: 1.5)
        #expect(runtime.touchLongPress() == 1.5)
        _ = runtime.frame(at: 1.24)
        #expect(runtime.state == 0)
        _ = runtime.frame(at: 1.26)
        #expect(runtime.state == 1)
        AndroidTouch.dispatch(to: runtime, id: 1, phase: .ended, x: 10, y: 20,
                              timeSeconds: 42.3, longPressSeconds: 1.5)
    }
}
