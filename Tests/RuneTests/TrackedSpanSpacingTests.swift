import Foundation
import Testing
@testable import Rune

@Suite("Point-size tracking across fallback runs and code padding")
struct TrackedSpanSpacingTests {
    // Keep the real font's outlines and coverage. Give the registration a
    // known tracking curve with opposite signs at 14 and 28 points.
    private static func fixture(stat: Bool = true) throws -> Data {
        let bytes = try [UInt8](Data(contentsOf: #require(DefaultFonts.fontURL(named: "Inter-Regular"))))
        var source = WOFF2.Cursor(bytes[...])
        let flavor = try source.u32()
        let count = try source.u16()
        _ = try source.read(6)
        var raw = [WOFF2.Bytes]()
        var entries = [WOFF2.Entry]()
        func append(_ tag: UInt32, _ table: WOFF2.Bytes) {
            entries.append(.init(tag: tag, origLen: table.count, transformLen: table.count, transformed: false))
            raw.append(table)
        }
        for _ in 0..<count {
            let tag = try source.u32()
            _ = try source.u32()
            let start = Int(try source.u32())
            let length = Int(try source.u32())
            if tag != 0x53544154, tag != 0x7472616B {
                append(tag, bytes[start..<(start + length)])
            }
        }
        if stat {
            append(0x53544154, [0, 1, 0, 1, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2])
        }
        append(0x7472616B, [
            0, 1, 0, 0, 0, 0, 0, 12, 0, 0, 0, 0,
            0, 1, 0, 5, 0, 0, 0, 28, 0, 0, 0, 0, 0, 0, 0, 48,
            0, 12, 0, 0, 0, 13, 0, 0, 0, 14, 0, 0, 0, 24, 0, 0, 0, 28, 0, 0,
            0, 0, 255, 244, 255, 234, 0, 6, 0, 28,
        ])
        let face = WOFF2.Face(flavor: flavor, indices: Array(entries.indices))
        return try Data(WOFF2.assemble([face], version: nil, entries: entries, raw: raw,
                                      limit: MAX_WOFF2_DECOMPRESSED_BYTES))
    }

    @Test func invisibleCodePadAndDecorationLimits() {
        let style = TextStyle(size: 14).lh(15)
        for pad in ["\u{202f}\u{202f}\u{2066}", "\u{2069}\u{202f}\u{202f}", "\u{200B} \u{061C}"] {
            #expect(InlineCodeBox.isPadding(TextSpan(pad, size: 13.5), in: style))
            #expect(!InlineCodeBox.isPadding(TextSpan(pad, monospace: true, size: 13.5), in: style))
        }
        #expect(!InlineCodeBox.isPadding(TextSpan("a ", size: 13.5), in: style))
        #expect(!InlineCodeBox.isPadding(TextSpan(" ", size: 14), in: style))
        let line = TextDecoration.overline(-1..<Int.max).dashed().color(.white)
            .offset(-1.5).thickness(0.5)
        #expect(line.start == 0 && line.end == Int(clamping: UInt32.max))
        #expect(line.decorationLine() == .overline && line.decorationStyle() == .dashed)
        #expect(line.decorationColor() == .white)
        #expect(line.decorationThickness() == 0.5 && line.decorationOffset() == -1.5)
        #expect(line.withRange(-100..<0).range.isEmpty)
    }

    @Test func optInAndCheckedSlices() throws {
        let older = try Self.fixture(stat: false)
        #expect(Trak.ofSFNT(older)?.units(at: 14) == -22)
        #expect(InstalledFontFace(older, index: 0)?.tracking == nil)
        let table = try Self.fixture()
        let shifted = (Data([0, 0, 0]) + table).dropFirst(3)
        let curve = try #require(InstalledFontFace(shifted, index: 0)?.tracking)
        #expect(curve.units(at: 28) == 28)
        #expect(Trak.ofSFNT(table, index: .max) == nil)
        #expect(Trak.ofSFNT(Data([116,116,99,102,0,1,0,0,255,255,255,255,255,255,255,255])) == nil)
    }

    #if os(Linux) || os(Windows) || canImport(CoreText)
    @Test func opticalTrackingIsIndependentOfDisplayScale() throws {
        let system = TextSystem(config: FontConfig().fonts([try Self.fixture()]).systemFonts(false))
        let font = FontFamily.custom("Inter")
        let curve = try #require(system.primaryTrak(family: font, weight: 400, italic: false))
        let base = TextStyle(size: 14, family: font)
        let text = "iiiiiiiiii"
        for scale in [Float(1), 2] {
            func width(_ style: TextStyle, spans: [TextSpan]? = nil) -> Float {
                system.shape(text: text, spans: spans, style: style, maxWidth: nil,
                             pixelScale: scale, emitGlyphs: false).size.x
            }
            let off = base.features("'trak' 0")
            let normal = width(off)
            let delta = 14 * 10 / curve.unitsPerEm
            #expect(abs(width(base) - normal + 22 * delta) < 0.06)
            #expect(abs(width(base.opticalSize(28)) - normal - 28 * delta) < 0.06)
            let larger = [TextSpan(text, size: 28)]
            let difference = width(base, spans: larger) - width(off, spans: larger)
            #expect(abs(difference - 28 * delta * 2) < 0.06)
            let override = SpanStyle(2, 8).letterSpacing(0.5)
            #expect(abs(width(base.spanStyle(override)) - width(base) - 3) < 0.06)
        }
    }

    @Test func familyTrackingRespectsTheResolvedFaceAndExplicitOverrides() throws {
        let system = TextSystem(config: FontConfig().fonts([try Self.fixture()]).systemFonts(false))
        let base = TextStyle(size: 14, family: .custom("Inter"))
        for scale in [Float(1), 2] {
            func width(_ style: TextStyle) -> Float {
                system.shape(text: "Hello World", style: style, maxWidth: nil,
                             pixelScale: scale, emitGlyphs: false).size.x
            }
            let on = width(base)
            let off = width(base.features("'trak' 0"))
            #expect(abs(on - off) > 1)
            #expect(system.setFamilyFeatures("Other", "'trak' 0"))
            #expect(abs(width(base) - on) < 0.05)
            #expect(system.setFamilyFeatures("Inter", "'trak' 0"))
            #expect(abs(width(base) - off) < 0.05)
            let reenabled = base.features("'trak' 1")
            #expect(abs(width(reenabled) - on) < 0.05)
            let span = SpanStyle(0, 11).feature("trak", 0)
            #expect(abs(width(reenabled.spanStyle(span)) - off) < 0.05)
            #expect(system.clearAllFamilyFeatures())
            #expect(abs(width(base) - on) < 0.05)
        }
    }

    @Test func zeroSizeClosingPadDoesNotWrapUnderNegativeTracking() throws {
        let system = TextSystem(config: FontConfig().fonts([try Self.fixture()]).systemFonts(false))
        let parts = [TextSpan("Run \u{2066}"),
                     TextSpan("\u{202F}\u{202F}\u{2066}", size: 0),
                     TextSpan("cargo test", monospace: true, size: 12.6),
                     TextSpan("\u{2069}\u{202F}\u{202F}", size: 0),
                     TextSpan("\u{2069}")]
        let text = parts.map(\.text).joined()
        let overrides = [SpanStyle(7, 13).letterSpacing(0), SpanStyle(29, 35).letterSpacing(0)]
        for scale in [Float(1), 2] {
            for features in ["", "'trak' 0"] {
                for ranges in [[], overrides] {
                    let style = TextStyle(size: 14, family: .custom("Inter")).tracking(-0.25)
                        .features(features).spanStyles(ranges)
                    let layout = system.shape(text: text, spans: parts, style: style,
                                              maxWidth: nil, pixelScale: scale)
                    let first = system.primaryCaretRect(in: layout, at: 26, pixelScale: scale)
                    let last = system.primaryCaretRect(in: layout, at: text.utf8.count, pixelScale: scale)
                    #expect(abs(last.x - first.x) < 0.01)
                    let wrapped = system.shape(text: text, spans: parts, style: style,
                                               maxWidth: layout.size.x + 1 / 256, pixelScale: scale)
                    #expect(wrapped.lineCount == 1)
                    #expect(layout.glyphs.allSatisfy { $0.utf8Offset < 26 })
                }
            }
        }
    }
    #endif
}
