// crates/rune-text/src/raster/subpixel_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Desktop LCD stripe order")
struct SubpixelOrderTests {
    private typealias Order = SubpixelOrder

    @Test func predicatesAndChannelPermutation() {
        #expect(Order.default == .rgb)
        #expect(Order.allCases.filter(\.allowsLCD) == [.rgb, .bgr])
        #expect(Order.allCases.filter(\.isBGR) == [.bgr])
        for length in 0...77 {
            let original = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 37) }
            var channels = original
            Order.swapLCDBGR(&channels)
            for offset in stride(from: 0, to: length - 2, by: 3) {
                #expect(channels[offset] == original[offset + 2])
                #expect(channels[offset + 1] == original[offset + 1])
                #expect(channels[offset + 2] == original[offset])
            }
            #expect(channels.suffix(length % 3) == original.suffix(length % 3))
            Order.swapLCDBGR(&channels)
            #expect(channels == original)
        }
    }

    @Test func platformMappings() {
        #expect([0, 1, 2, 3, -1].map(Order.fromDWritePixelGeometry) == [.flat, .rgb, .bgr, .flat, .flat])
        #expect([0, 1, 2].map(Order.fromWindowsOrientation) == [.bgr, .rgb, nil])
        #expect(Order.fromWindowsSmoothing(enabled: false, smoothingType: 2, orientation: 1) == .flat)
        #expect(Order.fromWindowsSmoothing(enabled: true, smoothingType: 1, orientation: 0) == .flat)
        #expect(Order.fromWindowsSmoothing(enabled: true, smoothingType: 2, orientation: 0) == .bgr)
        #expect(Order.fromWindowsSmoothing(enabled: true, smoothingType: 2, orientation: 1) == .rgb)
        #expect(Order.fromWindowsSmoothing(enabled: true, smoothingType: 2, orientation: .max) == .rgb)
        #expect([0, 1, 2, 3, 4, 5, 6].map(Order.fromFontconfigRGBA) == [nil, .rgb, .bgr, .flat, .flat, .flat, nil])
        #expect([" rgb\t", "BgR", "vrgb", "VBGR", "None", "unknown"].map(Order.parseRGBAName)
                == [.rgb, .bgr, .flat, .flat, .flat, nil])
        #expect(Order.parseXftRGBA("Xft.rgba: rgb\n Xft.rgba:\t BGR \nXft.rgba: bogus") == .bgr)
        #expect(Order.parseXftRGBA("Xft.dpi: 144\nXft.rgba: none") == .flat)
        #expect(Order.parseXftRGBA("!Xft.rgba: bgr\nxft.rgba: rgb") == nil)
    }

    /// Integer, color and unrelated string settings with odd-length names
    /// exercise alignment before the selected value.
    private func xsettings(little: Bool, value: String) -> [UInt8] {
        var result: [UInt8] = [little ? 0x6c : 0x42, 0, 0, 0]
        func number(_ n: Int, size: Int = 4) {
            for i in 0..<size {
                result.append(UInt8(truncatingIfNeeded: n >> (8 * (little ? i : size - 1 - i))))
            }
        }
        func padded(_ value: String) {
            result += value.utf8
            while result.count % 4 != 0 { result.append(0) }
        }
        func header(_ kind: UInt8, _ name: String) {
            result += [kind, 0]
            number(name.utf8.count, size: 2)
            padded(name)
            number(91)
        }
        number(99)
        number(4)
        header(0, "Xft/DPI")
        number(96 * 1024)
        header(2, "Color")
        number(1)
        number(2)
        header(1, "Unrelated")
        number(3)
        padded("rgb")
        header(1, "Xft/RGBA")
        number(value.utf8.count)
        padded(value)
        return result
    }

    @Test(arguments: [true, false])
    func xsettingsByteOrderAndBounds(little: Bool) {
        let bytes = xsettings(little: little, value: "bgr ")
        #expect(Order.parseXSettingsRGBA(bytes) == .bgr)
        #expect(Order.parseXSettingsRGBA(xsettings(little: little, value: "vRgb")) == .flat)
        #expect(Order.parseXSettingsRGBA(xsettings(little: little, value: "unknown")) == nil)
        for end in bytes.indices {
            #expect(Order.parseXSettingsRGBA(Array(bytes.prefix(end))) == nil)
        }
        for range in [0..<1, 12..<13, 14..<16, (bytes.count - 8)..<(bytes.count - 4), bytes.count - 1..<bytes.count] {
            var corrupted = bytes
            for i in range { corrupted[i] = 0xff }
            #expect(Order.parseXSettingsRGBA(corrupted) == nil)
        }
        var oversized = bytes
        oversized[8..<12] = [255, 255, 255, 255]
        #expect(Order.parseXSettingsRGBA(oversized) == .bgr)
    }

    @Test func deterministicRuntimesAndSuppliedText() {
        let standalone = Runtime<Int>(state: 0, pixelScale: 1) { _, _ in el() }
        #expect(!standalone.textSystem.respectUserFontSmoothing)
        standalone.setFontSmoothing(.windfoilRgb)
        #expect(!standalone.textSystem.needsSubpixelDetection())
        #expect(!standalone.setDetectedSubpixelOrder(.bgr))
        #expect(standalone.subpixelOrder() == .rgb)
        standalone.setRespectUserFontSmoothing(true)
        #expect(standalone.subpixelOrder() == .bgr)
        standalone.setRespectUserFontSmoothing(false)
        #expect(standalone.subpixelOrder() == .rgb)
        standalone.setSubpixelOrder(.flat)
        #expect(standalone.textSystem.smoothing == .windfoilChromium)
        #expect(standalone.fontSmoothing == .windfoilRgb)
        #expect(standalone.textSystem.fontSmoothing() == .windfoilRgb)
        standalone.setRespectUserFontSmoothing(true)
        #expect(!standalone.setDetectedSubpixelOrder(.rgb))
        #expect(standalone.subpixelOrder() == .flat)
        standalone.setSubpixelOrder(.rgb)
        #expect(standalone.textSystem.smoothing == .windfoilRgb)

        let supplied = TextSystem()
        let live = Runtime<Int>(state: 0, pixelScale: 1, textSystem: supplied) { _, _ in el() }
        #expect(live.textSystem.respectUserFontSmoothing)
        #expect(!supplied.needsSubpixelDetection())
        live.fontSmoothing = .clearType
        #expect(supplied.needsSubpixelDetection())
        live.setDetectedSubpixelOrder(.flat)
        #expect(!supplied.needsSubpixelDetection())
        #expect(supplied.smoothing == .directWrite)
        #expect(supplied.fontSmoothing() == .clearType)
        live.setSubpixelOrder(.bgr)
        #expect(supplied.smoothing == .clearType)
        #expect(!supplied.setSubpixelOrder(.bgr))
    }

    @Test func explicitSwiftPolicyKeepsShaderGeometryAndSafetyGates() {
        let rt = Runtime<Int>(state: 0, pixelScale: 1) { _, _ in el() }
        rt.fontSmoothing = .windfoilRgb
        rt.setSubpixelOrder(.bgr)
        func layout() -> DisplaySubpixelLayout {
            rt.textSystem.displayContext.effectiveSubpixel(for: .windfoilRgb, dualSourceSupported: true)
        }
        #expect(layout() == .bgr)
        #expect(rt.textSystem.displayContext.maskLayoutCode(.bgr) == 1)
        #expect(rt.textSystem.displayContext.directOutlineLayout(.bgr) == .none)
        rt.setTextDisplayPolicy(TextDisplayPolicy(subpixelLayout: .bgr, panel: .lcd, lcdFilter: .fir5))
        #expect(layout() == .bgr)
        #expect(rt.textSystem.displayContext.maskLayoutCode(.bgr) == 2)
        #expect(rt.textSystem.displayContext.directOutlineLayout(.bgr) == .bgr)
        rt.setTextDisplayPolicy(TextDisplayPolicy(subpixelLayout: .vbgr, panel: .lcd))
        #expect(layout() == .vbgr)
        rt.setTextDisplayPolicy(.default)
        rt.clearColor = .transparent
        rt.syncTextDisplayContext()
        #expect(layout() == .none)
        rt.clearColor = .white
        rt.syncTextDisplayContext(dualSourceSupported: false)
        #expect(layout() == .none)
    }

    @Test(arguments: [1, 2])
    func windfoilAtlasIsChannelOrderedAndReused(parts: Int) throws {
        let atlas = GlyphAtlas(width: 256, height: 128, colorGlyphBudget: 0)
        let text = TextSystem(glyphAtlas: atlas)
        text.setRespectUserFontSmoothing(false)
        text.smoothing = .windfoilRgb
        let group = try #require(atlas.withOutlineStore { store -> TextOutlineGroup? in
            let built = store.glyph(.init(font: 1, glyph: 7)) {
                OutlineBuilder.build(commands: [
                    .moveTo(SIMD2(0, 0)), .lineTo(SIMD2(4, 0)),
                    .lineTo(SIMD2(4, 5)), .lineTo(SIMD2(0, 5)), .close,
                ], upem: 5)
            }
            guard case let .outline(glyph) = built else { return nil }
            let items = (0..<parts).map { i in
                let x = Float(i * 8)
                let outline = GlyphOutline(pen: SIMD2(x + 1.25, 6), scale: 1, zoom: 1, record: glyph.record)
                return TextOutlineGlyph(rect: SIMD4(x, 0, 8, 8), outline: outline)
            }
            return TextOutlineGroup(size: SIMD2(Float(parts * 8), 8), glyphs: items,
                                    smoothing: .windfoilRgb, generation: store.generation)
        })
        func bytes(_ entry: GlyphAtlas.Entry) -> [UInt8] {
            let alpha = atlas.readPageAlpha(Int(entry.page))
            var result: [UInt8] = []
            for y in 0..<entry.pixelSize.y {
                let offset = (entry.pixelOrigin.y + y) * atlas.pagePixelSize.x + entry.pixelOrigin.x
                result += alpha[offset..<(offset + entry.pixelSize.x)]
            }
            return result
        }
        let rgb = try #require(atlas.lcdMask(for: group, layout: .rgb))
        var expected = bytes(rgb)
        let original = expected
        Order.swapLCDBGR(&expected)
        #expect(original != expected)
        #expect(text.setSubpixelOrder(.bgr))
        atlas.defersOutlineMasks = true
        let bgr = try #require(atlas.lcdMask(for: group, layout: .bgr))
        #expect(rgb.uv != bgr.uv)
        #expect(bytes(bgr) == expected)
        #expect(text.setSubpixelOrder(.rgb))
        let again = try #require(atlas.lcdMask(for: group, layout: .rgb))
        #expect(again.uv == rgb.uv)
        #expect(bytes(again) == original)
    }
}
