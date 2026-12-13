import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Interactive diff review")
struct DiffInteractionTests {
    struct App {
        var state = DiffState(diff: FileDiff.fromTexts(path: "test", old: "hello\nold\n", new: "hello\nnew\n"))
        var phases: [DiffSelectPhase] = []
        var releases: [DiffLineRange?] = []
        var marked = false
    }

    @Test func selectionReclickAndMarking() throws {
        let rt = Runtime(state: App(), viewport: Vec2(500, 200)) { app, cx in
            DiffView<App>(kit: .neutral(dark: true), state: \.state)
                .showHeader(false)
                .onSelectEvent { app, event, _ in app.phases.append(event.phase) }
                .onSelect { app, range, _ in app.releases.append(range) }
                .markedLine { app, _, side, line in app.marked && side == .new && line == 1 }
                .build(state: app, cx: cx)
        }
        rt.frame(at: 0)
        let cell = try #require(rt.element(byKey: "diff-n-0")).rect
        let center = Vec2(cell[0] + cell[2] / 2, cell[1] + cell[3] / 2)
        let initialColor = try #require(rt.flatNodes.first { $0.key == "diff-row-0" }).el.background
        rt.pointerDown(at: center, at: 0.1)
        rt.pointerUp(at: center, at: 0.2)
        let range = try #require(rt.state.state.selectedRange)
        #expect(rt.state.phases == [.active(range), .ended(range)])
        rt.frame(at: 0.3)
        rt.pointerDown(at: center, at: 1.1)
        rt.pointerUp(at: center, at: 1.2)
        #expect(rt.state.phases.last == .singleLineReclick(range))
        #expect(rt.state.releases == [range, nil])
        rt.update(at: 1.3) { app, _ in app.marked = true }
        rt.frame(at: 1.4)
        let markedColor = try #require(rt.flatNodes.first { $0.key == "diff-row-0" }).el.background
        #expect(markedColor != initialColor)
        #expect(rt.state.state.selectedRange == nil)
    }

    @Test func attachedTextUpdatesGapLinesAndGutter() {
        var file = App().state.diff
        file.source = nil
        var state = DiffState(diff: file)
        let view = DiffView<App>(kit: .neutral(dark: true), state: \.state)
        let before = view.annotationGutterWidth(state)
        let text = "hello\nnew\n" + String(repeating: "trailing\n", count: 1000)
        let count = state.attachFileTexts([(-1, ""), (0, text), (1, "")])
        #expect(count == 1)
        #expect(state.attachedText(file: 0) == text)
        #expect(state.sideLine(file: 0, side: .old, line: 3) == "trailing")
        #expect(state.sideLine(file: 0, side: .new, line: 2) == "new")
        #expect(state.digits(file: 0) == 4)
        #expect(view.annotationGutterWidth(state) > before)
        #expect(view.mode(.split).annotationGutterWidth(state) < before)
        #expect(state.diff.soleSide == nil)
    }

    @Test func restoredSelectionReportsOriginalFile() {
        let selection = DiffLineRange.line(DiffLineRef(side: .new, line: 3), file: 1)
        #expect(DiffSelectEvent(file: 4, phase: .ended(selection)).file == 1)
        #expect(DiffSelectEvent(file: 4, phase: .active(nil)).file == 4)
    }

    @Test("Visible ranges update before callbacks, including resize-only changes")
    func visibleRowsFollowViewport() throws {
        struct Host {
            var diff: DiffState
            var files: [Int] = []
            var rows: [Range<Int>] = []
        }
        let source = (1...80).map { "line \($0)" }.joined(separator: "\n")
        let file = FileDiff.fromTexts(path: "review", old: "", new: source)
        let app = Host(diff: DiffState(files: [file, file]))
        let rt = Runtime(state: app, viewport: Vec2(460, 160)) { host, cx in
            DiffView<Host>(kit: .neutral(dark: false), state: \.diff)
                .onVisibleFile { host, file in host.files.append(file) }
                .onVisibleRows { host, range in
                    #expect(host.diff.visibleRows == range)
                    #expect(host.files.last == host.diff.visibleFile)
                    host.rows.append(range)
                    return false
                }
                .build(state: host, cx: cx)
        }
        rt.frame(at: 0)
        rt.frame(at: 0.05)
        let initial = try #require(rt.state.rows.last)
        #expect(!initial.isEmpty)
        #expect(rt.state.files == [0])
        rt.setViewport(Vec2(460, 320))
        rt.frame(at: 0.1)
        rt.frame(at: 0.15)
        let resized = try #require(rt.state.rows.last)
        #expect(resized.lowerBound == initial.lowerBound)
        #expect(resized.count > initial.count)
        rt.wheel(WheelEvent(dx: 0, dy: -50_000), at: Vec2(180, 160), now: 0.2)
        for i in 1...8 { rt.frame(at: 0.2 + Double(i) / 30) }
        #expect(rt.state.files == [0, 1])
        #expect(rt.state.diff.visibleRows.lowerBound > 80)
        #expect(rt.state.rows.last == rt.state.diff.visibleRows)
        var reset = rt.state.diff
        reset.setFiles([])
        #expect(reset.visibleRows.isEmpty)
    }

    @Test("Offset observer preserves live split-pane synchronization", arguments: [false, true])
    func scrollOffsetChainsWithSplitPanes(scrollBar: Bool) {
        let line = String(repeating: "wide ", count: 30)
        let file = FileDiff.fromTexts(path: "review", old: "old \(line)", new: "new \(line)")
        let offset = Live<Vec2>(.zero)
        let size = Live<Vec2>(.zero)
        let rt = Runtime(state: DiffState(diff: file, mode: .split), viewport: Vec2(420, 220)) { state, cx in
            DiffView<DiffState>(kit: .neutral(dark: true), get: { $0 }, set: { $0 = $1 })
                .showHeader(false).scrollBar(scrollBar)
                .onScrollOffset { position in
                    offset.set(position.offset)
                    size.set(position.viewport)
                }
                .build(state: state, cx: cx)
        }
        rt.frame(at: 0)
        rt.frame(at: 0.05)
        let before = size.get()
        #expect(before.x > 0)
        rt.wheel(WheelEvent(dx: -120, dy: 0), at: Vec2(150, 10), now: 0.1)
        rt.frame(at: 0.15)
        #expect(offset.get().x > 0)
        #expect(rt.state.splitScrollX.get().x == -offset.get().x)
        rt.setViewport(Vec2(520, 220))
        rt.frame(at: 0.2)
        rt.frame(at: 0.25)
        #expect(size.get().x > before.x)
        #expect(rt.state.splitScrollX.get().x == -offset.get().x)
    }
}
