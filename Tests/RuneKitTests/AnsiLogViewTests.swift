#if !RuneKitCoreOnly || RuneKitAnsiLog
import Rune
import RuneKit
import Testing

@Suite struct AnsiLogViewTests {
    private let kit = Kit.neutral(dark: true)

    private func copy<S>(_ rt: Runtime<S>, key: String, at t: Double = 0.02) -> String? {
        rt.update(at: t) { _, tx in tx.selectAllText(key) }
        _ = rt.frame(at: t)
        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: RuneKitTestKey.primaryMods()), at: t + 0.001)
        _ = rt.frame(at: t + 0.002)
        return rt.clipboard.text
    }

    private func nodes<S>(_ root: El<S>, _ key: String) -> [El<S>] {
        var result = root.keyId == key ? [root] : []
        for child in root.children { result += nodes(child, key) }
        return result
    }

    @Test func unwrappedPaneSelectsOnlyDecodedContent() throws {
        let log = AnsiLog("\u{1b}[32mOK\u{1b}[0m build\n\u{1b}[33mWARN\u{1b}[0m unused var\n")
        let pane = AnsiLogView<Void>(log).lineNumbers().searchQuery("warn").activeMatch(0)
            .height(200).label("Build output").description("Validation").build(kit).key("ansi")
        #expect(pane.a11yRawRole == "log")
        let content = try #require(nodes(pane, "content").first)
        #expect(content.textHighlights == [kit.findHighlightColors().currentHighlight(9..<13)])
        #expect(nodes(pane, "gutter-numbers").first?.plainText == "1\n2")
        let rt = Runtime(state: (), viewport: Vec2(480, 240), pixelScale: 1) { _, _ in
            col().wFull().hFull().child(pane)
        }
        _ = rt.frame(at: 0)
        #expect(copy(rt, key: "ansi/scroll/body/scroll-x/pane/content") == "OK build\nWARN unused var\n")
    }

    @Test func wrappedGutterUsesStableRowsAndOneActiveMatch() throws {
        var log = AnsiLog(maxLines: 2)
        log.push("old\ncafé café\n\u{1b}[9;53;21mCAFE\u{1b}[0m\n")
        let pane = AnsiLogView<Void>(log).lineNumbers().firstLine(18).gutterDigits(3)
            .wrapAnywhere().searchQuery("cafe").activeMatch(2).rows(2).selectionStyle(.chromium)
            .plain().build(kit).key("log")
        let rows = try #require(nodes(pane, "rows").first)
        #expect(rows.children.compactMap(\.keyId) == ["l-1", "l-2"])
        #expect(nodes(rows, "gutter").compactMap { $0.children.first?.plainText } == ["18", "19"])
        let labels = nodes(rows, "text")
        try #require(labels.count == 2)
        let highlight = kit.findHighlightColors()
        #expect(labels[0].textHighlights == [highlight.matchHighlight(0..<5), highlight.matchHighlight(6..<11)])
        #expect(labels[1].textHighlights == [highlight.currentHighlight(0..<4)])
        #expect(labels[1].textDecorations == [.overline(0..<4), .underline(0..<4).double()])
        let rt = Runtime(state: (), viewport: Vec2(260, 180), pixelScale: 2) { _, _ in pane }
        _ = rt.renderFrame(at: 0)
        #expect(copy(rt, key: "log/rows") == "café café\nCAFE")
    }

    private struct Model {
        var log: AnsiLog
        var pinned: Bool?
    }

    private func make(_ log: AnsiLog) -> Runtime<Model> {
        Runtime(state: Model(log: log), viewport: Vec2(420, 180), pixelScale: 1) { state, _ in
            col().wFull().hFull().child(
                LogView(\Model.log).stickBottom().lineNumbers().wrap().searchQuery("row").activeMatchAt((0, 0))
                    .height(120).label("Stream log").onAtBottom { $0.pinned = $1 }
                    .build(state, kit).key("vlog")
            )
        }
    }

    @Test func multiRowSelectionKeepsUTF8VirtualEndpointsAndExcludesGutter() throws {
        let log = AnsiLog("\u{1b}[31mrow one\u{1b}[0m\n\u{1b}[1;34mrow two\u{1b}[0m\nplain three\n")
        let rt = make(log)
        _ = rt.frame(at: 0)
        let selected = "row one\nrow two\nplain three"
        #expect(copy(rt, key: "vlog/scroll/rows") == selected)
        let range = try #require(rt.virtualDocumentSelection())
        #expect(range.start.rowKey == "l-0" && range.end.rowKey == "l-2")
        #expect(log.copyVirtualRange(range) == selected)
    }

    @Test func boundedVirtualLogFollowsTailAndCopiesUnmountedRows() throws {
        var large = AnsiLog.withMaxLines(500)
        for i in 0..<600 { large.push("\u{1b}[90m[\(i)]\u{1b}[0m \u{1b}[32mINFO\u{1b}[0m row \(i)\n") }
        large.finish()
        #expect(large.lineCount == 500 && large.evictedLines == 100)
        let rt = make(large)
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        let mounted = rt.elements().filter { $0.path.hasSuffix("/@cell/@text") }
        #expect(!mounted.isEmpty && mounted.count < 120)
        #expect(mounted.contains { $0.text == "[599] INFO row 599" })
        rt.update(at: 0.02) { state, _ in
            state.log.push("\u{1b}[33mWARN\u{1b}[0m appended tail line\n")
        }
        _ = rt.frame(at: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.log.lineCount == 500 && rt.state.log.evictedLines == 101)
        #expect(rt.state.pinned == true)
        #expect(rt.elements().contains { $0.text == "WARN appended tail line" })
        let read = try #require(copy(rt, key: "vlog/scroll/rows", at: 0.05))
        #expect(read.utf8.elementsEqual(rt.state.log.plainText().utf8.dropLast()))
        let range = try #require(rt.virtualDocumentSelection())
        #expect(range.start.rowIndex == 0 && range.end.rowIndex == 499)
        #expect(rt.state.log.copyVirtualRange(range)?.utf8.elementsEqual(read.utf8) == true)
    }

    @Test func customLineHighlightsRespectVersionAndCurrentLineRewrite() throws {
        final class Count {
            var rows: [Int] = []
        }
        struct State {
            var log = AnsiLog("one\ntwo\nopen")
            var revision = 1
            var mark = 0
            var build = 0
        }
        let probe = Count()
        let rt = Runtime(state: State(), viewport: Vec2(420, 180), pixelScale: 1) { state, _ in
            LogView<State> { $0.log }.rows(4).maxHeight(140).lineNumbers().highlightColors(kit.findHighlightColors())
                .searchQuery("o").activeMatchAt((state.mark, 0))
                .lineHighlights { _, index in
                    probe.rows.append(index)
                    return [TextHighlight(1..<2, bg: .white)]
                }
                .highlightsVersion(state.revision)
                .build(state, kit).key("log")
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.01)
        #expect(Set(probe.rows) == [0, 1, 2])
        probe.rows = []
        rt.update(at: 0.02) { state, _ in state.build += 1 }
        _ = rt.frame(at: 0.02)
        #expect(probe.rows.isEmpty)
        rt.update(at: 0.03) { state, _ in state.mark = 2 }
        _ = rt.frame(at: 0.03)
        #expect(Set(probe.rows) == [0, 2])
        probe.rows = []
        rt.update(at: 0.04) { state, _ in state.log.push("\rupdated") }
        _ = rt.frame(at: 0.04)
        #expect(probe.rows == [2])
        #expect(rt.elements().contains { $0.text == "updated" })
        probe.rows = []
        rt.update(at: 0.05) { state, _ in state.revision += 1 }
        _ = rt.frame(at: 0.05)
        #expect(Set(probe.rows) == [0, 1, 2])
    }
}
#endif
