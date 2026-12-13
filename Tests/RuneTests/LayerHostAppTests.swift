// crates/rune/src/platform/embed{_tests,/desktop_tests}.rs
import Testing
@testable import Rune
#if canImport(CRuneOffscreenGL) && (os(macOS) || os(Windows) || os(Linux))
import CRuneOffscreenGL
#endif
#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore
#endif

@MainActor
@Suite("App-configured embedded hosts")
struct LayerHostAppTests {
    private final class Recorder: Compositor {
        var events: [String] = []
        var reports: [PanicReport] = []
        var draws = 0

        func render(frame: CompositorFrame<Bool>) {
            draws += 1
            frame.drawUI()
        }
    }

    private func makeApp(_ recorder: Recorder) -> App<Bool> {
        var spec = AppSpec<Bool>.withoutInit(title: "Embedded", size: Vec2(128, 96)) { broken, cx in
            if broken { cx.reportPanic("embedded error", file: "Panel.swift", line: 21, column: 8) }
            return el().sizeFull().key("healthy")
        }
        spec.setupState = { _, _ in recorder.events.append("setup") }
        return spec.withInit {
            recorder.events.append("init")
            return true
        }
        .colorScheme(.light)
        .srgbBlend(false)
        .capturePanicLocation(true)
        .compositor(recorder)
        .onPanic { _, report, _ in recorder.reports.append(report) }
        .recoverPanicsWith { _, report, _ in text(report.message).key("fallback") }
    }

    @Test func configuredStatePanicAndAppearanceSurviveHostChanges() throws {
        let recorder = Recorder()
        let app = makeApp(recorder).transparent()
        #expect(recorder.events.isEmpty)
        let host = LayerHost(app: app, viewport: Vec2(80, 64), scale: 1, dark: true)
        let rt = host.runtime
        #expect(recorder.events == ["init", "setup"])
        #expect(rt.viewport == Vec2(80, 64))
        #expect(rt.effectiveColorScheme() == .light)
        #expect(!rt.srgbBlend)
        #expect(rt.edrHasCompositor)
        #expect(host.isTransparent && rt.transparent() && rt.subpixelOrder() == .flat)

        rt.setWindowKey("embedded")
        #expect(host.frame(at: 0).drew)
        let report = try #require(recorder.reports.first)
        #expect(report.message == "embedded error")
        #expect(report.context == "window=embedded")
        #expect(report.location == "Panel.swift:21:8")
        #expect(rt.find("fallback") != nil)
        host.update { broken, _ in broken = false }
        rt.recoverPanic(at: 0.1)
        host.resize(viewport: Vec2(112, 80), scale: 2)
        #expect(host.frame(at: 0.1).drew)
        #expect(rt.panicReport == nil)
        #expect(rt.find("healthy") != nil)
        #expect(recorder.reports.count == 1)
        #expect(recorder.events == ["init", "setup"])
        let second = LayerHost(app: makeApp(Recorder()), options: .default.transparent())
        #expect(second.isTransparent && second.runtime.transparent())
    }

    @Test func invalidHandleDoesNotRunFactoryOrSetup() {
        let recorder = Recorder()
        let app = makeApp(recorder)
        let size = Vec2(80, 64)
        #if canImport(Metal) && canImport(QuartzCore)
        #expect(throws: EmbedError.surface("null CAMetalLayer pointer")) {
            try LayerHost.fromCoreAnimationLayerApp(nil, app: app, viewport: size, scale: 1)
        }
        #elseif canImport(CRuneGL) && os(Android)
        #expect(throws: EmbedError.self) {
            try LayerHost.fromNativeWindowApp(nil, app: app, viewport: size, scale: 1)
        }
        #elseif canImport(CRuneGL) && (os(Linux) || os(Windows))
        #expect(throws: EmbedError.self) {
            try LayerHost.fromWindowHandleApp(display: .windows, window: .xlib(window: 0),
                                              app: app, viewport: size, scale: 1)
        }
        #endif
        #expect(recorder.events.isEmpty)
    }

    #if canImport(CRuneOffscreenGL) && (os(macOS) || os(Windows) || os(Linux))
    @Test func appCompositorRendersTheFallbackIntoTheCallerFramebuffer() throws {
        var diagnostics = [CChar](repeating: 0, count: 512)
        let context = try #require(rune_offscreen_gl_open(&diagnostics, 512))
        defer { rune_offscreen_gl_close(context) }
        #if os(Linux)
        let gles = true
        #else
        let gles = false
        #endif
        let renderer = try OpenGLLayerRenderer(resolve: rune_offscreen_gl_proc, isGLES: gles)
        defer { renderer.close() }
        let recorder = Recorder()
        let host = LayerHost(app: makeApp(recorder), scale: 1)
        try #require(rune_offscreen_gl_bind(context, 128, 96) != 0)
        #expect(try renderer.draw(host, at: 0).drew)
        #expect(recorder.draws == 1)
        #expect(recorder.reports.count == 1)
    }
    #endif
}
