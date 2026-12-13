#if os(Linux) || os(Windows)
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Desktop window and process shutdown ordering", .serialized)
struct DesktopAppEventsTests {
    private final class Trace {
        var events: [String] = []
        var ready: [String: WindowHandle] = [:]
        var start: (() -> Void)?
        var retired: ((String) -> Void)?

        func window(_ key: String) -> App<Int> {
            App(title: key, size: Vec2(170, 100), state: 0) { _, _ in el().sizeFull() }
                .cpuFirst(.only)
                .onReady { [self] handle in
                    ready[key] = handle
                    if ready.count == 2 { start?() }
                }
                .onClose { [self] _, _ in events.append(key + " close"); return true }
                .onQuit { [self] _, _ in
                    #expect(quitting())
                    events.append(key + " quit")
                }
                .onWindowReleased { [self] handle in
                    let rawWindow = try? handle.withRawHandle { _ in true }
                    let rawDisplay = try? handle.withRawDisplayHandle { _ in true }
                    #expect(rawWindow == true)
                    #expect(rawDisplay == true)
                    events.append(key + " release")
                    retired?(key)
                }
                .onDisplayClose { [self] in events.append(key + " display") }
        }

        @MainActor
        func run(secondary: Bool = false) throws {
            let a = window("a"), b = window("b")
            let app = a.handle()
            let watchdog = DispatchWorkItem { app.quit() }
            DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
            defer { watchdog.cancel() }
            let first = AppWindowSpec.fromApp("a", a)
            let second = AppWindowSpec.fromApp("b", b)
            let peer = AnyWindowSpec(second, handle: WindowHandle(key: "b"), secondary: secondary)
            try RuneMultiWindow.runWindows([first.boxed(), peer], arguments: [])
            #expect(ready.count == 2)
            for window in ready.values {
                #expect(window.isClosed)
                #expect(throws: WindowHandleError.closed) { try window.withRawHandle { _ in true } }
                #expect(throws: WindowHandleError.closed) { try window.withRawDisplayHandle { _ in true } }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func earlyRetirementReleasesOneWindowWhileBothDisplayHooksSurvive() throws {
        let trace = Trace()
        trace.start = { [weak trace] in trace?.ready["a"]?.close() }
        trace.retired = { [weak trace] key in
            if key == "a" { trace?.ready["b"]?.close() }
        }
        try trace.run()
        #expect(trace.events == [
            "a close", "a release", "b close", "b quit", "b release", "a display", "b display"
        ])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func finalPrimaryCloseQuitsBothThenTerminatesTheOpenSecondary() throws {
        let trace = Trace()
        trace.start = { [weak trace] in trace?.ready["a"]?.close() }
        try trace.run(secondary: true)
        #expect(trace.events == [
            "a close", "a quit", "b quit", "b close", "a release", "b release", "a display", "b display"
        ])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func programmaticQuitRunsLiveHooksInRegistrationOrderBeforeRelease() throws {
        let trace = Trace()
        let a = trace.window("a"), b = trace.window("b")
        let control = a.handle()
        trace.start = { control.quit() }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([AppWindowSpec.fromApp("a", a).boxed(), AppWindowSpec.fromApp("b", b).boxed()],
                                       arguments: [])
        #expect(trace.ready.count == 2)
        #expect(trace.events == ["a quit", "b quit", "a release", "b release", "a display", "b display"])
    }
}
#endif
