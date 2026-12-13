#if os(Linux) && canImport(CRuneLinux)
import CRuneDesktopServices
import CRuneLinux
import Foundation
import Testing
@testable import Rune

@Suite("Linux clipboard backend selection and handoff", .serialized)
struct LinuxSelectionHandoffTests {
    @Test func aWindowReplacesOnlyAnIdleFallback() {
        for control in [false, true] {
            for window in [false, true] {
                for x11 in [false, true] {
                    let chosen = LinuxSelectionRoute.preferred(dataControl: control, windowDevice: window, x11: x11)
                    #expect(chosen == (control ? .dataControl : window ? .windowDevice : x11 ? .x11 : .toolkit))
                    #expect(chosen.usesWorker == (control || (!window && x11)))
                }
            }
        }
        for backend in [LinuxSelectionRoute.dataControl, .x11] {
            #expect(backend.keepConnection(occupied: true, windowDevice: true))
            #expect(backend.keepConnection(occupied: false, windowDevice: false))
            #expect(backend.keepConnection(occupied: false, windowDevice: true) == (backend == .dataControl))
        }
    }

    @Test func onlyAnUnavailableWindowPrimaryConsultsX11() {
        var probes = 0
        func fallback() -> Data? { probes += 1; return Data([1]) }
        for backend in [LinuxSelectionRoute.dataControl, .x11, .toolkit, .windowDevice] {
            #expect(backend.primary(Data([2]), x11: fallback) == Data([2]))
            #expect(backend.primary(Data(), x11: fallback) == Data())
            #expect(backend.primary(nil, x11: fallback) == (backend == .windowDevice ? Data([1]) : nil))
        }
        #expect(probes == 1)
    }

    private final class Notices: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [String] = []
        var values: [String] { lock.withLock { calls } }
        func add(_ value: String) { lock.withLock { calls.append(value) } }
    }

    /// Run with Tests/Support/LinuxClipboard/handoff.sh on two private displays.
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_LINUX_CLIPBOARD_HANDOFF"] == "1"))
    func nativeX11OwnerSurvivesFailedAndCancelledWaylandWritesThenYields() throws {
        let notices = Notices()
        let board = Clipboard.shared
        let early = ClipboardOffer().text("early").mimeLazy("application/x-rune-early") {
            Data([1, 3, 5])
        }.onLost { notices.add("early") }
        let previous = Clipboard.keepAlive
        Clipboard.setKeepAlive(.milliseconds(10))
        defer {
            Clipboard.shutdownNative()
            Clipboard.setKeepAlive(previous)
        }
        try board.writeFormats(early).get()
        try #require(LinuxSelectionWorker.route == .x11)
        let ticket = try #require(LinuxSelectionWorker.liveFallback)
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let app = App(title: "Clipboard handoff", size: Vec2(360, 240), state: ()) { _, _ in
            el().sizeFull().bg(.white)
        }.windowOptions(WindowOptions(borderless: true, visible: false)).cpuFirst(.off)
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        try #require(rune_desktop_linux_window_device_ready() != 0)
        try #require(LinuxSelectionWorker.route == .windowDevice)

        // Hidden windows have no serial for publishing a new selection.
        let refused = ClipboardOffer().text("not copied").onLost { notices.add("refused") }
        if case .success = board.writeFormats(refused) { Issue.record("Hidden window stole the selection") }
        #expect(notices.values == ["refused"])
        #expect(board.holdsOffer(early))
        #expect(LinuxSelectionWorker.liveFallback == ticket)
        #expect(board.readFormat("application/x-rune-early") == Data([1, 3, 5]))

        // Deliberately leave the desktop queue undrained past its deadline.
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let late = ClipboardOffer().text("late").onLost { notices.add("late") }
            if case .failure(.failed(let reason)) = board.writeFormats(late), reason.contains("timed out") {
                notices.add("timeout")
            }
            done.signal()
        }
        try #require(done.wait(timeout: .now() + 8) == .success)
        DesktopServices.pumpLinuxHost()
        #expect(notices.values == ["refused", "late", "timeout"])
        #expect(board.holdsOffer(early))
        #expect(LinuxSelectionWorker.liveFallback == ticket)

        session.applyHandle(.show)
        let id = rune_linux_id(session.window)
        let end = ProcessInfo.processInfo.systemUptime + 15
        while rune_desktop_linux_unfocused_clipboard() != 0 && ProcessInfo.processInfo.systemUptime < end {
            var event = RuneLinuxEvent()
            let n = rune_linux_next_event(10, &event)
            defer { if n == 1 { rune_linux_free(event.text) } }
            try #require(n >= 0)
            let redraw = n == 1 && event.windowID == id && session.handleNativeEvent(event)
            _ = try session.turn(redraw: redraw)
        }
        try #require(rune_desktop_linux_unfocused_clipboard() == 0)
        let replacement = ClipboardOffer().text("wayland")
        try board.writeFormats(replacement).get()
        #expect(LinuxSelectionWorker.liveFallback == nil)
        #expect(board.holdsOffer(replacement))
        #expect(notices.values == ["refused", "late", "timeout", "early"])
        #expect(board.readFormat(ClipboardMIME.textPlain) == Data("wayland".utf8))
        board.clear()
    }
}
#endif
