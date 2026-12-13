// Visual runs, decoration and selection metadata from snapshot/text.rs.
import Foundation
import RuneMotion

extension SnapshotText {
    private struct Appearance: Equatable {
        var span: Int?
        var style: Int?
        var ink: Color
        var underline: DecorationStyle?
        var strikethrough: DecorationStyle?
        var overline: DecorationStyle?
        var link: String?
        var rtl: Bool
        var baseline: Float
    }

    /// Text indices always refer to the display string. Keep visual order for
    /// bidi clusters, splitting runs at ink, span, link and decoration edges.
    func emit(_ recorder: FramePaintRecorder, shaped: ShapedText, engine: TextSystem, scale: Float,
              composition: Range<Int>? = nil, firstLine: Int = 0,
              backgroundRings: [Int: TextRing]? = nil, spanRadius: Float = SPAN_RADIUS,
              marks: [Range<Int>] = [], markColor: Color? = nil, visible: MotionRect? = nil) {
        let lines = shaped.snapshotLines(in: engine, display: display, scale: scale, maxLines: style.maxLines)
        guard !lines.isEmpty else { return }
        var spanEnds = [Int]()
        let styles = ShapeStyles.segments(text: display, spanStyles: TextSpan.spanStyles(in: spans) + style.spanStyles,
                                         scriptRuns: [])
        var allDecorations = decorations
        let displayLength = display.utf8.count
        func bounds(_ range: Range<Int>, _ visit: (Int, SIMD4<Float>) -> Void) {
            guard !range.isEmpty, range.lowerBound < displayLength, range.upperBound > 0 else { return }
            let clipped = max(0, range.lowerBound)..<min(displayLength, range.upperBound)
            guard !clipped.isEmpty else { return }
            if let custom = shaped.custom {
                for box in custom.rangeBoxesWithLines(clipped) where style.maxLines <= 0 || box.line < style.maxLines {
                    visit(box.line, rect(box.rect / custom.scale))
                }
                return
            }
            for line in lines where line.bytes.overlaps(clipped) {
                let boxes = engine.selectionRects(in: shaped, lines: line.index..<(line.index + 1),
                                                  utf8Range: clipped, pixelScale: scale)
                for box in boxes { visit(line.index, rect(box)) }
            }
        }
        func area(_ range: Range<Int>, _ role: String, _ color: Color, radius: Float = 0,
                  pad: Float = 0, vpad: Float = 0, ring: TextRing? = nil, tracksRows: Bool = false) {
            bounds(range) { line, raw in
                var rect = raw
                if tracksRows {
                    rect = TextBoxGeometry.pixelRect(origin: .zero, box: rect, k: SIMD2(repeating: 1), pxScale: scale) / scale
                    recorder.trimSelection(&rect, role: role, color: item.ink(color))
                    guard rect.w > 0 else { return }
                }
                let dx = pad * item.scale.x, dy = vpad * item.scale.y
                let box = RoundedBox(rect: rect + SIMD4(-dx, -dy, 2 * dx, 2 * dy),
                                     radii: SIMD4(repeating: radius * item.scale.x))
                recorder.fill(owner: item.owner, key: item.key, role: role, shape: box, color: item.ink(color), line: line)
                if let ring, ring.width > 0, ring.color.a > 0 {
                    recorder.append(.border(PaintBorder(elementIndex: item.owner, shape: box,
                        widths: SIMD4(repeating: ring.width * item.strokeScale), color: item.ink(ring.color), dash: nil)))
                }
            }
        }
        if !lineFills.isEmpty {
            let k = Vec2(item.scale.x, item.scale.y)
            LineFillGeometry.paint(lineFills, shaped: shaped, caseMap: lineFillCaseMap,
                origin: lineFillOrigin ?? origin, width: labelWidth * k.x,
                scale: k, localScale: k, unitScale: 1 / scale) { rect, radius, color in
                recorder.fill(owner: item.owner, key: item.key, role: "line_fill",
                    shape: RoundedBox(rect: rect, radii: SIMD4(repeating: radius)), color: item.ink(color))
            }
        }
        if !style.spanBoxSpacers.isEmpty && !redacted {
            let stretch = SIMD2(item.scale.x, item.scale.y) / scale
            BoxDecorations.paint(style, in: shaped, engine: engine, shapeScale: scale,
                origin: .zero, stretch: stretch
            ) { local, radii, color, stroke, width, sides, _ in
                let box = local + SIMD4(origin.x, origin.y, 0, 0)
                let bounds = RoundedBox(rect: box, radii: radii)
                recorder.fill(owner: item.owner, key: item.key, role: "span_background", shape: bounds, color: item.ink(color))
                if width > 0 {
                    recorder.append(.border(PaintBorder(elementIndex: item.owner, shape: bounds,
                        widths: sides ?? SIMD4(repeating: width), color: item.ink(stroke), dash: nil)))
                }
            }
        }
        if let backgroundRings {
            for (i, (local, color)) in shaped.backgrounds.enumerated() {
                let radius = min(max(0, spanRadius), local.w * 0.5) * item.strokeScale
                let bounds = RoundedBox(rect: rect(local), radii: SIMD4(repeating: radius))
                let line = shaped.lineIndex(atLocalY: local.y + local.w / 2, lineCount: shaped.lineCount,
                                            localX: local.x + local.z / 2)
                recorder.fill(owner: item.owner, key: item.key, role: "span_background", shape: bounds,
                              color: item.ink(color), line: line)
                if let ring = backgroundRings[i], ring.color.a > 0 {
                    recorder.append(.border(PaintBorder(elementIndex: item.owner, shape: bounds,
                        widths: SIMD4(repeating: ring.width * item.strokeScale), color: item.ink(ring.color), dash: nil)))
                }
            }
        }
        for span in spans {
            let start = spanEnds.last ?? 0
            let range = start..<(start + span.text.utf8.count)
            spanEnds.append(range.upperBound)
            if backgroundRings == nil, let color = span.background {
                area(range, "span_background", color, radius: SPAN_RADIUS, pad: span.pad)
            }
            if span.underline {
                var deco = TextDecoration.underline(range)
                if let color = span.underlineColor { deco = deco.color(color) }
                allDecorations.append(deco)
            }
            if span.strikethrough { allDecorations.append(.strikethrough(range)) }
            if span.overline { allDecorations.append(.overline(range)) }
        }
        for highlight in highlights {
            area(highlight.byteRange, "highlight", highlight.bg, radius: highlight.radius,
                 pad: highlight.pad, vpad: highlight.vpad, ring: highlight.ring)
        }
        if let markColor {
            for range in marks { area(range, "highlight", markColor, tracksRows: true) }
        }
        if let selectedFill {
            for range in selection { area(range, "selection", selectedFill, radius: 2, tracksRows: true) }
        }
        emitInlineMedia(recorder, shaped: shaped, engine: engine, lines: lines)
        let addresses: [(Range<Int>, String)] = redacted ? [] : links.compactMap { link in
            guard link.role == .link else { return nil }
            let url: String?
            if let href = link.href { url = WebURLSecurity.checkHref(href) }
            else { url = try? UrlOpener.validate(link.id) }
            return url.map { (link.byteRange, $0) }
        }
        func appearance(at byte: Int, rtl: Bool) -> Appearance {
            let span = partitionPoint(spanEnds) { $0 <= byte }
            let spec = partitionPoint(styles) { $0.range.upperBound <= byte }
            let range = styles.indices.contains(spec) && styles[spec].range.contains(byte) ? spec : nil
            let ink = spans.indices.contains(span) ? spans[span].color ?? item.textColor : item.textColor
            var resolved = Appearance(span: spans.indices.contains(span) ? span : nil, style: range,
                                      ink: ink, link: redacted ? nil : inheritedLink, rtl: rtl,
                                      baseline: RunBaseline.offset(shaped.runBaselines, at: byte) / scale)
            if let address = addresses.first(where: { $0.0.contains(byte) }) {
                resolved.link = address.1
            }
            for deco in allDecorations where deco.range.contains(byte) {
                switch deco.line {
                case .underline: resolved.underline = deco.style
                case .strikethrough: resolved.strikethrough = deco.style
                case .overline: resolved.overline = deco.style
                }
            }
            for mark in highlights where mark.byteRange.contains(byte) {
                if let fg = mark.fg { resolved.ink = fg }
            }
            if let selectedInk, selection.contains(where: { $0.contains(byte) }) { resolved.ink = selectedInk }
            resolved.ink = resolved.ink.scaleAlpha(revealAlpha(byte))
            return resolved
        }
        let owners = clusterOwners(for: lines, shaped: shaped, engine: engine, scale: scale)
        var families = [FontFamily: String]()
        for line in lines {
            var start = 0
            while start < max(1, line.cells.count) {
                let first = line.cells.isEmpty ? SnapshotTextLine.Cell(bytes: line.bytes, x: line.x,
                    width: line.width, rtl: false) : line.cells[start]
                let ink = appearance(at: owners[first.bytes.lowerBound] ?? first.bytes.lowerBound, rtl: first.rtl)
                var end = start + 1
                var lo = first.bytes.lowerBound
                var hi = first.bytes.upperBound
                while end < line.cells.count {
                    let next = line.cells[end]
                    guard (next.bytes.lowerBound == hi || next.bytes.upperBound == lo),
                          appearance(at: owners[next.bytes.lowerBound] ?? next.bytes.lowerBound, rtl: next.rtl) == ink else { break }
                    lo = min(lo, next.bytes.lowerBound)
                    hi = max(hi, next.bytes.upperBound)
                    end += 1
                }
                if let visible {
                    let last = line.cells.isEmpty ? first : line.cells[end - 1]
                    let box = rect(SIMD4(first.x, line.top, last.x + last.width - first.x, line.height))
                    if visible.width <= 0 || visible.height <= 0 || box.y + box.w < visible.top ||
                       box.y > visible.bottom || box.x + box.z < visible.left || box.x > visible.right {
                        start = end
                        continue
                    }
                }
                if reveal != nil && ink.ink.a * item.ink.opacity <= 0.0005 {
                    start = end
                    continue
                }
                let span = ink.span.map { spans[$0] }
                var runStyle = ShapeStyles.spanStyle(style, span: span)
                if let index = ink.style { runStyle = ShapeStyles.applying(styles[index], to: runStyle) }
                let family: String
                if let cached = families[runStyle.family] { family = cached }
                else {
                    family = engine.resolvedFamily(for: runStyle.family) ?? runStyle.family.stack(
                        sans: engine.families().sans, mono: engine.families().mono)
                    families[runStyle.family] = family
                }
                let clusters: [PaintCluster]
                if line.cells.isEmpty {
                    clusters = [PaintCluster(bytes: first.bytes, x: 0, advance: first.width * item.scale.x)]
                } else {
                    clusters = line.cells[start..<end].map {
                        PaintCluster(bytes: $0.bytes, x: ($0.x - first.x) * item.scale.x, advance: $0.width * item.scale.x)
                    }
                }
                let baseline = point(first.x, line.baseline + ink.baseline)
                recorder.append(.text(PaintTextRun(elementIndex: item.owner, key: item.key, lineIndex: firstLine + line.index,
                    display: display, bytes: lo..<hi, baselineOrigin: baseline, style: runStyle, resolvedFamily: family,
                    color: item.ink(ink.ink), underline: ink.underline, strikethrough: ink.strikethrough,
                    overline: ink.overline, linkURL: ink.link, rtl: ink.rtl, redacted: redacted,
                    placeholder: placeholder, marker: marker, clusters: clusters)))
                start = end
            }
        }
        func strokes(_ decoration: TextDecoration, _ role: String) {
            let painted = engine.styledDecorations(in: shaped, spans: spans, decorations: [decoration],
                defaultColor: item.textColor, fontSize: style.size, scale: scale, origin: .zero)
            for line in painted where style.maxLines <= 0 || line.line < UInt32(clamping: style.maxLines) {
                let box = rect(line.deco.rect / scale)
                recorder.fill(owner: item.owner, key: item.key, role: role,
                    shape: RoundedBox(rect: box, radii: SIMD4(repeating: line.deco.radius / scale)),
                    color: item.ink(line.deco.color.scaleAlpha(revealAlpha(Int(line.byte)))),
                    line: Int(line.line), decoration: decoration.style)
            }
        }
        for deco in allDecorations {
            switch deco.line {
            case .underline: strokes(deco, "underline")
            case .strikethrough: strokes(deco, "strikethrough")
            case .overline: strokes(deco, "overline")
            }
        }
        if let composition { strokes(.underline(composition), "composition") }
        for range in spelling {
            bounds(range) { line, box in
                guard lines.indices.contains(line) else { return }
                let y = point(0, lines[line].baseline + 1).y
                let width = max(1 / scale, item.scale.y)
                let frame = item.shape.rect
                guard y + width >= frame.y, y < frame.y + frame.w,
                      box.x + box.z > frame.x, box.x < frame.x + frame.z else { return }
                #if os(macOS)
                let style = DecorationStyle.dotted
                #else
                let style = DecorationStyle.wavy
                #endif
                recorder.fill(owner: item.owner, key: item.key, role: "spelling",
                              shape: RoundedBox(rect: SIMD4(box.x, y, box.z, width)),
                              color: item.ink(FieldSpelling.color), line: line, decoration: style)
            }
        }
    }
}
