import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch) && !os(WASI)
import Dispatch

@Suite("Waker replacement and capture lifetime")
struct WakerReentrancyTests {
    private final class Capture: @unchecked Sendable {
        weak var waker: Waker?
        init(_ waker: Waker) { self.waker = waker }
        deinit { waker?.wake() }
    }

    private func installCapture(_ waker: Waker) {
        let capture = Capture(waker)
        waker.setCallback { withExtendedLifetime(capture) {} }
    }

    @Test func replacingACallbackMayWakeTheNewCallbackFromDeinit() {
        let waker = Waker()
        let woke = DispatchSemaphore(value: 0)
        let returned = DispatchSemaphore(value: 0)
        installCapture(waker)
        DispatchQueue.global().async {
            waker.setCallback { woke.signal() }
            returned.signal()
        }
        #expect(returned.wait(timeout: .now() + 2) == .success)
        #expect(woke.wait(timeout: .now() + 2) == .success)
        #expect(woke.wait(timeout: .now()) == .timedOut)
    }
}
#endif
