#if !RuneKitCoreOnly || RuneKitCodeEditor
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Incremental logical line wraps", .serialized)
struct CodeWrapRowsTests {
    private let style = Kit.neutral(dark: true).ty.mono

    private func reference(_ text: String, width: Float, anywhere: Bool = false) -> [Int] {
        let starts = sourceLineStarts(text)
        var counts = Array(repeating: 0, count: starts.count)
        var options = style
        options.wrapAnywhere = anywhere
        var index = 0
        for (line, _) in TextMeasure.measureLines(text, style: options, maxWidth: width) {
            while index + 1 < starts.count && starts[index + 1] <= line.lowerBound { index += 1 }
            counts[index] += 1
        }
        return counts.map { max(1, $0) }
    }

    @Test func commonPrefixAndSuffixSurviveEditsSplitsAndJoins() {
        let cache = CodeEditorGutter.caches
        cache.rows.clear()
        var lines = (0..<320).map { line in
            "\(line): token with spaces and Café 世界 \(String(repeating: "item ", count: line % 7))"
        }

        func measure(maximum: Int, expected: Int? = nil, starts: [Int]? = nil) {
            let text = lines.joined(separator: "\n")
            _ = cache.takeMeasuredLines()
            let counts = CodeEditorGutter.visualRowsPerLogicalLine(text, lines.count, style, 180, lineStarts: starts)
            let measured = cache.takeMeasuredLines()
            #expect(measured <= maximum)
            if let expected { #expect(measured == expected) }
            #expect(counts == reference(text, width: 180))
        }

        measure(maximum: 320, expected: 320)
        measure(maximum: 0)
        lines[160] += "!"
        measure(maximum: 1, expected: 1)
        let previous = lines[160]
        lines[160] = String(previous.prefix(12))
        lines.insert(String(previous.dropFirst(12)), at: 161)
        measure(maximum: 2)
        lines.remove(at: 161)
        lines[160] = previous
        measure(maximum: 1)
        lines.remove(at: 99)
        measure(maximum: 0)
        let starts = sourceLineStarts(lines.joined(separator: "\n"))
        measure(maximum: 0, starts: starts)
        measure(maximum: 0, starts: starts.map { $0 + 1_000_000 })
        lines[2] = "some new text"
        measure(maximum: 1)
    }

    @Test func fullAndPartialBatchesHandleCRLFUnicodeAndTrailingEmptyLines() {
        for anywhere in [false, true] {
            var lines = (0..<12).map { String(repeating: "multi-👩🏽‍💻-λ ", count: $0 % 4) }
            lines.append("")
            for changed in [nil, 1, 8, 11] as [Int?] {
                if let changed { lines[changed] += " 🌲e\u{301} " }
                let source = lines.joined(separator: "\r\n")
                let expected = reference(source, width: 95, anywhere: anywhere)
                let rebased = sourceLineStarts(source).map { $0 + 205 }
                let actual = CodeEditorGutter.visualRowsPerLogicalLine(
                    source, lines.count, style, 95, wrapAnywhere: anywhere, lineStarts: rebased
                )
                #expect(actual == expected)
            }
        }
        let invalid = CodeEditorGutter.visualRowsPerLogicalLine("😀\nx", 2, style, 200, lineStarts: [40, 41])
        #expect(invalid == [1, 1])
        #expect(CodeEditorGutter.visualRowsPerLogicalLine("x\n", 1, style, 200, lineStarts: [90]) == [1])
        #expect(CodeEditorGutter.visualRowsPerLogicalLine("", 3, style, 200) == [1, 1, 1])
    }

    @Test func subHalfPointWidthsOnOppositeSidesOfABreakNeverAlias() {
        let first = "alpha beta gamma delta epsilon"
        let text = first + "\nshort"
        var lower: Float = 10, upper: Float = 600
        for _ in 0..<32 {
            let half = (lower + upper) / 2
            if TextMeasure.measureLines(first, style: style, maxWidth: half).count >= 2 {
                lower = half
            } else {
                upper = half
            }
        }
        #expect(upper - lower < 0.5)
        let changes = CodeEditorGutter.Caches()
        #expect(changes.update("site", upper))
        #expect(!changes.update("site", upper))
        #expect(changes.update("site", lower))
        #expect(!changes.update("site", lower))
        let narrow = CodeEditorGutter.visualRowsPerLogicalLine(text, 2, style, lower)
        let wide = CodeEditorGutter.visualRowsPerLogicalLine(text, 2, style, upper)
        #expect(narrow == reference(text, width: lower))
        #expect(wide == reference(text, width: upper))
        #expect(narrow[0] >= 2 && wide[0] == 1)
        #expect(CodeEditorGutter.visualRowsPerLogicalLine(text, 2, style, lower) == narrow)
    }

    @MainActor @Test func mountedResizeRewrapsEvenWhenOnlyASubPointWidthChanged() throws {
        let first = "alpha beta gamma delta epsilon"
        let doc = first + "\nshort"
        var lower: Float = 10, upper: Float = 600
        for _ in 0..<32 {
            let half = (lower + upper) / 2
            if TextMeasure.measureLines(first, style: style, maxWidth: half).count >= 2 {
                lower = half
            } else {
                upper = half
            }
        }
        lower -= 0.1
        upper += 0.1
        let expected = reference(doc, width: lower).reduce(0, +)
        try #require(expected > 2 && expected <= 4 && upper - lower < 0.5)
        struct Model { var width: Float; var edit: TextEdit }
        let probe = upper + 120
        let rt = Runtime(state: Model(width: probe, edit: TextEdit(doc)),
                         viewport: Vec2(upper + 200, 260), pixelScale: 1) { state, cx in
            col().w(state.width).child(CodeEditor<Model>(state.edit)
                .plain().wrap(true).rows(4).onEdit(\.edit).build(.neutral(dark: true), cx: cx))
        }
        var time: Double = 0
        func settle() {
            for _ in 0..<3 { rt.frame(at: time); time += 1.0 / 60 }
        }
        settle()
        let chrome = probe - (try #require(rt.element(byKey: "input")?.target[2]))
        func resize(_ width: Float) throws -> (box: [Float], gutter: ElementInfo) {
            rt.update { state, tx in state.width = chrome + width; tx.instant() }
            settle()
            return (try #require(rt.element(byKey: "input")?.target),
                    try #require(rt.element(byKey: "gutter-numbers")))
        }
        let wide = try resize(upper)
        #expect(wide.gutter.text == "1\n2")
        let narrow = try resize(lower)
        let difference = wide.box[2] - narrow.box[2]
        #expect(difference > 0 && difference <= 0.5)
        #expect(abs(wide.box[3] - narrow.box[3]) < 0.001)
        #expect(abs(wide.box[0] - narrow.box[0]) < 0.001 && abs(wide.box[1] - narrow.box[1]) < 0.001)
        #expect(narrow.gutter.text == "1" + String(repeating: "\n", count: expected - 1) + "2")
        #expect(narrow.gutter.target[3] > wide.gutter.target[3])
        let again = try resize(upper)
        #expect(again.gutter.text == wide.gutter.text)
        #expect(abs(again.box[3] - wide.box[3]) < 0.001)
    }

    @Test func cacheIsBoundedAndSeparatesFontEpochs() {
        let cache = CodeEditorGutter.caches
        cache.rows.clear()
        let body = Array(repeating: "x", count: 4_000).joined(separator: "\n")
        for width in stride(from: 70, to: 145, by: 10) {
            let result = CodeEditorGutter.visualRowsPerLogicalLine(body, 4_000, style, Float(width))
            #expect(result.count == 4_000)
            #expect(cache.rows.bytes <= CodeEditorGutter.wrapRowsBudget)
        }
        #expect(cache.rows.bytes > 0)
        #expect(cache.rows.count < 8)
        let sample = Array(repeating: "foo bar baz", count: 12).joined(separator: "\n")
        _ = CodeEditorGutter.visualRowsPerLogicalLine(sample, 12, style, 160)
        _ = cache.takeMeasuredLines()
        _ = CodeEditorGutter.visualRowsPerLogicalLine(sample, 12, style, 160)
        #expect(cache.takeMeasuredLines() == 0)
        withFontFamilies(sans: "Inter", mono: "IBM Plex Mono") {
            let result = CodeEditorGutter.visualRowsPerLogicalLine(sample, 12, style, 160)
            #expect(cache.takeMeasuredLines() == 12)
            #expect(result == reference(sample, width: 160))
        }
    }

    @Test func restingAnUnusedGutterDropsRowsWithoutAWidthObservation() {
        var captured: CodeEditorGutter.Caches?
        let rt = Runtime(state: true, viewport: Vec2(300, 200)) { show, _ in
            if !show { return el() }
            _ = CodeEditorGutter.visualRowsPerLogicalLine("apple banana cherry", 1, style, 40)
            captured = CodeEditorGutter.caches
            return el()
        }
        rt.frame(at: 0)
        rt.rest(at: 0.01)
        #expect(captured?.rows.count == 1)
        rt.update { show, _ in show = false }
        rt.frame(at: 0.02)
        rt.rest(at: 0.03)
        #expect(captured?.rows.count == 0)
    }
}
#endif
