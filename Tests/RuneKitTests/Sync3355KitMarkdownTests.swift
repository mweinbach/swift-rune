import Foundation
import Testing
@testable import Rune
@testable import RuneKit

/// Upstream 21eaf61c6 `tests/markdown/markdown_missing_image.rs`: `Markdown::missing_image`
/// (`MissingImage::{Glyph, AltText, Hidden}`). swift-rune's Markdown has no picture loader
/// (`Markdown::images`), so the "ready picture still renders" halves are not portable.
@Suite("Sync3355 Kit Markdown MissingImage Tests")
@MainActor
struct Sync3355KitMarkdownMissingImageTests {
    struct State: Sendable {
        var src: String
        var mode: MissingImage
        var selectable = false
        var wrapAnywhere = false
        var streaming = false
    }

    private func run(_ s: State) -> Runtime<State> {
        let kit = Kit.neutral(dark: true)
        let rt = Runtime<State>(state: s, viewport: Vec2(480, 400), pixelScale: 1.0, systemDark: true) { s, _ in
            col().wFull().child(
                Markdown(s.src)
                    .missingImage(s.mode)
                    .selectable(s.selectable)
                    .wrapAnywhere(s.wrapAnywhere)
                    .streaming(s.streaming)
                    .build(kit)
                    .key("md")
            )
        }
        _ = rt.frame(at: 0.0)
        _ = rt.frame(at: 1.0 / 60.0)
        return rt
    }

    private func glyphChildren(_ rt: Runtime<State>, _ imagePath: String) -> [ElementInfo] {
        rt.elements().filter { $0.path.hasPrefix(imagePath) && $0.path != imagePath && $0.text == nil }
    }

    private func image(_ rt: Runtime<State>) -> ElementInfo? {
        rt.elements().first { $0.role == .image }
    }

    @Test("missing image glyph is default and alt text drops glyph and zoom cursor")
    func glyphIsDefaultAndAltTextDropsGlyphAndZoomCursor() throws {
        #expect(MissingImage.default == .glyph)
        #expect(Markdown("x").missingImageMode == .glyph)

        let src = "Before\n\n![Screenshot](docs/screenshot.png)\n\nAfter"

        // Default (Glyph): a 16x16 broken glyph child, alt text, role(.image), and ZoomIn cursor.
        let rtGlyph = run(State(src: src, mode: .glyph))
        let imgG = try #require(image(rtGlyph))
        #expect(imgG.label == "Screenshot")
        let glyphs = glyphChildren(rtGlyph, imgG.path)
        #expect(glyphs.count == 1, "Glyph mode draws the 16x16 broken-image glyph")
        if let g = glyphs.first {
            #expect(abs(g.rect[2] - 16) < 0.5 && abs(g.rect[3] - 16) < 0.5)
        }
        rtGlyph.pointerMove(to: Vec2(imgG.rect[0] + 8, imgG.rect[1] + imgG.rect[3] / 2), at: 0.05)
        _ = rtGlyph.frame(at: 0.06)
        #expect(rtGlyph.currentCursor() == .zoomIn)

        // AltText: keeps role(.image), label, alt text, and image block margins; drops glyph and ZoomIn.
        var altState = State(src: src, mode: .altText)
        altState.selectable = true
        let rtAlt = run(altState)
        let imgA = try #require(image(rtAlt))
        #expect(imgA.label == "Screenshot")
        #expect(glyphChildren(rtAlt, imgA.path).isEmpty, "AltText must draw no broken-image glyph")
        let altText = try #require(rtAlt.elements().first { $0.path.hasPrefix(imgA.path) && $0.text == "Screenshot" })
        #expect(abs(altText.rect[0] - imgA.rect[0]) < 0.5, "alt text starts at left edge with no glyph offset")
        #expect(abs(imgA.rect[1] - imgG.rect[1]) < 0.5, "image top margin preserved: \(imgA.rect[1]) vs \(imgG.rect[1])")
        let (ax, ay, aw, ah) = (altText.rect[0], altText.rect[1], altText.rect[2], altText.rect[3])
        rtAlt.pointerMove(to: Vec2(ax + aw / 2, ay + ah / 2), at: 0.05)
        _ = rtAlt.frame(at: 0.06)
        #expect(rtAlt.currentCursor() == .text, "AltText shows Text cursor when selectable, never ZoomIn")
        rtAlt.pointerMove(to: Vec2(imgA.rect[0] + imgA.rect[2] - 4, ay + ah / 2), at: 0.07)
        _ = rtAlt.frame(at: 0.08)
        #expect(rtAlt.currentCursor() != .zoomIn, "AltText must not show ZoomIn cursor")
    }

    @Test("missing image hidden omits the fallback")
    func hiddenOmitsFallback() {
        let rt = run(State(src: "![Hidden alt](x.png)", mode: .hidden))
        #expect(rt.elements().allSatisfy { $0.role != .image }, "Hidden omits role(.image)")
        #expect(rt.elements().allSatisfy { $0.text != "Hidden alt" })
        // Empty alt text draws nothing in every mode, as a browser leaves it out.
        for mode in MissingImage.allCases {
            let empty = run(State(src: "![](x.png)", mode: mode))
            #expect(empty.elements().allSatisfy { $0.role != .image }, "\(mode): empty alt draws nothing")
        }
    }

    @Test("missing image alt text supports selectable, wrap anywhere and memo invalidation")
    func altTextSelectableWrapAnywhereAndMemoInvalidation() throws {
        var st = State(src: "![ScreenshotAlt](x.png)", mode: .altText)
        st.selectable = true
        st.wrapAnywhere = true
        let rt = run(st)
        let board = Clipboard(kind: .memory)
        rt.useClipboard(board)
        let altEl = try #require(rt.elements().first { $0.text == "ScreenshotAlt" })
        let (x, y, w, h) = (altEl.rect[0], altEl.rect[1], altEl.rect[2], altEl.rect[3])
        rt.pointerMove(to: Vec2(x + 1, y + h / 2), at: 0.1)
        rt.pointerDown(at: Vec2(x + 1, y + h / 2), at: 0.1)
        rt.pointerMove(to: Vec2(x + w - 1, y + h / 2), at: 0.11)
        _ = rt.frame(at: 0.12)
        rt.pointerUp(at: Vec2(x + w - 1, y + h / 2), at: 0.13)
        _ = rt.frame(at: 0.14)
        _ = rt.keyDown(KeyEvent(key: .text("c"), mods: RuneKitTestKey.primaryMods()), at: 0.15)
        _ = rt.frame(at: 0.16)
        #expect((rt.copyRequest ?? board.readRich().content.text) == "ScreenshotAlt")

        // Toggling missingImage invalidates the whole-doc memo (streaming=false) and the
        // settled-block memo (streaming=true).
        for streaming in [false, true] {
            var s = State(src: "![Alt](x.png)\n\nTail", mode: .glyph)
            s.streaming = streaming
            let rt = run(s)
            let imgG = try #require(image(rt))
            #expect(glyphChildren(rt, imgG.path).count == 1)

            rt.update(at: 0.2) { s, tx in
                _ = tx.instant()
                s.mode = .altText
            }
            _ = rt.frame(at: 0.21)
            let imgA = try #require(image(rt))
            #expect(glyphChildren(rt, imgA.path).isEmpty, "streaming=\(streaming): Glyph -> AltText must invalidate memo")

            rt.update(at: 0.3) { s, tx in
                _ = tx.instant()
                s.mode = .hidden
            }
            _ = rt.frame(at: 0.31)
            #expect(rt.elements().allSatisfy { $0.role != .image }, "streaming=\(streaming): AltText -> Hidden must invalidate memo")
        }
    }
}

/// Upstream 0fe180b4b `markdown/cache.rs` tests: the 4-slot recent stream ring.
@Suite("Sync3355 Kit Markdown Stream Ring Tests")
struct Sync3355KitMarkdownStreamRingTests {
    private func doc(_ prefix: String) -> String {
        (0..<60).map { "\(prefix) line \($0) with **bold** and `code`.\n\n" }.joined()
    }

    private func prefix(_ s: String, _ n: Int) -> String {
        let bytes = Array(s.utf8)
        return String(decoding: bytes[0..<min(n, bytes.count)], as: UTF8.self)
    }

    @Test("RECENT is 4")
    func recentIsFour() {
        #expect(MarkdownDocCache.recentLimit == 4)
    }

    /// Two streams growing in turn each extend their own last block instead of making the other
    /// one parse whole: a recent ring of four holds both views' prefixes.
    @Test("two concurrent streams each keep extending their own parse")
    func twoConcurrentStreamsEachKeepExtendingTheirOwnParse() {
        let cache = MarkdownDocCache(budgetBytes: 4 << 20)
        let (a, b) = (doc("alpha"), doc("beta"))
        let (aLen, bLen) = (a.utf8.count, b.utf8.count)
        let step = 40
        var at = 0
        var chunks = 0
        while at < max(aLen, bLen) {
            at = min(at + step, max(aLen, bLen))
            chunks += 1
            let ap = cache.streamCachedWithMeta(prefix(a, min(at, aLen)), autolink: true).doc
            let bp = cache.streamCachedWithMeta(prefix(b, min(at, bLen)), autolink: true).doc
            if at >= aLen {
                #expect(ap.blocks == MarkdownParser.parseDocument(a).blocks, "alpha matches its whole parse")
            }
            if at >= bLen {
                #expect(bp.blocks == MarkdownParser.parseDocument(b).blocks, "beta matches its whole parse")
            }
        }
        let whole = cache.fullParseCount
        let tail = cache.incrementalExtendCount
        #expect(whole <= 4, "a few strings parse whole, not one per chunk: \(whole) of \(2 * chunks)")
        #expect(tail > 40, "both streams extend their own parse: \(tail) tail parses")
        let recent = cache.recentSources()
        #expect((2...4).contains(recent.count), "both streams keep a live prefix")
        if recent.count >= 2 {
            #expect(recent[0].utf8.count >= recent[1].utf8.count)
        }
    }

    @Test("the recent ring keeps only the newest four sources")
    func theRecentRingKeepsOnlyTheNewestFourSources() {
        let cache = MarkdownDocCache(budgetBytes: 4 << 20)
        for i in 0..<7 {
            _ = cache.streamCachedWithMeta("document \(i)\n\n- item", autolink: true)
        }
        let recent = cache.recentSources()
        #expect(recent.count == 4)
        #expect(recent.first == "document 6\n\n- item")
        #expect(recent.last == "document 3\n\n- item")
    }
}

/// Upstream d869c611b `markdown/perf_tests.rs`: frame memo keys keep settled code and Mermaid
/// blocks memoised across a streaming tail.
@Suite("Sync3355 Kit Markdown Frame Key Tests")
@MainActor
struct Sync3355KitMarkdownFrameKeyTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var code = 0
        private var diag = 0
        func hitCode() { lock.withLock { code += 1 } }
        func hitDiag() { lock.withLock { diag += 1 } }
        func take() -> (Int, Int) { lock.withLock { defer { code = 0; diag = 0 }; return (code, diag) } }
    }

    struct State: Sendable {
        var src: String
        var codeKey: UInt64 = 1
        var diagKey: UInt64 = 1
    }

    @Test("frame keys memoise settled code and mermaid blocks across a streaming tail")
    func frameKeysMemoiseSettledCodeAndMermaidBlocksAcrossStreamingTail() {
        let prefix = "```rust\nfn settled() -> usize { 42 }\n```\n\n"
            + "```mermaid\nflowchart LR\n  A[Start] --> B[End]\n```\n\n"
            + "Streaming tail: "
        let calls = Calls()
        let style = MarkdownStyle.fromKit(Kit.neutral(dark: true))
        let rt = Runtime<State>(state: State(src: prefix), viewport: Vec2(720, 800), pixelScale: 1.0, systemDark: false) { s, _ in
            let md = Markdown(s.src)
                .style(style)
                .streaming(true)
                .codeFrame { (card: El<State>, _: MarkdownCodeFrameContext) in calls.hitCode(); return card }
                .codeFrameKey(s.codeKey)
                .diagramFrame { card, _ in calls.hitDiag(); return card }
                .diagramFrameKey(s.diagKey)
            return col().w(680).child(md.render(style).key("md"))
        }
        _ = rt.frame(at: 0.0)
        let first = calls.take()
        #expect(first == (1, 1), "first frame frames each block once: \(first)")

        // Appending tokens to the trailing paragraph must rebuild ZERO settled code/mermaid blocks.
        Markdown.resetBlockBuilds()
        rt.update(at: 1.0 / 60.0) { s, _ in s.src += "more words arriving " }
        _ = rt.frame(at: 1.0 / 60.0)
        #expect(Markdown.blockBuilds == 0, "settled code and mermaid blocks must stay memoised across streaming tokens")
        let tailCalls = calls.take()
        #expect(tailCalls == (0, 0), "\(tailCalls)")

        // Changing codeFrameKey invalidates ONLY the code block, leaving Mermaid cached.
        rt.update(at: 2.0 / 60.0) { s, _ in s.codeKey = 2 }
        _ = rt.frame(at: 2.0 / 60.0)
        let codeOnly = calls.take()
        #expect(codeOnly == (1, 0), "only code block should rebuild: \(codeOnly)")

        // Changing diagramFrameKey invalidates ONLY the Mermaid block, leaving code cached.
        rt.update(at: 3.0 / 60.0) { s, _ in s.diagKey = 2 }
        _ = rt.frame(at: 3.0 / 60.0)
        let diagOnly = calls.take()
        #expect(diagOnly == (0, 1), "only mermaid block should rebuild: \(diagOnly)")
    }

    @Test("a frame without a key still rebuilds every commit")
    func aFrameWithoutAKeyStillRebuilds() {
        let calls = Calls()
        let style = MarkdownStyle.fromKit(Kit.neutral(dark: true))
        let rt = Runtime<State>(state: State(src: "```rust\nfn a() {}\n```\n\nTail "), viewport: Vec2(720, 400), pixelScale: 1.0, systemDark: false) { s, _ in
            let md = Markdown(s.src)
                .style(style)
                .streaming(true)
                .codeFrame { (card: El<State>, _: MarkdownCodeFrameContext) in calls.hitCode(); return card }
            return col().w(680).child(md.render(style).key("md"))
        }
        _ = rt.frame(at: 0.0)
        _ = calls.take()
        rt.update(at: 0.1) { s, _ in s.src += "word " }
        _ = rt.frame(at: 0.1)
        #expect(calls.take().0 == 1, "an unkeyed code frame cannot be memoised")
    }
}
