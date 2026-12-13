import Testing
@testable import Rune

@Suite("Positioned page overlays and Swift drawing entries")
@MainActor
struct PositionedPageTests {
    @Test func pageRectanglesAreSelectableWithoutRenderingDuplicateGlyphs() throws {
        let page = PositionedText.new("Hi", rects: [[4, 6, 12, 15], [16, 6, 6, 15]]).viewBox(120, 60)
        let rt = Runtime(state: page, viewport: Vec2(240, 120)) { value, _ in
            positionedText(value).key("page").sizeFull()
        }
        let frame = rt.frame(at: 0)
        #expect(!frame.primitives.contains { $0.kind == .glyph })
        let pageIndex = try #require(rt.a11yTargetIndex("page"))
        #expect(rt.flatNodes[pageIndex].el.isSelectable)
        let tree = rt.accessibilitySnapshot()
        #expect(tree.value == "Hi")
        let run = try #require(tree.children.first { $0.roleNameOverride == "text-run" })
        #expect(run.characterWidths == [24, 12])
        #expect(page.viewBox(200, 80).geometry === page.geometry)
        #expect(page.rangeBoxes(0..<2) == [[4, 6, 18, 15]])
    }

    @Test func pageGeometryOutlivesOtherDocumentsAndRemainsCopyOnWrite() {
        let page = PositionedText.new("a", rects: [[12, 16, 9, 20]])
        let original = page.geometry
        for _ in 0..<2048 { _ = PositionedText.new("b", rects: [[0, 0, 10, 12]]) }
        #expect(page.geometry === original)
        var changed = page
        changed.entries = [.init(text: "c", x: 0, y: 0)]
        #expect(changed.text == "c")
        #expect(page.text == "a")
        #expect(changed != page)
        let empty = PositionedText.new("", rects: [])
        #expect(empty.isEmpty && empty.id == empty.id)
    }

    @Test func explicitSwiftEntriesStillDrawGlyphs() {
        let entries = PositionedText(entries: [.init(text: "Hi", x: 6, y: 10, style: .init(size: 14))])
        let rt = Runtime(state: entries, viewport: Vec2(240, 120)) { value, _ in
            positionedText(value).sizeFull()
        }
        let frame = rt.frame(at: 0)
        #expect(frame.primitives.contains { $0.kind == .glyph })
    }
}
