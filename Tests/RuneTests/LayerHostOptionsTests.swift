// crates/rune/src/platform/embed/{options,options_tests}.rs
import Testing
@testable import Rune
#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore
#endif

@MainActor
@Suite("Embedded opaque and transparent surfaces")
struct LayerHostOptionsTests {
    @Test func optionsAreValuesAndDefaultToOpaque() {
        let o = LayerHostOptions()
        #expect(o == .default && !o.isTransparent)
        let t = o.transparent()
        #expect(t.isTransparent && !o.isTransparent)
        #expect(!t.transparent(false).isTransparent)
    }

    @Test func automaticOpaqueFallbackAndRequiredTransparentModes() throws {
        #expect(try selectEmbedAlphaMode(transparent: false, supported: [.postMultiplied, .opaque]) == .opaque)
        #expect(try selectEmbedAlphaMode(transparent: false, supported: [.preMultiplied]) == .auto)
        #expect(try selectEmbedAlphaMode(transparent: false, supported: []) == .auto)
        #expect(try selectEmbedAlphaMode(transparent: true,
            supported: [.opaque, .postMultiplied, .preMultiplied]) == .preMultiplied)
        #expect(try selectEmbedAlphaMode(transparent: true, supported: [.postMultiplied]) == .postMultiplied)
        for modes: [EmbedAlphaMode] in [[], [.opaque], [.opaque, .inherit], [.auto]] {
            #expect(throws: EmbedError.transparentUnsupported) {
                try selectEmbedAlphaMode(transparent: true, supported: modes)
            }
        }
        #expect(EmbedError.transparentUnsupported.description.contains("transparent"))
        #expect(String(describing: EmbedError.surface("null CAMetalLayer pointer")) == "null CAMetalLayer pointer")
    }

    @Test func transparentHostRetainsFlatTextAcrossScaleAndBlendChanges() throws {
        let spec = AppSpec(size: Vec2(100, 40), state: 0) { _, _ in text("ink") }
        let host = try LayerHost(spec: spec, scale: 1, options: .default.transparent())
        func verify() {
            #expect(host.isTransparent && host.runtime.transparent())
            #expect(host.runtime.clearColor == .transparent)
            #expect(host.runtime.subpixelOrder() == .flat)
            #expect(!host.runtime.textSystem.smoothing.isLCD)
        }
        verify()
        host.runtime.setFontSmoothing(.windfoilRgb)
        _ = host.frame(at: 0)
        verify()
        host.resize(viewport: Vec2(80, 30), scale: 2)
        host.runtime.setSrgbBlend(false)
        _ = host.frame(at: 0.1)
        verify()
        host.detachSurface()
        verify()
    }

    #if canImport(Metal) && canImport(QuartzCore)
    @Test func transparentMetalLayerStaysNonOpaqueAfterReattachment() throws {
        var starts = 0
        let viewport = Vec2(96, 40)
        let spec = AppSpec(state: 0, setup: { _ in starts += 1 }) { _, _ in el() }
        let options = LayerHostOptions.default.transparent()
        #expect(throws: EmbedError.surface("null CAMetalLayer pointer")) {
            try LayerHost.fromCoreAnimationLayerWithOptions(
                nil, spec: spec, state: 1, viewport: viewport, scale: 1, options: options)
        }
        #expect(starts == 0)
        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let a = CAMetalLayer()
        a.device = device
        let host = try LayerHost.fromCoreAnimationLayerWithOptions(
            a, spec: spec, state: 1, viewport: viewport, scale: 1, options: options)
        #expect(!a.isOpaque && host.isTransparent)
        #expect(host.runtime.subpixelOrder() == .flat)
        host.detachSurface()
        let b = CAMetalLayer()
        b.device = device
        try host.attachCoreAnimationLayer(b, viewport: viewport, scale: 2)
        #expect(!b.isOpaque && host.runtime.state == 1)
        #expect(starts == 1)
        host.detachSurface()
    }
    #endif

    #if canImport(CRuneGL) && (os(Linux) || os(Windows))
    @Test func invalidOptionsConstructorReturnsTypedErrorBeforeSetup() {
        var starts = 0
        let spec = AppSpec(state: 0, setup: { _ in starts += 1 }) { _, _ in el() }
        do {
            _ = try LayerHost.fromWindowHandleWithOptions(
                display: .windows, window: .xlib(window: 0), spec: spec, state: 1,
                viewport: Vec2(60, 30), scale: 1, options: .default.transparent())
            Issue.record("accepted incompatible handles")
        } catch {
            guard case .surface(let message) = error else {
                Issue.record("wrong failure for an invalid handle")
                return
            }
            #expect(!message.isEmpty)
        }
        #expect(starts == 0)
    }
    #endif
}
