import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Rich heading geometry, drawing and accessibility")
struct RuntimeRichBlocksTests {
    private struct Form {
        var edit: TextEdit
    }

    private func runtime(_ edit: TextEdit, scale: Float = 1) -> Runtime<Form> {
        Runtime(state: Form(edit: edit), viewport: Vec2(320, 240), pixelScale: scale) { _, _ in
            col().size(320, 240).child(
                textInput(key: "editor", \Form.edit)
                    .label("Editor").size(280, 200).font(TextStyle(size: 14, weight: 400))
                    .color(.white).richStyle(RichStyle(quoteBar: Color(r: 0.2, g: 0.6, b: 0.9)))
            )
        }
    }

    private func editor(_ rt: Runtime<Form>) throws -> AccessibilityNode {
        func field(in node: AccessibilityNode) -> AccessibilityNode? {
            if node.id == "editor" { return node }
            for child in node.children {
                if let value = field(in: child) { return value }
            }
            return nil
        }
        return try #require(field(in: rt.accessibilityTree()))
    }

    @Test(arguments: [Float(1), 2]) func headingSpansGrowLinesAndRuleDrawsEvenAlone(_ scale: Float) throws {
        let rt = runtime(.fromHTML("<h1>Title</h1><h2>Subtitle</h2><hr><p>Body text</p>"), scale: scale)
        let frame = rt.renderFrame(at: 0)
        let box = try #require(rt.nodeTextLayouts.values.first { $0.isInput }?.box)
        let title = try #require(box.spans?.first { $0.text.hasPrefix("Title") })
        let subtitle = try #require(box.spans?.first { $0.text.hasPrefix("Subtitle") })
        #expect(title.size == Block.heading(1).headingSize(baseSize: 14))
        #expect(subtitle.size == Block.heading(2).headingSize(baseSize: 14))
        #expect(title.weight == 650 && subtitle.weight == 650)

        let heights = rt.textSystem.visualLines(in: box.shaped).indices.map(box.shaped.lineBoxHeightPt)
        try #require(heights.count == 4)
        #expect(heights[0] > heights[1] && heights[1] > heights[3], "Line heights \(heights)")
        #expect(frame.instances.contains { $0.params.y == KIND_GLYPH })
        #expect(frame.instances.contains {
            $0.params.y == KIND_RECT && abs($0.rect.w - scale) < 0.5 && $0.rect.z >= 200 * scale && $0.fill.z > $0.fill.x + 0.3
        })
        let reference = rt.frame(at: 0.1)
        #expect(reference.primitives.contains {
            $0.kind == .roundedRect && $0.rect.w == scale && $0.rect.z >= 200 * scale && $0.fill.z > $0.fill.x + 0.3
        })
        let solo = runtime(.fromHTML("<hr>"), scale: scale).renderFrame(at: 0)
        #expect(solo.instances.contains {
            $0.params.y == KIND_RECT && abs($0.rect.w - scale) < 0.5 && $0.rect.z >= 200 * scale
        })
    }

    @Test func headingRunsSupportSelectionAndIncrementalLevelChanges() throws {
        var edit = TextEdit("Main Title\nSubheading\nParagraph body").rich()
        edit.focused = true
        edit.setCaret(0)
        edit.toggleBlock(.heading(1))
        edit.setCaret(11)
        edit.toggleBlock(.heading(3))
        edit.setSelection(anchor: 0, focus: 4)
        let rt = runtime(edit)
        _ = rt.frame(at: 0)
        let link = AccessibilityLink()
        link.activate()
        let first = try #require(link.service(runtime: rt, windowTitle: "Reader"))
        #expect(first.isFullTree)
        let field = try editor(rt)
        #expect(field.role == .multilineTextInput)
        let heads = field.children.filter { $0.role == .heading }
        try #require(heads.count == 2)
        #expect(heads.map(\.level) == [0, 2])
        #expect(heads.map(\.label) == ["Main Title", "Subheading"])
        #expect(heads.map(\.children.count) == [1, 1])
        let json = rt.accessibilityJSON()
        #expect(json.contains(#""role":"heading""#))
        #expect(json.contains(#""level":1"#) && json.contains(#""level":3"#))
        let initial = try #require(field.runSelection)
        let title = try #require(heads[0].children.first)
        #expect(initial.anchor == .init(runID: title.id, characterIndex: 0))
        #expect(initial.focus == .init(runID: title.id, characterIndex: 4))
        let sub = try #require(heads[1].children.first)
        let target = AccessibilityRunPosition(runID: sub.id, characterIndex: 3)
        #expect(rt.accessibilitySelectText("editor", anchor: target, focus: target))
        _ = rt.frame(at: 1)
        #expect(rt.state.edit.anchor == 14 && rt.state.edit.cursor == 14)
        _ = link.service(runtime: rt, windowTitle: "Reader")
        #expect(link.service(runtime: rt, windowTitle: "Reader") == nil)
        for tick in 2...3 {
            rt.update(at: Double(tick)) { state, tx in
                state.edit.setCaret(0)
                state.edit.toggleBlock(.heading(2))
                tx.instant()
            }
            _ = rt.frame(at: Double(tick))
            let changed = try #require(link.service(runtime: rt, windowTitle: "Reader"))
            #expect(!changed.isFullTree)
            let nodes = try editor(rt).children.filter { $0.role == .heading }
            if tick == 2 {
                #expect(nodes.map(\.level) == [1, 2])
            } else {
                #expect(nodes.map(\.level) == [2])
                #expect(changed.removedIDs.contains(heads[1].id))
            }
        }
    }

    @Test func wrappedHeadingKeepsVisualRunsAndMapsUnicodeCellsToBytes() throws {
        let title = "Aé🦊 very long heading title that wraps across multiple visual lines in this narrow field"
        let rt = runtime(.fromRichParts(text: title + "\nBody", blocks: [.heading(2), .paragraph]))
        _ = rt.renderFrame(at: 0)
        let field = try editor(rt)
        let heads = field.children.filter { $0.role == .heading }
        try #require(heads.count == 1)
        let head = heads[0]
        #expect(head.label == title && head.level == 1)
        try #require(head.children.count >= 2)
        #expect(head.frame == head.children.dropFirst().reduce(head.children[0].frame) { $0.union($1.frame) })
        let start = AccessibilityRunPosition(runID: head.children[0].id, characterIndex: 2)
        let wrapped = AccessibilityRunPosition(runID: head.children[1].id, characterIndex: 0)
        let end = try #require(head.children[1].runMap?.range.lowerBound)
        #expect(rt.accessibilitySelectText("editor", anchor: wrapped, focus: start))
        #expect(rt.state.edit.cursor == 3 && rt.state.edit.anchor == end)
        let selected = try #require(try editor(rt).runSelection)
        #expect(selected.focus == start && selected.anchor == wrapped)
        let foreign = AccessibilityRunPosition(runID: "other/run:0", characterIndex: 1)
        #expect(!rt.accessibilitySelectText("editor", anchor: start, focus: foreign))
        rt.state.edit.isSecure = true
        let secure = try editor(rt)
        #expect(secure.children.isEmpty && secure.runSelection == nil)
        #expect(!rt.accessibilitySelectText("editor", anchor: start, focus: wrapped))
    }
}
