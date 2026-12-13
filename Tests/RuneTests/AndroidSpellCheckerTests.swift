import Foundation
import Testing
@testable import Rune

@Suite("Android spelling service")
struct AndroidSpellCheckerTests {
    private func checker() -> AndroidSpellChecker {
        AndroidSpellChecker { id, text, max in id != 0 && !text.isEmpty && max == 5 }
    }

    @Test func utf16MapsWholeScalarsAtEitherSurrogateBoundary() {
        let ascii = SpellUTF16Index("abcd")
        #expect(ascii.range(2, 2) == 2..<4)
        #expect(ascii.range(-2, 4) == 0..<2)
        #expect(ascii.range(-4, 3) == nil)
        #expect(ascii.range(3, .max) == 3..<4)
        #expect(ascii.range(.max, .max) == nil)
        #expect(ascii.range(2, -1) == nil)
        #expect(ascii.range(.min, .max) == nil)
        #expect(SpellUTF16Index("").range(0, 1) == nil)

        let index = SpellUTF16Index("aé💡中z")
        #expect(index.range(1, 1) == 1..<3)
        #expect(index.range(2, 1) == 3..<7)
        #expect(index.range(3, 1) == 3..<7)
        #expect(index.range(3, 2) == 3..<10)
        #expect(index.range(4, 2) == 7..<11)
        #expect(index.range(1, 6) == 1..<11)
    }

    @Test func nativePacketHasExactBoundsAndNoStringSentinel() {
        let text = Array("a\u{0}💡b".utf16)
        let rows = AndroidSpellChecker.unpack([0, 2, 2, 2, 3, 3, 1, 0], text: text)
        #expect(rows == [.init(offsetUTF16: 0, lengthUTF16: 2, suggestions: ["a\u{0}", "💡b"]),
                         .init(offsetUTF16: 3, lengthUTF16: 1)])
        for malformed: [Int32] in [[1], [2, 3, -1], [1, 1, 6], [0, 1, 1], [0, 1, 1, -1],
                                   [0, 1, 1, .max], [0, 1, 0], [0, 1, 1, 1]] {
            #expect(AndroidSpellChecker.unpack(malformed, text: text) == nil)
        }
        #expect(AndroidSpellChecker.unpack(Array(repeating: 0, count: 513 * 3), text: []) == nil)
        #expect(AndroidSpellChecker.unpack([], text: []) == [])
    }

    @Test func staleRepliesEvictionSupersessionAndDuplicateReplies() {
        let service = checker()
        let wake = SpellArrival()
        for i in 0...64 { #expect(service.request("miss\(i)", wake: wake).isEmpty) }
        #expect(service.pendingCount == 64)
        #expect(!service.deliver(1, spans: []))
        #expect(!service.deliver(0, spans: []))
        #expect(!service.deliver(.max, spans: []))
        _ = service.request("miss2", wake: wake)
        #expect(service.pendingCount == 64)
        #expect(service.deliver(3, spans: []))
        #expect(!service.deliver(3, spans: []))
        #expect(!wake.pending)
        service.invalidate()
        #expect(service.pendingCount == 0)
        #expect(!service.deliver(64, spans: []))
        _ = service.request("miss2", wake: wake)
        #expect(service.deliver(66, spans: []))
        service.setDispatcher { _, _, _ in false }
        #expect(service.request("check", wake: wake).isEmpty)
        #expect(service.pendingCount == 0)
        #expect(!service.deliver(67, spans: []))
    }

    @Test func independentFieldsSortedMarksLearnAndPrefixReuse() {
        let service = checker()
        let a = SpellArrival(), b = SpellArrival()
        _ = service.request("💡érr", wake: a)
        _ = service.request("hlo foz", wake: b)
        let first = RawAndroidSpan(offsetUTF16: 0, lengthUTF16: 3, suggestions:
            ["", " hlo ", "hello", "hello", "  hi\t", "yo", "hullo", "halo", "hola"])
        let second = RawAndroidSpan(offsetUTF16: 4, lengthUTF16: 3)
        #expect(service.deliver(2, spans: [second, first, second]))
        #expect(b.pending && !a.pending)
        #expect(service.suggestions(for: "hlo") == ["hello", "hi", "yo", "hullo", "halo"])
        #expect(service.request("hlo foz", wake: b) == [0..<3, 4..<7])
        #expect(service.request("hlo fox", wake: b) == [0..<3])
        #expect(service.request("hloz", wake: b).isEmpty)
        #expect(service.deliver(1, spans: [.init(offsetUTF16: 2, lengthUTF16: 3)]))
        #expect(a.pending)
        #expect(service.misspelledUTF8Ranges(in: "💡érr") == [4..<8])
        #expect(service.misspelledUTF8Ranges(in: "💡e\u{301}rr").isEmpty)
        b.beginFrame()
        #expect(service.deliver(3, spans: []))
        #expect(b.pending)
        service.learnWord("hlo")
        #expect(!service.deliver(4, spans: [first]))
        #expect(service.suggestions(for: "hlo").isEmpty)
        _ = service.request("hlo foz", wake: b)
        #expect(service.deliver(5, spans: [first, second]))
        #expect(service.misspelledUTF8Ranges(in: "hlo foz") == [4..<7])
    }

    @Test func unavailableServicesCanRecoverWithoutPoisoningTheCache() {
        let service = AndroidSpellChecker()
        let wake = SpellArrival()
        #expect(service.request("foz", wake: wake).isEmpty)
        #expect(service.pendingCount == 0)
        service.setDispatcher { id, _, _ in id > 1 }
        _ = service.request("foz", wake: wake)
        #expect(service.pendingCount == 0)
        _ = service.request("foz", wake: wake)
        #expect(service.pendingCount == 1)
        #expect(service.deliver(2, spans: [.init(offsetUTF16: 0, lengthUTF16: 3)]))
        #expect(service.request("foz", wake: wake) == [0..<3])
    }

    @Test func documentCheckerWakesOnlyTheLatestRequestButCachesEarlierAnswers() {
        let session = SpellSentenceSession(dispatcher: { _, _, _ in true }, latestOnly: true)
        let wake = SpellArrival()
        _ = session.request("helo", wake: wake)
        _ = session.request("helo world", wake: wake)
        let typo = RawAndroidSpan(offsetUTF16: 0, lengthUTF16: 4)
        #expect(session.deliver(1, spans: [typo]))
        #expect(!wake.pending)
        #expect(session.misspelledUTF8Ranges(in: "helo") == [0..<4])
        #expect(session.deliver(2, spans: [typo]))
        #expect(wake.pending)
    }
}
