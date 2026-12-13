import Foundation
import RuneMotion
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// Analytic text line stored in a single dashed primitive. All lengths use device pixels.
public struct DecoPattern: Sendable, Equatable {
    public enum Mode: UInt8, Sendable {
        case dotted = 1, dashed = 2, wavy = 3
    }

    public var mode: Mode
    public var thickness: Float
    public var period: Float
    public var aux: Float
    public var phase: Float
    public var uv: SIMD4<Float> { SIMD4(period, aux, phase, Float(mode.rawValue)) }

    public init(mode: Mode, thickness: Float, period: Float, aux: Float = 0, phase: Float = 0) {
        self.mode = mode
        self.thickness = thickness
        self.period = period
        self.aux = aux
        self.phase = phase
    }
}

private struct DecorationMetrics {
    var baseline, ascent, underlineOffset, underlineSize, strikeOffset, strikeSize: Float

    static func resolve(
        using engine: TextSystem, in shaped: ShapedText, line: Int,
        bytes: Range<Int>, box: SIMD4<Float>, size: Float, scale: Float
    ) -> DecorationMetrics {
        let baseline = shaped.runBaselineDeltaPx(at: bytes.lowerBound) + (shaped.lineBaselinesPx.indices.contains(line)
            ? shaped.lineBaselinesPx[line] : (box.y + box.w * 0.8) * scale)
        var ascent = size * 0.8, em = size
        #if canImport(CoreText) && canImport(CoreGraphics)
        if shaped.lineStrings.indices.contains(line), let text = shaped.lineStrings[line].ctLine {
            let record = shaped.lineStrings[line]
            var best: CTFont?
            var overlap: Float = 0
            for run in CTLineGetGlyphRuns(text) as? [CTRun] ?? [] {
                let indices = CTRunGetStringRange(run)
                guard indices.location >= 0, indices.length > 0 else { continue }
                let x0 = Float(CTLineGetOffsetForStringIndex(text, indices.location, nil))
                let x1 = Float(CTLineGetOffsetForStringIndex(text, indices.location + indices.length, nil))
                let start = (box.x - record.originX) * scale
                let width = min(max(x0, x1), start + box.z * scale) - max(min(x0, x1), start)
                guard width > overlap, let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] else { continue }
                overlap = width
                best = (font as! CTFont)
            }
            if let font = best {
                ascent = Float(CTFontGetAscent(font))
                let stroke = Float(CTFontGetUnderlineThickness(font))
                return .init(baseline: baseline, ascent: ascent, underlineOffset: Float(CTFontGetUnderlinePosition(font)),
                             underlineSize: stroke, strikeOffset: Float(CTFontGetXHeight(font)) * 0.5, strikeSize: stroke)
            }
        }
        #elseif canImport(CRuneDesktopText)
        if let paragraph = shaped.desktopParagraph, paragraph.fragments.indices.contains(line),
           let fragment = paragraph.fragments[line], shaped.portableLines.indices.contains(line) {
            let left = box.x - shaped.portableLines[line].originX
            if let metrics = fragment.decorationMetrics(bytes: bytes, left: left, right: left + box.z) {
                ascent = metrics.ascent
                em = metrics.size
            }
        } else {
            // Owned layouts release their native paragraph. The run metrics
            // used by highlights survive that release and paragraph slicing.
            let first = partitionPoint(shaped.highlightFaces) { $0.range.upperBound <= bytes.lowerBound }
            var widest: Float = 0
            for face in shaped.highlightFaces[first...] {
                if face.range.lowerBound >= bytes.upperBound { break }
                let overlap = face.range.clamped(to: bytes)
                guard !overlap.isEmpty else { continue }
                // Most lines have one face. Only consult the visual cells when
                // several faces contribute to this decoration.
                if overlap == bytes {
                    ascent = face.ascent
                    break
                }
                let fragments = engine.selectionRects(in: shaped, lines: line..<(line + 1),
                                                      utf8Range: overlap, pixelScale: scale)
                for rect in fragments {
                    let width = min(rect.x + rect.z, box.x + box.z) - max(rect.x, box.x)
                    if width > widest { widest = width; ascent = face.ascent }
                }
            }
        }
        #endif
        // Desktop layout exposes ascent and em. Match its native span line widths
        // when the face does not supply a separate underline metric.
        return .init(baseline: baseline, ascent: ascent, underlineOffset: -em * 0.12,
                     underlineSize: em * 0.07, strikeOffset: ascent * 0.32, strikeSize: em * 0.07)
    }

    func emit(
        _ decoration: TextDecoration, x: Float, width: Float, color: Color, scale: Float,
        originY: Float, byte: UInt32, line: UInt32, into out: inout [PaintedDeco]
    ) {
        let custom = decoration.thickness.map { max(0.5, $0 * scale) }
        let extra = (decoration.offset ?? 0) * scale
        let stroke = decoration.line == .strikethrough ? strikeSize : underlineSize
        let base = stroke > 0 ? stroke : scale
        let minimum = decoration.style == .double ? scale * 0.75 : scale
        let h = custom ?? max(1, max(base, minimum).rounded())
        let gap = max(1, h, scale.rounded())
        let height: Float
        let pattern: DecoPattern?
        switch decoration.style {
        case .solid:
            height = h
            pattern = nil
        case .double:
            height = 2 * h + gap
            pattern = nil
        case .dotted:
            let period = max(2, h * 2)
            height = h
            pattern = .init(mode: .dotted, thickness: h, period: period, phase: (period - h) * 0.5)
        case .dashed:
            let dash = max(2, h * 3)
            height = h
            pattern = .init(mode: .dashed, thickness: h, period: dash + max(1.5, h * 2), aux: dash)
        case .wavy:
            let amplitude = max(h, scale)
            height = 2 * amplitude + h
            pattern = .init(mode: .wavy, thickness: h, period: max(4, amplitude * 6), aux: amplitude)
        }
        let y: Float
        switch decoration.line {
        case .underline:
            let offset = underlineOffset < 0 ? min(-1, underlineOffset) : -2 * scale
            y = (originY + baseline - offset + extra).rounded()
        case .strikethrough:
            let offset = strikeOffset != 0 ? strikeOffset : ascent * 0.32
            if custom == nil && decoration.style != .double && decoration.style != .wavy {
                y = (originY + baseline - offset + extra).rounded()
            } else {
                let mid = originY + baseline - offset + base * 0.5 + extra
                y = (mid - height * 0.5).rounded()
            }
        case .overline:
            y = (originY + baseline - ascent - max(0, height - h) + extra).rounded()
        }
        guard width > 0, width.isFinite, x.isFinite, y.isFinite, height.isFinite else { return }
        let rect = SIMD4(x, y, width, pattern == nil ? h : height)
        out.append(.init(deco: Deco(rect: rect, color: color), byte: byte, line: line, pattern: pattern))
        if decoration.style == .double {
            let second = SIMD4(x, y + h + gap, width, h)
            out.append(.init(deco: Deco(rect: second, color: color), byte: byte, line: line))
        }
    }
}

public extension TextSystem {
    /// Resolve byte ranges into visual line fragments in device pixels.
    func styledDecorations(
        in shaped: ShapedText, spans: [TextSpan]?, decorations: [TextDecoration],
        defaultColor: Color, fontSize: Float, scale: Float, origin: Vec2
    ) -> [PaintedDeco] {
        styledDecorations(in: shaped, lines: 0..<shaped.cursorLineCount, spans: spans, decorations: decorations,
                          defaultColor: defaultColor, fontSize: fontSize, scale: scale, origin: origin)
    }

    /// Shape-independent line styling, restricted to the visible visual lines.
    func styledDecorations(
        in shaped: ShapedText, lines: Range<Int>, spans: [TextSpan]?, decorations: [TextDecoration],
        defaultColor: Color, fontSize: Float, scale: Float, origin: Vec2
    ) -> [PaintedDeco] {
        let lower = max(0, lines.lowerBound), upper = min(shaped.cursorLineCount, lines.upperBound)
        guard !decorations.isEmpty, lower < upper, scale.isFinite, scale > 0 else { return [] }
        var offset = 0
        let runs = (spans ?? []).map { span -> (bytes: Range<Int>, ink: Color?, size: Float?) in
            let start = offset
            offset += span.text.utf8.count
            return (start..<offset, span.color, span.size)
        }
        var out: [PaintedDeco] = []
        for decoration in decorations where !decoration.range.isEmpty {
            let run = runs.first { $0.bytes.lowerBound <= decoration.start && decoration.end <= $0.bytes.upperBound }
            let color = decoration.color ?? run?.ink ?? defaultColor
            guard color.a > 0 else { continue }
            // Avoid walking all visual lines for sparse marks in long editors.
            var lo = lower, hi = upper
            while lo < hi {
                let i = lo + (hi - lo) / 2
                if shaped.lineUTF8Range(at: i).upperBound <= decoration.start { lo = i + 1 } else { hi = i }
            }
            for row in lo..<upper {
                let lr = shaped.lineUTF8Range(at: row)
                if lr.lowerBound >= decoration.end { break }
                let bytes = decoration.range.clamped(to: lr)
                guard !bytes.isEmpty else { continue }
                // Clip to the text bytes to avoid editor-only newline selection cells.
                for part in RunBaseline.fragments(bytes, in: shaped.runBaselines) {
                    let bytes = part.range
                    let boxes = selectionRects(in: shaped, lines: row..<(row + 1), utf8Range: bytes, pixelScale: scale)
                    for box in boxes where box.z > 0 {
                        let metrics = DecorationMetrics.resolve(
                            using: self, in: shaped, line: row, bytes: bytes, box: box, size: (run?.size ?? fontSize) * scale, scale: scale
                        )
                        metrics.emit(decoration, x: origin.x + box.x * scale, width: box.z * scale, color: color, scale: scale,
                                     originY: origin.y, byte: UInt32(clamping: bytes.upperBound - 1),
                                     line: UInt32(clamping: row), into: &out)
                    }
                }
            }
        }
        return out
    }
}

extension TextSystem {
    /// Keep decoration placement on the glyph raster's device grid. Gliding and
    /// live scale act on the completed strokes, preserving their phase.
    func paintStyledLines(
        _ decorations: [TextDecoration], in shaped: ShapedText, spans: [TextSpan]?, content: String,
        caseMap: TextCaseMapping? = nil, defaultColor: Color, fontSize: Float, shapeScale: Float,
        origin: SIMD2<Float>, glide: SIMD2<Float> = .zero, stretch: SIMD2<Float>,
        opacity: Float, srgb: Bool, clip: SIMD4<Float>, fade: SIMD4<UInt32>,
        reveal: WordRevealFade? = nil, now: Double = 0, _ emit: (RenderInstance) -> Void
    ) {
        guard !decorations.isEmpty, shapeScale > 0, stretch.x > 0, stretch.y > 0 else { return }
        var marks = decorations
        var inks = spans
        if let caseMap {
            marks = marks.compactMap { mark in
                let range = caseMap.displayedRange(forSourceUTF8Range: mark.range)
                return range.isEmpty ? nil : mark.withRange(range)
            }
        }
        if let elision = shaped.elided {
            let count = content.utf8.count
            marks = marks.compactMap { mark in
                let range = elision.mark(min(count, mark.start), min(count, mark.end), isLink: false)
                return range.isEmpty ? nil : mark.withRange(range)
            }
            if let spans {
                inks = elision.mapSpans(spans, originalLength: count, drawn: elision.drawnString(from: content))
            }
        }
        let lines = styledDecorations(in: shaped, spans: inks, decorations: marks, defaultColor: defaultColor,
                                      fontSize: fontSize, scale: shapeScale, origin: Vec2(origin.x, origin.y))
        for line in lines {
            let box = line.deco.rect
            let rect = SIMD4(origin.x + (box.x - origin.x) * stretch.x + glide.x,
                             origin.y + (box.y - origin.y) * stretch.y + glide.y,
                             box.z * stretch.x, box.w * stretch.y)
            guard rect.x + rect.z + 1 >= clip.x, rect.x - 1 <= clip.z,
                  rect.y + rect.w + 1 >= clip.y, rect.y - 1 <= clip.w else { continue }
            let alpha = reveal?.alpha(atUTF8Byte: line.byte, now: now) ?? 1
            let fill = premulSIMD4(line.deco.color, opacity: opacity * alpha, srgb: srgb)
            let params: SIMD4<Float>
            let uv: SIMD4<Float>
            if let p = line.pattern {
                params = [p.thickness * stretch.y, KIND_DASHED, 0, 1]
                uv = p.uv * SIMD4(stretch.x, p.mode == .wavy ? stretch.y : stretch.x, stretch.x, 1)
            } else {
                params = [0, KIND_RECT, 0, 1]
                uv = .zero
            }
            emit(RenderInstance(rect: rect, fill: fill, params: params, uv: uv, clip: clip, fade: fade))
        }
    }
}
