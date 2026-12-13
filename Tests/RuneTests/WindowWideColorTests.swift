import Testing
@testable import Rune
#if canImport(Metal)
import Metal
#endif
#if os(macOS)
import AppKit
import QuartzCore
#endif

@Suite("Window color spaces and extended sRGB blending")
struct WindowWideColorTests {
    @Test func builderDefaultsToLinearAndWindowAndOverlayKeepTheRequestedBlend() {
        let app = App(title: "Gamut", size: Vec2(20, 20), state: ()) { _, _ in el() }
        #expect(!app.wideColorEnabled && app.wideColorBlendValue == .linear)
        let configured = app.wideColor(true).wideColorBlend(.srgb).frameLatency(1).vsync(false)
        let window = AppWindowSpec(app: configured)
        #expect(window.wideColor && window.wideColorBlend == .srgb && !window.vsync)
        #expect(window.frameLatency == 1)
        #expect(window.wideColorBlend(.linear).wideColorBlend == .linear)
        let spec = OverlaySpec<Void>(name: "Gamut", size: Vec2(20, 20), makeState: { () }, view: { _, _ in el() })
        let overlay = ConfiguredOverlay(spec: spec)
        #expect(!overlay.options.wideColor && overlay.options.wideColorBlend == .linear)
        #expect(overlay.wideColor(true).wideColorBlend(.srgb).options.wideColorBlend == .srgb)
    }

    @Test func sdrFallbackPrefersEncodedFormatAndCompatibleUnencodedView() {
        let caps = WindowSurfaceCapabilities(formats: [.bgra8UnormSrgb, .rgba16Float])
        #expect(WindowSurfaceFormat.select(caps, srgbBlend: true, wideColor: true) ==
                WindowSurfaceFormat(format: .bgra8UnormSrgb, viewFormats: [.bgra8Unorm]))
        #expect(WindowSurfaceFormat.select(caps, srgbBlend: false, wideColor: true) ==
                WindowSurfaceFormat(format: .bgra8UnormSrgb))
        #expect(WindowSurfaceFormat.select(.metal, srgbBlend: true, wideColor: false, blend: .srgb) ==
                WindowSurfaceFormat(format: .bgra8Unorm))
        #expect(WindowSurfaceFormat.select(.init(formats: []), srgbBlend: true, wideColor: true) == nil)
        let format = WindowSurfaceFormat(format: .rgba8UnormSrgb)
        #expect(format.blendTarget(srgbBlend: true) == .rgba8Unorm)
        #expect(format.blendTarget(srgbBlend: false) == .rgba8UnormSrgb)
    }

    @Test func bothFloatFormatAndItsOwnColorSpacesAreRequired() {
        let unmatched = WindowSurfaceCapabilities(formats: [.bgra8Unorm, .rgba16Float],
            colorSpaces: [.bgra8Unorm: [.extendedSrgbLinear, .extendedSrgb]])
        let missing = WindowSurfaceCapabilities(formats: [.bgra8Unorm],
            colorSpaces: [.rgba16Float: [.extendedSrgbLinear, .extendedSrgb]])
        for caps in [unmatched, missing] {
            #expect(!caps.supports(.extendedSrgb) && !caps.supports(.extendedSrgbLinear))
            #expect(WindowSurfaceFormat.select(caps, srgbBlend: true, wideColor: true) ==
                    WindowSurfaceFormat(format: .bgra8Unorm))
        }
    }

    @Test func blendSelectionAndLiveSwitchRespectLinearOnlyAndGammaOnlySurfaces() throws {
        for mode in 0..<4 {
            var colorSpaces = Set<WindowSurfaceColorSpace>()
            if mode & 1 != 0 { colorSpaces.insert(.extendedSrgbLinear) }
            if mode & 2 != 0 { colorSpaces.insert(.extendedSrgb) }
            let caps = WindowSurfaceCapabilities(formats: [.bgra8Unorm, .bgra8UnormSrgb, .rgba16Float],
                                                 colorSpaces: [.rgba16Float: colorSpaces])
            for srgb in [false, true] {
                for blend in [WideColorBlend.linear, .srgb] {
                    var selected = try #require(WindowSurfaceFormat.select(
                        caps, srgbBlend: srgb, wideColor: true, blend: blend))
                    let wantsGamma = srgb && blend == .srgb && mode & 2 != 0
                    let wide = wantsGamma || mode & 1 != 0
                    #expect(selected.isWideColor == wide)
                    #expect(selected.effectiveSrgbBlend(srgb) == (wide ? wantsGamma : srgb))
                    if wide {
                        #expect(selected.format == .rgba16Float && selected.viewFormats.isEmpty)
                        let linear = selected.reblend(false, capabilities: caps)
                        #expect(linear == (mode == 2))
                        let gamma = selected.reblend(true, capabilities: caps)
                        #expect(gamma == (mode & 2 != 0))
                        #expect(selected.colorSpace == (gamma ? .extendedSrgb : .extendedSrgbLinear))
                    }
                }
            }
        }
    }

    @Test func negativeAndAboveOneClearChannelsSurviveGammaAndLinearFrames() {
        let color = Color.p3(1, 0, 0)
        let runtime = Runtime(state: color, viewport: Vec2(16, 16), pixelScale: 1) { color, _ in
            el().sizeFull().bg(color)
        }
        let encoded = runtime.renderFrame(at: 0).clearColor
        #expect(encoded.x > 1 && encoded.y > -0.24 && encoded.y < -0.22)
        #expect(abs(encoded.x - Color.extendedSrgbEncode(color.r)) < 1e-6)
        #expect(abs(encoded.y - Color.extendedSrgbEncode(color.g)) < 1e-6)
        #expect(abs(encoded.z - Color.extendedSrgbEncode(color.b)) < 1e-6)
        runtime.update(at: 0) { _, tx in tx.setSrgbBlend(false) }
        let linear = runtime.renderFrame(at: 1 / 60).clearColor
        #expect(linear == SIMD4(color.r, color.g, color.b, 1))
    }

    @Test func gammaAndLinearPaintPreserveP3PrimariesInTheInstanceStream() throws {
        let red = Color.p3(1, 0, 0)
        for srgb in [false, true] {
            let runtime = Runtime(state: (), viewport: Vec2(64, 16), pixelScale: 1) { _, _ in
                row().sizeFull().child(el().key("red").size(16, 16).bg(red))
            }
            runtime.srgbBlend = srgb
            let frame = runtime.renderFrame(at: 0)
            let value = try #require(frame.instances.first { $0.params.y == KIND_RECT && $0.fill.x > 0.8 }?.fill)
            let reference = red.simd4(srgb: srgb)
            #expect(value.x > 1 && value.y < 0 && value.z < 0)
            #expect(abs(value.x - reference.x) < 0.0001)
            #expect(abs(value.y - reference.y) < 0.0001)
            #expect(abs(value.z - reference.z) < 0.0001)
        }
    }

    #if os(macOS)
    @MainActor
    @Test func liveWideLayerSwitchPreservesFloatTargetAndAvoidsRedundantConfigure() {
        let layer = CAMetalLayer()
        MacOSMetalLayerSurface.pinContents(layer, wideColor: true)
        #expect(layer.pixelFormat == .rgba16Float)
        #expect(!MacOSMetalLayerSurface.applyWideColorLayer(layer, srgbBlend: false))
        #expect(MacOSMetalLayerSurface.applyWideColorLayer(layer, srgbBlend: true))
        #expect(layer.pixelFormat == .rgba16Float)
        #expect(layer.wantsExtendedDynamicRangeContent)
        #expect(!MacOSMetalLayerSurface.applyWideColorLayer(layer, srgbBlend: true))
    }
    #endif

    #if canImport(Metal) && !targetEnvironment(simulator)
    @MainActor
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil))
    func floatReadbackKeepsNegativeAndExtendedChannelsAndBlendsInTheSelectedSpace() throws {
        let renderer = try MetalRenderer()
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float,
                                                            width: 32, height: 16, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.renderTarget, .shaderRead]
        let target = try #require(renderer.device.makeTexture(descriptor: desc))
        let readback = try #require(renderer.device.makeBuffer(length: 256 * 16, options: .storageModeShared))
        for srgb in [false, true] {
            let runtime = Runtime(state: (), viewport: Vec2(32, 16), pixelScale: 1) { _, _ in
                row().sizeFull().bg(.black)
                    .child(el().size(16, 16).bg(.p3(1, 0, 0)))
                    .child(el().size(16, 16).bg(Color.white.alpha(0.5)))
            }
            runtime.srgbBlend = srgb
            let command = try #require(renderer.commandQueue.makeCommandBuffer())
            let frame = renderer.frame(runtime, at: 0)
            try renderer.encodeUI(frame: frame, into: target, commandBuffer: command).get()
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                      sourceSize: MTLSize(width: 32, height: 16, depth: 1), to: readback,
                      destinationOffset: 0, destinationBytesPerRow: 256, destinationBytesPerImage: 256 * 16)
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            #expect(command.status == .completed)
            let words = readback.contents().assumingMemoryBound(to: UInt16.self)
            let red = Color.p3(1, 0, 0).simd4(srgb: srgb)
            for c in 0..<3 {
                #expect(abs(f16BitsToF32(words[8 * 128 + 8 * 4 + c]) - red[c]) < 0.005)
                #expect(abs(f16BitsToF32(words[8 * 128 + 24 * 4 + c]) - 0.5) < 0.005)
            }
        }
    }
    #endif
}
