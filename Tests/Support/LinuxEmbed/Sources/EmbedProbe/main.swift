import EmbedWindow
import Rune

@main @MainActor
enum EmbedProbe {
    static let kind = CommandLine.arguments[1]
    static let size = Vec2(128, 96)
    static let red: UInt32 = 0xff0000
    static let green: UInt32 = 0x00ff00
    static var starts = 0
    static var factories = 0
    final class CountCompositor: Compositor {
        var draws = 0
        func render(frame: CompositorFrame<Bool>) {
            draws += 1
            frame.drawUI()
        }
    }
    static let spec = AppSpec(state: false, setup: { _ in starts += 1 }) { on, _ in
        el().sizeFull().bg(on ? Color(r: 0, g: 1, b: 0, a: 1) : Color(r: 1, g: 0, b: 0, a: 1))
    }

    static func handles(_ window: OpaquePointer) -> (EmbedDisplayHandle, EmbedWindowHandle) {
        let display = OpaquePointer(probe_display(window))
        let id = probe_window(window)
        switch kind {
        case "xlib": return (.xlib(display: display), .xlib(window: id))
        case "xcb": return (.xcb(connection: display), .xcb(window: UInt32(id)))
        case "wayland": return (.wayland(display: display), .wayland(surface: OpaquePointer(bitPattern: id)))
        default: fatalError("expected xlib, xcb or wayland")
        }
    }

    static func attach(_ window: OpaquePointer, state: Bool) throws -> LayerHost<Bool> {
        let (display, handle) = handles(window)
        let host = try LayerHost.fromWindowHandle(display: display, window: handle,
                                                  spec: spec, state: state, viewport: size, scale: 1)
        probe_check_context()
        precondition(host.hasSurface && host.runtime.state == state)
        return host
    }

    static func draw(_ host: LayerHost<Bool>, _ window: OpaquePointer, _ time: Double, _ rgb: UInt32) {
        let result = host.frame(at: time)
        precondition(result.drew, "draw failed: \(String(describing: host.lastPresentationError))")
        probe_check_window(window, rgb)
    }

    static func main() throws {
        probe_start()
        defer { probe_finish() }
        let a = probe_open(0, kind == "xcb" ? 1 : 0)!
        let b = probe_open(1, kind == "xcb" ? 1 : 0)!
        defer { probe_close(a); probe_close(b) }
        let first = try attach(a, state: false)
        let second = try attach(b, state: true)
        defer { first.detachSurface(); second.detachSurface() }
        draw(first, a, 0, red)
        draw(second, b, 0, green)
        first.resize(viewport: .zero)
        precondition(!first.frame(at: 0.01).drew)
        first.resize(viewport: Vec2(64, 48), scale: 2)
        first.update { state, _ in state.toggle() }
        first.runtime.settleAll()
        draw(first, a, 0.02, green)
        do {
            try first.attachWindowHandle(display: .windows, window: .xlib(window: 0), viewport: size, scale: 1)
            fatalError("invalid handles were accepted")
        } catch is EmbedSurfaceError {}
        precondition(first.hasSurface)
        first.trimMemory(all: true)
        draw(first, a, 0.03, green)
        first.detachSurface()
        first.detachSurface()
        precondition(!first.hasSurface && !first.frame(at: 0.04).drew)
        probe_check_window(a, green)
        second.update { state, _ in state.toggle() }
        second.runtime.settleAll()
        draw(second, b, 0.05, red)
        second.detachSurface()
        let (display, handle) = handles(b)
        try first.attachWindowHandle(display: display, window: handle, viewport: size, scale: 1)
        draw(first, b, 0.06, green)
        try first.attachWindowHandle(display: display, window: handle, viewport: size, scale: 1)
        draw(first, b, 0.07, green)
        precondition(starts == 2)
        first.detachSurface()
        probe_check_window(b, green)
        let alpha = probe_supports_alpha(b) != 0
        do {
            let transparent = try LayerHost.fromWindowHandleWithOptions(
                display: display, window: handle, spec: spec, state: false, viewport: size,
                scale: 1, options: .default.transparent())
            defer { transparent.detachSurface() }
            precondition(alpha && transparent.isTransparent && transparent.runtime.transparent())
            transparent.runtime.setFontSmoothing(.windfoilRgb)
            precondition(transparent.runtime.subpixelOrder() == .flat)
            draw(transparent, b, 0, red)
            transparent.detachSurface()
            try transparent.attachWindowHandle(display: display, window: handle, viewport: size, scale: 1)
            draw(transparent, b, 0.01, red)
            precondition(transparent.runtime.clearColor == .transparent)
        } catch EmbedError.transparentUnsupported {
            precondition(!alpha)
        }
        precondition(starts == (alpha ? 3 : 2))
        probe_check_context()
        let compositor = CountCompositor()
        let app = spec.withInit {
            factories += 1
            return true
        }.srgbBlend(false).compositor(compositor)
        let prior = starts
        do {
            _ = try LayerHost.fromWindowHandleApp(display: .windows, window: .xlib(window: 0),
                                                  app: app, viewport: size, scale: 1)
            fatalError("invalid handles were accepted")
        } catch { precondition(factories == 0 && starts == prior) }
        let configured = try LayerHost.fromWindowHandleApp(display: display, window: handle, app: app,
                                                           viewport: size, scale: 1)
        draw(configured, b, 0, green)
        precondition(compositor.draws == 1)
        configured.detachSurface()
        configured.update { state, _ in state = false }
        try configured.attachWindowHandle(display: display, window: handle, viewport: size, scale: 1)
        draw(configured, b, 0.1, red)
        precondition(compositor.draws == 2 && factories == 1 && starts == prior + 1)
        configured.detachSurface()
        for fromApp in [true, false] {
            let before = factories
            do {
                let host = try LayerHost.fromWindowHandleAppWithOptions(
                    display: display, window: handle, app: app.transparent(fromApp), viewport: size, scale: 1,
                    options: .default.transparent(!fromApp))
                defer { host.detachSurface() }
                precondition(alpha && host.isTransparent && host.runtime.transparent())
                precondition(factories == before + 1)
                draw(host, b, 0, green)
            } catch EmbedError.transparentUnsupported {
                precondition(!alpha && factories == before)
            }
        }
        probe_check_context()
        print("PASS \(kind) host-owned windows, context restoration, alpha mode, configured compositor and reattachment")
    }
}
