import Foundation
import Testing
@testable import Rune
import RuneMotion

/// Upstream 0fe180b4b: `runtime/motion/reveal_phase.rs` unit tests (prefix-safe word fade, the
/// finished prefix leaving) and `runtime/tests/reveal_phase.rs`'s
/// `an_unprompted_append_keeps_a_live_text_fading`.
@Suite("Sync3355 runtime virtual growth: reveal phase")
struct Sync3355RuntimeVirtualGrowthRevealTests {
    private static let fade: Float = 0.05

    @Test("a word split across chunks continues instead of restarting")
    func aWordSplitAcrossChunksContinuesInsteadOfRestarting() {
        var starts = WordRevealPhase.wordStarts(in: "hello", fromUTF8Byte: 3)
        #expect(starts.isEmpty, "`hel` + `lo` is one word, so no fade restarts mid-word: \(starts)")
        starts += WordRevealPhase.wordStarts(in: "hello world", fromUTF8Byte: 3)
        #expect(starts == [6], "a space still starts the next word")
        let unicode = WordRevealPhase.wordStarts(in: "héllo there", fromUTF8Byte: "hé".utf8.count)
        #expect(unicode == [UInt32("héllo ".utf8.count)], "a split after a multibyte character also continues")
    }

    @Test("a tick drops the words that have finished")
    func aTickDropsTheWordsThatHaveFinished() throws {
        var phase = WordRevealPhase.fading(shown: 12, words: [.init(0, 0.0, 0.1), .init(5, 0.05, 0.1), .init(9, 0.3, 0.1)])
        phase.step(.tick(now: 0.2))
        let words = phase.fade?.words ?? []
        #expect(words.count == 1 && words.first?.startByte == 9 && words.first?.startTime == 0.3, "only the still-fading word is kept: \(words)")
        #expect(phase.shownBytes == 12, "shown never moves backwards")
        let fade = try #require(phase.fade, "one word still fades")
        #expect(fade.alpha(atUTF8Byte: 0, now: 0.2) == 1.0, "a dropped word is simply full alpha")
        #expect(fade.alpha(atUTF8Byte: 5, now: 0.2) == 1.0)
        phase.step(.tick(now: 0.5))
        #expect(!phase.isFading, "every word finished, so the phase is idle")
        #expect(phase.shownBytes == 12)
    }

    @Test("a commit drops the words that finished before appending")
    func aCommitDropsTheWordsThatFinishedBeforeAppending() throws {
        var phase = WordRevealPhase.fading(shown: 10, words: [.init(0, 0.0, 0.1), .init(5, 0.05, 0.1)])
        phase.step(.commit(
            content: "0123456789 next",
            fade: 0.1,
            arrival: .kept,
            chain: nil,
            now: 0.2,
            reducedMotion: false
        ))
        let words = phase.fade?.words ?? []
        #expect(words.count == 1 && words.first?.startByte == 11 && words.first?.startTime == 0.2, "the finished words left and the new word started: \(words)")
        #expect(phase.shownBytes == "0123456789 next".utf8.count)
        let fade = try #require(phase.fade, "the new word fades")
        #expect(fade.alpha(atUTF8Byte: 0, now: 0.2) == 1.0, "the dropped words keep their full alpha")
    }

    /// A live text that grows during a commit no input caused keeps fading its appended words:
    /// only an explicit `Tx.instant` (or a rewrite that cuts the old end) shows them whole.
    @Test("an unprompted append keeps a live text fading")
    func anUnpromptedAppendKeepsALiveTextFading() throws {
        struct S { var content: String = "hello" }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200), pixelScale: 1.0) { s, _ in
            col().key("root").w(300).child(
                text(s.content).key("t").wFull().wrapText().reveal(wordFade: Self.fade)
            )
        }
        rt.motionNeedsCause = true
        _ = rt.frame(at: 0.0)
        let id = try #require(rt.flatNodes.first { $0.key == "t" }?.nodeId)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: 5) == true, "the first commit lands it whole")
        rt.update(at: 1.0 / 60.0) { s, _ in s.content = "hello world" }
        _ = rt.frame(at: 1.0 / 60.0)
        let phase = try #require(rt.wordRevealStore.phases[id], "a live text keeps reveal state")
        #expect(phase.isFading, "an unprompted append keeps fading: \(phase)")
        #expect(phase.shownBytes == "hello world".utf8.count)
        #expect((phase.fade?.words ?? []).contains { $0.startByte == 6 }, "the appended word fades: \(String(describing: phase.fade?.words))")
        rt.update(at: 1.0 / 60.0) { s, tx in
            s.content = "hello world again"
            tx.instant()
        }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(
            rt.wordRevealStore.phases[id]?.caughtUp(endBytes: "hello world again".utf8.count) == true,
            "an explicit instant still shows the rewrite whole"
        )
    }
}
