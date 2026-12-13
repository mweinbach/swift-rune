#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Deferred desktop reveals", .serialized)
struct LinuxWindowRevealTests {
    nonisolated private static var native: Bool {
        ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"
    }

    @Test(.enabled(if: Self.native))
    func terminalLossStopsInputAndLeavesThePresentedWindowClosable() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let app = App(title: "Last frame", size: Vec2(128, 80), state: 0) { _, _ in
            el().sizeFull().bg(.black).onClick { value, _ in value += 1 }
        }.cpuFirst(.off).gpuLossPolicy(.terminal)
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        repeat {
            var event = RuneLinuxEvent()
            let result = rune_linux_next_event(5, &event)
            defer { if result == 1 { rune_linux_free(event.text) } }
            if result == 1, event.windowID == rune_linux_id(session.window) {
                _ = session.handleNativeEvent(event)
            }
            _ = try session.turn(redraw: true)
        } while session.firstFrame && ProcessInfo.processInfo.systemUptime < deadline
        try #require(session.handle.isReady)
        try #require(session.renderer).gpuTracker.markLost(reason: "simulated terminal loss")
        _ = try session.turn(redraw: true)
        #expect(session.terminalGpuFailure && session.running)
        #expect(session.renderer == nil)
        #expect(session.handle.isVisible && rune_linux_is_shown(session.window))
        #expect(!session.runtime.liveVisible)
        app.handle().update { value, _ in value = 17 }
        _ = try session.turn(redraw: false)
        #expect(session.runtime.state == 17)
        session.requestClose(at: session.runtime.currentTime, fromUser: true)
        #expect(!session.running)
    }

    @Test(.enabled(if: Self.native))
    func hiddenSessionStartsWorkAndReadinessWaitsForPixels() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let marks = LaunchMarks.testScope()
        defer { marks.end() }
        var ready: [Bool] = []
        var visibility: [Bool] = []
        let app = App(title: "Hidden on resume", size: Vec2(120, 96), state: 0) { value, _ in
            el().key("root").sizeFull().bg(value == 0 ? .black : .white)
        }
        .windowOptions(WindowOptions(borderless: true, visible: false))
        .cpuFirst(.off).keepRunning()
        .onReady { ready.append($0.isReady) }
        .onVisibility { _, active, _ in visibility.append(active) }

        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        let id = rune_linux_id(session.window)
        func pump(until condition: () -> Bool) throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 6
            repeat {
                var event = RuneLinuxEvent()
                let result = rune_linux_next_event(5, &event)
                defer { if result == 1 { rune_linux_free(event.text) } }
                try #require(result >= 0)
                let redraw = result == 1 && event.windowID == id && session.handleNativeEvent(event)
                _ = try session.turn(redraw: redraw)
            } while !condition() && ProcessInfo.processInfo.systemUptime < deadline
            try #require(condition())
        }

        _ = try session.turn(redraw: true)
        #expect(ready == [false])
        #expect(!session.runtime.liveVisible && !session.handle.isVisible)
        #expect(!session.handle.isReady && session.firstFrame)
        #expect(!rune_linux_is_shown(session.window))
        app.handle().update { value, _ in value += 1 }
        session.applyHandle(.show)
        try pump { session.handle.isReady && session.runtime.liveVisible }
        #expect(!session.firstFrame && session.handle.isVisible)
        #expect(rune_linux_is_shown(session.window))
        #expect(session.runtime.state == 1)
        let launch = LaunchMarks.marks().map(\.name)
        let startup = ["gpu.begin", "gpu.surface", "renderer.begin", "renderer.ready", "frame.first.gpu_done"]
        #expect(launch.filter(startup.contains) == startup)
        #expect(LaunchMarks.noted("uber"))

        visibility.removeAll()
        session.applyHandle(.hide)
        try pump { !session.runtime.liveVisible }
        #expect(!session.handle.isVisible)
        #expect(!rune_linux_is_shown(session.window))
        session.applyHandle(.open)
        try pump { session.runtime.liveVisible }
        #expect(session.handle.isVisible && session.handle.isReady)
        #expect(visibility == [false, true])
        #expect(ready == [false])
        #expect(rune_linux_id(session.window) == id)
    }
}
#endif
