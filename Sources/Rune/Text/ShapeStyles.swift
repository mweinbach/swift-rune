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
    var letterSpacing: Float? = nil
    var pua = false
    var keyboard = false
    var emoji = false
}

enum ShapeStyles {
    /// Splits `text` at every flattened span-style, script-run, and layout-span boundary inside a
    /// styled or script range so each subrange keeps its own families first, then the registered
    /// script fallbacks (`resolve_span_and_script_styles`). Ranges not on char boundaries are dropped.
    static func segments(
        text: String,
        spanStyles: [SpanStyle],
        scriptRuns runs: [(range: Range<Int>, tag: ScriptTag)],
        extraCuts: [Int] = [],
        puaRanges: [Range<Int>] = [],
        keyboardRanges: [Range<Int>] = [],
        emojiRanges: [Range<Int>] = [],
        scratch: TextShapeScratch? = nil
    ) -> [ResolvedSpanSegment] {
        let flat = SpanStyle.flatten(SpanStyle.sanitize(spanStyles, in: text))
        guard !flat.isEmpty || !runs.isEmpty || !puaRanges.isEmpty || !keyboardRanges.isEmpty || !emojiRanges.isEmpty else { return [] }
        var cuts = [Int]()
        if let scratch { swap(&cuts, &scratch.cuts) }
        cuts.append(contentsOf: extraCuts)
        for range in emojiRanges { cuts.append(range.lowerBound); cuts.append(range.upperBound) }
        for range in keyboardRanges { cuts.append(range.lowerBound); cuts.append(range.upperBound) }
        for range in puaRanges { cuts.append(range.lowerBound); cuts.append(range.upperBound) }
        for s in flat { cuts.append(s.start); cuts.append(s.end) }
        for r in runs { cuts.append(r.range.lowerBound); cuts.append(r.range.upperBound) }
        // Duplicate cuts form empty intervals, skipped below.
        cuts.sort()
        var out = [ResolvedSpanSegment]()
        if let scratch { swap(&out, &scratch.resolved) }
        var fi = 0
        var ri = 0
        var pi = 0
        var ki = 0
        var ei = 0
        for w in 0..<max(0, cuts.count - 1) {
            let a = cuts[w]
            let b = cuts[w + 1]
            guard a < b else { continue }
            while fi < flat.count, flat[fi].end <= a { fi += 1 }
            while ri < runs.count, runs[ri].range.upperBound <= a { ri += 1 }
            let style = (fi < flat.count && flat[fi].start <= a && b <= flat[fi].end) ? flat[fi] : nil
            let script = (ri < runs.count && runs[ri].range.lowerBound <= a && b <= runs[ri].range.upperBound) ? runs[ri].tag : nil
            while pi < puaRanges.count, puaRanges[pi].upperBound <= a { pi += 1 }
            let pua = pi < puaRanges.count && puaRanges[pi].lowerBound <= a && b <= puaRanges[pi].upperBound
            while ki < keyboardRanges.count, keyboardRanges[ki].upperBound <= a { ki += 1 }
            var keyboard = ki < keyboardRanges.count
                && keyboardRanges[ki].lowerBound <= a && b <= keyboardRanges[ki].upperBound
            while ei < emojiRanges.count, emojiRanges[ei].upperBound <= a { ei += 1 }
            let emoji = ei < emojiRanges.count && emojiRanges[ei].contains(a)
            if emoji { keyboard = false }
            if case .named = style?.spanFamily { keyboard = false }
            guard style != nil || script != nil || pua || keyboard || emoji else { continue }
            // Not coalesced: every cut (including layout span edges) keeps its own segment so each
            // span's weight/italic/size/mono resolves separately.
            out.append(ResolvedSpanSegment(range: a..<b, family: style?.spanFamily, features: style?.spanFeatures ?? [], script: script, letterSpacing: style?.spanLetterSpacing, pua: pua, keyboard: keyboard, emoji: emoji))
        }
        scratch?.cuts = cuts
        scratch?.resolved = out
        return out
    }

    /// `style` with a span's own layout overrides (weight, italic, mono, size) applied, matching
    /// the attributed-string span loop in `prepareShape`.
    static func spanStyle(_ style: TextStyle, span: TextSpan?) -> TextStyle {
        guard let span else { return style }
        var sub = style
        if let w = span.weight { sub.weight = w }
        if span.italic { sub.italic = true }
        if span.monospace {
            if !style.family.isMonospace { sub.features = "" }
            sub.family = .monospace
        }
        if let sz = span.size { sub.size = sz }
        return sub
    }

    /// `sub` with a segment's family and layered features applied (`own_family_names` +
    /// `merge_parley_features`). Features layer on the element's (or span's) `features`.
    static func applying(_ seg: ResolvedSpanSegment, to sub: TextStyle) -> TextStyle {
        var out = sub
        if let family = seg.family {
            if family.isMono && !sub.family.isMonospace { out.features = "" }
            out.family = family.fontFamily
        }
        if !seg.features.isEmpty {
            let merged = normalizeFeatureList(SpanStyle.parseCSSFeatures(out.features) + seg.features)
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

    /// Core Text has already applied track zero in device pixels. Retarget
    /// it to the authored point size, retaining explicit tracking overrides.
    func coreTextSpacingPx(for run: TextStyle, base: TextStyle, scale: Float,
                           tracked: Bool, override: Float? = nil) -> Float {
        let size = run.size
        guard size > 0 else { return (override ?? 0) * scale }
        let px = (override ?? base.letterSpacing) * scale
        guard let curve = primaryTrak(family: run.family, weight: run.weight, italic: run.italic) else { return px }
        let points = Trak.points(size: size, style: base)
        let explicit = SpanStyle.parseCSSFeatures(run.features).last { $0.tag == "trak" }
        var enabled = tracked
        if let explicit {
            enabled = explicit.value != 0
        } else if enabled, !familyFeaturesMap.isEmpty {
            let font = resolveCTFont(style: run, pixelScale: scale)
            let family = CTFontCopyFamilyName(font) as String
            let selected = ResolvedFamilySettings(selection: localFontSelection, stack: "", base: "", scales: [:])
            enabled = selected?.trackingDisabled.contains(family.lowercased()) != true
        }
        return px + curve.spacing(pixelSize: size * scale, pointSize: points, enabled: enabled)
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
        markerMap: ShapedText.MarkerMap,
        languages: ParagraphLanguages,
        tracked: Bool,
        hasSpacing: inout Bool,
        spanRanges: [TextShapeScratch.Span],
        scratch: TextShapeScratch?
    ) {
        let spanStyles = TextSpan.spanStyles(in: spans) + style.spanStyles
        let pua = lazyPUAFamilies(for: authText)
        let scripts = ParagraphScriptFamilies(languages, system: self, style: style)
        let runs = scriptRuns(authText, registered: scripts.registered)
        let keyboardRanges = KeyboardSymbols.ranges(authText, family: style.family)
        let emoji = emojiFamily == nil ? [] : emojiRanges(authText)
        guard !spanStyles.isEmpty || !runs.isEmpty || !pua.ranges.isEmpty || !keyboardRanges.isEmpty || !emoji.isEmpty else { return }

        // Layout span boundaries keep each span's weight/italic/size/mono inside a styled range.
        let segments = ShapeStyles.segments(
            text: authText,
            spanStyles: spanStyles,
            scriptRuns: runs,
            extraCuts: spanRanges.flatMap { [$0.utf8Range.lowerBound, $0.utf8Range.upperBound] } +
                       languages.overrides.flatMap { [$0.bytes.lowerBound, $0.bytes.upperBound] },
            puaRanges: pua.ranges, keyboardRanges: keyboardRanges, emojiRanges: emoji, scratch: scratch
        )
        guard !segments.isEmpty else { return }
        let bytes = Array(Set(segments.flatMap { [$0.range.lowerBound, $0.range.upperBound] })).sorted()
        let u16 = ShapeStyles.utf16Offsets(of: bytes, in: authText)
        let fullLen = CFAttributedStringGetLength(attrStr)
        var si = 0
        var keyboardStack: [String]?
        for seg in segments {
            while si < spanRanges.count, spanRanges[si].utf8Range.upperBound <= seg.range.lowerBound { si += 1 }
            let span = si < spanRanges.count && spanRanges[si].utf8Range.lowerBound <= seg.range.lowerBound ? spanRanges[si].span : nil
            var sub = ShapeStyles.applying(seg, to: ShapeStyles.spanStyle(style, span: span))
            var families = seg.script.flatMap { scripts.at(seg.range.lowerBound)[$0] } ?? []
            if seg.emoji, let preferred = emojiFamily {
                let slots = self.families()
                let base = sub.family.stack(sans: slots.sans, mono: slots.mono)
                sub.family = .custom(preferred + ", " + base)
                families = Array(FontFamily.candidates(in: preferred).dropFirst())
                    + FontFamily.candidates(in: base) + families
            } else if seg.keyboard {
                let slots = self.families()
                if keyboardStack == nil {
                    keyboardStack = KeyboardSymbols.candidates(sans: slots.sans, selection: localFontSelection)
                }
                if let stack = keyboardStack, !stack.isEmpty {
                    let base = sub.family.stack(sans: slots.sans, mono: slots.mono)
                    sub.family = .custom(stack.joined(separator: ", ") + ", " + base)
                    families = Array(stack.dropFirst()) + FontFamily.candidates(in: base) + families
                }
            }
            // A zero-size padding span already has a zero-width delegate.
            // Asking Core Text for a zero-sized font selects its default size.
            if sub.size <= 0 { continue }
            var font = resolveCTFont(style: sub, pixelScale: scale)
            if seg.pua { families = appendPUA(families, pua.names) }
            if !families.isEmpty {
                let native = localFontSelection?.nativeCandidates(families.joined(separator: ", "),
                    weight: sub.weight, italic: sub.italic, fallback: false) ?? families
                if !native.isEmpty { font = scriptFallbackFont(font, families: native) }
            }
            guard let lo16 = u16[seg.range.lowerBound], let hi16 = u16[seg.range.upperBound] else { continue }
            let lo = markerMap.shapedU16ForSpanBoundary(lo16, isEnd: false)
            let hi = min(fullLen, markerMap.shapedU16ForSpanBoundary(hi16, isEnd: true))
            guard lo < hi else { continue }
            CFAttributedStringSetAttribute(attrStr, CFRangeMake(lo, hi - lo), kCTFontAttributeName, font)
            if seg.letterSpacing != nil || seg.family != nil || seg.keyboard
                || seg.features.contains(where: { $0.tag == "trak" }) {
                let spacing = coreTextSpacingPx(for: sub, base: style, scale: scale,
                                                tracked: tracked, override: seg.letterSpacing)
                if spacing != 0 || hasSpacing {
                    let kern = CGFloat(spacing) as CFNumber
                    CFAttributedStringSetAttribute(attrStr, CFRangeMake(lo, hi - lo), kCTKernAttributeName, kern)
                    hasSpacing = true
                }
            }
        }
    }
}
#endif
