import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Desktop close, quit and minimize priority")
struct NativeShellActionTests {
    @Test func eachTurnConsumesAllItsRequestsInPriorityOrder() {
        let runtime = Runtime(state: (), viewport: Vec2(30, 40)) { _, _ in el() }
        for bits in 0..<32 {
            for reverse in [false, true] {
                let events = reverse ? Array((0..<5).reversed()) : Array(0..<5)
                runtime.update { _, tx in
                    for index in events where bits & (1 << index) != 0 {
                        switch index {
                        case 0: tx.minimize()
                        case 1: tx.requestUserClose()
                        case 2: tx.closeWindow()
                        case 3: tx.quit()
                        default: tx.relaunch()
                        }
                    }
                }
                let expected: NativeShellAction
                if bits & 16 != 0 { expected = .quit(.relaunch) }
                else if bits & 8 != 0 { expected = .quit(.exit) }
                else if bits & 4 != 0 { expected = .programmaticClose }
                else if bits & 2 != 0 { expected = .userClose }
                else if bits & 1 != 0 { expected = .minimize }
                else { expected = .none }
                #expect(runtime.takeNativeShellAction() == expected, "requests \(bits), reverse \(reverse)")
                #expect(runtime.takeNativeShellAction() == .none)
            }
        }
    }

    @Test func aDeferredCloseCanQueueItsOwnConfirmationAndTimer() throws {
        let runtime = Runtime(state: [String](), viewport: Vec2(100, 90)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        runtime.onClose = { state, _ in state.append("closed"); return true }
        runtime.update { _, tx in tx.requestUserClose(); tx.minimize() }
        try #require(runtime.takeNativeShellAction() == .userClose)
        let declined: (inout [String], inout Tx) -> CloseResponse = { state, tx in
            state.append("confirmed")
            tx.closeWindow()
            tx.wakeAfter(2)
            return .defer
        }
        #expect(!runtime.requestNativeClose(fromUser: true, hook: declined, at: 0))
        try #require(runtime.takeNativeShellAction() == .programmaticClose)
        #expect(runtime.requestNativeClose(fromUser: false, hook: declined, at: 0))
        runtime.schedulePendingWakes()
        #expect(runtime.wakeDeadline() == 2)
        #expect(runtime.state == ["confirmed", "closed"])
        #expect(runtime.takeNativeShellAction() == .none)
    }

    @Test func minimizationRequiresAButtonAndAnEligibleWindowStyle() {
        for bits in 0..<64 {
            let mac = bits & 1 != 0
            let panel = bits & 2 != 0
            let clickThrough = bits & 4 != 0
            let borderless = bits & 8 != 0
            let resizable = bits & 16 != 0
            let button = bits & 32 != 0
            let result = NativeWindowMinimize.permits(
                macOS: mac, panel: panel, clickThrough: clickThrough, borderless: borderless,
                resizable: resizable, hasButton: button)
            if panel || clickThrough || !button {
                #expect(!result)
            } else if borderless {
                #expect(result == (!mac && resizable))
            } else {
                #expect(result)
            }
        }
        #expect(WindowOptions(resizable: true, minimizable: true, borderless: true)
            .permitsDesktopMinimize(chrome: .standard))
        #expect(!WindowOptions(resizable: false, minimizable: true, borderless: true)
            .permitsDesktopMinimize(chrome: .standard))
    }
}
