#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Native app inbox wake delivery", .serialized)
struct LinuxUpdateWakeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func onlyProducerWakesPollAnUnchangedWindow() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        var setupWake: Waker?
        let app = App(title: "Idle updates", size: Vec2(180, 100), state: 0) { _, _ in
            el().sizeFull().bg(.white).instantChanges()
        }.windowOptions(WindowOptions(borderless: true)).cpuFirst(.only)
            .srgbBlend(true).fontSmoothing(.classic).setup { setupWake = $0 }
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        let control = app.handle()
        let waker = try #require(setupWake)
        let runtime = session.runtime
        let id = rune_linux_id(session.window)
        let clock = ContinuousClock()
        let until = clock.now.advanced(by: .seconds(6))

        /// Deliver all pending notifications before reading native exposure
        /// state. Producer wakes may coincide with a compositor configure.
        func turn() throws -> (appWake: Bool, redraw: Bool) {
            var appWake = false, redraw = false
            for index in 0..<64 {
                var event = RuneLinuxEvent()
                let count = rune_linux_next_event(index == 0 ? 10 : 0, &event)
                try #require(count >= 0)
                guard count != 0 else { break }
                defer { rune_linux_free(event.text) }
                guard event.windowID == id else { continue }
                let dirty = session.handleNativeEvent(event)
                if event.kind == RuneLinuxAppWake {
                    appWake = true
                    #expect(!dirty)
                }
                redraw = redraw || dirty
            }
            _ = try session.turn(redraw: redraw)
            return (appWake, redraw)
        }

        session.start()
        _ = try session.turn(redraw: true)
        var idle = 0
        while idle < 5 && clock.now < until {
            let wake = try turn()
            idle = !session.firstFrame && !wake.redraw && !wake.appWake && runtime.quietAppEligible ? idle + 1 : 0
        }
        try #require(idle >= 5)
        var polls = 0
        runtime.poll = { _, _, tx in polls += 1; tx.wakeAfter(30); return false }
        let before = runtime.currentTime
        let commits = runtime.commitCount
        for _ in 0..<10 {
            control.updateIf { count, _ in count += 1; return false }
            let wake = try turn()
            #expect(wake.appWake)
        }
        #expect(runtime.state == 10)
        #expect(polls == 0)
        #expect(runtime.currentTime == before && runtime.commitCount == commits)
        for producer in [control.wake, waker.wake] {
            let previous = polls
            control.updateIf { _, _ in false }
            producer()
            let wake = try turn()
            #expect(wake.appWake)
            #expect(polls == previous + 1)
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func hiddenProducerDrainsOnceWithoutEncodingAnInvisibleFrame() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        var outcomes: [FrameOutcome] = []
        let app = App(title: "Hidden producer", size: Vec2(128, 80), state: 0) { _, _ in
            el().sizeFull().bg(.white)
        }.windowOptions(WindowOptions(borderless: true, visible: false)).cpuFirst(.off)
            .keepRunning().onFrameEncoded { outcomes.append($0.outcome) }
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        _ = try session.turn(redraw: true)
        let id = rune_linux_id(session.window)
        let runtime = session.runtime
        func pump() throws -> Bool {
            var redraw = false
            var wake = false
            for i in 0..<64 {
                var event = RuneLinuxEvent()
                let n = rune_linux_next_event(i == 0 ? 10 : 0, &event)
                try #require(n >= 0)
                guard n != 0 else { break }
                defer { rune_linux_free(event.text) }
                guard event.windowID == id else { continue }
                if session.handleNativeEvent(event) { redraw = true }
                if event.kind == RuneLinuxAppWake { wake = true }
            }
            _ = try session.turn(redraw: redraw)
            return wake
        }

        for _ in 0..<6 { _ = try pump() }
        try #require(!runtime.liveVisible && session.firstFrame && session.didNotifyReady)
        let commits = runtime.commitCount
        outcomes.removeAll()
        runtime.poll = { state, _, tx in
            state += 1
            tx.wakeAfter(60)
            return true
        }
        for count in 1...3 {
            app.handle().wake()
            let delivered = try pump()
            #expect(delivered && runtime.state == count)
            #expect(session.firstFrame && !session.handle.isReady)
        }
        #expect(runtime.commitCount == commits)
        #expect(outcomes.isEmpty)
    }

}
#endif
