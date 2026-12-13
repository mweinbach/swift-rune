import Testing
@testable import Rune
#if os(macOS) && canImport(AppKit)
import AppKit
#endif

@Suite("Opaque window background synchronization")
struct MacWindowBackgroundTests {
    typealias Background = MacWindowBackground

    @Test func dotColorsUseTheSameLinearTransferAndSeparateAlpha() {
        let color = Color(r: 0.18, g: 0.25, b: 0.75, a: 0.41)
        let converted = DotCycleColorConfig().convert(color)
        #expect(converted.space == .srgb)
        #expect(abs(converted.rgba.x - 0.461356) < 0.00001)
        #expect(converted.rgba == color.simd4(srgb: true))
        let unmanaged = DotCycleColorConfig(colorSpace: .unmanaged).convert(color)
        #expect(unmanaged.space == .deviceRGB && unmanaged.rgba == converted.rgba)

        let extended = Color(r: -0.25, g: 0.05, b: 2, a: 1.2)
        let wide = DotCycleColorConfig(colorSpace: .unmanaged, wideColor: true).convert(extended)
        #expect(wide.space == .srgb && wide.rgba.x < 0 && wide.rgba.z > 1 && wide.rgba.w == 1)
        let narrow = DotCycleColorConfig().convert(extended)
        #expect(narrow.rgba.x == 0 && narrow.rgba.z == 1 && narrow.rgba.w == 1)
        let invalid = Color(r: -.infinity, g: .infinity, b: -0.0, a: .nan)
        let sanitized = Background.linearColorToSrgb(invalid, wideColor: true)
        #expect(sanitized == .zero && sanitized.z.bitPattern == 0)
    }

    @Test func bothRuntimeBlendModesReachTheSameOpaqueSRGB() throws {
        let color = Color(r: 0.02, g: 0.19, b: 0.7, a: 1)
        let runtime = Runtime(state: (), viewport: Vec2(50, 50)) { _, _ in el().sizeFull().bg(color) }
        var state = Background.Sync()
        #expect(state.nextOpaque(runtime.windowBackgroundInput()) == nil)
        for blend in [true, false] {
            runtime.srgbBlend = blend
            _ = runtime.frame(at: blend ? 0 : 1)
            let input = runtime.windowBackgroundInput()
            #expect(input.hasRoot && input.srgbBlend == blend)
            state.reset()
            let next = state.nextOpaque(input)
            let payload = try #require(next)
            let expected = color.simd4(srgb: true)
            for index in 0..<4 { #expect(abs(payload.rgba[index] - expected[index]) < 0.00001) }
            #expect(payload.space == .srgb)
            #expect(state.nextOpaque(input) == nil)
        }
    }

    @Test func sanitizeRGBAndClampOnlyNarrowSurfaces() {
        for blend in [true, false] {
            let clean = Background.clearColorToSrgb([.nan, .infinity, -.infinity, 0],
                                                    srgbBlend: blend, wideColor: true)
            #expect(clean == [0, 0, 0, 1])
            let channels: SIMD4<Float> = [-0.25, -0.0, 2, 0]
            let sdr = Background.clearColorToSrgb(channels, srgbBlend: blend, wideColor: false)
            #expect(sdr == [0, 0, 1, 1])
            let extended = Background.clearColorToSrgb(channels, srgbBlend: blend, wideColor: true)
            #expect(extended.x < 0 && extended.y.bitPattern == 0 && extended.z > 1 && extended.w == 1)
        }
    }

    @Test func steadyColorReappliesAfterAThemeOrColorSpaceSwitch() {
        var state = Background.Sync()
        var input = Background.Input(clear: [0.2, 0.1, 0.6, 1])
        #expect(state.nextOpaque(input)?.space == .srgb)
        #expect(state.nextOpaque(input) == nil)
        input.hasRoot = false
        #expect(state.nextOpaque(input) == nil)
        input.hasRoot = true
        #expect(state.nextOpaque(input) == nil)
        input.clear.x = 0.88
        #expect(state.nextOpaque(input)?.rgba == input.clear)
        input.colorSpace = .unmanaged
        #expect(state.nextOpaque(input)?.space == .deviceRGB)
        #expect(state.nextOpaque(input) == nil)
        input.wideColor = true
        #expect(state.nextOpaque(input)?.space == .srgb)
        #expect(state.nextOpaque(input) == nil)
    }

    @Test func suppressedWindowsForgetTheLastSuccessfulUpdate() {
        let opaque = Background.Input(clear: [0.1, 0.5, 0.6, 1])
        var state = Background.Sync()
        #expect(state.nextOpaque(opaque) != nil)
        for field: WritableKeyPath<Background.Input, Bool> in [\.optionsTransparent, \.runtimeTransparent,
                                                                \.isPanel, \.hasNativeMaterials] {
            var disabled = opaque
            disabled[keyPath: field] = true
            #expect(state.nextOpaque(disabled) == nil)
            #expect(state.nextOpaque(opaque) != nil)
        }
        for alpha: Float in [0, 0.9, .nan, .infinity, -.infinity] {
            var translucent = opaque
            translucent.clear.w = alpha
            #expect(state.nextOpaque(translucent) == nil)
            #expect(state.nextOpaque(opaque) != nil)
        }
    }

    #if os(macOS) && canImport(AppKit)
    @MainActor @Test func setterRespectsOpacityAndTheRequestedNativeColorSpace() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 60),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        for managed in [true, false] {
            let bg = Background(rgba: [0.2, 0.4, 0.6, 1], space: managed ? .srgb : .deviceRGB)
            window.isOpaque = true
            #expect(bg.apply(to: window))
            let color = try #require(window.backgroundColor)
            #expect(color.colorSpace == (managed ? NSColorSpace.sRGB : NSColorSpace.deviceRGB))
            #expect(abs(color.redComponent - 0.2) < 0.001)
            window.isOpaque = false
            window.backgroundColor = .clear
            #expect(!bg.apply(to: window))
            #expect(window.backgroundColor.alphaComponent == 0)
        }
    }
    #endif
}
