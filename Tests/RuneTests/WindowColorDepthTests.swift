// crates/rune/src/runtime/paint/blend.rs, window/spec.rs
import Testing
@testable import Rune

@Suite("Window wide-color drawable depth")
@MainActor
struct WindowColorDepthTests {
    private func app() -> App<Int> {
        App(title: "Primary", size: Vec2(72, 64), state: 0) { _, _ in el().sizeFull() }
    }

    @Test func requestsOnlyInvalidateOnChangeAndRemainIndependentOfBlend() {
        let rt = app().makeRuntime()
        _ = rt.frame(at: 0)
        let srgb = rt.srgbBlend
        #expect(rt.wideColorDepth() == .float16)
        rt.setWideColorDepth(.float16)
        #expect(!rt.hasPendingCommit)
        let stale = rt.updateIf(at: 0.1) { _, tx in
            tx.setWideColorDepth(.compact)
            return false
        }
        #expect(stale && rt.hasPendingCommit)
        #expect(rt.wideColorDepth() == .compact && rt.srgbBlend == srgb)
        _ = rt.frame(at: 0.2)
        #expect(!rt.updateIf(at: 0.3) { _, tx in tx.setWideColorDepth(.compact); return false })
        #expect(!rt.hasPendingCommit)
        var reset = Tx()
        reset.setWideColorDepth(.float16)
        rt.update { _, tx in tx.setWideColorDepth(.compact); tx.merge(reset) }
        #expect(rt.wideColorDepth() == .float16 && rt.srgbBlend == srgb)
    }

    @Test func desktopWindowsAndOverlayOptionsRetainTheirOwnPreference() throws {
        var main = app().wideColor(true).wideColorDepth(.compact)
        let ordinary = AppWindowSpec.fromApp(main)
        #expect(ordinary.wideColorDepth == .compact)
        #expect(ordinary.wideColorDepth(.float16).windowApp().wideColorDepthValue == .float16)
        #expect(SharedWindowSettings(ordinary).wideColorDepth == .compact)
        main.sharedWindow(SharedWindowSpec("shared", title: "Panel", size: Vec2(36, 40)) { _, _ in
            el()
        }.wideColorDepth(.float16))
        let rt = main.makeRuntime()
        #expect(rt.wideColorDepth() == .compact)
        let entry = try #require(main.childWindows.first?.nativeHostEntry as? TypedHostedWindowEntry<Int>)
        #expect(entry.spec.wideColorDepth == .float16)
        let panel = OverlaySpec(name: "toast", size: Vec2(60, 30), makeState: { 1 }) { _, _ in el() }
        let defaults = OverlayDefaults(from: rt)
        var normal = ConfiguredOverlay(spec: panel)
        defaults.inherit(&normal)
        let a = OverlayHandle(configured: normal, inCanvas: true)
        defer { a.close() }
        #expect(a.runtime.wideColorDepth() == .float16)
        var configured = panel.wideColorDepth(.compact)
        defaults.inherit(&configured)
        let b = OverlayHandle(configured: configured, inCanvas: true)
        defer { b.close() }
        #expect(b.runtime.wideColorDepth() == .compact)
        #expect(b.runtime.srgbBlend == a.runtime.srgbBlend)
    }
}
