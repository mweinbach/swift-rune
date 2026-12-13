#if os(Linux) || os(Windows)
import Foundation
import Rune
import Testing

@Suite("Native resting window probes", .serialized)
@MainActor
struct DesktopSettledFrameTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func timerSkipsUnchangedSurfaceButDrawsAReplacement() throws {
        let surface = NativeSurface()
        try surface.pushBytes(.synthetic(width: 16, height: 16, index: 1), frameId: 41)
        var polls = 0
        var drawn: [Int] = []
        var skipped: [Int] = []
        var changed = false
        // This probes a native surface's presented-frame stamp. Begin with
        // the GPU so all sixteen polls exercise that path even when an
        // asynchronous promotion would finish after the last poll.
        let app = App(title: "Rune resting native surface", size: Vec2(200, 120), state: 0) { _, _ in
            el().sizeFull().nativeSurface(surface)
        }.cpuFirst(.off).poll { _, _, tx in
            polls += 1
            tx.wakeAfter(0.08)
            if polls == 10 {
                surface.setMirrored(true)
                changed = true
            }
            return false
        }
        let control = app.handle()
        let spec = AppWindowSpec.fromApp("resting", app).onFrameEncoded { event in
            switch event.outcome {
            case .drawn: drawn.append(polls)
            case .unchanged: skipped.append(polls)
            default: break
            }
            if polls >= 16 { control.quit() }
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 8, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(changed)
        #expect(polls >= 16)
        #expect(drawn.contains(10))
        #expect(!skipped.contains(10))
        #expect(skipped.contains { (3...9).contains($0) })
        #expect(skipped.contains { $0 > 10 })
    }
}
#endif
