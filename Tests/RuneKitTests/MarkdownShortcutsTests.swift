import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown inline keycaps")
struct MarkdownShortcutsTests {
    private let kit = Kit.neutral(dark: true)

    private final class Selection: @unchecked Sendable {
        private let lock = NSLock()
        private var rects: [[Float]] = []
        func set(_ rects: [[Float]]) { lock.withLock { self.rects = rects } }
        func get() -> [[Float]] { lock.withLock { rects } }
    }

    @Test func rendersOnlyUnambiguousChordsAndCopiesOriginalLabels() throws {
        let src = "Open `⌘⇧K › Composer chrome` or press `⌥⌘K`, `⌘⏎`, or `Esc`."
        let rt = Runtime(state: true, viewport: Vec2(560, 240), pixelScale: 2) { enabled, _ in
            let s = MarkdownStyle.neutral(dark: true).shortcutKeycaps(enabled)
            return col().w(560).child(Markdown(src).selectable().style(s).build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        let all = rt.elements()
        func labels(_ index: Int) -> [String] {
            all.filter { $0.path.contains("/@sc\(index)/@k") }.compactMap(\.text)
        }
        #expect(labels(0) == ["⌥", "⌘", "K"])
        #expect(labels(1) == ["⌘", "⏎"])
        #expect(labels(2) == ["ESC"])
        #expect(labels(3) == [])
        let expected = "Open ⌘⇧K › Composer chrome or press ⌥⌘K, ⌘⏎, or Esc."
        rt.update(at: 0.1) { _, tx in tx.selectAllText("md") }
        _ = rt.frame(at: 0.1)
        #expect(rt.selectedText() == expected)
        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: RuneKitTestKey.primaryMods()), at: 0.15)
        _ = rt.frame(at: 0.15)
        #expect(rt.clipboard.text == expected)
        rt.update(at: 0.2) { state, tx in state = false; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(!rt.elements().contains { !$0.exiting && $0.key == "sc0" })
        rt.update(at: 0.3) { _, tx in tx.selectAllText("md") }
        _ = rt.frame(at: 0.3)
        #expect(rt.selectedText() == expected)
    }

    @Test func strokeGroupsHaveMoreSpaceBetweenThem() throws {
        let rt = Runtime(state: "Press `⌘K ⌘S` to open shortcuts.", viewport: Vec2(420, 120), pixelScale: 2) { value, _ in
            Markdown(value).build(kit).key("md")
        }
        _ = rt.frame(at: 0)
        let keys = try (0..<4).map { i in
            try #require(rt.elements().first { $0.key == "k\(i)" }?.rect)
        }
        let gaps = (1..<4).map { i in keys[i][0] - keys[i - 1][0] - keys[i - 1][2] }
        #expect(abs(gaps[0] - gaps[2]) < 0.5)
        #expect(gaps[1] > gaps[0] + 2)
    }

    @Test func selectionDraggingAcrossEitherEdgeKeepsTheWholeShortcut() throws {
        let rt = Runtime(state: "Press `⌥⌘K` now", viewport: Vec2(320, 120), pixelScale: 2) { value, _ in
            col().w(320).child(Markdown(value).selectable().build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        let chip = try #require(rt.elements().first { $0.key == "sc0" }?.rect)
        let para = try #require(rt.elements().first { $0.text?.contains("Press") == true }?.rect)
        let cy = chip[1] + chip[3] * 0.5
        func drag(_ start: Float, _ end: Float, at t: Double) -> String? {
            rt.pointerDown(at: Vec2(start, cy), at: t)
            rt.pointerMove(to: Vec2(end, cy), at: t + 0.01)
            rt.pointerUp(at: Vec2(end, cy), at: t + 0.02)
            _ = rt.frame(at: t + 0.03)
            return rt.selectedText()
        }
        #expect(drag(chip[0] + 2, para[0] + para[2] - 1, at: 1) == "⌥⌘K now")
        #expect(drag(para[0] + 1, chip[0] + chip[2] - 2, at: 2) == "Press ⌥⌘K")
        #expect(drag(chip[0] + 2, chip[0] + chip[2] - 2, at: 3) == "⌥⌘K")
    }

    @Test func shortcutOnlySelectionCoversTheInlineBox() throws {
        for label in ["⌥⌘K", "Ctrl+Shift+P"] {
            let seen = Selection()
            let rt = Runtime(state: label, viewport: Vec2(320, 120), pixelScale: 2) { value, cx in
                seen.set(cx.selectionRects())
                return col().w(320).child(Markdown("`\(value)`").selectable().build(kit).key("md"))
            }
            _ = rt.frame(at: 0)
            let chip = try #require(rt.elements().first { $0.key == "sc0" }?.rect)
            rt.update(at: 0.1) { _, tx in tx.selectAllText("md") }
            _ = rt.frame(at: 0.1)
            _ = rt.frame(at: 0.2)
            #expect(rt.selectedText() == label)
            let rects = seen.get()
            #expect(rects.contains { $0[2] >= chip[2] - 1 && $0[3] >= chip[3] - 1 })
        }
    }

    @Test func waitsForClosingDelimiterAndPreservesLinkActivation() throws {
        struct State {
            var src = "Open `⌘⇧K"
            var opened = ""
        }
        let rt = Runtime(state: State(), viewport: Vec2(480, 120), pixelScale: 2) { state, _ in
            Markdown(state.src).streaming().onLink { (state: inout State, url: String) in state.opened = url }
                .build(kit)
        }
        _ = rt.frame(at: 0)
        #expect(!rt.elements().contains { !$0.exiting && $0.key == "sc0" })
        rt.update(at: 0.1) { state, tx in state.src += "`"; tx.instant() }
        _ = rt.frame(at: 0.1)
        #expect(rt.elements().contains { !$0.exiting && $0.key == "k2" })
        rt.update(at: 0.2) { state, tx in state.src = "See [`⌘⇧K`](https://example.com) for details."; tx.instant() }
        _ = rt.frame(at: 0.2)
        #expect(!rt.elements().contains { !$0.exiting && $0.key == "sc0" })
        let link = try #require(rt.elements().first { $0.key == "https://example.com" }?.rect)
        let center = Vec2(link[0] + link[2] * 0.5, link[1] + link[3] * 0.5)
        rt.pointerDown(at: center, at: 0.3)
        rt.pointerUp(at: center, at: 0.4)
        #expect(rt.state.opened == "https://example.com")
    }

    @Test func tableColumnsAndPartialHighlightsCoverTheWholeShortcut() throws {
        struct FindState {
            let src = "| Action | Key |\n|---|---|\n| Cancel | `Ctrl+Shift+Backspace` |"
            var full: [Float]?
            var partial: [Float]?
        }
        let rt = Runtime(state: FindState(), viewport: Vec2(520, 200), pixelScale: 2) { state, _ in
            let source = Markdown(state.src)
            let doc = source.highlight(source.find("Ctrl+Shift+Backspace"), .match().current(true).key("find-active"))
                .highlight(source.find("Shift"), .match().key("find-partial"))
            return col().key("vp").scroll().size(520, 200).child(doc.build(kit).key("md"))
        }
        _ = rt.frame(at: 0)
        rt.update(at: 0.1) { _, tx in
            tx.readHighlightsAfterLayout("vp", keys: ["find-active", "find-partial"]) { (state: inout FindState, batch, _) in
                state.full = batch.highlights[0]?.windowRect
                state.partial = batch.highlights[1]?.windowRect
            }
        }
        _ = rt.frame(at: 0.1)
        let full = try #require(rt.state.full)
        let partial = try #require(rt.state.partial)
        #expect(full[2] > 20 && full[3] > 10)
        #expect(abs(full[2] - partial[2]) < 0.5)
        let all = rt.elements()
        let box = try #require(all.first { $0.key == "sc0" })
        let mark = try #require(all.first { $0.role == .mark && $0.key == "find-active" })
        let cell = try #require(all.first { $0.path.hasSuffix("/@r0/@c1") })
        #expect(abs(mark.rect[2] - box.rect[2]) < 0.5)
        #expect(cell.rect[2] >= box.rect[2])
    }

    @Test func activeMatchesWinOverLaterPassiveMatchesAndDuplicateKeys() throws {
        let source = Markdown("Press `⌘K` or `⌘S`.")
        let active = Color(r: 0.95, g: 0.4, b: 0.1, a: 1)
        let passive = Color(r: 0.2, g: 0.2, b: 0.8, a: 1)
        let rt = Runtime(state: 0, viewport: Vec2(400, 120), pixelScale: 2) { _, _ in
            source.highlight(source.find("⌘K"), .match().bg(active).key("shared"))
                .highlight(source.find("⌘K"), .match().bg(passive))
                .highlight(source.find("⌘S"), .match().bg(passive).key("shared"))
                .build(kit)
        }
        _ = rt.frame(at: 0)
        let all = rt.elements()
        let cap = try #require(all.first { $0.path.hasSuffix("/@sc0/@k0") })
        #expect(cap.fill == active)
        #expect(all.first { $0.path.hasSuffix("/@sc1/@k0") }?.fill == passive)
    }

    @Test func transparentHighlightPreservesHeadingQuoteAndHeaderInk() throws {
        let heading = Color(r: 0.1, g: 0.7, b: 0.3, a: 1)
        let header = Color(r: 0.8, g: 0.2, b: 0.5, a: 1)
        let quote = Color(r: 0.2, g: 0.3, b: 0.5, a: 1)
        let style = MarkdownStyle.neutral(dark: true).headingColor(heading).tableHeaderText(header)
            .quote(.white, width: 2, pad: 12, text: quote)
        let rt = Runtime(state: false, viewport: Vec2(520, 400), pixelScale: 2) { custom, _ in
            let source = Markdown("# Use `⌘K`\n\n> Press `⌘B`\n\n| `Esc` |\n|---|\n| ok |")
            let highlight = MarkdownHighlight.match().bg(.white.alpha(0.2))
            return source.highlight(source.find("⌘K"), highlight)
                .highlight(source.find("⌘B"), highlight)
                .highlight(source.find("Esc"), highlight)
                .style(custom ? style.inlineCodeText(.black) : style).build(kit)
        }
        _ = rt.frame(at: 0)
        let all = rt.elements()
        #expect(all.first { $0.text == "K" }?.textColor == heading)
        #expect(all.first { $0.text == "B" }?.textColor == quote)
        #expect(all.first { $0.text == "ESC" }?.textColor == header)
        rt.update(at: 1) { state, tx in tx.instant(); state = true }
        _ = rt.frame(at: 1)
        #expect(rt.elements().first { $0.text == "K" }?.textColor == .black)
    }

    @Test func prohibitsCallerBoxesInsideShortcutsAndExcludesImageLabelsFromPlainRuns() throws {
        let src = "Read *![@handle](img.png)* then `Ctrl+K` ok"
        let slot = InlineBox(width: 30, height: 18)
        let doc: MarkdownView<Void> = Markdown(src).onInlineText { context, _ in
            let code = context.spans.first { $0.style == .code }!
            #expect(context.imageRanges == [5..<12])
            #expect(!context.isPlain(5..<12))
            #expect(!context.plainRuns().contains { $0.overlaps(5..<12) })
            var decor = InlineDecorations<Void>().withHighlights([]).withSpans([])
            decor.pushBoxReplacing(code.start..<code.end, slot: slot, child: text("wrong"))
            decor.pushBoxAt(code.start + 1, slot: slot, child: text("wrong"))
            decor.pushBoxAt(0, slot: slot, child: text("first"))
            decor.pushBoxReplacing(0..<4, slot: slot, child: text("replacement"))
            return decor
        }
        let root = doc.build(kit)
        func rich(_ node: El<Void>) -> El<Void>? {
            if node.richSpans != nil { return node }
            return node.children.lazy.compactMap(rich).first
        }
        let para = try #require(rich(root))
        let boxes = try #require(para._cold?.inlineBoxes)
        #expect(boxes.count == 3)
        #expect(boxes[0].child.plainText == "replacement")
        #expect(boxes[1].child.plainText == "first")
        #expect(boxes[2].child.keyId == "sc0")
    }
}
