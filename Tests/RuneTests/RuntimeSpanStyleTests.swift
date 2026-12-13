import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Span families, features and baseline offsets through runtime layout")
struct RuntimeSpanStyleTests {
    private func layout(_ rt: Runtime<Int>, _ key: String) throws -> TextLayoutBox {
        let node = try #require(rt.flatNodes.first { $0.key == key })
        return try #require(rt.nodeTextLayouts[node.nodeId]?.box, "Missing text layout for \(key)")
    }

    @Test(arguments: [false, true]) func staticByLineLayoutTracksPolicyAcrossUnrelatedCommits(_ native: Bool) throws {
        let pan = Live<Vec2>(.zero)
        let rt = Runtime(state: 0, viewport: Vec2(240, 152), pixelScale: 1.25) { state, _ in
            let details: El<Int> = text("H2O  ß code\nSamples rendered")
                .key("detail").font(TextStyle(size: 13)).wrap().byLine((1...2).contains(state)).size(182, 36)
                .textCase(.uppercase).isolate(8..<12, .ltr).spanFamily(8..<12, "IBM Plex Mono")
                .spanBaselineOffset(1..<2, -2).color(.white)
            return col().sizeFull().bg(.black).p(7).liveOffset(pan)
                .child(el().size(40, 36).bg(state < 2 ? .white : .black))
                .child(details)
        }
        for step in 0..<4 {
            let time = Double(step) / 60
            if step == 2 { pan.set(Vec2(4, 4)) }
            if step > 0 {
                rt.update(at: time) { state, tx in
                    state = step
                    tx.instant()
                }
            }
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
            let node = try #require(rt.flatNodes.first { $0.key == "detail" })
            #expect(node.el.isByLine == (1...2).contains(step))
            var prior = node
            prior.el = prior.el.byLine(!node.el.isByLine)
            #expect(node.damageFromPrevious(prior, inheritedMemo: false) == .repainted)
            let measured = try #require(rt.nodeTextLayouts[node.nodeId]?.box)
            #expect((measured.paragraphs != nil) == node.el.isByLine, "frame \(step)")
            if let pieces = measured.paragraphs?.paragraphs {
                try #require(pieces.count == 2)
                #expect(pieces[0].layout.shaped.runBaselineDeltaPx(at: 1) == 2.5)
            }
        }
    }

    @Test func scriptFallbackRebuildsMemoizedTextOnEffectiveChanges() {
        final class Counter { var builds = 0 }
        let count = Counter()
        let original = ScriptFontsRegistry.snapshot().map
        defer { chooseScriptFallbacks(original) }
        let app = App(title: "ScriptFallbackTest", state: 0) { _, _ in
            memo("memo-text", deps: 1) {
                count.builds += 1
                return text("Hello 123").key("t").font(TextStyle(size: 14))
            }
        }.scriptFallback("Hebr", "SBL Hebrew").scriptFallbacks([("Arab", "Scheherazade New")])
        let rt = app.headlessRuntime(size: Vec2(320, 120))
        #expect(rt.scriptFallback("Hebr") == ["SBL Hebrew"])
        #expect(rt.scriptFallback("Arab") == ["Scheherazade New"])
        _ = rt.frame(at: 0)
        #expect(count.builds == 1)
        rt.setScriptFallback("Hebr", family: "Ezra SIL")
        #expect(rt.scriptFallback("Hebr") == ["Ezra SIL"])
        _ = rt.frame(at: 0.016)
        #expect(count.builds == 2)
        rt.setScriptFallback("Hebr", family: "Ezra SIL")
        _ = rt.frame(at: 0.032)
        #expect(count.builds == 2)
        rt.update(at: 0.048) { _, tx in tx.setScriptFallback("Arab", family: "Amiri") }
        _ = rt.frame(at: 0.048)
        #expect(rt.scriptFallback("Arab") == ["Amiri"])
        #expect(count.builds == 3)
        rt.setScriptFallbacks([])
        #expect(rt.scriptFallback("Hebr").isEmpty && rt.scriptFallback("Arab").isEmpty)
        _ = rt.frame(at: 0.064)
        #expect(count.builds == 4)
    }

    #if os(macOS) || os(iOS) || os(Linux) || os(Windows) || os(Android)
    @Test func featureMasksAndFamilyChangesAreConfinedToTheirAuthoredBytes() throws {
        try withFontFamilies(sans: "Inter", mono: "IBM Plex Mono") {
            let font = TextStyle(size: 20)
            let rt = Runtime(state: 0, viewport: Vec2(450, 360), pixelScale: 1) { _, _ in
                col().w(400).children([
                    text("Hello World 0 0").key("body").font(font)
                        .spanFamily(6..<11, "IBM Plex Mono").spanFeature(14..<15, "zero"),
                    text("0111 0111").key("composed").font(font).fontFeatures([FontFeature("tnum")])
                        .spanFeaturesCSS(0..<4, "'zero' 1").spanFeatures(5..<9, [FontFeature("tnum", 0)]),
                    text("0111").key("both").font(font.features("'tnum' 1, 'zero' 1")),
                    text("0111").key("plain").font(font),
                    text("ß code").key("cased").font(font).textCase(.uppercase).spanFamily(3..<7, "IBM Plex Mono"),
                    text("hello world").key("isolated").font(font).isolate(6..<11, .ltr).spanFamily(6..<11, .mono),
                    text("line0 0\nline1 0").key("lines").font(font).wrap().byLine()
                        .spanStyle(SpanStyle(0, 5).family("IBM Plex Mono")).spanFeature(14..<15, "zero")
                ])
            }
            _ = rt.renderFrame(at: 0)
            func mask(_ box: TextLayoutBox, at byte: Int) throws -> [UInt8] {
                let shape = rt.textSystem.glyphsForCommittedLabel(box).shaped
                let glyph = try #require(shape.glyphs.first { $0.utf8Offset == byte })
                return try #require(rt.textSystem.glyphAtlas.readback(glyph, recover: true)).pixels
            }
            func advance(_ box: TextLayoutBox, _ range: Range<Int>) -> Float {
                let s = rt.textSystem
                let a = s.caretRect(in: box.shaped, utf8Offset: range.lowerBound, upstream: false, pixelScale: 1)
                let b = s.caretRect(in: box.shaped, utf8Offset: range.upperBound, upstream: true, pixelScale: 1)
                return b.x - a.x
            }
            let body = try layout(rt, "body")
            #expect(try mask(body, at: 12) != mask(body, at: 14))
            let mono = rt.textSystem.measure("World", style: font.mono(), maxWidth: nil, pixelScale: 1)
            #expect(abs(advance(body, 6..<11) - mono.x) < 1)
            let composed = try layout(rt, "composed")
            let both = try layout(rt, "both"), plain = try layout(rt, "plain")
            #expect(try mask(composed, at: 0) == mask(both, at: 0))
            #expect(try mask(composed, at: 0) != mask(plain, at: 0))
            #expect(abs(advance(composed, 0..<4) - advance(both, 0..<4)) < 1)
            #expect(abs(advance(composed, 5..<9) - advance(plain, 0..<4)) < 1)
            let cased = try layout(rt, "cased"), isolated = try layout(rt, "isolated")
            #expect(cased.authText == "SS CODE")
            #expect(cased.style.spanStyles.first?.range == 3..<7)
            #expect(isolated.authText == "hello \u{2066}world\u{2069}")
            #expect(isolated.style.spanStyles.first?.range == 9..<14)
            let lines = try #require(try layout(rt, "lines").paragraphs?.paragraphs)
            try #require(lines.count == 2)
            #expect(lines[0].layout.style.spanStyles.first?.spanFamily == .named("IBM Plex Mono"))
            #expect(lines[1].layout.style.spanStyles.first == SpanStyle(6, 7).feature("zero"))
            #expect(try mask(lines[0].layout, at: 6) != mask(lines[1].layout, at: 6))
        }
    }
    #endif

    @Test func baselineRangesRemapThroughCaseIsolatesTruncationAndParagraphs() throws {
        let font = TextStyle(size: 14)
        let rt = Runtime(state: 0, viewport: Vec2(320, 440), pixelScale: 1) { _, _ in
            col().w(300).children([
                text("H2O x2").key("chem").font(font).spanBaselineOffsets([(1..<2, -3), (5..<6, 4)]),
                text("ß x2").key("cased").font(font).textCase(.uppercase).spanBaselineOffset(4..<5, 4),
                text("hi x2").key("isolated").font(font).isolate(3..<5, .ltr).spanBaselineOffset(4..<5, 4),
                text("x2 and a very long trailing clause that must truncate cleanly").key("cut")
                    .w(80).font(font).truncate().spanBaselineOffset(1..<2, 4),
                text("x2\nH2O").key("lines").font(font).wrap().byLine()
                    .spanBaselineOffset(1..<2, 4).spanBaselineOffset(4..<5, -3),
                text("secret2").key("secret").font(font).spanBaselineOffset(6..<7, 4).secure(),
                text("hello").key("fixed").spanBaselineOffset(1..<2, 4).liveText(LiveText("updated"))
            ])
        }
        _ = rt.frame(at: 0)
        let chem = try layout(rt, "chem")
        #expect(chem.authText == "H2O x2")
        #expect(chem.shaped.runBaselineDeltaPx(at: 1) == 3)
        #expect(chem.shaped.runBaselineDeltaPx(at: 2) == 0)
        #expect(chem.shaped.runBaselineDeltaPx(at: 5) == -4)
        let cased = try layout(rt, "cased")
        #expect(cased.authText == "SS X2")
        #expect(cased.shaped.runBaselineDeltaPx(at: 4) == -4)
        let isolated = try layout(rt, "isolated")
        #expect(isolated.shaped.runBaselineDeltaPx(at: 7) == -4)
        let cut = try layout(rt, "cut")
        #expect(cut.shaped.runBaselineDeltaPx(at: 1) == -4)
        let lines = try #require(try layout(rt, "lines").paragraphs?.paragraphs)
        try #require(lines.count == 2)
        #expect(lines[0].layout.shaped.runBaselineDeltaPx(at: 1) == -4)
        #expect(lines[1].layout.shaped.runBaselineDeltaPx(at: 1) == 3)
        let secret = try #require(rt.flatNodes.first { $0.key == "secret" })
        let hidden = ElDisplayResolver.resolveText(el: secret.el, rawText: secret.el.plainText, isSecure: secret.el.isSecure)
        #expect(hidden.style.spanStyles.isEmpty && hidden.displayedText != "secret2")
        #expect(rt.nodeTextLayouts[secret.nodeId] == nil)
        #expect(rt.flatNodes.first { $0.key == "fixed" }?.el.liveText == nil)
    }

    @Test func exportedSpansKeepFamilyFeaturesAndLineBoxPolicy() {
        let value: El<Int> = text("H2O x2 y3")
            .spanBaselineOffset(1..<2, -3).spanBaselineOffset(5..<6, 4)
            .spanStyle(SpanStyle(8, 9).baselineOffset(5).expandLineHeight(true))
        let html = HTMLCSSExporter.textHTML(value)
        #expect(html.contains("vertical-align:-3px;line-height:0"))
        #expect(html.contains("vertical-align:4px;line-height:0"))
        #expect(html.contains("style=\"vertical-align:5px\">3</span>"))
        let label: El<Int> = text("Hello World 0").spanFamily(6..<11, "SBL Hebrew").spanFeature(12..<13, "zero")
        let styled = HTMLCSSExporter.textHTML(label)
        #expect(styled.contains("font-family:SBL Hebrew,var(--rune-sans)"))
        #expect(styled.contains("font-feature-settings:&#39;zero&#39; 1"))
        #expect(!styled.contains("&amp;#39;"))
    }
}
