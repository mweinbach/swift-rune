#if os(Linux) || os(Windows)
import Foundation
import Rune
import Testing

@Suite("Native paced redraws", .serialized)
@MainActor
struct DesktopFrameCapTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func repeatedModelChangesRemainBoundedAndDoNotStarve() throws {
        let app = App(title: "Rune capped updates", size: Vec2(200, 120), state: 0) { count, _ in
            el().sizeFull().bg(count.isMultiple(of: 2) ? .white : .black)
        }
        let control = app.handle()
        var times: [Double] = []
        var states: [Int] = []
        let spec = AppWindowSpec.fromApp("paced", app).ambientFps(10).onReady { _ in
            control.update { count, _ in count += 1 }
        }.onFrameDrawn { runtime in
            guard runtime.state > 0, states.last != runtime.state else { return }
            states.append(runtime.state)
            times.append(ProcessInfo.processInfo.systemUptime)
            if states.count == 12 {
                control.quit()
            } else {
                control.update { count, _ in count += 1 }
            }
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(states == Array(1...12))
        // Window creation and focus changes are intentionally admitted once.
        // Compare the sustained submission rate after those events have passed.
        let final = try #require(times.last)
        let third = try #require(times.dropFirst(2).first)
        #expect(final - third >= 0.75)
    }
}
#endif
