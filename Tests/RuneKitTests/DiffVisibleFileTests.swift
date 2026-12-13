import Rune
import Testing
@testable import RuneKit

@MainActor
@Suite("Visible diff file notifications")
struct DiffVisibleFileTests {
    struct App {
        var diff: DiffState
        var seen: [Int] = []
        var rows: [Range<Int>] = []
    }

    private func diff(_ lengths: [Int]) -> DiffState {
        let files = lengths.enumerated().map { index, count in
            let text = (1...count).map { "x\($0)\n" }.joined()
            return FileDiff.between(old: "", new: text, path: "f\(index).rs")
        }
        return DiffState(files: files)
    }

    private func mount(_ lengths: [Int]) -> Runtime<App> {
        Runtime(state: App(diff: diff(lengths)), viewport: Vec2(640, 420), pixelScale: 2) { value, cx in
            let view = DiffView<App>(kit: .neutral(dark: true), state: \.diff)
                .onVisibleFile { app, file in app.seen.append(file) }
                .onVisibleRows { app, rows in
                    app.rows.append(rows)
                    return false
                }
                .build(state: value, cx: cx)
            return col().wFull().hFull().child(view)
        }
    }

    private func settle(_ rt: Runtime<App>, at time: Double) {
        for step in 0..<600 {
            rt.frame(at: time + Double(step) / 60)
            if !rt.hasPendingCommit && !rt.isAnimating { return }
        }
        Issue.record("Diff view did not settle after scrolling")
    }

    private func header(_ rt: Runtime<App>, file: Int) throws -> Float {
        try #require(rt.elements().first { !$0.exiting && $0.key == "diff-df\(file)" }).rect[1]
    }

    @Test(arguments: [10, 18])
    func shortLastFileReportsOnlyClampedTopFile(lines: Int) throws {
        let rt = mount([30, 30, 30, 30, 30, lines])
        let lastStart = rt.state.diff.rowIndex.sections[5].first
        settle(rt, at: 0)
        let top = try header(rt, file: 0)
        #expect(rt.state.seen == [0])
        rt.update(at: 10) { app, tx in app.diff.scrollToFile(5, tx: &tx) }
        settle(rt, at: 10)
        let below = try header(rt, file: 5) - top
        #expect(below > 0.5)
        #expect(rt.state.seen == [0, 4])
        #expect(rt.state.rows.allSatisfy { $0.lowerBound < lastStart })
        #expect(rt.state.diff.visibleFile == 4)
    }

    @Test(arguments: [20, 30])
    func fullLastAndMiddleFilesReachTheTopExactly(lines: Int) throws {
        for file in [5, 2] {
            let rt = mount(Array(repeating: lines, count: 6))
            settle(rt, at: 0)
            let top = try header(rt, file: 0)
            #expect(rt.state.seen == [0])
            rt.update(at: 10) { app, tx in app.diff.scrollToFile(file, tx: &tx) }
            settle(rt, at: 10)
            let landed = try header(rt, file: file)
            #expect(abs(landed - top) < 0.5)
            #expect(rt.state.seen == [0, file])
        }
    }

    @Test func emptyRangeCannotReportSpeculativeTarget() {
        var diff = diff([3, 3, 3])
        let first = diff.setVisibleRows(0..<4)
        #expect(first.reported == 0 && !first.stickyChanged)
        var tx = Tx()
        diff.scrollToFile(2, tx: &tx)
        let empty = diff.setVisibleRows(0..<0)
        #expect(empty.reported == nil && !empty.stickyChanged)
        #expect(diff.notifiedVisibleFile == 0)
        let landed = diff.setVisibleRows(5..<10)
        #expect(landed.reported == 1 && landed.stickyChanged)
        #expect(diff.setVisibleRows(5..<5).stickyChanged)
        #expect(diff.stickyFile == nil)
    }
}
