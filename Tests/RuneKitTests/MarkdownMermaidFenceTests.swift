import Testing
import Rune
import RuneKit

@MainActor
@Suite("Mermaid fences in streamed Markdown")
struct MarkdownMermaidFenceTests {
    private let first = "```mermaid\nflowchart TD\n  A[Start] --> B[Next]\n"

    private struct Doc {
        var source: String
        var motion = false
        var streaming = true
        var limit = 3
    }

    private func document(_ doc: Doc) -> Runtime<Doc> {
        let rt = Runtime(state: doc, viewport: Vec2(720, 800)) { state, _ in
            let style = MarkdownStyle.neutral(dark: true).diagramMaxItems(state.limit)
            return col().w(680).child(Markdown(state.source).streaming(state.streaming)
                .streamingMotion(state.motion).key("doc").render(style).key("md"))
        }
        _ = rt.frame(at: 0)
        return rt
    }

    private func keys<S>(_ rt: Runtime<S>) -> Set<String> {
        Set(rt.elements().filter { !$0.exiting }.compactMap(\.key))
    }

    private func tick(_ rt: Runtime<Doc>, _ body: (inout Doc) -> Void) {
        let t = rt.currentTime + 1.0 / 60
        rt.update(at: t) { state, _ in body(&state) }
        _ = rt.frame(at: t)
    }

    @Test(arguments: [false, true])
    func cardHoldsThroughAFailingLineUntilClose(motion: Bool) throws {
        let rt = document(Doc(source: first, motion: motion))
        let before = try #require(rt.element(byKey: "diagram")?.target)
        #expect(keys(rt).isSuperset(of: ["n:A", "n:B", "card", "diagram"]))
        tick(rt) { $0.source += "  B --> C[Done]\n" }
        #expect(keys(rt).isSuperset(of: ["n:A", "n:B", "card", "diagram"]))
        #expect(keys(rt).isDisjoint(with: ["source", "n:C"]))
        #expect(rt.element(byKey: "diagram")?.target == before)
        if !motion {
            for _ in 0..<4 { _ = rt.frame(at: rt.currentTime + 1.0 / 120) }
            #expect(!rt.isAnimating)
            for el in rt.elements() where !el.exiting {
                #expect(!el.moving && !el.revealing)
                if el.key == "diagram" || el.key == "card" {
                    for i in 0..<4 { #expect(abs(el.rect[i] - el.target[i]) < 0.01) }
                }
            }
        }
        tick(rt) { $0.source += "```\n" }
        #expect(keys(rt).contains("source"))
        #expect(!keys(rt).contains("card"))
    }

    @Test func openStreamWithholdsOnlyIncompleteLines() {
        let unfinished = document(Doc(source: first + "  B --> C[Done]", limit: 400))
        #expect(!keys(unfinished).contains("n:C"))
        tick(unfinished) { $0.streaming = false }
        #expect(keys(unfinished).contains("n:C"))
        let single = document(Doc(source: "```mermaid\nflowchart TD; A", limit: 400))
        #expect(keys(single).isDisjoint(with: ["source", "card"]))
        tick(single) { $0.source += "\n" }
        #expect(keys(single).isSuperset(of: ["card", "n:A"]))
        let crlf = document(Doc(source: "```mermaid\r\nflowchart TD\r\n  A --> B\r\n"))
        #expect(keys(crlf).isSuperset(of: ["n:A", "n:B"]))
        tick(crlf) { $0.source += "  B --> C\r\n" }
        #expect(keys(crlf).isSuperset(of: ["n:A", "n:B"]))
        #expect(!keys(crlf).contains("n:C"))
        let unsupported = document(Doc(source: "```mermaid\nkanban\n A\n"))
        #expect(keys(unsupported).contains("source"))
        #expect(keys(unsupported).isDisjoint(with: ["n:A", "card"]))
    }

    @Test func streamingMotionChangesTransitionsButNotDiagramGeometry() throws {
        let source = first + "  B --> C[Done]\n"
        let animated = document(Doc(source: source, motion: true, limit: 400))
        let still = document(Doc(source: source, motion: false, limit: 400))
        for step in 1...240 {
            _ = animated.frame(at: Double(step) / 120)
            _ = still.frame(at: Double(step) / 120)
        }
        let target = try #require(animated.element(byKey: "diagram")?.target)
        #expect(still.element(byKey: "diagram")?.target == target)
        #expect(!still.isAnimating)
    }

    private struct Siblings {
        var a = "```mermaid\nflowchart TD\n  A1 --> B1\n"
        var b = "```mermaid\nflowchart TD\n  X2 --> Y2\n"
        var settled = false
    }

    @Test(arguments: [true, false])
    func unkeyedDocumentsStayIsolatedAcrossCacheHitsAndFenceClose(settled: Bool) {
        let rt = Runtime(state: Siblings(settled: settled), viewport: Vec2(720, 800)) { state, _ in
            let style = MarkdownStyle.neutral(dark: true).diagramMaxItems(3)
            var body: El<Siblings> = col().w(680)
            if state.settled {
                body = body.child(Markdown("# Notes\n\nCached plain sibling.\n").render(style))
            }
            return body
                .child(Markdown(state.a).streaming(true).streamingMotion(false).render(style))
                .child(Markdown(state.b + (state.settled ? "```\n" : ""))
                    .streaming(!state.settled).streamingMotion(false).render(style))
        }
        _ = rt.frame(at: 0)
        let expected = ["n:A1", "n:B1", "n:X2", "n:Y2"]
        #expect(keys(rt).isSuperset(of: expected))
        #expect(!keys(rt).contains("source"))
        rt.update(at: 0.1) { state, _ in
            state.a += "  B1 --> C1\n"
            if !state.settled { state.b += "  Y2 --> Z2\n" }
        }
        _ = rt.frame(at: 0.1)
        #expect(keys(rt).isSuperset(of: expected))
        #expect(keys(rt).isDisjoint(with: ["source", "n:C1", "n:Z2"]))
        rt.update(at: 0.2) { state, _ in state.a += "```\n" }
        _ = rt.frame(at: 0.2)
        #expect(keys(rt).isSuperset(of: ["source", "n:X2", "n:Y2"]))
        #expect(keys(rt).isDisjoint(with: ["n:A1", "n:B1", "n:C1", "n:Z2"]))
    }
}
