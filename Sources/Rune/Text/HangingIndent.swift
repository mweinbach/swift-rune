import Foundation
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// Continuation-line hanging indent for wrapped paragraphs (`rune_text::HangingIndent`,
/// `crates/rune-text/src/layout/indent.rs`, upstream `c49e2103e` / #3322).
///
/// Set through `El.hangingIndent(_:)` / `El.hangingIndentChars(_:)` or the matching
/// `TextStyle` builders. Line 0 of every paragraph (and every line after an explicit `\n`) stays
/// flush at the inline-start edge; every soft-wrapped continuation line is indented. Mirrors to
/// the right edge in right-to-left paragraphs.
public enum HangingIndent: Sendable, Hashable {
    /// No hanging indent: continuation lines start flush at the inline-start edge.
    case none
    /// Indent every wrapped continuation line inward by a fixed width in points (`> 0`).
    case points(Float)
    /// Indent every wrapped continuation line of a paragraph by the shaped advance of that
    /// paragraph's first `n` Unicode scalar values (`> 0`).
    case chars(UInt32)

    /// Converts a point width into a hanging indent (`HangingIndent::points`). Non-finite values
    /// return `nil` (ignored); zero or negative values return `.none` (clearing any hanging indent).
    public static func fromPoints(_ points: Float) -> HangingIndent? {
        if !points.isFinite { return nil }
        if points <= 0 { return HangingIndent.none }
        return .points(points)
    }

    /// Converts a character count into a hanging indent (`HangingIndent::chars`). Zero clears any
    /// hanging indent; counts past `UInt32.max` saturate.
    public static func fromChars(_ chars: Int) -> HangingIndent {
        if chars <= 0 { return HangingIndent.none }
        return .chars(UInt32(min(chars, Int(UInt32.max))))
    }

    /// Whether this is `.none` (`HangingIndent::is_none`).
    public var isNone: Bool {
        if case .none = self { return true }
        return false
    }

    /// Canonical `(tag, bits)` representation for layout cache hashing (`HangingIndent::hash_bits`).
    public var hashBits: (tag: UInt8, bits: UInt32) {
        switch self {
        case .none: return (0, 0)
        case let .points(pt) where pt.isFinite && pt > 0: return (1, pt.bitPattern)
        case .points: return (0, 0)
        case let .chars(n) where n > 0: return (2, n)
        case .chars: return (0, 0)
        }
    }

    /// The CSS `text-indent` value for this hanging indent (`runtime/web/export/css.rs`), or `nil`
    /// for `.none`. `px` formats a point length the way the exporter does.
    internal func cssTextIndent(px: (Float) -> String) -> String? {
        switch self {
        case .none: return nil
        case let .points(pt): return "\(px(pt)) hanging each-line"
        case let .chars(n): return "\(n)ch hanging each-line"
        }
    }
}

/// Device-pixel resolution of `TextStyle.hangingIndent` for one break pass
/// (`indent::indent_px` / `indent::resolve_hanging` / `line_prefix_width`).
internal enum HangingIndentLayout {
    /// A point indent in whole device pixels, finite and clamped (`indent::indent_px`).
    static func indentPx(_ points: Float, scale: Float) -> Float {
        if points == 0 || !points.isFinite { return 0 }
        return min(max(points * scale, -1e7), 1e7).rounded()
    }

    /// Whether `c` (a UTF-16 unit) is a bidi isolate control (U+2066...U+2069), which the
    /// `.chars` prefix count skips (`line_prefix_width`).
    @inline(__always)
    static func isIsolate(_ c: unichar) -> Bool { (0x2066...0x2069).contains(c) }

    /// UTF-16 length of the prefix of `text[start..<end]` holding its first `n` non-isolate
    /// Unicode scalar values (`line_prefix_width`'s cutoff). Isolates before the cutoff stay inside.
    static func prefixUTF16Length(_ text: NSString, start: Int, end: Int, chars n: Int) -> Int {
        guard n > 0, start < end else { return 0 }
        var i = start
        var count = 0
        while i < end {
            let c = text.character(at: i)
            if c == 0x0A || c == 0x0D { break }
            if isIsolate(c) {
                i += 1
                continue
            }
            if count == n { break }
            count += 1
            if (0xD800...0xDBFF).contains(c), i + 1 < end, (0xDC00...0xDFFF).contains(text.character(at: i + 1)) {
                i += 2
            } else {
                i += 1
            }
        }
        return i - start
    }

    /// The continuation indent in points for a portable paragraph, given each character's advance
    /// in points (`resolve_hanging` on the portable backend).
    static func portablePt(_ hanging: HangingIndent, paragraph: String, scale: Float, advance: (Character, Int) -> Float) -> Float {
        switch hanging {
        case .none: return 0
        case let .points(pt):
            return max(0, indentPx(pt, scale: scale)) / max(scale, 1e-4)
        case let .chars(n):
            var counted = 0
            var sum: Float = 0
            var local = 0
            for ch in paragraph {
                if ch == "\n" || ch == "\r" { break }
                let isolate = ch.unicodeScalars.count == 1 && (0x2066...0x2069).contains(ch.unicodeScalars.first!.value)
                if !isolate {
                    if counted >= Int(n) { break }
                    counted += ch.unicodeScalars.count
                    sum += advance(ch, local)
                }
                local += ch.utf8.count
            }
            return sum.isFinite ? min(max(sum, 0), 1e7) : 0
        }
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    /// The continuation indent in device pixels for the paragraph `text[start..<end]` broken by
    /// `typesetter` (`resolve_hanging`): a point width rounded to device pixels, or the shaped
    /// advance of the paragraph's first `n` scalars.
    static func paragraphPx(_ hanging: HangingIndent, typesetter: CTTypesetter, text: NSString, start: Int, end: Int, scale: Float) -> Float {
        switch hanging {
        case .none:
            return 0
        case let .points(pt):
            return max(0, indentPx(pt, scale: scale))
        case let .chars(n):
            let len = prefixUTF16Length(text, start: start, end: end, chars: Int(n))
            guard len > 0 else { return 0 }
            let line = CTTypesetterCreateLine(typesetter, CFRangeMake(start, len))
            let w = Float(CTLineGetTypographicBounds(line, nil, nil, nil))
            return w.isFinite ? min(max(w, 0), 1e7) : 0
        }
    }
    #endif
}

extension TextStyle {
    /// Indents every wrapped continuation line by `points` (`El::hanging_indent`, upstream
    /// `c49e2103e`). Non-finite values are ignored; zero or negative clears the hanging indent.
    public func hangingIndent(_ points: Float) -> TextStyle {
        guard let next = HangingIndent.fromPoints(points) else { return self }
        var copy = self
        copy.hangingIndent = next
        return copy
    }

    /// Indents every wrapped continuation line of each paragraph by the shaped advance of that
    /// paragraph's first `chars` Unicode scalars (`El::hanging_indent_chars`). `0` clears it.
    public func hangingIndentChars(_ chars: Int) -> TextStyle {
        var copy = self
        copy.hangingIndent = HangingIndent.fromChars(chars)
        return copy
    }
}

extension El {
    /// Indents every wrapped continuation line of every paragraph inward by `points`, keeping line
    /// 0 and every line after an explicit `\n` flush at the inline-start edge (`El::hanging_indent`,
    /// upstream `c49e2103e` / #3322). Mirrors to the right edge in right-to-left text.
    ///
    /// Non-finite values are ignored; zero or negative values clear any hanging indent (including
    /// `hangingIndentChars(_:)`). Survives a later `font(_:)`.
    ///
    /// ```swift
    /// text("web    | GET /health 200 OK ...\napi    | POST /jobs 201 Created ...")
    ///     .w(320).wrapAnywhere().selectable(true)
    ///     .hangingIndent(64)
    /// ```
    public func hangingIndent(_ points: Float) -> Self {
        var copy = self
        copy.setHangingIndent(points)
        return copy
    }

    /// `hangingIndent(_:)` in place (`El::set_hanging_indent`).
    @discardableResult
    public mutating func setHangingIndent(_ points: Float) -> Self {
        if let next = HangingIndent.fromPoints(points), textStyle.hangingIndent != next {
            textStyle.hangingIndent = next
        }
        return self
    }

    /// Indents every wrapped continuation line of each paragraph by the shaped advance of that
    /// paragraph's first `chars` Unicode scalar values (for example a fixed-column log prefix such
    /// as `"web    | "`), keeping line 0 and every line after an explicit `\n` flush
    /// (`El::hanging_indent_chars`, upstream `c49e2103e` / #3322).
    ///
    /// Tracks each paragraph's own font, size, spans and display scale and mirrors in
    /// right-to-left text. Passing `0` clears any hanging indent (including `hangingIndent(_:)`).
    public func hangingIndentChars(_ chars: Int) -> Self {
        var copy = self
        copy.setHangingIndentChars(chars)
        return copy
    }

    /// `hangingIndentChars(_:)` in place (`El::set_hanging_indent_chars`).
    @discardableResult
    public mutating func setHangingIndentChars(_ chars: Int) -> Self {
        let next = HangingIndent.fromChars(chars)
        if textStyle.hangingIndent != next {
            textStyle.hangingIndent = next
        }
        return self
    }
}
