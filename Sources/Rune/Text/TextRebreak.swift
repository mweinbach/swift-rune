import Foundation

/// Resize hints are owned by the ordinary text cache, under its lock. A slot
/// collision may discard a hint, but must never evict a mounted layout.
internal final class TextLayoutCacheIdentity: @unchecked Sendable {
    typealias Widths = (min: Float, max: Float)

    private struct Probe {
        let signature: UInt64
        let widths: Widths
        var box: TextLayoutBox?
    }
    private struct Alternate {
        let signature: UInt64
        let width: Float
    }
    private var intrinsic: [UInt16: Probe] = [:]
    private var alternates: [UInt16: Alternate] = [:]
    // The ordinary cache may still hold mounted alternate widths after
    // pressure drops the hints. Continue looking them up until a full clear.
    private(set) var hasAlternateWidths = false
    private var bytes = 0
    private let probeLease = TextLayoutLease()
    private let alternateLease = TextLayoutLease()

    /// No text or font descriptors need to stay resident just to cache a pair
    /// of widths. Preserve a full-width fingerprint on 32-bit WASI too.
    private func signature(_ key: TextShapeKey) -> UInt64 {
        #if arch(wasm32) || arch(arm) || arch(i386)
        var h = Hasher()
        h.combine(0x91ef as UInt16)
        h.combine(key)
        return UInt64(UInt32(truncatingIfNeeded: key.hashValue)) << 32 |
            UInt64(UInt32(truncatingIfNeeded: h.finalize()))
        #else
        return UInt64(bitPattern: Int64(key.hashValue))
        #endif
    }

    func widths(for key: TextShapeKey) -> Widths? {
        guard !intrinsic.isEmpty else { return nil }
        let sig = signature(key)
        guard let found = intrinsic[UInt16(sig & 1023)], found.signature == sig else { return nil }
        return found.widths
    }

    func remember(_ widths: Widths, for key: TextShapeKey, probe: TextLayoutBox) {
        let sig = signature(key), slot = UInt16(sig & 1023)
        bytes -= intrinsic[slot]?.box?.cacheCost ?? 0
        let keep = probe.cacheCost <= 512 * 1024 - bytes
        intrinsic[slot] = Probe(signature: sig, widths: widths, box: keep ? probe : nil)
        if keep { bytes += probe.cacheCost }
        probeLease.sync(intrinsic, payload: UInt64(bytes))
    }

    /// An owned measurement can lend its shaped runs to one matching display
    /// layout. Keep the pair for the next min/max probe after that transfer.
    func takeProbe(for key: TextShapeKey) -> TextLayoutBox? {
        guard bytes != 0 else { return nil }
        let sig = signature(key), slot = UInt16(sig & 1023)
        guard let box = intrinsic[slot]?.box, box.shapeKey == key else { return nil }
        intrinsic[slot]?.box = nil
        bytes -= box.cacheCost
        probeLease.sync(intrinsic, payload: UInt64(bytes))
        return box
    }

    func rememberAlternate(_ width: Float, for key: TextShapeKey) {
        let sig = signature(key)
        hasAlternateWidths = true
        alternates[UInt16(sig & 2047)] = Alternate(signature: sig, width: width)
        alternateLease.sync(alternates, payload: 0)
    }

    func alternate(for key: TextShapeKey) -> Float? {
        guard !alternates.isEmpty else { return nil }
        let sig = signature(key)
        guard let alternate = alternates[UInt16(sig & 2047)], alternate.signature == sig else { return nil }
        return alternate.width
    }

    func clearHints() {
        bytes = 0
        intrinsic = [:]
        alternates = [:]
        probeLease.sync(intrinsic, payload: 0)
        alternateLease.sync(alternates, payload: 0)
    }
}

public extension TextSystem {
    func contentWidths(_ text: String, spans: [RichSpan] = [], style: TextStyle) -> (min: Float, max: Float) {
        contentWidthsStyled(text, spans: spans, spanStyles: [], style: style)
    }

    func contentWidthsWith(_ text: String, spans: [RichSpan] = [], style: TextStyle,
                           options: RichLayoutOptions) -> (min: Float, max: Float) {
        contentWidthsStyled(text, spans: spans, spanStyles: [], style: style, options: options)
    }

    func contentWidthsStyled(_ text: String, spans: [RichSpan] = [], spanStyles: [SpanStyle], style: TextStyle,
                             options: RichLayoutOptions = .init()) -> (min: Float, max: Float) {
        var effective = options.applying(to: style, wrapping: true)
        if !spanStyles.isEmpty { effective.spanStyles.append(contentsOf: spanStyles) }
        let flattened = spans.isEmpty ? [] : RichSpanFlattener.flatten(spans, in: text, base: effective)
        return measureContentWidths(text, spans: flattened, style: effective)
    }

    internal func measureContentWidths(_ text: String, spans: [TextSpan], style: TextStyle) -> (min: Float, max: Float) {
        if spans.isEmpty,
           let minimum = customLayout(text, style: style, maxWidth: nil, pixelScale: 1, width: .minContent, exact: true),
           let maximum = customLayout(text, style: style, maxWidth: nil, pixelScale: 1, width: .maxContent, exact: true) {
            return (minimum.width, maximum.fullWidth)
        }
        // Match layoutKeyed's on-demand and private-use fallback invalidation
        // before checking a hint. Shaping can itself install a new fallback.
        let content = spans.isEmpty ? text : spans.map(\.text).joined()
        guard !content.isEmpty else { return (0, 0) }
        followOnDemand()
        ensureLazyPUAFonts(content)
        let key = TextShapeKey(authText: content, spans: TextSpan.layoutSpans(spans.isEmpty ? nil : spans),
                               pills: [], style: style, pixelScale: 1, fontEpoch: currentFontEpoch,
                               languageTag: language, maxWidth: nil, pretty: style.pretty ?? false,
                               defaultSmoothing: smoothing)
        if let widths = intrinsicWidths(for: key) { return widths }
        let wide = layoutKeyed(retaining: key, intrinsicShapes: IntrinsicTextShapes(),
                                text: content, spans: spans.isEmpty ? nil : spans, style: style,
                                maxWidth: nil, pixelScale: 1, emitGlyphs: false, keep: .owned,
                                countAsRebreak: false, pretty: style.pretty ?? false, forMeasurement: true)
        let narrow = rebreakOwned(wide, maxWidth: 0, emitGlyphs: false, countAsRebreak: false)
            ?? layoutKeyed(text: content, spans: wide.spans, style: style,
                           maxWidth: 0, pixelScale: 1, emitGlyphs: false, keep: .owned)
        let widths = (min: narrow.shaped.size.x, max: wide.shaped.size.x)
        if key.fontEpoch == currentFontEpoch {
            rememberIntrinsicWidths(widths, for: key, probe: wide.cachedGeometry)
        }
        return widths
    }
}

extension TextLayoutBox {
    /// A tiny width change may cross a wrap boundary or move an aligned line.
    /// Preserve Swift's small-delta shortcut only when a leading line is
    /// independent of its constraint or demonstrably fits both widths.
    internal func matchesDisplayWidth(_ requested: Float?, tolerance: Float = 0.1) -> Bool {
        switch (maxWidth, requested) {
        case (nil, nil): return true
        case let (x?, y?):
            if x.bitPattern == y.bitPattern { return true }
            guard abs(x - y) <= tolerance else { return false }
            if style.wrap == .noWrap && style.align == .leading && style.maxLines == 0 && !style.hasBlockInsets {
                return true
            }
            return fitsOnOneLine(min(x, y))
        default: return false
        }
    }
}
