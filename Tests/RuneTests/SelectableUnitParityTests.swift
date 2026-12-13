// rune/src/runtime/selection/selectable_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
struct SelectableUnitParityTests {
    @Test func punctuationBreaksAndLineEnds() {
        let command = "opencode --port 4096\nnext line"
        let cases: [(String, Int, Int, Int)] = [
            (command, 3, 0, 8), (command, 8, 8, 9), (command, 12, 11, 15),
            (command, command.utf8.count, 26, 30), ("", 0, 0, 0),
            ("foo.bar_baz qux", 1, 0, 3), ("foo.bar_baz qux", 3, 3, 4),
            ("foo.bar_baz qux", 6, 4, 11), ("a:b c", 0, 0, 1), ("1,000.50 x", 2, 0, 8),
            ("can't stop", 1, 0, 5), ("user@example.com", 7, 5, 12),
            ("first line\nsecond", 10, 6, 10), ("a\r\nb", 1, 0, 1),
            ("first line\n", 11, 6, 10), ("a\n\nb", 2, 2, 3)
        ]
        for (text, offset, lo, hi) in cases {
            let unit = SelectionMath.unitRange(in: text, at: offset, unit: .word)
            #expect(unit == (lo, hi), "word in '\(text)' at \(offset)")
        }
        #expect(SelectionMath.unitRange(in: command, at: 5, unit: .paragraph) == (0, 21))
        #expect(SelectionMath.unitRange(in: command, at: 23, unit: .paragraph) == (21, 30))
        #expect(SelectionMath.unitRange(in: "first line\n", at: 11, unit: .paragraph) == (0, 11))
        for byte in 0...7 {
            for unit in [SelectionUnit.character, .word, .paragraph] {
                let r = SelectionMath.unitRange(in: "a —", at: byte, unit: unit)
                #expect([0, 1, 2, 5].contains(r.0) && [0, 1, 2, 5].contains(r.1))
            }
        }
    }

    @Test func windowsDoubleClickOnlyWidensNonspaceUnits() {
        let line = "var config = ParseConfig(path) ?? Default;"
        for (text, lo, hi, end) in [(line, 0, 3, 4), (line, 4, 10, 11), (line, 13, 24, 24),
                                   ("key\t\tval", 0, 3, 5), ("trail  ", 0, 5, 7),
                                   ("end\r\nnext", 0, 3, 3), ("a  b", 1, 3, 3)] {
            #expect(SelectionMath.withTrailingSpaceIf(in: text, range: (lo, hi), enabled: true) == (lo, end))
            #expect(SelectionMath.withTrailingSpaceIf(in: text, range: (lo, hi), enabled: false) == (lo, hi))
        }
        #expect(SelectionMath.extendSelection(origin: (3, 7), at: (1, 2)) == (7, 1))
        #expect(SelectionMath.extendSelection(origin: (3, 7), at: (8, 12)) == (3, 12))
    }

    @Test func bandsRetainTheLayoutGridAndResolveCellMargins() throws {
        let rt = Runtime(state: (), viewport: Vec2(470, 350), pixelScale: 3) { _, _ -> El<Void> in
            col().key("table").sizeFull().selectionGroup()
                .child(text("wide").key("a").size(390, 100).absolute(x: 0, y: 100).selectable())
                .child(text("narrow").key("b").size(150, 40).absolute(x: 0, y: 200).selectable())
        }
        _ = rt.renderFrame(at: 0)
        let group = try #require(rt.flatNodes.first { $0.key == "table" }?.path)
        let first = try #require(rt.flatNodes.first { $0.key == "a" })
        let next = try #require(rt.flatNodes.first { $0.key == "b" })
        let snaps = rt.selectableSnapshots()
        func hit(_ x: Float, _ y: Float) -> Int? {
            rt.groupPointTarget(groupPath: group, anchorOrder: nil, snaps: snaps, at: Vec2(x, y))?.idx
        }
        rt.presentedRectByPath[first.path] = MotionRect(left: 0, top: 100, right: 390, bottom: 200 + 1 / 64)
        #expect(hit(250, 220) == next.index)
        rt.presentedRectByPath[first.path] = MotionRect(left: 16, top: 38, right: 104, bottom: 58)
        rt.presentedRectByPath[next.path] = MotionRect(left: 116, top: 38, right: 204, bottom: 98)
        #expect(hit(103, 94) == first.index)
        #expect(hit(150, 94) == next.index)
        rt.presentedRectByPath[first.path] = MotionRect(left: 0, top: 100, right: 120, bottom: 120)
        rt.presentedRectByPath[next.path] = MotionRect(left: 120, top: 100, right: 240, bottom: 120)
        #expect(hit(120, 110) == next.index)
    }
}
