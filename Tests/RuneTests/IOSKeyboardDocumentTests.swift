import Foundation
import Testing
@testable import Rune

@Suite("iOS synchronous text document")
struct IOSKeyboardDocumentTests {
    private func field(_ text: String, at selection: Range<Int>, start: Int = 0, singleLine: Bool = false) -> IOSTextDocument {
        IOSTextDocument(kind: .field, singleLine: singleLine,
                        surrounding: ImeText(startUTF8: start, text: text, selectionUTF8: selection))
    }

    @Test func paragraphOriginAndSurrogateEdges() {
        var doc = field("A🙂中", at: 1..<5, start: 2458)
        #expect(doc.length == 4)
        #expect(doc.selectedUTF16 == 1..<3)
        #expect(doc.substring(2..<2) == "🙂")
        #expect(doc.fieldByte(2) == 2459)
        #expect(doc.fieldByte(2, ceiling: true) == 2463)
        #expect(doc.offset(of: 2460) == 1)
        #expect(doc.offset(of: 2467) == nil)
        #expect(doc.offset(of: 2467, clamped: true) == 4)
        #expect(doc.offset(of: Int.min, clamped: true) == 0)
        #expect(doc.position(from: 3, delta: Int.max) == nil)
        #expect(doc.position(from: 3, delta: Int.min) == nil)
        #expect(doc.position(from: 5, delta: -1) == nil)
        #expect(doc.position(from: 3, delta: -3) == 0)
        let replaced = doc.replace(1..<2, with: "é")
        #expect(replaced == [.ime(.select(2459..<2463)), .ime(.commit("é"))])
        #expect(doc.text == "Aé中")
        #expect(doc.selectedUTF16 == 2..<2)
        let nothing = doc.replace(0..<0, with: "")
        #expect(nothing.isEmpty && doc.selectedUTF16 == 2..<2)
        let append = doc.replace(3..<3, with: "!")
        #expect(append == [.ime(.select(2464..<2464)), .key(.text("!"))])
        let delete = doc.replace(1..<3, with: "")
        #expect(delete == [.ime(.select(2459..<2464)), .key(.backspace)])
        #expect(doc.text == "A!")
    }

    @Test func selectAndDeleteInMarkedText() {
        var doc = field("PdogQ", at: 1..<4)
        let begin = doc.setMarked("漢🙂a", selectionUTF16: NSRange(location: 2, length: 0))
        #expect(begin == [.ime(.preedit("漢🙂a", cursorUTF8: 3..<7, clauses: []))])
        #expect(doc.text == "P漢🙂aQ")
        #expect(doc.markedUTF16 == 1..<5)
        #expect(doc.selectedUTF16 == 2..<4)
        let remove = doc.deleteBackward()
        #expect(remove == [.ime(.preedit("漢a", cursorUTF8: 3..<3, clauses: []))])
        #expect(doc.text == "P漢aQ")
        let stay = doc.select(1..<3)
        #expect(stay == [.ime(.preedit("漢a", cursorUTF8: 0..<4, clauses: []))])
        let outside = doc.select(0..<2)
        #expect(outside == [.finish, .ime(.select(0..<4))])
        #expect(doc.text == "P漢aQ" && doc.marked == nil)
    }

    @Test func exactAndCrossingReplacements() {
        var doc = field("AB", at: 1..<1, start: 80)
        _ = doc.setMarked("nǐ", selectionUTF16: NSRange(location: NSNotFound, length: Int.max))
        let exact = doc.replace(1..<3, with: "你")
        #expect(exact == [.ime(.commit("你"))])
        _ = doc.setMarked("😃好", selectionUTF16: NSRange(location: 1, length: Int.max))
        #expect(doc.selectedUTF16 == 2..<5)
        let crossing = doc.replace(4..<6, with: "很好")
        #expect(crossing == [.finish, .ime(.select(88..<92)), .ime(.commit("很好"))])
        #expect(doc.text == "A你😃很好")
        _ = doc.setMarked("x", selectionUTF16: NSRange(location: 0, length: 0))
        let leading = doc.deleteBackward()
        #expect(leading == [.cancel, .key(.backspace)])
        #expect(doc.text == "A你😃很")
    }

    @Test func backspaceUnits() {
        for (value, left) in [("1\u{200d}", "1"), ("👩🏾‍🚀", ""), ("🇺🇸", ""), ("1️⃣", ""),
                              ("\r\n", ""), ("e\u{301}", "e"), ("가", "ᄀ"), ("कि", "क")] {
            var doc = field("P", at: 1..<1)
            _ = doc.setMarked(value, selectionUTF16: NSRange(location: NSNotFound, length: 0))
            _ = doc.deleteBackward()
            #expect(doc.text.utf8.elementsEqual(("P" + left).utf8))
            #expect((doc.marked == nil) == left.isEmpty)
        }
    }

    @Test func multilineDictationAndReturn() {
        var doc = field("", at: 0..<0)
        let phrase = doc.insert("two words")
        let line = doc.insert("\r")
        let tab = doc.insert("\t")
        doc.singleLine = true
        let submit = doc.insert("\n")
        #expect(phrase == [.key(.text("two words"))])
        #expect(line == [.key(.text("\n"))])
        #expect(tab == [.key(.tab)])
        #expect(submit == [.key(.enter)])
        #expect(doc.text == "two words\n")
    }

    @Test func secureNeverMirrorsSecrets() {
        var doc = IOSTextDocument(kind: .secure, singleLine: true)
        #expect(!doc.hasText)
        let insert = doc.insert("秘密")
        let marked = doc.setMarked("secret", selectionUTF16: NSRange(location: 2, length: 0))
        let selection = doc.select(1..<3)
        let replacement = doc.replace(0..<2, with: "another")
        let delete = doc.replace(0..<1, with: "")
        #expect(insert == [.key(.text("秘密"))])
        #expect(marked.isEmpty && selection.isEmpty)
        #expect(replacement == [.key(.text("another"))])
        #expect(delete == [.key(.backspace)])
        #expect(doc.hasText && doc.text.isEmpty && doc.marked == nil)
        #expect(doc.selectedUTF16 == 0..<0 && doc.substring(0..<Int.max).isEmpty)
        #expect(doc.fieldByte(0) == nil)
        let reported = doc.reconcile(surrounding: ImeText(text: "do not show", selectionUTF8: 0..<0),
                                     preedit: ImePreedit(text: "private"), secureNonempty: false)
        #expect(!reported && !doc.hasText && doc.text.isEmpty)
    }

    @Test func appEditorMirrorsOnlyActiveComposition() {
        var doc = IOSTextDocument(kind: .app, singleLine: false)
        #expect(doc.hasText)
        _ = doc.insert("initial")
        #expect(doc.length == 0 && doc.offset(of: 0) == nil)
        _ = doc.setMarked("き", selectionUTF16: NSRange(location: 1, length: 0))
        #expect(doc.selectedUTF16 == 1..<1 && doc.text == "き")
        let committed = doc.replace(0..<1, with: "木")
        #expect(committed == [.ime(.commit("木"))])
        #expect(doc.marked == nil && doc.text.isEmpty && doc.hasText)
    }

    @Test func reconciliationUsesExactCodeUnits() {
        var doc = field("é", at: 0..<0)
        let incoming = ImeText(text: "e\u{301}", selectionUTF8: 0..<0)
        let a = doc.reconcile(surrounding: incoming, preedit: nil, secureNonempty: false)
        let b = doc.reconcile(surrounding: incoming, preedit: nil, secureNonempty: false)
        #expect(a && !b && doc.length == 2)
        let preedit = ImePreedit(text: "🙂", cursorUTF8: 1..<3)
        let c = doc.reconcile(surrounding: nil, preedit: preedit, secureNonempty: false)
        let d = doc.reconcile(surrounding: nil, preedit: preedit, secureNonempty: false)
        #expect(c && !d && doc.markedUTF16 == 0..<2 && doc.selectedUTF16 == 0..<0)
    }
}
