import Testing
@testable import Rune

@Suite("TextEdit hard breaks and rich paste offsets")
struct InputSanitizationTests {
    @Test func controlsAreValuesButPhysicalControlKeysAreNotText() {
        let controls = "a\tb\0\u{7}\u{b}\u{c}\u{1b}\u{7f}\u{85}"
        for secure in [false, true] {
            var field = TextEdit("", multiline: false)
            field.isSecure = secure
            field.paste(controls + "c\r\nd\re\nf\u{2028}g\u{2029}h")
            #expect(field.text == controls + "cdefgh")
            field.replaceText("")
            _ = field.applyIme(.commit("a\tb\u{7}\r\nc\u{2029}d"))
            // Secure fields reject IME composition, even when revealed.
            #expect(field.text == (secure ? "" : "a\tb\u{7}cd"))
            field.replaceText("")
            _ = field.handleKey(KeyEvent(key: .tab))
            for key in ["\u{1b}", "\u{1}", "\n", "\r"] {
                _ = field.handleKey(KeyEvent(key: .text(key)))
            }
            #expect(field.text.isEmpty)
            _ = field.handleKey(KeyEvent(key: .text("a\tb")))
            _ = field.handleKey(KeyEvent(key: .text("\t")))
            #expect(field.text == "a\tb\t")
            if secure {
                #expect(field.displayString == "••••")
                #expect(field.displayIndex(forUTF8Offset: 2) == 2 * "•".utf8.count)
            }
            field.replaceText("")
            field.multiline = true
            field.paste("a\tb\u{7}c\r\nd\re\u{2029}\r\r\n\r")
            #expect(field.text == (secure ? "a\tb\u{7}c\nd\ne\u{2029}\n\n\n" : "a\tb\u{7}c\nd\re\u{2029}\r\n\r"))
        }
    }

    @Test func singleLineRichPasteKeepsTabsAndJoinedEmoji() {
        let emoji = "👨‍👩‍👧‍👧"
        var field = TextEdit("", multiline: false).rich()
        field.pasteHTML("<pre>a\tb</pre><p><b>\(emoji)</b></p>", plain: "a\tb\n\(emoji)")
        #expect(field.text == "a\tb \(emoji)")
        #expect(field.richMarks == [RichMarkRange(4..<(4 + emoji.utf8.count), .bold)])
    }

    @Test func pastedParagraphsPreserveFormattingAndUndo() {
        var field = TextEdit("xy", multiline: false).rich()
        field.setCaret(1)
        field.pasteHTML("<p><b>a</b></p><p><i>b</i></p>", plain: "a\nb")
        #expect(field.text == "xa by")
        #expect(field.richMarks == [RichMarkRange(1..<2, .bold), RichMarkRange(3..<4, .italic)])
        field.undo()
        #expect(field.text == "xy" && field.richMarks.isEmpty)

        var many = TextEdit("", multiline: false).rich()
        many.pasteHTML(String(repeating: "<p><b>w</b></p>", count: 64),
                       plain: Array(repeating: "w", count: 64).joined(separator: "\n"))
        #expect(many.text == Array(repeating: "w", count: 64).joined(separator: " "))
        let bold = (0..<64).map { RichMarkRange((2 * $0)..<(2 * $0 + 1), .bold) }
        #expect(many.richMarks == bold)
    }

    @Test func mappedOffsetsClampAtDroppedRunsAndScalarBoundaries() {
        let line = FlattenedRichLine("\r\né\n\n\u{2028}\u{2029}\tZ")
        #expect(line.text == "é \tZ")
        #expect((0...15).map(line.offset) == [0, 0, 0, 0, 2, 3, 3, 0, 0, 3, 0, 0, 3, 4, 5, 5])
        #expect(FlattenedRichLine("a\nb").offset(.max) == 3)
        #expect(FlattenedRichLine("aé").offset(2) == 0)
    }
}
