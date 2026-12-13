// crates/rune/src/platform/macos/background.rs

/// The runtime reports a clear in the current target's blend space. A newly
/// exposed strip of an opaque NSWindow uses encoded, straight RGB instead.
struct MacWindowBackground: Equatable, Sendable {
    enum Space: Sendable { case srgb, deviceRGB }

    let rgba: SIMD4<Float>
    let space: Space

    struct Input: Sendable {
        var optionsTransparent = false
        var runtimeTransparent = false
        var isPanel = false
        var hasNativeMaterials = false
        var hasRoot = true
        var clear: SIMD4<Float>
        var srgbBlend = true
        var colorSpace = MacColorSpace.srgb
        var wideColor = false
    }

    private static func channel(_ value: Float, encode: Bool, clamp: Bool) -> Float {
        guard value.isFinite else { return 0 }
        let encoded = encode ? Color.extendedSrgbEncode(value) : value
        guard encoded.isFinite, encoded != 0 else { return 0 }
        return clamp ? max(0, min(1, encoded)) : encoded
    }

    static func clearColorToSrgb(_ clear: SIMD4<Float>, srgbBlend: Bool, wideColor: Bool) -> SIMD4<Float> {
        [channel(clear.x, encode: !srgbBlend, clamp: !wideColor),
         channel(clear.y, encode: !srgbBlend, clamp: !wideColor),
         channel(clear.z, encode: !srgbBlend, clamp: !wideColor), 1]
    }

    static func linearColorToSrgb(_ color: Color, wideColor: Bool) -> SIMD4<Float> {
        [channel(color.r, encode: true, clamp: !wideColor),
         channel(color.g, encode: true, clamp: !wideColor),
         channel(color.b, encode: true, clamp: !wideColor),
         channel(color.a, encode: false, clamp: true)]
    }

    struct Sync {
        private var last: MacWindowBackground?

        mutating func reset() { last = nil }

        mutating func nextOpaque(_ input: Input) -> MacWindowBackground? {
            guard !input.optionsTransparent, !input.runtimeTransparent, !input.isPanel, !input.hasNativeMaterials,
                  input.clear.w.isFinite, input.clear.w >= 1 else {
                reset()
                return nil
            }
            guard input.hasRoot else { return nil }
            let next = MacWindowBackground(
                rgba: clearColorToSrgb(input.clear, srgbBlend: input.srgbBlend, wideColor: input.wideColor),
                space: input.colorSpace == .unmanaged && !input.wideColor ? .deviceRGB : .srgb
            )
            guard next != last else { return nil }
            last = next
            return next
        }
    }
}

/// Native dots have straight linear inputs independent of the framebuffer blend mode.
struct DotCycleColorConfig: Equatable, Sendable {
    var colorSpace: MacColorSpace = .srgb
    var wideColor = false

    func convert(_ color: Color) -> MacWindowBackground {
        MacWindowBackground(rgba: MacWindowBackground.linearColorToSrgb(color, wideColor: wideColor),
                            space: colorSpace == .unmanaged && !wideColor ? .deviceRGB : .srgb)
    }
}

protocol MacWindowBackgroundSource: AnyObject {
    func windowBackgroundInput() -> MacWindowBackground.Input
}

extension Runtime: MacWindowBackgroundSource {
    func windowBackgroundInput() -> MacWindowBackground.Input {
        .init(runtimeTransparent: windowEffects.transparent, hasNativeMaterials: nativeMaterials,
              hasRoot: !flatNodes.isEmpty, clear: clearColor.simd4(srgb: srgbBlend), srgbBlend: srgbBlend)
    }
}

#if os(macOS) && canImport(AppKit)
import AppKit

extension MacWindowBackground {
    @MainActor var appKitColor: NSColor {
        let r = CGFloat(rgba.x), g = CGFloat(rgba.y), b = CGFloat(rgba.z), a = CGFloat(rgba.w)
        if space == .deviceRGB { return NSColor(deviceRed: r, green: g, blue: b, alpha: a) }
        if min(r, g, b) < 0 || max(r, g, b) > 1 {
            var channels = [r, g, b, a]
            return NSColor(colorSpace: .extendedSRGB, components: &channels, count: 4)
        }
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    @MainActor func apply(to window: NSWindow) -> Bool {
        guard window.isOpaque else { return false }
        window.backgroundColor = appKitColor
        return true
    }
}

extension MacWindowBackground.Sync {
    @MainActor mutating func update(_ window: NSWindow?, runtime: AnyObject, transparent: Bool,
                                    colorSpace: MacColorSpace, wideColor: Bool, nativeMaterials: Bool = false) {
        guard let window, let source = runtime as? any MacWindowBackgroundSource else { reset(); return }
        var input = source.windowBackgroundInput()
        input.optionsTransparent = transparent
        input.isPanel = window is NSPanel
        input.hasNativeMaterials = input.hasNativeMaterials || nativeMaterials
        input.colorSpace = colorSpace
        input.wideColor = wideColor
        if let next = nextOpaque(input), !next.apply(to: window) { reset() }
    }
}
#endif
