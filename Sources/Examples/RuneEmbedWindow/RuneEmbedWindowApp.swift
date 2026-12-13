import Foundation
import Rune
#if os(Linux)
import CRuneLinux
#elseif os(Windows)
import CRuneWin32
#endif

/// A host-owned window feeds a LayerHost through its native handles.
/// The outer event loop, input and surface lifetime belong to this example.
@main
enum RuneEmbedWindowApp {
    struct State: Equatable {
        var presses: UInt32 = 0
        var scroll: Float = 0
    }

    static let title = "embed_window"
    static let size = Vec2(480, 320)

    static func spec() -> AppSpec<State> {
        AppSpec(title: title, size: size, state: State()) { state, _ in
            col().key("root").sizeFull().p(24).gap(12).fill(oklch(0.18, 0.02, 265))
                .child(text("Embedded by raw window handle").font(TextStyle(size: 20, weight: 600)))
                .child(col().key("button").w(240).h(56).radius(12).center().fill(oklch(0.55, 0.15, 220))
                    .child(text("Pressed \(state.presses) times").font(TextStyle(size: 15, weight: 500)))
                    .onPress { state in state.presses += 1 })
                .child(text(String(format: "Wheel sum: %.1f", state.scroll)).font(TextStyle(size: 13, weight: 400)))
        }
    }

    final class Driver {
        let ui: LayerHost<State>
        private(set) var cursor = Vec2.zero
        private(set) var scale: Float

        init(_ ui: LayerHost<State>, scale: Float) {
            self.ui = ui
            self.scale = scale
        }

        func resize(pixels: Vec2, scale: Float) {
            self.scale = scale
            ui.resize(viewport: Vec2(pixels.x / scale, pixels.y / scale), scale: scale)
        }

        func move(pixels: Vec2, at time: Double) {
            move(to: Vec2(pixels.x / scale, pixels.y / scale), at: time)
        }

        func move(to point: Vec2, at time: Double) {
            cursor = point
            ui.runtime.pointerMove(to: cursor, at: time)
        }

        func press(_ down: Bool, at time: Double) {
            if down { ui.runtime.pointerDown(at: cursor, at: time) }
            else { ui.runtime.pointerUp(at: cursor, at: time) }
        }

        func wheel(_ amount: Float, pixels: Bool, at time: Double) {
            let dy = pixels ? amount / scale : amount * 32
            ui.runtime.update(at: time) { state, _ in state.scroll += dy }
            ui.runtime.wheel(WheelEvent(dy: dy, precise: pixels, notch: !pixels), at: cursor, now: time)
        }

        func frame(at time: Double) throws {
            _ = ui.frame(at: time)
            if let error = ui.lastPresentationError { throw error }
        }
    }

    #if os(Linux)
    private static func geometry(_ window: OpaquePointer) -> (pixels: Vec2, scale: Float) {
        var w: Int32 = 0, h: Int32 = 0, pw: Int32 = 0, ph: Int32 = 0
        rune_linux_size(window, &w, &h, &pw, &ph)
        let scale = w > 0 && pw > 0 ? Float(pw) / Float(w) : 1
        return (Vec2(Float(pw), Float(ph)), scale)
    }

    static func runLinux(until done: ((Driver) throws -> Bool)? = nil) throws {
        guard rune_linux_group_begin() != 0 else { throw EmbedSurfaceError(String(cString: rune_linux_error())) }
        defer { rune_linux_group_end() }
        var options = RuneLinuxWindowOptions()
        options.width = Int32(size.x)
        options.height = Int32(size.y)
        options.resizable = true
        options.visible = true
        // Ask for a window without a pre-existing GL drawable. The LayerHost
        // supplies the only renderer for its Xlib window or Wayland surface.
        guard let window = rune_linux_open_cpu(title, options) else {
            throw EmbedSurfaceError(String(cString: rune_linux_error()))
        }
        defer { rune_linux_close(window) }
        var raw = RuneLinuxNativeHandles()
        guard rune_linux_native_handles(window, &raw) != 0, let display = raw.display else {
            throw EmbedSurfaceError("No native display for the embedded window")
        }
        let connection: EmbedDisplayHandle
        let drawable: EmbedWindowHandle
        if let surface = raw.surface {
            connection = .wayland(display: OpaquePointer(display))
            drawable = .wayland(surface: OpaquePointer(surface))
        } else {
            connection = .xlib(display: OpaquePointer(display), screen: raw.screen)
            drawable = .xlib(window: raw.xid)
        }
        let initial = geometry(window)
        let viewport = Vec2(initial.pixels.x / initial.scale, initial.pixels.y / initial.scale)
        let ui = try LayerHost.fromWindowHandle(display: connection, window: drawable,
            spec: spec(), state: State(), viewport: viewport, scale: initial.scale)
        defer { ui.detachSurface() }
        let driver = Driver(ui, scale: initial.scale)
        let start = ProcessInfo.processInfo.systemUptime
        func now() -> Double { ProcessInfo.processInfo.systemUptime - start }
        var deadline = 0.0
        while true {
            let time = now()
            if time >= deadline {
                try driver.frame(at: time)
                if try done?(driver) == true { return }
                deadline = time + 0.016
            }
            var event = RuneLinuxEvent()
            let result = rune_linux_next_event(Int32(max(0, ceil(1000 * (deadline - now())))), &event)
            guard result >= 0 else { throw EmbedSurfaceError(String(cString: rune_linux_error())) }
            guard result > 0 else { continue }
            defer { rune_linux_free(event.text) }
            if event.kind == RuneLinuxQuit { return }
            guard event.windowID == rune_linux_id(window) else { continue }
            switch event.kind {
            case RuneLinuxClose: return
            case RuneLinuxResized, RuneLinuxDisplayChanged:
                let current = geometry(window)
                driver.resize(pixels: current.pixels, scale: current.scale)
            case RuneLinuxExposed: ui.runtime.markNeedsCommit()
            case RuneLinuxMotion, RuneLinuxButton, RuneLinuxWheel:
                // The Linux event API already reports logical surface points.
                driver.move(to: Vec2(event.x, event.y), at: now())
                if event.kind == RuneLinuxButton, event.code == 1 {
                    driver.press(event.active, at: now())
                } else if event.kind == RuneLinuxWheel {
                    driver.wheel(event.dy, pixels: false, at: now())
                }
            default: break
            }
        }
    }
    #elseif os(Windows)
    private final class WindowsLoop {
        let driver: Driver
        var error: Error?
        let start = ProcessInfo.processInfo.systemUptime
        init(_ driver: Driver) { self.driver = driver }

        func dispatch(_ event: RuneWinEvent) -> Int32 {
            let time = ProcessInfo.processInfo.systemUptime - start
            let pixels = Vec2(Float(event.x), Float(event.y))
            switch event.kind {
            case RUNE_WIN_CLOSE:
                driver.ui.detachSurface()
                return 1
            case RUNE_WIN_FRAME:
                do { try driver.frame(at: time) }
                catch {
                    self.error = error
                    return -2
                }
                return 16
            case RUNE_WIN_SIZE:
                driver.resize(pixels: pixels, scale: event.dpi > 0 ? Float(event.dpi) / 96 : 1)
            case RUNE_WIN_MOVE, RUNE_WIN_DOWN, RUNE_WIN_UP, RUNE_WIN_WHEEL:
                driver.move(pixels: pixels, at: time)
                if event.kind == RUNE_WIN_WHEEL, event.horizontal == 0 {
                    driver.wheel(event.ticks, pixels: false, at: time)
                } else if (event.kind == RUNE_WIN_DOWN || event.kind == RUNE_WIN_UP), event.value == 0 {
                    driver.press(event.kind == RUNE_WIN_DOWN, at: time)
                }
            default: break
            }
            return 0
        }
    }

    static func runWindows() throws {
        var error = [CChar](repeating: 0, count: 512)
        let window = (Array(title.utf16) + [0]).withUnsafeBufferPointer { name in
            rune_win_create_cpu(name.baseAddress, Int32(size.x), Int32(size.y), 0, 0, 1, &error, 512)
        }
        guard let window else {
            let bytes = error.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
            throw EmbedSurfaceError(String(decoding: bytes, as: UTF8.self))
        }
        defer { rune_win_destroy(window) }
        guard let hwnd = rune_win_hwnd(window) else { throw EmbedSurfaceError("Missing HWND") }
        let ui = try LayerHost.fromWindowHandle(display: .windows, window: .win32(hwnd: hwnd),
            spec: spec(), state: State(), viewport: size, scale: 1)
        defer { ui.detachSurface() }
        let loop = WindowsLoop(Driver(ui, scale: 1))
        let result = rune_win_run(window, Unmanaged.passUnretained(loop).toOpaque(), { context, event in
            guard let context, let event else { return 0 }
            return Unmanaged<WindowsLoop>.fromOpaque(context).takeUnretainedValue().dispatch(event.pointee)
        }, 0)
        if let error = loop.error { throw error }
        if result < 0 { throw EmbedSurfaceError("The host event loop failed") }
    }
    #endif

    @MainActor static func main() throws {
        // Let Rune's snapshot and script tooling exercise the same editor
        // without constructing a native parent or taking over its event loop.
        if isHeadless() {
            try RuneApp.run(spec())
            return
        }
        #if os(Linux)
        try runLinux()
        #elseif os(Windows)
        try runWindows()
        #else
        print("embed_window uses Windows and Linux raw handles. Apple hosts use a Core Animation layer and Android uses a native window.")
        #endif
    }
}
