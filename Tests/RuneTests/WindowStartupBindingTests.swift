#if os(macOS) || os(Windows) || os(Linux)
import Dispatch
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Window launch receivers", .serialized)
struct WindowStartupBindingTests {
    private func app(_ title: String) -> App<[String]> {
        App(title: title, state: [String]()) { _, _ in el() }
    }

    @Test func firstWindowCanRegisterMenuAndShortcutOnALaterWindow() throws {
        let first = app("first")
        let later = app("second")
        let second = later.handle()
        let chord = try ParsedShortcut.parseOn("ctrl+alt+shift+f18")
        first.handle().update { events, _ in
            do {
                _ = try second.registerShortcut(chord) { state, _ in state.append("pressed") }.get()
                events.append("registered")
                try second.setMenu([
                    NativeMenuItem(id: "item", title: "Item") { state, _ in state.append("menu") },
                ])
                events.append("installed")
            } catch {
                events.append("failed \(error)")
            }
        }

        let specs = [first, later].map { AppWindowSpec(app: $0).boxed() }
        let bindings = WindowLaunchBindings.prepare(specs, headless: true)
        defer { for item in specs { item.nativeHostEntry?.markMenusRunning(false) } }

        let runtime = first.makeRuntime()
        let firstGuard = try #require(bindings[0]?.take(waker: runtime.waker))
        defer { firstGuard.close() }
        _ = firstGuard.withReceiving { first.handle().shared.applyStateUpdates(to: runtime, at: 0) }
        #expect(runtime.state == ["registered", "installed"])

        // The second runtime does not exist yet. Both its receivers are
        // already active, and handing them to the session preserves events.
        try second.shared.shortcuts.fire(chord).get()
        try second.fireMenu("item")
        let secondRuntime = later.makeRuntime()
        let secondGuard = try #require(bindings[1]?.take(waker: secondRuntime.waker))
        defer { secondGuard.close() }
        secondGuard.drain()
        _ = secondGuard.withReceiving { second.shared.applyStateUpdates(to: secondRuntime, at: 0) }
        #expect(secondRuntime.state == ["pressed", "menu"])
        #expect(second.shared.take().isEmpty)
    }

    @Test func prelaunchPressPrecedesWorkerUpdateAndRoutesToItsOwnHost() throws {
        let text = "ctrl+alt+shift+f19"
        let app = app("startup").globalShortcut(text) { state, _ in state.append("pressed") }
        let spec = AppWindowSpec(app: app).boxed()
        let prepared = try #require(WindowLaunchBindings.prepare([spec], headless: true).first ?? nil)
        let handle = app.handle()
        defer { spec.nativeHostEntry?.markMenusRunning(false) }
        let chord = try ParsedShortcut.parseOn(text)
        try handle.shared.shortcuts.fire(chord).get()

        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            handle.update { state, _ in state.append("saw \(state.count)") }
            done.signal()
        }
        try #require(done.wait(timeout: .now() + 5) == .success)
        let rt = app.makeRuntime()
        let forwarded = DispatchSemaphore(value: 0)
        let guardObj = try #require(prepared.take(waker: Waker { forwarded.signal() }))
        defer { guardObj.close() }
        guardObj.drain()
        _ = guardObj.withReceiving { handle.shared.applyStateUpdates(to: rt, at: 0) }
        #expect(rt.state == ["pressed", "saw 1"])
        #expect(handle.shared.take().isEmpty)

        try handle.shared.shortcuts.fire(chord).get()
        #expect(forwarded.wait(timeout: .now()) == .success)
        _ = guardObj.withReceiving { handle.shared.applyStateUpdates(to: rt, at: 1) }
        #expect(rt.state == ["pressed", "saw 1", "pressed"])
    }

    @Test func failedWindowUnregistersBothServicesAndCanRetry() throws {
        let app = app("retry")
        let spec = AppWindowSpec(app: app).boxed()
        let first = try #require(WindowLaunchBindings.prepare([spec], headless: true).first ?? nil)
        let handle = app.handle()
        let chord = try ParsedShortcut.parseOn("ctrl+alt+shift+f20")
        _ = try handle.registerShortcut(chord) { _, _ in }.get()
        try handle.setMenu([])
        first.cancel()
        #expect(handle.registerShortcut(chord) { _, _ in } == .failure(.notRunning))
        #expect(throws: MenuError.notRunning) { try handle.setMenu([]) }

        let retried = try #require(WindowLaunchBindings.prepare([spec], headless: true).first ?? nil)
        defer { retried.cancel() }
        _ = try handle.registerShortcut(chord) { _, _ in }.get()
        try handle.setMenu([])
    }
}
#endif
