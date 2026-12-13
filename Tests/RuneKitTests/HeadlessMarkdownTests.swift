import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Headless Markdown documents and slots")
struct HeadlessMarkdownTests {
    private typealias Task = Headless.MarkdownTaskState
    private typealias Inline = Headless.MarkdownInline
    private typealias Block = Headless.MarkdownBlock
    private typealias Document = Headless.MarkdownDocument

    @Test func taskMarkerCycleAndUTF8Rewrite() {
        #expect(Task.fromChecked(false) == .open)
        #expect(Task.fromChecked(true).isDone)
        #expect(Task.open.cycle() == .active)
        #expect(Task.active.toggle() == .done)
        #expect(Task.done.cycle() == .open)
        #expect(Task.parseMarker("[X]") == .done)
        #expect(Task.parseMarker("[~]") == .active)
        #expect(Task.parseMarker("[/]") == nil)
        let source = "日 [ ] do\n- [X] done"
        #expect(Headless.applyTaskToggle(source, byteOffset: 4, next: .active) == "日 [~] do\n- [X] done")
        #expect(Headless.applyTaskToggle(source, byteOffset: 13, next: .open) == "日 [ ] do\n- [ ] done")
        #expect(Headless.applyTaskToggle("[x]\u{301}x", byteOffset: 0, next: .open) == "[ ]\u{301}x")
        for offset in [-1, 1, 2, 5, 8, source.utf8.count, Int.max] {
            #expect(Headless.applyTaskToggle(source, byteOffset: offset, next: .done) == nil)
        }
    }

    @Test func foldedSourceSearchTracksExpansionsAndExactBytes() {
        #expect(Headless.findSourceRanges("Hello **World** and world!", "world") == [8..<13, 20..<25])
        #expect(Headless.findSourceRanges("Hello World", "world", caseSensitive: true).isEmpty)
        #expect(Headless.findSourceRanges("Aİbİ", "i\u{307}") == [1..<3, 4..<6])
        #expect(Headless.findSourceRanges("😄é", "É") == [4..<6])
        #expect(Headless.findSourceRanges("e\u{301}", "é", caseSensitive: true).isEmpty)
        #expect(Headless.findSourceRanges("αΒΓ αβγ", "αβγ") == [0..<6, 7..<13])
        #expect(Headless.findSourceRanges("aaaaa", "aa") == [0..<2, 2..<4])
        #expect(Headless.findSourceRanges("abcd", "").isEmpty)
        #expect(Headless.findSourceRanges("", "abcd").isEmpty)
        let prefix = String(repeating: "ab", count: 8_192)
        #expect(Headless.findSourceRanges(prefix + "ABc", "ababc") == [16_382..<16_387])
    }

    @Test func highlightGroupsClipToSourceAndRequestCenteredReveal() throws {
        var matches = Headless.MarkdownHighlightState()
        matches.setMatches([[8..<13, 15..<30], [20..<25]])
        #expect(matches.len == 2)
        #expect(matches.activeIndex == 0)
        #expect(matches.activeKey("md") == "md-match-0")
        let first = matches.blockHighlights("md", 9..<16)
        #expect(first == [.init(key: "md-match-0", matchIndex: 0, ranges: [9..<13, 15..<16], active: true)])
        #expect(matches.blockHighlights("md", 14..<14).isEmpty)
        #expect(matches.nextMatch() == 1)
        #expect(matches.nextMatch() == 0)
        #expect(matches.prevMatch() == 1)
        var tx = Tx()
        let didScroll = matches.scrollActiveIntoView(&tx, scope: "doc-scroll", row: "row-0", prefix: "md")
        #expect(didScroll)
        let request = try #require(tx.requested().reveals().first)
        #expect(request.scope == "doc-scroll" && request.key == "row-0")
        #expect(request.highlight == "md-match-1" && request.center)
        matches.setActive(-1)
        #expect(matches.activeIndex == nil)
        #expect(matches.prevMatch() == 1)
        matches.setActive(10)
        #expect(matches.nextMatch() == 0)
        matches.clear()
        #expect(matches.prevMatch() == nil && matches.nextMatch() == nil)
        let cleared = matches.scrollActiveIntoView(&tx, scope: "doc-scroll", row: "row-0", prefix: "md")
        #expect(!cleared && tx.requested().reveals().count == 1)
    }

    private struct App {
        var task: Task = .active
        var toggles: [Int] = []
        var interactive: Bool
    }

    private func document(_ task: Task) -> Document {
        .init([
            .heading(level: 2, inlines: [.text(text: "Title", source: 3..<8)], id: "title", source: 0..<8),
            .codeBlock(language: "rust", code: "fn main() {}", source: 10..<30),
            .diagramBlock(kind: "mermaid", code: "graph TD; A-->B;", source: 32..<60),
            .mathBlock(tex: "E = mc^2", source: 62..<78),
            .paragraph(inlines: [
                .image(url: "https://example.com/a.png", alt: "Diagram", source: 80..<110)
            ], source: 80..<110),
            .list(items: [.init(task: (task, 114), blocks: [
                .paragraph(inlines: [.text(text: "Ship it", source: 118..<125)], source: 118..<125)
            ], source: 112..<125)], source: 112..<125)
        ])
    }

    private func runtime(interactive: Bool) -> Runtime<App> {
        let rt = Runtime(state: App(interactive: interactive), viewport: Vec2(300, 240)) { app, _ in
            var slots = Headless.MarkdownSlots<App>("doc")
                .label("Release notes")
                .codeSlot { text("code:" + ($0.language ?? "")).key("custom-code") }
                .diagramSlot { text($0.kind).key("custom-diag") }
                .mathSlot { text($0.tex).key("custom-math") }
                .imageSlot { row().key("custom-img").size(20, 20).role(.image).label($0.alt) }
                .onLinkHandler(.any { _, _ in })
                .onLinkSecondaryHandler(.any { _, _, _ in })
            if app.interactive {
                slots = slots.onTaskToggleHandler { state, offset, next, _ in
                    state.downcast(App.self) { app in
                        app.task = next
                        app.toggles.append(offset)
                    }
                }
            }
            #expect(slots.linkHandler != nil && slots.linkSecondaryHandler != nil)
            return slots.build(document(app.task))
        }
        rt.frame(at: 0)
        return rt
    }

    private func a11y(_ runtime: Runtime<App>, _ key: String) throws -> [String: Any] {
        let bytes = Data(runtime.accessibilityJSON(pretty: false).utf8)
        let obj = try JSONSerialization.jsonObject(with: bytes)
        func find(_ node: [String: Any]) -> [String: Any]? {
            if node["key"] as? String == key { return node }
            for child in node["children"] as? [[String: Any]] ?? [] {
                if let found = find(child) { return found }
            }
            return nil
        }
        let tree = try #require(obj as? [String: Any])
        return try #require(find(tree), "Missing accessibility node \(key)")
    }

    @Test func pluggableSlotsAndInteractiveTasksCarryAccessibility() throws {
        let readOnly = runtime(interactive: false)
        let doc = try #require(readOnly.flatNodes.first { $0.key == "doc" })
        #expect(doc.el.a11yRawRole == "document")
        #expect(doc.el.role == .document)
        let accessibleDocument = try a11y(readOnly, "doc")
        #expect(accessibleDocument["role"] as? String == "document")
        #expect(doc.el.a11yLabel == "Release notes")
        let heading = try a11y(readOnly, "doc-b-0")
        #expect(heading["role"] as? String == "heading")
        #expect(heading["level"] as? Int == 2)
        for key in ["custom-code", "custom-diag", "custom-math", "custom-img"] {
            _ = try a11y(readOnly, key)
        }
        let task = try a11y(readOnly, "doc-task-114")
        let states = try #require(task["states"] as? [String])
        #expect(states.contains("mixed") && states.contains("disabled"))

        let interactive = runtime(interactive: true)
        _ = interactive.keyDown(KeyEvent(key: .tab), at: 0.01)
        interactive.frame(at: 0.016)
        _ = interactive.keyDown(KeyEvent(key: .text(" ")), at: 0.02)
        interactive.frame(at: 0.032)
        #expect(interactive.state.task == .done && interactive.state.toggles == [114])
        let checked = try a11y(interactive, "doc-task-114")
        let checkedStates = try #require(checked["states"] as? [String])
        #expect(checkedStates.contains("checked") && !checkedStates.contains("disabled"))
        interactive.click("doc-task-114")
        #expect(interactive.state.task == .open && interactive.state.toggles == [114, 114])
    }

    @Test func customTaskCyclesAndDefaultHeadingsRespectScope() throws {
        let runtime = Runtime(state: App(interactive: true), viewport: Vec2(340, 340)) { app, _ in
            let matches = Headless.MarkdownHighlightState(matches: [[4..<21]])
            let slots = Headless.MarkdownSlots<App>("doc").highlights(matches).highlightPrefix("find")
                .threeStateTasks().onTaskToggle { app, offset, next, _ in
                    app.task = next
                    app.toggles.append(offset)
                }
                .taskBoxSlot { state, interactive in
                    #expect(interactive)
                    return text(state.marker).key("custom-task")
                }
                .headingSlot { level, inlines, id, highlights in
                    #expect(level == 2 && id == "title")
                    #expect(highlights.first?.key == "find-match-0")
                    #expect(highlights.first?.ranges == [4..<8])
                    return text(Inline.plainText(inlines))
                }
                .codeSlot { context in
                    #expect(context.highlights.first?.ranges == [10..<21])
                    return text(context.code)
                }
            return slots.build(document(app.task))
        }
        runtime.frame(at: 0)
        for (index, expected) in [Task.done, .open, .active].enumerated() {
            runtime.click("custom-task")
            runtime.frame(at: Double(index + 1))
            #expect(runtime.state.task == expected)
        }
        let heading: El<Int> = Headless.ariaMarkdownHeading(text("Title"), level: 90)
        #expect(heading.a11yLevel == 6)
        let lower: El<Int> = Headless.ariaMarkdownHeading(text("Title"), level: 0)
        #expect(lower.a11yLevel == 1)
    }

    @Test func inlinePlainTextTablesQuotesAndSerdeShapes() throws {
        let inlines: [Inline] = [
            .strong([.emphasis([.text(text: "A", source: 0..<1)])]), .softBreak,
            .strikethrough([.code(text: "B", source: 2..<3)]), .hardBreak,
            .link(url: "/d", title: "D", children: [.inlineMath(tex: "x", source: 4..<5)], source: 3..<7),
            .image(url: "d.png", alt: "diagram", title: "Title", source: 7..<12)
        ]
        #expect(Inline.plainText(inlines) == "A B\nxdiagram")
        var doc = document(.active)
        doc.blocks += [
            .blockQuote(blocks: [.paragraph(inlines: inlines, source: 0..<12)], source: 0..<12),
            .table(alignments: [.left, .center, .right, .none], head: [inlines, []], rows: [[[], inlines]], source: 0..<12),
            .thematicBreak(source: 12..<15)
        ]
        let root = Headless.MarkdownSlots<Int>("docs").build(doc)
        #expect(root.children[6].role == .blockquote)
        #expect(root.children[6].children.first?.plainText == "A B\nxdiagram")
        let table = root.children[7]
        #expect(table.role == .table)
        #expect(table.children.first?.children.first?.role == .columnHeader)
        #expect(table.children.last?.children.last?.role == .cell)
        #expect(root.children[8].role == .separator)
        let encoded = try JSONEncoder().encode(doc)
        let clone = try JSONDecoder().decode(Document.self, from: encoded)
        #expect(clone == doc)
        let json = String(decoding: encoded, as: UTF8.self)
        #expect(json.contains(#""ordered_start":null"#))
        #expect(json.contains(#""task":["Active",114]"#))
        #expect(json.contains(#""SoftBreak""#))
        let wire = #"{"blocks":[{"Paragraph":{"inlines":[{"Text":{"text":"é","source":{"start":3,"end":5}}}],"source":{"start":3,"end":5}}}]}"#
        let exact = try JSONDecoder().decode(Document.self, from: Data(wire.utf8))
        #expect(exact.blocks == [.paragraph(inlines: [.text(text: "é", source: 3..<5)], source: 3..<5)])
        let invalid = wire.replacingOccurrences(of: #""start":3"#, with: #""start":6"#)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Document.self, from: Data(invalid.utf8))
        }
    }
}
