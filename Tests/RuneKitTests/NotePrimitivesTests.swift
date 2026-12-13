import Testing
@testable import Rune
@testable import RuneKit

@Suite("Structured notes, compact Swift notes and byte search")
struct NotePrimitivesTests {
    private let kit = Kit.neutral(dark: true)
    private let source = """
    ~~~fAcTs
    State: {DONE} shipped
    Owner: Ada
    ~~~
    ~~~BEFORE-AFTER
    Earlier: Manually reported
    Now: Automatic
    ~~~
    ~~~StAtUs
    - {bUiLt} Parser · complete
    - {Verified} Verification
    - {working} Editor
    ~~~
    ~~~SIZE
    Core +80 -10 · TEST +10 −10 · docs +2 · 4 files
    ~~~
    ~~~swift title="Sources/Kit.swift" {1-3,2-9223372036854775807}
    +first
    -second
    third
    ~~~
    > [!Warning] Back up first.
    """

    private func find(_ node: El<Int>, _ key: String) -> El<Int>? {
        if node.keyId == key { return node }
        for child in node.children {
            if let found = find(child, key) { return found }
        }
        return nil
    }

    @Test func piecesCarryRowKeysAccessibilityAndTransitions() throws {
        let root: El<Int> = Note(source).key("report").gap(14).build(kit)
        #expect(root.layout.rowGap == 14)
        #expect(root.layoutAnim != nil)
        try #require(root.children.count == 6)
        #expect(root.children.allSatisfy { $0.layoutAnim != nil && $0.transition != nil })
        #expect(root.children.map(\.keyId) == (0..<6).map { Optional("report/p\($0)") })
        let facts = root.children[0]
        #expect(facts.role == .list)
        let state = try #require(find(facts, "fact-0"))
        #expect(state.a11yLabel == "State: DONE shipped")
        #expect(state.a11yPosInSet?.position == 1 && state.a11yPosInSet?.size == 2)
        let animated = try #require(find(state, "v-61294436"))
        #expect(animated.transition != nil && animated.isA11yHidden)
        #expect(animated.children.first?.background == kit.c.success.fg)
        #expect(find(facts, "fact-1")?.a11yLabel == "Owner: Ada")
        let compare = root.children[1]
        #expect(compare.children.map(\.a11yLabel) == ["Earlier", "Now"])
        #expect(compare.children.allSatisfy { $0.role == .group && $0.children.first?.isA11yHidden == true })
        let steps = root.children[2]
        #expect(steps.role == .list && steps.a11yLabel == "1 of 3 built")
        #expect(find(steps, "step-0")?.a11yLabel == "Parser, bUiLt, complete")
        #expect(find(steps, "step-0")?.children.first?.background == kit.c.success.fg)
        #expect(find(steps, "step-1")?.children.first?.borderColor == kit.c.success.fg)
        #expect(find(steps, "step-2")?.children.first?.borderColor == kit.c.info.fg)
        let callout = root.children[5]
        #expect(callout.role == .note && callout.a11yLabel == "Warning")
    }

    @Test func legendsFencesAndScale() throws {
        let scaled = kit.withTextScale(2)
        let root: El<Int> = renderNote("report", source, scaled)
        let size = try #require(find(root, "report/p3"))
        #expect(size.a11yLabel == "Change size")
        let blocks = try #require(find(size, "blocks"))
        #expect(blocks.children.count == 11)
        #expect(blocks.children.filter { $0.background == kit.c.info.fg }.count == 8)
        #expect(blocks.children.filter { $0.background == kit.c.success.fg }.count == 2)
        #expect(blocks.children.filter { $0.background == kit.c.warning.fg }.count == 1)
        let legend = try #require(find(size, "legend"))
        #expect(legend.children.first?.children.last?.plainText == "Core +80 −10")
        #expect(legend.children.last?.plainText == "4 files")
        #expect(legend.children.last?.textStyle.lineHeight == 36)
        let code = try #require(find(root, "report/p4"))
        #expect(code.role == .code && code.a11yLabel == "Sources/Kit.swift")
        for (number, color) in [(1, kit.c.success.fg), (2, kit.c.danger.fg), (3, kit.c.info.fg)] {
            let line = try #require(find(code, "line-\(number)"))
            #expect(line.background == color.alpha(0.12))
            #expect(line.children.first?.background == color)
            #expect(line.children.last?.textStyle.lineHeight == 38)
        }
        let wide = LineSelection(ranges: [1...Int.max, 3...4, Int.max...Int.max])
        #expect(wide.ranges == [1...Int.max])
    }

    @Test func compactSwiftLayoutKeepsPrefixedKeysAndStatusAliases() throws {
        let root: El<Int> = Note(source).key("report").compact().build(kit)
        let legacy: El<Int> = kit.note(source, key: "report")
        for note in [root, legacy] {
            #expect(find(note, "report/p0")?.role == .group)
            #expect(find(note, "report/p0-fact-0")?.a11yLabel == "State: DONE shipped")
            #expect(find(note, "report/p2")?.a11yLabel == "2 of 3 built")
            #expect(find(note, "report/p5")?.role == .group)
        }
    }

    @Test func matchingFenceAndTagCase() throws {
        let parts = NoteParser.parse("~~~Kv\nOne: first\n~~~ ~\nTwo: second\n~~~~\n> [!NoTe] body")
        try #require(parts.count == 2)
        guard case .facts(let rows) = parts[0] else { Issue.record("missing facts"); return }
        #expect(rows.map(\.label) == ["One", "Two"])
        #expect(rows.first?.value == "first ~~~ ~")
        #expect(parts[1] == .callout(label: nil, body: "body"))
        // Kelvin sign has a Unicode lowercase 'k', outside ASCII language-tag folding.
        guard case .markdown = NoteParser.parse("~~~Kv\nOne: two\n~~~").first else {
            Issue.record("non-ASCII fence must stay Markdown")
            return
        }
    }

    @Test func asciiAndUnicodeMatchesKeepOriginalOffsets() {
        let fold = SearchFold()
        #expect(fold.findByteRanges("ABCabcAB", query: "aBc") == [0..<3, 3..<6])
        #expect(fold.findByteRanges("Aaaaa", query: "aA") == [0..<2, 2..<4])
        #expect(!fold.contains("abc", query: "ABCD"))
        #expect(fold.contains("nothing", query: " \n "))
        #expect(fold.contains("alpha beta", query: " \t BeTa\n"))
        #expect(!fold.contains("@[\\]^", query: "\u{60}{|}~"))
        #expect(fold.findByteRanges("βStraße!", query: "STRASSE") == [2..<9])
        #expect(fold.findByteRanges("ß", query: "s").isEmpty)
        #expect(fold.findByteRanges("ｶﾞ", query: "ガ") == [0..<6])
        #expect(!SearchFold.forLanguage("tr-TR").contains("ITEM", query: "item"))
    }
}
