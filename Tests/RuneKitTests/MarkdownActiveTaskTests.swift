import Testing
import Rune
@testable import RuneKit

@Suite("Active Markdown tasks")
struct MarkdownActiveTaskTests {
    @Test func taskHandlersShareOneSlotAndRespectValueCopies() throws {
        let markdown = Markdown("- [ ] Open")
        let original = markdown.onTask { (seen: inout [String], key, offset, checked) in
            seen.append("\(key)@\(offset)=\(checked)")
        }
        let transactional = original.onTaskTx { seen, _, _, _, tx in
            seen.append("pressed")
            tx.copyText("checked")
        }
        let plain = transactional.onTask { seen, _, _, _ in seen.append("plain") }
        let standalone = markdown.onTaskTx { (seen: inout [String], _, _, _, _) in
            seen.append("standalone")
        }
        var tx = Tx()
        var events: [String] = []
        for view in [plain, transactional, original, standalone] {
            let handler = try #require(view.onTaskHandler)
            handler(&events, "block", 2, true, &tx)
        }
        #expect(events == ["plain", "pressed", "block@2=true", "standalone"])
        #expect(tx.clipboardWrite?.text == "checked")
    }

    @Test func threeStateMarkersRequireAnUnorderedBulletAndContent() throws {
        let src = """
        - [ ] Open item
        - [~] Wave 2 PR 3b
        * [~] Star active item
          - [~] Nested active subitem
            + [~] Plus deeper subitem
        - [x] Done item
        - [~]no-space stays bullet
        - [~]
        - [~]\t
        1. [~] Numbered stays numbered

        Inline foo[~]bar stays prose.

        [~] inline text stays prose.
        """
        let doc = MarkdownParser.parseDocument(src)
        #expect(doc.tasks.map { $0?.state } == [.open, .active, .active, .active, .active, .done, nil, nil, nil, nil])
        for marker in doc.tasks.compactMap({ $0 }) {
            let bytes = src.utf8.dropFirst(marker.markerOffset).prefix(3)
            #expect(String(decoding: bytes, as: UTF8.self) == marker.state.marker)
        }
        #expect(Markdown(src).plainText().contains("- [~] Nested active subitem"))
        #expect(Markdown(src).plainText().contains("1. [~] Numbered stays numbered"))
        #expect(Markdown(src).plainText().contains("Inline foo[~]bar stays prose."))
        #expect(MarkdownParser.parseDocument("- [~]").tasks == [nil])
        #expect(MarkdownParser.parseDocument("- [~] W").tasks.first??.isActive == true)
    }

    @Test func stylesAfterMarkersUseAuthoredByteOffsets() throws {
        let src = "- [~] **Bold** `libs/tear` and *em*\n- [~]  `W1A` first\n- [~] a~\n- [~] ~~gone~~ kept\n"
        let parsed = MarkdownParser.parseDocument(src)
        guard case let .list(_, items) = parsed.blocks.first else { Issue.record("Missing active list"); return }
        #expect(parsed.tasks.count == 4)
        #expect(parsed.tasks.allSatisfy { $0?.state == .active })
        let paras = items.compactMap { item -> MarkdownInline? in
            if case let .para(inline) = item.first { return inline }
            return nil
        }
        try #require(paras.count == 4)
        func styled(_ index: Int, _ style: MarkdownInlineStyle) -> [String] {
            let item = paras[index]
            return item.spans.filter { $0.style == style }.map {
                String(decoding: item.text.utf8.dropFirst($0.start).prefix($0.end - $0.start), as: UTF8.self)
            }
        }
        #expect(paras[0].unpaddedText == "Bold libs/tear and em")
        #expect(styled(0, .strong) == ["Bold"])
        #expect(styled(0, .code) == ["libs/tear"])
        #expect(styled(0, .em) == ["em"])
        #expect(styled(1, .code) == ["W1A"])
        #expect(paras[2].unpaddedText == "a")
        #expect(styled(2, .strike).isEmpty)
        #expect(styled(3, .strike) == ["gone"])
    }

    @Test func eachAppendMatchesTaskPositionsAndSourceMaps() {
        let text = "Plan\n\n- [x] Wave 1\n- [~] Wave 2 `W2A`\n  - [~] nested `libs/tear`\n  - [ ] later\n- [~]\n\nDone"
        let cache = MarkdownDocCache()
        for end in text.indices {
            let prefix = String(text[...end])
            let got = cache.docCached(prefix)
            let expected = MarkdownParser.parseDocument(prefix)
            #expect(got.blocks == expected.blocks && got.tasks == expected.tasks)
            #expect(got.maps == expected.maps && got.blockStarts == expected.blockStarts)
        }
    }

    private let doc = """
    - [ ] Open `W1A`
    - [~] Active `W1A`
    - [x] Done `W1A`
    - **Nested:**
      - [x] Nested done `libs/tear`
      - [~] Nested active `libs/tear`
      - [ ] Nested open
        - [~] Deep active
    """

    @Test(arguments: [0, 1, 2, 3])
    func marksCenterOnPixelsAndFollowNestedGaps(variant: Int) throws {
        let on = Color(r: 0.45, g: 0.45, b: 0.45, a: 1)
        let off = Color(r: 0.25, g: 0.25, b: 0.25, a: 1)
        let dark = MarkdownStyle.neutral(dark: true).listNestedIndent(bullets: 16, numbers: 28)
        let light = MarkdownStyle.neutral(dark: false)
        let styles = [
            dark,
            dark.list(32, 8).listMarkersOutside(true)
                .taskCheckbox(size: 13, radius: 2, left: 12, top: 4, fillOn: on, mark: .white, fillOff: off, borderOff: on),
            light.taskActive(.dash, ink: .black, fill: .transparent, border: off),
            light.taskCheckbox(size: 13, radius: 3, left: 12, fillOn: on, mark: .white, fillOff: off, borderOff: on)
                .taskActive(.ring, ink: .black, fill: off, border: on)
        ]
        let style = styles[variant]
        let rt = Runtime(state: [Int](), viewport: Vec2(640, 420), pixelScale: 2) { _, _ in
            col().w(640).child(Markdown(doc).onTask { (offsets: inout [Int], _, at, done, _) in
                if done { offsets.append(at) }
            }.render(style).key("md"))
        }
        rt.frame(at: 0)
        let elements = rt.elements()
        func control(_ needle: String) throws -> (ElementInfo, ElementInfo, ElementInfo?) {
            let content = try #require(elements.first { $0.text?.hasPrefix(needle) == true })
            let candidates = elements.filter { element in
                guard element.key == "control" else { return false }
                return content.path.hasPrefix(String(element.path.dropLast("@control".count)))
            }
            let ctrl = try #require(candidates.max { $0.path.count < $1.path.count })
            let active = elements.first { $0.path == ctrl.path + "/@active" }
            return (content, ctrl, active)
        }
        for labels in [["Open", "Active", "Done"], ["Nested done", "Nested active", "Nested open"]] {
            let center = try control(labels[1])
            for name in [labels[0], labels[2]] {
                let plain = try control(name)
                #expect(plain.1.rect[0] == center.1.rect[0])
                #expect(abs((plain.1.rect[1] - plain.0.rect[1]) - (center.1.rect[1] - center.0.rect[1])) < 0.01)
                #expect(plain.0.rect[0] == center.0.rect[0])
                #expect(plain.2 == nil)
            }
            let mark = try #require(center.2).rect
            let box = center.1.rect
            #expect(box[2] == style.task.size)
            for axis in [0, 1] {
                let inset = mark[axis] - box[axis]
                let trailing = box[axis] + box[axis + 2] - mark[axis] - mark[axis + 2]
                #expect(abs(inset - trailing) < 0.01)
                #expect((inset * 2).rounded() == inset * 2)
            }
        }
        let deep = try control("Deep active")
        let nested = try control("Nested active")
        #expect(deep.2 != nil && deep.1.rect[0] > nested.1.rect[0])
        let box = try control("Active").1.rect
        let point = Vec2(box[0] + box[2] / 2, box[1] + box[3] / 2)
        rt.pointerDown(at: point, at: 0.1)
        rt.pointerUp(at: point, at: 0.15)
        rt.frame(at: 0.2)
        #expect(rt.state == ["- [ ] Open `W1A`\n- ".utf8.count])
    }
}
