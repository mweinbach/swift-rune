import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Interactive Markdown inline boxes")
struct MarkdownInlineIntegrationTests {
    private let kit = Kit.neutral(dark: true)

    private static func token(_ needle: String, in text: String) -> Range<Int>? {
        guard let match = text.range(of: needle) else { return nil }
        let lo = text.utf8.distance(from: text.startIndex, to: match.lowerBound)
        return lo..<(lo + needle.utf8.count)
    }

    private func element<S>(_ rt: Runtime<S>, _ key: String) throws -> ElementInfo {
        try #require(rt.elements().first { !$0.exiting && $0.key == key })
    }

    private func copy<S>(_ rt: Runtime<S>, at t: Double) -> String? {
        rt.update(at: t) { _, tx in tx.selectAllText("md") }
        _ = rt.frame(at: t)
        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: RuneKitTestKey.primaryMods()), at: t + 0.001)
        _ = rt.frame(at: t + 0.002)
        return rt.clipboard.text
    }

    @Test func hitTestKeyboardTraversalAndHighlightsAcrossBlocks() throws {
        struct Model {
            var clicked: [String] = []
            var hovered = false
        }
        let source = "# Heading [H]\n\nClaim [1] in paragraph.\n\n- Bullet [L]\n\n> Quote [Q]\n"
        let rt = Runtime(state: Model(), viewport: Vec2(540, 360), pixelScale: 1) { _, _ in
            let md: MarkdownView<Model> = Markdown(source).selectable().onInlineText { context, content in
                var out = InlineDecorations<Model>()
                for tag in ["H", "1", "L", "Q"] {
                    guard let range = Self.token("[\(tag)]", in: content), context.isPlain(range) else { continue }
                    var button: El<Model> = row().key("pill-\(tag)").role(.button).label("Citation \(tag)")
                        .focusable().center().rounded(9).bg(.black)
                        .onPress { $0.clicked.append(tag) }
                        .child(text(tag).font(TextStyle(size: 11, weight: 600)))
                    if tag == "1" { button = button.onHoverChange { state, inside, _ in state.hovered = inside } }
                    let slot = InlineBox(width: 28, height: 18, align: .textCenter)
                    out.pushInlineBox(.replace(range, slot: slot, child: button).a11yExcludeReplaced(true))
                }
                if let match = Self.token("Claim", in: content) {
                    out.pushHighlight(TextHighlight(match, bg: .white, key: "claim"))
                }
                return out
            }
            return col().w(520).p(12).child(md.build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        let order = ["H", "1", "L", "Q"]
        var t = 0.0
        for tag in order {
            let button = try element(rt, "pill-\(tag)")
            #expect(button.role == .button)
            #expect(abs(button.rect[2] - 28) < 0.2 && abs(button.rect[3] - 18) < 0.2)
            t += 0.02
            _ = rt.keyDown(KeyEvent(key: .tab), at: t)
            _ = rt.frame(at: t)
            #expect(rt.elements().first(where: \.focused)?.key == "pill-\(tag)")
        }
        func center(_ tag: String) throws -> Vec2 {
            let b = try element(rt, "pill-\(tag)").rect
            return Vec2(b[0] + b[2] * 0.5, b[1] + b[3] * 0.5)
        }
        t += 0.02
        rt.pointerMove(to: try center("1"), at: t)
        _ = rt.frame(at: t)
        #expect(rt.state.hovered)
        for tag in order {
            let at = try center(tag)
            t += 0.02
            rt.pointerDown(at: at, at: t)
            rt.pointerUp(at: at, at: t + 0.001)
            _ = rt.frame(at: t + 0.002)
        }
        #expect(rt.state.clicked == order)
        let mark = try element(rt, "claim")
        #expect(mark.role == .mark)
        #expect(mark.rect[2] > 15 && mark.rect[3] > 8)
    }

    @Test func replacingBoxesRespectCopyPolicyAndInsertionAtEnd() throws {
        let rt = Runtime(state: true, viewport: Vec2(500, 140), pixelScale: 1) { include, _ in
            let md: MarkdownView<Bool> = Markdown("Alpha [1] beta").selectable().onInlineText { _, text in
                let slot = InlineBox(width: 22, height: 16, align: .textCenter)
                return InlineDecorations()
                    .withInlineBox(.replace(6..<9, slot: slot, child: el().key("rep").bg(.white)).copyReplaced(include))
                    .withBoxAt(text.utf8.count, slot: InlineBox(width: 14, height: 14, align: .textCenter),
                               child: el().key("badge").bg(.black))
            }
            return col().w(480).child(md.build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        let pill = try element(rt, "rep").rect
        let badge = try element(rt, "badge").rect
        #expect(badge[0] > pill[0] + pill[2])
        #expect(copy(rt, at: 0.01) == "Alpha [1] beta")
        rt.update(at: 0.03) { include, _ in include = false }
        _ = rt.frame(at: 0.03)
        #expect(copy(rt, at: 0.04) == "Alpha  beta")
    }

    @Test func mixedShortcutLinksFindMarkersAndDecorations() throws {
        let source = "Press `⌘K` then check @410/8 and [1] for details."
        let rt = Runtime(state: source, viewport: Vec2(560, 160), pixelScale: 1) { value, _ in
            let hits = Markdown.find(value, "details", .sensitive).flatMap { $0 }
            let md: MarkdownView<String> = Markdown(value).selectable().highlight(hits, .match().current(true).key("details"))
                .textLinks(1) { run in
                    guard let r = Self.token("@410/8", in: run) else { return [] }
                    return [.init(r, "parcel:410/8")]
                }.onInlineText { ctx, text in
                    var out = InlineDecorations<String>()
                    if let r = Self.token("@410/8", in: text) { #expect(!ctx.isPlain(r)) }
                    if let r = Self.token("[1]", in: text), ctx.isPlain(r) {
                        out.pushBoxReplacing(r, slot: InlineBox(width: 24, height: 16, align: .textCenter),
                                             child: el().key("citation").bg(.white))
                    }
                    if let r = Self.token("Press", in: text) {
                        out.pushHighlight(TextHighlight(r, bg: .white, key: "press"))
                    }
                    return out
                }
            return col().w(560).child(md.build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        #expect(rt.elements().contains { $0.path.contains("/@sc0/@k0") })
        _ = try element(rt, "citation")
        let keys = Set(rt.elements().filter { $0.role == .mark }.compactMap(\.key))
        #expect(keys.isSuperset(of: ["details", "press"]))
        #expect(copy(rt, at: 0.01) == "Press ⌘K then check @410/8 and [1] for details.")
    }
}
