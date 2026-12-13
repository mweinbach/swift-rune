import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Unwrapped paragraphs through the runtime")
struct RuntimeNoWrapParagraphTests {
    private static let mono = TextStyle(size: 13, lineHeight: 20).mono()

    private struct App {
        var edit: TextEdit
        var single = TextEdit("single line stays single")
    }

    @Test func mutatingRangesInvalidatesMemoAndParagraphGeometry() throws {
        let content = "- https://example.com/a/very/long/path/without/spaces/0123456789"
        let style = TextStyle(size: 14, weight: 400).lh(20)
        let metrics = TextSystem.standalone()
        func width(_ value: String) -> Float {
            metrics.measure(value, style: style, maxWidth: nil, pixelScale: 1).x
        }
        let boxWidth = ((width("- https://example.com") + width(content) * 0.5) * 0.5).rounded(.up)
        struct Fields {
            var ranges: [Range<Int>] = []
            var single: TextEdit
            var multi: TextEdit
        }
        let initial = Fields(single: TextEdit(content, multiline: true),
                             multi: TextEdit(content + "\nsecond line", multiline: true))
        let rt = Runtime(state: initial, viewport: Vec2(320, 400), pixelScale: 1) { state, _ in
            col().w(boxWidth).gap(8).child(memo("single", state.ranges) {
                textInput(key: "single", \Fields.single).font(style)
                    .w(boxWidth).wrapAnywhere().noWrapRanges(state.ranges)
            }).child(textInput(key: "multi", \Fields.multi).font(style)
                .w(boxWidth).wrapAnywhere().noWrapRanges(state.ranges))
        }
        func layouts() throws -> [TextLayoutBox] {
            try ["single", "multi"].map { key in
                let node = try #require(rt.flatNodes.first { $0.key == key })
                return try #require(rt.nodeTextLayouts[node.nodeId]?.box)
            }
        }
        _ = rt.frame(at: 0)
        let before = try layouts()
        rt.update(at: 0.1) { state, _ in state.ranges = [0..<3] }
        _ = rt.frame(at: 0.1)
        let joined = try layouts()
        rt.update(at: 0.2) { state, _ in state.ranges = [] }
        _ = rt.frame(at: 0.2)
        let restored = try layouts()
        for index in before.indices {
            #expect(before[index] !== joined[index])
            #expect(restored[index] !== joined[index])
            #expect(before[index].shaped.textTestLines.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) == "-")
            #expect(joined[index].shaped.textTestLines.first?.text.hasPrefix("- https://") == true)
            #expect(restored[index].shaped.textTestLines.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) == "-")
        }
    }

    @Test func layoutAffectingSpansStayEagerWhileAdjacentPlainLinesWait() throws {
        let plain = String(repeating: "line\n", count: 260)
        let span = TextSpan("bold", weight: 700)
        let text = plain + "bold\n" + plain
        let system = TextSystem()
        var style = Self.mono
        style.wrap = .noWrap
        let box = system.layoutInput(
            text: text, spans: [TextSpan(plain), span, TextSpan("\n" + plain)], pills: [],
            style: style, maxWidth: nil, pixelScale: 1, emitGlyphs: false,
            request: ParagraphRequest(field: 42, forced: .ltr, startFlow: .ltr, spanProof: .uncertified))
        let layout = try #require(box.paragraphs)
        let start = plain.utf8.count
        let eager = try #require(layout.paragraphs.first { $0.start == start })
        #expect(eager.shaped)
        #expect(eager.layout.spans?.first?.weight == 700)
        #expect(layout.paragraphs.contains { !$0.shaped && $0.end < start })
        #expect(layout.paragraphs.contains { !$0.shaped && $0.start > start })
        let (filled, _) = try #require(system.fillParagraphs(
            layout, budget: .infinity, rows: (0, .infinity), reach: .infinity, field: 42))
        #expect(!filled.waiting)
        #expect(filled.paragraphs[260].layout === eager.layout)
    }

    @Test func longFieldFillsAndReusesParagraphsDuringEditingAndComposition() throws {
        var rows = (0..<520).map { "let item_\(String(format: "%03d", $0)) = \($0);" }
        rows[260] = "let wide_line = \"" + String(repeating: "0123456789", count: 12) + "\";"
        let start = rows.prefix(260).reduce(0) { $0 + $1.utf8.count + 1 }
        var edit = TextEdit(rows.joined(separator: "\n"), multiline: true)
        edit.focused = true
        edit.setCaret(start + 5)
        let rt = Runtime(state: App(edit: edit), viewport: Vec2(320, 200), pixelScale: 2) { _, _ in
            let editor = textInput(key: "editor", \App.edit).font(Self.mono)
                .noWrap().spans([RichSpan(0..<3).color(.white)])
            let single = textInput(key: "single", \App.single).font(Self.mono)
                .singleLine().byLine().dirByParagraph().size(160, 24)
            return col().sizeFull()
                .child(col().key("vp").size(240, 120).scrollXY().child(editor))
                .child(single)
        }
        _ = rt.frame(at: 0)
        let input = try #require(rt.flatNodes.first { $0.key == "editor" })
        let id = input.nodeId
        let first = try #require(rt.nodeTextLayouts[id]?.box.paragraphs)
        #expect(first.waiting)
        #expect(input.targetRect.width > 700)
        #expect(abs(input.targetRect.height - 520 * 20) <= 1)
        let single = try #require(rt.flatNodes.first { $0.key == "single" })
        let singleBox = try #require(rt.nodeTextLayouts[single.nodeId]?.box)
        #expect(singleBox.paragraphs == nil)
        var time = 0.0
        for _ in 1...1_000 {
            guard rt.nodeTextLayouts[id]?.box.paragraphs?.waiting == true else { break }
            time += 1 / 60
            _ = rt.frame(at: time)
        }
        let full = try #require(rt.nodeTextLayouts[id]?.box.paragraphs)
        #expect(!full.waiting)
        let shaped = rt.textSystem.shapeCount
        rt.update(at: time + 0.02) { s, _ in s.edit.setCaret(start + 5); s.edit.insert("Z") }
        _ = rt.frame(at: time + 0.02)
        #expect(rt.textSystem.shapeCount - shaped <= 2)
        let updated = try #require(rt.nodeTextLayouts[id]?.box.paragraphs)
        #expect(updated.paragraphs.count == 520)
        rt.update(at: time + 0.04) { s, _ in
            _ = s.edit.applyIme(.preedit("漢字", cursorUTF8: 6..<6, clauses: []))
        }
        _ = rt.frame(at: time + 0.04)
        #expect(rt.nodeTextLayouts[id]?.box.paragraphs?.paragraphs.count == 520)
        rt.update(at: time + 0.06) { s, _ in _ = s.edit.applyIme(.commit("漢字")) }
        _ = rt.frame(at: time + 0.06)
        #expect(rt.state.edit.text.contains("Z漢字"))
    }

    @Test func endAlignedGutterReusesItsPrefix() throws {
        let rt = Runtime(state: 400, viewport: Vec2(320, 200), pixelScale: 2) { count, _ in
            let labels = (1...count).map(String.init).joined(separator: "\n")
            return col().w(64).child(text(labels).key("nums").font(Self.mono)
                .noWrap().byLine().textAlign(.trailing).wFull())
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "nums" }?.nodeId)
        let initial = try #require(rt.nodeTextLayouts[id]?.box.paragraphs)
        #expect(abs(initial.height - 400 * 20 * 2) <= 1)
        let count = rt.textSystem.shapeCount
        rt.update(at: 0.02) { n, _ in n += 1 }
        _ = rt.frame(at: 0.02)
        let updated = try #require(rt.nodeTextLayouts[id]?.box.paragraphs)
        #expect(abs(updated.height - 401 * 20 * 2) <= 1)
        #expect(rt.textSystem.shapeCount - count <= 4)
    }

    @Test func rtlVirtualRowLineBoundsContainTheCaret() throws {
        let long = "שלום עולם שורה ארוכה מאוד שלא אמורה להישבר"
        let doc = long + "\nקצר\nשורה"
        let rt = Runtime(state: doc, viewport: Vec2(640, 200), pixelScale: 1) { _, _ in
            let list: El<String> = col().key("list").wFull().growth(.default).selectionGroup()
                .virtualRows(1, 80, key: { _, _ in "row-0" }, build: { textBody, _ in
                    text(textBody).font(TextStyle(size: 14, lineHeight: 20))
                        .noWrap().dir(.rtl).byLine().selectable()
                })
            return col().key("root").size(640, 200)
                .child(col().key("scroll").size(640, 160).scrollY().child(list))
        }
        _ = rt.frame(at: 0)
        let path = try #require(rt.element(byKey: "list")?.path)
        let first = try #require(rt.virtualSelectionEndpointGeometry(.init(path, "row-0", "", 0)).ready())
        let second = try #require(rt.virtualSelectionEndpointGeometry(
            .init(path, "row-0", "", long.utf8.count + 1)
        ).ready())
        #expect(second.visible)
        #expect(second.lineRect[2] > 0)
        #expect(second.caretRect[0] >= second.lineRect[0] - 2)
        #expect(second.caretRect[0] <= second.lineRect[0] + second.lineRect[2] + 2)
        #expect(second.lineRect[0] > first.lineRect[0] + 10)
    }
}
