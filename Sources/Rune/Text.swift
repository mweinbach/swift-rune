import Foundation
#if os(Windows) && canImport(CRuneDesktopText)
import CRuneDesktopText
#endif
#if canImport(CoreText)
import CoreText
#endif
#if os(macOS)
import class AppKit.NSFont
#elseif canImport(UIKit)
import class UIKit.UIFont
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import RuneMotion
import RuneRef
#if canImport(simd)
import simd
#endif

public typealias Family = FontFamily

public enum FontFamily: Sendable, Hashable, Codable {
    public static let sans = Self.systemUI
    public static let mono = Self.monospace

    case systemUI
    case monospace
    /// The platform's monospaced UI face, followed by the app's mono slot.
    case systemMono
    /// A registered name or family list. Rune's `Family::Named(&str)` compares its original UTF-8 bytes.
    case custom(String)

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.systemUI, .systemUI), (.monospace, .monospace), (.systemMono, .systemMono): true
        case let (.custom(a), .custom(b)): TextUTF8Key.equalBytes(a, b)
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .systemUI: hasher.combine(0)
        case .monospace: hasher.combine(1)
        case .systemMono: hasher.combine(2)
        case .custom(var name):
            hasher.combine(3)
            name.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    public static func named(_ name: String) -> FontFamily { .custom(name) }

    package var isMonospace: Bool { self == .monospace || self == .systemMono }

    /// A named stack falls back to the app's sans slot, just as Rune's paragraph shaper does.
    internal func stack(sans: String, mono: String, system: [String] = systemMonoFamilies) -> String {
        let sans = Self.expandingSystemMono(in: sans.isEmpty ? DefaultFonts.sansFamily : sans,
                                           fallback: DefaultFonts.sansFamily, system: system)
        switch self {
        case .systemUI: return sans
        case .monospace, .systemMono:
            let slot = Self.expandingSystemMono(in: mono.isEmpty ? DefaultFonts.defaultMonoSlot : mono,
                                               fallback: sans, system: system)
            if self == .systemMono && !system.isEmpty {
                return (system + [slot]).joined(separator: ", ")
            }
            return slot
        case .custom(let raw):
            // Family::Named("ui-monospace") is a literal font name. A comma
            // switches to CSS list semantics, which preserve quoted literals.
            let names = raw.utf8.contains(44)
                ? Self.expandingSystemMono(in: raw, fallback: sans, system: system) : raw
            return names.isEmpty || TextUTF8Key.equalBytes(names, sans) ? sans : names + ", " + sans
        }
    }

    /// CoreText looks up individual names. Pango accepts an unquoted, comma-separated list.
    internal static func candidates(in stack: String) -> [String] {
        if !stack.utf8.contains(where: { byte in
            byte == UInt8(ascii: ",") || byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") || byte == UInt8(ascii: "\\")
        }) {
            let name = stack.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? [] : [name]
        }
        var result: [String] = []
        forEachFamily(in: stack) { name, _ in result.append(name) }
        return result
    }

    internal static func namesSystemMono(_ stack: String) -> Bool {
        guard stack.utf8.contains(UInt8(ascii: "-")),
              stack.range(of: "ui-monospace", options: .caseInsensitive) != nil else { return false }
        var found = false
        forEachFamily(in: stack) { _, token in
            if token.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare("ui-monospace") == .orderedSame { found = true }
        }
        return found
    }

    /// Named candidates for worker queries. Generic keywords are native
    /// fallbacks. Quoting a keyword explicitly requests a literal family.
    internal static func namedCandidates(in stack: String, singleLiteral: Bool) -> [String] {
        if singleLiteral && !stack.utf8.contains(44) {
            let name = stack.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? [] : [name]
        }
        var result = [String]()
        forEachFamily(in: stack) { name, token in
            let raw = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if raw != "ui-monospace", !cssGenericFamilies.contains(raw), !result.contains(name) {
                result.append(name)
            }
        }
        return result
    }

    /// Preserve quoted family names when expanding the CSS generic in an app's font slot.
    static func expandingSystemMono(in stack: String, fallback: String, system: [String] = systemMonoFamilies) -> String {
        guard stack.utf8.contains(UInt8(ascii: "-")), stack.range(of: "ui-monospace", options: .caseInsensitive) != nil else { return stack }
        var result: [String] = []
        var expanded = false
        var hasNamed = false
        forEachFamily(in: stack) { _, token in
            let raw = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if raw.caseInsensitiveCompare("ui-monospace") == .orderedSame {
                result.append(contentsOf: system)
                expanded = true
                hasNamed = hasNamed || !system.isEmpty
            } else {
                result.append(raw)
                hasNamed = hasNamed || !cssGenericFamilies.contains(raw.lowercased())
            }
        }
        guard expanded else { return stack }
        if !hasNamed { result.append(fallback) }
        return result.joined(separator: ", ")
    }

    static let cssGenericFamilies: Set<String> = [
        "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui",
        "ui-serif", "ui-sans-serif", "ui-rounded", "emoji", "math", "fangsong",
    ]

    static let systemMonoFamilies: [String] = {
        #if canImport(CoreText)
        [".SF NS Mono", "Menlo"]
        #elseif os(Windows)
        ["Cascadia Mono", "Consolas", "Courier New"]
        #elseif os(Linux)
        // Pango resolves the user's fontconfig monospace alias in process.
        ["monospace", "DejaVu Sans Mono", "Liberation Mono", "Noto Sans Mono", "Ubuntu Mono"]
        #else
        // Upstream uses the app's slot on targets without an installed system font collection.
        []
        #endif
    }()

    static func forEachFamily(in stack: String, _ visit: (String, Substring) -> Void) {
        var name = ""
        var quote: Character?
        var start = stack.startIndex
        var cursor = start
        func flush(until end: String.Index) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { visit(trimmed, stack[start..<end]) }
            name.removeAll(keepingCapacity: true)
        }
        while cursor < stack.endIndex {
            let position = cursor
            let character = stack[cursor]
            stack.formIndex(after: &cursor)
            if character == "," && quote == nil {
                flush(until: position)
                start = cursor
                continue
            }
            if character == "\\", cursor < stack.endIndex {
                name.append(stack[cursor])
                stack.formIndex(after: &cursor)
            } else if let delimiter = quote {
                if character == delimiter { quote = nil } else { name.append(character) }
            } else if (character == "'" || character == "\"") && name.allSatisfy(\.isWhitespace) {
                quote = character
            } else {
                name.append(character)
            }
        }
        flush(until: stack.endIndex)
    }
}

/// Optical sizing mode for variable/CoreText fonts (`rune::tok::OpticalSize`).
public enum OpticalSize: Sendable, Hashable, Codable {
    case auto
    case fontDefault
    case fixed(Float)

    /// Optical design follows the logical run size even when a high-DPI
    /// surface or a supersampled target asks for a larger raster.
    func points(for size: Float, hasExplicitAxis: Bool) -> Float? {
        let value: Float
        switch self {
        case .auto where !hasExplicitAxis: value = size
        case .fixed(let points): value = points
        case .auto, .fontDefault: return nil
        }
        return value.isFinite && value > 0 ? value : nil
    }

    public static func == (lhs: OpticalSize, rhs: OpticalSize) -> Bool {
        switch (lhs, rhs) {
        case (.auto, .auto), (.fontDefault, .fontDefault): return true
        case let (.fixed(a), .fixed(b)): return a.bitPattern == b.bitPattern || (a == b)
        default: return false
        }
    }
}

public enum TextAlign: Sendable, Hashable, Codable {
    case leading
    case center
    case trailing
    case justified
}

public enum TextWrap: Sendable, Hashable, Codable {
    case wrap
    case noWrap
    case ellipsis
}

/// Which end `TextWrap.ellipsis` trims (`El.truncate`, `El.truncateMiddle`, `El.truncateHead`).
public enum TextElide: String, Sendable, Hashable, Codable {
    case end
    case middle
    case head
}

// Font assignment can leave element-level choices alone. Each optional
// enum uses one of the spare tags in its existing byte. Shape equality and
// serialized styles use the resolved value, independent of how it was set.
private protocol ElementTextChoice: Hashable, Codable, Sendable {
    static var initial: Self { get }
}

extension TextWrap: ElementTextChoice {
    fileprivate static var initial: Self { .noWrap }
}

extension TextAlign: ElementTextChoice {
    fileprivate static var initial: Self { .leading }
}

private struct StyleChoice<Value: ElementTextChoice>: Sendable, Hashable, Codable {
    var authored: Value?
    var resolved: Value { authored ?? .initial }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.resolved == rhs.resolved }
    func hash(into hasher: inout Hasher) { hasher.combine(resolved) }
    func encode(to encoder: Encoder) throws { try resolved.encode(to: encoder) }

    init(_ value: Value? = nil) { authored = value }
    init(from decoder: Decoder) throws { authored = try Value(from: decoder) }
}

/// Typographic styling matching `rune::TextStyle`.
public struct TextStyle: Sendable, Hashable, Codable {
    public var size: Float
    /// CSS numeric font weight (`100...900`, `400 = regular`, `500 = medium`, `600 = semibold`, `700 = bold`).
    public var weight: Float
    public var lineHeight: Float?
    public var letterSpacing: Float
    public var italic: Bool
    public var family: FontFamily
    private var alignChoice = StyleChoice<TextAlign>()
    internal var suppliesAlignment: Bool { alignChoice.authored != nil }
    public var align: TextAlign {
        get { alignChoice.resolved }
        set { alignChoice.authored = newValue }
    }

    private var wrapChoice = StyleChoice<TextWrap>()
    internal var suppliesWrap: Bool { wrapChoice.authored != nil }
    public var wrap: TextWrap {
        get { wrapChoice.resolved }
        set { wrapChoice.authored = newValue }
    }
    public var wrapAnywhere: Bool
    public var elide: TextElide
    public var maxLines: Int
    public var exactLines: Bool
    public var fontSmoothing: FontSmoothing
    public var variations: String
    public var features: String
    public var opticalSize: OpticalSize
    public var direction: TextFlow?
    /// First-line indent in points (`El::text_indent`, upstream #2013): negative values
    /// outdent the first line. Use hangingIndent to offset continuation lines.
    public var textIndent: Float = 0.0
    /// A by-paragraph field's text (`TextSpec::by_paragraph`, `text/paragraphs.rs`): set, its
    /// pills' labels are shaped between U+2068 FSI and U+2069 PDI, and with `direction` nil each
    /// paragraph reads the way its first strong character outside them does, else the way the
    /// one before it does, the first this flow (`plaintext_flow`). On a field's element it holds
    /// the element's resolved flow for `El.dirByParagraph` (`TextDir::Plaintext`). Not encoded.
    internal var byParagraphStart: TextFlow? = nil
    /// Resolved editing blocks that indent visual lines. An unformatted field shares the plain-text layout.
    internal var paragraphBlocks: [Block] = []
    /// A placeholder starts inside its field's first block using the field font size.
    internal var placeholderIndent: Float = 0
    internal var hasBlockInsets: Bool { !paragraphBlocks.isEmpty || placeholderIndent > 0 || textIndent != 0 || !lineLayouts.isEmpty }
    /// Authored UTF-8 byte ranges kept on one line (CSS `white-space: nowrap`, upstream `27807fd84` / `#3050`).
    /// Not encoded so existing `TextStyle` JSON snapshots stay backward compatible.
    public var noWrapRanges: [Range<Int>] {
        get { _ext.value.noWrapRanges }
        set { _ext.modify { $0.noWrapRanges = newValue } }
    }
    /// Per-range font family and OpenType feature overrides over UTF-8 bytes (`TextCold::span_styles`,
    /// `El.spanFamily`, upstream `2bc25b066`; see `SpanStyle.swift`). Not encoded.
    public var spanStyles: [SpanStyle] {
        get { _ext.value.spanStyles }
        set { _ext.modify { $0.spanStyles = newValue } }
    }
    /// Padded `SpanBoxRun` spacers attached via `layoutCutRich` / rich layout (`99e3b6c4a`).
    internal var spanBoxSpacers: [SpanBoxRun] = []
    /// Embedded `InlineBoxRun` spacers attached via `layoutCutRich` / rich layout (`99e3b6c4a`).
    internal var inlineBoxSpacers: [InlineBoxRun] = []
    /// Strict logical left-to-right byte order with UAX #9 bidi reordering bypassed
    /// (`TextDir::ByteOrder`, `El::text_byte_order`, upstream 17b7cc5ac). Part of the shape key
    /// through `Hashable` (`hash::byte_ordered`). Not encoded. See `TextStyle.byteOrder(_:)`.
    public internal(set) var isByteOrder: Bool {
        get { _ext.value.isByteOrder }
        set { _ext.modify { $0.isByteOrder = newValue } }
    }
    /// Continuation-line hanging indent (`TextCold::hanging_indent`, `El::hanging_indent`,
    /// upstream `c49e2103e`). Not encoded.
    public var hangingIndent: HangingIndent {
        get { _ext.value.hangingIndent }
        set { _ext.modify { $0.hangingIndent = newValue } }
    }
    /// `Block.code` gutter, padding and spacing (`TextCold::code_block_style`, upstream
    /// `19d4ccfee`). Not encoded.
    public var codeBlockStyle: CodeBlockStyle {
        get { _ext.value.codeBlockStyle }
        set { _ext.modify { $0.codeBlockStyle = newValue } }
    }
    /// Rarely set fields use separate copy-on-write storage to keep
    /// `TextStyle` and retained layout keys compact.
    internal var _ext = TextStyleExtRef()

    fileprivate func blockInsetsPx(at paragraph: Int, scale: Float, rtl: Bool) -> SIMD2<Float> {
        let base = paragraphInsetsPx(at: paragraph, scale: scale, rtl: rtl)
        let first = lineIndentPx(paragraph, continuation: false, scale: scale)
        return base + (rtl ? SIMD2(0, first) : SIMD2(first, 0))
    }

    internal func paragraphInsetsPx(at paragraph: Int, scale: Float, rtl: Bool) -> SIMD2<Float> {
        if placeholderIndent > 0 {
            let indent = (placeholderIndent * scale).rounded()
            return rtl ? SIMD2(0, indent) : SIMD2(indent, 0)
        }
        guard paragraph < paragraphBlocks.count else { return .zero }
        let block = paragraphBlocks[paragraph]
        if block == .code { return codeBlockInsetsPx(at: paragraph, scale: scale) }
        let left = (block.indentPt(fontSize: size) * scale).rounded()
        return SIMD2(left, block == .code ? left : 0)
    }

    public static let body = TextStyle(size: 13.0, weight: 400.0)

    public init(
        size: Float = 13.0,
        weight: Float = 400.0,
        lineHeight: Float? = nil,
        letterSpacing: Float = 0.0,
        italic: Bool = false,
        family: FontFamily = .systemUI,
        align: TextAlign,
        wrap: TextWrap,
        wrapAnywhere: Bool = false,
        elide: TextElide = .end,
        maxLines: Int = 0,
        exactLines: Bool = true,
        fontSmoothing: FontSmoothing = .systemDefault,
        variations: String = "",
        features: String = "",
        opticalSize: OpticalSize = .auto,
        direction: TextFlow? = nil,
        textIndent: Float = 0.0
    ) {
        self.size = max(1.0, size)
        self.weight = weight.clamped(to: 100...900)
        self.lineHeight = lineHeight
        self.letterSpacing = letterSpacing
        self.italic = italic
        self.family = family
        self.alignChoice.authored = align
        self.wrapChoice.authored = wrap
        self.wrapAnywhere = wrapAnywhere
        self.elide = elide
        self.maxLines = max(0, maxLines)
        self.exactLines = exactLines
        self.fontSmoothing = fontSmoothing
        self.variations = variations
        self.features = features
        self.opticalSize = opticalSize
        self.direction = direction
        self.textIndent = textIndent.isFinite ? textIndent : 0.0
    }

    /// Omitted alignment and wrapping leave the corresponding element
    /// settings unchanged when applied via El.font.
    @_disfavoredOverload
    public init(
        size: Float = 13.0,
        weight: Float = 400.0,
        lineHeight: Float? = nil,
        letterSpacing: Float = 0.0,
        italic: Bool = false,
        family: FontFamily = .systemUI,
        align: TextAlign? = nil,
        wrap: TextWrap? = nil,
        wrapAnywhere: Bool = false,
        elide: TextElide = .end,
        maxLines: Int = 0,
        exactLines: Bool = true,
        fontSmoothing: FontSmoothing = .systemDefault,
        variations: String = "",
        features: String = "",
        opticalSize: OpticalSize = .auto,
        direction: TextFlow? = nil,
        textIndent: Float = 0.0
    ) {
        self.init(size: size, weight: weight, lineHeight: lineHeight, letterSpacing: letterSpacing,
                  italic: italic, family: family, align: align ?? .leading, wrap: wrap ?? .noWrap,
                  wrapAnywhere: wrapAnywhere,
                  elide: elide, maxLines: maxLines, exactLines: exactLines, fontSmoothing: fontSmoothing,
                  variations: variations, features: features, opticalSize: opticalSize,
                  direction: direction, textIndent: textIndent)
        alignChoice = StyleChoice(align)
        wrapChoice = StyleChoice(wrap)
    }

    private enum CodingKeys: String, CodingKey {
        case size, weight, lineHeight, letterSpacing, italic, family
        case alignChoice = "align", wrapChoice = "wrap", wrapAnywhere, elide
        case maxLines, exactLines, fontSmoothing, variations, features, opticalSize, direction, textIndent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            size: try c.decode(Float.self, forKey: .size),
            weight: try c.decode(Float.self, forKey: .weight),
            lineHeight: try c.decodeIfPresent(Float.self, forKey: .lineHeight),
            letterSpacing: try c.decode(Float.self, forKey: .letterSpacing),
            italic: try c.decode(Bool.self, forKey: .italic),
            family: try c.decode(FontFamily.self, forKey: .family),
            align: try c.decode(TextAlign.self, forKey: .alignChoice),
            wrap: try c.decode(TextWrap.self, forKey: .wrapChoice),
            wrapAnywhere: try c.decodeIfPresent(Bool.self, forKey: .wrapAnywhere) ?? false,
            elide: try c.decodeIfPresent(TextElide.self, forKey: .elide) ?? .end,
            maxLines: try c.decodeIfPresent(Int.self, forKey: .maxLines) ?? 0,
            exactLines: try c.decodeIfPresent(Bool.self, forKey: .exactLines) ?? true,
            fontSmoothing: try c.decode(FontSmoothing.self, forKey: .fontSmoothing),
            variations: try c.decodeIfPresent(String.self, forKey: .variations) ?? "",
            features: try c.decodeIfPresent(String.self, forKey: .features) ?? "",
            opticalSize: try c.decodeIfPresent(OpticalSize.self, forKey: .opticalSize) ?? .auto,
            direction: try c.decodeIfPresent(TextFlow.self, forKey: .direction),
            textIndent: try c.decodeIfPresent(Float.self, forKey: .textIndent) ?? 0.0
        )
    }

    public func family(_ family: FontFamily) -> TextStyle {
        var copy = self
        copy.family = family
        return copy
    }

    public func variations(_ variations: String) -> TextStyle {
        var copy = self
        copy.variations = variations
        return copy
    }

    public func features(_ features: String) -> TextStyle {
        var copy = self
        copy.features = features
        return copy
    }

    /// Code keeps a cell per character even in fonts with programming ligatures.
    internal func shapingFeatures(monospace: Bool) -> String {
        guard monospace else { return features }
        let unligated = "'liga' 0, 'clig' 0, 'calt' 0, 'dlig' 0"
        guard !features.isEmpty else { return unligated }
        let others = features.split(separator: ",").filter { item in
            let tag = item.split { $0.isWhitespace || $0 == "=" || $0 == "'" || $0 == "\"" }.first
            return tag != "liga" && tag != "clig" && tag != "calt" && tag != "dlig"
        }
        return others.isEmpty ? unligated : others.joined(separator: ",") + ", " + unligated
    }

    public func opticalSize(_ size: Float) -> TextStyle {
        var copy = self
        copy.opticalSize = .fixed(size)
        return copy
    }

    public func opticalSizing(_ opticalSize: OpticalSize) -> TextStyle {
        var copy = self
        copy.opticalSize = opticalSize
        return copy
    }

    public func linePx() -> Float {
        resolvedLineHeight
    }

    public func smoothing(_ mode: FontSmoothing) -> TextStyle {
        var copy = self
        copy.fontSmoothing = mode
        return copy
    }

    public func lh(_ h: Float) -> TextStyle {
        var copy = self
        copy.lineHeight = h
        return copy
    }

    public func mono() -> TextStyle {
        var copy = self
        copy.family = .monospace
        return copy
    }

    public func bold() -> TextStyle {
        var copy = self
        copy.weight = 700.0
        return copy
    }

    public func medium() -> TextStyle {
        var copy = self
        copy.weight = 500.0
        return copy
    }

    public func semibold() -> TextStyle {
        var copy = self
        copy.weight = 600.0
        return copy
    }

    public func wrapAnywhere(_ enabled: Bool = true) -> TextStyle {
        var copy = self
        copy.wrapAnywhere = enabled
        return copy
    }

    public func aligned(_ a: TextAlign) -> TextStyle {
        var copy = self
        copy.align = a
        return copy
    }

    public func justify(_ on: Bool = true) -> TextStyle {
        var copy = self
        copy.align = on ? .justified : .leading
        copy.isTotalFit = false
        return copy
    }

    public internal(set) var isTotalFit: Bool {
        get { _ext.value.isTotalFit }
        set { _ext.modify { $0.isTotalFit = newValue } }
    }

    /// Opt in to whole-paragraph justification for proportional left-to-right text.
    public func justifyTotalFit() -> TextStyle {
        var copy = self
        copy.align = .justified
        copy.isTotalFit = true
        return copy
    }

    public func wrapped(_ on: Bool = true) -> TextStyle {
        var copy = self
        copy.wrap = on ? .wrap : .noWrap
        return copy
    }

    public func noWrap() -> TextStyle {
        var copy = self
        copy.wrap = .noWrap
        return copy
    }

    public func ellipsis() -> TextStyle {
        var copy = self
        copy.wrap = .ellipsis
        return copy
    }

    public func italic(_ on: Bool = true) -> TextStyle {
        var copy = self
        copy.italic = on
        return copy
    }

    public var tracking: Float {
        get { letterSpacing }
        set { letterSpacing = newValue }
    }

    public func tracking(_ spacing: Float) -> TextStyle { letterSpacing(spacing) }

    public func letterSpacing(_ spacing: Float) -> TextStyle {
        var copy = self
        copy.letterSpacing = spacing
        return copy
    }

    /// Sets first-line (positive) or hanging (negative) text indent in points (`El::text_indent`).
    public func textIndent(_ points: Float) -> TextStyle {
        var copy = self
        copy.textIndent = points.isFinite ? points : 0.0
        return copy
    }

    /// Appends a UTF-8 byte range kept on one line (`El::no_wrap_range`, upstream `27807fd84` / `#3050`).
    public func noWrapRange(_ range: Range<Int>) -> TextStyle {
        var copy = self
        copy.noWrapRanges.append(range)
        return copy
    }

    /// Appends UTF-8 byte ranges kept on one line (`El::no_wrap_ranges`, upstream `27807fd84` / `#3050`).
    public func noWrapRanges(_ ranges: [Range<Int>]) -> TextStyle {
        var copy = self
        copy.noWrapRanges.append(contentsOf: ranges)
        return copy
    }

    /// Enables or disables OpenType tabular numerals (`'tnum' 1`).
    public func tabularNums(_ enabled: Bool = true) -> TextStyle {
        var copy = self
        let items = features.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { item in
            let tag = item.split { $0.isWhitespace || $0 == "=" || $0 == "'" || $0 == "\"" }.first
            return tag != "tnum"
        }
        if enabled {
            copy.features = (items + ["'tnum' 1"]).joined(separator: ", ")
        } else {
            copy.features = items.joined(separator: ", ")
        }
        return copy
    }

    /// True when OpenType `'tnum'` is explicitly enabled in `features`.
    public var isTabularNums: Bool {
        for item in features.split(separator: ",") {
            let parts = item.split { $0.isWhitespace || $0 == "=" || $0 == "'" || $0 == "\"" }
            if parts.first == "tnum" {
                if parts.count < 2 { return true }
                if let n = Int(parts[1]) { return n != 0 }
                return parts[1].lowercased() == "on"
            }
        }
        return false
    }

    public var resolvedLineHeight: Float {
        if let lh = lineHeight, lh > 0 { return lh }
        return size * 1.25
    }
}

/// Rich inline styled text span (`rune::Span`).
public struct TextSpan: Sendable, Hashable {
    public var text: String
    public var color: Color?
    public var background: Color?
    public var weight: Float?
    public var italic: Bool
    public var monospace: Bool
    public var underline: Bool
    public var strikethrough: Bool
    public var overline: Bool
    public var size: Float?
    /// Room (points) its background takes past the text on each side (`Span::bg_pad`).
    public var pad: Float
    /// Underline colour (`Span::underline: Option<Color>`, 89c85b2aa); `nil` draws the underline
    /// in the text colour. Only drawn while `underline` is on.
    public var underlineColor: Color? = nil
    /// Font family override for this span (`El::span_family`, upstream `2bc25b066`; `.family(_:)`).
    public var fontFamily: SpanFamily? = nil
    /// OpenType features layered on the element's for this span (`El::span_features`; `.feature(_:_:)`).
    public var fontFeatures: [FontFeature] = []

    public init(
        _ text: String,
        color: Color? = nil,
        background: Color? = nil,
        weight: Float? = nil,
        italic: Bool = false,
        monospace: Bool = false,
        underline: Bool = false,
        strikethrough: Bool = false,
        overline: Bool = false,
        size: Float? = nil,
        pad: Float = 0
    ) {
        self.pad = max(0, pad)
        self.text = text
        self.color = color
        self.background = background
        self.weight = weight
        self.italic = italic
        self.monospace = monospace
        self.underline = underline
        self.strikethrough = strikethrough
        self.overline = overline
        self.size = size
    }
}

/// Vector SVG path icon definition (`M/L/H/V/C/Q/Z` or SVG body in a square `viewBox`, typically `16` or `24`).
public struct SVGIcon: Sendable, Hashable {
    var catalogName: String = ""
    var owned: OwnedIcon? = nil
    public var viewBox: Float { didSet { owned = nil } }
    public var paths: [String] { didSet { owned = nil } }
    public var strokeWidth: Float? { didSet { owned = nil } }
    /// Optional raw SVG body markup (multi-color paths/shapes/gradients, `currentColor`, groups, transforms).
    public var body: String? { didSet { owned = nil } }

    public init(viewBox: Float = 24.0, paths: [String], strokeWidth: Float? = 2.0, body: String? = nil) {
        self.viewBox = max(1, viewBox)
        self.paths = paths
        self.strokeWidth = strokeWidth
        self.body = body
    }

    public init(viewBox: Float = 24.0, body: String) {
        self.viewBox = max(1, viewBox)
        self.paths = []
        self.strokeWidth = nil
        self.body = body
    }

    /// True when the icon's SVG body declares its own colors (`fill="#..."`, `stroke="#..."`, `stop-color="#..."`).
    public var isColorIcon: Bool {
        guard let body else { return false }
        return body.contains("fill=\"#") || body.contains("stroke=\"#") || body.contains("stop-color=\"#") ||
            body.contains("fill='#") || body.contains("stroke='#") || body.contains("stop-color='#")
    }

    /// True when this icon is a valid monochrome SMIL animated icon (multi-colour icons always stay static).
    public var hasAnimation: Bool {
        guard !isColorIcon, let body, SVGIconAnimParser.mayBeAnimated(body) else { return false }
        if case .animated = SVGIconAnimParser.compile(body, viewBox: viewBox) {
            return true
        }
        return false
    }

    /// Total animation duration in seconds for a monochrome SMIL animated icon:
    /// `nil` for static or multi-colour icons, `.infinity` when any track repeats indefinitely,
    /// or the finite total duration in seconds when all tracks terminate.
    public var animDuration: Double? {
        guard !isColorIcon, let body, SVGIconAnimParser.mayBeAnimated(body) else { return nil }
        guard case .animated(let compiled) = SVGIconAnimParser.compile(body, viewBox: viewBox) else {
            return nil
        }
        return compiled.finiteDuration ?? .infinity
    }
}

/// Positioned glyph quad emitted by `TextSystem` in element-local logical points.
public struct PositionedGlyph: Sendable, Equatable {
    private final class ColorBitmap: Sendable {
        let entry: GlyphAtlas.ColorGlyphEntry
        init(_ entry: GlyphAtlas.ColorGlyphEntry) { self.entry = entry }
    }
    private var colorBitmap: ColorBitmap?
    // Adjacent desktop glyphs can sample different subrectangles of one
    // mask. Keep its integral allocation, including the transparent rows
    // omitted from each quad, so cache hits mark exactly the same slot.
    // Occupies the alignment gap before rect on 64-bit platforms.
    fileprivate var maskSlot: UInt64 = 0

    mutating func recordMaskSlot(_ entry: GlyphAtlas.Entry) {
        guard let x = UInt16(exactly: entry.pixelOrigin.x),
              let y = UInt16(exactly: entry.pixelOrigin.y) else { maskSlot = 0; return }
        let area = UInt32(clamping: entry.pixelSize.x * entry.pixelSize.y)
        maskSlot = UInt64(x) | UInt64(y) << 16 | UInt64(area) << 32
    }

    fileprivate var retainedColorGlyph: GlyphAtlas.ColorGlyphEntry? {
        guard let entry = colorBitmap?.entry, (colorGlyphIndex ?? 0) == entry.index else { return nil }
        return entry
    }
    /// Quad `[x, y, width, height]` in logical points relative to the text box origin.
    public var rect: SIMD4<Float>
    /// Normalized `[u0, v0, u1, v1]` in `GlyphAtlas` (`.zero` for RGBA color glyphs).
    public var uv: SIMD4<Float>
    public var color: Color?
    /// Atlas lookup index for cached color glyphs. `TextSystem.colorGlyph(for:)` also reads uncached and evicted glyphs.
    public var colorGlyphIndex: UInt32?
    /// UTF-8 byte of the glyph cluster in the text this layout shaped.
    public var utf8Offset: Int
    /// Alpha atlas page index (`GlyphAtlas.pageData(_:)`, `atlas.rs:168`).
    public var atlasPage: UInt16
    /// Vertical ink displacement baked into the native desktop glide mask, in device pixels.
    var maskShiftY: Float = 0
    var outlineGroup: TextOutlineGroup?
    #if canImport(CoreText) && canImport(CoreGraphics)
    var classicInk: AppleClassicGlyph.Ink?
    #elseif os(Linux) || os(Windows) || os(Android)
    var desktopInk: DesktopGlyphInk?
    /// For native outline clipping, the distance from a ligature owner to this editing cell.
    var desktopCellOffset: Int32 = 0
    #endif
    var usesInkDilation: Bool {
        #if canImport(CoreText) && canImport(CoreGraphics)
        classicInk != nil || outlineGroup?.inkVariant != nil
        #elseif os(Linux) || os(Windows) || os(Android)
        desktopInk != nil
        #else
        false
        #endif
    }
    #if os(WASI) && canImport(CRuneDesktopText)
    var browserMask: BrowserGlyphMask?
    #endif
    #if os(Windows)
    // Native tile shared by adjacent graphemes. Its gamma table depends on paint-time ink.
    var windowsMask: WindowsGlyphMask?
    #endif
    /// Preserve every platform-specific replay dependency when a large
    /// layout is considered for compact retention.
    internal var canPackForReplay: Bool {
        guard colorBitmap == nil, colorGlyphIndex == nil, maskShiftY == 0,
              outlineGroup == nil, !usesInkDilation else { return false }
        #if os(Linux) || os(Windows) || os(Android)
        guard desktopCellOffset == 0 else { return false }
        #endif
        #if os(WASI) && canImport(CRuneDesktopText)
        guard browserMask == nil else { return false }
        #endif
        #if os(Windows)
        guard windowsMask == nil else { return false }
        #endif
        return true
    }

    internal var hasLCDMask: Bool {
        #if os(Windows)
        return windowsMask?.rgb != nil
        #else
        return false
        #endif
    }

    public init(
        rect: SIMD4<Float>,
        uv: SIMD4<Float>,
        color: Color? = nil,
        colorGlyphIndex: UInt32? = nil,
        atlasPage: UInt16 = 0,
        utf8Offset: Int = 0
    ) {
        self.rect = rect
        // Float equality collapses signed zero. Retained instance comparisons use bytes.
        self.rect.y += 0
        self.uv = uv
        self.color = color
        self.colorGlyphIndex = colorGlyphIndex
        self.atlasPage = atlasPage
        self.utf8Offset = utf8Offset
    }

    internal init(rect: SIMD4<Float>, colorGlyph: GlyphAtlas.ColorGlyphEntry,
                  color: Color? = nil, utf8Offset: Int = 0) {
        self.init(rect: rect, uv: .zero, color: color,
                  colorGlyphIndex: colorGlyph.index == 0 ? nil : colorGlyph.index, utf8Offset: utf8Offset)
        colorBitmap = ColorBitmap(colorGlyph)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        #if os(Windows)
        guard lhs.windowsMask?.bounds == rhs.windowsMask?.bounds, lhs.hasLCDMask == rhs.hasLCDMask else { return false }
        #endif
        guard lhs.rect == rhs.rect, lhs.uv == rhs.uv, lhs.color == rhs.color,
              lhs.colorGlyphIndex == rhs.colorGlyphIndex, lhs.utf8Offset == rhs.utf8Offset,
              lhs.atlasPage == rhs.atlasPage, lhs.maskShiftY == rhs.maskShiftY else { return false }
        guard lhs.outlineGroup == rhs.outlineGroup else { return false }
        return lhs.colorGlyphIndex != nil || lhs.colorBitmap === rhs.colorBitmap
            || lhs.retainedColorGlyph == rhs.retainedColorGlyph
    }
}

/// Shaped multi-line text result with metrics, glyph quads, and caret lookup helpers.
/// `CTLine` is an immutable CoreText CFType safe across threads.
public struct ShapedText: @unchecked Sendable {
    public struct PillChipQuad: Sendable, Equatable {
        public var pillIndex: Int
        public var rect: SIMD4<Float>
        public var background: Color?
        public var ring: TextRing?
        public var cornerRadius: Float
        public var icon: SVGIcon?
        public var iconRect: SIMD4<Float>?
        public var iconColor: Color?
        internal var playback: InlineIconPlayback?

        internal func playback(_ pill: PillChip) -> Self {
            var copy = self
            copy.playback = icon == nil ? nil : InlineIconPlayback(pill)
            return copy
        }

        public init(
            pillIndex: Int,
            rect: SIMD4<Float>,
            background: Color?,
            ring: TextRing? = nil,
            cornerRadius: Float,
            icon: SVGIcon? = nil,
            iconRect: SIMD4<Float>? = nil,
            iconColor: Color? = nil
        ) {
            self.pillIndex = pillIndex
            self.rect = rect
            self.background = background
            self.ring = ring
            self.cornerRadius = cornerRadius
            self.icon = icon
            self.iconRect = iconRect
            self.iconColor = iconColor
        }
    }

    public struct InlineIconQuad: Sendable, Equatable {
        public var pillIndex: Int
        public var pill: PillChip
        public var rect: SIMD4<Float>
        public var cornerRadius: Float
        private var explicitImage: RGBA8Atlas?
        internal var pixelSource: Pixels? {
            guard explicitImage == nil, pill.bareImage == nil else { return nil }
            return pill.inlineImage?.pixels ?? pill.pillPixels
        }
        public var image: RGBA8Atlas? {
            get { explicitImage ?? pill.resolvedImage }
            set { explicitImage = newValue }
        }
        public var icon: SVGIcon?
        public var color: Color?

        public init(
            pillIndex: Int,
            pill: PillChip,
            rect: SIMD4<Float>,
            cornerRadius: Float,
            image: RGBA8Atlas? = nil,
            icon: SVGIcon? = nil,
            color: Color? = nil
        ) {
            self.pillIndex = pillIndex
            self.pill = pill
            self.rect = rect
            self.cornerRadius = cornerRadius
            self.explicitImage = image
            self.icon = icon
            self.color = color
        }
    }

    internal struct MarkerMap: Sendable, Hashable {
        struct Entry: Sendable, Hashable {
            var shapedU16: Int
            var authU16: Int
            var isTrail: Bool
        }
        struct LineRange: Sendable, Hashable {
            var shapedU16Start: Int
            var shapedU16End: Int
            var authU16Start: Int
            var authU16End: Int
            var authUTF8Start: Int
        }
        var entries: [Entry] = []
        var authText: String = ""
        var lines: [LineRange] = []

        func shapedU16(forAuthU16 u16: Int) -> Int {
            guard !entries.isEmpty else { return u16 }
            var shift = 0
            for e in entries {
                if e.isTrail {
                    if u16 >= e.authU16 { shift += 1 }
                } else {
                    if u16 > e.authU16 { shift += 1 }
                }
            }
            return u16 + shift
        }

        func shapedU16ForSpanBoundary(_ u16: Int, isEnd: Bool) -> Int {
            guard !entries.isEmpty else { return u16 }
            var shift = 0
            for e in entries {
                if isEnd {
                    if u16 > e.authU16 { shift += 1 }
                } else {
                    if u16 >= e.authU16 { shift += 1 }
                }
            }
            return u16 + shift
        }

        func authU16(forShapedU16 s: Int) -> Int {
            guard !entries.isEmpty else { return s }
            var markersBefore = 0
            for e in entries {
                if e.shapedU16 < s {
                    markersBefore += 1
                } else {
                    break
                }
            }
            return max(0, s - markersBefore)
        }
    }

    public var size: Vec2
    public var lineCount: Int
    public var lineHeight: Float
    public internal(set) var custom: CustomTextLayout? = nil
    public internal(set) var columns: ColumnLayout? = nil
    public var glyphs: [PositionedGlyph]
    public var underlines: [SIMD4<Float>]
    /// Per underline in `underlines`, its `Span::underline` colour (`nil` = the text colour);
    /// empty when every underline takes the text colour.
    public var underlineColors: [Color?] = []
    public var strikethroughs: [SIMD4<Float>] = []
    public var backgrounds: [(SIMD4<Float>, Color)]
    public var pillChips: [PillChipQuad] = []
    public var inlineIcons: [InlineIconQuad] = []
    /// Total horizontal spacer width (device px) reserved by padded `SpanBoxRun`s (`99e3b6c4a`).
    public var spanBoxPaddingWidthPx: Float = 0
    #if canImport(CoreText) && canImport(CoreGraphics)
    internal var lineStrings: [(utf8Start: Int, text: String, originY: Float, originX: Float, ctLine: CTLine?)] = []
    /// Per glyph in `glyphs`, its face and exact pen, so paint can choose its subpixel phase
    /// again where a text laid out from a fractional origin lands (`glyph_emit.rs`, #935).
    internal var glyphPens: [GlyphPen] = []
    internal var glyphPlacements: TextBoxGeometry.GlyphPlacements?
    internal var scopedInkBucket: UInt8?
    internal var hasInitialSpanMasks = false
    #else
    internal var scopedInkBucket: UInt8? { nil }
    internal var hasInitialSpanMasks: Bool { false }
    #endif
    /// An unpainted layout exposes neutral mask geometry even after a renderer warmed its cache.
    internal var canReplayGlyphInks: Bool {
        #if canImport(CoreText) && canImport(CoreGraphics)
        return scopedInkBucket == nil || scopedInkBucket == GlyphAtlas.baseInkBucket
        #else
        return true
        #endif
    }

    internal var portableLines: [(utf8Start: Int, text: String, originY: Float, originX: Float, charOffsets: [Float])] = []
    /// Native bidi lines in visual order. A logical insertion point can have two different x positions.
    internal var portableBidiCells: [Int: [PortableCaretCell]] = [:]
    /// Native shapes before line breaking, plus the fragments measured at the last width.
    internal struct DesktopParagraph {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let linesByStart: [Int: DesktopTextLine]
        let fragments: [DesktopTextLine?]
        let ranges: [Range<Int>]
        #endif
    }
    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    internal var desktopParagraph: DesktopParagraph? = nil
    /// Ascenders and descenders survive a measured layout releasing its
    /// platform fragments. These ranges carry no strings, glyphs or handles.
    internal var highlightFaces: [HighlightFaceRange] = []
    internal var desktopRestingText: DesktopRestingText? = nil
    #endif

    internal var markerMap: MarkerMap = MarkerMap()
    /// A by-paragraph field's paragraphs over its stacked lines (`ParagraphLayout`), so a selection
    /// boxes each paragraph's bytes and shows a selected line break (`TextFlow::range_boxes`);
    /// empty for one layout.
    internal var paragraphSpans: [ParagraphLineSpan] = []
    /// The width (points) a selected line break between paragraphs highlights (`ParagraphLayout::newline`).
    internal var paragraphNewlinePt: Float = 0
    internal var forcedDirection: TextFlow? = nil
    /// Per line, whether its paragraph lays out right to left (its layout's base direction).
    internal var lineIsRTL: [Bool] = []
    internal var primaryIsRTL: Bool = false
    public var wasTruncated: Bool = false
    internal var lastLineAdvancePx: Float = 0
    internal var hangingAdvancePx: Float = 0
    internal var lastLineWidthPx: Float = 0
    internal var lastLineTrailingWsPx: Float = 0
    public var elided: TextElision? = nil
    public var drawnText: String = ""
    internal var lineAdvancesPx: [(widthPx: Float, trailingWsPx: Float)] = []
    internal var lineGlyphRanges: [Range<Int>] = []
    /// Each line's top (points) when inline code grew some lines (`#983`); empty while every
    /// line is `lineHeight` tall.
    internal var grownLineTopsPt: [Float] = []
    /// Each grown layout line's box height in points (`block_max_coord - block_min_coord`).
    internal var grownLineHeightsPt: [Float] = []

    /// Each grown layout line's `line_height` in points (unrounded `over + under`).
    internal var grownLineMetricHeightsPt: [Float] = []

    /// Line `i`'s `line.metrics().line_height` in points: its grown height when inline code grew
    /// lines (`#983`), else `lineHeight` (`line_metrics::stream_height_lag` reads the last line's).
    internal func lineMetricHeightPt(_ i: Int) -> Float {
        (i >= 0 && i < grownLineMetricHeightsPt.count) ? grownLineMetricHeightsPt[i] : lineHeight
    }

    /// Line `i`'s box height in points, for carets and selections: its grown box's when inline
    /// code grew lines (`#983`), else `lineHeight`.
    internal func lineBoxHeightPt(_ i: Int) -> Float {
        (i >= 0 && i < grownLineHeightsPt.count) ? grownLineHeightsPt[i] : lineHeight
    }

    /// The line at `localY` (points): by `grownLineTopsPt` when lines grew, else by `lineHeight`.
    internal func lineIndex(atLocalY localY: Float, lineCount n: Int, localX: Float = 0) -> Int {
        guard n > 0 else { return 0 }
        if let columns, let slice = columns.columnForX(localX * columns.scale) {
            let originalY = localY - slice.yOffset / columns.scale
            let i = columns.layout.lineIndex(atLocalY: originalY, lineCount: columns.layout.lineCount)
            return min(n - 1, max(slice.lines.lowerBound, min(slice.lines.upperBound - 1, i)))
        }
        if grownLineTopsPt.count == n {
            var idx = 0
            for (i, top) in grownLineTopsPt.enumerated() where localY >= top {
                idx = i
            }
            return idx
        }
        return Int(floorf(max(0, localY) / max(1, lineHeight))).clamped(to: 0...(n - 1))
    }

    /// Line `i`'s top in points (`grownLineTopsPt` when inline code grew lines).
    internal func lineTopPt(_ i: Int) -> Float {
        (i >= 0 && i < grownLineTopsPt.count) ? grownLineTopsPt[i] : Float(i) * lineHeight
    }

    /// The line height glyph-band culling may assume: `0` (no culling) once lines grew.
    internal var bandLineHeight: Float {
        grownLineTopsPt.isEmpty ? lineHeight : 0
    }
    /// Parley's per-line baseline in device pixels from the layout's top.
    internal var lineBaselinesPx: [Float] = []
    internal var runBaselines: [RunBaseline] = []
    /// Per underline in `underlines`, where its line's glyph runs end (points, alignment in), so
    /// paint can end a run that ends its line where it ends (`underline::underline_edges`).
    internal var underlineLineEndsPt: [Float] = []

    /// Horizontal extent of the laid-out lines, including their alignment offsets, in points.
    internal func lineExtent(scale: Float) -> ClosedRange<Float> {
        if let custom, let extent = custom.extent { return (extent.0 / custom.scale)...(extent.1 / custom.scale) }
        var left = Float.infinity
        var right = -Float.infinity
        #if canImport(CoreText) && canImport(CoreGraphics)
        for (index, line) in lineStrings.enumerated() {
            left = min(left, line.originX)
            right = max(right, line.originX + lineAdvancePx(at: index) / scale)
        }
        #endif
        for line in portableLines {
            left = min(left, line.originX)
            right = max(right, line.originX + (line.charOffsets.max() ?? 0))
        }
        return left <= right ? left...right : 0...max(0, size.x)
    }

    internal func lineAdvancePx(at index: Int) -> Float {
        guard index >= 0, index < lineAdvancesPx.count else { return 0 }
        let rec = lineAdvancesPx[index]
        return max(0, rec.widthPx - rec.trailingWsPx)
    }

    internal func lineInkAdvancePx(at index: Int, scale: Float) -> Float {
        if index >= 0 && index < lineAdvancesPx.count {
            let rec = lineAdvancesPx[index]
            return max(0, rec.widthPx - rec.trailingWsPx)
        }
        if index >= 0 && index < portableLines.count {
            let line = portableLines[index]
            let trimmed = line.text.reversed().drop(while: { $0 == " " || $0 == "\t" })
            let trimCount = line.text.count - trimmed.count
            let idx = max(0, min(line.charOffsets.count - 1, line.text.count - trimCount))
            if idx < line.charOffsets.count {
                return max(0, line.charOffsets[idx] * scale)
            }
        }
        return 0
    }

    internal func lineOriginXPt(at index: Int) -> Float {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if index >= 0 && index < lineStrings.count {
            return lineStrings[index].originX
        }
        #endif
        if index >= 0 && index < portableLines.count {
            return portableLines[index].originX
        }
        return 0
    }

    internal func lineIsRTL(at index: Int) -> Bool {
        if index >= 0 && index < lineIsRTL.count {
            return lineIsRTL[index]
        }
        return primaryIsRTL
    }

    internal func lineUTF8Range(at index: Int) -> Range<Int> {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if index >= 0 && index < lineStrings.count {
            let rec = lineStrings[index]
            return rec.utf8Start..<(rec.utf8Start + rec.text.utf8.count)
        }
        #endif
        if index >= 0 && index < portableLines.count {
            let rec = portableLines[index]
            return rec.utf8Start..<(rec.utf8Start + rec.text.utf8.count)
        }
        return 0..<0
    }
}

internal struct PillMetrics: Sendable, Hashable {
    var margin: Float
    var pad: Float
    var icon: Float
    var iconGap: Float

    init(size: Float) {
        self.margin = max(size * 0.12, 1.5)
        self.pad = max(size * 0.36, 3.0)
        self.icon = Float((size * 0.95).rounded())
        self.iconGap = max(size * 0.22, 2.0)
    }

    func lead(icon hasIcon: Bool, style: PillStyle) -> Float {
        let resolvedPad = self.resolvedPad(style: style)
        let resolvedGap = (style.gap != PillStyle.default.gap) ? style.gap : iconGap
        return resolvedMargin(style: style) + resolvedPad + (hasIcon ? (icon + resolvedGap) : 0)
    }

    func trail(style: PillStyle) -> Float {
        let resolvedPad = self.resolvedPad(style: style)
        return resolvedPad + resolvedMargin(style: style)
    }

    // Parley allocates each spacer in whole device pixels before breaking the line.
    // Keep the two edges independent. Replacement images retain their authored width.
    static func spacerPx(_ points: Float, scale: Float) -> Float {
        let px = points * scale
        return px.isFinite ? max(0, px.rounded()) : 0
    }

    func spacersPx(for pill: PillChip, scale: Float) -> (lead: Float, trail: Float) {
        if let image = pill.inlineImage {
            return (image.width.isFinite ? min(1e7, max(0, image.width * scale)) : 0, 0)
        }
        if pill.isBare {
            return (Self.spacerPx((pill.icon?.size ?? 14) + pill.bareGap, scale: scale), 0)
        }
        return (Self.spacerPx(lead(icon: pill.needsLeadingIcon, style: pill.style), scale: scale),
                Self.spacerPx(trail(style: pill.style), scale: scale))
    }

    func resolvedPad(style: PillStyle) -> Float {
        let value = style.padX ?? (style.pad != PillStyle.default.pad ? style.pad : pad)
        return value.isFinite ? max(0, value) : 0
    }

    func resolvedMargin(style: PillStyle) -> Float { style.authoredMargin ?? margin }

    func corner(_ rect: SIMD4<Float>, _ style: PillStyle) -> Float {
        let radius = style.radius ?? 5
        return radius.isFinite ? min(max(0, radius), min(rect.z, rect.w) * 0.5) : 0
    }
}

/// Shelf-packed R8 coverage atlas for CoreText glyphs and rasterized SVG icons.
public final class GlyphAtlas: @unchecked Sendable {
    public struct Entry: Hashable, Sendable {
        public var uv: SIMD4<Float>
        public var pixelSize: SIMD2<Int>
        /// Top-left offset from baseline origin in device pixels (`x` right, `y` down from baseline).
        public var bearingPx: SIMD2<Float>
        /// Alpha atlas page holding this entry (`0` = primary page, `1...` = secondary/overflow pages).
        public var page: UInt16
        /// Pixel origin `(x, y)` within `page` (`atlas.rs:34`).
        public var pixelOrigin: SIMD2<Int>
        var outlineGroup: TextOutlineGroup?
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        var desktopTile: DesktopOutlineTile?

        // Deferred coverage metadata belongs to the renderer. Public placement
        // equality stays the same for an eagerly rasterized and a GPU-filled entry.
        public static func == (lhs: Entry, rhs: Entry) -> Bool {
            lhs.uv == rhs.uv && lhs.pixelSize == rhs.pixelSize && lhs.bearingPx == rhs.bearingPx &&
                lhs.page == rhs.page && lhs.pixelOrigin == rhs.pixelOrigin && lhs.outlineGroup == rhs.outlineGroup
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(uv)
            hasher.combine(pixelSize)
            hasher.combine(bearingPx)
            hasher.combine(page)
            hasher.combine(pixelOrigin)
            hasher.combine(outlineGroup)
        }
        #endif
        #if canImport(CoreText) && canImport(CoreGraphics)
        var classicInk: AppleClassicGlyph.Ink?
        #endif

        public init(
            uv: SIMD4<Float>,
            pixelSize: SIMD2<Int>,
            bearingPx: SIMD2<Float>,
            page: UInt16 = 0,
            pixelOrigin: SIMD2<Int> = .zero
        ) {
            self.uv = uv
            self.pixelSize = pixelSize
            self.bearingPx = bearingPx
            self.page = page
            self.pixelOrigin = pixelOrigin
        }
    }

    /// Cached RGBA8 color glyph bitmap (`#807`, Apple Color Emoji / COLR / CBDT / sbix).
    public struct ColorGlyphEntry: Sendable, Equatable {
        public var index: UInt32
        public var pixelSize: SIMD2<Int>
        public var bearingPx: SIMD2<Float>
        /// Row-major premultiplied sRGB values, matching the Core Graphics color glyph bitmap.
        public var rgba: Data

        public init(index: UInt32 = 0, pixelSize: SIMD2<Int>, bearingPx: SIMD2<Float>, rgba: Data) {
            self.index = index
            self.pixelSize = pixelSize
            self.bearingPx = bearingPx
            self.rgba = rgba
        }

        /// Empty color glyph image returned for index `0` or an out-of-range index.
        public static let empty = ColorGlyphEntry(index: 0, pixelSize: .zero, bearingPx: .zero, rgba: Data())
    }

    /// Upstream steady-state shelf page size (`atlas.rs:7`, `ATLAS_SIZE`).
    public static let atlasSize: Int = 2048
    /// Initial CPU backing rows allocated on a 2048-wide page's first mask (2048 × 128 = 256 KiB);
    /// grows in power-of-two row steps up to `atlasSize` (4 MiB) as shelves fill (`42b39e4c1`, upstream #2260).
    public static let cpuStartRows: Int = 128
    /// Minimum initial CPU backing bytes (256 KiB) for lazy page growth.
    public static let cpuStartBytes: Int = atlasSize * cpuStartRows
    /// Steady-state shelf pages (page 0 + one secondary page for ping-pong eviction, `atlas.rs:48`).
    public static let maxSteadyPages: Int = 2
    /// LCD bands use more shelf space. The web atlas retains its two-page budget.
    #if os(WASI)
    public static let maxSteadyPagesLCD = maxSteadyPages
    #else
    public static let maxSteadyPagesLCD = 3
    #endif
    /// Hard ceiling on total glyph atlas pages (`atlas.rs:50`).
    public static let maxOverflowPages: Int = 8
    /// Upstream CPU byte budget for cached RGBA color glyphs (`atlas.rs:52`, `COLOR_GLYPH_BUDGET`).
    public static let colorGlyphBudgetBytes: Int = 8 * 1024 * 1024
    public static let colorGlyphIdleBudgetBytes: Int = 1 << 20
    /// Quarter-pixel Y glide phases matching `glyph_emit::GLIDE_PHASES`.
    public static let glidePhases: UInt8 = 4

    private enum ShelfUse: Equatable {
        case idle
        case lastFrame
        case thisFrame
    }

    private struct ShelfState {
        let width: Int
        let height: Int
        var x: Int = 1
        var y: Int = 1
        var h: Int = 0
        var used: ShelfUse = .idle
        var full: Bool = false
        var age: UInt64
        private(set) var occupancy: GlyphShelfTouches?
        var liveTexels: UInt32 { occupancy?.live ?? 0 }
        var previousLiveTexels: UInt32 { occupancy?.previousLive ?? 0 }
        var evicted = false

        init(width: Int, height: Int, age: UInt64) {
            self.width = width
            self.height = height
            self.age = age
        }

        mutating func reset(age: UInt64) {
            self = ShelfState(width: width, height: height, age: age)
        }

        mutating func recycle(age: UInt64) {
            let reuse = occupancy
            reuse?.clearKeepingCapacity()
            reset(age: age)
            occupancy = reuse
            evicted = true
        }

        var nonEmpty: Bool {
            x > 1 || y > 1 || h > 0
        }

        func usedRows() -> (Int, Int)? {
            nonEmpty ? (0, min(y + h + 1, height)) : nil
        }

        mutating func alloc(w: Int, h: Int) -> (Int, Int)? {
            if x + w + 1 > width {
                y += self.h + 1
                x = 1
                self.h = 0
            }
            if y + h + 1 > height {
                full = true
                return nil
            }
            let pos = (x, y)
            if occupancy == nil { occupancy = GlyphShelfTouches(width: width) }
            occupancy?.insert(x: x, y: y, area: UInt32(clamping: w * h))
            used = .thisFrame
            x += w + 1
            self.h = max(self.h, h)
            return pos
        }

        mutating func touch(texels: UInt32, origin: SIMD2<Int>?) {
            used = .thisFrame
            if let origin {
                occupancy?.touch(x: origin.x, y: origin.y, area: texels)
            } else {
                occupancy?.estimate(texels)
            }
        }

        mutating func endFrame() {
            switch used {
            case .thisFrame: used = .lastFrame
            case .idle, .lastFrame: used = .idle
            }
            occupancy?.endFrame()
        }
    }

    /// Reusable `(px + 2) × (px + 2)` bordered icon slot handle with monotonic page eviction generation
    /// (`atlas.rs` `put_bordered` / `write_bordered`).
    internal struct BorderedSlot: Hashable, Sendable {
        var page: UInt16
        /// Shelf allocation origin `(ax, ay)` of the outer `(px + 2) × (px + 2)` bordered tile.
        var x: Int
        var y: Int
        /// Outer bordered side `px + 2`.
        var side: Int
        /// Monotonic page eviction generation at allocation time.
        var pageGen: UInt64
        var pageWidth: Int
        var pageHeight: Int

        func makeEntry(px: Int) -> Entry {
            let innerX = x + 1
            let innerY = y + 1
            let invW = 1.0 / Float(max(1, pageWidth))
            let invH = 1.0 / Float(max(1, pageHeight))
            let uv = SIMD4<Float>(
                Float(innerX) * invW,
                Float(innerY) * invH,
                Float(innerX + px) * invW,
                Float(innerY + px) * invH
            )
            return Entry(
                uv: uv,
                pixelSize: SIMD2<Int>(px, px),
                bearingPx: .zero,
                page: page,
                pixelOrigin: SIMD2<Int>(innerX, innerY)
            )
        }
    }

    private struct AtlasPageState {
        var atlas: R8Atlas
        var dirty: (Int, Int)?
        var shelf: ShelfState
        /// Monotonic eviction generation for this page, so reusable animated slots detect resets.
        var epoch: UInt64

        init(width: Int, height: Int, age: UInt64, epoch: UInt64) {
            // Grown lazily in power-of-two row steps starting at 256 KiB in `ensureBackingLocked` (`42b39e4c1`).
            self.atlas = R8Atlas(width: width, height: 0, texels: [])
            self.dirty = nil
            self.shelf = ShelfState(width: width, height: height, age: age)
            self.epoch = epoch
        }
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    private struct GlyphKey: Hashable {
        var fontHash: CFHashCode
        var glyphID: CGGlyph
        var sizePx10: Int
        var subpixelBin: UInt8
        var subpixelYBin: UInt8
        var smoothing: FontSmoothing
        var inkBucket: UInt8
        var displayProfileBits: UInt16 = 0
        var subpixelMode: UInt8 = 0
        var lcdFilterMode: UInt8 = 0
        var geometryHash: UInt32 = 0
        var allowFontSmoothing: Bool = true
        var pipelineFlags: UInt8 = 0
        var smoothingLevel: UInt8 = UInt8(AppleFontSmoothingPreference.defaultLevel)
    }

    #endif

    private enum ColorGlyphKey: Hashable {
        case coreText(fontHash: UInt, glyphID: UInt16, sizePx10: Int)
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        case desktop(DesktopMaskKey, width: Int, height: Int)
        #endif
    }

    private enum PortableGlyphKey: Hashable {
        #if os(Windows)
        case windowsMask(sourcePage: UInt16, tile: SIMD4<Int32>, bucket: UInt8, lcd: Bool,
                         displayProfileBits: UInt16, gammaQ: UInt16, contrastQ: UInt16)
        #endif
        case bitmap(scalar: UInt32, sizePx10: Int, bold: Bool, italic: Bool, smoothing: FontSmoothing)
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        case desktop(DesktopMaskKey)
        #endif
    }

    private struct IconKey: Hashable {
        var icon: IconCacheKey
        var pixelSize: Int
        var drawnSixtyFourths: UInt8 = 0
        var mirrored: Bool = false
        var strokeScaleQ: UInt16 = SVGStrokeScale.defaultQ
    }

    private let lock = NSLock()
    #if canImport(CoreText) && canImport(CoreGraphics)
    private lazy var classicGlyphs = AppleClassicGlyph()
    #endif
    private let outlineLock = NSLock()
    // Created under outlineLock, so classic text does not allocate an outline texture row.
    private var outlineStorage: TextOutlineStorage?
    private var outlines: TextOutlineStorage {
        if let outlineStorage { return outlineStorage }
        let storage = TextOutlineStorage()
        outlineStorage = storage
        return storage
    }
    private var fillStats = TextOutlineFillStats()
    internal var outlineFillStats: TextOutlineFillStats { lock.withLock { fillStats } }
    private weak var cpuMaskPool: CpuBootPool?

    internal func fillMasks(on pool: CpuBootPool?) {
        lock.withLock {
            cpuMaskPool = pool
            outlineLock.withLock {
                if pool != nil {
                    outlines.store.setSupport(.masksOnly)
                } else if outlineStorage?.store.support == .masksOnly {
                    outlineStorage?.store.setSupport(.drawn)
                }
            }
        }
    }

    internal func withOutlineStore<R>(_ body: (OutlineStore) -> R) -> R {
        outlineLock.withLock { body(outlines.store) }
    }

    /// Observe an existing store without allocating outline storage for classic text.
    internal var residentOutlineGeneration: UInt64 {
        outlineLock.withLock { outlineStorage?.store.generation ?? 0 }
    }

    internal var usedOutlineBytes: UInt64 {
        outlineLock.withLock { UInt64(outlineStorage?.store.usedLen ?? 0) * 16 }
    }

    var canDrawOutlines: Bool {
        outlineLock.withLock { outlineStorage?.store.support.drawsOutlines ?? true }
    }

    internal var hasOutlineRecords: Bool {
        outlineLock.withLock { outlineStorage?.store.hasRecords == true }
    }

    private var _displayContext: ResolvedTextContext = .headlessDefault
    private var _respectUserFontSmoothing: Bool = true

    internal var displayContext: ResolvedTextContext {
        lock.withLock { _displayContext }
    }

    internal var displayProfile: ResolvedTextDisplayProfile {
        lock.withLock { _displayContext.profile }
    }

    internal var respectUserFontSmoothing: Bool {
        get { lock.withLock { _respectUserFontSmoothing } }
        set { lock.withLock { _respectUserFontSmoothing = newValue } }
    }

    internal func setDisplayContext(_ context: ResolvedTextContext) {
        lock.withLock { _displayContext = context }
    }

    private var explicitPipeline: (mode: FontSmoothing, stages: ApplePipeline)?
    fileprivate func setPipelineOverride(_ stages: ApplePipeline?, for mode: FontSmoothing) {
        lock.withLock { explicitPipeline = stages.map { (mode, $0) } }
    }
    fileprivate func pipelineOverride(for mode: FontSmoothing) -> ApplePipeline? {
        lock.withLock { explicitPipeline?.mode == mode ? explicitPipeline?.stages : nil }
    }

    internal func effectivePipeline(for mode: FontSmoothing) -> ApplePipeline {
        let (respect, level, chosen) = lock.withLock {
            (_respectUserFontSmoothing, _displayContext.profile.appleFontSmoothingLevel, explicitPipeline)
        }
        if let chosen, chosen.mode == mode { return chosen.stages }
        guard respect else { return mode.pipeline(smoothingAllowedByUser: true) }
        if let level { return mode.pipeline(smoothingAllowedByUser: level > 0) }
        return mode.pipeline
    }

    /// Non-`.on` modes never read the host `AppleFontSmoothing` level (upstream e1394b86f).
    internal func effectiveSmoothingLevel(for mode: FontSmoothing = .on) -> Int {
        let (respect, level) = lock.withLock { (_respectUserFontSmoothing, _displayContext.profile.appleFontSmoothingLevel) }
        guard respect else { return AppleFontSmoothingPreference.defaultLevel }
        if let level { return level }
        return mode.honoursUserSmoothing ? AppleFontSmoothingPreference.currentLevel() : AppleFontSmoothingPreference.defaultLevel
    }

    private var pageZero: R8Atlas
    /// Materializes a full `targetWidth × targetHeight` `R8Atlas` for GPU texture upload / callers expecting full height.
    private func fullPageAtlasLocked(_ page: Int) -> R8Atlas {
        if denseMaskPageLocked(page) == nil {
            let sparse = sparseMasks.pages[page]
            if page == 0 && !sparse.hasMasks && !page0Shelf.nonEmpty { return pageZero }
            let snapshot = sparse.snapshot(width: targetWidth, height: targetHeight)
            return R8Atlas(width: targetWidth, height: targetHeight, source: snapshot)
        }
        let raw = (page == 0) ? pageZero : overflowPages[page - 1].atlas
        if raw.width == targetWidth && raw.height == targetHeight && raw.texels.count == targetWidth * targetHeight {
            return raw
        }
        var padded = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let copyLen = min(padded.count, raw.texels.count)
        if copyLen > 0 {
            padded.replaceSubrange(0..<copyLen, with: raw.texels[0..<copyLen])
        }
        return R8Atlas(width: targetWidth, height: targetHeight, texels: padded)
    }

    public var atlas: R8Atlas {
        lock.withLock { maskPagePlanLocked(0)?.cpuAtlas() ?? fullPageAtlasLocked(0) }
    }
    /// Cache entries depend on the most recent recycle among the shelves their glyphs sample.
    internal func pageSignature(usedPages: UInt8) -> (size: SIMD2<Int>, epoch: UInt64) {
        lock.withLock {
            var epoch = outlineResetEpoch
            for (page, reset) in maskPageEpochs where usedPages & (1 << page) != 0 {
                epoch = max(epoch, reset)
            }
            let sz = backingAllocated || page0Shelf.nonEmpty ? SIMD2(targetWidth, targetHeight) : SIMD2(pageZero.width, pageZero.height)
            return (sz, epoch)
        }
    }

    internal var pagePixelSize: SIMD2<Int> { SIMD2(targetWidth, targetHeight) }

    // The CPU boot painter or an attached GPU may reserve masks for a later fill.
    private var rendererDefersOutlineMasks = false
    private var deferOutlineMasks: Bool { rendererDefersOutlineMasks || cpuMaskPool != nil }
    internal var defersOutlineMasks: Bool {
        get { lock.withLock { rendererDefersOutlineMasks } }
        set { lock.withLock { rendererDefersOutlineMasks = newValue } }
    }
    private var lcdOutlineMasks: [TextOutlineMaskKey: Entry] = [:]
    private var lcdGroupMasks: [TextOutlineGroupMaskKey: Entry] = [:]
    private var outlineMaskFills: [QueuedOutlineFill] = []
    private var hasBGRFills = false
    private var outlineEpoch = OutlineEpochState.empty
    var currentOutlineEpoch: OutlineEpochState { lock.withLock { outlineEpoch } }

    public var hasGPUMasks: Bool {
        lock.withLock { sparseMasks.pages.contains { $0.hasSettledMasks } }
    }

    public func hasGPUMasks(onPage page: Int) -> Bool {
        lock.withLock { sparseMasks.pages.indices.contains(page) && sparseMasks.pages[page].hasSettledMasks }
    }
    private var savedMaskPlan: (generation: UInt64, plan: OutlineMaskPlan)?
    private var savedPagePlans: (generation: UInt64, plans: [OutlineMaskPlan?])?
    private var baseGeneration: UInt64 = 1
    private var outlineResetEpoch: UInt64 = 0
    private var maskPageEpochs: [Int: UInt64] = [:]

    public private(set) var generation: UInt64 = 1
    private struct PageChange {
        var revision: UInt64 = 1
        var rawRevision: UInt64 = 1
        var patch: GlyphAtlasPatch?
        var rawPatch: GlyphAtlasPatch?
        var published = false
        var rawPublished = false
        var hasDeferredMasks = false

        mutating func write(_ rect: SIMD4<Int>, generation: UInt64, raw: Bool) {
            if !raw { hasDeferredMasks = true }
            if published || patch == nil {
                patch = GlyphAtlasPatch(fromRevision: revision, edges: rect)
                published = false
            } else {
                patch?.include(rect)
            }
            revision = generation
            if raw {
                if rawPublished || rawPatch == nil {
                    rawPatch = GlyphAtlasPatch(fromRevision: rawRevision, edges: rect)
                    rawPublished = false
                } else {
                    rawPatch?.include(rect)
                }
                rawRevision = generation
            }
        }
    }
    private var pageChanges: [Int: PageChange] = [:]

    /// The base bitmap changes separately from masks queued for a GPU fill.
    internal func rawGlyphRevisionLocked(page: Int) -> UInt64 {
        pageChanges[page]?.rawRevision ?? 1
    }

    private var combinedSnapshot: (generation: UInt64, atlas: R8Atlas)?
    public let maxCachedEntries: Int
    public let maxColorGlyphBytes: Int
    public let maxAtlasDimension: Int = 4096
    private let targetWidth: Int
    private let targetHeight: Int
    private var backingAllocated: Bool = false
    private var page0Shelf: ShelfState
    private var page0Dirty: (Int, Int)? = nil
    private var page0Gen: UInt64 = GlyphPageEpoch.next()
    /// Monotonic counter incremented each time the renderer consumes dirty atlas rows
    /// (`rowsUploaded`), so double-buffered animated slots detect missed drawables per slot
    /// without horizontal shelf aliasing.
    private var uploadGen: UInt64 = 0
    private var overflowPages: [AtlasPageState] = []
    private var clock: UInt64 = 1
    /// Page additions and physical shelf evictions invalidate only their own coordinates.
    private var pageClock: UInt64 = 0
    private var lcdShelves = FontSmoothing.platformDefault.isLCD
    private var steadyPages: Int { lcdShelves ? Self.maxSteadyPagesLCD : Self.maxSteadyPages }

    internal func setLCD(_ enabled: Bool) {
        lock.withLock { lcdShelves = enabled }
    }

    private var resetsCount: UInt64 = 0
    private var missesCount: UInt64 = 0
    private var frameCapacityMiss = false
    private var rasterizedCount: UInt64 = 0
    private var accessCounter: UInt64 = 0

    private enum CachedGlyphKey {
        case portable(PortableGlyphKey)
        case icon(IconKey)
        case color(ColorGlyphKey)
        #if canImport(CoreText) && canImport(CoreGraphics)
        case glyph(GlyphKey)
        #endif
    }

    // Capture a small batch of oldest entries when the shared LRU limit is reached.
    // Reading a cached glyph only changes its timestamp, so it cannot add an older candidate.
    private var evictionCandidates: [(key: CachedGlyphKey, lastUsed: UInt64)] = []
    private var lastEvictionScan: UInt64 = 0
    #if canImport(CoreText) && canImport(CoreGraphics)
    private var glyphCache: [GlyphKey: (entry: Entry, lastUsed: UInt64, lastFrame: UInt64)] = [:]
    #endif
    private var colorGlyphCache: [ColorGlyphKey: (entry: ColorGlyphEntry, lastUsed: UInt64, lastFrame: UInt64)] = [:]
    private var colorGlyphByIndex: [UInt32: ColorGlyphEntry] = [:]
    private var colorRetirementEpoch: UInt64 = 0
    private var colorGlyphBytes: Int = 0 {
        didSet {
            if colorGlyphBytes < oldValue { colorRetirementEpoch &+= 1 }
            colorGlyphLease.set(Int64(colorGlyphBytes))
        }
    }
    private var replayedColors: Set<UInt32> = []
    private var nextColorGlyphIndex: UInt32 = 1
    private var portableGlyphCache: [PortableGlyphKey: (entry: Entry, lastUsed: UInt64, lastFrame: UInt64)] = [:]
    private var iconCache: [IconKey: (entry: Entry, lastUsed: UInt64, lastFrame: UInt64, stable: MaskCache.StableKey)] = [:]
    private var frameSequence: UInt64 = 0
    private let sparseMasks = SparseGlyphStorage()
    #if os(Windows)
    private struct LastWindowsMask {
        let sourcePage: UInt16
        let tile: SIMD4<Int32>
        let bucket: UInt8
        let lcd: Bool
        let profileKey: SIMD3<UInt16>
        let entry: Entry
    }
    private var lastWindowsMask: LastWindowsMask?
    #endif
    #if os(WASI) && canImport(CRuneDesktopText)
    private var lastBrowserMask: (source: BrowserGlyphMask, rgb: UInt32, entry: Entry)?
    private var lastBrowserGeometry: (source: BrowserGlyphMask, white: [UInt8])?
    private var browserCoverage = Array(repeating: BrowserCoverageShelf(), count: GlyphAtlas.maxOverflowPages)
    #endif

    /// Initializes the atlas with lazy CPU pixel backing (`#830`: keeps a 1-byte 1x1 stub until the first mask is placed).
    public convenience init(width: Int = GlyphAtlas.atlasSize, height: Int = GlyphAtlas.atlasSize, maxCachedEntries: Int = 4096) {
        self.init(
            width: width,
            height: height,
            maxCachedEntries: maxCachedEntries,
            colorGlyphBudget: GlyphAtlas.colorGlyphBudgetBytes
        )
    }

    /// Initializes the atlas with an explicit color-glyph CPU memory budget (`#807`, default 8 MiB).
    public init(
        width: Int = GlyphAtlas.atlasSize,
        height: Int = GlyphAtlas.atlasSize,
        maxCachedEntries: Int = 4096,
        colorGlyphBudget: Int
    ) {
        let w = max(1, width)
        let h = max(1, height)
        // A renderer can present frames from several runtimes. The same local
        // write count on unrelated atlases does not imply the same pixels.
        let revision = ImageAtlasRevisionSeed.allocate()
        self.generation = revision
        self.baseGeneration = revision
        self.pageChanges[0] = PageChange(revision: revision, rawRevision: revision)
        self.targetWidth = w
        self.targetHeight = h
        self.pageZero = R8Atlas(width: 1, height: 1)
        self.page0Shelf = ShelfState(width: w, height: h, age: 1)
        self.maxCachedEntries = max(1, maxCachedEntries)
        self.maxColorGlyphBytes = max(0, colorGlyphBudget)
    }

    /// Number of allocated shelf pages (at least 1, matching `atlas.rs:248`).
    public var pageCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return 1 + overflowPages.count
    }

    /// CPU rows for a page. A GPU-only page has no dense storage. Use
    /// `readPageAlpha` for packed bitmap masks or `atlases` for all deferred fills.
    public func pageData(_ page: Int) -> [UInt8]? {
        lock.lock()
        defer { lock.unlock() }
        guard page >= 0 && page <= overflowPages.count else { return nil }
        if sparseMasks.backing == .gpu { return denseMaskPageLocked(page)?.texels ?? [] }
        if let plan = maskPagePlanLocked(page) { return plan.cpuAtlas().texels }
        if page == 0 {
            return backingAllocated ? pageZero.texels : []
        }
        guard page >= 1 && page <= overflowPages.count else { return nil }
        return overflowPages[page - 1].atlas.texels
    }

    private var publishedPages: PageSnapshot?

    internal struct PageSnapshot {
        let baseUsedRows: Int
        let pageRows: [GlyphPageRows]
        let bases: [R8Atlas]
        let fills: [OutlineMaskPlan?]
        let revisions: [UInt64]
        let rawRevisions: [UInt64]
        let patches: [GlyphAtlasPatch?]
        let rawPatches: [GlyphAtlasPatch?]
        let generation: UInt64
        let pageEpochs: [UInt64]
        let overwriteEpochs: [UInt64]
        let globalClock: UInt64
    }

    /// Page-local CPU rasters. Vertically stacked snapshots remain available via compositedAtlas().
    public var atlases: [R8Atlas] {
        lock.withLock {
            let bases = (0...overflowPages.count).map { fullPageAtlasLocked($0) }
            let plans = maskPagePlansLocked(bases: bases)
            guard !plans.isEmpty else { return bases }
            return bases.enumerated().map { index, base in plans[index]?.cpuAtlas() ?? base }
        }
    }

    internal func framePages() -> PageSnapshot {
        lock.withLock {
            #if DEBUG && !os(WASI)
            if let recorder = fillRecorder { recordFillsLocked(pendingFillsLocked(), to: recorder) }
            #endif
            if !outlineMaskFills.isEmpty, let cpuMaskPool {
                fillQueuedMasksLocked(on: cpuMaskPool)
            } else {
                flushCPUOnlyFillsLocked()
            }
            if let publishedPages, publishedPages.generation == generation,
               publishedPages.globalClock == clock &- pageClock,
               publishedPages.pageEpochs.count == 1 + overflowPages.count { return publishedPages }
            let bases = (0...overflowPages.count).map { fullPageAtlasLocked($0) }
            var revisions: [UInt64] = [], rawRevisions: [UInt64] = [], patches: [GlyphAtlasPatch?] = []
            var rawPatches: [GlyphAtlasPatch?] = []
            for i in bases.indices {
                var change = pageChanges[i] ?? PageChange()
                revisions.append(change.revision)
                rawRevisions.append(change.rawRevision)
                patches.append(change.patch)
                rawPatches.append(change.rawPatch)
                if !change.published || !change.rawPublished {
                    change.published = true
                    change.rawPublished = true
                    pageChanges[i] = change
                }
            }
            // A recycled shelf keeps its old texels. Only a fresh page guarantees a zero tail.
            let pageRows = bases.indices.map { page in
                GlyphPageRows(shelf: shelfLocked(page).usedRows()?.1 ?? 0,
                              external: sparseMasks.pages[page].externalRows,
                              pending: dirtyRowsLocked(page)?.1 ?? 0)
            }
            let baseUsedRows = maskPageEpochs[0] == nil ? pageRows[0].required : targetHeight
            let snapshot = PageSnapshot(baseUsedRows: baseUsedRows, pageRows: pageRows, bases: bases, fills: maskPagePlansLocked(bases: bases),
                                revisions: revisions, rawRevisions: rawRevisions, patches: patches, rawPatches: rawPatches, generation: generation,
                                pageEpochs: bases.indices.map { pageGenLocked(UInt16($0)) },
                                overwriteEpochs: bases.indices.map { sparseMasks.pages[$0].overwriteEpoch },
                                globalClock: clock &- pageClock)
            clearPendingFillsLocked()
            publishedPages = snapshot
            return snapshot
        }
    }

    /// Explicit drains consume only unsubmitted reservations. Moving a complete
    /// window back to the CPU also restores previously submitted GPU masks.
    internal func materializePendingMasks(on pool: CpuBootPool?, threads: Int) -> CpuBoot.FillReport {
        lock.withLock {
            let pages = takeFillsLocked(onCPU: true)
            guard !pages.isEmpty else { return .init() }
            var jobs: [QueuedOutlineFill] = []
            jobs.reserveCapacity(pages.reduce(0) { $0 + $1.fills.count })
            for (page, fills) in pages {
                for var job in fills {
                    job.rect.y += UInt32(page * targetHeight)
                    jobs.append(job)
                }
            }
            let report = rasterizeMasksLocked(jobs, on: pool, threads: threads)
            hasBGRFills = outlineMaskFills.contains { $0.fill.isLCDBGR }
            syncMaskGaugeLocked()
            return report
        }
    }

    private func fillQueuedMasksLocked(on pool: CpuBootPool) {
        guard rasterizeMasksLocked(outlineMaskFills, on: pool, threads: pool.threads).masks > 0 else { return }
        clearPendingFillsLocked()
        for sparse in sparseMasks.pages { sparse.fillReceipt = nil }
        hasBGRFills = false
        outlineMaskFills.removeAll(keepingCapacity: true)
        syncMaskGaugeLocked()
    }

    /// Publishes CPU-painted rows to the next GPU upload. The CPU job receives
    /// page-local coordinates, while the gutter and receipt use the original page.
    private func rasterizeMasksLocked(
        _ jobs: [QueuedOutlineFill], on pool: CpuBootPool?, threads: Int
    ) -> CpuBoot.FillReport {
        let start = RuneExecutionContext.uptimeNanoseconds
        let pageJobs = jobs.map { item in
            var job = item
            job.rect.y %= UInt32(targetHeight)
            return job
        }
        let filled = withOutlineStore { store in
            if let pool { return pool.fillRetainedMasks(pageJobs, store: store) }
            let batch = CpuBootMaskBatch(pageJobs)
            let exec = CpuBootSpawnExec(min(max(1, threads), batch.requestedThreads))
            exec.run { batch.work(store, using: OutlineF8.self) }
            return batch
        }
        guard filled.isReady else { return .init() }
        let covered = RuneExecutionContext.uptimeNanoseconds
        generation &+= 1
        baseGeneration = generation
        savedMaskPlan = nil
        savedPagePlans = nil
        publishedPages = nil
        combinedSnapshot = nil
        for (job, bytes) in zip(jobs, filled.masks) {
            let r = job.rect
            let page = Int(r.y) / targetHeight
            let x = Int(r.x), y = Int(r.y) % targetHeight, w = Int(r.z), h = Int(r.w)
            writeMaskLocked(page, x: x, y: y, w: w, h: h, bitmap: bytes)
            sparseMasks.pages[page].didWrite()
            pageChanges[page, default: PageChange()].write(
                SIMD4(x - 1, y - 1, x + w + 1, y + h + 1), generation: generation, raw: true)
        }
        let report = CpuBoot.FillReport(
            threads: min(filled.requestedThreads, pool?.threads ?? CpuBootSpawnExec(threads).threads),
            masks: jobs.count, texels: filled.texels, coverNs: covered - start,
            copyNs: RuneExecutionContext.uptimeNanoseconds - covered
        )
        fillStats.masks &+= UInt64(report.masks)
        fillStats.texels &+= report.texels
        fillStats.coverNs &+= report.coverNs
        fillStats.copyNs &+= report.copyNs
        return report
    }

    /// Returns a single `R8Atlas` containing all active pages stacked vertically (`width x (height * pageCount)`).
    /// When only page 0 exists, returns `atlas` directly with zero copy.
    public func compositedAtlas() -> R8Atlas {
        lock.withLock { maskPlanLocked()?.cpuAtlas() ?? compositedBaseLocked() }
    }

    private func maskPlanLocked(base: R8Atlas? = nil) -> OutlineMaskPlan? {
        guard !outlineMaskFills.isEmpty else { return nil }
        if let cached = savedMaskPlan, cached.generation == generation { return cached.plan }
        guard let curves = withOutlineStore({ $0.snapshot() }) else { return nil }
        let single = overflowPages.isEmpty
        let plan = OutlineMaskPlan(base: base ?? compositedBaseLocked(), curves: curves,
                                   fills: outlineMaskFills, baseGeneration: single ? rawGlyphRevisionLocked(page: 0) : baseGeneration,
                                   epoch: single ? maskEpochLocked(page: 0) : resetsCount,
                                   receipt: single ? sparseMasks.pages[0].receiptForCurrentFills() : .init())
        savedMaskPlan = (generation, plan)
        return plan
    }

    private func maskPagePlanLocked(_ page: Int) -> OutlineMaskPlan? {
        guard !outlineMaskFills.isEmpty else { return nil }
        if overflowPages.isEmpty { return maskPlanLocked(base: fullPageAtlasLocked(0)) }
        let plans = maskPagePlansLocked(bases: (0...overflowPages.count).map { fullPageAtlasLocked($0) })
        return plans.indices.contains(page) ? plans[page] : nil
    }

    private func maskPagePlansLocked(bases: [R8Atlas]) -> [OutlineMaskPlan?] {
        guard !outlineMaskFills.isEmpty else { return [] }
        if bases.count == 1 { return [maskPlanLocked(base: bases[0])] }
        if let saved = savedPagePlans, saved.generation == generation { return saved.plans }
        guard let curves = withOutlineStore({ $0.snapshot() }) else { return [] }
        var perPage = Array(repeating: [QueuedOutlineFill](), count: bases.count)
        for var item in outlineMaskFills {
            let page = Int(item.rect.y) / targetHeight
            item.rect.y -= UInt32(page * targetHeight)
            perPage[page].append(item)
        }
        let plans: [OutlineMaskPlan?] = bases.indices.map { page in
            guard !perPage[page].isEmpty else { return nil }
            return OutlineMaskPlan(base: bases[page], curves: curves, fills: perPage[page],
                                   baseGeneration: rawGlyphRevisionLocked(page: page), epoch: maskEpochLocked(page: page),
                                   receipt: sparseMasks.pages[page].receiptForCurrentFills())
        }
        savedPagePlans = (generation, plans)
        return plans
    }

    private func maskEpochLocked(page: Int) -> UInt64 {
        max(outlineResetEpoch, maskPageEpochs[page] ?? 0)
    }

    private func compositedBaseLocked() -> R8Atlas {
        if overflowPages.isEmpty {
            return fullPageAtlasLocked(0)
        }
        if let combinedSnapshot, combinedSnapshot.generation == generation {
            return combinedSnapshot.atlas
        }
        let total = 1 + overflowPages.count
        let pageW = max(1, targetWidth)
        let pageH = max(1, targetHeight)
        let pageBytes = pageW * pageH
        var combined = [UInt8](repeating: 0, count: pageBytes * total)
        for page in 0..<total {
            let base = page * pageBytes
            if let raw = denseMaskPageLocked(page) {
                let count = min(pageBytes, raw.texelCount)
                combined.replaceSubrange(base..<(base + count), with: raw.texels.prefix(count))
            } else if sparseMasks.pages[page].hasMasks {
                let snapshot = sparseMasks.pages[page].snapshot(width: pageW, height: pageH)
                combined.replaceSubrange(base..<(base + pageBytes), with: snapshot.makeTexels())
            }
        }
        let result = R8Atlas(width: pageW, height: pageH * total, texels: combined)
        combinedSnapshot = (generation, result)
        return result
    }

    /// Dirty row range `[y0, y1)` for a page since the last upload/reset (`atlas.rs:205`).
    public func dirtyRows(_ page: Int) -> (Int, Int)? {
        lock.lock()
        defer { lock.unlock() }
        if page == 0 { return page0Dirty }
        guard page >= 1 && page <= overflowPages.count else { return nil }
        return overflowPages[page - 1].dirty
    }

    /// Changes when a page is added or recycled, invalidating cached placements.
    internal var placementClock: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return clock
    }

    /// Global structural changes, excluding local shelf reuse and appended pages.
    public var globalClock: UInt64 { lock.withLock { clock &- pageClock } }

    /// One generation per physical slot. Unallocated pages have generation zero.
    public func pageGens() -> [UInt64] {
        lock.withLock { (0..<Self.maxOverflowPages).map { pageGenLocked(UInt16($0)) } }
    }

    internal func emissionEpochs(globalOnly: Bool) -> (pages: UInt64, colors: UInt64) {
        lock.withLock { (globalOnly ? clock &- pageClock : clock, colorRetirementEpoch) }
    }

    /// Frame-local lookup for a motion recording. Desktop text packs a
    /// whole run in one tile and crops each grapheme to its covered rows.
    /// A quarter-pixel shift can hide or reveal a row of faint edge pixels.
    /// Match those columns to the resting tile so the recorder measures
    /// translation independently of that change in the crop.
    struct GlideProbe {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        fileprivate var resting: [SIMD3<Int>: Entry] = [:]
        fileprivate var count = -1
        #endif
    }

    func motionCrop(_ glyph: PositionedGlyph, probe: inout GlideProbe) -> SIMD2<Float> {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        guard glyph.maskSlot != 0, glyph.maskShiftY != 0 else { return .zero }
        let slot = glyph.maskSlot
        let origin = SIMD3(Int(slot & 0xffff), Int((slot >> 16) & 0xffff), Int(glyph.atlasPage))
        if probe.resting[origin] == nil {
            lock.withLock {
                guard probe.count != portableGlyphCache.count else { return }
                probe.count = portableGlyphCache.count
                for case (.desktop(var key), let cached) in portableGlyphCache where key.phase.y != 0 {
                    key.phase.y = 0
                    let entry = cached.entry
                    // The shifted run can add one trailing row to its last
                    // tile to sample the lower bilinear neighbor.
                    guard let rest = portableGlyphCache[.desktop(key)]?.entry,
                          rest.pixelSize.x == entry.pixelSize.x,
                          (0...1).contains(entry.pixelSize.y - rest.pixelSize.y) else { continue }
                    probe.resting[SIMD3(entry.pixelOrigin.x, entry.pixelOrigin.y, Int(entry.page))] = rest
                }
            }
        }
        guard let rest = probe.resting[origin] else { return .zero }
        let uv = glyph.uv * SIMD4(Float(targetWidth), Float(targetHeight), Float(targetWidth), Float(targetHeight))
        let left = Int(uv.x.rounded()) - origin.x, right = Int(uv.z.rounded()) - origin.x
        guard left >= 0, right <= rest.pixelSize.x, left < right,
              let rows = desktopCoveredRows(of: rest, columns: left..<right) else { return .zero }
        return SIMD2(Float(origin.y + rows.lowerBound) - uv.y.rounded(),
                     Float(origin.y + rows.upperBound) - uv.w.rounded())
        #else
        return .zero
        #endif
    }

    /// Glyph placement histories are bounded by the resident atlas entries.
    /// No second table is needed to retire a phase with an evicted page.
    internal func glyphShifts() -> [SIMD3<UInt32>: Float] {
        lock.withLock {
            var shifts: [SIMD3<UInt32>: Float] = [:]
            func insert(_ entry: Entry, _ phase: Int) {
                guard phase > 0 else { return }
                let x = Float(entry.pixelOrigin.x), y = Float(entry.pixelOrigin.y), page = Float(entry.page)
                shifts[SIMD3(x.bitPattern, y.bitPattern, page.bitPattern)] = Float(phase) / Float(Self.glidePhases)
            }
            #if canImport(CoreText) && canImport(CoreGraphics)
            for (key, cached) in glyphCache where key.subpixelYBin != 0 && key.smoothing.isOutlineMode {
                insert(cached.entry, Int(key.subpixelYBin))
            }
            #elseif canImport(CRuneDesktopText)
            for (key, cached) in portableGlyphCache {
                if case .desktop(let mask) = key { insert(cached.entry, mask.phase.y) }
            }
            #endif
            return shifts
        }
    }

    /// Pins the pages of a previously emitted layout before any new mask can recycle them.
    internal func retainPages(_ pages: Set<UInt16>, since resets: UInt64?) -> Bool {
        retainPages(pages, since: resets, glyphs: [])
    }

    /// A reset counter recorded per page lets us validate any older draw
    /// directly, including one skipped by a prior frame's viewport.
    private func intactLocked(_ pages: Set<UInt16>, since generation: UInt64) -> Bool {
        guard generation <= resetsCount, generation >= outlineResetEpoch else { return false }
        for page in pages {
            let index = Int(page)
            guard index <= overflowPages.count, maskEpochLocked(page: index) <= generation else { return false }
        }
        return true
    }

    internal func pagesAreIntact(_ pages: Set<UInt16>, since generation: UInt64) -> Bool {
        lock.withLock { intactLocked(pages, since: generation) }
    }

    internal func retainPages(_ pages: Set<UInt16>, since resets: UInt64?, glyphs: [PositionedGlyph]) -> Bool {
        lock.withLock {
            guard let resets, intactLocked(pages, since: resets) else { return false }
            for page in pages { touchLocked(page: page, texels: 0) }
            for glyph in glyphs where glyph.colorGlyphIndex == nil && pages.contains(glyph.atlasPage) {
                touchGlyphLocked(glyph, area: nil)
            }
            return true
        }
    }

    private func validPagesLocked(_ pages: UInt8, since generation: UInt64) -> UInt8 {
        guard generation <= resetsCount, generation >= outlineResetEpoch else { return 0 }
        var valid = pages
        for page in 0..<Self.maxOverflowPages where pages & (1 << page) != 0 {
            if page > overflowPages.count || maskEpochLocked(page: page) > generation {
                valid &= ~(1 << page)
            }
        }
        return valid
    }

    /// Keep the other phase variants warm when an independent shelf was recycled.
    internal func retainSurvivingPages(_ pages: UInt8, since generation: UInt64) -> UInt8 {
        lock.withLock {
            let valid = validPagesLocked(pages, since: generation)
            for page in 0..<Self.maxOverflowPages where valid & (1 << page) != 0 {
                touchLocked(page: UInt16(page), texels: 0)
            }
            return valid
        }
    }

    /// Pin cached phase variants only if every shelf they reference predates the receipt.
    internal func retainGlyphPlacements(_ pages: UInt8, since generation: UInt64) -> Bool {
        lock.withLock {
            guard generation >= outlineResetEpoch, generation <= resetsCount,
                  pages == validPagesLocked(pages, since: generation) else { return false }
            for page in 0..<Self.maxOverflowPages where pages & (1 << page) != 0 {
                touchLocked(page: UInt16(page), texels: 0)
            }
            return true
        }
    }

    struct ReplayEpoch: Equatable {
        let resets: UInt64
        let global: UInt64
        let colors: UInt64
    }

    var replayEpoch: ReplayEpoch {
        lock.withLock {
            ReplayEpoch(resets: resetsCount, global: clock &- pageClock, colors: colorRetirementEpoch)
        }
    }

    /// Bits 0...7 identify individual mask pages. Color and unpaged
    /// placements use separate witnesses, independent of shelf reuse.
    func retiredReplayPages(since stamp: ReplayEpoch) -> UInt16 {
        lock.withLock {
            var mask: UInt16 = stamp.colors == colorRetirementEpoch ? 0 : 1 << 8
            if stamp.global != clock &- pageClock { mask |= 0x2ff }
            else if stamp.resets != resetsCount {
                mask |= UInt16(~validPagesLocked(.max, since: stamp.resets))
            }
            return mask
        }
    }

    /// Page zero stays resident. Retain secondary pages for a full frame
    /// after their most recent use, including replay and explicit frame pins.
    public func gpuPageEvictable(_ page: Int) -> Bool {
        lock.withLock { page > 0 && (page > overflowPages.count || shelfLocked(page).used == .idle) }
    }

    internal func liveMaskTexels(on page: Int) -> UInt32 {
        lock.withLock { (0...overflowPages.count).contains(page) ? shelfLocked(page).liveTexels : 0 }
    }

    internal func touchMask(_ entry: Entry) {
        lock.withLock { touchMaskLocked(entry) }
    }

    internal func touchMask(_ slot: BorderedSlot) {
        lock.withLock {
            guard pageGenLocked(slot.page) == slot.pageGen else { return }
            touchLocked(page: slot.page, texels: UInt32(slot.side * slot.side), origin: SIMD2(slot.x, slot.y))
        }
    }

    internal func touchMask(_ glyph: PositionedGlyph, area: UInt32) {
        lock.withLock { touchGlyphLocked(glyph, area: area) }
    }

    private func touchGlyphLocked(_ glyph: PositionedGlyph, area: UInt32?) {
        let page = glyph.atlasPage, uv = glyph.uv
        if glyph.maskSlot != 0 {
            let slot = glyph.maskSlot
            touchLocked(page: page, texels: UInt32(slot >> 32),
                        origin: SIMD2(Int(slot & 0xffff), Int((slot >> 16) & 0xffff)))
            return
        }
        guard uv.x > 0, uv.y > 0, uv.z > uv.x, uv.w > uv.y, uv.z <= 1, uv.w <= 1 else { return }
        let x = Int((uv.x * Float(targetWidth)).rounded())
        let y = Int((uv.y * Float(targetHeight)).rounded())
        let texels = area ?? UInt32(clamping:
            Int(((uv.z - uv.x) * Float(targetWidth)).rounded()) *
            Int(((uv.w - uv.y) * Float(targetHeight)).rounded()))
        touchLocked(page: page, texels: texels, origin: SIMD2(x, y))
    }

    private func touchMaskLocked(_ entry: Entry) {
        touchLocked(page: entry.page, texels: UInt32(clamping: entry.pixelSize.x * entry.pixelSize.y),
                    origin: entry.pixelOrigin)
    }

    /// Number of shelf page resets since creation (`atlas.rs:258`).
    public var resets: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return resetsCount
    }

    /// Wrapping count of otherwise valid placements denied because every
    /// page was in use. Unlike page resets, a miss leaves earlier quads valid.
    public var missed: UInt64 { lock.withLock { missesCount } }

    /// A retry may fill in omitted glyphs once earlier page pins are released.
    public var missedThisFrame: Bool { lock.withLock { frameCapacityMiss } }

    /// A draw can be kept only if all placements succeeded and none of its
    /// page coordinates were recycled while building the draw.
    internal var placementStatus: (resets: UInt64, missed: UInt64) {
        lock.withLock { (resetsCount, missesCount) }
    }

    /// Number of glyphs and icons placed into the atlas since creation (`atlas.rs:263`).
    public var rasterized: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return rasterizedCount
    }

    /// Marks every used row on every page for re-upload (`atlas.rs:230`).
    public func invalidate() {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        baseGeneration = generation
        for page in 0...overflowPages.count { resendMaskRowsLocked(page) }
    }

    /// Marks `page` as used in the current frame (`atlas.rs:299`).
    public func touch(page: UInt16, texels: UInt32 = 0) {
        lock.lock()
        defer { lock.unlock() }
        touchLocked(page: page, texels: texels)
    }

    /// Evicts a single atlas page, clearing cached entries pointing to it and resetting its shelf (`atlas.rs:307`).
    public func evictPage(_ page: Int) {
        lock.lock()
        defer { lock.unlock() }
        evictPageLocked(page)
    }

    /// Advances the frame boundary across pages, reclaiming idle or overflow pages not in `pinnedMask` (`atlas.rs:324`).
    public func beginFrame(pinnedMask: UInt32 = 0) {
        beginFrame(pinnedMask: pinnedMask, pinOutlines: pinnedMask != 0)
    }

    @discardableResult
    internal func beginFrame(pinnedMask: UInt32, pinOutlines: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        frameCapacityMiss = false
        for page in sparseMasks.pages.indices { acceptSparseUploadsLocked(page) }
        let recycledOutlines = outlineLock.withLock { outlineStorage?.store.beginFrame(pinned: pinOutlines) == true }
        if recycledOutlines {
            forgetOutlineMasksLocked()
        } else if let plan = savedMaskPlan?.plan ?? savedPagePlans?.plans.compactMap({ $0 }).first,
                  let source = plan.curves.payload.sources,
                  !plan.curves.payload.values.isEmpty && source.uploaded >= plan.curves.usedTexels {
            // Re-publish the immutable placement list without retaining the
            // acknowledged upload through an otherwise unchanged resting frame.
            discardMaskSnapshotsLocked()
        }
        beginOutlineEpochLocked(pinned: pinOutlines)
        frameSequence &+= 1
        if !replayedColors.isEmpty { replayedColors.removeAll(keepingCapacity: true) }
        #if os(Windows)
        lastWindowsMask = nil
        #endif
        #if os(WASI) && canImport(CRuneDesktopText)
        lastBrowserMask = nil
        lastBrowserGeometry = nil
        browserWhiteRows.removeAll(keepingCapacity: true)
        #endif
        let total = 1 + overflowPages.count
        var totalLive: UInt64 = 0
        for p in 0..<total {
            totalLive += UInt64(shelfLocked(p).liveTexels)
        }
        let halfPage = max(1, UInt64(targetWidth * targetHeight / 2))
        let needed = min(Self.maxOverflowPages, max(steadyPages, Int(totalLive / halfPage) + steadyPages))
        let fullCount = (0..<total).filter { shelfLocked($0).full }.count
        if fullCount >= needed || total > needed {
            let keep = min(needed, total)
            if let oldest = (0..<keep)
                .filter({ p in shelfLocked(p).full && (pinnedMask & (UInt32(1) << min(p, 31))) == 0 })
                .min(by: {
                    let a = shelfLocked($0), b = shelfLocked($1)
                    return (a.liveTexels, a.age) < (b.liveTexels, b.age)
                }) {
                evictPageLocked(oldest)
            }
            for p in keep..<total {
                if (pinnedMask & (UInt32(1) << min(p, 31))) == 0 && shelfLocked(p).nonEmpty {
                    evictPageLocked(p)
                }
            }
            while 1 + overflowPages.count > needed {
                let last = overflowPages.count
                if (pinnedMask & (UInt32(1) << min(last, 31))) != 0 || shelfLocked(last).nonEmpty {
                    break
                }
                overflowPages.removeLast()
                sparseMasks.removeLast()
                syncMaskGaugeLocked()
                publishedPages = nil
                pageChanges.removeValue(forKey: last)
                combinedSnapshot = nil
            }
        }
        let finalTotal = 1 + overflowPages.count
        for p in 0..<finalTotal {
            if p == 0 {
                page0Shelf.endFrame()
            } else {
                overflowPages[p - 1].shelf.endFrame()
            }
            if (pinnedMask & (UInt32(1) << min(p, 31))) != 0 {
                touchLocked(page: UInt16(p), texels: 0)
            }
        }
        return recycledOutlines
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    /// Desktop mask keys retain the run's original bytes. Remove those keys even
    /// when another frame still uses the already-rasterized pixels.
    fileprivate func forgetDesktopSources(_ sources: Set<TextUTF8Key>) {
        lock.lock()
        defer { lock.unlock() }
        evictionCandidates.removeAll(keepingCapacity: true)
        for case .desktop(let key) in portableGlyphCache.keys where sources.contains(key.text) {
            portableGlyphCache.removeValue(forKey: .desktop(key))
        }
        for case .desktop(let key, let width, let height) in colorGlyphCache.keys where sources.contains(key.text) {
            if let removed = colorGlyphCache.removeValue(forKey: .desktop(key, width: width, height: height)) {
                colorGlyphBytes -= removed.entry.rgba.count
                colorGlyphByIndex.removeValue(forKey: removed.entry.index)
            }
        }
        #if os(WASI)
        lastBrowserMask = nil
        lastBrowserGeometry = nil
        browserWhiteRows = browserWhiteRows.filter { !sources.contains($0.key.text) }
        #endif
    }
    #endif

    /// Drops glyph and icon cache entries older than 1 frame (`GlyphCache::drop_orphans`, `#905`).
    public func dropOrphans() { dropOrphans(atRest: true) }

    fileprivate func dropOrphans(atRest: Bool) {
        lock.lock()
        defer { lock.unlock() }
        evictionCandidates.removeAll(keepingCapacity: true)
        #if os(Windows)
        lastWindowsMask = nil
        #endif
        let f = frameSequence
        if !portableGlyphCache.isEmpty && portableGlyphCache.values.contains(where: { (f &- $0.lastFrame) > 1 }) {
            portableGlyphCache = portableGlyphCache.filter { (f &- $0.value.lastFrame) <= 1 }
        }
        if !iconCache.isEmpty && iconCache.values.contains(where: { (f &- $0.lastFrame) > 1 }) {
            iconCache = iconCache.filter { (f &- $0.value.lastFrame) <= 1 }
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        if !glyphCache.isEmpty && glyphCache.values.contains(where: { (f &- $0.lastFrame) > 1 }) {
            glyphCache = glyphCache.filter { (f &- $0.value.lastFrame) <= 1 }
        }
        #endif
        // A soft trim must not touch color slots as they can still be
        // referenced by a frame in progress. Below the idle floor the
        // small emoji working set survives even an idle sweep.
        if atRest && colorGlyphBytes > Self.colorGlyphIdleBudgetBytes {
            colorGlyphCache = colorGlyphCache.filter {
                $0.value.lastFrame == f || replayedColors.contains($0.value.entry.index)
            }
            var liveIndices = Set<UInt32>(minimumCapacity: colorGlyphCache.count)
            var totalBytes = 0
            for v in colorGlyphCache.values {
                liveIndices.insert(v.entry.index)
                totalBytes += v.entry.rgba.count
            }
            colorGlyphByIndex = colorGlyphByIndex.filter { liveIndices.contains($0.key) }
            colorGlyphBytes = totalBytes
        }
    }

    /// Current CPU bytes held by cached RGBA color glyphs (`#807`).
    public var currentColorGlyphBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return colorGlyphBytes
    }

    /// Number of currently cached RGBA color glyphs (`#807`).
    public var colorGlyphEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return colorGlyphCache.count
    }

    /// Looks up a previously emitted color glyph bitmap by its `PositionedGlyph.colorGlyphIndex` (`#807`).
    /// Index `0` names no color glyph and always returns `nil`.
    public func colorGlyph(_ index: UInt32) -> ColorGlyphEntry? {
        guard index != 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return colorGlyphByIndex[index]
    }

    /// A retained color glyph can replay without rasterizing or touching
    /// its source key. Pin by slot in constant time for the next idle sweep.
    fileprivate func touchColor(_ index: UInt32) {
        guard index != 0 else { return }
        lock.withLock {
            if colorGlyphByIndex[index] != nil { replayedColors.insert(index) }
        }
    }

    /// True once at least one mask/glyph/icon has triggered CPU backing allocation (`#830`).
    public var hasAllocatedBacking: Bool {
        lock.lock()
        defer { lock.unlock() }
        return backingAllocated || overflowPages.contains { $0.atlas.texelCount > 0 }
    }

    /// Number of rows with live placements or staged writes on this page.
    public func pageUsedRows(_ page: Int) -> Int {
        lock.withLock {
            guard page >= 0 && page <= overflowPages.count else { return 0 }
            let dirty = page == 0 ? page0Dirty : overflowPages[page - 1].dirty
            return max(dirty?.1 ?? 0, shelfLocked(page).usedRows()?.1 ?? 0)
        }
    }

    /// Backing is eligible for reclamation only after an eviction. Untracked external
    /// writes on otherwise idle shelves must survive a trim.
    private func pageBudget(page: Int, _ shelf: ShelfState, dirty: (Int, Int)?) -> (used: Int, keep: Int) {
        let rows = max(dirty?.1 ?? 0, shelf.usedRows()?.1 ?? 0, sparseMasks.pages[page].externalRows)
        guard shelf.evicted else { return (rows * targetWidth, .max) }
        guard rows > 0 else { return (0, 0) }
        return (rows * targetWidth, min(targetHeight, 2 * growCPURowsLocked(needRows: rows)) * targetWidth)
    }

    /// CPU glyph mask pages and outline storage. Query the backing heaps without building
    /// padded GPU upload images or forcing an outline atlas to be allocated.
    public func cpuResidency() -> AtlasCpuResidency {
        var result = AtlasCpuResidency.zero
        lock.withLock {
            func add(_ page: Int, _ atlas: R8Atlas, _ shelf: ShelfState, _ dirty: (Int, Int)?) {
                let allocated = atlas.texels.capacity
                guard allocated > 0 else { return }
                let budget = pageBudget(page: page, shelf, dirty: dirty)
                let pinned = min(allocated, budget.keep)
                result.addClassified(allocated: UInt64(allocated), used: UInt64(min(atlas.texels.count, budget.used)),
                                     pinned: UInt64(pinned), evictable: UInt64(allocated - pinned))
            }
            if backingAllocated { add(0, pageZero, page0Shelf, page0Dirty) }
            for (index, page) in overflowPages.enumerated() { add(index + 1, page.atlas, page.shelf, page.dirty) }
            for sparse in sparseMasks.pages { result += sparse.residency() }
        }
        outlineLock.withLock {
            if let outlines = outlineStorage {
                result += outlines.store.cpuResidencyBytes()
                let sources = UInt64(outlines.store.sourceBytes)
                if sources > 0 { result.addPinned(sources, sources) }
            }
        }
        return result
    }

    public var hasMasks: Bool {
        lock.withLock {
            #if canImport(CoreText) && canImport(CoreGraphics)
            if !glyphCache.isEmpty { return true }
            #endif
            if !colorGlyphCache.isEmpty || !colorGlyphByIndex.isEmpty { return true }
            return page0Shelf.nonEmpty || !overflowPages.isEmpty || !portableGlyphCache.isEmpty ||
                !iconCache.isEmpty || backingAllocated || page0Dirty != nil || !outlineMaskFills.isEmpty
        } || hasOutlineRecords
    }

    /// Reclaim untouched overflow shelves after a view closes or the window
    /// rests. Keep the primary shelf unless it is tall and less than ⅛ live.
    /// A pending fill, borrowed external page or undrained write always wins.
    @discardableResult
    internal func reclaimIdlePages() -> Bool {
        lock.withLock {
            func busy(_ page: Int) -> Bool {
                acceptSparseUploadsLocked(page)
                let state = sparseMasks.pages[page]
                return state.external || state.pendingWork || !state.pendingFills.isEmpty
                    || dirtyRowsLocked(page) != nil
                    || outlineMaskFills.contains { Int($0.rect.y) / targetHeight == page }
            }
            var reclaimed = false
            for i in overflowPages.indices {
                let shelf = overflowPages[i].shelf
                if shelf.used == .idle && shelf.nonEmpty && !busy(i + 1) {
                    evictPageLocked(i + 1)
                    reclaimed = true
                }
            }
            while let last = overflowPages.last, last.shelf.used == .idle, !last.shelf.nonEmpty,
                  !busy(overflowPages.count) {
                pageChanges.removeValue(forKey: overflowPages.count)
                overflowPages.removeLast()
                sparseMasks.removeLast()
                discardMaskSnapshotsLocked()
                reclaimed = true
            }
            if page0Shelf.used == .idle, let rows = page0Shelf.usedRows()?.1, rows >= 1024,
               UInt64(max(page0Shelf.liveTexels, page0Shelf.occupancy?.lastActive ?? 0)) * 8
                  < UInt64(rows) * UInt64(targetWidth), !busy(0) {
                evictPageLocked(0)
                reclaimed = true
            }
            if reclaimed { syncMaskGaugeLocked() }
            return reclaimed
        }
    }

    /// Release excess CPU storage without invalidating referenced UVs, upload revisions
    /// or active glyphs. Growth after an eviction keeps up to two times the live rows.
    public func trimUnused() {
        lock.withLock {
            var changed = false
            func trim(_ atlas: inout R8Atlas, _ budget: (used: Int, keep: Int)) {
                guard atlas.texels.capacity > budget.keep else { return }
                let targetRows = budget.used == 0 ? 0 : growCPURowsLocked(needRows: budget.used / targetWidth)
                var bytes: [UInt8] = []
                bytes.reserveCapacity(budget.keep)
                bytes.append(contentsOf: atlas.texels.prefix(targetRows * targetWidth))
                atlas.texels = bytes
                atlas.height = max(1, bytes.count / targetWidth)
                changed = true
            }
            if backingAllocated, page0Shelf.evicted {
                let budget = pageBudget(page: 0, page0Shelf, dirty: page0Dirty)
                trim(&pageZero, budget)
                page0Shelf.evicted = false
            }
            for index in overflowPages.indices where overflowPages[index].shelf.evicted {
                let budget = pageBudget(page: index + 1, overflowPages[index].shelf, dirty: overflowPages[index].dirty)
                trim(&overflowPages[index].atlas, budget)
                overflowPages[index].shelf.evicted = false
            }
            if changed {
                if pageZero.texels.isEmpty, overflowPages.isEmpty {
                    pageZero = R8Atlas()
                    backingAllocated = false
                }
                combinedSnapshot = nil
                publishedPages = nil
                savedMaskPlan = nil
                savedPagePlans = nil
            }
            func compact<K, V>(_ map: inout [K: V], floor: Int) {
                if map.capacity > max(floor, 2 * map.count) {
                    map = Dictionary(uniqueKeysWithValues: map.map { ($0.key, $0.value) })
                }
            }
            compact(&portableGlyphCache, floor: 64)
            compact(&iconCache, floor: 32)
            compact(&lcdOutlineMasks, floor: 16)
            compact(&lcdGroupMasks, floor: 16)
            #if canImport(CoreText) && canImport(CoreGraphics)
            compact(&glyphCache, floor: 64)
            #endif
            for page in sparseMasks.pages.indices {
                acceptSparseUploadsLocked(page)
                let shelf = shelfLocked(page)
                if !shelf.nonEmpty { shelf.occupancy?.trimUnused() }
                sparseMasks.pages[page].trimUnused()
            }
            syncMaskGaugeLocked()
            if outlineMaskFills.capacity > max(16, 2 * outlineMaskFills.count) {
                outlineMaskFills = outlineMaskFills.map { $0 }
            }
        }
        OutlineExtractionScratch.trim(idleRest: false)
        outlineLock.withLock { outlineStorage?.store.trimUnused() }
        lock.withLock { trimOutlineEpochLocked(resting: false) }
    }

    /// Release placements and advance generations without switching renderers.
    public func releaseMasksKeepingBacking() { releaseMasks(keepBacking: true) }

    /// Allocated CPU backing size in bytes (`0` for measure-only `TextSystem`s, starts at 256 KiB on
    /// default 2048×2048 pages and doubles in row steps as shelves fill, upstream #2260).
    public var allocatedBackingBytes: Int {
        lock.lock()
        defer { lock.unlock() }
        return (backingAllocated ? pageZero.texelCount : 0) + overflowPages.reduce(0) { $0 + $1.atlas.texelCount }
    }

    /// Total cached entries across R8 glyph/icon and RGBA color-glyph tables.
    public var cachedEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        var total = portableGlyphCache.count + iconCache.count + colorGlyphCache.count
        #if canImport(CoreText) && canImport(CoreGraphics)
        total += glyphCache.count
        #endif
        return total
    }

    /// Number of placed icon entries currently cached (`GlyphAtlas::icons`).
    public var cachedIconCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return iconCache.count
    }

    /// Fast cross-launch font identity hash (`#807`: byte length, first/last 64 KiB, and SFNT `head` table).
    public static func fontIdentityHash(_ fontBytes: Data) -> UInt64 {
        let edgeBytes = 64 * 1024
        var h: UInt64 = 0xcbf29ce484222325
        @inline(__always)
        func mixBytes(_ ptr: UnsafeBufferPointer<UInt8>) {
            for b in ptr {
                h ^= UInt64(b)
                h &*= 0x100000001b3
            }
        }
        @inline(__always)
        func mixUInt64(_ v: UInt64) {
            var val = v
            for _ in 0..<8 {
                h ^= val & 0xFF
                h &*= 0x100000001b3
                val >>= 8
            }
        }

        mixUInt64(UInt64(fontBytes.count))
        let frontLen = min(fontBytes.count, edgeBytes)
        let backStart = fontBytes.count > edgeBytes ? (fontBytes.count - edgeBytes) : 0
        fontBytes.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            if frontLen > 0 {
                mixBytes(UnsafeBufferPointer(start: bytes.baseAddress, count: frontLen))
            }
            if backStart < fontBytes.count {
                mixBytes(UnsafeBufferPointer(start: bytes.baseAddress?.advanced(by: backStart), count: fontBytes.count - backStart))
            }
            // SFNT table directory (`numTables` at offset 4, 16-byte records starting at offset 12).
            if bytes.count >= 12 {
                let numTables = (Int(bytes[4]) << 8) | Int(bytes[5])
                let maxRecords = min(numTables, (bytes.count - 12) / 16)
                for i in 0..<maxRecords {
                    let rec = 12 + i * 16
                    // Tag "head" = 0x68 0x65 0x61 0x64
                    if bytes[rec] == 0x68 && bytes[rec + 1] == 0x65 && bytes[rec + 2] == 0x61 && bytes[rec + 3] == 0x64 {
                        let offset = (Int(bytes[rec + 8]) << 24)
                            | (Int(bytes[rec + 9]) << 16)
                            | (Int(bytes[rec + 10]) << 8)
                            | Int(bytes[rec + 11])
                        let length = (Int(bytes[rec + 12]) << 24)
                            | (Int(bytes[rec + 13]) << 16)
                            | (Int(bytes[rec + 14]) << 8)
                            | Int(bytes[rec + 15])
                        if offset >= 0, length > 0, offset + length <= bytes.count {
                            mixBytes(UnsafeBufferPointer(start: bytes.baseAddress?.advanced(by: offset), count: length))
                        }
                        break
                    }
                }
            }
        }
        return h
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    internal var desktopTileSize: SIMD2<Int> {
        SIMD2(max(1, min(256, targetWidth - 2)), max(1, min(128, targetHeight - 2)))
    }

    /// Native shapers rasterize a run in one tile. Each grapheme's ink may occupy a different
    /// vertical interval, independent of how tall its neighbors made the shared tile.
    internal func desktopCoveredRows(of entry: Entry, columns: Range<Int>) -> Range<Int>? {
        if let tile = entry.desktopTile {
            let result = withOutlineStore { store -> (Bool, Range<Int>?) in
                guard tile.generation == store.generation else { return (false, nil) }
                return (true, tile.coveredRows(columns: columns, store: store))
            }
            if result.0 { return result.1 }
        }
        lock.lock()
        defer { lock.unlock() }
        let page = Int(entry.page)
        guard page <= overflowPages.count else { return nil }
        if denseMaskPageLocked(page) == nil,
           let bytes = readMaskLocked(page: page, origin: entry.pixelOrigin, size: entry.pixelSize, recover: true)?.pixels {
            guard columns.lowerBound >= 0, columns.upperBound <= entry.pixelSize.x, !columns.isEmpty else { return nil }
            return Self.coveredRows(0..<entry.pixelSize.y, columns: columns, stride: entry.pixelSize.x,
                                    startY: 0, pixels: bytes)
        }
        let source = page == 0 ? pageZero : overflowPages[page - 1].atlas
        let x = entry.pixelOrigin.x + columns.lowerBound
        let y = entry.pixelOrigin.y
        let rows = 0..<entry.pixelSize.y
        guard !rows.isEmpty, !columns.isEmpty, ((y + rows.count - 1) * source.width + x + columns.count) <= source.texels.count else {
            return nil
        }
        return Self.coveredRows(rows, columns: x..<(x + columns.count), stride: source.width, startY: y, pixels: source.texels)
    }

    /// Precomputes per-column covered row bounds for a desktop tile under one lock so
    /// adjacent graphemes sharing a 256px tile avoid repeated atlas locks and pixel scans.
    internal func desktopTileColumnBounds(of entry: Entry, minRows: inout [UInt16], maxRows: inout [UInt16]) -> Bool {
        guard entry.desktopTile == nil else { return false }
        lock.lock()
        defer { lock.unlock() }
        let page = Int(entry.page)
        guard page <= overflowPages.count else { return false }
        let w = entry.pixelSize.x
        let h = entry.pixelSize.y
        let source: R8Atlas
        let x0: Int, y0: Int
        if denseMaskPageLocked(page) == nil,
           let bytes = readMaskLocked(page: page, origin: entry.pixelOrigin, size: entry.pixelSize, recover: true)?.pixels {
            source = R8Atlas(width: w, height: h, texels: bytes)
            x0 = 0
            y0 = 0
        } else {
            source = page == 0 ? pageZero : overflowPages[page - 1].atlas
            x0 = entry.pixelOrigin.x
            y0 = entry.pixelOrigin.y
        }
        guard w > 0, h > 0, h < Int(UInt16.max), x0 >= 0, y0 >= 0, x0 + w <= source.width,
              (y0 + h - 1) * source.width + x0 + w <= source.texels.count else {
            return false
        }
        if minRows.count < w {
            minRows = [UInt16](repeating: .max, count: w)
            maxRows = [UInt16](repeating: 0, count: w)
        } else {
            minRows.withUnsafeMutableBufferPointer { dst in
                for i in 0..<w { dst[i] = .max }
            }
            maxRows.withUnsafeMutableBufferPointer { dst in
                for i in 0..<w { dst[i] = 0 }
            }
        }
        let stride = source.width
        source.texels.withUnsafeBufferPointer { srcBuf in
            let base = srcBuf.baseAddress!
            minRows.withUnsafeMutableBufferPointer { minBuf in
                maxRows.withUnsafeMutableBufferPointer { maxBuf in
                    let minPtr = minBuf.baseAddress!
                    let maxPtr = maxBuf.baseAddress!
                    for row in 0..<h {
                        let rowPtr = base + (y0 + row) * stride + x0
                        let r16 = UInt16(row)
                        for col in 0..<w {
                            if rowPtr[col] != 0 {
                                if minPtr[col] == .max { minPtr[col] = r16 }
                                maxPtr[col] = r16
                            }
                        }
                    }
                }
            }
        }
        return true
    }

    private static func coveredRows(_ rows: Range<Int>, columns: Range<Int>, stride: Int, startY: Int, pixels: [UInt8]) -> Range<Int>? {
        let colStart = columns.lowerBound
        let colCount = columns.count
        guard colCount > 0, !rows.isEmpty else { return nil }
        return pixels.withUnsafeBufferPointer { buf -> Range<Int>? in
            let base = buf.baseAddress!
            var first: Int = -1
            for row in rows {
                let p = base + (startY + row) * stride + colStart
                for c in 0..<colCount {
                    if p[c] != 0 { first = row; break }
                }
                if first >= 0 { break }
            }
            guard first >= 0 else { return nil }
            var last = first
            var row = rows.upperBound - 1
            while row > first {
                let p = base + (startY + row) * stride + colStart
                var hit = false
                for c in 0..<colCount {
                    if p[c] != 0 { hit = true; break }
                }
                if hit { last = row; break }
                row -= 1
            }
            return first..<(last + 1)
        }
    }

    #if os(WASI)
    /// Identical certified crops from separate native lines share the white raster's
    /// exact bounds during this frame, including empty crops and fractional phases.
    internal func browserWhiteBounds(of source: BrowserGlyphMask, key: DesktopMaskKey, columns: Range<Int>) -> Int32 {
        let style = source.geometryStyle
        guard style >= 3 else { return source.whiteRowBounds(columns) }
        lock.lock()
        if let hit = browserWhiteRows[key], hit.style == style, hit.columns == columns {
            lock.unlock()
            return hit.encoded
        }
        let frame = frameSequence, generation = resetsCount
        lock.unlock()
        let result = source.whiteRowBounds(columns)
        guard result > 0 else { return result }
        lock.withLock {
            guard frame == frameSequence, generation == resetsCount else { return }
            if browserWhiteRows.count >= 512 { browserWhiteRows.removeAll(keepingCapacity: true) }
            browserWhiteRows[key] = (style, columns, result)
        }
        return result
    }

    /// A dark source can be recolored light after shaping. Preserve its original white
    /// coverage extent without allocating an extra atlas tile for the conservative bounds.
    internal func browserCoveredRows(of source: BrowserGlyphMask, columns: Range<Int>) -> Range<Int>? {
        lock.lock()
        defer { lock.unlock() }
        let pixels: [UInt8]
        if let cached = lastBrowserGeometry, cached.source.sharesGeometry(with: source) {
            pixels = cached.white
        } else {
            guard let white = source.whiteMask() else { return nil }
            lastBrowserGeometry = (source, white)
            pixels = white
        }
        return Self.coveredRows(0..<source.size.y, columns: columns, stride: source.size.x, startY: 0, pixels: pixels)
    }
    #endif

    internal func desktopColor(key: DesktopMaskKey?, width: Int, height: Int,
                               bitmap: () -> Data?) -> ColorGlyphEntry? {
        let key = key.map { ColorGlyphKey.desktop($0, width: width, height: height) }
        if let key, let cached = lock.withLock({ cachedColorGlyphLocked(key) }) { return cached }
        let cached: [UInt8]? = lock.withLock {
            guard case .desktop(let tile, _, _) = key else { return nil }
            return cachedDesktopBytesLocked(tile, width: width, height: height, color: true)
        }
        guard let pixels = cached.map({ Data($0) }) ?? bitmap() else { return nil }
        return storeColorGlyph(key: key, size: SIMD2(width, height), bearing: .zero, pixels: pixels)
    }

    #if os(WASI)
    /// Adjacent glyphs often sample the same colored tile. The first lookup in a
    /// frame refreshes its LRU and pins the page; another lookup can reuse both.
    internal func browserMask(source: BrowserGlyphMask, rgb: UInt32, key: DesktopMaskKey, size: SIMD2<Int>,
                              bitmap: () -> [UInt8]?) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = lastBrowserMask, cached.source === source, cached.rgb == rgb {
            touchMaskLocked(cached.entry)
            return cached.entry
        }
        var variant = key
        variant.browserRGB = rgb
        guard let entry = desktopMaskLocked(key: variant, width: size.x, height: size.y,
                                            shareBrowserCoverage: true, deferredTile: { nil }, bitmap: bitmap) else { return nil }
        lastBrowserMask = (source, rgb, entry)
        return entry
    }

    private func placeBrowserCoverageLocked(_ pixels: [UInt8], size: SIMD2<Int>)
        -> (uv: SIMD4<Float>, page: UInt16, origin: SIMD2<Int>)? {
        let (count, overflow) = size.x.multipliedReportingOverflow(by: size.y)
        guard !overflow, size.x > 0, size.y > 0, pixels.count == count else { return nil }
        let fingerprint = BrowserCoverageShelf.fingerprint(pixels, size: size)
        for page in 0...overflowPages.count {
            let sheet = denseMaskPageLocked(page) ?? fullPageAtlasLocked(page)
            if let origin = browserCoverage[page].origin(fingerprint, pixels: pixels, size: size, page: sheet.texels, stride: sheet.width) {
                let invW = 1 / Float(max(1, targetWidth)), invH = 1 / Float(max(1, targetHeight))
                let uv = SIMD4(Float(origin.x) * invW, Float(origin.y) * invH,
                               Float(origin.x + size.x) * invW, Float(origin.y + size.y) * invH)
                touchLocked(page: UInt16(page), texels: UInt32(pixels.count), origin: origin)
                return (uv, UInt16(page), origin)
            }
        }
        guard let placed = allocateAndBlit(width: size.x, height: size.y, bitmap: pixels) else { return nil }
        browserCoverage[Int(placed.page)].remember(fingerprint, origin: placed.origin, size: size)
        return placed
    }
    #endif

    internal func desktopMask(key: DesktopMaskKey?, width: Int, height: Int, shareBrowserCoverage: Bool = false,
                              deferredTile: () -> DesktopOutlineTile? = { nil }, bitmap: () -> [UInt8]?) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return desktopMaskLocked(key: key, width: width, height: height, shareBrowserCoverage: shareBrowserCoverage,
                                 deferredTile: deferredTile, bitmap: bitmap)
    }

    private func desktopMaskLocked(key: DesktopMaskKey?, width: Int, height: Int, shareBrowserCoverage: Bool,
                                   deferredTile: () -> DesktopOutlineTile?, bitmap: () -> [UInt8]?) -> Entry? {
        let cacheKey = key.map(PortableGlyphKey.desktop)
        if let cacheKey, let index = portableGlyphCache.index(forKey: cacheKey) {
            accessCounter &+= 1
            portableGlyphCache.values[index].lastUsed = accessCounter
            portableGlyphCache.values[index].lastFrame = frameSequence
            let entry = portableGlyphCache.values[index].entry
            touchMaskLocked(entry)
            return entry
        }
        let cached = key.flatMap { cachedDesktopBytesLocked($0, width: width, height: height, color: false) }
        let tile = cached == nil && deferOutlineMasks ? deferredTile() : nil
        let fill = tile.flatMap { tile in withOutlineStore { $0.fill(for: tile) } }
        let coverage: [UInt8]?
        if fill != nil {
            coverage = nil
        } else {
            guard let pixels = cached ?? bitmap() else { return nil }
            coverage = pixels
        }
        #if os(WASI)
        let location: (uv: SIMD4<Float>, page: UInt16, origin: SIMD2<Int>)?
        if shareBrowserCoverage, cacheKey != nil, let coverage {
            location = placeBrowserCoverageLocked(coverage, size: SIMD2(width, height))
        } else {
            location = allocateAndBlit(width: width, height: height, bitmap: coverage)
        }
        #else
        let location = allocateAndBlit(width: width, height: height, bitmap: coverage)
        #endif
        guard let placed = location else { return nil }
        var entry = Entry(uv: placed.uv, pixelSize: SIMD2(width, height), bearingPx: .zero,
                          page: placed.page, pixelOrigin: placed.origin)
        if let fill {
            entry.desktopTile = tile
            let crop = tile?.components.count == 1 ? tile?.components.first?.rect : nil
            queueMaskLocked(entry, fill: fill, crop: crop)
        }
        if let cacheKey {
            accessCounter &+= 1
            portableGlyphCache[cacheKey] = (entry, accessCounter, frameSequence)
            evictLRUIfNeededLocked()
        }
        return entry
    }
    #endif

    public func rasterizePortableGlyph(
        scalar: UnicodeScalar,
        fontSizePx: Float,
        bold: Bool = false,
        italic: Bool = false,
        smoothing: FontSmoothing = .systemDefault
    ) -> Entry {
        let key = PortableGlyphKey.bitmap(
            scalar: scalar.value,
            sizePx10: Int((fontSizePx * 10.0).rounded()),
            bold: bold,
            italic: italic,
            smoothing: smoothing
        )
        lock.lock()
        if let index = portableGlyphCache.index(forKey: key) {
            accessCounter &+= 1
            portableGlyphCache.values[index].lastUsed = accessCounter
            portableGlyphCache.values[index].lastFrame = frameSequence
            let entry = portableGlyphCache.values[index].entry
            touchMaskLocked(entry)
            lock.unlock()
            return entry
        }
        lock.unlock()

        let r = PortableGlyphFont.rasterizeScaled(
            scalar: scalar,
            fontSizePx: fontSizePx,
            bold: bold,
            italic: italic
        )
        lock.lock()
        guard let placed = allocateAndBlit(width: r.width, height: r.height, bitmap: r.bitmap) else {
            lock.unlock()
            return Entry(uv: .zero, pixelSize: SIMD2<Int>(r.width, r.height), bearingPx: SIMD2<Float>(0, r.bearingY))
        }
        let entry = Entry(
            uv: placed.uv,
            pixelSize: SIMD2<Int>(r.width, r.height),
            bearingPx: SIMD2<Float>(0, r.bearingY),
            page: placed.page,
            pixelOrigin: placed.origin
        )
        accessCounter &+= 1
        portableGlyphCache[key] = (entry, accessCounter, frameSequence)
        evictLRUIfNeededLocked()
        lock.unlock()
        return entry
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    /// True when `font` contains color outline/bitmap tables (`COLR`, `CBDT`, `sbix`) or color traits (`#807`).
    public static func isColorFont(_ font: CTFont) -> Bool {
        if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
            return true
        }
        // "COLR" (0x434F4C52), "CBDT" (0x43424454), "sbix" (0x73626978)
        let opt = CTFontTableOptions(rawValue: 0)
        return CTFontCopyTable(font, CTFontTableTag(0x434F4C52), opt) != nil
            || CTFontCopyTable(font, CTFontTableTag(0x43424454), opt) != nil
            || CTFontCopyTable(font, CTFontTableTag(0x73626978), opt) != nil
    }

    func rasterizeColorGlyph(font: CTFont, glyph: CGGlyph, fontSizePx: Float) -> ColorGlyphEntry? {
        let key = ColorGlyphKey.coreText(
            fontHash: CFHash(font),
            glyphID: glyph,
            sizePx10: Int((fontSizePx * 10.0).rounded())
        )
        if let cached = lock.withLock({ cachedColorGlyphLocked(key) }) { return cached }

        var g = glyph
        var bbox = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .default, &g, &bbox, 1)
        if bbox.isEmpty || bbox.width <= 0 || bbox.height <= 0 {
            return nil
        }

        let pad = 2
        let minX = Int(floor(bbox.minX)) - pad
        let minY = Int(floor(bbox.minY)) - pad
        let maxX = Int(ceil(bbox.maxX)) + pad
        let maxY = Int(ceil(bbox.maxY)) + pad
        let bw = max(1, maxX - minX)
        let bh = max(1, maxY - minY)

        var rgba = Data(count: bw * bh * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bi = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: bw,
                      height: bh,
                      bitsPerComponent: 8,
                      bytesPerRow: bw * 4,
                      space: cs,
                      bitmapInfo: bi.rawValue
                  ) else {
                return false
            }
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            var pos = CGPoint(x: CGFloat(-minX), y: CGFloat(-minY))
            CTFontDrawGlyphs(font, &g, &pos, 1, ctx)
            return true
        }
        guard drawn else { return nil }

        return storeColorGlyph(key: key, size: SIMD2(bw, bh),
                               bearing: SIMD2(Float(minX), Float(-maxY)), pixels: rgba)
    }

    func rasterizeGlyph(
        font: CTFont,
        glyph: CGGlyph,
        fontSizePx: Float,
        phaseX: UInt8 = 0,
        subpixelYBin: UInt8 = 0,
        smoothing: FontSmoothing = .systemDefault,
        inkBucket requestedBucket: UInt8 = 0
    ) -> Entry? {
        let binY = subpixelYBin & 3
        let subShift = Float(phaseX) / TextCoreTextMatch.phases
        let shiftY = Float(binY) * 0.25
        let mode = smoothing == .systemDefault ? FontSmoothing.platformDefault : smoothing
        let classic = mode == .on || mode == .off
        let ctx = displayContext
        let profile = ctx.profile
        let pipeline = effectivePipeline(for: mode)
        let smoothingLevel = effectiveSmoothingLevel(for: mode)
        let dilate = classic && pipeline.dilate
        let effectiveSubpixel = ctx.effectiveSubpixel(for: mode, dualSourceSupported: true)
        let lcdFilter = ctx.effectiveLcdFilter
        let usesOLEDDilation = profile.oledMode && profile.stemDarkeningEnabled
            && (mode == .windfoil || mode == .windfoilChromium || mode == .windfoilRgb || mode == .slug)
        let inkBucket: UInt8
        if usesOLEDDilation {
            inkBucket = min(4, requestedBucket)
        } else if mode == .windfoil || dilate {
            inkBucket = Self.dilationBucket(requestedBucket, ppem: fontSizePx)
        } else {
            inkBucket = 0
        }
        let key = GlyphKey(
            fontHash: CFHash(font),
            glyphID: glyph,
            sizePx10: Int((fontSizePx * 10.0).rounded()),
            subpixelBin: phaseX,
            subpixelYBin: binY,
            smoothing: smoothing,
            inkBucket: inkBucket,
            displayProfileBits: profile.cacheKeyBits,
            subpixelMode: effectiveSubpixel.rawValue,
            lcdFilterMode: lcdFilter.rawValue,
            geometryHash: profile.geometryHash,
            allowFontSmoothing: pipeline.dilate,
            pipelineFlags: (pipeline.flatten ? 1 : 0) | (pipeline.hint ? 2 : 0),
            smoothingLevel: UInt8(clamping: smoothingLevel)
        )
        lock.lock()
        if var cached = glyphCache[key] {
            accessCounter &+= 1
            cached.lastUsed = accessCounter
            cached.lastFrame = frameSequence
            glyphCache[key] = cached
            touchMaskLocked(cached.entry)
            lock.unlock()
            return cached.entry
        }
        lock.unlock()

        if phaseX != 0, smoothing.isOutlineMode,
           outlineLock.withLock({ outlines.usesWholePen(font: font, ppem: fontSizePx, smoothing: smoothing) }) {
            // Windfoil's whole pens share one mask for all x phases; the upper half moves
            // its quad one pixel. Use the same placement when CoreText supplies the mask.
            guard var placed = rasterizeGlyph(font: font, glyph: glyph, fontSizePx: fontSizePx,
                                              phaseX: 0, subpixelYBin: binY, smoothing: smoothing,
                                              inkBucket: inkBucket) else { return nil }
            if placed.pixelSize.x > 0 && Float(phaseX) >= TextCoreTextMatch.phases / 2 {
                placed.bearingPx.x += 1
            }
            lock.withLock {
                if let group = placed.outlineGroup, group.generation != withOutlineStore({ $0.generation }) { return }
                accessCounter &+= 1
                glyphCache[key] = (placed, accessCounter, frameSequence)
                evictLRUIfNeededLocked()
            }
            return placed
        }

        if classic, let mask = outlineLock.withLock({
            classicGlyphs.mask(font: font, glyph: glyph, ppem: fontSizePx, phase: subShift, shiftY: shiftY,
                               pipeline: pipeline, bucket: inkBucket, maximumSide: Self.atlasSize,
                               smoothingLevel: smoothingLevel,
                               oledHalationCompensation: profile.oledMode && profile.halationCompensationEnabled,
                               disableHardYSnapping: profile.disableHardYSnapping,
                               displayScale: ctx.scale)
        }) {
            return lock.withLock {
                if let cached = glyphCache[key] { return cached.entry }
                var entry = Entry(uv: .zero, pixelSize: .zero, bearingPx: .zero)
                if mask.bytes.contains(where: { $0 != 0 }) {
                    guard let placed = allocateAndBlit(width: mask.width, height: mask.height, bitmap: mask.bytes) else { return nil }
                    entry = Entry(uv: placed.uv, pixelSize: SIMD2(mask.width, mask.height), bearingPx: mask.bearing,
                                  page: placed.page, pixelOrigin: placed.origin)
                    if dilate {
                        let source = TextOutlineGroup.InkVariant(font: font, glyph: glyph, ppem: fontSizePx,
                            phase: phaseX, yPhase: binY, bucket: inkBucket, bearing: mask.bearing)
                        entry.classicInk = .init(source: source, size: SIMD2(Float(mask.width), Float(mask.height)), smoothing: mode)
                    }
                }
                accessCounter &+= 1
                glyphCache[key] = (entry, accessCounter, frameSequence)
                evictLRUIfNeededLocked()
                return entry
            }
        }

        let deferred = smoothing.isOutlineMode && lock.withLock { deferOutlineMasks }
        if smoothing.isOutlineMode, let mask = outlineLock.withLock({
            outlines.mask(font: font, glyph: glyph, ppem: fontSizePx, smoothing: smoothing,
                          phase: subShift, shiftY: shiftY, inkBucket: inkBucket,
                          maximumSide: Self.atlasSize, deferred: deferred,
                          profile: profile, displayScale: ctx.scale,
                          effectiveSubpixel: effectiveSubpixel, lcdFilter: lcdFilter)
        }) {
            if let entry: Entry = lock.withLock({
                if let cached = glyphCache[key] { return cached.entry }
                guard mask.group.generation == withOutlineStore({ $0.generation }) else { return nil }
                let start = RuneExecutionContext.uptimeNanoseconds
                guard let placed = allocateAndBlit(width: mask.width, height: mask.height, bitmap: mask.bytes) else {
                    return nil
                }
                var entry = Entry(uv: placed.uv, pixelSize: SIMD2(mask.width, mask.height),
                                  bearingPx: mask.bearing, page: placed.page, pixelOrigin: placed.origin)
                entry.outlineGroup = mask.group
                if mask.bytes == nil {
                    queueMaskLocked(entry, fill: mask.fill)
                } else {
                    fillStats.masks &+= 1
                    fillStats.texels &+= UInt64(mask.width * mask.height)
                    fillStats.coverNs &+= mask.coverNs
                    fillStats.copyNs &+= RuneExecutionContext.uptimeNanoseconds - start
                }
                accessCounter &+= 1
                glyphCache[key] = (entry, accessCounter, frameSequence)
                evictLRUIfNeededLocked()
                return entry
            }) { return entry }
        }

        var g = glyph
        var bbox = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(font, .default, &g, &bbox, 1)
        if bbox.isEmpty || bbox.width <= 0.01 || bbox.height <= 0.01 {
            let empty = Entry(uv: .zero, pixelSize: .zero, bearingPx: .zero)
            lock.lock()
            accessCounter &+= 1
            glyphCache[key] = (empty, accessCounter, frameSequence)
            evictLRUIfNeededLocked()
            lock.unlock()
            return empty
        }

        let pad = 2
        let minX = Int(floor(bbox.minX)) - pad
        let maxX = Int(ceil(bbox.maxX)) + pad
        let minY = Int(floor(bbox.minY)) - pad
        let maxY = Int(ceil(bbox.maxY)) + pad
        let baseBw = max(1, maxX - minX)
        let baseBh = max(1, maxY - minY)

        var baseBitmap = Array<UInt8>(repeating: 0, count: baseBw * baseBh)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let drawn = baseBitmap.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: baseBw,
                height: baseBh,
                bitsPerComponent: 8,
                bytesPerRow: baseBw,
                space: graySpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }

            // `.on` respects `respectUserFontSmoothing` and `AppleFontSmoothing` (#954 / #2665).
            let allowFontSmoothing = pipeline.dilate
            ctx.setAllowsAntialiasing(true)
            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(allowFontSmoothing)
            ctx.setShouldSmoothFonts(allowFontSmoothing)
            ctx.setAllowsFontSubpixelPositioning(true)
            ctx.setShouldSubpixelPositionFonts(true)
            ctx.setAllowsFontSubpixelQuantization(false)
            ctx.setShouldSubpixelQuantizeFonts(false)
            ctx.setFillColor(gray: 1.0, alpha: 1.0)

            // Draw the outline at its actual X phase. Translating a mask drawn at phase zero
            // filters its edges twice and lightens narrow stems.
            var pos = CGPoint(x: CGFloat(-minX) + CGFloat(subShift), y: CGFloat(-minY))
            CTFontDrawGlyphs(font, &g, &pos, 1, ctx)
            return true
        }
        guard drawn else { return nil }
        let bw = baseBw
        let bh = binY == 0 ? baseBh : baseBh + 1
        let bitmap: [UInt8]
        if binY == 0 {
            bitmap = baseBitmap
        } else {
            // CoreGraphics pins a baseline to a whole row. Retain vertical glide phases
            // between those rows.
            var shifted = Array<UInt8>(repeating: 0, count: bw * bh)
            for y in 0..<bh {
                for x in 0..<bw {
                    let above = y == 0 ? 0 : Float(baseBitmap[(y - 1) * bw + x])
                    let current = y == baseBh ? 0 : Float(baseBitmap[y * bw + x])
                    shifted[y * bw + x] = UInt8((current * (1 - shiftY) + above * shiftY).rounded())
                }
            }
            bitmap = shifted
        }

        lock.lock()
        guard let placed = allocateAndBlit(width: bw, height: bh, bitmap: bitmap) else {
            lock.unlock()
            return nil
        }
        // CoreGraphics row 0 in `bitmap` is the TOP row (`y = maxY` above baseline)!
        let entry = Entry(
            uv: placed.uv,
            pixelSize: SIMD2<Int>(bw, bh),
            bearingPx: SIMD2<Float>(Float(minX), Float(-maxY)),
            page: placed.page,
            pixelOrigin: placed.origin
        )
        accessCounter &+= 1
        glyphCache[key] = (entry, accessCounter, frameSequence)
        evictLRUIfNeededLocked()
        lock.unlock()
        return entry
    }
    #endif

    func removeDynamicIcon(_ id: UInt64) {
        lock.withLock {
            for key in iconCache.keys where key.icon.dynamicID == id {
                iconCache.removeValue(forKey: key)
            }
        }
    }

    func hasIconKey(_ token: IconCacheKey) -> Bool {
        lock.withLock { iconCache.keys.contains { $0.icon == token } }
    }

    public static func rasterizeIconBitmap(
        _ icon: SVGIcon,
        pixelSize: Int,
        drawnSize: Float? = nil,
        strokeScale: Float = 1.0
    ) -> [UInt8] {
        guard pixelSize > 0, pixelSize <= GaneshIcon.maxIconPx else { return [] }
        return GaneshIcon.coverageAt(icon, pixelSize: pixelSize, drawnSize: drawnSize, origin: .zero, strokeScale: strokeScale)
    }

    public func rasterizeIconIfPlaced(
        _ icon: SVGIcon,
        pixelSize: Int,
        drawnSize: Float? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1.0
    ) -> Entry? {
        guard pixelSize > 0 else { return nil }
        let px = drawnSize != nil ? max(1, pixelSize) : max(4, pixelSize)
        let (borderedPx, borderOverflow) = px.addingReportingOverflow(4)
        guard !borderOverflow, borderedPx <= Self.atlasSize else { return nil }
        let q: UInt8
        let rasterDrawn: Float?
        if let d = drawnSize {
            let clamped = min(Float(px), max(1e-4, d))
            q = UInt8(min(63, max(0, Int(((Float(px) - clamped) * 64.0).rounded()))))
            rasterDrawn = Float(px) - Float(q) / 64.0
        } else {
            q = 0
            rasterDrawn = nil
        }
        let (scaleQ, qScale) = SVGStrokeScale.quantize(strokeScale)
        let key = IconKey(icon: icon.cacheKey, pixelSize: px, drawnSixtyFourths: q, mirrored: mirrored, strokeScaleQ: scaleQ)
        lock.lock()
        if let index = iconCache.index(forKey: key) {
            accessCounter &+= 1
            iconCache.values[index].lastUsed = accessCounter
            iconCache.values[index].lastFrame = frameSequence
            let entry = iconCache.values[index].entry
            let side = entry.pixelSize.x + 2
            touchLocked(page: entry.page, texels: UInt32(side * side),
                        origin: SIMD2(entry.pixelOrigin.x - 1, entry.pixelOrigin.y - 1))
            lock.unlock()
            return entry
        }
        let size = UInt32(px) | (UInt32(q) << 24) | (mirrored ? 1 << 31 : 0)
        let stable = MaskCache.StableKey.icon(icon, size: size, strokeScaleQ: scaleQ)
        let cached = maskSession.read(stable, width: px, height: px)
        lock.unlock()

        var bitmap = cached ?? Self.rasterizeIconBitmap(icon, pixelSize: px, drawnSize: rasterDrawn, strokeScale: qScale)
        guard bitmap.contains(where: { $0 != 0 }) else {
            return nil
        }
        if cached == nil && mirrored && px > 1 && bitmap.count >= px * px {
            for row in 0..<px {
                let rowBase = row * px
                for col in 0..<(px / 2) {
                    let a = rowBase + col
                    let b = rowBase + (px - 1 - col)
                    bitmap.swapAt(a, b)
                }
            }
        }

        lock.lock()
        guard let placed = putBorderedLocked(px: px, coverage: bitmap) else {
            lock.unlock()
            return nil
        }
        let entry = placed.makeEntry(px: px)
        accessCounter &+= 1
        iconCache[key] = (entry, accessCounter, frameSequence, stable)
        evictLRUIfNeededLocked()
        lock.unlock()
        return entry
    }

    public func rasterizeIcon(
        _ icon: SVGIcon,
        pixelSize: Int,
        drawnSize: Float? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1.0
    ) -> Entry {
        let px = drawnSize != nil ? max(1, pixelSize) : max(4, pixelSize)
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return rasterizeIconIfPlaced(resolved, pixelSize: pixelSize, drawnSize: drawnSize, mirrored: mirrored, strokeScale: strokeScale)
            ?? Entry(uv: .zero, pixelSize: SIMD2<Int>(px, px), bearingPx: .zero)
    }

    private func shelfLocked(_ page: Int) -> ShelfState {
        page == 0 ? page0Shelf : overflowPages[page - 1].shelf
    }

    private func touchLocked(page: UInt16, texels: UInt32, origin: SIMD2<Int>? = nil) {
        if page == 0 {
            page0Shelf.touch(texels: texels, origin: origin)
        } else {
            let idx = Int(page) - 1
            if idx >= 0 && idx < overflowPages.count {
                overflowPages[idx].shelf.touch(texels: texels, origin: origin)
            }
        }
    }

    private func allocPageGenLocked() -> UInt64 {
        GlyphPageEpoch.next()
    }

    private func pageGenLocked(_ page: UInt16) -> UInt64 {
        if page == 0 {
            return page0Gen
        }
        let idx = Int(page) - 1
        return (idx >= 0 && idx < overflowPages.count) ? overflowPages[idx].epoch : 0
    }

    /// Monotonic eviction generation for `page` (`0` when `page` does not exist).
    internal func pageGen(_ page: UInt16) -> UInt64 {
        lock.withLock { pageGenLocked(page) }
    }

    /// Monotonic upload counter incremented each time dirty rows are uploaded (`rowsUploaded`).
    internal var currentUploadGen: UInt64 {
        lock.withLock { uploadGen }
    }

    /// Records that dirty rows on `page` were consumed/uploaded by the renderer (`atlas/fill.rs` `rows_uploaded`).
    public func rowsUploaded(page: Int, rows: (Int, Int)) {
        lock.withLock {
            bumpUploadGenerationLocked()
            if rows.0 < rows.1 {
                requeueFillsLocked(page: page, rows: rows.0..<rows.1)
            }
        }
    }

    /// Maximum inner pixel side `px` that fits a `(px + 2) × (px + 2)` bordered icon tile plus shelf gutter.
    internal var maxBorderedIconSize: Int {
        max(0, min(targetWidth, targetHeight) - 4)
    }

    /// Restricted view of this atlas for `loopStep` in-place animated icon updates (`atlas.rs` `in_place`).
    internal func inPlace() -> InPlaceGlyphAtlas {
        InPlaceGlyphAtlas(self)
    }

    /// Allocates a `(px + 2) × (px + 2)` icon slot with a 1-texel transparent apron around `coverage`
    /// (`px × px`), returning its placement and page eviction generation for later in-place reuse.
    internal func putBordered(px: Int, coverage: [UInt8]) -> BorderedSlot? {
        guard px > 0, coverage.count >= px * px else { return nil }
        return lock.withLock { putBorderedLocked(px: px, coverage: coverage) }
    }

    private func putBorderedLocked(px: Int, coverage: [UInt8]) -> BorderedSlot? {
        let side = px + 2
        guard px > 0, coverage.count >= px * px,
              let (page, ax, ay) = placeLocked(width: side, height: side) else {
            return nil
        }
        let epoch = pageGenLocked(UInt16(page))
        if !usesSparseMasksLocked(page) {
            ensureBackingLocked(page: page, needRows: ay + side + 1)
            if let position = SparseMaskSlot(x: ax + 1, y: ay + 1, w: px, h: px, padding: 2) {
                sparseMasks.pages[page].recordCPU(position)
            }
        }
        let pageW = targetWidth
        let pageH = targetHeight
        let slot = BorderedSlot(
            page: UInt16(page),
            x: ax,
            y: ay,
            side: side,
            pageGen: epoch,
            pageWidth: pageW,
            pageHeight: pageH
        )
        writeBorderedPixelsLocked(slot: slot, px: px, coverage: coverage)
        rasterizedCount &+= 1
        return slot
    }

    /// Rewrites an existing `(px + 2) × (px + 2)` bordered icon slot in place if its page has not
    /// been evicted since allocation. Marks only the slot's row band and patch rect dirty.
    internal func writeBordered(slot: BorderedSlot, px: Int, coverage: [UInt8]) -> Bool {
        guard px > 0, slot.side == px + 2, coverage.count >= px * px else { return false }
        return lock.withLock {
            guard pageGenLocked(slot.page) == slot.pageGen else { return false }
            if !usesSparseMasksLocked(Int(slot.page)) { sparseMasks.pages[Int(slot.page)].recordOverwrite() }
            writeBorderedPixelsLocked(slot: slot, px: px, coverage: coverage)
            touchLocked(page: slot.page, texels: UInt32(slot.side * slot.side), origin: SIMD2(slot.x, slot.y))
            return true
        }
    }

    /// Strictly in-place rewrite used by `InPlaceGlyphAtlas`: never allocates, evicts, or inflates `liveTexels`.
    fileprivate func writeBorderedInPlace(slot: BorderedSlot, px: Int, coverage: [UInt8]) -> Bool {
        guard px > 0, slot.side == px + 2, coverage.count >= px * px else { return false }
        return lock.withLock {
            guard pageGenLocked(slot.page) == slot.pageGen else { return false }
            if !usesSparseMasksLocked(Int(slot.page)) { sparseMasks.pages[Int(slot.page)].recordOverwrite() }
            writeBorderedPixelsLocked(slot: slot, px: px, coverage: coverage)
            return true
        }
    }

    private func writeBorderedPixelsLocked(slot: BorderedSlot, px: Int, coverage: [UInt8]) {
        let page = Int(slot.page)
        let ax = slot.x
        let ay = slot.y
        let side = px + 2
        let x0 = ax - 1
        let x1 = ax + side + 1

        func blitBordered(into texels: inout [UInt8], pageW: Int) {
            let span = x1 - x0
            texels.withUnsafeMutableBufferPointer { dstBuf in
                coverage.withUnsafeBufferPointer { srcBuf in
                    let dst = dstBuf.baseAddress!
                    let src = srcBuf.baseAddress!
                    // Zero outer gutter rows and top/bottom 1px transparent apron rows.
                    (dst + (ay - 1) * pageW + x0).initialize(repeating: 0, count: span)
                    (dst + ay * pageW + x0).initialize(repeating: 0, count: span)
                    (dst + (ay + px + 1) * pageW + x0).initialize(repeating: 0, count: span)
                    (dst + (ay + side) * pageW + x0).initialize(repeating: 0, count: span)
                    for row in 0..<px {
                        let line = (ay + 1 + row) * pageW
                        dst[line + x0] = 0
                        dst[line + ax] = 0
                        (dst + line + ax + 1).update(from: src + row * px, count: px)
                        dst[line + ax + 1 + px] = 0
                        dst[line + ax + side] = 0
                    }
                }
            }
        }

        discardMaskSnapshotsLocked()
        let edges = SIMD4(ax - 1, ay - 1, ax + side + 1, ay + side + 1)
        if usesSparseMasksLocked(page), let position = SparseMaskSlot(x: ax + 1, y: ay + 1, w: px, h: px, padding: 2) {
            sparseMasks.pages[page].write(position, bytes: coverage)
            markMaskRowsLocked(page, edges: edges, exact: false)
        } else {
            if page == 0 {
                blitBordered(into: &pageZero.texels, pageW: targetWidth)
            } else {
                blitBordered(into: &overflowPages[page - 1].atlas.texels, pageW: targetWidth)
            }
            markMaskRowsLocked(page, edges: edges)
        }
        publishRawMaskWriteLocked(page, edges: edges)
    }

    private func evictPageLocked(_ page: Int) {
        guard sparseMasks.pages.indices.contains(page) else { return }
        // Drop our snapshot first so an unshared slab can be refilled in place.
        discardMaskSnapshotsLocked()
        sparseMasks.pages[page].evict()
        syncMaskGaugeLocked()
        evictionCandidates.removeAll(keepingCapacity: true)
        if !outlineMaskFills.isEmpty {
            outlineMaskFills.removeAll { Int($0.rect.y) / targetHeight == page }
            savedMaskPlan = nil
        }
        let p16 = UInt16(page)
        #if os(Windows)
        lastWindowsMask = nil
        #endif
        #if os(WASI) && canImport(CRuneDesktopText)
        if lastBrowserMask?.entry.page == p16 { lastBrowserMask = nil }
        browserWhiteRows.removeAll(keepingCapacity: true)
        if browserCoverage.indices.contains(page) { browserCoverage[page].reset() }
        #endif
        if !lcdOutlineMasks.isEmpty { lcdOutlineMasks = lcdOutlineMasks.filter { $0.value.page != p16 } }
        if !lcdGroupMasks.isEmpty { lcdGroupMasks = lcdGroupMasks.filter { $0.value.page != p16 } }
        #if canImport(CoreText) && canImport(CoreGraphics)
        glyphCache = glyphCache.filter { $0.value.entry.page != p16 }
        #endif
        portableGlyphCache = portableGlyphCache.filter { key, cached in
            #if os(Windows)
            if case .windowsMask(let sourcePage, _, _, _, _, _, _) = key, sourcePage == p16 { return false }
            #endif
            return cached.entry.page != p16
        }
        iconCache = iconCache.filter { $0.value.entry.page != p16 }
        clock &+= 1
        pageClock &+= 1
        resetsCount &+= 1
        maskPageEpochs[page] = resetsCount
        let age = clock
        let nextGen = allocPageGenLocked()
        if page == 0 {
            page0Dirty = nil
            page0Shelf.recycle(age: age)
            page0Gen = nextGen
        } else if page >= 1 && page <= overflowPages.count {
            overflowPages[page - 1].dirty = nil
            overflowPages[page - 1].shelf.recycle(age: age)
            overflowPages[page - 1].epoch = nextGen
        }
        generation &+= 1
        baseGeneration = generation
        // Resetting a raw shelf invalidates placements but leaves every texel intact.
        // Its next bitmap write still applies to the last published page. Discarding
        // deferred masks changes the materialized page, so their shelf starts a new revision.
        if sparseMasks.backing == .gpu || pageChanges[page]?.hasDeferredMasks == true {
            pageChanges[page] = PageChange(revision: generation, rawRevision: generation)
        }
    }

    /// Unconditionally clears every R8 page, color glyph entry, and cached outline mask plan
    /// (used for live font hot-reload).
    public func resetAll() {
        lock.lock()
        for page in 0...overflowPages.count {
            evictPageLocked(page)
        }
        // Every per-page increment cancels out of globalClock. A full
        // reset also discards color and outline placements with no page.
        clock &+= 1
        outlineResetEpoch = resetsCount
        colorGlyphCache.removeAll(keepingCapacity: true)
        colorGlyphByIndex.removeAll(keepingCapacity: true)
        colorGlyphBytes = 0
        replayedColors = []
        outlineMaskFills.removeAll(keepingCapacity: true)
        hasBGRFills = false
        outlineEpoch.step(.cleared)
        for sparse in sparseMasks.pages { sparse.fillReceipt = nil }
        savedMaskPlan = nil
        savedPagePlans = nil
        lcdOutlineMasks.removeAll(keepingCapacity: true)
        lcdGroupMasks.removeAll(keepingCapacity: true)
        generation &+= 1
        baseGeneration = generation
        lock.unlock()
    }

    /// Frees every glyph and icon mask page, placement map, fill queue and outline record,
    /// leaving one empty page with a fresh generation so no earlier placement or reusable slot
    /// matches again (`Atlas::release_masks`, upstream 72250ec39). Keeps the renderer's outline
    /// support and row limit, and the font smoothing / display settings. A hidden overlay calls
    /// this (through `TextSystem.releaseMasks()`) when it releases its GPU surface.
    public func releaseMasks() { releaseMasks(keepBacking: false) }

    private func releaseMasks(keepBacking: Bool) {
        lock.lock()
        frameCapacityMiss = false
        sparseMasks.release()
        if !keepBacking { sparseMasks.backing = .cpu }
        pageZero = R8Atlas(width: 1, height: 1)
        backingAllocated = false
        page0Dirty = nil
        overflowPages = []
        evictionCandidates = []
        #if canImport(CoreText) && canImport(CoreGraphics)
        glyphCache = [:]
        #endif
        portableGlyphCache = [:]
        iconCache = [:]
        colorGlyphCache = [:]
        colorGlyphByIndex = [:]
        colorGlyphBytes = 0
        replayedColors = []
        lcdOutlineMasks = [:]
        lcdGroupMasks = [:]
        outlineMaskFills = []
        hasBGRFills = false
        outlineEpoch.step(.cleared)
        savedMaskPlan = nil
        savedPagePlans = nil
        combinedSnapshot = nil
        publishedPages = nil
        #if os(Windows)
        lastWindowsMask = nil
        #endif
        #if os(WASI) && canImport(CRuneDesktopText)
        lastBrowserMask = nil
        lastBrowserGeometry = nil
        browserWhiteRows = [:]
        for i in browserCoverage.indices { browserCoverage[i].reset() }
        #endif
        clock &+= 1
        resetsCount &+= 1
        maskPageEpochs = [0: resetsCount]
        outlineResetEpoch = resetsCount
        page0Shelf.reset(age: clock)
        page0Gen = allocPageGenLocked()
        generation &+= 1
        baseGeneration = generation
        // The released page starts a new revision so no earlier patch applies to it.
        pageChanges = [0: PageChange(revision: generation, rawRevision: generation)]
        lock.unlock()
        outlineLock.withLock {
            if keepBacking { outlineStorage?.store.releaseKeepingBacking() }
            else { outlineStorage?.store.release() }
        }
    }

    private func growCPURowsLocked(needRows: Int) -> Int {
        let minRows = min(targetHeight, max(1, (Self.cpuStartBytes + targetWidth - 1) / max(1, targetWidth)))
        let want = min(targetHeight, max(minRows, needRows))
        var rows = 1
        while rows < want { rows <<= 1 }
        return min(rows, targetHeight)
    }

    private func ensureBackingLocked(page: Int = 0, needRows: Int = 1) {
        let rows = growCPURowsLocked(needRows: needRows)
        let neededBytes = rows * targetWidth
        if page == 0 {
            if !backingAllocated {
                pageZero = R8Atlas(width: targetWidth, height: rows, texels: [UInt8](repeating: 0, count: neededBytes))
                backingAllocated = true
            } else if pageZero.texels.count < neededBytes {
                pageZero.texels.append(contentsOf: repeatElement(0, count: neededBytes - pageZero.texels.count))
                pageZero.height = rows
            }
        } else {
            let idx = page - 1
            guard idx >= 0 && idx < overflowPages.count else { return }
            if overflowPages[idx].atlas.texels.count < neededBytes {
                overflowPages[idx].atlas.texels.append(contentsOf: repeatElement(0, count: neededBytes - overflowPages[idx].atlas.texels.count))
                overflowPages[idx].atlas.height = rows
            }
        }
    }

    #if os(Windows)
    /// Several glyph quads can sample one native tile. Correct the whole tile
    /// once per ink bucket so filtered glyphs still sample their actual neighbors.
    fileprivate func windowsMask(_ tile: SIMD4<Int32>, sourcePage: UInt16, bucket: UInt8, lcd: WindowsGlyphMask? = nil) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        let isLCD = lcd != nil
        let profile = _displayContext.profile
        let useCustomLUT = profile.osTextGamma != nil || profile.osEnhancedContrast != nil
            || (profile.oledMode && profile.halationCompensationEnabled)
        let gamma = profile.osTextGamma ?? 2.2
        let contrast = profile.osEnhancedContrast ?? 1.0
        let oledMode = profile.oledMode && profile.halationCompensationEnabled
        let gammaQ: UInt16 = useCustomLUT ? UInt16(clamping: Int((min(3.0, max(1.0, gamma)) * 20).rounded())) : 0
        let contrastQ: UInt16 = useCustomLUT ? UInt16(clamping: Int((min(1.0, max(0.0, contrast)) * 50).rounded())) : 0
        let maskBits = isLCD ? _displayContext.maskProfileBits : profile.cacheKeyBits
        let profileKey = SIMD3<UInt16>(maskBits, gammaQ, contrastQ)
        if let last = lastWindowsMask,
           last.sourcePage == sourcePage && last.tile == tile && last.bucket == bucket && last.lcd == isLCD
            && last.profileKey == profileKey {
            touchMaskLocked(last.entry)
            return last.entry
        }
        let key = PortableGlyphKey.windowsMask(
            sourcePage: sourcePage,
            tile: tile,
            bucket: bucket,
            lcd: isLCD,
            displayProfileBits: maskBits,
            gammaQ: gammaQ,
            contrastQ: contrastQ
        )
        if let index = portableGlyphCache.index(forKey: key) {
            accessCounter &+= 1
            portableGlyphCache.values[index].lastUsed = accessCounter
            portableGlyphCache.values[index].lastFrame = frameSequence
            let entry = portableGlyphCache.values[index].entry
            touchMaskLocked(entry)
            lastWindowsMask = LastWindowsMask(sourcePage: sourcePage, tile: tile, bucket: bucket, lcd: isLCD, profileKey: profileKey, entry: entry)
            return entry
        }
        let page = Int(sourcePage)
        guard page <= overflowPages.count else { return nil }
        let x = Int(tile.x), y = Int(tile.y), w = Int(tile.z), h = Int(tile.w)
        let table = useCustomLUT
            ? WindowsTextGamma.tables(gamma: gamma, contrast: contrast, oledMode: oledMode)[Int(bucket)]
            : WindowsTextGamma.tables[Int(bucket)]
        let packedWidth = w * (isLCD ? 3 : 1)
        guard packedWidth + 2 <= targetWidth else { return nil }
        let pixels: [UInt8]
        if let lcd {
            guard var rgb = lcd.rgb?(), rgb.count == packedWidth * h else { return nil }
            if _displayContext.usesBGRMask { SubpixelOrder.swapLCDBGR(&rgb) }
            table.withUnsafeBufferPointer { lut in
                rgb.withUnsafeMutableBufferPointer { buf in
                    let lutPtr = lut.baseAddress!
                    let p = buf.baseAddress!
                    for i in 0..<buf.count { p[i] = lutPtr[Int(p[i])] }
                }
            }
            pixels = rgb
        } else {
            let source = denseMaskPageLocked(page) ?? fullPageAtlasLocked(page)
            guard x >= 0, y >= 0, w > 0, h > 0, x + w <= source.width,
                  (y + h - 1) * source.width + x + w <= source.texels.count else { return nil }
            let srcWidth = source.width
            pixels = [UInt8](unsafeUninitializedCapacity: w * h) { dstBuf, outCount in
                source.texels.withUnsafeBufferPointer { srcBuf in
                    table.withUnsafeBufferPointer { lut in
                        let srcBase = srcBuf.baseAddress!
                        let dstBase = dstBuf.baseAddress!
                        let lutPtr = lut.baseAddress!
                        for row in 0..<h {
                            let s = srcBase + (y + row) * srcWidth + x
                            let d = dstBase + row * w
                            for col in 0..<w { d[col] = lutPtr[Int(s[col])] }
                        }
                    }
                }
                outCount = w * h
            }
        }
        touchLocked(page: sourcePage, texels: 0)
        guard let placed = allocateAndBlit(width: packedWidth, height: h, bitmap: pixels) else { return nil }
        let entry = Entry(uv: placed.uv, pixelSize: SIMD2(packedWidth, h), bearingPx: .zero,
                          page: placed.page, pixelOrigin: placed.origin)
        accessCounter &+= 1
        portableGlyphCache[key] = (entry, accessCounter, frameSequence)
        lastWindowsMask = LastWindowsMask(sourcePage: sourcePage, tile: tile, bucket: bucket, lcd: isLCD, profileKey: profileKey, entry: entry)
        evictLRUIfNeededLocked()
        return entry
    }
    #endif

    private func placeLocked(width bw: Int, height bh: Int) -> (page: Int, x: Int, y: Int)? {
        guard bw > 0, bh > 0 else { return nil }
        guard bw <= targetWidth - 2, bh <= targetHeight - 2 else {
            LaunchMarks.textMissed()
            return nil
        }
        let total = 1 + overflowPages.count

        // 1. Non-full pages first.
        for p in 0..<total {
            if !shelfLocked(p).full {
                let pos: (Int, Int)?
                if p == 0 {
                    pos = page0Shelf.alloc(w: bw, h: bh)
                } else {
                    pos = overflowPages[p - 1].shelf.alloc(w: bw, h: bh)
                }
                if let (x, y) = pos {
                    return (p, x, y)
                }
            }
        }
        // 2. Shelf tails on full pages for small glyphs before opening or resetting a page.
        for p in 0..<total {
            let pos: (Int, Int)?
            if p == 0 {
                pos = page0Shelf.alloc(w: bw, h: bh)
            } else {
                pos = overflowPages[p - 1].shelf.alloc(w: bw, h: bh)
            }
            if let (x, y) = pos {
                return (p, x, y)
            }
        }
        // 3. Recycle an idle page (untouched in both the last frame and this frame).
        if let p = (0..<total)
            .filter({ p in
                let s = shelfLocked(p)
                return s.used == .idle && s.nonEmpty
            })
            .min(by: { shelfLocked($0).age < shelfLocked($1).age }) {
            evictPageLocked(p)
            let pos = p == 0 ? page0Shelf.alloc(w: bw, h: bh) : overflowPages[p - 1].shelf.alloc(w: bw, h: bh)
            if let (x, y) = pos {
                return (p, x, y)
            }
        }
        // 4. During a frame, today's live area is still zero on all candidates.
        // Prefer the least-used page of the preceding frame, then the oldest.
        if total >= steadyPages,
           let p = (0..<total)
            .filter({ p in
                let s = shelfLocked(p)
                return s.used != .thisFrame && s.nonEmpty
            })
            .min(by: {
                let a = shelfLocked($0), b = shelfLocked($1)
                return (a.previousLiveTexels, a.age) < (b.previousLiveTexels, b.age)
            }) {
            evictPageLocked(p)
            let pos = p == 0 ? page0Shelf.alloc(w: bw, h: bh) : overflowPages[p - 1].shelf.alloc(w: bw, h: bh)
            if let (x, y) = pos {
                return (p, x, y)
            }
        }
        // 5. Grow overflow page up to MAX_OVERFLOW_PAGES.
        if total < Self.maxOverflowPages {
            clock &+= 1
            pageClock &+= 1
            let epoch = allocPageGenLocked()
            var newPage = AtlasPageState(width: targetWidth, height: targetHeight, age: clock, epoch: epoch)
            if let (x, y) = newPage.shelf.alloc(w: bw, h: bh) {
                overflowPages.append(newPage)
                sparseMasks.appendPage()
                return (overflowPages.count, x, y)
            }
        }
        // Every page is referenced this frame. Keep previously emitted
        // quads valid and wait for a complete frame before marking text ready.
        missesCount &+= 1
        frameCapacityMiss = true
        LaunchMarks.textMissed()
        return nil
    }

    private func allocateAndBlit(width bw: Int, height bh: Int, bitmap: [UInt8]?) -> (uv: SIMD4<Float>, page: UInt16, origin: SIMD2<Int>)? {
        guard let (page, dstX, dstY) = placeLocked(width: bw, height: bh) else {
            return nil
        }

        discardMaskSnapshotsLocked()
        let pageW = targetWidth
        let pageH = targetHeight
        if let bitmap {
            writeMaskLocked(page, x: dstX, y: dstY, w: bw, h: bh, bitmap: bitmap)
            syncMaskGaugeLocked()
        }
        rasterizedCount &+= 1
        generation &+= 1
        if bitmap != nil { baseGeneration = generation }
        sparseMasks.pages[page].didWrite()
        pageChanges[page, default: PageChange()].write(
            SIMD4(dstX - 1, dstY - 1, dstX + bw + 1, dstY + bh + 1), generation: generation, raw: bitmap != nil
        )

        let invW = 1.0 / Float(pageW)
        let invH = 1.0 / Float(pageH)
        let uv = SIMD4<Float>(
            Float(dstX) * invW,
            Float(dstY) * invH,
            Float(dstX + bw) * invW,
            Float(dstY + bh) * invH
        )
        return (uv, UInt16(page), SIMD2<Int>(dstX, dstY))
    }

    private func queueMaskLocked(_ entry: Entry, fill: OutlineFillParams, crop: SIMD4<Int>? = nil) {
        let y = Int(entry.page) * targetHeight + entry.pixelOrigin.y
        let rect = SIMD4(UInt32(entry.pixelOrigin.x), UInt32(y), UInt32(entry.pixelSize.x), UInt32(entry.pixelSize.y))
        var job = QueuedOutlineFill(rect: rect, fill: fill)
        job.crop = crop
        outlineMaskFills.append(job)
        hasBGRFills = hasBGRFills || fill.isLCDBGR
        outlineEpoch.step(.fillQueued)
        sparseMasks.pages[Int(entry.page)].fillReceipt = nil
        sparseMasks.pages[Int(entry.page)].pendingFills.insert(SIMD2(rect.x, UInt32(entry.pixelOrigin.y)))
    }

    /// Places a gray or RGB coverage recipe. CPU users get a complete bitmap
    /// immediately; an attached GPU can rasterize the same mask when first read.
    internal func placeOutlineMask(width: Int, height: Int, fill: OutlineFillParams) -> Entry? {
        guard width > 0 && height > 0 && width <= targetWidth - 2 && height <= targetHeight - 2 else { return nil }
        let deferred = lock.withLock { deferOutlineMasks }
        let start = deferred ? 0 : RuneExecutionContext.uptimeNanoseconds
        let bytes: [UInt8]? = deferred ? nil : withOutlineStore { store in
            OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0,
                                       width: UInt32(width), height: UInt32(height))
        }
        return lock.withLock {
            let copyStart = deferred ? 0 : RuneExecutionContext.uptimeNanoseconds
            guard let placed = allocateAndBlit(width: width, height: height, bitmap: bytes) else { return nil }
            let entry = Entry(uv: placed.uv, pixelSize: SIMD2(width, height), bearingPx: .zero,
                              page: placed.page, pixelOrigin: placed.origin)
            if deferred {
                queueMaskLocked(entry, fill: fill)
            } else {
                fillStats.masks &+= 1
                fillStats.texels &+= UInt64(width * height)
                fillStats.coverNs &+= copyStart - start
                fillStats.copyNs &+= RuneExecutionContext.uptimeNanoseconds - copyStart
            }
            return entry
        }
    }
    /// Each displayed subpixel pixel samples three adjacent R8 texels horizontally (`3*w × h`,
    /// coverage modes `3/5/6` for 1D RGB/BGR or `10/11/12` for non-parity 2D geometries in `[R, G, B]`
    /// order) or vertically (`w × 3*h`, coverage modes `7/8/9`). Warm draws keep the tripled tile until
    /// its page or outline generation is recycled. Parity-dependent 2D geometries (e.g. PenTile RGGB
    /// diamond with `checkerboardParityFlip == true`) return `nil` so callers emit direct screen-space
    /// outlines (`border.w = 2, uv.x = 5`). Supports both single-glyph uncropped outlines and
    /// multi-glyph / cropped resting desktop `TextOutlineGroup`s.
    internal func lcdMask(
        for group: TextOutlineGroup,
        layout: DisplaySubpixelLayout = .rgb,
        filter: LcdFilterMode = .box3,
        geometry: SubpixelGeometryDescriptor? = nil
    ) -> Entry? {
        let coverage = lcdOutlineCoverageMode(layout: layout, filter: filter)
        guard coverage != 0,
              let w = Int(exactly: group.size.x), let h = Int(exactly: group.size.y),
              w > 0, h > 0, !group.glyphs.isEmpty else { return nil }
        let is2D = layout.is2DNonStripe
        let resolvedGeom: SubpixelGeometryDescriptor?
        if is2D {
            resolvedGeom = geometry ?? lock.withLock { _displayContext.profile.subpixelGeometry } ?? layout.effectiveGeometry()
            guard let g = resolvedGeom, !g.checkerboardParityFlip else { return nil }
        } else {
            resolvedGeom = nil
        }
        let subpixel2D = resolvedGeom?.toOutlineSubpixel2D(forCachedAtlas: true) ?? .none
        let geomHash: UInt32 = resolvedGeom?.stableHash32 ?? 0
        let horiz = layout.isHorizontal || is2D
        let vert = layout.isVertical
        let packedW = horiz ? w * 3 : w
        let packedH = vert ? h * 3 : h
        guard packedW <= targetWidth - 2, packedH <= targetHeight - 2 else { return nil }

        // The deferred GPU fill writes spatial triples. Channel-ordered BGR tiles
        // must be permuted once, before caching and any subsequent readback.
        func rasterLocked(_ store: OutlineStore, _ fill: OutlineFillParams) -> [UInt8]? {
            let swap = layout == .bgr && _displayContext.usesBGRMask && !fill.isLCDBGR
            guard swap || !deferOutlineMasks || (fill.isLCDBGR && cpuMaskPool == nil && store.support != .masksOnly)
            else { return nil }
            var bytes = OutlineMaskFiller.fillMask(store: store, fill: fill, atX: 0, atY: 0,
                                                   width: UInt32(packedW), height: UInt32(packedH))
            if swap { SubpixelOrder.swapLCDBGR(&bytes) }
            return bytes
        }

        // Fast path: single uncropped outline glyph (covers standard macOS/single-glyph cached draws).
        if group.glyphs.count == 1, let part = group.glyphs.first,
           part.outline.coverage != 1,
           part.rect == SIMD4(0, 0, group.size.x, group.size.y) {
            let o = part.outline
            return lock.withLock {
                let profileBits = _displayContext.maskProfileBits
                let key = TextOutlineMaskKey(
                    generation: group.generation, record: o.record, hint: o.hint, size: SIMD2(w, h),
                    pen: o.pen, scale: o.scale, radius: o.radius, coverage: coverage,
                    displayProfileBits: profileBits, geometryHash: geomHash
                )
                if let hit = lcdOutlineMasks[key] {
                    touchMaskLocked(hit)
                    return hit
                }
                let packedPen = SIMD2(horiz ? 3 * o.pen.x : o.pen.x, vert ? 3 * o.pen.y : o.pen.y)
                let fill = OutlineFillParams(record: o.record, hint: o.hint, scale: o.scale, radius: o.radius,
                                             pen: packedPen,
                                             coverage: layout == .bgr && _displayContext.usesBGRMask && coverage == COVERAGE_LCD_RGB
                                                ? COVERAGE_LCD_BGR : coverage,
                                             subpixel2D: subpixel2D)
                let start = RuneExecutionContext.uptimeNanoseconds
                let mask: (valid: Bool, bytes: [UInt8]?) = withOutlineStore { store in
                    guard store.generation == group.generation else { return (false, nil) }
                    return (true, rasterLocked(store, fill))
                }
                let covered = RuneExecutionContext.uptimeNanoseconds
                guard mask.valid, let placed = allocateAndBlit(width: packedW, height: packedH, bitmap: mask.bytes) else { return nil }
                let entry = Entry(uv: placed.uv, pixelSize: SIMD2(packedW, packedH), bearingPx: .zero,
                                  page: placed.page, pixelOrigin: placed.origin)
                if mask.bytes == nil {
                    queueMaskLocked(entry, fill: fill)
                } else {
                    fillStats.masks &+= 1
                    fillStats.texels &+= UInt64(packedW * packedH)
                    fillStats.coverNs &+= covered - start
                    fillStats.copyNs &+= RuneExecutionContext.uptimeNanoseconds - covered
                }
                lcdOutlineMasks[key] = entry
                return entry
            }
        }

        // General path: multi-glyph or cropped resting desktop TextOutlineGroup packed via DesktopOutlineTile.
        guard group.glyphs.allSatisfy({ $0.outline.coverage != 1 }),
              let tile = DesktopOutlineTile(
                group: group, logicalWidth: w, logicalHeight: h,
                lcdCoverage: coverage, subpixel2D: subpixel2D
              ) else {
            return nil
        }
        return lock.withLock {
            let profileBits = _displayContext.maskProfileBits
            let key = TextOutlineGroupMaskKey(
                group: group, coverage: coverage, displayProfileBits: profileBits, geometryHash: geomHash
            )
            if let hit = lcdGroupMasks[key] {
                touchMaskLocked(hit)
                return hit
            }
            let start = RuneExecutionContext.uptimeNanoseconds
            let mask: (fill: OutlineFillParams, bytes: [UInt8]?)? = withOutlineStore { store in
                guard store.generation == group.generation, let fill = store.fill(for: tile) else { return nil }
                return (fill, rasterLocked(store, fill))
            }
            let covered = RuneExecutionContext.uptimeNanoseconds
            guard let mask, let placed = allocateAndBlit(width: packedW, height: packedH, bitmap: mask.bytes) else { return nil }
            let entry = Entry(uv: placed.uv, pixelSize: SIMD2(packedW, packedH), bearingPx: .zero,
                              page: placed.page, pixelOrigin: placed.origin)
            if mask.bytes == nil {
                queueMaskLocked(entry, fill: mask.fill)
            } else {
                fillStats.masks &+= 1
                fillStats.texels &+= UInt64(packedW * packedH)
                fillStats.coverNs &+= covered - start
                fillStats.copyNs &+= RuneExecutionContext.uptimeNanoseconds - covered
            }
            lcdGroupMasks[key] = entry
            return entry
        }
    }

    /// Directly packs an arbitrary R8 mask onto the shelf pages (matching `Atlas::put` in `atlas.rs:429`).
    public func placeMask(width bw: Int, height bh: Int, bitmap: [UInt8]) -> Entry? {
        guard bw > 0, bh > 0, bw <= bitmap.count / bh else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let placed = allocateAndBlit(width: bw, height: bh, bitmap: bitmap) else {
            return nil
        }
        return Entry(
            uv: placed.uv,
            pixelSize: SIMD2<Int>(bw, bh),
            bearingPx: .zero,
            page: placed.page,
            pixelOrigin: placed.origin
        )
    }

    private func blitWithGutter(
        into texels: inout [UInt8],
        pageWidth: Int,
        dstX: Int,
        dstY: Int,
        bw: Int,
        bh: Int,
        bitmap: [UInt8]
    ) {
        let x0 = dstX - 1
        let span = bw + 2
        texels.withUnsafeMutableBufferPointer { dstBuf in
            bitmap.withUnsafeBufferPointer { srcBuf in
                let dst = dstBuf.baseAddress!
                let src = srcBuf.baseAddress!
                (dst + (dstY - 1) * pageWidth + x0).initialize(repeating: 0, count: span)
                for row in 0..<bh {
                    let line = (dstY + row) * pageWidth
                    dst[line + x0] = 0
                    (dst + line + dstX).update(from: src + row * bw, count: bw)
                    dst[line + dstX + bw] = 0
                }
                (dst + (dstY + bh) * pageWidth + x0).initialize(repeating: 0, count: span)
            }
        }
    }

    private func evictLRUIfNeededLocked() {
        var total = portableGlyphCache.count + iconCache.count + colorGlyphCache.count
        #if canImport(CoreText) && canImport(CoreGraphics)
        total += glyphCache.count
        #endif
        guard total > maxCachedEntries else { return }
        #if os(Windows)
        lastWindowsMask = nil
        #endif
        if accessCounter < lastEvictionScan { evictionCandidates.removeAll(keepingCapacity: true) }
        while total > maxCachedEntries {
            if evictionCandidates.isEmpty { collectOldestGlyphsLocked(total: total) }
            let candidate = evictionCandidates.removeLast()
            // A queued key may have been read, rerasterized, or evicted with its atlas page.
            switch candidate.key {
            case .portable(let key):
                guard let index = portableGlyphCache.index(forKey: key),
                      portableGlyphCache.values[index].lastUsed == candidate.lastUsed else { continue }
                portableGlyphCache.remove(at: index)
            case .icon(let key):
                guard let index = iconCache.index(forKey: key),
                      iconCache.values[index].lastUsed == candidate.lastUsed else { continue }
                iconCache.remove(at: index)
            #if canImport(CoreText) && canImport(CoreGraphics)
            case .glyph(let key):
                guard let index = glyphCache.index(forKey: key),
                      glyphCache.values[index].lastUsed == candidate.lastUsed else { continue }
                glyphCache.remove(at: index)
            #endif
            case .color(let key):
                guard let index = colorGlyphCache.index(forKey: key),
                      colorGlyphCache.values[index].lastUsed == candidate.lastUsed else { continue }
                let removed = colorGlyphCache.remove(at: index).value.entry
                colorGlyphByIndex.removeValue(forKey: removed.index)
                colorGlyphBytes = max(0, colorGlyphBytes - removed.rgba.count)
            }
            total -= 1
        }
    }

    private func collectOldestGlyphsLocked(total: Int) {
        var ages: [UInt64] = []
        ages.reserveCapacity(total)
        for entry in portableGlyphCache.values { ages.append(entry.lastUsed) }
        for entry in iconCache.values { ages.append(entry.lastUsed) }
        for entry in colorGlyphCache.values { ages.append(entry.lastUsed) }
        #if canImport(CoreText) && canImport(CoreGraphics)
        for entry in glyphCache.values { ages.append(entry.lastUsed) }
        #endif
        ages.sort()
        let cutoff = ages[min(ages.count, 128) - 1]
        for (key, entry) in portableGlyphCache where entry.lastUsed <= cutoff {
            evictionCandidates.append((.portable(key), entry.lastUsed))
        }
        for (key, entry) in iconCache where entry.lastUsed <= cutoff {
            evictionCandidates.append((.icon(key), entry.lastUsed))
        }
        for (key, entry) in colorGlyphCache where entry.lastUsed <= cutoff {
            evictionCandidates.append((.color(key), entry.lastUsed))
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        for (key, entry) in glyphCache where entry.lastUsed <= cutoff {
            evictionCandidates.append((.glyph(key), entry.lastUsed))
        }
        #endif
        evictionCandidates.sort { $0.lastUsed > $1.lastUsed }
        lastEvictionScan = accessCounter
    }

    private func cachedColorGlyphLocked(_ key: ColorGlyphKey) -> ColorGlyphEntry? {
        guard let index = colorGlyphCache.index(forKey: key) else { return nil }
        accessCounter &+= 1
        colorGlyphCache.values[index].lastUsed = accessCounter
        colorGlyphCache.values[index].lastFrame = frameSequence
        return colorGlyphCache.values[index].entry
    }

    private func storeColorGlyph(key: ColorGlyphKey?, size: SIMD2<Int>, bearing: SIMD2<Float>,
                                 pixels: Data) -> ColorGlyphEntry {
        guard let key else { return ColorGlyphEntry(pixelSize: size, bearingPx: bearing, rgba: pixels) }
        return lock.withLock {
            if let cached = cachedColorGlyphLocked(key) { return cached }
            let index = nextColorGlyphIndex
            nextColorGlyphIndex &+= 1
            if nextColorGlyphIndex == 0 { nextColorGlyphIndex = 1 }
            let entry = ColorGlyphEntry(index: index, pixelSize: size, bearingPx: bearing, rgba: pixels)
            accessCounter &+= 1
            colorGlyphCache[key] = (entry, accessCounter, frameSequence)
            colorGlyphByIndex[index] = entry
            colorGlyphBytes += pixels.count
            maskSession.colorPlaced &+= 1
            evictColorGlyphBudgetLocked(preserving: key)
            evictLRUIfNeededLocked()
            return entry
        }
    }

    private func evictColorGlyphBudgetLocked(preserving keepKey: ColorGlyphKey) {
        while colorGlyphBytes > maxColorGlyphBytes {
            var oldestKey: ColorGlyphKey?
            var oldestSeq: UInt64 = .max
            for (k, v) in colorGlyphCache where k != keepKey {
                if oldestKey == nil || v.lastUsed < oldestSeq {
                    oldestKey = k
                    oldestSeq = v.lastUsed
                }
            }
            guard let victim = oldestKey, let removed = colorGlyphCache.removeValue(forKey: victim) else {
                break
            }
            evictionCandidates.removeAll(keepingCapacity: true)
            colorGlyphByIndex.removeValue(forKey: removed.entry.index)
            colorGlyphBytes = max(0, colorGlyphBytes - removed.entry.rgba.count)
        }
    }

    #if canImport(CoreGraphics)
    internal static func parseSVGPath(_ d: String) -> CGPath {
        let path = CGMutablePath()
        var tokens: [String] = []
        var cur = ""
        for ch in d {
            if (ch == "e" || ch == "E"), !cur.isEmpty, cur != "-", cur != "." {
                cur.append(ch)
            } else if ch.isLetter {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
                tokens.append(String(ch))
            } else if ch == "," || ch.isWhitespace {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
            } else if ch == "-" && !cur.isEmpty && cur.last != "e" && cur.last != "E" {
                tokens.append(cur)
                cur = "-"
            } else if ch == "." && cur.contains(".") && cur.last != "e" && cur.last != "E" {
                tokens.append(cur)
                cur = "."
            } else {
                cur.append(ch)
            }
        }
        if !cur.isEmpty { tokens.append(cur) }

        var idx = 0
        var cx: CGFloat = 0
        var cy: CGFloat = 0
        var sx: CGFloat = 0
        var sy: CGFloat = 0
        var lastC2X: CGFloat = 0
        var lastC2Y: CGFloat = 0
        var lastQX: CGFloat = 0
        var lastQY: CGFloat = 0
        var prevCmd: Character = "M"
        var cmd: Character = "M"

        func nextNum() -> CGFloat? {
            guard idx < tokens.count, let v = Double(tokens[idx]) else { return nil }
            idx += 1
            return CGFloat(v)
        }

        while idx < tokens.count {
            let startIdx = idx
            let tok = tokens[idx]
            if tok.count == 1, let first = tok.first, first.isLetter {
                cmd = first
                idx += 1
                if cmd == "Z" || cmd == "z" {
                    path.closeSubpath()
                    cx = sx; cy = sy
                    prevCmd = cmd
                    continue
                }
            }
            var parsed = true
            switch cmd {
            case "M":
                guard let x = nextNum(), let y = nextNum() else { parsed = false; break }
                cx = x; cy = y; sx = x; sy = y
                path.move(to: CGPoint(x: cx, y: cy))
                prevCmd = "M"
                cmd = "L"
            case "m":
                guard let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                cx += dx; cy += dy; sx = cx; sy = cy
                path.move(to: CGPoint(x: cx, y: cy))
                prevCmd = "m"
                cmd = "l"
            case "L":
                guard let x = nextNum(), let y = nextNum() else { parsed = false; break }
                cx = x; cy = y
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "l":
                guard let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                cx += dx; cy += dy
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "H":
                guard let x = nextNum() else { parsed = false; break }
                cx = x
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "h":
                guard let dx = nextNum() else { parsed = false; break }
                cx += dx
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "V":
                guard let y = nextNum() else { parsed = false; break }
                cy = y
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "v":
                guard let dy = nextNum() else { parsed = false; break }
                cy += dy
                path.addLine(to: CGPoint(x: cx, y: cy))
                prevCmd = cmd
            case "C":
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { parsed = false; break }
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
                lastC2X = x2; lastC2Y = y2
                cx = x; cy = y
                prevCmd = cmd
            case "c":
                guard let dx1 = nextNum(), let dy1 = nextNum(),
                      let dx2 = nextNum(), let dy2 = nextNum(),
                      let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                let x2 = cx + dx2, y2 = cy + dy2
                path.addCurve(
                    to: CGPoint(x: cx + dx, y: cy + dy),
                    control1: CGPoint(x: cx + dx1, y: cy + dy1),
                    control2: CGPoint(x: x2, y: y2)
                )
                lastC2X = x2; lastC2Y = y2
                cx += dx; cy += dy
                prevCmd = cmd
            case "S":
                guard let x2 = nextNum(), let y2 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { parsed = false; break }
                let isCubicPrev = (prevCmd == "C" || prevCmd == "c" || prevCmd == "S" || prevCmd == "s")
                let x1 = isCubicPrev ? (2 * cx - lastC2X) : cx
                let y1 = isCubicPrev ? (2 * cy - lastC2Y) : cy
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
                lastC2X = x2; lastC2Y = y2
                cx = x; cy = y
                prevCmd = cmd
            case "s":
                guard let dx2 = nextNum(), let dy2 = nextNum(),
                      let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                let isCubicPrev = (prevCmd == "C" || prevCmd == "c" || prevCmd == "S" || prevCmd == "s")
                let x1 = isCubicPrev ? (2 * cx - lastC2X) : cx
                let y1 = isCubicPrev ? (2 * cy - lastC2Y) : cy
                let x2 = cx + dx2, y2 = cy + dy2
                path.addCurve(to: CGPoint(x: cx + dx, y: cy + dy), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
                lastC2X = x2; lastC2Y = y2
                cx += dx; cy += dy
                prevCmd = cmd
            case "Q":
                guard let x1 = nextNum(), let y1 = nextNum(),
                      let x = nextNum(), let y = nextNum() else { parsed = false; break }
                path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: x1, y: y1))
                lastQX = x1; lastQY = y1
                cx = x; cy = y
                prevCmd = cmd
            case "q":
                guard let dx1 = nextNum(), let dy1 = nextNum(),
                      let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                let qx = cx + dx1, qy = cy + dy1
                path.addQuadCurve(to: CGPoint(x: cx + dx, y: cy + dy), control: CGPoint(x: qx, y: qy))
                lastQX = qx; lastQY = qy
                cx += dx; cy += dy
                prevCmd = cmd
            case "T":
                guard let x = nextNum(), let y = nextNum() else { parsed = false; break }
                let isQuadPrev = (prevCmd == "Q" || prevCmd == "q" || prevCmd == "T" || prevCmd == "t")
                let qx = isQuadPrev ? (2 * cx - lastQX) : cx
                let qy = isQuadPrev ? (2 * cy - lastQY) : cy
                path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: qx, y: qy))
                lastQX = qx; lastQY = qy
                cx = x; cy = y
                prevCmd = cmd
            case "t":
                guard let dx = nextNum(), let dy = nextNum() else { parsed = false; break }
                let isQuadPrev = (prevCmd == "Q" || prevCmd == "q" || prevCmd == "T" || prevCmd == "t")
                let qx = isQuadPrev ? (2 * cx - lastQX) : cx
                let qy = isQuadPrev ? (2 * cy - lastQY) : cy
                path.addQuadCurve(to: CGPoint(x: cx + dx, y: cy + dy), control: CGPoint(x: qx, y: qy))
                lastQX = qx; lastQY = qy
                cx += dx; cy += dy
                prevCmd = cmd
            case "A", "a":
                guard let rxRaw = nextNum(), let ryRaw = nextNum(),
                      let rotDeg = nextNum(),
                      let largeArc = nextNum(), let sweep = nextNum(),
                      let xArg = nextNum(), let yArg = nextNum() else { parsed = false; break }
                let ex = (cmd == "a") ? cx + xArg : xArg
                let ey = (cmd == "a") ? cy + yArg : yArg
                Self.addSVGArc(
                    to: path,
                    from: CGPoint(x: cx, y: cy),
                    to: CGPoint(x: ex, y: ey),
                    rx: abs(rxRaw),
                    ry: abs(ryRaw),
                    xAxisRotationDeg: rotDeg,
                    largeArc: largeArc != 0,
                    sweep: sweep != 0
                )
                cx = ex; cy = ey
                prevCmd = cmd
            default:
                idx += 1
            }
            if !parsed && idx == startIdx {
                idx += 1
            }
        }
        return path
    }

    private static func addSVGArc(
        to path: CGMutablePath,
        from p0: CGPoint,
        to p1: CGPoint,
        rx rxIn: CGFloat,
        ry ryIn: CGFloat,
        xAxisRotationDeg: CGFloat,
        largeArc: Bool,
        sweep: Bool
    ) {
        if hypot(p1.x - p0.x, p1.y - p0.y) < 1e-6 { return }
        if rxIn < 1e-6 || ryIn < 1e-6 {
            path.addLine(to: p1)
            return
        }
        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = cos(phi)
        let sinPhi = sin(phi)
        let dx2 = (p0.x - p1.x) * 0.5
        let dy2 = (p0.y - p1.y) * 0.5
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        var rx = rxIn
        var ry = ryIn
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 {
            let s = sqrt(lambda)
            rx *= s
            ry *= s
        }

        let rx2 = rx * rx
        let ry2 = ry * ry
        let x1p2 = x1p * x1p
        let y1p2 = y1p * y1p
        let denom = rx2 * y1p2 + ry2 * x1p2
        if denom < 1e-12 {
            path.addLine(to: p1)
            return
        }
        let num = max(0.0, rx2 * ry2 - denom)
        let factor = sqrt(num / denom) * (largeArc == sweep ? -1.0 : 1.0)
        let cxp = factor * (rx * y1p / ry)
        let cyp = factor * -(ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) * 0.5
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) * 0.5

        func vecAngle(ux: CGFloat, uy: CGFloat, vx: CGFloat, vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            if len < 1e-12 { return 0 }
            let ratio = max(-1.0, min(1.0, dot / len))
            let ang = acos(ratio)
            return (ux * vy - uy * vx) < 0 ? -ang : ang
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry
        let theta1 = vecAngle(ux: 1, uy: 0, vx: ux, vy: uy)
        var dTheta = vecAngle(ux: ux, uy: uy, vx: vx, vy: vy)
        if !sweep && dTheta > 0 { dTheta -= 2.0 * .pi }
        if sweep && dTheta < 0 { dTheta += 2.0 * .pi }

        let segs = max(1, Int(ceil(abs(dTheta) / (.pi / 2.0))))
        let delta = dTheta / CGFloat(segs)
        let alpha = (4.0 / 3.0) * tan(delta * 0.25)

        var t1 = theta1
        for _ in 0..<segs {
            let t2 = t1 + delta
            let cos1 = cos(t1), sin1 = sin(t1)
            let cos2 = cos(t2), sin2 = sin(t2)
            let e1x = cos1 - alpha * sin1, e1y = sin1 + alpha * cos1
            let e2x = cos2 + alpha * sin2, e2y = sin2 - alpha * cos2

            func mapPt(_ px: CGFloat, _ py: CGFloat) -> CGPoint {
                let sx = px * rx
                let sy = py * ry
                return CGPoint(
                    x: cosPhi * sx - sinPhi * sy + cx,
                    y: sinPhi * sx + cosPhi * sy + cy
                )
            }
            path.addCurve(to: mapPt(cos2, sin2), control1: mapPt(e1x, e1y), control2: mapPt(e2x, e2y))
            t1 = t2
        }
    }
    #endif
    private let colorGlyphLease = TextMemory.atlas.track(0)
    internal var trackedColorGlyphBytes: Int { Int(colorGlyphLease.bytes) }
    #if DEBUG && !os(WASI)
    var fillRecorder = OutlineFillRecorder.process
    #endif
    private var maskSession = MaskSession()
    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    private var maskFonts = MaskFontRegistry()
    #endif
    #if os(WASI) && canImport(CRuneDesktopText)
    private var browserWhiteRows: [DesktopMaskKey: (style: Int32, columns: Range<Int>, encoded: Int32)] = [:]
    #endif

}

// MARK: - Sparse mask backing

extension GlyphAtlas {
    public var backing: AtlasBacking { lock.withLock { sparseMasks.backing } }

    /// Resident CPU allocations, including packed masks and their slot tables.
    public var cpuBytes: Int { lock.withLock { maskBytesLocked() } }
    internal var trackedMaskBytes: Int { lock.withLock { sparseMasks.measuredBytes } }

    public func hasSparseMasks(_ page: Int) -> Bool {
        lock.withLock { sparseMasks.pages.indices.contains(page) && sparseMasks.pages[page].hasMasks }
    }

    /// Distinguishes physical page reuse from ordinary writes to the same shelf.
    public func pageEpoch(_ page: Int) -> UInt64 {
        guard let index = UInt16(exactly: page) else { return 0 }
        return pageGen(index)
    }

    /// Latest resident glyph, icon or outline placement. Resends keep this revision.
    public func pageContentRev(_ page: Int) -> UInt64 {
        lock.withLock {
            sparseMasks.pages.indices.contains(page) ? sparseMasks.pages[page].contentRevision : 0
        }
    }

    /// Highest revision for which every dirty bitmap and pending outline has been drained.
    public func pageDrainedRev(_ page: Int) -> UInt64 {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return 0 }
            acceptSparseUploadsLocked(page)
            return sparseMasks.pages[page].drainedRevision
        }
    }

    public func pageHasPendingFills(_ page: Int) -> Bool {
        lock.withLock { sparseMasks.pages.indices.contains(page) && !sparseMasks.pages[page].pendingFills.isEmpty }
    }

    public func pageNeedsFullResend(_ page: Int) -> Bool {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return false }
            acceptSparseUploadsLocked(page)
            let sparse = sparseMasks.pages[page]
            return sparse.fullResend || sparse.resentByAtlas
        }
    }

    public func pageNeedsUpload(_ page: Int) -> Bool {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return false }
            acceptSparseUploadsLocked(page)
            return dirtyRowsLocked(page) != nil || sparseMasks.pages[page].pendingWork
        }
    }

    /// The alpha plane in shelf coordinates, without allocating an unused
    /// texture tail. Deferred analytic fills are available from `atlases`.
    public func readPageAlpha(_ page: Int) -> [UInt8] {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return [] }
            if let raw = denseMaskPageLocked(page) { return raw.texels }
            let sparse = sparseMasks.pages[page]
            let rows = max(dirtyRowsLocked(page)?.1 ?? 0, shelfLocked(page).usedRows()?.1 ?? 0, sparse.requiredRows)
            guard rows > 0 else { return [] }
            return sparse.snapshot(width: targetWidth, height: rows).makeTexels()
        }
    }

    public func setBacking(_ backing: AtlasBacking) {
        lock.withLock {
            sparseMasks.backing = backing
            for page in sparseMasks.pages.indices {
                acceptSparseUploadsLocked(page)
                switch backing {
                case .cpu:
                    // A CPU painter cannot reference device-only placements.
                    // Older captured frames retain their own recovery sources.
                    evictSettledMasksLocked(page: page, rows: 0..<targetHeight)
                    mergeSparseLocked(page)
                case .gpu: releaseCPUPageLocked(page)
                }
            }
            syncMaskGaugeLocked()
        }
    }

    public func releaseCPUPages() { setBacking(.gpu) }

    public func mergeSparseIntoCPUPage(_ page: Int) {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return }
            mergeSparseLocked(page)
            syncMaskGaugeLocked()
        }
    }

    public func ensurePageRows(_ page: Int, needRows: Int) {
        guard needRows > 0 else { return }
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return }
            mergeSparseLocked(page)
            ensureBackingLocked(page: page, needRows: needRows)
            syncMaskGaugeLocked()
        }
    }

    /// Writes rows owned by the caller. Existing GPU slots are restored before
    /// the edit, and this page stays CPU-backed until its shelf is recycled.
    /// The buffer is valid only during `write`, which runs under the atlas lock.
    @discardableResult
    public func withMutablePageData(
        _ page: Int, dirtyRows: Range<Int>, _ write: (UnsafeMutableBufferPointer<UInt8>) -> Void
    ) -> Bool {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page), !dirtyRows.isEmpty,
                  dirtyRows.lowerBound >= 0, dirtyRows.upperBound <= targetHeight else { return false }
            mergeSparseLocked(page)
            ensureBackingLocked(page: page, needRows: dirtyRows.upperBound)
            let sparse = sparseMasks.pages[page]
            sparse.external = true
            sparse.recordOverwrite()
            sparse.dirtyRect = nil
            discardMaskSnapshotsLocked()
            if page == 0 {
                pageZero.texels.withUnsafeMutableBufferPointer { write($0) }
            } else {
                overflowPages[page - 1].atlas.texels.withUnsafeMutableBufferPointer { write($0) }
            }
            let edges = SIMD4(0, dirtyRows.lowerBound, targetWidth, dirtyRows.upperBound)
            markMaskRowsLocked(page, edges: edges, exact: false)
            publishRawMaskWriteLocked(page, edges: edges)
            return true
        }
    }

    /// Writes one software-rasterized reservation, including its clear gutter.
    public func writeCPUFill(page: Int, rect: SIMD4<Int>, mask: [UInt8]) {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page),
                  let slot = SparseMaskSlot(x: rect.x, y: rect.y, w: rect.z, h: rect.w),
                  slot.edges.z <= targetWidth, slot.edges.w <= targetHeight,
                  mask.count >= slot.length else { return }
            discardMaskSnapshotsLocked()
            if !usesSparseMasksLocked(page) { sparseMasks.pages[page].recordOverwrite() }
            writeMaskLocked(page, x: rect.x, y: rect.y, w: rect.z, h: rect.w, bitmap: mask)
            publishRawMaskWriteLocked(page, edges: slot.edges)
        }
    }

    public func markDirtyRect(page: Int, rect: SIMD4<Int>) {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return }
            let edges = SIMD4(max(0, rect.x), max(0, rect.y), min(targetWidth, rect.z), min(targetHeight, rect.w))
            guard edges.x < edges.z && edges.y < edges.w else { return }
            let sparse = sparseMasks.pages[page]
            if usesSparseMasksLocked(page) { sparse.resend() } else { sparse.recordOverwrite() }
            markMaskRowsLocked(page, edges: edges)
            publishRawMaskWriteLocked(page, edges: edges)
        }
    }

    /// Consume inclusive-lower, exclusive-upper bounds of modified CPU pixels.
    public func takeDirtyRect(_ page: Int) -> SIMD4<Int>? {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return nil }
            if denseMaskPageLocked(page) != nil { mergeSparseLocked(page) }
            let sparse = sparseMasks.pages[page]
            guard let rows = dirtyRowsLocked(page) else { return nil }
            let rect = sparse.dirtyRect
            setDirtyRowsLocked(page, nil)
            sparse.dirtyRect = nil
            let resent = sparse.resentByAtlas
            sparse.resentByAtlas = false
            sparse.markDrained()
            let matches = rect.map { $0.y == rows.0 && $0.w == rows.1 } ?? false
            if denseMaskPageLocked(page) != nil && (!shelfLocked(page).nonEmpty || (!matches && !resent)) {
                sparse.external = true
            }
            if matches, let rect { return rect }
            let y = max(rows.0, 0), end = min(rows.1, targetHeight)
            return end > y ? SIMD4(0, y, targetWidth, end) : nil
        }
    }

    public func resendRows() { invalidate() }
    public func widenDirtyRows() { invalidate() }

    public func resendPage(_ page: Int) {
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return }
            generation &+= 1
            baseGeneration = generation
            resendMaskRowsLocked(page)
        }
    }

    /// Uploads are acknowledged after the entire batch succeeds. Concurrent
    /// appends and later writes to an animated slot stay pending.
    /// Returns true for a full resend, external damage or in-place replacement.
    @discardableResult
    public func drainSparseUploads(
        page: Int, forceFull: Bool = false, scratch: inout [UInt8],
        _ upload: (Int, Int, Int, Int, UnsafeRawBufferPointer) throws -> Void
    ) rethrows -> Bool {
        let batch = lock.withLock { () -> (SparseMaskSnapshot, SparseMaskStamp?, Bool)? in
            guard sparseMasks.pages.indices.contains(page), denseMaskPageLocked(page) == nil else { return nil }
            acceptSparseUploadsLocked(page)
            let sparse = sparseMasks.pages[page]
            let dirty = dirtyRowsLocked(page) != nil
            guard forceFull || sparse.pendingWork || dirty else { return nil }
            let previous = forceFull || (dirty && !sparse.pendingWork) ? nil : sparse.acceptedStamp
            return (sparse.snapshot(width: targetWidth, height: targetHeight), previous, sparse.pendingOverwrite)
        }
        guard let (snapshot, previous, overwrote) = batch else { return false }
        try snapshot.upload(since: previous, scratch: &scratch) { r, bytes in
            try upload(r.x, r.y, r.z, r.w, bytes)
        }
        snapshot.stamp.acknowledge()
        lock.withLock {
            guard sparseMasks.pages.indices.contains(page) else { return }
            let sparse = sparseMasks.pages[page]
            if sparse.stamp == snapshot.stamp {
                sparse.acceptUploads()
                setDirtyRowsLocked(page, nil)
                sparse.dirtyRect = nil
                sparse.resentByAtlas = false
                bumpUploadGenerationLocked()
                if snapshot.needsReset(since: previous) {
                    requeueFillsLocked(page: page, rows: 0..<targetHeight)
                }
                sparse.markDrained()
            } else {
                acceptSparseUploadsLocked(page)
            }
            syncMaskGaugeLocked()
        }
        return overwrote || snapshot.needsReset(since: previous)
    }

    @discardableResult
    public func drainSparseUploads(
        page: Int, forceFull: Bool = false,
        _ upload: (Int, Int, Int, Int, UnsafeRawBufferPointer) throws -> Void
    ) rethrows -> Bool {
        var scratch: [UInt8] = []
        return try drainSparseUploads(page: page, forceFull: forceFull, scratch: &scratch, upload)
    }

    /// Backends accepting ordinary RGB masks need not support BGR swaps.
    /// Flush just those reservations, leaving all other jobs in page order.
    @discardableResult
    public func flushCPUOnlyFills() -> Bool {
        lock.withLock { flushCPUOnlyFillsLocked() }
    }

    /// Produce uploadable R8 pixels for all deferred jobs when a software
    /// adapter would otherwise run the more expensive GPU fill pipeline.
    @discardableResult
    public func flushAllFillsOnCPU() -> Bool {
        lock.withLock { flushCPUOnlyFillsLocked(all: true) }
    }

    /// Returning from GPU-backed outlines can drop records whose only copy
    /// was already uploaded. Invalidate placements that used those records.
    @discardableResult
    public func ensureCPUOutlines() -> Bool {
        lock.withLock {
            guard outlineLock.withLock({ outlineStorage?.store.setBacking(.cpu) == true }) else { return false }
            forgetOutlineMasksLocked()
            return true
        }
    }

    @discardableResult
    private func flushCPUOnlyFillsLocked(all: Bool = false) -> Bool {
        guard all ? !outlineMaskFills.isEmpty : hasBGRFills else { return false }
        let start = RuneExecutionContext.uptimeNanoseconds
        var flushed: [(page: Int, job: QueuedOutlineFill, bytes: [UInt8])] = []
        var evicted: [Int: [SIMD2<Int>: Int]] = [:]
        withOutlineStore { store in
            for var job in outlineMaskFills where all || job.fill.isLCDBGR {
                let page = Int(job.rect.y) / targetHeight
                job.rect.y %= UInt32(targetHeight)
                let key = SIMD2(job.rect.x, job.rect.y)
                guard sparseMasks.pages[page].pendingFills.contains(key) else { continue }
                sparseMasks.pages[page].pendingFills.remove(key)
                guard store.hasCPURecord(job.fill.record, hint: job.fill.hint) else {
                    evicted[page, default: [:]][SIMD2(Int(key.x), Int(key.y))] = Int(job.rect.z) * Int(job.rect.w)
                    continue
                }
                flushed.append((page, job, job.mask(in: store)))
            }
        }
        guard !flushed.isEmpty || !evicted.isEmpty else { return false }
        let covered = RuneExecutionContext.uptimeNanoseconds
        outlineMaskFills.removeAll { item in
            guard all || item.fill.isLCDBGR else { return false }
            let page = Int(item.rect.y) / targetHeight
            let key = SIMD2(item.rect.x, item.rect.y % UInt32(targetHeight))
            return !sparseMasks.pages[page].pendingFills.contains(key)
        }
        hasBGRFills = outlineMaskFills.contains { $0.fill.isLCDBGR }
        // Placement changes invalidate the renderer even when no bytes were written.
        for (page, entries) in evicted { discardRasterMasksLocked(page: page, evicted: entries) }
        for (page, job, bytes) in flushed {
            let x = Int(job.rect.x), y = Int(job.rect.y), w = Int(job.rect.z), h = Int(job.rect.w)
            sparseMasks.pages[page].fillReceipt = nil
            writeMaskLocked(page, x: x, y: y, w: w, h: h, bitmap: bytes)
            publishRawMaskWriteLocked(page, edges: SIMD4(x - 1, y - 1, x + w + 1, y + h + 1))
            fillStats.texels &+= UInt64(w * h)
        }
        if !sparseMasks.pages.contains(where: { !$0.pendingFills.isEmpty }) {
            outlineEpoch.step(.fillsDrained(hasRecords: hasOutlineRecords))
        }
        guard !flushed.isEmpty else { return false }
        fillStats.masks &+= UInt64(flushed.count)
        fillStats.coverNs &+= covered - start
        fillStats.copyNs &+= RuneExecutionContext.uptimeNanoseconds - covered
        return true
    }

    private func beginOutlineEpochLocked(pinned: Bool) {
        let pending = sparseMasks.pages.contains { !$0.pendingFills.isEmpty }
        outlineLock.withLock {
            guard let store = outlineStorage?.store else {
                outlineEpoch.step(.beginFrame(pinned: pinned, hasPending: pending, hasRecords: false))
                return
            }
            if !pinned, store.exceedsActiveSoftRows, canReleaseOutlinesLocked(store),
               promoteSettledMasksLocked(store) {
                outlineEpoch.step(.cleared)
            }
            outlineEpoch.step(.beginFrame(pinned: pinned, hasPending: pending, hasRecords: store.hasRecords))
        }
    }

    /// A quiet frame can release its packed curves immediately. Active trims
    /// wait for two passes so a transient pause does not churn the store.
    public func restOutlines() {
        OutlineExtractionScratch.trim(idleRest: true)
        lock.withLock { trimOutlineEpochLocked(resting: true) }
    }

    private func trimOutlineEpochLocked(resting: Bool) {
        outlineLock.withLock {
            guard let store = outlineStorage?.store else { return }
            store.acceptCompletedUploads()
            let canRelease = store.rows > OutlineStore.minRows && canReleaseOutlinesLocked(store)
            let event: OutlineEpochState.Event = resting
                ? .rest(canRelease: canRelease) : .trimUnused(canRelease: canRelease)
            if outlineEpoch.step(event), !promoteSettledMasksLocked(store) { outlineEpoch = .filling }
        }
    }

    private func canReleaseOutlinesLocked(_ store: OutlineStore) -> Bool {
        #if os(WASI)
        return false
        #else
        return sparseMasks.backing == .gpu && store.backing == .gpu && !store.hasDirtyTexels
            && store.diagramTexelsUsed == 0 && sparseMasks.pages.allSatisfy {
                $0.pendingFills.isEmpty && $0.fillReceipt?.acknowledged != false
            }
        #endif
    }

    /// Called with both the placement and curve locks. Preflight all pages
    /// first so a custom packed record without a recovery source keeps its
    /// whole generation alive.
    private func promoteSettledMasksLocked(_ store: OutlineStore) -> Bool {
        var jobs = Array(repeating: [QueuedOutlineFill](), count: sparseMasks.pages.count)
        for var job in outlineMaskFills {
            let page = Int(job.rect.y) / targetHeight
            guard usesSparseMasksLocked(page) else { return false }
            job.rect.y %= UInt32(targetHeight)
            jobs[page].append(job)
        }
        var sources: [Int: OutlineSources] = [:]
        for page in jobs.indices where !jobs[page].isEmpty {
            guard let subset = store.recoverySources.subset(for: jobs[page]) else { return false }
            sources[page] = subset
        }
        for (page, source) in sources {
            sparseMasks.pages[page].promote(jobs[page], sources: source)
        }
        // The placement and page stay live. Remove only the now-stale
        // immediate drawing metadata; cached entries still name the same UV.
        #if canImport(CoreText) && canImport(CoreGraphics)
        for i in glyphCache.indices where glyphCache.values[i].entry.outlineGroup != nil {
            glyphCache.values[i].entry.outlineGroup = nil
        }
        #endif
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        for i in portableGlyphCache.indices where portableGlyphCache.values[i].entry.desktopTile != nil {
            portableGlyphCache.values[i].entry.desktopTile = nil
        }
        #endif
        outlineMaskFills = []
        hasBGRFills = false
        discardMaskSnapshotsLocked()
        store.releaseKeepingBacking()
        generation &+= 1
        baseGeneration = generation
        syncMaskGaugeLocked()
        return true
    }

    private func evictSettledMasksLocked(page: Int, rows: Range<Int>) {
        discardRasterMasksLocked(page: page, evicted: sparseMasks.pages[page].evictSettled(in: rows))
    }

    private func discardRasterMasksLocked(page: Int, evicted: [SIMD2<Int>: Int]) {
        guard !evicted.isEmpty else { return }
        func keep(_ entry: Entry) -> Bool {
            Int(entry.page) != page || evicted[entry.pixelOrigin] == nil
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        glyphCache = glyphCache.filter { keep($0.value.entry) }
        #endif
        portableGlyphCache = portableGlyphCache.filter { keep($0.value.entry) }
        lcdOutlineMasks = lcdOutlineMasks.filter { keep($0.value) }
        lcdGroupMasks = lcdGroupMasks.filter { keep($0.value) }
        evictionCandidates.removeAll(keepingCapacity: true)
        if let occupancy = shelfLocked(page).occupancy {
            for (position, area) in evicted {
                occupancy.forget(x: position.x, y: position.y, area: UInt32(clamping: area))
            }
        }
        clock &+= 1
        resetsCount &+= 1
        maskPageEpochs[page] = resetsCount
        outlineLock.withLock { outlineStorage?.store.bumpGeneration() }
        generation &+= 1
        baseGeneration = generation
        discardMaskSnapshotsLocked()
        syncMaskGaugeLocked()
    }

    /// Pending reservations in page-local coordinates, grouped in page order.
    public var hasPendingFills: Bool {
        lock.withLock { sparseMasks.pages.contains { !$0.pendingFills.isEmpty } }
    }

    public func takeFills() -> [(page: Int, fills: [QueuedOutlineFill])] {
        lock.withLock {
            flushCPUOnlyFillsLocked()
            return takeFillsLocked(onCPU: false)
        }
    }

    public func takeCPUFills() -> [(page: Int, fills: [QueuedOutlineFill])] {
        lock.withLock { takeFillsLocked(onCPU: true) }
    }

    #if DEBUG && !os(WASI)
    private func recordFillsLocked(_ pages: [[QueuedOutlineFill]], to recorder: OutlineFillRecorder) {
        guard !pages.isEmpty else { return }
        withOutlineStore { recorder.record(.init(store: $0, fills: pages.flatMap { $0 })) }
    }
    #endif

    private func pendingFillsLocked() -> [[QueuedOutlineFill]] {
        guard sparseMasks.pages.contains(where: { !$0.pendingFills.isEmpty }) else { return [] }
        var pages = Array(repeating: [QueuedOutlineFill](), count: sparseMasks.pages.count)
        for var job in outlineMaskFills {
            let page = Int(job.rect.y) / targetHeight
            job.rect.y %= UInt32(targetHeight)
            let key = SIMD2(job.rect.x, job.rect.y)
            if sparseMasks.pages[page].pendingFills.contains(key) { pages[page].append(job) }
        }
        return pages
    }

    private func takeFillsLocked(onCPU: Bool) -> [(page: Int, fills: [QueuedOutlineFill])] {
        var pages = pendingFillsLocked()
        guard !pages.isEmpty else { return [] }
        var deferred: [Int: Set<SIMD2<UInt32>>] = [:]
        var evicted: [Int: [SIMD2<Int>: Int]] = [:]
        if onCPU || hasBGRFills {
            withOutlineStore { store in
                for page in pages.indices {
                    pages[page].removeAll { job in
                        let fill = job.fill
                        let missing = onCPU && !store.hasCPURecord(fill.record, hint: fill.hint)
                        guard missing || (!onCPU && fill.isLCDBGR) else { return false }
                        let r = job.rect
                        if fill.isLCDBGR {
                            // BGR needs CPU coverage and cannot run in the GPU fill pass.
                            evicted[page, default: [:]][SIMD2(Int(r.x), Int(r.y))] = Int(r.z) * Int(r.w)
                        } else {
                            deferred[page, default: []].insert(SIMD2(r.x, r.y))
                        }
                        return true
                    }
                }
            }
        }
        #if DEBUG && !os(WASI)
        if let recorder = fillRecorder { recordFillsLocked(pages, to: recorder) }
        #endif
        for page in pages.indices where !pages[page].isEmpty {
            sparseMasks.pages[page].fillReceipt = nil
        }
        if onCPU || !evicted.isEmpty {
            outlineMaskFills.removeAll { job in
                let page = Int(job.rect.y) / targetHeight
                let key = SIMD2(job.rect.x, job.rect.y % UInt32(targetHeight))
                return (onCPU || job.isLCDBGR) && sparseMasks.pages[page].pendingFills.contains(key)
                    && deferred[page]?.contains(key) != true
            }
            hasBGRFills = outlineMaskFills.contains { $0.isLCDBGR }
            if pages.contains(where: { !$0.isEmpty }) {
                generation &+= 1
                discardMaskSnapshotsLocked()
            }
        }
        for (page, entries) in evicted { discardRasterMasksLocked(page: page, evicted: entries) }
        if deferred.isEmpty {
            clearPendingFillsLocked(markDrained: !onCPU)
        } else {
            for (index, page) in sparseMasks.pages.enumerated() where !page.pendingFills.isEmpty {
                page.pendingFills = deferred[index] ?? []
            }
        }
        return pages.indices.compactMap { pages[$0].isEmpty ? nil : ($0, pages[$0]) }
    }

    private func clearPendingFillsLocked(markDrained: Bool = true) {
        var drained = false
        for (page, sparse) in sparseMasks.pages.enumerated() where !sparse.pendingFills.isEmpty {
            sparse.pendingFills.removeAll(keepingCapacity: true)
            if markDrained && dirtyRowsLocked(page) == nil { sparse.markDrained() }
            drained = true
        }
        if drained { outlineEpoch.step(.fillsDrained(hasRecords: hasOutlineRecords)) }
    }

    private func requeueFillsLocked(page: Int, rows: Range<Int>) {
        guard sparseMasks.pages.indices.contains(page), !rows.isEmpty else { return }
        evictSettledMasksLocked(page: page, rows: rows)
        let sparse = sparseMasks.pages[page]
        for job in outlineMaskFills where Int(job.rect.y) / targetHeight == page {
            let y = Int(job.rect.y) % targetHeight
            if y - 1 < rows.upperBound && y + Int(job.rect.w) + 1 > rows.lowerBound {
                if sparse.pendingFills.insert(SIMD2(job.rect.x, UInt32(y))).inserted {
                    outlineEpoch.step(.fillQueued)
                    sparse.fillReceipt = nil
                    discardMaskSnapshotsLocked()
                }
            }
        }
    }

    /// A device lost all analytic mask coverage. Bitmap slots are unaffected.
    public func refillGPUMasks() {
        lock.withLock {
            for page in sparseMasks.pages.indices { requeueFillsLocked(page: page, rows: 0..<targetHeight) }
        }
    }

    /// Compare GPU mask fills with the same records rasterized in software.
    public func gpuFills() -> [(page: Int, rect: SIMD4<UInt32>, bytes: [UInt8])] {
        lock.withLock {
            guard !outlineMaskFills.isEmpty else { return [] }
            return withOutlineStore { store in
                outlineMaskFills.compactMap { item in
                    var job = item
                    let page = Int(job.rect.y) / targetHeight
                    job.rect.y %= UInt32(targetHeight)
                    guard !sparseMasks.pages[page].pendingFills.contains(SIMD2(job.rect.x, job.rect.y)) else { return nil }
                    return (page, job.rect, job.mask(in: store))
                }
            }
        }
    }

    /// A GPU-only store cannot be invalidated in place after releasing the
    /// CPU prefix. Forget placements that held addresses in that generation.
    public func invalidateOutlines() {
        lock.withLock {
            for page in sparseMasks.pages.indices { evictSettledMasksLocked(page: page, rows: 0..<targetHeight) }
            if outlineLock.withLock({ outlineStorage?.store.invalidate() == true }) {
                forgetOutlineMasksLocked()
            }
        }
    }

    private func forgetOutlineMasksLocked() {
        clearPendingFillsLocked()
        discardMaskSnapshotsLocked()
        evictionCandidates.removeAll(keepingCapacity: true)
        // Captured frames own their immutable curves and atlas-fill plans. New layouts must
        // resolve every old outline-backed placement, even when its page was not recycled.
        #if canImport(CoreText) && canImport(CoreGraphics)
        glyphCache = glyphCache.filter { $0.value.entry.outlineGroup == nil }
        #endif
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        portableGlyphCache = portableGlyphCache.filter { $0.value.entry.desktopTile == nil }
        #endif
        lcdOutlineMasks.removeAll(keepingCapacity: true)
        lcdGroupMasks.removeAll(keepingCapacity: true)
        outlineMaskFills.removeAll(keepingCapacity: true)
        hasBGRFills = false
        outlineEpoch.step(.cleared)
        for sparse in sparseMasks.pages { sparse.fillReceipt = nil }
        savedMaskPlan = nil
        savedPagePlans = nil
        clock &+= 1
        resetsCount &+= 1
        outlineResetEpoch = resetsCount
        generation &+= 1
        baseGeneration = generation
    }

    private func dirtyRowsLocked(_ page: Int) -> (Int, Int)? {
        page == 0 ? page0Dirty : overflowPages[page - 1].dirty
    }

    private func setDirtyRowsLocked(_ page: Int, _ rows: (Int, Int)?) {
        if page == 0 { page0Dirty = rows }
        else { overflowPages[page - 1].dirty = rows }
    }

    private func markMaskRowsLocked(_ page: Int, edges: SIMD4<Int>, exact: Bool = true) {
        let previous = dirtyRowsLocked(page)
        let sparse = sparseMasks.pages[page]
        if exact { sparse.markDirty(edges, existingRows: previous) }
        else { sparse.dirtyRect = nil }
        let lo = min(previous?.0 ?? edges.y, edges.y)
        let hi = max(previous?.1 ?? edges.w, edges.w)
        setDirtyRowsLocked(page, (lo, hi))
    }

    private func denseMaskPageLocked(_ page: Int) -> R8Atlas? {
        if page == 0 { return backingAllocated ? pageZero : nil }
        let atlas = overflowPages[page - 1].atlas
        return atlas.texelCount == 0 ? nil : atlas
    }

    private func usesSparseMasksLocked(_ page: Int) -> Bool {
        sparseMasks.backing == .gpu && !sparseMasks.pages[page].external
            && targetWidth <= Int(UInt16.max) && targetHeight <= Int(UInt16.max)
            && denseMaskPageLocked(page) == nil
    }

    private func maskBytesLocked() -> Int {
        var bytes = backingAllocated ? pageZero.texels.capacity : 0
        for page in overflowPages { bytes += page.atlas.texels.capacity }
        for sparse in sparseMasks.pages { bytes += sparse.heapBytes }
        return bytes
    }

    private func syncMaskGaugeLocked() { sparseMasks.sync(bytes: maskBytesLocked()) }

    private func bumpUploadGenerationLocked() {
        uploadGen &+= 1
        if uploadGen == 0 { uploadGen = 1 }
    }

    private func acceptSparseUploadsLocked(_ page: Int) {
        let sparse = sparseMasks.pages[page]
        guard sparse.acceptUploads() else { return }
        sparse.dirtyRect = nil
        sparse.resentByAtlas = false
        setDirtyRowsLocked(page, nil)
        sparse.markDrained()
        bumpUploadGenerationLocked()
        syncMaskGaugeLocked()
    }

    private func resendMaskRowsLocked(_ page: Int) {
        let sparse = sparseMasks.pages[page]
        let rows = max(shelfLocked(page).usedRows()?.1 ?? 0, sparse.externalRows)
        if rows > 0 {
            markMaskRowsLocked(page, edges: SIMD4(0, 0, targetWidth, rows), exact: false)
        }
        sparse.dirtyRect = nil
        sparse.resentByAtlas = true
        if dirtyRowsLocked(page) != nil && (usesSparseMasksLocked(page) || sparse.hasMasks) {
            sparse.resend()
        } else if rows > 0 {
            sparse.recordOverwrite()
        }
        pageChanges[page, default: PageChange()].write(SIMD4(0, 0, targetWidth, targetHeight),
                                                       generation: generation, raw: true)
    }

    private func discardMaskSnapshotsLocked() {
        publishedPages = nil
        savedMaskPlan = nil
        savedPagePlans = nil
        combinedSnapshot = nil
    }

    private func publishRawMaskWriteLocked(_ page: Int, edges: SIMD4<Int>) {
        sparseMasks.pages[page].didWrite()
        if edges.w > (shelfLocked(page).usedRows()?.1 ?? 0) {
            let sparse = sparseMasks.pages[page]
            sparse.externalRows = max(sparse.externalRows, edges.w)
        }
        discardMaskSnapshotsLocked()
        generation &+= 1
        baseGeneration = generation
        pageChanges[page, default: PageChange()].write(edges, generation: generation, raw: true)
        syncMaskGaugeLocked()
    }

    private func releaseCPUPageLocked(_ page: Int) {
        let sparse = sparseMasks.pages[page]
        guard !sparse.external, targetWidth <= Int(UInt16.max), targetHeight <= Int(UInt16.max),
              let raw = denseMaskPageLocked(page) else { return }
        sparse.migrateCPU(raw.texels, stride: targetWidth)
        if page == 0 {
            pageZero = R8Atlas()
            backingAllocated = false
        } else {
            overflowPages[page - 1].atlas = R8Atlas(width: targetWidth, height: 1, texels: [])
        }
        discardMaskSnapshotsLocked()
    }

    private func mergeSparseLocked(_ page: Int) {
        let sparse = sparseMasks.pages[page]
        guard sparse.hasMasks || sparse.hasSettledMasks else { return }
        let rows = sparse.requiredRows
        ensureBackingLocked(page: page, needRows: rows)
        let pending: Range<Int>?
        if page == 0 {
            pending = sparse.mergeCPU(into: &pageZero.texels, stride: targetWidth)
        } else {
            pending = sparse.mergeCPU(into: &overflowPages[page - 1].atlas.texels, stride: targetWidth)
        }
        if let pending {
            let edges = SIMD4(0, pending.lowerBound, targetWidth, pending.upperBound)
            markMaskRowsLocked(page, edges: edges, exact: false)
            sparse.resentByAtlas = true
        }
        discardMaskSnapshotsLocked()
    }

    private func writeMaskLocked(_ page: Int, x: Int, y: Int, w: Int, h: Int, bitmap: [UInt8]) {
        let slot = SparseMaskSlot(x: x, y: y, w: w, h: h)
        let sparse = sparseMasks.pages[page]
        let edges = SIMD4(x - 1, y - 1, x + w + 1, y + h + 1)
        if let slot, usesSparseMasksLocked(page) {
            sparse.write(slot, bytes: bitmap)
            markMaskRowsLocked(page, edges: edges, exact: false)
            return
        }
        ensureBackingLocked(page: page, needRows: y + h + 1)
        if page == 0 {
            blitWithGutter(into: &pageZero.texels, pageWidth: targetWidth, dstX: x, dstY: y, bw: w, bh: h, bitmap: bitmap)
        } else {
            blitWithGutter(into: &overflowPages[page - 1].atlas.texels, pageWidth: targetWidth,
                           dstX: x, dstY: y, bw: w, bh: h, bitmap: bitmap)
        }
        if let slot { sparse.recordCPU(slot) }
        markMaskRowsLocked(page, edges: edges)
    }

    // MARK: - Persisted mask replay

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    internal var maskFontCount: Int { lock.withLock { maskFonts.faces.count } }

    private func cachedDesktopBytesLocked(
        _ key: DesktopMaskKey, width: Int, height: Int, color: Bool
    ) -> [UInt8]? {
        guard let cache = maskSession.offered?.cache, !color || cache.hasColor,
              let stable = maskFonts.key(key, width: width, height: height, color: color)
        else { return nil }
        return maskSession.read(stable, width: width, height: height)
    }
    #endif

    internal var maskCacheHits: UInt64 { lock.withLock { maskSession.hits } }

    internal func trimMasks(idle: Bool, slot: OfferedMaskSlot = .shared,
                            writable: Bool = MaskCache.buildStamp() != nil && MaskCache.currentSink() != nil) {
        lock.withLock {
            maskSession.trim(slot: slot, idle: idle, writable: writable, now: ProcessInfo.processInfo.systemUptime)
            // Stable icon names live at the placement, and disappear on
            // eviction. Only descriptors referenced by live native tiles
            // should keep the file backing a font identity alive.
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            if !maskFonts.faces.isEmpty {
                var live: Set<DesktopFont> = []
                for case .desktop(let key) in portableGlyphCache.keys { live.insert(key.font) }
                for case .desktop(let key, _, _) in colorGlyphCache.keys { live.insert(key.font) }
                maskFonts.retain(live)
            }
            #endif
        }
    }

    @discardableResult
    internal func maskCacheFrame(
        _ frame: Bool, now: TimeInterval, slot: OfferedMaskSlot, stamp: UInt64?,
        sink: (@Sendable ([UInt8]) -> Void)?
    ) -> TimeInterval? {
        var write: MaskSession.Write?
        let wake: TimeInterval? = lock.withLock {
            if case .written = maskSession.saving {
                // Do not acquire another window's later offer.
            } else if maskSession.offered == nil {
                maskSession.offered = slot.get()
            }
            guard let sink, let stamp else { return nil }
            let placed = rasterizedCount &+ maskSession.colorPlaced
            let effects = maskSession.saving.step(frame ? .frame(now: now, placed: placed) : .poll(now: now, placed: placed))
            if case .written = maskSession.saving, let consumed = maskSession.offered {
                slot.clear(ifSame: consumed)
                maskSession.offered = nil
            }
            for effect in effects {
                switch effect {
                case .write:
                    let snapshot = captureMasksLocked()
                    let request = MaskSession.Write(stamp: stamp, snapshot: snapshot, earlier: maskSession.offered, sink: sink)
                    maskSession.saving.markWriting(done: request.done, placed: placed)
                    write = request
                case .wakeIn(let delay):
                    return delay
                }
            }
            return nil
        }
        write?.start()
        return wake
    }

    internal func maskSnapshot() -> [MaskCache.SnapshotEntry] {
        captureMasks().entries()
    }

    internal func captureMasks() -> MaskSnapshot {
        lock.withLock { captureMasksLocked() }
    }

    private func captureMasksLocked() -> MaskSnapshot {
        var remaining = MaskCache.budget
        var snapshot = MaskSnapshot()
        func include(_ key: MaskCache.StableKey, width: Int, height: Int, bytes: [UInt8]) {
            let cost = MaskCache.entryBytes + bytes.count
            guard remaining >= cost, bytes.count == width * height * (key.color ? 4 : 1) else { return }
            remaining -= cost
            snapshot.items.append(.bitmap(key, SIMD2(width, height), bytes))
        }

        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        var raw: RenderOutlineAtlas?
        func capture(_ stable: MaskCache.StableKey, page: Int, origin: SIMD2<Int>, size: SIMD2<Int>) {
            guard sparseMasks.pages.indices.contains(page) else { return }
            for var job in outlineMaskFills where Int(job.rect.y) / targetHeight == page {
                job.rect.y %= UInt32(targetHeight)
                let x = origin.x - Int(job.rect.x), y = origin.y - Int(job.rect.y)
                guard x >= 0, y >= 0, x <= Int(job.rect.z) - size.x, y <= Int(job.rect.w) - size.y
                else { continue }
                // Keep native paths when possible. Only arbitrary packed
                // records need a shared snapshot of the raw curve atlas.
                let backing: DeferredGlyphMask.Backing? = withOutlineStore { store in
                    if let paths = store.recoverySources.subset(for: [job]) { return .paths(paths) }
                    guard store.hasFullCPUTexels, store.hasCPURecord(job.fill.record, hint: job.fill.hint)
                    else { return nil }
                    if raw == nil { raw = store.snapshot() }
                    return raw.map(DeferredGlyphMask.Backing.texels)
                }
                guard let backing, let item = DeferredGlyphMask(job: job, origin: origin, size: size, backing: backing)
                else { return }
                snapshot.items.append(.deferred(stable, item))
                remaining -= MaskCache.entryBytes
                return
            }
            if let item = sparseMasks.pages[page].settledDescriptor(origin: origin, size: size) {
                snapshot.items.append(.deferred(stable, item))
                remaining -= MaskCache.entryBytes
            } else if let bytes = maskBytesLocked(page: page, x: origin.x, y: origin.y, width: size.x, height: size.y) {
                include(stable, width: size.x, height: size.y, bytes: bytes)
            }
        }
        for (key, glyph) in portableGlyphCache.sorted(by: { $0.value.lastUsed > $1.value.lastUsed }) {
            guard remaining > MaskCache.entryBytes else { break }
            let entry = glyph.entry
            let size = entry.pixelSize
            guard case .desktop(let tile) = key,
                  size.x * size.y <= remaining - MaskCache.entryBytes,
                  let stable = maskFonts.key(tile, width: size.x, height: size.y, color: false)
            else { continue }
            capture(stable, page: Int(entry.page), origin: entry.pixelOrigin, size: size)
        }
        for (key, glyph) in colorGlyphCache.sorted(by: { $0.value.lastUsed > $1.value.lastUsed }) {
            guard remaining > MaskCache.entryBytes else { break }
            guard case .desktop(let tile, let width, let height) = key,
                  glyph.entry.rgba.count <= remaining - MaskCache.entryBytes,
                  let stable = maskFonts.key(tile, width: width, height: height, color: true)
            else { continue }
            include(stable, width: width, height: height, bytes: Array(glyph.entry.rgba))
        }
        #endif
        for value in iconCache.values.sorted(by: { $0.lastUsed > $1.lastUsed }) {
            guard remaining > MaskCache.entryBytes else { break }
            let entry = value.entry
            let size = entry.pixelSize
            guard size.x * size.y <= remaining - MaskCache.entryBytes,
                  let bytes = maskBytesLocked(page: Int(entry.page), x: entry.pixelOrigin.x, y: entry.pixelOrigin.y,
                                              width: size.x, height: size.y) else { continue }
            include(value.stable, width: size.x, height: size.y, bytes: bytes)
        }
        return snapshot
    }

    func readMask(page: Int, origin: SIMD2<Int>, size: SIMD2<Int>, recover: Bool) -> GlyphMaskReadback? {
        lock.withLock { readMaskLocked(page: page, origin: origin, size: size, recover: recover) }
    }

    private func readMaskLocked(page: Int, origin: SIMD2<Int>, size: SIMD2<Int>, recover: Bool) -> GlyphMaskReadback? {
        guard sparseMasks.pages.indices.contains(page), size.x > 0, size.y > 0,
              origin.x >= 0, origin.y >= 0, origin.x <= targetWidth - size.x,
              origin.y <= targetHeight - size.y else { return nil }
        // A ligature or combining mark can address one cell in a larger tile.
        for var job in outlineMaskFills where Int(job.rect.y) / targetHeight == page {
            job.rect.y %= UInt32(targetHeight)
            let x = origin.x - Int(job.rect.x), y = origin.y - Int(job.rect.y)
            let w = Int(job.rect.z), h = Int(job.rect.w)
            guard x >= 0, y >= 0, x <= w - size.x, y <= h - size.y else { continue }
            return withOutlineStore { store -> GlyphMaskReadback? in
                var source = store
                if store.requiresRebuild(job.fill) {
                    guard recover, let (local, fill) = store.rebuiltFill(job.fill) else { return nil }
                    source = local
                    job.fill = fill
                }
                guard source.hasCPURecord(job.fill.record, hint: job.fill.hint) else { return nil }
                let mode = job.fill.coverage == 4 ? source.texel(job.fill.record + 3).z : job.fill.coverage
                let tile = job.mask(in: source)
                guard tile.count == w * h else { return nil }
                if size.x == w && size.y == h {
                    return GlyphMaskReadback(pixels: tile, width: w, height: h, coverage: mode)
                }
                var pixels: [UInt8] = []
                pixels.reserveCapacity(size.x * size.y)
                for row in y..<(y + size.y) {
                    let start = row * w + x
                    pixels.append(contentsOf: tile[start..<(start + size.x)])
                }
                return GlyphMaskReadback(pixels: pixels, width: size.x, height: size.y, coverage: mode)
            }
        }
        if recover, let tile = sparseMasks.pages[page].settledMask(origin: origin, size: size) { return tile }
        guard let pixels = maskBytesLocked(page: page, x: origin.x, y: origin.y, width: size.x, height: size.y)
        else { return nil }
        return GlyphMaskReadback(pixels: pixels, width: size.x, height: size.y, coverage: 0)
    }

    /// Recover a single mask without allocating or reading a complete page.
    private func maskBytesLocked(page: Int, x: Int, y: Int, width: Int, height: Int) -> [UInt8]? {
        guard sparseMasks.pages.indices.contains(page), width >= 0, height >= 0,
              x >= 0, y >= 0, x <= targetWidth - width, y <= targetHeight - height else { return nil }
        if width == 0 || height == 0 { return [] }
        if let plane = denseMaskPageLocked(page) {
            guard y + height <= plane.texelCount / targetWidth else { return nil }
            var result: [UInt8] = []
            result.reserveCapacity(width * height)
            for row in y..<(y + height) {
                let start = row * targetWidth + x
                result.append(contentsOf: plane.texels[start..<(start + width)])
            }
            return result
        }
        return sparseMasks.pages[page].croppedMask(x: x, y: y, width: width, height: height)
    }
}

/// Restricted view of `GlyphAtlas` for `loopStep` in-place animated icon updates (`atlas.rs` `InPlaceAtlas`).
/// By construction, exposes no allocation, eviction, or `touch` methods so `loopStep` can never
/// allocate in or evict from the glyph atlas or inflate `ShelfState.liveTexels`.
internal struct InPlaceGlyphAtlas: @unchecked Sendable {
    private let atlas: GlyphAtlas

    init(_ atlas: GlyphAtlas) {
        self.atlas = atlas
    }

    var maxBorderedIconSize: Int {
        atlas.maxBorderedIconSize
    }

    func pageGen(_ page: UInt16) -> UInt64 {
        atlas.pageGen(page)
    }

    var uploadGen: UInt64 {
        atlas.currentUploadGen
    }

    func writeBordered(slot: GlyphAtlas.BorderedSlot, px: Int, coverage: [UInt8]) -> Bool {
        atlas.writeBorderedInPlace(slot: slot, px: px, coverage: coverage)
    }
}

/// Typography shaper, measurer, and glyph-quad emitter (`rune::TextSystem`).
public final class TextSystem: @unchecked Sendable {
    private struct FontKey: Hashable {
        var family: FontFamily
        var sizePx10: Int
        var logicalSize: Float
        var weight: Float
        var italic: Bool
        var fontScopeEpoch: UInt64
        var opticalSize: OpticalSize
        var variations: String
        var features: String
    }

    internal struct DecoratedRange {
        var u16Range: Range<Int>
        var underline: Bool
        var strikethrough: Bool
        var background: Color?
        /// `Span::underline` colour, `nil` for the text colour.
        var underlineColor: Color? = nil
        /// Inline code (`Span::mono`): its background is its font's content area (`#983`).
        var monospace: Bool = false
        /// `Span::bg_pad` in points.
        var pad: Float = 0
    }

    /// A span set in a font of its own (inline code, a run of another size) whose quantized box may
    /// grow the lines it sits on, as Parley lays every run's box out (`#983`, `inline_fit.rs`): its
    /// shaped range and its font's ascent and descent in device px. Weight and italic alone keep
    /// the family's metrics (Parley synthesizes them from the same face), so they make no box.
    internal struct InlineSpanBox {
        var u16Range: Range<Int>
        var ascentPx: Float
        var descentPx: Float
        /// The box's own line height (device px): the paragraph's, or for a span with its own
        /// size `LineHeight::FontSizeRelative(line / style.size)` at that size (`text.rs`).
        var lineHeightPx: Float
    }

    // Widths one ULP apart can straddle a break. Share only exact constraints.
    private struct MeasureKey: Hashable {
        var text: TextUTF8Key
        var style: TextStyle
        var maxWidthBits: UInt32?
        var scale100: Int
        var pillsHash: UInt64 = 0
        var fontEpoch: UInt64 = 1
        var pretty: Bool = false
        var bitmapFallback: Bool = false
    }

    private struct ShapeKey: Hashable {
        var text: TextUTF8Key
        var spans: [TextSpan]?
        var style: TextStyle
        var maxWidthBits: UInt32?
        var scaleBits: UInt32
        var pillsHash: UInt64
        var fontEpoch: UInt64
        var langEpoch: UInt64
        var emitGlyphs: Bool
        var pretty: Bool = false
    }

    private struct ElisionKey: Hashable {
        var text: TextUTF8Key
        var spans: [TextSpan]?
        var style: TextStyle
        var maxWidthBits: UInt32?
        var scale100: Int
        var pillsHash: UInt64
        var fontEpoch: UInt64
        var langEpoch: UInt64
    }

    // Keep the shaped result out of the hash table. A full ShapedText in
    // every unused bucket would consume most of the elision budget.
    private final class CachedElision {
        let elision: TextElision
        let withoutGlyphs: ShapedText
        let cost: Int
        var generation: UInt64
        var epoch: UInt64

        init(elision: TextElision, withoutGlyphs: ShapedText, generation: UInt64, cost: Int, epoch: UInt64) {
            self.elision = elision
            self.withoutGlyphs = withoutGlyphs
            self.generation = generation
            self.cost = cost
            self.epoch = epoch
        }
    }

    internal struct PreparedPill {
        var pillIndex: Int
        var pill: PillChip
        var authU16Lo: Int
        var authU16Hi: Int
        var leadShapedU16: Int
        var labelShapedU16Lo: Int
        var labelShapedU16Hi: Int
        var trailShapedU16: Int?
        var leadWidthPt: Float
        var trailWidthPt: Float
    }

    /// Reference runs include exterior pill boxes and, for by-paragraph text, FSI/PDI.
    /// Glyph emission and editing continue to use the authored byte offsets.
    internal struct MarkedPillText {
        struct Marker {
            let shapedByte: Int
            let authoredByte: Int
            let width: Float
            let isLeading: Bool
        }

        let text: String
        let markers: [Marker]
        private let boundaries: [Int]

        init?(_ source: String, start: Int, ranges: [Range<Int>], isolateLabels: Bool = true,
              padding: (Int, Int) -> (leading: Float, trailing: Float) = { _, _ in (0, 0) }) {
            let bytes = source.utf8
            let end = start + bytes.count
            let first = partitionPoint(ranges) { $0.upperBound <= start }
            guard start < end, first < ranges.count, ranges[first].lowerBound < end else { return nil }
            var result = ""
            var boundaries: [Int] = []
            var markers: [Marker] = []
            var cursor = bytes.startIndex
            for range in ranges[first...] {
                if range.lowerBound >= end { break }
                let lo = max(start, range.lowerBound) - start
                let hi = min(end, range.upperBound) - start
                let lower = bytes.index(bytes.startIndex, offsetBy: lo)
                let upper = bytes.index(lower, offsetBy: hi - lo)
                result += String(decoding: bytes[cursor..<lower], as: UTF8.self)
                let pad = padding(range.lowerBound, range.upperBound)
                // A visible-width neutral in the reference layout gives each exterior box
                // its bidi position even on shapers that give U+FFFC zero width. Only the
                // authored glyphs are painted; the box uses its own measured width.
                if start + lo == range.lowerBound, pad.leading > 0 {
                    markers.append(Marker(shapedByte: result.utf8.count, authoredByte: range.lowerBound,
                                          width: pad.leading, isLeading: true))
                    result += "\u{25A1}"
                    boundaries.append(lo)
                }
                if isolateLabels {
                    result += "\u{2068}"
                    boundaries.append(lo)
                }
                result += String(decoding: bytes[lower..<upper], as: UTF8.self)
                if isolateLabels {
                    result += "\u{2069}"
                    boundaries.append(hi)
                }
                if start + hi == range.upperBound, pad.trailing > 0 {
                    markers.append(Marker(shapedByte: result.utf8.count, authoredByte: range.upperBound,
                                          width: pad.trailing, isLeading: false))
                    result += "\u{25A1}"
                    boundaries.append(hi)
                }
                cursor = upper
            }
            guard !boundaries.isEmpty else { return nil }
            result += String(decoding: bytes[cursor...], as: UTF8.self)
            self.text = result
            self.markers = markers
            self.boundaries = boundaries
        }

        /// The beginning of an authored character, after any adjoining isolate controls.
        func byteOffset(_ authored: Int) -> Int {
            authored + 3 * partitionPoint(boundaries) { $0 <= authored }
        }
    }

    private static func hashPills(_ pills: [PillChip]) -> UInt64 {
        guard !pills.isEmpty else { return 0 }
        var hasher = Hasher()
        for p in pills {
            hasher.combine(p)
        }
        return UInt64(bitPattern: Int64(hasher.finalize()))
    }

    /// Whether paragraph `text` (shaped text, its pills' labels between FSI and PDI when
    /// isolated) lays out right to left, nil when it takes CoreText's natural direction: `style`'s
    /// direction when it has one; under a by-paragraph field's `dirByParagraph`
    /// (`TextStyle.byParagraphStart`) its first strong character outside its isolates, else the
    /// direction of the paragraph before it (`previous`), the first the start flow (`flow_of` /
    /// `key_paragraphs`); else right to left when it reads so.
    internal static func paragraphIsRTL(_ text: String, style: TextStyle, previous: inout Bool?) -> Bool? {
        switch style.direction {
        case .rtl: return true
        case .ltr: return false
        case nil:
            guard let start = style.byParagraphStart else { return isRTLParagraph(text) ? true : nil }
            let rtl = firstStrongDirection(in: text, acrossParagraphs: false).map { $0 == .rtl } ?? previous ?? (start == .rtl)
            previous = rtl
            return rtl
        }
    }

    /// `extraPt` is what inline code grows the lines by (`#983`).
    internal static func specLineHeight(lineCount: Int, lineHeightPt: Float, scale: Float, exact: Bool, extraPt: Float = 0) -> Float {
        let s = max(1.0, scale)
        let rawPx = (Float(max(1, lineCount)) * lineHeightPt + extraPt) * s
        let snappedPx = exact ? ((rawPx * 64.0).rounded() / 64.0) : ceilf(rawPx)
        return snappedPx / s
    }

    internal static func isRTLParagraph(_ text: String) -> Bool {
        firstStrongDirection(in: text, acrossParagraphs: false) == .rtl
    }

    /// Prevents `CTTypesetterSuggestLineBreak` emergency mid-word breaks when `wrapAnywhere == false`,
    /// keeping an overflowing unspaced token on one line to match upstream `parley` word wrapping.
    private static func isLineBreakOpportunity(at pos: Int, in ns: NSString, start: Int, end: Int) -> Bool {
        guard pos > start, pos < end else { return true }
        if let forced = PrettyLineBreaker.pairBreak(ns, at: pos, start: start) { return forced }
        let b = ns.character(at: pos - 1)
        let a = ns.character(at: pos)
        if (0xD800...0xDBFF).contains(b) && (0xDC00...0xDFFF).contains(a) { return false }
        func isWs(_ c: unichar) -> Bool {
            c == 0x20 || c == 0x09 || c == 0x0C || c == 0x200B || (0x2000...0x200A).contains(c) || c == 0x3000
        }
        func isBreakAfterPunct(_ c: unichar) -> Bool {
            c == 0x002D || c == 0x00AD || c == 0x002F || (0x2010...0x2014).contains(c)
        }
        func isCJKOrObj(_ c: unichar) -> Bool {
            (0x2E80...0x9FFF).contains(c) || (0xAC00...0xD7AF).contains(c) ||
            (0xF900...0xFAFF).contains(c) || (0x3040...0x30FF).contains(c) ||
            (0xD800...0xDFFF).contains(c) || c == 0xFFFC
        }
        return isWs(b) || isBreakAfterPunct(b) || isWs(a) || isCJKOrObj(b) || isCJKOrObj(a)
    }

    private static func keepUnbrokenWordIntact(
        _ rawSuggested: Int,
        segStart: Int,
        hardEnd: Int,
        in ns: NSString
    ) -> Int {
        let initial = min(max(1, rawSuggested), hardEnd - segStart)
        var pos = segStart + initial
        if pos >= hardEnd || isLineBreakOpportunity(at: pos, in: ns, start: segStart, end: hardEnd) {
            return initial
        }
        while pos < hardEnd && !isLineBreakOpportunity(at: pos, in: ns, start: segStart, end: hardEnd) {
            pos += 1
        }
        return pos - segStart
    }

    internal static func mergeContiguousBackgrounds(_ boxes: [(SIMD4<Float>, Color)]) -> [(SIMD4<Float>, Color)] {
        guard boxes.count > 1 else { return boxes }
        var out: [(SIMD4<Float>, Color)] = []
        out.reserveCapacity(boxes.count)
        for box in boxes {
            if let last = out.last,
               last.1 == box.1,
               abs(last.0.y - box.0.y) <= 0.5,
               abs(last.0.w - box.0.w) <= 0.5 {
                let lastRight = last.0.x + last.0.z
                let boxRight = box.0.x + box.0.z
                if box.0.x <= lastRight + 1.0 && boxRight >= last.0.x - 1.0 {
                    let minX = min(last.0.x, box.0.x)
                    let maxX = max(lastRight, boxRight)
                    out[out.count - 1].0 = SIMD4<Float>(minX, last.0.y, maxX - minX, last.0.w)
                    continue
                }
            }
            out.append(box)
        }
        return out
    }

    internal struct PreparedSpacer: Sendable {
        var shapedU16: Int
        var widthPt: Float
        var heightPt: Float?
        var isSpanBoxPad: Bool
    }

    private static func preparePills(
        _ pills: [PillChip],
        spanBoxes: [SpanBoxRun] = [],
        inlineBoxes: [InlineBoxRun] = [],
        in authText: String,
        fontSize: Float,
        scale: Float,
        isolate: Bool = false
    ) -> (shapedText: String, map: ShapedText.MarkerMap, prepared: [PreparedPill], spacers: [PreparedSpacer]) {
        let hasPaddedSpanBoxes = spanBoxes.contains { $0.style.padLeft > 0 || $0.style.padRight > 0 }
        let hasInlineBoxes = !inlineBoxes.isEmpty
        guard (!pills.isEmpty || hasPaddedSpanBoxes || hasInlineBoxes), !authText.isEmpty else {
            return (authText, ShapedText.MarkerMap(entries: [], authText: authText, lines: []), [], [])
        }
        let utf8Count = authText.utf8.count
        let indexed = pills.enumerated().sorted { $0.element.range.lowerBound < $1.element.range.lowerBound }
        var valid: [(idx: Int, pill: PillChip)] = []
        var prevEnd = 0
        for (origIdx, p) in indexed {
            let s = p.range.lowerBound
            let e = p.range.upperBound
            guard s >= prevEnd, s < e, e <= utf8Count else { continue }
            guard InlineIconLayout.isUTF8Boundary(s, in: authText),
                  InlineIconLayout.isUTF8Boundary(e, in: authText) else { continue }
            valid.append((origIdx, p))
            prevEnd = e
        }

        // Collect all marker insertions (pills + padded span box leads/trails + inline boxes) at valid
        // UTF-8 boundaries in deterministic order: closing trailers (group 0) before inline boxes
        // (group 1) before opening leads (group 2).
        enum EventKind {
            case pillLead(validIdx: Int)
            case pillTrail(validIdx: Int)
            case spanPad(widthPt: Float, isTrail: Bool)
            case inlineBox(widthPt: Float, heightPt: Float)
        }
        struct InsertEvent {
            var byteOffset: Int
            var group: Int
            var order: Int
            var kind: EventKind
        }
        var events: [InsertEvent] = []
        var order = 0
        for (vIdx, item) in valid.enumerated() {
            let p = item.pill
            events.append(InsertEvent(byteOffset: p.range.lowerBound, group: 2, order: order, kind: .pillLead(validIdx: vIdx)))
            order += 1
            if !p.isBare && p.inlineImage == nil {
                events.append(InsertEvent(byteOffset: p.range.upperBound, group: 0, order: order, kind: .pillTrail(validIdx: vIdx)))
                order += 1
            } else if isolate {
                // Closing isolate PDI at the end of a bare/replaced pill when isolate mode is active.
                events.append(InsertEvent(byteOffset: p.range.upperBound, group: 0, order: order, kind: .pillTrail(validIdx: vIdx)))
                order += 1
            }
        }
        if hasPaddedSpanBoxes {
            for sb in spanBoxes {
                let lo = min(max(0, Int(clamping: sb.start)), utf8Count)
                let hi = min(max(lo, Int(clamping: sb.end)), utf8Count)
                guard lo < hi,
                      InlineIconLayout.isUTF8Boundary(lo, in: authText),
                      InlineIconLayout.isUTF8Boundary(hi, in: authText) else { continue }
                let leftPx = PillMetrics.spacerPx(sb.style.padLeft, scale: scale)
                let rightPx = PillMetrics.spacerPx(sb.style.padRight, scale: scale)
                if !sb.style.isOpenStart && leftPx > 0 {
                    events.append(InsertEvent(byteOffset: lo, group: 2, order: order, kind: .spanPad(widthPt: leftPx / scale, isTrail: false)))
                    order += 1
                }
                if !sb.style.isOpenEnd && rightPx > 0 {
                    events.append(InsertEvent(byteOffset: hi, group: 0, order: order, kind: .spanPad(widthPt: rightPx / scale, isTrail: true)))
                    order += 1
                }
            }
        }
        if hasInlineBoxes {
            for ib in inlineBoxes {
                let at = min(max(0, ib.offset), utf8Count)
                guard InlineIconLayout.isUTF8Boundary(at, in: authText) else { continue }
                events.append(InsertEvent(byteOffset: at, group: 1, order: order, kind: .inlineBox(widthPt: ib.box.width, heightPt: ib.box.height)))
                order += 1
            }
        }
        guard !events.isEmpty else {
            return (authText, ShapedText.MarkerMap(entries: [], authText: authText, lines: []), [], [])
        }
        events.sort { a, b in
            if a.byteOffset != b.byteOffset { return a.byteOffset < b.byteOffset }
            if a.group != b.group { return a.group < b.group }
            return a.order < b.order
        }

        let pm = PillMetrics(size: fontSize)
        var shaped = ""
        shaped.reserveCapacity(authText.utf8.count + events.count * 6)
        var entries: [ShapedText.MarkerMap.Entry] = []
        var spacers: [PreparedSpacer] = []

        struct PartialPill {
            var pillIndex: Int
            var pill: PillChip
            var authU16Lo: Int = 0
            var authU16Hi: Int = 0
            var leadShapedU16: Int = 0
            var labelShapedU16Lo: Int = 0
            var labelShapedU16Hi: Int = 0
            var trailShapedU16: Int? = nil
            var leadWidthPt: Float = 0
            var trailWidthPt: Float = 0
        }
        var partials: [PartialPill] = valid.map { PartialPill(pillIndex: $0.idx, pill: $0.pill) }

        let utf8View = authText.utf8
        var prevAuthIndex = authText.startIndex
        var prevAuthByte = 0
        var prevAuthU16 = 0
        var shapedU16 = 0

        func advanceTo(byteOffset: Int) {
            guard byteOffset > prevAuthByte else { return }
            let nextIdx = String.Index(utf8View.index(utf8View.startIndex, offsetBy: byteOffset), within: authText)!
            let slice = authText[prevAuthIndex..<nextIdx]
            let u16 = slice.utf16.count
            shaped.append(contentsOf: slice)
            shapedU16 += u16
            prevAuthU16 += u16
            prevAuthIndex = nextIdx
            prevAuthByte = byteOffset
        }

        for ev in events {
            advanceTo(byteOffset: ev.byteOffset)
            switch ev.kind {
            case .pillLead(let vIdx):
                let pill = partials[vIdx].pill
                let leadW = pm.spacersPx(for: pill, scale: scale).lead / scale
                let leadU16 = shapedU16
                entries.append(.init(shapedU16: leadU16, authU16: prevAuthU16, isTrail: false))
                shaped.append("\u{FFFC}")
                shapedU16 += 1
                if isolate {
                    entries.append(.init(shapedU16: shapedU16, authU16: prevAuthU16, isTrail: false))
                    shaped.append("\u{2068}")
                    shapedU16 += 1
                }
                partials[vIdx].authU16Lo = prevAuthU16
                partials[vIdx].leadShapedU16 = leadU16
                partials[vIdx].labelShapedU16Lo = shapedU16
                partials[vIdx].leadWidthPt = leadW
                if pill.isBare || pill.inlineImage != nil {
                    // For bare/replaced pills without a trail event (isolate == false), compute label end now.
                    let hiIdx = String.Index(utf8View.index(utf8View.startIndex, offsetBy: pill.range.upperBound), within: authText)!
                    let labelU16 = authText[prevAuthIndex..<hiIdx].utf16.count
                    partials[vIdx].authU16Hi = prevAuthU16 + labelU16
                    partials[vIdx].labelShapedU16Hi = shapedU16 + labelU16
                }
            case .pillTrail(let vIdx):
                let pill = partials[vIdx].pill
                partials[vIdx].authU16Hi = prevAuthU16
                partials[vIdx].labelShapedU16Hi = shapedU16
                if isolate {
                    entries.append(.init(shapedU16: shapedU16, authU16: prevAuthU16, isTrail: true))
                    shaped.append("\u{2069}")
                    shapedU16 += 1
                }
                if !pill.isBare && pill.inlineImage == nil {
                    let trailW = pm.spacersPx(for: pill, scale: scale).trail / scale
                    let tu16 = shapedU16
                    entries.append(.init(shapedU16: tu16, authU16: prevAuthU16, isTrail: true))
                    shaped.append("\u{FFFC}")
                    shapedU16 += 1
                    partials[vIdx].trailShapedU16 = tu16
                    partials[vIdx].trailWidthPt = trailW
                }
            case .spanPad(let widthPt, let isTrail):
                let u16 = shapedU16
                entries.append(.init(shapedU16: u16, authU16: prevAuthU16, isTrail: isTrail))
                shaped.append("\u{FFFC}")
                shapedU16 += 1
                spacers.append(PreparedSpacer(shapedU16: u16, widthPt: widthPt, heightPt: nil, isSpanBoxPad: true))
            case .inlineBox(let widthPt, let heightPt):
                let u16 = shapedU16
                entries.append(.init(shapedU16: u16, authU16: prevAuthU16, isTrail: false))
                shaped.append("\u{FFFC}")
                shapedU16 += 1
                spacers.append(PreparedSpacer(shapedU16: u16, widthPt: widthPt, heightPt: heightPt, isSpanBoxPad: false))
            }
        }
        shaped.append(contentsOf: authText[prevAuthIndex...])
        let prepared: [PreparedPill] = partials.map { p in
            PreparedPill(
                pillIndex: p.pillIndex,
                pill: p.pill,
                authU16Lo: p.authU16Lo,
                authU16Hi: p.authU16Hi,
                leadShapedU16: p.leadShapedU16,
                labelShapedU16Lo: p.labelShapedU16Lo,
                labelShapedU16Hi: p.labelShapedU16Hi,
                trailShapedU16: p.trailShapedU16,
                leadWidthPt: p.leadWidthPt,
                trailWidthPt: p.trailWidthPt
            )
        }
        return (shaped, ShapedText.MarkerMap(entries: entries, authText: authText, lines: []), prepared, spacers)
    }

    private let lock = NSLock()
    public let glyphAtlas: GlyphAtlas
    private var emission: GlyphEmission?
    internal var glyphEmission: GlyphEmission? { lock.withLock { emission } }
    internal func updateGlyphEmission(_ mutate: (inout GlyphEmission) -> Void) {
        lock.withLock {
            var updated = emission ?? GlyphEmission()
            mutate(&updated)
            emission = updated.active ? updated : nil
        }
    }
    /// Installed while constructing a frame for a renderer that can bind quadratic glyph records.
    internal var outlineRendererSupport: ((Bool) -> (outlines: Bool, lcd: Bool))?
    internal var outlinePaths = OutlinePaths()

    public var drawsOutlines: Bool { smoothing.isOutlineMode && glyphAtlas.canDrawOutlines }
    private var glidingOutlines = true

    /// Fixed-scale scrolling and translation can reuse atlas masks on low-fill-rate GPUs.
    /// Actual scale animation can still draw outlines when this switch is off.
    public var outlineGliding: Bool { lock.withLock { glidingOutlines } }
    public var drawsOutlineGlides: Bool { outlineGliding && drawsOutlines }

    @discardableResult
    public func setOutlineGliding(_ enabled: Bool) -> Bool {
        lock.withLock {
            guard glidingOutlines != enabled else { return false }
            glidingOutlines = enabled
            return true
        }
    }


    /// A retained outline draw skips shaping, but it must still visit
    /// the moving path so its first resting frame can place atlas masks.
    public func keepOutlineMoving(_ node: UInt64) {
        if drawsOutlines { outlinePaths.keepMoving(node) }
    }
    private var outlinePathsRevision: UInt64 = 0
    public let glyphCache: GlyphReplayCache
    public let dynamicIcons: DynamicIconCache
    public let colorIcons = ColorIconRasterizer()
    internal let animatedIcons = SVGAnimatedIcons()
    private var languageTagOverride: String?
    /// Per-script fallback families (`TextSystem::script_fallbacks`, upstream `2bc25b066`; `ScriptFonts.swift`).
    internal let scriptFallbacks = ScriptFallbackBox()
    internal let asyncSystemFonts = AsyncSystemFonts()
    private var measurementProvider: (any TextMeasurer)?
    public var measurer: (any TextMeasurer)? { lock.withLock { measurementProvider } }
    public var hasMeasurer: Bool { measurer != nil }

    public func setMeasurer(_ value: (any TextMeasurer)?) {
        lock.withLock { measurementProvider = value }
        invalidateMeasurements()
    }

    /// Notify Rune that a provider's metrics changed. Advance only this text
    /// system's family epoch so unrelated windows retain their shaped text.
    public func invalidateMeasurements() {
        lock.lock()
        FontFamiliesRegistry.advance(&ownFamilies)
        lock.unlock()
        dropShapedLayouts()
    }
    private var usesScopedFamilies = true
    public private(set) var isIsolated = false
    private var systemFontsOverride: Bool?
    private var selectionStorage: LocalFontSelection?
    private var privateSelection: LocalFontSelection? {
        get { selectionStorage }
        set {
            selectionStorage = newValue
            selectionLease.set(Int64(newValue?.heapBytes ?? 0))
        }
    }
    private var privatePUA: LazyPUAFonts?
    internal private(set) var onDemandFonts = OnDemandFonts.shared
    private var demandEpoch: UInt64 = 0
    private var demandFallbacks: [String] = []

    var onDemandBehind: Bool {
        let epoch = onDemandFonts.epoch
        return epoch != 0 && lock.withLock { demandEpoch != epoch }
    }

    /// New lazy rules must get a chance to match runs already in the layout
    /// cache. New fallback families also alter the cascade of a cached font.
    @discardableResult
    func followOnDemand() -> Bool {
        let epoch = onDemandFonts.epoch
        guard epoch != 0 else { return false }
        let changed = lock.withLock {
            guard demandEpoch != epoch else { return false }
            demandEpoch = epoch
            demandFallbacks = onDemandFonts.fallbackFamilies
            #if canImport(CoreText) && canImport(CoreGraphics)
            fontCache.removeAll(keepingCapacity: true)
            #endif
            return true
        }
        if changed { dropShapedLayouts() }
        return changed
    }
    private var facesTaken = 0

    public var fullFacesBehind: Bool {
        guard !isIsolated else { return false }
        let count = FullFaceRegistry.shared.count
        return count != 0 && lock.withLock { facesTaken < count }
    }

    /// Bring this window up to the current process registry. Face decoding
    /// and native registration stay outside both the window and registry locks.
    @discardableResult
    public func followFullFaces() -> Bool {
        guard !isIsolated else { return false }
        let count = FullFaceRegistry.shared.count
        guard count > 0 else { return false }
        let start = lock.withLock { facesTaken }
        guard start < count else { return false }
        let pending = FullFaceRegistry.shared.since(start)
        guard !pending.isEmpty else { return false }
        lock.lock()
        guard start + pending.count > facesTaken else { lock.unlock(); return false }
        var selection = privateSelection ?? LocalFontSelection()
        for entry in pending.dropFirst(facesTaken - start) {
            selection.merge(entry.selection, replace: !entry.additive)
            if entry.privateUse {
                for name in entry.families where !selection.pua.contains(name) { selection.pua.append(name) }
            }
        }
        facesTaken = start + pending.count
        privateSelection = selection
        ownFamilies.aliases.merge(selection.aliases)
        lock.unlock()
        dropShapedLayouts()
        return true
    }

    public var systemFontsAllowed: Bool { systemFontsOverride != false && systemFontsEnabled() }

    internal var localFontSelection: LocalFontSelection? {
        let (own, scope, follows, fallback) = lock.withLock {
            (privateSelection, ownFamilies, usesScopedFamilies, demandFallbacks)
        }
        let families = follows ? (FontFamiliesRegistry.threadOverride ?? scope) : scope
        let active = families.fontSet
        var selection = own
        if let active, !active.selection.names.isEmpty {
            if selection == nil { selection = active.selection }
            else { selection?.merge(active.selection, replace: true) }
        }
        if asyncSystemFonts.isEnabled {
            let pending = asyncSystemFonts.pendingFamilies
            if !pending.isEmpty {
                if selection == nil { selection = LocalFontSelection() }
                selection?.pendingSystem = pending
            }
        }
        if !fallback.isEmpty || families.emojiFamily != nil {
            if selection == nil { selection = LocalFontSelection() }
            selection?.onDemand = fallback
            selection?.preferredEmoji = families.emojiFamily
        }
        if !families.familyFeatures.isEmpty {
            if selection == nil { selection = LocalFontSelection() }
            selection?.familyFeatureDefaults = families.familyFeatures
            selection?.familyFeatureStamp = families.familyFeatureStamp
        }
        if selection != nil { selection?.system = systemFontsAllowed }
        return selection
    }
    #if os(Windows) || os(Linux) || (os(WASI) && RUNE_BROWSER_TEXT)
    // Each window or browser document can choose different faces for the same family slot.
    private var desktopFaceBoxes: (epoch: UInt64, boxes: DesktopFaceBoxes)?
    #endif
    private var ownFamilies: FontFamiliesRegistry.State
    private var followedWindowEpoch: UInt64?
    private var followedFamilyFeaturesEpoch = FamilyFeaturesRegistry.chosen.epoch
    private var lastFontSettingsEpoch = FontFamiliesRegistry.settingsEpoch
    private var lastObservedFontEpoch: UInt64 = 0
    private var lastObservedLanguageEpoch: UInt64 = TextLanguageRegistry.currentEpoch()
    #if canImport(CoreText) && canImport(CoreGraphics)
    private var fontCache: [FontKey: CTFont] = [:]
    private let fontCacheLease = TextMemory.fonts.track(0)
    #endif
    private struct PrimaryFontCacheKey: Hashable, Sendable {
        var family: FontFamily
        var weight10: UInt16
        var italic: Bool

        init(family: FontFamily, weight: Float, italic: Bool) {
            self.family = family
            self.weight10 = UInt16(clamping: Int((weight.clamped(to: 100...900) * 10.0).rounded()))
            self.italic = italic
        }
    }
    /// Bounded primary-font `trak` cache (`system/fonts.rs::primary_traks`, cap 256, trim > 64 at rest, `b765b9ad2`).
    private var primaryTraks: [PrimaryFontCacheKey: Trak?] = [:]
    /// Bounded primary-font hidden axes cache (`system/fonts.rs::primary_axes`, cap 256, trim > 64 at rest, `b765b9ad2`).
    private var primaryAxes: [PrimaryFontCacheKey: [(UInt32, Float)]] = [:]
    private let trakCache = TrakCache()
    /// Loaded system CJK coverage tracker (`60ee12143`): skips redundant platform fallback lookups
    /// for CJK scalars already covered by loaded system CJK fonts.
    internal var cjkFallbackState = CJKFallbackCoverageState()
    /// Measured sizes stamped with the layout commit (`layoutCommitSeq`) they were last used in (`#905` rest eviction).
    private var measureCache: [MeasureKey: (size: Vec2, usedGeneration: UInt64)] = [:]

    private struct TypesetterKey: Hashable {
        var text: TextUTF8Key
        var spans: [TextSpan]?
        var pills: [PillChip]
        var shapingStyle: TextStyle
        var scaleBit: UInt32
        var languageTag: String?
        var fontEpoch: UInt64

        init(text: String, spans: [TextSpan]?, pills: [PillChip], style: TextStyle, scale: Float, languageTag: String?, fontEpoch: UInt64) {
            self.text = TextUTF8Key(text)
            self.spans = spans
            self.pills = pills
            var normalized = style
            normalized.align = .leading
            normalized.wrap = .wrap
            normalized.wrapAnywhere = false
            normalized.paragraphBlocks = []
            normalized.placeholderIndent = 0
            normalized.hangingIndent = .none
            normalized.textIndent = 0
            normalized.lineLayouts = []
            normalized.codeBlockStyle = .default
            normalized.elide = .end
            normalized.middleTruncate = nil
            normalized.maxLines = 0
            normalized.exactLines = false
            self.shapingStyle = normalized
            self.scaleBit = scale.bitPattern
            self.languageTag = languageTag
            self.fontEpoch = fontEpoch
        }
    }

    private var requestedSmoothing: FontSmoothing = .platformDefault
    private var subpixelState: SubpixelState = .auto

    /// Effective mode. Assigning it records the requested mode so a grayscale
    /// fallback can be reversed on a different monitor.
    public var smoothing: FontSmoothing {
        get { drawnSmoothing }
        set { setFontSmoothing(newValue) }
    }

    public func fontSmoothing() -> FontSmoothing { requestedSmoothing }

    public func setFontSmoothing(_ mode: FontSmoothing) {
        if glyphAtlas.pipelineOverride(for: smoothing) != nil {
            glyphAtlas.setPipelineOverride(nil, for: smoothing)
            forgetRasterState()
        }
        requestedSmoothing = mode
        // Resolving an LCD preference is independent of AppleFontSmoothing.
        // Native hosts supply their per-window order before first paint.
        if mode.isLCD && needsSubpixelDetection() && outlineRendererSupport != nil {
            setDetectedSubpixelOrder(.systemOrder())
        }
        drawnSmoothing = resolvedSmoothing(in: displayContext)
    }

    public func subpixelOrder() -> SubpixelOrder {
        lock.withLock { subpixelState.current(respectUser: _respectUserFontSmoothing) }
    }

    internal var shouldRefreshSubpixelOrder: Bool {
        requestedSmoothing.isLCD && lock.withLock { _respectUserFontSmoothing && !subpixelState.isExplicit }
    }

    public func needsSubpixelDetection() -> Bool {
        requestedSmoothing.isLCD && lock.withLock { _respectUserFontSmoothing && subpixelState == .auto }
    }

    @discardableResult
    public func setSubpixelOrder(_ order: SubpixelOrder) -> Bool {
        updateSubpixelOrder(.explicit(order))
    }

    @discardableResult
    public func setDetectedSubpixelOrder(_ order: SubpixelOrder) -> Bool {
        updateSubpixelOrder(.detected(order))
    }

    private func updateSubpixelOrder(_ next: SubpixelState) -> Bool {
        let previous = subpixelOrder()
        let oldMode = smoothing
        let accepted = lock.withLock {
            guard next.isExplicit || !subpixelState.isExplicit else { return false }
            subpixelState = next
            return true
        }
        guard accepted else { return false }
        setDisplayContext(displayContext)
        return subpixelOrder() != previous || smoothing != oldMode
    }

    private func resolvedSmoothing(in context: ResolvedTextContext) -> FontSmoothing {
        let requested = requestedSmoothing
        guard requested.isLCD else { return requested }
        let layout = context.effectiveSubpixel(for: requested, dualSourceSupported: true)
        return requested.drawn(lcdOK: layout.isSubpixel)
    }

    internal func frameSmoothing() -> FontSmoothing {
        let mode = resolvedSmoothing(in: displayContext)
        guard mode.isLCD, let prepare = outlineRendererSupport else { return mode }
        let support = prepare(true)
        #if os(Windows) && canImport(CRuneDesktopText)
        if mode == .clearType && rune_windows_direct_write_available() == 0 { return .directWrite }
        #endif
        return mode.drawn(lcdOK: support.outlines && support.lcd)
    }

    internal func applyFrameSmoothing() {
        guard requestedSmoothing.isLCD else { return }
        let mode = frameSmoothing()
        if mode != smoothing { drawnSmoothing = mode }
    }

    private var drawnSmoothing: FontSmoothing = .platformDefault {
        didSet {
            // `set_font_smoothing`: `PipelineState::from_mode` never queries `AppleFontSmoothing`
            // (upstream e1394b86f); `.on` honouring the host preference stays deferred.
            let state = ApplePipelineState.fromMode(smoothing, respectUserSmoothing: respectUserFontSmoothing)
            lock.withLock { _applePipelineState = state }
            glyphAtlas.setLCD(smoothing.isLCD)
            if smoothing != oldValue {
                lock.lock()
                measureCache.removeAll(keepingCapacity: true)
                shapeCache.removeAll(keepingCapacity: true)
                clearElisions(keepingCapacity: true)
                typesetterCache.removeAll(keepingCapacity: true)
                preparedShapeCache.removeAll(keepingCapacity: true)
                clearLayoutSlots()
                lock.unlock()
            }
        }
    }

    /// Whether `FontSmoothing.on` honours the host macOS `AppleFontSmoothing` user setting
    /// (`true` for live windows; `false` for deterministic headless runs / explicit overrides, upstream #2665).
    private var _respectUserFontSmoothing: Bool = true
    private var _displayContext: ResolvedTextContext = .headlessDefault

    public var respectUserFontSmoothing: Bool {
        lock.withLock { _respectUserFontSmoothing }
    }

    internal var displayContext: ResolvedTextContext {
        lock.withLock { _displayContext }
    }

    /// Active resolved display profile for subpixel AA, LCD FIR filter, OLED tuning, and gamma/contrast.
    public var displayProfile: ResolvedTextDisplayProfile {
        lock.withLock { _displayContext.profile }
    }

    /// Applies an explicit `ResolvedTextDisplayProfile` directly to this `TextSystem` and its `GlyphAtlas`.
    /// Returns `true` when rasterization-relevant display settings changed and shaping caches were invalidated.
    @discardableResult
    public func setDisplayProfile(_ profile: ResolvedTextDisplayProfile, scale: Float = 1.0) -> Bool {
        let isDefault = profile == .headlessDefault && scale == 1.0
        let context = ResolvedTextContext(
            profile: profile,
            hasDisplayOrPolicy: !isDefault,
            explicitStripeRequest: profile.effectiveSubpixel.isStripe,
            liveWindowsClearTypeLCD: false,
            subpixelDenied: !isDefault && !profile.effectiveSubpixel.isSubpixel,
            scale: (scale.isFinite && scale > 0) ? scale : 1.0,
            srgbBlend: displayContext.srgbBlend,
            opaqueTarget: displayContext.opaqueTarget
        )
        return setDisplayContext(context)
    }

    @discardableResult
    internal func setDisplayContext(_ source: ResolvedTextContext) -> Bool {
        var context = source
        let (changed, needsInvalidation): (Bool, Bool) = lock.withLock {
            // An unspecified order lets Swift's display profile continue to choose
            // geometry. Explicit choices apply even to deterministic captures.
            switch subpixelState {
            case .explicit(let order): context.horizontalOrder = order
            case .detected(let order) where _respectUserFontSmoothing: context.horizontalOrder = order
            default: context.horizontalOrder = nil
            }
            guard _displayContext != context else { return (false, false) }
            let invalid = _displayContext.rasterizationDiffers(from: context)
            _displayContext = context
            if invalid {
                measureCache.removeAll(keepingCapacity: true)
                shapeCache.removeAll(keepingCapacity: true)
                clearElisions(keepingCapacity: true)
                typesetterCache.removeAll(keepingCapacity: true)
                preparedShapeCache.removeAll(keepingCapacity: true)
                layoutCache.removeAll(keepingCapacity: true)
                clearLayoutSlots()
            }
            return (true, invalid)
        }
        guard changed else { return false }
        glyphAtlas.setDisplayContext(context)
        if requestedSmoothing.isLCD {
            let resolved = resolvedSmoothing(in: context)
            if resolved != smoothing { drawnSmoothing = resolved }
        }
        return needsInvalidation
    }

    /// Controls whether `FontSmoothing.on` honours the host macOS `AppleFontSmoothing` user setting.
    /// Returns `true` when the active `applePipeline` actually changed (`193336757`).
    ///
    /// Never queries the host `AppleFontSmoothing` preference itself (upstream e1394b86f): a
    /// deferred side of the transition compares against the process-wide cached value only.
    @discardableResult
    public func setRespectUserFontSmoothing(_ respect: Bool) -> Bool {
        let mode = smoothing
        let oldOrder = subpixelOrder()
        let changedSetting: Bool = lock.withLock {
            guard _respectUserFontSmoothing != respect else { return false }
            _respectUserFontSmoothing = respect
            return true
        }
        guard changedSetting else { return false }
        let prevPipeline = peekApplePipeline(mode: mode, respect: !respect)
        let nextState = ApplePipelineState.fromMode(mode, respectUserSmoothing: respect)
        lock.withLock { _applePipelineState = nextState }
        let nextPipeline = peekApplePipeline(mode: mode, respect: respect)
        glyphAtlas.respectUserFontSmoothing = respect
        let pipelineChanged: Bool
        switch (prevPipeline, nextPipeline) {
        case let (a?, b?): pipelineChanged = a != b
        // `(Deferred, Resolved(b))`: `cached_smoothing_allowed_by_user().is_some_and(..)`.
        case (nil, _?): pipelineChanged = false
        // `(Resolved(a), Deferred)`: `cached_smoothing_allowed_by_user().is_none_or(..)`.
        case (_?, nil): pipelineChanged = true
        case (nil, nil): pipelineChanged = false
        }
        lock.lock()
        measureCache.removeAll(keepingCapacity: true)
        shapeCache.removeAll(keepingCapacity: true)
        clearElisions(keepingCapacity: true)
        typesetterCache.removeAll(keepingCapacity: true)
        preparedShapeCache.removeAll(keepingCapacity: true)
        layoutCache.removeAll(keepingCapacity: true)
        clearLayoutSlots()
        lock.unlock()
        let displayChanged = setDisplayContext(displayContext)
        return pipelineChanged || displayChanged || mode != smoothing || oldOrder != subpixelOrder()
    }

    /// `macos::smoothing::PipelineState`: the active mode's CoreGraphics pipeline, resolved or
    /// deferred until first observation (`FontSmoothing.on` honouring `AppleFontSmoothing`).
    private var _applePipelineState: ApplePipelineState = ApplePipelineState.fromMode(.platformDefault, respectUserSmoothing: true)

    /// Whether the Apple pipeline is still waiting to resolve `AppleFontSmoothing` on first use
    /// (`TextSystem::apple_pipeline_deferred`, upstream e1394b86f).
    internal var applePipelineDeferred: Bool {
        lock.withLock { _applePipelineState == .deferred }
    }

    /// The active pipeline without querying the host preference: `nil` when it would need the
    /// uncached `AppleFontSmoothing` value.
    private func peekApplePipeline(mode: FontSmoothing, respect: Bool) -> ApplePipeline? {
        guard respect else { return mode.pipeline(smoothingAllowedByUser: true) }
        if let level = displayProfile.appleFontSmoothingLevel {
            return mode.pipeline(smoothingAllowedByUser: level > 0)
        }
        guard mode.honoursUserSmoothing else { return mode.pipeline(smoothingAllowedByUser: true) }
        if case let .resolved(p) = lock.withLock({ _applePipelineState }) { return p }
        return AppleFontSmoothingPreference.cachedSmoothingAllowedByUser.map { mode.pipeline(smoothingAllowedByUser: $0) }
    }

    /// Resolves and caches a deferred pipeline (`Smoothing::resolve`): the first glyph
    /// rasterization / pipeline read of a live `.on` text system queries `AppleFontSmoothing` once.
    @discardableResult
    private func resolveApplePipeline() -> ApplePipeline {
        let mode = smoothing
        let state = lock.withLock { _applePipelineState }
        switch state {
        case let .resolved(p):
            return p
        case .deferred:
            let p = mode.pipeline
            lock.withLock { _applePipelineState = .resolved(p) }
            return p
        }
    }

    public func effectivePipeline(for mode: FontSmoothing) -> ApplePipeline {
        if let override = glyphAtlas.pipelineOverride(for: mode) { return override }
        guard respectUserFontSmoothing else {
            return mode.pipeline(smoothingAllowedByUser: true)
        }
        if let level = displayProfile.appleFontSmoothingLevel {
            return mode.pipeline(smoothingAllowedByUser: level > 0)
        }
        return mode.pipeline
    }

    /// Override the active CoreGraphics stages until setFontSmoothing is called.
    public func setApplePipeline(_ pipeline: ApplePipeline) {
        guard glyphAtlas.pipelineOverride(for: smoothing) != pipeline else { return }
        glyphAtlas.setPipelineOverride(pipeline, for: smoothing)
        forgetRasterState()
    }

    internal var cachedEmissionPipeline: ApplePipeline? {
        glyphAtlas.pipelineOverride(for: smoothing)
            ?? peekApplePipeline(mode: smoothing, respect: respectUserFontSmoothing)
    }

    public var applePipeline: ApplePipeline {
        let mode = smoothing
        if let override = glyphAtlas.pipelineOverride(for: mode) { return override }
        guard respectUserFontSmoothing else { return mode.pipeline(smoothingAllowedByUser: true) }
        if let level = displayProfile.appleFontSmoothingLevel {
            return mode.pipeline(smoothingAllowedByUser: level > 0)
        }
        return resolveApplePipeline()
    }

    /// Whether a hidden window still holds masks, rasterized color icons,
    /// animation slots, glyph runs, or outline records.
    public var hasMasks: Bool {
        glyphAtlas.hasMasks || !glyphCache.isEmpty || colorIcons.imageCount > 0 || animatedIcons.cachedSlotCount > 0
    }

    /// Frees the glyph and icon mask pages, placement and icon maps, fill queues, outline records
    /// (keeping the renderer's support and row limit), shaped glyph runs and colour glyphs,
    /// advancing the atlas page generation so no earlier placement or slot matches again
    /// (`TextSystem::release_masks`, upstream 72250ec39). Layout metrics, compiled icon
    /// animations and icon classifications stay; the next draw re-rasterizes what it needs.
    public func releaseMasks() { releaseMasks(keepingBacking: false) }

    public func releaseMasksKeepingBacking() { releaseMasks(keepingBacking: true) }

    private func releaseMasks(keepingBacking: Bool) {
        if keepingBacking { glyphAtlas.releaseMasksKeepingBacking() }
        else { glyphAtlas.releaseMasks() }
        glyphCache.release()
        colorIcons.releaseImages()
        animatedIcons.releaseSlots()
        lock.lock()
        shapeCache.removeAll(keepingCapacity: false)
        clearElisions(keepingCapacity: false)
        lock.unlock()
    }

    /// Discard hidden-window layout and raster work without invalidating
    /// callers' retained snapshots or changing font configuration.
    public func releaseHidden() {
        glyphEmission?.effects?.trim()
        resetShapingCaches()
        releaseMasks()
        lock.withLock {
            measureCache = [:]
            typesetterCache = [:]
            preparedShapeCache = [:]
            layoutCache = [:]
            clearLayoutSlots()
            primaryTraks = [:]
            primaryAxes = [:]
            syncPrimaryFontTables()
            hasPreparedWidthSlots = false
            _rasterRevision &+= 1
            outlinePaths = OutlinePaths()
            outlinePathsRevision &+= 1
        }
        paragraphState.release()
        tabularCache.release()
        glyphAtlas.trimMasks(idle: true)
        trakCache.rest()
        colorIcons.trimUnused()
        animatedIcons.trimUnused(keepHeld: false)
        dynamicIcons.trim()
        SystemFontPrewarm.trimIdle()
        SystemFontFiles.shared.trimIdle()
        #if os(Windows) && canImport(CRuneDesktopText)
        rune_windows_trim_text_cache(2)
        #endif
    }

    /// A retained layout may remain visible without re-emitting glyphs.
    public func touchGlyphCacheLayouts(_ layouts: some Sequence<TextLayoutBox>) {
        glyphCache.touchTextLayouts(layouts)
    }

    public func touchGlyphCacheLayout(_ layout: TextLayoutBox) {
        glyphCache.touchTextLayouts(CollectionOfOne(layout))
    }

    private struct CachedShape {
        var shaped: ShapedText
        var usedGeneration: UInt64
        var pages: Set<UInt16>
        var atlasResets: UInt64
    }

    private var shapeCache: [ShapeKey: CachedShape] = [:]
    private var elisionCache: [ElisionKey: CachedElision] = [:]
    private var typesetterCache: [TypesetterKey: TextPreparedShape] = [:]
    #if canImport(CoreText) && canImport(CoreGraphics)
    private var preparedShapeCache: [TextShapeKey: TextPreparedShape] = [:]
    #else
    private var preparedShapeCache: [TextShapeKey: ShapedText.DesktopParagraph] = [:]
    #endif
    private var layoutCache: [TextShapeKey: TextLayoutBox] = [:]
    private var layoutCacheIdentity = TextLayoutCacheIdentity()

    private var layoutCommitSeq: UInt64 = 0
    private var layoutCacheCost: UInt64 = 0
    private var preparedPass: UInt64 = 0
    private var hasPreparedWidthSlots = false
    @TaskLocal private static var preparingSystem: TextSystem?
    private var _shapedCount: Int = 0
    private var _rebrokenCount: Int = 0
    private var _typesetterRebrokenCount: Int = 0
    private var elisionEpoch: UInt64 = 0
    private var _shapeCount: UInt64 = 0
    internal private(set) var measureMissCount: Int = 0
    internal private(set) var shapeMissCount: Int = 0
    internal private(set) var shapedBuildCount: Int = 0
    private var shapeCallCounter: UInt64 = 0
    /// By-paragraph field layouts, printable ASCII's measures and the lazy paste's scratch
    /// (`text/paragraphs.rs`, `text/paragraphs/lazy.rs`).
    internal let paragraphState = ParagraphState()
    internal let runCellLayouts = RunCellLayoutCache()

    private var _rasterRevision: UInt64 = 0
    internal var rasterRevision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _rasterRevision
    }

    /// Forget placed glyph runs while retaining line breaks, native shapes and the atlas.
    public func forgetRasterState() {
        lock.lock()
        shapeCache = shapeCache.filter { !$0.key.emitGlyphs }
        layoutCache = layoutCache.mapValues { box in
            guard box.hasGlyphs || box.windowPaint != nil else { return box }
            // A previous frame or an active flight can still own the placed box.
            // Clone its measurements and leave that snapshot untouched.
            let measured = box.clone()
            measured.ordinaryCache = box.ordinaryCache
            box.ordinaryCache = nil
            measured.lastUsedCommit = box.lastUsedCommit
            measured.hasGlyphs = false
            measured.shaped.glyphs = []
            measured.shaped.lineGlyphRanges = []
            measured.rasterWindow = nil
            measured.desktopAtlasResets = nil
            measured.desktopPages = []
            #if canImport(CoreText) && canImport(CoreGraphics)
            measured.shaped.glyphPens = []
            measured.shaped.glyphPlacements = nil
            #elseif canImport(CRuneDesktopText) && !canImport(CoreText)
            measured.shaped.desktopRestingText = nil
            measured.desktopRasterLayout = box.desktopRasterLayout
            #endif
            return measured
        }
        _rasterRevision &+= 1
        lock.unlock()
        glyphCache.clear()
    }

    /// A fresh raster starts each outline path at rest, even just after a moving frame.
    internal func beginOutlineFrame() {
        let revision = rasterRevision
        if outlinePathsRevision != revision {
            outlinePaths = OutlinePaths()
            outlinePathsRevision = revision
        }
        outlinePaths.beginFrame()
    }

    // Called under the text lock. A mounted box can stamp an ordinary slot without
    // hashing only while it is that slot's resident. Prepared widths use their base key.
    private func storeLayout(_ box: TextLayoutBox, for key: TextShapeKey) {
        // Keep the line geometry available but never reuse partial glyphs.
        if box.hasGlyphs && glyphAtlas.missedThisFrame {
            box.hasGlyphs = false
            return
        }
        if let previous = layoutCache.updateValue(box, forKey: key) {
            previous.ordinaryCache = nil
            layoutCacheCost -= UInt64(previous.cacheCost)
        }
        layoutCacheCost += UInt64(box.cacheCost)
        layoutLease.sync(layoutCache, payload: layoutCacheCost)
        if !key.hasPreparedWidth || (box.maxWidth == nil && !isPreparingLayouts) {
            box.ordinaryCache = layoutCacheIdentity
        }
    }

    private func removeLayoutSlot(_ key: TextShapeKey) {
        if let box = layoutCache.removeValue(forKey: key) {
            box.ordinaryCache = nil
            layoutCacheCost -= UInt64(box.cacheCost)
            layoutLease.sync(layoutCache, payload: layoutCacheCost)
        }
    }

    private func clearLayoutSlots() {
        tabularCache.clear()
        runCellLayouts.release()
        layoutCache.removeAll(keepingCapacity: true)
        layoutCacheCost = 0
        layoutLease.sync(layoutCache, payload: 0)
        layoutCacheIdentity.clearHints()
        layoutCacheIdentity = TextLayoutCacheIdentity()
    }

    /// Drops cached layouts and typesetters while keeping rasterized glyph and icon atlases intact.
    public func clearLayoutCaches() {
        lock.lock()
        measureCache.removeAll(keepingCapacity: true)
        shapeCache.removeAll(keepingCapacity: true)
        clearElisions(keepingCapacity: true)
        typesetterCache.removeAll(keepingCapacity: true)
        preparedShapeCache.removeAll(keepingCapacity: true)
        clearLayoutSlots()
        lock.unlock()
    }

    /// Advances the layout commit generation after a committed frame (`#905`) without any
    /// still-shown keys to refresh; the same clock and budget sweep as `endCommit(activeKeys:)`.
    public func endCommit() {
        endCommit(activeKeys: [])
    }

    /// Whether an entry was last used before commit `g`.
    /// Entries a sweep stamped with the commit just begun (`used > g`) count as fresh.
    private static func isStale(used: UInt64, lastCommit g: UInt64) -> Bool {
        used < g
    }

    /// Drop descriptor lookups and parsed CSS while preserving the live
    /// layouts that already reference the resolved platform fonts.
    private func resetShapingCaches() {
        featureCache.clear()
        #if canImport(CoreText) && canImport(CoreGraphics)
        lock.withLock {
            fontCache = [:]
            fontCacheLease.set(0)
        }
        #elseif canImport(CRuneDesktopText) && (os(Linux) || os(Windows) || (os(WASI) && RUNE_BROWSER_TEXT))
        DesktopFont.trimShapingDescriptors()
        #endif
    }

    /// Window at rest (`TextSystem::rest`, `#905`): evicts layout/shape/measure/elision/typesetter
    /// entries the last commit did not use, forgets their glyph runs, and drops orphan glyph
    /// cache entries.
    public func rest() { _ = restReclaimingGlyphPages() }

    internal func restReclaimingGlyphPages() -> Bool {
        resetShapingCaches()
        let reclaimed = releaseStaleLayouts(atRest: true)
        SystemFontPrewarm.trimIdle()
        SystemFontFiles.shared.trimIdle()
        return reclaimed
    }

    /// Sweep unused layouts while retaining speculative preparation and
    /// layouts that mounted nodes still own.
    public func trimUnused() { releaseStaleLayouts(atRest: false) }

    /// Reclaim stale, unmounted text immediately after closing a view.
    /// Active nodes and the last committed layouts stay ready for reuse.
    public func trimAfterViewClose() { _ = trimClosedGlyphPages() }

    internal func trimClosedGlyphPages() -> Bool {
        releaseStaleLayouts(atRest: false, coldTrim: true)
    }

    /// Worker sweeps preserve held layouts and the active fallback itself.
    internal func trimUnusedLocal() { releaseStaleLayouts(atRest: false, localMeasurer: true) }

    @discardableResult
    private func releaseStaleLayouts(atRest: Bool, localMeasurer: Bool = false, coldTrim: Bool = false) -> Bool {
        let keepWarm = !atRest && !localMeasurer && ParagraphState.keepsWarmLayouts
        if atRest { glyphEmission?.effects?.trim() }
        featureCache.dropShapeScratch()
        #if os(Windows) && canImport(CRuneDesktopText)
        defer { rune_windows_trim_text_cache(atRest ? 1 : 0) }
        #endif
        outlinePaths.trim()
        dynamicIcons.trim()
        animatedIcons.trimUnused(keepHeld: !atRest)
        colorIcons.trimUnused()
        var evictedKeys: [TextShapeKey] = []
        lock.lock()
        // Intrinsic probes are cache-owned. Give up their references before
        // testing ownership, or they look like live labels after a view closes.
        if !keepWarm || coldTrim { layoutCacheIdentity.clearHints() }
        if layoutCommitSeq > 0 {
            // `endCommit` moved the generation on after the last commit.
            let g = layoutCommitSeq &- 1
            measureCache = measureCache.filter { !Self.isStale(used: $0.value.usedGeneration, lastCommit: g) }
            shapeCache = shapeCache.filter { !Self.isStale(used: $0.value.usedGeneration, lastCommit: g) }
            typesetterCache = typesetterCache.filter { !Self.isStale(used: $0.value.lastUsedCommit, lastCommit: g) }
            if keepWarm {
                evictedKeys = ParagraphState.activeTrimKeys(in: &layoutCache, at: g,
                    budget: coldTrim ? ParagraphState.coldTrimStaleBytes : ParagraphState.staleBytes,
                    used: { $0.lastUsedCommit }, cost: { $0.cacheCost },
                    held: { $0.preparedPass != nil || !isKnownUniquelyReferenced(&$0) })
            } else {
                for key in Array(layoutCache.keys) {
                    guard let index = layoutCache.index(forKey: key),
                          Self.isStale(used: layoutCache.values[index].lastUsedCommit, lastCommit: g) else { continue }
                    if !atRest && (layoutCache.values[index].preparedPass != nil ||
                                   !isKnownUniquelyReferenced(&layoutCache.values[index])) { continue }
                    evictedKeys.append(key)
                }
            }
            for k in evictedKeys {
                removeLayoutSlot(k)
            }
        }
        if atRest { evictedKeys += evictPrepared(over: 0) }
        let orphaned = dropOrphanShapes(afterRemoving: evictedKeys)
        // Runtime marks explicit elision epochs. Standalone text clients
        // can advance only the layout commit sequence.
        let e = elisionEpoch
        let last = layoutCommitSeq > 0 ? layoutCommitSeq &- 1 : 0
        if keepWarm {
            let expired = ParagraphState.activeTrimKeys(in: &elisionCache, at: last,
                budget: coldTrim ? ParagraphState.coldTrimElisionBytes : ParagraphState.staleElisionBytes,
                used: { $0.generation }, cost: { $0.cost }, held: { !isKnownUniquelyReferenced(&$0) })
            for key in expired { elisionCache.removeValue(forKey: key) }
        } else {
            elisionCache = elisionCache.filter {
                !Self.isStale(used: $0.value.epoch, lastCommit: e) &&
                !Self.isStale(used: $0.value.generation, lastCommit: last)
            }
        }
        ParagraphState.shrink(&layoutCache, floor: 64)
        layoutLease.sync(layoutCache, payload: layoutCacheCost)
        ParagraphState.shrink(&preparedShapeCache, floor: 64)
        ParagraphState.shrink(&elisionCache, floor: 32)
        syncFilteredElisions()
        if primaryTraks.count > 64 {
            primaryTraks.removeAll(keepingCapacity: false)
        }
        if primaryAxes.count > 64 {
            primaryAxes.removeAll(keepingCapacity: false)
        }
        ParagraphState.shrink(&primaryTraks, floor: 32)
        ParagraphState.shrink(&primaryAxes, floor: 32)
        syncPrimaryFontTables()
        var cacheOnly: Set<ObjectIdentifier> = []
        if !atRest && !glyphCache.isEmpty {
            // Iterating over a copied key list avoids a second strong
            // reference to every box through a Dictionary.Values view.
            for key in Array(layoutCache.keys) {
                if let index = layoutCache.index(forKey: key),
                   isKnownUniquelyReferenced(&layoutCache.values[index]) {
                    cacheOnly.insert(ObjectIdentifier(layoutCache.values[index]))
                }
            }
        }
        lock.unlock()
        glyphCache.trim(idleRest: atRest, cacheOnly: cacheOnly)
        trakCache.rest()
        for k in orphaned {
            glyphCache.forget(shapeKey: k)
        }
        paragraphState.rest(keepHeld: !atRest, keepWarm: keepWarm, coldTrim: coldTrim)
        runCellLayouts.trim(keepHeld: !atRest, keepWarm: keepWarm, coldTrim: coldTrim)
        glyphAtlas.dropOrphans(atRest: atRest)
        let reclaimed = (atRest || coldTrim) && glyphAtlas.reclaimIdlePages()
        glyphAtlas.trimUnused()
        if atRest { glyphAtlas.restOutlines() }
        glyphAtlas.trimMasks(idle: atRest)
        if !localMeasurer { TextMeasure.rest() }
        return reclaimed
    }

    /// Resolves and caches the primary font's `trak` table for `(family, weight, italic)`,
    /// capping the cache at 256 entries (`system/fonts.rs::primary_trak`, `b765b9ad2`).
    public func primaryTrak(family: FontFamily, weight: Float, italic: Bool) -> Trak? {
        syncGlobalFamiliesIfNeeded()
        let key = PrimaryFontCacheKey(family: family, weight: weight, italic: italic)
        lock.lock()
        if let hit = primaryTraks[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        var resolved: Trak? = nil
        #if canImport(CoreText) && canImport(CoreGraphics)
        let style = TextStyle(size: 14.0, weight: weight, italic: italic, family: family)
        let ctFont = resolveCTFont(style: style, pixelScale: 1.0)
        if CTFontCopyTable(ctFont, CTFontTableTag(0x53544154), []) != nil,
           let trakData = CTFontCopyTable(ctFont, CTFontTableTag(kCTFontTableTrak), []) as Data? {
            resolved = Trak.parse(trakData, unitsPerEm: UInt16(clamping: CTFontGetUnitsPerEm(ctFont)))
        }
        #else
        let slots = families()
        let stack = family.stack(sans: slots.sans, mono: slots.mono)
        resolved = localFontSelection?.coverage(in: stack, weight: weight, italic: italic)
            .faces.first?.source?.tracking
        #endif
        lock.lock()
        if primaryTraks.count >= 256 && primaryTraks[key] == nil {
            primaryTraks.removeAll(keepingCapacity: true)
        }
        primaryTraks[key] = .some(resolved)
        syncPrimaryFontTables()
        lock.unlock()
        return resolved
    }

    /// Resolves and caches the primary font's variation axes for `(family, weight, italic)`,
    /// capping the cache at 256 entries (`system/fonts.rs::primary_axes`, `b765b9ad2`).
    public func primaryVariationAxes(family: FontFamily, weight: Float, italic: Bool) -> [(UInt32, Float)] {
        syncGlobalFamiliesIfNeeded()
        let key = PrimaryFontCacheKey(family: family, weight: weight, italic: italic)
        lock.lock()
        if let hit = primaryAxes[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let axes: [(UInt32, Float)]
        #if canImport(CoreText) && canImport(CoreGraphics)
        let style = TextStyle(size: 14, weight: weight, italic: italic, family: family)
        let font = resolveCTFont(style: style, pixelScale: 1)
        if let bytes = CTFontCopyTable(font, CTFontTableTag(0x66766172), []) as Data? {
            axes = HiddenFontAxes.read(bytes, weight: weight)
        } else { axes = [] }
        #else
        let slots = families()
        let stack = family.stack(sans: slots.sans, mono: slots.mono)
        axes = localFontSelection?.coverage(in: stack, weight: weight, italic: italic)
            .faces.first?.source?.hiddenAxes(weight: weight) ?? []
        #endif
        lock.lock()
        if primaryAxes.count >= 256 && primaryAxes[key] == nil {
            primaryAxes.removeAll(keepingCapacity: true)
        }
        primaryAxes[key] = axes
        syncPrimaryFontTables()
        lock.unlock()
        return axes
    }

    internal var cachedPrimaryTrakCount: Int {
        lock.withLock { primaryTraks.count }
    }

    internal var cachedPrimaryAxesCount: Int {
        lock.withLock { primaryAxes.count }
    }

    internal var cachedPrimaryTrakCapacity: Int {
        lock.withLock { primaryTraks.capacity }
    }

    internal var cachedPrimaryAxesCapacity: Int {
        lock.withLock { primaryAxes.capacity }
    }

    internal var cachedAsciiLineCount: Int {
        paragraphState.lock.withLock { paragraphState.ascii.count }
    }

    internal var cachedAsciiLineCapacity: Int {
        paragraphState.lock.withLock { paragraphState.ascii.capacity }
    }

    /// Registers a loaded system CJK font's coverage so CJK glyphs it covers skip redundant
    /// platform fallback lookups (`60ee12143`).
    public func registerLoadedSystemCJK(familyID: UInt64, coveredScalars: Set<Unicode.Scalar>) {
        lock.withLock {
            cjkFallbackState.registerLoadedSystemCJK(familyID: familyID, coveredScalars: coveredScalars)
        }
    }

    /// Marks `locale` as having had its system CJK fonts loaded (`60ee12143`).
    public func markCJKLocaleLoaded(_ locale: String?) {
        lock.withLock {
            cjkFallbackState.markLocaleLoaded(locale)
        }
    }

    /// Returns scalars for which a CJK platform fallback lookup has been requested (`fallbacks.asked`).
    public var cjkFallbackAsked: Set<Unicode.Scalar> {
        lock.withLock { cjkFallbackState.asked }
    }

    internal var cachedMeasureCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return measureCache.count
    }

    /// Entries in the `shape(...)`/`measure(...)` `ShapedText` cache (`shapeCache`); distinct from
    /// `cachedShapeCount`, which counts `layoutKeyed` prepared shapes (`cached_shape_count`).
    internal var cachedShapedTextCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return shapeCache.count
    }

    internal var cachedTypesetterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return typesetterCache.count
    }

    /// Advances icon caches across a frame boundary (evicting unused colour/animated icon buffers over budget).
    public func beginIconFrame() {
        colorIcons.beginFrame()
        animatedIcons.beginFrame()
    }

    /// Classifies `icon` (after applying any active icon swap) in a single cached lookup (`color.rs` `icon_kind`).
    /// On first encounter of a monochrome animated icon, compiles and caches its bounded SMIL AST.
    public func iconKind(_ icon: SVGIcon) -> SVGIconKind {
        colorIcons.iconKind(icon, animated: animatedIcons)
    }

    /// Whether `icon` paints its own colours and draws as an image (`color.rs` `is_color_icon`).
    public func isColorIcon(_ icon: SVGIcon) -> Bool {
        iconKind(icon) == .color
    }

    /// Rasterizes a multi-colour icon (or its `oneColor` silhouette) via `ColorIconRasterizer`,
    /// returning `nil` for monochrome icons (both static and animated).
    public func colorIcon(
        _ icon: SVGIcon,
        pixelSize px: Int,
        currentColor: Color = .white,
        oneColor: Color? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1
    ) -> DecodedImage? {
        colorIcons.rasterize(
            icon,
            pixelSize: px,
            currentColor: currentColor,
            oneColor: oneColor,
            mirrored: mirrored,
            strokeScale: strokeScale,
            animated: animatedIcons
        )
    }

    /// Whether any monochrome animated icon has been classified in this `TextSystem` yet (`lib.rs` `has_animated_icons`).
    /// Single boolean guard keeping static-only apps free of any animated-icon check in `El.cache`.
    public var hasAnimatedIcons: Bool {
        animatedIcons.hasAny
    }

    /// Whether `icon` is a finite-duration animated icon (so callers track mount-relative time
    /// rather than sampling the global runtime clock, `lib.rs` `icon_anim_is_finite`).
    public func iconAnimIsFinite(_ icon: SVGIcon) -> Bool {
        guard iconKind(icon) == .animatedMono else { return false }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.isFinite(resolved)
    }

    /// Whether animated `icon` is still live (moving or waiting for a future segment) at runtime
    /// time `t` (with `mountTime` used for finite-duration icons, `lib.rs` `icon_anim_live`).
    public func iconAnimLive(_ icon: SVGIcon, at t: Double, mountTime mountT: Double = 0.0) -> Bool {
        guard iconKind(icon) == .animatedMono else { return false }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.isLive(resolved, at: t, mountTime: mountT)
    }

    /// Whether both double-buffered atlas tiles for animated `icon` are already resident on
    /// non-evicted pages, so a loop-only step can update it in place without allocating or
    /// evicting a glyph page (`lib.rs` `icon_anim_slots_ready`).
    public func iconAnimSlotsReady(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        scopeID: UInt64 = 0
    ) -> Bool {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.slotsReady(
            in: glyphAtlas,
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            mirrored: mirrored,
            strokeScale: strokeScale,
            scopeID: scopeID
        )
    }

    /// Evaluates monochrome animated `icon` into a double-buffered glyph-atlas tile, flipping
    /// between its two slots ONLY when quantized coverage bytes change (`lib.rs` `animated_icon_quad`).
    public func animatedIconQuad(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        origin: SIMD2<Float> = .zero,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        at t: Double,
        mountTime mountT: Double = 0.0,
        scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        guard iconKind(icon) == .animatedMono else { return nil }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.frameQuad(
            in: glyphAtlas,
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            strokeScale: strokeScale,
            at: t,
            mountTime: mountT,
            scopeID: scopeID
        )
    }

    /// Loop-step variant of `animatedIconQuad` that updates only pre-allocated slots in place via
    /// `InPlaceGlyphAtlas` and cannot allocate in or evict from the glyph atlas (`lib.rs` `animated_icon_quad_in_place`).
    public func animatedIconQuadInPlace(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float? = nil,
        origin: SIMD2<Float> = .zero,
        mirrored: Bool = false,
        strokeScale: Float = 1,
        at t: Double,
        mountTime mountT: Double = 0.0,
        scopeID: UInt64 = 0
    ) -> AnimatedIconQuad? {
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        return animatedIcons.frameQuadInPlace(
            in: glyphAtlas.inPlace(),
            icon: resolved,
            pixelSize: px,
            drawnSize: drawnSize,
            origin: origin,
            mirrored: mirrored,
            strokeScale: strokeScale,
            at: t,
            mountTime: mountT,
            scopeID: scopeID
        )
    }

    /// Rasterizes a standalone `SVGIcon` into the glyph atlas and returns a `PositionedGlyph` quad (`text/mod.rs` `icon_quad`).
    public func iconQuad(_ icon: SVGIcon, pixelSize: Float, origin: SIMD2<Float> = .zero) -> PositionedGlyph? {
        guard pixelSize.isFinite, pixelSize > 0, pixelSize <= Float(GaneshIcon.maxIconPx) else { return nil }
        let px = max(1, Int(pixelSize.rounded()))
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        guard let entry = glyphAtlas.rasterizeIconIfPlaced(resolved, pixelSize: px) else {
            return nil
        }
        return PositionedGlyph(
            rect: SIMD4<Float>(origin.x, origin.y, Float(entry.pixelSize.x), Float(entry.pixelSize.y)),
            uv: entry.uv,
            color: nil,
            colorGlyphIndex: nil,
            atlasPage: entry.page
        )
    }

    /// Rasterizes a standalone `SVGIcon` at an exact subpixel drawn size on a `px × px` canvas (`lib.rs` `icon_quad_sized`).
    public func iconQuadSized(
        _ icon: SVGIcon,
        pixelSize px: Int,
        drawnSize: Float,
        origin: SIMD2<Float> = .zero,
        mirrored: Bool = false,
        strokeScale: Float = 1
    ) -> PositionedGlyph? {
        guard px > 0, drawnSize.isFinite, drawnSize > 0 else { return nil }
        let (resolved, _) = IconSwapRegistry.resolvedIcon(for: icon)
        guard let entry = glyphAtlas.rasterizeIconIfPlaced(resolved, pixelSize: px, drawnSize: drawnSize, mirrored: mirrored, strokeScale: strokeScale) else {
            return nil
        }
        return PositionedGlyph(
            rect: SIMD4<Float>(origin.x, origin.y, Float(entry.pixelSize.x), Float(entry.pixelSize.y)),
            uv: entry.uv,
            color: nil,
            colorGlyphIndex: nil,
            atlasPage: entry.page
        )
    }

    public var shapeCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _shapeCount
    }

    internal var cachedElisionBytes: UInt64 {
        lock.withLock { elisionCost }
    }

    public var cachedElisionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return elisionCache.count
    }

    public var shapedCallCount: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return shapeCallCounter
    }

    internal func recordShapeCall() {
        lock.lock()
        shapeCallCounter &+= 1
        lock.unlock()
    }

    /// Total number of full text shaping runs (`TextSystem::shaped_count`).
    public var shapedCount: Int {
        lock.withLock { _shapedCount }
    }

    /// Total number of width re-break passes that reused cached shaping (`TextSystem::rebroken_count`).
    public var rebrokenCount: Int {
        lock.withLock { _rebrokenCount + _typesetterRebrokenCount }
    }

    /// Current number of cached laid-out boxes (`TextSystem::cached_layout_count`).
    internal var cachedLayoutCapacity: Int {
        lock.withLock { layoutCache.capacity }
    }

    public var cachedLayoutCount: Int {
        lock.withLock { layoutCache.count }
    }

    /// Current number of cached prepared shapes (`TextSystem::cached_shape_count`).
    public var cachedShapeCount: Int {
        lock.withLock { preparedShapeCache.count }
    }

    internal func cachedLayoutBox(for shapeKey: TextShapeKey) -> TextLayoutBox? {
        lock.withLock { residentLayout(for: shapeKey) }.map { presentedLayout($0, spans: shapeKey.spans) }
    }

    internal func layoutKeys() -> Set<TextShapeKey> {
        lock.withLock { Set(layoutCache.keys) }
    }

    /// A prepared advance-in-run leaf keeps its whole unwrapped layout and the native
    /// cluster advances together. Evicting that layout also releases the cell data.
    internal func preparedRunCells(_ run: TextRun, style: TextStyle, scale: Float) -> TextRunCellLayout? {
        let preparing = isPreparingLayouts
        guard preparing || lock.withLock({ preparedPass != 0 }) else { return nil }
        let key = TextShapeKey(authText: run.text, spans: nil, pills: [], style: style, pixelScale: scale,
                               fontEpoch: currentFontEpoch, languageTag: language,
                               maxWidth: nil, defaultSmoothing: smoothing)
        let cached = cachedLayoutBox(for: key, matchingWidth: nil, forMeasurement: true)
        if let cells = lock.withLock({ cached?.preparedRunCells }) { return cells }
        guard preparing else { return nil }
        let box = cached ?? layoutKeyed(retaining: nil, text: run.text, style: style, maxWidth: nil,
                                        pixelScale: scale, emitGlyphs: false, forMeasurement: true)
        let cells = TextRunCellLayout(text: run.text, textSystem: self, style: style, pixelScale: scale)
        lock.withLock { box.preparedRunCells = cells }
        return cells
    }

    internal func prepareLayouts(_ measure: () -> Void) -> Int {
        let before = layoutKeys()
        Self.$preparingSystem.withValue(self, operation: measure)
        return keepPrepared(since: before)
    }

    internal var isPreparingLayouts: Bool { Self.preparingSystem === self }

    /// Materialize only the final node width. Taffy's trial widths can read a matching
    /// break, but never retain their own overflow decisions or elision-search probes.
    internal func preparedOverflowLayout(
        _ leaf: ElResolvedText, width: Float?, scale: Float, create: Bool = false, forMeasurement: Bool = false
    ) -> TextLayoutBox? {
        guard !leaf.isSecure, leaf.advanceRun == nil, !leaf.style.usesColumns,
              leaf.truncateFade || Self.needsElision(leaf.style, maxWidth: width) else { return nil }
        // Swift permits a raw fallback alongside independently authored rich text.
        // Use the bytes the shaper draws for both the cached decision and its cut.
        let content = leaf.spans?.map(\.text).joined() ?? leaf.displayedText
        guard !content.isEmpty else { return nil }
        let layoutWidth = leaf.truncateFade ? nil : width
        var style = leaf.style
        if leaf.truncateFade {
            style.wrap = .noWrap
            style.maxLines = 0
        }
        let key = TextShapeKey(authText: content, spans: leaf.spans, pills: leaf.pills,
                               style: style, pixelScale: max(scale, 1), fontEpoch: currentFontEpoch,
                               languageTag: language, maxWidth: layoutWidth, pretty: false,
                               defaultSmoothing: smoothing)
        if let hit = cachedLayoutBox(for: key, matchingWidth: layoutWidth, forMeasurement: forMeasurement) { return hit }
        guard create else { return nil }
        if leaf.truncateFade {
            return overflowContent(leaf, content: content, cut: nil, width: nil, scale: scale, glyphs: false)
        }
        let geometryKey = key.layoutOnly
        let decision = shapeImpl(text: content, spans: geometryKey.spans, pills: leaf.pills,
                                 style: leaf.style, maxWidth: width, pixelScale: scale,
                                 emitGlyphs: false, bypassCache: true)
        // The cut is selected without retaining trial strings. Cache the typeset content
        // of this exact cut for the first glyph-producing pass.
        _ = overflowContent(leaf, content: content, cut: decision.elided, width: width, scale: scale, glyphs: false)
        let box = TextLayoutBox(shapeKey: geometryKey, authText: content, spans: geometryKey.spans,
                                pills: leaf.pills, style: leaf.style, pixelScale: scale,
                                maxWidth: width, shaped: decision, hasGlyphs: false, prepared: nil)
        lock.withLock {
            let storage = layoutStorageKey(for: geometryKey, width: width)
            box.lastUsedCommit = layoutCommitSeq
            storeLayout(box, for: storage)
        }
        return presentedLayout(box, spans: leaf.spans, forMeasurement: forMeasurement)
    }

    private func overflowContent(
        _ leaf: ElResolvedText, content: String, cut: TextElision?, width: Float?, scale: Float,
        glyphs: Bool, glide: Vec2 = .zero
    ) -> TextLayoutBox {
        var style = leaf.style
        let clamps = style.maxLines > 0 && !leaf.truncateFade
        style.maxLines = 0
        if !clamps { style.wrap = .noWrap }
        else if style.wrap == .noWrap || style.wrap == .ellipsis { style.wrap = .wrap }
        let drawn = cut?.drawnString(from: content) ?? content
        let spans = leaf.spans.map { cut?.mapSpans($0, originalLength: content.utf8.count, drawn: drawn) ?? $0 }
        let mappedPills = cut?.pills(leaf.pills) ?? leaf.pills
        if let cut {
            style.noWrapRanges = cut.noWrapRanges(style.noWrapRanges)
            style.spanStyles = cut.spanStyles(style.spanStyles)
            style.spanBoxSpacers = cut.spanBoxes(style.spanBoxSpacers)
            style.inlineBoxSpacers = cut.inlineBoxes(style.inlineBoxSpacers, contentLength: content.utf8.count)
        }
        return layoutKeyed(retaining: nil, text: drawn, spans: spans, pills: mappedPills,
                           style: style, maxWidth: clamps ? width : nil, pixelScale: scale,
                           emitGlyphs: glyphs, glidePx: glide, forMeasurement: !glyphs)
    }

    internal func drawPreparedOverflow(_ leaf: ElResolvedText, box: TextLayoutBox, glide: Vec2) -> ShapedText {
        let content = box.authText
        let cut = box.shaped.elided
        var drawn = overflowContent(leaf, content: content, cut: cut, width: box.maxWidth, scale: box.pixelScale,
                                    glyphs: true, glide: glide).shaped
        if let cut {
            drawn.elided = cut
            drawn.wasTruncated = true
            drawn.drawnText = cut.drawnString(from: content)
            // Preparation skips speculative elision caches. Promote just the
            // final painted cut, including a cut prepared during an idle pass,
            // so later ordinary measurements can reuse it across commits.
            if let width = box.maxWidth, width.isFinite, !isPreparingLayouts {
                let geometry = box.cachedGeometry
                let shapeKey = geometry.shapeKey
                var style = shapeKey.style
                if style.fontSmoothing == .systemDefault { style.fontSmoothing = smoothing }
                let key = ElisionKey(text: shapeKey.utf8Source, spans: shapeKey.layoutSpans,
                    style: style.byteOrderNormalized, maxWidthBits: width.bitPattern,
                    scale100: shapeKey.scale100, pillsHash: Self.hashPills(shapeKey.pills),
                    fontEpoch: shapeKey.fontEpoch, langEpoch: TextLanguageRegistry.currentEpoch())
                cacheElision(key, cut: cut, measured: geometry.shaped)
            }
        }
        return drawn
    }

    internal func cachedLayoutBox(
        for key: TextShapeKey, matchingWidth width: Float?, forMeasurement: Bool = false
    ) -> TextLayoutBox? {
        lock.withLock { () -> TextLayoutBox? in
            if let box = layoutCache[key], box.matchesDisplayWidth(width) { return box }
            return layoutCache[key.prepared(at: width)]
        }.map { presentedLayout($0, spans: key.spans, forMeasurement: forMeasurement) }
    }

    /// Called under the cache lock. Keep an unconstrained repeat probe beside
    /// a definite line break. An initial unconstrained probe may still become
    /// the first definite layout. Idle preparation can retain any extra width.
    private func layoutStorageKey(for key: TextShapeKey, width: Float?) -> TextShapeKey {
        let preparing = isPreparingLayouts
        guard width == nil || preparing || preparedPass != 0 || layoutCacheIdentity.hasAlternateWidths else { return key }
        let ordinary = layoutCache[key]
        if let ordinary, ordinary.matchesDisplayWidth(width) { return key }
        let alternate = key.prepared(at: width)
        if preparing && ordinary != nil {
            hasPreparedWidthSlots = true
            return alternate
        }
        if width == nil && ordinary != nil { return alternate }
        return layoutCache[alternate] != nil ? alternate : key
    }

    internal func intrinsicWidths(for key: TextShapeKey) -> (min: Float, max: Float)? {
        lock.withLock { layoutCacheIdentity.widths(for: key) }
    }

    internal func rememberIntrinsicWidths(
        _ widths: (min: Float, max: Float), for key: TextShapeKey, probe: TextLayoutBox
    ) {
        lock.withLock {
            #if !(canImport(CoreText) && canImport(CoreGraphics))
            // Portable layout counts shared display shapes at insertion. The
            // min/max probe is owned, so it never reaches that insertion.
            _shapedCount += 1
            #endif
            layoutCacheIdentity.remember(widths, for: key, probe: probe)
        }
    }

    /// Called with the cache lock. Move only an exclusive, released break.
    /// The previous visible width stays cached while a view or a reader still
    /// holds it. On the following resize the other buffer is usually free.
    private func takeBreakBuffer(_ key: TextShapeKey, width: Float?) -> TextLayoutBox? {
        guard width != nil, !key.hasPreparedWidth, !isPreparingLayouts,
              let index = layoutCache.index(forKey: key),
              !layoutCache.values[index].matchesDisplayWidth(width) else { return nil }
        let old = layoutCache.values[index].maxWidth
        let minProbe = old == 0 && !key.style.hasBlockInsets && key.style.hangingIndent.isNone
            && !key.pretty && !TotalFit.eligible(key.authText, style: key.style)
        if (old == nil || minProbe || layoutCache.values[index].lastUsedCommit != layoutCommitSeq),
           isKnownUniquelyReferenced(&layoutCache.values[index]) {
            let result = layoutCache.values[index]
            removeLayoutSlot(key)
            return result
        }

        var spare: TextLayoutBox?
        if let previous = layoutCacheIdentity.alternate(for: key) {
            let slot = key.prepared(at: previous)
            if let i = layoutCache.index(forKey: slot),
               layoutCache.values[i].lastUsedCommit != layoutCommitSeq,
               layoutCache.values[i].preparedPass == nil,
               isKnownUniquelyReferenced(&layoutCache.values[i]) {
                spare = layoutCache.values[i]
                removeLayoutSlot(slot)
            }
        }
        if let held = layoutCache[key] {
            removeLayoutSlot(key)
            storeLayout(held, for: key.prepared(at: old))
            held.ordinaryCache = layoutCacheIdentity
            if let old {
                layoutCacheIdentity.rememberAlternate(old, for: key)
            }
        }
        return spare
    }

    /// A plain, leading single line measured at max-content already owns the
    /// geometry for a larger width. Keep width metadata on the Swift box and
    /// leave any view holding the earlier measurement untouched.
    private func reuseMeasuredLine(_ key: TextShapeKey, width: Float?) -> TextLayoutBox? {
        guard let width, width.isFinite, !key.hasPreparedWidth, !isPreparingLayouts,
              let index = layoutCache.index(forKey: key), layoutCache.values[index].maxWidth == nil,
              layoutCache.values[index].fitsOnOneLine(width) else { return nil }
        let exclusive = isKnownUniquelyReferenced(&layoutCache.values[index])
        let result = exclusive ? layoutCache.values[index] : layoutCache.values[index].clone()
        result.maxWidth = width
        result.lastUsedCommit = layoutCommitSeq
        if !exclusive {
            _ = takeBreakBuffer(key, width: width)
            storeLayout(result, for: key)
        }
        return result
    }

    /// Repeat probes can survive the ordinary slot while sharing its native
    /// shaped runs. Prefer a definite break when both are available.
    /// The commit retained possible exit animations before the scene could
    /// report which ones finished immediately. Let the pending cold trim
    /// count settled labels against the stale budget again. This leaves
    /// the commit clock and any independently retained layouts intact.
    internal func retireClosedLayouts(_ keys: Set<TextShapeKey>) {
        guard !keys.isEmpty else { return }
        lock.withLock {
            guard layoutCommitSeq > 1 else { return }
            let latest = layoutCommitSeq - 1
            for key in keys {
                guard let box = residentLayout(for: key), box.lastUsedCommit == latest else { continue }
                box.lastUsedCommit = latest - 1
            }
        }
    }

    private func residentLayout(for key: TextShapeKey) -> TextLayoutBox? {
        layoutCache[key] ?? layoutCache[key.prepared(at: nil)]
    }

    /// Marks layouts first shaped by an idle pass and limits the bytes it leaves unmounted.
    @discardableResult
    internal func keepPrepared(since before: Set<TextShapeKey>, budget: Int = 1 << 20) -> Int {
        lock.lock()
        preparedPass = max(1, preparedPass &+ 1)
        let added = Set(layoutCache.keys).subtracting(before)
        for key in added {
            layoutCache[key]?.preparedPass = preparedPass
        }
        let evicted = dropOrphanShapes(afterRemoving: evictPrepared(over: budget))
        lock.unlock()
        for key in evicted { glyphCache.forget(shapeKey: key) }
        return added.count
    }

    /// Called under the text lock. A separate key array allows ARC to test the cache's
    /// reference directly without retaining the boxes while scanning them.
    private func evictPrepared(over budget: Int) -> [TextShapeKey] {
        guard preparedPass != 0 else { return [] }
        var loose: [(key: TextShapeKey, age: UInt64, cost: Int)] = []
        var total: UInt64 = 0
        for key in Array(layoutCache.keys) {
            guard let pass = layoutCache[key]?.preparedPass,
                  isKnownUniquelyReferenced(&layoutCache[key]) else { continue }
            let cost = layoutCache[key]!.cacheCost
            loose.append((key, preparedPass &- pass, cost))
            total += UInt64(cost)
        }
        let limit = UInt64(max(0, budget))
        guard total > limit else { return [] }
        loose.sort { $0.age == $1.age ? $0.cost > $1.cost : $0.age > $1.age }
        var evicted: [TextShapeKey] = []
        for entry in loose {
            if total <= limit { break }
            removeLayoutSlot(entry.key)
            evicted.append(entry.key)
            total -= UInt64(entry.cost)
        }
        return evicted
    }

    /// Breaks of the same shape share the native prepared shape and glyph cache.
    private func dropOrphanShapes(afterRemoving keys: [TextShapeKey]) -> Set<TextShapeKey> {
        guard !keys.isEmpty else { return [] }
        var orphaned = Set(keys.map(\.unpreparedKey))
        if hasPreparedWidthSlots || layoutCacheIdentity.hasAlternateWidths {
            for key in layoutCache.keys { orphaned.remove(key.unpreparedKey) }
        } else {
            for key in orphaned where residentLayout(for: key) != nil {
                orphaned.remove(key)
            }
        }
        for key in orphaned { preparedShapeCache.removeValue(forKey: key.preparationKey) }
        return orphaned
    }

    /// A field that became secure must leave no old plaintext keys in the
    /// measurement, layout, glyph, or per-field paragraph caches. Styles, scales
    /// and widths can differ across probes, so match the original UTF-8 bytes.
    internal func redactPreviousLayout(_ key: TextShapeKey, field: UInt64) {
        var sources: Set<TextUTF8Key> = [key.utf8Source]
        paragraphState.redact(field: field, sources: &sources)
        if let spans = key.spans {
            for span in spans where !span.text.isEmpty { sources.insert(TextUTF8Key(span.text)) }
        }
        runCellLayouts.redact(sources)
        lock.lock()
        layoutCacheIdentity.clearHints()
        for candidate in layoutCache.keys.filter({ sources.contains($0.utf8Source) }) {
            removeLayoutSlot(candidate)
        }
        for candidate in preparedShapeCache.keys.filter({ sources.contains($0.utf8Source) }) {
            preparedShapeCache.removeValue(forKey: candidate)
        }
        for candidate in measureCache.keys.filter({ sources.contains($0.text) }) {
            measureCache.removeValue(forKey: candidate)
        }
        for candidate in shapeCache.keys.filter({ sources.contains($0.text) }) {
            shapeCache.removeValue(forKey: candidate)
        }
        for candidate in typesetterCache.keys.filter({ sources.contains($0.text) }) {
            typesetterCache.removeValue(forKey: candidate)
        }
        for candidate in elisionCache.keys.filter({ sources.contains($0.text) }) {
            removeElision(candidate)
        }
        lock.unlock()
        glyphCache.forgetMatching { sources.contains($0.utf8Source) }
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        glyphAtlas.forgetDesktopSources(sources)
        #endif
    }

    /// Evicts a superseded layout/shape/glyph entry immediately (`text_layout::supersede`).
    public func supersede(_ key: TextShapeKey) {
        lock.lock()
        removeLayoutSlot(key)
        removeLayoutSlot(key.prepared(at: nil))
        if hasPreparedWidthSlots || layoutCacheIdentity.hasAlternateWidths {
            for alternate in layoutCache.keys.filter({ $0.hasPreparedWidth && $0.unpreparedKey == key }) {
                removeLayoutSlot(alternate)
            }
        }
        preparedShapeCache.removeValue(forKey: key.preparationKey)
        lock.unlock()
        glyphCache.forget(shapeKey: key)
    }

    // Fresh and mounted layouts may exceed the stale budget. Include map
    // capacity so a departing tab is budgeted as soon as it leaves the view.
    private func sweepLayoutCache(at generation: UInt64) -> [TextShapeKey] {
        let budget = ParagraphState.staleBytes
        guard layoutLease.bytes > budget else { return [] }
        let evicted = ParagraphState.staleKeys(in: &layoutCache, at: generation, budget: budget,
            used: { $0.lastUsedCommit }, cost: { $0.cacheCost },
            held: { $0.preparedPass != nil || !isKnownUniquelyReferenced(&$0) })
        for key in evicted { removeLayoutSlot(key) }
        ParagraphState.shrinkOversized(&layoutCache, budget: budget)
        layoutLease.sync(layoutCache, payload: layoutCacheCost)
        return evicted
    }

    /// Completes the current commit, retaining its active layouts and budgeting older entries.
    public func endCommit(activeKeys: Set<TextShapeKey>) {
        endCommit { now in
            for key in activeKeys { residentLayout(for: key)?.lastUsedCommit = now }
            if hasPreparedWidthSlots { refreshPreparedWidths(activeKeys, at: now) }
        }
    }

    /// A normal remount can stamp its live layouts directly. A key set is needed only
    /// to retain prepared alternate widths that share a live label's unprepared key.
    internal func endCommit(
        mounted: Dictionary<NodeId, RetainedLayoutCoordinator.TextLayoutRecord>.Values,
        exiting: Dictionary<NodeId, RetainedLayoutCoordinator.TextLayoutRecord>.Values
    ) {
        endCommit { now in
            var active = Set<TextShapeKey>()
            func refresh(_ records: Dictionary<NodeId, RetainedLayoutCoordinator.TextLayoutRecord>.Values) {
                for record in records {
                    let box = record.box.cachedGeometry
                    if box.ordinaryCache === layoutCacheIdentity {
                        box.lastUsedCommit = now
                    } else {
                        residentLayout(for: box.shapeKey)?.lastUsedCommit = now
                    }
                    if hasPreparedWidthSlots { active.insert(box.shapeKey) }
                }
            }
            refresh(mounted)
            refresh(exiting)
            if hasPreparedWidthSlots { refreshPreparedWidths(active, at: now) }
        }
    }

    private func refreshPreparedWidths(_ active: Set<TextShapeKey>, at now: UInt64) {
        for (key, box) in layoutCache where key.hasPreparedWidth && box.preparedPass != nil && active.contains(key.unpreparedKey) {
            box.lastUsedCommit = now
        }
    }

    private func endCommit(refresh: (UInt64) -> Void) {
        lock.lock()
        refresh(layoutCommitSeq)
        let evictedKeys = sweepLayoutCache(at: layoutCommitSeq)
        if elisionLease.bytes > ParagraphState.staleElisionBytes {
            let budget = ParagraphState.staleElisionBytes
            let expired = ParagraphState.staleKeys(in: &elisionCache, at: layoutCommitSeq,
                budget: budget, used: { $0.generation }, cost: { $0.cost },
                held: { !isKnownUniquelyReferenced(&$0) })
            for key in expired { removeElision(key) }
            ParagraphState.shrinkOversized(&elisionCache, budget: budget)
            elisionLease.sync(elisionCache, payload: elisionCost)
        }
        let orphaned = dropOrphanShapes(afterRemoving: evictedKeys)
        layoutCommitSeq &+= 1
        lock.unlock()
        paragraphState.endCommit()
        runCellLayouts.endCommit()

        for k in orphaned {
            glyphCache.forget(shapeKey: k)
        }
    }

    private func syncFilteredElisions() {
        elisionCost = elisionCache.values.reduce(0) { $0 + UInt64($1.cost) }
        elisionLease.sync(elisionCache, payload: elisionCost)
    }

    private func clearElisions(keepingCapacity: Bool) {
        elisionCache.removeAll(keepingCapacity: keepingCapacity)
        elisionCost = 0
        elisionLease.sync(elisionCache, payload: 0)
    }

    private func removeElision(_ key: ElisionKey) {
        guard let old = elisionCache.removeValue(forKey: key) else { return }
        elisionCost -= UInt64(old.cost)
        elisionLease.sync(elisionCache, payload: elisionCost)
    }

    public func beginElisionCommit() {
        lock.lock()
        elisionEpoch &+= 1
        lock.unlock()
    }

    public func pruneUnusedElisions() {
        lock.lock()
        let cur = elisionEpoch
        if !elisionCache.isEmpty && elisionCache.values.contains(where: { $0.epoch != cur }) {
            elisionCache = elisionCache.filter { $0.value.epoch == cur }
            syncFilteredElisions()
        }
        lock.unlock()
    }

    /// Give an isolated paint walk its own glyph, raster and elision caches,
    /// while preserving this window's family choices and private faces.
    internal func isolatedPaintSystem(grayscale: Bool) -> TextSystem {
        let families = activeFamilies()
        let copy = TextSystem(glyphAtlas: GlyphAtlas(), initialFamilies: families)
        copy.usesScopedFamilies = false
        copy.isIsolated = isIsolated
        if isIsolated { copy.asyncSystemFonts.isolateCollection() }
        lock.withLock {
            copy.systemFontsOverride = systemFontsOverride
            copy.measurementProvider = measurementProvider
            copy.languageTagOverride = languageTagOverride
            copy.privateSelection = privateSelection
            copy.privatePUA = privatePUA
            copy.onDemandFonts = onDemandFonts
            copy.demandFallbacks = demandFallbacks
            copy.demandEpoch = demandEpoch
            copy.subpixelState = subpixelState
        }
        copy.scriptFallbacks.useMeasurementMap(scriptFallbacks.snapshot)
        if !copy.isIsolated {
            _ = copy.followFullFaces()
            copy.ownFamilies = families
        }
        copy.setRespectUserFontSmoothing(respectUserFontSmoothing)
        copy.setDisplayContext(displayContext)
        copy.setFontSmoothing(grayscale ? smoothing.drawn(lcdOK: false) : requestedSmoothing)
        copy.outlineRendererSupport = outlineRendererSupport
        return copy
    }

    /// Standalone runtimes and headless captures ignore host display preferences.
    /// A caller-supplied TextSystem retains its own selection.
    @usableFromInline
    internal static func standalone() -> TextSystem {
        let text = TextSystem()
        text.setRespectUserFontSmoothing(false)
        return text
    }

    public convenience init(glyphAtlas: GlyphAtlas = GlyphAtlas()) {
        // The Swift default constructor honors an enclosing font guard.
        let families = FontFamiliesRegistry.threadOverride
            ?? FontFamiliesRegistry.noteFonts(nil, sans: "", mono: "")
        self.init(glyphAtlas: glyphAtlas, initialFamilies: families)
    }

    private init(glyphAtlas: GlyphAtlas, initialFamilies: FontFamiliesRegistry.State) {
        let stage = FrameStageEmitter.enter(.textWarm)
        defer { stage.end() }
        self.glyphAtlas = glyphAtlas
        self.glyphCache = GlyphReplayCache(atlas: glyphAtlas)
        let colors = colorIcons
        let animations = animatedIcons
        self.dynamicIcons = DynamicIconCache(limits: .default) { [weak glyphAtlas, weak colors, weak animations] id in
            glyphAtlas?.removeDynamicIcon(id)
            colors?.evictDynamic(id)
            animations?.evictDynamic(id)
        }
        self.ownFamilies = initialFamilies
        self.lastObservedFontEpoch = ownFamilies.epoch
        self.languageTagOverride = TextLanguageRegistry.currentLanguageTag()
    }

    /// Construct a window text system with a shared custom set and private
    /// family slots. Runtime arrivals are applied independently per window.
    public convenience init(fonts: [Data], families: (sans: String, mono: String),
                            glyphAtlas: GlyphAtlas = GlyphAtlas()) {
        let set = fonts.isEmpty ? nil : CustomFontCache.shared.load(fonts)
        let selected = FontFamiliesRegistry.noteFonts(set, sans: families.sans, mono: families.mono)
        self.init(glyphAtlas: glyphAtlas, initialFamilies: selected)
        _ = followFullFaces()
    }

    /// Build a private collection whose family choices, on-demand faces,
    /// language, script fallbacks and measurement epochs stay in this instance.
    public convenience init(config: FontConfig, glyphAtlas: GlyphAtlas = GlyphAtlas()) {
        self.init(glyphAtlas: glyphAtlas, initialFamilies: .init(sans: "", mono: "", epoch: 1))
        usesScopedFamilies = false
        isIsolated = true
        onDemandFonts = OnDemandFontRegistry()
        asyncSystemFonts.isolateCollection()
        systemFontsOverride = config.systemFontsOverride
        measurementProvider = config.provider
        languageTagOverride = config.languageTag
        _ = scriptFallbacks.mutate { $0 = config.scripts; return true }
        let own = config.data.isEmpty ? nil : CustomFontCache.shared.load(config.data)
        var selection = own?.selection ?? LocalFontSelection()
        var fonts = own?.bytes ?? []
        if config.includeBundled ?? config.data.isEmpty {
            let bundled = SharedFontSet.bundled
            selection.merge(bundled.selection)
            fonts.append(contentsOf: bundled.bytes)
        }
        privateSelection = selection
        if !config.lazyData.isEmpty {
            let lazy = LazyPUAFonts()
            lazy.register(config.lazyData)
            privatePUA = lazy
        }
        ownFamilies = FontFamiliesRegistry.makeState(
            sans: config.sans, mono: config.mono, emojiFamily: config.emoji,
            fonts: fonts, aliases: selection.aliases
        )
        ownFamilies.familyFeatures = config.familyFeatureDefaults
        ownFamilies.familyFeatureStamp = familyFeaturesMapHash(config.familyFeatureDefaults)
        lastObservedFontEpoch = ownFamilies.epoch
    }

    /// Add a face to this collection without publishing its name or epoch
    /// to sibling windows. Invalid fonts leave all caches untouched.
    @discardableResult
    public func addFontBytes(_ bytes: Data) -> [String] {
        guard let data = decodeIfWOFF2(bytes) else { return [] }
        var selection = LocalFontSelection()
        let names = selection.add(data)
        guard !names.isEmpty else { return [] }
        lock.lock()
        if var existing = privateSelection {
            existing.merge(selection)
            selection = existing
        }
        privateSelection = selection
        var previous = ownFamilies
        if !previous.fonts.contains(data) { previous.fonts.append(data) }
        previous.aliases.merge(selection.aliases)
        FontFamiliesRegistry.advance(&previous)
        ownFamilies = previous
        lock.unlock()
        syncGlobalFamiliesIfNeeded()
        return names
    }

    func ensureLazyPUAFonts(_ text: String) {
        guard let lazy = isIsolated ? privatePUA : LazyPUAFonts.shared,
              lazy.hasPending, containsPUA(text) else { return }
        lazy.materialize { bytes in
            if isIsolated { return addStaticFontBytes(bytes) }
            return commitFont(bytes, additive: true, privateUse: true).families
        }
        if !isIsolated { _ = followFullFaces() }
        let added = lazy.materializedFamilies
        guard !added.isEmpty else { return }
        lock.withLock {
            if privateSelection == nil { privateSelection = LocalFontSelection() }
            privateSelection?.pua = added
        }
    }

    func lazyPUAFamilies(for text: String) -> (ranges: [Range<Int>], names: [String]) {
        guard let lazy = isIsolated ? privatePUA : LazyPUAFonts.shared else { return ([], []) }
        let names = lazy.materializedFamilies
        guard !names.isEmpty else { return ([], []) }
        let ranges = puaRanges(text)
        return (ranges, ranges.isEmpty ? [] : names)
    }

    internal convenience init(measuring families: FontFamiliesRegistry.State) {
        self.init(glyphAtlas: GlyphAtlas(), initialFamilies: families)
        usesScopedFamilies = false
        scriptFallbacks.useMeasurementMap(families.scripts)
        _ = followFullFaces()
        ownFamilies = families
    }

    /// Advance family and script choices without reloading the same faces.
    /// The bytes, aliases and epoch come from a single locked snapshot.
    internal func followMeasurementFontFamilies(_ families: FontFamiliesRegistry.State) -> Bool {
        guard !isIsolated else { return false }
        let current = lock.withLock { ownFamilies }
        guard (current.fontSet != nil && current.fontSet === families.fontSet)
                || current.fonts == families.fonts else { return false }
        scriptFallbacks.useMeasurementMap(families.scripts)
        _ = followFullFaces()
        lock.withLock { ownFamilies = families }
        return true
    }

    /// Window text retains its own slots while painting. Sibling windows on the same thread
    /// take up a new choice when they start their next frame (`text/families.rs`).
    internal func initializeWindowFontFamilies() {
        lock.lock()
        usesScopedFamilies = false
        lock.unlock()
        _ = followWindowFontFamilies()
    }

    /// A document loaded new faces for its current family slots.
    internal func invalidateWindowFontFaces() {
        lock.lock()
        #if os(Windows) || os(Linux) || (os(WASI) && RUNE_BROWSER_TEXT)
        desktopFaceBoxes = nil
        #endif
        FontFamiliesRegistry.advance(&ownFamilies)
        lock.unlock()
        syncGlobalFamiliesIfNeeded()
    }

    internal func chooseWindowFontFamilies(sans: String, mono: String) -> Bool {
        FontFamiliesRegistry.chooseWindowFamilies(sans: sans, mono: mono)
        return followWindowFontFamilies()
    }

    internal func chooseWindowEmojiFamily(_ family: String?) -> Bool {
        FontFamiliesRegistry.chooseWindowEmojiFamily(family)
        return followWindowFontFamilies()
    }

    internal var windowFontFamiliesBehind: Bool {
        guard !isIsolated else { return false }
        if fullFacesBehind || scriptFontsBehind || onDemandBehind || familyFeaturesBehind { return true }
        let choice = FontFamiliesRegistry.windowChoice
        let language = TextLanguageRegistry.currentEpoch()
        let settings = FontFamiliesRegistry.settingsEpoch
        return lock.withLock {
            lastObservedLanguageEpoch != language || lastFontSettingsEpoch != settings
                || (choice != nil && followedWindowEpoch != choice?.epoch)
        }
    }

    @discardableResult
    public func followChosen() -> Bool {
        guard !isIsolated else { return false }
        let fonts = followWindowFontFamilies()
        let scripts = followScriptFonts()
        let previous = lock.withLock { languageShapedEpoch }
        syncGlobalFamiliesIfNeeded()
        return fonts || scripts || previous != lock.withLock { languageShapedEpoch }
    }

    internal func followWindowFontFamilies() -> Bool {
        guard !isIsolated else { return false }
        let defaultsChanged = followFamilyFeatures()
        let rulesChanged = followOnDemand()
        let facesChanged = followFullFaces() || rulesChanged || defaultsChanged
        guard let choice = FontFamiliesRegistry.windowChoice else { return facesChanged }
        lock.lock()
        guard followedWindowEpoch != choice.epoch else {
            lock.unlock()
            return facesChanged
        }
        followedWindowEpoch = choice.epoch
        lock.unlock()
        let famChanged = setFamilies(sans: choice.sans, mono: choice.mono)
        let emojiChanged = setEmojiFamily(choice.emojiFamily)
        return famChanged || emojiChanged || facesChanged
    }

    public var familyFeaturesMap: FamilyFeatureMap { activeFamilies().familyFeatures }
    var familyFeaturesHash: UInt64 { activeFamilies().familyFeatureStamp }

    var familyFeaturesBehind: Bool {
        guard !isIsolated else { return false }
        let chosen = FamilyFeaturesRegistry.chosen.epoch
        return lock.withLock { followedFamilyFeaturesEpoch != chosen }
    }

    @discardableResult
    func followFamilyFeatures() -> Bool {
        guard !isIsolated else { return false }
        let chosen = FamilyFeaturesRegistry.chosen
        let needsUpdate = lock.withLock {
            guard followedFamilyFeaturesEpoch != chosen.epoch else { return false }
            followedFamilyFeaturesEpoch = chosen.epoch
            return true
        }
        return needsUpdate && replaceFamilyFeatures(chosen.map, publish: false)
    }

    @discardableResult
    func replaceFamilyFeatures(_ map: FamilyFeatureMap, publish: Bool) -> Bool {
        let changed = lock.withLock {
            guard ownFamilies.familyFeatures != map else { return false }
            ownFamilies.familyFeatures = map
            ownFamilies.familyFeatureStamp = familyFeaturesMapHash(map)
            FontFamiliesRegistry.advance(&ownFamilies)
            return true
        }
        guard changed else { return false }
        if publish && !isIsolated { FontFamiliesRegistry.noteFamilyFeatures(map) }
        dropShapedLayouts()
        return true
    }

    private func activeFamilies() -> FontFamiliesRegistry.State {
        if isIsolated { return lock.withLock { ownFamilies } }
        let settings = FontFamiliesRegistry.settingsEpoch
        lock.lock()
        if lastFontSettingsEpoch != settings {
            FontFamiliesRegistry.advance(&ownFamilies)
            lastFontSettingsEpoch = settings
        }
        let own = ownFamilies
        let scoped = usesScopedFamilies
        lock.unlock()
        if scoped && fullFacesBehind { _ = followFullFaces() }
        return scoped ? (FontFamiliesRegistry.threadOverride ?? own) : own
    }

    /// Preferred BCP-47 language tag used for CJK fallback and `kCTLanguageAttributeName` (`TextSystem::language`).
    public var language: String? {
        syncGlobalFamiliesIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        return languageTagOverride
    }

    /// Shapes in `tag` from now on, dropping cached measurements. Returns `false` when already shaping in that language (`TextSystem::set_language`).
    @discardableResult
    public func setLanguage(_ tag: String?) -> Bool {
        let normalized: String?
        if let tag {
            guard let parsed = TextLanguageRegistry.normalizeTag(tag) else {
                return false
            }
            normalized = parsed
        } else {
            normalized = nil
        }
        lock.lock()
        if languageTagOverride == normalized {
            lock.unlock()
            return false
        }
        languageTagOverride = normalized
        languageShapedEpoch &+= 1
        measureCache.removeAll(keepingCapacity: true)
        shapeCache.removeAll(keepingCapacity: true)
        clearElisions(keepingCapacity: true)
        typesetterCache.removeAll(keepingCapacity: true)
        preparedShapeCache.removeAll(keepingCapacity: true)
        clearLayoutSlots()
        lock.unlock()
        glyphCache.clear()
        return true
    }

    /// Drops shaped and measured layouts (`TextSystem::drop_shaped`), e.g. when script fallbacks change.
    internal func dropShapedLayouts() {
        lock.lock()
        languageShapedEpoch &+= 1
        measureCache.removeAll(keepingCapacity: true)
        shapeCache.removeAll(keepingCapacity: true)
        clearElisions(keepingCapacity: true)
        typesetterCache.removeAll(keepingCapacity: true)
        preparedShapeCache.removeAll(keepingCapacity: true)
        clearLayoutSlots()
        lock.unlock()
        // asciiLine takes the paragraph lock before shaping. Invalidate in
        // the same order, after dropping the text lock.
        paragraphState.lock.withLock { paragraphState.ascii.removeAll(keepingCapacity: true) }
        glyphCache.clear()
    }

    /// Cache epoch for the active family slots, including a thread-scoped measurement override.
    public var currentFontEpoch: UInt64 { activeFamilies().epoch }

    /// Covers script maps, language and other local cache drops outside the family epoch.
    private var languageShapedEpoch: UInt64 = 0
    internal let tabularCache = TabularCache()
    internal let featureCache = TextFeatureCache()
    internal let layoutLease = TextLayoutLease()
    internal let elisionLease = TextLayoutLease()
    private var elisionCost: UInt64 = 0
    private let selectionLease = TextMemory.fonts.track(0)
    private let primaryLease = TextMemory.fonts.track(0)

    /// This window's contribution. A shared set, system registration table
    /// or installed-family catalog holds its own lease for all its readers.
    internal var fontsGaugeBytes: Int {
        var bytes = Int(selectionLease.bytes + primaryLease.bytes) + trakCache.heapBytes
        bytes += privateSystemFontBytes + asyncSystemFonts.heapBytes
        #if canImport(CoreText) && canImport(CoreGraphics)
        bytes += Int(fontCacheLease.bytes)
        #endif
        return bytes
    }

    /// Called under the text lock on cache misses and when trimming.
    private func syncPrimaryFontTables() {
        var bytes = TextLayoutLease.mapBytes(primaryTraks) + TextLayoutLease.mapBytes(primaryAxes)
        for case let table? in primaryTraks.values { bytes += TextMemory.arrayBytes(table.sizes) }
        for axes in primaryAxes.values { bytes += TextMemory.arrayBytes(axes) }
        primaryLease.set(Int64(bytes))
    }
    /// Charged layout payload, including cached layouts retained by current views.
    public var cachedLayoutBytes: UInt64 { lock.withLock { layoutCacheCost } }
    internal var cachedLayoutMapBytes: Int { lock.withLock { TextLayoutLease.mapBytes(layoutCache) } }
    internal var cachedElisionMapBytes: Int { lock.withLock { TextLayoutLease.mapBytes(elisionCache) } }

    /// Generation that changes whenever shaped caches are dropped (font families, runtime faces,
    /// async / script fallbacks and emoji family through `currentFontEpoch`, plus language
    /// changes) (`TextSystem::text_epoch`, upstream 36b387414). Text layouts, measurements and
    /// painted quads retained from an older epoch must be re-shaped.
    public var textEpoch: UInt64 {
        let language = lock.withLock { languageShapedEpoch }
        return currentFontEpoch ^ (language &* 0x9E37_79B9_7F4A_7C15)
    }

    private final class PrettyWrapStorage: @unchecked Sendable {
        let lock = NSLock()
        var enabled: Bool = false
    }
    private static let prettyStorage = PrettyWrapStorage()

    /// Opts wrapped proportional text into Chromium's `text-wrap-style: pretty` (`ScoreLineBreaker`, `#882`).
    /// A paragraph that would end on a lone short word takes a word or more down with it, pills and
    /// inline boxes included (`#933`). Text in a monospace family, justified, cut to a number of lines
    /// or opted out with `El.wrapGreedy` keeps greedy lines, as does, as in Chromium, a paragraph whose
    /// last line holds an isolated run (inline code) and one with a word broken inside to fit (`wrapAnywhere`).
    public static func setPrettyWrap(_ on: Bool) {
        prettyStorage.lock.lock()
        let changed = (prettyStorage.enabled != on)
        prettyStorage.enabled = on
        prettyStorage.lock.unlock()
        if changed {
            _ = FontFamiliesRegistry.bumpEpoch()
        }
    }

    public static var prettyWrap: Bool {
        prettyStorage.lock.lock()
        let v = prettyStorage.enabled
        prettyStorage.lock.unlock()
        return v
    }

    /// Declares CSS `@font-face` weight ranges for app-registered families (`set_face_weights`, `#853`).
    public static func setFaceWeights(_ faces: [FaceWeights]) {
        FaceWeightsRegistry.set(faces)
        _ = FontFamiliesRegistry.bumpEpoch()
    }

    public static var faceWeights: [FaceWeights] {
        FaceWeightsRegistry.snapshot()
    }

    /// Looks up a cached RGBA color glyph bitmap emitted during `shape(...)` (`#807`).
    public func colorGlyph(_ index: UInt32) -> GlyphAtlas.ColorGlyphEntry? {
        glyphAtlas.colorGlyph(index)
    }

    /// The RGBA image of a color glyph quad, or `nil` for `0` and an index past the list (`TextSystem::color_glyph_opt`).
    public func colorGlyphOpt(_ index: UInt32) -> GlyphAtlas.ColorGlyphEntry? {
        glyphAtlas.colorGlyph(index)
    }

    /// Protect a cached color slot while replaying a previously shaped frame.
    public func touchColorGlyph(_ index: UInt32) { glyphAtlas.touchColor(index) }

    /// The RGBA image of a color glyph quad, returning an empty image for `0` or an out-of-range index.
    public func colorGlyphOrEmpty(_ index: UInt32) -> GlyphAtlas.ColorGlyphEntry {
        colorGlyphOpt(index) ?? .empty
    }

    /// Looks up the pixels held by this shaped glyph, including uncached and evicted glyphs.
    public func colorGlyph(for glyph: PositionedGlyph) -> GlyphAtlas.ColorGlyphEntry? {
        if let index = glyph.colorGlyphIndex { glyphAtlas.touchColor(index) }
        return glyph.retainedColorGlyph ?? glyph.colorGlyphIndex.flatMap(glyphAtlas.colorGlyph)
    }

    /// The coverage atlas sample to paint for a shaped glyph in straight RGBA.
    /// Set `encoded` when the RGB channels already use the sRGB transfer function.
    public func glyphMask(for glyph: PositionedGlyph, ink: SIMD4<Float>, encoded: Bool) -> (uv: SIMD4<Float>, page: UInt16, gamma: Float) {
        #if os(WASI) && canImport(CRuneDesktopText)
        if let mask = glyph.browserMask, ink.w > 0 {
            if let tile = mask.resolve(ink: ink, encoded: encoded, atlas: glyphAtlas) {
                return (glyph.uv + tile.offset, tile.page, 1)
            }
            return (glyph.uv, glyph.atlasPage, 1)
        }
        #endif
        #if os(Windows)
        if let tile = glyph.windowsMask?.bounds {
            let bucket = WindowsTextGamma.bucket(ink, encoded: encoded)
            if let corrected = glyphAtlas.windowsMask(tile, sourcePage: glyph.atlasPage, bucket: bucket) {
                let dx = Float(corrected.pixelOrigin.x - Int(tile.x)) / Float(glyphAtlas.pagePixelSize.x)
                let dy = Float(corrected.pixelOrigin.y - Int(tile.y)) / Float(glyphAtlas.pagePixelSize.y)
                return (glyph.uv + SIMD4(dx, dy, dx, dy), corrected.page, 1)
            }
            return (glyph.uv, glyph.atlasPage, 1)
        }
        #endif
        let premultiplied = SIMD4(ink.x * ink.w, ink.y * ink.w, ink.z * ink.w, ink.w)
        return (glyph.uv, glyph.atlasPage, coverageExponent(premultiplied, mode: smoothing, srgbBlend: encoded))
    }

    internal func glyphMask(for glyph: PositionedGlyph, premultipliedInk ink: SIMD4<Float>, encoded: Bool, mode: FontSmoothing? = nil) -> (uv: SIMD4<Float>, page: UInt16, gamma: Float) {
        #if os(WASI) && canImport(CRuneDesktopText)
        if glyph.browserMask != nil && ink.w > 0 {
            return glyphMask(for: glyph, ink: SIMD4(ink.x / ink.w, ink.y / ink.w, ink.z / ink.w, ink.w), encoded: encoded)
        }
        #elseif os(Windows)
        if glyph.windowsMask != nil && ink.w > 0 {
            return glyphMask(for: glyph, ink: SIMD4(ink.x / ink.w, ink.y / ink.w, ink.z / ink.w, ink.w), encoded: encoded)
        }
        #endif
        return (glyph.uv, glyph.atlasPage, coverageExponent(ink, mode: mode ?? smoothing, srgbBlend: encoded))
    }

    /// The GPU uses three adjacent R8 texels per pixel only for native-size quads.
    internal func lcdMask(for glyph: PositionedGlyph, rect: SIMD4<Float>, ink: SIMD4<Float>, encoded: Bool) -> (uv: SIMD4<Float>, page: UInt16)? {
        #if os(Windows)
        guard displayContext.effectiveSubpixel(for: .clearType, dualSourceSupported: true).isHorizontal else { return nil }
        guard let source = glyph.windowsMask, source.rgb != nil else { return nil }
        let tile = source.bounds
        let width = Float(glyphAtlas.pagePixelSize.x), height = Float(glyphAtlas.pagePixelSize.y)
        guard abs((glyph.uv.z - glyph.uv.x) * width - rect.z) <= 0.5,
              abs((glyph.uv.w - glyph.uv.y) * height - rect.w) <= 0.5,
              let entry = glyphAtlas.windowsMask(tile, sourcePage: glyph.atlasPage, bucket: WindowsTextGamma.bucket(ink, encoded: encoded), lcd: source) else { return nil }
        let dx = Float(entry.pixelOrigin.x - 3 * Int(tile.x)) / width
        let dy = Float(entry.pixelOrigin.y - Int(tile.y)) / height
        return (glyph.uv * SIMD4(3, 1, 3, 1) + SIMD4(dx, dy, dx, dy), entry.page)
        #else
        return nil
        #endif
    }

    /// CSS font family lists backing `.systemUI` (`sans`) and `.monospace` (`mono`).
    public func families() -> (sans: String, mono: String) {
        let active = activeFamilies()
        return (active.sans, active.mono)
    }

    /// Opt-in preferred emoji family (`TextSystem::emoji_family`, upstream #2075).
    public var emojiFamily: String? {
        activeFamilies().emojiFamily
    }

    /// Resolves any localized or alternate OpenType `name`-table aliases in `emojiFamily`
    /// into canonical family candidates (`e642c7d9e`).
    public func resolvedEmojiFamilies() -> [String] {
        guard let raw = activeFamilies().emojiFamily else { return [] }
        let candidates = FontFamily.candidates(in: raw)
        if isIsolated { return activeFamilies().aliases.resolveCandidates(candidates) }
        return FontFamiliesRegistry.resolveFamilyCandidates(candidates)
    }

    internal func needsSystemMono(_ family: FontFamily, monoSpan: Bool) -> Bool {
        let slots = families()
        if family == .systemMono { return true }
        let mono = slots.mono.isEmpty ? DefaultFonts.defaultMonoSlot : slots.mono
        if (family == .monospace || monoSpan) && FontFamily.namesSystemMono(mono) { return true }
        if !family.isMonospace && FontFamily.namesSystemMono(slots.sans) { return true }
        if case .custom(let css) = family {
            return css.utf8.contains(44) && FontFamily.namesSystemMono(css)
        }
        return false
    }

    /// Report the first shaped face without laying out an offscreen or
    /// unmeasured row just for a trace (rune-text's `resolved_family_of`).
    internal func resolvedFamily(of box: TextLayoutBox) -> String? {
        if let group = box.paragraphs {
            for paragraph in group.paragraphs where paragraph.shaped {
                if let name = resolvedFamily(of: paragraph.layout) { return name }
            }
            return nil
        }
        #if (canImport(CoreText) && canImport(CoreGraphics)) || ((os(Linux) || os(Windows)) && canImport(CRuneDesktopText))
        let shaped = box.shaped.columns?.layout ?? box.shaped
        func publicName(_ name: String) -> String? {
            // Never export the content-specific family generated for local fonts.
            guard name.hasPrefix("RuneL") else { return name }
            return localFontSelection?.faces.values.lazy.flatMap { $0 }.first { $0.nativeName == name }?.name
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        for record in shaped.lineStrings {
            guard let line = record.ctLine, let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
            for run in runs where CTRunGetGlyphCount(run) > 0 {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let value = attributes[kCTFontAttributeName] else { continue }
                return publicName(CTFontCopyFamilyName(value as! CTFont) as String)
            }
        }
        #else
        let paragraph = shaped.desktopParagraph ?? lock.withLock { preparedShapeCache[box.shapeKey.preparationKey] }
        if let first = paragraph?.fragments.lazy.compactMap({ $0?.firstFamily }).first {
            return publicName(first)
        }
        #endif
        #endif
        return nil
    }

    /// Resolves `family` to the canonical family name registered for its first resolvable candidate
    /// (honoring OpenType `name`-table localized aliases, `TextSystem::resolved_family`).
    public func resolvedFamily(for family: FontFamily) -> String? {
        let active = activeFamilies()
        let system = needsSystemMono(family, monoSpan: false) ? FontFamily.systemMonoFamilies : []
        let stack = family.stack(sans: active.sans, mono: active.mono, system: system)
        let authored = FontFamily.candidates(in: stack)
        let local = localFontSelection
        if let local, !local.system { return local.canonical(authored) }
        let candidates = isIsolated ? authored : FontFamiliesRegistry.resolveFamilyCandidates(authored)
        #if canImport(CoreText) && canImport(CoreGraphics)
        DefaultFonts.registerIfNeeded()
        #endif
        // A registered face later in the list must not take precedence
        // over an earlier family installed on the system.
        for name in candidates {
            if let canonical = local?.canonical([name]) { return canonical }
            if !isIsolated, let canonical = FamilyAliasesRegistry.resolveCanonical(name) { return canonical }
            if let canonical = active.aliases.resolveCanonical(name) { return canonical }
            guard systemFontsAllowed else { continue }
            #if canImport(CoreText) && canImport(CoreGraphics)
            if let matched = Self.firstMatchingFont(in: [name], sizePx: 14) {
                return CTFontCopyFamilyName(matched) as String
            }
            #else
            if let reference = DefaultFontFaceCache.shared.resolve(name),
               let data = SystemFontFiles.shared.load(reference.path),
               let face = InstalledFontFace(data, index: reference.face), let canonical = face.family {
                return canonical
            }
            #endif
        }
        return candidates.first
    }

    /// Sets an opt-in preferred emoji font family (or comma-separated list) tried first for emoji
    /// graphemes (`TextSystem::set_emoji_family`, upstream #2075). Returns `false` if unchanged.
    @discardableResult
    public func setEmojiFamily(_ family: String?) -> Bool {
        let normalized = normalizeEmojiFamily(family)
        let previous = activeFamilies()
        guard previous.emojiFamily != normalized else { return false }
        if !isIsolated { _ = FontFamiliesRegistry.setEmojiFamily(normalized) }
        var state = previous
        state.emojiFamily = normalized
        FontFamiliesRegistry.advance(&state)
        lock.lock()
        ownFamilies = state
        lock.unlock()
        syncGlobalFamiliesIfNeeded()
        return true
    }

    /// Registers runtime font bytes into this text system and process-wide registry (`TextSystem::add_font`, upstream #1930).
    @discardableResult
    public func addFont(_ bytes: Data) -> Int {
        if isIsolated {
            _ = addFontBytes(bytes)
            return activeFamilies().fonts.count
        }
        let result = addFontChecked(bytes)
        if result.added { _ = followFullFaces() }
        syncGlobalFamiliesIfNeeded()
        return FullFaceRegistry.shared.count
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    private static let hotFontLock = NSLock()
    nonisolated(unsafe) private static var hotFontDescriptors: [String: CTFontDescriptor] = [:]

    private static func hotFontOverride(for name: String, sizePx: CGFloat) -> CTFont? {
        let key = name.lowercased()
        hotFontLock.lock()
        let desc = hotFontDescriptors[key]
        hotFontLock.unlock()
        guard let desc else { return nil }
        return CTFontCreateWithFontDescriptor(desc, sizePx, nil)
    }
    #endif

    /// Validates and hot-reloads a font file (`.ttf`/`.otf`/`.ttc`/`.woff2`), bypassing CoreText's global
    /// name cache via `CTFontManagerCreateFontDescriptorsFromData`, bumping `FontFamiliesRegistry`
    /// epoch, and flushing `TextSystem`, `GlyphAtlas`, and `OutlineStore` caches.
    public func reloadFont(
        _ bytes: Data,
        familyOverride: String? = nil,
        glyphAtlas: GlyphAtlas? = nil,
        outlineStore: OutlineStore? = nil
    ) throws {
        guard !bytes.isEmpty else {
            throw HotBuildError(source: "font", message: "Font data is empty")
        }
        guard let bytes = decodeIfWOFF2(bytes) else {
            throw HotBuildError(source: "font", message: "Invalid WOFF2 data or font exceeds size limit")
        }
        #if canImport(CoreText) && canImport(CoreGraphics)
        guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(bytes as CFData) as? [CTFontDescriptor],
              !descriptors.isEmpty else {
            throw HotBuildError(source: "font", message: "Invalid font file bytes (CoreText could not parse font descriptors)")
        }
        Self.hotFontLock.lock()
        for desc in descriptors {
            let probe = CTFontCreateWithFontDescriptor(desc, 12.0, nil)
            let family = (CTFontCopyFamilyName(probe) as String).lowercased()
            let psName = (CTFontCopyPostScriptName(probe) as String).lowercased()
            let fullName = (CTFontCopyFullName(probe) as String).lowercased()
            Self.hotFontDescriptors[family] = desc
            Self.hotFontDescriptors[psName] = desc
            Self.hotFontDescriptors[fullName] = desc
            if let familyOverride, !familyOverride.isEmpty {
                Self.hotFontDescriptors[familyOverride.lowercased()] = desc
            }
        }
        Self.hotFontLock.unlock()
        #elseif canImport(CRuneDesktopText)
        DesktopAppFonts.shared.register([bytes])
        #endif

        _ = FontFamiliesRegistry.addFont(bytes)
        syncGlobalFamiliesIfNeeded()
        clearLayoutCaches()
        glyphAtlas?.resetAll()
        outlineStore?.reset()
    }

    /// Reads and hot-reloads a font file from disk.
    public func reloadFont(
        from url: URL,
        familyOverride: String? = nil,
        glyphAtlas: GlyphAtlas? = nil,
        outlineStore: OutlineStore? = nil
    ) throws {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw HotBuildError(source: "font", file: url.path, message: error.localizedDescription)
        }
        do {
            try reloadFont(data, familyOverride: familyOverride, glyphAtlas: glyphAtlas, outlineStore: outlineStore)
        } catch let err as HotBuildError {
            throw HotBuildError(source: err.source, file: url.path, line: err.line, message: err.message)
        }
    }

    /// Updates this text system and the fonts used by free measurement calls.
    @discardableResult
    public func setFamilies(sans: String, mono: String) -> Bool {
        let previous = activeFamilies()
        guard !previous.matches(sans: sans, mono: mono) else { return false }
        if !isIsolated { _ = FontFamiliesRegistry.setFamilies(sans: sans, mono: mono) }
        var state = previous
        state.sans = sans
        state.mono = mono
        FontFamiliesRegistry.advance(&state)
        lock.lock()
        ownFamilies = state
        lock.unlock()
        syncGlobalFamiliesIfNeeded()
        return true
    }

    internal func syncGlobalFamiliesIfNeeded() {
        followFamilyFeatures()
        followScriptFonts()
        followOnDemand()
        let langEpoch = TextLanguageRegistry.currentEpoch()
        let activeFontEpoch = currentFontEpoch
        var clearGlyphs = false
        lock.lock()
        if lastObservedFontEpoch != activeFontEpoch {
            #if canImport(CoreText) && canImport(CoreGraphics)
            fontCache.removeAll(keepingCapacity: true)
            #endif
            measureCache.removeAll(keepingCapacity: true)
            shapeCache.removeAll(keepingCapacity: true)
            clearElisions(keepingCapacity: true)
            typesetterCache.removeAll(keepingCapacity: true)
            preparedShapeCache.removeAll(keepingCapacity: true)
            primaryTraks.removeAll(keepingCapacity: true)
            primaryAxes.removeAll(keepingCapacity: true)
            syncPrimaryFontTables()
            clearLayoutSlots()
            lastObservedFontEpoch = activeFontEpoch
            clearGlyphs = true
        }
        if !isIsolated && lastObservedLanguageEpoch != langEpoch {
            let globalTag = TextLanguageRegistry.currentLanguageTag()
            if languageTagOverride != globalTag {
                languageTagOverride = globalTag
                languageShapedEpoch &+= 1
                measureCache.removeAll(keepingCapacity: true)
                shapeCache.removeAll(keepingCapacity: true)
                clearElisions(keepingCapacity: true)
                typesetterCache.removeAll(keepingCapacity: true)
                preparedShapeCache.removeAll(keepingCapacity: true)
                clearLayoutSlots()
                clearGlyphs = true
            }
            lastObservedLanguageEpoch = langEpoch
        }
        lock.unlock()
        if clearGlyphs {
            glyphCache.clear()
        }
    }

    #if canImport(CoreText) && canImport(CoreGraphics)

    private static func coreTextWeight(for cssWeight: Float) -> CGFloat {
        let stops: [(Float, CGFloat)] = [
            (100, -0.80), (200, -0.60), (300, -0.40), (400, 0.0),
            (500, 0.23), (600, 0.30), (700, 0.40), (800, 0.56), (900, 0.62),
        ]
        let clamped = min(max(cssWeight, 100), 900)
        for i in 0..<(stops.count - 1) {
            let (w0, c0) = stops[i]
            let (w1, c1) = stops[i + 1]
            if clamped <= w1 {
                let t = CGFloat((clamped - w0) / (w1 - w0))
                return c0 + (c1 - c0) * t
            }
        }
        return 0.62
    }

    private static func firstMatchingFont(in families: [String], sizePx: CGFloat) -> CTFont? {
        for name in families {
            if name == ".SF NS" || name == ".SF UI" {
                if let ui = CTFontCreateUIFontForLanguage(.system, sizePx, nil) { return ui }
                continue
            }
            // The hidden SF Mono name resolves to a substitute through CTFontCreateWithName.
            if name == ".SF NS Mono" {
                #if os(macOS)
                return NSFont.monospacedSystemFont(ofSize: sizePx, weight: .regular) as CTFont
                #elseif canImport(UIKit)
                return UIFont.monospacedSystemFont(ofSize: sizePx, weight: .regular) as CTFont
                #else
                continue
                #endif
            }
            // Apple's public name for San Francisco resolves to a private family and PostScript name.
            if name.caseInsensitiveCompare("System Font") == .orderedSame {
                return CTFontCreateWithName("System Font" as CFString, sizePx, nil)
            }
            if let hotOverride = Self.hotFontOverride(for: name, sizePx: sizePx) {
                return hotOverride
            }
            let font = CTFontCreateWithName(name as CFString, sizePx, nil)
            let resolvedName = CTFontCopyFamilyName(font) as String
            if resolvedName.caseInsensitiveCompare(name) == .orderedSame ||
                (CTFontCopyPostScriptName(font) as String).caseInsensitiveCompare(name) == .orderedSame ||
                (CTFontCopyFullName(font) as String).caseInsensitiveCompare(name) == .orderedSame {
                return font
            }
        }
        return nil
    }

    private static func parseOpenTypeFeatures(_ raw: String) -> [[CFString: Any]] {
        guard !raw.isEmpty else { return [] }
        var out: [[CFString: Any]] = []
        for item in raw.split(separator: ",") {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard let rawTag = parts.first else { continue }
            let tag = rawTag.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard tag.utf8.count == 4 else { continue }
            let value: Int
            if parts.count >= 2 {
                let valStr = String(parts[1]).lowercased()
                if valStr == "on" {
                    value = 1
                } else if valStr == "off" {
                    value = 0
                } else if let n = Int(valStr) {
                    value = n
                } else {
                    continue
                }
            } else {
                value = 1
            }
            out.append([
                kCTFontOpenTypeFeatureTag: tag as CFString,
                kCTFontOpenTypeFeatureValue: value as CFNumber,
            ])
        }
        return out
    }

    private static func parseFontVariations(_ raw: String) -> [NSNumber: Double] {
        guard !raw.isEmpty else { return [:] }
        var out: [NSNumber: Double] = [:]
        for item in raw.split(separator: ",") {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2 else { continue }
            let tag = parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let bytes = Array(tag.utf8)
            guard bytes.count == 4, let val = Double(parts[1]) else { continue }
            let fourCC = (Int32(bytes[0]) << 24) | (Int32(bytes[1]) << 16) | (Int32(bytes[2]) << 8) | Int32(bytes[3])
            out[NSNumber(value: fourCC)] = val
        }
        return out
    }

    internal func resolveCTFont(style: TextStyle, pixelScale: Float) -> CTFont {
        syncGlobalFamiliesIfNeeded()
        let families = activeFamilies()
        let style = featureCache.shapingStyle(style)
        let sizePx = style.size * pixelScale
        let key = FontKey(
            family: style.family,
            sizePx10: Int((sizePx * 10.0).rounded()),
            logicalSize: style.size,
            weight: style.weight,
            italic: style.italic,
            fontScopeEpoch: families.epoch,
            opticalSize: style.opticalSize,
            variations: style.variations,
            features: style.features
        )
        lock.lock()
        if let cached = fontCache[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let ctWeight = Self.coreTextWeight(for: style.weight)
        var traits: [CFString: Any] = [
            kCTFontWeightTrait: ctWeight,
        ]
        if style.italic {
            traits[kCTFontSlantTrait] = CGFloat(0.15)
        }

        DefaultFonts.registerIfNeeded()

        let stack = style.family.stack(sans: families.sans, mono: families.mono)
        let selection = localFontSelection
        let candidates = selection?.nativeCandidates(stack, weight: style.weight, italic: style.italic)
            ?? FontFamiliesRegistry.resolveFamilyCandidates(FontFamily.candidates(in: stack))
        let mono = style.family.isMonospace
        let baseFont = Self.firstMatchingFont(in: candidates, sizePx: CGFloat(sizePx))
            ?? CTFontCreateUIFontForLanguage(mono ? .userFixedPitch : .system, CGFloat(sizePx), nil)
            ?? CTFontCreateWithName((mono ? "Menlo-Regular" : "SFProText-Regular") as CFString, CGFloat(sizePx), nil)

        let familyName = CTFontCopyFamilyName(baseFont) as String
        let explicit = style.shapingFeatures(monospace: mono)
        let selected = ResolvedFamilySettings(selection: selection, stack: stack, base: explicit, scales: [:])
        let openType = selected?.settings(for: familyName).0.map {
            FontFeature.cssList(SpanStyle.parseCSSFeatures($0))
        } ?? explicit
        let featureSettings = Self.parseOpenTypeFeatures(openType)
        let declaredFaces = FaceWeightsRegistry.snapshot()
        let weighted: CTFont
        let targetWeight = FaceWeightsRegistry.effectiveCSSWeight(
            familyName: familyName, requestedWeight: style.weight, faces: declaredFaces
        )
        let faceMatch = FaceWeightsRegistry.matchingFace(
            inFamily: familyName,
            targetCSSWeight: targetWeight,
            italic: style.italic,
            sizePx: CGFloat(sizePx)
        )
        var variationSettings = Self.parseFontVariations(style.variations)
        // User variations override automatic sizing. A fixed optical
        // size takes precedence over the raw variation list.
        // A static default and a variable weight can share a family.
        // Read the design axes from the actual weight/style match.
        if let fvar = CTFontCopyTable(faceMatch ?? baseFont, CTFontTableTag(0x66766172), []) as Data? {
            let opsz = NSNumber(value: UInt32(0x6F70737A))
            if case .fixed = style.opticalSize { variationSettings.removeValue(forKey: opsz) }
            if let points = style.opticalSize.points(for: style.size, hasExplicitAxis: variationSettings[opsz] != nil) {
                variationSettings[opsz] = Double(points)
            }
            for (axis, value) in HiddenFontAxes.read(fvar, weight: style.weight) {
                let key = NSNumber(value: axis)
                if variationSettings[key] == nil { variationSettings[key] = Double(value) }
            }
        }
        if let faceMatch {
            if !featureSettings.isEmpty || !variationSettings.isEmpty {
                var extraAttrs: [CFString: Any] = [:]
                if !featureSettings.isEmpty {
                    extraAttrs[kCTFontFeatureSettingsAttribute] = featureSettings as CFArray
                }
                if !variationSettings.isEmpty {
                    let selectedAxes = CTFontCopyVariation(faceMatch) as? [NSNumber: Double] ?? [:]
                    extraAttrs[kCTFontVariationAttribute] = selectedAxes.merging(variationSettings) { _, author in author } as CFDictionary
                }
                let desc = CTFontDescriptorCreateCopyWithAttributes(
                    CTFontCopyFontDescriptor(faceMatch),
                    extraAttrs as CFDictionary
                )
                weighted = CTFontCreateCopyWithAttributes(faceMatch, CGFloat(sizePx), nil, desc)
            } else {
                weighted = faceMatch
            }
        } else {
            var attrs: [CFString: Any] = [
                kCTFontFamilyNameAttribute: familyName,
                kCTFontTraitsAttribute: traits,
            ]
            if !featureSettings.isEmpty {
                attrs[kCTFontFeatureSettingsAttribute] = featureSettings as CFArray
            }
            if !variationSettings.isEmpty {
                attrs[kCTFontVariationAttribute] = variationSettings as CFDictionary
            }
            let weightDesc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
            let matched = CTFontCreateWithFontDescriptor(weightDesc, CGFloat(sizePx), nil)
            if (CTFontCopyFamilyName(matched) as String).caseInsensitiveCompare(familyName) == .orderedSame {
                weighted = matched
            } else {
                var copyAttrs: [CFString: Any] = [kCTFontTraitsAttribute: traits]
                if !featureSettings.isEmpty {
                    copyAttrs[kCTFontFeatureSettingsAttribute] = featureSettings as CFArray
                }
                if !variationSettings.isEmpty {
                    copyAttrs[kCTFontVariationAttribute] = variationSettings as CFDictionary
                }
                let desc = CTFontDescriptorCreateCopyWithAttributes(
                    CTFontCopyFontDescriptor(baseFont),
                    copyAttrs as CFDictionary
                )
                weighted = CTFontCreateCopyWithAttributes(baseFont, CGFloat(sizePx), nil, desc)
            }
        }
        // Distinct subset files get distinct native names. Keep later
        // subsets in the Core Text cascade even if the first face matched.
        let resolved: CTFont
        if let selection, !selection.onDemand.isEmpty || candidates.count > 1 && selection.hasSubsets {
            resolved = scriptFallbackFont(weighted, families: Array(candidates.dropFirst()))
        } else {
            resolved = weighted
        }
        lock.lock()
        fontCache[key] = resolved
        fontCacheLease.set(Int64(TextLayoutLease.mapBytes(fontCache)))
        lock.unlock()
        return resolved
    }

    private final class CTRunDelegateWidthBox {
        let widthPx: CGFloat
        let ascentPx: CGFloat
        let descentPx: CGFloat
        init(widthPx: CGFloat, ascentPx: CGFloat, descentPx: CGFloat) {
            self.widthPx = widthPx
            self.ascentPx = ascentPx
            self.descentPx = descentPx
        }
    }

    private static func makeWidthDelegate(widthPx: CGFloat, ascentPx: CGFloat, descentPx: CGFloat) -> CTRunDelegate {
        var callbacks = CTRunDelegateCallbacks(
            version: kCTRunDelegateCurrentVersion,
            dealloc: { refCon in
                Unmanaged<CTRunDelegateWidthBox>.fromOpaque(refCon).release()
            },
            getAscent: { refCon in
                Unmanaged<CTRunDelegateWidthBox>.fromOpaque(refCon).takeUnretainedValue().ascentPx
            },
            getDescent: { refCon in
                Unmanaged<CTRunDelegateWidthBox>.fromOpaque(refCon).takeUnretainedValue().descentPx
            },
            getWidth: { refCon in
                Unmanaged<CTRunDelegateWidthBox>.fromOpaque(refCon).takeUnretainedValue().widthPx
            }
        )
        let box = CTRunDelegateWidthBox(widthPx: widthPx, ascentPx: ascentPx, descentPx: descentPx)
        return CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())!
    }

    private static func spaceAdvancePx(font: CTFont, letterSpacingPx: Float) -> CGFloat {
        var spaceChar: UniChar = 0x20
        var spaceGlyph: CGGlyph = 0
        let rawW: CGFloat
        if CTFontGetGlyphsForCharacters(font, &spaceChar, &spaceGlyph, 1), spaceGlyph != 0 {
            var adv = CGSize.zero
            rawW = CGFloat(CTFontGetAdvancesForGlyphs(font, .horizontal, &spaceGlyph, &adv, 1))
        } else {
            rawW = CTFontGetSize(font) * 0.5
        }
        return max(0, rawW + CGFloat(letterSpacingPx))
    }

    #endif

    /// Fast cached measurement of plain `text` constrained to `maxWidth` logical points.
    /// When `maxWidth` is non-nil and `style.wrap == .noWrap`, wraps at `maxWidth` per upstream `text::measure`.
    public func measure(
        _ text: String,
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        pills: [PillChip] = [],
        keep requestedKeep: TextKeep = .cached,
        bypassCache requestedBypass: Bool = false,
        pretty: Bool = false
    ) -> Vec2 {
        // `bypassCache` (Slice 3) and `keep: .secret` (kitc) both keep secure text out of every cache.
        let keep: TextKeep = requestedBypass ? .secret : requestedKeep
        let bypassCache = keep == .secret
        if !bypassCache {
            followOnDemand()
            ensureLazyPUAFonts(text)
        }
        if text.isEmpty && !hasMeasurer {
            return Vec2(0, Self.specLineHeight(lineCount: 1, lineHeightPt: style.resolvedLineHeight, scale: pixelScale, exact: style.exactLines))
        }
        var effectiveStyle = style
        if effectiveStyle.fontSmoothing == .systemDefault {
            effectiveStyle.fontSmoothing = smoothing
        }
        if maxWidth != nil && effectiveStyle.wrap == .noWrap {
            effectiveStyle.wrap = .wrap
        }
        let effectivePretty = (style.pretty ?? pretty)
            && maxWidth != nil
            && effectiveStyle.wrap == .wrap
            && effectiveStyle.align != .justified
            && effectiveStyle.maxLines == 0
        if keep == .secret || isPreparingLayouts {
            return shapeForMeasure(
                text: text,
                spans: nil,
                pills: pills,
                style: effectiveStyle,
                maxWidth: maxWidth,
                pixelScale: pixelScale,
                pretty: effectivePretty, bypassCache: true, skipProvider: keep == .secret
            ).size
        }
        let maxWKey = maxWidth.map(\.bitPattern)
        let pHash = Self.hashPills(pills)
        let key = MeasureKey(
            text: TextUTF8Key(text),
            style: effectiveStyle,
            maxWidthBits: maxWKey,
            scale100: Int((pixelScale * 100).rounded()),
            pillsHash: pHash,
            fontEpoch: currentFontEpoch,
            pretty: effectivePretty
        )
        if !bypassCache {
            lock.lock()
            if let idx = measureCache.index(forKey: key) {
                measureCache.values[idx].usedGeneration = layoutCommitSeq
                let size = measureCache.values[idx].size
                if effectiveStyle.wrap == .ellipsis || effectiveStyle.maxLines > 0, maxWidth != nil {
                    let eKey = ElisionKey(
                        text: key.text,
                        spans: nil,
                        style: effectiveStyle,
                        maxWidthBits: maxWKey,
                        scale100: key.scale100,
                        pillsHash: pHash,
                        fontEpoch: key.fontEpoch,
                        langEpoch: TextLanguageRegistry.currentEpoch()
                    )
                    if let eIdx = elisionCache.index(forKey: eKey) {
                        elisionCache.values[eIdx].epoch = elisionEpoch
                        elisionCache.values[eIdx].generation = layoutCommitSeq
                    }
                }
                lock.unlock()
                return size
            }
            lock.unlock()
        }
        let shaped = shapeForMeasure(text: text, spans: nil, pills: pills, style: effectiveStyle, maxWidth: maxWidth, pixelScale: pixelScale, pretty: effectivePretty)
        lock.lock()
        measureMissCount += 1
        if !bypassCache {
            if measureCache.count > 4096 {
                measureCache.removeAll(keepingCapacity: true)
            }
            measureCache[key] = (shaped.size, layoutCommitSeq)
        }
        lock.unlock()
        return shaped.size
    }

    private func shapeForMeasure(
        text: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        pretty: Bool = false,
        bypassCache: Bool = false,
        skipProvider: Bool = false
    ) -> ShapedText {
        measureRuntimePhase(.text) {
            shapeImpl(
                text: text,
                spans: spans,
                pills: pills,
                style: style,
                maxWidth: maxWidth,
                pixelScale: pixelScale,
                emitGlyphs: false,
                glidePx: .zero,
                countRebreak: false,
                bypassCache: bypassCache,
                pretty: pretty,
                skipProvider: skipProvider
            )
        }
    }

    /// Retains and re-breaks laid-out text across commits (`text_rebreak` / `TextLayoutBox`).
    public func layoutKeyed(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool,
        glidePx: Vec2 = .zero,
        keep: TextKeep = .cached,
        countAsRebreak: Bool = true,
        pretty: Bool = false,
        rasterWindow: TextRasterWindow? = nil
    ) -> TextLayoutBox {
        layoutKeyed(retaining: nil, text: text, spans: spans, pills: pills, style: style, maxWidth: maxWidth,
                    pixelScale: pixelScale, emitGlyphs: emitGlyphs, glidePx: glidePx, keep: keep,
                    countAsRebreak: countAsRebreak, pretty: pretty, rasterWindow: rasterWindow)
    }

    /// Lays out a truncated or line-clamped cut while preserving kept `PillChip`s (including
    /// replaced inline images), padded `SpanBoxRun`s, `InlineBoxRun`s, and `noWrapRanges`
    /// (`TextSystem::layout_cut_rich`, upstream `99e3b6c4a` & `27807fd84`).
    public func layoutCutRich(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        spanBoxes: [SpanBoxRun] = [],
        inlineBoxes: [InlineBoxRun] = [],
        noWrapRanges: [Range<Int>] = [],
        spanStyles: [SpanStyle]? = nil,
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = false,
        cache: Bool = true
    ) -> TextLayoutBox {
        var cutStyle = style
        cutStyle.maxLines = 0
        if maxWidth == nil { cutStyle.wrap = .noWrap }
        else if cutStyle.wrap == .noWrap || cutStyle.wrap == .ellipsis { cutStyle.wrap = .wrap }
        cutStyle.noWrapRanges = noWrapRanges
        if let spanStyles { cutStyle.spanStyles = spanStyles }
        cutStyle.spanBoxSpacers = spanBoxes
        cutStyle.inlineBoxSpacers = inlineBoxes
        return layoutKeyed(
            retaining: nil,
            text: text,
            spans: spans,
            pills: pills,
            style: cutStyle,
            maxWidth: maxWidth,
            pixelScale: pixelScale,
            emitGlyphs: emitGlyphs,
            keep: cache ? .cached : .secret,
            countAsRebreak: false,
            pretty: false
        )
    }

    /// Live-text variant of `layoutCutRich` that reuses the shaping context without inserting
    /// into the shared layout cache (`TextSystem::layout_cut_live_rich`, upstream `99e3b6c4a` & `27807fd84`).
    public func layoutCutLiveRich(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        spanBoxes: [SpanBoxRun] = [],
        inlineBoxes: [InlineBoxRun] = [],
        noWrapRanges: [Range<Int>] = [],
        spanStyles: [SpanStyle]? = nil,
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = false
    ) -> TextLayoutBox {
        var cutStyle = style
        cutStyle.maxLines = 0
        if maxWidth == nil { cutStyle.wrap = .noWrap }
        else if cutStyle.wrap == .noWrap || cutStyle.wrap == .ellipsis { cutStyle.wrap = .wrap }
        cutStyle.noWrapRanges = noWrapRanges
        if let spanStyles { cutStyle.spanStyles = spanStyles }
        cutStyle.spanBoxSpacers = spanBoxes
        cutStyle.inlineBoxSpacers = inlineBoxes
        return layoutKeyed(
            retaining: nil,
            text: text,
            spans: spans,
            pills: pills,
            style: cutStyle,
            maxWidth: maxWidth,
            pixelScale: pixelScale,
            emitGlyphs: emitGlyphs,
            keep: .owned,
            countAsRebreak: false,
            pretty: false
        )
    }

    /// The caller checked this mounted label's layout and raster parameters before asking for its masks.
    internal func glyphsForCommittedLabel(_ box: TextLayoutBox) -> TextLayoutBox {
        layoutKeyed(retaining: box.shapeKey, text: box.authText, spans: box.spans, pills: box.pills,
                    style: box.style, maxWidth: box.maxWidth, pixelScale: box.pixelScale, emitGlyphs: true,
                    pretty: box.shapeKey.pretty)
    }

    internal func layoutKeyed(
        retaining measuredKey: TextShapeKey?,
        intrinsicShapes: IntrinsicTextShapes? = nil,
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool,
        glidePx: Vec2 = .zero,
        keep: TextKeep = .cached,
        countAsRebreak: Bool = true,
        pretty: Bool = false,
        rasterWindow: TextRasterWindow? = nil,
        forMeasurement: Bool = false,
        maskedDisplay: Bool = false
    ) -> TextLayoutBox {
        // Secret text may be visibly revealed. Keep the original bytes
        // and all its layout probes inside the system shaper.
        if keep != .secret { followOnDemand() }
        let key = measuredKey.flatMap { $0.usesScale(pixelScale) ? $0.layoutOnly : nil }
        let content: String
        let layoutSpans: [TextSpan]?
        if let key {
            content = key.authText
            layoutSpans = key.layoutSpans
        } else if let spans {
            // The authored spans supply the string even when they reduce to plain layout.
            content = spans.map(\.text).joined()
            layoutSpans = TextSpan.layoutSpans(spans)
        } else {
            content = text
            layoutSpans = nil
        }
        if style.usesColumns {
            let scale = pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1
            let config = style.textColumns
            let track = maxWidth.map { $0 * scale }
            let columnWidth = ColumnLayout.breakWidth(track, config: config, scale: scale)
            let inner = layoutKeyed(retaining: nil, intrinsicShapes: intrinsicShapes,
                text: content, spans: spans, pills: pills, style: style.columnStackStyle,
                maxWidth: columnWidth, pixelScale: scale,
                emitGlyphs: emitGlyphs, glidePx: glidePx, keep: keep, countAsRebreak: countAsRebreak,
                pretty: pretty, forMeasurement: forMeasurement, maskedDisplay: maskedDisplay)
            let shapeKey = key.flatMap { $0.style == style ? $0 : nil } ?? TextShapeKey(
                authText: content, spans: spans, pills: pills, style: style, pixelScale: scale,
                fontEpoch: currentFontEpoch, languageTag: language, maxWidth: maxWidth,
                pretty: pretty, defaultSmoothing: smoothing)
            let columns = ColumnLayout(layout: inner.shaped, config: config, scale: scale, maxWidth: track,
                                       maxHeight: style.columnHeight.map { $0 * scale }, maxLines: style.maxLines)
            return TextLayoutBox(shapeKey: shapeKey, authText: content, spans: spans, pills: pills,
                                 style: style, pixelScale: scale, maxWidth: maxWidth,
                                 shaped: columns.projected(), hasGlyphs: emitGlyphs, prepared: nil)
        }
        if keep != .secret { ensureLazyPUAFonts(content) }
        // Only display resolution can supply this proof. In particular a
        // public .secret request never infers safety from the string itself.
        if keep != .secret || maskedDisplay, pills.isEmpty, spans?.isEmpty != false,
           let shaped = customDisplayLayout(content, style: style, maxWidth: maxWidth, pixelScale: pixelScale),
           let custom = shaped.custom {
            let shapeKey = key ?? TextShapeKey(
                authText: content, spans: nil, pills: [], style: style, pixelScale: custom.scale,
                fontEpoch: currentFontEpoch, languageTag: language, maxWidth: maxWidth,
                pretty: pretty, defaultSmoothing: smoothing
            )
            return TextLayoutBox(
                shapeKey: shapeKey, authText: content, spans: nil, pills: [], style: style,
                pixelScale: custom.scale, maxWidth: maxWidth,
                shaped: shaped,
                hasGlyphs: emitGlyphs, prepared: nil
            )
        }
        if asyncSystemFonts.preparesFonts && keep != .secret {
            prepareSystemFonts(content, style: style, spans: spans)
        }
        let layout = GlyphAtlas.withInitialSpanInks(spans, emitGlyphs: emitGlyphs) {
            layoutGeometry(retaining: key, intrinsicShapes: intrinsicShapes, text: content,
                spans: layoutSpans, pills: pills, style: style,
                maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: emitGlyphs, glidePx: glidePx,
                keep: keep, countAsRebreak: countAsRebreak, pretty: pretty, rasterWindow: rasterWindow)
        }
        if keep != .secret { requestOnDemandFonts(content, style: style, spans: spans, pills: pills) }
        return presentedLayout(layout, spans: spans, forMeasurement: forMeasurement)
    }

    internal func presentedLayout(
        _ layout: TextLayoutBox, spans: [TextSpan]?, forMeasurement: Bool = false
    ) -> TextLayoutBox {
        #if canImport(CoreText) && canImport(CoreGraphics)
        // Measurement consumes line geometry. Acquiring neutral masks here would rasterize
        // a previously painted label again and change the atlas before the next actual paint.
        if forMeasurement {
            if layout.spans == spans { return layout }
            let geometry = layout.cachedGeometry
            if let recent = lock.withLock({ geometry.recentPaint?.view(of: geometry, spans: spans, forMeasurement: true) }) {
                return recent
            }
            return geometry.applyingSpanInks(spans)
        }
        #endif
        let bucket = layout.shaped.requestedInkBucket
        if layout.spans == spans, !layout.shaped.hasInitialSpanMasks, layout.shaped.scopedInkBucket == bucket {
            if layout.shaped.foregroundMasksAreResident(in: glyphAtlas) { return layout }
        }
        let geometry = layout.cachedGeometry
        if let recent = lock.withLock({ geometry.recentPaint?.view(of: geometry, spans: spans, bucket: bucket) }),
           recent.shaped.foregroundMasksAreResident(in: glyphAtlas) { return recent }
        let painted = geometry.applyingSpanInks(spans, atlas: glyphAtlas)
        if painted !== geometry {
            if glyphAtlas.missedThisFrame { painted.hasGlyphs = false }
            else { lock.withLock { geometry.recentPaint = .init(painted) } }
        }
        return painted
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    private func layoutGeometry(
        retaining measuredKey: TextShapeKey?,
        intrinsicShapes: IntrinsicTextShapes? = nil,
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool,
        glidePx: Vec2 = .zero,
        keep: TextKeep = .cached,
        countAsRebreak: Bool = true,
        pretty: Bool = false,
        rasterWindow: TextRasterWindow? = nil
    ) -> TextLayoutBox {
        var retainedKey = measuredKey
        if emitGlyphs, let rasterWindow, keep != .secret, !Self.needsElision(style, maxWidth: maxWidth) {
            let measure = layoutGeometry(retaining: retainedKey, text: text, spans: spans, pills: pills, style: style,
                                         maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: false,
                                         keep: keep, countAsRebreak: countAsRebreak, pretty: pretty)
            if let prepared = measure.prepared, measure.shaped.lineCount > 1,
               rasterWindow.lowerY > 0 || rasterWindow.upperY < measure.shaped.size.y {
                return paintInWindow(measure, prepared: prepared, window: rasterWindow, glide: glidePx)
            }
            if measure.hasGlyphs, glidePx == .zero,
               measure.shaped.glyphPlacementsAreResident(in: glyphAtlas) { return measure }
            retainedKey = measure.shapeKey
        }
        return measureRuntimePhaseCost(.text) {
            let scale = max(pixelScale, 1.0)
            let authText = text
            let effectiveMaxW = maxWidth
            let shapeKey = retainedKey ?? TextShapeKey(
                authText: authText,
                spans: spans,
                pills: pills,
                style: style,
                pixelScale: scale,
                fontEpoch: currentFontEpoch,
                languageTag: language,
                maxWidth: effectiveMaxW,
                pretty: pretty,
                defaultSmoothing: smoothing
            )
            // Gated by style in `TextShapeKey.layoutPretty`; every break of this layout (first
            // shape, glyph fill, width re-break) uses the key's setting so its cache entry stays coherent.
            let effectivePretty = shapeKey.pretty

            if authText.isEmpty || keep == .secret || Self.needsElision(style, maxWidth: effectiveMaxW) {
                let stage = FrameStageEmitter.isTextSampleActive && !authText.isEmpty ? FrameStageEmitter.enter(.text) : nil
                defer { stage?.end() }
                let shaped = shapeImpl(
                    text: text,
                    spans: spans,
                    pills: pills,
                    style: shapeKey.rasterStyle,
                    maxWidth: effectiveMaxW,
                    pixelScale: scale,
                    emitGlyphs: emitGlyphs,
                    glidePx: glidePx,
                    // Owned live labels keep only this tick's cut. Neither their elision
                    // probes nor secure text belong in a shared cache.
                    bypassCache: keep != .cached,
                    pretty: effectivePretty,
                    skipProvider: keep == .secret
                )
                return TextLayoutBox(
                    shapeKey: shapeKey,
                    authText: authText,
                    spans: spans,
                    pills: pills,
                    style: style,
                    pixelScale: scale,
                    maxWidth: effectiveMaxW,
                    shaped: shaped,
                    hasGlyphs: emitGlyphs && !glyphAtlas.missedThisFrame,
                    prepared: nil
                )
            }

            var storageKey = shapeKey
            if keep == .cached && glidePx == .zero {
                lock.lock()
                storageKey = layoutStorageKey(for: shapeKey, width: effectiveMaxW)
                if !emitGlyphs, countAsRebreak, let fitted = reuseMeasuredLine(storageKey, width: effectiveMaxW) {
                    lock.unlock()
                    return fitted
                }
                let moved = countAsRebreak ? takeBreakBuffer(storageKey, width: effectiveMaxW) : nil
                if var cachedBox = moved ?? layoutCache[storageKey] {
                    cachedBox.lastUsedCommit = layoutCommitSeq
                    if cachedBox.matchesDisplayWidth(effectiveMaxW) {
                        if !emitGlyphs || (cachedBox.hasGlyphs && cachedBox.shaped.glyphPlacementsAreResident(in: glyphAtlas)) {
                            lock.unlock()
                            return cachedBox
                        }
                        if let prepared = cachedBox.prepared {
                            removeLayoutSlot(storageKey)
                            let unique = isKnownUniquelyReferenced(&cachedBox)
                            lock.unlock()
                            // Measurement already retained the CTLines and their exact baseline positions.
                            // Decorations are calculated during a full paint; preserve that path when present.
                            let withGlyphs: ShapedText
                            if cachedBox.maxWidth == effectiveMaxW, prepared.decoratedRanges.isEmpty,
                               prepared.scale.significand == 1 || cachedBox.shaped.lineStrings.allSatisfy({ $0.originX == 0 }) {
                                withGlyphs = fillMeasuredGlyphs(cachedBox.shaped, prepared: prepared,
                                    rows: cachedBox.shaped.lineStrings.indices, glide: .zero, resets: glyphAtlas.resets)
                            } else {
                                withGlyphs = breakLines(prepared: prepared, maxWidth: effectiveMaxW,
                                                        emitGlyphs: true, glidePx: .zero, styleOverride: shapeKey.rasterStyle, pretty: effectivePretty)
                            }
                            let outBox = unique ? cachedBox : cachedBox.clone()
                            outBox.shaped = withGlyphs
                            outBox.hasGlyphs = true
                            lock.lock()
                            outBox.lastUsedCommit = layoutCommitSeq
                            storeLayout(outBox, for: storageKey)
                            lock.unlock()
                            return outBox
                        }
                        lock.unlock()
                    } else if let prepared = cachedBox.prepared {
                        if countAsRebreak {
                            removeLayoutSlot(storageKey)
                            let unique = moved != nil || isKnownUniquelyReferenced(&cachedBox)
                            lock.unlock()
                            let stage = FrameStageEmitter.isTextSampleActive ? FrameStageEmitter.enter(.text) : nil
                            defer { stage?.end() }
                            let reShaped = breakLines(
                                prepared: prepared,
                                maxWidth: effectiveMaxW,
                                emitGlyphs: emitGlyphs,
                                glidePx: .zero,
                                styleOverride: shapeKey.rasterStyle, pretty: effectivePretty
                            )
                            let outBox = unique ? cachedBox : cachedBox.clone()
                            outBox.maxWidth = effectiveMaxW
                            outBox.shaped = reShaped
                            outBox.hasGlyphs = emitGlyphs
                            lock.lock()
                            _rebrokenCount += 1
                            outBox.lastUsedCommit = layoutCommitSeq
                            storeLayout(outBox, for: storageKey)
                            lock.unlock()
                            return outBox
                        } else {
                            lock.unlock()
                            let probed = breakLines(
                                prepared: prepared,
                                maxWidth: effectiveMaxW,
                                emitGlyphs: emitGlyphs,
                                glidePx: .zero,
                                styleOverride: shapeKey.rasterStyle, pretty: effectivePretty
                            )
                            return TextLayoutBox(
                                shapeKey: shapeKey,
                                authText: authText,
                                spans: spans,
                                pills: pills,
                                style: style,
                                pixelScale: scale,
                                maxWidth: effectiveMaxW,
                                shaped: probed,
                                hasGlyphs: emitGlyphs && !glyphAtlas.missedThisFrame,
                                prepared: prepared
                            )
                        }
                    } else {
                        lock.unlock()
                    }
                } else {
                    lock.unlock()
                }
            }

            let cachedPrepared = lock.withLock { () -> TextPreparedShape? in
                if keep == .owned && intrinsicShapes != nil { return nil }
                if let prepared = preparedShapeCache[shapeKey.preparationKey] { return prepared }
                guard keep == .cached, glidePx == .zero, countAsRebreak,
                      let prepared = layoutCacheIdentity.takeProbe(for: shapeKey)?.prepared else { return nil }
                preparedShapeCache[shapeKey.preparationKey] = prepared
                return prepared
            }
            let stage = FrameStageEmitter.isTextSampleActive && (cachedPrepared == nil || countAsRebreak)
                ? FrameStageEmitter.enter(.text) : nil
            defer { stage?.end() }
            if let prepared = cachedPrepared {
                let shaped = breakLines(
                    prepared: prepared,
                    maxWidth: effectiveMaxW,
                    emitGlyphs: emitGlyphs,
                    glidePx: glidePx,
                    styleOverride: shapeKey.rasterStyle, pretty: effectivePretty, emitDecorations: keep == .owned
                )
                let box = TextLayoutBox(
                    shapeKey: shapeKey,
                    authText: authText,
                    spans: spans,
                    pills: pills,
                    style: style,
                    pixelScale: scale,
                    maxWidth: effectiveMaxW,
                    shaped: shaped,
                    hasGlyphs: emitGlyphs,
                    prepared: prepared
                )
                if keep == .cached && glidePx == .zero && countAsRebreak {
                    lock.lock()
                    _rebrokenCount += 1
                    box.lastUsedCommit = layoutCommitSeq
                    storeLayout(box, for: storageKey)
                    lock.unlock()
                } else if emitGlyphs && glyphAtlas.missedThisFrame {
                    box.hasGlyphs = false
                }
                return box
            }

            let prepared = prepareShape(
                authText: authText,
                spans: spans,
                pills: pills,
                style: shapeKey.rasterStyle,
                scale: scale,
                languageTag: shapeKey.languageTag,
                fixedBreakPolicy: true
            )
            let shaped = breakLines(
                prepared: prepared,
                maxWidth: effectiveMaxW,
                emitGlyphs: emitGlyphs,
                glidePx: glidePx,
                styleOverride: shapeKey.rasterStyle, pretty: effectivePretty, emitDecorations: keep == .owned
            )
            let box = TextLayoutBox(
                shapeKey: shapeKey,
                authText: authText,
                spans: spans,
                pills: pills,
                style: style,
                pixelScale: scale,
                maxWidth: effectiveMaxW,
                shaped: shaped,
                hasGlyphs: emitGlyphs,
                prepared: prepared
            )
            lock.lock()
            _shapedCount += 1
            shapeCallCounter &+= 1
            if keep == .cached {
                preparedShapeCache[shapeKey.preparationKey] = prepared
                if glidePx == .zero && countAsRebreak {
                    box.lastUsedCommit = layoutCommitSeq
                    storeLayout(box, for: storageKey)
                }
            }
            lock.unlock()
            if (keep != .cached || glidePx != .zero || !countAsRebreak) && emitGlyphs && glyphAtlas.missedThisFrame {
                box.hasGlyphs = false
            }
            return box
        }
    }

    /// `box` broken again at `maxWidth` from the shape it holds, without shaping
    /// (`line_break::rebreak` of a kept paragraph, `paragraphs.rs`); nil when it holds none.
    internal func rebreakOwned(_ box: TextLayoutBox, maxWidth: Float?, emitGlyphs: Bool, style: TextStyle? = nil) -> TextLayoutBox? {
        rebreakOwned(box, maxWidth: maxWidth, emitGlyphs: emitGlyphs, style: style, countAsRebreak: true)
    }

    internal func rebreakOwned(_ box: TextLayoutBox, maxWidth: Float?, emitGlyphs: Bool,
                               style: TextStyle? = nil, countAsRebreak: Bool) -> TextLayoutBox? {
        guard let prepared = box.prepared, box.shapeKey.usesSmoothing(smoothing) else { return nil }
        var key = box.shapeKey.layoutOnly
        if let style { key.style = style }
        let shaped = measureRuntimePhase(.text) {
            breakLines(prepared: prepared, maxWidth: maxWidth, emitGlyphs: emitGlyphs, glidePx: .zero,
                       styleOverride: key.rasterStyle, pretty: key.pretty, emitDecorations: true)
        }
        if countAsRebreak { lock.withLock { _rebrokenCount += 1 } }
        return TextLayoutBox(
            shapeKey: key,
            authText: box.authText,
            spans: key.layoutSpans,
            pills: box.pills,
            style: key.style,
            pixelScale: box.pixelScale,
            maxWidth: maxWidth,
            shaped: shaped,
            hasGlyphs: emitGlyphs && !glyphAtlas.missedThisFrame,
            prepared: prepared
        ).applyingSpanInks(box.spans, atlas: glyphAtlas)
    }

    #endif

    /// Shapes plain or rich text into lines, optional pill/inline-icon quads, and optional `GlyphAtlas` quads.
    public func shape(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        glidePx: Vec2 = .zero,
        bypassCache: Bool = false,
        pretty: Bool = false
    ) -> ShapedText {
        shapeResolved(text: text, spans: spans, pills: pills, style: style, maxWidth: maxWidth,
                      pixelScale: pixelScale, emitGlyphs: emitGlyphs, glidePx: glidePx,
                      bypassCache: bypassCache, pretty: pretty, certifiedInkOnly: false)
    }

    /// Shapes a producer-certified syntax slice. Foreground changes reuse geometry without
    /// walking the flattened runs again to discover which ones affect layout.
    public func shape(
        text: String,
        spans: CertifiedSpans,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        glidePx: Vec2 = .zero,
        bypassCache: Bool = false,
        pretty: Bool = false
    ) -> ShapedText {
        let runs = RichSpanFlattener.flatten(spans, in: text, base: style)
        return shapeResolved(text: text, spans: runs, pills: pills, style: style, maxWidth: maxWidth,
                             pixelScale: pixelScale, emitGlyphs: emitGlyphs, glidePx: glidePx,
                             bypassCache: bypassCache, pretty: pretty,
                             certifiedInkOnly: spans.isPaintOnly && !style.italic && style.family != .monospace)
    }

    private func shapeResolved(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        glidePx: Vec2 = .zero,
        bypassCache: Bool = false,
        pretty: Bool = false,
        certifiedInkOnly: Bool
    ) -> ShapedText {
        if emitGlyphs { _ = applePipeline }
        return measureRuntimePhase(.text) {
            var result = GlyphAtlas.withInitialSpanInks(spans, emitGlyphs: emitGlyphs) {
                shapeImpl(
                    text: text,
                    spans: spans,
                    pills: pills,
                    style: style,
                    maxWidth: maxWidth,
                    pixelScale: pixelScale,
                    emitGlyphs: emitGlyphs,
                    glidePx: glidePx,
                    bypassCache: bypassCache,
                    pretty: style.pretty ?? pretty,
                    certifiedInkOnly: certifiedInkOnly
                )
            }
            result.applyScopedGlyphMasks(in: glyphAtlas)
            if emitGlyphs, let paint = glyphEmission { return paint.place(result, using: self) }
            return result
        }
    }

    private static func needsElision(_ style: TextStyle, maxWidth: Float?) -> Bool {
        style.maxLines > 0 || (style.wrap == .ellipsis && (maxWidth ?? 0) > 0)
    }

    internal static let secureSnapshotMask = TextEdit.multilineSecureMask

    /// Shape only the synthetic display. Source byte offsets, rich paragraph
    /// runs and registered measuring callbacks must not affect a snapshot.
    internal func shapeSecureSnapshot(mask: String, style base: TextStyle, pixelScale: Float) -> ShapedText {
        var style = base
        style._ext = TextStyleExtRef()
        style.lineHeightMode = base.lineHeightMode
        style.byParagraphStart = nil
        style.paragraphBlocks = []
        style.spanBoxSpacers = []
        style.inlineBoxSpacers = []
        style.textIndent = 0
        style.placeholderIndent = 0
        style.wrap = .noWrap
        style.wrapAnywhere = false
        style.maxLines = 0
        style.exactLines = false
        return shapeImpl(text: mask, style: style, maxWidth: nil, pixelScale: pixelScale,
                         emitGlyphs: false, bypassCache: true, skipProvider: true)
    }

    // Exact geometry probes have already consulted the chosen provider. Keep the
    // fallback on this system's fonts even when another provider is lent later.
    internal func shapeForLineMeasurement(
        _ text: String, style: TextStyle, maxWidth: Float?
    ) -> ShapedText {
        shapeImpl(text: text, style: style, maxWidth: maxWidth, pixelScale: 1,
                  emitGlyphs: false, skipMeasurer: true)
    }

    private func shapeImpl(
        text: String,
        spans paintSpans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        glidePx: Vec2 = .zero,
        countRebreak: Bool = true,
        bypassCache requestedBypass: Bool = false,
        pretty: Bool = false,
        certifiedInkOnly: Bool = false,
        skipProvider: Bool = false,
        skipMeasurer: Bool = false
    ) -> ShapedText {
        if style.usesColumns {
            let scale = pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1
            let config = style.textColumns
            let track = maxWidth.map { $0 * scale }
            let columnWidth = ColumnLayout.breakWidth(track, config: config, scale: scale)
            let stack = shapeImpl(text: text, spans: paintSpans, pills: pills, style: style.columnStackStyle,
                                  maxWidth: columnWidth, pixelScale: scale,
                                  emitGlyphs: emitGlyphs, glidePx: glidePx, countRebreak: countRebreak,
                                  bypassCache: requestedBypass, pretty: pretty, certifiedInkOnly: certifiedInkOnly,
                                  skipProvider: skipProvider, skipMeasurer: skipMeasurer)
            let columns = ColumnLayout(layout: stack, config: config, scale: scale, maxWidth: track,
                                       maxHeight: style.columnHeight.map { $0 * scale }, maxLines: style.maxLines)
            return columns.projected()
        }
        // Scratch-only elision and fade probes must not fill the unbudgeted run caches.
        let bypassCache = requestedBypass || isPreparingLayouts
        var style = style
        if style.fontSmoothing == .systemDefault { style.fontSmoothing = smoothing }
        style = style.byteOrderNormalized
        let authText = certifiedInkOnly ? text : (paintSpans.map { $0.map(\.text).joined() } ?? text)
        if !skipProvider {
            followOnDemand()
            ensureLazyPUAFonts(authText)
        }
        if !skipProvider, !skipMeasurer, pills.isEmpty, paintSpans?.isEmpty != false,
           let shaped = customDisplayLayout(authText, style: style, maxWidth: maxWidth, pixelScale: pixelScale) {
            return shaped
        }
        if asyncSystemFonts.preparesFonts && !requestedBypass {
            prepareSystemFonts(authText, style: style, spans: paintSpans)
        }
        defer {
            if !skipProvider { requestOnDemandFonts(authText, style: style, spans: paintSpans, pills: pills) }
        }
        let spans = certifiedInkOnly ? nil : TextSpan.layoutSpans(paintSpans)
        func painted(_ shape: ShapedText) -> ShapedText {
            guard emitGlyphs, paintSpans?.contains(where: { $0.color != nil && !$0.text.isEmpty }) == true else { return shape }
            return shape.applyingSpanInks(paintSpans)
        }
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        if authText.isEmpty {
            return shapeCoreImpl(
                text: authText,
                spans: spans,
                pills: pills,
                style: style,
                maxWidth: maxWidth,
                pixelScale: scale,
                emitGlyphs: emitGlyphs,
                glidePx: glidePx,
                countRebreak: countRebreak,
                bypassCache: bypassCache,
                pretty: false
            )
        }
        syncGlobalFamiliesIfNeeded()
        let pHash = Self.hashPills(pills)
        let fEpoch = currentFontEpoch
        let lEpoch = TextLanguageRegistry.currentEpoch()
        let maxWKey = maxWidth.map(\.bitPattern)
        let scaleKey = Int((scale * 100.0).rounded())
        let needsElide = Self.needsElision(style, maxWidth: maxWidth)
        let canCacheShape = glidePx == .zero && !bypassCache
        let effectivePretty = pretty
            && !needsElide
            && maxWidth != nil
            && (maxWidth ?? 0) > 0
            && style.wrap == .wrap
            && style.align != .justified

        let sKey = canCacheShape ? ShapeKey(
            text: TextUTF8Key(authText),
            spans: spans,
            style: style,
            maxWidthBits: maxWKey,
            scaleBits: scale.bitPattern,
            pillsHash: pHash,
            fontEpoch: fEpoch,
            langEpoch: lEpoch,
            emitGlyphs: emitGlyphs,
            pretty: effectivePretty
        ) : nil

        if let sKey {
            lock.lock()
            if let idx = shapeCache.index(forKey: sKey),
               shapeCache.values[idx].pages.isEmpty || glyphAtlas.retainPages(shapeCache.values[idx].pages, since: shapeCache.values[idx].atlasResets,
                    glyphs: shapeCache.values[idx].shaped.glyphs) {
                shapeCache.values[idx].usedGeneration = layoutCommitSeq
                let shaped = shapeCache.values[idx].shaped
                if shaped.elided != nil {
                    let eKey = ElisionKey(
                        text: sKey.text,
                        spans: spans,
                        style: style,
                        maxWidthBits: maxWKey,
                        scale100: scaleKey,
                        pillsHash: pHash,
                        fontEpoch: fEpoch,
                        langEpoch: lEpoch
                    )
                    if let eIdx = elisionCache.index(forKey: eKey) {
                        elisionCache.values[eIdx].epoch = elisionEpoch
                        elisionCache.values[eIdx].generation = layoutCommitSeq
                    }
                }
                lock.unlock()
                return painted(shaped)
            }
            lock.unlock()
        }

        let res: ShapedText
        if needsElide {
            res = resolveElidedShape(
                authText: authText,
                spans: spans,
                pills: pills,
                style: style,
                maxWidth: maxWidth,
                scale: scale,
                emitGlyphs: emitGlyphs,
                pillsHash: pHash,
                maxWidthBits: maxWKey,
                scale100: scaleKey,
                fontEpoch: fEpoch,
                langEpoch: lEpoch,
                glidePx: glidePx,
                bypassCache: bypassCache
            )
        } else {
            res = shapeCoreImpl(
                text: authText,
                spans: spans,
                pills: pills,
                style: style,
                maxWidth: maxWidth,
                pixelScale: scale,
                emitGlyphs: emitGlyphs,
                glidePx: glidePx,
                countRebreak: countRebreak,
                bypassCache: bypassCache,
                pretty: effectivePretty
            )
            lock.lock()
            shapeMissCount += 1
            lock.unlock()
        }

        lock.lock()
        _shapeCount &+= 1
        if let sKey, !emitGlyphs || !glyphAtlas.missedThisFrame {
            if shapeCache.count > 2048 {
                shapeCache.removeAll(keepingCapacity: true)
            }
            shapeCache[sKey] = CachedShape(shaped: res, usedGeneration: layoutCommitSeq,
                pages: Set(res.glyphs.map(\.atlasPage)), atlasResets: glyphAtlas.resets)
        }
        lock.unlock()
        return painted(res)
    }

    private func resolveElidedShape(
        authText: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        maxWidth: Float?,
        scale: Float,
        emitGlyphs: Bool,
        pillsHash: UInt64,
        maxWidthBits: UInt32?,
        scale100: Int,
        fontEpoch: UInt64,
        langEpoch: UInt64,
        glidePx: Vec2,
        bypassCache: Bool = false
    ) -> ShapedText {
        let eKey: ElisionKey? = (maxWidth != nil && !bypassCache)
            ? ElisionKey(
                text: TextUTF8Key(authText),
                spans: spans,
                style: style,
                maxWidthBits: maxWidthBits,
                scale100: scale100,
                pillsHash: pillsHash,
                fontEpoch: fontEpoch,
                langEpoch: langEpoch
            )
            : nil

        let clampsLines = style.maxLines > 0
        var uncutStyle = style
        uncutStyle.maxLines = 0
        if clampsLines {
            if style.wrap == .noWrap || style.wrap == .ellipsis { uncutStyle.wrap = .wrap }
        } else {
            uncutStyle.wrap = .noWrap
        }
        let width = clampsLines ? maxWidth : nil

        func shape(_ text: String, spans: [TextSpan]?, pills: [PillChip], styleOverride: TextStyle, glyphs: Bool) -> ShapedText {
            #if DEBUG
            if clampsLines { BoundedElision.probes?.recordLayout(text.utf8.count) }
            #endif
            return shapeCoreImpl(text: text, spans: spans, pills: pills, style: styleOverride, maxWidth: width,
                          pixelScale: scale, emitGlyphs: glyphs, glidePx: glyphs ? glidePx : .zero,
                          bypassCache: bypassCache)
        }
        func cutShape(_ cut: TextElision, glyphs: Bool = false) -> ShapedText {
            let drawn = cut.drawnString(from: authText)
            let mappedSpans = spans.map { cut.mapSpans($0, originalLength: authText.utf8.count, drawn: drawn) }
            let mappedPills = cut.pills(pills)
            var cutStyle = uncutStyle
            if cutStyle.direction == nil, cut.marker.isEmpty, cut.tail == authText.utf8.count,
               Direction.of(drawn) == nil, let direction = Direction.of(authText) {
                cutStyle.direction = direction == .rtl ? .rtl : .ltr
            }
            cutStyle.noWrapRanges = cut.noWrapRanges(uncutStyle.noWrapRanges)
            cutStyle.spanStyles = cut.spanStyles(uncutStyle.spanStyles)
            cutStyle.spanBoxSpacers = cut.spanBoxes(uncutStyle.spanBoxSpacers)
            cutStyle.inlineBoxSpacers = cut.inlineBoxes(uncutStyle.inlineBoxSpacers, contentLength: authText.utf8.count)
            var shaped = GlyphAtlas.withElidedSpanInks(cut, emitGlyphs: glyphs) {
                shape(drawn, spans: mappedSpans, pills: mappedPills, styleOverride: cutStyle, glyphs: glyphs)
            }
            shaped.elided = cut
            shaped.wasTruncated = true
            shaped.drawnText = drawn
            return shaped
        }

        if let eKey, let cached = lock.withLock({ () -> CachedElision? in
            guard let idx = elisionCache.index(forKey: eKey) else { return nil }
            elisionCache.values[idx].epoch = elisionEpoch
            elisionCache.values[idx].generation = layoutCommitSeq
            return elisionCache.values[idx]
        }) {
            return emitGlyphs ? cutShape(cached.elision, glyphs: true) : cached.withoutGlyphs
        }

        let limit = clampsLines ? style.maxLines : 1
        let maxWPx = maxWidth.map { max(1, $0 * scale) } ?? .greatestFiniteMagnitude
        let options = style.elide == .middle ? style.middleTruncate : nil
        let endMode = style.elide == .end || options?.tailGraphemes == 0
        let lines = clampsLines ? limit : nil
        let count = authText.utf8.count
        let (full, probeEnd) = BoundedElision.probe(
            text: authText, style: style, pills: pills,
            scale: scale, width: width == nil ? nil : maxWPx, endMode: endMode
        ) { end in
            if end == count {
                return shape(authText, spans: spans, pills: pills, styleOverride: uncutStyle, glyphs: false)
            }
            return cutShape(TextElision(head: end, tail: count, ellipsis: ""))
        }
        lock.withLock { shapeMissCount += 1 }

        func displayFull() -> ShapedText {
            emitGlyphs ? shape(authText, spans: spans, pills: pills, styleOverride: uncutStyle, glyphs: true) : full
        }
        if full.elisionFits(style: style, scale: scale, maxWidth: maxWPx, lines: lines, checkAllLines: !endMode) {
            if probeEnd < count, !emitGlyphs {
                // A max-content probe can stop after proving the label is
                // wider than the intrinsic width cap. This isn't a cut.
                var sample = full
                sample.elided = nil
                sample.wasTruncated = false
                sample.drawnText = authText
                return sample
            }
            return displayFull()
        }
        let measured: ShapedText
        let elision: TextElision
        if let chosen = TextElision.search(text: authText, pills: pills, style: style, scale: scale,
                                          maxWidth: maxWPx, lines: lines, options: options,
                                          measure: { cutShape($0) }) {
            (measured, elision) = chosen
        } else if clampsLines {
            (measured, elision) = computeClamped(authText: authText, pills: pills, lines: limit, full: full,
                                                maxWPx: maxWPx, scale: scale, style: style,
                                                marker: options?.ellipsis ?? TextElision.ellipsis, probeEnd: probeEnd) {
                cutShape($0)
            }
        } else {
            return displayFull()
        }
        if let eKey { cacheElision(eKey, cut: elision, measured: measured) }
        return emitGlyphs ? cutShape(elision, glyphs: true) : measured
    }

    private func cacheElision(_ key: ElisionKey, cut: TextElision, measured: ShapedText) {
        lock.withLock {
            if let index = elisionCache.index(forKey: key), elisionCache.values[index].elision == cut {
                elisionCache.values[index].epoch = elisionEpoch
                elisionCache.values[index].generation = layoutCommitSeq
                return
            }
            let entry = CachedElision(elision: cut, withoutGlyphs: measured, generation: layoutCommitSeq,
                cost: ParagraphState.layoutCost(textBytes: measured.drawnText.utf8.count), epoch: elisionEpoch)
            if let previous = elisionCache.updateValue(entry, forKey: key) {
                elisionCost -= UInt64(previous.cost)
            }
            elisionCost += UInt64(entry.cost)
            elisionLease.sync(elisionCache, payload: elisionCost)
        }
    }

    func computeClamped(
        authText: String, pills: [PillChip], lines: Int, full: ShapedText, maxWPx: Float,
        scale: Float, style: TextStyle, marker: String, probeEnd: Int? = nil,
        measure: (TextElision) -> ShapedText
    ) -> (ShapedText, TextElision) {
        let totalLen = authText.utf8.count
        let lastIdx = min(lines, full.lineCount) - 1
        let rawStart = min(totalLen, full.lineUTF8Range(at: lastIdx).lowerBound)
        let rawEnd = (lines < full.lineCount)
            ? min(totalLen, max(rawStart, full.lineUTF8Range(at: lines).upperBound))
            : min(totalLen, probeEnd ?? totalLen)
        let start = TextElision.pillStartBefore(pills, at: rawStart)
        let end = TextElision.pillEndAfter(pills, at: rawEnd, len: totalLen)
        let utf8 = authText.utf8
        let bounds = TextElision.cutBounds(in: authText, start: start, end: end, pills: pills)
        let floor = pills.filter { $0.range.upperBound <= start }.map(\.range.upperBound).max() ?? 0
        let n = max(0, bounds.count - 1)

        func isBlank(_ g: Int) -> Bool {
            !TextElision.hasPillOverlap(pills, bounds[g], bounds[g + 1])
                && TextElision.isBlankSlice(in: authText, byteRange: bounds[g]..<bounds[g + 1])
        }

        func cut(_ k: Int) -> TextElision {
            var j = k
            while j > 0 && isBlank(j - 1) {
                j -= 1
            }
            let head: Int
            if j == 0 {
                let fIdx = utf8.index(utf8.startIndex, offsetBy: min(floor, totalLen))
                let pEnd = utf8.index(utf8.startIndex, offsetBy: min(start, totalLen))
                var slice = String(authText[fIdx..<pEnd])
                let blanks: CharacterSet = full.custom == nil ? .whitespacesAndNewlines : .whitespaces
                while let last = slice.unicodeScalars.last, blanks.contains(last) {
                    slice.unicodeScalars.removeLast()
                }
                head = floor + slice.utf8.count
            } else {
                head = bounds[j]
            }
            return TextElision(head: head, tail: totalLen, ellipsis: marker)
        }

        func fits(_ cand: ShapedText) -> Bool {
            cand.elisionFits(style: style, scale: scale, maxWidth: maxWPx, lines: lines, checkAllLines: false)
        }

        var lo = 0
        var hi = n
        var best: (Int, ShapedText, TextElision)? = nil
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            let e = cut(mid)
            let cand = measure(e)
            if fits(cand) {
                lo = mid
                best = (mid, cand, e)
            } else {
                hi = mid - 1
            }
        }
        if let best, best.0 == lo {
            return (best.1, best.2)
        }
        let finalE = cut(lo)
        let finalCand = measure(finalE)
        return (finalCand, finalE)
    }

    #if canImport(CoreText) && canImport(CoreGraphics)
    private func shapeCoreImpl(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        glidePx: Vec2 = .zero,
        countRebreak: Bool = false,
        bypassCache: Bool = false,
        pretty: Bool = false
    ) -> ShapedText {
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        let lhPt = style.resolvedLineHeight
        let authText = spans.map { $0.map(\.text).joined() } ?? text

        if authText.isEmpty {
            let emptyH = Self.specLineHeight(lineCount: 1, lineHeightPt: lhPt, scale: scale, exact: style.exactLines)
            let insets = style.blockInsetsPx(at: 0, scale: scale, rtl: style.direction == .rtl) / scale
            let emptyOriginX = style.direction == .rtl ? max(insets.x, (maxWidth ?? 0) - insets.y) : insets.x
            // An empty code block keeps its spacing above and below (`19d4ccfee`).
            let codeGapPt = style.codeVerticalGapPx(scale: scale) / scale
            var empty = ShapedText(
                size: Vec2(max(0, insets.x), emptyH + 2 * codeGapPt),
                lineCount: 1,
                lineHeight: lhPt,
                glyphs: [],
                underlines: [],
                backgrounds: [],
                lineStrings: [(0, "", codeGapPt, emptyOriginX, nil)],
                forcedDirection: style.direction,
                drawnText: "",
                lineGlyphRanges: [0..<0]
            )
            if codeGapPt > 0 {
                empty.grownLineTopsPt = [codeGapPt]
                empty.grownLineHeightsPt = [lhPt]
                empty.grownLineMetricHeightsPt = [lhPt]
            }
            return empty
        }
        recordShapeCall()

        // Later paragraphs can depend on the interface language even when
        // the first paragraph has an unambiguous script.
        let requestedLanguage = language
        if bypassCache {
            let prepared = prepareShape(authText: authText, spans: spans, pills: pills, style: style,
                                        scale: scale, languageTag: language, allowScratch: false)
            return breakLines(prepared: prepared, maxWidth: maxWidth, emitGlyphs: emitGlyphs,
                              glidePx: glidePx, styleOverride: style, pretty: pretty)
        }
        let tsKey = TypesetterKey(
            text: authText,
            spans: spans,
            pills: pills,
            style: style,
            scale: scale,
            languageTag: requestedLanguage,
            fontEpoch: currentFontEpoch
        )
        let builtPrepared: TextPreparedShape
        lock.lock()
        let hitTS = typesetterCache[tsKey]
        if let hitTS {
            hitTS.lastUsedCommit = layoutCommitSeq
            if countRebreak {
                _typesetterRebrokenCount += 1
            }
        }
        lock.unlock()

        if let hitTS {
            builtPrepared = hitTS
        } else {
            let created = prepareShape(
                authText: authText,
                spans: spans,
                pills: pills,
                style: style,
                scale: scale,
                languageTag: language
            )
            lock.lock()
            if typesetterCache.count > 1024 {
                typesetterCache.removeAll(keepingCapacity: true)
            }
            created.lastUsedCommit = layoutCommitSeq
            typesetterCache[tsKey] = created
            shapedBuildCount += 1
            lock.unlock()
            builtPrepared = created
        }

        return breakLines(
            prepared: builtPrepared,
            maxWidth: maxWidth,
            emitGlyphs: emitGlyphs,
            glidePx: glidePx,
            styleOverride: style,
            pretty: pretty
        )
    }

    // CoreText paragraph styles are immutable. A single setting is enough for every
    // paragraph when the author or inherited container supplied the writing direction.
    private struct DirectionStyle: @unchecked Sendable {
        let value: CTParagraphStyle

        init(_ direction: CTWritingDirection) {
            var direction = direction
            value = withUnsafeBytes(of: &direction) { bytes in
                var setting = CTParagraphStyleSetting(spec: .baseWritingDirection, valueSize: bytes.count,
                                                       value: bytes.baseAddress!)
                return CTParagraphStyleCreate(&setting, 1)
            }
        }
    }

    private static let leftToRightStyle = DirectionStyle(.leftToRight)
    private static let rightToLeftStyle = DirectionStyle(.rightToLeft)
    internal static func paragraphStyle(rtl: Bool) -> CTParagraphStyle {
        rtl ? rightToLeftStyle.value : leftToRightStyle.value
    }

    private func prepareShape(
        authText: String,
        spans: [TextSpan]?,
        pills: [PillChip],
        style: TextStyle,
        scale: Float,
        languageTag: String?,
        fixedBreakPolicy: Bool = false,
        allowScratch: Bool = true
    ) -> TextPreparedShape {
        return featureCache.withShapeScratch(allowScratch && !authText.isEmpty) {
            prepareAttributedShape(authText: authText, spans: spans, pills: pills, style: style, scale: scale,
                                   languageTag: languageTag, fixedBreakPolicy: fixedBreakPolicy, scratch: $0)
        }
    }

    private func prepareAttributedShape(
        authText: String, spans: [TextSpan]?, pills: [PillChip], style: TextStyle, scale: Float,
        languageTag: String?, fixedBreakPolicy: Bool, scratch: TextShapeScratch?
    ) -> TextPreparedShape {
        let style = style.byteOrderNormalized
        let lhPt = style.resolvedLineHeight
        let lhPx = lhPt * scale
        let (shapedText, markerMap, preparedPills, preparedSpacers) = Self.preparePills(
            pills,
            spanBoxes: style.spanBoxSpacers,
            inlineBoxes: style.inlineBoxSpacers,
            in: authText,
            fontSize: style.size,
            scale: scale,
            isolate: style.byParagraphStart != nil
        )

        let baseFont = resolveCTFont(style: style, pixelScale: scale)
        let baseAscentPx = CTFontGetAscent(baseFont)
        let baseDescentPx = CTFontGetDescent(baseFont)

        // Track CJK fallback coverage skip (`60ee12143`) whenever system CJK fonts are registered.
        let languages = ParagraphLanguages(authText, chosen: languageTag)
        lock.withLock { cjkFallbackState.collectCJKFallbackRequests(in: authText, languages: languages) }

        let attrStr = CFAttributedStringCreateMutable(kCFAllocatorDefault, 0)!
        CFAttributedStringReplaceString(attrStr, CFRangeMake(0, 0), shapedText as CFString)
        let fullLen = CFAttributedStringGetLength(attrStr)
        CFAttributedStringSetAttribute(attrStr, CFRangeMake(0, fullLen), kCTFontAttributeName, baseFont)
        if let langTag = languages.base {
            CFAttributedStringSetAttribute(attrStr, CFRangeMake(0, fullLen), kCTLanguageAttributeName, langTag as CFString)
        }
        for override in languages.overrides {
            let lo = markerMap.shapedU16ForSpanBoundary(override.utf16.lowerBound, isEnd: false)
            let hi = markerMap.shapedU16ForSpanBoundary(override.utf16.upperBound, isEnd: true)
            guard hi > lo, hi <= fullLen else { continue }
            let range = CFRangeMake(lo, hi - lo)
            if let tag = override.tag {
                CFAttributedStringSetAttribute(attrStr, range, kCTLanguageAttributeName, tag as CFString)
            } else {
                CFAttributedStringRemoveAttribute(attrStr, range, kCTLanguageAttributeName)
            }
        }
        let tracked = style.features.isEmpty || featureCache.resolve(style.features).tracked
        let baseSpacing = coreTextSpacingPx(for: style, base: style, scale: scale, tracked: tracked)
        var hasSpacing = baseSpacing != 0
        if hasSpacing {
            let kern = CGFloat(baseSpacing) as CFNumber
            CFAttributedStringSetAttribute(attrStr, CFRangeMake(0, fullLen), kCTKernAttributeName, kern)
        }

        if let direction = style.direction {
            CFAttributedStringSetAttribute(attrStr, CFRangeMake(0, fullLen), kCTParagraphStyleAttributeName,
                                           Self.paragraphStyle(rtl: direction == .rtl))
        } else {
            let shapedNS = shapedText as NSString
            var ends = [Int]()
            if let scratch { swap(&ends, &scratch.paragraphEnds) }
            for i in 0..<fullLen where shapedNS.character(at: i) == 0x0A { ends.append(i) }
            if fullLen > 0, ends.last != fullLen - 1 { ends.append(fullLen) }
            scratch?.paragraphEnds = ends
            var start = 0
            var previousRTL: Bool?
            for end in ends {
                let paragraph = shapedNS.substring(with: NSRange(location: start, length: end - start))
                let next = end < fullLen ? end + 1 : fullLen
                if let rtl = Self.paragraphIsRTL(paragraph, style: style, previous: &previousRTL) {
                    CFAttributedStringSetAttribute(attrStr, CFRangeMake(start, next - start), kCTParagraphStyleAttributeName,
                                                   Self.paragraphStyle(rtl: rtl))
                }
                start = next
            }
        }
        if style.isByteOrder {
            TextByteOrder.apply(to: attrStr, paragraphStyle: Self.paragraphStyle(rtl: false))
        }

        // Foreground is resolved at the logical glyph cluster after shaping.
        let pillMarkerKey = "RunePillMarker" as CFString
        var decoratedRanges: [DecoratedRange] = []
        var spanBoxes: [InlineSpanBox] = []
        // `inline_fit::mono_fits`: the smaller spaces that stand for inline code's CSS padding have
        // no box in a browser, so theirs is cut to fit the strut (never growing the line); only for
        // proportional text holding code (`mono_style` turns the strut cut off).
        let cutsCodePadding = !style.family.isMonospace && (spans?.contains(where: { $0.monospace }) ?? false)
        let hasTabs = shapedText.contains("\t")
        var spanTabInfo: [TextShapeScratch.Tab] = []
        if let scratch { swap(&spanTabInfo, &scratch.tabs) }
        defer { scratch?.tabs = spanTabInfo }
        let spanRanges = TextShapeScratch.index(spans, scratch: scratch)
        if !spanRanges.isEmpty {
            var authU16Cursor = 0
            for (_, span) in spanRanges {
                let u16Count = span.text.utf16.count
                guard u16Count > 0 else { continue }
                let sLo = markerMap.shapedU16ForSpanBoundary(authU16Cursor, isEnd: false)
                let sHi = markerMap.shapedU16ForSpanBoundary(authU16Cursor + u16Count, isEnd: true)
                let sLen = max(0, sHi - sLo)
                if sLen > 0 {
                    let range = CFRangeMake(sLo, sLen)
                    if span.weight != nil || span.italic || span.monospace || span.size != nil {
                        var subStyle = style
                        if let w = span.weight { subStyle.weight = w }
                        if span.italic { subStyle.italic = true }
                        if span.monospace {
                            if !style.family.isMonospace { subStyle.features = "" }
                            subStyle.family = .monospace
                        }
                        if let sz = span.size { subStyle.size = sz }
                        let hidden = subStyle.size <= 0
                        let subFont = hidden ? baseFont : resolveCTFont(style: subStyle, pixelScale: scale)
                        CFAttributedStringSetAttribute(attrStr, range, kCTFontAttributeName, subFont)
                        let spacing = coreTextSpacingPx(for: subStyle, base: style, scale: scale, tracked: tracked)
                        if spacing != baseSpacing {
                            CFAttributedStringSetAttribute(attrStr, range, kCTKernAttributeName, CGFloat(spacing) as CFNumber)
                            hasSpacing = true
                        }
                        if hidden {
                            let delegate = Self.makeWidthDelegate(widthPx: 0, ascentPx: 0, descentPx: 0)
                            CFAttributedStringSetAttribute(attrStr, range, kCTRunDelegateAttributeName, delegate)
                        }
                        let isCodePadding = cutsCodePadding && InlineCodeBox.isPadding(span, in: style)
                        if !hidden && (span.monospace || span.size != nil) && !isCodePadding {
                            spanBoxes.append(InlineSpanBox(
                                u16Range: sLo..<sHi,
                                ascentPx: Float(CTFontGetAscent(subFont)),
                                descentPx: Float(CTFontGetDescent(subFont)),
                                lineHeightPx: span.size.map { lhPx / style.size * $0 } ?? lhPx
                            ))
                        }
                        if hasTabs {
                            spanTabInfo.append((
                                u16Range: sLo..<sHi,
                                spacePx: hidden ? 0 : Self.spaceAdvancePx(font: subFont, letterSpacingPx: spacing),
                                isMonospace: span.monospace
                            ))
                        }
                    }
                    if span.underline || span.strikethrough || span.background != nil {
                        decoratedRanges.append(DecoratedRange(
                            u16Range: sLo..<sHi,
                            underline: span.underline,
                            strikethrough: span.strikethrough,
                            background: span.background,
                            underlineColor: span.underline ? span.underlineColor : nil,
                            monospace: span.monospace,
                            pad: span.pad
                        ))
                    }
                }
                authU16Cursor += u16Count
            }
        }
        applySpanStylesAndScriptFallbacks(attrStr, authText: authText, spans: spans, style: style, scale: scale,
                                         markerMap: markerMap, languages: languages,
                                         tracked: tracked, hasSpacing: &hasSpacing, spanRanges: spanRanges,
                                         scratch: scratch)

        // A bidi or other standalone formatting control stays invisible under tracking.
        if hasSpacing {
            var u16 = 0
            for scalar in shapedText.unicodeScalars {
                let length = scalar.utf16.count
                if RunTypography.isFormatControl(scalar) {
                    CFAttributedStringSetAttribute(attrStr, CFRangeMake(u16, length), kCTKernAttributeName,
                                                   CGFloat(0) as CFNumber)
                }
                u16 += length
            }
        }

        // Install CTRunDelegate width reservations on pill/icon placeholder scalars.
        var pillMarkerU16 = Set<Int>()
        for (pIdx, vp) in preparedPills.enumerated() {
            pillMarkerU16.insert(vp.leadShapedU16)
            let leadAscentPx: CGFloat
            let leadDescentPx: CGFloat
            if let img = vp.pill.inlineImage {
                leadAscentPx = CGFloat(max(0, img.ascent + img.rise) * scale)
                leadDescentPx = CGFloat(max(0, img.descent - img.rise) * scale)
            } else {
                leadAscentPx = baseAscentPx
                leadDescentPx = baseDescentPx
            }
            let leadDelegate = Self.makeWidthDelegate(
                widthPx: CGFloat(vp.leadWidthPt * scale),
                ascentPx: leadAscentPx,
                descentPx: leadDescentPx
            )
            let leadRange = CFRangeMake(vp.leadShapedU16, 1)
            CFAttributedStringSetAttribute(attrStr, leadRange, kCTFontAttributeName, baseFont)
            CFAttributedStringSetAttribute(attrStr, leadRange, kCTRunDelegateAttributeName, leadDelegate)
            CFAttributedStringSetAttribute(attrStr, leadRange, pillMarkerKey, (pIdx << 1) as CFNumber)
            // Replaced inline images hide their underlying authored bytes at zero width (Parley HIDDEN_SIZE).
            if vp.pill.inlineImage != nil && vp.labelShapedU16Hi > vp.labelShapedU16Lo {
                let hiddenDelegate = Self.makeWidthDelegate(widthPx: 0, ascentPx: 0, descentPx: 0)
                let hiddenRange = CFRangeMake(vp.labelShapedU16Lo, vp.labelShapedU16Hi - vp.labelShapedU16Lo)
                CFAttributedStringSetAttribute(attrStr, hiddenRange, kCTRunDelegateAttributeName, hiddenDelegate)
                for u in vp.labelShapedU16Lo..<vp.labelShapedU16Hi { pillMarkerU16.insert(u) }
            }
            if let trailU16 = vp.trailShapedU16 {
                pillMarkerU16.insert(trailU16)
                let trailDelegate = Self.makeWidthDelegate(
                    widthPx: CGFloat(vp.trailWidthPt * scale),
                    ascentPx: baseAscentPx,
                    descentPx: baseDescentPx
                )
                let trailRange = CFRangeMake(trailU16, 1)
                CFAttributedStringSetAttribute(attrStr, trailRange, kCTFontAttributeName, baseFont)
                CFAttributedStringSetAttribute(attrStr, trailRange, kCTRunDelegateAttributeName, trailDelegate)
                CFAttributedStringSetAttribute(attrStr, trailRange, pillMarkerKey, ((pIdx << 1) | 1) as CFNumber)
            }
        }

        // Install CTRunDelegate reservations on padded SpanBoxRun and InlineBoxRun spacers (`99e3b6c4a`).
        var spanBoxPaddingWidthPx: Float = 0
        for sp in preparedSpacers {
            pillMarkerU16.insert(sp.shapedU16)
            let wPx = max(0, sp.widthPt * scale)
            if sp.isSpanBoxPad { spanBoxPaddingWidthPx += wPx }
            let ascPx = sp.heightPt.map { CGFloat(max(0, $0 * scale)) } ?? baseAscentPx
            let descPx: CGFloat = sp.heightPt != nil ? 0 : baseDescentPx
            let spDelegate = Self.makeWidthDelegate(widthPx: CGFloat(wPx), ascentPx: ascPx, descentPx: descPx)
            let spRange = CFRangeMake(sp.shapedU16, 1)
            CFAttributedStringSetAttribute(attrStr, spRange, kCTFontAttributeName, baseFont)
            CFAttributedStringSetAttribute(attrStr, spRange, kCTRunDelegateAttributeName, spDelegate)
        }

        // Map sanitized UTF-8 noWrapRanges to shaped UTF-16 ranges (`27807fd84`).
        let sanitizedNoWrapUTF8 = TextNoWrap.sanitize(style.noWrapRanges, in: authText)
        let noWrapU16: [Range<Int>]
        if sanitizedNoWrapUTF8.isEmpty {
            noWrapU16 = []
        } else {
            let utf8View = authText.utf8
            var mapped: [Range<Int>] = []
            mapped.reserveCapacity(sanitizedNoWrapUTF8.count)
            for r in sanitizedNoWrapUTF8 {
                let sIdx = utf8View.index(utf8View.startIndex, offsetBy: r.lowerBound)
                let eIdx = utf8View.index(utf8View.startIndex, offsetBy: r.upperBound)
                let authLo16 = authText.utf16.distance(from: authText.startIndex, to: sIdx)
                let authHi16 = authText.utf16.distance(from: authText.startIndex, to: eIdx)
                let shapedLo = markerMap.shapedU16ForSpanBoundary(authLo16, isEnd: false)
                let shapedHi = markerMap.shapedU16ForSpanBoundary(authHi16, isEnd: true)
                if shapedLo < shapedHi {
                    mapped.append(shapedLo..<shapedHi)
                }
            }
            noWrapU16 = mapped
        }

        // Install CTRunDelegate tab width reservations preserving 1:1 string indices (`text/tests.rs:89`).
        if hasTabs {
            let baseSpacePx = Self.spaceAdvancePx(font: baseFont, letterSpacingPx: baseSpacing)
            let typography = RunTypography(text: authText, spans: spans, style: style, tracked: tracked)
            var u16Pos = 0, authByte = 0
            var monoCol = 0
            for cluster in shapedText {
                let activeSpan = spanTabInfo.first(where: { $0.u16Range.contains(u16Pos) })
                let family = typography.at(authByte)?.spanFamily
                let isMono = family?.isMono ?? (style.family.isMonospace || activeSpan?.isMonospace == true)
                if !isMono { monoCol = 0 }
                if cluster.isNewline {
                    monoCol = 0
                } else if cluster == "\t" {
                    var spacePx = activeSpan?.spacePx ?? baseSpacePx
                    if let family {
                        var sub = style
                        sub.family = family.fontFamily
                        let font = resolveCTFont(style: sub, pixelScale: scale)
                        let spacing = coreTextSpacingPx(for: sub, base: style, scale: scale, tracked: tracked,
                            override: typography.at(authByte)?.spanLetterSpacing)
                        spacePx = Self.spaceAdvancePx(font: font, letterSpacingPx: spacing)
                    }
                    let tabWidthPx: CGFloat
                    if isMono {
                        let cols = style.monoTabColumns - (monoCol % style.monoTabColumns)
                        tabWidthPx = CGFloat(cols) * spacePx
                        monoCol += cols
                    } else {
                        tabWidthPx = spacePx
                    }
                    let tabDelegate = Self.makeWidthDelegate(
                        widthPx: tabWidthPx,
                        ascentPx: baseAscentPx,
                        descentPx: baseDescentPx
                    )
                    let tabRange = CFRangeMake(u16Pos, 1)
                    CFAttributedStringReplaceString(attrStr, tabRange, "\u{FFFC}" as CFString)
                    CFAttributedStringSetAttribute(attrStr, tabRange, kCTRunDelegateAttributeName, tabDelegate)
                } else if isMono && !pillMarkerU16.contains(u16Pos) {
                    monoCol += MonoCells.tabColumns(cluster)
                }
                if !pillMarkerU16.contains(u16Pos) { authByte += cluster.utf8.count }
                u16Pos += cluster.utf16.count
            }
        }
        CoreTextCellLayout.apply(attrStr, text: authText, spans: spans, style: style, scale: scale,
                                 markers: markerMap, system: self)

        // A keyed no-wrap layout retains its break policy. Its one visual line can be shaped
        // directly, including fallback fonts, bidi, clusters, tabs and inline delegates. The
        // typesetter cache also serves callers that change wrap policy and need arbitrary breaks.
        let lineSource: TextPreparedShape.LineSource
        if fixedBreakPolicy, style.wrap == .noWrap, !shapedText.utf8.contains(0x0A) {
            lineSource = .singleLine(CTLineCreateWithAttributedString(attrStr))
        } else {
            lineSource = .typesetter(CTTypesetterCreateWithAttributedString(attrStr))
        }
        return TextPreparedShape(
            authText: authText,
            shapedText: shapedText,
            style: style,
            scale: scale,
            lhPt: lhPt,
            lhPx: lhPx,
            markerMap: markerMap,
            preparedPills: preparedPills,
            decoratedRanges: decoratedRanges,
            baseFont: baseFont,
            baseAscentPx: baseAscentPx,
            baseDescentPx: baseDescentPx,
            attrStr: attrStr,
            hasRunDelegates: hasTabs || !preparedPills.isEmpty || !preparedSpacers.isEmpty,
            lineSource: lineSource,
            spanBoxes: spanBoxes,
            noWrapU16: noWrapU16,
            spanBoxPaddingWidthPx: spanBoxPaddingWidthPx
        )
    }

    private func breakLines(
        prepared: TextPreparedShape,
        maxWidth: Float?,
        emitGlyphs: Bool,
        glidePx: Vec2,
        styleOverride: TextStyle? = nil,
        pretty: Bool = false,
        emitDecorations: Bool = false
    ) -> ShapedText {
        let authText = prepared.authText
        let shapedText = prepared.shapedText
        let style = (styleOverride ?? prepared.style).byteOrderNormalized
        let scale = prepared.scale
        let lhPt = style.resolvedLineHeight
        let lhPx = lhPt * scale
        var markerMap = prepared.markerMap
        let preparedPills = prepared.preparedPills
        let decoratedRanges = prepared.decoratedRanges
        let noWrapU16 = prepared.noWrapU16
        let baseFont = prepared.baseFont
        let baseAscentPx = prepared.baseAscentPx
        let baseDescentPx = prepared.baseDescentPx
        let attrStr = prepared.attrStr
        let pillMarkerKey = "RunePillMarker" as CFString
        let shapedNS = shapedText as NSString
        let fullLen = CFAttributedStringGetLength(attrStr)

        struct VisualLine {
            var ctLine: CTLine
            var authUTF8Start: Int
            var authU16Start: Int
            var authU16End: Int
            var u16Start: Int
            var u16End: Int
            var authSubstr: String
            var widthPx: Float
            var trailingWsPx: Float
            var isRTL: Bool
            var isParaLast: Bool
            var insetsPx: SIMD2<Float>
            var strIndexBase: Int = 0
            var fittingWidthPx: Float? = nil
        }
        var visualLines: [VisualLine] = []
        var anyTruncated = false
        // Inline boxes (pill chips' lead/trail placeholders, bare icons) for pretty wrapping (`#933`).
        var pillBoxU16: Set<Int> = []
        for vp in preparedPills {
            pillBoxU16.insert(vp.leadShapedU16)
            if let t = vp.trailShapedU16 { pillBoxU16.insert(t) }
        }
        var paragraph = 0
        var u16Start = 0
        var authUTF8Cursor = 0
        let authNS = authText as NSString
        var previousLineParaRTL: Bool? = nil
        let totalFit = TotalFit.eligible(authText, style: style)

        func authoredSlice(fromAuthU16 a0: Int, toAuthU16 a1: Int) -> String {
            guard a1 > a0, a1 <= authNS.length else { return "" }
            return authNS.substring(with: NSRange(location: a0, length: a1 - a0))
        }

        while u16Start < fullLen {
            var hardEnd = fullLen
            if case .typesetter = prepared.lineSource {
                for i in u16Start..<fullLen where shapedNS.character(at: i) == 0x0A {
                    hardEnd = i
                    break
                }
            }
            let paraIsRTL: Bool
            if let direction = style.direction {
                paraIsRTL = direction == .rtl
            } else {
                let text = shapedNS.substring(with: NSRange(location: u16Start, length: hardEnd - u16Start))
                paraIsRTL = Self.paragraphIsRTL(text, style: style, previous: &previousLineParaRTL) ?? false
            }
            let insets = style.blockInsetsPx(at: paragraph, scale: scale, rtl: paraIsRTL)
            let availableWidthPx = maxWidth.map { max(1, $0 * scale - insets.x - insets.y) }
            let lineRule = style.layoutOfLine(paragraph)
            let effectiveWrapWidthPx = style.wrap == .wrap && !lineRule.nowrap ? availableWidthPx.map { CGFloat($0) } : nil
            let continuationDelta = style.lineIndentPx(paragraph, continuation: true, scale: scale)
                - style.lineIndentPx(paragraph, continuation: false, scale: scale)
            // Continuation-line hanging indent (`indent::resolve_hanging`, `c49e2103e`): measured once
            // the paragraph wraps, then every line after its first is indented by it.
            var paraHangPx: Float? = nil
            func continuationHangPx(_ ts: CTTypesetter) -> Float {
                if let cached = paraHangPx { return cached }
                let px = HangingIndentLayout.paragraphPx(style.hangingIndent, typesetter: ts, text: shapedNS, start: u16Start, end: hardEnd, scale: scale)
                paraHangPx = px
                return px
            }

            let segStart = u16Start
            if segStart == hardEnd {
                let emptyAttr = CFAttributedStringCreate(kCFAllocatorDefault, "" as CFString, [kCTFontAttributeName: baseFont] as CFDictionary)!
                let ctLine = CTLineCreateWithAttributedString(emptyAttr)
                let a0 = markerMap.authU16(forShapedU16: segStart)
                visualLines.append(VisualLine(
                    ctLine: ctLine,
                    authUTF8Start: authUTF8Cursor,
                    authU16Start: a0,
                    authU16End: a0,
                    u16Start: segStart,
                    u16End: segStart,
                    authSubstr: "",
                    widthPx: 0,
                    trailingWsPx: 0,
                    isRTL: paraIsRTL,
                    isParaLast: true,
                    insetsPx: insets
                ))
            } else {
                // kitc's break loop (wrapAnywhere via `CTTypesetterSuggestLineBreak` + surrogate-pair fix;
                // a break landing mid-word extends to the next break opportunity) run per line at
                // `lineCaps[line]` when the pretty pass (`#882`) narrows a line, else at the wrap width.
                func breakParagraph(lineCaps: [Int: CGFloat]?) -> [(ctLine: CTLine, segStart: Int, count: Int, isParaLast: Bool, wPx: Float, twPx: Float, fittingWidthPx: Float, emergency: Bool)] {
                    let typesetter: CTTypesetter
                    switch prepared.lineSource {
                    case .singleLine(let line):
                        let width = Float(CTLineGetTypographicBounds(line, nil, nil, nil))
                        let trailing = Float(CTLineGetTrailingWhitespaceWidth(line))
                        return [(line, 0, fullLen, true, width, trailing, width, false)]
                    case .typesetter(let breaker):
                        typesetter = breaker
                    }
                    var cursor = u16Start
                    var out: [(ctLine: CTLine, segStart: Int, count: Int, isParaLast: Bool, wPx: Float, twPx: Float, fittingWidthPx: Float, emergency: Bool)] = []
                    var lineIdxInPara = 0
                    var fitted: [TotalFit.Fragment]?
                    if totalFit, !lineRule.nowrap, let availableWidthPx {
                        let paragraph = shapedNS.substring(with: NSRange(location: cursor, length: hardEnd - cursor))
                        let all = CTTypesetterCreateLine(typesetter, CFRangeMake(cursor, hardEnd - cursor))
                        let hang = style.hangingIndent.isNone ? 0 : continuationHangPx(typesetter)
                        let rest = max(1, availableWidthPx - continuationDelta - hang)
                        fitted = TotalFit.lines(paragraph, width: availableWidthPx, continuationWidth: rest,
                                                style: style, rtl: paraIsRTL, base: cursor, utf16: true,
                                                protected: noWrapU16, documentEligible: totalFit) { _, lo, hi in
                            Float(CTLineGetOffsetForStringIndex(all, hi, nil) - CTLineGetOffsetForStringIndex(all, lo, nil))
                        }
                    }
                    while cursor < hardEnd {
                        var count: CFIndex
                        var emergency = false
                        var hangingStart: Int?
                        let extraHang = (lineIdxInPara > 0 && !style.hangingIndent.isNone) ? continuationHangPx(typesetter) : 0
                        let hangPx: Float = lineIdxInPara > 0 ? continuationDelta + extraHang : 0
                        let lineBoxWidth = max(1, (maxWidth ?? 0) * scale - insets.x - insets.y - hangPx)
                        let fitLine = fitted?[lineIdxInPara]
                        if let fitLine {
                            count = fitLine.end - cursor
                        } else if let wrapW = effectiveWrapWidthPx {
                            let targetW = lineCaps?[lineIdxInPara] ?? (hangPx != 0 ? CGFloat(lineBoxWidth) : wrapW)
                            let raw = CTTypesetterSuggestLineBreak(typesetter, cursor, Double(targetW))
                            let adjusted = cursor + raw >= hardEnd ? raw : PrettyLineBreaker.adjustedBreak(
                                shapedNS, paragraphStart: u16Start, cursor: cursor, hardEnd: hardEnd,
                                suggested: raw, fitting: CTTypesetterSuggestClusterBreak(typesetter, cursor, Double(targetW)),
                                protected: noWrapU16)
                            let suggested = style.wrapAnywhere ? adjusted :
                                Self.keepUnbrokenWordIntact(adjusted, segStart: cursor, hardEnd: hardEnd, in: shapedNS)
                            count = min(max(1, suggested), hardEnd - cursor)
                            if style.wrapAnywhere {
                                let endIdx = cursor + count
                                if endIdx < hardEnd && CFStringIsSurrogateHighCharacter(shapedNS.character(at: endIdx - 1)) {
                                    count += 1
                                }
                                // A word broken inside to fit: Parley's `BreakReason::Emergency` (`#933`).
                                emergency = cursor + count < hardEnd
                                    && !Self.isLineBreakOpportunity(at: cursor + count, in: shapedNS, start: cursor, end: hardEnd)
                            } else if cursor + count < hardEnd {
                                let b = cursor + count
                                if !Self.isLineBreakOpportunity(at: b, in: shapedNS, start: cursor, end: hardEnd) {
                                    var end = b
                                    while end < hardEnd && !Self.isLineBreakOpportunity(at: end, in: shapedNS, start: cursor, end: hardEnd) {
                                        end += 1
                                    }
                                    while end < hardEnd && (shapedNS.character(at: end) == 0x20 || shapedNS.character(at: end) == 0x09) {
                                        end += 1
                                    }
                                    count = max(1, end - cursor)
                                }
                                // Spaces hang on the preceding line even when its first word overflows.
                                // Keep their authored range for selection and hit testing.
                                let wordEnd = count
                                while cursor + count < hardEnd {
                                    let next = shapedNS.character(at: cursor + count)
                                    guard next == 0x20 || next == 0x09 else { break }
                                    count += 1
                                }
                                if count > wordEnd { hangingStart = wordEnd }
                            }
                            // Keep pill chips and bare inline icons attached to their label/word when they fit on a line.
                            let tentativeEnd = cursor + count
                            if !preparedPills.isEmpty {
                                // Binary-search the first pill whose full span ends past `cursor` (`7ab84d67d`).
                                var pLo = 0
                                var pHi = preparedPills.count
                                while pLo < pHi {
                                    let mid = pLo + (pHi - pLo) / 2
                                    let p = preparedPills[mid]
                                    let pHiU16 = (p.trailShapedU16 ?? max(p.labelShapedU16Hi - 1, p.leadShapedU16)) + 1
                                    if pHiU16 <= cursor {
                                        pLo = mid + 1
                                    } else {
                                        pHi = mid
                                    }
                                }
                                for idx in pLo..<preparedPills.count {
                                    let vp = preparedPills[idx]
                                    let fullLo = vp.leadShapedU16
                                    if fullLo > tentativeEnd { break }
                                    let fullHi = (vp.trailShapedU16 ?? max(vp.labelShapedU16Hi - 1, vp.leadShapedU16)) + 1
                                    guard tentativeEnd < fullHi, fullLo >= cursor else { continue }
                                    var label = vp.labelShapedU16Lo
                                    while label < vp.labelShapedU16Hi, let scalar = UnicodeScalar(shapedNS.character(at: label)),
                                          scalar.properties.isDefaultIgnorableCodePoint {
                                        label += 1
                                    }
                                    if tentativeEnd > label && vp.pill.isBare { continue }
                                    var lead = fullLo
                                    while lead > cursor {
                                        let c = shapedNS.character(at: lead - 1)
                                        if c == 0xfffc || UnicodeScalar(c)?.properties.isWhitespace == true { break }
                                        lead -= 1
                                    }
                                    if lead > cursor {
                                        count = lead - cursor
                                    } else if tentativeEnd <= label, label < hardEnd {
                                        let first = shapedNS.rangeOfComposedCharacterSequence(at: label)
                                        count = min(hardEnd, NSMaxRange(first)) - cursor
                                    }
                                    break
                                }
                            }
                            // Suppress every soft and emergency line break strictly inside any noWrapRange (`27807fd84`).
                            if !noWrapU16.isEmpty && cursor + count < hardEnd {
                                @inline(__always)
                                func isBreakSpace(_ c: unichar) -> Bool {
                                    c == 0x20 || c == 0x09 || c == 0x3000
                                }
                                @inline(__always)
                                func isBreakAfterChar(_ c: unichar) -> Bool {
                                    c == 0x20 || c == 0x09 || c == 0x0C || c == 0x00AD || c == 0x200B
                                        || (0x2000...0x200A).contains(c) || c == 0x3000
                                        || c == 0x002D || c == 0x002F || (0x2010...0x2014).contains(c)
                                }
                                @inline(__always)
                                func isCJKOrObject(_ c: unichar) -> Bool {
                                    (0x2E80...0x9FFF).contains(c) || (0xAC00...0xD7AF).contains(c)
                                        || (0xF900...0xFAFF).contains(c) || (0x3040...0x30FF).contains(c)
                                        || (0xD800...0xDFFF).contains(c) || c == 0xFFFC
                                }
                                func isValidNormalBreak(_ pos: Int) -> Bool {
                                    guard pos > cursor && pos < hardEnd else { return false }
                                    let prev = shapedNS.character(at: pos - 1)
                                    let next = shapedNS.character(at: pos)
                                    if (0xD800...0xDBFF).contains(prev) && (0xDC00...0xDFFF).contains(next) { return false }
                                    if isBreakSpace(next) { return false }
                                    if let forced = PrettyLineBreaker.pairBreak(shapedNS, at: pos, start: u16Start) {
                                        return forced
                                    }
                                    return isBreakAfterChar(prev) || isCJKOrObject(prev) || isCJKOrObject(next)
                                }
                                var b = cursor + count
                                if let r = TextNoWrap.enclosingRange(at: b, in: noWrapU16) {
                                    // First attempt to move the break back before the no-wrap range.
                                    var pulled = r.lowerBound
                                    while pulled > cursor {
                                        if let enc = TextNoWrap.enclosingRange(at: pulled, in: noWrapU16) {
                                            pulled = enc.lowerBound
                                            continue
                                        }
                                        if style.wrapAnywhere {
                                            if pulled < hardEnd && CFStringIsSurrogateHighCharacter(shapedNS.character(at: pulled - 1)) {
                                                pulled -= 1
                                                continue
                                            }
                                            break
                                        } else if isValidNormalBreak(pulled) {
                                            break
                                        }
                                        pulled -= 1
                                    }
                                    if pulled > cursor {
                                        b = pulled
                                    } else {
                                        // Cannot break before `r`; extend past `r.upperBound` to the next allowed break.
                                        b = min(r.upperBound, hardEnd)
                                        while b < hardEnd {
                                            if let enc = TextNoWrap.enclosingRange(at: b, in: noWrapU16) {
                                                b = min(enc.upperBound, hardEnd)
                                                continue
                                            }
                                            if style.wrapAnywhere {
                                                if CFStringIsSurrogateHighCharacter(shapedNS.character(at: b - 1)) {
                                                    b += 1
                                                    continue
                                                }
                                                break
                                            } else if isValidNormalBreak(b) {
                                                break
                                            }
                                            b += 1
                                        }
                                    }
                                    count = max(1, b - cursor)
                                    hangingStart = nil
                                    if style.wrapAnywhere {
                                        emergency = cursor + count < hardEnd
                                            && !Self.isLineBreakOpportunity(at: cursor + count, in: shapedNS, start: cursor, end: hardEnd)
                                    }
                                }
                            }
                            count = max(1, count)
                        } else {
                            count = hardEnd - cursor
                        }
                        let isParaLast = (cursor + count >= hardEnd)
                        let cfRange = CFRangeMake(cursor, count)
                        var ctLine = CTTypesetterCreateLine(typesetter, cfRange)
                        if style.wrap == .ellipsis, let availableWidthPx {
                            let maxWPx = Double(availableWidthPx)
                            let rawW = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
                            if rawW > maxWPx + 0.5 {
                                let ellipAttr = CFAttributedStringCreate(
                                    kCFAllocatorDefault,
                                    "…" as CFString,
                                    [kCTFontAttributeName: baseFont] as CFDictionary
                                )!
                                let token = CTLineCreateWithAttributedString(ellipAttr)
                                let truncType: CTLineTruncationType = switch style.elide {
                                case .end: .end
                                case .middle: .middle
                                case .head: .start
                                }
                                if let truncated = CTLineCreateTruncatedLine(ctLine, maxWPx, truncType, token) {
                                    ctLine = truncated
                                } else {
                                    ctLine = token
                                }
                                anyTruncated = true
                            }
                        } else if style.align == .justified && (!isParaLast || (fitLine?.spacing ?? 0) < 0) && style.wrap == .wrap, availableWidthPx != nil {
                            var trimmed = count
                            while trimmed > 1 {
                                let ch = shapedNS.character(at: cursor + trimmed - 1)
                                if ch == 0x20 || ch == 0x09 {
                                    trimmed -= 1
                                } else {
                                    break
                                }
                            }
                            let baseLine = trimmed < count ? CTTypesetterCreateLine(typesetter, CFRangeMake(cursor, trimmed)) : ctLine
                            let targetWPx = Double(fitLine?.setWidth ?? lineBoxWidth)
                            if let jLine = CTLineCreateJustifiedLine(baseLine, 1.0, targetWPx) {
                                ctLine = jLine
                            }
                        }
                        let wPx = Float(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                        let twPx = Float(CTLineGetTrailingWhitespaceWidth(ctLine))
                        var fittingWidthPx = wPx
                        if let hangingStart, hangingStart < count {
                            // Keep the overflowing word's measured advance, including nonbreaking
                            // spaces within it. The full CTLine still supplies every caret and glyph.
                            let word = CTTypesetterCreateLine(typesetter, CFRangeMake(cursor, hangingStart))
                            let wordWidthPx = Float(CTLineGetTypographicBounds(word, nil, nil, nil))
                            let available = isParaLast ? max(0, (maxWidth ?? 0) * scale - insets.x - insets.y - hangPx) : 0
                            fittingWidthPx = max(wordWidthPx, min(wPx, available))
                        }
                        out.append((ctLine, cursor, count, isParaLast, wPx, twPx, fittingWidthPx, emergency))
                        cursor += count
                        lineIdxInPara += 1
                    }
                    return out
                }

                var paraLines = breakParagraph(lineCaps: nil)
                // `#933`: pills and `wrapAnywhere` text wrap prettily too (`line_break::break_new`
                // breaks once with the pills' adjustments, scores, then breaks again with the caps
                // first and the pills' adjustments after them).
                if pretty, style.paragraphBlocks.allSatisfy({ $0 == .paragraph }), style.lineLayouts.isEmpty,
                   let wrapW = effectiveWrapWidthPx,
                   style.wrap == .wrap,
                   style.align != .justified,
                   style.maxLines == 0,
                   style.elide == .end,
                   !style.family.isMonospace,
                   !paraIsRTL,
                   paraLines.count >= 2 {
                    let greedyInfos: [PrettyLineBreaker.GreedyLineInfo] = paraLines.map { entry in
                        let runs = CTLineGetGlyphRuns(entry.ctLine) as? [CTRun] ?? []
                        let hasRTL = runs.contains { CTRunGetStatus($0).contains(.rightToLeft) }
                        return PrettyLineBreaker.GreedyLineInfo(
                            u16Start: entry.segStart,
                            u16End: entry.segStart + entry.count,
                            widthPx: entry.wPx,
                            trailingWsPx: entry.twPx,
                            hasRTLRun: hasRTL,
                            ctLine: entry.ctLine,
                            strIndexBase: 0,
                            isEmergency: entry.emergency
                        )
                    }
                    let first = style.lineIndentPx(paragraph, continuation: false, scale: scale)
                    if let caps = PrettyLineBreaker.prettyLineCaps(
                        lines: greedyInfos,
                        in: shapedNS,
                        fontSizePt: style.size,
                        scale: scale,
                        maxWidthPx: Float(wrapW) + first,
                        firstIndentPx: first, continuationIndentPx: first + continuationDelta + (paraHangPx ?? 0),
                        boxU16: pillBoxU16,
                        noWrapU16: noWrapU16
                    ) {
                        let rebroken = breakParagraph(lineCaps: caps)
                        if rebroken.count == paraLines.count {
                            paraLines = rebroken
                        }
                    }
                }

                for (lineInPara, entry) in paraLines.enumerated() {
                    let a0 = markerMap.authU16(forShapedU16: entry.segStart)
                    let a1 = markerMap.authU16(forShapedU16: entry.segStart + entry.count)
                    let sub = authoredSlice(fromAuthU16: a0, toAuthU16: a1)
                    // A hanging continuation line starts inside its inline-start edge (`c49e2103e`).
                    let hang = lineInPara > 0 ? continuationDelta + (paraHangPx ?? 0) : 0
                    let lineInsets = hang != 0 ? (paraIsRTL ? SIMD2(insets.x, insets.y + hang) : SIMD2(insets.x + hang, insets.y)) : insets
                    visualLines.append(VisualLine(
                        ctLine: entry.ctLine,
                        authUTF8Start: authUTF8Cursor,
                        authU16Start: a0,
                        authU16End: a1,
                        u16Start: entry.segStart,
                        u16End: entry.segStart + entry.count,
                        authSubstr: sub,
                        widthPx: entry.wPx,
                        trailingWsPx: entry.twPx,
                        isRTL: paraIsRTL,
                        isParaLast: entry.isParaLast,
                        insetsPx: lineInsets,
                        fittingWidthPx: entry.fittingWidthPx
                    ))
                    authUTF8Cursor += sub.utf8.count
                }
            }
            if hardEnd < fullLen && shapedNS.character(at: hardEnd) == 0x0A {
                paragraph += 1
                authUTF8Cursor += 1
                u16Start = hardEnd + 1
                if u16Start == fullLen {
                    let emptyAttr = CFAttributedStringCreate(kCFAllocatorDefault, "" as CFString, [kCTFontAttributeName: baseFont] as CFDictionary)!
                    let ctLine = CTLineCreateWithAttributedString(emptyAttr)
                    let a0 = markerMap.authU16(forShapedU16: u16Start)
                    visualLines.append(VisualLine(
                        ctLine: ctLine,
                        authUTF8Start: authUTF8Cursor,
                        authU16Start: a0,
                        authU16End: a0,
                        u16Start: u16Start,
                        u16End: u16Start,
                        authSubstr: "",
                        widthPx: 0,
                        trailingWsPx: 0,
                        isRTL: style.direction == .rtl,
                        isParaLast: true,
                        insetsPx: style.blockInsetsPx(at: paragraph, scale: scale, rtl: style.direction == .rtl)
                    ))
                }
            } else {
                u16Start = hardEnd
            }
        }

        var maxLineWidthPx: Float = 0
        var measuredWidthPx: Float = 0
        for line in visualLines {
            maxLineWidthPx = max(maxLineWidthPx, line.insetsPx.x + line.widthPx)
            measuredWidthPx = max(measuredWidthPx, line.insetsPx.x + (line.fittingWidthPx ?? line.widthPx))
        }
        let containerWidthPx = maxWidth.map { max(maxLineWidthPx, $0 * scale) } ?? maxLineWidthPx
        let ascentPx = Float(baseAscentPx)
        let descentPx = Float(baseDescentPx)

        // Inline code grows its line as Blink's does (`#983`, `inline_fit.rs`): each line's code
        // boxes past the strut's push its baseline down and the next lines with it.
        let spanBoxes = prepared.spanBoxes
        var lineGrowthPx: [(over: Float, under: Float)] = []
        var grownBoxes: [InlineCodeBox.LineBox] = []
        var grownLineHeightsPx: [Float] = []
        var grownExtraPx: Float = 0
        let strutParleyOverPx = InlineCodeBox.quantizedBox(ascentPx: ascentPx, descentPx: descentPx, lineHeightPx: lhPx).over
        let typography = RunTypography(text: authText, spans: nil, style: style)
        let byteAtUTF16 = emitGlyphs || typography.adjustsHeight ? authoredByteOffsets(prepared) : []
        var runBaselines: [RunBaseline] = []
        if typography.adjustsHeight {
            func authoredByte(_ index: Int) -> Int {
                let u16 = max(0, markerMap.authU16(forShapedU16: index))
                return byteAtUTF16.isEmpty ? min(u16, authText.utf8.count) : byteAtUTF16[min(u16, byteAtUTF16.count - 1)]
            }
            for item in visualLines {
                var metrics = LineTypography(style: style, scale: scale)
                for run in CTLineGetGlyphRuns(item.ctLine) as? [CTRun] ?? [] {
                    let r = CTRunGetStringRange(run)
                    let lo = max(item.u16Start, r.location + item.strIndexBase)
                    let hi = min(item.u16End, r.location + r.length + item.strIndexBase)
                    guard hi > lo else { continue }
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    guard attrs[kCTRunDelegateAttributeName] == nil,
                          let rawFont = attrs[kCTFontAttributeName] else { continue }
                    let font = rawFont as! CTFont
                    let from = authoredByte(lo), to = authoredByte(hi)
                    guard from < to else { continue }
                    let box = spanBoxes.first { $0.u16Range.contains(lo) }
                    metrics.add(range: from..<to,
                        ascent: Float(CTFontGetAscent(font)), descent: Float(CTFontGetDescent(font)),
                        relativePx: box?.lineHeightPx, overrides: typography)
                }
                let placement = metrics.place(strutOver: strutParleyOverPx)
                lineGrowthPx.append(placement.growth)
                runBaselines.append(contentsOf: placement.baselines)
            }
            if lineGrowthPx.contains(where: { $0.over != 0 || $0.under != 0 }) {
                let boxes = InlineCodeBox.lineBoxes(growth: lineGrowthPx, lineHeightPx: lhPx)
                grownBoxes = boxes.lines
                grownExtraPx = boxes.heightPx - Float(visualLines.count) * lhPx
                grownLineHeightsPx = boxes.lines.map { $0.heightPx }
            }
        } else if !spanBoxes.isEmpty {
            var anyGrown = false
            lineGrowthPx.reserveCapacity(visualLines.count)
            for item in visualLines {
                let code = spanBoxes.compactMap { b -> (ascentPx: Float, descentPx: Float, lineHeightPx: Float)? in
                    (b.u16Range.lowerBound < item.u16End && item.u16Start < b.u16Range.upperBound)
                        ? (b.ascentPx, b.descentPx, b.lineHeightPx) : nil
                }
                let g = InlineCodeBox.lineGrowth(strut: (ascentPx, descentPx), code: code, lineHeightPx: lhPx)
                if g.over > 0 || g.under > 0 { anyGrown = true }
                lineGrowthPx.append(g)
            }
            if anyGrown {
                // Parley's quantized line boxes: tops at the running `line_y` rounded, bottoms
                // `(baseline + under).round()`, the layout as tall as the unrounded line heights.
                let boxes = InlineCodeBox.lineBoxes(growth: lineGrowthPx, lineHeightPx: lhPx)
                grownBoxes = boxes.lines
                grownExtraPx = boxes.heightPx - Float(visualLines.count) * lhPx
                grownLineHeightsPx = boxes.lines.map(\.heightPx)
            } else {
                lineGrowthPx = []
            }
        }
        if !visualLines.isEmpty, preparedPills.contains(where: { $0.pill.inlineImage != nil }) {
            if lineGrowthPx.isEmpty {
                lineGrowthPx = Array(repeating: (over: 0, under: 0), count: visualLines.count)
            }
            for prepared in preparedPills {
                guard let image = prepared.pill.inlineImage else { continue }
                let at = prepared.labelShapedU16Lo
                let i = partitionPoint(visualLines) { $0.u16End <= at }
                guard i < visualLines.count && visualLines[i].u16Start <= at else { continue }
                InlineIconLayout.includeInlineHeight(image, scale: scale, baselinePx: strutParleyOverPx,
                    lineHeightPx: lhPx, growth: &lineGrowthPx[i])
            }
            if lineGrowthPx.contains(where: { $0.over > 0 || $0.under > 0 }) {
                let boxes = InlineCodeBox.lineBoxes(growth: lineGrowthPx, lineHeightPx: lhPx)
                grownBoxes = boxes.lines
                grownExtraPx = boxes.heightPx - Float(visualLines.count) * lhPx
                grownLineHeightsPx = boxes.lines.map { $0.heightPx }
            }
        }
        // `Block.code` outer spacing and inner vertical padding (`paragraphs/layout.rs` `code_vgap`,
        // `19d4ccfee`): the lines of each code run move down past the gap before it.
        let codeGapPx = style.codeVerticalGapPx(scale: scale)
        if codeGapPx > 0, !visualLines.isEmpty {
            if grownBoxes.isEmpty {
                grownBoxes = CodeBlockLayout.uniformBoxes(count: visualLines.count, lineHeightPx: lhPx)
                grownLineHeightsPx = Array(repeating: lhPx, count: visualLines.count)
            }
            let paras = CodeBlockLayout.paragraphIndices(lineU16Starts: visualLines.map(\.u16Start), in: shapedNS)
            grownExtraPx += CodeBlockLayout.applyVerticalGaps(&grownBoxes, paragraphs: paras, blocks: style.paragraphBlocks, gapPx: codeGapPx)
        }

        // CoreText clusters use UTF-16 indices in the string containing pill markers.
        // Carry authored bytes to paint so bidi runs and ligatures take their mark's ink.
        let baselineU16: [RunBaseline]
        if runBaselines.isEmpty || decoratedRanges.isEmpty {
            baselineU16 = []
        } else {
            let keys = Array(Set(runBaselines.flatMap { [$0.range.lowerBound, $0.range.upperBound] })).sorted()
            let offsets = ShapeStyles.utf16Offsets(of: keys, in: authText)
            baselineU16 = runBaselines.compactMap { run -> RunBaseline? in
                guard let start = offsets[run.range.lowerBound], let end = offsets[run.range.upperBound] else { return nil }
                let lo = markerMap.shapedU16ForSpanBoundary(start, isEnd: false)
                let hi = markerMap.shapedU16ForSpanBoundary(end, isEnd: true)
                return lo < hi ? RunBaseline(range: lo..<hi, deltaPx: run.deltaPx) : nil
            }
        }
        var glyphsOut: [PositionedGlyph] = []
        var underlinesOut: [SIMD4<Float>] = []
        var underlineColorsOut: [Color?] = []
        var underlineLineEnds: [Float] = []
        let placementEpoch = emitGlyphs ? glyphAtlas.resets : 0
        var glyphPensOut: [GlyphPen] = []
        var strikethroughsOut: [SIMD4<Float>] = []
        var rawBackgroundsOut: [(SIMD4<Float>, Color)] = []
        var pillChipsOut: [ShapedText.PillChipQuad] = []
        var inlineIconsOut: [ShapedText.InlineIconQuad] = []
        var lineRecords: [(utf8Start: Int, text: String, originY: Float, originX: Float, ctLine: CTLine?)] = []
        var lineMarkerRanges: [ShapedText.MarkerMap.LineRange] = []
        var lineGlyphRanges: [Range<Int>] = []
        lineRecords.reserveCapacity(visualLines.count)
        lineMarkerRanges.reserveCapacity(visualLines.count)
        lineGlyphRanges.reserveCapacity(visualLines.count)

        let invS = 1.0 / scale
        let ascentPt = ascentPx * invS
        let strokeThicknessPt = max(1.0, style.size * 0.07)
        let pm = PillMetrics(size: style.size)

        var lineBaselines: [Float] = []
        lineBaselines.reserveCapacity(visualLines.count)
        for (lineIdx, item) in visualLines.enumerated() {
            let lineStartGlyphIdx = glyphsOut.count
            let lineTopPx = lineIdx < grownBoxes.count ? grownBoxes[lineIdx].topPx : Float(lineIdx) * lhPx
            let growOverPx = lineIdx < lineGrowthPx.count ? lineGrowthPx[lineIdx].over : 0
            // Parley rounds the running line top before adding its quantized span-box ascent.
            let baselineYPx = lineTopPx.rounded() + strutParleyOverPx + growOverPx
            lineBaselines.append(baselineYPx)
            let insetRight = maxWidth == nil ? 0 : item.insetsPx.y
            let alignmentWidthPx = !style.hasBlockInsets ? containerWidthPx : (maxWidth.map { $0 * scale } ?? maxLineWidthPx)
            let lineWidthPx = CGFloat(max(0, alignmentWidthPx - item.insetsPx.x - insetRight))
            let flushOffsetPx: Float
            switch style.align {
            case .leading:
                if item.isRTL {
                    flushOffsetPx = max(0, Float(CTLineGetPenOffsetForFlush(item.ctLine, 1.0, lineWidthPx)))
                } else {
                    flushOffsetPx = 0
                }
            case .center:
                flushOffsetPx = max(0, Float(CTLineGetPenOffsetForFlush(item.ctLine, 0.5, lineWidthPx)))
            case .trailing:
                if item.isRTL {
                    flushOffsetPx = 0
                } else {
                    flushOffsetPx = max(0, Float(CTLineGetPenOffsetForFlush(item.ctLine, 1.0, lineWidthPx)))
                }
            case .justified:
                if !item.isParaLast && style.wrap == .wrap && maxWidth != nil {
                    flushOffsetPx = 0
                } else if item.isRTL {
                    flushOffsetPx = max(0, Float(CTLineGetPenOffsetForFlush(item.ctLine, 1.0, lineWidthPx)))
                } else {
                    flushOffsetPx = 0
                }
            }
            let alignOffsetPx = item.insetsPx.x + flushOffsetPx
            let originXPt = alignOffsetPx * invS
            let originYPt = lineTopPx * invS
            lineRecords.append((
                utf8Start: item.authUTF8Start,
                text: item.authSubstr,
                originY: originYPt,
                originX: originXPt,
                ctLine: item.ctLine
            ))
            lineMarkerRanges.append(.init(
                shapedU16Start: item.u16Start,
                shapedU16End: item.u16End,
                authU16Start: item.authU16Start,
                authU16End: item.authU16End,
                authUTF8Start: item.authUTF8Start
            ))

            if (emitGlyphs || emitDecorations) && !decoratedRanges.isEmpty && item.u16End > item.u16Start {
                // Span backgrounds per glyph run (`decorations.rs`, `#983`): inline code's box is its
                // font's content area, other spans balance on the cap height, whole device px;
                // touching runs with one background merge into a rect as tall as the widest run.
                if decoratedRanges.contains(where: { $0.background != nil }) {
                    var pieces: [(x0: Float, x1: Float, baseline: Float, run: InlineCodeBox.RunBackground)] = []
                    var edges: [TextEdgeRun]?
                    let lineRuns = CTLineGetGlyphRuns(item.ctLine) as? [CTRun] ?? []
                    for dec in decoratedRanges {
                        guard let bg = dec.background else { continue }
                        let lo = max(item.u16Start, dec.u16Range.lowerBound)
                        let hi = min(item.u16End, dec.u16Range.upperBound)
                        guard hi > lo else { continue }
                        let pads = WrappedTextEdges.pads(dec.pad * scale, for: dec.u16Range,
                                                        line: item.u16Start..<item.u16End, rtl: item.isRTL) {
                            if let edges { return edges }
                            let runs = lineRuns.compactMap { run -> TextEdgeRun? in
                                guard CTRunGetGlyphCount(run) > 0 else { return nil }
                                let r = CTRunGetStringRange(run)
                                let start = item.strIndexBase + r.location
                                var position = CGPoint.zero
                                CTRunGetPositions(run, CFRangeMake(0, 1), &position)
                                let width = Float(CTRunGetTypographicBounds(run, CFRangeMake(0, 0), nil, nil, nil))
                                return TextEdgeRun(range: start..<(start + r.length), left: Float(position.x),
                                    right: Float(position.x) + width, rtl: CTRunGetStatus(run).contains(.rightToLeft))
                            }
                            edges = runs
                            return runs
                        }
                        for run in lineRuns {
                            let r = CTRunGetStringRange(run)
                            let rLo = max(lo, r.location + item.strIndexBase)
                            let rHi = min(hi, r.location + r.length + item.strIndexBase)
                            guard rHi > rLo else { continue }
                            let attrs = CTRunGetAttributes(run) as NSDictionary
                            guard let rf = attrs[kCTFontAttributeName] else { continue }
                            let runFont = rf as! CTFont
                            for part in RunBaseline.fragments(rLo..<rHi, in: baselineU16) {
                                let rLo = part.range.lowerBound, rHi = part.range.upperBound
                                let baselineYPx = baselineYPx + part.deltaPx
                                let a = Float(CTLineGetOffsetForStringIndex(item.ctLine, rLo - item.strIndexBase, nil))
                                let b = Float(CTLineGetOffsetForStringIndex(item.ctLine, rHi - item.strIndexBase, nil))
                                let x0 = alignOffsetPx + min(a, b)
                                let w = abs(b - a)
                                guard w * invS > 0.01 else { continue }
                                let capPx = Float(CTFontGetCapHeight(runFont))
                                let v = InlineCodeBox.backgroundVertical(
                                    baselinePx: baselineYPx,
                                    mono: dec.monospace,
                                    ascentPx: Float(CTFontGetAscent(runFont)),
                                    descentPx: Float(CTFontGetDescent(runFont)),
                                    capHeightPx: capPx > 0 ? capPx : nil,
                                    fontSizePx: Float(CTFontGetSize(runFont))
                                )
                                let l = (x0 - pads.x).rounded()
                                let rr = (x0 + w + pads.y).rounded()
                                pieces.append((x0, x0 + w, baselineYPx, InlineCodeBox.RunBackground(
                                    rect: SIMD4<Float>(l, v.top, rr - l, v.bottom - v.top),
                                    color: bg
                                )))
                            }
                        }
                    }
                    pieces.sort { $0.x0 < $1.x0 }
                    var merged = InlineCodeBox.BackgroundLine()
                    for p in pieces {
                        merged.append(p.run, start: p.x0, end: p.x1, baseline: p.baseline)
                    }
                    for m in merged.boxes {
                        rawBackgroundsOut.append((m.rect * invS, m.color))
                    }
                }
                var lineGlyphEndPx: Float? = nil
                for dec in decoratedRanges where dec.underline || dec.strikethrough {
                    let lo = max(item.u16Start, dec.u16Range.lowerBound)
                    let hi = min(item.u16End, dec.u16Range.upperBound)
                    guard hi > lo else { continue }
                    for part in RunBaseline.fragments(lo..<hi, in: baselineU16) {
                        let lo = part.range.lowerBound, hi = part.range.upperBound
                        let baselineYPx = baselineYPx + part.deltaPx
                        let x0Px = Float(CTLineGetOffsetForStringIndex(item.ctLine, lo - item.strIndexBase, nil))
                        let x1Px = Float(CTLineGetOffsetForStringIndex(item.ctLine, hi - item.strIndexBase, nil))
                        let xPt = originXPt + min(x0Px, x1Px) * invS
                        let wPt = abs(x1Px - x0Px) * invS
                        guard wPt > 0.01 else { continue }
                        if dec.underline {
                            let uy = baselineYPx * invS + max(1.0, style.size * 0.12)
                            underlinesOut.append(SIMD4<Float>(xPt, uy, wPt, strokeThicknessPt))
                            underlineColorsOut.append(dec.underlineColor)
                            // Where its line's glyph runs end (points, alignment in), for `underline_edges`:
                            // inline boxes (pills, inline icons) don't count (`underline.rs:12-15`).
                            if lineGlyphEndPx == nil { lineGlyphEndPx = Self.glyphRunsEndPx(item.ctLine) }
                            underlineLineEnds.append((alignOffsetPx + (lineGlyphEndPx ?? item.widthPx)) * invS)
                        }
                        if dec.strikethrough {
                            let sy = baselineYPx * invS - ascentPt * 0.35
                            strikethroughsOut.append(SIMD4<Float>(xPt, sy, wPt, strokeThicknessPt))
                        }
                    }
                }
            }

            let runs = CTLineGetGlyphRuns(item.ctLine) as? [CTRun] ?? []

            // Compute pill chips and bare inline-icon quads from line placeholder runs.
            if !preparedPills.isEmpty {
                var markerBoxes: [Int: (xPx: Float, wPx: Float)] = [:]
                for run in runs {
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    if let markerId = attrs[pillMarkerKey] as? Int {
                        let n = CTRunGetGlyphCount(run)
                        var pos = CGPoint.zero
                        if n > 0 {
                            CTRunGetPositions(run, CFRangeMake(0, 1), &pos)
                        }
                        let wPx = Float(CTRunGetTypographicBounds(run, CFRangeMake(0, n), nil, nil, nil))
                        markerBoxes[markerId] = (alignOffsetPx + Float(pos.x), wPx)
                    }
                }
                let lineVisibleEndPx = alignOffsetPx + max(0, item.widthPx - item.trailingWsPx)

                // A strong caret at an isolate boundary can sit on the far side of its
                // neighbor. The label's own visual advances determine the chip and icon.
                func labelGeometry(_ pill: PreparedPill) -> (left: Float, right: Float, ascent: Float, descent: Float) {
                    let lo = max(item.u16Start, pill.labelShapedU16Lo) - item.strIndexBase
                    let hi = min(item.u16End, pill.labelShapedU16Hi) - item.strIndexBase
                    var left = Float.greatestFiniteMagnitude, right = -Float.greatestFiniteMagnitude
                    var ascent: Float = 0, descent: Float = 0
                    for run in runs {
                        let range = CTRunGetStringRange(run)
                        guard lo < hi, lo < range.location + range.length, range.location < hi else { continue }
                        let attrs = CTRunGetAttributes(run) as NSDictionary
                        guard attrs[pillMarkerKey] == nil, let value = attrs[kCTFontAttributeName] else { continue }
                        let font = value as! CTFont
                        ascent = max(ascent, Float(CTFontGetAscent(font)))
                        descent = max(descent, Float(CTFontGetDescent(font)))
                        let count = CTRunGetGlyphCount(run)
                        guard count > 0 else { continue }
                        var indices = [CFIndex](repeating: 0, count: count)
                        var positions = [CGPoint](repeating: .zero, count: count)
                        var advances = [CGSize](repeating: .zero, count: count)
                        CTRunGetStringIndices(run, CFRange(), &indices)
                        CTRunGetPositions(run, CFRange(), &positions)
                        CTRunGetAdvances(run, CFRange(), &advances)
                        for i in indices.indices where lo <= indices[i] && indices[i] < hi {
                            let x0 = alignOffsetPx + Float(positions[i].x)
                            let x1 = x0 + Float(advances[i].width)
                            left = min(left, x0, x1)
                            right = max(right, x0, x1)
                        }
                    }
                    return (left, right, ascent, descent)
                }
                // Bare inline icons & replaced inline images (`pills.rs` / `pill_chips.rs:6-41`, `99e3b6c4a`).
                for (pIdx, vp) in preparedPills.enumerated() where vp.pill.isBare || vp.pill.inlineImage != nil {
                    guard let box = markerBoxes[pIdx << 1] else { continue }
                    if let img = vp.pill.inlineImage {
                        let m = InlineIconLayout.inlineImageMetrics(img, scale: scale)
                        let wPx = m.widthPx
                        let hPx = m.ascentPx + m.descentPx
                        let yPx = baselineYPx - (m.ascentPx + m.risePx)
                        let xPx = box.xPx
                        inlineIconsOut.append(ShapedText.InlineIconQuad(
                            pillIndex: vp.pillIndex,
                            pill: vp.pill,
                            rect: SIMD4<Float>(xPx * invS, yPx * invS, wPx * invS, hPx * invS),
                            cornerRadius: vp.pill.bareRadius,
                            image: vp.pill.bareImage,
                            icon: vp.pill.icon?.svg,
                            color: vp.pill.style.color
                        ))
                        continue
                    }
                    let label = labelGeometry(vp)
                    var (asc, desc) = (label.ascent, label.descent)
                    let px = max(1.0, ((vp.pill.icon?.size ?? 14.0) * scale).rounded())
                    if asc <= 0 {
                        asc = px * 0.95
                        desc = px * 0.25
                    }
                    let yPx = (baselineYPx + (desc - asc) * 0.5 - px * 0.5).rounded()
                    let xPx = (abs(box.xPx - label.right) < 1.0 ? (box.xPx + box.wPx - px) : box.xPx).rounded()
                    inlineIconsOut.append(ShapedText.InlineIconQuad(
                        pillIndex: vp.pillIndex,
                        pill: vp.pill,
                        rect: SIMD4<Float>(xPx * invS, yPx * invS, px * invS, px * invS),
                        cornerRadius: vp.pill.bareRadius,
                        image: vp.pill.bareImage,
                        icon: vp.pill.icon?.svg,
                        color: vp.pill.style.color
                    ))
                }

                // Rounded pill chips (`pill_chips.rs:47-153`).
                var starts: [(pIdx: Int, lead: (xPx: Float, wPx: Float)?)] = []
                for (pIdx, vp) in preparedPills.enumerated() where !vp.pill.isBare && vp.pill.inlineImage == nil {
                    if let lead = markerBoxes[pIdx << 1] {
                        starts.append((pIdx, lead))
                    } else if vp.labelShapedU16Lo < item.u16Start && item.u16Start < vp.labelShapedU16Hi {
                        starts.append((pIdx, nil))
                    }
                }
                for (pIdx, leadBox) in starts {
                    let vp = preparedPills[pIdx]
                    let marginPx = pm.resolvedMargin(style: vp.pill.style) * scale
                    let trailBox = markerBoxes[(pIdx << 1) | 1]
                    let padPx = pm.resolvedPad(style: vp.pill.style) * scale
                    let label = labelGeometry(vp)
                    let (grX0, grX1) = (label.left, label.right)
                    var (asc, desc) = (label.ascent, label.descent)
                    if asc <= 0 {
                        asc = style.size * scale * 0.95
                        desc = style.size * scale * 0.25
                    }
                    let topPx = (baselineYPx - asc - 1.0 * scale).rounded()
                    let botPx = (baselineYPx + desc + 1.0 * scale).rounded()

                    guard let lead = leadBox else {
                        if grX0 > grX1 { continue }
                        let x1Raw = trailBox.flatMap { abs($0.xPx - grX1) < 1.0 ? ($0.xPx + $0.wPx - marginPx) : nil }
                            ?? (trailBox == nil ? lineVisibleEndPx : (grX1 + padPx))
                        let x0Px = min(grX0, alignOffsetPx)
                        let rectPx = SIMD4<Float>(x0Px.rounded(), topPx, max(0, x1Raw - x0Px).rounded(), botPx - topPx)
                        let rectPt = rectPx * invS
                        pillChipsOut.append(ShapedText.PillChipQuad(
                            pillIndex: vp.pillIndex,
                            rect: rectPt,
                            background: vp.pill.style.background,
                            ring: vp.pill.style.ring,
                            cornerRadius: pm.corner(rectPt, vp.pill.style)
                        ))
                        continue
                    }

                    let hasGlyphs = grX0 <= grX1
                    let rtlLead = hasGlyphs && abs(lead.xPx - grX1) < 1.0
                    let x0Px: Float
                    let x1Px: Float
                    if hasGlyphs {
                        x0Px = rtlLead
                            ? (grX0 - padPx)
                            : max(grX0 - (lead.wPx - marginPx), lead.xPx + marginPx)
                        if let t = trailBox, abs(t.xPx - grX1) < 1.0 {
                            x1Px = t.xPx + t.wPx - marginPx
                        } else if rtlLead {
                            x1Px = lead.xPx + lead.wPx - marginPx
                        } else if trailBox == nil {
                            x1Px = lineVisibleEndPx
                        } else {
                            x1Px = grX1 + padPx
                        }
                    } else {
                        x0Px = lead.xPx + marginPx
                        x1Px = trailBox.map { $0.xPx + $0.wPx - marginPx } ?? lineVisibleEndPx
                    }
                    let rectPx = SIMD4<Float>(x0Px.rounded(), topPx, max(0, x1Px - x0Px).rounded(), botPx - topPx)
                    let rectPt = rectPx * invS
                    var iconRectPt: SIMD4<Float>? = nil
                    if vp.pill.needsLeadingIcon {
                        let iconPx = max(1.0, (pm.icon * scale).rounded())
                        let ixPx = (rtlLead ? (rectPx.x + rectPx.z - padPx - iconPx) : (rectPx.x + padPx)).rounded()
                        let iyPx = ((topPx + botPx - iconPx) * 0.5).rounded()
                        let icon = SIMD4<Float>(ixPx * invS, iyPx * invS, iconPx * invS, iconPx * invS)
                        iconRectPt = icon
                        if vp.pill.pillPixels != nil || vp.pill.bareImage != nil {
                            inlineIconsOut.append(.init(pillIndex: vp.pillIndex, pill: vp.pill, rect: icon, cornerRadius: 0))
                        }
                    }
                    pillChipsOut.append(ShapedText.PillChipQuad(
                        pillIndex: vp.pillIndex,
                        rect: rectPt,
                        background: vp.pill.style.background,
                        ring: vp.pill.style.ring,
                        cornerRadius: pm.corner(rectPt, vp.pill.style),
                        icon: vp.pill.icon?.svg,
                        iconRect: iconRectPt,
                        iconColor: vp.pill.style.color
                    ).playback(vp.pill))
                }
            }

            if emitGlyphs {
                emitLineGlyphs(runs, prepared: prepared, markerMap: markerMap, byteAtUTF16: byteAtUTF16,
                               runBaselines: runBaselines, style: style, alignOffsetPx: alignOffsetPx, baselineYPx: baselineYPx,
                               glidePx: glidePx, glyphsOut: &glyphsOut, glyphPensOut: &glyphPensOut)
            }
            lineGlyphRanges.append(lineStartGlyphIdx..<glyphsOut.count)
        }

        markerMap.lines = lineMarkerRanges
        let backgroundsOut = Self.mergeContiguousBackgrounds(rawBackgroundsOut)
        let totalHeightPt = Self.specLineHeight(lineCount: max(1, visualLines.count), lineHeightPt: lhPt, scale: scale, exact: style.exactLines, extraPt: grownExtraPx * invS)
        // A text box is as wide as its widest line to a 64th of a device pixel (`text_width`, #934).
        let totalWidthPt = TextBoxGeometry.textWidth(measuredWidthPx) / scale
        var shapedOut = ShapedText(
            size: Vec2(totalWidthPt, totalHeightPt),
            lineCount: max(1, visualLines.count),
            lineHeight: lhPt,
            glyphs: glyphsOut,
            underlines: underlinesOut,
            strikethroughs: strikethroughsOut,
            backgrounds: backgroundsOut,
            pillChips: pillChipsOut,
            inlineIcons: inlineIconsOut,
            lineStrings: lineRecords,
            markerMap: markerMap,
            forcedDirection: style.direction,
            primaryIsRTL: (style.direction == .rtl) || (style.direction == nil && (visualLines.first?.isRTL ?? false)),
            wasTruncated: anyTruncated,
            lastLineAdvancePx: visualLines.last?.widthPx ?? 0,
            hangingAdvancePx: visualLines.last?.trailingWsPx ?? 0,
            lastLineWidthPx: visualLines.last?.widthPx ?? 0,
            lastLineTrailingWsPx: visualLines.last?.trailingWsPx ?? 0,
            drawnText: authText,
            lineAdvancesPx: visualLines.map { ($0.widthPx, $0.trailingWsPx) },
            lineGlyphRanges: lineGlyphRanges
        )
        shapedOut.grownLineTopsPt = grownBoxes.map { $0.topPx * invS }
        if underlineColorsOut.contains(where: { $0 != nil }) {
            shapedOut.underlineColors = underlineColorsOut
        }
        shapedOut.grownLineHeightsPt = grownBoxes.map { ($0.bottomPx - $0.topPx) * invS }
        shapedOut.grownLineMetricHeightsPt = grownLineHeightsPx.map { $0 * invS }
        shapedOut.lineIsRTL = visualLines.map(\.isRTL)
        shapedOut.lineBaselinesPx = lineBaselines
        shapedOut.runBaselines = runBaselines
        shapedOut.underlineLineEndsPt = underlineLineEnds
        shapedOut.spanBoxPaddingWidthPx = prepared.spanBoxPaddingWidthPx
        shapedOut.glyphPens = glyphPensOut.count == glyphsOut.count ? glyphPensOut : []
        if !shapedOut.glyphPens.isEmpty {
            shapedOut.glyphPlacements = TextBoxGeometry.GlyphPlacements(glyphs: glyphsOut, since: placementEpoch)
            shapedOut.scopedInkBucket = GlyphAtlas.baseInkBucket
            shapedOut.hasInitialSpanMasks = GlyphAtlas.initialSpanInks != nil
        }
        return shapedOut
    }

    private func authoredByteOffsets(_ prepared: TextPreparedShape) -> [Int] {
        if let offsets = lock.withLock({ prepared.utf8AtUTF16 }) { return offsets }
        let text = prepared.authText
        var offsets: [Int] = []
        if text.utf8.count != text.utf16.count {
            offsets.reserveCapacity(text.utf16.count + 1)
            var byte = 0
            for scalar in text.unicodeScalars {
                offsets.append(byte)
                if scalar.utf16.count == 2 { offsets.append(byte) }
                byte += scalar.utf8.count
            }
            offsets.append(byte)
        }
        lock.withLock { prepared.utf8AtUTF16 = offsets }
        return offsets
    }

    /// CoreText may decline to expose contiguous storage for any run, including fallback fonts.
    private func withRunBuffers(
        _ run: CTRun, count: Int,
        body: (UnsafePointer<CGGlyph>, UnsafePointer<CGPoint>, UnsafePointer<CFIndex>) -> Void
    ) {
        if let glyphs = CTRunGetGlyphsPtr(run), let positions = CTRunGetPositionsPtr(run),
           let indices = CTRunGetStringIndicesPtr(run) {
            withExtendedLifetime(run) { body(glyphs, positions, indices) }
            return
        }

        let range = CFRange(location: 0, length: count)
        withUnsafeTemporaryAllocation(of: CGGlyph.self, capacity: count) { glyphs in
            withUnsafeTemporaryAllocation(of: CGPoint.self, capacity: count) { positions in
                withUnsafeTemporaryAllocation(of: CFIndex.self, capacity: count) { indices in
                    let glyphs = glyphs.baseAddress!, positions = positions.baseAddress!, indices = indices.baseAddress!
                    CTRunGetGlyphs(run, range, glyphs)
                    CTRunGetPositions(run, range, positions)
                    CTRunGetStringIndices(run, range, indices)
                    body(UnsafePointer(glyphs), UnsafePointer(positions), UnsafePointer(indices))
                }
            }
        }
    }

    private func emitLineGlyphs(
        _ runs: [CTRun], prepared: TextPreparedShape, markerMap: ShapedText.MarkerMap,
        byteAtUTF16: [Int], runBaselines: [RunBaseline], style: TextStyle, alignOffsetPx: Float, baselineYPx: Float,
        glidePx: Vec2, glyphsOut: inout [PositionedGlyph], glyphPensOut: inout [GlyphPen]
    ) {
        let pillMarkerKey = "RunePillMarker" as CFString
        let invS = 1 / prepared.scale
        let baseBucket = GlyphAtlas.baseInkBucket ?? 0
        let spanInks = GlyphAtlas.initialSpanInks
        var cursor = 0
        var previousInk: Color?
        var bucket = baseBucket
        for run in runs {
            let attrs = CTRunGetAttributes(run)
            if prepared.hasRunDelegates &&
                (CFDictionaryContainsKey(attrs, Unmanaged.passUnretained(kCTRunDelegateAttributeName).toOpaque()) ||
                 CFDictionaryContainsKey(attrs, Unmanaged.passUnretained(pillMarkerKey).toOpaque())) {
                continue
            }
            let glyphCount = CTRunGetGlyphCount(run)
            if glyphCount == 0 { continue }
            let fontValue = CFDictionaryGetValue(attrs, Unmanaged.passUnretained(kCTFontAttributeName).toOpaque())!
            let runFont = Unmanaged<CTFont>.fromOpaque(fontValue).takeUnretainedValue()
            let runFontSizePx = Float(CTFontGetSize(runFont))
            let runIsColor = GlyphAtlas.isColorFont(runFont)
            let shift = CoreTextCellLayout.shiftPx(run)
            let marks = CoreTextCellLayout.markCorrections(run, font: runFont)
            withRunBuffers(run, count: glyphCount) { glyphs, positions, indices in
                for i in 0..<glyphCount {
                    let authoredIndex = max(0, markerMap.authU16(forShapedU16: indices[i]))
                    let byte = byteAtUTF16.isEmpty ? authoredIndex : byteAtUTF16[min(authoredIndex, byteAtUTF16.count - 1)]
                    let gxPx = alignOffsetPx + Float(positions[i].x) + shift
                    let deltaY = RunBaseline.offset(runBaselines, at: byte) - Float(positions[i].y) - (marks?[i] ?? 0)
                    let gyPx = baselineYPx + deltaY
                    if runIsColor, let colorEntry = glyphAtlas.rasterizeColorGlyph(
                        font: runFont,
                        glyph: glyphs[i],
                        fontSizePx: runFontSizePx
                    ), colorEntry.pixelSize.x > 0 && colorEntry.pixelSize.y > 0 {
                        let quadXPx = roundf(gxPx) + colorEntry.bearingPx.x
                        let quadYPx = roundf(gyPx) + colorEntry.bearingPx.y
                        glyphPensOut.append(GlyphPen(font: runFont, glyph: glyphs[i], sizePx: runFontSizePx, xPx: gxPx, glideX: 0, binY: 0, smoothing: style.fontSmoothing, isColor: true, yOffsetPx: deltaY))
                        glyphsOut.append(PositionedGlyph(
                            rect: SIMD4<Float>(
                                quadXPx * invS,
                                quadYPx * invS,
                                Float(colorEntry.pixelSize.x) * invS,
                                Float(colorEntry.pixelSize.y) * invS
                            ),
                            colorGlyph: colorEntry,
                            utf8Offset: byte
                        ))
                        continue
                    }

                    let pen = TextBoxGeometry.glyphPen(at: gxPx, ppem: runFontSizePx, glide: glidePx.x, smoothing: style.fontSmoothing)
                    let (quadYPx, binYArg) = TextBoxGeometry.glyphPenY(at: gyPx, glide: glidePx.y)
                    if let spanInks {
                        let ink = spanInks.color(at: byte, cursor: &cursor)
                        if ink != previousInk {
                            previousInk = ink
                            bucket = ink.flatMap { GlyphAtlas.inkBucket(SIMD4($0.r, $0.g, $0.b, $0.a), encoded: false) } ?? baseBucket
                        }
                    }
                    guard let entry = glyphAtlas.rasterizeGlyph(
                        font: runFont,
                        glyph: glyphs[i],
                        fontSizePx: runFontSizePx,
                        phaseX: pen.phase,
                        subpixelYBin: binYArg,
                        smoothing: style.fontSmoothing,
                        inkBucket: bucket
                    ), entry.pixelSize.x > 0 && entry.pixelSize.y > 0 else {
                        continue
                    }

                    let quadXPx = pen.pixel + entry.bearingPx.x
                    let finalQuadYPx = quadYPx + entry.bearingPx.y
                    glyphPensOut.append(GlyphPen(font: runFont, glyph: glyphs[i], sizePx: runFontSizePx, xPx: gxPx,
                                                 glideX: glidePx.x, binY: binYArg, smoothing: style.fontSmoothing, isColor: false,
                                                 yOffsetPx: deltaY, phase: pen.phase, bearingX: entry.bearingPx.x,
                                                 maskTexels: UInt32(entry.pixelSize.x * entry.pixelSize.y)))
                    var positioned = PositionedGlyph(
                        rect: SIMD4<Float>(
                            quadXPx * invS,
                            finalQuadYPx * invS,
                            Float(entry.pixelSize.x) * invS,
                            Float(entry.pixelSize.y) * invS
                        ),
                        uv: entry.uv,
                        atlasPage: entry.page,
                        utf8Offset: byte
                    )
                    positioned.classicInk = entry.classicInk
                    positioned.outlineGroup = entry.outlineGroup
                    glyphsOut.append(positioned)
                }
            }
        }
    }

    /// Reuses the measured layout and retained CTLines while a large document scrolls.
    /// Only lines whose ink can reach the clip acquire atlas entries.
    private func paintInWindow(_ measured: TextLayoutBox, prepared: TextPreparedShape,
                               window: TextRasterWindow, glide: Vec2) -> TextLayoutBox {
        let resets = glyphAtlas.resets
        let previous = lock.withLock { measured.windowPaint }
        let matchingWidth = previous?.box.maxWidth == measured.maxWidth
        if let previous, matchingWidth, previous.window == window, previous.glide == glide,
           glyphAtlas.retainPages(previous.box.desktopPages, since: previous.resets, glyphs: previous.box.shaped.glyphs) {
            return previous.box
        }
        let box = measured.clone()
        if !prepared.decoratedRanges.isEmpty && !measured.hasGlyphs {
            if let prior = previous?.box.shaped, matchingWidth {
                box.shaped.underlines = prior.underlines
                box.shaped.underlineColors = prior.underlineColors
                box.shaped.underlineLineEndsPt = prior.underlineLineEndsPt
                box.shaped.strikethroughs = prior.strikethroughs
                box.shaped.backgrounds = prior.backgrounds
            } else {
                box.shaped = breakLines(prepared: prepared, maxWidth: measured.maxWidth, emitGlyphs: false,
                                        glidePx: glide, styleOverride: measured.shapeKey.rasterStyle, pretty: measured.shapeKey.pretty, emitDecorations: true)
            }
        }
        let band = window.expanded(for: measured.style, spans: measured.spans, scale: prepared.scale)
        box.shaped = fillMeasuredGlyphs(box.shaped, prepared: prepared, rows: band.lines(in: box.shaped),
                                        glide: glide, resets: resets)
        box.hasGlyphs = !glyphAtlas.missedThisFrame
        box.rasterWindow = window
        box.desktopPages = Set(box.shaped.glyphs.map(\.atlasPage))
        if box.hasGlyphs { lock.withLock { measured.windowPaint = (window, glide, resets, box) } }
        return box
    }

    private func fillMeasuredGlyphs(_ layout: ShapedText, prepared: TextPreparedShape, rows: Range<Int>,
                                    glide: Vec2, resets: UInt64) -> ShapedText {
        let byteAtUTF16 = authoredByteOffsets(prepared)
        var glyphs: [PositionedGlyph] = []
        var pens: [GlyphPen] = []
        // Empty ranges before/after the window retain original line numbers for caret/outline paint.
        var ranges = Array(repeating: 0..<0, count: layout.lineStrings.count)
        for row in rows {
            let rec = layout.lineStrings[row]
            let start = glyphs.count
            if let line = rec.ctLine {
                emitLineGlyphs(CTLineGetGlyphRuns(line) as? [CTRun] ?? [],
                               prepared: prepared, markerMap: layout.markerMap, byteAtUTF16: byteAtUTF16,
                               runBaselines: layout.runBaselines, style: prepared.style, alignOffsetPx: rec.originX * prepared.scale,
                               baselineYPx: layout.lineBaselinesPx[row], glidePx: glide,
                               glyphsOut: &glyphs, glyphPensOut: &pens)
            }
            ranges[row] = start..<glyphs.count
        }
        if rows.upperBound < ranges.count {
            let end = glyphs.count
            ranges.replaceSubrange(rows.upperBound..., with: repeatElement(end..<end, count: ranges.count - rows.upperBound))
        }
        var result = layout
        result.glyphs = glyphs
        result.glyphPens = pens
        result.glyphPlacements = pens.isEmpty ? nil : TextBoxGeometry.GlyphPlacements(glyphs: glyphs, since: resets)
        result.scopedInkBucket = pens.isEmpty ? nil : GlyphAtlas.baseInkBucket
        result.hasInitialSpanMasks = !pens.isEmpty && GlyphAtlas.initialSpanInks != nil
        result.lineGlyphRanges = ranges
        return result
    }

    /// Where a line's glyph runs end (line px): the furthest right edge of a run that draws glyphs,
    /// run delegates (pills, inline icons) left out, as `underline_edges` takes `GlyphRun`s only.
    private static func glyphRunsEndPx(_ line: CTLine) -> Float {
        let runs = CTLineGetGlyphRuns(line) as? [CTRun] ?? []
        var end: Float = 0
        for run in runs {
            let attrs = CTRunGetAttributes(run) as NSDictionary
            if attrs[kCTRunDelegateAttributeName] != nil || attrs["RunePillMarker" as CFString] != nil { continue }
            let n = CTRunGetGlyphCount(run)
            guard n > 0 else { continue }
            var pos = CGPoint.zero
            CTRunGetPositions(run, CFRangeMake(0, 1), &pos)
            let w = Float(CTRunGetTypographicBounds(run, CFRangeMake(0, n), nil, nil, nil))
            end = max(end, Float(pos.x) + w)
        }
        return end
    }

    private static func globalShapedU16Index(in shaped: ShapedText, lineIdx: Int, authUTF8: Int, ctLine: CTLine) -> Int {
        let rec = shaped.lineStrings[lineIdx]
        let localUTF8 = rec.text.graphemeByte(atOrBefore: max(authUTF8, rec.utf8Start) - rec.utf8Start)
        let caret = rec.text.utf8.index(rec.text.startIndex, offsetBy: localUTF8)
        let localAuthU16 = rec.text[..<caret].utf16.count
        if lineIdx < shaped.markerMap.lines.count && !shaped.markerMap.entries.isEmpty {
            let lineMeta = shaped.markerMap.lines[lineIdx]
            let globalAuthU16 = lineMeta.authU16Start + localAuthU16
            let mapped = shaped.markerMap.shapedU16(forAuthU16: globalAuthU16)
                .clamped(to: lineMeta.shapedU16Start...lineMeta.shapedU16End)
            return CTLineGetStringRange(ctLine).location + mapped - lineMeta.shapedU16Start
        }
        let ctRange = CTLineGetStringRange(ctLine)
        return ctRange.location + localAuthU16
    }

    /// Computes caret `(x, y, height)` in element-local logical points for `utf8Offset` in `shaped`.
    public func caretRect(in shaped: ShapedText, utf8Offset: Int, pixelScale: Float) -> SIMD4<Float> {
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        guard !shaped.lineStrings.isEmpty else {
            return caretRectPortable(in: shaped, utf8Offset: utf8Offset, pixelScale: scale)
        }
        var chosenIdx = shaped.lineStrings.count - 1
        for i in 0..<shaped.lineStrings.count {
            let rec = shaped.lineStrings[i]
            let endUTF8 = rec.utf8Start + rec.text.utf8.count
            if utf8Offset <= endUTF8 {
                chosenIdx = i
                break
            }
        }
        let rec = shaped.lineStrings[chosenIdx]
        var xPt = rec.originX
        if let ctLine = rec.ctLine {
            let globalU16 = Self.globalShapedU16Index(in: shaped, lineIdx: chosenIdx, authUTF8: utf8Offset, ctLine: ctLine)
            let offsetPx = CTLineGetOffsetForStringIndex(ctLine, globalU16, nil)
            xPt += Float(offsetPx) / scale
        }
        return SIMD4<Float>(xPt, rec.originY, 1.5, shaped.lineBoxHeightPt(chosenIdx))
    }

    /// Hit-tests `(localX, localY)` in element-local logical points to a UTF-8 byte offset.
    public func hitTestUTF8Offset(in shaped: ShapedText, localX: Float, localY: Float, pixelScale: Float) -> Int {
        guard !shaped.lineStrings.isEmpty else {
            return hitTestUTF8OffsetPortable(in: shaped, localX: localX, localY: localY, pixelScale: pixelScale)
        }
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        let lineIdx = shaped.lineIndex(atLocalY: localY, lineCount: shaped.lineStrings.count, localX: localX)
        let rec = shaped.lineStrings[lineIdx]
        guard let ctLine = rec.ctLine, !rec.text.isEmpty else {
            return rec.utf8Start
        }
        let relXPx = CGFloat((localX - rec.originX) * scale)
        let rtl = shaped.forcedDirection.map { $0 == .rtl } ?? shaped.lineIsRTL(at: lineIdx)
        if shaped.markerMap.entries.isEmpty,
           rtl || rec.text.unicodeScalars.contains(where: { Direction.ofStrongScalar($0) == .rtl }),
           let hit = shaped.coreTextVisualCells(on: lineIdx, in: ctLine).mixedPrimaryHit(
               x: Float(relXPx), baseRTL: rtl
           ) {
            return min(hit, shaped.endBeforeNewline(on: lineIdx))
        }
        let u16Idx = CTLineGetStringIndexForPosition(ctLine, CGPoint(x: relXPx, y: 0))
        if u16Idx == kCFNotFound {
            return rec.utf8Start
        }
        let localU16: Int
        if lineIdx < shaped.markerMap.lines.count && !shaped.markerMap.entries.isEmpty {
            let lineMeta = shaped.markerMap.lines[lineIdx]
            let global = lineMeta.shapedU16Start + u16Idx - CTLineGetStringRange(ctLine).location
            let clampedShaped = global.clamped(to: lineMeta.shapedU16Start...lineMeta.shapedU16End)
            let authU16 = shaped.markerMap.authU16(forShapedU16: clampedShaped)
            localU16 = authU16 - lineMeta.authU16Start
        } else {
            localU16 = u16Idx - CTLineGetStringRange(ctLine).location
        }
        let byte = ImeUTF16Bridge.utf8Offset(in: rec.text, fromUTF16Offset: localU16)
        let hit = rec.utf8Start + rec.text.graphemeByte(atOrBefore: byte)
        return min(hit, shaped.endBeforeNewline(on: lineIdx))
    }

    /// Computes per-line selection rectangles `[x, y, width, height]` in logical points for `utf8Range`.
    public func selectionRects(in shaped: ShapedText, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        guard !utf8Range.isEmpty else { return [] }
        if shaped.lineStrings.isEmpty {
            return selectionRectsPortable(in: shaped, utf8Range: utf8Range, pixelScale: pixelScale)
        }
        // A by-paragraph field's paragraphs each box their own bytes (`TextFlow::range_boxes`).
        if !shaped.paragraphSpans.isEmpty {
            return paragraphSelectionRects(in: shaped, utf8Range: utf8Range, pixelScale: pixelScale)
        }
        return selectionRects(in: shaped, lines: 0..<shaped.lineStrings.count, utf8Range: utf8Range, pixelScale: pixelScale)
    }

    /// `selectionRects` over lines `lines` of `shaped` only (one paragraph of a by-paragraph field).
    internal func selectionRects(in shaped: ShapedText, lines: Range<Int>, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        if shaped.custom != nil {
            return selectionRectsPortable(in: shaped, lines: lines, utf8Range: utf8Range, pixelScale: pixelScale)
        }
        guard !utf8Range.isEmpty, !shaped.lineStrings.isEmpty else { return [] }
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        let invS = 1.0 / scale
        var rects: [SIMD4<Float>] = []
        // Binary-search the first line that could intersect `utf8Range` (including hard-break at `lineEnd == lowerBound`).
        var loIdx = lines.lowerBound
        var hiIdx = lines.upperBound
        while loIdx < hiIdx {
            let mid = loIdx + (hiIdx - loIdx) / 2
            let rec = shaped.lineStrings[mid]
            let lineEnd = rec.utf8Start + rec.text.utf8.count
            if lineEnd < utf8Range.lowerBound {
                loIdx = mid + 1
            } else {
                hiIdx = mid
            }
        }
        var seams = SelectionLineClamp()
        for lineIdx in loIdx..<lines.upperBound {
            let start = rects.count
            defer {
                shaped.columns?.constrainSelection(&rects, from: start, line: lineIdx)
                seams.append(&rects, from: start, line: lineIdx, shaped: shaped)
            }
            let rec = shaped.lineStrings[lineIdx]
            let lineStart = rec.utf8Start
            if lineStart >= utf8Range.upperBound { break }
            let lineEnd = lineStart + rec.text.utf8.count
            let lo = max(lineStart, utf8Range.lowerBound)
            let hi = min(lineEnd, utf8Range.upperBound)
            if hi <= lo && shaped.selectsHardBreak(after: lineIdx, end: lineEnd, selection: utf8Range) {
                let endX = caretRect(in: shaped, utf8Offset: lineEnd, upstream: true, pixelScale: pixelScale).x
                rects.append(SIMD4<Float>(endX, rec.originY, 4.0, shaped.lineBoxHeightPt(lineIdx)))
                continue
            }
            guard hi > lo else { continue }
            let x0: Float
            let x1: Float
            if let ctLine = rec.ctLine {
                if ctLine.hasMixedRunDirections {
                    let cells = shaped.coreTextVisualCells(on: lineIdx, in: ctLine)
                    cells.appendSelectionRects(for: lo..<hi, origin: Vec2(rec.originX, rec.originY),
                                               height: shaped.lineBoxHeightPt(lineIdx), toPoints: invS, into: &rects)
                    continue
                }
                let u16Lo = Self.globalShapedU16Index(in: shaped, lineIdx: lineIdx, authUTF8: lo, ctLine: ctLine)
                let u16Hi = Self.globalShapedU16Index(in: shaped, lineIdx: lineIdx, authUTF8: hi, ctLine: ctLine)
                x0 = rec.originX + Float(ctLine.insertionOffset(at: u16Lo, upstream: false)) * invS
                x1 = rec.originX + Float(ctLine.insertionOffset(at: u16Hi, upstream: true)) * invS
            } else {
                x0 = rec.originX
                x1 = rec.originX
            }
            let minX = min(x0, x1)
            let w = max(2.0, abs(x1 - x0))
            rects.append(SIMD4<Float>(minX, rec.originY, w, shaped.lineBoxHeightPt(lineIdx)))
        }
        return rects
    }

    internal func computeInk(_ text: String, style: TextStyle) -> TextInk? {
        guard !text.isEmpty else { return nil }
        let k = TextInkAccumulator.oversample
        let shaped = shape(text: text, spans: nil, style: style, maxWidth: nil, pixelScale: k, emitGlyphs: false)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let rgbSpace = CGColorSpaceCreateDeviceRGB()

        var acc = TextInkAccumulator()
        for (rec, baselineYPx) in zip(shaped.lineStrings, shaped.lineBaselinesPx) {
            guard let ctLine = rec.ctLine else { continue }
            let alignOffsetPx = rec.originX * k
            let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] ?? []
            for run in runs {
                let glyphCount = CTRunGetGlyphCount(run)
                if glyphCount == 0 { continue }
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let runFont = (attrs[kCTFontAttributeName] as! CTFont)
                let runIsColor = GlyphAtlas.isColorFont(runFont)

                var glyphs = Array<CGGlyph>(repeating: 0, count: glyphCount)
                var positions = Array<CGPoint>(repeating: .zero, count: glyphCount)
                CTRunGetGlyphs(run, CFRangeMake(0, glyphCount), &glyphs)
                CTRunGetPositions(run, CFRangeMake(0, glyphCount), &positions)
                let shift = CoreTextCellLayout.shiftPx(run)
                let marks = CoreTextCellLayout.markCorrections(run, font: runFont)

                for i in 0..<glyphCount {
                    var g = glyphs[i]
                    var bbox = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(runFont, .default, &g, &bbox, 1)
                    if bbox.isEmpty || bbox.width <= 0.01 || bbox.height <= 0.01 {
                        continue
                    }

                    let gxPx = alignOffsetPx + Float(positions[i].x) + shift
                    let floorX = floorf(gxPx)
                    let subX = gxPx - floorX
                    let gyPx = baselineYPx - Float(positions[i].y) - (marks?[i] ?? 0)

                    let minX = Int(floor(bbox.minX)) - 1
                    let maxX = Int(ceil(bbox.maxX + CGFloat(subX))) + 1
                    let minY = Int(floor(bbox.minY)) - 1
                    let maxY = Int(ceil(bbox.maxY)) + 1
                    let bw = max(1, maxX - minX)
                    let bh = max(1, maxY - minY)

                    if runIsColor {
                        var rgba = Array<UInt8>(repeating: 0, count: bw * bh * 4)
                        guard let ctx = CGContext(
                            data: &rgba,
                            width: bw,
                            height: bh,
                            bitsPerComponent: 8,
                            bytesPerRow: bw * 4,
                            space: rgbSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                        ) else { continue }
                        ctx.setAllowsAntialiasing(true)
                        ctx.setShouldAntialias(true)
                        var pos = CGPoint(x: CGFloat(-minX) + CGFloat(subX), y: CGFloat(-minY))
                        CTFontDrawGlyphs(runFont, &g, &pos, 1, ctx)
                        for row in 0..<bh {
                            for col in 0..<bw {
                                let a = Float(rgba[(row * bw + col) * 4 + 3]) / 255.0
                                if a > 0 {
                                    acc.add(
                                        x: floorX + Float(minX) + Float(col),
                                        y: gyPx - Float(maxY) + Float(row),
                                        alpha: a
                                    )
                                }
                            }
                        }
                    } else {
                        var bitmap = Array<UInt8>(repeating: 0, count: bw * bh)
                        guard let ctx = CGContext(
                            data: &bitmap,
                            width: bw,
                            height: bh,
                            bitsPerComponent: 8,
                            bytesPerRow: bw,
                            space: graySpace,
                            bitmapInfo: CGImageAlphaInfo.none.rawValue
                        ) else { continue }
                        ctx.setAllowsAntialiasing(true)
                        ctx.setShouldAntialias(true)
                        ctx.setAllowsFontSmoothing(false)
                        ctx.setShouldSmoothFonts(false)
                        ctx.setAllowsFontSubpixelPositioning(true)
                        ctx.setShouldSubpixelPositionFonts(true)
                        ctx.setFillColor(gray: 1.0, alpha: 1.0)
                        var pos = CGPoint(x: CGFloat(-minX) + CGFloat(subX), y: CGFloat(-minY))
                        CTFontDrawGlyphs(runFont, &g, &pos, 1, ctx)
                        for row in 0..<bh {
                            for col in 0..<bw {
                                let a = Float(bitmap[row * bw + col]) / 255.0
                                if a > 0 {
                                    acc.add(
                                        x: floorX + Float(minX) + Float(col),
                                        y: gyPx - Float(maxY) + Float(row),
                                        alpha: a
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        return acc.finish()
    }
    #else
    private func layoutGeometry(
        retaining measuredKey: TextShapeKey?,
        intrinsicShapes: IntrinsicTextShapes? = nil,
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool,
        glidePx: Vec2 = .zero,
        keep: TextKeep = .cached,
        countAsRebreak: Bool = true,
        pretty: Bool = false,
        rasterWindow: TextRasterWindow? = nil
    ) -> TextLayoutBox {
        measureRuntimePhaseCost(.text) {
            let scale = max(pixelScale, 1.0)
            let authText = text
            let effectiveMaxW = maxWidth
            let shapeKey = measuredKey ?? TextShapeKey(
                authText: authText,
                spans: spans,
                pills: pills,
                style: style,
                pixelScale: scale,
                fontEpoch: currentFontEpoch,
                languageTag: language,
                maxWidth: effectiveMaxW,
                pretty: pretty,
                defaultSmoothing: smoothing
            )
            if emitGlyphs, let window = rasterWindow, keep != .secret, !authText.isEmpty,
               !Self.needsElision(style, maxWidth: maxWidth) {
                let measured = cachedLayoutBox(for: shapeKey, matchingWidth: maxWidth)
                    ?? layoutKeyed(text: text, spans: spans, pills: pills, style: style, maxWidth: maxWidth,
                                   pixelScale: scale, emitGlyphs: false, keep: keep,
                                   countAsRebreak: countAsRebreak, pretty: pretty)
                if measured.shaped.lineCount > 1, window.lowerY > 0 || window.upperY < measured.shaped.size.y {
                    return paintPortableWindow(measured, in: window, keep: keep, glidePx: glidePx)
                }
            }
            var storageKey = shapeKey
            var upgradeExistingWidth = false
            if keep == .cached, glidePx == .zero, !authText.isEmpty {
                let cached = lock.withLock { () -> TextLayoutBox? in
                    storageKey = layoutStorageKey(for: shapeKey, width: effectiveMaxW)
                    if !emitGlyphs, countAsRebreak, let fitted = reuseMeasuredLine(storageKey, width: effectiveMaxW) {
                        return fitted
                    }
                    guard let box = layoutCache[storageKey], box.matchesDisplayWidth(effectiveMaxW) else { return nil }
                    box.lastUsedCommit = layoutCommitSeq
                    if !emitGlyphs || box.hasGlyphs { return box }
                    upgradeExistingWidth = true
                    return nil
                }
                if let cached {
                    if !emitGlyphs || glyphAtlas.retainPages(cached.desktopPages, since: cached.desktopAtlasResets, glyphs: cached.shaped.glyphs) {
                        return cached
                    }
                    upgradeExistingWidth = true
                }
            }
            var prepared = keep == .cached ? lock.withLock { () -> ShapedText.DesktopParagraph? in
                if let runs = preparedShapeCache[shapeKey.preparationKey] { return runs }
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if countAsRebreak, glidePx == .zero {
                    return layoutCacheIdentity.takeProbe(for: shapeKey)?.shaped.desktopParagraph
                }
                #endif
                return nil
            } : nil
            let reusingRuns = prepared != nil
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            if prepared == nil, keep == .cached { prepared = intrinsicShapes?.paragraphs[shapeKey.preparationKey] }
            #endif
            // A cached measurement may still need glyph atlas placement. That
            // pass reuses the same break, so it is not a new shaping sample.
            let stage = FrameStageEmitter.isTextSampleActive && !authText.isEmpty && !upgradeExistingWidth
                && (prepared == nil || countAsRebreak) ? FrameStageEmitter.enter(.text) : nil
            defer { stage?.end() }
            // Intrinsic width pairs own their shape, but like the display
            // cache they need the full native rich line for the second break.
            let retain: TextKeep = keep == .owned && intrinsicShapes != nil ? .cached : keep
            var box = breakPortable(shapeKey, maxWidth: effectiveMaxW, scale: scale, emitGlyphs: emitGlyphs,
                                    keep: retain, glidePx: glidePx, previousBreak: prepared)
            guard !emitGlyphs || box.hasGlyphs else { return box }
            if keep == .cached {
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                let native = box.shaped.desktopParagraph
                box.shaped.desktopParagraph = nil
                if !countAsRebreak, prepared == nil, let native, let intrinsicShapes {
                    // Line fragments belong to the proposed width. The next proposal only needs
                    // the original paragraphs' advances and native font fallback decisions.
                    intrinsicShapes.paragraphs[shapeKey.preparationKey] = .init(linesByStart: native.linesByStart,
                                                                 fragments: [], ranges: [])
                }
                #endif
                // Probes can reuse a drawn shape at another width without retaining their
                // own layout, native fonts or masks in the shared cache. Same-width paint fills
                // upgrade the existing measured layout slot so subsequent commits reuse its glyphs.
                guard glidePx == .zero && !authText.isEmpty && (countAsRebreak || (emitGlyphs && upgradeExistingWidth)) else { return box }
                lock.withLock {
                    let buffer = countAsRebreak && reusingRuns
                        ? takeBreakBuffer(storageKey, width: effectiveMaxW) : nil
                    let priorLayout = buffer ?? layoutCache[storageKey]
                    if !countAsRebreak {
                        guard let priorLayout, priorLayout.matchesDisplayWidth(effectiveMaxW) else { return }
                    }
                    #if canImport(CRuneDesktopText) && !canImport(CoreText)
                    if let native {
                        preparedShapeCache[shapeKey.preparationKey] = native
                        if countAsRebreak, let priorLayout, !priorLayout.matchesDisplayWidth(effectiveMaxW) {
                            _rebrokenCount += 1
                        }
                    }
                    #endif
                    if priorLayout == nil {
                        if reusingRuns { _rebrokenCount += 1 }
                        else { _shapedCount += 1 }
                    }
                    if let buffer {
                        buffer.replacePortableBreak(with: box)
                        box = buffer
                    }
                    box.lastUsedCommit = layoutCommitSeq
                    box.preparedPass = priorLayout?.preparedPass
                    storeLayout(box, for: storageKey)
                }
            }
            return box
        }
    }

    #if os(WASI) && RUNE_BROWSER_TEXT
    func browserLabelPaint(_ box: TextLayoutBox, restingXPx: Float, fresh: Bool) -> ShapedText? {
        let key = box.shapeKey
        let measured = box.shaped
        guard key.style.wrap == .noWrap, key.pills.isEmpty, measured.lineCount == 1,
              let record = measured.portableLines.first, record.utf8Start == 0,
              let baseline = measured.lineBaselinesPx.first,
              !record.text.isEmpty else { return nil }
        let rgb = GlyphAtlas.browserBaseRGB
        let paintSpans = GlyphPaintSpans(box.spans)
        var result = measured
        result.desktopRestingText = nil
        if !fresh, let previous = lock.withLock({ box.browserPaint }), previous.revision == rasterRevision,
           previous.origin.matches(restingXPx), previous.rgb == rgb, previous.spans == paintSpans,
           glyphAtlas.retainPages(previous.pages, since: previous.resets, glyphs: previous.glyphs) {
            previous.decorations?.apply(to: &result)
            result.glyphs = previous.glyphs
            result.lineGlyphRanges = [0..<previous.glyphs.count]
            return result
        }
        guard let paragraph = measured.desktopParagraph ?? lock.withLock({ preparedShapeCache[key.preparationKey] }),
              let line = paragraph.fragments.first ?? nil,
              let (glyphs, origin) = line.browserLabelGlyphs(record.text, spans: box.spans, inks: box.spanInks, originX: record.originX,
                    baselineY: baseline / box.pixelScale, restingXPx: restingXPx, atlas: glyphAtlas) else { return nil }
        let pages = Set(glyphs.map(\.atlasPage)), resets = glyphAtlas.resets
        var decorations: BrowserLabelDecorations?
        if !box.hasGlyphs, let spans = box.spans,
           spans.contains(where: { $0.underline || $0.strikethrough || $0.background != nil }) {
            let indexed = PortableTextSpans(spans)
            let drawn = BrowserLabelDecorations()
            line.appendDecorations(spans: indexed.entries, index: indexed.index(at:),
                line: record.utf8Start..<(record.utf8Start + record.text.utf8.count),
                rtl: result.lineIsRTL(at: 0), originX: record.originX,
                baselinePx: baseline, style: key.rasterStyle, backgrounds: &drawn.backgrounds,
                underlines: &drawn.underlines, strikethroughs: &drawn.strikethroughs, underlineEnds: &drawn.underlineEnds)
            drawn.backgrounds = Self.mergeContiguousBackgrounds(drawn.backgrounds)
            drawn.apply(to: &result)
            decorations = drawn
        }
        if !fresh && !glyphAtlas.missedThisFrame { lock.withLock { box.browserPaint = (origin, rgb, paintSpans, glyphs, decorations, pages, resets, _rasterRevision) } }
        result.glyphs = glyphs
        result.lineGlyphRanges = [0..<glyphs.count]
        return result
    }
    #endif

    private func paintPortableWindow(_ measured: TextLayoutBox, in window: TextRasterWindow,
                                     keep: TextKeep, glidePx: Vec2) -> TextLayoutBox {
        if let cached = lock.withLock({ measured.windowPaint }),
           cached.window == window, cached.glide == glidePx,
           glyphAtlas.retainPages(cached.box.desktopPages, since: cached.resets, glyphs: cached.box.shaped.glyphs) {
            return cached.box
        }
        let key = measured.shapeKey
        let scale = measured.pixelScale
        let prefetch = window.expanded(for: key.style, spans: key.spans, scale: scale)
        let box: TextLayoutBox
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let prepared = measured.shaped.desktopParagraph ?? lock.withLock { preparedShapeCache[key.preparationKey] }
        var native = lock.withLock { measured.desktopRasterLayout }
        if native == nil, let prepared, key.spans == nil, key.pills.isEmpty, key.style.align != .justified {
            native = DesktopRasterLayout(shaped: measured.shaped, paragraph: prepared)
            lock.withLock { measured.desktopRasterLayout = native }
        }
        if let native {
            let shaped = native.paint(measured.shaped, in: prefetch, scale: scale, glide: glidePx, atlas: glyphAtlas)
            box = TextLayoutBox(shapeKey: key, authText: key.authText, spans: key.spans, pills: key.pills,
                                style: key.style, pixelScale: scale, maxWidth: measured.maxWidth,
                                shaped: shaped, hasGlyphs: true, prepared: nil)
        } else {
            box = breakPortable(key, maxWidth: measured.maxWidth, scale: scale, emitGlyphs: true,
                                keep: keep, glidePx: glidePx, previousBreak: prepared, rasterWindow: prefetch)
        }
        #else
        box = breakPortable(key, maxWidth: measured.maxWidth, scale: scale, emitGlyphs: true,
                            keep: keep, glidePx: glidePx, rasterWindow: prefetch)
        #endif
        let resets = glyphAtlas.resets
        box.rasterWindow = window
        box.desktopPages = Set(box.shaped.glyphs.map(\.atlasPage))
        box.desktopAtlasResets = resets
        guard !glyphAtlas.missedThisFrame else {
            box.hasGlyphs = false
            return box
        }
        lock.withLock {
            measured.lastUsedCommit = layoutCommitSeq
            measured.windowPaint = (window, glidePx, resets, box)
        }
        return box
    }

    #if canImport(CRuneDesktopText) && !canImport(CoreText)
    /// Snapshot export needs the cluster map even on a measured label whose
    /// native lines live only in the shape cache. Never request glyph masks.
    func snapshotParagraph(text: String, spans: [TextSpan], pills: [PillChip], style: TextStyle,
                           maxWidth: Float?, scale: Float) -> ShapedText.DesktopParagraph? {
        let key = TextShapeKey(authText: text, spans: TextSpan.layoutSpans(spans), pills: pills,
                               style: style, pixelScale: scale, fontEpoch: currentFontEpoch, languageTag: language,
                               maxWidth: maxWidth, pretty: style.pretty ?? false, defaultSmoothing: smoothing)
        if let saved = lock.withLock({ preparedShapeCache[key.preparationKey] }) { return saved }
        return shapePortable(text: text, spans: key.spans, pills: pills, style: key.rasterStyle,
                             maxWidth: maxWidth, pixelScale: scale, emitGlyphs: false, nativeFonts: true,
                             pretty: key.pretty, retain: .cached).desktopParagraph
    }
    #endif

    private func breakPortable(_ key: TextShapeKey, maxWidth: Float?, scale: Float, emitGlyphs: Bool,
                               keep: TextKeep, glidePx: Vec2 = .zero, previousBreak: ShapedText.DesktopParagraph? = nil,
                               rasterWindow: TextRasterWindow? = nil) -> TextLayoutBox {
        let shaped: ShapedText
        if Self.needsElision(key.style, maxWidth: maxWidth) {
            shaped = shapeImpl(text: key.authText, spans: key.spans, pills: key.pills, style: key.rasterStyle,
                               maxWidth: maxWidth, pixelScale: scale, emitGlyphs: emitGlyphs, glidePx: glidePx,
                               bypassCache: keep != .cached, skipProvider: keep == .secret)
        } else {
            shaped = shapePortable(text: key.authText, spans: key.spans, pills: key.pills, style: key.rasterStyle,
                                   maxWidth: maxWidth, pixelScale: scale, emitGlyphs: emitGlyphs,
                                   bypassCache: keep == .secret, nativeFonts: true, pretty: key.pretty,
                                   retain: keep, previousBreak: previousBreak, glidePx: glidePx, rasterWindow: rasterWindow)
        }
        let box = TextLayoutBox(shapeKey: key, authText: key.authText, spans: key.spans, pills: key.pills,
                                style: key.style, pixelScale: scale, maxWidth: maxWidth, shaped: shaped,
                                hasGlyphs: emitGlyphs && !glyphAtlas.missedThisFrame, prepared: nil)
        if keep != .secret && emitGlyphs {
            box.desktopAtlasResets = glyphAtlas.resets
            box.desktopPages = Set(shaped.glyphs.map(\.atlasPage))
        }
        return box
    }

    internal func rebreakOwned(_ box: TextLayoutBox, maxWidth: Float?, emitGlyphs: Bool, style: TextStyle? = nil) -> TextLayoutBox? {
        rebreakOwned(box, maxWidth: maxWidth, emitGlyphs: emitGlyphs, style: style, countAsRebreak: true)
    }

    internal func rebreakOwned(_ box: TextLayoutBox, maxWidth: Float?, emitGlyphs: Bool,
                               style: TextStyle? = nil, countAsRebreak: Bool) -> TextLayoutBox? {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        guard box.shaped.desktopParagraph != nil, box.shapeKey.usesSmoothing(smoothing), box.shapeKey.fontEpoch == currentFontEpoch,
              box.shapeKey.languageTag == language else { return nil }
        var key = box.shapeKey.layoutOnly
        if let style { key.style = style }
        let next = measureRuntimePhase(.text) {
            breakPortable(key, maxWidth: maxWidth, scale: box.pixelScale, emitGlyphs: emitGlyphs,
                          keep: .owned, previousBreak: box.shaped.desktopParagraph)
        }
        if countAsRebreak { lock.withLock { _rebrokenCount += 1 } }
        return next.applyingSpanInks(box.spans)
        #else
        return nil
        #endif
    }

    private func shapeCoreImpl(
        text: String, spans: [TextSpan]?, pills: [PillChip], style: TextStyle,
        maxWidth: Float?, pixelScale: Float, emitGlyphs: Bool, glidePx: Vec2 = .zero,
        countRebreak: Bool = false, bypassCache: Bool = false, pretty: Bool = false
    ) -> ShapedText {
        shapePortable(text: text, spans: spans, pills: pills, style: style, maxWidth: maxWidth,
                      pixelScale: pixelScale, emitGlyphs: emitGlyphs, bypassCache: bypassCache,
                      nativeFonts: true, pretty: pretty, glidePx: glidePx)
    }

    public func caretRect(in shaped: ShapedText, utf8Offset: Int, pixelScale: Float) -> SIMD4<Float> {
        caretRectPortable(in: shaped, utf8Offset: utf8Offset, pixelScale: pixelScale)
    }

    public func hitTestUTF8Offset(in shaped: ShapedText, localX: Float, localY: Float, pixelScale: Float) -> Int {
        hitTestUTF8OffsetPortable(in: shaped, localX: localX, localY: localY, pixelScale: pixelScale)
    }

    public func selectionRects(in shaped: ShapedText, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        if !shaped.paragraphSpans.isEmpty {
            return paragraphSelectionRects(in: shaped, utf8Range: utf8Range, pixelScale: pixelScale)
        }
        return selectionRectsPortable(in: shaped, utf8Range: utf8Range, pixelScale: pixelScale)
    }

    internal func selectionRects(in shaped: ShapedText, lines: Range<Int>, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        selectionRectsPortable(in: shaped, lines: lines, utf8Range: utf8Range, pixelScale: pixelScale)
    }

    internal func computeInk(_ text: String, style: TextStyle) -> TextInk? {
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let scale = TextInkAccumulator.oversample
        var ink = TextInkAccumulator()
        var top: Float = 0
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let locale = TextLanguageRegistry.effectiveLanguageTag(for: String(paragraph), chosen: language)
            if let line = DesktopTextLine(text: String(paragraph), start: 0, style: style,
                families: families(), language: locale, scale: scale, selection: localFontSelection,
                scriptFamilies: shapingScriptFamilies(style, locale: locale)) {
                line.addInk(to: &ink, originYPx: top.rounded())
            }
            top += style.resolvedLineHeight * scale
        }
        return ink.finish()
        #else
        return computeInkPortable(text, style: style)
        #endif
    }
    #endif

    /// Visual wrapped line ranges `(utf8Start, utf8End, originY, originX)` for soft-wrap caret motion.
    public func visualLines(in shaped: ShapedText) -> [(utf8Start: Int, utf8End: Int, originY: Float, originX: Float)] {
        #if canImport(CoreText) && canImport(CoreGraphics)
        if !shaped.lineStrings.isEmpty {
            return shaped.lineStrings.map { ($0.utf8Start, $0.utf8Start + $0.text.utf8.count, $0.originY, $0.originX) }
        }
        #endif
        return shaped.portableLines.map { ($0.utf8Start, $0.utf8Start + $0.text.utf8.count, $0.originY, $0.originX) }
    }

    /// Computes which visual line index owns `(utf8Offset, upstream)` in a soft-wrapped `ShapedText`.
    public func visualLineIndex(in shaped: ShapedText, utf8Offset: Int, upstream: Bool) -> Int {
        shaped.lineIndex(forUTF8Offset: utf8Offset, affinity: upstream ? .upstream : .downstream)
    }

    /// Caret rect honoring the preceding or following grapheme at soft wraps and bidi boundaries.
    public func caretRect(in shaped: ShapedText, utf8Offset: Int, upstream: Bool, pixelScale: Float) -> SIMD4<Float> {
        guard shaped.cursorLineCount > 0 else {
            return SIMD4<Float>(0, 0, 1.5, shaped.lineHeight)
        }
        let lineIdx = visualLineIndex(in: shaped, utf8Offset: utf8Offset, upstream: upstream)
        #if canImport(CoreText) && canImport(CoreGraphics)
        if lineIdx < shaped.lineStrings.count {
            let ctRec = shaped.lineStrings[lineIdx]
            let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
            var xPt = ctRec.originX
            if let ctLine = ctRec.ctLine {
                let globalU16 = Self.globalShapedU16Index(in: shaped, lineIdx: lineIdx, authUTF8: utf8Offset, ctLine: ctLine)
                xPt += Float(ctLine.insertionOffset(at: globalU16, upstream: upstream)) / scale
            }
            return SIMD4<Float>(xPt, ctRec.originY, 1.5, shaped.lineBoxHeightPt(lineIdx))
        }
        #endif
        return shaped.portableCaret(on: lineIdx, at: utf8Offset, upstream: upstream)
    }

    // MARK: - Portable (Headless / Linux / Windows / Android / Web) Text Shaping

    internal func measurePortable(
        _ text: String,
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        pills: [PillChip] = [],
        bypassCache: Bool = false,
        nativeFonts: Bool = false,
        pretty: Bool = false
    ) -> Vec2 {
        if text.isEmpty {
            return Vec2(0, Self.specLineHeight(lineCount: 1, lineHeightPt: style.resolvedLineHeight, scale: pixelScale, exact: style.exactLines))
        }
        var effectiveStyle = style
        if effectiveStyle.fontSmoothing == .systemDefault {
            effectiveStyle.fontSmoothing = smoothing
        }
        if maxWidth != nil && effectiveStyle.wrap == .noWrap {
            effectiveStyle.wrap = .wrap
        }
        let key = MeasureKey(
            text: TextUTF8Key(text),
            style: effectiveStyle,
            maxWidthBits: maxWidth.map(\.bitPattern),
            scale100: Int((pixelScale * 100.0).rounded()),
            pillsHash: Self.hashPills(pills),
            fontEpoch: currentFontEpoch, pretty: pretty, bitmapFallback: !nativeFonts
        )
        if !bypassCache {
            lock.lock()
            if let idx = measureCache.index(forKey: key) {
                measureCache.values[idx].usedGeneration = layoutCommitSeq
                let size = measureCache.values[idx].size
                lock.unlock()
                return size
            }
            lock.unlock()
        }

        let shaped = shapePortable(text: text, spans: nil, pills: pills, style: effectiveStyle, maxWidth: maxWidth, pixelScale: pixelScale, emitGlyphs: false, bypassCache: bypassCache, nativeFonts: nativeFonts, pretty: pretty)
        if !bypassCache {
            lock.lock()
            measureMissCount += 1
            if measureCache.count > 4096 {
                measureCache.removeAll(keepingCapacity: true)
            }
            measureCache[key] = (shaped.size, layoutCommitSeq)
            lock.unlock()
        }
        return shaped.size
    }

    private struct PortableTextSpans {
        let entries: [(utf8Range: Range<Int>, span: TextSpan)]

        init(_ spans: [TextSpan]?, scratch: TextShapeScratch? = nil) {
            entries = TextShapeScratch.index(spans, scratch: scratch)
        }

        func index(at byte: Int) -> Int? {
            var lo = 0, hi = entries.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if entries[mid].utf8Range.upperBound <= byte { lo = mid + 1 } else { hi = mid }
            }
            return lo < entries.count && entries[lo].utf8Range.contains(byte) ? lo : nil
        }
    }

    internal func shapePortable(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        bypassCache: Bool = false,
        nativeFonts: Bool = false,
        pretty: Bool = false,
        retain: TextKeep? = nil,
        previousBreak: ShapedText.DesktopParagraph? = nil,
        glidePx: Vec2 = .zero,
        rasterWindow: TextRasterWindow? = nil
    ) -> ShapedText {
        let cold = previousBreak == nil && !text.isEmpty && nativeFonts
        let inline = !pills.isEmpty || !style.spanBoxSpacers.isEmpty || !style.noWrapRanges.isEmpty
        return featureCache.withShapeScratch((cold || inline) && !bypassCache && retain != .secret) {
            shapePortableResolved(
                text: text, spans: spans, pills: pills, style: style, maxWidth: maxWidth, pixelScale: pixelScale,
                emitGlyphs: emitGlyphs, bypassCache: bypassCache, nativeFonts: nativeFonts, pretty: pretty,
                retain: retain, previousBreak: previousBreak, glidePx: glidePx, rasterWindow: rasterWindow,
                scratch: $0
            )
        }
    }

    private func shapePortableResolved(
        text: String,
        spans: [TextSpan]? = nil,
        pills: [PillChip] = [],
        style: TextStyle,
        maxWidth: Float?,
        pixelScale: Float,
        emitGlyphs: Bool = true,
        bypassCache: Bool = false,
        nativeFonts: Bool = false,
        pretty: Bool = false,
        retain: TextKeep? = nil,
        previousBreak: ShapedText.DesktopParagraph? = nil,
        glidePx: Vec2 = .zero,
        rasterWindow: TextRasterWindow? = nil,
        scratch: TextShapeScratch?
    ) -> ShapedText {
        let _ = bypassCache
        let features = style.features.isEmpty ? ShapingFeatures.empty : featureCache.resolve(style.features)
        let normalized = features.stripped
            ? FontFeature.cssList(features.features + [FontFeature("trak", features.tracked ? 1 : 0)])
            : features.css
        let style = normalized == style.features ? style : style.features(normalized)
        let scale = pixelScale > 0 ? max(pixelScale, 0.0625) : 1.0
        let invS = 1.0 / scale
        let lineH = style.resolvedLineHeight
        let codeGapPx = style.codeVerticalGapPx(scale: scale)
        let fullText = spans.map { $0.map(\.text).joined() } ?? text

        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        #if os(Windows) || os(Linux) || (os(WASI) && RUNE_BROWSER_TEXT)
        let fontEpoch = currentFontEpoch
        let faceBoxes = lock.withLock {
            if let cached = desktopFaceBoxes, cached.epoch == fontEpoch { return cached.boxes }
            let boxes = DesktopFaceBoxes()
            desktopFaceBoxes = (fontEpoch, boxes)
            return boxes
        }
        #else
        let faceBoxes = DesktopFaceBoxes()
        #endif
        func blankStrut() -> DesktopTextLine? {
            guard nativeFonts else { return nil }
            return DesktopTextLine(text: " ", start: 0, style: style, families: families(),
                                   language: language, scale: scale, selection: localFontSelection, faceBoxes: faceBoxes)
        }
        #endif
        if fullText.isEmpty {
            let emptyH = Self.specLineHeight(lineCount: 1, lineHeightPt: lineH, scale: scale, exact: style.exactLines)
            let insets = style.blockInsetsPx(at: 0, scale: scale, rtl: style.direction == .rtl) * invS
            let originX = style.direction == .rtl ? max(insets.x, (maxWidth ?? 0) - insets.y) : insets.x
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            let strut = blankStrut()
            let newlinePt = (strut?.strutFontHeightPt ?? 0) / 4
            let baselines = strut.map { [codeGapPx + $0.strutBaselinePx] } ?? []
            #else
            let newlinePt: Float = 0
            let baselines: [Float] = []
            #endif
            let codeGapPt = codeGapPx * invS
            var empty = ShapedText(
                size: Vec2(max(0, insets.x), emptyH + 2 * codeGapPt),
                lineCount: 1,
                lineHeight: lineH,
                glyphs: [],
                underlines: [],
                strikethroughs: [],
                backgrounds: [],
                portableLines: [(0, "", codeGapPt, originX, [0])],
                paragraphNewlinePt: newlinePt,
                lineAdvancesPx: [(0, 0)],
                lineBaselinesPx: baselines
            )
            if codeGapPt > 0 {
                empty.grownLineTopsPt = [codeGapPt]
                empty.grownLineHeightsPt = [lineH]
                empty.grownLineMetricHeightsPt = [lineH]
            }
            return empty
        }
        if previousBreak == nil { recordShapeCall() }

        let languages = ParagraphLanguages(fullText, chosen: language)
        lock.withLock { cjkFallbackState.collectCJKFallbackRequests(in: fullText, languages: languages) }

        let indexedSpans = PortableTextSpans(spans, scratch: scratch)
        let spanEntries = indexedSpans.entries

        let pm = PillMetrics(size: style.size)
        let validPills: [(idx: Int, pill: PillChip)] = {
            guard !pills.isEmpty else { return [] }
            let utf8Len = fullText.utf8.count
            let sorted = pills.enumerated().sorted { $0.element.range.lowerBound < $1.element.range.lowerBound }
            var out: [TextShapeScratch.Pill] = []
            if let scratch { swap(&out, &scratch.pills) }
            out.reserveCapacity(sorted.count)
            var prevEnd = 0
            for (origIdx, p) in sorted {
                let s = p.range.lowerBound
                let e = p.range.upperBound
                guard s >= prevEnd, s < e, e <= utf8Len,
                      InlineIconLayout.isUTF8Boundary(s, in: fullText),
                      InlineIconLayout.isUTF8Boundary(e, in: fullText) else { continue }
                out.append((origIdx, p))
                prevEnd = e
            }
            scratch?.pills = out
            return out
        }()

        var pillRanges = [Range<Int>]()
        if let scratch { swap(&pillRanges, &scratch.pillRanges) }
        pillRanges.append(contentsOf: validPills.lazy.map(\.pill.range))
        scratch?.pillRanges = pillRanges
        let isolateRanges = style.byParagraphStart == nil ? [] : pillRanges
        let barePillStarts = Set(validPills.lazy.filter { $0.pill.isBare }.map { $0.pill.range.lowerBound })
        var leadWidths: [Int: Float] = [:], trailWidths: [Int: Float] = [:]
        var portableSpanBoxPadPx: Float = 0
        for (_, pill) in validPills {
            let room = pm.spacersPx(for: pill, scale: scale)
            leadWidths[pill.range.lowerBound, default: 0] += room.lead / scale
            if room.trail > 0 {
                trailWidths[pill.range.upperBound, default: 0] += room.trail / scale
            }
        }
        for sb in style.spanBoxSpacers {
            let lo = min(max(0, Int(clamping: sb.start)), fullText.utf8.count)
            let hi = min(max(lo, Int(clamping: sb.end)), fullText.utf8.count)
            guard lo < hi, InlineIconLayout.isUTF8Boundary(lo, in: fullText),
                  InlineIconLayout.isUTF8Boundary(hi, in: fullText) else { continue }
            let leftPx = PillMetrics.spacerPx(sb.style.padLeft, scale: scale)
            let rightPx = PillMetrics.spacerPx(sb.style.padRight, scale: scale)
            if !sb.style.isOpenStart && leftPx > 0 {
                leadWidths[lo, default: 0] += leftPx / scale
                portableSpanBoxPadPx += leftPx
            }
            if !sb.style.isOpenEnd && rightPx > 0 {
                trailWidths[hi, default: 0] += rightPx / scale
                portableSpanBoxPadPx += rightPx
            }
        }
        for ib in style.inlineBoxSpacers {
            let at = min(max(0, ib.offset), fullText.utf8.count)
            if ib.box.width > 0 {
                if at == fullText.utf8.count {
                    trailWidths[at, default: 0] += ib.box.width
                } else {
                    leadWidths[at, default: 0] += ib.box.width
                }
            }
        }
        func leadExtra(atUTF8 offset: Int) -> Float { leadWidths.isEmpty ? 0 : (leadWidths[offset] ?? 0) }
        func trailExtra(endingAtUTF8 offset: Int) -> Float { trailWidths.isEmpty ? 0 : (trailWidths[offset] ?? 0) }
        func pillContaining(_ start: Int, _ end: Int) -> (idx: Int, pill: PillChip)? {
            guard !validPills.isEmpty else { return nil }
            let i = partitionPoint(validPills) { $0.pill.range.upperBound <= start }
            guard i < validPills.count, validPills[i].pill.range.lowerBound <= start,
                  end <= validPills[i].pill.range.upperBound else { return nil }
            return validPills[i]
        }

        func spanAt(utf8Offset: Int) -> TextSpan? {
            indexedSpans.index(at: utf8Offset).map { spanEntries[$0].span }
        }

        let typography = RunTypography(text: fullText, spans: spans, style: style, tracked: features.tracked)

        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let nativeFamilies = families()
        let selection = localFontSelection
        let scriptFamilies = ParagraphScriptFamilies(languages, system: self, style: style)
        // Foreground, background and decoration ranges paint over the same shaped
        // run. Only font changes and inline metric boxes require grouping graphemes.
        let needsSpanFonts = spanEntries.contains {
            let span = $0.span
            return span.monospace || span.size != nil || (span.italic && !style.italic) ||
                (span.weight ?? style.weight) != style.weight
        }
        let cutsCodePadding = !style.family.isMonospace && spanEntries.contains { $0.span.monospace }
        let hasDecorations = spanEntries.contains { $0.span.background != nil || $0.span.underline || $0.span.strikethrough }
        let tabs = DesktopTabStops(fullText, tabColumns: style.monoTabColumns) { byte in
            if let family = typography.at(byte)?.spanFamily { return family.isMono }
            return style.family.isMonospace || spanAt(utf8Offset: byte)?.monospace == true
        }
        var nativeWidths: DesktopTextLine.Cells?
        var paragraphLayouts: [Int: (text: String, line: DesktopTextLine)] = [:]
        var isolateParagraphs = Set<Int>()
        func desktopLine(_ text: String, start: Int, rtl: Bool? = nil,
                         paragraph: Int? = nil, stretch: ((Character, Int) -> Float)? = nil) -> DesktopTextLine? {
            guard nativeFonts else { return nil }
            var lineStyle = style
            if let rtl { lineStyle.direction = rtl ? .rtl : .ltr }
            return DesktopTextLine(text: text, start: start, style: lineStyle, families: nativeFamilies,
                language: languages.tag(at: start), scale: scale, selection: selection,
                scriptFamilies: scriptFamilies.at(start),
                faceBoxes: faceBoxes, cutsCodePadding: cutsCodePadding, pillRanges: pillRanges, tabs: tabs,
                typography: typography, span: needsSpanFonts ? spanAt(utf8Offset:) : nil, stretch: stretch, extra: leadWidths.isEmpty && trailWidths.isEmpty ? nil : { byte, end in
                    (leadExtra(atUTF8: byte), trailExtra(endingAtUTF8: end))
                }, replaced: validPills.isEmpty ? nil : { first, last in
                    pillContaining(first, last)?.pill.inlineImage != nil
                }, displayContext: displayContext, isolateOrder: paragraph.flatMap { index in
                    isolateParagraphs.contains(index) ? paragraphLayouts[index]?.line.cells : nil
                }, scratch: scratch, systemSmoothing: smoothing)
        }
        #endif
        func charAdvance(_ ch: Character, atUTF8 utf8Offset: Int) -> Float {
            if let (_, pill) = pillContaining(utf8Offset, utf8Offset + ch.utf8.count), pill.inlineImage != nil {
                return 0
            }
            let tracking = typography.spacing(utf8Offset, ch, default: style.letterSpacing)
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            if let cell = nativeWidths?[utf8Offset], cell.character == ch {
                return cell.advance + tracking
            }
            if nativeFonts, let replacement = desktopLine(String(ch), start: utf8Offset)?.cells[utf8Offset] {
                return replacement.advance + tracking
            }
            #endif
            let match = spanAt(utf8Offset: utf8Offset)
            let isMono = typography.at(utf8Offset)?.spanFamily?.isMono
                ?? (match?.monospace == true || style.family.isMonospace)
            let fontSz = match?.size ?? style.size
            if isMono, let width = MonoCells.count(ch) {
                let cell = PortableGlyphFont.advanceRatio(for: "0", mono: true) * fontSz + tracking
                if cell > 0 { return Float(width) * cell }
            }
            let count = ch.unicodeScalars.count
            let scalarSum = ch.unicodeScalars.reduce(Float(0)) { acc, scalar in
                acc + PortableGlyphFont.advanceRatio(for: scalar, mono: isMono) * fontSz
            }
            return scalarSum + (count > 0 ? tracking : 0)
        }

        // Split into raw lines on '\n' and wrap/ellipsis if requested.
        var lines: [(utf8Start: Int, text: String, width: Float, isRTL: Bool, isParaLast: Bool, insets: SIMD2<Float>, paraStart: Int)] = []
        var totalFitSpacing: [Int: Float] = [:]
        let totalFit = TotalFit.eligible(fullText, style: style)
        let totalFitRanges = totalFit ? TextNoWrap.sanitize(style.noWrapRanges + pillRanges, in: fullText) : []
        var portableTruncated = false
        let rawParagraphs = fullText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let ownedPlainParagraph = retain == .owned && rawParagraphs.count == 1 && spanEntries.isEmpty
            && pills.isEmpty && style.wrap == .wrap && style.maxLines == 0
        let keepNativeParagraph = (retain == .cached || ownedPlainParagraph || previousBreak != nil)
            && retain != .secret && !bypassCache && nativeFonts
        let retained = keepNativeParagraph ? previousBreak : nil
        #endif
        var previousDirection: Bool?
        for (pIdx, slice) in rawParagraphs.enumerated() {
            let cursorUTF8 = fullText.utf8.distance(from: fullText.startIndex, to: slice.startIndex)
            let para = String(slice)
            let isolated = MarkedPillText(para, start: cursorUTF8, ranges: isolateRanges)
            let isRTL = Self.paragraphIsRTL(isolated?.text ?? para, style: style, previous: &previousDirection) ?? false
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            let paragraphLayout = retained?.linesByStart[cursorUTF8] ?? desktopLine(para, start: cursorUTF8, rtl: isRTL)
            if let paragraphLayout {
                paragraphLayouts[cursorUTF8] = (para, paragraphLayout)
                // A line break can separate LRI/RLI/FSI from its PDI. Keep the resolved
                // paragraph order across the break, including neutral spaces at either end.
                if style.wrap == .wrap, !style.isByteOrder, validPills.isEmpty, para.utf8.contains(0xe2),
                   para.unicodeScalars.contains(where: { (0x2066...0x2068).contains($0.value) }) {
                    isolateParagraphs.insert(cursorUTF8)
                }
            }
            nativeWidths = paragraphLayout?.cells
            #endif
            let insets = style.blockInsetsPx(at: pIdx, scale: scale, rtl: isRTL) * invS
            let availableWidth = maxWidth.map { max(invS, $0 - insets.x - insets.y) }
            let lineRule = style.layoutOfLine(pIdx)
            if para.isEmpty {
                lines.append((cursorUTF8, "", 0, isRTL, true, insets, cursorUTF8))
            } else if style.wrap == .wrap, !lineRule.nowrap, let maxW = availableWidth {
                let firstIndent = style.lineIndentPx(pIdx, continuation: false, scale: scale) * invS
                var continuation = style.lineIndentPx(pIdx, continuation: true, scale: scale) * invS
                if !style.hangingIndent.isNone {
                    continuation += HangingIndentLayout.portablePt(style.hangingIndent, paragraph: para, scale: scale) { ch, local in
                        let byte = cursorUTF8 + local
                        return leadExtra(atUTF8: byte) + charAdvance(ch, atUTF8: byte) + trailExtra(endingAtUTF8: byte + ch.utf8.count)
                    }
                }
                let hangPt = continuation - firstIndent
                if totalFit, let fitted = TotalFit.lines(
                    para, width: maxW, continuationWidth: max(invS, maxW - hangPt),
                    style: style, rtl: isRTL, base: cursorUTF8, utf16: false,
                    protected: totalFitRanges, documentEligible: totalFit, advance: { ch, start, end in
                        leadExtra(atUTF8: start) + charAdvance(ch, atUTF8: start) + trailExtra(endingAtUTF8: end)
                    }
                ) {
                    for (i, part) in fitted.enumerated() {
                        totalFitSpacing[part.start] = part.spacing
                        let lineInsets = i == 0 ? insets : SIMD2(insets.x + hangPt, insets.y)
                        lines.append((part.start, part.text, part.natural, false, i == fitted.count - 1, lineInsets, cursorUTF8))
                    }
                    continue
                }
                let usePretty = pretty && !isRTL && style.align != .justified && style.maxLines == 0
                    && !style.family.isMonospace && !containsStrongRTL(para)
                    && style.lineLayouts.isEmpty && style.paragraphBlocks.allSatisfy { $0 == .paragraph }
                let wrapped = PrettyLineBreaker.wrap(para, width: maxW, fontSize: style.size,
                    wrapAnywhere: style.wrapAnywhere, pretty: usePretty, utf8Start: cursorUTF8,
                    pillRanges: pillRanges, barePillStarts: barePillStarts, noWrapRanges: style.noWrapRanges,
                    firstIndent: firstIndent, continuationIndent: continuation, pixel: invS) { ch, local in
                    let byte = cursorUTF8 + local
                    return (charAdvance(ch, atUTF8: byte), leadExtra(atUTF8: byte),
                            trailExtra(endingAtUTF8: byte + ch.utf8.count))
                }
                for (i, line) in wrapped.enumerated() {
                    let lineInsets = (i > 0 && hangPt != 0) ? (isRTL ? SIMD2(insets.x, insets.y + hangPt) : SIMD2(insets.x + hangPt, insets.y)) : insets
                    lines.append((cursorUTF8 + line.start, line.text, line.width, isRTL, i == wrapped.count - 1, lineInsets, cursorUTF8))
                }
            } else if style.wrap == .ellipsis, let maxW = availableWidth, maxW > 0 {
                let chars = Array(para)
                var chStarts = [Int]()
                chStarts.reserveCapacity(chars.count + 1)
                var chWidths = [Float]()
                chWidths.reserveCapacity(chars.count)
                var u = cursorUTF8
                var totalParaW: Float = 0
                for ch in chars {
                    let chBytes = ch.utf8.count
                    let w = leadExtra(atUTF8: u) + charAdvance(ch, atUTF8: u) + trailExtra(endingAtUTF8: u + chBytes)
                    chStarts.append(u)
                    chWidths.append(w)
                    totalParaW += w
                    u += chBytes
                }
                chStarts.append(u)
                if totalParaW <= maxW + 0.5 * invS {
                    lines.append((cursorUTF8, para, totalParaW, isRTL, true, insets, cursorUTF8))
                } else {
                    portableTruncated = true
                    let ellW = charAdvance("…", atUTF8: cursorUTF8)
                    let budget = max(0, maxW - ellW)
                    var outStr = "…"
                    var outW = ellW
                    switch style.elide {
                    case .end:
                        var endIdx = 0
                        var wSum: Float = 0
                        while endIdx < chars.count && wSum + chWidths[endIdx] <= budget {
                            wSum += chWidths[endIdx]
                            endIdx += 1
                        }
                        while endIdx > 0 && chars[endIdx - 1].isWhitespace {
                            endIdx -= 1
                            wSum -= chWidths[endIdx]
                        }
                        outStr = String(chars[0..<endIdx]) + "…"
                        outW = wSum + ellW
                    case .head:
                        var startIdx = chars.count
                        var wSum: Float = 0
                        while startIdx > 0 && wSum + chWidths[startIdx - 1] <= budget {
                            startIdx -= 1
                            wSum += chWidths[startIdx]
                        }
                        while startIdx < chars.count && chars[startIdx].isWhitespace {
                            wSum -= chWidths[startIdx]
                            startIdx += 1
                        }
                        outStr = "…" + String(chars[startIdx..<chars.count])
                        outW = ellW + wSum
                    case .middle:
                        var bestHead = 0
                        var bestTail = chars.count
                        var bestW = ellW
                        var lo = 0
                        var hi = chars.count
                        while lo <= hi {
                            let mid = (lo + hi) / 2
                            var h = mid - mid / 2
                            var t = chars.count - mid / 2
                            while h > 0 && chars[h - 1].isWhitespace { h -= 1 }
                            while t < chars.count && chars[t].isWhitespace { t += 1 }
                            let wH = chWidths[0..<h].reduce(0, +)
                            let wT = chWidths[t..<chars.count].reduce(0, +)
                            if wH + wT <= budget {
                                bestHead = h
                                bestTail = t
                                bestW = wH + ellW + wT
                                lo = mid + 1
                            } else {
                                hi = mid - 1
                            }
                        }
                        outStr = String(chars[0..<bestHead]) + "…" + String(chars[bestTail..<chars.count])
                        outW = bestW
                    }
                    lines.append((cursorUTF8, outStr, outW, isRTL, true, insets, cursorUTF8))
                }
            } else {
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if style.wrap == .noWrap, style.maxLines == 0, let paragraphLayout {
                    lines.append((cursorUTF8, para, paragraphLayout.width, isRTL, true, insets, cursorUTF8))
                    continue
                }
                #endif
                var w: Float = 0
                var charUTF8 = cursorUTF8
                for ch in para {
                    let chBytes = ch.utf8.count
                    w += leadExtra(atUTF8: charUTF8) + charAdvance(ch, atUTF8: charUTF8) + trailExtra(endingAtUTF8: charUTF8 + chBytes)
                    charUTF8 += chBytes
                }
                lines.append((cursorUTF8, para, w, isRTL, true, insets, cursorUTF8))
            }
        }
        if lines.isEmpty {
            lines = [(0, "", 0, false, true, .zero, 0)]
        }
        if style.maxLines > 0 && lines.count > style.maxLines {
            lines = Array(lines.prefix(style.maxLines))
            var last = lines[style.maxLines - 1]
            let ellW = charAdvance("…", atUTF8: last.utf8Start)
            var trimmed = last.text
            while let c = trimmed.last, c.isWhitespace { trimmed.removeLast() }
            if let maxWidth, maxWidth > 0 {
                let maxW = max(invS, maxWidth - last.insets.x - last.insets.y)
                var curW: Float = 0
                var charUTF8 = last.utf8Start
                var kept = ""
                for ch in trimmed {
                    let chBytes = ch.utf8.count
                    let chW = leadExtra(atUTF8: charUTF8) + charAdvance(ch, atUTF8: charUTF8) + trailExtra(endingAtUTF8: charUTF8 + chBytes)
                    if curW + chW + ellW > maxW { break }
                    kept.append(ch)
                    curW += chW
                    charUTF8 += chBytes
                }
                while let c = kept.last, c.isWhitespace {
                    let chW = charAdvance(c, atUTF8: last.utf8Start)
                    kept.removeLast()
                    curW = max(0, curW - chW)
                }
                last.text = kept + "…"
                last.width = curW + ellW
            } else {
                last.text = trimmed + "…"
                last.width += ellW
            }
            last.isParaLast = true
            lines[style.maxLines - 1] = last
            portableTruncated = true
        }

        // Resolve the same code-run boundaries as the CoreText path, including wrapped
        // continuations and blank paragraphs. The gap also moves raster-window culling.
        var grownBoxes: [InlineCodeBox.LineBox] = []
        var grownExtraPt: Float = 0
        if codeGapPx > 0 {
            var paragraph = 0
            let paragraphs = lines.map { line in
                defer { if line.isParaLast { paragraph += 1 } }
                return paragraph
            }
            grownBoxes = CodeBlockLayout.uniformBoxes(count: lines.count, lineHeightPx: lineH * scale)
            let extra = CodeBlockLayout.applyVerticalGaps(
                &grownBoxes, paragraphs: paragraphs, blocks: style.paragraphBlocks, gapPx: codeGapPx)
            grownExtraPt = extra * invS
        }

        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        let canDeferMeasureFragments = !typography.adjustsHeight && !emitGlyphs && retain != .owned && validPills.isEmpty && !portableTruncated
            && style.inlineBoxSpacers.isEmpty && style.spanBoxSpacers.isEmpty
            && style.align != .justified && tabs.isEmpty && !style.wrapAnywhere
        let hasInlineHeightSpans = needsSpanFonts && spanEntries.contains { $0.span.monospace || $0.span.size != nil }
        var lineParaLayouts: [DesktopTextLine?] = []
        lineParaLayouts.reserveCapacity(lines.count)
        var desktopLines: [DesktopTextLine?] = []
        desktopLines.reserveCapacity(lines.count)
        var lineGrowth: [(over: Float, under: Float)] = []
        lineGrowth.reserveCapacity(lines.count)
        for (index, item) in lines.enumerated() {
            let paraLine = paragraphLayouts[item.paraStart]?.line
            lineParaLayouts.append(paraLine)
            if let paragraph = paragraphLayouts[item.utf8Start], paragraph.text == item.text {
                desktopLines.append(paragraph.line)
                lineGrowth.append(paragraph.line.growth)
                continue
            }
            // A new width can leave some exact byte ranges in place. Their glyph order,
            // font fallback and masks remain valid for the same shape key.
            if let retained, retained.fragments.indices.contains(index), let fragment = retained.fragments[index],
               retained.ranges[index] == item.utf8Start..<(item.utf8Start + item.text.utf8.count) {
                desktopLines.append(fragment)
                lineGrowth.append(fragment.growth)
                continue
            }
            // During pure layout measurement (`emitGlyphs == false`), an LTR wrapped line
            // already has exact character advances, strut metrics, and inline-box growth in its
            // whole-paragraph layout; avoid building a separate native DirectWrite layout per
            // wrapped line until the line is actually painted.
            if canDeferMeasureFragments, !item.isRTL, let paraLine, !paraLine.cells.hasRTL {
                desktopLines.append(nil)
                if hasInlineHeightSpans {
                    let range = item.utf8Start..<(item.utf8Start + item.text.utf8.count)
                    lineGrowth.append(paraLine.inlineGrowth(for: range, spans: spanEntries,
                        cutsCodePadding: cutsCodePadding, style: style, faceBoxes: faceBoxes))
                } else {
                    lineGrowth.append((0, 0))
                }
                continue
            }
            // When painting into a vertical raster window, lines completely outside the window
            // only need their layout geometry (from `paraLine`), not a native per-line raster layout.
            if emitGlyphs, let rasterWindow, validPills.isEmpty, !portableTruncated,
               style.align != .justified, tabs.isEmpty, !item.isRTL,
               let paraLine, !paraLine.cells.hasRTL, !hasInlineHeightSpans, !typography.adjustsHeight {
                let estTop = grownBoxes.isEmpty ? Float(index) * lineH : grownBoxes[index].topPx * invS
                if estTop + lineH * 2 < rasterWindow.lowerY || estTop - lineH > rasterWindow.upperY {
                    desktopLines.append(nil)
                    lineGrowth.append((0, 0))
                    continue
                }
            }
            let built = desktopLine(item.text, start: item.utf8Start, rtl: item.isRTL, paragraph: item.paraStart)
            desktopLines.append(built)
            lineGrowth.append(built?.growth ?? (over: 0, under: 0))
        }
        for i in lines.indices {
            if let line = desktopLines[i] { lines[i].width = line.width }
        }
        let strutLine = desktopLines.lazy.compactMap { $0 }.first ?? paragraphLayouts.values.first?.line ?? blankStrut()
        let strutBaselinePx = strutLine?.strutBaselinePx ?? lineH * scale * 0.78
        #else
        let strutBaselinePx = lineH * scale * 0.78
        var lineGrowth = [(over: Float, under: Float)](repeating: (0, 0), count: lines.count)
        #endif

        var runBaselines: [RunBaseline] = []
        if typography.adjustsHeight {
            for (index, item) in lines.enumerated() {
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if let line = desktopLines[index] {
                    runBaselines.append(contentsOf: line.runBaselines)
                    continue
                }
                #endif
                // Bitmap-only targets use the portable font's proportional strut.
                var metrics = LineTypography(style: style, scale: scale)
                var byte = item.utf8Start
                for ch in item.text {
                    let next = byte + ch.utf8.count
                    let size = spanAt(utf8Offset: byte)?.size ?? style.size
                    let relativePx = style.size > 0 ? lineH * scale * size / style.size : lineH * scale
                    metrics.add(range: byte..<next, ascent: size * scale * 0.78,
                        descent: size * scale * 0.22, relativePx: relativePx, overrides: typography)
                    byte = next
                }
                let placed = metrics.place(strutOver: strutBaselinePx)
                lineGrowth[index] = placed.growth
                runBaselines.append(contentsOf: placed.baselines)
            }
        }
        for (_, pill) in validPills {
            guard let image = pill.inlineImage else { continue }
            let offset = pill.range.lowerBound
            let i = partitionPoint(lines) { $0.utf8Start <= offset } - 1
            guard i >= 0, i < lines.count, offset < lines[i].utf8Start + lines[i].text.utf8.count else { continue }
            InlineIconLayout.includeInlineHeight(image, scale: scale, baselinePx: strutBaselinePx,
                lineHeightPx: lineH * scale, growth: &lineGrowth[i])
        }
        if lineGrowth.contains(where: { $0.over != 0 || $0.under != 0 }) {
            let lineHeightPx = lineH * scale
            var boxes = InlineCodeBox.lineBoxes(growth: lineGrowth, lineHeightPx: lineHeightPx)
            for i in grownBoxes.indices {
                let gap = grownBoxes[i].topPx - Float(i) * lineHeightPx
                boxes.lines[i].topPx += gap
                boxes.lines[i].bottomPx += gap
            }
            grownBoxes = boxes.lines
            grownExtraPt += (boxes.heightPx - Float(lines.count) * lineHeightPx) * invS
        }

        let alignmentWidth: Float
        if let maxWidth, style.wrap == .wrap || style.hasBlockInsets {
            alignmentWidth = maxWidth
        } else {
            let widest = lines.reduce(Float(0)) { max($0, $1.insets.x + $1.width) }
            alignmentWidth = max(maxWidth ?? 0, TextBoxGeometry.boxWidth(maxLineWidthPt: widest, scale: scale))
        }
        var fittedWidth: Float = 0
        let totalH = Self.specLineHeight(lineCount: max(1, lines.count), lineHeightPt: lineH, scale: scale,
                                         exact: style.exactLines, extraPt: grownExtraPt)

        var glyphs: [PositionedGlyph] = []
        if emitGlyphs { glyphs.reserveCapacity(fullText.utf8.count) }
        var underlines: [SIMD4<Float>] = []
        var strikethroughs: [SIMD4<Float>] = []
        var rawBackgrounds: [(SIMD4<Float>, Color)] = []
        var underlineEnds: [Float] = []
        var pillChipsOut: [ShapedText.PillChipQuad] = []
        var inlineIconsOut: [ShapedText.InlineIconQuad] = []
        var lineRecords: [(utf8Start: Int, text: String, originY: Float, originX: Float, charOffsets: [Float])] = []
        lineRecords.reserveCapacity(lines.count)
        var bidiCells: [Int: [PortableCaretCell]] = [:]
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        var highlightFaces: [HighlightFaceRange] = []
        let restingText = emitGlyphs ? DesktopRestingText(glide: glidePx, cache: !bypassCache, rasterWindow: rasterWindow, atlas: glyphAtlas) : nil
        #endif
        var lineGlyphRanges: [Range<Int>] = []
        lineGlyphRanges.reserveCapacity(lines.count)

        var baselinesPx: [Float] = []
        baselinesPx.reserveCapacity(lines.count)
        var lineAdvancesPx: [(widthPx: Float, trailingWsPx: Float)] = []
        lineAdvancesPx.reserveCapacity(lines.count)
        for (idx, item) in lines.enumerated() {
            let lineStartGlyphIdx = glyphs.count
            let lineTopPx = grownBoxes.isEmpty ? Float(idx) * lineH * scale : grownBoxes[idx].topPx
            let originY = lineTopPx * invS
            let boxHeightPt = grownBoxes.isEmpty ? lineH : (grownBoxes[idx].bottomPx - lineTopPx) * invS
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            let baselinePx = lineTopPx.rounded() + strutBaselinePx + lineGrowth[idx].over
            #else
            let baselinePx = lineTopPx + strutBaselinePx + lineGrowth[idx].over
            #endif
            baselinesPx.append(baselinePx)
            let baselineOffset = baselinePx * invS - originY
            let insetRight = maxWidth == nil ? 0 : item.insets.y
            let availableWidth = max(0, alignmentWidth - item.insets.x - insetRight)
            var hanging: Float = 0
            let lineEnd = item.utf8Start + item.text.utf8.count
            var visibleEnd = lineEnd
            var spaces = 0
            func expands(_ character: Character) -> Bool { character == " " || character == "\u{00A0}" }
            if style.wrap == .wrap, maxWidth != nil {
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                nativeWidths = desktopLines[idx]?.cells ?? lineParaLayouts[idx]?.cells
                #endif
                // Keep terminal whitespace at its authored advance, beyond the visible edge.
                // A following inline box stops the whitespace from hanging.
                var end = item.text.endIndex
                while end > item.text.startIndex {
                    let previous = item.text.index(before: end)
                    let ch = item.text[previous]
                    guard ch == " " || ch == "\t" || ch == "\u{3000}",
                          trailExtra(endingAtUTF8: visibleEnd) == 0 else { break }
                    let start = visibleEnd - ch.utf8.count
                    #if canImport(CRuneDesktopText) && !canImport(CoreText)
                    if let cell = nativeWidths?[start], cell.isRTL != item.isRTL { break }
                    #endif
                    hanging += charAdvance(ch, atUTF8: start)
                    visibleEnd = start
                    end = previous
                    if leadExtra(atUTF8: start) > 0 { break }
                }
                if item.isParaLast {
                    // Before a hard break or the end of the text, only the overflowing
                    // part of preserved whitespace hangs. Soft breaks hang it in full.
                    hanging = min(hanging, max(0, item.width - availableWidth))
                } else if style.align == .justified {
                    spaces = item.text[..<end].count(where: expands)
                }
            }
            let fitted = item.width - hanging
            let free = availableWidth - fitted
            let spacing = portableTruncated && idx == lines.count - 1 ? nil : totalFitSpacing[item.utf8Start]
            if spacing != nil && item.isParaLast {
                spaces = item.text.count(where: expands)
            }
            let extraPerSpace = spacing ?? (spaces > 0 ? max(0, free) / Float(spaces) : 0)
            fittedWidth = max(fittedWidth, item.insets.x + fitted + (spacing ?? 0) * Float(spaces))
            func stretch(_ ch: Character, at byte: Int) -> Float {
                guard extraPerSpace != 0, byte < visibleEnd else { return 0 }
                return expands(ch) ? extraPerSpace : 0
            }
            let flushOffset: Float
            if free <= 0 {
                flushOffset = item.isRTL ? free : 0
            } else {
                switch style.align {
                case .leading: flushOffset = item.isRTL ? free : 0
                case .center: flushOffset = free * 0.5
                case .trailing: flushOffset = item.isRTL ? 0 : free
                case .justified: flushOffset = item.isRTL && extraPerSpace == 0 ? free : 0
                }
            }
            let originX = item.insets.x + flushOffset - (item.isRTL ? hanging : 0)

            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            let native = extraPerSpace != 0
                ? desktopLine(item.text, start: item.utf8Start, rtl: item.isRTL, paragraph: item.paraStart, stretch: stretch) : desktopLines[idx]
            let paintNative = emitGlyphs && (native?.hasVisibleInk(in: rasterWindow, baselinePx: baselinePx, glide: glidePx) ?? false)
            var nativeColors: [Int: Color] = [:]
            nativeWidths = native?.cells
            let metricLine = native ?? lineParaLayouts[idx]
            metricLine?.appendHighlightFaces(in: item.utf8Start..<lineEnd, to: &highlightFaces)
            if (emitGlyphs || retain == .owned), let native, hasDecorations {
                native.appendDecorations(spans: spanEntries, index: indexedSpans.index(at:),
                    line: item.utf8Start..<lineEnd, rtl: item.isRTL, originX: originX,
                    baselinePx: baselinePx, style: style, backgrounds: &rawBackgrounds, underlines: &underlines,
                    strikethroughs: &strikethroughs, underlineEnds: &underlineEnds)
            }
            if let native, !native.leadingMarkers.isEmpty || !native.trailingMarkers.isEmpty || native.cells.hasRTL
                || !style.inlineBoxSpacers.isEmpty || !style.spanBoxSpacers.isEmpty {
                var cells = native.cells.values.map { cell in
                    PortableCaretCell(range: cell.byte..<cell.byteEnd, left: cell.left,
                                      width: cell.advance + stretch(cell.character, at: cell.byte),
                                      rtl: cell.isRTL, space: cell.character == " " || cell.character == "\u{A0}")
                }
                // A marker occupies space in the visual line and one insertion point
                // in the authored text. Clicking anywhere inside it selects that point.
                for (byte, marker) in native.leadingMarkers {
                    cells.append(.init(range: byte..<byte, left: marker.left, width: marker.width,
                                       rtl: marker.rtl, space: false, pillEdge: .leading))
                }
                for (byte, marker) in native.trailingMarkers {
                    cells.append(.init(range: byte..<byte, left: marker.left, width: marker.width,
                                       rtl: marker.rtl, space: false, pillEdge: .trailing))
                }
                // Plain inline children and padded span boxes have no pill run to create a
                // marker. Keep their insertion points separate from the glyphs. At the seam
                // of adjacent boxes a caret can include padding from *both* sides, while
                // each painted box extends only to the end of its own padding.
                if !style.inlineBoxSpacers.isEmpty || !style.spanBoxSpacers.isEmpty {
                    for cell in native.cells.values {
                        let start = cell.byte, end = cell.byteEnd
                        let lead = leadExtra(atUTF8: start), trail = trailExtra(endingAtUTF8: end)
                        let x1 = cell.left + cell.advance + stretch(cell.character, at: start)
                        if lead > 0 && native.leadingMarkers[start] == nil {
                            cells.append(.init(range: start..<start, left: cell.isRTL ? x1 : cell.left - lead,
                                               width: lead, rtl: cell.isRTL, space: false, pillEdge: .leading))
                        }
                        if trail > 0 && native.trailingMarkers[end] == nil {
                            cells.append(.init(range: end..<end, left: cell.isRTL ? cell.left - trail : x1,
                                               width: trail, rtl: cell.isRTL, space: false, pillEdge: .trailing))
                        }
                    }
                }
                bidiCells[idx] = cells.sorted { ($0.left, $0.range.lowerBound) < ($1.left, $1.range.lowerBound) }
            }
            if !emitGlyphs, validPills.isEmpty, let native {
                // The native shaper already mapped every grapheme onto the authored UTF-8.
                // Interior bytes use its leading caret. At a shared boundary the following
                // cell supplies the caret, including at a change in writing direction.
                func mappedOffsets() -> [Float] {
                    #if os(WASI)
                    if let offsets = native.cells.measuredOffsets { return offsets }
                    #endif
                    var offsets = Array(repeating: Float.zero, count: item.text.utf8.count + 1)
                    for cell in native.cells.values {
                        let first = cell.byte - item.utf8Start, end = cell.byteEnd - item.utf8Start
                        for byte in first..<end { offsets[byte] = cell.caret }
                        if cell.byteEnd == lineEnd { offsets[end] = cell.endCaret }
                    }
                    return offsets
                }
                let offsets = mappedOffsets()
                lineRecords.append((item.utf8Start, item.text, originY, originX, offsets))
                lineGlyphRanges.append(lineStartGlyphIdx..<lineStartGlyphIdx)
                lineAdvancesPx.append(((item.width + extraPerSpace * Float(spaces)) * scale, hanging * scale))
                continue
            }
            if emitGlyphs, validPills.isEmpty, let native, !native.cells.hasRTL {
                let textBytes = item.text.utf8.count
                var offsets = Array(repeating: Float.zero, count: textBytes + 1)
                let baselineY = baselinePx * invS
                let hasSpans = !spanEntries.isEmpty
                var spanCursor = hasSpans ? partitionPoint(spanEntries) { $0.utf8Range.upperBound <= item.utf8Start } : 0
                var lineTileCache = DesktopTextLine.LineTileCache()
                withUnsafeMutablePointer(to: &lineTileCache) { cachePtr in
                    for cell in native.cells.values {
                        let chStart = cell.byte
                        let chEnd = cell.byteEnd
                        if paintNative {
                            var spanColor: Color? = nil
                            if hasSpans {
                                while spanCursor < spanEntries.count && spanEntries[spanCursor].utf8Range.upperBound <= chStart {
                                    spanCursor += 1
                                }
                                if spanCursor < spanEntries.count && spanEntries[spanCursor].utf8Range.contains(chStart) {
                                    spanColor = spanEntries[spanCursor].span.color
                                }
                            }
                            let cluster = native.clusterByte(for: cell)
                            let ink = cluster == chStart ? spanColor : (hasSpans ? spanAt(utf8Offset: cluster)?.color : nil)
                            if let ink { nativeColors[cluster] = ink }
                            native.appendGlyphs(for: cell, originX: originX,
                                baselineY: baselineY, color: ink,
                                atlas: glyphAtlas, cache: !bypassCache, glidePx: glidePx,
                                utf8Offset: cluster, rasterWindow: rasterWindow,
                                tileCache: cachePtr, into: &glyphs)
                        }
                        let first = chStart - item.utf8Start, end = chEnd - item.utf8Start
                        for byte in first..<end { offsets[byte] = cell.caret }
                        if chEnd == lineEnd { offsets[end] = cell.endCaret }
                    }
                }
                lineRecords.append((item.utf8Start, item.text, originY, originX, offsets))
                if paintNative, let restingText {
                    restingText.add(.init(native: native, originX: originX, baselineY: baselineY, colors: nativeColors), at: idx)
                }
                lineGlyphRanges.append(lineStartGlyphIdx..<glyphs.count)
                lineAdvancesPx.append(((item.width + extraPerSpace * Float(spaces)) * scale, hanging * scale))
                continue
            }
            if native == nil, validPills.isEmpty, (!emitGlyphs || rasterWindow != nil), let paraLine = lineParaLayouts[idx] {
                let offsets = paraLine.sliceCharOffsets(for: item.text, utf8Start: item.utf8Start,
                                                        typography: typography, letterSpacing: style.letterSpacing)
                lineRecords.append((item.utf8Start, item.text, originY, originX, offsets))
                lineGlyphRanges.append(lineStartGlyphIdx..<lineStartGlyphIdx)
                lineAdvancesPx.append(((item.width + extraPerSpace * Float(spaces)) * scale, hanging * scale))
                continue
            }
            #endif
            var charOffsets: [Float] = []
            charOffsets.reserveCapacity(item.text.utf8.count + 1)
            charOffsets.append(0)
            var penX: Float = 0
            var bytePos = item.utf8Start
            var pillBounds: [Int: (left: Float, right: Float, iconRTL: Bool?, ascentPx: Float, descentPx: Float)] = [:]
            var bitmapCells: [PortableCaretCell] = []
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            var lineTileCache = DesktopTextLine.LineTileCache()
            #endif

            for ch in item.text {
                let chStart = bytePos
                let chBytes = ch.utf8.count
                let chEnd = chStart + chBytes
                bytePos = chEnd

                let lExtra = leadExtra(atUTF8: chStart)
                let tExtra = trailExtra(endingAtUTF8: chEnd)
                penX += lExtra

                let shift = RunBaseline.offset(runBaselines, at: chStart) * invS
                let spanMatch = spanAt(utf8Offset: chStart)
                let spanBold = (spanMatch?.weight ?? style.weight) >= 600.0
                let spanItalic = (spanMatch?.italic == true) || style.italic
                let spanColor = spanMatch?.color
                let fontSz = spanMatch?.size ?? style.size
                let chW = charAdvance(ch, atUTF8: chStart) + stretch(ch, at: chStart)

                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                let nativeCell = native?.cells[chStart]
                if let nativeCell { penX = nativeCell.left }
                let needsBitmapFont = nativeCell == nil
                #else
                let needsBitmapFont = true
                #endif
                if needsBitmapFont && !style.spanBoxSpacers.isEmpty {
                    if lExtra > 0 {
                        bitmapCells.append(.init(range: chStart..<chStart, left: penX - lExtra,
                                                 width: lExtra, rtl: false, space: false, pillEdge: .leading))
                    }
                    bitmapCells.append(.init(range: chStart..<chEnd, left: penX, width: chW,
                                             rtl: false, space: ch == " " || ch == "\u{A0}"))
                    if tExtra > 0 {
                        bitmapCells.append(.init(range: chEnd..<chEnd, left: penX + chW,
                                                 width: tExtra, rtl: false, space: false, pillEdge: .trailing))
                    }
                }
                // A chip continued on the next line stops at this line's visible edge.
                // Hanging whitespace keeps its positions for editing.
                if let (index, pill) = pillContaining(chStart, chEnd),
                   chStart < visibleEnd || pill.range.upperBound <= lineEnd || lExtra > 0 {
                    let left = originX + penX
                    let right = left + chW
                    #if canImport(CRuneDesktopText) && !canImport(CoreText)
                    let lead = native?.leadingMarkers[chStart]
                    let trail = native?.trailingMarkers[chEnd]
                    let rtlLead = lead?.rtl ?? (nativeCell?.isRTL == true)
                    let rtlTrail = trail?.rtl ?? (nativeCell?.isRTL == true)
                    let leadX = lead.map { originX + $0.left } ?? (rtlLead ? right : left - lExtra)
                    let trailX = trail.map { originX + $0.left } ?? (rtlTrail ? left - tExtra : right)
                    #else
                    let leadX = left - lExtra, trailX = right
                    #endif
                    if let img = pill.inlineImage {
                        if chStart == pill.range.lowerBound {
                            let h = max(0, img.ascent + img.descent)
                            let y = originY + baselineOffset + shift - (img.ascent + img.rise)
                            inlineIconsOut.append(.init(
                                pillIndex: index,
                                pill: pill,
                                rect: SIMD4(leadX, y, max(0, img.width), h),
                                cornerRadius: pill.bareRadius,
                                image: pill.bareImage,
                                icon: pill.icon?.svg,
                                color: pill.style.color
                            ))
                        }
                    } else if pill.isBare {
                        if lExtra > 0 {
                            let size = pill.icon?.size ?? 14
                            #if canImport(CRuneDesktopText) && !canImport(CoreText)
                            let x = rtlLead ? leadX + lExtra - size : leadX
                            #else
                            let x = leadX
                            #endif
                            inlineIconsOut.append(.init(pillIndex: index, pill: pill,
                                rect: SIMD4(x, originY + (boxHeightPt - size) * 0.5, size, size),
                                cornerRadius: pill.bareRadius, image: pill.bareImage, icon: pill.icon?.svg, color: pill.style.color))
                        }
                    } else {
                        let margin = pm.resolvedMargin(style: pill.style)
                        var x0 = left, x1 = right
                        if lExtra > 0 {
                            #if canImport(CRuneDesktopText) && !canImport(CoreText)
                            x0 = min(x0, leadX + (rtlLead ? 0 : margin))
                            x1 = max(x1, leadX + lExtra - (rtlLead ? margin : 0))
                            #else
                            x0 = min(x0, leadX + margin)
                            x1 = max(x1, leadX + lExtra)
                            #endif
                        }
                        if tExtra > 0 {
                            #if canImport(CRuneDesktopText) && !canImport(CoreText)
                            x0 = min(x0, trailX + (rtlTrail ? margin : 0))
                            x1 = max(x1, trailX + tExtra - (rtlTrail ? 0 : margin))
                            #else
                            x0 = min(x0, trailX)
                            x1 = max(x1, trailX + tExtra - margin)
                            #endif
                        }
                        let old = pillBounds[index]
                        var iconRTL = old?.iconRTL
                        var ascent = old?.ascentPx ?? 0, descent = old?.descentPx ?? 0
                        #if canImport(CRuneDesktopText) && !canImport(CoreText)
                        if let box = nativeCell?.fontBoxPx {
                            ascent = max(ascent, box.ascentPx)
                            descent = max(descent, abs(box.descentPx))
                        }
                        #else
                        let rtlLead = false
                        #endif
                        if chStart == pill.range.lowerBound && pill.needsLeadingIcon { iconRTL = rtlLead }
                        pillBounds[index] = (min(x0, old?.left ?? x0), max(x1, old?.right ?? x1), iconRTL, ascent, descent)
                    }
                }

                if needsBitmapFont, let bg = spanMatch?.background {
                    rawBackgrounds.append((SIMD4<Float>(originX + penX, originY + shift, chW, boxHeightPt), bg))
                }
                if needsBitmapFont, spanMatch?.underline == true {
                    underlines.append(SIMD4<Float>(originX + penX, originY + baselineOffset + shift + 1.5, chW, 1.0))
                }
                if needsBitmapFont, spanMatch?.strikethrough == true {
                    strikethroughs.append(SIMD4<Float>(originX + penX, originY + shift + lineH * 0.52, chW, 1.0))
                }

                let isReplacedInlineImage = pillContaining(chStart, chEnd)?.pill.inlineImage != nil
                if emitGlyphs && !isReplacedInlineImage {
                    #if canImport(CRuneDesktopText) && !canImport(CoreText)
                    if paintNative, let native, let nativeCell {
                        let cluster = native.clusterByte(for: nativeCell)
                        let ink = cluster == chStart ? spanColor : spanAt(utf8Offset: cluster)?.color
                        if let ink { nativeColors[cluster] = ink }
                        withUnsafeMutablePointer(to: &lineTileCache) { cachePtr in
                            native.appendGlyphs(for: nativeCell, originX: originX,
                                baselineY: baselinePx * invS, color: ink,
                                atlas: glyphAtlas, cache: !bypassCache, glidePx: glidePx,
                                utf8Offset: cluster, rasterWindow: rasterWindow,
                                tileCache: cachePtr, into: &glyphs)
                        }
                    }
                    #endif
                    let paintBitmap = needsBitmapFont && (rasterWindow.map { band in
                        let (height, bearing) = PortableGlyphFont.bitmapHeightAndBearing(fontSizePx: fontSz * scale)
                        let top = (baselinePx + bearing) * invS + shift
                        return band.intersects(top, top + Float(height) * invS)
                    } ?? true)
                    if paintBitmap {
                        for scalar in ch.unicodeScalars where scalar.value > 0x20 {
                            let entry = glyphAtlas.rasterizePortableGlyph(
                                scalar: scalar,
                                fontSizePx: fontSz * scale,
                                bold: spanBold,
                                italic: spanItalic
                            )
                            let gx = originX + penX + entry.bearingPx.x * invS
                            let gy = originY + baselineOffset + shift + entry.bearingPx.y * invS
                            let gw = Float(entry.pixelSize.x) * invS
                            let gh = Float(entry.pixelSize.y) * invS
                            glyphs.append(PositionedGlyph(
                                rect: SIMD4<Float>(gx, gy, gw, gh),
                                uv: entry.uv,
                                color: spanColor,
                                atlasPage: entry.page,
                                utf8Offset: chStart
                            ))
                        }
                    }
                }
                penX += chW + tExtra
                #if canImport(CRuneDesktopText) && !canImport(CoreText)
                if let nativeCell {
                    charOffsets[charOffsets.count - 1] = nativeCell.caret
                    for _ in 1..<chBytes { charOffsets.append(nativeCell.caret) }
                    charOffsets.append(nativeCell.endCaret)
                    continue
                }
                #endif
                for _ in 0..<chBytes {
                    charOffsets.append(penX)
                }
            }
            if !bitmapCells.isEmpty && bidiCells[idx] == nil { bidiCells[idx] = bitmapCells }
            for (pIdx, p) in validPills where !p.isBare && p.inlineImage == nil {
                guard let b = pillBounds[pIdx] else { continue }
                // Match CoreText and Parley. Chips hug the label's fonts even on a line
                // with extra leading, larger neighboring text or a tall inline image.
                let asc = b.ascentPx > 0 ? b.ascentPx : style.size * scale * 0.95
                let desc = b.ascentPx > 0 ? b.descentPx : style.size * scale * 0.25
                let top = (baselinePx - asc - scale).rounded()
                let bottom = (baselinePx + desc + scale).rounded()
                let x = (b.left * scale).rounded()
                let width = (max(0, b.right - b.left) * scale).rounded()
                let chipRect = SIMD4<Float>(x, top, width, bottom - top) * invS
                let iconRect = b.iconRTL.map { rtl in
                    let pad = pm.resolvedPad(style: p.style) * scale
                    let size = max(1, (pm.icon * scale).rounded())
                    let ix = (rtl ? x + width - pad - size : x + pad).rounded()
                    let iy = ((top + bottom - size) * 0.5).rounded()
                    return SIMD4<Float>(ix, iy, size, size) * invS
                }
                if let iconRect, p.pillPixels != nil || p.bareImage != nil {
                    inlineIconsOut.append(.init(pillIndex: pIdx, pill: p, rect: iconRect, cornerRadius: 0))
                }
                pillChipsOut.append(ShapedText.PillChipQuad(
                    pillIndex: pIdx,
                    rect: chipRect,
                    background: p.style.background,
                    ring: p.style.ring,
                    cornerRadius: pm.corner(chipRect, p.style),
                    icon: p.icon?.svg,
                    iconRect: iconRect,
                    iconColor: p.style.color
                ).playback(p))
            }
            lineRecords.append((item.utf8Start, item.text, originY, originX, charOffsets))
            #if canImport(CRuneDesktopText) && !canImport(CoreText)
            if paintNative, let native, let restingText {
                restingText.add(.init(native: native, originX: originX, baselineY: baselinePx * invS, colors: nativeColors), at: idx)
            }
            #endif
            lineGlyphRanges.append(lineStartGlyphIdx..<glyphs.count)
            let advance = item.width + extraPerSpace * Float(spaces)
            lineAdvancesPx.append((advance * scale, hanging * scale))
        }

        let backgrounds = Self.mergeContiguousBackgrounds(rawBackgrounds)
        let last = lineAdvancesPx.last ?? (widthPx: 0, trailingWsPx: 0)
        var shaped = ShapedText(
            size: Vec2(TextBoxGeometry.boxWidth(maxLineWidthPt: fittedWidth, scale: scale), totalH),
            lineCount: lines.count,
            lineHeight: lineH,
            glyphs: glyphs,
            underlines: underlines,
            strikethroughs: strikethroughs,
            backgrounds: backgrounds,
            pillChips: pillChipsOut,
            inlineIcons: inlineIconsOut,
            portableLines: lineRecords,
            portableBidiCells: bidiCells,
            forcedDirection: style.direction,
            lineIsRTL: lines.map(\.isRTL),
            primaryIsRTL: (style.direction == .rtl) || (style.direction == nil && (lines.first?.isRTL ?? false)),
            wasTruncated: portableTruncated,
            lastLineAdvancePx: last.widthPx,
            hangingAdvancePx: last.trailingWsPx,
            lastLineWidthPx: last.widthPx,
            lastLineTrailingWsPx: last.trailingWsPx,
            drawnText: fullText,
            lineAdvancesPx: lineAdvancesPx,
            lineGlyphRanges: lineGlyphRanges
        )
        shaped.grownLineTopsPt = grownBoxes.map { $0.topPx * invS }
        shaped.grownLineHeightsPt = grownBoxes.map { ($0.bottomPx - $0.topPx) * invS }
        shaped.grownLineMetricHeightsPt = grownBoxes.map { $0.heightPx * invS }
        shaped.lineBaselinesPx = baselinesPx
        shaped.runBaselines = runBaselines
        shaped.underlineLineEndsPt = underlineEnds.count == underlines.count ? underlineEnds : []
        shaped.spanBoxPaddingWidthPx = portableSpanBoxPadPx
        #if canImport(CRuneDesktopText) && !canImport(CoreText)
        shaped.desktopRestingText = restingText
        shaped.highlightFaces = highlightFaces
        shaped.paragraphNewlinePt = (strutLine?.strutFontHeightPt ?? 0) / 4
        if keepNativeParagraph, !paragraphLayouts.isEmpty {
            shaped.desktopParagraph = .init(linesByStart: paragraphLayouts.mapValues(\.line), fragments: desktopLines,
                ranges: lines.map { $0.utf8Start..<($0.utf8Start + $0.text.utf8.count) })
        }
        #endif
        return shaped
    }

    internal func caretRectPortable(in shaped: ShapedText, utf8Offset: Int, pixelScale: Float) -> SIMD4<Float> {
        guard !shaped.portableLines.isEmpty else { return SIMD4<Float>(0, 0, 1.5, shaped.lineHeight) }
        let line = shaped.lineIndex(forUTF8Offset: utf8Offset, affinity: .upstream)
        return shaped.portableCaret(on: line, at: utf8Offset)
    }

    internal func hitTestUTF8OffsetPortable(in shaped: ShapedText, localX: Float, localY: Float, pixelScale: Float) -> Int {
        if let custom = shaped.custom {
            return custom.hit(x: localX * custom.scale, y: localY * custom.scale).index
        }
        guard !shaped.portableLines.isEmpty else { return 0 }
        let line = shaped.lineIndex(atLocalY: localY, lineCount: shaped.portableLines.count, localX: localX)
        return shaped.portableHit(on: line, at: localX)
    }

    internal func selectionRectsPortable(in shaped: ShapedText, lines: Range<Int>? = nil, utf8Range: Range<Int>, pixelScale: Float) -> [SIMD4<Float>] {
        guard !utf8Range.isEmpty else { return [] }
        let lineRange = lines ?? shaped.portableLines.indices
        guard !lineRange.isEmpty else { return [] }
        if let custom = shaped.custom {
            return custom.rangeBoxesWithLines(utf8Range).compactMap { box in
                lineRange.contains(box.line) ? box.rect / custom.scale : nil
            }
        }
        var loIdx = lineRange.lowerBound
        var hiIdx = lineRange.upperBound
        while loIdx < hiIdx {
            let mid = loIdx + (hiIdx - loIdx) / 2
            let rec = shaped.portableLines[mid]
            let lineEnd = rec.utf8Start + rec.text.utf8.count
            if lineEnd < utf8Range.lowerBound {
                loIdx = mid + 1
            } else {
                hiIdx = mid
            }
        }
        var rects: [SIMD4<Float>] = []
        var seams = SelectionLineClamp()
        for index in loIdx..<lineRange.upperBound {
            let start = rects.count
            defer {
                shaped.columns?.constrainSelection(&rects, from: start, line: index)
                seams.append(&rects, from: start, line: index, shaped: shaped)
            }
            let rec = shaped.portableLines[index]
            let lineStart = rec.utf8Start
            if lineStart >= utf8Range.upperBound { break }
            let lineEnd = lineStart + rec.text.utf8.count
            let lo = max(utf8Range.lowerBound, lineStart)
            let hi = min(utf8Range.upperBound, lineEnd)
            if hi <= lo && shaped.selectsHardBreak(after: index, end: lineEnd, selection: utf8Range) {
                let endX = shaped.portableCaret(on: index, at: lineEnd, upstream: true).x
                rects.append(SIMD4<Float>(endX, rec.originY, 4.0, shaped.lineBoxHeightPt(index)))
                continue
            }
            guard hi > lo else { continue }
            if let cells = shaped.portableBidiCells[index] {
                cells.appendSelectionRects(for: lo..<hi, origin: Vec2(rec.originX, rec.originY),
                                           height: shaped.lineBoxHeightPt(index), toPoints: 1, into: &rects)
                continue
            }
            let l0 = max(0, min(rec.charOffsets.count - 1, lo - lineStart))
            let l1 = max(0, min(rec.charOffsets.count - 1, hi - lineStart))
            let x0 = rec.originX + rec.charOffsets[l0]
            let x1 = rec.originX + rec.charOffsets[l1]
            rects.append(SIMD4<Float>(min(x0, x1), rec.originY, max(2.0, abs(x1 - x0)), shaped.lineBoxHeightPt(index)))
        }
        return rects
    }

    internal func computeInkPortable(_ text: String, style: TextStyle) -> TextInk? {
        guard !text.isEmpty else { return nil }
        let k = TextInkAccumulator.oversample
        let shaped = shapePortable(text: text, spans: nil, style: style, maxWidth: nil, pixelScale: k, emitGlyphs: false)
        let lineH = style.resolvedLineHeight * k
        let baselineOffset = lineH * 0.78
        let isMono = style.family.isMonospace
        let isBold = style.weight >= 600.0
        var acc = TextInkAccumulator()
        for rec in shaped.portableLines {
            var penX = rec.originX * k
            let baselineY = rec.originY * k + baselineOffset
            for scalar in rec.text.unicodeScalars {
                let adv = PortableGlyphFont.advanceRatio(for: scalar, mono: isMono) * style.size * k
                if scalar.value > 0x20 {
                    let r = PortableGlyphFont.rasterizeScaled(
                        scalar: scalar,
                        fontSizePx: style.size * k,
                        bold: isBold,
                        italic: style.italic
                    )
                    let left = penX + 0.5
                    let top = baselineY + r.bearingY
                    for row in 0..<r.height {
                        for col in 0..<r.width {
                            let a = Float(r.bitmap[row * r.width + col]) / 255.0
                            if a > 0 {
                                acc.add(x: left + Float(col), y: top + Float(row), alpha: a)
                            }
                        }
                    }
                }
                penX += adv
            }
        }
        return acc.finish()
    }
}
