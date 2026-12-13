import Testing
import Rune
import RuneKit

@Suite("Swipe row state and effects")
struct HeadlessSwipeRowTests {
    private let both = SwipeRowBounds(rowWidth: 360, leadingCount: 1, trailingCount: 2)

    @Test("Reveal thresholds use each side's tray width and only one row stays open")
    func reveal() {
        var s = SwipeState<Int>()
        s.step(.dragStart(id: 1, bounds: both, now: 0))
        s.step(.dragMove(id: 1, logicalDX: 25, bounds: both, now: 0.5))
        #expect(s.offsetFor(1) == 25)
        let short = s.step(.dragEnd(id: 1, logicalDX: 25, bounds: both, now: 0.8))
        #expect(short.isEmpty)
        #expect(s.phase == .closed)
        s.step(.dragStart(id: 1, bounds: both, now: 1))
        s.step(.dragMove(id: 1, logicalDX: 50, bounds: both, now: 1.5))
        let open = s.step(.dragEnd(id: 1, logicalDX: 50, bounds: both, now: 1.8))
        #expect(open.array == [.opened(id: 1, side: .leading)])
        #expect(s.openRow?.id == 1 && s.openRow?.side == .leading)
        #expect(s.physicalOffsetFor(1, rtl: false) == 76)
        #expect(s.physicalOffsetFor(1, rtl: true) == -76)
        let switched = s.step(.dragStart(id: 2, bounds: both, now: 2))
        #expect(switched.array == [.closed(1)])
        #expect(!s.isOpen(1) && s.offsetFor(1) == 0)
        s.step(.dragMove(id: 2, logicalDX: -90, bounds: both, now: 2.5))
        let trailing = s.step(.dragEnd(id: 2, logicalDX: -90, bounds: both, now: 2.8))
        #expect(trailing.array == [.opened(id: 2, side: .trailing)])
        #expect(s.offsetFor(2) == -152)
    }

    @Test("Hysteresis produces one effect per crossing, followed by a commit")
    func latch() {
        var s = SwipeState<String>()
        let arm = both.fullSwipeDistance(s.config, side: .trailing)
        let disarm = both.fullSwipeDisarmDistance(s.config, side: .trailing)
        #expect(abs(arm - 223.2) < 0.01)
        #expect(abs(disarm - 201.6) < 0.01)
        s.step(.dragStart(id: "m1", bounds: both, now: 0))
        func move(_ dx: Float, _ time: Double) -> [SwipeEffect<String>] {
            s.step(.dragMove(id: "m1", logicalDX: dx, bounds: both, now: time)).array
        }
        #expect(move(-180, 0.05).isEmpty)
        #expect(move(-230, 0.10) == [.fullSwipeArmed(id: "m1", side: .trailing)])
        #expect(move(-260, 0.15).isEmpty)
        #expect(move(-(arm - 5), 0.20).isEmpty)
        #expect(s.armedSide("m1") == .trailing)
        #expect(move(-(disarm - 10), 0.25) == [.fullSwipeDisarmed(id: "m1", side: .trailing)])
        #expect(s.armedSide("m1") == nil)
        #expect(move(-245, 0.30) == [.fullSwipeArmed(id: "m1", side: .trailing)])
        let end = s.step(.dragEnd(id: "m1", logicalDX: -245, bounds: both, now: 0.35))
        #expect(end.array == [.committed(id: "m1", side: .trailing)])
        #expect(s.phase == .closed)
    }

    @Test("A missing side stays shut, a tray without a full swipe rubber-bands")
    func overswipe() {
        var s = SwipeState<Int>(config: .default.leadingFullSwipe(false))
        let bounds = SwipeRowBounds(rowWidth: 360, leadingCount: 1, trailingCount: 0, config: s.config)
        s.step(.dragStart(id: 7, bounds: bounds, now: 0))
        s.step(.dragMove(id: 7, logicalDX: -120, bounds: bounds, now: 0.1))
        #expect(s.offsetFor(7) == 0)
        let move = s.step(.dragMove(id: 7, logicalDX: 300, bounds: bounds, now: 0.2))
        #expect(move.isEmpty)
        #expect(s.offsetFor(7) > 76 && s.offsetFor(7) < 76 + DEFAULT_OVERSWIPE_LIMIT)
        let settle = s.step(.dragEnd(id: 7, logicalDX: 300, bounds: bounds, now: 0.5))
        #expect(settle.array == [.opened(id: 7, side: .leading)])
        #expect(s.offsetFor(7) == 76)
    }

    @Test("Flick velocity opens and closes even near the opposite threshold")
    func flick() {
        var s = SwipeState<Int>()
        let b = SwipeRowBounds(rowWidth: 360, leadingCount: 2, trailingCount: 0)
        s.step(.dragStart(id: 3, bounds: b, now: 0))
        s.step(.dragMove(id: 3, logicalDX: 20, bounds: b, now: 0.03))
        let open = s.step(.dragEnd(id: 3, logicalDX: 20, bounds: b, now: 0.04))
        #expect(open.array == [.opened(id: 3, side: .leading)])
        #expect(s.offsetFor(3) == 152)
        s.step(.dragStart(id: 3, bounds: b, now: 1))
        s.step(.dragMove(id: 3, logicalDX: -30, bounds: b, now: 1.03))
        let close = s.step(.dragEnd(id: 3, logicalDX: -30, bounds: b, now: 1.04))
        #expect(close.array == [.closed(3)])
        #expect(s.phase == .closed)
    }

    @Test("A held position loses the prior flick even across frequent duplicate samples")
    func stale() {
        var s = SwipeState<Int>()
        s.step(.dragStart(id: 1, bounds: both, now: 0))
        s.step(.dragMove(id: 1, logicalDX: 15, bounds: both, now: 0.01))
        for i in 1...6 { s.step(.dragMove(id: 1, logicalDX: 15, bounds: both, now: Double(i) * 0.03)) }
        let end = s.step(.dragEnd(id: 1, logicalDX: 15, bounds: both, now: 0.19))
        #expect(end.isEmpty)
        #expect(s.phase == .closed)
    }

    @Test("Cancel disarms, restores the original tray, and ignores a stale row")
    func cancel() {
        var s = SwipeState<String>()
        s.step(.open(id: "é", side: .trailing, width: 152))
        s.step(.dragStart(id: "é", bounds: both, now: 1))
        #expect(s.isDragging("é"))
        #expect(!s.isDragging("e\u{301}"))
        s.step(.dragMove(id: "é", logicalDX: -120, bounds: both, now: 1.2))
        s.step(.dragCancel(id: "e\u{301}"))
        #expect(s.armedSide("é") == .trailing)
        let cancel = s.step(.dragCancel(id: "é"))
        #expect(cancel.array == [.fullSwipeDisarmed(id: "é", side: .trailing)])
        #expect(s.phase == .open(id: "é", side: .trailing, offset: -152))
        let duplicate = s.step(.dragEnd(id: "é", logicalDX: -90, bounds: both, now: 2))
        #expect(duplicate.isEmpty)
    }

    @Test("Context-menu handoff closes a tray before opening the menu")
    func context() {
        var s = SwipeState<Int>()
        s.step(.open(id: 4, side: .leading, width: 76))
        let first = s.openContextMenu(id: 1, point: Vec2(30, .infinity))
        #expect(first.array == [.closed(4), .contextMenuOpened(1)])
        #expect(s.contextMenuFor(1) == Vec2(30, 0))
        let switchRow = s.openContextMenu(id: 2, point: .zero)
        #expect(switchRow.array == [.contextMenuClosed(1), .contextMenuOpened(2)])
        let drag = s.step(.dragStart(id: 1, bounds: both, now: 0))
        #expect(drag.array == [.contextMenuClosed(2)])
        #expect(s.contextMenu == nil)
        let closed = s.closeRow(1)
        #expect(closed.array == [.closed(1)])
    }

    @Test("End can arm and commit in one event, or reverse the armed side")
    func jump() {
        var s = SwipeState<Int>()
        s.step(.dragStart(id: 4, bounds: both, now: 0))
        let jump = s.step(.dragEnd(id: 4, logicalDX: 260, bounds: both, now: 0.2))
        #expect(jump.array == [.fullSwipeArmed(id: 4, side: .leading), .committed(id: 4, side: .leading)])
        s.step(.dragStart(id: 4, bounds: both, now: 1))
        s.step(.dragMove(id: 4, logicalDX: 280, bounds: both, now: 1.1))
        let flip = s.step(.dragEnd(id: 4, logicalDX: -260, bounds: both, now: 1.2))
        #expect(flip.array == [.fullSwipeDisarmed(id: 4, side: .leading),
                               .fullSwipeArmed(id: 4, side: .trailing), .committed(id: 4, side: .trailing)])
    }

    @Test("Configuration clamps finite inputs and falls back for non-finite inputs")
    func limits() {
        let config = SwipeConfig().actionWidth(-2).revealThreshold(9).fullSwipeFraction(0.1)
            .fullSwipeHysteresis(17).flickVelocity(.nan).overswipeLimit(-10)
        #expect(config.actionWidth == 1)
        #expect(config.revealThreshold == 0.95)
        #expect(config.fullSwipeFraction == 0.25)
        #expect(config.fullSwipeHysteresis == 0.25)
        #expect(config.flickVelocity == DEFAULT_SWIPE_VELOCITY)
        #expect(config.overswipeLimit == 0)
        let zero = SwipeRowBounds(rowWidth: .infinity, leadingCount: 1, trailingCount: 2)
        #expect(!zero.allowsFullSwipe(.leading))
        #expect(zero.fullSwipeDistance(.default, side: .leading).isInfinite)
        let narrow = SwipeRowBounds(rowWidth: 100, leadingCount: 4, trailingCount: 1)
        #expect(narrow.trayWidth(.leading) == 100)
        #expect(narrow.fullSwipeDistance(.default, side: .trailing) == 90)
        #expect(narrow.fullSwipeDisarmDistance(.default, side: .leading) == 90)
    }
}
