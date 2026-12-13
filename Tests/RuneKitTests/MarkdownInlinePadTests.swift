import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown inline code padding")
@MainActor
struct MarkdownInlinePadTests {
    private func firstRich(_ root: El<Int>) -> El<Int>? {
        if root.richSpans != nil { return root }
        for child in root.children {
            if let hit = firstRich(child) { return hit }
        }
        return nil
    }

    private func rich(_ pad: Float, tracking: Float, source: String? = nil) throws -> El<Int> {
        let tick = String(UnicodeScalar(96))
        let body = TextStyle(size: 14, weight: 430, lineHeight: 23, letterSpacing: tracking)
        let style = MarkdownStyle.neutral(dark: true).bodyFont(body).inlineCodePad(pad)
        let text = source ?? ("See " + tick + "value" + tick + " here")
        let root: El<Int> = Markdown(text).render(style)
        return try #require(firstRich(root))
    }

    private func measurements(_ node: El<Int>) throws -> (size: Vec2, natural: Float) {
        let spans = try #require(node.richSpans)
        let text = spans.map(\.text).joined()
        let size = TextMeasure.measure(text, spans: spans, style: node.textStyle)
        let natural = TextMeasure.contentWidths(text, spans: spans, style: node.textStyle).max
        return (size, natural)
    }

    @Test func largePadsGrowAdvancesWithoutIncreasingLineMetrics() throws {
        for tracking: Float in [-0.65, 0, 0.6] {
            let base = try measurements(rich(0, tracking: tracking))
            for pad: Float in [1, 3.5, 6, 12, 24] {
                let node = try rich(pad, tracking: tracking)
                let value = try measurements(node)
                let width = value.size.x - base.size.x
                let natural = value.natural - base.natural
                #expect(abs(width - 2 * pad) <= 1.5, "pad=\(pad) tracking=\(tracking) width=\(width)")
                #expect(abs(natural - 2 * pad) <= 1.5, "pad=\(pad) tracking=\(tracking) natural=\(natural)")
                #expect(abs(value.size.y - base.size.y) < 0.01)
                let pads = (node.richSpans ?? []).filter { $0.text.contains(MarkdownInline.pad) }
                #expect(pads.count == 2)
                #expect(pads.allSatisfy { ($0.size ?? node.textStyle.size) <= node.textStyle.size })
            }
        }
    }

    @Test func trackingOverrideCoversOnlyTheTwoNarrowSpaces() throws {
        let node = try rich(20, tracking: -0.75)
        let text = try #require(node.richSpans).map(\.text).joined()
        let bytes = Array(text.utf8)
        let styles = node.textStyle.spanStyles.filter { $0.spanLetterSpacing != nil }
        try #require(styles.count == 2)
        for span in styles {
            #expect(String(decoding: bytes[span.start..<span.end], as: UTF8.self) == MarkdownInline.pad)
            #expect((span.spanLetterSpacing ?? 0) > 0)
        }
        let tick = String(UnicodeScalar(96))
        let link = try rich(20, tracking: -0.75, source: "[" + tick + "value" + tick + "](url)")
        #expect(link.textStyle.spanStyles.allSatisfy { $0.spanLetterSpacing == nil })
        let zero = try rich(0, tracking: -0.75)
        #expect(zero.textStyle.spanStyles.compactMap(\.spanLetterSpacing) == [0, 0])
    }

    private let chip = Color(r: 0.12, g: 0.55, b: 0.34)
    private let list = "1. Put a small script before `</head>` on every page of example.com. I'll send you the exact code and test it.\n2. Add one line where a letter is sent, so it gets counted. I'll send you that line as well.\n3. Add a sentence to your privacy page about it."

    private func runtime(
        _ source: String, pad: Float, tracking: Float = 0, width: Float? = nil, scale: Float = 1
    ) -> Runtime<Float> {
        let bg = chip
        let rt = Runtime<Float>(state: pad, viewport: Vec2(600, 400), pixelScale: scale, systemDark: true) { value, _ in
            let body = TextStyle(size: 14, weight: 430, lineHeight: 23, letterSpacing: tracking)
            let style = MarkdownStyle.neutral(dark: true).bodyFont(body).list(24, 8)
                .inlineCodeBg(bg).inlineCodeFont(scale: 1, weight: 500).inlineCodePad(value)
            let box = col().key("box") as El<Float>
            let fit = width.map { box.w($0) } ?? box.maxW(500).minW(0)
            return col().wFull().hFull().itemsStart()
                .child(fit.child(Markdown(source).selectable(true).render(style).key("md").minW(0)))
        }
        rt.setSrgbBlend(false)
        return rt
    }

    @Test func rightAlignedTablesAndParagraphsAccountForPaintedChipWidth() throws {
        struct Measure {
            var width, height, chipWidth, inset: Float
        }
        func measure(_ pad: Float, tracking: Float, table: Bool) throws -> Measure {
            let source = table ? "| h |\n|---:|\n| `</head>` |\n" : "Run `</head>` now"
            let rt = runtime(source, pad: pad, tracking: tracking, width: table ? 320 : nil)
            let frame = rt.frame(at: 0)
            let box = try #require(rt.elements().first {
                table ? $0.path.hasSuffix("/@r0/@c0") : $0.key == "box"
            }).rect
            let fills = frame.primitives.filter { $0.kind == .roundedRect && $0.fill == chip.simd4(srgb: frame.srgbBlend) }
            try #require(fills.count == 1)
            let rect = fills[0].rect
            return Measure(width: box[2], height: box[3], chipWidth: rect.z, inset: box[0] + box[2] - rect.x - rect.z)
        }
        for table in [false, true] {
            for tracking: Float in [0, 1.5] {
                let base = try measure(0, tracking: tracking, table: table)
                for pad: Float in [3.5, 6, 12] {
                    let result = try measure(pad, tracking: tracking, table: table)
                    let context = "table=\(table), tracking=\(tracking), pad=\(pad)"
                    #expect(abs((result.width - base.width) - 2 * pad) <= 1.5, "\(context)")
                    #expect(abs((result.chipWidth - base.chipWidth) - 2 * pad) <= 2, "\(context)")
                    #expect(abs(result.height - base.height) < 0.001, "\(context)")
                    if table { #expect(abs(result.inset - base.inset) <= 1.5, "\(context)") }
                }
            }
        }
    }

    @Test func changingPaddingKeepsMarkerBaselineAndFollowingRowsStationary() throws {
        struct Metrics { var firstHeight, secondY, thirdY, markerBottom, letterTop, letterBottom: Float }
        func measure(_ pad: Float, scale: Float) throws -> Metrics {
            let rt = runtime(list, pad: pad, width: 340, scale: scale)
            let frame = rt.frame(at: 0)
            let rects = try (0...2).map { index in
                try #require(rt.elements().first { $0.path.hasSuffix("/@i\(index)") }).rect
            }
            let x = rects[0][0], y = rects[0][1]
            func glyphs(_ left: Float, _ right: Float, _ height: Float) -> [SIMD4<Float>] {
                frame.primitives.compactMap { primitive -> SIMD4<Float>? in
                    guard primitive.kind == .glyph else { return nil }
                    let r = primitive.rect / scale
                    let cx = r.x + r.z / 2 - x, cy = r.y + r.w / 2 - y
                    return cx >= left && cx <= right && cy >= 0 && cy <= height ? r : nil
                }
            }
            let marker = try #require(glyphs(0, 24, 28).max { $0.w < $1.w })
            let capP = try #require(glyphs(24, 64, 32).min { $0.x < $1.x })
            return Metrics(firstHeight: rects[0][3], secondY: rects[1][1], thirdY: rects[2][1],
                           markerBottom: marker.y + marker.w, letterTop: capP.y, letterBottom: capP.y + capP.w)
        }
        for scale: Float in [1, 1.5, 2] {
            let base = try measure(0, scale: scale)
            for pad: Float in [3.5, 6, 12] {
                let result = try measure(pad, scale: scale)
                #expect(abs(result.firstHeight - base.firstHeight) < 0.001)
                #expect(abs(result.secondY - base.secondY) < 0.001)
                #expect(abs(result.thirdY - base.thirdY) < 0.001)
                #expect(abs(result.markerBottom - base.markerBottom) < 0.02)
                #expect(abs(result.letterTop - base.letterTop) < 0.02)
                #expect(abs(result.letterBottom - base.letterBottom) < 0.02)
                #expect(abs(result.letterBottom - result.markerBottom) <= 1)
            }
        }
    }

    @Test func selectingLargePaddedCodeOmitsSyntheticCharacters() throws {
        for pad: Float in [0, 3.5, 6, 12] {
            let rt = runtime(list, pad: pad, width: 340)
            _ = rt.frame(at: 0)
            rt.update(at: 0.01) { _, tx in tx.selectAllText("md") }
            _ = rt.frame(at: 0.02)
            let copy = try #require(rt.selectedText())
            #expect(copy.contains("Put a small script before </head> on every page of example.com."))
            #expect(copy.unicodeScalars.allSatisfy { ![0x202F, 0x2066, 0x2069, 0x200B].contains($0.value) })
        }
    }
}

extension MarkdownInlinePadTests {
    @Test func wrappedRTLChipKeepsItsPaddingClearOfTheFollowingPeriod() throws {
        let source = "مرحبا بالعالم و `dir_rtl = true`."
        let color = chip
        let rt = Runtime(state: Float(480), viewport: Vec2(520, 200), pixelScale: 1) { width, _ in
            let style = MarkdownStyle.neutral(dark: false)
                .bodyFont(TextStyle(size: 14, weight: 400, lineHeight: 22))
                .inlineCodeBg(color).inlineCodePad(6)
            return col().wFull().hFull().itemsStart()
                .child(col().w(width).child(Markdown(source).render(style).key("md")))
        }
        rt.setSrgbBlend(false)
        _ = rt.frame(at: 0)
        for width in stride(from: 360, through: 60, by: -4) {
            let time = Double(364 - width) / 240
            rt.update(at: time) { current, _ in current = Float(width) }
            let frame = rt.frame(at: time)
            let chips = frame.primitives.filter {
                $0.kind == .roundedRect && $0.fill == color.simd4(srgb: frame.srgbBlend)
            }.map(\.rect).sorted { $0.y < $1.y }
            guard chips.count == 2 && chips[1].y - chips[0].y > 8 else { continue }
            let second = chips[1]
            let line = frame.primitives.filter {
                let rect = $0.rect
                let y = rect.y + rect.w / 2
                return $0.kind == .glyph && y >= second.y - 4 && y <= second.y + second.w + 4
            }.sorted { $0.rect.x < $1.rect.x }
            try #require(line.count >= 5)
            let dot = try #require(line.first)
            let last = try #require(line.last).rect
            // Swift's native glyph quads include transparent space for AA.
            // Compare against the last column containing any period coverage.
            let atlas = frame.glyphAtlas(forPage: dot.glyphPage)
            let texels = atlas.texels
            let x0 = Int((dot.uv.x * Float(atlas.width)).rounded())
            let y0 = Int((dot.uv.y * Float(atlas.height)).rounded())
            let x1 = Int((dot.uv.z * Float(atlas.width)).rounded())
            let y1 = Int((dot.uv.w * Float(atlas.height)).rounded())
            try #require(x0 >= 0 && x0 < x1 && x1 <= atlas.width)
            try #require(y0 >= 0 && y0 < y1 && y1 <= atlas.height)
            let ink = try #require((x0..<x1).last { x in
                (y0..<y1).contains { y in texels[y * atlas.width + x] > 0 }
            })
            let dotRight = dot.rect.x + dot.rect.z * Float(ink + 1 - x0) / Float(x1 - x0)
            #expect(second.x >= dotRight - 0.5)
            #expect(second.x + second.z >= last.x + last.z + 3)
            return
        }
        Issue.record("The RTL code chip did not wrap onto two distinct lines.")
    }
}
