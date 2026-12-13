import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Bounded multiline elision")
struct BoundedElisionTests {
    private typealias Probe = BoundedElision
    private let font = TextStyle(size: 13, lineHeight: 16)

    private func bounded<T>(by limit: Int, _ run: () throws -> T) rethrows -> T {
        #if DEBUG
        let stats = Probe.Probes()
        let answer = try Probe.$probes.withValue(stats, operation: run)
        #expect(stats.layoutBytes < limit)
        #expect(stats.cutBytes < limit)
        return answer
        #else
        return try run()
        #endif
    }

    @Test func stopsAfterAWholeGraphemeBeyondTheLastBreak() {
        for (raw, expected) in [
            ("line0\nline1\nline2\nline3\nline4", "line0\nline1\nline2\nl"),
            ("a\r\nb\r\nc\r\n\r\nrest", "a\r\nb\r\nc\r\n\r\n"),
            ("a\nb\nc\ne\u{301}rest", "a\nb\nc\ne\u{301}"),
            ("a\u{2028}b\u{2028}c\u{2028}d", "a\u{2028}b\u{2028}c\u{2028}d"),
            ("a\u{b}b\u{c}c\u{85}👨‍👨‍👧rest", "a\u{b}b\u{c}c\u{85}👨‍👨‍👧"),
        ] {
            #expect(Probe.prefixBreak(raw, lines: 3, limit: raw.utf8.count) == expected.utf8.count)
        }
        #expect(Probe.prefixBreak("only\ntwo", lines: 3, limit: 100) == nil)
        #expect(Probe.prefixBreak("a\nb\nc\n", lines: 3, limit: 100) == nil)
        #expect(Probe.suffixBreak("a\nb\nc\nd\ne", lines: 2, floor: 0) == 4)
        #expect(Probe.suffixBreak("a\r\nb\r\nc\r\nd\r\ne\r\n\t", lines: 2, floor: 0) == 6)
        #expect(Probe.suffixBreak("one\ntwo", lines: 3, floor: 0) == nil)
    }

    @Test func neverBisectsClustersOrIndivisibleDecorations() {
        let content = "e\u{301} 👩‍👩‍👧‍👦 🇯🇵 a\r\nb"
        var start = 0
        for ch in content {
            let end = start + ch.utf8.count
            for i in (start + 1)..<end {
                #expect(Probe.boundary(content, i, forward: true) == end)
                #expect(Probe.boundary(content, i, forward: false) == start)
            }
            start = end
        }
        let ranges = font.noWrapRanges([9..<20, 4..<10])
        let label = "123456789 abcdefghijklmnop"
        #expect(Probe.edge(label, 5, forward: true, style: ranges, pills: []) == 20)
        #expect(Probe.edge(label, 18, forward: false, style: ranges, pills: []) == 4)
    }

    @Test func fixedTailSegmentsOnlyTheSuffix() throws {
        let suffix = "👩‍👩‍👧‍👦_e\u{301}.xlsx"
        let text = String(repeating: "a", count: 1_048_576) + suffix
        let offset = try bounded(by: 1024) {
            try #require(Probe.tailOffset(text, count: 8, style: font, pills: []))
        }
        #expect(offset == text.utf8.count - suffix.utf8.count)
        #expect(Probe.tailOffset("abc", count: 3, style: font, pills: []) == nil)
        #expect(Probe.tailOffset("abc", count: Int.max, style: font, pills: []) == nil)
        #expect(Probe.unbreakable("abc123def_456", at: 6, anywhere: false))
        #expect(!Probe.unbreakable("abc123def_456", at: 6, anywhere: true))
        for s in ["abc def", "abcdef ghi", "abcdef-ghi", "abc漢字"] {
            #expect(!Probe.unbreakable(s, at: 3, anywhere: false))
        }
    }

    private enum Mode: CaseIterable {
        case end, head, middle, fixed
    }

    private func label(_ content: String, width: Float, mode: Mode, lines: Int) -> El<Float> {
        let label: El<Float> = text(content).key("t").w(width).font(font).selectable().maxLines(lines)
        switch mode {
        case .end: return label
        case .head: return label.elideHead()
        case .middle: return label.elideMiddle()
        case .fixed: return label.elideMiddleWith(.tail(20).ellipsis("..."))
        }
    }

    private func runtime(_ content: String, width: Float, mode: Mode = .end, lines: Int = 3) -> Runtime<Float> {
        Runtime(state: width, viewport: Vec2(400, 400), pixelScale: 2) { width, _ in
            col().wFull().child(label(content, width: width, mode: mode, lines: lines))
        }
    }

    private struct Result {
        let shown: String
        let cut: TextElision
        let lines: Int
        let height: Float
    }

    private func read(_ runtime: Runtime<Float>, _ content: String) throws -> Result {
        let n = try #require(runtime.flatNodes.first { $0.key == "t" })
        let resolved = ElDisplayResolver.resolveText(el: n.el, rawText: n.el.plainText, isSecure: false)
        let shaped = resolved.shape(using: runtime.textSystem, maxWidth: n.targetRect.width,
                                    pixelScale: 2, emitGlyphs: false)
        let cut = try #require(shaped.elided)
        #expect(shaped.drawnText.utf8.elementsEqual(cut.drawnString(from: content).utf8))
        let sameText = runtime.element(byKey: "t")?.text?.utf8.elementsEqual(content.utf8) == true
        #expect(sameText)
        return Result(shown: shaped.drawnText, cut: cut, lines: shaped.lineCount, height: n.targetRect.height)
    }

    private func run(_ content: String, width: Float = 400, mode: Mode = .end, lines: Int = 3) throws -> Result {
        let rt = runtime(content, width: width, mode: mode, lines: lines)
        _ = rt.frame(at: 0)
        return try read(rt, content)
    }

    @Test func megabyteEndMatchesShortReference() throws {
        for (unit, count, limit) in [
            ("alpha beta gamma delta epsilon zeta eta theta ", 24, 16_384),
            ("a", 1000, 16_384),
            ("2026-12-11 INFO request ok\n", 10, 512),
            ("2026-12-11 INFO request ok\r\n", 10, 512)
        ] {
            let text = String(repeating: unit, count: 1_048_576 / unit.utf8.count + 1)
            let result = try bounded(by: limit) { try run(text) }
            let reference = try run(String(repeating: unit, count: count))
            #expect(result.shown == reference.shown)
            #expect(result.cut.head == reference.cut.head)
            #expect(result.cut.tail == text.utf8.count)
            #expect(result.lines == reference.lines)
            #expect(result.height == reference.height)
            if unit != "a" {
                #expect(result.lines == 3)
                #expect(result.height == 48)
            }
        }
    }

    @Test func headAndMiddleUseDisjointWindows() throws {
        func report(_ n: Int) -> String {
            "Start report header " + String(repeating: "segment ", count: n) + " final_budget_v3.xlsx"
        }
        let huge = report(131_072)
        for mode in [Mode.head, .middle, .fixed] {
            let result = try bounded(by: 16_384) { try run(huge, width: 260, mode: mode) }
            let reference = try run(report(85), width: 260, mode: mode)
            #expect(result.shown == reference.shown)
            #expect(result.lines == 3)
            #expect(result.shown.hasSuffix("final_budget_v3.xlsx"))
            #expect(result.shown.hasPrefix(mode == .head ? "…" : "Start report"))
        }
    }

    @Test func fixedTailStopsOnWhitespaceFollowingTheLastNewline() throws {
        let suffix = "final_budget_v3.xlsx"
        let huge = "line0\nline1\n   " + String(repeating: "padding ", count: 600) + suffix
        let result = try bounded(by: 1024) { try run(huge, width: 360, mode: .fixed, lines: 2) }
        let reference = try run("line0\nline1\n   padding padding " + suffix, width: 360, mode: .fixed, lines: 2)
        #expect(result.shown == "line0\nline1..." + suffix)
        #expect(result.shown == reference.shown)
        #expect(result.lines == 2)
    }

    @Test func cacheResizeAndSelectAllKeepAuthoredBytes() throws {
        let text = String(repeating: "alpha beta gamma delta epsilon zeta eta theta ", count: 23_000)
        let rt = runtime(text, width: 400)
        _ = rt.frame(at: 0)
        let first = try read(rt, text)
        let misses = rt.textSystem.shapeMissCount
        rt.invalidate(at: 0.1)
        _ = rt.frame(at: 0.1)
        #expect(rt.textSystem.shapeMissCount == misses)
        let resized = try bounded(by: 16_384) {
            rt.update(at: 0.2) { w, _ in w = 200 }
            _ = rt.frame(at: 0.2)
            return try read(rt, text)
        }
        #expect(resized.cut.head < first.cut.head)
        let p = Vec2(20, 8)
        rt.pointerMove(to: p, at: 0.5)
        rt.pointerDown(at: p, at: 0.5)
        rt.pointerUp(at: p, at: 0.5)
        _ = rt.frame(at: 1)
        _ = rt.keyDown(KeyEvent(key: .command("a"), mods: RuneTestKey.primaryMods()), at: 1.05)
        _ = rt.frame(at: 1.1)
        let sameSelection = rt.selectedText()?.utf8.elementsEqual(text.utf8) == true
        #expect(sameSelection)
    }

    @Test func oneGraphemeCanCrossTheWholeInitialProbe() throws {
        let cluster = "e" + String(repeating: "\u{301}", count: 4_000)
        let content = cluster + " " + String(repeating: "word ", count: 200_000)
        #expect(Probe.boundary(content, 850, forward: true) == cluster.utf8.count)
        #expect(Probe.boundary(content, 850, forward: false) == 0)
        let result = try bounded(by: 65_536) { try run(content, width: 280) }
        #expect(result.cut.head >= cluster.utf8.count)
        #expect(result.shown.utf8.starts(with: cluster.utf8))
        #expect(result.lines == 3)
    }

    @Test func mixedDirectionAndUnicodeAgreeWithFullProbe() throws {
        let system = TextSystem()
        var style = font
        style.wrap = .wrap
        style.maxLines = 3
        for unit in ["e\u{301}cole ", "👩‍👩‍👧‍👦 cafe\u{301} 🇯🇵 ", "שלום עולם בדיקה ארוכה של טקסט בעברית ",
                     "漢字仮名交じり文の折り返し確認テスト。", "שלום עולם 1234 בדיקה ABC-5678 טקסט 90 "] {
            let prefix = unit.hasPrefix("שלום") ? "(2026-12-11) [001] — " : ""
            let huge = prefix + String(repeating: unit, count: 1_048_576 / unit.utf8.count + 1)
            let result = bounded(by: 32_768) {
                system.shape(text: huge, style: style, maxWidth: 280, pixelScale: 2, emitGlyphs: false)
            }
            let cut = try #require(result.elided)
            #expect(result.lineCount == 3)
            #expect(Probe.boundary(huge, cut.head, forward: false) == cut.head)
            let reference = prefix + String(repeating: unit, count: 8192 / unit.utf8.count)
            var plain = style
            plain.maxLines = 0
            let full = system.shape(text: reference, style: plain, maxWidth: 280, pixelScale: 2, emitGlyphs: false)
            let (layout, expected) = system.computeClamped(
                authText: reference, pills: [], lines: 3, full: full, maxWPx: 560,
                scale: 2, style: style, marker: "…"
            ) { cut in
                system.shape(text: cut.drawnString(from: reference), style: plain,
                             maxWidth: 280, pixelScale: 2, emitGlyphs: false)
            }
            #expect(cut.head == expected.head)
            #expect(result.drawnText.utf8.elementsEqual(expected.drawnString(from: reference).utf8))
            for i in 0..<min(result.lineCount, layout.lineCount) {
                #expect(result.lineIsRTL(at: i) == layout.lineIsRTL(at: i))
                #expect(result.lineAdvancePx(at: i) == layout.lineAdvancePx(at: i))
            }
        }
    }
}
