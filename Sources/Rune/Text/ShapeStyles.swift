import Foundation
#if canImport(CoreText)
import CoreText
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Per-span family/feature resolution and per-script fallback stack composition for shaping
// (`rune_text::layout::shape_styles`, upstream `2bc25b066`, #3228).

/// One elementary interval of shaped text with its resolved per-span overrides and, when inside a
/// registered script run, the script whose fallback families extend its font's cascade
/// (`ResolvedSpanStyles`).
struct ResolvedSpanSegment: Equatable {
    /// UTF-8 byte range in the authored text.
    var range: Range<Int>
    /// The `SpanStyle.flatten` family override covering the range, if any.
    var family: SpanFamily?
    /// The layered OpenType feature overrides covering the range.
    var features: [FontFeature]
    /// The registered script covering the range (`script_runs`), if any.
    var script: ScriptTag?
}

enum ShapeStyles {
    /// Splits `text` at every flattened span-style, script-run, and layout-span boundary inside a
    /// styled or script range so each subrange keeps its own families first, then the registered
    /// script fallbacks (`resolve_span_and_script_styles`). Ranges not on char boundaries are dropped.
    static func segments(
        text: String,
        spanStyles: [SpanStyle],
        scriptRuns runs: [(range: Range<Int>, tag: ScriptTag)],
        extraCuts: [Int] = []
    ) -> [ResolvedSpanSegment] {
        let flat = SpanStyle.flatten(SpanStyle.sanitize(spanStyles, in: text))
        guard !flat.isEmpty || !runs.isEmpty else { return [] }
        var cuts: [Int] = extraCuts
        for s in flat { cuts.append(s.start); cuts.append(s.end) }
        for r in runs { cuts.append(r.range.lowerBound); cuts.append(r.range.upperBound) }
        cuts = Array(Set(cuts)).sorted()
        var out: [ResolvedSpanSegment] = []
        var fi = 0
        var ri = 0
        for w in 0..<max(0, cuts.count - 1) {
            let a = cuts[w]
            let b = cuts[w + 1]
            guard a < b else { continue }
            while fi < flat.count, flat[fi].end <= a { fi += 1 }
            while ri < runs.count, runs[ri].range.upperBound <= a { ri += 1 }
            let style = (fi < flat.count && flat[fi].start <= a && b <= flat[fi].end) ? flat[fi] : nil
            let script = (ri < runs.count && runs[ri].range.lowerBound <= a && b <= runs[ri].range.upperBound) ? runs[ri].tag : nil
            guard style != nil || script != nil else { continue }
            let seg = ResolvedSpanSegment(range: a..<b, family: style?.spanFamily, features: style?.spanFeatures ?? [], script: script)
            if var last = out.last, last.range.upperBound == a, last.family == seg.family,
               last.features == seg.features, last.script == seg.script {
                last.range = last.range.lowerBound..<b
                out[out.count - 1] = last
            } else {
                out.append(seg)
            }
        }
        return out
    }

    /// `style` with a span's own layout overrides (weight, italic, mono, size) applied, matching
    /// the attributed-string span loop in `prepareShape`.
    static func spanStyle(_ style: TextStyle, span: TextSpan?) -> TextStyle {
        guard let span else { return style }
        var sub = style
        if let w = span.weight { sub.weight = w }
        if span.italic { sub.italic = true }
        if span.monospace { sub.family = .monospace }
        if let sz = span.size { sub.size = sz }
        return sub
    }

    /// `sub` with a segment's family and layered features applied (`own_family_names` +
    /// `merge_parley_features`). Features layer on the element's (or span's) `features`.
    static func applying(_ seg: ResolvedSpanSegment, to sub: TextStyle) -> TextStyle {
        var out = sub
        if let family = seg.family { out.family = family.fontFamily }
        if !seg.features.isEmpty {
            let merged = SpanStyle.mergeFeatures(SpanStyle.parseCSSFeatures(sub.features), seg.features)
            out.features = FontFeature.cssList(merged)
        }
        out.spanStyles = []
        return out
    }

    /// UTF-16 offsets of the UTF-8 byte offsets `bytes` (sorted ascending) within `text`.
    static func utf16Offsets(of bytes: [Int], in text: String) -> [Int: Int] {
        var out: [Int: Int] = [:]
        guard !bytes.isEmpty else { return out }
        var want = 0
        var u8 = 0
        var u16 = 0
        for scalar in text.unicodeScalars {
            while want < bytes.count, bytes[want] <= u8 {
                out[bytes[want]] = u16
                want += 1
            }
            if want == bytes.count { return out }
            u8 += scalar.utf8.count
            u16 += scalar.utf16.count
        }
        while want < bytes.count {
            out[bytes[want]] = u16
            want += 1
        }
        return out
    }
}

#if canImport(CoreText) && canImport(CoreGraphics)

/// Fonts whose cascade list leads with an app's registered script fallback families.
private final class ScriptCascadeFonts: @unchecked Sendable {
    struct Key: Hashable {
        let font: FontRef
        let families: [String]
    }

    /// Hashes and compares a `CTFont` by CoreFoundation identity.
    struct FontRef: Hashable {
        let font: CTFont
        func hash(into hasher: inout Hasher) { hasher.combine(CFHash(font)) }
        static func == (a: FontRef, b: FontRef) -> Bool { CFEqual(a.font, b.font) }
    }

    let lock = NSLock()
    var cache: [Key: CTFont] = [:]

    static let shared = ScriptCascadeFonts()

    func font(_ base: CTFont, families: [String]) -> CTFont {
        let key = Key(font: FontRef(font: base), families: families)
        if let hit = lock.withLock({ cache[key] }) { return hit }
        let resolved = FontFamiliesRegistry.resolveFamilyCandidates(families)
        var cascade: [CTFontDescriptor] = resolved.map {
            CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: $0] as CFDictionary)
        }
        if let existing = CTFontCopyAttribute(base, kCTFontCascadeListAttribute) as? [CTFontDescriptor] {
            cascade.append(contentsOf: existing)
        }
        let desc = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base),
            [kCTFontCascadeListAttribute: cascade] as CFDictionary
        )
        let font = CTFontCreateCopyWithAttributes(base, CTFontGetSize(base), nil, desc)
        lock.withLock {
            if cache.count > 256 { cache.removeAll(keepingCapacity: true) }
            cache[key] = font
        }
        return font
    }
}

extension TextSystem {
    /// `base` with `families` tried ahead of its own system cascade, so a run whose own font lacks
    /// a glyph falls back to the app's registered script faces before the OS fallbacks
    /// (`finish_family_stack`).
    func scriptFallbackFont(_ base: CTFont, families: [String]) -> CTFont {
        guard !families.isEmpty else { return base }
        return ScriptCascadeFonts.shared.font(base, families: families)
    }

    /// Applies per-range font families, layered OpenType features (`style.spanStyles` plus any
    /// `TextSpan.fontFamily`/`fontFeatures`), and per-script fallback cascades onto the shaped
    /// attributed string (`TextSystem::layout_input` span/script styles, upstream `2bc25b066`).
    func applySpanStylesAndScriptFallbacks(
        _ attrStr: CFMutableAttributedString,
        authText: String,
        spans: [TextSpan]?,
        style: TextStyle,
        scale: Float,
        markerMap: ShapedText.MarkerMap
    ) {
        let spanStyles = TextSpan.spanStyles(in: spans) + style.spanStyles
        let registered = scriptFallbacks.snapshot
        let runs = scriptRuns(authText, registered: registered)
        guard !spanStyles.isEmpty || !runs.isEmpty else { return }

        // Layout span boundaries keep each span's weight/italic/size/mono inside a styled range.
        var spanRanges: [(range: Range<Int>, span: TextSpan)] = []
        if let spans {
            var cursor = 0
            for span in spans {
                let n = span.text.utf8.count
                if n > 0 { spanRanges.append((cursor..<(cursor + n), span)) }
                cursor += n
            }
        }
        let segments = ShapeStyles.segments(
            text: authText,
            spanStyles: spanStyles,
            scriptRuns: runs,
            extraCuts: spanRanges.flatMap { [$0.range.lowerBound, $0.range.upperBound] }
        )
        guard !segments.isEmpty else { return }
        let bytes = Array(Set(segments.flatMap { [$0.range.lowerBound, $0.range.upperBound] })).sorted()
        let u16 = ShapeStyles.utf16Offsets(of: bytes, in: authText)
        let fullLen = CFAttributedStringGetLength(attrStr)
        var si = 0
        for seg in segments {
            while si < spanRanges.count, spanRanges[si].range.upperBound <= seg.range.lowerBound { si += 1 }
            let span = si < spanRanges.count && spanRanges[si].range.lowerBound <= seg.range.lowerBound ? spanRanges[si].span : nil
            let sub = ShapeStyles.applying(seg, to: ShapeStyles.spanStyle(style, span: span))
            var font = resolveCTFont(style: sub, pixelScale: scale)
            if let tag = seg.script, let families = registered[tag], !families.isEmpty {
                font = scriptFallbackFont(font, families: families)
            }
            guard let lo16 = u16[seg.range.lowerBound], let hi16 = u16[seg.range.upperBound] else { continue }
            let lo = markerMap.shapedU16ForSpanBoundary(lo16, isEnd: false)
            let hi = min(fullLen, markerMap.shapedU16ForSpanBoundary(hi16, isEnd: true))
            guard lo < hi else { continue }
            CFAttributedStringSetAttribute(attrStr, CFRangeMake(lo, hi - lo), kCTFontAttributeName, font)
        }
    }
}
#endif
