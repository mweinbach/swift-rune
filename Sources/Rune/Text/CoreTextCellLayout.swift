#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
import Foundation

/// Core Text retains the adjusted advances for caret queries, wrapping
/// and selection. A private run attribute moves only the actual ink.
enum CoreTextCellLayout {
    static var shiftName: CFString { "RuneMonoShift" as CFString }

    static func shiftPx(_ run: CTRun) -> Float {
        guard let pointer = CFDictionaryGetValue(CTRunGetAttributes(run),
            Unmanaged.passUnretained(shiftName).toOpaque()) else { return 0 }
        return Unmanaged<NSNumber>.fromOpaque(pointer).takeUnretainedValue().floatValue
    }

    private struct FontKey: Hashable {
        let family: FontFamily
        let size, weight: Float
        let italic: Bool
    }

    private struct Cell {
        let range: CFRange
        let guarded, space: Bool
        var mono: Bool = false
        var width: Float = 0
        var fontPx: Float = 0
        var tracking: Float = 0
        var left = Float.infinity
        var right = -Float.infinity
        var advance: Float = 0
        var extra: Float = 0
    }

    static func apply(_ attributed: CFMutableAttributedString, text: String, spans: [TextSpan]?,
                      style: TextStyle, scale: Float, markers: ShapedText.MarkerMap = .init(),
                      system: TextSystem) {
        guard text.utf8.contains(where: { $0 >= 0x80 }) else { return }
        let symbols = SymbolSpacing.needed(text)
        guard symbols || style.family.isMonospace || style.spanStyles.contains(where: { $0.spanFamily?.isMono == true })
            || spans?.contains(where: { $0.monospace || $0.fontFamily?.isMono == true }) == true else { return }
        let typography = RunTypography(text: text, spans: spans, style: style)
        var fonts: [FontKey: Float] = [:]
        var start = 0, index = 0, utf16 = 0, spanEnd = spans?.first?.text.utf8.count ?? 0
        var cells: [Cell] = []
        var byIndex: [Int: Int] = [:]
        let count = CFAttributedStringGetLength(attributed)
        for ch in text {
            let byte = start
            start += ch.utf8.count
            let lo = markers.shapedU16ForSpanBoundary(utf16, isEnd: false)
            utf16 += ch.utf16.count
            let hi = markers.shapedU16ForSpanBoundary(utf16, isEnd: true)
            guard lo >= 0, hi <= count, lo < hi else { continue }
            if let spans {
                while index < spans.count && byte >= spanEnd {
                    index += 1
                    if index < spans.count { spanEnd += spans[index].text.utf8.count }
                }
            }
            let span = index < (spans?.count ?? 0) ? spans?[index] : nil
            let override = typography.at(byte)
            let family = override?.spanFamily?.fontFamily ?? (span?.monospace == true ? .monospace : style.family)
            var cell = Cell(range: CFRange(location: lo, length: hi - lo),
                            guarded: symbols && ch.unicodeScalars.contains(where: SymbolSpacing.guarded),
                            space: ch.isWhitespace)
            cell.fontPx = (span?.size ?? style.size) * scale
            if family.isMonospace, cell.fontPx > 0, ch != "\u{a0}", let n = MonoCells.count(ch) {
                var sub = ShapeStyles.spanStyle(style, span: span)
                sub.family = family
                let key = FontKey(family: family, size: sub.size, weight: sub.weight, italic: sub.italic)
                if fonts[key] == nil {
                    let font = system.resolveCTFont(style: sub, pixelScale: scale)
                    for value: UniChar in [48, 32, 77, 65] {
                        var input = value, glyph: CGGlyph = 0
                        if !CTFontGetGlyphsForCharacters(font, &input, &glyph, 1) { continue }
                        let width = Float(CTFontGetAdvancesForGlyphs(font, .default, &glyph, nil, 1))
                        if width.isFinite, width > 0 { fonts[key] = width; break }
                    }
                }
                if let width = fonts[key] {
                    cell.tracking = typography.spacing(byte, ch, default: style.letterSpacing) * scale
                    cell.width = Float(n) * (width + cell.tracking)
                    cell.mono = cell.width.isFinite && cell.width > 0
                }
            }
            if symbols || cell.mono {
                for i in lo..<hi { byIndex[i] = cells.count }
                cells.append(cell)
            }
        }
        if cells.isEmpty { return }

        let line = CTLineCreateWithAttributedString(attributed)
        var visual: [Int] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let range = CFRange(location: 0, length: CTRunGetGlyphCount(run))
            if range.length == 0 { continue }
            var indices = [CFIndex](repeating: 0, count: range.length)
            var advances = [CGSize](repeating: .zero, count: range.length)
            CTRunGetStringIndices(run, range, &indices)
            CTRunGetAdvances(run, range, &advances)
            var positions: [CGPoint] = []
            var bounds: [CGRect] = []
            if symbols, let value = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] {
                let font = value as! CTFont
                var glyphs = [CGGlyph](repeating: 0, count: range.length)
                positions = [CGPoint](repeating: .zero, count: range.length)
                bounds = [CGRect](repeating: .zero, count: range.length)
                CTRunGetPositions(run, range, &positions)
                CTRunGetGlyphs(run, range, &glyphs)
                _ = CTFontGetBoundingRectsForGlyphs(font, .default, &glyphs, &bounds, range.length)
            }
            for i in indices.indices {
                guard let ci = byIndex[indices[i]] else { continue }
                cells[ci].advance += Float(advances[i].width)
                if !bounds.isEmpty {
                    if visual.last != ci { visual.append(ci) }
                    guard !bounds[i].isEmpty else { continue }
                    cells[ci].left = min(cells[ci].left, Float(positions[i].x + bounds[i].minX))
                    cells[ci].right = max(cells[ci].right, Float(positions[i].x + bounds[i].maxX))
                }
            }
        }
        for (a, b) in zip(visual, visual.dropFirst()) where a != b {
            let first = cells[a], second = cells[b]
            if first.space || second.space || (!first.guarded && !second.guarded) { continue }
            cells[a].extra = SymbolSpacing.extra(leftEnd: first.right, rightStart: second.left,
                                                 smallerFont: min(first.fontPx, second.fontPx))
        }
        for cell in cells where cell.advance > 0 && (cell.extra > 0 || cell.mono) {
            let existing = (CFAttributedStringGetAttribute(attributed, cell.range.location, kCTKernAttributeName, nil)
                as? NSNumber)?.floatValue ?? 0
            var delta = cell.extra
            if cell.mono, abs(cell.width - cell.advance - delta) > 0.001 {
                delta = cell.width - cell.advance
                let px = (delta + existing) * 0.5
                let shift = MonoCells.shiftPx(MonoCells.encodeShift(px, fontPx: cell.fontPx), fontPx: cell.fontPx)
                if shift != 0 { CFAttributedStringSetAttribute(attributed, cell.range, shiftName, NSNumber(value: shift)) }
            }
            if delta != 0 {
                CFAttributedStringSetAttribute(attributed, cell.range, kCTKernAttributeName, NSNumber(value: existing + delta))
            }
        }
    }

    /// Corrections are in Core Text's upwards-positive coordinate system.
    static func markCorrections(_ run: CTRun, font: CTFont) -> [Float]? {
        let n = CTRunGetGlyphCount(run)
        guard n >= 2 else { return nil }
        if let advances = CTRunGetAdvancesPtr(run), !(0..<n).contains(where: { advances[$0].width == 0 }) { return nil }
        let range = CFRange(location: 0, length: n)
        var advances = [CGSize](repeating: .zero, count: n)
        CTRunGetAdvances(run, range, &advances)
        guard advances.contains(where: { $0.width == 0 }) else { return nil }
        var glyphs = [CGGlyph](repeating: 0, count: n)
        var positions = [CGPoint](repeating: .zero, count: n)
        var bounds = [CGRect](repeating: .zero, count: n)
        CTRunGetGlyphs(run, range, &glyphs)
        CTRunGetPositions(run, range, &positions)
        _ = CTFontGetBoundingRectsForGlyphs(font, .default, &glyphs, &bounds, n)
        let fontPx = Float(CTFontGetSize(font))
        let rtl = CTRunGetStatus(run).contains(.rightToLeft)
        var marks = SymbolSpacing.Marks()
        var offsets = [Float](repeating: 0, count: n)
        var changed = false
        for j in 0..<n {
            let i = rtl ? n - j - 1 : j
            offsets[i] = -marks.offset(top: -Float(positions[i].y + bounds[i].maxY),
                                       bottom: -Float(positions[i].y + bounds[i].minY),
                                       fontPx: fontPx, advance: Float(advances[i].width))
            if offsets[i] != 0 { changed = true }
        }
        return changed ? offsets : nil
    }
}
#endif
