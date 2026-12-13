import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown inline decoration memoization")
struct MarkdownInlineMemoTests {
    private let kit = Kit.neutral(dark: true)

    private static func citation(_ text: String) -> Range<Int>? {
        guard let match = text.range(of: "[1]") else { return nil }
        let lo = text.utf8.distance(from: text.startIndex, to: match.lowerBound)
        return lo..<(lo + 3)
    }

    @Test func dynamicUnkeyedBoxesInvalidateTableWidths() throws {
        let source = "| Label | Badge |\n|---|---|\n| Row | [1] |"
        let rt = Runtime(state: Float(96), viewport: Vec2(520, 200), pixelScale: 1) { width, _ in
            let md: MarkdownView<Float> = Markdown(source).onInlineText { ctx, text in
                var out = InlineDecorations<Float>()
                if ctx.kind == .tableCell, let bytes = Self.citation(text) {
                    out.pushBoxReplacing(bytes, slot: InlineBox(width: width, height: 18, align: .textCenter),
                                         child: el().key("table-pill").bg(.white))
                }
                return out
            }
            return col().w(520).child(md.build(kit).key("md"))
        }
        func check(_ t: Double, _ width: Float) throws {
            _ = rt.frame(at: t)
            let cell = try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix("/@r0/@c1") })
            let pill = try #require(rt.elements().first { !$0.exiting && $0.key == "table-pill" })
            #expect(abs(pill.rect[2] - width) < 0.2)
            #expect(cell.rect[2] >= width)
        }
        try check(0, 96)
        rt.update(at: 0.01) { width, _ in width = 180 }
        try check(0.01, 180)
    }

    @Test func keyedAndPureDecorationsMemoizeSettledChunks() throws {
        struct Model {
            var source: String
            var active = 1
        }
        for pure in [false, true] {
            let initial = (0..<32).map { "Settled \($0) with citation [1].\n\n" }.joined() + "Live tail"
            let calls = Markdown.UncachedRenderCounter()
            let rt = Runtime(state: Model(source: initial), viewport: Vec2(800, 600), pixelScale: 1) { state, _ in
                let config = Markdown(state.source).streaming().autolink(false).reveal(0)
                let md: MarkdownView<Model>
                if pure {
                    md = config.onInlineText(pure: { ctx, text in
                        var out = InlineDecorations<Model>()
                        if let r = Self.citation(text), ctx.isPlain(r) {
                            out.pushBoxReplacing(r, slot: InlineBox(width: 20, height: 16, align: .textCenter),
                                                 child: el().key("cite").bg(.black))
                        }
                        return out
                    })
                } else {
                    let active = state.active
                    md = config.onInlineTextKey(active).onInlineText { ctx, text in
                        calls.increment()
                        var out = InlineDecorations<Model>()
                        if let r = Self.citation(text), ctx.isPlain(r) {
                            out.pushBoxReplacing(r, slot: InlineBox(width: 20, height: 16, align: .textCenter),
                                                 child: el().key("cite").bg(active == 1 ? .black : .white))
                        }
                        return out
                    }
                }
                return col().sizeFull().child(md.build(kit).key("md"))
            }
            _ = rt.frame(at: 0)
            Markdown.resetBlockBuilds()
            Markdown.resetMemoLookups()
            _ = calls.take()
            rt.update(at: 0.01) { state, tx in state.source += " growing"; tx.instant() }
            _ = rt.frame(at: 0.01)
            #expect(Markdown.blockBuilds == 0)
            #expect(Markdown.memoLookups == 1)
            if !pure { #expect(calls.take() == 1) }
            func first() throws -> ElementInfo {
                try #require(rt.elements().first { !$0.exiting && $0.path.hasSuffix("/@b0/@cite") })
            }
            let before = try first()
            #expect(before.fill == .black)
            if !pure {
                rt.update(at: 0.02) { state, tx in state.active = 2; tx.instant() }
                _ = rt.frame(at: 0.02)
                let after = try first()
                #expect(after.fill == .white)
            }
        }
    }

    @Test func differentHookCallSitesDoNotAliasWithTheSameCaptureKey() throws {
        let rt = Runtime(state: true, viewport: Vec2(200, 90)) { first, _ in
            let base = Markdown("See [1]").onInlineTextKey(1)
            let md: MarkdownView<Bool>
            if first {
                md = base.onInlineText { _, _ in
                    InlineDecorations().withBoxAt(7, slot: InlineBox(width: 8, height: 8), child: el().key("one"))
                }
            } else {
                md = base.onInlineText { _, _ in
                    InlineDecorations().withBoxAt(7, slot: InlineBox(width: 8, height: 8), child: el().key("two"))
                }
            }
            return md.build(kit)
        }
        _ = rt.frame(at: 0)
        #expect(rt.elements().contains { $0.key == "one" })
        rt.update(at: 0.01) { state, _ in state = false }
        _ = rt.frame(at: 0.01)
        #expect(rt.elements().contains { !$0.exiting && $0.key == "two" })
    }
}
