#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Code source identity, display offsets and direction")
struct CodeEditorSourceTests {
    private let kit = Kit.neutral(dark: true)

    private struct SpanProbe: Sendable {
        var count: Int
        var hit: Bool
        var shared: Bool
        var limited: Bool
        var sourceBytes: Int
        var leasedBytes: Int
        var stats: (count: Int, bytes: Int, payload: Int, leased: Int)
        var remainingBytes: Int
    }

    private struct CacheProbe: Sendable {
        var initialGeneration = commitGeneration()
        var sources: [SpanProbe] = []
        var survivingLease: Int?
        var released = false
        var leaseAfterRest = 0
        var plainTags: [Bool] = []
        var plainCount = 0
        var customTag = false
        var customCount = 0
        var customBytes = 0
        var remainingBytes = 0
    }

    @Test func sharedSourceOwnerTracksOnlyTheColouredPrefix() async {
        let theme = SyntaxTheme.fromKit(kit)
        let example = String(repeating: "let value = 42;\n", count: 1200)
        let huge = String(repeating: "let long_line = 1234567890;\n", count: 5500)
        #expect(huge.utf8.count > Syntax.maxSourceBytes)
        // A rest hook keeps an event thread's latest live commit. Match the
        // Rust fixture's fresh thread, then assert on the Swift Testing task.
        #if os(WASI)
        let probe = Self.probeCache(theme, example, huge)
        #else
        let probe = await withCheckedContinuation { done in
            Thread.detachNewThread {
                done.resume(returning: Self.probeCache(theme, example, huge))
            }
        }
        #expect(probe.initialGeneration == 0)
        #endif
        #expect(probe.sources.count == 2)
        for entry in probe.sources {
            #expect(entry.count == 1)
            #expect(entry.hit)
            #expect(entry.shared)
            #expect(entry.limited)
            #expect(entry.leasedBytes == entry.sourceBytes)
            let stats = entry.stats
            #expect(stats.count == 1 && stats.bytes - stats.payload == entry.leasedBytes)
            #expect(stats.leased > stats.payload && stats.leased < entry.leasedBytes)
            #expect(entry.remainingBytes == 0)
        }
        #expect(probe.survivingLease == example.utf8.count)
        #expect(probe.released && probe.leaseAfterRest == 0)
        #expect(probe.plainTags == [true, true, true, true, true])
        #expect(probe.plainCount == 0)
        #expect(probe.customTag)
        #expect(probe.customCount == 1)
        #expect(probe.customBytes >= huge.utf8.count)
        #expect(probe.remainingBytes == 0)
    }

    nonisolated private static func probeCache(_ theme: SyntaxTheme, _ example: String, _ huge: String) -> CacheProbe {
        func endCommit() {
            #if os(WASI)
            // The single reactor has no fresh thread. Advance past its last use.
            CommitGenerationStore.increment()
            #endif
        }
        var probe = CacheProbe()
        endCommit()
        CodeEditorHighlight.restSpanCache()
        Syntax.restSyntaxCache()
        defer {
            CodeEditorHighlight.restSpanCache()
            Syntax.restSyntaxCache()
        }
        let highlighter = SyntaxHighlighter { _, _ in [SyntaxHighlight(range: 0..<3, paint: .kind(.keyword))] }
        func resolve(_ code: String) -> [RichSpan] {
            CodeEditorHighlight.resolveSpans(.syntax(highlighter), "rust", theme, code)
        }
        for source in [example, huge] {
            let first = resolve(source)
            let again = resolve(source == example ? source : source + "suffix")
            let syntax = highlighter.highlightWithSource(language: "rust", code: source).source
            let editor = CodeEditorHighlight.cachedSyntaxSource(highlighter, "rust", theme, source)
            let stats = CodeEditorHighlight.spanCacheStats
            endCommit()
            CodeEditorHighlight.restSpanCache()
            probe.sources.append(SpanProbe(
                count: first.count,
                hit: first.withUnsafeBufferPointer { a in again.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } },
                shared: syntax === editor, limited: syntax.source == Syntax.limitedSource(source),
                sourceBytes: syntax.source.utf8.count, leasedBytes: syntax.leasedBytes,
                stats: stats, remainingBytes: CodeEditorHighlight.spanCacheStats.bytes
            ))
        }
        weak var leased: SyntaxSharedSource?
        do {
            _ = resolve(example)
            leased = CodeEditorHighlight.cachedSyntaxSource(highlighter, "rust", theme, example)
        }
        endCommit()
        Syntax.restSyntaxCache()
        probe.survivingLease = leased?.leasedBytes
        CodeEditorHighlight.restSpanCache()
        probe.released = leased == nil
        probe.leaseAfterRest = CodeEditorHighlight.spanCacheStats.leased
        for tag: String? in [nil, "", "plain", "text", "log"] {
            probe.plainTags.append(CodeEditorHighlight.resolveSpans(nil, tag, theme, example).isEmpty)
        }
        probe.plainCount = CodeEditorHighlight.spanCacheStats.count
        probe.customTag = !CodeEditorHighlight.resolveSpans(nil, "blood", theme, example).isEmpty
        endCommit()
        CodeEditorHighlight.restSpanCache()
        let custom = CodeEditorHighlightSource.customSpans({ _ in [RichSpan(0..<3)] }, site: "test")
        probe.customCount = CodeEditorHighlight.resolveSpans(custom, nil, theme, huge).count
        probe.customBytes = CodeEditorHighlight.spanCacheStats.bytes
        endCommit()
        CodeEditorHighlight.restSpanCache()
        probe.remainingBytes = CodeEditorHighlight.spanCacheStats.bytes
        return probe
    }

    @Test func restRetainsTheLastWindowCommitUntilItsContentChanges() {
        let theme = SyntaxTheme.fromKit(kit)
        let highlighter = SyntaxHighlighter { _, _ in [SyntaxHighlight(range: 0..<3, paint: .kind(.keyword))] }
        let source = "let value = 1"
        let window = Runtime<Bool>(state: true, viewport: Vec2(120, 40)) { visible, _ in
            if visible {
                _ = CodeEditorHighlight.resolveSpans(.syntax(highlighter), "swift", theme, source)
            }
            return el()
        }
        func rest() {
            CodeEditorHighlight.restSpanCache()
            Syntax.restSyntaxCache()
        }
        _ = window.frame(at: 0)
        weak let owner = CodeEditorHighlight.cachedSyntaxSource(highlighter, "swift", theme, source)
        #expect(owner != nil)
        rest()
        #expect(owner?.source == source)
        #expect(CodeEditorHighlight.cachedSyntaxSource(highlighter, "swift", theme, source) === owner)
        window.update(at: 1) { visible, _ in visible = false }
        _ = window.frame(at: 1)
        rest()
        #expect(owner == nil)
        #expect(CodeEditorHighlight.cachedSyntaxSource(highlighter, "swift", theme, source) == nil)
    }

    @Test func syntaxAndSpanKeysWorkInEitherBuilderOrder() {
        struct Flavor: Hashable, CustomStringConvertible {
            var on: Bool
            var description: String { "Flavor" }
        }
        let text = "let x = 1;"
        func tokens(_ on: Bool, _ keyFirst: Bool) -> Color? {
            let provider = SyntaxHighlighter { _, source in
                [SyntaxHighlight(range: 0..<source.utf8.count, paint: .kind(on ? .keyword : .string))]
            }
            let base = CodeEditor<Void>(TextEdit(text))
            let key = Flavor(on: on)
            let ed = keyFirst ? base.highlightKey(key).highlighter(provider) : base.highlighter(provider).highlightKey(key)
            return ed.surface.spans(kit, source: text).first?.color
        }
        func custom(_ on: Bool, _ keyFirst: Bool) -> Color? {
            let tint = on ? kit.c.textBase : kit.c.borderFocus
            let callback: HighlightSpanFn = { _ in [RichSpan(0..<3).color(tint)] }
            let base = CodeEditor<Void>(TextEdit(text))
            let key = Flavor(on: on)
            func supplied(_ editor: CodeEditor<Void>) -> CodeEditor<Void> { editor.highlightSpans(callback) }
            let ed = keyFirst ? supplied(base.highlightKey(key)) : supplied(base).highlightKey(key)
            return ed.surface.spans(kit, source: text).first?.color
        }
        for keyFirst in [false, true] {
            #expect(tokens(true, keyFirst) != tokens(false, keyFirst))
            #expect(custom(true, keyFirst) == kit.c.textBase)
            #expect(custom(false, keyFirst) == kit.c.borderFocus)
        }
    }

    @Test func activeLineUsesProjectedAndCompositionOffsets() throws {
        var folded = TextEdit("top\nhidden1\nhidden2\nvisible")
        folded.setConcealed([4..<20])
        folded.setCaret(22)
        let rt = Runtime(state: folded, viewport: Vec2(340, 220)) { edit, cx in
            CodeEditor<TextEdit>(edit).width(300).onEdit(\.self).build(kit, cx: cx)
        }
        rt.frame(at: 0)
        func check(_ expected: String) throws {
            #expect(rt.element(byKey: "gutter-numbers")?.text == expected)
            let pane = try #require(rt.element(byKey: "code-pane")?.rect)
            let active = try #require(rt.element(byKey: "active-line")?.rect)
            #expect(abs(active[1] - pane[1] - CodeEditorLayout.padY - kit.ty.mono.resolvedLineHeight) < 0.5)
        }
        try check("1\n2")
        #expect(rt.accessibilityAction("input", .focus, at: 0.1))
        rt.update { edit, _ in
            edit.setConcealed([])
            edit.replaceText("first\nlast")
            edit.setCaret(5)
            edit.setPreedit("\ninserted", cursor: 9..<9)
        }
        rt.frame(at: 0.2)
        try check("1\n2\n3")
        let plain = CodeEditorGutterPlan.build("a\nb\nc", kit.ty.mono, 2, nil)
        let bare = CodeEditorGutterPlan.build("a\nb\nc", kit.ty.mono, 2, nil, formatNumbers: false)
        #expect(bare.gutterText.isEmpty && bare.activeY == plain.activeY && bare.activeH == plain.activeH)
    }

    @Test(arguments: [false, true])
    func rtlHostDoesNotMirrorCodeOrItsGutter(_ editable: Bool) throws {
        let text = "fn main() {\n    let x = 1;\n}"
        struct State { var rtl = false; var edit: TextEdit }
        let rt = Runtime(state: State(edit: TextEdit(text)), viewport: Vec2(360, 180)) { s, cx in
            let code: El<State>
            if editable {
                code = CodeEditor<State>(s.edit).width(320).onEdit(\.edit).build(kit, cx: cx)
            } else {
                code = CodeView<State>(s.edit.text).width(320).build(kit)
            }
            return col().w(320).dir(s.rtl ? .rtl : .ltr).child(code)
        }
        let key = editable ? "input" : "code"
        let left = rt.frameSnapshot(at: 0).snapshot
        let leftGutter = try #require(rt.element(byKey: "gutter")?.rect)
        let leftText = try #require(rt.element(byKey: key)?.rect)
        rt.update { state, tx in state.rtl = true; tx.instant() }
        let right = rt.frameSnapshot(at: 0.1).snapshot
        let gutter = try #require(rt.element(byKey: "gutter")?.rect)
        let code = try #require(rt.element(byKey: key)?.rect)
        #expect(gutter[0] + gutter[2] <= code[0])
        #expect(abs(leftGutter[0] - gutter[0]) < 0.5)
        #expect(abs(leftText[0] - code[0]) < 0.5)
        let elements = rt.elements()
        let border = try #require(right.commands.compactMap { cmd -> PaintBorder? in
            if case let .border(border) = cmd, let index = border.elementIndex,
               elements[index].key == "gutter" { return border }
            return nil
        }.first)
        #expect(border.widths.y > 0 && border.widths.w == 0)
        func lines(_ frame: FrameSnapshot) -> [PaintTextRun] {
            frame.commands.compactMap { cmd in
                if case let .text(run) = cmd, run.key == key { run } else { nil }
            }
        }
        let a = lines(left), b = lines(right)
        #expect(a.count >= 3 && a.count == b.count)
        for (lhs, rhs) in zip(a, b) {
            #expect(lhs.display == rhs.display && lhs.bytes == rhs.bytes)
            #expect(!rhs.rtl && abs(lhs.baselineOrigin.x - rhs.baselineOrigin.x) < 0.5)
        }
    }
}
#endif
