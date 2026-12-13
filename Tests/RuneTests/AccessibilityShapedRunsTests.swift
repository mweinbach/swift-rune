import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Reader text runs in retained layouts")
struct AccessibilityShapedRunsTests {
    private func runs(_ node: AccessibilityNode) -> [AccessibilityNode] {
        node.children.filter { $0.roleNameOverride == "text-run" }
    }

    private func check(_ nodes: [AccessibilityNode], expected: String) {
        #expect(nodes.compactMap(\.value).joined().utf8.elementsEqual(expected.utf8))
        for node in nodes {
            let lengths = node.characterLengths ?? []
            #expect(lengths.reduce(0) { $0 + Int($1) } == node.value?.utf8.count)
            #expect(node.characterWidths?.count == lengths.count)
            #expect(node.characterPositions?.count == lengths.count)
            #expect(node.wordStarts?.allSatisfy { Int($0) < lengths.count } == true)
        }
    }

    @Test func mixedDirectionsKeepLogicalOrderAndSeparateOrigins() throws {
        let source = "Go שלום now"
        let rt = Runtime(state: source, viewport: Vec2(330, 70), pixelScale: 1) { source, _ in
            text(source).key("line").sizeFull().selectable()
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let lines = runs(tree)
        check(lines, expected: source)
        let rtl = try #require(lines.first { $0.isRightToLeft })
        #expect(rtl.value?.contains("שלום") == true)
        #expect(rtl.previousOnLine != nil)
        #expect(rtl.nextOnLine != nil)
        #expect((rtl.characterWidths ?? []).allSatisfy { $0 >= 0 })
        for (i, line) in lines.enumerated() {
            #expect(line.previousOnLine == (i == 0 ? nil : lines[i - 1].id))
            #expect(line.nextOnLine == (i + 1 == lines.count ? nil : lines[i + 1].id))
        }
        let packet = try #require(WebAccessibilityProjection().update(rt))
        #expect(!String(decoding: packet, as: UTF8.self).contains("text-run"))
    }

    @Test func replacementSpansWrappedLinesWithoutDuplicatingLabels() {
        let label = "See secret words\nstill hidden end"
        let rt = Runtime(state: label, viewport: Vec2(76, 260)) { label, _ in
            text(label).key("line").sizeFull().wrap(.wrap).selectable()
                .a11yReplace(4..<(label.utf8.count - 4), "Hidden")
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        let lines = runs(tree)
        #expect(lines.count > 2)
        #expect(tree.value == "See Hidden end")
        check(lines, expected: "See Hidden end")
        #expect(lines.filter { $0.value?.contains("Hidden") == true }.count == 1)
        #expect(lines.allSatisfy { $0.previousOnLine == nil && $0.nextOnLine == nil })
    }

    @Test func customFieldGeometryCountsScalarsAndRejectsPartialCoverage() throws {
        struct Form { var field = TextEdit("aé🙂") }
        let rt = Runtime(state: Form(), viewport: Vec2(250, 120), pixelScale: 2) { _, _ in
            textInput(key: "box", \Form.field).sizeFull()
                .textGeometry([TextGeometryLine(range: 0..<7, rect: [5, 8, 100, 17], carets: [5, 17, 34, 105])])
        }
        _ = rt.frame(at: 0)
        let lines = runs(rt.accessibilitySnapshot())
        check(lines, expected: "aé🙂")
        let line = try #require(lines.first)
        #expect(line.characterLengths == [1, 2, 4])
        #expect(line.characterPositions == [0, 12, 29])
        #expect(line.characterWidths == [12, 17, 71])
        #expect(line.frame == .fromXYWH(5, 8, 100, 17))
        rt.update { state, _ in state.field = TextEdit("aé🙂!") }
        _ = rt.frame(at: 0.2)
        #expect(runs(rt.accessibilitySnapshot()).isEmpty)
    }

    @Test func onlySelectableNonsecureLeavesContributeOrdinaryRuns() {
        for enabled in [false, true] {
            let rt = Runtime(state: enabled, viewport: Vec2(200, 80)) { enabled, _ in
                text("read").key("line").sizeFull().selectable(enabled)
            }
            _ = rt.frame(at: 0)
            #expect(runs(rt.accessibilitySnapshot()).isEmpty == !enabled)
        }
        let rt = Runtime<Void>(state: (), viewport: Vec2(200, 80)) { _, _ in
            text("secret").key("locked").sizeFull().selectable().secure()
        }
        _ = rt.frame(at: 0)
        let tree = rt.accessibilitySnapshot()
        #expect(tree.value == nil)
        #expect(runs(tree).isEmpty)
    }

    @Test func scrollTranslatesCachedRunsWithoutResegmentingOrChangingAnOldSnapshot() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(300, 110), pixelScale: 1) { _, _ in
            col().sizeFull().key("scroller").scroll(stickBottom: false)
                .child(text("One two three").key("line").wFull().h(80).selectable())
                .child(el().wFull().h(220))
        }
        rt.frame(at: 0)
        func line() throws -> AccessibilityNode {
            let tree = rt.accessibilitySnapshot()
            let parent = try #require(tree.children.first { $0.id == "line" })
            return try #require(runs(parent).first)
        }
        let before = try line()
        let bounds = before.frame
        let commits = rt.commitCount
        // A wheel turn moves the presented content without authoring a new layout.
        rt.wheelXY(16, 22, 0, -16, now: 0.01)
        rt.frame(at: 0.01)
        #expect(rt.commitCount == commits)
        #expect(rt.scrollOffsetF64(forKey: "scroller")?.y == 16)
        let moved = try line()
        #expect(abs(moved.frame.y - (bounds.y - 16)) < 0.01)
        #expect(before.frame == bounds)
        #expect(moved.characterPositions == before.characterPositions)
        #expect(moved.value == "One two three")
        let original = try #require(before.characterPositions)
        let current = try #require(moved.characterPositions)
        let shared = original.withUnsafeBufferPointer { a in
            current.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
        }
        #expect(shared)
    }

    @Test func graphemeLongerThanAByteLengthEntryStaysWholeInReaderText() {
        let label = "a" + String(repeating: "\u{301}", count: 144) + " x"
        let rt = Runtime(state: label, viewport: Vec2(180, 80)) { source, _ in
            text(source).key("line").sizeFull().selectable()
        }
        _ = rt.frame(at: 0)
        let lines = runs(rt.accessibilitySnapshot())
        check(lines, expected: label)
        #expect((lines.first?.characterLengths?.count ?? 0) > label.count)
    }
}
