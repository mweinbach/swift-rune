import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown streaming motion")
struct MarkdownStreamingMotionTests {
    private let kit = Kit.neutral(dark: true)

    private func document(_ source: String, motion: Bool) -> Runtime<String> {
        let rt = Runtime(state: source, viewport: Vec2(720, 800)) { text, _ in
            col().size(680, 800).child(Markdown(text).streaming().streamingMotion(motion).build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func append(_ source: String, to rt: Runtime<String>, at t: Double) {
        rt.update(at: t) { text, _ in text += source }
        _ = rt.frame(at: t)
    }

    private func assertStill(_ rt: Runtime<String>) {
        #expect(!rt.isAnimating)
        for el in rt.elements() where !el.exiting {
            #expect(!el.moving && !el.revealing, "\(el.path)")
            // Both motion settings now use the streaming diagram layout.
            // A piece starts at the origin of the diagram and carries its
            // authored offset, which also translates nested hover content.
            var target = el.target
            var cursor = rt.nodeByPath[el.path]
            while let index = cursor {
                let node = rt.flatNodes[index]
                target[0] += node.el.offset.x
                target[1] += node.el.offset.y
                cursor = node.parentIndex
            }
            for axis in 0..<4 {
                #expect(abs(el.rect[axis] - target[axis]) < 0.01, "\(el.path) [\(axis)]")
            }
        }
    }

    @Test func quietDiagramsHoldPartialSourceAndSettleImmediately() {
        for motion in [false, true] {
            let rt = document("```mermaid\nflowchart TD\n", motion: motion)
            func keys() -> Set<String> { Set(rt.elements().filter { !$0.exiting }.compactMap(\.key)) }
            #expect(keys().isDisjoint(with: ["source", "diagram", "card"]))
            append("  A[Start] --> B[Next]\n", to: rt, at: 1.0 / 60)
            #expect(keys().contains("card") && keys().contains("diagram"))
            #expect(!keys().contains("source"))
            if !motion { assertStill(rt) } else { #expect(rt.isAnimating) }
            append("  B --> C[Final]\n", to: rt, at: 2.0 / 60)
            if !motion { assertStill(rt) } else { #expect(rt.isAnimating) }
            append("```\n", to: rt, at: 3.0 / 60)
            if !motion { assertStill(rt) } else { #expect(rt.isAnimating) }
        }
    }

    @Test func quietTailUsesIncrementalMemoAndKeepsCodeHighlighting() {
        let source = (0..<70).map { "Settled paragraph \($0)\n\n" }.joined() + "Draft"
        let rt = document(source, motion: false)
        Markdown.resetBlockBuilds()
        append(" another word", to: rt, at: 1.0 / 60)
        #expect(Markdown.blockBuilds == 0)
        assertStill(rt)
        append("\n\n| Pending |", to: rt, at: 2.0 / 60)
        assertStill(rt)
        let code = document("```rust\nlet i = 0;\n", motion: false)
        append("let j = 1;\n", to: code, at: 1.0 / 60)
        assertStill(code)
        let spans = code.flatNodes.flatMap { $0.el.richSpans ?? [] }
        #expect(Set(spans.compactMap(\.color)).count > 1)
        append("```\n", to: code, at: 2.0 / 60)
        assertStill(code)
    }

    @Test func cacheKeyChangesWhenStreamingMotionToggles() {
        for streaming in [false, true] {
            let rt = Runtime(state: true, viewport: Vec2(400, 600)) { motion, _ in
                col().wFull().child(Markdown("First paragraph.\n\nLast paragraph.")
                    .streaming(streaming).streamingMotion(motion).build(kit))
            }
            Markdown.withRenderCounter { counter in
                _ = rt.frame(at: 0)
                #expect(counter.take() > 0)
                Markdown.resetBlockBuilds()
                rt.update(at: 0.1) { motion, _ in motion = false }
                _ = rt.frame(at: 0.1)
                #expect(counter.take() > 0)
                if streaming { #expect(Markdown.blockBuilds > 0) }
            }
        }
    }

    @Test func openTableOnlyAccountsForSettledRowsAndHonorsColumnMotion() throws {
        for motion in [false, true] {
            let rt = document("| A | B |\n|---|---|\n| xxxxxxxxxxxxxxxxxxxxxxxxxxxx | y", motion: motion)
            func column() throws -> ElementInfo {
                try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix("/@th/@c0") })
            }
            let open = try column().rect[2]
            append("\n| z | w", to: rt, at: 1.0 / 60)
            let settled = try column().target[2]
            #expect(settled > open + 40)
            if motion { #expect(rt.isAnimating) }
            else { assertStill(rt) }
        }
    }

    @Test(arguments: [false, true])
    func growthClampOnlyAffectsMotionEnabledCodeAndDiffCards(reference: Bool) throws {
        for motion in [false, true] {
            for lang in ["rust", "diff"] {
                let line = lang == "rust" ? "let row" : "+let row"
                let initial = "```\(lang)\n\(line)_0 = 0;\n"
                let rt = Runtime(state: initial, viewport: Vec2(520, 800), pixelScale: 1) { source, _ in
                    col().size(480, 800).growth().child(col().key("row").wFull().streaming()
                        .child(Markdown(source).streaming().streamingMotion(motion).build(kit).key("md")))
                }
                func cards(_ time: Double) -> [SIMD4<Float>] {
                    if reference {
                        return rt.frame(at: time).primitives.filter { $0.kind == .roundedRect }.map(\.rect)
                    }
                    return rt.renderFrame(at: time).instances.filter { $0.params.y == KIND_RECT }.map(\.rect)
                }
                _ = cards(0)
                let added = (1..<20).map { "\(line)_\($0) = \($0);\n" }.joined()
                rt.update(at: 1.0 / 60) { source, _ in source += added }
                let rects = cards(1.0 / 60)
                let box = try #require(rt.elements().first { !$0.exiting && $0.role == .code }?.rect)
                let paint = try #require(rects.first {
                    abs($0.x - box[0]) < 1
                        && abs($0.y - box[1]) < 1 && abs($0.z - box[2]) < 1
                })
                if motion { #expect(paint.w < box[3] - 20) }
                else { #expect(abs(paint.w - box[3]) < 1) }
            }
        }
    }
}
