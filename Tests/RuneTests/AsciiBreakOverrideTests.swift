import Foundation
import Testing
@testable import Rune

@Suite("Soft line break opportunities")
struct AsciiBreakOverrideTests {
    private func lines(_ value: String, width: Float, anywhere: Bool = false,
                       protected: [Range<Int>] = []) -> [String] {
        PrettyLineBreaker.wrap(value, width: width, fontSize: 1, wrapAnywhere: anywhere,
                               pretty: false, noWrapRanges: protected) { _, _ in (1, 0, 0) }
            .map(\.text)
    }

    @Test func spacesPermitClosingPunctuationOnTheNextLine() {
        for token in ["}", "]", ")", ",", "!", ";", "?"] {
            #expect(lines("number " + token, width: 6) == ["number ", token])
        }
        #expect(lines("value   }", width: 6) == ["value   ", "}"])
    }

    @Test func slashesDoNotPreemptTheLastWordBreakOrBreakUnprotectedWords() {
        let url = "https://example.com/path"
        #expect(lines("- " + url, width: 13) == ["- ", url])
        let unprotected = lines("- " + url, width: 13, anywhere: true)
        #expect(unprotected.first == "- ")
        let combined = lines("- " + url, width: 13, anywhere: true, protected: [0..<3])
        #expect(combined.first == "- https://exa")
        #expect(combined.joined() == "- " + url)
        #expect(lines("alpha/beta", width: 6) == ["alpha/beta"])
    }

    @Test func nativeSuggestionsRespectProtectedRangesAndParagraphOffsets() {
        let prefix = "🙂\n"
        let url = "- https://example.com/"
        let source = (prefix + url) as NSString
        let cursor = prefix.utf16.count
        func adjusted(_ ranges: [Range<Int>]) -> Int {
            PrettyLineBreaker.adjustedBreak(
                source, paragraphStart: cursor, cursor: cursor, hardEnd: source.length,
                suggested: 10, fitting: 13, protected: ranges)
        }
        #expect(adjusted([]) == 2)
        #expect(adjusted([cursor..<(cursor + 3)]) == 13)
        #expect(PrettyLineBreaker.adjustedBreak(
            "word foo }" as NSString, paragraphStart: 0, cursor: 0, hardEnd: 10,
            suggested: 5, fitting: 8, protected: []) == 9)
        #expect(PrettyLineBreaker.adjustedBreak(
            "漢字漢字" as NSString, paragraphStart: 0, cursor: 0, hardEnd: 4,
            suggested: 2, fitting: 2, protected: []) == 2)
    }

    @Test func hyphenDigitRequiresAPrecedingAsciiLetterOrNumber() {
        #expect(lines("a-1", width: 2) == ["a-", "1"])
        #expect(lines("1-2", width: 2) == ["1-", "2"])
        #expect(lines("-2", width: 1) == ["-2"])
        #expect(lines("n/-2", width: 3) == ["n/-2"])
        #expect(lines("x-!", width: 2) == ["x-!"])
        #expect(lines("a?b", width: 2) == ["a?", "b"])
    }
}
