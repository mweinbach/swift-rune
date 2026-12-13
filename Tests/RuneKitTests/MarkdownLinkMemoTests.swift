// crates/rune-kit-core/src/markdown/perf_tests.rs
import Rune
import Testing
@testable import RuneKit

@MainActor
@Suite("Markdown callback identity and settled caches", .serialized)
struct MarkdownLinkMemoTests {
    private let address = "https://docs.example.test/guide"

    @Test func linkHandlersMemoizeIndependentlyOfKeyOrder() {
        let pure = Markdown("").onLink(pure: { (_: inout Int, _, _) in })
            .onLinkSecondary(pure: { _, _, _, _ in }).onLinkHover(pure: { _, _, _, _ in })
        #expect(pure.canMemoLinks(hasLinks: true))

        let tag = 12
        let press = Markdown("").onLink { (state: inout Int, _) in state = tag }
        let secondary = Markdown("").onLinkSecondary { (state: inout Int, _, _, _) in state = tag }
        let hover = Markdown("").onLinkHover { (state: inout Int, _, _, _) in state = tag }
        for handler in [press, secondary, hover] {
            #expect(handler.canMemoLinks(hasLinks: false))
            #expect(!handler.canMemoLinks(hasLinks: true))
        }
        let after = press.onLinkKey(tag)
            .onLinkSecondary { state, _, _, _ in state = tag }.onLinkSecondaryKey(tag)
            .onLinkHover { state, _, _, _ in state = tag }.onLinkHoverKey(tag)
        let before = Markdown("").onLinkKey(tag).onLinkTx { (state: inout Int, _, _) in state = tag }
            .onLinkSecondaryKey(tag).onLinkSecondary { state, _, _ in state = tag }
            .onLinkHoverKey(tag).onLinkHover { state, _, _, _ in state = tag }
        #expect(before.canMemoLinks(hasLinks: true))
        #expect(after.canMemoLinks(hasLinks: true))
        #expect(!press.onLinkKey(tag).onLinkSecondary { state, _, _ in state = tag }.canMemoLinks(hasLinks: true))

        var assigned = after
        assigned.onLinkHandler = { state, _, _ in state = tag + 1 }
        #expect(!assigned.canMemoLinks(hasLinks: true))
        #expect(after.canMemoLinks(hasLinks: true))
    }

    private struct Model {
        var source = """
        Read [Docs](https://docs.example.test/guide) now.

        ## See [Spec](https://spec.example.test/v1)

        - Item with [Crate](https://crate.example.test/a)

        | Col | Destination Link |
        | --- | --- |
        | row | [Cell](https://cell.example.test/r) |


        """ + (4..<66).map { "Plain settled paragraph \($0).\n\n" }.joined() + "Streaming tail:"
        var press = 1
        var secondary = 1
        var hover = 1
        var help = 1
        var icon = 1
        var clicks: [String] = []
        var secondaries: [String] = []
        var hovers: [String] = []
    }

    private final class Driver {
        let rt: Runtime<Model>
        private var time = 0.0

        init(_ build: @escaping (Model) -> MarkdownView<Model>) {
            let style = MarkdownStyle.neutral(dark: true).linkIcons(14, 4)
            rt = Runtime(state: Model(), viewport: Vec2(720, 3200), reducedMotion: true) { state, _ in
                col().w(680).child(build(state).render(style).key("md"))
            }
            _ = rt.frame(at: 0)
        }
        func step() -> Double { time += 1.0 / 60.0; return time }
        func frame() { _ = rt.frame(at: step()) }
        func change(_ f: (inout Model) -> Void) {
            Markdown.resetBlockBuilds()
            Markdown.resetMemoLookups()
            rt.update(at: step()) { state, tx in f(&state); tx.instant() }
            frame()
        }
        func click(_ point: Vec2) {
            rt.pointerDown(at: point, at: step())
            rt.pointerUp(at: point, at: step())
            frame()
        }
        func secondary(_ point: Vec2) {
            rt.secondaryDown(at: point, at: step())
            rt.secondaryUp(at: point, at: step())
            frame()
        }
        func hover(_ point: Vec2) {
            rt.pointerMove(to: point, at: step())
            frame()
        }
    }

    @Test func changingAKeyInvalidatesOnlyTheChunkWithLinks() throws {
        let helpCalls = Markdown.UncachedRenderCounter()
        let iconCalls = Markdown.UncachedRenderCounter()
        let d = Driver { state in
            let p = state.press, s = state.secondary, h = state.hover, title = state.help, icon = state.icon
            return Markdown(state.source).streaming()
                .onLinkTx { (state: inout Model, url, _) in state.clicks.append("\(p):\(url)") }.onLinkKey(p)
                .onLinkSecondary { state, url, _, _ in state.secondaries.append("\(s):\(url)") }.onLinkSecondaryKey(s)
                .onLinkHover { state, url, _, _ in state.hovers.append("\(h):\(url ?? "")") }.onLinkHoverKey(h)
                .linkHelp { url in
                    helpCalls.increment()
                    return "help-v\(title):\(url)"
                }.linkHelpKey(title)
                .linkFavicon { _ in
                    iconCalls.increment()
                    return RGBA8Atlas(width: 2, height: 2, texels: Array(repeating: UInt8(icon), count: 16))
                }.linkFaviconKey(icon)
        }
        #expect(helpCalls.take() > 0)
        #expect(iconCalls.take() > 0)
        d.change { $0.source += " next token" }
        #expect(Markdown.blockBuilds == 0)
        #expect(Markdown.memoLookups == 4)
        #expect(helpCalls.take() == 0)
        #expect(iconCalls.take() == 0)
        let point = try d.rt.findClickPoint(address)
        d.click(point)
        d.secondary(point)
        d.hover(point)
        #expect(d.rt.state.clicks == ["1:\(address)"])
        #expect(d.rt.state.secondaries == ["1:\(address)"])
        #expect(d.rt.state.hovers.last == "1:\(address)")
        func title() -> String? { d.rt.elements().first { $0.key == address && $0.role == .link }?.help }
        #expect(title() == "help-v1:\(address)")

        for version in [\Model.press, \Model.secondary, \Model.hover, \Model.help, \Model.icon] {
            _ = helpCalls.take()
            _ = iconCalls.take()
            d.change { $0[keyPath: version] = 2 }
            // Only the first group of 32 blocks contains links. Its two
            // table rows may each need a separate memo entry.
            #expect((32...34).contains(Markdown.blockBuilds))
            if version == \Model.press {
                d.click(point)
                #expect(d.rt.state.clicks.last == "2:\(address)")
            } else if version == \Model.secondary {
                d.secondary(point)
                #expect(d.rt.state.secondaries.last == "2:\(address)")
            } else if version == \Model.hover {
                d.hover(Vec2(710, 3000))
                d.hover(point)
                #expect(d.rt.state.hovers.last == "2:\(address)")
            } else if version == \Model.help {
                #expect(helpCalls.take() > 0)
                #expect(title() == "help-v2:\(address)")
            } else {
                #expect(iconCalls.take() > 0)
            }
        }
    }
}

extension MarkdownLinkMemoTests {
    @Test func unkeyedHandlersObserveUpdatedCapturesOnEveryClick() throws {
        let d = Driver { state in
            let tag = state.press
            return Markdown("Read [Docs](https://docs.example.test/guide).\n\nTail")
                .streaming().onLink { (state: inout Model, url) in state.clicks.append("\(tag):\(url)") }
        }
        let point = try d.rt.findClickPoint(address)
        d.click(point)
        d.change { $0.press = 2 }
        d.click(point)
        #expect(d.rt.state.clicks == ["1:\(address)", "2:\(address)"])
    }

    @Test func usingAnotherHandlerAtTheSameKeyDoesNotReuseThePreviousCallback() throws {
        let d = Driver { state in
            let tag = state.secondary
            let source = Markdown(state.source).streaming().onLinkKey(tag).linkHelpKey(tag)
            if state.press == 1 {
                return source.onLinkTx { (state: inout Model, url, _) in state.clicks.append("A-\(tag):\(url)") }
                    .linkHelp { "Help A \($0)" }
            }
            return source.onLinkTx { (state: inout Model, url, _) in state.clicks.append("B-\(tag):\(url)") }
                .linkHelp { "Help B \($0)" }
        }
        let point = try d.rt.findClickPoint(address)
        d.click(point)
        d.change { $0.press = 2 }
        d.click(point)
        #expect(d.rt.state.clicks == ["A-1:\(address)", "B-1:\(address)"])
        #expect(d.rt.elements().first { $0.key == address && $0.role == .link }?.help == "Help B \(address)")
    }

    @Test func differentNoncapturingFunctionsHaveDifferentMemoKeys() throws {
        let d = Driver { state in
            let source = Markdown(state.source).streaming()
            if state.press == 1 {
                return source.onLink(pure: { (state: inout Model, url, _) in state.clicks.append("A:\(url)") })
            }
            return source.onLink(pure: { (state: inout Model, url, _) in state.clicks.append("B:\(url)") })
        }
        let point = try d.rt.findClickPoint(address)
        d.click(point)
        d.change { $0.source += " added" }
        #expect(Markdown.blockBuilds == 0)
        d.change { $0.press = 2 }
        d.click(point)
        #expect(d.rt.state.clicks == ["A:\(address)", "B:\(address)"])
    }

    @Test func streamingOpenCodeDoesNotEvictOrPopulateSettledSyntax() {
        let settled = "fn settled_cached_fn(n: usize) -> usize { n * 2 }"
        let fence = String(repeating: "\u{60}", count: 3)
        let start = "\(fence)rust\n\(settled)\n\(fence)\n\n\(fence)rust\n"
        let rt = Runtime(state: start, viewport: Vec2(720, 800), reducedMotion: true) { source, _ in
            let md: El<String> = Markdown(source).streaming().render(.neutral(dark: true))
            return col().w(680).child(md.key("md"))
        }
        _ = rt.frame(at: 0)
        let builtin = SyntaxHighlighter.builtin
        #expect(builtin.cacheContains(language: "rust", code: settled))
        let before = SyntaxHighlighter.cacheStats
        var t = 0.0
        func append(_ text: String) {
            t += 1.0 / 60.0
            rt.update(at: t) { source, _ in source += text }
            _ = rt.frame(at: t)
        }
        for i in 0..<24 {
            append("let v_\(i) = ")
            append("\(i) + 1;\n")
        }
        #expect(SyntaxHighlighter.cacheStats == before)
        #expect(builtin.cacheContains(language: "rust", code: settled))
        let finishing = (0..<24).map { "let v_\($0) = \($0) + 1;" }.joined(separator: "\n")
        #expect(!builtin.cacheContains(language: "rust", code: finishing))
        append(fence + "\n")
        #expect(builtin.cacheContains(language: "rust", code: finishing))
        #expect(SyntaxHighlighter.cacheStats.0 == before.0 + 1)
    }
}
