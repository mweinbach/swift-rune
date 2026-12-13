#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Desktop placement on a native window", .serialized)
struct LinuxWindowPlacementTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func queuedPlacementPreservesItsContentSizeAndPointerSample() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        // This compact window deliberately permits content smaller than
        // the normal 420 × 400 desktop minimum.
        let initial = Vec2(160, 90)
        let app = App(title: "Native placement", size: initial, state: ()) { _, _ in
            el().sizeFull().bg(.white)
        }.windowOptions(WindowOptions(minSize: initial, borderless: true)).cpuFirst(.off)
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        let id = rune_linux_id(session.window)
        func pump() throws {
            var redraw = false
            for index in 0..<64 {
                var event = RuneLinuxEvent()
                let n = rune_linux_next_event(index == 0 ? 10 : 0, &event)
                try #require(n >= 0)
                guard n != 0 else { break }
                defer { rune_linux_free(event.text) }
                guard event.windowID == id else { continue }
                if session.handleNativeEvent(event) { redraw = true }
            }
            _ = try session.turn(redraw: redraw)
        }

        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        session.start()
        _ = try session.turn(redraw: true)
        while !session.handle.isReady && ContinuousClock.now < deadline { try pump() }
        try #require(session.handle.isReady)
        let size = Vec2(218, 117)
        var request = PlaceRequest(size: size, display: .underPointer,
                                   placement: .atPointer(offset: .zero), activate: false)
        // Place at the point captured by a previous turn, even if the
        // desktop pointer has moved since the request went into the inbox.
        request.pointerSample = .point(37, 61)
        app.handle().place(request)
        var width: Int32 = 0, height: Int32 = 0, pixelWidth: Int32 = 0, pixelHeight: Int32 = 0
        repeat {
            try pump()
            rune_linux_size(session.window, &width, &height, &pixelWidth, &pixelHeight)
        } while (width != 218 || height != 117) && ContinuousClock.now < deadline
        #expect(width == 218)
        #expect(height == 117)
        #expect(session.handle.isVisible)
        if !rune_linux_is_wayland() {
            var native = RuneLinuxPlacement()
            try #require(rune_linux_placement(session.window, &native) != 0)
            #expect(native.x == 37 && native.y == 61)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func aResizeWhileHiddenDoesNotMistakeThePreviousExtentForAnUncover() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let app = App(title: "Hidden resize", size: Vec2(160, 90), state: ()) { _, _ in
            el().sizeFull().bg(.white)
        }.windowOptions(WindowOptions(borderless: true, visible: false)).cpuFirst(.off).keepRunning()
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        let runtime = session.runtime
        _ = try session.turn(redraw: true)
        try #require(!rune_linux_is_shown(session.window))
        _ = session.cover.setCover(.surface, on: true, runtime: runtime, at: runtime.currentTime)
        try #require(session.cover.life.isCoveredBy(.surface))
        var resized = RuneLinuxEvent()
        resized.kind = RuneLinuxResized
        resized.windowID = rune_linux_id(session.window)
        _ = session.handleNativeEvent(resized)
        _ = try session.turn(redraw: true)
        #expect(session.cover.life.isCoveredBy(.surface))
        #expect(session.cover.life.isCoveredBy(.system))
        #expect(!runtime.liveVisible)

        session.reveal(.show)
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        repeat {
            var event = RuneLinuxEvent()
            let count = rune_linux_next_event(5, &event)
            try #require(count >= 0)
            if count != 0 {
                defer { rune_linux_free(event.text) }
                if event.windowID == resized.windowID { _ = session.handleNativeEvent(event) }
            }
            _ = try session.turn(redraw: true)
        } while !session.handle.isReady && ContinuousClock.now < deadline
        #expect(session.handle.isReady)
        #expect(session.cover.canDraw && runtime.liveVisible)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func aProgrammaticCloseSupersedesAnUnconfirmedUserRequest() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let app = App(title: "Native close", size: Vec2(160, 90), state: [String]()) { _, _ in
            el().sizeFull().bg(.white)
        }.windowOptions(WindowOptions(borderless: true, visible: false)).cpuFirst(.off)
            .onCloseRequest { state, _ in state.append("veto"); return .defer }
            .onClose { state, _ in state.append("closed"); return true }
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        _ = try session.turn(redraw: true)
        session.runtime.update { _, tx in tx.requestUserClose() }
        session.applyShell(at: 0.1)
        #expect(session.runtime.state == ["veto"] && session.running)
        session.runtime.update { _, tx in
            tx.requestUserClose()
            tx.closeWindow()
            tx.minimize()
        }
        session.applyShell(at: 0.2)
        #expect(session.runtime.state == ["veto", "closed"])
        #expect(!session.running)
        #expect(session.runtime.takeNativeShellAction() == .none)
    }
}
#endif
