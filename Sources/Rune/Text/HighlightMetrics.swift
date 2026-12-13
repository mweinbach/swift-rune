import Foundation
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// Compact metrics for shaped lines whose native measurement handles
/// have been evicted or whose paint happens independently of measurement.
struct HighlightFaceRange: Sendable {
    var range: Range<Int>
    var ascent, descent: Float

    static func append(_ range: Range<Int>, ascent: Float, descent: Float,
                       to runs: inout [Self]) {
        guard !range.isEmpty else { return }
        if let last = runs.last, last.range.upperBound == range.lowerBound,
           last.ascent == ascent, last.descent == descent {
            runs[runs.count - 1].range = last.range.lowerBound..<range.upperBound
        } else {
            runs.append(Self(range: range, ascent: ascent, descent: descent))
        }
    }
}

struct HighlightMetricRun {
    var range: Range<Int>
    var left, right, top, bottom: Float
    var shifted: Bool
    var maxEnd: Int = 0
}

/// A line can own discontiguous or overlapping source ranges. Keep a prefix
/// maximum of run ends so late matches on long lines skip the preceding runs.
struct HighlightMetricLine {
    let runs: [HighlightMetricRun]
    let hasShift: Bool

    init(_ geometry: TextRangeGeometry, row: Int) {
        let shaped = geometry.shaped
        let scale = geometry.scale
        var runs: [HighlightMetricRun] = []
        if shaped.custom == nil, row < shaped.cursorLineCount, shaped.lineBaselinesPx.indices.contains(row) {
            let baseline = shaped.lineBaselinesPx[row]
            let originX = geometry.lineOrigin(row).x * scale
            #if canImport(CoreText) && canImport(CoreGraphics)
            if shaped.lineStrings.indices.contains(row), let line = shaped.lineStrings[row].ctLine {
                let rec = shaped.lineStrings[row]
                let meta = shaped.markerMap.lines.indices.contains(row) ? shaped.markerMap.lines[row] : nil
                let first = CTLineGetStringRange(line).location
                func byte(_ utf16: Int) -> Int {
                    let local: Int
                    if let meta, !shaped.markerMap.entries.isEmpty {
                        let auth = shaped.markerMap.authU16(forShapedU16: meta.shapedU16Start + utf16 - first)
                        local = auth - meta.authU16Start
                    } else {
                        local = utf16 - first
                    }
                    let i = String.Index(utf16Offset: max(0, min(local, rec.text.utf16.count)), in: rec.text)
                    return rec.utf8Start + rec.text.utf8.distance(from: rec.text.utf8.startIndex, to: i)
                }
                for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                    let range = CTRunGetStringRange(run)
                    let attrs = CTRunGetAttributes(run) as NSDictionary
                    guard range.location >= 0, range.length > 0, attrs[kCTRunDelegateAttributeName] == nil,
                          let fontValue = attrs[kCTFontAttributeName] else { continue }
                    let lo = byte(range.location), hi = byte(range.location + range.length)
                    guard lo < hi else { continue }
                    let font = fontValue as! CTFont
                    let x0 = originX + Float(line.insertionOffset(at: range.location, upstream: false))
                    let x1 = originX + Float(line.insertionOffset(at: range.location + range.length, upstream: true))
                    for part in RunBaseline.fragments(lo..<hi, in: shaped.runBaselines) {
                        let y = baseline + part.deltaPx
                        runs.append(HighlightMetricRun(range: part.range, left: min(x0, x1), right: max(x0, x1),
                                                       top: y - Float(CTFontGetAscent(font)),
                                                       bottom: y + abs(Float(CTFontGetDescent(font))),
                                                       shifted: part.deltaPx != 0))
                    }
                }
            }
            #elseif canImport(CRuneDesktopText)
            let bytes = shaped.lineUTF8Range(at: row)
            let first = partitionPoint(shaped.highlightFaces) { $0.range.upperBound <= bytes.lowerBound }
            let replaced = geometry.replacements[row] ?? []
            var nextReplacement = 0
            for face in shaped.highlightFaces[first...] {
                if face.range.lowerBound >= bytes.upperBound { break }
                // An image replaces the underlying glyph run completely. In
                // particular the placeholder cannot inflate a short icon.
                let visible = face.range.clamped(to: bytes)
                var start = visible.lowerBound
                func appendVisible(_ range: Range<Int>) {
                    for part in RunBaseline.fragments(range, in: shaped.runBaselines) {
                        let y = baseline + part.deltaPx
                        runs.append(.init(range: part.range, left: originX, right: originX,
                                          top: y - face.ascent, bottom: y + face.descent,
                                          shifted: part.deltaPx != 0))
                    }
                }
                while nextReplacement < replaced.count {
                    let hidden = replaced[nextReplacement].range
                    if hidden.lowerBound >= visible.upperBound { break }
                    if start < hidden.lowerBound { appendVisible(start..<hidden.lowerBound) }
                    start = max(start, hidden.upperBound)
                    if start > visible.upperBound { break }
                    nextReplacement += 1
                }
                if start < visible.upperBound { appendVisible(start..<visible.upperBound) }
            }
            #endif
        }
        if let replaced = geometry.replacements[row] {
            for item in replaced {
                let rect = item.rect * scale
                runs.append(HighlightMetricRun(range: item.range, left: rect.x, right: rect.x + rect.z,
                                               top: rect.y, bottom: rect.y + rect.w, shifted: false))
            }
        }
        if runs.count > 1 && runs.indices.dropFirst().contains(where: {
            runs[$0].range.lowerBound < runs[$0 - 1].range.lowerBound
        }) {
            runs.sort { $0.range.lowerBound < $1.range.lowerBound }
        }
        var end = 0, shifted = false
        for i in runs.indices {
            end = max(end, runs[i].range.upperBound)
            runs[i].maxEnd = end
            shifted = shifted || runs[i].shifted
        }
        self.hasShift = shifted
        self.runs = runs
    }

    func bounds(_ bytes: Range<Int>, left: Float, right: Float) -> (top: Float, bottom: Float)? {
        let start = partitionPoint(runs) {
            bytes.isEmpty ? $0.maxEnd < bytes.lowerBound : $0.maxEnd <= bytes.lowerBound
        }
        var top = Float.infinity, bottom = -Float.infinity
        var localTop = Float.infinity, localBottom = -Float.infinity
        for run in runs[start...] {
            if run.range.lowerBound >= bytes.upperBound { break }
            if bytes.isEmpty {
                guard run.range.upperBound == bytes.upperBound else { continue }
            } else if run.range.upperBound <= bytes.lowerBound { continue }
            top = min(top, run.top)
            bottom = max(bottom, run.bottom)
            if hasShift && (run.right <= run.left || (run.right > left + 0.001 && run.left < right - 0.001)) {
                localTop = min(localTop, run.top)
                localBottom = max(localBottom, run.bottom)
            }
        }
        if localTop <= localBottom { return (localTop, localBottom) }
        return top <= bottom ? (top, bottom) : nil
    }
}

/// One batch shares the same inline lookup and line metrics. Different marks
/// may touch and have the same color while carrying separate rings or keys.
struct HighlightBatch {
    let geometry: TextRangeGeometry
    private var lines: [Int: HighlightMetricLine] = [:]

    init(shaped: ShapedText, system: TextSystem, scale: Float) {
        geometry = TextRangeGeometry(shaped, system: system, scale: scale)
    }

    struct ParagraphBreak {
        var line: Int
        var rect: SIMD4<Float>
        var rtl: Bool

        func extend(_ boxes: inout [TextRangeGeometry.Box]) {
            if let index = boxes.lastIndex(where: { $0.line == line }) {
                let edge = rtl ? boxes.firstIndex(where: { $0.line == line }) ?? index : index
                if rtl { boxes[edge].rect.x -= rect.z }
                boxes[edge].rect.z += rect.z
            } else {
                boxes.append((rect, line))
            }
        }
    }

    /// Build the trailing break in paragraph-local points without composing or
    /// shaping offscreen paragraphs. Blank RTL rows begin at their right edge.
    func newline(in layout: ParagraphLayout, at index: Int, width: Float) -> ParagraphBreak {
        let p = layout.paragraphs[index], shaped = geometry.shaped
        let rtl = p.flow == .rtl, scale = geometry.scale
        let line = max(0, shaped.cursorLineCount - 1)
        if shaped.custom == nil, p.start < paragraphTextEnd(layout.content, p.start, p.end), shaped.cursorLineCount > 0 {
            let origin = geometry.lineOrigin(line)
            let advance = shaped.lineAdvancesPx.indices.contains(line)
                ? shaped.lineAdvancesPx[line].widthPx / scale : shaped.size.x
            let x = rtl ? origin.x - width : origin.x + advance
            return ParagraphBreak(line: line, rect: SIMD4(x, origin.y, width, shaped.lineBoxHeightPt(line)), rtl: rtl)
        }
        let indent = p.layout.style.lineIndentPx(0, continuation: false, scale: scale) / scale
        let end = layout.maxWidth ?? layout.width / scale
        let x = rtl ? max(0, end - indent - width) : indent
        return ParagraphBreak(line: line, rect: SIMD4(x, 0, width, p.height / scale), rtl: rtl)
    }

    mutating func append(_ mark: TextHighlight, length: Int, origin: Vec2, newline: ParagraphBreak? = nil,
                         into out: inout [HighlightQuad]) {
        let range = mark.byteRange.clamped(to: 0..<length)
        guard !range.isEmpty || newline != nil, mark.bg.a > 0 || mark.ring != nil else { return }
        let scale = geometry.scale
        let pad = mark.pad * scale, vpad = mark.vpad * scale
        let radius = mark.radius * scale
        let ring = mark.ring.map { TextRing(color: $0.color, width: $0.width * scale) }
        let offset = Vec2(origin.x * scale, origin.y * scale)
        let parts = range.isEmpty ? [RunBaseline(range: range, deltaPx: 0)]
            : RunBaseline.fragments(range, in: geometry.shaped.runBaselines)
        for part in parts {
            var last: Int?
            var lastEnd: Float = 0
            var pads = SIMD2<Float>(repeating: pad)
            var common: (top: Float, bottom: Float)?
            var boxes = geometry.boxes(part.range, pillBoxes: false)
            if part.range.upperBound == range.upperBound { newline?.extend(&boxes) }
            for (r, row) in boxes where r.z > 0 {
                let box = r * scale
                if row != last { pads = geometry.wrappedPads(pad, for: range, row: row) }
                let x = offset.x + box.x - pads.x
                let y0: Float, y1: Float
                if lines[row] == nil { lines[row] = HighlightMetricLine(geometry, row: row) }
                let line = lines[row]!
                if row != last || line.hasShift {
                    common = line.bounds(part.range, left: box.x, right: box.x + box.z)
                }
                if let ink = common {
                    y0 = (offset.y + ink.top - vpad).rounded()
                    y1 = (offset.y + ink.bottom + vpad).rounded()
                } else {
                    y0 = (offset.y + box.y + part.deltaPx).rounded()
                    y1 = (offset.y + box.y + box.w + part.deltaPx).rounded()
                }
                let rect = SIMD4(x, y0, box.z + pads.x + pads.y, max(0, y1 - y0))
                if last == row, var prev = out.last, abs(lastEnd - box.x) < 1 {
                    if rect.w > prev.rect.w {
                        prev.rect.y = rect.y
                        prev.rect.w = rect.w
                    }
                    prev.rect.z = max(prev.rect.z, x + rect.z - prev.rect.x)
                    out[out.count - 1] = prev
                } else {
                    out.append(HighlightQuad(rect: rect, bg: mark.bg, ring: ring, cornerRadius: radius))
                }
                last = row
                lastEnd = box.x + box.z
            }
        }
    }
}
