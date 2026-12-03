import Foundation
#if canImport(CoreText)
import CoreText
#endif

// Byte-order LTR drawing (upstream 17b7cc5ac, rune-text side: `direction.rs` `TextDir::ByteOrder`,
// `layout/hash.rs::byte_ordered`, `layout/rich.rs` `RichLayoutOptions::byte_order`,
// `paragraphs/{layout,lazy}.rs`). Text laid out in byte order runs strictly left to right in
// logical order: UAX #9 reordering is bypassed, RTL script runs and explicit bidi controls
// (such as U+202E RIGHT-TO-LEFT OVERRIDE) never reverse visual order.

extension TextStyle {
    /// Lays out text strictly left-to-right in logical byte order when `enabled`, bypassing UAX #9
    /// bidirectional reordering (`RichLayoutOptions::byte_order`, `El::text_byte_order`). Turning
    /// it off returns a byte-order style to automatic direction (`TextDir::ByteOrder` → `Auto`).
    /// Intended for code, hex, protocol and security-sensitive viewers and editors.
    public func byteOrder(_ enabled: Bool = true) -> TextStyle {
        var copy = self
        if enabled {
            copy.isByteOrder = true
            copy.direction = .ltr
        } else if copy.isByteOrder {
            copy.isByteOrder = false
            copy.direction = nil
        }
        return copy
    }

    /// The style shaping actually uses: byte order always reads left to right, whatever direction
    /// an ancestor or Ctrl+Shift forced afterwards (`step_text_dir`: `ByteOrder` absorbs events).
    internal var byteOrderNormalized: TextStyle {
        guard isByteOrder, direction != .ltr else { return self }
        var copy = self
        copy.direction = .ltr
        return copy
    }
}

extension El {
    /// Draws this text strictly left-to-right in logical byte order when `enabled`, bypassing
    /// UAX #9 bidirectional reordering so RTL scripts and explicit bidi controls (such as U+202E)
    /// never reverse visual order (`El::text_byte_order`, upstream 17b7cc5ac). Caret movement,
    /// selection and hit-testing follow the same order since they read the shaped lines.
    public func textByteOrder(_ enabled: Bool) -> Self {
        var copy = self
        copy.textStyle = copy.textStyle.byteOrder(enabled)
        return copy
    }
}

/// Byte-order shaping helpers.
public enum TextByteOrder {
    /// Mixes byte order into a shape key (`hash::byte_ordered`): `key` unchanged when off.
    public static func byteOrdered(_ key: UInt64, _ byteOrder: Bool) -> UInt64 {
        byteOrder ? key ^ 0x510E_527F_ADE6_82D1 : key
    }

    /// Whether UTF-16 unit `c` is an explicit bidi embedding, override or isolate control
    /// (U+202A–U+202E, U+2066–U+2069), the controls that could reverse runs even under an outer
    /// left-to-right override.
    public static func isExplicitBidiControl(_ c: UInt16) -> Bool {
        (0x202A...0x202E).contains(c) || (0x2066...0x2069).contains(c)
    }

    /// U+2060 WORD JOINER: default-ignorable and one UTF-16 unit, so byte-order shaping can stand
    /// it in for a bidi control without moving any offset.
    public static let neutralControl: UInt16 = 0x2060

    /// `text` with every explicit bidi control replaced by `neutralControl` (same UTF-16 length).
    public static func neutralizingBidiControls(_ text: String) -> String {
        guard text.utf16.contains(where: isExplicitBidiControl) else { return text }
        let units = text.utf16.map { isExplicitBidiControl($0) ? neutralControl : $0 }
        return String(decoding: units, as: UTF16.self)
    }
}

#if canImport(CoreText)
extension TextByteOrder {
    /// Applies byte order to a Core Text attributed string: a left-to-right paragraph style, a
    /// left-to-right override embedding (`kCTWritingDirectionOverride`) over the whole string,
    /// and every explicit bidi control replaced in place by `neutralControl` so nothing nested
    /// can re-embed right to left (`parley_engine::with_byte_order_ltr`).
    static func apply(to attrStr: CFMutableAttributedString, paragraphStyle: CTParagraphStyle) {
        let length = CFAttributedStringGetLength(attrStr)
        guard length > 0 else { return }
        let full = CFRangeMake(0, length)
        CFAttributedStringSetAttribute(attrStr, full, kCTParagraphStyleAttributeName, paragraphStyle)
        let embedding = [NSNumber(value: CTWritingDirection.leftToRight.rawValue | 2)] as CFArray
        CFAttributedStringSetAttribute(attrStr, full, kCTWritingDirectionAttributeName, embedding)
        let string = CFAttributedStringGetString(attrStr) as NSString
        var replacements: [Int] = []
        for i in 0..<string.length where isExplicitBidiControl(string.character(at: i)) {
            replacements.append(i)
        }
        guard !replacements.isEmpty else { return }
        var unit = neutralControl
        let joiner = CFStringCreateWithCharacters(kCFAllocatorDefault, &unit, 1)!
        CFAttributedStringBeginEditing(attrStr)
        for i in replacements {
            CFAttributedStringReplaceString(attrStr, CFRangeMake(i, 1), joiner)
        }
        CFAttributedStringEndEditing(attrStr)
    }
}
#endif
