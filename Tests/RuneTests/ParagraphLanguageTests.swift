import Testing
@testable import Rune

@Suite("Per-paragraph language and script fallback")
struct ParagraphLanguageTests {
    @Test(arguments: ["\n", "\r", "\r\n", "\u{2029}"])
    func kanaAndHangulDoNotSetTheLanguageOfHanInAdjacentParagraphs(_ separator: String) {
        let jp = "日本語のテスト" + separator
        let han = "繁體中文：直骨角次令海" + separator
        let kr = "한국어 漢字"
        for (choice, expected) in [("zh-Hant", "zh-Hant"), ("zh", "zh"), ("en", "zh-CN")] {
            let map = ParagraphLanguages(jp + han + kr, chosen: choice)
            #expect(map.base == "ja")
            #expect(map.tag(at: 0) == "ja")
            #expect(map.tag(at: jp.utf8.count) == expected)
            #expect(map.tag(at: jp.utf8.count + han.utf8.count) == "ko")
        }
    }

    @Test func selectorsUseBytesAndCoreTextRangesWithoutLosingNilOverrides() throws {
        let jp = "🍎日本語の\r\n"
        let ascii = "Latin\n\n"
        let jaAgain = "かな"
        let map = ParagraphLanguages(jp + ascii + jaAgain, chosen: nil)
        #expect(map.base == "ja")
        #expect(map.overrides.count == 1)
        let group = try #require(map.overrides.first)
        #expect(group.bytes == jp.utf8.count..<(jp.utf8.count + ascii.utf8.count))
        #expect(group.utf16 == jp.utf16.count..<(jp.utf16.count + ascii.utf16.count))
        #expect(group.tag == nil && map.tag(at: jp.utf8.count) == nil)
        #expect(map.tag(at: jp.utf8.count + ascii.utf8.count) == "ja")
        #expect(ParagraphLanguages("one\ntwo", chosen: nil).overrides.isEmpty)
        #expect(ParagraphLanguages("かな\nかな", chosen: "en").overrides.isEmpty)
    }

    @Test func separateLocalesReachTheFallbackCollectorDuringLayout() {
        let system = TextSystem(config: FontConfig().systemFonts(false))
        _ = system.setLanguage("zh-Hant")
        system.markCJKLocaleLoaded("zh-Hant")
        _ = system.measure("日本語の\n直骨角", style: TextStyle(size: 14), maxWidth: nil, pixelScale: 1)
        let requested = system.cjkFallbackAsked
        #expect(requested.contains("直") && requested.contains("骨") && requested.contains("角"))
        #expect(!requested.contains("日") && !requested.contains("本") && !requested.contains("語"))
    }

    @Test func mathFacesIncludeFormalOperatorsAndKeepProseComparisonsUnchanged() {
        let registered: ScriptFallbackMap = [.math: ["Math"]]
        for op in "∀∃∈∉∩∪⊂⊆⊕⊗∇≡∝⊥∥⌈⌉⌊⌋⟨⟩".unicodeScalars {
            let runs = scriptRuns(String(op), registered: registered)
            #expect(runs.count == 1)
            #expect(runs.first?.tag == .math)
            #expect(runs.first?.range == 0..<op.utf8.count)
        }
        let prose = "Item · next… threshold ≥ 95% and a ≤ b ≠ c → d ∂∆∏∑−∙√∞∫≈"
        #expect(scriptRuns(prose, registered: registered).isEmpty)
    }
}

extension ParagraphLanguageTests {
    private func naive(_ text: String) -> [TextFallbackRange] {
        var ranges: [TextFallbackRange] = []
        func append(_ range: Range<Int>, _ route: TextFallbackRange.Route) {
            if let last = ranges.last, last.route == route, last.range.upperBound == range.lowerBound {
                ranges[ranges.count - 1].range = last.range.lowerBound..<range.upperBound
            } else {
                ranges.append(TextFallbackRange(range: range, route: route))
            }
        }
        var i = 0
        for c in text {
            let end = i + c.utf8.count
            if isEmojiCluster(c) {
                append(i..<end, .emoji)
            } else if c.unicodeScalars.contains(where: isKeyboardSymbol) {
                append(i..<end, .keyboard)
            } else {
                for scalar in c.unicodeScalars {
                    let next = i + scalar.utf8.count
                    if UnicodeScripts.isMathSymbol(scalar) { append(i..<next, .math) }
                    i = next
                }
            }
            i = end
        }
        return ranges
    }

    @Test func asciiSkipPreservesKeycapsJoinersAndKeyboardSelectors() {
        let tokens = ["1\u{FE0F}\u{20E3}", "⌘⇧", "👩🏽‍🚀", "🇬🇧", "⏏︎", "ℝ⊗", "\u{0600}1\u{0301}", "∇\r\n🔥", "⌘️"]
        var ranges: [TextFallbackRange] = []
        for lead in 0...16 {
            for gap in 0...16 {
                for i in tokens.indices {
                    let text = String(repeating: "x", count: lead) + tokens[i] + String(repeating: " ", count: gap)
                        + tokens[(i + gap) % tokens.count] + "abcdef"
                    TextFallbackRange.collect(text, into: &ranges)
                    #expect(ranges == naive(text))
                }
            }
        }
        let capacity = ranges.capacity
        TextFallbackRange.collect("No matching glyphs here.", into: &ranges)
        #expect(ranges.isEmpty && ranges.capacity == capacity)
        TextFallbackRange.collect("Smart punctuation… stays in prose ≥ 95%.", into: &ranges)
        #expect(ranges.isEmpty && ranges.capacity == capacity)
    }
}
