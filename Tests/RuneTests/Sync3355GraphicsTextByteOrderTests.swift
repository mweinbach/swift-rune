import Foundation
import Testing
@testable import Rune

/// Upstream 17b7cc5ac (rune-text side): byte-order LTR drawing (`layout/rich_tests.rs`
/// `byte_order_ltr_*`, `hash::byte_ordered`, `TextDir::ByteOrder`).
@Suite("Sync3355GraphicsText: byte-order LTR drawing")
struct Sync3355GraphicsTextByteOrderTests {

    @Test("byteOrder forces LTR, round-trips to automatic, and separates cache keys")
    func styleAndKeys() {
        let base = TextStyle(size: 14)
        let byteOrder = base.byteOrder(true)
        #expect(byteOrder.isByteOrder)
        #expect(byteOrder.direction == .ltr)
        #expect(byteOrder != base, "byte order is part of the shape key")
        #expect(byteOrder.byteOrder(false) == base, "ByteOrder turned off returns to Auto")
        #expect(TextStyle(size: 14, direction: .rtl).byteOrder(false).direction == .rtl, "off keeps a non-byte-order direction")

        var forcedRTL = byteOrder
        forcedRTL.direction = .rtl
        #expect(forcedRTL.byteOrderNormalized.direction == .ltr, "ByteOrder absorbs later direction events")
        #expect(TextStyle(size: 14, direction: .rtl).byteOrderNormalized.direction == .rtl)

        #expect(TextByteOrder.byteOrdered(42, false) == 42)
        #expect(TextByteOrder.byteOrdered(42, true) == 42 ^ 0x510E_527F_ADE6_82D1)
        #expect(TextByteOrder.neutralizingBidiControls("abc\u{202E}def\u{2067}x\u{2069}").utf16.count == 10)
        #expect(!TextByteOrder.neutralizingBidiControls("abc\u{202E}def").utf16.contains(where: TextByteOrder.isExplicitBidiControl))
        #expect(TextByteOrder.neutralizingBidiControls("plain") == "plain")

        let el = El<Int>().textByteOrder(true)
        #expect(el.textStyle.isByteOrder)
        #expect(!el.textByteOrder(false).textStyle.isByteOrder)
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    private func visualByteOrder(_ shaped: ShapedText) -> [Int] {
        shaped.glyphs.sorted { $0.rect.x < $1.rect.x }.map(\.utf8Offset)
    }

    /// `byte_order_ltr_ignores_bidi_override_and_reorders_nothing`.
    @Test("Byte order ignores U+202E and reorders nothing")
    func ignoresBidiOverride() {
        let ts = TextSystem()
        let style = TextStyle(size: 14, direction: .ltr)
        let spoof = "abc\u{202E}def"
        let normal = ts.shape(text: spoof, style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        let byteOrder = ts.shape(text: spoof, style: style.byteOrder(), maxWidth: nil, pixelScale: 1, emitGlyphs: true)
        #expect(!byteOrder.primaryIsRTL)

        let d = 6, f = 8 // UTF-8: "abc" + 3-byte U+202E
        let norm = visualByteOrder(normal)
        if let nd = norm.firstIndex(of: d), let nf = norm.firstIndex(of: f) {
            #expect(nf < nd, "sanity: normal bidi reverses under U+202E: \(norm)")
        }
        let ordered = visualByteOrder(byteOrder).filter { $0 != 3 }
        #expect(zip(ordered, ordered.dropFirst()).allSatisfy { $0 < $1 }, "byte-order clusters ascend: \(ordered)")

        var prevX: Float = -1
        let boundaries = [0, 1, 2, 3, 6, 7, 8, 9]
        for i in boundaries {
            let x = ts.caretRect(in: byteOrder, utf8Offset: i, pixelScale: 1).x
            #expect(x >= prevX - 1e-3, "caret x regressed at byte \(i): \(x) < \(prevX)")
            prevX = x
        }
        for b in [0, 1, 2, 6, 7, 8] {
            let x0 = ts.caretRect(in: byteOrder, utf8Offset: b, pixelScale: 1).x
            let x1 = ts.caretRect(in: byteOrder, utf8Offset: b + 1, pixelScale: 1).x
            #expect(x1 > x0, "byte \(b) must have a positive LTR advance: \(x0)..\(x1)")
            let hit = ts.hitTestUTF8Offset(in: byteOrder, localX: x0 + (x1 - x0) * 0.25, localY: 4, pixelScale: 1)
            #expect(hit == b, "clicking the left quarter of byte \(b) hits it")
        }
    }

    /// `byte_order_ltr_keeps_mixed_latin_hebrew_and_arabic_in_logical_order`.
    @Test("Byte order keeps mixed Latin, Hebrew and Arabic in logical order")
    func mixedScriptsStayLogical() {
        let ts = TextSystem()
        for sample in ["abc שלום def", "abc مرحبا 123", "שלום"] {
            let normal = ts.shape(text: sample, style: TextStyle(size: 14), maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            let byteOrder = ts.shape(text: sample, style: TextStyle(size: 14, direction: .rtl).byteOrder(),
                                     maxWidth: nil, pixelScale: 1, emitGlyphs: true)
            #expect(!byteOrder.primaryIsRTL, "byte order forces LTR even over direction(.rtl) for \(sample)")
            _ = normal
            var prevX: Float = -1
            var offsets: [Int] = []
            var at = 0
            for scalar in sample.unicodeScalars {
                offsets.append(at)
                at += String(scalar).utf8.count
            }
            offsets.append(at)
            for i in offsets {
                let x = ts.caretRect(in: byteOrder, utf8Offset: i, pixelScale: 1).x
                #expect(x >= prevX - 1e-3, "\(sample): caret x regressed at byte \(i)")
                prevX = x
            }
        }
    }

    /// `byte_order_ltr_multi_paragraph_layout_preserves_logical_order`.
    @Test("Byte order keeps every paragraph of a multi-paragraph layout in logical order")
    func multiParagraph() {
        let ts = TextSystem()
        let content = "line1 \u{202E}abc\nשלום world\nمرحبا 42"
        let shaped = ts.shape(text: content, style: TextStyle(size: 14).wrapped().byteOrder(),
                              maxWidth: 400, pixelScale: 1, emitGlyphs: true)
        #expect(!shaped.primaryIsRTL)
        let start = content.utf8.count - "שלום world\nمرحبا 42".utf8.count
        let end = content.utf8.count - "\nمرحبا 42".utf8.count
        var prevX: Float = -1
        var byte = start
        for scalar in "שלום world".unicodeScalars {
            let x = ts.caretRect(in: shaped, utf8Offset: byte, pixelScale: 1).x
            #expect(x >= prevX - 1e-3, "line 2 caret x must not regress at byte \(byte)")
            prevX = x
            byte += String(scalar).utf8.count
        }
        #expect(byte == end)
    }
    #endif
}
