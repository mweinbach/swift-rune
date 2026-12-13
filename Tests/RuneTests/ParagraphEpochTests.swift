import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Paragraph identity across sibling commits")
struct ParagraphEpochTests {
    private struct Model {
        var tick = 0
        var code = "fn alpha() {\n    let x = 1;\n    x + 2\n}"
        var width: Float = 260
        var size: Float = 13
        var ink = Color.white
        var span = Color(r: 0.4, g: 0.7, b: 1, a: 1)
    }

    @Test func settledParagraphsReuseUntilLayoutOrInkChanges() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(360, 240), pixelScale: 1) { s, _ in
            let label: El<Model> = rich(s.code, [RichSpan(0..<2).color(s.span)])
                .key("code").wFull().font(TextStyle(size: s.size, weight: 400))
                .color(s.ink).wrap(.wrap).byLine()
            return col().sizeFull().child(col().key("card").w(s.width).child(label))
                .child(text("tick-\(s.tick)"))
        }
        var t = 0.0
        _ = rt.frame(at: t)
        func commit(_ change: (inout Model) -> Void, repaint: Bool = true) throws {
            rt.update { s, _ in change(&s) }
            t += 1.0 / 60
            _ = rt.frame(at: t)
            let node = try #require(rt.flatNodes.first { $0.key == "code" })
            let paragraphs = try #require(rt.nodeTextLayouts[node.nodeId]?.box.paragraphs)
            #expect(!paragraphs.waiting)
            #expect((node.damage == .repainted) == repaint)
        }
        try commit({ $0.tick += 1 }, repaint: false)
        try commit { $0.code = "fn beta() {\n    let x = 2;\n    x + 3\n}" }
        try commit { $0.width = 190 }
        try commit { $0.size = 16 }
        try commit { $0.ink = .black }
        try commit { $0.span = .black }
        try commit({ $0.tick += 1 }, repaint: false)
    }

    @Test func waitingParagraphsAreNeverCertifiedByUnrelatedCommits() throws {
        let doc = (0..<240).map { "let row_\($0) = \($0);" }.joined(separator: "\n")
        let rt = Runtime(state: 0, viewport: Vec2(480, 160), pixelScale: 1) { tick, _ in
            col().sizeFull()
                .child(text(doc).key("code").font(TextStyle(size: 13, lineHeight: 20).mono())
                    .w(460).wrap(.wrap).byLine())
                .child(text("tick-\(tick)"))
        }
        var t = 0.0
        func frame(_ waiting: Bool, repaint: Bool) throws -> ParagraphLayout {
            if t > 0 { rt.update { s, _ in s += 1 } }
            _ = rt.frame(at: t)
            t += 1.0 / 60
            let node = try #require(rt.flatNodes.first { $0.key == "code" })
            let paragraphs = try #require(rt.nodeTextLayouts[node.nodeId]?.box.paragraphs)
            #expect(paragraphs.waiting == waiting)
            #expect((node.damage == .repainted) == repaint)
            return paragraphs
        }
        _ = try frame(true, repaint: true)
        let pending = try frame(true, repaint: true)
        let node = try #require(rt.flatNodes.first { $0.key == "code" })
        let (filled, _) = try #require(rt.textSystem.fillParagraphs(pending, budget: .infinity,
            rows: (0, pending.height), reach: .infinity, field: node.nodeId.rawValue))
        #expect(filled.id != pending.id && !filled.waiting)
        let adopted = try frame(false, repaint: true)
        let settled = try frame(false, repaint: false)
        #expect(adopted.id == filled.id && settled.id == filled.id)
    }
}
