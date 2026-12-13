import Foundation
#if os(WASI) && canImport(CRuneDesktopText)
import CRuneDesktopText
#endif
#if canImport(simd)
import simd
#endif

// MARK: - 1. Line Metrics (`rune::text::line_metrics`)

/// Heights and stream-lag metrics from a laid-out `ShapedText` (`rune::text::line_metrics`).
public enum TextLineMetrics {
    /// Whole-line layout height in device pixels, at least one line (`line_metrics::layout_height`).
    public static func layoutHeight(layoutHeightPx: Float, style: TextStyle, scale: Float) -> Float {
        layoutHeight(layoutHeightPx: layoutHeightPx, style: style, scale: scale, mode: .relative, hasContent: true)
    }

    /// A layout has content when it contains text bytes or inline boxes.
    /// Keep one line of the authored height for an empty field.
    public static func layoutHeight(
        layoutHeightPx: Float, style: TextStyle, scale: Float, mode: LineHeightMode, hasContent: Bool
    ) -> Float {
        specHeight(layoutHeightPx: layoutHeightPx, style: style, scale: scale,
                   exact: false, mode: mode, hasContent: hasContent)
    }

    /// Spec layout height in device pixels: snapped to 1/64 px when `exact` is true, else whole pixels (`spec_height`).
    public static func specHeight(layoutHeightPx: Float, style: TextStyle, scale: Float, exact: Bool) -> Float {
        specHeight(layoutHeightPx: layoutHeightPx, style: style, scale: scale,
                   exact: exact, mode: .relative, hasContent: true)
    }

    /// Use measured font metrics for a nonempty layout with positive height
    /// when the paragraph requests `.fontMetrics` (`spec_height_with_mode`).
    public static func specHeight(
        layoutHeightPx: Float, style: TextStyle, scale: Float, exact: Bool,
        mode: LineHeightMode, hasContent: Bool
    ) -> Float {
        let height = mode == .fontMetrics && hasContent && layoutHeightPx > 0
            ? layoutHeightPx : max(layoutHeightPx, style.resolvedLineHeight * scale)
        return exact ? (height * 64).rounded() / 64 : height.rounded(.up)
    }

    /// Fraction `[0, 1]` of the final line occupied by non-hanging ink advance (`last_line_fill`).
    public static func lastLineFill(lineAdvancePx: Float, hangingAdvancePx: Float, widthPx: Float) -> Float {
        ((lineAdvancePx - hangingAdvancePx) / max(widthPx, 1.0)).clamped01()
    }

    /// Height held back while one line fills, rounded to 1/64 pt (`line_metrics::line_height_lag`, `b765b9ad2`).
    public static func lineHeightLag(
        lineHeightPx: Float,
        lineAdvancePx: Float,
        hangingAdvancePx: Float,
        widthPx: Float,
        scale: Float,
        multi: Bool
    ) -> Float {
        guard scale > 0 else { return 0 }
        let cap: Float = multi ? 0.82 : 0.52
        let fill = lastLineFill(lineAdvancePx: lineAdvancePx, hangingAdvancePx: hangingAdvancePx, widthPx: widthPx)
        let lag = (lineHeightPx / scale) * cap * (1.0 - fill)
        return (lag * 64.0).rounded() / 64.0
    }

    /// Height held back while the final line streams in, rounded to 1/64 pt (`stream_height_lag`).
    public static func streamHeightLag(
        lineCount: Int,
        lineHeightPx: Float,
        lineAdvancePx: Float,
        hangingAdvancePx: Float,
        widthPx: Float,
        scale: Float
    ) -> Float {
        guard lineCount > 0 else { return 0 }
        return lineHeightLag(
            lineHeightPx: lineHeightPx,
            lineAdvancePx: lineAdvancePx,
            hangingAdvancePx: hangingAdvancePx,
            widthPx: widthPx,
            scale: scale,
            multi: lineCount > 1
        )
    }
}

private extension Float {
    func clamped01() -> Float { min(max(self, 0), 1) }
}

// MARK: - 2. Pixel-Edge Underlines & Decorations (`underline.rs`, `decorations.rs`)

/// Whole-pixel underline edge helpers (`rune::text::underline`) and span background radii (`decorations.rs`).
public enum TextDecorations {
    /// Corner radius in points for rounded inline span backgrounds (`decorations::SPAN_RADIUS`).
    public static let spanRadius: Float = 4.0

    /// An underline's left and right edges (device px) under layout x `startX..endX` of a line whose
    /// glyph runs end at `lineEndPx`, its text starting at `originX` (`underline::underline_edges`).
    /// Both are on whole pixels, so runs that touch share an edge, and one that ends its line runs
    /// on to where it ends, rounded as the next text box's start rounds (a text box is as wide as
    /// its text to a 64th of a pixel and starts at its exact place): a link split into a text
    /// element a word meets the next word's line with no gap or overlap at the space (#963).
    public static func underlineEdges(lineEndPx: Float, originX: Float, startX: Float, endX: Float) -> (Float, Float) {
        let right = (endX >= lineEndPx - 0.01) ? endX : endX.rounded()
        return ((originX + startX.rounded()).rounded(), (originX + right).rounded())
    }

    /// Merges adjacent background rects on the same line and expands each by `padding`.
    public static func mergedPaddedBackgrounds(
        _ items: [(rect: SIMD4<Float>, color: Color)],
        padding: Float
    ) -> [(rect: SIMD4<Float>, color: Color)] {
        guard !items.isEmpty else { return [] }
        var out: [(rect: SIMD4<Float>, color: Color)] = []
        for item in items {
            let expanded = SIMD4<Float>(
                item.rect.x - padding,
                item.rect.y,
                item.rect.z + padding * 2,
                item.rect.w
            )
            if let last = out.last,
               last.color == item.color,
               abs(last.rect.y - expanded.y) < 0.5,
               abs(last.rect.w - expanded.w) < 0.5,
               expanded.x <= last.rect.x + last.rect.z + padding * 2 + 0.5 {
                let x0 = min(last.rect.x, expanded.x)
                let x1 = max(last.rect.x + last.rect.z, expanded.x + expanded.z)
                out[out.count - 1].rect = SIMD4<Float>(x0, last.rect.y, x1 - x0, last.rect.w)
            } else {
                out.append((expanded, item.color))
            }
        }
        return out
    }
}

// MARK: - 3. LTR Isolation Units in Bidi Prose (`rune::text::ltr_units`)

/// Identifies inline left-to-right technical units (paths, URLs, flags, numbers, filenames)
/// inside RTL prose (`rune::text::ltr_units`).
public enum TextBidiUnits {
    private static let openChars: Set<Unicode.Scalar> = ["(", "[", "{", "\"", "'", "«", "“", "‘", "<"]
    private static let endChars: Set<Unicode.Scalar> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\"", "'", "»", "”", "’", "،", "؛", "؟", "۔", "…", ">"]

    /// Returns UTF-8 byte ranges of LTR units inside `text` (`ltr_units::ltr_units`).
    public static func ltrUnits(in text: String) -> [Range<Int>] {
        var text = text
        return text.withUTF8 { bytes in
            var units: [Range<Int>] = []
            var start = 0
            var offset = 0
            var hasAlnum = false
            var hasSymbol = false
            func finishWord() {
                if hasAlnum, hasSymbol, let range = unit(in: bytes, from: start, to: offset) {
                    units.append(range)
                }
                hasAlnum = false
                hasSymbol = false
            }
            while offset < bytes.count {
                let byte = bytes[offset]
                if isAlnum(byte) {
                    hasAlnum = true
                    offset += 1
                } else if byte < 128 {
                    if byte == 32 || (9...13).contains(byte) {
                        finishWord()
                        start = offset + 1
                    } else {
                        hasSymbol = true
                    }
                    offset += 1
                } else {
                    let scalar = scalar(at: offset, in: bytes)
                    let next = offset + scalar.utf8.count
                    if scalar.properties.isWhitespace {
                        finishWord()
                        start = next
                    } else {
                        hasSymbol = true
                    }
                    offset = next
                }
            }
            finishWord()
            return units
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte)
    }

    private static func isAlnum(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || isLetter(byte)
    }

    /// All offsets originate at scalar boundaries in String's validated UTF-8.
    private static func scalar(at offset: Int, in bytes: UnsafeBufferPointer<UInt8>) -> Unicode.Scalar {
        if bytes[offset] < 128 { return Unicode.Scalar(bytes[offset]) }
        var iterator = bytes[offset...].makeIterator()
        var parser = UTF8.ForwardParser()
        guard case .valid(let encoded) = parser.parseScalar(from: &iterator) else { preconditionFailure("Invalid String UTF-8") }
        return UTF8.decode(encoded)
    }

    /// A word can open each bracket kind anywhere in its core. Each missing
    /// counterpart only needs one search, even in a long chain of unmatched brackets.
    private static func hasMate(_ bracket: Unicode.Scalar, in bytes: Slice<UnsafeBufferPointer<UInt8>>, missing: inout UInt8) -> Bool {
        let pair: (mate: Unicode.Scalar, bit: UInt8)
        switch bracket {
        case "(": pair = (")", 1)
        case ")": pair = ("(", 1)
        case "[": pair = ("]", 2)
        case "]": pair = ("[", 2)
        case "{": pair = ("}", 4)
        case "}": pair = ("{", 4)
        case "<": pair = (">", 8)
        case ">": pair = ("<", 8)
        default: return false
        }
        if missing & pair.bit != 0 { return false }
        if bytes.contains(UInt8(pair.mate.value)) { return true }
        missing |= pair.bit
        return false
    }

    private static func unit(in bytes: UnsafeBufferPointer<UInt8>, from start: Int, to end: Int) -> Range<Int>? {
        var a = start
        var b = end
        var missing: UInt8 = 0
        while a < b {
            let c = scalar(at: a, in: bytes)
            guard openChars.contains(c), !hasMate(c, in: bytes[a..<b], missing: &missing) else { break }
            a += c.utf8.count
        }
        missing = 0
        while a < b {
            var last = b - 1
            while bytes[last] & 0xC0 == 0x80 { last -= 1 }
            let c = scalar(at: last, in: bytes)
            guard endChars.contains(c), !hasMate(c, in: bytes[a..<b], missing: &missing) else { break }
            b = last
        }

        // Trimming removes only punctuation. A word which reached this point
        // still contains at least one ASCII letter or digit.
        let core = bytes[a..<b]
        if core.allSatisfy({ $0 < 128 }) {
            return core.contains(where: { !isAlnum($0) }) ? a..<b : nil
        }
        let slash = UInt8(ascii: "/")
        let backslash = UInt8(ascii: "\\")
        guard core.contains(slash) || core.contains(backslash) else { return nil }
        let first = bytes[a]
        if first == slash || first == UInt8(ascii: "~") || first == UInt8(ascii: ".") { return a..<b }
        if core.count > 3, isLetter(first), bytes[a + 1] == UInt8(ascii: ":"), bytes[a + 2] == backslash || bytes[a + 2] == slash {
            return a..<b
        }
        guard let dot = core.lastIndex(of: UInt8(ascii: ".")), dot > a else { return nil }
        let ext = bytes[(dot + 1)..<b]
        return (1...8).contains(ext.count) && ext.allSatisfy(isAlnum) ? a..<b : nil
    }
}

// MARK: - 4. Single-Line Grapheme Run Layout (`rune::text::run`)

/// A string shaped once as a single line for per-grapheme cell advance/kerning lookup (`rune::text::Run`).
public struct TextRun: Hashable, Sendable {
    public let text: String
    public let hash: UInt64

    public init(_ text: String) {
        self.text = text
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 {
            h ^= UInt64(b)
            h &*= 0x100000001b3
        }
        self.hash = h
    }
}

/// A shaped single-line `TextRun` with per-grapheme quantized x offsets (`rune::text::RunLayout`).
public struct RunLayout: Sendable {
    public struct GraphemeEntry: Equatable, Sendable {
        public var utf8Offset: Int
        public var xPx: Float
    }

    public let text: String
    public let scale: Float
    public let graphemes: [GraphemeEntry]
    public let totalWidthPx: Float
    internal let cellLayout: TextRunCellLayout?

    public init(text: String, scale: Float, graphemes: [GraphemeEntry], totalWidthPx: Float) {
        self.text = text
        self.scale = scale
        self.graphemes = graphemes
        self.totalWidthPx = totalWidthPx
        self.cellLayout = nil
    }

    internal init(text: String, scale: Float, graphemes: [GraphemeEntry], totalWidthPx: Float, cellLayout: TextRunCellLayout?) {
        self.text = text
        self.scale = scale
        self.graphemes = graphemes
        self.totalWidthPx = totalWidthPx
        self.cellLayout = cellLayout
    }

    /// Device-pixel x of the grapheme starting at UTF-8 byte `offset`.
    public func x(atUTF8Offset offset: Int) -> Float? {
        guard let i = graphemeIndex(atUTF8Offset: offset) else { return nil }
        return graphemes[i].xPx
    }

    /// Point advance width of the grapheme starting at UTF-8 byte `offset`.
    public func advance(atUTF8Offset offset: Int, scale: Float? = nil) -> Float? {
        if let cellLayout { return cellLayout.advance(atByte: offset, scale: scale) }
        guard let i = graphemeIndex(atUTF8Offset: offset), i + 1 < graphemes.count else { return nil }
        let s = max(scale ?? self.scale, 1.0)
        return max(0, (graphemes[i + 1].xPx - graphemes[i].xPx) / s)
    }

    private func graphemeIndex(atUTF8Offset offset: Int) -> Int? {
        guard graphemes.count >= 2 else { return nil }
        var lo = 0
        var hi = graphemes.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if graphemes[mid].utf8Offset < offset {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        guard lo + 1 < graphemes.count, graphemes[lo].utf8Offset == offset else { return nil }
        return lo
    }
}

extension TextSystem {
    /// Shapes `run` as one line and records per-grapheme x/advance boundaries (`TextSystem::run_layout`).
    public func runLayout(_ run: TextRun, style: TextStyle, scale: Float = 1.0) -> RunLayout {
        let s = max(scale, 1.0)
        var single = style
        single.wrap = .noWrap
        if single.fontSmoothing == .systemDefault {
            single.fontSmoothing = smoothing
        }
        let shaped = shape(text: run.text, spans: nil, style: single, maxWidth: nil, pixelScale: s, emitGlyphs: false)
        var entries: [RunLayout.GraphemeEntry] = []
        var utf8Cursor = 0
        for ch in run.text {
            let xPt = caretRect(in: shaped, utf8Offset: utf8Cursor, pixelScale: s).x
            let xPx = (xPt * s * 64.0).rounded() / 64.0
            entries.append(RunLayout.GraphemeEntry(utf8Offset: utf8Cursor, xPx: xPx))
            utf8Cursor += ch.utf8.count
        }
        // The run ends at its width in 64ths of a pixel, as a text box does (`text_width`, #934).
        let endPx = TextBoxGeometry.textWidth(shaped.size.x * s)
        entries.append(RunLayout.GraphemeEntry(utf8Offset: run.text.utf8.count, xPx: max(0, endPx)))
        let cellLayout = cachedRunCellLayout(run, style: single, pixelScale: s)
        return RunLayout(text: run.text, scale: s, graphemes: entries, totalWidthPx: max(0, endPx), cellLayout: cellLayout)
    }

    /// Glyph quads for the grapheme starting at UTF-8 byte `utf8Offset` of `run`, positioned
    /// with the run's top-left at `origin` in logical points (`glyph_emit.rs:104`).
    public func glyphsIn(
        run: RunLayout,
        at utf8Offset: Int,
        scale: Float = 1.0,
        origin: Vec2 = .zero
    ) -> [PositionedGlyph] {
        _ = scale // Run holds its scale; retained for Rust `glyphs_in` signature compatibility.
        return run.cellLayout?.glyphsIn(atByte: utf8Offset, using: self, originPt: origin) ?? []
    }
}

// MARK: - 5. ApplePipeline, SmoothingSupport, Subpixel Quantisation (`coretext_match`, `support`, `macos/smoothing`)

/// Which stages of CoreGraphics' glyph pipeline run (`rune::text::ApplePipeline`).
public struct ApplePipeline: Equatable, Hashable, Sendable {
    public var dilate: Bool
    public var flatten: Bool
    public var hint: Bool

    public init(dilate: Bool, flatten: Bool, hint: Bool) {
        self.dilate = dilate
        self.flatten = flatten
        self.hint = hint
    }

    public static let smoothed = ApplePipeline(dilate: true, flatten: true, hint: true)
    public static let unsmoothed = ApplePipeline(dilate: false, flatten: true, hint: true)
}

/// Platform capability for a `FontSmoothing` mode (`rune::text::SmoothingSupport`).
public enum SmoothingSupport: Equatable, Sendable {
    case yes
    case fallback(String)
    case no(String)
}

extension ResolvedTextDisplayProfile {
    /// Deterministic headless default profile (`effectiveSubpixel == .none`, `lcdFilter == .box3`, non-OLED).
    public static let headlessDefault = ResolvedTextDisplayProfile()
}

extension SubpixelGeometryDescriptor {
    /// Packs this 2D subpixel geometry descriptor into the 64-byte GPU / CPU Boot uniform block.
    public func toRenderSubpixelGeometry() -> RenderSubpixelGeometry {
        let (g0, g1, g2, g3) = packedUniforms
        return RenderSubpixelGeometry(red: g0, green: g1, blue: g2, params: g3)
    }

    /// Converts this 2D subpixel geometry descriptor into the CPU outline rasterizer payload.
    ///
    /// When `forCachedAtlas && checkerboardParityFlip`, offsets along the parity-alternating axis
    /// (`offsetY` when `parityFlipVertical`, `offsetX` otherwise) are zeroed while preserving the
    /// static orthogonal offset and the sharp-Green / wider-low-pass-R/B Metamer filter radii so a
    /// position-independent atlas mask never bakes the wrong checkerboard parity.
    public func toOutlineSubpixel2D(forCachedAtlas: Bool) -> OutlineSubpixel2D {
        if forCachedAtlas && checkerboardParityFlip {
            if parityFlipVertical {
                return OutlineSubpixel2D(
                    red: SIMD4<Float>(red.offsetX, 0, red.filterRadiusX, red.filterRadiusY),
                    green: SIMD4<Float>(green.offsetX, 0, green.filterRadiusX, green.filterRadiusY),
                    blue: SIMD4<Float>(blue.offsetX, 0, blue.filterRadiusX, blue.filterRadiusY),
                    strength: subpixelStrength
                )
            }
            return OutlineSubpixel2D(
                red: SIMD4<Float>(0, red.offsetY, red.filterRadiusX, red.filterRadiusY),
                green: SIMD4<Float>(0, green.offsetY, green.filterRadiusX, green.filterRadiusY),
                blue: SIMD4<Float>(0, blue.offsetY, blue.filterRadiusX, blue.filterRadiusY),
                strength: subpixelStrength
            )
        }
        return OutlineSubpixel2D(
            red: red.packed,
            green: green.packed,
            blue: blue.packed,
            strength: subpixelStrength
        )
    }
}

/// Maps `(layout, filter)` to the packed R8 outline rasterizer coverage mode:
/// - Horizontal stripes (`.rgb`, `.bgr`): `3` (`.box3`), `5` (`.fir5`), `6` (`.light5`)
/// - Vertical stripes (`.vrgb`, `.vbgr`): `7` (`.box3`), `8` (`.fir5`), `9` (`.light5`)
/// - 2D non-stripe (`layout.is2DNonStripe`): `10` (`.box3`), `11` (`.fir5`), `12` (`.light5`)
/// - Grayscale (`.none`, `.unknown`): `0`
internal func lcdOutlineCoverageMode(layout: DisplaySubpixelLayout, filter: LcdFilterMode) -> UInt32 {
    if layout.isHorizontal {
        switch filter {
        case .box3: return 3
        case .fir5: return 5
        case .light5: return 6
        }
    }
    if layout.isVertical {
        switch filter {
        case .box3: return 7
        case .fir5: return 8
        case .light5: return 9
        }
    }
    if layout.is2DNonStripe {
        switch filter {
        case .box3: return 10
        case .fir5: return 11
        case .light5: return 12
        }
    }
    return 0
}

/// Resolved per-surface text display & subpixel gating context passed from `Runtime` to `TextSystem`/`GlyphAtlas`.
internal struct ResolvedTextContext: Sendable, Equatable, Hashable {
    var profile: ResolvedTextDisplayProfile
    /// True when a live `DisplayRenderingInfo`, explicit `TextDisplayPolicy`, or `RUNE_TEXT_*` env override is active.
    var hasDisplayOrPolicy: Bool
    /// True when policy or env explicitly requested a stripe subpixel layout (`.rgb`/`.bgr`/`.vrgb`/`.vbgr`).
    var explicitStripeRequest: Bool
    /// True when live Windows 1×–1.75× LCD with ClearType enabled is active.
    var liveWindowsClearTypeLCD: Bool
    /// True when subpixel AA is actively denied (explicit `.none`, OLED, Retina `>= 2×`, translucent target, ClearType off, or flat display).
    var subpixelDenied: Bool
    var scale: Float
    var srgbBlend: Bool
    var opaqueTarget: Bool
    /// Upstream horizontal LCD order. Swift's explicit layout, rotated stripes,
    /// patterned panels and surface safety checks take precedence.
    var horizontalOrder: SubpixelOrder? = nil

    var usesBGRMask: Bool {
        horizontalOrder == .bgr && !subpixelDenied && !explicitStripeRequest
            && !profile.effectiveSubpixel.isVertical && !profile.effectiveSubpixel.is2DNonStripe
    }

    // The top two bits are reserved by ResolvedTextDisplayProfile.packCacheKeyBits.
    // Keep channel-ordered tiles separate from spatial RGB tiles for Swift shaders.
    var maskProfileBits: UInt16 { profile.cacheKeyBits | (usesBGRMask ? 1 << 14 : 0) }

    /// Upstream BGR tiles have already swapped the outer channels in the atlas.
    /// Policy-selected Swift stripes are spatial samples reordered at draw time.
    func maskLayoutCode(_ layout: DisplaySubpixelLayout) -> Float {
        layout.is2DNonStripe || (layout == .bgr && usesBGRMask) ? 1 : layout.abiCode
    }

    /// Native BGR orders use grayscale box coverage on moving outline quads.
    /// Explicit Swift layouts retain their geometry-aware outline shaders.
    func directOutlineLayout(_ layout: DisplaySubpixelLayout) -> DisplaySubpixelLayout {
        layout == .bgr && usesBGRMask ? .none : layout
    }

    /// Active rotated 2D subpixel geometry from `profile`, or `nil` for grayscale / 1D stripes.
    var subpixelGeometry: SubpixelGeometryDescriptor? { profile.subpixelGeometry }
    /// Deterministic non-zero FNV-1a hash of `subpixelGeometry` (`0` when `subpixelGeometry == nil`).
    var geometryHash: UInt32 { profile.geometryHash }

    static let headlessDefault = ResolvedTextContext(
        profile: .headlessDefault,
        hasDisplayOrPolicy: false,
        explicitStripeRequest: false,
        liveWindowsClearTypeLCD: false,
        subpixelDenied: false,
        scale: 1.0,
        srgbBlend: true,
        opaqueTarget: true
    )

    /// Returns the effective subpixel layout (1D stripe or 2D non-stripe) for `mode` given runtime dual-source support.
    func effectiveSubpixel(for mode: FontSmoothing, dualSourceSupported: Bool) -> DisplaySubpixelLayout {
        guard dualSourceSupported, opaqueTarget else { return .none }
        let resolved = (mode == .systemDefault) ? FontSmoothing.platformDefault : mode
        if resolved.isLCD, !explicitStripeRequest, !subpixelDenied,
           !profile.effectiveSubpixel.isVertical, !profile.effectiveSubpixel.is2DNonStripe,
           let horizontalOrder {
            switch horizontalOrder {
            case .flat: return .none
            case .rgb: return .rgb
            case .bgr: return .bgr
            }
        }
        if !hasDisplayOrPolicy {
            if resolved.isLCD && !subpixelDenied {
                return .rgb
            }
            return .none
        }
        // 2D non-stripe subpixel geometry (PenTile, QD-OLED, S-Stripe, Large-Blue, WOLED RWBG/RGWB, custom).
        // DirectWrite `.clearType` (`DWRITE_TEXTURE_CLEARTYPE_3x1`) only supports equal-width horizontal
        // RGB/BGR, so `.clearType` returns `.none` (grayscale FLAT) while Windfoil non-native modes execute
        // full 2D geometry-aware subpixel rendering.
        if profile.uses2DSubpixelGeometry {
            if resolved == .windfoil || resolved == .windfoilChromium || resolved == .windfoilRgb {
                return profile.effectiveSubpixel
            }
            return .none
        }
        if profile.effectiveSubpixel.is2DNonStripe {
            return .none
        }
        if profile.effectiveSubpixel.isStripe {
            if resolved.isLCD {
                return profile.effectiveSubpixel
            }
            if (resolved == .windfoil || resolved == .windfoilChromium)
                && (explicitStripeRequest || liveWindowsClearTypeLCD || profile.effectivePanel == .rgbStripeOled) {
                return profile.effectiveSubpixel
            }
            return .none
        }
        if subpixelDenied {
            return .none
        }
        return resolved.isLCD ? .rgb : .none
    }

    /// Effective 1D/2D LCD defringing filter (`.box3` for headless default parity; `profile.lcdFilter` otherwise).
    var effectiveLcdFilter: LcdFilterMode {
        hasDisplayOrPolicy ? profile.lcdFilter : .box3
    }

    /// Packed R8 atlas coverage mode (`3/5/6` horizontal, `7/8/9` vertical, `10/11/12` 2D non-stripe, `0` grayscale).
    static func packedLCDCoverage(layout: DisplaySubpixelLayout, filter: LcdFilterMode) -> UInt32 {
        lcdOutlineCoverageMode(layout: layout, filter: filter)
    }

    /// Cache discriminator separating headless default (`display == nil`) from 1× flat /
    /// ClearType-off displays and isolating 2D display rotations & custom subpixel geometries
    /// (`geometryHash`) even when `effectiveSubpixel` enum case is unchanged.
    struct DesktopMaskKeyDiscriminator: Equatable, Hashable, Sendable {
        let profileBits: UInt16
        let subpixelMode: UInt8
        let lcdFilterMode: UInt8
        let geometryHash: UInt32
    }

    func desktopMaskKeyDiscriminator(for smoothing: FontSmoothing) -> DesktopMaskKeyDiscriminator {
        DesktopMaskKeyDiscriminator(
            profileBits: maskProfileBits,
            subpixelMode: effectiveSubpixel(for: smoothing, dualSourceSupported: true).rawValue,
            lcdFilterMode: effectiveLcdFilter.rawValue,
            geometryHash: profile.geometryHash
        )
    }

    /// Whether a change from `other` alters cached glyph rasterization/shaping.
    func rasterizationDiffers(from other: ResolvedTextContext) -> Bool {
        profile != other.profile
            || horizontalOrder != other.horizontalOrder
            || hasDisplayOrPolicy != other.hasDisplayOrPolicy
            || explicitStripeRequest != other.explicitStripeRequest
            || liveWindowsClearTypeLCD != other.liveWindowsClearTypeLCD
            || subpixelDenied != other.subpixelDenied
            || scale.bitPattern != other.scale.bitPattern
    }
}

extension TextCoreTextMatch {
    /// OLED-safe white endpoint replacing sRGB `windowsGamma.white` (`0.45`) when halation compensation is active.
    public static let oledSrgbWhiteExponent: Float = 0.80
}

public enum TextCoreTextMatch {
    public static let phases: Float = 60.0

    /// CoreGraphics subpixel quantisation steps per device pixel (`quantisation_steps`).
    public static func quantisationSteps(ppem: Float) -> Float {
        guard ppem > 0 else { return 5.0 }
        return min(5.0, 1.0 + floorf((100.0 / 3.0) / ppem))
    }

    /// Quantised pixel origin and sixtieth-pixel phase (`0..<60`) (`coretext_match::glyph_x`).
    public static func glyphX(_ x: Float, ppem: Float) -> (pixel: Float, phase: UInt8) {
        guard x.isFinite else { return (0, 0) }
        if abs(x) >= 8_388_608 { return (x, 0) }
        let steps = quantisationSteps(ppem: ppem)
        let quantized = floorf(((x * 256.0).rounded() / 256.0) * steps) / steps
        let fx = floorf(quantized)
        let phase = ((quantized - fx) * steps).rounded()
        if phase >= steps {
            return (fx + 1.0, 0)
        }
        return (fx, UInt8(phase * (phases / steps)))
    }

    /// Browser page default smoothing (`coretext_match::browser_default`).
    public static func browserDefault(platform: String, touchPoints: UInt32) -> FontSmoothing {
        let isMac = platform.prefix(3).lowercased() == "mac"
        return (isMac && touchPoints <= 1) ? .on : .off
    }

    /// Chromium's Windows grayscale gamma endpoints `[black, white]`.
    public static let windowsGamma: (black: Float, white: Float) = (1.12, 0.45)
    /// Chromium's Linux/ChromeOS grayscale gamma endpoints `[black, white]` (`SK_GAMMA_EXPONENT=1.2, CONTRAST=0.2`).
    public static let linuxGamma: (black: Float, white: Float) = (1.02, 0.83)

    /// Piecewise-linear mid-grey correction added to `windowsGamma` on Windows (`4bd55ea59`, upstream #976).
    private static let windowsCorrectionPoints: [(Float, Float)] = [
        (22.5, 0.0), (48.0, 0.143), (80.0, 0.148), (92.0, 0.177), (112.0, 0.107),
        (127.5, 0.0), (128.5, 0.0), (144.0, 0.078), (173.5, 0.0),
    ]

    public static func windowsCorrection(luma255 luma: Float) -> Float {
        var prev: (Float, Float) = (0.0, 0.0)
        for (at, by) in windowsCorrectionPoints {
            if luma <= at {
                return prev.1 + (by - prev.1) * (luma - prev.0) / (at - prev.0)
            }
            prev = (at, by)
        }
        return 0.0
    }

    /// Coverage exponent for a grayscale mask drawn with premultiplied ink (`coverage_exponent`).
    /// Includes Windows mid-grey correction (`4bd55ea59`) and Linux Chromium gamma across `Off` and
    /// all Chromium-weight outline modes (`7e6ffa31b`, upstream #2727).
    public static func coverageExponent(mode: FontSmoothing, fill: [Float], apple: Bool, windows: Bool) -> Float {
        coverageExponent(mode: mode, fill: fill, apple: apple, windows: windows, srgbBlend: true, profile: .headlessDefault)
    }

    /// Display- and blend-space-aware coverage exponent for premultiplied RGBA `fill`.
    public static func coverageExponent(
        mode: FontSmoothing,
        fill: [Float],
        apple: Bool,
        windows: Bool,
        srgbBlend: Bool,
        profile: ResolvedTextDisplayProfile = .headlessDefault
    ) -> Float {
        guard fill.count >= 4 else { return 1 }
        return coverageExponent(
            mode: mode,
            premultiplied: SIMD4(fill[0], fill[1], fill[2], fill[3]),
            apple: apple,
            windows: windows,
            srgbBlend: srgbBlend,
            profile: profile
        )
    }

    /// Display- and blend-space-aware coverage exponent on the active raster platform.
    public static func coverageExponent(
        smoothing: FontSmoothing,
        fill: SIMD4<Float>,
        srgbBlend: Bool = true,
        profile: ResolvedTextDisplayProfile = .headlessDefault
    ) -> Float {
        let platform = TextRasterPlatform.current
        return coverageExponent(
            mode: smoothing,
            premultiplied: fill,
            apple: platform == .macDesktop || platform == .appleMobile,
            windows: platform == .windows,
            srgbBlend: srgbBlend,
            profile: profile
        )
    }

    internal static func coverageExponent(
        mode: FontSmoothing,
        premultiplied fill: SIMD4<Float>,
        apple: Bool,
        windows: Bool,
        srgbBlend: Bool = true,
        profile: ResolvedTextDisplayProfile = .headlessDefault
    ) -> Float {
        guard fill.w > 0 else { return 1 }
        let resolved = (mode == .systemDefault) ? FontSmoothing.classic : mode
        let directWrite = (resolved == .directWrite || resolved == .clearType) && windows
        let chromium = resolved.isChromiumOutline
        let oledHalation = profile.oledMode && profile.halationCompensationEnabled

        if !srgbBlend {
            // Linear-light compositing: fill.rgb is already linear. Never emit sRGB's 0.45 white boost.
            let linearLuma = ((0.2126 * fill.x + 0.7152 * fill.y + 0.0722 * fill.z) / fill.w).clamped01()
            if oledHalation {
                if directWrite { return 1.0 }
                if linearLuma >= 0.5 {
                    let bright = (linearLuma - 0.5) * 2.0
                    return 1.0 + 0.12 * bright
                }
                if (apple && !chromium) || resolved == .on || resolved == .windfoil {
                    return 1.0
                }
                return 0.95 + 0.05 * (linearLuma * 2.0)
            }
            if (apple && !chromium) || directWrite || resolved == .on || resolved == .windfoil {
                return 1.0
            }
            return 0.95 + 0.05 * linearLuma
        }

        if oledHalation {
            if directWrite { return 1.0 }
            func decodeSRGB(_ c: Float) -> Float {
                c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
            }
            let r = decodeSRGB((fill.x / fill.w).clamped01())
            let g = decodeSRGB((fill.y / fill.w).clamped01())
            let b = decodeSRGB((fill.z / fill.w).clamped01())
            let linearLuma = (0.2126 * r + 0.7152 * g + 0.0722 * b).clamped01()
            if (apple && !chromium) || resolved == .on || resolved == .windfoil {
                if linearLuma >= 0.5 {
                    let bright = (linearLuma - 0.5) * 2.0
                    return 1.0 + 0.08 * bright
                }
                return 1.0
            }
            let srgbLuma = ((0.2126 * fill.x + 0.7152 * fill.y + 0.0722 * fill.z) / fill.w).clamped01()
            let black = (windows || apple) ? windowsGamma.black : linuxGamma.black
            let white: Float = (windows || apple) ? oledSrgbWhiteExponent : max(linuxGamma.white, 0.88)
            return black + (white - black) * srgbLuma
        }

        if (apple && !chromium) || directWrite || resolved == .on || resolved == .windfoil {
            return 1.0
        }
        let (black, white) = (windows || apple) ? windowsGamma : linuxGamma
        let luma = ((0.2126 * fill.x + 0.7152 * fill.y + 0.0722 * fill.z) / fill.w).clamped01()
        let line = black + (white - black) * luma
        return windows ? (line + windowsCorrection(luma255: luma * 255.0)) : line
    }
}

/// With WASI the browser supplies the font rasterizer and its smoothing convention.
private enum TextRasterPlatform: Int32 {
    // The browser bridge returns these values from rune_browser_text_platform().
    case other = 0, macDesktop = 1, appleMobile = 2, windows = 3

    static let current: Self = {
        #if os(macOS)
        return .macDesktop
        #elseif canImport(Darwin)
        return .appleMobile
        #elseif os(Windows)
        return .windows
        #elseif os(WASI) && canImport(CRuneDesktopText)
        return Self(rawValue: rune_browser_text_platform()) ?? .other
        #else
        return .other
        #endif
    }()
}

extension TextSystem {
    /// Returns the grayscale mask exponent for this text system's smoothing mode and paint color.
    public func coverageExponent(_ premultiplied: SIMD4<Float>) -> Float {
        coverageExponent(premultiplied, mode: smoothing)
    }

    internal func coverageExponent(_ premultiplied: SIMD4<Float>, mode: FontSmoothing, srgbBlend: Bool? = nil) -> Float {
        let ctx = displayContext
        return TextCoreTextMatch.coverageExponent(
            smoothing: mode,
            fill: premultiplied,
            srgbBlend: srgbBlend ?? ctx.srgbBlend,
            profile: ctx.profile
        )
    }
}

extension FontSmoothing {
    /// Every mode in the order a setting lists them (`FontSmoothing::ALL`).
    public static let all: [FontSmoothing] = [
        .windfoil,
        .windfoilChromium,
        .slug,
        .windfoilRgb,
        .hintedGpu,
        .hinted,
        .directWrite,
        .clearType,
        .on,
        .off,
    ]

    public static var classic: FontSmoothing {
        #if os(Windows)
        return .directWrite
        #else
        return TextRasterPlatform.current == .macDesktop ? .on : .off
        #endif
    }

    public static var platformDefault: FontSmoothing {
        classic == .on ? .on : .windfoilChromium
    }

    public var isOutlineMode: Bool {
        switch self {
        case .windfoil, .windfoilChromium, .slug, .hintedGpu, .hinted, .windfoilRgb:
            return true
        case .on, .off, .directWrite, .clearType, .systemDefault:
            return false
        }
    }

    public var isChromiumOutline: Bool {
        switch self {
        case .windfoilChromium, .slug, .hintedGpu, .hinted, .windfoilRgb:
            return true
        case .windfoil, .on, .off, .directWrite, .clearType, .systemDefault:
            return false
        }
    }

    public var isLCD: Bool {
        self == .windfoilRgb || self == .clearType
    }

    public func drawn(lcdOK: Bool) -> FontSmoothing {
        if !lcdOK {
            if self == .windfoilRgb { return .windfoilChromium }
            if self == .clearType { return .directWrite }
        }
        return self
    }

    /// The CoreGraphics stages glyphs rasterise with: all of them for `.on`, all but the dilation
    /// for `.off`. On macOS `.on` draws as `.off` when the user turned smoothing off
    /// (`AppleFontSmoothing` 0), as AppKit and SwiftUI then do (`#954`).
    /// Non-`.on` modes never query `AppleFontSmoothing` (upstream e1394b86f).
    public var pipeline: ApplePipeline {
        guard honoursUserSmoothing else { return pipeline(smoothingAllowedByUser: true) }
        return pipeline(smoothingAllowedByUser: AppleFontSmoothingPreference.smoothingAllowedByUser)
    }

    public func support(
        outlinesAvailable: Bool = true,
        dualSourceSupported: Bool = true,
        isWindows: Bool = {
            #if os(Windows)
            return true
            #else
            return false
            #endif
        }()
    ) -> SmoothingSupport {
        let resolved = (self == .systemDefault) ? Self.classic : self
        let outlinesOut = !outlinesAvailable
        let noDual = !dualSourceSupported
        switch resolved {
        case .directWrite where !isWindows:
            return .no("DirectWrite is Windows only")
        case .clearType where !isWindows:
            return .no("ClearType is Windows only")
        case .clearType where noDual,
             .windfoilRgb where noDual || outlinesOut:
            return .fallback("This GPU can't blend subpixel text (dual-source blending), so it draws grayscale")
        case .slug where outlinesOut:
            return .no("Slug draws on the GPU, and this renderer can't build its shader")
        default:
            if outlinesOut && resolved.isOutlineMode {
                return .fallback("This renderer can't build the outline shader: the CPU fills the same coverage, and moving text scales its masks")
            }
            return .yes
        }
    }
}

// MARK: - 6. Free Measurement API (`measure.rs`) & RichLayoutOptions (`rich_layout.rs`) & Icon Swap (`icon.rs`)

public enum TextBaseDirection: Sendable, Hashable, Codable {
    case auto
    case ltr
    case rtl
}

/// Options for `TextSystem.layoutRich(with:)` (`rune::text::RichLayoutOptions`).
public struct RichLayoutOptions: Equatable, Sendable {
    public var align: TextAlign
    public var wrapAnywhere: Bool
    public var direction: TextBaseDirection
    public var lineHeightMode: LineHeightMode
    public var monoTabColumns: Int {
        didSet { monoTabColumns = min(255, max(1, monoTabColumns)) }
    }

    public init(align: TextAlign = .leading, wrapAnywhere: Bool = false, direction: TextBaseDirection = .auto,
                monoTabColumns: Int = defaultMonoTabColumns, lineHeightMode: LineHeightMode = .relative) {
        self.align = align
        self.wrapAnywhere = wrapAnywhere
        self.direction = direction
        self.monoTabColumns = min(255, max(1, monoTabColumns))
        self.lineHeightMode = lineHeightMode
    }

    public func aligned(_ align: TextAlign) -> RichLayoutOptions {
        var c = self; c.align = align; return c
    }

    public func wrappingAnywhere(_ on: Bool = true) -> RichLayoutOptions {
        var c = self; c.wrapAnywhere = on; return c
    }

    public func directed(_ direction: TextBaseDirection) -> RichLayoutOptions {
        var c = self; c.direction = direction; return c
    }

    /// Strict logical left-to-right byte order, bypassing UAX #9 reordering and explicit bidi
    /// controls such as U+202E (`RichLayoutOptions::byte_order`, upstream 17b7cc5ac). Off by default.
    public var byteOrder: Bool = false

    /// `RichLayoutOptions::byte_order`.
    public func byteOrder(_ enabled: Bool) -> RichLayoutOptions {
        var c = self; c.byteOrder = enabled; return c
    }
}

/// Each thread measures with its own shaper and bounded ink cache (`text/measure.rs`).
internal final class ThreadTextMeasurer {
    static var current: ThreadTextMeasurer {
        let dictionary = RuneExecutionContext.locals
        let key = "rune.text.measurer"
        if let current = dictionary[key] as? ThreadTextMeasurer { return current }
        let current = ThreadTextMeasurer()
        dictionary[key] = current
        return current
    }

    private(set) var fallbackStorage: TextSystem?
    private(set) var fallbackCalls: UInt32 = 0
    private var measuringFallback = false
    var lent: TextSystem?
    var inkCache = TextInkCache()

    func withSystem<T>(_ body: (TextSystem) throws -> T) rethrows -> T {
        try borrow(countingMeasurement: true, body)
    }

    func readContext<T>(_ body: (TextSystem) -> T) -> T {
        borrow(countingMeasurement: false, body)
    }

    private func borrow<T>(countingMeasurement: Bool, _ body: (TextSystem) throws -> T) rethrows -> T {
        if let window = lent, FontFamiliesRegistry.threadOverride == nil {
            lent = nil
            defer { lent = window }
            return try body(window)
        }
        let families = FontFamiliesRegistry.snapshot()
        // Reentrant host layout may request another measurement. Never
        // let it replace the active system's fonts or mutable shaper.
        if measuringFallback { return try body(TextSystem(measuring: families)) }
        measuringFallback = true
        defer { measuringFallback = false }
        let system: TextSystem
        if let existing = fallbackStorage, existing.followMeasurementFontFamilies(families) {
            system = existing
        } else {
            system = TextSystem(measuring: families)
            fallbackStorage = system
            fallbackCalls = 0
        }
        // Worker threads have no window commit or idle clock. Age their
        // caches in 64-call windows and sweep before each 256th measure.
        if countingMeasurement {
            fallbackCalls &+= 1
            if fallbackCalls.isMultiple(of: 64) { system.endCommit() }
            if fallbackCalls.isMultiple(of: 256) { system.trimUnusedLocal() }
        }
        return try body(system)
    }

    /// Release the whole fallback shaper at rest, keeping shared fonts
    /// and any borrowed window system. A busy fallback stays in use.
    func restFallback() {
        guard !measuringFallback else { return }
        fallbackStorage = nil
        fallbackCalls = 0
        inkCache = TextInkCache()
    }
}

/// Shared measurement entry points mirroring `rune::text::{measure, measure_with, content_widths, advance}`.
public enum TextMeasure {
    /// Free measures made while building the view use the same system as the window's layout.
    public static func withLentSystem<T>(_ system: TextSystem, _ body: () throws -> T) rethrows -> T {
        let measurer = ThreadTextMeasurer.current
        let previous = measurer.lent
        measurer.lent = system
        defer { measurer.lent = previous }
        return try body()
    }

    /// Temporarily overrides font bytes and families for measurement on this thread (`measure::with_fonts`).
    public static func withFonts<R>(_ fonts: [Data], sans: String, mono: String, _ body: () throws -> R) rethrows -> R {
        try FontFamiliesRegistry.withFonts(fonts, sans: sans, mono: mono, body)
    }

    /// The metrics a cache in a view will use, including a lent window's own family slots.
    package static var currentFontEpoch: UInt64 {
        ThreadTextMeasurer.current.readContext { $0.currentFontEpoch }
    }

    public static func measure(
        _ text: String,
        spans: [TextSpan] = [],
        style: TextStyle,
        maxWidth: Float? = nil
    ) -> Vec2 {
        measureWith(text, spans: spans, style: style, maxWidth: maxWidth, options: RichLayoutOptions())
    }

    public static func measureWith(
        _ text: String,
        spans: [TextSpan] = [],
        style: TextStyle,
        maxWidth: Float? = nil,
        options: RichLayoutOptions
    ) -> Vec2 {
        let effectiveStyle = options.applying(to: style, wrapping: maxWidth != nil)
        return ThreadTextMeasurer.current.withSystem { system in
            let shaped = system.shape(
                text: text,
                spans: spans.isEmpty ? nil : spans,
                style: effectiveStyle,
                maxWidth: maxWidth,
                pixelScale: 1.0,
                emitGlyphs: false
            )
            // Chromium keeps a text run's width to a 64th of a point (`text_width`, #934).
            return Vec2(TextBoxGeometry.textWidth(shaped.size.x), shaped.size.y)
        }
    }

    public static func contentWidths(_ text: String, spans: [TextSpan] = [], style: TextStyle) -> (min: Float, max: Float) {
        contentWidthsWith(text, spans: spans, style: style, options: RichLayoutOptions())
    }

    public static func advance(_ text: String, style: TextStyle) -> Float {
        var single = style
        single.wrap = .noWrap
        return ThreadTextMeasurer.current.withSystem { system in
            system.shape(text: text, spans: nil, style: single, maxWidth: nil, pixelScale: 1, emitGlyphs: false).size.x
        }
    }
}

/// App-wide alternative icon swap & size swap registry (`set_icon_swap` / `set_icon_swap_size` / `icon_coverage_at`).
public enum IconSwapRegistry {
    public typealias SwapHandler = @Sendable (SVGIcon) -> SVGIcon?
    public typealias SizeHandler = @Sendable (Float) -> Float

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var swap: SwapHandler?
        var swapSize: SizeHandler?
        var generation: UInt64 = 1
    }

    private static let state = State()

    /// Invalidate a resident raster when the app changes its SVG substitution policy.
    internal static var swapGeneration: UInt64 { state.lock.withLock { state.generation } }

    public static func setIconSwap(_ handler: SwapHandler?) {
        state.lock.lock()
        state.swap = handler
        state.generation &+= 1
        state.lock.unlock()
    }

    public static func setIconSwapSize(_ handler: SizeHandler?) {
        state.lock.lock()
        state.swapSize = handler
        state.generation &+= 1
        state.lock.unlock()
    }

    public static func resolvedIcon(for icon: SVGIcon) -> (icon: SVGIcon, wasSwapped: Bool) {
        guard icon.owned == nil else { return (icon, false) }
        state.lock.lock()
        let swap = state.swap
        state.lock.unlock()
        if let swap, let replacement = swap(icon) {
            return (replacement, true)
        }
        return (icon, false)
    }

    public static func resolvedSize(for icon: SVGIcon, requestedSize: Float) -> Float {
        guard icon.owned == nil else { return requestedSize }
        state.lock.lock()
        let swap = state.swap
        let sizeFn = state.swapSize
        state.lock.unlock()
        guard let swap, let sizeFn, swap(icon) != nil else { return requestedSize }
        return sizeFn(requestedSize)
    }

    public static func iconCoverageAt(icon: SVGIcon, pixelSize: Int) -> [UInt8] {
        guard pixelSize > 0, pixelSize <= GaneshIcon.maxIconPx else { return [] }
        let (resolved, _) = resolvedIcon(for: icon)
        return GlyphAtlas.rasterizeIconBitmap(resolved, pixelSize: pixelSize)
    }

    public static func iconCoveragePlaced(icon: SVGIcon, pixelSize: Int, origin: SIMD2<Float>) -> [UInt8] {
        guard pixelSize > 0, pixelSize <= GaneshIcon.maxIconPx else { return [] }
        let (resolved, _) = resolvedIcon(for: icon)
        return GaneshIcon.coverageAt(resolved, pixelSize: pixelSize, origin: GPoint(x: origin.x, y: origin.y))
    }
}
