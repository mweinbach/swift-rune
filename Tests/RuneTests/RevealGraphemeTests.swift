import Testing
@testable import Rune

@Suite("Grapheme scheduling and live reveal carets")
struct RevealGraphemeTests {
    private struct Document {
        var text = ""
        var unit: RevealUnit = .grapheme
        let cursor = Live<SIMD4<Float>>(.zero)
    }

    private func runtime(_ unit: RevealUnit = .grapheme, width: Float = 280) -> Runtime<Document> {
        let rt = Runtime<Document>(state: Document(unit: unit), viewport: Vec2(width, 600), pixelScale: 1) { s, _ in
            let label: El<Document> = text(s.text).key("t").wFull().wrapText().reveal(0.16)
                .revealUnit(s.unit).revealCaretInto(s.cursor)
            return col().key("doc").wFull().gap(12).child(label).child(text("Status").key("status"))
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        return rt
    }

    private func fade(_ rt: Runtime<Document>) -> WordRevealFade? {
        guard let node = rt.flatNodes.first(where: { $0.key == "t" }) else { return nil }
        return rt.wordRevealStore.phases[node.nodeId]?.fade
    }

    private func append(_ string: String, to rt: Runtime<Document>, at time: Double) {
        rt.update(at: time) { state, _ in state.text += string }
        _ = rt.frame(at: time)
    }

    @Test func buildersAreIndependentOfOrderAndDefaultToWords() {
        let original: El<Int> = text("test")
        #expect(original.revealUnitValue == .word)
        for label in [original.revealUnit(.grapheme).reveal(0.2),
                      original.reveal(0.2).revealUnit(.grapheme), original.revealGraphemes(0.2)] {
            #expect(label.revealUnitValue == .grapheme)
            #expect(label.elRevealWordFade == 0.2)
            #expect(label.revealUnit(.word).revealUnitValue == .word)
        }
        #expect(original.elRevealWordFade == nil)
    }

    @Test func schedulesOnlyWholeGraphemesAcrossChunkBoundaries() throws {
        let accent = "e\u{0301}"
        let family = "👨‍👩‍👧‍👦"
        let message = accent + family + "!"
        let starts = WordRevealPhase.graphemeStarts(in: message, fromUTF8Byte: 0)
        #expect(starts == [0, UInt32(accent.utf8.count), UInt32(message.utf8.count - 1)])
        #expect(WordRevealPhase.graphemeStarts(in: message, fromUTF8Byte: 1) == starts.dropFirst().map { $0 })
        let split = runtime()
        append("e", to: split, at: 0.02)
        let first = try #require(fade(split)?.words.first)
        append("\u{0301}", to: split, at: 0.02)
        append("👨", to: split, at: 0.02)
        append("‍👩‍👧‍👦!", to: split, at: 0.02)
        let words = try #require(fade(split)?.words)
        #expect(words.map(\.startByte) == starts)
        #expect(words.first?.startTime == first.startTime)
        #expect(zip(words, words.dropFirst()).allSatisfy { $0.startTime < $1.startTime })
    }

    @Test func cjkBurstIsBoundedAndAppendContinuesIt() throws {
        let rt = runtime()
        let burst = String(repeating: "山河日月", count: 64)
        append(burst, to: rt, at: 0.1)
        let initial = try #require(fade(rt)?.words)
        #expect(initial.count == 256)
        #expect(initial.map(\.startByte) == (0..<256).map { UInt32($0 * 3) })
        let duration = initial[255].startTime - initial[0].startTime
        #expect(duration > 0.44 && duration <= 0.45)
        append("朝夕", to: rt, at: 0.1)
        let full = try #require(fade(rt)?.words)
        #expect(full.count == 258)
        #expect(full[256].startTime > full[255].startTime)
        #expect(full[256].startByte == UInt32(burst.utf8.count))
        #expect(full[257].startByte == UInt32(burst.utf8.count + 3))
        for n in 1...50 { _ = rt.frame(at: 0.1 + Double(n) / 60) }
        #expect(fade(rt) == nil)
    }

    @Test func whitespaceAndPunctuationRespectTheUnit() {
        let content = "Wait … hi!"
        #expect(WordRevealPhase.graphemeStarts(in: content, fromUTF8Byte: 0) == [0, 1, 2, 3, 5, 9, 10, 11])
        #expect(WordRevealPhase.wordStarts(in: content, fromUTF8Byte: 0) == [0, 5, 9])
        let words = WordRevealFade(words: [.init(0, 0, 0.12), .init(6, 0.05, 0.12)])
        #expect(words.visibleCutoff(now: 0) == 0)
        #expect(words.visibleCutoff(now: 0.02) == 6)
        #expect(words.visibleCutoff(now: 0.05) == 6)
        #expect(words.visibleCutoff(now: 0.06) == nil)
    }

    @Test func liveCaretAdvancesAcrossLinesWithoutViewCommits() throws {
        let rt = runtime(.word, width: 160)
        let empty = try #require(rt.revealCaret("t"))
        #expect(empty[3] > 0)
        let sentence = "We can still reach the station before the last train leaves if we keep walking along the river until we see the lights on the platform."
        append(sentence, to: rt, at: 0.1)
        let commits = rt.commitCount
        var lines: Set<Int> = []
        for n in 1...48 {
            _ = rt.frame(at: 0.1 + Double(n) / 60)
            let caret = try #require(rt.revealCaret("t"))
            let live = rt.state.cursor.get()
            #expect(live == SIMD4(caret[0], caret[1], caret[2], caret[3]))
            let parent = rt.revealCaret("doc")
            #expect(parent == caret)
            lines.insert(Int(caret[1].rounded()))
        }
        #expect(lines.count >= 3)
        #expect(fade(rt) == nil)
        #expect(rt.commitCount == commits)
        let expected = rt.revealCaret("t")
        var value: [Float]?
        rt.update { _, tx in
            tx.readRevealCaretErased("doc") { access, rect, _ in
                access.downcast(Document.self) { _ in value = rect }
            }
        }
        #expect(value == expected)
    }

    @Test func secureAncestorAndExitingTextNeverExposeACaret() throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(250, 200), pixelScale: 1) { shown, _ in
            var body: El<Bool> = col().wFull().hFull()
                .child(col().key("secure").secure().child(text("private").key("private")))
                .child(text("hidden").key("hidden").secure())
            if shown { body = body.child(text("public").key("label").revealGraphemes(0.1)) }
            return body
        }
        _ = rt.frame(at: 0)
        #expect(rt.revealCaret("secure") == nil)
        #expect(rt.revealCaret("private") == nil)
        #expect(rt.revealCaret("hidden") == nil)
        #expect(rt.revealCaret("") == nil)
        #expect(rt.revealCaret("unknown") == nil)
        let expected = try #require(rt.revealCaret("label"))
        var value: [Float]?
        rt.update { shown, tx in
            shown = false
            tx.readRevealCaret("label") { (_: inout Bool, caret, _) in value = caret }
        }
        #expect(value == expected)
        _ = rt.frame(at: 1)
        #expect(rt.revealCaret("label") == nil)
    }
}
