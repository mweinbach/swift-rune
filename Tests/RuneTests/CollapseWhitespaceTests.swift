import Testing
@testable import Rune

@Suite("Single-line whitespace")
struct CollapseWhitespaceTests {
    private func check(_ source: String, _ expected: String) {
        #expect(isWhitespaceCollapsed(source) == source.utf8.elementsEqual(expected.utf8))
        #expect(collapseWhitespace(source).utf8.elementsEqual(expected.utf8))
        #expect(collapseWhitespaceOwned(source).utf8.elementsEqual(expected.utf8))
        #expect(collapseWhitespaceRuns(source).utf8.elementsEqual(expected.utf8))
        #expect(isWhitespaceCollapsed(expected))
    }

    @Test func normalizedLabelsRetainBytesAndStorage() {
        let family = "👨‍👩‍👧‍👦"
        for input in ["", "hello", "a b c", "cafe\u{301} latte", "10\u{202F}000\u{A0}€",
                      "\u{A0}padded\u{A0}", "1\u{2007}234", " \u{301}abc", " \u{20DD}ring",
                      " \u{93E}sign", "zero\u{200B}width", "family " + family] {
            check(input, input)
        }
        let large = String(repeating: "nonbreaking\u{A0}label ", count: 128) + "tail"
        let result = collapseWhitespaceOwned(large)
        let sameStorage = large.utf8.withContiguousStorageIfAvailable { original in
            result.utf8.withContiguousStorageIfAvailable { $0.baseAddress == original.baseAddress }
        }
        #expect(sameStorage == true)
    }

    @Test func asciiUnicodeAndFixedSpaces() {
        check("  \t\n\r\u{B}\u{C}  ", "")
        check(" one\r\n  two\t\tthree ", "one two three")
        check("a\u{B}b\u{C}c", "a b c")
        for scalar in [0x85, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
                       0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x205F, 0x3000] {
            let ws = String(Unicode.Scalar(scalar)!)
            check(ws + "a" + ws + ws + "b" + ws, "a b")
        }
        for scalar in [0xA0, 0x2007, 0x202F, 0x200B, 0x200C, 0x200D, 0xFEFF] {
            let literal = String(Unicode.Scalar(scalar)!)
            check("  " + literal + "  " + literal + "  ", literal + " " + literal)
        }
    }

    @Test func retainsOnlyValidSpaceBasesBeforeACombiningMark() {
        check("  cafe\u{301}\r\n  cre\u{300}me  ", "cafe\u{301} cre\u{300}me")
        for mark in ["\u{301}", "\u{20DD}", "\u{93E}"] {
            for bases in ["  ", "\u{2003}", "\t ", "\u{2000}\u{2001}"] {
                check(bases + mark + "a ", " " + mark + "a")
            }
            for controls in ["\n", "\r\n", "\t", " \t", "\u{85}", "\u{2028}", "\u{2029}"] {
                check(controls + mark + "a", mark + "a")
                check("foo" + controls + mark + "bar", "foo " + mark + "bar")
            }
        }
    }
}
