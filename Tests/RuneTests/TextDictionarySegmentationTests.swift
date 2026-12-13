import Foundation
import Testing
@testable import Rune
#if os(Linux) || os(Windows)
import Dispatch
import Synchronization
#endif

@Suite struct TextDictionarySegmentationTests {
    private func pieces(_ text: String, ends: [Int]) -> [String] {
        let bytes = Array(text.utf8)
        var start = 0
        let result = ends.map { end in
            defer { start = end }
            return String(decoding: bytes[start..<end], as: UTF8.self)
        }
        #expect(start == bytes.count)
        return result
    }

    @Test func duplicateAndSurrogateInteriorOffsetsNeverEscape() {
        #expect(TextSegmenter.utf16ToUTF8Offsets("", units: []) == [])
        #expect(TextSegmenter.utf16ToUTF8Offsets("abc", units: [0, 1, 1, 2, 3, 99]) == [0, 1, 2, 3])
        #expect(TextSegmenter.utf16ToUTF8Offsets("a😀𠮷日b", units: Array(0...12)) == [0, 1, 5, 9, 12, 13])
        #expect(TextSegmenter.utf16ToUTF8Offsets("ภาษาไทย", units: [4, 7]) == [12, 21])
    }

    @Test func dictionariesRejectStandaloneAndNonstartingMarks() {
        for offset in [0, 1, 21, 22] {
            #expect(!TextSegmenter.isValidDictionaryBoundary("ภาษาไทย", offset))
        }
        #expect(TextSegmenter.isValidDictionaryBoundary("ภาษาไทย", 12))
        for invalid in ["\u{0E31}\u{0308}", "\u{17D6}\u{17D6}", "ก\u{0301}", "ก\u{200D}ข"] {
            #expect(!TextSegmenter.isValidDictionaryBoundary(invalid, 3))
        }
        let all = Set([0, 4, 7, 10, 13, 16, 19, 22, 25, 26])
        let refined = TextSegmenter.refineDictionaryWords(all, in: "😀ภาษาไทย!") { _, _ in [0, 12, 21, 98] }
        #expect(refined == [0, 4, 16, 25, 26])
    }

    @Test func scriptSplicesAndInvalidDictionaryOffsets() {
        var calls = 0
        for text in ["", "hello, world! v1.2.3 can't", "café 😀😀 🇯🇵", "a日bกc", "한국어"] {
            let ends = TextSegmenter.wordsWithComplexSegmenter(text) { _, _ in calls += 1; return nil }
            #expect(ends.last == (text.isEmpty ? nil : text.utf8.count))
        }
        #expect(calls == 0)
        let mixed = "😀ภาษาไทย𠮷日本語 ພາສາ ភាសា မြန်မာ コーヒー"
        let runs = TextSegmenter.complexScriptRuns(mixed)
        let bytes = Array(mixed.utf8)
        #expect(runs.map { $0.language.locale } == ["th", "ja", "lo", "km", "my", "ja"])
        #expect(runs.map { String(decoding: bytes[$0.range], as: UTF8.self) }
                == ["ภาษาไทย", "𠮷日本語", "ພາສາ", "ភាសា", "မြန်မာ", "コーヒー"])
        let adjacent = "日本語ภาษาไทย"
        let ends = TextSegmenter.wordsWithComplexSegmenter(adjacent) { _, lang in
            lang == .thai ? [0, 1, 12, 12, 9, 21, 88] : nil
        }
        #expect(pieces(adjacent, ends: ends) == ["日本語", "ภาษา", "ไทย"])
        let joined = "foo_カタカナ_bar"
        let intact = TextSegmenter.wordsWithComplexSegmenter(joined) { _, _ in [] }
        #expect(pieces(joined, ends: intact) == [joined])
    }

    @Test func numbersAndCombiningMarksStayInTheirOriginalWords() {
        for word in ["1๑2", "1๑๒2", "a1๑2b", "1.๑", "a\u{0E31}b"] {
            #expect(TextSegmenter.complexScriptRuns(word).isEmpty)
            let ends = TextSegmenter.wordsWithComplexSegmenter(word) { _, _ in
                Issue.record("A digit or a mark started a dictionary run")
                return []
            }
            #expect(ends == [word.utf8.count])
        }
        let text = "ภาษา๑๒๓ไทย"
        let ends = TextSegmenter.wordsWithComplexSegmenter(text) { _, _ in [] }
        #expect(pieces(text, ends: ends) == ["ภาษา", "๑๒๓", "ไทย"])
    }

    @Test func chromiumSelectionAndRestrictedReaderRuns() {
        let text = "can't foo.bar 1.5 1,000.50 a:b"
        let tokens = ["can't", " ", "foo", ".", "bar", " ", "1.5", " ", "1,000.50", " ", "a", ":", "b"]
        #expect(pieces(text, ends: TextSegmenter.wordEnds(text)) == tokens)
        var byte = 0
        for token in tokens {
            let end = byte + token.utf8.count
            for cursor in byte..<end {
                #expect(SelectionMath.unitRange(in: text, at: cursor, unit: .word) == (byte, end))
            }
            byte = end
        }
        #expect(TextSegmenter.nonComplexWordStarts("ab cd ef", maxByte: 5) == [2, 3])
        #expect(TextSegmenter.wordStartsForLengths("한국어 foo", lengths: [3, 3, 3, 1, 3]) == [3, 4])
        let long = String(repeating: "a ", count: 136)
        #expect(TextSegmenter.nonComplexWordStarts(long, maxByte: 700).last == 255)
        let starts = TextSegmenter.wordStartsForLengths(long, lengths: Array(repeating: 1, count: long.utf8.count))
        #expect(starts == (1...255).map(UInt8.init))
        #expect(TextSegmenter.wordStartsForLengths("two words", lengths: [9]).isEmpty)
    }

    @Test func spacelessParagraphsWrapWithoutWarmingAWordDictionary() {
        let system = TextSystem()
        let style = TextStyle(size: 15, lineHeight: 22, wrap: .wrap)
        let examples = ["ภาษาไทยเป็นภาษาประจำชาติของประเทศไทย", "ພາສາລາວເປັນພາສາທາງການຂອງປະເທດລາວ",
                        "ភាសាខ្មែរជាភាសាផ្លូវការរបស់ប្រទេសកម្ពុជា", "မြန်မာဘာသာစကားသည်မြန်မာနိုင်ငံ၏ရုံးသုံးဘာသာစကားဖြစ်သည်"]
        for paragraph in examples {
            let shape = system.shape(text: paragraph, style: style, maxWidth: 60, pixelScale: 1, emitGlyphs: false)
            #expect(shape.lineCount > 1)
        }
    }

    #if os(macOS) || os(Linux) || os(Windows)
    @Test func scratchDetachesAcrossLengthsAndSurrogatePairs() throws {
        for text in [String(repeating: "😀ภาษาไทย", count: 940), "𠮷語", "😀ภาษาไทย"] {
            let resolved = DictionaryScratch.withOffsets(text) { input, count, output in
                #expect(input[0] == text.utf16.first)
                output[0] = 1 // Interior surrogate unit
                output[1] = 2
                output[2] = count
                return 3
            }
            #expect(resolved == [4, text.utf8.count])
        }
    }
    #endif

    #if os(Linux) || os(Windows)
    @Test func perLanguageLaunchGateAndRetries() {
        let loads = DictionaryLoadTable()
        #expect(loads.pendingMask == 0)
        for _ in 0..<4 {
            #expect(loads.encounter(.thai) == .fallback)
            #expect(loads.encounter(.lao) == .fallback)
        }
        #expect(loads.state(.thai) == .unloaded)
        #expect(loads.firstFramePresented() == (DictionaryLanguage.thai.bit | DictionaryLanguage.lao.bit))
        #expect(loads.firstFramePresented() == 0)
        #expect(loads.pendingMask == 0)
        #expect(loads.encounter(.thai) == .warmAndFallback)
        #expect(loads.encounter(.thai) == .fallback)
        #expect(loads.transition(.thai, .spawnFailed) == .fallback)
        #expect(loads.encounter(.thai) == .warmAndFallback)
        #expect(loads.transition(.thai, .warmSucceeded) == .useICU)
        #expect(loads.encounter(.thai) == .useICU)
        #expect(loads.transition(.thai, .warmFailed) == .useICU)
        #expect(loads.encounter(.khmer) == .warmAndFallback)
        #expect(loads.transition(.khmer, .warmFailed) == .fallback)
        #expect(loads.encounter(.khmer) == .fallback)
        #expect(loads.state(.khmer) == .unavailable)
        #expect(loads.state(.myanmar) == .unloaded)
        #expect(loads.state(.japanese) == .unloaded)
    }

    @Test func concurrentEncountersWarmExactlyOnce() {
        let loads = DictionaryLoadTable()
        #expect(loads.firstFramePresented() == 0)
        let claims = Atomic<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 48) { _ in
            if loads.encounter(.japanese) == .warmAndFallback {
                claims.wrappingAdd(1, ordering: .relaxed)
            }
        }
        #expect(claims.load(ordering: .acquiring) == 1)
        #expect(loads.state(.japanese) == .warming)
        #expect(loads.transition(.japanese, .warmSucceeded) == .useICU)
    }
    #endif

    #if os(macOS)
    @Test func systemDictionaryResetsOnTheSameThread() {
        for _ in 0..<6 {
            let long = String(repeating: "ภาษาไทยเป็นภาษาประจำชาติของประเทศไทย", count: 8)
            #expect(TextSegmenter.words(long).last == long.utf8.count)
            #expect(TextSegmenter.words("😀ภาษาไทย!") == [4, 16, 25, 26])
            #expect(TextSegmenter.words("日本語").last == 9)
        }
    }
    #endif
}
