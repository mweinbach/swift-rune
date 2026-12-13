import Testing
import RuneMotion
@testable import Rune

/// crates/rune/src/runtime/motion/reveal_phase.rs and motion/tracks/reveals.rs.
@MainActor
@Suite("Streaming text continuity")
struct StreamingRevealContinuityTests {
    @Test func changingDurationPreservesThePreviousChunk() throws {
        var phase = WordRevealPhase.idle(shown: 0)
        phase.step(.commit(content: "alpha beta", fade: 0.5, arrival: .entering,
                           chain: nil, now: 0, reducedMotion: true))
        let first = try #require(phase.fade)
        #expect(first.words.map(\.fade) == [0.15, 0.15])
        #expect(first.words.map(\.startTime) == [0, 0])
        let before = first.alpha(atUTF8Byte: 0, now: 0.09)
        phase.step(.commit(content: "alpha beta gamma", fade: 0.30, arrival: .kept,
                           chain: nil, now: 0.09, reducedMotion: false))
        let fade = try #require(phase.fade)
        #expect(fade.alpha(atUTF8Byte: 0, now: 0.09) == before)
        #expect(fade.alpha(atUTF8Byte: 0, now: 0.20) == 1)
        let gamma = fade.alpha(atUTF8Byte: 11, now: 0.20)
        #expect(0.1 < gamma && gamma < 0.9)
        phase.step(.tick(now: 0.20))
        #expect(phase.fade?.firstFadingByte == 11)
        #expect(phase.shownBytes == 16)
    }

    @Test func completedInteriorUnitsStillBoundTheOlderFade() throws {
        var phase = WordRevealPhase.idle(shown: 0)
        phase.step(.commit(content: "alpha", fade: 1, arrival: .entering, chain: nil,
                           now: 0, reducedMotion: false))
        phase.step(.commit(content: "alpha beta", fade: 0.05, arrival: .kept, chain: nil,
                           now: 0.1, reducedMotion: true))
        phase.step(.tick(now: 0.2))
        let fade = try #require(phase.fade)
        #expect(fade.words.map(\.fade) == [1, 0.05])
        #expect(fade.alpha(atUTF8Byte: 6, now: 0.2) == 1)
        #expect(abs(fade.remaining(at: 0.2) - 0.512) < 1e-6)
        phase.step(.commit(content: "alpha beta gamma", fade: 0, arrival: .kept, chain: nil,
                           now: 0.2, reducedMotion: false))
        #expect(phase.fade == fade)
        phase.step(.tick(now: 1))
        #expect(phase.caughtUp(endBytes: 16))
        #expect(MemoryLayout<FadingUnit>.stride == 16)
    }

    @Test func mixedDurationsUseTheFirstInvisibleUnit() {
        let fade = WordRevealFade(words: [.init(0, 0, 1), .init(5, 0, 0), .init(7, 1, 0.1)])
        #expect(fade.visibleCutoff(now: 0) == 0)
        #expect(fade.visibleCutoff(now: 0.001) == 7)
        #expect(fade.visibleCutoff(now: 1.001) == nil)
    }

    @Test(arguments: ["xxxx yyyy zzzz", "xxxx yyyy zzzz next", "a"])
    func rewritesLandAndOnlyFutureAppendsFade(_ replacement: String) throws {
        let rt = Runtime(state: "aaaa", viewport: Vec2(400, 150), pixelScale: 1) { value, _ in
            text(value).key("stream").reveal(wordFade: 0.25)
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first?.nodeId)
        rt.update(at: 0.1) { value, _ in value = "aaaa bbbb cccc" }
        _ = rt.frame(at: 0.1)
        #expect(rt.wordRevealStore.phases[id]?.isFading == true)
        rt.update(at: 0.12) { value, _ in value = replacement }
        _ = rt.frame(at: 0.12)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: replacement.utf8.count) == true)
        rt.update(at: 0.14) { value, _ in value += " last" }
        _ = rt.frame(at: 0.14)
        #expect(rt.wordRevealStore.phases[id]?.fade?.firstFadingByte == replacement.utf8.count + 1)
    }

    @Test func canonicalEquivalenceDoesNotPreserveByteOffsets() throws {
        let rt = Runtime(state: "a", viewport: Vec2(400, 150), pixelScale: 1) { value, _ in
            text(value).key("stream").reveal(wordFade: 0.25)
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first?.nodeId)
        rt.update(at: 0.1) { s, _ in s = "a é" }
        _ = rt.frame(at: 0.1)
        #expect(rt.wordRevealStore.phases[id]?.isFading == true)
        rt.update(at: 0.12) { s, _ in s = "a e\u{0301}" }
        _ = rt.frame(at: 0.12)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: 5) == true)
    }

    @Test func hiddenContentAndItsFirstVisibleCommitLandWhole() throws {
        struct State { var hidden = false; var text = "one" }
        let rt = Runtime(state: State(), viewport: Vec2(400, 150), pixelScale: 1) { s, _ in
            col().hidden(s.hidden).child(text(s.text).key("stream").reveal(wordFade: 1))
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "stream" }?.nodeId)
        rt.update(at: 0.1) { s, _ in s.text += " two" }
        _ = rt.frame(at: 0.1)
        #expect(rt.wordRevealStore.phases[id]?.isFading == true)
        rt.update(at: 0.2) { s, _ in s.hidden = true }
        _ = rt.frame(at: 0.2)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: 7) == true)
        rt.update(at: 0.3) { s, _ in s.hidden = false; s.text += " three" }
        _ = rt.frame(at: 0.3)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: 13) == true)
    }

    @Test func remountsLandButAnAppendInsideTheMountedRowFades() throws {
        let rt = Runtime(state: false, viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
            col().key("viewport").sizeFull().scrollY(stickBottom: false)
                .child(col().key("list").wFull()
                    .virtualRows(300, 25, key: { _, i in "r\(i)" }) { appended, i in
                        col().wFull().h(25).child(text(i == 100 && appended ? "old new" : "old")
                            .key("text\(i)").reveal(wordFade: 0.25))
                    })
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "text100") == nil)
        rt.update(at: 0.1) { _, tx in tx.scrollToInstant("viewport", x: 0, y: 2500) }
        _ = rt.frame(at: 0.1)
        let id = try #require(rt.flatNodes.first { $0.key == "text100" }?.nodeId)
        #expect(rt.wordRevealStore.phases[id]?.caughtUp(endBytes: 3) == true)
        rt.update(at: 0.15) { s, _ in s = true }
        _ = rt.frame(at: 0.15)
        #expect(rt.wordRevealStore.phases[id]?.fade?.firstFadingByte == 4)
    }
}
