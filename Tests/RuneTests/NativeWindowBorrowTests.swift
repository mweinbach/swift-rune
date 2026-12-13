import Foundation
import Testing
@testable import Rune

@Suite("Native window and display borrows", .serialized)
struct NativeWindowBorrowTests {
    @Test func callbacksRespectBindingAndCanReenterTheHandle() throws {
        let handle = WindowHandle(key: "raw")
        #expect(!handle.raise())
        #expect(throws: WindowHandleError.closed) { try handle.withRawHandle { _ in 1 } }
        handle.attachNativeHandles {
            NativeWindowBorrow(window: .xlib(window: 17),
                               display: .xlib(display: OpaquePointer(bitPattern: 1)!, screen: 3),
                               raise: { true })
        }
        let screen = try handle.withRawHandle { window in
            #expect(window == .xlib(window: 17))
            #expect(handle.raise())
            return try handle.withRawDisplayHandle { display in
                guard case .xlib(_, let screen) = display else { return Int32(-1) }
                return screen
            }
        }
        #expect(screen == 3)
        enum Failure: Error { case deliberate }
        #expect(throws: Failure.deliberate) { try handle.withRawHandle { _ in throw Failure.deliberate } }
        handle.unbind()
        #expect(throws: WindowHandleError.closed) { try handle.withRawDisplayHandle { _ in 1 } }
        #expect(!handle.raise())
        #expect(handle.markClosed())
        handle.attachNativeHandles { NativeWindowBorrow(window: .xlib(window: 1), display: .windows, raise: { true }) }
        #expect(!handle.raise())
    }

    @Test func closeRetiresCommandsBeforeItEndsTheReleaseBorrow() throws {
        let handle = WindowHandle(key: "release")
        handle.attachNativeHandles {
            NativeWindowBorrow(window: .xlib(window: 23), display: .windows, raise: { true })
        }
        #expect(handle.markClosed())
        #expect(!handle.raise())
        let id = try handle.withRawHandle { raw in raw == .xlib(window: 23) }
        let display = try handle.withRawDisplayHandle { raw in raw == .windows }
        #expect(id && display)
        handle.unbind()
        #expect(throws: WindowHandleError.closed) { try handle.withRawHandle { _ in true } }
        #expect(throws: WindowHandleError.closed) { try handle.withRawDisplayHandle { _ in true } }
    }

    #if os(Linux) || os(Windows) || os(macOS)
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func nativeWindowAndDisplayComeFromTheSameBackend() throws {
        let app = App(title: "Rune native handle", size: Vec2(500, 400), state: 0) { _, _ in el().sizeFull() }
        let control = app.handle()
        var live: WindowHandle?
        var matched = false
        let spec = AppWindowSpec.fromApp("raw", app).onReady { handle in
            live = handle
            defer { control.quit() }
            do {
                matched = try handle.withRawHandle { window in
                    try handle.withRawDisplayHandle { display in
                        switch (window, display) {
                        #if os(Linux)
                        case let (.xlib(window), .xlib(_, screen)): return window != 0 && screen >= 0
                        case let (.wayland(surface), .wayland(display)): return surface != display
                        #elseif os(Windows)
                        case (.win32, .windows): return true
                        #elseif os(macOS)
                        case (.appKit, .appKit): return true
                        #endif
                        default: return false
                        }
                    }
                }
                #if os(Linux)
                #expect(!handle.raise())
                #else
                #expect(handle.raise())
                #endif
            } catch { Issue.record(error) }
        }
        let watchdog = DispatchWorkItem { control.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([spec.boxed()], arguments: [])
        #expect(matched)
        let handle = try #require(live)
        #expect(throws: WindowHandleError.closed) { try handle.withRawHandle { _ in true } }
    }
    #endif
}
