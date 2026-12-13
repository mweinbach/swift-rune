import Foundation

// Per-range font family and OpenType feature overrides (`rune_text::layout::span::style`,
// upstream `2bc25b066`, #3228). Kept separate from `TextSpan`'s literal fields so existing
// span construction keeps compiling unchanged.

// MARK: - FontFeature

/// One OpenType feature setting: a 4-byte tag and its value (Rust `([u8; 4], u16)` /
/// `parley::FontFeature`, upstream `2bc25b066`).
///
/// ```swift
/// let tnum = FontFeature("tnum")        // value 1
/// let noLigatures = FontFeature("liga", 0)
/// ```
public struct FontFeature: Sendable, Hashable, CustomStringConvertible {
    /// The 4-byte ASCII OpenType tag (for example `"tnum"`, `"zero"`, `"smcp"`, `"liga"`).
    public let tag: String
    /// The feature value (`0` disables, `1` enables, higher values select alternates).
    public var value: UInt16

    public init(_ tag: String, _ value: UInt16 = 1) {
        self.tag = tag
        self.value = value
    }

    /// Builds a feature from 4 raw tag bytes (Rust `*b"tnum"`).
    public init(bytes: (UInt8, UInt8, UInt8, UInt8), _ value: UInt16 = 1) {
        self.init(String(decoding: [bytes.0, bytes.1, bytes.2, bytes.3], as: UTF8.self), value)
    }

    /// Whether `tag` is exactly 4 printable ASCII bytes (invalid tags are ignored when shaping).
    public var isValid: Bool {
        let bytes = Array(tag.utf8)
        return bytes.count == 4 && bytes.allSatisfy { $0 >= 0x20 && $0 <= 0x7E }
    }

    /// CSS `font-feature-settings` form, for example `'tnum' 1`.
    public var description: String { "'\(tag)' \(value)" }

    /// Serializes `features` as a CSS `font-feature-settings` list (`'tnum' 1, 'zero' 1`), the
    /// form `TextStyle.features` holds. Invalid tags are dropped.
    public static func cssList(_ features: [FontFeature]) -> String {
        features.filter(\.isValid).map(\.description).joined(separator: ", ")
    }
}

// MARK: - SpanFamily

/// Font family override for a UTF-8 byte range of a text element (`rune_text::SpanFamily`,
/// upstream `2bc25b066`; see `SpanStyle` and `El.spanFamily(_:_:)`).
public enum SpanFamily: Sendable, Hashable, ExpressibleByStringLiteral {
    /// The app's sans slot (`FontFamily.systemUI`, Rust `Family::Sans`).
    case sans
    /// The app's monospace slot (`FontFamily.monospace`, Rust `Family::Mono`).
    case mono
    /// The platform's system monospace font (`FontFamily.systemMono`).
    case systemMono
    /// A font family name or comma-separated CSS family list (`FontFamily.custom`).
    ///
    /// An installed system family not registered via `AppSpec` fonts or `addFont` loads lazily
    /// on first use, just as `FontFamily.custom` on a text element does.
    case named(String)

    public init(stringLiteral value: String) { self = .named(value) }

    /// Maps an element `FontFamily` onto its span override (Rust `From<Family> for SpanFamily`).
    public init(_ family: FontFamily) {
        switch family {
        case .systemUI: self = .sans
        case .monospace: self = .mono
        case .systemMono: self = .systemMono
        case .custom(let list): self = .named(list)
        }
    }

    /// A named font family or comma-separated CSS family list (`SpanFamily::named`).
    public static func family(_ name: String) -> SpanFamily { .named(name) }

    /// Whether this family selects a monospace slot (`mono` or `systemMono`; `SpanFamily::is_mono`).
    public var isMono: Bool {
        switch self {
        case .mono, .systemMono: true
        default: false
        }
    }

    /// The element `FontFamily` this override shapes with.
    public var fontFamily: FontFamily {
        switch self {
        case .sans: .systemUI
        case .mono: .monospace
        case .systemMono: .systemMono
        case .named(let list): .custom(list)
        }
    }
}

// MARK: - SpanStyle

/// Per-range font family and OpenType feature overrides over UTF-8 byte range `start..<end`
/// (`rune_text::SpanStyle`, upstream `2bc25b066`).
///
/// Features layer on top of the element's `TextStyle.features` (and `El.fontFeatures(_:)`); later
/// settings for the same 4-byte OpenType tag win.
///
/// ```swift
/// let style = SpanStyle(0, 8)
///     .family("IBM Plex Mono")
///     .feature("tnum", 1)
///     .feature("zero", 1)
/// ```
public struct SpanStyle: Sendable, Hashable {
    public private(set) var start: Int
    public private(set) var end: Int
    private var family: SpanFamily?
    private var features: [FontFeature]
    public private(set) var spanBaselineOffset: Float?
    public private(set) var spanExpandLineHeight: Bool?
    public private(set) var spanLineHeightMode: LineHeightMode?
    public private(set) var spanLetterSpacing: Float?

    /// Layout overrides that are safe for an editor's shared line box.
    public func forTextInput() -> Self? {
        var style = self
        style.spanBaselineOffset = nil
        style.spanExpandLineHeight = nil
        style.spanLineHeightMode = nil
        return style.hasEffect ? style : nil
    }

    internal var heapBytes: Int {
        var bytes = features.capacity * MemoryLayout<FontFeature>.stride
        if case .named(let name) = family { bytes += name.utf8.count }
        return bytes
    }

    public var expandsLineHeight: Bool { spanExpandLineHeight ?? false }

    /// A positive offset raises glyphs. A zero value explicitly resets an
    /// earlier shift, while a non-finite value leaves the style unchanged.
    public func baselineOffset(_ points: Float) -> Self {
        guard points.isFinite else { return self }
        var copy = self
        copy.spanBaselineOffset = points == 0 ? 0 : points
        return copy
    }

    public func expandLineHeight(_ expand: Bool = true) -> Self {
        var copy = self
        copy.spanExpandLineHeight = expand
        return copy
    }

    public func lineHeightMode(_ mode: LineHeightMode) -> Self {
        var copy = self
        copy.spanLineHeightMode = mode
        return copy
    }

    public func letterSpacing(_ points: Float) -> Self {
        guard points.isFinite else { return self }
        var copy = self
        copy.spanLetterSpacing = points == 0 ? 0 : points
        return copy
    }

    /// Creates an empty style override for UTF-8 byte range `start..<end` (`SpanStyle::new`).
    public init(_ start: Int, _ end: Int) {
        self.start = max(0, min(start, Int(clamping: UInt32.max)))
        self.end = max(0, min(end, Int(clamping: UInt32.max)))
        self.family = nil
        self.features = []
    }

    /// Creates an empty style override for UTF-8 byte `range`.
    public init(_ range: Range<Int>) {
        self.init(range.lowerBound, range.upperBound)
    }

    /// Sets the font family for this range. Empty or whitespace-only named strings are ignored
    /// (`SpanStyle::family`).
    public func family(_ family: SpanFamily) -> SpanStyle {
        var copy = self
        if case .named(let s) = family, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return copy
        }
        copy.family = family
        return copy
    }

    @_disfavoredOverload
    public func family(_ family: FontFamily) -> Self {
        self.family(SpanFamily(family))
    }

    public func family(_ name: some StringProtocol) -> Self {
        family(SpanFamily.named(String(name)))
    }

    /// Alias for `family(_:)` (`SpanStyle::font_family`).
    public func fontFamily(_ family: SpanFamily) -> SpanStyle {
        self.family(family)
    }

    @_disfavoredOverload
    public func fontFamily(_ family: FontFamily) -> Self {
        self.family(SpanFamily(family))
    }

    public func fontFamily(_ name: some StringProtocol) -> Self {
        family(SpanFamily.named(String(name)))
    }

    /// Adds or overrides one OpenType feature (`SpanStyle::feature`), for example `("tnum", 1)`
    /// or `("liga", 0)`, on top of the element's features.
    public func feature(_ tag: String, _ value: UInt16 = 1) -> SpanStyle {
        var copy = self
        SpanStyle.pushFeature(&copy.features, FontFeature(tag, value))
        return copy
    }

    /// Adds or overrides multiple OpenType features on top of the element's features
    /// (`SpanStyle::features`).
    public func features(_ features: [FontFeature]) -> SpanStyle {
        var copy = self
        for f in features { SpanStyle.pushFeature(&copy.features, f) }
        return copy
    }

    /// Alias for `features(_:)` (`SpanStyle::font_features`).
    public func fontFeatures(_ features: [FontFeature]) -> SpanStyle {
        self.features(features)
    }

    /// Parses a CSS `font-feature-settings` string (for example `"'tnum' 1, 'smcp' 1, 'liga' 0"`)
    /// and layers its settings on top of this range's features (`SpanStyle::features_css`).
    public func featuresCSS(_ css: String) -> SpanStyle {
        features(SpanStyle.parseCSSFeatures(css))
    }

    /// UTF-8 byte range `start..<end`.
    public var range: Range<Int> { start..<max(start, end) }

    /// The font family override for this range, if any (`SpanStyle::span_family`).
    public var spanFamily: SpanFamily? { family }

    /// The OpenType feature overrides for this range, in application order (`SpanStyle::span_features`).
    public var spanFeatures: [FontFeature] { features }

    /// Whether this range sets either a font family or at least one OpenType feature
    /// (`SpanStyle::has_effect`).
    public var hasEffect: Bool {
        start < end && (family != nil || !features.isEmpty || spanBaselineOffset != nil ||
                        spanExpandLineHeight != nil || spanLineHeightMode != nil || spanLetterSpacing != nil)
    }

    /// A copy of this override with its byte range replaced by `start..<end` (`SpanStyle::with_range`).
    public func withRange(_ start: Int, _ end: Int) -> SpanStyle {
        var copy = self
        copy.start = max(0, start)
        copy.end = max(0, end)
        return copy
    }
}

// MARK: - Feature helpers

extension SpanStyle {
    /// Inserts or updates `feature` in `list`, keeping the first position of a repeated tag so
    /// feature lists stay deduplicated while later values win (`push_feature`).
    public static func pushFeature(_ list: inout [FontFeature], _ feature: FontFeature) {
        guard feature.isValid else { return }
        if let i = list.firstIndex(where: { $0.tag == feature.tag }) {
            list[i].value = feature.value
        } else {
            list.append(feature)
        }
    }

    /// Parses a CSS `font-feature-settings` list into deduplicated features (`parse_css_features`).
    ///
    /// Each comma-separated entry is a 4-character tag (quoted, or unquoted for leniency) followed
    /// by an optional integer, `on` or `off` (default `1`). Malformed entries are skipped.
    public static func parseCSSFeatures(_ css: String) -> [FontFeature] {
        var out: [FontFeature] = []
        for item in css.split(separator: ",") {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            var rest = Substring(trimmed)
            let tag: String
            if let q = rest.first, q == "'" || q == "\"" {
                rest = rest.dropFirst()
                guard let close = rest.firstIndex(of: q) else { continue }
                tag = String(rest[..<close])
                rest = rest[rest.index(after: close)...]
            } else {
                let end = rest.firstIndex(where: { $0.isWhitespace || $0 == "=" }) ?? rest.endIndex
                tag = String(rest[..<end])
                rest = rest[end...]
            }
            let valueText = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "=")))
            let value: UInt16
            switch valueText.lowercased() {
            case "": value = 1
            case "on": value = 1
            case "off": value = 0
            default:
                guard let n = UInt16(valueText) else { continue }
                value = n
            }
            let feature = FontFeature(tag, value)
            guard feature.isValid else { continue }
            pushFeature(&out, feature)
        }
        return out
    }

    /// Layers `extra` OpenType features on top of `base`. Later tags override earlier tags of the
    /// same code; `trak` entries are excluded (`merge_parley_features`).
    public static func mergeFeatures(_ base: [FontFeature], _ extra: [FontFeature]) -> [FontFeature] {
        var out: [FontFeature] = []
        out.reserveCapacity(base.count + extra.count)
        for f in base where f.tag != "trak" { pushFeature(&out, f) }
        for f in extra where f.tag != "trak" { pushFeature(&out, f) }
        return out
    }

    /// Flattens overlapping `SpanStyle`s into sorted, non-overlapping elementary intervals so each
    /// subrange receives the combined font family and layered OpenType features of every style
    /// covering it, later styles winning on family or identical feature tags (`flatten_span_styles`).
    public static func flatten(_ styles: [SpanStyle]) -> [SpanStyle] {
        guard !styles.isEmpty else { return [] }
        if styles.allSatisfy(\.hasEffect),
           zip(styles, styles.dropFirst()).allSatisfy({ $0.end <= $1.start }) {
            return styles
        }
        var bounds: [Int] = []
        bounds.reserveCapacity(styles.count * 2)
        var order: [Int] = []
        for (i, s) in styles.enumerated() where s.hasEffect {
            bounds.append(s.start)
            bounds.append(s.end)
            order.append(i)
        }
        guard !order.isEmpty else { return [] }
        bounds = Array(Set(bounds)).sorted()
        // Stable by start, matching Rust's `sort_by_key`.
        order = order.enumerated().sorted { a, b in
            styles[a.element].start != styles[b.element].start
                ? styles[a.element].start < styles[b.element].start
                : a.offset < b.offset
        }.map(\.element)
        var active: [Int] = []
        var next = 0
        var out: [SpanStyle] = []
        out.reserveCapacity(bounds.count)
        for w in 0..<(bounds.count - 1) {
            let a = bounds[w]
            let b = bounds[w + 1]
            active.removeAll { styles[$0].end <= a }
            while next < order.count, styles[order[next]].start <= a {
                let i = order[next]
                let at = active.firstIndex(where: { $0 >= i }) ?? active.count
                active.insert(i, at: at)
                next += 1
            }
            if active.isEmpty { continue }
            var merged = SpanStyle(a, b)
            for i in active {
                let s = styles[i]
                if s.family != nil { merged.family = s.family }
                if let value = s.spanBaselineOffset { merged.spanBaselineOffset = value }
                if let value = s.spanExpandLineHeight { merged.spanExpandLineHeight = value }
                if let value = s.spanLineHeightMode { merged.spanLineHeightMode = value }
                if let value = s.spanLetterSpacing { merged.spanLetterSpacing = value }
                for f in s.features { pushFeature(&merged.features, f) }
            }
            if let last = out.last, last.end == merged.start, last.withRange(a, b) == merged {
                out[out.count - 1].end = merged.end
            } else {
                out.append(merged)
            }
        }
        return out
    }

    /// `styles` meeting content bytes `start..<end`, clipped to them and shifted so `start` is 0
    /// (`paragraphs/types.rs::span_styles_in` without isolates).
    public static func inSubrange(_ styles: [SpanStyle], start: Int, end: Int) -> [SpanStyle] {
        guard !styles.isEmpty, start < end else { return [] }
        return styles.compactMap { s in
            guard s.hasEffect, s.start < end, start < s.end else { return nil }
            return s.withRange(max(s.start, start) - start, min(s.end, end) - start)
        }
    }

    /// Keeps the styles of `styles` that land on char boundaries of `text`, clamped to its length
    /// (`El::span_styles` validation).
    public static func sanitize(_ styles: [SpanStyle], in text: String) -> [SpanStyle] {
        let utf8 = text.utf8
        let len = utf8.count
        return styles.compactMap { s in
            let a = min(s.start, len)
            let b = min(s.end, len)
            guard s.hasEffect, a < b, isCharBoundary(utf8, a), isCharBoundary(utf8, b) else { return nil }
            return s.withRange(a, b)
        }
    }

    private static func isCharBoundary(_ utf8: String.UTF8View, _ offset: Int) -> Bool {
        if offset == 0 || offset == utf8.count { return true }
        let byte = utf8[utf8.index(utf8.startIndex, offsetBy: offset)]
        return byte & 0xC0 != 0x80
    }
}

// MARK: - Shape key mixing (`layout/hash.rs`)

extension SpanStyle {
    private static let spanStylesTag: UInt64 = 0x7370_616E_7374_7901
    private static let elementFeaturesTag: UInt64 = 0x656C_656D_6665_6174

    private static func fnv(_ h: inout UInt64, _ v: UInt64) {
        var x = v
        for _ in 0..<8 {
            h ^= x & 0xFF
            h = h &* 0x0000_0100_0000_01B3
            x >>= 8
        }
    }

    private static func fnv(_ h: inout UInt64, _ s: String) {
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01B3
        }
        fnv(&h, UInt64(s.utf8.count))
    }

    private static func fnv(_ h: inout UInt64, _ features: [FontFeature]) {
        fnv(&h, UInt64(features.count))
        for f in features {
            fnv(&h, f.tag)
            fnv(&h, UInt64(f.value))
        }
    }

    /// Mixes per-range `SpanStyle` overrides into a 64-bit shape key (`hash.rs::mix_span_styles`).
    /// Returns `key` unchanged when no style has an effect, keeping plain text keys bit-identical.
    public static func mixSpanStyles(_ key: UInt64, _ styles: [SpanStyle]) -> UInt64 {
        guard styles.contains(where: \.hasEffect) else { return key }
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        fnv(&h, key)
        fnv(&h, spanStylesTag)
        for s in styles where s.hasEffect {
            fnv(&h, UInt64(s.start))
            fnv(&h, UInt64(s.end))
            switch s.family {
            case nil: fnv(&h, 0)
            case .sans?: fnv(&h, 1)
            case .mono?: fnv(&h, 2)
            case .systemMono?: fnv(&h, 3)
            case .named(let n)?: fnv(&h, 4); fnv(&h, n)
            }
            fnv(&h, s.features)
            if let offset = s.spanBaselineOffset { fnv(&h, 0x01_0000_0000 | UInt64(offset.bitPattern)) }
            if let expand = s.spanExpandLineHeight { fnv(&h, expand ? 0x02_0000_0001 : 0x02_0000_0000) }
            if let mode = s.spanLineHeightMode { fnv(&h, 0x03_0000_0000 | UInt64(mode.rawValue)) }
            if let tracking = s.spanLetterSpacing { fnv(&h, 0x04_0000_0000 | UInt64(tracking.bitPattern)) }
        }
        return h
    }

    public static func mixMonoTabColumns(_ key: UInt64, _ columns: Int) -> UInt64 {
        let count = min(255, max(1, columns))
        guard count != defaultMonoTabColumns else { return key }
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        fnv(&h, key)
        fnv(&h, 0x7461_6263_6f6c_7301)
        fnv(&h, UInt64(count))
        return h
    }

    public static func mixLineHeightMode(_ key: UInt64, _ mode: LineHeightMode) -> UInt64 {
        guard mode != .relative else { return key }
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        fnv(&h, key)
        fnv(&h, 0x6c69_6e65_686d_6f64)
        fnv(&h, UInt64(mode.rawValue))
        return h
    }

    /// Mixes whole-element OpenType features into a 64-bit shape key
    /// (`hash.rs::mix_element_features`). Returns `key` unchanged when empty.
    public static func mixElementFeatures(_ key: UInt64, _ features: [FontFeature]) -> UInt64 {
        guard !features.isEmpty else { return key }
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        fnv(&h, key)
        fnv(&h, elementFeaturesTag)
        fnv(&h, features)
        return h
    }
}

// MARK: - CSS export (`runtime/web/export/css.rs`)

extension SpanStyle {
    /// Inline CSS for the span styles covering bytes `a..<b`: the last covering family as
    /// `font-family` and the layered features as `font-feature-settings` (`css.rs` span export).
    static func css(_ styles: [SpanStyle], _ a: Int, _ b: Int, span: TextSpan? = nil,
                    paragraph: TextStyle = TextStyle(), hasStyle: Bool = false) -> String {
        var family = span?.fontFamily
        var features: [FontFeature] = span?.fontFeatures ?? []
        var baseline: Float?, spacing: Float?, mode: LineHeightMode?
        var expand = false
        for s in styles where s.start <= a && b <= s.end {
            if let f = s.spanFamily { family = f }
            for f in s.spanFeatures { pushFeature(&features, f) }
            baseline = s.spanBaselineOffset ?? baseline
            expand = s.spanExpandLineHeight ?? expand
            spacing = s.spanLetterSpacing ?? spacing
            mode = s.spanLineHeightMode ?? mode
        }
        var out = ""
        switch mode {
        case .relative:
            let ratio = paragraph.size > 0 ? paragraph.linePx() / paragraph.size : 1.25
            out += "line-height:\(HTMLCSSExporter.num(ratio));"
        case .absolute:
            out += "line-height:\(HTMLCSSExporter.px(paragraph.linePx()));"
        case .fontMetrics:
            out += "line-height:normal;"
        case .topAligned:
            out += "line-height:\(HTMLCSSExporter.px(paragraph.linePx()));vertical-align:top;"
        case nil:
            if paragraph.lineHeightMode == .topAligned && hasStyle {
                out += "vertical-align:top;"
            }
        }
        switch family {
        case .sans?: out += "font-family:var(--rune-sans);"
        case .mono?: out += "font-family:var(--rune-mono);"
        case .systemMono?: out += "font-family:ui-monospace,monospace;"
        case .named(let list)?:
            let safe = list.split(separator: ",").map {
                HTMLCSSExporter.safeFamily(String($0)).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }.joined(separator: ",")
            if !safe.isEmpty { out += "font-family:\(ToolingHTML.escape(safe)),var(--rune-sans);" }
        case nil: break
        }
        features.removeAll { feature in
            !feature.isValid || feature.tag.contains { "\"'\\;{}<>&".contains($0) }
        }
        if !features.isEmpty {
            out += "font-feature-settings:" + features.map { "'\($0.tag)' \($0.value)" }.joined(separator: ",") + ";"
        }
        if let spacing { out += "letter-spacing:\(HTMLCSSExporter.px(spacing));" }
        if let baseline, baseline != 0 {
            out += "vertical-align:\(HTMLCSSExporter.px(baseline));"
            if !expand { out += "line-height:0;" }
        }
        return out
    }
}

// MARK: - Elision remap

public extension TextElision {
    /// Remaps `styles` onto the drawn string, dropping styles that fall inside the cut
    /// (`text_layout.rs::Elision::span_styles_into`, upstream `2bc25b066`).
    func spanStyles(_ styles: [SpanStyle]) -> [SpanStyle] {
        guard !styles.isEmpty else { return [] }
        return styles.compactMap { s in
            let mapped = mark(s.start, s.end, isLink: false)
            return mapped.lowerBound < mapped.upperBound ? s.withRange(mapped.lowerBound, mapped.upperBound) : nil
        }
    }
}

// MARK: - TextStyle builders

public extension TextStyle {
    /// Attaches a per-range `SpanStyle` (font family and/or OpenType features) to this style
    /// (`El::span_style` / `TextInput::span_styles`, upstream `2bc25b066`). Ranges are UTF-8 bytes
    /// of the text laid out with this style.
    func spanStyle(_ style: SpanStyle) -> TextStyle {
        spanStyles([style])
    }

    /// Attaches multiple per-range `SpanStyle` overrides (see `spanStyle(_:)`). Styles without an
    /// effect are dropped.
    func spanStyles(_ styles: [SpanStyle]) -> TextStyle {
        var copy = self
        copy.spanStyles.append(contentsOf: styles.filter(\.hasEffect))
        return copy
    }

    /// Layers OpenType features (for example `[FontFeature("tnum"), FontFeature("zero")]`) onto
    /// `features` (`El::font_features`); later settings for the same tag win.
    func fontFeatures(_ extra: [FontFeature]) -> TextStyle {
        guard !extra.isEmpty else { return self }
        var copy = self
        copy.features = FontFeature.cssList(SpanStyle.mergeFeatures(SpanStyle.parseCSSFeatures(features), extra))
        return copy
    }
}

// MARK: - TextSpan / RichSpan builders

public extension TextSpan {
    /// Overrides the font family of this span (`El::span_family` for a rich span, upstream
    /// `2bc25b066`).
    func family(_ family: SpanFamily) -> TextSpan {
        var copy = self
        if case .named(let s) = family, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return copy }
        copy.fontFamily = family
        return copy
    }

    @_disfavoredOverload
    func family(_ family: FontFamily) -> Self {
        self.family(SpanFamily(family))
    }

    func family(_ name: some StringProtocol) -> Self {
        family(SpanFamily.named(String(name)))
    }

    /// Adds or overrides one OpenType feature on this span (`El::span_feature`).
    func feature(_ tag: String, _ value: UInt16 = 1) -> TextSpan {
        var copy = self
        SpanStyle.pushFeature(&copy.fontFeatures, FontFeature(tag, value))
        return copy
    }

    /// Adds or overrides OpenType features on this span (`El::span_features`).
    func features(_ features: [FontFeature]) -> TextSpan {
        var copy = self
        for f in features { SpanStyle.pushFeature(&copy.fontFeatures, f) }
        return copy
    }

    /// Parses a CSS `font-feature-settings` string onto this span (`El::span_features_css`).
    func featuresCSS(_ css: String) -> TextSpan {
        features(SpanStyle.parseCSSFeatures(css))
    }

    /// Whether this span overrides the font family or OpenType features.
    internal var hasSpanStyle: Bool { fontFamily != nil || !fontFeatures.isEmpty }

    /// The `SpanStyle` byte ranges the spans' families and features cover in their joined text.
    static func spanStyles(in spans: [TextSpan]?) -> [SpanStyle] {
        guard let spans, spans.contains(where: \.hasSpanStyle) else { return [] }
        var out: [SpanStyle] = []
        var cursor = 0
        for span in spans {
            let n = span.text.utf8.count
            defer { cursor += n }
            guard n > 0, span.hasSpanStyle else { continue }
            var s = SpanStyle(cursor, cursor + n).features(span.fontFeatures)
            if let f = span.fontFamily { s = s.family(f) }
            out.append(s)
        }
        return out
    }
}

public extension RichSpan {
    /// Overrides the font family over this byte range (`El::span_family`, upstream `2bc25b066`).
    func family(_ family: SpanFamily) -> RichSpan {
        var copy = self
        if case .named(let s) = family, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return copy }
        copy.fontFamily = family
        return copy
    }

    @_disfavoredOverload
    func family(_ family: FontFamily) -> Self {
        self.family(SpanFamily(family))
    }

    func family(_ name: some StringProtocol) -> Self {
        family(SpanFamily.named(String(name)))
    }

    /// Adds or overrides one OpenType feature over this byte range (`El::span_feature`).
    func feature(_ tag: String, _ value: UInt16 = 1) -> RichSpan {
        var copy = self
        SpanStyle.pushFeature(&copy.fontFeatures, FontFeature(tag, value))
        return copy
    }

    /// Adds or overrides OpenType features over this byte range (`El::span_features`).
    func features(_ features: [FontFeature]) -> RichSpan {
        var copy = self
        for f in features { SpanStyle.pushFeature(&copy.fontFeatures, f) }
        return copy
    }

    /// Parses a CSS `font-feature-settings` string over this byte range (`El::span_features_css`).
    func featuresCSS(_ css: String) -> RichSpan {
        features(SpanStyle.parseCSSFeatures(css))
    }
}
