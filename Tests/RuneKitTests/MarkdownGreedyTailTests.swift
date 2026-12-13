import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown keeps the active paragraph stable when streaming settles")
struct MarkdownGreedyTailTests {
    private static let paragraph = "Locking lines while text streams in loses most of total-fit's advantage. Justification needs the whole paragraph, so finished text sets each paragraph with total-fit, and streaming text holds each paragraph until it ends, then reveals it line by line in its final positions."
    private static let earlier = "Earlier paragraphs already settled before the live tail began. Their line breaks come from the global total-fit solver and stay cached across subsequent streamed token appends."

    private struct State {
        var text = paragraph
        var stream = true
        var selectable = false
        var show = true
        var epoch: UInt64 = 8
    }

    private func greedy(_ rt: Runtime<State>) -> [Bool] {
        rt.flatNodes.compactMap { node in
            let style = node.el.textStyle
            guard node.el.richSpans != nil, style.align == .justified else { return nil }
            return !style.isTotalFit && node.el.isWrapGreedy
        }
    }

    private func update(_ rt: Runtime<State>, _ edit: (inout State) -> Void) {
        let now = rt.currentTime + 1.0 / 60
        rt.update(at: now) { state, tx in
            edit(&state)
            tx.instant()
        }
        _ = rt.frame(at: now)
    }

    @Test func onlyExplicitIdentitiesKeepTheirOpenTailWhenSettling() {
        let rt = Runtime(state: State(), viewport: Vec2(280, 2400)) { state, _ in
            let style = MarkdownStyle.neutral(dark: true)
            let md = Markdown(state.text).streaming(state.stream).justify()
            let key = StreamSourceKey(sourceID: 9002, epoch: state.epoch, len: Self.paragraph.utf8.count)
            return col().w(240)
                .child(md.render(style))
                .child(md.key("stream-key").render(style))
                .child(Markdown.forStream(key).streaming(state.stream).justify().renderStr(style, Self.paragraph))
                .child(md.blockKeys([(0, "stream-block")]).render(style))
                .child(Markdown(Self.paragraph).key("static-key").justify().selectable(state.selectable).render(style))
        }
        _ = rt.frame(at: 0)
        #expect(rt.element(byKey: "stream-key") != nil)
        #expect(greedy(rt) == [true, true, true, true, false])
        update(rt) { $0.stream = false; $0.selectable = true }
        #expect(greedy(rt) == [false, true, true, true, false])
        update(rt) { $0.text = Self.earlier }
        #expect(greedy(rt) == [false, false, true, false, false])
        update(rt) { $0.text = Self.paragraph; $0.epoch += 1 }
        #expect(greedy(rt) == [false, false, false, false, false])
    }

    @Test func unkeyedSiblingRemovalAndSameKeyInIndependentMemosDoNotBleed() {
        let rt = Runtime(state: State(), viewport: Vec2(280, 2400)) { state, _ in
            let style = MarkdownStyle.neutral(dark: true)
            let md = Markdown(state.text).justify()
            var root: El<State> = col().w(240)
            if state.show { root = root.child(md.streaming().render(style)) }
            return root
                .child(md.selectable(state.selectable).render(style))
                .child(memo("stream", deps: state.stream) {
                    col().wFull().child(md.key("document").streaming(state.stream).render(style))
                })
                .child(memo("settled", deps: state.selectable) {
                    col().wFull().child(md.key("document").selectable(state.selectable).render(style))
                })
        }
        _ = rt.frame(at: 0)
        #expect(greedy(rt) == [true, false, true, false])
        update(rt) { $0.show = false; $0.stream = false }
        #expect(greedy(rt) == [false, true, false])
        update(rt) { $0.selectable = true }
        #expect(greedy(rt) == [false, true, false])
    }

    @Test func aBlankLineAnEmptyDocumentOrASubsequentBlockCancelsActiveTail() {
        for suffix in ["\n\n", "\n\n---", "\n\n# Header", ""] {
            let rt = Runtime(state: State(), viewport: Vec2(280, 1000)) { state, _ in
                Markdown(state.text).key("doc").justify().streaming(state.stream).render(.neutral(dark: true))
            }
            _ = rt.frame(at: 0)
            #expect(greedy(rt) == [true])
            update(rt) { $0.text = suffix.isEmpty ? "" : Self.paragraph + suffix }
            update(rt) { $0.text = Self.paragraph; $0.stream = false }
            #expect(greedy(rt) == [false], "closing suffix \(suffix.debugDescription)")
        }
    }

    @Test func historyHasBoundedStorageAndUpdatesOneEntryPerDocument() {
        var history = MarkdownGreedyTail.History()
        for i in UInt64(0)..<129 { history.record(document: i, paragraph: i * 10) }
        #expect(history.entries.count == 128)
        #expect(history.paragraph(for: 0) == nil)
        #expect(history.paragraph(for: 128) == 1280)
        history.record(document: 1, paragraph: 999)
        #expect(history.entries.count == 128)
        #expect(history.paragraph(for: 1) == 999)
        history.remove(document: 1)
        #expect(history.paragraph(for: 1) == nil)
        history.record(document: 129, paragraph: 130)
        #expect(history.entries.count == 128)
    }

    @Test func activeMemoAndVirtualRowScopeMatchCachedIdentityAndSkipVerification() {
        #expect(memoBuildScope() == nil)
        MemoScope.enter(cache: MemoCache(), envHash: 1) {
            guard let scope = MemoScope.current else {
                Issue.record("No active scope")
                return
            }
            let outer = memoBuildScope()
            scope.prefixStack.append("a/b")
            let single = memoBuildScope()
            scope.prefixStack = ["a", "b"]
            let nested = memoBuildScope()
            scope.virtualRow = ("rows", "1")
            let rowOne = memoBuildScope()
            scope.virtualRow = ("rows", "2")
            let rowTwo = memoBuildScope()
            #expect(Set([outer, single, nested, rowOne, rowTwo]).count == 5)
            #expect(rowTwo == MemoDigestScope(.single(11), in: scope).parent)
            scope.isVerificationDryRun = true
            #expect(memoBuildScope() == nil)
            scope.isVerificationDryRun = false
        }
    }

    private struct Snapshot: Equatable {
        let root: [Float]
        let earlierLines: [Int]
        let tailLines: [Int]
        let codeCard: [Float]
        let clips: [SIMD4<Float>]
        let fades: [SIMD4<UInt32>]
        let layers: Int
    }

    private func snapshot(_ rt: Runtime<State>, scale: Float) throws -> Snapshot {
        let frame = rt.renderFrame(at: rt.currentTime)
        let points = try #require(rt.elements().first { !$0.exiting && $0.role == .code }?.rect)
        let code = points.map { $0 * scale }
        let glyphs = frame.instances.filter {
            $0.params.y == KIND_GLYPH && $0.rect.x >= code[0] - 1 && $0.rect.y >= code[1] - 1
            && $0.rect.x + $0.rect.z <= code[0] + code[2] + 1 && $0.rect.y + $0.rect.w <= code[1] + code[3] + 1
        }
        #expect(!glyphs.isEmpty)
        let expected = SIMD4<Float>(repeating: 10 * scale)
        #expect(glyphs.allSatisfy { unpackClipRadii($0.fade.w) == expected })
        func starts(_ key: String) throws -> [Int] {
            var result = [Int]()
            var index: Int? = 0
            while let at = index, result.count < 1_000 {
                let line = try #require(rt.textLine(key, byteOffset: at))
                result.append(line.start)
                index = line.next
            }
            #expect(result.count > 1 && result.count < 100)
            return result
        }
        return try Snapshot(root: #require(rt.element(byKey: "md")?.rect),
                            earlierLines: starts("b0"), tailLines: starts("b2"), codeCard: code,
                            clips: glyphs.map(\.clip), fades: glyphs.map(\.fade),
                            layers: frame.instances.filter { $0.params.y == KIND_LAYER }.count)
    }

    @Test(arguments: [Float(1), 2])
    func settlingPreservesLineStartsHeightAndRoundedCodeGlyphClips(scale: Float) throws {
        let source = "\(Self.earlier)\n\n```rust\nfn settle() -> usize {\n    42\n}\n```\n\n\(Self.paragraph)"
        func mount(stream: Bool) -> Runtime<State> {
            let rt = Runtime(state: State(text: source, stream: stream), viewport: Vec2(280, 2000), pixelScale: scale) { state, _ in
                let style = MarkdownStyle.neutral(dark: true).codeBlockRadius(10)
                return col().w(240).child(Markdown(state.text).key("md")
                    .streaming(state.stream).justify().render(style))
            }
            _ = rt.frame(at: 0)
            return rt
        }
        let rt = mount(stream: true)
        #expect(greedy(rt) == [false, true])
        let before = try snapshot(rt, scale: scale)
        update(rt) { $0.stream = false }
        #expect(greedy(rt) == [false, true])
        #expect(try snapshot(rt, scale: scale) == before)
        update(rt) { _ in }
        #expect(try snapshot(rt, scale: scale) == before)
        update(rt) { $0.text += "\n\n" }
        #expect(try snapshot(rt, scale: scale) == before)
        let other = mount(stream: false)
        #expect(greedy(other) == [false, false])
    }
}
