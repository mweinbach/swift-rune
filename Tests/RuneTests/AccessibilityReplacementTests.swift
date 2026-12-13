import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Reader-only text ranges")
struct AccessibilityReplacementTests {
    private func words(_ tree: AccessibilityNode) -> [String] {
        [tree.label, tree.value, tree.help, tree.documentSelection?.focusText].compactMap { $0 }
            + tree.children.flatMap(words)
    }

    private func exerciseOverlaps(_ element: El<Void>) {
        let annotated = element.a11yReplace(10..<12, "X").a11yReplace(12..<14, "Y")
            .a11yReplace(2..<6, "A").a11yReplace(4..<8, "B").a11yExclude(4..<7)
        #expect(A11ySpokenText.spokenText(for: annotated) == "01AB89XYef")
        #expect(annotated.a11yReplacements.map(\.range) == [2..<6, 6..<7, 7..<8, 10..<12, 12..<14])
        #expect(element.a11yReplacements.isEmpty)
    }

    @Test func authoredRangesAreStableWhenOverlappingAndOutOfOrder() {
        exerciseOverlaps(text("0123456789abcdef"))
        let paragraph: El<Void> = text("See secret now").a11yReplace(4..<10, label: "Spoiler")
        #expect(A11ySpokenText.spokenSlice(for: paragraph, range: 4..<10) == "Spoiler")
        #expect(A11ySpokenText.spokenSlice(for: paragraph, range: 5..<9) == "")
        #expect(A11ySpokenText.spokenSlice(for: paragraph, range: 0..<7) == "See Spoiler")
        #expect(A11ySpokenText.spokenSlice(for: paragraph, range: 7..<14) == " now")
        let touching = paragraph.a11yExclude(10..<12).a11yExclude(12..<14)
        #expect(touching.a11yReplacements.last?.range == 10..<14)
        #expect(A11ySpokenText.spokenText(for: touching) == "See Spoiler")
    }

    @Test func widensToScalarBoundariesAndWinsOverUncopied() {
        let el: El<Void> = text("A😀漢Z").uncopied(2..<6).a11yReplace(2..<7, "🔒隠蔽")
        #expect(el.a11yReplacements == [TextReplacement(1..<8, "🔒隠蔽")])
        #expect(A11ySpokenText.spokenText(for: el) == "A🔒隠蔽Z")
        let excluded = el.a11yExclude(8..<Int.max)
        #expect(A11ySpokenText.spokenText(for: excluded) == "A🔒隠蔽")
        let plain: El<Void> = text("A😀漢Z").uncopied(2..<6)
        #expect(A11ySpokenText.spokenText(for: plain) == "AZ")
    }

    @Test func noAllocationForIgnoredRangesAndNoLabelsPersistThroughSecure() {
        struct State { var input = TextEdit("abc") }
        let original: El<State> = text("abc")
        let ignored = original.a11yExclude(2..<2).a11yReplace(99..<120, "x")
        #expect(ignored._cold === original._cold)
        let secure = original.secure().a11yReplace(0..<4, "x")
        #expect(secure.a11yReplacements.isEmpty)
        #expect(original.a11yReplace(0..<3, "x").secure().a11yReplacements.isEmpty)
        let field = textInput(key: "field", \State.input).a11yExclude(0..<3)
        #expect(field.a11yReplacements.isEmpty)
        let box: El<Void> = col().a11yReplace(0..<2, "x")
        #expect(box.a11yReplacements.isEmpty)
    }

    @Test func paragraphSplitPreservesRangesOrKeepsOneTextForCrossingRange() {
        let first: El<Void> = text("left\nשלום").a11yReplace(5..<13, "right").dirByParagraph()
        #expect(first.children.map { A11ySpokenText.spokenText(for: $0) } == ["left", "right"])
        let cross: El<Void> = text("left\nשלום").a11yReplace(1..<13, "rest").dirByParagraph()
        #expect(cross.children.isEmpty)
        #expect(A11ySpokenText.spokenText(for: cross) == "lrest")
    }

    @Test func staticSpoilerStaysOnTheClipboardAndOutOfSemanticPackets() throws {
        let rt = Runtime(state: true, viewport: Vec2(240, 100)) { hiding, _ in
            let row: El<Bool> = text("See secret now").key("paragraph").selectable().sizeFull()
                .link(TextLink(4..<10, id: "spoiler"))
            return hiding ? row.a11yReplace(4..<10, "Hidden") : row
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        #expect(tree.value == "See Hidden now")
        #expect(!words(tree).joined().contains("secret"))
        #expect(tree.children.contains { $0.label == "Hidden" })
        let web = WebAccessibilityProjection()
        web.enablePatches()
        let packet = try #require(web.update(rt))
        let body = String(decoding: packet, as: UTF8.self)
        #expect(!body.contains("secret"))
        #expect(body.contains("Hidden"))
        rt.update { _, tx in tx.selectText("paragraph", range: 4..<10) }
        _ = rt.frame(at: 0.01)
        #expect(rt.currentTextSelection()?.text == "secret")
        #expect(!words(rt.accessibilitySnapshot()).joined().contains("secret"))
        rt.update { state, _ in state = false }
        _ = rt.frame(at: 0.3)
        #expect(rt.accessibilitySnapshot().value == "See secret now")
        let update = try #require(web.update(rt))
        #expect(String(decoding: update, as: UTF8.self).contains("secret"))
    }

    @Test func pageReplacementCrossesLinesOnceAndSharesAdvanceEvenly() throws {
        let text = "See secret\nhidden end"
        let rects: [[Float]] = text.unicodeScalars.enumerated().map { i, ch in
            if ch == "\n" { return [0, 0, 0, 0] }
            let column = i < 10 ? i : i - 11
            return [Float(column * 8), i < 10 ? 0 : 20, 8, 14]
        }
        let page = PositionedText.new(text, rects: rects)
        let rt = Runtime(state: page, viewport: Vec2(240, 100)) { page, _ in
            positionedText(page).key("page").sizeFull().a11yReplace(4..<17, "🔒X")
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let runs = tree.children.filter { $0.roleNameOverride == "text-run" }
        #expect(tree.value == "See 🔒X end")
        #expect(runs.map(\.value) == ["See 🔒X", " end"])
        let first = try #require(runs.first)
        #expect(first.characterLengths == [1, 1, 1, 1, 4, 1])
        #expect(first.characterWidths == [8, 8, 8, 8, 24, 24])
        #expect(first.characterPositions == [0, 8, 16, 24, 32, 56])
        #expect(first.rawByte(at: 4) == 4)
        #expect(first.rawByte(at: 5) == 4)
        #expect(runs.last?.rawByte(at: 0) == 17)
        #expect(runs.last?.rawByte(at: 4) == text.utf8.count)
        let packet = try #require(WebAccessibilityProjection().update(rt))
        let words = String(decoding: packet, as: UTF8.self)
        #expect(!words.contains("secret"))
        #expect(!words.contains("hidden end"))
    }
}
