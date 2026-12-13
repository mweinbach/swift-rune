import Foundation
import Testing
@testable import RuneSpeech

struct SpeechOffsetsTests {
    private func part(_ text: String, _ range: Range<Int>) -> String {
        String(decoding: Array(text.utf8)[range], as: UTF8.self)
    }

    @Test func everyRangeEndsOnScalarBoundariesIncludingSurrogateSplits() {
        for text in ["", "hello", "e\u{301} Café 文", "A😀👨‍👩‍👦Z"] {
            let offsets = SpeechOffsets(text)
            #expect(offsets.utf8Count == text.utf8.count && offsets.utf16Count == text.utf16.count)
            for start in 0...offsets.utf16Count + 2 {
                for length in 0...offsets.utf16Count + 2 {
                    let range = offsets.range(start, length)
                    #expect(String(bytes: Array(text.utf8)[range], encoding: .utf8) != nil)
                    if start < offsets.utf16Count && length != 0 { #expect(!range.isEmpty) }
                }
            }
            #expect(offsets.range(.max, .max) == text.utf8.count..<text.utf8.count)
            #expect(offsets.checkedRange(.max, 1) == nil)
        }
        let map = SpeechOffsets("A😀x")
        #expect(map.range(1, 1) == 1..<5 && map.range(2, 1) == 1..<5)
        #expect(map.range(2, .max) == 1..<6)
    }

    @Test func windowsPitchMarkupEscapesUserTextAndMapsBackToOriginalUTF8() throws {
        let text = "A & B < \"C\" 'D' 🚀!"
        let xml = SpeechOffsets.sapiXML(text, pitch: 3)
        #expect(xml.text.hasPrefix("<pitch absmiddle=\"3\">") && xml.text.hasSuffix("</pitch>"))
        for (encoded, original) in [("&amp;", "&"), ("&lt;", "<"), ("&quot;", "\""), ("&apos;", "'"), ("🚀", "🚀"), ("!", "!")] {
            let range = try #require(xml.text.range(of: encoded))
            let start = xml.text[..<range.lowerBound].utf16.count
            #expect(part(text, xml.offsets.range(start, encoded.utf16.count)) == original)
            #expect(part(text, xml.offsets.range(start, 1)) == original)
        }
        #expect(xml.offsets.range(.max, 10) == text.utf8.count..<text.utf8.count)
    }

    @Test func zeroLengthWebBoundariesAndSteppingUseTheSameUnicodeRules() {
        let text = "Hello, don't café 日本語!"
        let map = SpeechOffsets(text)
        for (start, value) in [(0, "Hello"), (5, ","), (6, ""), (7, "don't"), (13, "café"), (18, "日本語")] {
            #expect(part(text, map.wordRange(in: text, start, 0)) == value)
        }
        let sample = "  hello, world's café! rock’n-roll "
        var cursor = 0
        var parts = [String]()
        while let range = SpeechOffsets.nextWord(in: sample, after: cursor) {
            parts.append(part(sample, range))
            cursor = range.upperBound
        }
        #expect(parts == ["hello", ",", "world's", "café", "!", "rock’n-roll"])
    }
}
