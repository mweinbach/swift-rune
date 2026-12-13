import Testing
@testable import Rune

@Suite("Input model flags and custom caret geometry")
struct FieldModelFlagsTests {
    private final class Counts {
        var builds = 0
        var writes = 0
    }

    private struct Model {
        let first = Tracked(TextEdit("first", multiline: true))
        let secret = Tracked(TextEdit("second", multiline: true))
        let code = Tracked(TextEdit("code", multiline: true))
        let counts = Counts()
        var revealed = true
        var lineEnds = true
        var tick = 0

        var versions: [UInt64] { [first.version, secret.version, code.version] }
    }

    @Test func settledOverridesDoNotMutateTrackedEditors() {
        let initial = Model()
        initial.first.value.focused = true
        let rt = Runtime(state: initial, viewport: Vec2(320, 240), pixelScale: 1) { model, _ in
            let fields: El<Model> = regionWith("fields", inputs: [model.revealed, model.lineEnds]) {
                // The debug-only verifier deliberately invokes this closure
                // for each cache hit. It never publishes that probe.
                if MemoScope.current?.isVerificationDryRun != true { model.counts.builds += 1 }
                _ = model.first.value
                _ = model.secret.value
                _ = model.code.value
                return col().wFull()
                    .child(textInput(key: "first", \Model.first.value).singleLine().size(200, 28))
                    .child(textInput(key: "secret", \Model.secret.value).singleLine().size(200, 28)
                        .secure().revealed(model.revealed))
                    .child(textInput(key: "code", \Model.code.value).size(200, 28)
                        .lineHomeEnd(model.lineEnds))
            }
            return col().child(fields).child(text("tick \(model.tick)"))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.first.value.focused)
        #expect(!rt.state.first.value.multiline)
        #expect(rt.state.secret.value.isSecure)
        #expect(!rt.state.secret.value.multiline)
        #expect(rt.state.secret.value.isRevealed)
        #expect(rt.state.code.value.lineHomeEnd)
        let versions = rt.state.versions
        let builds = rt.state.counts.builds
        let cache = rt.memo.cacheCounts
        for i in 1...20 {
            rt.update { state, _ in state.tick += 1 }
            _ = rt.frame(at: Double(i) / 60)
        }
        #expect(rt.state.versions == versions)
        #expect(rt.state.counts.builds == builds)
        #expect(rt.memo.cacheCounts.misses == cache.misses)
        #expect(rt.memo.cacheCounts.hits == cache.hits + 20)
        #expect(!regionWarnings().contains(where: { $0.contains("fields") }))

        rt.update { state, tx in
            state.revealed = false
            state.lineEnds = false
            tx.focus("code")
        }
        _ = rt.frame(at: 0.5)
        #expect(!rt.state.first.value.focused)
        #expect(rt.state.code.value.focused)
        #expect(!rt.state.code.value.lineHomeEnd)
        #expect(!rt.state.secret.value.isRevealed)
        #expect(rt.state.secret.value.isSecure)
        let changed = rt.state.versions
        for i in 1...4 {
            rt.update { state, _ in state.tick += 1 }
            _ = rt.frame(at: 0.5 + Double(i) / 60)
        }
        #expect(rt.state.versions == changed)
    }

    @Test func omittedOverridesPreserveTheModelAndDoNotInvokeASetter() {
        let initial = Model()
        initial.first.value.lineHomeEnd = true
        initial.first.value.isRevealed = true
        let rt = Runtime(state: initial, viewport: Vec2(240, 60)) { _, _ in
            textInput(key: "input", editAccess(get: { state in state.first.value },
                set: { state, edit in
                    state.counts.writes += 1
                    state.first.value = edit
                })).size(180, 40)
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.counts.writes == 0)
        rt.update { _, tx in tx.focus("input") }
        _ = rt.frame(at: 0.02)
        let writes = rt.state.counts.writes
        #expect(writes == 1)
        rt.update { state, _ in state.tick += 1 }
        _ = rt.frame(at: 0.04)
        #expect(rt.state.counts.writes == writes)
        #expect(rt.state.first.value.lineHomeEnd)
        #expect(rt.state.first.value.isRevealed)
    }

    @Test func scalarGeometryHonorsCombiningMarksAndRejectsPartialUTF8() {
        let content = "a\u{301}😀b"
        let shared = 3
        let lines = [
            TextGeometryLine(range: 0..<shared, rect: [0, 4, 70, 13], carets: [0, 5, 6]),
            TextGeometryLine(range: shared..<8, rect: [0, 20, 70, 14], carets: [3, 17, 25])
        ]
        typealias G = TextGeometryLine
        #expect(G.caret(lines: lines, content: content, at: 1) == SIMD3(5, 4, 13))
        #expect(G.caret(lines: lines, content: content, at: 2) == nil)
        #expect(G.caret(lines: lines, content: content, at: shared) == SIMD3(3, 20, 14))
        #expect(G.caretEnd(lines: lines, content: content, at: shared) == SIMD3(6, 4, 13))
        #expect(G.caretEnd(lines: lines, content: content, at: 5) == nil)
        #expect(G.caret(lines: lines, content: content, at: 8) == SIMD3(25, 20, 14))
        #expect(G.caret(lines: lines, content: content, at: 9) == nil)
        #expect(G.caret(lines: lines, content: content, at: -1) == nil)
        #expect(G.visualLine(lines: lines, content: content, at: shared, affinity: .upstream)?.line == 0)
        #expect(G.visualLine(lines: lines, content: content, at: shared, affinity: .downstream)?.line == 1)
        #expect(InputMode.tel.asHTML() == "tel")
        #expect(Autofill.oneTimeCode.asHTML() == "one-time-code")
        #expect(Autofill.country.asHTML() == "country")
    }
}
